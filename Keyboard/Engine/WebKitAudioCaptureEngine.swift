import AVFoundation
import Foundation
import UIKit
import WebKit

/// 键盘扩展内原生免跳转麦克风采集引擎（v5.7 行业前沿 Wispr Flow / Raycast / Dictus 同款方案）：
///
/// 核心原理：
/// - iOS 键盘扩展沙盒禁止进程直接调用 `AVAudioEngine` / `AVAudioSession` 录音（必报 `561017449 / !pri`）；
/// - 但在键盘视图内嵌入一个 1×1 透明 `WKWebView`（运行在系统独立的 `WebContent / GPU` 媒体进程中），
///   加载安全上下文 `https://lingxi-ime.pages.dev/` + `WKUIDelegate.requestMediaCapturePermissionFor(.grant)`，
///   即可通过标准 `navigator.mediaDevices.getUserMedia` + `AudioContext` 在微信/抖音键盘内**直接采集真实 16kHz 单声道 PCM 语音流**！
/// - 零跳转主 App、不依赖 App Group（免费个人 Apple ID 侧载 100% 畅通）、不依赖 `127.0.0.1` 回环，
///   且仅在用户点录音时按需创建，停止后立即释放轨道并关闭 `AudioContext`，确保内存安全远低于键盘 50MB 限制！
final class WebKitAudioCaptureEngine: NSObject, WKUIDelegate, WKNavigationDelegate, WKScriptMessageHandler {
    private static let handlerName = "lingxiMic"
    /// 最多缓存在内存中的 60 秒 16kHz 16-bit PCM（约 1.92 MB，严格防止键盘内存溢出）
    private static let maxBufferedPCMBytes = 16_000 * 2 * 60

    /// 会话校验：候选 session 必须等于引擎当前活跃的面板层 generation。
    private func isCurrentSession(_ sessionID: Int) -> Bool {
        sessionID > 0 && sessionID == activeSessionID
    }

    /// 所有回调都携带发起本次采集时的会话 generation（sessionID），调用方必须校验后再修改状态。
    var onStarted: ((Int) -> Void)?
    var onPCMChunk: ((Int, Data, Float) -> Void)?
    var onError: ((Int, String, String) -> Void)? // (sessionID, code/name, readableMessage)

    private weak var hostView: UIView?
    private var webView: WKWebView?
    private var isPageReady = false
    private var wantsCapture = false
    private(set) var isCapturing = false
    private(set) var recordedPCM16 = Data()
    /// 面板层采集会话 generation（仅用于外部校验/诊断）。
    private(set) var activeSessionID = 0
    /// 引擎内部 epoch：每次 start/stop/teardown/错误都会递增。JS 侧创建麦克风时拿到该值并原样回传，
    /// 迟到的 getUserMedia 继续体、evaluateJavaScript 回调或旧会话的 started/pcm/err 消息因 epoch 不匹配全部丢弃。
    private var captureEpoch = 0

    /// 弱引用桥接，彻底杜绝 `WKUserContentController` 强引用导致的内存泄漏
    private final class WeakMessageProxy: NSObject, WKScriptMessageHandler {
        weak var target: WKScriptMessageHandler?
        init(target: WKScriptMessageHandler) { self.target = target }
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            target?.userContentController(userContentController, didReceive: message)
        }
    }

    init(hostView: UIView) {
        self.hostView = hostView
        super.init()
    }

    deinit {
        if Thread.isMainThread {
            teardown()
        } else {
            let wv = webView
            DispatchQueue.main.async {
                wv?.configuration.userContentController.removeScriptMessageHandler(forName: Self.handlerName)
                wv?.stopLoading()
                wv?.removeFromSuperview()
            }
        }
    }

    /// 预加载隐藏 WebView（几乎 0 负载），让用户点「开始说话」时毫秒级开麦
    func prewarmIfNeeded() {
        guard webView == nil, let hostView else { return }
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.add(WeakMessageProxy(target: self), name: Self.handlerName)

        // 必须挂在可见视图树内（1×1、alpha 0.02、不可点击），否则 WebKit 会休眠不响应 getUserMedia
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
        wv.alpha = 0.02
        wv.isOpaque = false
        wv.backgroundColor = .clear
        wv.isUserInteractionEnabled = false
        wv.uiDelegate = self
        wv.navigationDelegate = self
        hostView.addSubview(wv)
        self.webView = wv
        self.isPageReady = false

        let secureOrigin = URL(string: "https://lingxi-ime.pages.dev/")
        wv.loadHTMLString(Self.captureHTML, baseURL: secureOrigin)
    }

    func startCapture(sessionID: Int) {
        invalidatePendingCallbacks()
        activeSessionID = sessionID
        recordedPCM16.removeAll(keepingCapacity: true)
        wantsCapture = true
        isCapturing = false
        prewarmIfNeeded()
        if isPageReady {
            evaluateStartJS(epoch: captureEpoch)
        }
    }

    @discardableResult
    func stopCapture() -> Data {
        // 递增 epoch：任何尚未返回的 getUserMedia 继续体 / evaluateJavaScript 回调 / 旧会话消息全部失效。
        invalidatePendingCallbacks()
        activeSessionID = 0
        wantsCapture = false
        isCapturing = false
        webView?.evaluateJavaScript("window.lingxiStopMic && window.lingxiStopMic();", completionHandler: nil)
        let captured = recordedPCM16
        recordedPCM16.removeAll(keepingCapacity: false)
        return captured
    }

    func teardown() {
        invalidatePendingCallbacks()
        activeSessionID = 0
        wantsCapture = false
        isCapturing = false
        if let wv = webView {
            wv.evaluateJavaScript("window.lingxiStopMic && window.lingxiStopMic();", completionHandler: nil)
            wv.configuration.userContentController.removeScriptMessageHandler(forName: Self.handlerName)
            wv.uiDelegate = nil
            wv.navigationDelegate = nil
            wv.removeFromSuperview()
        }
        webView = nil
        isPageReady = false
        recordedPCM16.removeAll(keepingCapacity: false)
    }

    private func invalidatePendingCallbacks() {
        captureEpoch = VoiceCaptureGeneration.next(captureEpoch)
    }

    private func evaluateStartJS(epoch: Int) {
        webView?.evaluateJavaScript("window.lingxiStartMic && window.lingxiStartMic(\(epoch));") { [weak self] _, err in
            guard let self, let err else { return }
            // 迟到回调：若期间已 stop/teardown 或开启了新会话，绝不能再改动当前会话状态或上报错误。
            guard self.wantsCapture, self.captureEpoch == epoch else { return }
            self.invalidatePendingCallbacks()
            self.isCapturing = false
            self.wantsCapture = false
            let sessionID = self.activeSessionID
            self.activeSessionID = 0
            self.onError?(sessionID, "JSEvalError", "语音桥接启动异常：\(err.localizedDescription)")
        }
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isPageReady = true
        if wantsCapture {
            evaluateStartJS(epoch: captureEpoch)
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // 系统在极端内存压力下回收了后台 WebContent 进程：自动重置句柄，下次点击毫秒级重建不黑屏不静默失效！
        let wasActive = wantsCapture || isCapturing
        let sessionID = activeSessionID
        teardown()
        if wasActive {
            onError?(sessionID, "WebContentTerminated", "系统回收了后台音频通道，请再点一次「开始说话」即可重新开麦")
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        isPageReady = false
        if wantsCapture {
            invalidatePendingCallbacks()
            wantsCapture = false
            isCapturing = false
            let sessionID = activeSessionID
            activeSessionID = 0
            onError?(sessionID, "NavigationFailed", "音频页面加载失败：\(error.localizedDescription)")
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        isPageReady = false
        if wantsCapture {
            invalidatePendingCallbacks()
            wantsCapture = false
            isCapturing = false
            let sessionID = activeSessionID
            activeSessionID = 0
            onError?(sessionID, "ProvisionalNavFailed", "音频环境初始化失败：\(error.localizedDescription)")
        }
    }

    // MARK: - WKUIDelegate（自动放行本域麦克风权限，避免弹出网页重复询问框）

    @available(iOS 15.0, *)
    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        let isTrustedOrigin = origin.protocol.lowercased() == "https"
            && origin.host.lowercased() == "lingxi-ime.pages.dev"
        if type == .microphone && isTrustedOrigin {
            decisionHandler(.grant)
        } else {
            decisionHandler(.deny)
        }
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == Self.handlerName,
              let dict = message.body as? [String: Any],
              let type = dict["t"] as? String else { return }
        // JS 原样回传启动时的 epoch；只接受当前未失效会话的消息。
        let epoch = (dict["sid"] as? NSNumber)?.intValue ?? (dict["sid"] as? Int) ?? -1
        guard epoch >= 0, epoch == captureEpoch, wantsCapture, activeSessionID > 0 else { return }
        let sessionID = activeSessionID

        switch type {
        case "started":
            guard !isCapturing, isCurrentSession(sessionID) else { return }
            isCapturing = true
            onStarted?(sessionID)

        case "pcm":
            guard isCurrentSession(sessionID),
                  let b64 = dict["b64"] as? String,
                  let pcm = Data(base64Encoded: b64),
                  !pcm.isEmpty else { return }
            let rms = Float((dict["rms"] as? Double) ?? 0.0)
            if recordedPCM16.count + pcm.count <= Self.maxBufferedPCMBytes {
                recordedPCM16.append(pcm)
            }
            onPCMChunk?(sessionID, pcm, rms)

        case "err":
            guard isCurrentSession(sessionID) else { return }
            // 先失效 epoch 与采集状态，再上报错误：后续迟到的 started/pcm/err 一律丢弃。
            invalidatePendingCallbacks()
            isCapturing = false
            wantsCapture = false
            activeSessionID = 0
            let name = (dict["name"] as? String) ?? "MicError"
            let rawMsg = (dict["msg"] as? String) ?? "未知错误"
            let readable: String
            switch name {
            case "NotAllowedError", "PermissionDeniedError":
                readable = "未授予麦克风权限（请在「灵犀 App → 权限中心」或系统设置中开启麦克风权限）"
            case "NotFoundError", "DevicesNotFoundError":
                readable = "未检测到可用麦克风设备"
            case "NoMediaDevices":
                readable = "当前系统限制了扩展内网页麦克风通道"
            default:
                readable = "麦克风启动失败(\(name))：\(rawMsg)"
            }
            onError?(sessionID, name, readable)

        default:
            break
        }
    }

    // MARK: - 16kHz 单声道 PCM 采集 HTML/JS（全本地内联，零外网加载耗时）

    private static let captureHTML = """
    <!DOCTYPE html>
    <html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"></head>
    <body><script>
    (function() {
      let stream = null;
      let ctx = null;
      let source = null;
      let processor = null;
      let zeroGain = null;
      let active = false;
      // 采集 generation：每次 start/stop 递增；迟到的 getUserMedia 继续体或音频回调发现 generation 不匹配即自行丢弃。
      let generation = 0;

      function post(obj) {
        try { window.webkit.messageHandlers.lingxiMic.postMessage(obj); } catch (_) {}
      }

      function downsampleTo16kInt16(float32, inputRate) {
        const targetRate = 16000;
        let outLen;
        let out;
        if (inputRate <= targetRate) {
          outLen = float32.length;
          out = new Int16Array(outLen);
          for (let i = 0; i < outLen; i++) {
            const s = Math.max(-1, Math.min(1, float32[i]));
            out[i] = s < 0 ? s * 32768 : s * 32767;
          }
          return out;
        }
        const ratio = inputRate / targetRate;
        outLen = Math.floor(float32.length / ratio);
        out = new Int16Array(outLen);
        for (let i = 0; i < outLen; i++) {
          const pos = i * ratio;
          const idx = Math.floor(pos);
          const frac = pos - idx;
          const s0 = float32[idx] || 0;
          const s1 = float32[Math.min(idx + 1, float32.length - 1)] || s0;
          const s = Math.max(-1, Math.min(1, s0 + (s1 - s0) * frac));
          out[i] = s < 0 ? s * 32768 : s * 32767;
        }
        return out;
      }

      function int16ToBase64(int16Arr) {
        const bytes = new Uint8Array(int16Arr.buffer, int16Arr.byteOffset, int16Arr.byteLength);
        let bin = '';
        const chunk = 0x8000;
        for (let i = 0; i < bytes.length; i += chunk) {
          bin += String.fromCharCode.apply(null, bytes.subarray(i, i + chunk));
        }
        return btoa(bin);
      }

      function cleanupMic() {
        active = false;
        try { if (processor) { processor.onaudioprocess = null; processor.disconnect(); } } catch (_) {}
        try { if (source) source.disconnect(); } catch (_) {}
        try { if (zeroGain) zeroGain.disconnect(); } catch (_) {}
        try { if (stream) stream.getTracks().forEach(t => t.stop()); } catch (_) {}
        try { if (ctx && ctx.state !== 'closed') ctx.close(); } catch (_) {}
        processor = null; source = null; zeroGain = null; stream = null; ctx = null;
      }

      window.lingxiStopMic = function() {
        generation++;
        cleanupMic();
      };

      window.lingxiStartMic = async function(epoch) {
        window.lingxiStopMic();
        const myGen = generation;
        const sid = (typeof epoch === 'number') ? epoch : 0;
        if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) {
          if (generation === myGen) {
            post({ t: 'err', sid: sid, name: 'NoMediaDevices', msg: 'navigator.mediaDevices unavailable (secure=' + window.isSecureContext + ')' });
          }
          return;
        }
        try {
          const localStream = await navigator.mediaDevices.getUserMedia({
            audio: {
              channelCount: 1,
              echoCancellation: true,
              noiseSuppression: true,
              autoGainControl: true
            }
          });
          // 迟到继续体：await 期间已被 stop 或新 start 取代 → 立即释放本次拿到的轨道，绝不触碰当前会话。
          if (generation !== myGen) {
            try { localStream.getTracks().forEach(t => t.stop()); } catch (_) {}
            return;
          }
          stream = localStream;
          const AC = window.AudioContext || window.webkitAudioContext;
          const localCtx = new AC();
          ctx = localCtx;
          if (localCtx.state !== 'running') {
            await localCtx.resume();
            if (generation !== myGen) {
              // 期间已 stop/新 start：只在全局仍指向本会话时清理；否则仅释放本次残留轨道与音频上下文。
              if (ctx === localCtx) {
                cleanupMic();
              } else {
                try { localStream.getTracks().forEach(t => t.stop()); } catch (_) {}
                try { if (localCtx.state !== 'closed') localCtx.close(); } catch (_) {}
              }
              return;
            }
          }
          source = localCtx.createMediaStreamSource(localStream);
          processor = localCtx.createScriptProcessor(4096, 1, 1);
          zeroGain = localCtx.createGain();
          zeroGain.gain.value = 0;
          active = true;

          const inputRate = localCtx.sampleRate || 48000;
          processor.onaudioprocess = function(ev) {
            if (!active || generation !== myGen) return;
            const ch = ev.inputBuffer.getChannelData(0);
            let sum = 0;
            for (let i = 0; i < ch.length; i++) sum += ch[i] * ch[i];
            const rms = Math.min(1.0, Math.sqrt(sum / Math.max(1, ch.length)) * 8.0);
            const pcm16 = downsampleTo16kInt16(ch, inputRate);
            if (pcm16.length > 0) {
              post({ t: 'pcm', sid: sid, rms: rms, b64: int16ToBase64(pcm16) });
            }
          };

          source.connect(processor);
          processor.connect(zeroGain);
          zeroGain.connect(ctx.destination);
          post({ t: 'started', sid: sid, sr: inputRate });
        } catch (e) {
          // 只有仍是当前 generation 才清理并上报；旧会话的失败不得影响新会话。
          if (generation === myGen) {
            window.lingxiStopMic();
            post({ t: 'err', sid: sid, name: (e && e.name) || 'MicError', msg: (e && e.message) || String(e) });
          }
        }
      };
    })();
    </script></body></html>
    """
}

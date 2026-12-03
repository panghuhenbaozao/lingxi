import Foundation
#if canImport(UIKit) && canImport(Vision)
import UIKit
import Vision
#endif

/// 端侧 Apple Vision 极速文字识别（OCR）引擎：
/// - 100% 本机离线运行（中英混合高精度识别，约 0.25 秒，零流量零费用，内存占用极低）；
/// - 让「📝 提取文字」在键盘内秒出结果，并让 DeepSeek / Qwen 等纯文本大模型也能 100% 稳定支持「看图回复 / 截屏译中 / 总结 / 解答」，
///   彻底解决纯文本模型调 Vision 接口报 400 导致「识图不能用」的问题！
enum ScreenshotOCRService {
    /// 判断指定模型 ID 与渠道是否原生支持多模态视觉图片输入。
    static func modelLikelySupportsVision(modelID: String, provider: AIProvider) -> Bool {
        if provider == .gemini || provider == .anthropic {
            // Gemini 与现代 Claude 3 / 3.5 / 3.7 / 4 系列均原生支持图片理解
            return true
        }
        let lower = modelID.lowercased()
        let visionHints = [
            "gpt-4o", "gpt-4.1", "gpt-4-vision", "gpt-4-turbo", "gpt-5", "o1", "o3", "o4",
            "claude-3", "claude-4", "claude-sonnet", "claude-opus", "claude-haiku",
            "gemini", "-vl", "vl-", "vision", "pixtral", "llava", "internvl", "minicpm-v",
            "glm-4v", "glm-4.5v", "step-1v", "yi-vision", "kimi-latest", "doubao-1-5-vision", "doubao-vision",
            "qwen2-vl", "qwen2.5-vl", "qwen3-vl", "qwen-vl", "qvq", "omni"
        ]
        return visionHints.contains { lower.contains($0) }
    }

    #if canImport(UIKit) && canImport(Vision)
    /// 异步提取截屏中的全部文字（按从上到下阅读顺序拼接）。
    static func recognizeText(from image: UIImage) async -> String {
        guard let cgImage = normalizedCGImage(from: image) else { return "" }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                autoreleasepool {
                    let request = VNRecognizeTextRequest()
                    request.recognitionLevel = .accurate
                    request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
                    request.usesLanguageCorrection = true

                    let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                    do {
                        try handler.perform([request])
                        let observations = request.results ?? []
                        // Vision 坐标系 y 从下往上增大，按视觉从上到下排序
                        let sorted = observations.sorted { a, b in
                            let dy = abs(a.boundingBox.midY - b.boundingBox.midY)
                            if dy > 0.015 {
                                return a.boundingBox.midY > b.boundingBox.midY
                            }
                            return a.boundingBox.minX < b.boundingBox.minX
                        }
                        let lines = sorted.compactMap { $0.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty }
                        continuation.resume(returning: lines.joined(separator: "\n"))
                    } catch {
                        continuation.resume(returning: "")
                    }
                }
            }
        }
    }

    private static func normalizedCGImage(from image: UIImage) -> CGImage? {
        let maxSide: CGFloat = 1600
        let pixelWidth: CGFloat
        let pixelHeight: CGFloat
        if let cg = image.cgImage {
            let rotated = image.imageOrientation == .left || image.imageOrientation == .right
                || image.imageOrientation == .leftMirrored || image.imageOrientation == .rightMirrored
            pixelWidth = CGFloat(rotated ? cg.height : cg.width)
            pixelHeight = CGFloat(rotated ? cg.width : cg.height)
            if image.imageOrientation == .up && max(pixelWidth, pixelHeight) <= maxSide {
                return cg
            }
        } else {
            pixelWidth = max(1, image.size.width * image.scale)
            pixelHeight = max(1, image.size.height * image.scale)
        }
        let longest = max(pixelWidth, pixelHeight)
        let ratio = longest > maxSide ? (maxSide / longest) : 1.0
        let targetSize = CGSize(width: max(1, floor(pixelWidth * ratio)), height: max(1, floor(pixelHeight * ratio)))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let rendered = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        return rendered.cgImage
    }
    #endif
}

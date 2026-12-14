# 隐私与后端修复验收（2026-12-13）

## 范围与版本

- 工作目录：`D:\Lingxi`；基线提交 `bb64ef1192e93e51e04563a49ff1ffa4f3f41bcc`，分支 `docs/readme-claims-evidence`。
- 调用本机 Claude Code 实现 Worker、Node 行为测试与 CI；Swift/隐私由限定文件范围的智能体实现；父会话修正独立审查与实际测试发现的回归，统一文档并执行最终检查。
- 不同实现者没有同时写相同文件。独立只读审查分别检查 Swift/隐私及 Worker/鉴权/CSP，最后均未发现其限定范围内新的确定性阻断。
- 未提交、推送或部署。已有未跟踪 `推送8.1分支.bat` 未修改；现有 IPA 不是本次构建产物。

## 实际修复

1. README/PRIVACY/SECURITY 统一：无痕不等于离线，明确用户触发 AI 仍可联网，键盘完全访问限制与主 App 分开。
2. AI 工作台话题/旧会话保存及用量合并/迁移加存储层门禁。显式清空/删除只处理磁盘已有数据，不写回无痕期间内存正文，上传真实写入结果。
3. 云同步底层 push/pull、派生刷新和各传输兜底继承无痕门禁，保留并发刷新 single-flight。接力 push/pull/SSE 在入口/重连处加门禁，补拉取审计。
4. Swift 测试拆分候选、存储和真实云/接力入口；spy 有正向对照、候选结果断言，缺 DB 明确失败；临时 App Group 目录隔离，注入凭证而不清空真实 Keychain。
5. Worker 管理员令牌仅页面内存，移除旧 `lx_admin_token` 而不复用，错误令牌重试有界；普通存储不可用不会阻断 UI。
6. HTML 脚本 CSP 使用每响应随机 nonce，移除内联事件处理器；修复实际生成脚本的 addEventListener 语法。Access 原始部分/畸形配置 fail-closed，到期 JWT 被拒绝，仍需同时通过 Access 与独立 ADMIN_TOKEN。
7. 新增三组 Node 行为测试与双 CI 接线；源目录 `package.json` 明确 ESM，不使用本机不支持的实验标志；部署触发包含 Node 测试，拒绝部分 Access 配置，修正 Bash 变量长度语法。

## 已执行检查

环境：Windows，Node `v24.20.0`。以下是实际命令结果，不是作者自行声明：

- `node --test Tests/test_access_assertion.mjs Tests/test_dashboard_admin_csp.mjs Tests/test_worker_admin_guard.mjs`：**42/42 通过，0 失败、0 跳过**。
- `node --check CloudflareWorker/src/{worker,dashboard,access}.js`（分别执行）：三个模块通过。
- Node CSP 行为测试执行真实 Worker HTML 响应，并用 `vm.Script` 解析 `/`、`/dashboard`、`/auth/apple-passkey` 的脚本；管理员请求与主要交互用 DOM/fetch/storage 桩验证。
- `python -B -m unittest discover -s Tests -p 'test_*.py'`：**30/30 通过**，涵盖 Python 参考后端与源码契约。
- `python -B Tools/verify_swift_integrity.py`：**235 个 Swift 文件、3 个目标，静态检查通过**。
- `python -B Tools/ci_guardrails.py`：通过，0 warning。
- `python -B Tools/engine_prototype.py`：**核心 92/92，WowType 66/66 通过**。这是 Python 原型回归，不是 iOS 性能或 Swift 引擎实跑。
- `python -B Server/lingxi_server.py --self-test`：8/8 架构章节及管理员保护自检通过。
- `python -B Server/lingxi_server.py --backup-drill`：恢复完整性通过，16 张表。
- 两个 CI YAML 用 PyYAML 解析通过；`git diff --check` 通过。没有实际执行 GitHub Actions 或生产部署。

实际测试曾拦出模板脚本语法、模块导入、CI 不支持参数、DOM 桩与后台刷新计数问题；已修正后重跑，未通过删测试或跳过处理。

## 未执行与覆盖边界

- **未执行 Swift 编译、XCTest、iOS 签名安装、真机视觉/手感/内存验证。** 新 Swift 测试已源代码复验并自动纳入 Tests 目标，运行结论仍待 macOS/Xcode。
- 未请求或部署线上 Worker，未进行真实 D1、Cloudflare Access 网关或浏览器 WebAuthn 登录验收；D1/DOM/fetch 是测试桩。
- JWKS 已覆盖实际 RSA 验签、缓存复用、未知 kid 的 61 秒轮换刷新；不是所有 3600 秒 TTL、坏 JWK import、多候选回退分支的完整覆盖。
- URLProtocol 与 NetworkAuditTracker 只证明接入的加载/审计路径，不是原始套接字或全进程网络抓包。
- 隔离 AppGroup 目录是测试目标的进程级状态，相关测试应串行执行；不宣称支持其他任意全局状态测试同进程并发。

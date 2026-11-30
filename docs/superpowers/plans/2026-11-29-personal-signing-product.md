# 个人签名产品改造实施计划

> **For agentic workers:** 本会话采用 executing-plans 在当前工作区顺序执行。用户已授权完整改造；保留未提交的 Server/ 与 CloudflareWorker/ 改动，不自行提交或发布。

**Goal:** 让个人签名用户可以离线输入、明确交接配置，并得到一致可恢复的主 App 体验。

**Architecture:** 保持主 App 与一个键盘扩展，通过可用 App Group 或限时本机口令交接配置。配置批次、回执校验、设置目录、顶栏优先级、原文替换位置校验拆成 Shared 中可独立测试的模型。

**Tech Stack:** Swift 5、SwiftUI/UIKit、Foundation/CryptoKit/Compression、SQLite、XcodeGen、Python 3。

**Spec:** `docs/PRODUCT_REBUILD.md`

## Global Constraints

- 个人证书侧载是主要支持路径。
- 保持现有主 App + 键盘扩展两个 App ID、iOS 16 最低版本、已有数据和入口兼容。
- 不依赖登录或联网才能复制本机配置。
- 不把复制成功显示为键盘生效。
- 不新增第三方运行时依赖；Windows 检查不能替代 Xcode 与真机验证。

## Task 1：配置交接与启用

**Files:** `Shared/KeyboardConfigTransfer.swift`, `Shared/Services/SideloadConfigBridge.swift`, `Shared/ConcealedPasteboard.swift`, `App/ViewModels/AppState.swift`, `App/LingxiApp.swift`, `App/Views/KeyboardConfigurationTransferView.swift`, `Keyboard/UI/QuickSettingsSheetView.swift`, `Keyboard/KeyboardViewController.swift`。

**Interfaces:** `exportLocalTransferToken() -> (token: String, transferID: UUID)?`; `importPairingToken(_:) -> Bool`; `Receipt.isValid(for:now:)`；`AppState.acceptKeyboardReceipt(_:) -> Bool`。

- [x] 新口令带版本、批次与90秒有效期，旧口令保持兼容。
- [x] 所有 JSON 部分先解码校验，再开始写入；每项失败不确认整批，消息说明可能部分导入。
- [x] 有界解压、图片大小与尺寸校验，不允许口令插入宿主正文或进入普通历史。
- [x] 键盘系统粘贴接收，回到 App 的匹配回执或手动粘贴回执；不把未知权限当拒绝。
- [ ] 最终核对批次状态变化与 Swift 单测。

## Task 2：一致的页面与设置体验

**Files:** `App/Views/HomeTestView.swift`, `ContentView.swift`, `OnboardingGuideView.swift`, `PermissionsCenterSheet.swift`, `DictionarySettingsView.swift`, `KeyboardSettingsTryoutSection.swift`, `ThemeStudioView.swift`, `ClipboardPhrasesView.swift`, `AI/AISettingsView.swift`, `Shared/KeyboardSettingsCatalog.swift`, `LingxiSettings.swift`。

**Interfaces:** `KeyboardSettingsPage.matches(_:)`; `KeyboardComfortPreset.apply(to:)`; `KeyboardComfortSnapshot.restore(to:)`; `ConfigurationDeliveryCard`。

- [x] 首页试打优先，保留五个 tab 索引：键盘、外观、助手、常用、设置。
- [x] 两步离线启用、单项权限、统一配置交接入口。
- [x] 设置搜索、可撤销手感预设、五笔和九键互斥、真实扩展试打框。
- [x] 助手按任务进入，模型和记忆分层；短语搜索、编辑、删除撤销与保存失败反馈。
- [x] 顶栏使用可测试优先级；新默认只显示常用入口，保留已保存用户选择。
- [x] 更新设计规范与个人签名说明，清理旧的自动生效提示。

## Task 3：数据与编辑保护

**Files:** `Shared/HostTextReplacementContext.swift`, `Keyboard/UI/AIAssistantPanelView.swift`, `Keyboard/KeyboardViewController.swift`, `Shared/Services/BackupService.swift`, `App/Views/BackupSettingsView.swift`, `App/Views/LocalDiagnosticsView.swift`。

**Interfaces:** `HostTextReplacementContext.allowsReplacement(in:deleteCount:)`; `LingxiBackup.restoreFiles(_:lexicon:)`。

- [x] 原文替换记录输入框 ID、光标前后与选区；上下文变化时保留结果，禁止删旧字数。
- [x] 实现选区替换、尾部空白计数、重复采纳快照失效，以及取消/重试的生成批次隔离；Swift 运行验证仍待 macOS。
- [x] 备份覆盖名片、键位和背景，恢复前拒绝目录穿越与未知文件名；限制不合法的 KDF 参数，说明独立沙盒范围。
- [x] 本机诊断只输出白名单状态，不读取正文、剪贴板、密钥或端点。

## Task 4：验证与安装交付

**Files:** `Tests/KeyboardProductTests.swift`, `Tests/LingxiTests.swift`, `Tools/verify_ipa.py`, `Tests/test_verify_ipa.py`, `.github/workflows/build-ipa.yml`, `DESIGN.md`, `README.md`。

- [x] 新增回归：顶栏冲突、错误批次/过期回执、口令解码失败不写入、旧口令与短语合并、手感撤销、设置搜索。
- [x] 新增 12 项 XCTest（待 macOS 运行）与 7 项 Python 安装包回归；包含原文替换、生成批次、恢复白名单、KDF 参数和等价系统版本。
- [x] 执行 `python Tools/verify_swift_integrity.py`。
- [x] 执行 `python Tools/engine_prototype.py`。
- [x] 执行 `python Server/lingxi_server.py --self-test`。
- [x] 执行 `python -m unittest discover -s Tests -p 'test_*.py'`。
- [x] 执行 `git diff --check` 并逐文件检查新增 Swift API 与访问级别。
- [ ] macOS 运行 `xcodegen generate` 和 `xcodebuild test -project Lingxi.xcodeproj -scheme Lingxi -destination 'platform=iOS Simulator,name=<available iPhone>' CODE_SIGNING_ALLOWED=NO`，随后构建 unsigned IPA 并检查；当前 Windows 无法执行，交付中明确标记。
- [ ] 在用户的实际签名工具和 iPhone 完成 `docs/PRODUCT_REBUILD.md` 的个人签名验收；未实测不能标记完成。

## 后续产品工作边界

本轮没有把整个长期路线标记为完成。输入质量扩展评测、全设备触控调校、服务压测、全部数据迁移与备份事务、完整 UI 自动化、商业许可核查需逐项单独验收；现有后端变更保持原样。交付报告分别列出已实现、实际验证、未验证和后续路线。

## 本机验证记录（2026-11-30）

- Swift 静态完整性：127 文件、3 targets，工具报告通过；不是编译器或 UI 验收。
- Python 输入原型：核心 92/92、官方用例 66/66。
- Python 后端临时库自检通过；单独临时库备份恢复演练 `integrityCheck=ok`，14 表。
- Python 安装包测试：7/7，通过正常包、缺失资源、多余扩展、版本、路径、可执行文件与回调验证。
- `git diff --check` 无补丁空白错误。未提交、未推送、未发布或签名。
- 额外语法解析包安装被权限系统拒绝，未安装；独立复核因服务鉴权失败未完成。
- Swift XCTest、Xcode 构建、实际 IPA、个人证书签名安装、真机视觉/手感均未执行，不能标记通过。

后续交接与验收见 `docs/RELEASE_7_1_VALIDATION.md`。

## Task 5：继续完善数据恢复与真实操作验收（2026-11-30）

目标：将已有的逐文件覆盖升级为可恢复流程，并把词库与认知记忆数据库纳入一致快照。

- 新增 `SQLiteBackupStore`，用 SQLite backup API 导出/恢复，先检查数据库完整性和所需表，不直接替换正在使用的数据库 inode。
- 新增 `LocalRestoreTransaction`：保存受保护的原数据与 manifest；中途失败回滚，进程中断后下次启动回滚；提交后清理，不把部分成功报告为恢复完成。
- `UserLexicon` 和 `AICognitiveMemoryDB` 在各自串行队列/锁内调用快照；恢复后重建词库语句并清除记忆缓存。
- 备份格式升级为2，兼容读取格式1；新增完整认知数据库、提示词同步文件，恢复前校验全部JSON和SQLite。
- 加密、验证与恢复放到专用后台队列；界面在操作中防重复、保留失败恢复入口。
- 新增失败回滚、中断恢复、坏数据库不覆盖、双连接可见性和认知库往返测试。
- 主App增加UI smoke测试；测试目标仅参与模拟器测试，不嵌入IPA，不增加安装签名App ID。
- 本机已有IPA是7.0.0 build86，仅作为旧包结构基线；不能将它当成本次交付。GitHub CLI未登录，不能擅自上传源码或启动云端发布。

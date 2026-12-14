# 旗舰体验第一批：实现与验收记录

2026-12-13。当前为开发验收记录；不代表 iOS 编译或真机体验通过。

## 本批范围

- 六类任务工作区：回复、改写、翻译、整理、代码、分析；目标与语气输入、明确的生成动作、结构化结论/证据/假设/草稿/下一步建议。
- 个人理解中心：用户手动维护称呼、文风、避免用语及偏好/事实/项目/假设；来源、确认、AI 参考授权、有效期可管理。
- 首页保留真实试打与配置交接；助手增加任务入口和个人理解入口，保留旧服务配置与所有功能。
- 个人理解是可选本机补充，不替代既有认知数据库，不自动采集/推断；只有明确选择且符合确认/有效期规则的数据可作为本次 AI 输入，无痕不附带。
- 下一步是文本建议，不声称创建外部任务、发送消息、运行代码或控制其他 App。

## 文件归属与工作过程

界面由本机 Claude Code 实现；原生核心实现者曾写入四个核心/测试文件，后按用户要求停止，由另一个本机 Claude 接管检查并完成修正。父会话负责接口契约、助手入口、独立代码复核和实际回归。不能说全部文件都从零由 Claude 创作。

- UI：`App/Views/AI/FlagshipAssistantView.swift`、`PersonalUnderstandingView.swift`、`App/Views/HomeTestView.swift`。
- 入口：`App/Views/AI/AISettingsView.swift`。
- 核心：`Shared/AssistantIntent.swift`、`Shared/PersonalUnderstanding.swift`。
- Swift 测试：`Tests/AssistantIntentTests.swift`、`Tests/PersonalUnderstandingTests.swift`。
- 存储：`lingxi_personal_understanding.json`（App Group 可用时共享，否则当前进程私有目录；本批没有配置交接/云同步传递此文件）。

此前30个改动文件记录哈希；在本批第一轮实现后核对无变化。后续对历史保存返回值的限定修正单独审核，不覆盖此前隐私修复。

## 本批必须验收的关键路径

1. 六任务选择/目标/语气输入能够开始明确请求，没有 Key 时原文保留且能去已有配置入口。
2. 生成取消、离开页面、编辑输入或切任务必须取消当前任务；旧结果不能覆盖新输入。
3. 上下文默认不附带；有效性、明确开启与当前无痕状态在生成时复核；个人资料不作为隐藏自动上下文。
4. 模型结果必须严格解析；失败不冒充结构化完成；原始缓冲有大小限制，思考过程不展示或写入。
5. 复制草稿不自动发送；历史保存只有实际成功才显示成功，无痕拒绝不得假成功。
6. 第一条记忆可添加，编辑/取消/保存有真实闭环；损坏或未知版本不能静默覆盖。
7. 删除/清空以磁盘既有内容为准，不把其他未保存草稿写回；失败保留输入。
8. 五个Tab索引、现有服务配置/工具/签名与共享容器边界保持兼容。

## 已修正并复验的实现

- 修正 SwiftUI 焦点、Task 持有/取消、可写绑定、流式缓冲上限和严格结果解析接线；用完整值快照而非可碰撞的分隔字符串识别旧结果。
- 生成前重新检查磁盘无痕态；注册跨进程设置通知与前台刷新；个人背景只在明确选择时提供，关闭无痕时保留选择。
- 历史存储返回真实写入结果；仅结构化当前结果可显式保存，过期/无痕/写入失败不显示成功。
- 六任务映射到既有 `ai_strategist`、`ai_quick_refine`、`studio_translate`、`long_text_digest`、`workbench_chat` 路由，不全部回落为通用聊天。
- 第一条记忆添加入口、清空/删除确认、未保存关闭确认完整；试打保持在首页助手入口之前。

## 最终实际检查（Windows）

- `python -B Tools/verify_swift_integrity.py`：**241个 Swift 文件、3个目标通过**。
- `python -B Tools/ci_guardrails.py`：通过，0 warning；新增UI和核心文件均在800行以内。
- `python -B -m unittest discover -s Tests -p 'test_*.py'`：**30/30 通过**。
- `node --test Tests/test_access_assertion.mjs Tests/test_dashboard_admin_csp.mjs Tests/test_worker_admin_guard.mjs`：**42/42 通过，0跳过**。
- `python -B Tools/engine_prototype.py`：**核心92/92、WowType 66/66 通过**；这是Python原型回归，不执行新Swift功能。
- `python -B Server/lingxi_server.py --self-test`：8/8章节及管理员保护通过；`--backup-drill`：恢复完整性通过，16张表。
- `git diff --check`：通过；原有未跟踪 `推送8.1分支.bat` 未修改。

独立 Claude 只读复验检查了任务生命周期、路由、历史保存、个人资料损坏/无痕边界与入口接线；发现未保存关闭草稿保护缺失后已修正。随后再次只读确认前台刷新、跨进程通知及最新无痕检查没有发现其范围内的确定阻断。**这些是源码复验，不是 Swift 编译或真机使用通过。**

基线30个已有改动文件均保持哈希不变；后续唯一有意调整的是 `Shared/AIConfig.swift` 的 `AIRecentHistoryStore.record` 返回真实 Bool，保持 `@discardableResult` 兼容旧调用者。

未运行：Swift 编译、XCTest、模拟器、iPhone 真机、真实模型质量对照。新 Swift 测试已编写并自动纳入Tests目标，但没有执行结果。没有60例已运行模型评测或已交付评测集（相关并行工作按用户要求停止），没有视觉评分。本批未提交、推送或部署，旧IPA不是本次构建。后续需先完成 Mac 编译/XCTest，再在真实设备上检查字体、窄屏、键盘手感、个人资料保存和取消/无痕流程，不能用当前验收记录替代。

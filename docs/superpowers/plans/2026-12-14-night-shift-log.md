# Lingxi 夜间持续改进交接

- 用户授权：2026-12-14 晚至 2026-12-15 08:00（Asia/Shanghai）持续调查、实施并完善日常输入、布局/UI、个性化体验，可使用桌面 Claude 和最多三个并行助手。
- 工作区：`D:\Lingxi`，分支 `feat/flagship-batch-1-2`，基线 HEAD `b2f132dd3b62ab3bc0c04d5095a527ff239e23e6`。禁止覆盖、清理或重置任何既有修改；不提交、推送、发布或部署。
- 已有未提交修改（夜班开始时）：`Keyboard/UI/CandidateBarView.swift`（候选内容自适应宽度与约束生命周期）、`Keyboard/KeyboardViewController+InputAndCandidates.swift`（空闲候选插入撤销）、`Keyboard/Engine/CandidateService.swift`（缓存 key 加入 smartEnglishCandidate / geoLocationBoostEnabled）、`Tests/CandidateServiceTests.swift`（缓存 key 变化回归用例）。已有未跟踪数据/说明/脚本也须保留，包括 94 条挑战集草案和 `Tools/data/lingxi.db`。
- 已核对：候选缓存遗漏设置会导致智能英文或地名增强开关改变后仍返回旧候选。静态检查曾通过：247 Swift 文件、3 targets、0 冲突、0 未解析成员；guardrails 0 警告；Xcode/Swift/XCTest/设备均未验证。
- 评测边界：Python 评测仅是原型，329 条；94 条挑战集尚未独立中文复核，不是准确率证据。扩展真实 Swift 评测优先复用 `Tests/EngineGoldenTests.swift`。
- 夜班执行原则：每批开始先看 `git status --short`、`git diff --stat`、进程列表与本交接，避免重复或覆盖。每个文件仅一个作者；最多三助手并行。Claude 只被分配明确文件；其他助手只读。每个根因先沿调用链核实；小修复同步考虑可回归的测试设计。独立审阅后读最终 diff、运行 `git diff --check` 和静态完整性/guardrails。除用户后续明确要求外不运行测试；不宣称静态扫描等于编译/真机验收。
- 夜班每批只处理根因明确且可安全隔离的改善；若模型限流、Xcode/设备依赖或审阅无结论，记录阻塞、保留独立可做工作、减少并发，不重复发起无效子任务。08:00 停止启动新任务，收尾交接并报告已改文件、检查结果、未验证项和待办。

## 批次记录

### 2026-12-14 23:58 起：设置刷新与个人词库完整导出

- 负责人/写入者：supervisor；reviewer 仅只读，最多一个助手同时运行。本批开始读取 Git 状态、完整已有 diff、进程和本交接，分支及 HEAD 与基线一致，既有修改和未跟踪资料保留。发现两个未带项目路径的桌面 Claude CLI 进程（PID 36908、43224），未向它们派发写入；命令行未能证明其工作目录，不能据此保证绝对无占用。后续状态未见非本批来源的目标文件变化，但未获得 OS 级文件占用证明。
- 根因一：Quick Settings 空闲态只在关闭联想时清空列表、开启时不重算；Darwin 通知重载设置后未重算当前组合候选或空闲建议。修改 `Keyboard/KeyboardViewController+PanelWiring.swift`：拼音组合态重算，非英文组合的空闲态调用 `updateIdleSuggestions()`，保留各自仍启用的计算/上下文补全/Emoji 建议。修改 `Keyboard/KeyboardViewController.swift`：设置实际变化后重算拼音候选或刷新空闲建议；只有主题变化不额外重算；英文组合分支不重算。沿用方案/布局变化时的清空行为，之后也刷新空闲建议。初次独立审查指出方案/布局变化分支漏刷，已修正。
- 根因二：`Shared/UserLexicon.swift` 的 `exportTSV()` 只读取前 5,000 条，但词库允许保留 20,000 条非置顶词及更多置顶词；App 词库迁移及调用该 API 的同步快照可能静默遗漏词条。已改为 SQLite `LIMIT -1` 全量导出，不改变展示列表的默认上限。证据链：`App/Views/DictionarySettingsView.swift` → `App/ViewModels/AppState.swift` → `UserLexicon.exportTSV()`；相关同步调用位于 `Shared/Services/SyncEngine.swift`。
- 新增 `Tests/UserLexiconExportTests.swift`：向独立临时词库导入 5,001 条词，检查导出数据行数、重新导入数量，以及包含拼音/词条/频次/置顶的完整 TSV 一致性。只写未运行。设置刷新目前没有控制器级自动回归：当前测试 target 仅含 Shared/Keyboard Engine，不包含 UIKit 控制器；待授权后验证 Quick Settings 联想开关双向、Darwin 组合/空闲/英文组合、方案/布局变更后的刷新，以及长输入异步候选返回场景。
- 最终源码修订静态检查：`git diff --check` 无输出；`python -X utf8 -B Tools/verify_swift_integrity.py` 通过（248 Swift files、3 Xcode targets、0 conflicts、0 unresolved members）；`python -X utf8 -B Tools/ci_guardrails.py` 通过（0 warning）。初次 247 文件审计也通过；以新增回归后的 248 文件结果为本批最终检查依据。
- 最终独立复审：reviewer 已检查上述三份源文件、新增回归文件及必要调用链，结论为通过，未发现可确认缺陷；确认方案/布局改变清空后仍刷新 idle、英文组合未清空时不进入 idle、词库完整导出与回归设计一致。仅源码审查，未执行测试或编译。
- 未运行任何测试、Swift/Xcode 编译、模拟器或设备验证；无提交、推送、发布或部署。Windows 静态检查不代表编译或真机验收。
- 下一批待办：窄屏/单手 QWERTY 与 T9 的尺寸/触控、个人记忆及偏好查看编辑删除。只读初查发现两份画布在宽度小于 320 且保存右手模式时仍会给网格 x=8 偏移（单手侧栏已隐藏），需独立核对边界再修；T9 使用 gridHost 内局部坐标并与键模型对齐，未据此确认坐标转换缺陷。不得将本次初查泛化为布局整体通过。08:00 停止新任务，交接已有修改。

### 2026-12-15 00:20 批次：窄屏单手偏移（00:40 补录）

- 复用已完成工作：`Keyboard/UI/KeyboardCanvasView.swift` 和 `Keyboard/UI/T9KeyboardCanvasView.swift` 已改为共用 `Shared/KeyboardHandednessLayout.swift`。根因：保存右手模式而宽度低于 320pt 时侧栏已关闭，旧分支仍将全宽网格右移 8pt。现统一回退 x=0 全宽；宽屏保留原有左右手几何和 48/46pt 侧栏。
- 新增 `Tests/KeyboardHandednessLayoutTests.swift` 四个回归方法，覆盖窄屏三种偏好、320pt 阈值及镜像边界、全宽设置、宽窄切换且保留右手偏好。未运行测试。
- 已读最终 diff；静态完整性通过（250 Swift files、3 targets、0 conflicts、0 unresolved members），guardrails 0 warning，git diff --check 无输出。reviewer 最终独立复审通过（run 8f703cfe-ec1e-4240-b5c1-e7f463eb4bb6）；复审指出尚未验证实际构建/设备，主会话已静态核对 project.yml 的 Shared/Tests 路径自动纳入配置。
- 两个前置只读调查在 210 秒超时，已取回历史记录，没有盲重试；布局证据可复用，个人理解的内联草稿丢失/删除确认旁路及认知库多存储残留仍须针对性核实。未运行编译、测试、模拟器或设备验证，无提交推送发布部署。
- 文件所有者 supervisor；助手均只读。调查前 Restart Manager 查询两画布及个人理解目标/交接文件无占用者，哈希连续核对未见外部改动。00:40 复核旧改动仍在，无需重做。上一轮在最终复审后中断，故本条补齐交接，不将其误报为新修复。

### 2026-12-15 00:40 批次：个人理解草稿与删除确认（00:53 完成）

- 调查文件：`App/Views/AI/PersonalUnderstandingView.swift`、`Shared/PersonalUnderstanding.swift`、`Tests/PersonalUnderstandingTests.swift`。目标文件开工前无 diff，Restart Manager 未报告占用；Claude CLI 进程仍存在但命令行不含 Lingxi 路径，未向其写入。
- 根因一：行内新增/编辑草稿保存在 `draftItem`，却不在档案级 `working != profile` 比较中；直接完成/切换可能丢稿，保存按钮可能把未提交草稿误报为已写盘。新增 `editingBaseItem` 及 `PersonalUnderstandingDraftPolicy.hasChanges`，比较条目字段、到期启用状态和日期；dirty 草稿进入未保存提醒/阻止交互关闭。档案保存仅在档案字段有更改且无行内草稿时启用；保存函数另行拒绝未提交条目，并提示先加入/更新。编辑期间暂禁新增、切换编辑和行列表确认/含入开关以免覆盖草稿；保存成功/取消/删除/清空都会清除 baseline。
- 根因二：单条删除在无档案级未保存改动时绕过确认直接删除，与界面所述始终二次确认不一致；无痕模式也走无确认路径。现统一先确认；取消保留草稿，确认后仍由 `PersonalUnderstandingStore.deleteItem` 只操作磁盘快照，成功才清理 UI 草稿并重载。
- 新增 `Tests/PersonalUnderstandingTests.swift::testInlineDraftPolicyTracksContentAndExpiryChangesSeparatelyFromSavedProfile`，覆盖初始/字段修改/到期开关和日期/空白新草稿的比较；只写未运行。
- 实施中曾误用整文件写入将 `Shared/PersonalUnderstanding.swift` 暂时覆盖；立即从本批开始前确认未改动的 HEAD 精确恢复，再以局部补丁追加 16 行策略。已额外用 Python 验证删除策略片段后全文与 HEAD 解码文本完全一致（原 340 行保留），`git diff --numstat` 为 16 新增、0 删除；无原用户数据丢失。reviewer 曾对中间版本指出该截断和保存误报，均已修好。
- 最终独立复审：reviewer run `1ec4ea58-5f4f-4b4f-8d79-2d2e583f4ec7` 对当前版本复核通过；确认 baseline/到期比较、空白草稿行为、保存禁用与提示、取消/删除重载状态清理正确。只读源码审查，无测试/编译。
- 最终静态检查：`git diff --check` 无输出；`python -X utf8 -B Tools/verify_swift_integrity.py` 通过（250 files、3 targets、0 conflicts、0 unresolved members）；`python -X utf8 -B Tools/ci_guardrails.py` 通过（0 warning）。未运行 XCTest、编译、模拟器或设备验证。无提交、推送、发布或部署。
- 个人记忆进一步审计有未闭环疑点：认知记忆表可删除，而 `persona_digest` 元数据和 Obsidian Vault 笔记是并列存储；单条删除后旧内容是否持续被注入/后续自动 seed 回流尚未核实。旧只读 reviewer 曾超时，已从 history 找回部分调用记录；下一批须单独读查询/删除/seed 链路和既有测试再决定，不凭摘要动数据库逻辑。下一待办仍包括窄屏布局设备验证（测试禁跑约束解除后）及个人记忆双存储删除一致性。 

### 2026-12-15 01:00 批次：认知记忆删除一致性只读核对

- 先读取本交接、git status/diff/stat 与进程；保留全部既有修改。本批无新源码写入，复用 00:40 批次已通过的最终检查及复审结果；00:40 结果已完整补录。
- 独立调查范围只读分离到 `App/ViewModels/AppState.swift`、`App/Views/AI/AIAutopilotHubView.swift`、`Shared/AICognitiveMemoryDB.swift`、`Shared/ObsidianMemoryVaultEngine.swift`、`Shared/AI/AIClient+ParsersAndPayloads.swift`。负责人自行核验关键链路，reviewer run `45fb96aa-f140-4181-a0c0-8ce4dd960ea0` 返回相同结论。
- 确认问题：`AppState.addManualCognitiveMemory`（约1372行）同时写 `learned_memories` 和置顶 `user_manual` Vault 笔记；`AIAutopilotHubView`（约499行）只调用 `deleteMemory` 并显示“已忘记”。`AICognitiveMemoryDB.deleteMemory`（约817行）仅 DELETE learned_memories；`AIClient+ParsersAndPayloads`（约348行）随后独立调用 Obsidian 召回块；`ObsidianMemoryVaultEngine.recallPromptContextBlock`（约270行）可把剩余笔记摘要/正文加入上下文。因此界面删条目不等于所有副本已忘记。未检查真人数据库，不声称当前用户已有具体残留或必然每次召回。
- 历史镜像与独立笔记均用 `source=user_manual`，标题来自内容前缀，缺少可靠来源ID，按标题/来源清理可能误删用户独立笔记。本批不冒险自动删除历史笔记。下一修复设计：新增明确镜像关联（记忆ID↔Vault ID/slug）及同事务删除，仅清理有明确归属的副本/链接；用户独立编辑或历史无法归属的笔记需可查看核对，不能猜测级联。`persona_digest` 和后续 seed 再生的关联失效仍应单独验明。
- 只读调查没有新增需运行的回归；未来新增回归应覆盖创建镜像→删除→两种上下文均无目标、独立笔记不受影响、标题碰撞和编辑后关联仍准确。本批没有运行任何测试、编译或设备验证；无提交/推送/发布/部署。git diff --check 仍无输出。源码最终静态依据仍为00:53审计250文件/3 targets/0冲突/0未解析成员、guardrails 0警告，不把只读调查表述为已修复。

### 2026-12-15 01:20 批次：Vault 手动编辑摘要清空

- 开工先读取本交接；核对 `git status --short`、`git diff --stat` 和生产目标 diff。分支仍为 `feat/flagship-batch-1-2`，基线 HEAD `b2f132dd3b62ab3bc0c04d5095a527ff239e23e6`；此前键盘、词库、个人理解等未提交改动和未跟踪文件均保留。两个 Claude CLI（PID 36908、43224）仍在运行，命令行未显示 Lingxi 路径；未分配它们写任务。用只读 Windows Restart Manager 查询 `Shared/AICognitiveMemoryDB.swift`、`App/Views/AI/ObsidianVaultGraphView.swift`、拟新增回归和交接文件，owners 均为空；这不代表其他将来写入者绝不存在。
- 根因证据：`App/Views/AI/ObsidianVaultGraphView.swift` 详情保存（约680行）将编辑框 trim 后的 `updated.summary` 传入 `upsertVaultNote`。`Shared/AICognitiveMemoryDB.swift` 原 SQL（约1152行）在空摘要时保留冲突记录旧值。因此用户清空后重新载入会看到旧摘要。
- 窄修复：`upsertVaultNote` 追加默认关闭 `replaceSummary: Bool = false`；冲突更新条件变为 `? = 1 OR excluded.summary != ''`，绑定原14个 INSERT 参数后新增第15个 Int 参数。只有详情编辑保存显式传 `replaceSummary: true`；其余自动 upsert 继续保持原来“空摘要不覆盖”的语义，写入前原有无痕/隐私 gate 不变。
- 新增 `Tests/VaultNoteSummaryEditingTests.swift`，用独立临时 SQLite 验证默认空摘要保留旧值，显式替换清空摘要，且正文仍保存。三次临时库写入显式 `isIncognito: false`，不依赖用户运行时设置。
- 独立 reviewer 首个90秒任务超时，已读回 history 并复用可见证据、不盲重试。第二个有界 reviewer（run `dc6f0f89-178c-4d03-91d2-4eac87e314c7`）确认 SQL第15参数与新增绑定、旧调用兼容、编辑 opt-in 和回归覆盖；指出新增测试末尾 Swift 具名参数顺序曾错误。负责人据其意见立即更正为 `isIncognito: false, replaceSummary: true`，重新读 diff/测试并运行全部静态检查。随后一次只验证该更正的 reviewer run `1d35f305-e39a-47df-9dea-c8f9f08292d9` 因 `Responses stream changed output item identity` 失败，未重试。最终文件已直接核验调用参数顺序与 DB 声明相符；最终独立复审证据的范围仅覆盖更正前，故不声称 reviewer 已确认更正后版本。源码和参数顺序由负责人检查；需解锁 XCTest 后实际编译运行验证。
- 最终检查（在参数修正后重跑）：`git diff --check` PASS（Git 另给 Shared 文件 CRLF 将于下次触碰时转 LF 的警告，无 whitespace error）；`python -X utf8 -B Tools/verify_swift_integrity.py` PASS（251 Swift files、3 targets、0 conflicts、0 unresolved members）；`python -X utf8 -B Tools/ci_guardrails.py` PASS（0 warning）。静态扫描未发现并曾漏掉测试具名参数顺序，故不可视作编译检查。
- 当前批次文件：生产 `Shared/AICognitiveMemoryDB.swift`、`App/Views/AI/ObsidianVaultGraphView.swift`；新增 `Tests/VaultNoteSummaryEditingTests.swift`。没有运行 XCTest/Python 单元测试、Swift/Xcode 编译、模拟器或设备验证；未提交、推送、发布或部署。
- 既有未闭环事项原样保留：认知记忆删除后独立 Vault 副本仍可能进入 AI 上下文；历史数据没有安全关联 ID，需后续单独设计，勿按标题/来源猜测级联删除。

### 2026-12-15 03:20 批次：Vault 摘要清空修复最终审阅

- 开工核对本交接、`git status --short`、`git diff --stat` 和完整源码 diff；保留全部已有修改与未跟踪文件，未重做此前落盘修复。当前时间由 session status 核实为 03:20（Asia/Shanghai）。旧夜班会话 `agent:supervisor:dashboard:798d3811-ef7b-41ad-9896-74274efd2efa` 状态为 failed；先前记录的 Claude CLI PID 36908、43224 已不在进程列表。相关 Lingxi 项目会话为 done/failed/timeout，没有运行中的产品写入批次。桌面 Claude GUI 仍运行，但非旧 CLI/夜班会话；本批无并发写入迹象。
- 本批仅完成上一批未闭环的修复后独立终审；reviewer 单次限时任务，run `93011212-28d3-4398-8ad6-e56cbaed59bf`，检查 `Shared/AICognitiveMemoryDB.swift`、`App/Views/AI/ObsidianVaultGraphView.swift`、`Tests/VaultNoteSummaryEditingTests.swift`，只读且未运行测试。结论：未发现可行动缺陷。数据库 INSERT 有 14 个绑定、ON CONFLICT 摘要条件另有第15个绑定，数量与次序一致；默认 `replaceSummary: false` 保留既有空摘要语义，详情编辑显式 `true` 可清空；回归用例覆盖默认保留、显式清空及正文保留。
- 检查：`git diff --check` 通过（无 whitespace error；Git 显示 `Shared/AICognitiveMemoryDB.swift` CRLF 将来触碰时转 LF 的提示）；`python -X utf8 -B Tools/verify_swift_integrity.py` 通过（251 Swift files、3 targets、0 conflicts、0 unresolved members）；`python -X utf8 -B Tools/ci_guardrails.py` 通过（0 warnings）。静态扫描和源码审阅不等于编译验证。
- 本批未改产品源码，仅追加本交接记录；未运行任何测试、Swift/Xcode 编译、模拟器或设备验证；无提交、推送、发布或部署。原有未提交与未跟踪内容保持不变。后续可按其他既定待办恢复；08:00 前若再开批，仍须先核对活动作者与仓库状态。

### 2026-12-15 06:41 批次：宿主上文变化时组合候选刷新

- 06:40 自动批次只读结束：它把当前 owner 会话因用户对话显示 `running` 误判为项目写入者，未改源码或交接。随后负责人核对当前会话仅做读/检查、无其他 Lingxi 写入者，保留全部既有差异。
- 根因：`Keyboard/KeyboardViewController.swift::textDidChange` 每次刷新宿主快照，却在本地仍有 `rawComposing` 或 `englishComposing` 时不比较刷新前后的 `documentContextBeforeInput`；宿主外部插入文本或光标上文变化后，候选语境可能继续使用旧快照，异步候选也可能在旧上文上完成。
- 修复：记录 `previousContextBefore` 并计算 `composingContextChanged`。在未切换输入框且已越过 `InputStabilityGuard.internalEditEchoWindow` 时，中文组合调用 `recomputeCandidates()` 推进候选代际，英文组合调用 `recomputeEnglishSuggestions()`；内部编辑回声仍受原保护窗约束，输入框切换仍走原有清理逻辑，闲置态刷新仍保留为原分支。
- 修改文件：`Keyboard/KeyboardViewController.swift`。负责人已读最终差异并核对 `InputStabilityGuard`、`performEdit`、快照失效、候选重算副作用；未运行测试、Swift/Xcode 编译、模拟器或设备验证。
- 静态检查：`git diff --check` 无 whitespace error（仅有既有 `Shared/AICognitiveMemoryDB.swift` CRLF 转换提示）；`python -X utf8 -B Tools/verify_swift_integrity.py` 通过（251 Swift files、3 targets、0 conflicts、0 unresolved members）；`python -X utf8 -B Tools/ci_guardrails.py` 通过（0 warning）。独立 reviewer `复核组合态上文刷新` 在90秒内超时，未形成独立终审结论，未盲目重派。
- 同步修正夜班调度提示：当前 owner 会话的 `running` 状态及其只读命令不再单独构成写入占用证据；仅活动写入子任务、明确指向 Lingxi 的进程或系统文件占用才阻止本批。任务仍为隔离会话、每20分钟、08:00截止、delivery none，读回配置已确认。
- 未提交、推送、发布或部署；认知记忆历史 Vault 副本关联问题仍未冒险修改。

### 2026-12-15 07:04 Batch: final review of composing-context refresh

- Startup checks: read the handoff and existing Git status/diff/stat; current time was 07:00 Asia/Shanghai. Existing changes were preserved and no product source was modified. Owner session `agent:supervisor:dashboard:d7c18b51-0f1d-47c3-be69-6a5cf31bcdc6` was `done`; there were no active subagents. Process searches found no command line pointing to Lingxi or the target file. Long-running Claude CLI PIDs 36908 and 43224 had no Lingxi path in their command lines, so their presence was not treated as a write lock. No target-file occupancy evidence was found.
- Author: supervisor. Only artifact written was this handoff entry; product source paths changed in this batch: none.
- Completed one bounded 90-second independent read-only review of the unfinished 06:41 change. Reviewer session `agent:reviewer:subagent:8e7645fe-7f34-42c1-b3e9-591522999480`, run `b4d8bfda-f2c2-4b42-a06c-83d42310235c`, completed in about 85 seconds. Scope: the `textDidChange` host-context refresh in `Keyboard/KeyboardViewController.swift` and necessary `InputStabilityGuard` / Chinese and English recomputation paths. Conclusion: no confirmed actionable defect. Review checked old/new snapshot comparison, host-field signature and the 0.45-second internal-edit echo threshold, Chinese generation increment and asynchronous result validation, and English recomputation using current context. Settings-refresh changes in the same file were outside this review. Limitation: real callback timing in host applications cannot be confirmed statically; context changes within the 0.45-second protection window remain suppressed by existing policy.
- Final checks: reread the final diff for `Keyboard/KeyboardViewController.swift`; `git diff --check` reported no whitespace errors, with only the existing CRLF-to-LF notice for `Shared/AICognitiveMemoryDB.swift`; `python -X utf8 -B Tools/verify_swift_integrity.py` passed (251 Swift files, 3 Xcode targets, 0 conflicts, 0 unresolved members); `python -X utf8 -B Tools/ci_guardrails.py` passed (0 warnings). No tests, Swift/Xcode build, simulator, or device verification were run; static checks do not establish build or runtime behavior.
- No commit, push, publication, or deployment. All pre-existing modified and untracked content remains intact. The cognitive-memory Vault mirror issue remains unresolved; no cascade deletion was inferred from title or source. Start no new work at or after 08:00.

### 2026-12-15 07:20 批次：候选栏自适应宽度静态审阅

- 开工由 session status 核实当前时间为 07:20（Asia/Shanghai）；读取本交接及输入体验路线，核对 `git status --short`、`git diff --stat` 和相关源码差异。既有修改、未跟踪挑战集/数据库/说明文件完整保留，未重做已落盘修复。owner 会话当时已结束、无活动子任务；进程命令行未发现指向 Lingxi 或目标文件的活动写入者。两个长期 Claude CLI 的命令行不含 Lingxi/目标路径，未据此判定占用；无文件占用证据。
- 单一目标：审阅日常输入链路中已存在的 `Keyboard/UI/CandidateBarView.swift` 候选自适应宽度差异，检查候选标题测量、最小/最大宽度、滚动内容范围、stackView 按钮池复用时释放隐藏按钮宽度约束，以及字号/主题更新。作者：supervisor（本批未写产品源码）。负责人静态检查未确认可由源码证明的缺陷；这仅是源码审阅，不代表 Auto Layout 真机表现。
- 仅派一个 reviewer 对 `Keyboard/UI/CandidateBarView.swift` 及必要上下文做只读独立终审，run `16f8bac7-cdd6-43f7-ae0b-148f5fc6c5b1`，90 秒后 timeout，返回“5 tool call(s) made without visible output”，没有形成审阅结论。依约未重派；该文件的独立终审仍待后续批次恢复。
- 静态检查：`git diff --check` 通过（无 whitespace error；仅提示既有 `Shared/AICognitiveMemoryDB.swift` CRLF 将来触碰时转 LF）；`python -X utf8 -B Tools/verify_swift_integrity.py` 通过（251 Swift files、3 Xcode targets、0 conflicts、0 unresolved members）；`python -X utf8 -B Tools/ci_guardrails.py` 通过（0 warnings）。
- 本批未修改产品源码；未运行测试、编译、模拟器或设备验证。无提交、推送、发布或部署；所有既有未提交与未跟踪内容保持不变。后续可先恢复该候选栏独立终审；不得将 reviewer timeout 记为通过。08:00 停止启动新任务。

### 2026-12-15 07:40 批次：候选栏自适应宽度独立终审

- 开工由 `session_status` 核实时间 07:40（Asia/Shanghai）；读取本交接与日常输入路线，检查 `git status --short`、`git diff --stat` 和 `Keyboard/UI/CandidateBarView.swift` 最终差异。所有既有修改和未跟踪数据/说明均保留；未重做修复。当前 owner 会话状态不作为写入证据；会话列表无活动产品写入子任务，进程查询唯一命中的是本批自身的 PowerShell 检查命令，没有发现明确指向 Lingxi/目标文件的其他写入进程。无系统文件占用证据。
- 作者：supervisor；本批产品源码修改路径：无。单一目标为完成上一批未结的候选栏宽度最终审阅。
- 取回上一批 reviewer run `16f8bac7-cdd6-43f7-ae0b-148f5fc6c5b1` 的历史：已读差异、源码和基线，并检查测量用法，但在 90 秒处 timeout，没有审阅结论。本批仅再委派一次有界只读审阅：reviewer session `agent:reviewer:subagent:1d3ebc33-6990-4e07-844c-531279c59d80`，run `3af84112-f46d-4ec9-ba45-1e3176dc81a5`，约 35 秒完成。范围仅 `Keyboard/UI/CandidateBarView.swift` 及必要的 `TopToolbarView.swift` 布局调用上下文；审阅结论：未发现可确认缺陷。核对属性/普通标题测宽、当前字号、内容边距和视口宽度上限，布局更新及隐藏/重新显示时宽度约束停用/恢复，按钮点按与长按处理器仍保留。
- 最终静态检查：`git diff --check` 通过、无 whitespace error；Git 仅提示既有 `Shared/AICognitiveMemoryDB.swift` CRLF 将来触碰时可能转 LF。`python -X utf8 -B Tools/verify_swift_integrity.py` 通过（251 Swift files、3 Xcode targets、0 conflicts、0 unresolved members）；`python -X utf8 -B Tools/ci_guardrails.py` 通过（0 warnings）。
- 未改产品源码；未运行测试、Swift/Xcode 编译、模拟器或设备验证。审阅和扫描均为静态检查，不证明 UIKit 运行时布局或触摸表现。无提交、推送、发布或部署；既有未提交与未跟踪内容保持原状。认知记忆历史 Vault 镜像关联问题仍未处理，未按标题或 source 猜测级联删除。07:40 本批结束，不再启动第二目标；08:00 后停止夜班任务。

### 2026-12-15 07:55 批次：截止前状态复核与收尾

- 开工由 `session_status` 核实当前时间为 07:55（Asia/Shanghai）；读取本交接，检查 `git status --short`、`git diff --stat`、相关最终差异、进程与会话。所有既有未提交/未跟踪内容保持不变，未重做已落盘修复。
- 当前 owner 会话 `agent:supervisor:dashboard:d7c18b51-0f1d-47c3-be69-6a5cf31bcdc6` 虽显示 running，但仅因用户对话不能作为外部写入证据；会话列表未见活动的 Lingxi 产品写入子任务，进程查询仅命中本批 PowerShell 检查命令，未发现命令行明确指向 Lingxi 或目标文件的其他进程。未杀进程，未启动新任务。
- 本批单一目标为确认上一批候选栏最终审阅已完成并在 08:00 前收尾；07:40 记录的 reviewer `3af84112-f46d-4ec9-ba45-1e3176dc81a5` 已给出“未发现可确认缺陷”的独立只读结论，本批不重复派审阅。最终差异抽查覆盖 `Keyboard/UI/CandidateBarView.swift` 与 `Keyboard/KeyboardViewController.swift`；`git diff --check` 无 whitespace error，仅保留既有 `Shared/AICognitiveMemoryDB.swift` CRLF 转换提示。
- 本批产品源码修改路径：无。未运行测试、Swift/Xcode 编译、模拟器或设备验证；未执行新的完整静态扫描，沿用 07:40 最终依据：`verify_swift_integrity.py` 通过（251 Swift files、3 Xcode targets、0 conflicts、0 unresolved members），`ci_guardrails.py` 通过（0 warnings）。静态检查不等于编译或运行时验收。
- 无提交、推送、发布或部署。08:00 停止新任务；认知记忆历史 Vault 镜像关联问题仍未处理，未按标题或 `source` 猜测级联删除。

### 2026-12-15 08:01 批次：键盘布局与触控设备验收矩阵

- 开工由 `session_status` 核实时间为 08:01（Asia/Shanghai）；确认当前 Lingxi 自动化任务仍启用，保存的任务描述为持续执行至用户暂停/停止或任务禁用。此前日志中的 08:00 夜班截止与本次当前有效调度指令不一致，本批按当前指令继续；未更改自动化配置。
- 核对 `git status --short`、`git diff --stat`、完整已有源码差异及路线文档；所有既有未提交/未跟踪文件保留，未重做已落盘修复。进程查询只命中本批自身检查命令，无明确指向 `D:\Lingxi` 或目标文件的外部活动写入进程。会话列表发现两项由 owner 会话启动的活动 reviewer 只读调查：`agent:reviewer:subagent:404f322c-f69b-470b-ad99-8f3b4831b058`（布局/触控，正在核对 T9 侧栏滚动高度与触点坐标）及 `agent:reviewer:subagent:ce393e98-4161-4a40-87a0-3a29d81abcd5`（输入链路，正在核对空格/退格和候选提交流程）。其历史明确为调查/只读，未对目标文档写入；记录为进行中并避免重复派发，未杀进程或子任务。
- 单一目标：为路线 A/C 创建可复现的键盘布局与触控设备验收记录表。作者/唯一写入者：supervisor。新增精确路径 `docs/superpowers/plans/2026-12-15-keyboard-device-acceptance-matrix.md`。内容包括设备/系统与源码构建登记、QWERTY/T9/左右手单手/窄屏大字/横屏 VoiceOver/长候选场景脚本、基线与单变量候选对照、误触/可达性/主观舒适度记录及缺陷复现模板；T9 合成序列写为 `64426`。机型、iOS 版本及验收结果留待真实设备填写，没有声称通过。
- 写入前证据：`docs/ADAPTIVE_TYPING_VALIDATION.md` 的 Required release validation 仍明确窄屏/方向/布局/无障碍真机检查未完成；`docs/superpowers/plans/2026-12-14-input-experience-reset.md` 的 A/C 阶段和下一轮交付要求设备矩阵、边界组合、安装记录与单变量对照。新矩阵不实施设备验收，也不扩大测试授权；不收集私人输入。
- 检查：人工读取新增 Markdown 全文（93 行）；`git diff --check` 退出 0、无 whitespace error，Git 仅提示既有 `Shared/AICognitiveMemoryDB.swift` CRLF 将来触碰时转 LF。注意新文件尚未被 Git 跟踪，故 `git diff --check` 本身不覆盖其内容；已直接检查完整文件。`python -X utf8 -B Tools/verify_swift_integrity.py` 通过（251 Swift files、3 Xcode targets、0 conflicts、0 unresolved members）；`python -X utf8 -B Tools/ci_guardrails.py` 通过（0 warnings）。
- 未改产品源码；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。静态脚本结果不证明编译或 UIKit/VoiceOver 运行表现。无提交、推送、发布或部署。历史认知记忆 Vault 镜像仍缺可靠关联 ID，未按标题或 `source` 猜测级联删除。

### 2026-12-15 08:09 批次：单手侧栏窄屏压键与空格撤销入口

- 用户明确将持续改进授权延长至另行暂停/停止。持续自动化已读回确认全天每20分钟执行、无08:00截止；08:00一次性收尾任务已禁用。08:00自动批次已成功完成，新增设备布局/触控验收矩阵，未碰本批目标文件。
- 输入链路 reviewer 只读调查发现：空闲态点选预测/建议候选后，会建立“撤销插入”记录；再按普通空格或双空格触发标点，会改变宿主正文后缀但 `handleSpaceTap` 未清除该记录，因此撤销按钮短暂仍显示，点按后被安全校验拒绝。修复：在普通宿主空格/双空格处理前调用 `clearUndoBuffer()`；组合态候选提交通路提前返回，仍由 `commitCandidate` 保留本次选词撤销。精确文件：`Keyboard/KeyboardViewController+InputAndCandidates.swift`。新增功能未扩展至 AI 草稿/翻译路径。
- 布局 reviewer 静态测量确认：旧320pt阈值下，宽320pt、48pt侧栏时网格264pt，按 QWERTY 首行公式键宽约21.65pt；319pt回退全宽时约27.2pt，跨阈值变宽反而变窄。修复：`Shared/KeyboardHandednessLayout.swift` 新增 `minimumOneHandedWidth = 400`；低于400pt优先全宽键区，400pt启用单手侧栏。QWERTY 在默认间距下400pt边界约28.75–28.95pt；最大间距偏好下会略小，此为近似基线而非绝对保证。T9继续共用相同门槛和几何。
- 测试：修改 `Tests/KeyboardHandednessLayoutTests.swift`，覆盖320/375/393/399.9回退与400启用，并按实际 QWERTY 默认横向 padding/列间距公式直接断言键宽； reviewer 指出原比较断言未覆盖实际字母键宽后已修正。新增测试只写未运行。空格撤销路径没有可独立验证控制器的既有单元测试，本批未加 UIKit 控制器测试。
- 作者：supervisor 为全部三份目标文件唯一写入者；输入链路调查 reviewer、布局调查 reviewer及阈值 reviewer 均只读。布局阈值独立 reviewer run `0d63731d-a58d-4aa6-a26d-d3e9de1cc7ab` 结论：实现未见明确缺陷，400pt近似匹配默认 QWERTY 公式，T9共用几何正确；指出键宽测试不足，已依建议强化。
- 静态检查（最终测试文件强化后重跑）：`git diff --check` 无 whitespace error，仅有既存 `Shared/AICognitiveMemoryDB.swift` CRLF转换提示；`python -X utf8 -B Tools/verify_swift_integrity.py` 通过（251 Swift files、3 Xcode targets、0 conflicts、0 unresolved members）；`python -X utf8 -B Tools/ci_guardrails.py` 通过（0 warnings）。
- 未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；未提交、推送、发布或部署。实际键盘命中目标/舒适度仍需按既有矩阵在设备验证。历史认知记忆 Vault 副本关联问题仍未修改，未按标题或 `source` 猜测级联删除。

### 2026-12-15 09:20 Batch: close the input undo lifecycle handoff

- Startup: read the handoff, Git status/stat, and complete target-file diff. The 08:20 run summary said its undo-entry fix had landed but its handoff was delegated and unverified; the latest log ended at 08:09. Read this automation session history once; it did not contain the prior child-session ending. Git confirms the existing diff in `Keyboard/KeyboardViewController+InputAndCandidates.swift` includes clearing stale undo state before ordinary space, Return, and host Backspace, plus the existing idle-candidate insertion undo behavior. All existing modified and untracked files were preserved; no product change was repeated. No active subtask or other process clearly targeting Lingxi/the file was found (the process query only matched this batch's own check command).
- Author: supervisor. Only file written by this batch: this handoff log. No product source was written in this batch. Verified production path: `Keyboard/KeyboardViewController+InputAndCandidates.swift`. Root cause: ordinary space/double-space punctuation, Return/send, and host Backspace can change host text and invalidate the suffix check for an earlier idle-candidate insertion, while its undo entry may remain visible. The existing fix clears that entry before these ordinary host edits. Composition-space returns through candidate commit first; new committed text can establish its own undo record. The ordinary-space fix is already recorded at 08:09; this batch verified the Return and Backspace changes are also present and did not add them again.
- Checks: read the three call-site contexts and the corresponding final Git diff; `git diff --check` exited 0 (only the existing `Shared/AICognitiveMemoryDB.swift` CRLF-to-LF notice); `python -X utf8 -B Tools/verify_swift_integrity.py` passed (251 Swift files, 3 Xcode targets, 0 conflicts, 0 unresolved members); `python -X utf8 -B Tools/ci_guardrails.py` passed (0 warnings).
- No XCTest, Swift/Xcode build, simulator, or device verification was run. Static checks do not establish build or runtime behavior. The prior run's full independent review result could not be recovered from history, so no reviewer sign-off is claimed. No commit, push, publication, or deployment. No new blocker. All other pre-existing modified and untracked content remains unchanged.

### 2026-12-15 09:42 ????????????????

- ???supervisor???????????????`git status --short` ??????????? `session_status` ???09:42?Asia/Shanghai???? 09:00 ????????????????? run history ???????????????????????/???????????????????? reviewer ????? pending???? session key ????????? reviewer ???
- ????????? `handleDeleteBackward` ????????????????????????????`Keyboard/KeyboardViewController+InputAndCandidates.swift` ???? `clearUndoBuffer()`????????????`performEdit` ???????????? `KeyboardUndoHistory` ? `removeInserted` ????????????????? `git diff` ??????????????????????????????????
- ?????????????????????? Git ????????????????????????????`git diff --check` ? Swift ???????????????????????????????
- ??? XCTest?Swift/Xcode ?????????????? reviewer ?????????????????????????????????????????????????

### 2026-12-15 09:42 批次补记：撤销隔离修复与审阅结果

- 更正：紧邻上一条的乱码 09:42 占位内容来自自动化失败时的未完成交接，不作为有效记录；自动化 run `1797298800020` 状态为 error，错误是 `Session History failed`。
- 本批源代码唯一写入者为 supervisor，改动 `Keyboard/KeyboardViewController+ChromeAndEditing.swift` 与 `Keyboard/KeyboardViewController+CommitAndTranslate.swift`。切入 AI 面板/草稿/翻译时清除旧撤销；内部模式隐藏撤销按钮并在执行函数拒绝撤销。缓存审计 reviewer 未发现已确认漏键，未改缓存。
- reviewer `复核内部模式撤销隔离` 超时且无可见审查结论，故不声称通过。负责人已检查最终两处调用路径和保护条件。
- 检查通过：`git diff --check`；`python -X utf8 -B Tools/verify_swift_integrity.py`（251 files、3 targets、0 conflicts、0 unresolved members）；`python -X utf8 -B Tools/ci_guardrails.py`（0 warnings）。未运行 XCTest、编译、模拟器或设备验收。无提交、推送、发布或部署。

### 2026-12-15 10:00 批次：内部输入模式撤销隔离复核

- 作者：supervisor。开工读取交接、输入体验路线、`git status --short`、`git diff --stat` 及完整工作区差异；所有未提交与未跟踪内容均保留，无重做或覆盖。会话索引中上批 `复核内部模式撤销隔离`（reviewer `agent:reviewer:subagent:21a04402-b3e0-4d21-b959-6a5cf31bcdc6`）为 timeout。按要求只回收一次 history：确认该次只读审阅已读目标 diff 和部分状态路径，随后请求超时，没有结论。目标生产改动仍精确落在 `Keyboard/KeyboardViewController+ChromeAndEditing.swift`、`Keyboard/KeyboardViewController+CommitAndTranslate.swift`，与 09:42 补记一致；本批未改产品源码。
- 单一目标：复核 AI/草稿/翻译内部输入态不暴露或执行宿主文本撤销。负责人沿状态路径核对：切至 `.ai`、存在 `aiPromptDraft` 或处于翻译态时清除撤销；翻译模式切换时清除旧记录；toolbar 仅在非 AI/草稿/翻译状态显示撤销；`restoreUndoBuffer()` 对内部态提前清除并返回。AI/翻译结果写入宿主后的新插入撤销通过正常插入路径重建。未从源码审阅确认新缺陷。
- 本批另派一次最长90秒只读 reviewer `agent:reviewer:subagent:472f2dd6-94af-422a-a505-e028a3ec19e1`（run `22cf0b48-89ec-4965-b8dc-6e91cf7bb912`）。该 reviewer 最终超时，工具侧仅有“5次调用、无可见输出”；之前唯一一次 history 检查只见 diff 与调用路径读取，没有结论。未等待或重派，故不计独立审阅通过。负责人源码复核和静态检查完成。
- 最终检查：`git diff --check` 退出0、无 whitespace error（仅提示两份目标文件既有 CRLF 将来可能转 LF）；`python -X utf8 -B Tools/verify_swift_integrity.py` 通过（251 Swift files、3 Xcode targets、0 conflicts、0 unresolved members）；`python -X utf8 -B Tools/ci_guardrails.py` 通过（0 warnings）。
- 未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；静态检查不能验证运行时按钮时序及宿主回调。无提交、推送、发布或部署。阻塞/待验：独立 reviewer 本批未形成结论；设备矩阵仍待真实设备执行。其他既有工作区差异不属于本批并保持原样。

### 2026-12-15 10:28 批次：光标移动清除过期撤销入口

- 开工先读取本交接、路线文档、Git 状态与完整相关 diff；上批 10:00 自动化运行记录显示 `succeeded`（耗时约 5分47秒），交接确认已收尾。它的独立 reviewer 超时且未有结论，按交接如实保留，不重派。当前会话列表中运行中的 reviewer 属于其他项目；进程检查未发现命令行明确指向 Lingxi/目标文件的外部写入者。全部既有未提交与未跟踪内容保留。
- 根因证据：`Keyboard/KeyboardViewController+EventDispatch.swift` 的 QWERTY/T9 轨迹板光标步进，以及 `Keyboard/KeyboardViewController+CommandsAndEditPad.swift` 的左右快捷光标、编辑面板方向和行首/行尾移动，均调用宿主 `adjustTextPosition`，但之前只清除 `lastSelectionUndo` 或不清理撤销历史。宿主光标上下文改变后，旧撤销记录仍可显示；`KeyboardUndoHistory.popValid` 依据当前光标前文后缀拒绝执行，造成过期撤销入口。
- 作者/唯一写入者：supervisor。仅修改两个生产文件：`Keyboard/KeyboardViewController+EventDispatch.swift` 与 `Keyboard/KeyboardViewController+CommandsAndEditPad.swift`。对实际光标移动在调用代理前清除撤销历史；行首/行尾距离为 0 时不清除。未改候选上屏内部的自动配对括号光标定位。
- 最终 diff 已逐段审阅，改动仅落于上述显式光标移动路径。检查：`git diff --check` 退出 0、无 whitespace error；仅有工作区既存三个 CRLF 转 LF 提示。`python -X utf8 -B Tools/verify_swift_integrity.py` 通过（251 Swift files、3 Xcode targets、0 conflicts、0 unresolved members）；`python -X utf8 -B Tools/ci_guardrails.py` 通过（0 warnings）。
- 未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；未增加测试。静态检查不能验证宿主光标回调与工具栏实时表现。无提交、推送、发布或部署。未确认其他阻塞；设备验收仍依赖可用 macOS/Xcode 与真实设备。

### 2026-12-15 10:47 批次：成对标点光标移动后的宿主快照失效

- 作者/唯一写入者：supervisor。开工读取交接、输入体验路线、Git 状态/stat 和上批两个生产文件的完整 diff。10:28 交接和本任务提供的上一批成功结果一致，光标移动撤销修复已经落盘，无缺失收尾证据，未重复实施。全部既有未提交与未跟踪内容保留。运行时快照没有活动 exec/子任务；只读进程清单中的 Claude CLI 命令行不指向 Lingxi 或目标文件，不据此阻止写入。首次只读批量命令在30秒超时，没有产品写入；随后将源码读取与限时进程枚举分开完成，未杀任何 Claude 进程。

- 本批唯一最终生产改动：D:\Lingxi\Keyboard\KeyboardViewController+CommitAndTranslate.swift 的 insertFinalText。根因：原代码在配对标点分支调整宿主光标后，仍把整段 inserted 追加到 hostSnapshot.beforeInput。例如插入括号对后实际光标在左括号后，本地上文却包含右括号；越过已有闭括号时 inserted 为空，本地上文又遗漏刚越过的闭括号。activeContextBeforeCursor 复用有效快照，可能把错误上文传给后续标点和候选计算。

- 修复：用 movedCursorForPairing 标记三条实际光标移动分支（越过已有闭括号、成对字符串置中、开括号自动补全置中）；performEdit 返回后使快照失效，后续读取沿既有 ensureHostSnapshot 路径重新获取宿主上文。普通插入继续原有快照追加路径，内部草稿/翻译提前返回语义不变。同文件已有内部模式撤销隔离修改完整保留。本批曾尝试在 InputAndCandidates 的配对连删处失效快照；最终审查确认该处从光标前文只移除左括号的原有递减正确，已完整撤回本批尝试，最终 diff 仅含原有修改，未将其列为修复。

- 验证：负责人逐段阅读最终目标 diff，并复核 InputAndCandidates 的最终差异仍仅为既有撤销修复；三项检查于 2026-12-15 10:47 执行且全部通过：git diff --check 退出0（仅有工作区既存三个 CRLF 转 LF 提示）；python -X utf8 -B Tools/verify_swift_integrity.py 通过（251 Swift files、3 Xcode targets、0 conflicts、0 unresolved members）；python -X utf8 -B Tools/ci_guardrails.py 通过（0 warnings）。本批未委派助手，采用具体静态检查和负责人源码核对，未声称有独立 reviewer 结论。

- 未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；未新增测试。静态扫描不能验证宿主代理的异步回调时序。待授权设备验证：空上下文自动补全左括号、直接插入一对括号、越过右侧已有闭括号后连续输入中文/英文及标点，检查当前光标前文和候选；并对照普通插入仍正常。源码改动完成，无新代码阻塞，运行验收仍依赖可用 macOS/Xcode 和设备及新授权。无提交、推送、发布或部署；历史 Vault 镜像缺可靠关联 ID 的问题保持未处理。

- 10:48 收尾补充：上条首次检查的实际工具时间为10:46:20，10:47为交接写入时间。收尾 stat 发现本批期间另有来源修改了 Keyboard/Engine/CandidateService.swift 与 Tests/CandidateServiceTests.swift（缓存 key 新增其余六项模糊拼音选项及对应回归）；这两个路径不是本批写入范围，已只读核对并保留，不认领其实现或独立审阅。02:47:50 UTC（10:47:50 Asia/Shanghai）对最新工作区重跑 git diff --check、Swift integrity（251 files/3 targets/0 conflicts/0 unresolved members）、guardrails（0 warnings），均通过。目标 CommitAndTranslate 源码 SHA-256 与此前检查一致；静态检查后未再改源码。交接由本作者直接写入，并验证原日志字节前缀完整、UTF-8可读。

### 2026-12-15 10:50 批次：候选缓存键补齐全部模糊音选项

- 作者/唯一写入者：supervisor。先核对 10:40 自动化已结束（job `lastRunStatus=ok`），并读到其 10:47/10:48 交接；自动化明确记录 `CandidateService.swift` 与 `CandidateServiceTests.swift` 不是它的写入范围，现由本批完成该缓存键修复。保留所有既有未提交/未跟踪差异。
- 根因：`Shared/LingxiSettings.swift::FuzzyPinyinOptions` 共 16 个字段，而 `CandidateRequest.cacheKey` 只编码了前10项。`PinyinEngine` 的 `fuzzyVariants`/模糊配置掩码使用 `ianIang`、`uanUang`、`unOng`、`anAi`、`unIong`、`engOng` 等其余6项；用户切换这些模糊音设置时可与旧 key 碰撞，复用旧候选。
- 修复：`Keyboard/Engine/CandidateService.swift` 将剩余6项追加到 key；`Tests/CandidateServiceTests.swift` 新增 `testCacheKeyIncludesEveryFuzzyPinyinOption`，逐个开启16项并断言每个 key 均区别于默认配置。该测试只新增、未运行。
- 独立 reviewer `复核完整模糊音缓存键` 超时且没有可见结果，不计为审阅通过。负责人复核 `PinyinEngine.swift` 中遗漏选项的实际消费点、完整 key 与测试逐项列表；未发现 key 字段缺漏。
- 静态检查通过：`git diff --check`；`python -X utf8 -B Tools/verify_swift_integrity.py`（251 Swift files、3 Xcode targets、0 conflicts、0 unresolved members）；`python -X utf8 -B Tools/ci_guardrails.py`（0 warnings）。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；静态检查不等于运行验证。未提交、推送、发布或部署。

### 2026-12-15 11:00 批次：个性化词项变更同步失效异步候选缓存

- 作者/唯一写入者：supervisor。开工先读交接、输入体验路线和 Git 状态/差异；上一批 10:50 自动化结果为成功，交接记录缓存键修复及三项静态检查已完成，本批未重做。进程检查未发现命令行指向 Lingxi 或目标文件的活动写入者；保留所有既有未提交与未跟踪内容。
- 根因证据：`forgetWord` 与 `pinWord` 在 `Keyboard/KeyboardViewController+EventDispatch.swift` 修改用户词库后只调用 `engine?.invalidateCache()`，未清理用于长组合输入的 `CandidateService` 缓存。紧邻的选词学习路径已经调用 `invalidateEngineAndCandidateCaches()`，该统一入口同时清理同步引擎和异步候选服务缓存；所以这两条个性化变更路径存在不一致，后续长输入可复用变更前的候选排序。
- 修复：将忘记词及固定/取消固定后的缓存刷新改为统一入口；仍保留原有 `recomputeCandidates()` 调用。唯一产品源码文件：`Keyboard/KeyboardViewController+EventDispatch.swift`。最终 diff 同时含有此前已存在的光标撤销修复；本批只新增上述两处调用。
- 检查：逐段审阅目标文件最终 diff；`git diff --check` 退出 0（仅报告既有三个文件 CRLF 将来可能转 LF 的提示）；`python -X utf8 -B Tools/verify_swift_integrity.py` 通过（251 Swift files、3 targets、0 conflicts、0 unresolved members）；`python -X utf8 -B Tools/ci_guardrails.py` 通过（0 warnings）。
- 未验证/阻塞：未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；静态检查不能验证异步时序与实际候选刷新。未新增回归用例。未提交、推送、发布或部署。

### 2026-12-15 11:20 ?????????/???????????

- ??/??????supervisor???????????????? Git ??/diff/stat?11:00 ???????????????????????????????????? exec ??????????????????? D:\Lingxi ?????????????????? Claude CLI ????????????????????????????????
- ?????`reloadConfigurationIfNeeded()` ??? `user_dict.sqlite` ? `-wal` ??????????????????? `engine?.invalidateCache()` ? `candidateService.invalidateCache()`?? `CandidateService.invalidateCache()` ??????????????? SQLite ??????????????/??????????????????????????????/?????????
- ?????????? `Keyboard/KeyboardViewController.swift`??????????????????????????????? `engine?.releaseMemory()` ??? SQLite ?????????????????????????????????????????????????????????????????
- ??????????? reviewer ??? `agent:reviewer:subagent:d2a5751e-e8a6-4377-9363-c6b99b40e735`?run `2c5874a6-d5ad-478f-8e9b-3df520056164`?????????? history??????????????????????????????????????????????????? diff ??????
- ???????????`git diff --check` ?? 0?? whitespace error?????????? CRLF ? LF ???`python -X utf8 -B Tools/verify_swift_integrity.py` ???251 Swift files?3 Xcode targets?0 conflicts?0 unresolved members??`python -X utf8 -B Tools/ci_guardrails.py` ???0 warnings??
- ???/?????? XCTest?Swift/Xcode ???????????????????? SQLite ?????????????????????????????????????????????? Vault ???????????????? source ???????


### 2026-12-15 11:52 批次：词库刷新候选失效顺序修正

- 作者/唯一写入者：supervisor。开工读取交接、路线、Git 状态/stat 与相关差异；保留所有既有未提交和未跟踪内容。运行历史回收确认 11:20 上一批已明确超时（run 耗时 720392 毫秒、状态 failed、错误 cron: job execution timed out (last phase: model-call-started)），其交接正文因编码损坏已不可读；不重做，也不把损坏占位当有效结论。前一次成功批次确已修改 Keyboard/KeyboardViewController.swift，但当前工作区没有 engine?.releaseMemory()，说明该行未留在最终工作区，本批不盲目补写。
- 回收上一批 reviewer 子会话 agent:reviewer:subagent:d2a5751e-e8a6-4377-9363-c6b99b40e735 的可见结果一次：run 2c5874a6-d5ad-478f-8e9b-3df520056164 已形成明确结论，判定未通过，P1 指出词库刷新时 Task { await candidateService.invalidateCache() } 是异步无界任务，可能在词库页缓存释放前继续命中旧候选缓存；P2 指出用户词库释放本身在串行队列异步执行，若必须确定落盘顺序需另加同步入口。
- 本批只修正 P1 的顺序不确定性：在 reloadConfigurationIfNeeded() 的 user_dict.sqlite 与 WAL 戳变化分支，将候选服务失效由异步 Task 改为 candidateService?.invalidateCache() 同步调用，随后保持既有引擎失效路径；不扩大到内存警告路径，也未引入新的同步词库释放 API，因此不声称解决 P2。唯一生产源码文件：Keyboard/KeyboardViewController.swift，最终 diff 中本批新增内容仅此一处。
- 检查：负责人已逐段阅读目标文件最终 diff；git diff --check 退出 0、无 whitespace error（仅有工作区既存三个 CRLF 转 LF 提示）；python -X utf8 -B Tools/verify_swift_integrity.py 通过（251 Swift files、3 Xcode targets、0 conflicts、0 unresolved members）；python -X utf8 -B Tools/ci_guardrails.py 通过（0 warnings）。
- 未验证/阻塞：未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；静态检查不能验证 SQLite 刷新时序、候选任务调度和实际输入表现。未新增回归用例。未提交、推送、发布或部署。历史 Vault 镜像缺可靠关联 ID 的问题保持未处理，不按标题或 source 猜测删除。

### 2026-12-15 12:20 批次：补记 11:40 词库刷新内存释放回退

- 作者/唯一写入者：supervisor。本批仅补记交接日志；未修改生产源码，也未触碰其他既有未提交/未跟踪文件。
- 核验结果：`Keyboard/KeyboardViewController.swift::reloadConfigurationIfNeeded()` 的词库戳变化分支当前仅执行 `engine?.invalidateCache()` 与同步 `candidateService?.invalidateCache()`；其中没有 `engine?.releaseMemory()`。该文件其他 `releaseMemory()` 命中位于桥接令牌导入及 `didReceiveMemoryWarning()` 路径，与词库刷新分支无关。当前 diff 显示词库刷新候选失效顺序修正已落盘，11:52 条目已记录该修正和静态检查；此前 11:40 批次移除 11:20 加入的刷新期 `engine?.releaseMemory()`、完成静态检查但未成功写入交接的收尾现已补齐，不重复改源码。
- 本批检查：读取日志末尾、`git status --short`、`git diff --stat` 及工作区差异；针对控制器执行 `rg` 与 `git diff -- Keyboard/KeyboardViewController.swift` 核验。没有运行检查脚本；本批没有源码变化，11:40 与 11:52 的静态检查结果沿用其已有记录，不声称本批重跑。
- 未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。未提交、推送、发布或部署。下一步：后续批次按既有优化流程核对当时最新日志和差异，选择新的最小目标；不要重新加入词库刷新路径的 `engine?.releaseMemory()`。
### 2026-12-15 12:40 批次：候选栏宽度改动只读复核

- 作者/唯一写入者：supervisor。本批按要求先核对日志末尾、`git status --short`、`git diff --stat` 与光标撤销目标差异；确认 12:20 条目已补齐 11:40 的 `releaseMemory()` 回退交接，当前 `reloadConfigurationIfNeeded()` 词库刷新路径未包含该调用，不重复修改。工作区既有未提交/未跟踪文件全部保留。
- 本批只读目标：`Keyboard/UI/CandidateBarView.swift` 候选按钮自适应宽度及布局缓存改动。检查 `Shared/CandidateBarLayoutCache.swift` 和按钮池生命周期：缓存键包含尺寸、候选内容签名与字号；候选签名变化会重载按钮并请求布局；候选减少时隐藏复用按钮会解除显式宽度约束。未发现有静态证据支持的新增缺陷，因此没有源码改动，也未把计划中待设备验证项声称为已验收。
- 本批未运行检查脚本；无源码变化，未重跑静态检查。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。候选宽度在窄屏、大字及 VoiceOver 下的实际表现仍待设备验收；精确下一步：在授权的 iOS 设备上按 `docs/superpowers/plans/2026-12-14-input-experience-reset.md` 的窄屏+大字及横屏+VoiceOver组合验证候选可读性、截断与点击区域，并记录观察结果。
- 未提交、推送、发布或部署。历史 Vault 镜像仍缺可靠关联 ID，禁止按标题或 source 猜测级联删除。

### 2026-12-15 13:00 批次：完整用户词库导出现状核对

- 作者：supervisor。本批仅只读核对并写入本交接日志；未修改生产源码、测试或其他既有未提交/未跟踪文件。启动时已读取日志末尾、`git status --short`、`git diff --stat` 和上批光标撤销目标差异；12:20 已补记 11:40 `releaseMemory()` 回退，12:40 候选栏宽度只读复核已落盘。
- 本批极小目标为确认现有工作区中的完整词库导出改动是否正确且是否已有交接。现状证据：`Shared/UserLexicon.swift::allEntries(limit:)` 将传入的 `limit` 绑定至 SQLite `LIMIT ?`；当前未交接的差异把 `exportTSV()` 从 `allEntries(limit: 5000)` 改为 `allEntries(limit: -1)`，SQLite `LIMIT -1` 表示不限制返回条数。未跟踪的 `Tests/UserLexiconExportTests.swift` 构造并往返 5,001 条记录，断言导出行数与再导出文本一致。
- 以上源码及测试差异在本批开始时已存在，Git 不提供工作区内作者归属；本批不认领实现或测试作者身份，也未覆盖它们。该具体差异在此前已读交接末尾未找到记录。未运行 XCTest、Swift/Xcode 编译、静态检查或设备验收；现有测试断言尚未执行，不能视为验证通过。未提交、推送、发布或部署。
- 精确下一步：新批次先核对最新状态；由明确的单一作者只读检查 `Shared/UserLexicon.swift` 导出/导入格式及 `Tests/UserLexiconExportTests.swift` 的 5,001 条断言和 target 纳入情况，再按授权执行非 XCTest 静态检查。若需源码修复，限定单个生产文件并先确定该文件的唯一作者；不得重复添加当前 `LIMIT -1` 改动。
### 2026-12-15 13:20 批次：完整词库导出修复只读复核

- 作者：supervisor（本批唯一写入者）。启动时读取交接末尾、`git status --short`、`git diff --stat` 与当前差异；确认 13:00 条目要求只读检查 `Shared/UserLexicon.swift` 导出和 `Tests/UserLexiconExportTests.swift` 的 5,001 条断言，并未重复此前修复。保留所有既有未提交和未跟踪内容，本批未改源码或测试。
- 根因/实现证据：`Shared/UserLexicon.swift::allEntries(limit:)` 将 limit 绑定到 SQL `LIMIT ?`；`exportTSV()` 调用 `allEntries(limit: -1)`，SQLite 的负一 LIMIT 表示不设行数上限。`Tests/UserLexiconExportTests.swift::testExportRoundTripsMoreThanFiveThousandEntriesWithoutTruncation` 创建 5,001 条输入，断言导出行数、重新导入数量、条目数及往返文本相等。只读核对未发现需要重复修复的遗漏。
- 检查：针对上述两个路径审阅最终现存差异及函数实现；`git diff --check` 通过（仅提示工作区原有三个文件 CRLF 将转为 LF）；`python -X utf8 -B Tools/verify_swift_integrity.py` 通过（253 Swift files、3 Xcode targets、0 conflicts、0 unresolved members）；`python -X utf8 -B Tools/ci_guardrails.py` 通过（0 warnings）。
- 未验证：未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；因此 5,001 条运行时回归尚未执行。未提交、推送、发布或部署。
- 下一步：新批次先核对最新交接与目标差异，再选择新且极小的体验问题；不得重复添加 `LIMIT -1`。待有获准的 macOS/Xcode 测试环境且获得 XCTest 授权后，再运行 `UserLexiconExportTests` 验证 5,001 条往返用例。


### 2026-12-15 13:40 批次：既有交接回收与输入体验目标只读检查

- 作者：supervisor（本批唯一日志写入者）。启动时读取日志末尾、`git status --short`、`git diff --stat` 与现有 diff；确认 13:20 词库导出复核已交接，且 12:20/12:40 已记录 11:40 对 `engine?.releaseMemory()` 的回退核验。本批没有修改生产源码或测试。
- 精确核对：`Keyboard/KeyboardViewController.swift::reloadConfigurationIfNeeded()` 仍包含候选缓存失效调用且该词库刷新分支没有 `engine?.releaseMemory()`；`Shared/UserLexicon.swift::exportTSV()` 仍使用 `allEntries(limit: -1)`；`Tests/UserLexiconExportTests.swift` 仍包含 5,001 条往返回归用例。当前相关生产/UI/测试路径均处于已有工作区改动中，作者归属不能从 Git 状态确认；为遵守单文件单作者，本批没有写入这些文件，也没有重做修复。
- 本批未改源码，因此未运行 `git diff --check`、Swift integrity 或 guardrails；未运行 XCTest、编译、模拟器或设备验收。静态检查结果沿用已落盘的 13:20 记录，不作为本批重新验证结果。无提交、推送、发布或部署。
- 未完成：尚未识别并证实一个可安全归属的新输入链路、布局/UI 或个性化缺陷。下一批精确步骤：先读本日志最新末尾与 `git status --short`；从状态为干净、且不在既有修复清单中的单个键盘输入/UI文件开始，沿调用链只读确认一个可复现根因后再决定是否改动；若无证据，继续只读并记录。不得重做词库 `LIMIT -1` 或刷新回退。

### 2026-12-15 14:00 批次：工作区状态回收与安全目标筛选

- 作者/唯一写入者：supervisor（仅本日志）。开工读取日志末尾、`git status --short`、`git diff --stat` 和现有工作区差异；确认 12:20 已补齐 11:40 对 `engine?.releaseMemory()` 回退的交接，13:40 已记录尚无可安全归属的新修复。本批未改生产源码、测试或其他既有未提交/未跟踪文件。
- 极小目标：只读核对干净文件 `Keyboard/UI/TextEditingPadView.swift` 的按钮标题与事件接线，关联 `Keyboard/KeyboardViewController.swift` 的 `v.onAction` 和 `Keyboard/KeyboardViewController+CommandsAndEditPad.swift::handleEditPadAction`。初始错误地把工作区既有差异的作者不明当成停止依据；本批已纠正：仅明确活动写入/文件占用构成冲突，未提交差异本身不构成阻塞，后续不应要求目标必须干净。
- 根因核验：PowerShell 输出把 ⇤、⇥、⌫、↶、⇄ 显示为 `?`，最初误认为标题损坏；精确 edit 因旧文本不匹配失败，没有执行成功。随后使用 read 读取 UTF-8 原文，确认标签正常；上述按钮经 onAction 枚举接到对应光标、退格、撤销与繁简转换处理。未确认新增源码缺陷，不为产生改动而改动。最终 `git diff -- Keyboard/UI/TextEditingPadView.swift` 为空。
- 检查：本批 `git diff --check` 退出 0，仅有原有三个 CRLF 转 LF 提示；无源码变化，未运行 Swift integrity/guardrails，不沿用此前结果作为本批通过。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。既有差异全部保留；无提交、推送、发布或部署。
- 未完成/下一步：本批未形成产品修复。下一批先核对最新日志、状态和单个目标 diff；可从 `Keyboard/UI/TextEditingPadView.swift::layoutSubviews` 与其面板宿主高度约束做一个有界只读几何核对，确认是否存在真实越界再决定改动，不假定其有缺陷。读取非 ASCII 源码优先 read，避免把终端字符替换当源码损坏。11:40 回退不重复处理。
### 2026-12-15 14:22 批次：编辑台高度几何只读核验

- 作者/唯一写入者：supervisor（仅本日志）。开工读取日志末尾、`git status --short`、`git diff --stat` 和工作区差异。确认 14:00 条目已经记录 11:40 `engine?.releaseMemory()` 回退交接补记以及下一目标；本批不重复修复，也不覆盖任何既有未提交或未跟踪文件。
- 核对目标：`Keyboard/UI/TextEditingPadView.swift` 的 `layoutSubviews` 与 `Keyboard/KeyboardViewController.swift::updatePreferredHeight()`。前者 header 高 26pt、顶部 6pt、正文起点再留 7pt、底部留 8pt，正文高度下限 120pt，最低总占用约 159pt。后者编辑台走普通 `baseH`；compact landscape 将正文限在 168pt（显示数字行时 184pt），紧凑预设基高 198pt 且高度偏移下界 -12pt，仍受横屏限高。因此现有静态尺寸证据不支持“面板越界”缺陷，不修改产品源码。
- 检查/范围：读取 UI 文件 UTF-8 原文；追踪面板挂载至 `bodyContainer` 和正文高度计算；目标 UI 文件 `git diff` 为空。启动时完整状态与 stat 已保留为核对依据，没有重跑整库脚本；无源码改动，不要求本批源码验证命令。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；真实设备尺寸、Safe Area 与触控表现仍未验证。下一步：以后续最新状态重新筛选有证据的极小输入/UI目标；如要验证编辑台，请在横屏紧凑键盘和带数字行的真实设备上观察四行按钮的垂直空间、触控区域及宿主键盘高度。
- 未提交、推送、发布或部署；历史 Vault 镜像仍缺可靠关联 ID，不按标题/source 猜测级联删除。

### 2026-12-15 14:40 批次：编辑台行首/行尾快捷动作只读核对

- 作者/唯一写入者：supervisor（仅本交接日志）。开工读取日志末尾、git status --short、git diff --stat 与目标差异；确认 14:22 编辑台几何核验及 11:40 engine?.releaseMemory() 回退补记均已落盘。保留全部既有未提交/未跟踪内容。
- 单一目标：核对 Keyboard/KeyboardViewController+CommandsAndEditPad.swift 中编辑台 .lineStart / .lineEnd 的撤销生命周期和光标调用。现有差异证实仅在计算出的位移 dist > 0 时调用 clearUndoBuffer()，随后通过 performEdit 调整宿主光标；位移为零时不清撤销也不移动。TextEditingPadView.swift 的两个标题分别连接到这两个 action。此前 10:28 已记录显式光标移动需要清除旧撤销入口，本批未重复改动。只读核对未发现有静态证据支持的新缺陷。
- 本批未改生产源码或测试；目标文件最终差异与上述调用路径已读取。未运行静态脚本、XCTest、Swift/Xcode 编译、模拟器或设备验收；不能据此声称运行时光标/撤销行为已验证。无提交、推送、发布或部署。
- 下一步：后续批次按届时最新日志与状态选择新的极小输入链路/UI目标；编辑台真实设备的横屏紧凑布局与触控验收仍按 14:22 记录执行。

### 2026-12-15 15:00 批次：顶栏最小高度几何只读核验

- 作者/唯一写入者：supervisor（仅本交接日志）。启动时读取本日志末尾、`git status --short`、`git diff --stat` 与工作区 diff；确认 14:40 交接已落盘，12:20 对 11:40 `engine?.releaseMemory()` 回退的补记也仍在日志中。既有未提交与未跟踪内容全部保留；没有生产文件写入。
- 单一目标：只读检查干净的 `Keyboard/UI/TopToolbarView.swift` 顶栏在最小可配置高度下的拼音条几何。宿主 `Keyboard/KeyboardViewController.swift::effectiveToolbarHeight` 直接使用 `settings.candidateBarHeight`；设置解码将其限制在 44–64pt，设置 UI 滑块同样为 44–64pt。顶栏 `layoutSubviews` 在高度低于 48pt 时用 16pt 拼音条，候选栏从 y=17 开始并取 `max(22, bounds.height - 17)`；在最小 44pt 时实际候选栏为 27pt，正好结束于 y=44。48pt 及以上使用 18pt 拼音条并按剩余高度放置候选栏。现有静态约束没有证明顶栏垂直越界，因此不改源码。
- 最终核对：`git diff -- Keyboard/UI/TopToolbarView.swift` 为空，目标文件状态干净；检查了高度约束实现与调用路径。未修改源码/测试，未运行静态脚本、XCTest、Swift/Xcode 编译、模拟器或设备验收；真实设备触控和字体表现仍未验证。未提交、推送、发布或部署。
- 未完成/下一步：本批没有产品修复。下一批从届时最新日志、状态与单个目标差异开始，选取有证据且未重复修复清单的输入链路/UI/个性化问题；没有根因证据时继续只读记录。

### 2026-12-15 15:20 批次：候选栏布局缓存只读核验

- 作者/唯一写入者：supervisor（仅本交接日志）。启动时读取日志末尾、`git status --short`、`git diff --stat` 与现有差异；确认 15:00 交接及 11:40 `engine?.releaseMemory()` 回退记录已存在。保留所有既有未提交与未跟踪文件，没有写生产源码或测试。
- 单一目标：只读核对 `Keyboard/UI/CandidateBarView.swift` 现存候选按钮宽度/布局缓存改动及 `Shared/CandidateBarLayoutCache.swift`。检查证据：`updateCandidates` 的早退要求候选签名与展开状态均相同；签名含空闲预测状态和完整候选 word/codeHint/source 序列；键盘收起、联想关闭和展开控件的显隐只在该更新函数按这些状态与候选数量切换；布局缓存键还包含 view 尺寸及字号。因此未证实控件显隐会在缓存未变化时改变，或存在新的静态布局根因。本批不重复改动既有候选宽度实现。
- 检查：已读目标文件差异、布局缓存实现和显隐调用点；无源码改动，未运行源码静态脚本、XCTest、Swift/Xcode 编译、模拟器或设备验收。候选按钮在真实窄屏、长文本及控件组合下的触控/视觉表现仍未验证。无提交、推送、发布或部署。
- 未完成/下一步：本批未形成产品修复。下一批从当时最新日志、状态及单个目标差异开始，选择未重复且有调用链证据的输入/UI问题；若继续验证候选栏，应使用窄屏和长候选观察截断、滚动宽度及点击区域，并明确作为设备验收，不以静态检查替代。

### 2026-12-15 15:40 批次：输入退格与撤销生命周期只读核对

- 作者/唯一写入者：supervisor（仅本交接日志）。开工核对日志末尾、`git status --short`、`git diff --stat` 与目标现存差异；15:20 候选栏只读复核及 12:20 对 11:40 `engine?.releaseMemory()` 回退的交接均已落盘。保留全部既有未提交/未跟踪内容，本批未改生产源码或测试。
- 极小目标：只读核对 `Keyboard/KeyboardViewController+InputAndCandidates.swift` 的退格与撤销生命周期。该文件现存差异包括普通空格、回车和常规退格前清除旧撤销入口，以及空闲态实际插入候选时建立插入撤销记录；另有 `candidate.idle` 性能计时。本批不认领这些既有实现，也没有重复修改。
- 调用路径证据：AI 草稿与非空翻译源文本的退格在 `clearUndoBuffer()` 前提前返回，各自在内部缓冲中删字；常规退格清理旧记录后执行宿主删除，有效快照的 `beforeInput` 删去光标左侧字符，否则快照作废。成对括号路径先右移，再连删闭/开括号，与 10:47 已记录的快照结论一致。未确认由本次静态证据支持的新缺陷，故仅只读收尾。
- 检查：已重新读取局部调用路径和目标完整最终 diff；`git diff --check` 退出 0，仅有三个已有文件 CRLF 转 LF 提示。局部读取及首次日志追加各有一次 Python 语法错误（退出 1），均未写入源码/日志；已改用 read/精确 edit 完成读取和追加。无源码变化，未运行 Swift integrity/guardrails；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收，不能声称运行时撤销与回调时序已验证。未提交、推送、发布或部署。
- 未完成/精确下一步：本批没有产品修复。后续先读最新日志、状态和目标差异；若继续输入路径探索，只读检查 `performSwipeDelete()` 的宿主删除、`performEdit` 与宿主快照刷新调用链，确认有无遗漏证据再判断是否修复；不要重复普通退格撤销清理或括号快照修复。该后续路径本批尚未核验。

### 2026-12-15 16:00 批次：滑动删除后的宿主快照失效

- 作者/唯一写入者：supervisor（本批生产源码作者；仅此批写入者）。启动时核对既有工作区状态及目标差异，保留所有未提交/未跟踪内容。
- 目标与根因证据：核对 `Keyboard/KeyboardViewController+InputAndCandidates.swift::performSwipeDelete()`。该路径从 `documentContextBeforeInput` 取得待删除文本、建立恢复删除撤销记录，经 `performEdit` 调用 `deleteBackward()` 后刷新工具栏。滑动删除改变宿主正文，若继续使用旧 `hostSnapshot` / `activeContextBeforeCursor`，后续输入上下文可能陈旧；在删除完成后调用 `invalidateHostContextSnapshot()`，使后续读取重新取宿主上下文。当前差异确认该调用已落盘。
- 检查：该批记录的 `git diff --check` 退出 0；`python -X utf8 -B Tools/verify_swift_integrity.py` 记录为通过（255 Swift files、3 Xcode targets、0 conflicts、0 unresolved members）；`python -X utf8 -B Tools/ci_guardrails.py` 记录为通过（0 warnings）。这两项结果来自原交接中尚可读的命令输出，本批没有重跑。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；不能据静态结果宣称运行时快照刷新已验证。无提交、推送、发布或部署。

### 2026-12-15 16:20 批次：既有滑动删除交接恢复与状态核对

- 作者/唯一写入者：supervisor（仅本交接日志）。开工读取日志末尾、`git status --short`、`git diff --stat` 及目标差异；确认 11:40 `engine?.releaseMemory()` 回退已在 12:20 及后续交接记录，16:00 目标源码变化已落盘。保留所有既有未提交/未跟踪文件。
- 修复交接：原 16:00 段中文已损坏为问号。本批依据可读命令结果和 `performSwipeDelete()` 当前差异重建该段，记录宿主删除后 `invalidateHostContextSnapshot()` 的路径与静态检查结果来源；未改变生产源码或测试。
- 本批核对：`Keyboard/KeyboardViewController+InputAndCandidates.swift` 最终差异确认 `performSwipeDelete()` 在 `performEdit` 删除后使宿主上下文快照失效；同一文件其他现存改动属于工作区既有输入/撤销行为，本批不认领、不重做。未发现足以支持新增修复的静态证据。`git diff --check` 本批退出 0（有三个既有 CRLF 转 LF 提示）；因无源码变化，未运行 integrity/guardrails，也未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。无提交、推送、发布或部署。
- 未完成/下一步：本批无产品源码修复。下一批先重新读取最新日志、状态与单个目标差异，再选择一个未在既有修复清单中的小目标；若无根因证据，继续只读收尾。真实设备上的滑动删除后候选上下文刷新仍未验证。

### 2026-12-15 16:40 批次：滑动删除快照修复落盘核对

- 作者/唯一写入者：supervisor（本批仅写交接日志）。开工先读本日志末尾、`git status --short`、`git diff --stat` 与工作区差异；16:20 交接已完整记录，16:00 的 `performSwipeDelete()` 修复也已有交接，本批不重复实施。
- 单一只读目标：核实 `Keyboard/KeyboardViewController+InputAndCandidates.swift::performSwipeDelete()` 当前仍在宿主 `performEdit` 删除后调用 `invalidateHostContextSnapshot()`（源码当前行 433），与 16:00 记录一致。目标文件其他差异包括退格/回车撤销生命周期和空闲候选插入撤销，本批不认领、不改动。完整工作区有 34 个已修改跟踪文件及多项未跟踪文件；全部保留，本批未写任何产品源码或测试，也不把其他既有差异归属给本批。
- 检查：读取目标函数和目标文件完整差异；`git diff --check` 退出 0，只有既有 CRLF 转 LF 提示。未运行 `Tools/verify_swift_integrity.py` 或 `Tools/ci_guardrails.py`，未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；静态源码核对不能验证真实宿主删除后的上下文刷新时序。无提交、推送、发布或部署。
- 未完成/下一步：本批无新产品修复。下一批先按本日志要求重读最新状态，再从未列入既有修复记录且目标文件无归属冲突的输入/UI/个性化路径选一个极小只读目标；只有调用链证据确认新根因后才改动。滑动删除行为仍待授权环境中的真机验证。

### 2026-12-15 17:00 批次：快捷设置高度调节与撤销试调只读核对

- 作者/唯一写入者：supervisor（本批仅写交接日志）。开工读取本日志末尾、`git status --short`、`git diff --stat` 与目标差异；确认 16:40 滑动删除快照修复核对已交接，且 11:40 `engine?.releaseMemory()` 回退的补记早已落盘。所有既有未提交/未跟踪内容均保留。
- 极小目标：只读核对干净文件 `Keyboard/UI/QuickSettingsSheetView.swift` 的快捷高度设置及撤销试调路径。`降低按键`/`增高按键` 将高度偏移限制在 -12…24，标记 `keyboardHeightOffset` 暂停自动试调，保存成功后更新本地设置、通知 `onSettingsChanged` 并重建；保存失败显示错误。撤销按钮仅在找到未撤销且当前值仍等于试调新值的决策时启用；撤销还会再次校验、保存后标记决策已撤销。低龄模式禁用增减与撤销控件。上述静态调用链未显示新缺陷，本批不修改源码，也不重复既有修复。
- 检查：读取目标 UTF-8 源码；`git diff -- Keyboard/UI/QuickSettingsSheetView.swift` 为空（退出 0）；`git diff --check` 退出 0，只有既有三个文件的 CRLF 转 LF 提示。无源码变化，未运行 `Tools/verify_swift_integrity.py`、`Tools/ci_guardrails.py`、XCTest、Swift/Xcode 编译、模拟器或设备验收；不将历史结果声称为本批结果。未提交、推送、发布或部署。
- 未完成/下一步：本批没有产品源码修复；快捷设置在真实窄屏上的滚动与触控表现仍未验收。下一批先按本日志要求复核最新状态与单目标差异，再从未列入修复清单的输入/UI/个性化路径选一个有界目标；确认根因后方可改动。Vault 镜像关联 ID 问题继续保持未处理，不按标题或 source 猜测级联删除。
### 2026-12-15 17:20 批次：复制/剪切隐私门控只读核对

- 作者/唯一写入者：supervisor（本批仅写交接日志）。开工读取日志末尾、`git status --short`、`git diff --stat` 与现存差异；确认 11:40 `engine?.releaseMemory()` 回退交接已在 12:20 及后续记录补齐，17:00 只读核验已交接。保留所有既有已修改与未跟踪文件，不将它们归属给本批。
- 极小目标：只读核对 `Keyboard/KeyboardViewController+CommandsAndEditPad.swift::handleEditPadAction` 的复制/剪切隐私门控及副作用顺序。`Shared/PrivacyGate.swift::evaluate(.writeClipboard, in:)` 对安全输入框、无痕模式及未开启完全访问均拒绝；`ClipboardWriteCoordinator.perform` 的拒绝分支只记入门禁审计并返回，不执行剪贴板写入、历史记录或选区删除。允许分支依次执行剪贴板写入、记录历史，只有剪切才删除选区。已有 `Tests/ClipboardWriteCoordinatorTests.swift` 覆盖拒绝时无副作用、剪切顺序及复制不删除。此次静态核对未发现新的根因或需要重复的修复。
- 检查：读取上述源码调用路径、门禁实现及现存测试；工作区状态/stat 已核对，目标差异属于开工前已有改动。本批未改生产源码或测试，因此未运行 `git diff --check`、Swift integrity/guardrails、XCTest、Swift/Xcode 编译、模拟器或设备验收；不声称运行时验证通过。未提交、推送、发布或部署。
- 未完成/下一步：本批没有产品修复；现存复制/剪切改动的运行时行为仍未由本批验证。后续批次从最新日志、状态和目标差异重新回收，再选一个未重复且有调用链根因证据的日常输入、布局/UI或个性化目标；若没有新证据继续只读收尾。历史 Vault 镜像缺可靠关联 ID，禁止按标题/source 猜测级联删除。
### 2026-12-15 17:40 批次：数字键盘长按退格定时器生命周期只读核对

- 作者/唯一写入者：supervisor（仅本交接日志）。开工读取本日志末尾、`git status --short`、`git diff --stat` 与现存未跟踪文件；确认 17:20 复制/剪切隐私门控交接及此前 11:40 回退交接均已落盘。保留全部既有未提交/未跟踪内容。
- 极小目标：只读核对干净文件 `Keyboard/UI/NumberPadView.swift` 中长按退格重复定时器。其手势 `.began` 后立即退格并启动重复 timer，12 次后切换更快 timer；`.ended/.cancelled/.failed` 会停止并清零。宿主 `KeyboardViewController.viewWillDisappear` 在 numberPad 已创建时调用 `resetTransientTimers()`，确认键盘消失路径清理计时器。`handleNumberPadEvent(.backspace)` 进入常规 `performBackspace(isRepeat: false)`。
- 证据边界：本批范围内未找到一般 `switchToPanel` 的独立定时器清理调用；但没有静态证据表明面板切换能在该长按手势仍活跃时发生，也未证实计时器会越过手势结束继续触发，因此不据此认定缺陷、不改源码。首个调用链查询使用 PowerShell 不兼容的带通配路径参数，rg 退出 123；随后以明确文件路径重查成功（rg 退出 0）。
- 检查：读过数字键盘实现、事件分发及 `viewWillDisappear` 清理点；目标生产文件开工状态干净。本批没有生产/测试源码变化，不运行 diff 检查或 Swift integrity/guardrails；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。未提交、推送、发布或部署。
- 未完成/精确下一步：尚未通过运行时验证面板切换、手势取消与定时器回调的交错行为。如后续要追查，只读检查 `switchToPanel` 的完整挂载/隐藏实现及长按期间面板/视图状态变化；只有确认退出数字面板时手势不结束且 timer 仍能向宿主发退格，才考虑在切面板路径清理。历史 Vault 镜像缺可靠关联 ID，禁止按标题/source 猜测级联删除。

### 2026-12-15 18:40 批次：数字面板切换清理路径只读核验

- 作者/唯一写入者：supervisor（本批仅写本交接日志）。启动读取日志末尾、`git status --short`、`git diff --stat` 和目标现存差异；确认 12:20 已补齐 11:40 的 `engine?.releaseMemory()` 回退交接，17:40 交接也已落盘。本批保留全部既有未提交/未跟踪文件，无生产源码或测试写入，无委派。
- 单一目标与证据：完成 17:40 遗留的面板切换路径静态核对。`Keyboard/KeyboardViewController+ChromeAndEditing.swift::switchToPanel()` 当前第 15–17 行在数字面板已创建时调用 `numberPad.resetTransientTimers()`，位于第 32 行修改 `activePanel`、第 59 行 `updateVisiblePanel()` 之前；`Keyboard/UI/NumberPadView.swift::resetTransientTimers()` 第 57–61 行使 timer 失效、置空并清零重复计数。`Keyboard/KeyboardPanelRegistry.swift::applyVisibility()` 第 42–47 行在隐藏时移除动画并设置 `isHidden = true`。因此 17:40 所述“本批范围内未找到一般 switchToPanel 的独立定时器清理”是此前核验范围的缺口，当前源码已存在该清理，本批未添加或重做。`Keyboard/KeyboardViewController.swift::viewWillDisappear()` 第 510–512 行亦保留清理入口。
- 完成/检查：读取上述局部调用链与目标最终 diff；数字面板和注册表的 diff 为空，ChromeAndEditing 的现存 diff 为此前撤销生命周期改动，计时器清理不是本批新增。`git diff --check` 退出 0，仅有三个既有 CRLF 转 LF 提示。本批无源码变化，未运行 `Tools/verify_swift_integrity.py` 或 `Tools/ci_guardrails.py`，不引用旧结果作为本批通过。首次交接精确 edit 因末尾换行不匹配失败，未写入；随后去除匹配文本末尾换行重试。
- 未完成/未验证：未形成新的产品修复，未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；静态调用顺序不等于真实手势与回调交错已通过验收。下一批先读最新交接、Git 状态/stat 和单个目标 diff；若继续此路径，仅只读核对 `NumberPadView.configure()` / `rebuildButtons()` 在主题与设置刷新时的调用入口及计时器处理，确认是否存在真实缺口再考虑修复，不重复添加切面板清理。未提交、推送、发布或部署；Vault 镜像仍不按标题/source 猜测级联删除。
### 2026-12-15 19:00 批次：数字面板重配时清理连删定时器

- 作者/唯一生产文件作者及日志写入者：supervisor（本批）。开工回收日志尾部、`git status --short`、`git diff --stat` 和目标差异；确认 11:40 `engine?.releaseMemory()` 回退的交接已由后续批次补齐，18:40 数字面板切换清理核验已落盘。完整保留所有既有未提交/未跟踪文件。
- 精确路径：`Keyboard/UI/NumberPadView.swift`。根因证据：`Keyboard/KeyboardViewController+ChromeAndEditing.swift::applyThemeAndSettings()` 对已创建的数字面板调用 `numberPad.configure()`；`configure()` 会重建按钮，但此前不会停止由长按退格启动的 `repeatTimer`，因此在主题/设置重配发生于连删期间时，timer 可能继续向宿主发送退格。于 `configure()` 开头调用已有 `resetTransientTimers()`，先使 timer 失效并归零计数，再更新配置和重建按钮。只修改此一个生产文件；没有写测试文件。
- 检查：已读最终目标 diff，唯一新增行为为上述清理调用。`git diff --check` 退出 0（输出仅提示四个既有文件 CRLF 将转 LF）；`python -X utf8 -B Tools/verify_swift_integrity.py` 退出 0（260 Swift files、3 Xcode targets、0 conflicts、0 unresolved members）；`python -X utf8 -B Tools/ci_guardrails.py` 退出 0（0 warnings）。
- 未验证：未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；静态检查不证明设置/主题刷新与真实长按交错已通过运行时验证。无提交、推送、发布或部署。
- 下一步：后续新批次先重读本日志末尾、Git 状态/stat 和目标差异；如获得获准的运行时验证环境，可检查长按退格期间触发主题/设置刷新后 timer 是否停止。历史 Vault 镜像缺可靠关联 ID，禁止按标题/source 猜测级联删除。
### 2026-12-15 19:20 批次：数字面板重配修复交接核对与新目标筛选

- 作者/唯一日志写入者：supervisor（本批仅写交接日志）。启动先读取本日志末尾、`git status --short`、`git diff --stat`、目标差异；确认 11:40 加入并在后续移除的 `engine?.releaseMemory()` 回退已由 12:20 及后续批次补齐，19:00 数字面板定时器修复已记录。保留所有既有未提交/未跟踪文件；未认领其他作者的生产文件差异。
- 本批筛选：唯一目标仍为 `Keyboard/UI/NumberPadView.swift`，其当前 diff 只有 19:00 已记录的 `configure()` 开头 `resetTransientTimers()`。该差异与日志记录一致，没有重做；日志尾部已读至此，无待补的上一批交接。当前未从本轮有限状态回收中确认新的根因，故未改生产源码或测试，也未启动调查或委派。
- 检查/边界：检查了 `git status --short`、`git diff --stat`、目标 staged/unstaged diff；仓库有多项既有修改与未跟踪文件，全部保留。因无源码变化，本批未运行 `git diff --check`、`python -X utf8 -B Tools/verify_swift_integrity.py`、`python -X utf8 -B Tools/ci_guardrails.py`；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。本批结果是状态和差异核对，不声称静态脚本或运行时验证通过。无提交、推送、发布或部署。
- 未完成/下一步：本批无新产品修复。下一批在时限内先读最新日志、状态/stat 与一个目标差异；只从未重复且能由调用链�

### 2026-12-15 19:46 Batch: main keyboard repeat-delete lifecycle, read-only

- Author and sole log writer: supervisor. No production or test files changed. Preserved all pre-existing tracked/untracked changes. Read log tail, git status --short, git diff --stat and target diff. The 19:00 NumberPadView.configure timer cleanup and 19:20 handoff are already present; no earlier handoff needs recovery.
- Target: Keyboard/UI/KeyboardCanvasView.swift. Evidence: configure calls rebuildLayout(forceSync: true) on full visual changes; the view owns repeatDeleteTimer. startRepeatDelete schedules it in common runloop mode; stopRepeatDelete invalidates it. Keyboard/KeyboardViewController+ChromeAndEditing.swift::switchToPanel and Keyboard/KeyboardViewController.swift::viewWillDisappear both call lettersCanvas.resetTransientTouches(). The implementation of resetTransientTouches and the complete end/cancel touch path were not inspected this batch. Evidence is insufficient to claim a reachable timer leak during configuration. No fix made. Existing target diff contains earlier handedness layout changes, preserved without alteration. Investigation and source changes stopped at the three-minute budget boundary.
- Checks: read final target diff. git diff --check exited 0, with four existing CRLF-to-LF notices. No source changes, so Tools/verify_swift_integrity.py and Tools/ci_guardrails.py were not run. No XCTest, Swift/Xcode build, simulator or device acceptance run. No commit, push, publication or deployment.
- Next bounded read-only scope: inspect KeyboardCanvasView.resetTransientTouches for stopRepeatDelete, then its configuration/theme-refresh callers and touchesEnded/touchesCancelled guarantees. Only consider a single-file fix after proving a reachable path that leaves a timer sending .backspaceRepeat; source changes require all three prescribed static checks. Historical Vault mirrors still lack reliable association IDs; do not infer cascade deletion from title/source.
- Handoff correction: the first shell-piped Chinese append became question marks. Replaced only this batch's damaged suffix with this ASCII-compatible UTF-8 entry, preserving the entire earlier log. Runtime gesture/configuration interleaving remains unverified.


### 2026-12-15 20:00 Batch: main keyboard full-configuration touch cleanup

- Author and sole production/log writer: supervisor. Read the latest handoff tail, git status --short, git diff --stat and target diff. Confirmed the 11:40 releaseMemory rollback handoff was already recovered and the 19:46 read-only follow-up was present. Preserved all pre-existing tracked/untracked files and earlier handedness changes. No delegation, commit, push, publication or deployment.
- Exact production path: Keyboard/UI/KeyboardCanvasView.swift. Evidence: configure computes fullVisualChanged for theme/settings/mode/shift/globe changes and rebuilds the layout; active touches own delayed long-press work and a repeatDeleteTimer sending .backspaceRepeat. touchesEnded/touchesCancelled call finishTouch, and resetTransientTouches already cancels work, stops repeat deletion and clears pressed/popup/glide state. The full configuration path previously did not use that cleanup. Added resetTransientTouches() only when fullVisualChanged, before replacing configuration. Composition/return-only refreshes retain their existing lightweight path. This batch changed only this one production file and added no tests.
- Verification: read the complete final target diff. git diff --check exited 0 (four existing CRLF-to-LF notices). python -X utf8 -B Tools/ci_guardrails.py exited 0, PASS with 0 warnings. python -X utf8 -B Tools/verify_swift_integrity.py exited 1: ERROR: Unclosed delimiter(s) in Keyboard/KeyboardViewController.swift: [('{', 10)]. That controller was not edited by this batch; the cause and timing of this delimiter failure were not investigated or attributed. The required static checks did NOT all pass.
- Budget and incomplete work: stopped investigation and source edits at the three-minute cutoff; no attempt to repair the separate controller file. No XCTest, Swift/Xcode build, simulator or device acceptance run. Real long-press/configuration interleaving remains unverified. Initial strict UTF-8 log read exited 1 due to invalid historical bytes; recovered the tail using replacement decoding, without rewriting historical bytes. rg --files -g AGENTS.md exited 1 (no matching repository file).
- Exact next step: a fresh batch must first read latest log/status/stat and Keyboard/UI/KeyboardCanvasView.swift diff, then perform one bounded read-only inspection of the current Keyboard/KeyboardViewController.swift diff and delimiter structure to identify the integrity failure and any active author before considering a repair. Do not repeat this configure cleanup. Re-run all three prescribed checks after any authorized source repair; do not count this batch as fully verified. Historical Vault mirrors still lack reliable association IDs; do not infer cascade deletion from title/source.

### 2026-12-15 20:20 Batch: Swift integrity failure handoff recovery

- Author and sole writer: supervisor (this handoff only). Recovered the latest log tail, `git status --short`, `git diff --stat`, and `Keyboard/KeyboardViewController.swift` staged/unstaged diff. Preserved all existing tracked and untracked work. No explicit active writer or target-file occupancy was present in the runtime snapshot; no delegation.
- Bounded goal: recover the 20:00 integrity-check blocker and perform a read-only delimiter inspection. The current controller diff contains pre-existing clipboard privacy, host-context refresh, and settings refresh changes; its first/last lines show the class opening at line 10 and closing at line 1355. No controller source was changed. A fresh `python -X utf8 -B Tools/verify_swift_integrity.py` now exits 1 with `ERROR: Unclosed delimiter(s) in App/Views/AI/AISettingsView.swift: [('{', 6)]`, so the reported blocker is currently in a different file than the 20:00 result. This batch did not establish the underlying cause or inspect that file's diff.
- Checks: `git diff --check` exited 0; four existing CRLF-to-LF notices only. Integrity check failed as above. No source changes, so `Tools/ci_guardrails.py` was not run. No XCTest, Swift/Xcode build, simulator or device acceptance. No commit, push, publication or deployment.
- Unfinished / exact next step: in a fresh bounded batch, first read this entry, status/stat, and only `App/Views/AI/AISettingsView.swift` diff; inspect the delimiter checker result and local structure to establish whether this is a real source defect or checker limitation. Do not modify a file until a specific root cause is proven; if a one-file repair is justified, run all three required checks and record exact results. Preserve historical Vault mirror deletion restriction.
### 2026-12-15 20:40 批次：AI 设置完整性检查失败恢复核验

- 作者/唯一写入者：supervisor（本批仅写交接日志）。先读取日志末尾、Git 状态/stat 与目标差异；确认 20:20 遗留项指向 `App/Views/AI/AISettingsView.swift`，保留所有既有已修改与未跟踪文件。运行时快照未显示活动 exec 会话或子代理；未委派、未改生产源码或测试。
- 极小目标及证据：检查 `AISettingsView.swift` 全部现存差异、文件头尾和 `Tools/verify_swift_integrity.py` 的注释/字符串剥离与括号配对逻辑。源码当前类型/文件闭合可见；本批重跑完整 integrity 脚本退出 0：260 Swift files、3 Xcode targets、0 conflicts、0 unresolved members。因此 20:20 报告的 `AISettingsView.swift` 未闭合 delimiter 当前不能复现；本批未确定其当时错误原因，不据此改源码。目标 diff 为开工前既有工作，未认领。
- 检查：`git diff --check` 退出 0；输出仅有四个既有文件的 CRLF 转 LF 提示。Integrity 脚本退出 0，如上。无源码变化，未运行 `Tools/ci_guardrails.py`；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。静态结果不代表编译或运行时验证。未提交、推送、发布或部署。
- 未完成/下一步：本批无产品修复。下批先读取本日志末尾、Git 状态/stat 和单一目标差异；只有新调用链证据支持新根因时才改动。AISettingsView delimiter 故障原因未定，若后续 integrity 再报错，先核对当次准确报错文件与其差异，不沿用本次不可复现的旧错误。历史 Vault 镜像缺可靠关联 ID，禁止按标题/source 猜测级联删除。
### 2026-12-15 21:00 Batch: AI settings integrity handoff recovery (read-only)

- Author and sole handoff writer: supervisor. Read the latest log tail, `git status --short`, `git diff --stat`, and the existing `App/Views/AI/AISettingsView.swift` staged/unstaged diff. Preserved all pre-existing tracked and untracked work. The 11:40 `engine?.releaseMemory()` rollback is already documented by later handoffs; no source changes made.
- Bounded target and evidence: followed the 20:40 handoff to inspect only the current AI settings diff. Its presentation transition probe and flagship launch blockers are structurally present in the diff. A fresh `python -X utf8 -B Tools/verify_swift_integrity.py` exited 0: 260 Swift files, 3 Xcode targets, 0 conflicts, 0 unresolved members. Thus the earlier AISettingsView delimiter error is not reproducible now; its historical cause was not established. No new defect is supported by this bounded inspection.
- Checks: `git status --short`, `git diff --stat`, staged/unstaged target diff, and the integrity command above. No source change, so `git diff --check` and guardrails were not run. No XCTest, Swift/Xcode build, simulator or device acceptance. No commit, push, publication or deployment.
- Unfinished / exact next step: no product fix was justified. At the next batch, recover the newest log/status/stat and one target diff, then select a fresh small input/UI/personalization issue only if its call path proves a root cause. Do not repeat the AISettingsView delimiter investigation unless integrity reports it again. Preserve the historical Vault deletion restriction.
### 2026-12-15 21:20 Batch: candidate bar layout cache, read-only

- Author and sole handoff writer: supervisor. First read the log tail, `git status --short`, `git diff --stat`, and target diff. Confirmed the 11:40 `engine?.releaseMemory()` rollback handoff is already present in later entries; 19:00 NumberPadView timer cleanup is already documented and its sole target diff matches that handoff. Preserved every pre-existing tracked/untracked file; no delegation.
- Bounded target: `Keyboard/UI/CandidateBarView.swift` and its layout cache. Existing diff is pre-existing and includes candidate width constraints and `CandidateBarLayoutCache`; no edits made. The cache key includes bounds size, candidate content signature/expanded state, and applied font size. Candidate updates change the signature; height changes recalculate effective font size and reload when needed; explicit font changes update the key and request layout. In this bounded path I found no concrete new root cause to justify a fix. This is static source inspection only.
- Checks: read the existing target diff, layout cache implementation, button reload path, and relevant references. No source/test changes, so no diff checks or integrity/guardrail scripts were run. No XCTest, Swift/Xcode build, simulator or device acceptance. No commit, push, publication or deployment.
- Unfinished / next step: no product fix this batch. Candidate width and layout behavior remain unverified on device, including very narrow viewports and long attributed titles. Next batch should re-read current handoff/status/stat and a single target diff before selecting a new evidence-backed issue. Historical Vault mirrors still lack reliable association IDs; never infer cascade deletion from title/source.
### 2026-12-15 21:40 批次：状态回收与目标筛选（只读）

- 作者/唯一日志写入者：supervisor。本批开工读取本日志末尾、`git status --short`、`git diff --stat` 与 `Keyboard/UI/NumberPadView.swift` 目标差异；确认 11:40 `engine?.releaseMemory()` 回退交接已由后续日志补齐，21:20 CandidateBar 布局缓存只读交接已存在。保留全部既有已修改及未跟踪文件；未委派、未提交、推送、发布或部署。
- 目标核验：NumberPadView 当前唯一差异仍是 `configure()` 开头调用 `resetTransientTimers()`，与 19:00 已记录修复相同；未重复修改。工作树含多个已有源码、测试及文档变更，本批状态回收未建立任何新的、可安全归属本批作者的根因，因此不改生产文件或测试，不扩大调查。
- 检查/未验证：读取 Git 状态/stat 与上述目标 diff；本批无源码变化，不运行源码变更专用静态检查。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；静态检查与运行时行为均未由本批验证。历史 Vault 镜像无可靠关联 ID，禁止按标题/source 推断级联删除。
- 下一步：新批次先重读最新日志尾部、Git 状态/stat 和一个干净目标的差异，再在日常输入、布局/UI、个性化范围内沿调用链寻找一个有证据且可单文件归属的新问题；不得重复 NumberPad timer 或 CandidateBar 缓存修复。若目标有既有差异，先确认作者归属，不覆盖他人工作。
### 2026-12-15 22:00 批次：按键气泡长按候选映射只读核对

- 作者与唯一日志写入者：supervisor。本批先回收日志末尾、`git status --short`、`git diff --stat` 与上批目标 diff；确认 21:40 交接已落盘，11:40 的 `engine?.releaseMemory()` 回退也已由更早后续交接补齐。保留全部现有未提交/未跟踪文件；未委派、未写生产源码或测试。
- 极小目标与路径证据：`Keyboard/UI/KeyPopupView.swift` 当前目标 diff 为空。核对 `KeyboardCanvasView` 的调用链：`touchesMoved` 在长按备选态以 `touch.location(in: self)` 将画布坐标传入 `updateSelection(atHostPoint:)`；气泡将 host x 坐标扣除自己的 `frame.minX` 和 `alternativesStack.frame.minX` 后映射到候选索引。`finishTouch` 在提交时先由 `commitKey` 读取 `selectedText`，随后在所有触点结束时隐藏气泡。该有界路径未显示坐标系混用、提交前清空选择或可静态确认的新根因；不为制造改动而修改。
- 检查与未验证项：已检查 `KeyPopupView.swift` 完整实现、目标 diff 及 `KeyboardCanvasView` 对应移动/结束/选字调用片段；`git status --short` 与 stat 已在启动回收时记录。无源码变化，本批未运行差异检查、完整性脚本或 guardrails。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；窄屏边界与真实手指命中表现仍未验证。未提交、推送、发布或部署。
- 未完成与精确下一步：本批无产品修复。下一批先重读最新交接、状态/stat 和一个目标 diff；可只读检查尚未重复核对的 `Keyboard/UI/VoiceInputPanelView.swift` 中显示/关闭入口与布局约束，只有调用链证实新的单文件根因时才实施修复。历史 Vault 镜像无可靠关联 ID，禁止按标题/source 推断级联删除。
### 2026-12-15 22:20 Batch: voice input panel close and layout, read-only

- Author and sole handoff writer: supervisor. Recovered the log tail, git status --short, git diff --stat, and the prior NumberPadView target diff. Confirmed the 11:40 releaseMemory rollback is already documented by later entries, the 22:00 handoff exists, and VoiceInputPanelView has no current diff. Preserved all existing tracked and untracked changes.
- Bounded target: Keyboard/UI/VoiceInputPanelView.swift close control and its host callback. The close action calls stopAllRecording(runFinalTranslate: false), teardownWebAudio(), then onClose; Keyboard/KeyboardViewController+PanelWiring.swift routes onClose to switchToPanel(.letters). The panel switch path also calls stopAllRecording when leaving voice. No static evidence of a new close/lifecycle defect was found; no source or test changes made.
- Readback caveat: strict UTF-8 decoding of the existing handoff log failed at byte offset 89821 due to invalid bytes in its existing contents. Appended this entry explicitly as UTF-8 and read back the appended suffix with replacement decoding for earlier invalid bytes.
- Checks: recovered git status/stat; target diff was empty; inspected the close/layout references and host switch call path. No source change, so no diff check or Swift integrity/guardrail scripts run. No XCTest, Swift/Xcode build, simulator or device acceptance. No commit, push, publication or deployment.
- Next step: next batch should read the latest handoff, current git status/stat, and one target diff before choosing a fresh evidence-backed input/UI/personalization issue. If strict log decoding is needed, repair only the specifically identified malformed byte range while preserving all other log content. Historical Vault mirrors still lack reliable association IDs; do not infer cascade deletion from title/source.

### 2026-12-15 22:40 批次：输入事件分发与既有交接状态核对

- 作者及唯一日志写入者：supervisor。本批核对日志末尾、`git status --short`、`git diff --stat` 与目标差异；确认 11:40 对 `engine?.releaseMemory()` 的回退已经由 12:20 及之后交接记录补齐，未重复修改。所有既有未提交及未跟踪文件均保留。
- 单一目标：只读检查 `Keyboard/KeyboardViewController+EventDispatch.swift`。当前差异中的两个光标移动入口均先清除撤销缓冲，再执行宿主光标调整并失效宿主上下文快照；AI 草稿发送/恢复路径保留剪贴板来源标记；词库忘记/置顶路径统一使引擎与候选缓存失效。结合对应事件处理和宿主快照调用路径，未发现足以支持新修复的静态根因。本批未改源码或测试。
- 检查与未验证：已读取目标完整差异、对应事件处理片段及相关快照/输入实现引用。工作区含多项既有源码和测试差异，本批未归属或覆盖。无源码变化，因此未运行 `git diff --check`、`python -X utf8 -B Tools/verify_swift_integrity.py` 或 `python -X utf8 -B Tools/ci_guardrails.py`；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。没有提交、推送、发布或部署。
- 未完成与下一步：本批未确认新产品缺陷。下一批仍先核对最新交接、Git 状态/stat 及单个目标差异，再在日常输入、布局/UI、个性化范围选取有调用链证据且可安全归属的微小目标；勿重复已记录的词库 `engine?.releaseMemory()` 回退、NumberPad 计时器、候选栏缓存或滑动删除快照修复。历史 Vault 镜像缺可靠关联 ID，禁止按标题/source 推断级联删除。
### 2026-12-15 23:00 Batch: live input dock narrow-width layout, read-only

- Author and sole handoff writer: supervisor. Recovered the log tail, `git status --short`, `git diff --stat`, and `Keyboard/UI/NumberPadView.swift` diff. Confirmed the 11:40 `engine?.releaseMemory()` rollback was handed off at 12:20 and later, and the 22:20 and 22:40 entries are present. Preserved every pre-existing tracked and untracked file; no delegation, commit, push, publication, or deployment.
- Bounded target and evidence: `Keyboard/UI/LiveInputDockView.swift` has no current diff. Read the complete target. The translation row uses fixed widths for language, tone, source scroller, paste, voice, clear, and close controls; when source text is present, the clear control appears and source width is `max(60, rightEdge - srcX)`. Based on these constants, below roughly 300pt the source scroller may overlap the paste control. Available evidence does not establish that a supported host keyboard reaches that width or that the 400pt one-hand layout is affected. This remains an unconfirmed boundary, so no production or test file was changed.
- Checks and limits: read the target and confirmed its diff is empty; recovered Git status/stat. No source change, so no source-change checks or integrity scripts were run. No XCTest, Swift/Xcode build, simulator, or device acceptance. The width observation is a static estimate; runtime constraints and supported minimum width remain unverified.
- Unfinished / next step: next batch should first recover the latest handoff, status/stat, and one target diff. If continuing this target, establish the minimum width available in the actual host layout and calculate the first-row bounds at that width; consider a single-file fix only if overlap is confirmed. Historical Vault mirrors still lack reliable association IDs; never infer cascade deletion from title/source.
### 2026-12-15 23:20 批次：LiveInputDock 窄宽布局边界核对（只读）

- 作者及唯一日志写入者：supervisor。本批新隔离会话先读取本日志末尾、`git status --short`、`git diff --stat` 和 `Keyboard/UI/NumberPadView.swift` 差异；确认 23:00 LiveInputDock 后续项及 11:40 `engine?.releaseMemory()` 回退交接均已落盘。保留全部既有未提交/未跟踪文件，未发现运行时快照中的活动 exec 会话或子代理；未委派、未提交、推送、发布或部署。
- 单一目标/根因证据：`Keyboard/UI/LiveInputDockView.swift` 当前 diff 为空。沿宿主约束确认 `Keyboard/KeyboardViewController.swift` 将 dock leading/trailing 锚定至 `rootContainer.safeAreaLayoutGuide`，但仓库没有为实际 dock 宽度提供最小值。目标 `layoutSubviews()` 的固定按钮宽度与 `sourceScroll` 最小 60pt 宽度在清空按钮显示时，按公式约在 dock 宽度低于 297pt 时相交；未证明受支持宿主会达到此宽度，故不改源码或测试。首个带通配符的 rg 路径查询因 PowerShell 路径格式错误退出 1；改用两个明确 Swift 路径重查，退出 0，结果如上。
- 检查/未验证：启动时读取 Git 状态/stat、NumberPadView 既有差异；读取 LiveInputDockView 完整布局、该目标 diff 及宿主 safe-area 约束。无源码变化，不运行源码变更专用 `git diff --check`、`python -X utf8 -B Tools/verify_swift_integrity.py` 或 `python -X utf8 -B Tools/ci_guardrails.py`。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；静态公式不是运行时布局验证。交接由本批作者显式 UTF-8 追加并读回。
- 未完成/精确下一步：如后续要修复此边界，只需在一个新批次通过设备验收矩阵或可用宿主几何证据确认最小 safe-area 宽度低于约 297pt；随后仅修改 `Keyboard/UI/LiveInputDockView.swift` 的首行窄宽排布，并按要求运行差异检查、`Tools/verify_swift_integrity.py` 与 `Tools/ci_guardrails.py`。若宽度达不到该阈值，不改动。历史 Vault 镜像缺可靠关联 ID，禁止按标题/source 推断级联删除。

### 2026-12-15 23:40 Batch: LiveInputDock host-width evidence, read-only

- Author and sole handoff writer: supervisor. Recovered the log tail, git status --short, git diff --stat, and NumberPadView diff. Confirmed the 23:20 handoff and earlier 11:40 releaseMemory rollback handoff are present. Preserved all existing tracked and untracked files; no delegation or production/test edits.
- Bounded target: Keyboard/UI/LiveInputDockView.swift. Followed only the preceding next step: inspected width-related entries in docs/superpowers/plans/2026-12-15-keyboard-device-acceptance-matrix.md, rootContainer/liveDockView constraints in Keyboard/KeyboardViewController.swift, and dock row geometry. The acceptance matrix contains pending device/narrow-width cases without a measured minimum width. The root container fills the host and the dock follows its safe-area horizontal anchors. No supported host width below the previously estimated overlap threshold (about 297pt) is established. No new root cause is proven and no layout change was justified.
- Completed checks: recovered Git status/stat; read final target diff against HEAD (empty) and target status (clean). No source changes, so git diff --check, Tools/verify_swift_integrity.py, and Tools/ci_guardrails.py were not run; no static-pass claim. No XCTest, Swift/Xcode build, simulator, or device acceptance. No commit, push, publication, or deployment. The first Python append command failed with exit 1 (PowerShell removed argument quotes; SyntaxError) before any write. Replaced only the append command with explicit .NET UTF-8 append and exact suffix readback; historical log bytes remain unchanged.
- Unfinished and exact next step: this batch adds evidence/handoff only, no product fix. Do not repeat the LiveInputDock width investigation without new measured supported-host geometry or a completed device matrix (runtime acceptance still requires explicit authorization). A fresh batch should recover current log/status/stat and choose another single small input/UI/personalization target with a concrete call path; preserve all prior fixes. Historical Vault mirrors lack reliable association IDs: never infer cascade deletion from title/source.

### 2026-12-16 00:00 Batch: quick-settings label encoding verification, read-only

- Author and sole handoff writer: supervisor, current isolated batch. Recovered the log tail, git status --short, git diff --stat, cached stat and NumberPadView diff. Confirmed the 23:40 handoff and earlier 11:40 releaseMemory rollback recovery are already present. Preserved all pre-existing tracked and untracked work; no delegation, commit, push, publication or deployment.
- Exact bounded target: Keyboard/UI/QuickSettingsSheetView.swift; target status and final diff against HEAD are clean. Read the settings mutation/rebuild helpers, UI labels and callback references in Keyboard/KeyboardViewController+PanelWiring.swift. Initial console output rendered valid emoji/checkmark characters as question marks, causing an incorrect tentative UI-defect diagnosis. apply_patch failed to match the displayed question-mark text and made no changes. A Python UTF-8 read with ascii() confirmed the actual literals contain U+1F576, U+1F474, U+1F50A, U+1F510, U+1F4D0 and U+2713. No source defect is established by that rendering; do not strip or replace these valid symbols based on terminal display.
- Completed / checks: no production or test edits. Read final target diff (empty) and target status (clean). git diff --check exited 0; existing CRLF-to-LF notices only. Since no source changed, Tools/verify_swift_integrity.py and Tools/ci_guardrails.py were not run and are not claimed passed. No XCTest, Swift/Xcode build, simulator or device acceptance. No runtime UI or accessibility validation performed.
- Unfinished / exact next step: no product improvement this batch. A fresh batch should first recover latest log/status/stat and the chosen target diff; if selecting quick settings again, inspect only commitSettingsChange -> wireQuickSettingsPanel.onSettingsChanged -> applyThemeAndSettings persistence/failure handling before deciding whether a one-file repair is supported. Do not repeat label-symbol investigation without byte-level evidence. Do not repeat LiveInputDock minimum-width investigation without new supported-host geometry. Preserve all earlier fixes and never infer historical Vault cascade deletion from title/source without reliable association IDs.
### 2026-12-16 00:40 Batch: quick-settings persistence callback, read-only

- Author and sole handoff writer: supervisor. Recovered the latest log tail, git status --short, git diff --stat, and current target diffs. Confirmed the 11:40 releaseMemory rollback is already documented by later entries and the 00:00 QuickSettings label encoding check is present. Preserved all pre-existing tracked and untracked files; no production/test edits, delegation, commit, push, publication, or deployment.
- Bounded target: Keyboard/UI/QuickSettingsSheetView.swift -> wireQuickSettingsPanel -> applyThemeAndSettings. QuickSettingsSheetView has no existing diff; PanelWiring's pre-existing changes are unrelated and were preserved. Inspected persistence/callback order for the height/undo controls and settings refresh: the height path checks its initial save before updating local state and calling onSettingsChanged; the controller callback computes manual-autopilot pause keys, checks its save before replacing controller settings, updating candidates/height/translation and applying theme. No new defect was established in this path. The generic commitSettingsChange helper is not referenced elsewhere in the file; no behavior was changed based on this fact alone.
- Checks: recovered status/stat and read the bounded current diffs and call chain. No source change, so source-change checks were not run; no XCTest, Swift/Xcode build, simulator or device acceptance. Runtime persistence/UI behavior remains unverified.
- Unfinished / exact next step: no product repair this batch. Next batch should recover fresh log/status/stat and one target diff, then select an independent small input/UI/personalization issue only if its call path proves a new root cause. Do not repeat quick-settings label or persistence review absent new evidence. Preserve historical Vault mirror deletion restriction and all prior work.

### 2026-12-16 01:00 Batch: text editing pad delete lifecycle, read-only

- Author and sole handoff writer: supervisor, current isolated batch. Recovered the latest handoff tail, git status --short, git diff --stat, cached stat and existing target diffs. Confirmed the 00:40 handoff is present and the 11:40 releaseMemory rollback was already documented by subsequent batches. The existing NumberPadView.configure cleanup diff matches its recorded repair. Preserved all pre-existing tracked/untracked work; no production/test edits or delegation.
- Exact bounded target and evidence: Keyboard/UI/TextEditingPadView.swift has an empty final diff against HEAD. Read its complete implementation. It contains no repeat-delete timer or long-press recognizer: makeRow assigns a weak-self ActionClosureButton callback. Keyboard/UI/TopToolbarView.swift:1361-1370 wires that callback through touchUpInside. Keyboard/KeyboardViewController.swift:191-197 routes onAction to handleEditPadAction and onClose to switchToPanel(.letters); Keyboard/KeyboardViewController+CommandsAndEditPad.swift:199-200 dispatches deleteBackward to performBackspace(isRepeat: false), and line 239 invalidates the host snapshot after the action switch. No new timer-lifecycle root cause is established; no fix justified. Existing caller diffs were preserved, not attributed to this batch.
- Checks and recovery: read Git status/stat, cached stat (empty), relevant source snippets and final target diff (empty, exit 0). The initial strict UTF-8 log read exited 1 because historical log bytes at offset 89821 cannot be decoded; recovered once with replacement decoding and preserved those bytes. rg --files -g AGENTS.md exited 1 (no matching repository file), not a passed check. No source changes, so git diff --check, Tools/verify_swift_integrity.py and Tools/ci_guardrails.py were not run or claimed passed. No XCTest, Swift/Xcode build, simulator or device acceptance. No commit, push, publication or deployment.
- Completed / unfinished: completed the bounded static call-chain check only; no product repair and no runtime UI/delete validation. This UTF-8 handoff is appended by the batch author and read back byte-for-byte, preserving the previous log prefix.
- Exact next step: a fresh batch should first recover the newest handoff/status/stat and selected target diff. A possible independent read-only scope is Keyboard/UI/EmojiSymbolPanelView.swift configuration and resetTransientTimers, together with its existing host settings-refresh caller; establish a reachable timer path before considering any single-file repair. Do not repeat TextEditingPad delete investigation without new evidence, or quick-settings symbol/persistence and LiveInputDock width investigations without their previously specified evidence. Preserve all earlier fixes and never infer historical Vault cascade deletion from title/source without reliable association IDs.

### 2026-12-16 01:20 Batch: Emoji panel delete timer lifecycle, read-only

- Author and sole handoff writer: supervisor, current isolated batch. Recovered the latest log tail (01:00 entry present), full Git status/stat, and bounded target status/diff. Preserved all existing tracked and untracked changes; no production/test edits, delegation, commit, push, publication, or deployment.
- Bounded target: Keyboard/UI/EmojiSymbolPanelView.swift timer lifecycle and its host cleanup callers. Target file is clean against HEAD. The long-press handler owns `repeatTimer`, invalidates it on `.ended`, `.cancelled`, and `.failed`; `KeyboardViewController.switchToPanel` calls `emojiPanel.resetTransientTimers()` on panel transitions, while `viewWillDisappear` also calls it. No timer cleanup defect established; no change justified. Existing unrelated `Keyboard/KeyboardViewController+PanelWiring.swift` changes were preserved.
- Checks: inspected status/stat, target diff, timer implementation and both lifecycle call sites. No source change, so git diff --check and Tools/verify_swift_integrity.py / Tools/ci_guardrails.py were not run or claimed passed. No XCTest, Swift/Xcode build, simulator or device acceptance. Runtime long-press behavior remains unverified.
- Completed / unfinished: bounded read-only call-chain check completed; no product repair. Exact next step: next fresh batch should recover the newest handoff/status/stat and one selected target diff, then choose a new small input/UI/personalization issue only with evidence of a new root cause. Do not repeat Emoji timer lifecycle investigation absent new evidence. Preserve all prior fixes and never infer historical Vault cascade deletion from title/source without reliable association IDs.
### 2026-12-16 01:40 Batch: screenshot vision panel input UI, read-only

- Author and sole handoff writer: supervisor, current isolated batch. Recovered the log tail (including the 01:20 Emoji timer entry and the previously completed 11:40 releaseMemory rollback handoff), git status --short, git diff --stat, and the NumberPadView target diff. The target still contains only its already recorded configure() -> resetTransientTimers() change; preserved it and all other tracked/untracked work. No delegation, commit, push, publication, or deployment.
- Bounded target and evidence: Keyboard/UI/ScreenshotVisionPanelView.swift, clean against HEAD. Read its screenshot acquisition, generation gate/cancellation, close and panel callbacks, pasteboard clearing conditions, and row/button layout. Image reads and stream results are guarded by generation tokens; closing invalidates the gate and cancels the stream, while cancelActiveWork() also cancels auxiliary deletion work. Pasteboard clearing is gated by user setting/source and occurs on successful completion paths. Fixed row controls can crowd the source label at sufficiently small widths, but no supported-host minimum width or overlap evidence was established. No new root cause is proven; no source or test change made.
- Checks and limits: git status --short, git diff --stat, and target diff inspected (empty); read target implementation and bounded lifecycle/layout paths. The first strict UTF-8 log read exited 1 on pre-existing malformed bytes at offset 89821; recovered once by decoding the file tail with replacement and left historical bytes untouched. No source change, so git diff --check, python -X utf8 -B Tools/verify_swift_integrity.py, and python -X utf8 -B Tools/ci_guardrails.py were not run. No XCTest, Swift/Xcode build, simulator, or device acceptance. Static inspection only.
- Completed/unfinished and exact next step: bounded read-only check completed; no product improvement justified. A fresh batch should recover the newest handoff, Git status/stat, and one target diff, then choose a new evidence-backed single-file input/layout/personalization issue. Do not repeat ScreenshotVisionPanelView lifecycle/layout review without new supported-host geometry or failure evidence. Preserve all earlier fixes and never infer historical Vault cascade deletion from title/source without reliable association IDs.

### 2026-12-16 02:00 Batch: T9 input/layout bounded review, read-only

- Author and sole handoff writer: supervisor, this isolated batch. Recovered the log tail, `git status --short`, `git diff --stat`, and `Keyboard/UI/NumberPadView.swift` diff. Confirmed subsequent entries already record the 11:40 `engine?.releaseMemory()` rollback; the NumberPadView timer-reset diff is pre-existing and preserved. Preserved all tracked/untracked work; no delegation, commit, push, publication, deployment, or process termination.
- Bounded target: `Keyboard/UI/T9KeyboardCanvasView.swift`. Its existing diff changes one-handed geometry to use `KeyboardHandednessLayout`; this batch did not edit it. A narrow scan of the T9 touch lifecycle and its host event dispatch showed explicit end/cancel cleanup, repeat-delete stop on swipe/finish, and routing through `handleT9Event`. No new root cause is established by this static evidence; no source/test change was justified. Existing diffs in the target and callers belong to prior work and were preserved.
- Checks/limits: recovered Git status/stat and read the target diff plus bounded touch/event references. No source change, so `git diff --check`, `python -X utf8 -B Tools/verify_swift_integrity.py`, and `python -X utf8 -B Tools/ci_guardrails.py` were not run and are not claimed passed. No XCTest, Swift/Xcode build, simulator, or device acceptance. No runtime T9 touch validation.
- Completed/unfinished and exact next step: completed this bounded read-only check only; no product improvement this batch. A fresh isolated batch should recover the newest log/status/stat and one target diff, then inspect one new input/layout/personalization target only if it can establish a distinct root cause. Do not repeat T9 geometry or touch-lifecycle review without new host measurement or failure evidence. Preserve prior fixes and never infer historical Vault mirror cascade deletion from title/source without reliable association IDs.
### 2026-12-16 02:20 Batch: theme rendering path, read-only

- Author and sole handoff writer: supervisor. Recovered this log tail, `git status --short`, `git diff --stat`, and the existing `Keyboard/UI/NumberPadView.swift` diff. Confirmed the 11:40 `engine?.releaseMemory()` rollback is already recorded in subsequent handoffs. NumberPadView contains only its previously documented `configure() -> resetTransientTimers()` change. Preserved all existing tracked and untracked files; no delegation or production/test edits.
- Bounded target: `Keyboard/UI/ThemeApplier.swift`, clean in both staged and unstaged diffs. Read its theme resolution and `KeyboardBackdropView.apply(theme:)`, plus bounded `applyTheme` references. The resolver derives preset colors and custom image from the supplied customization/appearance/target size; backdrop updates gradient, image, blur visibility/effect, and dim overlay. No new reachable rendering or refresh defect is supported by this static inspection; no change justified.
- Checks and limits: final staged/unstaged target diffs both empty. No source change, so `git diff --check`, `python -X utf8 -B Tools/verify_swift_integrity.py`, and `python -X utf8 -B Tools/ci_guardrails.py` were not run. No XCTest, Swift/Xcode build, simulator, or device acceptance. Runtime appearance transitions remain unverified. No commit, push, publication, or deployment.
- Completed/unfinished and exact next step: bounded read-only inspection completed; no product improvement this batch. A fresh batch should recover the latest handoff/status/stat and one clean target diff, then inspect a new daily-input or personalization call path only if a distinct root cause is supported. Preserve all earlier fixes and never infer historical Vault mirror cascade deletion from title/source without reliable association IDs.
### 2026-12-16 02:40 Batch: keyboard haptics preference gate, read-only

- Author and sole handoff writer: supervisor, this isolated batch. Recovered the latest log tail, `git status --short`, `git diff --stat`, and `Keyboard/UI/NumberPadView.swift` diff. Confirmed the 11:40 `engine?.releaseMemory()` rollback handoff and intervening entries are already recorded. Preserved all existing tracked and untracked files; no delegation, source/test edits, commit, push, publication, or deployment.
- Bounded target: clean `Keyboard/UI/KeyboardVibrator.swift`; diff against HEAD is empty. The six public feedback methods (`lightTap`, `mediumTap`, `heavyTap`, `softTap`, `spaceTick`, `candidateTick`) all gate on `hapticsEnabled`, which reads `LingxiSettings.load().hapticStrength != .off` and caches that boolean for 0.4 seconds. Quick settings toggles `hapticStrength` and commits the settings. This leaves a possible short stale-enabled window after disabling; static evidence does not establish user-visible impact or justify a change. No root cause proven, so no source/test file modified.
- Checks and limits: inspected target diff/source and bounded call-site/settings references. No source change, so `git diff --check`, `python -X utf8 -B Tools/verify_swift_integrity.py`, and `python -X utf8 -B Tools/ci_guardrails.py` were not run or claimed passed. No XCTest, Swift/Xcode build, simulator, or device acceptance. Runtime haptic timing and actual preference propagation remain unverified.
- Unfinished / exact next step: no product fix this batch. If revisiting, measure the settings-save-to-next-haptic interval and determine whether a disable can still trigger feedback within the 0.4-second cache window; only then consider a single-file invalidation/read-path repair. Do not repeat the investigation without such timing evidence. Preserve all earlier fixes and never infer historical Vault mirror cascade deletion from title/source without reliable association IDs.### 2026-12-16 03:00 Batch: recovery and prior rollback verification, read-only

- Author and sole handoff writer: supervisor, this isolated batch. Recovered the log tail and Git status/stat; the latest committed-to-log handoff was 02:40. Preserved every tracked and untracked change. The 11:40 rollback is already documented by subsequent entries. Verified `Keyboard/Engine/PinyinEngine.swift` contains no `engine?.releaseMemory()` invocation; the `releaseMemory()` method definition and other lexicon cleanup calls remain. `Keyboard/UI/NumberPadView.swift` still has only the existing `configure() -> resetTransientTimers()` diff recorded by prior batches; no modification made.
- Scope and result: completed only state recovery and targeted verification of the prior rollback and NumberPad diff. No new root cause was established, so no source or test file was changed. No delegation, process termination, commit, push, publication, or deployment.
- Checks and limits: inspected latest log tail, `git status --short`, `git diff --stat`, full diff (existing unrelated changes preserved), bounded target diff, and the exact engine call token. No source change; `git diff --check`, `python -X utf8 -B Tools/verify_swift_integrity.py`, and `python -X utf8 -B Tools/ci_guardrails.py` were not run. No XCTest, Swift/Xcode build, simulator, or device acceptance. Static inspection only.
- Completed / unfinished: prior rollback verified in source and handoff; no new product optimization justified in this run. Exact next step: a fresh isolated batch should recover the newest handoff/status/stat and one clean target diff, then continue with one evidence-backed daily-input, layout/UI, or personalization issue. Preserve all existing changes and do not repeat recent timer, T9, theme, or haptic reviews absent new evidence.

### 2026-12-16 03:20 Batch: toolbar configuration and visibility, read-only

- Author and sole handoff writer: supervisor, this isolated batch. Recovered the latest log tail (03:00 entry present), git status --short, git diff --stat, and NumberPadView diff. Confirmed the 11:40 releaseMemory rollback handoff was already recovered by later batches. NumberPadView still contains only its recorded configure -> resetTransientTimers change. Preserved all existing tracked/untracked work; no delegation or production/test edits.
- Bounded target and evidence: Keyboard/UI/TopToolbarView.swift, clean against HEAD. After the first 90 seconds of recovery/selection, inspected button setup/action selectors, applyToolbarConfiguration (lines 546-581), update (848-946), updateIdleOverlayVisibility (948-960), and bounded host callback/action references. Configuration normalizes button ordering/visibility; update then recomputes undo visibility from showUndo and undoConfiguredVisible. Overlay presentation controls standard idle-cluster visibility. Button selectors dispatch corresponding actions through onAction. This bounded static path did not establish a new reachable defect, so no source fix was justified. Earlier candidate-width, undo-lifecycle, geometry, draft/privacy and input fixes remain untouched.
- Checks: final target diff/status against HEAD were empty. git diff --check exited 0. Only existing CRLF-to-LF notices; no whitespace errors. No source changes, so python -X utf8 -B Tools/verify_swift_integrity.py and python -X utf8 -B Tools/ci_guardrails.py were not run or claimed passed. No XCTest, Swift/Xcode build, simulator, or device acceptance. No commit, push, publication, deployment, or process termination. This handoff was appended as explicit UTF-8 by the batch author and its exact suffix read back; historical bytes preserved.
- Completed/unfinished and exact next step: bounded static toolbar check completed; no product improvement or runtime visibility/accessibility validation this batch. Stop this investigation absent new failure evidence. A fresh batch should recover latest log/status/stat and one target diff; a possible new read-only scope is Keyboard/UI/AIAssistantPanelView+Auxiliary.swift auxiliary control state and its direct parent callers, limited to one concrete interaction. Prove a reachable root cause before editing one production file; run all three prescribed checks after any source change. Never infer historical Vault mirror cascade deletion from title/source without reliable association IDs.

### 2026-12-16 03:40 批次：AI 历史抽屉交互边界核对（只读）

- 作者及唯一日志写入者：supervisor，本批隔离会话。先恢复日志末尾、`git status --short`、`git diff --stat` 与 `Keyboard/UI/NumberPadView.swift` 差异；确认最新既有交接到 03:20，NumberPadView 仅有已记录的 `configure() -> resetTransientTimers()` 修改。完整保留所有既有未提交/未跟踪文件，未委派、未提交、推送、发布、部署或终止进程。
- 单一范围：上批建议的干净文件 `Keyboard/UI/AIAssistantPanelView+Auxiliary.swift`。目标状态干净、目标 diff 为空。沿 `toggleHistoryDrawer() -> rebuildHistoryList()` 核对历史卡片交互：复制按钮写系统剪贴板并记录输出；插入按钮调用 `onInsertText`；预览按钮恢复历史 prompt/output。宿主 `wireAIPanel` 提供 `clipboardPrivacyContextProvider`，但本路径没有看到对应消费；该 provider 的命名/语义针对剪贴板隐私，不足以证明 AI 自身历史也应被其阻止，因此没有把潜在策略差异当作已证实缺陷，也未改源码或测试。
- 检查与限制：检查日志末尾、Git status/stat、NumberPadView diff、目标状态/diff，以及辅助文件历史按钮和 `wireAIPanel` 的有限调用上下文。无源码改动，不运行源码变更检查。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；静态检查不能证明运行时行为。未覆盖或重写既有文件。
- 未完成与精确下一步：没有产品修复。若继续此点，先只读确认产品隐私规则是否明确覆盖 AI 历史；若覆盖，追踪该 provider 的定义及 `onInsertText` 宿主回调，再仅在确认策略和调用链后修改一个文件。若规则不覆盖，则停止该调查，另选有明确根因的输入/UI/个性化目标。历史 Vault 镜像仍缺可靠关联 ID，禁止按标题/source 猜测级联删除。### 2026-12-16 04:03 Batch: AI history insert secure-field guard

- Author and sole handoff writer: supervisor, this isolated batch. Recovered the current log tail, git status --short, git diff --stat, and the bounded target diff. Confirmed the 11:40 engine?.releaseMemory() rollback is already recorded in later entries; the latest prior handoff was 03:40. Preserved all pre-existing tracked and untracked changes; no delegation, commit, push, publication, deployment, or process termination.
- Root cause and exact file: Keyboard/UI/AIAssistantPanelView+Auxiliary.swift was clean before this batch. The history card's Insert handler called onInsertText(item.output) directly. Its host callback in Keyboard/KeyboardViewController+PanelWiring.swift records the interaction with an isSecureField guard, then independently calls insertDirectlyIntoHost(text) without rejecting secure fields. PrivacyGate.evaluate rejects all actions in secure fields, but this history insertion path did not consult it. The panel's live privacy context provider reports the current host context; if unavailable, the new guard defaults to secure. Added a guard in this single target file so history output is not inserted into a secure host field.
- Checks: read the final target diff; git diff --check exit 0 (existing CRLF/LF notices only); python -X utf8 -B Tools/verify_swift_integrity.py exit 0 (260 Swift files, 3 Xcode targets, 0 conflicts, 0 unresolved members); python -X utf8 -B Tools/ci_guardrails.py exit 0 (0 warnings). No tests were added or run. No XCTest, Swift/Xcode build, simulator, or device acceptance; behavior remains statically verified only.
- Command note: two bounded 
g invocations that passed a PowerShell wildcard path (Shared/AI*) exited 1 with Windows path syntax error. The relevant policy was read directly from Shared/PrivacyGate.swift and confirmed; these failed searches are not counted as passed checks.
- Completed / unfinished: secure-field insertion guard and required static checks completed; runtime transition/click behavior remains unverified. Exact next step: next isolated batch should reread the latest handoff/status/stat and one clean target diff, then choose a distinct small issue with a proven call-chain root cause. Preserve all earlier work and never infer historical Vault cascade deletion from title/source without reliable association IDs.
- Handoff clarification (same author, 04:00 batch): secure-field transition reachability has not been demonstrated at runtime. The source establishes an unguarded history insertion callback and the new defensive guard; it does not establish that iOS exposes this keyboard in an actual secure field. Do not count this as device-verified vulnerability reproduction. The rg token in the preceding command note was rendered with a carriage return by PowerShell expandable-string escaping. An optional character-dump command then emitted CommandNotFoundException because an if statement was used as an expression; its process eventually exited 0 despite those errors, so it is not a passed check. No files were changed by that diagnostic. The three required source checks above independently exited 0. This clarification uses a literal UTF-8 append, preserving all previous bytes.

### 2026-12-16 04:20 Batch: emoji and symbol panel review (read-only)

- Author and sole handoff writer: supervisor, this isolated batch. Recovered the log tail, Git status/stat, and target diffs. Confirmed the 11:40 `engine?.releaseMemory()` rollback is already documented by later entries; latest prior handoff was 04:03. Preserved all pre-existing tracked and untracked work.
- Verified landed work: `Keyboard/UI/AIAssistantPanelView+Auxiliary.swift` still contains the 04:03 secure-field insertion guard and matches its handoff; no repeated edit. Candidate bar files already have diffs and were left untouched.
- Bounded target: clean `Keyboard/UI/EmojiSymbolPanelView.swift`. Inspected category/subgroup switching, reused cells, narrow-width grid geometry, recent-emoji persistence, long-press delete timer, and controller callbacks. The controller resets transient timers when hiding the panel; gesture end/cancel also stops repetition. Static inspection established no new reachable defect, so no source or test file was changed.
- Checks and limits: target status and diff were empty; read target implementation and direct callers. Since source was unchanged, did not run `git diff --check`, `python -X utf8 -B Tools/verify_swift_integrity.py`, or `python -X utf8 -B Tools/ci_guardrails.py`; none are claimed passed. No XCTest, Swift/Xcode build, simulator, or device acceptance. Touch scrolling, size/orientation changes, and runtime keyboard behavior remain unverified. No commit, push, publication, or deployment.
- Complete / next step: state recovery, prior landed-work verification, and one bounded read-only inspection completed; no evidence-backed optimization was justified. Next batch should recover the latest log/status/stat and one clean target diff. If a concrete emoji-panel failure is reported, trace category/subgroup switching or size changes and establish the root cause before considering a one-file fix. Preserve existing fixes; never infer historical Vault cascade deletion from title/source.

### 2026-12-16 04:40 Batch: voice input panel call-chain review, read-only

- Author and sole handoff writer: supervisor, this isolated batch. Recovered the latest log tail (04:20 entry), full Git status/stat and existing diffs. Confirmed the 04:03 secure-field history insertion guard is present and later recorded, and the 11:40 `engine?.releaseMemory()` rollback is already in the source and documented by subsequent batches. Preserved every pre-existing tracked/untracked file; no delegation, process termination, commit, push, publication, or deployment.
- Bounded target and evidence: `Keyboard/UI/VoiceInputPanelView.swift` is clean against HEAD. Read recording start/stop and mode changes, insert/replace callbacks, and the host wiring in `Keyboard/KeyboardViewController+PanelWiring.swift` plus panel exit in `Keyboard/KeyboardViewController+ChromeAndEditing.swift`. Mode changes cancel active capture; exit from voice mode stops capture; replacement clamps deletion to available before-cursor text and refreshes the host snapshot. No distinct, reachable defect is established by this static path, so no production or test file was changed.
- Command recovery: one initial PowerShell `rg` call using a wildcard path (`Keyboard/KeyboardViewController*`) exited 1 with Windows path syntax error. Reissued searches with exact paths and inspected the relevant call sites successfully; the failed invocation is not counted as a passed check.
- Checks and limits: target status/diff empty; inspected source and direct host callbacks. No source change, so `git diff --check`, `python -X utf8 -B Tools/verify_swift_integrity.py`, and `python -X utf8 -B Tools/ci_guardrails.py` were not run or claimed passed. No XCTest, Swift/Xcode build, simulator, or device acceptance. Runtime microphone, permission and narrow-width layout behavior remain unverified.
- Completed / unfinished and exact next step: bounded read-only review completed; no product optimization justified. Next isolated batch should recover newest handoff/status/stat and one clean target diff, then inspect a distinct small input/layout/personalization path only when evidence supports a concrete root cause. Do not repeat the voice panel review without new failure evidence. Preserve all existing changes and never infer historical Vault mirror cascade deletion from title/source without reliable association IDs.### 2026-12-16 05:00 Batch: alternative popup drag selection geometry

- Author and sole handoff writer: supervisor, current isolated batch. Recovered this log tail, `git status --short`, `git diff --stat`, and the clean target diff for `Keyboard/UI/KeyPopupView.swift`. Confirmed later handoffs already record the 11:40 `engine?.releaseMemory()` rollback and the 04:03 secure-field insertion guard remains present in its modified target. Preserved all pre-existing tracked/untracked work; no delegation, process termination, commit, push, publication, or deployment.
- Root cause and exact file: `Keyboard/UI/KeyPopupView.swift` `updateSelection(atHostPoint:)` divided the full alternatives stack width uniformly by item count. `showAlternatives` configures a horizontal `.fillEqually` stack with 4pt spacing. `Keyboard/UI/KeyboardCanvasView.swift` passes the live canvas touch point while a character/punctuation long press is active (around lines 769-772, 844-848), and creates the alternatives popup for those key kinds (around lines 1098-1103). Therefore the equal-width hit regions did not align exactly with visible item centers around the spacing gaps. Changed the index calculation to account for item width and stride, assigning gaps at their midpoint to the nearest adjacent option. Only `Keyboard/UI/KeyPopupView.swift` was edited.
- Checks: reviewed final target diff; `git diff --check` exit 0 (only pre-existing CRLF normalization notices in unrelated files); `python -X utf8 -B Tools/verify_swift_integrity.py` exit 0 (260 Swift files, 3 Xcode targets, 0 conflicts, 0 unresolved members); `python -X utf8 -B Tools/ci_guardrails.py` exit 0 (0 warnings). One earlier targeted `rg` query for T9 `updateSelection` exited 1 because T9 has no such call; a bounded follow-up confirmed T9 uses this popup only for single-key display. That failed query is not counted as a passed check.
- Completed / unfinished: static correction and all required checks completed. No tests were added or run. No XCTest, Swift/Xcode build, simulator, or device acceptance; touch selection behavior remains runtime-unverified. Existing unrelated diffs were preserved.
- Exact next step: next isolated batch should recover the newest handoff/status/stat and one clean target diff, then pick one distinct evidence-backed daily input, layout/UI, or personalization issue. Do not repeat popup geometry review absent new failure evidence; preserve prior work and never infer historical Vault mirror cascade deletion from title/source without reliable association IDs.
### 2026-12-16 05:20 批次：恢复状态与交接闭环（只读）

- 作者及唯一日志写入者：supervisor，本批隔离会话。按要求先读日志末尾、Git 状态/stat 和目标差异；最新既有交接为 05:00。确认 11:40 `engine?.releaseMemory()` 回滚已由 03:00 及后续交接记录，未重复修改。Git 中存在大量既有产品差异与未跟踪文件，全部保留；未委派、未终止进程、未提交/推送/发布/部署。
- 本批范围与结果：恢复读取包含 `Keyboard/KeyboardViewController+InputAndCandidates.swift`、`Keyboard/KeyboardViewController+PanelWiring.swift` 的既有目标差异，并核对日志中最近已落盘工作；未证明新的缺陷或剩余未写交接，也未在有限时间内启动新调查。没有产品源码或测试改动。`releaseMemory()` 搜索命中既有受控路径及方法定义；不据此重做此前回滚。
- 检查与限制：完成日志末尾、`git status --short`、`git diff --stat`、目标 diff 与相关调用词核对。无源码变化，未运行源码变更检查；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。静态状态回收不代表构建或运行时验证。
- 完成/未完成与下一步：此前已落盘工作交接已补齐，无未闭环的旧批修复。本批无新优化。下一批新隔离会话先重新读取最新日志末尾、Git 状态/stat 和单一干净目标 diff，再从日常输入、布局/UI 或个性化路径选择一个有根因证据的极小目标；不得重复本轮恢复，也须保留现有全部改动。历史 Vault 镜像仍禁止按标题/source 猜测级联删除。
### 2026-12-16 05:40 Batch: input stability guard bounded review (read-only)

- Author and sole handoff writer: supervisor, this isolated batch. Recovered the latest log tail, git status --short, git diff --stat, and the prior Keyboard/UI/KeyPopupView.swift diff. Confirmed 05:00 popup geometry fix and 05:20 state-recovery handoff are recorded; the 11:40 engine?.releaseMemory() rollback is already documented. Preserved all pre-existing tracked/untracked files; no delegation, process termination, commit, push, publication, or deployment.
- Bounded target: clean Shared/InputStabilityGuard.swift (no target diff/status). Read the guard and its textDidChange and English-replacement call sites in Keyboard/KeyboardViewController.swift and Keyboard/KeyboardViewController+InputAndCandidates.swift. The existing 0.45s internal-edit echo, 2s typing grace, 1.5s post-return grace, host-field-change handling, and safe-prefix deletion checks are wired into the observed paths. The log also records prior context-refresh review; no distinct new root cause was established, so no production/test edit was justified.
- Checks/limits: read log tail, Git status/stat, target diff, full target, and bounded call-site matches. No source change, so source-change checks were not run. No XCTest, Swift/Xcode build, simulator, or device acceptance; host callback timing remains runtime-unverified.
- Completed / next step: this batch completed bounded read-only recovery and call-path review; no product fix. Next fresh batch should recover the latest handoff/status/stat and one clean target diff, then choose a distinct evidence-backed input/layout/personalization issue. Do not repeat this guard review absent new failure evidence. Preserve all prior work and never infer historical Vault mirror cascade deletion from title/source without reliable association IDs.

### 2026-12-16 06:00 批次：主题背景目标路径核对（只读）

- 作者及唯一日志写入者：supervisor，本批隔离会话。先读取日志末尾、`git status --short`、`git diff --stat` 与既有目标状态；确认 05:40 交接已落盘，11:40 `engine?.releaseMemory()` 回退及 04:03 安全字段历史插入守卫均已由后续记录覆盖。保留全部既有未提交/未跟踪文件，未委派、未终止进程、未提交/推送/发布/部署。
- 单一范围与结果：计划核对 `Keyboard/UI/KeyboardBackdropView.swift`，但仓库不存在该路径；有限调用链查询确认 `KeyboardBackdropView` 实际定义在 `Keyboard/UI/ThemeApplier.swift`（类定义及 `apply(theme:)`），该文件已在 02:20 批次完成过同一主题刷新静态检查。为避免重复调查，本批未重新修改源码或测试，也未扩展到其他目标。
- 根因证据/未完成：本批唯一发现是目标文件路径假设错误；首个读取不存在路径的命令退出 1，随后用精确路径查询确认实际归属。没有新的产品根因或足够证据支持修复。最终 `Keyboard/UI/ThemeApplier.swift` 状态干净、目标 diff 为空；全局既有差异保持不变。
- 检查与限制：已读最终目标状态/diff 与全局 diff stat。无源码变化，因此未运行 `git diff --check`、`python -X utf8 -B Tools/verify_swift_integrity.py` 或 `python -X utf8 -B Tools/ci_guardrails.py`；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。主题刷新运行时行为仍未验证。
- 完成/下一步：本批完成状态回收和路径核对，无产品改动。下一批应重新读取最新日志末尾、Git 状态/stat 和一个不同的干净目标 diff；不要重复 `ThemeApplier.swift` 主题检查，继续保留所有既有改动。历史 Vault 镜像缺可靠关联 ID，禁止按标题/source 推断级联删除。
### 2026-12-16 06:20 Batch: quick settings input and layout review (read-only)

- Author and sole handoff writer: supervisor, this isolated batch. Recovered the latest handoff (06:00), Git status/stat, and existing diff. Confirmed the 11:40 `engine?.releaseMemory()` change was already rolled back and its outcome recorded; no prior landed fix was missing a handoff. Preserved all tracked and untracked files; no delegation, process termination, commit, push, publication, or deployment.
- Bounded target and evidence: `Keyboard/UI/QuickSettingsSheetView.swift` was clean. Read its configuration/update lifecycle, settings mutation callbacks, scroll geometry, layout/scheme selection, and accessibility labels. Inspected direct host wiring in `Keyboard/KeyboardViewController+PanelWiring.swift` and lazy panel construction in `Keyboard/KeyboardViewController.swift`. The observed path saves settings before updating controller state, clears composition on layout/scheme changes, recomputes active candidates or idle suggestions, and reapplies theme/settings. No distinct reachable defect was established from this static path; no production or test file was changed.
- Command recovery and checks: one bounded `rg` invocation with a PowerShell wildcard path (`Keyboard/KeyboardViewController*`) exited 1 (Windows path syntax error); its output is not counted as a passing search. The relevant direct call sites were inspected by exact file paths. Target remained clean and source was unchanged, so no source-change checks were run or claimed passed. No XCTest, Swift/Xcode build, simulator, or device acceptance.
- Completed / unfinished and exact next step: bounded recovery and read-only call-chain review completed; no optimization was justified. Runtime quick-settings interactions and narrow-width scrolling remain unverified. Next isolated batch should reread the latest handoff/status/stat and one clean target diff, then inspect a distinct evidence-backed daily input/layout/personalization issue. Do not repeat `QuickSettingsSheetView` review without new failure evidence; preserve existing changes and never infer historical Vault cascade deletion from title/source without reliable association IDs.

### 2026-12-16 06:40 Batch: edit-pad movement labels, bounded read-only review

- Author and sole handoff writer: supervisor, current isolated batch. Recovered latest handoff (06:20), Git status/stat, existing differences, and the clean target diff. Later entries already cover the 11:40 releaseMemory rollback; no missing prior handoff was identified. All existing tracked/untracked work was preserved. No delegation, process termination, commit, push, publication, or deployment.
- Exact scope and evidence: Keyboard/UI/TextEditingPadView.swift renders moveUp/moveDown as up/down movement. Its onAction is wired by Keyboard/KeyboardViewController.swift to handleEditPadAction in Keyboard/KeyboardViewController+CommandsAndEditPad.swift; those two cases call adjustTextPosition(byCharacterOffset: -16) and (+16), independent of visual line width. Thus the labels imply vertical movement whereas the implementation jumps a fixed character count. This is a source-supported labeling mismatch, not a device-reproduced cursor defect. Some other button titles contain literal question marks; no encoding repair or unrelated change was attempted.
- Completed/unfinished: bounded call-chain review completed; no production or test edits. A user-facing clarification remains unimplemented. Final target diff against HEAD is empty; a concrete Python assertion verified the observed action cases and offset tokens (not runtime behavior). Initial recovery accidentally requested the full global diff and produced truncated output; subsequent inspection was limited to the exact target and direct callers. Avoid repeating that broad recovery.
- Checks and limits: no source change, so git diff --check, python -X utf8 -B Tools/verify_swift_integrity.py, and python -X utf8 -B Tools/ci_guardrails.py were not run or claimed passed. No XCTest, Swift/Xcode build, simulator, or device acceptance. Narrow-width rendering and cursor behavior remain unverified. Handoff appended with explicit UTF-8 by this author, with exact suffix and prior-byte preservation checked after writing.
- Exact next step: after latest log/status/stat recovery, consider ONLY Keyboard/UI/TextEditingPadView.swift: clarify the two fixed-distance movement button labels and accessibility wording to match the existing 16-character backward/forward behavior; do not implement guessed visual-line navigation or touch the already-modified host file. Verify labels against the existing callback, inspect final diff, then run all three required source checks. Preserve all prior fixes; do not infer historical Vault cascade deletion from title/source without reliable association IDs.

### 2026-12-16 07:00 批次：文本编辑台固定字符移动文案修正

- 作者及唯一日志写入者：supervisor，本批新隔离会话。先读取最新交接、git status --short、git diff --stat 与目标差异；确认 11:40 engine?.releaseMemory() 回退及此前交接均已由后续记录补齐。保留全部既有未提交/未跟踪文件，未委派、未终止进程、未提交、推送、发布或部署。
- 根因与精确路径：Keyboard/UI/TextEditingPadView.swift 原将 .moveUp / .moveDown 显示为“↑ 上移”/“↓ 下移”，但 Keyboard/KeyboardViewController+CommandsAndEditPad.swift 的调用链实际执行 adjustTextPosition(byCharacterOffset: -16) / (+16)，并非按视觉行移动。仅修改该生产文件：将按钮标题改为“← 16字”/“16字 →”，并为两个按钮补充“光标向文本开头/末尾移动16个字符”的无障碍标签；同步更新文件顶部能力注释和行注释。未修改宿主控制器，也未实现未经证实的视觉行导航。
- 检查：最终 git diff -- Keyboard/UI/TextEditingPadView.swift 仅包含上述单文件变更；git diff --check 退出 0（仅显示既有 CRLF/LF 转换提示）；python -X utf8 -B Tools/verify_swift_integrity.py 退出 0：260 Swift files、3 Xcode targets、0 conflicts、0 unresolved members；python -X utf8 -B Tools/ci_guardrails.py 退出 0：0 warnings。
- 未验证项：未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；真实宿主中的无障碍朗读、窄屏显示和固定 16 字符光标行为仍未做运行时验证。
- 完成与下一步：本批修复及规定静态检查完成。下一批应重新读取日志末尾、Git 状态/stat 和一个目标 diff，选择新的、调用链证据充分的日常输入/布局/UI/个性化微目标；不要重复本次文案检查，继续保留全部既有改动。历史 Vault 镜像无可靠关联 ID，禁止按标题/source 推断级联删除。

### 2026-12-16 07:14 Batch: keyboard panel registry bounded review (read-only)

- Author and sole handoff writer: supervisor, this isolated batch. Recovered the latest log tail (07:00), Git status/stat, and the Keyboard/UI/TextEditingPadView.swift diff; confirmed the fixed-distance movement-label correction is already recorded and did not repeat it. Preserved all existing tracked/untracked work. No delegation, process termination, commit, push, publication, or deployment.
- Exact clean target: Keyboard/KeyboardPanelRegistry.swift (target status clean; target diff empty). Read its lazy mount and animated visibility implementation, then bounded direct callers in Keyboard/KeyboardViewController.swift (mountSubpanelIfNeeded) and Keyboard/KeyboardViewController+ChromeAndEditing.swift (updateVisiblePanel). The observed call chain mounts panels into the shared bodyContainer and routes visibility by active panel; no distinct reachable defect was established by these source paths. No production or test file was changed.
- Completion and checks: completed state recovery and one bounded read-only call-chain review. Rechecked final target status/diff; both empty. No source changed, so git diff --check, python -X utf8 -B Tools/verify_swift_integrity.py, and python -X utf8 -B Tools/ci_guardrails.py were not run or claimed passed. No XCTest, Swift/Xcode build, simulator, or device acceptance. Animation and panel interaction remain runtime-unverified.
- Exact next step: next isolated batch should recover the newest handoff/status/stat and one clean, not-yet-reviewed target diff, then choose a distinct evidence-backed daily input/layout/personalization microtask. Do not revisit this registry without new failure evidence; preserve all existing work and do not infer historical Vault mirror cascade deletion from title/source without reliable association IDs.


### 2026-12-16 07:26 Batch: live input dock narrow-width layout risk (read-only)

- Author and sole handoff writer: supervisor, this isolated batch. Recovered the latest handoff (07:14), Git status/stat and existing changes; confirmed the 11:40 engine?.releaseMemory() rollback and earlier work are already documented. Preserved all tracked/untracked files. No delegation, process termination, commit, push, publication, or deployment.
- Exact clean target: Keyboard/UI/LiveInputDockView.swift (target status clean, target diff empty). Its direct host attachment in Keyboard/KeyboardViewController.swift pins the dock to the safe-area leading/trailing edges (lines 896-912), and sets the mode-dependent height (1193-1218). In translate mode, row-one controls have fixed widths; when the clear button is visible and safe-area width is 250pt, source-derived frame arithmetic leaves only 12pt between the source start (x=97) and the post-paste edge (x=109), but srcW = max(60, rightEdge - srcX) forces a 60pt scroll view ending at x=157. This intersects the paste button at x=114..150 by 36pt (and the voice button by about 3pt). This is a static conditional geometry risk, not a device-observed failure; the minimum supported host width for this dock is not established.
- Completed/unfinished: bounded state recovery and exact target/caller review completed. No production or test edit was justified before confirming whether 250pt is a supported safe-area width. Next exact step: confirm the dock's supported minimum safe-area width; if 250pt is supported, adjust only Keyboard/UI/LiveInputDockView.swift to keep row-one content and actions non-overlapping, verify calculated frames at 250/320/400pt, inspect final diff, then run required static checks. If 250pt is unsupported, close this lead without editing.
- Checks/limits: final git status --short -- Keyboard/UI/LiveInputDockView.swift and target git diff are empty; the observed source and direct wiring were read. No source changed, so git diff --check, python -X utf8 -B Tools/verify_swift_integrity.py, and python -X utf8 -B Tools/ci_guardrails.py were not run or claimed passed. No XCTest, Swift/Xcode build, simulator, or device acceptance. Actual host widths, hit testing, and rendering remain unverified.

### 2026-12-16 07:42 Batch: live input dock width lead closed pending support evidence (read-only)

- Author and sole handoff writer: supervisor, this isolated batch. Recovered the latest handoff (07:26), Git status/stat, and the clean Keyboard/UI/LiveInputDockView.swift target; confirmed earlier landed work and the 11:40 rollback are already recorded. Preserved all existing changes. No delegation, process termination, commit, push, publication, or deployment.
- Bounded evidence: translation row reserves a 60pt minimum for sourceScroll, while fixed controls can leave less space at a 250pt safe-area width; the prior static calculation predicts overlap in that conditional case. Host wiring pins the dock to the root safe-area edges. The only explicit 400pt minimum found is Shared/KeyboardHandednessLayout.swift for one-handed keyboard geometry, not a declared minimum supported dock/device width. The device acceptance matrix asks for narrow-screen coverage but specifies no width. Therefore 250pt support remains unverified; this is not a reproduced device failure, and no source/test file was changed.
- Final state/checks: target status and target diff remain empty. No source changed, so git diff --check, python -X utf8 -B Tools/verify_swift_integrity.py, and python -X utf8 -B Tools/ci_guardrails.py were not run or claimed. No XCTest, Swift/Xcode build, simulator, or device acceptance. Runtime layout and hit testing remain unverified.
- Exact next step: establish the product-supported minimum safe-area width for the keyboard dock from an authoritative device/support specification. If 250pt (or narrower) is supported, adjust only Keyboard/UI/LiveInputDockView.swift to prevent overlap and verify calculated frames at 250/320/400pt, then inspect final diff and run all three required static checks. If unsupported, close this lead without editing. Preserve all existing work.

### 2026-12-16 08:00 Batch: screenshot vision panel bounded review, read-only

- Author and sole handoff writer: supervisor, this isolated batch. Recovered the latest log tail (07:42), `git status --short`, `git diff --stat`, and existing changes. Confirmed the 11:40 `engine?.releaseMemory()` rollback and all later handoffs are already recorded; preserved every tracked and untracked file. No delegation, process termination, source/test edit, commit, push, publication, or deployment.
- Exact clean target: `Keyboard/UI/ScreenshotVisionPanelView.swift` (target status clean, target diff empty). Read the panel lifecycle, screenshot/OCR/AI task paths, `AIGenerationGate` acceptance checks, insertion callback, and direct host wiring. `scanLatestScreenshot` and `startVisionRecognition` begin generations and reject stale main-thread results; `cancelActiveWork` cancels stream/aux tasks and invalidates the gate; switching away and application resigning active call that cancellation. `handleInsert` sanitizes non-empty output and calls `onInsertText`, while `wireScreenshotPanel` performs host insertion and returns to letters. This bounded static path established no distinct reachable input, layout/UI, or personalization defect, so no product or test file was changed.
- Checks and limits: the first broad `rg` used a PowerShell wildcard path and exited 1 with Windows path syntax error; it was reissued with exact paths and the relevant call sites were inspected. The failed search is not counted as a passed check. Final target status/diff remained clean. Because no source changed, `git diff --check`, `python -X utf8 -B Tools/verify_swift_integrity.py`, and `python -X utf8 -B Tools/ci_guardrails.py` were not run or claimed passed. No XCTest, Swift/Xcode build, simulator, or device acceptance; screenshot permissions, task cancellation timing, insertion behavior, and narrow-width rendering remain runtime-unverified.
- Completed / unfinished and exact next step: bounded recovery and read-only call-chain review completed; no optimization justified. Next isolated batch should recover the newest handoff/status/stat and choose one distinct clean target with concrete failure evidence. Do not repeat this screenshot panel review without new evidence. Preserve prior settings refresh, lexicon export, narrow-screen/400pt geometry, draft protection, Vault summary clearing, host context candidate refresh, candidate width, undo lifecycle, bracket cursor snapshot, and 16-key fuzzy cache fixes. Historical Vault mirror cascade deletion still requires a reliable association ID; never infer it from title/source.
### 2026-12-16 08:20 Batch: voice input flip control encoding false alarm (read-only)

- Author and sole handoff writer: supervisor, this isolated batch. Recovered the latest 08:00 handoff, Git status/stat, and existing work; confirmed prior fixes and the 11:40 `engine?.releaseMemory()` rollback are already documented. Preserved every tracked/untracked file; no delegation, process termination, commit, push, publication, or deployment.
- Bounded target: `Keyboard/UI/VoiceInputPanelView.swift` was clean. A PowerShell source dump rendered Unicode as question marks/mojibake, suggesting the language-flip button had an unreadable title. The exact file read confirmed its actual title is `⇄`; its action calls `selectMode(self.mode.flipped)` and its accessibility label is `一键互换语种方向`. This was a terminal display encoding false alarm, not a source defect. No product or test file changed.
- Completion/limits: state recovery and one bounded call-path check completed; final target status/diff remain clean. No source-change checks were run because no source changed. No XCTest, Swift/Xcode build, simulator, or device acceptance. Do not repeat this encoding lead unless a correctly decoded source/UI observation provides new evidence.
- Exact next step: next fresh batch should recover the latest log tail, Git status/stat, and one distinct clean target diff, then pursue only an evidence-backed input/layout/personalization microtask. Preserve all existing work; historical Vault mirror cascade deletion still requires a reliable association ID and must never be inferred from title/source.

### 2026-12-16 08:40 批次：按键震动档位个性化修复

- 作者及唯一交接写入者：supervisor，本隔离批次。已先回收最新交接、Git status/stat 和目标 diff；最新既有记录为 08:20。确认 11:40 `engine?.releaseMemory()` 回滚及其后续交接均已记录。保留所有已有未提交/未跟踪文件；仅修改 `Keyboard/UI/KeyboardVibrator.swift`，未委派、未停止进程、未提交、推送、发布或部署。
- 根因证据：`Shared/LingxiSettings.swift` 定义 `.off/.light/.medium/.strong` 四档，设置 UI 暴露这些档位；目标文件此前只缓存 `hapticStrength != .off`，所有开启档都走固定的选择、通知或 heavy 反馈生成器，档位差异未进入该调用链。目标只有本批改动。现已缓存具体档位，并让普通、确认、删除、空格滑动及候选移动反馈按档位选择选择反馈、light/medium/heavy impact 或通知反馈；`.off` 对所有路径静默。
- 检查：已读取最终 `git diff -- Keyboard/UI/KeyboardVibrator.swift`；`git diff --check` 退出 0（仅报告其他既有文件 CRLF/LF 提示）；`python -X utf8 -B Tools/verify_swift_integrity.py` 退出 0（260 Swift files、3 Xcode targets、0 conflicts、0 unresolved members）；`python -X utf8 -B Tools/ci_guardrails.py` 退出 0（0 warnings）。
- 未验证项：未运行 XCTest、新增测试、Swift/Xcode 编译、模拟器或设备验收；实际各档触感与设置变更后的 0.4s 刷新行为未经运行时验证。无足够依据证明物理触感强度之间的精确差异。
- 完成及下一步：档位设置贯通到专用反馈路径的单文件静态修复完成。下批按流程先回收最新日志/status/stat 与一个干净目标 diff，选一个不同且有根因证据的日常输入/UI/个性化微目标；保留全部现有改动，勿重复此修复。历史 Vault 镜像级联删除仍须可靠关联 ID，禁止按标题/source 推测。
### 2026-12-16 09:00 Batch: toolbar undo visibility call-path review (read-only)

- Author and sole handoff writer: supervisor, this fresh isolated batch. Recovered the latest log tail, `git status --short`, `git diff --stat`, and the target diff. Confirmed the 08:40 `Keyboard/UI/KeyboardVibrator.swift` haptic-tier fix and its handoff are already recorded. Preserved all pre-existing tracked and untracked files; no delegation, process termination, commit, push, publication, or deployment.
- Exact clean target and evidence: `Keyboard/UI/TopToolbarView.swift` has no existing target diff. Inspected `applyToolbarConfiguration()`, `update(...)`, and host call in `Keyboard/KeyboardViewController+ChromeAndEditing.swift`. Toolbar configuration normalizes visibility and records `undoConfiguredVisible`; each update then sets undo visibility from both `showUndo` and that preference. The host derives `showUndo` and title from `undoHistory.current`, while excluding AI/translate states. The observed visibility lifecycle is closed; no distinct reachable defect was established, so no source or test file was changed.
- Completed / unfinished: bounded state recovery and one call-path review completed; no optimization justified. No outstanding landed fix was found missing its handoff. Next isolated batch: reread the newest handoff, Git status/stat, and one distinct clean target diff, then continue only with a concrete input/layout/personalization root cause. Do not repeat this undo visibility review absent new failure evidence.
- Checks and limits: final target status/diff are empty. No source changed, so required source-change checks were not run or claimed. No XCTest, Swift/Xcode build, simulator, or device acceptance. The broad reference search returned exit code 1 despite relevant matches; it is not counted as a passing check. Undo timing and toolbar rendering remain runtime-unverified. Preserve all existing changes; never infer historical Vault cascade deletion from title/source without reliable association IDs.### 2026-12-16 09:20 批次：剪贴板面板草稿隐私门禁修复

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先回收日志末尾、`git status --short`、`git diff --stat` 与目标差异；确认 09:00 撤销工具栏交接、08:40 震动档位修复及更早既有工作均已落盘记录。保留全部既有未提交/未跟踪文件，未委派、未终止进程、未提交、推送、发布或部署；本批仅触及一个生产文件：`Keyboard/UI/ClipboardPanelView.swift`。
- 根因证据与修复：`Shared/DraftRecoveryStore.swift` 的 `shouldCapture` 通过 `PrivacyGate.enforce(.persistDraft, ...)` 明确禁止安全输入框和无痕模式写入草稿；但 `Keyboard/UI/ClipboardPanelView.swift` 的 `.drafts` 分支此前直接 `DraftRecoveryStore.load()`，草稿行及“一键捞回”此前也直接调用 `onInsertText`，导致权限状态切换后仍可能展示并恢复既有草稿。本批在该文件复用 `.persistDraft` 门禁：未允许时显示隐私提示并阻止草稿列表加载；草稿预览和“一键捞回”回调再次实时校验，防止状态切换绕过。保留并合并文件中已有的剪贴板历史门禁与隐私上下文刷新改动。
- 完成/未完成：目标源码修复完成，最终目标差异已读回；未新增测试文件。`git diff --check` 退出 0（仅有既有 CRLF/LF 转换提示）；`python -X utf8 -B Tools/verify_swift_integrity.py` 通过：260 Swift files、3 Xcode targets、0 conflicts、0 unresolved members；`python -X utf8 -B Tools/ci_guardrails.py` 通过：0 warnings。
- 未验证项与下一步：未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；真实安全输入框/无痕模式切换时的面板重载、草稿按钮触达和运行时布局仍未验证。下一批先按流程读取本交接、Git 状态/stat 与目标差异，再选择不同且有新证据的日常输入/UI/布局/个性化微目标；不要重复本次草稿门禁修复。历史 Vault 镜像缺可靠关联 ID，禁止按标题/source 推断级联删除。

### 2026-12-16 09:32 Batch: emoji panel source encoding lead (read-only)

- Author and sole handoff writer: supervisor, this isolated batch. Recovered the newest handoff (09:20), Git status/stat, and target diffs first. Confirmed 09:20 clipboard draft privacy fix is already recorded and no missing landed handoff was found; preserved all tracked and untracked changes. No delegation, process termination, commit, push, publication, or deployment.
- Bounded target: `Keyboard/UI/EmojiSymbolPanelView.swift` is clean (target status and diff empty). A UTF-8 PowerShell source read displays many emoji/category strings as `?` literals, suggesting possible source data loss, but this is only a text-render observation and prior 08:20 review documented a terminal encoding false alarm. No bytes/blob comparison was performed in this short batch, so this is not established as a source defect. No production or test file changed.
- Checks/limits: completed latest handoff, Git status/stat, exact target status/diff and source read. No source change; required source-change checks were not run. No XCTest, Swift/Xcode build, simulator, or device acceptance.
- Completed / unfinished and exact next step: bounded state recovery completed; no edit justified on unverified encoding evidence. Next isolated batch should compare the exact file bytes and `git show HEAD:Keyboard/UI/EmojiSymbolPanelView.swift` for representative affected strings using explicit UTF-8 decoding, and only if question marks are present in both source and committed blob establish a source/data-loss defect and define a bounded repair. Preserve all existing work and do not repeat unrelated reviews.
### 2026-12-16 09:40 Batch: emoji panel encoding lead closed (read-only)

- Author and sole handoff writer: supervisor, this isolated batch. Recovered the latest handoff (09:32), `git status --short`, `git diff --stat`, and existing work; confirmed the prior landed fixes and handoffs are recorded. Preserved all tracked and untracked files. No delegation, process termination, source/test edit, commit, push, publication, or deployment.
- Exact target/evidence: `Keyboard/UI/EmojiSymbolPanelView.swift` is clean (target status and diff empty). Compared its working bytes with `git show HEAD:Keyboard/UI/EmojiSymbolPanelView.swift` using strict UTF-8 decoding. They are byte-identical (22,024 bytes); both have 48 literal question marks, 0 replacement characters, and 327 non-BMP code points. The displayed question marks were a terminal rendering artifact, not source corruption. No production or test change was justified.
- Checks/limits: bounded handoff/status/stat and exact target comparison completed. No source changed, so required source-change checks were not run or claimed. No XCTest, Swift/Xcode build, simulator, or device acceptance.
- Completed / exact next step: closed the encoding lead without edits. Next isolated batch should recover the latest handoff/status/stat and one distinct clean target diff, then act only on a new, evidence-backed daily input/layout/UI/personalization issue. Preserve all existing changes and do not repeat this encoding comparison absent new evidence. Historical Vault mirror cascade deletion still requires a reliable association ID; never infer it from title/source.

### 2026-12-16 10:00 Batch: contextual candidate reranker bounded review (read-only)

- Author and sole handoff writer: supervisor, this fresh isolated batch. Recovered the latest handoff (09:40), `git status --short`, `git diff --stat`, and the exact target diff first. Confirmed the earlier haptic-tier and clipboard draft privacy fixes are already recorded; preserved all tracked and untracked work. No delegation, process termination, source/test edit, commit, push, publication, or deployment.
- Exact clean target and evidence: `Keyboard/Engine/ContextualReranker.swift` has an empty target diff. Its `bonusMap(forContextBeforeCursor:)` handles numeric, classifier, and phrase-prefix context. The only bounded production caller found is `Keyboard/Engine/PinyinEngine.swift` `contextBonusMap(from:userLearning:)`, which merges this map with system and personal bigrams before candidate scoring. This static path does not establish a distinct reachable input defect, ranking regression, or safe bounded correction; no production or test file was changed.
- Completed / unfinished: state recovery and one clean candidate-input call-chain review completed. Runtime candidate ordering, language context, numeric interpretation, and personal Bigram effects remain unverified. No source-change checks were run because no source changed; no XCTest, Swift/Xcode build, simulator, or device acceptance was run. The earlier target-selection command had a Windows relative-path slicing error and was not used as evidence; exact paths were then used.
- Exact next step: a future batch should recover the newest handoff/status/stat and choose a different clean target with new evidence. Do not edit `ContextualReranker.swift` without a reproduced ranking failure or a source-supported invariant. Preserve prior settings refresh, lexicon export, narrow-screen/400pt geometry, draft protection, Vault summary clearing, host context candidate refresh, candidate width, undo lifecycle, bracket cursor snapshot, haptic tiers, clipboard privacy gate, and 16-key fuzzy cache fixes. Historical Vault mirror cascade deletion still requires a reliable association ID; never infer it from title/source.
### 2026-12-16 10:20 Batch: theme applier bounded review (read-only)

- Author and sole handoff writer: supervisor, this fresh isolated batch. Recovered the latest handoff (10:00), `git status --short`, `git diff --stat`, and the selected target before review. Confirmed the 09:20 clipboard draft privacy fix, 09:40 emoji encoding lead closure, and 10:00 contextual reranker review are already recorded. Preserved every tracked and untracked file; no delegation, process termination, commit, push, publication, or deployment.
- Exact clean target and root-cause evidence: `Keyboard/UI/ThemeApplier.swift` is clean. `ResolvedTheme.resolve(...)` computes colors and optional background imagery once for the resolved theme, while `KeyboardBackdropView.apply(theme:)` updates gradient, image, blur, and dim states. The no-image branch clears the image and hides blur/dim; the image branch sets blur visibility and effect from the current customization. `Keyboard/KeyboardViewController+ChromeAndEditing.swift:143-192` reapplies the same resolved theme to the backdrop, live dock, toolbar, and created panels during settings/theme refresh. This closed static path established no distinct reachable daily input, layout/UI, or personalization defect, so no production or test file was changed.
- Completed / unfinished: bounded target and direct host refresh review completed; no optimization was justified. Runtime background loading, blur rendering, theme switching, and narrow-width layout remain unverified.
- Checks and limits: final target status and target diff were checked and remained empty. Because no source changed, `git diff --check`, `python -X utf8 -B Tools/verify_swift_integrity.py`, and `python -X utf8 -B Tools/ci_guardrails.py` were not run or claimed passed. No XCTest, Swift/Xcode build, simulator, or device acceptance. Historical Vault mirror cascade deletion still requires a reliable association ID; never infer it from title/source.
- Exact next step: next isolated batch should reread this handoff, Git status/stat, and one distinct clean target diff, then act only on new evidence-backed input/layout/UI/personalization work. Do not repeat `ThemeApplier.swift` review without new failure evidence; preserve all existing changes.
### 2026-12-16 10:40 批次：实时翻译坞窄宽度控件重叠修复

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先读取最新交接（10:20）、`git status --short`、`git diff --stat` 与目标差异；确认此前已落盘修复及 11:40 `engine?.releaseMemory()` 回滚均已有记录。保留全部既有未提交/未跟踪文件；本批仅修改 `Keyboard/UI/LiveInputDockView.swift`，未委派、未终止进程、未提交、推送、发布或部署。
- 根因证据：`LiveInputDockView.layoutSubviews()` 在实时翻译第一行按右侧固定按钮计算 `rightEdge`，但随后用 `srcW = max(60, rightEdge - srcX)` 强行给 `sourceScroll` 保留 60pt；当安全区宽度约 250pt 且清空按钮可见时，实际剩余宽度小于 60pt，来源滚动区会越过粘贴/语音按钮。将最小宽度改为 `max(1, rightEdge - srcX)`，使滚动区严格使用按钮之间的实际剩余空间，避免几何相交；未改变固定按钮顺序或其他布局行为。
- 完成状态：目标生产文件修复完成，最终目标 diff 仅上述一行；未新增测试文件。全局既有修改均保留。
- 检查：`git diff --check` 退出 0；`python -X utf8 -B Tools/verify_swift_integrity.py` 退出 0（260 Swift files、3 Xcode targets、0 conflicts、0 unresolved members）；`python -X utf8 -B Tools/ci_guardrails.py` 退出 0（0 warnings）。最终 diff 已读取。
- 未验证项与精确下一步：未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；250/320/400pt 实际渲染、触控命中和极窄宽度下来源滚动区可用性仍未运行时验证。下一批先读取本交接、Git 状态/stat 与目标 diff，确认本行已落盘，再选择新的证据充分的日常输入/UI/布局/个性化微目标；不要重复本修复。历史 Vault 镜像缺可靠关联 ID，禁止按标题/source 推断级联删除。### 2026-12-16 11:00 Batch: glide input bounded call-path review (read-only)

- Author and sole handoff writer: supervisor, this isolated batch. Recovered the latest handoff (10:40), Git status/stat, and the exact `Keyboard/UI/LiveInputDockView.swift` diff; verified the 10:40 one-line source geometry fix (`max(1, rightEdge - srcX)`) is already landed and recorded. The earlier `engine?.releaseMemory()` rollback and its handoff are already covered by later log entries. Preserved all existing tracked/untracked work; no delegation, process termination, commit, push, publication, or deployment.
- Exact clean target and call-chain evidence: `Keyboard/Engine/GlideTypingDecoder.swift` has empty status/diff and no prior log review. Read the decoder and its production caller `Keyboard/KeyboardViewController+EventDispatch.swift`: `handleGlideInput` passes `limit: 12`; decoder resampling uses its fixed `sampleCount = 24`. The helper's arbitrary `count` edge case is not exercised by this production path. The bounded decoder-to-caller-to-`PinyinEngine.fetchGlidePool` review established no distinct reachable defect or safe correction, so no source/test edit was justified.
- Completion/checks/limits: latest handoff, status/stat, landed geometry diff, target status/diff, decoder, and direct call sites were inspected. No source changed; source-change checks were not run. No XCTest, Swift/Xcode build, simulator, or device acceptance. Glide ranking, touch normalization, and actual input behavior remain runtime-unverified. The initial broad diff request used non-matching path roots and returned no diff; the exact target diff was then read successfully.
- Exact next step: a future fresh batch should recover the latest handoff/status/stat and one distinct clean daily-input/layout/personalization target, then pursue only a source-supported root cause. Do not repeat this glide review absent new failure evidence. Preserve all existing work and the historical Vault association-ID restriction.
### 2026-12-16 11:20 批次：状态回收与既存修复核验（只读）

- 作者及唯一交接写入者：supervisor，本批隔离会话。按预算先恢复日志末尾、git status --short、git diff --stat 及上一修复目标差异；确认最新交接为 11:00，旧的 engine?.releaseMemory() 回滚及其交接已被后续记录覆盖。
- 核验结果：Keyboard/UI/LiveInputDockView.swift 仍只含 10:40 已记录的单行几何修复 max(1, rightEdge - srcX)；11:00 的 Glide 输入只读审查已完整落盘。本轮没有未交接的既有修复，也未重复修改。全量既有未提交及未跟踪文件均保留；未委派、未终止进程、未提交/推送/发布/部署。
- 本轮边界：恢复与目标选择后，为遵守收尾时限未启动新调查或源码编辑；没有新根因证据。无源码变化，故未运行源码变更检查；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。
- 完成/未完成与精确下一步：本批只完成状态回收和已落盘修复核验，没有新的产品优化。下一批从一个未重复、干净的输入/UI/个性化目标开始；先读最新日志末尾、Git 状态/stat 与单目标 diff，再依据调用链证据决定是否编辑一个生产文件。保留此前所有修复，禁止按标题/source 猜测历史 Vault 镜像级联删除。

### 2026-12-16 11:40 批次：补记 engine?.releaseMemory() 回滚交接

- 作者及唯一交接写入者：supervisor，本隔离批次。读取日志末尾、`git status --short`、`git diff --stat`，并核对 `Keyboard/Engine/PinyinEngine.swift`、`Keyboard/KeyboardViewController.swift` 的目标差异与 `releaseMemory` 调用。日志此前止于 11:20，未包含任务上下文所述 11:40 交接；本次没有重复源码改动，保留全部未提交/未跟踪文件，未委派、未终止进程、未提交、推送、发布或部署。
- 核验：当前目标差异没有新增的 `engine?.releaseMemory()` 行；`PinyinEngine.swift` 的现有差异是更早的输入取消传播及 stroke 查询去重改动。源码中仍能看到既存的内存警告与桥接导入释放调用。依据本轮任务上下文，11:40 上批已移除其新增调用并完成静态检查；由于上批交接缺失，本轮无法独立确认其具体检查输出，故不把该陈述记作本批验证通过。未改生产源码，因此本批未重跑源码变更检查。
- 完成/未完成与下一步：已补记缺失的回滚交接并读回日志；没有新的源码优化。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。下一批从最新日志、Git 状态/stat 和一个目标 diff 开始，只选择有新根因证据的微目标；保留既有修复，勿重复该回滚。历史 Vault 镜像级联删除仍须可靠关联 ID，禁止按标题/source 推断。

### 2026-12-16 12:00 批次：闲置联想上文调用链核对（只读）

- 作者及唯一交接写入者：supervisor，本批隔离会话。先读取日志末尾、Git 状态/stat 与目标差异；确认 11:40 回滚补记和 10:40 `LiveInputDockView.swift` 几何修复均已落盘。保留所有既有未提交/未跟踪文件；未委派、未终止进程、未改源码、未提交/推送/发布/部署。
- 精确目标与证据：只读检查干净目标 `Keyboard/Engine/IdlePredictionContext.swift`，及其生产调用点 `Keyboard/KeyboardViewController+InputAndCandidates.swift:1200-1233` 和引擎 `Keyboard/Engine/PinyinEngine.swift:835-855`。调用点从光标前提取末尾连续汉字片段并依权重取下一词，缺上下文时仅接受全汉字的 `lastCommittedWord`；引擎的候选消歧同样最多取 4 字上文，且与 helper 使用相同的 CJK 基本区范围。helper 在标点处截断符合其避免跨句预测的既定规则。检查未建立可复现缺陷或安全修复依据，因此没有源码/测试修改。
- 完成/未完成与检查：完成本批状态回收、已落盘修复核验和一个输入预测调用链审查；目标文件状态/diff 为空。无源码变化，未运行源码变更检查；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。运行时预测排序和真实输入行为未验证。
- 精确下一步：后续隔离批次先恢复最新交接、Git 状态/stat 与一个目标 diff，再从未重复的输入/UI/个性化目标寻找新证据；不要重复本次 helper 调用链审查或 10:40 窄宽度修复。保留此前全部工作；历史 Vault 镜像级联删除仍须可靠关联 ID，禁止按标题/source 推断。

### 2026-12-16 12:20 批次：补充词库加载失败后允许重试

- 作者及唯一交接写入者：supervisor，本批新隔离会话（cron 6b482bfa-545e-4316-af8a-2e984bed3c4c）。先读取日志末尾、Git status/stat 与 Keyboard/UI/LiveInputDockView.swift 的既有单行差异；确认 11:40 回滚补记、12:00 只读交接均已落盘，不重复改动。保留全部既有未提交/未跟踪文件；未委派、未终止进程、未提交、推送、发布或部署。
- 精确生产路径与根因证据：仅修改 Keyboard/Engine/SupplementLexicon.swift。ensureLoaded 原在 resolveResourceURL 与 UTF-8 读取之前置 isLoaded = true；guard 失败直接返回，但随后 ensureLoaded 首行会被该标记拦截，使后续资源可用时仍无法重试。Keyboard/Engine/PinyinEngine.swift:79 在初始化时加载，1767/1776 的候选路径又分别通过 phrases / rareCharacters 调用 ensureLoaded，证明后续查询存在重试入口。本批将成功标记移到三份词库索引赋值之后，失败时保留未加载状态；没有改变锁、资源查找优先级或既有内存释放路径。该缺陷为源码状态转换证据，未复现真实设备资源读取失败。
- 完成与检查：已读取最终目标 diff，仅删除原标记赋值并在成功分支末尾补回。git diff --check 退出 0（其他既有文件有 CRLF/LF 提示）；python -X utf8 -B Tools/verify_swift_integrity.py 退出 0：261 Swift files、3 Xcode targets、0 conflicts、0 unresolved members；python -X utf8 -B Tools/ci_guardrails.py 退出 0：0 warnings。目标选择时音效日志关键词 rg 退出 1，表示无匹配，不计作通过的检查；未新增测试。
- 未完成/未验证：未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；首次失败后资源恢复时的候选加载与反复失败时的读取成本尚未运行时验证。静态通过不代表编译或真机验证。
- 精确下一步：下批先读最新交接、Git status/stat 与本目标 diff，确认本次两处标记移动已落盘，不重复修复；若需独立只读审阅，仅核对 SupplementLexicon.ensureLoaded 在读取失败时 isLoaded 保持 false、成功索引赋值后为 true，以及 PinyinEngine 的初始化/候选入口。本轮未做独立审阅，不能计为审阅通过。此后仅选新的有证据微目标。保留此前全部修复；历史 Vault 镜像缺可靠关联 ID，禁止按标题/source 推断级联删除。


### 2026-12-16 12:40 批次：组合态清理调用链核对（只读）

- 作者及唯一交接写入者：supervisor，本批新隔离会话。先读日志末尾、Git status/stat 与 Keyboard/Engine/SupplementLexicon.swift 的两处标记移动差异，确认 12:20 词库加载重试修复及交接已落盘；11:40 回滚补记也已存在，不重复修复。保留全部既有未提交/未跟踪文件；未委派、未停止进程、未提交/推送/发布/部署。
- 精确范围与证据：只读目标 Keyboard/Engine/KeyboardCompositionState.swift；最终目标 status/diff 均为空。读取其 clearComposing 和直接调用 Keyboard/KeyboardViewController+InputAndCandidates.swift:437-444：调用方先取消候选任务、递增代际并按参数清理宿主标记，再清空组合态。目标保留中英文模式、大小写与引号状态符合 Tests/KeyboardCompositionStateTests.swift:4-48 的既有测试意图（仅阅读，未运行）；直接宿主路径另有引号重置与 lastSelectionUndo 清理入口。有限调用链未建立新的可达缺陷，因此没有产品源码或测试变更。
- 检查与未验证：读取最终目标 diff/status，命令退出 0；上批词库差异与日志一致，但本批未执行独立完整审阅，也不计为独立审阅通过。无源码变化，未运行 git diff --check、python -X utf8 -B Tools/verify_swift_integrity.py 或 python -X utf8 -B Tools/ci_guardrails.py，不宣称通过。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；宿主回调时序、撤销与引号运行时行为仍未验证。终端 rg 曾显示 Unicode 乱码，精确 UTF-8 读取显示源码引号正常，未据乱码修改。
- 完成/未完成与精确下一步：完成状态回收、既有修复核对与一个组合态清理只读检查，没有新优化。三分钟后仅收尾写交接。下批先读最新日志末尾、Git status/stat 与一个不同干净目标 diff；不要无新失败证据重复本组合态审查。继续保留此前全部设置刷新、词库导出、几何、草稿、Vault 摘要、上文候选、候选宽度、撤销、括号快照与模糊音缓存键等修复；历史 Vault 镜像级联删除必须有可靠关联 ID，禁止按标题/source 猜测。

### 2026-12-16 13:20 批次：补充词库加载状态只读核验

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先读取日志末尾、`git status --short`、`git diff --stat` 与 `Keyboard/Engine/SupplementLexicon.swift` 最终目标差异；确认 12:20 词库加载重试修复和 11:40 回滚交接均已落盘。保留全部既有未提交/未跟踪文件；未委派、未终止进程、未改源码、未提交/推送/发布/部署。
- 核验范围及根因状态：按上批明确下一步，只读核对 `ensureLoaded` 状态转换及 `PinyinEngine.swift` 直接入口。资源定位/UTF-8 读取失败的 guard 在 `isLoaded = true` 之前返回；成功路径先赋值 `rareCharsMap`、`phrasesByAbbr`、`phrasesByT9`，再将 `isLoaded` 置 true。构造时有一次 `ensureLoaded(nearDatabaseURL:)`；候选查询分别经 `phrases(forAbbr:)`、`rareCharacters(forSyllable:)` 再次调用；`releaseMemory()` 清空索引并复位标记。因此失败后可由后续入口重试，成功后才视为已加载。本批未发现新的可达缺陷，不重复修改。
- 完成与检查：完成日志/状态/stat/目标 diff 回收、既有修复核对和指定只读调用链复核；最终目标 diff 与 12:20 记录的两处标记移动一致。无源码变化，未运行 `git diff --check` 或 Python 源码检查，不宣称通过；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。资源真实读取失败后的恢复仍未做运行时验证。
- 精确下一步：下个隔离批次先读最新交接末尾、Git 状态/stat 和单一目标 diff，确认本修复已记录；随后只选一个未重复、有源码证据的日常输入/UI/布局/个性化微目标。此前修复全部保留；历史 Vault 镜像缺可靠关联 ID，禁止按标题/source 推断级联删除。

### 2026-12-16 13:40 批次：工作区与交接状态回收（只读）

- 作者及唯一交接写入者：supervisor，本批隔离会话。先读取日志末尾、`git status --short`、`git diff --stat` 和工作区现有差异；确认 11:40 回滚补记、12:20 `SupplementLexicon.swift` 加载失败后可重试修复及 13:20 只读核验均已落盘。未改任何产品源码，保留全部未提交/未跟踪文件；未委派、未终止进程、未提交/推送/发布/部署。
- 本批结果与证据：状态显示 54 个已跟踪文件有差异，且存在未跟踪源码、测试、数据和文档；差异覆盖多个输入、布局及 AI 体验文件。检查日志末尾后确认最近修复已经交接。本批没有在大量既有差异中找到一个可凭当前回收证据确认、且不重复既有修复的新根因，因此不为制造改动而编辑文件。未执行完整进程枚举；运行时快照显示没有活动 exec 会话或子代理。
- 检查及未验证：已回收并读回最新日志、Git 状态和统计。无源码变更，未运行 `git diff --check`、`python -X utf8 -B Tools/verify_swift_integrity.py` 或 `python -X utf8 -B Tools/ci_guardrails.py`，不宣称通过；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。首个全量 diff 输出过长且不完整，不将其视作目标文件的最终差异审阅。
- 精确下一步：新隔离批次从日志末尾、Git 状态/stat 与单个干净目标 diff 开始；选一个未重复、根因证据清楚的日常输入/UI/布局/个性化微目标，确认目标文件没有既有改动再动手。保留本工作区全部未提交/未跟踪文件及此前修复；历史 Vault 镜像缺可靠关联 ID，禁止按标题/source 推断级联删除。
### 2026-12-16 15:21 批次：快捷设置 Unicode 显示线索核实（只读）

- 作者及唯一交接写入者：supervisor，本次隔离批次。先回收本日志末尾、`git status --short`、`git diff --stat` 与 `SupplementLexicon.swift` 目标差异；确认 11:40 `engine?.releaseMemory()` 撤回和 12:20 词库加载失败重试修复均已在源码及后续交接中记录，不重复修改。工作区含大量既有 tracked/untracked 改动，全部保留；未委派、未终止进程、未提交/推送/发布/部署。
- 本轮单目标：`Keyboard/UI/QuickSettingsSheetView.swift` 起初干净。PowerShell 源码显示把无痕模式装饰符呈为 `??`，一度怀疑多个快捷设置标题含字面问号。精确编辑匹配失败并返回原文为 `🕶 无痕模式已开启…`；据此更正为终端 Unicode 显示伪象。未有任何源文件写入。最终该目标 status/diff 为空。
- 完成/未完成：完成有界状态回收、核对既有修复与一项设置面板显示线索；没有成立的新产品缺陷或源码优化，本批不改动。由于源码未变，未运行 `git diff --check` 或两个 Python 源码检查；不声称通过。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。
- 精确下一步：下一隔离批次先读取本日志最新末尾、Git status/stat 与一个干净目标差异，再检查一个不同且有明确证据的日常输入/UI/布局/个性化问题；不要重做本次 Unicode 显示线索或已记录修复。保留全部现存工作；历史 Vault 镜像级联删除仍必须依赖可靠关联 ID，不得按标题/source 推测。

### 2026-12-16 15:40 批次：顶栏窄宽度布局核对（只读）

- 作者及唯一交接写入者：supervisor，本批隔离会话。先读取日志末尾、`git status --short`、`git diff --stat` 和 `Keyboard/Engine/SupplementLexicon.swift` 差异；确认 12:20 词库加载失败可重试修复已落盘且后续核验已有记录，未见待补交接的源码改动。保留全部既有 tracked/untracked 文件；未委派、未终止进程、未提交/推送/发布/部署。
- 目标与证据：检查干净目标 `Keyboard/UI/TopToolbarView.swift`（status/diff 均为空）及 `layoutSubviews()` 的空闲工具簇布局。左右簇分别按自身 fitting size 布局；右簇遇到窄宽度时从左簇末端之后起排，`idleScrollView.contentSize` 覆盖右簇末端并据此启用横向滚动。当前源码证据未形成新的可达布局缺陷或安全修改依据，本批未编辑生产文件/测试。
- 完成/检查：已回读本日志、状态/stat、词库修复目标差异与顶栏目标实现；最终无源码 diff。初次候选文件读取因使用了不存在的 `Keyboard/UI/KeyboardToolbarView.swift` 路径而失败，随后按实际文件名完成检查；失败命令不计为通过检查。无源码变化，未运行 `git diff --check` 或 Python 静态检查；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。窄屏实际触控与运行时滚动仍未验证。
- 精确下一步：下一隔离批次先恢复本日志最新末尾、Git 状态/stat 与单个目标 diff，再选择一个不同且干净的输入/UI/布局/个性化目标，只在调用链证据支持时实施单文件微改。不得重复本次顶栏检查或已记录修复；保留全部现存工作。历史 Vault 镜像级联删除仍要求可靠关联 ID，禁止按标题/source 猜测。
### 2026-12-16 16:00 批次：表情面板输入与布局核对（只读）

- 作者及唯一交接写入者：supervisor，本批隔离会话。先读取交接日志末尾、`git status --short`、`git diff --stat` 与 `Keyboard/Engine/SupplementLexicon.swift` 目标差异；确认 11:40 `engine?.releaseMemory()` 回滚及 12:20 词库加载失败重试修复均已由源码和后续交接记录覆盖，最新既有交接为 15:40。工作区含大量既有 tracked/untracked 修改，全部保留；未委派、未终止进程、未提交/推送/发布/部署。
- 目标与证据：仅检查原本干净的 `Keyboard/UI/EmojiSymbolPanelView.swift`。核对分类/子分类数据、类别切换后的列表重载、插入与常用表情记录、隐私模式门控、长按退格计时器停止入口，以及网格和底栏布局。现有调用与状态更新未形成可证实的新输入或 UI 缺陷；最终该文件 status/diff 为空。本批不改源码或测试。
- 完成/未完成与检查：完成有界状态回收、既有修复核对和一个表情面板只读检查。无源码变化，未运行 `git diff --check` 或 `python -X utf8 -B Tools/verify_swift_integrity.py`、`python -X utf8 -B Tools/ci_guardrails.py`，不宣称检查通过；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。触控、键盘宿主回调及真实设备布局未验证。
- 精确下一步：下批先读取最新交接末尾、Git status/stat 与一个目标 diff；选择不同且干净、根因证据明确的日常输入/UI/布局/个性化微目标，只在调用链证据支持时做单文件更改。不要重复本次 EmojiSymbolPanelView 检查或 11:40 回滚处理；保留全部现存改动。历史 Vault 镜像级联删除仍须可靠关联 ID，禁止按标题/source 推断。
### 2026-12-16 16:20 批次：键盘语音面板输入链路核对（只读）

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先读取本日志末尾、`git status --short`、`git diff --stat` 和工作区差异；确认 11:40 `engine?.releaseMemory()` 回滚、12:20 词库加载失败重试修复均已由后续交接覆盖，不重复修改。状态含 56 个已跟踪文件差异及多个未跟踪文件，全部保留；未委派、未终止进程、未提交/推送/发布/部署。
- 本轮目标：原本干净的 `Keyboard/UI/VoiceInputPanelView.swift`（目标 status/diff 为空）。只读检查录音启动、语音授权回调、停止/收尾、文本插入和语音面板引用点。现有 `recordingSessionID` 用于启动看门狗；授权与识别/翻译回调另有状态或取消判断，但本次有限检查未取得足以证明新缺陷并安全修复的调用链证据。因此未修改生产源码或测试，不为制造改动继续调查。
- 完成、检查及未验证：完成既有修复回收、状态/stat/diff 摘要核对和一个干净目标的只读检查；最终无源码变化。初次全工作区 diff 输出超长、不完整，不把它当成全部最终差异审阅。无源码变化，未运行 `git diff --check` 或两个 Python 静态检查，不宣称通过；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。授权回调与旧录音异步结果的运行时交错行为未验证。
- 精确下一步：下个隔离批次从最新日志末尾、Git 状态/stat 和一个干净目标 diff 开始；另选未重复的日常输入/UI/布局/个性化目标，仅在根因和调用链证据充分时实施单文件微改。保留所有现存未提交/未跟踪文件及此前修复；历史 Vault 镜像级联删除仍须可靠关联 ID，禁止按标题/source 推断。
### 2026-12-16 16:40 批次：截图面板输入状态线索（只读，预算超时）

- 作者及唯一交接写入者：supervisor，本批隔离会话。已读取日志末尾、Git status/stat 和目标 diff；既有 11:40 回滚补记和 12:20 词库加载重试交接均存在，不重复修复。SupplementLexicon.swift 最终差异仍仅将 isLoaded 成功标记移到索引赋值之后。保留全部既有未提交/未跟踪文件，未委派、未终止进程、未提交/推送/发布/部署。
- 精确范围与证据：目标 D:\Lingxi\Keyboard\UI\ScreenshotVisionPanelView.swift 原本干净，最终 status/diff 仍为空。只读看到 scanLatestScreenshot:453 开始取消任务并失效 generationGate；handleInsert:983 从 generatedText 取可插入文本，updateButtonsEnabled:990 同样依赖 generatedText。该扫描入口可见段未清空 generatedText，但本批没有完成其他入口及状态路径核对，因此只记录待证实线索，不认定可达缺陷、不修改源码。
- 完成/未完成及检查：完成状态恢复与单目标有限阅读，没有产品优化。首次全量 diff 过长不完整，不算全部差异审阅；一条 rg 使用 Windows 不支持的路径通配符退出 1，随后已改用有效 Keyboard 目录查询获得引用点。无源码变更，未运行 git diff --check、python -X utf8 -B Tools/verify_swift_integrity.py 或 python -X utf8 -B Tools/ci_guardrails.py，不宣称通过。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；未进行独立审阅。16:49:38 读到本机时间，已超六分钟目标，本批回收/查询未严格控制在三分钟调查窗口，记录为执行预算偏差；此后仅追加交接，不再调查。
- 精确下一步：下批先恢复最新日志与目标 diff；仅只读核对上述文件 prepare、presentDetectedScreenshot、scanLatestScreenshot 全部成功/失败分支及 Keyboard/KeyboardViewController+PanelWiring.swift 的 wireScreenshotPanel，判断新扫描期间旧 generatedText 是否仍可通过复制/插入按钮提交。证据不足即结束，证实后再决定单文件修复；本批不计修复或审阅通过。此前全部修复保留，历史 Vault 镜像级联删除禁止按标题/source 猜测关联 ID。

### 2026-12-16 17:00 批次：截图扫描旧结果线索续查（只读）

- 作者及唯一交接写入者：supervisor，本批隔离会话。已读取日志末尾、git status --short、git diff --stat 和 Keyboard/Engine/SupplementLexicon.swift、Keyboard/UI/ScreenshotVisionPanelView.swift 目标差异。最新既有交接为 16:40；11:40 回滚补记与 12:20 词库重试修复已有记录，词库差异仍仅为成功标记移动，不重复修改。保留全部既有未提交/未跟踪文件；未委派、未终止进程、未提交/推送/发布/部署。
- 精确范围与证据：D:\Lingxi\Keyboard\UI\ScreenshotVisionPanelView.swift:453-570 的 scanLatestScreenshot 入口取消生成并替换 outputTextView 文本，但已读范围未清空 generatedText；965-995 的复制、插入和按钮启用均依赖 generatedText。读图按钮 124-125 直接进入扫描。此证据支持继续核对旧结果状态，但本批没有读完 prepare、presentDetectedScreenshot、相册后半段及宿主回调，不宣称已证实完整可达缺陷，也未修改源码或测试。
- 完成/未完成与检查：完成有界状态恢复、既有词库差异核验及上述局部只读续查；最终目标 git diff 退出 0 且为空。首次日志尾部输出有部分截断，不把它算作完整历史审阅；最新 16:40 交接完整可见。17:02:51 已到调查窗口末尾，随后停止新增调查和源码修改，仅收尾。无源码变化，未运行 git diff --check、python -X utf8 -B Tools/verify_swift_integrity.py 或 python -X utf8 -B Tools/ci_guardrails.py，不宣称通过；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收，未进行独立审阅。
- 精确下一步：下一隔离批次先回收最新日志/status/stat/目标 diff；只读补齐同文件 298-350（prepare、presentDetectedScreenshot）、561-640（相册扫描结尾、失败分支与 startVisionRecognition 清理）及 Keyboard/KeyboardViewController+PanelWiring.swift 的 wireScreenshotPanel（约 215 行起），确认所有调用方是否在扫描前重置 generatedText。不要重复已读扫描前半段和复制/插入方法；仅在调用链闭合且三分钟内仍有预算时决定单文件修复，否则记录结论后结束。运行时交错与真实设备行为仍未验证。保留此前全部修复；历史 Vault 镜像级联删除禁止按标题/source 猜测关联 ID。

### 2026-12-16 17:20 批次：拼音切分器有界审查（只读）

- 作者与唯一交接写入者：supervisor，本批全新隔离会话。先读取日志末尾、`git status --short`、`git diff --stat` 及 `Keyboard/Engine/SupplementLexicon.swift` 与 `Keyboard/UI/ScreenshotVisionPanelView.swift` 目标差异，确认 11:40 `engine?.releaseMemory()` 回滚、12:20 词库加载重试修复、10:40 `LiveInputDockView` 窄源区几何修复及 16:40/17:00 截图面板审查均已落盘并有交接记录，不重复改动。保留全部既有未提交/未跟踪文件；不委派、不终止进程、不提交、不推送、不发布、不部署。
- 精确目标与证据：`Keyboard/Engine/PinyinSegmenter.swift` 干净（status/diff 均为空），此前未审查。完整读取约 600 行源码，覆盖全拼 Viterbi 切分（含 zh/ch/sh 简拼回退与单音节歧义补充）、T9 九宫格数字切分、7 种双拼方案统一展开、音节别名归一化与有界 LRU 缓存。切分逻辑、缓存淘汰、别名映射、T9 前缀匹配、双拼键对展开均一致，未发现可明确触及的输入链路缺陷或安全有界修正。唯一关注点：`validNextLetters(for:scheme:)` 对非全拼方案直接返回空集，双拼用户无动态热区过滤，但函数注释明确限定全拼，属设计选择；确认此行为需检查调用方，超出本批时间预算，不作为缺陷处理。
- 完成/未完成：有界状态回收与 `PinyinSegmenter.swift` 全量源码审查完成，无源码改动或测试新增。运行时切分结果、候选排序、T9 锁定音节及双拼展开的实际输入行为仍未验证。
- 检查：无源码改动，故未运行 `git diff --check`、`python -X utf8 -B Tools/verify_swift_integrity.py` 或 `python -X utf8 -B Tools/ci_guardrails.py`，不宣称通过。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。
- 精确下一步：下一批先回收最新日志、`git status`/`stat` 与一个不同且干净的输入/UI/布局/个性化目标 diff，仅在有明确根因证据时做单文件修复。不要重复本批 `PinyinSegmenter.swift` 审查或 16:40/17:00 截图面板审查。保留此前全部工作；历史 Vault 镜像级联删除必须依赖可靠关联 ID，不按标题/source 篡改。
### 2026-12-16 17:40 批次：截图面板旧识别结果残留修复

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先读取日志末尾、`git status --short`、`git diff --stat` 及 `Keyboard/Engine/SupplementLexicon.swift` 目标差异；确认 11:40 `engine?.releaseMemory()` 回滚、12:20 词库加载重试修复及 15:40–17:20 各只读审查均已落盘并有交接记录，不重复改动。保留全部既有未提交/未跟踪文件；未委派、未终止进程、未提交/推送/发布/部署。
- 目标与根因证据：`Keyboard/UI/ScreenshotVisionPanelView.swift`（目标在修复前 status/diff 为空，本批唯一作者）。调用链闭合确认缺陷：`generatedText`（第 38 行状态）仅在 `startVisionRecognition`（621 行）清空；但 `scanLatestScreenshot`（453 行，入口含 prepare、读图按钮 125、预设切换 424、retry/stop 961）、`presentDetectedScreenshot`（314 行，相册/粘贴板进入）及相册读取成功/失败分支（561–608）均只替换 `outputTextView` 而未清空 `generatedText`。`updateButtonsEnabled`（991 行）依据残留的 `generatedText` 启用复制/插入，导致用户启动新一轮扫描后仍可提交上一轮旧结果。属日常输入链路可达缺陷。
- 改动（单生产文件，两处）：`scanLatestScreenshot` 在 `generationGate.invalidate()`/`streamTask?.cancel()` 后新增 `generatedText = ""`（与已失效的旧生成结果语义一致）；`presentDetectedScreenshot` 在重置 captured 字段后新增 `self.generatedText = ""`。未改其他文件或测试。
- 完成与检查：有界状态回收、既有修复核对、目标调用链只读审查与单文件修复完成。已读最终 diff（仅上述两行新增）；`git diff --check` 退出 0；`python -X utf8 -B Tools/verify_swift_integrity.py` 通过（260 文件、3 目标、0 冲突、0 未解析成员，退出 0）；`python -X utf8 -B Tools/ci_guardrails.py` 通过（0 警告，退出 0）。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收，静态结果不等于运行时验证。
- 未验证项与精确下一步：运行时交错（扫描进行中用户点复制/插入的竞态）与真实设备按钮可用性未验证。下批先回收最新日志、`git status`/`stat` 与一个不同且干净的输入/UI/布局/个性化目标 diff，仅在调用链证据充分时做单文件微改；不要重复本批截图面板修复或已记录的 PinyinSegmenter、Emoji、Voice、TopToolbar 审查。保留此前全部工作；历史 Vault 镜像级联删除必须依赖可靠关联 ID，禁止按标题/source 猜测。


### 2026-12-16 18:00 批次：既有修复与交接回收（只读）

- 作者及唯一交接写入者：supervisor，本批隔离会话。读取最新日志末尾、git status --short、git diff --stat 和目标最终差异；确认 11:40 回滚补记已存在，12:20 SupplementLexicon.swift 成功加载标记移动与 17:40 ScreenshotVisionPanelView.swift 两处 generatedText 清空均已落盘并有交接，不重复修改。保留全部既有未提交/未跟踪文件；未委派、未终止进程、未提交/推送/发布/部署。
- 精确路径及证据：D:\Lingxi\Keyboard\Engine\SupplementLexicon.swift 差异仍为读取成功、索引赋值后设置 isLoaded；D:\Lingxi\Keyboard\UI\ScreenshotVisionPanelView.swift 差异仍为 presentDetectedScreenshot、scanLatestScreenshot 各清空一次 generatedText。以上仅核对既存 diff 与交接一致，不将本轮算作完整独立审阅或运行时验证。
- 完成/未完成：本轮只完成状态回收和既有修复核验，没有新增产品优化、源码或测试修改。候选选择未形成真实存在且未重复的单文件检查目标；对并不存在的 Keyboard/Engine/FuzzyPinyin.swift 执行 git diff 虽返回 0 且为空，不能证明文件干净或完成审查。rg --files -g AGENTS.md 返回 1（未匹配），不计为检查通过。18:01:19 后的目标选择调用在 18:03:46 返回，超过调查窗口；此后立即停止新调查/源码修改，只收尾写交接。
- 检查与未验证：最终读取上述两个目标 diff，命令退出 0。无源码变化，未运行 git diff --check、python -X utf8 -B Tools/verify_swift_integrity.py 或 python -X utf8 -B Tools/ci_guardrails.py，不宣称通过；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。未验证宿主时序、实际渲染和触控。
- 精确下一步：下一隔离批次先读本日志末尾、Git status/stat 与一个实际存在的目标 diff；可从已列出的 Keyboard/Engine/SmartCandidateHelper.swift 选题前先核对既有日志是否已审查，未重复且有预算才沿直接调用点确认根因。不要重复截图面板清空或词库标记修复。所有既有修复保留；历史 Vault 镜像级联删除必须有可靠关联 ID，禁止按标题/source 猜测。


### 2026-12-16 18:20 Batch: bounded smart candidate helper inspection (read-only)

- Author and sole handoff writer: supervisor, this isolated batch. Recovered the latest handoff, git status --short and git diff --stat. Existing 11:40 rollback, 12:20 lexicon retry and 17:40 screenshot cleanup handoffs are present; their source state was reported by the 18:00 handoff, not independently reread in this batch. Preserved all tracked/untracked work; no delegation, process termination, commit, push, publication or deployment.
- Exact target and evidence: D:\Lingxi\Keyboard\Engine\SmartCandidateHelper.swift exists and its status/diff are empty. Read its source and searched direct references in Keyboard: input paths use extraCandidates, isVToolQuery, isUToolQuery and contextCompletions; idle prediction uses emojiPredictions. The bounded inspection found no established new reachable defect or justified repair. Reference search is not a completed caller audit. No production or test file changed.
- Completed/checks/limits: status recovery and one bounded clean-target inspection completed; target diff was empty. No source-change checks were run or claimed passed: git diff --check, python -X utf8 -B Tools/verify_swift_integrity.py, python -X utf8 -B Tools/ci_guardrails.py. No XCTest, Swift/Xcode build, simulator or device acceptance. Runtime input, ordering and completion behavior remain unverified. Initial handoff append suffered PowerShell pipe encoding loss; only this batch's corrupted suffix was replaced through exact edit and read back. An out-of-range read was corrected; neither failed operation is a passed check.
- Exact next step: recover the latest log/status/stat and one actual clean target diff, then select a distinct input/UI/layout/personalization target only with concrete root-cause evidence. Do not count this limited inspection as full independent review or repeat prior fixes without new evidence. Preserve all existing work. Historical Vault mirror cascade deletion requires a reliable association ID; never infer one from title/source.


### 2026-12-16 18:40 批次：既有 UI 目标去重与状态回收（只读）

- 作者及唯一交接写入者：supervisor，本隔离批次。读取日志末尾、`git status --short`、`git diff --stat` 和一个干净目标的精确状态/差异。确认 18:20 的 SmartCandidateHelper 有界检查已交接，11:40 `engine?.releaseMemory()` 回滚及其后续记录存在；不重复修改。保留所有已修改及未跟踪文件；未委派、未终止进程、未提交、推送、发布或部署。
- 目标与证据：`Keyboard/UI/QuickSettingsSheetView.swift` 状态干净、目标 diff 为空，但日志已有多次审查（快捷设置状态流、宿主刷新/持久化及布局等；另有两次 Unicode 显示伪象核查）。本轮快速读取确认该目标仍是既有设置面板，未继续重复审查。已列出的其他干净 UI 候选 `EmojiSymbolPanelView.swift`、`ThemeApplier.swift`、`TopToolbarView.swift`、`VoiceInputPanelView.swift` 也在日志中有既往审查/编码线索记录；未发现新的、未重复且有证据的极小目标。
- 完成/未完成及检查：完成本批日志与 Git 状态/stat 回收，以及 QuickSettings 目标 status/diff 核验；无源码或测试变化。未运行 `git diff --check`、`python -X utf8 -B Tools/verify_swift_integrity.py`、`python -X utf8 -B Tools/ci_guardrails.py`（仅源码改变时要求），也未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。不得将既往静态结果视为本批运行时验证。
- 精确下一步：后续隔离批次先读本交接末尾、Git status/stat 与一个实际存在的目标 diff；从尚未审查的输入/布局/个性化文件中，只在发现新调用链证据后实施至多一个单文件微修。保留所有现存更改；历史 Vault 镜像级联删除仍必须有可靠关联 ID，禁止按标题/source 推断。

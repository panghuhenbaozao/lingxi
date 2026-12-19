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

### 2026-12-16 19:00 Batch: bounded recovery and next-target selection (read-only)

- Author and sole handoff writer: supervisor, this isolated batch. Recovered the log tail, `git status --short`, `git diff --stat`, and the complete existing tracked diff. Latest prior handoff is 18:40; 11:40 `engine?.releaseMemory()` rollback and its later handoff are present. Preserved all existing changes, including the modified test and untracked database/script/batch file; no delegation, process termination, commit, push, publication, or deployment.
- This batch: existing worktree diff is confined to `Tests/test_claude_code_quality_hook.py` (17 insertions, 8 deletions); untracked paths are `Tools/data/lingxi.db`, `Tools/fix_test_encoding.py`, and `"\346\216\250\351\200\2018.1\345\210\206\346\224\257.bat"`. Selected the actual, unmentioned UI candidate `Keyboard/UI/AIAssistantPanelView.swift`; its exact target status and diff are empty. No source or test edits were made and no unsupported defect was inferred.
- Checks and limits: handoff recovery and candidate selection completed; final target status/diff read. Since no source changed, source-change checks were not run: `git diff --check`, `python -X utf8 -B Tools/verify_swift_integrity.py`, and `python -X utf8 -B Tools/ci_guardrails.py`. No XCTest, Swift/Xcode build, simulator, or device acceptance.
- Exact next step: next isolated batch should recover this entry and current status/stat, then perform a bounded read-only call-chain review of `Keyboard/UI/AIAssistantPanelView.swift`; edit at most this one production file only if that review establishes a new reachable root cause and a safe minimal correction. Preserve every existing change and the historical Vault association-ID restriction.

### 2026-12-16 19:20 批次：AI 面板有界调用链复核（只读）

- 作者及唯一交接写入者：supervisor，本批隔离会话。先读取日志末尾、`git status --short`、`git diff --stat` 与现有目标差异；最新交接为 19:00，11:40 `engine?.releaseMemory()` 回滚已有记录，未重复改动。保留所有既有修改和未跟踪文件；未委派、未终止进程、未提交/推送/发布/部署。
- 精确目标与范围：`D:\Lingxi\Keyboard\UI\AIAssistantPanelView.swift`，目标 status/diff 为空。局部读取 prepare、自由提问、粘贴/清空、离线处理、追问/精调及流式请求的版本恢复路径。初步怀疑 streamPrompt 异常分支未恢复版本栏，经读取 1766-1774 行证伪：异常分支已有 `refreshDraftBar()`，不构成缺陷，本批未修改源码。粘贴新提示后旧生成结果是否应保留为可复制/插入输出，现有调用点不足以确定产品预期，未按猜测更改。
- 完成/未完成：完成有界目标审查与最终目标 diff 核对，无生产或测试文件改动；这不是全文件审计。最终 `git status --short` 仍仅有此前已记录的日志修改及三个未跟踪路径（`Tools/data/lingxi.db`、`Tools/fix_test_encoding.py`、`推动8.1分支.bat`），本批均未触碰。由于源码未变，未运行 `git diff --check`、`python -X utf8 -B Tools/verify_swift_integrity.py` 或 `python -X utf8 -B Tools/ci_guardrails.py`，不宣称通过；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。
- 精确下一步：后续隔离批次从另一个实际存在、未重复审查且目标 diff 干净的日常输入/UI/布局/个性化文件开始，先核对日志末尾和当前 Git 状态；沿直接调用链寻找可证实根因，仅在证据充分时做单文件微修。可将“粘贴后旧结果是否应保留”作为独立只读产品行为核对，不要直接假定应清空。保留此前全部工作；历史 Vault 镜像级联删除必须有可靠关联 ID，禁止按标题/source 猜测。
### 2026-12-16 19:40 批次：粘贴新输入时清除失效 AI 结果

- 作者及唯一交接写入者：supervisor，本批隔离会话。先读到的日志最新记录为 19:20；核实 11:40 `engine?.releaseMemory()` 回滚及之后补充的交接均已落盘。Git 初始状态为既有日志修改和 3 个未跟踪路径，生产源码目标此前干净；保留全部既有文件，不委派、不终止进程、不提交/推送/发布/部署。
- 精确目标与根因证据：`Keyboard/UI/AIAssistantPanelView.swift` 的 `handlePasteIntoInputBox()` 成功分支将新剪贴板内容写入 `inputDraft` 并把输出区改成“已粘贴”提示，却未清除 `generatedText`、`sessionDrafts` 或 `followUpAnchorText`；`updateActionButtonsEnabled()` 以非空 `generatedText` 决定复制/插入可用，且插入处理直接读取该旧值。因此新输入界面仍可能让用户复制/插入上一轮答案。空剪贴板分支未改。
- 完成：仅修改上述一个生产文件。成功粘贴后清除失效回答、思考文本、追问锚点及多版本草稿，隐藏并清空思考视图，再刷新操作按钮。最终 diff 已读，只有该文件上述改动；未增加测试。
- 检查：`git diff --check` 退出 0；`python -X utf8 -B Tools/verify_swift_integrity.py` 退出 0（260 Swift files、3 Xcode targets、0 conflicts、0 unresolved members）；`python -X utf8 -B Tools/ci_guardrails.py` 退出 0（0 warnings）。Git 显示既有 CRLF→LF 提示，不影响命令退出结果。
- 未验证与后续：未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；因此静态检查不代表运行时验证。下一隔离批次先读最新日志、Git status/stat 与目标 diff，保留本次和所有既有改动，再选一个未重复且有调用链证据的极小输入/UI/布局/个性化目标。历史 Vault 镜像级联删除仍须可靠关联 ID，禁止按标题/source 推断。
### 2026-12-16 20:00 批次：既有交接核对与目标去重（只读）

- 作者及唯一交接写入者：supervisor，本批隔离会话。按要求读取日志末尾、Git status/stat、`Keyboard/UI/AIAssistantPanelView.swift` 当前差异；确认 19:40 粘贴新输入时清理失效 AI 结果的单文件改动和交接均已落盘，源码差异与记录一致。保留所有既有修改及未跟踪文件；未委派、未终止进程、未提交/推送/发布/部署。
- 本批完成/未完成：有限回收后，两个候选均因日志已有对应审查/修复记录而排除：`ClipboardPanelView.swift` 已有草稿隐私门禁修复，`KeyboardVibrator.swift` 已有震动档位修复及缓存行为审查。本批没有源码或测试变化，也未把上述既有记录算成本批新审查或验证；没有发现待补写的 19:40 已完成工作。
- 检查与限制：已核对候选目标的精确 status/diff（均干净）并读到相关既有记录。无源码变化，未运行 `git diff --check` 或两个 Python 静态检查；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。未提交、推送、发布或部署。
- 精确下一步：下一隔离批次重新读取本日志最新末尾、Git status/stat 与单个目标 diff；从尚未在日志审查且当前干净的 `Keyboard/UI` 或输入链路文件中选一个目标，先闭合直接调用链并找出可证实的新根因，再决定是否做至多一个生产文件微改。不得重复本批两个排除目标或 19:40 粘贴修复；保留所有现存工作。源码若有变化，读最终 diff 并执行 `git diff --check`、`python -X utf8 -B Tools/verify_swift_integrity.py`、`python -X utf8 -B Tools/ci_guardrails.py`。历史 Vault 镜像级联删除必须有可靠关联 ID，禁止按标题/source 推断。
### 2026-12-16 20:20 Batch: 状态回收与已落盘修复核对（只读）

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。读取日志末尾、`git status --short`、`git diff --stat` 和 `Keyboard/UI/AIAssistantPanelView.swift` 精确 diff。日志已有 11:40 `engine?.releaseMemory()` 回滚交接；19:40 粘贴新输入后清理失效 AI 结果的修复也已在日志记录，20:00 已核对其落盘。本批核对当前目标仍是该修复，不重复修改。保留所有既有 tracked/untracked 文件；未委派、未终止进程、未提交/推送/发布/部署。
- 当前状态记录：AIAssistantPanelView.swift 的 diff 为 9 行新增，包含清除 follow-up anchor、生成/思考内容及 session drafts，并刷新操作按钮，与已记录的 19:40 修复一致。工作区另有 `Tests/test_claude_code_quality_hook.py`、`Tools/claude_code_quality_hook.py` 的既有修改及 `Tools/data/lingxi.db`、`Tools/fix_test_encoding.py`、`推动8.1分支.bat` 未跟踪项；本批未检查或触碰其内容，全部保留。日志本身已有本批前修改。
- 完成/未完成：完成有限状态回收、11:40 遗留核对及目标修复落盘核对；未发现待补写的既有生产修复，也未开始新的源码调查或修改。下批从本日志末尾、Git status/stat 与一个不同且干净的输入/UI/布局/个性化目标 diff 开始，先沿调用链确认新根因后再决定是否单文件修复；不得重复本批确认的工作。
- 检查与限制：本批无源码变化，未运行 `git diff --check` 或两个 Python 静态脚本，不声称其通过；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。19:40 的历史静态检查结果属于该批记录，不是本批执行结果。
### 2026-12-16 20:40 批次：语音采集引擎有界调用链核对（只读）

- 作者及唯一交接写入者：supervisor，本全新隔离批次。先读取日志末尾、`git status --short`、`git diff --stat` 和完整既有 tracked diff；确认 20:20 交接已落盘、19:40 粘贴后清除失效 AI 回答修复仍在差异中，也核对 11:40 `engine?.releaseMemory()` 回滚记录已有后续交接。保留所有既有修改及未跟踪文件；未委派、未终止进程、未提交/推送/发布/部署。
- 精确目标与证据：`D:\Lingxi\Keyboard\Engine\WebKitAudioCaptureEngine.swift` 原先干净，目标 diff 为空。追踪 `startCapture()` 到 `VoiceInputPanelView.startWebKitDirectInKeyboardRecording()`、`onPCMChunk`/`handleWebKitPCMChunk()` 与 `stopCurrentRecording()`：PCM 持续送入实时识别，结束时最多缓存的 PCM 用于云端回退。检查到 WK 麦克风权限回调仅按媒体类型判断并直接 grant；本文件加载固定内联 `captureHTML`，宿主视图将 WKWebView 设为不可交互，当前证据未证明不受信任导航或页面可达，因此不能认定存在可触发的权限缺陷。本批不改源码、不猜测产品行为。
- 完成、检查与限制：完成语音输入直接调用链的有界只读核查。最终目标 diff 为空；19:40 `AIAssistantPanelView.swift` 既有修复 diff 已复读确认仍在，未触碰。本批无源码变化，因此未运行 `git diff --check` 或 `python -X utf8 -B Tools/verify_swift_integrity.py`、`python -X utf8 -B Tools/ci_guardrails.py`；不声称通过。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。运行时麦克风授权及导航行为未验证。
- 精确下一步：若继续核查此处，只读确认 WebKit 对 `loadHTMLString(_:baseURL:)` 的权限 origin 语义以及该 WKWebView 的导航入口/限制；只有找到外部可达且可触发的导航路径，再评估对受信任 origin 的最小授权约束。其余下一批仍须先读取日志末尾、Git status/stat 和目标 diff，保留所有既有工作。
### 2026-12-16 21:00 批次：交接回收与下一目标选择（只读）

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先读取日志末尾、`git status --short`、`git diff --stat`；最新记录为 20:40。工作区既有修改为 `Keyboard/UI/AIAssistantPanelView.swift`、`Tests/test_claude_code_quality_hook.py`、`Tools/claude_code_quality_hook.py`、本日志，以及 `Tools/data/lingxi.db`、`Tools/fix_test_encoding.py`、`推动8.1分支.bat` 三个未跟踪项，均保留；未委派、未终止进程、未提交/推送/发布/部署。
- 已落盘工作核对：读取 `AIAssistantPanelView.swift` 最终现存差异，确认 19:40 粘贴新输入后清除失效回答的九行修改仍在；不重复修改。针对 11:20/11:40 回滚，日志已有后续交接；当前 `Keyboard/KeyboardViewController.swift` 的 Git diff 为空，检查到的 `engine?.releaseMemory()` 仅位于配置导入同步/异步路径和 `didReceiveMemoryWarning`（行 581、591、732），没有额外新增调用差异；不重做回滚。
- 本批结果：筛查 `Keyboard/UI` 后没有找到文件名未在日志中出现且状态干净的候选；在 `Keyboard` 下选择下一目标 `Keyboard/KeyboardViewController+FeatureHints.swift`，当前 Git status 干净且日志未提及。没有形成新的根因证据，本批未改源码或测试，也未启动该目标审查。
- 检查与限制：读取了上述目标差异及释放调用上下文；源码未变，因此未运行 `git diff --check` 或 `python -X utf8 -B Tools/verify_swift_integrity.py`、`python -X utf8 -B Tools/ci_guardrails.py`，不宣称通过。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。此前静态结果不代表本批验证。
- 精确下一步：下个隔离批次先重新读取本日志末尾、Git status/stat 和 `Keyboard/KeyboardViewController+FeatureHints.swift` 的精确 diff；仅沿该文件直接输入/UI调用链找得到新且可触发的根因时，才考虑单文件微修。保留全部现存改动；历史 Vault 镜像级联删除必须依赖可靠关联 ID，禁止按标题/source 猜测。
### 2026-12-16 21:20 Batch: feature hint refresh path bounded review (read-only)

- Author and sole handoff writer: supervisor, this isolated batch. Recovered the latest prior handoff (21:00), Git status/stat, and the selected target diff first. Confirmed the 19:40 `AIAssistantPanelView.swift` paste invalidation fix remains recorded and unchanged; the 11:40 `engine?.releaseMemory()` rollback has later handoffs. Preserved all tracked and untracked work, including `Tools/data/lingxi.db`, `Tools/fix_test_encoding.py`, and `推动8.1分支.bat`. No delegation, process termination, source/test edit, commit, push, publication, or deployment.
- Exact target/evidence: `Keyboard/KeyboardViewController+FeatureHints.swift` has clean status and diff. Its `evaluateFeatureHint` is called from `Keyboard/KeyboardViewController+ChromeAndEditing.swift:285` inside `refreshToolbar`; that method is reached from input, state-refresh, and UI paths. The evaluator derives triggers from the cached host text, checks privacy/panel/compose/toolbar guards, then loads and saves the seen store when a hint qualifies. `Shared/FeatureHintCatalog.swift` documents an event-tied hint model. The call path merits a future focused check for whether keyboard activation with pre-existing long text can consume a hint without a fresh user action, but this batch did not establish that behavior as a reproducible defect or identify a safe one-file gate. No production or test edit was justified.
- Completion/checks/limits: completed bounded handoff recovery, exact target diff/status, and direct caller/catalog inspection. No source changed; source-change checks were not run or claimed passed. No XCTest, Swift/Xcode build, simulator, or device acceptance. Existing uncommitted and untracked files remain untouched.
- Exact next step: in a fresh isolated batch, recover latest handoff/status/stat and inspect the keyboard activation/host-context refresh path only far enough to determine whether an already-long host paragraph triggers `evaluateFeatureHint` before a new user action. If confirmed, propose a single-file gate in `Keyboard/KeyboardViewController+FeatureHints.swift`, inspect final diff, and run the three required static checks. Preserve all existing work; do not infer historical Vault mirror relationships without a reliable association ID.

### 2026-12-16 21:40 Batch: feature hint activation path bounded follow-up (read-only)

- Author and sole handoff writer: supervisor, this fresh isolated batch. Recovered the latest handoff (21:20), Git status/stat, and `Keyboard/KeyboardViewController+FeatureHints.swift` exact diff first. Confirmed the 19:40 `AIAssistantPanelView.swift` paste invalidation fix remains recorded and untouched; prior `engine?.releaseMemory()` rollback is already covered. Preserved every tracked and untracked file, including the existing log changes and three untracked paths. No delegation, process termination, source/test edit, commit, push, publication, or deployment.
- Exact evidence and result: FeatureHints target status/diff are clean. `refreshToolbar()` in `Keyboard/KeyboardViewController+ChromeAndEditing.swift` calls `evaluateFeatureHint()`; the evaluator can mark a catalog hint seen and persist it during evaluation, and its long-sentence trigger reads the cached host snapshot. The catalog describes a just-finished sentence as a trigger. This establishes a candidate timing concern if keyboard activation refreshes the toolbar against pre-existing host text, but this bounded lookup did not verify the activation lifecycle/host snapshot refresh ordering or prove a reachable unwanted hint. No safe source change is justified yet.
- Checks/limits: completed handoff/status/stat recovery, exact target diff, evaluator/catalog, and direct refresh caller inspection. One targeted `rg` lookup did not locate the lifecycle entry and exited 1; it is not counted as a passing check. No source changed, so source-change checks were not run or claimed passed. No XCTest, Swift/Xcode build, simulator, or device acceptance.
- Exact next step: in a fresh isolated batch, first recover the newest handoff/status/stat and this target diff. Read only the keyboard activation lifecycle entry (for example `viewDidAppear`/equivalent) and the host-context snapshot refresh ordering; determine whether activation alone invokes `refreshToolbar()` with an already-long `beforeInput`. If confirmed, select a one-file gate in `Keyboard/KeyboardViewController+FeatureHints.swift`, inspect final diff, and run `git diff --check`, `python -X utf8 -B Tools/verify_swift_integrity.py`, and `python -X utf8 -B Tools/ci_guardrails.py`. Otherwise close the lead without edits. Preserve all existing work; historical Vault mirror deletion still requires a reliable association ID.

### 2026-12-16 22:00 批次：FeatureHints 激活刷新路径有界复核（只读）

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先读日志末尾、Git status/stat 和现存完整差异；确认 21:40 的待核路径及 11:40 `engine?.releaseMemory()` 回滚后续交接均已记录。保留所有既有 tracked/untracked 文件；未委派、未终止进程、未提交/推送/发布/部署。
- 精确目标与证据：`D:\Lingxi\Keyboard\KeyboardViewController+FeatureHints.swift`、`KeyboardViewController.swift`、`KeyboardViewController+ChromeAndEditing.swift` 均无本地差异。`viewWillAppear` 在第 442 行刷新宿主快照；随后调用宿主 traits 适配，而该方法仅在特定输入类型/状态变化时调用 `refreshUI()`，且 `updateReturnKeyAppearance()` 只刷新 canvas。`viewDidAppear` 延迟工作处理剪贴板/相册等，不刷新工具栏。工具栏的 FeatureHints 评估位于 `refreshToolbar()`，快照长句在评估时可参与触发，但本次受限调用链未证明普通键盘激活单独调用该路径，或提示会因此被提前消费；无足够根因证据，不改源码、不猜产品行为。
- 完成/未完成及检查：完成上述单路径只读核查，目标精确 status/diff 为空；本批没有源码或测试变化。复读并确认本条交接落盘。未运行 `git diff --check` 或两个 Python 源码静态脚本（仅源码变化时执行）；不宣称其通过。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。
- 精确下一步：下一隔离批次仍先读本日志末尾、Git status/stat 与实际目标 diff；不要重复本次已证伪的“viewWillAppear 必然刷新工具栏”推断。若继续 FeatureHints，须限定核验 traits 变化/refreshUI 的实际激活条件是否必然成立，并追踪 seen-store 写入发生于何种提示呈现条件；只有确认可达的误消费根因才考虑在 `Keyboard/KeyboardViewController+FeatureHints.swift` 做单文件微修。否则转到另一干净且未重复的日常输入/UI/布局/个性化目标。历史 Vault 镜像级联删除仍须可靠关联 ID，禁止按标题/source 猜测。

### 2026-12-16 22:20 批次：FeatureHints 激活刷新路径再核（只读）

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。首先回收日志末尾（22:00）、`git status --short`、`git diff --stat` 和完整既有 tracked diff。保留全部 tracked/untracked 修改；未委派、未终止进程、未提交/推送/发布/部署。
- 已落盘核对：`AIAssistantPanelView.swift` 当前差异含既有粘贴后清理旧 AI 结果，以及日志未记录的认知记忆观察者、Vault 刷新状态变更；完整保留，不触碰也不据此声称归属已确认。其余现存改动包括 hook 测试/实现及 `Tools/data/lingxi.db`、`Tools/fix_test_encoding.py`、`推动8.1分支.bat` 未跟踪项，均未触碰。此前 11:40 `engine?.releaseMemory()` 回滚已有后续交接，不重做。
- 精确只读目标与证据：`Keyboard/KeyboardViewController+FeatureHints.swift`、`Keyboard/KeyboardViewController+ChromeAndEditing.swift`、`Keyboard/KeyboardViewController.swift` 均 status/diff 干净。`viewWillAppear` 先在 442 行刷新宿主快照，472 行调用 `adaptToHostTraits()`；本方法本身无 `refreshToolbar()`。toolbar hints 由 `refreshToolbar()` 在 ChromeAndEditing.swift 200 行评估；`refreshUI()` 会调用该方法。`textDidChange` 会刷新快照且可在特定状态下刷新工具栏；trait change 仅在尺寸/明暗条件成立时更新布局或主题，当前检查未证明普通键盘激活必然触发 FeatureHints 评估，亦未证明已有长句因此被提前写入 seen-store。未确认可触发缺陷，不改源码/测试。
- 完成/检查/限制：完成有限状态回收、目标 status/diff 与直接调用路径的有界复核；本批只改本日志。因无源码变化，未运行 `git diff --check` 或两个 Python 静态脚本，不声称通过；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。静态源代码检查不等于运行时行为验证。
- 精确下一步：若继续 FeatureHints，只读检查 `adaptToHostTraits()` 的实现及其真实调用条件，并沿实际 traits 变化确认是否存在无用户输入的 `refreshUI()/refreshToolbar()`；随后只核对 `evaluateFeatureHint` 前置条件和 seen-store 写入与提示呈现的先后。若不能证明激活即可误消费，则关闭此线索并转另一个干净且未重复的输入/UI/布局目标。任何源码变更先核对根因、限一个生产文件，复读最终 diff 并执行 `git diff --check`、`python -X utf8 -B Tools/verify_swift_integrity.py`、`python -X utf8 -B Tools/ci_guardrails.py`。历史 Vault 镜像级联删除仍禁止按标题/source 推断，必须有可靠关联 ID。

### 2026-12-16 22:40 批次：未记录 AI 面板差异回收（只读）

- 作者及唯一交接写入者：supervisor，本批隔离会话。先读取日志末尾、`git status --short`、`git diff --stat` 与完整现存差异；确认最新交接为 22:20，11:40 `engine?.releaseMemory()` 回滚已有后续交接，不重复修改。保留所有 tracked/untracked 文件；未委派、未终止进程、未提交/推送/发布/部署。
- 状态与既有工作：工作区保留 `Keyboard/UI/AIAssistantPanelView.swift`、hook 源码/测试、memory mirror 测试及日志修改，以及 `Tools/data/lingxi.db`、`Tools/fix_test_encoding.py`、`推动8.1分支.bat` 三个未跟踪项。完整差异显示 AI 面板仍包含 19:40 粘贴新输入后清除旧回答修复；另有 22:20 已提及但未交接的认知记忆观察者与 Vault 刷新状态改动。本批未改或重排任何现存差异，不推断该改动的作者。
- 精确只读证据：`Keyboard/UI/AIAssistantPanelView.swift` 当前为 29 行新增、4 行删除。初始化中订阅 `cognitiveMemoryChanged` 并调用 `invalidateVaultNotesCache()`；缓存读取以 `AmbientVaultBriefRefreshState` generation 标识任务，失效后旧 generation 的 `finishRefresh` 返回 false 并重新取数。该状态类型定义在 `Shared/AmbientContextRecallEngine.swift:3-21`；通知名定义在 `Shared/AppGroup.swift:10`，本键盘控制器已有同名监听（`Keyboard/KeyboardViewController.swift:431-434`），Vault 数据由 `AICognitiveMemoryDB.fetchVaultNotes` 提供（`Shared/AICognitiveMemoryDB.swift:1348`）。本批只核对了目标差异及这些直接定义/调用点，未证明新路径有缺陷或需要修复。
- 完成/检查及限制：完成日志、状态/stat、完整 diff 回收及上述新增路径的有界只读核对；本批不改源码或测试。`rg` 搜索中一个不存在的 `Shared/AppGroupNotifications.swift` 路径退出 1；有效定义在 `Shared/AppGroup.swift`，失败项不计为通过。本批无源码改动，未运行源码变更静态检查；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。没有代码行为验证。
- 精确下一步：新隔离批次先重读本日志末尾、Git status/stat 和所选目标精确 diff；不要触碰或重复认领当前 AI 面板未归属差异。改从另一个干净、未重复的日常输入/UI/布局/个性化文件沿调用链寻找有证据的新问题；仅证实根因时才改一个生产文件，并按要求读取最终 diff、运行三个静态检查。历史 Vault 镜像级联删除仍必须使用可靠关联 ID，禁止按标题/source 猜测。
### 2026-12-16 23:00 批次：截屏输入入口与监听生命周期有界核查（只读）

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先读取日志末尾、Git status/stat 与现存差异；确认 22:40 已记录 AI 面板未归属差异和 11:40 `engine?.releaseMemory()` 回滚后续交接均已存在。保留所有既有 tracked/untracked 文件，不委派、不终止进程、不提交/推送/发布/部署。
- 精确目标与证据：`D:\Lingxi\Keyboard\KeyboardViewController+ScreenshotAndLinks.swift` 初始及最终 status/diff 均干净。沿 `viewDidAppear` 的延迟工作核对 `checkPasteboardScreenshotOnAppearIfNeeded()`：仅 `awaitingShortcutScreenshot` 或 `settings.autoAnalyzeNewScreenshot` 为真且具备 full access 时读取图片；changeCount 去重，图片准备在 utility 队列执行。相册监听在视图出现后延迟注册，须有照片授权及 full access，控制器析构时注销；新截屏仅在自动识图开启时切换面板，否则显示顶栏提示。现有证据未发现可确认的新输入/UI 根因，本批不改源码或测试。
- 完成/检查与限制：完成有限状态回收、单目标调用链复核及最终目标 diff/status 核对。仅交接日志追加，无源码变化；未运行源码变化所需的 `git diff --check`、`python -X utf8 -B Tools/verify_swift_integrity.py`、`python -X utf8 -B Tools/ci_guardrails.py`，不声称通过。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。
- 精确下一步：下一全新隔离批次先重读本日志最新末尾、Git status/stat 与所选单目标精确 diff；保留 AI 面板、认知记忆、hook 测试/实现及所有未跟踪项。转选另一个此前未做有界调用链复核且当前干净的日常输入、布局/UI 或个性化文件；只有可达根因证据充分时才改至多一个生产文件并执行规定的三个静态检查。历史 Vault 镜像级联删除仍须可靠关联 ID，禁止按标题/source 猜测。
### 2026-12-16 23:20 批次：剪贴板面板窄屏操作栏防重叠

- 作者及唯一交接写入者：supervisor，本批作者。先回收 23:00 最新日志、Git status/stat 和现存 diff；确认 11:40 `engine?.releaseMemory()` 回滚已由后续日志覆盖。保留既有 AI 面板、认知记忆数据库、hook 源码/测试和所有未跟踪文件；仅新增本批对 `Keyboard/UI/ClipboardPanelView.swift` 的一处生产文件修改及本交接。未委派、未终止进程、未提交/推送/发布/部署。
- 根因证据与修改：目标文件初始 status/diff 干净。`layoutSubviews()` 原先在历史模式把读取剪贴板、拼段、清未置顶三个按钮固定排到操作栏右侧 238pt，返回键固定在操作栏右侧；当操作栏宽度小于 298pt 时，按钮列与返回键发生几何重叠。合并模式提交键的宽度下限 92pt 也可能越过窄宽度可用边界。现改为历史模式依据返回键左侧可用宽度等比收缩三个按钮和间距；合并模式提交键可收缩到可用宽度，正常宽度仍保留原布局。
- 完成与检查：复读最终目标 diff，确认仅 `Keyboard/UI/ClipboardPanelView.swift` 改动；`git diff --check` 退出码 0；`python -X utf8 -B Tools/verify_swift_integrity.py` 通过（260 files、3 targets、0 conflicts、0 unresolved members）；`python -X utf8 -B Tools/ci_guardrails.py` 通过（0 warnings）。交接由本批作者以 UTF-8 追加。
- 未验证与下一步：未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；静态检查不代表运行时/真机验证，窄屏操作栏仍需后续设备或布局验收。下一全新隔离批次先重读日志最新末尾、Git status/stat 与选定目标精确 diff，保留所有现存改动；选择另一干净且未重复核查的日常输入、布局/UI 或个性化目标，只有证实新根因后才改最多一个生产文件。历史 Vault 镜像删除仍须可靠关联 ID，禁止按标题/source 猜测。

### 2026-12-16 23:40 批次：候选栏无障碍标签与更新路径有界核对（只读）

- 作者及唯一交接写入者：supervisor，本批作者。读取日志末尾、Git status/stat 与既有状态；核实 23:20 剪贴板窄屏修复已记录，未重复修改。保留全部现存 tracked/untracked 工作，无委派、无进程终止、无提交/推送/发布/部署。
- 目标与证据：`D:\Lingxi\Keyboard\UI\CandidateBarView.swift` 的目标 status/diff 均为空。只读候选显示/按钮复用及直接更新调用点；可见 `updateCandidates` 在签名变化时更新列表并调用 `reloadButtons`，候选栏由 `TopToolbarView` 接收刷新。终端初次输出在中文无障碍标签处显示异常；用 Python UTF-8 直接读回源码第 323–331 行确认源文本正常，属于显示失真，不是源码损坏。有限核对未证实新可达缺陷，未改生产或测试文件。
- 检查与限制：完成日志、状态、统计、候选目标状态/diff、源码片段与直接引用点核对。无源码变化，未运行 `git diff --check`、`python -X utf8 -B Tools/verify_swift_integrity.py` 或 `python -X utf8 -B Tools/ci_guardrails.py`，不声称通过；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。此为有界检查，不是独立审阅或运行时验证。
- 精确下一步：下一全新隔离批次先读本日志末尾、Git status/stat 与一个未重复的干净目标 diff；仅在调用链证据确认新根因时对最多一个生产文件做微改并按要求执行静态检查。保留现有所有改动；历史 Vault 镜像级联删除必须依赖可靠关联 ID，不按标题/source 推断。
### 2026-12-17 00:00 批次：状态回收与目标去重（只读）

- 作者及唯一交接写入者：supervisor，本批隔离会话。按要求先读取日志末尾、Git status/stat、完整既有目标 diff；确认 23:40 交接已落盘，11:40 `engine?.releaseMemory()` 回滚已有后续记录。工作区仍有 AI 面板、剪贴板、认知记忆数据库、Python hook/测试及既有未跟踪文件；全部保留，未委派、未终止进程、未提交/推送/发布/部署。
- 回收发现：当前 diff 中 `Shared/AICognitiveMemoryDB.swift` 对直接删除 Vault 笔记及清空数据增加 `cognitiveMemoryChanged` 通知，并有相应 Swift/Python 测试差异；AI 面板也含粘贴后清理旧回答与 Vault 缓存失效差异。此处只记录当前可见差异，不推断作者或验证其行为；既有日志已提及 AI 面板的一部分更新。本批未改源码/测试。
- 目标去重：初选的 `Keyboard/UI/LiveInputDockView.swift` status/diff 干净，但日志已包含该文件多次审查及窄源区几何修复，因此判定为重复目标并停止；未重做修复或调查。完成状态回收，未开始新目标审查。
- 检查与限制：读取目标工作区状态和差异；本批无源码变化，未运行 `git diff --check`、`python -X utf8 -B Tools/verify_swift_integrity.py`、`python -X utf8 -B Tools/ci_guardrails.py`，不声称通过。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。
- 精确下一步：下一全新隔离批次先读取本日志末尾、Git status/stat 及一个干净目标 diff；优先核对本条提及的认知记忆通知差异是否已有独立完整交接，再决定是否做有界只读审查。若其已交接，则选另一个未重复的输入/UI/布局/个性化目标；源码修改仅在证实新根因后进行，并执行规定的三个静态检查。历史 Vault 镜像级联删除仍须可靠关联 ID，禁止按标题/source 推断。

### 2026-12-17 00:20 批次：截屏识图面板既有修复回收（只读）

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先读取本日志末尾、`git status --short`、`git diff --stat` 与目标差异；确认 23:20 剪贴板窄屏修复、既有 AI 面板/认知记忆差异和 11:40 `engine?.releaseMemory()` 回滚均已有落盘记录。保留全部 tracked/untracked 文件；未委派、未终止进程、未提交/推送/发布/部署。
- 精确路径与根因证据：本轮候选为 `D:\Lingxi\Keyboard\UI\ScreenshotVisionPanelView.swift`，当前 status/diff 均为空。日志已明确记录该文件此前 `generatedText` 残留根因：`scanLatestScreenshot`、`presentDetectedScreenshot` 及相册路径在开始新输入时未清空旧结果，而 `updateButtonsEnabled`/插入操作仍依据旧 `generatedText`；17:40 已在两个入口补清空并由后续交接确认落盘。本轮复读当前源码可见 `presentDetectedScreenshot` 与 `scanLatestScreenshot` 均已清空 `generatedText`，未发现新的输入、布局/UI 或个性化根因，未重复修改。
- 完成/未完成：完成状态回收、候选去重、截屏面板状态/布局/按钮路径的有界只读核对及最终目标 diff 核对；未新增生产文件或测试文件修改。未完成运行时、编译、设备布局验收。
- 检查与限制：最终目标 `git diff` 为空；工作区其他既有差异与未跟踪项均保留。本批无源码变化，因此未运行 `git diff --check`、`python -X utf8 -B Tools/verify_swift_integrity.py`、`python -X utf8 -B Tools/ci_guardrails.py`，不声称通过；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。以上为本批作者直接核对，不计为独立审阅通过。
- 精确下一步：下一全新隔离批次先重读本交接末尾、Git status/stat 与一个日志未覆盖且当前干净的输入/UI/布局/个性化目标；不得重复截屏面板 `generatedText` 修复。继续修改前仍须沿调用链确认新根因，最多一个生产文件；历史 Vault 镜像级联删除仍必须依赖可靠关联 ID，禁止按标题/source 推断。

### 2026-12-17 00:40 ?????????????????????

- ???????????supervisor???????????????????? UTF-8 ?????`git status --short`?`git diff --stat` ????????????? 00:20??? 00:00 ??? `Shared/AICognitiveMemoryDB.swift` ???????????????????????????????????????? tracked/untracked ????????????????/??/??/???
- ??????????`Shared/AICognitiveMemoryDB.swift` ? diff ? `restore(data:)` ????`deleteVaultNote(slug:)` ???????? `clearAllData()` ????????? defer ?? `AppGroupNotifications.cognitiveMemoryChanged`???????? SQL ? `SQLITE_DONE` ? `sqlite3_changes(db) > 0` ?????????????????? `Keyboard/UI/AIAssistantPanelView.swift` ??????? Vault ????/??????? `Tests/CognitiveMemoryMirrorDeletionTests.swift`?`Tests/test_memory_mirror_sql.py` ??????????? Shared ????? diff???????????????????????????????????
- ?????????????????????????`git diff --check` ??? 0?`python -X utf8 -B Tools/verify_swift_integrity.py` ???260 files?3 targets?0 conflicts?0 unresolved members??`python -X utf8 -B Tools/ci_guardrails.py` ???0 warnings?????????????????????????????? XCTest?Swift/Xcode ?????????????????????
- ?????????????????????? Git ??/stat/?? diff???? `AIAssistantPanelView.swift` ? `cognitiveMemoryChanged` ?????????????????????????????????????????/??????????????????????????????????????????????????????????? XCTest???????????? Vault ???????????? ID??????/source ???

### 2026-12-17 01:40 ?????????????

- ???????????supervisor???????????????`git status --short`?`git diff --stat`????? tracked/untracked ???????????????????/??/??/???
- 11:40 `engine?.releaseMemory()` ???? 20:20?20:40?21:00?21:20?22:00?22:20?22:40?23:00?23:20?23:40?00:00?00:20 ????????`Keyboard/KeyboardViewController.swift` ?? diff ?????????????????/????? `didReceiveMemoryWarning`??????????
- ?????? `2026-12-17 00:40` ???????????????????????????????????????????????????????????????????????????????XCTest?????????????
- ??????????????????Git status/stat ????? diff???????????????????????????????????????? Vault ??????? ID??????/source ???????


### 2026-12-17 02:43 ??????????????????????????

- ???????????supervisor?????????? UTF-8 ???????`git status --short`?`git diff --stat` ?????????? 00:40?01:40 ???????????????????????????11:40 `engine?.releaseMemory()` ????????????????? AI ??????????????hook/???????????????????????????/??/??/???
- ??????????`D:\Lingxi\Keyboard\Services\PasteboardMonitor.swift` ?? status/diff ???`refresh()` ??? `ClipboardStore.pendingBannerItem()` ????? `currentCount == lastObservedChangeCount` ?????? dismissed??? hidden ????????? `lastHandledChangeCount` ?????????? changeCount ????? relay pending?`Shared/Services/CrossDeviceSyncAndRelay.swift` ?????? `ClipboardStore.record(..., changeCount: nil)` ???????????? pasteboard changeCount ???`Keyboard/KeyboardViewController.swift` ????????? `refreshClipboardState(force: false)`?????????????? dismiss ?????????????????????????????????
- ????????? `Keyboard/Services/PasteboardMonitor.swift`??? dismissed/hidden ????????????????????????????????????? diff ?????? status ????????`git diff --check` ?? 0?`python -X utf8 -B Tools/verify_swift_integrity.py` ???260 files?3 targets?0 conflicts?0 unresolved members??`python -X utf8 -B Tools/ci_guardrails.py` ???0 warnings??
- ??????????? XCTest?Swift/Xcode ??????????????????? relay ???????????????????????????? dismissed ???? pasteboard ??????????????????????????????????? UTF-8 ????????????????????????? Vault ???????????? ID??????/source ???


### 2026-12-17 02:43 batch handoff correction (ASCII UTF-8)

- Author and sole handoff writer: supervisor, isolated batch. Initial recovery read the log tail as UTF-8, Git status/stat, and existing work. The 00:40 and 01:40 tail entries were already question-mark corrupted and are not verifiable handoffs. The immediately preceding 02:43 append was also corrupted by PowerShell pipeline encoding; this ASCII entry is the authoritative correction. The 11:40 engine?.releaseMemory() rollback has later records and was not repeated. All existing tracked and untracked files were preserved; no delegation, process termination, commit, push, publication, or deployment.
- Target: D:\Lingxi\Keyboard\Services\PasteboardMonitor.swift was clean before this batch. In refresh(), the fast path returned when the same changeCount was dismissed and the banner was hidden, before checking ClipboardStore.pendingBannerItem(). CrossDeviceSyncAndRelay writes relay entries through ClipboardStore.record(..., changeCount: nil), without requiring a system pasteboard changeCount update. Normal typing refreshes can call refreshClipboardState(force: false). This made a newly arrived relay item stay hidden while the keyboard remained active on the dismissed count.
- Change: only PasteboardMonitor.swift was modified. Removed the dismissed/hidden early return so the existing handled-count path can inspect and display pending relay items; kept the active-preview fast return. Final target diff was read.
- Checks: git diff --check exit 0; python -X utf8 -B Tools/verify_swift_integrity.py passed (260 files, 3 targets, 0 conflicts, 0 unresolved members); python -X utf8 -B Tools/ci_guardrails.py passed (0 warnings). No XCTest, Swift/Xcode build, simulator, or device acceptance was run. Static checks do not verify runtime relay delivery.
- Next step: verify at runtime that a relay item appears after dismissing the banner while the system pasteboard count stays unchanged. Repair the earlier unreadable 00:40/01:40 log sections only if their exact intended content can be recovered; do not infer missing claims. Historical Vault mirror cascade deletion still requires a reliable association ID and must never be inferred from title/source.


### 2026-12-17 03:20 ???????????????????

- ???????????supervisor????????????????Git status/stat ????? tracked diff??? 11:40 `engine?.releaseMemory()` ??? 02:43 `PasteboardMonitor.swift` ????????????????????? tracked/untracked ???????????????????/??/??/???
- ????????`D:\Lingxi\Keyboard\Engine\PinyinSyllables.swift` ??? status/diff ?????????? `Tools/build_dict.py` ????????? pinyin.sqlite ???????? Set??????? `PinyinSegmenter.init(syllables:)` ????? `PinyinEngine.swift` ???????/?????????????????????????????????????????
- ???????????????????????/??????????? status/diff ????????????????????????????????????????? XCTest?Swift/Xcode ????????????
- ????????????????????????Git status/stat ????????????/UI/??/????? diff????????????????????????????? diff??? `git diff --check`?`python -X utf8 -B Tools/verify_swift_integrity.py`?`python -X utf8 -B Tools/ci_guardrails.py`??? Vault ???????????? ID??????/source ???


### 2026-12-17 03:20 batch handoff correction (ASCII UTF-8)

- Author and sole handoff writer: supervisor, isolated batch. The immediately preceding Chinese 03:20 append was corrupted by the PowerShell input pipeline and is not a valid handoff; this ASCII entry is authoritative. Recovered the log tail, Git status/stat, and existing tracked diff first. Later readable entries already cover the 11:40 engine?.releaseMemory() rollback and the 02:43 PasteboardMonitor.swift fix. All existing tracked and untracked work was preserved; no delegation, process termination, commit, push, publication, or deployment.
- Target and evidence: D:\Lingxi\Keyboard\Engine\PinyinSyllables.swift had clean status and diff. Its header says it is generated by Tools/build_dict.py and matches the pinyin.sqlite syllable set. Direct references found were PinyinSegmenter.init(syllables:) using it as the default list and PinyinEngine.swift using the set/list for syllable membership and iteration. This bounded path showed no confirmed new input defect; the generated file was not edited.
- Completion and limits: completed state recovery, target/source/reference inspection, clean final target status/diff, and handoff readback. No source or test changed. Source-change checks were not run or claimed passed. No XCTest, Swift/Xcode build, simulator, or device acceptance.
- Exact next step: in a fresh isolated batch, recover the latest handoff, Git status/stat, and one clean, not-yet-reviewed input/UI/layout/personalization target diff. Change at most one production file only after confirming a reachable root cause; then read final diff and run git diff --check, python -X utf8 -B Tools/verify_swift_integrity.py, and python -X utf8 -B Tools/ci_guardrails.py. Historical Vault mirror cascade deletion still requires a reliable association ID; never infer it from title/source.

### 2026-12-17 03:40 batch handoff (read-only)

- Author and sole handoff writer: supervisor, this fresh isolated batch. Read the log tail, Git status/stat, and existing tracked diff first. Confirmed the readable 02:43 PasteboardMonitor fix and 03:20 PinyinSyllables review are already recorded; no repeat repair. Preserved every tracked and untracked change, including Tools/data/lingxi.db, Tools/fix_test_encoding.py, and 推动8.1分支.bat. No delegation, process termination, commit, push, publication, or deployment.
- Exact target/evidence: Keyboard/UI/TopToolbarView.swift had clean status and diff. Its idle UI lays out left/right button clusters in idleScrollView, calculates content width from the right cluster, and enables horizontal scrolling when it exceeds bounds. Candidate display remains delegated to CandidateBarView; TopToolbarView assigns its frame in the composing-bar path and receives candidates through the existing toolbar update path. The bounded read found no demonstrable new layout/input defect, so no source or test edit was justified.
- Completion/checks/limits: completed state recovery, target diff and direct layout/candidate path inspection. No source changed; source-change static checks were not run and are not claimed passed. No XCTest, Swift/Xcode build, simulator, or device acceptance. Existing work is untouched.
- Exact next step: in a fresh batch, recover latest log/status/stat and one clean, not-yet-reviewed daily input, UI, layout, or personalization target. Inspect only its direct call path and make at most one production-file change if a reachable root cause is established; then read the final diff and run git diff --check, python -X utf8 -B Tools/verify_swift_integrity.py, and python -X utf8 -B Tools/ci_guardrails.py. Historical Vault mirror cascade deletion still requires a reliable association ID; never infer it from title/source.
### 2026-12-17 04:00 batch handoff (read-only)

- Author and sole handoff writer: supervisor, fresh isolated batch. Recovered the log tail, Git status/stat, and existing diff first. The readable 03:40 handoff already records the TopToolbarView review; later readable entries cover the 11:40 engine?.releaseMemory() rollback. Preserved all tracked and untracked work. No delegation, process termination, commit, push, publication, or deployment.
- Exact target/evidence: D:\Lingxi\Keyboard\UI\EmojiSymbolPanelView.swift had clean status and diff. Read the category/subgroup selection, reusable cell update path, insertion callback integration in KeyboardViewController.swift, and layoutSubviews geometry. Grid columns and cell widths derive from bounds; category switching reloads items and requests layout; insertion reaches the controller callback. The bounded inspection found no evidenced reachable input, UI, layout, or personalization defect. No source or test change was justified.
- Completion/checks/limits: completed state recovery, one-target read-only inspection, final clean target status/diff, and this handoff. No source changed, so source-change static checks were not run or claimed passed. No XCTest, Swift/Xcode build, simulator, or device acceptance.
- Exact next step: a fresh batch should recover the newest handoff, Git status/stat, and one clean, not-yet-reviewed input/UI/layout/personalization target; change at most one production file only after confirming a reachable root cause, then read final diff and run git diff --check, python -X utf8 -B Tools/verify_swift_integrity.py, and python -X utf8 -B Tools/ci_guardrails.py. Historical Vault mirror cascade deletion requires a reliable association ID; never infer it from title/source.
### 2026-12-17 04:20 batch handoff (read-only)

- Author and sole handoff writer: supervisor, this fresh isolated batch. Recovered the latest readable 04:00 entry, Git status/stat, and existing diff first. The 11:40 engine?.releaseMemory() rollback and earlier handoff recovery are already documented; no repeat repair. Preserved all tracked and untracked work. No delegation, process termination, commit, push, publication, or deployment.
- Exact target and call-path evidence: D:\Lingxi\Keyboard\KeyboardViewController+EventDispatch.swift was clean before inspection. Both 26-key and T9 language-toggle events call toggleChineseEnglish(). That function calls commitRawIfNeeded(), clears englishComposing, then switches language. Checked KeyboardViewController+InputAndCandidates.swift: handleCharacterInput() calls insertFinalText() for ordinary English letters before appending the letter to englishComposing; recomputeEnglishSuggestions() uses englishComposing as its suggestion prefix. Therefore toggling clears the prediction prefix for already inserted text, not uncommitted host text. This is not a confirmed text-loss defect; no source or test change was justified.
- Completion and checks: completed one bounded target inspection and rechecked its final status/diff as clean. No source changed, so git diff --check and the two Python static checks were not run and are not claimed passed. No XCTest, Swift/Xcode build, simulator, or device acceptance. Existing work remains untouched.
- Exact next step: in a fresh batch, recover the newest handoff, Git status/stat, and one clean input/UI/layout/personalization target not already reviewed. Change at most one production file only after confirming a reachable root cause; read final diff and run git diff --check, python -X utf8 -B Tools/verify_swift_integrity.py, and python -X utf8 -B Tools/ci_guardrails.py. Historical Vault mirror cascade deletion still requires a reliable association ID; never infer it from title/source.

### 2026-12-17 04:40 batch handoff (read-only)

- Author and sole handoff writer: supervisor, fresh isolated batch. Recovered the latest log tail, Git status/stat, and existing tracked diff first. The 04:20 EventDispatch review, 02:43 PasteboardMonitor fix, and earlier releaseMemory rollback are already recorded; no repeat repair. Preserved all tracked and untracked work. No delegation, process termination, commit, push, publication, or deployment.
- Exact target/evidence: D:\Lingxi\Keyboard\KeyboardViewController+InputAndCandidates.swift had clean status and diff. `handleCharacterInput` commits English input before maintaining `englishComposing`; Chinese composition routes letters into `rawComposing`; space/return/backspace clear or commit the relevant internal state. `recomputeCandidates` cancels the prior task and increments `candidateGeneration`, while asynchronous results check the captured generation before publication. `ensureCandidatesFreshBeforeCommit` forces a synchronous recomputation when needed. The bounded input/candidate path showed no new reachable defect, so no production or test file was edited.
- Completion/checks/limits: completed state recovery, target status/diff, and direct input/candidate path inspection. Because no source changed, `git diff --check`, `python -X utf8 -B Tools/verify_swift_integrity.py`, and `python -X utf8 -B Tools/ci_guardrails.py` were not run and are not claimed passed. No XCTest, Swift/Xcode build, simulator, or device acceptance was run. Static inspection does not verify runtime behavior.
- Exact next step: in a fresh isolated batch, recover this newest handoff, Git status/stat, and one clean target not already reviewed. Preserve all existing changes; modify at most one production file only after confirming a reachable root cause, then read the final diff and run the three required static checks. Historical Vault mirror cascade deletion still requires a reliable association ID and must never be inferred from title/source.
### 2026-12-17 05:00 batch handoff (read-only)

- Author and sole handoff writer: supervisor, fresh isolated batch. Recovered the log tail, Git status/stat, existing diff, and target status first. The readable 04:40 entry already covers Keyboard/KeyboardViewController+InputAndCandidates.swift; earlier readable entries cover prior work. Preserved all tracked/untracked changes. No delegation, process termination, commit, push, publication, or deployment.
- Exact target/evidence: D:\Lingxi\Keyboard\UI\LiveInputDockView.swift was clean before and after inspection. Its translate and AI draft controls are laid out from bounds.width; the controller's currentLiveDockMode() supplies the mode and updatePreferredHeight() includes preferredHeight in total keyboard height. The row-two result card and AI input box use minimum widths that may overlap adjacent controls on unusually narrow bounds, but no reachable affected width was established from the direct call path. This is an unconfirmed runtime/layout concern, not a verified defect; no source/test edit was justified.
- Completion/checks/limits: completed one-target read-only path/layout inspection and final target status/diff check. No source changed; source-change static checks were not run and are not claimed passed. No XCTest, Swift/Xcode build, simulator, or device acceptance.
- Exact next step: in a fresh isolated batch, recover the newest handoff and Git status/stat, then inspect measured parent bounds for LiveInputDockView in compact landscape or narrow-host configurations; only change this file if overlap at an actually reachable width is confirmed. Historical Vault mirror cascade deletion still requires a reliable association ID; never infer it from title/source.

### 2026-12-17 05:20 batch handoff (read-only)

- Author and sole handoff writer: supervisor, this fresh isolated batch. Read the log tail, Git status/stat, and existing tracked diff first. The readable 05:00 LiveInputDockView entry already documents the unresolved narrow-width question; the 11:40 engine?.releaseMemory() rollback and its later handoffs were also already recorded, so neither was repeated. Preserved every existing tracked and untracked change. No delegation, process termination, commit, push, publication, or deployment.
- Exact target/evidence: D:\Lingxi\Keyboard\UI\LiveInputDockView.swift was clean in Git status and its target diff was empty. KeyboardViewController constrains the dock to rootContainer.safeAreaLayoutGuide leading/trailing; rootContainer follows the extension view, and viewDidLayoutSubviews observes view.bounds.width changes. In layoutSubviews the translate row fixes action widths and the result card to a minimum 80pt; the AI draft row also imposes a minimum 80pt input box alongside fixed-width controls. These formulas can overlap if the actual dock bounds are sufficiently narrow, but the repository does not establish that such a width is reachable or measured for the host configuration. No defect was confirmed and no source/test change was justified.
- Completion/checks/limits: completed bounded caller/constraint/layout inspection and checked target diff; `git diff --check -- Keyboard/UI/LiveInputDockView.swift` exited 0. No source changed, so the full source-change static checks were not run or claimed passed. No XCTest, Swift/Xcode build, simulator, or device acceptance. Static inspection cannot establish runtime host widths.
- Exact next step: in a fresh batch, recover the latest handoff and Git status/stat, then obtain/inspect measured parent bounds for LiveInputDockView in compact landscape or narrow-host configurations. Change at most this one production file only if overlap at an actually reachable width is confirmed; after any source change, read the final diff and run `git diff --check`, `python -X utf8 -B Tools/verify_swift_integrity.py`, and `python -X utf8 -B Tools/ci_guardrails.py`. Historical Vault mirror cascade deletion still requires a reliable association ID; never infer it from title/source.

### 2026-12-17 05:40 批次：UI 目标全覆盖复核与只读收尾

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先读取日志末尾、git status --short、git diff --stat 与既有差异；确认最新可读交接为 05:20（LiveInputDockView 窄宽只读），11:40 engine?.releaseMemory() 回滚及 02:43 PasteboardMonitor 修复均有后续交接。保留全部既有 tracked/untracked 文件；未委派、未终止进程、未提交、推送、发布、部署。
- 目标筛选与证据：git ls-files Keyboard/UI 列出全部 17 个跟踪文件，逐一对照日志后确认每个文件均已被既有批次审查或修复：AIAssistantPanelView+Auxiliary（03:40 审查）、AIAssistantPanelView（19:40 修复）、CandidateBarView（多次审查）、ClipboardPanelView（23:20 修复）、EmojiSymbolPanelView（多次审查）、KeyPopupView（05:00 修复）、KeyboardCanvasView（20:00 修复）、KeyboardVibrator（08:40 修复）、LiveInputDockView（10:40 修复 + 05:00/05:20 审查）、NumberPadView（19:00 修复）、QuickSettingsSheetView（多次审查）、ScreenshotVisionPanelView（17:40 修复）、T9KeyboardCanvasView（02:00 审查）、TextEditingPadView（07:00 修复）、ThemeApplier（02:20/10:20 审查）、TopToolbarView（多次审查）、VoiceInputPanelView（08:20/04:40 审查）。Keyboard/UI 范围内无可安全归属且未重复的新根因。
- 完成/未完成：本批仅完成状态回收、全量 UI 目标去重核对与只读收尾，未改生产源码或测试，也未启动新调查或委派。工作区既有差异（PasteboardMonitor、AIAssistantPanelView、ClipboardPanelView、AICognitiveMemoryDB、hook 测试/实现、日志）及未跟踪项（Tools/data/lingxi.db、Tools/fix_test_encoding.py、推动8.1分支.bat）全部保留，未触碰、未归属。
- 检查与未验证：无源码变化，未运行 git diff --check、python -X utf8 -B Tools/verify_swift_integrity.py、python -X utf8 -B Tools/ci_guardrails.py，不声称通过；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。静态状态回收不代表构建或运行时验证。
- 精确下一步：下一隔离批次先读本日志最新末尾、git status/stat 与一个实际存在的目标 diff。Keyboard/UI 已全覆盖，应转向 Shared 或 Keyboard/Engine 中日志未覆盖的干净文件（如 Shared/LingxiSettings.swift 的个性化设置持久化/读取路径、或 Keyboard/Engine 下未审查的引擎文件），沿直接调用链确认可触发根因后再做至多一个生产文件微改；源码变化后读最终 diff 并执行三个规定静态检查。历史 Vault 镜像级联删除仍须可靠关联 ID，禁止按标题/source 推断。
### 2026-12-17 06:00 batch handoff (read-only)

- Author and sole handoff writer: supervisor, this fresh isolated batch. Recovered the log tail, Git status/stat, and existing tracked diff first. The 05:40 entry already records full Keyboard/UI coverage and the 11:40 engine?.releaseMemory() rollback; no repeat repair. Preserved every tracked and untracked change. No delegation, process termination, commit, push, publication, or deployment.
- Exact target/evidence: D:\Lingxi\Keyboard\Engine\KeyboardCompositionState.swift had clean status and empty diff. It is a pure value-type composition state machine holding isEnglishMode, shiftState, rawComposing, englishComposing, T9 syllables, tokens, candidates, and quote/undo state. isComposing requires either composing string to be non-empty. clearComposing() resets all composing and candidate fields. 	oggleDoubleQuote()/	oggleSingleQuote() toggle and return the matching quote. Direct callers in KeyboardViewController.swift and KeyboardViewController+InputAndCandidates.swift: composition.clearComposing() fires when InputStabilityGuard.shouldClearComposingOnTextDidChange returns true; a .clearComposing enum case also routes to it. The bounded input/state path showed no new reachable defect; no production or test file was edited.
- Completion/checks/limits: completed state recovery, one-target read-only inspection, and final target status/diff check as clean. No source changed, so git diff --check, python -X utf8 -B Tools/verify_swift_integrity.py, and python -X utf8 -B Tools/ci_guardrails.py were not run and are not claimed passed. No XCTest, Swift/Xcode build, simulator, or device acceptance. Static inspection does not verify runtime behavior.
- Exact next step: in a fresh isolated batch, recover the newest handoff, Git status/stat, and one clean Shared or Keyboard/Engine daily-input/personalization target not already reviewed (e.g. Shared/LingxiSettings.swift persistence boundaries or a small Engine input file). Change at most one production file only after confirming a reachable root cause, then read the final diff and run git diff --check, python -X utf8 -B Tools/verify_swift_integrity.py, and python -X utf8 -B Tools/ci_guardrails.py. Historical Vault mirror cascade deletion still requires a reliable association ID; never infer it from title/source.

### 2026-12-17 06:40 batch handoff (read-only)

- Author and sole handoff writer: supervisor, this fresh isolated batch. Recovered the log tail, Git status/stat, and existing tracked diff first. The 06:00 entry already covers KeyboardCompositionState; the 11:40 engine?.releaseMemory() rollback and its later handoffs were already recorded and were not repeated. Preserved every tracked and untracked change, including PasteboardMonitor.swift, AIAssistantPanelView.swift, ClipboardPanelView.swift, AICognitiveMemoryDB.swift, the hook/test files, and the untracked Tools/data/lingxi.db, Tools/fix_test_encoding.py, 推动8.1分支.bat. No delegation, process termination, source/test edit, commit, push, publication, or deployment.
- Exact target and evidence: D:\Lingxi\Shared\LingxiSettings.swift had clean status and empty target diff. Inspected the persistence/read/notification path: load(from:backupFileName:) falls back from primary to .bak then to defaults; invalidateCache() clears cachedValue/cachedStamp/lastStampCheckTime under cacheLock; load(force:) serves cached values within a 6.0s coalescing window, otherwise re-reads and compares fileStamp to avoid redundant disk reads; save(to:backupFileName:) writes a .bak of the previous primary content before the atomic write; save(notify:) updates cache and posts settingsChanged only when the write returns ok. The bounded static path showed no concrete reachable persistence, cache-coalescing, or notification defect, so no production or test file was changed.
- Completion/checks/limits: completed state recovery, one-target read-only inspection, and final target status/diff check as clean. No source changed, so git diff --check, python -X utf8 -B Tools/verify_swift_integrity.py, and python -X utf8 -B Tools/ci_guardrails.py were not run and are not claimed passed. No XCTest, Swift/Xcode build, simulator, or device acceptance. Static inspection does not verify runtime persistence or cross-process notification timing.
- Exact next step: in a fresh isolated batch, recover the newest handoff, Git status/stat, and one clean Shared or Keyboard/Engine daily-input/layout/personalization target not already reviewed. Change at most one production file only after confirming a reachable root cause, then read the final diff and run git diff --check, python -X utf8 -B Tools/verify_swift_integrity.py, and python -X utf8 -B Tools/ci_guardrails.py. Do not repeat this LingxiSettings persistence review absent new failure evidence. Historical Vault mirror cascade deletion still requires a reliable association ID; never infer it from title/source.

### 2026-12-17 07:00 batch handoff (read-only)

- Author and sole handoff writer: supervisor, fresh isolated batch. Recovered the log tail, Git status/stat, and existing tracked diff first. The 06:40 LingxiSettings review and all earlier readable handoffs are already present; the 11:40 engine?.releaseMemory() rollback was confirmed documented by later entries and was not repeated. Preserved every tracked and untracked change, including PasteboardMonitor.swift, AIAssistantPanelView.swift, ClipboardPanelView.swift, AICognitiveMemoryDB.swift, the hook/test files, Tools/data/lingxi.db, Tools/fix_test_encoding.py, and 推动8.1分支.bat. No delegation, process termination, source/test edit, commit, push, publication, or deployment.
- Exact target and evidence: D:\Lingxi\Shared\PrivacyGate.swift had clean status and empty target diff. Inspected the full privacy decision chain: PrivacyContext defaults to all-off (fail-closed); evaluate() checks secureField first, then routes each of the 11 PrivacyAction cases through incognito/fullAccess/config-flag checks in a documented priority order; enforce() writes bounded audit entries (max 500) under a lock; recentDenials() returns newest-first snapshots; ClipboardHistoryPastePolicy.text() gates both system and history clipboard reads behind readClipboardHistory with sensitive-content filtering; ClipboardAwareDraft.discardClipboardText() clears draft text only when clipboard history is denied; ClipboardWriteCoordinator.perform() logs denial and returns without side effects, or writes/records/cuts in order on allow. The bounded static inspection found no concrete reachable input, privacy-gating, or personalization defect. No production or test file was changed.
- Completion/checks/limits: completed state recovery, one-target read-only inspection, and final clean target status/diff check. No source changed, so git diff --check, python -X utf8 -B Tools/verify_swift_integrity.py, and python -X utf8 -B Tools/ci_guardrails.py were not run and are not claimed passed. No XCTest, Swift/Xcode build, simulator, or device acceptance. Static inspection does not verify runtime privacy enforcement or OS-level clipboard access boundaries.
- Exact next step: in a fresh isolated batch, recover the newest handoff, Git status/stat, and one clean Shared or Keyboard/Engine daily-input/layout/personalization target not already reviewed. Change at most one production file only after confirming a reachable root cause, then read the final diff and run git diff --check, python -X utf8 -B Tools/verify_swift_integrity.py, and python -X utf8 -B Tools/ci_guardrails.py. Do not repeat this PrivacyGate review absent new failure evidence. Historical Vault mirror cascade deletion still requires a reliable association ID; never infer it from title/source.

### 2026-12-17 07:20 batch handoff (read-only)

- Author and sole handoff writer: supervisor, fresh isolated batch. Recovered the log tail, Git status/stat, and existing tracked diff first. The 07:00 PrivacyGate review and all earlier readable handoffs are already present; the 11:40 engine?.releaseMemory() rollback was confirmed documented by later entries and was not repeated. Preserved every tracked and untracked change, including PasteboardMonitor.swift, AIAssistantPanelView.swift, ClipboardPanelView.swift, AICognitiveMemoryDB.swift, the hook/test files, Tools/data/lingxi.db, Tools/fix_test_encoding.py, and 推动8.1分支.bat. No delegation, process termination, source/test edit, commit, push, publication, or deployment.
- Exact target and evidence: D:\Lingxi\Shared\InputStabilityGuard.swift had clean status and empty target diff (git diff exit 0). It is a pure-logic enum with zero UIKit dependency exposing 7 static methods for the daily input chain: shouldClearComposingOnTextDidChange, shouldClearEnglishComposingOnTextDidChange, safeEnglishReplacementDeleteLength, shouldRefreshIdleSuggestionsOnTextDidChange, shouldAutoSwitchToEnglish, shouldAutoCapitalizeEnglish, shouldProactivelyReadClipboardPreview. Each method has complete guard clauses and documented intent. Verified all call-site wiring via repo-wide search: KeyboardViewController.swift lines 813/839/859 call the clear/refresh methods with arguments matching the signatures; KeyboardViewController+InputAndCandidates.swift lines 952/957/961 call safeEnglishReplacementDeleteLength with expectedPrefix and documentBeforeInput; PasteboardMonitor.swift line 106 calls shouldProactivelyReadClipboardPreview. Existing unit tests cover these paths in Tests/Product/V5FeatureTests.swift and Tests/KeyboardProductTests.swift. The bounded static inspection found no concrete reachable input-stability, composing-clear, replacement-delete, or clipboard-preview defect, so no production or test file was changed.
- Completion/checks/limits: completed state recovery, one-target read-only inspection, and final target status/diff check as clean (git diff --check exit 0 on the target). No source changed, so python -X utf8 -B Tools/verify_swift_integrity.py and python -X utf8 -B Tools/ci_guardrails.py were not run and are not claimed passed. No XCTest, Swift/Xcode build, simulator, or device acceptance. Static inspection cannot verify runtime timing of echo/typing/return grace windows or host-level trait/capitalization behavior.
- Exact next step: in a fresh isolated batch, recover the newest handoff, Git status/stat, and one clean Shared or Keyboard/Engine daily-input/layout/personalization target not already reviewed (e.g. Shared/DraftRecoveryStore.swift draft-protection persistence, or Keyboard/Engine/IdlePredictionContext.swift idle-prediction refresh). Change at most one production file only after confirming a reachable root cause, then read the final diff and run git diff --check, python -X utf8 -B Tools/verify_swift_integrity.py, and python -X utf8 -B Tools/ci_guardrails.py. Do not repeat this InputStabilityGuard review absent new failure evidence. Historical Vault mirror cascade deletion still requires a reliable association ID; never infer it from title/source.
### 2026-12-17 07:40 批次：草稿防丢存储有界调用链核对（只读）

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先读取日志末尾、git status --short、git diff --stat 与 Shared/DraftRecoveryStore.swift 目标差异；确认最新可读交接为 07:20（InputStabilityGuard 只读审查），11:40 engine?.releaseMemory() 回滚及 02:43 PasteboardMonitor 修复均有后续交接，不重复改动。保留全部既有 tracked/untracked 文件；未委派、未终止进程、未提交、推送、发布、部署。
- 精确目标与证据：D:\Lingxi\Shared\DraftRecoveryStore.swift 状态干净、目标 diff 为空。完整读取全部源码并核对四个生产调用点：Keyboard/KeyboardViewController+CommitAndTranslate.swift:100、:131 的 record 调用在 settings.draftRecoveryEnabled 为真且非安全字段/无痕时触发，isSecureField/isIncognito/enabled 参数正确传递；flushDraftRecoveryIfNeeded() 取宿主上文与草稿缓冲的较长者作为候选文本。shouldCapture 先经 PrivacyGate.enforce(.persistDraft, ...) 隐私门禁，再过滤长度 < 18 字及 ClipboardClassifier 敏感内容。load/delete/clearAll 在 ClipboardPanelView.swift:373/:734/:141 调用，09:20 批次已为 load/delete 补上隐私门禁，本批确认改动仍在。所有文件 I/O 均在 NSLock 保护下，无竞态。merge 的 12 分钟原地更新逻辑（相同文本更新时间、前缀重合 >= 12 字或包含关系时替换、去重插入）边界处理合理。有限静态核对未证实新的可达输入/UI/个性化缺陷，未改生产或测试文件。
- 完成/未完成：完成有界状态回收、既有修复核对、目标源码全量阅读与直接调用链核对；无产品优化。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；静态检查不等于运行时验证。无源码变化，未运行 git diff --check、python -X utf8 -B Tools/verify_swift_integrity.py 或 python -X utf8 -B Tools/ci_guardrails.py，不声称通过。
- 精确下一步：下批先读本日志最新末尾、git status/stat 与一个未重复的干净目标 diff。Keyboard/UI 已全覆盖，Shared 已审查 LingxiSettings、PrivacyGate、InputStabilityGuard、DraftRecoveryStore；可转向 Keyboard/Engine 下日志未覆盖的干净文件（如 Keyboard/Engine/UserLearningStore.swift 或 Keyboard/Engine/PinyinEngine+Glide.swift），沿直接调用链确认可触发根因后再做至多一个生产文件微改。历史 Vault 镜像级联删除仍须可靠关联 ID，禁止按标题/source 推断。
### 2026-12-17 08:00 批次：11:40 回滚交接核对与只读收尾

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先回收日志末尾、`git status --short`、`git diff --stat` 与现存差异；确认最新可读交接为 07:40（DraftRecoveryStore 只读核对）。11:40 批次的 `engine?.releaseMemory()` 回滚已由 2026-12-16 11:40 条目（日志第 683 行）记录，且 `Keyboard/KeyboardViewController.swift` 不在工作区已修改文件集中、目标差异为空，确认回滚已落盘、源码与日志均已由后续批次补齐，无需补写或重复改动。保留全部既有 tracked/untracked 文件；未委派、未终止进程、未提交、推送、发布、部署。
- 精确核对与证据：全仓检索 `releaseMemory` 命中基线调用（KeyboardViewController.swift:581、CandidateService.swift:218、PinyinEngine.swift:146、SupplementLexicon.swift:77），均属既有基线而非 11:20 新增行；`Keyboard/KeyboardViewController.swift` 无工作区差异，11:20 新增调用已被移除、文件回到基线。日志中 11:40 回滚交接及后续多批交接均存在，源码与日志均已补齐。另确认 `Keyboard/Engine/UserLearningStore.swift` 状态干净、目标差异为空，列为本批候选目标但未展开内容调查。
- 完成/未完成：完成状态回收、11:40 遗留交接核对与候选目标清洁度确认；未改生产源码或测试，未开始新调查或委派。既有工作区差异（PasteboardMonitor、AIAssistantPanelView、ClipboardPanelView、AICognitiveMemoryDB、hook 测试/实现、日志）及未跟踪项（Tools/data/lingxi.db、Tools/fix_test_encoding.py、推动8.1分支.bat）全部保留、未触碰。
- 检查与未验证：无源码变化，未运行 `git diff --check`、`python -X utf8 -B Tools/verify_swift_integrity.py`、`python -X utf8 -B Tools/ci_guardrails.py`，不声称通过；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。静态核对不等于构建或运行时验证。
- 精确下一步：下一隔离批次先读本日志最新末尾、`git status --short`/`stat` 与一个干净目标 diff。Keyboard/UI 与 Shared 主链路（LingxiSettings、PrivacyGate、InputStabilityGuard、DraftRecoveryStore）均已覆盖，可转向 Keyboard/Engine 未审查文件（如 UserLearningStore.swift、IdlePredictionContext.swift、PinyinEngine+Glide.swift），沿直接调用链确认可触发根因后再做至多一个生产文件微改；源码变化后读最终 diff 并执行三个规定静态检查。历史 Vault 镜像级联删除仍须可靠关联 ID，禁止按标题/source 推断。

### 2026-12-17 08:20 batch handoff (read-only cutoff)

- Author and sole handoff writer: supervisor, fresh isolated batch. Recovered the latest readable log tail, `git status --short`, `git diff --stat`, and existing workspace state. The 08:00 entry already confirms the 11:40 `engine?.releaseMemory()` rollback is present in source and handoff; no repeat repair was performed. All tracked and untracked work remains preserved. No delegation, process termination, source/test edit, commit, push, publication, or deployment.
- Completion and limits: the initial state recovery completed. The three-minute cutoff was reached before opening a new target, so no new investigation, source change, or static check was started. No XCTest, Swift/Xcode build, simulator, or device acceptance was run.
- Exact next step: in a fresh isolated batch, recover this newest handoff plus Git status/stat, then inspect the clean `Keyboard/Engine/UserLearningStore.swift` target through its direct callers for one reachable daily-input or personalization defect. Change at most one production file only after confirming the root cause; then read the final diff and run `git diff --check`, `python -X utf8 -B Tools/verify_swift_integrity.py`, and `python -X utf8 -B Tools/ci_guardrails.py`. Historical Vault mirror cascade deletion still requires a reliable association ID; never infer it from title/source.
### 2026-12-17 08:40 批次：闲置联想上文有界调用链核对（只读）

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先读取日志末尾、`git status --short`、`git diff --stat` 与目标差异；最新交接为 08:20，已确认 11:40 的 `engine?.releaseMemory()` 回滚及交接均已落盘，不重复处理。全部既有 tracked/untracked 工作保持原样；未委派、未终止进程、未提交、推送、发布或部署。
- 精确目标及证据：08:20 交接建议的 `Keyboard/Engine/UserLearningStore.swift` 在当前工作树不存在（目标读取返回路径不存在，且 `rg --files Keyboard` 无此文件），故不对该过时路径作假设。改为检查仓库中存在且未列入已审查目标的 `Keyboard/Engine/IdlePredictionContext.swift`：目标 status 干净且 diff 为空。`keys(fromBeforeCursor:)` 只扫描光标前最后 64 个字符，至多提取末尾连续 4 个汉字并生成长到短的后缀；非汉字截断；权重仅对 1…4 的有效长度返回 (0,1] 范围值。直接生产调用位于 `Keyboard/KeyboardViewController+InputAndCandidates.swift` 的闲置联想路径：安全字段/英文模式门控、按上文片段查 `engine.predictNext`、同词取最佳分数并限制前 10 项；正文无可用片段时仅在 `lastCommittedWord` 全为汉字时回退。`Tests/IdlePredictionContextTests.swift` 覆盖标点截断、片段与权重、长度、纯汉字判定及边界。有限静态检查未发现新的可达日常输入/个性化缺陷，未改生产或测试文件。
- 完成、检查与限制：完成状态回收、过时路径确认、单目标源码与直接调用/测试核对、目标最终 status/diff 检查。无源码变化，未运行 `git diff --check`、`python -X utf8 -B Tools/verify_swift_integrity.py` 或 `python -X utf8 -B Tools/ci_guardrails.py`，不声称这些检查通过；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。静态检查不等于运行时验证。
- 精确下一步：下个隔离批次先恢复最新日志末尾、`git status --short`/`git diff --stat` 和一个确实存在、此前未审查的干净日常输入/UI/个性化目标；先核对路径，再沿直接调用链寻找可触发根因。仅在根因明确后至多改一个生产文件，并按要求读最终 diff、运行三项静态检查。此前建议的 `Keyboard/Engine/UserLearningStore.swift` 路径无效，不要重试该路径。历史 Vault 镜像级联删除仍需可靠关联 ID，禁止按标题/source 推断。
### 2026-12-17 09:00 批次：滑行解码路径有界核对（只读）

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先读取日志末尾、`git status --short`、`git diff --stat` 与现有差异；确认 08:40 交接已记录 IdlePredictionContext 核对、11:40 `engine?.releaseMemory()` 回滚及交接已补齐。保留所有既有 tracked/untracked 文件，无委派、无进程终止、无提交/推送/发布/部署。
- 目标与根因证据：08:40 建议的 `Keyboard/Engine/PinyinEngine+Glide.swift` 在仓库不存在，未对该路径作修改。实际实现为干净且目标 diff 为空的 `Keyboard/Engine/GlideTypingDecoder.swift`。核对 `decodeTouchPath`/`decodeNormalized`：轨迹不足两点、键距不大于 10、重采样长度小于 0.75、无起终点候选、无词池均提前返回；候选几何走廊和评分后按 limit 截取。直接生产调用位于 `Keyboard/KeyboardViewController+EventDispatch.swift` 的 `handleGlideInput`，固定传 `limit: 12`，再将最佳候选接入英文上屏或中文重排。现有 `Tests/LingxiTests.swift` 覆盖中英文解码；未运行测试。有限静态核对未证实新的可达输入/个性化缺陷，无源码或测试修改。
- 完成、检查与限制：完成状态回收、过时目标路径确认、实际单文件源码及直接调用/测试引用核对、目标状态/diff 确认为干净。无源码变化，未运行 `git diff --check`、`python -X utf8 -B Tools/verify_swift_integrity.py` 或 `python -X utf8 -B Tools/ci_guardrails.py`，不声称通过；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。既有工作区差异与未跟踪文件均保留、未触碰。
- 精确下一步：下一隔离批次先恢复最新交接与 Git 状态/统计，再选择一个路径确实存在、日志未覆盖且目标干净的日常输入/UI/个性化文件，沿直接调用链确认根因后决定是否修改。若源码变化，读最终 diff 并运行三项规定静态检查。历史 Vault 镜像级联删除仍需可靠关联 ID，禁止按标题/source 推断。
### 2026-12-17 09:20 批次：拼音引擎类型与输入表有界核对（只读）

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先回收日志末尾、`git status --short`、`git diff --stat` 与既有差异；确认 09:00 交接已记录 GlideTypingDecoder 核对，11:40 `engine?.releaseMemory()` 回滚及后续交接均已补齐。保留全部既有 tracked/untracked 文件；未委派、未终止进程、未提交、推送、发布或部署。
- 精确目标与证据：D:\Lingxi\Keyboard\Engine\PinyinEngineTypes.swift 状态干净、目标 diff 为空。`PinyinCandidate` 的 word/py/lp/consumed/isExact/source/codeHint 字段被 CandidateService、KeyboardViewController 输入提交路径、候选栏及滑行解码路径直接使用；`WubiQueryResult` 的空码、四码唯一、临时拼音标记由 `PinyinEngine+AuxiliaryModes.swift` 生成并由 `KeyboardViewController+InputAndCandidates.swift` 消费。三组静态输入表也有明确调用：embeddedEnglishTokens 用于混合英文识别，englishAutoCorrections 用于英文补全，adjacentKeys 用于拼音邻键纠错。调用方的边界门控与字段传递未显示可触发的输入或个性化缺陷，未修改生产或测试文件。
- 完成/未完成：完成单目标源码、直接引用与三条输入路径的有界核对；没有确认的根因，因此没有产品修复。目标 `git diff --check` 通过且无目标差异；无源码变化，未运行 `python -X utf8 -B Tools/verify_swift_integrity.py` 或 `python -X utf8 -B Tools/ci_guardrails.py`，不声称这些检查通过。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；静态检查不代表运行时验证。
- 精确下一步：下一隔离批次先读取本交接、Git status/stat 与目标 diff，再检查尚未覆盖且确实存在的 `Keyboard/Engine/PinyinEngine+AuxiliaryModes.swift` 及其 Wubi 输入调用链；仅在确认可达根因后至多修改一个生产文件，并在源码变化后读取最终 diff、运行三项规定静态检查。历史 Vault 镜像级联删除仍须可靠关联 ID，禁止按标题/source 推断。
### 2026-12-17 09:40 批次：五笔 z 临时拼音锁边界优化

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先回收日志末尾、`git status --short`、`git diff --stat` 与目标差异；确认 09:20 交接已记录 PinyinEngineTypes 核对，11:40 `engine?.releaseMemory()` 回滚及后续交接均已落盘，未重复改动。保留全部既有 tracked/untracked 文件；未委派、未终止进程、未提交、推送、发布、部署。
- 精确目标与根因证据：唯一生产文件为 `D:\Lingxi\Keyboard\Engine\PinyinEngine+AuxiliaryModes.swift`。`queryWubi(raw:settings:contextBeforeCursor:limit:)` 开头即获取 `engineLock`，并在 `z` 临时拼音分支同步调用 `query(raw:settings:contextBeforeCursor:limit:)`；`PinyinEngine.swift:68` 确认 `engineLock` 为 `NSRecursiveLock`，而 `query` 在 `PinyinEngine.swift:170-171` 再次加锁。递归锁使该路径不会死锁，但 `queryWubi` 的 defer 解锁意味着调用方从进入五笔查询到返回候选期间一直独占锁，把完整拼音查询耗时纳入五笔候选计算，其他输入/个性化查询只能串行等待。
- 修复与语义：仅在该嵌套 `query(...)` 调用前后临时解锁/重新加锁，使该长查询期间其他引擎任务可以交错。候选、日期快捷词、编码提示、displayBuffer、isTempPinyin/isUnique4/isEmptyCode 等返回值逻辑完全保留。未改 `wubiReverseHint` 的加锁（其查询短小且仍处于递归锁保护内）。
- 完成/未完成：完成状态回收、单目标调用链与锁边界确认、唯一生产文件微改、最终 diff 阅读及规定静态检查。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；静态结果不等于运行时或并发验证。
- 检查：`git diff --check -- Keyboard/Engine/PinyinEngine+AuxiliaryModes.swift` 退出 0；`python -X utf8 -B Tools/verify_swift_integrity.py` 退出 0，输出 260 files / 3 targets / 0 conflicts / 0 unresolved members；`python -X utf8 -B Tools/ci_guardrails.py` 退出 0，0 warning。目标 diff 已读回，仅含上述一处锁边界改动。
- 精确下一步：下批先读本日志最新末尾、`git status --short`/`git diff --stat` 与目标 diff。本批锁边界修复的实际并发收益尚未运行时验证；除非有可复现卡顿/竞态证据，不重复本改动。可继续选择路径确实存在、日志未覆盖的干净日常输入/UI/个性化目标，沿直接调用链确认根因后至多改一个生产文件，并在源码变化后运行三项规定静态检查。历史 Vault 镜像级联删除仍须可靠关联 ID，禁止按标题/source 推断。### 2026-12-17 10:00 批次：SmartCandidateHelper 候选补充有界核对（只读）

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先回收日志末尾、`git status --short`、`git diff --stat` 与目标差异；确认最新可读交接为 09:40（PinyinEngine+AuxiliaryModes 五笔 z 锁边界优化），11:40 `engine?.releaseMemory()` 回滚已由后续多批交接确认落盘、源码与日志均补齐，不重复改动。保留全部既有 tracked/untracked 文件（含 09:40 修复、PasteboardMonitor、AIAssistantPanelView、ClipboardPanelView、AICognitiveMemoryDB、hook 测试/实现、Tools/data/lingxi.db、Tools/fix_test_encoding.py、推动8.1分支.bat）；未委派、未终止进程、未提交/推送/发布/部署。
- 精确目标与证据：09:40 修复 diff 已读回确认完整保留（仅 PinyinEngine+AuxiliaryModes.swift 一处临时解锁/重加锁边界改动）。本批唯一核对目标为状态干净、目标 diff 为空的 `Keyboard/Engine/SmartCandidateHelper.swift`。逐段阅读 `extraCandidates`、`isVToolQuery`、`isUToolQuery`、`contextCompletions`、`emojiPredictions` 五组方法：`seenWords` 去重在所有追加路径生效；v/V 模式前缀判定区分全拼小写 v 与双拼/五笔大写 V；`rmb` 金额解析与 `isVToolQuery` 一致使用 `lowerBody.dropLast(3)`；算式、日期、名片夹、地理定位、工具串各分支边界门控完备；邮箱域名补全在 `@` 存在时过滤空白/斜杠与超长后缀、`domain != targetPrefix` 排除已输入项；`isURLField` 仅在 `englishPrefix` 为空时触发；`emojiPredictions` 首词精确匹配与尾缀回退长度边界合理。有限静态核对未证实新的可达日常输入/个性化缺陷，未改生产或测试文件。
- 完成/未完成：完成状态回收、09:40 修复完整性确认、单目标源码全量阅读与五组方法边界核对、最终 diff 阅读。本批无产品优化或修复。
- 检查：`git diff --check` 退出 0（仅 CRLF 警告，无空白错误）；`python -X utf8 -B Tools/verify_swift_integrity.py` 退出 0，输出 260 files / 3 targets / 0 conflicts / 0 unresolved members；`python -X utf8 -B Tools/ci_guardrails.py` 退出 0，0 warning。三项静态检查针对工作树当前状态（含 09:40 修复）全部通过。
- 未验证项：未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；静态结果不等于运行时或并发验证，09:40 锁边界修复的实际并发收益仍未运行时验证。
- 精确下一步：下一隔离批次先读本日志最新末尾、`git status --short`/`git diff --stat` 与目标 diff。Keyboard/Engine 已覆盖 KeyboardCompositionState、IdlePredictionContext、GlideTypingDecoder、PinyinEngineTypes、PinyinEngine+AuxiliaryModes、SmartCandidateHelper；剩余未审查干净目标可转向 CandidateService.swift、ContextualReranker.swift、PinyinEngine.swift、PinyinSegmenter.swift、PinyinSyllables.swift、SupplementLexicon.swift（WebKitAudioCaptureEngine 偏音频采集，非日常输入链路优先）。沿直接调用链确认可触发根因后至多改一个生产文件，源码变化后读最终 diff 并运行三项规定静态检查。历史 Vault 镜像级联删除仍须可靠关联 ID，禁止按标题/source 推断。

### 2026-12-17 10:20 批次：CandidateService 候选代际与缓存键有界核对（只读）

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先恢复日志最新末尾、Git status/stat 与现存差异；确认 10:00 已记录 SmartCandidateHelper 核对，09:40 的 PinyinEngine+AuxiliaryModes 锁边界修复仍在工作树且仅该文件属于本轮之前的生产差异。保留全部既有 tracked/untracked 文件；未委派、未终止进程、未提交、推送、发布或部署。
- 精确目标及证据：D:\Lingxi\Keyboard\Engine\CandidateService.swift 状态干净、目标 diff 为空。检查 CandidateRequest.cacheKey 的 raw、scheme、相关设置标志、limit、T9 锁定音节、上下文后缀和地理签名；检查 CandidateService.compute 的取消检查、generation 单调门控及 32 项 LRU。直接调用位于 KeyboardViewController+InputAndCandidates.swift:576-600（T9）与 :668-690（拼音）：每次 recompute 先取消旧任务并递增 candidateGeneration；主线程发布结果还核对取消状态、代际、raw、布局/锁定音节及方案。clearComposing 与视图离开路径也取消任务并递增代际。PinyinEngine.query/queryT9 的上下文加权只取末尾 8 个汉字，mergedPairBonus 只取末尾 4 个字符；cacheKey 的末尾 16 字符覆盖这些直接读取范围。零等待 cachedResponse 当前未被生产调用。有限静态调用链未发现可达的旧结果覆盖或缓存键冲突根因，未改生产或测试文件。
- 完成/检查/未验证：完成单目标源码及直接异步调用链核对、目标最终状态/diff 检查；`git diff --check -- Keyboard/Engine/CandidateService.swift` 退出 0。无源码变化，未运行 `python -X utf8 -B Tools/verify_swift_integrity.py` 或 `python -X utf8 -B Tools/ci_guardrails.py`，不声称通过；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。静态核对不证明运行时并发行为。
- 精确下一步：新隔离批次先恢复本日志末尾、Git status/stat 与目标 diff；可选择一个路径确实存在、此前未覆盖的干净日常输入或个性化目标（例如 ContextualReranker.swift），沿直接调用链核实可达根因后再决定是否修改。至多修改一个生产文件；源码变化后读最终 diff 并运行 `git diff --check`、`python -X utf8 -B Tools/verify_swift_integrity.py`、`python -X utf8 -B Tools/ci_guardrails.py`。历史 Vault 镜像级联删除仍须可靠关联 ID，禁止按标题/source 推断。
### 2026-12-17 10:40 批次：上下文重排直接调用链有界核对（只读）

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先读取日志末尾、Git status/stat 与现存差异；确认 10:20 CandidateService 核对已记录，11:40 `engine?.releaseMemory()` 回滚及交接已由后续批次补齐。保留全部既有 tracked/untracked 工作；未委派、未终止进程、未提交、推送、发布或部署。
- 精确目标及根因证据：`D:\Lingxi\Keyboard\Engine\ContextualReranker.swift` 状态干净、目标 diff 为空。直接生产调用为 `D:\Lingxi\Keyboard\Engine\PinyinEngine.swift:842` 的 `contextBonusMap(from:userLearning:)`：结构化 `bonusMap` 首先生成加分；仅当上下文尾部含汉字才追加系统/个人 Bigram，并且 Bigram 加权分数高于现有分时才替换。结构化规则对末尾数字加量词/时间候选加权，对星期、序数、短语尾缀生成词项加分；未改变提交路径或候选集合。现有测试覆盖数字、年份、动词短语和星期样例。沿此直接接入核对未发现新的可达输入/个性化错误根因，因此未改源码或测试。
- 完成/检查/未验证：完成单目标实现及直接调用链核对、最终目标 status/diff 复核；`git diff --check -- Keyboard/Engine/ContextualReranker.swift` 退出 0。无源码变化，未运行两项全量 Python 静态脚本，也未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；静态检查不证明真实输入体验。
- 精确下一步：新隔离批次先读取本日志最新末尾、Git status/stat 和目标 diff；可检查尚未覆盖且确实存在的 `Keyboard/Engine/PinyinEngine.swift` 或 `PinyinSegmenter.swift`，沿直接调用链确认根因后再决定是否改动。最多修改一个生产文件；如源码变化，读最终 diff 并运行 `git diff --check`、`python -X utf8 -B Tools/verify_swift_integrity.py`、`python -X utf8 -B Tools/ci_guardrails.py`。不得按标题/source 猜测历史 Vault 镜像关联并级联删除。

### 2026-12-17 11:00 批次：回滚交接确认与拼音切分有界核对（只读）

- 作者及唯一交接写入者：supervisor，本批新隔离会话。先回收日志末尾、Git status/stat 和现存差异。确认日志已在 2026-12-15 12:20 记录 11:40 对词库刷新路径 `engine?.releaseMemory()` 的回退；该词库刷新分支无此调用，当前控制器中的其他命中属于桥接令牌导入与内存警告。相关源码和日志均已补齐，本批没有重复修复。保留所有既有 tracked/untracked 文件；未委派、未终止进程、未提交、推送、发布或部署。
- 精确目标与证据：`D:\Lingxi\Keyboard\Engine\PinyinSegmenter.swift`。只读核对其全拼/T9 切分、双拼展开及缓存：全拼缓存键含方案和小写输入，T9 缓存键含清洗后数字串及锁定音节；两种缓存均在 `segCacheLock` 下读写，并按 64 项淘汰。T9 锁定前缀按输入数字验证后才生成锁定 token；全拼和 T9 输出均受切分数量上限约束。直接生产使用包括 `PinyinEngine` 查询路径、输入组合态切分及 `KeyboardCanvasView` 双拼键帽提示。有限源码与调用点核查未确认新的可达日常输入/UI/个性化根因，因此无源码或测试修改。
- 完成/检查/未验证：完成回滚状态回收、单目标实现与直接调用点核对；目标最终 `git status`/diff 确认干净，`git diff --check -- Keyboard/Engine/PinyinSegmenter.swift` 退出 0。无源码变化，未运行两个全量 Python 静态脚本；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。静态核对不能证明真实输入体验或并发运行时行为。
- 精确下一步：新隔离批次先读取本日志末尾、Git status/stat 和目标 diff；可在确实存在且未审查的干净目标中选择 `Keyboard/Engine/PinyinEngine.swift`，沿单条直接输入调用链找可证实根因。最多修改一个生产文件；如有源码变化，读最终 diff 并运行 `git diff --check`、`python -X utf8 -B Tools/verify_swift_integrity.py`、`python -X utf8 -B Tools/ci_guardrails.py`。禁止 XCTest、编译、模拟器及设备验收，除非另获明确授权。

### 2026-12-17 11:20 批次：11:40 回滚遗留状态核对与交接补齐

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先读取日志末尾、Git status/stat 与既有差异；末尾最近条目为 11:00。用户指出最近 11:40 批次的交接调用失败，因此优先确认该遗留，不启动无关调查或委派。
- 精确核对及证据：`Keyboard/KeyboardViewController.swift` 的目标差异为空（`git diff -- Keyboard/KeyboardViewController.swift` 无输出）。源码 `releaseMemory()` 命中仅为既有桥接令牌导入（第 581、591 行）和内存警告（第 732 行）；用户所指词库刷新路径没有该调用。日志既有回滚记录（含 12-16 11:40 的记录及后续核对）；本批已确认回滚源码状态，未重复修改。
- 完成/未完成：完成 11:40 回滚状态回收，并由本批作者补齐交接。未开始新目标调查，未改生产源码或测试。保留所有既有 tracked/untracked 文件；未委派、未终止进程、未提交、推送、发布或部署。
- 检查与未验证：源码无变化，未运行 `python -X utf8 -B Tools/verify_swift_integrity.py`、`python -X utf8 -B Tools/ci_guardrails.py` 或 XCTest/编译/模拟器/设备验收；不声称运行时验证。日志更新后读取最终 diff、运行 `git diff --check` 并读回本条。
- 精确下一步：下一隔离批次先读取本日志最新末尾、Git status/stat 和目标 diff；选择一个路径确实存在、未审查且干净的日常输入/UI/个性化目标，先沿直接调用链确认根因。只有确认根因后才改至多一个生产文件，并读取最终 diff、运行三项规定静态检查。历史 Vault 镜像级联删除仍须可靠关联 ID，禁止按标题/source 猜测。

### 2026-12-17 11:40 批次：词库刷新 releaseMemory 回退交接补齐

- 作者及唯一交接写入者：supervisor，本批。遵照本轮要求，先恢复最新日志末尾与 Git status/stat/diff；11:20 是日志最新条目。此前同时间主题的历史记录不能代替本次交接。本批没有触碰既有未提交或未跟踪文件。
- 精确核对：`Keyboard/KeyboardViewController.swift` 无工作区差异；当前 `releaseMemory()` 命中仅位于桥接令牌导入和 `didReceiveMemoryWarning()`，词库刷新路径不含该调用，确认 11:40 移除的刷新期 `engine?.releaseMemory()` 未重现。此前已记录的 PinyinEngine+AuxiliaryModes.swift 锁边界改动仍在，未重复修改。其它既有差异均保留。
- 完成/未完成：完成回收状态并补齐本次回滚交接；未开始新的目标调查、未改源码或测试。根据本轮任务上下文，11:40 批次已完成静态检查；本批未重跑这些检查，不将其记作本批结果。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。未提交、推送、发布或部署。
- 检查与下一步：本批只改变交接日志；日志最终差异将以 `git diff --check` 核对并读回。下一隔离批次再依流程回收最新日志、Git 状态与差异，选择单一目标；仅在根因可证实后改最多一个生产文件，并执行规定的三项静态检查。历史 Vault 镜像级联删除仍需可靠关联 ID，禁止按标题/source 推断。

### 2026-12-17 12:00 批次：上下文 Bigram 非汉字边界修复

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先回收日志最新末尾、`git status --short`、`git diff --stat` 与目标 diff；确认 11:40 词库刷新 `releaseMemory()` 回滚及交接已落盘，保留全部既有 tracked/untracked 文件，未委派、未终止进程、未提交、推送、发布或部署。
- 精确路径及根因证据：唯一生产改动为 `D:\Lingxi\Keyboard\Engine\PinyinEngine.swift`。`Keyboard/KeyboardViewController+InputAndCandidates.swift` 的候选查询和空闲预测都把宿主 `documentContextBeforeInput` 作为 `contextBeforeCursor` 传入；原 `contextBonusMap` 与 `mergedPairBonus` 用 `suffix(...).filter(汉字)` 删除中间英文、数字、标点后再拼接，可能把“汉字 + 非汉字分隔符 + 汉字”误当连续 Bigram 或合词。该行为与 `IdlePredictionContext` 已采用的“遇到非汉字即停止”边界不一致，能直接造成日常输入候选/个性化联想跨边界污染。
- 完成内容：在 `PinyinEngine.swift` 增加 `trailingHanCharacters(from:maxLength:)`，从光标位置向前只收集连续汉字尾段；`contextBonusMap` 的 8 字窗口和 `mergedPairBonus` 的 4 字窗口均改用该尾段，保留原长度、权重、缓存及候选排序逻辑。仅修改这一生产文件，未添加测试文件。
- 检查：最终目标 diff 已读回；`git diff --check` 退出 0（仅既有 CRLF 转换警告）；`python -X utf8 -B Tools/verify_swift_integrity.py` 退出 0，`262 files / 3 Xcode targets / 0 conflicts / 0 unresolved members`；`python -X utf8 -B Tools/ci_guardrails.py` 退出 0，`0 warning`。
- 未完成/未验证：未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；静态检查不等于 Swift 编译、真实宿主上下文或运行时候选体验验证。未触碰既有其它差异与未跟踪文件。
- 精确下一步：下一隔离批次先恢复本条交接及 Git status/stat/目标 diff；优先只读核对该边界修复是否已有合适测试覆盖，或选择另一个确实存在且未审查的日常输入/UI/个性化干净目标。若补回归测试，注明未运行；若发现新根因，最多修改一个生产文件并重跑三项规定静态检查。历史 Vault 镜像级联删除仍需可靠关联 ID，禁止按标题/source 推断。

### 2026-12-17 12:20 批次：Bigram 非汉字边界修复回归覆盖核对（只读）

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。按要求先读取日志末尾、Git status/stat 和目标 diff；确认 12:00 的 PinyinEngine.swift 边界修复与交接已落盘，11:40 releaseMemory 回滚也已补齐。保留全部既有 tracked/untracked 文件；目标过滤的本机进程查询未发现指向 Lingxi/PinyinEngine 的 Python/Claude/Codex 写入命令。未委派、未终止进程、未提交、推送、发布或部署。
- 精确目标及覆盖证据：仅核对 `Keyboard/Engine/PinyinEngine.swift` 当前差异与测试引用。目标 diff 保留 `trailingHanCharacters(from:maxLength:)`，由 `contextBonusMap` 的 8 字窗口及 `mergedPairBonus` 的 4 字窗口调用；逻辑在最近的非基本汉字字符处停止。`Tests/IdlePredictionContextTests.swift` 覆盖同类 idle 上下文截断，但 `rg` 未找到针对 PinyinEngine Bigram/合词上下文跨非汉字边界的测试。未发现已落盘的专门回归断言；本批不重复修复，也不增加测试。
- 完成、检查与限制：完成状态回收、单目标最终 diff 核对和有界测试覆盖搜索；未改源码/测试。未运行静态脚本、XCTest、Swift/Xcode 编译、模拟器或设备验收，不声称通过。其余工作区差异和未跟踪文件均保留。
- 精确下一步：新隔离批次先恢复本条交接、Git status/stat 与目标 diff；为 `PinyinEngine.swift` 的 Bigram 和合词两条路径补充窄范围非汉字分隔符回归断言（至少验证汉字 + 标点/拉丁字符 + 汉字不会拼成跨界上下文；上下文尾部连续汉字仍生效），仅新增必要测试文件并注明未运行；若修改生产源码，再按流程读取最终 diff 并运行三项规定静态检查。历史 Vault 镜像级联删除仍须可靠关联 ID，禁止按标题/source 推断。

### 2026-12-17 12:40 批次：Bigram 边界修复状态复核（只读）

- 作者及唯一交接写入者：supervisor，本批新隔离会话。读取日志末尾、`git status --short`、`git diff --stat` 与目标差异；日志已包含 11:40 `releaseMemory()` 回滚的源码/交接确认，以及 12:00 Bigram 修复和 12:20 覆盖缺口记录，均不重复处理。当前工作树有多项既有修改和未跟踪文件，全部保留；未委派、未终止进程、未提交、推送、发布或部署。
- 精确目标与证据：核对 `Keyboard/Engine/PinyinEngine.swift` 差异，确认 `contextBonusMap` 的 8 字窗口和 `mergedPairBonus` 的 4 字窗口仍调用 `trailingHanCharacters`，从上下文末尾遇到非汉字即停止。`rg` 搜索测试及实现中相关符号后，未发现针对这两条 PinyinEngine 路径跨标点/拉丁字符边界的回归断言；现有 `IdlePredictionContextTests` 只覆盖相邻的 idle 上文截断行为。该生产文件含此前已落盘修改，本批未碰源码/测试，也未据此声称修复已有专测覆盖。
- 完成/未完成：完成回滚与既有修复状态回收、单目标差异及回归覆盖搜索。未完成项是为 Bigram 和合词上下文补窄范围回归断言；应先为私有路径确定可从现有引擎查询触达的测试夹具，再验证“汉字+标点/拉丁字符+汉字”不跨界、末尾连续汉字仍生效，仅新增必要测试文件。若夹具不适用，记录阻塞与最小可测试接口方案，不为方便而改生产可见性。
- 检查与未验证：本批未改源码或测试，未运行静态脚本、`git diff --check`、XCTest、Swift/Xcode 编译、模拟器或设备验收；不声称通过。静态阅读不等于构建或运行时验证。
- 精确下一步：下一隔离批次先读取本条最新交接、Git status/stat 和目标 diff；优先完成上述测试夹具评估及回归断言。用户明确禁止 XCTest/编译/模拟器/设备验收，故新增回归只记录未运行。源码变更时按要求读取最终差异并运行 `git diff --check`、`python -X utf8 -B Tools/verify_swift_integrity.py`、`python -X utf8 -B Tools/ci_guardrails.py`。历史 Vault 镜像级联删除仍须可靠关联 ID，禁止按标题/source 推断。
### 2026-12-17 13:12 批次：Bigram 回归夹具评估与时限收尾（只读）

- 作者及唯一交接写入者：supervisor，本批新隔离会话。先恢复日志末尾、`git status --short`、`git diff --stat` 及 PinyinEngine 测试目标状态；确认 11:40 `releaseMemory()` 回滚、12:00 `PinyinEngine.swift` 边界修复及 12:20/12:40 覆盖缺口交接均已落盘，未重复修复。保留全部既有 tracked/untracked 修改；未委派、未终止进程、未提交、推送、发布或部署。
- 精确目标与证据：检查 `Tests/LingxiTests.swift` 的现有公共 `PinyinEngine.query(..., contextBeforeCursor:)` 测试入口、`Tests/Support/TestDBHelper.swift` 的资源定位方式，以及 `PinyinEngine.swift` 私有 `contextBonusMap`/`mergedPairBonus` 对查询结果的调用。上下文重排还包含 `ContextualReranker` 独立规则，因此单凭比较上下文候选排名不足以隔离 Bigram/合词边界。尝试只读查看 `Keyboard/Resources/pinyin.sqlite` 中 Bigram 样例的 Python 命令因 PowerShell/引号拼接产生 SyntaxError（退出 1）；该命令失败，未据此声称检查成功。现有证据不足以写出可稳定、专门触达两条私有路径的断言；本批未改生产或测试文件，也未新增/运行测试。
- 完成/检查/未验证：完成一次有界状态回收、测试夹具入口评估、目标测试文件状态核对及交接。源码未变；未运行 Swift 静态脚本、XCTest、Swift/Xcode 编译、模拟器或设备验收。对本批日志执行 `git diff --check -- docs/superpowers/plans/2026-12-14-night-shift-log.md`，结果见本条落盘后核对；静态阅读不代表运行时验证。
- 精确下一步：下一新隔离批次先读本条、Git status/stat 与 `PinyinEngine.swift` 目标 diff；用正确引用的只读 SQLite 查询（或审阅测试库 schema/数据）找出一组真实 sys_bigram 与对应查询候选，再评估公共 API 下能否稳定验证“汉字+标点/拉丁字符+汉字不跨界、连续汉字尾部仍生效”，同时排除 `ContextualReranker` 的影响。仅在可形成明确断言时新增必要测试文件并注明未运行；不要为测试改生产可见性。若无法隔离，记录夹具阻塞及最小替代方案。历史 Vault 镜像级联删除仍须可靠关联 ID，禁止按标题/source 推断。
### 2026-12-17 13:52 批次：Bigram 回归夹具数据库表名核对与时限收尾（只读）

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先恢复日志末尾、`git status --short`、`git diff --stat` 与 `Keyboard/Engine/PinyinEngine.swift` 目标差异；确认 11:40 `releaseMemory()` 回滚、12:00 边界修复及 12:20/12:40/13:12 交接均已落盘。保留全部既有 tracked/untracked 修改，未委派、未终止进程、未提交、推送、发布或部署。
- 精确目标与证据：`Tests/LingxiTests.swift` 已有 `PinyinEngine.query(..., contextBeforeCursor:)` 公共入口，`Tests/Support/TestDBHelper.swift` 已有 `pinyin.sqlite` 测试资源定位；当前 `PinyinEngine.swift` 目标差异仍仅将 Bigram 8 字窗口与合词 4 字窗口改为遇到非汉字即停止的 `trailingHanCharacters`。只读 SQLite schema 查询确认实际表名为 `sys_bigrams`，先前按 `sys_bigram` 查询没有命中（该次查询未据此声称样例或回归已验证）；尚未取得真实 Bigram 行与对应稳定候选断言。
- 完成/未完成：完成状态回收、测试入口核对和数据库表名核对；本批未改生产源码、测试或既有未跟踪文件。未完成的是用正确的 `sys_bigrams` schema/样例隔离 Bigram 与合词路径，并决定是否新增窄范围回归断言。
- 检查与未验证：目标源码未变，未运行三项源码变化静态检查；交接追加后执行 `git diff --check -- docs/superpowers/plans/2026-12-14-night-shift-log.md` 并读取本条结果。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；静态与 schema 读取不代表编译或运行时验证。
- 精确下一步：下一新隔离批次先读取本条、Git status/stat 与 `PinyinEngine.swift` 目标 diff；只读查看 `sys_bigrams` 的真实列和样例，沿公共 `query` 入口确认“汉字+标点/拉丁字符+汉字不跨界、连续汉字尾部仍生效”能形成稳定断言，并排除 `ContextualReranker` 影响。只有断言可隔离时才新增必要测试文件，注明未运行；若修改生产源码，最多一个生产文件并执行规定三项静态检查。历史 Vault 镜像级联删除仍须可靠关联 ID，禁止按标题/source 推断。
### 2026-12-17 14:20 批次：Bigram 回归夹具 SQLite 样例核对与只读收尾

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先回收日志最新末尾、`git status --short`、`git diff --stat` 与 `Keyboard/Engine/PinyinEngine.swift` 目标差异；确认 11:40 `releaseMemory()` 回滚、12:00 Bigram 非汉字边界修复及 12:20/12:40/13:12/13:52 交接均已落盘。保留全部既有 tracked/untracked 文件；未委派、未终止进程、未提交、推送、发布或部署。
- 精确目标与证据：继续核对 `Tests/LingxiTests.swift` 的公共 `PinyinEngine.query(..., contextBeforeCursor:)` 入口、`Tests/Support/TestDBHelper.swift` 的词库定位和 `PinyinEngine.swift` 当前目标 diff。首次只读 SQLite 命令因 PowerShell 引号拼接失败，退出码 1；已立即修正为显式 UTF-8 stdin 脚本并成功读回 schema。确认实际表为 `sys_bigrams`，列为 `prev TEXT`、`next TEXT`、`bonus REAL`，并读到如 `('我','们',2.5624)` 的样例。当前生产 diff 仍只包含 `trailingHanCharacters` 让 Bigram 8 字窗口和合词 4 字窗口遇到末尾非汉字即停止。
- 完成/未完成：完成状态回收、失败查询纠正、真实表结构与样例核对、现有公共测试入口核对及最终目标 diff 阅读。本批未修改生产或测试文件。未完成的是为 Bigram 与 `mergedPairBonus` 写出能隔离 `ContextualReranker` 影响的稳定回归断言；仅凭公共查询结果排名不足以证明两条私有路径，不能把未写测试计为通过。
- 检查与未验证：本批 `git diff --check` 退出 0，仅报告既有 CRLF 转换警告；未运行 `python -X utf8 -B Tools/verify_swift_integrity.py` 或 `python -X utf8 -B Tools/ci_guardrails.py`，因为本批无源码变化；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。静态阅读和 SQLite schema 核对不等于编译或运行时验证。
- 精确下一步：下一隔离批次先读取本条交接、Git status/stat 和 `PinyinEngine.swift` 目标 diff；在不改生产可见性的前提下，评估是否能用稳定的 `sys_bigrams` 样例与公共查询构造跨标点/拉丁字符边界断言，并同时验证连续汉字尾部仍生效。若仍无法隔离 `ContextualReranker`，记录夹具阻塞，不为产生改动而修改；若新增必要测试，注明未运行。历史 Vault 镜像级联删除仍须可靠关联 ID，禁止按标题/source 推断。

### 2026-12-17 14:40 批次交接（只读收尾）

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先回收日志末尾、`git status --short`、`git diff --stat` 与 `Keyboard/Engine/PinyinEngine.swift` 目标差异；确认 11:40 `engine?.releaseMemory()` 回滚、12:00 Bigram 汉字边界修复以及 12:20/12:40/13:12/13:52/14:20 后续交接均已记录。保留全部既有 tracked/untracked 文件与工作区改动，未委派、未终止进程、未修改源码或测试，也未提交、推送、发布或部署。
- 精确核对：工作区存在既有多文件改动与未跟踪文件，`git diff --check` 退出码 0，仅报告 CRLF 换行警告，无空白错误。`PinyinEngine.swift` 目标 diff 已落盘：`contextBonusMap` 和 `mergedPairBonus` 两处继续使用 `trailingHanCharacters(from:maxLength:)`，仅抽取末尾连续汉字，并在边界前停止；未发现本批需要处理的新可证实缺陷。
- 完成/检查/限制：完成状态回收、目标差异复核和收尾边界检查。本批无源码变化，未运行 `python -X utf8 -B Tools/verify_swift_integrity.py`、`python -X utf8 -B Tools/ci_guardrails.py`，不宣称通过；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收，静态核对不等于运行时验证。
- 精确下一步：下批先恢复最新交接、Git status/stat 和目标 diff。Bigram/合并词边界仍缺有稳定 `sys_bigrams` 样本或专用测试的验证，不要将未完成测试计为通过；若无法形成明确结论，保留既有修复并记录测试缺口。仅在出现可复现缺陷时，由该目标作者改至多一个生产文件，随后读最终 diff 并运行三项静态检查。历史 Vault 镜像级联删除仍需可靠关联 ID，禁止按标题或 source 猜测。

### 2026-12-17 15:00 ??????????

- ???????????supervisor?????????????????`git status --short`?`git diff --stat` ???????????????? 14:40?11:40 `engine?.releaseMemory()` ??????????????????????? tracked/untracked ????????????????????????????????
- ??????? 14:40 ?????????? `Keyboard/Engine/PinyinSyllables.swift`??????? `Tools/build_dict.py` ????????????????????????? `PinyinSegmenter.init(syllables: PinyinSyllables.all)`????? `all`/`allSet` ??????????????? diff ??????????????????/UI/????????????????
- ??/???????????????????????????????????????????????????????????XCTest?Swift/Xcode ???????????????????? status ??????????????????????
- ??????????????????Git status/stat ???????????????????????????/UI/??????????????????????????????????????? diff ??? `git diff --check`?`python -X utf8 -B Tools/verify_swift_integrity.py`?`python -X utf8 -B Tools/ci_guardrails.py`????? XCTest??????????????? Vault ???????????? ID??????/source ???

### 2026-12-17 15:20 批次：拼音音节生成与切分入口有界核对（只读）

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先回收日志末尾、`git status --short`、`git diff --stat` 与目标差异；确认 11:40 `engine?.releaseMemory()` 回滚、12:00 Bigram 边界修复及后续交接均已记录，本批不重复修复。保留全部既有 tracked/untracked 文件和工作区改动；未委派、未终止进程、未提交、推送、发布或部署。
- 精确目标与证据：`Keyboard/Engine/PinyinSyllables.swift`、`Keyboard/Engine/PinyinSegmenter.swift` 和 `Tools/build_dict.py` 的目标 status/diff 均为空。`Tools/build_dict.py:663-676` 由词库实际音节排序生成 `PinyinSyllables.all`，`PinyinSyllables.swift:49` 由 `all` 构造 `allSet`；`PinyinSegmenter.init(syllables: PinyinSyllables.all)` 在第 174-179 行另将 `syllableAliases` 并入有效集合，T9 与双拼构造继续沿用传入音节。有限只读核对未发现可证实的日常输入、布局或个性化缺陷，未修改生产源码或测试。
- 完成/检查/未验证：完成状态回收、15:00 交接乱码存在性确认、目标差异复核和直接生成/构造调用链核对。日志为本批唯一变化；`git diff --check -- docs/superpowers/plans/2026-12-14-night-shift-log.md` 退出 0，仅报告既有 CRLF 转换警告。未运行 `python -X utf8 -B Tools/verify_swift_integrity.py`、`python -X utf8 -B Tools/ci_guardrails.py`，因无源码变化且不声称其通过；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收，静态核对不等于运行时验证。
- 精确下一步：下一隔离批次先读取本条、Git status/stat 和目标 diff。Bigram/合并词边界仍缺少可隔离 `ContextualReranker` 的稳定回归断言，未完成项不得记为通过；仅在能形成明确断言或可复现缺陷时，由目标作者新增必要测试或最多修改一个生产文件，随后读最终 diff 并运行三项规定静态检查。历史 Vault 镜像级联删除仍须可靠关联 ID，禁止按标题或 source 猜测。

### 2026-12-17 15:40 批次：Bigram/合词边界目标核对与只读收尾

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先按显式 UTF-8 回收日志末尾、`git status --short`、`git diff --stat` 与 `Keyboard/Engine/PinyinEngine.swift` 目标差异；确认 11:40 `engine?.releaseMemory()` 回滚、12:00 Bigram 汉字边界修复以及后续交接均已落盘，不再重复修复。保留全部既有 tracked/untracked 文件；未委派、未终止进程、未提交、推送、发布或部署。
- 精确目标与证据：目标 `PinyinEngine.swift` 的最终 diff 仍仅包含 `trailingHanCharacters(from:maxLength:)`，供 `contextBonusMap` 的 8 字窗口和 `mergedPairBonus` 的 4 字窗口使用；两者均从上下文末尾收集连续汉字，遇到非汉字即停止。`Tests/LingxiTests.swift` 存在 `PinyinEngine.query(..., contextBeforeCursor:)` 公共入口及现有上下文样例，但未找到专门覆盖“汉字+标点/拉丁字符+汉字不跨界、连续汉字尾部仍生效”且可隔离 `ContextualReranker` 的断言。未发现本批可证实的新根因，因此未改生产源码或测试。
- 完成/未完成：完成状态回收、上批落盘核验、目标 diff 阅读和回归入口核对。未完成项仍是为 Bigram/合词边界补窄范围回归断言；不能将该项记为已验证通过。
- 检查与未验证：本批无源码变化，未运行 `python -X utf8 -B Tools/verify_swift_integrity.py` 或 `python -X utf8 -B Tools/ci_guardrails.py`，不声称通过。交接追加后执行 `git diff --check` 并读取结果；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收，静态阅读不等于编译或运行时验证。
- 精确下一步：下一新隔离批次先读取本条、Git status/stat 和目标 diff；继续在不改生产可见性的前提下，用稳定 `sys_bigrams` 样例与公共 `query` 入口评估能否形成可隔离断言。仅在出现可复现缺陷时最多修改一个生产文件，或在断言稳定时新增必要测试并注明未运行；随后读最终 diff 并运行三项规定静态检查。历史 Vault 镜像级联删除须凭可靠关联 ID，禁止按标题或 source 猜测。

### 2026-12-17 16:20 批次：快捷短语存储与调用链有界核对（只读）

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先按显式 UTF-8 回收日志末尾、`git status --short`、`git diff --stat` 与目标差异；确认 11:40 `engine?.releaseMemory()` 回滚、12:00 Bigram 边界修复以及 12:20 至 16:00 的后续交接均已落盘，无需补写或重复改动。保留全部既有 tracked/untracked 文件；未委派、未终止进程、未提交、推送、发布、部署。
- 精确目标与证据：`Shared/QuickPhraseStore.swift` 工作区状态干净、目标 diff 为空。该文件以 App Group JSON 持久化短语，`load()` 在读取失败时回退内置默认；`upsert` 按 ID 更新，新项插入队首；`add`/`delete` 均读取后整表保存。直接调用链包括 `EventDispatch.swift:663` 的“存词为短语”、`ClipboardPanelView.swift:391` 的面板展示、`CrossDeviceSyncAndRelay.swift:1193` 的 GDPR 导出、`SideloadConfigBridge.swift:177/468-474` 的本地快照打包与按 ID 合并导入，以及 `SyncEngine.swift:345` 的持久化注册。有限静态核对未证实用户编辑丢失、导入覆盖、导出缺项或可达的日常输入/个性化缺陷，本批未改生产源码或测试。
- 完成/未完成：完成状态回收、11:40 回滚核对、单目标源码及直接调用链的有界只读核对。未完成项仍是为 Bigram/合词边界补可隔离 `ContextualReranker` 的稳定回归断言；不得将该未完成项记为通过。
- 检查与未验证：本批无源码变化，未运行 `git diff --check`、`python -X utf8 -B Tools/verify_swift_integrity.py` 或 `python -X utf8 -B Tools/ci_guardrails.py`，不声称通过；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收，静态核对不等于编译或运行时验证。既有工作区差异与未跟踪文件均保留。
- 精确下一步：下批先读取本条、Git status/stat 与目标 diff。可在 `Shared` 下选择另一个此前未审查的干净日常输入/个性化目标（如 `Shared/Debouncer.swift`），沿直接调用链确认可复现根因后至多改一个生产文件，再读最终 diff 并运行三项规定静态检查；若只读核对无可证实缺陷则保持现状。Bigram/合词边界的稳定回归断言仍须先排除 `ContextualReranker` 影响，不能因久未完成而计为通过。历史 Vault 镜像级联删除仍须可靠关联 ID，禁止按标题或 source 推断。

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先按显式 UTF-8 回收日志末尾、git status --short、git diff --stat 与目标差异；确认最新可读交接为 15:40（Bigram/合词边界只读收尾），11:40 engine?.releaseMemory() 回滚的源码与交接均已落盘（KeyboardViewController.swift 无工作区差异，releaseMemory 命中仅为桥接令牌导入与内存警告基线），无需补写或重复改动。保留全部既有 tracked/untracked 文件；未委派、未终止进程、未提交、推送、发布、部署。
- 精确目标与证据：D:\Lingxi\Shared\KeyboardSessionHabitBuffer.swift 状态干净、目标 diff 为空，此前未审查。该文件为纯值类型 struct，聚合 14 项会话打字习惯统计，不保存任何输入正文。git grep 确认直接调用链：KeyboardViewController+CommitAndTranslate.swift:110-111 的 recordCommittedText 与 shouldAutoFlush 被 `if inserted != "\n" && allowsPersonalLearning` 门控；flushTypingHabitSessionIfNeeded 入口有 `guard allowsPersonalLearning`（第 158 行）；buildFlushPayloads 在 committedChars 为 0 时返回 nil；KeyboardViewController.swift:781 在 !allowsPersonalLearning 时调用 reset()。InputAndCandidates.swift 中 deleteCount/glideWords/typoCorrectedCount/vModeCount/emojiPickCount 均各自由 allowsPersonalLearning 门控。唯一未门控的是 recordConfusions（第 1037 行），但因 committedChars 不增长时 shouldAutoFlush 不触发、buildFlushPayloads 返回 nil、且禁用时 reset() 清空，不构成可达的隐私泄露或数据外发缺陷。有限静态核对未证实新的可达日常输入/个性化缺陷，未改生产源码或测试。
- 完成/未完成：完成状态回收、11:40 回滚核对、单目标源码与直接调用链的有界只读核对。本批无产品优化或修复。
- 检查：无源码变化，未运行 git diff --check、python -X utf8 -B Tools/verify_swift_integrity.py 或 python -X utf8 -B Tools/ci_guardrails.py，不声称通过；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。静态核对不等于运行时验证。既有工作区差异与未跟踪文件均保留。
- 精确下一步：下批先读取本条、Git status/stat 与目标 diff。Bigram/合词边界仍缺可隔离 ContextualReranker 的稳定回归断言，不得将未完成测试计为通过。可在 Shared 下选择另一个此前未审查的干净日常输入/个性化目标（如 Shared/CustomWordStore.swift、Shared/QuickPhraseStore.swift、Shared/Debouncer.swift），沿直接调用链确认可触发根因后至多改一个生产文件，源码变化后读最终 diff 并运行 git diff --check、python -X utf8 -B Tools/verify_swift_integrity.py、python -X utf8 -B Tools/ci_guardrails.py。历史 Vault 镜像级联删除仍须可靠关联 ID，禁止按标题或 source 推断。

### 2026-12-17 16:40 批次：Debouncer 过期回调代际保护

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。开工先读取日志末尾、Git status/stat 与目标差异；确认 11:40 `engine?.releaseMemory()` 回滚及交接已落盘，无需重复。日志此前最新追加项是 16:20 `KeyboardSessionHabitBuffer` 核对；其后有一条无标题格式交接，记载同一目标只读核对。本批保留全部既有 tracked/untracked 文件，不委派、不终止进程、不提交、推送、发布或部署。
- 精确路径与根因证据：仅修改 `D:\Lingxi\Shared\Debouncer.swift`。`Debouncer.schedule` 取消旧 `DispatchWorkItem` 并覆盖共享 `pendingAction`，但若旧 work item 已被队列取出/开始执行，取消无法保证其闭包不运行；原闭包调用无代际条件的 `executePending()`，可能取走后续 schedule 设置的新 action 并立即执行，造成高频 UI 通知等操作提前触发。直接调用证据：`Keyboard/UI/TopToolbarView.swift` 的 `transientNoticeDebouncer.schedule` 使用此调度器延迟隐藏提示。
- 完成：新增锁保护的 `generation`；每次 schedule 捕获本代值，延迟回调仅在代际匹配时执行；cancel 与执行均使旧代失效。手动 `flushNow()` 仍同步执行当前待处理闭包。最多一个生产文件，未改测试或其他既有差异。
- 检查：读取最终目标 diff；`git diff --check` 退出 0（仅有工作树既有 CRLF 转换提示）；从 `D:\Lingxi` 执行 `python -X utf8 -B Tools/verify_swift_integrity.py` 退出 0（263 files / 3 Xcode targets / 0 conflicts / 0 unresolved members）；`python -X utf8 -B Tools/ci_guardrails.py` 退出 0（0 warnings）。
- 未验证/下一步：未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收，静态检查不代表编译或运行时验证。下一隔离批次先读取本条、status/stat 与目标 diff；可为 Debouncer 的旧代回调、flush/cancel 生命周期补窄回归，但不得运行 XCTest，除非用户明确授权。Bigram/合词边界隔离测试仍未完成，不计为通过。历史 Vault 镜像级联删除仍须可靠关联 ID，禁止按标题/source 推断。
### 2026-12-17 16:52 批次：Debouncer 代际保护复核与收尾

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先读取日志末尾、`git status --short`、`git diff --stat` 与目标差异；确认 16:40 已落盘的 `D:\Lingxi\Shared\Debouncer.swift` 普通 `Debouncer` 代际保护仍在，未重复修改。工作区其余既有 tracked/untracked 文件全部保留。
- 根因证据与处理：直接调用链确认 `Keyboard/UI/TopToolbarView.swift` 的 `transientNoticeDebouncer` 使用普通 `Debouncer`；其 `DispatchWorkItem` 取消后仍可能已出队，旧回调原先无代际判断，会读取并执行新 `pendingAction`。当前差异在 `Shared/Debouncer.swift` 为 `generation`、schedule 捕获代际、cancel 使旧代际失效及执行前校验。本批曾只读评估同文件 `MainActorDebouncer`，确认其任务恢复与冲刷均在同一 `@MainActor` 上，未形成可证实的同类交错根因；新增试改已撤回。
- 完成/未完成：完成既有普通 `Debouncer` 修复的调用链复核与最终差异复核；本批未新增生产文件、未改测试。Bigram/合并词跨非汉字边界的回归隔离仍未完成，不计为通过；Vault 历史镜像级联删除仍只允许可靠关联 ID。
- 检查：`git diff --check` 退出 0；`python -X utf8 -B Tools/verify_swift_integrity.py` 退出 0（263 files / 3 Xcode targets / 0 conflicts / 0 unresolved members）；`python -X utf8 -B Tools/ci_guardrails.py` 退出 0（0 warnings）。最终目标 diff 已读取。
- 未验证项与下一步：未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；静态检查不等于编译和宿主运行时验证。下一批先读取本条、Git status/stat 与目标 diff；若继续输入链路优化，优先只读评估 `MainActorDebouncer` 的生命周期覆盖或另一个干净目标，并在有可证实根因时最多修改一个生产文件。
### 2026-12-17 17:20 批次：自定义词库热路径有界核对（只读）

- 作者及唯一交接写入者：supervisor，本批隔离会话。先核对日志末尾、Git status/stat 和目标差异；确认 16:40 Debouncer 代际修复及 16:52 复核交接均已落盘，无需重复修复。保留全部现有 tracked/untracked 文件，未委派、未终止进程、未提交、推送、发布或部署。
- 精确目标与证据：`D:\Lingxi\Shared\CustomWordStore.swift` 状态干净、目标 diff 为空。有限阅读发现 `match(rawInput:)` 经 10 秒内存缓存用于 `Keyboard/Engine/SmartCandidateHelper.swift`、`Keyboard/KeyboardViewController+ChromeAndEditing.swift` 及 `Keyboard/KeyboardViewController+InputAndCandidates.swift`；词库管理的 `add/delete/importTSV` 强制重新载入，写入后刷新缓存。并发读写存在需要特定交错才会出现的缓存时序可能，但本批没有运行证据证明其可达或造成用户可见错误，因此不据此修改生产代码。
- 完成/检查/未验证：完成最新交接回收、单一干净目标和直接调用链的有界只读核对；未改源码或测试。未运行 `git diff --check`、两个 Python 静态脚本、XCTest、Swift/Xcode 编译、模拟器或设备验收；不宣称通过。既有多文件工作区改动均保留。
- 精确下一步：后续批次先读本条、Git status/stat 与目标 diff。若继续查自定义词库，先用只读方式确认并发读写交错是否能由真实调用线程触发，再决定是否有具体修复；在证据不足时保持现状。此前 Bigram/合词跨非汉字边界的隔离回归仍未完成，不得计为通过；Vault 历史镜像删除仍须可靠关联 ID，禁止按标题/source 猜测。

### 2026-12-17 17:40 批次：MainActorDebouncer 生命周期有界核对（只读）

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先读取日志末尾、`git status --short`、`git diff --stat` 与当前目标 diff；确认 16:40 `Debouncer.swift` 代际保护、16:52 复核及 17:20 自定义词库只读交接均已落盘。保留全部既有 tracked/untracked 文件，未委派、未终止进程、未提交、推送、发布或部署。
- 精确路径与根因核对：读取 `D:\Lingxi\Shared\Debouncer.swift`。`MainActorDebouncer` 的 `schedule` 取消旧 `Task` 并覆盖 `pendingAction`，任务恢复后在同一 `@MainActor` 上检查 `Task.isCancelled` 再调用 `flushNow()`；`flushNow()`、`cancel()` 与 `deinit` 也都在同一 actor 上操作任务和待执行闭包。`rg` 仅找到 `Tests/DebouncerTests.swift` 对该类型的测试引用，未找到生产调用点或可证明的生命周期交错缺陷。本批未修改生产源码或测试。
- 完成/未完成：完成最新状态回收、普通 Debouncer 修复落盘核对、`MainActorDebouncer` 实现与有限调用搜索；未发现新的可证实日常输入、布局或个性化问题。Bigram/合词跨非汉字边界的隔离回归仍未完成，不计为通过；历史 Vault 镜像级联删除仍只允许可靠关联 ID。
- 检查与未验证：本批无源码变化，未运行 `git diff --check`、`python -X utf8 -B Tools/verify_swift_integrity.py` 或 `python -X utf8 -B Tools/ci_guardrails.py`，不声称通过；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。交接追加后执行了 `git diff --check -- docs/superpowers/plans/2026-12-14-night-shift-log.md`，退出码 0。
- 精确下一步：下一隔离批次先读取本条、Git status/stat 与目标 diff。若继续输入链路优化，选择一个此前未审查的干净目标，仅在直接调用链能证明可复现根因时最多修改一个生产文件；源码变化后读最终 diff 并运行三项规定静态检查。

### 2026-12-17 18:00 批次：自定义词库缓存与编码归一化有界核对（只读）

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先读取日志末尾、Git status/stat 与目标差异；确认 16:40 Debouncer 代际保护、16:52 复核、17:20 自定义词库核对及 17:40 MainActorDebouncer 核对均已落盘。保留全部既有 tracked/untracked 文件；未委派、未终止进程、未提交、推送、发布或部署。
- 精确路径与根因证据：D:\Lingxi\Shared\CustomWordStore.swift 目标 diff 为空。load() 的共享内存读写由 cacheLock 保护，磁盘读取在锁外；save() 成功后刷新内存缓存，add/delete/importTSV 先强制载入再保存。此次未确认真实线程能触发此前记录的缓存交错，不据此声称并发正确或存在可达缺陷。match(rawInput:) 对输入转小写并移除撇号，compactCode 对词条另移除空格；直接调用点为 Keyboard/Engine/SmartCandidateHelper.swift、Keyboard/KeyboardViewController+ChromeAndEditing.swift 与 Keyboard/KeyboardViewController+InputAndCandidates.swift。未证明带空格输入在实际链路可达，保持源码现状。
- 完成/未完成：完成状态回收、目标最终空 diff 与直接调用链有界核对；本批未改生产源码或测试。Bigram/合词跨非汉字边界的隔离回归仍未完成，不计为通过；历史 Vault 镜像级联删除仍只允许可靠关联 ID，禁止按标题/source 推断。
- 检查及交接修复：首次 PowerShell 管道追加将中文替换为问号，已由本批作者精确替换本尾段，未覆盖整份日志。首次日志 git diff --check 退出 0；修复后再次检查并读回。无源码变化，未运行 Tools/verify_swift_integrity.py 或 Tools/ci_guardrails.py；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收，静态阅读不等于运行时验证。
- 精确下一步：下批先读本条、Git status/stat 与目标 diff。若继续 CustomWordStore，仅沿真实输入构造核对 rawInput 是否可能含空格，以及并发调用线程；在无可复现根因时保持现状，避免再次重复同一范围核对。有源码变化才最多改一个生产文件，读最终 diff 并执行三项规定静态检查。

### 2026-12-17 18:20 批次：候选栏滚动锚点落盘核对（只读）

- 作者及唯一交接写入者：supervisor，本批隔离会话。按要求回收日志尾部、`git status --short`、`git diff --stat` 及目标差异；确认最新 18:00 交接和 11:40 `engine?.releaseMemory()` 回滚均已记录。工作区有多文件既存改动及未跟踪文件，均保留；本批未委派、未终止进程、未提交、推送、发布或部署。
- 精确路径与证据：只读核对 `Keyboard/UI/CandidateBarView.swift`、未跟踪的 `Keyboard/Engine/CandidateScrollAnchor.swift` 与 `Tests/CandidateScrollAnchorTests.swift` 状态。现存差异已实现候选横向滚动锚点捕获/恢复、候选或展开代际变化时复位，并以候选身份和原索引回退计算偏移。调用链核实 `Keyboard/UI/TopToolbarView.swift:942-947` 将 `candidateGeneration` 传入 `updateCandidates`；代际在 `Keyboard/KeyboardViewController+InputAndCandidates.swift:440,509,1087` 等输入状态转换处递增。现存实现和对应测试均已落盘，本批未修改这些文件或重复修复；有限核对未发现另一个可证实的新根因。
- 完成/未完成：完成状态回收、现存候选栏差异与 generation 调用链核对及本批交接。无本批源码变化。未完成项仍包括 Bigram/合词跨非汉字边界的隔离回归，不能计为通过。
- 检查与未验证：本批只读，没有运行 `git diff --check` 或两个 Python 静态脚本；不声称其通过。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。候选滚动锚点测试文件虽存在，未执行。
- 精确下一步：下批先读取本条、Git status/stat 与目标 diff。候选锚点若继续处理，应先核对候选减少/空列表、重排后身份回退及窄屏滚动边界的既有断言；不得运行 XCTest，除非另获明确授权。仅有新可复现根因且确认单文件作者边界后才修改，源码变化后读最终 diff 并执行规定三项静态检查。历史 Vault 镜像删除仍须可靠关联 ID，禁止按标题/source 推断。
### 2026-12-17 18:40 批次：长按备选字符弹层坐标与宽度有界核对（只读）

- 作者及唯一交接写入者：supervisor，本批隔离会话。先核对日志尾部、Git status/stat 和 diff；确认上一批 18:20 候选滚动锚点核对已交接，且后续日志已记载 11:40 移除 `engine?.releaseMemory()` 的回滚。不重做已有工作。既有 tracked/untracked 文件全部保留；未委派、未杀进程、未提交/推送/发布/部署。
- 精确目标与根因证据：仅查看干净文件 `Keyboard/UI/KeyPopupView.swift` 及调用方 `Keyboard/UI/KeyboardCanvasView.swift`。`scheduleLongPress` 对字符和标点按键先执行 `keysContainer.convert(key.rect, to: self)`，再以 `self.bounds` 调用 `showAlternatives`；弹层偏移及 `updateSelection(atHostPoint:)` 使用同一宿主坐标/布局宽度。静态路径未证明候选项数量或有效 host 宽度会触发负尺寸、越界或错误索引；没有可证实根因，不修改生产代码或测试。过程中一次文件搜索使用了不存在的 `Keyboard/Models` 路径并失败；随后以 `rg` 定位真实模型定义在 `Keyboard/UI/KeyboardCanvasView.swift`，未把失败搜索当作检查通过。
- 完成/未完成：完成本批状态回收、单目标实现及长按调用链的有限只读核对；本批无源码变化。未完成候选列表构建处可能的最大备选数及超窄 host 宽度有效范围核对，不计为通过。
- 检查与未验证：本批没有源码变化，未运行 `git diff --check` 或 Python 静态脚本；不声称通过。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。未改变其他作者的既存文件。
- 精确下一步：下批先读本条、最新 status/stat 与目标差异；仅对 `Keyboard/UI/KeyboardCanvasView.swift` 中字符/标点 alternatives 的构造位置（约 390-600 行）做有界只读核对，统计实际上界并确认键盘最窄宿主宽度；若不能证明输入导致几何错误则保持现状。源码变化时最多改一个生产文件，读取最终 diff 并运行规定三项静态检查。
### 2026-12-17 19:00 批次：长按备选字符与 400pt 窄屏几何核对（只读）

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先读取日志末尾、`git status --short`、`git diff --stat` 与当前差异；确认 18:40 交接已落盘，保留全部既有 tracked/untracked 文件，未委派、未终止进程、未提交、推送、发布或部署。
- 精确路径与根因证据：按上一批指定范围核对 `D:\Lingxi\Keyboard\UI\KeyboardCanvasView.swift`、`Keyboard/UI/KeyPopupView.swift`、`Shared/KeyboardSwipeCommand.swift` 与 `Shared/KeyboardHandednessLayout.swift`。QWERTY alternatives 数据上界为 4 项；`KeyPopupView.showAlternatives` 使用每项 35pt、4pt 间距并以 `min(hostBounds.width - 12, ...)` 限宽，400pt 单手布局时网格宽为 344pt，`r1Unit` 约 28.75pt，弹层仍以整个宿主宽度计算并由锚点夹紧。`updateSelection` 对实际 stack 宽度及 alternatives 数量做下界和索引夹紧。未发现可证实的负尺寸、越界、错误索引或窄屏 alternatives 构造根因，未修改生产源码或测试。
- 完成/未完成：完成指定 alternatives 构造、长按调用链、弹层尺寸与 400pt 阈值几何的有界只读核对；本批无源码变化。候选栏边界回归、Bigram/合词跨非汉字边界隔离回归仍未完成，不计为通过；历史 Vault 镜像级联删除仍只允许可靠关联 ID，禁止按标题/source 推断。
- 检查与未验证：本批无源码变化，未运行 `python -X utf8 -B Tools/verify_swift_integrity.py`、`python -X utf8 -B Tools/ci_guardrails.py` 或 XCTest；未运行 Swift/Xcode 编译、模拟器或设备验收，不宣称静态阅读等同运行时验证。交接追加后执行 `git diff --check -- docs/superpowers/plans/2026-12-14-night-shift-log.md` 并读回本条。
- 精确下一步：下一隔离批次先读取本条、Git status/stat 与目标 diff；仅在出现新的可复现输入链路、布局或个性化根因时修改，最多一个生产文件并执行规定三项静态检查。若继续候选弹层，优先只读核对实际宿主 bounds 与横向滚动边界的组合，不重复本批范围。
### 2026-12-17 19:20 批次：候选栏滚动恢复边界有界核对（只读）

- 作者及唯一交接写入者：supervisor，本批隔离会话。先回收日志末尾、`git status --short`、`git diff --stat` 和工作区差异；确认最新交接为 19:00，且已记录 11:40 `engine?.releaseMemory()` 回滚。保留所有既有 tracked/untracked 文件；未委派、未终止进程、未提交、推送、发布或部署。
- 精确目标与根因证据：只读查看 `Keyboard/UI/CandidateBarView.swift`、`Keyboard/Engine/CandidateScrollAnchor.swift` 及 `Keyboard/KeyboardViewController+ChromeAndEditing.swift` 的传参。已有工作区差异给 `updateCandidates` 传入 `candidateGeneration`，同一代异步候选更新捕获可见候选身份和相对偏移；布局后以当前可见按钮帧恢复，并由 `restoredOffset` 将结果夹在 `0...max(0, contentWidth - viewportWidth)`。候选栏 `contentSize` 至少为 viewport 宽，按钮宽度不超过可用滚动区。有限静态核对未证实滚动偏移越界、候选减少导致非法索引或布局宽度异常；未改源码或测试。此结论仅限所读路径，未证明运行时行为。
- 完成/未完成：完成指定候选栏滚动恢复及当前宿主视图调用参数的有界只读核对。本批无源码变化。候选锚点测试对空列表、候选减少、重排身份回退与滚动极限的断言覆盖尚未核实，不计为通过；此前 Bigram/合词跨非汉字边界回归也仍未完成。
- 检查与未验证：本批未改源码，不运行 `git diff --check` 或两个 Python 源码脚本，亦不声称通过；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。交接追加后执行日志 `git diff --check` 并读回本条。
- 精确下一步：下批先读取本条、Git status/stat 与目标 diff；只读核对 `Tests/CandidateScrollAnchorTests.swift` 对空列表、候选减少、重排回退及最大滚动偏移的断言。若断言覆盖不足，记录具体缺口；不得运行 XCTest，除非用户明确授权。只有确认新可复现根因且作者边界清楚时才最多改一个生产文件，并执行规定三项静态检查。

### 2026-12-17 19:40 批次：时限内状态回收与最终差异收尾（只读）

- 作者及唯一交接写入者：supervisor，本批隔离会话。先读取日志末尾、git status --short 和 git diff --stat；最新交接为 19:20，11:40 engine?.releaseMemory() 回滚及交接已有后续记录，不重复改动。首次回收命令本机时间为 19:43:25，已进入本次 19:40 调度的三分钟收尾窗口，不启动新调查、源码改动或委派。
- 精确路径及证据：收尾读取 D:/Lingxi/Keyboard/KeyboardViewController.swift 和 D:/Lingxi/Keyboard/UI/CandidateBarView.swift 的现有最终 diff；候选展开查询策略及候选滚动锚点实现仍在工作树。控制器 releaseMemory() 当前命中第 587、597、738 行。本批未确认新根因，未改生产源码或测试，保留全部既有 tracked/untracked 文件；未终止进程、未提交、推送、发布或部署。
- 完成/未完成：完成日志/Git 状态回收、现有目标最终差异阅读及空白检查。19:20 指定的 Tests/CandidateScrollAnchorTests.swift 对空列表、候选减少、重排身份回退及最大滚动偏移的断言覆盖核对，本批未开始，不计为通过；Bigram/合词跨非汉字边界隔离回归仍未完成。
- 检查及未验证：追加前全工作树 git diff --check 退出 0，仅既有 CRLF 转换警告。首次 edit 因日志换行格式不匹配失败且未写入，改用本批作者显式 UTF-8 追加并读回，追加后检查退出码见命令输出。无源码变化，未运行 python -X utf8 -B Tools/verify_swift_integrity.py 或 python -X utf8 -B Tools/ci_guardrails.py，不声称通过；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。静态状态不代表构建或运行时验证。
- 精确下一步：下一全新隔离批次先恢复本条、Git status/stat 与目标 diff；仅只读核对 Tests/CandidateScrollAnchorTests.swift 上述四类断言，对照 Keyboard/Engine/CandidateScrollAnchor.swift 标明具体覆盖或缺口，不再重复候选栏调用链调查。历史 Vault 镜像级联删除仍须可靠关联 ID，禁止按标题/source 推断。

### 2026-12-17 20:00 批次：候选滚动锚点测试边界断言核对（只读）

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先读取日志末尾、`git status --short`、`git diff --stat` 与当前工作区差异；确认上一批 19:40 交接已落盘，且 11:40 `engine?.releaseMemory()` 回滚已有后续记录。保留全部既有 tracked/untracked 文件；未委派、未终止进程、未提交、推送、发布或部署。
- 精确路径与根因证据：只读核对 `D:\Lingxi\Tests\CandidateScrollAnchorTests.swift` 与 `D:\Lingxi\Keyboard\Engine\CandidateScrollAnchor.swift`。已有测试 `testRestoresOffsetAroundSameCandidateAfterWidthsChange` 覆盖同一候选在宽度变化后的相对偏移恢复；`testUsesNearestIndexWhenAnchorCandidateDisappears` 覆盖锚点候选消失后的索引回退；`testReturnsZeroForNewGenerationWithoutAnAnchor` 覆盖无锚点时归零。实现中的 `restoredOffset` 已将结果夹在 `0...max(0, contentWidth - viewportWidth)`，但当前测试未断言该上界。当前测试还未覆盖空候选/空帧输入、候选重排后按 `CandidateScrollIdentity` 定位，以及最大偏移夹紧结果；这是测试覆盖缺口，不足以证明新的生产根因，未修改生产源码或测试。
- 完成/未完成：完成指定测试与实现的有界只读核对；本批无源码变化。候选锚点的空列表、候选重排身份定位、最大滚动偏移断言尚未补充，Bigram/合词跨非汉字边界隔离回归仍未完成，均不计为通过。
- 检查与未验证：本批未运行 XCTest；未运行 Swift/Xcode 编译、模拟器或设备验收。无源码变化，未运行两个 Python 静态脚本；交接追加后执行 `git diff --check -- docs/superpowers/plans/2026-12-14-night-shift-log.md` 并读回本条。静态阅读和现有断言不等于运行时验证。
- 精确下一步：下一全新隔离批次先恢复本条、Git status/stat 与目标 diff；仅只读复核是否仍由同一作者边界允许补充 `Tests/CandidateScrollAnchorTests.swift` 的三类断言，优先验证空输入、重排身份定位和最大偏移夹紧。未经用户明确授权不得运行 XCTest；若新增测试，注明未运行。历史 Vault 镜像级联删除仍须可靠关联 ID，禁止按标题/source 推断。

### 2026-12-17 20:40 批次：候选滚动锚点测试补充（未运行）

- 作者及唯一交接写入者：supervisor，本批隔离会话。先读取日志末尾、`git status --short`、`git diff --stat` 与已有目标差异；确认 20:00 交接已落盘，11:40 `engine?.releaseMemory()` 回滚也已有后续记录。保留所有既有 tracked/untracked 文件；未委派、未终止进程、未提交、推送、发布或部署。
- 精确路径与根因证据：本批唯一代码修改为 `Tests/CandidateScrollAnchorTests.swift`。对照 `Keyboard/Engine/CandidateScrollAnchor.swift`，`capture` 在空候选/帧时返回 nil；恢复时身份匹配优先于旧索引回退，最终偏移夹于 `0...max(0, contentWidth - viewportWidth)`。此前测试未断言这三类边界；新增空输入归零、候选重排后按身份恢复及最大滚动偏移夹紧测试。未改生产实现，也未覆盖其他作者文件。
- 完成/未完成：完成指定测试覆盖缺口补充；未完成 Bigram/合词跨非汉字边界隔离回归及候选锚点运行时验证，不计为通过。
- 检查与未验证：最终读取新增测试文件。`git diff --check` 退出 0；`python -X utf8 -B Tools/verify_swift_integrity.py` 退出 0（263 files、3 targets、0 conflicts、0 unresolved members）；`python -X utf8 -B Tools/ci_guardrails.py` 退出 0（0 warnings）。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；静态检查不等同编译或运行时验证。
- 精确下一步：下一全新隔离批次先读取本条、Git status/stat 与目标 diff。若需验证新增断言，须待用户明确授权后再运行 XCTest；否则只读核对新覆盖与现有实现，不重做本批修改。历史 Vault 镜像级联删除仍仅允许可靠关联 ID，禁止按标题/source 推断。
### 2026-12-17 21:01 批次：候选滚动锚点回归断言复核与缺口交接

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先读取 20:40 交接、`git status --short`、`git diff --stat` 与目标文件；确认候选滚动锚点新增测试已落盘，11:40 `engine?.releaseMemory()` 回滚及后续交接均已记录。保留全部既有 tracked/untracked 文件；未委派、未终止进程、未提交、推送、发布或部署。
- 精确路径与根因证据：复核 `Keyboard/Engine/CandidateScrollAnchor.swift` 与 `Tests/CandidateScrollAnchorTests.swift`。实现的 `capture` 对空候选或帧数量不匹配返回 nil，恢复时优先按 `CandidateScrollIdentity` 找到重排后的候选，最后按旧索引回退，并将偏移夹在 `0...max(0, contentWidth - viewportWidth)`。新增测试已覆盖空输入归零、候选重排后身份定位、最大滚动偏移夹紧；这些断言与实现逐项对应。另发现既有 `testUsesNearestIndexWhenAnchorCandidateDisappears` 的更新列表仍含原锚点候选“丙”，因此实际验证的是身份匹配而非“锚点消失后的索引回退”，该测试命名与断言语义存在覆盖缺口。
- 完成/未完成：完成新增三类边界断言的静态对应核对；本批未修改生产源码或测试。未完成的是修正上述旧测试夹具，使原锚点候选确实消失后再验证索引回退；该缺口不计为通过。Bigram/合词跨非汉字边界的隔离回归仍未完成，历史 Vault 镜像级联删除仍只允许可靠关联 ID，禁止按标题或 source 猜测。
- 检查与未验证：复核目标文件并执行 `git diff --check -- Keyboard/Engine/CandidateScrollAnchor.swift Tests/CandidateScrollAnchorTests.swift docs/superpowers/plans/2026-12-14-night-shift-log.md`，退出码 0，仅有既有日志 CRLF 转换警告。无源码变化，未运行 `python -X utf8 -B Tools/verify_swift_integrity.py` 或 `python -X utf8 -B Tools/ci_guardrails.py`；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。静态核对不等于编译或运行时验证。
- 精确下一步：下一全新隔离批次先读取本条、Git status/stat 与目标 diff；仅修正 `Tests/CandidateScrollAnchorTests.swift` 中“锚点候选消失”夹具，让更新数组移除原锚点并保留可验证的索引回退，再读最终 diff 并按源码/测试变化要求执行 `git diff --check`、`python -X utf8 -B Tools/verify_swift_integrity.py`、`python -X utf8 -B Tools/ci_guardrails.py`。未经用户明确授权不得运行 XCTest、编译、模拟器或设备验收。
### 2026-12-17 21:40 批次：候选锚点回退夹具复核与收尾

- 作者及唯一交接写入者：supervisor，本批隔离会话。先回收日志末尾、git status --short、git diff --stat 与目标差异；确认 21:01 交接和需核对测试为未跟踪文件，Git diff 不展示其正文。保留所有既有 tracked/untracked 文件；未委派、未终止进程、未提交、推送、发布或部署。
- 精确路径与根因证据：只读查看 D:\Lingxi\Tests\CandidateScrollAnchorTests.swift 与 D:\Lingxi\Keyboard\Engine\CandidateScrollAnchor.swift。当前 testUsesNearestIndexWhenAnchorCandidateDisappears 的 updated 列表已为 [甲,乙]，不含锚点候选丙；offset=100 由帧命中旧索引2，身份不匹配后实现回退至新列表末索引1，坐标为 52+2=54，对应断言。故 21:01 记录的夹具缺口在本批当前工作树已不再存在，未重复修改测试或其他作者文件。仅据当前落盘文件判断，不声称本批完成了该改动。
- 完成/未完成：完成状态回收、当前测试夹具与实现的静态逐项核对；本批无源码/测试变化。Bigram/合词跨非汉字边界隔离回归仍未完成，不计为通过；历史 Vault 镜像级联删除只允许可靠关联 ID。
- 检查与未验证：追加后执行 git diff --check 并读回；无源码变化，未运行两个 Python 静态脚本、XCTest、Swift/Xcode 编译、模拟器或设备验收。候选回退测试仍未经运行；静态核对不等于运行时验证。保留既有工作区全部变化。
- 精确下一步：下批先读取本条、status/stat 和目标文件现状；若夹具仍移除了丙且断言仍为54，不重复修改，未经明确授权不得运行 XCTest。历史 Vault 删除规则同上。

### 2026-12-17 22:23 批次：候选锚点回退测试当前状态复核与收尾

- 作者及唯一交接写入者：supervisor，本批全新隔离会话。先读取上一条交接、git status --short、git diff --stat 与目标文件；确认 21:40 已记录候选锚点夹具修正已落盘。本批保留全部既有 tracked/untracked 文件，未委派、未终止进程、未提交、推送、发布或部署。
- 精确路径与根因证据：复读 `D:\Lingxi\Tests\CandidateScrollAnchorTests.swift` 与 `D:\Lingxi\Keyboard\Engine\CandidateScrollAnchor.swift`。`testUsesNearestIndexWhenAnchorCandidateDisappears` 的更新列表为 `[甲,乙]`，已移除原锚点候选 `丙`；捕获锚点索引 2 后，身份匹配失败，策略回退到新列表末索引 1，帧坐标 52 加偏移 2 得到 54，与断言一致。空输入、候选身份重排和最大偏移夹紧的新增断言也仍在当前文件中。本批未修改源码或测试。
- 完成/未完成：完成上一批缺口的当前落盘复核并收尾；未完成候选锚点 XCTest/编译/运行时验证，Bigram/合词跨非汉字边界隔离回归仍未完成，均不计为通过。
- 检查与未验证：本批执行全工作树 git diff --check，退出码 0；输出仅包含既有 CRLF 转换警告（如有）。因本批无源码变化，未重复执行 Tools/verify_swift_integrity.py 与 Tools/ci_guardrails.py。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；静态核对不等于运行时验证。
- 精确下一步：后续批次先读取本条、Git status/stat 与目标差异；不得重复修改已落盘的候选锚点夹具。若无新的可证实输入链路、布局或个性化根因，保持现状。历史 Vault 镜像级联删除仍须可靠关联 ID，禁止按标题或 source 猜测。
### 2026-12-17 22:40 批次：候选锚点夹具落盘复核与只读收尾

- 作者与交接：supervisor；本批独立隔离会话。按要求先读取日志末尾、`git status --short`、`git diff --stat` 与候选锚点目标文件；保留全部既有 tracked/untracked 改动，未委派、未停止进程、未提交、未推送、未发布或部署。
- 精确路径与根因证据：`D:\Lingxi\Tests\CandidateScrollAnchorTests.swift` 的 `testUsesNearestIndexWhenAnchorCandidateDisappears` 当前更新列表为 `[甲, 乙]`，已移除原锚点候选丙；捕获锚点索引 2 后身份匹配失败，`D:\Lingxi\Keyboard\Engine\CandidateScrollAnchor.swift` 按 `min(max(anchor.index, 0), candidates.count - 1)` 回退到新列表末索引 1，坐标为 52 + 2 = 54。空候选、身份重排和最大偏移夹紧断言也均已落盘。
- 完成/未完成：完成本批对上一批缺口的当前文件复核；没有源码或测试改动。候选锚点夹具缺口不再存在，未重复修改。Bigram/合并词跨非汉字边界回归仍未完成，不能计为通过。
- 检查结果：本批仅追加交接日志；随后执行全工作树 `git diff --check`，记录真实退出结果。因无源码变化，未重复运行 `python -X utf8 -B Tools/verify_swift_integrity.py` 或 `python -X utf8 -B Tools/ci_guardrails.py`。
- 未验证项：按用户约束未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；静态复核不等于运行时验证。
- 下一步：先读取本条交接、Git 状态/stat 与目标文件；不得重复候选锚点夹具。仅在发现新的可复现输入链路、布局/UI 或个性化根因时选择一个极小目标，否则继续只读记录；Bigram/合并词边界仍需独立、可隔离的证据。


### 2026-12-17 23:20 批次：候选锚点既有修复核对与自定义编码词只读审查

- 作者及唯一交接写入者：supervisor，本批独立隔离会话。先读取日志末尾、`git status --short`、`git diff --stat` 与目标文件；确认候选锚点回退夹具及空输入、身份重排、最大偏移夹紧断言均已落盘，11:40 `engine?.releaseMemory()` 回滚和后续交接已有记录。保留全部既有 tracked/untracked 文件；未委派、未终止进程、未提交、推送、发布或部署。
- 精确路径与根因证据：复读 `D:\Lingxi\Keyboard\Engine\CandidateScrollAnchor.swift` 与 `D:\Lingxi\Tests\CandidateScrollAnchorTests.swift`。`testUsesNearestIndexWhenAnchorCandidateDisappears` 当前更新列表为 `[甲,乙]`，原锚点候选丙确已移除；捕获旧索引 2 后身份匹配失败，实现回退到新列表末索引 1，52 + 2 = 54，与断言一致，故不再修改。另只读检查 `D:\Lingxi\Shared\CustomWordStore.swift`，其 `load`/`save` 缓存与 App Group 持久化、`add`/`delete`、TSV 导入导出和 `match` 均已有直接调用链；通过 `git grep` 核对到 `App/ViewModels/AppState.swift`、`Keyboard/Engine/SmartCandidateHelper.swift`、`Keyboard/KeyboardViewController+InputAndCandidates.swift`、同步/配置桥接及既有 `Tests/LingxiTests.swift` 测试入口。本批有限静态核对未证实新的输入链路或个性化缺陷，不据猜测修改生产或测试文件。
- 完成/未完成：完成状态回收、既有候选锚点修复复核及一个新的个性化存储目标只读审查；本批无生产源码或测试变化。未完成候选锚点 XCTest/编译/运行时验证及 Bigram/合词跨非汉字边界隔离回归，均不计为通过。历史 Vault 镜像级联删除仍只允许可靠关联 ID，禁止按标题或 source 猜测。
- 检查结果与未验证项：首次经 PowerShell stdin 追加中文时发生编码损坏，仅本批新追加段受影响；随后保留原日志前缀，移除该损坏段并以显式 UTF-8 文件追加、读回核对。修复后全工作树 `git diff --check` 的真实退出结果记录于交接完成命令输出。因无源码变化，未运行 `python -X utf8 -B Tools/verify_swift_integrity.py` 或 `python -X utf8 -B Tools/ci_guardrails.py`，不声称其通过。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；静态复核不等于运行时验证。
- 精确下一步：下一隔离批次先读取本条、Git status/stat 与目标差异，不重复候选锚点夹具或新增断言。仅在调用链中取得可复现根因证据时选择一个极小目标，最多修改一个生产文件并运行三项规定静态检查；否则继续只读记录。Bigram/合词边界仍需能排除 `ContextualReranker` 影响的独立证据。
### 2026-12-17 23:40 批次：候选锚点边界断言落盘复核（只读）

- 作者与唯一交接写入者：supervisor，本批独立会话。先读取日志末尾、`git status --short`、`git diff --stat` 与目标差异；确认 23:20 交接已落盘。目标测试和实现均为既存未跟踪文件，完整保留所有 tracked/untracked 工作；未委派、未终止进程、未提交、推送、发布或部署。
- 精确路径与根因证据：`D:\Lingxi\Tests\CandidateScrollAnchorTests.swift` 中 `testUsesNearestIndexWhenAnchorCandidateDisappears` 的更新候选为 `[甲,乙]`，确已移除锚点候选丙；旧锚点索引 2、偏移 2 在身份不匹配后回退到新末索引 1 的帧 x=52，得到 54，与断言一致。空候选归零、身份重排定位及最大滚动偏移夹紧断言也在当前文件中，并分别对应 `D:\Lingxi\Keyboard\Engine\CandidateScrollAnchor.swift` 的空值保护、身份优先定位和 `0...maximum` 夹紧。无新生产缺陷证据，未改源码/测试。
- 完成/未完成：完成本批状态回收及候选锚点修正的当前落盘核对；无源码变化。Bigram/合词跨非汉字边界隔离回归和候选锚点运行时验证仍未完成，不计为通过。
- 检查结果与未验证项：以 UTF-8 追加并读回本段。源码无变化；日志 `git diff --check -- docs/superpowers/plans/2026-12-14-night-shift-log.md` 退出 0（仅既有 CRLF 转换警告），未运行两个 Python 静态脚本；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。静态文件核对不等于测试或运行时验证。
- 下一步：后续批次先读取本条、工作区状态与目标差异；不得重复候选锚点夹具修正。只在输入链路、布局/UI 或个性化范围内发现可复现根因时改一个生产文件并运行规定静态检查，否则只读记录。历史 Vault 镜像删除仍只允许可靠关联 ID，禁止按标题或 source 推断。

### 2026-12-18 00:20 batch: candidate scroll anchor call-chain review (read-only)

- Author and sole handoff writer: supervisor, isolated batch. Read the previous log tail, git status --short, git diff --stat, and the candidate anchor targets first. Preserved all existing tracked and untracked changes; did not delegate, stop processes, commit, push, publish, or deploy.
- Exact paths and root-cause evidence: D:\Lingxi\Keyboard\Engine\CandidateScrollAnchor.swift, D:\Lingxi\Tests\CandidateScrollAnchorTests.swift, and D:\Lingxi\Keyboard\UI\CandidateBarView.swift. The anchor policy returns nil for empty or mismatched candidate/frame input, restores by CandidateScrollIdentity before falling back to the clamped prior index, and clamps to the maximum content offset. CandidateBarView.updateCandidates captures/restores only when candidateGeneration and expanded state remain the same; TopToolbarView.swift:942-946 passes candidateGeneration, while KeyboardViewController+InputAndCandidates.swift:506-510 advances it and KeyboardViewController+EventDispatch.swift:188-189 updates priority state. This chain provides no new reproducible input, layout/UI, or personalization defect.
- Completed/incomplete: completed current-state and direct-call-chain review; no production or test file changed. The existing candidate-anchor fixture remains correct: the disappeared-anchor case uses [甲,乙] after capturing 丙, so identity lookup fails and index fallback is exercised. Bigram/merged-word cross non-Han boundary isolation regression remains incomplete and is not counted as passed. Historical Vault cascade deletion still requires a reliable association ID; no title/source inference.
- Checks and unverified items: full worktree git diff --check exited 0; output contained only existing CRLF conversion warnings. Because there was no source change, python -X utf8 -B Tools/verify_swift_integrity.py and python -X utf8 -B Tools/ci_guardrails.py were not rerun. XCTest, Swift/Xcode compilation, simulator, and device acceptance were not run under the user constraint. Static review is not runtime validation.
- Next step: begin the next isolated batch by reading this handoff, status/stat, and target differences. Do not repeat the candidate-anchor fixture. Only change one production file when a new reproducible input-chain, layout/UI, or personalization root cause is evidenced; otherwise keep read-only and record the result.

### 2026-12-18 00:40 batch: Bigram/merged-word non-Han boundary call-chain review (read-only)

- Author and sole handoff writer: supervisor, isolated batch. Read the prior log tail, `git status --short`, `git diff --stat`, and the target differences first. Preserved every existing tracked and untracked file; did not delegate, stop processes, commit, push, publish, or deploy.
- Exact paths and root-cause evidence: `D:\Lingxi\Keyboard\Engine\PinyinEngine.swift`, `D:\Lingxi\Keyboard\Engine\ContextualReranker.swift`, `D:\Lingxi\Keyboard\Engine\IdlePredictionContext.swift`, `D:\Lingxi\Keyboard\KeyboardViewController+InputAndCandidates.swift`, and the existing engine/idle prediction tests. `contextBonusMap` now obtains system and personal Bigram keys through `trailingHanCharacters(from:maxLength:)`, which scans backward from the cursor and stops at the first non-basic-Han character; `mergedPairBonus` uses the same boundary-aware helper. `decodeSentenceBeam` consumes the already-built context map only for the first decoded word, while intra-query Bigram lookup uses decoded words rather than raw host text. The idle prediction path independently stops at non-Han input through `IdlePredictionContext.keys`. No new reproducible input-chain, layout/UI, or personalization root cause was evidenced.
- Completed/incomplete: completed the targeted static call-chain review; no production or test file changed. Bigram/merged-word cross non-Han boundary behavior is covered by the current implementation evidence but remains unverified at runtime because the scheduled constraints prohibit XCTest, Swift/Xcode compilation, simulator, and device acceptance. Historical Vault cascade deletion still requires a reliable association ID; title/source inference remains prohibited.
- Checks and unverified items: after the UTF-8 handoff append, full worktree `git diff --check` exited 0; output contained only existing CRLF conversion warnings. No source changed, so `python -X utf8 -B Tools/verify_swift_integrity.py` and `python -X utf8 -B Tools/ci_guardrails.py` were not rerun. XCTest, Swift/Xcode compilation, simulator, and device acceptance were not run. Static inspection is not runtime validation.
- Next step: start the next isolated batch by reading this handoff, current status/stat, and target differences. Do not repeat the boundary or candidate-anchor reviews. Only modify one production file when a new reproducible input-chain, layout/UI, or personalization root cause is evidenced; otherwise keep the batch read-only and record the result.
### 2026-12-18 01:00 批次：触控保护与剪贴板面板窄宽差异复核（只读）

- 作者及唯一交接写入者：supervisor，本批独立隔离会话。开头读取本日志末尾、`git status --short`、`git diff --stat` 与目标差异；确认 00:40 Bigram/合词跨非汉字边界调用链复核已交接。保留全部既有 tracked/untracked 文件；未委派、未终止进程、未提交、推送、发布或部署。
- 精确路径与根因证据：只读核对 `D:\Lingxi\Shared\TouchHitboxSafetyPolicy.swift`、`D:\Lingxi\Keyboard\UI\KeyboardCanvasView.swift`、`D:\Lingxi\Keyboard\UI\T9KeyboardCanvasView.swift` 及 `D:\Lingxi\Tests\TouchHitboxSafetyPolicyTests.swift`。`shouldAllowNearestFallback` 仅阻止 globe 键在其可见框外参加最近邻补全，26 键与 T9 调用点均传入对应 `rect.contains(point)`，测试已覆盖 protected/visible 与普通键三种结果；未发现新的输入或布局误触根因。另核对 `D:\Lingxi\Keyboard\UI\ClipboardPanelView.swift`：非合并模式按 `backButton.frame.minX - 6` 对读取、拼段、清未置顶三项同比缩放，合并模式提交按钮宽度为 `min(140, max(0, backButton.frame.minX - 68))`；在窄宽下不会产生负宽度，且按钮组不会越过返回按钮。未证明新 UI/个性化缺陷，因此未改生产源码或测试。
- 完成/未完成：完成本批触控策略调用链、测试对应关系及剪贴板面板窄宽几何的有界只读复核；本批无源码或测试变化。Bigram/合词跨非汉字边界与候选锚点仍未做 XCTest、编译或运行时验证，不计为运行通过；历史 Vault 镜像级联删除仍只允许可靠关联 ID，禁止按标题或 source 推断。
- 检查结果与未验证项：本批无源码变化，未运行 `python -X utf8 -B Tools/verify_swift_integrity.py` 或 `python -X utf8 -B Tools/ci_guardrails.py`。追加交接后执行全工作树 `git diff --check`，记录真实退出结果并读回本条。按约束未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；静态核对不等于运行时验证。既有工作区差异与未跟踪文件均未改变。
- 精确下一步：下一批先读取本条、最新 Git 状态/stat 与目标差异；不得重复本批触控策略或剪贴板窄宽核对。仅在发现新的可复现输入链路、布局/UI 或个性化根因时，最多修改一个生产文件并执行规定三项静态检查；否则继续只读记录。历史 Vault 删除规则不变。
### 2026-12-18 01:20 批次：助手记忆缓存失效与刷新链路复核（只读）

- 作者及唯一交接写入者：supervisor，本批单作者。开头读取日志末尾、`git status --short`、`git diff --stat` 与当前改动；确认 01:00 触控保护及剪贴板窄宽复核已落盘。保留全部 tracked/untracked 文件，未委派、未终止进程、未提交、推送、发布或部署。
- 精确路径与根因证据：`D:\Lingxi\Keyboard\UI\AIAssistantPanelView.swift`、`D:\Lingxi\Shared\AmbientContextRecallEngine.swift`、`D:\Lingxi\Shared\AppGroup.swift`、`D:\Lingxi\Shared\AICognitiveMemoryDB.swift`。助手面板监听 `cognitiveMemoryChanged` 并使 Vault notes 缓存失效；Observer 在 `AppGroup.swift` 明确通过 `DispatchQueue.main.async` 调用订阅者，因此面板的缓存/UI 更新落在主线程。刷新状态将每次读取绑定到 generation；失效后的旧读取由 `finishRefresh` 拒绝发布并触发重新读取。DB 的 restore、删除及 clear-all 路径在相应完成后发布通知。未发现新的、可复现的输入链路、布局/UI 或个性化根因。
- 完成/未完成：完成当前助手面板记忆缓存通知、代际刷新及 DB 发布路径静态复核；本批未改生产源码或测试。没有运行时验证；既有 Bigram/合词跨非汉字边界与候选锚点的运行时验证仍未完成。历史 Vault 镜像级联删除只允许可靠关联 ID，禁止按标题或 source 推断。
- 检查结果与未验证项：本批无源码变化，仅执行全工作树 `git diff --check` 并记录真实退出结果。未运行 `python -X utf8 -B Tools/verify_swift_integrity.py` 或 `python -X utf8 -B Tools/ci_guardrails.py`（无源码变化）；按约束未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。静态复核不等于运行时验证。
- 下一步：下一批先读取本条、Git 状态/stat 与目标差异；不得重复缓存通知链路复核。仅在发现新的可复现输入、布局/UI 或个性化根因时，最多改一个生产文件并运行规定三项检查；否则只读交接。保留所有当前修改与未跟踪文件。
### 2026-12-18 01:40 批次：输入稳定性策略与调用链有界复核（只读）

- 作者及唯一交接写入者：supervisor，本批单作者。开头按要求读取本日志末尾、`git status --short`、`git diff --stat` 与目标差异；确认 01:20 助手记忆缓存复核、00:40 Bigram/合词边界复核及候选锚点相关交接均已落盘。保留全部既有 tracked/untracked 文件；未委派、未终止进程、未提交、推送、发布或部署。
- 精确路径与根因证据：只读核对 `D:\Lingxi\Shared\InputStabilityGuard.swift` 及直接调用点 `Keyboard/KeyboardViewController.swift:797-866`、`Keyboard/KeyboardViewController+CommitAndTranslate.swift:544-572`、`Keyboard/KeyboardViewController+InputAndCandidates.swift:977-1001`、`Keyboard/Services/PasteboardMonitor.swift:103-109`。`shouldClearComposingOnTextDidChange` 先区分宿主字段切换，再按内部编辑、连续按键、发送后的保护窗和 marked text 状态决定是否清理；英文候选替换只在 `documentBeforeInput` 确实以待替换前缀结尾时返回退格长度；主动剪贴板预览同时受完全访问、无痕、密码框、设置开关及 changeCount 去重门控。现有 `KeyboardProductTests.swift` 与 `V5FeatureTests.swift` 已覆盖这些边界。有限静态核对未证实新的可达输入链路、布局/UI 或个性化缺陷，本批未改生产源码或测试。
- 完成/未完成：完成状态回收、单一干净目标与直接调用链的有界只读核对；本批无源码/测试变化。Bigram/合词跨非汉字边界、候选锚点及本策略均未做 XCTest、编译或运行时验收，不计为运行通过；历史 Vault 镜像级联删除仍只允许可靠关联 ID，禁止按标题或 source 推断。
- 检查结果与未验证项：本批无源码变化，未运行 `python -X utf8 -B Tools/verify_swift_integrity.py` 或 `python -X utf8 -B Tools/ci_guardrails.py`；交接追加后执行全工作树 `git diff --check`，记录真实退出结果并读回本条。按约束未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。既有工作树差异与未跟踪文件全部保留。
- 精确下一步：下一批先读取本条、最新 Git 状态/stat 与目标差异，不重复输入稳定性策略核对。仅在输入链路、布局/UI 或个性化范围内取得新的可复现根因证据时，最多修改一个生产文件并执行规定三项静态检查；否则继续只读记录。历史 Vault 删除规则不变。
### 2026-12-18 02:00 批次：功能提示缓存与既有差异短调用链复核（只读）

- 作者及唯一交接写入者：supervisor，本批单作者。开头读取日志末尾、`git status --short`、`git diff --stat` 与目标差异；确认 01:40 输入稳定性策略交接已落盘。保留全部既有 tracked/untracked 文件；未委派、未终止进程、未提交、推送、发布或部署。
- 精确路径与根因证据：短核对 `D:\Lingxi\Shared\FeatureHintCatalog.swift`、`D:\Lingxi\Keyboard\KeyboardViewController+FeatureHints.swift`、`D:\Lingxi\Keyboard\KeyboardViewController.swift` 与 `D:\Lingxi\Tests\FeatureHintCatalogTests.swift`。`FeatureHintSeenStoreCache` 只在首次命中时读取独立 App Group 文件，展示后同步更新内存缓存并持久化；提示前已有安全字段、无痕模式、面板、组字、选区、剪贴板和截屏占用门控，触发条件只使用宿主快照。现有测试覆盖缓存单次加载、失效、冷却、时钟回拨、提示可达性和文案宏；本批没有取得新的可复现输入链路、布局/UI 或个性化根因。
- 完成/未完成：完成既有工作树状态、功能提示缓存调用链及直接测试覆盖的有界只读复核；本批无生产源码或测试变化。候选锚点、Bigram/合词边界以及本批功能提示均未做 XCTest、Swift/Xcode 编译、模拟器或设备运行时验收，不计为运行通过；历史 Vault 镜像级联删除仍只允许可靠关联 ID，禁止按标题或 source 推断。
- 检查结果与未验证项：本批无源码变化，未运行 `python -X utf8 -B Tools/verify_swift_integrity.py` 或 `python -X utf8 -B Tools/ci_guardrails.py`；追加本段后执行全工作树 `git diff --check`，真实退出码记录为 0。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；静态复核与空白检查不等于运行时验证。
- 精确下一步：下一隔离批次先读取本条、最新 Git 状态/stat 与目标差异，不重复功能提示缓存、输入稳定性、候选锚点或 Bigram/合词边界核对；仅在输入链路、布局/UI 或个性化范围内出现新的可复现根因时，最多修改一个生产文件并执行规定三项静态检查，否则继续只读记录。
### 2026-12-18 02:20 批次：设计圆角 token 差异有界核对（只读）

- 作者及唯一交接写入者：supervisor，本批单作者。开头读取交接日志末尾、`git status --short`、`git diff --stat` 与目标差异；确认 02:00 功能提示缓存核对已落盘。完整保留所有既有 tracked/untracked 文件，未委派、未终止进程、未提交、推送、发布或部署。
- 精确路径与根因证据：检查 `D:\Lingxi\Shared\DesignTokens.swift` 的既有差异，`Design.Radius.card/cardSmall/input` 分别从 18/12/10 调整到 8/6/8；测试文件 `Tests/test_design_tokens.py` 未跟踪，因普通 `git diff` 不显示其内容，本批未对该文件作测试覆盖判断。对 `App`、`Keyboard`、`Shared` Swift 文件的 token 调用检索显示多个圆角使用点，同时不少视图采用独立硬编码圆角；没有用户可见错误、具体越界布局或调用链根因证据，不能据此推断 token 差异造成故障。本批不改源码或测试。
- 完成/未完成：完成设计 token 现有差异与有限调用检索的只读核对；无本批源码变化。未发现新的、可证实的输入链路、布局/UI 或个性化根因；不重复此前已交接的功能提示、输入稳定性、候选锚点、Bigram/合词边界及记忆缓存检查。
- 检查及未验证项：交接追加后执行全工作树 `git diff --check`，退出码见本批命令结果；追加内容已读回。无源码变化，未运行 `python -X utf8 -B Tools/verify_swift_integrity.py` 或 `python -X utf8 -B Tools/ci_guardrails.py`。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；静态检索和空白检查不等于运行时验证。
- 下一步：下批先核对本条、Git 状态/stat 与目标差异，不重复本批 token 检索。仅在输入链路、布局/UI 或个性化范围内有新的可复现根因证据时，最多改一个生产文件并执行规定三项静态检查；否则保持源码不变并只读记录。历史 Vault 镜像级联删除仍须可靠关联 ID，禁止按标题或 source 猜测。
### 2026-12-18 02:42 批次：Concealed 剪贴板封装与有效期调用有界核对（只读）

- 作者及唯一交接写入者：supervisor，本批单作者。开头读取日志末尾、git status --short、git diff --stat 与事件分发/翻译既有目标差异；确认最新 02:20 交接已落盘。前 90 秒仅回收状态、核对历史与选择干净目标，未重复反馈档位及此前修复。保留全部既有 tracked/untracked 文件；未委派、未停止进程、未提交、推送、发布或部署。
- 精确路径与根因证据：D:/Lingxi/Shared/ConcealedPasteboard.swift 的 status/diff 均为空。copy 使用 makeItem 同时写入明文类型及 Concealed 标记，并设置 localOnly 和至少 1 秒的 expirationDate；copyConfiguration 使用同一标记与 KeyboardConfigTransfer.lifetime。App/Views/Tools/SecureVaultSubView.swift:201 使用默认 90 秒，Keyboard/KeyboardViewController+PanelWiring.swift:333 使用 600 秒，394/398 使用 KeyboardDataReceipt.lifetime（600 秒），配置传输常量为 90 秒。readNonSensitiveString 在读取文本前检查完全访问及 Concealed 标记。有限直接调用链未取得新的可复现输入、布局/UI 或个性化根因，不因潜在非法有效期猜测修改。
- 完成/未完成：完成干净封装、直接有效期调用及现有断言的有界静态核对；Tests/LingxiTests.swift:793 起已有标记/明文类型断言，Tests/Product/FlagshipFeatureTests.swift:10 起已有受保护/敏感/普通文本被动读取断言。本批未改生产源码或测试；这些测试均未运行，不计为运行通过。
- 检查结果：追加前全工作树 git diff --check 真实退出码 0；stderr 仅为既有 CRLF 转换提示（若有）。无源码变化，未运行 python -X utf8 -B Tools/verify_swift_integrity.py 或 python -X utf8 -B Tools/ci_guardrails.py。交接由本批作者显式 UTF-8 精确追加并读回，追加后日志空白检查结果见本批命令输出。
- 未验证项：未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；未验证系统剪贴板实际过期、跨设备同步及粘贴提示行为，静态阅读和空白检查不等于运行时验证。既有 Bigram/合词边界、候选锚点运行时验证仍未完成。
- 下一步：下批先读取本条、最新 status/stat 与目标 diff；不重复本批 Concealed 封装、反馈档位或前批已交接范围。仅在新直接调用链能证明根因时最多修改一个生产文件并执行三项规定检查，否则保持源码不变。历史 Vault 镜像删除仍须可靠关联 ID，禁止按标题或 source 猜测。

### 2026-12-18 03:20 批次：辅助输入模式锁边界与翻译代际入口复核（只读）

- 作者及唯一交接写入者：supervisor，本批单作者。开头读取交接日志末尾、`git status --short`、`git diff --stat` 与当前目标差异；确认 02:42 Concealed 剪贴板交接已落盘。保留全部既有 tracked/untracked 文件；未委派、未停止进程、未提交、推送、发布或部署。
- 精确路径与根因证据：核对 `D:\Lingxi\Keyboard\Engine\PinyinEngine+AuxiliaryModes.swift`、`D:\Lingxi\Keyboard\Engine\PinyinEngine.swift`、`D:\Lingxi\Keyboard\KeyboardViewController+CommitAndTranslate.swift`、`D:\Lingxi\Keyboard\KeyboardViewController.swift`、`D:\Lingxi\Shared\AIGenerationGate.swift` 及未跟踪夹具 `D:\Lingxi\Tests\test_translation_run_lifecycle.py`。`queryWubi` 的 z 临时拼音分支在递归 `query` 前释放 `NSRecursiveLock`，查询返回后由 `defer` 重锁；`query` 无抛出路径，锁配对完整，之后的 SQLite 反查仍在锁内。翻译的取消、退出入口统一调用 `cancelLiveTranslation()` 并使 `translateRunGate` 失效；chunk、成功和错误三个主线程回调均检查同一 `expectedRunID`，并同时核对模式、目标语言和源文本快照。当前静态证据未形成新的可复现输入链路、布局/UI 或个性化根因。
- 完成/未完成：完成辅助输入模式锁边界、翻译代际生命周期及直接调用点的有界只读复核；本批未改生产源码或测试。未完成运行时验证，既有 Bigram/合词边界与候选锚点仍未做 XCTest、Swift/Xcode 编译、模拟器或设备验收；不计为运行通过。历史 Vault 镜像级联删除仍只允许可靠关联 ID，禁止按标题或 source 推断。
- 检查结果：本批无源码变化；追加前全工作树 `git diff --check` 真实退出码为 `0`（若有输出仅为既有 CRLF 转换提示）。因无源码变化，未运行 `python -X utf8 -B Tools/verify_swift_integrity.py` 或 `python -X utf8 -B Tools/ci_guardrails.py`。
- 未验证项：按约束未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；未验证真实宿主输入法中的并发时序、网络翻译流及剪贴板运行时行为。静态调用链检查不等于运行时验证。
- 下一步：下批先读取本条、最新 status/stat 与目标 diff，不重复本批辅助锁或翻译代际复核；仅在输入链路、布局/UI 或个性化范围内取得新的可复现根因证据时，最多修改一个生产文件并执行三项规定检查，否则继续只读记录。保留全部当前修改与未跟踪文件。
### 2026-12-18 03:40 批次：候选查询模式预算与代际门控复核（只读）

- 作者及唯一交接写入者：supervisor，本批单作者。开头读取本日志末尾、`git status --short`、`git diff --stat` 与当前差异；确认 03:20 辅助输入模式锁与翻译代际交接已落盘。保留全部既有 tracked/untracked 文件，未委派、未停止进程、未提交、推送、发布或部署。
- 精确路径与根因证据：核对 `D:\Lingxi\Keyboard\Engine\CandidateQueryPolicy.swift`、`D:\Lingxi\Tests\test_candidate_query_modes.py`、`D:\Lingxi\Tests\CandidatePriorityStateTests.swift`，以及直接调用点 `D:\Lingxi\Keyboard\KeyboardViewController+InputAndCandidates.swift:600,612,640,700,711,746`、`D:\Lingxi\Keyboard\KeyboardViewController.swift:1291-1312`。`CandidateQueryPolicy.limit` 将折叠态/展开态预算固定为 40/128，T9、长拼音异步和同步查询均取当前模式；异步回调同时检查捕获的展开状态与当前状态。模式变化仅在有组字且未编辑音节时重算；编辑音节时先使待处理候选计算失效。`CandidatePriorityState` 按 generation 保存优先候选，代际不匹配时不会复活旧修正或滑行序列。现有夹具与测试断言覆盖这些边界，未形成新的可复现输入链路、布局/UI 或个性化根因。
- 完成/未完成：完成候选查询预算、异步结果门控、模式切换和优先级代际的有界静态复核；本批未改生产源码或测试。首次只读读取命令的参数传递曾报错，随后已用 UTF-8 方式重新读回目标文件，未产生文件写入。
- 检查结果：源码未变化。追加交接前全工作树 `git diff --check` 真实退出码为 `0`，输出仅为既有 CRLF 转换提示。因无源码变化，未运行 `python -X utf8 -B Tools/verify_swift_integrity.py` 或 `python -X utf8 -B Tools/ci_guardrails.py`。交接由本批作者以 UTF-8 精确追加，未覆盖原文件，并在追加后读回。
- 未验证项：按约束未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；未验证真实宿主输入下模式切换与异步竞态。静态调用链与源级夹具检查不等于运行时验证。Bigram/合词跨非汉字边界、候选锚点及历史 Vault 镜像删除约束仍按既有交接处理；Vault 级联删除仍只允许可靠关联 ID，禁止按标题或 source 推断。
- 下一步：下批先读取本条、最新 status/stat 与目标差异，不重复本批候选查询模式核对或 03:20 翻译代际复核。仅在输入链路、布局/UI 或个性化范围内取得新的可复现根因证据时，最多修改一个生产文件并执行规定三项静态检查，否则继续只读记录；保留全部当前修改与未跟踪文件。


### 2026-12-18 04:00 批次：宿主替换上下文快照门控有界复核（只读）

- 作者及唯一交接写入者：supervisor，本批单作者。开头读取本日志末尾、git status --short、git diff --stat 与目标差异；确认 03:40 候选查询模式预算与代际门控交接已落盘。保留全部既有 tracked/untracked 文件；未委派、未停止进程、未提交、推送、发布或部署。
- 精确路径与根因证据：目标 D:\Lingxi\Shared\HostTextReplacementContext.swift 的 status/diff 均为空。init 将宿主光标前后文裁剪到 800/80 字符，allowsReplacement 要求文档 UUID、前后文和选区快照全部与当前值一致，并拒绝非正删除数；无选区时还要求快照前文长度覆盖待删除数量。直接调用链在 Keyboard/KeyboardViewController+PanelWiring.swift:50-64 捕获快照、Keyboard/UI/AIAssistantPanelView.swift:1631 在生成前记录，并在 1878-1890 重新取当前快照后才允许替换；失配时保留生成结果而拒绝删除。现有 Tests/KeyboardProductTests.swift:183-195 覆盖文档切换、正文变化、删除长度、选区和未知上下文边界。未发现新的可复现输入链路、布局/UI 或个性化根因，本批未改生产源码或测试。
- 完成/未完成：完成状态回收、目标精确差异、快照门控实现、直接调用链和既有边界断言的有界只读核对；未完成运行时、编译、模拟器或设备验收，不将静态核对记为通过。历史 Bigram/合词边界和候选锚点运行时验证仍未完成；历史 Vault 镜像级联删除仍只允许可靠关联 ID，禁止按标题或 source 推断。
- 检查结果：本批无源码变化，未运行 python -X utf8 -B Tools/verify_swift_integrity.py 或 python -X utf8 -B Tools/ci_guardrails.py；追加后执行全工作树 git diff --check，真实退出结果见本批命令输出。交接由本批作者以 UTF-8 精确追加并读回。按约束未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。
- 精确下一步：下批先读取本条、最新 Git 状态/stat 与目标差异，不重复宿主替换快照门控、候选查询模式、翻译代际或前批已交接修复。仅在输入链路、布局/UI 或个性化范围内取得新的可复现根因证据时，最多修改一个生产文件并执行三项规定静态检查，否则继续只读记录；保留全部当前修改与未跟踪文件。

### 2026-12-18 04:20 批次：去抖代际与顶栏临时提示调用链复核（只读）

- 作者及唯一交接写入者：supervisor，本批单作者。开头读取本日志末尾、`git status --short`、`git diff --stat` 与当前目标差异；确认 04:00 宿主替换上下文快照门控交接已落盘。保留全部既有 tracked/untracked 文件；未委派、未停止进程、未提交、推送、发布或部署。
- 精确路径与根因证据：核对 `D:\Lingxi\Shared\Debouncer.swift` 与 `D:\Lingxi\Keyboard\UI\TopToolbarView.swift`。`Debouncer.schedule` 在取消旧 `DispatchWorkItem` 后递增 generation，并把调度代际传入回调；旧任务即使晚到也会因代际不匹配退出。`cancel` 同样递增代际并清空待执行动作，`flushNow` 在锁内摘取动作后只执行一次。顶栏 `showTransientNotice` 每次展示都重新 schedule，`hideTransientNotice` 先 cancel 后隐藏，调用配对完整。当前静态调用链没有形成新的、可复现的输入链路、布局/UI 或个性化根因，因此未修改生产源码或测试。
- 完成/未完成：完成工作树状态、去抖实现、顶栏展示/隐藏直接调用链及并发代际边界的有界复核；本批无源码或测试变化。未完成 XCTest、编译及真实宿主运行时验证，不计为通过；历史候选锚点、Bigram/合词边界运行时验证仍未完成。历史 Vault 镜像级联删除仍只允许可靠关联 ID，禁止按标题或 source 推断。
- 检查结果与未验证项：本批无源码变化，未运行 `python -X utf8 -B Tools/verify_swift_integrity.py` 或 `python -X utf8 -B Tools/ci_guardrails.py`；追加前全工作树 `git diff --check` 真实退出码为 `0`。按约束未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；静态调用链检查不等于运行时验证。交接由本批作者以 UTF-8 精确追加并在追加后读回。
- 精确下一步：下一批先读取本条、最新 status/stat 与目标差异，不重复本批 Debouncer/顶栏提示复核及 04:00 宿主替换快照门控。仅在输入链路、布局/UI 或个性化范围内取得新的可复现根因证据时，最多修改一个生产文件并执行规定三项静态检查，否则继续只读记录；保留全部当前修改与未跟踪文件。

### 2026-12-18 04:40 batch: T9 apostrophe segmentation prefix offset fix

- Author and sole handoff writer: supervisor, single author for this batch. Read the log tail, git status, git diff stat, and target differences first; confirmed the 04:20 debouncer generation and top toolbar notice review was recorded. Preserved all existing tracked and untracked files; no delegation, process termination, commit, push, publish, or deployment.
- Exact path and root cause evidence: `D:\Lingxi\Keyboard\Engine\PinyinSegmenter.swift`, `candidateSyllablesForT9Prefix` previously used `tokens.prefix(lockedCount).last?.end` as the consumed offset. `t9Segmentations` retains apostrophe separators and includes them in token.end, while the same method removes apostrophes from digits before calling dropFirst. The direct `PinyinEngine.queryT9` chain (`PinyinEngine.swift:666` segmentation and `:703` prefix candidates) could therefore skip one extra digit after a locked syllable in multi-part T9 input. The fix sums locked token `raw.count`, keeping the offset in the same coordinate system as the normalized digits. Only this one production file changed.
- Complete/incomplete: completed the T9 apostrophe offset fix and read back the final target diff. No test file was added or changed. Real host T9 input, concurrency timing, and candidate presentation remain unverified.
- Checks: `git diff --check` exited `0` with only existing CRLF conversion warnings; `python -X utf8 -B Tools/verify_swift_integrity.py` exited `0` with `264 files, 3 Xcode targets, 0 conflicts, 0 unresolved members`; `python -X utf8 -B Tools/ci_guardrails.py` exited `0` with `PASS: guardrails clean (0 warning(s))`. The target diff contains only this offset fix; all other existing differences and untracked files remain.
- Unverified: XCTest, Swift/Xcode compilation, simulator, and device acceptance were not run under the constraint. Static checks are not runtime validation. Bigram/merged-word non-Han boundary and candidate-anchor runtime validation remain incomplete. Historical Vault mirror cascade deletion still requires a reliable association ID; title or source inference is prohibited.
- Next step: read this entry, current Git status/stat, and target differences before the next batch. Do not repeat this T9 apostrophe offset or the 04:20 debouncer/top-toolbar review. Change at most one production file only when a new reproducible input-chain, layout/UI, or personalization root cause is evidenced; otherwise keep the batch read-only.

### 2026-12-18 05:00 批次：实时输入坞窄宽布局静态复核（只读）

- 作者与唯一交接写入者：supervisor，本批单作者。开头回收日志末尾、`git status --short`、`git diff --stat` 与 `Keyboard/Engine/PinyinSegmenter.swift` 目标差异；确认 04:40 T9 撇号偏移修复及交接已落盘。保留全部既有 tracked/untracked 文件；未委派、未停止进程、未提交、推送、发布或部署。
- 精确路径与根因证据：只读检查干净目标 `D:\Lingxi\Keyboard\UI\LiveInputDockView.swift`，并核对 `Keyboard/KeyboardViewController.swift` 的 `currentLiveDockMode()`/高度计算及 `Keyboard/KeyboardViewController+ChromeAndEditing.swift` 对 dock 的更新调用。视图宽度来自其宿主 bounds；布局把固定宽度按钮排在左右两侧，并以 `max(80, ...)` 给译文卡片/草稿输入框设最小宽度，理论上在非常窄的宿主下会与邻接控件重叠。但本批未找到该宿主可达的最小宽度或实际会触发重叠的尺寸证据；正常窄屏几何范围是否受影响不能据此确认，因此没有把可能性当作根因，未修改源码或测试。
- 完成/未完成：完成最近交接回收、T9 目标差异核对，以及实时输入坞视图/状态生成/更新调用链的有界静态复核。本批无生产源码和测试变化；未证实新的可复现输入链路、布局/UI 或个性化缺陷。
- 检查结果与未验证项：本批无源码变化，未运行 `python -X utf8 -B Tools/verify_swift_integrity.py` 或 `python -X utf8 -B Tools/ci_guardrails.py`；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。静态尺寸推演不等于实际宿主布局验证。交接追加后执行全工作树 `git diff --check` 并读回本条，结果见本次命令。
- 下一步：下一批先读本条、最新 status/stat 和目标差异；仅在取得可达尺寸或调用输入能复现控件重叠的证据后，才考虑最多修改一个生产文件并运行三项规定静态检查。继续保留所有既有改动；不重复 04:40 T9 修复及本批 LiveInputDock 静态复核。

### 2026-12-18 05:20 批次：补充词库加载与候选查询调用链复核（只读）

- 作者与唯一交接写入者：supervisor，本批单作者。开头读取 UTF-8 日志末尾、`git status --short`、`git diff --stat` 及候选目标差异；确认 05:00 LiveInputDock 只读复核与 04:40 T9 撇号偏移修复均已落盘并有交接。保留全部既有 tracked/untracked 文件；未委派、未停止进程、未提交、推送、发布或部署。
- 精确路径与根因证据：初筛 `Keyboard/UI/KeyPopupView.swift` 后发现日志已记录其选择间距及坐标修复，未重复处理。随后有界核对干净目标 `D:\Lingxi\Keyboard\Engine\SupplementLexicon.swift` 和直接调用点 `Keyboard/Engine/PinyinEngine.swift:79,156,1773,1782`。`ensureLoaded` 仅在资源解析及 UTF-8 读取成功、三份索引赋值后设置 `isLoaded`；读取失败保留未加载状态，后续初始化和候选查询可重试。`phrases`/`rareCharacters` 都先经过加载入口，再在锁内取值；`releaseMemory` 清空索引并复位加载状态。日志已有 12:20 加载失败重试修复及多次后续核验；本批未发现新的可复现输入链路、布局/UI 或个性化根因，未修改生产源码或测试。
- 完成/未完成：完成最近交接回收、既有按键浮窗修复去重、补充词库加载/释放及候选查询直接调用链的有界只读核对；本批无源码或测试变化。未完成真实资源失败恢复、真实候选输入、编译或运行时验收，不将静态核对称为通过。历史 Bigram/合词非汉字边界、候选锚点运行时验证仍未完成；历史 Vault 镜像级联删除仍只允许可靠关联 ID，禁止按标题或 source 推断。
- 检查结果与未验证项：本批无源码变化，未运行 `python -X utf8 -B Tools/verify_swift_integrity.py` 或 `python -X utf8 -B Tools/ci_guardrails.py`；追加交接前全工作树 `git diff --check` 真实退出码为 `0`，仅输出既有 CRLF 转换警告。按约束未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。交接由本批作者以 UTF-8 精确追加，不覆盖原文件，并在追加后读回。
- 精确下一步：下一批先读取本条、最新 status/stat 与目标差异，不重复本批补充词库加载/候选调用链或此前 KeyPopupView、LiveInputDock、T9 修复。仅在输入链路、布局/UI 或个性化范围内取得新的可复现根因证据时，最多修改一个生产文件并执行规定三项静态检查，否则继续只读记录；保留全部当前修改与未跟踪文件。
### 2026-12-18 05:40 批次：自适应几何试调与应用门控复核（只读）

- 作者与唯一交接写入者：supervisor，本批单作者。开头读取日志末尾、git status --short、git diff --stat 与近期 T9/补充词库目标差异；确认 05:20 交接及 04:40 T9 撇号偏移修复已落盘。保留全部既有 tracked/untracked 文件；未委派、未停止进程、未提交、推送、发布或部署。
- 精确路径与根因证据：目标 D:\Lingxi\Shared\AdaptiveKeyboardTuning.swift 当前无 tracked 差异。只读核对 Shared/AIAutopilotController.swift 的本地评估/应用入口，以及 Keyboard/KeyboardViewController+CommitAndTranslate.swift:186-220、App/ViewModels/AppState.swift:1305-1370 的延迟合并和用户批准入口。几何试调要求布局、隐私与学习开关、暂停键、冷却、足量样本及上下文一致；当前值与试调值或上下文不符会清空旧试调，样本不足则保留等待。应用时再次按原快照与当前设置合并，手动改值不被覆盖，回滚才加入暂停键。本批未发现新的可复现输入链路、布局/UI 或个性化根因，未修改生产源码或测试。
- 完成/未完成：完成自适应几何生成、试调复盘与三条直接应用路径的有界静态复核；本批无源码变化。未完成真实自动调参、持久化竞态、XCTest、编译及设备验证，不将静态核对称为通过。历史候选锚点与 Bigram/合词边界运行时验证仍未完成；Vault 镜像级联删除仍只允许可靠关联 ID，禁止按标题或 source 推断。
- 检查结果与未验证项：本批无源码变化，未运行 python -X utf8 -B Tools/verify_swift_integrity.py 或 python -X utf8 -B Tools/ci_guardrails.py；交接以显式 UTF-8 精确追加并读回。追加后全工作树 git diff --check 的真实退出结果见本批命令输出。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；静态核对与空白检查不等于运行时验证。
- 下一步：下批先读取本条、最新 status/stat 与目标差异，不重复本批自适应几何链路、补充词库、LiveInputDock、T9 或更早交接范围。仅在输入链路、布局/UI 或个性化范围内取得新的可复现根因证据时最多修改一个生产文件并运行三项规定检查，否则保持源码不变；保留全部既有修改与未跟踪文件。

### 2026-12-18 06:00 批次：特定名片速填补回无关内容修复

- 作者及唯一交接写入者：supervisor，本批单作者。开头读取日志末尾、`git status --short`、`git diff --stat` 与近期 T9/输入候选目标差异；确认 05:40 自适应几何门控复核及此前记录已落盘。保留全部既有 tracked/untracked 文件；未委派、未停止进程、未提交、推送、发布或部署。
- 精确路径与根因证据：仅修改 `D:\Lingxi\Shared\PersonalFillCardWallet.swift` 的 `PersonalFillCardStore.vModeCandidates(forBody:cards:)`。原代码在特定触发词（如 `vyx` 邮箱、`vdh` 手机、`vcp` 车牌、`vkp` 开票）未匹配到对应名片时，使用 `filtered.isEmpty ? allCards : filtered` 回退到全部名片；随后普通分支会枚举各字段及整张名片。因此用户请求邮箱但仅存地址名片时，候选会出现无关地址；直接消费入口为 `Keyboard/Engine/SmartCandidateHelper.swift` 的 v 模式及 `naturalPinyinCandidates` 常规全拼调用。
- 完成/未完成：已完成窄修复，特定过滤无匹配时直接返回空数组，不再提供无关名片内容；通用 `vmp` 等未过滤模式保持原行为。最终目标 diff 已逐段读回，仅一处生产文件变化；未新增或修改测试。未做真实候选点击、XCTest、编译或设备验收。
- 检查结果：源码修改后全工作树 `git diff --check` 真实退出码 `0`，仅有既有 CRLF 转换提示；`python -X utf8 -B Tools/verify_swift_integrity.py` 真实退出码 `0`（264 Swift files、3 Xcode targets、0 conflicts、0 unresolved members）；`python -X utf8 -B Tools/ci_guardrails.py` 真实退出码 `0`（0 warnings）。静态检查不等于运行时验证。
- 未验证项与下一步：按约束未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。下一批先读取本条、最新 Git status/stat 与目标 diff；可补“特定名片查询无匹配不返回其他名片”的纯函数回归，但不得把未运行测试记为通过。历史 Vault 镜像级联删除仍只允许可靠关联 ID，禁止按标题或 source 推断。
### 2026-12-18 06:20 批次：特定名片无匹配回归补齐

- 作者及唯一交接写入者：supervisor，本批单作者。开头读取日志末尾、git status --short、git diff --stat 与输入/个性化目标差异；确认 06:00 PersonalFillCardWallet 修复已落盘且已有交接，未重做。保留全部既有 tracked/untracked 文件；未委派、未停止进程、未提交、推送、发布或部署。
- 精确路径与根因证据：本批仅修改 D:\Lingxi\Tests\Product\FlagshipFeatureTests.swift，为 D:\Lingxi\Shared\PersonalFillCardWallet.swift 既有修复补纯函数回归。生产调用链为 Keyboard/Engine/SmartCandidateHelper.swift 的 vModeCandidates/naturalPinyinCandidates -> PersonalFillCardStore.vModeCandidates；特定邮箱、电话、车牌或开票查询过滤无匹配时，旧实现回退到全部名片，可能补回无关地址。
- 完成/未完成：新增仅地址名片夹具，覆盖 10 个特定 v 模式触发词均无候选，并覆盖 youxiang 常规全拼无候选及通用 mp 仍返回地址；既有正常联系/地址候选断言保留。本批没有新增生产文件改动，06:00 的唯一生产文件变化原样保留。未做真实候选展示或运行时验收。
- 检查结果：测试源码修改后 git diff --check 退出 0，仅有既有 CRLF 转换提示；python -X utf8 -B Tools/verify_swift_integrity.py 退出 0（264 Swift files、3 Xcode targets、0 conflicts、0 unresolved members）；python -X utf8 -B Tools/ci_guardrails.py 的真实退出结果见本批最终命令输出。静态检查不等于测试、编译或运行时验证。
- 未验证项：按约束未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收，新增回归未执行，不计为测试通过。历史 Vault 镜像级联删除仍只允许可靠关联 ID，禁止按标题或 source 推断。
- 下一步：后续批次先核对本条、最新 status/stat 与目标差异；不重复本批回归或 06:00 生产修复。仅在输入链路、布局/UI 或个性化范围内取得新的可复现根因时最多修改一个生产文件并执行三项规定检查；保留全部既有修改与未跟踪文件。
- 06:20 收尾结果补记：python -X utf8 -B Tools/ci_guardrails.py 退出 0（0 warnings）。 本批交接已用 UTF-8 追加并读回，未覆盖原日志。
### 2026-12-18 18:18 批次：普通键盘与 T9 键盘切换键最近邻保护复核（只读）

- 作者与唯一交接写入者：supervisor，本批单作者。开头读取本日志末尾、git status --short、git diff --stat 和选定目标差异；确认最新已记录批次为 06:20 名片无匹配回归。完整保留所有现有 tracked/untracked 文件；本批未改源码/测试、未委派、未终止进程、未提交、推送、发布或部署。
- 精确路径与根因证据：核对 D:\Lingxi\Shared\TouchHitboxSafetyPolicy.swift、D:\Lingxi\Keyboard\UI\KeyboardCanvasView.swift、D:\Lingxi\Keyboard\UI\T9KeyboardCanvasView.swift 及 D:\Lingxi\Tests\TouchHitboxSafetyPolicyTests.swift 的工作树差异。普通键盘 `nearestKey(at:)` 在核心命中返回之后、最近邻候选循环内排除视觉键框外的 `.globe`；T9 的 `nearestKey(at:)` 先返回键框内精确命中，再在外侧最近邻循环内排除键框外 `.globe`。两者仍允许 globe 在其可见矩形内精确命中。共享策略 shouldAllowNearestFallback(isProtectedKey:pointInsideVisibleRect:) 对受保护键仅在可见矩形内返回允许；新增纯函数断言覆盖受保护键框外拒绝、框内允许及普通键不受限。检查的差异与直接调用链一致，未发现遗漏路径或可复现根因。
- 完成/未完成：完成普通键盘与 T9 最近邻保护策略的有界只读复核；本批没有源码或测试变化。未对真实触控、辅助功能/系统键盘切换行为做运行时验证。
- 检查结果与未验证项：源码无变化，未运行 python -X utf8 -B Tools/verify_swift_integrity.py 或 python -X utf8 -B Tools/ci_guardrails.py。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；新增断言未执行，不计为通过。交接追加后 git diff --check 的真实退出码与输出见本次命令结果；已读回追加内容。
- 下一步：下批先核对本条、最新 status/stat 与目标差异；不重复本批最近邻切换键保护核对。只有取得新的可复现输入链路、布局/UI 或个性化根因证据时，最多修改一个生产文件并运行三项规定静态检查；否则只读记录。保留全部现有修改与未跟踪文件。
### 2026-12-18 18:40 批次：候选 Emoji 复合字素记录缺陷确认（只读）

- 作者及唯一交接写入者：supervisor。本批回收最新日志、Git 状态/stat 和已有目标差异，保留全部 tracked/untracked 文件；未委派、未终止进程、未提交、推送、发布或部署。
- 精确路径与根因证据：D:\Lingxi\Keyboard\KeyboardViewController+InputAndCandidates.swift:1073-1075 将 cand.word.unicodeScalars 逐个扫描，遇到首个 isEmojiPresentation scalar 后以 String(scalar) 写入 RecentEmojiStore.record 并立即 break。因此家庭/职业等由 ZWJ 连接的复合 Emoji（例如多个带 Emoji presentation 的人物 scalar 构成的单一 Swift Character）会只记录其首个人物 scalar；最近使用个性化排序与最近表情列表可能出现部分 Emoji，而面板点击和 App 目录调用 record(text/symbol) 是按完整字符串记录。D:\Lingxi\Shared\RecentEmojiStore.swift 本身按传入字符串去重保存，不负责恢复被调用方拆散的字素。目标源码差异为空，近期交接检索只发现 2026-12-16 面板审阅，没有记录这一候选提交调用点问题。
- 完成/未完成：完成根因静态确认；未改生产源码/测试。由于已到本批调查时限，复合 Emoji 的候选学习修复与回归未实施。
- 检查与未验证项：本批无源码变化，不运行两个 Python 静态脚本。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。交接追加后全工作树 git diff --check 的真实结果记录于下方命令输出，并已读回本段。
- 下一步：新批次先核对本条及最新 status/stat/目标差异；不重复已完成调查，优先只改 Keyboard/KeyboardViewController+InputAndCandidates.swift，按 Character/extended grapheme cluster 检测并记录完整 Emoji 字符（维持隐私门控及现有每候选至多记录一个表情语义），补纯函数或现有测试覆盖 ZWJ 家庭 Emoji，随后执行规定三项静态检查。

### 2026-12-18 19:00 批次：候选复合 Emoji 最近使用记录完整字素修复

- 作者及唯一交接写入者：supervisor，本批单作者。开头读取日志末尾、git status --short、git diff --stat 与目标差异；确认 18:40 已记录候选复合 Emoji 根因，保留全部既有 tracked/untracked 文件，未委派、未终止进程、未提交、推送、发布或部署。
- 精确路径与根因证据：D:\Lingxi\Keyboard\KeyboardViewController+InputAndCandidates.swift:1068-1079 原先逐个遍历 cand.word.unicodeScalars，遇到首个 isEmojiPresentation scalar 就调用 RecentEmojiStore.record(String(scalar)) 并停止；由 ZWJ、肤色或其他组合构成的单个 Swift Character 因而只记录首个 scalar。D:\Lingxi\Shared\RecentEmojiStore.swift:14-23 按传入字符串去重保存，不会恢复被调用方拆散的字素；面板调用点则直接传入完整字符串。
- 完成/未完成：仅修改一个生产文件 D:\Lingxi\Keyboard\KeyboardViewController+InputAndCandidates.swift，将该段改为按 Character 遍历，并在字素包含任一 isEmojiPresentation scalar 时记录 String(character)；保留现有 smartHelper 来源门控、隐私/安全字段门控、每次候选最多记录一个 Emoji 及 emojiPickCount 行为。目标 diff 已逐段读回，既有候选代际、查询预算和优先级差异均保留。未新增或修改测试。
- 检查结果：源码修改后 git diff --check 退出 0（仅既有 CRLF 转换提示）；python -X utf8 -B Tools/verify_swift_integrity.py 退出 0，报告 264 files、3 Xcode targets、0 conflicts、0 unresolved members；python -X utf8 -B Tools/ci_guardrails.py 退出 0，报告 PASS: guardrails clean (0 warning(s))。本段由本批作者以 UTF-8 精确追加，追加后读回核对。
- 未验证项与下一步：未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；真实宿主候选点击、ZWJ Emoji 最近表情排序和跨 App Group 读取仍未运行时验证，静态检查不等于运行时通过。下一批先读取本条、最新 status/stat 与目标差异，不重复本修复；仅在输入链路、布局/UI 或个性化范围取得新的可复现根因时最多修改一个生产文件。历史 Vault 镜像级联删除仍只允许可靠关联 ID，禁止按标题或 source 推断。

### 2026-12-19 03:46 批次：直接表情触发词的最近使用排序接入

- 作者及唯一交接写入者：supervisor，本批单作者。开头已读取日志末尾、git status --short、git diff --stat 与目标差异；保留全部既有 tracked/untracked 文件，未委派、未终止进程、未提交、推送、发布或部署。
- 精确路径与根因证据：仅修改 D:/Lingxi/Keyboard/Engine/SmartCandidateHelper.swift。调用链中 extraCandidates 的 Emoji 分支会直接按静态顺序追加 emojiAndKaomojiTriggers[lower] 与 EmojiCatalog.suggestionsForExactPinyin(lower)；而 RecentEmojiStore.prioritize 仅在 EmojiCatalog.recommendForTopCandidate 的中文首候选路径使用。故输入 haha/kaixin 等直接表情触发词或精确拼音时，已记录的最近表情不会前置，个性化排序失效。
- 完成/未完成：完成一个生产文件的窄修复：对上述两组候选分别经过 RecentEmojiStore.prioritize 后再执行既有去重和最多 3 项截断；无最近记录时保持原顺序，颜文字等未记录项也保持稳定顺序。未修改测试文件。
- 检查结果：源码修改后 git diff --check 退出 0；python -X utf8 -B Tools/verify_swift_integrity.py 退出 0（264 files、3 Xcode targets、0 conflicts、0 unresolved members）；python -X utf8 -B Tools/ci_guardrails.py 退出 0（PASS: guardrails clean (0 warning(s))）。目标差异已读回，确认本批仅该一个生产文件变化。
- 未验证项：按约束未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收；未验证真实宿主输入、App Group 最近表情文件读写及候选展示时序。静态检查不等于运行时验证。历史 Vault 镜像级联删除仍只允许可靠关联 ID，禁止按标题或 source 推断。
- 精确下一步：下一批先读取本条、最新 git status/stat 与目标差异，不重复本批最近表情排序接入或 19:00 复合 Emoji 字素修复；仅在输入链路、布局/UI 或个性化范围取得新的可复现根因时最多修改一个生产文件，否则只读记录。


### 2026-12-19 12:05 批次：候选栏滚动锚点与输入代际传递复核（只读）

- 作者及唯一交接写入者：supervisor，本批单作者。先读取本日志末尾、`git status --short`、`git diff --stat` 与目标差异；确认 03:46 最近使用表情排序及 19:00 复合 Emoji 完整字素修复已有交接，未重复修改。保留所有既有 tracked/untracked 文件；未委派、未终止进程、未提交、推送、发布或部署。
- 精确路径与根因证据：检查 `D:\Lingxi\Keyboard\UI\CandidateBarView.swift`、`D:\Lingxi\Keyboard\Engine\CandidateScrollAnchor.swift`、`D:\Lingxi\Keyboard\KeyboardViewController+InputAndCandidates.swift` 及唯一更新调用点 `D:\Lingxi\Keyboard\UI\TopToolbarView.swift:942-947`。候选栏更新时，同一输入代际内会捕获首个可见候选的身份及相对偏移，并在候选宽度变化或异步重排后恢复；新代际或展开状态变化安排滚动归零。唯一调用点传入 `candidateGeneration`，而同步和异步候选查询均通过代际验证后应用结果；静态链路未见把新输入误判为同代的遗漏调用或可复现的输入/布局根因。本批不把现有未提交差异视为本批所作。
- 完成/未完成：完成本批日志与工作树回收、候选栏目标差异、锚点策略、候选生成和更新调用链的有界静态复核；无源码或测试变化。本批未发现有充分证据的新问题。
- 检查结果与未验证项：无源码变化，未运行 `python -X utf8 -B Tools/verify_swift_integrity.py` 或 `python -X utf8 -B Tools/ci_guardrails.py`；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。交接追加后执行全工作树 `git diff --check`，并读回本条；真实结果记录在本批命令输出。静态核对不等于触控与异步重排的运行时验证。
- 精确下一步：下一批先读本条、最新 status/stat 与一个目标差异；不重复本批候选栏代际/滚动锚点复核、03:46 最近表情排序或复合 Emoji 字素修复。仅在输入链路、布局/UI 或个性化范围找到新的可复现根因时，最多修改一个生产文件并运行规定三项检查，否则只读交接；保留全部既有修改和未跟踪文件。历史 Vault 镜像级联删除仍只允许可靠关联 ID，禁止按标题或 source 推断。

### 2026-12-19 12:20 批次：五笔临时拼音锁区间复核（只读）

- 作者及唯一交接写入者：supervisor，本批单作者。开头读取日志末尾、`git status --short`、`git diff --stat` 和目标差异；确认 12:05 候选滚动锚点复核及 03:46 最近表情排序修复均已记录。保留全部既有 tracked/untracked 文件；未委派、未停止进程、未提交、推送、发布或部署。
- 精确路径与根因证据：读取 `D:\Lingxi\Keyboard\Engine\SmartCandidateHelper.swift` 的目标差异，确认其仅为 03:46 已交接的最近表情排序改动，未重复处理。随后核对 `D:\Lingxi\Keyboard\Engine\PinyinEngine+AuxiliaryModes.swift` 的差异及 `queryWubi` 调用链：五笔 z 临时拼音分支在递归锁保护下构造全拼设置，临时释放外层持有的锁以调用也会获取该锁的 `query(...)`，返回后重获锁，再处理五笔反查与结果组装；目标文件其余五笔 SQL 查询仍位于锁保护区间。当前差异未提供候选错序、损坏或可复现并发错误证据，不能据此认定为根因或修改。
- 完成/未完成：完成工作树状态回收、两个既有输入/个性化差异去重，以及五笔临时拼音锁区间的有界静态复核；未发现有充分证据的新问题，未修改源码或测试。线程交错、宿主输入与候选呈现未运行时验证。
- 检查结果与未验证项：本批无源码变化，未运行 `python -X utf8 -B Tools/verify_swift_integrity.py` 或 `python -X utf8 -B Tools/ci_guardrails.py`；交接追加后执行全工作树 `git diff --check`，结果记录于本批命令输出。未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。追加后读回本条核对。
- 精确下一步：下一批先读取本条、最新 status/stat 与一个目标差异；不重复 03:46 最近表情排序、12:05 候选滚动锚点复核或本批五笔锁区间审阅。仅在输入链路、布局/UI 或个性化范围取得新的可复现根因证据时，最多修改一个生产文件并执行规定三项静态检查，否则只读记录；保留全部现存修改与未跟踪文件。历史 Vault 镜像级联删除只允许可靠关联 ID，禁止按标题或 source 推断。
### 2026-12-19 12:46 批次：候选置顶绕开个人学习门控缺陷确认（只读）

- 作者及唯一交接写入者：supervisor，本批单作者。开头已回收日志末尾、git status --short、git diff --stat 与 SmartCandidateHelper 目标差异，确认 12:20 五笔锁区间复核、03:46 最近表情排序及 19:00 复合 Emoji 字素修复已落盘。保留全部既有 tracked/untracked 文件；未委派、未停止进程、未提交、推送、发布或部署。
- 精确路径与根因证据：D:\Lingxi\Keyboard\KeyboardViewController+EventDispatch.swift:673-678 的 .pinWord 分支在拼音非空时无条件调用 engine?.userLexicon.learn(word:py:)，再 togglePin、清缓存并重算。可达调用链为 D:\Lingxi\Keyboard\UI\TopToolbarView.swift:1011-1014 的置顶/解置按钮 -> onAction(.pinWord) -> 上述事件分支；D:\Lingxi\Shared\UserLexicon.swift:500-554 的 learn 入口不接收设置且会在 queue.sync 内累积待写入词频、调整误学惩罚。相比之下，正常选词学习在 D:\Lingxi\Keyboard\KeyboardViewController+InputAndCandidates.swift:1084-1090 使用 allowsPersonalLearning 门控，而该属性在 D:\Lingxi\Keyboard\KeyboardViewController.swift:1094-1102 同时检查完整访问、无痕、安全字段与 userLearningEnabled。因此关闭“学习我的用词”或处于无痕/安全字段时，长按候选再置顶仍会触发普通选词学习写入，违背同一输入链路的隐私与个性化开关。日志此前只记录该分支缓存失效修复，没有记录此学习门控问题。
- 完成/未完成：完成直接调用链、存储入口与既有隐私门控的静态根因确认；因本批已到停止调查和新源码改动时限，未修改生产源码或测试。建议下一批仅改 Keyboard/KeyboardViewController+EventDispatch.swift，保留用户显式置顶/解置行为，但将额外 learn 调用限定于 allowsPersonalLearning，避免把置顶操作变成绕过开关的普通词频学习；修改前复核 togglePin 的独立持久化语义并补适当回归。
- 检查与未验证项：本批无源码变化，不运行两个 Python 静态脚本；未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收。真实宿主长按置顶、无痕/关闭学习开关后的磁盘写入尚未运行时验证；静态根因不等于运行时通过。交接追加后全工作树 git diff --check 的真实结果见本批命令输出，并已读回本条。
- 精确下一步：先读取本条、最新 status/stat 与 EventDispatch 目标差异，不重复本批根因调查；仅在输入链路、布局/UI 或个性化范围取得新证据时最多修改一个生产文件。历史 Vault 镜像级联删除只允许可靠关联 ID，禁止按标题或 source 推断；继续保留全部既有修改与未跟踪文件。

### 2026-12-19 13:05 批次：候选置顶学习接入统一隐私门控

- 作者及唯一交接写入者：supervisor，本批单作者。开头读取日志末尾、git status --short、git diff --stat 与 EventDispatch 目标差异，确认 12:46 已记录根因且目标仅有既存 candidatePriorityState 差异；保留全部既有 tracked/untracked 文件，未委派、未停止进程、未提交、推送、发布或部署。
- 精确路径与根因证据：仅修改 D:\Lingxi\Keyboard\KeyboardViewController+EventDispatch.swift 的 .pinWord 分支。直接调用链为 D:\Lingxi\Keyboard\UI\TopToolbarView.swift:1011-1014 的置顶/解置按钮 -> .pinWord；旧实现无条件调用 D:\Lingxi\Shared\UserLexicon.swift:500-554 的 learn，绕开 D:\Lingxi\Keyboard\KeyboardViewController.swift:1094-1102 的 allowsPersonalLearning。复核 UserLexicon.swift:737-753 证实 togglePin 独立持久化置顶状态，故保留该显式操作及缓存失效/候选重算，仅在 allowsPersonalLearning 为真时增加普通词频学习。
- 完成/未完成：完成一个生产文件的两行窄修复并逐段读回最终目标差异；既存 candidatePriorityState 差异原样保留。未修改或新增测试，未运行时验证真实宿主长按置顶、无痕/关闭学习开关后的存储写入。
- 检查结果：源码修改后 git diff --check 退出 0，仅既有 CRLF 转换提示；python -X utf8 -B Tools/verify_swift_integrity.py 退出 0（264 files、3 Xcode targets、0 conflicts、0 unresolved members）；python -X utf8 -B Tools/ci_guardrails.py 退出 0（PASS: guardrails clean (0 warning(s))）。交接由本批作者以 UTF-8 精确追加，追加后读回并再次执行全工作树 git diff --check。
- 未验证项：按约束未运行 XCTest、Swift/Xcode 编译、模拟器或设备验收，静态检查不等于运行时通过。历史 Vault 镜像级联删除只允许可靠关联 ID，禁止按标题或 source 推断。
- 精确下一步：下批先读取本条、最新 status/stat 与一个目标差异，不重复本批置顶学习门控、12:46 根因调查或此前交接修复；仅在输入链路、布局/UI 或个性化范围取得新的充分根因证据时最多修改一个生产文件并运行规定三项检查，否则只读记录，保留全部既有修改与未跟踪文件。

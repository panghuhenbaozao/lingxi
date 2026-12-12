# 灵犀输入法 · 质量提升计划（2026-12-12）

## ✅ 第四轮（21:20）：分批提交已准备好

- **分批方案定稿**：65 个文件（33 个修改 + 32 个新增）全部分进 6 批，没有遗漏，也没有重复。每一批都在“提交到这一批为止”的代码树上做过静态模拟（原始版本从 git 对象里还原），检查跨 target 类型可见性、private 跨文件调用、对后续批次的依赖、删掉的声明是否仍被引用、函数参数标签变化，结果全部为 0。有两处签名变化（`selectCandidate`、`writeKeychain`），调用点都在同一批里。
- **提交脚本**：`分批提交8.1.bat` → `.lingxi_ui_backup/commit_81.ps1`。会检查分支、暂存区和文件清单，跑本地检查后再提交推送。两个文件都不入库。
- **`deploy-worker.yml` 修了 4 处**：删除必然失败的 preview 冒烟；回滚只在真正发布过之后执行，改用 `wrangler rollback`；发布时指定版本号；D1 导出改为记录 Time Travel 书签，并删掉注释里的 Account ID。
- **`.gitignore`**：新增 `Tools/eval/out/`、`.superpowers/` 和提交脚本。
- **8.x 路线图**：`docs/ROADMAP_8x.md`，附 8.1 实施计划，放在第 5 批。
- **不要再用 `推送到GitHub.bat`**：它会 `git add -A` 并直接推到 main。

下面第三轮的批次表已被路线图里的版本替代：CI 配置移到了第 1 批，Worker 单独作为第 6 批。

---

## ⚠️ 第三轮更正（20:50）：工作区状态

和 git index 比对之后发现，前两轮有三处判断说错了：

1. **“已修”的那些项都还没进仓库，也没有编译过。** 现在工作区相对 `9ba0781`，有 33 个已跟踪文件被修改，另有约 30 个新文件没有加入 git，大部分来自今天 15:30–19:16 的审计复核（`docs/superpowers/reviews/2026-12-12-audit-recheck.md`）。`NetworkSessionGate`、`CloudKeyRotationState`、`CandidateTapResolution` 等核心修复都在里面。CI #112 编译的是不含这些改动的旧代码。
2. **`eval.yml` 和 `probe-backend-daily.yml` 根本没进仓库。** 所以每日探测从来没跑过，上一轮说的“明天会自动开 Issue”不成立。引擎评测（`Tools/eval/`、`EvalCorpus/`、`EngineEvalTests.swift`）也从来没在 CI 上跑过，`EvalCorpus/eval_baseline.json` 不存在。
3. **工作区的 `worker.js` 依赖还没加入 git 的 `access.js`。** 如果只提交 `worker.js`，Worker 会构建失败。另外，新的 `deploy-worker.yml` 会在 `CloudflareWorker/**` 推送到 main 后触发生产部署（需要人工批准）。`JWT_SECRET_PROD` 必须和线上现有值一致，否则所有用户会被登出。

**建议的提交顺序**（每批先推到 `feat/8.1-*` 分支，等 CI 绿了再合并）：

| 批次 | 内容 | 为什么这样分 |
|---|---|---|
| 1 | Shared 出网闸门 + 同步/轮换 + 隐私守卫，以及对应的 App 改动、新测试、`ci_guardrails*` | `CloudBackendClient.swift` 同时包含闸门和轮换的改动，没法拆开；门禁规则依赖 `NetworkSessionGate` 已经存在 |
| 2 | 键盘候选点击 / 语音替换 / 工具栏回调（9 个 Keyboard 文件 + `CandidateTapResolution` + `CandidateCommitTests`） | 回调签名跨文件联动，必须一起编译 |
| 3 | 评测体系：`Tools/eval/`、`EvalCorpus/`、`EngineEvalTests.swift`、`eval.yml`、`ENGINE_EVAL_BASELINE.md` | 首次跑出 Swift 基线后，再提交 `eval_baseline.json` |
| 4 | `build-ipa.yml`、`probe-backend-daily.yml`、`.gitignore` | 纯 CI 配置 |
| 5 | Worker：`worker.js` + `access.js` + `dashboard.js` + `wrangler.jsonc` + `deploy-worker.yml` + 契约测试 | 合并就会触发部署，单独放，最后做 |
| 6 | 文档（审计复核、本计划） | — |

`deploy-worker.yml` 的注释里写了 Cloudflare Account ID，属于中等敏感信息，提交前确认是否保留。

---

## ✅ 执行记录（2026-12-12 第二轮，未 commit）

| 计划项 | 状态 | 改动 |
|---|---|---|
| 阶段 0-2 部署清单不入库 | ✅ | `.gitignore` 加 `docs/DEPLOY_CHECKLIST_*.md` |
| 阶段 0-3 probe 失败告警 | ✅（**文件未入库，提交后才会生效**） | `probe-backend-daily.yml`：定时探测失败时自动开 Issue，已有 Issue 则追加评论（新增 `issues: write`） |
| 阶段 1-2 更快拿到 CI 结果 | ✅（部分） | `build-ipa.yml` / `eval.yml`：加 `pull_request` 触发；同分支连续推送自动取消旧运行。没有另拆编译 job |
| 阶段 1-3 本地编译预检 | ✅ | `ci_guardrails.py` 新增两条规则，对应近期失败：① 某个 target 引用了它不编译的类型（如 `SelectionUndoRecord`，#109–#111）；② `KeyboardViewController` 的 `private` 成员被其他 extension 文件调用（如 `invalidateEngineAndCandidateCaches`，#111） |
| 阶段 2-1 控制器只降不升 | ✅ | `KeyboardViewController*.swift` 合计行数棘轮，上限 5,453 |
| 阶段 2-3 零网络门禁 | ✅ | 原来已经拦截 `URLSession(`；这次补上 `URLSession.shared` 和 `NWConnection(`，现有 2 处列入白名单 |
| 阶段 3-3 测试文件上限 | ✅ | 新测试文件上限 800 行；3 个存量大文件锁定在当前行数，只降不升 |
| 验证 | ✅ | 现有仓库零误报；`test_ci_guardrails.py` 21/21 通过（新增 12 个）；3 个工作流 YAML 解析通过 |

**需要你来做：**

1. **部署 Worker 5.2.0**：按 `docs/DEPLOY_CHECKLIST_2026-12-12.md` 执行，需要你电脑上的 wrangler 登录态。
2. **开分支保护**：GitHub → Settings → Rules → Rulesets → New branch ruleset，目标选 `main`，勾选 Require a pull request、Require status checks（`build-and-test`）和 Block force pushes。
3. **提交本轮改动**：见文末文件清单。

**还没做：**

- 拆控制器、性能基线、Dynamic Type、`try?` 清理、拆大测试文件：都要改 Swift，需要编译验证，适合按小 PR 逐个过 CI。
- Git LFS 迁移：会改写仓库历史。
- 真机清单：需要 iPhone。

---

> 依据：本机 `D:\Lingxi` 源码静态扫描、`docs/LINGXI_3.0_DEVELOPMENT_REPORT.md` §0.6 开放问题逐条复核、GitHub Actions 最近 25 次运行记录（#88–#112）、生产 `/api/v1/health` 只读探测。
> 未做：Swift 编译、XCTest、真机运行（本机为 Windows）。

---

## 0. 一句话结论

**代码层面的卫生已经很好，真正拖累质量的是交付流程：功能做得太快，验证跟不上。**
`try!` / `as!` / 空 `catch` / `TODO` 全仓 0 处，`URLSession` 只有 `NetworkSessionGate` 一个出口，单文件 2,000 行门禁有效。但：

| 指标 | 现状 | 说明 |
|---|---|---|
| 生产后端版本 | **5.1.4**（源码 5.2.0） | 今天 health 仍返回用户数、同步数、习惯事件数等计数；按 12-12 部署清单，dashboard 也仍可匿名读取 |
| main 分支 CI 绿灯率（#88–#112） | **7 / 25 = 28%** | 5 次 `feat` 提交**首跑全部失败** |
| 大提交后修到绿灯所需的跟进提交 | Waves 1-6：**7 次**（#97→#104）；8.0：2 次；#109：2 次 | main 实际上被当成编译器用 |
| `KeyboardViewController*.swift` 合计 | 5,114（12-05）→ **5,453 行** | 仍在增长，`HostAdapter`/`InputPipeline`/`CandidateCoordinator` 一个都还没建 |
| 真机验证 | README 自述“Swift 编译、XCTest、签名安装和真机视觉尚待验证” | 宣称远多于证据 |
| 词库体积 | `pinyin.sqlite` **53.6 MB** / 60 MB 门禁 | 余量只剩 6.4 MB；另有 `Tools/data` 约 41 MB 也进了 Git |

---

## 1. 12-05 报告开放问题复核

| # | 问题 | 状态 | 依据 |
|---|---|---|---|
| 1 | P0 线上后端旧版 + 看板匿名可读 | ❌ **仍开放** | 今天 health 仍是 `5.1.4` 并带计数 |
| 2 | P1 键盘控制器上帝对象 | ❌ 仍开放，且变大了 | 5,453 行，未见三个协作对象 |
| 3 | P1 safeMode 只提示不阻断 | ✅ 已修 | `AppState.isSettingsReadOnlySafeMode` 写盘前检查 |
| 4 | P1 改密码轮换可能丢云端数据 | ✅ 已修 | 先用旧钥全量拉取，`undecryptable > 0` 时中止；有可续跑的轮换状态 |
| 5 | P1 远程 http 与 ATS 冲突 | ✅ 已修 | `AIServices` 拒绝公网 http，局域网保留 |
| 6 | P2 零网络测试只是计数器 | ✅ 门禁已补齐 | `URLSession(` 门禁原本就有；第二轮补上 `URLSession.shared` 和 `NWConnection(`。运行时拦截仍要靠 `NetworkSessionGate` |
| 7 | P2 候选点击未先刷新 | ✅ 已修 | `ensureCandidatesFreshBeforeCommit` 已接入候选条路径 |
| 8 | P2 `UserLexicon.lookup` 同步 flush | ✅ 已修 | `lookup` 改为内存叠加 pending |
| 9 | P2 ChinaDirect TLS verify block | ✅ 已补，**需真机确认** | `CloudBackendClient.swift:287` |
| 10 | P2 大测试文件 / L10n | ❌ 仍开放 | `FlagshipFeatureTests` 1,622 行；`L10n.` 只有 16 处调用 |

另外，D8 的键盘 Dynamic Type 仍是 0 处 `UIFontMetrics`（键盘的 `accessibilityLabel` 已有 80 处，有进步）。

---

## 2. 计划（4 个阶段，按收益排序）

### 阶段 0 · 本周（止血，1–2 天）

1. **按 `docs/DEPLOY_CHECKLIST_2026-12-12.md` 部署 Worker 5.2.0**：先配置 `ADMIN_TOKEN`，确认 `JWT_SECRET` 不变，再 `d1 migrations apply`（0001 全是 `IF NOT EXISTS`，可安全执行）。
   - 验收：`python Tools/probe_backend.py` 两个域名全绿；health 版本为 `5.2.0` 且不带计数；`dashboard/overview` 返回 401/403/503。
2. **部署清单不要进 Git**：里面有账号邮箱和 Account ID，仓库是公开的。目前文件未被跟踪，保持这样，或者加进 `.gitignore`。
3. **新增 `probe-backend-daily` 失败告警**：工作流已经有了，确认失败时会通知（邮件/Issue），否则线上漂移还会再发生一次。

### 阶段 1 · 1–2 周（交付闭环，收益最大）

这是根因：本机没法编译 Swift，所以每个大提交都要等 23 分钟 CI 才能发现错误，然后在 main 上连推修复。

1. **main 分支保护**：只能通过 PR 合并，并且 `build-and-test` 必须是绿的。功能统一走 `feat/**` 分支（CI 已经支持）。
2. **拆一个快速编译 job**（约 8–10 分钟）：`xcodebuild build-for-testing` 单独跑，先暴露编译错误；单测和打包放后面。
3. **扩展 `Tools/verify_swift_integrity.py` 的本地预检**：把近 25 次失败里反复出现的错误类型变成静态规则，在 Windows 上提交前就能跑。常见类型有：跨扩展文件的 `private` 可见性、函数签名改了但调用点没改、Shared 类型只有一个 target 能看到（例如 `SelectionUndoRecord`）。
4. **控制提交粒度**：一个 PR 只做一个主题，单次净变更最好不超过约 800 行 Swift。Waves 1-6 那种一次性的大合并，不要再出现。
5. **功能冻结**：在下面的指标达标之前，8.x 不再加新面板或新宏。

**验收指标**：main 绿灯率 ≥ 90%（连续 20 次）；`fix(build|swift|tests)` 类提交占比 < 15%；首跑失败到修复的中位时间 < 1 次提交。

### 阶段 2 · 2–4 周（键盘主链路可测）

1. **拆 `KeyboardViewController`**：按 12-05 报告的设计拆出 `HostAdapter`（只和 `textDocumentProxy` 打交道）、`InputPipeline`（按键 → 组合态）、`CandidateCoordinator`（`CandidateService` + 提交前刷新）。控制器只负责装配。
   - 验收：`KeyboardViewController*.swift` 合计 < 3,000 行；三个对象都有不依赖 UIKit 宿主的单测。
2. **键盘性能与内存进入 CI 基线**：`Perf` 的 signpost 和内存采样已经有了。给冷启动、单键到候选、长拼音解码设阈值，并像 `eval.yml` 对比引擎指标那样对比基线，退化就标红。
3. **零网络门禁升级**：在 `ci_guardrails.py` 加规则，除 `NetworkSessionGate` 和那 2 处列入白名单的 `NWConnection` 外，禁止出现 `URLSession(`、`URLSession.shared`、`NWConnection(`。这样“零网络”就从计数器为 0 变成结构上可证明。
4. **真机回归清单**（每次发版前手测，约 15 分钟）：低内存机型连续打字 10 分钟不发生 Jetsam；开关“完全访问”；无痕模式；横屏；配置交接；ChinaDirect 通道。结果记进 `docs/RELEASE_x_VALIDATION.md`。

### 阶段 3 · 1 个月内（宣称与证据对齐）

1. **README 宣称 ↔ 测试对照表**：把 README 里的“零网络”“数学上读不到”“0ms”等强宣称逐条对应到测试名或真机记录；暂时没有证据的就改用保守措辞。隐私是产品卖点，文案比代码更容易出事。
2. **清理 Shared 里的 191 处 `try?`**：持久化、加密、同步路径上的错误改为 `Redactor` 脱敏后记录或上抛；UI 和解析路径可以保留。
3. **拆大测试文件**：把 `FlagshipFeatureTests`、`V5FeatureTests` 按功能拆成每个 Suite 不超过 400 行，并把这个上限加进 guardrails。
4. **键盘 Dynamic Type**：候选栏和键帽字号接入 `UIFontMetrics`，并设上限，避免撑破布局。
5. **iPad**：要么做适配，要么把 `TARGETED_DEVICE_FAMILY` 改为只支持 iPhone。

### 阶段 4 · 持续（仓库卫生）

1. **`pinyin.sqlite` 和 `Tools/data` 迁到 Git LFS**，或改为构建期生成后放进 Release 资产。词库离 60 MB 门禁只剩 6.4 MB，下一次扩词就会撞线。
2. **`CHANGELOG` 和验收文档分层**：`docs/` 已经有 15+ 份验收和审计报告。保留一个“当前状态”入口（比如本文档），历史报告归档到 `docs/archive/`。

---

## 3. 建议顺序

```
本周      部署 5.2.0 → probe 全绿
第 1-2 周  分支保护 + 快速编译 job + 本地预检 + 功能冻结
第 3-6 周  拆控制器 → 性能基线 → 零网络门禁 → 真机清单
之后      宣称对齐、try? 清理、测试拆分、LFS
```

做完阶段 0 和阶段 1，项目的“可信度”会明显提升。目前最大的风险不是某个 bug，而是：线上跑的不是源码，main 跑不通的时候也说不清哪个版本是好的。

---

## 附：第二轮改动文件

```
M  .gitignore
M  .github/workflows/build-ipa.yml
M  .github/workflows/eval.yml
M  .github/workflows/probe-backend-daily.yml
M  Tools/ci_guardrails.py
M  Tools/ci_guardrails_allowlist.json
M  Tests/test_ci_guardrails.py
A  docs/QUALITY_PLAN_2026-12-12.md
```

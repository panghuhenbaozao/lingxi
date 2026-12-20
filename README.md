# 灵犀输入法 (Lingxi IME)

> **隐私即产品**：键盘未开启「允许完全访问」时无法联网；日常离线候选计算不发起网络请求。**🕶 全局无痕隐私模式** 禁止词库学习、打字统计、草稿与剪贴板历史、新 AI 对话及用量的持久化，并阻止云同步与跨屏接力；**无痕不等于离线**，用户明确触发的 AI 写作 / 边打边译 / 截屏识图，在具备网络权限时仍会向用户配置的接口发送请求（支持端侧 `AIPrivacyShield` 自动脱敏还原）。主 App 不受键盘「完全访问」开关限制。
> 云同步采用端侧零知识加密（**`LXE2`：PBKDF2 端侧主密钥 + AES-256-GCM**）——主密钥只在本机生成、永不出设备，解密全程在端侧完成，服务器无法解密你的词库；跨屏剪贴板接力采用 **`LXRL2:` 端到端加密**（HKDF-SHA256 + AES-256-GCM + 高熵配对令牌 `LXR2.`，Web 控制台浏览器原生 WebCrypto 互通）；本地保险箱采用 `LXV1` + Keychain 随机密钥静态加密，并以 `ConcealedType` 严防机密外泄进 AI 提示词。
> 分析功能（如启用）默认关闭、与登录解耦、只传会话级聚合指标、永不含输入原文，可一键撤回并物理删除。

> **开源承诺（Open Core，不变更声明）**：输入引擎、键盘 UI、同步协议以 **MIT** 许可**永久开源**（本仓库）。
> 云服务控制台与 B 端分析服务为闭源增值部分。此开源边界与许可**承诺不变更**——本项目不会效仿『先开源后闭源』的路线，社区信任高于一切。

一个深度融合开源 **[WowType](https://github.com/Gloridust/WowType)** 核心引擎亮点、**rime-ice 雾凇拼音**、**rime-wubi 五笔 86**、**Hamster 仓输入法**触控交互、**Raycast** 参数化模板、**Cherry Studio** 富文本工作台与 **全民实用离线安全/生活助手** 的原生高性能 iOS 16+ 键盘扩展与 AI 中枢。

---

## 7.1 产品体验改造与个人签名

本轮将主 App 调整为「键盘 / 外观 / 助手 / 常用 / 设置」：试打优先、设置可搜索、手感预设可撤销、助手按任务进入、短语支持搜索与编辑。新安装默认只给输入调优建议；已经保存的自动托管与工具栏偏好不覆盖。

### 账号与 AI 服务改造（当前工作区）

- 「设置」顶部是账号头像、昵称和同步状态；其余四个 Tab 的右上角头像也可打开账号页，未登录显示登录入口。
- 填密钥：**助手 → 添加 AI 服务 → 选服务商 → 粘贴 API Key → 选择模型 → 保存**。地址在表单里直接可见，支持中转和局域网模型。
- 一个服务可保存多个 Key、勾选多个模型并改显示名。当前 AI 卡片可切换服务和模型；任务、技能或单个对话可单独指定模型。
- 键盘 AI 面板的「⇄ 服务 · 模型」按钮可原地切换；生成期间禁用切换。隔离沙盒下需先交接配置，键盘的选择不会自动传回 App。
- 打字统计（第二批）：键盘快捷设置顶部显示「今天 · 本周 · 连续天数」；个人签名隔离时点按即可把统计和 AI 用量带回 App（只含数字）。统计页支持日/周/月/年/全部、趋势、年度热力图、时段、输入方案、个人记录、月度与年度回顾、CSV 导出和按日期清除。
- AI 用量与余额：按服务、模型、任务查看调用次数、Token 与参考费用；可设总预算和单个服务预算；DeepSeek 官方地址和 OpenRouter 可查询余额或额度，中转地址不查询。详见 [第二批验收记录](docs/STATISTICS_ACCOUNTING_VALIDATION.md)。
- 本地仅执行静态检查与 Python 回归。Swift 编译、XCTest、签名安装和真机视觉尚待验证，不能把现有 IPA 当成本次产物。详见 [第一批验收记录](docs/AI_SERVICES_VALIDATION.md)。

### 个人证书的可用路径

- 工程仍为一个主 App + 一个键盘扩展，不新增签名 App ID，不要求付费开发团队才能使用基础离线输入。
- 添加键盘后长按地球切换即可离线打字；不需要登录、AI Key、照片、位置或麦克风权限。
- 当前签名提供可用 App Group 时直接共享设置；没有共享目录时，进入 App 的「配置交接」。复制本机配置后，90 秒内在键盘快捷设置中使用系统粘贴按钮接收，再返回 App 确认。也可以复制接收回执手动确认。
- 本机交接无需登录和联网，但跨沙盒粘贴需要完全访问。口令可能含密钥，不要发到聊天或分享给别人。
- 只有收到匹配回执才显示「键盘已确认接收」；复制成功、未知权限和真正接收分开显示。App 修改后需重新传递，键盘内调整可直接作用于自身。
- 交接携带全部 AI 服务及密钥，AI 服务列表以 App 为准，整体替换键盘里的服务；设置、主题/背景、短语、常用语、名片及最多最近 40 篇记忆笔记继续合并，不删除键盘已有的其他资料。不通过配置口令传递普通剪贴板历史与统计。
- 证书有效期、安装是否被系统接受、续签和设备信任由签名工具与 iOS 管理。重签尽量保留 Bundle ID，卸载或换标识前备份。

构建流程增加 `Tools/verify_ipa.py`，检查双目标、版本/回调、可执行文件和离线资源。**它不验证证书或真机安装。** 真实键盘手感、语音限制、签名后运行以及 Swift 编译仍需要 macOS/Xcode 与实际 iPhone 验证。

完整路线与验收：[产品改造计划](docs/PRODUCT_REBUILD.md) · [本轮实施记录](docs/superpowers/plans/2026-11-29-personal-signing-product.md) · [设计规范](DESIGN.md)。

---

## 核心特性全景

### 1. WowType 级本地解码引擎 v5（92/92 核心回归 + 66/66 WowType 官方 `regress.tsv` 100% 通过）
- **40 万级现代化离线词库**：集成 **408,728 条雾凇现代中文词条**（融合热词、`tatoeba-freq` 口语词频与脏词过滤）+ **206,144 条二元搭配** + **22,370 条英文词库 (`melt_eng`)** + **93,515 条五笔 86 码表** + **38,460 条部件拆字** + **35,907 条五笔画反查** + **20,000 条滑行输入几何索引桶**；SQLite 采用 `SQLITE_OPEN_FULLMUTEX` + `NSRecursiveLock` 并发安全封装与 8KB APFS 对齐页（约 51 MB），完整支持 `didReceiveMemoryWarning()` 内存自保防 Jetsam 闪退。
- **9 种输入方案 + 5 套高阶布局皮肤包**：26 键全拼 + **全部 7 种主流双拼**（小鹤/自然码/微软/搜狗/智能 ABC/紫光/拼音加加）+ **五笔 86** + **T9 九宫格**（含左侧独立音节锁定栏）+ 可选 **顶部独立数字行**；内置 5 套布局专属快捷条（标准 / 开发者 / 写作 / 财务 / 极简）。
- **26 键中英文滑行输入 + U 模式生僻字拆字/笔画反查**：滑行荧光轨迹解码支持中英双语（按一次 `⌫` 整段撤销）；`u`/`U` 模式支持部件拆字（`ushuishuishui→淼`）与五笔画反查（`uhspn→木`）并实时标注读音。
- **OpenCC 词组级三变体简繁引擎 + 上下文重排**：支持大陆标准 / 台湾惯用词 / 香港繁体精准词组转换（如 `软件→軟體`、`内存→記憶體`），并结合宿主上下文语义重排候选词。

### 2. 全民高频实用效率与离线安全守护（纯端侧 · 零联网 · 无需云端推理）
- **🛟 草稿防丢黑匣子 (`DraftRecoveryStore`)**：24 小时纯本地自动留底最近 15 段 ≥18 字长输入（续写自动原地覆盖不重复，密码框/无痕模式/强密码/L1 敏感信息零采集、永不上云），切 App 杀后台或网页刷新清空后在键盘「草稿」页 1 秒捞回。
- **🧼 分享链接去追踪 · 防社死净链器 (`LinkPrivacyCleaner`)**：复制即自动剥离 B 站/小红书/抖音/淘宝/知乎/YouTube 55+ 追踪与账号暴露参数（如 `appuid`/`vd_source`/`sec_uid`/`spm_id_from`/`utm_*`，精准保护小红书 `xsec_token`），键盘复制横幅 1 点 `🧼 净链` 并支持 `/cleanurl` 离线斜杠宏。
- **🪪 个人速填名片夹 + 万能地址/开票拆解 (`PersonalFillCardWallet` & `SmartInfoParser`)**：既可把刚复制的一整段收件地址、企业开票抬头或会议通知拆出 **`填姓名` `填手机` `填地址` / `填抬头` `填税号` `填开户行` `填账号`** 单字段速填，也能 1 键存入个人名片夹，支持键盘「名片」页点填及 **`vdz`/`vkp`/`vmp`/`vcp`/`vshuihao`** 候选栏秒调。
- **🧊 发前冷静室 · 情绪防冲动温度计 + 🚨 9 类防诈避坑雷达 (`CommunicationGuardEngine`)**：争执上头时键盘顶栏即时柔和弹出 **`🔥 语气偏冲，发前先冷静 3 秒？[🧊 保底线降火]`**；复制百万保障扣费、屏幕共享、套取验证码、刷单等 9 类高危话术时实时标红预警。
- **📢 发帖防限流 / 广告法违禁词雷达 (`OfflineTextLinter` & `/checkpost`)**：本地即时离线检测小红书/抖音/闲鱼极限词与站外导流敏感词，提供红绿 Diff 与一键自然合规平替。
- **🗣️ 0 门槛高情商离线话术口袋 (`SocialScriptBank`)**：覆盖拒绝、催促、道歉、祝福、职场与租房闲鱼 6 大场景 × 4 种语气精选模板，无需 API Key 也能在键盘「话术」页 1 点直发。
- **🧰 `v` / `V` 万能生活与财务速算引擎 v4**：
  - **财务生活速算**：房贷等额本息月供 `vdk100/30/3.5`、月薪换算日/时薪 `vsx15000`、AA 聚餐分摊 `vaa368/4`、购物折扣立省 `v299z85`、BMI 评估 `vbmi175/68`、日期倒计时 `v2027-01-01`、9 币种离线速估 `v100usd`/`v10000jpy`、加密随机强密码 `vpw16` 与财务大写 `v12800rmb`。
  - **单位换算与极客工具**：`v+3d`/`v-7d`/`vmingtian` 相对日期、`v180cm`/`v65kg`/`v38c`/`v10km`/`v100ping`/`v1.5gb` 精准换算、`vts` 时间戳、`vuuid` 随机 UUID。
- **✨ 选区原地包裹与大小写转换 + ⏳ 验证码 15 分钟阅后即焚 + 剪贴板多选拼段上屏 + 👴 长辈大字关怀模式**：选中文字后顶栏一键套 `「」`/`《》`/`（）`/`“”`/`**粗**` 或切换 `Aa` 大小写；未置顶验证码超时自动清理，键盘支持多选碎片一键拼段上屏；1 键开启 22pt 超大字长辈关怀与选词轻声语音播报（关闭自动还原原配置）。
- **🎙️ 离线即时口述去口水清洗器 (`VoiceTranscriptCleaner`)**：自动折叠口误自纠、清理语境安全填充词并做盘古排版，支持红绿 Diff 对照。
- **🕶 全局无痕隐私模式 & 7 项系统级 Siri / 快捷指令 (`AppIntents`)**：开启后键盘顶栏常驻醒目 **`🕶 无痕`** 徽标（1 点即退），期间零学习、零统计、零草稿留底、零剪贴板留痕、零 AI 历史落盘。

### 3. Hamster 仓式触控交互 + 表情语义快筛 + 16 键专业文本编辑台
- **18 种仓式按键上下划动动作命令 (`#command`)**：支持 `#firstChar`、`#lastChar`、`#paste`、`#undo`、`#clear`、`#cursorLeft`、`#cursorRight`、`#toggleLang`、`#toggleTrad`、`#aiPanel`、`#aiPolish`、`#ai3v`、`#lintFix`、`#translate`、`#date`、`#time`、`#newline`、`#incognito` 等划动动作及 12 组成对括号智能入内/越过/连删 (`PairedBracketHelper`)。
- **16 键专业光标与排版编辑台 (`TextEditingPadView`)**：十字方向键、行首/行尾、向后/向前删、按词删、撤销、隐私安全粘贴、一键离线排版、一键离线脱敏、简繁切换。
- **270+ 词条 Emoji 实时联想 + 语义快筛栏**：全拼/双拼/九键/五笔均支持句尾词 Emoji 联想，键盘表情面板新增 **全部 / 情绪 / 手势 / 职场 / 美食 / 祝福 / 动物** 一键快筛条。

### 4. 三协议流式 AI 写作中枢（Obsidian 风格双链自学习记忆库 + AI 调优托管 + 10 大专业工作室）
- **🕸️ Obsidian 风格「LLM Wiki」双链自学习记忆库与 AI 调优托管 (`AICognitiveMemoryDB` + `ObsidianMemoryVaultEngine` + `AIAutopilotController` + `ObsidianVaultGraphView`)**：参考 Obsidian + Zettelkasten + A-MEM 架构，在主 App 与键盘扩展共享的受 iOS 系统文件保护（`completeUntilFirstUserAuthentication`）本地 SQLite 库（`ai_cognitive_memory.sqlite`）中持久化原子常青笔记（`index / wiki / persona / habits / inbox`）、双向 `[[Wikilinks]]` 知识图谱与 `log.md` 演化日志；使用你填写的任意大模型 API 自动将打字习惯、高频词汇、对话偏好与自述拆解为带 YAML Frontmatter 的双链笔记（并可在日常采纳 AI 输出后静默自进化），每次 AI 调用实时执行 **2-Hop 图谱 Graph-RAG 按需召回 + Ebbinghaus 记忆强化**，支持交互式关系图谱点选跳转与一键导出 Obsidian `.md` 整库；同时在 26 项安全打字功能白名单内提供建议（默认 `.suggest`）或用户授权后的全权托管调优（全透明审计、支持 1 键撤回，密码框与无痕模式零入库）。
- **三协议原生直连 + 自动容灾切换 + 隐私脱敏护盾**：支持 **Google Gemini**（`store=false`）、**OpenAI 兼容接口**（DeepSeek / Qwen / OpenAI / 反代）与 **Anthropic Claude** 原生协议；支持 402/429/5xx 零正文瞬时自动切备用档案，发往外部模型前自动脱敏手机号/身份证/银行卡/密钥并流式无感还原。
- **10 大 AI 专业工作室**：
  - **多话题富文本工作台 (`AIWorkbenchSheet`)**：Cherry Studio 级原生 Markdown 渲染（标题、要点、引用、带一键复制的围栏代码块）+ 策略参谋 + 模型盲测竞技场。
  - **多模型圆桌议会 (`AIMultiModelCouncilView`)**：2–4 席并发流式推理 + 主席融合裁决 + 逐席红绿 Diff。
  - **Raycast 级参数化指令模板 (`AIParameterizedRunnerView`)**：支持 `{{变量|选项1,选项2}}` / `{{变量=默认值}}` 与魔术上下文变量，可固化安装进键盘。
  - **文风 DNA 克隆与 PDF/TXT/MD 知识卡 (`AIStyleAndContextView`)**：原生 `PDFKit` 提取多页 PDF 并智能切片为端侧 RAG-Lite 知识卡，按沟通场景自动检索 Top-4 注入。
  - **发前冷静室与离线质检仪**、**多步 AI 流水线**、**语气微调与红绿 Diff**、**多语种翻译工作室**、**写作拆解工作室**、**Token 账本与成本估算**。
- **键盘内 AI 极速闭环**：支持 `@ai` / `/lint` / `/mask` / `/trad` / `/3v` 内联斜杠宏、多草稿切换 (`‹ 1/3 ›`)、生成后 1 键追问与微调（`更短 / 更礼貌 / 更口语 / 更犀利 / 扩写 / 译英`）、14 语种实时边打边译与截屏识图。

### 5. 单生产后端（Cloudflare Worker + D1）与 E2EE 跨屏接力
- **单一生产后端 + 本地契约参考**：默认云端生产服务为无服务器边缘架构（`CloudflareWorker/src/worker.js` + D1 + `dashboard.js`）；`Server/lingxi_server.py` + `Server/dashboard.html` 作为本地契约测试参考与可选自托管实现，支持 `ADMIN_TOKEN` 鉴权、滑动窗口限流与自动备份演练。
- **浏览器原生 WebCrypto `LXRL2:` 跨屏接力**：高熵配对令牌（`LXR2.`）免登录秒传，6 位码仅作界面识别而非密钥，手机端与电脑浏览器端到端加密互通，中继服务器全程仅见密文。
- **可插拔三同步实现**：离线 Noop / 局域网 `NWListener` + `ChaCha20-Poly1305` 直连 / 云端 `LXE2` 零知识同步。详见 [全栈架构说明书](docs/ARCHITECTURE_AND_BACKEND.md)。

---

## 文档索引

- [隐私与数据流](docs/PRIVACY.md) · [安全策略](SECURITY.md) · [更新日志](CHANGELOG.md) · [贡献指南](CONTRIBUTING.md) · [设计规范](DESIGN.md) · [3.0 发展报告](docs/LINGXI_3.0_DEVELOPMENT_REPORT.md)

```bash
# 启动本地云端后端服务与可视化 Web 控制台 (访问 http://127.0.0.1:8787/dashboard)
python3 Server/lingxi_server.py --host 127.0.0.1 --port 8787
# 运行后端全规格自检测试与备份恢复演练
python3 Server/lingxi_server.py --self-test
python3 Server/lingxi_server.py --backup-drill
```

---

## 构建与安装（支持免 Mac 云端打包）

### 方式 A：GitHub Actions 云端打包 `.ipa`（Windows + SideStore / AltStore 侧载）

1. 将本 `Lingxi` 目录推送到你的 GitHub 仓库（私有或公开均可）。
2. 打开仓库 **Actions -> Build & Test Lingxi iOS IPA**，点击 **Run workflow**（`main`、`master` 和 `feat/**` 的 `push` 也会自动触发；只有主分支更新 Release）。
3. macOS runner 会先跑完 `Tools/verify_swift_integrity.py`、`Tools/engine_prototype.py`（92/92 + 66/66 WowType 官方回归集）与 Xcode `LingxiTests` 全量单元测试，随后上传 `Lingxi-unsigned-ipa`。
4. 下载并通过 **SideStore / AltStore** 安装到 iPhone；[AppGroup.swift](Shared/AppGroup.swift) 已内置适配侧载生成的 `ALTAppGroups`（全工程严格维持 2 个 App ID，兼容免费 Apple ID 3 App ID 上限）。

### 方式 B：Mac 本地 Xcode 编译

```bash
brew install xcodegen
cd Lingxi
xcodegen generate
open Lingxi.xcodeproj
```

为 `Lingxi` 和 `LingxiKeyboard` 选好 Apple ID **Team** 后连接 iPhone 按 `Cmd + R` 运行。

> 注意：`project.yml` 中 `DEVELOPMENT_TEAM` 默认为空（CI 未签名构建无需设置）。本地真机运行或自行签名打包时，请先将其改为你的 Apple Developer Team ID，或在 Xcode 的 Signing & Capabilities 中直接选择 Team。

## 开源致谢与数据许可

- **Engine Design, Shuangpin / Wubi 86 Logic, Hotwords, Emoji Mapping & Regression Suite**: [Gloridust/WowType](https://github.com/Gloridust/WowType) (MIT / Apache-2.0)
- **Chinese & English Dictionary**: [iDvel/rime-ice](https://github.com/iDvel/rime-ice) (GPL-3.0)
- **Wubi 86 Table**: [rime/rime-wubi](https://github.com/rime/rime-wubi) (LGPL-3.0)
- **Spoken Frequency Blending Data**: [Tatoeba](https://tatoeba.org/) (CC BY 2.0 FR)

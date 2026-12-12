# 灵犀输入法引擎评测基线

> 目标：把「打字聪明程度」量化，拿到**基线数字**。本步**只测量，不改排序、不改语言模型**。
> 用户主用 26 键全拼，最痛的是整句不准、学得不准、冷启动/延迟，故全拼为第一优先级。
>
> **本版已修正三处会让数字失真的问题**（选词偏移、错拼未生效、数据泄漏），并重跑了全量基线，
> 修正前后差异见 §5.3。

## 1. 可行性调查

### 1.1 引擎能否抽成 Swift Package

`Keyboard/Engine/*.swift`（12 个文件，约 4,570 行）的 import 分布：

| 框架 | 用于 | 是否 Apple 专有 |
|---|---|---|
| Foundation | 全部引擎文件 | 否（corelibs-foundation 可用） |
| SQLite3 | `PinyinEngine.swift`、`PinyinEngine+AuxiliaryModes.swift`（及 Shared 的 `UserLexicon`） | 否（系统 C 库） |
| CoreGraphics | 仅 `GlideTypingDecoder.swift`（滑行输入几何） | 是（Apple） |
| AVFoundation / UIKit / WebKit | 仅 `WebKitAudioCaptureEngine.swift`（语音/音频） | 是（Apple） |

引擎解码的**实际依赖闭包**（`PinyinEngine`、`CandidateService`、`SmartCandidateHelper`、`PinyinSegmenter`、
`PinyinSyllables`、`PinyinEngineTypes`、`SupplementLexicon`、`ContextualReranker`、`KeyboardCompositionState`、
`IdlePredictionContext`、`PinyinEngine+AuxiliaryModes`，以及 Shared 的 `LingxiSettings`、`CustomWordStore`、
`AppGroup`、`UserLexicon`、`GeoLocationContext`、`LexiconTSVParser`）**只需要 Foundation + SQLite3**。
Shared 全树里的 Apple 专有框架（CryptoKit / UIKit / SwiftUI / Vision / Network / NaturalLanguage / Security / QuartzCore）
**都不在引擎依赖闭包内**（分布在 AI、备份、同步、截图等模块）。

结论：抽 Swift Package 在技术上可行，但需排除 `WebKitAudioCaptureEngine.swift`（音频/UI），
并给 `GlideTypingDecoder.swift` 的 CoreGraphics 加 `#if canImport(CoreGraphics)` 或桩。

### 1.2 本机工具链

- `swift --version`：**未安装**（Windows 无 Swift 工具链）。
- Python 3.12.10 可用；`pypinyin 0.55.0`、`sqlite3`（3.49.1）可用；`opencc-python-reimplemented` 已安装。

### 1.3 三条路线结论

- **A（推荐，权威数字来源）**：在 CI macOS runner 上跑评测。**无需抽 Package、无需改任何已有 Swift 源文件**——
  `LingxiTests` target 已经把 `Keyboard/Engine`、`Shared`、`Keyboard/Resources/pinyin.sqlite` 全部编进测试 bundle
  （见 `project.yml` 的 `LingxiTests` sources）。只需**新增一个 XCTest 评测类** `Tests/EngineEvalTests.swift`，
  用仓库相对路径读取 `Tools/eval/out/inputs.tsv`，即可在真实 Swift 引擎上跑全量评测。本方案零源码改动、零 Package 改动。
- **B（本机 Windows 跑 Swift）**：**不可行**。本机无 Swift 工具链；Windows 版 Swift 尚处实验阶段，
  且 `import SQLite3` 的 C 库链接在 Windows 上不可靠。本地只能跑 Python 原型。
- **C（原型 vs Swift 差异）**：`Tools/engine_prototype.py`（1,190 行）是 Swift 引擎的忠实 Python 复刻，
  但**冻结于 2025-11-22**，落后于 Swift v4（缺中英数混输直出、滑行、更多错拼路径等）。
  对齐成本：**中等**——核心分词/beam/二元逻辑一致，差异集中在 v4 新增特性。
  因此原型数字**仅作本地参考**，权威数字以 Swift CI 为准，报告中明确标注两者差异。

> 若未来要把评测搬出 XCTest（如独立可执行），抽 Package 的改造清单见 §7。

## 2. 语料

- **来源**：Tatoeba 中文（cmn）句子，**CC BY 2.0 FR**（项目已在用，见 `Tools/data/wowtype/tatoeba-freq.tsv`）。
  原始 89,381 行，下载与 sha256 见 `EvalCorpus/LICENSES.md`。
- **构成**：**4,100 句**，四类分开存放，每类一个 TSV（`句ID<TAB>句子`）：

| 文件 | 类别（如实描述） | 句数 |
|---|---|---|
| `EvalCorpus/chat.tsv` | 聊天口语（Tatoeba cmn） | 2,000 |
| `EvalCorpus/work.tsv` | 工作（Tatoeba cmn 关键词子集） | 700 |
| `EvalCorpus/news.tsv` | 新闻（**Tatoeba cmn 关键词子集，非真实新闻**） | 700 |
| `EvalCorpus/tech.tsv` | 技术（**Tatoeba cmn 关键词子集，非真实技术**） | 700 |

- **处理**（`Tools/eval/build_corpus.py`）：繁转简（opencc）→ 清洗（汉字数≥2、汉字占比≥0.5、句长 2–60）→
  过滤英文/数字过多 → 去重 → 关键词分类 → **译名降采样** → 按 (类别, 句长桶) 分层抽样。
- **句长桶**：短 2–6、中 7–15、长 16+。

### 2.1 代表性与译名降采样

Tatoeba cmn 是众包**翻译腔短句**，大量出现音译人名（汤姆/玛丽/约翰…）。初版 chat 类译名占比 7.6%。
已加入**译名降采样**：含常见音译人名的句子每类封顶 5%，缺口用非译名句补足。降采样后各类译名占比统一为 5.0%。

### 2.2 补充来源尝试（新闻/技术真实文本）

按要求尝试寻找许可清楚、本机可下载的补充来源，结果**均不可行**：

- **中文维基 dump（CC BY-SA）**：`dumps.wikimedia.org` 可达，但全量 zhwiki dump 为多 GB 级，本环境无法下载处理；
  `zh.wikipedia.org` 的 API/正文**连接超时被墙**，无法按篇拉取。
- **HuggingFace 中文数据集**：`huggingface.co` 可达，但数据集搜索接口返回空，未找到可直接下载且许可明确的中文新闻/技术语料。

**结论**：`news`/`tech` 仍为 **Tatoeba 关键词子集，代表性有限**，不代表真实新闻/技术文本分布。
其数字仅反映"比口语更正式的用词"维度，谨慎解读。类别名已在文件与报告中如实标注。

## 3. 数据污染核查与保留集

### 3.1 核查结论

`Tools/build_dict.py` 在构建 `pinyin.sqlite` 时，`apply_wowtype_curations()` 融合了
`Tools/data/wowtype/tatoeba-freq.tsv`——那是**从 Tatoeba cmn 句子统计出的词频（≥2 字词）**，
**不是整句**。而本评测语料 `EvalCorpus/` 的句子**也来自同一批 Tatoeba cmn 句子**。

因此评测句子里的词，在现有词库中已带有从这些句子统计出的**先验词频权重**，存在**词级数据泄漏**
（非整句泄漏）。用当前词库直接评测这些句子，数字**偏乐观**，不能完全代表对未知文本的泛化。

### 3.2 已做的隔离（不改 build_dict.py）

- **保留集**：`EvalCorpus/` 全部句子 ID 固定写入 `Tools/eval/heldout_ids.txt`（4,100 个）。
- **过滤函数**：`Tools/eval/heldout.py` 提供 `load_heldout_ids / is_heldout / filter_sentences / filter_lines`，
  供后续 Kneser-Ney 训练脚本调用。
- **说明**：`Tools/build_dict_heldout_note.md`（紧邻 `build_dict.py`）写明泄漏事实与训练必须排除保留集的要求。
- **彻底消除泄漏**需用"排除保留集后的语料"重新构建词库（下一步工作，本次只测量、不改词库）。

## 4. 输入串生成

`Tools/eval/gen_inputs.py` 对每句生成 5 种方案输入串，输出 `Tools/eval/out/inputs.tsv`
（列：句子 / 类别 / 方案 / 输入串 / 句长桶 / 混淆类型 / 音节长度序列），共 **19,960 行**。

| 方案 | 说明 |
|---|---|
| `quanpin` | 全拼（首要） |
| `jianpin` | 简拼（每音节首字母） |
| `xiaohe` | 小鹤双拼（映射表复用项目原型，保证与引擎分词一致） |
| `t9` | 九键数字串（全拼逐字母映射 2–9） |
| `quanpin_fuzzy` | 带错拼的全拼：z/zh、c/ch、s/sh、n/l、in/ing、en/eng、相邻键误触、漏字母 |

**多音字**：pypinyin 短语词典按词选读音，已人工抽查（多少/地方/东西/结果/故事/长大等均正确），
逐句读音存 `Tools/eval/out/pinyin_spotcheck.tsv`。输入串不含标点。

### 4.1 选词偏移修正（关键）

**旧版缺陷**：`音节长度序列` 列只写了全拼的每音节长度，但各方案每音节键长不同
（简拼=1、小鹤=2、错拼会改变音节长度如 shao→sao）。评测器用全拼长度去切小鹤/简拼/错拼的剩余输入，
导致**选词模拟的输入偏移算错**，xiaohe/jianpin/fuzzy 的完成率与平均选词是假象（Top-1 是整串解码，不受影响）。

**修正**：`gen_inputs.py` 现在为**每行输出该方案自己的**每音节输入长度列；并加**自检**——
按该列逐音节切分输入串、拼接，必须等于输入串，否则报错退出。19,960 行自检全部通过。
`evaluate_py.py` 与 `EngineEvalTests.swift` 均直接读取该列，并各自加了同款自检。

### 4.2 错拼 100% 生效

**旧版缺陷**：按句序轮转混淆类型，但句子里可能没有该类型可变形的音（如标了 zh_z 却没有 zh），
错拼行与全拼完全相同，污染 fuzzy 指标。

**修正**：`pick_fuzzy()` 按句序轮转起始类型，取**第一个至少有一个音节可变形**的类型施加；
若所有类型都无可变形的音，则**跳过该句错拼行**。保证 fuzzy 行 **100% 与全拼不同**（实测 0 行相同）。
各混淆类型行数写入 `Tools/eval/out/inputs_manifest.json`。

## 5. 评测器与指标

`Tools/eval/evaluate_py.py`（原型）与 `Tests/EngineEvalTests.swift`（Swift，权威）**输出同一 JSON schema**，
按 类别 × 方案 × 句长桶 分组。指标定义：

- **Top-1 整句首选率**：整串解码后 `candidates[0].word` == 目标句（去标点、仅汉字）。
- **Top-5 命中率**：目标句出现在前 5 个候选里。
- **平均选词次数**：最长匹配分段选词模拟——每步在剩余输入上解码，取**最长的、是剩余目标前缀**的候选上屏，
  计数到拼完；无法拼出时记 `len(目标汉字)+1`（最坏逐字）并计入 `completion=false`。
- **完成率**：能否仅凭候选词完整拼出目标句。
- **延迟 p50/p95**：单次整串解码耗时。

**设置**（冷启动）：`userLearningEnabled=false`、`bigramPredictionEnabled=true`、`typoCorrectionEnabled=true`，
并开启与错拼对应的 fuzzy 开关（zhZ/chC/shS/nl/enEng/inIng）。

### 5.1 如何拿 Swift 权威数字

独立 workflow `.github/workflows/eval.yml`（**不触碰 `build-ipa.yml`**）：`macos-15-intel` 上 `xcodegen generate` 后，
用 `xcodebuild test -only-testing:LingxiTests/EngineEvalTests/testEngineEvalBaselineSweep` 带 `LINGXI_EVAL_FULL=1`
跑全量评测，产出 `metrics_swift.json/md` 上传 artifact，再用 `Tools/eval/compare_baseline.py`
与已提交基线 `EvalCorpus/eval_baseline.json` 对比，**退化即标红**。测试类默认 `XCTSkip`，不影响现有套件。

## 6. 基线数字（修正后）

### 6.1 本地原型基线（Python，**参考值**）

> 引擎：prototype-py，冻结于 2025-11-22，落后于 Swift v4。**权威数字以 Swift CI 为准**。
> 评测行数：19,960。完整数据见 `Tools/eval/out/metrics_prototype.json`。

**总体**：Top-1 **0.273**，Top-5 **0.297**，完成率 **0.668**，平均选词 **6.78**，延迟 p50 **4.38ms** / p95 **80.1ms**。

**按方案（修正后）**：

| 方案 | n | Top-1 | Top-5 | 完成率 | 平均选词 | p50(µs) | p95(µs) |
|---|---|---|---|---|---|---|---|
| quanpin | 3992 | **0.523** | 0.553 | **0.988** | **3.03** | 5470 | 18780 |
| xiaohe | 3992 | 0.525 | 0.555 | **0.993** | **2.98** | 525 | 2076 |
| t9 | 3992 | 0.277 | 0.323 | 0.841 | 5.53 | 49618 | 146304 |
| quanpin_fuzzy | 3992 | 0.020 | 0.023 | 0.196 | 11.46 | 2646 | 7984 |
| jianpin | 3992 | 0.020 | 0.028 | 0.321 | 10.89 | 5637 | 19883 |

**按类别（全方案混合）**：work Top-1 0.300 / chat 0.279 / tech 0.261 / news 0.239。

**全拼按句长桶（「整句不准」的核心靶点）**：

| 类别 | 短句 Top-1 | 中句 Top-1 | 长句 Top-1 | 长句完成率 | 长句平均选词 |
|---|---|---|---|---|---|
| chat | 0.653 | 0.532 | **0.226** | 0.976 | 6.59 |
| work | 0.778 | 0.630 | **0.345** | 0.994 | 5.44 |
| tech | 0.672 | 0.572 | **0.344** | 0.973 | 6.38 |
| news | 0.720 | 0.554 | **0.281** | 0.964 | 7.10 |

> **关键发现**：全拼 Top-1 随句长骤降——短句 0.65–0.78，长句仅 0.23–0.35。
> 但长句**完成率仍≈0.96–0.99**，说明长句不是"打不出"，而是"首选不整句、需要多选几次词"（长句平均选词 5.4–7.1 次）。
> 这是「整句不准」的量化体现，也是语言模型改进的首要靶点。
> **错拼（fuzzy）是最大短板**：修正后 Top-1 仅 0.02、完成率 0.196——因为现在错拼 100% 真实生效，
> 引擎对真实错拼的纠错能力很弱，这是下一步错拼专项的直接依据。

### 6.2 Swift 权威基线

首次 CI 跑通 `eval.yml` 后，从 artifact 取 `metrics_swift.json`，填入上表并存为 `EvalCorpus/eval_baseline.json`，
此后每次 push 自动对比、退化标红。**（本机无 Swift 工具链，Swift 数字待 CI 首次运行产出。）**

### 6.3 修正前后差异（重点）

> 修正前为含选词偏移 + 错拼未生效的旧数字；修正后为修正后数字。quanpin/t9 本就正确，基本不变。

| 方案 | 指标 | 修正前 | 修正后 | 变化原因 |
|---|---|---|---|---|
| xiaohe | 完成率 | 0.580 | **0.993** | 选词偏移：旧用全拼长度切双拼，切错位置 |
| xiaohe | 平均选词 | 7.17 | **2.98** | 同上 |
| jianpin | 完成率 | 0.029 | **0.321** | 选词偏移：旧用全拼长度切简拼 |
| jianpin | 平均选词 | 12.39 | **10.89** | 同上 |
| quanpin_fuzzy | Top-1 | 0.210 | **0.020** | 错拼未生效：旧大量 fuzzy 行与全拼相同，虚高 |
| quanpin_fuzzy | 完成率 | 0.450 | **0.196** | 同上 |
| quanpin_fuzzy | 平均选词 | 9.25 | **11.46** | 同上 + 偏移 |
| quanpin | （对照） | 0.523 / 0.989 / 3.05 | 0.523 / 0.988 / 3.03 | 本就正确，语料微调后几乎不变 |
| t9 | （对照） | 0.281 / 0.837 / 5.60 | 0.277 / 0.841 / 5.53 | 本就正确（t9 与全拼同长） |

> **结论**：修正后，全拼与小鹤是引擎的强项（完成率≈0.99）；**错拼纠错是最大短板**（Top-1 0.02），
> 其次是**长句整句首选**（长句 Top-1 0.23–0.35）。这两个是下一步主攻方向。

## 7. 语言模型现状诊断（sys_bigrams）

`Tools/eval/bigram_diagnose.py` 统计打包词库 `Keyboard/Resources/pinyin.sqlite`（52MB）的 `sys_bigrams` 表。

- **规模**：206,144 行，31,502 个不同 prev。
- **bonus 分布**：0.9914 ~ 2.9139，中位 1.5484，均值 1.5493；≥2.0 有 10,621 条，≥2.5 仅 61 条；不同取值 11,158 个。
- **公式**：`bonus = min(3.2, 0.40 * log10(1 + weight_sum))`，`weight_sum` 是**词条拆两半后同切分的权重之和**
  （`Tools/build_dict.py:490` `mine_sys_bigrams`，**非语料统计**）。每个 3–8 字词只贡献一个二元。

**并列同分比例**：

| 窗口 | prev 数 | Top-1 并列占比 | 窗口内任一并列占比 |
|---|---|---|---|
| Top-5 | 7229 | 0.8% | 4.2% |
| Top-10 | 4011 | 0.6% | 10.3% |
| Top-15 | 2807 | 0.5% | **17.8%** |
| Top-128 | 176 | 1.1% | **97.7%** |

> Top-1 并列少，但**深层并列极多**（Top-15 窗口 17.8%、Top-128 97.7%）。引擎 `ORDER BY bonus DESC`，
> 同分排序由 SQLite 返回顺序决定，**不稳定、不可复现**。

**不合理高权重搭配**（回溯来源词条，确认是"长词拆两半"产物）：

| 搭配 | 来源词条 | 问题 |
|---|---|---|
| 明天 → 科技 | `明天科技` | 「明天」最高频后继竟是「科技」 |
| 我们 → 党 | `我们党` | 「我们」第 11 位后继是「党」 |
| 时候 → 未到 | `时候未到` | 「时候」仅 3 个后继，Top-1 是「未到」 |
| 觉得 → 奇怪/好笑/苦/酷 | `觉得奇怪`等 | 「觉得」后继被低频动宾词占位 |

> **诊断结论**：sys_bigrams 是词库词权派生的代理统计，非语料频率，无平滑/回退，bonus 饱和于 3.2，
> 深层同分严重且排序不稳定。这是换成语料训练的 Kneser-Ney 二元/三元模型的直接依据。

## 8. 下一步建议

1. **语言模型重训**：用真实中文语料训练 **Kneser-Ney 平滑的二元/三元模型**，替换 `sys_bigrams` 的词权代理。
   **必须用 `Tools/eval/heldout.py` 排除保留集句子**，并用排除后的语料重建词库以彻底消除泄漏。
   目标：长句 Top-1 从 0.23–0.35 抬升，消除「明天→科技」类伪搭配，同分排序可复现。
2. **错拼专项（最高优先）**：修正后 fuzzy Top-1 仅 0.02、完成率 0.196，是最大短板。
   优先补 z/zh、n/l、前后鼻音的模糊检索与候选回填，纳入基线对比。
3. **剪枝目标 10–20MB**：当前 `pinyin.sqlite` 52MB（CI 上限 60MB）。换 LM 时同步剪枝
   `wubi`（93,515）/`chaizi`（38,460）/`strokes`（35,907）等非拼音主路径表，压到 10–20MB，指标不退化。
4. **beam 参数调优**：当前 beam 宽 3、每段取 4 候选（`PinyinEngine.swift:1345` 附近）。
   用本评测集网格搜索（beam 宽度、候选数、`contextBigramWeight`、`wordBoundaryPenalty`），
   以**全拼长句 Top-1 / 平均选词次数**为主指标，避免牺牲延迟。
5. **个人评测集（设计，本次不实现采集）**：用户真正关心自己的打字。设计一个**纯本地、默认关闭、需明确同意**的方案：
   - **采集**：键盘在用户**确认上屏整句**时，本地记录该句（仅句子文本，不含时间戳以外的元数据）。
     **排除**：密码框/无痕模式/标记为敏感的输入（复用现有隐私门禁，如 `CommunicationGuardEngine`/敏感检测）。
   - **存储**：仅存本机（App Group 容器或本地文件），不上传、不进云；提供一键清空。
   - **评测**：App 内一键用个人句集跑同一套评测器（复用 `EngineEvalTests` 逻辑），产出与公开基线同 schema 的数字。
   - **结果**：只存数字（Top-1/完成率/选词次数），不存原始句子，避免个人语料外泄。
   - **同意**：默认关闭，首次启用需显式同意，并可随时关闭/删除。
   - 价值：公开集是翻译腔/通用文本，个人集才是用户真实输入分布，两者对照才能回答"我的打字是否变好"。
6. **抽 Package（可选）**：若要把评测搬出 XCTest，改造清单——排除 `WebKitAudioCaptureEngine.swift`；
   给 `GlideTypingDecoder.swift` 的 CoreGraphics 加 `#if canImport(CoreGraphics)`；Shared 侧仅需
   `LingxiSettings / CustomWordStore / AppGroup / UserLexicon / GeoLocationContext / LexiconTSVParser`；
   新增 `Package.swift` 用 `path:` 引用并加 executable target。LingxiTests 已能覆盖，此路径非必需。

## 附：新增/修改文件清单

- `EvalCorpus/`：`chat.tsv`、`work.tsv`、`news.tsv`、`tech.tsv`、`manifest.json`、`README.md`、`LICENSES.md`、`_raw/cmn_sentences.tsv.bz2`
- `Tools/eval/`：`build_corpus.py`（+译名降采样）、`gen_inputs.py`（+每方案长度列/自检/错拼100%）、`evaluate_py.py`、`bigram_diagnose.py`、`compare_baseline.py`、`heldout.py`（新增）、`heldout_ids.txt`（新增）、`requirements.txt`、`out/`
- `Tools/build_dict_heldout_note.md`（新增，紧邻 build_dict.py）
- `Tests/EngineEvalTests.swift`：Swift 引擎评测测试类（+长度列自检）
- `.github/workflows/eval.yml`：独立评测 CI job
- `docs/ENGINE_EVAL_BASELINE.md`：本报告

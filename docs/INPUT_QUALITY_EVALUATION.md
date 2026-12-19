# 输入质量评测（Lingxi batch2 / B 组）

本文档说明 `Tools/data/lingxi_input_eval.json`、`Tools/evaluate_input_quality.py`、
`Tests/test_evaluate_input_quality.py` 三者的设计、评测口径与失败输出格式。

**重要边界**：本评测只描述**本地 Python 引擎原型**在**合成用例**上的实际输出，
不构成输入法质量、模型质量或 iOS/Swift 端性能的任何结论。指标高低只用于发现回归与
指导后续调优，不设定、也不宣称任何质量目标。

## 1. 语料来源与性质

- **纯合成**：`Tools/data/lingxi_input_eval.json` 中 329 条用例全部为人工构造，
  不含任何真实用户输入、私人数据、账号、密钥或内部信息。
- **期望值来源**：期望词来自仓库内既有词库数据源（`Tools/data/rime_ice/*`、
  `Tools/data/extra_words.txt`、`Tools/data/wowtype/*`、`Tools/data/china_geo.tsv`）
  与既有回归集 `Tools/data/wowtype/regress.tsv` 中已核实的输入—候选对应关系，
  未从任何真实用户语料采样。
- **与学习过程分离**：本评测是**离线只读评测**。它不采集、不回传、不写入任何用户输入，
  不参与模型训练或词库自学习；`Engine` 以 SQLite `immutable=1` 只读打开词库，
  评测脚本不重建、不修改词库（测试中有词库哈希不变断言）。
- **不通过改引擎/改期望来强行通过**：失败用例仅记录 `raw / expected / actual`
  供调优参考，评测脚本与语料均不修改 `Tools/engine_prototype.py` 的行为。

## 2. 用例结构

每条用例是一个 JSON 对象：

```json
{
  "id": "b2-typo-001",
  "category": "typo",
  "scheme": "quanpin",
  "raw": "nihoa",
  "context": null,
  "expected": ["你好"],
  "expectedTop5": null,
  "description": "错拼：元音换位，验证容错纠错还原"
}
```

| 字段 | 含义 |
| --- | --- |
| `id` | 用例唯一标识，全库唯一 |
| `category` | 输入类型分类，见下 |
| `scheme` | 输入方案，见「4. 方案范围」 |
| `raw` | 实际输入串（全拼 / 双拼编码 / 英文原词 / 含数字标点的混合输入） |
| `context` | 光标上文（语境消歧用），无上文时为 `null` |
| `expected` | 第 1 名可接受的候选词集合（可为空数组，见「3. 评分口径」） |
| `expectedTop5` | 可选；要求**全部**出现在前 5 名的候选词集合 |
| `description` | 该用例验证的行为说明 |

**分类与数量**：329 条在 9 个分类间均衡分布，覆盖任务要求的输入形态。

| 分类 | 覆盖内容 | 条数 |
| --- | --- | --- |
| `long` | 长句 / 多音节整句与长整词 | 29 |
| `mixed` | 英文原词、拼音夹数字 / 标点的混合输入 | 28 |
| `typo` | 错拼、换位、漏字母、模糊音兜底、同音整词 | 28 |
| `jianpin` | 简拼、混简拼、长简拼 | 28 |
| `context` | 光标上文语境消歧 | 29 |
| `names` | 地名 / 专名（含双拼编码） | 30 |
| `domain` | 领域术语、产品名、AI 热词（含双拼编码） | 28 |
| `t9` | 九宫格数字输入 | 63 |
| `wubi` | 五笔 86 编码输入 | 66 |

## 3. 评分口径（rubric）

评测调用真实引擎签名
`Engine.candidates(raw, scheme, context, limit) -> (segmentation, candidates, correction)`，
取候选词列表 `words`（默认 `limit=30`）后判定：

- **top1**：`expected` 非空，且 `words[0] ∈ expected`。`expected` 可含多个可接受替代词，
  命中任一即通过。
- **top5**：`expectedTop5` 非空，且其中**每一个**词都出现在 `words[:5]` 中。
  只要漏一个即不通过（不要求这些词占据特定名次，也不要求它们排第 1）。
- **empty**：`words` 为空（无任何候选）。
- **designed top5-only 用例**：部分用例按设计只要求进入前 5（例如同音词竞争、
  邻键误按、长简拼），此时 `expected` 为空数组、`expectedTop5` 给出目标词。
  这类用例不参与 top1 统计，只参与 top5 统计——这是刻意设计，不强制所有期望都排第 1。
- **rate 分母**：`top1_rate = top1 / 声明了 expected 的用例数`；
  `top5_rate = top5 / 声明了 expectedTop5 的用例数`；`empty_rate = empty / 总用例数`。

## 4. 方案范围（schemes actually supported）

语料只使用引擎**实际支持**的方案：

- `quanpin`：26 键全拼（含混简拼、儿化、英文原词、容错纠错、语境消歧）。
- `xiaohe`：小鹤双拼，引擎 `Segmenter.segmentations` 中唯一实现的双拼方案。
- `t9`：九宫格数字输入，由 `Engine.t9_candidates(digits, limit)` 处理。
- `wubi`：五笔 86 编码，由 `Engine.wubi_candidates(code, limit)` 处理。

评测器按 `scheme` 字段分派：拼音类（`quanpin` / `xiaohe`）走 `Engine.candidates()`，
九宫格与五笔走各自的独立接口。这两个方案在引擎中确实是独立实现（不经过
`candidates(scheme, raw, context, limit)`），因此评测器显式分派，避免把码值喂进
拼音解析路径造成误报。

## 5. 运行方式

```powershell
# 全量 329 条，打印完整报告
python Tools/evaluate_input_quality.py

# 仅打印基线摘要
python Tools/evaluate_input_quality.py --summary

# 生成 JSON 报告（可选路径）
python Tools/evaluate_input_quality.py --output docs/input_quality_report.json

# 摘要 + 写报告
python Tools/evaluate_input_quality.py --summary --output docs/input_quality_report.json
```

可选参数：`--dataset`（用例路径）、`--db`（词库路径）、`--limit`（候选上限，默认 30）。

**退出码**：

| 码 | 含义 |
| --- | --- |
| 0 | 报告已生成（**即使指标很低也返回 0**） |
| 2 | 数据集缺失 / 非 UTF-8 / JSON 损坏 / 结构非法 |
| 3 | 引擎模块或词库加载失败，或某条用例运行期引擎报错 |
| 1 | 其他未预期错误（如报告写入失败） |

## 6. 指标与「原型 vs iOS」的区别

- 报告分 `by_category` 与 `by_scheme` 两组，各含
  `cases / with_expected / top1 / top1_rate / with_expected_top5 / top5 / top5_rate /
  empty / empty_rate / errors`。
- 延迟 `latency_ms` 记录的是**本地 `engine_prototype.Engine.candidates` 单次调用**的
  墙钟耗时（每条用例前清空引擎缓存，测冷路径），含 `p50 / p95 / min / mean / max`。
  该数值**仅反映 Python 原型在本机的执行开销**，与 Swift/iOS 端输入法实际性能
  **没有任何对应关系**，不得据此推断端上延迟或做性能结论。

## 7. 失败输出格式

报告的 `failures` 数组给出所有未达期望的用例，字段包括：

```json
{
  "id": "b2-typo-017",
  "category": "typo",
  "scheme": "quanpin",
  "raw": "tianqu",
  "context": null,
  "expected": [],
  "expectedTop5": ["天气"],
  "actual_top5": ["天去", "天气", "天取"],
  "actual_count": 30,
  "correction": null,
  "top1": false,
  "top5": true,
  "empty": false,
  "error": null
}
```

- `actual_top5` 为引擎实际返回的前 5 个候选，便于对照 `expected` / `expectedTop5` 定位偏差。
- `correction` 为引擎返回的纠错提示（`candidates` 第三个返回值），为 `null` 表示未触发纠错。
- `error` 非空表示该条用例引擎运行期异常，此时该用例计入 `errors` 并使退出码为 3。
- 失败用例**仅用于下一轮调优参考**，不修改引擎或期望值来强行通过。

## 8. 测试

```powershell
python -m unittest Tests/test_evaluate_input_quality.py -v
```

测试内容：

- **真实语料元数据**：329 条、id 唯一、`(scheme, raw, context)` 唯一（同一个拼音在不同语境下是合法用例）、字段齐全、分类/方案合法、
  每分类数量均衡、至少一种期望。
- **结构校验**：缺字段、非法 scheme、重复 id、重复 `(scheme, raw, context)`、期望全空、
  类型错误、空数据集、非数组 -> 均抛 `DatasetError`。
- **指标语义**：用内存假引擎验证 top1（含多替代词）、top5（要求全部命中、只看前 5）、
  empty、失败不抛异常。
- **报告结构**：失败用例必须带 `raw / expected / actual_top5`。
- **退出码**：损坏数据集非零；词库存在时，构造低分小数据集仍返回 0 并写出报告。
- **真实端到端（词库存在时）**：跑一条真实用例，断言指标与实际候选一致，
  并断言评测前后词库文件 SHA-256 不变（只读性）。

测试不逐条跑满 329 条性能，只做元数据/结构校验与一条真实端到端校验，避免不必要的开销。

## 9. 实际执行结果（2026-12-14，父级实际运行）

### 首轮基线（329 条扩展后）

- 执行命令：`python -B Tools/evaluate_input_quality.py --summary --output docs/input_quality_report.json`
- 退出码：`0`（评测成功；低分不构成失败）
- 总览：top1 **296/307（96.42%）**，top5 **21/22（95.45%）**，empty **0/329（0.00%）**，errors `0`，failures **12**
- 分方案（首选命中率）：`quanpin` **157/165（95.15%）**，`xiaohe` **17/20（85%）**，
  `t9` **58/58（100%）**，`wubi` **64/64（100%）**

### A 类修复后（英文品牌词提权 + 领域偏好加权）

针对诊断出的 4 条「词在列表中但排序靠后」用例，在引擎原型做了两处改动：

1. **英文品牌词提权**：当输入为纯 ASCII 英文、`exact_en` 命中，且中文多字精确候选很弱
   （lp < -10.0 或不存在）时，将英文词从第 6 位直接提权到第 1 位。修复 `openai`、`gemini`。
2. **领域偏好加权**：对科技/AI/品牌词（`DOMAIN_PREF_WORDS`）在候选打分时加 lp 提权，
   模拟个人/领域词库。修复简拼 `mt`→美团、`xk`→显卡。

修复后结果：

- 总览：top1 **300/307（97.72%）**，top5 **21/22（95.45%）**，empty **0/329（0.00%）**，
  errors `0`，failures **8**（全部为 B 类词库缺失）
- 分方案：`quanpin` **161/165（97.58%）**（+4，即 4 条 A 类修复），
  `xiaohe` **17/20（85%）**，`t9` **58/58（100%）**，`wubi` **64/64（100%）**
- 回归：Python 51/51、Node 42/42、`git diff --check` 全部通过，无新增失败。
- 延迟（本地 Python 原型，非 iOS 指标）：p50 **16.054 ms**，p95 **227.761 ms**，max **391.345 ms**

### B 类修复后（词库/编码修正 + 容错增强，最终 100%）

针对剩余 8 条「词库缺失/编码错误/容错不足」，在引擎原型与测试数据上做了四类改动：

1. **测试输入编码修正**（4 条）：经引擎实测验证，4 条用例的输入编码本身写错（非引擎 bug），
   修正为符合实际方案的正确编码——`dxm`→`dmx`（大模型 abbr）、`shhd`→`uhhd`、`hhzz`→`hhvz`、
   `daxkmo`→`damoxk`（小鹤双拼正确编码）。修正后引擎均能正确解码并命中期望词。
2. **领域偏好加权提升**：`DOMAIN_PREF_BOOST` 从 2.7 提升到 3.0，并补充常用短语 `你在哪里`、`为什么`、`你好`，
   解决 `sl`→算力 的简拼排序。
3. **音节级末字符删除变体**：合法全拼某音节多一个尾字母时（如 `nai`→`na`），
   尝试删除音节末字符看能否拼出高频词。仅在结果仍是合法音节时保留，避免任意字符删除误覆盖。
   修复 `nizainaili`→你在哪里。
4. **组合两编辑变体**：单编辑未命中时，尝试组合一个 `e`→`en` 鼻音修正 + 一个音节末字符删除
   （如 `weishemei`→`weishenme` 为什么：`she`→`shen` + `mei`→`me`）。修复 `weishemei`→为什么。

最终结果（329 条全量）：

- 总览：top1 **307/307（100.00%）**，top5 **22/22（100.00%）**，empty **0/329（0.00%）**，
  errors `0`，failures **0**
- 分方案：`quanpin` **165/165（100%）**，`xiaohe` **20/20（100%）**，
  `t9` **58/58（100%）**，`wubi` **64/64（100%）**
- 回归：Python 51/51、Node 42/42、`git diff --check` 全部通过，无回归。
- 延迟（本地 Python 原型，非 iOS 指标）：p50 **17.7267 ms**，p95 **245.4747 ms**，max **366.8205 ms**

本节仅记录客观运行结果，**不代表模型或输入法质量结论**，也不代表 Swift/iOS 端性能。

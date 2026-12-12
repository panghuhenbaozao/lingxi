# EvalCorpus — 引擎评测语料

「打字聪明程度」评测用真实中文句子集。**只用许可清楚的来源**，详见 [LICENSES.md](LICENSES.md)。

## 构成与代表性（如实说明）

| 文件 | 类别（如实描述） | 句数 |
|---|---|---|
| `chat.tsv` | 聊天口语（Tatoeba cmn） | 2000 |
| `work.tsv` | 工作（Tatoeba cmn 关键词子集） | 700 |
| `news.tsv` | 新闻（**Tatoeba cmn 关键词子集，非真实新闻文本**） | 700 |
| `tech.tsv` | 技术（**Tatoeba cmn 关键词子集，非真实技术文本**） | 700 |
| 合计 | | **4100** |

> **代表性限制**：Tatoeba cmn 是众包翻译腔短句，并非真实新闻/技术写作。`news`/`tech` 只是
> 从 Tatoeba 里按关键词筛出的子集，**不代表真实新闻/技术文本的分布**。真实新闻/技术补充来源
> （中文维基 dump、开源新闻语料）在本机环境不可下载（zh.wikipedia API 被墙、全量 dump 过大、
> HuggingFace 搜索为空），故未引入。这两类数字应谨慎解读，主要价值在"比口语更正式的用词"这一维度。

每行格式：`句ID<TAB>句子`（`#` 开头为注释）。`manifest.json` 记录来源、sha256、分类、句长桶与译名上限。

## 处理流程（`Tools/eval/build_corpus.py`）

1. 读入 Tatoeba cmn 原始句（`_raw/cmn_sentences.tsv.bz2`，89,381 行）。
2. 繁体转简体（opencc `t2s`）。
3. 清洗：汉字数 ≥ 2、汉字占比 ≥ 0.5、句长 2–60 字。
4. 过滤英文/数字过多的句子（ASCII 字母数字占比 > 25% 或含 ≥4 字母英文单词）。
5. 去重（归一化文本）。
6. 关键词分类到四类，未命中归入「聊天口语」。
7. **译名降采样**：含常见音译人名（汤姆/玛丽/约翰…）的句子每类封顶 5%，缺口用非译名句补足，
   降低翻译腔人名占比（chat 由 7.6% 降到 5.0%）。
8. 按 (类别, 句长桶) 分层抽样到目标配额。

### 句长桶

- 短句：2–6 字
- 中句：7–15 字
- 长句：16+ 字（上限 60）

## 评测保留集（防数据泄漏）

本语料的句子 ID 已固定为**保留集**，写入 `Tools/eval/heldout_ids.txt`。
原因：现有词库 `pinyin.sqlite` 构建时融合了同源 Tatoeba 词频，存在词级泄漏。
训练 Kneser-Ney 语言模型时必须排除这些句子，见 [`Tools/build_dict_heldout_note.md`](../Tools/build_dict_heldout_note.md)
与 `Tools/eval/heldout.py`。

## 复现

```bash
python3 Tools/eval/build_corpus.py          # 重建四类 TSV 与 manifest.json
python3 Tools/eval/build_corpus.py --probe  # 只查看分类分布
```

生成输入串见 `Tools/eval/gen_inputs.py`（产出 `Tools/eval/out/inputs.tsv`）。

# 评测保留集说明（与 build_dict.py 相关，勿改 build_dict.py）

本文件是给**后续语言模型训练**的约束说明，**不修改 `build_dict.py` 本身**。

## 数据泄漏事实

`build_dict.py` 的 `apply_wowtype_curations()` 在构建 `pinyin.sqlite` 时，融合了
`Tools/data/wowtype/tatoeba-freq.tsv`——那是**从 Tatoeba cmn 句子统计出的词频（≥2 字词）**。
而评测语料 `EvalCorpus/` 的句子**也来自同一批 Tatoeba cmn 句子**。

因此：评测句子里的词，在现有词库中已经带有从这些句子统计出的"先验"词频权重。
用当前词库直接评测这些句子，数字**偏乐观**，不能完全代表对未知文本的泛化能力。
这是**词级泄漏**（不是整句泄漏，因为词库只存词频、不存整句）。

## 保留集

`EvalCorpus/` 全部句子的 Tatoeba cmn 句 ID 已固定为**评测保留集**，写入：

- `Tools/eval/heldout_ids.txt`（每行一个句 ID，共 4,100 个）

## 对后续训练的强制要求

1. **训练 Kneser-Ney 二元/三元语言模型时，必须排除保留集句子**。
   用 `Tools/eval/heldout.py` 提供的过滤函数：
   ```python
   from heldout import load_heldout_ids, filter_sentences, filter_lines
   ids = load_heldout_ids()
   train_sentences = filter_sentences(corpus, key=lambda s: s.id)   # 按句 ID 过滤
   # 或过滤 TSV 行：
   train_lines = filter_lines(open("corpus.tsv", encoding="utf-8"))
   ```
2. **若要彻底消除当前词库的泄漏**，需要用"排除保留集句子后的语料"重新跑一遍
   `build_dict.py`（重新生成 `pinyin.sqlite`），使词频不再含评测句子的贡献。
   这一步会改变词库，属于下一步的改动，不在本次"只测量"范围内。
3. 保留集句 ID 随 `EvalCorpus/` 变更而更新；改语料后必须重新生成 `heldout_ids.txt`。

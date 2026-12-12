# EvalCorpus 许可与来源

本目录只使用**许可清楚**的来源。评测句子全部来自 Tatoeba 中文（cmn）句子，未使用任何含个人隐私数据的材料。

## 唯一来源：Tatoeba cmn

- 项目：[Tatoeba](https://tatoeba.org)（众包多语言句子库）
- 语言：中文（cmn，简繁混合，构建时经 opencc 统一转简体）
- 许可：**CC BY 2.0 FR** — [https://creativecommons.org/licenses/by/2.0/fr/](https://creativecommons.org/licenses/by/2.0/fr/)
- 原始文件：`EvalCorpus/_raw/cmn_sentences.tsv.bz2`
  - 格式：`<id>\t<lang>\t<text>`
  - 下载：`https://downloads.tatoeba.org/exports/per_language/cmn/cmn_sentences.tsv.bz2`
  - 本仓库文件 sha256：`688ad4e0a171731b99737b488757173a41bef495561b3db906c114aba673ccfc`（2026-12-12 实时下载快照）
  - 说明：`Tools/data/wowtype/tatoeba-freq.tsv` 头部记录的是更早的 archive.org 快照
    （sha256 `d603c1b9c67fb7a5a68c56fe6df5c935025ca1f36a1f9a912c33ed6dbed91743`），
    与本次下载为同一数据源的不同快照，内容一致。
- 该来源与许可与项目现有用法一致（`Tools/data/wowtype/tatoeba-freq.tsv` 已在使用）。

### 再分发义务（CC BY 2.0 FR）

- 需保留上述版权与许可声明（本文件即满足）。
- 允许出于评测目的复制与再分发本目录句子。

## 未使用的来源

- 中文维基百科（CC BY-SA 4.0）：曾尝试作为「新闻/技术」补充来源，但本环境无法访问
  `zh.wikipedia.org`（连接超时），故未采用。当前四类句子全部由 Tatoeba cmn 经关键词分类得到，
  其中「聊天口语」覆盖最充分，「工作/新闻/技术」为关键词命中子集，规模相对小（见 README）。

## 依赖许可

评测脚本依赖（均在 `Tools/eval/requirements.txt`）：

- `pypinyin`（拼音转换，MIT 许可）
- `opencc-python-reimplemented`（繁转简，Apache-2.0 / BSD 系许可）

这两个库仅用于**生成输入串**，不随语料再分发。

## 数据泄漏与保留集（重要）

本语料的句子来自 Tatoeba cmn，而现有词库 `pinyin.sqlite` 在构建时（`Tools/build_dict.py`）
融合了同源的 Tatoeba 词频（`Tools/data/wowtype/tatoeba-freq.tsv`）。因此评测句子里的词在词库中
已有先验词频权重，存在**词级数据泄漏**，当前基线数字偏乐观。

已将本语料全部句子 ID 固定为**评测保留集**（`Tools/eval/heldout_ids.txt`）。后续训练
Kneser-Ney 语言模型必须排除这些句子，详见 `Tools/build_dict_heldout_note.md` 与 `Tools/eval/heldout.py`。
彻底消除泄漏需用排除保留集后的语料重建词库（下一步工作，本次只测量、不改词库）。

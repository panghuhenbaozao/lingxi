#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""评测保留集（held-out）工具：为训练 Kneser-Ney 语言模型提供排除清单与过滤函数。

背景：EvalCorpus 的评测句子来自 Tatoeba cmn，而现有词库 pinyin.sqlite 在构建时
（Tools/build_dict.py 的 apply_wowtype_curations）已经融合了 Tools/data/wowtype/tatoeba-freq.tsv
——那是同一批 Tatoeba cmn 句子统计出的词频。因此评测句子里的词在词库中已有"先验"权重，
存在词级数据泄漏：用当前词库评测这些句子，数字偏乐观，不能完全代表真实泛化。

为后续训练 Kneser-Ney 二元/三元语言模型时保证评测公平，必须把 EvalCorpus 的句子 ID 固定为
保留集，训练语料中排除这些句子。本模块提供：
  - load_heldout_ids()：读取 Tools/eval/heldout_ids.txt
  - is_heldout(sentence_id)：判断某句 ID 是否在保留集
  - filter_sentences(sentences, key=...)：从训练语料中过滤掉保留集句子
  - filter_lines(lines, ...)：过滤 (id, text) 行

注意：本模块只做"排除保留集句子"，不修改 build_dict.py，也不改变现有词库。
若要彻底消除当前词库的泄漏，需要用排除保留集句子后的语料重新构建词库（见报告下一步）。

用法：
  from heldout import load_heldout_ids, filter_sentences
  ids = load_heldout_ids()
  train = filter_sentences(corpus_sentences, key=lambda s: s.id)
"""
from __future__ import annotations

import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
HELDOUT_PATH = ROOT / "Tools" / "eval" / "heldout_ids.txt"


def load_heldout_ids(path=HELDOUT_PATH) -> set[str]:
    """读取保留集句 ID（每行一个，忽略空行与 # 注释）。"""
    path = Path(path)
    if not path.exists():
        raise SystemExit(f"找不到保留集文件：{path}（请先运行生成步骤）")
    ids: set[str] = set()
    for line in path.read_text(encoding="utf-8").splitlines():
        s = line.strip()
        if not s or s.startswith("#"):
            continue
        ids.add(s)
    return ids


def is_heldout(sentence_id, ids=None) -> bool:
    ids = load_heldout_ids() if ids is None else ids
    return str(sentence_id) in ids


def filter_sentences(sentences, key=lambda s: s, ids=None):
    """从可迭代的语料句子中过滤掉保留集句子。

    sentences: 任意可迭代对象；key 从每个元素取出句 ID（默认取元素本身，适用于句 ID 字符串）。
    返回过滤后的列表。
    """
    ids = load_heldout_ids() if ids is None else ids
    return [s for s in sentences if str(key(s)) not in ids]


def filter_lines(lines, id_index=0, ids=None):
    """过滤 (id, text) 形式的行（如 TSV 每行按 tab 切分后取第 id_index 列为句 ID）。"""
    ids = load_heldout_ids() if ids is None else ids
    out = []
    for item in lines:
        if isinstance(item, str):
            parts = item.rstrip("\n").split("\t")
            if len(parts) <= id_index:
                continue
            sid = parts[id_index].strip()
        else:
            parts = list(item)
            if len(parts) <= id_index:
                continue
            sid = str(parts[id_index]).strip()
        if sid in ids:
            continue
        out.append(item)
    return out


def _cli() -> int:
    ids = load_heldout_ids()
    print(f"保留集句数：{len(ids)}")
    return 0


if __name__ == "__main__":
    sys.exit(_cli())

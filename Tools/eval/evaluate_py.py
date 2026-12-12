#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""评测器（Python 原型版）：对 inputs.tsv 逐行模拟「连续输入整串 → 取候选」，计算指标。

指标定义（与 Swift 版 EngineEvalTests.swift 输出同一 schema，便于对比）：
  top1          整句首选率：整串解码后 candidates[0].word == 目标句（去标点、仅汉字）
  top5          前 5 命中率：目标句出现在前 5 个候选里
  avg_selections 每句平均需要选几次词才能打对（最长匹配分段选词模拟）。
                无法用候选拼出目标句时，记为 len(目标汉字)+1（最坏逐字选）并计入 completion=false。
  completion    能否仅凭候选词完整拼出目标句的比例
  latency_p50/p95 单次整串解码耗时（秒）

分组：类别 × 方案 × 句长桶；另给 方案 与 类别 两个维度的汇总。

本版要点：
  - 干净方案（quanpin/xiaohe/t9）用引擎默认配置（原型始终开启内置纠错），jianpin 不入整句主表。
  - 错拼按混淆类型分开报告：拼音模糊音（zh_z/ch_c/sh_s/n_l/in_ing/en_eng）与键盘误触
    （adjacent/drop）是两种不同能力。配置 (a)=默认；配置 (b)=只开对应模糊音开关——
    原型无模糊音开关，故 (b) 标 N/A（不报看似能力弱的 0.02）。
  - 简拼改评语料高频 2-4 字短语（jianpin_phrases.tsv）的 Top-1/Top-5；整句简拼移入附录。

权威数字以 Swift 引擎为准（CI macOS）；本脚本产出的原型数字仅作本地参考，
原型冻结于 11-22，落后于 Swift v4，差异见 docs/ENGINE_EVAL_BASELINE.md。
"""
from __future__ import annotations

import argparse
import importlib.util
import json
import statistics
import sys
import time
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
OUT = ROOT / "Tools" / "eval" / "out"
DB = ROOT / "Keyboard" / "Resources" / "pinyin.sqlite"
INPUTS = OUT / "inputs.tsv"
JIANPIN_PHRASES = OUT / "jianpin_phrases.tsv"

CLEAN_SCHEMES = ("quanpin", "xiaohe", "t9")
FUZZY_SCHEME = "quanpin_fuzzy"
JIANPIN_SCHEME = "jianpin"

PINYIN_CONFUSION = {"zh_z", "ch_c", "sh_s", "n_l", "in_ing", "en_eng"}
KEYBOARD_TYPO = {"adjacent", "drop"}


def is_han(ch: str) -> bool:
    return "一" <= ch <= "鿿"


def target_han(sentence: str) -> str:
    return "".join(ch for ch in sentence if is_han(ch))


def load_prototype():
    spec = importlib.util.spec_from_file_location(
        "engine_prototype", ROOT / "Tools" / "engine_prototype.py"
    )
    module = importlib.util.module_from_spec(spec)
    assert spec and spec.loader
    sys.modules["engine_prototype"] = module
    spec.loader.exec_module(module)
    return module


def decode(eng, scheme: str, raw: str, limit: int = 30):
    if scheme == "t9":
        _toks, cands, _left = eng.t9_candidates(raw, limit=limit)
        return [c.word for c in cands]
    sche = "xiaohe" if scheme == "xiaohe" else "quanpin"
    _toks, cands, _hint = eng.candidates(raw, scheme=sche, limit=limit)
    return [c.word for c in cands]


def selections_to_type(eng, scheme: str, input_str: str, syl_lens: list[int], target: str, limit: int = 30) -> tuple[int, bool]:
    pos = 0
    n = len(target)
    selections = 0
    while pos < n:
        input_pos = sum(syl_lens[:pos])
        remaining = input_str[input_pos:]
        if not remaining:
            return selections + (n - pos), False
        cands = decode(eng, scheme, remaining, limit=limit)
        best = ""
        for w in cands:
            if target.startswith(w, pos) and len(w) > len(best):
                best = w
        if best:
            pos += len(best)
            selections += 1
        else:
            return n + 1, False
    return selections, True


def pct(x: float) -> float:
    return round(x, 4)


def aggregate(records: list[dict]) -> dict:
    n = len(records)
    if n == 0:
        return {}
    top1 = sum(r["top1"] for r in records) / n
    top5 = sum(r["top5"] for r in records) / n
    comp = sum(r.get("completion", 0) for r in records) / n
    sel = statistics.mean(r.get("selections", 0.0) for r in records)
    lats = sorted(r["latency"] for r in records)
    p50 = statistics.median(lats)
    p95 = lats[min(len(lats) - 1, int(round(0.95 * (len(lats) - 1))))]
    return {
        "n": n,
        "top1": pct(top1),
        "top5": pct(top5),
        "completion": pct(comp),
        "avg_selections": round(sel, 3),
        "latency_p50_us": int(p50 * 1e6),
        "latency_p95_us": int(p95 * 1e6),
    }


def eval_main(eng, limit: int) -> tuple[list[dict], dict]:
    records: list[dict] = []
    jianpin_full: list[dict] = []
    n_lines = 0
    with INPUTS.open(encoding="utf-8") as f:
        for line in f:
            if line.startswith("#") or not line.strip():
                continue
            parts = line.rstrip("\n").split("\t")
            if len(parts) < 7:
                continue
            sentence, category, scheme, input_str, bucket, fuzzy_type, syl_lens_s = parts[:7]
            syl_lens = [int(x) for x in syl_lens_s.split(",") if x]
            target = target_han(sentence)
            if not target or not input_str:
                continue
            t0 = time.perf_counter()
            cands = decode(eng, scheme, input_str)
            lat = time.perf_counter() - t0
            top1 = 1 if cands and cands[0] == target else 0
            top5 = 1 if target in cands[:5] else 0
            sel, comp = selections_to_type(eng, scheme, input_str, syl_lens, target)
            rec = {
                "category": category, "scheme": scheme, "bucket": bucket,
                "fuzzy_type": fuzzy_type if scheme == FUZZY_SCHEME else "",
                "top1": top1, "top5": top5, "selections": sel,
                "completion": 1 if comp else 0, "latency": lat,
            }
            if scheme in CLEAN_SCHEMES or scheme == FUZZY_SCHEME:
                records.append(rec)
            elif scheme == JIANPIN_SCHEME:
                jianpin_full.append(rec)
            n_lines += 1
            if limit and n_lines >= limit:
                break
    return records, aggregate(jianpin_full)


def eval_jianpin_phrases(eng) -> dict:
    by_len: dict[str, list[dict]] = defaultdict(list)
    all_rec: list[dict] = []
    if not JIANPIN_PHRASES.exists():
        return {"note": "缺少 jianpin_phrases.tsv，请先运行 gen_inputs.py"}
    with JIANPIN_PHRASES.open(encoding="utf-8") as f:
        for line in f:
            if line.startswith("#") or not line.strip():
                continue
            parts = line.rstrip("\n").split("\t")
            if len(parts) < 3:
                continue
            phrase, jianpin = parts[0], parts[2]
            if not phrase or not jianpin:
                continue
            t0 = time.perf_counter()
            cands = decode(eng, "quanpin", jianpin)
            lat = time.perf_counter() - t0
            top1 = 1 if cands and cands[0] == phrase else 0
            top5 = 1 if phrase in cands[:5] else 0
            rec = {"top1": top1, "top5": top5, "latency": lat, "phrase": phrase}
            all_rec.append(rec)
            by_len[str(len(phrase))].append(rec)
    result = {"n": len(all_rec), **aggregate(all_rec)}
    for grp in (result,):
        grp.pop("completion", None)
        grp.pop("avg_selections", None)
    result["by_len"] = {}
    for k, v in sorted(by_len.items()):
        m = aggregate(v)
        m.pop("completion", None)
        m.pop("avg_selections", None)
        result["by_len"][k] = m
    return result


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--limit", type=int, default=0)
    ap.add_argument("--out", default=str(OUT))
    args = ap.parse_args()
    out_dir = Path(args.out)
    out_dir.mkdir(parents=True, exist_ok=True)

    proto = load_prototype()
    eng = proto.Engine(DB)
    if not INPUTS.exists():
        raise SystemExit(f"缺少 {INPUTS}，请先运行 gen_inputs.py")

    records, jianpin_full = eval_main(eng, args.limit)
    jianpin_phrase = eval_jianpin_phrases(eng)

    by_scheme: dict[str, list[dict]] = defaultdict(list)
    by_category: dict[str, list[dict]] = defaultdict(list)
    by_group: dict[tuple, list[dict]] = defaultdict(list)
    fuzzy_by_type: dict[str, list[dict]] = defaultdict(list)
    for r in records:
        by_scheme[r["scheme"]].append(r)
        by_category[r["category"]].append(r)
        by_group[(r["category"], r["scheme"], r["bucket"])].append(r)
        if r["scheme"] == FUZZY_SCHEME and r["fuzzy_type"]:
            fuzzy_by_type[r["fuzzy_type"]].append(r)

    fuzzy_type_metrics = {k: aggregate(v) for k, v in sorted(fuzzy_by_type.items())}
    py_conf = [r for k, v in fuzzy_by_type.items() if k in PINYIN_CONFUSION for r in v]
    kb_typo = [r for k, v in fuzzy_by_type.items() if k in KEYBOARD_TYPO for r in v]
    fuzzy_grouped = {
        "pinyin_confusion": aggregate(py_conf),
        "keyboard_typo": aggregate(kb_typo),
        "by_type": fuzzy_type_metrics,
    }

    result = {
        "engine": "prototype-py",
        "engine_note": "Python 原型，冻结于 2025-11-22，落后于 Swift v4；权威数字以 Swift 引擎 CI 为准。",
        "config": {
            "clean_schemes": "引擎默认配置（原型始终开启内置 4 路纠错 + 平翘舌/前后鼻音兜底）",
            "fuzzy_config_a": "默认配置（typoCorrection/fuzzyFallback，用户开箱即用）",
            "fuzzy_config_b": "N/A（Python 原型无模糊音开关，无法模拟只开单一模糊音；Swift 侧由 CI 实测）",
        },
        "db": str(DB.relative_to(ROOT)),
        "total_rows": len(records),
        "overall": aggregate(records),
        "by_scheme": {k: aggregate(v) for k, v in sorted(by_scheme.items())},
        "by_category": {k: aggregate(v) for k, v in sorted(by_category.items())},
        "groups": [
            {"category": c, "scheme": s, "bucket": b, **aggregate(v)}
            for (c, s, b), v in sorted(by_group.items())
        ],
        "fuzzy_by_type": fuzzy_grouped,
        "jianpin_phrase": jianpin_phrase,
        "jianpin_full_sentence_appendix": jianpin_full,
    }

    json_path = out_dir / "metrics_prototype.json"
    json_path.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    jp_n = jianpin_phrase.get("n", 0)
    print(f"评测 {len(records)} 行主表 + {jp_n} 条简拼短语；指标写入 {json_path.relative_to(ROOT)}")

    lines = ["# 原型评测指标（Python，参考值）", "",
             "- 引擎：prototype-py（落后于 Swift v4，仅参考）",
             f"- 评测行数：{len(records)}（主表） + {jp_n}（简拼短语）", ""]
    lines.append("## 干净方案（默认配置）")
    lines.append("| 方案 | n | Top-1 | Top-5 | 完成率 | 平均选词 | p50(µs) | p95(µs) |")
    lines.append("|---|---|---|---|---|---|---|---|")
    for k in CLEAN_SCHEMES:
        if k in result["by_scheme"]:
            v = result["by_scheme"][k]
            lines.append(f"| {k} | {v['n']} | {v['top1']:.3f} | {v['top5']:.3f} | {v['completion']:.3f} | {v['avg_selections']:.2f} | {v['latency_p50_us']} | {v['latency_p95_us']} |")
    lines += ["", "## 错拼按混淆类型（配置 a=默认；配置 b=N/A）", "",
              "| 能力组 | n | Top-1 | Top-5 | 完成率 | 平均选词 |", "|---|---|---|---|---|---|"]
    for grp in ("pinyin_confusion", "keyboard_typo"):
        v = fuzzy_grouped[grp]
        if v:
            lines.append(f"| {grp} | {v['n']} | {v['top1']:.3f} | {v['top5']:.3f} | {v['completion']:.3f} | {v['avg_selections']:.2f} |")
    lines += ["", "| 混淆类型 | n | Top-1 | Top-5 | 完成率 | 平均选词 |", "|---|---|---|---|---|---|"]
    for t, v in fuzzy_type_metrics.items():
        lines.append(f"| {t} | {v['n']} | {v['top1']:.3f} | {v['top5']:.3f} | {v['completion']:.3f} | {v['avg_selections']:.2f} |")
    lines += ["", "## 简拼短语（2-4 字，Top-1/Top-5）", "",
              f"- 短语数：{jp_n}；Top-1 {jianpin_phrase.get('top1', 0):.3f}；Top-5 {jianpin_phrase.get('top5', 0):.3f}", ""]
    md_path = out_dir / "metrics_prototype.md"
    md_path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"Markdown 摘要：{md_path.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

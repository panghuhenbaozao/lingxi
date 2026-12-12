#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""语言模型现状诊断：统计打包词库 pinyin.sqlite 里的 sys_bigrams 表。

产出（写入 Tools/eval/out/）：
  bigram_diagnose.json  结构化诊断数据
  bigram_diagnose.md    Markdown 报告片段

诊断内容：
  - 表规模：行数、不同 prev 数、bonus 分布
  - 并列同分比例：Top-1 / Top-5 / Top-15 / Top-128 窗口内并列占比
  - 明显不合理高权重搭配（如 明天->科技、我们->党），并回溯产生它的词库词条
  - bonus 公式与饱和情况（bonus = min(3.2, 0.40*log10(1+wt))，wt 为拆半词的权重和）

用法：python Tools/eval/bigram_diagnose.py
"""
from __future__ import annotations

import json
import statistics
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
DB = ROOT / "Keyboard" / "Resources" / "pinyin.sqlite"
OUT = ROOT / "Tools" / "eval" / "out"

# 需要深查的高频上文词
PROBE_PREV = [
    "我", "我们", "你", "他", "这", "不", "好", "说", "去", "来", "是", "的", "了",
    "在", "就", "都", "很", "要", "会", "能", "可以", "怎么", "什么", "这个", "那个",
    "今天", "现在", "已经", "因为", "所以", "如果", "但是", "还是", "时候", "问题",
    "工作", "生活", "喜欢", "觉得", "知道", "明天",
]


def main() -> int:
    import sqlite3

    OUT.mkdir(parents=True, exist_ok=True)
    con = sqlite3.connect(f"file:{DB}?immutable=1", uri=True)
    rows = list(con.execute("SELECT prev, next, bonus FROM sys_bigrams"))
    by: dict[str, list[tuple[float, str]]] = defaultdict(list)
    for p, n, b in rows:
        by[p].append((b, n))

    bonuses = [b for _, _, b in rows]

    def tie_stats(w: int) -> dict:
        tot = tie_top1 = tie_any = 0
        for lst in by.values():
            if len(lst) < w:
                continue
            tot += 1
            s = sorted(lst, reverse=True)[:w]
            if len({b for b, _ in s}) < len(s):
                tie_any += 1
            if sum(1 for b, _ in s if b == s[0][0]) > 1:
                tie_top1 += 1
        return {
            "window": w,
            "prev_with_ge_window": tot,
            "top1_tied": tie_top1,
            "top1_tied_pct": round(tie_top1 / tot, 4) if tot else 0.0,
            "any_adjacent_tie": tie_any,
            "any_adjacent_tie_pct": round(tie_any / tot, 4) if tot else 0.0,
        }

    tie_windows = [tie_stats(w) for w in (5, 10, 15, 128)]

    # 不合理搭配：对探测词列出 top-12，并标记可疑项
    anomalies = []
    for p in PROBE_PREV:
        lst = sorted(by.get(p, []), reverse=True)[:12]
        anomalies.append({"prev": p, "top12": [{"next": n, "bonus": b} for b, n in lst]})

    # 回溯产生「明天->科技」的词条
    source_probe = {}
    for pair_prev, pair_next in [("明天", "科技"), ("我们", "党"), ("时候", "未到"), ("觉得", "奇怪")]:
        # 精确切分：词条以 prev 开头，且紧随其后正好是 next（即该词被拆成 prev|next）
        srcs = list(con.execute(
            "SELECT word, lp FROM dict WHERE substr(word, 1, ?) = ? AND substr(word, ?, ?) = ? ORDER BY lp DESC LIMIT 8",
            (len(pair_prev), pair_prev, len(pair_prev) + 1, len(pair_next), pair_next),
        ))
        source_probe[f"{pair_prev}->{pair_next}"] = [
            {"word": w, "lp": round(lp, 3)} for (w, lp) in srcs
        ]

    result = {
        "table": "sys_bigrams",
        "rows": len(rows),
        "distinct_prev": len(by),
        "bonus_min": round(min(bonuses), 4),
        "bonus_max": round(max(bonuses), 4),
        "bonus_median": round(statistics.median(bonuses), 4),
        "bonus_mean": round(statistics.mean(bonuses), 4),
        "bonus_ge_2.0": sum(1 for b in bonuses if b >= 2.0),
        "bonus_ge_2.3": sum(1 for b in bonuses if b >= 2.3),
        "bonus_ge_2.5": sum(1 for b in bonuses if b >= 2.5),
        "distinct_bonus_values": len(set(bonuses)),
        "bonus_formula": "min(3.2, 0.40 * log10(1 + weight_sum))，weight_sum 为拆成两半的词条权重之和（非语料统计）",
        "tie_windows": tie_windows,
        "anomalies": anomalies,
        "source_traceback": source_probe,
    }

    (OUT / "bigram_diagnose.json").write_text(
        json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )

    lines = ["# sys_bigrams 诊断", "",
             f"- 表行数：{result['rows']}",
             f"- 不同 prev：{result['distinct_prev']}",
             f"- bonus 范围：{result['bonus_min']} ~ {result['bonus_max']}（中位 {result['bonus_median']}，均值 {result['bonus_mean']}）",
             f"- bonus>=2.0：{result['bonus_ge_2.0']}；>=2.3：{result['bonus_ge_2.3']}；>=2.5：{result['bonus_ge_2.5']}",
             f"- 不同 bonus 取值：{result['distinct_bonus_values']}",
             f"- 公式：{result['bonus_formula']}", "",
             "## 并列同分比例", "",
             "| 窗口 | prev 数 | Top-1 并列 | 占比 | 窗口内任一并列 | 占比 |",
             "|---|---|---|---|---|---|"]
    for t in tie_windows:
        lines.append(f"| Top-{t['window']} | {t['prev_with_ge_window']} | {t['top1_tied']} | {t['top1_tied_pct']:.3f} | {t['any_adjacent_tie']} | {t['any_adjacent_tie_pct']:.3f} |")
    lines += ["", "## 不合理高权重搭配（回溯来源词条）", ""]
    for k, v in source_probe.items():
        lines.append(f"- **{k}**：来源词条 " + (", ".join(f"`{x['word']}`" for x in v) if v else "（未在 dict 直接命中，可能由多词条权重叠加）"))
    (OUT / "bigram_diagnose.md").write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"诊断写入 {OUT.relative_to(ROOT)}/bigram_diagnose.json 与 .md")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

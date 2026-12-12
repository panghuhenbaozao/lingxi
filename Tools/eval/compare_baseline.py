#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把当前 Swift 评测指标与已提交基线对比，指标退化则退出码非 0（CI 标红）。

用法：
  python Tools/eval/compare_baseline.py [--current build/eval-out/metrics_swift.json]
                                        [--baseline EvalCorpus/eval_baseline.json]

约定：
  - 基线文件不存在时，打印当前指标并视为「首次建立基线」，退出 0（不标红）。
  - 退化判定（任一触发即失败）：
      Top-1 下降 > 0.01（绝对）
      Top-5 下降 > 0.01
      完成率下降 > 0.01
      平均选词次数上升 > 0.10
  - 延迟只报告不判定（受 CI 机器负载影响大）。
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent

METRIC_KEYS = ("top1", "top5", "completion", "avg_selections")
THRESHOLDS = {
    "top1": (-0.01, "下降"),       # 允许下降幅度，超过则失败
    "top5": (-0.01, "下降"),
    "completion": (-0.01, "下降"),
    "avg_selections": (0.10, "上升"),  # 选词次数上升超过阈值则失败
}


def load_json(path: Path) -> dict:
    return json.loads(path.read_text(encoding="utf-8"))


def compare_group(baseline: dict, current: dict, label: str) -> list[str]:
    """返回该分组的退化描述列表。"""
    problems: list[str] = []
    if not baseline or not current:
        return problems
    for key, (allow, direction) in THRESHOLDS.items():
        b = baseline.get(key)
        c = current.get(key)
        if b is None or c is None:
            continue
        delta = c - b
        # avg_selections 上升为坏；其余下降为坏
        bad = (delta < allow) if key != "avg_selections" else (delta > allow)
        if bad:
            problems.append(
                f"{label}: {key} {b:.3f} -> {c:.3f}（{'上升' if delta > 0 else '下降'} {abs(delta):.3f}，阈值 {abs(allow):.2f}）"
            )
    return problems


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--current", default=str(ROOT / "build" / "eval-out" / "metrics_swift.json"))
    ap.add_argument("--baseline", default=str(ROOT / "EvalCorpus" / "eval_baseline.json"))
    args = ap.parse_args()

    current_path = Path(args.current)
    baseline_path = Path(args.baseline)

    if not current_path.exists():
        print(f"ERROR: 当前指标文件不存在：{current_path}")
        return 2
    current = load_json(current_path)

    if not baseline_path.exists():
        print("首次运行：未找到基线，当前指标作为基线参考（不标红）。")
        print(f"当前引擎：{current.get('engine')}，行数：{current.get('total_rows')}")
        for scheme, m in sorted(current.get("by_scheme", {}).items()):
            print(f"  {scheme}: top1={m.get('top1')} top5={m.get('top5')} "
                  f"completion={m.get('completion')} sel={m.get('avg_selections')}")
        print("提示：确认数字合理后，把 metrics_swift.json 存为 EvalCorpus/eval_baseline.json 以启用退化检测。")
        return 0

    baseline = load_json(baseline_path)
    problems: list[str] = []

    problems += compare_group(baseline.get("overall", {}), current.get("overall", {}), "overall")

    base_schemes = baseline.get("by_scheme", {})
    cur_schemes = current.get("by_scheme", {})
    for scheme in sorted(set(base_schemes) | set(cur_schemes)):
        problems += compare_group(base_schemes.get(scheme, {}), cur_schemes.get(scheme, {}), f"scheme/{scheme}")

    # 分组维度（类别×方案×句长）逐项对比
    base_groups = {(g.get("category"), g.get("scheme"), g.get("bucket")): g
                   for g in baseline.get("groups", [])}
    cur_groups = {(g.get("category"), g.get("scheme"), g.get("bucket")): g
                  for g in current.get("groups", [])}
    for key in sorted(set(base_groups) | set(cur_groups)):
        label = f"group/{'/'.join(str(x) for x in key)}"
        problems += compare_group(base_groups.get(key, {}), cur_groups.get(key, {}), label)

    if problems:
        print(f"FAIL: 检测到 {len(problems)} 处指标退化：")
        for p in problems:
            print(f"  - {p}")
        return 1

    print("PASS: 所有指标均未越过退化阈值。")
    return 0


if __name__ == "__main__":
    sys.exit(main())

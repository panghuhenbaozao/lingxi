#!/usr/bin/env python3
"""灵犀输入法 输入质量评测（batch2 / B 组）。

对 Tools/data/lingxi_input_eval.json 中的合成用例，调用既有只读引擎原型
Tools/engine_prototype.Engine.candidates(raw, scheme, context, limit) 取真实候选，
统计各分类 / 各方案的 top1、top5、空候选数量与本地原型执行耗时分位。

设计约束（与 docs/INPUT_QUALITY_EVALUATION.md 一致）：
  * 只使用 Python 3.12 标准库；不安装任何依赖。
  * 引擎与词库只读（Engine 内部以 SQLite immutable=1 打开，本脚本不写入、不重建词库）。
  * 报告一旦生成即以退出码 0 结束，即使指标很低；指标高低不代表模型/输入法质量结论。
  * 数据集缺失、损坏或结构非法 -> 退出码 2；引擎或词库错误 -> 退出码 3。
  * 不修改 Tools/engine_prototype.py 的任何行为，也不为通过用例而调整期望值。

用法:
    python Tools/evaluate_input_quality.py
    python Tools/evaluate_input_quality.py --summary
    python Tools/evaluate_input_quality.py --output docs/input_quality_report.json
    python Tools/evaluate_input_quality.py --summary --output docs/input_quality_report.json
"""
from __future__ import annotations

import argparse
import importlib.util
import json
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

# 与 engine_prototype.py 一致：Windows 终端默认 GBK，强制 UTF-8 输出。
if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")

ROOT = Path(__file__).resolve().parent.parent
ENGINE_PATH = ROOT / "Tools" / "engine_prototype.py"
DEFAULT_DATASET = ROOT / "Tools" / "data" / "lingxi_input_eval.json"
DEFAULT_DB = ROOT / "Keyboard" / "Resources" / "pinyin.sqlite"

REPORT_SCHEMA = "lingxi-input-quality-report/1"
CANDIDATE_LIMIT = 30
TOP_N = 5

SUPPORTED_SCHEMES = ("quanpin", "xiaohe", "t9", "wubi")
SUPPORTED_CATEGORIES = ("long", "mixed", "typo", "jianpin", "context", "names", "domain", "t9", "wubi")

REQUIRED_KEYS = ("id", "category", "scheme", "raw", "context", "expected", "expectedTop5", "description")
LIST_KEYS = ("expected", "expectedTop5")

EXIT_OK = 0
EXIT_UNEXPECTED = 1
EXIT_DATASET = 2
EXIT_ENGINE = 3


class DatasetError(Exception):
    """数据集缺失、不可解析或结构非法。"""


class EngineError(Exception):
    """引擎模块或词库无法加载 / 运行期错误。"""


def load_engine(db_path: Path):
    """按文件路径加载既有引擎原型，返回 Engine 实例（词库只读）。"""
    if not ENGINE_PATH.exists():
        raise EngineError(f"找不到引擎原型: {ENGINE_PATH}")
    if not db_path.exists():
        raise EngineError(f"找不到词库: {db_path}（请先运行 python Tools/build_dict.py）")
    spec = importlib.util.spec_from_file_location("lingxi_engine_prototype", ENGINE_PATH)
    if spec is None or spec.loader is None:
        raise EngineError(f"无法加载引擎原型: {ENGINE_PATH}")
    module = importlib.util.module_from_spec(spec)
    # @dataclass 会通过 sys.modules[cls.__module__] 解析字符串类型注解；
    # 按路径加载的模块必须先登记，否则导入时报 'NoneType' has no attribute '__dict__'。
    sys.modules[spec.name] = module
    try:
        spec.loader.exec_module(module)
    except Exception as exc:  # pragma: no cover - 引擎自身导入失败
        sys.modules.pop(spec.name, None)
        raise EngineError(f"引擎原型导入失败: {exc}") from exc
    engine_cls = getattr(module, "Engine", None)
    if engine_cls is None:
        raise EngineError("引擎原型未提供 Engine 类")
    try:
        return engine_cls(db_path)
    except Exception as exc:
        raise EngineError(f"引擎初始化失败: {exc}") from exc


def _is_str_list(value) -> bool:
    return isinstance(value, list) and all(isinstance(v, str) for v in value)


def validate_cases(cases) -> None:
    """校验数据集结构，非法时抛出 DatasetError。"""
    if not isinstance(cases, list):
        raise DatasetError("数据集顶层必须是 JSON 数组")
    if not cases:
        raise DatasetError("数据集为空，至少需要 1 条用例")

    seen_ids: set[str] = set()
    seen_raw: set[tuple[str, str, str | None]] = set()
    for idx, case in enumerate(cases):
        where = f"第 {idx + 1} 条用例"
        if not isinstance(case, dict):
            raise DatasetError(f"{where} 必须是 JSON 对象")
        missing = [k for k in REQUIRED_KEYS if k not in case]
        if missing:
            raise DatasetError(f"{where} 缺少字段: {', '.join(missing)}")

        case_id = case["id"]
        if not isinstance(case_id, str) or not case_id:
            raise DatasetError(f"{where} 的 id 必须是非空字符串")
        if case_id in seen_ids:
            raise DatasetError(f"{where} 的 id 重复: {case_id}")
        seen_ids.add(case_id)

        if case["category"] not in SUPPORTED_CATEGORIES:
            raise DatasetError(f"{where}({case_id}) 的 category 非法: {case['category']!r}")
        if case["scheme"] not in SUPPORTED_SCHEMES:
            raise DatasetError(f"{where}({case_id}) 的 scheme 不受支持: {case['scheme']!r}")

        raw = case["raw"]
        if not isinstance(raw, str) or not raw:
            raise DatasetError(f"{where}({case_id}) 的 raw 必须是非空字符串")
        context = case["context"]
        if context is not None and not isinstance(context, str):
            raise DatasetError(f"{where}({case_id}) 的 context 必须是字符串或 null")

        # 语境消歧用例会故意复用同一个 raw，只换 context；因此唯一键必须包含 context。
        key = (case["scheme"], raw, context)
        if key in seen_raw:
            raise DatasetError(f"{where}({case_id}) 的 (scheme, raw, context) 重复: {key}")
        seen_raw.add(key)

        for key in LIST_KEYS:
            value = case[key]
            # JSON null 表示“未设置”，与空列表等价；字符串或其他类型仍然拒绝。
            if value is None:
                case[key] = []
            elif not _is_str_list(value):
                raise DatasetError(f"{where}({case_id}) 的 {key} 必须是字符串数组")

        if not case["expected"] and not case["expectedTop5"]:
            raise DatasetError(f"{where}({case_id}) 的 expected 与 expectedTop5 不能同时为空")

        if not isinstance(case["description"], str) or not case["description"]:
            raise DatasetError(f"{where}({case_id}) 的 description 必须是非空字符串")


def load_dataset(path: Path) -> list:
    """读取并校验数据集。"""
    if not path.exists():
        raise DatasetError(f"找不到数据集: {path}")
    try:
        text = path.read_text(encoding="utf-8")
    except UnicodeDecodeError as exc:
        raise DatasetError(f"数据集不是合法 UTF-8: {path} ({exc})") from exc
    try:
        data = json.loads(text)
    except json.JSONDecodeError as exc:
        raise DatasetError(f"数据集 JSON 解析失败: {path} ({exc})") from exc
    validate_cases(data)
    return data


def percentile(values: list[float], q: float) -> float:
    """线性插值分位（q 取 0~100）。"""
    if not values:
        return 0.0
    ordered = sorted(values)
    if len(ordered) == 1:
        return ordered[0]
    pos = (len(ordered) - 1) * (q / 100.0)
    low = int(pos)
    high = min(low + 1, len(ordered) - 1)
    frac = pos - low
    return ordered[low] * (1.0 - frac) + ordered[high] * frac


def _rate(numerator: int, denominator: int) -> float:
    return round(numerator / denominator, 4) if denominator else 0.0


def evaluate_case(engine, case: dict, limit: int = CANDIDATE_LIMIT) -> dict:
    """对单条用例执行一次真实候选查询，返回评测结果。"""
    expected = list(case.get("expected") or [])
    expected_top5 = list(case.get("expectedTop5") or [])
    context = case.get("context") or None

    result = {
        "id": case["id"],
        "category": case["category"],
        "scheme": case["scheme"],
        "raw": case["raw"],
        "context": context,
        "expected": expected,
        "expectedTop5": expected_top5,
        "words": [],
        "correction": None,
        "empty": True,
        "top1": False,
        "top5": False,
        "latency_ms": 0.0,
        "error": None,
    }

    # 清空引擎缓存，保证每条用例测的是冷路径单次输入的真实开销。
    for attr in ("cache", "bigram_cache"):
        cache = getattr(engine, attr, None)
        if isinstance(cache, dict):
            cache.clear()

    start = time.perf_counter()
    try:
        if case["scheme"] == "t9":
            # 九宫格走独立接口，返回音节锁定栏而不是纠错提示。
            seg, candidates, _ = engine.t9_candidates(case["raw"], limit=limit)
            correction = None
        elif case["scheme"] == "wubi":
            # 五笔只按码表出候选，不经过拼音分词。
            candidates = engine.wubi_candidates(case["raw"], limit=limit)
            seg, correction = [], None
        else:
            seg, candidates, correction = engine.candidates(
                case["raw"], scheme=case["scheme"], context=context, limit=limit
            )
    except Exception as exc:
        result["latency_ms"] = round((time.perf_counter() - start) * 1000.0, 4)
        result["error"] = f"{type(exc).__name__}: {exc}"
        return result
    result["latency_ms"] = round((time.perf_counter() - start) * 1000.0, 4)

    words = [c.word for c in candidates]
    result["words"] = words
    result["correction"] = correction
    result["empty"] = len(words) == 0
    result["top1"] = bool(expected) and len(words) >= 1 and words[0] in expected
    result["top5"] = bool(expected_top5) and all(w in words[:TOP_N] for w in expected_top5)
    return result


def _empty_bucket() -> dict:
    return {
        "cases": 0,
        "with_expected": 0,
        "top1": 0,
        "with_expected_top5": 0,
        "top5": 0,
        "empty": 0,
        "errors": 0,
    }


def _accumulate(bucket: dict, result: dict) -> None:
    bucket["cases"] += 1
    if result["error"]:
        bucket["errors"] += 1
    if result["expected"]:
        bucket["with_expected"] += 1
        if result["top1"]:
            bucket["top1"] += 1
    if result["expectedTop5"]:
        bucket["with_expected_top5"] += 1
        if result["top5"]:
            bucket["top5"] += 1
    if result["empty"]:
        bucket["empty"] += 1


def _finalize(bucket: dict) -> dict:
    out = dict(bucket)
    out["top1_rate"] = _rate(bucket["top1"], bucket["with_expected"])
    out["top5_rate"] = _rate(bucket["top5"], bucket["with_expected_top5"])
    out["empty_rate"] = _rate(bucket["empty"], bucket["cases"])
    return out


def aggregate(results: list[dict]) -> dict:
    totals = _empty_bucket()
    by_category = {cat: _empty_bucket() for cat in SUPPORTED_CATEGORIES}
    by_scheme = {scheme: _empty_bucket() for scheme in SUPPORTED_SCHEMES}

    latencies: list[float] = []
    for result in results:
        _accumulate(totals, result)
        cat = by_category.get(result["category"])
        if cat is not None:
            _accumulate(cat, result)
        scheme = by_scheme.get(result["scheme"])
        if scheme is not None:
            _accumulate(scheme, result)
        if not result["error"]:
            latencies.append(result["latency_ms"])

    latency = {
        "count": len(latencies),
        "min_ms": round(min(latencies), 4) if latencies else 0.0,
        "mean_ms": round(sum(latencies) / len(latencies), 4) if latencies else 0.0,
        "p50_ms": round(percentile(latencies, 50), 4),
        "p95_ms": round(percentile(latencies, 95), 4),
        "max_ms": round(max(latencies), 4) if latencies else 0.0,
        "scope": "local Python engine_prototype.Engine.candidates 单次调用耗时",
        "not_ios_metrics": True,
    }
    return {
        "totals": _finalize(totals),
        "by_category": {cat: _finalize(b) for cat, b in by_category.items()},
        "by_scheme": {scheme: _finalize(b) for scheme, b in by_scheme.items()},
        "latency_ms": latency,
    }


def build_report(dataset_path: Path, db_path: Path, results: list[dict], limit: int) -> dict:
    aggregates = aggregate(results)
    totals = aggregates["totals"]
    failed = [r for r in results if (r["expected"] and not r["top1"]) or (r["expectedTop5"] and not r["top5"])]
    return {
        "schema": REPORT_SCHEMA,
        "generated_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "dataset": str(dataset_path),
        "dataset_cases": len(results),
        "engine": {
            "module": str(ENGINE_PATH),
            "db_path": str(db_path),
            "db_exists": db_path.exists(),
            "db_readonly": True,
            "api": "Engine.candidates(raw, scheme, context, limit) -> (segmentation, candidates, correction)",
        },
        "candidate_limit": limit,
        "supported_schemes": list(SUPPORTED_SCHEMES),
        "supported_categories": list(SUPPORTED_CATEGORIES),
        "metrics": totals,
        "aggregates": aggregates,
        "failures": [
            {
                "id": r["id"],
                "category": r["category"],
                "scheme": r["scheme"],
                "raw": r["raw"],
                "context": r["context"],
                "expected": r["expected"],
                "expectedTop5": r["expectedTop5"],
                "actual_top5": r["words"][:TOP_N],
                "actual_count": len(r["words"]),
                "correction": r["correction"],
                "top1": r["top1"],
                "top5": r["top5"],
                "empty": r["empty"],
                "error": r["error"],
            }
            for r in failed
        ],
        "failure_count": len(failed),
        "notes": [
            "指标仅描述本地 Python 引擎原型在合成用例上的实际输出，不构成输入法或模型质量结论。",
            "耗时为本地原型单次调用开销，不代表 Swift/iOS 端性能。",
            "失败用例仅用于后续调优参考，未修改引擎或期望值以强行通过。",
        ],
    }


def format_summary(report: dict) -> str:
    m = report["metrics"]
    latency = report["aggregates"]["latency_ms"]
    lines = [
        "[input-quality] 基线摘要（本地 Python 原型，非 iOS/Swift 指标）",
        f"  dataset       = {report['dataset']}",
        f"  cases         = {report['dataset_cases']}",
        f"  schemes       = {', '.join(report['supported_schemes'])}",
        f"  candidate_limit = {report['candidate_limit']}",
        f"  top1          = {m['top1']}/{m['with_expected']} ({m['top1_rate'] * 100:.2f}%)",
        f"  top5          = {m['top5']}/{m['with_expected_top5']} ({m['top5_rate'] * 100:.2f}%)",
        f"  empty         = {m['empty']}/{m['cases']} ({m['empty_rate'] * 100:.2f}%)",
        f"  errors        = {m['errors']}",
        f"  latency_ms    = p50 {latency['p50_ms']} / p95 {latency['p95_ms']} / max {latency['max_ms']}"
        f"  [{latency['scope']}]",
        f"  failures      = {report['failure_count']}",
    ]
    return "\n".join(lines)


def format_report(report: dict) -> str:
    lines = [format_summary(report), ""]
    for title, block in (("按分类", report["aggregates"]["by_category"]), ("按方案", report["aggregates"]["by_scheme"])):
        lines.append(f"=== {title} ===")
        for name, m in block.items():
            if not m["cases"]:
                continue
            lines.append(
                f"  {name:<9} cases={m['cases']:<4} top1={m['top1']}/{m['with_expected']}"
                f" ({m['top1_rate'] * 100:.2f}%)  top5={m['top5']}/{m['with_expected_top5']}"
                f" ({m['top5_rate'] * 100:.2f}%)  empty={m['empty']} ({m['empty_rate'] * 100:.2f}%)"
            )
        lines.append("")
    if report["failures"]:
        lines.append(f"=== 未达期望用例（{report['failure_count']} 条，供调优参考）===")
        for f in report["failures"]:
            ctx = f" ctx={f['context']!r}" if f["context"] else ""
            lines.append(
                f"  {f['id']} [{f['category']}/{f['scheme']}] raw={f['raw']!r}{ctx}"
                f" expected={f['expected'] or f['expectedTop5']} actual={f['actual_top5']}"
            )
        lines.append("")
    lines.append("=== 说明 ===")
    for note in report["notes"]:
        lines.append(f"  - {note}")
    return "\n".join(lines)


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="灵犀输入法输入质量评测（合成用例，只读引擎原型）")
    parser.add_argument("--dataset", type=Path, default=DEFAULT_DATASET, help="用例 JSON 路径")
    parser.add_argument("--db", type=Path, default=DEFAULT_DB, help="只读词库 SQLite 路径")
    parser.add_argument("--limit", type=int, default=CANDIDATE_LIMIT, help="单次候选数量上限")
    parser.add_argument("--summary", action="store_true", help="仅打印基线摘要")
    parser.add_argument("--output", type=Path, default=None, help="将 JSON 报告写入指定路径")
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_arg_parser().parse_args(argv)

    try:
        cases = load_dataset(args.dataset)
    except DatasetError as exc:
        print(f"[input-quality] 数据集错误: {exc}", file=sys.stderr)
        return EXIT_DATASET

    try:
        engine = load_engine(args.db)
    except EngineError as exc:
        print(f"[input-quality] 引擎错误: {exc}", file=sys.stderr)
        return EXIT_ENGINE

    results = [evaluate_case(engine, case, limit=args.limit) for case in cases]
    report = build_report(args.dataset, args.db, results, args.limit)

    if args.output:
        try:
            args.output.parent.mkdir(parents=True, exist_ok=True)
            args.output.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        except OSError as exc:
            print(f"[input-quality] 报告写入失败: {exc}", file=sys.stderr)
            return EXIT_UNEXPECTED

    print(format_summary(report) if args.summary else format_report(report))
    if args.output:
        print(f"[input-quality] 报告已写入: {args.output}")

    # 报告已生成即视为成功；仅当出现引擎运行期错误时返回非零。
    return EXIT_ENGINE if report["metrics"]["errors"] else EXIT_OK


if __name__ == "__main__":
    sys.exit(main())

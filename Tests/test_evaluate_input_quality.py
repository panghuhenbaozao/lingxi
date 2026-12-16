#!/usr/bin/env python3
"""Tools/evaluate_input_quality.py 的单元测试（标准库 unittest）。

覆盖：
  * 真实语料的元数据校验（条数 / 分类 / 方案 / 唯一性 / 结构），不逐一跑全量性能。
  * 数据集结构校验：缺字段、非法 scheme、重复 id、重复 (scheme, raw)、期望全空等 -> DatasetError。
  * 指标语义：top1 / top5（要求全部命中）/ empty 的判定，用内存假引擎，不依赖词库。
  * 报告结构：失败用例必须带 raw / expected / actual，供调优参考。
  * 退出码：损坏数据集 -> 非零；可生成报告（即使分数很低）-> 0。
  * 词库存在时，跑一条真实用例做端到端校验，并断言词库文件只读未被改动。

用法:
    python -m unittest Tests/test_evaluate_input_quality.py -v
"""
from __future__ import annotations

import importlib.util
import json
import hashlib
import pathlib
import subprocess
import sys
import tempfile
import types
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
EVAL_PATH = ROOT / "Tools" / "evaluate_input_quality.py"
DATASET_PATH = ROOT / "Tools" / "data" / "lingxi_input_eval.json"
DB_PATH = ROOT / "Keyboard" / "Resources" / "pinyin.sqlite"

spec = importlib.util.spec_from_file_location("evaluate_input_quality", EVAL_PATH)
assert spec is not None and spec.loader is not None
evalmod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(evalmod)


def _case(case_id: str, raw: str, **overrides) -> dict:
    base = {
        "id": case_id,
        "category": "typo",
        "scheme": "quanpin",
        "raw": raw,
        "context": None,
        "expected": ["你好"],
        "expectedTop5": None,
        "description": "测试用例",
    }
    base.update(overrides)
    return base


class FakeEngine:
    """最小假引擎：按 raw 返回预设候选词，用于离线校验指标逻辑。"""

    def __init__(self, words_by_raw: dict[str, list[str]]):
        self.words_by_raw = words_by_raw
        self.cache: dict = {}
        self.bigram_cache: dict = {}

    def candidates(self, raw, scheme="quanpin", context=None, limit=30):
        words = self.words_by_raw.get(raw, [])
        cands = [types.SimpleNamespace(word=w, lp=0.0, consumed=len(raw), exact=False) for w in words[:limit]]
        return [], cands, None


class DatasetValidationTests(unittest.TestCase):
    def test_real_corpus_metadata(self):
        cases = evalmod.load_dataset(DATASET_PATH)
        self.assertEqual(329, len(cases))

        ids = [c["id"] for c in cases]
        self.assertEqual(len(ids), len(set(ids)), "用例 id 必须唯一")

        # 语境消歧用例故意复用 raw、只换 context，所以唯一键必须带上 context。
        scheme_raw = [(c["scheme"], c["raw"], c["context"]) for c in cases]
        self.assertEqual(len(scheme_raw), len(set(scheme_raw)), "(scheme, raw, context) 必须唯一")

        for case in cases:
            for key in evalmod.REQUIRED_KEYS:
                self.assertIn(key, case)
            self.assertIn(case["category"], evalmod.SUPPORTED_CATEGORIES)
            self.assertIn(case["scheme"], evalmod.SUPPORTED_SCHEMES)
            self.assertTrue(case["expected"] or case["expectedTop5"], "至少需要一种期望")
            self.assertTrue(case["raw"])
            self.assertIsInstance(case["expected"], list)

    def test_real_corpus_category_and_scheme_balance(self):
        cases = evalmod.load_dataset(DATASET_PATH)
        by_cat: dict[str, int] = {}
        by_scheme: dict[str, int] = {}
        for case in cases:
            by_cat[case["category"]] = by_cat.get(case["category"], 0) + 1
            by_scheme[case["scheme"]] = by_scheme.get(case["scheme"], 0) + 1
        for cat in evalmod.SUPPORTED_CATEGORIES:
            self.assertIn(cat, by_cat, f"分类 {cat} 应出现")
            self.assertGreaterEqual(by_cat[cat], 20, f"分类 {cat} 数量应保持均衡")
        for scheme in evalmod.SUPPORTED_SCHEMES:
            self.assertIn(scheme, by_scheme, f"方案 {scheme} 应出现")
        self.assertIn("quanpin", by_scheme)
        self.assertIn("xiaohe", by_scheme)
        self.assertIn("t9", by_scheme)
        self.assertIn("wubi", by_scheme)

    def test_rejects_missing_field(self):
        bad = _case("c1", "nihao")
        del bad["raw"]
        with self.assertRaises(evalmod.DatasetError):
            evalmod.validate_cases([bad])

    def test_rejects_unsupported_scheme(self):
        with self.assertRaises(evalmod.DatasetError):
            evalmod.validate_cases([_case("c1", "nihao", scheme="abc123")])

    def test_rejects_duplicate_id(self):
        with self.assertRaises(evalmod.DatasetError):
            evalmod.validate_cases([_case("c1", "nihao"), _case("c1", "xianzai")])

    def test_rejects_duplicate_scheme_raw(self):
        with self.assertRaises(evalmod.DatasetError):
            evalmod.validate_cases([_case("c1", "nihao"), _case("c2", "nihao")])

    def test_rejects_empty_expectations(self):
        with self.assertRaises(evalmod.DatasetError):
            evalmod.validate_cases([_case("c1", "nihao", expected=[], expectedTop5=None)])

    def test_rejects_bad_expected_type(self):
        with self.assertRaises(evalmod.DatasetError):
            evalmod.validate_cases([_case("c1", "nihao", expected="你好")])

    def test_rejects_empty_dataset(self):
        with self.assertRaises(evalmod.DatasetError):
            evalmod.validate_cases([])

    def test_rejects_non_list(self):
        with self.assertRaises(evalmod.DatasetError):
            evalmod.validate_cases({"id": "c1"})


class MetricSemanticsTests(unittest.TestCase):
    def test_top1_hit_and_empty(self):
        engine = FakeEngine({"nihao": ["你好", "尼豪"]})
        hit = evalmod.evaluate_case(engine, _case("c1", "nihao"))
        self.assertEqual(["你好", "尼豪"], hit["words"])
        self.assertTrue(hit["top1"])
        self.assertFalse(hit["empty"])

        empty = evalmod.evaluate_case(engine, _case("c2", "zzzzzz"))
        self.assertTrue(empty["empty"])
        self.assertFalse(empty["top1"])

    def test_top1_accepts_alternatives(self):
        engine = FakeEngine({"a": ["乙", "甲"]})
        result = evalmod.evaluate_case(engine, _case("c1", "a", expected=["甲", "乙"]))
        self.assertTrue(result["top1"])

    def test_top5_requires_all_expected_words(self):
        engine = FakeEngine({"b": ["一", "二", "西安", "四", "五", "六"]})
        case = _case("c1", "b", expected=[], expectedTop5=["西安", "五"])
        result = evalmod.evaluate_case(engine, case)
        self.assertTrue(result["top5"])

        case_partial = _case("c2", "b", expected=[], expectedTop5=["西安", "九"])
        result_partial = evalmod.evaluate_case(engine, case_partial)
        self.assertFalse(result_partial["top5"])

    def test_top5_uses_first_five_only(self):
        engine = FakeEngine({"c": ["一", "二", "三", "四", "五", "目标"]})
        case = _case("c1", "c", expected=[], expectedTop5=["目标"])
        result = evalmod.evaluate_case(engine, case)
        self.assertFalse(result["top5"])

    def test_top1_failure_recorded_not_raised(self):
        engine = FakeEngine({"d": ["错词", "另一个"]})
        result = evalmod.evaluate_case(engine, _case("c1", "d", expected=["你好"]))
        self.assertFalse(result["top1"])
        self.assertIsNone(result["error"])


class ReportTests(unittest.TestCase):
    def test_report_structure_and_failures(self):
        engine = FakeEngine({
            "ok": ["你好"],
            "bad": ["错词"],
        })
        cases = [
            _case("c-ok", "ok"),
            _case("c-bad", "bad", expected=["你好"]),
        ]
        results = [evalmod.evaluate_case(engine, c) for c in cases]
        report = evalmod.build_report(DATASET_PATH, DB_PATH, results, evalmod.CANDIDATE_LIMIT)

        self.assertEqual(evalmod.REPORT_SCHEMA, report["schema"])
        self.assertEqual(2, report["dataset_cases"])
        self.assertEqual(1, report["failure_count"])
        failure = report["failures"][0]
        self.assertEqual("c-bad", failure["id"])
        self.assertEqual("bad", failure["raw"])
        self.assertEqual(["你好"], failure["expected"])
        self.assertEqual(["错词"], failure["actual_top5"])
        self.assertIn("by_category", report["aggregates"])
        self.assertIn("by_scheme", report["aggregates"])
        self.assertIn("p50_ms", report["aggregates"]["latency_ms"])
        self.assertIn("p95_ms", report["aggregates"]["latency_ms"])

    def test_percentile_interpolation(self):
        # 标准“线性插值”分位（numpy 默认 linear）：1..100 的中位数是 50.5，而不是 50。
        values = [float(i) for i in range(1, 101)]
        self.assertAlmostEqual(50.5, evalmod.percentile(values, 50), places=6)
        self.assertAlmostEqual(95.05, evalmod.percentile(values, 95), places=6)
        self.assertEqual(0.0, evalmod.percentile([], 50))


class ExitCodeTests(unittest.TestCase):
    def _run(self, dataset_path: pathlib.Path, extra: list[str]) -> subprocess.CompletedProcess:
        return subprocess.run(
            [sys.executable, "-I", str(EVAL_PATH), "--dataset", str(dataset_path), *extra],
            capture_output=True,
            text=True,
            encoding="utf-8",
        )

    def test_malformed_dataset_exits_nonzero(self):
        with tempfile.TemporaryDirectory() as tmp:
            bad = pathlib.Path(tmp) / "bad.json"
            bad.write_text(json.dumps([{"id": "x", "category": "typo"}], ensure_ascii=False), encoding="utf-8")
            proc = self._run(bad, ["--summary"])
            self.assertNotEqual(0, proc.returncode)
            self.assertEqual(evalmod.EXIT_DATASET, proc.returncode)

    def test_missing_dataset_exits_nonzero(self):
        proc = self._run(pathlib.Path("does_not_exist.json"), ["--summary"])
        self.assertEqual(evalmod.EXIT_DATASET, proc.returncode)

    @unittest.skipUnless(DB_PATH.exists(), "词库不存在，跳过端到端退出码测试")
    def test_low_score_still_exits_zero(self):
        with tempfile.TemporaryDirectory() as tmp:
            cases = [
                _case("t1", "zzzzzzzz", expected=["绝不存在的词"]),
                _case("t2", "qqqqqqqq", expected=["另一个不存在的词"]),
            ]
            dataset = pathlib.Path(tmp) / "tiny.json"
            dataset.write_text(json.dumps(cases, ensure_ascii=False), encoding="utf-8")
            out = pathlib.Path(tmp) / "report.json"
            proc = self._run(dataset, ["--summary", "--output", str(out)])
            self.assertEqual(0, proc.returncode, proc.stderr)
            self.assertTrue(out.exists())
            report = json.loads(out.read_text(encoding="utf-8"))
            self.assertEqual(2, report["dataset_cases"])
            self.assertEqual(0, report["metrics"]["top1"])


@unittest.skipUnless(DB_PATH.exists(), "词库不存在，跳过真实引擎端到端测试")
class RealEngineTests(unittest.TestCase):
    def test_single_real_candidate_and_db_untouched(self):
        before = hashlib.sha256(DB_PATH.read_bytes()).hexdigest()
        engine = evalmod.load_engine(DB_PATH)
        cases = evalmod.load_dataset(DATASET_PATH)
        sample = next(c for c in cases if c["expected"])

        result = evalmod.evaluate_case(engine, sample)
        self.assertIsNone(result["error"])
        self.assertIsInstance(result["words"], list)
        self.assertEqual(sample["expected"], result["expected"])
        # 指标必须与实际候选一致，而不是写死的通过标记。
        if result["expected"]:
            self.assertEqual(result["words"][0] in result["expected"], result["top1"])

        after = hashlib.sha256(DB_PATH.read_bytes()).hexdigest()
        self.assertEqual(before, after, "评测不得改动只读词库")


if __name__ == "__main__":
    unittest.main()

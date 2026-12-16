#!/usr/bin/env python3
"""灵犀输入挑战集（lingxi_challenge_v1）完整性守护测试草案。

在独立标注复核完成后，用于守护 Tools/data/lingxi_challenge_v1.json 的数据不变量：

1. 完整性（integrity）：字段、类型、id 格式、expected/expectedTop5 单候选语义。
2. 不相交（disjointness）：集合内部 (scheme, raw, context) 三元组唯一，且与
   Tools/data/lingxi_input_eval.json 的三元组完全不相交（查重只按三元组，
   不参考任何评测结果）。
3. 分类（categories）：category/scheme 取值合法，且 category→scheme 映射一致。
4. 一致的分母（consistent denominators）：每个分类至少 MIN_PER_CATEGORY 条，
   总数至少 MIN_TOTAL 条；context 分类按同拼音配对（每组恰好 2 条、语境与
   期望词互不相同）。
5. 编码一致（code consistency）：以测试内嵌的标注拼音为基准逐条重算——
   全拼 raw 等于标注拼音串、小鹤双拼 raw 等于标注音节的双拼编码、T9 raw 等于
   标注拼音逐字母换算的数字串、五笔 raw 等于内嵌的五笔86双字词编码；
   简拼 raw 等于各音节首字母；typo 分类的 raw 与标注串恰好相差一处编辑。

兼容性：直接调用 Tools/evaluate_input_quality.py 的 validate_cases 校验本数据集，
确保该文件可被 `python Tools/evaluate_input_quality.py --dataset
Tools/data/lingxi_challenge_v1.json` 正常加载评测。

运行：
    python Tests/test_lingxi_challenge.py
    python -m unittest Tests.test_lingxi_challenge -v
"""
from __future__ import annotations

import importlib.util
import json
import re
import sys
import unittest
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DATA_PATH = ROOT / "Tools" / "data" / "lingxi_challenge_v1.json"
EVAL_PATH = ROOT / "Tools" / "data" / "lingxi_input_eval.json"
EVALUATOR_PATH = ROOT / "Tools" / "evaluate_input_quality.py"

CATEGORIES = ("long", "mixed", "typo", "jianpin", "context", "names", "domain", "t9", "wubi")
SCHEMES = ("quanpin", "xiaohe", "t9", "wubi")
REQUIRED_KEYS = ("id", "category", "scheme", "raw", "context", "expected", "expectedTop5", "description")

# 分类 → 允许的方案（冻结时定下的一致映射；t9/wubi 只出现在同名分类）。
CATEGORY_SCHEMES = {
    "long": {"quanpin", "xiaohe"},
    "mixed": {"quanpin", "xiaohe"},
    "typo": {"quanpin", "xiaohe"},
    "jianpin": {"quanpin", "xiaohe"},
    "context": {"quanpin"},
    "names": {"quanpin", "xiaohe"},
    "domain": {"quanpin", "xiaohe"},
    "t9": {"t9"},
    "wubi": {"wubi"},
}

MIN_PER_CATEGORY = 6
MIN_TOTAL = 72

ID_PATTERN = re.compile(r"CH-\d{3}")
T9_PATTERN = re.compile(r"[2-9]+")
WUBI_PATTERN = re.compile(r"[a-z]{4}")
PINYIN_PATTERN = re.compile(r"[a-z]+")

# ---------------------------------------------------------------------------
# 编码换算与标注表
# ---------------------------------------------------------------------------

T9_LETTER = {
    "a": "2", "b": "2", "c": "2",
    "d": "3", "e": "3", "f": "3",
    "g": "4", "h": "4", "i": "4",
    "j": "5", "k": "5", "l": "5",
    "m": "6", "n": "6", "o": "6",
    "p": "7", "q": "7", "r": "7", "s": "7",
    "t": "8", "u": "8", "v": "8",
    "w": "9", "x": "9", "y": "9", "z": "9",
}

XIAOHE_INITIAL_MAP = {"zh": "v", "ch": "i", "sh": "u"}
XIAOHE_FINAL_MAP = {"a": "a", "o": "o", "e": "e", "i": "i", "u": "u", "v": "v"}
XIAOHE_SINGLE_INITIALS = set("bpmfdtnlgkhjqxrzcsyw")
XIAOHE_TWO_LETTER_INITIALS = ("zh", "ch", "sh")


def t9_digits(syllable: str) -> str:
    """按九宫格字母映射，把一个无声调拼音音节换算为数字串。"""
    return "".join(T9_LETTER[ch] for ch in syllable)


def encode_xiaohe(syllable: str) -> str:
    """小鹤双拼编码。仅支持冻结时确认的高置信子集：

    声母 zh/ch/sh 映射为 v/i/u，其余声母不变；韵母仅 a/o/e/i/u/ü(v)。
    超出子集的音节直接报错，防止标注悄悄滑出已核对范围。
    """
    for pre in XIAOHE_TWO_LETTER_INITIALS:
        if syllable.startswith(pre):
            initial, final = pre, syllable[len(pre):]
            break
    else:
        if syllable and syllable[0] in XIAOHE_SINGLE_INITIALS:
            initial, final = syllable[0], syllable[1:]
        else:
            initial, final = "", syllable
    mapped_initial = XIAOHE_INITIAL_MAP.get(initial, initial)
    # j/q/x/y 后的 u 在汉语拼音中实为 ü，小鹤双拼写作 v。
    if final == "u" and mapped_initial in ("j", "q", "x", "y"):
        final = "v"
    if final not in XIAOHE_FINAL_MAP:
        raise AssertionError(f"小鹤双拼标注超出高置信子集: {syllable!r}")
    return mapped_initial + XIAOHE_FINAL_MAP[final]


def canonical_input(tokens, scheme: str) -> str:
    """按方案把标注 token 序列换算为规范输入串。

    token 为 (kind, text)：kind == "py" 是无声调拼音音节，kind == "lat" 是
    原样保留（转小写）的英文片段，用于中英混排用例。
    """
    parts = []
    for kind, text in tokens:
        if kind == "lat":
            parts.append(text.lower())
        elif scheme == "quanpin":
            parts.append(text)
        elif scheme == "xiaohe":
            parts.append(encode_xiaohe(text))
        elif scheme == "t9":
            parts.append(t9_digits(text))
        else:
            raise AssertionError(f"canonical_input 不支持的方案: {scheme!r}")
    return "".join(parts)


def jianpin_of(tokens) -> str:
    """简拼：各拼音音节的首字母（zh/ch/sh 取 z/c/s）。"""
    return "".join(text[0] for kind, text in tokens if kind == "py")


def is_one_edit(a: str, b: str) -> bool:
    """是否恰好相差一处编辑（单字符替换 / 插入 / 删除）。"""
    if a == b:
        return False
    if abs(len(a) - len(b)) > 1:
        return False
    if len(a) == len(b):
        return sum(1 for x, y in zip(a, b) if x != y) == 1
    long_s, short_s = (a, b) if len(a) > len(b) else (b, a)
    i = j = 0
    while i < len(long_s) and j < len(short_s):
        if long_s[i] == short_s[j]:
            j += 1
        i += 1
    return j == len(short_s)


def _py(*syllables):
    return [("py", s) for s in syllables]


# 标注拼音表：key 为期望词，value 为 token 序列。混排词的英文部分用 "lat" 标注。
PINX = {
    # long
    "今天天气真不错": _py("jin", "tian", "tian", "qi", "zhen", "bu", "cuo"),
    "我们明天一起去公园吧": _py("wo", "men", "ming", "tian", "yi", "qi", "yi", "qu", "gong", "yuan", "ba"),
    "你怎么这么晚才回来": _py("ni", "zen", "me", "zhe", "me", "wan", "cai", "hui", "lai"),
    "这个方案我觉得挺好的": _py("zhe", "ge", "fang", "an", "wo", "jue", "de", "ting", "hao", "de"),
    "昨天晚上我和朋友吃饭了": _py("zuo", "tian", "wan", "shang", "wo", "he", "peng", "you", "chi", "fan", "le"),
    "下周末我们去看电影吧": _py("xia", "zhou", "mo", "wo", "men", "qu", "kan", "dian", "ying", "ba"),
    "这道菜做起来其实很简单": _py("zhe", "dao", "cai", "zuo", "qi", "lai", "qi", "shi", "jian", "dan"),
    "麻烦你帮我拿一下快递": _py("ma", "fan", "ni", "bang", "wo", "na", "yi", "xia", "kuai", "di"),
    "一起去读书": _py("yi", "qi", "qu", "du", "shu"),
    "一起努力": _py("yi", "qi", "nu", "li"),
    "周末": _py("zhou", "mo"),
    # mixed
    "今天去shopping": _py("jin", "tian", "qu") + [("lat", "shopping")],
    "发个message给我": _py("fa", "ge") + [("lat", "message")] + _py("gei", "wo"),
    "这个idea不错": _py("zhe", "ge") + [("lat", "idea")] + _py("bu", "cuo"),
    "周末一起climbing": _py("zhou", "mo", "yi", "qi") + [("lat", "climbing")],
    "点个takeaway吧": _py("dian", "ge") + [("lat", "takeaway")] + _py("ba"),
    "搞定了bug": _py("gao", "ding", "le") + [("lat", "bug")],
    "去bookstore": _py("qu") + [("lat", "bookstore")],
    "吃个apple": _py("chi", "ge") + [("lat", "apple")],
    # typo
    "电脑": _py("dian", "nao"),
    "手机": _py("shou", "ji"),
    "网络": _py("wang", "luo"),
    "应该": _py("ying", "gai"),
    "问题": _py("wen", "ti"),
    "帮忙": _py("bang", "mang"),
    "聊天": _py("liao", "tian"),
    "麻烦": _py("ma", "fan"),
    "客气": _py("ke", "qi"),
    "出去": _py("chu", "qu"),
    # jianpin
    "办公室": _py("ban", "gong", "shi"),
    "图书馆": _py("tu", "shu", "guan"),
    "普通话": _py("pu", "tong", "hua"),
    "电影院": _py("dian", "ying", "yuan"),
    "停车场": _py("ting", "che", "chang"),
    "打印机": _py("da", "yin", "ji"),
    "培训班": _py("pei", "xun", "ban"),
    "会议室": _py("hui", "yi", "shi"),
    "计算机": _py("ji", "suan", "ji"),
    # context（同拼音配对）
    "睡觉": _py("shui", "jiao"),
    "水饺": _py("shui", "jiao"),
    "时期": _py("shi", "qi"),
    "湿气": _py("shi", "qi"),
    "知识": _py("zhi", "shi"),
    "只是": _py("zhi", "shi"),
    "意义": _py("yi", "yi"),
    "异议": _py("yi", "yi"),
    "位置": _py("wei", "zhi"),
    "未知": _py("wei", "zhi"),
    # names
    "张伟": _py("zhang", "wei"),
    "王芳": _py("wang", "fang"),
    "刘洋": _py("liu", "yang"),
    "陈静": _py("chen", "jing"),
    "杨涛": _py("yang", "tao"),
    "赵磊": _py("zhao", "lei"),
    "孙悦": _py("sun", "yue"),
    "吴敏": _py("wu", "min"),
    "朱迪": _py("zhu", "di"),
    "李娜": _py("li", "na"),
    # domain
    "互联网": _py("hu", "lian", "wang"),
    "云计算": _py("yun", "ji", "suan"),
    "操作系统": _py("cao", "zuo", "xi", "tong"),
    "神经网络": _py("shen", "jing", "wang", "luo"),
    "化学反应": _py("hua", "xue", "fan", "ying"),
    "基因突变": _py("ji", "yin", "tu", "bian"),
    "节能减排": _py("jie", "neng", "jian", "pai"),
    "市场经济": _py("shi", "chang", "jing", "ji"),
    "数据库": _py("shu", "ju", "ku"),
    "数据": _py("shu", "ju"),
    # t9
    "中国": _py("zhong", "guo"),
    "学生": _py("xue", "sheng"),
    "医院": _py("yi", "yuan"),
    "超市": _py("chao", "shi"),
    "电影": _py("dian", "ying"),
    "世界": _py("shi", "jie"),
    "学习": _py("xue", "xi"),
    "工作": _py("gong", "zuo"),
    "东西": _py("dong", "xi"),
    "米饭": _py("mi", "fan"),
    "飞机": _py("fei", "ji"),
    "老师": _py("lao", "shi"),
}

# 五笔86 双字词编码标注表（双字词规则：每字取前两码，共四码）。
WORD_WUBI = {
    "中国": "khlg",
    "好的": "vbrq",
    "他们": "wbwu",
    "你们": "wqwu",
    "学生": "iptg",
    "时间": "jfuj",
    "时候": "jfwh",
    "中文": "khyy",
    "中间": "khuj",
    "过来": "fpgo",
    "过去": "fpfc",
    "多少": "qqit",
    "明白": "jerr",
    "国家": "lgpe",
    "出来": "bmgo",
}


def _load_json(path: Path):
    with open(path, encoding="utf-8") as fh:
        return json.load(fh)


def _load_evaluator():
    """按路径加载评测器模块，用于兼容性校验（不执行其评测流程）。"""
    spec = importlib.util.spec_from_file_location("lingxi_evaluate_input_quality", EVALUATOR_PATH)
    if spec is None or spec.loader is None:
        return None
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


def _has_cjk(text: str) -> bool:
    return any("一" <= ch <= "鿿" for ch in text)


class LingxiChallengeTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if not DATA_PATH.exists():
            raise unittest.SkipTest(f"找不到挑战集文件: {DATA_PATH}")
        cls.cases = _load_json(DATA_PATH)

    # -- 1. 完整性 ---------------------------------------------------------

    def test_dataset_shape_and_size(self):
        self.assertIsInstance(self.cases, list)
        self.assertGreaterEqual(len(self.cases), MIN_TOTAL,
                                f"冻结集至少需要 {MIN_TOTAL} 条用例，当前 {len(self.cases)} 条")

    def test_field_integrity(self):
        for case in self.cases:
            cid = case.get("id", "<?>")
            self.assertIsInstance(case, dict, f"{cid}: 用例必须是 JSON 对象")
            self.assertEqual(set(case.keys()), set(REQUIRED_KEYS),
                             f"{cid}: 字段集合必须恰为 {REQUIRED_KEYS}")
            self.assertIsInstance(case["id"], str)
            self.assertTrue(case["id"])
            self.assertIn(case["category"], CATEGORIES, f"{cid}: category 非法")
            self.assertIn(case["scheme"], SCHEMES, f"{cid}: scheme 非法")
            self.assertIsInstance(case["raw"], str)
            self.assertTrue(case["raw"])
            self.assertTrue(case["context"] is None or isinstance(case["context"], str),
                            f"{cid}: context 必须是字符串或 null")
            self.assertIsInstance(case["description"], str)
            self.assertTrue(case["description"])

    def test_id_uniqueness_and_format(self):
        ids = [case["id"] for case in self.cases]
        self.assertEqual(len(ids), len(set(ids)), "id 不允许重复")
        for cid in ids:
            self.assertIsNotNone(ID_PATTERN.fullmatch(cid), f"id 格式应为 CH-三位数字: {cid}")

    def test_expected_single_word_semantics(self):
        for case in self.cases:
            cid = case["id"]
            self.assertIsInstance(case["expected"], list)
            self.assertEqual(len(case["expected"]), 1, f"{cid}: expected 必须恰好一个首候选词")
            word = case["expected"][0]
            self.assertIsInstance(word, str)
            self.assertTrue(word)
            self.assertEqual(case["expectedTop5"], [word],
                             f"{cid}: expectedTop5 必须与 expected 同为这一个词")
            self.assertTrue(_has_cjk(word), f"{cid}: 期望词必须含中文")
            self.assertNotRegex(word, r"[A-Z0-9\s]", f"{cid}: 期望词不得含大写字母/数字/空白")

    def test_scheme_raw_shape(self):
        for case in self.cases:
            cid, scheme, raw = case["id"], case["scheme"], case["raw"]
            if scheme == "t9":
                self.assertRegex(raw, T9_PATTERN, f"{cid}: T9 raw 必须是 2-9 的数字串")
                self.assertGreaterEqual(len(raw), 4, f"{cid}: T9 raw 过短")
            elif scheme == "wubi":
                self.assertRegex(raw, WUBI_PATTERN, f"{cid}: 五笔双字词 raw 必须是四位小写字母")
            else:
                self.assertRegex(raw, PINYIN_PATTERN, f"{cid}: 拼音类 raw 必须是小写字母串")
                self.assertGreaterEqual(len(raw), 2, f"{cid}: 拼音类 raw 过短")

    def test_context_field_rule(self):
        for case in self.cases:
            cid = case["id"]
            has_context = case["context"] is not None
            if case["category"] == "context":
                self.assertTrue(has_context, f"{cid}: context 分类必须提供非空语境")
                self.assertTrue(case["context"].strip(), f"{cid}: context 不得为空串")
            else:
                self.assertFalse(has_context, f"{cid}: 非 context 分类的 context 必须为 null")

    # -- 2. 不相交 ---------------------------------------------------------

    def test_internal_disjointness(self):
        triples = [(case["scheme"], case["raw"], case["context"]) for case in self.cases]
        dup = [t for t, n in Counter(triples).items() if n > 1]
        self.assertEqual(dup, [], f"集合内部 (scheme, raw, context) 不允许重复: {dup}")

    def test_disjoint_from_input_eval(self):
        if not EVAL_PATH.exists():
            self.skipTest(f"未找到对照集 {EVAL_PATH}，跳过不相交校验")
        eval_cases = _load_json(EVAL_PATH)
        eval_triples = {(c.get("scheme"), c.get("raw"), c.get("context")) for c in eval_cases}
        mine = {(case["scheme"], case["raw"], case["context"]) for case in self.cases}
        overlap = sorted(mine & eval_triples)
        self.assertEqual(overlap, [],
                         f"与 lingxi_input_eval.json 存在 (scheme, raw, context) 重合: {overlap}")

    # -- 3. 分类与一致的分母 ----------------------------------------------

    def test_category_scheme_consistency(self):
        for case in self.cases:
            cid = case["id"]
            allowed = CATEGORY_SCHEMES[case["category"]]
            self.assertIn(case["scheme"], allowed,
                          f"{cid}: category={case['category']} 不允许 scheme={case['scheme']}")

    def test_category_coverage_denominators(self):
        counts = Counter(case["category"] for case in self.cases)
        for cat in CATEGORIES:
            self.assertGreaterEqual(
                counts.get(cat, 0), MIN_PER_CATEGORY,
                f"分类 {cat} 至少需要 {MIN_PER_CATEGORY} 条，当前 {counts.get(cat, 0)} 条")

    def test_context_pairing(self):
        """context 分类必须按同拼音成对：每组恰好 2 条，语境与期望词互不相同。"""
        groups = {}
        for case in self.cases:
            if case["category"] == "context":
                groups.setdefault(case["raw"], []).append(case)
        self.assertTrue(groups, "context 分类不得为空")
        for raw, group in groups.items():
            self.assertEqual(len(group), 2, f"同拼音 {raw!r} 应恰好配对 2 条，实际 {len(group)} 条")
            contexts = [c["context"] for c in group]
            words = [c["expected"][0] for c in group]
            self.assertNotEqual(contexts[0], contexts[1], f"{raw!r}: 配对的语境必须不同")
            self.assertNotEqual(words[0], words[1], f"{raw!r}: 配对的期望词必须不同")

    # -- 4. 编码正确 -------------------------------------------------------

    def test_annotations_complete(self):
        for case in self.cases:
            cid, word = case["id"], case["expected"][0]
            if case["scheme"] != "wubi":
                self.assertIn(word, PINX, f"{cid}: 期望词 {word!r} 缺少拼音标注")
            if case["scheme"] == "wubi":
                self.assertIn(word, WORD_WUBI, f"{cid}: 五笔词 {word!r} 缺少五笔编码标注")

    def test_correct_codes(self):
        for case in self.cases:
            cid = case["id"]
            scheme, raw, category = case["scheme"], case["raw"], case["category"]
            word = case["expected"][0]
            if scheme == "wubi":
                self.assertEqual(raw, WORD_WUBI[word],
                                 f"{cid}: 五笔 raw={raw!r} 与标注编码 {WORD_WUBI[word]!r} 不符")
                continue
            tokens = PINX[word]
            if category == "jianpin":
                self.assertEqual(raw, jianpin_of(tokens),
                                 f"{cid}: 简拼 raw={raw!r} 与首字母串不符")
            else:
                full = canonical_input(tokens, scheme)
                if category == "typo":
                    self.assertNotEqual(raw, full, f"{cid}: typo raw 不得与标注串相同")
                    self.assertTrue(is_one_edit(raw, full),
                                    f"{cid}: typo raw={raw!r} 与标注串 {full!r} 不是恰好一处编辑")
                else:
                    self.assertEqual(raw, full,
                                     f"{cid} [{category}/{scheme}]: raw={raw!r} 与标注串 {full!r} 不符")

    # -- 5. 与评测器的兼容性 -----------------------------------------------

    def test_evaluator_validate_accepts(self):
        if not EVALUATOR_PATH.exists():
            self.fail(f"找不到评测器 {EVALUATOR_PATH}，无法校验兼容性")
        module = _load_evaluator()
        self.assertIsNotNone(module)
        validate = getattr(module, "validate_cases", None)
        self.assertTrue(callable(validate), "评测器未提供 validate_cases")
        try:
            validate(self.cases)
        except Exception as exc:
            self.fail(f"评测器 validate_cases 拒绝本数据集: {type(exc).__name__}: {exc}")


if __name__ == "__main__":
    unittest.main()

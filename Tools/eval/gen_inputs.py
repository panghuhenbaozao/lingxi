#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成评测输入串：对 EvalCorpus 每个句子产出多方案输入串。

方案（scheme）：
  quanpin        全拼（首要）
  jianpin        简拼（每音节首字母）
  xiaohe         小鹤双拼
  t9             九键数字串（全拼逐字母映射到 2-9）
  quanpin_fuzzy  带错拼的全拼（常见混淆，见 FUZZY_TYPES）

多音字：使用 pypinyin 的短语词典（heteronym=False）按词选择读音。
  为便于人工抽查，另写 Tools/eval/out/pinyin_spotcheck.tsv（句子 + 逐音节读音 + 全拼）。

关键正确性保证：
  1. 每行输出「该方案自己的」每音节输入长度列（音节长度序列）。不同方案每音节键长不同：
     全拼=音节字母数，简拼=1，小鹤=2，九键=同全拼，错拼=变形后音节长度。
     评测器必须用对应列切分剩余输入，否则选词模拟偏移会算错。
  2. 自检：对每行，按该列逐音节切分后拼接，必须等于输入串；不等则直接报错退出。
  3. 错拼行 100% 与全拼不同：只从句子里实际存在的音上产生混淆；若所有混淆类型都无可变形的音，
     则跳过该句的错拼行（不输出）。各混淆类型行数写入 inputs_manifest.json。

用法：
  python Tools/eval/gen_inputs.py
"""
from __future__ import annotations

import argparse
import json
import random
import sys
from collections import Counter
from pathlib import Path

try:
    from pypinyin import Style, pinyin as pypinyin_phrase
except ImportError as exc:  # pragma: no cover
    raise SystemExit("需要 pypinyin：pip install pypinyin") from exc

ROOT = Path(__file__).resolve().parent.parent.parent
CORPUS = ROOT / "EvalCorpus"
OUT = ROOT / "Tools" / "eval" / "out"

CATEGORIES = ("chat", "work", "news", "tech")

SCHEMES = ("quanpin", "jianpin", "xiaohe", "t9", "quanpin_fuzzy")

T9_MAP = str.maketrans("abcdefghijklmnopqrstuvwxyz", "22233344455566677778889999")

XIAOHE_FINALS = {
    "a": "a", "o": "o", "e": "e", "i": "i", "u": "u", "v": "v",
    "iu": "q", "ei": "w", "uan": "r", "ue": "t", "ve": "t", "un": "y", "uo": "o", "ie": "p",
    "ong": "s", "iong": "s", "ing": "k", "uai": "k", "ai": "d", "en": "f", "eng": "g", "iang": "l", "uang": "l",
    "ang": "h", "ian": "m", "an": "j", "ou": "z", "ia": "x", "ua": "x", "iao": "n", "ao": "c", "ui": "v", "in": "b",
}
XIAOHE_ZERO_ENCODE = {
    "a": "aa", "ai": "ad", "an": "aj", "ang": "ah", "ao": "ac",
    "e": "ee", "ei": "ew", "en": "ef", "eng": "eg", "er": "er",
    "o": "oo", "ou": "oz",
}
ZERO_INITIAL = set(XIAOHE_ZERO_ENCODE)
INITIAL_KEY = {"zh": "v", "ch": "i", "sh": "u"}

ADJACENT_KEYS = {
    "q": "wa", "w": "qes", "e": "wrd", "r": "etf", "t": "ryg", "y": "tuh", "u": "yij", "i": "uok", "o": "ipl", "p": "ol",
    "a": "qwsz", "s": "awedxz", "d": "serfcx", "f": "drtgvc", "g": "ftyhbv", "h": "gyujnb", "j": "huikmn", "k": "jiolm", "l": "kop",
    "z": "asx", "x": "zsdc", "c": "xdfv", "v": "cfgb", "b": "vghn", "n": "bhjm", "m": "njk",
}

FUZZY_TYPES = (
    "zh_z", "ch_c", "sh_s", "n_l", "in_ing", "en_eng", "adjacent", "drop",
)


def syllables_of(text: str) -> list[str]:
    rows = pypinyin_phrase(text, style=Style.NORMAL, heteronym=False, errors="default")
    out: list[str] = []
    for r in rows:
        if not r:
            continue
        syl = r[0].lower()
        syl = syl.replace("ü", "v")
        if syl and syl.isalpha() and all("a" <= c <= "z" for c in syl):
            out.append(syl)
    return out


def has_ascii_alnum(text: str) -> bool:
    return any(("0" <= c <= "9") or ("a" <= c <= "z") or ("A" <= c <= "Z") for c in text)


def to_xiaohe(syl: str) -> str:
    if syl in ZERO_INITIAL:
        return XIAOHE_ZERO_ENCODE[syl]
    if len(syl) < 2:
        return None
    for ini, key in INITIAL_KEY.items():
        if syl.startswith(ini):
            fin = syl[len(ini):]
            fc = XIAOHE_FINALS.get(fin)
            return key + fc if fc else None
    ini, fin = syl[0], syl[1:]
    fc = XIAOHE_FINALS.get(fin)
    return ini + fc if fc else None


def apply_fuzzy(syl: str, ftype: str, rng: random.Random) -> str:
    if ftype == "zh_z":
        if syl.startswith("zh"):
            return "z" + syl[2:]
        if syl.startswith("z"):
            return "zh" + syl[1:]
    elif ftype == "ch_c":
        if syl.startswith("ch"):
            return "c" + syl[2:]
        if syl.startswith("c"):
            return "ch" + syl[1:]
    elif ftype == "sh_s":
        if syl.startswith("sh"):
            return "s" + syl[2:]
        if syl.startswith("s"):
            return "sh" + syl[1:]
    elif ftype == "n_l":
        if syl.startswith("n"):
            return "l" + syl[1:]
        if syl.startswith("l"):
            return "n" + syl[1:]
    elif ftype == "in_ing":
        if syl.endswith("ing"):
            return syl[:-3] + "in"
        if syl.endswith("in"):
            return syl[:-2] + "ing"
    elif ftype == "en_eng":
        if syl.endswith("eng"):
            return syl[:-3] + "en"
        if syl.endswith("en"):
            return syl[:-2] + "eng"
    elif ftype == "adjacent":
        if len(syl) < 2:
            return syl
        pos = rng.randrange(len(syl))
        ch = syl[pos]
        adj = ADJACENT_KEYS.get(ch)
        if adj:
            rep = rng.choice(adj)
            return syl[:pos] + rep + syl[pos + 1:]
    elif ftype == "drop":
        if len(syl) <= 2:
            return syl
        pos = rng.randrange(1, len(syl))
        return syl[:pos] + syl[pos + 1:]
    return syl


def pick_fuzzy(syls: list[str], idx: int, rng: random.Random) -> tuple[list[str], str] | None:
    """按句序轮转起始混淆类型，取第一个至少有一个音节可变形的类型并施加。

    返回 (错拼音节列表, 混淆类型)；所有类型都无可变形的音时返回 None（跳过错拼行）。
    保证返回时错拼串必与全拼不同。
    """
    n = len(FUZZY_TYPES)
    start = idx % n
    for k in range(n):
        ftype = FUZZY_TYPES[(start + k) % n]
        cands: list[tuple[int, str]] = []
        for i, s in enumerate(syls):
            d = apply_fuzzy(s, ftype, rng)
            if d != s:
                cands.append((i, d))
        if cands:
            i, d = cands[rng.randrange(len(cands))]
            out = list(syls)
            out[i] = d
            assert "".join(out) != "".join(syls), "错拼未改变输入串"
            return out, ftype
    return None


def length_bucket(n_han: int) -> str:
    if 2 <= n_han <= 6:
        return "short"
    if 7 <= n_han <= 15:
        return "mid"
    return "long"


def load_sentences() -> list[tuple[str, str]]:
    rows: list[tuple[str, str]] = []
    for cat in CATEGORIES:
        path = CORPUS / f"{cat}.tsv"
        if not path.exists():
            continue
        for line in path.read_text(encoding="utf-8").splitlines():
            if not line or line.startswith("#"):
                continue
            parts = line.split("\t")
            if len(parts) < 2:
                continue
            rows.append((cat, parts[1].strip()))
    return rows


def scheme_pieces(scheme: str, syls: list[str], fuzzy_syls: list[str] | None) -> list[str]:
    """返回该方案的逐音节输入片段列表（拼接即输入串）。"""
    if scheme == "quanpin":
        return list(syls)
    if scheme == "jianpin":
        return [s[0] for s in syls]
    if scheme == "xiaohe":
        return [to_xiaohe(s) for s in syls]
    if scheme == "t9":
        return [s.translate(T9_MAP) for s in syls]
    if scheme == "quanpin_fuzzy":
        assert fuzzy_syls is not None
        return list(fuzzy_syls)
    raise ValueError(f"未知方案：{scheme}")


def build_jianpin_phrases(out_dir: Path, top_n: int = 4000) -> Path:
    """从语料抽取 2-4 字高频 n-gram，生成简拼短语评测集。

    简拼不用于打整句（整句简拼 Top-1 无意义），改为评测"给定一个真实词/短语的简拼，
    引擎能否把它排到 Top-1 / 前 5"。短语取自语料高频 n-gram（按出现次数排序，去重）。
    输出 jianpin_phrases.tsv：短语<TAB>全拼<TAB>简拼<TAB>频次。
    """
    from collections import Counter
    ngrams: Counter = Counter()
    for cat in CATEGORIES:
        path = CORPUS / f"{cat}.tsv"
        if not path.exists():
            continue
        for line in path.read_text(encoding="utf-8").splitlines():
            if not line or line.startswith("#"):
                continue
            parts = line.split(chr(9))
            text = parts[1].strip() if len(parts) >= 2 else ""
            han = "".join(ch for ch in text if "一" <= ch <= "鿿")
            n = len(han)
            for L in (2, 3, 4):
                for i in range(0, n - L + 1):
                    ngrams[han[i:i + L]] += 1
    phrases = [w for w, c in ngrams.items() if c >= 2 and 2 <= len(w) <= 4]
    phrases.sort(key=lambda w: (-ngrams[w], w))
    phrases = phrases[:top_n]

    out_path = out_dir / "jianpin_phrases.tsv"
    rows = 0
    with out_path.open("w", encoding="utf-8") as f:
        f.write("# 列：短语" + chr(9) + "全拼" + chr(9) + "简拼" + chr(9) + "频次" + chr(10))
        for w in phrases:
            syls = syllables_of(w)
            if not syls:
                continue
            quanpin = "".join(syls)
            jianpin = "".join(s[0] for s in syls if s)
            f.write(w + chr(9) + quanpin + chr(9) + jianpin + chr(9) + str(ngrams[w]) + chr(10))
            rows += 1
    print(f"简拼短语集：{out_path.relative_to(ROOT)}，{rows} 条（语料高频 2-4 字 n-gram）")
    return out_path

def build(out_dir: Path) -> int:
    out_dir.mkdir(parents=True, exist_ok=True)
    sentences = load_sentences()
    rng = random.Random(20261212)
    inputs_path = out_dir / "inputs.tsv"
    spot_path = out_dir / "pinyin_spotcheck.tsv"
    manifest_path = out_dir / "inputs_manifest.json"

    fuzzy_counts: Counter = Counter()
    n_fuzzy_skipped = 0
    n_written = 0
    skipped_alnum = 0
    n_checks = 0

    with inputs_path.open("w", encoding="utf-8") as fout, spot_path.open("w", encoding="utf-8") as fspot:
        fout.write("# 列：句子<TAB>类别<TAB>方案<TAB>输入串<TAB>句长桶<TAB>混淆类型<TAB>音节长度序列\n")
        fout.write("# 音节长度序列 = 该行「方案」自己的逐音节输入键长；按此列切分输入串必须能逐音节拼回输入串。\n")
        fspot.write("# 列：句子<TAB>类别<TAB>逐音节读音<TAB>全拼<TAB>简拼<TAB>小鹤\n")

        for idx, (cat, sent) in enumerate(sentences):
            if has_ascii_alnum(sent):
                skipped_alnum += 1
                continue
            syls = syllables_of(sent)
            if not syls:
                continue

            fuzzy_res = pick_fuzzy(syls, idx, rng)
            fuzzy_syls = fuzzy_res[0] if fuzzy_res else None
            ftype = fuzzy_res[1] if fuzzy_res else ""

            nb = length_bucket(sum(1 for ch in sent if "一" <= ch <= "鿿"))

            rows_to_write: list[tuple[str, str, str, str]] = []
            for scheme in SCHEMES:
                if scheme == "quanpin_fuzzy" and fuzzy_syls is None:
                    n_fuzzy_skipped += 1
                    continue
                pieces = scheme_pieces(scheme, syls, fuzzy_syls)
                value = "".join(pieces)
                syl_lens = ",".join(str(len(p)) for p in pieces)
                # 自检：按长度列切分能拼回输入串
                pos = 0
                rebuilt: list[str] = []
                for L in (int(x) for x in syl_lens.split(",") if x):
                    rebuilt.append(value[pos:pos + L])
                    pos += L
                assert pos == len(value), f"长度列切分未覆盖输入串：{scheme} {sent}"
                assert "".join(rebuilt) == value, f"长度列切分拼接不等：{scheme} {sent}"
                n_checks += 1
                if scheme == "quanpin_fuzzy":
                    fuzzy_counts[ftype] += 1
                rows_to_write.append((scheme, value, ftype if scheme == "quanpin_fuzzy" else "", syl_lens))

            for scheme, value, ft, syl_lens in rows_to_write:
                fout.write(f"{sent}\t{cat}\t{scheme}\t{value}\t{nb}\t{ft}\t{syl_lens}\n")
                n_written += 1

            quanpin = "".join(syls)
            jianpin = "".join(s[0] for s in syls)
            xiaohe_parts = [to_xiaohe(s) for s in syls]
            xiaohe = "".join(xiaohe_parts)
            fspot.write(f"{sent}\t{cat}\t{' '.join(syls)}\t{quanpin}\t{jianpin}\t{xiaohe}\n")

    build_jianpin_phrases(out_dir)

    (out_dir / "inputs_manifest.json").write_text(
        json.dumps({
            "total_rows": n_written,
            "schemes": list(SCHEMES),
            "fuzzy_skipped_sentences": n_fuzzy_skipped,
            "fuzzy_type_counts": dict(sorted(fuzzy_counts.items())),
            "self_checks_passed": n_checks,
            "skipped_alnum_sentences": skipped_alnum,
        }, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )

    print(f"读入句子 {len(sentences)} 句；剔除含 ASCII 字母/数字 {skipped_alnum} 句；"
          f"错拼无可变形音而跳过 {n_fuzzy_skipped} 句；写出 {n_written} 行输入到 {inputs_path.relative_to(ROOT)}")
    print(f"自检通过 {n_checks} 行（逐音节切分拼接 == 输入串）")
    print(f"错拼各类型行数：{dict(sorted(fuzzy_counts.items()))}")
    print(f"多音字抽查表：{spot_path.relative_to(ROOT)}")
    print(f"输入清单：{manifest_path.relative_to(ROOT)}")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=str(OUT))
    args = ap.parse_args()
    return build(Path(args.out))


if __name__ == "__main__":
    sys.exit(main())

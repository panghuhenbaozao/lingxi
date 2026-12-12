#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""构建 EvalCorpus：从许可清楚的来源准备评测句子，分四类存放。

来源（详见 EvalCorpus/LICENSES.md）：
  - Tatoeba cmn（中文句子），CC BY 2.0 FR。
    文件：EvalCorpus/_raw/cmn_sentences.tsv.bz2
    格式：<id>\\t<lang>\\t<text>

处理流程：
  1. 繁体转简体（opencc t2s）
  2. 清洗：去空白、要求汉字数 >= 2、汉字占比 >= 0.5、句长 2..60
  3. 过滤英文/数字过多的句子（ASCII 字母数字占比过高或含长英文单词）
  4. 按句长分桶：短 2-6 / 中 7-15 / 长 16+
  5. 关键词分类到 聊天口语 / 工作 / 新闻 / 技术，未命中归入 聊天口语
  6. 去重（归一化文本）
  7. 按 (类别, 句长桶) 分层抽样到目标配额，写出每类一个 TSV + manifest

用法：
  python Tools/eval/build_corpus.py            # 使用已下载的 _raw 文件
  python Tools/eval/build_corpus.py --probe    # 只打印分类分布，不写文件
"""
from __future__ import annotations

import argparse
import bz2
import hashlib
import json
import random
import re
import sys
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
RAW = ROOT / "EvalCorpus" / "_raw" / "cmn_sentences.tsv.bz2"
OUT = ROOT / "EvalCorpus"

CATEGORIES = ("chat", "work", "news", "tech")
CATEGORY_ZH = {
    "chat": "聊天口语",
    "work": "工作",
    "news": "新闻",
    "tech": "技术",
}

# 分类关键词（子串匹配，命中即计入该类；一句可命中多类，取命中数最多者，平手时按优先级）
CATEGORY_KEYWORDS: dict[str, list[str]] = {
    "tech": [
        "电脑", "手机", "软件", "程序", "代码", "系统", "网络", "数据", "算法", "数据库",
        "服务器", "编程", "开发", "技术", "人工智能", "模型", "芯片", "电池", "屏幕",
        "应用", "文件", "版本", "功能", "设备", "接口", "电子", "科技", "计算机", "运行",
        "安装", "下载", "上传", "云端", "程序", "编程", "编程", "代码", "系统", "算法",
        "像素", "内存", "处理器", "操作系统", "数据库", "编程", "脚本", "编程",
    ],
    "work": [
        "工作", "公司", "项目", "会议", "同事", "老板", "员工", "经理", "客户", "订单",
        "合同", "报告", "加班", "上班", "下班", "工资", "团队", "部门", "业务", "邮件",
        "方案", "进度", "考核", "招聘", "面试", "汇报", "审批", "预算", "业绩", "岗位",
        "职责", "会议", "同事", "职场", "加班", "项目",
    ],
    "news": [
        "新闻", "报道", "记者", "政府", "总统", "主席", "国家", "宣布", "表示", "消息",
        "事件", "发生", "事故", "发布", "声明", "政策", "经济", "增长", "下降", "国际",
        "全球", "各地", "近日", "日前", "据报", "调查", "公布", "表明", "指出", "称",
        "选举", "议会", "外交", "气候", "疫情", "受灾", "救援",
    ],
}
# 类别平手时的优先级（越靠前越优先）
CATEGORY_PRIORITY = ("news", "tech", "work", "chat")

HAN_RE = re.compile(r"[一-鿿]")
ASCII_ALNUM_RE = re.compile(r"[A-Za-z0-9]")
LATIN_WORD_RE = re.compile(r"[A-Za-z]{4,}")

# 每类目标句数（总数约 4,000）
TARGETS = {"chat": 2000, "work": 700, "news": 700, "tech": 700}
LENGTH_BUCKETS = (("short", 2, 6), ("mid", 7, 15), ("long", 16, 60))


def length_bucket(n_han: int) -> str:
    for name, lo, hi in LENGTH_BUCKETS:
        if lo <= n_han <= hi:
            return name
    return "long"


# 常见音译人名/译名（Tatoeba 翻译腔高频，降采样用）
TRANSLIT_NAMES = (
    "汤姆", "玛丽", "约翰", "彼得", "保罗", "安娜", "丽莎", "苏珊", "大卫", "罗伯特",
    "迈克尔", "詹姆斯", "威廉", "乔治", "杰克", "露西", "莉莉", "亨利", "理查德", "查尔斯",
    "爱德华", "玛格丽特", "凯瑟琳", "伊丽莎白", "史密斯", "约翰逊", "布朗", "戴维斯", "米勒",
    "威尔逊", "泰勒", "托马斯", "克里斯", "托尼", "山姆", "本", "卡尔", "弗兰克", "哈里",
    "玛丽", "简", "凯特", "琳达", "帕梅拉", "桑德拉", "维拉", "伊芙琳", "芭芭拉", "朱莉",
)
# 含译名句子在每类中的占比上限
NAME_FRACTION = 0.05


def has_translit_name(text: str) -> bool:
    return any(n in text for n in TRANSLIT_NAMES)


def classify(text: str) -> str:
    hits = {c: sum(1 for k in kws if k in text) for c, kws in CATEGORY_KEYWORDS.items()}
    best = max(hits.values())
    if best == 0:
        return "chat"
    winners = [c for c, h in hits.items() if h == best]
    for c in CATEGORY_PRIORITY:
        if c in winners:
            return c
    return winners[0]


def clean_and_filter(text: str) -> tuple[str, str] | None:
    """返回 (归一化文本, 长度桶)；不满足则 None。"""
    t = text.strip()
    # 去掉首尾空白与控制字符，保留中文标点
    t = re.sub(r"[\r\n\t]+", " ", t).strip()
    if not t:
        return None
    han = len(HAN_RE.findall(t))
    if han < 2:
        return None
    ratio = han / max(1, len(t))
    if ratio < 0.5:
        return None
    # 过滤英文/数字过多：ASCII 字母数字占比 > 25% 或含 4+ 字母英文单词
    alnum = len(ASCII_ALNUM_RE.findall(t))
    if alnum / max(1, len(t)) > 0.25:
        return None
    if LATIN_WORD_RE.search(t):
        return None
    if not (2 <= han <= 60):
        return None
    return t, length_bucket(han)


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


RAW_URL = "https://downloads.tatoeba.org/exports/per_language/cmn/cmn_sentences.tsv.bz2"


def ensure_raw() -> Path:
    """确保原始语料存在；缺失时尝试自动下载（让 CI 自包含）。"""
    if RAW.exists():
        return RAW
    import urllib.request
    RAW.parent.mkdir(parents=True, exist_ok=True)
    print(f"原始语料缺失，自动下载：{RAW_URL}")
    urllib.request.urlretrieve(RAW_URL, RAW)
    return RAW


def load_tatoeba() -> list[tuple[str, str, str]]:
    ensure_raw()
    try:
        from opencc import OpenCC  # type: ignore
    except ImportError as exc:  # pragma: no cover
        raise SystemExit("需要 opencc：pip install opencc-python-reimplemented") from exc
    cc = OpenCC("t2s")
    rows: list[tuple[str, str, str]] = []
    with bz2.open(RAW, "rt", encoding="utf-8") as f:
        for line in f:
            parts = line.rstrip("\n").split("\t")
            if len(parts) < 3:
                continue
            sid, lang, text = parts[0], parts[1], parts[2]
            if lang != "cmn":
                continue
            simplified = cc.convert(text)
            rows.append((sid, simplified, text))
    return rows


def build(probe: bool) -> int:
    rows = load_tatoeba()
    buckets: dict[tuple[str, str], list[tuple[str, str]]] = defaultdict(list)
    seen: set[str] = set()
    cat_counts = defaultdict(int)
    total_filtered = 0
    total_kept = 0

    for sid, simplified, _orig in rows:
        cf = clean_and_filter(simplified)
        if cf is None:
            total_filtered += 1
            continue
        text, lb = cf
        norm = re.sub(r"[\s\.\!\?\,]+", "", text).lower()
        if norm in seen:
            total_filtered += 1
            continue
        seen.add(norm)
        cat = classify(text)
        cat_counts[cat] += 1
        buckets[(cat, lb)].append((text, sid))
        total_kept += 1

    print(f"Tatoeba cmn 读入 {len(rows)} 行；清洗/过滤/去重后保留 {total_kept} 句（剔除 {total_filtered}）")
    print("分类分布（去重后）：")
    for c in CATEGORIES:
        print(f"  {c:5s}({CATEGORY_ZH[c]}): {cat_counts[c]}")

    if probe:
        for c in CATEGORIES:
            for lb, _lo, _hi in LENGTH_BUCKETS:
                print(f"  probe {c}/{lb}: {len(buckets[(c, lb)])}")
        return 0

    rng = random.Random(20261212)
    manifest_rows: list[dict] = []
    written: dict[str, int] = {}

    OUT.mkdir(parents=True, exist_ok=True)
    for cat in CATEGORIES:
        target = TARGETS[cat]
        name_cap = max(1, int(round(target * NAME_FRACTION)))
        # 在 (类别, 句长桶) 内分层抽样到目标；按桶比例分配
        bucket_totals = {lb: len(buckets[(cat, lb)]) for lb, _, _ in LENGTH_BUCKETS}
        pool_total = sum(bucket_totals.values())
        picked: list[tuple[str, str]] = []
        for lb, _lo, _hi in LENGTH_BUCKETS:
            share = bucket_totals[lb] / pool_total if pool_total else 0
            n = int(round(target * share))
            pool = list(buckets[(cat, lb)])
            rng.shuffle(pool)
            picked.extend(pool[: min(n, len(pool))])
        # 若不足目标，从该类所有桶补
        if len(picked) < target:
            extra = [x for (c2, _lb), lst in buckets.items() if c2 == cat for x in lst]
            rng.shuffle(extra)
            have = {t for t, _ in picked}
            for t, sid in extra:
                if len(picked) >= target:
                    break
                if t in have:
                    continue
                picked.append((t, sid))
                have.add(t)
        # 译名降采样：含常见音译人名的句子每类封顶 name_cap 条，缺口用非译名句补足
        names = [x for x in picked if has_translit_name(x[0])]
        nons = [x for x in picked if not has_translit_name(x[0])]
        if len(names) > name_cap:
            rng.shuffle(names)
            keep_names = names[:name_cap]
            need = target - len(keep_names) - len(nons)
            if need > 0:
                picked_texts = {t for t, _ in picked}
                filler = [x for (c2, _lb), lst in buckets.items() if c2 == cat for x in lst
                          if not has_translit_name(x[0]) and x[0] not in picked_texts]
                rng.shuffle(filler)
                nons.extend(filler[:need])
            picked = keep_names + nons
        else:
            picked = names + nons
        rng.shuffle(picked)
        out_path = OUT / f"{cat}.tsv"
        with out_path.open("w", encoding="utf-8") as f:
            f.write("# 类别：%s（%s）  来源：Tatoeba cmn，CC BY 2.0 FR。每行：句ID<TAB>句子\n" % (cat, CATEGORY_ZH[cat]))
            for text, sid in picked:
                f.write(f"{sid}\t{text}\n")
        written[cat] = len(picked)
        print(f"写出 {out_path.relative_to(ROOT)}: {len(picked)} 句")

    manifest = {
        "source": "Tatoeba cmn (https://tatoeba.org), CC BY 2.0 FR",
        "raw_file": RAW.relative_to(ROOT).as_posix(),
        "raw_sha256": sha256_file(RAW),
        "license": "CC BY 2.0 FR (https://creativecommons.org/licenses/by/2.0/fr/)",
        "categories": {c: {"zh": CATEGORY_ZH[c], "count": written[c]} for c in CATEGORIES},
        "total": sum(written.values()),
        "length_buckets": {lb: (lo, hi) for lb, lo, hi in LENGTH_BUCKETS},
        "name_fraction_cap": NAME_FRACTION,
        "generated_by": "Tools/eval/build_corpus.py",
    }
    (OUT / "manifest.json").write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    print(f"合计 {sum(written.values())} 句；manifest 写入 EvalCorpus/manifest.json")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--probe", action="store_true", help="只打印分布，不写文件")
    args = ap.parse_args()
    return build(probe=args.probe)


if __name__ == "__main__":
    sys.exit(main())

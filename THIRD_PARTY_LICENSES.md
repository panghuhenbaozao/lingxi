# Third-Party Licenses & Data Attributions

Lingxi's own source code (`App/`, `Keyboard/`, `Shared/`, `Server/`, `CloudflareWorker/`, `Tools/`, `Tests/`) is licensed under the **MIT License** (see `LICENSE`). Data files listed as project-authored below are covered by that MIT license unless their own header says otherwise.

This file lists every file under `Tools/data/` plus generated resources, with upstream URL, version/date, license and verification status. Machine-readable sizes, SHA-256 hashes and IPA-bundling flags live in `Tools/data/SOURCES.lock.json` (checked by `Tests/test_licenses_manifest.py`).

**Status honesty:** upstream license files were checked over HTTPS on 2026-12-20 where marked "verified". Items marked **unverified** are *not* claimed to be complete or cleared; they need a human license review before any release that relies on them. Several upstream dictionaries compile secondary sources listed in their own file headers (e.g. THUOCL, Tencent word vectors, CNS11643); those secondary terms have not been separately reviewed here.

## Bundled in the release `.ipa` (indirectly)

`project.yml` copies only `Keyboard/Resources/pinyin.sqlite` and `Keyboard/Resources/supplement_lexicon.tsv` into the `LingxiKeyboard` extension. `Tools/data/wowtype/zh-extra.tsv` is not copied as a file but is transcribed into `Shared/EmojiCatalog.swift`, which is compiled into both targets.

| Source | Files | Upstream | License | Status |
|---|---|---|---|---|
| rime-ice (雾凇拼音) | `Tools/data/rime_ice/8105.dict.yaml`, `Tools/data/rime_ice/base.dict.yaml`, `Tools/data/rime_ice/en.dict.yaml`, `Tools/data/rime_ice/en_ext.dict.yaml`, `Tools/data/rime_ice/ext.dict.yaml`, `Tools/data/rime_ice/others.dict.yaml` | https://github.com/iDvel/rime-ice (local snapshot 2026-11-18; declared versions 2026-08-08 to 2026-11-01) | GPL-3.0 | Upstream `LICENSE` verified 2026-12-20. Local files: `8105`, `en`, `others` byte-identical to upstream `main`; `base`, `en_ext`, `ext` differ (upstream moved after the snapshot). Compiled into `pinyin.sqlite`. Secondary sources named in headers: THUOCL, 现代汉语常用词表, Tencent word vectors, google-10000-english, rime-melt, rime-essay-simp; **terms unverified**. |
| rime-wubi (五笔 86) | `Tools/data/rime_wubi/wubi86.dict.yaml` | https://github.com/rime/rime-wubi (v0.7, snapshot 2026-11-19) | LGPL-3.0 | Upstream `LICENSE` verified; file byte-identical to upstream `master`. Compiled into `pinyin.sqlite` (`wubi` table). |
| rime-radical-pinyin (部件拆字) | `Tools/data/rime_u/radical_pinyin.dict.yaml` | https://github.com/mirtlecn/rime-radical-pinyin (v2026.06.18, snapshot 2026-11-19) | GPL-3.0 | Upstream `LICENSE` verified; file byte-identical to upstream `master`. Compiled into `pinyin.sqlite` (`chaizi` table). |
| rime-stroke (五笔画) | `Tools/data/rime_u/stroke.dict.yaml` | https://github.com/rime/rime-stroke (v2.0, snapshot 2026-11-19) | LGPL-3.0 | Upstream `LICENSE` verified; file byte-identical to upstream `master`. Compiled into `pinyin.sqlite` (`strokes` table). File header also credits CNS11643 (Taiwan NDC) and forum-contributed strokes; **those secondary terms are unverified**. |
| Tatoeba-derived word frequencies | `Tools/data/wowtype/tatoeba-freq.tsv` | Tatoeba cmn sentence export 2026-11-05 via Gloridust/WowType `data/tatoeba-freq.tsv`; only aggregated word counts, no sentences | CC BY 2.0 FR (Tatoeba contributors) + MIT OR Apache-2.0 (WowType) | Declared in file header; upstream copy byte-identical 2026-12-20. Attribution: "Tatoeba contributors, CC BY 2.0 FR, https://creativecommons.org/licenses/by/2.0/fr/". Blended into `pinyin.sqlite` weights. |
| WowType curations | `Tools/data/wowtype/hotwords.tsv`, `Tools/data/wowtype/blocklist.tsv`, `Tools/data/wowtype/rime-ice-freq.tsv` | https://github.com/Gloridust/WowType (snapshots 2026-11-19/20) | MIT OR Apache-2.0 (WowType); `hotwords.tsv` header declares MIT | Repository README states dual MIT/Apache-2.0 (verified 2026-12-20). `blocklist.tsv` and `rime-ice-freq.tsv` byte-identical to upstream; `hotwords.tsv` differs (upstream moved). Merged into `pinyin.sqlite` weights/entries. |
| WowType emoji word map | `Tools/data/wowtype/zh-extra.tsv` → `Shared/EmojiCatalog.swift` | https://github.com/Gloridust/WowType/blob/main/core/src/emoji/zh-extra.tsv (local snapshot 2026-11-19) | MIT OR Apache-2.0 (WowType) | TSV byte-identical to upstream 2026-12-20. `EmojiCatalog.wordRecommendations` is a transcription; emoji keyword tables also reference Unicode CLDR (`symbols.rs` in comments) — **CLDR derivation unverified**. |
| Lingxi extra words | `Tools/data/extra_words.txt` | Project-authored (181 entries) | MIT | Project-authored; upstream sources of individual words not tracked (**unverified**). |
| China geo lexicon | `Tools/data/china_geo.tsv` | Project-generated (6,403 entries, header says "auto-generated from official administrative divisions") | MIT (project output) | Project-authored; generator script and underlying official dataset are not in this repo (**unverified**). |

## Build/test fixtures not bundled in the `.ipa`

| Source | Files | Upstream | License | Status |
|---|---|---|---|---|
| WowType evaluation fixture | `Tools/data/wowtype/regress.tsv` (66 cases; test-only, also bundled into the `LingxiTests` bundle by `project.yml`, never the app/keyboard) | Attributed to https://github.com/Gloridust/WowType; **not found at `data/regress.tsv` upstream on 2026-12-20** | **Unverified** (attributed to WowType, MIT OR Apache-2.0) | Needs manual confirmation of the exact upstream path/commit and license. |
| WowType reference scripts | `Tools/data/wowtype/blend-freq.py`, `Tools/data/wowtype/wubi2tsv.py` | https://github.com/Gloridust/WowType `tools/` | MIT OR Apache-2.0 (WowType) | Not invoked by any Lingxi build or test (`Tools/build_dict.py` reimplements the Wubi rules). `blend-freq.py` byte-identical to upstream; `wubi2tsv.py` locally modified (5033 vs 4751 bytes, diff not audited). |
| Synthetic eval sets | `Tools/data/lingxi_challenge_v1.json` (94 cases), `Tools/data/lingxi_input_eval.json` (329 cases) | Project-authored synthetic data | MIT | Project-authored; see `docs/features/input-challenge.md` and `docs/INPUT_QUALITY_EVALUATION.md`. |

## Generated resources

| File | Generator | Bundled in IPA | Notes |
|---|---|---|---|
| `Keyboard/Resources/pinyin.sqlite` | `Tools/build_dict.py` | Yes | Derived from all sources above; hash in `SOURCES.lock.json`. |
| `Keyboard/Resources/supplement_lexicon.tsv` | `Tools/build_supplement_lexicon.py` | Yes | Rare-character readings derived from `pinyin.sqlite` + curated phrases + extracts from rime-ice `base.dict.yaml`/`ext.dict.yaml` (GPL-3.0-derived). The checked-in `Lingxi-unsigned.ipa` carries an older copy. |
| `Shared/EmojiCatalog.swift` | Hand-maintained | Yes (compiled) | Embeds `zh-extra.tsv` transcription (MIT/Apache-2.0) and emoji keyword/symbol tables of unverified CLDR derivation. |

## License obligations and open items

- **GPL-3.0 / LGPL-3.0 data**: `pinyin.sqlite` and `supplement_lexicon.tsv` embed data derived from rime-ice, rime-radical-pinyin (GPL-3.0) and rime-wubi/rime-stroke (LGPL-3.0). These are data files, not linked code, but redistribution should include the upstream license texts and a written offer/source pointer. License text files are not yet shipped in the repository — treat this as an open item, not as "complete".
- **CC BY 2.0 FR**: Tatoeba-derived frequencies require attribution to Tatoeba contributors (given above and in the TSV header). No sentence text is included.
- **Unverified items** needing human review: secondary sources embedded inside rime-ice / rime-stroke; `regress.tsv` upstream provenance; `china_geo.tsv` underlying dataset; `extra_words.txt` word origins; CLDR derivation in `Shared/EmojiCatalog.swift`; whether `wubi2tsv.py` local modifications are compatible and documented.
- **How the manifest is kept honest**: `Tests/test_licenses_manifest.py` verifies every `Tools/data` file is listed with matching SHA-256/size, skips git-ignored `rime_*` raw downloads with a printed note when absent (they are not tracked in git), fails on any hash/size mismatch for present files, and verifies generated resources when present (skipping with a note if absent).

## iOS System Frameworks

Lingxi iOS targets link exclusively against Apple system frameworks (`SwiftUI`, `UIKit`, `CryptoKit`, `Compression`, `SQLite3`, `UserNotifications`, `Speech`, `AVFoundation`, `Photos`, `CoreLocation`, `LocalAuthentication`, `Network`, `Charts`, `UniformTypeIdentifiers`) with zero third-party runtime SDK dependencies.

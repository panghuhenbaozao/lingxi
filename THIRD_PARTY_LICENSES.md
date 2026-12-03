# Third-Party Licenses & Data Attributions

Lingxi's own source code (`App/`, `Keyboard/`, `Shared/`, `Server/`, `CloudflareWorker/`, `Tools/`, `Tests/`) is licensed under the **MIT License** (see `LICENSE`).

The compiled offline dictionary assets (`Keyboard/Resources/pinyin.sqlite` and upstream source datasets used by `Tools/build_dict.py`) incorporate open-source linguistic datasets under their respective upstream licenses:

## 1. rime-ice (雾凇拼音词库)
- **Upstream**: https://github.com/iDvel/rime-ice
- **License**: GNU General Public License v3.0 (GPL-3.0)
- **Usage**: Pinyin lexicon entries, word frequencies, and Chinese vocabulary tables compiled into `Keyboard/Resources/pinyin.sqlite` via `Tools/build_dict.py`.
- **Notes**: Redistribution of compiled dictionary artifacts derived from `rime-ice` must comply with GPL-3.0 terms for the dictionary data.

## 2. rime-wubi (五笔 86 码表)
- **Upstream**: https://github.com/rime/rime-wubi
- **License**: GNU Lesser General Public License v3.0 (LGPL-3.0)
- **Usage**: Wubi 86 encoding and reverse-lookup tables compiled into `Keyboard/Resources/pinyin.sqlite`.

## 3. WowType Evaluation & Regression Fixtures
- **Location**: `Tools/data/wowtype/regress.tsv` (test-only regression fixtures, not bundled in the release `.ipa`)
- **Usage**: Golden input-method ranking regression tests in `Tools/engine_prototype.py` and `Tests/EngineGoldenTests.swift`.

## 4. iOS System Frameworks
- Lingxi iOS targets link exclusively against Apple system frameworks (`SwiftUI`, `UIKit`, `CryptoKit`, `Compression`, `SQLite3`, `UserNotifications`, `Speech`, `AVFoundation`, `Photos`, `CoreLocation`, `LocalAuthentication`, `Network`, `Charts`, `UniformTypeIdentifiers`) with zero third-party runtime SDK dependencies.

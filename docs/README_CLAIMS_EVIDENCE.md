# README 宣称与证据对照（2026-12-13）

## 验证边界

本次在 Windows 检查源码与执行 Python/Node 检查；**未执行 Swift 编译、XCTest、签名安装或真机回归**。测试源码存在不等于测试通过；局部会话注入和请求分类计数也不是全进程网络监控。

## 隐私口径

- 日常离线候选计算不需要网络；键盘没有「允许完全访问」时受 iOS 网络权限限制。主 App 不受该键盘开关限制。
- 无痕模式不是离线模式：具备网络权限且用户明确触发的 AI 请求仍可发送至配置的服务商。
- 无痕下禁止新学习、打字统计、草稿、剪贴板历史、AI 对话与用量的持久化；云同步与跨屏接力受门禁限制。
- Token/费用账本文件为 `lingxi_ai_usage_v2.json`。`NetworkAuditTracker` 仅维护进程内分类请求次数，不能据此宣称无痕用量账本或全进程零网络。

## 证据如何验收

- `Tests/PrivacyGateTests.swift`：门禁规则的允许/拒绝分支，不能替代真实存储或网络路径测试。
- `Tests/PrivacyZeroNetworkTests.swift`：离线候选应验证有效结果；被测会话的 spy 必须先有正向对照，再测拒绝路径。无数据库必须明确失败或跳过，不能静默绕过。不得把云会话 spy 证据扩大为全部无痕流量证明。
- AI 工作台历史、用量、同步与接力：需针对实际存储/网络入口做正反测试，不能仅凭 recent-history 门禁断言所有历史受控。
- Worker 管理后台与 Access JWT：Node 行为测试应执行渲染后脚本、令牌处理与实际 WebCrypto 验签；只做源码搜索或外层 `node --check` 不足以验证模板内脚本。
- CI 配置中的 `xcodebuild test` 只表示工作流安排了 XCTest；没有对应执行结果时不能报告通过。

## 其他宣称

- `LXE2`（客户端同步主密钥）、`LXV1`、`LXRL2:`（高熵通道密钥）、`AIPrivacyShield` 的源码和相应 Swift 测试可做设计/覆盖证据；服务器日志、浏览器互通及真机行为需另行验收。不能仅凭备份加密测试断言所有同步和本地保险箱边界。
- README 已移除未测量的 `0ms` 性能数值；`Tests/PerfTests.swift` 的百分位/缓冲测试不是性能阈值基线。
- UI、键盘手感、内存上限、横竖屏、侧载签名与真机安装尚无本次运行证据。现有 IPA 不是本次修复的构建产物。

最终运行命令与实际结果见 [本次隐私与后端修复验收](PRIVACY_BACKEND_REPAIR_VALIDATION.md)；未执行项保持为待验证，不提前回填“通过”。

## 词库统计、许可清单与脱敏夹具证据（2026-12-20）

- **词库数字**：`Tools/check_docs_stats.py` 读取 `Keyboard/Resources/pinyin.sqlite` 的 `meta` 表并核对 `dict`/`sys_bigrams` 等实际行数，再校验 README 数字；`Tests/test_docs_stats.py` 覆盖通过/陈旧/缺失/尺寸错误。README 已据 `meta` 把中文词条 `396,225 → 408,728`、二元搭配 `203,060 → 206,144`；其余英文、五笔、拆字、笔画、滑行与约 51 MB 与数据库一致。该 `entries` 是合并后词条总数（rime-ice + WowType 热词/Tatoeba 词频修正 + china_geo + extra_words），不是单一雾凇上游原始条数；这仍是静态数据库检查，不是 Swift 引擎运行结果。
- **来源与许可**：`Tools/data/SOURCES.lock.json` 为全部 `Tools/data/**` 文件与生成资源（`pinyin.sqlite`、`supplement_lexicon.tsv`、`EmojiCatalog.swift`）记录 SHA-256、大小与 `bundled_in_ipa`；`Tests/test_licenses_manifest.py` 校验清单完整性与哈希（文本条目标记 `hash_encoding: text-lf`，在 Windows CRLF 工作副本与 LF CI 检出上按规范化后的 LF 字节校验，避免行尾差异导致 CI 误报）。`THIRD_PARTY_LICENSES.md` 已逐文件列出来源/版本/许可，但**不是完整 SBOM 或法律审计**：`regress.tsv` 上游路径未核实、rime-ice 与 rime-stroke 的二级来源条款、`china_geo.tsv` 底层数据集、`extra_words.txt` 词源、`EmojiCatalog.swift` 的 CLDR 派生关系均明确标为 unverified；现有 `Lingxi-unsigned.ipa` 内的 `supplement_lexicon.tsv` 与规范 LF 文件一致（137666 字节 / `bbd72a19…`），但该 IPA 整体早于 12-19/20 的源码修复。
- **Redactor 邮箱脱敏**：`Tests/Fixtures/redactor_cases.json` 同时由 Swift XCTest（`Tests/RedactorTests.swift`）和 Python 镜像测试（`Tests/test_redactor_fixtures.py`）评分，夹具内邮箱精确率/召回率均为 100%，并对典型日志文本验证无误报；本环境未编译 Swift，Python 镜像不能替代 XCTest 实跑。
- **AIPrivacyShield 令牌规则与撤销边界（2026-12-20）**：`Tests/test_privacy_shield_tokens.py` 从 `Shared/AIPrivacyShield.swift` 提取 `compiledRules` 正则并在 Python 校验 `lxt.*.*`、`lxr_*`、`lx_*`、短 `sk-ant-*` 与 `Bearer` 令牌命中且不误伤普通文本；`Tests/test_keyboard_undo_boundaries.py` 以源码扫描锁定宿主输入框切换、直接/滑动切换中英文与键盘消失四处 `lastSelectionUndo`/撤销缓冲清理。两者都是无 Xcode 环境下的回归守卫，不能替代 Swift XCTest 或真机键盘验收。

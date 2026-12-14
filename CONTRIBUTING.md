# 贡献指南（Contributing）

## 环境

- macOS + Xcode 15+，或仅改文档/Python 时任意系统。
- `brew install xcodegen`；`xcodegen generate` 生成工程。
- 最低部署目标 iOS 16.0；Swift 5 语言模式。
- 后端行为测试使用 Node.js 20+ 内置 `node:test`，不需要额外测试依赖。

## 本地检查（提交前必跑）

```bash
node --test Tests/*.mjs
python3 Tools/verify_swift_integrity.py
python3 Tools/ci_guardrails.py
python3 -m unittest discover -s Tests -p 'test_*.py'
python3 Tools/engine_prototype.py
python3 Server/lingxi_server.py --self-test
```

在 macOS 上再跑：

```bash
xcodebuild test -project Lingxi.xcodeproj -scheme Lingxi \
  -destination 'platform=iOS Simulator,name=iPhone 15'
```

## 代码规则

- 新增 Swift 文件不得超过 800 行；存量超限文件只减不增（见 `Tools/ci_guardrails_allowlist.json`）。
- 禁止 `try!`、`print(`、`DispatchQueue.main.sync`、在键盘扩展使用 `UserDefaults.standard`。
- App 层禁止硬编码字体大小与圆角；使用 `Design` 令牌。
- 涉及隐私开关的改动必须同时更新 `docs/PRIVACY.md` 并补测试。
- 涉及后端路由的改动必须同时更新契约测试（Python 与 Worker 双实现）。

## 提交

- 一个提交只做一件事；提交信息用 `type(scope): summary`。
- PR 描述写清：改了什么、为什么、如何验证、对隐私/数据的影响。
- 不提交 `build/`、`DerivedData/`、`.ipa`、密钥或真实用户数据。

## 文档

- 用户可见行为变化必须更新 `CHANGELOG.md`。
- 架构变化新增 ADR（`docs/adr/`）。
- 新功能必须有 `docs/features/<name>.md`，说明边界与不支持项。

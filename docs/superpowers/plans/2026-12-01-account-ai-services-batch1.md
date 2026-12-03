# 批次 1：账号与 AI 服务 实现计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 让用户在「助手」页直接管理多个 AI 服务（各自的 Key、地址、模型），在 App 和键盘里随时切换，按任务指定模型；设置页顶部和各 Tab 右上角显示账号头像。

**Architecture:** 服务列表 `AIConfig.profiles` 成为唯一来源，按协议分开的旧字段改作「当前服务」的工作副本，`AIClient` 继续只读工作副本。新逻辑放在 `Shared` 的独立文件里（预设、服务增删改与迁移、任务路由），方便在 `LingxiTests` 里测试；`AIClient` 只在三个入口外面包一层路由和多 Key 重试。界面在 `App/Views/AI` 新增编辑页、切换列表和任务分配页，键盘 AI 面板加切换按钮。

**Tech Stack:** Swift 5、SwiftUI（iOS 16）、UIKit 键盘扩展、XCTest、XcodeGen、GitHub Actions（macOS runner）、Python 3（静态检查）。

**Spec:** `docs/superpowers/specs/2026-11-30-app-redesign-design.md`（本计划覆盖 A、B1–B5、B7；B6、C 在批次 2、3）

## Global Constraints

- 个人签名安装；App 与键盘可能没有共享目录（隔离沙盒），所有功能在有、无 App Group 两种情况下都要能用。
- 五个 Tab 的索引和名称不变：键盘 0、外观 1、助手 2、常用 3、设置 4。
- 最低 iOS 16.0；不使用 `Tools/verify_swift_integrity.py` 拦截的 iOS 16.1+/17 API；`.onChange(of:)` 只用单参数闭包。
- 不新增第三方依赖、App ID 或 entitlement；不用「通过 Apple 登录」。
- `Shared/` 和 `Keyboard/` 里不能出现 `UIApplication.shared`；任何 Swift 文件里不能出现 TODO、FIXME 字样。
- Key 不写进日志、诊断、测试记录或云同步；测试结果只存在 App 自己的 UserDefaults。
- 文案用简体中文白话；状态不能只靠颜色表达，要有文字或图标。
- Windows 上没有 Swift 编译器：本机只能跑静态检查和 Python 测试，Swift 编译和 XCTest 在推送功能分支后由 CI 运行。
- 提交只在本地功能分支 `feat/ai-services-batch1` 上进行；推送前先征得用户同意。

## 文件结构

| 文件 | 职责 |
|---|---|
| `Shared/AITaskRouting.swift`（新） | `AIRoute`、`AITask`、`AIRouteReport`；任务路由 `AITaskRouter` |
| `Shared/AIServicePresets.swift`（新） | 服务商预设表、按地址匹配预设、从预设生成服务 |
| `Shared/AIServices.swift`（新） | 多 Key、服务增删改、写回、旧数据迁移、局域网地址判断、表单校验、错误原因、模型分类、Key 轮换 |
| `Shared/AccountSummaryText.swift`（新） | 账号卡片的标题和副标题 |
| `Shared/AIConfig.swift` | 新字段与解码；`load()` 迁移、`save()` 写回、`activateProfile` 清空其他协议 Key、免 Key 判断 |
| `Shared/AIClient.swift` | 三个请求入口加路由；多 Key 重试；测试不走备用服务；错误说明；`onRoute` 回调 |
| `Shared/Services/SideloadConfigBridge.swift` | 口令带全部服务；新口令替换服务列表、旧口令迁移后合并 |
| `Shared/KeyboardSettingsCatalog.swift` | 新设置项「AI 服务与密钥」 |
| `App/Services/AIServiceHealthStore.swift`（新） | 每个服务、每个 Key 最近一次测试结果 |
| `App/ViewModels/AppState.swift` | 写回、提交配置、切换/删除/测试服务、账号弹窗开关、AI 配置跨进程刷新 |
| `App/Views/AccountEntryViews.swift`（新） | 设置页账号卡片、各 Tab 右上角头像按钮 |
| `App/Views/AI/AIServiceComponents.swift`（新） | 服务图标、服务+模型选择列表、切换弹窗、按任务选模型页、生成设置页 |
| `App/Views/AI/AIServiceEditorView.swift`（新） | 添加/编辑服务、模型浏览、App 内网页 |
| `App/Views/AI/AISettingsView.swift` | 重写助手页 |
| `App/Views/AI/AIModelAndChannelSheets.swift` | Header 编辑改为绑定；删掉档案管理弹窗 |
| `App/Views/AI/AIWorkbenchSheet.swift` | 对话单独选模型、技能模型生效 |
| `App/Views/AI/AIPromptsWorkshopView.swift` | 技能编辑页「使用的模型」 |
| `App/Views/ContentView.swift`、`HomeTestView.swift`、`ThemeStudioView.swift`、`ClipboardPhrasesView.swift`、`DictionarySettingsView.swift` | 账号弹窗、右上角头像、设置页账号卡片与「AI 服务与密钥」入口 |
| `App/Intents/LingxiAppIntents.swift` | 快捷指令「切换灵犀 AI 服务」 |
| `Keyboard/UI/AIAssistantPanelView.swift` | 服务/模型切换按钮、结果来源标注、提示文案 |
| `Tests/AIServicesTests.swift`（新）、`Tests/AppRedesignTests.swift`（新） | 单元测试 |
| `.github/workflows/build-ipa.yml` | 功能分支也跑 CI，只有 main 发布 IPA |
| `README.md`、`DESIGN.md`、`App/Views/KeyboardConfigurationTransferView.swift`、`docs/AI_SERVICES_VALIDATION.md`（新） | 文档与说明文字 |

## 验证方式

- 每个任务结束：`python Tools/verify_swift_integrity.py`，期望输出以 `OK  Swift Static Integrity Audit Passed` 开头。
- 检查点（Task 6、Task 12、Task 14 结束）：征得同意后推送 `feat/ai-services-batch1`，在 https://github.com/panghuhenbaozao/lingxi/actions 查看本次运行，「Run Unit Tests (LingxiTests)」和「Build Unsigned Release App & Package IPA」都必须成功。失败时下载 `Lingxi-build-diagnostics` 里的 `test.log` 定位，修好再推。
- 测试先写：每个任务先写测试，再写实现；测试在检查点由 CI 统一运行。

---

### Task 0：功能分支与 CI 触发

**Files:**
- Modify: `.github/workflows/build-ipa.yml:3-6`、`:108-110`

**Interfaces:**
- Produces: 推送 `feat/**` 分支会跑全部检查和测试；只有 main/master 更新 `latest` Release。

- [ ] **Step 1：建分支**

```bash
cd /d/Lingxi && git switch -c feat/ai-services-batch1
```

- [ ] **Step 2：功能分支触发 CI**

把

```yaml
on:
  push:
    branches: [ main, master ]
  workflow_dispatch:
```

改成

```yaml
on:
  push:
    branches: [ main, master, 'feat/**' ]
  workflow_dispatch:
```

- [ ] **Step 3：只有 main 发布 IPA**

把

```yaml
      - name: Publish Unsigned IPA to GitHub Release (latest)
        env:
```

改成

```yaml
      - name: Publish Unsigned IPA to GitHub Release (latest)
        if: github.ref == 'refs/heads/main' || github.ref == 'refs/heads/master'
        env:
```

- [ ] **Step 4：提交**

```bash
git add .github/workflows/build-ipa.yml
git commit -m "ci: run full checks on feat branches, publish IPA only from main"
```

---

### Task 1：新字段与路由类型

**Files:**
- Create: `Shared/AITaskRouting.swift`
- Modify: `Shared/AIConfig.swift`（`AIProviderProfile`、`AIConfig`、`CustomAIPromptTemplate`、`AIWorkbenchThread`）
- Test: `Tests/AIServicesTests.swift`（新建）

**Interfaces:**
- Produces:
  - `struct AIRoute: Codable, Equatable, Hashable { var serviceID: String; var model: String }`
  - `enum AITask: String, CaseIterable, Codable, Identifiable`：`chat, rewrite, reply, translate, vision, speech, deepThinking, background`，带 `title`、`detail`、`icon`
  - `struct AIRouteReport: Equatable { serviceID: String?; serviceName: String; model: String; notice: String? }`
  - `AIProviderProfile` 新字段：`presetID: String`、`additionalAPIKeys: [String]`、`rotateKeys: Bool`、`enabledModels: [String]`、`modelAliases: [String: String]`
  - `AIConfig.currentServicesSchemaVersion = 1`；`AIConfig.servicesSchemaVersion: Int`（旧文件解码为 0）；`AIConfig.taskRoutes: [String: AIRoute]`（键是 `AITask.rawValue`）
  - `CustomAIPromptTemplate.route: AIRoute?`；`AIWorkbenchThread.route: AIRoute?`

- [ ] **Step 1：写测试**

新建 `Tests/AIServicesTests.swift`：

```swift
import Foundation
import XCTest

final class AIServicesTests: XCTestCase {
    private func decodeConfig(_ json: String) throws -> AIConfig {
        try JSONDecoder().decode(AIConfig.self, from: Data(json.utf8))
    }

    // MARK: - 新字段与旧数据兼容

    func testLegacyServiceJSONDecodesWithNewDefaults() throws {
        let json = #"{"id":"p","name":"旧档案","provider":"openAICompatible","baseURL":"https://api.deepseek.com/v1","apiKey":"sk-1","model":"deepseek-chat"}"#
        let profile = try JSONDecoder().decode(AIProviderProfile.self, from: Data(json.utf8))
        XCTAssertEqual(profile.presetID, "")
        XCTAssertEqual(profile.additionalAPIKeys, [])
        XCTAssertFalse(profile.rotateKeys)
        XCTAssertEqual(profile.enabledModels, [])
        XCTAssertEqual(profile.modelAliases, [:])
    }

    func testLegacyConfigDecodesAsSchemaZero() throws {
        let cfg = try decodeConfig(#"{"provider":"gemini"}"#)
        XCTAssertEqual(cfg.servicesSchemaVersion, 0, "旧文件没有版本字段，需要迁移")
        XCTAssertEqual(cfg.taskRoutes, [:])
        XCTAssertEqual(AIConfig().servicesSchemaVersion, AIConfig.currentServicesSchemaVersion, "新建的配置不需要迁移")
    }

    func testRoutesSurviveEncodingOnConfigSkillsAndThreads() throws {
        var cfg = AIConfig()
        cfg.taskRoutes[AITask.translate.rawValue] = AIRoute(serviceID: "s", model: "m")
        let decoded = try JSONDecoder().decode(AIConfig.self, from: JSONEncoder().encode(cfg))
        XCTAssertEqual(decoded.taskRoutes[AITask.translate.rawValue], AIRoute(serviceID: "s", model: "m"))

        let skill = CustomAIPromptTemplate(title: "译日", instruction: "译成日文", route: AIRoute(serviceID: "s", model: "m"))
        let skillBack = try JSONDecoder().decode(CustomAIPromptTemplate.self, from: JSONEncoder().encode(skill))
        XCTAssertEqual(skillBack.route?.model, "m")
        let oldSkill = try JSONDecoder().decode(CustomAIPromptTemplate.self, from: Data(#"{"title":"旧","instruction":"x"}"#.utf8))
        XCTAssertNil(oldSkill.route)

        var thread = AIWorkbenchThread()
        thread.route = AIRoute(serviceID: "s", model: "m")
        let threadBack = try JSONDecoder().decode(AIWorkbenchThread.self, from: JSONEncoder().encode(thread))
        XCTAssertEqual(threadBack.route, thread.route)
    }
}
```

- [ ] **Step 2：新建 `Shared/AITaskRouting.swift`（类型部分）**

```swift
import Foundation

/// 一个任务、技能或对话单独指定的服务和模型。
struct AIRoute: Codable, Equatable, Hashable {
    var serviceID: String
    var model: String
}

/// 可以单独指定模型的任务。没指定的任务跟随当前 AI。
enum AITask: String, CaseIterable, Codable, Identifiable {
    case chat
    case rewrite
    case reply
    case translate
    case vision
    case speech
    case deepThinking
    case background

    var id: String { rawValue }

    var title: String {
        switch self {
        case .chat: return "对话"
        case .rewrite: return "润色与改写"
        case .reply: return "回复"
        case .translate: return "翻译"
        case .vision: return "识图"
        case .speech: return "语音转写"
        case .deepThinking: return "深度思考"
        case .background: return "后台学习"
        }
    }

    var detail: String {
        switch self {
        case .chat: return "工作台对话、键盘里直接提问、追问、快捷指令"
        case .rewrite: return "润色、校对、续写、总结、语气微调、模板写作、自定义技能"
        case .reply: return "高情商回复、博弈军师、回复剪贴板"
        case .translate: return "翻译工作室、边打边译、回译"
        case .vision: return "截屏识图（App 和键盘）"
        case .speech: return "键盘语音输入和同传"
        case .deepThinking: return "要求深度模型的请求"
        case .background: return "记忆库学习、习惯分析、自动调优，适合便宜的模型"
        }
    }

    var icon: String {
        switch self {
        case .chat: return "bubble.left.and.bubble.right"
        case .rewrite: return "pencil"
        case .reply: return "arrowshape.turn.up.left"
        case .translate: return "character.bubble"
        case .vision: return "viewfinder"
        case .speech: return "waveform"
        case .deepThinking: return "brain"
        case .background: return "moon.zzz"
        }
    }
}

/// 一次请求实际用了哪个服务和模型，界面据此标注「由 X 生成」。
struct AIRouteReport: Equatable {
    var serviceID: String?
    var serviceName: String
    var model: String
    /// 非空表示这次请求中途换了 Key 或改用了备用服务
    var notice: String?
}
```

- [ ] **Step 3：`AIProviderProfile` 加字段**

在 `Shared/AIConfig.swift` 的 `AIProviderProfile` 里，`var customHeaders: [String: String] = [:]` 之后加：

```swift
    /// 来自哪个服务商预设（AIServicePreset.id），决定图标与获取 Key 的链接；旧数据为空
    var presetID: String = ""
    /// 第一个 Key 之外的其他 Key；第一个仍写在 apiKey，旧版本照常读取
    var additionalAPIKeys: [String] = []
    /// 打开后每次请求轮流用下一个 Key；关闭时按顺序用
    var rotateKeys: Bool = false
    /// 用户勾选的模型，出现在切换列表和任务分配里
    var enabledModels: [String] = []
    /// 模型显示名，例如 deepseek-chat 显示成 V3
    var modelAliases: [String: String] = [:]
```

把 `AIProviderProfile.init(from:)` 末尾的

```swift
        fetchedModels = try c.decodeIfPresent([AIModelInfo].self, forKey: .fetchedModels) ?? []
        customHeaders = try c.decodeIfPresent([String: String].self, forKey: .customHeaders) ?? [:]
    }
}
```

改成

```swift
        fetchedModels = try c.decodeIfPresent([AIModelInfo].self, forKey: .fetchedModels) ?? []
        customHeaders = try c.decodeIfPresent([String: String].self, forKey: .customHeaders) ?? [:]
        presetID = try c.decodeIfPresent(String.self, forKey: .presetID) ?? ""
        additionalAPIKeys = try c.decodeIfPresent([String].self, forKey: .additionalAPIKeys) ?? []
        rotateKeys = try c.decodeIfPresent(Bool.self, forKey: .rotateKeys) ?? false
        enabledModels = try c.decodeIfPresent([String].self, forKey: .enabledModels) ?? []
        modelAliases = try c.decodeIfPresent([String: String].self, forKey: .modelAliases) ?? [:]
    }
}
```

- [ ] **Step 4：`AIConfig` 加字段**

在 `static let defaultAnthropicModel = "claude-sonnet-4-20250514"` 之后加：

```swift
    /// 服务列表数据版本；旧文件没有这个字段，读出来是 0，需要迁移
    static let currentServicesSchemaVersion = 1
```

在 `var activeProfileID: String? = nil` 之后加：

```swift
    var servicesSchemaVersion: Int = AIConfig.currentServicesSchemaVersion
    /// 按任务单独指定的服务和模型，键是 AITask.rawValue
    var taskRoutes: [String: AIRoute] = [:]
```

在 `AIConfig.init(from:)` 里 `activeProfileID = try c.decodeIfPresent(String.self, forKey: .activeProfileID)` 之后加：

```swift
        servicesSchemaVersion = try c.decodeIfPresent(Int.self, forKey: .servicesSchemaVersion) ?? 0
        taskRoutes = try c.decodeIfPresent([String: AIRoute].self, forKey: .taskRoutes) ?? [:]
```

- [ ] **Step 5：技能和对话加 `route`**

`CustomAIPromptTemplate`：把

```swift
    var isPinned: Bool = false
    var useDeepModel: Bool = false

    init(
```

改成

```swift
    var isPinned: Bool = false
    var useDeepModel: Bool = false
    /// 这个技能单独指定的服务和模型；为空时按「润色与改写」任务分配
    var route: AIRoute? = nil

    init(
```

把 init 参数表末尾 `useDeepModel: Bool = false\n    ) {` 改成 `useDeepModel: Bool = false,\n        route: AIRoute? = nil\n    ) {`，在 `self.useDeepModel = useDeepModel` 之后加 `self.route = route`；在 `init(from:)` 的 `useDeepModel = try c.decodeIfPresent(Bool.self, forKey: .useDeepModel) ?? false` 之后加：

```swift
        route = try c.decodeIfPresent(AIRoute.self, forKey: .route)
```

`AIWorkbenchThread`：把

```swift
    var turns: [AIChatTurn] = []
    var updatedAt: Date = Date()
```

改成

```swift
    var turns: [AIChatTurn] = []
    var updatedAt: Date = Date()
    /// 这个对话单独选的服务和模型；为空时跟随当前 AI
    var route: AIRoute? = nil
```

- [ ] **Step 6：静态检查**

Run: `python Tools/verify_swift_integrity.py`
Expected: `OK  Swift Static Integrity Audit Passed (...)`

- [ ] **Step 7：提交**

```bash
git add Shared/AITaskRouting.swift Shared/AIConfig.swift Tests/AIServicesTests.swift
git commit -m "feat(ai): add service fields, task route types and schema version"
```

---

### Task 2：服务商预设

**Files:**
- Create: `Shared/AIServicePresets.swift`
- Test: `Tests/AIServicesTests.swift`

**Interfaces:**
- Consumes: Task 1 的 `AIProviderProfile.presetID`、`enabledModels`
- Produces:
  - `struct AIServicePreset: Identifiable, Equatable`，字段 `id, title, subtitle, category, provider, baseURL, defaultModel, fastModel, deepModel, visionModel, keyURL, hostKeyword, tintHex, isCustom`
  - `enum AIServicePreset.Category: String, CaseIterable, Identifiable { domestic, overseas, local }`，带 `title`
  - `static let all: [AIServicePreset]`
  - `static func preset(id: String) -> AIServicePreset?`
  - `static func matching(provider: AIProvider, baseURL: String) -> AIServicePreset?`
  - `func makeService(name: String) -> AIProviderProfile`

- [ ] **Step 1：写测试**

在 `AIServicesTests` 里加：

```swift
    // MARK: - 服务商预设

    func testPresetIDsAreUniqueAndAddressesParse() {
        let ids = AIServicePreset.all.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
        for preset in AIServicePreset.all where !preset.isCustom {
            XCTAssertNotNil(URLComponents(string: preset.baseURL)?.host, "\(preset.id) 地址缺少主机名")
            XCTAssertTrue(preset.baseURL.hasPrefix("http://") || preset.baseURL.hasPrefix("https://"), preset.id)
        }
    }

    func testPresetMatchingByAddress() {
        XCTAssertEqual(AIServicePreset.matching(provider: .openAICompatible, baseURL: "https://api.deepseek.com/v1")?.id, "deepseek")
        XCTAssertEqual(AIServicePreset.matching(provider: .openAICompatible, baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1")?.id, "qwen")
        XCTAssertEqual(AIServicePreset.matching(provider: .openAICompatible, baseURL: "http://127.0.0.1:11434/v1")?.id, "ollama")
        XCTAssertEqual(AIServicePreset.matching(provider: .gemini, baseURL: AIConfig.defaultGeminiBaseURL)?.id, "gemini")
        XCTAssertEqual(AIServicePreset.matching(provider: .anthropic, baseURL: AIConfig.defaultAnthropicBaseURL)?.id, "claude")
        XCTAssertNil(AIServicePreset.matching(provider: .openAICompatible, baseURL: "https://relay.example.com/v1"))
        XCTAssertNil(AIServicePreset.matching(provider: .gemini, baseURL: "https://api.deepseek.com/v1"), "协议不同不能匹配")
    }

    func testMakeServiceFromPresetEnablesRecommendedModels() throws {
        let preset = try XCTUnwrap(AIServicePreset.preset(id: "deepseek"))
        let service = preset.makeService(name: "DeepSeek")
        XCTAssertEqual(service.presetID, "deepseek")
        XCTAssertEqual(service.model, "deepseek-chat")
        XCTAssertEqual(service.deepModel, "deepseek-reasoner")
        XCTAssertEqual(service.enabledModels, ["deepseek-chat", "deepseek-reasoner"])
    }
```

- [ ] **Step 2：新建 `Shared/AIServicePresets.swift`**

```swift
import Foundation

/// 添加 AI 服务时可选的服务商：地址、协议、推荐模型和获取 Key 的网址。
struct AIServicePreset: Identifiable, Equatable {
    enum Category: String, CaseIterable, Identifiable {
        case domestic
        case overseas
        case local

        var id: String { rawValue }

        var title: String {
            switch self {
            case .domestic: return "国内"
            case .overseas: return "海外"
            case .local: return "本地与自定义"
            }
        }
    }

    let id: String
    let title: String
    let subtitle: String
    let category: Category
    let provider: AIProvider
    let baseURL: String
    let defaultModel: String
    var fastModel: String = ""
    var deepModel: String = ""
    var visionModel: String = ""
    /// 能创建 API Key 的控制台网址；本地服务为空
    var keyURL: String = ""
    /// 判断旧配置属于哪个服务商：域名后缀、域名片段或以冒号开头的端口
    var hostKeyword: String = ""
    var tintHex: String = "#5E5CE6"
    /// 自定义地址：编辑页允许改协议
    var isCustom: Bool = false
}

extension AIServicePreset {
    static let all: [AIServicePreset] = [
        AIServicePreset(id: "deepseek", title: "DeepSeek", subtitle: "中文表现好，价格低", category: .domestic, provider: .openAICompatible, baseURL: "https://api.deepseek.com/v1", defaultModel: "deepseek-chat", fastModel: "deepseek-chat", deepModel: "deepseek-reasoner", keyURL: "https://platform.deepseek.com/api_keys", hostKeyword: "deepseek.com", tintHex: "#4D6BFE"),
        AIServicePreset(id: "qwen", title: "通义千问", subtitle: "阿里云百炼", category: .domestic, provider: .openAICompatible, baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1", defaultModel: "qwen-plus", fastModel: "qwen-turbo", deepModel: "qwq-plus", visionModel: "qwen-vl-max", keyURL: "https://bailian.console.aliyun.com/", hostKeyword: "dashscope", tintHex: "#615CED"),
        AIServicePreset(id: "kimi", title: "Kimi", subtitle: "月之暗面", category: .domestic, provider: .openAICompatible, baseURL: "https://api.moonshot.cn/v1", defaultModel: "moonshot-v1-8k", keyURL: "https://platform.moonshot.cn/console/api-keys", hostKeyword: "moonshot.cn", tintHex: "#16191E"),
        AIServicePreset(id: "zhipu", title: "智谱 GLM", subtitle: "智谱开放平台", category: .domestic, provider: .openAICompatible, baseURL: "https://open.bigmodel.cn/api/paas/v4", defaultModel: "glm-4-flash", deepModel: "glm-z1-flash", visionModel: "glm-4v-flash", keyURL: "https://open.bigmodel.cn/usercenter/apikeys", hostKeyword: "bigmodel.cn", tintHex: "#3859FF"),
        AIServicePreset(id: "doubao", title: "火山方舟", subtitle: "字节跳动豆包大模型", category: .domestic, provider: .openAICompatible, baseURL: "https://ark.cn-beijing.volces.com/api/v3", defaultModel: "doubao-1-5-pro-32k-250115", visionModel: "doubao-1-5-vision-pro-32k-250115", keyURL: "https://console.volcengine.com/ark/region:ark+cn-beijing/apiKey", hostKeyword: "volces.com", tintHex: "#2F6BFF"),
        AIServicePreset(id: "siliconflow", title: "SiliconFlow", subtitle: "硅基流动，多家开源模型", category: .domestic, provider: .openAICompatible, baseURL: "https://api.siliconflow.cn/v1", defaultModel: "deepseek-ai/DeepSeek-V3", deepModel: "deepseek-ai/DeepSeek-R1", visionModel: "Qwen/Qwen2.5-VL-72B-Instruct", keyURL: "https://cloud.siliconflow.cn/account/ak", hostKeyword: "siliconflow", tintHex: "#7C3AED"),
        AIServicePreset(id: "minimax", title: "MiniMax", subtitle: "稀宇科技", category: .domestic, provider: .openAICompatible, baseURL: "https://api.minimaxi.com/v1", defaultModel: "MiniMax-M1", keyURL: "https://platform.minimaxi.com/user-center/basic-information/interface-key", hostKeyword: "minimax", tintHex: "#E5484D"),
        AIServicePreset(id: "openai", title: "OpenAI", subtitle: "GPT 系列", category: .overseas, provider: .openAICompatible, baseURL: "https://api.openai.com/v1", defaultModel: "gpt-4o-mini", fastModel: "gpt-4o-mini", deepModel: "o3-mini", visionModel: "gpt-4o", keyURL: "https://platform.openai.com/api-keys", hostKeyword: "openai.com", tintHex: "#10A37F"),
        AIServicePreset(id: "claude", title: "Claude", subtitle: "Anthropic", category: .overseas, provider: .anthropic, baseURL: AIConfig.defaultAnthropicBaseURL, defaultModel: AIConfig.defaultAnthropicModel, fastModel: "claude-3-5-haiku-20241022", deepModel: "claude-opus-4-20250514", visionModel: AIConfig.defaultAnthropicModel, keyURL: "https://console.anthropic.com/settings/keys", hostKeyword: "anthropic.com", tintHex: "#D97757"),
        AIServicePreset(id: "gemini", title: "Gemini", subtitle: "Google", category: .overseas, provider: .gemini, baseURL: AIConfig.defaultGeminiBaseURL, defaultModel: GeminiModelOption.flash25.rawValue, deepModel: GeminiModelOption.pro25.rawValue, visionModel: GeminiModelOption.flash25.rawValue, keyURL: "https://aistudio.google.com/app/apikey", hostKeyword: "googleapis.com", tintHex: "#4285F4"),
        AIServicePreset(id: "openrouter", title: "OpenRouter", subtitle: "一个 Key 用多家模型", category: .overseas, provider: .openAICompatible, baseURL: "https://openrouter.ai/api/v1", defaultModel: "google/gemini-2.5-flash", deepModel: "deepseek/deepseek-r1", visionModel: "google/gemini-2.5-flash", keyURL: "https://openrouter.ai/keys", hostKeyword: "openrouter.ai", tintHex: "#6467F2"),
        AIServicePreset(id: "groq", title: "Groq", subtitle: "开源模型，速度快", category: .overseas, provider: .openAICompatible, baseURL: "https://api.groq.com/openai/v1", defaultModel: "llama-3.3-70b-versatile", fastModel: "llama-3.1-8b-instant", keyURL: "https://console.groq.com/keys", hostKeyword: "groq.com", tintHex: "#F55036"),
        AIServicePreset(id: "xai", title: "xAI", subtitle: "Grok 系列", category: .overseas, provider: .openAICompatible, baseURL: "https://api.x.ai/v1", defaultModel: "grok-3-mini", keyURL: "https://console.x.ai/", hostKeyword: "x.ai", tintHex: "#111111"),
        AIServicePreset(id: "ollama", title: "Ollama", subtitle: "同一 Wi-Fi 下电脑上的 Ollama，地址填电脑的 IP", category: .local, provider: .openAICompatible, baseURL: "http://192.168.1.2:11434/v1", defaultModel: "qwen2.5:7b", hostKeyword: ":11434", tintHex: "#4B5563"),
        AIServicePreset(id: "lmstudio", title: "LM Studio", subtitle: "同一 Wi-Fi 下电脑上的 LM Studio，地址填电脑的 IP", category: .local, provider: .openAICompatible, baseURL: "http://192.168.1.2:1234/v1", defaultModel: "", hostKeyword: ":1234", tintHex: "#6B7280"),
        AIServicePreset(id: "custom-openai", title: "自定义（OpenAI 兼容）", subtitle: "中转站或私有部署", category: .local, provider: .openAICompatible, baseURL: "https://", defaultModel: "", tintHex: "#6B7280", isCustom: true),
        AIServicePreset(id: "custom-claude", title: "自定义（Claude 兼容）", subtitle: "兼容 /v1/messages 的地址", category: .local, provider: .anthropic, baseURL: "https://", defaultModel: "", tintHex: "#6B7280", isCustom: true),
        AIServicePreset(id: "custom-gemini", title: "自定义（Gemini 兼容）", subtitle: "兼容 Gemini 协议的地址", category: .local, provider: .gemini, baseURL: "https://", defaultModel: "", tintHex: "#6B7280", isCustom: true),
    ]

    static func preset(id: String) -> AIServicePreset? {
        all.first(where: { $0.id == id })
    }

    /// 按协议和地址找服务商；迁移旧配置时用它给服务起名、配图标
    static func matching(provider: AIProvider, baseURL: String) -> AIServicePreset? {
        let lower = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let components = URLComponents(string: lower), let host = components.host, !host.isEmpty else { return nil }
        for candidate in all where candidate.provider == provider && !candidate.isCustom && !candidate.hostKeyword.isEmpty {
            let keyword = candidate.hostKeyword
            if keyword.hasPrefix(":") {
                if let port = components.port, ":\(port)" == keyword { return candidate }
            } else if host == keyword || host.hasSuffix("." + keyword) || (!keyword.contains(".") && host.contains(keyword)) {
                return candidate
            }
        }
        return nil
    }

    /// 用预设生成一个新服务：推荐模型默认勾选，Key 留空等用户填写
    func makeService(name: String) -> AIProviderProfile {
        var service = AIProviderProfile(
            name: name,
            provider: provider,
            baseURL: baseURL,
            model: defaultModel,
            fastModel: fastModel,
            deepModel: deepModel,
            visionModel: visionModel
        )
        service.presetID = id
        var enabled: [String] = []
        for model in [defaultModel, fastModel, deepModel, visionModel] where !model.isEmpty && !enabled.contains(model) {
            enabled.append(model)
        }
        service.enabledModels = enabled
        return service
    }
}
```

- [ ] **Step 3：核对新增服务商的地址和模型**

打开下列官方文档，确认 `baseURL` 与 `defaultModel` 仍然有效；不一致就按文档改上面对应那一行，并在提交说明里写明改了什么：
- Kimi：https://platform.moonshot.cn/docs/api/chat
- MiniMax：https://platform.minimaxi.com/document/ChatCompletion%20v2
- xAI：https://docs.x.ai/docs/api-reference
- LM Studio：https://lmstudio.ai/docs/app/api/endpoints/openai

打不开的文档保持现值，在 `docs/AI_SERVICES_VALIDATION.md`（Task 14）里记一条「未核对」。

- [ ] **Step 4：静态检查**

Run: `python Tools/verify_swift_integrity.py`
Expected: `OK  Swift Static Integrity Audit Passed (...)`

- [ ] **Step 5：提交**

```bash
git add Shared/AIServicePresets.swift Tests/AIServicesTests.swift
git commit -m "feat(ai): add service provider presets with address matching"
```

---

### Task 3：服务增删改、写回与旧数据迁移

**Files:**
- Create: `Shared/AIServices.swift`
- Modify: `Shared/AIConfig.swift`（`load()`、`save()`、`activateProfile(_:)`、`isLocalNoKeyEndpoint`）
- Test: `Tests/AIServicesTests.swift`

**Interfaces:**
- Consumes: Task 1 字段；Task 2 `AIServicePreset.matching(provider:baseURL:)`
- Produces（`extension AIProviderProfile`）：`var apiKeys: [String]`、`mutating func setAPIKeys(_ keys: [String])`、`var selectableModels: [String]`、`func displayName(forModel id: String) -> String`
- Produces（`extension AIConfig`）：
  - `var activeService: AIProviderProfile?`、`var activeServiceName: String`、`func service(id: String) -> AIProviderProfile?`、`func service(matchingName raw: String) -> AIProviderProfile?`
  - `func displayName(forModel id: String, serviceID: String? = nil) -> String`
  - `var activeServiceKeys: [String]`、`func withAPIKey(_ key: String) -> AIConfig`
  - `func uniqueServiceName(_ base: String, excludingID: String? = nil) -> String`
  - `mutating func addService(_ service: AIProviderProfile, activate: Bool)`
  - `@discardableResult mutating func updateService(_ service: AIProviderProfile) -> Bool`
  - `@discardableResult mutating func activateService(id: String) -> Bool`
  - `@discardableResult mutating func deleteService(id: String) -> Bool`
  - `mutating func clearWorkingConnection()`
  - `var workingModelField: String`
  - `mutating func syncActiveServiceFromWorkingCopy(includeConnection: Bool = false)`
  - `@discardableResult mutating func migrateServicesIfNeeded() -> Bool`
  - `static func normalizedServiceURL(_ raw: String) -> String`
- Produces：`enum AIEndpointClassifier { static func host(of:) -> String?; static func isLocal(_:) -> Bool; static func isInsecureRemote(_:) -> Bool }`
- Produces：`enum AIServiceValidator { static let missingName, invalidAddress, missingKey, missingModel: String; static func issues(name:baseURL:keys:defaultModel:) -> [String] }`
- Produces：`enum AIServiceErrorText { static func reason(for error: Error) -> String }`
- Produces：`enum AIModelKind: String, CaseIterable, Identifiable { chat, thinking, vision, speech, other }`，`var title`，`static func of(_ model: AIModelInfo, provider: AIProvider) -> AIModelKind`

- [ ] **Step 1：写测试**

在 `AIServicesTests` 里加（`makeServicesConfig` 和 `withPreservedAIConfigFile` 之后的任务也会用）：

```swift
    // MARK: - 测试用服务

    /// a = DeepSeek（当前，模型 V3/R1）、b = Gemini、c = 千问
    private func makeServicesConfig() -> AIConfig {
        var cfg = AIConfig()
        var deepseek = AIProviderProfile(id: "a", name: "DeepSeek", provider: .openAICompatible, baseURL: "https://api.deepseek.com/v1", apiKey: "sk-a", model: "deepseek-chat")
        deepseek.enabledModels = ["deepseek-chat", "deepseek-reasoner"]
        deepseek.modelAliases = ["deepseek-chat": "V3"]
        let gemini = AIProviderProfile(id: "b", name: "Gemini", provider: .gemini, baseURL: AIConfig.defaultGeminiBaseURL, apiKey: "AIza-b", model: "gemini-2.5-flash")
        let qwen = AIProviderProfile(id: "c", name: "千问", provider: .openAICompatible, baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1", apiKey: "sk-c", model: "qwen-plus")
        cfg.addService(deepseek, activate: true)
        cfg.addService(gemini, activate: false)
        cfg.addService(qwen, activate: false)
        return cfg
    }

    /// 读写真实配置文件的测试结束后还原原文件
    private func withPreservedAIConfigFile(_ body: () throws -> Void) rethrows {
        let url = AppGroup.fileURL("lingxi_ai_config.json")
        let backup = try? Data(contentsOf: url)
        defer {
            if let backup {
                try? backup.write(to: url)
            } else {
                try? FileManager.default.removeItem(at: url)
            }
        }
        try body()
    }

    // MARK: - 多个 Key

    func testExtraKeysStayReadableByOlderVersions() throws {
        var profile = AIProviderProfile(name: "DeepSeek", provider: .openAICompatible, baseURL: "https://api.deepseek.com/v1", model: "deepseek-chat")
        profile.setAPIKeys([" sk-1 ", "sk-2", "sk-1", ""])
        XCTAssertEqual(profile.apiKeys, ["sk-1", "sk-2"])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(profile)) as? [String: Any])
        XCTAssertEqual(object["apiKey"] as? String, "sk-1", "旧版本只认 apiKey 字段")
        XCTAssertEqual(object["additionalAPIKeys"] as? [String], ["sk-2"])
    }

    // MARK: - 迁移

    func testMigrationWithoutAnyKeyCreatesNoService() throws {
        var cfg = try decodeConfig(#"{"provider":"gemini"}"#)
        XCTAssertTrue(cfg.migrateServicesIfNeeded())
        XCTAssertTrue(cfg.profiles.isEmpty)
        XCTAssertNil(cfg.activeProfileID)
    }

    func testMigrationCreatesActiveServiceFromWorkingCopy() throws {
        var cfg = try decodeConfig(#"{"provider":"openAICompatible","openAIBaseURL":"https://api.deepseek.com/v1","openAIAPIKey":"sk-legacy","openAIModel":"deepseek-chat","deepModel":"deepseek-reasoner"}"#)
        XCTAssertTrue(cfg.migrateServicesIfNeeded())
        let service = try XCTUnwrap(cfg.activeService)
        XCTAssertEqual(cfg.profiles.count, 1)
        XCTAssertEqual(service.id, "legacy-openAICompatible")
        XCTAssertEqual(service.name, "DeepSeek")
        XCTAssertEqual(service.presetID, "deepseek")
        XCTAssertEqual(service.apiKeys, ["sk-legacy"])
        XCTAssertEqual(service.deepModel, "deepseek-reasoner")
        XCTAssertEqual(service.enabledModels, ["deepseek-chat"])
        XCTAssertFalse(cfg.migrateServicesIfNeeded(), "第二次读取不再迁移")
    }

    func testMigrationKeepsEveryProtocolKeyAsService() throws {
        var cfg = try decodeConfig(#"{"provider":"anthropic","geminiAPIKey":"AIza-old","openAIAPIKey":"sk-old","openAIBaseURL":"https://dashscope.aliyuncs.com/compatible-mode/v1","anthropicAPIKey":"sk-ant-old"}"#)
        cfg.migrateServicesIfNeeded()
        XCTAssertEqual(cfg.profiles.map(\.id), ["legacy-anthropic", "legacy-gemini", "legacy-openAICompatible"])
        XCTAssertEqual(cfg.profiles.map(\.name), ["Claude", "Gemini", "通义千问"])
        XCTAssertEqual(cfg.activeProfileID, "legacy-anthropic")
        XCTAssertEqual(cfg.anthropicAPIKey, "sk-ant-old")
        XCTAssertEqual(cfg.geminiAPIKey, "", "工作副本只留当前服务的 Key")
        XCTAssertEqual(cfg.openAIAPIKey, "")
    }

    func testMigrationWritesBackWorkingCopyIntoActiveProfile() throws {
        var cfg = AIConfig()
        cfg.servicesSchemaVersion = 0
        cfg.profiles = [AIProviderProfile(id: "p1", name: "主力", provider: .openAICompatible, baseURL: "https://api.deepseek.com/v1", apiKey: "sk-old", model: "deepseek-chat")]
        cfg.activeProfileID = "p1"
        cfg.provider = .openAICompatible
        cfg.openAIBaseURL = "https://api.deepseek.com/v1"
        cfg.openAIAPIKey = "sk-new"
        cfg.openAIModel = "deepseek-reasoner"
        cfg.migrateServicesIfNeeded()
        let service = try XCTUnwrap(cfg.activeService)
        XCTAssertEqual(service.apiKeys, ["sk-new"], "旧版本改了 Key 没存进档案，以正在用的为准")
        XCTAssertEqual(service.model, "deepseek-reasoner")
        XCTAssertEqual(cfg.profiles.count, 1)
    }

    func testMigrationMatchesExistingProfileInsteadOfDuplicating() {
        var cfg = AIConfig()
        cfg.servicesSchemaVersion = 0
        cfg.profiles = [AIProviderProfile(id: "saved", name: "我的 DeepSeek", provider: .openAICompatible, baseURL: "https://api.deepseek.com/v1/", apiKey: "sk-same", model: "deepseek-chat")]
        cfg.provider = .openAICompatible
        cfg.openAIBaseURL = "https://api.deepseek.com/v1"
        cfg.openAIAPIKey = "sk-same"
        cfg.migrateServicesIfNeeded()
        XCTAssertEqual(cfg.profiles.map(\.id), ["saved"])
        XCTAssertEqual(cfg.activeProfileID, "saved")
    }

    func testMigrationActivatesFirstProfileWhenNothingIsConfigured() {
        var cfg = AIConfig()
        cfg.servicesSchemaVersion = 0
        cfg.provider = .gemini
        cfg.profiles = [AIProviderProfile(id: "x", name: "Kimi", provider: .openAICompatible, baseURL: "https://api.moonshot.cn/v1", apiKey: "sk-x", model: "moonshot-v1-8k")]
        cfg.migrateServicesIfNeeded()
        XCTAssertEqual(cfg.activeProfileID, "x")
        XCTAssertEqual(cfg.provider, .openAICompatible)
        XCTAssertTrue(cfg.isConfigured)
    }

    func testMigrationIsDeterministicAcrossAppAndKeyboard() throws {
        let json = #"{"provider":"gemini","geminiAPIKey":"AIza-1","openAIAPIKey":"sk-2"}"#
        var app = try decodeConfig(json)
        var keyboard = try decodeConfig(json)
        app.migrateServicesIfNeeded()
        keyboard.migrateServicesIfNeeded()
        XCTAssertEqual(app.profiles, keyboard.profiles, "共享目录下两边同时迁移，结果必须一样")
    }

    func testLoadMigratesLegacyFileOnceAndPersists() throws {
        try withPreservedAIConfigFile {
            let url = AppGroup.fileURL("lingxi_ai_config.json")
            try Data(#"{"provider":"openAICompatible","openAIBaseURL":"https://api.deepseek.com/v1","openAIAPIKey":"sk-legacy","openAIModel":"deepseek-chat"}"#.utf8).write(to: url)
            let first = AIConfig.load()
            XCTAssertEqual(first.servicesSchemaVersion, AIConfig.currentServicesSchemaVersion)
            XCTAssertEqual(first.profiles.map(\.id), ["legacy-openAICompatible"])
            XCTAssertEqual(AIConfig.load().profiles, first.profiles, "迁移结果已写盘，再读不会重复建服务")
        }
    }

    // MARK: - 写回与增删改

    func testSwitchingAwayAndBackKeepsEditedModel() {
        var cfg = makeServicesConfig()
        cfg.setActiveModel("deepseek-reasoner")
        cfg.syncActiveServiceFromWorkingCopy()
        XCTAssertTrue(cfg.activateService(id: "b"))
        XCTAssertTrue(cfg.activateService(id: "a"))
        XCTAssertEqual(cfg.activeModelName, "deepseek-reasoner")
    }

    func testSaveWritesEditedModelBackIntoService() throws {
        try withPreservedAIConfigFile {
            var cfg = makeServicesConfig()
            cfg.setActiveModel("deepseek-reasoner")
            XCTAssertTrue(cfg.save())
            XCTAssertEqual(AIConfig.load().service(id: "a")?.model, "deepseek-reasoner")
        }
    }

    func testUpdatingServicesRefreshesWorkingCopyOnlyForActiveOne() throws {
        var cfg = makeServicesConfig()
        var gemini = try XCTUnwrap(cfg.service(id: "b"))
        gemini.model = "gemini-2.5-pro"
        XCTAssertTrue(cfg.updateService(gemini))
        XCTAssertEqual(cfg.provider, .openAICompatible, "改别的服务不影响当前服务")
        var deepseek = try XCTUnwrap(cfg.service(id: "a"))
        deepseek.setAPIKeys(["sk-new"])
        cfg.updateService(deepseek)
        XCTAssertEqual(cfg.activeAPIKey, "sk-new")
    }

    func testDeletingActiveServiceSwitchesToNeighbour() {
        var cfg = makeServicesConfig()
        XCTAssertTrue(cfg.deleteService(id: "a"))
        XCTAssertEqual(cfg.activeProfileID, "b", "删掉当前服务后切到下一个")
        XCTAssertEqual(cfg.provider, .gemini)
        cfg.activateService(id: "c")
        cfg.deleteService(id: "c")
        XCTAssertEqual(cfg.activeProfileID, "b", "没有下一个时切到上一个")
    }

    func testDeletingLastServiceLeavesNothingConfigured() {
        var cfg = AIConfig()
        cfg.addService(AIProviderProfile(id: "o", name: "Ollama", provider: .openAICompatible, baseURL: "http://192.168.1.2:11434/v1", model: "qwen2.5:7b"), activate: true)
        XCTAssertTrue(cfg.isConfigured)
        cfg.deleteService(id: "o")
        XCTAssertNil(cfg.activeProfileID)
        XCTAssertFalse(cfg.isConfigured)
        XCTAssertFalse(cfg.migrateServicesIfNeeded(), "版本已是最新，不会把局域网地址重新建成服务")
    }

    func testDeletingFailoverServiceClearsFailover() {
        var cfg = makeServicesConfig()
        cfg.failoverProfileID = "b"
        cfg.deleteService(id: "b")
        XCTAssertNil(cfg.failoverProfileID)
    }

    func testActivatingServiceClearsOtherProtocolKeys() {
        var cfg = makeServicesConfig()
        cfg.activateService(id: "b")
        XCTAssertEqual(cfg.geminiAPIKey, "AIza-b")
        XCTAssertEqual(cfg.openAIAPIKey, "")
        XCTAssertEqual(cfg.anthropicAPIKey, "")
    }

    func testUniqueServiceNameAddsCounter() {
        let cfg = makeServicesConfig()
        XCTAssertEqual(cfg.uniqueServiceName("DeepSeek"), "DeepSeek 2")
        XCTAssertEqual(cfg.uniqueServiceName("DeepSeek", excludingID: "a"), "DeepSeek")
        XCTAssertEqual(cfg.uniqueServiceName("  "), "AI 服务")
    }

    func testServiceLookupByNameForShortcuts() {
        let cfg = makeServicesConfig()
        XCTAssertEqual(cfg.service(matchingName: "deepseek")?.id, "a")
        XCTAssertEqual(cfg.service(matchingName: "千")?.id, "c")
        XCTAssertNil(cfg.service(matchingName: "Kimi"))
        XCTAssertEqual(cfg.displayName(forModel: "deepseek-chat"), "V3")
    }

    // MARK: - 地址、校验、错误、模型分类

    func testLocalAddressDetectionParsesHost() {
        for url in ["http://192.168.1.5:11434/v1", "http://10.0.0.2/v1", "http://localhost:11434", "http://172.20.1.1:1234/v1", "http://studio.local:1234/v1", "http://[::1]:11434/v1", "http://127.0.0.1:8080"] {
            XCTAssertTrue(AIEndpointClassifier.isLocal(url), url)
        }
        for url in ["https://api.v10.ai/v1", "https://example.com/10.5/v1", "https://192.168.example.com/v1", "http://172.32.0.1/v1", "https://api.deepseek.com/v1", "not a url"] {
            XCTAssertFalse(AIEndpointClassifier.isLocal(url), url)
        }
    }

    func testOnlyLocalOpenAICompatibleAddressMayOmitKey() {
        var cfg = AIConfig()
        cfg.provider = .openAICompatible
        cfg.openAIBaseURL = "https://api.v10.ai/v1"
        XCTAssertFalse(cfg.isConfigured, "公网地址里含 10. 不能当成局域网")
        cfg.openAIBaseURL = "http://192.168.1.5:11434/v1"
        XCTAssertTrue(cfg.isConfigured)
    }

    func testServiceValidationExplainsEachProblem() {
        XCTAssertEqual(AIServiceValidator.issues(name: "DeepSeek", baseURL: "https://api.deepseek.com/v1", keys: ["sk-1"], defaultModel: "deepseek-chat"), [])
        XCTAssertTrue(AIServiceValidator.issues(name: " ", baseURL: "https://api.deepseek.com/v1", keys: ["sk-1"], defaultModel: "x").contains(AIServiceValidator.missingName))
        XCTAssertTrue(AIServiceValidator.issues(name: "A", baseURL: "https://", keys: ["sk-1"], defaultModel: "x").contains(AIServiceValidator.invalidAddress))
        XCTAssertTrue(AIServiceValidator.issues(name: "A", baseURL: "https://api.deepseek.com/v1", keys: ["  "], defaultModel: "x").contains(AIServiceValidator.missingKey))
        XCTAssertEqual(AIServiceValidator.issues(name: "Ollama", baseURL: "http://192.168.1.2:11434/v1", keys: [], defaultModel: "qwen2.5:7b"), [])
        XCTAssertTrue(AIServiceValidator.issues(name: "A", baseURL: "https://api.deepseek.com/v1", keys: ["sk"], defaultModel: "").contains(AIServiceValidator.missingModel))
        XCTAssertTrue(AIEndpointClassifier.isInsecureRemote("http://relay.example.com/v1"))
        XCTAssertFalse(AIEndpointClassifier.isInsecureRemote("http://192.168.1.2:11434/v1"))
    }

    func testErrorReasonsAreShortAndSpecific() {
        XCTAssertEqual(AIServiceErrorText.reason(for: AIClientError.httpError(401, "x")), "Key 无效")
        XCTAssertEqual(AIServiceErrorText.reason(for: AIClientError.httpError(402, "")), "余额不足")
        XCTAssertEqual(AIServiceErrorText.reason(for: AIClientError.httpError(429, "")), "被限流或额度用完")
        XCTAssertEqual(AIServiceErrorText.reason(for: AIClientError.httpError(503, "")), "服务暂时不可用")
        XCTAssertEqual(AIServiceErrorText.reason(for: URLError(.notConnectedToInternet)), "网络不通")
    }

    func testModelKindClassification() {
        XCTAssertEqual(AIModelKind.of(AIModelInfo(id: "whisper-1", isChatModel: false), provider: .openAICompatible), .speech)
        XCTAssertEqual(AIModelKind.of(AIModelInfo(id: "text-embedding-3-small", isChatModel: false), provider: .openAICompatible), .other)
        XCTAssertEqual(AIModelKind.of(AIModelInfo(id: "deepseek-reasoner"), provider: .openAICompatible), .thinking)
        XCTAssertEqual(AIModelKind.of(AIModelInfo(id: "qwen-vl-max"), provider: .openAICompatible), .vision)
        XCTAssertEqual(AIModelKind.of(AIModelInfo(id: "deepseek-chat"), provider: .openAICompatible), .chat)
    }
```

- [ ] **Step 2：新建 `Shared/AIServices.swift`**

```swift
import Foundation

// MARK: - 服务：多个 Key 与模型显示名

extension AIProviderProfile {
    /// 全部 Key（第一个兼容旧版本写在 apiKey），已去掉空白和空值
    var apiKeys: [String] {
        ([apiKey] + additionalAPIKeys)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    mutating func setAPIKeys(_ keys: [String]) {
        var seen = Set<String>()
        let clean = keys
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        apiKey = clean.first ?? ""
        additionalAPIKeys = Array(clean.dropFirst())
    }

    /// 切换列表里能选的模型：勾选的模型，默认模型一定在内
    var selectableModels: [String] {
        var ids = enabledModels.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let current = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !current.isEmpty && !ids.contains(current) { ids.insert(current, at: 0) }
        return ids
    }

    func displayName(forModel id: String) -> String {
        let alias = modelAliases[id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return alias.isEmpty ? id : alias
    }
}

// MARK: - 服务列表：读取、增删改、写回与迁移

extension AIConfig {
    var activeService: AIProviderProfile? {
        guard let activeID = activeProfileID else { return nil }
        return profiles.first(where: { $0.id == activeID })
    }

    var activeServiceName: String { activeService?.name ?? provider.shortName }

    func service(id: String) -> AIProviderProfile? {
        profiles.first(where: { $0.id == id })
    }

    /// 快捷指令按名称找服务：先精确匹配，再按包含匹配
    func service(matchingName raw: String) -> AIProviderProfile? {
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return nil }
        if let exact = profiles.first(where: { $0.name.lowercased() == query }) { return exact }
        return profiles.first(where: { $0.name.lowercased().contains(query) })
    }

    func displayName(forModel id: String, serviceID: String? = nil) -> String {
        guard let targetID = serviceID ?? activeProfileID, let match = service(id: targetID) else { return id }
        return match.displayName(forModel: id)
    }

    /// 当前服务的全部 Key，工作副本里正在用的排第一
    var activeServiceKeys: [String] {
        let working = activeAPIKey
        var keys = activeService?.apiKeys ?? []
        if !working.isEmpty {
            keys.removeAll { $0 == working }
            keys.insert(working, at: 0)
        }
        return keys
    }

    /// 只换了 Key 的副本，用于同一服务依次尝试多个 Key
    func withAPIKey(_ key: String) -> AIConfig {
        var copy = self
        switch provider {
        case .gemini: copy.geminiAPIKey = key
        case .openAICompatible: copy.openAIAPIKey = key
        case .anthropic: copy.anthropicAPIKey = key
        }
        return copy
    }

    func uniqueServiceName(_ base: String, excludingID: String? = nil) -> String {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let root = trimmed.isEmpty ? "AI 服务" : trimmed
        let taken = Set(profiles.filter { $0.id != excludingID }.map(\.name))
        guard taken.contains(root) else { return root }
        var index = 2
        while taken.contains("\(root) \(index)") { index += 1 }
        return "\(root) \(index)"
    }

    /// 新服务追加到末尾；第一个服务一定设为当前
    mutating func addService(_ service: AIProviderProfile, activate: Bool) {
        var added = service
        if profiles.contains(where: { $0.id == added.id }) { added.id = UUID().uuidString }
        profiles.append(added)
        if activate || activeProfileID == nil { activateProfile(added) }
    }

    @discardableResult
    mutating func updateService(_ service: AIProviderProfile) -> Bool {
        guard let index = profiles.firstIndex(where: { $0.id == service.id }) else { return false }
        profiles[index] = service
        if activeProfileID == service.id { activateProfile(service) }
        return true
    }

    @discardableResult
    mutating func activateService(id: String) -> Bool {
        guard let target = service(id: id) else { return false }
        activateProfile(target)
        return true
    }

    /// 删除当前服务时切到下一个，没有下一个就切到上一个；删光后清空连接
    @discardableResult
    mutating func deleteService(id: String) -> Bool {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return false }
        let wasActive = activeProfileID == id
        profiles.remove(at: index)
        if failoverProfileID == id { failoverProfileID = nil }
        guard wasActive else { return true }
        if profiles.isEmpty {
            clearWorkingConnection()
        } else {
            activateProfile(profiles[min(index, profiles.count - 1)])
        }
        return true
    }

    mutating func clearWorkingConnection() {
        activeProfileID = nil
        geminiAPIKey = ""
        openAIAPIKey = ""
        anthropicAPIKey = ""
        geminiBaseURL = Self.defaultGeminiBaseURL
        openAIBaseURL = "https://api.deepseek.com/v1"
        anthropicBaseURL = Self.defaultAnthropicBaseURL
        fastModel = ""
        deepModel = ""
        visionModel = ""
        sttModel = ""
        customHeaders = [:]
        fetchedModels = []
        fetchedModelsSourceKey = ""
        failoverProfileID = nil
    }

    /// 工作副本里当前协议的模型字段（不带默认值兜底）
    var workingModelField: String {
        switch provider {
        case .gemini: return geminiModel.trimmingCharacters(in: .whitespacesAndNewlines)
        case .openAICompatible: return openAIModel.trimmingCharacters(in: .whitespacesAndNewlines)
        case .anthropic: return anthropicModel.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// 把工作副本里的模型和参数写回当前服务。地址和 Key 平时只在服务编辑页改，只有迁移时一起写回。
    mutating func syncActiveServiceFromWorkingCopy(includeConnection: Bool = false) {
        guard let activeID = activeProfileID,
              let index = profiles.firstIndex(where: { $0.id == activeID }),
              profiles[index].provider == provider else { return }
        var updated = profiles[index]
        if includeConnection {
            updated.baseURL = activeBaseURL
            let workingKey = activeAPIKey
            if !workingKey.isEmpty && updated.apiKeys.first != workingKey {
                updated.setAPIKeys([workingKey] + updated.additionalAPIKeys)
            }
        }
        let currentModel = workingModelField
        if !currentModel.isEmpty { updated.model = currentModel }
        updated.fastModel = fastModel
        updated.deepModel = deepModel
        updated.visionModel = visionModel
        updated.sttModel = sttModel
        updated.thinkingMode = thinkingMode
        updated.thinkingBudget = thinkingBudget
        updated.customHeaders = customHeaders
        if !fetchedModels.isEmpty,
           fetchedModelsSourceKey.isEmpty || fetchedModelsSourceKey == currentModelsSourceKey {
            updated.fetchedModels = fetchedModels
        }
        if !updated.model.isEmpty && !updated.enabledModels.contains(updated.model) {
            updated.enabledModels.append(updated.model)
        }
        if updated != profiles[index] { profiles[index] = updated }
    }

    /// 旧版本把配置直接存在按协议分开的字段里。读到旧数据时整理成服务列表；执行多次结果不变。
    @discardableResult
    mutating func migrateServicesIfNeeded() -> Bool {
        guard servicesSchemaVersion < Self.currentServicesSchemaVersion else { return false }
        servicesSchemaVersion = Self.currentServicesSchemaVersion

        // 1. 当前档案不存在或协议对不上，视为没有当前服务；对得上就用工作副本写回
        if let activeID = activeProfileID {
            if service(id: activeID)?.provider == provider {
                syncActiveServiceFromWorkingCopy(includeConnection: true)
            } else {
                activeProfileID = nil
            }
        }

        // 2. 没有当前服务但工作副本能用：沿用相同的服务，没有就新建
        if activeProfileID == nil && isConfigured {
            let workingKey = activeAPIKey
            let workingURL = Self.normalizedServiceURL(activeBaseURL)
            if let match = profiles.first(where: {
                $0.provider == provider && Self.normalizedServiceURL($0.baseURL) == workingURL
                    && ($0.apiKeys.contains(workingKey) || (workingKey.isEmpty && $0.apiKeys.isEmpty))
            }) {
                activeProfileID = match.id
            } else {
                let created = makeLegacyService(provider: provider, baseURL: activeBaseURL, key: workingKey, model: activeModelName)
                profiles.append(created)
                activeProfileID = created.id
            }
            syncActiveServiceFromWorkingCopy(includeConnection: true)
        }

        // 3. 其他协议字段里还留着的 Key 各建一个服务
        let activeProvider: AIProvider? = activeProfileID == nil ? nil : provider
        for other in AIProvider.allCases where other != activeProvider {
            let key = legacyKey(for: other)
            guard !key.isEmpty else { continue }
            let url = legacyBaseURL(for: other)
            let normalized = Self.normalizedServiceURL(url)
            let exists = profiles.contains(where: {
                $0.provider == other && Self.normalizedServiceURL($0.baseURL) == normalized && $0.apiKeys.contains(key)
            })
            if !exists {
                profiles.append(makeLegacyService(provider: other, baseURL: url, key: key, model: legacyModel(for: other)))
            }
        }

        // 4. 有服务就一定有当前服务；工作副本只留当前服务的 Key
        if let current = activeService {
            activateProfile(current)
        } else if let first = profiles.first {
            activateProfile(first)
        }
        return true
    }

    static func normalizedServiceURL(_ raw: String) -> String {
        var url = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while url.hasSuffix("/") { url.removeLast() }
        return url
    }

    private func legacyKey(for target: AIProvider) -> String {
        switch target {
        case .gemini: return geminiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        case .openAICompatible: return openAIAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        case .anthropic: return anthropicAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private func legacyBaseURL(for target: AIProvider) -> String {
        switch target {
        case .gemini:
            let url = geminiBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            return url.isEmpty ? Self.defaultGeminiBaseURL : url
        case .openAICompatible:
            return openAIBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        case .anthropic:
            let url = anthropicBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            return url.isEmpty ? Self.defaultAnthropicBaseURL : url
        }
    }

    private func legacyModel(for target: AIProvider) -> String {
        switch target {
        case .gemini:
            let name = geminiModel.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? GeminiModelOption.flash25.rawValue : name
        case .openAICompatible:
            let name = openAIModel.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? "deepseek-chat" : name
        case .anthropic:
            let name = anthropicModel.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? Self.defaultAnthropicModel : name
        }
    }

    /// id 固定为 legacy-<协议>，App 和键盘同时迁移时得到相同结果
    private func makeLegacyService(provider target: AIProvider, baseURL: String, key: String, model: String) -> AIProviderProfile {
        let baseID = "legacy-\(target.rawValue)"
        var newID = baseID
        var suffix = 2
        while profiles.contains(where: { $0.id == newID }) {
            newID = "\(baseID)-\(suffix)"
            suffix += 1
        }
        let preset = AIServicePreset.matching(provider: target, baseURL: baseURL)
        var created = AIProviderProfile(
            id: newID,
            name: uniqueServiceName(preset?.title ?? target.shortName),
            provider: target,
            baseURL: baseURL,
            apiKey: key,
            model: model
        )
        created.presetID = preset?.id ?? ""
        if !model.isEmpty { created.enabledModels = [model] }
        return created
    }
}

// MARK: - 地址判断

enum AIEndpointClassifier {
    static func host(of raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed), let host = components.host, !host.isEmpty else { return nil }
        return host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    }

    /// 本机、局域网私有网段或 .local 主机名；只有这些地址可以不填 Key
    static func isLocal(_ raw: String) -> Bool {
        guard let host = host(of: raw) else { return false }
        if host == "localhost" || host == "::1" || host.hasSuffix(".local") { return true }
        let parts = host.split(separator: ".")
        let numbers = parts.compactMap { Int($0) }
        guard parts.count == 4, numbers.count == 4, numbers.allSatisfy({ (0...255).contains($0) }) else { return false }
        switch (numbers[0], numbers[1]) {
        case (127, _), (10, _), (192, 168):
            return true
        case (172, let second) where (16...31).contains(second):
            return true
        default:
            return false
        }
    }

    /// 不加密的远程地址：Key 和内容会明文传输
    static func isInsecureRemote(_ raw: String) -> Bool {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("http://") && !isLocal(raw)
    }
}

// MARK: - 表单校验与错误原因

enum AIServiceValidator {
    static let missingName = "请填写名称"
    static let invalidAddress = "地址需要以 http:// 或 https:// 开头，并包含主机名"
    static let missingKey = "至少填写一个 API Key（局域网地址可以不填）"
    static let missingModel = "请选择或填写默认模型"

    static func issues(name: String, baseURL: String, keys: [String], defaultModel: String) -> [String] {
        var found: [String] = []
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { found.append(missingName) }
        let lower = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hasScheme = lower.hasPrefix("http://") || lower.hasPrefix("https://")
        if !hasScheme || AIEndpointClassifier.host(of: baseURL) == nil { found.append(invalidAddress) }
        let hasKey = keys.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !hasKey && !AIEndpointClassifier.isLocal(baseURL) { found.append(missingKey) }
        if defaultModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { found.append(missingModel) }
        return found
    }
}

enum AIServiceErrorText {
    /// 测试结果和服务行里显示的一句话原因
    static func reason(for error: Error) -> String {
        if let clientError = error as? AIClientError {
            switch clientError {
            case .missingAPIKey: return "还没有填写 Key"
            case .invalidEndpoint: return "地址格式不对"
            case .emptyResponse: return "模型没有返回内容"
            case .httpError(let code, _):
                switch code {
                case 401: return "Key 无效"
                case 402: return "余额不足"
                case 403: return "没有权限或余额不足"
                case 404: return "地址不对或模型不存在"
                case 429: return "被限流或额度用完"
                case 500...599: return "服务暂时不可用"
                default: return "请求失败（\(code)）"
                }
            }
        }
        if error is URLError { return "网络不通" }
        return error.localizedDescription
    }
}

// MARK: - 模型分类（编辑页按类型分组）

enum AIModelKind: String, CaseIterable, Identifiable {
    case chat
    case thinking
    case vision
    case speech
    case other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .chat: return "对话"
        case .thinking: return "深度思考"
        case .vision: return "识图"
        case .speech: return "语音转写"
        case .other: return "其他"
        }
    }

    static func of(_ model: AIModelInfo, provider: AIProvider) -> AIModelKind {
        let lower = model.id.lowercased()
        if ["whisper", "sensevoice", "paraformer", "transcribe", "-asr"].contains(where: { lower.contains($0) }) { return .speech }
        if !model.isChatModel { return .other }
        if model.supportsThinking || AIClient.modelLikelySupportsThinking(model.id) { return .thinking }
        if ScreenshotOCRService.modelLikelySupportsVision(modelID: model.id, provider: provider) { return .vision }
        return .chat
    }
}
```

- [ ] **Step 3：`activateProfile` 只留当前服务的 Key**

在 `Shared/AIConfig.swift` 把 `activateProfile(_:)` 的开头

```swift
    mutating func activateProfile(_ profile: AIProviderProfile) {
        activeProfileID = profile.id
        provider = profile.provider
        switch profile.provider {
        case .gemini:
            geminiBaseURL = profile.baseURL.isEmpty ? Self.defaultGeminiBaseURL : profile.baseURL
            geminiAPIKey = profile.apiKey
            geminiModel = profile.model
        case .openAICompatible:
            openAIBaseURL = profile.baseURL
            openAIAPIKey = profile.apiKey
            openAIModel = profile.model
        case .anthropic:
            anthropicBaseURL = profile.baseURL.isEmpty ? Self.defaultAnthropicBaseURL : profile.baseURL
            anthropicAPIKey = profile.apiKey
            anthropicModel = profile.model
        }
```

改成

```swift
    mutating func activateProfile(_ profile: AIProviderProfile) {
        activeProfileID = profile.id
        provider = profile.provider
        // 工作副本只保留当前服务那种协议的 Key，删掉的服务不会把旧 Key 留在口令和备份里
        geminiAPIKey = ""
        openAIAPIKey = ""
        anthropicAPIKey = ""
        let primaryKey = profile.apiKeys.first ?? ""
        switch profile.provider {
        case .gemini:
            geminiBaseURL = profile.baseURL.isEmpty ? Self.defaultGeminiBaseURL : profile.baseURL
            geminiAPIKey = primaryKey
            geminiModel = profile.model
        case .openAICompatible:
            openAIBaseURL = profile.baseURL
            openAIAPIKey = primaryKey
            openAIModel = profile.model
        case .anthropic:
            anthropicBaseURL = profile.baseURL.isEmpty ? Self.defaultAnthropicBaseURL : profile.baseURL
            anthropicAPIKey = primaryKey
            anthropicModel = profile.model
        }
```

- [ ] **Step 4：免 Key 判断改为解析主机名**

把

```swift
    var isLocalNoKeyEndpoint: Bool {
        guard provider == .openAICompatible else { return false }
        let lower = openAIBaseURL.lowercased()
        return lower.contains("127.0.0.1") || lower.contains("localhost") || lower.contains("192.168.") || lower.contains("10.")
    }
```

改成

```swift
    var isLocalNoKeyEndpoint: Bool {
        guard provider == .openAICompatible else { return false }
        return AIEndpointClassifier.isLocal(openAIBaseURL)
    }
```

- [ ] **Step 5：`load()` 迁移、`save()` 写回**

把 `load()` 的第一行

```swift
        var cfg = AppGroup.readJSON(AIConfig.self, from: fileName) ?? AIConfig()
```

改成

```swift
        var cfg = AppGroup.readJSON(AIConfig.self, from: fileName) ?? AIConfig()
        // 旧版本数据整理成服务列表后立即写盘，之后读取不再迁移
        if cfg.migrateServicesIfNeeded() {
            _ = AppGroup.writeJSON(cfg, to: fileName, protected: true)
        }
```

在 `save()` 里把

```swift
        let ok = AppGroup.writeJSON(self, to: Self.fileName, protected: true)
```

改成

```swift
        // 直接改了当前模型等字段时先写回当前服务，切走再切回不会丢
        var persisted = self
        persisted.syncActiveServiceFromWorkingCopy()
        let ok = AppGroup.writeJSON(persisted, to: Self.fileName, protected: true)
```

- [ ] **Step 6：静态检查**

Run: `python Tools/verify_swift_integrity.py`
Expected: `OK  Swift Static Integrity Audit Passed (...)`

- [ ] **Step 7：提交**

```bash
git add Shared/AIServices.swift Shared/AIConfig.swift Tests/AIServicesTests.swift
git commit -m "feat(ai): service list as source of truth with legacy migration and write-back"
```

---

### Task 4：任务路由

**Files:**
- Modify: `Shared/AITaskRouting.swift`（追加）
- Test: `Tests/AIServicesTests.swift`

**Interfaces:**
- Consumes: Task 3 `service(id:)`、`applying(profile:)`（已有）、`displayName(forModel:)`
- Produces:
  - `struct AIRouteResolution { let config: AIConfig; let model: String?; let route: AIRoute? }`
  - `enum AITaskRouter`：`static let connectivityTestTag = "connectivity_test"`、`static let unroutedTags: Set<String>`、`static func task(forFeatureTag:) -> AITask?`、`static func resolve(config:task:preferDeep:override:) -> AIRouteResolution`、`static func summary(for route: AIRoute?, in config: AIConfig) -> String`

- [ ] **Step 1：写测试**

```swift
    // MARK: - 任务路由

    func testFeatureTagsMapToTasks() {
        let expected: [String: AITask] = [
            "workbench_chat": .chat, "ai_ask": .chat, "app_intent_ai": .chat,
            "polish": .rewrite, "custom_prompt": .rewrite, "ai_pipeline": .rewrite,
            "eqReply": .reply, "ai_strategist": .reply,
            "translateEn": .translate, "live_translate": .translate,
            "screenshot_vision": .vision, "workbench_vision": .vision,
            "in_keyboard_voice_audio_translate": .speech,
            "obsidian_vault_learn": .background, "ai_auto_analysis": .background,
            "some_future_feature": .chat,
        ]
        for (tag, task) in expected {
            XCTAssertEqual(AITaskRouter.task(forFeatureTag: tag), task, tag)
        }
        for tag in ["connectivity_test", "arena_a", "arena_b", "ai_council_seat", "ai_council_chairman"] {
            XCTAssertNil(AITaskRouter.task(forFeatureTag: tag), "\(tag) 由功能自己选模型，不参与任务分配")
        }
    }

    func testRouteResolutionOrder() {
        var cfg = makeServicesConfig()
        cfg.taskRoutes[AITask.rewrite.rawValue] = AIRoute(serviceID: "b", model: "gemini-2.5-flash")
        cfg.taskRoutes[AITask.deepThinking.rawValue] = AIRoute(serviceID: "c", model: "qwq-plus")

        let skill = AITaskRouter.resolve(config: cfg, task: .rewrite, preferDeep: true, override: AIRoute(serviceID: "c", model: "qwen-plus"))
        XCTAssertEqual(skill.model, "qwen-plus", "技能单独指定的模型最优先")
        XCTAssertEqual(skill.config.activeProfileID, "c")

        let task = AITaskRouter.resolve(config: cfg, task: .rewrite, preferDeep: true, override: nil)
        XCTAssertEqual(task.model, "gemini-2.5-flash")
        XCTAssertEqual(task.config.provider, .gemini)

        let deep = AITaskRouter.resolve(config: cfg, task: .reply, preferDeep: true, override: nil)
        XCTAssertEqual(deep.model, "qwq-plus", "任务没指定、要求深模型时用「深度思考」")

        let current = AITaskRouter.resolve(config: cfg, task: .reply, preferDeep: false, override: nil)
        XCTAssertNil(current.model, "都没指定时交给当前服务自己选模型")
        XCTAssertEqual(current.config.activeProfileID, "a")
    }

    func testRouteToDeletedServiceFallsBackToCurrentAI() {
        var cfg = makeServicesConfig()
        cfg.taskRoutes[AITask.translate.rawValue] = AIRoute(serviceID: "gone", model: "x")
        let resolved = AITaskRouter.resolve(config: cfg, task: .translate, preferDeep: false, override: nil)
        XCTAssertNil(resolved.model)
        XCTAssertEqual(resolved.config.activeProfileID, "a")
        XCTAssertEqual(AITaskRouter.summary(for: cfg.taskRoutes[AITask.translate.rawValue], in: cfg), "原服务已删除 · 跟随当前 AI")
        XCTAssertEqual(AITaskRouter.summary(for: nil, in: cfg), "跟随当前 AI")
        XCTAssertEqual(AITaskRouter.summary(for: AIRoute(serviceID: "a", model: "deepseek-chat"), in: cfg), "DeepSeek · V3")
    }

    func testSpeechCannotRouteToClaude() {
        var cfg = makeServicesConfig()
        cfg.addService(AIProviderProfile(id: "claude", name: "Claude", provider: .anthropic, baseURL: AIConfig.defaultAnthropicBaseURL, apiKey: "sk-ant", model: AIConfig.defaultAnthropicModel), activate: false)
        cfg.taskRoutes[AITask.speech.rawValue] = AIRoute(serviceID: "claude", model: AIConfig.defaultAnthropicModel)
        XCTAssertNil(AITaskRouter.resolve(config: cfg, task: .speech, preferDeep: false, override: nil).model)
    }

    func testExplicitRouteKeepsGlobalSettings() {
        var cfg = makeServicesConfig()
        cfg.temperature = 0.3
        cfg.privacyShieldEnabled = true
        cfg.taskRoutes[AITask.reply.rawValue] = AIRoute(serviceID: "b", model: "gemini-2.5-pro")
        let resolved = AITaskRouter.resolve(config: cfg, task: .reply, preferDeep: false, override: nil)
        XCTAssertEqual(resolved.config.temperature, 0.3)
        XCTAssertTrue(resolved.config.privacyShieldEnabled)
        XCTAssertEqual(resolved.config.activeAPIKey, "AIza-b")
    }
```

- [ ] **Step 2：在 `Shared/AITaskRouting.swift` 末尾追加路由**

```swift
/// 任务分配的解析结果。
struct AIRouteResolution {
    let config: AIConfig
    /// 非空时请求必须用这个模型；为空时由当前服务按快速/深度/识图/默认模型自己选
    let model: String?
    let route: AIRoute?
}

enum AITaskRouter {
    static let connectivityTestTag = "connectivity_test"

    /// 连接测试只测被测服务；模型对比和圆桌由用户自己选模型。这些请求不参与任务分配。
    static let unroutedTags: Set<String> = [connectivityTestTag, "arena_a", "arena_b", "ai_council_seat", "ai_council_chairman"]

    private static let tagTasks: [String: AITask] = {
        let groups: [(AITask, [String])] = [
            (.chat, ["ai_assistant", "workbench_chat", "ai_ask", "ai_direct", "ai_followup", "ai_retry", "app_intent_ai"]),
            (.rewrite, [
                "ai_quick_refine", "tone_tuner", "ai_three_variants", "kb_three_variants", "writing_review",
                "writing_template", "custom_prompt", "ai_param_template", "ai_pipeline", "long_text_digest", "prompt_authoring",
                AIPresetAction.polish.rawValue, AIPresetAction.smartContinue.rawValue, AIPresetAction.proofread.rawValue,
                AIPresetAction.organizeVoice.rawValue, AIPresetAction.summarize.rawValue, AIPresetAction.structureList.rawValue,
                AIPresetAction.xiaohongshu.rawValue, AIPresetAction.classical.rawValue, AIPresetAction.funny.rawValue,
            ]),
            (.reply, ["ai_strategist", AIPresetAction.eqReply.rawValue, AIPresetAction.strategist.rawValue, AIPresetAction.replyClipboard.rawValue]),
            (.translate, [
                "studio_translate", "live_translate", "back_translate", "idiom_notes", "voice_live_translate",
                "in_keyboard_voice_translate", "in_keyboard_voice_live_translate",
                AIPresetAction.translateEn.rawValue, AIPresetAction.translateZh.rawValue,
            ]),
            (.vision, ["screenshot_vision", "workbench_vision", "in_keyboard_screenshot_vision", "in_keyboard_screenshot_ocr_ai", "screenshot_vision_ocr_fallback"]),
            (.speech, ["in_keyboard_voice_audio_translate"]),
            (.background, ["ai_auto_analysis", "ai_autopilot_brain", "obsidian_vault_learn", "style_dna_clone", "style_dna_compare"]),
        ]
        var map: [String: AITask] = [:]
        for (task, tags) in groups {
            for tag in tags { map[tag] = task }
        }
        return map
    }()

    /// 请求属于哪个任务；不参与分配的返回 nil，没列出的按「对话」处理
    static func task(forFeatureTag tag: String) -> AITask? {
        if unroutedTags.contains(tag) { return nil }
        return tagTasks[tag] ?? .chat
    }

    /// 选模型顺序：单独指定（技能或对话） → 任务指定 → 要求深模型时的「深度思考」 → 当前服务
    static func resolve(config: AIConfig, task: AITask?, preferDeep: Bool, override: AIRoute?) -> AIRouteResolution {
        if let override, let hit = apply(override, to: config, task: task) { return hit }
        guard let task else { return AIRouteResolution(config: config, model: nil, route: nil) }
        if let route = config.taskRoutes[task.rawValue], let hit = apply(route, to: config, task: task) { return hit }
        if preferDeep, task != .deepThinking,
           let route = config.taskRoutes[AITask.deepThinking.rawValue],
           let hit = apply(route, to: config, task: .deepThinking) {
            return hit
        }
        return AIRouteResolution(config: config, model: nil, route: nil)
    }

    /// 任务行、技能行、对话里显示的当前选择
    static func summary(for route: AIRoute?, in config: AIConfig) -> String {
        guard let route else { return "跟随当前 AI" }
        guard let match = config.service(id: route.serviceID) else { return "原服务已删除 · 跟随当前 AI" }
        return "\(match.name) · \(match.displayName(forModel: route.model))"
    }

    private static func apply(_ route: AIRoute, to config: AIConfig, task: AITask?) -> AIRouteResolution? {
        let model = route.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, let target = config.service(id: route.serviceID) else { return nil }
        // Claude 协议没有语音转写接口
        if task == .speech && target.provider == .anthropic { return nil }
        return AIRouteResolution(config: config.applying(profile: target), model: model, route: route)
    }
}
```

- [ ] **Step 3：静态检查**

Run: `python Tools/verify_swift_integrity.py`
Expected: `OK  Swift Static Integrity Audit Passed (...)`

- [ ] **Step 4：提交**

```bash
git add Shared/AITaskRouting.swift Tests/AIServicesTests.swift
git commit -m "feat(ai): resolve service and model per task, skill and conversation"
```

---

### Task 5：请求层接入路由、多 Key 与测试规则

**Files:**
- Modify: `Shared/AIClient.swift`（错误说明 `:3-32`、`streamEvents` `:673-697`、`streamConversationEvents` `:699-900`、`streamVisionEvents` `:1101-1290`、`shouldTriggerFailover` `:1014`、`transcribeAndTranslateAudio` `:1387-1395`）
- Modify: `Shared/AIServices.swift`（追加 `AIKeyRotation`）
- Test: `Tests/AIServicesTests.swift`

**Interfaces:**
- Consumes: Task 3 `activeServiceKeys`、`withAPIKey(_:)`、`activeServiceName`；Task 4 `AITaskRouter`
- Produces:
  - `streamEvents(...)` 与 `streamConversationEvents(...)` 末尾新增 `routeOverride: AIRoute? = nil, onRoute: ((AIRouteReport) -> Void)? = nil`。`onRoute` 在后台线程回调，调用方自己切回主线程。
  - `static func shouldTriggerFailover(for error: Error, featureTag: String = "") -> Bool`
  - `static func isKeyLevelFailure(_ error: Error) -> Bool`（401/402/403/429）
  - `enum AIKeyRotation { static func orderedKeys(for:featureTag:) -> [String]; static func resetForTesting() }`
  - 识图请求按「识图」任务路由，语音转写按「语音转写」任务路由，签名不变。

- [ ] **Step 1：写测试**

```swift
    // MARK: - 请求规则

    func testConnectivityTestNeverFailsOver() {
        XCTAssertFalse(AIClient.shouldTriggerFailover(for: AIClientError.httpError(503, "busy"), featureTag: "connectivity_test"))
        XCTAssertTrue(AIClient.shouldTriggerFailover(for: AIClientError.httpError(503, "busy"), featureTag: "ai_ask"))
        XCTAssertFalse(AIClient.shouldTriggerFailover(for: AIClientError.httpError(401, "bad key"), featureTag: "ai_ask"))
    }

    func testKeyLevelFailures() {
        for code in [401, 402, 403, 429] {
            XCTAssertTrue(AIClient.isKeyLevelFailure(AIClientError.httpError(code, "")), "\(code)")
        }
        XCTAssertFalse(AIClient.isKeyLevelFailure(AIClientError.httpError(500, "")))
        XCTAssertFalse(AIClient.isKeyLevelFailure(URLError(.timedOut)))
    }

    func testKeyOrderKeepsWorkingKeyFirstWithoutRotation() {
        var cfg = AIConfig()
        var service = AIProviderProfile(id: "s", name: "DeepSeek", provider: .openAICompatible, baseURL: "https://api.deepseek.com/v1", model: "deepseek-chat")
        service.setAPIKeys(["k1", "k2", "k3"])
        cfg.addService(service, activate: true)
        XCTAssertEqual(AIKeyRotation.orderedKeys(for: cfg, featureTag: "ai_ask"), ["k1", "k2", "k3"])
        XCTAssertEqual(AIKeyRotation.orderedKeys(for: cfg, featureTag: "connectivity_test"), ["k1"], "测试只用被测的 Key")
    }

    func testKeyRotationStartsFromNextKeyEachRequest() {
        AIKeyRotation.resetForTesting()
        var cfg = AIConfig()
        var service = AIProviderProfile(id: "r", name: "DeepSeek", provider: .openAICompatible, baseURL: "https://api.deepseek.com/v1", model: "deepseek-chat")
        service.setAPIKeys(["k1", "k2", "k3"])
        service.rotateKeys = true
        cfg.addService(service, activate: true)
        XCTAssertEqual(AIKeyRotation.orderedKeys(for: cfg, featureTag: "ai_ask"), ["k1", "k2", "k3"])
        XCTAssertEqual(AIKeyRotation.orderedKeys(for: cfg, featureTag: "ai_ask"), ["k2", "k3", "k1"])
        XCTAssertEqual(AIKeyRotation.orderedKeys(for: cfg, featureTag: "ai_ask"), ["k3", "k1", "k2"])
    }

    func testLocalServiceWithoutKeyStillGetsOneAttempt() {
        var cfg = AIConfig()
        cfg.addService(AIProviderProfile(id: "o", name: "Ollama", provider: .openAICompatible, baseURL: "http://192.168.1.2:11434/v1", model: "qwen2.5:7b"), activate: true)
        XCTAssertEqual(AIKeyRotation.orderedKeys(for: cfg, featureTag: "ai_ask"), [""])
    }

    func testErrorDescriptionsExplainBalanceAndOutage() {
        XCTAssertTrue(AIClientError.httpError(402, "").errorDescription?.contains("余额不足") == true)
        XCTAssertTrue(AIClientError.httpError(502, "").errorDescription?.contains("暂时不可用") == true)
        XCTAssertTrue(AIClientError.missingAPIKey.errorDescription?.contains("助手") == true)
    }
```

- [ ] **Step 2：在 `Shared/AIServices.swift` 末尾追加 Key 顺序**

```swift
// MARK: - 多个 Key 的使用顺序

/// 按顺序用 Key；开了「轮流使用」时每次请求从下一个开始。位置只记在当前进程内存里，不写盘。
enum AIKeyRotation {
    private static let lock = NSLock()
    private static var cursors: [String: Int] = [:]

    static func orderedKeys(for config: AIConfig, featureTag: String) -> [String] {
        if featureTag == AITaskRouter.connectivityTestTag { return [config.activeAPIKey] }
        let keys = config.activeServiceKeys
        guard !keys.isEmpty else { return [config.activeAPIKey] }
        guard keys.count > 1, let service = config.activeService, service.rotateKeys else { return keys }
        lock.lock()
        let start = (cursors[service.id] ?? 0) % keys.count
        cursors[service.id] = start + 1
        lock.unlock()
        return Array(keys[start...] + keys[..<start])
    }

    static func resetForTesting() {
        lock.lock()
        cursors = [:]
        lock.unlock()
    }
}
```

- [ ] **Step 3：错误说明**

在 `AIClientError.errorDescription` 里：

把 `return "请先在「灵犀输入法 App -> AI 智脑」中填写 API Key（本地 Ollama 无需填写）"` 改成

```swift
            return "还没有可用的 AI 服务：请在灵犀 App 的「助手」页添加服务并填写 API Key（局域网里的 Ollama、LM Studio 不用填）。"
```

在 `case 429:` 那两行之前加：

```swift
            case 402:
                return "余额不足 (402)：请到服务商控制台充值，或换一个 Key、换一个服务。\(message.isEmpty ? "" : " (\(message))")"
```

在 `default:` 之前加：

```swift
            case 500...599:
                return "服务暂时不可用 (\(code))：服务商那边出错了，稍后再试，或在「助手」页设置出错时改用的服务。\(message.isEmpty ? "" : " (\(message))")"
```

- [ ] **Step 4：备用服务与 Key 级错误规则**

把

```swift
    static func shouldTriggerFailover(for error: Error) -> Bool {
        if error is CancellationError { return false }
```

改成

```swift
    static func shouldTriggerFailover(for error: Error, featureTag: String = "") -> Bool {
        // 连接测试只测被测的服务，不能让备用服务替它回答
        if featureTag == AITaskRouter.connectivityTestTag { return false }
        if error is CancellationError { return false }
```

在这个函数结束的 `}` 之后加：

```swift

    /// Key 本身的问题（无效、余额不足、没有权限、被限流）：同一服务换下一个 Key 可能就好了
    static func isKeyLevelFailure(_ error: Error) -> Bool {
        if case let AIClientError.httpError(code, _) = error {
            return code == 401 || code == 402 || code == 403 || code == 429
        }
        return false
    }
```

- [ ] **Step 5：`streamEvents` 转发新参数**

把整个 `func streamEvents(...)`（从 `func streamEvents(` 到它的结束 `}`）替换为：

```swift
    func streamEvents(
        prompt: String,
        systemInstruction: String,
        config: AIConfig = AIConfig.load(),
        featureTag: String = "ai_assistant",
        preferFast: Bool = false,
        preferDeep: Bool = false,
        modelOverride: String? = nil,
        thinkingOverride: AIThinkingMode? = nil,
        allowMarkdown: Bool = false,
        includePersonalContext: Bool = true,
        routeOverride: AIRoute? = nil,
        onRoute: ((AIRouteReport) -> Void)? = nil
    ) -> AsyncThrowingStream<AIStreamChunk, Error> {
        streamConversationEvents(
            turns: [AIChatTurn(role: "user", content: prompt)],
            systemInstruction: systemInstruction,
            config: config,
            featureTag: featureTag,
            preferFast: preferFast,
            preferDeep: preferDeep,
            modelOverride: modelOverride,
            thinkingOverride: thinkingOverride,
            allowMarkdown: allowMarkdown,
            includePersonalContext: includePersonalContext,
            routeOverride: routeOverride,
            onRoute: onRoute
        )
    }
```

- [ ] **Step 6：对话请求入口先路由**

把

```swift
    /// 多轮流式推理（App 写作工作台与单轮技能共用底座，自动采集真实 Token 账本）。
    func streamConversationEvents(
        turns: [AIChatTurn],
        systemInstruction: String,
        config: AIConfig = AIConfig.load(),
        featureTag: String = "ai_assistant",
        preferFast: Bool = false,
        preferDeep: Bool = false,
        modelOverride: String? = nil,
        thinkingOverride: AIThinkingMode? = nil,
        allowMarkdown: Bool = false,
        includePersonalContext: Bool = true
    ) -> AsyncThrowingStream<AIStreamChunk, Error> {
        AsyncThrowingStream { continuation in
```

替换为

```swift
    /// 多轮流式推理入口：先按任务分配选出服务和模型，再交给底层请求。
    func streamConversationEvents(
        turns: [AIChatTurn],
        systemInstruction: String,
        config: AIConfig = AIConfig.load(),
        featureTag: String = "ai_assistant",
        preferFast: Bool = false,
        preferDeep: Bool = false,
        modelOverride: String? = nil,
        thinkingOverride: AIThinkingMode? = nil,
        allowMarkdown: Bool = false,
        includePersonalContext: Bool = true,
        routeOverride: AIRoute? = nil,
        onRoute: ((AIRouteReport) -> Void)? = nil
    ) -> AsyncThrowingStream<AIStreamChunk, Error> {
        let resolution = AITaskRouter.resolve(
            config: config,
            task: AITaskRouter.task(forFeatureTag: featureTag),
            preferDeep: preferDeep,
            override: routeOverride
        )
        return streamConversationEventsRouted(
            turns: turns,
            systemInstruction: systemInstruction,
            config: resolution.config,
            featureTag: featureTag,
            preferFast: preferFast,
            preferDeep: preferDeep,
            modelOverride: modelOverride ?? resolution.model,
            thinkingOverride: thinkingOverride,
            allowMarkdown: allowMarkdown,
            includePersonalContext: includePersonalContext,
            onRoute: onRoute
        )
    }

    /// 多轮流式推理（App 写作工作台与单轮技能共用底座，自动采集真实 Token 账本）。
    private func streamConversationEventsRouted(
        turns: [AIChatTurn],
        systemInstruction: String,
        config: AIConfig,
        featureTag: String,
        preferFast: Bool,
        preferDeep: Bool,
        modelOverride: String?,
        thinkingOverride: AIThinkingMode?,
        allowMarkdown: Bool,
        includePersonalContext: Bool,
        onRoute: ((AIRouteReport) -> Void)?
    ) -> AsyncThrowingStream<AIStreamChunk, Error> {
        AsyncThrowingStream { continuation in
```

- [ ] **Step 7：对话请求按 Key 依次尝试并报告来源**

在 `streamConversationEventsRouted` 里，`dispatchProvider` 定义结束之后、紧接着的

```swift
                do {
                    guard config.isConfigured else {
                        throw AIClientError.missingAPIKey
                    }
                    guard !shieldedTurns.isEmpty else {
```

之前插入：

```swift
                func report(_ cfg: AIConfig, model: String, notice: String?) {
                    onRoute?(AIRouteReport(serviceID: cfg.activeProfileID, serviceName: cfg.activeServiceName, model: model, notice: notice))
                }

                /// 同一服务的 Key 依次尝试：还没输出正文、且是 Key 本身的问题时才换下一个
                func dispatchWithKeys(cfg: AIConfig, model: String, sysPrompt: String) async throws {
                    let keys = AIKeyRotation.orderedKeys(for: cfg, featureTag: featureTag)
                    for (index, key) in keys.enumerated() {
                        do {
                            try await dispatchProvider(cfg: cfg.withAPIKey(key), model: model, sysPrompt: sysPrompt)
                            return
                        } catch {
                            guard answerChars == 0, index < keys.count - 1, Self.isKeyLevelFailure(error) else { throw error }
                            report(cfg, model: model, notice: "已换用第 \(index + 2) 个 Key")
                        }
                    }
                }

```

再把

```swift
                    do {
                        try await dispatchProvider(cfg: config, model: chosenModel, sysPrompt: finalSystem)
                    } catch {
                        // 生产级自动容灾切换：仅在尚未输出正文且遇到 402/429/5xx/网络超时时无缝切备用渠道档案
                        if answerChars == 0,
                           Self.shouldTriggerFailover(for: error),
                           let backup = config.resolvedFailoverConfig() {
```

改成

```swift
                    report(config, model: chosenModel, notice: nil)
                    do {
                        try await dispatchWithKeys(cfg: config, model: chosenModel, sysPrompt: finalSystem)
                    } catch {
                        // 生产级自动容灾切换：仅在尚未输出正文且遇到 402/429/5xx/网络超时时无缝切备用渠道档案
                        if answerChars == 0,
                           Self.shouldTriggerFailover(for: error, featureTag: featureTag),
                           let backup = config.resolvedFailoverConfig() {
```

把同一个 catch 块里的

```swift
                            activeModelUsed = backupModel
                            try await dispatchProvider(cfg: backup.config, model: backupModel, sysPrompt: finalSystem)
```

改成

```swift
                            activeModelUsed = backupModel
                            report(backup.config, model: backupModel, notice: "已改用 \(backup.profileName)")
                            try await dispatchWithKeys(cfg: backup.config, model: backupModel, sysPrompt: finalSystem)
```

- [ ] **Step 8：识图请求入口与多 Key**

把

```swift
    func streamVisionEvents(
        imageData: Data,
        mimeType: String = "image/jpeg",
        prompt: String,
        systemInstruction: String,
        config: AIConfig = AIConfig.load(),
        featureTag: String = "screenshot_vision",
        thinkingOverride: AIThinkingMode? = .off
    ) -> AsyncThrowingStream<AIStreamChunk, Error> {
        AsyncThrowingStream { continuation in
```

替换为

```swift
    /// 识图请求入口：按「识图」任务分配选服务和模型。
    func streamVisionEvents(
        imageData: Data,
        mimeType: String = "image/jpeg",
        prompt: String,
        systemInstruction: String,
        config: AIConfig = AIConfig.load(),
        featureTag: String = "screenshot_vision",
        thinkingOverride: AIThinkingMode? = .off
    ) -> AsyncThrowingStream<AIStreamChunk, Error> {
        let resolution = AITaskRouter.resolve(config: config, task: .vision, preferDeep: false, override: nil)
        var routed = resolution.config
        if let model = resolution.model { routed.visionModel = model }
        return streamVisionEventsRouted(
            imageData: imageData,
            mimeType: mimeType,
            prompt: prompt,
            systemInstruction: systemInstruction,
            config: routed,
            featureTag: featureTag,
            thinkingOverride: thinkingOverride
        )
    }

    private func streamVisionEventsRouted(
        imageData: Data,
        mimeType: String,
        prompt: String,
        systemInstruction: String,
        config: AIConfig,
        featureTag: String,
        thinkingOverride: AIThinkingMode?
    ) -> AsyncThrowingStream<AIStreamChunk, Error> {
        AsyncThrowingStream { continuation in
```

在 `streamVisionEventsRouted` 里，`dispatchVision` 定义之后紧接着的

```swift
                do {
                    guard config.isConfigured else {
                        throw AIClientError.missingAPIKey
                    }
                    var finalSystem = Self.mergeSystem(base: systemInstruction, userPrompt: shieldedPrompt, config: config)
```

之前插入：

```swift
                func dispatchVisionWithKeys(cfg: AIConfig, model: String, sysPrompt: String) async throws {
                    let keys = AIKeyRotation.orderedKeys(for: cfg, featureTag: featureTag)
                    for (index, key) in keys.enumerated() {
                        do {
                            try await dispatchVision(cfg: cfg.withAPIKey(key), model: model, sysPrompt: sysPrompt)
                            return
                        } catch {
                            guard answerChars == 0, index < keys.count - 1, Self.isKeyLevelFailure(error) else { throw error }
                        }
                    }
                }

```

再把 `try await dispatchVision(cfg: config, model: chosenModel, sysPrompt: finalSystem)` 改成 `try await dispatchVisionWithKeys(cfg: config, model: chosenModel, sysPrompt: finalSystem)`，把同一 catch 里的 `Self.shouldTriggerFailover(for: error),` 改成 `Self.shouldTriggerFailover(for: error, featureTag: featureTag),`，把 `try await dispatchVision(cfg: backup.config, model: backupModel, sysPrompt: finalSystem)` 改成 `try await dispatchVisionWithKeys(cfg: backup.config, model: backupModel, sysPrompt: finalSystem)`。

- [ ] **Step 9：语音转写入口与多 Key**

把

```swift
    func transcribeAndTranslateAudio(
        wavData: Data,
        mode: VoiceTranslateMode,
        config: AIConfig = AIConfig.load()
    ) async throws -> (transcript: String, translated: String) {
        guard config.isConfigured else {
```

替换为

```swift
    func transcribeAndTranslateAudio(
        wavData: Data,
        mode: VoiceTranslateMode,
        config: AIConfig = AIConfig.load()
    ) async throws -> (transcript: String, translated: String) {
        let resolution = AITaskRouter.resolve(config: config, task: .speech, preferDeep: false, override: nil)
        var routed = resolution.config
        if let model = resolution.model { routed.sttModel = model }
        let keys = AIKeyRotation.orderedKeys(for: routed, featureTag: "in_keyboard_voice_audio_translate")
        for (index, key) in keys.enumerated() {
            do {
                return try await transcribeAndTranslateAudioRouted(wavData: wavData, mode: mode, config: routed.withAPIKey(key))
            } catch {
                guard index < keys.count - 1, Self.isKeyLevelFailure(error) else { throw error }
            }
        }
        throw AIClientError.missingAPIKey
    }

    private func transcribeAndTranslateAudioRouted(
        wavData: Data,
        mode: VoiceTranslateMode,
        config: AIConfig
    ) async throws -> (transcript: String, translated: String) {
        guard config.isConfigured else {
```

- [ ] **Step 10：静态检查**

Run: `python Tools/verify_swift_integrity.py`
Expected: `OK  Swift Static Integrity Audit Passed (...)`

再确认没有遗漏的旧调用：`grep -n "dispatchProvider(cfg: config\|dispatchVision(cfg: config\|shouldTriggerFailover(for: error)," Shared/AIClient.swift` 应没有输出。

- [ ] **Step 11：提交**

```bash
git add Shared/AIClient.swift Shared/AIServices.swift Tests/AIServicesTests.swift
git commit -m "feat(ai): route requests by task, retry other keys, keep connection tests on the tested service"
```

---

### Task 6：配置交接带全部服务（检查点 1）

**Files:**
- Modify: `Shared/Services/SideloadConfigBridge.swift`（导出 `:155-166`、导入 `:353-371`）
- Modify: `App/Views/KeyboardConfigurationTransferView.swift:120`、`README.md:25`
- Test: `Tests/AIServicesTests.swift`

**Interfaces:**
- Consumes: Task 3 `migrateServicesIfNeeded()`
- Produces: `static func mergeIncomingAI(_ incoming: AIConfig, existing: AIConfig) -> AIConfig`（`SideloadConfigBridge` 内，internal）。新版本口令（`servicesSchemaVersion >= 1`）以 App 的服务列表为准，同 id 服务保留键盘已有的模型列表缓存；旧口令先迁移再按 id 合并。

- [ ] **Step 1：写测试**

```swift
    // MARK: - 配置交接

    func testHandoffTokenCarriesEveryServiceWithoutModelCaches() throws {
        try withPreservedAIConfigFile {
            var cfg = makeServicesConfig()
            for index in cfg.profiles.indices {
                cfg.profiles[index].fetchedModels = [AIModelInfo(id: "m\(index)")]
            }
            cfg.taskRoutes[AITask.translate.rawValue] = AIRoute(serviceID: "b", model: "gemini-2.5-flash")
            XCTAssertTrue(cfg.save())
            let token = try XCTUnwrap(SideloadConfigBridge.exportLocalConfigHandoffTokenFromMainApp())

            XCTAssertTrue(AIConfig().save(), "模拟键盘这边还没有任何服务")
            XCTAssertTrue(SideloadConfigBridge.importPairingToken(token))
            let imported = AIConfig.load()
            XCTAssertEqual(imported.profiles.map(\.id), ["a", "b", "c"])
            XCTAssertTrue(imported.profiles.allSatisfy { $0.fetchedModels.isEmpty }, "口令里不放模型列表")
            XCTAssertEqual(imported.activeProfileID, "a")
            XCTAssertEqual(imported.taskRoutes[AITask.translate.rawValue]?.model, "gemini-2.5-flash")
        }
    }

    func testNewTokenReplacesKeyboardServicesButKeepsModelCaches() {
        var keyboard = makeServicesConfig()
        keyboard.profiles[0].fetchedModels = [AIModelInfo(id: "cached")]
        var app = makeServicesConfig()
        app.deleteService(id: "c")
        let merged = SideloadConfigBridge.mergeIncomingAI(app, existing: keyboard)
        XCTAssertEqual(merged.profiles.map(\.id), ["a", "b"], "新口令以 App 的服务列表为准")
        XCTAssertEqual(merged.profiles[0].fetchedModels.map(\.id), ["cached"])
    }

    func testLegacyTokenIsMigratedThenMergedWithKeyboardServices() throws {
        let keyboard = makeServicesConfig()
        let legacy = try decodeConfig(#"{"provider":"anthropic","anthropicAPIKey":"sk-ant-old","anthropicModel":"claude-sonnet-4-20250514"}"#)
        XCTAssertEqual(legacy.servicesSchemaVersion, 0)
        let merged = SideloadConfigBridge.mergeIncomingAI(legacy, existing: keyboard)
        XCTAssertEqual(merged.activeService?.provider, .anthropic)
        XCTAssertTrue(merged.profiles.contains(where: { $0.id == "a" }), "旧口令沿用合并规则，保留键盘已有服务")
    }
```

- [ ] **Step 2：导出全部服务**

把

```swift
            var aiSnap = AIConfig.load()
            // 避免把数百条远端模型列表塞入剪贴板口令；同时若已绑定容灾兜底渠道，则保留该条精简备用档案，确保侧载键盘自动容灾可用
            aiSnap.fetchedModels = []
            if let fid = aiSnap.failoverProfileID, !fid.isEmpty,
               var failoverProf = aiSnap.profiles.first(where: { $0.id == fid }) {
                failoverProf.fetchedModels = []
                aiSnap.profiles = [failoverProf]
            } else {
                aiSnap.profiles = []
            }
            aiData = try? encoder.encode(aiSnap)
```

改成

```swift
            var aiSnap = AIConfig.load()
            // 键盘需要全部 AI 服务才能切换；拉取到的模型列表体积大，不放进口令
            aiSnap.fetchedModels = []
            aiSnap.profiles = aiSnap.profiles.map { service in
                var trimmed = service
                trimmed.fetchedModels = []
                return trimmed
            }
            aiData = try? encoder.encode(aiSnap)
```

- [ ] **Step 3：导入时替换或合并**

把

```swift
        if var incomingAI {
            let existing = AIConfig.load()
            if incomingAI.fetchedModels.isEmpty {
                incomingAI.fetchedModels = existing.fetchedModels
            }
            if incomingAI.profiles.isEmpty {
                incomingAI.profiles = existing.profiles
            } else if !existing.profiles.isEmpty {
                var merged = incomingAI.profiles
                let incomingIDs = Set(merged.map(\.id))
                for p in existing.profiles where !incomingIDs.contains(p.id) {
                    merged.append(p)
                }
                incomingAI.profiles = merged
            }
            if incomingAI.save() { importedParts.append("AI配置") } else { failedParts.append("AI配置") }
        }
```

改成

```swift
        if let incomingAI {
            let merged = mergeIncomingAI(incomingAI, existing: AIConfig.load())
            if merged.save() { importedParts.append("AI配置") } else { failedParts.append("AI配置") }
        }
```

在 `importPairingToken` 函数结束之后加：

```swift

    /// 新版本口令带着 App 的完整服务列表：键盘以 App 为准，同 id 服务保留已拉取的模型列表。
    /// 旧版本口令先整理成服务，再按 id 合并，不删除键盘已有的服务。
    static func mergeIncomingAI(_ incoming: AIConfig, existing: AIConfig) -> AIConfig {
        var result = incoming
        let isFullServiceList = incoming.servicesSchemaVersion >= AIConfig.currentServicesSchemaVersion
        if !isFullServiceList { result.migrateServicesIfNeeded() }
        if result.fetchedModels.isEmpty, existing.fetchedModelsSourceKey == result.currentModelsSourceKey {
            result.fetchedModels = existing.fetchedModels
            result.fetchedModelsSourceKey = existing.fetchedModelsSourceKey
        }
        let existingByID = Dictionary(existing.profiles.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if isFullServiceList {
            result.profiles = result.profiles.map { service in
                guard service.fetchedModels.isEmpty, let cached = existingByID[service.id] else { return service }
                var restored = service
                restored.fetchedModels = cached.fetchedModels
                return restored
            }
        } else {
            let incomingIDs = Set(result.profiles.map(\.id))
            result.profiles += existing.profiles.filter { !incomingIDs.contains($0.id) }
        }
        return result
    }
```

- [ ] **Step 4：改说明文字**

`App/Views/KeyboardConfigurationTransferView.swift` 第 120 行的 `Text("包含输入设置、外观和背景、AI 配置、……")` 整句替换为：

```swift
                        Text("包含输入设置、外观和背景、全部 AI 服务（含 Key）、自定义短语、常用语、速填名片与最多 512 条置顶专用读音；记忆笔记最多包含最近 40 篇。普通剪贴板历史和打字统计不通过此口令传递。AI 服务以 App 为准，会整体替换键盘里的服务列表；其他资料合并导入，不会删除键盘本地已有资料。")
```

`README.md` 第 25 行替换为：

```markdown
- 交接合并设置、主题/背景、短语、常用语、名片及最多最近 40 篇记忆笔记，不自动删除键盘已有资料；AI 服务（含全部 Key）以 App 为准，整体替换键盘里的服务列表。不通过口令传递普通剪贴板历史与统计。
```

- [ ] **Step 5：本机检查**

Run: `python Tools/verify_swift_integrity.py && python -X utf8 -B -m unittest discover -s Tests -p 'test_*.py'`
Expected: 静态检查 OK；`Ran 7 tests ... OK`

- [ ] **Step 6：提交**

```bash
git add Shared/Services/SideloadConfigBridge.swift App/Views/KeyboardConfigurationTransferView.swift README.md Tests/AIServicesTests.swift
git commit -m "feat(transfer): hand every AI service to the keyboard, keep model caches"
```

- [ ] **Step 7：检查点 1（推送前征得同意）**

```bash
git push -u origin feat/ai-services-batch1
```

在 Actions 页面等这次运行结束。`Run Unit Tests (LingxiTests)` 失败时，下载 `Lingxi-build-diagnostics`，在 `test.log` 里搜 `error:` 和 `failed`，修复后提交并再推一次。全部通过再进入 Task 7。

---

### Task 7：AppState 与测试结果存储

**Files:**
- Create: `App/Services/AIServiceHealthStore.swift`
- Modify: `App/ViewModels/AppState.swift`（`aiConfig` 的 `didSet` `:45-58`、发布属性 `:93-108`、观察者 `:126-168`）

**Interfaces:**
- Consumes: Task 3 服务方法；`AIServiceErrorText`
- Produces:
  - `struct AIServiceHealthRecord: Codable, Equatable { checkedAt: Date; ok: Bool; latencyMs: Int; message: String }`
  - `enum AIServiceHealthStore { static func load() -> [String: AIServiceHealthRecord]; static func record(_:serviceID:key:); static func lookup(serviceID:key:) -> AIServiceHealthRecord?; static func remove(serviceID:) }`；字典里服务 id 对应最近一次结果，`<服务 id>#<Key 摘要>` 对应单个 Key
  - `AppState`：`@Published var showAccountSheet: Bool`、`@Published var aiServiceHealth: [String: AIServiceHealthRecord]`
  - `AppState`：`@discardableResult func commitAIConfig(_ newValue: AIConfig) -> Bool`、`func switchAIService(to route: AIRoute)`、`func deleteAIService(id: String)`、`func fetchModels(for service: AIProviderProfile) async throws -> [AIModelInfo]`、`@discardableResult func testAIService(_ service: AIProviderProfile, key: String) async -> AIServiceHealthRecord`、`func reloadAIConfigFromDisk()`

App 目标不在 `LingxiTests` 里，这个任务靠静态检查和检查点 2 的 CI 编译验证；逻辑都委托给 Task 3 已测试的方法。

- [ ] **Step 1：新建 `App/Services/AIServiceHealthStore.swift`**

```swift
import CryptoKit
import Foundation

/// 每个 AI 服务、每个 Key 最近一次测试的结果。
/// 只存在 App 自己的 UserDefaults：不写进 AI 配置文件，免得每次测试都让配置交接显示「待传递」；不保存 Key 和请求内容。
struct AIServiceHealthRecord: Codable, Equatable {
    var checkedAt: Date
    var ok: Bool
    var latencyMs: Int
    var message: String
}

enum AIServiceHealthStore {
    private static let defaultsKey = "lingxi.ai.serviceHealth.v1"

    static func load() -> [String: AIServiceHealthRecord] {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([String: AIServiceHealthRecord].self, from: data) else { return [:] }
        return decoded
    }

    /// 同时记在服务和这个 Key 名下：服务行显示最近一次结果，编辑页按 Key 显示
    static func record(_ result: AIServiceHealthRecord, serviceID: String, key: String) {
        var all = load()
        all[serviceID] = result
        all[entryKey(serviceID: serviceID, key: key)] = result
        save(all)
    }

    static func lookup(serviceID: String, key: String) -> AIServiceHealthRecord? {
        load()[entryKey(serviceID: serviceID, key: key)]
    }

    static func remove(serviceID: String) {
        save(load().filter { $0.key != serviceID && !$0.key.hasPrefix(serviceID + "#") })
    }

    /// 只存 Key 哈希的前 8 位十六进制，用来区分同一服务的不同 Key
    private static func entryKey(serviceID: String, key: String) -> String {
        let digest = SHA256.hash(data: Data(key.utf8))
        let prefix = digest.prefix(4).map { String(format: "%02x", $0) }.joined()
        return "\(serviceID)#\(prefix)"
    }

    private static func save(_ all: [String: AIServiceHealthRecord]) {
        guard let data = try? JSONEncoder().encode(all) else { return }
        UserDefaults.standard.set(data, forKey: defaultsKey)
    }
}
```

- [ ] **Step 2：`aiConfig` 保存前写回当前服务**

把

```swift
    @Published var aiConfig: AIConfig {
        didSet {
            guard !isRefreshingState, aiConfig != oldValue else { return }
            guard aiConfig.save() else {
```

改成

```swift
    @Published var aiConfig: AIConfig {
        didSet {
            guard !isRefreshingState, aiConfig != oldValue else { return }
            // 直接改了当前模型等字段时，先写回当前服务，界面和磁盘保持一致
            var synced = aiConfig
            synced.syncActiveServiceFromWorkingCopy()
            if synced != aiConfig { aiConfig = synced }
            guard aiConfig.save() else {
```

- [ ] **Step 3：新增发布属性**

在 `@Published var userAvatarImage: UIImage?` 之后加：

```swift
    /// 各 Tab 右上角头像打开的账号页
    @Published var showAccountSheet: Bool = false
    /// 各服务最近一次测试结果（只在 App 内保存）
    @Published var aiServiceHealth: [String: AIServiceHealthRecord] = AIServiceHealthStore.load()
```

在 `private var permissionsDarwinObserver: AppGroupNotifications.Observer?` 之后加：

```swift
    private var aiConfigDarwinObserver: AppGroupNotifications.Observer?
```

- [ ] **Step 4：键盘或快捷指令改了 AI 配置时刷新**

在 `registerSharedContainerObservers()` 的最后一个观察者注册之后（函数结束的 `}` 之前）加：

```swift
        aiConfigDarwinObserver = AppGroupNotifications.Observer(name: AppGroupNotifications.aiConfigChanged) { [weak self] in
            Task { @MainActor in
                self?.reloadAIConfigFromDisk()
            }
        }
```

- [ ] **Step 5：服务操作方法**

在 `func reloadTypingStatsSummary()` 之前加：

```swift
    // MARK: - AI 服务

    /// 共享目录下键盘切换了服务，或快捷指令改了配置：读盘后静默更新，不再反写
    func reloadAIConfigFromDisk() {
        let disk = AIConfig.load()
        guard disk != aiConfig else { return }
        isRefreshingState = true
        aiConfig = disk
        isRefreshingState = false
    }

    /// 整体提交一份新配置；返回 false 表示写盘失败、已恢复原值
    @discardableResult
    func commitAIConfig(_ newValue: AIConfig) -> Bool {
        guard newValue != aiConfig else { return true }
        var expected = newValue
        expected.syncActiveServiceFromWorkingCopy()
        aiConfig = newValue
        return aiConfig == expected
    }

    func switchAIService(to route: AIRoute) {
        var updated = aiConfig
        guard updated.activateService(id: route.serviceID) else { return }
        if !route.model.isEmpty { updated.setActiveModel(route.model) }
        aiConfig = updated
    }

    func deleteAIService(id: String) {
        var updated = aiConfig
        guard updated.deleteService(id: id) else { return }
        aiConfig = updated
        AIServiceHealthStore.remove(serviceID: id)
        aiServiceHealth = AIServiceHealthStore.load()
    }

    /// 用编辑中的服务（可能还没保存）拉取模型列表，不改动当前配置
    func fetchModels(for service: AIProviderProfile) async throws -> [AIModelInfo] {
        var probe = aiConfig
        probe.activateProfile(service)
        return try await AIClient(timeout: 35).fetchModels(config: probe)
    }

    /// 只用这一个 Key 测试服务；结果按服务和 Key 记下
    @discardableResult
    func testAIService(_ service: AIProviderProfile, key: String) async -> AIServiceHealthRecord {
        var probe = aiConfig
        var single = service
        single.setAPIKeys(key.isEmpty ? [] : [key])
        probe.activateProfile(single)
        let start = Date()
        let result: AIServiceHealthRecord
        do {
            _ = try await AIClient(timeout: 30).testConnection(config: probe)
            result = AIServiceHealthRecord(checkedAt: Date(), ok: true, latencyMs: Int(Date().timeIntervalSince(start) * 1000), message: "可用")
        } catch {
            result = AIServiceHealthRecord(checkedAt: Date(), ok: false, latencyMs: 0, message: AIServiceErrorText.reason(for: error))
        }
        AIServiceHealthStore.record(result, serviceID: service.id, key: key)
        aiServiceHealth = AIServiceHealthStore.load()
        return result
    }

```

- [ ] **Step 6：静态检查**

Run: `python Tools/verify_swift_integrity.py`
Expected: `OK  Swift Static Integrity Audit Passed (...)`

- [ ] **Step 7：提交**

```bash
git add App/Services/AIServiceHealthStore.swift App/ViewModels/AppState.swift
git commit -m "feat(app): AI service actions, health records and cross-process reload in AppState"
```

---

### Task 8：账号卡片与右上角头像

**Files:**
- Create: `Shared/AccountSummaryText.swift`、`App/Views/AccountEntryViews.swift`
- Modify: `App/Views/ContentView.swift`、`HomeTestView.swift:38-47`、`ThemeStudioView.swift:110`、`ClipboardPhrasesView.swift:106-110`、`DictionarySettingsView.swift:13-58`
- Test: `Tests/AppRedesignTests.swift`（新建）

**Interfaces:**
- Consumes: Task 7 `showAccountSheet`；已有 `UserAvatarView`、`CloudAccountView`、`AppState.isCloudAuthenticated`、`isLocalOfflineAccount`、`cloudConfig`
- Produces: `struct AccountSummaryText { let title: String; let subtitle: String; static func make(isCloudSignedIn:isLocalAccount:username:email:lastSyncedAt:now:) -> AccountSummaryText }`；视图 `AccountSummaryRow`、`AccountToolbarButton`

- [ ] **Step 1：写测试**

新建 `Tests/AppRedesignTests.swift`：

```swift
import Foundation
import XCTest

final class AppRedesignTests: XCTestCase {
    func testAccountSummaryCoversSignedOutLocalAndCloud() {
        let signedOut = AccountSummaryText.make(isCloudSignedIn: false, isLocalAccount: false, username: "", email: "", lastSyncedAt: nil)
        XCTAssertEqual(signedOut.title, "登录灵犀")

        let local = AccountSummaryText.make(isCloudSignedIn: false, isLocalAccount: true, username: "小林", email: "", lastSyncedAt: nil)
        XCTAssertEqual(local.title, "小林")
        XCTAssertEqual(local.subtitle, "本机档案 · 未开启云同步")

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let cloud = AccountSummaryText.make(isCloudSignedIn: true, isLocalAccount: false, username: "", email: "me@lingxi.im", lastSyncedAt: now.addingTimeInterval(-180), now: now)
        XCTAssertEqual(cloud.title, "灵犀用户")
        XCTAssertTrue(cloud.subtitle.hasPrefix("me@lingxi.im · 上次同步"))

        let neverSynced = AccountSummaryText.make(isCloudSignedIn: true, isLocalAccount: false, username: "A", email: "", lastSyncedAt: nil)
        XCTAssertEqual(neverSynced.subtitle, "云端已连接 · 还没有同步过")
    }
}
```

- [ ] **Step 2：新建 `Shared/AccountSummaryText.swift`**

```swift
import Foundation

/// 设置页顶部账号卡片的标题和副标题（未登录、本机档案、云端账号三种状态）。
struct AccountSummaryText: Equatable {
    let title: String
    let subtitle: String

    static func make(
        isCloudSignedIn: Bool,
        isLocalAccount: Bool,
        username: String,
        email: String,
        lastSyncedAt: Date?,
        now: Date = Date()
    ) -> AccountSummaryText {
        let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let mail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        if isCloudSignedIn {
            let sync: String
            if let lastSyncedAt {
                let formatter = RelativeDateTimeFormatter()
                formatter.locale = Locale(identifier: "zh_CN")
                formatter.unitsStyle = .full
                sync = "上次同步 " + formatter.localizedString(for: lastSyncedAt, relativeTo: now)
            } else {
                sync = "还没有同步过"
            }
            let lead = mail.isEmpty ? "云端已连接" : mail
            return AccountSummaryText(title: name.isEmpty ? "灵犀用户" : name, subtitle: "\(lead) · \(sync)")
        }
        if isLocalAccount {
            return AccountSummaryText(title: name.isEmpty ? "本机档案" : name, subtitle: "本机档案 · 未开启云同步")
        }
        return AccountSummaryText(title: "登录灵犀", subtitle: "云同步与跨设备接力；不登录也能使用全部打字功能")
    }
}
```

- [ ] **Step 3：新建 `App/Views/AccountEntryViews.swift`**

```swift
import SwiftUI

/// 设置页第一行：iOS「设置」风格的账号卡片。
struct AccountSummaryRow: View {
    @EnvironmentObject private var appState: AppState

    private var text: AccountSummaryText {
        AccountSummaryText.make(
            isCloudSignedIn: appState.isCloudAuthenticated,
            isLocalAccount: appState.isLocalOfflineAccount,
            username: appState.cloudConfig.username,
            email: appState.cloudConfig.email,
            lastSyncedAt: appState.cloudConfig.lastSyncedAt
        )
    }

    var body: some View {
        HStack(spacing: 14) {
            UserAvatarView(size: 60)
            VStack(alignment: .leading, spacing: 4) {
                Text(text.title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Color(Design.Palette.ink))
                    .lineLimit(1)
                Text(text.subtitle)
                    .font(.footnote)
                    .foregroundStyle(Color(Design.Palette.stone))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

/// 键盘、外观、助手、常用四个 Tab 右上角的头像，点按打开账号页。
struct AccountToolbarButton: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        Button {
            appState.showAccountSheet = true
        } label: {
            UserAvatarView(size: 30)
                .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel(appState.isCloudAuthenticated || appState.isLocalOfflineAccount ? "账号与云同步" : "登录灵犀")
    }
}
```

- [ ] **Step 4：账号弹窗**

`App/Views/ContentView.swift`：在 `.sheet(isPresented: $appState.showScreenshotVision) { ... }` 之后加：

```swift
        .sheet(isPresented: $appState.showAccountSheet) {
            NavigationStack {
                CloudAccountView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { appState.showAccountSheet = false }
                        }
                    }
            }
            .environmentObject(appState)
        }
```

- [ ] **Step 5：各 Tab 右上角头像**

`HomeTestView.swift`：把

```swift
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        appState.showPermissionsCenter = true
                    } label: {
                        Image(systemName: "checkmark.shield")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("权限与可用功能")
                }
            }
```

改成

```swift
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        appState.showPermissionsCenter = true
                    } label: {
                        Image(systemName: "checkmark.shield")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("权限与可用功能")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    AccountToolbarButton()
                }
            }
```

`ThemeStudioView.swift`：在 `.navigationTitle("外观")` 之后加：

```swift
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    AccountToolbarButton()
                }
            }
```

`ClipboardPhrasesView.swift`：把

```swift
                        .accessibilityLabel("新建快捷短语")
                    }
                }
            }
            .confirmationDialog("清空未置顶的剪贴板记录？", isPresented: $showClearConfirm, titleVisibility: .visible) {
```

改成

```swift
                        .accessibilityLabel("新建快捷短语")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    AccountToolbarButton()
                }
            }
            .confirmationDialog("清空未置顶的剪贴板记录？", isPresented: $showClearConfirm, titleVisibility: .visible) {
```

助手页的头像在 Task 10 重写时加。

- [ ] **Step 6：设置页顶部账号卡片**

`DictionarySettingsView.swift`：把 `List {` 后面的

```swift
                if query.isEmpty {
                    Section {
                        ConfigurationDeliveryCard()
```

改成

```swift
                if query.isEmpty {
                    Section {
                        NavigationLink { CloudAccountView() } label: {
                            AccountSummaryRow()
                        }
                        .accessibilityIdentifier("settings.account")
                    }
                    Section {
                        ConfigurationDeliveryCard()
```

再删掉列表底部的这三行（账号入口已经在顶部）：

```swift
                        NavigationLink { CloudAccountView() } label: {
                            LXNavRow(icon: "person.crop.circle", title: appState.isCloudAuthenticated ? "灵犀账号" : "账号与云端（可选）", subtitle: "未登录也能使用离线输入与本机配置交接")
                        }
```

- [ ] **Step 7：静态检查**

Run: `python Tools/verify_swift_integrity.py`
Expected: `OK  Swift Static Integrity Audit Passed (...)`

- [ ] **Step 8：提交**

```bash
git add Shared/AccountSummaryText.swift App/Views/AccountEntryViews.swift App/Views/ContentView.swift App/Views/HomeTestView.swift App/Views/ThemeStudioView.swift App/Views/ClipboardPhrasesView.swift App/Views/DictionarySettingsView.swift Tests/AppRedesignTests.swift
git commit -m "feat(app): account card at top of settings and avatar on tab toolbars"
```

### Tasks 9–14：界面、键盘与交付

- [ ] Task 9：AIServiceEditorView 用独立草稿编辑服务，系统粘贴、多个 Key、连接测试、模型拉取、多选、别名、Header 与快速/深度/识图/语音模型。异步结果绑定草稿批次；保存失败留在表单。
- [ ] Task 10：助手页第一屏提供添加服务和切换；服务列表不折叠；接回写作、语气对比、圆桌、流水线、参数模板、诊断等全部入口；设置搜索可以找到 AI 服务。
- [ ] Task 11：AIRoutePickerList 共用于全局、任务、技能和单个对话；语音任务排除 Claude；模型选择同时携带服务 id。
- [ ] Task 12：键盘技能行可切服务与模型；生成中禁切；当前选择写盘失败保持原值；生成来源独立显示，不污染插入内容。
- [ ] Task 13：快捷指令支持按名称切换服务，隔离沙盒时提示需要交接。
- [ ] Task 14：运行静态检查、IPA Python 测试、输入引擎回归与 diff 检查；新增验证记录，明确本机无法运行 XCTest/模拟器/真机。

## 执行补充（2026-12-01）

用户已经要求实施，当前会话内顺序完成。沿用当前功能分支，不创建 worktree，不自动提交或推送。计划中的提交/推送及 CI 检查点改为最终交付记录，不作为本地实现的阻塞步骤。当前环境没有 Swift/Xcode，XCTest 先写后实现，但不能声称执行过红绿测试。

复核后的修正：测试必须禁止同服务换 Key；迁移保留已保存服务的连接，避免工作副本写回覆盖刚编辑的新 Key；模型缓存只在协议、地址、认证来源相同才复用；Key 轮换不得写入持久化服务；余额和统计按已批准批次留到第二批。


## 当前实施记录（2026-12-01）

已在原功能分支工作区实施第一批，未自动提交、推送、发布。具体文件、实际验证和待验收内容以 `docs/AI_SERVICES_VALIDATION.md` 为准。

- [x] 服务字段、旧数据迁移、认证隔离、写回与增删改。
- [x] 多 Key、任务路由、技能和单个对话的模型选择。
- [x] 连接测试不借用备用服务；有任何输出后不重试。
- [x] 交接携带全部服务，按完整认证身份复用缓存。
- [x] 顶部账号卡片、各 Tab 头像、助手页重构、完整功能入口。
- [x] 编辑草稿、模型多选/显示名、系统粘贴、连接测试、异步批次保护。
- [x] 键盘服务/模型切换、来源标注、重试保留原任务和指定模型、服务切换快捷指令。
- [x] 功能分支 CI 触发与仅主分支更新 Release 的条件；没有触发云构建。
- [x] 新增服务与账号 XCTest 源码（尚未执行）。
- [ ] macOS 编译、XCTest、模拟器和个人签名真机验收。

此前各任务中的「提交」「推送前确认」步骤不在本次执行范围内。未具备 Xcode 的本机不会声称通过 Swift 红绿测试。

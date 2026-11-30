import Foundation

/// 同一时刻只展示一种顶栏内容；正在输入和用户主动编辑优先于被动建议。
enum KeyboardToolbarPresentation: Equatable {
    case candidates, idle, selection, inlineCommand, clipboard, screenshot, impulse

    struct Context: Equatable {
        var hasComposing = false
        var hasActiveAssistant = false
        var hasSelection = false
        var hasInlineCommand = false
        var hasClipboard = false
        var hasScreenshot = false
        var hasImpulseSuggestion = false
    }

    static func resolve(_ context: Context) -> KeyboardToolbarPresentation {
        if context.hasComposing { return .candidates }
        if context.hasActiveAssistant { return .idle }
        if context.hasSelection { return .selection }
        if context.hasInlineCommand { return .inlineCommand }
        if context.hasClipboard { return .clipboard }
        if context.hasScreenshot { return .screenshot }
        if context.hasImpulseSuggestion { return .impulse }
        return .idle
    }
}

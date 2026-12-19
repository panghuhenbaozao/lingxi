import Foundation

/// 宿主输入框身份与隐私快照（纯值类型，不依赖 UIKit，供键盘控制器与单元测试复用）。
struct KeyboardHostFieldSnapshot: Equatable {
    let documentIdentifier: UUID
    let keyboardTypeRawValue: Int
    let returnKeyTypeRawValue: Int
    let isSecureField: Bool
    let isPrivateInputContext: Bool
}

/// 宿主输入框代际跟踪器：输入框身份、键盘类型、安全输入或隐私上下文变化时推进 generation。
struct KeyboardHostFieldGenerationTracker: Equatable {
    private(set) var generation: UInt64 = 0
    private(set) var snapshot: KeyboardHostFieldSnapshot?

    init() {}

    @discardableResult
    mutating func observe(_ snapshot: KeyboardHostFieldSnapshot) -> UInt64 {
        if self.snapshot != snapshot {
            self.snapshot = snapshot
            generation &+= 1
        }
        return generation
    }
}

/// 键盘输入侧 P1-7 隐私门控纯策略集合。
enum KeyboardInputPrivacyPolicy {
    /// 私密输入上下文（密码框/无痕）不进入异步候选缓存管线，回退本地同步计算。
    static func allowsAsyncCandidateComputation(isPrivateInputContext: Bool) -> Bool {
        !isPrivateInputContext
    }

    /// 异步候选发布前校验：候选代际、宿主输入框代际/快照一致，且当前不在安全输入或私密上下文。
    static func allowsAsyncCandidatePublication(
        expectedGeneration: UInt64,
        currentGeneration: UInt64,
        expectedHostFieldGeneration: UInt64,
        currentHostFieldGeneration: UInt64,
        expectedHostField: KeyboardHostFieldSnapshot,
        currentHostField: KeyboardHostFieldSnapshot,
        currentIsSecureField: Bool,
        currentIsPrivateInputContext: Bool
    ) -> Bool {
        guard expectedGeneration == currentGeneration,
              expectedHostFieldGeneration == currentHostFieldGeneration,
              expectedHostField == currentHostField,
              currentHostField.isSecureField == currentIsSecureField,
              !currentIsSecureField,
              !currentIsPrivateInputContext else {
            return false
        }
        return true
    }

    /// 打字统计调用点门控：密码框、无痕模式或统计开关关闭时不得记录任何计数。
    static func allowsTypingStatsRecording(
        isSecureField: Bool,
        isIncognito: Bool,
        isTypingStatsEnabled: Bool
    ) -> Bool {
        PrivacyGate.allows(
            .recordTypingStats,
            in: PrivacyContext(
                isFullAccess: true,
                isIncognito: isIncognito,
                isSecureField: isSecureField,
                isTypingStatsEnabled: isTypingStatsEnabled
            )
        )
    }

    /// 选择撤销记录不得在私密上下文创建（可能包含私密词条/已学词文本）。
    static func allowsSelectionUndoCreation(isPrivateInputContext: Bool) -> Bool {
        !isPrivateInputContext
    }

    /// 快速撤销（退格静默撤回误学/快速撤销统计）不得在私密上下文执行。
    static func allowsQuickUndoExecution(isPrivateInputContext: Bool) -> Bool {
        !isPrivateInputContext
    }

    /// 快速撤销只在非私密且允许个人学习变更时回滚词库学习副作用。
    static func allowsQuickUndoLearning(
        isPrivateInputContext: Bool,
        allowsPersonalLearningMutation: Bool
    ) -> Bool {
        !isPrivateInputContext && allowsPersonalLearningMutation
    }
}

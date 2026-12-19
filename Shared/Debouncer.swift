import Foundation

/// 可取消、可同步冲刷的去抖调度器：合并高频 UI 变更（如滑杆拖动），避免主线程连续写盘。
final class Debouncer {
    private let delay: TimeInterval
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var workItem: DispatchWorkItem?
    private var pendingAction: (() -> Void)?
    private var generation: UInt64 = 0

    init(delay: TimeInterval, queue: DispatchQueue = .main) {
        self.delay = max(0, delay)
        self.queue = queue
    }

    deinit {
        lock.lock()
        workItem?.cancel()
        workItem = nil
        pendingAction = nil
        lock.unlock()
    }

    var hasPendingWork: Bool {
        lock.lock()
        defer { lock.unlock() }
        return pendingAction != nil
    }

    func schedule(_ action: @escaping () -> Void) {
        lock.lock()
        workItem?.cancel()
        pendingAction = action
        generation &+= 1
        let scheduledGeneration = generation
        let item = DispatchWorkItem { [weak self] in
            self?.executePending(ifGeneration: scheduledGeneration)
        }
        workItem = item
        lock.unlock()
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    func flushNow() {
        executePending()
    }

    func cancel() {
        lock.lock()
        generation &+= 1
        workItem?.cancel()
        workItem = nil
        pendingAction = nil
        lock.unlock()
    }

    private func executePending(ifGeneration expectedGeneration: UInt64? = nil) {
        lock.lock()
        if let expectedGeneration, generation != expectedGeneration {
            lock.unlock()
            return
        }
        generation &+= 1
        workItem?.cancel()
        workItem = nil
        let action = pendingAction
        pendingAction = nil
        lock.unlock()
        action?()
    }
}

/// 面向 `@MainActor` 状态对象的可取消、可同步冲刷去抖调度器。
@MainActor
final class MainActorDebouncer {
    private let delayNs: UInt64
    private var task: Task<Void, Never>?
    private var pendingAction: (@MainActor () -> Void)?

    init(delay: TimeInterval) {
        self.delayNs = UInt64(max(0, delay) * 1_000_000_000)
    }

    deinit {
        task?.cancel()
    }

    var hasPendingWork: Bool { pendingAction != nil }

    func schedule(_ action: @escaping @MainActor () -> Void) {
        task?.cancel()
        pendingAction = action
        let sleepNs = delayNs
        task = Task { @MainActor [weak self] in
            if sleepNs > 0 {
                try? await Task.sleep(nanoseconds: sleepNs)
            }
            guard !Task.isCancelled else { return }
            self?.flushNow()
        }
    }

    func flushNow() {
        task?.cancel()
        task = nil
        let action = pendingAction
        pendingAction = nil
        action?()
    }

    func cancel() {
        task?.cancel()
        task = nil
        pendingAction = nil
    }
}

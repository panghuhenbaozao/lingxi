import Darwin
import Foundation
import os.signpost

struct PerfToken {
    let metric: String
    let signpostID: OSSignpostID
    let startUptimeNs: UInt64
}

struct PerfSummary: Equatable, Identifiable {
    let metric: String
    let count: Int
    let p50Ms: Double
    let p95Ms: Double
    let maxMs: Double

    var id: String { metric }
}

/// 轻量级性能测量与环形采样汇总（os_signpost + 仅本机内存，不落正文、不联网）。
enum Perf {
    static let maxSamplesPerMetric = 100
    private static let log = OSLog(subsystem: "com.lingxi.ime", category: "perf")
    private static let lock = NSLock()
    private static var samples: [String: [Double]] = [:]

    static func begin(_ metric: String) -> PerfToken {
        let sid = OSSignpostID(log: log)
        os_signpost(.begin, log: log, name: "perf", signpostID: sid, "%{public}@", metric as NSString)
        return PerfToken(metric: metric, signpostID: sid, startUptimeNs: DispatchTime.now().uptimeNanoseconds)
    }

    static func end(_ token: PerfToken) {
        let endNs = DispatchTime.now().uptimeNanoseconds
        os_signpost(.end, log: log, name: "perf", signpostID: token.signpostID, "%{public}@", token.metric as NSString)
        let elapsedNs = endNs >= token.startUptimeNs ? (endNs - token.startUptimeNs) : 0
        record(metric: token.metric, durationMs: Double(elapsedNs) / 1_000_000.0)
    }

    static func record(metric: String, durationMs: Double) {
        guard !metric.isEmpty, durationMs.isFinite, durationMs >= 0 else { return }
        lock.lock()
        var list = samples[metric] ?? []
        list.append(durationMs)
        if list.count > maxSamplesPerMetric {
            list.removeFirst(list.count - maxSamplesPerMetric)
        }
        samples[metric] = list
        lock.unlock()
    }

    static func summary(for metric: String) -> PerfSummary? {
        lock.lock()
        let values = samples[metric]
        lock.unlock()
        guard let values, !values.isEmpty else { return nil }
        let sorted = values.sorted()
        return PerfSummary(
            metric: metric,
            count: sorted.count,
            p50Ms: percentile(sorted, p: 0.50),
            p95Ms: percentile(sorted, p: 0.95),
            maxMs: sorted.last ?? 0
        )
    }

    static func allSummaries() -> [PerfSummary] {
        lock.lock()
        let keys = samples.keys.sorted()
        lock.unlock()
        return keys.compactMap { summary(for: $0) }
    }

    static func currentMemoryMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
        let capacity = Int(count)
        let status = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: capacity) { intPtr in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), intPtr, &count)
            }
        }
        guard status == KERN_SUCCESS else { return 0 }
        return Double(info.resident_size) / (1024.0 * 1024.0)
    }

    static func reset() {
        lock.lock()
        samples.removeAll(keepingCapacity: false)
        lock.unlock()
    }

    private static func percentile(_ sorted: [Double], p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let clamped = min(1.0, max(0.0, p))
        let index = Int(ceil(clamped * Double(sorted.count))) - 1
        return sorted[min(sorted.count - 1, max(0, index))]
    }
}

import Foundation
import Darwin

/// All sampling state is confined to the timer's serial queue. At most one main-queue probe is pending.
nonisolated final class RuntimeHealth: @unchecked Sendable {
    struct DelayBuckets: Equatable, Sendable {
        var under16 = 0
        var ms16To50 = 0
        var ms50To100 = 0
        var over100 = 0
        var maxMs = 0

        mutating func record(_ delayMs: Int) {
            maxMs = max(maxMs, delayMs)
            switch delayMs {
            case ..<16: under16 += 1
            case 16..<50: ms16To50 += 1
            case 50..<100: ms50To100 += 1
            default: over100 += 1
            }
        }

        var total: Int { under16 + ms16To50 + ms50To100 + over100 }
    }

    private let timer: DispatchSourceTimer
    private let probeTimer: DispatchSourceTimer
    private let queue = DispatchQueue(label: "com.lakphy.any.health", qos: .utility)
    private var pending: DispatchTime?
    private var previousCPU: (ticks: UInt64, seconds: Double)?
    private var delayBuckets = DelayBuckets()

    init() {
        timer = DispatchSource.makeTimerSource(queue: queue)
        probeTimer = DispatchSource.makeTimerSource(queue: queue)

        timer.schedule(deadline: .now() + .seconds(5), repeating: .seconds(60), leeway: .seconds(5))
        timer.setEventHandler { [weak self] in self?.sample() }
        timer.resume()

        probeTimer.schedule(deadline: .now() + .seconds(2), repeating: .seconds(5), leeway: .seconds(1))
        probeTimer.setEventHandler { [weak self] in self?.probeMainQueue() }
        probeTimer.resume()
    }

    deinit {
        timer.cancel()
        probeTimer.cancel()
    }

    private func probeMainQueue() {
        guard pending == nil else { return }
        let now = DispatchTime.now()
        pending = now
        DispatchQueue.main.async { [weak self] in
            let delay = Int((DispatchTime.now().uptimeNanoseconds - now.uptimeNanoseconds) / 1_000_000)
            self?.queue.async { [weak self] in
                guard let self else { return }
                self.pending = nil
                self.delayBuckets.record(delay)
                if delay >= 250 { RuntimeLog.record("main.queue.delay", .slow, metrics: ["delayMs": delay]) }
            }
        }
    }

    private func sample() {
        let now = DispatchTime.now()
        var metrics: [String: Int] = ["thermalState": ProcessInfo.processInfo.thermalState.rawValue]
        var usage = rusage()
        if getrusage(RUSAGE_SELF, &usage) == 0 {
            let seconds = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
                + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
            if let previousCPU, now.uptimeNanoseconds > previousCPU.ticks {
                let interval = Double(now.uptimeNanoseconds - previousCPU.ticks) / 1_000_000_000
                metrics["cpuPercent"] = Int((100 * (seconds - previousCPU.seconds) / interval).rounded())
            }
            previousCPU = (now.uptimeNanoseconds, seconds)
        }
        var memory = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: memory) / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &memory) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        if status == KERN_SUCCESS { metrics["residentMiB"] = Int(memory.resident_size / 1_048_576) }
        if let pending {
            metrics["mainProbePendingMs"] = Int((now.uptimeNanoseconds - pending.uptimeNanoseconds) / 1_000_000)
        } else {
            probeMainQueue()
        }
        if delayBuckets.total > 0 {
            metrics["mainDelayLt16"] = delayBuckets.under16
            metrics["mainDelay16to50"] = delayBuckets.ms16To50
            metrics["mainDelay50to100"] = delayBuckets.ms50To100
            metrics["mainDelayGe100"] = delayBuckets.over100
            metrics["mainDelayMaxMs"] = delayBuckets.maxMs
            delayBuckets = DelayBuckets()
        }
        RuntimeLog.record("process.health", .sample, metrics: metrics)
    }
}

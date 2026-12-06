import Foundation
import Darwin

/// All sampling state is confined to the timer's serial queue. At most one main-queue probe is pending.
nonisolated final class RuntimeHealth: @unchecked Sendable {
    private let timer: DispatchSourceTimer
    private let queue = DispatchQueue(label: "com.lakphy.any.health", qos: .utility)
    private var pending: DispatchTime?
    private var previousCPU: (ticks: UInt64, seconds: Double)?

    init() {
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .seconds(5), repeating: .seconds(60), leeway: .seconds(5))
        timer.setEventHandler { [weak self] in self?.sample() }
        timer.resume()
    }

    deinit { timer.cancel() }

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
            pending = now
            DispatchQueue.main.async { [weak self] in
                let delay = Int((DispatchTime.now().uptimeNanoseconds - now.uptimeNanoseconds) / 1_000_000)
                self?.queue.async { [weak self] in
                    self?.pending = nil
                    if delay >= 250 { RuntimeLog.record("main.queue.delay", .slow, metrics: ["delayMs": delay]) }
                }
            }
        }
        RuntimeLog.record("process.health", .sample, metrics: metrics)
    }
}

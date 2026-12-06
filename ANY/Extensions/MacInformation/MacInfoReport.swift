import Foundation
import Synchronization

nonisolated struct MacInfoCard: Sendable {
    struct Row: Sendable {
        let label: String
        let value: String
    }
    let title: String
    let rows: [Row]

    init(_ title: String, _ fields: [(String, String?)]) {
        self.title = title
        rows = fields.compactMap { label, value in
            guard let value, !value.isEmpty else { return nil }
            return Row(label: label, value: value)
        }
    }
}

typealias ProfileRecord = [String: Any]
typealias ProfileReport = [String: [ProfileRecord]]

extension Dictionary where Key == String, Value == Any {
    nonisolated func field(_ key: String) -> String? {
        switch self[key] {
        case let text as String: text.isEmpty ? nil : text
        case let number as NSNumber: number.stringValue
        case let int as Int: String(int)
        case let values as [String]: values.isEmpty ? nil : values.joined(separator: "\n")
        default: nil
        }
    }

    nonisolated func record(_ key: String) -> ProfileRecord { self[key] as? ProfileRecord ?? [:] }
    nonisolated func children(_ key: String = "_items") -> [ProfileRecord] { self[key] as? [ProfileRecord] ?? [] }
}

nonisolated enum MacInfoReport {
    static func types(for category: MacCategory) -> [String] {
        switch category {
        case .overview: ["SPHardwareDataType", "SPSoftwareDataType"]
        case .chip: ["SPHardwareDataType", "SPDisplaysDataType", "SPMemoryDataType"]
        case .battery: ["SPPowerDataType"]
        case .displays: ["SPDisplaysDataType"]
        case .ports: ["SPThunderboltDataType", "SPUSBHostDataType", "SPCardReaderDataType"]
        case .network: ["SPNetworkDataType"]
        case .storage: ["SPStorageDataType"]
        case .audio: ["SPAudioDataType"]
        case .bluetooth: ["SPBluetoothDataType"]
        }
    }

    @concurrent static func load(_ category: MacCategory) async throws -> [MacInfoCard] {
        let span = RuntimeLog.Span()
        let process = Process()
        let output = Pipe()
        let requested = types(for: category)
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        process.arguments = ["-json", "-timeout", "12"] + requested
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        // Serialize launch and cancellation so leaving a page during launch also stops its reader.
        let cancelled = Mutex(false)
        let data = try await withTaskCancellationHandler {
            try cancelled.withLock { stopping in
                if stopping { throw CancellationError() }
                try process.run()
            }
            let bytes = try output.fileHandleForReading.readToEnd()
            process.waitUntilExit()
            try Task.checkCancellation()
            guard process.terminationStatus == 0, let bytes else {
                RuntimeLog.record("macInfo.profiler", .failed, span: span, code: Int(process.terminationStatus))
                throw CocoaError(.fileReadUnknown)
            }
            RuntimeLog.record("macInfo.profiler", span: span)
            return bytes
        } onCancel: {
            cancelled.withLock {
                $0 = true
                if process.isRunning { process.terminate() }
            }
        }
        guard let report = try JSONSerialization.jsonObject(with: data) as? ProfileReport,
              requested.contains(where: { report[$0] != nil }) else { throw CocoaError(.fileReadCorruptFile) }

        let cards: [MacInfoCard] = switch category {
        case .overview: overview(report)
        case .chip: chip(report)
        case .battery: battery(report, registry: smartBattery())
        case .displays: displays(report)
        case .ports: ports(report)
        case .network: network(report)
        case .storage: storage(report)
        case .audio: audio(report)
        case .bluetooth: bluetooth(report)
        }
        return cards.filter { !$0.rows.isEmpty }
    }

    static func yesNo(_ value: String?) -> String? {
        switch value?.lowercased() {
        case "true", "yes", "1", "spdisplays_yes": "是"
        case "false", "no", "0", "spdisplays_no", "spdisplays_off": "否"
        default: value
        }
    }

    static func bytes(_ count: Int64?) -> String? {
        count.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
    }
}

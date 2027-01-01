import Foundation
import OSLog

/// Producers only enqueue metadata. No I/O, serialization, or callbacks run under the inbox lock.
nonisolated final class RuntimeLog: Sendable {
    enum Outcome: String, Encodable {
        case started, ok, skipped, cancelled, fallback, failed, slow, sample, dropped
    }

    struct Event: Encodable, Sendable {
        let time: Date
        let event: String
        let outcome: Outcome
        let component: String?
        let operation: UUID?
        let elapsedMs: Int?
        let domain: String?
        let code: Int?
        let metrics: [String: Int]?
        let tags: [String: String]?
    }

    static var directory: URL {
        URL.libraryDirectory.appending(path: "Logs/ANY", directoryHint: .isDirectory)
    }

    private static let shared: RuntimeLog? = {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return nil }
        #if FAN_CONTROL_HELPER
        let logger = Logger(subsystem: "com.lakphy.any.fan-control", category: "service")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return RuntimeLog { records in
            for record in records {
                let type: OSLogType = record.outcome == .failed ? .error : .default
                let json = try encoder.encode(record)
                logger.log(level: type, "\(String(decoding: json, as: UTF8.self), privacy: .public)")
            }
        }
        #else
        // Directory resolution and all file management happen on the consumer queue.
        let files = DiagnosticFiles()
        return RuntimeLog { try files.append($0, in: directory) }
        #endif
    }()

    private struct Inbox {
        var events: [Event] = []
        var draining = false
        var dropped = 0
        var retryAfter: ContinuousClock.Instant?
    }

    private let inbox = OSAllocatedUnfairLock(initialState: Inbox())
    private let queue = DispatchQueue(label: "com.lakphy.any.diagnostics", qos: .utility)
    private let capacity: Int
    private let write: @Sendable ([Event]) throws -> Void
    private let retryDelay: Duration
    private static let fallback = Logger(subsystem: "com.lakphy.any", category: "diagnostics")

    init(capacity: Int = 2048, retryDelay: Duration = .seconds(30), write: @escaping @Sendable ([Event]) throws -> Void) {
        self.capacity = capacity
        self.write = write
        self.retryDelay = retryDelay
    }

    @TaskLocal static var destination: RuntimeLog? = shared
    @TaskLocal static var operation: UUID?

    struct Span: Sendable {
        let id: UUID
        let start = ContinuousClock.now

        init(id: UUID? = nil) {
            self.id = id ?? RuntimeLog.operation ?? UUID()
        }

        var elapsedMs: Int {
            let parts = start.duration(to: .now).components
            return Int(parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000)
        }
    }

    /// Quantizes text length into coarse upper-bound buckets so raw text length isn't exposed verbatim.
    static func lengthBucket(for text: String) -> Int {
        switch text.count {
        case 0: 0
        case 1...3: 3
        case 4...10: 10
        case 11...30: 30
        case 31...100: 100
        case 101...500: 500
        default: 1000
        }
    }

    // Names and tag values must be compile-time StaticString literals. Components are registered
    // provider/extension IDs or fixed enum values. Never pass user content, URLs, paths,
    // error descriptions, or server messages here.
    static func record(_ name: StaticString, _ outcome: Outcome = .ok, component: String? = nil,
                       span: Span? = nil, operation: UUID? = nil, error: Error? = nil, code: Int? = nil,
                       metrics: [String: Int]? = nil, tags: [String: StaticString]? = nil) {
        guard let destination else { return }
        destination.submit(makeEvent(name, outcome, component: component, span: span, operation: operation,
                                     error: error, code: code, metrics: metrics, tags: tags))
    }

    static func makeEvent(_ name: StaticString, _ outcome: Outcome, component: String? = nil,
                          span: Span? = nil, operation: UUID? = nil, error: Error? = nil, code: Int? = nil,
                          metrics: [String: Int]? = nil, tags: [String: StaticString]? = nil) -> Event {
        let ns = error as NSError?
        let domain = ns.map { value in
            switch value.domain {
            case NSURLErrorDomain, NSCocoaErrorDomain, NSPOSIXErrorDomain, NSOSStatusErrorDomain: value.domain
            default: error is DecodingError ? "decode" : error is EncodingError ? "encode" : "application"
            }
        }
        let cancelled = error is CancellationError || (ns?.domain == NSURLErrorDomain && ns?.code == NSURLErrorCancelled)
        let resolvedTags = tags.map { Dictionary(uniqueKeysWithValues: $0.map { ($0.key, $0.value.description) }) }
        return Event(time: .now, event: name.description, outcome: cancelled ? .cancelled : outcome,
                     component: component, operation: span?.id ?? operation ?? Self.operation, elapsedMs: span?.elapsedMs,
                     domain: domain, code: code ?? ns?.code, metrics: metrics, tags: resolvedTags)
    }

    func submit(_ event: Event) {
        let schedule = inbox.withLock { state in
            if let deadline = state.retryAfter, ContinuousClock.now < deadline {
                state.dropped += 1
                return false
            }
            guard state.events.count < capacity else {
                state.dropped += 1
                return false
            }
            state.events.append(event)
            guard !state.draining else { return false }
            state.draining = true
            return true
        }
        if schedule { queue.async { self.drain() } }
    }

    private func drain() {
        while true {
            let (batch, dropped) = inbox.withLock { state in
                guard !state.events.isEmpty else {
                    state.draining = false
                    return ([Event](), 0)
                }
                let batch = state.events
                state.events = []
                let dropped = state.dropped
                state.dropped = 0
                return (batch, dropped)
            }
            guard !batch.isEmpty else { return }
            do {
                var records = batch
                if dropped > 0 {
                    records.append(Self.makeEvent("diagnostics.dropped", .dropped, metrics: ["count": dropped]))
                }
                try write(records)
            } catch {
                inbox.withLock { state in
                    state.dropped += dropped + batch.count + state.events.count
                    state.events.removeAll()
                    state.retryAfter = .now + retryDelay
                    state.draining = false
                }
                Self.fallback.error("Local diagnostics unavailable, code=\((error as NSError).code). Retrying on a later event.")
                return
            }
        }
    }
}

/// Single-consumer writer. A nonblocking file lock also protects rotation if two copies of ANY run.
nonisolated final class DiagnosticFiles: @unchecked Sendable {
    private let maxBytes: Int
    private var lastCleanupDay: Int?
    private let session = UUID()
    private static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    private static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return encoder
    }()

    init(maxBytes: Int = 1_048_576) { self.maxBytes = maxBytes }

    func append(_ events: [RuntimeLog.Event], in directory: URL, now: Date = .now) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let lockFD = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard lockFD >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { close(lockFD) }
        guard flock(lockFD, LOCK_EX | LOCK_NB) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }

        let day = Int(floor(now.timeIntervalSince1970 / 86_400))
        if lastCleanupDay != day {
            for name in try fm.contentsOfDirectory(atPath: directory.path) {
                let parts = name.split(separator: ".")
                guard parts.count == 3, parts[0] == "runtime", let fileDay = Int(parts[1]),
                      ["jsonl", "previous"].contains(parts[2]), fileDay < day - 6 || fileDay > day else { continue }
                // unlink never recurses into an unrelated directory with a similar name.
                if unlinkat(lockFD, name, 0) != 0, errno != EPERM, errno != EISDIR, errno != ENOENT {
                    throw POSIXError(.init(rawValue: errno) ?? .EIO)
                }
            }
            lastCleanupDay = day
        }
        struct Line: Encodable {
            let session: UUID
            let version: String?
            let build: String?
            let pid: Int32
            let record: RuntimeLog.Event
        }
        var data = Data()
        for event in events {
            var line = try encoder.encode(Line(session: session, version: Self.version, build: Self.build, pid: getpid(), record: event))
            line.append(0x0a)
            guard line.count <= maxBytes else { continue }
            if data.count + line.count > maxBytes {
                try write(data, day: day, directory: directory)
                data.removeAll(keepingCapacity: true)
            }
            data.append(line)
        }
        if !data.isEmpty { try write(data, day: day, directory: directory) }
    }

    private func write(_ data: Data, day: Int, directory: URL) throws {
        let path = directory.appending(path: "runtime.\(day).jsonl").path
        let previous = directory.appending(path: "runtime.\(day).previous").path
        func openLog() throws -> FileHandle {
            let fd = open(path, O_RDWR | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
            guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        }
        var file = try openLog()
        var info = stat()
        guard fstat(file.fileDescriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw POSIXError(.EIO) }
        // A killed writer or full disk may leave the last JSON line incomplete.
        // Repair only the tail under the rotation lock before appending another record.
        if info.st_size > 0 {
            var last: UInt8 = 0
            guard pread(file.fileDescriptor, &last, 1, info.st_size - 1) == 1 else { throw POSIXError(.EIO) }
            if last != 0x0a {
                let offset = UInt64(max(0, info.st_size - Int64(maxBytes)))
                try file.seek(toOffset: offset)
                let tail = try file.read(upToCount: maxBytes) ?? Data()
                let end = tail.lastIndex(of: 0x0a).map { offset + UInt64($0 + 1) } ?? 0
                try file.truncate(atOffset: end)
                info.st_size = Int64(end)
            }
        }
        if info.st_size + Int64(data.count) > Int64(maxBytes) {
            try file.close()
            guard rename(path, previous) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            file = try openLog()
        }
        try file.write(contentsOf: data)
        try file.close()
    }
}

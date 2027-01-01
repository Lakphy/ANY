import AppKit
import Observation

/// Polls the general pasteboard and keeps a persisted list of recent copies: text, images,
/// files, links, and colors. Image bytes live next to the JSON file.
@Observable
final class ClipboardHistory {
    private(set) var entries: [ClipboardEntry] = []

    static let blobDirectoryName = "blobs"

    struct PollSummary: Equatable {
        var polls = 0
        var recorded = 0
        var pausedForPermission = 0
        var skippedSensitive = 0
        var blobFailures = 0
    }

    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private let preferences: ClipboardPreferences
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var lastChangeCount: Int?
    @ObservationIgnored private var blockedChangeCount: Int?
    @ObservationIgnored private var pollSummary = PollSummary()
    @ObservationIgnored private var lastSummaryAt = ContinuousClock.now

    private static let pollInterval = Duration.milliseconds(500)
    private static let summaryInterval = Duration.seconds(60)

    init(fileURL: URL, preferences: ClipboardPreferences) {
        self.fileURL = fileURL
        self.preferences = preferences
        load()
        trimToLimit()
    }

    var isMonitoring: Bool { pollTask != nil }

    func startMonitoring() {
        guard pollTask == nil else { return }
        lastChangeCount = NSPasteboard.general.changeCount
        lastSummaryAt = ContinuousClock.now
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.pollInterval)
                guard !Task.isCancelled, let self else { return }
                let pasteboard = NSPasteboard.general
                self.captureChange(from: pasteboard, access: pasteboard.accessBehavior)
                if self.lastSummaryAt.duration(to: .now) >= Self.summaryInterval {
                    self.flushPollSummary()
                }
            }
        }
    }

    func stopMonitoring() {
        pollTask?.cancel()
        pollTask = nil
        flushPollSummary()
    }

    func flushPollSummary() {
        let summary = pollSummary
        lastSummaryAt = ContinuousClock.now
        guard summary.polls > 0 || summary.recorded > 0 || summary.pausedForPermission > 0
                || summary.skippedSensitive > 0 || summary.blobFailures > 0 else { return }
        pollSummary = PollSummary()
        RuntimeLog.record("clipboard.poll.summary", .sample, component: "clipboard", metrics: [
            "polls": summary.polls,
            "recorded": summary.recorded,
            "pausedForPermission": summary.pausedForPermission,
            "skippedSensitive": summary.skippedSensitive,
            "blobFailures": summary.blobFailures,
        ])
    }

    /// Inserts `capture` at the front. The same contents, copied again, replace the older row
    /// instead of appearing twice. Returns nil when an image could not be written to disk.
    @discardableResult
    func record(_ capture: ClipboardCapture, date: Date = .now, sourceApp: String? = nil) -> UUID? {
        guard let entry = makeEntry(capture, date: date, sourceApp: sourceApp) else { return nil }
        let duplicates = entries.filter { $0.dedupeKey == entry.dedupeKey }
        entries.removeAll { $0.dedupeKey == entry.dedupeKey }
        entries.insert(entry, at: 0)
        save()
        duplicates.forEach(deleteBlobs)
        trimToLimit()
        return entry.id
    }

    func attachQRPayloads(_ payloads: [String], to id: UUID) {
        let payloads = payloads
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !payloads.isEmpty, let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].qrPayloads = payloads
        save()
    }

    func remove(_ id: UUID) {
        let removed = entries.filter { $0.id == id }
        entries.removeAll { $0.id == id }
        save()
        removed.forEach(deleteBlobs)
    }

    func removeAll() {
        let removed = entries
        entries.removeAll()
        save()
        removed.forEach(deleteBlobs)
    }

    func trimToLimit() {
        let limit = preferences.historyLimit
        guard entries.count > limit else { return }
        let dropped = Array(entries.suffix(entries.count - limit))
        entries.removeLast(entries.count - limit)
        save()
        dropped.forEach(deleteBlobs)
    }

    func imageBytes(for entry: ClipboardEntry) -> ClipboardImageBytes {
        ClipboardImageBytes(
            png: blobData(named: entry.imageFilename),
            tiff: blobData(named: entry.tiffFilename)
        )
    }

    /// File holding the row thumbnail. PNG when the copy had one, otherwise TIFF.
    /// Does not read or decode the file.
    func imageFileURL(for entry: ClipboardEntry) -> URL? {
        guard let name = entry.imageFilename ?? entry.tiffFilename else { return nil }
        guard Self.isBlobName(name) else { return nil }
        return blobsDirectory.appending(path: name)
    }

    func captureChange(from pasteboard: NSPasteboard, access: NSPasteboard.AccessBehavior) {
        pollSummary.polls += 1
        let count = pasteboard.changeCount
        guard !Pasteboard.isBorrowed, count != lastChangeCount else { return }
        if pasteboard.name == .general, count == Pasteboard.restoredChangeCount || count == Pasteboard.ownChangeCount {
            lastChangeCount = count
            return
        }
        // Leave this change pending while access is blocked. The first authorized poll
        // can read the current item even if the user hasn't copied anything else yet.
        guard access != .ask, access != .alwaysDeny else {
            blockedChangeCount = count
            pollSummary.pausedForPermission += 1
            return
        }
        let sample = ClipboardPasteboardReader.sample(from: pasteboard)
        if preferences.ignoresSensitiveContent && ClipboardDetector.isSensitive(sample) {
            lastChangeCount = count
            pollSummary.skippedSensitive += 1
            return
        }
        let capture = ClipboardDetector.capture(from: sample, ignoresSensitiveContent: preferences.ignoresSensitiveContent)
        if capture == nil, access == .default, [.alwaysDeny, .ask].contains(pasteboard.accessBehavior) {
            blockedChangeCount = count
            pollSummary.pausedForPermission += 1
            return
        }
        lastChangeCount = count
        guard let capture else { return }
        // The foreground app may have changed while we waited for permission.
        let sourceApp = blockedChangeCount == count ? nil : NSWorkspace.shared.frontmostApplication?.localizedName
        blockedChangeCount = nil
        guard let id = record(capture, sourceApp: sourceApp) else { return }
        pollSummary.recorded += 1
        guard capture.kind == .image else { return }
        let png = capture.pngData
        let tiff = capture.tiffData
        Task { [weak self] in
            let payloads = await ImageVision.qrPayloads(png: png, tiff: tiff)
            self?.attachQRPayloads(payloads, to: id)
        }
    }

    private func makeEntry(_ capture: ClipboardCapture, date: Date, sourceApp: String?) -> ClipboardEntry? {
        let id = UUID()
        var imageFilename: String?
        var tiffFilename: String?
        if capture.kind == .image {
            if let png = capture.pngData {
                imageFilename = store(png, id: id, ext: "png")
            }
            if let tiff = capture.tiffData {
                tiffFilename = store(tiff, id: id, ext: "tiff")
            }
            if imageFilename == nil && tiffFilename == nil { return nil }
        }
        return ClipboardEntry(
            id: id,
            kind: capture.kind,
            text: capture.text,
            date: date,
            sourceApp: sourceApp,
            html: capture.kind == .text ? capture.html : nil,
            rtf: capture.kind == .text ? capture.rtf : nil,
            linkURLs: capture.kind == .link ? capture.linkURLs : [],
            linkTitle: capture.kind == .link ? capture.linkTitle : nil,
            filePaths: capture.kind == .file ? capture.filePaths : [],
            color: capture.kind == .color ? capture.color : nil,
            imageFilename: imageFilename,
            tiffFilename: tiffFilename,
            qrPayloads: capture.qrPayloads,
            dedupeKey: capture.dedupeKey
        )
    }

    private var blobsDirectory: URL {
        fileURL.deletingLastPathComponent().appending(path: Self.blobDirectoryName, directoryHint: .isDirectory)
    }

    private func store(_ data: Data, id: UUID, ext: String) -> String? {
        let name = "\(id.uuidString).\(ext)"
        do {
            try FileManager.default.createDirectory(at: blobsDirectory, withIntermediateDirectories: true)
            try data.write(to: blobsDirectory.appending(path: name), options: [.atomic, .completeFileProtection])
            return name
        } catch {
            pollSummary.blobFailures += 1
            RuntimeLog.record("clipboard.blob.write", .failed, error: error)
            return nil
        }
    }

    private static func isBlobName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && name != "." && name != ".."
    }

    private func blobData(named name: String?) -> Data? {
        guard let name, Self.isBlobName(name) else { return nil }
        return try? Data(contentsOf: blobsDirectory.appending(path: name))
    }

    private func deleteBlobs(of entry: ClipboardEntry) {
        for name in [entry.imageFilename, entry.tiffFilename] {
            guard let name, Self.isBlobName(name) else { continue }
            try? FileManager.default.removeItem(at: blobsDirectory.appending(path: name))
        }
    }

    /// Drops files left behind when a save landed and the process exited before the delete.
    private func sweepOrphanBlobs() {
        let referenced = Set(entries.flatMap { [$0.imageFilename, $0.tiffFilename].compactMap(\.self) })
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: blobsDirectory.path) else { return }
        for name in names where !referenced.contains(name) {
            try? FileManager.default.removeItem(at: blobsDirectory.appending(path: name))
        }
    }

    private func load() {
        do {
            let data = try Data(contentsOf: fileURL)
            let decoded = try JSONDecoder().decode([StoredClipboardEntry].self, from: data)
            entries = decoded.map { entry(from: $0) }
            sweepOrphanBlobs()
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return
        } catch {
            RuntimeLog.record("clipboard.history.load", .failed, error: error)
        }
    }

    private func save() {
        do { try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true) }
        catch { RuntimeLog.record("clipboard.directory", .failed, error: error) }
        do {
            let data = try JSONEncoder().encode(entries.map { StoredClipboardEntry($0) })
            try data.write(to: fileURL, options: [.atomic, .completeFileProtection])
        } catch {
            RuntimeLog.record("clipboard.history.save", .failed, error: error)
        }
    }

    private func entry(from stored: StoredClipboardEntry) -> ClipboardEntry {
        let kind = stored.kind ?? .text
        let text = stored.text
        return ClipboardEntry(
            id: stored.id,
            kind: kind,
            text: text,
            date: stored.date,
            sourceApp: stored.sourceApp,
            html: stored.html,
            rtf: stored.rtf,
            linkURLs: stored.linkURLs ?? [],
            linkTitle: stored.linkTitle,
            filePaths: stored.filePaths ?? [],
            color: stored.color,
            imageFilename: stored.imageFilename,
            tiffFilename: stored.tiffFilename,
            qrPayloads: stored.qrPayloads ?? [],
            dedupeKey: stored.dedupeKey ?? ClipboardIdentity.text(text)
        )
    }
}

/// On-disk shape. `kind` and the newer fields are optional so a history file written when ANY
/// only stored text still loads.
private nonisolated struct StoredClipboardEntry: Codable {
    var id: UUID
    var kind: ClipboardKind?
    var text: String
    var date: Date
    var sourceApp: String?
    var html: String?
    var rtf: Data?
    var linkURLs: [String]?
    var linkTitle: String?
    var filePaths: [String]?
    var color: ClipboardColorValue?
    var imageFilename: String?
    var tiffFilename: String?
    var qrPayloads: [String]?
    var dedupeKey: String?

    init(_ entry: ClipboardEntry) {
        id = entry.id
        kind = entry.kind
        text = entry.text
        date = entry.date
        sourceApp = entry.sourceApp
        html = entry.html
        rtf = entry.rtf
        linkURLs = entry.linkURLs
        linkTitle = entry.linkTitle
        filePaths = entry.filePaths
        color = entry.color
        imageFilename = entry.imageFilename
        tiffFilename = entry.tiffFilename
        qrPayloads = entry.qrPayloads
        dedupeKey = entry.dedupeKey
    }
}

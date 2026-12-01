import AppKit
import Observation

/// Polls the general pasteboard and keeps a persisted list of recent copies: text, images,
/// files, links, and colors. Image bytes live next to the JSON file.
@Observable
final class ClipboardHistory {
    private(set) var entries: [ClipboardEntry] = []

    static let blobDirectoryName = "blobs"

    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private let preferences: ClipboardPreferences
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var lastChangeCount = NSPasteboard.general.changeCount

    private static let pollInterval = Duration.milliseconds(500)

    init(fileURL: URL, preferences: ClipboardPreferences) {
        self.fileURL = fileURL
        self.preferences = preferences
        load()
        trimToLimit()
    }

    func startMonitoring() {
        guard pollTask == nil else { return }
        lastChangeCount = NSPasteboard.general.changeCount
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.pollInterval)
                self?.captureFrontmostChange()
            }
        }
    }

    func stopMonitoring() {
        pollTask?.cancel()
        pollTask = nil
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

    private func captureFrontmostChange() {
        let pasteboard = NSPasteboard.general
        guard !Pasteboard.isBorrowed, pasteboard.changeCount != lastChangeCount else { return }
        lastChangeCount = pasteboard.changeCount
        if lastChangeCount == Pasteboard.restoredChangeCount || lastChangeCount == Pasteboard.ownChangeCount {
            return
        }
        guard pasteboard.accessBehavior != .ask, pasteboard.accessBehavior != .alwaysDeny else { return }

        let sample = ClipboardPasteboardReader.sample(from: pasteboard)
        guard let capture = ClipboardDetector.capture(from: sample, ignoresSensitiveContent: preferences.ignoresSensitiveContent) else { return }
        let sourceApp = NSWorkspace.shared.frontmostApplication?.localizedName
        guard let id = record(capture, sourceApp: sourceApp), capture.kind == .image else { return }
        let png = capture.pngData
        let tiff = capture.tiffData
        Task { [weak self] in
            let payloads = await ClipboardVision.qrPayloads(png: png, tiff: tiff)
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
        guard let data = try? Data(contentsOf: fileURL),
              let stored = try? JSONDecoder().decode([StoredClipboardEntry].self, from: data)
        else { return }
        entries = stored.map { entry(from: $0) }
        sweepOrphanBlobs()
    }

    private func save() {
        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(entries.map { StoredClipboardEntry($0) }) else { return }
        try? data.write(to: fileURL, options: [.atomic, .completeFileProtection])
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

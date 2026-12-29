import AppKit
import Foundation
import Testing
@testable import ANY

@MainActor
struct ClipboardTests {
    @Test("Expanding a clipboard hit keeps the exact entry even after a newer match arrives")
    func expandClipboardHit() async throws {
        let services = makeIsolatedServices()
        let host = SpyExtensionHost()
        let ext = ClipboardExtension(storage: services.storage(for: "clipboard"))
        ext.activate(context: ExtensionContext(extensionID: "clipboard", services: services, host: host))
        defer { ext.deactivate() }
        let history = try #require(ext.history)
        history.stopMonitoring()
        let id = try #require(history.record(try captured(textSample("query original"))))
        let selection = TextSelection(text: "query", bounds: nil)
        let match = try #require(await services.capabilities.matchingSelectionTools(for: selection).first)
        let session = match.makeSession(SelectionContext(selection: selection, host: host))
        defer { session.end() }
        history.record(try captured(textSample("query newer")))
        guard case .list(let source) = session.expandedPage() else {
            Issue.record("Expected clipboard history")
            return
        }
        #expect(source.initialQuery == "query")
        #expect(source.initialSelectionID == id.uuidString)
        let results = await source.sections(for: SearchQuery(raw: source.initialQuery))
        #expect(results.first?.items.last?.id == id.uuidString)
    }

    @Test("Type detection prefers a file, then a color, then an image, then a link, then text")
    func typeDetection() throws {
        #expect(ClipboardColorValue(red: 0, green: 0, blue: 0, alpha: 1).hex == "#000000")
        #expect(ClipboardColorValue(red: 1, green: 0.5, blue: 0, alpha: 1).hex == "#FF8000")
        #expect(ClipboardColorValue(red: 1, green: 0, blue: 0, alpha: 0.5).hex == "#FF000080")
        #expect(ClipboardDetector.capture(from: ClipboardSample(items: []), ignoresSensitiveContent: true) == nil)
        #expect(ClipboardDetector.capture(from: textSample(" \n\t"), ignoresSensitiveContent: true) == nil)

        let rich = try captured(textSample("你好", html: "<p>你好</p>", rtf: Data([9])))
        #expect(rich.kind == .text && rich.text == "你好" && rich.html == "<p>你好</p>" && rich.rtf == Data([9]))

        let joined = try captured(ClipboardSample(items: [
            .init(types: [ClipboardTypes.plainText, ClipboardTypes.rtf], plainText: "甲", rtf: Data([1])),
            .init(types: [ClipboardTypes.plainText], plainText: "  "),
            .init(types: [ClipboardTypes.plainText], plainText: "乙"),
        ]))
        #expect(joined.kind == .text && joined.text == "甲\n乙" && joined.rtf == nil)

        let typedURL = try captured(textSample("https://example.com/a"))
        #expect(typedURL.kind == .text && typedURL.linkURLs.isEmpty)

        let link = try captured(linkSample("https://example.com/a", title: "例子"))
        #expect(link.kind == .link)
        #expect(link.linkURLs == ["https://example.com/a"] && link.linkTitle == "例子" && link.text == "https://example.com/a")
        #expect(link.dedupeKey != typedURL.dedupeKey)
        let mail = try captured(linkSample("mailto:a@example.com"))
        #expect(mail.kind == .link && mail.linkURLs == ["mailto:a@example.com"])

        let png = Data([1, 2, 3])
        let image = try captured(imageSample(png: png, text: "https://example.com/a.png", url: "https://example.com/a.png"))
        #expect(image.kind == .image && image.text == "https://example.com/a.png" && image.pngData == png && image.linkURLs.isEmpty)

        let officePreview = try captured(ClipboardSample(items: [
            .init(
                types: [ClipboardTypes.plainText, ClipboardTypes.rtf, ClipboardTypes.html, ClipboardTypes.png],
                plainText: "正文",
                html: "<p>正文</p>",
                rtf: Data([7]),
                pngData: png
            ),
        ]))
        #expect(officePreview.kind == .text)
        #expect(officePreview.text == "正文" && officePreview.rtf == Data([7]) && officePreview.html == "<p>正文</p>")
        #expect(officePreview.pngData == nil)

        let splitPreview = try captured(ClipboardSample(items: [
            .init(types: [ClipboardTypes.plainText, ClipboardTypes.rtf], plainText: "幻灯片", rtf: Data([8])),
            .init(types: [ClipboardTypes.tiff], tiffData: Data([9])),
        ]))
        #expect(splitPreview.kind == .text && splitPreview.text == "幻灯片" && splitPreview.rtf == Data([8]))
        #expect(splitPreview.tiffData == nil && splitPreview.pngData == nil)

        let webImage = try captured(ClipboardSample(items: [
            .init(
                types: [ClipboardTypes.png, ClipboardTypes.html, ClipboardTypes.plainText],
                plainText: "alt",
                html: "<img src=\"a.png\">",
                pngData: png
            ),
        ]))
        #expect(webImage.kind == .image && webImage.pngData == png && webImage.text == "alt")

        let emptyImage = try captured(ClipboardSample(items: [
            .init(types: [ClipboardTypes.png, ClipboardTypes.plainText], plainText: "只有字", pngData: Data()),
        ]))
        #expect(emptyImage.kind == .text && emptyImage.text == "只有字")

        let color = try captured(colorSample(ClipboardColorValue(red: 0, green: 1, blue: 0, alpha: 1), text: "green"))
        #expect(color.kind == .color && color.text == "#00FF00" && color.color?.hex == "#00FF00")

        let files = try captured(ClipboardSample(items: [
            .init(types: [ClipboardTypes.fileURL], filePaths: ["/tmp/a.txt"]),
            .init(
                types: [ClipboardTypes.fileURL, ClipboardTypes.png, ClipboardTypes.plainText],
                plainText: "hello",
                filePaths: ["/tmp/a.txt", "", "/tmp/b.txt"],
                pngData: png
            ),
        ]))
        #expect(files.kind == .file)
        #expect(files.filePaths == ["/tmp/a.txt", "/tmp/b.txt"])
        #expect(files.text == "/tmp/a.txt\n/tmp/b.txt" && files.pngData == nil)
    }

    @Test("Password-manager markers drop the copy until the filter is turned off")
    func sensitiveMarkers() {
        #expect(ClipboardTypes.ignored == Set([
            "org.nspasteboard.ConcealedType",
            "org.nspasteboard.TransientType",
            "org.nspasteboard.AutoGeneratedType",
            "com.agilebits.onepassword",
        ]))
        for marker in ClipboardTypes.ignored {
            let marked = ClipboardSample(
                types: [marker],
                items: [.init(types: [ClipboardTypes.plainText, marker], plainText: "secret")]
            )
            #expect(ClipboardDetector.capture(from: marked, ignoresSensitiveContent: true) == nil)
            let kept = ClipboardDetector.capture(from: marked, ignoresSensitiveContent: false)
            #expect(kept?.kind == .text && kept?.text == "secret")
        }
    }

    @Test("Granting clipboard access consumes a pending change once in the same monitor")
    func grantDuringMonitoring() throws {
        let fixture = try ClipboardFixture(limit: 10)
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            fixture.cleanup()
        }
        board.setString("pending copy", forType: .string)
        let history = fixture.history
        history.captureChange(from: board, access: .alwaysDeny)
        history.captureChange(from: board, access: .ask)
        #expect(history.entries.isEmpty)
        history.captureChange(from: board, access: .alwaysAllow)
        let entry = try #require(history.entries.first)
        #expect(entry.text == "pending copy")
        #expect(entry.sourceApp == nil)
        history.captureChange(from: board, access: .alwaysAllow)
        #expect(history.entries.map(\.id) == [entry.id])
    }

    @Test("Newest copies stay first, a repeat moves forward, and the limit drops the oldest")
    func ordering() throws {
        let fixture = try ClipboardFixture(limit: 10)
        defer { fixture.cleanup() }
        let history = fixture.history

        let first = try captured(textSample("甲"))
        let second = try captured(textSample("乙"))
        history.record(first, date: Date(timeIntervalSince1970: 500), sourceApp: "早")
        history.record(second, date: Date(timeIntervalSince1970: 100), sourceApp: "晚")
        #expect(history.entries.map(\.sourceApp) == ["晚", "早"] as [String?])

        let link = try captured(linkSample("https://example.com/甲"))
        let sameCharacters = try captured(textSample("https://example.com/甲"))
        history.record(link, sourceApp: "链接")
        history.record(sameCharacters, sourceApp: "文本")
        history.record(first, sourceApp: "再次")
        #expect(history.entries.map(\.sourceApp) == ["再次", "文本", "链接", "晚"] as [String?])
        #expect(history.entries.map(\.text).filter { $0 == "甲" }.count == 1)
        #expect(history.entries.map(\.kind) == [.text, .text, .link, .text])

        let rich = try captured(textSample("富", html: "<b>富</b>", rtf: Data([1, 2, 3])))
        let color = try captured(colorSample(ClipboardColorValue(red: 1, green: 0.5, blue: 0, alpha: 1)))
        let files = try captured(fileSample(["/tmp/a.txt", "/tmp/a.txt", "/tmp/b.txt"], plainText: "hello"))
        history.record(rich)
        history.record(color)
        history.record(files)

        let reloaded = fixture.reload()
        #expect(reloaded.entries.prefix(3).map(\.kind) == [.file, .color, .text])
        #expect(reloaded.entries[0].filePaths == ["/tmp/a.txt", "/tmp/b.txt"])
        #expect(reloaded.entries[0].text == "/tmp/a.txt\n/tmp/b.txt")
        #expect(reloaded.entries[1].text == "#FF8000")
        let richEntry = try #require(reloaded.entries.first { $0.text == "富" })
        #expect(richEntry.rtf == Data([1, 2, 3]) && richEntry.html == "<b>富</b>")

        fixture.preferences.historyLimit = 2
        reloaded.trimToLimit()
        #expect(reloaded.entries.map(\.kind) == [.file, .color])
    }

    @Test("The same image moves to the front, and trimming deletes the oldest image file")
    func imageOrdering() throws {
        let fixture = try ClipboardFixture(limit: 2)
        defer { fixture.cleanup() }
        let history = fixture.history
        let pngA = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x01])
        let pngB = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x02])
        let tiff = Data([0x49, 0x49, 0x2A, 0x00, 0x08])

        history.record(try captured(imageSample(png: pngA, text: "第一张")))
        history.record(try captured(imageSample(png: pngB)))
        history.record(try captured(imageSample(png: pngA, text: "又复制")))
        #expect(history.entries.map(\.text) == ["又复制", ""])
        #expect(history.imageBytes(for: history.entries[0]).png == pngA)
        #expect(history.imageBytes(for: history.entries[1]).png == pngB)
        #expect(fixture.blobCount() == 2)

        history.record(try captured(textSample("又复制")), sourceApp: "文本")
        #expect(history.entries.count == 2)
        #expect(history.entries.map(\.kind) == [.text, .image])
        #expect(history.entries[1].text == "又复制")

        history.record(try captured(imageSample(tiff: tiff)))
        #expect(history.entries.map(\.kind) == [.image, .text])
        #expect(history.imageBytes(for: history.entries[0]).tiff == tiff)
        #expect(history.imageBytes(for: history.entries[0]).png == nil)
        #expect(fixture.blobCount() == 1)

        let reloaded = fixture.reload()
        #expect(reloaded.entries.map(\.dedupeKey) == history.entries.map(\.dedupeKey))
        #expect(reloaded.imageBytes(for: reloaded.entries[0]).tiff == tiff)
    }

    @Test("A history file from the text-only version stays text and still dedupes")
    func legacyHistory() throws {
        let fixture = try ClipboardFixture(limit: 10)
        defer { fixture.cleanup() }
        let newer = LegacyClipboardEntry(id: UUID(), text: "新", date: Date(timeIntervalSince1970: 20), sourceApp: "Safari")
        let older = LegacyClipboardEntry(id: UUID(), text: "旧", date: Date(timeIntervalSince1970: 10), sourceApp: "备忘录")
        try JSONEncoder().encode([newer, older]).write(to: fixture.fileURL)
        let loaded = fixture.reload()
        #expect(loaded.entries.map(\.kind) == [.text, .text])
        #expect(loaded.entries.map(\.text) == ["新", "旧"])
        #expect(loaded.entries.map(\.sourceApp) == ["Safari", "备忘录"] as [String?])

        loaded.record(try captured(textSample("旧")), sourceApp: "再次")
        #expect(loaded.entries.map(\.text) == ["旧", "新"])
        #expect(loaded.entries.map(\.sourceApp) == ["再次", "Safari"] as [String?])
    }

    @Test("Reading a pasteboard distinguishes text, links, files, colors, and images")
    func pasteboardReader() throws {
        #expect(NSPasteboard.PasteboardType.string.rawValue == ClipboardTypes.plainText)
        #expect(NSPasteboard.PasteboardType.rtf.rawValue == ClipboardTypes.rtf)
        #expect(NSPasteboard.PasteboardType.html.rawValue == ClipboardTypes.html)
        #expect(NSPasteboard.PasteboardType.URL.rawValue == ClipboardTypes.url)
        #expect(NSPasteboard.PasteboardType.fileURL.rawValue == ClipboardTypes.fileURL)
        #expect(NSPasteboard.PasteboardType.png.rawValue == ClipboardTypes.png)
        #expect(NSPasteboard.PasteboardType.tiff.rawValue == ClipboardTypes.tiff)
        #expect(NSPasteboard.PasteboardType.color.rawValue == ClipboardTypes.color)

        let pasteboard = NSPasteboard(name: NSPasteboard.Name("any.clipboard.test.\(UUID().uuidString)"))
        defer { pasteboard.clearContents() }

        pasteboard.clearContents()
        pasteboard.setString("https://example.com/path", forType: .string)
        let typed = try read(pasteboard)
        #expect(typed.kind == .text && typed.text == "https://example.com/path" && typed.linkURLs.isEmpty)

        pasteboard.clearContents()
        let url = URL(string: "https://example.com/path")!
        #expect(pasteboard.writeObjects([url as NSURL]))
        let link = try read(pasteboard)
        #expect(link.kind == .link && link.linkURLs == [url.absoluteString])

        let directory = FileManager.default.temporaryDirectory
        let fileA = directory.appending(path: "any-clip-\(UUID().uuidString)-a.txt")
        let fileB = directory.appending(path: "any-clip-\(UUID().uuidString)-b.txt")
        try Data("a".utf8).write(to: fileA)
        try Data("b".utf8).write(to: fileB)
        defer {
            try? FileManager.default.removeItem(at: fileA)
            try? FileManager.default.removeItem(at: fileB)
        }
        pasteboard.clearContents()
        #expect(pasteboard.writeObjects([fileA as NSURL, fileB as NSURL]))
        let files = try read(pasteboard)
        #expect(files.kind == .file)
        #expect(files.filePaths.map { URL(fileURLWithPath: $0).lastPathComponent } == [fileA.lastPathComponent, fileB.lastPathComponent])

        pasteboard.clearContents()
        let green = NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
        #expect(pasteboard.writeObjects([green]))
        let color = try read(pasteboard)
        #expect(color.kind == .color && color.text == "#00FF00")

        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 1,
            pixelsHigh: 1,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 4,
            bitsPerPixel: 32
        ))
        rep.setColor(NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1), atX: 0, y: 0)
        let tiff = try #require(rep.representation(using: .tiff, properties: [:]))
        let imageItem = NSPasteboardItem()
        imageItem.setData(tiff, forType: .tiff)
        imageItem.setString("caption", forType: .string)
        pasteboard.clearContents()
        #expect(pasteboard.writeObjects([imageItem]))
        let image = try read(pasteboard)
        #expect(image.kind == .image && image.text == "caption")
        #expect(image.tiffData?.isEmpty == false)
        #expect(image.pngData?.isEmpty == false)

        let previewItem = NSPasteboardItem()
        previewItem.setData(tiff, forType: .tiff)
        previewItem.setString("正文", forType: .string)
        let attributedPreview = NSAttributedString(string: "正文")
        let previewRange = NSRange(location: 0, length: attributedPreview.length)
        let previewRTF = try #require(attributedPreview.rtf(from: previewRange, documentAttributes: [:]))
        previewItem.setData(previewRTF, forType: .rtf)
        pasteboard.clearContents()
        #expect(pasteboard.writeObjects([previewItem]))
        let preview = try read(pasteboard)
        #expect(preview.kind == .text && preview.text == "正文" && preview.rtf != nil)
        #expect(preview.pngData == nil && preview.tiffData == nil)

        let attributed = NSAttributedString(string: "富文本")
        let range = NSRange(location: 0, length: attributed.length)
        let rtf = try #require(attributed.rtf(from: range, documentAttributes: [:]))
        let richItem = NSPasteboardItem()
        richItem.setData(rtf, forType: .rtf)
        pasteboard.clearContents()
        #expect(pasteboard.writeObjects([richItem]))
        let rich = try read(pasteboard)
        #expect(rich.kind == .text && rich.text == "富文本" && rich.rtf != nil)

        let secret = NSPasteboardItem()
        secret.setString("secret", forType: .string)
        secret.setData(Data([1]), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        pasteboard.clearContents()
        #expect(pasteboard.writeObjects([secret]))
        let concealed = ClipboardPasteboardReader.sample(from: pasteboard)
        #expect(ClipboardDetector.capture(from: concealed, ignoresSensitiveContent: true) == nil)
        #expect(ClipboardDetector.capture(from: concealed, ignoresSensitiveContent: false)?.text == "secret")
    }

    @Test("A failed color write leaves the pasteboard as it was")
    func failedColorWriteRestoresPasteboard() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("any.clipboard.test.\(UUID().uuidString)"))
        defer { pasteboard.clearContents() }
        pasteboard.clearContents()
        pasteboard.setString("keep", forType: .string)
        let marked = Pasteboard.ownChangeCount

        let missing = colorEntry(nil)
        #expect(ClipboardPasteboardWriter.writeOriginal(missing, images: ClipboardImageBytes(), pasteboard: pasteboard) == false)
        #expect(pasteboard.string(forType: .string) == "keep")

        let entry = colorEntry(ClipboardColorValue(red: 0, green: 1, blue: 0, alpha: 1))
        let wrote = ClipboardPasteboardWriter.writeOriginal(entry, images: ClipboardImageBytes(), pasteboard: pasteboard) { _, board in
            board.clearContents()
            return false
        }
        #expect(wrote == false)
        #expect(pasteboard.string(forType: .string) == "keep")
        #expect(Pasteboard.ownChangeCount == marked)
    }

    private func read(_ pasteboard: NSPasteboard) throws -> ClipboardCapture {
        try #require(ClipboardDetector.capture(
            from: ClipboardPasteboardReader.sample(from: pasteboard),
            ignoresSensitiveContent: true
        ))
    }
}

@MainActor
private struct ClipboardFixture {
    let directory: URL
    let preferences: ClipboardPreferences
    let history: ClipboardHistory

    var fileURL: URL { directory.appending(path: "history.json") }

    init(limit: Int) throws {
        let directory = FileManager.default.temporaryDirectory.appending(
            path: "any-clipboard-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let storage = ExtensionStorage(
            extensionID: "clipboard-\(UUID().uuidString)",
            defaults: makeIsolatedDefaults(),
            secretStore: InMemorySecretStore()
        )
        let preferences = ClipboardPreferences(storage: storage)
        preferences.historyLimit = limit
        self.directory = directory
        self.preferences = preferences
        self.history = ClipboardHistory(fileURL: directory.appending(path: "history.json"), preferences: preferences)
    }

    func reload() -> ClipboardHistory {
        ClipboardHistory(fileURL: fileURL, preferences: preferences)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: directory)
    }

    func blobCount() -> Int {
        let url = directory.appending(path: ClipboardHistory.blobDirectoryName)
        return (try? FileManager.default.contentsOfDirectory(atPath: url.path).count) ?? 0
    }
}

@MainActor
private func captured(_ sample: ClipboardSample) throws -> ClipboardCapture {
    try #require(ClipboardDetector.capture(from: sample, ignoresSensitiveContent: true))
}

private func textSample(_ text: String, html: String? = nil, rtf: Data? = nil) -> ClipboardSample {
    var types: Set<String> = [ClipboardTypes.plainText]
    if html != nil { types.insert(ClipboardTypes.html) }
    if rtf != nil { types.insert(ClipboardTypes.rtf) }
    return ClipboardSample(items: [.init(types: types, plainText: text, html: html, rtf: rtf)])
}

private func linkSample(_ url: String, title: String? = nil) -> ClipboardSample {
    ClipboardSample(items: [.init(
        types: [ClipboardTypes.url, ClipboardTypes.plainText],
        plainText: url,
        urlString: url,
        linkTitle: title
    )])
}

private func imageSample(png: Data? = nil, tiff: Data? = nil, text: String? = nil, url: String? = nil) -> ClipboardSample {
    var types: Set<String> = []
    if png != nil { types.insert(ClipboardTypes.png) }
    if tiff != nil { types.insert(ClipboardTypes.tiff) }
    if text != nil { types.insert(ClipboardTypes.plainText) }
    if url != nil { types.insert(ClipboardTypes.url) }
    return ClipboardSample(items: [.init(types: types, plainText: text, urlString: url, pngData: png, tiffData: tiff)])
}

private func colorEntry(_ color: ClipboardColorValue?) -> ClipboardEntry {
    ClipboardEntry(
        id: UUID(),
        kind: .color,
        text: color?.hex ?? "",
        date: .now,
        sourceApp: nil,
        html: nil,
        rtf: nil,
        linkURLs: [],
        linkTitle: nil,
        filePaths: [],
        color: color,
        imageFilename: nil,
        tiffFilename: nil,
        qrPayloads: [],
        dedupeKey: "color:\(color?.hex ?? "")"
    )
}

private func colorSample(_ color: ClipboardColorValue, text: String? = nil) -> ClipboardSample {
    var types: Set<String> = [ClipboardTypes.color]
    if text != nil { types.insert(ClipboardTypes.plainText) }
    return ClipboardSample(items: [.init(
        types: types,
        plainText: text,
        color: color
    )])
}

private func fileSample(_ paths: [String], plainText: String) -> ClipboardSample {
    ClipboardSample(items: [.init(
        types: [ClipboardTypes.fileURL, ClipboardTypes.plainText],
        plainText: plainText,
        filePaths: paths
    )])
}

private nonisolated struct LegacyClipboardEntry: Codable {
    let id: UUID
    let text: String
    let date: Date
    let sourceApp: String?
}

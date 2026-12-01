import AppKit

/// Reads the general pasteboard into the detector's snapshot.
enum ClipboardPasteboardReader {
    static func sample(from pasteboard: NSPasteboard) -> ClipboardSample {
        let rawItems = pasteboard.pasteboardItems ?? []
        var items = rawItems.map(read)
        let colorType = NSPasteboard.PasteboardType.color.rawValue
        if let index = items.firstIndex(where: { $0.color == nil && $0.types.contains(colorType) }),
           let color = NSColor(from: pasteboard).flatMap(ClipboardColorValue.init(nsColor:)) {
            items[index].color = color
        }

        var types = Set((pasteboard.types ?? []).map(\.rawValue))
        for item in items {
            types.formUnion(item.types)
        }
        return ClipboardSample(types: types, items: items)
    }

    private static func read(_ item: NSPasteboardItem) -> ClipboardSample.Item {
        let types = Set(item.types.map(\.rawValue))
        var sample = ClipboardSample.Item(types: types)
        sample.plainText = item.string(forType: .string)
        sample.html = string(item, type: .html)
        sample.rtf = nonempty(item.data(forType: .rtf))
        if sample.plainText == nil, let rtf = sample.rtf,
           let attributed = NSAttributedString(rtf: rtf, documentAttributes: nil) {
            let derived = attributed.string
            if !derived.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sample.plainText = derived
            }
        }

        sample.filePaths = filePaths(from: item)
        if item.types.contains(.URL), sample.filePaths.isEmpty,
           let url = url(from: item, type: .URL), !url.isFileURL {
            sample.urlString = url.absoluteString
            sample.linkTitle = item.string(forType: NSPasteboard.PasteboardType(ClipboardTypes.urlName))
        }

        let image = imageData(from: item)
        sample.pngData = image.png
        sample.tiffData = image.tiff
        if item.types.contains(.color) {
            sample.color = color(from: item)
        }
        return sample
    }

    private static func filePaths(from item: NSPasteboardItem) -> [String] {
        var paths: [String] = []
        if item.types.contains(.fileURL), let url = url(from: item, type: .fileURL), url.isFileURL {
            paths.append(url.standardizedFileURL.path)
        }
        if let data = item.data(forType: NSPasteboard.PasteboardType(ClipboardTypes.filenames)),
           let list = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String] {
            for path in list where !path.isEmpty {
                paths.append(URL(fileURLWithPath: path).standardizedFileURL.path)
            }
        }
        return unique(paths)
    }

    private static func url(from item: NSPasteboardItem, type: NSPasteboard.PasteboardType) -> URL? {
        if let string = item.string(forType: type)?.trimmingCharacters(in: .whitespacesAndNewlines),
           let url = URL(string: string) {
            return url
        }
        guard let data = item.data(forType: type) else { return nil }
        if let string = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           let url = URL(string: string) {
            return url
        }
        return URL(dataRepresentation: data, relativeTo: nil)
    }

    private static func imageData(from item: NSPasteboardItem) -> (png: Data?, tiff: Data?) {
        let png = nonempty(item.data(forType: .png))
        let tiff = nonempty(item.data(forType: .tiff))
        if png != nil {
            return (png, tiff)
        }
        guard let tiff else { return (nil, nil) }
        return (pngData(fromTIFF: tiff), tiff)
    }

    /// TIFF-only images still need a PNG for the row thumbnail and for apps that paste PNG.
    private static func pngData(fromTIFF tiff: Data) -> Data? {
        guard let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    private static func color(from item: NSPasteboardItem) -> ClipboardColorValue? {
        guard let data = item.data(forType: .color) else { return nil }
        let archived = (try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: data))
            ?? insecureColor(from: data)
        return archived.flatMap(ClipboardColorValue.init(nsColor:))
    }

    private static func insecureColor(from data: Data) -> NSColor? {
        guard let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        unarchiver.requiresSecureCoding = false
        return unarchiver.decodeObject(of: NSColor.self, forKey: NSKeyedArchiveRootObjectKey)
    }

    private static func string(_ item: NSPasteboardItem, type: NSPasteboard.PasteboardType) -> String? {
        if let string = item.string(forType: type) { return string }
        guard let data = item.data(forType: type) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func nonempty(_ data: Data?) -> Data? {
        guard let data, !data.isEmpty else { return nil }
        return data
    }

    private static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }
}

/// Writes a stored entry back to the general pasteboard, either in its original types or as text.
enum ClipboardPasteboardWriter {
    @discardableResult
    static func writeOriginal(_ entry: ClipboardEntry, images: ClipboardImageBytes) -> Bool {
        let pasteboard = NSPasteboard.general
        switch entry.kind {
        case .text:
            let item = NSPasteboardItem()
            if let rtf = entry.rtf { item.setData(rtf, forType: .rtf) }
            if let html = entry.html, !html.isEmpty { item.setString(html, forType: .html) }
            item.setString(entry.text, forType: .string)
            pasteboard.clearContents()
            return pasteboard.writeObjects([item])
        case .link:
            let items = entry.linkURLs.compactMap { raw -> NSPasteboardItem? in
                guard let url = URL(string: raw) else { return nil }
                let item = NSPasteboardItem()
                item.setString(url.absoluteString, forType: .URL)
                if entry.linkURLs.count == 1, let title = entry.linkTitle, !title.isEmpty {
                    item.setString(title, forType: NSPasteboard.PasteboardType(ClipboardTypes.urlName))
                }
                item.setString(url.absoluteString, forType: .string)
                return item
            }
            guard !items.isEmpty else { return false }
            pasteboard.clearContents()
            return pasteboard.writeObjects(items)
        case .file:
            let urls: [NSURL] = entry.filePaths.map { NSURL(fileURLWithPath: $0) }
            guard !urls.isEmpty else { return false }
            pasteboard.clearContents()
            return pasteboard.writeObjects(urls)
        case .color:
            guard let color = entry.color?.nsColor else { return false }
            pasteboard.clearContents()
            color.write(to: pasteboard)
            return true
        case .image:
            let item = NSPasteboardItem()
            if let png = images.png { item.setData(png, forType: .png) }
            if let tiff = images.tiff { item.setData(tiff, forType: .tiff) }
            guard !item.types.isEmpty else { return false }
            pasteboard.clearContents()
            return pasteboard.writeObjects([item])
        }
    }

    static func writePlainText(_ text: String) {
        Pasteboard.copy(text)
    }
}

extension ClipboardColorValue {
    init?(nsColor: NSColor) {
        guard let rgb = nsColor.usingColorSpace(.sRGB),
              rgb.redComponent.isFinite,
              rgb.greenComponent.isFinite,
              rgb.blueComponent.isFinite,
              rgb.alphaComponent.isFinite
        else { return nil }
        self.init(
            red: Double(rgb.redComponent),
            green: Double(rgb.greenComponent),
            blue: Double(rgb.blueComponent),
            alpha: Double(rgb.alphaComponent)
        )
    }

    var nsColor: NSColor {
        NSColor(srgbRed: CGFloat(red), green: CGFloat(green), blue: CGFloat(blue), alpha: CGFloat(alpha))
    }

    func swatch(side: CGFloat = 32) -> NSImage {
        let color = nsColor
        let image = NSImage(size: NSSize(width: side, height: side))
        image.lockFocus()
        color.setFill()
        NSBezierPath(
            roundedRect: NSRect(x: 0, y: 0, width: side, height: side),
            xRadius: side / 4,
            yRadius: side / 4
        ).fill()
        image.unlockFocus()
        return image
    }
}

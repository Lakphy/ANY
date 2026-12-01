import AppKit
import ImageIO
import SwiftUI

struct ItemIconView: View {
    let icon: ItemIcon
    let size: CGFloat

    var body: some View {
        switch icon {
        case .symbol(let name):
            let shape = RoundedRectangle(cornerRadius: Theme.Radius.tile(size), style: .continuous)
            Image(systemName: name)
                .font(.system(size: size * 0.48, weight: .medium))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(Color.primary.opacity(0.85))
                .frame(width: size, height: size)
                .background(.fill.secondary, in: shape)
                .overlay(shape.strokeBorder(.separator, lineWidth: 0.5))
        case .file(let path):
            FileItemIconView(path: path, size: size)
                .id(path)
        case .image(let image):
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        case .imageFile(let url):
            ImageFileIcon(url: url, size: size)
        case .emoji(let emoji):
            Text(emoji)
                .font(.system(size: size * 0.8))
                .frame(width: size, height: size)
        }
    }
}

private struct FileItemIconView: View {
    let path: String
    let size: CGFloat

    @State private var loadedIcon: NSImage?

    var body: some View {
        let icon = loadedIcon ?? IconCache.shared.cachedIcon(forFile: path)
        Group {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
            } else {
                Image(systemName: "app")
                    .font(.system(size: size * 0.68))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(width: size, height: size)
        .task {
            guard icon == nil, !Task.isCancelled else { return }
            let image = await IconCache.shared.loadIcon(forFile: path)
            if !Task.isCancelled { loadedIcon = image }
        }
    }
}

/// Draws a bitmap file at `size` points. Decoding happens off the main thread, and only for a
/// row that is actually shown, at about three times the point size rather than the original pixels.
private struct ImageFileIcon: View {
    let url: URL
    let size: CGFloat

    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "photo")
                    .font(.system(size: size * 0.48, weight: .medium))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(width: size, height: size)
        .task(id: url) {
            let maxPixelSize = Int((size * 3).rounded(.up))
            let loaded = await ImageFileThumbnail.load(url: url, maxPixelSize: maxPixelSize)
            if !Task.isCancelled { image = loaded }
        }
    }
}

/// Downsamples a bitmap file. Callers pass the pixel size they will display, so a 28pt row never
/// decodes and caches the original image.
enum ImageFileThumbnail {
    private static let cache = NSCache<NSString, NSImage>()
    private static let queue = DispatchQueue(label: "any.image-thumbnail", qos: .userInitiated)

    static func load(url: URL, maxPixelSize: Int) async -> NSImage? {
        let pixels = max(maxPixelSize, 1)
        let key = "\(url.path)#\(pixels)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let image: NSImage? = await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: downsampledImageFile(at: url, maxPixelSize: pixels))
            }
        }
        if let image { cache.setObject(image, forKey: key) }
        return image
    }
}

/// ImageIO thumbnail, off the main thread. `maxPixelSize` is the longest side the caller will draw.
private nonisolated func downsampledImageFile(at url: URL, maxPixelSize: Int) -> NSImage? {
    let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return nil }
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        kCGImageSourceShouldCacheImmediately: true,
    ]
    guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
    let size = NSSize(width: cgImage.width, height: cgImage.height)
    return NSImage(cgImage: cgImage, size: size)
}

private final class IconCache {
    static let shared = IconCache()

    private let cache = NSCache<NSString, NSImage>()
    private let lookupQueue = DispatchQueue(label: "any.file-icon-lookup", qos: .userInitiated)
    private var pending: [String: Task<NSImage, Never>] = [:]

    func cachedIcon(forFile path: String) -> NSImage? {
        cache.object(forKey: path as NSString)
    }

    func loadIcon(forFile path: String) async -> NSImage {
        if let cached = cachedIcon(forFile: path) { return cached }
        if let task = pending[path] { return await task.value }

        let task = Task {
            let image = await withCheckedContinuation { continuation in
                lookupQueue.async {
                    continuation.resume(returning: NSWorkspace.shared.icon(forFile: path))
                }
            }
            cache.setObject(image, forKey: path as NSString)
            pending[path] = nil
            return image
        }
        pending[path] = task
        return await task.value
    }
}

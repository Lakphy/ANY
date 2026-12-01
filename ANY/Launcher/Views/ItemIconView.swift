import AppKit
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

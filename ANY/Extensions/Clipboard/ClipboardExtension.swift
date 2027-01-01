import AppKit
import Observation
import SwiftUI

@Observable
final class ClipboardExtension: ANYExtension {
    let manifest = ExtensionManifest(
        id: "clipboard",
        title: "剪贴板历史",
        subtitle: "记录并搜索复制过的文本、图片、文件、链接和颜色",
        icon: .symbol("doc.on.clipboard.fill")
    )

    private(set) var history: ClipboardHistory?
    let preferences: ClipboardPreferences
    @ObservationIgnored private var readiness: (PermissionReadiness, UUID)?

    init(storage: ExtensionStorage = ExtensionStorage(extensionID: "clipboard")) {
        self.preferences = ClipboardPreferences(storage: storage)
    }

    func activate(context: ExtensionContext) {
        let history = ClipboardHistory(
            fileURL: context.storage.dataDirectory.appending(path: "history.json"),
            preferences: preferences
        )
        preferences.onLimitChange = { [weak history] in history?.trimToLimit() }
        self.history = history
        // Reading the pasteboard can show the system prompt, so only monitor once every
        // permission is granted and onboarding is finished.
        let permissions = context.services.permissionReadiness
        readiness = (permissions, permissions.observe { [weak history] ready in
            if ready { history?.startMonitoring() } else { history?.stopMonitoring() }
        })

        context.capabilities.register(command: CommandDescriptor(
            id: "history",
            title: "剪贴板历史",
            subtitle: "剪贴板",
            icon: manifest.icon,
            keywords: ["clipboard history", "paste", "图片", "文件", "链接", "颜色"],
            defaultAlias: "cb",
            actionTitle: "打开剪贴板历史",
            actionSymbol: "list.bullet.rectangle"
        ) { [weak history] invocation in
            guard let history else { return .keepOpen }
            return .push(.list(ClipboardHistoryDataSource(history: history, initialQuery: invocation.argument ?? "")))
        })

        context.capabilities.registerCardProvider(id: "hit", manifest: manifest, selectionScore: 0.2) { [weak self] query in
            guard let self, let history = self.history, let hit = self.bestMatch(for: query, in: history) else { return [] }
            return [self.hitItem(for: hit, query: query.text, history: history)]
        }
    }

    func deactivate() {
        if let (permissions, id) = readiness { permissions.removeObserver(id) }
        readiness = nil
        history?.stopMonitoring()
        history = nil
        preferences.onLimitChange = nil
    }

    private static let minimumQueryLength = 2

    /// The most recent entry whose text, path, link, color, or QR payload contains the query.
    private func bestMatch(for query: SearchQuery, in history: ClipboardHistory) -> ClipboardEntry? {
        guard query.text.count >= Self.minimumQueryLength else { return nil }
        return history.entries.first { $0.matches(query.text) }
    }

    private func hitItem(for entry: ClipboardEntry, query: String, history: ClipboardHistory) -> ResultItem {
        let openHistory: @MainActor () -> LauncherPage = {
            LauncherPage.list(ClipboardHistoryDataSource(history: history, initialQuery: query,
                                                       initialSelectionID: entry.id.uuidString))
        }
        var actions = clipboardPrimaryActions(for: entry, history: history)
        actions.append(ItemAction("在剪贴板历史中查看", systemImage: "list.bullet.rectangle") { _ in
            .push(openHistory())
        })
        return ResultItem(
            id: "hit",
            title: entry.kind == .text ? entry.text : entry.displayTitle,
            subtitle: entry.kind == .text ? "剪贴板" : "剪贴板 · \(entry.kind.displayName)",
            icon: clipboardIcon(for: entry, history: history),
            kind: .instant(score: 50),
            actions: actions,
            card: AnyView(ClipboardHitCard(
                entry: entry,
                query: query,
                imageURL: history.imageFileURL(for: entry)
            )),
            expandedPage: openHistory
        )
    }

    func makeSettingsView(context: SettingsContext) -> AnyView? {
        AnyView(ClipboardSettingsView(ext: self))
    }
}

private struct ClipboardSettingsView: View {
    let ext: ClipboardExtension

    var body: some View {
        @Bindable var preferences = ext.preferences

        Section("记录") {
            Picker("最多保留", selection: $preferences.historyLimit) {
                ForEach(ClipboardPreferences.limitOptions, id: \.self) { limit in
                    Text("\(limit) 条").tag(limit)
                }
            }
            Toggle("忽略密码等敏感内容", isOn: $preferences.ignoresSensitiveContent)
        }

        Section {
            LabeledContent("当前记录", value: "\(ext.history?.entries.count ?? 0) 条")
            HStack {
                Spacer()
                TwoStepButton("清空历史…", confirmTitle: "再次点击以清空") { ext.history?.removeAll() }
                    .disabled(ext.history?.entries.isEmpty ?? true)
            }
        } footer: {
            Text("文本、图片、链接、颜色和文件路径只保存在本机，不会上传。清空后无法恢复。")
                .foregroundStyle(.secondary)
        }
    }
}

final class ClipboardHistoryDataSource: ListDataSource {
    let title = "剪贴板历史"
    let icon = ItemIcon.symbol("doc.on.clipboard.fill")
    let searchPlaceholder = "搜索剪贴板历史…"
    let emptyText = "剪贴板历史为空"
    let initialQuery: String
    let initialSelectionID: String?

    private let history: ClipboardHistory
    private let dateFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter
    }()

    init(history: ClipboardHistory, initialQuery: String = "", initialSelectionID: String? = nil) {
        self.history = history
        self.initialQuery = initialQuery
        self.initialSelectionID = initialSelectionID
    }

    func sections(for query: SearchQuery) async -> [ResultSection] {
        let entries = query.isEmpty
            ? history.entries
            : history.entries.filter { $0.matches(query.text) }
        guard !entries.isEmpty else { return [] }
        return [ResultSection(id: "entries", title: "\(entries.count) 条记录", items: entries.map(makeItem))]
    }

    private func makeItem(for entry: ClipboardEntry) -> ResultItem {
        var actions = clipboardPrimaryActions(for: entry, history: history)
        actions.append(viewAction(for: entry))
        actions.append(deleteAction(for: entry))
        actions.append(clearAction())
        return ResultItem(
            id: entry.id.uuidString,
            title: entry.displayTitle,
            subtitle: subtitle(for: entry),
            icon: clipboardIcon(for: entry, history: history),
            accessory: dateFormatter.localizedString(for: entry.date, relativeTo: .now),
            actions: actions
        )
    }

    private func subtitle(for entry: ClipboardEntry) -> String? {
        guard entry.kind != .text else { return entry.sourceApp }
        if let source = entry.sourceApp {
            return "\(entry.kind.displayName) · \(source)"
        }
        return entry.kind.displayName
    }

    private func viewAction(for entry: ClipboardEntry) -> ItemAction {
        let title = entry.kind == .text ? "查看全文" : "查看"
        return ItemAction(title, systemImage: "eye", shortcut: .init(.character("y"), modifiers: [.command])) { [history] _ in
            .push(.detail(clipboardDetail(for: entry, history: history)))
        }
    }

    private func deleteAction(for entry: ClipboardEntry) -> ItemAction {
        ItemAction("删除此记录", systemImage: "trash", shortcut: .init(.character("x"), modifiers: [.control]), style: .destructive) { [history] _ in
            history.remove(entry.id)
            return .refresh
        }
    }

    private func clearAction() -> ItemAction {
        ItemAction(
            "清空全部记录",
            systemImage: "trash.slash",
            shortcut: .init(.character("x"), modifiers: [.control, .shift]),
            style: .destructive,
            confirmation: .init(title: "清空剪贴板历史？", message: "所有记录将被删除，此操作无法撤销。", confirmTitle: "清空")
        ) { [history] _ in
            history.removeAll()
            return .refresh
        }
    }
}

/// A clipboard entry matching the search, with the match emphasized.
private struct ClipboardHitCard: View {
    let entry: ClipboardEntry
    let query: String
    let imageURL: URL?

    private static let excerptLead = 60

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            CardHeader(symbol: "doc.on.clipboard", title: header) {
                Text(entry.date, format: .relative(presentation: .named))
            }

            if let imageURL {
                ClipboardScaledImage(url: imageURL, maxHeight: 120)
            } else if entry.kind == .color, let color = entry.color {
                RoundedRectangle(cornerRadius: Theme.Radius.tile(44), style: .continuous)
                    .fill(Color(nsColor: color.nsColor))
                    .frame(width: 44, height: 44)
                    .overlay {
                        RoundedRectangle(cornerRadius: Theme.Radius.tile(44), style: .continuous)
                            .strokeBorder(.separator, lineWidth: 0.5)
                    }
            }

            if !excerptSource.isEmpty {
                Text(highlightedExcerpt)
                    .font(Theme.Typography.body)
                    .lineLimit(5)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var header: String {
        let kind = entry.kind == .text ? "剪贴板" : "剪贴板 · \(entry.kind.displayName)"
        if let source = entry.sourceApp { return "\(kind) · \(source)" }
        return kind
    }

    private var excerptSource: String {
        entry.kind == .text ? entry.text : entry.searchableText
    }

    /// Starts shortly before the first match so it's visible even deep inside long text.
    private var highlightedExcerpt: AttributedString {
        var text = excerptSource.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]),
           text.distance(from: text.startIndex, to: first.lowerBound) > Self.excerptLead {
            let start = text.index(first.lowerBound, offsetBy: -Self.excerptLead)
            text = "…" + text[start...]
        }

        var attributed = AttributedString(text)
        attributed.foregroundColor = .secondary
        var searchRange = attributed.startIndex..<attributed.endIndex
        while let match = attributed[searchRange].range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) {
            attributed[match].foregroundColor = .primary
            attributed[match].font = Theme.Typography.bodySemibold
            searchRange = match.upperBound..<attributed.endIndex
        }
        return attributed
    }
}

@MainActor
private func clipboardIcon(for entry: ClipboardEntry, history: ClipboardHistory) -> ItemIcon {
    switch entry.kind {
    case .text:
        return .symbol("text.alignleft")
    case .link:
        return .symbol("link")
    case .file:
        if let path = entry.filePaths.first {
            return .file(path)
        }
        return .symbol("doc")
    case .color:
        if let color = entry.color {
            return .image(color.swatch())
        }
        return .symbol("circle.fill")
    case .image:
        if let url = history.imageFileURL(for: entry) {
            return .imageFile(url)
        }
        return .symbol(entry.qrPayloads.isEmpty ? "photo" : "qrcode")
    }
}

@MainActor
private func clipboardPrimaryActions(for entry: ClipboardEntry, history: ClipboardHistory) -> [ItemAction] {
    var actions = [
        pasteOriginalAction(for: entry, history: history),
        copyAction(for: entry, history: history),
    ]
    if let text = entry.plainText {
        actions.append(pastePlainAction(text))
    }
    if entry.kind == .link, let url = preferredLinkURL(in: entry.linkURLs) {
        actions.append(openLinkAction(url))
    }
    if entry.kind == .file, !entry.filePaths.isEmpty {
        actions.append(showFilesAction(entry.filePaths))
    }
    if entry.kind == .image {
        actions.append(recognizeTextAction(for: entry, history: history))
        if !entry.qrPayloads.isEmpty {
            actions.append(readQRAction(for: entry))
        }
    }
    return actions
}

@MainActor
private func pasteOriginalAction(for entry: ClipboardEntry, history: ClipboardHistory) -> ItemAction {
    ItemAction("粘贴到当前应用", systemImage: "doc.on.clipboard") { context in
        let images = history.imageBytes(for: entry)
        guard ClipboardPasteboardWriter.writeOriginal(entry, images: images) else {
            RuntimeLog.record("clipboard.paste", .failed, component: "clipboard",
                              tags: ["reason": "writeFailed", "kind": entry.kind.logTag])
            context.host.showToast("无法粘贴这项记录", style: .failure)
            return .keepOpen
        }
        return await finishPaste(context)
    }
}

@MainActor
private func pastePlainAction(_ text: String) -> ItemAction {
    ItemAction("以纯文本粘贴", systemImage: "textformat", shortcut: .init(.character("v"), modifiers: [.command, .shift])) { context in
        ClipboardPasteboardWriter.writePlainText(text)
        return await finishPaste(context)
    }
}

@MainActor
private func copyAction(for entry: ClipboardEntry, history: ClipboardHistory) -> ItemAction {
    ItemAction("复制到剪贴板", systemImage: "doc.on.doc", shortcut: .init(.character("c"), modifiers: [.command, .shift])) { context in
        if entry.kind == .text {
            Pasteboard.copy(entry.text)
            Pasteboard.noteOwnWrite()
        } else {
            let images = history.imageBytes(for: entry)
            guard ClipboardPasteboardWriter.writeOriginal(entry, images: images) else {
                RuntimeLog.record("clipboard.copy", .failed, component: "clipboard",
                                  tags: ["reason": "writeFailed", "kind": entry.kind.logTag])
                context.host.showToast("无法复制这项记录", style: .failure)
                return .keepOpen
            }
        }
        context.host.showToast("已复制到剪贴板")
        return .dismiss
    }
}

@MainActor
private func finishPaste(_ context: ActionContext) async -> ActionOutcome {
    context.host.hideLauncher()
    if Permissions.accessibilityGranted {
        await Pasteboard.simulatePaste()
    } else {
        RuntimeLog.record("clipboard.paste", .skipped, component: "clipboard", tags: ["reason": "noAccessibility"])
        context.host.showToast("已复制。授予辅助功能权限后可直接粘贴", style: .info)
    }
    return .dismiss
}

@MainActor
private func showFilesAction(_ paths: [String]) -> ItemAction {
    ItemAction("在访达中显示", systemImage: "folder", shortcut: .init(.character("o"), modifiers: [.command])) { _ in
        NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(fileURLWithPath: $0) })
        return .dismiss
    }
}

@MainActor
private func recognizeTextAction(for entry: ClipboardEntry, history: ClipboardHistory) -> ItemAction {
    ItemAction("提取文字", systemImage: "text.viewfinder", shortcut: .init(.character("t"), modifiers: [.command, .shift])) { context in
        let images = history.imageBytes(for: entry)
        switch await ImageVision.recognizeText(png: images.png, tiff: images.tiff) {
        case .unreadable:
            RuntimeLog.record("clipboard.ocr", .failed, component: "clipboard", tags: ["reason": "unreadable"])
            context.host.showToast("无法读取图片", style: .failure)
            return .keepOpen
        case .text(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                context.host.showToast("没有识别到文字", style: .info)
                return .keepOpen
            }
            return .push(.detail(extractedTextPage(trimmed)))
        }
    }
}

@MainActor
private func readQRAction(for entry: ClipboardEntry) -> ItemAction {
    ItemAction("读取二维码", systemImage: "qrcode", shortcut: .init(.character("r"), modifiers: [.command, .shift])) { _ in
        .push(.detail(qrPage(for: entry)))
    }
}

@MainActor
private func clipboardDetail(for entry: ClipboardEntry, history: ClipboardHistory) -> DetailPage {
    let title: String = switch entry.kind {
    case .text: "剪贴板内容"
    case .image: "图片"
    case .file: "文件"
    case .link: "链接"
    case .color: "颜色"
    }
    return DetailPage(
        title: title,
        icon: clipboardIcon(for: entry, history: history),
        actions: clipboardPrimaryActions(for: entry, history: history)
    ) {
        ClipboardDetailContent(entry: entry, history: history)
    }
}

private struct ClipboardDetailContent: View {
    let entry: ClipboardEntry
    let history: ClipboardHistory

    var body: some View {
        switch entry.kind {
        case .text:
            selectable(entry.text)
        case .link:
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                if let title = entry.linkTitle, !title.isEmpty {
                    Text(title)
                        .font(Theme.Typography.headline)
                }
                selectable(entry.linkURLs.joined(separator: "\n"))
            }
        case .file:
            selectable(entry.filePaths.joined(separator: "\n"))
        case .color:
            if let color = entry.color {
                VStack(alignment: .leading, spacing: Theme.Space.m) {
                    RoundedRectangle(cornerRadius: Theme.Radius.tile(72), style: .continuous)
                        .fill(Color(nsColor: color.nsColor))
                        .frame(width: 72, height: 72)
                        .overlay {
                            RoundedRectangle(cornerRadius: Theme.Radius.tile(72), style: .continuous)
                                .strokeBorder(.separator, lineWidth: 0.5)
                        }
                    Text(color.hex)
                        .font(Theme.Typography.title.monospaced())
                        .textSelection(.enabled)
                }
            }
        case .image:
            if let url = history.imageFileURL(for: entry) {
                ClipboardScaledImage(url: url, maxHeight: 240, fallback: "无法读取图片")
            } else {
                Text("无法读取图片")
                    .font(Theme.Typography.body)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func selectable(_ text: String) -> some View {
        Text(text)
            .font(Theme.Typography.callout.monospaced())
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Detail and search-card preview. Loaded off the main thread at the size on screen, not as the original bitmap.
private struct ClipboardScaledImage: View {
    let url: URL
    let maxHeight: CGFloat
    var fallback: String?

    @State private var image: NSImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: maxHeight, alignment: .leading)
            } else if failed, let fallback {
                Text(fallback)
                    .font(Theme.Typography.body)
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: url) {
            let maxPixelSize = Int((maxHeight * 3).rounded(.up))
            let loaded = await ImageFileThumbnail.load(url: url, maxPixelSize: maxPixelSize)
            if Task.isCancelled { return }
            image = loaded
            failed = loaded == nil
        }
    }
}

@MainActor
private func extractedTextPage(_ text: String) -> DetailPage {
    DetailPage(
        title: "提取的文字",
        icon: .symbol("text.viewfinder"),
        actions: [.paste(text), .copy(text, title: "复制到剪贴板")]
    ) {
        Text(text)
            .font(Theme.Typography.callout.monospaced())
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@MainActor
private func qrPage(for entry: ClipboardEntry) -> DetailPage {
    let payload = entry.qrPayloads.joined(separator: "\n")
    var actions: [ItemAction] = [.paste(payload), .copy(payload, title: "复制到剪贴板")]
    if let url = firstWebURL(in: entry.qrPayloads) {
        actions.append(.open(url, title: "打开链接"))
    }
    return DetailPage(title: "二维码", icon: .symbol("qrcode"), actions: actions) {
        Text(payload)
            .font(Theme.Typography.callout.monospaced())
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private func preferredLinkURL(in strings: [String]) -> URL? {
    if let web = firstWebURL(in: strings) { return web }
    for string in strings {
        guard let url = URL(string: string), let scheme = url.scheme, !scheme.isEmpty, !url.isFileURL else { continue }
        return url
    }
    return nil
}

private func firstWebURL(in payloads: [String]) -> URL? {
    for payload in payloads {
        guard let url = URL(string: payload), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { continue }
        return url
    }
    return nil
}

@MainActor
private func openLinkAction(_ url: URL) -> ItemAction {
    ItemAction("打开链接", systemImage: "arrow.up.forward.square", shortcut: .init(.character("o"), modifiers: [.command])) { _ in
        NSWorkspace.shared.open(url)
        return .dismiss
    }
}

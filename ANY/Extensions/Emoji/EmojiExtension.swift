import Observation
import SwiftUI

final class EmojiExtension: ANYExtension {
    let manifest = ExtensionManifest(
        id: "emoji",
        title: "表情与符号",
        subtitle: "按名称、分类和关键词搜索，选择肤色或固定",
        icon: .symbol("face.smiling")
    )

    let library: EmojiLibrary

    init(storage: ExtensionStorage = ExtensionStorage(extensionID: "emoji")) {
        library = EmojiLibrary(storage: storage)
    }

    func activate(context: ExtensionContext) {
        let library = library
        context.capabilities.register(selectionTool: SelectionTool(id: "glyph", manifest: manifest, score: 1) { query in
            let glyph = query.text
            guard glyph.count == 1, glyph.unicodeScalars.contains(where: { $0.properties.isEmoji }) else { return [] }
            let identity = EmojiText.identity(glyph)
            let catalog = await EmojiCatalog.shared.value
            guard let entry = catalog.entry(glyph) ?? catalog.entries.first(where: { $0.identity == identity }) else { return [] }
            var actions = [ItemAction.copy(glyph, title: "复制表情"), .copy(entry.name, title: "复制名称")]
            if entry.supportsSkinTone {
                actions.append(ItemAction("选择肤色", systemImage: "person") { _ in
                    .push(.list(EmojiSkinToneList(entry: entry)))
                })
            }
            return [ResultItem(id: entry.id, title: entry.name, subtitle: entry.englishName,
                               icon: .emoji(glyph), actions: actions, expandedPage: {
                .grid(EmojiGridDataSource(library: library, initialQuery: glyph))
            })]
        })
        context.capabilities.register(command: CommandDescriptor(
            id: "search",
            title: manifest.title,
            subtitle: manifest.subtitle,
            icon: manifest.icon,
            keywords: ["emoji", "symbols", "表情", "符号"],
            defaultAlias: "em",
            argument: CommandArgument(placeholder: "名称、分类或关键词"),
            actionTitle: "搜索表情",
            actionSymbol: "face.smiling"
        ) { invocation in
            .push(.grid(EmojiGridDataSource(library: library, initialQuery: invocation.argument ?? "")))
        })
    }

    func makeSettingsView(context: SettingsContext) -> AnyView? {
        AnyView(EmojiSettingsView(library: library))
    }
}

private struct EmojiSettingsView: View {
    let library: EmojiLibrary

    var body: some View {
        @Bindable var library = library

        Section {
            Picker("默认肤色", selection: $library.skinTone) {
                ForEach(EmojiSkinTone.allCases) { tone in
                    Text(tone.title).tag(tone)
                }
            }
        } footer: {
            Text("支持肤色的表情会按这里的选择显示、复制和粘贴。为某一次粘贴另选肤色不会改变这个默认值。")
                .foregroundStyle(.secondary)
        }
    }
}

final class EmojiGridDataSource: GridDataSource {
    let title = "表情与符号"
    let icon = ItemIcon.symbol("face.smiling")
    let searchPlaceholder = "搜索名称、分类或关键词…"
    let columns = 8
    let initialQuery: String

    private let library: EmojiLibrary
    var categoryID = EmojiCategory.allID

    init(library: EmojiLibrary, initialQuery: String = "") {
        self.library = library
        self.initialQuery = initialQuery
    }

    func sections(for query: SearchQuery) async -> [ResultSection] {
        let index = await EmojiCatalog.shared.value
        let category = EmojiCategory(rawValue: categoryID)
        let result = index.search(
            query: query.text,
            category: category,
            pinnedIDs: library.pinned,
            customKeywords: library.keywordsByEmoji
        )
        // An unmatched query stays empty. ANY does not ask a model to suggest an emoji.
        guard !result.isEmpty else { return [] }

        var sections: [ResultSection] = []
        if !result.pinned.isEmpty {
            sections.append(ResultSection(id: "pinned", title: "已固定", items: result.pinned.map { makeItem(for: $0, query: query.text) }))
        }
        if !result.matches.isEmpty {
            sections.append(ResultSection(
                id: "matches",
                title: query.isEmpty ? category?.title : nil,
                items: result.matches.map { makeItem(for: $0, query: query.text) }
            ))
        }
        return sections
    }

    func toolbar(query: String, reload: @escaping () -> Void) -> AnyView? {
        AnyView(
            Picker("分类", selection: Binding(get: { self.categoryID }, set: { value in
                self.categoryID = value
                reload()
            })) {
                Text("全部").tag(EmojiCategory.allID)
                ForEach(EmojiCategory.allCases) { category in
                    Text(category.title).tag(category.rawValue)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
        )
    }

    private func makeItem(for entry: EmojiEntry, query: String) -> ResultItem {
        // An explicit glyph, including its skin tone, takes precedence over the grid default.
        let glyph = query.count == 1 && EmojiText.identity(query) == entry.identity
            ? query : entry.glyph(for: library.skinTone)
        let pinned = library.isPinned(entry.emoji)
        var actions = [
            ItemAction.paste(glyph),
            ItemAction.copy(glyph, title: "复制", shortcut: nil),
        ]
        if entry.supportsSkinTone {
            actions.append(ItemAction(
                "选择肤色",
                systemImage: "person",
                shortcut: .init(.character("v"), modifiers: [.command, .option])
            ) { _ in
                .push(.list(EmojiSkinToneList(entry: entry)))
            })
        }
        actions.append(ItemAction(
            pinned ? "取消固定" : "固定",
            systemImage: pinned ? "pin.slash" : "pin",
            shortcut: .init(.character("."), modifiers: [.command])
        ) { [library] _ in
            library.togglePin(entry.emoji)
            return .refresh
        })
        actions.append(ItemAction(
            "编辑关键词",
            systemImage: "tag",
            shortcut: .init(.character("e"), modifiers: [.command])
        ) { [library] _ in
            .push(.form(EmojiKeywordForm(entry: entry, library: library)))
        })
        return ResultItem(
            id: entry.emoji,
            title: entry.name,
            subtitle: entry.englishName,
            icon: .emoji(glyph),
            actions: actions
        )
    }
}

/// One-off tone choice. Picking a row pastes or copies that glyph and does not change the default tone.
final class EmojiSkinToneList: ListDataSource {
    let title = "选择肤色"
    let icon = ItemIcon.symbol("person")
    let searchPlaceholder = "肤色"
    let showsDetail = false

    private let entry: EmojiEntry

    init(entry: EmojiEntry) {
        self.entry = entry
    }

    func sections(for query: SearchQuery) async -> [ResultSection] {
        let folded = EmojiText.fold(query.text)
        let items = EmojiSkinTone.allCases.filter { tone in
            tone == .standard || entry.glyph(for: tone) != entry.emoji
        }.filter { tone in
            folded.isEmpty || EmojiText.fold(tone.title).contains(folded)
        }.map { tone in
            let glyph = entry.glyph(for: tone)
            return ResultItem(
                id: "tone-\(tone.rawValue)",
                title: tone.title,
                subtitle: entry.name,
                icon: .emoji(glyph),
                actions: [
                    .paste(glyph),
                    .copy(glyph, title: "复制", shortcut: nil),
                ]
            )
        }
        guard !items.isEmpty else { return [] }
        return [ResultSection(id: "tones", title: nil, items: items)]
    }
}

@Observable
final class EmojiKeywordForm: FormDataSource {
    let title = "自定义关键词"
    let icon = ItemIcon.symbol("tag")
    let submitTitle = "保存"

    private let entry: EmojiEntry
    private let library: EmojiLibrary
    var text: String

    init(entry: EmojiEntry, library: EmojiLibrary) {
        self.entry = entry
        self.library = library
        text = library.keywords(for: entry.emoji).joined(separator: " ")
    }

    func makeContent() -> AnyView {
        AnyView(EmojiKeywordFormBody(entry: entry, form: self))
    }

    func submit(context: ActionContext) async -> ActionOutcome {
        library.setKeywords(text, for: entry.emoji)
        return .pop
    }
}

private struct EmojiKeywordFormBody: View {
    let entry: EmojiEntry
    @Bindable var form: EmojiKeywordForm

    var body: some View {
        Section {
            TextField("关键词", text: $form.text, prompt: Text("空格或逗号分隔"), axis: .vertical)
                .lineLimit(2...4)
        } header: {
            Text("\(entry.emoji)  \(entry.name)")
        } footer: {
            Text("保存后，这些词和名称、分类一样能搜到这个表情。")
                .foregroundStyle(.secondary)
        }
    }
}

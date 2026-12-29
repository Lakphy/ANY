import Testing
@testable import ANY

@MainActor
struct EmojiTests {
    @Test("The catalog loads names, categories, keywords, and the keycap hash row")
    func catalogLoads() async throws {
        let index = await EmojiCatalog.shared.value
        #expect(index.entries.count > 1900)
        #expect(Set(index.entries.map(\.emoji)).count == index.entries.count)
        #expect(Set(index.entries.map(\.category)) == Set(EmojiCategory.allCases))

        let grin = try #require(index.entry("😀"))
        #expect(grin.name == "嘿嘿")
        #expect(grin.englishName == "grinning face")
        #expect(grin.category == .smileys)
        #expect(grin.keywords.contains("笑脸"))
        #expect(!grin.supportsSkinTone)

        let hash = try #require(index.entry("#️⃣"))
        #expect(hash.name == "按键: #")
        #expect(hash.category == .symbols)
    }

    @Test("Search matches the Chinese name, the English name, the category, and keywords")
    func searchByNameCategoryAndKeyword() async {
        let index = await EmojiCatalog.shared.value

        #expect(index.search(query: " 嘿嘿 ").matches.first?.emoji == "😀")
        #expect(index.search(query: "grinning face").matches.first?.emoji == "😀")
        #expect(index.search(query: "笑脸").matches.first?.emoji == "😀")
        #expect(index.search(query: "👍🏻").matches.first?.emoji == "👍")

        let flags = index.search(query: "旗帜")
        #expect(flags.matches.count == EmojiIndex.matchLimit)
        #expect(flags.matches.allSatisfy { $0.category == .flags })
        #expect(index.search(query: "flags").matches.allSatisfy { $0.category == .flags })
        #expect(index.search(query: "中国").matches.first?.emoji == "🇨🇳")

        let filtered = index.search(query: "中国", category: .food)
        #expect(!filtered.matches.contains { $0.emoji == "🇨🇳" })
        let browsed = index.search(query: "", category: .flags)
        #expect(browsed.matches.allSatisfy { $0.category == .flags })
        #expect(browsed.matches.contains { $0.emoji == "🇺🇸" })

        let custom = index.search(query: "zzzygong", customKeywords: ["👍": ["zzzygong"]])
        #expect(custom.matches.map(\.emoji) == ["👍"])
        #expect(index.search(query: "thumbs up").matches.first?.emoji == "👍")
        #expect(index.search(query: "虎鲸").matches.first?.englishName == "orca")
    }

    @Test("A country or region name ranks that flag first")
    func countryNamesRankTheirFlagFirst() async {
        let index = await EmojiCatalog.shared.value
        let flags = index.entries.filter { $0.name.hasPrefix("旗:") }
        #expect(flags.count > 200)
        for flag in flags {
            let place = flag.name.dropFirst("旗:".count).trimmingCharacters(in: .whitespaces)
            guard !place.isEmpty else { continue }
            let first = index.search(query: String(place)).matches.first
            #expect(first?.emoji == flag.emoji, "\(place) should rank \(flag.emoji) first")
        }
        #expect(index.search(query: "中国").matches.first?.emoji == "🇨🇳")
        #expect(index.search(query: "日本").matches.first?.emoji == "🇯🇵")
        #expect(index.search(query: "美国").matches.first?.emoji == "🇺🇸")
        #expect(index.search(query: "印度").matches.first?.emoji == "🇮🇳")
        #expect(index.search(query: "墨西哥").matches.first?.emoji == "🇲🇽")
        #expect(index.search(query: "澳大利亚").matches.first?.emoji == "🇦🇺")
        #expect(index.search(query: "法国").matches.first?.emoji == "🇫🇷")
    }

    @Test("Category words match in full, and a search stays inside the result cap")
    func categoryMatchIsExactAndCapped() async {
        let index = await EmojiCatalog.shared.value
        for query in ["与", "物", "人", "笑", "em", "bo", "fo", "dr"] {
            let count = index.search(query: query).matches.count
            #expect(count <= EmojiIndex.matchLimit)
        }
        #expect(index.search(query: "与").matches.count < 20)
        #expect(!index.search(query: "与").matches.contains { $0.emoji == "😀" })
        #expect(!index.search(query: "em").matches.contains { $0.emoji == "😀" })
        #expect(!index.search(query: "人").matches.contains { $0.emoji == "👍" })
        #expect(!index.search(query: "物").matches.contains { $0.emoji == "👍" })
        #expect(!index.search(query: "bo").matches.contains { $0.emoji == "👍" })
        #expect(!index.search(query: "fo").matches.contains { $0.emoji == "🍇" })
        #expect(!index.search(query: "dr").matches.contains { $0.emoji == "🍎" })
        #expect(!index.search(query: "笑").matches.contains { $0.emoji == "😍" })

        let smile = index.search(query: "笑脸")
        #expect(smile.matches.first?.emoji == "😀")
        #expect(smile.matches.count < 30)

        let emotion = index.search(query: "smileys & emotion")
        #expect(!emotion.matches.isEmpty)
        #expect(emotion.matches.allSatisfy { $0.category == .smileys })
        #expect(emotion.matches.count <= EmojiIndex.matchLimit)

        let browsed = index.search(query: "", category: .flags)
        #expect(browsed.matches.count > EmojiIndex.matchLimit)
    }

    @Test("Keycap symbols outrank a keyword that is the same character")
    func keycapSymbolsRankFirst() async {
        let index = await EmojiCatalog.shared.value
        #expect(index.search(query: "#").matches.first?.emoji == "#️⃣")
        #expect(index.search(query: "0").matches.first?.emoji == "0️⃣")
        #expect(index.search(query: "*").matches.first?.emoji == "*️⃣")
        #expect(index.search(query: "10").matches.first?.emoji == "🔟")
    }

    @Test("Skin tones use catalog sequences and do not change emoji that have none")
    func skinTones() async throws {
        let index = await EmojiCatalog.shared.value
        let up = try #require(index.entry("👍"))
        #expect(up.glyph(for: .standard) == "👍")
        #expect(up.glyph(for: .light) == "👍🏻")
        #expect(up.glyph(for: .mediumLight) == "👍🏼")
        #expect(up.glyph(for: .medium) == "👍🏽")
        #expect(up.glyph(for: .mediumDark) == "👍🏾")
        #expect(up.glyph(for: .dark) == "👍🏿")
        #expect(Set(EmojiSkinTone.allCases.map { up.glyph(for: $0) }).count == 6)

        let technologist = try #require(index.entry("👨‍💻"))
        #expect(technologist.glyph(for: .light) == "👨🏻‍💻")
        let holding = try #require(index.entry("🧑‍🤝‍🧑"))
        let medium = holding.glyph(for: .medium)
        #expect(medium.unicodeScalars.filter { $0.value == 0x1F3FD }.count == 2)
        #expect(!medium.unicodeScalars.contains { $0.value == 0x1F3FB })

        let grin = try #require(index.entry("😀"))
        #expect(grin.glyph(for: .dark) == "😀")
        let tones = EmojiSkinToneList(entry: grin)
        let toneItems = await tones.sections(for: SearchQuery(raw: "")).flatMap(\.items)
        #expect(toneItems.map(\.title) == [EmojiSkinTone.standard.title])

        let choices = await EmojiSkinToneList(entry: up).sections(for: SearchQuery(raw: "")).flatMap(\.items)
        #expect(choices.map(\.title) == EmojiSkinTone.allCases.map(\.title))
        #expect(choices.map { $0.actions.map(\.title) } == Array(repeating: ["粘贴到当前应用", "复制"], count: 6))
        if case .emoji(let glyph) = choices[1].icon {
            #expect(glyph == "👍🏻")
        } else {
            Issue.record("Expected the light skin tone glyph")
        }
    }

    @Test("Pins stay in pin order, custom keywords round-trip, and an unknown tone falls back")
    func pinningAndKeywords() {
        let storage = makeIsolatedServices().storage(for: "emoji")
        let library = EmojiLibrary(storage: storage)
        library.togglePin("😀")
        library.togglePin("👍")
        #expect(library.pinned == ["👍", "😀"])
        library.togglePin("👍")
        #expect(library.pinned == ["😀"])
        library.togglePin("😀")
        #expect(library.pinned.isEmpty)

        library.setKeywords("开工, 开工，大笑、  ", for: "😀")
        #expect(library.keywords(for: "😀") == ["开工", "大笑"])
        library.setKeywords("   ", for: "😀")
        #expect(library.keywords(for: "😀").isEmpty)

        library.skinTone = .dark
        let reopened = EmojiLibrary(storage: storage)
        #expect(reopened.pinned.isEmpty)
        #expect(reopened.skinTone == .dark)
        #expect(reopened.keywords(for: "😀").isEmpty)

        storage.set(99, forKey: "skinTone")
        #expect(EmojiLibrary(storage: storage).skinTone == .standard)
        #expect(EmojiKeywords.parse("a, a  b；b").count == 2)
    }

    @Test("The grid pins matches first, applies the default tone, and leaves a miss empty")
    func grid() async throws {
        let services = makeIsolatedServices()
        let library = EmojiLibrary(storage: services.storage(for: "emoji"))
        library.skinTone = .light
        library.togglePin("😀")
        library.togglePin("👍")
        library.setKeywords("zzzygong", for: "😀")

        let source = EmojiGridDataSource(library: library)
        let browsed = await source.sections(for: SearchQuery(raw: ""))
        #expect(browsed.map(\.id) == ["pinned", "matches"])
        #expect(browsed[0].items.map(\.id) == ["👍", "😀"])
        #expect(!browsed[1].items.map(\.id).contains("👍"))
        let pinnedThumb = try #require(browsed[0].items.first)
        #expect(pinnedThumb.title == "拇指向上")
        if case .emoji(let glyph) = pinnedThumb.icon {
            #expect(glyph == "👍🏻")
        } else {
            Issue.record("Expected the default skin tone on the grid")
        }
        #expect(pinnedThumb.actions.map(\.title) == ["粘贴到当前应用", "复制", "选择肤色", "取消固定", "编辑关键词"])
        let grin = try #require(browsed[0].items.last)
        #expect(!grin.actions.contains { $0.title == "选择肤色" })

        let host = SpyExtensionHost()
        let pin = try #require(grin.actions.first { $0.title == "取消固定" })
        let pinOutcome = await pin.handler(ActionContext(query: "", host: host))
        guard case .refresh = pinOutcome else {
            Issue.record("Unpin should refresh the grid")
            return
        }
        #expect(library.pinned == ["👍"])

        let toneAction = try #require(pinnedThumb.actions.first { $0.title == "选择肤色" })
        let toneOutcome = await toneAction.handler(ActionContext(query: "", host: host))
        guard case .push(.list) = toneOutcome else {
            Issue.record("Skin tone should open a list")
            return
        }
        #expect(library.skinTone == .light)

        let found = await source.sections(for: SearchQuery(raw: "zzzygong"))
        #expect(found.flatMap(\.items).map(\.id) == ["😀"])
        let missed = await source.sections(for: SearchQuery(raw: "zzzznotemoji"))
        #expect(missed.isEmpty)

        source.categoryID = EmojiCategory.flags.rawValue
        let china = await source.sections(for: SearchQuery(raw: "中国"))
        #expect(china.flatMap(\.items).contains { $0.id == "🇨🇳" })
        source.categoryID = EmojiCategory.food.rawValue
        let notFood = await source.sections(for: SearchQuery(raw: "中国"))
        #expect(!notFood.flatMap(\.items).contains { $0.id == "🇨🇳" })
    }

    @Test("The command opens the grid, and root search does not invent an AI suggestion")
    func commandAndNoSuggestion() async throws {
        let services = makeIsolatedServices()
        let host = SpyExtensionHost()
        let module = EmojiExtension(storage: services.storage(for: "emoji"))
        let registry = ExtensionRegistry(services: services)
        registry.register(module)
        registry.activateEnabled(host: host)

        let command = try #require(services.capabilities.command(qualifiedID: "emoji/search"))
        let outcome = await command.descriptor.run(CommandInvocation(argument: "嘿嘿", query: "em 嘿嘿", host: host))
        guard case .push(.grid(let grid)) = outcome else {
            Issue.record("Expected the emoji grid")
            return
        }
        #expect(grid.initialQuery == "嘿嘿")
        let first = await grid.sections(for: SearchQuery(raw: "嘿嘿")).flatMap(\.items).first
        #expect(first?.id == "😀")

        let formAction = try #require(first?.actions.first { $0.title == "编辑关键词" })
        let formOutcome = await formAction.handler(ActionContext(query: "嘿嘿", host: host))
        guard case .push(.form(let form)) = formOutcome, let editor = form as? EmojiKeywordForm else {
            Issue.record("Expected the keyword form")
            return
        }
        editor.text = "开工, 大笑"
        let saved = await editor.submit(context: ActionContext(query: "", host: host))
        guard case .pop = saved else {
            Issue.record("Saving keywords should return to the grid")
            return
        }
        #expect(module.library.keywords(for: "😀") == ["开工", "大笑"])
        let again = await grid.sections(for: SearchQuery(raw: "开工"))
        #expect(again.flatMap(\.items).first?.id == "😀")

        let engine = SearchEngine(
            capabilities: services.capabilities,
            commands: services.commands,
            usage: UsageStore(defaults: services.defaults)
        )
        let missed = await engine.sections(for: SearchQuery(raw: "zzzznotemoji")).flatMap(\.items)
        #expect(missed.isEmpty)
        let alias = await engine.sections(for: SearchQuery(raw: "em 嘿嘿")).flatMap(\.items)
        #expect(alias.contains { $0.id == "emoji/search#arg" })
        #expect(BuiltinExtensions.all(services: services).contains { $0.manifest.id == "emoji" })
    }
}

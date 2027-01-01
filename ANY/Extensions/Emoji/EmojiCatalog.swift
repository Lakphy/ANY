import Foundation

/// Fitzpatrick modifiers applied to emoji that support them. `.standard` leaves the base glyph.
nonisolated enum EmojiSkinTone: Int, CaseIterable, Codable, Identifiable, Sendable {
    case standard = 0
    case light
    case mediumLight
    case medium
    case mediumDark
    case dark

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .standard: "默认"
        case .light: "浅色"
        case .mediumLight: "中等偏浅"
        case .medium: "中等"
        case .mediumDark: "中等偏深"
        case .dark: "深色"
        }
    }

    var slot: Int? { self == .standard ? nil : rawValue - 1 }

    static func resolved(_ raw: Int) -> EmojiSkinTone {
        EmojiSkinTone(rawValue: raw) ?? .standard
    }
}

/// Unicode emoji groups, in catalog order. Search matches the Chinese title, the English name, and the short aliases.
nonisolated enum EmojiCategory: String, CaseIterable, Identifiable, Sendable {
    case smileys
    case people
    case animals
    case food
    case travel
    case activities
    case objects
    case symbols
    case flags

    /// Picker value for "every category".
    static let allID = "all"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .smileys: "表情与情绪"
        case .people: "人物与身体"
        case .animals: "动物与自然"
        case .food: "食物与饮品"
        case .travel: "旅行与地点"
        case .activities: "活动"
        case .objects: "物品"
        case .symbols: "符号"
        case .flags: "旗帜"
        }
    }

    var searchTerms: [String] {
        switch self {
        case .smileys: ["表情与情绪", "表情", "情绪", "smileys & emotion", "smileys", "emotion"]
        case .people: ["人物与身体", "人物", "身体", "people & body", "people", "body"]
        case .animals: ["动物与自然", "动物", "自然", "animals & nature", "animals", "nature"]
        case .food: ["食物与饮品", "食物", "饮品", "food & drink", "food", "drink"]
        case .travel: ["旅行与地点", "旅行", "地点", "travel & places", "travel", "places"]
        case .activities: ["活动", "activities", "activity"]
        case .objects: ["物品", "objects", "object"]
        case .symbols: ["符号", "symbols", "symbol"]
        case .flags: ["旗帜", "旗", "flags", "flag"]
        }
    }

    var foldedTerms: [String] {
        Self.folded[self] ?? []
    }

    private static let folded: [EmojiCategory: [String]] = Dictionary(
        uniqueKeysWithValues: EmojiCategory.allCases.map { ($0, $0.searchTerms.map(EmojiText.fold)) }
    )
}

nonisolated struct EmojiEntry: Identifiable, Sendable {
    let emoji: String
    let category: EmojiCategory
    let name: String
    let englishName: String
    let keywords: [String]
    /// Five glyphs, light through dark. An empty string means that tone is not in the catalog.
    let tones: [String]
    let order: Int
    let identity: String
    let foldedName: String
    let foldedEnglish: String
    let foldedKeywords: [String]
    /// Place names inside 「旗: 中国」 and the symbol inside 「按键: #」. Scored like a name,
    /// so the flag or keycap outranks a keyword that happens to use the same text.
    let foldedAliases: [String]

    var id: String { emoji }
    var supportsSkinTone: Bool { tones.contains { !$0.isEmpty } }

    func glyph(for tone: EmojiSkinTone) -> String {
        guard let slot = tone.slot, tones.indices.contains(slot), !tones[slot].isEmpty else { return emoji }
        return tones[slot]
    }
}

nonisolated struct EmojiMatches: Sendable {
    var pinned: [EmojiEntry]
    var matches: [EmojiEntry]

    var isEmpty: Bool { pinned.isEmpty && matches.isEmpty }
}

/// Names, categories, keywords, and skin-tone sequences from the bundled catalog.
nonisolated struct EmojiIndex: Sendable {
    /// Non-empty searches stop here so a broad match cannot fill the grid with a whole category.
    static let matchLimit = 48

    let entries: [EmojiEntry]
    private let byEmoji: [String: EmojiEntry]

    init(entries: [EmojiEntry]) {
        self.entries = entries
        self.byEmoji = Dictionary(uniqueKeysWithValues: entries.map { ($0.emoji, $0) })
    }

    func entry(_ emoji: String) -> EmojiEntry? { byEmoji[emoji] }

    /// Matches `query` against the Chinese name, the English name, the category, built-in keywords,
    /// and caller-supplied custom keywords. An empty query lists the category. Pins stay in pin order
    /// and ahead of everything else. A non-empty query returns at most `matchLimit` rows.
    /// Nothing is added when there is no match.
    func search(
        query: String,
        category: EmojiCategory? = nil,
        pinnedIDs: [String] = [],
        customKeywords: [String: [String]] = [:]
    ) -> EmojiMatches {
        let folded = EmojiText.fold(query)
        let tokens = folded.split(whereSeparator: \.isWhitespace).map(String.init).filter { $0 != "&" }
        let browsing = folded.isEmpty
        if !browsing && tokens.isEmpty {
            return EmojiMatches(pinned: [], matches: [])
        }
        let custom = customKeywords.mapValues { words in words.map(EmojiText.fold).filter { !$0.isEmpty } }

        func accepts(_ entry: EmojiEntry) -> Bool {
            category == nil || entry.category == category
        }

        func score(of entry: EmojiEntry) -> Int? {
            let extra = custom[entry.emoji] ?? []
            var total = 0
            for token in tokens {
                guard let part = Self.tokenScore(token, entry: entry, custom: extra) else { return nil }
                total += part
            }
            if tokens.count > 1, let phrase = Self.tokenScore(folded, entry: entry, custom: extra) {
                total += phrase
            }
            return total
        }

        var pinned: [EmojiEntry] = []
        var pinnedIDsSeen: Set<String> = []
        for id in pinnedIDs {
            guard pinnedIDsSeen.insert(id).inserted, let entry = byEmoji[id], accepts(entry) else { continue }
            if browsing || score(of: entry) != nil {
                pinned.append(entry)
            }
        }

        let matches: [EmojiEntry]
        if browsing {
            matches = entries.filter { accepts($0) && !pinnedIDsSeen.contains($0.emoji) }
        } else {
            var scored: [(EmojiEntry, Int)] = []
            for entry in entries where accepts(entry) && !pinnedIDsSeen.contains(entry.emoji) {
                if let value = score(of: entry) {
                    scored.append((entry, value))
                }
            }
            scored.sort { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
                return lhs.0.order < rhs.0.order
            }
            let room = max(Self.matchLimit - pinned.count, 0)
            matches = scored.prefix(room).map(\.0)
        }
        let shownPins = browsing ? pinned : Array(pinned.prefix(Self.matchLimit))
        return EmojiMatches(pinned: shownPins, matches: matches)
    }

    private static func tokenScore(_ token: String, entry: EmojiEntry, custom: [String]) -> Int? {
        var best: Int?
        func consider(_ score: Int?) {
            guard let score else { return }
            best = max(best ?? 0, score)
        }

        if !token.isEmpty, EmojiText.identity(token) == entry.identity {
            consider(120)
        }
        consider(fieldScore(token, entry.foldedName, exact: 100, prefix: 80, contains: 50))
        consider(fieldScore(token, entry.foldedEnglish, exact: 100, prefix: 80, contains: 50))
        for alias in entry.foldedAliases {
            consider(fieldScore(token, alias, exact: 100, prefix: 80, contains: 50))
        }
        for keyword in entry.foldedKeywords + custom {
            consider(fieldScore(token, keyword, exact: 70, prefix: 55, contains: 35))
        }
        // A category term matches only as a whole word. 「人」must not pull in 「人物与身体」,
        // and 「em」must not pull in 「emotion」.
        for term in entry.category.foldedTerms where term == token {
            consider(60)
        }
        return best
    }

    /// A one-character Latin token only matches a whole field, so "a" does not hit every animal.
    /// A Chinese character may match inside a name or keyword. Category terms are exact only.
    private static func fieldScore(_ token: String, _ field: String, exact: Int, prefix: Int, contains: Int) -> Int? {
        guard !token.isEmpty, !field.isEmpty else { return nil }
        if field == token { return exact }
        let ideograph = token.unicodeScalars.contains(where: EmojiText.isIdeograph)
        if (token.count >= 2 || ideograph), field.hasPrefix(token) { return prefix }
        if (token.count >= 3 || ideograph), field.contains(token) { return contains }
        return nil
    }

    static func load(from bundle: Bundle = .main) -> EmojiIndex {
        let span = RuntimeLog.Span()
        guard let url = bundle.url(forResource: "emoji-catalog", withExtension: "tsv") else {
            RuntimeLog.record("catalog.read", .failed, component: "emoji", tags: ["file": "emoji", "reason": "missing"])
            return EmojiIndex(entries: [])
        }
        let text: String
        do {
            text = try String(contentsOf: url, encoding: .utf8)
        } catch {
            RuntimeLog.record("catalog.read", .failed, component: "emoji", error: error, tags: ["file": "emoji"])
            return EmojiIndex(entries: [])
        }

        var entries: [EmojiEntry] = []
        var seen: Set<String> = []
        for line in text.split(whereSeparator: \.isNewline) {
            // Comment lines have no tab. The keycap "#" emoji is a real row and starts with "#".
            guard line.contains("\t") else { continue }
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 10,
                  let category = EmojiCategory(rawValue: fields[1]),
                  seen.insert(fields[0]).inserted else { continue }
            let keywords = fields[4].isEmpty ? [] : fields[4].split(separator: "|").map(String.init).filter { !$0.isEmpty }
            entries.append(EmojiEntry(
                emoji: fields[0],
                category: category,
                name: fields[2],
                englishName: fields[3],
                keywords: keywords,
                tones: Array(fields[5...9]),
                order: entries.count,
                identity: EmojiText.identity(fields[0]),
                foldedName: EmojiText.fold(fields[2]),
                foldedEnglish: EmojiText.fold(fields[3]),
                foldedKeywords: keywords.map(EmojiText.fold),
                foldedAliases: EmojiText.searchAliases(name: fields[2], englishName: fields[3])
            ))
        }
        RuntimeLog.record("catalog.load", component: "emoji", span: span, metrics: ["entries": entries.count])
        return EmojiIndex(entries: entries)
    }
}

nonisolated enum EmojiCatalog {
    static let shared = Task.detached(priority: .userInitiated) { EmojiIndex.load() }
}

nonisolated enum EmojiText {
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
            .joined(separator: " ")
    }

    /// Base emoji identity: variation selectors and skin-tone modifiers removed.
    static func identity(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars where scalar.value != 0xFE0F && !(0x1F3FB...0x1F3FF).contains(scalar.value) {
            scalars.append(scalar)
        }
        return String(scalars)
    }

    /// The region in 「旗: 中国」 / "flag: China", and the glyph in 「按键: #」 / "keycap: #".
    static func searchAliases(name: String, englishName: String) -> [String] {
        var aliases: [String] = []
        var seen: Set<String> = []
        func capture(_ text: String, marker: String) {
            let folded = fold(text)
            let prefix = fold(marker)
            guard folded.hasPrefix(prefix) else { return }
            let rest = String(folded.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            guard !rest.isEmpty, seen.insert(rest).inserted else { return }
            aliases.append(rest)
        }
        capture(name, marker: "旗:")
        capture(englishName, marker: "flag:")
        capture(name, marker: "按键:")
        capture(englishName, marker: "keycap:")
        return aliases
    }

    static func isIdeograph(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF:
            true
        default:
            false
        }
    }
}

nonisolated enum EmojiKeywords {
    static let limit = 24

    /// Splits on whitespace, commas, and enumeration commas. Keeps the first spelling of each word.
    static func parse(_ text: String) -> [String] {
        var seen: Set<String> = []
        var words: [String] = []
        for part in text.split(whereSeparator: isSeparator) {
            var word = String(part).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty else { continue }
            if word.count > 32 { word = String(word.prefix(32)) }
            guard seen.insert(EmojiText.fold(word)).inserted else { continue }
            words.append(word)
            if words.count == limit { break }
        }
        return words
    }

    private static func isSeparator(_ character: Character) -> Bool {
        character.isWhitespace || character == "," || character == "，" || character == "、" || character == ";" || character == "；"
    }
}

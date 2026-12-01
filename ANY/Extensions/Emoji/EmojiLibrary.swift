import Observation

/// Pins, custom keywords, and the default skin tone for the emoji extension. All of it stays on device.
@Observable
final class EmojiLibrary {
    private let skinTonePreference: Preference<Int>
    private let pinnedPreference: Preference<[String]>
    private let keywordsPreference: Preference<[String: [String]]>

    var skinTone: EmojiSkinTone {
        get { EmojiSkinTone.resolved(skinTonePreference.value) }
        set { skinTonePreference.value = newValue.rawValue }
    }

    /// Newest pin first.
    var pinned: [String] { pinnedPreference.value }

    var keywordsByEmoji: [String: [String]] { keywordsPreference.value }

    init(storage: ExtensionStorage) {
        skinTonePreference = storage.preference("skinTone", default: EmojiSkinTone.standard.rawValue)
        pinnedPreference = storage.preference("pinned", default: [])
        keywordsPreference = storage.preference("keywords", default: [:])
    }

    func isPinned(_ emoji: String) -> Bool {
        pinned.contains(emoji)
    }

    func togglePin(_ emoji: String) {
        var ids = pinned
        if let index = ids.firstIndex(of: emoji) {
            ids.remove(at: index)
        } else {
            ids.insert(emoji, at: 0)
        }
        pinnedPreference.value = ids
    }

    func keywords(for emoji: String) -> [String] {
        keywordsPreference.value[emoji] ?? []
    }

    func setKeywords(_ text: String, for emoji: String) {
        var all = keywordsPreference.value
        let words = EmojiKeywords.parse(text)
        if words.isEmpty {
            all.removeValue(forKey: emoji)
        } else {
            all[emoji] = words
        }
        keywordsPreference.value = all
    }
}

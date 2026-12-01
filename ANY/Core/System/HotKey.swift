import AppKit
import Carbon.HIToolbox
import SwiftUI

nonisolated struct HotKey: Codable, Equatable, Hashable, Sendable {
    let keyCode: UInt32
    let carbonModifiers: UInt32

    init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
    }

    /// Creates a global hotkey from a key-down `NSEvent`. Requires at least one primary modifier
    /// (⌘, ⌥, or ⌃) so plain typing or Shift+letter cannot be bound globally.
    @MainActor
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
        let hasPrimaryModifier = !flags.intersection([.control, .option, .command]).isEmpty
        guard hasPrimaryModifier else { return nil }
        guard Self.keyName(for: UInt32(event.keyCode)) != nil else { return nil }

        var carbon: UInt32 = 0
        if flags.contains(.control) { carbon |= UInt32(controlKey) }
        if flags.contains(.option) { carbon |= UInt32(optionKey) }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey) }
        if flags.contains(.command) { carbon |= UInt32(cmdKey) }

        self.keyCode = UInt32(event.keyCode)
        self.carbonModifiers = carbon
    }

    var displayText: String {
        var text = ""
        if carbonModifiers & UInt32(controlKey) != 0 { text += "⌃" }
        if carbonModifiers & UInt32(optionKey) != 0 { text += "⌥" }
        if carbonModifiers & UInt32(shiftKey) != 0 { text += "⇧" }
        if carbonModifiers & UInt32(cmdKey) != 0 { text += "⌘" }
        let key = Self.keyName(for: keyCode) ?? "#\(keyCode)"
        return key.count > 1 ? "\(text) \(key)" : "\(text)\(key)"
    }

    static func keyName(for keyCode: UInt32) -> String? {
        switch Int(keyCode) {
        case kVK_Space: "Space"
        case kVK_Return, kVK_ANSI_KeypadEnter: "↩"
        case kVK_Tab: "⇥"
        case kVK_Delete: "⌫"
        case kVK_ForwardDelete: "⌦"
        case kVK_LeftArrow: "←"
        case kVK_RightArrow: "→"
        case kVK_UpArrow: "↑"
        case kVK_DownArrow: "↓"
        case kVK_ANSI_A: "A"
        case kVK_ANSI_B: "B"
        case kVK_ANSI_C: "C"
        case kVK_ANSI_D: "D"
        case kVK_ANSI_E: "E"
        case kVK_ANSI_F: "F"
        case kVK_ANSI_G: "G"
        case kVK_ANSI_H: "H"
        case kVK_ANSI_I: "I"
        case kVK_ANSI_J: "J"
        case kVK_ANSI_K: "K"
        case kVK_ANSI_L: "L"
        case kVK_ANSI_M: "M"
        case kVK_ANSI_N: "N"
        case kVK_ANSI_O: "O"
        case kVK_ANSI_P: "P"
        case kVK_ANSI_Q: "Q"
        case kVK_ANSI_R: "R"
        case kVK_ANSI_S: "S"
        case kVK_ANSI_T: "T"
        case kVK_ANSI_U: "U"
        case kVK_ANSI_V: "V"
        case kVK_ANSI_W: "W"
        case kVK_ANSI_X: "X"
        case kVK_ANSI_Y: "Y"
        case kVK_ANSI_Z: "Z"
        case kVK_ANSI_0: "0"
        case kVK_ANSI_1: "1"
        case kVK_ANSI_2: "2"
        case kVK_ANSI_3: "3"
        case kVK_ANSI_4: "4"
        case kVK_ANSI_5: "5"
        case kVK_ANSI_6: "6"
        case kVK_ANSI_7: "7"
        case kVK_ANSI_8: "8"
        case kVK_ANSI_9: "9"
        case kVK_ANSI_Minus: "-"
        case kVK_ANSI_Equal: "="
        case kVK_ANSI_LeftBracket: "["
        case kVK_ANSI_RightBracket: "]"
        case kVK_ANSI_Backslash: "\\"
        case kVK_ANSI_Semicolon: ";"
        case kVK_ANSI_Quote: "'"
        case kVK_ANSI_Comma: ","
        case kVK_ANSI_Period: "."
        case kVK_ANSI_Slash: "/"
        case kVK_ANSI_Grave: "`"
        case kVK_F1: "F1"
        case kVK_F2: "F2"
        case kVK_F3: "F3"
        case kVK_F4: "F4"
        case kVK_F5: "F5"
        case kVK_F6: "F6"
        case kVK_F7: "F7"
        case kVK_F8: "F8"
        case kVK_F9: "F9"
        case kVK_F10: "F10"
        case kVK_F11: "F11"
        case kVK_F12: "F12"
        default: nil
        }
    }
}

enum HotKeyPreset: String, CaseIterable, Identifiable {
    case optionSpace
    case commandOptionSpace
    case controlOptionSpace
    case commandShiftSpace

    var id: String { rawValue }

    var hotKey: HotKey {
        let space = UInt32(kVK_Space)
        switch self {
        case .optionSpace:
            return HotKey(keyCode: space, carbonModifiers: UInt32(optionKey))
        case .commandOptionSpace:
            return HotKey(keyCode: space, carbonModifiers: UInt32(cmdKey | optionKey))
        case .controlOptionSpace:
            return HotKey(keyCode: space, carbonModifiers: UInt32(controlKey | optionKey))
        case .commandShiftSpace:
            return HotKey(keyCode: space, carbonModifiers: UInt32(cmdKey | shiftKey))
        }
    }

    var keyboardShortcut: KeyboardShortcut {
        switch self {
        case .optionSpace: KeyboardShortcut(.space, modifiers: .option)
        case .commandOptionSpace: KeyboardShortcut(.space, modifiers: [.command, .option])
        case .controlOptionSpace: KeyboardShortcut(.space, modifiers: [.control, .option])
        case .commandShiftSpace: KeyboardShortcut(.space, modifiers: [.command, .shift])
        }
    }
}

//
//  KeyCombo.swift
//  Aere Browser
//
//  (M13b) One key plus its modifiers, normalised so the same physical press always gives the same value — the
//  unit the custom keyboard shortcuts store, match and draw.
//
//  Normalisation (what `KeyCombo(event:)` does):
//  - Named keys (Tab, arrows, Return, Delete, Esc, Space, Home/End/Page Up/Down, F1–F12) come from the key code
//    (or the function-key character), so ⌃⇥ is "tab" whatever the event's characters say.
//  - Printable keys use `charactersIgnoringModifiers` lower-cased (layout aware: ⌘T is "t" on Dvorak too), with
//    the shifted symbol folded back to its base key ("+" → "=", "{" → "[", "?" → "/") when ⇧ is held, so ⇧⌘= and
//    ⇧⌘+ are one combo. (M13b QA, #239) Without ⇧, a key that types the digit with ⇧ (AZERTY's number row) is that
//    digit, and an ANSI-shifted symbol typed without ⇧ (another layout's own character) is named by its key code;
//    only "+" with a key of its own is "+", so ⌘+ zooms in on German or Nordic keyboards too.
//  - When ⌥ turned the character into something non-ASCII ("˜" for ⌥N), the ANSI key code decides ("n").
//
//  Stored as "<modifier bits>:<key>" (e.g. "9:t" for ⇧⌘T) in the defaults; never the user's text.
//

import AppKit
import Foundation
import SwiftUI

nonisolated struct KeyCombo: Hashable, Sendable {
    struct Modifiers: OptionSet, Hashable, Sendable {
        let rawValue: Int
        static let command = Modifiers(rawValue: 1)
        static let shift = Modifiers(rawValue: 2)
        static let option = Modifiers(rawValue: 4)
        static let control = Modifiers(rawValue: 8)

        init(rawValue: Int) { self.rawValue = rawValue & 15 }

        init(_ flags: NSEvent.ModifierFlags) {
            var value: Modifiers = []
            if flags.contains(.command) { value.insert(.command) }
            if flags.contains(.shift) { value.insert(.shift) }
            if flags.contains(.option) { value.insert(.option) }
            if flags.contains(.control) { value.insert(.control) }
            self = value
        }

        var eventFlags: NSEvent.ModifierFlags {
            var flags: NSEvent.ModifierFlags = []
            if contains(.command) { flags.insert(.command) }
            if contains(.shift) { flags.insert(.shift) }
            if contains(.option) { flags.insert(.option) }
            if contains(.control) { flags.insert(.control) }
            return flags
        }

        var eventModifiers: SwiftUI.EventModifiers {
            var value: SwiftUI.EventModifiers = []
            if contains(.command) { value.insert(.command) }
            if contains(.shift) { value.insert(.shift) }
            if contains(.option) { value.insert(.option) }
            if contains(.control) { value.insert(.control) }
            return value
        }

        /// ⌃⌥⇧⌘, in the order macOS menus draw them.
        var symbols: String {
            (contains(.control) ? "⌃" : "") + (contains(.option) ? "⌥" : "") + (contains(.shift) ? "⇧" : "")
                + (contains(.command) ? "⌘" : "")
        }
    }

    /// A lower-case printable character ("t", "=", "[", "1") or a named key ("tab", "down", "f5").
    let key: String
    let modifiers: Modifiers

    init(_ key: String, _ modifiers: Modifiers) {
        self.key = key
        self.modifiers = modifiers
    }

    // MARK: From events

    /// The combo a key-down produces (nil for other events and keys Aere can't name).
    init?(event: NSEvent) {
        guard event.type == .keyDown else { return nil }
        // What the same key types with ⇧ (AZERTY's "&" key gives "1"); only needed when ⇧ isn't held.
        let shifted = event.modifierFlags.contains(.shift) ? nil : event.characters(byApplyingModifiers: .shift)
        self.init(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers, flags: event.modifierFlags,
                  shiftedCharacters: shifted)
    }

    init?(keyCode: UInt16, characters: String?, flags: NSEvent.ModifierFlags, shiftedCharacters: String? = nil) {
        let modifiers = Modifiers(flags)
        if let named = Self.namedKeyCodes[keyCode] {
            self.init(named, modifiers)
            return
        }
        if let characters, characters.unicodeScalars.count == 1, let scalar = characters.unicodeScalars.first {
            if let named = Self.namedCharacters[scalar.value] {
                self.init(named, modifiers)
                return
            }
            // (M13b QA, #239) A layout whose number row types symbols (AZERTY: & é " ' ( § è ! ç à) types the digit
            // with ⇧. Without ⇧ the key is that digit, as macOS menus read ⌘& as ⌘1 there.
            if !modifiers.contains(.shift), let character = characters.first, !(character.isASCII && character.isLetter),
               !(character.isASCII && character.isNumber), let shiftedCharacters, shiftedCharacters.count == 1,
               let digit = shiftedCharacters.first, digit.isASCII, digit.isNumber {
                self.init(String(digit), modifiers)
                return
            }
            if (0x21...0x7E).contains(scalar.value) {
                let lowered = characters.lowercased()
                if modifiers.contains(.shift) {
                    self.init(Self.unshifted[lowered] ?? lowered, modifiers)
                    return
                }
                // A "+" with a key of its own (German, Swiss, Nordic, Spanish and Italian keyboards) is "+", as on the
                // number pad, and not the key an American keyboard has there ("]" or "-").
                if lowered == "+" {
                    self.init("=", modifiers)
                    return
                }
                // (M13b QA, #239) Folding "&" to "7" is only right when ⇧ made the "&" (ANSI). Without ⇧ it is the
                // key's own character on another layout: name the key by its position instead (keys off the ANSI
                // table, like the keypad's + and *, and synthetic events without a key code, fold as before).
                if Self.unshifted[lowered] == nil || keyCode == 0 || Self.ansiCharacters[keyCode] == nil {
                    self.init(Self.unshifted[lowered] ?? lowered, modifiers)
                    return
                }
            }
        }
        if let ansi = Self.ansiCharacters[keyCode] {
            self.init(ansi, modifiers)
            return
        }
        return nil
    }

    // MARK: Rules

    /// A shortcut must hold ⌘ or ⌃: anything else types text (or moves focus) in fields and pages.
    var hasRequiredModifier: Bool { modifiers.contains(.command) || modifiers.contains(.control) }

    // MARK: Storage

    var storageString: String { "\(modifiers.rawValue):\(key)" }

    init?(storageString: String) {
        let parts = storageString.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let bits = Int(parts[0]), (0...15).contains(bits) else { return nil }
        let key = String(parts[1])
        guard Self.isKnownKey(key) else { return nil }
        self.init(key, Modifiers(rawValue: bits))
    }

    static func isKnownKey(_ key: String) -> Bool {
        if namedDisplay[key] != nil { return true }
        guard key.unicodeScalars.count == 1, let scalar = key.unicodeScalars.first,
              (0x21...0x7E).contains(scalar.value) else { return false }
        return key == key.lowercased() && unshifted[key] == nil
    }

    // MARK: Display

    /// "⇧⌘T", "⌃⇥", "⌥⌘↓", "⌘F5".
    var display: String { modifiers.symbols + keyDisplay }

    var keyDisplay: String { Self.namedDisplay[key] ?? key.uppercased() }

    // MARK: Menus

    /// The `NSMenuItem.keyEquivalent` for this key (lower case; the mask carries ⇧).
    var menuKeyEquivalent: String {
        if let scalar = Self.menuScalars[key], let unicode = UnicodeScalar(scalar) { return String(Character(unicode)) }
        return key
    }

    /// The SwiftUI shortcut for a `.commands` button.
    var swiftUIShortcut: KeyboardShortcut {
        let equivalent: KeyEquivalent
        switch key {
        case "tab": equivalent = .tab
        case "return": equivalent = .return
        case "delete": equivalent = .delete
        case "forwardDelete": equivalent = .deleteForward
        case "escape": equivalent = .escape
        case "space": equivalent = .space
        case "up": equivalent = .upArrow
        case "down": equivalent = .downArrow
        case "left": equivalent = .leftArrow
        case "right": equivalent = .rightArrow
        case "home": equivalent = .home
        case "end": equivalent = .end
        case "pageUp": equivalent = .pageUp
        case "pageDown": equivalent = .pageDown
        default:
            let string = menuKeyEquivalent
            equivalent = KeyEquivalent(string.first ?? " ")
        }
        return KeyboardShortcut(equivalent, modifiers: modifiers.eventModifiers)
    }

    // MARK: Tables

    /// The key code of a named key (tab, arrows, F-keys…); nil for keys matched by their character.
    var namedKeyCode: UInt16? { Self.namedKeyCodes.filter { $0.value == key }.map(\.key).min() }

    private static let namedKeyCodes: [UInt16: String] = [
        48: "tab", 36: "return", 76: "return", 51: "delete", 117: "forwardDelete", 53: "escape", 49: "space",
        123: "left", 124: "right", 125: "down", 126: "up", 115: "home", 119: "end", 116: "pageUp", 121: "pageDown",
        122: "f1", 120: "f2", 99: "f3", 118: "f4", 96: "f5", 97: "f6", 98: "f7", 100: "f8", 101: "f9", 109: "f10",
        103: "f11", 111: "f12",
    ]

    /// Characters AppKit uses for named keys (function keys, tab, return, delete, escape, space).
    private static let namedCharacters: [UInt32: String] = {
        var table: [UInt32: String] = [
            0x09: "tab", 0x19: "tab", 0x0D: "return", 0x03: "return", 0x7F: "delete", 0x08: "delete", 0x1B: "escape",
            0x20: "space", 0xF700: "up", 0xF701: "down", 0xF702: "left", 0xF703: "right", 0xF728: "forwardDelete",
            0xF729: "home", 0xF72B: "end", 0xF72C: "pageUp", 0xF72D: "pageDown",
        ]
        for n in 1...12 { table[0xF703 + UInt32(n)] = "f\(n)" }
        return table
    }()

    /// The ANSI keyboard's base characters by key code (used when ⌥ changed the character).
    private static let ansiCharacters: [UInt16: String] = [
        0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g", 6: "z", 7: "x", 8: "c", 9: "v", 11: "b", 12: "q", 13: "w",
        14: "e", 15: "r", 16: "y", 17: "t", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9",
        26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "o", 32: "u", 33: "[", 34: "i", 35: "p", 37: "l", 38: "j",
        39: "'", 40: "k", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "n", 46: "m", 47: ".", 50: "`",
    ]

    /// Shifted symbols on an ANSI keyboard → their base key.
    private static let unshifted: [String: String] = [
        "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0",
        "_": "-", "+": "=", "{": "[", "}": "]", "|": "\\", ":": ";", "\"": "'", "<": ",", ">": ".", "?": "/", "~": "`",
    ]

    private static let namedDisplay: [String: String] = {
        var table = [
            "tab": "⇥", "return": "↩", "delete": "⌫", "forwardDelete": "⌦", "escape": "⎋", "space": "Space",
            "up": "↑", "down": "↓", "left": "←", "right": "→", "home": "↖", "end": "↘", "pageUp": "⇞", "pageDown": "⇟",
        ]
        for n in 1...12 { table["f\(n)"] = "F\(n)" }
        return table
    }()

    private static let menuScalars: [String: UInt32] = {
        var table: [String: UInt32] = [
            "tab": 0x09, "return": 0x0D, "delete": 0x08, "forwardDelete": 0xF728, "escape": 0x1B, "space": 0x20,
            "up": 0xF700, "down": 0xF701, "left": 0xF702, "right": 0xF703, "home": 0xF729, "end": 0xF72B,
            "pageUp": 0xF72C, "pageDown": 0xF72D,
        ]
        for n in 1...12 { table["f\(n)"] = 0xF703 + UInt32(n) }
        return table
    }()
}

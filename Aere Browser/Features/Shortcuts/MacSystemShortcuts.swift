//
//  MacSystemShortcuts.swift
//  Aere Browser
//
//  (2026-12-13) Keys macOS itself may take before Aere sees them, so Settings ▸ Shortcuts can say so next to the
//  shortcut instead of the key silently doing something else.
//
//  Today: Mission Control's "Switch to Desktop 1…9" (System Settings ▸ Keyboard ▸ Keyboard Shortcuts ▸ Mission
//  Control). Off by default; when on, ⌃1–⌃9 switch macOS desktops and never reach any app, which is exactly the
//  default of Aere's "Switch to a Space" shortcuts. macOS keeps them in the `com.apple.symbolichotkeys` domain,
//  `AppleSymbolicHotKeys`, ids 118–126, each `{ enabled, value = { parameters = (character or 65535, key code,
//  modifier flags) } }`. A missing entry is the default: off. Only read, never written.
//

import AppKit
import Foundation

@MainActor
enum MacSystemShortcuts {
    /// What macOS does with a key it takes.
    struct Use: Equatable {
        /// "switch desktops".
        let action: String
        /// Where to turn it off.
        let settingsPath: String
    }

    /// (Tests) Replaces what is read from macOS: combo → desktop number. Nil = read the real preference.
    static var desktopSwitchOverride: [KeyCombo: Int]?

    static let missionControlPath = "System Settings ▸ Keyboard ▸ Keyboard Shortcuts ▸ Mission Control"

    /// The combos macOS uses for "Switch to Desktop N" right now (combo → N), read fresh each time (cheap: one small
    /// preference read when Settings ▸ Shortcuts is shown or the app comes to the front).
    static func desktopSwitchCombos() -> [KeyCombo: Int] {
        if let desktopSwitchOverride { return desktopSwitchOverride }
        let domain = "com.apple.symbolichotkeys" as CFString
        CFPreferencesAppSynchronize(domain)
        guard let table = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, domain) as? [String: Any] else {
            return [:]
        }
        return parse(table)
    }

    /// The enabled "Switch to Desktop N" entries of an `AppleSymbolicHotKeys` table (ids 118–126 → desktops 1–9).
    nonisolated static func parse(_ table: [String: Any]) -> [KeyCombo: Int] {
        var combos: [KeyCombo: Int] = [:]
        for desktop in 1...9 {
            guard let entry = table[String(117 + desktop)] as? [String: Any],
                  (entry["enabled"] as? NSNumber)?.boolValue == true,
                  let value = entry["value"] as? [String: Any],
                  let parameters = (value["parameters"] as? [Any])?.compactMap({ ($0 as? NSNumber)?.intValue }),
                  parameters.count >= 3, (0...0xFFFF).contains(parameters[1]) else { continue }
            let character = parameters[0]
            let characters = character == 65535 || !(0x21...0x7E).contains(character)
                ? nil : UnicodeScalar(character).map { String(Character($0)) }
            let flags = NSEvent.ModifierFlags(rawValue: UInt(truncatingIfNeeded: parameters[2]))
            guard let combo = KeyCombo(keyCode: UInt16(parameters[1]), characters: characters, flags: flags) else { continue }
            combos[combo] = desktop
        }
        return combos
    }

    /// What macOS does with `combo`, if it takes it.
    static func use(of combo: KeyCombo, in desktopCombos: [KeyCombo: Int]) -> Use? {
        guard desktopCombos[combo] != nil else { return nil }
        return Use(action: "switch desktops", settingsPath: missionControlPath)
    }

    /// The line the shortcut editor shows under a shortcut whose keys macOS takes (nil: none of them).
    static func note(for combos: [KeyCombo], in desktopCombos: [KeyCombo: Int]) -> String? {
        guard let combo = combos.first(where: { desktopCombos[$0] != nil }), let use = use(of: combo, in: desktopCombos) else {
            return nil
        }
        return "macOS uses \(combo.display) to \(use.action). Turn it off in \(use.settingsPath), or pick another shortcut."
    }
}

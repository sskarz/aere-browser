import AppKit
import Foundation
import Testing
import TearPBT
import TearPBTSwiftTesting
@testable import AereLogic

// Properties of "Aere Browser/Features/Shortcuts/KeyCombo.swift" and "ShortcutBindings.swift" (symlinked into
// AereLogic; `BrowserShortcut`'s case list is a stub, see Sources/AereLogic/Stubs.swift).

/// Every key a stored combo can name (what `KeyCombo(event:)` produces).
let knownKeys: [String] = {
    var keys = ["tab", "return", "delete", "forwardDelete", "escape", "space", "up", "down", "left", "right", "home", "end",
                "pageUp", "pageDown"] + (1...12).map { "f\($0)" }
    for value in 0x21...0x7E {
        let key = String(UnicodeScalar(UInt8(value)))
        if KeyCombo.isKnownKey(key) { keys.append(key) }
    }
    return keys
}()

let comboGen = Gen.record { d in
    KeyCombo(try d.draw(Gen.constantFrom(knownKeys)), KeyCombo.Modifiers(rawValue: try d.draw(Gen.int(in: 0...15))))
}

// MARK: KeyCombo

/// Any key-down AppKit can describe gives a combo (or nil) that the defaults can store and read back.
@Test(.tearProperty(maxRuns: 5000))
func keyEventCombosSurviveStorage() throws {
    let charGen = Gen.oneOf([
        Gen.constantFrom([String?.none, ""]),
        Gen.string(minLength: 1, maxLength: 1, charset: .ascii).map { Optional($0) },
        Gen.string(minLength: 1, maxLength: 2, charset: .unicode).map { Optional($0) },
        Gen.constantFrom(["&", "é", "\"", "'", "(", "§", "è", "!", "ç", "à", "˜", "\u{F700}", "\u{F704}", "\u{7F}", "\u{19}"]).map { Optional($0) },
    ])
    let gen = Gen.record { d in
        (keyCode: UInt16(try d.draw(Gen.int(in: 0...130))), characters: try d.draw(charGen),
         flags: try d.draw(Gen.int(in: 0...15)), shifted: try d.draw(charGen))
    }
    try checkProperty(gen) { cx, e in
        let flags = KeyCombo.Modifiers(rawValue: e.flags).eventFlags
        guard let combo = KeyCombo(keyCode: e.keyCode, characters: e.characters, flags: flags, shiftedCharacters: e.shifted) else {
            cx.collect("nil")
            return
        }
        cx.collect("combo")
        try cx.assert(KeyCombo.isKnownKey(combo.key), "unknown key \"\(combo.key)\" from \(e)")
        try cx.assert(KeyCombo(storageString: combo.storageString) == combo, "\(combo.storageString) does not read back")
    }
}

@Test(.tearProperty(maxRuns: 3000))
func comboStorageStringsRoundTrip() throws {
    try checkProperty(comboGen) { cx, combo in
        try cx.assert(KeyCombo(storageString: combo.storageString) == combo, "\(combo.storageString) does not read back")
    }
}

@Test(.tearProperty(maxRuns: 3000))
func comboStorageParsingNeverCrashes() throws {
    let gen = Gen.oneOf([
        Gen.string(maxLength: 12, charset: .unicode),
        Gen.record { d in "\(try d.draw(Gen.int(in: -20...40))):\(try d.draw(Gen.string(maxLength: 4, charset: .asciiPrintable)))" },
    ])
    try checkProperty(gen) { cx, text in
        if let combo = KeyCombo(storageString: text) {
            try cx.assert(KeyCombo.isKnownKey(combo.key) && (0...15).contains(combo.modifiers.rawValue), "accepted \(text)")
        }
    }
}

// MARK: ShortcutBindings

/// An edit in Settings ▸ Shortcuts; shortcuts by their index in `BrowserShortcut.all`, with their id for reports.
enum BindingOp: Sendable, CustomStringConvertible {
    case bind(KeyCombo, Int, String, swapping: Bool)
    case unbind(Int, String)
    case reset(Int, String)
    case resetAll

    var description: String {
        switch self {
        case .bind(let c, _, let id, let swapping): "bind(\(c.display), \(id)\(swapping ? ", swap" : ""))"
        case .unbind(_, let id): "unbind(\(id))"
        case .reset(_, let id): "reset(\(id))"
        case .resetAll: "resetAll"
        }
    }

    /// Mostly combos some shortcut already has (conflicts and swaps), some fresh ones.
    @MainActor
    static func gen() -> Gen<BindingOp> {
        let ids = BrowserShortcut.all.map(\.id)
        let shortcut = Gen.int(in: 0...(ids.count - 1))
        let defaults = BrowserShortcut.all.flatMap(\.defaultCombos)
        let combo = Gen.oneOf([Gen.constantFrom(defaults), comboGen])
        return Gen.frequency([
            (6, Gen.record { d in
                let index = try d.draw(shortcut)
                return BindingOp.bind(try d.draw(combo), index, ids[index], swapping: try d.draw(Gen.bool(p: 0.7)))
            }),
            (1, shortcut.map { BindingOp.unbind($0, ids[$0]) }),
            (2, shortcut.map { BindingOp.reset($0, ids[$0]) }),
            (1, Gen.constantFrom([BindingOp.resetAll])),
        ])
    }
}

/// The shortcuts' combos as the editor and the menus see them.
@MainActor
func snapshot(_ bindings: ShortcutBindings) -> [String: [String]] {
    var table: [String: [String]] = [:]
    for shortcut in BrowserShortcut.all { table[shortcut.id] = bindings.combos(for: shortcut).map(\.storageString) }
    return table
}

/// A scratch suite of this process's own. UserDefaults suites are shared by every process of the user, so with one
/// fixed name two checkouts testing at once read each other's edits ("was [1:t] but reads back as [1:4]"). cfprefsd
/// writes a suite's (emptied) plist to ~/Library/Preferences only after the process is gone, so each run removes the
/// files of the finished runs before it: they never pile up.
@MainActor
func withScratchDefaults(_ body: (UserDefaults) throws -> Void) rethrows {
    let prefix = "aere.props.shortcuts."
    let folder = URL.libraryDirectory.appending(path: "Preferences")
    for file in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    where file.hasPrefix(prefix) && file.hasSuffix(".plist") {
        guard let pid = pid_t(file.dropFirst(prefix.count).dropLast(".plist".count)), pid > 0 else { continue }
        if kill(pid, 0) != 0, errno == ESRCH { try? FileManager.default.removeItem(at: folder.appending(path: file)) }
    }
    let name = prefix + String(ProcessInfo.processInfo.processIdentifier)
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    defer { defaults.removePersistentDomain(forName: name) }
    try body(defaults)
}

/// After any edits: no combo belongs to two shortcuts, no shortcut holds a reserved or modifier-less combo, a bind
/// that reports no problem gives the combo to that shortcut, and what is saved reads back the same next launch.
@Test(.tearProperty(maxRuns: 2000))
@MainActor
func shortcutEditsKeepTheRules() throws {
    try withScratchDefaults { defaults in
        try checkProperty(Gen.array(BindingOp.gen(), maxLength: 30)) { cx, ops in
            defaults.removeObject(forKey: ShortcutBindings.storageKey)
            let bindings = ShortcutBindings(defaults: defaults)
            for (step, op) in ops.enumerated() {
                switch op {
                case .bind(let combo, let index, _, let swapping):
                    let shortcut = BrowserShortcut.all[index]
                    let problem = bindings.bind(combo, to: shortcut, swapping: swapping)
                    if problem == nil {
                        try cx.assert(bindings.shortcut(for: combo) == shortcut,
                                      "step \(step) \(op): no problem reported, but \(combo.display) belongs to \(bindings.shortcut(for: combo).map(\.id) ?? "nothing")")
                    }
                case .unbind(let index, _):
                    bindings.unbind(BrowserShortcut.all[index])
                    try cx.assert(bindings.combos(for: BrowserShortcut.all[index]).isEmpty, "step \(step) \(op): still bound")
                case .reset(let index, _): bindings.reset(BrowserShortcut.all[index])
                case .resetAll: bindings.resetAll()
                }
                var owner: [KeyCombo: BrowserShortcut] = [:]
                for shortcut in BrowserShortcut.all {
                    for combo in bindings.combos(for: shortcut) {
                        if let other = owner[combo] { try cx.fail("step \(step): \(combo.display) bound to \(other.id) and \(shortcut.id)") }
                        owner[combo] = shortcut
                        try cx.assert(combo.hasRequiredModifier, "step \(step): \(shortcut.id) has \(combo.display) without ⌘/⌃")
                        try cx.assert(ShortcutBindings.reserved[combo] == nil, "step \(step): \(shortcut.id) has reserved \(combo.display)")
                    }
                }
            }
            let before = snapshot(bindings)
            let relaunched = snapshot(ShortcutBindings(defaults: defaults))
            for shortcut in BrowserShortcut.all where before[shortcut.id] != relaunched[shortcut.id] {
                try cx.fail("\(shortcut.id) was \(before[shortcut.id]!) but reads back as \(relaunched[shortcut.id]!) after a relaunch")
            }
        }
    }
}

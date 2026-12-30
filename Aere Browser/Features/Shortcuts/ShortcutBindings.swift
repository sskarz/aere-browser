//
//  ShortcutBindings.swift
//  Aere Browser
//
//  (M13b) Custom keyboard shortcuts. Every `BrowserShortcut` has default key combos (the table that used to be a
//  `switch` in `BrowserShortcut.match`); the user can rebind, unbind and reset each one in Settings ▸ Shortcuts.
//  Only the differences from the defaults are stored (`aere.shortcuts.custom` in the launch's defaults suite: a
//  dictionary of shortcut id → ["<bits>:<key>", …]; an empty list = unbound).
//
//  One lookup table (combo → shortcut) answers every key press: `BrowserWindow.performKeyEquivalent` /
//  `sendEvent`, the Little Arc panel (⇧⌘C) and the editor's conflict check. The menu bar follows the same
//  bindings (`ShortcutMenuModel`): the SwiftUI `.commands` read it, and the live `NSMenuItem`s are updated at once
//  (#141: SwiftUI only re-reads `.commands` when it rebuilds a menu), so a key that was moved away no longer fires
//  through the menu either.
//
//  Rules (`ShortcutBindings.problem(for:binding:)`): a combo needs ⌘ or ⌃; macOS's own shortcuts (⌘Q, ⌘H, ⌘Tab,
//  ⌘Space, ⌘`, the Edit menu's ⌘C/⌘V/⌘X/⌘A/⌘Z, …) are refused; a combo another Aere shortcut uses is a conflict
//  the editor offers to swap.
//

import AppKit
import Foundation
import Observation
import SwiftUI

extension BrowserShortcut {
    /// Every shortcut, in the editor's order (sections in `section`).
    static let all: [BrowserShortcut] = [
        .newTab, .newNote, .tidyTabs, .newWindow, .newIncognitoWindow, .newLittleArc, .openLocation, .openFile, .closeTab, .closeWindow,
        .reopenClosedTab, .nextTab, .previousTab, .recentTabs, .recentTabsBackward, .duplicateTab, .pinTab, .showLibrary,
        .selectTab(1), .selectTab(2), .selectTab(3), .selectTab(4), .selectTab(5), .selectTab(6), .selectTab(7),
        .selectTab(8), .selectTab(9),
        .selectSpace(1), .selectSpace(2), .selectSpace(3), .selectSpace(4), .selectSpace(5), .selectSpace(6),
        .selectSpace(7), .selectSpace(8), .selectSpace(9),
        .back, .forward, .reload, .hardReload, .stop, .copyURL, .captureRegion, .summarisePage, .showHistory, .print, .savePageAs, .reader, .toggleInspector,
        .find, .findNext, .findPrevious, .zoomIn, .zoomOut, .zoomReset,
        .toggleSidebar, .goToSidebar, .addSplitPane, .removeSplitPane, .toggleAgentPane, .flipProjectSide,
        .toggleProjectPanel, .searchThreads,
    ]

    enum Section: String, CaseIterable {
        case tabsAndWindows = "Tabs and Windows"
        case selectTab = "Select a Tab"
        case selectSpace = "Switch to a Space"
        case page = "Page"
        case findAndZoom = "Find and Zoom"
        case layout = "Sidebar and Split View"
    }

    var section: Section {
        switch self {
        case .newTab, .newNote, .tidyTabs, .newWindow, .newIncognitoWindow, .newLittleArc, .openLocation, .openFile, .closeTab, .closeWindow,
             .reopenClosedTab, .nextTab, .previousTab, .recentTabs, .recentTabsBackward, .duplicateTab, .pinTab, .showLibrary: .tabsAndWindows
        case .selectTab: .selectTab
        case .selectSpace: .selectSpace
        case .back, .forward, .reload, .hardReload, .stop, .copyURL, .captureRegion, .summarisePage, .showHistory, .print, .savePageAs, .reader, .toggleInspector: .page
        case .find, .findNext, .findPrevious, .zoomIn, .zoomOut, .zoomReset: .findAndZoom
        case .toggleSidebar, .goToSidebar, .addSplitPane, .removeSplitPane, .toggleAgentPane, .flipProjectSide, .toggleProjectPanel, .searchThreads: .layout
        }
    }

    /// Stable id (storage key and the editor's accessibility ids).
    var id: String {
        switch self {
        case .newTab: "newTab"
        case .newNote: "newNote"
        case .tidyTabs: "tidyTabs"
        case .newWindow: "newWindow"
        case .openLocation: "openLocation"
        case .openFile: "openFile"
        case .closeTab: "closeTab"
        case .closeWindow: "closeWindow"
        case .reopenClosedTab: "reopenClosedTab"
        case .toggleSidebar: "toggleSidebar"
        case .goToSidebar: "goToSidebar"
        case .reload: "reload"
        case .hardReload: "hardReload"
        case .stop: "stop"
        case .back: "back"
        case .forward: "forward"
        case .nextTab: "nextTab"
        case .previousTab: "previousTab"
        case .selectTab(let n): "selectTab\(n)"
        case .selectSpace(let n): "selectSpace\(n)"
        case .newIncognitoWindow: "newIncognitoWindow"
        case .newLittleArc: "newLittleArc"
        case .find: "find"
        case .findNext: "findNext"
        case .findPrevious: "findPrevious"
        case .toggleInspector: "toggleInspector"
        case .zoomIn: "zoomIn"
        case .zoomOut: "zoomOut"
        case .zoomReset: "zoomReset"
        case .reader: "reader"
        case .addSplitPane: "addSplitPane"
        case .removeSplitPane: "removeSplitPane"
        case .showHistory: "showHistory"
        case .print: "print"
        case .savePageAs: "savePageAs"
        case .copyURL: "copyURL"
        case .captureRegion: "captureRegion"
        case .showLibrary: "showLibrary"
        case .summarisePage: "summarisePage"
        case .recentTabs: "recentTabs"
        case .recentTabsBackward: "recentTabsBackward"
        case .duplicateTab: "duplicateTab"
        case .pinTab: "pinTab"
        case .toggleAgentPane: "toggleAgentPane"
        case .flipProjectSide: "flipProjectSide"
        case .toggleProjectPanel: "toggleProjectPanel"
        case .searchThreads: "searchThreads"
        }
    }

    /// The editor's label.
    var title: String {
        switch self {
        case .newTab: "New Tab"
        case .newNote: "New Note"
        case .tidyTabs: "Group Today Tabs"
        case .newWindow: "New Window"
        case .openLocation: "Open Location"
        case .openFile: "Open File"
        case .closeTab: "Close Tab"
        case .closeWindow: "Close Window"
        case .reopenClosedTab: "Reopen Closed Item"
        case .toggleSidebar: "Toggle Sidebar"
        case .goToSidebar: "Go to Sidebar"
        case .reload: "Reload Page"
        case .hardReload: "Reload Ignoring Cache"
        case .stop: "Stop Loading"
        case .back: "Back"
        case .forward: "Forward"
        case .nextTab: "Next Tab"
        case .previousTab: "Previous Tab"
        case .selectTab(let n): n == 9 ? "Last Tab" : "Tab \(n)"
        case .selectSpace(let n): n == 9 ? "Last Space" : "Space \(n)"
        case .newIncognitoWindow: "New Private Window"
        case .newLittleArc: "New Paper Plane Window"
        case .find: "Find on Page"
        case .findNext: "Find Next"
        case .findPrevious: "Find Previous"
        case .toggleInspector: "Web Inspector"
        case .zoomIn: "Zoom In"
        case .zoomOut: "Zoom Out"
        case .zoomReset: "Actual Size"
        case .reader: "Reader"
        case .addSplitPane: "Add Split View Pane"
        case .removeSplitPane: "Remove Split View Pane"
        case .showHistory: "Show All History"
        case .print: "Print"
        case .savePageAs: "Save Page As"
        case .copyURL: "Copy URL"
        case .captureRegion: "Capture Region"
        case .showLibrary: "Show Library"
        case .summarisePage: "Summarise Page"
        case .recentTabs: "Recent Tabs"
        case .recentTabsBackward: "Recent Tabs (Backward)"
        case .duplicateTab: "Duplicate Tab"
        case .pinTab: "Pin or Unpin Tab"
        case .toggleAgentPane: "Agent Pane"
        case .flipProjectSide: "Show Tabs or Agents"
        case .toggleProjectPanel: "Project Panel"
        case .searchThreads: "Search Threads"
        }
    }

    /// The menu-bar item this shortcut mirrors (its key equivalent follows the binding), if any.
    var menuTitle: String? {
        switch self {
        case .newTab: "New Tab"
        case .newNote: "New Note"
        case .tidyTabs: "Group Today Tabs"
        case .newWindow: "New Window"
        case .newIncognitoWindow: "New Private Window"
        case .newLittleArc: "New Paper Plane Window"
        case .openLocation: "Open Location…"
        case .openFile: "Open File…"
        case .reopenClosedTab: "Reopen Closed Item"
        case .closeTab: "Close Tab"
        case .closeWindow: "Close Window"
        case .savePageAs: "Save Page As…"
        case .print: "Print…"
        case .toggleSidebar: "Toggle Sidebar"
        case .goToSidebar: "Go to Sidebar"
        case .reload: "Reload Page"
        case .hardReload: "Reload Ignoring Cache"
        case .zoomIn: "Zoom In"
        case .zoomOut: "Zoom Out"
        case .zoomReset: "Actual Size"
        case .stop: "Stop Loading"
        case .back: "Back"
        case .forward: "Forward"
        case .find: "Find on Page…"
        case .findNext: "Find Next"
        case .findPrevious: "Find Previous"
        case .showHistory: "Show All History"
        case .nextTab: "Next Tab"
        case .previousTab: "Previous Tab"
        case .copyURL: "Copy URL"
        case .captureRegion: "Capture Region"
        case .showLibrary: "Library"
        case .summarisePage: "Summarise Page"
        case .duplicateTab: "Duplicate Tab"
        case .pinTab: "Pin or Unpin Tab"
        case .toggleAgentPane: "Agent Pane"
        case .flipProjectSide: "Show Tabs or Agents"
        case .toggleProjectPanel: "Project Panel"
        case .searchThreads: "Search Threads"
        // View ▸ Switch to Space ▸ Space 1 … Last Space.
        case .selectSpace(let n): n == 9 ? "Last Space" : "Space \(n)"
        default: nil
        }
    }

    /// The shipped bindings. The first combo is the one menus show.
    var defaultCombos: [KeyCombo] {
        let cmd: KeyCombo.Modifiers = .command
        let shiftCmd: KeyCombo.Modifiers = [.command, .shift]
        let optCmd: KeyCombo.Modifiers = [.command, .option]
        switch self {
        case .newTab: return [KeyCombo("t", cmd)]
        case .newNote: return [KeyCombo("n", [.control, .command])]
        case .tidyTabs: return [KeyCombo("t", [.control, .command])]
        case .newWindow: return [KeyCombo("n", cmd)]
        case .openLocation: return [KeyCombo("l", cmd)]
        case .openFile: return [KeyCombo("o", cmd)]
        case .closeTab: return [KeyCombo("w", cmd)]
        case .closeWindow: return [KeyCombo("w", shiftCmd)]
        case .reopenClosedTab: return [KeyCombo("t", shiftCmd)]
        case .newIncognitoWindow: return [KeyCombo("n", shiftCmd)]
        case .newLittleArc: return [KeyCombo("n", optCmd)]
        case .toggleInspector: return [KeyCombo("i", optCmd)]
        case .find: return [KeyCombo("f", cmd)]
        case .findNext: return [KeyCombo("g", cmd)]
        case .findPrevious: return [KeyCombo("g", shiftCmd)]
        case .zoomIn: return [KeyCombo("=", cmd), KeyCombo("=", shiftCmd)]
        case .zoomOut: return [KeyCombo("-", cmd), KeyCombo("-", shiftCmd)]
        case .zoomReset: return [KeyCombo("0", cmd)]
        case .reader: return [KeyCombo("r", shiftCmd)]
        case .showHistory: return [KeyCombo("y", cmd)]
        case .print: return [KeyCombo("p", cmd)]
        case .savePageAs: return [KeyCombo("s", shiftCmd)]
        case .copyURL: return [KeyCombo("c", shiftCmd)]
        case .captureRegion: return [KeyCombo("2", shiftCmd)]
        case .showLibrary: return [KeyCombo("l", shiftCmd)]
        case .summarisePage: return [KeyCombo("s", optCmd)]
        case .toggleSidebar: return [KeyCombo("s", cmd)]
        case .goToSidebar: return [KeyCombo("s", [.control, .command])]
        case .reload: return [KeyCombo("r", cmd)]
        case .hardReload: return [KeyCombo("r", optCmd)]
        case .stop: return [KeyCombo(".", cmd)]
        case .back: return [KeyCombo("[", cmd)]
        case .forward: return [KeyCombo("]", cmd)]
        case .nextTab: return [KeyCombo("down", optCmd)]
        case .previousTab: return [KeyCombo("up", optCmd)]
        case .recentTabs: return [KeyCombo("tab", .control)]
        case .recentTabsBackward: return [KeyCombo("tab", [.control, .shift])]
        case .duplicateTab: return []
        case .pinTab: return [KeyCombo("d", cmd)]
        case .toggleAgentPane: return [KeyCombo("a", shiftCmd)]
        case .flipProjectSide: return [KeyCombo("j", cmd)]
        case .toggleProjectPanel: return [KeyCombo("p", optCmd)]
        case .searchThreads: return [KeyCombo("f", optCmd)]
        case .addSplitPane: return [KeyCombo("=", [.control, .shift])]
        case .removeSplitPane: return [KeyCombo("-", [.control, .shift])]
        case .selectTab(let n): return [KeyCombo("\(n)", cmd)]
        // macOS's "Switch to Desktop N" (Mission Control) uses the same keys when it is on (off by default); the
        // editor says so next to the shortcut (`MacSystemShortcuts`).
        case .selectSpace(let n): return [KeyCombo("\(n)", .control)]
        }
    }
}

extension BrowserShortcut {
    /// (Basics) What the other browsers have for the same thing (Safari's ⇧⌘], Chrome's and Firefox's ⌥⌘→): works while the
    /// shortcut has its own default keys and no shortcut was given the combo. Not shown, and nobody's conflict.
    static let familiarKeys: [KeyCombo: BrowserShortcut] = [
        KeyCombo("]", [.command, .shift]): .nextTab, KeyCombo("right", [.command, .option]): .nextTab,
        KeyCombo("[", [.command, .shift]): .previousTab, KeyCombo("left", [.command, .option]): .previousTab,
    ]
}

/// Why a combo can't be given to a shortcut.
enum ShortcutBindingProblem: Equatable {
    /// No ⌘ or ⌃.
    case needsModifier
    /// macOS (or the Edit menu) owns it; the string names what it does.
    case reserved(String)
    /// Another Aere shortcut has it (the editor offers to swap).
    case conflict(BrowserShortcut)

    func message(for combo: KeyCombo) -> String {
        switch self {
        case .needsModifier:
            "\(combo.display) types text. Shortcuts need ⌘ or ⌃."
        case .reserved(let owner):
            "\(combo.display) is reserved by macOS (\(owner))."
        case .conflict(let other):
            "\(combo.display) is already \(other.title). Swap them?"
        }
    }
}

@MainActor
final class ShortcutBindings {
    static let storageKey = "aere.shortcuts.custom"
    static let didChangeNotification = Notification.Name("AereShortcutBindingsDidChange")

    /// macOS's own shortcuts and the standard Edit / app menu keys: never bindable.
    static let reserved: [KeyCombo: String] = {
        let cmd: KeyCombo.Modifiers = .command
        let shiftCmd: KeyCombo.Modifiers = [.command, .shift]
        var table: [KeyCombo: String] = [
            KeyCombo("q", cmd): "Quit", KeyCombo("h", cmd): "Hide", KeyCombo("h", [.command, .option]): "Hide Others",
            KeyCombo("m", cmd): "Minimise", KeyCombo(",", cmd): "Settings",
            KeyCombo("tab", cmd): "App Switcher", KeyCombo("tab", shiftCmd): "App Switcher",
            KeyCombo("`", cmd): "Cycle Windows", KeyCombo("`", shiftCmd): "Cycle Windows",
            KeyCombo("space", cmd): "Spotlight", KeyCombo("space", [.command, .option]): "Finder Search",
            KeyCombo("space", .control): "Input Sources", KeyCombo("space", [.control, .command]): "Emoji & Symbols",
            KeyCombo("c", cmd): "Copy", KeyCombo("v", cmd): "Paste", KeyCombo("x", cmd): "Cut",
            KeyCombo("a", cmd): "Select All", KeyCombo("z", cmd): "Undo", KeyCombo("z", shiftCmd): "Redo",
            KeyCombo("v", [.command, .option, .shift]): "Paste and Match Style",
            KeyCombo("escape", [.command, .option]): "Force Quit", KeyCombo("q", [.control, .command]): "Lock Screen",
            KeyCombo("f", [.control, .command]): "Full Screen", KeyCombo("d", [.command, .option]): "Dock",
            KeyCombo("3", shiftCmd): "Screenshot", KeyCombo("4", shiftCmd): "Screenshot",
            KeyCombo("5", shiftCmd): "Screenshot", KeyCombo("/", shiftCmd): "Help",
            KeyCombo("up", .control): "Mission Control", KeyCombo("down", .control): "App Windows",
            KeyCombo("left", .control): "Move Between Spaces", KeyCombo("right", .control): "Move Between Spaces",
        ]
        table[KeyCombo("q", [.command, .option])] = "Quit and Keep Windows"
        // (M13b QA, #229) More of macOS's own keys: Log Out, screenshots to the clipboard, the Touch Bar
        // screenshot, VoiceOver and Accessibility Shortcuts, Force Quit of the front app, and keyboard navigation
        // (⌃F1 to ⌃F8: full keyboard access, menu bar, Dock, windows, toolbar, floating window, Tab mode, status
        // menus).
        table[KeyCombo("q", shiftCmd)] = "Log Out"
        table[KeyCombo("q", [.command, .shift, .option])] = "Log Out"
        table[KeyCombo("3", [.control, .command, .shift])] = "Screenshot"
        table[KeyCombo("4", [.control, .command, .shift])] = "Screenshot"
        table[KeyCombo("6", shiftCmd)] = "Screenshot"
        table[KeyCombo("f5", cmd)] = "VoiceOver"
        table[KeyCombo("f5", [.command, .option])] = "Accessibility Shortcuts"
        table[KeyCombo("escape", [.command, .option, .shift])] = "Force Quit"
        for n in 1...8 { table[KeyCombo("f\(n)", .control)] = "Keyboard Navigation" }
        // (M13b QA, #229) Text editing in every field (address pill, Command Bar, page forms): the window takes a
        // shortcut before the field sees the key, so these would stop moving the caret.
        for key in ["left", "right", "up", "down"] {
            table[KeyCombo(key, cmd)] = "Text Editing"
            table[KeyCombo(key, shiftCmd)] = "Text Editing"
        }
        table[KeyCombo("delete", cmd)] = "Text Editing"
        return table
    }()

    private let defaults: UserDefaults
    /// Shortcuts whose combos differ from the defaults (empty = unbound).
    private(set) var overrides: [BrowserShortcut: [KeyCombo]] = [:]
    private var lookup: [KeyCombo: BrowserShortcut] = [:]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        // (M13b QA, #230) Read entry by entry, in the editor's order: a hand-edited value of the wrong type costs only
        // that entry, and thousands of unknown ids can't push a real one out (a dictionary has no stable order).
        if let stored = defaults.dictionary(forKey: Self.storageKey) {
            for shortcut in BrowserShortcut.all {
                guard let strings = stored[shortcut.id] as? [String] else { continue }
                // Keep only valid, bindable combos (a hand-edited plist can't bind ⌘Q or a bare key).
                var combos: [KeyCombo] = []
                for combo in strings.prefix(4).compactMap(KeyCombo.init(storageString:))
                where combo.hasRequiredModifier && Self.reserved[combo] == nil && !combos.contains(combo) {
                    combos.append(combo)
                }
                // An empty list means "unbound"; a list with nothing valid left keeps the defaults.
                guard strings.isEmpty || !combos.isEmpty else { continue }
                overrides[shortcut] = combos
            }
        }
        rebuildLookup()
    }

    // MARK: Reading

    func combos(for shortcut: BrowserShortcut) -> [KeyCombo] {
        (overrides[shortcut] ?? shortcut.defaultCombos).filter { lookup[$0] == shortcut }
    }

    func isCustomised(_ shortcut: BrowserShortcut) -> Bool { overrides[shortcut] != nil }

    var hasCustomisations: Bool { !overrides.isEmpty }

    func shortcut(for combo: KeyCombo) -> BrowserShortcut? { lookup[combo] }

    func shortcut(for event: NSEvent) -> BrowserShortcut? {
        guard let combo = KeyCombo(event: event), combo.hasRequiredModifier else { return nil }
        if let shortcut = lookup[combo] { return shortcut }
        return BrowserShortcut.familiarKeys[combo].flatMap { isCustomised($0) ? nil : $0 }
    }

    /// "⇧⌘T", "⌥⌘↓ or ⌃⇥", "None".
    func display(for shortcut: BrowserShortcut) -> String {
        let combos = combos(for: shortcut)
        return combos.isEmpty ? "None" : combos.map(\.display).joined(separator: " or ")
    }

    /// Nil when `combo` can be given to `shortcut` (also when it already has it).
    func problem(for combo: KeyCombo, binding shortcut: BrowserShortcut) -> ShortcutBindingProblem? {
        guard combo.hasRequiredModifier else { return .needsModifier }
        if let owner = Self.reserved[combo] { return .reserved(owner) }
        if let other = lookup[combo], other != shortcut { return .conflict(other) }
        return nil
    }

    // MARK: Changing

    /// Gives `combo` to `shortcut` (replacing its combos). With `swapping`, a shortcut that had `combo` takes
    /// `shortcut`'s previous combos instead; without it a conflict is refused. Returns the problem, if any.
    @discardableResult
    func bind(_ combo: KeyCombo, to shortcut: BrowserShortcut, swapping: Bool = false) -> ShortcutBindingProblem? {
        if let problem = problem(for: combo, binding: shortcut) {
            guard case .conflict(let other) = problem, swapping else { return problem }
            let previous = combos(for: shortcut)
            let kept = combos(for: other).filter { $0 != combo }
            store([combo], for: shortcut)
            store(kept + previous.filter { !kept.contains($0) }, for: other)
        } else {
            store([combo], for: shortcut)
        }
        changed()
        return nil
    }

    func unbind(_ shortcut: BrowserShortcut) {
        store([], for: shortcut)
        changed()
    }

    func reset(_ shortcut: BrowserShortcut) {
        guard overrides[shortcut] != nil else { return }
        overrides[shortcut] = nil
        // Take the defaults back from a shortcut that was given one (a swap); one left with nothing returns to its
        // own defaults (the lookup still gives any other override priority over them).
        for combo in shortcut.defaultCombos {
            for (other, combos) in overrides where other != shortcut && combos.contains(combo) {
                let rest = combos.filter { $0 != combo }
                if rest.isEmpty { overrides[other] = nil } else { store(rest, for: other) }
            }
        }
        changed()
    }

    func resetAll() {
        guard !overrides.isEmpty else { return }
        overrides.removeAll()
        changed()
    }

    /// (Sync) The keys as another Mac left them, for the shortcuts in `new` (nil: its own default keys). Keys that can't be bound
    /// are left out, like in a stored list.
    func apply(_ new: [BrowserShortcut: [KeyCombo]?]) {
        let old = overrides
        for (shortcut, combos) in new {
            var valid: [KeyCombo] = []
            for combo in (combos ?? []).prefix(4) where combo.hasRequiredModifier && Self.reserved[combo] == nil && !valid.contains(combo) { valid.append(combo) }
            if let combos, combos.isEmpty || !valid.isEmpty { store(valid, for: shortcut) } else { overrides[shortcut] = nil }
        }
        if overrides != old { changed() }
    }

    /// (Managing things) What one removal or reset changed: every shortcut it touched (a reset can take keys back from others),
    /// before and after. nil in `before` or `after`: its own default keys.
    struct Change {
        fileprivate var before: [BrowserShortcut: [KeyCombo]?]
        fileprivate var after: [BrowserShortcut: [KeyCombo]?]
    }

    /// Runs `body` and answers what it changed (nil: nothing), for `undo`.
    func recordingChange(_ body: () -> Void) -> Change? {
        let old = overrides
        body()
        let touched = BrowserShortcut.all.filter { old[$0] != overrides[$0] }
        guard !touched.isEmpty else { return nil }
        return Change(before: Dictionary(uniqueKeysWithValues: touched.map { ($0, old[$0]) }),
                      after: Dictionary(uniqueKeysWithValues: touched.map { ($0, overrides[$0]) }))
    }

    /// Puts all of it back. False, and nothing changes, when one of those shortcuts was changed again since, or the keys now
    /// belong to another.
    func undo(_ change: Change) -> Bool {
        for (shortcut, combos) in change.after where overrides[shortcut] != combos { return false }
        for (shortcut, combos) in change.before {
            for combo in combos ?? shortcut.defaultCombos {
                if let owner = lookup[combo], change.before[owner] == nil, overrides[owner] != nil { return false }
            }
        }
        for (shortcut, combos) in change.before { overrides[shortcut] = combos }
        changed()
        return true
    }

    private func store(_ combos: [KeyCombo], for shortcut: BrowserShortcut) {
        overrides[shortcut] = combos == shortcut.defaultCombos ? nil : combos
    }

    private func changed() {
        rebuildLookup()
        if overrides.isEmpty {
            defaults.removeObject(forKey: Self.storageKey)
        } else {
            var stored: [String: [String]] = [:]
            for (shortcut, combos) in overrides { stored[shortcut.id] = combos.map(\.storageString) }
            defaults.set(stored, forKey: Self.storageKey)
        }
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        ShortcutMenuModel.shared.bindingsDidChange()
    }

    /// Overrides claim their combos first, then defaults fill in what is still free (in `all` order), so a stored
    /// state can never give one combo to two shortcuts.
    private func rebuildLookup() {
        var table: [KeyCombo: BrowserShortcut] = [:]
        for shortcut in BrowserShortcut.all {
            for combo in overrides[shortcut] ?? [] where table[combo] == nil { table[combo] = shortcut }
        }
        for shortcut in BrowserShortcut.all where overrides[shortcut] == nil {
            for combo in shortcut.defaultCombos where table[combo] == nil { table[combo] = shortcut }
        }
        lookup = table
    }
}

/// The menu bar's view of the bindings. SwiftUI's `.commands` read `keyboardShortcut(for:)` (observing `revision`);
/// `syncMenuBar()` updates the live items at once (#141).
@MainActor
@Observable
final class ShortcutMenuModel {
    static let shared = ShortcutMenuModel()
    private(set) var revision = 0

    func keyboardShortcut(for shortcut: BrowserShortcut) -> KeyboardShortcut? {
        _ = revision
        return AereSettings.shared.shortcuts.combos(for: shortcut).first?.swiftUIShortcut
    }

    /// The bindings changed (an edit, or a new launch / test session's settings).
    func bindingsDidChange() {
        revision += 1
        syncMenuBar()
    }

    /// Sets every mirrored menu item's key equivalent from the current bindings (none: no key equivalent).
    func syncMenuBar() {
        guard let mainMenu = NSApp?.mainMenu else { return }
        var byTitle: [String: BrowserShortcut] = [:]
        for shortcut in BrowserShortcut.all { if let title = shortcut.menuTitle { byTitle[title] = shortcut } }
        let bindings = AereSettings.shared.shortcuts
        func walk(_ menu: NSMenu) {
            for item in menu.items {
                if let submenu = item.submenu {
                    walk(submenu)
                } else if let shortcut = byTitle[item.title] {
                    let combo = bindings.combos(for: shortcut).first
                    item.keyEquivalent = combo?.menuKeyEquivalent ?? ""
                    item.keyEquivalentModifierMask = combo?.modifiers.eventFlags ?? []
                }
            }
        }
        walk(mainMenu)
    }
}

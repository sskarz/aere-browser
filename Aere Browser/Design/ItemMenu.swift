//
//  ItemMenu.swift
//  Aere Browser
//
//  (Managing things, docs/design/managing-things.md) The right-click menu and the keys every item shares:
//
//  - `ItemMenu` builds the menu in the standard order: Open…, the item's own actions, Rename…, a separator, Close,
//    Delete… (always last).
//  - `ItemMenuRule` says what is wrong with any menu against that rule (the tests run it on the real menus).
//  - `ItemRowKeys` is what ⌫, Return and a double-click do on a selected row.
//

import AppKit

/// A right-click menu in the standard order, whatever order its parts are given in.
@MainActor
struct ItemMenu {
    struct Action {
        var title: String
        var identifier: String
        var isEnabled = true
        var isOn = false
        var handler: () -> Void

        init(_ title: String, _ identifier: String, isEnabled: Bool = true, isOn: Bool = false, _ handler: @escaping () -> Void) {
            self.title = title
            self.identifier = identifier
            self.isEnabled = isEnabled
            self.isOn = isOn
            self.handler = handler
        }
    }

    /// One of the item's own entries.
    enum Entry {
        case action(Action)
        case submenu(title: String, identifier: String, NSMenu)
        case separator
    }

    /// "Open", "Open in New Tab", …
    var open: [Action] = []
    /// What only this kind of item does.
    var own: [Entry] = []
    var rename: Action?
    var close: Action?
    /// "Delete…", "Remove from List", "Move to Trash". More than one only where they mean different things
    /// ("Delete from History", "Delete All from This Site"): the plainest one last.
    var delete: [Action] = []

    /// nil when there is nothing to show (AppKit then shows no menu).
    func build() -> NSMenu? {
        let menu = NSMenu()
        menu.autoenablesItems = false
        open.forEach { Self.add($0, to: menu) }
        var ownEntries = own
        while case .separator? = ownEntries.first { ownEntries.removeFirst() }
        while case .separator? = ownEntries.last { ownEntries.removeLast() }
        if !open.isEmpty, !ownEntries.isEmpty { menu.addItem(.separator()) }
        for entry in ownEntries {
            switch entry {
            case .action(let action): Self.add(action, to: menu)
            case .submenu(let title, let identifier, let submenu): menu.addSubmenu(title, identifier, submenu)
            case .separator: if menu.items.last?.isSeparatorItem == false { menu.addItem(.separator()) }
            }
        }
        if let rename { Self.add(rename, to: menu) }
        if close != nil || !delete.isEmpty, !menu.items.isEmpty { menu.addItem(.separator()) }
        if let close { Self.add(close, to: menu) }
        delete.forEach { Self.add($0, to: menu) }
        return menu.items.isEmpty ? nil : menu
    }

    private static func add(_ action: Action, to menu: NSMenu) {
        let item = menu.addAction(action.title, action.identifier, action.handler)
        item.isEnabled = action.isEnabled
        item.state = action.isOn ? .on : .off
    }
}

/// A list whose rows are only labels and buttons side by side (the Profiles and Web Apps cards): a right-click anywhere on
/// one asks for that row's menu.
final class ItemListView: FlippedView {
    /// The menu of the row at a point of this view.
    var menuForRow: ((NSPoint) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? { menuForRow?(convert(event.locationInWindow, from: nil)) }
}

/// What the rule asks of a right-click menu, read from the menu itself (so it holds for menus built without `ItemMenu`).
@MainActor
enum ItemMenuRule {
    enum Part: Int, Comparable {
        case open, own, rename, close, delete
        static func < (a: Part, b: Part) -> Bool { a.rawValue < b.rawValue }
    }

    private static let deleteWords = ["Delete", "Remove", "Move to Trash", "Forget"]
    /// "Remove from Pinned" and the like move an item; they don't delete it.
    private static let keepsTheItem = ["Remove from Pinned", "Remove from Favorites", "Remove from Split"]

    static func part(of title: String) -> Part {
        if title.hasPrefix("Rename") { return .rename }
        // "Unload Tab" is how a pinned tab closes: its page goes, its row stays.
        if title == "Close" || title.hasPrefix("Close ") || title.hasPrefix("Unload ") { return .close }
        if title == "Open" || title.hasPrefix("Open ") || title == "Restore" { return .open }
        if deleteWords.contains(where: title.hasPrefix), !keepsTheItem.contains(where: title.hasPrefix) { return .delete }
        return .own
    }

    /// Plain sentences, empty when the menu follows the rule. `needs` are the parts this kind of item must offer.
    static func problems(in menu: NSMenu, needs: Set<Part>) -> [String] {
        let shown = menu.items.filter { !$0.isHidden }
        let actions = shown.filter { !$0.isSeparatorItem }
        let parts = actions.map { part(of: $0.title) }
        var problems: [String] = []
        for need in needs.sorted() where !parts.contains(need) { problems.append("has no \(need)") }
        if parts.contains(.delete), parts.last != .delete {
            problems.append("“\(actions.last?.title ?? "")” comes after Delete; Delete is last")
        }
        if let rename = parts.firstIndex(of: .rename), let end = parts.firstIndex(where: { $0 >= .close }), rename > end {
            problems.append("Rename comes after “\(actions[end].title)”")
        }
        if let close = parts.firstIndex(of: .close), let delete = parts.firstIndex(of: .delete), close > delete {
            problems.append("Close comes after “\(actions[delete].title)”")
        }
        if let end = shown.firstIndex(where: { !$0.isSeparatorItem && part(of: $0.title) >= .close }), end > 0,
           !shown[end - 1].isSeparatorItem {
            problems.append("no separator before “\(shown[end].title)”")
        }
        return problems
    }
}

/// The keys of a selected row: ⌫ and ⌘⌫ delete it, Return renames it (opens it when it has no name to change), ⌘↓ opens
/// it, a double-click renames it.
///
/// A row or its list calls `handle(_:)` first thing in `keyDown` and `handleDoubleClick(_:)` in `mouseDown`/`mouseUp`, and
/// goes on as before when they answer false. Nothing here runs while a text field is being edited: the field has the keys.
@MainActor
struct ItemRowKeys {
    var open: (() -> Void)?
    var rename: (() -> Void)?
    var delete: (() -> Void)?

    enum Press: Equatable { case delete, rename, open }

    /// What a key press asks for (nil: not one of these keys, or this row can't do it).
    func press(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Press? {
        let held = modifiers.intersection([.command, .option, .control, .shift])
        switch keyCode {
        case 51, 117:  // ⌫, ⌦
            return (held.isEmpty || held == .command) && delete != nil ? .delete : nil
        case 36, 76:  // Return, Enter
            guard held.isEmpty else { return nil }
            return rename != nil ? .rename : open != nil ? .open : nil
        case 125:  // ⌘↓
            return held == .command && open != nil ? .open : nil
        default:
            return nil
        }
    }

    /// True when the press was one of the row's keys. A held-down key counts once (⌫ held never empties a list).
    func handle(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, let press = press(keyCode: event.keyCode, modifiers: event.modifierFlags) else { return false }
        guard !event.isARepeat else { return true }
        switch press {
        case .delete: delete?()
        case .rename: rename?()
        case .open: open?()
        }
        return true
    }

    /// True when `event` was the second click of a plain double-click and the row can be renamed.
    func handleDoubleClick(_ event: NSEvent) -> Bool {
        guard event.clickCount == 2, let rename,
              event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return false }
        rename()
        return true
    }
}

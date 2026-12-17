//
//  ManagedItems.swift
//  Aere Browser
//
//  (Managing things, docs/design/managing-things.md) Every kind of thing a person can make in Aere, or that Aere or an
//  agent makes for them, and how it is found, made, opened, renamed, closed and removed. What a person doesn't manage
//  (an internal cache) is in `ManagedItems.notManaged` with the reason.
//
//  `tools/check-managed-items.sh` fails when a stored table, sidebar row kind, Library section or list row has no entry
//  here; `ManagedItemsUnitTests` checks every entry against the rule.
//

import Foundation

/// Where the app shows or keeps a kind of item. The check script reads these off the source: write them as literals.
nonisolated enum ManagedSource: Hashable, Sendable {
    /// A SQLite table (`CREATE TABLE` in Persistence).
    case table(String)
    /// A case of `SidebarView.Row.Kind` or `SidebarItemKind`.
    case sidebarRow(String)
    /// A case of `LibrarySection`.
    case library(String)
    /// A row, cell or tile type of a list: "AddressRowView", or "<File name>.Row" for a plain nested `Row`.
    case row(String)
}

/// What a person needs to be able to do with an item. `rename` is also changing what it says (a password, a rule).
/// `undo` is the shared Undo toast or, where nothing can bring the item back, the shared confirm.
nonisolated enum ManagedNeed: String, CaseIterable, Sendable {
    case find, open, rename, close, remove, undo, menu, keys
}

/// How an item can be taken away.
nonisolated enum ManagedRemoval: Equatable, Sendable {
    /// At once, with the shared Undo toast.
    case undo
    /// After `ItemDeleteConfirm`, because it can't be taken back: why.
    case confirm(because: String)
    /// After Touch ID, then at once with Undo (passwords).
    case touchID
    /// At once and with no toast, because nothing is lost: why. The unit test lists every item that may say this.
    case nothingLost(because: String)
}

/// Something the rule asks for that isn't there yet.
nonisolated struct ManagedGap: Equatable, Sendable {
    var need: ManagedNeed
    /// The part of the fix it belongs to (docs/design/managing-things-audit.md: 2 sidebar, 3 Library, 4 Settings, 5 agents).
    var part: Int
    /// The row of the audit, as written there.
    var auditRow: String
}

nonisolated struct ManagedItem: Sendable {
    /// "Folder", as the person reads it.
    var name: String
    var found: String
    var made: String
    /// nil: it has nothing to open (or, with a gap, it can't be opened yet). The same for the next two.
    var opened: String?
    /// nil: it has no name of its own.
    var renamed: String?
    /// nil: it can't be open.
    var closed: String?
    var removed: String
    var removal: ManagedRemoval
    /// Where the app's source has it. Each table and row type belongs to exactly one entry.
    var sources: [ManagedSource]
    /// Why `sources` is empty: kept in a file or the Keychain, or drawn with another item's row.
    var noSource: String? = nil
    /// Why a right-click menu and ⌫ / Return make no sense for it: it is a window, or a line with one button.
    var noRow: String? = nil
    var gaps: [ManagedGap] = []

    func hasGap(_ need: ManagedNeed) -> Bool { gaps.contains { $0.need == need } }
}

/// A table or row that isn't something a person manages: why.
nonisolated struct NotManaged: Sendable {
    var source: ManagedSource
    var reason: String
}

/// The entries are in ManagedItems+Sidebar, +Library, +Settings, +Agents and +NotManaged.swift.
nonisolated enum ManagedItems {
    static let all: [ManagedItem] = sidebar + library + settings + agents
    static let notManaged: [NotManaged] = notManagedTables + notManagedRows
}

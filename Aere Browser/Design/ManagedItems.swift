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

/// What a person needs to be able to do with an item.
nonisolated enum ManagedNeed: String, CaseIterable, Sendable {
    case find, open, rename, close, remove, undo, menu, keys
}

/// How an item can be taken away.
nonisolated enum ManagedRemoval: Equatable, Sendable {
    /// At once, with the shared Undo toast.
    case undo
    /// After `ItemDeleteConfirm`, because it can't be taken back: why.
    case confirm(because: String)
    /// After Touch ID (passwords).
    case touchID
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
    /// nil: it has nothing to open.
    var opened: String?
    /// nil: it has no name of its own.
    var renamed: String?
    /// nil: it can't be open.
    var closed: String?
    var removed: String
    var removal: ManagedRemoval
    var sources: [ManagedSource]
    var gaps: [ManagedGap] = []

    func hasGap(_ need: ManagedNeed) -> Bool { gaps.contains { $0.need == need } }
}

/// A table or row that isn't something a person manages: why.
nonisolated struct NotManaged: Sendable {
    var source: ManagedSource
    var reason: String
}

nonisolated enum ManagedItems {
    static let all: [ManagedItem] = []
    static let notManaged: [NotManaged] = []
}

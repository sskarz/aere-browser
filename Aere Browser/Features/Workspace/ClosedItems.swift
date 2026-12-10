//
//  ClosedItems.swift
//  Aere Browser
//
//  (Easel canvas round) One stack of what a window closed, newest last: ⇧⌘T ("Reopen Closed Item") brings back the
//  most recent entry of ANY kind, in the order they were closed. Per window, in memory only (an incognito window has
//  its own stack and never saves anything). Closing never needs to know how an item comes back: each case says so
//  here and `BrowserWindowController.reopen(_:)` runs it.
//
//  Notes (M14) use the same two cases as Easels: a Today note is archived on close (`archivedNote`, restored with
//  its text through `Workspace.restoreArchivedNote`), a Pinned note is only unloaded (`pinnedNote`, reselected).
//  `BrowserWindowController.closeTab(id:)` is the one place that pushes (⌘W, ×, the row's Close / Archive / Unload);
//  incognito windows refuse notes, so they never push one.
//
//  Adding a kind: add a case, push it from the place that closes it, and handle it in
//  `BrowserWindowController.reopen(_:)` (return false when it can't come back any more, so the next entry is tried).
//

import Foundation

/// What can be reopened. Plain values (ids and addresses), so a stale entry can be skipped when it no longer applies.
enum ClosedItem: Equatable {
    /// A Today tab: reopens as a new tab of that address at the top of Today.
    case tab(url: URL)
    /// A Today Easel, archived when it closed: restored from the archive with its drawing, pictures and undo.
    case archivedEasel(id: UUID)
    /// A Pinned Easel closed in this window (its canvas freed; the row and the drawing stay): reopening selects it.
    case pinnedEasel(id: UUID)
    /// (M14) A Today note, archived when it closed: restored from the archive with its text.
    case archivedNote(id: UUID)
    /// (M14) A Pinned note closed in this window (its editor freed; the row and the text stay): reopening selects it.
    case pinnedNote(id: UUID)
}

struct ClosedItemsStack: Equatable {
    /// Oldest first. (Separate profiles) Each entry remembers the profile it was closed in: ⇧⌘T only brings back
    /// what was closed in the profile of the Space in front, so a tab or drawing of one profile never opens in
    /// another. Entries of the other profiles wait until you are back in theirs.
    private var entries: [(item: ClosedItem, profileID: UUID?)] = []
    static let limit = 50

    static func == (lhs: ClosedItemsStack, rhs: ClosedItemsStack) -> Bool {
        lhs.entries.count == rhs.entries.count
            && zip(lhs.entries, rhs.entries).allSatisfy { $0.item == $1.item && $0.profileID == $1.profileID }
    }

    var items: [ClosedItem] { entries.map(\.item) }
    var isEmpty: Bool { entries.isEmpty }
    var count: Int { entries.count }

    mutating func push(_ item: ClosedItem, profileID: UUID? = nil) {
        entries.append((item, profileID))
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
    }

    /// The most recently closed entry, removed.
    mutating func pop() -> ClosedItem? { entries.popLast()?.item }

    /// The most recently closed entry of `profileID` (entries pushed without a profile belong to every profile),
    /// removed.
    mutating func pop(profileID: UUID) -> ClosedItem? {
        guard let index = entries.lastIndex(where: { $0.profileID == nil || $0.profileID == profileID }) else { return nil }
        return entries.remove(at: index).item
    }

    /// Drops entries that can't come back (an Easel that was deleted, say).
    mutating func removeAll(where shouldRemove: (ClosedItem) -> Bool) { entries.removeAll { shouldRemove($0.item) } }

    /// Drops what a deleted profile closed.
    mutating func removeAll(profileID: UUID) { entries.removeAll { $0.profileID == profileID } }

    /// The web addresses of the closed tabs, oldest first.
    var tabURLs: [URL] {
        items.compactMap { if case .tab(let url) = $0 { url } else { nil } }
    }
}

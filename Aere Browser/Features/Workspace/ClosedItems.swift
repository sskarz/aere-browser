//
//  ClosedItems.swift
//  Aere Browser
//
//  (Easel canvas round) One stack of what a window closed, newest last: ⇧⌘T ("Reopen Closed Item") brings back the
//  most recent entry of ANY kind, in the order they were closed. Per window, in memory only (an incognito window has
//  its own stack and never saves anything). Closing never needs to know how an item comes back: each case says so
//  here and `WindowTabs.reopen(_:)` runs it.
//
//  Notes (M14) use the same two cases as Easels: a Today note is archived on close (`archivedNote`, restored with
//  its text through `Workspace.restoreArchivedNote`), a Pinned note is only unloaded (`pinnedNote`, reselected).
//  `WindowTabs.close(_:)` is the one place that pushes (⌘W, ×, the row's Close / Archive / Unload);
//  incognito windows refuse notes, so they never push one.
//
//  Whatever is deleted (`WindowTabs.delete(_:)`: a folder with its contents, a pinned tab, a favorite, a note, a Sketchbook)
//  pushes `.deleted`, so ⇧⌘T brings it back (as the Undo button on its notice does).
//
//  (Owner 2026-12-16) Clear Browsing Data with history empties it too, of the profile and for the time that is cleared
//  (`clear(since:)`). A note or a Sketchbook is no browsing history: it stays.
//
//  Adding a kind: add a case, say in `withoutPages` whether it is browsing history, push it from the place that closes it, and handle it in
//  `WindowTabs.reopen(_:)` (return false when it can't come back any more, so the next entry is tried).
//

import Foundation

/// What can be reopened. Plain values (ids and addresses), so a stale entry can be skipped when it no longer applies.
enum ClosedItem: Equatable {
    /// A Today tab: reopens as a new tab of that address at the top of Today, or, when it sat in a folder (`spot`),
    /// back in that folder at the same place. (Playtest 2026-12-12) `history` is the tab's WebKit interaction state
    /// (its back / forward list, as Duplicate and the archive keep it), so Back still works after ⇧⌘T. `name`: what the person called
    /// it (Rename Tab…).
    case tab(url: URL, spot: ClosedTabSpot? = nil, history: Data? = nil, name: String? = nil)
    /// A Today Easel, archived when it closed: restored from the archive with its drawing, pictures and undo.
    case archivedEasel(id: UUID)
    /// A Pinned Easel closed in this window (its canvas freed; the row and the drawing stay): reopening selects it.
    case pinnedEasel(id: UUID)
    /// (M14) A Today note, archived when it closed: restored from the archive with its text.
    case archivedNote(id: UUID)
    /// (M14) A Pinned note closed in this window (its editor freed; the row and the text stay): reopening selects it.
    case pinnedNote(id: UUID)
    /// (Managing things) A Today tab put in the archive (Archive Tab): out of it again, back in the folder it sat in (`spot`)
    /// or at the top of Today.
    case archivedTab(id: UUID, spot: ClosedTabSpot? = nil)
    /// A folder (with everything in it), a pinned tab, a favorite, a note or a Sketchbook that was deleted: it comes back
    /// where it was.
    case deleted(DeletedItem)

    /// What is left of it once browsing history is cleared: nil for pages, a note or a Sketchbook as it is.
    var withoutPages: ClosedItem? {
        switch self {
        case .tab, .archivedTab: nil
        case .archivedEasel, .pinnedEasel, .archivedNote, .pinnedNote: self
        case .deleted(let deleted): deleted.withoutPages.map { .deleted($0) }
        }
    }
}

struct ClosedItemsStack: Equatable {
    /// Oldest first. (Separate profiles) Each entry remembers the profile it was closed in: ⇧⌘T only brings back
    /// what was closed in the profile of the Space in front, so a tab or drawing of one profile never opens in
    /// another. Entries of the other profiles wait until you are back in theirs.
    typealias Entry = (item: ClosedItem, profileID: UUID?, closedAt: Date)
    private var entries: [Entry] = []
    static let limit = 50
    /// (Playtest review) Only the newest closed tabs keep their back / forward list (it can be large); older ones keep
    /// their address and reopen without it.
    static let historyLimit = 10

    static func == (lhs: ClosedItemsStack, rhs: ClosedItemsStack) -> Bool {
        lhs.entries.count == rhs.entries.count
            && zip(lhs.entries, rhs.entries).allSatisfy { $0.item == $1.item && $0.profileID == $1.profileID }
    }

    var items: [ClosedItem] { entries.map(\.item) }
    var isEmpty: Bool { entries.isEmpty }
    var count: Int { entries.count }

    mutating func push(_ item: ClosedItem, profileID: UUID? = nil, at date: Date = Date()) {
        entries.append((item, profileID, date))
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
        var kept = 0
        for index in entries.indices.reversed() {
            guard case .tab(let url, let spot, .some, let name) = entries[index].item else { continue }
            kept += 1
            if kept > Self.historyLimit { entries[index].item = .tab(url: url, spot: spot, history: nil, name: name) }
        }
    }

    /// The most recently closed entry of `profileID` (entries pushed without a profile belong to every profile),
    /// removed. What still has a place belongs to the profile of that place (`currentProfile`): a deleted folder to its
    /// Space's, a pinned note or Sketchbook to its row's. Either may have changed since it was closed.
    mutating func pop(profileID: UUID, currentProfile: (ClosedItem) -> UUID? = { _ in nil }) -> Entry? {
        lastIndex(profileID: profileID, currentProfile: currentProfile).map { entries.remove(at: $0) }
    }

    /// What `pop` would take.
    func last(profileID: UUID, currentProfile: (ClosedItem) -> UUID? = { _ in nil }) -> Entry? {
        lastIndex(profileID: profileID, currentProfile: currentProfile).map { entries[$0] }
    }

    private func lastIndex(profileID: UUID, currentProfile: (ClosedItem) -> UUID?) -> Int? {
        entries.lastIndex { entry in
            guard let profile = currentProfile(entry.item) ?? entry.profileID else { return true }
            return profile == profileID
        }
    }

    /// The pages of `profileID` closed at or after `since` (nil: all) go. A page is in the history of the profile it was closed
    /// in, also when its Space belongs to another one by now.
    mutating func clear(profileID: UUID, since: Date?) {
        entries = entries.compactMap { entry in
            guard entry.profileID ?? profileID == profileID, since.map({ entry.closedAt >= $0 }) ?? true
            else { return entry }
            return entry.item.withoutPages.map { ($0, entry.profileID, entry.closedAt) }
        }
    }

    /// The web addresses of the closed tabs, oldest first.
    var tabURLs: [URL] {
        items.compactMap { if case .tab(let url, _, _, _) = $0 { url } else { nil } }
    }
}

/// Where a closed Today tab sat inside a folder, so ⇧⌘T puts it back in that folder at the same place
/// (`Workspace.reopenTab(url:at:in:)`, which also brings back a folder that went because it emptied). Plain values: if
/// the folder moved to Pinned or was removed on purpose, the tab comes back at the top of Today as any closed tab does.
struct ClosedTabSpot: Equatable {
    /// The closed tab's own id: it comes back under it, so the spots of tabs closed around it still find it.
    var itemID: UUID
    var spaceID: UUID
    var folderID: UUID
    /// Its position in the folder when it closed (a fallback when both neighbours are gone).
    var index: Int
    /// The rows right before and after it in the folder: it goes back between them when they are still there.
    var previousID: UUID?
    var nextID: UUID?
}

/// A deleted row of the sidebar: a folder and everything that was in it (the folder first and parents before children), or
/// one pinned tab, favorite, note or Sketchbook. Undo or ⇧⌘T can put it all back (`Workspace.restoreDeleted`).
struct DeletedItem: Equatable {
    struct Row: Equatable {
        /// Where the item sat, with a tab's back/forward list.
        var record: SidebarItemRecord
        /// A pinned tab, an Easel or a note whose row went to the archive (it comes back out of there).
        var archived: Bool
        /// (Review) With no store (incognito windows) nothing is archived: the Easel's drawing or the note's text is
        /// kept here instead, so Undo brings it back whole.
        var easel: EaselRecord? = nil
        var note: NoteRecord? = nil
    }
    private(set) var rows: [Row]
    /// When it was deleted: an archive row written after that (the tab was restored and archived again) is not the
    /// folder's any more.
    var deletedAt = Date()
    /// `ClearedLog.mark` when it was deleted: what is cleared after that doesn't come back with it.
    var clearedMark = 0
    /// Agent tabs were in it that aren't kept in `rows`: with nothing else in it, it wasn't an empty folder.
    var leftOutAgentTabs = false
    /// What the sidebar called it (a tab's own name, not its page's title).
    var title: String
    /// The feeds of the Feed Folders in it.
    var feeds: [LiveFolderBackup] = []

    /// Only its notes and Sketchbooks, in the folders they sat in. Nil: there are none.
    var withoutPages: DeletedItem? {
        let parents = Dictionary(uniqueKeysWithValues: rows.map { ($0.record.id, $0.record.parentID) })
        var kept: Set<UUID> = []
        for row in rows where row.record.kind == .note || row.record.kind == .easel {
            var next: UUID? = row.record.id
            while let id = next, let parent = parents[id], kept.insert(id).inserted { next = parent }
        }
        guard !kept.isEmpty else { return nil }
        var left = self
        left.rows.removeAll { !kept.contains($0.record.id) }
        left.feeds = feeds.filter { kept.contains($0.folderID) }.map(\.withoutPages)
        return left
    }

    var id: UUID { rows[0].record.id }
    var kind: SidebarItemKind { rows[0].record.kind }
    /// The tabs, Easels and notes that were in it, at any depth.
    var contentCount: Int { rows.filter { $0.record.kind != .folder }.count }
    /// Whether everything in it was a tab (the notice can say "tabs" instead of "items").
    var holdsOnlyTabs: Bool { rows.dropFirst().allSatisfy { $0.record.kind == .tab || $0.record.kind == .folder } }

    /// Plain words for what went: "Deleted “Trips”", "Deleted “Trips” and 1 tab", "Deleted “Work” and 5 items".
    var deletedMessage: String {
        let name = title.isEmpty ? (kind == .folder ? "Folder" : kind == .tab ? "Tab" : kind == .note ? "Note" : "Sketchbook") : title
        let count = contentCount
        guard kind == .folder, count > 0 else { return "Deleted “\(name)”" }
        let noun = holdsOnlyTabs ? (count == 1 ? "tab" : "tabs") : (count == 1 ? "item" : "items")
        return "Deleted “\(name)” and \(count) \(noun)"
    }
}

//
//  WorkspaceTidy.swift
//  Aere Browser
//
//  (M16b) What Tidy Tabs does to the sidebar, on the Workspace: which Today tabs may be tidied, a stamp of the Today
//  structure (to notice that it changed while the model worked), the apply that creates / reuses / removes Today folders
//  and moves tabs between them, the exact rollback when the apply fails part way, and the undo.
//
//  Only the rows' parent and order change. A tab keeps its `SidebarItem` and its web view (nothing is closed, reloaded or
//  recreated), the selection is untouched, and Pinned, Favorites, Easels, Notes, split panes and empty tabs stay where
//  they are.
//

import Foundation

/// One Today tab Tidy Tabs may move.
struct TidyCandidate {
    let item: SidebarItem
    /// What the model sees (a temporary id, title, host, and the Today folder's name).
    let tab: TidyTab
}

/// Where every Today row of a Space is (id, parent, order) plus the split panes. Equal stamps = nothing moved.
struct TidyStamp: Equatable {
    struct Row: Equatable, Hashable {
        let id: UUID
        let parentID: UUID?
        let sortOrder: Int
    }
    let spaceID: UUID
    let profileID: UUID
    let rows: Set<Row>
    let splitItemIDs: Set<UUID>
}

/// What an apply changed, enough to put everything back exactly.
struct TidyUndoRecord {
    let spaceID: UUID
    /// Every Today row of the Space before: parent, order.
    fileprivate let before: [UUID: (parentID: UUID?, sortOrder: Int)]
    fileprivate let expandedBefore: [UUID: Bool]
    /// Folders the tidy created (removed again by an undo) and removed (put back).
    fileprivate let createdFolderIDs: [UUID]
    /// (Ink Threads) The folders the tidy made (their names are written in as they appear).
    var createdFolders: [UUID] { createdFolderIDs }
    fileprivate let removedFolders: [SidebarItem]
    /// The structure right after the apply (an undo needs it unchanged).
    let after: TidyStamp
    let groupCount: Int
    let groupedCount: Int
}

enum TidyApplyError: Error, Equatable {
    case spaceGone
    /// A test fault (see `Workspace.tidyFaultStep`).
    case injectedFault
}

extension Workspace {
    // MARK: Candidates

    /// The Today tabs of `space` a tidy may move, in sidebar order, with the ids the model gets (t0, t1, …). Left out:
    /// Easels and Notes, tabs in a Split View, tabs with no address (a new tab) or `about:` pages. Pinned tabs and
    /// Favorites aren't Today items. Never wakes a tab. `excluding`: tabs the sidebar shows elsewhere than in Today (the
    /// "Agent tabs" folder), which would leave the group they went into looking empty.
    func tidyCandidates(in space: Space, excluding: Set<UUID> = []) -> [TidyCandidate] {
        guard !isIncognito || isPractice else { return [] }
        let split = Set(splitGroups.filter { $0.spaceID == space.id }.flatMap(\.itemIDs))
        var result: [TidyCandidate] = []
        for entry in todayTree(in: space, visibleOnly: false) {
            let item = entry.item
            guard item.kind == .tab, !split.contains(item.id), !excluding.contains(item.id) else { continue }
            let url = item.tab?.state.url ?? item.url
            guard let url, let scheme = url.scheme?.lowercased(), scheme != "about", !url.absoluteString.isEmpty else { continue }
            let title = item.tab.map { $0.state.title.isEmpty ? item.title : $0.state.title } ?? item.title
            let folder = entry.depth > 0 ? item.parentID.flatMap { items[$0]?.title } : nil
            result.append(TidyCandidate(item: item, tab: TidyTab(id: "t\(result.count)", title: title, url: url, group: folder)))
        }
        return result
    }

    /// Today rows of `space` (folders included), whatever their kind.
    private func todayRows(of space: Space) -> [SidebarItem] {
        items.values.filter { $0.section == .today && $0.spaceID == space.id }
    }

    func tidyStamp(for space: Space) -> TidyStamp {
        TidyStamp(spaceID: space.id, profileID: space.profileID,
                  rows: Set(todayRows(of: space).map { TidyStamp.Row(id: $0.id, parentID: $0.parentID, sortOrder: $0.sortOrder) }),
                  splitItemIDs: Set(splitGroups.filter { $0.spaceID == space.id }.flatMap(\.itemIDs)))
    }

    /// True while `stamp`'s Space still exists with the same profile and the same Today structure.
    func tidyStampIsCurrent(_ stamp: TidyStamp) -> Bool {
        guard let space = space(stamp.spaceID), space.profileID == stamp.profileID else { return false }
        return tidyStamp(for: space) == stamp
    }

    // MARK: Apply

    /// Puts the plan into Today. `groups` are the model's groups (name and the item ids), in order; `ungrouped` are the
    /// other candidate tabs. A Today folder whose name matches a group (case-insensitive) is reused, the rest are created,
    /// and Today folders left empty are removed. Order: the groups' folders first (the model's order), then everything
    /// else as it was. Throws (and restores everything exactly) when something goes wrong part way.
    @discardableResult
    func applyTidy(groups: [(name: String, itemIDs: [UUID])], ungrouped: [UUID], candidateIDs: Set<UUID>,
                   in space: Space) throws -> TidyUndoRecord {
        guard self.space(space.id) != nil else { throw TidyApplyError.spaceGone }
        let rows = todayRows(of: space)
        var before: [UUID: (parentID: UUID?, sortOrder: Int)] = [:]
        for row in rows { before[row.id] = (row.parentID, row.sortOrder) }
        var expandedBefore: [UUID: Bool] = [:]
        for row in rows where row.kind == .folder { expandedBefore[row.id] = row.isExpanded }
        let oldTop = children(section: .today, parentID: nil, spaceID: space.id, profileID: space.profileID)
        let oldChildren: [UUID: [SidebarItem]] = Dictionary(uniqueKeysWithValues: oldTop.filter { $0.kind == .folder }.map {
            ($0.id, children(section: .today, parentID: $0.id, spaceID: space.id, profileID: space.profileID))
        })

        // Which folder takes which group.
        var reusable = oldTop.filter { $0.kind == .folder }
        var created: [SidebarItem] = []
        var folderForGroup: [SidebarItem] = []
        for group in groups {
            if let at = reusable.firstIndex(where: { $0.title.caseInsensitiveCompare(group.name) == .orderedSame }) {
                folderForGroup.append(reusable.remove(at: at))
            } else {
                let folder = SidebarItem(profileID: space.profileID, spaceID: space.id, section: .today, kind: .folder, title: group.name)
                created.append(folder)
                folderForGroup.append(folder)
            }
        }
        let used = Set(folderForGroup.map(\.id))
        let grouped = Set(groups.flatMap(\.itemIDs))

        // The new tree: [(item, parent)] in order.
        var layout: [(item: SidebarItem, parentID: UUID?)] = []
        var removed: [SidebarItem] = []
        for (index, group) in groups.enumerated() {
            let folder = folderForGroup[index]
            layout.append((folder, nil))
            for id in group.itemIDs { if let item = items[id] { layout.append((item, folder.id)) } }
            // What the folder already held and the tidy doesn't move stays inside, after the group's tabs.
            for kept in oldChildren[folder.id] ?? [] where !candidateIDs.contains(kept.id) { layout.append((kept, folder.id)) }
        }
        let ungroupedFromFolders = ungrouped.filter { id in items[id]?.parentID != nil }
        var placedUngrouped = Set<UUID>()
        for entry in oldTop {
            if entry.kind == .folder {
                if used.contains(entry.id) { continue }
                let kept = (oldChildren[entry.id] ?? []).filter { !candidateIDs.contains($0.id) }
                if kept.isEmpty { removed.append(entry) } else {
                    layout.append((entry, nil))
                    for child in kept { layout.append((child, entry.id)) }
                }
                // Tabs that left this folder for the top level take its place.
                for child in oldChildren[entry.id] ?? [] where ungroupedFromFolders.contains(child.id) {
                    layout.append((child, nil))
                    placedUngrouped.insert(child.id)
                }
            } else if !grouped.contains(entry.id) {
                layout.append((entry, nil))
            }
        }
        for id in ungrouped where !placedUngrouped.contains(id) && !layout.contains(where: { $0.item.id == id }) {
            if let item = items[id] { layout.append((item, nil)) }
        }

        // Apply in memory, step by step; a fault rolls everything back.
        func restore() {
            for folder in created { tidySetItem(folder.id, nil) }
            for folder in removed { tidySetItem(folder.id, folder) }
            for row in rows {
                if let old = before[row.id] { row.parentID = old.parentID; row.sortOrder = old.sortOrder }
                if let expanded = expandedBefore[row.id] { row.isExpanded = expanded }
            }
        }
        do {
            for folder in created { tidySetItem(folder.id, folder) }
            for folder in removed { tidySetItem(folder.id, nil) }
            var counters: [UUID?: Int] = [:]
            var step = 0
            for entry in layout {
                if tidyFaultStep == step { throw TidyApplyError.injectedFault }
                step += 1
                let order = counters[entry.parentID, default: 0]
                counters[entry.parentID] = order + 1
                entry.item.parentID = entry.parentID
                entry.item.sortOrder = order
                if entry.item.kind == .folder, used.contains(entry.item.id) { entry.item.isExpanded = true }
            }
            if tidyFaultStep == step { throw TidyApplyError.injectedFault }
        } catch {
            restore()
            notify()
            throw error
        }
        let changed = layout.map(\.item)
        save(changed)
        if !removed.isEmpty { store?.deleteItems(removed.map(\.id)) }
        notify()
        let record = TidyUndoRecord(spaceID: space.id, before: before, expandedBefore: expandedBefore,
                                    createdFolderIDs: created.map(\.id), removedFolders: removed, after: tidyStamp(for: space),
                                    groupCount: groups.count, groupedCount: grouped.count)
        return record
    }

    // MARK: Undo

    /// Puts Today back exactly as it was before the apply. False (nothing changed) when the Today structure isn't the one
    /// the apply left: a tab was opened, closed or moved since.
    @discardableResult
    func undoTidy(_ record: TidyUndoRecord) -> Bool {
        guard tidyStampIsCurrent(record.after), let space = space(record.spaceID) else { return false }
        for folder in record.removedFolders { tidySetItem(folder.id, folder) }
        var changed: [SidebarItem] = []
        for (id, old) in record.before {
            guard let row = items[id] else { continue }
            row.parentID = old.parentID
            row.sortOrder = old.sortOrder
            if let expanded = record.expandedBefore[id] { row.isExpanded = expanded }
            changed.append(row)
        }
        for id in record.createdFolderIDs { tidySetItem(id, nil) }
        // Folders first: one the tidy removed has no row any more, and a tab saved before the folder it goes back into is
        // refused by the database (its parent must exist), and the whole save with it.
        save(changed.filter { $0.kind == .folder } + changed.filter { $0.kind != .folder })
        if !record.createdFolderIDs.isEmpty { store?.deleteItems(record.createdFolderIDs) }
        _ = space
        notify()
        return true
    }
}

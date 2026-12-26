//
//  WindowTabs.swift
//  Aere Browser
//
//  What one window shows and can bring back: its Space, its selected item and what ⇧⌘T reopens. No views and no
//  WebKit, so it can be driven by unit tests; `BrowserWindowController` draws what it says.
//

import Foundation

/// The window's side of `WindowTabs`: what has to happen on screen around a change.
@MainActor
protocol WindowTabsHost: AnyObject {
    /// `itemID` is about to stop being the selection (an open note saves what was typed).
    func windowTabs(_ tabs: WindowTabs, willLeave itemID: UUID)
    /// Select an item ⇧⌘T brought back, and show it.
    func windowTabs(_ tabs: WindowTabs, showReopened itemID: UUID)
    /// ⇧⌘T is about to bring a deleted folder back.
    func windowTabs(_ tabs: WindowTabs, willRestoreDeleted id: UUID)
    /// Undo or ⇧⌘T put a deleted item in a Space that isn't in front: its own is gone.
    func windowTabs(_ tabs: WindowTabs, putBack id: UUID, in space: Space)
    /// `closedItems` changed (the menu's Reopen Closed Item).
    func windowTabsClosedItemsDidChange(_ tabs: WindowTabs)
}

@MainActor
final class WindowTabs {
    let workspace: Workspace
    weak var host: WindowTabsHost?

    private(set) var currentSpaceID: UUID
    private(set) var selectedItemID: UUID?
    /// (Easel canvas round) What this window closed, newest last: ⇧⌘T reopens the latest of any kind.
    private(set) var closedItems = ClosedItemsStack()
    /// The history was cleared (what else remembers its pages for a moment forgets them).
    var didClearPages: (() -> Void)?

    /// (M17) The selection is shown without its page for now: the app opens links first, then calls `wakeSelection`.
    private var waitsToWake = false

    var currentSpace: Space { workspace.space(currentSpaceID) ?? workspace.defaultSpace }
    var selectedTab: BrowserTabHandle? {
        selectedItemID.flatMap { workspace.items[$0] }.flatMap { workspace.tab(for: $0) }
    }

    /// Starts on `spaceID` with the item it had selected. Only the selected tab loads; the rest stay unloaded until selected.
    /// (M17) Not even that one while the app opens links first (`wakesSelection: false`).
    init(workspace: Workspace, spaceID: UUID? = nil, wakesSelection: Bool = true) {
        self.workspace = workspace
        let space = spaceID.flatMap(workspace.space(_:)) ?? workspace.defaultSpace
        currentSpaceID = space.id
        if let saved = space.selectedItemID, canShow(saved) {
            selectedItemID = saved
            if wakesSelection { selectedTab?.wake() } else { waitsToWake = true }
        }
        workspace.setLastSpace(currentSpaceID)
        workspace.register(self)
    }

    // MARK: Selection

    /// The item exists, can be selected and is in the sidebar of the current Space.
    func canShow(_ id: UUID) -> Bool {
        workspace.items[id].map { $0.isSelectable && workspace.isItem($0, visibleIn: currentSpace) } ?? false
    }

    /// Selects an item of this Space (Today, pinned or favorite), waking its tab if it is unloaded.
    @discardableResult
    func select(_ id: UUID) -> Bool {
        guard canShow(id), let item = workspace.items[id] else { return false }
        if selectedItemID != id { noteLeavingSelection() }
        // (M16b QA, #711) A tab selected inside a collapsed Today folder (⌃Tab, a closed neighbour, ⌘1…9) opens the folder:
        // the selected row is never hidden.
        if item.section == .today, let parentID = item.parentID, let folder = workspace.items[parentID], folder.kind == .folder,
           !folder.isExpanded {
            workspace.setFolderExpanded(parentID, true)
        }
        selectedItemID = id
        waitsToWake = false
        workspace.noteActivity(id)
        workspace.setSelectedItem(id, in: currentSpace)
        workspace.tab(for: item)?.wake()
        return true
    }

    /// Shows a restored selection without loading its page (the app is opening links into this window first).
    func selectWithoutWaking(_ id: UUID) {
        selectedItemID = id
        waitsToWake = true
        workspace.setSelectedItem(id, in: currentSpace)
    }

    /// Loads the selected tab's page if it isn't loaded.
    func wakeSelection() {
        waitsToWake = false
        selectedTab?.wake()
    }

    /// The window leaves the screen for a while (`KeepWorking`): its selection stays, without its page until `wakeSelection`.
    func letSelectionSleep() { waitsToWake = true }

    /// The window lets go of its tabs (they stay in the Workspace).
    func deselect() {
        selectedItemID = nil
    }

    /// The idle clocks (hibernation, archive) start when you leave a tab, not when you entered it: a tab read
    /// for an hour mustn't hibernate the moment you switch away.
    func noteLeavingSelection() {
        guard let selectedItemID else { return }
        workspace.noteActivity(selectedItemID)
        host?.windowTabs(self, willLeave: selectedItemID)
    }

    /// Moves the selection, saved as the Space's own.
    private func moveSelection(to id: UUID?) {
        selectedItemID = id
        workspace.setSelectedItem(id, in: currentSpace)
    }

    /// Loads what the selection moved to, after a close or a switch.
    private func wakeNewSelection() {
        guard let selectedItemID else { return }
        workspace.noteActivity(selectedItemID)
        wakeSelection()
    }

    /// What a Space shows when it remembers no selection: its first Today item, rather one in sight than one in a closed
    /// folder.
    private func firstSelection(in space: Space) -> UUID? {
        workspace.todayTree(in: space).first { $0.item.isSelectable }?.item.id ?? workspace.todayItems(in: space).first?.id
    }

    /// What is selected once `item` is closed: the pane that takes its place, its opener, else its Today neighbour.
    private func fallbackSelection(closing item: SidebarItem) -> UUID? {
        // Closing a pane of a Split View focuses the pane that takes its place.
        if let group = workspace.splitGroup(containing: item.id), group.spaceID == currentSpaceID,
           let index = group.itemIDs.firstIndex(of: item.id) {
            let others = group.itemIDs.filter { $0 != item.id }
            if !others.isEmpty { return others[min(index, others.count - 1)] }
        }
        let today = workspace.todayItems(in: currentSpace)
        if let openerID = item.tab?.openerID, openerID != item.id, let opener = workspace.items[openerID],
           workspace.isItem(opener, visibleIn: currentSpace) {
            return openerID
        }
        guard let index = today.firstIndex(where: { $0 === item }) else { return today.first?.id }
        let remaining = today.filter { $0 !== item }
        return remaining.isEmpty ? nil : remaining[min(index, remaining.count - 1)].id
    }

    // MARK: Closing

    /// Closes a tab, an Easel or a note. Today tabs go away (⇧⌘T reopens them); pinned tabs and favorites only unload. An
    /// Easel or a note closes the same way in its section, except that a Today one is archived (never lost).
    /// `next`: the tab to go to instead (nil: its opener, else its neighbour).
    func close(_ id: UUID, goingTo next: UUID? = nil) {
        guard let item = workspace.items[id], item.kind == .tab || item.kind == .easel || item.kind == .note else { return }
        // A tab in a folder remembers its spot so ⇧⌘T puts it back there.
        let spot = workspace.closedTabSpot(of: item)
        // (2026-12-12) Not an agent's tab: ⇧⌘T would reopen its page with the person's cookies.
        let reopenable = item.kind == .tab && item.section == .today && item.dataProfileID == nil
        let closed = reopenable ? closedTabPage(of: item) : nil
        let name = TabTitleCenter.center(for: workspace).name(of: id)
        if selectedItemID == id { moveSelection(to: next.flatMap { workspace.items[$0] == nil ? nil : $0 } ?? fallbackSelection(closing: item)) }
        workspace.closeItem(id)
        if let closed {
            closedItems.push(.tab(url: closed.url, spot: spot, history: closed.history, name: name), profileID: item.profileID)
        }
        if item.kind != .tab {
            // A Today Easel is in the archive now (restored with its drawing); a pinned one is only freed (its row
            // stays), so reopening it selects it again. (M14) The same for a note: a Today note is archived with its
            // text, a pinned one is only unloaded.
            let isEasel = item.kind == .easel
            if workspace.items[id] == nil {
                closedItems.push(isEasel ? .archivedEasel(id: id) : .archivedNote(id: id), profileID: item.profileID)
            } else if item.section != .today, !workspace.isIncognito {
                closedItems.push(isEasel ? .pinnedEasel(id: id) : .pinnedNote(id: id), profileID: item.profileID)
            }
        }
        wakeNewSelection()
    }

    /// (Playtest 2026-12-12) What ⇧⌘T brings back for a closed tab: the page it shows with its back / forward list (read
    /// before the web view goes), as Duplicate Tab takes it. The list holds committed pages only, so while a navigation
    /// is still pending (or nothing has committed) the history is dropped and the address it was going to loads plainly:
    /// restoring the list alone would show the old page under the new address, or a blank page.
    private func closedTabPage(of item: SidebarItem) -> (url: URL, history: Data?)? {
        guard let tab = item.tab else { return item.url.map { ($0, item.interactionState) } }
        if !tab.state.isLoading, let shown = Workspace.pageOnScreenURL(of: tab) {
            return (shown, tab.captureInteractionState())
        }
        return (tab.state.url ?? item.url).map { ($0, nil) }
    }

    /// Puts a Today tab in the archive; the selection moves as in `close`, and ⇧⌘T brings it back as a closed tab.
    func archive(_ id: UUID) {
        guard let item = workspace.items[id], item.section == .today, item.kind == .tab else { return }
        let spot = workspace.closedTabSpot(of: item)
        if selectedItemID == id { moveSelection(to: fallbackSelection(closing: item)) }
        workspace.archive(id)
        // An agent's tab on other data closed instead: nothing is kept of it.
        if item.dataProfileID == nil { closedItems.push(.archivedTab(id: id, spot: spot), profileID: item.profileID) }
        wakeNewSelection()
    }

    /// Deletes a folder with everything in it, a pinned tab, a favorite, a note or a Sketchbook (`Workspace.delete`).
    /// (Review) A selection that goes with it moves to a neighbour that stays, and is saved.
    func delete(_ id: UUID) -> DeletedItem? {
        guard let item = workspace.items[id], item.kind != .tab || item.section != .today else { return nil }
        let gone = Set(workspace.itemsInside(folder: id).map(\.id)).union([id])
        if selectedItemID == id {
            moveSelection(to: fallbackSelection(closing: item))
        } else if let selected = selectedItemID, gone.contains(selected) {
            let today = workspace.todayItems(in: currentSpace)
            let index = today.firstIndex { gone.contains($0.id) } ?? 0
            let remaining = today.filter { !gone.contains($0.id) }
            moveSelection(to: remaining.isEmpty ? nil : remaining[min(index, remaining.count - 1)].id)
        }
        let profileID = item.profileID
        guard let deleted = workspace.delete(id) else { return nil }
        closedItems.push(.deleted(deleted), profileID: profileID)
        wakeNewSelection()
        return deleted
    }

    /// Undo and ⇧⌘T: a deleted item is back where it was. When that place is gone (its Space was deleted), one that is still in
    /// the archive comes back in the Space in front, or, when that is another profile's, in the first Space of its own (the
    /// host says which). It never changes profile. False: it can't come back.
    func undoDelete(_ deleted: DeletedItem) async -> Bool {
        // Clearing beats Undo. (Unless it was back before.)
        guard let deleted = workspace.afterClearing(deleted) else { return workspace.items[deleted.id] != nil }
        if await workspace.restoreDeleted(deleted) != nil || workspace.items[deleted.id] != nil { return true }
        // The other of Undo and ⇧⌘T is putting it back right now.
        if workspace.isRestoring(deleted.id) { return true }
        guard let row = deleted.rows.first, row.archived, workspace.afterClearing(deleted) != nil else { return false }
        let own = row.record.profileID
        guard let space = currentSpace.profileID == own ? currentSpace : workspace.visibleSpaces.first(where: { $0.profileID == own }),
              // (Clearing beats Undo, also while the database was read, above and here.)
              await workspace.restoreArchived(deleted.id, into: space, unlessCleared: { workspace.afterClearing(deleted) == nil }) != nil
        else { return false }
        if space.id != currentSpaceID { host?.windowTabs(self, putBack: deleted.id, in: space) }
        return true
    }

    /// What to say after an Undo that the clearing of the history beat, all of it or (`isBack`) only the pages. Nil: it didn't.
    func clearedNote(on deleted: DeletedItem, isBack: Bool) async -> String? {
        let left = workspace.afterClearing(deleted), tabs = deleted.rows.filter { $0.record.kind == .tab }
        guard left != deleted, isBack == (left != nil), !isBack || !tabs.isEmpty else { return nil }
        var arePutAway = false
        for row in tabs where row.archived && !arePutAway && !workspace.deletions.isPending(row.record.id) {
            arePutAway = await workspace.store?.archivedDate(row.record.id) != nil
        }
        let place = tabsPutAway(of: deleted)
        guard deleted.kind == .folder else {
            return "The history was cleared, so “\(deleted.title)” stays " + (arePutAway ? "in \(place)." : "deleted.")
        }
        return (isBack ? "“\(deleted.title)” is back without its tabs: the history was cleared."
                       : "The history was cleared, so “\(deleted.title)” stays deleted.")
            + (arePutAway ? " Its pinned tabs are in \(place)." : "")
    }

    /// Where the Library lists it. Tabs put away shows the profile in front; another one's is named.
    func tabsPutAway(of deleted: DeletedItem) -> String {
        guard let own = deleted.rows.first?.record.profileID, own != currentSpace.profileID, let name = workspace.profile(own)?.name
        else { return "Tabs put away" }
        return "Tabs put away of the profile “\(name)”"
    }

    /// (M15a) Another window took this item (a sidebar drag between windows): selects its neighbour here. False when it
    /// wasn't selected.
    func release(_ itemID: UUID) -> Bool {
        guard selectedItemID == itemID, let item = workspace.items[itemID] else { return false }
        let next = fallbackSelection(closing: item).flatMap { $0 == itemID ? nil : $0 }
        moveSelection(to: next.flatMap { workspace.items[$0] }.flatMap { workspace.isItem($0, visibleIn: currentSpace) ? $0.id : nil }
            ?? workspace.todayItems(in: currentSpace).first { $0.id != itemID }?.id)
        wakeSelection()
        return true
    }

    // MARK: Split View

    /// Puts `itemID` in the place of a pane's item. The selection moves first, so the workspace's notification shows the new
    /// panes straight away: selecting afterwards would leave one refresh with the old selection, a replaced focused pane
    /// shown full-card and the other panes briefly leaving the window (auto picture in picture would pop their videos out).
    func replaceInSplit(_ replaced: UUID, with itemID: UUID) throws {
        let previous = selectedItemID
        if previous != itemID { noteLeavingSelection() }
        selectedItemID = itemID
        do {
            try workspace.replaceInSplit(replaced, with: itemID, in: currentSpace)
        } catch {
            selectedItemID = previous
            throw error
        }
        // Its idle clocks (hibernation, archive) start now that it left the screen.
        workspace.noteActivity(replaced)
    }

    /// (M10) A pinned (or favorite) tab isn't removed by closing, only unloaded, so it leaves its split first
    /// (`docs/bugs-and-lessons.md` #98). Then it is closed as any item.
    func leaveSplitBeforeClosing(_ id: UUID) {
        guard let item = workspace.items[id], item.section != .today else { return }
        if selectedItemID == id { moveSelection(to: fallbackSelection(closing: item)) }
        workspace.removeFromSplit(id)
    }

    // MARK: Spaces

    /// Shows another Space with the item it had selected, else its first Today item.
    func switchToSpace(_ id: UUID) {
        guard let space = workspace.space(id) else { return }
        noteLeavingSelection()
        currentSpaceID = id
        waitsToWake = false
        workspace.setLastSpace(id)
        if let saved = space.selectedItemID, canShow(saved) {
            selectedItemID = saved
        } else {
            moveSelection(to: firstSelection(in: space))
        }
        wakeNewSelection()
    }

    /// The window's Space was deleted.
    var spaceIsGone: Bool { workspace.space(currentSpaceID) == nil }

    /// Follows a change of the workspace made anywhere: a deleted Space or selected item is left for one that exists, and a
    /// selected tab whose page is gone loads it again (the same pinned tab was closed in another window, or its Space changed
    /// profile), so a window never shows an empty page.
    func workspaceDidChange() {
        if spaceIsGone, let fallback = workspace.visibleSpaces.first {
            currentSpaceID = fallback.id
            selectedItemID = fallback.selectedItemID
            if selectedItemID == nil { moveSelection(to: firstSelection(in: fallback)) }
            waitsToWake = false
        }
        if let id = selectedItemID, !canShow(id) {
            let next = firstSelection(in: currentSpace)
            // Another window on this Space may have something else selected, which the Space remembers: that stays.
            if currentSpace.selectedItemID.map(canShow) == true { selectedItemID = next } else { moveSelection(to: next) }
            waitsToWake = false
        }
        if !waitsToWake { selectedTab?.wake() }
    }

    // MARK: ⇧⌘T

    /// Brings back the most recently closed item of any kind (a tab, an Easel), in the order they were closed.
    /// An entry that can't come back any more (an archived Easel restored from the drawer, cleared or expired; a
    /// deleted Easel) is skipped for the next one. Entries are taken at once and run one after another, so quick
    /// repeats keep their order even though an Easel comes back from the archive asynchronously.
    func reopenClosed() {
        let profileID = currentSpace.profileID
        guard let entry = popClosed(profileID) else { return }
        host?.windowTabsClosedItemsDidChange(self)
        let mark = workspace.cleared.mark
        let previous = reopenChain
        reopenChain = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            // (Cleared while it waited for the one before it, or for the database.) Each entry is asked with the mark of when it
            // left the list: one taken later may have been closed after a clear that came meanwhile, and that clear isn't its.
            var next: (entry: ClosedItemsStack.Entry, mark: Int)? = (entry, mark)
            while let (entry, mark) = next {
                let isCleared = { self.workspace.cleared.hasClearedHistory(closed: entry.closedAt, profileID: entry.profileID ?? profileID, after: mark) }
                if let item = isCleared() ? entry.item.withoutPages : entry.item,
                   await self.reopen(item, profileID: profileID, isCleared: isCleared) { break }
                next = self.popClosed(profileID).map { ($0, self.workspace.cleared.mark) }
            }
            self.host?.windowTabsClosedItemsDidChange(self)
        }
    }

    private func popClosed(_ profileID: UUID) -> ClosedItemsStack.Entry? {
        closedItems.pop(profileID: profileID, currentProfile: currentProfile)
    }

    /// What ⇧⌘T would bring back now.
    var nextToReopen: ClosedItemsStack.Entry? { closedItems.last(profileID: currentSpace.profileID, currentProfile: currentProfile) }

    private func currentProfile(of item: ClosedItem) -> UUID? {
        switch item {
        case .deleted(let deleted): workspace.currentProfile(of: deleted)
        case .pinnedEasel(let id), .pinnedNote(let id): workspace.items[id]?.profileID
        case .tab, .archivedTab, .archivedEasel, .archivedNote: nil
        }
    }

    /// Clear Browsing Data with the history (`Workspace.clearBrowsingData`). Notes and Sketchbooks can still be reopened.
    func clearClosedPages(of profileID: UUID, since: Date?) {
        closedItems.clear(profileID: profileID, since: since)
        didClearPages?()
        host?.windowTabsClosedItemsDidChange(self)
    }

    private var reopenChain: Task<Void, Never>?

    /// Waits for the reopens started so far (tests).
    func waitForReopens() async { await reopenChain?.value }

    /// Brings one closed item back; false when it can't (the caller tries the next entry). The case to extend for a
    /// new kind of item (see `ClosedItem`).
    private func reopen(_ item: ClosedItem, profileID: UUID, isCleared: () -> Bool) async -> Bool {
        switch item {
        case .tab(let url, let spot, let history, let name):
            // (Playtest review) The Space in front may have changed since the entry was taken: its back / forward list
            // only comes along into the profile it was closed in (as the archive's restore does).
            let history = currentSpace.profileID == profileID ? history : nil
            let tab = workspace.reopenTab(url: url, at: spot, in: currentSpace, interactionState: history)
            if let name { TabTitleCenter.center(for: workspace).setName(name, of: tab.id) }
            show(tab.id)
            return true
        case .archivedTab(let id, let spot):
            return await restoreClosed(id) { await self.workspace.restoreArchived(id, into: $0, at: spot, unlessCleared: isCleared) }
        case .archivedEasel(let id):
            return await restoreClosed(id) { await self.workspace.restoreArchived(id, into: $0) }
        case .archivedNote(let id):
            return await restoreClosed(id) { await self.workspace.restoreArchivedNote(id, into: $0) }
        case .deleted(let deleted):
            host?.windowTabs(self, willRestoreDeleted: deleted.id)
            guard workspace.items[deleted.id] == nil, await undoDelete(deleted), let restored = workspace.items[deleted.id] else { return false }
            if restored.isSelectable, workspace.isItem(restored, visibleIn: currentSpace) { show(restored.id) }
            return true
        case .pinnedEasel(let id), .pinnedNote(let id):
            let kind: SidebarItemKind
            if case .pinnedEasel = item { kind = .easel } else { kind = .note }
            guard let shown = workspace.items[id], shown.kind == kind, workspace.isItem(shown, visibleIn: currentSpace) else {
                return false
            }
            show(id)
            return true
        }
    }

    /// An archived Easel or note back into the current Space (selected if the window is still on it).
    private func restoreClosed(_ id: UUID, _ restore: (Space) async -> SidebarItem?) async -> Bool {
        guard !workspace.isIncognito, workspace.items[id] == nil else { return false }
        let space = currentSpace
        guard let restored = await restore(space) else { return false }
        if currentSpaceID == space.id { show(restored.id) }
        return true
    }

    private func show(_ id: UUID) {
        if let host { host.windowTabs(self, showReopened: id) } else { select(id) }
    }
}

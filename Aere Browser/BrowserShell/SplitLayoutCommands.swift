//
//  SplitLayoutCommands.swift
//  Aere Browser
//
//  (M15a) The window's side of Split View layouts and of sidebar drags that leave the sidebar:
//  - layouts: side by side, stacked or grid, from the Command Bar (`AppCommand.splitSideBySide` / `splitStacked`
//    / `splitGrid`), the View menu's Split Layout items, the split's context menu (right-click a pane header:
//    `aere.menu.splitLayout.<layout>`, `aere.menu.splitSwap`, `aere.menu.unsplit`) and the focused header's
//    `aere.splitLayoutButton` (cycles). The layout is saved with the split group (schema v14);
//  - a sidebar tab dropped on the page card becomes a Split View pane at the drop edge, or takes the place of the
//    pane whose middle it was dropped on (SplitDropZone.swift);
//  - a sidebar tab dropped on another browser window's sidebar moves there (same profile: the live page moves with
//    it; another profile: it reopens there, as any move to another profile does) and is selected in that window.
//  Under the XCTest host drags are tracked in-process (lesson #77), so the sidebar asks this window where a point
//  off the sidebar lands (`SidebarView.dragElsewhere`). In the app AppKit's dragging session finds the destination
//  (the drop zone over the card, or the other window's sidebar).
//

import AppKit
import Foundation

extension BrowserWindowController {
    // MARK: Wiring

    /// Called once from `init`.
    func setUpSplitDragAndDrop() {
        let sidebar = rootView.sidebar
        sidebar.dragElsewhere = { [weak self] id, point, drop in
            self?.routeSidebarDrag(id, to: point, drop: drop) ?? false
        }
        sidebar.onDragActivity = { [weak self] id in
            self?.rootView.container.dropZone.arm(id != nil)
        }
        sidebar.dragPayload = { [weak self] id in
            // (M15a QA, #313) A private tab's drag carries only its id: the drag pasteboard is system-wide and keeps
            // what was written after the drag ends (a reorder inside the sidebar included).
            guard let self, !self.isIncognito, let item = self.workspace.items[id], item.kind == .tab,
                  let url = item.tab?.state.url ?? item.url else { return nil }
            return (url, item.displayTitle, item.tab?.profile ?? self.workspace.profile(item.profileID)?.tabProfile)
        }
        let zone = rootView.container.dropZone
        zone.onUpdate = { [weak self] id, point in
            guard let self else { return false }
            let target = point.flatMap { self.splitDropTarget(for: id, atWindowPoint: $0) }
            self.rootView.container.dropZone.show(target)
            return target != nil
        }
        zone.onDrop = { [weak self] id, point in
            guard let self else { return false }
            defer { self.rootView.container.dropZone.show(nil) }
            guard let target = self.splitDropTarget(for: id, atWindowPoint: point) else { return false }
            return self.performSplitDrop(id, target)
        }
        let split = rootView.container.splitView
        split.onCycleLayout = { [weak self] in self?.cycleSplitLayout() }
        split.menuProvider = { [weak self] _ in self?.splitMenu() }
        split.onGridFractionsChanged = { [weak self] column, row in
            guard let self, let group = self.currentSplitGroup else { return }
            self.workspace.setSplitGridFractions(group.id, column: column, row: row)
        }
    }

    // MARK: Layouts

    /// Arranges the selected tab's Split View. Without a split, a notice says why nothing happened.
    func setSplitLayout(_ layout: SplitLayout) {
        commandBar.dismiss()
        guard let group = currentSplitGroup else {
            refusedLayoutRequests += 1
            rootView.pageNotice.show("Split layouts apply to a Split View. Add a pane first (⌃⇧=).", kind: .problem)
            return
        }
        workspace.setSplitLayout(group.id, layout)
    }

    /// The focused header's layout button: side by side → stacked → grid → side by side.
    func cycleSplitLayout() {
        guard let group = currentSplitGroup else { return }
        let all = SplitLayout.allCases
        let next = all[((all.firstIndex(of: group.layout) ?? 0) + 1) % all.count]
        setSplitLayout(next)
    }

    /// The split's context menu: the three layouts (the current one checked), swap and unsplit.
    func splitMenu() -> NSMenu? {
        guard let group = currentSplitGroup else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for layout in SplitLayout.allCases {
            menu.addAction(layout.title, "aere.menu.splitLayout.\(layout.rawValue)") { [weak self] in
                self?.setSplitLayout(layout)
            }
            menu.items.last?.state = layout == group.layout ? .on : .off
        }
        menu.addItem(.separator())
        menu.addAction("Swap with Next Pane", "aere.menu.splitSwap") { [weak self] in self?.swapFocusedPane() }
        menu.addAction("Unsplit", "aere.menu.unsplit") { [weak self] in self?.unsplitCurrent() }
        return menu
    }

    /// Command Bar / View menu commands.
    func runSplitCommand(_ command: AppCommand) {
        switch command {
        case .splitSideBySide: setSplitLayout(.horizontal)
        case .splitStacked: setSplitLayout(.vertical)
        case .splitGrid: setSplitLayout(.grid)
        default: break
        }
    }

    // MARK: Drop a tab into the page card

    /// The drop target for `itemID` at `point` (window coordinates), if that tab may open there: a tab of this
    /// window's Space that isn't already on screen, onto a page (not the start page or an Easel), a split with room
    /// (or the middle of a pane, which it replaces, at any size).
    func splitDropTarget(for itemID: UUID, atWindowPoint point: NSPoint) -> SplitDropTarget? {
        guard rootView.overlay == nil, let anchor = selectedItemID, itemID != anchor,
              !displayedItemIDs.contains(itemID), let item = workspace.items[itemID], item.kind == .tab,
              workspace.isItem(item, visibleIn: currentSpace),
              let anchorItem = workspace.items[anchor], anchorItem.kind == .tab else { return nil }
        return rootView.container.splitDropTarget(atWindowPoint: point)
    }

    /// Opens the dropped tab as a pane at the target (a new split takes the target's layout), or in the place of the
    /// pane whose middle it was dropped on, and focuses it.
    @discardableResult
    func performSplitDrop(_ itemID: UUID, _ target: SplitDropTarget) -> Bool {
        if target.replacesPane {
            guard let index = target.paneIndex else { return false }
            return replaceSplitPane(index, with: itemID)
        }
        guard let anchor = selectedItemID else { return false }
        do {
            try workspace.addToSplit(itemID, joining: anchor, in: currentSpace, at: target.insertIndex,
                                     layout: target.layout)
        } catch {
            AereSound.beep()
            return false
        }
        selectTab(id: itemID)
        noteMove(.split)
        return true
    }

    // MARK: Drops from other windows

    /// A sidebar drop (this sidebar's own drag, or one from another window's sidebar).
    func handleSidebarDrop(_ id: UUID, on target: SidebarDropTarget) -> Bool {
        let state = rootView.sidebar.dragState
        let foreign = state?.isForeign == true
        let source = foreign ? state?.sourceSidebar?.window?.windowController as? BrowserWindowController : nil
        guard !staysInAgentTabs(id, droppedOn: target, foreign: foreign),
              workspace.canDrop(id, on: target, in: currentSpace, foreign: foreign) else { return false }
        if foreign, source !== self, let source {
            // (M15a QA, #308) The tab leaves the source window but stays on screen here: the source must not pop its
            // video out into picture in picture (this window never would put it back). Forgotten before and after
            // the release below, which may show it once more as a split pane.
            source.autoPictureInPicture.forget(id)
            // (M15a QA, #316) The source picks the neighbour (or the split pane taking its place) before the drop:
            // afterwards its workspace observer would already have jumped to the top of Today.
            source.releaseSelection(of: id)
            source.autoPictureInPicture.forget(id)
        }
        let wasToday = workspace.items[id]?.section == .today
        guard workspace.drop(id, on: target, in: currentSpace, foreign: foreign) else { return false }
        if wasToday, let section = workspace.items[id]?.section, section != .today { noteMove(.pin) }
        if case .space(let spaceID) = target {
            // (2026-12-14, owner's ask) Dropped on a Space dot: the window follows the tab there, the tab selected (as
            // Move to Space does). A turn later, once the drag has wound down in the sidebar it started in.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.workspace.items[id]?.spaceID == spaceID else { return }
                self.jumpToTab(id: id)
            }
        } else if foreign, source !== self {
            selectTab(id: id)
        } else if projectSide == .tabs, !agentTabsFolderExpanded,
                  ProjectSpaces.agentTabs(for: currentSpace, in: self).ids.contains(id) {
            // An agent's tab dragged out of Pinned or a folder lands in "Agent tabs": the folder opens, so it isn't lost.
            agentTabsFolderExpanded = true
            reloadSidebar()
        }
        return true
    }

    /// In-process drag tracking (XCTest host): where a point off this window's sidebar lands. A nil point clears.
    func routeSidebarDrag(_ itemID: UUID, to point: NSPoint?, drop: Bool) -> Bool {
        let zone = rootView.container.dropZone
        guard let point else {
            zone.show(nil)
            otherBrowserWindows().forEach { $0.rootView.sidebar.cancelDrag() }
            return false
        }
        if let target = splitDropTarget(for: itemID, atWindowPoint: point) {
            otherBrowserWindows().forEach { $0.rootView.sidebar.cancelDrag() }
            zone.show(drop ? nil : target)
            return drop ? performSplitDrop(itemID, target) : true
        }
        zone.show(nil)
        guard let window else { return false }
        let screen = window.convertPoint(toScreen: point)
        // (2026-12-13) Only a window on screen: a hidden or minimised one must not take a drop over where it was.
        let other = otherBrowserWindows().first { $0.window.map { $0.isVisible && $0.frame.contains(screen) } == true }
        otherBrowserWindows().filter { $0 !== other }.forEach { $0.rootView.sidebar.cancelDrag() }
        guard let other else { return false }
        return other.acceptForeignSidebarDrag(itemID, atScreenPoint: screen, from: rootView.sidebar, drop: drop)
    }

    /// Shows (or performs) a drop of another window's sidebar item on this window's sidebar.
    func acceptForeignSidebarDrag(_ itemID: UUID, atScreenPoint screen: NSPoint, from source: SidebarView,
                                  drop: Bool) -> Bool {
        guard let window else { return false }
        let point = window.convertPoint(fromScreen: screen)
        let sidebar = rootView.sidebar
        if sidebar.dragState?.itemID != itemID { sidebar.beginForeignDrag(itemID, from: source) }
        return drop ? sidebar.finishDrop(atWindowPoint: point) : sidebar.updateDrop(atWindowPoint: point) != nil
    }

    /// The other browser windows on this window's workspace, front to back (incognito windows never share one).
    func otherBrowserWindows() -> [BrowserWindowController] {
        let controllers = AereAppController.shared.browserControllers.filter { $0 !== self && $0.workspace === workspace }
        let order = NSApp.orderedWindows
        func rank(_ controller: BrowserWindowController) -> Int {
            order.firstIndex { $0 === controller.window } ?? .max
        }
        return controllers.sorted { rank($0) < rank($1) }
    }
}

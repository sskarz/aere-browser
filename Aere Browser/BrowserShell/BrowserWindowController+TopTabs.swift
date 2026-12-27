//
//  BrowserWindowController+TopTabs.swift
//  Aere Browser
//
//  (Tabs on top, docs/features/tabs-on-top.md) The window's part: what the line and its cards list, the order the keys go in,
//  and the move of the tabs between the sides and the top.
//

import AppKit
import Foundation

extension BrowserWindowController {
    func setUpTopTabs() {
        let sidebar = rootView.sidebar
        sidebar.onHang = { [weak self] card, view in
            guard let self else { return }
            // Everything of the tabs' line hangs at the same height.
            var anchor = self.anchor(for: view)
            let foot = self.rootView.convert(NSPoint(x: 0, y: TopTabs.bandHeight + TopTabs.join), from: self.rootView.sidebar).y
            if anchor.midY > foot - TopTabs.tabHeight { anchor.size.height = foot - anchor.minY }
            self.presentCard(card, .anchored(anchor))
        }
        sidebar.folderRows = { [weak self] id in self?.rowsInside(id) ?? [] }
        sidebar.allRows = { [weak self] in
            guard let self else { return ([], []) }
            let rows = self.sidebarRows(in: self.currentSpace, folders: .opened, showsAgentTabs: self.projectSide != nil)
            return (rows.today, rows.pinned)
        }
        sidebar.placeMenu = { [weak self] in self?.tabsPlaceMenu() }
    }

    /// What is in front in `space`: the tab there, or every pane of its split.
    func itemsInFront(of space: Space) -> Set<UUID> {
        guard let id = space.id == currentSpaceID ? selectedItemID : space.selectedItemID else { return [] }
        return Set(workspace.splitGroup(containing: id)?.itemIDs ?? [id])
    }

    /// What `folder` holds, as far as the folders in it are open.
    private func rowsInside(_ folder: UUID) -> [SidebarContent.PinnedRow] {
        let space = currentSpace
        if folder == agentTabsFolderRowID {
            return agentTabsFolderRows(ProjectSpaces.agentTabs(for: space, in: self).ids, in: space, folders: .opened).dropFirst().map(Self.lifted)
        }
        let all = sidebarRows(in: space, folders: .opened, showsAgentTabs: false)
        for rows in [all.pinned, all.today] {
            guard let at = rows.firstIndex(where: { $0.id == folder }) else { continue }
            let depth = rows[at].depth
            var inside: [SidebarContent.PinnedRow] = [], closed: Int?
            for row in rows[(at + 1)...].prefix(while: { $0.depth > depth }) {
                if let level = closed {
                    if row.depth > level { continue }
                    closed = nil
                }
                var row = row
                if case .folder(let name, _) = row.kind, let isExpanded = workspace.items[row.id]?.isExpanded {
                    row.kind = .folder(name: name, isExpanded: isExpanded)
                    if !isExpanded { closed = row.depth }
                }
                row.depth -= depth + 1
                inside.append(row)
            }
            return inside
        }
        return []
    }

    private static func lifted(_ row: SidebarContent.PinnedRow) -> SidebarContent.PinnedRow {
        var row = row
        row.depth -= 1
        return row
    }

    /// The tabs in the order Next Tab and ⌘1 to ⌘9 go: down the sidebar, or along the line from left to right.
    var tabsInOrder: [SidebarItem] {
        guard rootView.tabsOnTop else { return workspace.visibleTabItems(in: currentSpace) }
        let sidebar = rootView.sidebar
        let rows = (sidebar.pinnedRows + sidebar.top.line).compactMap { row in (row as? SidebarDraggable).flatMap { workspace.items[$0.dragItemID] } }
        return workspace.favorites(for: currentSpace.profileID) + rows.filter { $0.kind == .tab }
    }

    /// (A right-click on an empty spot) Where the tabs are.
    private func tabsPlaceMenu() -> NSMenu {
        let menu = NSMenu(), chosen = AereSettings.shared.tabsPlace
        for place in TabsPlace.allCases {
            let item = ClosureMenuItem(title: place.menuName, identifier: "aere.menu.tabsPlace.\(place.rawValue)") { AereSettings.shared.setTabsPlace(place) }
            item.state = place == chosen ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    /// The tabs go to `place`, each from where it is.
    func moveTabs(to place: TabsPlace) {
        guard place != rootView.tabsPlace else { return }
        // From side to side the sidebar only stands somewhere else.
        if place != .top, !rootView.tabsOnTop { return rootView.isSidebarOnRight = place == .right }
        spaceSwipe.cancelIfTracking()
        spaceSlide.finishNow()
        spaceSlide.discardPrepared()
        rootView.finishTransition()
        // (Not in `init`: there is nothing to show yet.)
        let hasContent = rootView.sidebar.content.currentSpaceID != nil
        if hasContent { rootView.dismissOverlay() }
        let travel = hasContent ? TabsTravel(in: rootView) : nil
        if place != .top { rootView.isSidebarOnRight = place == .right }
        rootView.tabsOnTop = place == .top
        if hasContent {
            reloadSidebar()
            updateMediaControls()
        }
        rootView.needsLayout = true
        rootView.layoutSubtreeIfNeeded()
        travel?.start()
    }
}

/// The tabs' way from one place to another: every tab that is in sight before and after goes there on a face of its own, over
/// everything; what was round them goes, what is round them now comes, and the page's card takes its new size meanwhile.
@MainActor
private final class TabsTravel {
    private let root: BrowserRootView
    private let run: InkSettle
    private let card: NSRect
    private var tabs: [UUID: (face: InkGhostView, from: NSRect)] = [:]
    private var old: [InkGhostView] = []
    /// More would only be a flicker.
    private static let most = 40
    /// When a face gives way to the tab itself.
    private static let landing = InkSettle.T.panelLength * 0.45

    /// Before the change. nil: it is instant (nothing on screen, the test host, the sidebar hidden).
    init?(in root: BrowserRootView) {
        guard !root.floatsSidebar, root.bounds.width > 0, let run = InkSettle(in: root, feel: .far) else { return nil }
        (self.root, self.run) = (root, run)
        card = root.container.frame
        let sidebar = root.sidebar
        for view in [sidebar, root.header] as [NSView] {
            if let ghost = InkPicture(of: view)?.ghost(view.bounds, frame: view.frame) { old.append(ghost) }
        }
        guard !run.reduced else { return }
        for (id, row) in Self.rows(of: sidebar).prefix(Self.most) {
            let frame = row.convert(row.bounds, to: root)
            guard let face = InkPicture(of: row)?.ghost(row.bounds, frame: frame) else { continue }
            tabs[id] = (face, frame)
        }
    }

    /// The tabs in sight.
    private static func rows(of sidebar: SidebarView) -> [(UUID, NSView)] {
        let tiles = sidebar.favoritesGrid.tiles.filter { !$0.isHidden }.map { ($0.tab.id, $0 as NSView) }
        let rows = (sidebar.pinnedRows + sidebar.todayRows).compactMap { row in (row as? SidebarDraggable).map { ($0.dragItemID, row) } }
        return (tiles + rows).filter { !$0.1.isHiddenOrHasHiddenAncestor && $0.1.visibleRect.width > 12 && $0.1.visibleRect.height > 12 }
    }

    /// After it.
    func start() {
        root.addTravel(from: card, isReduced: run.reduced)
        for ghost in old {
            root.addSubview(ghost, positioned: .below, relativeTo: root.sidebar)
            run.leave(ghost)
        }
        run.fadeIn(root.sidebar)
        run.fadeIn(root.header)
        let paper = AereTheme.Swatch.card.cgColor(dark: AereTheme.Swatch.isDark(root.sidebar.effectiveAppearance))
        for (id, row) in Self.rows(of: root.sidebar) {
            guard let tab = tabs[id] else { continue }
            let to = row.convert(row.bounds, to: root)
            tab.face.layer?.backgroundColor = paper
            tab.face.layer?.cornerRadius = 8
            root.addSubview(tab.face, positioned: .above, relativeTo: root.header)
            run.leave(tab.face, by: CGVector(dx: to.minX - tab.from.minX, dy: to.minY - tab.from.minY), fade: InkSettle.T.fadeOut,
                      after: Self.landing)
            // (Not there twice meanwhile.)
            run.fadeIn(row, after: Self.landing)
        }
        run.start()
    }
}

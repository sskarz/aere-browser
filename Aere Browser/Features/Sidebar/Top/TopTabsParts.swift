//
//  TopTabsParts.swift
//  Aere Browser
//
//  (Tabs on top, docs/features/tabs-on-top.md) The sidebar lying in two lines across the top. It is the same view with the
//  same rows and the same closures: this class has what only the top has (the Agents tab, the number button, the piles) and
//  puts everything in its place (`TopTabs`, plain numbers).
//

import AppKit
import QuartzCore
import SwiftUI

@MainActor
final class TopTabsParts: NSObject {
    private unowned let sidebar: SidebarView

    let agentsTab = DividerButton(.divider, identifier: "aere.top.agentsTab", label: "Agents")
    /// How many tabs there are, once they don't all fit: it lists them.
    let countButton = DividerButton(.count, identifier: "aere.top.countButton", label: "All Tabs")
    let devicesButton = ScribbleIconButton(glyph: .tabs, identifier: "aere.top.devicesButton", label: "Other Devices")
    let mediaButton = ScribbleIconButton(glyph: .speaker, identifier: "aere.top.mediaButton", label: "Now Playing")
    let updateButton = ScribbleIconButton(glyph: .download, identifier: "aere.top.updateButton", label: "Aere Update")
    let leftPile = DividerPileView(leading: true)
    let rightPile = DividerPileView(leading: false)
    /// Pinned things scroll by themselves.
    let pinnedScroll = NSScrollView()
    private let seam = TopSeamView()
    private let hover = TopHoverView()
    /// The projects and chats, beside the page.
    let agentsColumn = AgentsColumnView()

    /// Today's rows from left to right.
    private(set) var line: [NSView] = []
    private(set) var tabs = TopTabs.Tabs()
    /// While one tab after the other is closed with the pointer, nothing gets wider under it.
    private(set) var held: TopTabs.Held?
    private(set) weak var card: OverlayCardView?
    /// The agents' column came or went (the root view makes room).
    var onColumnChange: (() -> Void)?

    /// A tab that was just let go, and where (window coordinates): it goes to its place from there.
    var dropped: (id: UUID, at: NSPoint, time: CFTimeInterval)?

    private var motion: InkSettle?
    private var scrolling: InkSettle?
    private var lastSize = NSSize.zero
    private var lastSpace: UUID?
    /// What stood in the lines after the last layout.
    private var shown: Set<ObjectIdentifier> = []
    private var leaving: [InkGhostView] = []
    /// The tabs have just come here: the line opens where the open tab is.
    private var isNew = false

    init(sidebar: SidebarView) {
        self.sidebar = sidebar
        super.init()
        for (button, action) in [(agentsTab, #selector(agentsPressed)), (countButton, #selector(countPressed)), (devicesButton, #selector(devicesPressed)),
                                 (mediaButton, #selector(mediaPressed)), (updateButton, #selector(updatePressed)),
                                 (leftPile, #selector(leftPressed)), (rightPile, #selector(rightPressed))] as [(NSButton, Selector)] {
            button.target = self
            button.action = action
        }
        agentsTab.words = "Agents"
        updateButton.glyphColor = .accent
        pinnedScroll.drawsBackground = false
        pinnedScroll.borderType = .noBorder
        pinnedScroll.contentView.drawsBackground = false
        pinnedScroll.verticalScrollElasticity = .none
        hover.onExit = { [weak self] in self?.letGo() }
        agentsColumn.homeSidebar = sidebar
    }

    // MARK: Side or top

    private var own: [NSView] {
        [agentsTab, pinnedScroll, seam, leftPile, rightPile, countButton, devicesButton, mediaButton, updateButton, hover]
    }

    func install() {
        let s = sidebar
        for view in own { s.addSubview(view, positioned: .below, relativeTo: s.dropIndicator) }
        for button in [s.newTabButton, s.tidyTabsButton, s.tidyCancelButton] as [NSView] {
            s.addSubview(button, positioned: .below, relativeTo: s.dropIndicator)
        }
        isNew = true
        s.leavingParts = []
        pinnedScroll.documentView = s.pinnedSection
        for view in [s.devicesSection, s.mediaControls, s.updateCard] as [NSView] { view.removeFromSuperview() }
        s.projectSection.standsAlone = true
        agentsColumn.host(s.projectSection)
        for view in [s.pinnedHeader, s.newFolderButton, s.pinnedPlaceholder, s.todayHeader, s.newEaselButton, s.tidyStatusLabel, s.tidyThreads] as [NSView] {
            view.isHidden = true
        }
        s.pinnedSection.isHidden = false
        s.todaySection.isHidden = false
        s.scrollView.hasVerticalScroller = false
        s.scrollView.verticalScrollElasticity = .none
        s.scrollView.horizontalScrollElasticity = .allowed
        s.newSpaceButton.glyph = .more
        s.devModeBar.clipsToBounds = true
        s.scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: s.scrollView.contentView)
        dressRows()
    }

    func remove() {
        let s = sidebar
        NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: s.scrollView.contentView)
        motion?.finish()
        scrolling?.finish()
        held = nil
        leaving.forEach { $0.removeFromSuperview() }
        leaving = []
        for view in own + spaceParts { view.alphaValue = 1 }
        pinnedScroll.documentView = nil
        for view in own { view.removeFromSuperview() }
        for section in [s.projectSection, s.pinnedSection, s.todaySection, s.devicesSection] as [NSView] { s.listView.addSubview(section) }
        for card in [s.mediaControls, s.updateCard] as [NSView] { s.addSubview(card, positioned: .above, relativeTo: s.newSpaceButton) }
        for button in [s.newTabButton, s.tidyTabsButton, s.tidyCancelButton] as [NSView] { s.todaySection.addSubview(button) }
        s.projectSection.standsAlone = false
        for view in [s.pinnedHeader, s.newFolderButton, s.todayHeader] as [NSView] { view.isHidden = false }
        s.pinnedPlaceholder.isHidden = !s.content.pinned.isEmpty
        s.newEaselButton.isHidden = s.content.isIncognito || !s.showsEaselButton
        s.tidyStatusLabel.isHidden = !s.tidyIsWorking
        s.scrollView.hasVerticalScroller = true
        s.scrollView.horizontalScrollElasticity = .none
        s.scrollView.contentView.scroll(to: .zero)
        s.newSpaceButton.glyph = .plus
        s.libraryButton.isHidden = false
        s.devModeBar.clipsToBounds = false
        s.favoritesGrid.oneLine = nil
        s.extensionsToolbar.most = nil
        s.spaceDots.forEach { $0.isHidden = false }
        for row in s.pinnedRows + s.todayRows { (row as? DividerRow)?.divider = nil }
        shown = []
    }

    // MARK: Content

    struct Change {
        var ghosts: [(picture: InkGhostView, section: NSView)] = []
        var sameSpace: Bool
        var selectionChanged: Bool
        /// The open tab stood clear of both ends.
        var wasInSight = false
    }

    /// Before the rows of `next` take the place of those there are.
    func willApply(_ next: SidebarContent, sameSpace: Bool) -> Change {
        let s = sidebar
        var change = Change(sameSpace: sameSpace, selectionChanged: s.content.selectedID != next.selectedID)
        guard sameSpace else {
            held = nil
            return change
        }
        let kept = Set((next.pinned + next.today).map(\.id))
        let gone = zip(s.content.pinned + s.content.today, s.pinnedRows + s.todayRows).filter { !kept.contains($0.0.id) }.map(\.1)
        change.wasInSight = isSelectedInSight
        guard !gone.isEmpty else { return change }
        if held == nil, hover.hasPointer { held = .init(tab: tabs.tab, named: tabs.named) }
        guard s.settlesChanges, s.swipeOffset == 0, InkSettle(in: s) != nil else { return change }
        change.ghosts = gone.compactMap { row in
            guard let section = row.superview, !row.visibleRect.isEmpty else { return nil }
            return InkPicture(of: row)?.ghost(row.bounds, frame: InkSettle.place(of: row).shown).map { ($0, section) }
        }
        return change
    }

    /// The rows are those of the new content: how each stands in the line.
    func dressRows() {
        let s = sidebar, content = s.content
        line = TopTabs.leftToRight(content.today.map { entry in
            .init(isPeek: entry.isPeek, group: content.staples.first { $0.section == .today && $0.itemIDs.contains(entry.id) }?.groupID)
        }).compactMap { s.todayRows.indices.contains($0) ? s.todayRows[$0] : nil }
        for (rows, section) in [(s.pinnedRows, SidebarStaple.Section.pinned), (line, .today)] {
            let ids = rows.map { ($0 as? SidebarDraggable)?.dragItemID }
            func group(_ index: Int) -> UUID? {
                guard ids.indices.contains(index), let id = ids[index] else { return nil }
                return content.staples.first { $0.section == section && $0.itemIDs.contains(id) }?.groupID
            }
            for (index, row) in rows.enumerated() {
                let own = group(index)
                (row as? DividerRow)?.divider = DividerLook(joinsLeft: own != nil && group(index - 1) == own, joinsRight: own != nil && group(index + 1) == own,
                                                            isClosed: s.isFloating)
            }
        }
        s.stapleViews.values.forEach { $0.isHidden = true }
    }

    func didApply(_ change: Change) {
        let s = sidebar
        s.stapleViews.values.forEach { $0.isHidden = true }
        agentsTab.isOpen = showsColumn
        agentsTab.attention = s.content.project?.waitingCount ?? 0
        agentsTab.setAccessibilityLabel(agentsTab.attention > 0 ? "Agents, \(agentsTab.attention) need you" : "Agents")
        s.layoutSubtreeIfNeeded()
        agentsColumn.contentDidChange()
        onColumnChange?()
        for (picture, section) in change.ghosts {
            section.addSubview(picture, positioned: .below, relativeTo: section.subviews.first)
            leaving.append(picture)
        }
        fadeLeaving()
        if !change.sameSpace || isNew {
            isNew = false
            scroll(to: s.listView.frame.width, animated: false)
            showSelected(animated: false)
        } else if change.selectionChanged {
            showSelected(animated: true)
        } else if change.wasInSight {
            // Tabs that came or went beside it don't push it out.
            keepSelected()
        }
        contentDidChange()
    }

    /// What an open card shows follows.
    func contentDidChange() {
        (card as? TabsCard)?.reload()
        if let part = (card as? PartCard)?.part, part.isHidden || part === sidebar.devicesSection && sidebar.content.devices.isEmpty { card?.onCancel?() }
        card?.superview?.needsLayout = true
    }

    /// The projects and chats are open beside the page.
    var showsColumn: Bool { sidebar.isAcross && sidebar.content.project?.side == .agents }

    /// What goes out with its Space.
    var spaceParts: [NSView] {
        let s = sidebar
        return [pinnedScroll, seam, s.scrollView, leftPile, rightPile, countButton, s.newTabButton, s.tidyTabsButton, s.tidyCancelButton, devicesButton]
    }

    /// The first line, the same in every Space (a preview of another one goes without).
    var commonParts: [NSView] {
        let s = sidebar
        return [s.addressPill, s.devModeBar, s.readerModeButton, s.sitePermissionsButton, s.translateButton, s.aiButton, s.extensionsToolbar, s.favoritesGrid,
                s.incognitoTag, s.libraryButton, s.agentButton, s.spaceSwitcher, s.newSpaceButton, mediaButton, updateButton, agentsTab]
    }

    // MARK: Layout

    func layout() {
        let s = sidebar, width = s.bounds.width
        guard width > 0 else { return }
        let before = places()
        let isNarrow = width < TopTabs.narrowWindow

        // The Spaces, between the header's buttons.
        s.spaceSwitcher.frame = s.acrossHeader.dots
        let dots = isNarrow ? s.spaceDots.filter(\.isCurrent) : s.spaceDots
        let size = min(TopTabs.dotWidth, floor(s.acrossHeader.dots.width / CGFloat(max(1, dots.count))))
        for dot in s.spaceDots { dot.isHidden = isNarrow && !dot.isCurrent }
        for (index, dot) in dots.enumerated() {
            dot.frame = NSRect(x: CGFloat(index) * size, y: (s.acrossHeader.dots.height - size) / 2, width: size, height: size)
        }

        // From the right edge inwards.
        s.libraryButton.isHidden = isNarrow && !s.newSpaceButton.isHidden
        show(mediaButton, !s.mediaControls.isHidden)
        show(updateButton, !s.updateCard.isHidden)
        if let card = card as? PartCard, card.part.isHidden { DispatchQueue.main.async { [weak card] in card?.onCancel?() } }
        s.extensionsToolbar.most = isNarrow ? 0 : 3
        let bar = s.devModeBar.isHidden || isNarrow ? 0 : CGFloat(s.devModeBar.buttons.count) * 28 + min(70, s.devModeBar.portBadge.idealWidth) + 12
        let tools: [(NSView, CGFloat)] = [
            (s.newSpaceButton, s.newSpaceButton.isHidden ? 0 : 28), (s.agentButton, s.agentButton.isHidden ? 0 : 34),
            (s.libraryButton, s.libraryButton.isHidden ? 0 : 28), (s.incognitoTag, s.incognitoTag.isHidden ? 0 : s.incognitoTag.fittingSize.width + 6),
            (updateButton, updateButton.isHidden ? 0 : 28), (mediaButton, mediaButton.isHidden ? 0 : 28),
            (s.extensionsToolbar, s.extensionsToolbar.isHidden ? 0 : s.extensionsToolbar.lineWidth), (s.devModeBar, bar),
        ]
        let favorites = max(s.favoritesGrid.tiles.count, s.favoritesGrid.showsDropSlot ? 1 : 0)
        let first = TopTabs.firstLine(.init(width: width, headerMaxX: s.acrossHeader.maxX, favorites: favorites, tools: tools.map(\.1)))
        for ((view, _), frame) in zip(tools, first.tools) { view.frame = frame }
        s.incognitoTag.frame.origin.y += (28 - s.incognitoTag.fittingSize.height) / 2
        s.favoritesGrid.oneLine = first.favoritesShown
        s.favoritesGrid.frame = first.favorites
        s.addressPill.frame = first.pill
        s.layoutPageTools()

        // (In a window that gets narrower too.)
        let keeps = s.bounds.size != lastSize && isSelectedInSight
        layoutTabs(width: width)
        if keeps { showSelected(animated: false) }
        s.dropIndicator.frame = s.bounds
        s.lookOverlay?.frame = s.lookBounds
        if s.swipeOffset != 0 { for view in spaceParts { view.frame.origin.x += s.swipeOffset } }
        settle(from: before)
    }

    private func layoutTabs(width: CGFloat) {
        let s = sidebar, content = s.content, y = TopTabs.tabsY, height = TopTabs.tabHeight + TopTabs.join
        var x = TopTabs.inset
        agentsTab.isHidden = content.project == nil || content.isIncognito
        agentsTab.isClosedBelow = s.isFloating
        if !agentsTab.isHidden {
            let wide = TopTabs.agentsWidth + (agentsTab.attention > 9 ? 8 : 0) - (agentsTab.attention > 0 ? 0 : 22)
            agentsTab.frame = NSRect(x: x, y: y, width: wide, height: height)
            x += wide + TopTabs.seam
        }
        // Behind the last tab.
        var ends: [(NSView, CGFloat)] = [(s.newTabButton, 30)]
        for button in [s.tidyTabsButton, s.tidyCancelButton] as [NSView] where !button.isHidden { ends.append((button, 28)) }
        show(devicesButton, !content.devices.isEmpty)
        if !devicesButton.isHidden { ends.append((devicesButton, 28)) }
        let endLength = ends.reduce(6) { $0 + $1.1 + 2 }

        let entries = Dictionary((content.pinned + content.today).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func piece(_ row: NSView, loose: Bool) -> TopTabs.Piece {
            if let folder = row as? FolderRowView { return .folder(name: folder.dividerNameWidth) }
            let id = (row as? SidebarDraggable)?.dragItemID
            if id.flatMap({ entries[$0] })?.isPeek == true { return .member }
            return loose ? .tab(isOpen: id != nil && id == content.selectedID) : .icon
        }
        tabs = TopTabs.tabs(.init(room: max(0, width - TopTabs.inset - endLength - x), pinned: s.pinnedRows.map { piece($0, loose: false) },
                                  today: line.map { piece($0, loose: true) }, held: held))
        func place(_ rows: [NSView], _ frames: [CGRect]) {
            for (row, frame) in zip(rows, frames) {
                // Two panes of a split are one tab: no gap at their seam.
                let joins = (row as? DividerRow)?.divider?.joinsRight == true
                row.frame = NSRect(x: frame.minX, y: 0, width: frame.width + (joins ? TopTabs.gap : 0), height: height)
            }
        }
        place(s.pinnedRows, tabs.pinned)
        place(line, tabs.today)
        pinnedScroll.frame = NSRect(x: x, y: y, width: tabs.pinnedShown, height: height)
        pinnedScroll.horizontalScrollElasticity = tabs.pinnedLength > tabs.pinnedShown ? .allowed : .none
        s.pinnedSection.frame = NSRect(x: 0, y: 0, width: tabs.pinnedLength, height: height)
        seam.isHidden = tabs.pinnedShown <= 0 || line.isEmpty
        if tabs.pinnedShown > 0 {
            x += tabs.pinnedShown
            seam.frame = NSRect(x: x + TopTabs.seam / 2 - 1, y: y + 7, width: 2, height: TopTabs.tabHeight - 13)
            x += TopTabs.seam
        }
        s.scrollView.frame = NSRect(x: x, y: y, width: tabs.todayShown, height: height)
        s.scrollView.horizontalScrollElasticity = tabs.overflows ? .allowed : .none
        s.todaySection.frame = NSRect(x: 0, y: 0, width: tabs.todayLength, height: height)
        s.listView.frame = NSRect(x: 0, y: 0, width: max(tabs.todayLength, tabs.todayShown), height: height)
        leftPile.frame = NSRect(x: x, y: y, width: DividerPileView.width, height: height)
        rightPile.frame = NSRect(x: x + tabs.todayShown - DividerPileView.width, y: y, width: DividerPileView.width, height: height)
        x += tabs.todayShown + (tabs.todayShown > 0 ? TopTabs.gap + 1 : 0)
        show(countButton, tabs.overflows)
        if tabs.overflows {
            countButton.words = "\(line.count)"
            countButton.setAccessibilityLabel("All Tabs, \(line.count)")
            countButton.frame = NSRect(x: x, y: y + 4, width: TopTabs.countWidth - 2, height: 25)
            x += TopTabs.countWidth
        }
        for (view, wide) in ends {
            view.frame = NSRect(x: x, y: y + 2, width: wide, height: 28)
            x += wide + 2
        }
        hover.frame = NSRect(x: 0, y: y, width: width, height: height)
        updatePiles()
    }

    /// One of the first line's parts is about to be hidden: it fades out where it is, with the next layout.
    func willHide(_ part: NSView) {
        guard settles, let home = part.superview, home.isDescendant(of: sidebar),
              let ghost = InkPicture(of: part)?.ghost(part.bounds, frame: InkSettle.place(of: part).shown) else { return }
        home.addSubview(ghost, positioned: .below, relativeTo: part)
        leaving.append(ghost)
    }

    /// Shows or hides `view`; what goes fades out where it was.
    private func show(_ view: NSView, _ isShown: Bool) {
        guard view.isHidden == isShown else { return }
        if !isShown, settles, view.frame.width > 0, let ghost = InkPicture(of: view)?.ghost(view.bounds, frame: InkSettle.place(of: view).shown) {
            sidebar.addSubview(ghost, positioned: .below, relativeTo: view)
            leaving.append(ghost)
        }
        view.isHidden = !isShown
    }

    // MARK: Motion

    private var movers: [NSView] {
        let s = sidebar
        return [agentsTab, pinnedScroll, seam, s.scrollView, countButton, s.newTabButton, s.tidyTabsButton, s.tidyCancelButton, devicesButton,
                s.favoritesGrid, s.addressPill, s.extensionsToolbar, mediaButton, updateButton, s.libraryButton, s.sitePermissionsButton, s.readerModeButton,
                s.translateButton, s.aiButton] + s.pinnedRows + line
    }

    /// Not while the window is resized or the line slides, nor just after another Space came in (the slide showed it as it is).
    private var settles: Bool {
        let s = sidebar
        return s.settlesChanges && s.bounds.size == lastSize && s.content.currentSpaceID == lastSpace && s.swipeOffset == 0
            && CACurrentMediaTime() - s.spaceShownAt > InkSettle.T.panelLength
    }

    private func places() -> [ObjectIdentifier: InkSettle.Place] {
        guard settles else { return [:] }
        var places: [ObjectIdentifier: InkSettle.Place] = [:]
        for view in movers where !view.isHidden && shown.contains(ObjectIdentifier(view)) { places[ObjectIdentifier(view)] = InkSettle.place(of: view) }
        return places
    }

    private func settle(from before: [ObjectIdentifier: InkSettle.Place]) {
        let s = sidebar, could = settles, had = shown
        let now = movers.filter { !$0.isHidden && $0.frame.width > 0 && $0.superview != nil }
        shown = Set(now.map { ObjectIdentifier($0) })
        if lastSpace != s.content.currentSpaceID { s.spaceShownAt = CACurrentMediaTime() }
        lastSize = s.bounds.size
        lastSpace = s.content.currentSpaceID
        fadeLeaving()
        guard could, now.contains(where: { before[ObjectIdentifier($0)]?.frame.origin != $0.frame.origin }), let run = InkSettle(in: s) else { return }
        run.take(over: motion)
        let drop = dropped.flatMap { CACurrentMediaTime() - $0.time < 0.5 ? $0 : nil }
        dropped = nil
        for view in now {
            if let drop, let line = view.superview, (view as? SidebarDraggable)?.dragItemID == drop.id {
                run.glide(view, by: CGVector(dx: line.convert(drop.at, from: nil).x - view.frame.midX, dy: 0))
            } else if let place = before[ObjectIdentifier(view)] {
                run.glide(view, from: place)
            } else if !had.contains(ObjectIdentifier(view)) {
                // Out of the page's edge.
                run.arrive(view, from: CGVector(dx: 0, dy: InkSettle.T.rise))
            }
        }
        motion = run
        if !tabs.overflows {
            // The line gets shorter at once, its tabs are still on their way: they aren't cut off meanwhile.
            let clips: [NSView] = [s.scrollView, s.scrollView.contentView]
            clips.forEach { $0.clipsToBounds = false }
            run.then { clips.forEach { $0.clipsToBounds = true } }
        }
        run.start()
    }

    private func fadeLeaving() {
        guard !leaving.isEmpty else { return }
        let ghosts = leaving
        leaving = []
        guard let run = InkSettle(in: sidebar) else { return ghosts.forEach { $0.removeFromSuperview() } }
        ghosts.forEach { run.leave($0) }
        run.start()
    }

    /// The pointer left the line: the tabs take the room there is.
    private func letGo() {
        guard held != nil else { return }
        held = nil
        sidebar.needsLayout = true
        sidebar.layoutSubtreeIfNeeded()
    }

    /// The tab that comes under the pointer when `id` is closed with it: the one on its right, or, at the end, on its left.
    func neighbour(of id: UUID) -> UUID? {
        guard hover.hasPointer else { return nil }
        let ids = line.filter { !($0 is FolderRowView) }.compactMap { ($0 as? SidebarDraggable)?.dragItemID }
        guard let index = ids.firstIndex(of: id) else { return nil }
        return index + 1 < ids.count ? ids[index + 1] : index > 0 ? ids[index - 1] : nil
    }

    // MARK: Many tabs

    func scroll(to x: CGFloat, animated: Bool) {
        let clip = sidebar.scrollView.contentView
        let origin = NSPoint(x: min(max(0, x), max(0, sidebar.listView.frame.width - clip.bounds.width)), y: 0)
        guard origin != clip.bounds.origin else { return updatePiles() }
        if animated, sidebar.settlesChanges, !AereTheme.reduceMotion, InkSettle(in: sidebar) != nil {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = InkSettle.T.quietLength * 0.7
                context.timingFunction = AereMotion.Curve.fastStart.timingFunction
                clip.animator().setBoundsOrigin(origin)
            }
        } else {
            clip.scroll(to: origin)
        }
        sidebar.scrollView.reflectScrolledClipView(clip)
        updatePiles()
    }

    /// Whether two fingers at `point` scroll what is pinned or Today's tabs.
    func scrolls(at point: NSPoint) -> Bool {
        sidebar.scrollView.frame.contains(point) && canScroll || pinnedScroll.frame.contains(point) && tabs.pinnedLength > tabs.pinnedShown + 1
    }

    /// Two fingers or a mouse's wheel over the tabs, whichever way they go.
    func scroll(by delta: CGFloat, at point: NSPoint? = nil) {
        guard let point, pinnedScroll.frame.contains(point) else { return scroll(to: sidebar.scrollView.contentView.bounds.minX - delta, animated: false) }
        let clip = pinnedScroll.contentView
        clip.scroll(to: NSPoint(x: min(max(0, clip.bounds.minX - delta), max(0, tabs.pinnedLength - clip.bounds.width)), y: 0))
        pinnedScroll.reflectScrolledClipView(clip)
    }

    var canScroll: Bool { sidebar.listView.frame.width > sidebar.scrollView.contentView.bounds.width + 1 }

    /// Brings the open tab in, clear of the piles.
    private func showSelected(animated: Bool) {
        let s = sidebar
        guard let selected = s.content.selectedID else { return }
        if let row = s.pinnedRows.first(where: { ($0 as? SidebarDraggable)?.dragItemID == selected }) { row.scrollToVisible(row.bounds) }
        guard canScroll, let row = selectedRow else { return }
        let clear = inSight, margin = Self.pileRoom
        if row.frame.minX < clear.lowerBound { scroll(to: row.frame.minX - margin, animated: animated) }
        if row.frame.maxX > clear.upperBound { scroll(to: row.frame.maxX + margin - s.scrollView.contentView.bounds.width, animated: animated) }
    }

    /// The open tab, if it is in the line.
    private var selectedRow: NSView? {
        guard let selected = sidebar.content.selectedID else { return nil }
        return line.first { ($0 as? SidebarDraggable)?.dragItemID == selected }
    }

    private var isSelectedInSight: Bool {
        let clear = inSight
        return selectedRow.map { $0.frame.minX >= clear.lowerBound - 0.5 && $0.frame.maxX <= clear.upperBound + 0.5 } ?? false
    }

    /// What of the line isn't under a pile.
    private var inSight: ClosedRange<CGFloat> {
        let seen = sidebar.scrollView.contentView.bounds
        // (No pile stands where the line ends.)
        let left = seen.minX <= 1 ? seen.minX : seen.minX + Self.pileRoom
        let right = seen.maxX >= sidebar.listView.frame.width - 1 ? seen.maxX : seen.maxX - Self.pileRoom
        return left...max(left, right)
    }
    private static let pileRoom = DividerPileView.width + 4

    /// The open tab was in sight and stays there, on its spot as far as it can: the line scrolls at once and glides along with
    /// its tabs.
    private func keepSelected() {
        let s = sidebar, before = s.scrollView.contentView.bounds.minX, place = InkSettle.place(of: s.listView)
        showSelected(animated: false)
        let moved = s.scrollView.contentView.bounds.minX - before
        guard abs(moved) > 0.5, s.settlesChanges, let run = InkSettle(in: s) else { return }
        run.take(over: scrolling)
        run.glide(s.listView, by: CGVector(dx: moved + place.shift.dx, dy: 0), speed: place.speed)
        scrolling = run
        run.start()
    }

    @objc private func scrolled(_ note: Notification) { updatePiles() }

    private func updatePiles() {
        let seen = sidebar.scrollView.contentView.bounds
        guard tabs.overflows, seen.width > 0 else {
            leftPile.count = 0
            rightPile.count = 0
            return
        }
        leftPile.count = line.filter { $0.frame.midX < seen.minX }.count + (seen.minX > 4 && line.first.map { $0.frame.midX >= seen.minX } == true ? 1 : 0)
        rightPile.count = line.filter { $0.frame.midX > seen.maxX }.count + (seen.maxX < sidebar.listView.frame.width - 4 && line.last.map { $0.frame.midX <= seen.maxX } == true ? 1 : 0)
    }

    // MARK: Presses

    @objc private func leftPressed() { page(-1) }
    @objc private func rightPressed() { page(1) }
    private func page(_ way: CGFloat) {
        let seen = sidebar.scrollView.contentView.bounds
        scroll(to: seen.minX + way * (seen.width - 60), animated: true)
    }

    @objc private func agentsPressed() { sidebar.projectSection.onPickSide?(showsColumn ? .tabs : .agents) }
    @objc private func countPressed() { hang(TabsCard(.all, of: sidebar), below: countButton) }
    @objc private func devicesPressed() {
        sidebar.devicesSection.isHidden = false
        hang(PartCard(sidebar.devicesSection, identifier: "aere.top.devicesCard", title: "Other Devices", isBare: false) { [weak sidebar] in
            sidebar?.devicesSection.layout(width: $0) ?? 0
        }, below: devicesButton)
    }
    @objc private func mediaPressed() {
        hang(PartCard(sidebar.mediaControls, identifier: "aere.top.mediaCard", title: "Now Playing", isBare: true) { [weak sidebar] _ in
            sidebar?.mediaControls.preferredHeight ?? 0
        }, below: mediaButton)
    }
    @objc private func updatePressed() {
        hang(PartCard(sidebar.updateCard, identifier: "aere.top.updateCard", title: "Aere Update", isBare: true) { [weak sidebar] in
            sidebar?.updateCard.height(forWidth: $0) ?? 0
        }, below: updateButton)
    }

    func openFolder(_ row: FolderRowView) {
        let card = TabsCard(.folder(row.itemID), of: sidebar)
        row.isCardOpen = true
        card.onGone = { [weak row] in row?.isCardOpen = false }
        hang(card, below: row)
    }

    private func hang(_ card: OverlayCardView, below view: NSView) {
        self.card = card
        sidebar.onHang?(card, view)
    }

    /// (A narrow window) The Spaces behind the one dot there is.
    func showSpaces(from dot: SpaceDotButton) {
        let menu = NSMenu()
        for other in sidebar.spaceDots {
            let item = NSMenuItem(title: other.entry.name, action: #selector(spacePicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = other.entry.id
            item.state = other.isCurrent ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: dot.bounds.maxY + 4), in: dot)
    }

    @objc private func spacePicked(_ item: NSMenuItem) { (item.representedObject as? UUID).map { sidebar.onSelectSpace?($0) } }
}

extension SidebarView {
    /// It changed between a column and the two lines (the window then gives it its content anew).
    func arrange() {
        clearPress()
        if isAcross { top.install() } else { top.remove() }
        needsLayout = true
        needsDisplay = true
    }
}

/// A row that can stand in the line across the top.
protocol DividerRow: NSView {
    var divider: DividerLook? { get set }
}

extension TabRowView: DividerRow {}
extension FolderRowView: DividerRow {}
extension GlyphItemRowView: DividerRow {}

/// The thin line between what is pinned and Today.
private final class TopSeamView: ScribbleDrawnView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let points = ScribblePen.linePoints(from: CGPoint(x: 1, y: 0), to: CGPoint(x: 1, y: bounds.height), seed: 7, wobble: 0.3, step: 6)
        ctx.addPath(ScribblePen.curve(through: points).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance)))
        ctx.setLineWidth(AereTheme.hairline)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }
}

/// Knows whether the pointer is over the tabs' line; takes no clicks.
private final class TopHoverView: NSView {
    var onExit: (() -> Void)?
    private(set) var hasPointer = false
    private var area: NSTrackingArea?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHoverArea(&area)
    }

    override func mouseEntered(with event: NSEvent) { hasPointer = true }
    override func mouseExited(with event: NSEvent) {
        hasPointer = false
        onExit?()
    }
}

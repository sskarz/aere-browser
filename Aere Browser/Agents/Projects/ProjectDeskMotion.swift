//
//  ProjectDeskMotion.swift
//  Aere Browser
//
//  (2026-12-23, docs/features/smooth-transitions.md) The project page in motion: its right panel sliding in and out, filling
//  the page and going back, an artifact opening beside the chat, the pages column, the archived line. Every change the
//  person makes runs inside `settling`: it is made and laid out at once, then everything it moved settles into place
//  (`InkSettle`). A change that comes with another page (another project, another Space) is made plainly.
//

import AppKit

extension ProjectDeskView {
    /// Another project's page comes in: nothing on it moves, the page card fades as a whole.
    func changingPage(_ change: () -> Void) {
        let was = changesPage
        changesPage = true
        defer { changesPage = was }
        change()
    }

    /// Makes `change` and lets what it moved settle. Nested calls are one change.
    func settling(_ change: () -> Void) {
        guard !isSettling, !changesPage, chatView != nil, let run = InkSettle(in: self, feel: .panel) else { return change() }
        isSettling = true
        defer { isSettling = false }
        layoutSubtreeIfNeeded()
        let before = ProjectDeskBefore(self, with: run)
        change()
        layoutSubtreeIfNeeded()
        (chatView as NSView?)?.layoutSubtreeIfNeeded()
        before.settle(self, with: run)
        // (Opened and closed in one change, or another one opened: it wasn't given to a ghost.)
        if let left = leavingViewer, left.superview === self { Self.letGo(of: left) }
        leavingViewer = nil
        motion = run
        run.then { [weak self, weak run] in if let self, self.motion === run { self.motion = nil } }
        run.start()
    }
}

/// Where everything on the desk is before a change.
@MainActor
private struct ProjectDeskBefore {
    typealias Place = InkSettle.Place

    /// (On its way out: its ghost.)
    let panel: Place?
    let panelWasFull: Bool
    let viewer: (view: ArtifactViewerView, place: Place)?
    /// The chat side's place, and its parts'; nil: the panel covered it.
    let chat: Place?
    let chatColumn: CGFloat
    let chatParts: [(view: NSView, place: Place)]
    let headerParts: [(view: NSView, place: Place)]
    let panelButton: NSRect?
    let column: Place?
    let panelParts: [(view: NSView, place: Place)]
    let panelText: CGFloat
    let picture: InkPicture?

    init(_ desk: ProjectDeskView, with run: InkSettle) {
        func places(_ views: [NSView]) -> [(view: NSView, place: Place)] {
            views.filter { !$0.isHidden && !($0 is InkGhostView) }.map { ($0, InkSettle.place(of: $0)) }
        }
        let shown: NSView? = desk.threadsPanel.isHidden ? desk.leavingPanel : desk.threadsPanel
        panel = shown.map(InkSettle.place(of:))
        panelWasFull = desk.showsOnlyPanel
        viewer = desk.viewer.map { ($0, InkSettle.place(of: $0)) }
        let chatView = desk.chatView.flatMap { $0.isHidden ? nil : $0 }
        chat = chatView.map(InkSettle.place(of:))
        chatColumn = Self.column(of: chatView)
        chatParts = places(chatView?.subviews ?? [])
        let header = desk.header
        headerParts = header.isHidden ? [] : places([header.usageButton, header.needsYouPill])
        panelButton = header.isHidden || header.panelButton.isHidden ? nil : desk.convert(header.panelButton.bounds, from: header.panelButton)
        column = desk.column.isHidden ? nil : InkSettle.place(of: desk.column)
        panelParts = desk.threadsPanel.isHidden ? [] : places(desk.threadsPanel.subviews)
        panelText = Self.textEdge(of: desk.threadsPanel)
        // The ghosts of an earlier change go before the picture is taken.
        run.take(over: desk.motion)
        picture = InkPicture(of: desk)
    }

    /// How wide the chat's text runs (it wraps anew when this changes).
    private static func column(of chat: NSView?) -> CGFloat {
        guard let chat else { return 0 }
        return (chat as? AgentPaneView).map { $0.pageColumn.width(in: $0.bounds.width) } ?? chat.bounds.width
    }

    /// Where the text in the panel starts: its list's column, or its thread's.
    private static func textEdge(of panel: ProjectThreadsPanel) -> CGFloat {
        guard panel.showsThread, let thread = panel.threadView else { return panel.listEdge }
        return thread.frame.minX + (thread.frame.width - column(of: thread)) / 2
    }

    func settle(_ desk: ProjectDeskView, with run: InkSettle) {
        let opened = desk.viewer != nil && desk.viewer !== viewer?.view
        settleChat(desk, with: run)
        settleHeader(desk, with: run)
        settleColumn(desk, with: run)
        settlePanel(desk, behindViewer: opened, with: run)
        settleViewer(desk, opened: opened, with: run)
    }

    // MARK: The chat side

    private func settleChat(_ desk: ProjectDeskView, with run: InkSettle) {
        guard let chat else { return }
        guard let view = desk.chatView, !view.isHidden else {
            // The panel comes over it to fill the page: the chat is seen until it is covered.
            let edge = panel?.shown.minX ?? desk.bounds.width
            if let ghost = picture?.ghost(NSRect(x: 0, y: 0, width: edge, height: desk.bounds.height)) {
                desk.addSubview(ghost, positioned: .below, relativeTo: desk.threadsPanel)
                run.keep(ghost)
            }
            return
        }
        // The archived line came or went over it.
        run.glide(view, by: CGVector(dx: 0, dy: chat.shown.minY - view.frame.minY), speed: CGVector(dx: 0, dy: chat.speed.dy))
        // The chat is as wide as its room at once; its text column goes to the new middle, by the text's left edge.
        let column = Self.column(of: view)
        let moved = (chat.frame.width - chatColumn) / 2 - (view.frame.width - column) / 2
        for part in chatParts where !part.view.isHidden && part.view.superview === view {
            run.glide(part.view, by: CGVector(dx: part.place.shift.dx + moved, dy: 0), speed: CGVector(dx: part.place.speed.dx, dy: 0))
        }
        // Its lines wrap anew: the old ones fade over the new ones, both on their way.
        guard abs(chatColumn - column) > 1, let ghost = picture?.ghost(chat.frame) else { return }
        desk.addSubview(ghost, positioned: .above, relativeTo: view)
        run.leave(ghost, by: CGVector(dx: -moved, dy: 0), fade: InkSettle.T.fadeIn)
    }

    private func settleHeader(_ desk: ProjectDeskView, with run: InkSettle) {
        let header = desk.header
        guard !header.isHidden else { return }
        for part in headerParts where !part.view.isHidden { run.glide(part.view, from: part.place) }
        // Its panel button is the panel's own now, at the same place once the panel is there.
        if let panelButton, header.panelButton.isHidden, let ghost = picture?.ghost(panelButton) {
            desk.addSubview(ghost, positioned: .below, relativeTo: desk.threadsPanel)
            run.leave(ghost, fade: InkSettle.T.fadeIn)
        }
        if desk.isArchived, chat != nil, let chat, let view = desk.chatView, abs(chat.frame.minY - view.frame.minY) > 1 { run.fadeIn(desk.archivedStrip) }
    }

    private func settleColumn(_ desk: ProjectDeskView, with run: InkSettle) {
        guard chat != nil, desk.chatView?.isHidden == false else { return }
        let view = desk.column
        if view.isHidden {
            guard let column, let ghost = picture?.ghost(column.frame) else { return }
            desk.addSubview(ghost, positioned: .below, relativeTo: desk.threadsPanel)
            run.leave(ghost, by: CGVector(dx: column.frame.width, dy: 0))
        } else if let column {
            run.glide(view, from: column)
        } else {
            run.slideIn(view, from: view.frame.width)
        }
    }

    // MARK: The panel and the viewer

    private func settlePanel(_ desk: ProjectDeskView, behindViewer: Bool, with run: InkSettle) {
        let view = desk.threadsPanel, edge = desk.bounds.width
        guard !view.isHidden else {
            guard let panel, !panelParts.isEmpty, let ghost = picture?.ghost(panel.frame) else { return }
            desk.addSubview(ghost, positioned: .above, relativeTo: view)
            if behindViewer {
                // The artifact comes in over it.
                run.keep(ghost)
                if let viewer = desk.viewer { desk.addSubview(viewer, positioned: .above, relativeTo: ghost) }
            } else {
                ghost.frame = panel.shown
                desk.leavingPanel = ghost
                run.leave(ghost, by: CGVector(dx: edge - panel.shown.minX, dy: 0), speed: panel.speed, fade: nil)
            }
            return
        }
        guard let panel else {
            // Under an artifact that closes it is there already.
            if desk.leavingViewer == nil { run.slideIn(view, from: edge - view.frame.minX) }
            return
        }
        let shift = panel.start(for: view.frame).dx
        let resizes = !run.reduced && !panelParts.isEmpty && abs(panel.frame.width - view.frame.width) > 1
        // (Nothing else moves with it: the chat is covered, or was.)
        if resizes { run.feel = .page }
        run.glide(view, by: CGVector(dx: shift, dy: 0), speed: panel.speed, stretches: !resizes)
        if resizes { settleInside(view, was: panel, shift: shift, on: desk, with: run) }
    }

    /// The panel fills the page, or goes back: its buttons stay where they are, and what it shows goes to its new column.
    private func settleInside(_ view: ProjectThreadsPanel, was panel: Place, shift: CGFloat, on desk: ProjectDeskView, with run: InkSettle) {
        let buttons: [NSView] = [view.newThreadButton, view.expandButton, view.panelButton]
        let anchored: [NSView] = buttons + view.leadingParts
        for button in buttons { run.glide(button, by: CGVector(dx: -shift, dy: 0), speed: CGVector(dx: -panel.speed.dx, dy: 0)) }
        // How far the text's left edge goes in the panel: everything the panel shows goes with it.
        let moved = Self.textEdge(of: view) - panelText
        let ahead = panelParts.first { !$0.view.isHidden && !anchored.contains($0.view) }?.place
        let held = ahead?.shift.dx ?? 0, speed = CGVector(dx: ahead?.speed.dx ?? 0, dy: 0)
        for part in panelParts where !part.view.isHidden && !anchored.contains(part.view) {
            run.glide(part.view, by: CGVector(dx: held - moved, dy: 0), speed: speed)
        }
        if shift > 0 {
            // (A thread's chat is as wide as the page at once: its left side isn't seen before the panel gets there.)
            view.clipsToBounds = true
            run.then { [weak view] in view?.clipsToBounds = false }
        }
        let band = ProjectThreadsPanel.tabRowHeight
        let was = panel.frame, now = view.frame
        if let list = picture?.ghost(NSRect(x: was.minX + 1, y: band, width: was.width - 1, height: was.height - band)) {
            // The old list fades over the new one, never over the chat.
            let opening = InkGhostView(opening: NSRect(x: panel.shown.minX + 1, y: band, width: max(was.width, now.width) - 1, height: list.frame.height))
            list.frame.origin = NSPoint(x: held, y: 0)
            opening.addSubview(list)
            desk.addSubview(opening, positioned: .above, relativeTo: view)
            run.leave(opening, by: CGVector(dx: -shift, dy: 0), speed: panel.speed, fade: InkSettle.T.fadeIn)
            run.leave(list, by: CGVector(dx: moved - held, dy: 0), speed: speed, fade: nil)
        }
        // Going back it is narrow at once, and starts at the page's left edge: its paper reaches on to the right.
        guard shift < 0, let edge = ToastMotion.snapshot(view, rect: NSRect(x: view.bounds.width - 1, y: 0, width: 1, height: view.bounds.height)) else { return }
        let strip = InkGhostView(picture: edge, frame: NSRect(x: now.maxX, y: 0, width: -shift, height: now.height))
        desk.addSubview(strip, positioned: .below, relativeTo: view)
        run.keep(strip)
        run.glide(strip, by: CGVector(dx: shift, dy: 0), speed: panel.speed)
    }

    private func settleViewer(_ desk: ProjectDeskView, opened: Bool, with run: InkSettle) {
        let edge = desk.bounds.width
        if let view = desk.viewer {
            if opened { run.slideIn(view, from: edge - view.frame.minX) }
        } else if let leaving = desk.leavingViewer, let viewer, viewer.view === leaving {
            let ghost = InkGhostView(keeping: leaving, frame: viewer.place.shown)
            // The panel that comes back is behind it.
            let covers = panel == nil && !desk.threadsPanel.isHidden
            desk.addSubview(ghost, positioned: covers ? .above : .below, relativeTo: desk.threadsPanel)
            run.leave(ghost, by: CGVector(dx: edge - viewer.place.shown.minX, dy: 0), speed: viewer.place.speed, fade: nil)
            run.then { ProjectDeskView.letGo(of: leaving) }
        }
    }
}

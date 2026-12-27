//
//  BrowserWindowController+Learn.swift
//  Aere Browser
//
//  (Learn Aere, docs/features/learn-aere.md) Learn Aere in a browser window: its tab, "Show Me in My Tabs" (Cue's card on the
//  real thing in the person's own window), where each move is noted, and the line that says where to find the page later.
//

import AppKit

/// A window's Learn Aere: the tab, and Cue's card over the window.
@MainActor
final class LearnWindowState {
    /// The tab's row in the sidebar (never a workspace item, never saved).
    let rowID = UUID()
    fileprivate(set) var isOpen = false
    /// The page fills the page card over `over`, the item selected under it.
    var isFront = false
    fileprivate(set) var over: UUID?
    fileprivate(set) var page: LearnPageView?
    fileprivate(set) var cards: CueCardLayer?
    /// The move Show Me shows now.
    fileprivate(set) var shown: AereMove?
    fileprivate var observer: NSObjectProtocol?
    /// The five moves, in the practice window.
    var walk: PracticeWalk?
}

extension BrowserWindowController {
    // MARK: The tab

    /// True while the page card shows Learn Aere (selecting anything else, by any path, ends it).
    var isShowingLearn: Bool { learn.isOpen && learn.isFront && learn.over == selectedItemID && !isShowingAgentChat }

    var learnPage: LearnPageView {
        if let page = learn.page { return page }
        let page = LearnPageView()
        page.onShowMe = { [weak self] move in self?.showMe(move) }
        page.onFiveMoves = { AereAppController.shared.startFiveMoves() }
        learn.page = page
        return page
    }

    /// Opens Learn Aere as a tab of this window, on `move` if given. A private window has none: it opens in another one.
    func showLearn(_ move: AereMove? = nil) {
        guard !isIncognito else {
            AereAppController.shared.showLearn(move)
            return
        }
        commandBar.dismiss()
        rootView.dismissOverlay()
        endShowMe()
        // Cue's card, a tip's too, would lie over the page.
        dropTips()
        learn.cards?.clear()
        if projectSide == .agents { setProjectSide(.tabs) }
        learn.isOpen = true
        learn.over = selectedItemID
        bringLearnToFront()
        if let move { learnPage.open(move) }
    }

    /// The page under Learn Aere comes back; `closing` takes the tab away too.
    func leaveLearn(closing: Bool = false) {
        let wasFront = isShowingLearn
        learn.isFront = false
        if closing {
            learn.isOpen = false
            learn.page = nil
        }
        reloadSidebar()
        refreshSelection()
        if wasFront { focusSelectedContent() }
    }

    /// The tab under Learn Aere was closed: the page stays, over the tab selected now.
    func keepLearnInFront() { learn.over = selectedItemID }

    func learnTabItemMenu() -> ItemMenu? {
        guard learn.isOpen else { return nil }
        return ItemMenu(open: [.init("Open Learn Aere", "aere.menu.learn.open") { [weak self] in self?.showLearn() }],
                        close: .init("Close Learn Aere", "aere.menu.learn.close") { [weak self] in self?.leaveLearn(closing: true) })
    }

    /// The window is closing.
    func endLearn() {
        learn.walk?.windowWillClose()
        learn.walk = nil
        endShowMe()
        learn.cards?.clear()
        learn.page = nil
    }

    // MARK: What was used

    /// `move` was used here. A private window never tells (the practice window is no secret).
    func noteMove(_ move: AereMove) {
        guard !isIncognito || workspace.isPractice else { return }
        AereMoveLog.note(move, in: self)
    }

    // MARK: Cue's card

    /// The layer Cue's cards are on: over the window's own views, under its cards (they are added later).
    var cueCards: CueCardLayer {
        if let layer = learn.cards { return layer }
        let layer = CueCardLayer(frame: rootView.bounds)
        layer.page = { [weak self] in self.map { $0.rootView.container.convert($0.rootView.container.cardRect, to: $0.rootView) } ?? .zero }
        layer.isCovered = { [weak self] in self.map { $0.capture.overlay != nil || $0.capture.isRunning } ?? false }
        if let overlay = rootView.overlay {
            rootView.addSubview(layer, positioned: .below, relativeTo: overlay)
        } else {
            rootView.addSubview(layer)
        }
        learn.cards = layer
        return layer
    }

    /// Where `view` is in the window's root view, when it can be seen.
    func learnRect(_ view: NSView?) -> NSRect? {
        guard let view, view.window === window, !view.isHiddenOrHasHiddenAncestor else { return nil }
        let isInSidebar = view.isDescendant(of: rootView.sidebar) || view.isDescendant(of: rootView.header)
        if isInSidebar, rootView.isSidebarCollapsed, !rootView.isSidebarRevealed { return nil }
        // (A view that doesn't clip also counts what is seen around it: a row scrolled away would pass.)
        let seen = view.visibleRect.intersection(view.bounds)
        guard seen.height >= min(12, view.bounds.height), seen.width > 0 else { return nil }
        return rootView.convert(view.bounds, from: view)
    }

    private func learnTarget(of move: AereMove) -> NSRect? {
        let sidebar = rootView.sidebar
        func row(_ id: UUID?) -> NSView? { id.flatMap { sidebar.row(for: $0) } }
        func pill(_ button: NSView) -> NSRect? { learnRect(button) ?? learnRect(sidebar.addressPill) }
        switch move {
        case .goAnywhere, .keyword, .findTab, .meaning, .sketchbook, .note: return learnRect(sidebar.newTabButton)
        case .split: return learnRect(row(tabToDrag))
        case .group: return learnRect(sidebar.tidyTabsButton)
        case .hide, .side: return learnRect(rootView.header.sidebarToggle)
        case .pin: return learnRect(row(selectedItemID) ?? row(tabToDrag))
        case .spaces, .paint, .betterSpace: return learnRect(sidebar.spaceDots.first { $0.isCurrent })
        case .archive, .library, .downloads: return learnRect(sidebar.libraryButton)
        case .reader, .ask, .handoff: return learnRect(sidebar.addressPill)
        case .translate: return pill(sidebar.translateButton)
        case .summary: return pill(sidebar.aiButton)
        case .ads, .cookies, .links, .developer: return pill(sidebar.sitePermissionsButton)
        case .project where rootView.tabsOnTop: return learnRect(sidebar.top.agentsTab)
        case .agent, .project, .monitor: return learnRect(sidebar.agentButton)
        case .voice: return learnRect(rootView.cue)
        case .capture, .reopen, .recent, .sleep, .fold, .preview, .video, .spotlight, .privateLock, .paperPlane, .flightPaths, .extensions: return nil
        }
    }

    /// The first tab of the list that isn't on the page: the one to drag beside it.
    var tabToDrag: UUID? {
        let shown = Set(displayedItemIDs)
        return workspace.visibleTabItems(in: currentSpace).first { !shown.contains($0.id) && $0.section != .favorite }?.id
    }

    /// A tab going from its row to the far side of the page, where a drop splits it (its middle takes none); nothing while
    /// one really is dragged.
    func splitGlide(of id: UUID?) -> CueGlide? {
        guard let id, rootView.sidebar.dragState == nil, currentSplitGroup == nil, let row = rootView.sidebar.row(for: id),
              let from = learnRect(row) else { return nil }
        let page = rootView.container.convert(rootView.container.cardRect, to: rootView)
        let to = NSPoint(x: page.minX + page.width * (rootView.isMirrored ? 0.14 : 0.86), y: page.midY)
        return CueGlide(title: workspace.items[id]?.displayTitle ?? "", from: from, to: to)
    }

    // MARK: Show me

    /// "Show Me in My Tabs": the page goes and Cue's card points at the real thing here. `isAnswer`: it answers a "how do I…" of
    /// the Command Bar, so there is no page to go back to.
    func showMe(_ move: AereMove, isAnswer: Bool = false) {
        if isShowingLearn || !isAnswer { leaveLearn() }
        endShowMe()
        yieldTip()
        learn.shown = move
        if move != .hide || rootView.isSidebarCollapsed { rootView.setSidebarCollapsed(false, animated: true) }
        let act = learnAction(of: move)
        let layer = cueCards
        layer.onGo = { [weak self] in
            guard let self else { return }
            guard let act else { return self.endShowMe() }
            // A lock itself is never noted: it would say that a private window was open, and when.
            if move == .privateLock { self.noteMove(move) }
            // Its card would lie over what it opens.
            self.learn.cards?.leave { act() }
        }
        layer.onOther = { [weak self] in
            if isAnswer {
                _ = self?.closeShowMe()
                return
            }
            self?.endShowMe()
            self?.showLearn(move)
        }
        layer.onClose = { [weak self] in _ = self?.closeShowMe() }
        layer.show(CueCard(title: move.title, text: move.steps.prefix(2).joined(separator: " "), keys: move.keys,
                           button: act == nil ? "Got It" : isAnswer ? "Do It Now" : "Do It for Me",
                           other: !isAnswer ? "Back" : act == nil ? nil : "Close"),
                   target: { [weak self] in self?.learnTarget(of: move) },
                   way: { [weak self] in move == .split ? self?.splitGlide(of: self?.tabToDrag) : nil })
        learn.observer = NotificationCenter.default.addObserver(forName: AereMoveLog.didUseNotification, object: nil, queue: .main) { [weak self] note in
            // Some moves happen in no window in particular (a setting, a download).
            let place = note.object.map { ObjectIdentifier($0 as AnyObject) }
            let used = note.userInfo?["move"] as? AereMove
            MainActor.assumeIsolated {
                guard let self, used == move, self.learn.shown == move, place == nil || place == ObjectIdentifier(self) else { return }
                if let layer = self.learn.cards, layer.isShowing { layer.celebrate { [weak self] in self?.endShowMe() } } else { self.endShowMe() }
            }
        }
    }

    /// Esc or ×. False when there is no such card.
    func closeShowMe() -> Bool {
        guard learn.shown != nil, let layer = learn.cards, layer.isShowing else { return false }
        layer.leave { [weak self] in self?.endShowMe() }
        return true
    }

    func endShowMe() {
        if let observer = learn.observer { NotificationCenter.default.removeObserver(observer) }
        learn.observer = nil
        guard learn.shown != nil else { return }
        learn.shown = nil
        learn.cards?.clear()
    }

    /// What "Do It for Me" does; nil where only the person can.
    private func learnAction(of move: AereMove) -> (() -> Void)? {
        func key(_ shortcut: BrowserShortcut) -> () -> Void { { [weak self] in _ = self?.perform(shortcut) } }
        func command(_ command: AppCommand) -> () -> Void { { [weak self] in self?.run(command) } }
        let hasPage = !hasNoPageSelected && selectedTab is WebKitTab
        switch move {
        case .goAnywhere, .findTab: return key(.newTab)
        case .split: return hasPage ? key(.addSplitPane) : nil
        case .group: return offersTidyButton ? key(.tidyTabs) : nil
        case .capture: return key(.captureRegion)
        case .hide: return key(.toggleSidebar)
        case .reopen: return closedItems.isEmpty ? nil : key(.reopenClosedTab)
        case .paint: return command(.spaceColor)
        case .side: return command(rootView.tabsOnTop ? (AereSettings.shared.tabsSide == .right ? .tabsOnRight : .tabsOnLeft) : .sidebarSide)
        case .reader: return pageToolIsAvailable(.reader) ? key(.reader) : nil
        case .ask: return hasPage ? key(.find) : nil
        case .summary: return hasPage ? key(.summarisePage) : nil
        case .translate: return hasPage ? command(.translatePage) : nil
        case .meaning: return key(.showHistory)
        case .sketchbook: return command(.newEasel)
        case .note: return key(.newNote)
        case .library, .archive: return key(.showLibrary)
        case .downloads: return command(.showDownloads)
        case .privateLock: return key(.newIncognitoWindow)
        case .paperPlane: return key(.newLittleArc)
        case .flightPaths: return command(.airTraffic)
        case .extensions: return command(.extensions)
        case .agent: return AereSettings.shared.agentsEnabled ? key(.toggleAgentPane) : nil
        case .project: return AereSettings.shared.agentsEnabled ? command(.newProject) : nil
        default: return nil
        }
    }

    // MARK: Where to find it later

    /// "Learn Aere is always in Help", after the five moves; not to someone who is looking at it.
    func showLearnReminder() {
        guard !isShowingLearn else { return }
        let toast = UndoToastView(identifier: "aere.learnReminder", label: "Learn Aere", undoIdentifier: "aere.learnReminder.open", seedName: "learnReminder")
        toast.undoTitle = "Open"
        toast.playsUndoFlourish = false
        toast.onUndo = { [weak self, weak toast] in
            toast?.removeFromSuperview()
            self?.showLearn()
        }
        toast.present("Learn Aere is always in Help", seconds: 8, in: rootView, anchor: rootView.toastAnchor)
    }
}

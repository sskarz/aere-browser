//
//  AgentMonitorController.swift
//  Aere Browser
//
//  (M18b, stream monitor-view) Renders `AgentMonitorCenter` as the floating monitor. One panel for every session:
//  the shown session's live tab in the lens, the others as thumbnails (start order). Folded = the pill, which stays
//  while any entry exists unless Settings ▸ Agents ▸ "Show a floating monitor" (`aere.agents.showMonitor`) is off.
//
//  Zero cost: with no entry only the center's change observer exists (no panel, timer, display link or other
//  observer). The settings observer lives while entries exist; the cursor / window observers while the panel exists.
//  Under the XCTest host the monitor stays off unless a test sets `enabledUnderTests` (existing agent tests keep their
//  web views in the agent window).
//
//  Buttons (real session API, `AgentSessionManager`): Take over = pause (`takeOver(tab:)`) + Expand; Pause / Resume (Give
//  back) = `takeOver(tab:)` / `giveBack(tab:)` without bringing anything in front; Stop = `stop(tab:)`; Expand (a press on the
//  page, or Open once the agent is done) = the web view goes back to its pane and the tab's window comes in front
//  (user-initiated; under tests recorded, never activated).
//

import AppKit
import Foundation
import WebKit

/// What Expand / Take over ask for (`AgentMonitorController.expandHandler`).
struct AgentMonitorExpandRequest: Equatable {
    let sessionID: AgentSessionID
    let tabID: UUID
    /// True when it came from Take over (the agent was paused first).
    let fromTakeOver: Bool
}

@MainActor
final class AgentMonitorController {
    static let shared = AgentMonitorController()

    // MARK: Hooks (tests)

    /// Under the XCTest host the monitor runs only when this is set (reset in `resetForTests`).
    static var enabledUnderTests = false
    /// Presses are ignored for this long after the panel appears or its buttons move.
    static var pressGuardSeconds: TimeInterval = 0.5
    /// THE one entry point of Expand and Take over (after it paused): the web view is already back in its pane when it
    /// runs. The default is the real-app behaviour (the agent tab's window comes in front; nothing under tests). The
    /// Agent pane replaces it (e.g. to show the live tab as its Watch tab); `resetForTests` restores the default.
    static var expandHandler: @MainActor (AgentMonitorExpandRequest) -> Void = AgentMonitorController.bringAgentTabInFront
    /// Thumbnails are re-snapshotted at most this often per session (and only after the entry changed).
    static let thumbnailRefreshInterval: TimeInterval = 1.0

    // MARK: State

    private(set) var panel: AgentMonitorPanel?
    private var lender: AgentMonitorLender?
    private(set) var shownSessionID: AgentSessionID?
    private var chosenSessionID: AgentSessionID?
    private(set) var isFolded = false
    private(set) var status: AgentMonitorLender.Status = .noPage
    /// Tabs the user expanded (shown in their window: the monitor shows the face until that window stops being main).
    private var expandedTabs: Set<UUID> = []
    /// Sessions whose tab the person took over from the card (true once the agent was seen paused): they get Give back, not
    /// Resume, until the agent goes on.
    private var takenOver: [AgentSessionID: Bool] = [:]
    /// Tests: every Expand (and Take over) press, by tab.
    private(set) var expandRequests: [UUID] = []
    /// Tests: the same presses with their session and origin.
    private(set) var expandRequestLog: [AgentMonitorExpandRequest] = []
    private var thumbnailImages: [AgentSessionID: NSImage] = [:]
    /// (#1643) Sessions whose last still came back one flat colour (shown as "No page", re-taken on the next change).
    private var blankThumbnails: Set<AgentSessionID> = []
    /// Blank stills in a row per session: a page that hadn't painted yet is tried again, at most
    /// `blankThumbnailRetries` times (throttled like every still), then only after its entry changes.
    private var blankAttempts: [AgentSessionID: Int] = [:]
    static let blankThumbnailRetries = 3
    private var thumbnailTakenAt: [AgentSessionID: TimeInterval] = [:]
    private var thumbnailEntries: [AgentSessionID: AgentMonitorEntry] = [:]
    private var thumbnailWork: DispatchWorkItem?
    /// Tests: thumbnails snapshotted so far.
    private(set) var thumbnailSnapshotCount = 0
    private var pageSizes: [UUID: NSSize] = [:]
    private var cursorView: AgentMonitorCursorView?
    private var centerObserver: NSObjectProtocol?
    private var settingsObserver: NSObjectProtocol?
    private var panelObservers: [NSObjectProtocol] = []
    private var isRefreshing = false
    /// (2026-12-12, owner) Every listed session's page is in front of the person (its tab selected in a window they can
    /// see, or its agent window in front): the panel is ordered out, and comes back when they look elsewhere.
    private(set) var isHiddenWhileViewed = false
    /// The panel is ordered in (it starts out ordered out while the person is already looking at the page).
    private var isPresented = false
    /// The panel got its first place (the screen's bottom-right corner); later showings keep where it was put.
    private var isPlaced = false
    private var viewRefreshPending = false

    private var isTestHost: Bool { AereLaunchOptions.current.isXCTestHost }
    private var isTestingUI: Bool { AereLaunchOptions.current.isXCTestHost || AereLaunchOptions.current.isUITesting }

    /// The monitor may show (setting on; under the XCTest host only when a test asks).
    var isAllowed: Bool { AereSettings.shared.agentsShowMonitor && (!isTestHost || Self.enabledUnderTests) }

    /// Tests: how many observers this controller holds right now.
    var observerCount: Int { (centerObserver == nil ? 0 : 1) + (settingsObserver == nil ? 0 : 1) + panelObservers.count }
    var hasPendingThumbnailWork: Bool { thumbnailWork != nil }
    var lentWebView: WKWebView? { lender?.webView }
    var lensView: AgentMonitorLensView? { panel?.card.viewport.lens }
    var retakeCount: Int { lender?.retakeCount ?? 0 }

    func install() {
        AgentMarkingHooks.tabDidClose = { tabID in AgentMonitorController.shared.tabDidClose(tabID) }
        guard centerObserver == nil else { return }
        centerObserver = NotificationCenter.default.addObserver(forName: AgentMonitorCenter.didChangeNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func resetForTests() {
        tearDown()
        chosenSessionID = nil
        isFolded = false
        takenOver = [:]
        expandedTabs = []
        expandRequests = []
        expandRequestLog = []
        pageSizes = [:]
        thumbnailSnapshotCount = 0
        Self.enabledUnderTests = false
        Self.pressGuardSeconds = 0.5
        Self.expandHandler = AgentMonitorController.bringAgentTabInFront
    }

    // MARK: Refresh

    /// The entries the monitor lists: start order, never an incognito tab's.
    func displayEntries() -> [AgentMonitorEntry] {
        AgentMonitorCenter.shared.entries
            .filter { entry in
                guard let tabID = entry.tabID else { return true }
                let workspace = AereAppController.shared.openWorkspaces.first { $0.items[tabID] != nil }
                return workspace?.isIncognito != true
            }
            .sorted { $0.startedAt < $1.startedAt }
    }

    func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let entries = displayEntries()
        // (Also while nothing shows: given back on the page, a tab the agent hands over again is not the person's yet.)
        for (session, wasPaused) in takenOver {
            let isPaused = entries.first { $0.sessionID == session }?.isPaused
            if isPaused == true { takenOver[session] = true } else if isPaused == nil || wasPaused { takenOver[session] = nil }
        }
        guard !entries.isEmpty else { return tearDown() }
        observeSettings()
        // (Your Machines, step 3) Aere was quit and stayed for its agents: nothing of it is on the screen.
        guard isAllowed, !KeepWorking.shared.isAway else { return closePanel() }

        let ids = Set(entries.map(\.sessionID))
        if let chosen = chosenSessionID, !ids.contains(chosen) { chosenSessionID = nil }
        // (2026-12-12, owner) A session whose page the person is looking at needs no picture-in-picture: the monitor
        // shows another one, or hides while every page is in front of them.
        let watchable = entries.filter { !isViewedByPerson($0) }
        guard !watchable.isEmpty else { return hideWhileViewed() }
        let entry = watchable.first { $0.sessionID == chosenSessionID }
            ?? watchable.first { $0.state.needsUser }
            ?? watchable[watchable.count - 1]
        let switched = shownSessionID != entry.sessionID
        if switched { lender?.giveBack() }
        shownSessionID = entry.sessionID
        for session in Set(thumbnailImages.keys).union(thumbnailEntries.keys).union(blankThumbnails) where !ids.contains(session) {
            thumbnailImages[session] = nil
            thumbnailTakenAt[session] = nil
            thumbnailEntries[session] = nil
            blankThumbnails.remove(session)
            blankAttempts[session] = nil
        }
        let names = Self.displayNames(entries)

        let created = panel == nil
        let panel = ensurePanel()
        let lender = self.lender!
        lender.dropIfStale()

        // The page: lent when unfolded and allowed, else back where it belongs.
        var tab: WebKitTab?
        if let tabID = entry.tabID { tab = AgentTabLookup.tab(AgentTabID(tabID)) }
        if !isFolded, let tab {
            status = lender.lend(tab, expanded: expandedTabs.contains(tab.id), fallbackSize: fallbackPageSize())
        } else {
            lender.giveBack()
            status = tab == nil ? .noPage : .shownInWindow
            if tab != nil, isFolded { status = .noPage }
        }
        // The lens just gave the page back to a window now in front (an agent window became main): hide on the next pass.
        if status == .shownInWindow, isViewedByPerson(entry) { scheduleViewRefresh() }
        var pageSize = lender.pageSize
        if pageSize == nil, let size = tab?.webView?.frame.size, size.width >= 2, size.height >= 2 { pageSize = size }
        if let tabID = entry.tabID {
            if let pageSize { pageSizes[tabID] = pageSize } else { pageSize = pageSizes[tabID] }
        }

        let card = panel.card
        let listed = thumbnailList(entries, shown: entry.sessionID)
        let ended = Self.hasEnded(entry.sessionID)
        // It needs the person, and they have the tab already, however they got there: nothing left to take over.
        let isWithPerson = entry.state.needsUser && tab?.state.agentControl?.personHasControl == true
        let mode = AgentMonitorDockMode(entry, ended: ended, taken: takenOver[entry.sessionID] != nil || isWithPerson)
        let hasStop = entry.tabID != nil && mode != .over
        let moved = card.layout(aspect: AgentMonitorLayout.viewportAspect(for: pageSize), thumbnailCount: listed.count,
                                mode: mode, ended: ended, hasPage: entry.tabID != nil,
                                message: AgentMonitorCardView.message(for: entry))
        card.apply(Self.named(entry, names))
        panel.pill.apply(Self.named(entry, names))
        panel.pill.setHasStop(hasStop)
        for overlay in [panel.cardOverlay, panel.pillOverlay] { overlay.hasStop = hasStop }
        wireButtons(entry)
        layoutLens(pageSize: pageSize, entry: entry)
        for (index, view) in card.thumbnails.enumerated() where index < listed.count {
            let item = listed[index]
            applyThumbnail(view, item, names: names, selected: item.sessionID == entry.sessionID)
            view.onPress = { [weak self] in self?.select(item.sessionID) }
        }

        let foldChanged = panel.isFolded != isFolded
        let animated = !created && isPresented && foldChanged && !isTestingUI && !AereTheme.reduceMotion && panel.isVisible
        panel.layoutSurface(folded: isFolded, animated: animated, firstPlacement: !isPlaced)
        isPlaced = true
        let appearing = !isPresented
        if created || appearing || moved || switched || foldChanged { panel.armPressGuard() }
        isHiddenWhileViewed = false
        applyAttention(entry)
        if appearing {
            isPresented = true
            present(panel)
        }
        card.refreshPointing()
        scheduleThumbnails(entries)
    }

    /// The card shows this session, and the pointer is over its page.
    func isPointed(at session: AgentSessionID) -> Bool { isPresented && shownSessionID == session && panel?.card.isPointing == true }

    /// (2026-12-12, owner) The person looks at the page of every listed session: no panel on screen. The panel (with its
    /// place and its observers) is kept, ordered out; nothing in it animates or is lent.
    private func hideWhileViewed() {
        let panel = ensurePanel()
        lender?.giveBack()
        thumbnailWork?.cancel()
        thumbnailWork = nil
        cursorView?.removeFromSuperview()
        cursorView = nil
        panel.cardOverlay.apply(nil, folded: false, cardRect: .zero, reduceMotion: true)
        panel.pillOverlay.apply(nil, folded: true, cardRect: .zero, reduceMotion: true)
        if isPresented { panel.orderOut(nil) }
        panel.card.setPointing(false)
        isPresented = false
        isHiddenWhileViewed = true
        shownSessionID = nil
        status = .shownInWindow
    }

    /// The person can see `entry`'s page right now: its web view is in a window in front of them (a visible window of
    /// theirs that isn't covered, or an agent window that is key / main or was just expanded), not in the lens.
    func isViewedByPerson(_ entry: AgentMonitorEntry) -> Bool {
        guard let tabID = entry.tabID, let tab = AgentTabLookup.tab(AgentTabID(tabID)), !tab.isClosed,
              let view = tab.webView, view.superview != nil, view.superview !== lender?.lens,
              let window = view.shownWindow, !(window is AgentMonitorPanel) else { return false }
        guard AgentMonitorLender.isShownToUser(view, expanded: expandedTabs.contains(tabID)) else { return false }
        // In a browser window only a page in a tab pane counts: a page leaving in the tab-switch fade (the blend's ghost)
        // is on its way out (the blend's end refreshes again).
        if AereAppController.shared.browserControllers.contains(where: { $0.window === window }),
           !(view.superview is TabPaneView) { return false }
        // Under the XCTest host windows sit behind other apps (occluded) by design.
        return isTestHost || window.occlusionState.contains(.visible)
    }

    /// A window's selected tab changed (`BrowserWindowController.refreshSelection`): the person may have opened or
    /// left an agent's page. One refresh a turn later; nothing while no panel exists.
    func selectionDidChange() {
        guard panel != nil else { return }
        scheduleViewRefresh()
    }

    private func scheduleViewRefresh() {
        guard !viewRefreshPending else { return }
        viewRefreshPending = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.viewRefreshPending = false
                if self.panel != nil { self.refresh() }
            }
        }
    }

    /// (#1643) A tab closed: if a listed session shows it, its thumbnail turns to "No page" (a turn later, once the
    /// tab is out of the lookup). Nothing happens while no entry exists.
    func tabDidClose(_ tabID: UUID) {
        guard panel != nil, AgentMonitorCenter.shared.entries.contains(where: { $0.tabID == tabID }) else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    /// (#1642) The session behind an entry is gone (closed by its client, or it ended while it needed the person).
    static func hasEnded(_ session: AgentSessionID) -> Bool {
        AgentSessionManager.shared.sessions[session].map { $0.isClosed } ?? true
    }

    /// (#1644) Names as shown: sessions of the same agent are told apart by start order ("claude-code", then
    /// "claude-code · 2", …); a name used once stays as it is.
    static func displayNames(_ entries: [AgentMonitorEntry]) -> [AgentSessionID: String] {
        var totals: [String: Int] = [:]
        for entry in entries { totals[entry.agentName, default: 0] += 1 }
        var seen: [String: Int] = [:]
        var names: [AgentSessionID: String] = [:]
        for entry in entries {
            let count = (seen[entry.agentName] ?? 0) + 1
            seen[entry.agentName] = count
            names[entry.sessionID] = totals[entry.agentName, default: 1] > 1 && count > 1
                ? "\(entry.agentName) · \(count)" : entry.agentName
        }
        return names
    }

    static func named(_ entry: AgentMonitorEntry, _ names: [AgentSessionID: String]) -> AgentMonitorEntry {
        var copy = entry
        if let name = names[entry.sessionID] { copy.agentName = name }
        return copy
    }

    /// (#1643) A thumbnail never shows a blank picture: a session whose tab is gone (closed, no web view) or whose still
    /// came back one flat colour shows "No page".
    private func applyThumbnail(_ view: AgentMonitorThumbnailView, _ item: AgentMonitorEntry,
                                names: [AgentSessionID: String], selected: Bool) {
        // A blank still shows "…" while it is tried again, "No page" once the retries are used up.
        var noPage = blankThumbnails.contains(item.sessionID)
            && (blankAttempts[item.sessionID] ?? 0) >= Self.blankThumbnailRetries
        if let tabID = item.tabID, AgentTabLookup.tab(AgentTabID(tabID))?.webView == nil {
            noPage = true
            thumbnailImages[item.sessionID] = nil
        }
        view.apply(Self.named(item, names), image: thumbnailImages[item.sessionID], selected: selected, noPage: noPage)
    }

    /// The sessions with a thumbnail: all of them up to `maxThumbnails`; beyond that the oldest, with the shown one kept.
    private func thumbnailList(_ entries: [AgentMonitorEntry], shown: AgentSessionID) -> [AgentMonitorEntry] {
        let limit = AgentMonitorLayout.maxThumbnails
        guard entries.count > limit else { return entries }
        var list = Array(entries.prefix(limit))
        if !list.contains(where: { $0.sessionID == shown }), let item = entries.first(where: { $0.sessionID == shown }) {
            list[limit - 1] = item
        }
        return list
    }

    private func fallbackPageSize() -> NSSize {
        // (#1632) The agent window's page pane (what the tab gets when that window hosts it), else its content view.
        for controller in AgentSessionManager.shared.windows.controllers {
            guard let content = controller.window?.contentView, let host = Self.hostContainer(in: content) else { continue }
            content.layoutSubtreeIfNeeded()
            let size = host.primaryPane.bounds.size
            if size.width >= 2, size.height >= 2 { return size }
        }
        if let size = AgentSessionManager.shared.windows.controllers.first?.window?.contentView?.bounds.size,
           size.width >= 2, size.height >= 2 {
            return size
        }
        return NSSize(width: 1280, height: 800)
    }

    private static func hostContainer(in view: NSView) -> WebViewHostContainerView? {
        if let host = view as? WebViewHostContainerView { return host }
        for sub in view.subviews { if let host = hostContainer(in: sub) { return host } }
        return nil
    }

    private func layoutLens(pageSize: NSSize?, entry: AgentMonitorEntry) {
        guard let panel else { return }
        let viewport = panel.card.viewport
        let lens = viewport.lens
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if status == .live, let size = pageSize {
            lens.isHidden = false
            lens.frame = AgentMonitorLayout.fit(size, in: viewport.bounds)
            lens.bounds = NSRect(origin: .zero, size: size)
            viewport.showFace(nil)
        } else {
            lens.isHidden = true
            lens.frame = viewport.bounds
            lens.bounds = NSRect(origin: .zero, size: viewport.bounds.size)
            cursorView?.removeFromSuperview()
            cursorView = nil
            let text: String
            switch status {
            case .shownInWindow: text = isFolded ? "" : "Shown in your window"
            case .noPage, .live: text = entry.tabID == nil ? "Starting…" : "Waiting for the page…"
            }
            viewport.showFace(text)
        }
    }

    private func applyAttention(_ entry: AgentMonitorEntry?) {
        guard let panel else { return }
        let reduce = AereTheme.reduceMotion
        panel.cardOverlay.showsNote = panel.card.hasPage
        panel.cardOverlay.apply(isFolded ? nil : entry, folded: false, cardRect: panel.cardRectInOverlay, reduceMotion: reduce)
        panel.pillOverlay.apply(isFolded ? entry : nil, folded: true, cardRect: panel.pillRectInOverlay, reduceMotion: reduce)
    }

    // MARK: Panel

    private func ensurePanel() -> AgentMonitorPanel {
        if let panel { return panel }
        let panel = AgentMonitorPanel(isTesting: isTestingUI)
        let lender = AgentMonitorLender(lens: panel.card.viewport.lens)
        lender.onLost = { [weak self] in self?.refresh() }
        self.panel = panel
        self.lender = lender
        panel.card.foldButton.onPress = { [weak self] in self?.setFolded(true) }
        panel.pill.onPress = { [weak self] in self?.setFolded(false) }
        observePanelEvents()
        return panel
    }

    private func present(_ panel: AgentMonitorPanel) {
        AereMoveLog.note(.monitor)
        if isTestingUI {
            panel.orderBack(nil)
            return
        }
        if AereTheme.reduceMotion {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
            return
        }
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = AereMotion.Timing.agentMonitorIn
            context.timingFunction = AereMotion.Curve.fastStart.timingFunction
            panel.animator().alphaValue = 1
        }
    }

    /// No panel any more (setting off, or the last entry went); entries may still exist.
    private func closePanel() {
        thumbnailWork?.cancel()
        thumbnailWork = nil
        lender?.giveBack()
        cursorView?.removeFromSuperview()
        cursorView = nil
        for observer in panelObservers { NotificationCenter.default.removeObserver(observer) }
        panelObservers = []
        if let panel {
            panel.cardOverlay.apply(nil, folded: false, cardRect: .zero, reduceMotion: true)
            panel.pillOverlay.apply(nil, folded: true, cardRect: .zero, reduceMotion: true)
            panel.orderOut(nil)
            panel.close()
        }
        panel = nil
        lender = nil
        shownSessionID = nil
        status = .noPage
        isPresented = false
        isPlaced = false
        isHiddenWhileViewed = false
    }

    /// Nothing runs: no panel and no observer but the center's.
    private func tearDown() {
        closePanel()
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        settingsObserver = nil
        thumbnailImages = [:]
        blankThumbnails = []
        blankAttempts = [:]
        thumbnailTakenAt = [:]
        thumbnailEntries = [:]
        expandedTabs = []
        takenOver = [:]
        isFolded = false
        chosenSessionID = nil
    }

    private func observeSettings() {
        guard settingsObserver == nil else { return }
        settingsObserver = NotificationCenter.default.addObserver(forName: AereSettings.didChangeNotification, object: nil,
                                                                  queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if (self.panel != nil) != self.isAllowed { self.refresh() }
            }
        }
    }

    private func observePanelEvents() {
        let center = NotificationCenter.default
        panelObservers.append(center.addObserver(forName: AgentMonitorCenter.cursorNotification, object: nil,
                                                 queue: .main) { [weak self] note in
            let tab = note.userInfo?["tab"] as? UUID
            let point = (note.userInfo?["point"] as? NSValue)?.pointValue
            MainActor.assumeIsolated {
                guard let tab, let point else { return }
                self?.showCursor(at: point, tabID: tab)
            }
        })
        // An agent window the user looks at gets its page back; when they leave it the lens takes it again.
        for name in [NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification] {
            panelObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let window = note.object as? NSWindow
                let resigned = note.name == NSWindow.didResignMainNotification
                MainActor.assumeIsolated {
                    guard let self, let window, !(window is AgentMonitorPanel),
                          let controller = AereAppController.shared.browserControllers.first(where: { $0.window === window }),
                          AgentSessionManager.shared.windows.isAgentWindow(controller) else { return }
                    if resigned { self.expandedTabs = [] }
                    self.refresh()
                }
            })
        }
        // (2026-12-12) A window of the person's covered / uncovered, minimized or closed: the page they were looking at
        // may have gone out of sight (the monitor comes back) or into it (it hides).
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification] {
            panelObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let window = note.object as? NSWindow
                MainActor.assumeIsolated {
                    guard let self, let window, !(window is AgentMonitorPanel),
                          AereAppController.shared.browserControllers.contains(where: { $0.window === window }) else { return }
                    self.scheduleViewRefresh()
                }
            })
        }
    }

    // MARK: Actions

    private func wireButtons(_ entry: AgentMonitorEntry) {
        guard let card = panel?.card else { return }
        let session = entry.sessionID
        card.takeOverButton.onPress = { [weak self] in self?.perform(.takeOver, session: session) }
        card.pauseButton.onPress = { [weak self] in self?.perform(.pause, session: session) }
        card.resumeButton.onPress = { [weak self] in self?.perform(.resume, session: session) }
        for button in [card.stopButton, panel?.pill.stopButton] { button?.onPress = { [weak self] in self?.perform(.stop, session: session) } }
        for button in [card.expandButton, card.openButton] { button.onPress = { [weak self] in self?.perform(.expand, session: session) } }
    }

    enum Action { case takeOver, pause, resume, stop, expand }

    func perform(_ action: Action, session: AgentSessionID) {
        guard let entry = AgentMonitorCenter.shared.entry(for: session), let tabID = entry.tabID else { return }
        let sessions = AgentSessionManager.shared
        let attention = AgentAttentionModel.shared
        if attention.isWaitingForLook(session) {
            // (#1640) The session ended while it needed the person: any button is them looking (no session to pause).
            switch action {
            case .takeOver, .expand: expand(tabID, session: session, fromTakeOver: action == .takeOver)
            case .stop: attention.stopped(session); return
            case .pause, .resume: break
            }
            attention.personLooked(session)
            return
        }
        switch action {
        case .takeOver:
            takenOver[session] = entry.isPaused
            sessions.takeOver(tab: tabID)
            expand(tabID, session: session, fromTakeOver: true)
        case .pause:
            sessions.takeOver(tab: tabID)
        case .resume:
            sessions.giveBack(tab: tabID)
        case .stop:
            sessions.stop(tab: tabID)
        case .expand:
            expand(tabID, session: session, fromTakeOver: false)
        }
    }

    /// Shows the agent's tab where it belongs: the web view goes back to its pane, then the one `expandHandler` runs.
    private func expand(_ tabID: UUID, session: AgentSessionID, fromTakeOver: Bool) {
        expandedTabs.insert(tabID)
        lender?.giveBack()
        expandRequests.append(tabID)
        let request = AgentMonitorExpandRequest(sessionID: session, tabID: tabID, fromTakeOver: fromTakeOver)
        expandRequestLog.append(request)
        Self.expandHandler(request)
        refresh()
    }

    /// The default `expandHandler`: the tab's window comes in front and Aere is activated (the user pressed a button;
    /// activating is theirs to ask). Under tests nothing activates.
    static func bringAgentTabInFront(_ request: AgentMonitorExpandRequest) {
        // (M18 Phase 5) The Agent pane shows the session's chat and its tab (Watch) in the person's front window.
        if AgentPaneFeature.handleExpand(request) { return }
        guard !AereLaunchOptions.current.isXCTestHost, !AereLaunchOptions.current.isUITesting else { return }
        let tabID = request.tabID
        let app = AereAppController.shared
        let agentWindows = AgentSessionManager.shared.windows.controllers
        let controller = agentWindows.first { $0.workspace.items[tabID] != nil && $0.selectedTabID == tabID }
            ?? agentWindows.first { $0.workspace.items[tabID] != nil }
            ?? app.browserControllers.first { $0.selectedTabID == tabID }
        if let controller {
            if controller.selectedTabID != tabID { controller.selectTab(id: tabID) }
            controller.window?.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
    }

    func setFolded(_ folded: Bool) {
        guard folded != isFolded else { return }
        isFolded = folded
        // (#1640) Unfolding is looking: an ended session waiting for the person becomes done.
        if !folded, let shown = shownSessionID { AgentAttentionModel.shared.personLooked(shown) }
        cursorView?.removeFromSuperview()
        cursorView = nil
        refresh()
    }

    /// Switches the lens to `session`'s tab (the previous web view goes back first).
    func select(_ session: AgentSessionID) {
        guard session != shownSessionID else { return }
        lender?.giveBack()
        expandedTabs = []
        chosenSessionID = session
        refresh()
    }

    /// (2026-12-12) The Agent pane's row of another agent: shows that agent's tab where it lives (as Expand does).
    func expandFromPane(tabID: UUID, session: AgentSessionID) {
        lender?.giveBack()
        Self.bringAgentTabInFront(AgentMonitorExpandRequest(sessionID: session, tabID: tabID, fromTakeOver: false))
    }

    /// Tests: the expanded window stopped being looked at (what `didResignMain` does in the real app).
    func endExpansionForTests() {
        expandedTabs = []
        refresh()
    }

    // MARK: Cursor

    private func showCursor(at point: CGPoint, tabID: UUID) {
        guard let panel, !isFolded, status == .live, lender?.tabID == tabID,
              let size = lender?.pageSize, size.width > 0 else { return }
        let viewport = panel.card.viewport
        let lensFrame = viewport.lens.frame
        // The agent's point is untrusted: NaN / infinite points are dropped, others kept inside the page.
        guard point.x.isFinite, point.y.isFinite else { return }
        let scale = lensFrame.width / size.width
        let inPage = CGPoint(x: min(max(point.x, 0), size.width), y: min(max(point.y, 0), size.height))
        let mapped = CGPoint(x: lensFrame.minX + inPage.x * scale, y: lensFrame.minY + inPage.y * scale)
        let cursor = cursorView ?? AgentMonitorCursorView()
        cursor.colorHex = AgentMonitorCenter.shared.entry(for: shownSessionID ?? AgentSessionID(rawValue: ""))?.colorHex
            ?? cursor.colorHex
        if cursor.superview !== viewport { viewport.addSubview(cursor, positioned: .above, relativeTo: viewport.lens) }
        cursor.show(at: mapped)
        cursorView = cursor
    }

    /// Tests: the cursor on show (nil once its lifetime ended).
    var visibleCursor: AgentMonitorCursorView? { cursorView?.superview == nil ? nil : cursorView }

    // MARK: Thumbnails

    private func scheduleThumbnails(_ entries: [AgentMonitorEntry]) {
        // (Review round 2026-12-11, #1702) No thumbnail while folded into the pill (none is shown; unfolding refreshes
        // and takes the stale ones), and only for the sessions the strip lists (beyond `maxThumbnails` none is shown).
        guard entries.count >= 2, !isFolded else {
            thumbnailWork?.cancel()
            thumbnailWork = nil
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        var wait: TimeInterval?
        let listed = thumbnailList(entries, shown: shownSessionID ?? entries[entries.count - 1].sessionID)
        for entry in listed where entry.tabID != nil {
            let changed = thumbnailEntries[entry.sessionID] != entry
            if changed { blankAttempts[entry.sessionID] = nil }
            let retryBlank = blankThumbnails.contains(entry.sessionID)
                && (blankAttempts[entry.sessionID] ?? 0) < Self.blankThumbnailRetries
            let stale = changed || retryBlank
                || (thumbnailImages[entry.sessionID] == nil && !blankThumbnails.contains(entry.sessionID))
            guard stale else { continue }
            let since = now - (thumbnailTakenAt[entry.sessionID] ?? -.infinity)
            if since >= Self.thumbnailRefreshInterval {
                snapshot(entry)
            } else {
                wait = min(wait ?? .infinity, Self.thumbnailRefreshInterval - since)
            }
        }
        guard let wait, thumbnailWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.thumbnailWork = nil
                self.scheduleThumbnails(self.displayEntries())
            }
        }
        thumbnailWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.05, wait), execute: work)
    }

    private func snapshot(_ entry: AgentMonitorEntry) {
        guard let tabID = entry.tabID, let webView = AgentTabLookup.tab(AgentTabID(tabID))?.webView,
              webView.shownWindow != nil else { return }
        let session = entry.sessionID
        thumbnailTakenAt[session] = ProcessInfo.processInfo.systemUptime
        thumbnailEntries[session] = entry
        let configuration = WKSnapshotConfiguration()
        configuration.snapshotWidth = NSNumber(value: Double(AgentMonitorLayout.thumbnailSize.width * 2))
        webView.takeSnapshot(with: configuration) { [weak self] image, _ in
            MainActor.assumeIsolated {
                guard let self, let image, self.panel != nil,
                      AgentMonitorCenter.shared.entry(for: session) != nil else { return }
                if AgentMonitorLayout.isBlank(image) {
                    self.blankThumbnails.insert(session)
                    self.blankAttempts[session, default: 0] += 1
                    // Tried again up to `blankThumbnailRetries` times (a page that hadn't painted yet), then only
                    // after the entry changes: never a loop.
                    self.thumbnailImages[session] = nil
                } else {
                    self.blankThumbnails.remove(session)
                    self.blankAttempts[session] = nil
                    self.thumbnailImages[session] = image
                }
                self.thumbnailSnapshotCount += 1
                let all = self.displayEntries()
                let names = Self.displayNames(all)
                let entries = self.thumbnailList(all, shown: self.shownSessionID ?? session)
                guard let card = self.panel?.card else { return }
                for (index, view) in card.thumbnails.enumerated() where index < entries.count
                    && entries[index].sessionID == session {
                    self.applyThumbnail(view, entries[index], names: names, selected: session == self.shownSessionID)
                }
                // A blank still is tried again (bounded by `blankThumbnailRetries`).
                if self.blankThumbnails.contains(session) { self.scheduleThumbnails(all) }
            }
        }
    }
}

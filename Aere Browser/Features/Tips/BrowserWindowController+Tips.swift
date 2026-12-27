//
//  BrowserWindowController+Tips.swift
//  Aere Browser
//
//  (Tips from Cue, docs/features/tips.md) The tips in a browser window: what happens here is told to `TipMoments`; when it says
//  a tip would help, the card waits for a pause and shows, unless something else has the person's attention.
//

import AppKit

/// A window's tips: what was noticed, the card that waits and the card that shows.
@MainActor
final class TipWindowState {
    /// A tip with what it needs here.
    struct Offer {
        let tip: AereTip
        var site = ""
        /// Still true when the pause comes: the tab is there, the page is the same.
        var isRight: () -> Bool = { true }
        var target: () -> NSRect? = { nil }
        let act: () -> Void
    }

    fileprivate var moments = TipMoments()
    fileprivate(set) var waiting: Offer?
    fileprivate var waitingSince = Date.distantPast
    fileprivate(set) var shown: Offer?
    /// The button was pressed: what it started may take a moment.
    fileprivate var expected: (offer: Offer, until: Date)?
    fileprivate var lastInput = Date.distantPast
    fileprivate var scrolledAway: CGFloat = 0
    fileprivate var wheeledAt = Date.distantPast
    fileprivate var selected: UUID?
    /// The tab closed last, as ⇧⌘T knows it.
    fileprivate var closedAt: Date?
    fileprivate var timer: Timer?
    fileprivate var shownSince = Date.distantPast
    fileprivate var leavesAt = Date.distantFuture
    /// The person went on: the card goes then, whatever the pointer rests on.
    fileprivate var goesOnAt = Date.distantFuture
    fileprivate var observers: [NSObjectProtocol] = []
    /// Sites asked about today, so History is read once a day for each.
    fileprivate var askedSites: Set<String> = []
    fileprivate(set) var keyTag: KeyTagView?
    fileprivate(set) var hovers: [HoverTipArea] = []

    isolated deinit {
        timer?.invalidate()
        observers.forEach(NotificationCenter.default.removeObserver)
    }
}

extension BrowserWindowController {
    // MARK: Set-up

    func startTips() {
        guard let window = window as? BrowserWindow else { return }
        window.inputObserver = { [weak self] event in self?.tipInput(event) }
        window.keyObserver = { [weak self] shortcut in self?.noteKeyPress(shortcut) }
        if AereTips.mode() == .on { MacScreenshots.shared.start() }
        windowTabs.didClearPages = { [weak self] in self?.forgetTipMoments() }
        commandBar.willDismiss = { [weak self] text in self?.tipTyped(text) }
        let clip = rootView.sidebar.scrollView.contentView
        clip.postsBoundsChangedNotifications = true
        tips.observers = [
            NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.tipListScrolled() }
            },
            NotificationCenter.default.addObserver(forName: AereMoveLog.didUseNotification, object: nil, queue: .main) { [weak self] note in
                let place = note.object.map { ObjectIdentifier($0 as AnyObject) }, move = note.userInfo?["move"] as? AereMove
                MainActor.assumeIsolated {
                    guard let self, let move, let tip = AereTip(move: move), place == nil || place == ObjectIdentifier(self) else { return }
                    self.tipUsed(tip)
                }
            },
            NotificationCenter.default.addObserver(forName: AereSettings.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if AereTips.mode() == .on { MacScreenshots.shared.start() } else { self?.dropTips() } }
            },
        ]
        giveHoverTips()
    }

    func endTips() {
        tips.observers.forEach(NotificationCenter.default.removeObserver)
        tips.observers = []
        dropTips()
        hideHoverTips()
        tips.hovers = []
        tips.keyTag?.removeFromSuperview()
        tips.keyTag = nil
    }

    /// Nothing waits any more, and a card that shows goes.
    func dropTips() {
        let wasShown = tips.shown != nil
        (tips.waiting, tips.shown, tips.expected) = (nil, nil, nil)
        stopTipTimer()
        if wasShown { learn.cards?.clear() }
    }

    /// Another card takes the place of a tip that shows.
    func yieldTip() { (tips.waiting, tips.shown, tips.expected) = (nil, nil, nil) }

    /// History was cleared: what was noticed of its pages goes too.
    func forgetTipMoments() { (tips.moments, tips.askedSites, tips.closedAt) = (TipMoments(), [], nil) }

    /// Whether anything is noticed here at all.
    private var watchesForTips: Bool { !isIncognito && AereTips.mode() == .on }

    // MARK: What happens here

    /// The tab in front changed.
    func tipSelected() {
        // (Asked with every change of the sidebar.)
        guard let id = selectedItemID, id != tips.selected else { return }
        tips.selected = id
        guard watchesForTips, let item = workspace.items[id], item.kind == .tab, !isShowingLearn, !isShowingAgentChat else { return }
        let now = Date()
        if let other = tips.moments.selected(id, at: now), currentSplitGroup == nil { offerSplit(id, other) }
        if item.section == .today, item.parentID == nil, tips.moments.looked(at: id, loose: looseTabs, at: now) { offerSorting() }
        lookForPin(id)
    }

    /// A page came up in `id`.
    func tipPageCame(in id: UUID) {
        guard watchesForTips, id == selectedItemID, let state = workspace.items[id]?.tab?.state, let url = state.url else { return }
        if let address = tips.moments.showed(url.absoluteString, in: id, isBack: state.canGoForward, at: Date()), let link = URL(string: address) {
            offer(.init(tip: .fold, isRight: { [weak self] in self?.selectedItemID == id && self?.workspace.items[id]?.tab?.state.url == url },
                        act: { [weak self] in self?.showPeek(link, from: id) }))
        }
        lookForPin(id)
    }

    /// ⌘+, ⌘− or ⌘0 in the tab in front.
    func tipZoomed(_ direction: Int) {
        guard watchesForTips, let id = selectedItemID, tips.moments.zoomed(direction, in: id, at: Date()) else { return }
        let isRight: () -> Bool = { [weak self] in self?.selectedItemID == id && self?.pageToolIsAvailable(.reader) == true }
        guard isRight() else { return }
        offer(.init(tip: .reader, isRight: isRight,
                    // (The Reader button itself is only there while the pointer is on the address.)
                    target: { [weak self] in self.flatMap { $0.learnRect($0.rootView.sidebar.addressPill) } },
                    act: { [weak self] in self?.showReader() }))
    }

    /// What the person would look for once `item` is closed. (Nothing is kept of an agent's tab: ⇧⌘T doesn't know it either.)
    func tipPage(of item: SidebarItem) -> (title: String, host: String)? {
        guard watchesForTips, item.kind == .tab, item.section == .today, item.dataProfileID == nil,
              let host = (item.tab?.state.url ?? item.url)?.host() else { return nil }
        return (item.displayTitle, host)
    }

    /// The person closed that tab.
    func tipClosed(_ page: (title: String, host: String)) {
        tips.moments.closedTab(title: page.title, host: page.host, at: Date())
        tips.closedAt = windowTabs.nextToReopen?.closedAt
    }

    /// The Command Bar goes away with `text` in it.
    private func tipTyped(_ text: String) {
        guard watchesForTips, tips.moments.typed(text, at: Date()), let closedAt = tips.closedAt else { return }
        // Only while ⇧⌘T brings back that very tab, and not once its page was opened again.
        let isRight: () -> Bool = { [weak self] in
            guard let self, let next = self.windowTabs.nextToReopen, next.closedAt == closedAt, case .tab(let url, _, _, _) = next.item else { return false }
            return self.selectedTab?.state.url != url
        }
        guard isRight() else { return }
        offer(.init(tip: .reopen, isRight: isRight, act: { [weak self] in _ = self?.perform(.reopenClosedTab) }))
    }

    private func tipListScrolled() {
        // By the person: the list also scrolls by itself, to the tab in front.
        guard Date().timeIntervalSince(tips.wheeledAt) < 0.5, watchesForTips else { return }
        let clip = rootView.sidebar.scrollView.contentView.bounds
        guard rootView.sidebar.dragState == nil, clip.height > 0 else { return }
        if tips.moments.scrolled(to: clip.minY, height: clip.height, loose: looseTabs, at: Date()) { offerSorting() }
    }

    /// The Mac's own screenshot was used while this window was in front (`MacScreenshots`), and is out of the way now.
    func tipMacScreenshot() {
        guard watchesForTips, !hasNoPageSelected else { return }
        offer(.init(tip: .capture, isRight: { [weak self] in self?.hasNoPageSelected == false }, act: { [weak self] in _ = self?.perform(.captureRegion) }))
    }

    /// The tabs of Today that are in no folder (nor in "Agent tabs", which Group Tabs leaves alone).
    private var looseTabs: Int {
        workspace.todayTree(in: currentSpace).count { $0.depth == 0 && $0.item.kind == .tab }
            - ProjectSpaces.agentTabs(for: currentSpace, in: self).ids.count
    }

    private func offerSplit(_ id: UUID, _ other: UUID) {
        guard workspace.splitGroups.isEmpty else { return }
        let isRight: () -> Bool = { [weak self] in
            guard let self, let item = self.workspace.items[other] else { return false }
            return [id, other].contains(self.selectedItemID) && item.kind == .tab && item.spaceID == self.currentSpaceID && self.currentSplitGroup == nil
        }
        guard isRight() else { return }
        offer(.init(tip: .split, isRight: isRight, target: { [weak self] in
            guard let self else { return nil }
            let rows = [id, other].compactMap { self.learnRect(self.rootView.sidebar.row(for: $0)) }
            guard let first = rows.first else { return nil }
            // Both, when one line can go round them without taking in half the list.
            let both = rows.dropFirst().reduce(first) { $0.union($1) }
            return both.height <= 130 ? both : self.learnRect(self.rootView.sidebar.row(for: self.selectedItemID == id ? other : id))
        }, act: { [weak self] in
            guard let self else { return }
            self.addToSplit(self.selectedItemID == id ? other : id)
        }))
    }

    private func offerSorting() {
        let isRight: () -> Bool = { [weak self] in
            guard let self else { return false }
            return self.offersTidyButton && AereAppController.shared.aiService.refusal(for: .tidyTabs, isIncognito: false) == nil
                && self.looseTabs >= TipMoments.pile && !self.workspace.todayTree(in: self.currentSpace).contains { $0.item.kind == .folder }
        }
        guard isRight() else { return }
        offer(.init(tip: .group, isRight: isRight, target: { [weak self] in self.flatMap { $0.learnRect($0.rootView.sidebar.tidyTabsButton) } },
                    act: { [weak self] in _ = self?.perform(.tidyTabs) }))
    }

    /// The days its site was opened are read from History when they are needed, so nothing about sites is kept for this.
    private func lookForPin(_ id: UUID) {
        guard let item = workspace.items[id], item.section == .today, item.dataProfileID == nil, let url = item.tab?.state.url,
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let host = url.host()?.lowercased(),
              !tips.askedSites.contains("\(item.profileID) \(host) \(Calendar.current.startOfDay(for: Date()))"), !hasPins, AereTips.allows(.pin) else { return }
        tips.askedSites.insert("\(item.profileID) \(host) \(Calendar.current.startOfDay(for: Date()))")
        let profileID = item.profileID, store = workspace.store
        Task { [weak self] in
            let visits = await store?.historyEntries(profileID: profileID, text: host, limit: 500) ?? []
            let pages = visits.filter { $0.url.host()?.lowercased() == host }.map { (visits: $0.visitCount, last: $0.lastVisitAt) }
            guard let self, TipMoments.comesBack(pages, at: Date()) else { return }
            let site = TipMoments.siteName(title: self.workspace.items[id]?.displayTitle ?? "", host: host)
            self.offer(.init(tip: .pin, site: site, isRight: { [weak self] in
                guard let self, let item = self.workspace.items[id] else { return false }
                return self.selectedItemID == id && item.section == .today && item.tab?.state.url?.host()?.lowercased() == host && !self.hasPins
            }, target: { [weak self] in self.flatMap { $0.learnRect($0.rootView.sidebar.row(for: id)) } }, act: { [weak self] in
                self?.workspace.pin(id)
                self?.noteMove(.pin)
            }))
        }
    }

    /// Someone who has pinned tabs knows them.
    private var hasPins: Bool {
        !workspace.pinnedTree(in: currentSpace, visibleOnly: false).isEmpty || !workspace.favorites(for: currentSpace.profileID).isEmpty
    }

    // MARK: Waiting for a pause

    private func offer(_ offer: TipWindowState.Offer) {
        guard watchesForTips, tips.shown == nil, tips.expected == nil, AereTips.allows(offer.tip) else { return }
        AereTips.book.start(at: Date())
        tips.waiting = offer
        tips.waitingSince = Date()
        startTipTimer()
    }

    private func startTipTimer() {
        guard tips.timer == nil else { return }
        let timer = Timer(timeInterval: min(0.25, AereTips.pause / 2), repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tipTick() } }
        RunLoop.main.add(timer, forMode: .common)
        tips.timer = timer
    }

    private func stopTipTimer() {
        tips.timer?.invalidate()
        tips.timer = nil
    }

    private func tipTick() {
        let now = Date()
        if let expected = tips.expected, now > expected.until { tips.expected = nil }
        if let shown = tips.shown {
            // Being read: the pointer on the card keeps it, but not once the person goes on.
            if let layer = learn.cards, isPointer(in: layer) { tips.leavesAt = max(tips.leavesAt, now.addingTimeInterval(3)) }
            // The page or the tab it is about is gone, or something that matters more came up.
            if now >= min(tips.leavesAt, tips.goesOnAt) || isInterruptedForTips || !shown.isRight() { leaveTip() }
        } else if let waiting = tips.waiting {
            if now.timeIntervalSince(tips.waitingSince) > 20 || !waiting.isRight() {
                tips.waiting = nil
            } else if now.timeIntervalSince(max(tips.lastInput, tips.waitingSince)) >= AereTips.pause, !isBusyForTips {
                tips.waiting = nil
                // Another window may have shown one meanwhile.
                if AereTips.allows(waiting.tip) { showTip(waiting) }
            }
        }
        if tips.waiting == nil, tips.shown == nil, tips.expected == nil { stopTipTimer() }
    }

    private func isPointer(in layer: CueCardLayer) -> Bool {
        guard let window else { return false }
        return layer.paperFrame.contains(layer.convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    /// Something has the window that a tip must never lie over: a card that shows goes at once.
    private var isInterruptedForTips: Bool {
        guard let window, window.isVisible, !window.isMiniaturized else { return true }
        if window.styleMask.contains(.fullScreen) || window.attachedSheet != nil || privateLock.isLocked || onboardingIsUp { return true }
        if rootView.overlay != nil || commandBar.isVisible || isFindBarVisible || peek != nil { return true }
        if capture.isRunning || capture.overlay != nil { return true }
        if learn.walk != nil || isShowingLearn || isShowingAgentChat || ItemDeleteConfirm.isAsking(in: window) { return true }
        if AgentPaneController.all.contains(where: { $0.chats.contains { $0.pendingPermission != nil } }) { return true }
        return displayedItemIDs.contains { workspace.items[$0]?.tab?.state.pendingPrompt != nil }
    }

    /// Something else has the person's attention, or their screen.
    var isBusyForTips: Bool {
        guard let window, !isInterruptedForTips else { return true }
        if !AereLaunchOptions.current.isXCTestHost {
            // (An open menu, a selection being dragged over the page.)
            if !NSApp.isActive || !window.isKeyWindow || NSEvent.pressedMouseButtons != 0 || RunLoop.main.currentMode == .eventTracking { return true }
        }
        if tidy.isRunning || capture.cardLayer != nil || cue.state.isBusy || learn.cards?.isShowing == true { return true }
        if rootView.sidebar.dragState != nil || spaceSlide.mode != .idle || tabSwitcher.isActive || SidebarRowRename.isTyping(in: window) { return true }
        if PasswordSuggestionsLayer.visible(in: window) != nil || AddressSuggestionsLayer.visible(in: window) != nil { return true }
        if linkPreviews.card != nil || askCopyCard != nil || showsNotice { return true }
        // A video in the miniplayer, or one with sound on the page.
        if autoPictureInPicture.miniplayer.activeOrPendingItemID != nil { return true }
        if displayedItemIDs.contains(where: { id in
            workspace.items[id]?.tab?.state.media.map { $0.isPlaying && $0.hasVideo && !$0.isMuted } ?? false
        }) { return true }
        return workspace.items.values.contains { item in
            guard let tab = item.tab as? WebKitTab else { return false }
            return tab.isRecording || tab.isInElementFullscreen
        }
    }

    private var showsNotice: Bool { !rootView.pageNotice.isHidden || rootView.subviews.contains { $0 is UndoToastView } }

    private var onboardingIsUp: Bool { AereAppController.shared.onboarding != nil }

    // MARK: The card

    private func showTip(_ offer: TipWindowState.Offer) {
        // A Show Me whose move was started and never finished still waits for it: that is over now.
        endShowMe()
        tips.shown = offer
        tips.scrolledAway = 0
        tips.goesOnAt = .distantFuture
        tips.shownSince = Date()
        let voiceOver = NSWorkspace.shared.isVoiceOverEnabled
        tips.leavesAt = Date().addingTimeInterval(voiceOver ? max(45, AereTips.stay) : AereTips.stay)
        AereTips.book.noteShown(offer.tip, at: Date())
        let layer = cueCards
        layer.onFollow = nil
        layer.onGo = { [weak self] in self?.takeTip() }
        layer.onOther = { [weak self] in self?.refuseTip() }
        layer.onClose = { [weak self] in self?.refuseTip() }
        layer.show(offer.tip.card(site: offer.site), target: offer.target)
        startTipTimer()
    }

    /// The card's button.
    private func takeTip() {
        guard let offer = tips.shown else { return }
        guard offer.isRight() else { return leaveTip() }
        tips.shown = nil
        // Sorting reads every tab first; a picture is still to be picked.
        tips.expected = (offer, Date().addingTimeInterval(60))
        // The card would lie over what it opens.
        learn.cards?.leave { [weak self] in
            if offer.isRight() { offer.act() } else { self?.tips.expected = nil }
        }
        startTipTimer()
    }

    /// "Not Now", × or Esc.
    private func refuseTip() {
        guard let offer = tips.shown else { return }
        tips.shown = nil
        AereTips.book.noteRefused(offer.tip, at: Date())
        learn.cards?.leave()
    }

    /// Esc. False when no tip shows.
    func closeTip() -> Bool {
        guard tips.shown != nil, learn.cards?.isCelebrating != true else { return false }
        refuseTip()
        return true
    }

    /// The person goes on, or has read it: that is no answer.
    private func leaveTip() {
        guard let offer = tips.shown else { return }
        tips.shown = nil
        // (It takes half a second to come in.)
        if Date().timeIntervalSince(tips.shownSince) < 1.5 { AereTips.book.noteMissed(offer.tip) }
        learn.cards?.leave()
    }

    /// The thing itself was done, here or in no window in particular.
    private func tipUsed(_ tip: AereTip) {
        if tip == .reopen { tips.moments.reopened() }
        // (After "Show All Tips Again" only the book knows what was done, so it also counts while tips are off.)
        guard !isIncognito, AereTips.mode() == .on || AereTips.book.isFresh else { return }
        if AereTips.book.known.contains(tip.rawValue) == false { AereTips.book.noteUsed(tip) }
        if tips.waiting?.tip == tip { tips.waiting = nil }
        if let shown = tips.shown, shown.tip == tip {
            tips.shown = nil
            let putAway: () -> Void = { [weak self] in self?.learn.cards?.leave() }
            (cueCards.onGo, cueCards.onOther, cueCards.onClose) = (putAway, putAway, putAway)
            learn.cards?.celebrate(saying: tip.doneCard, staying: 3) {}
        } else if let expected = tips.expected, expected.offer.tip == tip {
            tips.expected = nil
            guard let card = tip.doneCard else { return }
            sayDone(card, target: expected.offer.target)
        }
    }

    /// The done card, once what the button started has left the screen.
    private func sayDone(_ card: CueCard, target: @escaping () -> NSRect?, tries: Int = 0) {
        let isClear = !isInterruptedForTips && capture.cardLayer == nil && !showsNotice && learn.cards?.isShowing != true && learn.shown == nil
        guard isClear else {
            guard tries < 40 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.sayDone(card, target: target, tries: tries + 1) }
            return
        }
        guard !isClosingWindow else { return }
        let layer = cueCards
        layer.onFollow = nil
        layer.onClose = { [weak self] in self?.learn.cards?.leave() }
        layer.show(card, target: target)
        layer.celebrate(staying: 3.4) {}
    }

    // MARK: Input

    /// Every key, click and scroll in the window, before anything takes it.
    private func tipInput(_ event: NSEvent) {
        hideHoverTips()
        if event.type == .leftMouseDown { noteKeyTagClick(event) }
        if event.type == .scrollWheel { tips.wheeledAt = Date() }
        tips.lastInput = Date()
        guard tips.shown != nil, let layer = learn.cards, layer.isShowing, !layer.isCelebrating else { return }
        switch event.type {
        case .keyDown where event.keyCode == 53: return
        case .leftMouseDown, .rightMouseDown:
            if layer.paperFrame.contains(layer.convert(event.locationInWindow, from: nil)) { return }
        case .scrollWheel:
            tips.scrolledAway += abs(event.scrollingDeltaY)
            if tips.scrolledAway < 60 { return }
        default: break
        }
        // What they do now may be the very thing the card is about: it gets the moment to land.
        tips.goesOnAt = min(tips.goesOnAt, Date().addingTimeInterval(0.7))
    }

    // MARK: Key tags

    private func noteKeyPress(_ shortcut: BrowserShortcut) {
        guard !isIncognito, AereTips.mode() != .off, let tag = KeyTag.allCases.first(where: { $0.shortcut == shortcut }) else { return }
        AereTips.book.notePress(of: tag.rawValue)
        if tips.keyTag?.key == tag { tips.keyTag?.leave() }
    }

    private func noteKeyTagClick(_ event: NSEvent) {
        guard !isIncognito, AereTips.mode() != .off, let superview = rootView.superview, rootView.overlay == nil || downloadsMenu != nil,
              let hit = rootView.hitTest(superview.convert(event.locationInWindow, from: nil)), let tag = keyTag(of: hit),
              let place = learnRect(hit), !AereSettings.shared.shortcuts.combos(for: tag.shortcut).isEmpty, AereTips.book.noteClick(on: tag.rawValue) else { return }
        // After what the click does, and never over Cue's card.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, !self.isClosingWindow, self.learn.cards?.isShowing != true else { return }
            self.showKeyTag(tag, beside: place)
        }
    }

    private func keyTag(of view: NSView) -> KeyTag? {
        let sidebar = rootView.sidebar, header = rootView.header
        if let button = view as? NSButton, !button.isEnabled { return nil }
        if view is DownloadsMenuLibraryRow { return .library }
        switch view {
        case sidebar.newTabButton: return .newTab
        case sidebar.tidyTabsButton: return .group
        case sidebar.readerModeButton: return .reader
        case sidebar.aiButton: return .summary
        case header.sidebarToggle: return .sidebar
        case header.backButton: return .back
        case header.forwardButton: return .forward
        // (While a page loads it is Stop.)
        case header.reloadStopButton: return header.reloadStopButton.accessibilityValue() as? String == "stop" ? nil : .reload
        default:
            // ⌘W closes the tab in front, so only its × has that key.
            guard let selectedItemID, view.identifier?.rawValue == "aere.tabCloseButton.\(selectedItemID)" else { return nil }
            return .closeTab
        }
    }

    func showKeyTag(_ tag: KeyTag, beside place: NSRect) {
        tips.keyTag?.removeFromSuperview()
        let view = KeyTagView(tag)
        view.onGone = { [weak self, weak view] in if self?.tips.keyTag === view { self?.tips.keyTag = nil } }
        tips.keyTag = view
        view.rise(beside: place, in: rootView)
    }

    // MARK: Hover tips

    private func giveHoverTips() {
        let sidebar = rootView.sidebar, header = rootView.header
        func give(_ view: NSView, _ tip: @escaping () -> HoverTip) {
            tips.hovers.append(HoverTipArea(view, in: rootView, tip: tip))
        }
        give(sidebar.newTabButton) { HoverTip("Search, open a site or find a tab", .goAnywhere) }
        give(sidebar.tidyTabsButton) { HoverTip("Sorts Today into folders", .group) }
        give(sidebar.readerModeButton) { HoverTip("Just the words, at any size", .reader) }
        give(sidebar.aiButton) { HoverTip("The page in a few lines", .summary) }
        give(sidebar.translateButton) { [weak sidebar] in
            HoverTip(sidebar?.translateButton.hoverWords ?? "Translate Page", .translate)
        }
        give(header.sidebarToggle) { [weak self] in
            HoverTip(self?.rootView.isSidebarCollapsed == true ? "Brings the sidebar back" : "Tucks the sidebar away", .hide)
        }
        give(header.backButton) { HoverTip("Back", keys: .back) }
        give(header.forwardButton) { HoverTip("Forward", keys: .forward) }
        give(header.reloadStopButton) { [weak header] in
            let isLoading = header?.reloadStopButton.accessibilityValue() as? String == "stop"
            return HoverTip(isLoading ? "Stop" : "Reload", keys: isLoading ? .stop : .reload)
        }
    }

    func hideHoverTips() { tips.hovers.forEach { $0.leave() } }
}

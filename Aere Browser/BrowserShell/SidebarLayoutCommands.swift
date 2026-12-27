//
//  SidebarLayoutCommands.swift
//  Aere Browser
//
//  (M13a) Sidebar and layout in the window: the layout settings (sidebar on the right, sidebar width) and how
//  windows follow them, Back to Pinned URL / Set Pinned URL, muting a tab, the pointer and scroll events the
//  floating sidebar and swiping between Spaces need, and the commands for all of it (Command Bar, View menu, row context
//  menus). No new keyboard shortcuts here: the View menu and the Command Bar carry them.
//

import AppKit
import Foundation
import Observation

// MARK: - Settings

extension AereSettings {
    /// Removed setting: compact mode. A stored "on" opens windows collapsed once (see `legacyCompactModeWasOn`).
    static let legacyCompactModeKey = "aere.layout.compactMode"
    /// "Show the sidebar on the right" (absent = left).
    static let sidebarOnRightKey = "aere.layout.sidebarOnRight"

    var sidebarOnRight: Bool { defaults.bool(forKey: Self.sidebarOnRightKey) }

    func setSidebarOnRight(_ on: Bool) {
        guard on != sidebarOnRight else { return }
        AereMoveLog.note(.side)
        defaults.set(on, forKey: Self.sidebarOnRightKey)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}

/// The View menu's check marks for the layout settings (SwiftUI `.commands` observe it).
@MainActor
@Observable
final class LayoutMenuModel {
    static let shared = LayoutMenuModel()
    private(set) var tabsPlace = TabsPlace.left
    /// "Reset Sidebar Width" is disabled while the width is the default, and with no width to reset.
    private(set) var sidebarWidthIsDefault = true

    func sync() {
        let settings = AereSettings.shared
        let isDefault = settings.sidebarWidth == SidebarWidth.default || settings.tabsPlace == .top
        if sidebarWidthIsDefault != isDefault { sidebarWidthIsDefault = isDefault }
        if tabsPlace != settings.tabsPlace { tabsPlace = settings.tabsPlace }
    }
}

// MARK: - Window

extension BrowserWindowController {
    /// Called once from `init`: follow the layout settings, and wire the swipe between Spaces.
    func setUpSidebarLayout() {
        NotificationCenter.default.addObserver(self, selector: #selector(layoutSettingsDidChange(_:)),
                                               name: AereSettings.didChangeNotification, object: nil)
        spaceSwipe.hasTarget = { [weak self] direction in self?.swipeTarget(direction) != nil }
        spaceSwipe.onProgress = { [weak self] progress in self?.spaceSlide.drag(progress) }
        // (#660) A claimed swipe wakes the Space it is heading for before the first pixel moves.
        spaceSwipe.onClaim = { [weak self] direction in
            guard let self else { return }
            self.tabSwitcher.cancel()  // (2026-12-10) a swipe between Spaces ends a ⌃Tab session
            self.rootView.sidebar.clampScrollPositionIfNeeded()
            if let space = self.swipeTarget(direction) { self.warmSelectedTab(of: space) }
        }
        spaceSwipe.onFinish = { [weak self] outcome in self?.spaceSlide.release(outcome) }
        // (#480) An overlay ends a swipe the fingers still hold (its remaining events would start a slide under it).
        rootView.onWillPresentOverlay = { [weak self] in
            self?.spaceSwipe.cancelIfTracking()
            self?.spaceSlide.finishNow()
            self?.historySwipe.abort()  // (Ink Nudge)
        }
        rootView.isSpaceSwipeActive = { [weak self] in self.map { $0.spaceSwipe.isActive || $0.spaceSlide.isActive } ?? false }
        rootView.onPreviewInputsChanged = { [weak self] in self?.spaceSlide.schedulePreviewPreparation() }
        rootView.onWillChangeSidebar = { [weak self] in
            self?.spaceSwipe.cancelIfTracking()
            self?.spaceSlide.finishNow()
        }
        setUpHistorySwipe()
        applyLayoutSettings()
    }

    @objc func layoutSettingsDidChange(_ notification: Notification) {
        applyLayoutSettings()
    }

    /// The sidebar's side and width, from AereSettings (every window shares them).
    func applyLayoutSettings() {
        let settings = AereSettings.shared
        moveTabs(to: settings.tabsPlace)
        rootView.sidebarWidth = settings.sidebarWidth
        // A stored compact mode (removed) opens the window collapsed, once per launch (the key was removed at launch).
        if settings.legacyCompactModeWasOn { rootView.setSidebarCollapsed(true, animated: false) }
        rootView.sidebar.showsEaselButton = settings.showsEaselButton
        spaceSlide.schedulePreviewPreparation()
        LayoutMenuModel.shared.sync()
    }

    // MARK: Pointer and scroll events

    /// Mouse-moved events drive the collapsed sidebar's edge; scroll-wheel events over the sidebar may be a swipe between
    /// Spaces. Returns true if the event was used (only claimed swipe events are).
    func handlePointerEvent(_ event: NSEvent) -> Bool {
        // An event made in-process (CGEvent → NSEvent) has no window, and its location is then on the screen.
        let inWindow = event.window == nil ? (window?.convertPoint(fromScreen: event.locationInWindow) ?? event.locationInWindow)
            : event.locationInWindow
        let point = rootView.convert(inWindow, from: nil)
        if event.type == .scrollWheel, scrollsTabLine(event, at: point) { return true }
        switch event.type {
        case .mouseMoved:
            rootView.floating.pointerMoved(to: point)
            return false
        case .scrollWheel:
            if event.phase.isEmpty && event.momentumPhase.isEmpty {
                return handleNonPhasedWheelEvent(event, at: point)
            }
            // (Ink Nudge) The rest of a gesture the page card's back / forward swipe holds (or claimed), and its momentum,
            // go to it wherever the fingers are now.
            if historySwipe.owns(event) { return historySwipe.handle(event) }
            // A gesture is offered to the swipe only if it starts in one of the places a Space swipe may start (see
            // `SwipeStartRegion`: never over the page card) with nothing else going on there; the rest of a gesture
            // (and its momentum) always is, so it can end wherever the fingers are. A gesture that began over the page
            // belongs to the page for its whole life: `rejectGesture()` marks it `.rejected` until `.ended`/`.cancelled`,
            // while a missing `.began` (tracker `.idle`) can recover cleanly from `.changed`.
            if event.phase.contains(.mayBegin), event.momentumPhase.isEmpty {
                spaceSwipe.noteMayBegin()
                spaceSwipe.clearBufferedUndecidedEvents()
                // (Ink Nudge) Fingers down over the page: the back / forward swipe starts asking the page now.
                if swipeStartRegion(at: point) == nil { historySwipe.noteMayBegin(at: inWindow) }
                SwipeLog.write("scroll mayBegin t=\(String(format: "%.3f", event.timestamp)) state=\(spaceSwipe.phaseName)")
                return false
            }
            let wasUndecided = spaceSwipe.isUndecided
            var handled = false
            if event.phase.contains(.began), event.momentumPhase.isEmpty {
                if spaceSwipe.isRepeatedUndecidedBegan(at: event.timestamp) {
                    SwipeLog.write("scroll began(cont) t=\(String(format: "%.3f", event.timestamp)) dx=\(String(format: "%.1f", event.scrollingDeltaX)) dy=\(String(format: "%.1f", event.scrollingDeltaY))")
                    handled = spaceSwipe.handle(event)
                } else {
                    spaceSwipe.clearBufferedUndecidedEvents()
                    historySwipe.gestureBegan()
                    let region = swipeStartRegion(at: point)
                    // (M13a QA, #204) Not while the Command Bar is open either (switching Space would close it).
                    guard let region, region.startsSwipe, swipeMayStart else {
                        SwipeLog.write("scroll began rejected t=\(String(format: "%.3f", event.timestamp)) region=\(region?.rawValue ?? "none") \(swipeGateLog)")
                        spaceSwipe.rejectGesture()
                        // (Ink Nudge) Over the page card the gesture may be a back / forward swipe.
                        if region == nil { return historySwipe.begin(event, at: inWindow) }
                        return false
                    }
                    prepareSwipe(from: region, at: point)
                    SwipeLog.write("scroll began t=\(String(format: "%.3f", event.timestamp)) region=\(region.rawValue) dx=\(String(format: "%.1f", event.scrollingDeltaX)) dy=\(String(format: "%.1f", event.scrollingDeltaY))")
                    handled = spaceSwipe.handle(event)
                }
            } else if event.phase.contains(.changed), event.momentumPhase.isEmpty, spaceSwipe.isIdle {
                if let region = swipeStartRegion(at: point), region.startsSwipe, swipeMayStart {
                    prepareSwipe(from: region, at: point)
                    SwipeLog.write("scroll changed recovered from idle t=\(String(format: "%.3f", event.timestamp)) region=\(region.rawValue) dx=\(String(format: "%.1f", event.scrollingDeltaX)) dy=\(String(format: "%.1f", event.scrollingDeltaY))")
                    handled = spaceSwipe.recoverChangedWithoutBegan(event)
                } else {
                    SwipeLog.write("scroll changed rejected from idle t=\(String(format: "%.3f", event.timestamp)) region=\(swipeStartRegion(at: point)?.rawValue ?? "none") \(swipeGateLog)")
                    spaceSwipe.rejectGesture()
                    return false
                }
            } else if event.phase.contains(.stationary), event.momentumPhase.isEmpty, spaceSwipe.isIdle,
                      swipeStartRegion(at: point) == nil {
                SwipeLog.write("scroll stationary rejected from idle over page")
                spaceSwipe.rejectGesture()
                return false
            } else {
                handled = spaceSwipe.handle(event)
                if SwipeLog.isEnabled {
                    SwipeLog.write("scroll t=\(String(format: "%.3f", event.timestamp)) phase=\(event.phase.rawValue) mom=\(event.momentumPhase.rawValue) dx=\(String(format: "%.1f", event.scrollingDeltaX)) dy=\(String(format: "%.1f", event.scrollingDeltaY)) state=\(spaceSwipe.phaseName) handled=\(handled)")
                }
            }

            // While `.undecided`, hold events back from `NSScrollView` so AppKit's internal scroll tracking loop
            // cannot hijack `.changed`/`.ended` before we finish deciding horizontal vs vertical. If the gesture
            // rejects as vertical (scrollable list), replay the buffered events cleanly to `NSScrollView`.
            if spaceSwipe.isUndecided {
                spaceSwipe.bufferUndecidedEvent(event)
                return true
            }
            if handled {
                spaceSwipe.clearBufferedUndecidedEvents()
                return true
            }
            if wasUndecided, spaceSwipe.isRejected, let browserWindow = window as? BrowserWindow {
                let buffered = spaceSwipe.drainBufferedUndecidedEvents()
                for pending in buffered { browserWindow.replayScrollEvent(pending) }
            } else {
                spaceSwipe.clearBufferedUndecidedEvents()
            }
            return false
        default:
            return false
        }
    }

    /// (Tabs on top) Two fingers or a wheel over the tabs scroll them while they don't all fit, for the whole gesture; a swipe
    /// between Spaces starts on the line above them then.
    private func scrollsTabLine(_ event: NSEvent, at point: NSPoint) -> Bool {
        guard rootView.tabsOnTop else { return false }
        let sidebar = rootView.sidebar, starts = event.phase.contains(.began) || event.phase.contains(.mayBegin)
        if starts || event.phase.isEmpty && event.momentumPhase.isEmpty {
            tabLineTakesScroll = rootView.overlay == nil && !commandBar.isVisible && !event.modifierFlags.contains(.control)
                && !sidebar.isHiddenOrHasHiddenAncestor && sidebar.top.scrolls(at: sidebar.convert(point, from: rootView))
        }
        guard tabLineTakesScroll else { return false }
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        sidebar.top.scroll(by: (abs(dx) >= abs(dy) ? dx : dy) * (event.hasPreciseScrollingDeltas ? 1 : 12), at: sidebar.convert(point, from: rootView))
        return true
    }

    /// Nothing else is going on where a swipe would start: no card or Command Bar, no row pressed or dragged, and
    /// not an incognito window's only Space.
    private var swipeMayStart: Bool {
        let sidebar = rootView.sidebar
        return rootView.overlay == nil && !commandBar.isVisible && sidebar.press == nil && sidebar.dragState == nil
            && !isIncognitoSingleSpace
    }

    /// What `swipeMayStart` read (the opt-in swipe log).
    private var swipeGateLog: String {
        "overlay=\(rootView.overlay != nil) cmdBar=\(commandBar.isVisible) press=\(rootView.sidebar.press != nil) "
            + "drag=\(rootView.sidebar.dragState != nil) incognitoSingle=\(isIncognitoSingleSpace)"
    }

    /// A gesture that may become a swipe starts from rest and measures this window's sidebar.
    private func prepareSwipe(from region: SwipeStartRegion, at point: NSPoint) {
        // (#470) A slide still settling lands first; the new gesture starts from rest.
        spaceSlide.finishNow()
        // (#480) A collapse / expand still moving lands first: it re-orders the window's subviews when it
        // ends, which would put the preview under the sidebar.
        rootView.finishTransition()
        spaceSwipe.width = rootView.sidebar.slideWidth
        spaceSwipe.canScrollVertically = Self.makeScrollabilityCheck(sidebar: rootView.sidebar, region: region,
                                                                     rootPoint: point, in: rootView)
    }

    private static func makeScrollabilityCheck(sidebar: SidebarView, region: SwipeStartRegion, rootPoint: NSPoint,
                                               in rootView: BrowserRootView) -> (CGFloat) -> Bool {
        guard region == .sidebar, !sidebar.isAcross else { return { _ in false } }
        let inSidebar = rootView.convert(rootPoint, to: sidebar)
        guard sidebar.scrollView.frame.contains(inSidebar) else { return { _ in false } }
        return { [weak sidebar] dy in
            sidebar?.canScrollVertically(deltaY: dy) ?? false
        }
    }

    /// Zen non-phased mouse wheel & Ctrl+vertical wheel switching (`ZenSpaceManager.mjs:671-726`).
    private func handleNonPhasedWheelEvent(_ event: NSEvent, at point: NSPoint) -> Bool {
        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        let hasControl = event.modifierFlags.contains(.control)
        let isHorizontal = dx != 0 && abs(dx) >= abs(dy)
        let isCtrlVertical = hasControl && dy != 0 && !isHorizontal
        guard isHorizontal || isCtrlVertical else { return false }

        guard let region = swipeStartRegion(at: point), region.startsSwipe, swipeMayStart, workspace.visibleSpaces.count > 1 else {
            SwipeLog.write("wheel ignored gate region=\(swipeStartRegion(at: point)?.rawValue ?? "none") spaces=\(workspace.visibleSpaces.count)")
            return false
        }

        if let last = spaceSwipe.lastWheelSwitchTime {
            let elapsed = event.timestamp - last
            if elapsed >= 0, elapsed < SpaceSwipeTracker.wheelCooldown {
                SwipeLog.write("wheel cooldown elapsed=\(String(format: "%.3f", elapsed)) region=\(region.rawValue)")
                return true
            }
        }

        let direction: Int
        if isHorizontal {
            direction = SpaceSwipeTracker.fingerDeltaX(event) < 0 ? 1 : -1
        } else {
            // Ctrl+vertical wheel: scroll down (scrollingDeltaY < 0) = next (+1), scroll up (> 0) = previous (-1).
            direction = dy < 0 ? 1 : -1
        }
        // Land any settling slide first so `swipeTarget(direction)` steps from the destination Space rather than
        // targeting the same Space again while a previous slide is still in flight.
        spaceSlide.finishNow()
        rootView.finishTransition()
        guard let target = swipeTarget(direction) else { return false }
        spaceSwipe.lastWheelSwitchTime = event.timestamp
        SwipeLog.write("wheel switch kind=\(isHorizontal ? "horizontal" : "ctrl-vertical") dir=\(direction) target=\(target.name) region=\(region.rawValue)")
        switchToSpace(target.id, animated: true)
        return true
    }

    /// Where a two-finger gesture starts (`.began`, from the event's place in the window) decides whether it is a Space
    /// swipe (docs/features/zen-space-swipe.md, "Where a swipe may start"). Never over the page card (web page, Split
    /// View pane, Easel, Note, find bar and the notices laid over it): there the gesture stays WebKit's back / forward
    /// swipe and the page's own scrolling.
    enum SwipeStartRegion: String {
        /// The sidebar column, docked or the floating sidebar while it is revealed.
        case sidebar
        /// The header (traffic lights, toggle, navigation) while it is shown.
        case header
        /// The window's side the collapsed sidebar floats in from, before it is revealed: the outer edge on that side.
        case edgeStrip
        /// The outer edge round the page card (the Space bezel's ring and the gap), on any side.
        case outerEdge
        /// (2026-12-22) The docked Agent pane. Not the page and never a swipe's start: its gestures scroll the chat.
        /// It used to count as the outer edge, where vertical drift never rejects a swipe, so a trackpad scroll over a
        /// chat was held back until it moved 3 pt sideways (then switched Space) or ended (then only its momentum
        /// scrolled).
        case agentPane

        /// A Space swipe may start here.
        var startsSwipe: Bool { self != .agentPane }
    }

    /// The region of the window a gesture starting at `point` (root-view coordinates) is in; nil = over the page card.
    func swipeStartRegion(at point: NSPoint) -> SwipeStartRegion? {
        let root = rootView
        if !root.header.isHiddenOrHasHiddenAncestor, root.header.frame.contains(point) { return .header }
        if !root.sidebar.isHiddenOrHasHiddenAncestor, root.sidebar.frame.contains(point) { return .sidebar }
        if let pane = root.agentPane, !pane.isHiddenOrHasHiddenAncestor, pane.frame.contains(point) { return .agentPane }
        guard root.bounds.contains(point), !root.settledCardRect.contains(point) else { return nil }
        return root.floatsSidebar && root.floatingEdgeZone.contains(point) ? .edgeStrip : .outerEdge
    }

    /// Incognito windows have one Space: nothing to swipe to.
    private var isIncognitoSingleSpace: Bool { isIncognito && workspace.visibleSpaces.count < 2 }

    // MARK: Swipe between Spaces

    /// The Space `direction` (+1 next, -1 previous) from the current one, in the switcher's order, wrapping around
    /// at the ends like Zen (the last Space's next is the first). With two Spaces both directions lead to the other
    /// one; with one Space there is none (the swipe rubber-bands).
    func swipeTarget(_ direction: Int) -> Space? {
        let spaces = workspace.visibleSpaces
        guard spaces.count > 1, direction != 0, let index = spaces.firstIndex(where: { $0.id == currentSpaceID }) else { return nil }
        let count = spaces.count
        return spaces[((index + direction) % count + count) % count]
    }

    // MARK: Pinned URL

    /// Loads a pinned tab's (or favorite's) pinned URL in the same tab, selecting it first. Nil = the selected tab.
    func backToPinnedURL(_ id: UUID? = nil) {
        guard let id = id ?? selectedItemID, let item = workspace.items[id], item.kind == .tab, item.section != .today,
              let home = item.url, let tab = workspace.tab(for: item) else {
            refusedLayoutRequests += 1
            rootView.pageNotice.show("Back to Pinned URL works on pinned tabs.", kind: .problem)
            return
        }
        if selectedItemID != id, workspace.isItem(item, visibleIn: currentSpace) { selectTab(id: id) }
        tab.load(home)
    }

    /// Whether the tab of a pinned item (or favorite) shows a page other than its pinned URL.
    func isAwayFromPinnedURL(_ item: SidebarItem) -> Bool {
        guard item.kind == .tab, item.section != .today, let tab = item.tab else { return false }
        return PinnedHome.isAway(current: tab.state.url, initial: tab.state.currentItemInitialURL, home: item.url)
    }

    // MARK: Mute

    /// Mutes or unmutes a tab (nil = the selected one; (M13a QA, #202) the Peek's page while a Peek is open, as for
    /// Print and Translate). The tab's handle is made if it has none yet, so an unloaded tab starts muted when it
    /// wakes.
    func toggleMute(_ id: UUID? = nil) {
        if id == nil, let peekTab = peek?.tab {
            peekTab.setAudioMuted(!peekTab.state.isAudioMuted)
            return
        }
        guard let id = id ?? selectedItemID, let item = workspace.items[id], let tab = workspace.tab(for: item) else {
            refusedLayoutRequests += 1
            rootView.pageNotice.show("There's no tab to mute here.", kind: .problem)
            return
        }
        tab.setAudioMuted(!tab.state.isAudioMuted)
        Self.muteDidChange()
    }

    /// (M13a QA, #201) A tab was muted or unmuted: every window's mini-player shows it.
    static func muteDidChange() {
        AereAppController.shared.browserControllers.forEach { $0.updateMediaControls() }
    }

    // MARK: Commands

    func runWindowCommand(_ command: AppCommand) {
        commandBar.dismiss()
        let settings = AereSettings.shared
        switch command {
        case .backToPinnedURL: backToPinnedURL()
        case .muteTab: toggleMute()
        case .resetSidebarWidth: settings.setSidebarWidth(SidebarWidth.default)
        case .sidebarSide: settings.setTabsPlace(settings.sidebarOnRight ? .left : .right)
        case .tabsOnTop: settings.setTabsPlace(.top)
        case .tabsOnLeft: settings.setTabsPlace(.left)
        case .tabsOnRight: settings.setTabsPlace(.right)
        default: break
        }
    }

    /// Context-menu items for a tab row: Back to Pinned URL and Set Pinned URL to This Page (pinned tabs and
    /// favorites; enabled once the tab has left its pinned URL), and Mute / Unmute Tab.
    func tabSoundAndHomeEntries(for item: SidebarItem) -> [ItemMenu.Entry] {
        let id = item.id
        var entries: [ItemMenu.Entry] = []
        if item.section != .today, item.url != nil {
            let away = isAwayFromPinnedURL(item)
            // (M13a QA, #198) Only a web page can be the new home (a data: page is away but can't be home).
            let onWebPage = item.tab.flatMap(Workspace.pageOnScreenURL(of:)).flatMap(PinnedHome.normalized) != nil
            entries = [
                .action(.init("Back to Pinned URL", "aere.menu.backToPinnedURL", isEnabled: away) { [weak self] in self?.backToPinnedURL(id) }),
                .action(.init("Set Pinned URL to This Page", "aere.menu.setPinnedURL", isEnabled: away && onWebPage) { [weak self] in
                    self?.workspace.setPinnedURLToCurrent(id)
                }),
            ]
        }
        let muted = item.tab?.state.isAudioMuted ?? false
        return entries + [.action(.init(muted ? "Unmute Tab" : "Mute Tab", "aere.menu.muteTab") { [weak self] in self?.toggleMute(id) }),
                          .separator]
    }
}

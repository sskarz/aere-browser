@testable import Aere_Browser
import AppKit
import CoreFoundation
import CoreGraphics
import Foundation
import QuartzCore
import SwiftUI
import WebKit
import XCTest

/// Smoke: scenarios and helpers of SidebarLayoutE2ETests, moved from SidebarLayoutSmokeE2ETests.swift.
@MainActor
extension SidebarLayoutE2ETests {

    // MARK: Pinned tab home URL

    /// A pinned tab that leaves its URL shows "/" after its icon; clicking the icon loads the pinned URL again in
    /// the same tab. A fragment isn't "away". Back to Pinned URL also runs from the row's menu and the Command Bar;
    /// Set Pinned URL to This Page moves the home (and it's saved). Today tabs never show the marker.
    func scenarioPinnedTabShowsSlashWhenAwayAndGoesHomeInTheSameTab() async throws {
        let storage = UUID()
        var window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try browser
        let workspace = try workspace
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        try chooseMenuItem("aere.menu.pin", for: .item(tab.id), in: browser)
        let item = try self.item(tab.id)
        XCTAssertEqual(item.section, .pinned)
        XCTAssertEqual(item.url?.path(), "/page-a")
        var pinnedRow = try row(tab.id, in: window)
        XCTAssertFalse(pinnedRow.isAwayFromHome, "At home: no marker")
        XCTAssertTrue(pinnedRow.homeButton.isHidden)

        // A fragment on the same page is still home.
        tab.load(fixtureURL("/page-a#section"))
        let fragment = await waitUntil { tab.state.url?.fragment == "section" }
        XCTAssertTrue(fragment)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(pinnedRow.isAwayFromHome, "A fragment doesn't count as away")

        // Away: the bound row shows the marker (wait for the view, not only the state; lesson #166).
        let tabsBefore = browser.tabs.count
        let itemsBefore = workspace.items.count
        let away = await load("/page-b", title: "Page B", in: tab)
        XCTAssertTrue(away)
        let marked = await waitUntil { pinnedRow.isAwayFromHome }
        XCTAssertTrue(marked, "A pinned tab on another page shows the '/'")
        XCTAssertEqual(pinnedRow.homeButton.accessibilityValue() as? String, "away")
        XCTAssertTrue(browser.isAwayFromPinnedURL(item))
        saveSnapshot(of: pinnedRow, "m13a-pinned-row-away")

        // A real click on the icon goes home, in the same tab, and the marker goes.
        let tokenBefore = fixtureServer.requestCount(matchingPath: "/page-a")
        click(pinnedRow.homeButton, at: NSPoint(x: pinnedRow.homeButton.iconRect.midX, y: pinnedRow.homeButton.iconRect.midY))
        let home = await waitUntil(timeout: 10) {
            tab.state.url?.path() == "/page-a" && !tab.state.isLoading && tab.state.title == "Page A"
        }
        XCTAssertTrue(home, "Clicking the icon loads the pinned URL")
        let unmarked = await waitUntil { !pinnedRow.isAwayFromHome }
        XCTAssertTrue(unmarked)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/page-a"), tokenBefore + 1, "Loaded once")
        XCTAssertEqual(browser.tabs.count, tabsBefore, "No new tab")
        XCTAssertEqual(workspace.items.count, itemsBefore, "No new sidebar item")
        XCTAssertEqual(browser.selectedTabID, tab.id)

        // The row's menu: disabled at home, enabled away.
        var menu = try XCTUnwrap(browser.menu(for: .item(tab.id)))
        XCTAssertEqual(menu.item(withIdentifier: "aere.menu.backToPinnedURL")?.isEnabled, false)
        XCTAssertEqual(menu.item(withIdentifier: "aere.menu.setPinnedURL")?.isEnabled, false)
        _ = await load("/page-c", title: "Page C", in: tab)
        menu = try XCTUnwrap(browser.menu(for: .item(tab.id)))
        XCTAssertEqual(menu.item(withIdentifier: "aere.menu.backToPinnedURL")?.isEnabled, true)
        try chooseMenuItem("aere.menu.backToPinnedURL", for: .item(tab.id), in: browser)
        let viaMenu = await waitUntil(timeout: 10) { tab.state.url?.path() == "/page-a" && !tab.state.isLoading }
        XCTAssertTrue(viaMenu, "Back to Pinned URL from the row's menu")

        // The Command Bar (selected tab).
        _ = await load("/page-b", title: "Page B", in: tab)
        try runCommand("back to pinned url", in: browser)
        let viaCommand = await waitUntil(timeout: 10) { tab.state.url?.path() == "/page-a" && !tab.state.isLoading }
        XCTAssertTrue(viaCommand, "Back to Pinned URL from the Command Bar")

        // Set Pinned URL to This Page: page B becomes home, the marker goes, and it's saved.
        _ = await load("/page-b", title: "Page B", in: tab)
        let markedAgain = await waitUntil { pinnedRow.isAwayFromHome }
        XCTAssertTrue(markedAgain)
        try chooseMenuItem("aere.menu.setPinnedURL", for: .item(tab.id), in: browser)
        XCTAssertEqual(item.url?.path(), "/page-b")
        pinnedRow = try row(tab.id, in: window)
        let rehomed = await waitUntil { !pinnedRow.isAwayFromHome }
        XCTAssertTrue(rehomed, "The current page is the new home")

        // A Today tab never shows the marker, has no home items, and the command says no.
        let today = try await openTabAndWait(fixtureURL("/page-c"))
        _ = await load("/page-a", title: "Page A", in: today)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(try row(today.id, in: window).isAwayFromHome)
        let todayMenu = menuIdentifiers(for: .item(today.id), in: browser)
        XCTAssertFalse(todayMenu.contains("aere.menu.backToPinnedURL"))
        XCTAssertTrue(todayMenu.contains("aere.menu.muteTab"))
        let refused = browser.refusedLayoutRequests
        try runCommand("back to pinned url", in: browser)
        XCTAssertEqual(browser.refusedLayoutRequests, refused + 1, "Nothing to go back to on a Today tab")
        XCTAssertEqual(today.state.url?.path(), "/page-a", "The Today tab stays where it is")

        // Relaunch: the new home is kept.
        window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        let restored = try XCTUnwrap(try self.workspace.items[tab.id])
        XCTAssertEqual(restored.url?.path(), "/page-b", "Set Pinned URL is saved")
        XCTAssertEqual(restored.section, .pinned)
        XCTAssertFalse(try row(tab.id, in: window).isAwayFromHome, "An unloaded pinned tab shows no marker")
        XCTAssertFalse(NSApp.isActive)
    }

    /// A page reached by server redirects from the pinned URL is still home (WebKit's back/forward item keeps the
    /// URL that was asked for).
    func scenarioRedirectFromThePinnedURLIsStillHome() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        try chooseMenuItem("aere.menu.pin", for: .item(tab.id), in: browser)
        let item = try self.item(tab.id)
        // The pinned URL is the start of a redirect chain (as a site's bare domain often is).
        item.url = fixtureURL("/redirect-1")
        browser.workspaceDidChange(try workspace)
        browser.backToPinnedURL(tab.id)
        let landed = await waitUntil(timeout: 10) {
            tab.state.url?.path() == "/redirect-final" && !tab.state.isLoading && tab.state.title == "Redirect Final"
        }
        XCTAssertTrue(landed)
        let initial = await waitUntil { tab.state.currentItemInitialURL?.path() == "/redirect-1" }
        XCTAssertTrue(initial, "The back/forward item remembers the requested URL (got \(String(describing: tab.state.currentItemInitialURL)))")
        XCTAssertFalse(browser.isAwayFromPinnedURL(item), "A redirect from home is home")
        let redirectedRow = try row(tab.id, in: window)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(redirectedRow.isAwayFromHome)

        // The comparison rules on their own.
        let home = URL(string: "https://Example.com:443/inbox/?a=1#top")!
        XCTAssertFalse(PinnedHome.isAway(current: URL(string: "https://example.com/inbox?a=1"), initial: nil, home: home))
        XCTAssertTrue(PinnedHome.isAway(current: URL(string: "https://example.com/inbox?a=2"), initial: nil, home: home))
        XCTAssertTrue(PinnedHome.isAway(current: URL(string: "http://example.com/inbox?a=1"), initial: nil, home: home))
        XCTAssertFalse(PinnedHome.isAway(current: URL(string: "about:blank"), initial: nil, home: home), "Only web pages count")
        XCTAssertFalse(PinnedHome.isAway(current: URL(string: "https://example.com"), initial: nil,
                                         home: URL(string: "https://example.com/")))
    }

    // MARK: Collapsed sidebar (the removed compact mode's behaviour)

    /// Collapsed (⌘S): the sidebar and header hide, the page card takes the window inside the bezel. A pointer at
    /// the window's edge slides the sidebar in over the page (no reflow); leaving it hides it after the delay,
    /// coming back cancels the hide. An overlay opened from it keeps it. Split View fills the same card. "Reset
    /// Sidebar Width" is a Command Bar / View menu command. The removed compact-mode setting opens windows collapsed once.
    func scenarioCollapsedSidebarRevealsAtTheEdgeHoldsForOverlaysAndMigratesOldCompactMode() async throws {
        let storage = UUID()
        var window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try browser
        let first = try await openTabAndWait(fixtureURL("/page-a"))
        let second = try await openTabAndWait(fixtureURL("/page-b"))
        var root = browser.rootView
        let normalContainer = root.container.frame
        XCTAssertEqual(layoutValue(browser), "left")

        browser.toggleSidebar()
        XCTAssertEqual(layoutValue(browser), "left collapsed")
        XCTAssertTrue(root.sidebar.isHidden)
        XCTAssertTrue(root.header.isHidden)
        // (ui-fixes) The card is inset by the same thin edge on all four sides (the container adds its shadow's 4 pt).
        let edge = BrowserRootView.outerEdge
        XCTAssertEqual(root.container.frame.width, root.bounds.width - 2 * edge + AereTheme.shadowOffset, accuracy: 0.5, "The page card takes the room")
        XCTAssertGreaterThan(root.container.frame.width, normalContainer.width + 200)
        XCTAssertEqual(root.bezel.frame, root.bounds, "The bezel still rings the window")
        let compactContainer = root.container.frame
        let pageView = try webView(of: second)
        let grown = await waitUntil {
            pageView.convert(pageView.bounds, to: root).width >= compactContainer.width - 40
        }
        XCTAssertTrue(grown, "The web view itself fills the wider card")
        try await Task.sleep(for: .milliseconds(300))
        saveSnapshot(window: window, "m13a-compact-hidden")

        // Pointer at the left edge: the sidebar slides in over the page; the page doesn't move.
        movePointer(to: NSPoint(x: 3, y: root.bounds.midY), in: browser)
        XCTAssertEqual(layoutValue(browser), "left collapsed revealed")
        XCTAssertFalse(root.sidebar.isHidden)
        XCTAssertFalse(root.header.isHidden)
        XCTAssertFalse(root.floatingShadow.isHidden)
        XCTAssertEqual(root.sidebar.frame, root.floatingSidebarFrame)
        XCTAssertEqual(root.container.frame, compactContainer, "No reflow")
        // (#882) `lastSlideAnimated` says what happened: the bare test host (no `sidebarAnimationOverride`) changes at once.
        // The animated slide is checked on screen in SidebarCollapseE2ETests+FloatingHide.
        XCTAssertEqual(root.lastSlideAnimated, false, "The bare test host lands the slide at once")
        let traffic = try XCTUnwrap(driver.findView(identifier: "aere.trafficLights", in: window))
        XCTAssertFalse(traffic.isHiddenOrHasHiddenAncestor, "The traffic lights come with it")
        saveSnapshot(window: window, "m13a-compact-revealed")

        // Clicking a tab in it works (and the pointer over it keeps it).
        click(try row(first.id, in: window))
        XCTAssertEqual(browser.selectedTabID, first.id)
        movePointer(to: NSPoint(x: root.sidebar.frame.midX, y: root.sidebar.frame.midY), in: browser)
        XCTAssertFalse(root.floating.isHidePending)

        // Leaving schedules the hide; coming back cancels it; leaving again hides it after the delay.
        let page = NSPoint(x: root.container.frame.midX + 200, y: root.container.frame.midY)
        movePointer(to: page, in: browser)
        XCTAssertTrue(root.floating.isHidePending)
        movePointer(to: NSPoint(x: root.sidebar.frame.midX, y: root.sidebar.frame.midY), in: browser)
        XCTAssertFalse(root.floating.isHidePending, "Coming back keeps it")
        try await Task.sleep(for: .milliseconds(Int(FloatingSidebarController.hideDelay * 1000) + 100))
        XCTAssertTrue(root.isSidebarRevealed)
        let leftAt = Date()
        movePointer(to: page, in: browser)
        let hidden = await waitUntil(timeout: 3) { !root.isSidebarRevealed }
        XCTAssertTrue(hidden)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(leftAt), FloatingSidebarController.hideDelay - 0.05, "After the delay")
        XCTAssertTrue(root.sidebar.isHidden)
        XCTAssertEqual(layoutValue(browser), "left collapsed")

        // An overlay opened from the sidebar keeps it out until the overlay closes.
        browser.showProfileSwitcher()
        XCTAssertTrue(root.isSidebarRevealed, "The profile switcher's anchor is shown")
        XCTAssertNotNil(root.overlay)
        movePointer(to: page, in: browser)
        try await Task.sleep(for: .milliseconds(Int(FloatingSidebarController.hideDelay * 1000) + 100))
        XCTAssertTrue(root.isSidebarRevealed, "Kept while the overlay is up")
        browser.dismissOverlay()
        let hiddenAfterOverlay = await waitUntil(timeout: 3) { !root.isSidebarRevealed }
        XCTAssertTrue(hiddenAfterOverlay)

        // Split View fills the same full card.
        try chooseMenuItem("aere.menu.addToSplit", for: .item(second.id), in: browser)
        let split = try XCTUnwrap(driver.findView(identifier: "aere.splitContainer", in: window))
        let splitShown = await waitUntil { !split.isHiddenOrHasHiddenAncestor }
        XCTAssertTrue(splitShown)
        XCTAssertEqual(root.container.frame, compactContainer)
        let splitFrame = split.convert(split.bounds, to: root)
        XCTAssertTrue(root.container.frame.insetBy(dx: -1, dy: -1).contains(splitFrame), "Panes inside the full card")
        saveSnapshot(window: window, "m13a-compact-split")

        // The removed compact-mode setting: a stored "on" opens this launch's windows collapsed, then the key is gone.
        let settings = AereSettings.shared
        settings.defaults.set(true, forKey: AereSettings.legacyCompactModeKey)
        AereSettings.reload(for: AereLaunchOptions.current)
        XCTAssertTrue(AereSettings.shared.legacyCompactModeWasOn)
        XCTAssertNil(AereSettings.shared.defaults.object(forKey: AereSettings.legacyCompactModeKey), "The key is removed at once")
        let migrated = try XCTUnwrap(AereAppController.shared.openBrowserWindow())
        XCTAssertTrue(migrated.rootView.isSidebarCollapsed, "A window of that launch opens collapsed")
        XCTAssertEqual(layoutValue(migrated), "left collapsed")
        AereSettings.reload(for: AereLaunchOptions.current)
        XCTAssertFalse(AereSettings.shared.legacyCompactModeWasOn, "Only once")

        // Reset Sidebar Width: the Command Bar command and the View menu item (when the test host has a main menu).
        root = browser.rootView
        AereSettings.shared.setSidebarWidth(330)
        XCTAssertEqual(LayoutMenuModel.shared.sidebarWidthIsDefault, false)
        try runCommand("reset sidebar width", in: browser)
        XCTAssertEqual(AereSettings.shared.sidebarWidth, SidebarWidth.default)
        XCTAssertTrue(LayoutMenuModel.shared.sidebarWidthIsDefault, "The menu item is disabled at the default")
        AereSettings.shared.setSidebarWidth(330)
        if let menuItem = mainMenuItem("Reset Sidebar Width"), let owner = menuItem.menu {
            XCTAssertEqual(menuItem.keyEquivalent, "", "No shortcut")
            // SwiftUI rebuilds menu items lazily, so the NSMenuItem's enabled state may lag the model (asserted above).
            let enabled = await waitUntil(timeout: 3) { owner.update(); return menuItem.isEnabled }
            if enabled {
                owner.performActionForItem(at: owner.index(of: menuItem))
                let viaMenu = await waitUntil { AereSettings.shared.sidebarWidth == SidebarWidth.default }
                XCTAssertTrue(viaMenu, "View ▸ Reset Sidebar Width")
            } else {
                print("UI-FIXES-NOTE View ▸ Reset Sidebar Width exists but the test host's menu didn't enable it (state read from LayoutMenuModel)")
            }
        } else {
            print("UI-FIXES-NOTE the test host has no View ▸ Reset Sidebar Width menu item")
        }
        XCTAssertNil(mainMenuItem("Compact Mode"), "Compact mode is gone from the View menu")
        XCTAssertFalse(NSApp.isActive)
    }

    /// With Reduce Motion the sidebar appears and goes without sliding.
    func scenarioCollapsedSidebarUnderReduceMotionDoesNotSlide() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light", "--reduce-motion"])
        let browser = try browser
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        setCollapsedEverywhere(true)
        let root = browser.rootView
        movePointer(to: NSPoint(x: 2, y: root.bounds.midY), in: browser)
        XCTAssertTrue(root.isSidebarRevealed)
        XCTAssertEqual(root.lastSlideAnimated, false, "Reduce Motion: no slide")
        XCTAssertEqual(root.sidebar.frame, root.floatingSidebarFrame, "Already in place")
        movePointer(to: NSPoint(x: root.bounds.midX + 100, y: root.bounds.midY), in: browser)
        let hidden = await waitUntil(timeout: 3) { !root.isSidebarRevealed }
        XCTAssertTrue(hidden)
        XCTAssertEqual(root.lastSlideAnimated, false)
    }

    // MARK: Sidebar on the right

    /// Settings ▸ Show the sidebar on the right mirrors the window: sidebar, header and traffic lights on the right,
    /// the page card on the left, overlays opened from the sidebar line up with their control's right edge, drops
    /// in the sidebar still work, the collapsed sidebar's edge is the right one, and its chrome comes back on the right. Saved.
    func scenarioSidebarOnTheRightMirrorsTheLayout() async throws {
        let storage = UUID()
        var window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try browser
        let workspace = try workspace
        let a = try await openTabAndWait(fixtureURL("/page-a?title=Alpha"))
        let c = try await openTabAndWait(fixtureURL("/page-a?title=Charlie"))
        var root = browser.rootView
        let b = BrowserRootView.bezelThickness

        let (settingsWindow, pane) = openSettings()
        defer { settingsWindow.orderOut(nil) }
        XCTAssertFalse(pane.sidebarOnRightToggle.isOn)
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.sidebarOnRightToggle", in: settingsWindow))
        XCTAssertTrue(AereSettings.shared.sidebarOnRight)
        XCTAssertEqual(layoutValue(browser), "right")
        XCTAssertEqual(root.sidebar.frame.maxX, root.bounds.width - b, accuracy: 0.5, "Sidebar on the right")
        XCTAssertLessThanOrEqual(root.container.frame.maxX, root.sidebar.frame.minX + 0.5, "Page card on the left")
        XCTAssertGreaterThanOrEqual(root.header.frame.minX, root.sidebar.frame.minX)
        XCTAssertLessThanOrEqual(root.header.frame.maxX, root.sidebar.frame.maxX)
        let traffic = try XCTUnwrap(driver.findView(identifier: "aere.trafficLights", in: window))
        let trafficFrame = traffic.convert(traffic.bounds, to: root)
        XCTAssertGreaterThan(trafficFrame.minX, root.bounds.midX, "Traffic lights travel with the header")
        saveSnapshot(window: window, "m13a-right-sidebar")

        // An overlay anchored in the sidebar lines up with the control's right edge and stays in the window.
        browser.showProfileSwitcher()
        let overlay = try XCTUnwrap(root.overlay)
        overlay.layoutSubtreeIfNeeded()
        let card = overlay.card.convert(overlay.card.bounds, to: root)
        let anchor = root.sidebar.profileSelector.convert(root.sidebar.profileSelector.bounds, to: root)
        XCTAssertEqual(card.maxX, anchor.maxX, accuracy: 24, "Right-aligned to its control")
        XCTAssertTrue(root.bounds.contains(card), "Inside the window (card \(card))")
        saveSnapshot(window: window, "m13a-right-sidebar-overlay")
        browser.dismissOverlay()

        // A real drag in the mirrored sidebar: the indicator follows and the drop lands.
        let space = browser.currentSpace
        XCTAssertEqual(workspace.todayItems(in: space).map(\.id), [c.id, a.id])
        let rowA = try row(a.id, in: window), rowC = try row(c.id, in: window)
        let start = rowA.convert(NSPoint(x: rowA.bounds.midX, y: rowA.bounds.midY), to: nil)
        let aboveC = rowC.convert(NSPoint(x: rowC.bounds.midX, y: rowC.bounds.height * 0.2), to: nil)
        driver.pressAndDrag(from: start, through: [aboveC], in: window)
        let indicator = try XCTUnwrap(driver.findView(identifier: "aere.sidebarDropIndicator", in: window))
        XCTAssertFalse(indicator.isHidden)
        XCTAssertEqual(indicator.accessibilityValue() as? String, "before:\(c.id.uuidString)")
        let indicatorFrame = indicator.convert(indicator.bounds, to: root)
        XCTAssertGreaterThanOrEqual(indicatorFrame.minX, root.sidebar.frame.minX - 1, "Drawn inside the right-hand sidebar")
        driver.release(at: aboveC, in: window)
        XCTAssertEqual(workspace.todayItems(in: space).map(\.id), [a.id, c.id])

        // Compact mode's edge is the right one.
        setCollapsedEverywhere(true)
        XCTAssertEqual(layoutValue(browser), "right collapsed")
        movePointer(to: NSPoint(x: 3, y: root.bounds.midY), in: browser)
        XCTAssertFalse(root.isSidebarRevealed, "The left edge does nothing")
        movePointer(to: NSPoint(x: root.bounds.width - 3, y: root.bounds.midY), in: browser)
        XCTAssertTrue(root.isSidebarRevealed, "The right edge brings it in")
        XCTAssertEqual(root.sidebar.frame, root.floatingSidebarFrame)
        XCTAssertGreaterThan(root.sidebar.frame.minX, root.bounds.midX)
        saveSnapshot(window: window, "m13a-right-compact-revealed")
        setCollapsedEverywhere(false)

        // Collapsed (⌘S): (ui-fixes) no header strip any more; the chrome comes back on the right with the sidebar.
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "s", modifierFlags: .command, keyCode: 1, in: window))
        XCTAssertTrue(root.isSidebarCollapsed)
        XCTAssertTrue(root.header.isHidden, "No header strip while collapsed")
        movePointer(to: NSPoint(x: root.bounds.width - 3, y: root.bounds.midY), in: browser)
        XCTAssertTrue(root.isSidebarRevealed)
        XCTAssertFalse(root.header.isHidden)
        XCTAssertGreaterThan(root.header.frame.minX, root.bounds.midX, "The revealed header is on the right")
        movePointer(to: NSPoint(x: root.bounds.midX, y: root.bounds.midY), in: browser)
        let goneAgain = await waitUntil(timeout: 3) { !root.isSidebarRevealed }
        XCTAssertTrue(goneAgain)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "s", modifierFlags: .command, keyCode: 1, in: window))
        XCTAssertFalse(root.isSidebarCollapsed)

        // Saved; the Command Bar moves it back.
        window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        root = browser.rootView
        XCTAssertEqual(layoutValue(browser), "right", "Kept across a relaunch")
        XCTAssertEqual(root.sidebar.frame.maxX, root.bounds.width - b, accuracy: 0.5)
        try runCommand("move sidebar to the other side", in: browser)
        XCTAssertFalse(AereSettings.shared.sidebarOnRight)
        XCTAssertEqual(layoutValue(browser), "left")
        XCTAssertEqual(root.sidebar.frame.minX, b, accuracy: 0.5)
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: Look

    /// Light and Dark: a pinned row away from home with its "/", the speaker on a playing and a muted row, compact
    /// mode hidden and revealed, and the right-hand layout. Snapshots for review.
    func scenarioLookInLightAndDark() async throws {
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", dark ? "Dark" : "Light"])
            let browser = try browser
            let pinned = try await openTabAndWait(fixtureURL("/page-a"))
            try chooseMenuItem("aere.menu.pin", for: .item(pinned.id), in: browser)
            _ = await load("/page-b", title: "Page B", in: pinned)
            let pinnedRow = try row(pinned.id, in: window)
            let marked = await waitUntil { pinnedRow.isAwayFromHome }
            XCTAssertTrue(marked)
            let playing = try await openTabAndWait(fixtureURL("/media/audio"))
            try await startPlayback(of: playing)
            let mutedTab = try await openTabAndWait(fixtureURL("/media/audio"))
            try await startPlayback(of: mutedTab)
            browser.toggleMute(mutedTab.id)
            let playingRow = try row(playing.id, in: window), mutedRow = try row(mutedTab.id, in: window)
            let speakers = await waitUntil(timeout: 8) {
                playingRow.muteButton.accessibilityValue() as? String == "playing"
                    && mutedRow.muteButton.accessibilityValue() as? String == "muted"
            }
            XCTAssertTrue(speakers)
            let sidebar = browser.rootView.sidebar
            saveSnapshot(of: sidebar, "m13a-sidebar-home-and-mute-\(mode)")
            saveSnapshot(window: window, "m13a-window-\(mode)")

            setCollapsedEverywhere(true)
            try await Task.sleep(for: .milliseconds(400))
            saveSnapshot(window: window, "m13a-compact-hidden-\(mode)")
            movePointer(to: NSPoint(x: 3, y: browser.rootView.bounds.midY), in: browser)
            XCTAssertTrue(browser.rootView.isSidebarRevealed)
            saveSnapshot(window: window, "m13a-compact-revealed-\(mode)")
            setCollapsedEverywhere(false)

            AereSettings.shared.setSidebarOnRight(true)
            saveSnapshot(window: window, "m13a-right-sidebar-\(mode)")
            AereSettings.shared.setSidebarOnRight(false)
        }
    }

    /// Loads `path` in `tab` and waits until it has finished with `title`.
    @discardableResult
    func load(_ path: String, title: String, in tab: BrowserTabHandle) async -> Bool {
        tab.load(fixtureURL(path))
        return await waitUntil(timeout: 10) {
            !tab.state.isLoading && tab.state.title == title && tab.state.url?.path() == URL(string: "http://x\(path)")?.path()
        }
    }

    func layoutValue(_ browser: BrowserWindowController) -> String? {
        browser.rootView.accessibilityValue() as? String
    }

    /// The Settings pane in its own window, as the Settings scene shows it.
    func openSettings(dark: Bool = false) -> (NSWindow, AereSettingsPaneView) {
        let pane = AereSettingsPaneView(frame: NSRect(x: 0, y: 0, width: 480, height: AereSettingsPaneView.height))
        let window = NSWindow(contentRect: pane.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = pane
        window.orderBack(nil)
        pane.layoutSubtreeIfNeeded()
        return (window, pane)
    }

    /// A View-menu item by title, if the test host has a main menu.
    func mainMenuItem(_ title: String) -> NSMenuItem? {
        guard let mainMenu = NSApp.mainMenu else { return nil }
        mainMenu.update()
        func walk(_ menu: NSMenu) -> NSMenuItem? {
            for item in menu.items {
                if item.title == title { return item }
                if let sub = item.submenu, let found = walk(sub) { return found }
            }
            return nil
        }
        return walk(mainMenu)
    }

    func startPlayback(of tab: BrowserTabHandle) async throws {
        _ = try await evaluateJavaScript("document.querySelector('#play-audio').click(); 0", in: webView(of: tab))
        let playing = await waitUntil(timeout: 8) { tab.state.media?.isPlaying == true }
        XCTAssertTrue(playing, "The audio fixture plays")
    }
}

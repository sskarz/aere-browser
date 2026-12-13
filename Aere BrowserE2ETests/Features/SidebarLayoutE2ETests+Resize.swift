@testable import Aere_Browser
import AppKit
import CoreFoundation
import CoreGraphics
import Foundation
import QuartzCore
import SwiftUI
import WebKit
import XCTest

/// Resize: scenarios and helpers of SidebarLayoutE2ETests, moved from SidebarResizeCollapseSmokeE2ETests.swift.
@MainActor
extension SidebarLayoutE2ETests {

    // MARK: Collapsed sidebar

    /// ⌘S collapses to Arc's layout: no header strip, the page card inset the same on all four sides, the traffic
    /// lights, toggle and navigation hidden with the sidebar. The window's edge slides the sidebar in with them,
    /// leaving hides it, the revealed toggle docks it, and ⌘S brings the docked column back as it was.
    func scenarioCollapsedSidebarFillsTheWindowAndFloatsBackAtTheEdge() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let second = try await openTabAndWait(fixtureURL("/page-b"))
        let root = browser.rootView
        let dockedContainer = root.container.frame
        XCTAssertEqual(layoutValue(browser), "left")
        XCTAssertTrue(isVisible(root.header))
        XCTAssertEqual(dockedContainer.minX, bezel + SidebarWidth.default, accuracy: 0.5)
        // Docked gaps match the collapsed ones: Zen's 8 pt (zen.theme.content-element-separation) all round.
        XCTAssertEqual(BrowserRootView.outerEdge, 8)
        let dockedCard = card(root)
        XCTAssertEqual(dockedCard.minY, 8, accuracy: 0.5)
        XCTAssertEqual(root.bounds.width - dockedCard.maxX, 8, accuracy: 0.5)
        XCTAssertEqual(root.bounds.height - dockedCard.maxY, 8, accuracy: 0.5)
        XCTAssertEqual(FloatingSidebarController.edgeWidth, BrowserRootView.outerEdge, "The reveal strip is as wide as the gap")
        try await Task.sleep(for: .milliseconds(120))
        await saveComposedSnapshot(window: window, "B2-docked")

        pressCommandS(in: window)
        XCTAssertTrue(root.isSidebarCollapsed)
        XCTAssertEqual(layoutValue(browser), "left collapsed")
        XCTAssertTrue(root.sidebar.isHidden)
        XCTAssertTrue(root.header.isHidden, "No header strip")
        let traffic = try XCTUnwrap(driver.findView(identifier: "aere.trafficLights", in: window))
        XCTAssertFalse(isVisible(traffic), "Traffic lights go with the sidebar")
        XCTAssertFalse(isVisible(root.header.sidebarToggle))
        XCTAssertFalse(isVisible(root.header.backButton))
        XCTAssertFalse(isVisible(try handle(in: window)), "Nothing to resize while it is away")

        // The card is inset by the same thin edge on all four sides.
        let edge = BrowserRootView.outerEdge
        let rect = card(root)
        XCTAssertEqual(rect.minX, edge, accuracy: 0.5)
        XCTAssertEqual(rect.minY, edge, accuracy: 0.5)
        XCTAssertEqual(root.bounds.width - rect.maxX, edge, accuracy: 0.5)
        XCTAssertEqual(root.bounds.height - rect.maxY, edge, accuracy: 0.5)
        XCTAssertEqual(edge, 8, "Zen's content-element-separation")
        XCTAssertGreaterThanOrEqual(edge, bezel)
        XCTAssertGreaterThan(rect.width, dockedContainer.width + 200)
        XCTAssertEqual(root.bezel.frame, root.bounds)
        let pageView = try webView(of: second)
        let grown = await waitUntil { pageView.convert(pageView.bounds, to: root).width >= rect.width - 40 }
        XCTAssertTrue(grown, "The web view fills the wider card")
        try await Task.sleep(for: .milliseconds(120))
        await saveComposedSnapshot(window: window, "B2-collapsed-zen-edge")

        // The window's sidebar edge brings the floating sidebar in over the page, with the chrome.
        movePointer(to: NSPoint(x: 3, y: root.bounds.midY), in: browser)
        XCTAssertEqual(layoutValue(browser), "left collapsed revealed")
        XCTAssertFalse(root.sidebar.isHidden)
        XCTAssertTrue(isVisible(traffic))
        XCTAssertTrue(isVisible(root.header.sidebarToggle))
        XCTAssertTrue(isVisible(root.header.backButton))
        XCTAssertEqual(root.sidebar.frame, root.floatingSidebarFrame)
        XCTAssertEqual(root.sidebar.frame.width, SidebarWidth.default, accuracy: 0.5)
        XCTAssertEqual(card(root), rect, "The page does not reflow")
        XCTAssertTrue(root.sidebar.isFloating)
        XCTAssertTrue(isVisible(try handle(in: window)), "The floating sidebar resizes too")
        try await Task.sleep(for: .milliseconds(120))
        await saveComposedSnapshot(window: window, "B2-collapsed-revealed")

        // Leaving hides it after the delay; coming back first keeps it.
        movePointer(to: NSPoint(x: root.bounds.midX, y: root.bounds.midY), in: browser)
        try await Task.sleep(for: .milliseconds(150))
        movePointer(to: NSPoint(x: 100, y: root.bounds.midY), in: browser)
        try await Task.sleep(for: .milliseconds(Int(FloatingSidebarController.hideDelay * 1000) + 100))
        XCTAssertTrue(root.isSidebarRevealed, "Coming back cancelled the hide")
        movePointer(to: NSPoint(x: root.bounds.midX, y: root.bounds.midY), in: browser)
        let hidden = await waitUntil(timeout: 3) { !root.isSidebarRevealed }
        XCTAssertTrue(hidden)
        XCTAssertTrue(root.header.isHidden)

        // Reveal, then the revealed toggle docks it again.
        movePointer(to: NSPoint(x: 3, y: root.bounds.midY), in: browser)
        XCTAssertTrue(root.isSidebarRevealed)
        root.layoutSubtreeIfNeeded()
        let toggle = root.header.sidebarToggle
        driver.clickInWindow(at: toggle.convert(NSPoint(x: toggle.bounds.midX, y: toggle.bounds.midY), to: nil), in: window)
        XCTAssertFalse(root.isSidebarCollapsed, "The toggle expands the sidebar")
        XCTAssertEqual(layoutValue(browser), "left")
        XCTAssertEqual(root.container.frame, dockedContainer)
        XCTAssertTrue(isVisible(root.header))
        XCTAssertFalse(root.sidebar.isFloating)

        // ⌘S twice: collapsed and docked again.
        pressCommandS(in: window)
        XCTAssertTrue(root.isSidebarCollapsed)
        pressCommandS(in: window)
        XCTAssertFalse(root.isSidebarCollapsed)
        XCTAssertEqual(root.container.frame, dockedContainer)
        XCTAssertFalse(NSApp.isActive)
    }

    /// The outer edge holds the window: a real drag there moves it, a double click does what the system setting
    /// says, and the card itself and the docked layout keep their own behaviour.
    func scenarioTheOuterEdgeDragsTheWindowAndDoubleClickFollowsTheSystemSetting() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let root = browser.rootView
        XCTAssertTrue(root.mouseDownCanMoveWindow, "Docked: the background moves the window as before")
        pressCommandS(in: window)
        XCTAssertFalse(root.mouseDownCanMoveWindow, "Floating: the edge handles the drag itself")
        let edge = BrowserRootView.outerEdge
        XCTAssertTrue(edge < 14)

        // Each of the four sides is a drag area.
        let spots = [NSPoint(x: edge / 2, y: root.bounds.midY), NSPoint(x: root.bounds.width - edge / 2, y: root.bounds.midY),
                     NSPoint(x: root.bounds.midX, y: edge / 2), NSPoint(x: root.bounds.midX, y: root.bounds.height - edge / 2)]
        for spot in spots {
            let inSuperview = try XCTUnwrap(root.superview).convert(root.convert(spot, to: nil), from: nil)
            XCTAssertTrue(root.hitTest(inSuperview) === root, "The edge at \(spot) is the root's")
            let before = window.frame.origin
            drag(from: spot, through: [NSPoint(x: spot.x + 20, y: spot.y + 10), NSPoint(x: spot.x + 60, y: spot.y + 30)], in: root)
            // The window moves by the pointer's motion in window coordinates (flipped y: down is negative).
            XCTAssertEqual(window.frame.origin.x - before.x, 60, accuracy: 1, "Dragged right at \(spot)")
            XCTAssertEqual(window.frame.origin.y - before.y, -30, accuracy: 1, "Dragged down at \(spot)")
            window.setFrameOrigin(before)
        }

        // Double click: the system's setting (read here, applied through the hook).
        var performed: [TitleBarDoubleClickAction] = []
        root.edgeDrag.perform = { performed.append($0) }
        for action in [TitleBarDoubleClickAction.zoom, .minimize, .none] {
            root.edgeDrag.action = { action }
            send(.leftMouseDown, at: spots[0], clickCount: 2, in: root)
            send(.leftMouseUp, at: spots[0], clickCount: 2, in: root)
        }
        XCTAssertEqual(performed, [.zoom, .minimize, .none])
        XCTAssertEqual(root.edgeDrag.doubleClicks, 3)
        XCTAssertNil(root.edgeDrag.start)

        // The setting's meaning: `AppleActionOnDoubleClick` values, then the older switch (never the owner's real
        // preferences: `resolve` takes the values).
        XCTAssertEqual(TitleBarDoubleClickAction.resolve(action: nil, legacyMinimize: false), .zoom, "Absent = zoom")
        for (value, expected) in [("Maximize", TitleBarDoubleClickAction.zoom), ("Minimize", .minimize), ("None", .none), ("Fill", .zoom)] {
            XCTAssertEqual(TitleBarDoubleClickAction.resolve(action: value, legacyMinimize: false), expected, value)
        }
        XCTAssertEqual(TitleBarDoubleClickAction.resolve(action: nil, legacyMinimize: true), .minimize, "The older switch")
        XCTAssertEqual(TitleBarDoubleClickAction.resolve(action: "None", legacyMinimize: true), .none, "The newer one wins")
        _ = TitleBarDoubleClickAction.current()

        // A drag that starts on the card is the page's, not the window's.
        let origin = window.frame.origin
        let inside = NSPoint(x: root.bounds.midX, y: root.bounds.midY)
        drag(from: inside, through: [NSPoint(x: inside.x + 40, y: inside.y + 40)], in: root)
        XCTAssertEqual(window.frame.origin, origin, "The card doesn't move the window")
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: Resizable width

    /// A real drag on the handle resizes the sidebar live, the page card follows, nothing reloads, and the width is
    /// clamped at the minimum and the maximum. A double click resets it. It is saved and survives a relaunch.
    func scenarioDraggingTheHandleResizesClampsAndPersists() async throws {
        let storage = UUID()
        var window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try browser
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        var root = browser.rootView
        let token = try await loadToken(of: tab)
        let requests = fixtureServer.requestCount(matchingPath: "/page-a")
        let handle = try handle(in: window)
        XCTAssertEqual(handle.accessibilityRole(), .splitter)
        XCTAssertEqual(handle.accessibilityLabel(), "Resize Sidebar")
        XCTAssertTrue(handle.cursor === NSCursor.resizeLeftRight, "A left-right resize cursor")
        XCTAssertEqual(root.sidebar.frame.width, SidebarWidth.default, accuracy: 0.5)
        XCTAssertEqual(handle.frame.midX, root.sidebar.frame.maxX, accuracy: 0.5, "On the sidebar's inner edge")
        XCTAssertEqual(handle.frame.height, root.sidebar.frame.height, accuracy: 0.5)
        XCTAssertEqual(handle.accessibilityValue() as? String, "252")

        // Widen by 100: live (mid-drag, before the release) and then saved.
        var centre = handleCentre(root)
        send(.leftMouseDown, at: centre, in: root)
        XCTAssertTrue(handle.isDragging)
        send(.leftMouseDragged, at: NSPoint(x: centre.x + 60, y: centre.y), in: root)
        XCTAssertEqual(root.sidebar.frame.width, 312, accuracy: 0.5, "Live while dragging")
        XCTAssertEqual(root.container.frame.minX, bezel + 312, accuracy: 0.5, "The page card follows")
        XCTAssertEqual(AereSettings.shared.sidebarWidth, SidebarWidth.default, "Not saved until the release")
        send(.leftMouseDragged, at: NSPoint(x: centre.x + 100, y: centre.y), in: root)
        send(.leftMouseUp, at: NSPoint(x: centre.x + 100, y: centre.y), in: root)
        XCTAssertFalse(handle.isDragging)
        XCTAssertEqual(root.sidebar.frame.width, 352, accuracy: 0.5)
        XCTAssertEqual(AereSettings.shared.sidebarWidth, 352, accuracy: 0.5)
        XCTAssertEqual(handle.accessibilityValue() as? String, "352")
        try await Task.sleep(for: .milliseconds(120))
        let pageView = try webView(of: tab)
        XCTAssertEqual(pageView.convert(pageView.bounds, to: root).minX, root.container.frame.minX, accuracy: 3)
        let token2 = try await loadToken(of: tab)
        XCTAssertEqual(token2, token, "No reload")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/page-a"), requests)

        // The maximum.
        centre = handleCentre(root)
        drag(from: centre, through: [NSPoint(x: centre.x + 300, y: centre.y), NSPoint(x: centre.x + 900, y: centre.y)], in: root)
        XCTAssertEqual(root.sidebar.frame.width, SidebarWidth.maximum, accuracy: 0.5, "Clamped at the maximum")
        XCTAssertEqual(AereSettings.shared.sidebarWidth, SidebarWidth.maximum, accuracy: 0.5)
        try await Task.sleep(for: .milliseconds(120))
        await saveComposedSnapshot(window: window, "B-after-sidebar-max-width")

        // The minimum: a drag to 100 (above the fold-away threshold) clamps at the minimum.
        centre = handleCentre(root)
        drag(from: centre, through: [NSPoint(x: centre.x - 200, y: centre.y), NSPoint(x: centre.x - 400, y: centre.y)], in: root)
        XCTAssertEqual(root.sidebar.frame.width, SidebarWidth.minimum, accuracy: 0.5, "Clamped at the minimum")
        XCTAssertFalse(root.isSidebarCollapsed)
        try await Task.sleep(for: .milliseconds(120))
        await saveComposedSnapshot(window: window, "B-after-sidebar-min-width")

        // Double click resets to the default.
        centre = handleCentre(root)
        send(.leftMouseDown, at: centre, clickCount: 2, in: root)
        send(.leftMouseUp, at: centre, clickCount: 2, in: root)
        XCTAssertEqual(root.sidebar.frame.width, SidebarWidth.default, accuracy: 0.5, "Double click resets")

        // Saved: 300, relaunch with the same storage.
        centre = handleCentre(root)
        drag(from: centre, through: [NSPoint(x: centre.x + 48, y: centre.y)], in: root)
        XCTAssertEqual(AereSettings.shared.sidebarWidth, 300, accuracy: 0.5)
        window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        root = browser.rootView
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(AereSettings.shared.sidebarWidth, 300, accuracy: 0.5, "Saved")
        XCTAssertEqual(root.sidebar.frame.width, 300, accuracy: 0.5, "Applied to the new window")
        XCTAssertFalse(NSApp.isActive)
    }

    /// Zen's fold-away: dragging narrower than 60 pt collapses the sidebar (the width is kept), and dragging back
    /// past it in the same drag brings it back and carries on resizing.
    func scenarioDraggingBelowTheThresholdFoldsTheSidebarAwayAndBack() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let root = browser.rootView
        let centre = handleCentre(root)

        // Past the threshold: the width is 252 - 220 = 32 < 60.
        send(.leftMouseDown, at: centre, in: root)
        send(.leftMouseDragged, at: NSPoint(x: centre.x - 100, y: centre.y), in: root)
        XCTAssertEqual(root.sidebar.frame.width, SidebarWidth.minimum, accuracy: 0.5, "152 is below the minimum")
        send(.leftMouseDragged, at: NSPoint(x: centre.x - 220, y: centre.y), in: root)
        XCTAssertTrue(root.isSidebarCollapsed, "Folded away")
        XCTAssertEqual(layoutValue(browser), "left collapsed")
        XCTAssertEqual(root.sidebarWidth, SidebarWidth.default, accuracy: 0.5, "The width is kept as it was")
        XCTAssertEqual(card(root).minX, BrowserRootView.outerEdge, accuracy: 0.5)
        // Back out past the threshold (width 252 - 100 = 152 → clamped to the minimum): it docks again.
        send(.leftMouseDragged, at: NSPoint(x: centre.x - 100, y: centre.y), in: root)
        XCTAssertFalse(root.isSidebarCollapsed, "Brought back by the same drag")
        XCTAssertEqual(root.sidebar.frame.width, 196, accuracy: 0.5)
        send(.leftMouseDragged, at: NSPoint(x: centre.x + 30, y: centre.y), in: root)
        XCTAssertEqual(root.sidebar.frame.width, 282, accuracy: 0.5, "And carries on resizing")
        send(.leftMouseUp, at: NSPoint(x: centre.x + 30, y: centre.y), in: root)
        XCTAssertEqual(AereSettings.shared.sidebarWidth, 282, accuracy: 0.5)

        // A drag that ends folded away keeps it collapsed with the old width saved.
        let again = handleCentre(root)
        drag(from: again, through: [NSPoint(x: again.x - 150, y: again.y), NSPoint(x: again.x - 250, y: again.y)], in: root)
        XCTAssertTrue(root.isSidebarCollapsed)
        XCTAssertEqual(AereSettings.shared.sidebarWidth, 282, accuracy: 0.5)
        XCTAssertTrue(root.resizeHandle.isHidden, "No handle on the hidden sidebar")
        pressCommandS(in: window)
        XCTAssertEqual(root.sidebar.frame.width, 282, accuracy: 0.5, "Docked again at the saved width")
    }

    /// The window limits what the sidebar may take (the page keeps 300 pt) without forgetting the saved width; and a
    /// width set elsewhere (another window, the setting) is applied to this one at once.
    func scenarioSmallWindowLimitsTheWidthAndOtherWindowsFollowTheSetting() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let root = browser.rootView

        AereSettings.shared.setSidebarWidth(420)
        XCTAssertEqual(root.sidebar.frame.width, 420, accuracy: 0.5, "A change of the setting reaches the window")
        XCTAssertEqual(root.container.frame.minX, bezel + 420, accuracy: 0.5)

        window.setContentSize(NSSize(width: 640, height: 560))
        window.layoutIfNeeded()
        root.layoutSubtreeIfNeeded()
        let limit = 640 - 2 * bezel - 6 - SidebarWidth.minimumPageWidth
        XCTAssertEqual(root.sidebar.frame.width, limit, accuracy: 0.5, "Limited by the small window")
        XCTAssertGreaterThanOrEqual(root.container.frame.width, SidebarWidth.minimumPageWidth - 1)
        XCTAssertEqual(AereSettings.shared.sidebarWidth, 420, accuracy: 0.5, "The saved width is not overwritten")
        window.setContentSize(NSSize(width: 1100, height: 720))
        window.layoutIfNeeded()
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(root.sidebar.frame.width, 420, accuracy: 0.5, "Back to the saved width in a big window")

        // Out-of-range or damaged stored values fall back.
        XCTAssertEqual(SidebarWidth.clamp(10), SidebarWidth.minimum)
        XCTAssertEqual(SidebarWidth.clamp(9000), SidebarWidth.maximum)
        XCTAssertEqual(SidebarWidth.clamp(.nan), SidebarWidth.default)
        XCTAssertEqual(SidebarWidth.clamp(.infinity), SidebarWidth.default)
        AereSettings.shared.setSidebarWidth(1)
        XCTAssertEqual(AereSettings.shared.sidebarWidth, SidebarWidth.minimum)
        AereSettings.shared.setSidebarWidth(SidebarWidth.default)
        XCTAssertEqual(root.sidebar.frame.width, SidebarWidth.default, accuracy: 0.5)
    }

    /// The sidebar's contents (header buttons, address pill, favorites, list, media, footer, Space dots) fit and
    /// don't overlap at the minimum and the maximum width, docked and floating.
    func scenarioSidebarContentsLayOutAtTheMinimumAndMaximumWidth() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let first = try await openTabAndWait(fixtureURL("/page-a"))
        _ = try await openTabAndWait(fixtureURL("/page-b"))
        try chooseMenuItem("aere.menu.pin", for: .item(first.id), in: browser)
        let workspace = try workspace
        for name in ["Work", "Home", "Play", "Read", "Shop"] {
            _ = try? workspace.createSpace(name: name, theme: .blue, profileID: browser.currentSpace.profileID)
        }
        let root = browser.rootView
        try await Task.sleep(for: .milliseconds(120))

        let spaceSwitcher = try XCTUnwrap(driver.findView(identifier: "aere.spaceSwitcher", in: window))
        func check(_ label: String, width: CGFloat) {
            AereSettings.shared.setSidebarWidth(width)
            root.layoutSubtreeIfNeeded()
            let sidebar = root.sidebar
            XCTAssertEqual(sidebar.frame.width, width, accuracy: 0.5, label)
            for sub in sidebar.subviews where !sub.isHidden && sub.identifier?.rawValue != "aere.sidebarDropIndicator" {
                XCTAssertGreaterThanOrEqual(sub.frame.minX, -0.5, "\(label): \(sub.identifier?.rawValue ?? "\(type(of: sub))") left")
                XCTAssertLessThanOrEqual(sub.frame.maxX, sidebar.bounds.width + 0.5, "\(label): \(sub.identifier?.rawValue ?? "\(type(of: sub))") right")
            }
            // The header's buttons sit side by side inside the header.
            let header = root.header
            let buttons = [header.sidebarToggle, header.backButton, header.forwardButton, header.reloadStopButton]
            for pair in zip(buttons, buttons.dropFirst()) {
                XCTAssertLessThanOrEqual(pair.0.frame.maxX, pair.1.frame.minX + 0.5, "\(label): header buttons overlap")
            }
            XCTAssertLessThanOrEqual(header.trafficLights.frame.maxX, header.sidebarToggle.frame.minX + 0.5, "\(label): lights vs toggle")
            for button in buttons { XCTAssertLessThanOrEqual(button.frame.maxX, header.bounds.width + 0.5, label) }
            // (2026-12-13) The footer is one row: Agent, Space dots, Downloads' place and "+", without overlap.
            XCTAssertLessThanOrEqual(sidebar.agentButton.frame.maxX, spaceSwitcher.frame.minX + 0.5, "\(label): agent vs dots")
            // Many Spaces in a narrow sidebar may use Downloads' place while it is hidden, never the "+".
            if sidebar.downloadsButton.isHidden {
                XCTAssertLessThanOrEqual(spaceSwitcher.frame.maxX, sidebar.newSpaceButton.frame.minX + 0.5, "\(label): dots vs +")
            } else {
                XCTAssertLessThanOrEqual(spaceSwitcher.frame.maxX, sidebar.downloadsButton.frame.minX + 0.5, "\(label): dots vs downloads")
            }
            XCTAssertLessThanOrEqual(sidebar.downloadsButton.frame.maxX, sidebar.newSpaceButton.frame.minX + 0.5, "\(label): downloads vs +")
            XCTAssertEqual(sidebar.agentButton.frame.midY, sidebar.newSpaceButton.frame.midY, accuracy: 0.5, "\(label): one row")
        }
        check("docked minimum", width: SidebarWidth.minimum)
        try await Task.sleep(for: .milliseconds(200))
        check("docked maximum", width: SidebarWidth.maximum)

        // Floating (revealed) uses the same width and the same fit.
        pressCommandS(in: try mainWindow(of: browser))
        movePointer(to: NSPoint(x: 3, y: root.bounds.midY), in: browser)
        XCTAssertTrue(root.isSidebarRevealed)
        check("floating maximum", width: SidebarWidth.maximum)
        XCTAssertEqual(root.floatingSidebarFrame.width, SidebarWidth.maximum, accuracy: 0.5)
        check("floating minimum", width: SidebarWidth.minimum)
    }

    /// A right-hand sidebar mirrors it all: the handle is on the sidebar's left edge, dragging left widens it, the
    /// card stays clear of it, and the collapsed layout reveals at the right edge with the same width.
    func scenarioSidebarOnTheRightResizesAndCollapsesMirrored() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        _ = try await openTabAndWait(fixtureURL("/page-b"))
        let root = browser.rootView
        AereSettings.shared.setSidebarOnRight(true)
        XCTAssertEqual(layoutValue(browser), "right")
        let handle = try handle(in: window)
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(handle.frame.midX, root.sidebar.frame.minX, accuracy: 0.5, "On the sidebar's inner (left) edge")

        let centre = handleCentre(root)
        drag(from: centre, through: [NSPoint(x: centre.x - 40, y: centre.y), NSPoint(x: centre.x - 90, y: centre.y)], in: root)
        XCTAssertEqual(root.sidebar.frame.width, SidebarWidth.default + 90, accuracy: 0.5, "Dragging left widens it")
        XCTAssertEqual(root.sidebar.frame.maxX, root.bounds.width - bezel, accuracy: 0.5)
        XCTAssertLessThanOrEqual(root.container.frame.maxX, root.sidebar.frame.minX + 0.5)
        XCTAssertEqual(AereSettings.shared.sidebarWidth, SidebarWidth.default + 90, accuracy: 0.5)
        try await Task.sleep(for: .milliseconds(120))
        await saveComposedSnapshot(window: window, "B-after-right-sidebar-resized")

        // Dragging right narrows it, down to the minimum.
        let again = handleCentre(root)
        drag(from: again, through: [NSPoint(x: again.x + 200, y: again.y)], in: root)
        XCTAssertEqual(root.sidebar.frame.width, SidebarWidth.minimum, accuracy: 0.5)

        // Collapsed on the right: the edge ring is even, the right edge reveals, the left does nothing.
        AereSettings.shared.setSidebarWidth(340)
        pressCommandS(in: window)
        XCTAssertEqual(layoutValue(browser), "right collapsed")
        let rect = card(root)
        XCTAssertEqual(rect.minX, BrowserRootView.outerEdge, accuracy: 0.5)
        XCTAssertEqual(root.bounds.width - rect.maxX, BrowserRootView.outerEdge, accuracy: 0.5)
        movePointer(to: NSPoint(x: 3, y: root.bounds.midY), in: browser)
        XCTAssertFalse(root.isSidebarRevealed, "The left edge does nothing")
        movePointer(to: NSPoint(x: root.bounds.width - 3, y: root.bounds.midY), in: browser)
        XCTAssertEqual(layoutValue(browser), "right collapsed revealed")
        XCTAssertEqual(root.sidebar.frame.width, 340, accuracy: 0.5, "The floating sidebar uses the saved width")
        XCTAssertGreaterThan(root.sidebar.frame.minX, root.bounds.midX)
        XCTAssertEqual(root.resizeHandle.frame.midX, root.sidebar.frame.minX, accuracy: 0.5)
        try await Task.sleep(for: .milliseconds(120))
        await saveComposedSnapshot(window: window, "B-after-right-collapsed-revealed")

        // Resizing the revealed floating sidebar keeps it up and saves.
        let floatCentre = handleCentre(root)
        drag(from: floatCentre, through: [NSPoint(x: floatCentre.x - 30, y: floatCentre.y)], in: root)
        XCTAssertEqual(root.sidebar.frame.width, 370, accuracy: 0.5)
        XCTAssertEqual(AereSettings.shared.sidebarWidth, 370, accuracy: 0.5)
        XCTAssertTrue(root.isSidebarRevealed, "A resize keeps the floating sidebar in")
        XCTAssertFalse(NSApp.isActive)
    }
    // MARK: Helpers

    var bezel: CGFloat { BrowserRootView.bezelThickness }

    /// One mouse event of a drag at `point` (root coordinates), through the window.
    func send(_ type: NSEvent.EventType, at point: NSPoint, clickCount: Int = 1, in root: BrowserRootView) {
        guard let window = root.window else { return }
        window.layoutIfNeeded()
        let location = root.convert(point, to: nil)
        if let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                          timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                          clickCount: clickCount, pressure: type == .leftMouseUp ? 0 : 1) {
            window.sendEvent(event)
        }
    }

    /// A drag from `start` through each of `points`, then the release at the last (root coordinates).
    func drag(from start: NSPoint, through points: [NSPoint], release: Bool = true, in root: BrowserRootView) {
        send(.leftMouseDown, at: start, in: root)
        for point in points { send(.leftMouseDragged, at: point, in: root) }
        if release, let last = points.last ?? Optional(start) { send(.leftMouseUp, at: last, in: root) }
    }

    func handle(in window: NSWindow) throws -> SidebarResizeHandle {
        try XCTUnwrap(driver.findView(identifier: "aere.sidebarResizeHandle", in: window) as? SidebarResizeHandle)
    }

    func handleCentre(_ root: BrowserRootView) -> NSPoint {
        root.layoutSubtreeIfNeeded()
        let frame = root.resizeHandle.frame
        return NSPoint(x: frame.midX, y: frame.midY)
    }

    /// The page card's frame (without its shadow) in root coordinates.
    func card(_ root: BrowserRootView) -> NSRect {
        root.layoutSubtreeIfNeeded()
        return root.container.convert(root.container.cardRect, to: root)
    }

    func isVisible(_ view: NSView) -> Bool { !view.isHiddenOrHasHiddenAncestor }

    func pressCommandS(in window: NSWindow) {
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "s", modifierFlags: .command, keyCode: 1, in: window))
    }
}

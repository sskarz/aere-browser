@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18b, stream monitor-view) The floating agent monitor as a person meets it: a live, view-only lens of the agent's
/// tab, caption, name and colour ring, the agent's cursor, Take over / Pause / Stop / Expand by real clicks,
/// thumbnails, fold to pill, the Settings switch, and nothing at all while no task runs. Fixtures:
/// `Harness/AgentMonitorFixtures.swift`. Snapshots: `agent-monitor-*.png` in the slot's snapshot folder.
extension AgentMonitorE2ETests {
    // MARK: Lens

    func testMonitorViewShowsTheLivePageAndGivesItBackUnchanged() async throws {
        _ = monitorViewRig()
        let (session, tab) = try await monitorViewSession("Claude Code")
        let webView = try XCTUnwrap(tab.webView)
        let pane = try XCTUnwrap(webView.superview as? TabPaneView, "the agent tab is shown in the agent window's pane")
        let agentWindow = try XCTUnwrap(webView.window)
        let sizeBefore = webView.frame.size
        let tokenBefore = try await loadToken(of: tab)
        XCTAssertNotNil(tokenBefore)
        XCTAssertNil(monitor.panel, "no monitor before an entry exists")

        monitorViewFeed(session, tab: tab, caption: "Clicking “Sign in”")
        let panel = try await monitorViewPanel()
        let lens = try XCTUnwrap(monitor.lensView)
        _ = await waitUntil { webView.superview === lens }
        XCTAssertTrue(webView.superview === lens, "the live web view is in the monitor's lens")
        XCTAssertEqual(monitor.status, .live)
        XCTAssertEqual(webView.frame.size, sizeBefore, "the web view keeps the frame size it had in its pane")
        XCTAssertEqual(webView.frame.origin, .zero)
        XCTAssertEqual(lens.bounds.size, sizeBefore, "the lens's bounds are the whole page (scaled, not cropped)")
        XCTAssertLessThan(lens.frame.width, sizeBefore.width, "the page is shown smaller")
        XCTAssertEqual(lens.frame.width / lens.frame.height, sizeBefore.width / sizeBefore.height, accuracy: 0.02,
                       "aspect-fit")

        // Never key, never main, never activates Aere.
        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertFalse(panel.isKeyWindow)
        XCTAssertFalse(panel.isMainWindow)
        XCTAssertFalse(NSApp.isActive)
        XCTAssertEqual(panel.animationBehavior, .none)

        // Name, caption, ring.
        let name = try XCTUnwrap(driver.findView(identifier: "aere.agentMonitor.name", in: panel) as? NSTextField)
        XCTAssertEqual(name.stringValue, "Claude Code")
        let caption = try XCTUnwrap(driver.findView(identifier: "aere.agentMonitor.caption", in: panel) as? NSTextField)
        XCTAssertEqual(caption.stringValue, "Clicking “Sign in”")
        XCTAssertEqual(caption.maximumNumberOfLines, 1)
        let ring = try XCTUnwrap(driver.findView(identifier: "aere.agentMonitor.ring", in: panel))
        XCTAssertEqual(ring.accessibilityValue() as? String, session.colorHex)

        // Pixels: the lens shows the page (red left, blue right) and the ring is in the session's colour.
        let (bitmap, root) = try await monitorViewComposedBitmap(panel)
        let left = monitorViewPixel(bitmap, root, at: NSPoint(x: sizeBefore.width * 0.25, y: sizeBefore.height / 2), from: lens)
        let right = monitorViewPixel(bitmap, root, at: NSPoint(x: sizeBefore.width * 0.75, y: sizeBefore.height / 2), from: lens)
        XCTAssertTrue(AgentMonitorFixtures.isClose(left, to: AgentMonitorFixtures.red), "left of the lens is the page's red: \(String(describing: left))")
        XCTAssertTrue(AgentMonitorFixtures.isClose(right, to: AgentMonitorFixtures.blue), "right of the lens is the page's blue: \(String(describing: right))")
        let ringColor = AgentMarking.color(session.colorHex)
        var ringSeen = false
        for x in stride(from: 0, through: 7, by: 1) {
            for dy in stride(from: -6, through: 6, by: 3) {
                let pixel = monitorViewPixel(bitmap, root, at: NSPoint(x: CGFloat(x), y: ring.bounds.midY + CGFloat(dy)), from: ring)
                if AgentMonitorFixtures.isClose(pixel, to: ringColor, tolerance: 0.15) { ringSeen = true }
            }
        }
        XCTAssertTrue(ringSeen, "the ring around the lens is drawn in the session's colour")
        await monitorViewSnapshot(panel, "live")

        // A new caption is shown in one line.
        AgentMonitorCenter.shared.update(session.id) { $0.caption = "Typing into “Search” on a very long page title that never fits in one line" }
        _ = await waitUntil { caption.stringValue.hasPrefix("Typing into") }
        XCTAssertTrue(caption.stringValue.hasPrefix("Typing into"))
        XCTAssertEqual(caption.lineBreakMode, .byTruncatingTail)

        // The task ends: the monitor goes and the web view is back in its pane, same size, same page (no reload).
        AgentMonitorCenter.shared.remove(session.id)
        _ = await waitUntil { self.monitor.panel == nil }
        XCTAssertNil(monitor.panel)
        XCTAssertFalse(panel.isVisible)
        _ = await waitUntil { webView.superview === pane }
        XCTAssertTrue(webView.superview === pane, "the web view went back to its pane")
        XCTAssertTrue(webView.window === agentWindow)
        XCTAssertEqual(webView.frame.size, sizeBefore)
        XCTAssertEqual(webView.autoresizingMask, [.width, .height])
        let tokenAfter = try await loadToken(of: tab)
        XCTAssertEqual(tokenAfter, tokenBefore, "never reloaded")
    }

    func testMonitorViewClicksScrollsAndKeysOverTheLensNeverReachThePage() async throws {
        _ = monitorViewRig()
        let (session, tab) = try await monitorViewSession()
        monitorViewFeed(session, tab: tab)
        let panel = try await monitorViewPanel()
        let viewport = try monitorViewButton("aere.agentMonitor.viewport", in: panel)
        let webView = try XCTUnwrap(tab.webView)
        _ = await waitUntil { webView.superview === self.monitor.lensView }
        await monitorViewWaitForPresses(panel)

        // A real right click, a scroll and a key over the page area.
        let center = viewport.convert(NSPoint(x: viewport.bounds.midX, y: viewport.bounds.midY), to: nil)
        let uptime = ProcessInfo.processInfo.systemUptime
        for type in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
            if let event = NSEvent.mouseEvent(with: type, location: center, modifierFlags: [], timestamp: uptime,
                                              windowNumber: panel.windowNumber, context: nil, eventNumber: 2,
                                              clickCount: 1, pressure: 1) {
                panel.sendEvent(event)
            }
        }
        if let cgScroll = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -40, wheel2: 0,
                                  wheel3: 0) {
            cgScroll.location = panel.convertPoint(toScreen: center)
            if let scroll = NSEvent(cgEvent: cgScroll) { panel.sendEvent(scroll) }
        }
        if let key = NSEvent.keyEvent(with: .keyDown, location: center, modifierFlags: [], timestamp: uptime,
                                      windowNumber: panel.windowNumber, context: nil, characters: "a",
                                      charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0) {
            panel.sendEvent(key)
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        let counters = try await monitorViewCounters(tab)
        XCTAssertEqual(counters["down"], 0, "no press reached the page: \(counters)")
        XCTAssertEqual(counters["up"], 0)
        XCTAssertEqual(counters["click"], 0)
        XCTAssertEqual(counters["wheel"], 0)
        XCTAssertEqual(counters["key"], 0)
        XCTAssertGreaterThanOrEqual(panel.swallowedPageEvents, 3, "the panel swallowed them")
        XCTAssertEqual(tab.state.agentControl?.isPaused, false, "a click on the monitor doesn't take over")
        XCTAssertTrue(webView.superview === monitor.lensView)

        // A left click on the page opens the agent's tab; the page itself gets nothing of it.
        var opened: [AgentMonitorExpandRequest] = []
        AgentMonitorController.expandHandler = { opened.append($0) }
        monitorViewClick(viewport, in: panel)
        XCTAssertEqual(opened, [AgentMonitorExpandRequest(sessionID: session.id, tabID: tab.id, fromTakeOver: false)])
        try await Task.sleep(nanoseconds: 300_000_000)
        let opening = try await monitorViewCounters(tab)
        XCTAssertEqual(opening["down"], 0, "the press that opens the tab stays with the card: \(opening)")
        XCTAssertEqual(opening["click"], 0)
        XCTAssertEqual(tab.state.agentControl?.isPaused, false)

        // Control: a press delivered to the web view itself does reach the page (the counters work).
        let inWindow = webView.convert(NSPoint(x: webView.bounds.midX, y: webView.bounds.midY), to: nil)
        driver.clickDirectly(webView, at: inWindow)
        _ = await waitUntilAsync(timeout: 3) { ((try? await self.monitorViewCounters(tab))?["down"] ?? 0) > 0 }
        let after = try await monitorViewCounters(tab)
        XCTAssertGreaterThan(after["down"] ?? 0, 0, "the page counts presses that do reach it")
    }

    func testMonitorViewDrawsTheAgentCursorAtTheMappedPoint() async throws {
        _ = monitorViewRig()
        let (session, tab) = try await monitorViewSession()
        monitorViewFeed(session, tab: tab)
        let panel = try await monitorViewPanel()
        let webView = try XCTUnwrap(tab.webView)
        _ = await waitUntil { webView.superview === self.monitor.lensView }
        let lens = try XCTUnwrap(monitor.lensView)
        let size = webView.frame.size

        let point = CGPoint(x: size.width * 0.75, y: size.height * 0.4)
        AgentMonitorCenter.shared.cursor(at: point, tabID: tab.id)
        let cursor = try XCTUnwrap(monitor.visibleCursor, "the cursor appears")
        XCTAssertEqual(cursor.identifier?.rawValue, "aere.agentMonitor.cursor")
        let scale = lens.frame.width / size.width
        let expected = CGPoint(x: lens.frame.minX + point.x * scale, y: lens.frame.minY + point.y * scale)
        XCTAssertEqual(cursor.tip.x, expected.x, accuracy: 0.5)
        XCTAssertEqual(cursor.tip.y, expected.y, accuracy: 0.5)
        // Mapped through the lens: the same page point converted by AppKit lands there too.
        let viaAppKit = webView.convert(point, to: lens.superview)
        XCTAssertEqual(viaAppKit.x, expected.x, accuracy: 1)
        XCTAssertEqual(viaAppKit.y, expected.y, accuracy: 1)
        XCTAssertTrue(cursor.superview === lens.superview, "drawn over the lens")
        await monitorViewSnapshot(panel, "cursor")

        // Another tab's cursor isn't drawn; the cursor goes after its lifetime.
        let other = monitor.visibleCursor?.tip
        AgentMonitorCenter.shared.cursor(at: .zero, tabID: UUID())
        XCTAssertEqual(monitor.visibleCursor?.tip, other)
        _ = await waitUntil(timeout: AgentMarking.cursorLifetime + 2) { self.monitor.visibleCursor == nil }
        XCTAssertNil(monitor.visibleCursor, "gone after AgentMarking.cursorLifetime")
    }

    // MARK: Buttons

    func testMonitorViewTakeOverPausesAndBringsTheTabInFront() async throws {
        _ = monitorViewRig()
        var expanded: [UUID] = []
        AgentMonitorController.expandHandler = { expanded.append($0.tabID) }
        let (session, tab) = try await monitorViewSession()
        let webView = try XCTUnwrap(tab.webView)
        let pane = try XCTUnwrap(webView.superview as? TabPaneView)
        let tokenBefore = try await loadToken(of: tab)
        monitorViewFeed(session, tab: tab)
        let panel = try await monitorViewPanel()
        _ = await waitUntil { webView.superview === self.monitor.lensView }
        let takeOver = try monitorViewButton("aere.agentMonitor.takeOver", in: panel)

        // A press in the first 0.5 s is ignored (clickjacking guard).
        XCTAssertFalse(panel.acceptsPresses)
        monitorViewClick(takeOver, in: panel)
        XCTAssertEqual(panel.ignoredPresses, 1)
        XCTAssertEqual(tab.state.agentControl?.isPaused, false, "the early press did nothing")
        XCTAssertTrue(expanded.isEmpty)

        await monitorViewWaitForPresses(panel)
        monitorViewClick(takeOver, in: panel)
        _ = await waitUntil { tab.state.agentControl?.isPaused == true }
        XCTAssertEqual(tab.state.agentControl?.isPaused, true, "Take over pauses the agent")
        XCTAssertEqual(expanded, [tab.id], "and asks to bring the agent's tab in front")
        XCTAssertEqual(monitor.expandRequests, [tab.id])
        _ = await waitUntil { webView.superview === pane }
        XCTAssertTrue(webView.superview === pane, "the web view is back in its window for the user")
        XCTAssertEqual(monitor.status, .shownInWindow)
        // (2026-12-12, owner) The person looks at the agent's page: no picture-in-picture over it.
        XCTAssertTrue(monitor.isHiddenWhileViewed)
        XCTAssertFalse(panel.isVisible, "the monitor hides while its page is in front of the person")
        AgentMonitorCenter.shared.update(session.id) { $0.isPaused = true }
        XCTAssertFalse(panel.isVisible, "and stays hidden while the agent's state changes")

        // The user leaves the window: the monitor comes back and the lens takes the page again, unchanged.
        monitor.endExpansionForTests()
        _ = await waitUntil { webView.superview === self.monitor.lensView }
        XCTAssertTrue(webView.superview === monitor.lensView)
        XCTAssertFalse(monitor.isHiddenWhileViewed)
        XCTAssertTrue(panel.isVisible, "the monitor is back")
        XCTAssertFalse(panel.card.resumeButton.isHidden)
        XCTAssertEqual(panel.card.resumeButton.title, "Give back", "the person has the tab")
        let face = try XCTUnwrap(driver.findView(identifier: "aere.agentMonitor.face", in: panel) as? NSTextField)
        XCTAssertTrue(face.isHidden)
        let tokenAfter = try await loadToken(of: tab)
        XCTAssertEqual(tokenAfter, tokenBefore)
    }

    func testMonitorViewPauseResumeExpandAndStop() async throws {
        _ = monitorViewRig()
        var expanded: [UUID] = []
        AgentMonitorController.expandHandler = { expanded.append($0.tabID) }
        let (session, tab) = try await monitorViewSession()
        let webView = try XCTUnwrap(tab.webView)
        let pane = try XCTUnwrap(webView.superview as? TabPaneView)
        monitorViewFeed(session, tab: tab)
        let panel = try await monitorViewPanel()
        _ = await waitUntil { webView.superview === self.monitor.lensView }
        await monitorViewWaitForPresses(panel)
        let pause = try XCTUnwrap(driver.findView(identifier: "aere.agentMonitor.pause", in: panel) as? NSButton)
        let card = panel.card
        XCTAssertEqual(pause.accessibilityLabel(), "Pause the agent")

        // Pause: the agent waits, nothing comes in front, the lens keeps (or takes back) the page.
        monitorViewClick(pause, in: panel)
        _ = await waitUntil { tab.state.agentControl?.isPaused == true }
        XCTAssertEqual(tab.state.agentControl?.isPaused, true)
        XCTAssertTrue(expanded.isEmpty, "Pause doesn't bring the tab in front")
        AgentMonitorCenter.shared.update(session.id) { $0.isPaused = true }
        _ = await waitUntil { !card.resumeButton.isHidden && webView.superview === self.monitor.lensView }
        XCTAssertEqual(card.resumeButton.title, "Resume")
        XCTAssertTrue(pause.isHidden)
        XCTAssertEqual(card.captionLabel.stringValue, "Paused")
        card.setPointing(false)
        XCTAssertTrue(card.dock.isShown, "Resume stays there without the pointer")
        XCTAssertTrue(webView.superview === monitor.lensView, "the page stays in the monitor while paused")
        await monitorViewSnapshot(panel, "paused")

        // Resume (the buttons changed: the press guard ran again).
        await monitorViewWaitForPresses(panel)
        monitorViewClick(card.resumeButton, in: panel)
        _ = await waitUntil { tab.state.agentControl?.isPaused == false }
        XCTAssertEqual(tab.state.agentControl?.isPaused, false, "Resume gives control back")
        AgentMonitorCenter.shared.update(session.id) { $0.isPaused = false }
        _ = await waitUntil { !pause.isHidden }
        XCTAssertFalse(pause.isHidden)
        XCTAssertTrue(card.resumeButton.isHidden)
        card.setPointing(false)
        XCTAssertFalse(card.dock.isShown, "while the agent works the buttons come with the pointer")
        await monitorViewWaitForPresses(panel)

        // Expand: the tab comes in front, the agent keeps working.
        card.setPointing(false)
        let expand = try monitorViewButton("aere.agentMonitor.expand", in: panel)
        _ = await waitUntil { webView.superview === self.monitor.lensView }
        monitorViewClick(expand, in: panel)
        XCTAssertEqual(expanded, [tab.id])
        XCTAssertEqual(tab.state.agentControl?.isPaused, false, "Expand doesn't pause")
        _ = await waitUntil { webView.superview === pane }
        XCTAssertTrue(webView.superview === pane)
        monitor.endExpansionForTests()

        // Stop: the task ends, every tab of the session waits.
        let taskBefore = session.taskID
        let stop = try monitorViewButton("aere.agentMonitor.stop", in: panel)
        _ = await waitUntil { webView.superview === self.monitor.lensView }
        // The monitor came back after the expansion: its press guard runs again.
        await monitorViewWaitForPresses(panel)
        monitorViewClick(stop, in: panel)
        _ = await waitUntil { tab.state.agentControl?.isPaused == true }
        XCTAssertEqual(tab.state.agentControl?.isPaused, true, "Stop pauses every tab of the session")
        XCTAssertNotEqual(session.taskID, taskBefore, "Stop ends the task")
        // (#1634) Since attention met the monitor, Stop also removes the task's entry at once: the monitor goes (no tick)
        // and the page is back in its pane, unchanged.
        _ = await waitUntil { self.monitor.panel == nil }
        XCTAssertNil(AgentMonitorCenter.shared.entry(for: session.id), "Stop removes the entry")
        XCTAssertNil(monitor.panel)
        _ = await waitUntil { webView.superview === pane }
        XCTAssertTrue(webView.superview === pane, "the page is back in its pane")
    }

    // MARK: Several sessions

    func testMonitorViewThumbnailsSwitchBetweenSessions() async throws {
        _ = monitorViewRig()
        let (first, firstTab) = try await monitorViewSession("Claude Code")
        let (second, secondTab) = try await monitorViewSession("Codex")
        let firstWeb = try XCTUnwrap(firstTab.webView)
        let secondWeb = try XCTUnwrap(secondTab.webView)
        let firstSize = firstWeb.frame.size
        monitorViewFeed(first, tab: firstTab, caption: "First step", startedAt: Date(timeIntervalSinceNow: -60))
        monitorViewFeed(second, tab: secondTab, caption: "Second step", startedAt: Date())
        let panel = try await monitorViewPanel()
        _ = await waitUntil { self.monitor.shownSessionID == second.id && secondWeb.superview === self.monitor.lensView }
        XCTAssertEqual(monitor.shownSessionID, second.id, "the newest session is shown first")
        let thumb0 = try XCTUnwrap(driver.findView(identifier: "aere.agentMonitor.thumbnail.0", in: panel))
        let thumb1 = try XCTUnwrap(driver.findView(identifier: "aere.agentMonitor.thumbnail.1", in: panel))
        XCTAssertNil(driver.findView(identifier: "aere.agentMonitor.thumbnail.2", in: panel))
        XCTAssertEqual(thumb0.accessibilityLabel(), "Claude Code", "thumbnails in start order")
        XCTAssertEqual(thumb1.accessibilityLabel(), "Codex")
        XCTAssertEqual(thumb1.accessibilityValue() as? String, "selected")
        _ = await waitUntil(timeout: 5) { self.monitor.thumbnailSnapshotCount >= 1 }
        XCTAssertGreaterThanOrEqual(monitor.thumbnailSnapshotCount, 1, "thumbnails get a still of their page")
        await monitorViewSnapshot(panel, "thumbnails")

        await monitorViewWaitForPresses(panel)
        monitorViewClick(thumb0, in: panel)
        _ = await waitUntil { self.monitor.shownSessionID == first.id && firstWeb.superview === self.monitor.lensView }
        XCTAssertEqual(monitor.shownSessionID, first.id)
        XCTAssertTrue(firstWeb.superview === monitor.lensView, "the lens switched to the first session's tab")
        XCTAssertFalse(secondWeb.superview === monitor.lensView, "the previous web view was given back first")
        XCTAssertEqual(firstWeb.frame.size, firstSize)
        let name = try XCTUnwrap(driver.findView(identifier: "aere.agentMonitor.name", in: panel) as? NSTextField)
        XCTAssertEqual(name.stringValue, "Claude Code")
        XCTAssertEqual(thumb0.accessibilityValue() as? String, "selected")
        XCTAssertFalse(panel.acceptsPresses, "switching re-arms the press guard")

        // One session left: no strip.
        AgentMonitorCenter.shared.remove(second.id)
        _ = await waitUntil { self.driver.findView(identifier: "aere.agentMonitor.thumbnail.0", in: panel) == nil }
        XCTAssertNil(driver.findView(identifier: "aere.agentMonitor.thumbnail.0", in: panel))
        XCTAssertFalse(monitor.hasPendingThumbnailWork)
    }

    // MARK: Fold, setting, zero cost, never a user's window

    func testMonitorViewFoldsToAPillThatStaysWhileTheTaskRuns() async throws {
        _ = monitorViewRig()
        let (session, tab) = try await monitorViewSession()
        let webView = try XCTUnwrap(tab.webView)
        let pane = try XCTUnwrap(webView.superview as? TabPaneView)
        monitorViewFeed(session, tab: tab, caption: "Reading github.com")
        let panel = try await monitorViewPanel()
        _ = await waitUntil { webView.superview === self.monitor.lensView }
        let fullFrame = panel.frame
        await monitorViewWaitForPresses(panel)

        monitorViewClick(try monitorViewButton("aere.agentMonitor.fold", in: panel), in: panel)
        _ = await waitUntil { self.monitor.isFolded }
        XCTAssertTrue(monitor.isFolded)
        let pill = try XCTUnwrap(driver.findView(identifier: "aere.agentMonitor.pill", in: panel))
        XCTAssertFalse(pill.isHidden)
        XCTAssertTrue(panel.card.isHidden)
        XCTAssertLessThan(panel.frame.height, fullFrame.height, "the pill is small")
        XCTAssertEqual(panel.frame.maxX, fullFrame.maxX, accuracy: 0.5, "bottom-right corner kept")
        XCTAssertEqual(panel.frame.minY, fullFrame.minY, accuracy: 0.5)
        XCTAssertTrue((pill.accessibilityValue() as? String)?.contains("Reading github.com") == true)
        _ = await waitUntil { webView.superview === pane }
        XCTAssertTrue(webView.superview === pane, "folded: the page goes back to its pane")
        XCTAssertTrue(panel.isVisible, "the pill never disappears while a task runs")
        await monitorViewSnapshot(panel, "pill")

        // Captions keep coming: still the pill.
        AgentMonitorCenter.shared.update(session.id) { $0.caption = "Clicking “Merge”" }
        XCTAssertTrue(monitor.isFolded)
        XCTAssertNotNil(monitor.panel)

        await monitorViewWaitForPresses(panel)
        monitorViewClick(pill, in: panel)
        _ = await waitUntil { !self.monitor.isFolded && webView.superview === self.monitor.lensView }
        XCTAssertFalse(monitor.isFolded)
        XCTAssertFalse(panel.card.isHidden)
        XCTAssertTrue(webView.superview === monitor.lensView, "unfolded: live again")
    }

    func testMonitorViewSettingsSwitchHidesAndRestores() async throws {
        _ = monitorViewRig()
        XCTAssertTrue(AereSettings.shared.agentsShowMonitor, "on by default")
        // The switch on Settings ▸ Agents.
        let page = AgentsSettingsPageView(frame: NSRect(x: 0, y: 0, width: AereSettingsTabsView.pageWidth, height: 900))
        page.layoutSubtreeIfNeeded()
        let toggle = try XCTUnwrap(page.monitor.toggle)
        XCTAssertEqual(toggle.identifier?.rawValue, "aere.settings.agents.showMonitor")
        XCTAssertTrue(toggle.isOn)

        let (session, tab) = try await monitorViewSession()
        let webView = try XCTUnwrap(tab.webView)
        let pane = try XCTUnwrap(webView.superview as? TabPaneView)
        monitorViewFeed(session, tab: tab)
        _ = try await monitorViewPanel()
        _ = await waitUntil { webView.superview === self.monitor.lensView }

        toggle.performClick(nil)
        XCTAssertFalse(AereSettings.shared.agentsShowMonitor)
        _ = await waitUntil { self.monitor.panel == nil }
        XCTAssertNil(monitor.panel, "switch off: no monitor, not even the pill")
        XCTAssertTrue(webView.superview === pane, "and the page is back in its pane")
        AgentMonitorCenter.shared.update(session.id) { $0.caption = "Still working" }
        XCTAssertNil(monitor.panel, "entries keep coming, still nothing")

        toggle.performClick(nil)
        XCTAssertTrue(AereSettings.shared.agentsShowMonitor)
        let panel = try await monitorViewPanel()
        _ = await waitUntil { webView.superview === self.monitor.lensView }
        XCTAssertTrue(webView.superview === monitor.lensView, "on again while the task runs: it comes back")
        XCTAssertTrue(panel.isVisible)
    }

    func testMonitorViewNothingRunsWithoutEntries() async throws {
        _ = monitorViewRig()
        XCTAssertNil(monitor.panel)
        XCTAssertEqual(monitor.observerCount, 1, "only the center's observer")
        XCTAssertFalse(monitor.hasPendingThumbnailWork)
        XCTAssertFalse(NSApp.windows.contains { $0 is AgentMonitorPanel && $0.isVisible })

        let (session, tab) = try await monitorViewSession()
        monitorViewFeed(session, tab: tab)
        _ = try await monitorViewPanel()
        XCTAssertGreaterThan(monitor.observerCount, 1)
        AgentMonitorCenter.shared.remove(session.id)
        _ = await waitUntil { self.monitor.panel == nil }
        XCTAssertNil(monitor.panel)
        XCTAssertEqual(monitor.observerCount, 1, "back to one observer")
        XCTAssertFalse(monitor.hasPendingThumbnailWork)
        XCTAssertNil(monitor.visibleCursor)
        XCTAssertFalse(NSApp.windows.contains { $0 is AgentMonitorPanel && $0.isVisible })

        // A cursor or a setting change without entries does nothing.
        AgentMonitorCenter.shared.cursor(at: CGPoint(x: 10, y: 10), tabID: tab.id)
        AereSettings.shared.setAgentsShowMonitor(false)
        AereSettings.shared.setAgentsShowMonitor(true)
        XCTAssertNil(monitor.panel)
        XCTAssertEqual(monitor.observerCount, 1)
    }

    func testMonitorViewNeverTakesAWebViewAUsersWindowShows() async throws {
        let rig = monitorViewRig()
        _ = rig
        // A tab the user's own window shows (selected, in a visible non-agent window).
        let tab = try await openTabAndWait(fixtureURL("/agent-monitor/page"))
        let webTab = try XCTUnwrap(tab as? WebKitTab)
        let webView = try XCTUnwrap(webTab.webView)
        let pane = try XCTUnwrap(webView.superview as? TabPaneView)
        let size = webView.frame.size
        let provider = try XCTUnwrap(AgentServices.shared.sessions)
        let handle = try await provider.openSession(for: .test("Signed-in Agent"))
        let session = try XCTUnwrap(handle as? AgentSession)
        monitorViewFeed(session, tab: webTab, caption: "Reading your page")
        let panel = try await monitorViewPanel()
        XCTAssertEqual(monitor.status, .shownInWindow)
        XCTAssertTrue(webView.superview === pane, "a user's window keeps its page")
        XCTAssertEqual(webView.frame.size, size)
        XCTAssertNil(monitor.lentWebView)
        // (2026-12-12, owner) The person is on the agent's page: the monitor stays out of the way.
        XCTAssertTrue(monitor.isHiddenWhileViewed)
        XCTAssertFalse(panel.isVisible, "no picture-in-picture over the page the person is looking at")

        // The person switches to another tab: the agent's page leaves their window, the monitor appears with it live.
        _ = try await openTabAndWait(fixtureURL("/agent-monitor/page?other"))
        _ = await waitUntil { webView.superview === self.monitor.lensView && panel.isVisible }
        XCTAssertFalse(monitor.isHiddenWhileViewed)
        XCTAssertTrue(panel.isVisible, "the monitor comes back once the person looks elsewhere")
        XCTAssertTrue(webView.superview === monitor.lensView, "showing the agent's page live")
        await monitorViewSnapshot(panel, "back-after-leaving-the-page")

        // And back to the agent's tab: the page goes to the window, the monitor hides again.
        try browser.selectTab(id: webTab.id)
        _ = await waitUntil { !panel.isVisible }
        XCTAssertTrue(monitor.isHiddenWhileViewed)
        XCTAssertFalse(panel.isVisible)
        XCTAssertNil(monitor.lentWebView)
    }

    func testMonitorHeaderMarksStayClearOfFoldAndTheName() throws {
        // (2026-12-12, owner: "the animation on the top right is a little broken") The working mark, the done tick and
        // the failed cross used to be drawn on top of Fold.
        let card = AgentMonitorCardView()
        card.layout(aspect: 0.6, thumbnailCount: 0)
        let fold = card.foldButton.frame
        let stop = card.stopButton.frame
        XCTAssertFalse(stop.intersects(fold), "Stop beside Fold: \(stop) \(fold)")
        let widest = AgentMonitorLayout.headerMarkFrame(size: AgentMonitorLayout.headerMarkMaxSize, hasStop: true)
        XCTAssertFalse(card.nameLabel.frame.intersects(widest))
        XCTAssertFalse(card.captionLabel.frame.intersects(widest))
        for size: CGFloat in [20, 22, AgentMonitorLayout.headerMarkMaxSize] {
            let mark = AgentMonitorLayout.headerMarkFrame(size: size, hasStop: true)
            XCTAssertFalse(mark.intersects(stop), "mark \(size) clear of Stop: \(mark) \(stop)")
            XCTAssertFalse(AgentMonitorLayout.headerMarkFrame(size: size, hasStop: false).intersects(fold), "clear of Fold")
            XCTAssertGreaterThanOrEqual(mark.minY, 0)
            XCTAssertLessThanOrEqual(mark.maxY, AgentMonitorLayout.headerHeight + 2, "inside the header")
            XCTAssertEqual(mark.midY, fold.midY, accuracy: 1, "on the header line")
        }
        let pill = AgentMonitorPillView()
        for hasStop in [false, true] {
            pill.setHasStop(hasStop)
            let mark = AgentMonitorLayout.pillMarkFrame(size: AgentMonitorLayout.pillMarkSize, hasStop: hasStop)
            XCTAssertLessThan(pill.label.frame.maxX, mark.minX, "the pill's caption stops before its mark")
            XCTAssertTrue(pill.stopButton.isHidden || mark.maxX < pill.stopButton.frame.minX, "and the mark before Stop")
        }
    }
}

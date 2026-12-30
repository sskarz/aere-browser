@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18b, stream monitor-view, QA) Adversarial tests of the agent monitor: the Expand entry point, the lent web view
/// while its tab / window / session goes away, rapid switching, the pane grabbing the page back, hostile cursor points
/// and text, many sessions, presses mid-flight, zero cost afterwards. Lessons: #1596+.
extension AgentMonitorE2ETests {
    // MARK: Helpers

    /// Real mouse events through the panel's `sendEvent`, one phase at a time.
    private func monitorQAMouse(_ type: NSEvent.EventType, at windowPoint: NSPoint, in panel: AgentMonitorPanel) {
        if let event = NSEvent.mouseEvent(with: type, location: windowPoint, modifierFlags: [],
                                          timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: panel.windowNumber, context: nil, eventNumber: 7, clickCount: 1,
                                          pressure: 1) {
            panel.sendEvent(event)
        }
    }

    private func monitorQACenter(_ view: NSView) -> NSPoint {
        view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    }

    /// The web view is in exactly one place: the lens (when `inLens`) or anywhere but the lens, never hidden, with the
    /// frame size it always had.
    private func monitorQAAssertPlaced(_ web: WKWebView, size: NSSize, inLens: Bool, _ note: String,
                                       file: StaticString = #filePath, line: UInt = #line) {
        let lens = monitor.lensView
        XCTAssertEqual(web.superview === lens && lens != nil, inLens, "\(note): in the lens = \(inLens)", file: file, line: line)
        XCTAssertEqual(web.frame.size, size, "\(note): frame size unchanged", file: file, line: line)
        XCTAssertFalse(web.isHidden, "\(note): not hidden", file: file, line: line)
        if !inLens {
            XCTAssertEqual(web.autoresizingMask, [.width, .height], "\(note): autoresizing restored", file: file, line: line)
        }
    }

    /// Lets the main run loop turn a few times.
    private func monitorQASettle(_ seconds: TimeInterval = 0.3) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    // MARK: Expand entry point (for the Agent pane)

    func testMonitorViewQAExpandEntryPointIsOneReplaceableHook() async throws {
        _ = monitorViewRig()
        var captured: [AgentMonitorExpandRequest] = []
        AgentMonitorController.expandHandler = { captured.append($0) }
        let (session, tab) = try await monitorViewSession()
        let webView = try XCTUnwrap(tab.webView)
        let pane = try XCTUnwrap(webView.superview as? TabPaneView)
        monitorViewFeed(session, tab: tab)
        let panel = try await monitorViewPanel()
        _ = await waitUntil { webView.superview === self.monitor.lensView }
        await monitorViewWaitForPresses(panel)

        // Expand by a real click: one request, from Expand, the page is back in its pane before the hook runs.
        monitorViewClick(try monitorViewButton("aere.agentMonitor.expand", in: panel), in: panel)
        XCTAssertEqual(captured, [AgentMonitorExpandRequest(sessionID: session.id, tabID: tab.id, fromTakeOver: false)])
        XCTAssertEqual(tab.state.agentControl?.isPaused, false, "Expand doesn't pause")
        _ = await waitUntil { webView.superview === pane }
        XCTAssertTrue(webView.superview === pane)

        // Take over by a real click: the agent is paused first, then the same hook runs with fromTakeOver.
        monitor.endExpansionForTests()
        _ = await waitUntil { webView.superview === self.monitor.lensView }
        await monitorViewWaitForPresses(panel)
        monitorViewClick(try monitorViewButton("aere.agentMonitor.takeOver", in: panel), in: panel)
        XCTAssertEqual(captured.count, 2)
        XCTAssertEqual(captured.last, AgentMonitorExpandRequest(sessionID: session.id, tabID: tab.id, fromTakeOver: true))
        XCTAssertEqual(tab.state.agentControl?.isPaused, true, "paused before the hook ran")
        XCTAssertEqual(monitor.expandRequestLog, captured)
        XCTAssertEqual(monitor.expandRequests, [tab.id, tab.id])

        // Pause / Stop never use it.
        let before = captured.count
        monitor.endExpansionForTests()
        _ = await waitUntil { webView.superview === self.monitor.lensView }
        monitor.perform(.pause, session: session.id)
        monitor.perform(.stop, session: session.id)
        XCTAssertEqual(captured.count, before)

        // `resetForTests` restores the default: a later press doesn't reach the replaced hook, and the default does
        // nothing visible under the test host (no activation, no key window).
        // (#1634) Stop removed the entry (attention): the entry is fed again for the press after the reset.
        XCTAssertNil(AgentMonitorCenter.shared.entry(for: session.id), "Stop removes the entry")
        monitor.resetForTests()
        monitorViewFeed(session, tab: tab)
        monitor.perform(.expand, session: session.id)
        XCTAssertEqual(captured.count, before, "the replaced hook is gone after the reset")
        XCTAssertEqual(monitor.expandRequests, [tab.id])
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: The agent tab goes away while lent

    func testMonitorViewQATabClosedWhileLent() async throws {
        _ = monitorViewRig()
        let (session, tab) = try await monitorViewSession()
        let webView = try XCTUnwrap(tab.webView)
        monitorViewFeed(session, tab: tab)
        let panel = try await monitorViewPanel()
        let lens = try XCTUnwrap(monitor.lensView)
        _ = await waitUntil { webView.superview === lens }
        XCTAssertTrue(webView.superview === lens)

        tab.close()
        _ = await waitUntil { webView.superview !== lens && self.monitor.status != .live }
        XCTAssertFalse(webView.superview === lens, "a closed tab's web view leaves the lens")
        XCTAssertTrue(lens.subviews.isEmpty, "nothing is left in the lens")
        XCTAssertNotEqual(monitor.status, .live)
        XCTAssertNil(monitor.lentWebView)
        XCTAssertNotNil(monitor.panel, "the monitor stays while the task's entry exists")
        let face = try XCTUnwrap(driver.findView(identifier: "aere.agentMonitor.face", in: panel) as? NSTextField)
        XCTAssertFalse(face.isHidden, "a face explains the empty lens")
        await monitorQASettle()
        XCTAssertLessThanOrEqual(monitor.retakeCount, 1, "no loop after the tab closed")

        // Pressing the buttons for a closed tab never crashes.
        await monitorViewWaitForPresses(panel)
        monitorViewClick(try monitorViewButton("aere.agentMonitor.expand", in: panel), in: panel)
        monitorViewClick(try monitorViewButton("aere.agentMonitor.pause", in: panel), in: panel)
        AgentMonitorCenter.shared.remove(session.id)
        _ = await waitUntil { self.monitor.panel == nil }
        XCTAssertNil(monitor.panel)
        XCTAssertEqual(monitor.observerCount, 1)
    }

    func testMonitorViewQAWebContentCrashAndNavigationWhileLent() async throws {
        _ = monitorViewRig()
        fixtureServer.registerRoute("/agent-monitor/other") { _ in .html("<!doctype html><title>Other</title><body style='background:#0a0'>other") }
        let (session, tab) = try await monitorViewSession()
        let webView = try XCTUnwrap(tab.webView)
        let pane = try XCTUnwrap(webView.superview as? TabPaneView)
        let size = webView.frame.size
        monitorViewFeed(session, tab: tab)
        let panel = try await monitorViewPanel()
        _ = await waitUntil { webView.superview === self.monitor.lensView }
        let lens = try XCTUnwrap(monitor.lensView)

        // Navigation while lent: the same web view stays in the lens, same frame size, a new page.
        let tokenBefore = try await loadToken(of: tab)
        _ = try await evaluateJavaScript("location.href = '\(fixtureURL("/agent-monitor/other").absoluteString)'; 0", in: webView)
        let navigated = await waitUntil(timeout: 10) { tab.state.title == "Other" && !tab.state.isLoading }
        XCTAssertTrue(navigated)
        XCTAssertTrue(webView.superview === lens, "navigation keeps the page in the lens")
        XCTAssertEqual(webView.frame.size, size)
        XCTAssertEqual(lens.bounds.size, size)
        _ = tokenBefore

        // The page's web content process crashes while lent: still exactly one place, nothing loops, no stale state.
        let pid = try XCTUnwrap(webView.value(forKey: "_webProcessIdentifier") as? Int32)
        XCTAssertEqual(Darwin.kill(pid, SIGKILL), 0)
        let crashed = await waitUntil(timeout: 10) { tab.state.isCrashed }
        XCTAssertTrue(crashed)
        await monitorQASettle(0.5)
        let places = (webView.superview === lens ? 1 : 0) + (webView.superview === pane ? 1 : 0)
        XCTAssertLessThanOrEqual(places, 1, "never in two places")
        XCTAssertNotNil(monitor.panel)
        XCTAssertLessThanOrEqual(monitor.retakeCount, 3, "no ping-pong after a crash")
        XCTAssertEqual(webView.frame.size, size)
        XCTAssertFalse(webView.isHidden)

        // The task ends: the web view is back in its pane with its own size (a crashed page's card stays in the pane).
        AgentMonitorCenter.shared.remove(session.id)
        _ = await waitUntil { self.monitor.panel == nil }
        XCTAssertNil(monitor.panel)
        XCTAssertFalse(webView.superview === lens)
        XCTAssertEqual(webView.frame.size, size)
        XCTAssertFalse(webView.isHidden)
        _ = panel
    }

    func testMonitorViewQASessionClosesWhileLent() async throws {
        _ = monitorViewRig()
        let (session, tab) = try await monitorViewSession()
        let webView = try XCTUnwrap(tab.webView)
        let size = webView.frame.size
        monitorViewFeed(session, tab: tab)
        _ = try await monitorViewPanel()
        let lens = try XCTUnwrap(monitor.lensView)
        _ = await waitUntil { webView.superview === lens }

        // The session ends (the tab stays open, out of agent control) before the entry is removed.
        AgentSessionManager.shared.closeSession(session.id)
        AgentMonitorCenter.shared.update(session.id) { $0.caption = "Done" }
        await monitorQASettle()
        XCTAssertNotNil(monitor.panel)
        XCTAssertFalse(webView.isHidden)
        AgentMonitorCenter.shared.remove(session.id)
        _ = await waitUntil { self.monitor.panel == nil }
        XCTAssertNil(monitor.panel)
        XCTAssertFalse(webView.superview === lens)
        XCTAssertEqual(webView.frame.size, size)
        XCTAssertEqual(webView.autoresizingMask, [.width, .height])
        XCTAssertEqual(monitor.observerCount, 1, "zero cost after the last entry")
        XCTAssertFalse(monitor.hasPendingThumbnailWork)
        XCTAssertNil(monitor.visibleCursor)
    }

    // MARK: A window the user looks at gets the page; the pane grabs it back

    func testMonitorViewQAUsersWindowShowingThePageIsRespectedAndNeverPingPongs() async throws {
        _ = monitorViewRig()
        let (session, tab) = try await monitorViewSession()
        let webView = try XCTUnwrap(tab.webView)
        let pane = try XCTUnwrap(webView.superview as? TabPaneView)
        let size = webView.frame.size
        let tokenBefore = try await loadToken(of: tab)
        monitorViewFeed(session, tab: tab)
        _ = try await monitorViewPanel()
        let lens = try XCTUnwrap(monitor.lensView)
        _ = await waitUntil { webView.superview === lens }

        // The user's own window takes the page (what dragging the tab out / selecting it there does): the monitor hands
        // it over, shows the face, and never steals it back while that window shows it.
        let userWindow = try mainWindow(of: try browser)
        let host = try XCTUnwrap(userWindow.contentView)
        host.addSubview(webView)
        webView.frame = NSRect(origin: .zero, size: size)
        _ = await waitUntil { self.monitor.status == .shownInWindow }
        XCTAssertEqual(monitor.status, .shownInWindow)
        XCTAssertTrue(webView.superview === host, "the user's window keeps the page")
        XCTAssertNil(monitor.lentWebView)
        await monitorQASettle(0.5)
        XCTAssertTrue(webView.superview === host, "no ping-pong: still in the user's window")
        XCTAssertLessThanOrEqual(monitor.retakeCount, 1)
        XCTAssertEqual(webView.frame.size, size)

        // The user leaves: the page goes back to its pane, the lens takes it, nothing reloaded.
        webView.removeFromSuperview()
        pane.show(tab: tab)
        monitor.endExpansionForTests()
        _ = await waitUntil(timeout: 5) { webView.superview === self.monitor.lensView }
        XCTAssertTrue(webView.superview === monitor.lensView, "lent again")
        XCTAssertEqual(webView.frame.size, size)
        let tokenAfter = try await loadToken(of: tab)
        XCTAssertEqual(tokenAfter, tokenBefore, "no reload through all of it")
        XCTAssertFalse(webView.isHidden)
    }

    func testMonitorViewQAThePaneGrabbingThePageBackRepeatedlyDoesNotLoop() async throws {
        _ = monitorViewRig()
        let (session, tab) = try await monitorViewSession()
        let webView = try XCTUnwrap(tab.webView)
        let size = webView.frame.size
        monitorViewFeed(session, tab: tab)
        _ = try await monitorViewPanel()
        _ = await waitUntil { webView.superview === self.monitor.lensView }

        // Every pause / resume makes the pane re-attach its web view (#1591); 12 of them in a row.
        let sessions = AgentSessionManager.shared
        let baseline = monitor.retakeCount
        for round in 0..<12 {
            if round % 2 == 0 { sessions.takeOver(tab: tab.id) } else { sessions.giveBack(tab: tab.id) }
            await monitorQASettle(0.05)
        }
        _ = await waitUntil { webView.superview === self.monitor.lensView }
        XCTAssertTrue(webView.superview === monitor.lensView, "the lens ends up with the page")
        let retakes = monitor.retakeCount - baseline
        XCTAssertLessThanOrEqual(retakes, 12, "at most one re-take per grab")
        // Idle: no further movement at all.
        let settled = monitor.retakeCount
        await monitorQASettle(0.6)
        XCTAssertEqual(monitor.retakeCount, settled, "nothing moves while idle (no ping-pong)")
        XCTAssertEqual(webView.frame.size, size)
        XCTAssertFalse(webView.isHidden)
    }

    // MARK: Rapid switching, folding, the setting

    func testMonitorViewQARapidSessionSwitchingFoldingAndTheSettingKeepOnePlace() async throws {
        _ = monitorViewRig()
        let (first, firstTab) = try await monitorViewSession("Claude Code")
        let (second, secondTab) = try await monitorViewSession("Codex")
        let firstWeb = try XCTUnwrap(firstTab.webView)
        let secondWeb = try XCTUnwrap(secondTab.webView)
        let sizes = [firstWeb.frame.size, secondWeb.frame.size]
        let tokens = [try await loadToken(of: firstTab), try await loadToken(of: secondTab)]
        monitorViewFeed(first, tab: firstTab, startedAt: Date(timeIntervalSinceNow: -60))
        monitorViewFeed(second, tab: secondTab, startedAt: Date())
        let panel = try await monitorViewPanel()
        _ = await waitUntil { secondWeb.superview === self.monitor.lensView }

        for round in 0..<30 {
            switch round % 5 {
            case 0: monitor.select(first.id)
            case 1: monitor.setFolded(true)
            case 2: monitor.setFolded(false)
            case 3: monitor.select(second.id)
            default:
                AereSettings.shared.setAgentsShowMonitor(round % 2 == 0)
                AereSettings.shared.setAgentsShowMonitor(true)
            }
            let lens = monitor.lensView
            let inLens = [firstWeb, secondWeb].filter { lens != nil && $0.superview === lens }
            XCTAssertLessThanOrEqual(inLens.count, 1, "round \(round): at most one page in the lens")
        }
        monitor.select(first.id)
        monitor.setFolded(false)
        _ = await waitUntil { firstWeb.superview === self.monitor.lensView }
        monitorQAAssertPlaced(firstWeb, size: sizes[0], inLens: true, "shown session")
        XCTAssertFalse(secondWeb.superview === monitor.lensView, "the other page is not in the lens")
        XCTAssertEqual(secondWeb.frame.size, sizes[1])
        XCTAssertFalse(secondWeb.isHidden)
        let tokenFirst = try await loadToken(of: firstTab)
        let tokenSecond = try await loadToken(of: secondTab)
        XCTAssertEqual(tokenFirst, tokens[0], "never reloaded")
        XCTAssertEqual(tokenSecond, tokens[1], "never reloaded")
        XCTAssertFalse(panel.isKeyWindow)
        XCTAssertFalse(panel.isMainWindow)
        XCTAssertFalse(NSApp.isActive)

        // Both entries go: both pages back, exactly zero cost.
        AgentMonitorCenter.shared.remove(first.id)
        AgentMonitorCenter.shared.remove(second.id)
        _ = await waitUntil { self.monitor.panel == nil }
        XCTAssertNil(monitor.panel)
        for (web, size) in [(firstWeb, sizes[0]), (secondWeb, sizes[1])] {
            XCTAssertEqual(web.frame.size, size)
            XCTAssertEqual(web.autoresizingMask, [.width, .height])
            XCTAssertFalse(web.isHidden)
        }
        XCTAssertEqual(monitor.observerCount, 1)
        XCTAssertFalse(monitor.hasPendingThumbnailWork)
    }

    func testMonitorViewQASettingToggledRapidlyDuringALend() async throws {
        _ = monitorViewRig()
        let (session, tab) = try await monitorViewSession()
        let webView = try XCTUnwrap(tab.webView)
        let size = webView.frame.size
        let tokenBefore = try await loadToken(of: tab)
        monitorViewFeed(session, tab: tab)
        _ = try await monitorViewPanel()
        _ = await waitUntil { webView.superview === self.monitor.lensView }
        for index in 0..<40 { AereSettings.shared.setAgentsShowMonitor(index % 2 == 1) }
        // 40 toggles end on "on" (index 39 is odd).
        XCTAssertTrue(AereSettings.shared.agentsShowMonitor)
        _ = await waitUntil { self.monitor.panel != nil && webView.superview === self.monitor.lensView }
        monitorQAAssertPlaced(webView, size: size, inLens: true, "on after the toggles")
        AereSettings.shared.setAgentsShowMonitor(false)
        _ = await waitUntil { self.monitor.panel == nil }
        XCTAssertNil(monitor.panel)
        XCTAssertFalse(webView.superview === monitor.lensView)
        XCTAssertEqual(webView.frame.size, size)
        XCTAssertEqual(webView.autoresizingMask, [.width, .height])
        XCTAssertFalse(webView.isHidden)
        let tokenAfter = try await loadToken(of: tab)
        XCTAssertEqual(tokenAfter, tokenBefore)
        XCTAssertEqual(monitor.observerCount, 2, "center + settings observers while entries exist")
        AgentMonitorCenter.shared.remove(session.id)
        _ = await waitUntil { self.monitor.observerCount == 1 }
        XCTAssertEqual(monitor.observerCount, 1)
    }

    // MARK: Presses

    func testMonitorViewQAEntryRemovedBetweenMouseDownAndUpDoesNothing() async throws {
        _ = monitorViewRig()
        let (session, tab) = try await monitorViewSession()
        let webView = try XCTUnwrap(tab.webView)
        let taskBefore = session.taskID
        monitorViewFeed(session, tab: tab)
        let panel = try await monitorViewPanel()
        _ = await waitUntil { webView.superview === self.monitor.lensView }
        await monitorViewWaitForPresses(panel)
        let stop = try monitorViewButton("aere.agentMonitor.stop", in: panel)
        let point = monitorQACenter(stop)

        monitorQAMouse(.leftMouseDown, at: point, in: panel)
        AgentMonitorCenter.shared.remove(session.id)
        _ = await waitUntil { self.monitor.panel == nil }
        monitorQAMouse(.leftMouseUp, at: point, in: panel)
        XCTAssertEqual(session.taskID, taskBefore, "Stop didn't run for a task that was already gone")
        XCTAssertEqual(tab.state.agentControl?.isPaused, false)
        XCTAssertFalse(webView.superview === monitor.lensView)
        XCTAssertNil(monitor.panel)
    }

    func testMonitorViewQAPressesInTheGuardAfterEveryLayoutChangeAndDragsAreIgnored() async throws {
        _ = monitorViewRig()
        let (session, tab) = try await monitorViewSession()
        let webView = try XCTUnwrap(tab.webView)
        monitorViewFeed(session, tab: tab)
        let panel = try await monitorViewPanel()
        _ = await waitUntil { webView.superview === self.monitor.lensView }
        await monitorViewWaitForPresses(panel)

        // Fold and unfold: each re-arms the guard; a click on Pause right after does nothing.
        monitor.setFolded(true)
        monitor.setFolded(false)
        XCTAssertFalse(panel.acceptsPresses, "unfolding re-arms the guard")
        let ignoredBefore = panel.ignoredPresses
        let pause = try monitorViewButton("aere.agentMonitor.pause", in: panel)
        monitorViewClick(pause, in: panel)
        XCTAssertEqual(panel.ignoredPresses, ignoredBefore + 1)
        XCTAssertEqual(tab.state.agentControl?.isPaused, false, "dropped by the guard")

        // A drag that starts on a button and ends over the lens presses nothing and reaches no page.
        await monitorViewWaitForPresses(panel)
        panel.card.setPointing(true)
        let viewport = try monitorViewButton("aere.agentMonitor.viewport", in: panel)
        monitorQAMouse(.leftMouseDown, at: monitorQACenter(pause), in: panel)
        monitorQAMouse(.leftMouseDragged, at: monitorQACenter(viewport), in: panel)
        monitorQAMouse(.leftMouseUp, at: monitorQACenter(viewport), in: panel)
        XCTAssertEqual(tab.state.agentControl?.isPaused, false, "released outside the button: no press")
        // And the other way: down on the lens, up on a button: nothing.
        monitorQAMouse(.leftMouseDown, at: monitorQACenter(viewport), in: panel)
        monitorQAMouse(.leftMouseUp, at: monitorQACenter(pause), in: panel)
        XCTAssertEqual(tab.state.agentControl?.isPaused, false)
        XCTAssertTrue(monitor.expandRequests.isEmpty, "a press that ends on the dock opens nothing")
        let counters = try await monitorViewCounters(tab)
        XCTAssertEqual(counters["down"], 0)
        XCTAssertEqual(counters["up"], 0)
        XCTAssertEqual(counters["click"], 0)
        XCTAssertFalse(panel.isKeyWindow)
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: Hostile input

    func testMonitorViewQAHostileCursorPointsNeverCrashOrLeaveTheLens() async throws {
        _ = monitorViewRig()
        let (session, tab) = try await monitorViewSession()
        monitorViewFeed(session, tab: tab)
        let panel = try await monitorViewPanel()
        _ = await waitUntil { tab.webView?.superview === self.monitor.lensView }
        let lens = try XCTUnwrap(monitor.lensView)
        let viewport = panel.card.viewport

        let points: [CGPoint] = [
            CGPoint(x: CGFloat.nan, y: 5), CGPoint(x: 5, y: CGFloat.nan), CGPoint(x: CGFloat.infinity, y: 0),
            CGPoint(x: -CGFloat.infinity, y: -CGFloat.infinity), CGPoint(x: 1e300, y: -1e300),
            CGPoint(x: -50_000, y: 80_000), CGPoint(x: 0, y: 0),
        ]
        for point in points {
            AgentMonitorCenter.shared.cursor(at: point, tabID: tab.id)
            if let cursor = monitor.visibleCursor {
                XCTAssertTrue(cursor.tip.x.isFinite && cursor.tip.y.isFinite, "tip finite for \(point)")
                XCTAssertTrue(viewport.bounds.insetBy(dx: -1, dy: -1).contains(cursor.tip), "tip inside the viewport for \(point): \(cursor.tip)")
                XCTAssertTrue(lens.frame.insetBy(dx: -1, dy: -1).contains(cursor.tip), "tip inside the lens for \(point): \(cursor.tip)")
            }
        }
        // A cursor for an unknown tab and with no tab payload does nothing.
        AgentMonitorCenter.shared.cursor(at: CGPoint(x: 1, y: 1), tabID: UUID())
        NotificationCenter.default.post(name: AgentMonitorCenter.cursorNotification, object: nil, userInfo: ["point": "x"])
        NotificationCenter.default.post(name: AgentMonitorCenter.cursorNotification, object: nil)
        // Folded: no cursor.
        monitor.setFolded(true)
        AgentMonitorCenter.shared.cursor(at: CGPoint(x: 3, y: 3), tabID: tab.id)
        XCTAssertNil(monitor.visibleCursor)
        AgentMonitorCenter.shared.remove(session.id)
        _ = await waitUntil { self.monitor.panel == nil }
        XCTAssertNil(monitor.visibleCursor)
        XCTAssertEqual(monitor.observerCount, 1)
    }

    func testMonitorViewQAHostileTextAndManySessionsStayInsideTheCard() async throws {
        _ = monitorViewRig()
        let (session, tab) = try await monitorViewSession("Claude Code")
        let (second, secondTab) = try await monitorViewSession("Codex")
        let hostileName = "\u{202E}Cod\u{200B}ex\u{0007}\u{2066}Agent\u{2069}\nLine two " + String(repeating: "N", count: 400)
        let hostileCaption = "\u{202E}Click “Pay”\u{0000}\r\n" + String(repeating: "very long caption ", count: 600)
        AgentMonitorCenter.shared.upsert(AgentMonitorEntry(
            sessionID: session.id, agentName: hostileName, colorHex: session.colorHex, tabID: tab.id,
            caption: hostileCaption, state: .working, isPaused: false, startedAt: Date(timeIntervalSinceNow: -100)))
        monitorViewFeed(second, tab: secondTab, caption: "Normal", startedAt: Date(timeIntervalSinceNow: -90))
        // Six more sessions with no tab yet (8 in all).
        for index in 0..<6 {
            AgentMonitorCenter.shared.upsert(AgentMonitorEntry(
                sessionID: AgentSessionID(rawValue: "fake-\(index)"), agentName: "Agent \(index)", colorHex: "#2E9E6B",
                tabID: nil, caption: "Starting", state: .working, isPaused: false,
                startedAt: Date(timeIntervalSinceNow: -Double(80 - index))))
        }
        let panel = try await monitorViewPanel()
        _ = await waitUntil { panel.card.thumbnails.count == 8 }
        XCTAssertEqual(panel.card.thumbnails.count, 8)
        monitor.select(session.id)
        _ = await waitUntil { self.monitor.shownSessionID == session.id }

        let name = try XCTUnwrap(driver.findView(identifier: "aere.agentMonitor.name", in: panel) as? NSTextField)
        let caption = try XCTUnwrap(driver.findView(identifier: "aere.agentMonitor.caption", in: panel) as? NSTextField)
        let forbidden: ClosedRange<UInt32> = 0x202A...0x202E
        for text in [name.stringValue, caption.stringValue] {
            for scalar in text.unicodeScalars {
                XCTAssertFalse(forbidden.contains(scalar.value) || scalar.value < 0x20 || scalar.value == 0x200B
                               || (0x2066...0x2069).contains(scalar.value), "no control / bidi / zero-width scalar: \(scalar.value)")
            }
        }
        XCTAssertLessThanOrEqual(name.stringValue.count, 80)
        XCTAssertLessThanOrEqual(caption.stringValue.count, 300)
        XCTAssertFalse(name.stringValue.contains("\n"))

        // Layout: everything inside the card, the card inside the panel, the panel on a screen.
        let card = panel.card
        card.layoutSubtreeIfNeeded()
        let face = card.faceRect
        for thumb in card.thumbnails {
            XCTAssertTrue(face.insetBy(dx: -1, dy: -1).contains(thumb.frame), "thumbnail \(thumb.frame) inside the card \(face)")
        }
        for id in ["takeOver", "pause", "stop", "expand"] {
            let button = try monitorViewButton("aere.agentMonitor.\(id)", in: panel)
            XCTAssertTrue(face.insetBy(dx: -1, dy: -1).contains(card.convert(button.bounds, from: button)), "\(id) inside the card")
        }
        XCTAssertLessThanOrEqual(name.frame.maxX, card.foldButton.frame.minX + 1, "the name never runs under the fold button")
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first).visibleFrame
        XCTAssertTrue(screen.insetBy(dx: -2, dy: -2).contains(NSRect(x: panel.frame.minX + panel.outset, y: panel.frame.minY + panel.outset,
                                                                    width: card.frame.width, height: card.frame.height)),
                      "the card is fully on screen: \(panel.frame) in \(screen)")
        await monitorViewSnapshot(panel, "eight-sessions")

        // Pressing a thumbnail without a tab (a session that hasn't opened one) never crashes; (2026-12-18) the card then
        // has no empty lens box and no buttons (each needs a tab), only the name and the caption.
        await monitorViewWaitForPresses(panel)
        monitorViewClick(card.thumbnails[7], in: panel)
        _ = await waitUntil { self.monitor.shownSessionID?.rawValue == "fake-5" }
        XCTAssertEqual(monitor.shownSessionID?.rawValue, "fake-5")
        XCTAssertTrue(card.viewport.isHidden && card.ring.isHidden, "no lens box without a tab")
        XCTAssertTrue([card.takeOverButton, card.pauseButton, card.stopButton, card.expandButton].allSatisfy(\.isHidden))
        XCTAssertFalse(card.captionLabel.isHidden)
        XCTAssertNil(monitor.lentWebView, "no page lent to the lens without a tab")
        // The hidden lens takes no presses: a thumbnail where the lens used to be still switches sessions.
        let swallowed = panel.swallowedPageEvents
        await monitorViewWaitForPresses(panel)
        monitorViewClick(card.thumbnails[0], in: panel)
        _ = await waitUntil { self.monitor.shownSessionID == session.id }
        XCTAssertEqual(monitor.shownSessionID, session.id, "a thumbnail over the hidden lens's old place works")
        XCTAssertEqual(panel.swallowedPageEvents, swallowed)
        XCTAssertFalse(panel.isKeyWindow)
        XCTAssertFalse(NSApp.isActive)
    }
}

@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18 Phase 2, sessions-profile) Marking on the row, card and pill, the agent cursor, take over / give back / stop.
extension AgentSafetyE2ETests {
    private func waitForMarking(in window: NSWindow) async -> Bool {
        await waitUntil(timeout: 4) {
            ["aere.agentRing.row", "aere.agentRing.card", "aere.agentChip"].allSatisfy {
                !self.slotViews($0, in: window).isEmpty
            }
        }
    }

    /// The row ring, the card ring + chip and the pill caption appear for an agent tab, show the agent's name, the
    /// cursor appears and fades, and closing the session takes every mark away and detaches the driver.
    func testMarkingAppearsAndGoesWithTheSession() async throws {
        let rig = makeRig()
        let session = try await openAgentSession("Claude Code")
        let tab = try await navigateAgent(session)
        let window = try agentWindow()
        let marked = await waitForMarking(in: window)
        XCTAssertTrue(marked, "ring on the row and the card, and the chip")
        // (2026-12-12) The address pill no longer gets a caption (it covered the address and the pill's buttons).
        XCTAssertTrue(slotViews("aere.agentPillCaption", in: window).isEmpty)
        let label = try XCTUnwrap(slotViews("aere.agentChipLabel", in: window).first as? NSTextField)
        XCTAssertEqual(label.stringValue, "Claude Code is browsing")
        XCTAssertNotNil(driver.findView(identifier: "aere.agentTakeOver", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.agentStop", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.agentGiveBack", in: window), "Give back only while paused")
        // One ring on exactly one row, not on the user's window.
        XCTAssertEqual(slotViews("aere.agentRing.row", in: window).count, 1)
        XCTAssertTrue(slotViews("aere.agentRing.card", in: try XCTUnwrap(try browser.window)).isEmpty)

        // The cursor is drawn at the point, stays for a moment and fades.
        XCTAssertTrue(AgentMarkingHooks.showCursor(at: CGPoint(x: 40, y: 50), tabID: tab.id))
        XCTAssertEqual(slotViews("aere.agentCursor", in: window).count, 1)
        XCTAssertTrue(AgentMarkingHooks.showCursor(at: CGPoint(x: 80, y: 90), tabID: tab.id))
        XCTAssertEqual(slotViews("aere.agentCursor", in: window).count, 1, "one cursor, moved")
        // (Pen nib cursor) Typing makes the same nib write on the field; it carries the agent's name.
        XCTAssertTrue(AgentMarkingHooks.showCursor(at: CGPoint(x: 60, y: 70), tabID: tab.id, action: .type))
        let nib = try XCTUnwrap(slotViews("aere.agentCursor", in: window).first as? AgentNibCursorView)
        XCTAssertEqual(slotViews("aere.agentCursor", in: window).count, 1, "still one cursor")
        XCTAssertEqual(nib.lastAction, .type)
        XCTAssertEqual(nib.tipPoint, CGPoint(x: 60, y: 70))
        XCTAssertEqual(nib.agentName, "Claude Code")
        let faded = await waitUntil(timeout: 3) { self.slotViews("aere.agentCursor", in: window).isEmpty }
        XCTAssertTrue(faded, "the cursor goes a moment after the last action")

        session.close()
        let gone = await waitUntil(timeout: 4) {
            ["aere.agentRing.row", "aere.agentRing.card", "aere.agentChip"].allSatisfy {
                self.slotViews($0, in: window).isEmpty
            }
        }
        XCTAssertTrue(gone, "every mark goes with the session")
        XCTAssertNil(tab.state.agentControl)
        XCTAssertNotNil(try workspace.items[tab.id], "the tab stays open")
        let detached = await waitUntil { rig.driver.detached.contains(AgentTabID(tab.id)) }
        XCTAssertTrue(detached)
        XCTAssertEqual(rig.checker.sessionEnds, [session.id])
        XCTAssertFalse(AgentMarkingHooks.showCursor(at: .zero, tabID: tab.id))
        XCTAssertTrue(AgentServices.shared.sessions?.openSessionIDs.isEmpty ?? false)
        session.close()  // idempotent
        await expectAgentError(.noSession) { _ = try await session.tabs() }
    }

    /// (Review, pen nib) Near the right edge the name chip flips to the left of the tip and stays inside the view.
    func testTheNibChipFlipsLeftAtTheRightEdge() {
        let nib = AgentNibCursorView()
        nib.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        nib.agentName = "Claude Code"
        nib.show(at: CGPoint(x: 390, y: 5), action: .click)
        let chip = nib.chipFrame
        XCTAssertFalse(chip.isEmpty, "the chip shows the agent's name")
        XCTAssertTrue(nib.bounds.contains(chip), "\(chip) inside \(nib.bounds)")
        XCTAssertLessThanOrEqual(chip.maxX, 390, "left of the tip: \(chip)")
        // Away from the edge it stays to the right of the tip.
        nib.show(at: CGPoint(x: 40, y: 100), action: .click)
        XCTAssertGreaterThan(nib.chipFrame.minX, 40)
    }

    /// A real press on the page pauses the agent; the driver's own work doesn't.
    func testRealClickPausesButDriverActionsDont() async throws {
        let rig = makeRig()
        let session = try await openAgentSession()
        let tab = try await navigateAgent(session)
        var click = AgentStep(tool: .click)
        click.ref = "b7"
        _ = try await session.perform(click)
        // (WebKit tells the new title a moment after the click.)
        let clicked = await waitUntil { tab.state.title == "Clicked" }
        XCTAssertTrue(clicked, "the driver clicked in the real page")
        XCTAssertEqual(tab.state.agentControl?.isPaused, false, "the driver's own events aren't the user's")
        XCTAssertEqual(rig.driver.completedCalls, ["click b7"])

        try clickPage(tab)
        XCTAssertEqual(tab.state.agentControl?.isPaused, true, "a real press takes over")
        await expectAgentError(.paused) { _ = try await session.perform(click) }
        XCTAssertEqual(rig.driver.completedCalls, ["click b7"], "nothing ran while the user has control")
        XCTAssertEqual(rig.checker.audits.last?.decision.hasPrefix("denied:paused"), true, "the refusal is audited")
        XCTAssertEqual(rig.checker.authorized.count, 1, "refused before safety was even asked")

        let window = try agentWindow()
        let paused = await waitUntil { self.driver.findView(identifier: "aere.agentGiveBack", in: window) != nil }
        XCTAssertTrue(paused, "Give back replaces Take over")
        XCTAssertTrue(slotViews("aere.agentPillCaption", in: window).isEmpty, "no caption over the address pill")
        let ring = try XCTUnwrap(slotViews("aere.agentRing.card", in: window).first as? AgentRingView)
        XCTAssertTrue(ring.value.hasSuffix(":paused"))
    }

    /// Take over, Give back and Stop are real buttons: Take over pauses (and ends a waiting call), Give back resumes in
    /// the same task, Stop ends the task and returns the waiting call at once.
    func testTakeOverGiveBackAndStopButtons() async throws {
        let rig = makeRig()
        let session = try await openAgentSession()
        let tab = try await navigateAgent(session)
        let window = try agentWindow()
        _ = await waitForMarking(in: window)
        var read = AgentStep(tool: .read)
        read.mode = .text
        let firstTask = session.taskID

        try pressChip("aere.agentTakeOver")
        XCTAssertEqual(tab.state.agentControl?.isPaused, true)
        await expectAgentError(.paused) { _ = try await session.perform(read) }
        let shown = await waitUntil { self.driver.findView(identifier: "aere.agentGiveBack", in: window) != nil }
        XCTAssertTrue(shown)

        try pressChip("aere.agentGiveBack")
        XCTAssertEqual(tab.state.agentControl?.isPaused, false)
        XCTAssertEqual(session.taskID, firstTask, "giving back keeps the task")
        guard case .snapshot(let snapshot) = try await session.perform(read) else { return XCTFail("a snapshot") }
        XCTAssertTrue(snapshot.text.contains("Hello agents."), "the fake read the real page: \(snapshot.text)")
        let back = await waitUntil { self.driver.findView(identifier: "aere.agentTakeOver", in: window) != nil }
        XCTAssertTrue(back)

        // Stop while a call is waiting: it returns .paused at once, the task ends.
        rig.driver.holdsSeconds = 30
        var click = AgentStep(tool: .click)
        click.ref = "b7"
        let waiting = Task { @MainActor in
            do { _ = try await session.perform(click); return AgentError.Code.internalError }
            catch let error as AgentError { return error.code }
            catch { return .internalError }
        }
        let started = await waitUntil { rig.driver.calls.contains("click b7") }
        XCTAssertTrue(started)
        let began = Date()
        try pressChip("aere.agentStop")
        let code = await waiting.value
        XCTAssertEqual(code, .paused)
        XCTAssertLessThan(Date().timeIntervalSince(began), 5, "the waiting call returned without waiting for the driver")
        XCTAssertEqual(tab.state.agentControl?.isPaused, true)
        XCTAssertNotEqual(session.taskID, firstTask, "Stop starts a new task")
        XCTAssertEqual(rig.checker.taskEnds, [session.id])
        XCTAssertFalse(rig.driver.completedCalls.contains("click b7"))
    }

    /// ⌘. stops the agent (and lets the page stop as usual once the user already has control); two Esc presses within
    /// 0.8 s stop it, two far apart don't.
    func testCommandPeriodAndDoubleEscapeStop() async throws {
        let rig = makeRig()
        let session = try await openAgentSession()
        let tab = try await navigateAgent(session)
        let window = try agentWindow()
        let firstTask = session.taskID

        // ⌘. through the window's own key handling.
        let handled = driver.sendKeyEquivalent(characters: ".", modifierFlags: .command, keyCode: 47, in: window)
        XCTAssertTrue(handled, "⌘. is handled by the window")
        XCTAssertEqual(tab.state.agentControl?.isPaused, true)
        XCTAssertNotEqual(session.taskID, firstTask)
        XCTAssertFalse(AgentInputHooks.stop(tab), "already stopped: ⌘. stops the page as usual")
        AgentSessionManager.shared.giveBack(tab: tab.id)
        XCTAssertEqual(tab.state.agentControl?.isPaused, false)

        // Esc twice, quickly: the first takes over, the second stops.
        let webView = try XCTUnwrap(tab.webView)
        var now: TimeInterval = 100
        AgentSessionManager.shared.control.uptime = { now }
        let beforeEscape = session.taskID
        webView.keyDown(with: try escapeEvent(in: window))
        XCTAssertEqual(tab.state.agentControl?.isPaused, true, "a key press takes over")
        XCTAssertEqual(session.taskID, beforeEscape, "one Esc isn't a stop")
        now += 0.5
        webView.keyDown(with: try escapeEvent(in: window))
        XCTAssertNotEqual(session.taskID, beforeEscape, "two Esc presses within 0.8 s stop the agent")

        // Far apart: only takes over.
        AgentSessionManager.shared.giveBack(tab: tab.id)
        let beforeSlow = session.taskID
        now += 10
        webView.keyDown(with: try escapeEvent(in: window))
        now += 2
        webView.keyDown(with: try escapeEvent(in: window))
        XCTAssertEqual(session.taskID, beforeSlow, "slow Esc presses don't stop")
        XCTAssertEqual(tab.state.agentControl?.isPaused, true)
        XCTAssertEqual(rig.checker.taskEnds.count, 2)
    }

    /// With no safety checker a session refuses every call and never reaches the driver; a missing driver is
    /// "unsupported".
    func testNoCheckerFailsClosedAndNoDriverIsUnsupported() async throws {
        let rig = makeRig()
        let session = try await openAgentSession()
        let tab = try await navigateAgent(session)
        let calls = rig.driver.calls.count
        AgentSafetyServices.checker = nil
        var read = AgentStep(tool: .read)
        read.tab = AgentTabID(tab.id)
        await expectAgentError(.internalError) { _ = try await session.perform(read) }
        await expectAgentError(.internalError) { _ = try await session.tabs() }
        await expectAgentError(.internalError) {
            _ = try await session.navigate(self.fixtureURL("/agents/other").absoluteString, tab: nil, newTab: false)
        }
        XCTAssertEqual(rig.driver.calls.count, calls)
        XCTAssertEqual(tab.state.title, "Agent Page", "nothing navigated")
        AgentSafetyServices.checker = rig.checker
        AgentServices.shared.driver = nil
        await expectAgentError(.unsupported) { _ = try await session.perform(read) }
    }

    /// Every call is audited, refused or not; an unknown tab, bad arguments and a refusal by safety each leave a row.
    func testEveryCallIsAudited() async throws {
        let rig = makeRig()
        let session = try await openAgentSession()
        _ = try await navigateAgent(session)
        rig.checker.refuse = { $0.tool == .type ? AgentError(code: .blocked, message: "password field", nextStep: nil) : nil }
        var read = AgentStep(tool: .read)
        read.mode = .overview
        _ = try await session.perform(read)
        _ = try await session.tabs()
        var type = AgentStep(tool: .type)
        type.ref = "t1"
        type.text = "secret"
        await expectAgentError(.blocked) { _ = try await session.perform(type) }
        var bad = AgentStep(tool: .click)  // no ref
        bad.mode = nil
        await expectAgentError(.invalidArguments) { _ = try await session.perform(bad) }
        var elsewhere = AgentStep(tool: .read)
        elsewhere.tab = AgentTabID(UUID())
        await expectAgentError(.noSuchTab) { _ = try await session.perform(elsewhere) }

        let rows = rig.checker.audits
        XCTAssertEqual(rows.map(\.tool), [.navigate, .read, .tabs, .type, .click, .read])
        XCTAssertEqual(rows.map { $0.decision.split(separator: ":").first.map(String.init) ?? $0.decision },
                       ["allowed", "allowed", "allowed", "denied", "denied", "denied"])
        XCTAssertTrue(rows[3].decision.contains("blocked"))
        XCTAssertFalse(rig.driver.completedCalls.contains("type t1"), "a refused call never reaches the driver")
    }

    /// A batch is authorized step by step before anything runs; one refusal refuses the lot (each step audited); an
    /// allowed batch reaches the driver once.
    func testBatchIsRefusedAsAWhole() async throws {
        let rig = makeRig()
        let session = try await openAgentSession()
        let tab = try await navigateAgent(session)
        let read = AgentStep(tool: .read)
        var click = AgentStep(tool: .click)
        click.ref = "b7"
        var forbidden = AgentStep(tool: .click)
        forbidden.ref = "x9"
        var batch = AgentStep(tool: .batch)
        batch.steps = [read, click, forbidden]
        rig.checker.refuse = { $0.ref == "x9" ? AgentError(code: .blocked, message: "payment page", nextStep: "Ask the user.") : nil }
        let before = rig.checker.audits.count
        await expectAgentError(.blocked) { _ = try await session.perform(batch) }
        XCTAssertFalse(rig.driver.calls.contains { $0.hasPrefix("batch") }, "no step ran")
        XCTAssertEqual(tab.state.title, "Agent Page", "not even the allowed click")
        let refusedRows = rig.checker.audits.dropFirst(before)
        XCTAssertEqual(refusedRows.count, 3, "one row per step")
        XCTAssertTrue(refusedRows.allSatisfy { $0.decision.hasPrefix("denied") })

        batch.steps = [read, click]
        _ = try await session.perform(batch)
        XCTAssertTrue(rig.driver.calls.contains("batch read,click"))
        let clicked = await waitUntil { tab.state.title == "Clicked" }
        XCTAssertTrue(clicked)
        XCTAssertEqual(rig.checker.audits.suffix(2).map(\.decision), ["allowed", "allowed"])

        var nested = AgentStep(tool: .batch)
        nested.steps = [read, AgentStep(tool: .navigate)]
        await expectAgentError(.invalidArguments) { _ = try await session.perform(nested) }
        _ = read.tab
    }

    /// A refused navigation creates no tab; disabling Agents closes sessions, unmarks tabs and closes the agent window.
    func testRefusedNavigationAndDisablingAgents() async throws {
        let rig = makeRig()
        let session = try await openAgentSession()
        rig.checker.refuseNavigation = { _ in AgentError(code: .notGranted, message: "no grant", nextStep: "Ask the user.") }
        await expectAgentError(.notGranted) {
            _ = try await session.navigate(self.fixtureURL("/agents/page").absoluteString, tab: nil, newTab: true)
        }
        XCTAssertTrue(session.liveTabs.isEmpty)
        XCTAssertNil(agentWindowController, "a refused navigation opens nothing")
        XCTAssertEqual(rig.checker.audits.map(\.tool), [.navigate])
        XCTAssertTrue(rig.checker.audits[0].decision.hasPrefix("denied:notGranted"))
        // Non-web addresses go to safety too (it refuses them); an address that isn't one is invalid.
        rig.checker.refuseNavigation = { $0.scheme == "http" || $0.scheme == "https" ? nil : AgentError(code: .blocked, message: "scheme", nextStep: nil) }
        await expectAgentError(.blocked) { _ = try await session.navigate("file:///etc/hosts", tab: nil, newTab: true) }
        XCTAssertEqual(rig.checker.navigations.last?.scheme, "file")
        await expectAgentError(.invalidArguments) { _ = try await session.navigate("not an address", tab: nil, newTab: true) }

        let tab = try await navigateAgent(session)
        XCTAssertNotNil(tab.state.agentControl)
        AereSettings.shared.setAgentsEnabled(false)
        XCTAssertNil(tab.state.agentControl, "disabling closes every session")
        XCTAssertTrue(AgentServices.shared.sessions?.openSessionIDs.isEmpty ?? false)
        XCTAssertNil(agentWindowController)
        XCTAssertEqual(AereAppController.shared.browserControllers.count, 1)
        await expectAgentError(.noSession) { _ = try await session.tabs() }
        let provider = try XCTUnwrap(AgentServices.shared.sessions)
        await expectAgentError(.agentsOff) { _ = try await provider.openSession(for: .test()) }
        XCTAssertEqual(rig.checker.sessionEnds, [session.id])
    }

    /// A stop starts a new task id (grants of the task go); so does a long idle gap.
    func testTaskIDChangesAfterStopAndIdle() async throws {
        let rig = makeRig()
        let session = try await openAgentSession()
        let tab = try await navigateAgent(session)
        let first = session.taskID
        session.stop()
        XCTAssertNotEqual(session.taskID, first)
        XCTAssertEqual(rig.checker.taskEnds, [session.id])
        session.giveBack(tab.id)
        let second = session.taskID
        var read = AgentStep(tool: .read)
        read.mode = .text
        _ = try await session.perform(read)
        XCTAssertEqual(session.taskID, second, "calls in a row stay in one task")
        session.lastCallAt = Date().addingTimeInterval(-(AgentSessionContextRules.taskIdleTimeout + 60))
        _ = try await session.perform(read)
        XCTAssertNotEqual(session.taskID, second, "an idle gap ends the task")
        XCTAssertEqual(rig.checker.taskEnds.count, 2)
        XCTAssertEqual(rig.checker.contexts.last?.taskID, session.taskID, "safety sees the new task")
    }
}

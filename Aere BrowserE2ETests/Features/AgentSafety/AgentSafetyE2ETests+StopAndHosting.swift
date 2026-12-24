@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Review round 2026-12-11, #1645–#1659) The REAL driver under real sessions and safety: Stop / take over / caller
/// cancellation halt a running step (no text typed or form submitted after the user took control), the driver's waits
/// are event-driven (`PERF-AGENT` wake-up counts), real input reaches every tab of a session (not only the one a window
/// shows), and calls queued behind a grant question end with Stop.
extension AgentSafetyE2ETests {
    // MARK: Helpers

    /// Real sessions + real safety + the REAL driver, Agents on.
    func realDriverRig() {
        _ = realRig()
        AgentServices.shared.driver = AgentDriver.shared
        registerDriveRoutes()
    }

    func registerDriveRoutes() {
        fixtureServer.registerRoute("/agents/drive") { _ in
            .html("""
            <!doctype html><html><head><title>Drive</title></head><body>
            <form action="/agents/drive/sent" method="get">
            <input aria-label="Query" name="q" type="text" style="width:240px">
            <input aria-label="First" name="f1" type="text"> <input aria-label="Second" name="f2" type="text">
            <input aria-label="Third" name="f3" type="text"> <input aria-label="Fourth" name="f4" type="text">
            <button type="submit">Send</button>
            </form>
            <button aria-label="Change" onclick="document.getElementById('out').textContent='changed ' + Date.now()">Change</button>
            <button aria-label="Late" onclick="setTimeout(function(){ document.getElementById('out').textContent='Ready now'; }, 400)">Late</button>
            <p id="out">start</p>
            </body></html>
            """)
        }
        fixtureServer.registerRoute("/agents/drive/sent") { _ in
            .html("<!doctype html><html><head><title>Sent</title></head><body><p>Sent.</p></body></html>")
        }
    }

    /// Opens a session tab on `/agents/drive` with act granted on the fixture origin.
    func driveTab(_ session: AgentSession, newTab: Bool = true) async throws -> WebKitTab {
        grantDirectly(originA, .act, to: session)
        let tab = try await navigateAgent(session, "/agents/drive", newTab: newTab)
        _ = await waitUntil(timeout: 8) { tab.state.title == "Drive" }
        return tab
    }

    /// The ref of `role "name"` in a fresh full interactive read of `tab` (the driver itself, not a session call).
    func driveRef(_ role: String, _ name: String, in tab: WebKitTab) async throws -> String {
        let snapshot = try await AgentDriver.shared.read(AgentTabID(tab.id), mode: .overview, ref: nil, allowedFrameOrigins: nil)
        let escaped = NSRegularExpression.escapedPattern(for: name)
        let pattern = try NSRegularExpression(pattern: #"(?m)^(?!- )[ +]*([a-z]+\d+) "# + role + #" ""# + escaped + #"""#)
        let text = snapshot.text
        guard let match = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else {
            throw XCTSkip("no \(role) \"\(name)\" in the snapshot:\n\(text)")
        }
        return String(text[range])
    }

    func pageString(_ tab: WebKitTab, _ js: String) async throws -> String? {
        let webView = try XCTUnwrap(tab.webView)
        return try await webView.evaluateJavaScript(js) as? String
    }

    func driveStep(_ tool: AgentTool, tab: WebKitTab, ref: String? = nil, text: String? = nil) -> AgentStep {
        var step = agentStep(tool, ref: ref, text: text)
        step.tab = AgentTabID(tab.id)
        return step
    }

    // MARK: PERF-AGENT

    /// Main-actor wake-ups of the driver's waits for a click (in-page change), a type with submit (navigation) and a
    /// `wait text` that appears after 400 ms.
    func testPerfAgentWakeupsPerAction() async throws {
        realDriverRig()
        let session = try await openAgentSession("Perf Agent")
        let tab = try await driveTab(session)
        let change = try await driveRef("button", "Change", in: tab)
        let late = try await driveRef("button", "Late", in: tab)
        let query = try await driveRef("textbox", "Query", in: tab)

        var lines: [String] = []
        func measure(_ name: String, _ step: AgentStep) async throws {
            AgentWaitProbe.wakeups = 0
            let started = Date()
            _ = try await session.perform(step)
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            lines.append("PERF-AGENT \(name) wakeups=\(AgentWaitProbe.wakeups) ms=\(ms)")
        }
        try await measure("click", driveStep(.click, tab: tab, ref: change))
        _ = try await session.perform(driveStep(.click, tab: tab, ref: late))
        var wait = driveStep(.wait, tab: tab)
        wait.wait = AgentWaitCondition(kind: .text, value: "Ready now")
        wait.timeout = 5
        try await measure("wait-text", wait)
        var type = driveStep(.type, tab: tab, ref: query, text: "hello")
        type.submit = true
        try await measure("type-submit", type)
        _ = await waitUntil(timeout: 8) { tab.state.title == "Sent" }
        for line in lines { print(line) }
        XCTAssertEqual(tab.state.title, "Sent")
    }

    // MARK: Stop / take over halt a running step (#1645)

    /// The user's press lands right after the driver's focus click: the call answers `.paused`, no text reaches the
    /// field and the form is never submitted.
    func testTakeOverAfterFocusClickStopsTypingAndSubmit() async throws {
        realDriverRig()
        let session = try await openAgentSession("Stop Agent")
        let tab = try await driveTab(session)
        let query = try await driveRef("textbox", "Query", in: tab)
        var pressed = false
        AgentDriveGuard.beforeCheck = { [weak self] checkpoint, checked in
            guard checkpoint == "type.text", !pressed, let self else { return }
            pressed = true
            try? self.clickPage(checked)  // a real press on the page: take over
        }
        var type = driveStep(.type, tab: tab, ref: query, text: "hello")
        type.submit = true
        await expectFailure(performTask(session, type), .paused)
        XCTAssertTrue(pressed)
        XCTAssertEqual(tab.state.agentControl?.isPaused, true, "the press took the tab over")
        try await Task.sleep(for: .milliseconds(600))
        let value = try await pageString(tab, "document.querySelector('[name=q]').value")
        XCTAssertEqual(value, "", "nothing was typed after the user took over")
        XCTAssertEqual(tab.state.title, "Drive")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/agents/drive/sent"), 0, "the form was never submitted")
    }

    /// The user's key press lands before the last key: the field keeps what was inserted before it, the last key and
    /// Enter never arrive.
    func testTakeOverMidTextStopsTheLastKeyAndSubmit() async throws {
        realDriverRig()
        let session = try await openAgentSession("Stop Agent")
        let tab = try await driveTab(session)
        let query = try await driveRef("textbox", "Query", in: tab)
        var pressed = false
        AgentDriveGuard.beforeCheck = { [weak self] checkpoint, checked in
            guard checkpoint == "type.key", !pressed, let self, let window = checked.webView?.window else { return }
            pressed = true
            // A real key press (→, the caret stays in the field): take over without moving the focus.
            self.driver.pressKey("\u{F703}", keyCode: 124, in: window)
        }
        var type = driveStep(.type, tab: tab, ref: query, text: "hello")
        type.submit = true
        await expectFailure(performTask(session, type), .paused)
        XCTAssertTrue(pressed)
        try await Task.sleep(for: .milliseconds(600))
        let value = try await pageString(tab, "document.querySelector('[name=q]').value")
        XCTAssertEqual(value, "hell", "the last key never arrived")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/agents/drive/sent"), 0, "Enter was never pressed")
    }

    /// Stop while `fill` is on its third field: the first two are filled, the rest stay empty, nothing is submitted.
    func testStopMidFillStopsAtTheCurrentField() async throws {
        realDriverRig()
        let session = try await openAgentSession("Stop Agent")
        let tab = try await driveTab(session)
        var fields: [AgentFillField] = []
        for (name, value) in [("First", "one"), ("Second", "two"), ("Third", "three"), ("Fourth", "four")] {
            fields.append(AgentFillField(ref: AgentRef(rawValue: try await driveRef("textbox", name, in: tab)), value: value))
        }
        var seen = 0
        AgentDriveGuard.beforeCheck = { checkpoint, _ in
            guard checkpoint == "fill.field" else { return }
            seen += 1
            if seen == 3 { session.stop() }
        }
        var fill = driveStep(.fill, tab: tab)
        fill.fields = fields
        await expectFailure(performTask(session, fill), .paused)
        try await Task.sleep(for: .milliseconds(600))
        var values: [String] = []
        for name in ["f1", "f2", "f3", "f4"] {
            values.append(try await pageString(tab, "document.querySelector('[name=\(name)]').value") ?? "?")
        }
        XCTAssertEqual(values, ["one", "two", "", ""])
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/agents/drive/sent"), 0)
    }

    /// An MCP-style cancellation of the caller ends a `wait`'s inner work: no page call after the cancel.
    func testCallerCancellationEndsAWaitsPageCalls() async throws {
        realDriverRig()
        let session = try await openAgentSession("Cancel Agent")
        let tab = try await driveTab(session)
        var wait = driveStep(.wait, tab: tab)
        wait.wait = AgentWaitCondition(kind: .text, value: "Never on this page")
        wait.timeout = 20
        let call = performTask(session, wait)
        try await Task.sleep(for: .milliseconds(400))
        call.cancel()
        await expectFailure(call, .cancelled)
        try await Task.sleep(for: .milliseconds(100))
        let calls = AgentDriver.shared.pageCallCount
        try await Task.sleep(for: .milliseconds(1_500))
        XCTAssertEqual(AgentDriver.shared.pageCallCount, calls, "the wait's page calls stopped with the caller")
    }

    // MARK: Real input reaches every tab of a session (#1650)

    func outText(_ tab: WebKitTab) async throws -> String {
        try await pageString(tab, "document.getElementById('out').textContent") ?? ""
    }

    /// Two sessions in the agent window, alternating: each one's tab is hosted (selected) before its real input.
    func testTwoSessionsActInTheAgentWindowInTurn() async throws {
        realDriverRig()
        let first = try await openAgentSession("Claude Code")
        let second = try await openAgentSession("Codex")
        let tabA = try await driveTab(first)
        let tabB = try await driveTab(second)
        XCTAssertNil(tabA.webView?.window, "B's tab took the agent window's selection")
        let changeA = try await driveRef("button", "Change", in: tabA)
        let changeB = try await driveRef("button", "Change", in: tabB)
        _ = try await first.perform(driveStep(.click, tab: tabA, ref: changeA))
        let outA = try await outText(tabA)
        XCTAssertTrue(outA.hasPrefix("changed"), outA)
        _ = try await second.perform(driveStep(.click, tab: tabB, ref: changeB))
        let outB = try await outText(tabB)
        XCTAssertTrue(outB.hasPrefix("changed"), outB)
        let query = try await driveRef("textbox", "Query", in: tabA)
        _ = try await first.perform(driveStep(.type, tab: tabA, ref: query, text: "abc"))
        let value = try await pageString(tabA, "document.querySelector('[name=q]').value")
        XCTAssertEqual(value, "abc")
        XCTAssertGreaterThanOrEqual(AgentDriver.shared.hostedForInput, 2)
        let agentKey = try agentWindow().isKeyWindow
        XCTAssertFalse(agentKey, "the agent window never became key")
    }

    /// One session with two tabs (`navigate newTab`) acts on the older one.
    func testNewTabSessionActsOnItsOlderTab() async throws {
        realDriverRig()
        let session = try await openAgentSession("Claude Code")
        let older = try await driveTab(session)
        let newer = try await navigateAgent(session, "/agents/drive", newTab: true)
        _ = await waitUntil(timeout: 8) { newer.state.title == "Drive" }
        XCTAssertNotIdentical(older, newer)
        let change = try await driveRef("button", "Change", in: older)
        _ = try await session.perform(driveStep(.click, tab: older, ref: change))
        let out = try await outText(older)
        XCTAssertTrue(out.hasPrefix("changed"), out)
        var tabKey = driveStep(.key, tab: older)
        tabKey.key = "Tab"
        _ = try await session.perform(tabKey)
    }

    /// (2026-12-23) A call without a tab goes to the tab used or opened last, not always to the newest one.
    func testACallWithoutATabGoesWhereTheAgentWorksNow() async throws {
        realDriverRig()
        let session = try await openAgentSession("Claude Code")
        let older = try await driveTab(session)
        let newer = try await navigateAgent(session, "/agents/drive", newTab: true)
        _ = await waitUntil(timeout: 8) { newer.state.title == "Drive" }
        func change() async throws {
            var click = AgentStep(tool: .click)
            click.ref = "button \"Change\""
            _ = try await session.perform(click)
        }
        try await change()
        var said = [try await outText(older), try await outText(newer)]
        XCTAssertFalse(said[0].hasPrefix("changed"), "the tab opened last")
        XCTAssertTrue(said[1].hasPrefix("changed"), said[1])
        _ = try await session.perform(driveStep(.read, tab: older))
        try await change()
        said = [try await outText(older), try await outText(newer)]
        XCTAssertTrue(said[0].hasPrefix("changed"), "the tab used last: \(said[0])")

        // A name that isn't there: the next try is meant for the same tab. An address without a tab goes there too.
        var wrong = driveStep(.click, tab: newer)
        wrong.ref = "button \"Nowhere\""
        await expectAgentError(.staleRef) { _ = try await session.perform(wrong) }
        let same = try await session.navigate(fixtureURL("/agents/page").absoluteString, tab: nil, newTab: false)
        XCTAssertFalse(same.effect.contains("new tab"), same.effect)
        XCTAssertEqual([older.state.url?.path(), newer.state.url?.path()], ["/agents/drive", "/agents/page"])
        _ = try await session.perform(driveStep(.read, tab: older))
        let opened = try await session.navigate(fixtureURL("/agents/drive").absoluteString, tab: nil, newTab: true)
        let third = try XCTUnwrap(session.liveTabs.last)
        // (2026-12-24) What opened a tab beside another says how to go back, before the page's own title.
        XCTAssertTrue(opened.effect.contains(" in a new tab, \(AgentTabID(third.id)) (the tab before it: \(AgentTabID(older.id)))"), opened.effect)
        let title = try XCTUnwrap(opened.effect.range(of: " → \"")), beside = try XCTUnwrap(opened.effect.range(of: " in a new tab"))
        XCTAssertLessThan(beside.lowerBound, title.lowerBound, "Aere's own words, outside the page's")
        AereAppController.shared.openWorkspaces.first { $0.items[third.id] != nil }?.closeItem(third.id)
        let closed = await waitUntil { session.liveTabs.count == 2 }
        XCTAssertTrue(closed)
        _ = try await session.navigate(fixtureURL("/agents/page").absoluteString, tab: nil, newTab: false)
        XCTAssertEqual(older.state.url?.path(), "/agents/page", "back to the tab before the one that closed, not the newest")
    }

    /// A signed-in session's tab (the user's profile, never selected in the user's window) acts with the monitor off:
    /// it is hosted off screen and the user's window keeps its selection.
    func testSignedInTabActsWithTheMonitorOff() async throws {
        realDriverRig()
        AereSettings.shared.setAgentsUseSignedInSessions(true, consentAt: Date())
        addTeardownBlock { @MainActor in AereSettings.shared.setAgentsUseSignedInSessions(false) }
        XCTAssertFalse(AgentMonitorController.shared.isAllowed, "the monitor is off")
        let userWindow = try browser
        let selectedBefore = userWindow.selectedItemID
        let session = try await openAgentSession("Claude Code")
        XCTAssertTrue(session.usesSignedInSessions)
        let tab = try await driveTab(session)
        XCTAssertNil(agentWindowController, "no agent window for a signed-in session")
        let change = try await driveRef("button", "Change", in: tab)
        _ = try await session.perform(driveStep(.click, tab: tab, ref: change))
        let out = try await outText(tab)
        XCTAssertTrue(out.hasPrefix("changed"), out)
        XCTAssertGreaterThan(AgentOffscreenHost.shared.hostCount, 0, "hosted off screen")
        XCTAssertEqual(userWindow.selectedItemID, selectedBefore, "the user's window kept its selection")
        XCTAssertFalse(AgentOffscreenHost.shared.window?.isKeyWindow ?? false)
    }

    // MARK: Calls queued behind a grant question end with Stop (#1651)

    /// Two calls need act on one origin: Stop while the card is up ends both, no second card, no grant for the new task.
    func testStopEndsCallsQueuedBehindTheSameCard() async throws {
        _ = realRig()
        let session = try await openAgentSession()
        let tab = try await formTab(session, level: .read)
        let one = performTask(session, agentStep(.click, ref: "b1"))
        let two = performTask(session, agentStep(.click, ref: "b1"))
        _ = try await waitForCard()
        XCTAssertEqual(safety.presenter.shownCount, 1)
        session.stop()
        await expectFailure(one, .paused)
        await expectFailure(two, .paused)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(safety.presenter.shownCount, 1, "no second card after Stop")
        XCTAssertNil(safety.presenter.shownCard)
        XCTAssertNil(safety.grants.coverage(origin: originA, needed: .act, session: session))
        XCTAssertNotEqual(tab.state.title, "clicked")
    }

    /// Two navigations to an origin not yet open: Stop while the card is up opens no tab and loads nothing.
    func testStopEndsQueuedNavigationsWithoutOpeningATab() async throws {
        _ = realRig()
        let session = try await openAgentSession()
        _ = try await formTab(session, level: .read)
        let tabsBefore = session.liveTabs.count
        let one = navigateTask(session, urlB("/safety/other").absoluteString)
        let two = navigateTask(session, urlB("/safety/other").absoluteString)
        _ = try await waitForCard()
        session.stop()
        await expectFailure(one, .paused)
        await expectFailure(two, .paused)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(safety.presenter.shownCount, 1, "no second card after Stop")
        XCTAssertEqual(session.liveTabs.count, tabsBefore, "no tab opened")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/safety/other", origin: .secondary), 0)
    }
}

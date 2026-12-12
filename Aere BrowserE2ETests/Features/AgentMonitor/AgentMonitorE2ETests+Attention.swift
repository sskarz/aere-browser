@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18b, stream attention) Real sessions, real agent tabs, the real safety checker and its guarded grant card feeding
/// `AgentMonitorCenter`; the tab-row dot, the Dock badge and the system notification (recording seam) follow.
extension AgentMonitorE2ETests {
    // MARK: Helpers

    var originA: String { AgentOrigin.string(of: fixtureServer.primaryBaseURL)! }
    var originB: String { AgentOrigin.string(of: fixtureServer.secondaryBaseURL)! }

    /// Pages, the fake driver (describes refs from the real DOM), real sessions and safety, Agents on, a short card guard.
    @discardableResult
    func attentionRig(guardDelay: TimeInterval = 0.05, fakeDriver: Bool = true) -> FakeAgentDriver {
        let b = originB
        fixtureServer.registerRoute("/att/page") { _ in
            .html("""
            <!doctype html><html><head><title>Att Page</title></head><body>
            <button data-ref="b7" style="width:200px;height:60px" onclick="document.title='Clicked'">Sign in</button>
            <a data-ref="dl" href="/att/file.bin">download</a>
            <input data-ref="t1" type="text"><input data-ref="p1" type="password">
            </body></html>
            """)
        }
        fixtureServer.registerRoute("/att/other") { _ in
            .html("<!doctype html><html><head><title>Att Other</title></head><body>other</body></html>")
        }
        fixtureServer.registerRoute("/att/file.bin") { _ in
            LocalHTTPFixtureServer.HTTPResponse(contentType: "application/octet-stream",
                                                headers: ["Content-Disposition": "attachment; filename=\"att.bin\""],
                                                body: Data("binary".utf8))
        }
        fixtureServer.registerRoute("/checkout") { _ in
            .html("<!doctype html><html><head><title>Att Checkout</title></head><body>pay</body></html>")
        }
        _ = b
        AgentSessionManager.resetForTests()
        AgentSafety.resetForTests()
        let fake = FakeAgentDriver()
        let savedDriver = AgentServices.shared.driver
        if fakeDriver { AgentServices.shared.driver = fake }
        addTeardownBlock { @MainActor in
            AgentServices.shared.driver = savedDriver
            AgentSafety.leaseSeconds = 30
            AgentSafety.resetForTests()
        }
        AereSettings.shared.setAgentsEnabled(true)
        AgentGrantCardView.answerGuardDelay = guardDelay
        return fake
    }

    func openAttentionSession(_ name: String = "Claude Code") async throws -> AgentSession {
        let provider = try XCTUnwrap(AgentServices.shared.sessions, "sessions are installed")
        let handle = try await provider.openSession(for: .test(name))
        return try XCTUnwrap(handle as? AgentSession)
    }

    func grant(_ origin: String, _ level: AgentGrantLevel = .act, to session: AgentSession) {
        AgentSafety.shared!.grants.add(origin: origin, level: level, scope: .session, session: session)
    }

    /// Opens a new agent tab on `path` (origin A, granted) and returns it.
    func attentionTab(_ session: AgentSession, _ path: String = "/att/page") async throws -> WebKitTab {
        grant(originA, to: session)
        _ = try await session.navigate(fixtureURL(path).absoluteString, tab: nil, newTab: true)
        let tab = try XCTUnwrap(session.liveTabs.last)
        _ = await waitUntil(timeout: 8) { !tab.state.title.isEmpty }
        return tab
    }

    func entry(_ session: AgentSession) -> AgentMonitorEntry? { AgentMonitorCenter.shared.entry(for: session.id) }

    var recording: RecordingAgentAttentionSystem {
        get throws { try XCTUnwrap(AgentAttentionSignals.system as? RecordingAgentAttentionSystem, "tests use the recording system") }
    }

    func step(_ tool: AgentTool, ref: String? = nil, text: String? = nil) -> AgentStep {
        var step = AgentStep(tool: tool)
        step.ref = ref.map { AgentRef(rawValue: $0) }
        step.text = text
        return step
    }

    func waitForGrantCard(timeout: TimeInterval = 8) async throws -> AgentGrantCardView {
        let presenter = AgentSafety.shared!.presenter
        _ = await waitUntil(timeout: timeout) { presenter.shownCard != nil }
        return try XCTUnwrap(presenter.shownCard, "the grant card appears")
    }

    /// A real press on a card button: the window must hit-test the button at its centre (after the card's guard).
    func pressGrantCard(_ identifier: String, afterGuard: TimeInterval = 0.15) async throws {
        let identifier = ["aere.agentGrant.read", "aere.agentGrant.act"].contains(identifier) ? "aere.agentGrant.allow" : identifier
        let card = try await waitForGrantCard()
        try await Task.sleep(for: .seconds(afterGuard))
        let window = try XCTUnwrap(card.window)
        let button = try XCTUnwrap(driver.findViews(identifier: identifier, in: window).first as? NSControl, "no \(identifier)")
        window.layoutIfNeeded()
        let point = window.contentView?.superview?.convert(windowCenter(of: button), from: nil) ?? .zero
        XCTAssertTrue(window.contentView?.hitTest(point) === button, "\(identifier) is what the window hits at its centre")
        button.performClick(nil)
    }

    /// The agent window's visible red dot views for the session's tab rows.
    func rowDots() -> [NSView] {
        guard let window = AgentSessionManager.shared.windows.controllers.first?.window else { return [] }
        return driver.findViews(identifier: AgentAttentionRowDot.identifierValue, in: window).filter { !$0.isHidden }
    }

    func needsYou(_ entry: AgentMonitorEntry?) -> AgentNeedsYou? {
        if case .needsYou(let need)? = entry?.state { return need }
        return nil
    }

    func stepAsync(_ session: AgentSession, _ step: AgentStep) -> Task<AgentToolResult, Error> {
        Task { @MainActor in try await session.perform(step) }
    }

    // MARK: working + captions

    /// No entry (and no timer) until the task's first call; then one entry per step with a plain caption, the tab, the
    /// agent's name and colour; typed text never reaches it.
    func testWorkingEntryAndCaptionsFollowEachStep() async throws {
        let fake = attentionRig()
        XCTAssertFalse(AgentMonitorCenter.shared.hasEntries)
        XCTAssertEqual(AgentAttentionModel.shared.timerCount, 0)
        let session = try await openAttentionSession("Claude Code")
        XCTAssertNil(entry(session), "opening a session shows nothing yet")
        XCTAssertFalse(AgentAttentionModel.shared.hasState)

        let tab = try await attentionTab(session)
        var current = try XCTUnwrap(entry(session))
        XCTAssertEqual(current.state, .working)
        XCTAssertEqual(current.agentName, "Claude Code")
        XCTAssertEqual(current.colorHex, session.colorHex)
        XCTAssertEqual(current.tabID, tab.id)
        XCTAssertEqual(current.caption, "Opening 127.0.0.1")
        XCTAssertFalse(current.isPaused)
        let started = current.startedAt

        let expected: [(AgentStep, String)] = [
            (step(.read), "Reading the page"),
            (step(.click, ref: "b7"), "Clicking"),
            (step(.type, ref: "t1", text: "my-secret-search-text"), "Typing into a field"),
            (step(.scroll), "Scrolling"),
            (step(.screenshot), "Looking at the page"),
        ]
        for (item, caption) in expected {
            fake.holdsSeconds = 0.4
            let task = stepAsync(session, item)
            _ = await waitUntil(timeout: 3) { self.entry(session)?.caption == caption }
            current = try XCTUnwrap(entry(session))
            XCTAssertEqual(current.caption, caption, "while \(item.tool) runs")
            XCTAssertEqual(current.state, .working)
            XCTAssertFalse(current.caption.contains("secret"))
            _ = try await task.value
        }
        fake.holdsSeconds = 0
        XCTAssertEqual(entry(session)?.startedAt, started, "one task, one start")
        XCTAssertEqual(entry(session)?.tabID, tab.id)
        XCTAssertFalse(fake.typedTexts.isEmpty)
        XCTAssertFalse(AgentMonitorCenter.shared.entries.contains { $0.caption.contains("secret") })

        // The user taking over shows on the entry.
        session.takeOver(tab.id)
        XCTAssertEqual(entry(session)?.isPaused, true)
        session.giveBack(tab.id)
        XCTAssertEqual(entry(session)?.isPaused, false)
    }

    /// The caption names the control the agent clicks when the snapshot it read has a name for it (real driver).
    func testClickCaptionUsesTheRefsNameFromTheRealDriversSnapshot() async throws {
        attentionRig(fakeDriver: false)
        XCTAssertTrue(AgentServices.shared.driver is AgentDriver, "the real driver is installed")
        let session = try await openAttentionSession()
        let tab = try await attentionTab(session)
        let read = try await session.perform(step(.read, ref: nil))
        guard case .snapshot(let snapshot) = read else { return XCTFail("a snapshot") }
        let pattern = try NSRegularExpression(pattern: #"(?m)^[ +]*([a-z]+\d+) button "Sign in""#)
        let match = try XCTUnwrap(pattern.firstMatch(in: snapshot.text, range: NSRange(snapshot.text.startIndex..., in: snapshot.text)),
                                  snapshot.text)
        let ref = String(snapshot.text[try XCTUnwrap(Range(match.range(at: 1), in: snapshot.text))])
        _ = try await session.perform(step(.click, ref: ref))
        XCTAssertEqual(entry(session)?.caption, "Clicking “Sign in”")
        XCTAssertEqual(AgentAttentionCaption.name(of: "b9", in: "  b9 link \"A \\\"quoted\\\" name\" x"), "A \\\"quoted\\\" name")
        _ = tab
    }

    // MARK: needs you: grant card

    /// A navigation of an agent tab to an ungranted origin shows the card: the entry says "Needs you: allow <host>?", the
    /// tab's row has the red dot, the Dock badge is 1 and a notification is recorded (Aere not in front); a real press on
    /// the card's button brings the entry back to working and everything clears.
    func testGrantCardNeedsYouThenWorkingAfterARealPress() async throws {
        attentionRig()
        AgentAttentionSignals.isAppActive = { false }
        let session = try await openAttentionSession("Claude Code")
        let tab = try await attentionTab(session)
        XCTAssertEqual(entry(session)?.state, .working)
        XCTAssertTrue(rowDots().isEmpty)
        let system = try recording
        XCTAssertNil(system.badge)

        let task = Task { @MainActor in try await session.navigate(self.fixtureURL("/att/other", secondary: true).absoluteString, tab: AgentTabID(tab.id), newTab: false) }
        _ = try await waitForGrantCard()
        let host = AgentOrigin.display(originB)
        let need = try XCTUnwrap(needsYou(entry(session)), "needs you while the card is up: \(String(describing: entry(session)))")
        XCTAssertEqual(need.kind, .grant)
        XCTAssertEqual(need.note, "Needs you: allow \(host)?")
        XCTAssertLessThanOrEqual(need.note.count, 60)
        XCTAssertEqual(entry(session)?.caption, "Opening localhost")
        XCTAssertEqual(rowDots().count, 1, "the row of the agent tab has the red dot")
        XCTAssertEqual(system.badge, "1")
        XCTAssertEqual(system.posted.count, 1)
        XCTAssertEqual(system.posted.first?.title, "Claude Code needs you")
        XCTAssertEqual(system.posted.first?.body, need.note)
        XCTAssertEqual(system.current.count, 1)

        try await pressGrantCard("aere.agentGrant.read")
        _ = try await task.value
        XCTAssertEqual(entry(session)?.state, .working)
        XCTAssertTrue(rowDots().isEmpty, "the dot goes when the card is answered")
        XCTAssertNil(system.badge)
        XCTAssertTrue(system.current.isEmpty, "the notification is removed when the state clears")
        XCTAssertEqual(system.removals.count, 1)
        XCTAssertEqual(system.posted.count, 1, "once per transition")
    }

    /// Aere in front: the same transition sets the badge and the dot but posts no notification.
    func testNoNotificationWhileAereIsInFront() async throws {
        attentionRig()
        AgentAttentionSignals.isAppActive = { true }
        let session = try await openAttentionSession()
        let tab = try await attentionTab(session)
        let task = Task { @MainActor in try await session.navigate(self.fixtureURL("/att/other", secondary: true).absoluteString, tab: AgentTabID(tab.id), newTab: false) }
        _ = try await waitForGrantCard()
        let system = try recording
        XCTAssertEqual(system.badge, "1")
        XCTAssertTrue(system.posted.isEmpty)
        XCTAssertEqual(rowDots().count, 1)
        try await pressGrantCard("aere.agentGrant.deny")
        await expectNotGranted(task)
        XCTAssertNil(system.badge)
        XCTAssertEqual(entry(session)?.state, .working, "a refusal is the agent's to handle")
    }

    func expectNotGranted(_ task: Task<AgentActionReply, Error>, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await task.value
            XCTFail("expected a refusal", file: file, line: line)
        } catch let error as AgentError {
            XCTAssertEqual(error.code, .notGranted, "\(error)", file: file, line: line)
        } catch { XCTFail("\(error)", file: file, line: line) }
    }

    /// The card's real 0.5 s guard: a press right away does nothing, and the entry keeps asking.
    func testCardGuardKeepsTheEntryWaitingUntilAnAnswer() async throws {
        attentionRig(guardDelay: 0.5)
        let session = try await openAttentionSession()
        let tab = try await attentionTab(session)
        let task = Task { @MainActor in try await session.navigate(self.fixtureURL("/att/other", secondary: true).absoluteString, tab: AgentTabID(tab.id), newTab: false) }
        let card = try await waitForGrantCard()
        let button = try XCTUnwrap(driver.findViews(identifier: "aere.agentGrant.allow", in: try XCTUnwrap(card.window)).first as? NSControl)
        button.performClick(nil)  // inside the guard
        XCTAssertNotNil(needsYou(entry(session)), "still waiting after an early press")
        try await pressGrantCard("aere.agentGrant.read", afterGuard: 0.6)
        _ = try await task.value
        XCTAssertEqual(entry(session)?.state, .working)
    }

    // MARK: needs you: handoff, fields, download, consent

    /// `handoff` → needs you (log in or solve the check); the chip's Give back brings it back to working.
    func testHandoffNeedsYouUntilTheUserGivesBack() async throws {
        attentionRig()
        AgentAttentionSignals.isAppActive = { false }
        let session = try await openAttentionSession("Claude Code")
        let tab = try await attentionTab(session)
        _ = try await session.perform(step(.handoff))
        let need = try XCTUnwrap(needsYou(entry(session)))
        XCTAssertEqual(need.kind, .handoff)
        XCTAssertEqual(need.note, "Needs you: log in or solve the check")
        XCTAssertEqual(entry(session)?.isPaused, true)
        XCTAssertEqual(rowDots().count, 1)
        let system = try recording
        XCTAssertEqual(system.badge, "1")
        XCTAssertEqual(system.posted.last?.body, need.note)

        let window = try XCTUnwrap(AgentSessionManager.shared.windows.controllers.first?.window)
        _ = await waitUntil(timeout: 3) { !self.driver.findViews(identifier: "aere.agentGiveBack", in: window).isEmpty }
        XCTAssertTrue(driver.pressElement(identifier: "aere.agentGiveBack", in: window), "the chip's Give back")
        XCTAssertEqual(entry(session)?.state, .working)
        XCTAssertEqual(entry(session)?.isPaused, false)
        XCTAssertTrue(rowDots().isEmpty)
        XCTAssertNil(system.badge)
        XCTAssertTrue(system.current.isEmpty)
        _ = tab
    }

    /// Typing into a password field is refused: needs you (blocked field) until the next step succeeds.
    func testBlockedPasswordFieldNeedsYouUntilTheNextStepSucceeds() async throws {
        attentionRig()
        let session = try await openAttentionSession()
        _ = try await attentionTab(session)
        do {
            _ = try await session.perform(step(.type, ref: "p1", text: "hunter2"))
            XCTFail("typing into a password field is refused")
        } catch let error as AgentError {
            XCTAssertEqual(error.code, .blocked)
        }
        let need = try XCTUnwrap(needsYou(entry(session)))
        XCTAssertEqual(need.kind, .blockedField)
        XCTAssertLessThanOrEqual(need.note.count, 60)
        XCTAssertFalse(need.note.contains("hunter2"))
        XCTAssertEqual(rowDots().count, 1)
        XCTAssertEqual(try recording.badge, "1")
        _ = try await session.perform(step(.read))
        XCTAssertEqual(entry(session)?.state, .working)
        XCTAssertNil(try recording.badge)
    }

    /// A download from the page asks the user: needs you (download), working again after the card's answer.
    func testDownloadAskNeedsYou() async throws {
        let fake = attentionRig()
        let session = try await openAttentionSession()
        _ = try await attentionTab(session)
        _ = try await session.perform(step(.click, ref: "dl"))
        _ = try await waitForGrantCard()
        let need = try XCTUnwrap(needsYou(entry(session)))
        XCTAssertEqual(need.kind, .download)
        XCTAssertTrue(need.note.hasPrefix("Needs you: allow a download"), need.note)
        XCTAssertLessThanOrEqual(need.note.count, 60)
        try await pressGrantCard("aere.agentGrant.deny")
        _ = await waitUntil(timeout: 3) { self.needsYou(self.entry(session)) == nil }
        XCTAssertEqual(entry(session)?.state, .working)
        XCTAssertTrue(fake.calls.contains("click dl"))
    }

    /// A refused checkout page: needs you (consent) until the next step succeeds.
    func testRefusedPaymentPageNeedsYouAsConsent() async throws {
        attentionRig()
        let session = try await openAttentionSession()
        let tab = try await attentionTab(session)
        do {
            _ = try await session.navigate(fixtureURL("/checkout").absoluteString, tab: AgentTabID(tab.id), newTab: false)
            XCTFail("a checkout page is a hard block")
        } catch let error as AgentError {
            XCTAssertEqual(error.code, .blocked)
        }
        let need = try XCTUnwrap(needsYou(entry(session)))
        XCTAssertEqual(need.kind, .consent)
        XCTAssertEqual(rowDots().count, 1)
        _ = try await session.perform(step(.read))
        XCTAssertEqual(entry(session)?.state, .working)
    }

    // MARK: done, failed, stop

    /// Closing the session after successful calls: done, removed after the delay; with nothing left, no timer runs.
    func testClosingTheSessionIsDoneThenRemoved() async throws {
        attentionRig()
        AgentAttentionModel.doneRemovalDelay = 0.5
        let session = try await openAttentionSession()
        _ = try await attentionTab(session)
        _ = try await session.perform(step(.read))
        AgentSessionManager.shared.closeSession(session.id)
        XCTAssertEqual(entry(session)?.state, .done)
        let removed = await waitUntil(timeout: 4) { self.entry(session) == nil }
        XCTAssertTrue(removed, "removed after the token delay")
        XCTAssertFalse(AgentMonitorCenter.shared.hasEntries)
        XCTAssertEqual(AgentAttentionModel.shared.timerCount, 0)
    }

    /// A task that goes quiet (nothing in flight, no call for the idle delay) is done too.
    func testAnIdleTaskIsDone() async throws {
        attentionRig()
        AgentAttentionModel.idleDoneDelay = 0.4
        AgentAttentionModel.doneRemovalDelay = 0.4
        let session = try await openAttentionSession()
        _ = try await attentionTab(session)
        XCTAssertEqual(entry(session)?.state, .working)
        let done = await waitUntil(timeout: 4) { self.entry(session)?.state == .done }
        XCTAssertTrue(done)
        // A new call starts a new task.
        AgentAttentionModel.idleDoneDelay = 90
        _ = try await session.perform(step(.read))
        XCTAssertEqual(entry(session)?.state, .working)
    }

    /// The session ending in the middle of a call is a failure with a reason; a new call starts a new task.
    func testASessionEndingMidCallFails() async throws {
        let fake = attentionRig()
        AgentAttentionModel.failedRemovalDelay = 0.6
        let session = try await openAttentionSession()
        _ = try await attentionTab(session)
        fake.holdsSeconds = 5
        let task = stepAsync(session, step(.read))
        _ = await waitUntil(timeout: 3) { fake.calls.last == "read" }
        AgentSessionManager.shared.closeSession(session.id)
        guard case .failed(let reason)? = entry(session)?.state else { return XCTFail("failed: \(String(describing: entry(session)))") }
        XCTAssertEqual(reason, "The connection ended mid-task.")
        _ = try? await task.value
        let gone = await waitUntil(timeout: 4) { self.entry(session) == nil }
        XCTAssertTrue(gone)
    }

    /// An internal error (the driver can't attach) fails the entry with the one-line reason; the next call is a new task.
    func testAnInternalErrorFailsTheEntryAndANewCallRestarts() async throws {
        let fake = attentionRig()
        let session = try await openAttentionSession()
        grant(originA, to: session)
        fake.attachError = AgentError(code: .internalError, message: "The driver couldn't attach: boom.", nextStep: nil)
        do {
            _ = try await session.navigate(fixtureURL("/att/page").absoluteString, tab: nil, newTab: true)
            XCTFail("attach fails")
        } catch {}
        guard case .failed(let reason)? = entry(session)?.state else { return XCTFail("failed: \(String(describing: entry(session)))") }
        XCTAssertTrue(reason.contains("boom"), reason)
        XCTAssertFalse(reason.contains("\n"))
        fake.attachError = nil
        _ = try await session.navigate(fixtureURL("/att/page").absoluteString, tab: nil, newTab: true)
        XCTAssertEqual(entry(session)?.state, .working, "a new task replaces the failure")
    }

    /// The user's Stop removes the entry at once (no tick, no failure), also in the middle of a call and while a card
    /// waits; a retried call on the stopped tab shows nothing.
    func testStopRemovesTheEntryAtOnce() async throws {
        let fake = attentionRig()
        AgentAttentionSignals.isAppActive = { false }
        let session = try await openAttentionSession()
        let tab = try await attentionTab(session)
        fake.holdsSeconds = 5
        let task = stepAsync(session, step(.read))
        _ = await waitUntil(timeout: 3) { fake.calls.last == "read" }
        XCTAssertNotNil(entry(session))
        let window = try XCTUnwrap(AgentSessionManager.shared.windows.controllers.first?.window)
        XCTAssertTrue(driver.pressElement(identifier: "aere.agentStop", in: window), "the chip's Stop")
        XCTAssertNil(entry(session), "gone at once")
        _ = try? await task.value
        XCTAssertNil(entry(session), "the cancelled call doesn't bring it back")
        fake.holdsSeconds = 0
        do { _ = try await session.perform(step(.read)); XCTFail("the tab is paused") } catch {}
        XCTAssertNil(entry(session), "a refused retry on the stopped tab shows nothing")
        XCTAssertEqual(AgentAttentionModel.shared.timerCount, 0)
        _ = tab
    }

    /// Stop while the grant card is up: the entry, the dot, the badge and the notification all go.
    func testStopWhileTheCardWaitsClearsEverything() async throws {
        attentionRig()
        AgentAttentionSignals.isAppActive = { false }
        let session = try await openAttentionSession()
        let tab = try await attentionTab(session)
        let task = Task { @MainActor in try await session.navigate(self.fixtureURL("/att/other", secondary: true).absoluteString, tab: AgentTabID(tab.id), newTab: false) }
        _ = try await waitForGrantCard()
        XCTAssertEqual(try recording.badge, "1")
        session.stop()
        XCTAssertNil(entry(session))
        _ = try? await task.value
        XCTAssertNil(try recording.badge)
        XCTAssertTrue(try recording.current.isEmpty)
        XCTAssertTrue(rowDots().isEmpty)
    }

    /// Switching Agents off ends every entry at once (no tick: nothing runs any more).
    func testSwitchingAgentsOffRemovesEntries() async throws {
        attentionRig()
        let session = try await openAttentionSession()
        _ = try await attentionTab(session)
        XCTAssertNotNil(entry(session))
        AereSettings.shared.setAgentsEnabled(false)
        let gone = await waitUntil(timeout: 3) { !AgentMonitorCenter.shared.hasEntries }
        XCTAssertTrue(gone)
        XCTAssertEqual(AgentAttentionModel.shared.timerCount, 0)
    }

    /// Two sessions: independent entries; the badge counts the ones that need the user.
    func testTwoSessionsKeepSeparateEntriesAndTheBadgeCounts() async throws {
        let fake = attentionRig()
        _ = fake
        let first = try await openAttentionSession("Claude Code")
        let second = try await openAttentionSession("Codex")
        let tabA = try await attentionTab(first)
        _ = try await attentionTab(second)
        XCTAssertEqual(AgentMonitorCenter.shared.entries.count, 2)
        XCTAssertNotEqual(entry(first)?.colorHex, entry(second)?.colorHex)
        _ = try await first.perform(step(.handoff))
        XCTAssertEqual(try recording.badge, "1")
        _ = try await second.perform(step(.handoff))
        XCTAssertEqual(try recording.badge, "2")
        first.giveBack(tabA.id)
        XCTAssertEqual(try recording.badge, "1")
        XCTAssertEqual(entry(first)?.state, .working)
        XCTAssertNotNil(needsYou(entry(second)))
    }
}

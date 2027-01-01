@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18 Phase 2, grants-enforcement) Grants: the guarded card, scopes, folder grants that persist and expire, act
/// implying read, private windows, hard-blocked pages and fields, frames, watch mode.
extension AgentSafetyE2ETests {
    // MARK: Helpers

    func expectAgentError(_ code: AgentError.Code, containing: String? = nil, file: StaticString = #filePath, line: UInt = #line,
                          _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("expected \(code) but nothing was thrown", file: file, line: line)
        } catch let error as AgentError {
            XCTAssertEqual(error.code, code, "\(error)", file: file, line: line)
            if let containing { XCTAssertTrue(error.description.localizedCaseInsensitiveContains(containing), "\(error)", file: file, line: line) }
        } catch {
            XCTFail("unexpected error \(error)", file: file, line: line)
        }
    }

    func navigationTask(_ url: URL, _ rig: SafetyRig?, session: SafetyFakeSession) -> Task<AgentAuthorization, Error> {
        let tab = rig?.tab
        return Task { @MainActor in try await self.safety.authorizeNavigation(to: url, in: tab, session: session) }
    }

    func authorizeTask(_ step: AgentStep, _ rig: SafetyRig) -> Task<AgentAuthorization, Error> {
        Task { @MainActor in try await self.safety.authorize(step, on: rig.tab, session: rig.session) }
    }

    func step(_ tool: AgentTool, ref: AgentRef? = nil, text: String? = nil) -> AgentStep {
        var step = AgentStep(tool: tool)
        step.ref = ref
        step.text = text
        return step
    }

    // MARK: Scopes

    /// once is spent by the first call it allows; task ends with `taskDidEnd` (or a new task id); session with
    /// `sessionDidEnd`. Every answer is a real click on the card.
    func testGrantScopesOnceTaskSession() async throws {
        let session = try startSafety()
        let rig = try await makeRig(urlA("/safety/home"), session: session)
        let target = urlB("/safety/other")

        // Once.
        var task = navigationTask(target, rig, session: session)
        try await answerCard("aere.agentGrant.read", scope: "once")
        var auth = try await task.value
        XCTAssertEqual(auth, AgentAuthorization(origin: originB, level: .read, scope: .once))
        XCTAssertEqual(safety.presenter.shownCount, 1)
        task = navigationTask(target, rig, session: session)
        let onceCard = try await waitForCard()
        XCTAssertEqual(safety.presenter.shownCount, 2, "the once grant was spent: the card comes again")
        await waitForCardReady(onceCard)
        try await clickCard("aere.agentGrant.deny")
        await expectAgentError(.notGranted) { _ = try await task.value }

        // This task (the card's default scope: no scope click).
        task = navigationTask(target, rig, session: session)
        try await answerCard("aere.agentGrant.read")
        auth = try await task.value
        XCTAssertEqual(auth.scope, .task)
        XCTAssertEqual(safety.presenter.shownCount, 3)
        // Task grants don't ask again, and read is not act.
        _ = try await safety.authorizeNavigation(to: target, in: rig.tab, session: session)
        XCTAssertEqual(safety.presenter.shownCount, 3)
        // A new task id ends it without anyone saying so.
        session.taskID = UUID()
        task = navigationTask(target, rig, session: session)
        let taskCard = try await waitForCard()
        XCTAssertEqual(safety.presenter.shownCount, 4)
        await waitForCardReady(taskCard)
        try await clickCard("aere.agentGrant.deny")
        await expectAgentError(.notGranted) { _ = try await task.value }

        // This session survives the end of a task.
        task = navigationTask(target, rig, session: session)
        try await answerCard("aere.agentGrant.read", scope: "session")
        auth = try await task.value
        XCTAssertEqual(auth.scope, .session)
        safety.taskDidEnd(session.id)
        _ = try await safety.authorizeNavigation(to: target, in: rig.tab, session: session)
        XCTAssertEqual(safety.presenter.shownCount, 5, "a session grant outlives the task")
        safety.sessionDidEnd(session.id)
        task = navigationTask(target, rig, session: session)
        let sessionCard = try await waitForCard()
        XCTAssertEqual(safety.presenter.shownCount, 6)
        await waitForCardReady(sessionCard)
        try await clickCard("aere.agentGrant.deny")
        await expectAgentError(.notGranted) { _ = try await task.value }

        // A task grant goes with `taskDidEnd`.
        task = navigationTask(target, rig, session: session)
        try await answerCard("aere.agentGrant.read", scope: "task")
        _ = try await task.value
        safety.taskDidEnd(session.id)
        XCTAssertNil(safety.grants.coverage(origin: originB, needed: .read, session: session))
    }

    /// Exact origins: a grant for localhost isn't one for 127.0.0.1, [::1] or another port; act implies read.
    func testExactOriginsAndActImpliesRead() async throws {
        let session = try startSafety()
        preGrant(originB, .act, session: session)
        XCTAssertNotNil(safety.grants.coverage(origin: originB, needed: .read, session: session))
        XCTAssertNotNil(safety.grants.coverage(origin: originB, needed: .act, session: session))
        XCTAssertNil(safety.grants.coverage(origin: originA, needed: .read, session: session))
        XCTAssertNil(safety.grants.coverage(origin: originC, needed: .read, session: session))
        XCTAssertNil(safety.grants.coverage(origin: originB + "0", needed: .read, session: session))
        let auth = try await safety.authorizeNavigation(to: urlB("/safety/other"), in: nil, session: session)
        XCTAssertEqual(auth.origin, originB)
        XCTAssertEqual(safety.presenter.shownCount, 0)
    }

    /// "Always allow" is kept for the site, so the card says that it isn't only for the agent it names; not where there is none.
    func testACardWithAlwaysAllowSaysItIsForEveryAgent() {
        func says(_ question: AgentGrantQuestion, offersAlways: Bool = true) -> Bool {
            AgentGrantCardView(question: question, agentName: "Claude Code", offersAlways: offersAlways).subviews
                .contains { ($0 as? NSTextField)?.stringValue.contains(AgentGrantCardView.alwaysNote) == true }
        }
        XCTAssertTrue(says(.open(origin: originA)) && says(.act(origin: originA)) && says(.userPage(origin: originA)))
        XCTAssertFalse(says(.open(origin: originA), offersAlways: false), "a tab the person lent")
        XCTAssertFalse(says(.upload(origin: originA, file: "/tmp/a.csv")))
    }

    /// Act on an origin with no grant opens the "open" card first; a read-only answer then asks the "act" card, which
    /// has no Read button.
    func testActCardOnlyAfterRead() async throws {
        let session = try startSafety()
        let rig = try await makeRig(urlA("/safety/home"), session: session)
        let click = step(.key, text: nil).with { $0.key = "Enter" }
        var task = authorizeTask(click, rig)
        var card = try await waitForCard()
        XCTAssertEqual(card.question, .open(origin: originA))
        XCTAssertTrue((card.accessibilityValue() as? String)?.hasPrefix("Claude Code wants to open") ?? false, "\(String(describing: card.accessibilityValue()))")
        try await answerCard("aere.agentGrant.read", scope: "session")
        card = try await waitForCardChange(from: card)
        XCTAssertEqual(card.question, .act(origin: originA), "read held, act asked next")
        let window = try XCTUnwrap(card.window)
        XCTAssertEqual(driver.findViews(identifier: "aere.agentGrant.allow", in: window).count, 1)
        XCTAssertEqual(driver.findViews(identifier: "aere.agentGrant.always", in: window).count, 1)
        XCTAssertEqual(driver.findViews(identifier: "aere.agentGrant.deny", in: window).count, 1)
        await waitForCardReady(card)
        try await clickCard("aere.agentGrant.deny")
        await expectAgentError(.notGranted) { _ = try await task.value }
        XCTAssertNotNil(safety.grants.coverage(origin: originA, needed: .read, session: session), "the read answer stands")
        XCTAssertNil(safety.grants.coverage(origin: originA, needed: .act, session: session))

        // Now act: only the act card appears, and Read and act grants it.
        task = authorizeTask(click, rig)
        card = try await waitForCard()
        XCTAssertEqual(card.question, .act(origin: originA))
        try await answerCard("aere.agentGrant.act", scope: "task")
        let auth = try await task.value
        XCTAssertEqual(auth, AgentAuthorization(origin: originA, level: .act, scope: .task))
    }

    func waitForCardChange(from old: AgentGrantCardView) async throws -> AgentGrantCardView {
        _ = await waitUntil(timeout: 5) { self.safety.presenter.shownCard != nil && self.safety.presenter.shownCard !== old }
        return try XCTUnwrap(safety.presenter.shownCard, "the next card never came")
    }

    // MARK: The card's guards

    /// A press in the first half second is ignored (a page can't make the user's click land on a card that just
    /// appeared); a card swapped in under the pointer ignores the press too; no key equivalents, never first responder.
    func testCardIgnoresEarlyPressesAndTakesNoKeys() async throws {
        let session = try startSafety(guardDelay: 0.5)
        let task = navigationTask(urlB("/safety/other"), nil, session: session)
        let first = try await waitForCard()
        let window = try XCTUnwrap(first.window)
        window.layoutIfNeeded()
        saveSnapshot(window: window, "agent-grant-card")
        try await clickCard("aere.agentGrant.read")
        XCTAssertEqual(first.ignoredEarlyPresses, 1)
        XCTAssertTrue(safety.presenter.shownCard === first, "the early press answered nothing")
        XCTAssertFalse(first.acceptsFirstResponder)
        for id in ["aere.agentGrant.allow", "aere.agentGrant.always", "aere.agentGrant.deny"] {
            let button = try XCTUnwrap(driver.findViews(identifier: id, in: window).first as? NSButton)
            XCTAssertEqual(button.keyEquivalent, "", "\(id) has no key equivalent")
            XCTAssertTrue(button.refusesFirstResponder)
        }
        XCTAssertFalse(window.firstResponder is NSButton)
        // A second question queued behind: after the first is answered, its card is new and guarded again.
        let second = navigationTask(urlC("/safety/other"), nil, session: session)
        let queued = await waitUntil(timeout: 3) { self.safety.presenter.pendingCount >= 2 && first.isGuardOver }
        XCTAssertTrue(queued, "the second question queued behind the first and the guard elapsed")
        try await clickCard("aere.agentGrant.deny")
        await expectAgentError(.notGranted) { _ = try await task.value }
        let next = try await waitForCardChange(from: first)
        XCTAssertEqual(next.question, .open(origin: originC))
        try await clickCard("aere.agentGrant.deny")  // the same pointer position, right after the swap
        XCTAssertEqual(next.ignoredEarlyPresses, 1, "a card swapped under the pointer ignores the press")
        XCTAssertTrue(safety.presenter.shownCard === next)
        await waitForCardReady(next)
        try await clickCard("aere.agentGrant.deny")
        await expectAgentError(.notGranted) { _ = try await second.value }
        let awaited1 = await cardIsGone()
        XCTAssertTrue(awaited1)
        // Return and Esc do nothing to a card.
        let third = navigationTask(urlB("/safety/other"), nil, session: session)
        let card = try await waitForCard()
        await waitForCardReady(card)
        for (chars, code) in [("\r", UInt16(36)), ("\u{1b}", UInt16(53))] {
            if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil, characters: chars,
                                            charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) {
                window.sendEvent(event)
            }
        }
        XCTAssertTrue(safety.presenter.shownCard === card, "Return and Esc leave the card alone")
        safety.presenter.cancelAll()
        await expectAgentError(.notGranted) { _ = try await third.value }
    }

    /// (2026-12-23) A page that asks and asks can't keep the agent's question from the person: a full queue drops one of the
    /// page's for it, it goes first, and one tab's page has two waiting at most.
    func testAPagesQuestionsNeverTakeTheAgentsPlace() async throws {
        let session = try startSafety()
        var refused = 0
        func pageAsks(_ number: Int, in tab: WebKitTab?, _ from: AgentGrantPresenter.Asker) {
            safety.presenter.enqueue(.open(origin: "http://page\(number).example"), tab: tab, session: session.id, agent: "Claude Code",
                                     holdsCall: false, from: from) { if $0 == .deny { refused += 1 } }
        }
        // By itself, and while a call works on its tab.
        for from in [AgentGrantPresenter.Asker.page, .pageInCall] {
            refused = 0
            for number in 0..<9 { pageAsks(number, in: nil, from) }
            XCTAssertEqual(safety.presenter.pendingCount, 9)
            XCTAssertEqual(refused, 0)
            let agents = Task { @MainActor in await self.safety.presenter.ask(.open(origin: self.originB), tab: nil, session: session) }
            let isFirst = await waitUntil { self.safety.presenter.shownCard?.question == .open(origin: self.originB) }
            XCTAssertTrue(isFirst, "the agent's question is up at once (\(from))")
            // The one that was up went back in the queue, which already gave one of the page's up.
            XCTAssertEqual(refused, 1, "one of the page's made room (\(from))")
            XCTAssertEqual(safety.presenter.pendingCount, 9)
            try await answerCard("aere.agentGrant.deny")
            let answer = await agents.value
            XCTAssertEqual(answer, .deny)
            XCTAssertEqual(safety.presenter.shownCard?.question, .open(origin: "http://page0.example"), "the page's first comes back")
            safety.presenter.cancelAll()
            XCTAssertEqual(refused, 9, "every question is answered once (\(from))")
        }

        let rig = try await gatedRig(session: session)
        refused = 0
        for number in 0..<3 { pageAsks(number, in: rig.tab, .page) }
        XCTAssertEqual(refused, 1)
        XCTAssertEqual(safety.presenter.pendingCount, AgentGrantPresenter.maxPerPage)
        safety.presenter.cancelAll()
        XCTAssertEqual(refused, 3)
    }

    /// An unanswered card is a deny after the timeout; a full queue refuses; closing the session denies.
    func testCardTimeoutQueueLimitAndSessionEnd() async throws {
        let session = try startSafety()
        AgentGrantPresenter.answerTimeout = 0.4
        let timed = navigationTask(urlB("/safety/other"), nil, session: session)
        _ = try await waitForCard()
        await expectAgentError(.notGranted) { _ = try await timed.value }
        let awaited2 = await cardIsGone()
        XCTAssertTrue(awaited2, "the card went with its timeout")
        AgentGrantPresenter.answerTimeout = 120

        // 1 shown + 8 queued; the 10th is refused at once.
        var tasks: [Task<AgentGrantAnswer, Never>] = []
        for index in 0..<10 {
            let origin = "http://queue\(index).example"
            tasks.append(Task { @MainActor in await self.safety.presenter.ask(.open(origin: origin), tab: nil, session: session) })
        }
        _ = try await waitForCard()
        _ = await waitUntil(timeout: 3) { self.safety.presenter.overflowDenials >= 1 }
        XCTAssertEqual(safety.presenter.overflowDenials, 1)
        XCTAssertEqual(safety.presenter.pendingCount, 9)
        safety.sessionDidEnd(session.id)
        for task in tasks { let answer = await task.value; XCTAssertEqual(answer, .deny) }
        XCTAssertEqual(safety.presenter.pendingCount, 0)
        let awaited3 = await cardIsGone()
        XCTAssertTrue(awaited3)

        // Closing the tab denies too.
        let rig = try await makeRig(urlA("/safety/home"), session: session)
        let task = navigationTask(urlB("/safety/other"), rig, session: session)
        _ = try await waitForCard()
        try browser.closeTab(id: rig.tab.id)
        await expectAgentError(.notGranted) { _ = try await task.value }
    }

    // MARK: Folder grants

    /// Always = a stored grant for the profile with a 30-day expiry; it survives a relaunch, shows in Settings'
    /// reads, expires (and is deleted on read) and can be edited and removed.
    func testFolderGrantPersistsExpiresAndIsEditable() async throws {
        let storage = UUID()
        _ = relaunchSession(storageID: storage)
        var session = try startSafety()
        let rig = try await makeRig(urlA("/safety/home"), session: session)
        let task = navigationTask(urlB("/safety/other"), rig, session: session)
        try await answerCard("aere.agentGrant.read", scope: "always")
        let auth = try await task.value
        XCTAssertEqual(auth.scope, .folder)
        let stored = await safety.storedGrants(profileID: session.profileID)
        XCTAssertEqual(stored.map(\.origin), [originB])
        XCTAssertEqual(stored.first?.level, .read)
        let lifetime = try XCTUnwrap(stored.first?.expiresAt).timeIntervalSinceNow
        XCTAssertEqual(lifetime, 30 * 24 * 3600, accuracy: 120)
        XCTAssertEqual(safety.grantLevel(origin: originB, profileID: session.profileID), .read)

        _ = relaunchSession(storageID: storage)
        session = try startSafety()
        let shownBefore = safety.presenter.shownCount
        let inStore = await AereAppController.shared.store?.agentGrants(profileID: session.profileID)
        XCTAssertEqual(inStore?.map(\.origin), [originB], "stored on disk")
        let again = try await safety.authorizeNavigation(to: urlB("/safety/other"), in: nil, session: session)
        XCTAssertEqual(again.scope, .folder)
        XCTAssertEqual(safety.presenter.shownCount, shownBefore, "no card for a stored grant")
        XCTAssertEqual(safety.grantLevel(origin: originB, profileID: session.profileID), .read)
        XCTAssertNil(safety.grantLevel(origin: originA, profileID: session.profileID))

        // Another profile never sees it.
        XCTAssertNil(safety.grantLevel(origin: originB, profileID: UUID()))

        // Edit: act, then an expiry in the past = absent, and the row is deleted on read.
        var edited = try XCTUnwrap(stored.first)
        edited.level = .act
        edited.expiresAt = nil
        try await safety.setStoredGrant(edited)
        XCTAssertNotNil(safety.grants.coverage(origin: originB, needed: .act, session: session))
        edited.expiresAt = Date().addingTimeInterval(-5)
        try await safety.setStoredGrant(edited)
        XCTAssertNil(safety.grants.coverage(origin: originB, needed: .read, session: session), "expired = absent")
        let gone = await AereAppController.shared.store?.agentGrants(profileID: session.profileID)
        XCTAssertEqual(gone?.count, 0, "an expired grant is deleted when read")
        let expiredTask = navigationTask(urlB("/safety/other"), nil, session: session)
        _ = try await waitForCard()
        safety.presenter.cancelAll()
        await expectAgentError(.notGranted) { _ = try await expiredTask.value }

        // Remove, and a typed-in origin goes through the same spelling rules (and the hard blocks).
        try await safety.setStoredGrant(AgentStoredGrant(profileID: session.profileID, origin: "HTTPS://Example.com:443/x", level: .read,
                                                         createdAt: Date(), expiresAt: nil))
        do {
            try await safety.setStoredGrant(AgentStoredGrant(profileID: session.profileID, origin: "https://checkout.stripe.com",
                                                             level: .act, createdAt: Date(), expiresAt: nil))
            XCTFail("a hard-blocked site can't be granted")
        } catch let error as AgentError {
            XCTAssertEqual(error.code, .blocked)
        }
        do {
            try await safety.setStoredGrant(AgentStoredGrant(profileID: session.profileID, origin: "file:///etc", level: .read,
                                                             createdAt: Date(), expiresAt: nil))
            XCTFail("a non-web origin can't be granted")
        } catch let error as AgentError {
            XCTAssertEqual(error.code, .blocked)
        }
        var listed = await safety.storedGrants(profileID: session.profileID)
        XCTAssertEqual(listed.map(\.origin), ["https://example.com"], "hard-blocked sites can't be granted")
        await safety.removeStoredGrant(origin: "https://example.com", profileID: session.profileID)
        listed = await safety.storedGrants(profileID: session.profileID)
        XCTAssertTrue(listed.isEmpty)
    }

    // MARK: Hard blocks and private windows

    func testHardBlockedAddressesAndPagesNeverGetACard() async throws {
        let session = try startSafety()
        for text in ["/billing", "/payments", "/settings/security", "/oauth/authorize"] {
            await expectAgentError(.blocked) { _ = try await safety.authorizeNavigation(to: urlA(text), in: nil, session: session) }
        }
        await expectAgentError(.blocked) { _ = try await safety.authorizeNavigation(to: URL(string: "file:///etc/hosts")!, in: nil, session: session) }
        await expectAgentError(.blocked) { _ = try await safety.authorizeNavigation(to: URL(string: "data:text/html,hi")!, in: nil, session: session) }
        await expectAgentError(.blocked) { _ = try await safety.authorizeNavigation(to: URL(string: "https://pay.google.com/checkout")!, in: nil, session: session) }
        let blank = try await safety.authorizeNavigation(to: URL(string: "about:blank")!, in: nil, session: session)
        XCTAssertEqual(blank, .notNeeded)
        XCTAssertEqual(safety.presenter.shownCount, 0)

        // A hard-blocked page already on screen (the user opened it): every tool refuses, grants or not.
        registerSafetyRoutes()
        preGrant(originA, .act, session: session)
        let rig = try await makeRig(urlA("/billing"), session: session)
        for tool in [AgentTool.read, .click, .screenshot, .find] {
            await expectAgentError(.blocked, containing: "pay") { _ = try await safety.authorize(step(tool, ref: "b1"), on: rig.tab, session: session) }
        }
    }

    func testPrivateWindowIsRefused() async throws {
        let session = try startSafety()
        let incognito = AereAppController.shared.openIncognitoWindow()
        defer { incognito.window?.close() }
        let opened = incognito.openTab(url: fixtureURL("/safety/home"))
        registerSafetyRoutes()
        _ = await waitUntil(timeout: 8) { !opened.state.isLoading && opened.state.url != nil }
        let tab = try XCTUnwrap(opened as? WebKitTab)
        tab.state.agentControl = AgentControlState(sessionID: session.id, agentName: "Claude Code", colorHex: "#C0392B")
        preGrant(originA, .act, session: session)
        await expectAgentError(.blocked, containing: "private") { _ = try await safety.authorize(step(.read), on: tab, session: session) }
        await expectAgentError(.blocked, containing: "private") { _ = try await safety.authorizeNavigation(to: urlA("/safety/home"), in: tab, session: session) }
        // The page itself can't navigate either, and the audit row names no address.
        tab.load(urlA("/safety/a-other"))
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(tab.state.url?.path, "/safety/home")
        safety.audit(step(.read), on: tab, session: session, decision: "denied:private", authorization: nil)
        let rows = await auditRows(session: session)
        XCTAssertTrue(rows.contains { $0.action == "read (private window)" && $0.origin == nil }, "\(rows.map(\.action))")
        XCTAssertTrue(rows.contains { $0.action == "gate navigation (private window)" && $0.origin == nil })
        let rawText = try await rawAuditText()
        XCTAssertFalse(rawText.contains("127.0.0.1"), "no address from a private window reaches the log")
    }

    // MARK: Fields and frames

    /// Password / card / one-time-code fields are never typed into, whatever the grants; a frame's origin must hold
    /// the grant; a driver that can't describe refs gets type / fill refused.
    func testBlockedFieldsAndFrameOrigins() async throws {
        let session = try startSafety()
        let driver = SafetyFakeDriver()
        AgentServices.shared.driver = driver
        let rig = try await makeRig(urlA("/safety/frame"), session: session)
        preGrant(originA, .act, session: session)
        func target(_ ref: AgentRef, _ kind: AgentFieldKind, origin: String? = nil, main: Bool = true) {
            driver.targets[ref] = AgentTargetInfo(ref: ref, frameOrigin: origin ?? originA, isMainFrame: main, fieldKind: kind)
        }
        target("b1", .text)
        target("b2", .password)
        target("b3", .card)
        target("b4", .oneTimeCode)
        target("b5", .none)
        target("f1", .text, origin: originB, main: false)

        let ok = try await safety.authorize(step(.type, ref: "b1", text: "hello"), on: rig.tab, session: session)
        XCTAssertEqual(ok.origin, originA)
        _ = try await safety.authorize(step(.click, ref: "b5"), on: rig.tab, session: session)
        for ref in ["b2", "b3", "b4"] as [AgentRef] {
            await expectAgentError(.blocked, containing: "password, card or one-time-code") {
                _ = try await safety.authorize(step(.type, ref: ref, text: "SECRET"), on: rig.tab, session: session)
            }
        }
        var fill = AgentStep(tool: .fill)
        fill.fields = [AgentFillField(ref: "b1", value: "a"), AgentFillField(ref: "b3", value: "4111111111111111")]
        await expectAgentError(.blocked) { _ = try await safety.authorize(fill, on: rig.tab, session: session) }
        await expectAgentError(.staleRef) { _ = try await safety.authorize(step(.type, ref: "zz", text: "x"), on: rig.tab, session: session) }
        XCTAssertEqual(safety.presenter.shownCard == nil, true, "blocked fields never ask the user")

        // A frame of another origin: A's act grant doesn't reach it.
        var task = authorizeTask(step(.type, ref: "f1", text: "x"), rig)
        var card = try await waitForCard()
        XCTAssertEqual(card.question, .open(origin: originB))
        await waitForCardReady(card)
        try await clickCard("aere.agentGrant.deny")
        await expectAgentError(.notGranted) { _ = try await task.value }
        preGrant(originB, .read, session: session)
        task = authorizeTask(step(.type, ref: "f1", text: "x"), rig)
        card = try await waitForCard()
        XCTAssertEqual(card.question, .act(origin: originB), "read on the frame isn't act")
        try await answerCard("aere.agentGrant.act", scope: "task")
        let framed = try await task.value
        XCTAssertEqual(framed.origin, originB)
        // Reading something in that frame needs only read.
        let read = try await safety.authorize(step(.inspect, ref: "f1"), on: rig.tab, session: session)
        XCTAssertEqual(read.origin, originB)

        // An opaque frame is refused.
        driver.targets["o1"] = AgentTargetInfo(ref: "o1", frameOrigin: nil, isMainFrame: false, fieldKind: .text)
        await expectAgentError(.blocked, containing: "frame") { _ = try await safety.authorize(step(.click, ref: "o1"), on: rig.tab, session: session) }

        // A driver that can't describe a ref: nothing is typed, clicks are checked against the page.
        AgentServices.shared.driver = nil
        await expectAgentError(.blocked, containing: "kind of field") { _ = try await safety.authorize(step(.type, ref: "b1", text: "x"), on: rig.tab, session: session) }
        await expectAgentError(.blocked) { _ = try await safety.authorize(fill, on: rig.tab, session: session) }
        let click = try await safety.authorize(step(.click, ref: "b1"), on: rig.tab, session: session)
        XCTAssertEqual(click.origin, originA)
    }

    /// Single printable keys could land in a password field: refused; named keys and shortcuts are fine.
    func testPrintableKeysAreRefused() async throws {
        let session = try startSafety()
        let rig = try await makeRig(urlA("/safety/fields"), session: session)
        preGrant(originA, .act, session: session)
        var key = AgentStep(tool: .key)
        key.key = "a"
        await expectAgentError(.blocked, containing: "type") { _ = try await safety.authorize(key, on: rig.tab, session: session) }
        for fine in ["Enter", "Escape", "Meta+A", "Shift+Tab"] {
            key.key = fine
            _ = try await safety.authorize(key, on: rig.tab, session: session)
        }
    }

    // MARK: Watch mode

    func testWatchModeNeedsTheTabInFront() async throws {
        let session = try startSafety()
        AgentHardBlocks.testWatchHosts = ["127.0.0.1"]
        // (#1686) Windows are ordered back and occluded under the test host: the user's window counts as on screen.
        AgentWatchMode.isOnScreen = { $0.isVisible }
        addTeardownBlock { @MainActor in AgentWatchMode.resetForTests() }
        let rig = try await makeRig(urlA("/safety/home"), session: session)
        preGrant(originA, .act, session: session)
        var key = AgentStep(tool: .key)
        key.key = "Enter"
        _ = try await safety.authorize(key, on: rig.tab, session: session)
        XCTAssertEqual(rig.tab.state.agentControl?.watchMode, true)

        // Another tab comes to the front: the agent's tab is not in front any more.
        _ = try await openTabAndWait(urlB("/safety/other"))
        await expectAgentError(.blocked, containing: "watch mode") { _ = try await safety.authorize(key, on: rig.tab, session: session) }
        let read = try await safety.authorize(step(.read), on: rig.tab, session: session)
        XCTAssertEqual(read.origin, originA, "reading is fine out of sight")
        try browser.selectTab(id: rig.tab.id)
        _ = try await safety.authorize(key, on: rig.tab, session: session)

        // An ordinary site clears the flag.
        AgentHardBlocks.testWatchHosts = []
        _ = try await safety.authorize(key, on: rig.tab, session: session)
        XCTAssertEqual(rig.tab.state.agentControl?.watchMode, false)
    }

    // MARK: Off rule and policy reads

    func testNothingRunsWhileAgentsAreOff() async throws {
        let session = SafetyFakeSession(profileID: try XCTUnwrap(try workspace.visibleProfiles.first?.id))
        register(session)
        addTeardownBlock { @MainActor in SafetyTestState.sessions = [:]; AgentSafety.resetForTests() }
        XCTAssertFalse(AereSettings.shared.agentsEnabled)
        XCTAssertFalse(safety.isPruneTimerRunning, "no prune timer while Agents are off")
        XCTAssertEqual(safety.presenter.pendingCount, 0)
        await expectAgentError(.agentsOff) { _ = try await safety.authorizeNavigation(to: urlA("/safety/home"), in: nil, session: session) }
        // A stray agent-controlled tab is denied everything while Agents are off.
        let rig = try await makeRig(urlA("/safety/home"), session: session)
        rig.tab.load(urlA("/safety/a-other"))
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(rig.tab.state.url?.path, "/safety/home")
        // The prune timer follows the master switch.
        AereSettings.shared.setAgentsEnabled(true)
        let awaited4 = await waitUntil(timeout: 3) { self.safety.isPruneTimerRunning }
        XCTAssertTrue(awaited4)
        AereSettings.shared.setAgentsEnabled(false)
        let awaited5 = await waitUntil(timeout: 3) { !self.safety.isPruneTimerRunning }
        XCTAssertTrue(awaited5)
        XCTAssertTrue(AgentSafetyServices.checker === safety)
        XCTAssertTrue(AgentServices.shared.policy === safety)
    }
}

extension AgentStep {
    /// A copy with `change` applied (test shorthand).
    func with(_ change: (inout AgentStep) -> Void) -> AgentStep {
        var copy = self
        change(&copy)
        return copy
    }
}

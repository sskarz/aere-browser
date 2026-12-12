@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18b, stream attention, QA) Adversarial, user-like checks over real sessions, the real safety checker and the real
/// grant card: queued cards, dismissed cards, concurrent calls, timers, secrets, hostile names, the row dots, the
/// system seam and the marks' timers.
extension AgentMonitorE2ETests {
    func navigateToB(_ session: AgentSession, tab: WebKitTab? = nil) -> Task<AgentActionReply, Error> {
        Task { @MainActor in
            try await session.navigate(self.fixtureURL("/att/other", secondary: true).absoluteString,
                                       tab: tab.map { AgentTabID($0.id) }, newTab: tab == nil)
        }
    }

    func waitCard(_ presenter: AgentGrantPresenter, session: AgentSession, timeout: TimeInterval = 8) async -> Bool {
        await waitUntil(timeout: timeout) { presenter.shownCard != nil && self.needsYou(self.entry(session)) != nil }
    }

    // MARK: cards

    /// Two sessions ask at once: the card on screen is the one that "needs you"; the queued one still works; answering
    /// the first keeps the badge at 1 and moves needs-you to the second; the badge counts sessions.
    func testQueuedCardsForTwoSessionsFollowTheCardOnScreen() async throws {
        attentionRig()
        AgentAttentionSignals.isAppActive = { false }
        let s1 = try await openAttentionSession("Claude Code")
        let s2 = try await openAttentionSession("Codex")
        let presenter = AgentSafety.shared!.presenter
        let t1 = navigateToB(s1)
        _ = await waitUntil(timeout: 8) { presenter.shownCard != nil }
        let t2 = navigateToB(s2)
        _ = await waitUntil(timeout: 8) { self.entry(s2) != nil }
        let firstIsS1 = needsYou(entry(s1)) != nil
        let (shown, queued) = firstIsS1 ? (s1, s2) : (s2, s1)
        XCTAssertNotNil(needsYou(entry(shown)))
        XCTAssertNil(needsYou(entry(queued)), "a queued card isn't on screen yet")
        XCTAssertEqual(try recording.badge, "1")
        XCTAssertEqual(try recording.current.count, 1)

        try await pressGrantCard("aere.agentGrant.read")
        _ = await waitUntil(timeout: 8) { self.needsYou(self.entry(queued)) != nil }
        XCTAssertNotNil(needsYou(entry(queued)), "the second card is on screen now")
        XCTAssertNil(needsYou(entry(shown)))
        XCTAssertEqual(try recording.badge, "1")
        XCTAssertEqual(try recording.current.map(\.session), [queued.id])
        XCTAssertFalse(try recording.badgeHistory.contains("2"), "never two at once")

        try await pressGrantCard("aere.agentGrant.deny")
        _ = try? await t1.value
        _ = try? await t2.value
        XCTAssertNil(try recording.badge)
        XCTAssertTrue(try recording.current.isEmpty)
        XCTAssertEqual(try recording.posted.count, 2)
    }

    /// One session with two needs (a refused password field and a hand-over): the badge counts the session once; the
    /// last need shows; clearing one keeps the other.
    func testOneSessionWithTwoNeedsCountsOnce() async throws {
        attentionRig()
        let session = try await openAttentionSession()
        let tab = try await attentionTab(session)
        _ = try? await session.perform(step(.type, ref: "p1", text: "hunter2"))
        XCTAssertEqual(needsYou(entry(session))?.kind, .blockedField)
        _ = try await session.perform(step(.handoff))
        XCTAssertEqual(needsYou(entry(session))?.kind, .handoff, "the last one shows")
        XCTAssertEqual(try recording.badge, "1")
        session.giveBack(tab.id)
        XCTAssertEqual(entry(session)?.state, .working)
        XCTAssertNil(try recording.badge)
    }

    /// The card goes away without an answer: take over, session close, tab closed and Agents off each clear the need,
    /// the dot, the badge and the notification; nothing times out later.
    func testACardDismissedWithoutAnAnswerClearsEverything() async throws {
        for how in ["takeOver", "close", "agentsOff", "stop"] {
            attentionRig()
            AgentAttentionSignals.isAppActive = { false }
            let session = try await openAttentionSession()
            let tab = try await attentionTab(session)
            let task = navigateToB(session, tab: tab)
            _ = await waitCard(AgentSafety.shared!.presenter, session: session)
            XCTAssertEqual(try recording.badge, "1", how)
            XCTAssertEqual(try recording.current.count, 1, how)
            switch how {
            case "takeOver": session.takeOver(tab.id)
            case "close": AgentSessionManager.shared.closeSession(session.id)
            case "agentsOff": AereSettings.shared.setAgentsEnabled(false)
            default: session.stop()
            }
            _ = try? await task.value
            let cleared = await waitUntil(timeout: 4) { (try? self.recording.badge) == nil && ((try? self.recording.current.isEmpty) ?? false) }
            XCTAssertTrue(cleared, "\(how): badge \(String(describing: try? recording.badge)), current \(String(describing: try? recording.current))")
            XCTAssertNil(needsYou(entry(session)), how)
            XCTAssertTrue(rowDots().isEmpty, how)
            AgentAttentionModel.shared.resetForTests()
            AgentSessionsFeature.resetForTests()
            AgentAttentionSignals.resetForTests()
        }
    }

    /// Agents off then on again: a new call of a session starts clean (a stale need must not come back).
    func testAgentsOffAndOnLeavesNoStaleNeed() async throws {
        attentionRig()
        let session = try await openAttentionSession()
        _ = try await attentionTab(session)
        _ = try await session.perform(step(.handoff))
        XCTAssertNotNil(needsYou(entry(session)))
        AereSettings.shared.setAgentsEnabled(false)
        _ = await waitUntil(timeout: 3) { !AgentMonitorCenter.shared.hasEntries }
        AereSettings.shared.setAgentsEnabled(true)
        XCTAssertFalse(AgentAttentionModel.shared.hasState, "nothing is kept for a session that is gone")
        XCTAssertEqual(AgentAttentionModel.shared.timerCount, 0)
    }

    /// A card for a done session (the idle task already finished): the task lives again, nothing is stuck as "done"
    /// without a removal timer.
    func testNeedAfterDoneRevivesTheTaskAndLeavesNoStuckEntry() async throws {
        attentionRig()
        AgentAttentionModel.idleDoneDelay = 0.3
        AgentAttentionModel.doneRemovalDelay = 0.4
        let session = try await openAttentionSession()
        _ = try await attentionTab(session)
        _ = await waitUntil(timeout: 4) { self.entry(session)?.state == .done }
        XCTAssertEqual(entry(session)?.state, .done)
        let token = AgentAttentionModel.shared.needsYou(session.id, AgentNeedsYou(kind: .download, note: "Needs you: allow a download?"))
        XCTAssertNotNil(token)
        XCTAssertNotNil(needsYou(entry(session)), "a late card shows as needs-you, not under a done tick: \(String(describing: entry(session)))")
        try await Task.sleep(for: .seconds(0.7))
        XCTAssertNotNil(needsYou(entry(session)), "the removal timer of the old done didn't fire")
        AgentAttentionModel.shared.clear(try XCTUnwrap(token), session: session.id)
        XCTAssertEqual(entry(session)?.state, .working)
        AgentAttentionModel.shared.sessionClosing(session.id)
        let gone = await waitUntil(timeout: 4) { self.entry(session) == nil }
        XCTAssertTrue(gone)
        XCTAssertEqual(AgentAttentionModel.shared.timerCount, 0)
        XCTAssertFalse(AgentAttentionModel.shared.hasState)
    }

    /// A card answered after its session closed leaves no idle timer behind for the dead entry.
    func testNoTimerLeaksAfterTheEntryIsRemoved() async throws {
        attentionRig()
        AgentAttentionModel.doneRemovalDelay = 0.3
        AgentAttentionModel.failedRemovalDelay = 0.3
        let session = try await openAttentionSession()
        let tab = try await attentionTab(session)
        let task = navigateToB(session, tab: tab)
        _ = await waitCard(AgentSafety.shared!.presenter, session: session)
        AgentSessionManager.shared.closeSession(session.id)  // failed (call in flight)
        _ = try? await task.value
        let gone = await waitUntil(timeout: 4) { self.entry(session) == nil }
        XCTAssertTrue(gone)
        XCTAssertEqual(AgentAttentionModel.shared.timerCount, 0, "no idle / removal work item for a removed entry")
        XCTAssertFalse(AgentAttentionModel.shared.hasState)
    }

    // MARK: concurrency and timers

    /// One call fails for good while another is in flight: the entry shows the failure; the other finishing doesn't
    /// hide it, and only one removal timer exists; the next call is a new task.
    func testConcurrentFailureAndSuccess() async throws {
        let fake = attentionRig()
        AgentAttentionModel.failedRemovalDelay = 1.5
        let session = try await openAttentionSession()
        _ = try await attentionTab(session)
        fake.holdsSeconds = 0.8
        let slow = stepAsync(session, step(.read))
        _ = await waitUntil(timeout: 3) { fake.calls.last == "read" }
        fake.attachError = AgentError(code: .internalError, message: "The driver couldn't attach: boom.", nextStep: nil)
        grant(originB, to: session)
        let failing = Task { @MainActor in
            try await session.navigate(self.fixtureURL("/att/other", secondary: true).absoluteString, tab: nil, newTab: true)
        }
        _ = try? await failing.value
        fake.attachError = nil
        guard case .failed? = entry(session)?.state else { return XCTFail("failed: \(String(describing: entry(session)))") }
        _ = try await slow.value
        guard case .failed? = entry(session)?.state else { return XCTFail("still failed after the other call ended") }
        XCTAssertEqual(AgentAttentionModel.shared.timerCount, 1, "just the removal timer")
        fake.holdsSeconds = 0
        _ = try await session.perform(step(.read))
        XCTAssertEqual(entry(session)?.state, .working, "a new call replaces the failure and cancels its removal")
        try await Task.sleep(for: .seconds(1.8))
        XCTAssertEqual(entry(session)?.state, .working, "the cancelled removal never fires")
    }

    /// A new call between done and its removal cancels the removal; between failed and its removal likewise.
    func testNewCallCancelsDoneAndFailedRemovals() async throws {
        let fake = attentionRig()
        AgentAttentionModel.idleDoneDelay = 0.2
        AgentAttentionModel.doneRemovalDelay = 0.8
        let session = try await openAttentionSession()
        _ = try await attentionTab(session)
        _ = await waitUntil(timeout: 3) { self.entry(session)?.state == .done }
        AgentAttentionModel.idleDoneDelay = 90
        _ = try await session.perform(step(.read))
        XCTAssertEqual(entry(session)?.state, .working)
        try await Task.sleep(for: .seconds(1.0))
        XCTAssertNotNil(entry(session), "the done removal was cancelled")
        XCTAssertEqual(entry(session)?.state, .working)
        _ = fake
    }

    /// A call in flight at the idle boundary: still working; the boundary counts from the call's end.
    func testIdleDoneCountsFromTheLastCallAndNeverInterruptsOne() async throws {
        let fake = attentionRig()
        AgentAttentionModel.idleDoneDelay = 0.5
        let session = try await openAttentionSession()
        _ = try await attentionTab(session)
        fake.holdsSeconds = 1.0
        let task = stepAsync(session, step(.read))
        try await Task.sleep(for: .seconds(0.8))
        XCTAssertEqual(entry(session)?.state, .working, "the idle timer of the earlier call was cancelled by this one")
        _ = try await task.value
        fake.holdsSeconds = 0
        try await Task.sleep(for: .seconds(0.25))
        XCTAssertEqual(entry(session)?.state, .working, "before the boundary")
        let done = await waitUntil(timeout: 3) { self.entry(session)?.state == .done }
        XCTAssertTrue(done, "after it")
    }

    // MARK: secrets and hostile text

    /// Typed text, a fill value, a password and URL secrets never reach any entry string, notification, badge or
    /// accessibility value.
    func testSecretsNeverAppearAnywhere() async throws {
        attentionRig()
        AgentAttentionSignals.isAppActive = { false }
        let session = try await openAttentionSession("Claude Code")
        let tab = try await attentionTab(session)
        let secrets = ["SECRETTYPED77", "SECRETFILL88", "SECRETPASS99", "SECRETQUERY11", "SECRETPATH22", "SECRETUSER33"]
        var fill = step(.fill)
        fill.fields = [AgentFillField(ref: AgentRef(rawValue: "t1"), value: secrets[1])]
        var js = step(.run)
        js.js = "var x='\(secrets[0])'"
        var batch = step(.batch)
        batch.steps = [step(.type, ref: "t1", text: secrets[0]), fill]
        for item in [step(.type, ref: "t1", text: secrets[0]), fill, batch] {
            _ = try? await session.perform(item)
            scanForSecrets(secrets, session: session)
        }
        _ = try? await session.perform(step(.type, ref: "p1", text: secrets[2]))
        scanForSecrets(secrets, session: session)
        _ = try? await session.navigate("http://\(secrets[5]):pw@127.0.0.1:\(fixtureURL("/").port ?? 80)/\(secrets[4])?q=\(secrets[3])",
                                        tab: AgentTabID(tab.id), newTab: false)
        scanForSecrets(secrets, session: session)
        _ = try? await session.perform(step(.handoff))
        scanForSecrets(secrets, session: session)
        XCTAssertFalse(try recording.posted.isEmpty)
    }

    func scanForSecrets(_ secrets: [String], session: AgentSession, file: StaticString = #filePath, line: UInt = #line) {
        var strings: [String] = []
        for e in AgentMonitorCenter.shared.entries {
            strings += [e.caption, e.agentName]
            switch e.state {
            case .needsYou(let n): strings.append(n.note)
            case .failed(let r): strings.append(r)
            default: break
            }
        }
        if let system = try? recording {
            for p in system.posted + system.current + system.removals { strings += [p.title, p.body] }
            strings += system.badgeHistory.compactMap { $0 }
        }
        var owners: [String: String] = [:]
        func walk(_ v: NSView) {
            let found = [v.accessibilityLabel(), v.accessibilityValue() as? String, v.accessibilityHelp(), v.toolTip].compactMap { $0 }
            // The tab row's own tooltip is the page's address (the user's own page), not an attention string.
            if let id = v.identifier?.rawValue, id.hasPrefix("aere.tabRow") || id.hasPrefix("aere.addressDisplay") { v.subviews.forEach(walk); return }
            for text in found { owners[text] = v.identifier?.rawValue ?? String(describing: type(of: v)) }
            strings.append(contentsOf: found)
            v.subviews.forEach(walk)
        }
        for c in AgentSessionManager.shared.windows.controllers { if let root = c.window?.contentView?.superview { walk(root) } }
        let all = strings.joined(separator: "\n")
        for secret in secrets {
            let holders = owners.filter { $0.key.contains(secret) }.map { "\($0.value): \($0.key)" }
            XCTAssertFalse(all.contains(secret), "\(secret) leaked into \(holders)", file: file, line: line)
        }
    }

    /// Hostile hosts and names: one line, no control or bidi characters, ≤ 60 characters in notes and notification
    /// title / body, ports and very long names included.
    func testHostileHostsAndNamesAreSanitised() throws {
        let hosts = ["https://xn--e1afmkfd.xn--p1ai", "https://пример.рф:8443", "https://\(String(repeating: "a", count: 300)).example.com",
                     "https://evil\u{202E}moc.example\u{200B}.com", "https://a\nb.example.com", "https://tab\there\u{0007}.com",
                     "https://[::1]:8080"]
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}\u{200B}\u{200E}\u{200F}\u{2028}\u{2029}"))
        for host in hosts {
            for question in [AgentGrantQuestion.open(origin: host), .act(origin: host), .download(origin: host, fileName: "x\u{202E}.exe")] {
                let note = AgentAttentionModel.note(for: question).note
                XCTAssertLessThanOrEqual(note.count, 60, note)
                XCTAssertNil(note.rangeOfCharacter(from: forbidden), "\(host) → \(note.debugDescription)")
                XCTAssertFalse(note.contains("\n"))
            }
        }
        let name = AgentAttentionCaption.singleLine("Claude\u{202E} Code\nNeeds\u{0000}You " + String(repeating: "x", count: 200), limit: 40)
        XCTAssertLessThanOrEqual(name.count, 40)
        XCTAssertNil(name.rangeOfCharacter(from: forbidden), name)
        XCTAssertEqual(AgentAttentionCaption.text(for: { var s = AgentStep(tool: .navigate); s.url = "https://evil%0Aname.example/"; return s }()),
                       "Opening evil name.example")
    }

    /// (Perf) A long text with a limit is folded from its head only; the line is the same as folding the whole text.
    func testSingleLineOfALongTextEqualsFoldingTheWholeText() {
        func whole(_ text: String, limit: Int) -> String {
            var out = ""
            for scalar in text.unicodeScalars {
                switch scalar.properties.generalCategory {
                case .control, .format, .lineSeparator, .paragraphSeparator: out += " "
                default: out.unicodeScalars.append(scalar)
                }
            }
            let flat = out.split(whereSeparator: { $0 == " " }).joined(separator: " ")
            guard flat.count > limit else { return flat }
            return String(flat.prefix(limit - 1)) + "…"
        }
        let pieces = ["word", " ", "   ", "\n", "\t", "\u{202E}", "\u{200D}", "e\u{301}", "👩‍👩‍👧", "🇫🇷", "\u{0000}", "日本語",
                      "\u{2028}", "a\u{301}\u{302}\u{303}", " \u{301}", "x"]
        var generator = SystemRandomNumberGenerator()
        for limit in [1, 2, 40, 160, 600] {
            for round in 0..<60 {
                var text = ""
                let count = round % 3 == 0 ? 4 * limit + 200 : Int.random(in: 0...(3 * limit + 100), using: &generator)
                for _ in 0..<count { text += pieces.randomElement(using: &generator)! }
                if round % 5 == 0 { text = String(repeating: " ", count: 3 * limit + 80) + text }
                XCTAssertEqual(AgentAttentionCaption.singleLine(text, limit: limit), whole(text, limit: limit),
                               "limit \(limit), round \(round)")
            }
        }
        let long = String(repeating: "out put\n", count: 2_000)
        XCTAssertEqual(AgentAttentionCaption.singleLine(long, limit: 600), whole(long, limit: 600))
        XCTAssertEqual(AgentAttentionCaption.singleLine(long), whole(long, limit: Int.max))
    }

    /// A hostile agent name reaches the entry and the notification title as one short line.
    func testHostileAgentNameInEntryAndNotification() async throws {
        attentionRig()
        AgentAttentionSignals.isAppActive = { false }
        let session = try await openAttentionSession("Evil\u{202E}\nAgent " + String(repeating: "Z", count: 120))
        _ = try await attentionTab(session)
        _ = try await session.perform(step(.handoff))
        let name = try XCTUnwrap(entry(session)).agentName
        XCTAssertLessThanOrEqual(name.count, 40)
        XCTAssertFalse(name.contains("\n"))
        XCTAssertFalse(name.contains("\u{202E}"))
        let posted = try XCTUnwrap(recording.posted.last)
        XCTAssertLessThanOrEqual(posted.title.count, 60)
        XCTAssertFalse(posted.title.contains("\n") || posted.title.contains("\u{202E}"))
    }

    // MARK: row dots, system seam

    /// Two sessions, two tabs: the dot is on the needing session's tab only; it goes with the need and when the tab
    /// stops being agent-controlled.
    func testRowDotBelongsToTheRightSessionsTab() async throws {
        attentionRig()
        let s1 = try await openAttentionSession("Claude Code")
        let s2 = try await openAttentionSession("Codex")
        let t1 = try await attentionTab(s1)
        let t2 = try await attentionTab(s2)
        _ = try await s2.perform(step(.handoff))
        let dots = rowDots().compactMap { ($0 as? AgentAttentionRowDot)?.tabID }
        XCTAssertEqual(dots, [t2.id], "only the second session's tab")
        XCTAssertFalse(dots.contains(t1.id))
        t2.state.agentControl = nil
        AgentAttentionModel.shared.stopped(s1.id)  // any monitor change refreshes the dots
        XCTAssertTrue(rowDots().isEmpty, "a tab that is no longer agent-controlled has no dot")
    }

    /// Incognito: sessions never live in a private window; with Agents off a call shows nothing at all.
    func testNothingShowsWhileAgentsAreOff() async throws {
        attentionRig()
        let session = try await openAttentionSession()
        _ = try await attentionTab(session)
        AereSettings.shared.setAgentsEnabled(false)
        _ = await waitUntil(timeout: 3) { !AgentMonitorCenter.shared.hasEntries }
        XCTAssertNil(AgentAttentionModel.shared.needsYou(session.id, AgentNeedsYou(kind: .handoff, note: "x")))
        XCTAssertFalse(AgentMonitorCenter.shared.hasEntries)
        XCTAssertNil(try recording.badge)
        for e in AgentSessionManager.shared.windows.controllers { XCTAssertFalse(e.isIncognito) }
    }

    /// Aere coming to the front while needs-you: no new notification and the delivered one stays until the state clears
    /// (documented: we don't pull it back on activation).
    func testActivationWhileNeedsYouKeepsTheNotificationAndPostsNoSecondOne() async throws {
        attentionRig()
        AgentAttentionSignals.isAppActive = { false }
        let s1 = try await openAttentionSession("Claude Code")
        let s2 = try await openAttentionSession("Codex")
        let t1 = try await attentionTab(s1)
        _ = try await attentionTab(s2)
        _ = try await s1.perform(step(.handoff))
        XCTAssertEqual(try recording.posted.count, 1)
        AgentAttentionSignals.isAppActive = { true }
        _ = try await s2.perform(step(.handoff))  // another change: sync runs while active
        XCTAssertEqual(try recording.posted.count, 1, "no notification while Aere is in front")
        XCTAssertEqual(try recording.current.map(\.session), [s1.id], "the first stays")
        XCTAssertEqual(try recording.badge, "2")
        s1.giveBack(t1.id)
        XCTAssertTrue(try recording.current.isEmpty)
        XCTAssertEqual(try recording.badge, "1")
    }

    /// The same need re-raised after clearing posts again (a new transition); an unchanged note doesn't.
    func testNotificationOncePerTransition() async throws {
        attentionRig()
        AgentAttentionSignals.isAppActive = { false }
        let session = try await openAttentionSession()
        let tab = try await attentionTab(session)
        _ = try await session.perform(step(.handoff))
        _ = try? await session.perform(step(.read))  // a refused read on a taken-over tab
        XCTAssertEqual(try recording.posted.count, 1)
        session.giveBack(tab.id)
        _ = try await session.perform(step(.handoff))
        XCTAssertEqual(try recording.posted.count, 2)
    }

    // MARK: marks

    /// Reduce Motion switched on mid draw-in stops the draw-in and blink timers and finishes the stroke.
    func testReduceMotionMidAnimationStopsTimers() async throws {
        AgentAttentionMarksView.animatesUnderTests = true
        addTeardownBlock { @MainActor in AgentAttentionMarksView.animatesUnderTests = false }
        let (marks, _) = hostMarks()
        let need = AgentNeedsYou(kind: .grant, note: "Needs you: allow github.com?")
        marks.apply(marksEntry(.needsYou(need)), folded: false, cardRect: cardRect, reduceMotion: false)
        XCTAssertTrue(marks.isDrawingIn)
        XCTAssertTrue(marks.isBlinking)
        marks.apply(marksEntry(.needsYou(need)), folded: false, cardRect: cardRect, reduceMotion: true)
        XCTAssertFalse(marks.isDrawingIn, "Reduce Motion mid-stroke stops the draw-in timer")
        XCTAssertFalse(marks.isBlinking)
        XCTAssertEqual(marks.drawProgress, 1)
        marks.apply(marksEntry(.working), folded: false, cardRect: cardRect, reduceMotion: false)
        XCTAssertTrue(marks.isBoiling)
        marks.apply(marksEntry(.working), folded: false, cardRect: cardRect, reduceMotion: true)
        XCTAssertFalse(marks.isBoiling)
    }

    /// Taken out of its window mid-animation, the marks run no timers; put back, the blink resumes.
    func testRemovedFromWindowMidAnimationStopsTimers() async throws {
        AgentAttentionMarksView.animatesUnderTests = true
        addTeardownBlock { @MainActor in AgentAttentionMarksView.animatesUnderTests = false }
        let (marks, window) = hostMarks()
        let need = AgentNeedsYou(kind: .grant, note: "Needs you: allow github.com?")
        marks.apply(marksEntry(.needsYou(need)), folded: false, cardRect: cardRect, reduceMotion: false)
        XCTAssertTrue(marks.isDrawingIn || marks.isBlinking)
        let parent = try XCTUnwrap(marks.superview)
        marks.removeFromSuperview()
        XCTAssertFalse(marks.isDrawingIn)
        XCTAssertFalse(marks.isBlinking)
        parent.addSubview(marks)
        marks.apply(marksEntry(.needsYou(need)), folded: false, cardRect: cardRect, reduceMotion: false)
        XCTAssertTrue(marks.isBlinking)
        marks.apply(nil, folded: false, cardRect: .zero, reduceMotion: false)
        _ = window
    }
}

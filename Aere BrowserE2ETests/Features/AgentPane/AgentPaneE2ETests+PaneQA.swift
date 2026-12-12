@testable import Aere_Browser
import AereAgentKit
import AppKit
import Darwin
import Foundation
import WebKit
import XCTest

/// (M18 Phase 5, pane-ui QA) Trying to break the pane like a person would, with a HOSTILE agent as a real child process
/// (`AgentPaneHostileAgent.py`, `ui:*` and `storm:N` modes) through the real launcher, keys, socket and sessions:
/// floods of text / chunks / tool calls / rows, bidi and control characters, permission storms and cards swapped under
/// the pointer, chips that must not leak, a page that hangs while its text is read, and the pane's idle cost.
/// Lessons #1737–#1759 (docs/features/m18-agent-pane.md, "Pane side").
extension AgentPaneE2ETests {
    /// Agents on with the socket up, the real launcher, Claude Code as the only choice, every chat started as the hostile
    /// agent (pid in `hostile-<n>.pid`).
    func qaHostileSetup(scratch: AgentPaneScratch) async throws {
        fixtureServer.registerRoute("/pane/page") { _ in .html(AgentPaneUIFixtures.pageHTML) }
        fixtureServer.registerRoute("/pane/agent") { _ in .html(AgentPaneUIFixtures.agentPageHTML) }
        try await startAgentsForPane(scratch: scratch)
        AgentPaneLauncher.install()
        AgentPaneServices.testChoicesOverride = [
            AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: []),
        ]
        var launches = 0
        AgentPaneServices.testLaunchOverride = { [weak self] _ in
            launches += 1
            return try? self?.hostileLaunch(["--pidfile", scratch.path("hostile-\(launches).pid")], scratch: scratch)
        }
        addTeardownBlock {
            MainActor.assumeIsolated {
                AgentPaneFeature.resetForTests()
                AgentPaneServices.resetForTests()
                AgentWatchMode.resetForTests()
            }
        }
    }

    /// ⇧⌘A (when closed), a real click on Claude Code; the hostile agent's pid.
    func qaOpenHostileChat(_ controller: BrowserWindowController, window: NSWindow, scratch: AgentPaneScratch,
                           number: Int) async throws -> pid_t {
        if !controller.isAgentPaneOpen { XCTAssertTrue(panePressShortcut(in: window)) }
        let pane = try paneView(controller)
        _ = await waitUntil(timeout: 3) { pane.chooserButtons.contains { $0.choice.kind == .claude } }
        paneClick(try paneFind("aere.agentPane.agent.claude", in: window), in: window)
        let ready = await waitUntil(timeout: 15) { controller.agentPaneController.chat?.phase == .ready }
        XCTAssertTrue(ready, "the hostile agent started: \(paneTranscriptText(controller))")
        let pid = await scratch.awaitPid("hostile-\(number).pid")
        return try XCTUnwrap(pid, "the hostile agent wrote its pid")
    }

    /// The longest the main thread went without running a 10 ms timer while `body` ran (seconds).
    func qaLongestMainThreadStall(during body: () async throws -> Void) async rethrows -> TimeInterval {
        final class Box { var last = CACurrentMediaTime(); var worst: TimeInterval = 0 }
        let box = Box()
        let timer = Timer(timeInterval: 0.01, repeats: true) { _ in
            let now = CACurrentMediaTime()
            box.worst = max(box.worst, now - box.last)
            box.last = now
        }
        RunLoop.main.add(timer, forMode: .common)
        defer { timer.invalidate() }
        try await body()
        return box.worst
    }

    private func qaReplies(_ chat: AgentPaneChat) -> [String] {
        chat.entries.compactMap { if case .agent(let text) = $0.kind { text } else { nil } }
    }

    // MARK: Floods

    func testQAHostileFloodsKeepTheTranscriptBoundedAndResponsive() async throws {
        let scratch = try makeScratch()
        try await qaHostileSetup(scratch: scratch)
        let (controller, window) = try paneWindow()
        let pid = try await qaOpenHostileChat(controller, window: window, scratch: scratch, number: 1)
        let chat = try XCTUnwrap(controller.agentPaneController.chat)
        let pane = try paneView(controller)

        // 20 MiB of answer text: one row keeps 60,000 characters and says the rest isn't shown; the window keeps running.
        let hugeStall = try await qaLongestMainThreadStall {
            try await paneSend("ui:huge", controller: controller, window: window)
            let done = await paneWaitTurn(controller, timeout: 60)
            XCTAssertTrue(done, "the huge turn ended: \(chat.phase)")
        }
        let replies = qaReplies(chat)
        let huge = try XCTUnwrap(replies.first { $0.hasPrefix("yyyy") })
        XCTAssertLessThanOrEqual(huge.utf16.count, AgentPaneChat.maxReplyCharacters + AgentPaneChat.replyCapNote.utf16.count)
        XCTAssertTrue(huge.hasSuffix(AgentPaneChat.replyCapNote), "the cut is said, not silent")
        XCTAssertGreaterThan(chat.droppedReplyCharacters, 19 * 1024 * 1024)
        XCTAssertEqual(replies.last, "huge done", "the next answer after the cut is shown whole")
        print("PANE-QA huge stall=\(Int(hugeStall * 1000))ms dropped=\(chat.droppedReplyCharacters)")
        XCTAssertLessThan(hugeStall, 1.5, "no long main-thread stall while 20 MiB stream in")

        // 5,000 chunks of one answer: drawn per frame, not per chunk.
        let chunksBefore = chat.chunkCount, flushesBefore = chat.flushCount
        let chunkStall = try await qaLongestMainThreadStall {
            try await paneSend("ui:chunks:5000", controller: controller, window: window)
            _ = await paneWaitTurn(controller, timeout: 60)
        }
        XCTAssertTrue(qaReplies(chat).last?.hasSuffix("END") ?? false)
        let chunks = chat.chunkCount - chunksBefore, flushes = chat.flushCount - flushesBefore
        print("PANE-QA chunks=\(chunks) flushes=\(flushes) stall=\(Int(chunkStall * 1000))ms")
        XCTAssertGreaterThanOrEqual(chunks, 5000)
        XCTAssertLessThan(flushes * 5, chunks, "a flush per frame, not per chunk")

        // 1,000 tool calls with 3,000-character titles and 20 KiB outputs: one line, the newest 200 kept and cut.
        try await paneSend("ui:tools:1000", controller: controller, window: window)
        _ = await paneWaitTurn(controller, timeout: 60)
        let activityEntry = try XCTUnwrap(chat.entries.last { if case .activity = $0.kind { true } else { false } })
        guard case .activity(let activity) = activityEntry.kind else { return XCTFail("no activity row") }
        XCTAssertEqual(activity.tools.count + activity.droppedTools, 1000)
        XCTAssertLessThanOrEqual(activity.tools.count, AgentPaneChat.maxToolsPerActivity)
        XCTAssertTrue(activity.summary.hasPrefix("Used 1000 tools"), activity.summary)
        XCTAssertTrue(activity.tools.allSatisfy { $0.title.utf16.count <= AgentPaneChat.maxToolTitleCharacters })
        XCTAssertTrue(activity.tools.allSatisfy { ($0.output?.utf16.count ?? 0) <= AgentPaneChat.maxToolPartCharacters })
        XCTAssertEqual(activity.tools.last?.status, .completed, "updates of kept calls still merge")
        chat.flush()
        paneClick(try paneFind("aere.agentPane.activity.\(activityEntry.id)", in: window), in: window)
        let details = try XCTUnwrap(driver.findView(identifier: "aere.agentPane.activityDetails.\(activityEntry.id)", in: window))
        let detailsText = (details.accessibilityValue() as? String) ?? ""
        XCTAssertTrue(detailsText.hasPrefix("… 800 earlier tool calls not shown"), String(detailsText.prefix(80)))
        XCTAssertTrue(qaReplies(chat).last == "tools done")

        // 400 × (thought + tool, answer) = 800 rows: the oldest go in batches, one note says so, the view matches.
        try await paneSend("ui:alt:400", controller: controller, window: window)
        _ = await paneWaitTurn(controller, timeout: 60)
        chat.flush()
        XCTAssertLessThanOrEqual(chat.entries.count, AgentPaneChat.maxEntries + AgentPaneChat.entryTrimBatch + 1)
        XCTAssertGreaterThan(chat.droppedEntries, 350, "800 rows came (thought + tool fold into one)")
        if case .notice(let text, _) = chat.entries.first?.kind {
            XCTAssertTrue(text.hasPrefix(AgentPaneChat.trimmedNotePrefix), text)
        } else {
            XCTFail("the first row says earlier lines aren't shown")
        }
        XCTAssertEqual(chat.entries.filter { if case .notice(let t, _) = $0.kind { t.hasPrefix(AgentPaneChat.trimmedNotePrefix) } else { false } }.count,
                       1, "one note, replaced at each trim")
        XCTAssertEqual(pane.transcript.rows.count, chat.entries.count, "the transcript shows exactly the kept rows")
        XCTAssertEqual(pane.transcript.rows.map(\.entry.id), chat.entries.map(\.id))
        XCTAssertTrue(qaReplies(chat).last?.hasSuffix("ALT-END") ?? false)

        // Bidi overrides, controls, separators, markdown / HTML-looking text, a 1 MiB thought.
        try await paneSend("ui:bidi", controller: controller, window: window)
        _ = await paneWaitTurn(controller, timeout: 30)
        // The transcript redraws once a frame: flush so its rows are the chat's (as the 800-row check above does).
        chat.flush()
        let bidi = try XCTUnwrap(qaReplies(chat).last)
        for bad in ["\u{202E}", "\u{202C}", "\u{2066}", "\u{2069}", "\u{200E}", "\u{200F}", "\u{200B}", "\u{07}", "\u{1B}",
                    "\u{7F}", "\u{85}", "\u{2028}", "\u{2029}"] {
            XCTAssertFalse(bidi.unicodeScalars.contains(bad.unicodeScalars.first!), "U+\(String(bad.unicodeScalars.first!.value, radix: 16)) is dropped")
        }
        XCTAssertTrue(bidi.contains("SAFE KCATTA"), bidi)
        XCTAssertTrue(bidi.contains("<script>alert(1)</script>"), "HTML-looking text stays plain text")
        XCTAssertTrue(bidi.contains("**bold**"))
        XCTAssertTrue(bidi.contains("\u{1F469}\u{200D}\u{1F4BB}"), "emoji sequences keep their joiner")
        let agentRow = try XCTUnwrap(pane.transcript.rows.last as? AgentPaneAgentRow)
        XCTAssertEqual(agentRow.text, bidi, "the row holds the cleaned text")
        let drawn = agentRow.markdown.renderedText
        XCTAssertTrue(drawn.contains("<script>alert(1)</script>"), "HTML-looking text is drawn as typed: \(drawn)")
        XCTAssertFalse(drawn.contains("\u{202E}"))
        let thoughtActivity = chat.entries.last { if case .activity = $0.kind { true } else { false } }
        if case .activity(let thinking)? = thoughtActivity?.kind {
            XCTAssertLessThanOrEqual(thinking.thought.utf16.count, AgentPaneChat.maxThoughtCharacters)
        }
        await paneSnapshot(window, "qa-agent-pane-hostile-light")

        // Still a working chat, and × ends the process.
        try await paneSend("hello", controller: controller, window: window)
        _ = await paneWaitTurn(controller, timeout: 10)
        XCTAssertEqual(qaReplies(chat).last, "ok: hello")
        paneClick(try paneFind("aere.agentPane.close", in: window), in: window)
        let gone = await processIsGone(pid, timeout: 6)
        XCTAssertTrue(gone)
    }

    // MARK: Permission storms

    func testQAPermissionStormQueuesEveryQuestionAndGuardsTheSwap() async throws {
        let scratch = try makeScratch()
        try await qaHostileSetup(scratch: scratch)
        AgentPanePermissionCard.answerGuardDelay = 0.3
        let (controller, window) = try paneWindow()
        _ = try await qaOpenHostileChat(controller, window: window, scratch: scratch, number: 1)
        let chat = try XCTUnwrap(controller.agentPaneController.chat)
        let pane = try paneView(controller)

        // 20 questions at once: the client holds 16 (the other 4 are refused at once); the pane queues all 16 and shows
        // the oldest. Before #1739 each new question replaced the one on screen and the earlier ones waited forever.
        try await paneSend("storm:20", controller: controller, window: window)
        let queued = await waitUntil(timeout: 10) { chat.permissionQueue.count == ACPClient.maxPendingPermissions }
        XCTAssertTrue(queued, "16 questions wait: \(chat.permissionQueue.count)")
        let first = try XCTUnwrap(pane.permissionCard)
        XCTAssertEqual(first.request.id, chat.permissionQueue.first?.id, "the oldest question is on screen")
        XCTAssertTrue(first.request.toolCall.title.hasPrefix("Run 0"), first.request.toolCall.title)

        // A real click after the guard answers it; the next card appears in the same place and a second click right
        // after (a double click, or a card swapped under the pointer) is ignored.
        try await Task.sleep(for: .milliseconds(350))
        let allow = try paneFind("aere.agentPane.permission.allow_once", in: window)
        let point = allow.convert(NSPoint(x: allow.bounds.midX, y: allow.bounds.midY), to: nil)
        driver.clickInWindow(at: point, in: window)
        _ = await waitUntil(timeout: 2) { pane.permissionCard !== first && pane.permissionCard != nil }
        let second = try XCTUnwrap(pane.permissionCard)
        XCTAssertFalse(second === first)
        XCTAssertTrue(second.request.toolCall.title.hasPrefix("Run 1"), second.request.toolCall.title)
        XCTAssertEqual(chat.permissionQueue.count, 15)
        window.layoutIfNeeded()
        driver.clickInWindow(at: point, in: window)
        XCTAssertEqual(second.ignoredEarlyPresses, 1, "the swapped-in card ignores a press in its first moments")
        XCTAssertEqual(chat.permissionQueue.count, 15)
        // The first card, if something still held it, can't answer the second question.
        first.onAnswer?("allow")
        XCTAssertEqual(chat.permissionQueue.count, 15, "a replaced card's answer goes nowhere")
        try await Task.sleep(for: .milliseconds(350))
        driver.clickInWindow(at: point, in: window)
        _ = await waitUntil(timeout: 2) { chat.permissionQueue.count == 14 }
        XCTAssertEqual(chat.permissionQueue.count, 14)
        await paneSnapshot(window, "qa-agent-pane-permission-queue")

        // Esc (focus outside the pane, the card is up) answers every waiting question "cancelled" and ends the turn.
        window.makeFirstResponder(nil)
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        let ended = await paneWaitTurn(controller, timeout: 15)
        XCTAssertTrue(ended)
        XCTAssertNil(pane.permissionCard)
        XCTAssertTrue(chat.permissionQueue.isEmpty)
        XCTAssertTrue(qaReplies(chat).last?.contains("storm: cancelled=18 other=2") ?? false, paneTranscriptText(controller))
    }

    // MARK: Chips

    func testQAChipsNeverLeakAndAHungPageDoesNotLockTheComposer() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        AgentPaneContext.readDeadline = 1.0
        // Addresses: user name, password and fragment never go; other tabs and history lose their query too.
        XCTAssertEqual(AgentPaneContext.cleaned(URL(string: "https://bob:hunter2@bank.example/acct?id=7#token=abc"), dropQuery: false),
                       "https://bank.example/acct?id=7")
        XCTAssertEqual(AgentPaneContext.cleaned(URL(string: "https://bob:hunter2@bank.example/acct?id=7#t"), dropQuery: true),
                       "https://bank.example/acct")
        for scheme in ["file:///etc/passwd", "data:text/html,hi", "javascript:alert(1)", "blob:https://a.example/1", "about:blank"] {
            XCTAssertNil(AgentPaneContext.cleaned(URL(string: scheme), dropQuery: false), scheme)
        }

        // A field in a shadow root (web-component sign-in forms) with typed text selected: nothing is read.
        fixtureServer.registerRoute("/pane/shadow") { _ in .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Shadow</title></head><body>
            <p id="para">Plain words outside.</p><login-box id="host"></login-box>
            <script>
            const root = document.getElementById('host').attachShadow({mode: 'open'});
            root.innerHTML = '<div id="ed" contenteditable="true" style="min-height:30px;border:1px solid"></div>';
            </script></body></html>
            """) }
        let shadow = try await openTabAndWait(fixtureURL("/pane/shadow"))
        let shadowWeb = try webView(of: shadow)
        _ = await waitUntil(timeout: 3) { shadowWeb.window != nil }
        _ = try await evaluateJavaScript("document.getElementById('host').shadowRoot.getElementById('ed').focus(); 0", in: shadowWeb)
        driver.typeKeys("hunter2shadow", in: window)
        let typed = await waitUntilAsync(timeout: 5) {
            ((try? await self.evaluateJavaScript("document.getElementById('host').shadowRoot.getElementById('ed').textContent",
                                                  in: shadowWeb)) as? String) == "hunter2shadow"
        }
        XCTAssertTrue(typed, "typed into the shadow field by real keys")
        _ = try await evaluateJavaScript("document.execCommand('selectAll'); 0", in: shadowWeb)
        let shadowSelection = await AgentPaneContext.selection(in: try XCTUnwrap(shadow as? WebKitTab))
        XCTAssertNil(shadowSelection, "a selection while the focus is in a shadow-root field is not read (#1742)")

        // A page that hangs (an endless script) with This page on (it sends the page's text with the first message about
        // a page): the read gives up, the message goes without it, and
        // the composer works again (it stayed locked for good before #1741).
        fixtureServer.registerRoute("/pane/hang") { _ in .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Hangs</title></head><body><p>Busy page text.</p>
            <script>setTimeout(() => { for (;;) {} }, 400);</script></body></html>
            """) }
        let hang = try await openTabAndWait(fixtureURL("/pane/hang"))
        let hangPid = try XCTUnwrap(try webView(of: hang).value(forKey: "_webProcessIdentifier") as? Int32)
        try await Task.sleep(for: .milliseconds(600))
        let client = try await paneOpenChat(rig, in: controller, window: window)
        XCTAssertTrue(controller.agentPaneController.chipsOn.contains(.page), "This page is on by default")
        let started = Date()
        try await paneSend("while it hangs", controller: controller, window: window)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "the send didn't wait for the hung page")
        XCTAssertGreaterThanOrEqual(AgentPaneContext.timedOutReads, 1)
        _ = await paneWaitTurn(controller)
        XCTAssertFalse(client.allSentText.contains("Busy page text"))
        try await paneSend("and again", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        XCTAssertTrue(paneTranscriptText(controller).contains("U: and again"), "the composer isn't locked")
        kill(hangPid, SIGKILL)

        // "All tabs" lists this window's Space only: never the agent's tabs (hidden Agent profile).
        let session = try XCTUnwrap(AgentSessionManager.shared.sessions[try XCTUnwrap(controller.agentPaneController.chat?.openSessionID)])
        _ = try await session.navigate(fixtureURL("/pane/agent?agentonly=1").absoluteString, tab: nil, newTab: true)
        paneClick(try paneFind("aere.agentPane.chip.tabs", in: window), in: window)
        try await paneSend("tabs please", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let sent = client.allSentText
        XCTAssertTrue(sent.contains("My open tabs:"))
        XCTAssertTrue(sent.contains("/pane/shadow"))
        XCTAssertFalse(sent.contains("/pane/agent"), "the agent's own tabs are not the person's tabs")
        XCTAssertFalse(sent.contains("hunter2shadow"))

        // A private window has no pane: ⇧⌘A there is refused, nothing starts, nothing is read.
        let launchesBefore = rig.launcher.clients.count
        let incognito = AereAppController.shared.openIncognitoWindow()
        defer { incognito.window?.close() }
        let incognitoWindow = try XCTUnwrap(incognito.window)
        XCTAssertTrue(panePressShortcut(in: incognitoWindow), "⇧⌘A is handled (refused) in a private window")
        XCTAssertFalse(incognito.isAgentPaneOpen)
        XCTAssertEqual(incognito.agentPaneController.refusedOpens, 1)
        XCTAssertFalse(incognito.agentPaneAvailability.enabled)
        XCTAssertFalse(incognito.agentPaneController.open(animated: false))
        XCTAssertEqual(rig.launcher.clients.count, launchesBefore, "no agent started for a private window")
        let gathered = await AgentPaneContext.gather([.page, .tabs, .selection], from: incognito, agent: .claude,
                                                     embedded: false)
        XCTAssertTrue(gathered.blocks.isEmpty, "a private window gives no context")
        // An Expand routed to a private front window doesn't open a pane there either.
        XCTAssertFalse(AgentPaneFeature.routesExpandUnderTests && incognito.isAgentPaneOpen)
    }

    // MARK: Idle cost, and the end of a chat from outside

    func testQAIdleBudgetAndChatsEndWithTheirWindowOrAgentsOff() async throws {
        let scratch = try makeScratch()
        try await qaHostileSetup(scratch: scratch)
        let (controller, window) = try paneWindow()
        let root = controller.rootView

        // Never opened: no pane, no clock, no chat. Opened and closed: the same.
        XCTAssertFalse(controller.isAgentPaneOpen)
        XCTAssertTrue(panePressShortcut(in: window))
        XCTAssertTrue(controller.isAgentPaneOpen)
        XCTAssertFalse(controller.agentPaneController.isTicking, "nothing ticks while no turn runs")
        XCTAssertTrue(panePressShortcut(in: window))
        XCTAssertFalse(controller.isAgentPaneOpen)
        XCTAssertNil(root.agentPane)
        XCTAssertFalse(root.hasAgentPaneClock)
        XCTAssertFalse(root.isAgentPaneMoving)
        XCTAssertNil(controller.agentPaneController.chat)
        XCTAssertFalse(controller.agentPaneController.isObserving, "a closed pane observes nothing")
        XCTAssertNil(scratch.pid("hostile-1.pid", timeout: 0), "no agent process without a chat")

        // A second window's chat in a turn: closing that window ends the process, the key and the session.
        let other = try XCTUnwrap(AereAppController.shared.openBrowserWindow())
        let otherWindow = try XCTUnwrap(other.window)
        let pid = try await qaOpenHostileChat(other, window: otherWindow, scratch: scratch, number: 1)
        let sessionID = try XCTUnwrap(other.agentPaneController.chat?.openSessionID)
        XCTAssertEqual(AgentPaneKeys.shared.liveKeyCount, 1)
        try await paneSend("storm:1", controller: other, window: otherWindow)
        _ = await waitUntil(timeout: 10) { other.agentPaneController.chat?.pendingPermission != nil }
        XCTAssertTrue(other.agentPaneController.isTicking, "the header's clock ticks during a turn")
        otherWindow.close()
        let gone = await processIsGone(pid, timeout: 6)
        XCTAssertTrue(gone, "closing the window mid-turn ends the agent process")
        XCTAssertEqual(AgentPaneKeys.shared.liveKeyCount, 0, "its key is revoked")
        XCTAssertFalse(AgentServices.shared.sessions?.openSessionIDs.contains(sessionID) ?? false, "its session ended")
        XCTAssertFalse(other.agentPaneController.isTicking)

        // Agents switched off mid-turn (a question waiting): process, key, session and card all go.
        let pid2 = try await qaOpenHostileChat(controller, window: window, scratch: scratch, number: 2)
        let session2 = try XCTUnwrap(controller.agentPaneController.chat?.openSessionID)
        try await paneSend("storm:1", controller: controller, window: window)
        let pane = try paneView(controller)
        _ = await waitUntil(timeout: 10) { pane.permissionCard != nil }
        AereSettings.shared.setAgentsEnabled(false)
        let gone2 = await processIsGone(pid2, timeout: 6)
        XCTAssertTrue(gone2)
        XCTAssertNil(pane.permissionCard, "no question is left on screen")
        XCTAssertEqual(pane.mode, .unavailable)
        XCTAssertEqual(AgentPaneKeys.shared.liveKeyCount, 0)
        XCTAssertFalse(AgentServices.shared.sessions?.openSessionIDs.contains(session2) ?? false)
        XCTAssertFalse(controller.agentPaneController.isTicking)
        controller.agentPaneController.close(animated: false)
        XCTAssertFalse(controller.agentPaneController.isObserving)
    }
}

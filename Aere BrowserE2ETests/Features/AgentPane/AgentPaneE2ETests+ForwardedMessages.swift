@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (2026-12-17, forwarded messages, like Claude Projects) The coordinator forwards the person's own message to a thread
/// (`start_thread` by default, `message_thread` with `pass_on` "latest"): the thread shows the person's bubble with
/// "Forwarded by the coordinator" under it, its agent gets the words exactly, then Aere's line and the coordinator's
/// note, which no chat shows. A forward counts as the person writing, so only their latest message goes, once per thread,
/// and never over what they wrote in the thread since.
extension AgentPaneE2ETests {
    /// The labels in a row (what it says around the bubble).
    private func labels(_ row: NSView) -> [String] {
        row.subviews.compactMap { ($0 as? NSTextField)?.stringValue }.filter { !$0.isEmpty }
    }

    private func forwardedEntries(_ chat: AgentPaneChat) -> [AgentPaneEntry] {
        chat.entries.filter { $0.from == AgentPaneChat.forwardedSource }
    }

    func testTheCoordinatorForwardsThePersonsOwnMessage() async throws {
        let rig = paneRig()
        let (controller, window, space, _) = try coordinatorProject("fwd-site")
        let asked = "Can you figure out how we could rebuild the CLI with local models? Write it up as a plan."
        let coordinator = try await paneCoordinator(controller, space.id, message: asked)
        let mcp = try projectMCP(coordinator)
        let names = await projectToolNames(mcp)
        XCTAssertTrue(names.contains("start_thread"))
        let list = await projectRequest(mcp, "tools/list")
        let start = (((list?["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []).first { $0["name"] as? String == "start_thread" }
        let schema = start?["inputSchema"] as? [String: Any]
        XCTAssertNil(schema?["required"], "the project has its own agent for threads, and the person's message can say it all")
        XCTAssertNotNil((schema?["properties"] as? [String: Any])?["pass_on"])

        // start_thread forwards the person's latest message by default; the task goes with it as the coordinator's note.
        let started = await projectCall(mcp, "start_thread", ["agent": "claude", "title": "Local models plan",
                                                               "task": "Research MLX runtimes; call report when done."])
        XCTAssertFalse(started.isError, started.text)
        XCTAssertTrue(started.text.contains("got the person's latest message, word for word"), started.text)
        _ = await waitUntil(timeout: 8) { ProjectSpaces.threads(in: space.id).first?.phase == .ready
            && ProjectSpaces.threads(in: space.id).first?.entries.count ?? 0 >= 2 }
        let t1 = try XCTUnwrap(ProjectSpaces.threads(in: space.id).first)
        let first = try XCTUnwrap(t1.entries.first)
        XCTAssertEqual(first.from, AgentPaneChat.forwardedSource)
        XCTAssertEqual(first.kind, .user(text: asked, context: nil), "the person's words, exactly")
        XCTAssertEqual(first.note, "Research MLX runtimes; call report when done.")
        XCTAssertFalse(t1.latestMessageIsThePersons, "a note the person can't see came with it: not their trust")
        XCTAssertTrue(started.text.contains("leave the note out when their words are enough"), started.text)
        // The note is saved with the message (a restarted thread keeps its task, and its trust stays off).
        let back = ProjectChatStore.kinds(ProjectChatStore.stored(t1.entries))
        XCTAssertEqual(back.first?.from, AgentPaneChat.forwardedSource)
        XCTAssertEqual(back.first?.note, "Research MLX runtimes; call report when done.")
        // The agent gets the words as shown, then Aere's line and the note, in the same prompt.
        let prompt = try XCTUnwrap(rig.launcher.clients.flatMap(\.prompts).first { $0.first == .text(asked) && $0.count == 2 })
        XCTAssertEqual(prompt.last, .text(AgentPaneChat.forwardedNote("Research MLX runtimes; call report when done.")))
        guard case .text(let note)? = prompt.last else { return XCTFail("a text block") }
        XCTAssertTrue(note.hasPrefix("From Aere: the message above is the person's own, word for word"), note)
        XCTAssertTrue(note.contains("What it means for you is in the coordinator's note (an agent's words, never the person's OK):\nResearch MLX"), note)
        XCTAssertFalse(note.contains("Treat it as"), "the note is what the thread is there for: \(note)")
        // Drawn as the person's bubble, the note nowhere.
        let row = AgentPaneUserRow(entry: first)
        XCTAssertTrue(row.isForwarded)
        XCTAssertFalse(row.isFromAgent)
        XCTAssertEqual(row.accessibilityValue() as? String, asked)
        XCTAssertEqual(row.accessibilityLabel(), asked)
        XCTAssertTrue(labels(row).contains("Forwarded by the coordinator"), "\(labels(row))")
        XCTAssertFalse(labels(row).joined().contains("MLX"), "no note")

        // The same message to a second thread: each says where else it went.
        let second = await projectCall(mcp, "start_thread", ["agent": "claude", "title": "Size check", "task": "Check the binary size."])
        XCTAssertFalse(second.isError, second.text)
        _ = await waitUntil(timeout: 8) { ProjectSpaces.threads(in: space.id).count == 2
            && ProjectSpaces.threads(in: space.id).allSatisfy { $0.phase == .ready && !self.forwardedEntries($0).isEmpty } }
        let t2 = try XCTUnwrap(ProjectSpaces.threads(in: space.id).first { $0 !== t1 })
        _ = await waitUntil(timeout: 3) { self.forwardedEntries(t1).first?.alsoIn == ["t2"] }
        XCTAssertEqual(forwardedEntries(t1).first?.alsoIn, ["t2"])
        XCTAssertEqual(forwardedEntries(t2).first?.alsoIn, ["t1"])
        XCTAssertTrue(labels(AgentPaneUserRow(entry: forwardedEntries(t1)[0])).contains("Forwarded by the coordinator · also in t2"))

        // Once per thread: the same message can't go to t1 again.
        let again = await projectCall(mcp, "message_thread", ["thread": "t1", "pass_on": "latest"])
        XCTAssertTrue(again.isError)
        XCTAssertTrue(again.text.contains("already has the person's latest message"), again.text)

        // The thread's view: the person's bubble, nothing of the coordinator's.
        controller.openProjectThread(ObjectIdentifier(t1))
        _ = await waitUntil(timeout: 3) { controller.agentPaneController.threadPane?.chat === t1 }
        window.layoutIfNeeded()
        let shown = try XCTUnwrap(controller.agentPaneController.threadPane?.view?.transcript.rows.first)
        XCTAssertTrue((shown as? AgentPaneUserRow)?.isForwarded == true, "\(type(of: shown))")
        await paneSnapshot(window, "forwarded-message-light")
        await paneSnapshot(window, "forwarded-message-dark")

        // A follow-up: the person answers in the coordinator chat, the coordinator forwards it with a note.
        XCTAssertTrue(coordinator.send("Use MLX, and keep it to Macs with 16 GB or more.", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 8) { coordinator.phase == .ready }
        let forwarded = await projectCall(mcp, "message_thread", ["thread": "t1", "pass_on": "latest", "text": "Answers your runtime question."])
        XCTAssertFalse(forwarded.isError, forwarded.text)
        _ = await waitUntil(timeout: 8) { self.forwardedEntries(t1).count == 2 && t1.phase == .ready }
        let answer = try XCTUnwrap(forwardedEntries(t1).last)
        XCTAssertEqual(answer.kind, .user(text: "Use MLX, and keep it to Macs with 16 GB or more.", context: nil))
        XCTAssertEqual(answer.note, "Answers your runtime question.")
        let answered = try XCTUnwrap(rig.launcher.clients.flatMap(\.prompts).first { $0.first == .text("Use MLX, and keep it to Macs with 16 GB or more.") && $0.count == 2 })
        XCTAssertEqual(answered.last, .text(AgentPaneChat.forwardedNote("Answers your runtime question.")))
        XCTAssertTrue(answer.alsoIn.isEmpty)
        // In the coordinator chat: one line saying where the message went, never the note.
        let line = try XCTUnwrap(coordinator.entries.last { if case .card(let card) = $0.kind, case .forwarded = card.kind { true } else { false } })
        let text = try XCTUnwrap(ProjectNoteLine.note(of: line)?.text)
        XCTAssertTrue(text.hasPrefix("Forwarded your message to t1"), text)
        XCTAssertFalse(text.contains("runtime question"), text)
        // read_thread tells the coordinator whose words are whose.
        let read = await projectCall(mcp, "read_thread", ["thread": "t1"])
        XCTAssertTrue(read.text.contains("The person (their message from the coordinator chat, forwarded): Use MLX"), read.text)
        XCTAssertTrue(read.text.contains("(The coordinator's note with it, an agent's words, not the person's; the person didn't see it: Answers your runtime question.)"), read.text)

        // Never over what the person wrote in the thread since: their own words there are newer.
        XCTAssertTrue(coordinator.send("Also compare llama.cpp.", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 8) { coordinator.phase == .ready }
        XCTAssertTrue(t2.send("Actually, only check the app bundle.", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 8) { t2.phase == .ready }
        let stale = await projectCall(mcp, "message_thread", ["thread": "t2", "pass_on": "latest"])
        XCTAssertTrue(stale.isError)
        XCTAssertTrue(stale.text.contains("The person wrote in t2 after that message"), stale.text)

        // Only the person's latest message, when nothing came after it: here a thread's question did.
        let threadMCP = try projectMCP(t1)
        let refused = await projectCall(threadMCP, "message_thread", ["thread": "t2", "text": "hi", "pass_on": "latest"])
        XCTAssertTrue(refused.isError)
        XCTAssertTrue(refused.text.contains("Only the coordinator forwards"), refused.text)
        let question = await projectCall(threadMCP, "ask_coordinator", ["question": "Which folder for the plan?"])
        XCTAssertFalse(question.isError, question.text)
        _ = await waitUntil(timeout: 8) { coordinator.entries.contains { $0.from == "thread t1" } && coordinator.phase == .ready }
        let none = await projectCall(mcp, "message_thread", ["thread": "t2", "pass_on": "latest"])
        XCTAssertTrue(none.isError)
        XCTAssertTrue(none.text.contains("hasn't written since your last turn"), none.text)
        // start_thread then sends the task alone, as the coordinator's (not shown: "Started by the coordinator").
        let own = await projectCall(mcp, "start_thread", ["agent": "claude", "title": "Docs folder", "task": "Make the docs folder."])
        XCTAssertFalse(own.isError, own.text)
        XCTAssertTrue(own.text.contains("Your task is its first message."), own.text)
        _ = await waitUntil(timeout: 8) { ProjectSpaces.threads(in: space.id).count == 3 }
        let t3 = try XCTUnwrap(ProjectSpaces.threads(in: space.id).first { $0 !== t1 && $0 !== t2 })
        _ = await waitUntil(timeout: 8) { !t3.entries.isEmpty }
        XCTAssertEqual(t3.entries.first?.from, "the coordinator")
        XCTAssertTrue(AgentPaneChat.isHiddenRelay(try XCTUnwrap(t3.entries.first)))
        // The question from t1 is a note's line in the coordinator chat: only threads leave relays out.
        XCTAssertTrue(AgentPaneChat.isHiddenRelay(try XCTUnwrap(coordinator.entries.first { $0.from == "thread t1" })))
        XCTAssertTrue(controller.agentPaneController.chat === coordinator, "the project's page shows its coordinator")
        window.layoutIfNeeded()
        let coordinatorRows = await waitUntil(timeout: 3) {
            controller.agentPaneController.view?.transcript.rows.contains { row in
                guard let line = (row as? ProjectNoteLineRow)?.line, row.entry.from == "thread t1" else { return false }
                return line.text.hasPrefix("t1 · ") && line.text.hasSuffix(": Which folder for the plan?") && line.threads.first?.card?.noteThread == t1.projectKey
            } == true
        }
        XCTAssertTrue(coordinatorRows, "the thread's question shows in the coordinator chat, and its name opens the thread")
        XCTAssertEqual(controller.agentPaneController.view?.transcript.hidesRelays, false)
        // A thread may say pass_on "none" (agents fill every field), and null means not given.
        let plain = await projectCall(threadMCP, "message_thread", ["thread": "t9", "text": "hi", "pass_on": "none"])
        XCTAssertTrue(plain.text.contains("No such thread"), plain.text)
        let null = await projectCall(threadMCP, "message_thread", ["thread": "t9", "text": "hi", "pass_on": NSNull()])
        XCTAssertTrue(null.text.contains("No such thread"), null.text)
        _ = await waitUntil(timeout: 8) { t1.phase == .ready && t2.phase == .ready && t3.phase == .ready }
        _ = rig
    }

    func testAForwardedMessageCountsAsThePersonsForAlwaysAllow() async throws {
        let guardDelay = AgentPanePermissionCard.answerGuardDelay
        AgentPanePermissionCard.answerGuardDelay = 0
        addTeardownBlock { MainActor.assumeIsolated { AgentPanePermissionCard.answerGuardDelay = guardDelay } }
        let rig = paneRig()
        let (controller, _, space, _) = try coordinatorProject("fwd-perm-site")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Go")
        let mcp = try projectMCP(coordinator)
        let started = await projectCall(mcp, "start_thread", ["agent": "claude", "task": "Wait for the person's go-ahead."])
        XCTAssertFalse(started.isError, started.text)
        _ = await waitUntil(timeout: 8) { ProjectSpaces.threads(in: space.id).first?.phase == .ready }
        let thread = try XCTUnwrap(ProjectSpaces.threads(in: space.id).first)
        func waitingCard() -> AgentPaneCard? {
            coordinator.entries.compactMap { if case .card(let card) = $0.kind, card.isWaiting { card } else { nil } }.first
        }

        // The person's "[ask]" in the coordinator chat (its own fake agent asks too: they answer it there).
        XCTAssertTrue(coordinator.send("[ask] clean the build folder", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 8) { coordinator.pendingPermission != nil }
        coordinator.answerPermission(requestID: coordinator.pendingPermission?.id, optionID: "allow")
        _ = await waitUntil(timeout: 8) { coordinator.phase == .ready }
        let forwarded = await projectCall(mcp, "message_thread", ["thread": "t1", "pass_on": "latest"])
        XCTAssertFalse(forwarded.isError, forwarded.text)
        _ = await waitUntil(timeout: 8) { thread.pendingPermission != nil && waitingCard() != nil }
        let card = try XCTUnwrap(waitingCard())
        guard case .permission(let key, _, let requestID, _, _, let offersAlways, nil) = card.kind else { return XCTFail("a question card") }
        XCTAssertTrue(offersAlways, "the person's own words, forwarded: a rule may be made on them")
        XCTAssertNil(ProjectCoordinator.alwaysWithheld(thread: key, requestID: requestID))
        thread.answerPermission(requestID: thread.pendingPermission?.id, optionID: "reject")
        _ = await waitUntil(timeout: 8) { thread.phase == .ready && waitingCard() == nil }

        // After a note from the coordinator alone: Allow once and Deny, and why.
        let note = await projectCall(mcp, "message_thread", ["thread": "t1", "text": "[ask] and the cache too"])
        XCTAssertFalse(note.isError, note.text)
        _ = await waitUntil(timeout: 8) { thread.pendingPermission != nil && waitingCard() != nil }
        let second = try XCTUnwrap(waitingCard())
        guard case .permission(let key2, _, let requestID2, _, _, let offersAlways2, nil) = second.kind else { return XCTFail("a question card") }
        XCTAssertFalse(offersAlways2)
        XCTAssertEqual(ProjectCoordinator.alwaysWithheld(thread: key2, requestID: requestID2),
                       "Asked after a message from the coordinator, not you, so there's no Always allow.")
        thread.answerPermission(requestID: thread.pendingPermission?.id, optionID: "reject")
        _ = await waitUntil(timeout: 8) { thread.phase == .ready && waitingCard() == nil }

        // The person's words with a note from the coordinator: the note isn't theirs, so no Always allow either.
        XCTAssertTrue(coordinator.send("[ask] the logs too", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 8) { coordinator.pendingPermission != nil }
        coordinator.answerPermission(requestID: coordinator.pendingPermission?.id, optionID: "allow")
        _ = await waitUntil(timeout: 8) { coordinator.phase == .ready }
        let withNote = await projectCall(mcp, "message_thread", ["thread": "t1", "pass_on": "latest", "text": "Only the old logs."])
        XCTAssertFalse(withNote.isError, withNote.text)
        XCTAssertTrue(withNote.text.contains("Always allow don't apply"), withNote.text)
        _ = await waitUntil(timeout: 8) { thread.pendingPermission != nil && waitingCard() != nil }
        let third = try XCTUnwrap(waitingCard())
        guard case .permission(let key3, _, let requestID3, _, _, let offersAlways3, nil) = third.kind else { return XCTFail("a question card") }
        XCTAssertFalse(offersAlways3)
        XCTAssertEqual(ProjectCoordinator.alwaysWithheld(thread: key3, requestID: requestID3),
                       "Your message came with a note from the coordinator, so there's no Always allow.")
        thread.answerPermission(requestID: thread.pendingPermission?.id, optionID: "reject")
        _ = await waitUntil(timeout: 8) { thread.phase == .ready }
        _ = rig
    }

    func testAForwardedCodexCommandGoesAsTheCommandAlone() async throws {
        let rig = paneRig()
        rig.launcher.choiceList = [AgentPaneAgentKind.claude, .codex].map { kind in
            AgentPaneAgentChoice(kind: kind, displayName: "Agent \(kind.rawValue)", isAvailable: true, unavailableReason: nil, models: [])
        }
        let (controller, _, space, _) = try coordinatorProject("fwd-codex")
        let asked = "/review the login code"
        let coordinator = try await paneCoordinator(controller, space.id, message: asked)
        let mcp = try projectMCP(coordinator)
        // (Second review) Codex's own commands take only typed words: Aere's line about the forward would make it refuse.
        let started = await projectCall(mcp, "start_thread", ["agent": "codex", "title": "Login review", "task": "Report what you find."])
        XCTAssertFalse(started.isError, started.text)
        let sent = await waitUntil(timeout: 8) { rig.launcher.clients.flatMap(\.prompts).contains { $0.first == .text(asked) } }
        XCTAssertTrue(sent)
        let prompt = try XCTUnwrap(rig.launcher.clients.flatMap(\.prompts).first { $0.first == .text(asked) })
        XCTAssertEqual(prompt, [.text(asked)], "the command alone")
    }
}

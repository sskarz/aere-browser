@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (2026-12-25) What sticks with Aere whichever agent runs: after a switch the new agent looks up the whole earlier chat
/// (`EarlierChats`), and chats outside projects share a memory (`ChatMemory`). Asked through Aere's own MCP server.
extension AgentPaneE2ETests {
    /// Folders of the test's own, for the records and the notes.
    private func useOwnFolders() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("earlier-e2e-\(UUID().uuidString)", isDirectory: true)
        EarlierChats.resetForTests()
        EarlierChats.folderOverride = folder.appendingPathComponent("Earlier Chats", isDirectory: true)
        ProjectMemoryTool.folderOverride = folder.appendingPathComponent("Memory", isDirectory: true)
        ChatCopies.resetForTests()
        ChatCopies.folderOverride = folder.appendingPathComponent("Chat Copies", isDirectory: true)
        addTeardownBlock {
            MainActor.assumeIsolated {
                EarlierChats.resetForTests()
                EarlierChats.folderOverride = nil
                ChatCopies.resetForTests()
                ChatCopies.folderOverride = nil
                ProjectMemoryTool.folderOverride = nil
                ProjectMemoryTool.resetForTests()
            }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func instructions(_ probe: ProjectMCPProbe) async -> String {
        let hello = await projectRequest(probe, "initialize", ["protocolVersion": "2025-06-18"])
        return ((hello?["result"] as? [String: Any])?["instructions"] as? String) ?? ""
    }

    private func switchAgent(to kind: AgentPaneAgentKind, _ rig: PaneRig, _ panes: AgentPaneController, _ window: NSWindow) async throws -> AgentPaneChat {
        let old = panes.chat
        _ = try paneOpenMenu("agent", in: window)
        paneClick(try paneFind("aere.agentPane.agent.\(kind.rawValue)", in: window), in: window)
        let switched = await waitUntil(timeout: 8) {
            panes.chat !== old && panes.chat?.choice.kind == kind && panes.chat?.phase == .ready
        }
        XCTAssertTrue(switched, "\(panes.chats.map(\.choice.kind))")
        return try XCTUnwrap(panes.chat)
    }

    func testAfterASwitchTheNewAgentReadsTheWholeEarlierChat() async throws {
        useOwnFolders()
        let rig = paneRig()
        rig.launcher.choiceList = [AgentPaneAgentKind.claude, .codex].map {
            AgentPaneAgentChoice(kind: $0, displayName: $0 == .claude ? "Claude Code" : "Codex", isAvailable: true, unavailableReason: nil, models: [])
        }
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        _ = try await paneOpenChat(rig, in: controller, window: window)
        try await paneSend("rename the export button", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        try await paneSend("and make it blue", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let first = try XCTUnwrap(panes.chat)
        let before = await projectToolNames(try projectMCP(first))
        XCTAssertFalse(before.contains(EarlierChatTool.name), "nothing came before this chat")

        let codex = try await switchAgent(to: .codex, rig, panes, window)
        let codexClient = try XCTUnwrap(rig.launcher.clients.last)
        XCTAssertEqual(codex.projectKey, first.projectKey, "the same chat")
        XCTAssertTrue(EarlierChats.has(codex.projectKey))
        XCTAssertEqual(codex.title, first.title, "the chat that goes on keeps its name")
        let mcp = try projectMCP(codex)
        let said = await instructions(mcp)
        XCTAssertTrue(said.contains(EarlierChatTool.role), said)
        let names = await projectToolNames(mcp)
        XCTAssertEqual(names.last, EarlierChatTool.name)
        let read = await projectCall(mcp, EarlierChatTool.name)
        XCTAssertFalse(read.isError, read.text)
        XCTAssertTrue(read.text.contains("1. The person: rename the export button"), read.text)
        XCTAssertTrue(read.text.contains("and make it blue"), "not only what the note says")
        let found = await projectCall(mcp, EarlierChatTool.name, ["query": "BLUE"])
        XCTAssertTrue(found.text.contains("and make it blue"), found.text)
        XCTAssertFalse(found.text.contains("rename the export button"))

        // Back again once it has answered: both earlier agents, and the note says what the person asked, not what Aere's last note said.
        try await paneSend("is it done", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        XCTAssertTrue(codexClient.allSentText.contains(EarlierChatTool.name), "it knows where to look")
        let back = try await switchAgent(to: .claude, rig, panes, window)
        XCTAssertFalse(back === first)
        let note = self.note(back)
        XCTAssertTrue(note.contains("What it was asked:\nrename the export button"), note)
        // (The stand-in agent repeats what it got, so the note's first line can come again further down.)
        XCTAssertTrue(note.hasPrefix("Picking up from \"rename the export button\" (Codex)."), note)
        XCTAssertEqual(back.title, first.title)
        let backMCP = try projectMCP(back)
        let all = await projectCall(backMCP, EarlierChatTool.name)
        XCTAssertTrue(all.text.contains("with Claude Code") && all.text.contains("with Codex"), all.text)

        // Each line has the agent that took over there.
        let lines = try paneView(controller).transcript.pickUpRows
        XCTAssertEqual(lines.map(\.line), ["Codex picks up", "Claude Code picks up"])
        XCTAssertEqual(lines.map(\.agents.before), ["Claude Code", "Codex"])

        // Claude Code has nothing of it yet, so Codex goes on as before. A name the chat was given stays, whatever its agent would call it.
        back.rename("Export button")
        _ = try back.attachments.add(data: Data("notes".utf8), name: "notes.txt", mimeType: "text/plain")
        let again = try await switchAgent(to: .codex, rig, panes, window)
        XCTAssertTrue(again === codex)
        XCTAssertEqual(again.attachments.pending.map(\.name), ["notes.txt"], "what wasn't sent yet comes along, and waits")
        XCTAssertTrue(again.entries.allSatisfy(\.attachments.isEmpty), "it isn't sent with the summary")
        XCTAssertEqual(back.attachments.pending.count, 0)
        codexClient.emitForTests(.title("Something Else Entirely"))
        codexClient.emitForTests(.messageChunk("heard"))
        _ = await waitUntil(timeout: 3) { again.entries.contains { if case .agent(let text) = $0.kind { text.contains("heard") } else { false } } }
        XCTAssertEqual(again.title, "Export button")
    }

    /// (Mini, 2026-12-25) The earlier chat's agent can't open it any more: nothing is promised that isn't there. One that is still
    /// being opened is waited for.
    func testAChatThatCannotBeReadPromisesNothing() async throws {
        useOwnFolders()
        let rig = paneRig()
        let codex = AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil, models: [])
        let claude = AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: [])
        rig.launcher.choiceList = [claude, codex]
        rig.launcher.historyByKind[.claude] = [AgentChatSessionSummary(id: "old-trip", title: "", cwd: nil, updatedAt: nil)]
        rig.launcher.replay["old-trip"] = [("Two days in Porto", "Start in Ribeira.")]
        let (controller, _) = try paneWindow()
        let panes = controller.agentPaneController
        let trip = AgentPaneResume(id: "old-trip", cwd: nil, title: "A weekend in Porto")

        rig.launcher.startErrorsByKind[.claude] = .launchFailed("The agent stopped (exit 1).")
        let gone = try XCTUnwrap(panes.startChat(claude, resume: trip))
        _ = await waitUntil(timeout: 5) { gone.hasFailed }
        XCTAssertTrue(gone.isUnread)
        panes.open(animated: false)
        panes.switchAgent(of: gone, to: codex)
        _ = await waitUntil(timeout: 8) { panes.chat !== gone && !self.note(panes.chat ?? gone).isEmpty }
        let next = try XCTUnwrap(panes.chat)
        XCTAssertEqual(next.choice.kind, .codex)
        XCTAssertTrue(note(next).contains("What was said there can't be read: Claude Code couldn't open it."), note(next))
        XCTAssertFalse(note(next).contains(EarlierChatTool.name), note(next))
        XCTAssertFalse(next.carriesOnByItself, "there is nothing to go on with")
        XCTAssertEqual(try paneView(controller).transcript.pickUpRows.last?.told.map(\.text), ["Claude Code couldn't open what was said."], "the line says so")
        XCTAssertFalse(EarlierChats.hasWords(next.projectKey))
        XCTAssertEqual(next.projectKey, gone.projectKey, "its artifacts stay in reach")
        let names = await projectToolNames(try projectMCP(next))
        XCTAssertFalse(names.contains(EarlierChatTool.name))

        panes.closeChat(next, ask: false)

        // Picked while its agent still brings it back.
        rig.launcher.startErrorsByKind = [:]
        rig.launcher.holdsLoads = true
        let slow = try XCTUnwrap(panes.startChat(claude, resume: trip))
        _ = await waitUntil(timeout: 5) { rig.launcher.clients.last?.loaded == ["old-trip"] }
        XCTAssertTrue(slow.isBeingReopened)
        panes.switchAgent(of: slow, to: codex)
        XCTAssertNotNil(slow.agentSwitch, "it waits")
        let early = await waitUntil(timeout: 0.4) { panes.chat !== slow }
        XCTAssertFalse(early, "it waits")
        rig.launcher.holdsLoads = false
        _ = await waitUntil(timeout: 8) { panes.chat !== slow && !self.note(panes.chat ?? slow).isEmpty }
        let after = try XCTUnwrap(panes.chat)
        XCTAssertTrue(note(after).contains("Two days in Porto"), note(after))
        XCTAssertTrue(EarlierChats.has(after.projectKey))
    }

    private func choice(_ kind: AgentPaneAgentKind, isThere: Bool = true) -> AgentPaneAgentChoice {
        AgentPaneAgentChoice(kind: kind, displayName: AereAgent(kind: kind).displayName, isAvailable: isThere,
                             unavailableReason: isThere ? nil : "Not on this Mac yet.", models: [])
    }

    /// What the chat's last agent was told of it.
    private func note(_ chat: AgentPaneChat) -> String {
        chat.entries.last { EarlierChats.isNote(from: $0.from) }.flatMap { if case .user(let text, _) = $0.kind { text } else { nil } } ?? ""
    }

    /// Who said what, without Aere's own lines and the tools.
    private func said(_ chat: AgentPaneChat) -> [String] {
        chat.entries.compactMap { entry in
            switch entry.kind {
            case .user(let text, _): entry.from.map { "\($0): " + text.prefix { !$0.isNewline } } ?? "person: \(text)"
            case .agent(let text): "agent: \(text)"
            default: nil
            }
        }
    }

    private func notices(_ chat: AgentPaneChat) -> [String] {
        chat.entries.compactMap { if case .notice(let text, _) = $0.kind { text } else { nil } }
    }

    /// A chat of Claude Code's with one message, closed again. Its row, and what was said in it.
    private func closedChat(_ words: String, _ rig: PaneRig, _ controller: BrowserWindowController, _ window: NSWindow) async throws -> (AgentPaneLastChat, [String]) {
        let panes = controller.agentPaneController
        _ = try await paneOpenChat(rig, in: controller, window: window)
        try await paneSend(words, controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let chat = try XCTUnwrap(panes.chat), rows = said(chat)
        XCTAssertEqual(rows.first, "person: \(words)")
        XCTAssertGreaterThan(rows.count, 1)
        panes.closeChat(chat, ask: false)
        let saved = try XCTUnwrap(AgentPaneRecentChats.load().first)
        XCTAssertEqual(saved.wireKey, chat.projectKey)
        ChatCopies.flushNow()
        XCTAssertTrue(ChatCopies.has(saved.wireKey, profile: saved.profileID))
        return (saved, rows)
    }

    private func open(_ saved: AgentPaneLastChat, in panes: AgentPaneController) async throws -> AgentPaneChat {
        let before = panes.chat
        panes.recentPicked(AgentPaneRecentItem(kind: saved.kind, title: saved.title ?? "", state: "", target: .saved(saved)))
        _ = await waitUntil(timeout: 5) { panes.chat !== before && panes.chat.map { $0.hasFailed || $0.phase == .ready } == true }
        let chat = try XCTUnwrap(panes.chat)
        XCTAssertFalse(chat === before)
        return chat
    }

    /// (2026-12-25) Aere's own copy: the agent of a chat outside projects is signed out, or not on this Mac any more. What was said
    /// shows all the same, another agent goes on from it, and once the agent is back the chat is its own again.
    func testAChatWhoseAgentIsGoneShowsAeresCopy() async throws {
        useOwnFolders()
        let rig = paneRig()
        rig.launcher.choiceList = [choice(.claude), choice(.codex)]
        rig.launcher.claudeKeepsSessions()
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        let (saved, rows) = try await closedChat("rename the export button", rig, controller, window)

        rig.launcher.startErrorsByKind[.claude] = .notSignedIn("Please run /login")
        let signedOut = try await open(saved, in: panes)
        XCTAssertTrue(signedOut.hasFailed)
        XCTAssertFalse(signedOut.isUnread)
        XCTAssertEqual(said(signedOut), rows)
        XCTAssertEqual(notices(signedOut).last, AgentPaneChat.signedOutLine("Claude Code", goesOn: true))
        XCTAssertEqual(signedOut.projectKey, saved.wireKey)
        XCTAssertFalse(ProjectSpaces.savedChats().contains { $0.wireKey == saved.wireKey }, "listed once")

        panes.switchAgent(of: signedOut, to: choice(.codex))
        _ = await waitUntil(timeout: 8) { panes.chat !== signedOut && panes.chat?.phase == .ready && (panes.chat?.entries.count ?? 0) >= 2 }
        let codex = try XCTUnwrap(panes.chat)
        XCTAssertEqual(codex.choice.kind, .codex)
        XCTAssertEqual(said(codex), rows + ["your chat with Claude Code: Picking up from \"rename the export button\" (Claude Code)."])
        let read = await projectCall(try projectMCP(codex), EarlierChatTool.name)
        XCTAssertTrue(read.text.contains("1. The person: rename the export button"), read.text)
        // Closed before Codex got anything: it is still Claude Code's.
        panes.closeChat(codex, ask: false)
        ChatCopies.flushNow()
        XCTAssertEqual(AgentPaneRecentChats.load().map(\.sessionID), [saved.sessionID])

        // Taken off this Mac.
        AgentPaneSignInMemory.clear()
        rig.launcher.startErrorsByKind = [:]
        rig.launcher.choiceList = [choice(.claude, isThere: false), choice(.codex)]
        panes.loadChoices()
        _ = await waitUntil(timeout: 5) { panes.knownChoices.contains { $0.kind == .claude && !$0.isAvailable } }
        let starts = rig.launcher.clients.count
        let away = try await open(saved, in: panes)
        XCTAssertTrue(away.hasFailed)
        XCTAssertEqual(said(away), rows)
        XCTAssertEqual(rig.launcher.clients.count, starts, "nothing to start")
        XCTAssertTrue(notices(away).last?.contains("isn't set up on this Mac") == true, "\(notices(away))")
        panes.closeChat(away, ask: false)
        ChatCopies.flushNow()
        let kept = await ChatCopies.copy(of: saved.wireKey, profile: saved.profileID)
        XCTAssertEqual(kept?.entries.filter { $0.type != "activity" }.count, rows.count, "its copy stays as it was")

        // Back: the agent's own is what shows.
        rig.launcher.choiceList = [choice(.claude), choice(.codex)]
        rig.launcher.replay[saved.sessionID] = [("rename the export button", "Done, and told by the agent.")]
        panes.loadChoices()
        _ = await waitUntil(timeout: 5) { panes.knownChoices.contains { $0.kind == .claude && $0.isAvailable } }
        let back = try await open(saved, in: panes)
        XCTAssertEqual(back.phase, .ready)
        XCTAssertEqual(back.agentSessionID, saved.sessionID)
        XCTAssertEqual(said(back), ["person: rename the export button", "agent: Done, and told by the agent."])
        XCTAssertNil(back.openingNote)
    }

    /// (2026-12-25) The agent doesn't have the session any more: the same chat goes on in a new one. Nothing is sent by opening it.
    func testAChatWhoseSessionIsGoneGoesOnInANewOne() async throws {
        useOwnFolders()
        let rig = paneRig()
        rig.launcher.choiceList = [choice(.claude)]
        rig.launcher.claudeKeepsSessions()
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        let (closed, rows) = try await closedChat("rename the export button", rig, controller, window)
        // (The stand-in agent knows every session it made: this is one it never heard of.)
        AgentPaneRecentChats.remove(closed.sessionID)
        var saved = closed
        (saved.key, saved.sessionID, saved.title) = (closed.wireKey, "cleaned-up", "Export button")
        AgentPaneRecentChats.record(saved)

        // Only looked at: it is still the chat in the list, to look at again.
        for _ in 0..<2 {
            let looked = try await open(saved, in: panes)
            XCTAssertEqual(looked.phase, .ready, "\(notices(looked))")
            XCTAssertEqual(said(looked), rows)
            XCTAssertTrue(notices(looked).last?.hasSuffix("so it carries on in a new session.") == true, "\(notices(looked))")
            XCTAssertEqual(rig.launcher.clients.last?.prompts.count, 0, "opening it sends nothing")
            XCTAssertEqual(looked.listedSessionID, "cleaned-up")
            XCTAssertTrue(ProjectSpaces.savedChats().isEmpty, "listed once")
            panes.closeChat(looked, ask: false)
            XCTAssertEqual(ProjectSpaces.savedChats().map(\.sessionID), ["cleaned-up"])
        }

        let chat = try await open(saved, in: panes)
        try await paneSend("and make it blue", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        XCTAssertEqual(chat.projectKey, saved.wireKey, "the same chat")
        XCTAssertEqual(Array(said(chat).prefix(rows.count + 2)), rows + ["your chat with Claude Code: Picking up from \"Export button\" (Claude Code).",
                                                                       "person: and make it blue"])
        XCTAssertEqual(rig.launcher.clients.last?.prompts.count, 1, "the note and the message in one turn")
        chat.handle(.title("Make it blue"))
        XCTAssertEqual(chat.title, "Export button", "the new session doesn't name it anew")
        let read = await projectCall(try projectMCP(chat), EarlierChatTool.name)
        XCTAssertTrue(read.text.contains("1. The person: rename the export button"), read.text)
        let list = AgentPaneRecentChats.load()
        XCTAssertEqual(list.map(\.wireKey), [saved.wireKey], "one row, the same")
        XCTAssertEqual(list.first?.sessionID, chat.agentSessionID)
        XCTAssertEqual(list.first?.earlierSessions, ["cleaned-up"], "deleted with it, if the agent has it after all")

        // Opened again: the agent has only the end of it, Aere the rest.
        let note = try XCTUnwrap(chat.entries.compactMap { if case .user(let text, _) = $0.kind, EarlierChats.isNote(text: text) { text } else { nil } }.first)
        panes.closeChat(chat, ask: false)
        ChatCopies.flushNow()
        rig.launcher.replay[try XCTUnwrap(list.first?.sessionID)] = [(note + "\n\nand make it blue", "Blue.")]
        let again = try await open(try XCTUnwrap(list.first), in: panes)
        XCTAssertEqual(again.agentSessionID, list.first?.sessionID)
        XCTAssertEqual(said(again), Array(said(chat).prefix(rows.count + 2)) + ["agent: Blue."])
        XCTAssertNil(again.openingNote, "its agent has it")

        // Deleted for good: nothing of it stays.
        AgentChatRemoval.forget([.init(kind: .claude, id: try XCTUnwrap(list.first?.sessionID))], profileID: saved.profileID, askAgents: false, told: [],
                                saved: list.first, window: nil)
        ChatCopies.flushNow()
        XCTAssertTrue(ChatCopies.has(saved.wireKey, profile: saved.profileID), "still open")
        AgentPaneRecentChats.clear()
        panes.closeChat(again, ask: false)
        AgentChatRemoval.forget([.init(kind: .claude, id: try XCTUnwrap(list.first?.sessionID))], profileID: saved.profileID, askAgents: false, told: [],
                                saved: list.first, window: nil)
        ChatCopies.flushNow()
        XCTAssertFalse(ChatCopies.has(saved.wireKey, profile: saved.profileID))
    }

    /// (2026-12-25, review) What the agent tells never takes the place of more that Aere has: an agent that tells nothing of a chat, and
    /// only the end of it the next time.
    func testTheCopyNeverGetsShorter() async throws {
        useOwnFolders()
        let rig = paneRig()
        rig.launcher.choiceList = [choice(.claude)]
        rig.launcher.claudeKeepsSessions()
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        let (saved, rows) = try await closedChat("rename the export button", rig, controller, window)

        let silent = try await open(saved, in: panes)
        XCTAssertEqual(silent.phase, .ready)
        XCTAssertEqual(said(silent), rows)
        XCTAssertNil(silent.openingNote, "its agent has the session")
        try await paneSend("and make it blue", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        XCTAssertEqual(Array(said(silent).prefix(rows.count + 1)), rows + ["person: and make it blue"])
        let all = said(silent)
        XCTAssertGreaterThan(all.count, rows.count + 1)
        panes.closeChat(silent, ask: false)

        // Stopped or quit half way: the agent has the question without its answer.
        let first = String(rows[1].dropFirst("agent: ".count))
        for last in ["", "You said"] {
            rig.launcher.replay[saved.sessionID] = [("rename the export button", first), ("and make it blue", last)]
            let cut = try await open(saved, in: panes)
            XCTAssertEqual(said(cut), all)
            panes.closeChat(cut, ask: false)
        }

        // With one more, written where the agent has its own window.
        rig.launcher.replay[saved.sessionID] = [("and make it blue", "Blue."), ("and round", "Round.")]
        for _ in 0..<2 {
            let ending = try await open(saved, in: panes)
            XCTAssertEqual(said(ending), rows + ["person: and make it blue", "agent: Blue.", "person: and round", "agent: Round."])
            panes.closeChat(ending, ask: false)
        }
    }

    /// (Review 2026-12-29) A coordinator's answer to a chat outside projects stays that coordinator's when the chat is opened again (its
    /// agent tells it as the person's words, with Aere's line), and for another agent that takes over.
    func testAnotherAgentsMessageNeverTurnsIntoThePersons() async throws {
        useOwnFolders()
        let rig = paneRig()
        rig.launcher.choiceList = [choice(.claude), choice(.codex)]
        rig.launcher.claudeKeepsSessions()
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        _ = try await paneOpenChat(rig, in: controller, window: window)
        try await paneSend("Ask the app for its colour", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let chat = try XCTUnwrap(panes.chat), source = "the coordinator of “Browser”"
        XCTAssertTrue(chat.deliver("Red", from: source))
        _ = await waitUntil(timeout: 8) { chat.phase == .ready && self.said(chat).contains("\(source): Red") }
        let rows = said(chat), told = AgentPaneChat.sentText("Red", from: source)
        XCTAssertEqual(rows.filter { $0.hasPrefix("person: ") }.count, 1)
        panes.closeChat(chat, ask: false)
        ChatCopies.flushNow()
        let saved = try XCTUnwrap(AgentPaneRecentChats.load().first)

        // The agent tells all of it, less than Aere has, or it with no copy of Aere's.
        func answer(_ row: Int) -> String { String(rows[row].dropFirst("agent: ".count)) }
        for (turns, hasCopy) in [([("Ask the app for its colour", answer(1)), (told, answer(3))], true), ([("Ask the app for its colour", answer(1))], true),
                                 ([("Ask the app for its colour", answer(1)), (told, answer(3))], false)] {
            rig.launcher.replay[saved.sessionID] = turns
            if !hasCopy { ChatCopies.forget([saved.wireKey]) }
            let back = try await open(saved, in: panes)
            XCTAssertEqual(said(back), rows, "\(turns.count) \(hasCopy)")
            XCTAssertFalse(back.latestMessageIsThePersons)
            panes.closeChat(back, ask: false)
        }

        // Another agent takes over, and the next message is a coordinator's: the note that goes with it doesn't call it the person's.
        let last = try await open(saved, in: panes)
        let title = last.title
        let codex = try await switchAgent(to: .codex, rig, panes, window)
        XCTAssertTrue(note(codex).hasSuffix(AgentPickUp.personFollows))
        XCTAssertFalse(note(codex).contains("What it was asked last"), "nor is Red what it was asked: \(note(codex))")
        let client = try XCTUnwrap(rig.launcher.clients.last)
        XCTAssertTrue(codex.deliver("Or blue", from: source))
        _ = await waitUntil(timeout: 8) { codex.phase == .ready && client.allSentText.contains("Or blue") }
        XCTAssertTrue(client.allSentText.contains(AgentPickUp.messageFollows), client.allSentText)
        XCTAssertFalse(client.allSentText.contains(AgentPickUp.personFollows), client.allSentText)
        XCTAssertTrue(note(codex).hasSuffix(AgentPickUp.messageFollows), "the chat shows what was sent")
        XCTAssertEqual(codex.title, title, "nor does it name the chat")
    }

    /// (2026-12-25, review) A session that can't be opened once goes on in a new one, but the person opened the first from the agent's
    /// History too: deleting the one chat leaves the other. A signed-out agent's chat takes the next message once the agent is back.
    func testDeletingAChatThatWentOnLeavesTheOneOpenedFromTheHistory() async throws {
        useOwnFolders()
        let rig = paneRig()
        rig.launcher.choiceList = [choice(.claude)]
        rig.launcher.claudeKeepsSessions()
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        let (first, rows) = try await closedChat("rename the export button", rig, controller, window)

        rig.launcher.replay[first.sessionID] = [("rename the export button", "Half of it")]
        rig.launcher.loadsFailAfterReplay = true
        let chat = try await open(first, in: panes)
        XCTAssertEqual(said(chat), rows, "half a replay isn't what shows")

        // Stopped while it waited for its turn: the agent has nothing yet, so the note goes with the next message, and is there once.
        let slots = AgentRunSlots.shared.chosenLimit, other = AgentRunSlots.Ticket {}
        AgentRunSlots.shared.chosenLimit = 1
        AgentRunSlots.shared.enqueue(other)
        try await paneSend("never mind", controller: controller, window: window)
        XCTAssertEqual(chat.phase, .waiting)
        XCTAssertEqual(chat.listedSessionID, first.sessionID)
        chat.cancel()
        _ = await paneWaitTurn(controller)
        XCTAssertEqual(AgentPaneRecentChats.load().map(\.sessionID), [first.sessionID])
        AgentRunSlots.shared.finish(other)
        AgentRunSlots.shared.chosenLimit = slots
        try await paneSend("and make it blue", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let prompt = try XCTUnwrap(rig.launcher.clients.last?.prompts.last)
        XCTAssertTrue(prompt.contains { if case .text(let text) = $0 { EarlierChats.isNote(text: text) } else { false } }, "\(prompt)")
        // (The stand-in agent says again what it was told.)
        XCTAssertEqual(said(chat).filter { !$0.hasPrefix("agent: ") && $0.contains(EarlierChats.noteStart) }.count, 1, "\(said(chat))")
        let went = try XCTUnwrap(chat.agentSessionID)
        XCTAssertEqual(AgentPaneRecentChats.load().map(\.sessionID), [went])

        var fromHistory = AgentPaneLastChat(kind: .claude, sessionID: first.sessionID, cwd: nil, title: "From the history")
        fromHistory.profileID = first.profileID
        fromHistory.key = AgentPaneRecentChats.freeKey(of: first.sessionID, kind: .claude)
        AgentPaneRecentChats.record(fromHistory)
        let deleting = try XCTUnwrap(AgentChatRemoval.begin(kind: .claude, sessionID: went, title: "", profileID: first.profileID, open: chat, in: controller))
        AgentChatRemoval.finish(deleting, askAgent: true)
        await AgentChatRemoval.waitForAgentDeletes()
        XCTAssertEqual(AgentPaneRecentChats.load().map(\.sessionID), [first.sessionID])
        XCTAssertEqual(rig.launcher.deletedSessions, [went])
        ChatCopies.flushNow()
        XCTAssertFalse(ChatCopies.has(first.wireKey, profile: first.profileID))

        rig.launcher.loadsFailAfterReplay = false
        rig.launcher.startErrorsByKind[.claude] = .notSignedIn("Please run /login")
        let signedOut = try await open(fromHistory, in: panes)
        XCTAssertTrue(signedOut.hasFailed)
        XCTAssertFalse(signedOut.takesMessageAgain, "there is no copy of it")
        panes.closeChat(signedOut, ask: false)
        ChatCopies.save(ChatCopy(entries: [.init(type: "user", text: "rename the export button")]), of: fromHistory.wireKey, profile: try XCTUnwrap(first.profileID))
        let read = try await open(fromHistory, in: panes)
        XCTAssertTrue(read.takesMessageAgain)
        rig.launcher.startErrorsByKind = [:]
        window.makeFirstResponder(try paneView(controller).composer)
        driver.typeKeys("and green", in: window)
        driver.pressReturn(in: window)
        let isSent = await waitUntil(timeout: 8) { panes.chat !== read && panes.chat?.phase == .ready && rig.launcher.clients.last?.prompts.count == 1 }
        XCTAssertTrue(isSent)
        XCTAssertEqual(panes.chat?.agentSessionID, first.sessionID)
        XCTAssertEqual(said(try XCTUnwrap(panes.chat)).prefix(3), ["person: rename the export button", "agent: Half of it", "person: and green"])
    }

    /// (2026-12-25, review and hand test) An agent that says it is signed out when it opens the old session, or at the first message in
    /// a new one: the chat stays the one of its old session. Not when it had begun to answer.
    func testASignedOutAgentKeepsTheChatsSession() async throws {
        useOwnFolders()
        let rig = paneRig()
        rig.launcher.choiceList = [choice(.claude)]
        rig.launcher.claudeKeepsSessions()
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        let (saved, rows) = try await closedChat("rename the export button", rig, controller, window)
        let line = AgentPaneChat.signedOutLine("Claude Code", goesOn: true)

        rig.launcher.loadsFailAfterReplay = true
        rig.launcher.loadError = .notSignedIn("Authentication required")
        let opened = try await open(saved, in: panes)
        XCTAssertTrue(opened.hasFailed)
        XCTAssertEqual(said(opened), rows)
        XCTAssertEqual(notices(opened), [line], "said once, and no new session")
        XCTAssertNil(opened.agentSessionID)
        panes.closeChat(opened, ask: false)
        XCTAssertEqual(AgentPaneRecentChats.load().map(\.sessionID), [saved.sessionID])

        rig.launcher.loadError = .protocolError("Internal error")
        let chat = try await open(saved, in: panes)
        XCTAssertEqual(chat.phase, .ready)
        for message in ["[signed-out] and make it blue", "/review [signed-out]"] {
            _ = chat.send(message, context: [], contextNames: nil)
            let isOver = await paneWaitTurn(controller)
            XCTAssertTrue(isOver)
            XCTAssertEqual(notices(chat).last, line)
            XCTAssertEqual(chat.listedSessionID, saved.sessionID)
            XCTAssertEqual(AgentPaneRecentChats.load().map(\.sessionID), [saved.sessionID])
            XCTAssertNotNil(chat.openingNote, "it goes with the next one")
        }
        _ = chat.send("[signed-out half way]", context: [], contextNames: nil)
        _ = await paneWaitTurn(controller)
        let went = try XCTUnwrap(chat.agentSessionID)
        XCTAssertNotEqual(went, saved.sessionID)
        XCTAssertEqual(chat.listedSessionID, went)
        XCTAssertNil(chat.openingNote, "the agent has it")
        XCTAssertEqual(notices(chat).last, line, "a chat with something in it goes on, also in its own session")
        XCTAssertEqual(AgentPaneRecentChats.load().map(\.sessionID), [went])
        panes.closeChat(chat, ask: false)
        ChatCopies.flushNow()
        let kept = await ChatCopies.copy(of: saved.wireKey, profile: saved.profileID)
        XCTAssertEqual(kept?.entries.last { $0.type == "agent" }?.text, "Half of the answer")
        XCTAssertFalse(rig.launcher.deletedSessions.contains(went))
    }

    func testChatsOutsideProjectsShareAMemoryUntilItIsSwitchedOff() async throws {
        useOwnFolders()
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        addTeardownBlock { MainActor.assumeIsolated { AereSettings.shared.setAgentsRemember(true) } }
        _ = try await paneOpenChat(rig, in: controller, window: window)
        try await paneSend("hello", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let chat = try XCTUnwrap(controller.agentPaneController.chat)
        let mcp = try projectMCP(chat)
        let empty = await instructions(mcp)
        XCTAssertTrue(empty.hasPrefix(ChatMemory.roleWhenEmpty + "\n\n" + AgentMCPServer.chatShows), empty)
        let names = await projectToolNames(mcp)
        XCTAssertTrue(names.contains(ProjectMemoryTool.name))
        XCTAssertFalse(names.contains("list_threads"))
        let saved = await projectCall(mcp, ProjectMemoryTool.name, [
            "command": "create", "path": "/memories/units.md",
            "file_text": "---\nname: Units\ndescription: Which units the person uses\n---\nMetric.\n"])
        XCTAssertFalse(saved.isError, saved.text)

        // Another chat of the same profile sees it and is told to look.
        let next = try projectMCP(chat)
        let told = await instructions(next)
        XCTAssertTrue(told.hasPrefix(ChatMemory.role), told)
        let view = await projectCall(next, ProjectMemoryTool.name, ["command": "view", "path": "/memories/units.md"])
        XCTAssertTrue(view.text.contains("Metric."), view.text)

        AereSettings.shared.setAgentsRemember(false)
        let refused = await projectCall(next, ProjectMemoryTool.name, ["command": "view", "path": "/memories"])
        XCTAssertTrue(refused.isError)
        XCTAssertTrue(refused.text.contains("turned memory across chats off"), refused.text)
        let off = await projectToolNames(try projectMCP(chat))
        XCTAssertFalse(off.contains(ProjectMemoryTool.name), "a new chat isn't offered it")
    }
}

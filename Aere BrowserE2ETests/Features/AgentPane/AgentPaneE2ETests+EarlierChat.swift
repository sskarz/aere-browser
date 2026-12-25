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
        addTeardownBlock {
            MainActor.assumeIsolated {
                EarlierChats.resetForTests()
                EarlierChats.folderOverride = nil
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
        let count = panes.chats.count
        _ = try paneOpenMenu("agent", in: window)
        paneClick(try paneFind("aere.agentPane.agent.\(kind.rawValue)", in: window), in: window)
        let switched = await waitUntil(timeout: 8) {
            panes.chats.count == count + 1 && panes.chat?.choice.kind == kind && panes.chat?.phase == .ready && (panes.chat?.entries.count ?? 0) >= 2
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
        XCTAssertTrue(AgentPaneController.lastSwitchPrivacyLine?.contains("whatever it looks up in this chat") == true)
        XCTAssertTrue(EarlierChats.has(codex.projectKey), "under the key the chat got with its session")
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

        // Back again: both earlier chats, and the note says what the person asked, not what Aere's last note said.
        let back = try await switchAgent(to: .claude, rig, panes, window)
        let note = try XCTUnwrap(back.entries.first.flatMap { entry -> String? in
            if case .user(let text, _) = entry.kind { text } else { nil }
        })
        XCTAssertTrue(note.contains("What it was asked:\nrename the export button"), note)
        // (The stand-in agent repeats what it got, so the note's first line can come again further down.)
        XCTAssertTrue(note.hasPrefix("Picking up from \"rename the export button\" (Codex)."), note)
        XCTAssertEqual(back.title, first.title)
        let backMCP = try projectMCP(back)
        let all = await projectCall(backMCP, EarlierChatTool.name)
        XCTAssertTrue(all.text.contains("with Claude Code") && all.text.contains("with Codex"), all.text)

        // The first chat is deleted: nobody can look it up any more.
        EarlierChats.forget([first.projectKey])
        let gone = await projectCall(backMCP, EarlierChatTool.name, ["query": "blue"])
        XCTAssertFalse(gone.text.contains("make it blue"), gone.text)

        // A name it was given stays, whatever the next agent would call the chat.
        back.rename("Export button")
        _ = try back.attachments.add(data: Data("notes".utf8), name: "notes.txt", mimeType: "text/plain")
        let again = try await switchAgent(to: .codex, rig, panes, window)
        XCTAssertEqual(again.attachments.pending.map(\.name), ["notes.txt"], "what wasn't sent yet comes along, and waits")
        XCTAssertTrue(again.entries.allSatisfy(\.attachments.isEmpty), "it isn't sent with the summary")
        XCTAssertEqual(back.attachments.pending.count, 0)
        rig.launcher.clients.last?.emitForTests(.title("Something Else Entirely"))
        rig.launcher.clients.last?.emitForTests(.messageChunk("heard"))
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
        func note(_ chat: AgentPaneChat) -> String {
            chat.entries.lazy.compactMap { if case .user(let text, _) = $0.kind { text } else { nil } }.first ?? ""
        }

        rig.launcher.startErrorsByKind[.claude] = .launchFailed("The agent stopped (exit 1).")
        let gone = try XCTUnwrap(panes.startChat(claude, resume: trip))
        _ = await waitUntil(timeout: 5) { gone.hasFailed }
        XCTAssertTrue(gone.isUnread)
        panes.switchAgent(of: gone, to: codex)
        _ = await waitUntil(timeout: 8) { panes.chat !== gone && !note(panes.chat ?? gone).isEmpty }
        let next = try XCTUnwrap(panes.chat)
        XCTAssertEqual(next.choice.kind, .codex)
        XCTAssertTrue(note(next).contains("What was said there can't be read: Claude Code couldn't open it."), note(next))
        XCTAssertFalse(note(next).contains(EarlierChatTool.name), note(next))
        XCTAssertNil(AgentPaneController.lastSwitchPrivacyLine, "nothing of it went anywhere")
        XCTAssertFalse(EarlierChats.hasWords(next.projectKey))
        let reach = await EarlierChats.keys(before: next.projectKey)
        XCTAssertEqual(reach, [gone.projectKey], "its artifacts stay in reach")
        let names = await projectToolNames(try projectMCP(next))
        XCTAssertFalse(names.contains(EarlierChatTool.name))

        // Picked while its agent still brings it back.
        rig.launcher.startErrorsByKind = [:]
        rig.launcher.holdsLoads = true
        let slow = try XCTUnwrap(panes.startChat(claude, resume: trip))
        _ = await waitUntil(timeout: 5) { rig.launcher.clients.last?.loaded == ["old-trip"] }
        XCTAssertTrue(slow.isBeingReopened)
        let count = panes.chats.count
        panes.switchAgent(of: slow, to: codex)
        XCTAssertNotNil(panes.switchWait, "it waits")
        let early = await waitUntil(timeout: 0.4) { panes.chats.count != count }
        XCTAssertFalse(early, "it waits")
        rig.launcher.holdsLoads = false
        _ = await waitUntil(timeout: 8) { panes.chat !== slow && !note(panes.chat ?? slow).isEmpty }
        let after = try XCTUnwrap(panes.chat)
        XCTAssertTrue(note(after).contains("Two days in Porto"), note(after))
        XCTAssertTrue(EarlierChats.has(after.projectKey))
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

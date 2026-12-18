@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (PR MCP servers & skills, 2026-12-17) In a real window with a fake agent behind the chat: a Claude Code chat in a
/// folder whose .mcp.json has servers nobody answered for asks first with a card ("Use these servers" / "Don't"), the
/// agent starts only after the answer, and the answer is kept where Claude Code keeps it (the folder's
/// .claude/settings.local.json); then "/mcp", which this agent doesn't list itself, opens its Tools & skills on the chat's
/// folder instead of going to the agent.
extension AgentPaneE2ETests {
    func testAFoldersMcpServersAreAskedAboutAndSlashMcpOpensTools() async throws {
        let rig = paneRig()
        addTeardownBlock { MainActor.assumeIsolated { ProjectSpaces.resetForTests() } }
        let home = URL(fileURLWithPath: "/tmp/aere-tools-home-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let harness = FakeToolsHarness(kind: .claude, servers: [])
        AgentToolsServices.testHome = home
        AgentToolsServices.testHarness = { $0 == .claude ? harness : nil }
        AgentPanePermissionCard.answerGuardDelay = 0
        addTeardownBlock {
            MainActor.assumeIsolated {
                AgentPanePermissionCard.answerGuardDelay = 0.5
                AgentToolsSheetController.current?.close()
                AgentToolsServices.testHome = nil
                AgentToolsServices.testHarness = nil
            }
            try? FileManager.default.removeItem(at: home)
        }
        let folder = try makePlainFolder("mcp-site")
        try #"{"mcpServers":{"aere-pr3-probe":{"command":"/bin/echo","args":["hi"]},"docs":{"type":"http","url":"https://docs.test/mcp"}}}"#
            .write(to: folder.appendingPathComponent(".mcp.json"), atomically: true, encoding: .utf8)
        let (controller, window) = try paneWindow()
        paneMakeProject(controller, controller.currentSpace.id, folder: folder)
        controller.agentPaneController.threadBoxRequested = true
        XCTAssertTrue(panePressShortcut(in: window))
        try await panePickAgent(.claude, window: window)
        let panes = controller.agentPaneController

        func waitingCard() -> AgentPaneEntry? {
            panes.chat?.entries.first { entry in
                if case .card(let card) = entry.kind, case .projectServers(_, _, nil) = card.kind { return true }
                return false
            }
        }
        let asked = await waitUntil(timeout: 5) { waitingCard() != nil }
        XCTAssertTrue(asked, "the chat asks before Claude Code starts: \(paneTranscriptText(controller))")
        let entry = try XCTUnwrap(waitingCard())
        let clientsBefore = rig.launcher.clients.count
        XCTAssertEqual(panes.chat?.phase, .starting, "Claude Code waits for the answer, as in its terminal")
        let waitingChat = try XCTUnwrap(panes.chat)
        XCTAssertEqual(AgentPaneChatStatus.of(waitingChat, needsYou: false).kind, .needsYou, "the chats list shows it as Needs you")
        XCTAssertEqual(rig.launcher.folders.filter { $0 == folder }.count, 0, "nothing started in the folder yet")
        // The transcript draws the card on its next pass.
        _ = await waitUntil(timeout: 3) {
            window.layoutIfNeeded()
            return self.driver.findView(identifier: "aere.card.\(entry.id)", in: window) != nil
        }
        let card = try XCTUnwrap(driver.findView(identifier: "aere.card.\(entry.id)", in: window), "the card is drawn")
        XCTAssertEqual(card.accessibilityValue() as? String, "waiting")
        await paneSnapshot(window, "agent-pane-mcp-approval-light")

        // (The card's press guard, which holds answers back for a moment after it appears, is off in this test.)
        press("aere.card.\(entry.id).use", in: window)
        let started = await waitUntil(timeout: 5) { panes.chat?.phase == .ready }
        XCTAssertTrue(started, "the agent starts after the answer")
        XCTAssertGreaterThan(rig.launcher.clients.count, clientsBefore)
        XCTAssertEqual(rig.launcher.folders.last, .some(folder))
        let settings = folder.appendingPathComponent(".claude/settings.local.json")
        let saved = try XCTUnwrap(AgentToolsFiles.jsonObject(at: settings), "recorded where Claude Code keeps it")
        XCTAssertEqual(saved["enabledMcpjsonServers"] as? [String], ["aere-pr3-probe", "docs"])
        XCTAssertTrue(ClaudeProjectServers.unanswered(in: folder, home: home).isEmpty, "asked once")
        if case .card(let answered)? = panes.chat?.entries.first(where: { $0.id == entry.id })?.kind,
           case .projectServers(_, _, let answer) = answered.kind {
            XCTAssertEqual(answer, "used")
        } else {
            XCTFail("the card stays, answered")
        }

        // "/mcp", which the fake agent doesn't list, opens Tools & skills on this chat's folder.
        let pane = try paneView(controller)
        let sentBefore = panes.sentMessages
        pane.composer.string = "/mcp"
        pane.composerDidChange()
        panes.sendFromComposer()
        let opened = await waitUntil(timeout: 5) { AgentToolsSheetController.current?.state == "ready" }
        XCTAssertTrue(opened)
        XCTAssertEqual(AgentToolsSheetController.current?.kind, .claude)
        XCTAssertEqual(AgentToolsSheetController.current?.project, folder)
        XCTAssertEqual(panes.sentMessages, sentBefore, "nothing went to the agent")
        XCTAssertEqual(pane.composer.string, "")
        XCTAssertEqual(harness.log.last, "list mcp-site")
        AgentToolsSheetController.current?.close()
    }
}

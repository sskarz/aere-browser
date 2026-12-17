@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Agent experience PR C) The artifact tools called by an agent: the fake ACP agent's own process through the built MCP
/// helper (`testArtifactTools…RealProcess`), and the MCP server as the helper talks to it in a project, with the cards
/// each call leaves in the thread's chat and in the coordinator's.
extension AgentPaneE2ETests {
    private func useArtifactFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aere-artifacts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        AereArtifacts.resetForTests()
        AereArtifacts.storageOverride = folder.appendingPathComponent("Artifacts", isDirectory: true)
        // (The installer never makes the home folder itself.)
        let home = folder.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        ProjectSkill.homeOverride = home
        addTeardownBlock {
            MainActor.assumeIsolated {
                for id in Array(AereArtifacts.all.keys) { AereArtifacts.delete(id) }
                AereArtifacts.resetForTests()
                AereArtifacts.storageOverride = nil
                ProjectSkill.homeOverride = nil
                try? FileManager.default.removeItem(at: folder)
            }
        }
        return folder
    }

    private func artifactCards(_ chat: AgentPaneChat) -> [ArtifactCard] {
        chat.entries.compactMap { if case .card(let card) = $0.kind, case .artifact(let shown) = card.kind { shown } else { nil } }
    }

    private func steps(_ chat: AgentPaneChat) -> [AgentChatToolCall] {
        chat.entries.flatMap { entry -> [AgentChatToolCall] in if case .activity(let activity) = entry.kind { activity.tools } else { [] } }
    }

    func testArtifactToolsFromARealProcessLeaveTheirCards() async throws {
        let home = try useArtifactFolder()
        let scratch = try makeScratch()
        try await startAgentsForPane(scratch: scratch)
        AgentPaneLauncher.install()
        AgentPaneServices.testChoicesOverride = [
            AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: []),
        ]
        AgentPaneServices.testLaunchOverride = { [weak self] _ in try? self?.fakeLaunch(scratch: scratch) }
        addTeardownBlock {
            MainActor.assumeIsolated {
                AgentPaneFeature.resetForTests()
                AgentPaneServices.resetForTests()
            }
        }
        let (controller, window) = try paneWindow()
        if !controller.isAgentPaneOpen { XCTAssertTrue(panePressShortcut(in: window)) }
        try await panePickAgent(.claude, window: window)
        let ready = await waitUntil(timeout: 15) { controller.agentPaneController.chat?.phase == .ready }
        XCTAssertTrue(ready, paneTranscriptText(controller))
        let chat = try XCTUnwrap(controller.agentPaneController.chat)
        let skill = home.appendingPathComponent("home/.claude/skills/aere-artifacts/SKILL.md")
        _ = await waitUntil(timeout: 3) { FileManager.default.fileExists(atPath: skill.path) }
        XCTAssertEqual(try? String(contentsOf: skill, encoding: .utf8), ArtifactSkill.text, "installed for a chat outside projects too")

        func call(_ text: String) async {
            XCTAssertTrue(chat.send("mcp:" + text, context: [], contextNames: nil))
            let done = await waitUntil(timeout: 30) { chat.phase == .ready && self.paneTranscriptText(controller).contains("mcp result") }
            XCTAssertTrue(done, paneTranscriptText(controller))
        }
        await call(#"create_artifact {"title":"Pricing page","kind":"page","content":"<h1>One</h1>"}"#)
        XCTAssertEqual(artifactCards(chat).map(\.state), [.saved], paneTranscriptText(controller))
        XCTAssertTrue(steps(chat).isEmpty, "the card took the call's place: \(steps(chat).map(\.title))")
        await call(#"edit_artifact {"artifact":"a1","note":"New heading","edits":[{"old_text":"One","new_text":"Two"}]}"#)
        await call(#"update_artifact {"artifact":"a1","note":"Red CTA","content":"<h1>Three</h1>"}"#)
        XCTAssertEqual(artifactCards(chat).map(\.state), [.saved, .updated, .updated])
        XCTAssertEqual(artifactCards(chat).last?.note, "Red CTA")
        XCTAssertTrue(steps(chat).isEmpty)
        // Refused: the person sees it. A slip: only the failed step.
        await call(#"create_artifact {"title":"Hosts","kind":"page","path":"/etc/hosts"}"#)
        XCTAssertEqual(artifactCards(chat).last?.state, .refused)
        XCTAssertTrue(steps(chat).isEmpty)
        await call(#"edit_artifact {"artifact":"a1","note":"n","edits":[{"old_text":"zebra","new_text":"x"}]}"#)
        XCTAssertEqual(artifactCards(chat).count, 4)
        XCTAssertEqual(steps(chat).map(\.status), [.failed])
        await call(#"read_artifact {"artifact":"a1"}"#)
        XCTAssertTrue(paneTranscriptText(controller).contains("<h1>Three</h1>"))
        XCTAssertEqual(steps(chat).count, 2, "reading is a step, not a card")

        window.layoutIfNeeded()
        let rows = controller.agentPaneController.view?.transcript.artifactRows ?? []
        XCTAssertEqual(rows.map(\.look), ["saved", "updated", "updated", "refused"])
        XCTAssertNotNil(rows.first?.button(for: "open"))
        await paneSnapshot(window, "artifact-cards")
        let id = try XCTUnwrap(AereArtifacts.list(profileID: XCTUnwrap(chat.profileID)).first?.id)
        AereArtifacts.delete(id)
        XCTAssertEqual(rows.map(\.look), ["deleted", "deleted", "deleted", "refused"])
    }

    func testArtifactToolsInAProjectReachTheCoordinator() async throws {
        _ = try useArtifactFolder()
        addTeardownBlock { MainActor.assumeIsolated { ProjectSpaces.resetForTests() } }
        let rig = paneRig()
        _ = rig
        let folder = try makePlainFolder("artifact-site")
        let (controller, window) = try paneWindow()
        let space = controller.currentSpace
        paneUseProjectChatFolder()
        paneMakeProject(controller, space.id, folder: folder)
        let coordinator = try await paneCoordinator(controller, space.id, message: "Hello")
        let coordinatorMCP = try projectMCP(coordinator)
        let started = await projectCall(coordinatorMCP, "start_thread", ["pass_on": "none", "agent": "claude", "title": "Pricing  page\nwork", "task": "Make the pricing page"])
        XCTAssertFalse(started.isError, started.text)
        let thread = try XCTUnwrap(ProjectSpaces.threads(in: space.id).first)
        XCTAssertEqual(thread.title, "Pricing page work")
        _ = await waitUntil(timeout: 8) { thread.phase == .ready }
        let mcp = try projectMCP(thread)
        let label = try XCTUnwrap(ProjectSpaces.threadID(of: thread))

        let made = await projectCall(mcp, "create_artifact", ["title": "Pricing page", "kind": "page", "content": "<h1>One</h1>", "open": true])
        XCTAssertFalse(made.isError, made.text)
        XCTAssertTrue(made.text.contains("in the project's Artifacts"), made.text)
        XCTAssertTrue(made.text.contains("isn't opened beside the chat"), "the person is looking at the coordinator: \(made.text)")
        XCTAssertEqual(artifactCards(thread).map(\.meta), ["Page · v1 · by \(label)"])
        XCTAssertEqual(artifactCards(coordinator).map(\.meta), ["Page · v1 · from \(label)"])
        for n in 2...3 {
            let updated = await projectCall(mcp, "update_artifact", ["artifact": "a1", "note": "Change \(n)", "content": "<h1>\(n)</h1>"])
            XCTAssertFalse(updated.isError, updated.text)
        }
        XCTAssertEqual(artifactCards(thread).count, 3)
        XCTAssertEqual(artifactCards(coordinator).map(\.version), [1, 3], "changes in a row are one card")
        XCTAssertTrue(ProjectInbox.waitingNotes(in: space.id).contains("- \(label) made a1 · Pricing page (page, v3)"), "\(ProjectInbox.waitingNotes(in: space.id))")

        // Every thread and the coordinator read it; bad input says what is wrong.
        let read = await projectCall(coordinatorMCP, "read_artifact", ["artifact": "a1"])
        XCTAssertTrue(read.text.contains("<h1>3</h1>"), read.text)
        let list = await projectCall(coordinatorMCP, "list_artifacts", ["made_by": label])
        XCTAssertTrue(list.text.contains("a1 · Pricing page"), list.text)
        let missing = await projectCall(mcp, "read_artifact", ["artifact": "a7"])
        XCTAssertEqual(missing.text, "No artifact a7 here. list_artifacts shows them.")
        let outside = await projectCall(mcp, "create_artifact", ["title": "Out", "kind": "page", "path": "../../../etc/hosts"])
        XCTAssertTrue(outside.isError)
        XCTAssertEqual(artifactCards(thread).last?.state, .refused)
        XCTAssertFalse(artifactCards(coordinator).contains { $0.state == .refused }, "a refusal is the thread's own")

        let status = await projectCall(mcp, "update_status", ["text": "Comparing prices"])
        XCTAssertFalse(status.isError, status.text)
        XCTAssertEqual(ProjectThreadsModel.statusText(thread.projectKey), "Comparing prices")
        let soon = await projectCall(mcp, "update_status", ["text": "Again"])
        XCTAssertTrue(soon.text.hasPrefix("Kept the last status; try again in"), soon.text)
        _ = window
    }
}

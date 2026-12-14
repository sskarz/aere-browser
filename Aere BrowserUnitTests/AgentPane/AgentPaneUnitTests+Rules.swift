@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// The pane's pure rules: permission defaults per agent, the last-chat line, the Command Bar's project and "@agent" rows
/// and the project skill file. From `AgentPaneE2ETests+ChatRedesign`, `+Chooser`, `+ProjectFlipSide`, `+ProjectLead` and
/// `+ProjectSpaces`.
extension AgentPaneUnitTests {
    func testPermissionDefaultMatchesEachAgentsOwnModes() {
        func option(_ pairs: [(String, String)]) -> AgentChatConfigOption {
            AgentChatConfigOption(id: "mode", name: "Mode", category: "mode", currentValue: pairs[0].0,
                                  choices: pairs.map { .init(value: $0.0, name: $0.1) })
        }
        // Mode lists as agents send them (Antigravity, Claude Code's adapter, Codex's presets).
        let agy = option([("default", "Default"), ("accept-edits", "Accept edits"), ("auto", "Auto"), ("plan", "Plan")])
        XCTAssertEqual(AgentPanePermissionDefault.auto.match(agy), "auto")
        XCTAssertEqual(AgentPanePermissionDefault.acceptEdits.match(agy), "accept-edits")
        XCTAssertEqual(AgentPanePermissionDefault.ask.match(agy), "default")
        XCTAssertEqual(AgentPanePermissionDefault.plan.match(agy), "plan")
        XCTAssertNil(AgentPanePermissionDefault.agentDefault.match(agy))
        let claude = option([("default", "Default"), ("acceptEdits", "Accept Edits"), ("plan", "Plan Mode"),
                             ("bypassPermissions", "Bypass Permissions")])
        XCTAssertEqual(AgentPanePermissionDefault.auto.match(claude), "acceptEdits", "no Auto: the closest, never bypass")
        let codex = option([("read-only", "Read only"), ("auto", "Auto"), ("full-access", "Full access")])
        XCTAssertEqual(AgentPanePermissionDefault.auto.match(codex), "auto")
        XCTAssertEqual(AgentPanePermissionDefault.ask.match(codex), "read-only")
        XCTAssertNil(AgentPanePermissionDefault.plan.match(codex), "nothing fits: the agent's default stays")
    }

    func testLastChatLineSaysTitleAndWhen() {
        var last = AgentPaneLastChat(kind: .claude, sessionID: "s", cwd: nil, title: "Compare three laptops")
        XCTAssertEqual(AgentPaneController.lastChatLine(last), "Last chat: \u{201C}Compare three laptops\u{201D}")
        let now = Date()
        last.savedAt = now.addingTimeInterval(-5)
        XCTAssertEqual(AgentPaneController.lastChatLine(last, now: now), "Last chat: \u{201C}Compare three laptops\u{201D} · just now")
        last.title = nil
        last.savedAt = now.addingTimeInterval(-7200)
        let line = AgentPaneController.lastChatLine(last, now: now)
        XCTAssertTrue(line.hasPrefix("Your last chat · "), line)
        XCTAssertTrue(line.contains("2"), line)
    }

    func testTheCommandBarOffersProjectRows() {
        let one = UUID(), two = UUID()
        CommandBarSuggestion.projectSpaceIDs = [two]
        addTeardownBlock { MainActor.assumeIsolated { CommandBarSuggestion.projectSpaceIDs = [] } }
        let rows = CommandBarSuggestion.suggestions(for: "project", entries: [], spaces: [(one, "Work"), (two, "aere-site")], history: [],
                                                    searchTemplate: "https://duckduckgo.com/?q=%s",
                                                    commands: [.newProject, .makeProject])
        XCTAssertEqual(rows.first?.action, .command(.newProject), "a new project from a folder comes first")
        XCTAssertTrue(rows.contains { $0.action == .command(.makeProject) })
        let go = try? XCTUnwrap(rows.first { $0.action == .switchSpace(two) })
        XCTAssertEqual(go?.subtitle, "Go to project")
        XCTAssertFalse(rows.contains { $0.action == .switchSpace(one) }, "only projects for \"project\"")

        // "@claude …" outside a project also offers to start a project for the task.
        let agent = AgentThreadCommand.rows(for: "@claude fix the hero on mobile", inProject: false) ?? []
        XCTAssertEqual(agent.map(\.action), [.startThread(.claude, task: "fix the hero on mobile"),
                                             .startThreadInNewProject(.claude, task: "fix the hero on mobile")])
        XCTAssertEqual(agent.last?.title, "Start a project for this task…")
        XCTAssertEqual(AgentThreadCommand.rows(for: "@claude fix it", inProject: true)?.count, 1, "not inside a project")
    }

    func testTheProjectSkillIsWrittenOnceAndHoldsNoKey() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("aere-skill-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        let path = try XCTUnwrap(ProjectSkill.install(for: .codex, home: home))
        XCTAssertEqual(path, home.appendingPathComponent(".agents/skills/aere-projects/SKILL.md").path)
        let written = try FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date
        Thread.sleep(forTimeInterval: 1.1)
        XCTAssertEqual(ProjectSkill.install(for: .codex, home: home), path)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date, written, "unchanged: not rewritten")
        XCTAssertTrue(ProjectSkill.text.hasPrefix("---\nname: aere-projects\n"))
        XCTAssertFalse(ProjectSkill.text.contains("AERE_CLIENT_TOKEN"))
        XCTAssertNil(ProjectSkill.install(for: .copilot, home: home), "no known skills folder")
        XCTAssertNotNil(ProjectSkill.install(for: .antigravity, home: home))
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent(".gemini/skills/aere-projects/SKILL.md").path))
    }

    func testAtAgentRowsInTheCommandBar() {
        XCTAssertNil(AgentThreadCommand.rows(for: "github.com", inProject: true))
        XCTAssertNil(AgentThreadCommand.rows(for: "@media queries", inProject: true), "no agent is called that")
        let all = AgentThreadCommand.rows(for: "@", inProject: true) ?? []
        XCTAssertEqual(all.count, 5, "the five agents Aere chats with (Cursor is gone)")
        XCTAssertEqual(all.last?.title, "New thread with OpenCode")
        XCTAssertEqual(all.first?.title, "New thread with Claude Code")
        let codex = AgentThreadCommand.rows(for: "@codex fix the flaky test", inProject: true) ?? []
        XCTAssertEqual(codex.count, 1)
        XCTAssertEqual(codex.first?.title, "fix the flaky test")
        XCTAssertEqual(codex.first?.subtitle, "New thread · Codex")
        XCTAssertEqual(codex.first?.action, .startThread(.codex, task: "fix the flaky test"))
        let chat = AgentThreadCommand.rows(for: "@cl tidy up", inProject: false) ?? []
        XCTAssertEqual(chat.first?.subtitle, "New chat · Claude Code")
        // The Command Bar's own list returns only these rows for "@…".
        let rows = CommandBarSuggestion.suggestions(for: "@agy research ACP", entries: [], spaces: [], history: [],
                                                    searchTemplate: "https://duckduckgo.com/?q=%s")
        // (Front door) Outside a project, the second row starts a project for the task.
        XCTAssertEqual(rows.map(\.kind), [.agentThread, .agentThread])
        XCTAssertEqual(rows.last?.action, .startThreadInNewProject(.antigravity, task: "research ACP"))
    }
}

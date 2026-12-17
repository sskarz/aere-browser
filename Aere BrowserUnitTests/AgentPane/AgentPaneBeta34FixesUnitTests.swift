@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Beta 34's known small issues, 2026-12-16) Antigravity's card for a thread's report, a plain chat's name after a
/// relaunch, and the update card's one line.
@MainActor
final class AgentPaneBeta34FixesUnitTests: AereUnitTestCase {
    // MARK: Antigravity's report card

    /// Antigravity asks before every MCP tool, with its own envelope. A thread's real report carries `done`, which Aere's
    /// list of the tool's arguments didn't have, so the card showed the raw JSON.
    func testAntigravitysReportWithDoneReadsAsASentence() {
        let detail = #"{"Arguments":{"text":"Fixed the export button; PR 12 is open.","done":true},"ServerName":"aere_5bf1d3d7","ToolName":"report"}"#
        let call = AgentChatToolCall(id: "r1", title: "MCP Tool report", kind: "execute", status: .pending, detail: detail)
        XCTAssertEqual(AgentPanePermissionText.aereTool(call), "report")
        let shown = AgentPanePermissionText.present(call, agentName: "Antigravity")
        XCTAssertEqual(shown.title, "Antigravity wants to report back to the coordinator and finish")
        XCTAssertEqual(shown.detail, "Fixed the export button; PR 12 is open.")
        XCTAssertTrue(shown.isProse)
        XCTAssertFalse(shown.detail.contains("{"), "no JSON on the card")
        // Without done, and as a JSON string (Antigravity sends either).
        let plain = AgentChatToolCall(id: "r2", title: "MCP Tool report", kind: "execute", status: .pending,
                                      detail: #"{"Arguments":"{\"text\":\"Blocked on a decision\"}","ServerName":"aere","ToolName":"report"}"#)
        XCTAssertEqual(AgentPanePermissionText.present(plain, agentName: "Antigravity").title,
                       "Antigravity wants to report back to the coordinator")
        // The coordinator chat's Needs you line says the same in words.
        XCTAssertEqual(AgentPanePermissionText.aereSummary(call),
                       "Wants to report back to the coordinator and finish: Fixed the export button; PR 12 is open.")
        // An argument the tool doesn't take still isn't Aere's (shown as it is).
        let odd = AgentChatToolCall(id: "r3", title: "MCP Tool report", kind: "execute", status: .pending,
                                    detail: #"{"Arguments":{"text":"x","command":"rm -rf ~"},"ServerName":"aere","ToolName":"report"}"#)
        XCTAssertNil(AgentPanePermissionText.aereTool(odd))
    }

    /// The arguments Aere accepts are the tools' own: every argument of every project and artifact tool counts, so a
    /// new one can't fall behind again.
    func testEveryAereToolArgumentIsKnown() {
        for name in ProjectMCPTools.coordinatorTools + ProjectMCPTools.threadTools + [ProjectMCPTools.askTool] {
            let schema = ProjectMCPTools.definition(name)["inputSchema"] as? [String: Any]
            let keys = Set((schema?["properties"] as? [String: Any] ?? [:]).keys)
            XCTAssertEqual(AgentPanePermissionText.aereToolArguments[name], keys, name)
        }
        for name in ArtifactMCPTools.artifactTools + [ArtifactMCPTools.statusTool] {
            let schema = ArtifactMCPTools.definition(name)["inputSchema"] as? [String: Any]
            let keys = Set((schema?["properties"] as? [String: Any] ?? [:]).keys)
            XCTAssertFalse(keys.isEmpty, name)
            XCTAssertEqual(AgentPanePermissionText.aereToolArguments[name], keys, name)
        }
        XCTAssertEqual(AgentPanePermissionText.aereToolArguments["report"], ["text", "done"])
    }

    // MARK: A plain chat's name after a relaunch

    private func clearSavedChats() {
        addTeardownBlock { MainActor.assumeIsolated { UnitTestDefaults.remove([AgentPaneRecentChats.defaultsKey, AgentPaneLastChat.defaultsKey]) } }
        AgentPaneRecentChats.clear()
        AgentPaneLastChat.clear()
    }

    func testAReopenedChatKeepsItsOwnNameNotItsCopysFolder() {
        clearSavedChats()
        let copy = "/Users/x/Library/Application Support/Aere/Agent Copies/aere-browser-1a2b/claude-code-7763"
        // Claude Code lists a session that ran in an own copy under the copy's name.
        let listed = AgentPaneResume(id: "s1", cwd: copy, title: "claude-code-7763")
        XCTAssertNil(AgentPaneChat.reopenedTitle(listed, kind: .claude, agentName: "Claude Code"),
                     "no name: the agent's name shows, not the folder")
        // Aere's own record of the chat (its first message) wins.
        AgentPaneLastChat.save(AgentPaneLastChat(kind: .claude, sessionID: "s1", cwd: copy, title: "Fix the export button"))
        XCTAssertEqual(AgentPaneChat.reopenedTitle(listed, kind: .claude, agentName: "Claude Code"), "Fix the export button")
        // A record of another agent's session with the same id isn't this one.
        XCTAssertNil(AgentPaneChat.reopenedTitle(listed, kind: .codex, agentName: "Codex"))
        // A real title the agent gives stays (no record of it).
        XCTAssertEqual(AgentPaneChat.reopenedTitle(AgentPaneResume(id: "s2", cwd: "/tmp/site", title: "Tidy the CSS"),
                                                   kind: .claude, agentName: "Claude Code"), "Tidy the CSS")
        // The copy's name is recognised even without a folder, and only in its exact shape.
        XCTAssertTrue(AgentPaneChat.isFolderName("claude-code-7763", cwd: nil, agentName: "Claude Code"))
        XCTAssertTrue(AgentPaneChat.isFolderName("antigravity-0f3a", cwd: nil, agentName: "Antigravity"))
        XCTAssertFalse(AgentPaneChat.isFolderName("claude-code-review", cwd: nil, agentName: "Claude Code"))
        XCTAssertFalse(AgentPaneChat.isFolderName("Fix claude-code-7763 now", cwd: nil, agentName: "Claude Code"))
        XCTAssertTrue(AgentPaneChat.isFolderName("site", cwd: "/tmp/site", agentName: "Codex"))
    }

    func testRenamingASavedChatRenamesItsRecord() {
        clearSavedChats()
        var older = AgentPaneLastChat(kind: .antigravity, sessionID: "a1", cwd: "/tmp/a", title: "First message")
        older.savedAt = Date(timeIntervalSince1970: 1_800_000_000)
        AgentPaneRecentChats.record(older)
        AgentPaneLastChat.save(AgentPaneLastChat(kind: .claude, sessionID: "c1", cwd: "/tmp/c", title: "Hello"))
        AgentPaneRecentChats.retitle("a1", kind: .antigravity, to: "Launch checklist")
        XCTAssertEqual(AgentPaneRecentChats.load().first { $0.sessionID == "a1" }?.title, "Launch checklist")
        XCTAssertEqual(AgentPaneLastChat.load()?.sessionID, "c1", "the last chat stays the last chat")
        AgentPaneRecentChats.retitle("c1", kind: .claude, to: "Greeting")
        XCTAssertEqual(AgentPaneLastChat.load()?.title, "Greeting")
        XCTAssertEqual(AgentPaneRecentChats.load().first { $0.sessionID == "c1" }?.title, "Greeting")
        // Another agent's session with the same id is left alone.
        AgentPaneRecentChats.retitle("a1", kind: .codex, to: "Wrong")
        XCTAssertEqual(AgentPaneRecentChats.load().first { $0.sessionID == "a1" }?.title, "Launch checklist")
    }

    // MARK: The update card's line

    func testTheUpdateCardsLineEndsAtAWord() {
        typealias Offer = AereUpdateCenter.Offer
        let beta34 = "Agent projects work like Claude Projects: threads open in the panel, resolve themselves, and answers "
            + "link to threads and pull requests. Plus a usage meter for agent chats, sidebar keys, and Undo for more things."
        let line = Offer.firstLine(of: beta34)
        XCTAssertLessThanOrEqual(line.count, 110)
        XCTAssertTrue(line.hasSuffix("…"))
        XCTAssertTrue(beta34.hasPrefix(String(line.dropLast())), "a whole-word start of the summary: \(line)")
        let next = beta34.dropFirst(line.count - 1).first
        XCTAssertEqual(next, " ", "cut before a space, not inside a word: \(line)")
        XCTAssertFalse(line.dropLast().hasSuffix(","))
        // A first sentence that fits is the line, whole.
        let two = "Smoother agent answers, a simpler chat box, and projects that open on their coordinator chat. "
            + "Plus Move to Applications from the disk image and many fixes for the sidebar."
        XCTAssertEqual(Offer.firstLine(of: two), "Smoother agent answers, a simpler chat box, and projects that open on their coordinator chat.")
        // Short lines are left as they are; one huge word is still cut to the limit.
        XCTAssertEqual(Offer.firstLine(of: "Fixes tabs"), "Fixes tabs")
        XCTAssertLessThanOrEqual(Offer.firstLine(of: String(repeating: "x", count: 300)).count, 110)
        XCTAssertLessThanOrEqual(Offer.firstLine(of: String(repeating: "word ", count: 60)).count, 110)
    }
}

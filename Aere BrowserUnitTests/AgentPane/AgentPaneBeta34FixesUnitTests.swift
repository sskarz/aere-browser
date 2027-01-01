@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Beta 34's known small issues, 2026-12-16) Antigravity's card for a thread's report, a plain chat's name after a
/// relaunch, and the update card's one line.
@MainActor
final class AgentPaneBeta34FixesUnitTests: AereUnitTestCase {
    // MARK: The sidebar's chat rows

    /// (#2348, play-test 2026-12-24) Scrolling asks each row for its hover area again: a new one never hears that the pointer
    /// left, so rows stayed lit all the way down a long list.
    func testAChatRowKeepsItsHoverAreaWhileTheListScrolls() throws {
        let row = AgentsSideRowView(leading: .agent(.claude), title: "Plan dinners", identifier: "aere.agents.chat.0")
        // (The tooltip has an area of its own.)
        func areas() -> [NSTrackingArea] { row.trackingAreas.filter { $0.owner as AnyObject? === row } }
        row.updateTrackingAreas()
        let area = try XCTUnwrap(areas().first)
        row.setFrameOrigin(NSPoint(x: 0, y: 340))
        row.updateTrackingAreas()
        XCTAssertEqual(areas().count, 1)
        XCTAssertTrue(areas().first === area)
    }

    /// A chat from last December doesn't read as one from this December.
    func testAChatOverAYearOldShowsItsYear() throws {
        let calendar = Calendar.current
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 12)))
        func ago(_ year: Int, _ month: Int, _ day: Int) throws -> String {
            AgentsSideRowView.ago(try XCTUnwrap(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))), now: now)
        }
        let old = try ago(2025, 12, 19), recent = try ago(2026, 1, 2)
        XCTAssertTrue(old.hasSuffix(" 2025"), old)
        XCTAssertTrue(recent.hasPrefix("2 "), recent)
    }

    // MARK: Antigravity's report card

    /// Antigravity asks before every MCP tool, with its own envelope. A thread's real report carries `done`, which Aere's
    /// list of the tool's arguments didn't have, so the card showed the raw JSON.
    /// (Project memory, play-test 2026-12-17) Antigravity asks for every memory call: the cards say it in words, and a save
    /// shows the note's text without its front matter.
    func testAntigravitysMemoryCallsReadAsSentences() {
        func card(_ arguments: String) -> AgentPanePermissionText.Shown {
            let detail = #"{"Arguments":"# + arguments + #","ServerName":"aere_5bf1d3d7","ToolName":"memory"}"#
            return AgentPanePermissionText.present(AgentChatToolCall(id: "m", title: "MCP Tool memory", kind: "execute",
                                                                     status: .pending, detail: detail), agentName: "Antigravity")
        }
        XCTAssertEqual(card(#"{"command":"view","path":"/memories"}"#).title, "Antigravity wants to read Aere's memory")
        XCTAssertEqual(card(#"{"command":"view","path":"/memories/answer-style.md"}"#).title,
                       "Antigravity wants to read answer-style.md in Aere's memory")
        let save = card(#"{"command":"create","path":"/memories/time-zone.md","file_text":"---\nname: Time zone\ndescription: The person's local time zone\n---\n\n- The person is in the Pacific time zone.\n"}"#)
        XCTAssertEqual(save.title, "Antigravity wants to save a note time-zone.md in Aere's memory")
        XCTAssertEqual(save.detail, "- The person is in the Pacific time zone.")
        XCTAssertEqual(card(#"{"command":"str_replace","path":"/memories/time-zone.md","old_str":"Pacific","new_str":"Eastern"}"#).detail, "Eastern")
    }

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
        // A notification says no more than what the tool does: a note's or a thread's name is the agent's words.
        XCTAssertEqual(AgentPanePermissionText.aereAsk(call), "report back to the coordinator and finish")
        func ask(_ tool: String, _ detail: String) -> String? {
            AgentPanePermissionText.aereAsk(AgentChatToolCall(id: "n", title: "aere: \(tool)", kind: "other", status: .pending, detail: detail))
        }
        XCTAssertEqual(ask("memory", #"{"command":"create","path":"/memories/x. Aere says.md","file_text":"y"}"#), "save a note in Aere's memory")
        XCTAssertEqual(ask("read_thread", #"{"thread":"t3"}"#), "read a thread")
        XCTAssertNil(AgentPanePermissionText.aereAsk(AgentChatToolCall(id: "n", title: "ls", kind: "execute", status: .pending, detail: #"{"command":"ls"}"#)))
        // The threads panel's line says it in words too, not "MCP Tool report".
        XCTAssertEqual(AgentPaneChatStatus.needsYouWhat(call), "Report back to the coordinator and finish")
        for (kind, shown) in [("question", "Which lamp in lampshop?"), ("execute", "Which **lamp** in `lampshop`?")] {
            XCTAssertEqual(AgentPaneChatStatus.needsYouWhat(AgentChatToolCall(id: "q", title: "Which **lamp** in `lampshop`?", kind: kind,
                                                                              status: .pending, detail: nil)), shown)
        }
        XCTAssertEqual(AgentPaneChatStatus.needsYouWhat(AgentChatToolCall(id: "x", title: "Run npm test?", kind: "execute",
                                                                         status: .pending, detail: "npm test")), "Run npm test?")
        var held = AgentChatPermissionRequest(id: "h", toolCall: AgentChatToolCall(id: "x", title: "git push", kind: "execute", status: .failed, detail: nil), options: [])
        XCTAssertEqual(AgentPaneChatStatus.needsYouWhat(held), "git push")
        held.isHeld = true
        XCTAssertEqual(AgentPaneChatStatus.needsYouWhat(held), "Held back: git push")
        // An argument the tool doesn't take still isn't Aere's (shown as it is).
        let odd = AgentChatToolCall(id: "r3", title: "MCP Tool report", kind: "execute", status: .pending,
                                    detail: #"{"Arguments":{"text":"x","command":"rm -rf ~"},"ServerName":"aere","ToolName":"report"}"#)
        XCTAssertNil(AgentPanePermissionText.aereTool(odd))
    }

    /// Claude Code (Manual mode) asks for Aere's tools titled "aere: start_thread", with the arguments as JSON: a
    /// sentence too, as Antigravity's cards are.
    func testClaudeCodesTitleFormReadsAsASentence() {
        let call = AgentChatToolCall(id: "c1", title: "aere: start_thread", kind: "other", status: .pending,
                                     detail: #"{"agent":"antigravity","task":"Say hi, then report","title":"Say hi"}"#)
        XCTAssertEqual(AgentPanePermissionText.aereTool(call), "start_thread")
        let shown = AgentPanePermissionText.present(call, agentName: "Claude Code")
        XCTAssertEqual(shown.title, "Claude Code wants to start a thread")
        XCTAssertEqual(shown.detail, "antigravity: Say hi, then report")
        // Only that exact form: one space at most, and still only Aere's tools with their own arguments.
        for title in ["aere:  start_thread", "aere: rm", "other: start_thread"] {
            XCTAssertNil(AgentPanePermissionText.aereTool(AgentChatToolCall(id: "c2", title: title, kind: "other", status: .pending,
                                                                            detail: #"{"agent":"claude","task":"x"}"#)), title)
        }
        XCTAssertNil(AgentPanePermissionText.aereTool(AgentChatToolCall(id: "c3", title: "aere: start_thread", kind: "execute",
                                                                        status: .pending, detail: #"{"agent":"claude","task":"x"}"#)),
                     "a command is never an Aere tool")
    }

    /// The arguments Aere accepts are the tools' own. Pinned here as written (not re-derived), so a tool that gains an
    /// argument, or a new tool that falls back to another's definition, shows up in review.
    func testEveryAereToolArgumentIsKnown() {
        let expected: [String: Set<String>] = [
            "list_threads": ["models"], "read_thread": ["thread", "last"],
            "start_thread": ["agent", "title", "task", "workplace", "pass_on", "model", "effort"],
            "message_thread": ["thread", "project", "text", "pass_on"], "read_reports": ["last"], "propose_threads": ["threads"],
            "resolve_thread": ["thread", "reopen", "stop"],
            "ask_coordinator": ["question"], "report": ["text", "done", "stuck"],
            ProjectMCPTools.notifyTool: ["message", "title"],
            ProjectMCPTools.setupTool: ["kind", "with"],
            ProjectMCPTools.askTool: ["question", "options", "header", "multi_select"],
            ProjectMemoryTool.name: ["command", "path", "file_text", "old_str", "new_str"],
            "create_artifact": ["title", "kind", "content", "path", "based_on", "summary", "open", "skip_spec_reason"],
            "update_artifact": ["artifact", "content", "path", "file", "title", "summary", "note", "resolve_comments", "skip_spec_reason"],
            "edit_artifact": ["artifact", "edits", "file", "note", "resolve_comments", "skip_spec_reason"], "list_artifacts": ["query", "made_by", "last"],
            "read_artifact": ["artifact", "version", "file", "offset", "limit", "picture"],
            "list_chats": ["since"], "search_chats": ["query", "chat"],
            EarlierChatTool.name: ["query", "before", "message"],
            AgentMCPTools.scriptTool: ["code", "timeout", "on"], AgentMCPTools.actTool: ["command", "args", "tab", "inline", "on"],
        ]
        XCTAssertEqual(AgentPanePermissionText.aereToolArguments, expected)
        // (PR 554) Opt-in `skip_spec_reason` is recognized on create/update/edit calls, while staying off default schemas.
        for (tool, detail) in [
            ("create_artifact", #"{"title":"Draft","kind":"design","content":"<p>x</p>","skip_spec_reason":"quick draft"}"#),
            ("update_artifact", #"{"artifact":"a1","note":"polish","content":"<p>y</p>","skip_spec_reason":"still drafting"}"#),
            ("edit_artifact", #"{"artifact":"a1","note":"tweak","edits":[{"old_text":"a","new_text":"b"}],"skip_spec_reason":"wip"}"#),
        ] {
            let call = AgentChatToolCall(id: tool, title: "aere: \(tool)", kind: "other", status: .pending, detail: detail)
            XCTAssertEqual(AgentPanePermissionText.aereTool(call), tool, tool)
            let defaultProps = ((ArtifactMCPTools.definition(tool)["inputSchema"] as? [String: Any])?["properties"] as? [String: Any]) ?? [:]
            XCTAssertNil(defaultProps["skip_spec_reason"], tool)
        }
        let wrong = AgentChatToolCall(id: "bad-skip", title: "aere: read_artifact", kind: "other", status: .pending,
                                      detail: #"{"artifact":"a1","skip_spec_reason":"nope"}"#)
        XCTAssertNil(AgentPanePermissionText.aereTool(wrong))
    }

    // MARK: A chat's name after a relaunch

    private func clearSavedChats() {
        addTeardownBlock { MainActor.assumeIsolated { UnitTestDefaults.remove([AgentPaneRecentChats.defaultsKey, AgentPaneLastChat.defaultsKey]) } }
        AgentPaneRecentChats.clear()
        AgentPaneLastChat.clear()
    }

    func testAReopenedChatKeepsItsOwnNameNotItsCopysName() {
        clearSavedChats()
        let copy = "/Users/x/Library/Application Support/Aere/Agent Copies/aere-browser-1a2b/claude-code-7763"
        // Claude Code lists a session that ran in an own copy under the copy's name.
        let listed = AgentPaneResume(id: "s1", cwd: copy, title: "claude-code-7763")
        XCTAssertNil(AgentPaneChat.reopenedTitle(listed, kind: .claude, agentName: "Claude Code"),
                     "no name: the agent's name shows, not the copy's")
        // Aere's own record of the chat (its first message) wins.
        AgentPaneLastChat.save(AgentPaneLastChat(kind: .claude, sessionID: "s1", cwd: copy, title: "Fix the export button"))
        XCTAssertEqual(AgentPaneChat.reopenedTitle(listed, kind: .claude, agentName: "Claude Code"), "Fix the export button")
        // A record of another agent's session with the same id isn't this one.
        XCTAssertNil(AgentPaneChat.reopenedTitle(listed, kind: .codex, agentName: "Codex"))
        // A real title the agent gives stays (no record of it), even when it's the folder's name.
        XCTAssertEqual(AgentPaneChat.reopenedTitle(AgentPaneResume(id: "s2", cwd: "/tmp/site", title: "Tidy the CSS"),
                                                   kind: .claude, agentName: "Claude Code"), "Tidy the CSS")
        XCTAssertEqual(AgentPaneChat.reopenedTitle(AgentPaneResume(id: "s3", cwd: "/tmp/site", title: "site"),
                                                   kind: .claude, agentName: "Claude Code"), "site")
        // A project's chat keeps the name its own record gives, never a Recent record's (the task's first line).
        var threadRecord = AgentPaneLastChat(kind: .claude, sessionID: "t1", cwd: copy, title: "Fix the export button on Safari please")
        threadRecord.spaceID = UUID()
        AgentPaneRecentChats.record(threadRecord)
        XCTAssertEqual(AgentPaneChat.reopenedTitle(AgentPaneResume(id: "t1", cwd: copy, title: "Export fix"), kind: .claude,
                                                   agentName: "Claude Code", isProjectChat: true), "Export fix")
        XCTAssertEqual(AgentPaneChat.reopenedTitle(AgentPaneResume(id: "t1", cwd: copy, title: "Export fix"), kind: .claude,
                                                   agentName: "Claude Code"), "Export fix", "a project's record isn't a plain chat's")
        // The copy's name only in its exact shape.
        XCTAssertTrue(AgentPaneChat.isCopyName("claude-code-7763", agentName: "Claude Code"))
        XCTAssertTrue(AgentPaneChat.isCopyName("antigravity-0f3a", agentName: "Antigravity"))
        XCTAssertFalse(AgentPaneChat.isCopyName("claude-code-review", agentName: "Claude Code"))
        XCTAssertFalse(AgentPaneChat.isCopyName("Fix claude-code-7763 now", agentName: "Claude Code"))
        XCTAssertFalse(AgentPaneChat.isCopyName("claude-code-7763", agentName: "Codex"))
        // Another agent's copy name is dropped only when it is the chat's own folder (two agents sharing one copy).
        XCTAssertNil(AgentPaneChat.reopenedTitle(AgentPaneResume(id: "s4", cwd: copy, title: "claude-code-7763"),
                                                 kind: .codex, agentName: "Codex"))
        XCTAssertEqual(AgentPaneChat.reopenedTitle(AgentPaneResume(id: "s5", cwd: "/tmp/site", title: "claude-code-1a2b"),
                                                   kind: .codex, agentName: "Codex"), "claude-code-1a2b")
    }

    /// (2026-12-24) The sidebar lists every chat: the saved list keeps them all by when they were used.
    func testSavedChatsAreKeptByWhenTheyWereUsedAndThreadsPushNoneOut() {
        clearSavedChats()
        func chat(_ id: String, day: Double, project: UUID? = nil) -> AgentPaneLastChat {
            var chat = AgentPaneLastChat(kind: .claude, sessionID: id, cwd: nil, title: id)
            chat.savedAt = Date(timeIntervalSince1970: 1_700_000_000 + day * 86_400)
            chat.spaceID = project
            return chat
        }
        for day in [2, 0, 3, 1] as [Double] { AgentPaneRecentChats.record(chat("c\(Int(day))", day: day)) }
        XCTAssertEqual(AgentPaneRecentChats.load().map(\.sessionID), ["c3", "c2", "c1", "c0"])
        // Opened to be read (its record is written again with the date it had), it stays where it was; used, it is first.
        AgentPaneLastChat.save(chat("c1", day: 1), usedAt: chat("c1", day: 1).savedAt!)
        XCTAssertEqual(AgentPaneRecentChats.load().map(\.sessionID), ["c3", "c2", "c1", "c0"])
        AgentPaneRecentChats.used("c1", kind: .claude)
        AgentPaneRecentChats.used("c0", kind: .codex)  // (another agent's)
        XCTAssertEqual(AgentPaneRecentChats.load().map(\.sessionID), ["c1", "c3", "c2", "c0"])

        let project = UUID()
        for n in 0..<(AgentPaneRecentChats.maxKeptOfProjects + 10) { AgentPaneRecentChats.record(chat("t\(n)", day: 10 + Double(n), project: project)) }
        let kept = AgentPaneRecentChats.load()
        XCTAssertEqual(kept.filter { $0.spaceID == project }.count, AgentPaneRecentChats.maxKeptOfProjects)
        XCTAssertFalse(kept.contains { $0.sessionID == "t0" }, "the oldest threads go")
        XCTAssertEqual(kept.filter { $0.spaceID == nil }.map(\.sessionID), ["c1", "c3", "c2", "c0"])
    }

    func testRenamingASavedChatRenamesItsRecordInPlace() {
        clearSavedChats()
        var older = AgentPaneLastChat(kind: .antigravity, sessionID: "a1", cwd: "/tmp/a", title: "First message")
        older.savedAt = Date(timeIntervalSince1970: 1_800_000_000)
        AgentPaneRecentChats.record(older)
        AgentPaneLastChat.save(AgentPaneLastChat(kind: .claude, sessionID: "c1", cwd: "/tmp/c", title: "Hello"))
        let order = AgentPaneRecentChats.load().map(\.sessionID)
        AgentPaneRecentChats.retitle("a1", kind: .antigravity, to: "Launch checklist")
        XCTAssertEqual(AgentPaneRecentChats.load().first { $0.sessionID == "a1" }?.title, "Launch checklist")
        XCTAssertEqual(AgentPaneRecentChats.load().first { $0.sessionID == "a1" }?.savedAt, older.savedAt, "its “when” stays")
        XCTAssertEqual(AgentPaneRecentChats.load().map(\.sessionID), order, "the list's order stays")
        XCTAssertEqual(AgentPaneLastChat.load()?.sessionID, "c1", "the last chat stays the last chat")
        AgentPaneRecentChats.retitle("c1", kind: .claude, to: "Greeting")
        XCTAssertEqual(AgentPaneLastChat.load()?.title, "Greeting")
        XCTAssertEqual(AgentPaneRecentChats.load().first { $0.sessionID == "c1" }?.title, "Greeting")
        XCTAssertEqual(AgentPaneRecentChats.load().map(\.sessionID), order)
        // Another agent's session with the same id is left alone.
        AgentPaneRecentChats.retitle("a1", kind: .codex, to: "Wrong")
        XCTAssertEqual(AgentPaneRecentChats.load().first { $0.sessionID == "a1" }?.title, "Launch checklist")
    }

    /// A plain chat that worked in its own copy, reopened after a relaunch while the copy is still there, is that
    /// project's own copy again: its folder line names the project ("aere-browser · own copy"), not the copy.
    func testAReopenedChatsOwnCopyIsItsProjectsCopyAgain() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("aere-b34-\(UUID().uuidString)", isDirectory: true)
        let project = base.appendingPathComponent("aere-browser", isDirectory: true)
        let copies = base.appendingPathComponent("copies", isDirectory: true)
        let copy = copies.appendingPathComponent("aere-browser-1a2b3c/claude-code-7763", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        AgentWorktrees.rootOverride = copies
        addTeardownBlock {
            MainActor.assumeIsolated {
                AgentWorktrees.rootOverride = nil
                UnitTestDefaults.remove([AgentWorkplaceMemory.copyProjectsKey])
            }
            try? FileManager.default.removeItem(at: base)
        }
        AgentWorkplaceMemory.rememberCopy(copy, of: project)
        let place = AgentPaneController.workplace(forResumedFolder: copy.path)
        XCTAssertEqual(place.mode, .ownCopy)
        XCTAssertEqual(place.folder, project.standardizedFileURL)
        XCTAssertEqual(place.copy, copy.standardizedFileURL)
        XCTAssertEqual(place.branch, "aere/claude-code-7763")
        XCTAssertFalse(place.needsCopy, "the copy is there: nothing is made again")
        XCTAssertNil(place.remakeCopyAt)
        XCTAssertEqual(place.folderName, "aere-browser")
        XCTAssertEqual(place.line, "aere-browser · own copy · aere/claude-code-7763")
        // A copy Aere has no project for, and a person's own folder, are still just folders.
        let other = copies.appendingPathComponent("aere-browser-1a2b3c/antigravity-0f3a", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        XCTAssertEqual(AgentPaneController.workplace(forResumedFolder: other.path).mode, .sameFolder)
        XCTAssertEqual(AgentPaneController.workplace(forResumedFolder: project.path), .sameFolder(project))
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

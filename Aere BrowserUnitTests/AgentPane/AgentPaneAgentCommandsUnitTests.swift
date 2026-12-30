@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (PR agent commands, from the slash-command / MCP audit 2026-12-17) Which messages count as one of the agent's own
/// commands, the line a command that showed nothing gets, permission cards in words, buttons that wrap, and the
/// coordinator's notes saying who started a thread.
@MainActor
final class AgentPaneAgentCommandsUnitTests: AereUnitTestCase {
    private let listed = [AgentChatCommand(name: "compact", description: "Shrink the context", hint: nil),
                          AgentChatCommand(name: "review", description: "Review a change", hint: "what to review")]

    // MARK: Slash commands

    func testCommandNameIsAListedCommandOrALoneSlashWord() {
        XCTAssertEqual(AgentPaneChat.commandName("/compact", among: listed), "compact")
        XCTAssertEqual(AgentPaneChat.commandName("  /review the login page ", among: listed), "review", "a listed command with words after it")
        XCTAssertEqual(AgentPaneChat.commandName("/COMPACT", among: listed), "COMPACT", "names match whatever the case")
        XCTAssertEqual(AgentPaneChat.commandName("/goal", among: listed), "goal", "a lone /word the agent didn't list still runs as one")
        XCTAssertNil(AgentPaneChat.commandName("/goal ship it today", among: listed), "an unlisted word with a sentence after it is a message")
        XCTAssertNil(AgentPaneChat.commandName("/usr/bin is on my PATH?", among: listed), "a path isn't a command")
        XCTAssertNil(AgentPaneChat.commandName("/ hello", among: listed))
        XCTAssertNil(AgentPaneChat.commandName("Run /compact please", among: listed))
        XCTAssertNil(AgentPaneChat.commandName("/", among: listed))
    }

    /// What each agent sends back for /compact (captured 2026-12-17): OpenCode only a compaction event, Antigravity only
    /// its context size. The line says it ran, with the context when the agent reported it.
    func testCommandRanLineUsesTheContextTheAgentReported() {
        XCTAssertEqual(AgentPaneChat.commandRanLine(agent: "OpenCode", command: "compact", contextBefore: nil, contextAfter: nil, contextSize: nil),
                       "OpenCode ran /compact.")
        XCTAssertEqual(AgentPaneChat.commandRanLine(agent: "Antigravity", command: "compact", contextBefore: 40_500, contextAfter: 12_230,
                                                    contextSize: 1_048_576),
                       "Antigravity ran /compact. Context: 41k → 12k of 1.05M tokens.")
        XCTAssertEqual(AgentPaneChat.commandRanLine(agent: "Antigravity", command: "compact", contextBefore: nil, contextAfter: 12_230,
                                                    contextSize: nil),
                       "Antigravity ran /compact. Context: 12k tokens.")
        XCTAssertEqual(AgentPaneChat.commandRanLine(agent: "Claude Code", command: "clear", contextBefore: 900, contextAfter: 900, contextSize: 200_000),
                       "Claude Code ran /clear.", "no change, nothing to say about it")
    }

    /// (Review) Only commands that look after the chat itself are kept from the coordinator; one with work in it isn't.
    func testHousekeepingCommandsAreTheChatsOwnBusiness() {
        for name in ["compact", "Clear", "context", "cost", "model", "mcp"] {
            XCTAssertTrue(AgentPaneChat.isHousekeepingCommand(name), name)
        }
        for name in ["review", "fix-issue", "init", "pr-comments", "goal"] {
            XCTAssertFalse(AgentPaneChat.isHousekeepingCommand(name), "\(name) is work")
        }
    }

    func testTheMessageThatWasntSentIsThePersonsOrTheirHandOff() {
        XCTAssertTrue(AgentPaneChat.isThePersons(nil))
        XCTAssertTrue(AgentPaneChat.isThePersons("your chat with Claude Code"), "the note of an agent the person picked")
        XCTAssertFalse(AgentPaneChat.isThePersons("the coordinator"))
        XCTAssertFalse(AgentPaneChat.isThePersons("thread t2"))
    }

    // MARK: Permission cards

    /// Bug class: a card taller than the chat hid the beginning of the command, with Allow in view.
    func testALongCommandsCardStaysInsideALowChat() {
        let command = (1...40).map { "step\($0) --flag" }.joined(separator: " && ")
        let call = AgentChatToolCall(id: "c", title: command, kind: "execute", status: .pending, detail: #"{"command":"\#(command)","cwd":"/tmp"}"#)
        let request = AgentChatPermissionRequest(id: "p", toolCall: call, options: [.init(id: "allow", name: "Allow", kind: "allow_once"),
                                                                                     .init(id: "deny", name: "Deny", kind: "reject_once")])
        let card = AgentPanePermissionCard(request: request, agentName: "Codex")
        let low = card.frame(over: NSRect(x: 0, y: 0, width: 420, height: 215)), high = card.frame(over: NSRect(x: 0, y: 0, width: 420, height: 700))
        XCTAssertGreaterThanOrEqual(low.minY, 0)
        XCTAssertGreaterThan(high.height, low.height, "more of it where there is room")
        XCTAssertEqual(card.frame(over: NSRect(x: 0, y: 0, width: 420, height: 215)), low)
    }

    /// (docs/design/cards-and-buttons.md) One numbered row per answer, all as wide as the card, whatever the agent calls them.
    func testAPermissionsAnswersAreRowsUnderEachOther() {
        let names = ["Yes", "Yes, and don't ask again for commands that start with npm run", "No, and tell the agent what to do differently"]
        let options = names.enumerated().map { AgentChatPermissionRequest.Option(id: "\($0.offset)", name: $0.element, kind: $0.offset == 2 ? "reject_once" : "allow_once") }
        let call = AgentChatToolCall(id: "c", title: "npm run build", kind: "execute", status: .pending, detail: #"{"command":"npm run build"}"#)
        let card = AgentPanePermissionCard(request: AgentChatPermissionRequest(id: "p", toolCall: call, options: options), agentName: "Codex")
        card.frame = card.frame(over: NSRect(x: 0, y: 0, width: 420, height: 700))
        card.layoutSubtreeIfNeeded()
        let rows = card.buttons.map(\.button)
        XCTAssertEqual(rows.map(\.title), names)
        XCTAssertEqual(Set(rows.map(\.frame.width)).count, 1)
        for (above, below) in zip(rows, rows.dropFirst()) { XCTAssertGreaterThanOrEqual(below.frame.minY, above.frame.maxY) }
        for row in rows { XCTAssertTrue(card.bounds.contains(row.frame), row.title) }
    }

    func testAManualCardWithNoArgumentsShowsNoCode() {
        for empty in ["{}", "{ }", "[]", "null", "  {}\n"] {
            let call = AgentChatToolCall(id: "c", title: "ExitPlanMode", kind: "other", status: .pending, detail: empty)
            let shown = AgentPanePermissionText.present(call, agentName: "Claude Code")
            XCTAssertEqual(shown.title, "Claude Code asks: ExitPlanMode")
            XCTAssertEqual(shown.detail, "", "\(empty) shows as nothing")
        }
        let command = AgentChatToolCall(id: "c", title: "Bash", kind: "execute", status: .pending, detail: "ls -la")
        XCTAssertEqual(AgentPanePermissionText.present(command, agentName: "Claude Code").detail, "ls -la", "a real command still shows")
        // Claude Code's title is the command: it isn't said twice, but never left out where the title says less.
        for (title, detail) in [("ls -la", "description: List files"), ("ls", "command: ls -la · description: List files")] {
            let call = AgentChatToolCall(id: "c", title: title, kind: "execute", status: .pending,
                                         detail: #"{"command":"ls -la","description":"List files"}"#)
            XCTAssertEqual(AgentPanePermissionText.present(call, agentName: "Claude Code").detail, detail)
        }
        // Two lines read as one in the title: the second command would look like the first one's comment.
        let two = AgentChatToolCall(id: "c", title: "echo ok # note rm -rf ~/x", kind: "execute", status: .pending,
                                    detail: #"{"command":"echo ok # note\nrm -rf ~/x"}"#)
        XCTAssertFalse(AgentPanePermissionText.present(two, agentName: "Claude Code").detail.isEmpty)
    }

    func testAFilePathReadsFromTheHomeFolder() {
        let home = NSHomeDirectory()
        let project = home + "/Documents/aere-proj"
        // Antigravity writes paths from its own folder: read against the chat's folder, they are the real file.
        let climb = "File ../../../../../../.." + home + "/Documents/aere-proj/notes.md"
        XCTAssertEqual(AgentPanePermissionText.readablePaths(climb, cwd: project), "File ~/Documents/aere-proj/notes.md")
        XCTAssertEqual(AgentPanePermissionText.readablePaths("Edit " + home + "/x.md"), "Edit ~/x.md")
        // (Review) A climb that doesn't reach the top of the disk is read against the folder, not as if it did.
        XCTAssertEqual(AgentPanePermissionText.readablePaths("Read ../../tmp/a.txt", cwd: project + "/sub"), "Read ~/Documents/tmp/a.txt")
        XCTAssertEqual(AgentPanePermissionText.readablePaths("Read ../../tmp/a.txt"), "Read ../../tmp/a.txt", "no folder: left as it is")
        XCTAssertEqual(AgentPanePermissionText.readablePaths("Read src/../Users/x", cwd: project), "Read src/../Users/x", "a climb in the middle stays")
        // (Review) The home folder only where a path starts with it.
        XCTAssertEqual(AgentPanePermissionText.readablePaths("Read /Volumes/b" + home + "/x"), "Read /Volumes/b" + home + "/x")
        XCTAssertEqual(AgentPanePermissionText.readablePaths("Read " + home + "other/x"), "Read " + home + "other/x", "a longer name isn't home")
        XCTAssertEqual(AgentPanePermissionText.readablePaths("Read \"" + home + "\""), "Read \"~\"")
        let call = AgentChatToolCall(id: "f", title: climb, kind: "edit", status: .pending, detail: nil)
        XCTAssertEqual(AgentPanePermissionText.present(call, agentName: "Antigravity", cwd: project).title,
                       "Antigravity asks: File ~/Documents/aere-proj/notes.md")
    }

    /// (Review) A command's title is what runs: the card shows it word for word, paths and all.
    func testACommandsTitleIsNeverRewritten() {
        let home = NSHomeDirectory()
        let title = "cat ../../secrets.txt > " + home + "/out.txt"
        let call = AgentChatToolCall(id: "x", title: title, kind: "execute", status: .pending, detail: nil)
        XCTAssertEqual(AgentPanePermissionText.present(call, agentName: "Antigravity", cwd: home + "/proj").title,
                       "Antigravity asks: " + AgentAttentionCaption.singleLine(title, limit: 120))
    }

    func testALongButtonWrapsInsteadOfBeingCutOff() {
        let button = ScribbleNSButton(frame: .zero)
        button.title = "Yes, and don't ask again for Aere's tools in this project"
        let one = button.intrinsicContentSize
        XCTAssertEqual(button.fittingSize(maxWidth: one.width + 10), one, "a button that fits stays one line")
        let narrow = button.fittingSize(maxWidth: 200)
        XCTAssertEqual(narrow.width, 200)
        XCTAssertGreaterThan(narrow.height, one.height, "the words go onto more lines")
    }

    // MARK: The coordinator's notes

    func testANoteSaysWhoStartedTheThread() {
        func line(_ origin: ProjectThreadOrigin) -> String {
            ProjectInbox.noteLine(thread: "t1 · Fix it", agent: "OpenCode", what: "reported", waits: false, outcome: "Done.", origin: origin)
        }
        XCTAssertEqual(line(.person), "- t1 · Fix it (OpenCode) reported. Outcome: Done. (The person started this thread, not you.)")
        XCTAssertEqual(line(.plan), "- t1 · Fix it (OpenCode) reported. Outcome: Done. (The person started this thread from your plan.)")
        XCTAssertTrue(line(.handOff).hasSuffix("(The person handed this thread over from another one, not you.)"))
        XCTAssertEqual(line(.coordinator), "- t1 · Fix it (OpenCode) reported. Outcome: Done.")
        XCTAssertEqual(ProjectThreadOrigin.plan.listLabel, "started by the person from your plan")
    }

    /// (Review) Records saved before the origin was kept still read (the old flag says who started it).
    func testAnOldRecordWithoutAnOriginStillReads() throws {
        let record = ProjectChatRecord(key: UUID(), projectID: UUID(), role: .thread, kind: .claude, sessionID: "s", cwd: nil,
                                       title: "t", number: 1, startedByCoordinator: true, resolved: false, updatedAt: Date())
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as! [String: Any]
        json.removeValue(forKey: "origin")
        let read = try JSONDecoder().decode(ProjectChatRecord.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(read.origin)
        XCTAssertTrue(read.startedByCoordinator)
        var withOrigin = record
        withOrigin.origin = .plan
        XCTAssertEqual(try JSONDecoder().decode(ProjectChatRecord.self, from: JSONEncoder().encode(withOrigin)).origin, .plan)
    }

    // MARK: The "/" menu

    func testTheMenuKeepsItsRowHighlightedForTheKeys() {
        let menu = AgentPaneMenuView(name: "commands", items: [.heading("Claude Code commands")] + (0..<40).map {
            AgentPaneMenuItem(kind: .action, id: "aere.agentPane.command.c\($0)", title: "/c\($0)", detail: nil)
        })
        menu.frame = NSRect(x: 0, y: 0, width: 300, height: 300)
        menu.layoutSubtreeIfNeeded()
        menu.setKeyed("aere.agentPane.command.c39")
        XCTAssertEqual(menu.keyedID, "aere.agentPane.command.c39")
        XCTAssertTrue(menu.row("aere.agentPane.command.c39")?.isKeyed ?? false)
        XCTAssertTrue(menu.row("aere.agentPane.command.c39")?.isAccessibilitySelected() ?? false, "VoiceOver hears which row")
        XCTAssertFalse(menu.row("aere.agentPane.command.c0")?.isKeyed ?? true)
        let row = menu.row("aere.agentPane.command.c39")!
        XCTAssertFalse(row.visibleRect.isEmpty, "the keyed row is scrolled into view")
        menu.setKeyed(nil)
        XCTAssertFalse(row.isKeyed)
    }
}

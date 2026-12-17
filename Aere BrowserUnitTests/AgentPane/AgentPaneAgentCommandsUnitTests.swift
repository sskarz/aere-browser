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

    func testTheMessageThatWasntSentIsThePersonsOrTheirHandOff() {
        XCTAssertTrue(AgentPaneChat.isThePersons(nil))
        XCTAssertTrue(AgentPaneChat.isThePersons("your chat with Claude Code"), "a hand-off note the person read and sent")
        XCTAssertFalse(AgentPaneChat.isThePersons("the coordinator"))
        XCTAssertFalse(AgentPaneChat.isThePersons("thread t2"))
    }

    // MARK: Permission cards

    func testAManualCardWithNoArgumentsShowsNoCode() {
        for empty in ["{}", "{ }", "[]", "null", "  {}\n"] {
            let call = AgentChatToolCall(id: "c", title: "ExitPlanMode", kind: "other", status: .pending, detail: empty)
            let shown = AgentPanePermissionText.present(call, agentName: "Claude Code")
            XCTAssertEqual(shown.title, "Claude Code asks: ExitPlanMode")
            XCTAssertEqual(shown.detail, "", "\(empty) shows as nothing")
        }
        let command = AgentChatToolCall(id: "c", title: "Bash", kind: "execute", status: .pending, detail: "ls -la")
        XCTAssertEqual(AgentPanePermissionText.present(command, agentName: "Claude Code").detail, "ls -la", "a real command still shows")
    }

    func testAFilePathReadsFromTheHomeFolder() {
        let home = NSHomeDirectory()
        let climb = "File ../../../../../../.." + home + "/Documents/aere-proj/notes.md"
        XCTAssertEqual(AgentPanePermissionText.readablePaths(climb), "File ~/Documents/aere-proj/notes.md")
        XCTAssertEqual(AgentPanePermissionText.readablePaths("Edit " + home + "/x.md"), "Edit ~/x.md")
        XCTAssertEqual(AgentPanePermissionText.readablePaths("Read ../../tmp/a.txt"), "Read /tmp/a.txt")
        XCTAssertEqual(AgentPanePermissionText.readablePaths("Read src/../Users/x"), "Read src/../Users/x", "a climb in the middle stays")
        XCTAssertEqual(AgentPanePermissionText.readablePaths("Run ls"), "Run ls")
        let call = AgentChatToolCall(id: "f", title: climb, kind: "edit", status: .pending, detail: nil)
        XCTAssertEqual(AgentPanePermissionText.present(call, agentName: "Antigravity").title,
                       "Antigravity asks: File ~/Documents/aere-proj/notes.md")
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

    func testANoteSaysWhenThePersonStartedTheThread() {
        let mine = ProjectInbox.noteLine(thread: "t1 · Fix it", agent: "OpenCode", what: "reported", waits: false, outcome: "Done.",
                                         startedByPerson: true)
        XCTAssertEqual(mine, "- t1 · Fix it (OpenCode) reported. Outcome: Done. (The person started this thread, not you.)")
        let its = ProjectInbox.noteLine(thread: "t2 · Check", agent: "OpenCode", what: "reported", waits: false, outcome: "Done.")
        XCTAssertFalse(its.contains("The person started"))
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

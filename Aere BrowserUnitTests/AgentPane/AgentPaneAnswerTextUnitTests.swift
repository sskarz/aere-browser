@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// Bug class: an answer didn't read as the agent wrote it: lines run together, raw marks.
final class AgentPaneAnswerTextUnitTests: AereUnitTestCase {
    private func parse(_ text: String) -> [AgentPaneMarkdownBlock] { AgentPaneMarkdownParser.parse(text) }

    func testAListWithoutBulletsKeepsItsLines() {
        XCTAssertEqual(parse("README.md\nPackage.swift\nSources"), [.paragraph("README.md\nPackage.swift\nSources")])
        XCTAssertEqual(parse("Here is what I changed in the two files you named this morning:\nsettings\ntoolbar"),
                       [.paragraph("Here is what I changed in the two files you named this morning:\nsettings\ntoolbar")])
    }

    func testAWrappedTextIsOneParagraph() {
        let wrapped = """
        This is a longer answer that was wrapped at some width by the agent that
        wrote it, so that each line ends where the following word had no more
        room, and none of those breaks was meant.
        """
        XCTAssertEqual(parse(wrapped), [.paragraph(wrapped.replacingOccurrences(of: "\n", with: " "))])
    }

    func testATextWrappedByFeelIsOneParagraphToo() {
        let wrapped = """
        Models don't count the characters of a line, so this one goes on for a little longer than
        the next one does, although the first word below would have fitted here
        easily, and all three belong to one sentence.
        """
        XCTAssertEqual(parse(wrapped), [.paragraph(wrapped.replacingOccurrences(of: "\n", with: " "))])
    }

    func testAnAlertStartsWithItsName() {
        XCTAssertEqual(parse("> [!WARNING]\n> Back up first."), [.quote("**Warning**\nBack up first.")])
        XCTAssertEqual(parse("> [!note]"), [.quote("**Note**")])
        guard case .quote(let text)? = parse("> [!WHATEVER]\n> Text").first else { return XCTFail("a quote") }
        XCTAssertTrue(text.hasPrefix("[!WHATEVER]"), text)
    }

    func testALabelShowsNoMarks() {
        XCTAssertEqual(AgentAttentionCaption.withoutMarks("Delete `old.txt` and **all** of `a b`?"), "Delete old.txt and all of a b?")
        for kept in ["2 ** 3 ** 4", "a ` b", "See [this](https://x.example)", "**", "``"] {
            XCTAssertEqual(AgentAttentionCaption.withoutMarks(kept), kept)
        }
    }

    /// Bug class: OpenCode's menu said its new chats start in Auto, a mode it doesn't have.
    func testTheModeMenuNamesAModeTheAgentHas() {
        func option(_ names: [String]) -> AgentChatConfigOption {
            .init(id: "mode", name: "Mode", currentValue: names[0], choices: names.map { .init(value: $0.lowercased(), name: $0) })
        }
        XCTAssertEqual(AgentPanePermissionDefault.auto.newChatsLine(option(["Default", "Auto"]), agent: "Codex"),
                       "For this chat. New chats start in Auto (Settings ▸ AI Agents).")
        XCTAssertEqual(AgentPanePermissionDefault.auto.newChatsLine(option(["Build", "Plan"]), agent: "OpenCode"),
                       "For this chat. OpenCode has no Auto mode, so its new chats start as its own settings say.")
    }
}

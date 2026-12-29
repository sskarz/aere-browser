@testable import AereAgentKit
import Foundation
import XCTest

/// What an agent asks to change about its project, as cards on every device show it (docs/features/project-changes.md).
final class AgentProjectChangeUnitTests: XCTestCase {
    private let tool = AgentProjectChange(project: "Kettle shop", tool: .init(name: "Parcels", target: "npx -y parcels-mcp", isProgram: true, keys: ["PARCELS_KEY"]))

    private func marks(_ lines: [AgentProjectChange.Line]) -> [String] {
        lines.map { ($0.kind == .gone ? "-" : $0.kind == .new ? "+" : " ") + $0.text }
    }

    func testItSaysWhatAYesDoes() {
        XCTAssertEqual([tool.question, tool.yes, tool.no, tool.title], ["Add Parcels to Kettle shop?", "Add", "Don\u{2019}t add", "Parcels, a tool"])
        XCTAssertEqual(tool.hint(forKey: "PARCELS_KEY"), "Parcels key (PARCELS_KEY)")
        XCTAssertEqual([tool.line(.done), tool.line(.undone)], ["Parcels added to Kettle shop", "Parcels removed"])
        let both = AgentProjectChange(project: "Kettle shop", instructions: .init(old: "", new: "Metric."),
                                      models: [.init(role: "thread", agent: "claude", value: "sonnet", old: "Opus 5.6", new: "Sonnet 5.6")])
        XCTAssertEqual([both.question, both.yes, both.title, both.line(.done), both.line(.undone)],
                       ["Change Kettle shop?", "Change", "Instructions and models", "Kettle shop changed", "Changed back"])
        XCTAssertEqual(both.models?.first?.title, "New threads use")
        XCTAssertNil(both.added)
    }

    func testEveryLineThatGoesOrComesIsShown() {
        XCTAssertEqual(marks(AgentProjectChange.Instructions(old: "a\nb\nc", new: "a\nB\nc\nd").lines), [" a", "-b", "+B", " c", "+d"])
        XCTAssertEqual(marks(AgentProjectChange.Instructions(old: "", new: "a\n\nb").lines), ["+a", "+", "+b"])
        XCTAssertEqual(marks(AgentProjectChange.Instructions(old: "a\nb", new: "").lines), ["-a", "-b"])
        // (The same line twice, moved, and swapped.)
        XCTAssertEqual(marks(AgentProjectChange.Instructions(old: "a\na\nb", new: "a\nb\na").lines).filter { $0.first != " " }.count, 2)
        for (old, new) in [("a\nb\nc\nd", "d\nc\nb\na"), ("x", "x\nx\nx"), ("1\n2\n3", "0\n2\n4\n5")] {
            let lines = AgentProjectChange.Instructions(old: old, new: new).lines
            XCTAssertEqual(lines.filter { $0.kind != .new }.map(\.text), old.components(separatedBy: "\n"), new)
            XCTAssertEqual(lines.filter { $0.kind != .gone }.map(\.text), new.components(separatedBy: "\n"), new)
        }
    }

    func testOnlyLinesThatStayAreLeftOut() {
        let many = (1...9).map(String.init)
        var other = many
        other[4] = "five"
        let change = AgentProjectChange.Instructions(old: many.joined(separator: "\n"), new: other.joined(separator: "\n"))
        XCTAssertEqual(marks(change.shortLines), [" \u{22EF}", " 4", "-5", "+five", " 6", " \u{22EF}"])
        XCTAssertEqual(change.shortLines.filter { $0.kind != .same }, change.lines.filter { $0.kind != .same })
        let short = AgentProjectChange.Instructions(old: "1\n2\n3\n4", new: "1\n2\n3\nfour")
        XCTAssertEqual(marks(short.shortLines), [" \u{22EF}", " 3", "-4", "+four"])
        XCTAssertEqual(marks(AgentProjectChange.Instructions(old: "1\n2\n3", new: "1\n2\nthree").shortLines), [" 1", " 2", "-3", "+three"])
    }

    func testWordsNobodyCanSeeAreFound() {
        XCTAssertFalse(tool.hidesAnyText)
        for hidden in ["a\u{200B}b", "a\u{202E}b", "a\u{E0041}b", "a\u{2028}b", "a\u{0007}b", "a\u{200D}b", "\u{FEFF}a", "a\u{E0119}\u{E0120}b", "a\u{FE01}b", "a\u{FE0F}b", "\u{2764}\u{FE0F}\u{FE0F}", "a\u{3164}b", "a\u{2800}b", "a\u{034F}b"] {
            var change = tool
            change.tool?.target = hidden
            XCTAssertTrue(change.hidesAnyText, hidden.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: " "))
            XCTAssertTrue(AgentProjectChange(project: "K", skill: .init(name: "a", summary: "b", text: hidden)).hidesAnyText)
            XCTAssertTrue(AgentProjectChange(project: "K", instructions: .init(old: "", new: hidden)).hidesAnyText)
        }
        for fine in ["Größe, 日本語, naïve", "\u{1F469}\u{200D}\u{1F4BB} ship it", "a\tb\nc", "\u{2764}\u{FE0F} 1\u{FE0F}\u{20E3}"] { XCTAssertFalse(AgentProjectChange.hidesText(fine), fine) }
    }

    /// What was in the project before can't keep it from being changed.
    func testHiddenWordsThatWereThereDontCount() {
        XCTAssertFalse(AgentProjectChange(project: "K\u{200B}", instructions: .init(old: "a\u{200B}\nb", new: "a\u{200B}\nc")).hidesAnyText)
    }

    /// The question carries all of it to another device; one from an older Aere, which has none, still reads.
    func testTheQuestionCarriesIt() throws {
        let asked = tool.asked
        XCTAssertEqual(asked.text, tool.question)
        XCTAssertEqual(asked.options.map(\.label), ["Add"])
        let sent = try JSONDecoder().decode(AgentChatQuestion.self, from: JSONEncoder().encode(asked))
        XCTAssertEqual(sent.change, tool)
        let old = try JSONEncoder().encode(AgentChatQuestion(text: "Ship it?", options: [.init(label: "Yes")]))
        XCTAssertFalse(String(decoding: old, as: UTF8.self).contains("change"))
        XCTAssertNil(try JSONDecoder().decode(AgentChatQuestion.self, from: old).change)
    }

    /// A key is only ever in the yes.
    func testTheYesGoesOverTheLine() throws {
        let chat = UUID(), request = RemoteRequest.approve(id: "7", chat: chat, request: "ask-1", keys: ["PARCELS_KEY": "k"])
        let back = try JSONDecoder().decode(RemoteRequest.self, from: JSONEncoder().encode(request))
        guard case .approve("7", chat, "ask-1", let keys) = back else { return XCTFail("\(back)") }
        XCTAssertEqual(keys, ["PARCELS_KEY": "k"])
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(tool), as: UTF8.self).contains("\"k\""))
    }

    /// Settings from an Aere from before agents could.
    func testOlderSettingsStillRead() throws {
        let old = try JSONDecoder().decode(RemoteProjectSettings.self, from: Data(#"{"instructions":"","most":4000,"models":[]}"#.utf8))
        XCTAssertNil(old.agentsMay)
        XCTAssertNil(old.changes)
    }
}

import AereAgentKit
import Foundation
import XCTest

final class PhoneThreadHarnessIconTests: XCTestCase {
    func testEveryHarnessKindMapsToItsIcon() {
        let kinds: [(kind: String, mark: AgentBrandMark)] = [
            ("claude", .claude),
            ("claudecode", .claude),
            ("claude code", .claude),
            ("anthropic", .claude),
            ("codex", .codex),
            ("antigravity", .antigravity),
            ("gemini", .antigravity),
            ("geminicli", .antigravity),
            ("copilot", .copilot),
            ("github copilot", .copilot),
            ("opencode", .opencode),
            ("chatgpt", .openai),
            ("openai", .openai),
        ]
        for (kind, expected) in kinds {
            XCTAssertEqual(AgentBrandMark.forAgent(kind), expected, kind)
            XCTAssertEqual(AgentBrandMark.forAgent(kind.uppercased()), expected, kind)
        }
        XCTAssertNil(AgentBrandMark.forAgent("unknown-harness"))
    }

    func testEveryMarkHasItsOwnPath() {
        XCTAssertEqual(Set(AgentBrandMark.allCases.map(\.pathData)).count, AgentBrandMark.allCases.count)
        for mark in AgentBrandMark.allCases {
            XCTAssertEqual(AgentBrandMark.forAgent(mark.rawValue), mark)
            XCTAssertFalse(mark.pathData.isEmpty, mark.rawValue)
        }
    }
}

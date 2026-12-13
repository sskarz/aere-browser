@testable import Aere_Browser
import Foundation
import XCTest

extension CommandBarCommandsE2ETests {
    /// "@word" while Agents are off (or in a private window): the search row first, the agent rows under it. With Agents
    /// on, only the agent rows (as before).
    func testAtWordSearchesFirstWhileAgentsAreOff() {
        func list(_ text: String, on: Bool) -> [CommandBarSuggestion] {
            CommandBarSuggestion.suggestions(for: text, entries: [], spaces: [], history: [], searchTemplate: Self.template,
                                             commands: AppCommand.allCases, agentsAvailable: on)
        }
        for typed in ["@github", "@claude fix the tests", "@"] {
            let off = list(typed, on: false)
            XCTAssertEqual(off.first?.kind, .search, "\(typed): \(describe(off))")
            XCTAssertTrue(off.contains { $0.kind == .agentThread }, "The agent rows stay under it: \(typed)")
            XCTAssertEqual(Set(list(typed, on: true).map(\.kind)), [.agentThread], typed)
        }
    }
}

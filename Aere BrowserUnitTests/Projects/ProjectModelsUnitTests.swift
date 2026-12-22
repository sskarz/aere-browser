@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (Project models) What a project keeps about its models, and which one a chat gets from it.
@MainActor
final class ProjectModelsUnitTests: AereUnitTestCase {
    private let option = AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "default", choices: [
        .init(value: "default", name: "Default (recommended)", description: "Opus 5.6"),
        .init(value: "opus", name: "Opus 5.6", description: "For complex work"),
        .init(value: "fable", name: "Fable 5.2", description: "For your toughest challenges"),
        .init(value: "sonnet", name: "Sonnet 5.6", description: "Most efficient for simpler tasks"),
        .init(value: "haiku", name: "Haiku 5.5", description: "Fastest for quick answers"),
    ])

    override func setUpWithError() throws {
        try super.setUpWithError()
        addTeardownBlock {
            MainActor.assumeIsolated {
                ProjectModels.resetForTests()
                AgentPaneOptionsMemory.clear()
            }
        }
    }

    func testAPickIsKeptPerProjectRoleAndAgentAndCanGoBackToAutomatic() {
        let (one, two) = (UUID(), UUID())
        XCTAssertEqual(ProjectModels.model(for: .coordinator, .claude, in: one, from: option), "opus")
        XCTAssertEqual(ProjectModels.model(for: .thread, .claude, in: one, from: option), "sonnet")

        ProjectModels.pick("fable", for: .coordinator, .claude, in: one)
        ProjectModels.pick("haiku", for: .thread, .claude, in: one)
        XCTAssertEqual(ProjectModels.model(for: .coordinator, .claude, in: one, from: option), "fable", "the person may pick what Aere never does")
        XCTAssertEqual(ProjectModels.model(for: .thread, .claude, in: one, from: option), "haiku")
        XCTAssertNil(ProjectModels.picked(.thread, .codex, in: one), "another agent has its own")
        XCTAssertEqual(ProjectModels.model(for: .thread, .claude, in: two, from: option), "sonnet", "another project too")

        ProjectModels.pick(nil, for: .coordinator, .claude, in: one)
        XCTAssertEqual(ProjectModels.model(for: .coordinator, .claude, in: one, from: option), "opus")
        ProjectDeletion.forgetKeys(of: one)
        XCTAssertNil(ProjectModels.picked(.thread, .claude, in: one), "a deleted project's picks go with it")
    }

    func testAPickTheAgentNoLongerOffersFallsBackToAutomaticAndSaysSo() {
        let project = UUID()
        AgentPaneOptionsMemory.remember([option], for: .claude)
        ProjectModels.pick("opus-4", for: .coordinator, .claude, in: project)
        XCTAssertEqual(ProjectModels.model(for: .coordinator, .claude, in: project, from: option), "opus")
        let row = ProjectModels.row(.coordinator, .claude, in: project)
        XCTAssertEqual(row.value, "Opus 5.6")
        XCTAssertEqual(row.detail, "Automatic. Claude Code doesn’t offer opus-4 any more.")
    }

    func testAnAgentWithManyMakersModelsKeepsItsOwnUntilThePersonPicks() {
        let project = UUID()
        XCTAssertNil(ProjectModels.model(for: .coordinator, .opencode, in: project, from: option))
        ProjectModels.pick("haiku", for: .coordinator, .opencode, in: project)
        XCTAssertEqual(ProjectModels.model(for: .coordinator, .opencode, in: project, from: option), "haiku")
    }
}

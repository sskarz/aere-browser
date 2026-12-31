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

    func testAThreadsPickIsAnAgentAndItsModel() {
        let (one, two) = (UUID(), UUID())
        XCTAssertNil(ProjectModels.pickedThreadAgent(in: one))
        ProjectModels.use("deepseek", for: .thread, .opencode, in: one)
        XCTAssertEqual(ProjectModels.pickedThreadAgent(in: one), .opencode)
        XCTAssertEqual(ProjectModels.picked(.thread, .opencode, in: one), "deepseek")
        XCTAssertNil(ProjectModels.pickedThreadAgent(in: two), "another project keeps its own")
        ProjectModels.use("sonnet", for: .thread, .claude, in: one)
        ProjectModels.use("deepseek", for: .thread, .opencode, in: one)
        XCTAssertEqual(ProjectModels.pickedThreadAgent(in: one), .opencode, "the model it had there before")
        XCTAssertEqual(ProjectModels.picked(.thread, .claude, in: one), "sonnet", "for a thread that is asked for with Claude Code")
        ProjectModels.use("opus", for: .coordinator, .claude, in: one)
        XCTAssertEqual(ProjectModels.pickedThreadAgent(in: one), .opencode)
        ProjectDeletion.forgetKeys(of: one)
        XCTAssertNil(ProjectModels.pickedThreadAgent(in: one))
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

    func testGlobalDefaultsInheritAndPerProjectOverridesWin() {
        let project = UUID()
        ProjectModels.setDefaultAgent(.antigravity, for: .coordinator)
        ProjectModels.setDefaultAgent(.opencode, for: .thread)
        ProjectModels.setDefaultPick("sonnet", for: .coordinator, .claude)
        ProjectModels.setDefaultPick("haiku", for: .thread, .claude)
        XCTAssertEqual(ProjectModels.defaultAgent(for: .coordinator), .antigravity)
        XCTAssertEqual(ProjectModels.defaultAgent(for: .thread), .opencode)
        XCTAssertFalse(ProjectModels.hasCustomModels(in: project))
        XCTAssertEqual(ProjectModels.model(for: .coordinator, .claude, in: project, from: option), "sonnet")
        XCTAssertEqual(ProjectModels.model(for: .thread, .claude, in: project, from: option), "haiku")

        ProjectModels.pick("opus", for: .coordinator, .claude, in: project)
        XCTAssertTrue(ProjectModels.hasCustomModels(in: project))
        XCTAssertEqual(ProjectModels.model(for: .coordinator, .claude, in: project, from: option), "opus")

        ProjectModels.clearCustomModels(in: project)
        XCTAssertFalse(ProjectModels.hasCustomModels(in: project))
        XCTAssertEqual(ProjectModels.model(for: .coordinator, .claude, in: project, from: option), "sonnet")
        XCTAssertEqual(ProjectModels.defaultPicked(.coordinator, .claude), "sonnet")
    }

    func testOpenCodeMenuGroupsPutGoAboveFree() {
        let mixed = AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "opencode/pickle", choices: [
            .init(value: "anthropic/opus", name: "Anthropic / Opus"),
            .init(value: "opencode/pickle", name: "Big Pickle", pay: AgentPay(.free, "Free")),
            .init(value: "opencode-go/deepseek-v4.1-flash", name: "DeepSeek V4.1 Flash"),
            .init(value: "opencode-go/kimi-k3", name: "OpenCode Go / Kimi K3"),
        ])
        let groups = mixed.menuGroups
        XCTAssertEqual(groups.map(\.title), ["OpenCode Go", "Free", "Anthropic"])
        XCTAssertEqual(groups.map(\.isGo), [true, false, false])
        XCTAssertEqual(groups[0].choices.map(\.value), ["opencode-go/deepseek-v4.1-flash", "opencode-go/kimi-k3"])
        XCTAssertEqual(groups[1].choices.map(\.value), ["opencode/pickle"])

        AgentPaneOptionsMemory.remember([mixed], for: .opencode)
        XCTAssertEqual(ProjectModelMenus.buttonTitle(for: .opencode, role: .thread, pick: "opencode-go/deepseek-v4.1-flash"), "Go · DeepSeek V4.1 Flash")
    }

    func testProjectModelsViewCollapsesToOneRowUntilCustomized() {
        let view = ProjectModelsView(frame: NSRect(x: 0, y: 0, width: 420, height: 200))
        let rows: [ProjectModelsView.Row] = [
            .init(role: .coordinator, value: "Opus 5.6", detail: "Automatic"),
            .init(role: .thread, value: "Sonnet 5.6", detail: "Automatic"),
        ]
        view.apply(rows, summary: .init(isCustomized: false, title: "Using AI Agents defaults", detail: "Antigravity · OpenCode"), isReadOnly: false)
        XCTAssertEqual(view.rows.count, 1)
        XCTAssertFalse(view.customizeButton.isHidden)
        XCTAssertTrue(view.useDefaultsButton.isHidden)

        view.customizeButton.performClick(nil)
        XCTAssertEqual(view.rows.count, 3)
        XCTAssertTrue(view.customizeButton.isHidden)
        XCTAssertFalse(view.useDefaultsButton.isHidden)

        var didReset = false
        view.onResetToDefaults = { didReset = true }
        view.apply(rows, summary: .init(isCustomized: true, title: "Custom for this project", detail: "Claude Code · OpenCode"), isReadOnly: false)
        XCTAssertEqual(view.rows.count, 3)
        view.useDefaultsButton.performClick(nil)
        XCTAssertTrue(didReset)
    }
}

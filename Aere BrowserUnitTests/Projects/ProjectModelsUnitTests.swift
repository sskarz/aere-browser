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

    func testPerModelEffortOptionsAppearOnlyWhenSupportedAndIgnoreStaleValues() {
        let modelOption = AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "gpt-a", choices: [
            .init(value: "gpt-a", name: "GPT A", supportedEfforts: [
                .init(value: "low", name: "Low", description: "Fast"),
                .init(value: "medium", name: "Medium", description: "Balanced"),
            ], defaultEffort: "medium"),
            .init(value: "gpt-b", name: "GPT B", supportedEfforts: [
                .init(value: "medium", name: "Medium"),
                .init(value: "high", name: "High"),
            ], defaultEffort: "high"),
            .init(value: "gpt-plain", name: "GPT Plain", supportedEfforts: []),
        ])
        let effortOption = AgentChatConfigOption(id: CodexAppServerClient.effortOptionID, name: "Reasoning",
                                                 category: "thought_level", currentValue: "medium", choices: [
            .init(value: "low", name: "Low"),
            .init(value: "medium", name: "Medium"),
        ])
        AgentPaneOptionsMemory.remember([modelOption, effortOption], for: .codex)

        let optA = AgentPaneOptionsMemory.effortOption(for: .codex, model: "gpt-a")
        XCTAssertEqual(optA?.choices.map(\.value), ["low", "medium"])
        let optB = AgentPaneOptionsMemory.effortOption(for: .codex, model: "gpt-b")
        XCTAssertEqual(optB?.choices.map(\.value), ["medium", "high"])
        XCTAssertNil(AgentPaneOptionsMemory.effortOption(for: .codex, model: "gpt-plain"), "explicitly empty hides picker")

        // Scoped per model + graceful ignore when unsupported.
        let project = UUID()
        ProjectModels.setDefaultEffort("low", for: .coordinator, .codex, model: "gpt-a")
        ProjectModels.setDefaultEffort("high", for: .coordinator, .codex, model: "gpt-b")
        XCTAssertEqual(ProjectModels.effort(for: .coordinator, .codex, model: "gpt-a", in: project, from: optA!), "low")
        XCTAssertNil(ProjectModels.effort(for: .coordinator, .codex, model: "gpt-a", in: project,
                                          from: optB!), "stale/unsupported value ignored")
        XCTAssertEqual(ProjectModels.effort(for: .coordinator, .codex, model: "gpt-b", in: project, from: optB!), "high")

        // Per-project override wins, counts as customized, and clearCustomModels resets it without touching global defaults.
        ProjectModels.pickEffort("medium", for: .coordinator, .codex, model: "gpt-b", in: project)
        XCTAssertTrue(ProjectModels.hasCustomModels(in: project))
        XCTAssertEqual(ProjectModels.effort(for: .coordinator, .codex, model: "gpt-b", in: project, from: optB!), "medium")
        ProjectModels.clearCustomModels(in: project)
        XCTAssertFalse(ProjectModels.hasCustomModels(in: project))
        XCTAssertEqual(ProjectModels.effort(for: .coordinator, .codex, model: "gpt-b", in: project, from: optB!), "high")

        // Mac Settings & Project General effort popups hide cleanly when unsupported.
        ProjectModels.setDefaultPick("gpt-plain", for: .thread, .codex)
        let defaultsSection = AgentsProjectDefaultsSection()
        ProjectModels.setDefaultAgent(.codex, for: .coordinator)
        ProjectModels.setDefaultAgent(.codex, for: .thread)
        defaultsSection.refresh()
        XCTAssertFalse(defaultsSection.effortPickers[.coordinator]?.isHidden ?? true)
        XCTAssertTrue(defaultsSection.effortPickers[.thread]?.isHidden ?? false)

        let accessory = AgentRoleModelsAccessoryView(kind: .codex)
        accessory.refresh()
        XCTAssertFalse(accessory.effortPickers[.coordinator]?.isHidden ?? true)
        XCTAssertTrue(accessory.effortPickers[.thread]?.isHidden ?? false)

        let view = ProjectModelsView(frame: NSRect(x: 0, y: 0, width: 420, height: 200))
        view.apply([
            .init(role: .coordinator, value: "GPT A", detail: "AI Agents default", effortTitle: "Low"),
            .init(role: .thread, value: "GPT Plain", detail: "AI Agents default", effortTitle: nil),
        ], summary: .init(isCustomized: true, title: "Custom", detail: "Codex"), isReadOnly: false)
        XCTAssertFalse(view.effortButtons[0].isHidden)
        XCTAssertEqual(view.effortButtons[0].title, "Low")
        XCTAssertTrue(view.effortButtons[1].isHidden)
    }

    func testACPEffortIsCachedPerActiveModelIncludingExplicitAbsence() {
        let withEffort = [
            AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "m-thinking", choices: [
                .init(value: "m-thinking", name: "Thinking"),
                .init(value: "m-fast", name: "Fast"),
                .init(value: "m-unseen", name: "Unseen"),
            ]),
            AgentChatConfigOption(id: "thought_level", name: "Thinking", category: "thought_level", currentValue: "high", choices: [
                .init(value: "low", name: "Low"),
                .init(value: "high", name: "High"),
            ]),
        ]
        let withoutEffort = [
            AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "m-fast", choices: [
                .init(value: "m-thinking", name: "Thinking"),
                .init(value: "m-fast", name: "Fast"),
                .init(value: "m-unseen", name: "Unseen"),
            ]),
        ]
        AgentPaneOptionsMemory.remember(withEffort, for: .claude)
        // Unseen model must NOT inherit m-thinking's effort option before observation.
        XCTAssertNil(AgentPaneOptionsMemory.effortOption(for: .claude, model: "m-unseen"))
        XCTAssertEqual(AgentPaneOptionsMemory.effortOption(for: .claude, model: "m-thinking")?.choices.map(\.value), ["low", "high"])

        AgentPaneOptionsMemory.remember(withoutEffort, for: .claude, asDefaults: false)
        XCTAssertEqual(AgentPaneOptionsMemory.effortOption(for: .claude, model: "m-thinking")?.choices.map(\.value), ["low", "high"])
        XCTAssertNil(AgentPaneOptionsMemory.effortOption(for: .claude, model: "m-fast"))
        XCTAssertNil(AgentPaneOptionsMemory.effortOption(for: .claude, model: "m-unseen"))

        // Host wire output carries per-model ACP observations including explicit absence ([]), leaving unseen nil.
        let wired = RemoteHostOptions.wire(AgentPaneOptionsMemory.last(for: .claude), of: .claude)
        let wiredModel = wired.first { $0.kind == "model" }
        XCTAssertEqual(wiredModel?.choices.first { $0.value == "m-thinking" }?.supportedEfforts?.map(\.value), ["low", "high"])
        XCTAssertEqual(wiredModel?.choices.first { $0.value == "m-fast" }?.supportedEfforts, [])
        XCTAssertNil(wiredModel?.choices.first { $0.value == "m-unseen" }?.supportedEfforts)
    }

    func testHarnessOwnModelRowStillShowsLiveEffort() {
        let modelOption = AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "own-model", choices: [
            .init(value: "own-model", name: "Own Model", supportedEfforts: [
                .init(value: "low", name: "Low"),
                .init(value: "high", name: "High"),
            ], defaultEffort: "low"),
        ])
        let effortOption = AgentChatConfigOption(id: "thought_level", name: "Thinking", category: "thought_level", currentValue: "low", choices: [
            .init(value: "low", name: "Low"),
            .init(value: "high", name: "High"),
        ])
        // OpenCode has no Automatic selection, so model(...) returns nil when nothing is picked.
        AgentPaneOptionsMemory.remember([modelOption, effortOption], for: .opencode)
        let project = UUID()
        let defaultRow = ProjectModels.row(.coordinator, .opencode, in: project)
        XCTAssertEqual(defaultRow.effortTitle, "Default")

        ProjectModels.pickEffort("high", for: .coordinator, .opencode, model: "own-model", in: project)
        let customRow = ProjectModels.row(.coordinator, .opencode, in: project)
        XCTAssertEqual(customRow.effortTitle, "High")
    }

    func testAutomaticCoordinatorFiltersUnavailableLastUsedAndOptimisticClearUsesAutomatic() {
        let previousKinds = ProjectSpaces.availableKinds
        let previousLast = AgentPaneLastAgent.load()
        defer {
            ProjectSpaces.availableKinds = previousKinds
            if let previousLast { AgentPaneLastAgent.save(previousLast) } else { AereSettings.shared.defaults.removeObject(forKey: AgentPaneLastAgent.defaultsKey) }
            ProjectModels.resetForTests()
        }
        AgentPaneLastAgent.save(.opencode)
        ProjectSpaces.availableKinds = [.claude, .codex]
        let project = AereProject(id: UUID(), profileID: UUID(), name: "Auto test", icon: .stamp(.star, .ink), folders: [], coordinator: nil)
        XCTAssertEqual(ProjectModels.automaticCoordinator(readyKinds: [.claude, .codex]), .claude)
        XCTAssertEqual(ProjectModels.agent(of: project), .claude, "unavailable last-used harness falls back to first ready")

        // Automatic value stays independent of explicit override so optimistic clear resolves to automatic immediately.
        ProjectModels.setDefaultAgent(.codex, for: .coordinator)
        let defaults = RemoteAgentSettings.ProjectDefaults(
            coordinatorAgent: ProjectModels.defaultAgent(for: .coordinator)?.rawValue,
            threadAgent: nil,
            resolvedCoordinatorAgent: ProjectModels.automaticCoordinator(readyKinds: [.claude, .codex])?.rawValue,
            models: [:]
        )
        let settings = RemoteAgentSettings(agents: [], answersProjects: false, projectDefaults: defaults)
        XCTAssertEqual(settings.projectDefaults?.resolvedAgent(for: "coordinator", fallback: "antigravity"), "codex")
        let cleared = settings.with(.defaultAgent(role: "coordinator", agent: nil))
        XCTAssertEqual(cleared.projectDefaults?.resolvedAgent(for: "coordinator", fallback: "antigravity"), "claude")
        XCTAssertEqual(cleared.projectDefaults?.resolvedAgent(for: "thread", fallback: "antigravity"), "claude")
    }
}

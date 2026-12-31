@testable import Aere_Browser
import AereAgentKit
import AppKit
import XCTest

/// (`a16` Option A) Round-trip tests for `RemoteHostSettings` global Coordinator/Threads defaults,
/// `ProjectModels` pairing metadata (`agentKind`, `isGo`, `summary.agentKinds`), and `ProjectModelsView`
/// visual role-row invariants.
@MainActor
final class RemoteHostDefaultsUnitTests: AereUnitTestCase {
    private var previousChoicesOverride: [AgentPaneAgentChoice]?

    override func setUpWithError() throws {
        try super.setUpWithError()
        previousChoicesOverride = AgentPaneServices.testChoicesOverride
        addTeardownBlock {
            MainActor.assumeIsolated {
                AgentPaneServices.testChoicesOverride = self.previousChoicesOverride
                ProjectModels.resetForTests()
                AgentPaneOptionsMemory.clear()
            }
        }
    }

    func testRemoteHostSettingsGlobalDefaultsRoundTripAndValidation() async {
        AgentPaneServices.testChoicesOverride = [
            AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: []),
            AgentPaneAgentChoice(kind: .opencode, displayName: "OpenCode", isAvailable: true, unavailableReason: nil, models: []),
        ]
        await RemoteHostProjects.lookForAgents()

        let opencodeModels = AgentChatConfigOption(id: "model", name: "Model", category: "model",
                                                   currentValue: "opencode-go/deepseek-v4.1-flash-1214",
                                                   choices: [
                                                       .init(value: "opencode-go/deepseek-v4.1-flash-1214",
                                                             name: "OpenCode Go / DeepSeek V4.1 Flash 1214",
                                                             supportedEfforts: [
                                                                 .init(value: "low", name: "Low"),
                                                                 .init(value: "high", name: "High"),
                                                             ]),
                                                       .init(value: "opencode-go/plain", name: "OpenCode Go / Plain",
                                                             supportedEfforts: []),
                                                   ])
        AgentPaneOptionsMemory.remember([opencodeModels], for: .opencode)

        XCTAssertNil(RemoteHostSettings.change(.defaultAgent(role: "coordinator", agent: "claude")))
        XCTAssertNil(RemoteHostSettings.change(.defaultAgent(role: "thread", agent: "opencode")))
        XCTAssertNil(RemoteHostSettings.change(.defaultModel(role: "thread", agent: "opencode",
                                                             value: "opencode-go/deepseek-v4.1-flash-1214")))
        XCTAssertNil(RemoteHostSettings.change(.defaultEffort(role: "thread", agent: "opencode",
                                                              model: "opencode-go/deepseek-v4.1-flash-1214",
                                                              value: "high")))

        // Empty model ID and unavailable harness are rejected for non-nil writes.
        XCTAssertNotNil(RemoteHostSettings.change(.defaultEffort(role: "thread", agent: "opencode",
                                                                 model: "",
                                                                 value: "high")))
        XCTAssertNil(ProjectModels.defaultEffort(.thread, .opencode, model: ""))
        XCTAssertNotNil(RemoteHostSettings.change(.defaultModel(role: "thread", agent: "codex",
                                                                value: "gpt-any")))
        XCTAssertNotNil(RemoteHostSettings.change(.defaultEffort(role: "thread", agent: "codex",
                                                                 model: "gpt-any",
                                                                 value: "high")))
        // Clearing stale entries remains allowed even for an unavailable harness/model.
        XCTAssertNil(RemoteHostSettings.change(.defaultModel(role: "thread", agent: "codex", value: nil)))
        XCTAssertNil(RemoteHostSettings.change(.defaultEffort(role: "thread", agent: "codex", model: "old-model", value: nil)))

        // Unsupported effort level and unknown model are rejected cleanly.
        XCTAssertNotNil(RemoteHostSettings.change(.defaultEffort(role: "thread", agent: "opencode",
                                                                 model: "opencode-go/deepseek-v4.1-flash-1214",
                                                                 value: "extreme")))
        XCTAssertNotNil(RemoteHostSettings.change(.defaultEffort(role: "thread", agent: "opencode",
                                                                 model: "opencode-go/plain",
                                                                 value: "high")))
        XCTAssertNotNil(RemoteHostSettings.change(.defaultModel(role: "thread", agent: "opencode",
                                                                value: "nonexistent/model")))

        let snapshot = RemoteHostSettings.now()
        XCTAssertEqual(snapshot.projectDefaults?.coordinatorAgent, "claude")
        XCTAssertEqual(snapshot.projectDefaults?.threadAgent, "opencode")
        XCTAssertEqual(snapshot.projectDefaults?.model(for: "thread", agent: "opencode"),
                       "opencode-go/deepseek-v4.1-flash-1214")
        XCTAssertEqual(snapshot.projectDefaults?.effort(for: "thread", agent: "opencode",
                                                        model: "opencode-go/deepseek-v4.1-flash-1214"),
                       "high")

        // Clearing back to defaults succeeds cleanly.
        XCTAssertNil(RemoteHostSettings.change(.defaultEffort(role: "thread", agent: "opencode",
                                                              model: "opencode-go/deepseek-v4.1-flash-1214",
                                                              value: nil)))
        XCTAssertNil(RemoteHostSettings.change(.defaultModel(role: "thread", agent: "opencode", value: nil)))
        XCTAssertNil(RemoteHostSettings.change(.defaultAgent(role: "coordinator", agent: nil)))
        XCTAssertNil(RemoteHostSettings.change(.defaultAgent(role: "thread", agent: nil)))

        let cleared = RemoteHostSettings.now()
        XCTAssertNil(cleared.projectDefaults?.coordinatorAgent)
        XCTAssertNil(cleared.projectDefaults?.threadAgent)
        XCTAssertNil(cleared.projectDefaults?.model(for: "thread", agent: "opencode"))
        XCTAssertNil(cleared.projectDefaults?.effort(for: "thread", agent: "opencode",
                                                       model: "opencode-go/deepseek-v4.1-flash-1214"))
    }

    func testProjectModelsAndRemoteFormattingPopulateBrandLogosAndGoFlag() {
        let project = AereProject(id: UUID(), profileID: UUID(), name: "Aere",
                                  icon: .stamp(.star, .ink), folders: [], coordinator: .claude)
        let modelOption = AgentChatConfigOption(id: "model", name: "Model", category: "model",
                                                currentValue: "opencode-go/deepseek-v4.1-flash-1214",
                                                choices: [
                                                    .init(value: "opencode-go/deepseek-v4.1-flash-1214",
                                                          name: "OpenCode Go / DeepSeek V4.1 Flash 1214"),
                                                ])
        AgentPaneOptionsMemory.remember([modelOption], for: .opencode)
        ProjectModels.use("opencode-go/deepseek-v4.1-flash-1214", for: .thread, .opencode, in: project.id)

        let summary = ProjectModels.summary(for: project)
        XCTAssertTrue(summary.isCustomized)
        XCTAssertEqual(summary.agentKinds, [.claude, .opencode])

        let threadRow = ProjectModels.row(.thread, .opencode, in: project.id)
        XCTAssertEqual(threadRow.agentKind, .opencode)
        XCTAssertTrue(threadRow.isGo)

        let remote = RemoteProjectSettings(
            instructions: "",
            most: 4_000,
            models: [
                RemoteOption(id: "coordinator.antigravity", name: "Coordinator", kind: "model", value: "",
                             choices: [.init(value: "", name: "Automatic (Gemini Neon)")]),
                RemoteOption(id: "thread.opencode", name: "Threads", kind: "model",
                             value: "opencode-go/deepseek-v4.1-flash-1214",
                             choices: [
                                 .init(value: "", name: "Same as other OpenCode chats"),
                                 .init(value: "opencode-go/deepseek-v4.1-flash-1214",
                                       name: "OpenCode Go / DeepSeek V4.1 Flash 1214"),
                             ]),
            ],
            usesCustomModels: true
        )
        let layout = RemoteContextFormatting.modelsLayout(from: remote)
        XCTAssertEqual(layout.summary.agentKinds, [.antigravity, .opencode])
        XCTAssertEqual(layout.rows.map(\.agentKind), [.antigravity, .opencode])
        XCTAssertEqual(layout.rows.map(\.isGo), [false, true])

        // View lays out cleanly in both collapsed and expanded states with logos and Go badge present.
        let view = ProjectModelsView(frame: NSRect(x: 0, y: 0, width: 460, height: 240))
        view.apply(layout.rows, summary: .init(isCustomized: false, title: "Using AI Agents defaults",
                                               detail: "Antigravity \u{00B7} OpenCode",
                                               agentKinds: [.antigravity, .opencode]),
                   isReadOnly: false)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.rows.count, 1)
        XCTAssertFalse(view.customizeButton.isHidden)

        view.customizeButton.performClick(nil)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.rows.count, 3)
        XCTAssertTrue(view.customizeButton.isHidden)
        XCTAssertFalse(view.useDefaultsButton.isHidden)
        XCTAssertTrue(view.goBadges[0].isHidden)
        XCTAssertFalse(view.goBadges[1].isHidden)
    }

    func testDivergentAutomaticRolesAndGlobalThreadOrderingMatchHost() async {
        AgentPaneServices.testChoicesOverride = [
            AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: []),
            AgentPaneAgentChoice(kind: .opencode, displayName: "OpenCode", isAvailable: true, unavailableReason: nil, models: []),
        ]
        await RemoteHostProjects.lookForAgents()

        let claudeModels = AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "haiku", choices: [
            .init(value: "opus", name: "Opus 5.6", supportedEfforts: [.init(value: "high", name: "High")]),
            .init(value: "sonnet", name: "Sonnet 5.6", supportedEfforts: [.init(value: "low", name: "Low")]),
            .init(value: "haiku", name: "Haiku 5.5", supportedEfforts: [.init(value: "medium", name: "Medium")]),
        ])
        let openCodeModels = AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "opencode/one", choices: [
            .init(value: "opencode/one", name: "OpenCode / One"),
        ])
        AgentPaneOptionsMemory.remember([claudeModels], for: .claude)
        AgentPaneOptionsMemory.remember([openCodeModels], for: .opencode)

        let snapshot = RemoteHostSettings.now()
        XCTAssertEqual(snapshot.projectDefaults?.resolvedModels?["coordinator.claude"], "opus")
        XCTAssertEqual(snapshot.projectDefaults?.resolvedModels?["thread.claude"], "sonnet")
        XCTAssertEqual(snapshot.projectDefaults?.roleEfforts?["coordinator.claude"]?.line, "opus")
        XCTAssertEqual(snapshot.projectDefaults?.roleEfforts?["coordinator.claude"]?.choices.map(\.value), ["", "high"])
        XCTAssertEqual(snapshot.projectDefaults?.roleEfforts?["thread.claude"]?.line, "sonnet")
        XCTAssertEqual(snapshot.projectDefaults?.roleEfforts?["thread.claude"]?.choices.map(\.value), ["", "low"])

        // When global Threads harness differs from Coordinator, hosted project settings put that harness first.
        ProjectModels.setDefaultAgent(.claude, for: .coordinator)
        ProjectModels.setDefaultAgent(.opencode, for: .thread)
        let project = AereProject(id: UUID(), profileID: UUID(), name: "Aere",
                                  icon: .stamp(.star, .ink), folders: [], coordinator: .claude)
        let settings = RemoteHostProjectSettings.settings(of: project)
        let threadOptions = settings.models.filter { $0.id.hasPrefix("thread.") }
        XCTAssertEqual(threadOptions.first?.id, "thread.opencode")
        XCTAssertEqual(threadOptions.first?.name, "Threads")
    }
}

@testable import Aere_Browser
import AereAgentKit
import AppKit
import XCTest

/// (Project models) A project's coordinator and threads start on the models its settings say: Automatic at first, then
/// the person's picks. What is picked in a project never changes the chats outside it.
extension AgentPaneE2ETests {
    private static func models(_ opus: String = "opus") -> [AgentChatConfigOption] {
        [AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "default", choices: [
            .init(value: "default", name: "Default (recommended)", description: "Opus 5.6"),
            .init(value: opus, name: opus == "opus" ? "Opus 5.6" : "Opus 6", description: "For complex work"),
            .init(value: "fable", name: "Fable 5.2", description: "For your toughest challenges"),
            .init(value: "sonnet", name: "Sonnet 5.6", description: "Most efficient for simpler tasks"),
            .init(value: "haiku", name: "Haiku 5.5", description: "Fastest for quick answers"),
        ])]
    }

    private func modelsProject() async throws -> (PaneRig, BrowserWindowController, NSWindow, UUID, AgentPaneChat) {
        addTeardownBlock { MainActor.assumeIsolated { ProjectSpaces.resetForTests() } }
        let rig = paneRig()
        rig.launcher.claudeKeepsSessions()
        rig.launcher.listsOptionsOnLoad = true
        rig.launcher.optionsByKind[.claude] = Self.models()
        paneUseProjectChatFolder()
        let (controller, window) = try paneWindow()
        let space = controller.currentSpace.id
        paneMakeProject(controller, space, folders: [], name: "Models site")
        ProjectSides.set(.agents, for: space)
        addTeardownBlock { MainActor.assumeIsolated { paneRemoveProject(controller, space) } }
        AgentPaneLastAgent.save(.claude)
        let coordinator = try await paneCoordinator(controller, space)
        return (rig, controller, window, space, coordinator)
    }

    private func model(_ chat: AgentPaneChat) -> String? { chat.configOptions.first(where: \.isModel)?.currentValue }

    private func startModelsThread(_ controller: BrowserWindowController, _ space: UUID, _ task: String) async throws -> AgentPaneChat {
        let result = await ProjectMCPTools.startThread(.claude, task: task, in: space, byCoordinator: nil, owner: controller.agentPaneController)
        guard case .success(let started) = result else { XCTFail("the thread didn't start: \(result)"); throw CancellationError() }
        _ = await waitUntil(timeout: 8) { started.chat.phase == .ready && started.chat.entries.count >= 2 }
        return started.chat
    }

    func testAProjectsCoordinatorAndThreadsUseTheirOwnModels() async throws {
        let (_, controller, window, space, coordinator) = try await modelsProject()
        let remembered = AgentPaneChat.rememberedKey(.claude, "model")
        AereSettings.shared.defaults.removeObject(forKey: remembered)
        _ = await waitUntil(timeout: 5) { self.model(coordinator) == "opus" }
        XCTAssertEqual(model(coordinator), "opus", "Automatic: the biggest one, never Fable")
        let first = try await startModelsThread(controller, space, "Tidy the README")
        XCTAssertEqual(model(first), "sonnet", "Automatic: a smaller one")

        // The project's settings start collapsed to one row, then expand to change Coordinator / Threads.
        let section = try XCTUnwrap(showProjectSettings(controller, window, at: .general).card).modelsView
        XCTAssertEqual(section.rows.count, 1)
        XCTAssertFalse(section.customizeButton.isHidden)
        section.customizeButton.performClick(nil)
        XCTAssertEqual(section.models.map(\.value), ["Opus 5.6", "Sonnet 5.6"])
        XCTAssertNotNil(driver.findView(identifier: "aere.context.models.coordinator", in: window))
        await paneSnapshot(window, "project-models-light")
        await paneSnapshot(window, "project-models-dark")
        section.buttons[0].performClick(nil)
        let menu = try XCTUnwrap(BrowserWindowController.lastProjectMenu)
        XCTAssertEqual(menu.items.first?.title, "Automatic (Opus 5.6)")
        XCTAssertEqual(menu.items.first?.state, .on)
        let haiku = try XCTUnwrap(menu.items.first { $0.title == "Haiku 5.5" })
        _ = haiku.target?.perform(haiku.action, with: haiku)
        _ = await waitUntil(timeout: 5) { self.model(coordinator) == "haiku" }
        XCTAssertEqual(model(coordinator), "haiku", "the coordinator takes it at once")
        XCTAssertEqual(model(first), "sonnet", "its threads keep theirs")

        // Picked in a thread's own box: that thread only.
        first.setOption("model", value: "fable")
        _ = await waitUntil(timeout: 5) { self.model(first) == "fable" && first.changingOption == nil }
        _ = await waitUntil(timeout: 3) { ProjectChatStore.record(first.projectKey)?.pickedModel == "fable" }
        XCTAssertEqual(ProjectChatStore.record(first.projectKey)?.pickedModel, "fable", "saved, so it is still its model after a relaunch")
        let second = try await startModelsThread(controller, space, "Write the docs")
        XCTAssertEqual(model(second), "sonnet")
        first.setPickedModel(nil)
        first.takeProjectModel()
        _ = await waitUntil(timeout: 5) { self.model(first) == "sonnet" }
        XCTAssertEqual(model(first), "sonnet", "back to the project's")
        // Picked in the coordinator's own box: the project's setting.
        coordinator.setOption("model", value: "opus")
        _ = await waitUntil(timeout: 5) { ProjectModels.picked(.coordinator, .claude, in: space) == "opus" }
        XCTAssertEqual(ProjectModels.picked(.coordinator, .claude, in: space), "opus")
        XCTAssertNil(AereSettings.shared.defaults.string(forKey: remembered), "chats outside the project keep their own model")
    }

    /// (Sanskar, 2026-12-27: "i changed the threads model to opencode deepseek … but it still shows gemini neon") A model
    /// picked under another agent was kept for that agent only: the row, and every new thread, stayed with the coordinator's.
    func testAModelOfAnotherAgentIsWhatThreadsStartWith() async throws {
        let (rig, controller, window, space, coordinator) = try await modelsProject()
        _ = await waitUntil(timeout: 5) { self.model(coordinator) == "opus" }
        let deepSeek = "openrouter/deepseek-v4.1-flash-1214"
        let listed = [AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "zen/free", choices: [
            .init(value: "zen/free", name: "OpenCode Zen / Free"), .init(value: deepSeek, name: "OpenRouter / DeepSeek V4.1 Flash 1214"),
        ])]
        rig.launcher.optionsByKind[.opencode] = listed
        rig.launcher.choiceList.append(AgentPaneAgentChoice(kind: .opencode, displayName: "OpenCode", isAvailable: true, unavailableReason: nil, models: []))
        AgentPaneOptionsMemory.remember(listed, for: .opencode)
        _ = await ProjectSpaces.availableChoice(.opencode)
        let project = try XCTUnwrap(AereProjects.project(space))
        XCTAssertEqual(ProjectModels.threadAgent(of: project), .claude, "the coordinator's until one is picked")

        let section = try XCTUnwrap(showProjectSettings(controller, window, at: .general).card).modelsView
        func ticked() -> [String] {
            func all(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(all) ?? []) } }
            return all(controller.projectModelMenu(.thread, for: project)).filter { $0.state == .on }.map(\.title)
        }
        func choose(_ id: String) throws {
            let item = try XCTUnwrap(controller.projectModelMenu(.thread, for: project).item(withIdentifier: "aere.context.models.thread.\(id)"))
            _ = item.target?.perform(item.action, with: item)
        }
        XCTAssertEqual(ticked(), ["Automatic (Sonnet 5.6)"])
        try choose("claude.4")
        XCTAssertEqual(ticked(), ["Haiku 5.5"])
        try choose("opencode.1")
        XCTAssertEqual(ticked(), ["OpenCode Threads", "DeepSeek V4.1 Flash 1214"], "one model in all of the menu, grouped under its provider header, and the submenu it is in")
        XCTAssertEqual(section.models.map(\.value), ["Opus 5.6", "OpenRouter / DeepSeek V4.1 Flash 1214"])
        XCTAssertEqual(section.models.last?.detail, "Your pick for OpenCode.")
        XCTAssertEqual(model(coordinator), "opus", "the coordinator keeps its own")

        // The coordinator names no agent: the pick. It names one because the person asked: that one, with its own model.
        let mcp = try projectMCP(coordinator)
        let first = await projectCall(mcp, "start_thread", ["title": "Docs", "task": "Write the docs", "pass_on": "none"])
        XCTAssertFalse(first.isError, first.text)
        XCTAssertTrue(first.text.contains("with OpenCode"), first.text)
        let second = await projectCall(mcp, "start_thread", ["agent": "claude", "title": "Tests", "task": "Write the tests", "pass_on": "none"])
        XCTAssertTrue(second.text.contains("with Claude Code"), second.text)
        let nobody = await projectCall(mcp, "start_thread", ["agent": "nobody", "task": "Write the tests", "pass_on": "none"])
        XCTAssertTrue(nobody.isError)
        _ = await waitUntil(timeout: 8) {
            let threads = ProjectSpaces.threads(in: space)
            return threads.count == 2 && self.model(threads[0]) == deepSeek && self.model(threads[1]) == "haiku"
        }
        XCTAssertEqual(ProjectSpaces.threads(in: space).map(\.choice.kind), [.opencode, .claude])
        XCTAssertEqual(ProjectSpaces.threads(in: space).map(model), [deepSeek, "haiku"])
        let planned = await projectCall(mcp, "propose_threads", ["threads": [["title": "Site", "task": "Build the site"]]])
        XCTAssertFalse(planned.isError, planned.text)
        // The person's own + starts with it too, whatever agent was used last.
        AgentPaneLastAgent.save(.claude)
        XCTAssertEqual(controller.projectDesk.threadsPanel.defaultAgent(), .opencode)

        // Not set up any more: nobody takes its place unasked.
        let all = rig.launcher.choiceList
        rig.launcher.choiceList.removeAll { $0.kind == .opencode }
        let gone = await projectCall(mcp, "start_thread", ["title": "More", "task": "Write more docs", "pass_on": "none"])
        XCTAssertTrue(gone.isError)
        XCTAssertTrue(gone.text.contains("Don't use another one"), gone.text)
        XCTAssertTrue(controller.projectDesk.threadsPanel.availableAgents().contains(.opencode), "the card still says OpenCode")
        rig.launcher.choiceList = all
        _ = await ProjectSpaces.availableChoice(.opencode)

        // Back to how it was: the coordinator's agent, on Automatic.
        try choose("claude.automatic")
        XCTAssertNil(ProjectModels.pickedThreadAgent(in: space))
        XCTAssertEqual(ticked(), ["Automatic (Sonnet 5.6)"])
        XCTAssertEqual(section.models.map(\.value), ["Opus 5.6", "Sonnet 5.6"])
        // The same model once more under OpenCode, where it still is: that is a change of agent.
        try choose("opencode.1")
        XCTAssertEqual(ProjectModels.threadAgent(of: project), .opencode)
    }

    func testAnAutomaticCoordinatorMovesToANewerModelWhenItWakes() async throws {
        let (rig, _, _, _, coordinator) = try await modelsProject()
        XCTAssertTrue(coordinator.send("Plan the site", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 8) { coordinator.phase == .ready && coordinator.entries.count >= 2 && self.model(coordinator) == "opus" }
        XCTAssertTrue(coordinator.rest())
        rig.launcher.optionsByKind[.claude] = Self.models("opus-6")
        XCTAssertTrue(coordinator.send("Go on", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 8) { coordinator.phase == .ready && self.model(coordinator) == "opus-6" }
        XCTAssertEqual(model(coordinator), "opus-6", "the newer one the agent lists now")
    }

    /// Two changes in a row: the second came while the agent was still taking the first, and was lost.
    func testTheLastOfTwoQuickModelChangesWins() async throws {
        let (_, controller, _, space, coordinator) = try await modelsProject()
        _ = await waitUntil(timeout: 5) { self.model(coordinator) == "opus" && coordinator.changingOption == nil }
        controller.pickProjectModel("haiku", for: .coordinator, .claude, in: space)
        controller.pickProjectModel("sonnet", for: .coordinator, .claude, in: space)
        _ = await waitUntil(timeout: 5) { self.model(coordinator) == "sonnet" }
        XCTAssertEqual(model(coordinator), "sonnet")
        XCTAssertEqual(ProjectModels.picked(.coordinator, .claude, in: space), "sonnet")
    }

    /// Try again used to carry the failed chat's model over the project's setting.
    func testTryAgainUsesTheProjectsModelAsItIsNow() async throws {
        let (rig, controller, _, space, coordinator) = try await modelsProject()
        XCTAssertTrue(coordinator.send("Plan the site", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 8) { coordinator.phase == .ready && coordinator.entries.count >= 2 && self.model(coordinator) == "opus" }
        XCTAssertTrue(coordinator.rest())
        rig.launcher.startErrorsByKind[.claude] = .timedOut("session/load")
        XCTAssertTrue(coordinator.send("Go on", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) { coordinator.hasFailed }
        rig.launcher.startErrorsByKind = [:]
        controller.pickProjectModel("haiku", for: .coordinator, .claude, in: space)
        controller.agentPaneController.retryFailedChat()
        _ = await waitUntil(timeout: 8) { ProjectSpaces.coordinator(in: space).map { $0 !== coordinator && self.model($0) == "haiku" } ?? false }
        XCTAssertEqual(ProjectSpaces.coordinator(in: space).flatMap(model), "haiku")
    }

    /// A model picked while the chat rests (its agent's program closed) used to be dropped without a word.
    func testAModelPickedWhileTheCoordinatorRestsIsUsedWhenItWakes() async throws {
        let (_, _, _, _, coordinator) = try await modelsProject()
        XCTAssertTrue(coordinator.send("Plan the site", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 8) { coordinator.phase == .ready && coordinator.entries.count >= 2 && self.model(coordinator) == "opus" }
        XCTAssertTrue(coordinator.rest())
        coordinator.setOption("model", value: "sonnet")
        XCTAssertEqual(coordinator.modelOption?.currentValue, "sonnet", "shown at once")
        XCTAssertTrue(coordinator.send("Go on", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 8) { coordinator.phase == .ready && self.model(coordinator) == "sonnet" }
        XCTAssertEqual(model(coordinator), "sonnet")
    }

    func testCoordinatorAndThreadsApplyConfiguredPerModelEffortOnLaunch() async throws {
        addTeardownBlock { MainActor.assumeIsolated { ProjectSpaces.resetForTests() } }
        let rig = paneRig()
        rig.launcher.claudeKeepsSessions()
        rig.launcher.listsOptionsOnLoad = true
        rig.launcher.optionsByKind[.claude] = Self.models() + [
            AgentChatConfigOption(id: "thought_level", name: "Thinking", category: "thought_level", currentValue: "medium", choices: [
                .init(value: "low", name: "Low"),
                .init(value: "medium", name: "Medium"),
                .init(value: "high", name: "High"),
            ]),
        ]
        paneUseProjectChatFolder()
        let (controller, _) = try paneWindow()
        let space = controller.currentSpace.id
        paneMakeProject(controller, space, folders: [], name: "Effort site")
        addTeardownBlock { MainActor.assumeIsolated { paneRemoveProject(controller, space) } }
        AgentPaneLastAgent.save(.claude)
        ProjectModels.setDefaultEffort("high", for: .coordinator, .claude, model: "opus")
        ProjectModels.setDefaultEffort("low", for: .thread, .claude, model: "sonnet")
        let coordinator = try await paneCoordinator(controller, space)
        func effort(_ chat: AgentPaneChat) -> String? { chat.configOptions.first(where: \.isEffort)?.currentValue }
        _ = await waitUntil(timeout: 5) { self.model(coordinator) == "opus" && effort(coordinator) == "high" }
        XCTAssertEqual(effort(coordinator), "high")
        let thread = try await startModelsThread(controller, space, "Check effort")
        _ = await waitUntil(timeout: 5) { self.model(thread) == "sonnet" && effort(thread) == "low" }
        XCTAssertEqual(effort(thread), "low")
    }

    func testStartupEffortRevalidatesAfterModelSwitchAndSkipsOnRefusal() async throws {
        addTeardownBlock { MainActor.assumeIsolated { ProjectSpaces.resetForTests() } }
        let rig = paneRig()
        rig.launcher.claudeKeepsSessions()
        rig.launcher.listsOptionsOnLoad = true
        let initialOptions = [
            AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "m-initial", choices: [
                .init(value: "m-initial", name: "Initial"),
                .init(value: "m-target", name: "Target"),
                .init(value: "m-refused", name: "Refused"),
            ]),
            AgentChatConfigOption(id: "thought_level", name: "Thinking", category: "thought_level", currentValue: "alpha", choices: [
                .init(value: "alpha", name: "Alpha"),
                .init(value: "beta", name: "Beta"),
            ]),
        ]
        rig.launcher.optionsByKind[.claude] = initialOptions
        paneUseProjectChatFolder()
        let (controller, _) = try paneWindow()
        let space = controller.currentSpace.id
        paneMakeProject(controller, space, folders: [], name: "Revalidate site")
        addTeardownBlock { MainActor.assumeIsolated { paneRemoveProject(controller, space) } }
        AgentPaneLastAgent.save(.claude)

        // 1. Disjoint choice + changed option ID (`thought_level` -> `reasoning_effort`) on startup.
        // Pre-seed a stale remembered effort on the initial model to verify it is NOT sent on old option ID.
        let rememberedEffortKey = AgentPaneChat.rememberedKey(.claude, "thought_level")
        AereSettings.shared.defaults.set("beta", forKey: rememberedEffortKey)
        addTeardownBlock { MainActor.assumeIsolated { AereSettings.shared.defaults.removeObject(forKey: rememberedEffortKey) } }
        ProjectModels.pick("m-target", for: .coordinator, .claude, in: space)
        ProjectModels.pickEffort("gamma", for: .coordinator, .claude, model: "m-target", in: space)
        rig.launcher.onClientCreated = { client in
            client.onSetOption = { id, value, opts in
                if id == "model", value == "m-target" {
                    opts = [
                        AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "m-target", choices: [
                            .init(value: "m-initial", name: "Initial"),
                            .init(value: "m-target", name: "Target"),
                            .init(value: "m-refused", name: "Refused"),
                        ]),
                        AgentChatConfigOption(id: "reasoning_effort", name: "Reasoning", category: "reasoning_effort", currentValue: "delta", choices: [
                            .init(value: "gamma", name: "Gamma"),
                            .init(value: "delta", name: "Delta"),
                        ]),
                    ]
                } else if id == "model", value == "m-refused" {
                    // Simulate refusal: keep currentValue on m-initial without throwing.
                    return
                } else if let idx = opts.firstIndex(where: { $0.id == id }) {
                    opts[idx].currentValue = value
                }
            }
        }
        let coordinator = try await paneCoordinator(controller, space)
        let firstClient = try XCTUnwrap(rig.launcher.clients.last)
        _ = await waitUntil(timeout: 5) {
            self.model(coordinator) == "m-target" && coordinator.configOptions.first(where: \.isEffort)?.currentValue == "gamma"
        }
        XCTAssertEqual(coordinator.configOptions.first(where: \.isEffort)?.id, "reasoning_effort")
        XCTAssertEqual(coordinator.configOptions.first(where: \.isEffort)?.currentValue, "gamma")
        XCTAssertFalse(firstClient.optionChanges.contains { $0.0 == "thought_level" },
                       "old option ID must not be sent after model switch")

        // 2. Model-switch refusal: target model's effort must NOT be sent against the original model.
        rig.launcher.optionsByKind[.claude] = initialOptions
        ProjectModels.pick("m-refused", for: .thread, .claude, in: space)
        ProjectModels.pickEffort("beta", for: .thread, .claude, model: "m-refused", in: space)
        let refusedThread = try await startModelsThread(controller, space, "Refused model switch")
        let refusedClient = try XCTUnwrap(rig.launcher.clients.last)
        _ = await waitUntil(timeout: 5) { refusedClient.optionChanges.contains { $0.0 == "model" && $0.1 == "m-refused" } }
        XCTAssertEqual(model(refusedThread), "m-initial")
        XCTAssertFalse(refusedClient.optionChanges.contains { $0.0 == "thought_level" },
                       "effort for refused target model must never reach original model")
    }

    func testLiveModelChangeReconcilesEffortAndClearingRestoresDefault() async throws {
        addTeardownBlock { MainActor.assumeIsolated { ProjectSpaces.resetForTests() } }
        let rig = paneRig()
        rig.launcher.claudeKeepsSessions()
        rig.launcher.listsOptionsOnLoad = true
        rig.launcher.optionsByKind[.claude] = [
            AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "m-a", choices: [
                .init(value: "m-a", name: "Model A", supportedEfforts: [.init(value: "low", name: "Low"), .init(value: "high", name: "High")], defaultEffort: "low"),
                .init(value: "m-b", name: "Model B", supportedEfforts: [.init(value: "medium", name: "Medium"), .init(value: "max", name: "Max")], defaultEffort: "medium"),
            ]),
            AgentChatConfigOption(id: "thought_level", name: "Reasoning", category: "thought_level", currentValue: "low", choices: [
                .init(value: "low", name: "Low"),
                .init(value: "high", name: "High"),
            ]),
        ]
        paneUseProjectChatFolder()
        let (controller, _) = try paneWindow()
        let space = controller.currentSpace.id
        paneMakeProject(controller, space, folders: [], name: "Live effort site")
        addTeardownBlock { MainActor.assumeIsolated { paneRemoveProject(controller, space) } }
        AgentPaneLastAgent.save(.claude)
        ProjectModels.pick("m-a", for: .coordinator, .claude, in: space)
        ProjectModels.pickEffort("max", for: .coordinator, .claude, model: "m-b", in: space)
        let coordinator = try await paneCoordinator(controller, space)
        let client = try XCTUnwrap(rig.launcher.clients.last)
        client.onSetOption = { id, value, opts in
            if id == "model", value == "m-b" {
                opts[0].currentValue = "m-b"
                opts[1] = AgentChatConfigOption(id: "thought_level", name: "Reasoning", category: "thought_level", currentValue: "medium", choices: [
                    .init(value: "medium", name: "Medium"),
                    .init(value: "max", name: "Max"),
                ])
            } else if let idx = opts.firstIndex(where: { $0.id == id }) {
                opts[idx].currentValue = value
            }
        }
        _ = await waitUntil(timeout: 5) { coordinator.phase == .ready && self.model(coordinator) == "m-a" }
        ProjectModels.use("m-b", for: .coordinator, .claude, in: space)
        _ = await waitUntil(timeout: 5) { self.model(coordinator) == "m-b" && coordinator.configOptions.first(where: \.isEffort)?.currentValue == "max" }
        XCTAssertEqual(coordinator.configOptions.first(where: \.isEffort)?.currentValue, "max")

        // Clearing custom effort with no global override restores harness-reported default ("medium").
        ProjectModels.useEffort(nil, for: .coordinator, .claude, model: "m-b", in: space)
        _ = await waitUntil(timeout: 5) { coordinator.configOptions.first(where: \.isEffort)?.currentValue == "medium" }
        XCTAssertEqual(coordinator.configOptions.first(where: \.isEffort)?.currentValue, "medium")

        // Clearing custom effort during a live model switch carries reset intent through model acknowledgement.
        ProjectModels.pick("m-a", for: .coordinator, .claude, in: space)
        ProjectModels.pickEffort("high", for: .coordinator, .claude, model: "m-a", in: space)
        client.onSetOption = { id, value, opts in
            if id == "model", value == "m-a" {
                opts[0].currentValue = "m-a"
                opts[1] = AgentChatConfigOption(id: "thought_level", name: "Reasoning", category: "thought_level", currentValue: "high", choices: [
                    .init(value: "low", name: "Low"),
                    .init(value: "high", name: "High"),
                ])
            } else if let idx = opts.firstIndex(where: { $0.id == id }) {
                opts[idx].currentValue = value
            }
        }
        ProjectModels.pickEffort(nil, for: .coordinator, .claude, model: "m-a", in: space)
        coordinator.takeProjectModel(clearingEffort: true)
        _ = await waitUntil(timeout: 5) {
            self.model(coordinator) == "m-a" && coordinator.configOptions.first(where: \.isEffort)?.currentValue == "low"
        }
        XCTAssertEqual(coordinator.configOptions.first(where: \.isEffort)?.currentValue, "low")
    }

    func testStandaloneStartupAppliesRememberedDisjointEffortAfterModelSwitch() async throws {
        let rig = paneRig()
        let modelKey = AgentPaneChat.rememberedKey(.claude, "model")
        let effortKey = AgentPaneChat.rememberedKey(.claude, "thought_level")
        AereSettings.shared.defaults.set("m-target", forKey: modelKey)
        AereSettings.shared.defaults.set("gamma", forKey: effortKey)
        addTeardownBlock { MainActor.assumeIsolated {
            AereSettings.shared.defaults.removeObject(forKey: modelKey)
            AereSettings.shared.defaults.removeObject(forKey: effortKey)
        } }
        rig.launcher.optionsByKind[.claude] = [
            AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "m-initial", choices: [
                .init(value: "m-initial", name: "Initial"),
                .init(value: "m-target", name: "Target"),
            ]),
            AgentChatConfigOption(id: "thought_level", name: "Thinking", category: "thought_level", currentValue: "alpha", choices: [
                .init(value: "alpha", name: "Alpha"),
            ]),
        ]
        rig.launcher.onClientCreated = { client in
            client.onSetOption = { id, value, opts in
                if id == "model", value == "m-target" {
                    opts = [
                        AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "m-target", choices: [
                            .init(value: "m-initial", name: "Initial"),
                            .init(value: "m-target", name: "Target"),
                        ]),
                        AgentChatConfigOption(id: "thought_level", name: "Thinking", category: "thought_level", currentValue: "delta", choices: [
                            .init(value: "gamma", name: "Gamma"),
                            .init(value: "delta", name: "Delta"),
                        ]),
                    ]
                } else if let idx = opts.firstIndex(where: { $0.id == id }) {
                    opts[idx].currentValue = value
                }
            }
        }
        let (controller, _) = try paneWindow()
        let chat = try XCTUnwrap(controller.agentPaneController.startChat(.init(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: [])))
        _ = await waitUntil(timeout: 5) {
            self.model(chat) == "m-target" && chat.configOptions.first(where: \.isEffort)?.currentValue == "gamma"
        }
        XCTAssertEqual(chat.configOptions.first(where: \.isEffort)?.currentValue, "gamma")
    }
}

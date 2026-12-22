@testable import Aere_Browser
import AereAgentKit
import AppKit
import XCTest

/// (Project models) A project's coordinator and threads start on the models its Context tab says: Automatic at first, then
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

        // The Context tab shows both and changes them.
        controller.showProjectContext()
        controller.refreshProjectDesk()
        window.layoutIfNeeded()
        let section = controller.projectDesk.threadsPanel.context.modelsSection
        XCTAssertEqual(section.rows.map(\.value), ["Opus 5.6", "Sonnet 5.6"])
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
}

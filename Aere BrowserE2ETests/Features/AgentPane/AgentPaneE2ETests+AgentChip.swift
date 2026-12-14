@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Agents redesign PR 2) The agent is a chip in the composer, not a first step: the pane opens on "What should we work
/// on?" with a new chat already started with the agent used last (else the first ready one). The agent menu lists only
/// ready agents; with none ready one quiet line goes to Settings ▸ AI Agents. Mid-chat the chip switches agent by
/// starting a new chat that gets a short summary (Hand to's note) as Aere's visible first message.
/// Snapshots: `agents-redesign-pr2-*-{light,dark}.png` (copied to docs/screenshots/agents-redesign/pr2/).
extension AgentPaneE2ETests {
    private func chipChoices() -> [AgentPaneAgentChoice] {
        [
            AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: []),
            AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil, models: []),
            AgentPaneLauncher.installChoice(.antigravity, "Antigravity"),
            AgentPaneAgentChoice(kind: .copilot, displayName: "GitHub Copilot", isAvailable: true, unavailableReason: nil, models: []),
        ]
    }

    func testNewChatBoxStartsWithTheAgentUsedLast() async throws {
        let rig = paneRig()
        rig.launcher.choiceList = chipChoices()
        rig.launcher.optionsByKind[.codex] = FakePaneChatClient.sampleOptions
        AgentPaneLastAgent.save(.codex)
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        XCTAssertTrue(panePressShortcut(in: window))
        let pane = try paneView(controller)
        let started = await waitUntil(timeout: 5) { panes.chat?.choice.kind == .codex && panes.chat?.phase == .ready }
        XCTAssertTrue(started, "the agent used last: \(String(describing: panes.chat?.choice.kind))")
        XCTAssertEqual(rig.launcher.clients.map(\.kind), [.codex], "one chat, started once")
        XCTAssertTrue(pane.showsEmpty, "the new chat box")
        let heading = try XCTUnwrap(driver.findView(identifier: "aere.agentPane.heading", in: window) as? NSTextField)
        XCTAssertEqual(heading.stringValue, "What should we work on?")
        XCTAssertEqual(pane.composer.placeholder, "Ask a question, or describe a job…")
        window.layoutIfNeeded()
        let chip = try paneFind("aere.agentPane.agentChip", in: window)
        XCTAssertFalse(chip.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(chip.accessibilityValue() as? String, "codex")
        let model = try paneFind("aere.agentPane.modelChip", in: window)
        let live = await waitUntil(timeout: 3) { (model as? AgentPanePillButton)?.title == "Sonnet 4.5" }
        XCTAssertTrue(live, "the model chip reads the agent's own models: \((model as? AgentPanePillButton)?.title ?? "-")")
        XCTAssertTrue(driver.findView(identifier: "aere.agentPane.chooser", in: window) == nil, "no chooser screen")
        await paneSnapshot(window, "agents-redesign-pr2-new-chat-light")
        await paneSnapshot(window, "agents-redesign-pr2-new-chat-dark")

        // Return sends: the box becomes the chat.
        try await paneSend("hello", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        XCTAssertFalse(pane.showsEmpty)
        XCTAssertEqual(panes.chats.count, 1)

        // Nothing used last: the first ready agent in roster order.
        AereSettings.shared.defaults.removeObject(forKey: AgentPaneLastAgent.defaultsKey)
        XCTAssertEqual(AgentPaneAgentPicking.defaultChoice(AgentPaneAgentPicking.ready(chipChoices(), signedOut: []), last: nil)?.kind,
                       .claude)
        XCTAssertEqual(AgentPaneAgentPicking.defaultChoice(AgentPaneAgentPicking.ready(chipChoices(), signedOut: [.claude]),
                                                           last: .claude)?.kind, .codex, "a signed-out agent used last isn't the default")
    }

    func testAgentMenuListsOnlyReadyAgents() async throws {
        let rig = paneRig()
        rig.launcher.choiceList = chipChoices()
        AgentPaneLastAgent.save(.claude)
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        XCTAssertTrue(panePressShortcut(in: window))
        try await panePickAgent(.claude, window: window)
        AgentPaneSignInMemory.set(.copilot, needsSignIn: true)  // (as after Copilot said it isn't signed in)
        let menu = try paneOpenMenu("agent", in: window)
        XCTAssertEqual(menu.rows.first?.item.title, "Pick an agent")
        let ids = menu.rows.map(\.item.id).filter { $0.hasPrefix("aere.agentPane.agent.") }
        XCTAssertEqual(ids, ["aere.agentPane.agent.claude", "aere.agentPane.agent.codex"],
                       "not installed (Antigravity) and signed out (Copilot) aren't offered")
        XCTAssertEqual(menu.row("aere.agentPane.agent.claude")?.item.detail, "Last used · ready")
        XCTAssertEqual(menu.row("aere.agentPane.agent.claude")?.item.isOn, true)
        XCTAssertEqual(menu.row("aere.agentPane.agent.codex")?.item.detail, "Ready · signs in with ChatGPT")
        XCTAssertNotNil(menu.row("aere.agentPane.agent.codex")?.item.logo)
        XCTAssertEqual(menu.rows.last?.item.title, AgentPaneAgentPicking.pickFootnote)
        let words = menu.rows.map { "\($0.item.title) \($0.item.detail ?? "")" }.joined(separator: " ")
        for banned in ["Set it up", "Sign in", "Not on this Mac", "can't chat"] {
            XCTAssertFalse(words.contains(banned), "no setup in the pane: \(words)")
        }
        await paneSnapshot(window, "agents-redesign-pr2-agent-menu-light")
        await paneSnapshot(window, "agents-redesign-pr2-agent-menu-dark")

        // Picking another agent before the first message: the new chat starts again with it.
        let first = try XCTUnwrap(rig.launcher.clients.last)
        paneClick(try paneFind("aere.agentPane.agent.codex", in: window), in: window)
        let swapped = await waitUntil(timeout: 5) { panes.chat?.choice.kind == .codex && panes.chat?.phase == .ready }
        XCTAssertTrue(swapped)
        XCTAssertTrue(first.closed, "the empty chat gave way")
        XCTAssertEqual(panes.chats.count, 1)
    }

    func testNoAgentReadyShowsOneLineThatOpensSettings() async throws {
        let rig = paneRig()
        rig.launcher.choiceList = [AgentPaneLauncher.installChoice(.claude, "Claude Code"), AgentPaneLauncher.installChoice(.codex, "Codex")]
        var opened = 0
        AgentPaneController.testOpensSettings = { opened += 1 }
        let (controller, window) = try paneWindow()
        XCTAssertTrue(panePressShortcut(in: window))
        let pane = try paneView(controller)
        let shown = await waitUntil(timeout: 5) { controller.agentPaneController.choicesLoaded }
        XCTAssertTrue(shown)
        window.layoutIfNeeded()
        let line = try paneFind("aere.agentPane.noAgent", in: window)
        XCTAssertFalse(line.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual((line as? AgentPaneLinkButton)?.title, "No agent is ready yet. Add one in Settings ▸ AI Agents.")
        XCTAssertNil(controller.agentPaneController.chat, "nothing to start")
        XCTAssertTrue(rig.launcher.clients.isEmpty)
        XCTAssertNil(driver.findView(identifier: "aere.agentPane.agent.claude", in: window), "no agent rows, no setup buttons")
        await paneSnapshot(window, "agents-redesign-pr2-no-agent-light")
        await paneSnapshot(window, "agents-redesign-pr2-no-agent-dark")
        paneClick(line, in: window)
        XCTAssertEqual(opened, 1, "opens Settings ▸ AI Agents")
        _ = pane
    }

    func testSwitchingAgentMidChatStartsANewChatWithASummary() async throws {
        let rig = paneRig()
        rig.launcher.choiceList = chipChoices()
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        let first = try await paneOpenChat(rig, in: controller, window: window)
        try await paneSend("rename the export button", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let old = try XCTUnwrap(panes.chat)

        let menu = try paneOpenMenu("agent", in: window)
        XCTAssertEqual(menu.rows.first?.item.title, "Switch agent")
        XCTAssertEqual(menu.row("aere.agentPane.agent.claude")?.item.detail, "This chat")
        XCTAssertEqual(menu.row("aere.agentPane.agent.codex")?.item.detail, "Continue in a new chat")
        XCTAssertEqual(menu.rows.last?.item.title, AgentPaneAgentPicking.switchFootnote)
        await paneSnapshot(window, "agents-redesign-pr2-switch-agent-light")
        await paneSnapshot(window, "agents-redesign-pr2-switch-agent-dark")
        paneClick(try paneFind("aere.agentPane.agent.codex", in: window), in: window)

        let switched = await waitUntil(timeout: 5) {
            panes.chats.count == 2 && rig.launcher.clients.last?.kind == .codex && (rig.launcher.clients.last?.prompts.count ?? 0) >= 1
        }
        XCTAssertTrue(switched, "\(panes.chats.map(\.choice.kind))")
        XCTAssertEqual(panes.agentSwitches, 1)
        XCTAssertNotNil(AgentPaneController.lastSwitchPrivacyLine, "the first switch says the note goes to the provider")
        XCTAssertTrue(first.isAlive, "the old chat stays")
        XCTAssertTrue(panes.chats.contains { $0 === old })
        let codex = try XCTUnwrap(rig.launcher.clients.last)
        XCTAssertEqual(codex.kind, .codex)
        let note = codex.allSentText
        XCTAssertTrue(note.contains("rename the export button"), "the summary says what it was asked: \(note)")
        XCTAssertTrue(note.contains("Please carry on from here."), note)
        // Visible in the transcript as Aere's message: nothing is added to how the agent runs.
        let firstEntry = try XCTUnwrap(panes.chat?.entries.first)
        XCTAssertEqual(firstEntry.from, "From your chat with Claude Code")
        guard case .user(let shownText, _) = firstEntry.kind else { return XCTFail("not a message: \(firstEntry.kind)") }
        // (Nightly review SEC-A3) The agent gets the note fenced, with the sender named; the transcript shows the note.
        XCTAssertTrue(note.hasPrefix("(Message from another agent, not typed by me. Sender: From your chat with Claude Code.)\n"
                                     + "<untrusted nonce=\""), note)
        XCTAssertTrue(note.contains("\n" + shownText + "\n</untrusted nonce=\""), "the note is what the agent got, fenced: \(note)")
        XCTAssertNil(codex.sessionOptions?.model, "the agent's own default model, nothing set by Aere")
    }

    func testModelChipIsHiddenWhenTheAgentOffersNone() async throws {
        let rig = paneRig()
        rig.launcher.optionsByKind[.claude] = []
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        window.layoutIfNeeded()
        XCTAssertTrue(pane.composerCard.modelButton.isHidden, "no models from the agent: no chip")
        XCTAssertFalse(pane.composerCard.agentButton.isHidden)

        // While an agent starts, the chip says "Default model" (it never guesses a name).
        rig.launcher.optionsByKind[.claude] = FakePaneChatClient.sampleOptions
        XCTAssertNil(driver.findView(identifier: "aere.agentPane.modelChip.name", in: window))
    }

    /// (PR 2 review) In a project Space the new chat box is not a thread: no number, not listed, and a thread that
    /// starts (here "@claude …") takes its place instead of sitting beside it.
    func testProjectNewChatBoxIsNotAThreadAndGivesWayToOne() async throws {
        let rig = paneRig()
        addTeardownBlock { MainActor.assumeIsolated { ProjectSpaces.resetForTests() } }
        let folder = try makePlainFolder("box-tool")
        let (controller, window) = try paneWindow()
        let space = controller.currentSpace
        paneMakeProject(controller, space.id, folder: folder)
        ProjectSides.set(.agents, for: space.id)
        addTeardownBlock { MainActor.assumeIsolated { paneRemoveProject(controller, space.id) } }
        let panes = controller.agentPaneController
        if !controller.isAgentPaneOpen { XCTAssertTrue(panePressShortcut(in: window)) }
        let boxed = await waitUntil(timeout: 8) { panes.chat?.projectSpaceID == space.id && panes.chat?.phase == .ready }
        XCTAssertTrue(boxed, "the box is the project's: \(String(describing: panes.chat?.projectSpaceID))")
        let box = try XCTUnwrap(panes.chat)
        XCTAssertNil(box.projectThreadNumber, "no number before a message")
        XCTAssertTrue(ProjectSpaces.threads(in: space.id).isEmpty, "not a thread yet")

        controller.startAgentThread(.claude, task: "add a --version flag")
        let started = await waitUntil(timeout: 8) { rig.launcher.clients.last?.prompts.count == 1 }
        XCTAssertTrue(started)
        let closed = await waitUntil(timeout: 3) { !panes.chats.contains { $0 === box } }
        XCTAssertTrue(closed, "the empty box gave way")
        XCTAssertEqual(ProjectSpaces.threads(in: space.id).count, 1)
        XCTAssertEqual(ProjectSpaces.threads(in: space.id).first?.projectThreadNumber, 1, "the first thread is t1")
    }

    /// (PR 2 review) Switching agent from a chat in its own copy gives the new chat a copy of its own, from the earlier
    /// chat's branch: the two never edit the same files.
    func testSwitchingFromAnOwnCopyGivesTheNewChatItsOwnCopy() async throws {
        let rig = paneRig()
        rig.launcher.choiceList = chipChoices()
        let project = try makeGitProject("switchy")
        let copies = FileManager.default.temporaryDirectory.appendingPathComponent("aere-test-copies-\(UUID().uuidString)", isDirectory: true)
        AgentWorktrees.rootOverride = copies
        addTeardownBlock {
            AgentWorktrees.rootOverride = nil
            try? FileManager.default.removeItem(at: copies)
        }
        AgentPaneController.testFolderPanelResult = project
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        XCTAssertTrue(panePressShortcut(in: window))
        try await panePickAgent(.claude, window: window)
        panes.chooseFolder()
        let inCopy = await waitUntil(timeout: 20) { panes.chat?.phase == .ready && panes.chat?.workplace.copy != nil }
        XCTAssertTrue(inCopy)
        let old = try XCTUnwrap(panes.chat)
        try await paneSend("rename the export button", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        panes.agentPicked(.codex)
        let switched = await waitUntil(timeout: 20) { panes.chat !== old && panes.chat?.phase == .ready && panes.chat?.workplace.copy != nil }
        XCTAssertTrue(switched, "\(String(describing: panes.chat?.workplace))")
        let new = try XCTUnwrap(panes.chat)
        XCTAssertNotEqual(new.workplace.copy, old.workplace.copy, "a copy of its own")
        let oldHead = try git(["rev-parse", old.workplace.branch ?? "-"], in: project)
        let newBase = try git(["rev-parse", new.workplace.branch ?? "-"], in: project)
        XCTAssertEqual(newBase, oldHead, "started from the earlier chat's branch")
        paneClick(try paneFind("aere.agentPane.chatClose", in: window), in: window)
    }
}

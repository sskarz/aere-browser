@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (2026-12-27) An agent is updated while chats with it are open: each goes on with the new version by itself, when nothing goes on in it.
/// Bug class: "Please restart agy", which nobody can do; and a restart that costs an answer, a setting or a message.
extension AgentPaneE2ETests {
    /// A chat that was talked in, with version 1 of Claude Code.
    private func openTalkedInChat(_ rig: PaneRig) async throws -> (BrowserWindowController, NSWindow, AgentPaneChat, FakePaneChatClient) {
        rig.launcher.claudeKeepsSessions()
        rig.launcher.optionsByKind[.claude] = FakePaneChatClient.sampleOptions
        rig.launcher.listsOptionsOnLoad = true
        try rig.launcher.install(.claude, "1")
        AgentPaneChat.newVersionWait = .milliseconds(50)
        let (controller, window) = try paneWindow()
        let client = try await paneOpenChat(rig, in: controller, window: window)
        try await paneSend("remember me", controller: controller, window: window)
        let answered = await waitUntil(timeout: 8) { controller.agentPaneController.chat?.phase == .ready && client.prompts.count == 1 }
        XCTAssertTrue(answered)
        return (controller, window, try XCTUnwrap(controller.agentPaneController.chat), client)
    }

    private func update(_ rig: PaneRig, to version: String) async throws {
        try rig.launcher.install(.claude, version)
        try await AgentNewVersions.arrived(.claude, name: "Claude Code")
    }

    /// It runs on another program than `old`, with its session.
    private func movedOn(_ chat: AgentPaneChat, from old: FakePaneChatClient, _ rig: PaneRig) async -> Bool {
        await waitUntil(timeout: 5) {
            old.closed && chat.phase == .ready && !chat.runsOlderVersion && chat.newVersionCount > 0
                && rig.launcher.liveClients.last?.loaded == [chat.agentSessionID ?? ""]
        }
    }

    func testAnOpenChatGoesOnWithTheNewVersion() async throws {
        let rig = paneRig()
        let (controller, window, chat, old) = try await openTalkedInChat(rig)
        chat.setOption("model", value: "opus")
        _ = await waitUntil(timeout: 3) { old.optionChanges.contains { $0.value == "opus" } && chat.changingOption == nil }
        chat.setOption("mode", value: "plan")
        _ = await waitUntil(timeout: 3) { old.optionChanges.contains { $0.value == "plan" } && chat.changingOption == nil }
        rig.launcher.replay[try XCTUnwrap(chat.agentSessionID)] = [(user: "remember me", agent: "You said: remember me.")]
        let pane = try paneView(controller)
        window.makeFirstResponder(pane.composer)
        driver.typeKeys("half a thought", in: window)

        // What the person sees of it: nothing.
        var shown: Set<String> = [pane.status]
        rig.launcher.holdsLoads = true
        try await update(rig, to: "2")
        _ = await waitUntil(timeout: 5) { shown.insert(pane.status); return chat.phase == .starting && old.closed }
        _ = await waitUntil(timeout: 0.2) { shown.insert(pane.status); return shown.count > 1 }
        rig.launcher.holdsLoads = false
        let moved = await movedOn(chat, from: old, rig)
        XCTAssertTrue(moved, "\(chat.phase)")
        shown.insert(pane.status)
        XCTAssertEqual(shown, ["ready"])
        XCTAssertEqual(rig.launcher.liveClients.count, 1, "one program for the chat, and the try closed")
        XCTAssertEqual(Set(rig.launcher.liveClients.last?.optionChanges.map(\.value) ?? []), ["opus", "plan"], "its model and mode came along")
        XCTAssertEqual(pane.composer.string, "half a thought")
        XCTAssertEqual(paneTranscriptText(controller).components(separatedBy: "U: remember me").count - 1, 1)

        driver.pressReturn(in: window)
        let answered = await waitUntil(timeout: 5) { self.paneTranscriptText(controller).contains("You said: half a thought") }
        XCTAssertTrue(answered)
        let movedTwice = await waitUntil(timeout: 0.3) { chat.newVersionCount > 1 }
        XCTAssertFalse(movedTwice, "once per version")
    }

    func testAChatAtWorkFinishesFirst() async throws {
        let rig = paneRig()
        let (controller, window, chat, old) = try await openTalkedInChat(rig)
        try await paneSend("[slow] work", controller: controller, window: window)
        _ = await waitUntil(timeout: 3) { chat.isRunning }
        try await update(rig, to: "2")
        let stopped = await waitUntil(timeout: 0.3) { !old.isAlive || !chat.isRunning }
        XCTAssertFalse(stopped)
        chat.agentUpdateNote = "Claude Code is up to date."
        XCTAssertEqual(AgentPaneController.updateNote(chat), "Claude Code is up to date. This chat moves to it when it's done.")
        old.endSlowTurn()
        let moved = await movedOn(chat, from: old, rig)
        XCTAssertTrue(moved)
        XCTAssertEqual(AgentPaneController.updateNote(chat), "Claude Code is up to date.")

        // A permission it waits for is answered to the program that asked.
        let second = try XCTUnwrap(rig.launcher.liveClients.last)
        try await paneSend("[ask] please", controller: controller, window: window)
        _ = await waitUntil(timeout: 3) { chat.pendingPermission != nil }
        try await update(rig, to: "3")
        let closedWhileAsking = await waitUntil(timeout: 0.3) { !second.isAlive }
        XCTAssertFalse(closedWhileAsking)
        // (A press right after the card came is ignored.)
        let card = try XCTUnwrap(paneView(controller).permissionCard)
        _ = await waitUntil(timeout: 2) { card.isGuardOver }
        paneClick(try paneFind("aere.agentPane.permission.allow_once", in: window), in: window)
        XCTAssertNil(chat.pendingPermission)
        let movedAgain = await movedOn(chat, from: second, rig)
        XCTAssertTrue(movedAgain)
        XCTAssertEqual(second.answers, [.selected(optionID: "allow")])
        XCTAssertTrue(paneTranscriptText(controller).contains("Answer: allow"))
        XCTAssertEqual(chat.newVersionCount, 2)
    }

    func testAnUpdateFromOutsideAereCountsToo() async throws {
        let rig = paneRig()
        let (controller, window, chat, old) = try await openTalkedInChat(rig)
        try rig.launcher.install(.claude, "2")  // (in Terminal)
        try await paneSend("next", controller: controller, window: window)
        let moved = await movedOn(chat, from: old, rig)
        XCTAssertTrue(moved)
        XCTAssertEqual(old.prompts.count, 2, "the message didn't wait for it")
    }

    func testAVersionThatDoesntStartIsLeftAlone() async throws {
        let rig = paneRig()
        let (controller, window, chat, old) = try await openTalkedInChat(rig)
        rig.launcher.startErrorsByKind[.claude] = .launchFailed("The agent stopped (exit 3).")
        do {
            try await update(rig, to: "broken")
            XCTFail("it says so")
        } catch {
            XCTAssertTrue(error.localizedDescription.hasPrefix("The new version doesn't start: "), error.localizedDescription)
        }
        let tries = rig.launcher.clients.count
        try await paneSend("still there?", controller: controller, window: window)
        let answered = await waitUntil(timeout: 5) { chat.phase == .ready && old.prompts.count == 2 }
        XCTAssertTrue(answered)
        let closed = await waitUntil(timeout: 0.3) { !old.isAlive || rig.launcher.clients.count != tries }
        XCTAssertFalse(closed, "the chat keeps the one that works, and the other was tried once")

        // The next one works.
        rig.launcher.startErrorsByKind[.claude] = nil
        try await update(rig, to: "3")
        let moved = await movedOn(chat, from: old, rig)
        XCTAssertTrue(moved)
    }

    func testAChatThatCantReopenRestsAndSaysSoOnlyWhenItIsWrittenTo() async throws {
        let rig = paneRig()
        let (controller, window, chat, old) = try await openTalkedInChat(rig)
        chat.setOption("model", value: "opus")
        _ = await waitUntil(timeout: 3) { old.optionChanges.contains { $0.value == "opus" } && chat.changingOption == nil }
        let mode = try XCTUnwrap(chat.permissionOption?.currentValue)  // (the one new chats start in)
        rig.launcher.loadsFailAfterReplay = true
        try await update(rig, to: "2")
        let resting = await waitUntil(timeout: 5) { old.closed && chat.phase == .resting && !chat.isTakingNewVersion && rig.launcher.liveClients.isEmpty }
        XCTAssertTrue(resting, "\(chat.phase)")
        XCTAssertFalse(paneTranscriptText(controller).contains("Couldn't pick this chat up"))
        XCTAssertEqual(chat.shownOptions.first { $0.id == "model" }?.currentValue, "opus")

        rig.launcher.loadsFailAfterReplay = false
        try await paneSend("again", controller: controller, window: window)
        let answered = await waitUntil(timeout: 5) { self.paneTranscriptText(controller).contains("You said: again") && chat.phase == .ready }
        XCTAssertTrue(answered)
        XCTAssertEqual(rig.launcher.liveClients.last?.optionChanges.map(\.value), ["opus", mode])
    }

    func testWhatIsSentOrPickedDuringTheMoveIsKept() async throws {
        let rig = paneRig()
        let (controller, window, chat, old) = try await openTalkedInChat(rig)
        let mode = try XCTUnwrap(chat.permissionOption?.currentValue)  // (the one new chats start in)
        XCTAssertEqual(old.optionChanges.map(\.value), [mode])
        rig.launcher.holdsLoads = true
        try await update(rig, to: "2")
        _ = await waitUntil(timeout: 5) { chat.phase == .starting && rig.launcher.liveClients.last?.loaded.isEmpty == false }
        chat.setOption("model", value: "haiku")
        XCTAssertEqual(chat.shownOptions.first { $0.id == "model" }?.currentValue, "haiku")
        window.makeFirstResponder(try paneView(controller).composer)
        driver.typeKeys("while it moves", in: window)
        driver.pressReturn(in: window)
        _ = await waitUntil(timeout: 3) { chat.hasMessageWaiting }
        XCTAssertTrue(chat.hasMessageWaiting)
        XCTAssertFalse(chat.isTakingNewVersion, "the message waits for it, so it shows")
        rig.launcher.holdsLoads = false
        let answered = await waitUntil(timeout: 5) { self.paneTranscriptText(controller).contains("You said: while it moves") && chat.phase == .ready }
        XCTAssertTrue(answered)
        let new = try XCTUnwrap(rig.launcher.liveClients.last)
        XCTAssertTrue(new !== old)
        XCTAssertEqual(new.prompts.count, 1)
        XCTAssertEqual(new.optionChanges.map(\.value), ["haiku", mode])
        XCTAssertEqual(paneTranscriptText(controller).components(separatedBy: "U: while it moves").count - 1, 1)
    }

    /// A freer mode than the person picked would be the worst of it.
    func testAModeTheNewVersionDoesntHaveBecomesAskFirst() async throws {
        let rig = paneRig()
        let (controller, _, chat, old) = try await openTalkedInChat(rig)
        chat.setOption("mode", value: "plan")
        _ = await waitUntil(timeout: 3) { old.optionChanges.contains { $0.value == "plan" } && chat.changingOption == nil }
        rig.launcher.optionsByKind[.claude] = FakePaneChatClient.sampleOptions.map { option in
            guard option.id == "mode" else { return option }
            var option = option
            option.choices.removeAll { $0.value == "plan" }
            option.currentValue = "acceptEdits"
            return option
        }
        try await update(rig, to: "2")
        let moved = await movedOn(chat, from: old, rig)
        XCTAssertTrue(moved)
        XCTAssertEqual(chat.permissionOption?.currentValue, "default")
        XCTAssertTrue(paneTranscriptText(controller).contains("Claude Code no longer has Plan. This chat is in Ask first now."), paneTranscriptText(controller))
    }

    func testWhatRunsInTheBackgroundEndsFirst() async throws {
        let rig = paneRig()
        let (_, _, chat, old) = try await openTalkedInChat(rig)
        AgentPaneChat.backgroundSettle = .milliseconds(600)
        defer { AgentPaneChat.backgroundSettle = .seconds(8) }
        old.emitForTests(.background(tasks: 1, inTurn: false))
        _ = await waitUntil(timeout: 3) { chat.backgroundTasks == 1 }
        try await update(rig, to: "2")
        let closedAtWork = await waitUntil(timeout: 0.3) { !old.isAlive }
        XCTAssertFalse(closedAtWork)
        old.emitForTests(.background(tasks: 0, inTurn: false))
        let closedAtOnce = await waitUntil(timeout: 0.3) { !old.isAlive }
        XCTAssertFalse(closedAtOnce, "it may have a word to say about it")
        let moved = await movedOn(chat, from: old, rig)
        XCTAssertTrue(moved)
    }

    func testOtherChatsRestAndTheNewChatBoxStartsAgain() async throws {
        let rig = paneRig()
        let (controller, window, first, firstClient) = try await openTalkedInChat(rig)
        let panes = controller.agentPaneController
        paneClick(try paneFind("aere.agentPane.newChat", in: window), in: window)
        _ = await waitUntil(timeout: 5) { panes.chat?.isNewChat == true && panes.chat?.phase == .ready }
        let box = try XCTUnwrap(panes.chat), boxClient = try XCTUnwrap(rig.launcher.clients.last)
        XCTAssertFalse(box === first)
        try await update(rig, to: "2")
        let done = await waitUntil(timeout: 5) {
            firstClient.closed && boxClient.closed && first.phase == .resting && panes.chat !== box && panes.chat?.phase == .ready
        }
        XCTAssertTrue(done, "\(first.phase)")
        XCTAssertEqual(rig.launcher.liveClients.count, 1, "no program for a chat nobody looks at")
        XCTAssertEqual(panes.chat?.isNewChat, true)

        // Its next message starts it on the new version.
        paneShowChat(controller, first)
        try await paneSend("back", controller: controller, window: window)
        let answered = await waitUntil(timeout: 5) { self.paneTranscriptText(controller).contains("You said: back") && first.phase == .ready }
        XCTAssertTrue(answered)
        XCTAssertFalse(first.runsOlderVersion)
    }
}

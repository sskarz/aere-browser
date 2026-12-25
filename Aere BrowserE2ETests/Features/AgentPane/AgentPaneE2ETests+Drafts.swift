@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (2026-12-22, Sanskar: "i go to my tabs section in the browser and come back, all the text i had there in the chatbox
/// unsent is gone") What is typed and not sent stays with the chat it was typed for (`AgentPaneDrafts`).
extension AgentPaneE2ETests {
    /// The current Space on its Agents side with no project open, put back when the test ends.
    private func agentsSide(_ controller: BrowserWindowController) {
        let space = controller.currentSpace.id
        addTeardownBlock {
            MainActor.assumeIsolated {
                if controller.projectSide == .agents { controller.setProjectSide(.tabs) }
                ProjectSides.set(.tabs, for: space)
            }
        }
        AereProjects.setOpenProject(nil, in: space)
        controller.setProjectSide(.agents)
    }

    private func talkedInChat(_ text: String, _ controller: BrowserWindowController, _ window: NSWindow,
                              kind: AgentPaneAgentKind = .claude) async throws -> AgentPaneChat {
        let panes = controller.agentPaneController
        try await panePickAgent(kind, window: window)
        _ = await waitUntil(timeout: 5) { panes.chat?.phase == .ready }
        try await paneSend(text, controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        return try XCTUnwrap(panes.chat)
    }

    private func write(_ text: String, _ controller: BrowserWindowController, _ window: NSWindow) throws {
        window.makeFirstResponder(try paneView(controller).composer)
        driver.typeKeys(text, in: window)
    }

    private func box(_ controller: BrowserWindowController) -> String? { controller.agentPaneController.view?.composer.string }

    private func flip(_ window: NSWindow) {
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "j", modifierFlags: .command, keyCode: 38, in: window), "⌘J")
    }

    /// The report: an Antigravity chat, half a message, the Tabs side and back. The same for a chat of another agent.
    func testUnsentWordsAreThereAfterTheTabsSideAndBack() async throws {
        _ = paneRig()
        let (controller, window) = try paneWindow()
        agentsSide(controller)
        let panes = controller.agentPaneController
        _ = await waitUntil(timeout: 5) { panes.choicesLoaded }
        for kind in panes.readyChoices.map(\.kind) {
            if panes.chat?.isNewChat != true { panes.openForNewChat(animated: false) }
            let chat = try await talkedInChat("Hello", controller, window, kind: kind)
            try write("1. fix the header", controller, window)
            flip(window)
            XCTAssertEqual(controller.projectSide, .tabs)
            XCTAssertNil(panes.view, "the box went")
            flip(window)
            XCTAssertTrue(panes.chat === chat, kind.rawValue)
            XCTAssertEqual(box(controller), "1. fix the header", kind.rawValue)
            // Written on from the end, and sent once.
            try await paneSend(" now", controller: controller, window: window)
            _ = await paneWaitTurn(controller)
            XCTAssertTrue(paneTranscriptText(controller).contains("U: 1. fix the header now"), paneTranscriptText(controller))
            flip(window)
            flip(window)
            XCTAssertEqual(box(controller), "", "what was sent doesn't come back")
        }
    }

    /// The new chat box ends when the pane goes; the next one has its words and files.
    func testTheNewChatBoxKeepsItsWordsAndFiles() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let panes = controller.agentPaneController
        let first = try XCTUnwrap(panes.chat)
        try first.attachments.add(data: Data("notes".utf8), name: "notes.txt", mimeType: "text/plain")
        try write("Plan the trip", controller, window)
        paneClick(try paneFind("aere.agentPane.close", in: window), in: window)
        _ = await waitUntil(timeout: 3) { first.phase == .closed && !controller.isAgentPaneOpen }
        XCTAssertEqual(first.phase, .closed)

        XCTAssertTrue(panePressShortcut(in: window))
        XCTAssertEqual(box(controller), "Plan the trip", "at once, before its chat has started")
        _ = await waitUntil(timeout: 5) { panes.chat?.phase == .ready }
        let second = try XCTUnwrap(panes.chat)
        XCTAssertFalse(second === first)
        XCTAssertEqual(box(controller), "Plan the trip")
        XCTAssertEqual(second.attachments.pending.map(\.name), ["notes.txt"])
        XCTAssertEqual(try paneView(controller).composerCard.fileChips.count, 1)
    }

    /// (2026-12-25) The folder picked for what is written comes back with it, and only with it.
    func testTheFolderPickedForUnsentWordsComesBackWithThem() async throws {
        let rig = paneRig()
        let folder = try makePlainFolder("Trip Folder")
        AgentPaneController.testFolderPanelResult = folder
        addTeardownBlock { MainActor.assumeIsolated { AgentPaneController.testFolderPanelResult = nil } }
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let panes = controller.agentPaneController
        func worksInFolder() -> Bool {
            panes.chat?.phase == .ready && panes.chat?.workplace.folder?.standardizedFileURL == folder.standardizedFileURL
        }
        func hideAndShow() async throws {
            paneClick(try paneFind("aere.agentPane.close", in: window), in: window)
            _ = await waitUntil(timeout: 3) { !controller.isAgentPaneOpen }
            XCTAssertTrue(panePressShortcut(in: window))
        }
        panes.chooseFolder()
        _ = await waitUntil(timeout: 5) { worksInFolder() }
        try write("Plan the trip", controller, window)
        try await hideAndShow()
        let isBack = await waitUntil(timeout: 5) { worksInFolder() }
        XCTAssertTrue(isBack, "\(String(describing: panes.chat?.workplace))")
        XCTAssertEqual(box(controller), "Plan the trip")
        XCTAssertEqual(try paneView(controller).workplaceButton.title, "Trip Folder")

        // Nothing written any more: the next new chat has no folder.
        try paneView(controller).composer.string = ""
        try paneView(controller).composerDidChange()
        try await hideAndShow()
        _ = await waitUntil(timeout: 5) { panes.chat?.phase == .ready }
        XCTAssertNil(panes.chat?.workplace.folder)
        XCTAssertEqual(try paneView(controller).workplaceButton.title, "Add folder")
    }

    /// (2026-12-22, seen while testing PR 242) Beside a page, a chat that was talked in: the pane hidden and shown again, with
    /// its × and with the shortcut.
    func testHidingAndShowingThePaneKeepsUnsentWords() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let panes = controller.agentPaneController
        try await paneSend("Hello", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let chat = try XCTUnwrap(panes.chat)
        try write("half a message", controller, window)
        paneClick(try paneFind("aere.agentPane.close", in: window), in: window)
        _ = await waitUntil(timeout: 3) { !controller.isAgentPaneOpen }
        XCTAssertNil(panes.view, "the box went")
        XCTAssertTrue(panePressShortcut(in: window))
        XCTAssertTrue(panes.chat === chat)
        XCTAssertEqual(box(controller), "half a message", "after the ×")
        XCTAssertTrue(panePressShortcut(in: window))
        _ = await waitUntil(timeout: 3) { !controller.isAgentPaneOpen }
        XCTAssertTrue(panePressShortcut(in: window))
        XCTAssertTrue(panes.chat === chat)
        XCTAssertEqual(box(controller), "half a message", "after the shortcut")
    }

    /// (2026-12-25, play-test) Words in a new chat, the pane closed with ×: it opened on the chat used before, and the words
    /// seemed gone. With nothing written that chat is still what comes back.
    func testTheNewChatWithUnsentWordsIsWhatThePaneOpensOn() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let panes = controller.agentPaneController
        try await paneSend("Hello", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let talkedIn = try XCTUnwrap(panes.chat)
        func newChat() async throws {
            paneClick(try paneFind("aere.agentPane.newChat", in: window), in: window)
            _ = await waitUntil(timeout: 5) { panes.chat !== talkedIn && panes.chat?.phase == .ready }
        }
        func closeAndOpen() async throws {
            paneClick(try paneFind("aere.agentPane.close", in: window), in: window)
            _ = await waitUntil(timeout: 3) { !controller.isAgentPaneOpen }
            XCTAssertTrue(panePressShortcut(in: window))
        }
        try await newChat()
        try write("Plan the trip", controller, window)
        try await closeAndOpen()
        XCTAssertEqual(box(controller), "Plan the trip")
        _ = await waitUntil(timeout: 5) { panes.chat?.phase == .ready }
        XCTAssertFalse(panes.chat === talkedIn)
        XCTAssertEqual(panes.chat?.isNewChat, true)
        XCTAssertTrue(panes.chats.contains { $0 === talkedIn }, "it goes on")
        XCTAssertEqual(box(controller), "Plan the trip")

        try paneView(controller).composer.string = ""
        try paneView(controller).composerDidChange()
        try await closeAndOpen()
        XCTAssertTrue(panes.chat === talkedIn)

        // One added since (the phone opened it to read) isn't the chat used last.
        try await newChat()
        rig.launcher.replay["read-elsewhere"] = [(user: "a question", agent: "An answer")]
        let choice = try XCTUnwrap(panes.chat?.choice)
        let read = panes.startChat(choice, resume: AgentPaneResume(id: "read-elsewhere", cwd: nil, title: "Read elsewhere"), shows: false)
        try XCTUnwrap(read).isOnlyRead = true
        XCTAssertTrue(panes.chats.last === read)
        try await closeAndOpen()
        XCTAssertTrue(panes.chat === talkedIn)
    }

    /// Words typed for one chat never show in another's box, by ⌘Z either.
    func testEachChatHasItsOwnUnsentWords() async throws {
        _ = paneRig()
        let (controller, window) = try paneWindow()
        agentsSide(controller)
        let first = try await talkedInChat("One", controller, window)
        try write("for the first", controller, window)
        paneClick(try paneFind("aere.agentPane.newChat", in: window), in: window)
        XCTAssertEqual(box(controller), "", "a new chat starts empty")
        let second = try await talkedInChat("Two", controller, window)
        try write("for the second", controller, window)
        paneShowChat(controller, first)
        XCTAssertEqual(box(controller), "for the first")
        window.makeFirstResponder(try paneView(controller).composer)
        XCTAssertFalse(try paneView(controller).composer.undoManager?.canUndo ?? true, "nothing of the second chat's to undo here")
        try write("!", controller, window)
        XCTAssertTrue(try paneView(controller).composer.undoManager?.canUndo ?? false)
        paneShowChat(controller, second)
        XCTAssertEqual(box(controller), "for the second")
        paneShowChat(controller, first)
        XCTAssertEqual(box(controller), "for the first!")
        XCTAssertFalse(second.entries.contains { if case .user(let text, _) = $0.kind { text.contains("first") } else { false } })
    }

    /// ⌘W and ⇧⌘T: a chat closed by mistake comes back with what was typed in it.
    func testAReopenedChatHasItsUnsentWords() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = []
        let (controller, window) = try paneWindow()
        agentsSide(controller)
        let panes = controller.agentPaneController
        let chat = try await talkedInChat("Plan my trip", controller, window)
        let session = try XCTUnwrap(chat.agentSessionID)
        try write("and the hotel", controller, window)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "w", modifierFlags: .command, keyCode: 13, in: window))
        _ = await waitUntil(timeout: 5) { chat.phase == .closed && panes.chat?.isNewChat == true }
        XCTAssertEqual(box(controller), "", "not in the new chat's box")
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "T", modifierFlags: [.command, .shift], in: window))
        _ = await waitUntil(timeout: 5) { panes.chat?.agentSessionID == session && panes.chat?.phase == .ready }
        XCTAssertEqual(box(controller), "and the hotel")
    }

    /// A project's page: the coordinator's words come back with it, and a plain chat never gets them.
    func testTheCoordinatorKeepsItsUnsentWords() async throws {
        _ = paneRig()
        let (controller, window) = try paneWindow()
        let space = controller.currentSpace
        addTeardownBlock { MainActor.assumeIsolated { ProjectSpaces.resetForTests() } }
        paneMakeProject(controller, space.id, folder: try makePlainFolder("drafts-site"))
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan the site")
        let panes = controller.agentPaneController
        XCTAssertTrue(panes.chat === coordinator)
        try write("and the footer", controller, window)
        flip(window)
        flip(window)
        _ = await waitUntil(timeout: 5) { panes.chat === coordinator }
        XCTAssertEqual(box(controller), "and the footer")
        controller.openProjectPage(nil)
        _ = await waitUntil(timeout: 5) { panes.chat?.isNewChat == true && panes.chat?.projectSpaceID == nil }
        XCTAssertEqual(box(controller), "", "a plain chat's box is its own")
        controller.openProjectPage(space.id)
        _ = await waitUntil(timeout: 5) { panes.chat === coordinator }
        XCTAssertEqual(box(controller), "and the footer")
    }

    /// (Review) A box emptied by hand, then another chat with an empty box: ⌘Z there brings nothing of the first chat's.
    func testUndoNeverCrossesTwoEmptyBoxes() async throws {
        _ = paneRig()
        let (controller, window) = try paneWindow()
        agentsSide(controller)
        let first = try await talkedInChat("One", controller, window)
        paneClick(try paneFind("aere.agentPane.newChat", in: window), in: window)
        let second = try await talkedInChat("Two", controller, window)
        try write("private words", controller, window)
        let composer = try paneView(controller).composer
        composer.selectAll(nil)
        composer.deleteBackward(nil)
        XCTAssertEqual(box(controller), "")
        XCTAssertTrue(composer.undoManager?.canUndo ?? false)
        paneShowChat(controller, first)
        XCTAssertFalse(composer.undoManager?.canUndo ?? true)
        window.makeFirstResponder(composer)
        composer.undo(nil)
        XCTAssertEqual(box(controller), "")
        paneShowChat(controller, second)
        XCTAssertEqual(box(controller), "")
    }

    /// (Review) The first message waits for the agent to start: the chat is no empty box any more. Another chat and back
    /// loses neither the message nor what was typed after it.
    func testAChatWhoseFirstMessageWaitsIsKept() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        agentsSide(controller)
        let panes = controller.agentPaneController
        let first = try await talkedInChat("One", controller, window)
        rig.launcher.holdsStart = true
        let before = rig.launcher.clients.count
        paneClick(try paneFind("aere.agentPane.newChat", in: window), in: window)
        _ = await waitUntil(timeout: 5) { panes.chat?.isNewChat == true && rig.launcher.clients.count > before }
        let starting = try XCTUnwrap(panes.chat)
        // (Not `paneSend`: that waits until the agent has the message, and this one waits for the agent to start.)
        window.makeFirstResponder(try paneView(controller).composer)
        driver.typeKeys("Look at the README", in: window)
        driver.pressReturn(in: window)
        _ = await waitUntil(timeout: 5) { starting.personQueue.count == 1 }
        XCTAssertEqual(starting.personQueue.count, 1)
        XCTAssertFalse(starting.isNewChat)
        XCTAssertFalse(starting.isDisposableWhenEmpty)
        try write("and the licence", controller, window)
        paneShowChat(controller, first)
        XCTAssertEqual(box(controller), "")
        XCTAssertTrue(panes.chats.contains { $0 === starting }, "still there")
        paneShowChat(controller, starting)
        XCTAssertEqual(box(controller), "and the licence")
        rig.launcher.holdsStart = false
        rig.launcher.clients.last?.releaseStart()
        _ = await waitUntil(timeout: 5) { self.paneTranscriptText(controller).contains("U: Look at the README") }
        XCTAssertTrue(paneTranscriptText(controller).contains("U: Look at the README"), paneTranscriptText(controller))
        XCTAssertEqual(box(controller), "and the licence")
    }

    /// (Review) The new chat box left open behind another chat: its files wait with its words, and join what waits already.
    func testTheNewChatBoxKeepsItsFilesBehindAnotherChat() async throws {
        _ = paneRig()
        let (controller, window) = try paneWindow()
        agentsSide(controller)
        let panes = controller.agentPaneController
        let talked = try await talkedInChat("One", controller, window)
        for name in ["first.txt", "second.txt"] {
            paneClick(try paneFind("aere.agentPane.newChat", in: window), in: window)
            _ = await waitUntil(timeout: 5) { panes.chat?.isNewChat == true && panes.chat?.phase == .ready }
            let fresh = try XCTUnwrap(panes.chat)
            try fresh.attachments.add(data: Data("notes".utf8), name: name, mimeType: "text/plain")
            if name == "first.txt" { try write("Plan the trip", controller, window) }
            paneShowChat(controller, talked)
            XCTAssertEqual(box(controller), "")
            XCTAssertTrue(talked.attachments.pending.isEmpty, "never another chat's")
        }
        paneClick(try paneFind("aere.agentPane.newChat", in: window), in: window)
        _ = await waitUntil(timeout: 5) { panes.chat?.isNewChat == true && panes.chat?.phase == .ready }
        XCTAssertEqual(box(controller), "Plan the trip")
        XCTAssertEqual(panes.chat?.attachments.pending.map(\.name), ["first.txt", "second.txt"])
        XCTAssertEqual(try paneView(controller).composerCard.fileChips.count, 2)
    }
}

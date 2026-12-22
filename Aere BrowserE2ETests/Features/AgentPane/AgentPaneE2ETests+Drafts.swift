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
}

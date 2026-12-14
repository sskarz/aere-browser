@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Nightly review, 2026-12-14) Fixes from the review of the agent chip (PR #93):
///   A2: a signed-out agent used last isn't started (and failing) again on New Chat.
///   A3: files added to the new chat box survive a restart in a project Space, and never reach another chat.
///   A4: those files move to the new box without being read again (same thumbnails).
extension AgentPaneE2ETests {
    private func nightlyChoices() -> [AgentPaneAgentChoice] {
        [
            AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: []),
            AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil, models: []),
        ]
    }

    /// A small PNG (an image, so the box makes a thumbnail).
    private func nightlyPNG() throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    private func carriedFolders() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: AgentPaneAttachmentStore.rootFolder.path)) ?? []
        return names.filter { $0.hasPrefix("Carried ") }
    }

    /// A2: Codex (used last) is signed out. New Chat starts the next ready agent; Codex isn't started again.
    func testSignedOutLastAgentIsNotStartedAgainOnNewChat() async throws {
        let rig = paneRig()
        rig.launcher.choiceList = nightlyChoices()
        rig.launcher.signedOut = [.codex]
        AgentPaneLastAgent.save(.codex)
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        XCTAssertTrue(panePressShortcut(in: window))
        _ = try paneView(controller)
        let failed = await waitUntil(timeout: 5) {
            if case .failed = panes.chat?.phase { return panes.chat?.choice.kind == .codex }
            return false
        }
        XCTAssertTrue(failed, "\(String(describing: panes.chat?.phase))")
        XCTAssertTrue(AgentPaneSignInMemory.load().contains(.codex))

        paneClick(try paneFind("aere.agentPane.newChat", in: window), in: window)
        let next = await waitUntil(timeout: 5) { panes.chat?.choice.kind == .claude && panes.chat?.phase == .ready }
        XCTAssertTrue(next, "\(String(describing: panes.chat?.choice.kind))")
        XCTAssertEqual(rig.launcher.clients.map(\.kind), [.codex, .claude], "Codex wasn't started again")
        XCTAssertTrue(AgentPaneSignInMemory.load().contains(.codex), "still left out until Settings ▸ AI Agents opens")
        XCTAssertTrue(AgentPaneSignInMemory.signedOutInSettings.contains(.codex), "Settings offers its sign-in")
    }

    /// A3 + A4: in a project Space, picking another agent in the box keeps its files (moved, same thumbnails). Files of a
    /// box whose restart never happens are thrown away, never attached to the next chat.
    func testBoxFilesFollowARestartInAProjectAndNeverReachAnotherChat() async throws {
        let rig = paneRig()
        rig.launcher.choiceList = nightlyChoices()
        AgentPaneLastAgent.save(.claude)
        addTeardownBlock { MainActor.assumeIsolated { ProjectSpaces.resetForTests() } }
        let folder = try makePlainFolder("nightly-files")
        let (controller, window) = try paneWindow()
        let projectSpace = controller.currentSpace
        paneMakeProject(controller, projectSpace.id, folder: folder)
        let panes = controller.agentPaneController
        panes.threadBoxRequested = true  // (PR 4) the page is the coordinator; + asks for a thread
        XCTAssertTrue(panePressShortcut(in: window))
        _ = try paneView(controller)
        let started = await waitUntil(timeout: 5) { panes.chat?.isNewChat == true && panes.chat?.phase == .ready }
        XCTAssertTrue(started)
        let box = try XCTUnwrap(panes.chat)
        XCTAssertEqual(box.projectSpaceID, projectSpace.id)
        let png = try nightlyPNG()
        try box.attachments.add(data: png, name: "shot.png", mimeType: "image/png")
        try box.attachments.add(data: Data("notes".utf8), name: "notes.txt", mimeType: "text/plain")
        let thumbnail = try XCTUnwrap(box.attachments.pending.first?.thumbnail)

        // Another agent from the chip: the box starts again (through the project's async path) with the same files.
        let codex = try XCTUnwrap(nightlyChoices().last)
        panes.restartNewChat(with: codex)
        let restarted = await waitUntil(timeout: 5) { panes.chat?.choice.kind == .codex && panes.chat?.isNewChat == true }
        XCTAssertTrue(restarted)
        let again = try XCTUnwrap(panes.chat)
        XCTAssertFalse(again === box)
        XCTAssertEqual(again.attachments.pending.map(\.name), ["shot.png", "notes.txt"], "the files came along")
        XCTAssertTrue(again.attachments.pending.first?.thumbnail === thumbnail, "moved, not read and drawn again")
        for file in again.attachments.pending {
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.fileURL.path), file.fileURL.path)
        }
        XCTAssertEqual(carriedFolders(), [], "nothing left in a holding folder")

        // A restart whose box never starts (the pane closes first): the files go with it.
        panes.restartNewChat(with: try XCTUnwrap(nightlyChoices().first))
        panes.close(animated: false)
        XCTAssertEqual(carriedFolders(), [], "thrown away")

        // An ordinary Space: its new box starts with nothing from the project's box.
        let plain = try controller.workspace.createSpace(name: "Plain", theme: .blue)
        addTeardownBlock {
            MainActor.assumeIsolated {
                controller.switchToSpace(projectSpace.id)
                try? controller.workspace.deleteSpace(plain.id)
            }
        }
        controller.switchToSpace(plain.id)
        XCTAssertTrue(panePressShortcut(in: window))
        let fresh = await waitUntil(timeout: 5) { panes.chat?.isNewChat == true && panes.chat?.projectSpaceID == nil }
        XCTAssertTrue(fresh)
        XCTAssertEqual(panes.chat?.attachments.pending.count, 0, "no files from another chat")
    }
}

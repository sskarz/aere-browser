@testable import Aere_Browser
import AppKit
import XCTest

/// (Agent experience PR C) The artifact viewer beside a project's chat (mockup 13): its place and widths, the panel folding
/// behind it and coming back over it, Esc, Open in tab and a narrow window. Its own tab: ArtifactViewerE2ETests.
extension AgentPaneE2ETests {
    func testArtifactOpensBesideTheChatAndThePanelFoldsBehind() async throws {
        _ = paneRig()
        addTeardownBlock { MainActor.assumeIsolated { ProjectSpaces.resetForTests() } }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("aere-skill-home-\(UUID().uuidString)", isDirectory: true)
        ProjectSkill.homeOverride = home
        addTeardownBlock {
            ProjectSkill.homeOverride = nil
            try? FileManager.default.removeItem(at: home)
        }
        let (controller, window) = try paneWindow()
        let space = controller.currentSpace
        let project = paneMakeProject(controller, space.id, folders: [], name: "Aere Site")
        ProjectSides.set(.agents, for: space.id)
        var frame = window.frame
        frame.size.width = 1_440
        window.setFrame(frame, display: true)
        _ = try await paneCoordinator(controller, space.id)
        let loaded = await waitUntil { AereArtifacts.isLoaded }
        XCTAssertTrue(loaded)
        let maker = ArtifactMaker(profileID: space.profileID, projectID: project.id, chatKey: UUID(), label: "t1", agent: "codex")
        let artifact = try await AereArtifacts.create(title: "Pricing page", kind: .page, summary: "",
                                                      payload: ArtifactFiles.payload(content: "<h1>One</h1>", kind: .page), by: maker)
        let desk = controller.projectDesk
        desk.panelShown = true
        controller.refreshProjectDesk()
        XCTAssertTrue(desk.panelVisible)

        controller.openArtifact(artifact.id)
        window.layoutIfNeeded()
        let viewer = try XCTUnwrap(controller.artifactViewer)
        XCTAssertEqual(viewer.frame.width, (desk.bounds.width * 0.55).rounded(), accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(desk.chatView).frame.width, desk.bounds.width - viewer.frame.width, accuracy: 1)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(desk.chatView).frame.width, 420)
        XCTAssertEqual(viewer.topBarHeight, desk.header.frame.height, "one band across the chat and the viewer")
        XCTAssertFalse(desk.panelVisible, "the panel folds behind")
        XCTAssertTrue(desk.panelShown, "the window's own setting stays")
        for id in ["aere.artifact.title", "aere.artifact.versions", "aere.artifact.openInTab", "aere.artifact.share",
                   "aere.artifact.more", "aere.artifact.close"] {
            XCTAssertEqual(driver.findView(identifier: id, in: window)?.isHiddenOrHasHiddenAncestor, false, id)
        }

        // The panel button brings it back over the viewer.
        XCTAssertTrue(controller.perform(.toggleProjectPanel))
        window.layoutIfNeeded()
        XCTAssertTrue(desk.panelVisible)
        XCTAssertTrue(desk.threadsPanel.isOverlay)
        XCTAssertTrue(controller.perform(.toggleProjectPanel))
        XCTAssertFalse(desk.panelVisible)

        // Esc: the rename field, then the viewer; the panel is back.
        viewer.beginRename()
        XCTAssertTrue(controller.projectPageEscape())
        XCTAssertFalse(viewer.isRenaming)
        XCTAssertNotNil(controller.artifactViewer)
        XCTAssertTrue(controller.projectPageEscape())
        XCTAssertNil(controller.artifactViewer)
        XCTAssertTrue(desk.panelVisible)

        // Under 760 pt it covers the chat, with "← Chat".
        controller.openArtifact(artifact.id)
        desk.windowWidthOverride = 740
        desk.needsLayout = true
        window.layoutIfNeeded()
        let narrow = try XCTUnwrap(controller.artifactViewer)
        narrow.layoutSubtreeIfNeeded()
        XCTAssertEqual(narrow.frame.width, desk.bounds.width)
        XCTAssertFalse(narrow.backButton.isHidden)
        XCTAssertTrue(narrow.closeButton.isHidden)
        narrow.backButton.onPress?()
        XCTAssertNil(controller.artifactViewer)
        desk.windowWidthOverride = nil

        // Open in tab: the Tabs side, and the viewer closes.
        controller.openArtifact(artifact.id)
        controller.artifactViewer?.openInTabButton.performClick(nil)
        let tab = try XCTUnwrap(controller.selectedTab as? ArtifactTab)
        XCTAssertEqual(tab.state.title, "Pricing page · Aere Site")
        XCTAssertEqual(tab.viewer?.titleLabel.stringValue, "aere://artifact/aere-site/a1")
        XCTAssertNil(desk.viewer)
    }
}

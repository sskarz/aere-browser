@testable import Aere_Browser
import AppKit
import XCTest

/// (2026-12-17, "no pop-in when switching Spaces") A project Space on its Agents side shows the project's page. The slide
/// back to it brings in a picture of that page, and the landing frame shows the page itself: never the Space's own
/// selected web page for a turn first.
extension AgentPaneE2ETests {
    func testSlidingBackToAProjectPageShowsItWithNothingPoppingIn() async throws {
        _ = paneRig()
        let (controller, window) = try paneWindow()
        let original = controller.currentSpace.id
        let before = Set(controller.workspace.spaces.map(\.id))
        SwipeHooks.apply(.slideWarming)
        addTeardownBlock {
            MainActor.assumeIsolated {
                controller.spaceSlide.finishNow()
                SwipeHooks.resetAll()
                ProjectSpaces.resetForTests()
                paneRemoveProject(controller, original)
                controller.switchToSpace(original)
                for space in controller.workspace.spaces where !before.contains(space.id) {
                    try? controller.workspace.deleteSpace(space.id)
                }
            }
        }
        let space = controller.currentSpace
        // The Space's own selected tab: what used to show for a turn before the project's page came up.
        _ = try await openTabAndWait(fixtureURL("/pane/page"))
        paneMakeProject(controller, space.id, folder: try makePlainFolder("slide-site"))
        controller.setProjectSide(.agents)
        _ = try await paneCoordinator(controller, space.id)
        window.layoutIfNeeded()
        XCTAssertTrue(controller.showsProjectDesk, "the project's page shows")
        let plain = try controller.workspace.createSpace(name: controller.workspace.uniqueSpaceName("Plain slide"), theme: .blue,
                                                         profileID: space.profileID)

        // Leaving keeps a picture of the page.
        controller.switchToSpace(plain.id, animated: true)
        controller.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(controller.currentSpaceID, plain.id)
        XCTAssertNotNil(controller.projectPageSnapshots[space.id], "a picture of the page was kept when it was left")
        let snapshotMs = controller.lastProjectPageSnapshotSeconds * 1000

        // The slide back brings the picture in; the landing frame shows the page itself.
        let c = controller.rootView.container
        let content = try XCTUnwrap(window.contentView)
        let root = controller.rootView
        controller.switchToSpace(space.id, animated: true)
        let pictureCameIn = c.spacePreviewBorrowed is NSImageView
        controller.spaceSlide.advance(toFraction: 0.5)
        controller.spaceSlide.advance(toFraction: 0.99995)
        let cardRect = c.convert(c.cardRect.insetBy(dx: 10, dy: 10), to: content)
        let sidebarRect = root.sidebar.convert(root.sidebar.bounds, to: content)
        let held = try await composedWindow(window)
        controller.spaceSlide.advance(toFraction: 1)
        let deskInLandingFrame = controller.showsProjectDesk
        let landed = try await composedWindow(window)
        let cardPixels = changedSamples(held, landed, in: cardRect, of: content)
        let sidebarPoints = changedPoints(held, landed, in: sidebarRect, of: content)
        let sidebarPixels = sidebarPoints.count
        if !sidebarPoints.isEmpty {
            print("SPACE-POPIN-WHERE case=project-page sidebar=\(describeViews(at: sidebarPoints, in: content)) "
                  + "points=\(sidebarPoints.map { "\(Int($0.x)),\(Int($0.y))" }.joined(separator: " "))")
        }
        try await Task.sleep(for: .milliseconds(400))
        let settled = try await composedWindow(window)
        let settledCardPixels = changedSamples(held, settled, in: cardRect, of: content)
        print("SPACE-POPIN-METRIC case=project-page snapshotMs=\(String(format: "%.2f", snapshotMs)) picture=\(pictureCameIn) "
              + "deskInLandingFrame=\(deskInLandingFrame) sidebarPixels=\(sidebarPixels) cardPixels=\(cardPixels) "
              + "settledCardPixels=\(settledCardPixels)")
        await paneSnapshot(window, "project-page-slide-landed")
        XCTAssertEqual(controller.currentSpaceID, space.id)
        XCTAssertTrue(pictureCameIn, "the picture of the page comes in with the slide")
        XCTAssertTrue(deskInLandingFrame, "the page itself is on in the landing frame")
        XCTAssertNil(c.spacePreviewBorrowed, "the picture went at landing")
        // A caret or a status dot may differ; a page that pops in changes most of the card.
        XCTAssertLessThanOrEqual(cardPixels, 12, "the card doesn't change at landing")
        XCTAssertLessThanOrEqual(settledCardPixels, 12, "nor after")
        XCTAssertLessThanOrEqual(sidebarPixels, 12, "the sidebar doesn't change at landing")
    }
}

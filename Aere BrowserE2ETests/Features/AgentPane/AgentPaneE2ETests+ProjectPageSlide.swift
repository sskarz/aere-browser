@testable import Aere_Browser
import AppKit
import XCTest

/// (2026-12-17, "no pop-in when switching Spaces") A project Space on its Agents side shows the project's page. The slide
/// back to it brings in a picture of that page, and the landing frame shows the page itself: never the Space's own
/// selected web page for a turn first.
extension AgentPaneE2ETests {
    /// The current Space on its Agents side with a project's page in front (and a web tab of its own behind it), and an empty
    /// Space beside it.
    private func projectPageAndPlainSpace() async throws
        -> (controller: BrowserWindowController, window: NSWindow, space: Space, plain: Space, coordinator: AgentPaneChat) {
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
        let coordinator = try await paneCoordinator(controller, space.id)
        window.layoutIfNeeded()
        XCTAssertTrue(controller.showsProjectDesk, "the project's page shows")
        let plain = try controller.workspace.createSpace(name: controller.workspace.uniqueSpaceName("Plain slide"), theme: .blue,
                                                         profileID: space.profileID)
        return (controller, window, space, plain, coordinator)
    }

    func testSlidingBackToAProjectPageShowsItWithNothingPoppingIn() async throws {
        let (controller, window, space, plain, _) = try await projectPageAndPlainSpace()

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

    /// (#2493) Sanskar's recording: away from a project's page, the Space just left came back for a frame, its web tab lit;
    /// back to it while its agent works, the slide brought in the bare card and the page popped in.
    func testSlidingAwayAndBackWhileAnAgentWorksShowsNothingInBetween() async throws {
        let (controller, window, space, plain, coordinator) = try await projectPageAndPlainSpace()
        let own = try XCTUnwrap(controller.selectedItemID, "the Space's own web tab, behind the page")
        XCTAssertTrue(coordinator.send("[slow] keep going", context: [], contextNames: nil))  // works until it is stopped
        let works = await waitUntil(timeout: 8) { coordinator.phase == .running }
        XCTAssertTrue(works)
        AereMotion.durationOverride = 0.4
        let c = controller.rootView.container, sidebar = controller.rootView.sidebar
        var given: [(space: UUID?, selected: UUID?, showsOwnTab: Bool)] = []
        sidebar.onApply = { content in
            given.append((content.currentSpaceID, content.selectedID, c.hostedTab?.id == own))
        }
        defer { sidebar.onApply = nil }

        // Away: from the landing on, only the next Space.
        controller.switchToSpace(plain.id, animated: true)
        given = []
        controller.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(controller.currentSpaceID, plain.id)
        XCTAssertFalse(given.isEmpty)
        XCTAssertTrue(given.allSatisfy { $0.space == plain.id && !$0.showsOwnTab }, "the Space just left isn't shown again: \(given)")
        XCTAssertFalse(sidebar.projectSection.sideSwitch.subviews.contains { $0 is InkGhostView }, "Tabs | Agents doesn't slide")
        XCTAssertNil(controller.selectedTab)

        // Back: the page comes in as it was left, the sidebar as it will be.
        XCTAssertEqual(coordinator.phase, .running)
        controller.switchToSpace(space.id, animated: true)
        XCTAssertTrue(c.spacePreviewBorrowed is NSImageView, "a picture of the page comes in, though its agent works")
        let preview = try XCTUnwrap(controller.spaceSlide.preview)
        XCTAssertNil(preview.content.selectedID, "no tab is lit beside a project's page")
        XCTAssertEqual(preview.addressPill.shownText, sidebar.addressPill.shownText, "nor named in the pill")
        given = []
        controller.spaceSlide.advance(toFraction: 1)
        XCTAssertTrue(controller.showsProjectDesk)
        XCTAssertFalse(given.isEmpty)
        XCTAssertTrue(given.allSatisfy { $0.space == space.id && $0.selected != own && !$0.showsOwnTab }, "the web tab isn't shown first: \(given)")
        XCTAssertFalse(sidebar.projectSection.sideSwitch.subviews.contains { $0 is InkGhostView }, "Tabs | Agents doesn't slide")

        // The picture stays on the page until that is drawn, then fades off it.
        let cover = try XCTUnwrap(c.landingCover, "the picture is still there in the landing frame")
        XCTAssertTrue(cover.superview?.subviews.last === cover, "over the page")
        let faded = await waitUntil(timeout: 3) { c.landingCover == nil && cover.superview == nil }
        XCTAssertTrue(faded, "and nothing of it stays")
        window.layoutIfNeeded()

        // Flipping the side in the same Space still slides.
        controller.flipProjectSide()
        XCTAssertTrue(sidebar.projectSection.sideSwitch.subviews.contains { $0 is InkGhostView })
        AereMotion.finishAll()
        coordinator.cancel()
    }

    /// (#2494) Back in a Space whose chat was being typed in, the words went nowhere until its message box was clicked.
    func testTypingGoesOnInTheChatWhenItsSpaceIsBack() async throws {
        let (controller, window, space, plain, _) = try await projectPageAndPlainSpace()
        AereMotion.durationOverride = 0.4
        func go(to id: UUID) {
            controller.switchToSpace(id, animated: true)
            controller.spaceSlide.advance(toFraction: 1)
        }
        let box = try XCTUnwrap(controller.agentPaneController.view?.composer)
        XCTAssertTrue(window.makeFirstResponder(box))
        box.insertText("Half a ", replacementRange: NSRange(location: NSNotFound, length: 0))

        for isAnimated in [true, false] {
            go(to: plain.id)
            XCTAssertFalse((window.firstResponder as? NSTextView) is AgentPaneComposerTextView, "nothing of the chat has it elsewhere")
            if isAnimated { go(to: space.id) } else { controller.switchToSpace(space.id) }
            let composer = await waitUntil(timeout: 3) { window.firstResponder === controller.agentPaneController.view?.composer }
            XCTAssertTrue(composer, "typing goes on in the chat, animated: \(isAnimated), not in \(String(describing: window.firstResponder))")
        }
        let back = try XCTUnwrap(controller.agentPaneController.view?.composer)
        back.insertText("sentence", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(back.string, "Half a sentence")

        // Not in the box when it was left: the Space comes back without taking the keyboard.
        XCTAssertTrue(window.makeFirstResponder(nil))
        go(to: plain.id)
        go(to: space.id)
        XCTAssertTrue(window.firstResponder === window, "it isn't taken: \(String(describing: window.firstResponder))")
        controller.agentPaneController.view?.composer.string = ""
    }
}

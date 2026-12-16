@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Project page like Claude Projects, 2026-12-16) The connected page (the chat scrolls in its margins too), and threads
/// opening inside the panel: the coordinator's chat stays as it is, replies go to the thread, ⤢ fills the page, ‹ goes back.
extension AgentPaneE2ETests {
    /// A project's page with its coordinator and one thread (started by it, its turn over).
    private func pageWithThread(_ name: String, width: CGFloat = 1_440) async throws
        -> (controller: BrowserWindowController, window: NSWindow, space: Space, coordinator: AgentPaneChat, thread: AgentPaneChat) {
        let defaults = AereSettings.shared.defaults
        defaults.removeObject(forKey: BrowserWindowController.panelWidthKey)
        defaults.removeObject(forKey: BrowserWindowController.panelShownKey)
        let (controller, window, space, _) = try coordinatorProject(name)
        var frame = window.frame
        frame.size = NSSize(width: width, height: 900)
        window.setFrame(frame, display: true)
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        let started = await projectCall(try projectMCP(coordinator), "start_thread", ["agent": "claude", "task": "Fix the footer"])
        XCTAssertFalse(started.isError, started.text)
        _ = await waitUntil(timeout: 8) { ProjectSpaces.threads(in: space.id).first?.phase == .ready && coordinator.phase == .ready }
        let thread = try XCTUnwrap(ProjectSpaces.threads(in: space.id).first)
        controller.refreshProjectDesk()
        window.layoutIfNeeded()
        return (controller, window, space, coordinator, thread)
    }

    func testTheChatScrollsInItsMarginsAndKeepsAReadingColumn() async throws {
        _ = paneRig()
        let (controller, window, _, coordinator, _) = try await pageWithThread("margins-site", width: 1_700)
        let pane = try XCTUnwrap(controller.agentPaneController.view)
        let desk = controller.projectDesk
        // The scroll view is the whole chat side, its scroller at the panel's edge.
        XCTAssertEqual(pane.transcript.frame.minX, 0)
        XCTAssertEqual(pane.transcript.frame.width, pane.bounds.width, accuracy: 0.5)
        XCTAssertEqual(pane.convert(pane.bounds, to: desk).maxX, desk.threadsPanel.frame.minX, accuracy: 1, "nothing between chat and panel")
        // The text keeps one column, at most 880 pt, centred, with the composer on its edges.
        let row = try XCTUnwrap(pane.transcript.rows.first)
        let column = row.convert(row.bounds, to: pane)
        XCTAssertLessThanOrEqual(column.width, 880)
        XCTAssertGreaterThanOrEqual(column.minX, 48)
        XCTAssertEqual(column.midX, pane.bounds.midX, accuracy: 1)
        XCTAssertEqual(column.width, pane.composerCard.frame.width, accuracy: 1)
        // The wheel over the margin is the transcript's.
        let margin = pane.convert(NSPoint(x: column.maxX + 12, y: pane.transcript.frame.midY), to: nil)
        let hit = try XCTUnwrap(window.contentView?.hitTest(try XCTUnwrap(window.contentView?.superview).convert(margin, from: nil)))
        XCTAssertTrue(hit.isDescendant(of: pane.transcript), "\(type(of: hit))")
        // And it scrolls there.
        for _ in 0..<12 {
            _ = coordinator.send(String(repeating: "A long message to fill the page. ", count: 12), context: [], contextNames: nil)
            _ = await waitUntil(timeout: 5) { coordinator.phase == .ready }
        }
        window.layoutIfNeeded()
        let before = pane.transcript.contentView.bounds.minY
        XCTAssertGreaterThan(before, 200, "the end is in view")
        let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 150, wheel2: 0, wheel3: 0))
        hit.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
        _ = await waitUntil(timeout: 2) { pane.transcript.contentView.bounds.minY < before - 20 }
        XCTAssertLessThan(pane.transcript.contentView.bounds.minY, before - 20)
    }

    func testAThreadOpensInThePanelAndTheCoordinatorStays() async throws {
        let rig = paneRig()
        let (controller, window, _, coordinator, thread) = try await pageWithThread("panel-site")
        let panes = controller.agentPaneController, desk = controller.projectDesk, panel = desk.threadsPanel
        let pane = try XCTUnwrap(panes.view)
        pane.composer.string = "half a thought"
        let entries = coordinator.entries.count, prompts = rig.launcher.clients.flatMap(\.prompts).count
        let offset = pane.transcript.contentView.bounds.minY

        let row = try XCTUnwrap(panel.rows.first)
        XCTAssertTrue(row.accessibilityPerformPress())
        window.layoutIfNeeded()
        XCTAssertTrue(panes.panelThread === thread)
        XCTAssertTrue(panes.chat === coordinator)
        XCTAssertFalse(pane.isHidden, "the coordinator is still on screen")
        XCTAssertEqual(pane.composer.string, "half a thought")
        XCTAssertEqual(pane.transcript.contentView.bounds.minY, offset)
        XCTAssertEqual(coordinator.entries.count, entries)
        XCTAssertEqual(rig.launcher.clients.flatMap(\.prompts).count, prompts, "looking starts nothing")
        XCTAssertFalse(thread.isRunning)
        XCTAssertTrue(thread.isOnScreen())
        XCTAssertTrue(coordinator.isOnScreen(), "both are")
        let threadPane = try XCTUnwrap(panes.threadPane), view = try XCTUnwrap(threadPane.view)
        XCTAssertTrue(view.isDescendant(of: panel))
        XCTAssertEqual(view.composer.placeholder, "Reply in thread…")
        XCTAssertNotNil(driver.findView(identifier: "aere.threadPane.composer", in: window), "a composer of its own")
        XCTAssertEqual(view.transcript.rows.count, thread.entries.count)
        await paneSnapshot(window, "thread-in-panel-light")
        await paneSnapshot(window, "thread-in-panel-dark")

        // A reply goes to the thread, never to the coordinator.
        view.composer.string = "Make it blue"
        threadPane.sendFromComposer()
        _ = await waitUntil(timeout: 5) { thread.phase == .ready && thread.entries.contains { if case .user("Make it blue", _) = $0.kind { true } else { false } } }
        XCTAssertTrue(thread.entries.contains { if case .user("Make it blue", _) = $0.kind { true } else { false } })
        XCTAssertFalse(coordinator.entries.contains { if case .user("Make it blue", _) = $0.kind { true } else { false } })
        XCTAssertEqual(view.composer.string, "")
        XCTAssertEqual(view.transcript.rows.count, thread.entries.count, "its answer shows there")
        XCTAssertEqual(pane.composer.string, "half a thought")

        // What was typed and not sent is kept with its thread.
        view.composer.string = "and then"
        XCTAssertTrue(controller.projectPageBack(), "⌘[ goes back to the list")
        XCTAssertNil(panes.panelThread)
        XCTAssertTrue(controller.projectPageThread == nil)
        XCTAssertFalse(controller.projectPageBack(), "nothing more to go back from")
        controller.openProjectThread(ObjectIdentifier(thread))
        XCTAssertEqual(view.composer.string, "and then")
        XCTAssertTrue(panes.chat === coordinator)

        // Threads over an open thread: the list.
        panel.threadsTab.onPress?()
        XCTAssertNil(panes.panelThread)
        XCTAssertFalse(panel.searchBox.isHidden)

        // Ended: the list comes back, the coordinator stays.
        controller.openProjectThread(ObjectIdentifier(thread))
        panes.closeChat(thread, ask: false)
        XCTAssertNil(panes.panelThread)
        XCTAssertFalse(panel.showsThread)
        XCTAssertTrue(panes.chat === coordinator)
    }

    func testAThreadFillsThePageAndGoesBack() async throws {
        _ = paneRig()
        let (controller, window, space, coordinator, thread) = try await pageWithThread("expand-site")
        let panes = controller.agentPaneController, desk = controller.projectDesk, panel = desk.threadsPanel
        controller.openProjectThread(ObjectIdentifier(thread))
        window.layoutIfNeeded()
        let pane = try XCTUnwrap(panes.view), view = try XCTUnwrap(panes.threadPane?.view)
        let width = panel.frame.width
        panel.expandButton.performClick(nil)
        window.layoutIfNeeded()
        XCTAssertTrue(desk.showsOnlyPanel)
        XCTAssertEqual(panel.frame, desk.bounds)
        XCTAssertTrue(pane.isHidden)
        XCTAssertFalse(coordinator.isOnScreen())
        XCTAssertTrue(thread.isOnScreen())
        let column = try XCTUnwrap(view.transcript.rows.first)
        XCTAssertLessThanOrEqual(column.frame.width, 760)
        XCTAssertEqual(column.convert(column.bounds, to: panel).midX, panel.bounds.midX, accuracy: 1)
        XCTAssertEqual(panel.expandButton.accessibilityLabel(), "Put it back beside the chat")
        await paneSnapshot(window, "thread-fills-page-light")

        panel.expandButton.performClick(nil)
        window.layoutIfNeeded()
        XCTAssertFalse(desk.showsOnlyPanel)
        XCTAssertFalse(pane.isHidden)
        XCTAssertEqual(panel.frame.width, width, accuracy: 0.5)
        XCTAssertTrue(panes.panelThread === thread, "the thread stays open")

        // Esc from a thread that fills the page: the list beside the coordinator.
        panel.expandButton.performClick(nil)
        XCTAssertTrue(controller.projectPageEscape())
        XCTAssertNil(panes.panelThread)
        XCTAssertFalse(desk.showsOnlyPanel)
        // The list fills it too; Esc puts it back.
        panel.expandButton.performClick(nil)
        XCTAssertTrue(desk.showsOnlyPanel)
        XCTAssertTrue(controller.projectPageEscape())
        XCTAssertFalse(desk.showsOnlyPanel)
        // Opening the project again shows its coordinator.
        panel.expandButton.performClick(nil)
        controller.openProjectPage(space.id)
        XCTAssertFalse(desk.showsOnlyPanel)
    }

    /// Esc in a thread's composer stops that thread's turn, never the coordinator's.
    func testEscStopsOnlyTheChatTheKeyboardIsIn() async throws {
        _ = paneRig()
        let (controller, window, _, coordinator, thread) = try await pageWithThread("esc-site")
        let panes = controller.agentPaneController
        XCTAssertTrue(coordinator.send("[slow] think", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 3) { coordinator.isRunning }
        controller.openProjectThread(ObjectIdentifier(thread))
        window.layoutIfNeeded()
        panes.threadPane?.focusComposer()
        XCTAssertTrue(panes.threadPane?.hasFocus ?? false)
        XCTAssertFalse(panes.escapePressed(), "the thread isn't running: Esc goes on to close it")
        XCTAssertTrue(coordinator.isRunning)
        XCTAssertTrue(thread.send("[slow] too", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 3) { thread.isRunning }
        XCTAssertTrue(panes.escapePressed())
        _ = await waitUntil(timeout: 5) { !thread.isBusy }
        XCTAssertFalse(thread.isBusy)
        XCTAssertTrue(coordinator.isRunning)
    }
}

@testable import Aere_Browser
import AppKit
import Foundation
import QuartzCore
import XCTest

/// (docs/features/smooth-transitions.md) The project page and a chat in motion: the model is final at once, layers move, a
/// change in the middle of another goes on from there, and when it is over nothing is left behind.
extension AgentPaneE2ETests {
    private func withHeldMotion(_ body: () async throws -> Void) async throws {
        AereMotion.finishAll()
        AereMotion.durationOverride = 0.4
        AereMotion.holdsClock = true
        defer {
            AereMotion.finishAll()
            AereMotion.durationOverride = nil
            AereMotion.holdsClock = false
        }
        try await body()
    }

    private func glides(_ view: NSView) -> Bool { view.layer?.animation(forKey: InkSettle.glideKey) != nil }
    private func fades(_ view: NSView) -> Bool { view.layer?.animation(forKey: InkSettle.fadeKey) != nil }

    /// How far from its place the first frame draws `view`.
    private func start(_ view: NSView) throws -> CGPoint {
        let animation = try XCTUnwrap(view.layer?.animation(forKey: InkSettle.glideKey) as? CAKeyframeAnimation)
        let transform = try XCTUnwrap(animation.values?.first as? NSValue).caTransform3DValue
        return CGPoint(x: transform.m41, y: transform.m42)
    }

    private func ghosts(in view: NSView) -> [InkGhostView] {
        view.subviews.flatMap { ($0 as? InkGhostView).map { [$0] } ?? ghosts(in: $0) }
    }

    private func assertAtRest(_ window: NSWindow, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        let root = window.contentView!
        XCTAssertEqual(ghosts(in: root).count, 0, "\(what): no ghost stays", file: file, line: line)
        func check(_ view: NSView) {
            if glides(view) || fades(view) { XCTFail("\(what): \(view) still moves", file: file, line: line) }
            view.subviews.forEach(check)
        }
        check(root)
    }

    private func projectPage(_ name: String) async throws -> (BrowserWindowController, NSWindow) {
        let defaults = AereSettings.shared.defaults
        defaults.removeObject(forKey: BrowserWindowController.panelWidthKey)
        defaults.removeObject(forKey: BrowserWindowController.panelShownKey)
        let (controller, window, space, _) = try coordinatorProject(name)
        var frame = window.frame
        frame.size = NSSize(width: 1_440, height: 900)
        window.setFrame(frame, display: true)
        _ = try await paneCoordinator(controller, space.id, message: "Plan it")
        controller.refreshProjectDesk()
        window.layoutIfNeeded()
        return (controller, window)
    }

    func testTheRightPanelSlidesInAndOut() async throws {
        _ = paneRig()
        let (controller, window) = try await projectPage("motion-panel")
        let desk = controller.projectDesk, panel = desk.threadsPanel
        let pane = try XCTUnwrap(controller.agentPaneController.view)
        XCTAssertFalse(panel.isHidden)
        let shown = panel.frame, box = pane.composerCard.frame
        try await withHeldMotion {
            // Out: the page has its room at once, a picture of the panel leaves over the card's edge.
            controller.toggleProjectPanel()
            XCTAssertTrue(panel.isHidden)
            XCTAssertNotEqual(pane.composerCard.frame.midX, box.midX)
            let ghost = try XCTUnwrap(desk.leavingPanel)
            XCTAssertEqual(ghost.frame.minX, desk.bounds.width, accuracy: 1, "it goes to the edge")
            XCTAssertEqual(try start(ghost).x, shown.minX - desk.bounds.width, accuracy: 1, "from where it was")
            XCTAssertNil(ghost.hitTest(NSPoint(x: 5, y: 5)))
            XCTAssertTrue(glides(pane.composerCard), "the message box goes along")

            // In again in the middle of it: from where it is.
            CATransaction.flush()
            try await Task.sleep(for: .milliseconds(120))
            let mid = InkSettle.place(of: ghost)
            XCTAssertLessThan(mid.shift.dx, -1, "on its way")
            XCTAssertGreaterThan(mid.shift.dx, shown.minX - desk.bounds.width + 20)
            controller.toggleProjectPanel()
            XCTAssertFalse(panel.isHidden)
            XCTAssertEqual(panel.frame, shown)
            XCTAssertGreaterThan(try start(panel).x, 5, "neither from the edge nor in its place")
            XCTAssertLessThan(try start(panel).x, desk.bounds.width - shown.minX - 5)
            XCTAssertNil(ghost.superview, "the old picture is gone")
            AereMotion.finishAll()
            assertAtRest(window, "in again")
            XCTAssertEqual(pane.composerCard.frame, box)

            // The whole page, and back.
            controller.setProjectPanelExpanded(true)
            XCTAssertTrue(desk.showsOnlyPanel)
            XCTAssertTrue(glides(panel))
            controller.setProjectPanelExpanded(false)
            XCTAssertEqual(panel.frame, shown)
            AereMotion.finishAll()
            assertAtRest(window, "full page and back")

            // The window changes size in the middle: everything is where it belongs.
            controller.toggleProjectPanel()
            window.setFrame(window.frame.insetBy(dx: 30, dy: 20), display: true)
            AereMotion.finishAll()
            assertAtRest(window, "resized")
        }
    }

    func testTheRightPanelLandsByItself() async throws {
        _ = paneRig()
        let (controller, window) = try await projectPage("motion-clock")
        let desk = controller.projectDesk
        AereMotion.durationOverride = 0.4
        defer { AereMotion.finishAll(); AereMotion.durationOverride = nil }
        controller.toggleProjectPanel()
        XCTAssertNotNil(desk.leavingPanel)
        let landed = await waitUntil(timeout: 2) { desk.leavingPanel?.superview == nil && AereMotion.activeCount == 0 }
        XCTAssertTrue(landed)
        assertAtRest(window, "landed")
    }

    func testAChatsNewRowsPushTheOthersUp() async throws {
        _ = paneRig()
        let (controller, window) = try await projectPage("motion-chat")
        let pane = try XCTUnwrap(controller.agentPaneController.view), transcript = pane.transcript
        let chat = try XCTUnwrap(controller.agentPaneController.chat)
        try await withHeldMotion {
            let rows = transcript.rows.count
            _ = chat.send("One more thing", context: [], contextNames: nil)
            let grew = await waitUntil(timeout: 5) { transcript.rows.count > rows }
            XCTAssertTrue(grew)
            let row = transcript.rows[rows]
            XCTAssertTrue(fades(row), "it comes in")
            XCTAssertEqual(row.alphaValue, 1, "and is there")
            _ = await waitUntil(timeout: 5) { chat.phase == .ready }
            AereMotion.finishAll()
            window.layoutIfNeeded()
            AereMotion.finishAll()
            assertAtRest(window, "answered")

            // A menu fades when it closes; it is gone for clicks at once.
            pane.composerCard.addButton.performClick(nil)
            let menu = try XCTUnwrap(pane.popUpMenu)
            pane.closeMenu()
            XCTAssertNil(menu.superview)
            XCTAssertNil(pane.popUpMenu)
            XCTAssertEqual(ghosts(in: pane).count, 1)
            AereMotion.finishAll()
            assertAtRest(window, "menu closed")
        }
    }

    func testTheSidebarsSidesAndTheCardsSwitchSmoothly() async throws {
        _ = paneRig()
        let (controller, window) = try await projectPage("motion-sides")
        let sidebar = controller.rootView.sidebar
        try await withHeldMotion {
            controller.setProjectSide(.tabs)
            window.layoutIfNeeded()
            XCTAssertNotNil(sidebar.sideMotion, "the list goes the way the switch does")
            XCTAssertFalse(ghosts(in: sidebar).isEmpty)
            XCTAssertNotNil(controller.rootView.container.cardFade, "and the page card fades")
            controller.setProjectSide(.agents)
            window.layoutIfNeeded()
            AereMotion.finishAll()
            assertAtRest(window, "there and back")
            XCTAssertTrue(controller.projectDesk.superview != nil)
        }
    }

    /// The rows are made again with every change: a project that stays goes on from where its old row was, not from where
    /// the row that had its new number was.
    func testAProjectsRowGlidesFromItsOwnOldPlace() async throws {
        _ = paneRig()
        let (controller, window) = try await projectPage("motion-projects")
        let section = controller.rootView.sidebar.projectSection
        try await withHeldMotion {
            var model = try XCTUnwrap(section.model)
            XCTAssertEqual(model.side, .agents)
            let icon = try XCTUnwrap(model.projects.first).icon
            let projects = ["One", "Two", "Three"].map { ProjectSectionModel.ProjectRow(id: UUID(), name: $0, icon: icon, needsYou: 0, isOpen: false) }
            model.projects = projects
            section.apply(model)
            window.layoutIfNeeded()
            AereMotion.finishAll()
            let old = section.projectRows.map(\.frame.minY)
            XCTAssertEqual(old.count, 3)
            let step = old[1] - old[0]

            // The first one goes: the other two start from their own old places, a row further down.
            model.projects = Array(projects[1...])
            section.apply(model, settles: true)
            XCTAssertEqual(section.projectRows.map(\.frame.minY), Array(old[..<2]), "in their new places at once")
            for row in section.projectRows { XCTAssertEqual(try start(row).y, step, accuracy: 0.5) }
            XCTAssertEqual(ghosts(in: section).count, 1, "the one that went fades")
            AereMotion.finishAll()

            // It comes back at the top: the two make room for it, and only it comes in.
            model.projects = projects
            section.apply(model, settles: true)
            XCTAssertTrue(fades(section.projectRows[0]))
            for row in section.projectRows[1...] {
                XCTAssertEqual(try start(row).y, -step, accuracy: 0.5)
                XCTAssertFalse(fades(row))
            }
            AereMotion.finishAll()

            // Another order: each goes from where it was.
            model.projects = projects.reversed()
            section.apply(model, settles: true)
            XCTAssertEqual(try start(section.projectRows[0]).y, 2 * step, accuracy: 0.5)
            XCTAssertFalse(glides(section.projectRows[1]))
            XCTAssertEqual(try start(section.projectRows[2]).y, -2 * step, accuracy: 0.5)

            // Something else about them changes meanwhile (a chat got ready): they are made anew, and go on from there.
            let before = section.projectRows
            model.projects[1].needsYou = 1
            section.apply(model, settles: true)
            XCTAssertFalse(section.projectRows[0] === before[0])
            XCTAssertEqual(try start(section.projectRows[0]).y, 2 * step, accuracy: 0.5)
            XCTAssertFalse(glides(section.projectRows[1]))
            XCTAssertEqual(try start(section.projectRows[2]).y, -2 * step, accuracy: 0.5)
            XCTAssertTrue(ghosts(in: section).isEmpty)
            AereMotion.finishAll()

            // The same while the picture of one that went still fades.
            let gone = model.projects.removeFirst()
            section.apply(model, settles: true)
            let leaving = try XCTUnwrap(ghosts(in: section).first)
            model.projects[0].needsYou = 2
            section.apply(model, settles: true)
            XCTAssertEqual(ghosts(in: section).count, 1, "\(gone.name) goes on fading")
            XCTAssertTrue(ghosts(in: section).first === leaving)
            for row in section.projectRows { XCTAssertEqual(try start(row).y, step, accuracy: 0.5) }
            AereMotion.finishAll()
            assertAtRest(window, "projects")
        }
    }
    /// (Your Machines) A machine's rows close and open behind a curtain whose edge goes with what stands under them, so no row is
    /// ever drawn over another.
    func testAMachinesRowsFoldBehindACurtain() async throws {
        _ = paneRig()
        let (controller, window) = try await projectPage("motion-machines")
        let section = controller.rootView.sidebar.projectSection
        try await withHeldMotion {
            var model = try XCTUnwrap(section.model)
            let icon = try XCTUnwrap(model.projects.first).icon
            func project(_ name: String) -> ProjectSectionModel.ProjectRow { .init(id: UUID(), name: name, icon: icon, needsYou: 0, isOpen: false) }
            model.projects = [project("One"), project("Two")]
            (model.chats, model.archivedCount, model.thisMac) = ([], 0, "MacBook Pro")
            let chats = (0..<6).map { ProjectSectionModel.MachineChat(id: UUID(), title: "Chat \($0)", agent: "claude", at: nil, needsYou: false, isOpen: false) }
            model.machines = [.init(id: UUID(), name: "Mac mini", isOn: true, status: "", projects: [project("There")], chats: chats, hasPlus: true)]
            section.apply(model)
            window.layoutIfNeeded()
            AereMotion.finishAll()
            let step = ProjectSectionView.rowStep, body = 2 * step
            @MainActor func heading() throws -> MachineHeadingView { try XCTUnwrap(section.machineViews.first).heading }
            let place = try heading().frame.minY, first = section.projectRows[0].frame.minY

            model.isThisMacFolded = true
            section.apply(model, settles: true)
            XCTAssertTrue(section.projectRows.isEmpty)
            XCTAssertEqual(try heading().frame.minY, place - body, "in its new place at once")
            XCTAssertEqual(try start(heading()).y, body, accuracy: 0.5)
            let shuts = try XCTUnwrap(ghosts(in: section).first)
            XCTAssertEqual(ghosts(in: section).count, 1)
            XCTAssertEqual(try start(shuts).y, body, accuracy: 0.5, "its edge goes with the heading")
            XCTAssertEqual(try start(try XCTUnwrap(shuts.subviews.first)).y, -body, accuracy: 0.5, "and what is in it stands still")

            // Opened again before anything moved: everything is where it was.
            model.isThisMacFolded = false
            section.apply(model, settles: true)
            AereMotion.finishAll()
            XCTAssertEqual(section.projectRows.map(\.alphaValue), [1, 1])
            assertAtRest(window, "folded and opened")

            model.isThisMacFolded = true
            section.apply(model, settles: true)
            AereMotion.finishAll()
            model.isThisMacFolded = false
            section.apply(model, settles: true)
            XCTAssertEqual(section.projectRows[0].frame.minY, first)
            XCTAssertEqual(section.projectRows.map(\.alphaValue), [0, 0], "their picture shows until the curtain is up")
            XCTAssertEqual(try start(heading()).y, -body, accuracy: 0.5)
            XCTAssertEqual(try start(try XCTUnwrap(ghosts(in: section).first)).y, -body, accuracy: 0.5)
            AereMotion.finishAll()
            XCTAssertEqual(section.projectRows.map(\.alphaValue), [1, 1])

            // "Show more" goes down with the edge, and the four that were there stay.
            model.machines[0].showsAll = true
            section.apply(model, settles: true)
            let machine = model.machines[0].id, rows = section.machineViews[0].rows
            XCTAssertEqual(rows.count, 7)
            XCTAssertEqual(section.moreRows[machine]?.title, "Show less")
            XCTAssertEqual(try start(try XCTUnwrap(section.moreRows[machine])).y, -2 * step, accuracy: 0.5)
            XCTAssertEqual(rows.map(\.alphaValue), [1, 1, 1, 1, 1, 0, 0])
            for row in rows { XCTAssertFalse(glides(row) || fades(row)) }
            AereMotion.finishAll()
            XCTAssertEqual(rows.map(\.alphaValue), Array(repeating: 1, count: 7))
            assertAtRest(window, "machines")

            // More than fits: the edge and what stands under it go as far as can be seen, together.
            @MainActor func end(_ view: NSView) throws -> CGFloat {
                let way = try XCTUnwrap(view.layer?.animation(forKey: InkSettle.glideKey) as? CAKeyframeAnimation)
                return try XCTUnwrap(way.values?.last as? NSValue).caTransform3DValue.m42
            }
            model.machines[0].showsAll = false
            model.machines[0].chats += (6..<300).map { .init(id: UUID(), title: "Chat \($0)", agent: "claude", at: nil, needsYou: false, isOpen: false) }
            section.apply(model)
            window.layoutIfNeeded()
            model.machines[0].showsAll = true
            section.apply(model, settles: true)
            let sidebar = controller.rootView.sidebar, height = 296 * step
            let opens = try XCTUnwrap(ghosts(in: section).first { !$0.subviews.isEmpty }), more = try XCTUnwrap(section.moreRows[machine])
            XCTAssertLessThanOrEqual(opens.frame.height, sidebar.bounds.height)
            XCTAssertEqual(try start(more).y, -height, accuracy: 0.5, "from where it was")
            XCTAssertEqual(try end(more) - start(more).y, -(try start(opens).y), accuracy: 2, "as far as the edge")
            XCTAssertLessThan(section.machineViews[0].rows.count, 60, "only rows near what is in sight are made")
            AereMotion.finishAll()
            sidebar.needsLayout = true
            window.layoutIfNeeded()

            more.scrollToVisible(more.bounds)
            AereMotion.finishAll()
            model.machines[0].showsAll = false
            section.apply(model, settles: true)
            let shutsNow = try XCTUnwrap(ghosts(in: section).first), left = try XCTUnwrap(section.moreRows[machine])
            XCTAssertEqual(try start(left).y, try start(shutsNow).y, accuracy: 0.5)
            XCTAssertLessThanOrEqual(try start(left).y, sidebar.bounds.height)
            XCTAssertEqual(section.takeCutAbove() + (try start(left).y), height, accuracy: 0.5, "the list goes back by the rest")
            AereMotion.finishAll()
            assertAtRest(window, "a long list")

            // A machine under one that opens or closes: its chats go with its name, however far that is.
            model.isThisMacFolded = true
            model.machines[0].chats = Array(model.machines[0].chats.prefix(80))
            model.machines.append(.init(id: UUID(), name: "Studio", isOn: true, status: "", projects: [], chats: chats.prefix(4).map {
                .init(id: UUID(), title: $0.title, agent: "claude", at: nil, needsYou: false, isOpen: false)
            }, hasPlus: true))
            @MainActor func show(_ part: NSRect) {
                sidebar.needsLayout = true
                window.layoutIfNeeded()
                section.scrollToVisible(part)
                AereMotion.finishAll()
            }
            section.apply(model)
            show(NSRect(x: 0, y: 0, width: 10, height: 10))
            for showsAll in [true, false] {
                model.machines[0].showsAll = showsAll
                section.apply(model, settles: true)
                let under = try XCTUnwrap(section.machineViews.last), way = try start(under.heading).y
                XCTAssertEqual(under.rows.count, 4, "\(showsAll)")
                for row in under.rows { XCTAssertEqual(try start(row).y, way, accuracy: 0.5, "\(showsAll)") }
                // Going out of sight it is a picture that goes: AppKit doesn't draw a view that far away.
                let pictures = ghosts(in: section).filter { $0.subviews.isEmpty }
                if showsAll {
                    XCTAssertGreaterThanOrEqual(pictures.count, 5)
                    for picture in pictures { XCTAssertTrue(glides(picture) && picture.frame.minY < 2 * sidebar.bounds.height) }
                }
                XCTAssertEqual(under.heading.alphaValue, showsAll ? 0 : 1)
                AereMotion.finishAll()
                XCTAssertEqual(under.heading.alphaValue, 1)
                assertAtRest(window, "a machine under it, \(showsAll)")
                _ = section.takeCutAbove()
                show(NSRect(x: 0, y: section.preferredHeight - 10, width: 10, height: 10))
            }

            // A Space without tabs is no other Space.
            var content = sidebar.content
            (content.pinned, content.today, content.project) = ([], [], model)
            sidebar.apply(content)
            sidebar.apply(content)
            AereMotion.finishAll()
            model.isThisMacFolded = false
            content.project = model
            sidebar.apply(content)
            XCTAssertTrue(glides(try XCTUnwrap(section.machineViews.first).heading))
            AereMotion.finishAll()
            assertAtRest(window, "no tabs")

            // Another side in the middle of it: nothing of the list stays over the tabs.
            show(NSRect(x: 0, y: 0, width: 10, height: 10))
            model.machines[0].showsAll = true
            section.apply(model, settles: true)
            // (The list's own: the switch at the top has pictures of its face while that slides.)
            XCTAssertTrue(section.subviews.contains { $0 is InkGhostView && $0.subviews.isEmpty }, "a picture of what goes out of sight")
            var tabs = model
            tabs.side = .tabs
            section.apply(tabs)
            XCTAssertFalse(section.subviews.contains { $0 is InkGhostView })
        }
    }
}

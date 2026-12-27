@testable import Aere_Browser
import AereAgentKit
import AppKit
import XCTest

/// (Agent experience PR A) A project's page: the 56 pt header and its path inside a thread, the right panel (Threads |
/// Context, +, search, groups, its width and ⌥⌘P / ⌥⌘F), the New thread card, the Context tab, the empty page, a narrow
/// window and an archived project. design.md "The project page", mockups 01–09 and 16.
extension AgentPaneE2ETests {
    private func pageProject(_ name: String, folder: Bool = true) throws -> (BrowserWindowController, NSWindow, Space) {
        addTeardownBlock { MainActor.assumeIsolated { ProjectSpaces.resetForTests() } }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("aere-skill-home-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        ProjectSkill.homeOverride = home
        let defaults = AereSettings.shared.defaults
        let width = defaults.object(forKey: BrowserWindowController.panelWidthKey)
        let shown = defaults.object(forKey: BrowserWindowController.panelShownKey)
        defaults.removeObject(forKey: BrowserWindowController.panelWidthKey)
        defaults.removeObject(forKey: BrowserWindowController.panelShownKey)
        addTeardownBlock {
            ProjectSkill.homeOverride = nil
            try? FileManager.default.removeItem(at: home)
            MainActor.assumeIsolated {
                BrowserWindowController.testPickedFolders = nil
                let defaults = AereSettings.shared.defaults
                if let width { defaults.set(width, forKey: BrowserWindowController.panelWidthKey) } else { defaults.removeObject(forKey: BrowserWindowController.panelWidthKey) }
                if let shown { defaults.set(shown, forKey: BrowserWindowController.panelShownKey) } else { defaults.removeObject(forKey: BrowserWindowController.panelShownKey) }
            }
        }
        paneUseProjectChatFolder()
        let (controller, window) = try paneWindow()
        let space = controller.currentSpace
        if folder {
            paneMakeProject(controller, space.id, folder: try makePlainFolder(name), name: name)
        } else {
            paneMakeProject(controller, space.id, folders: [], name: name)
        }
        ProjectSides.set(.agents, for: space.id)
        addTeardownBlock { MainActor.assumeIsolated { paneRemoveProject(controller, space.id) } }
        return (controller, window, space)
    }

    private func setWindowWidth(_ window: NSWindow, _ width: CGFloat) {
        var frame = window.frame
        frame.size.width = width
        window.setFrame(frame, display: true)
        window.layoutIfNeeded()
    }

    // MARK: The header and the empty page

    func testAnEmptyProjectPageHasOneHeaderAndACentredStart() async throws {
        _ = paneRig()
        let (controller, window, space) = try pageProject("Aere Docs", folder: false)
        setWindowWidth(window, 1_440)
        _ = try await paneCoordinator(controller, space.id)
        controller.refreshProjectDesk()
        window.layoutIfNeeded()
        let desk = controller.projectDesk
        let header = desk.header

        // One 56 pt header: stamp, name ⌄ (the project menu). No second title row, and no ×: the sidebar and ⌘W leave. The
        // panel button is in the panel's own band while it shows.
        XCTAssertEqual(header.frame.height, 56)
        XCTAssertEqual(header.nameButton.title, "Aere Docs")
        for id in ["aere.project.header.menu", "aere.threads.panel", "aere.threads.expand", "aere.threads.newThread"] {
            XCTAssertNotNil(driver.findView(identifier: id, in: window), id)
        }
        XCTAssertNil(driver.findView(identifier: "aere.project.header.close", in: window))
        XCTAssertTrue(header.panelButton.isHidden, "the panel has it")
        XCTAssertTrue(header.needsYouPill.isHidden, "nothing needs the person")
        let pane = try XCTUnwrap(controller.agentPaneController.view)
        XCTAssertTrue(pane.nameView.isHidden && pane.headerLogo.isHidden, "the pane's own title row is gone")

        // Empty: the 28 pt heading, Cue on a 640 pt composer.
        XCTAssertFalse(pane.projectHero.isHidden)
        XCTAssertEqual(pane.projectHero.nameLabel.font?.pointSize, 28)
        XCTAssertEqual(pane.projectHero.nameLabel.stringValue, "What\u{2019}s next for Aere Docs?")
        let ledge = try XCTUnwrap(pane.cueLedge)
        XCTAssertEqual(ledge.point, CGPoint(x: pane.composerCard.frame.midX, y: pane.composerCard.frame.minY))
        XCTAssertGreaterThan(ledge.point.y - ledge.up, pane.projectHero.frame.maxY, "under the heading")
        XCTAssertEqual(pane.composer.placeholder, "What should we work on in Aere Docs?")
        XCTAssertEqual(pane.composerCard.frame.width, 640, accuracy: 1)
        XCTAssertNotNil(driver.findView(identifier: "aere.project.empty.changeInContext", in: window))
        // A project's chat shows no folder / own-copy choices (they are in Context), not even in + .
        XCTAssertNil(driver.findView(identifier: "aere.agentPane.folderChip", in: window))
        let add = try paneOpenMenu("add", in: window)
        XCTAssertNil(add.row("aere.agentPane.add.folder"))
        pane.closeMenu()

        // The panel: 488 pt where the page has room for it (420 else), Threads | Context, +, search, and the empty line.
        let panel = desk.threadsPanel
        XCTAssertEqual(panel.frame.width, desk.bounds.width >= ProjectDeskView.roomyWidth ? 488 : 420, accuracy: 1)
        XCTAssertTrue(panel.threadsTab.isSelected)
        XCTAssertEqual(panel.search.placeholderAttributedString?.string ?? panel.search.placeholderString, "Search threads and artifacts")
        XCTAssertEqual(panel.search.identifier?.rawValue, "aere.threads.search")
        let empty = try XCTUnwrap(panel.emptyView)
        XCTAssertEqual(empty.line, "Threads the coordinator starts show up here.")
        empty.button.performClick(nil)
        XCTAssertFalse(panel.newThreadCard.isHidden, "New thread opens the card")
        panel.closeNewThreadCard()

        await paneSnapshot(window, "agent-experience-a-empty-light")
        await paneSnapshot(window, "agent-experience-a-empty-dark")
    }

    func testTheProjectMenuHasOnlyWhatAProjectIs() async throws {
        _ = paneRig()
        let (controller, _, space) = try pageProject("Menu site")
        // (Review 5) Close Project shows only while the project's page does, between Rename… and Delete Project….
        func expected(_ menu: NSMenu, line: UInt = #line) {
            let shown = controller.showsProjectPage
            let ids = ["aere.menu.project.open", "aere.menu.project.newCoordinator", "aere.menu.project.settings", "aere.menu.project.icon", "aere.menu.project.folders",
                       "aere.menu.muteProject", "aere.menu.project.archive", "aere.menu.project.rename"]
                + (shown ? ["aere.menu.project.close"] : []) + ["aere.menu.project.delete"]
            XCTAssertEqual(menu.items.compactMap { $0.identifier?.rawValue }, ids, line: line)
            XCTAssertEqual(ItemMenuRule.problems(in: menu, needs: shown ? [.open, .rename, .close, .delete] : [.open, .rename, .delete]), [], line: line)
            XCTAssertEqual(menu.items.filter { !$0.isSeparatorItem }.map(\.title),
                           ["Open Project", "Start a New Coordinator Chat", "Project Settings…", "Change Icon…", "Folders…", "Mute Notifications", "Archive", "Rename…"]
                           + (shown ? ["Close Project"] : []) + ["Delete Project…"], line: line)
        }
        let menu = try XCTUnwrap(controller.projectMenu(space.id))
        expected(menu)
        for gone in ["aere.menu.project.coordinator", "aere.menu.project.showsFinished", "aere.menu.project.allowed"] {
            XCTAssertNil(menu.item(withIdentifier: gone), gone)
        }
        // Folders… opens the project's settings there.
        _ = try await paneCoordinator(controller, space.id)
        menu.performActionForItem(at: menu.index(of: try XCTUnwrap(menu.item(withIdentifier: "aere.menu.project.folders"))))
        XCTAssertEqual(controller.projectSettingsCard?.section, .folders)
        controller.dismissOverlay()
        // With its page shown: Close Project, which leaves the page.
        XCTAssertTrue(controller.showsProjectPage)
        let shownMenu = try XCTUnwrap(controller.projectMenu(space.id))
        expected(shownMenu)
        try press("aere.menu.project.close", in: shownMenu)
        XCTAssertFalse(controller.showsProjectPage)
        expected(try XCTUnwrap(controller.projectMenu(space.id)))
    }

    // MARK: The panel

    /// (Play-test, #2350) The New thread card lies over the list: a click on the card never folds the group under it.
    func testClicksOnTheNewThreadCardStayOnTheCard() async throws {
        _ = paneRig()
        let (controller, window, space) = try pageProject("Card site")
        setWindowWidth(window, 1_440)
        _ = try await paneCoordinator(controller, space.id)
        let panel = controller.projectDesk.threadsPanel
        panel.reduceMotion = { true }
        panel.onStartThread?(.claude, "Write the FAQ")
        _ = await waitUntil(timeout: 8) { ProjectSpaces.threads(in: space.id).count == 1 }
        controller.refreshProjectDesk()
        window.layoutIfNeeded()
        let heading = try XCTUnwrap(panel.headings.values.first)
        panel.openNewThreadCard()
        window.layoutIfNeeded()
        let card = panel.newThreadCard
        let under = heading.convert(heading.bounds, to: card).intersection(card.bounds)
        XCTAssertGreaterThan(under.height, 20, "the heading is under the card")
        let root = try XCTUnwrap(window.contentView)
        for x in [card.bounds.minX + 6, card.taskField.frame.midX, card.bounds.maxX - 12] {
            for y in [under.minY + 6, under.midY, under.maxY - 6] {
                let point = card.convert(NSPoint(x: x, y: y), to: nil)
                let hit = root.hitTest(root.superview?.convert(point, from: nil) ?? point)
                XCTAssertTrue(hit?.isDescendant(of: card) == true, "(\(x), \(y)) lands on the card, not on \(String(describing: hit))")
                let folded = panel.folded
                driver.clickInWindow(at: point, in: window)
                XCTAssertEqual(panel.folded, folded, "(\(x), \(y)) folds nothing")
            }
        }
        XCTAssertFalse(card.isHidden)
    }

    /// (Play-test, #2353) A project with all the threads it can have refuses one more: the card comes back with the words and the agent.
    func testARefusedThreadGivesItsWordsBack() async throws {
        _ = paneRig()
        let (controller, window, space) = try pageProject("Full site")
        setWindowWidth(window, 1_440)
        _ = try await paneCoordinator(controller, space.id)
        let panel = controller.projectDesk.threadsPanel
        panel.reduceMotion = { true }
        let most = ProjectSpaces.maxThreadsForCoordinator
        addTeardownBlock { MainActor.assumeIsolated { ProjectSpaces.maxThreadsForCoordinator = most } }
        ProjectSpaces.maxThreadsForCoordinator = 0
        let card = panel.newThreadCard
        func start(_ task: String) {
            panel.openNewThreadCard()
            card.taskField.stringValue = task
            card.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: card.taskField))
            card.choose(.claude)
            card.startButton.performClick(nil)
            XCTAssertTrue(card.isHidden, "Start closes the card")
        }
        start("Write the FAQ")
        _ = await waitUntil(timeout: 8) { !card.isHidden }
        XCTAssertFalse(card.isHidden)
        XCTAssertEqual(card.task, "Write the FAQ")
        XCTAssertEqual(card.agent, .claude)
        XCTAssertTrue(card.startButton.isEnabled)
        XCTAssertTrue(ProjectSpaces.threads(in: space.id).isEmpty)

        // Something typed in the card meanwhile stays.
        panel.closeNewThreadCard()
        start("Write the FAQ")
        panel.openNewThreadCard()
        card.taskField.stringValue = "Something else"
        _ = await waitUntil(timeout: 1) { card.task != "Something else" }
        XCTAssertEqual(card.task, "Something else")

        // With room again, the same card starts it.
        ProjectSpaces.maxThreadsForCoordinator = most
        start("Write the FAQ")
        _ = await waitUntil(timeout: 8) { ProjectSpaces.threads(in: space.id).count == 1 }
        XCTAssertEqual(ProjectSpaces.threads(in: space.id).count, 1)
        XCTAssertTrue(card.isHidden)
    }

    func testANewThreadFromPlusStartsUnderWorkingAndSearchFindsIt() async throws {
        let rig = paneRig()
        let (controller, window, space) = try pageProject("Plus site")
        setWindowWidth(window, 1_440)
        _ = try await paneCoordinator(controller, space.id)
        let panel = controller.projectDesk.threadsPanel
        panel.reduceMotion = { true }

        // + opens the card: a task, the agent chip and Start (off until there is a task).
        panel.newThreadButton.performClick(nil)
        let card = panel.newThreadCard
        XCTAssertFalse(card.isHidden)
        XCTAssertEqual(card.taskField.placeholderAttributedString?.string ?? card.taskField.placeholderString, "What should this thread do?")
        XCTAssertFalse(card.startButton.isEnabled)
        card.taskField.stringValue = "Write the FAQ"
        card.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: card.taskField))
        card.choose(.claude)
        XCTAssertTrue(card.startButton.isEnabled)
        card.startButton.performClick(nil)
        _ = await waitUntil(timeout: 8) { ProjectSpaces.threads(in: space.id).count == 1 }
        let thread = try XCTUnwrap(ProjectSpaces.threads(in: space.id).first)
        XCTAssertFalse(thread.startedByCoordinator, "the person's thread, started as start_thread starts one")
        XCTAssertTrue(card.isHidden)
        _ = await waitUntil(timeout: 8) { thread.phase == .running || thread.entries.count >= 1 }
        controller.refreshProjectDesk()
        window.layoutIfNeeded()
        XCTAssertEqual(panel.shownRows.count, 1)
        XCTAssertEqual(panel.rows.first?.accessibilityIdentifier(), "aere.threads.row.0")
        XCTAssertTrue([.working, .review, .idle].contains(panel.shownRows.first?.group), "Working while it runs (the test agent answers at once)")
        _ = rig

        // Search: every word, any field, a flat list with the match underlined; no match says so with Clear.
        ProjectThreadsSearch.debounce = .zero
        addTeardownBlock { MainActor.assumeIsolated { ProjectThreadsSearch.debounce = .milliseconds(120) } }
        panel.setQuery("faq")
        XCTAssertEqual(panel.shownRows.map(\.title), ["t1 · Write the FAQ"])
        XCTAssertEqual(panel.table.view(atColumn: 0, row: 0, makeIfNecessary: true)?.accessibilityIdentifier(), "aere.threads.matches")
        let shown = try XCTUnwrap(panel.rows.first)
        XCTAssertFalse(shown.highlightedTitleRanges.isEmpty, "the match is underlined")
        panel.setQuery("zebra")
        XCTAssertEqual(panel.noMatchView?.line, "Nothing matches “zebra”.")
        panel.noMatchView?.clear.performClick(nil)
        XCTAssertEqual(panel.query, "")
        XCTAssertEqual(panel.shownRows.count, 1)

        // (Play-test) Return in the field opens the first match; Esc goes back to the list.
        panel.setQuery("faq")
        XCTAssertTrue(panel.control(panel.search, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
        _ = await waitUntil(timeout: 2) { panel.showsThread }
        XCTAssertEqual(panel.threadBar.titleLabel.stringValue, "Write the FAQ")
        XCTAssertTrue(controller.projectPageEscape())
        _ = await waitUntil(timeout: 2) { !panel.showsThread }
        XCTAssertFalse(panel.showsThread)
        panel.setQuery("")

        // ⌥⌘F focuses search; Esc clears it, then goes back to the composer. ⌥⌘P hides and shows the panel.
        XCTAssertTrue(controller.perform(.searchThreads))
        _ = await waitUntil(timeout: 2) { (window.firstResponder as? NSTextView)?.delegate as? NSTextField === panel.search }
        panel.setQuery("faq")
        XCTAssertTrue(controller.projectPageEscape())
        XCTAssertEqual(panel.query, "")
        XCTAssertTrue(controller.perform(.toggleProjectPanel))
        XCTAssertFalse(controller.projectDesk.panelVisible)
        XCTAssertFalse(AereSettings.shared.defaults.bool(forKey: BrowserWindowController.panelShownKey))
        XCTAssertTrue(controller.perform(.toggleProjectPanel))
        XCTAssertTrue(controller.projectDesk.panelVisible)
        controller.openProjectPage(nil)
        XCTAssertFalse(controller.perform(.toggleProjectPanel), "only on a project's page")
    }

    func testThePanelWidthIsClampedAndKept() async throws {
        _ = paneRig()
        let (controller, window, space) = try pageProject("Width site")
        setWindowWidth(window, 1_440)
        _ = try await paneCoordinator(controller, space.id)
        controller.refreshProjectDesk()
        let desk = controller.projectDesk
        desk.threadsPanel.onWidthChanged?(900)
        XCTAssertEqual(desk.panelWidth, ProjectThreadsPanel.maxWidth)
        desk.threadsPanel.onWidthChanged?(100)
        XCTAssertEqual(desk.panelWidth, ProjectThreadsPanel.minWidth)
        desk.threadsPanel.onWidthChanged?(400)
        window.layoutIfNeeded()
        XCTAssertEqual(desk.threadsPanel.frame.width, 400, accuracy: 1)
        XCTAssertEqual(AereSettings.shared.defaults.double(forKey: BrowserWindowController.panelWidthKey), 400)
    }

    func testFiveHundredThreadsScrollWithReusedRows() async throws {
        _ = paneRig()
        let (controller, window, space) = try pageProject("Busy site")
        setWindowWidth(window, 1_440)
        _ = try await paneCoordinator(controller, space.id)
        controller.refreshProjectDesk()
        let panel = controller.projectDesk.threadsPanel
        let now = Date()
        let rows = (0..<500).map { n -> ProjectThreadsModel.Row in
            var row = ProjectThreadsModel.Row(id: .saved(UUID()), kind: .codex, threadID: "t\(n + 1)", name: "Task number \(n)",
                                              agentName: "Codex", line: "Running npm test in package \(n % 13)",
                                              since: now.addingTimeInterval(TimeInterval(-n * 60)),
                                              group: n % 3 == 0 ? .working : .idle, question: nil, isSelected: false)
            row.pullRequests = n % 5 == 0 ? [.init(number: n, url: nil)] : []
            return row
        }
        let start = Date()
        panel.apply(ProjectThreadsModel(rows: rows))
        window.layoutIfNeeded()
        XCTAssertLessThan(Date().timeIntervalSince(start), 2, "500 rows apply quickly (a generous bound: shared machine)")
        XCTAssertEqual(panel.shownRows.count, 167 + ProjectThreadsPanel.shortCount, "a long quiet group is short at first")
        panel.showAll(.idle)
        window.layoutIfNeeded()
        XCTAssertEqual(panel.shownRows.count, 500)
        XCTAssertEqual(panel.headings[.working]?.accessibilityValue() as? String, "167")
        XCTAssertEqual(panel.headings[.idle]?.accessibilityValue() as? String, "333")
        XCTAssertEqual(panel.shownRows.first?.threadID, "t1", "newest change first")
        func made() -> Int {
            (0..<panel.table.numberOfRows).filter { panel.table.view(atColumn: 0, row: $0, makeIfNecessary: false) != nil }.count
        }
        XCTAssertLessThan(made(), 60, "only the visible rows have views (\(made()))")
        let scrollStart = Date()
        for step in stride(from: 0, to: 500, by: 25) {
            panel.table.scrollRowToVisible(min(step + 2, panel.table.numberOfRows - 1))
            window.layoutIfNeeded()
        }
        XCTAssertLessThan(Date().timeIntervalSince(scrollStart), 5, "scrolling the whole list")
        let visible = panel.table.rows(in: panel.table.visibleRect)
        XCTAssertGreaterThan(NSMaxRange(visible), panel.table.numberOfRows - 30, "it reached the end")
        XCTAssertLessThan(made(), 60, "rows are reused while scrolling")
        let search = Date()
        panel.setQuery("package 7")
        XCTAssertLessThan(Date().timeIntervalSince(search), 0.5)
        let words = ProjectThreadsSearch.words("package 7")
        XCTAssertEqual(panel.shownRows.count, rows.filter { ProjectThreadsSearch.matches($0.searchText, words: words) }.count)
    }

    /// (Review M2) Each project keeps its search query and tab while the window moves between projects; closing the page
    /// forgets them.
    func testEachProjectKeepsItsQueryAndTabUntilThePageCloses() async throws {
        _ = paneRig()
        let (controller, window, space) = try pageProject("First site")
        setWindowWidth(window, 1_440)
        let second = AereProjects.create(name: "Second site", icon: .stamp(.leaf, .moss), folders: [], coordinator: nil,
                                         profileID: controller.currentSpace.profileID, id: UUID())
        addTeardownBlock { MainActor.assumeIsolated { paneRemoveProject(controller, second.id) } }
        _ = try await paneCoordinator(controller, space.id)
        controller.refreshProjectDesk()
        let panel = controller.projectDesk.threadsPanel
        panel.setQuery("faq")

        _ = try await paneCoordinator(controller, second.id)
        controller.refreshProjectDesk()
        XCTAssertEqual(panel.query, "", "another project starts empty")
        panel.select(.context)

        _ = try await paneCoordinator(controller, space.id)
        controller.refreshProjectDesk()
        XCTAssertEqual(panel.query, "faq", "the first project's query is back")
        XCTAssertEqual(panel.tab, .threads)
        _ = try await paneCoordinator(controller, second.id)
        controller.refreshProjectDesk()
        XCTAssertEqual(panel.tab, .context, "and the second's tab")

        controller.openProjectPage(nil)
        controller.refreshProjectDesk()
        _ = try await paneCoordinator(controller, space.id)
        controller.refreshProjectDesk()
        XCTAssertEqual(panel.query, "", "closing the page forgot it")
    }

    // MARK: Context

    func testTheContextTabShowsWhatTheProjectHasAndItsSettingsTheRest() async throws {
        _ = paneRig()
        let (controller, window, space) = try pageProject("Context site", folder: false)
        setWindowWidth(window, 1_440)
        _ = try await paneCoordinator(controller, space.id)
        controller.showProjectContext()
        controller.refreshProjectDesk()
        window.layoutIfNeeded()
        let context = controller.projectDesk.threadsPanel.context
        XCTAssertFalse(context.isHidden)
        for id in ["aere.context.instructions", "aere.context.marketplace", "aere.context.add", "aere.context.search", "aere.context.filter"] {
            XCTAssertNotNil(driver.findView(identifier: id, in: window), id)
        }
        XCTAssertEqual(context.emptyLine, "No folders or notes yet.")
        XCTAssertTrue(context.tiles.isEmpty)

        // The instructions open the settings; each page has its own.
        press("aere.context.instructions", in: window)
        let settings = try XCTUnwrap(controller.projectSettingsCard)
        XCTAssertEqual(settings.section, .general)
        XCTAssertEqual(settings.nameBlock.nameBox.field.stringValue, "Context site")
        XCTAssertTrue(settings.aboutText.contains("0 threads"), settings.aboutText)
        await paneSnapshot(window, "project-settings-general-light")
        await paneSnapshot(window, "project-settings-general-dark")
        for (section, line) in [(ProjectSettingsCard.Section.memory, "No notes yet."), (.kit, "No tools or skills yet."), (.folders, "No folders yet."),
                                (.allowed, "Threads ask before they act.")] {
            press("aere.projectSettings.tab.\(section.rawValue)", in: window)
            XCTAssertEqual(settings.section, section)
            let shown = [settings.noMemoryLine, settings.noKitLine, settings.noFoldersLine, settings.noAllowedLine]
            XCTAssertTrue(shown.contains(line), "\(section): \(shown)")
        }
        // A name that is typed stays when the settings close with ×.
        press("aere.projectSettings.tab.general", in: window)
        XCTAssertTrue(window.makeFirstResponder(settings.nameBlock.nameBox.field))
        driver.typeText("Context site 1", into: settings.nameBlock.nameBox.field)
        press("aere.projectSettings.close", in: window)
        XCTAssertNil(controller.rootView.overlay)
        XCTAssertEqual(AereProjects.project(space.id)?.name, "Context site 1")
        let again = showProjectSettings(controller, window, at: .general)
        let renamed = try XCTUnwrap(again.card)
        // Its name, typed over; the switch for its notifications.
        press("aere.projectSettings.tab.general", in: window)
        XCTAssertTrue(window.makeFirstResponder(renamed.nameBlock.nameBox.field))
        driver.typeText("Context site 2", into: renamed.nameBlock.nameBox.field)
        XCTAssertTrue(window.makeFirstResponder(nil))
        XCTAssertEqual(AereProjects.project(space.id)?.name, "Context site 2")
        press("aere.projectSettings.notifications", in: window)
        XCTAssertTrue(ProjectSpaces.isMuted(space.id))
        press("aere.projectSettings.close", in: window)
        XCTAssertNil(controller.rootView.overlay)

        // + ▸ Folder…
        let folder = try makePlainFolder("context-docs")
        BrowserWindowController.testPickedFolders = { [folder] }
        try press("aere.context.add.folder", in: context.addMenu())
        _ = await waitUntil(timeout: 5) { AereProjects.project(space.id)?.folders.count == 1 }
        controller.refreshProjectDesk()
        window.layoutIfNeeded()
        XCTAssertEqual(context.listRows.count, 1)
        XCTAssertNil(context.emptyLine)
        let line = try XCTUnwrap(context.listRows.first)
        XCTAssertEqual(line.accessibilityLabel(), folder.lastPathComponent)
        XCTAssertEqual(try rightClickMenu(on: line).items.last?.title, "Remove from Project")
        await paneSnapshot(window, "agent-experience-a-context-light")
        await paneSnapshot(window, "agent-experience-a-context-dark")
        // Its own page in the settings says how threads work in it.
        let folders = showProjectSettings(controller, window, at: .folders)
        XCTAssertEqual(folders.folderRows.count, 1)
        XCTAssertNotNil(driver.findView(identifier: "aere.context.folder.0", in: window))
        XCTAssertEqual(folders.folderRows[0].menu().items.last?.title, "Remove from Project")
    }

    /// The Context tab's search, filter and order, and a tile that needs the person.
    func testTheContextTabFindsFiltersAndSorts() async throws {
        _ = paneRig()
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("context-find-\(UUID().uuidString)", isDirectory: true)
        ProjectKit.folderOverride = base.appendingPathComponent("Kits", isDirectory: true)
        ProjectKit.keys = InMemoryProjectToolKeyStore()
        ProjectMemoryTool.folderOverride = base.appendingPathComponent("Memory", isDirectory: true)
        addTeardownBlock {
            MainActor.assumeIsolated {
                ProjectKit.resetForTests()
                ProjectMemoryTool.folderOverride = nil
                ProjectMemoryTool.resetForTests()
            }
            try? FileManager.default.removeItem(at: base)
        }
        let (controller, window, space) = try pageProject("Find site", folder: false)
        setWindowWidth(window, 1_440)
        let folder = try makePlainFolder("zebra-docs")
        AereProjects.edit(space.id) { $0.folders.append(self.paneFolder(folder)) }
        var broken = ProjectTool(name: "Calendar", target: "npx calendar")
        broken.problem = "It stopped right after it started."
        _ = await ProjectKit.save(broken, keys: [:], in: space.id)
        _ = await ProjectKit.save(ProjectTool(name: "Tickets", target: "npx tickets"), keys: [:], in: space.id)
        _ = try ProjectMemoryStore.create("answers.md", text: "---\nname: Answers\ndescription: Keep them short\n---\nShort.\n",
                                          by: ProjectMemoryAuthor(label: "coordinator", agent: "Claude Code"), in: ProjectMemoryTool.folder(for: space.id)).get()
        ProjectMemoryTool.changed(space.id)
        _ = try await paneCoordinator(controller, space.id)
        controller.showProjectContext()
        controller.refreshProjectDesk()
        window.layoutIfNeeded()
        let context = controller.projectDesk.threadsPanel.context
        func tiles() -> [String?] { context.tiles.map { $0.accessibilityLabel() } }
        func lines() -> [String?] { context.listRows.map { $0.accessibilityLabel() } }
        XCTAssertEqual(tiles(), ["Calendar", "Tickets"])
        XCTAssertEqual(Set(lines()), ["Answers", folder.lastPathComponent], "never the index")
        XCTAssertFalse(context.marketTile.isHidden)

        // By name, and what is picked.
        press("aere.context.sort.name", in: window)
        XCTAssertEqual(lines(), ["Answers", folder.lastPathComponent])
        try press("aere.context.filter.notes", in: context.filterMenu())
        XCTAssertEqual(tiles(), [])
        XCTAssertEqual(lines(), ["Answers"])
        XCTAssertTrue(context.instructions.isHidden)
        try press("aere.context.filter.everything", in: context.filterMenu())

        // Search looks through all of them; Esc ends it.
        press("aere.context.search", in: window)
        driver.typeText("tick", into: context.searchBox.field)
        XCTAssertEqual(tiles(), ["Tickets"])
        XCTAssertEqual(lines(), [])
        XCTAssertTrue(context.marketTile.isHidden)
        XCTAssertTrue(context.escapeInSearch())
        XCTAssertEqual(tiles(), ["Calendar", "Tickets"])

        // One that doesn't work leads to its row, which says why.
        XCTAssertTrue(context.tiles[0].accessibilityPerformPress())
        let settings = try XCTUnwrap(controller.projectSettingsCard)
        XCTAssertEqual(settings.section, .kit)
        XCTAssertEqual(settings.toolRows.first?.item.hasProblem, true)
        controller.dismissOverlay()
        // One that works opens; closed again, nothing is behind it. Opened from the settings, they are.
        XCTAssertTrue(context.tiles[1].accessibilityPerformPress())
        XCTAssertTrue(controller.rootView.overlay?.card is ProjectToolCard)
        controller.dismissOverlay()
        XCTAssertNil(controller.rootView.overlay)
        let kit = showProjectSettings(controller, window, at: .kit)
        XCTAssertTrue(kit.toolRows[1].accessibilityPerformPress())
        XCTAssertTrue(controller.rootView.overlay?.card is ProjectToolCard)
        controller.dismissOverlay()
        XCTAssertEqual(kit.card?.section, .kit, "back where it was opened")
        controller.dismissOverlay()

        // The keyboard: → and ← go along the tiles; ⌫ takes one away, and the keyboard is on the one that took its place, not back in
        // the chat, which starts again without the tool.
        window.layoutIfNeeded()
        XCTAssertTrue(window.makeFirstResponder(context.tiles[0]))
        driver.pressKey("\u{F703}", keyCode: 124, in: window)
        XCTAssertTrue(window.firstResponder === context.tiles[1])
        driver.pressKey("\u{F702}", keyCode: 123, in: window)
        XCTAssertTrue(window.firstResponder === context.tiles[0])
        driver.pressKey("\u{7F}", keyCode: 51, in: window)
        XCTAssertEqual(tiles(), ["Tickets"])
        XCTAssertTrue(window.firstResponder === context.tiles[0], "\(String(describing: window.firstResponder))")

        // The time has room when it gets longer.
        let row = context.listRows[0], shown = row.whenLabel
        shown.frame.size.width = 1
        row.showTime()
        window.layoutIfNeeded()
        XCTAssertGreaterThanOrEqual(shown.frame.width, shown.attributedStringValue.size().width)
    }

    /// (Project memory, part 2) Memory in the project's settings: what an agent saved shows with who saved it; the person writes a
    /// note (theirs, as a rule), opens and changes it, deletes one with Undo and puts back an earlier version.
    func testTheMemorySectionShowsNotesAndThePersonManagesThem() async throws {
        _ = paneRig()
        let memory = FileManager.default.temporaryDirectory.appendingPathComponent("memory-page-\(UUID().uuidString)", isDirectory: true)
        ProjectMemoryTool.folderOverride = memory
        addTeardownBlock {
            MainActor.assumeIsolated {
                ProjectMemoryTool.folderOverride = nil
                ProjectMemoryTool.resetForTests()
            }
            try? FileManager.default.removeItem(at: memory)
        }
        let (controller, window, space) = try pageProject("Memory site", folder: false)
        setWindowWidth(window, 1_440)
        _ = try await paneCoordinator(controller, space.id)
        let context = showProjectSettings(controller, window, at: .memory)
        XCTAssertEqual(context.card?.noMemoryLine, "No notes yet.")
        XCTAssertNil(driver.findView(identifier: "aere.context.memory.forget", in: window).flatMap { $0.isHiddenOrHasHiddenAncestor ? nil : $0 })

        // An agent's note: the index and the note, signed.
        let root = ProjectMemoryTool.folder(for: space.id)
        let agent = ProjectMemoryAuthor(label: "coordinator", agent: "Claude Code")
        _ = try ProjectMemoryStore.create("prefs.md", text: "---\nname: Preferences\ndescription: How the person likes answers\n---\nShort answers.\n",
                                          by: agent, in: root).get()
        ProjectMemoryTool.changed(space.id)
        controller.refreshProjectDesk()
        window.layoutIfNeeded()
        XCTAssertEqual(context.memoryRows.map(\.item.name), ["Index", "Preferences"])
        XCTAssertTrue(context.memoryRows[1].item.line.hasPrefix("Saved by coordinator (Claude Code)"), context.memoryRows[1].item.line)
        XCTAssertEqual(context.card?.forgetMemoryButton.isHiddenOrHasHiddenAncestor, false)
        XCTAssertNil(context.memoryRows[0].menu().items.first { $0.title == "Delete Note" }, "the index can't be deleted")
        XCTAssertEqual(context.memoryRows[1].menu().items.last?.title, "Delete Note")

        // New Note: the person's rule.
        press("aere.context.memory.new", in: window)
        let card = try XCTUnwrap(controller.rootView.overlay?.card as? ProjectMemoryEditorCard)
        card.nameBox.field.stringValue = "Code review"
        card.descriptionBox.field.stringValue = "Every PR is reviewed before it merges"
        card.bodyBox.text = "An independent review agent checks every PR."
        card.ruleToggle.isOn = true
        card.saveClicked()
        XCTAssertEqual(context.card?.section, .memory, "saved, and back in the settings")
        controller.refreshProjectDesk()
        let rule = try XCTUnwrap(ProjectMemoryStore.note("code-review.md", in: root)?.note)
        XCTAssertTrue(rule.isRule)
        XCTAssertEqual(rule.by, .person)
        XCTAssertTrue(ProjectMemoryStore.read("MEMORY.md", in: root)?.contains("(code-review.md)") ?? false, "its index line")
        XCTAssertTrue(context.memoryRows.contains { $0.item.name == "Code review" && $0.item.isRule && $0.item.line.hasPrefix("Your rule") })

        // A second note on the same subject is refused in the card, which stays.
        press("aere.context.memory.new", in: window)
        let twice = try XCTUnwrap(controller.rootView.overlay?.card as? ProjectMemoryEditorCard)
        twice.nameBox.field.stringValue = "Preferences"
        twice.descriptionBox.field.stringValue = "Something else"
        twice.saveClicked()
        XCTAssertTrue(twice.errorLabel.stringValue.contains("\u{201C}Preferences\u{201D}"), twice.errorLabel.stringValue)
        XCTAssertTrue(controller.rootView.overlay?.card === twice)
        controller.dismissOverlay()

        // Open and change the agent's note: now signed by the person, the old text kept.
        controller.editProjectNote("prefs.md")
        let edit = try XCTUnwrap(controller.rootView.overlay?.card as? ProjectMemoryEditorCard)
        XCTAssertEqual(edit.bodyBox.text, "Short answers.\n")
        edit.bodyBox.text = "Short answers, dates as dates.\n"
        edit.saveClicked()
        XCTAssertEqual(ProjectMemoryStore.note("prefs.md", in: root)?.note.by, .person)
        XCTAssertEqual(controller.projectNoteVersions("prefs.md").count, 1)
        // (Mac run) The kept version names who wrote that text, not who replaced it.
        XCTAssertTrue(controller.projectNoteVersions("prefs.md")[0].title.hasPrefix("As saved by "), controller.projectNoteVersions("prefs.md")[0].title)

        // (Mac run) VoiceOver: the row is one element (its × shows on hover), so press opens it and its menu is its actions.
        controller.refreshProjectDesk()
        let spoken = try XCTUnwrap(context.memoryRows.first { $0.item.file == "prefs.md" })
        XCTAssertEqual(spoken.accessibilityCustomActions()?.map(\.name).contains("Delete Note"), true)
        XCTAssertEqual(spoken.accessibilityCustomActions()?.contains { $0.name.hasPrefix("Put Back an Earlier Version: As saved by ") }, true)
        XCTAssertTrue(spoken.accessibilityPerformPress())
        XCTAssertTrue(controller.rootView.overlay?.card is ProjectMemoryEditorCard, "press opens the note")
        controller.dismissOverlay()
        let ruleRow = try XCTUnwrap(context.memoryRows.first { $0.item.file == "code-review.md" })
        XCTAssertEqual((ruleRow.accessibilityValue() as? String)?.components(separatedBy: "Your rule").count, 2, "said once")

        // Delete with Undo.
        controller.refreshProjectDesk()
        let row = try XCTUnwrap(context.memoryRows.first { $0.item.file == "prefs.md" })
        row.onDelete?()
        XCTAssertNil(ProjectMemoryStore.read("prefs.md", in: root))
        XCTAssertEqual(controller.undoToasts.last?.message, "Deleted “Preferences” from the project’s memory")
        try XCTUnwrap(controller.undoToasts.last).onUndo?()
        XCTAssertEqual(ProjectMemoryStore.read("prefs.md", in: root), ProjectMemoryStore.compose(
            name: "Preferences", description: "How the person likes answers", isRule: false, body: "Short answers, dates as dates.\n"))
        XCTAssertTrue(ProjectMemoryStore.read("MEMORY.md", in: root)?.contains("(prefs.md)") ?? false, "its index line is back")

        // Put back the agent's version.
        let agentsVersion = try XCTUnwrap(controller.projectNoteVersions("prefs.md").last)
        controller.restoreProjectNote("prefs.md", from: agentsVersion.url)
        XCTAssertTrue(ProjectMemoryStore.read("prefs.md", in: root)?.contains("Short answers.\n") ?? false)
        await paneSnapshot(window, "project-memory-context-light")
        await paneSnapshot(window, "project-memory-context-dark")
    }

    /// (Project memory, part 3) Tidy now runs the background tidy (an agent stand-in calling the real MCP tools on the
    /// staged copy); the project's settings say what changed, the coordinator chat gets one quiet line, Undo puts the old
    /// set back, and the person can turn the tidy off for the project.
    func testTheMemorySectionTidiesAndUndoes() async throws {
        _ = paneRig()
        let memory = FileManager.default.temporaryDirectory.appendingPathComponent("memory-tidy-\(UUID().uuidString)", isDirectory: true)
        ProjectMemoryTool.folderOverride = memory
        addTeardownBlock {
            MainActor.assumeIsolated {
                ProjectMemoryTidy.resetForTests()
                ProjectMemoryTool.folderOverride = nil
                ProjectMemoryTool.resetForTests()
            }
            try? FileManager.default.removeItem(at: memory)
        }
        let (controller, window, space) = try pageProject("Tidy site", folder: false)
        setWindowWidth(window, 1_440)
        let coordinator = try await paneCoordinator(controller, space.id)
        let root = ProjectMemoryTool.folder(for: space.id)
        let agent = ProjectMemoryAuthor(label: "coordinator", agent: "Claude Code")
        _ = try ProjectMemoryStore.create("prefs.md", text: "---\nname: Preferences\ndescription: How the person likes answers\n---\nShort answers. Said yesterday.\n",
                                          by: agent, in: root).get()
        ProjectMemoryTool.changed(space.id)
        let context = showProjectSettings(controller, window, at: .memory)
        let settings = try XCTUnwrap(context.card)
        XCTAssertEqual(context.tidyLine?.hasPrefix("Tidies itself in the background after a day and 5 chats"), true, context.tidyLine ?? "none")
        XCTAssertFalse(settings.tidyNowButton.isHidden)
        XCTAssertTrue(settings.undoTidyButton.isHidden)

        ProjectMemoryTidy.agentOverride = { run in
            let result = await ProjectMCPTools.call("memory", arguments: [
                "command": "str_replace", "path": "/memories/prefs.md", "old_str": "Said yesterday.", "new_str": "Said on 2026-12-16.",
            ], session: run.sessionID!)
            return result["isError"] as? Bool != true
        }
        settings.tidyNowButton.performClick(nil)
        let tidied = await waitUntil(timeout: 5) { ProjectMemoryStore.read("prefs.md", in: root)?.contains("2026-12-16") == true }
        XCTAssertTrue(tidied)
        let finished = await waitUntil(timeout: 5) { ProjectMemoryTidy.current == nil }
        XCTAssertTrue(finished)
        controller.refreshProjectDesk()
        window.layoutIfNeeded()
        XCTAssertEqual(context.tidyLine?.hasSuffix(": updated 1 note."), true, context.tidyLine ?? "none")
        XCTAssertFalse(settings.undoTidyButton.isHidden)
        XCTAssertTrue(context.memoryRows.contains { $0.item.name == "Preferences" && $0.item.line.hasPrefix("Tidied in the background") })
        XCTAssertTrue(coordinator.entries.contains { entry in
            if case .notice(let text, false) = entry.kind { text.hasPrefix("Aere tidied this project’s memory in the background: updated 1 note.") } else { false }
        }, "one quiet line in the coordinator chat")
        await paneSnapshot(window, "project-memory-tidied-light")

        // Undo: the old set is back, and the tidied one is an earlier set.
        settings.undoTidyButton.performClick(nil)
        let putBack = await waitUntil(timeout: 5) { ProjectMemoryStore.read("prefs.md", in: root)?.contains("Said yesterday.") == true }
        XCTAssertTrue(putBack)
        let saysPutBack = await waitUntil(timeout: 5) {
            controller.refreshProjectDesk()
            return context.tidyLine?.contains("then put back as it was") == true
        }
        XCTAssertTrue(saysPutBack, context.tidyLine ?? "none")
        XCTAssertEqual(ProjectMemoryTidy.earlierSets(space.id).count, 1)

        // Off for this project: the line says so; Tidy now still works.
        press("aere.context.memory.tidySwitch", in: window)
        window.layoutIfNeeded()
        XCTAssertFalse(ProjectMemoryTidy.isOn(space.id))
        XCTAssertEqual(context.tidyLine?.hasPrefix("The background tidy is off for this project"), true, context.tidyLine ?? "none")
        XCTAssertFalse(settings.tidySwitch.isOn)
        XCTAssertFalse(settings.tidyNowButton.isHidden)
        press("aere.context.memory.tidySwitch", in: window)
        XCTAssertTrue(ProjectMemoryTidy.isOn(space.id))
    }

    // MARK: Narrow windows and archived projects

    func testANarrowWindowOverlaysThePanel() async throws {
        _ = paneRig()
        let (controller, window, space) = try pageProject("Narrow site")
        _ = try await paneCoordinator(controller, space.id)
        controller.refreshProjectDesk()
        let desk = controller.projectDesk
        desk.windowWidthOverride = 1_440
        desk.needsLayout = true
        window.layoutIfNeeded()
        XCTAssertFalse(desk.isNarrow)
        XCTAssertFalse(desk.threadsPanel.isOverlay)
        desk.windowWidthOverride = 1_000
        desk.needsLayout = true
        window.layoutIfNeeded()
        XCTAssertTrue(desk.isNarrow)
        XCTAssertTrue(desk.threadsPanel.isOverlay, "under 1,100 pt the panel lies over the chat")
        XCTAssertEqual(desk.threadsPanel.frame.maxX, desk.bounds.maxX, accuracy: 1)
        // (Play-test) The empty project's stamp, name and composer centre in the part the panel leaves.
        let pane = try XCTUnwrap(controller.agentPaneController.view)
        pane.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(pane.coveredTrailing, 0)
        let composer = desk.convert(pane.composerCard.frame, from: pane)
        XCTAssertLessThanOrEqual(composer.maxX, desk.threadsPanel.frame.minX + 1, "the composer isn't under the panel: \(composer)")
        desk.windowWidthOverride = nil
    }

    func testAnArchivedProjectShowsTheStripAndAnOffComposer() async throws {
        _ = paneRig()
        let (controller, window, space) = try pageProject("Old site")
        _ = try await paneCoordinator(controller, space.id)
        controller.archiveProject(space.id)
        controller.refreshProjectDesk()
        window.layoutIfNeeded()
        let desk = controller.projectDesk
        XCTAssertFalse(desk.archivedStrip.isHidden)
        XCTAssertNotNil(driver.findView(identifier: "aere.project.archivedStrip", in: window))
        let pane = try XCTUnwrap(controller.agentPaneController.view)
        XCTAssertTrue(pane.composerCard.isArchivedOff)
        XCTAssertEqual(pane.composer.placeholder, "This project is archived. Unarchive it to carry on.")
        desk.archivedStrip.unarchiveButton.performClick(nil)
        _ = await waitUntil(timeout: 3) { AereProjects.project(space.id)?.isArchived == false }
        controller.refreshProjectDesk()
        XCTAssertTrue(desk.archivedStrip.isHidden)
        XCTAssertFalse(pane.composerCard.isArchivedOff)
    }

    // MARK: The New project sheet

    func testTheNewProjectSheetIsANameAnIconAndOptionalFolders() throws {
        _ = paneRig()
        let sheet = ProjectSheetController(mode: .new)
        let view = sheet.content
        guard case .stamp(let shape, _) = view.value.icon else { return XCTFail("a stamp") }
        XCTAssertEqual(shape, .star, "a star in a random ink")
        XCTAssertNotNil(view.iconButton.identifier)
        XCTAssertEqual(view.iconButton.identifier?.rawValue, "aere.projectSheet.icon")
        XCTAssertFalse(view.createButton.isEnabled)
        view.setName("2025")
        XCTAssertFalse(view.createButton.isEnabled, "a name needs a letter")
        view.setName("Aere Docs")
        XCTAssertTrue(view.createButton.isEnabled)
        XCTAssertEqual(view.createButton.title, "Create")
        XCTAssertEqual(view.stampButtons.count, 12)
        XCTAssertEqual(view.colorButtons.count, 6)
        view.pick(color: .blue)
        view.pick(shape: .bolt)
        XCTAssertEqual(view.value.icon, .stamp(.bolt, .blue))
        XCTAssertEqual(view.iconButton.icon, .stamp(.bolt, .blue))
        XCTAssertEqual(view.iconPicker.view.usePictureButton.identifier?.rawValue, "aere.projectSheet.usePicture")
        XCTAssertEqual(view.dropZone.identifier?.rawValue, "aere.projectSheet.dropZone")
        XCTAssertNil(view.subviews.first { $0.identifier?.rawValue == "aere.projectSheet.coordinator" }, "no coordinator menu")
    }
}

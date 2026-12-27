@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// Tabs on top: the sidebar lying in two lines across the top (docs/features/tabs-on-top.md). Real input through the window; the
/// numbers behind the lines are `TopTabsUnitTests`.
@MainActor
final class TopTabsE2ETests: AereE2ETestCase {
    override func tearDownWithError() throws {
        AereSettings.shared.setTabsPlace(.left)
        try super.tearDownWithError()
    }

    // MARK: Helpers

    private func row(_ id: UUID, in window: NSWindow) throws -> NSView {
        try XCTUnwrap(rowIfAny(id, in: window), "No row for \(id)")
    }

    private func rowIfAny(_ id: UUID, in window: NSWindow) -> NSView? { driver.findView(identifier: "aere.tabRow.\(id.uuidString)", in: window) }

    private func layout(_ browser: BrowserWindowController) -> String? { browser.rootView.accessibilityValue() as? String }

    private func frame(_ view: NSView, in root: NSView) -> NSRect { view.convert(view.bounds, to: root) }

    private func point(_ view: NSView, at share: CGFloat = 0.5) -> NSPoint {
        view.convert(NSPoint(x: view.bounds.minX + view.bounds.width * share, y: view.bounds.midY), to: nil)
    }

    private func onTop(storage: UUID? = nil, dark: Bool = false) throws -> (NSWindow, BrowserWindowController) {
        let window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", dark ? "Dark" : "Light"])
        AereSettings.shared.setTabsPlace(.top)
        return (window, try browser)
    }

    /// The ids in the line, from left to right, by where they stand.
    private func lineIDs(_ browser: BrowserWindowController) -> [UUID] {
        browser.rootView.layoutSubtreeIfNeeded()
        return browser.rootView.sidebar.top.line.sorted { $0.frame.minX < $1.frame.minX }.compactMap { ($0 as? SidebarDraggable)?.dragItemID }
    }

    // MARK: Tests

    /// Top and back: the same tabs, the page right under them, the page never reloaded; kept across a launch; the way back is the
    /// side there was. Whoever doesn't pick it has the sidebar they had.
    func testTheTabsGoToTheTopAndBack() async throws {
        let storage = UUID()
        var window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try browser
        let first = try await openTabAndWait(fixtureURL("/page-a?title=Alpha")), second = try await openTabAndWait(fixtureURL("/page-a?title=Bravo"))
        var root = browser.rootView
        XCTAssertEqual(layout(browser), "left", "Left is where they are by themselves")
        XCTAssertFalse(root.sidebar.isAcross)
        let sideSidebar = root.sidebar.frame, sideCard = root.container.frame, header = root.header.frame
        let web = try webView(of: second), loads = fixtureServer.requestCount(matchingPath: "/page-a")

        try runCommand("tabs on top", in: browser)
        XCTAssertEqual(AereSettings.shared.tabsPlace, .top)
        XCTAssertEqual(layout(browser), "top")
        root.layoutSubtreeIfNeeded()
        let rowA = try row(first.id, in: window), rowB = try row(second.id, in: window)
        XCTAssertLessThan(frame(rowA, in: root).maxX, frame(rowB, in: root).minX + 1, "The newest is at the right")
        XCTAssertEqual(frame(rowA, in: root).minY, frame(rowB, in: root).minY, accuracy: 0.5)
        XCTAssertGreaterThan(root.container.frame.width, sideCard.width + 200, "The page has the sidebar's width too")
        XCTAssertLessThan(root.container.frame.minY, 100, "…for two lines")
        XCTAssertGreaterThan(frame(rowB, in: root).maxY, root.container.frame.minY, "A tab is joined to the page")
        XCTAssertTrue(try webView(of: second) === web)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/page-a"), loads, "Nothing is loaded again")
        saveSnapshot(window: window, "top-tabs-light")

        // A tab: a click opens it.
        driver.clickInWindow(at: point(rowA), in: window)
        XCTAssertEqual(browser.selectedTabID, first.id)

        window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        root = browser.rootView
        XCTAssertEqual(layout(browser), "top", "Kept across a launch")
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(lineIDs(browser), [first.id, second.id])

        try runCommand("tabs on the left", in: browser)
        XCTAssertEqual(layout(browser), "left")
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(root.sidebar.frame, sideSidebar, "The sidebar there was, to the point")
        XCTAssertEqual(root.container.frame, sideCard)
        XCTAssertEqual(root.header.frame, header)
        XCTAssertGreaterThan(try frame(row(first.id, in: window), in: root).minY, try frame(row(second.id, in: window), in: root).minY, "Newest on top again")

        // From the right and back to the right.
        AereSettings.shared.setTabsPlace(.right)
        XCTAssertEqual(layout(browser), "right")
        AereSettings.shared.setTabsPlace(.top)
        try runCommand("tabs on the right", in: browser)
        XCTAssertEqual(layout(browser), "right")
        XCTAssertFalse(NSApp.isActive)
    }

    /// A link's new tab stands at the right of the tab it came from, and however many come, or however narrow the window gets, the
    /// open tab stays in sight.
    func testALinksTabOpensAtTheRightOfItsTab() async throws {
        let (window, browser) = try onTop()
        let workspace = try workspace, space = browser.currentSpace, top = browser.rootView.sidebar.top
        let first = try await openTabAndWait(fixtureURL("/page-a?title=One")), second = try await openTabAndWait(fixtureURL("/page-a?title=Two"))
        let third = try await openTabAndWait(fixtureURL("/page-a?title=Three"))
        browser.selectTab(id: first.id)
        let link = workspace.openTab(url: fixtureURL("/page-b"), in: space, after: first.id, load: false)
        let another = workspace.openTab(url: fixtureURL("/page-b"), in: space, after: first.id, load: false)
        XCTAssertEqual(lineIDs(browser), [first.id, another.id, link.id, second.id, third.id])
        for _ in 0..<30 { _ = workspace.openTab(url: fixtureURL("/page-b"), in: space, after: first.id, load: false) }
        XCTAssertEqual(Array(lineIDs(browser).prefix(1)), [first.id])
        XCTAssertTrue(top.tabs.overflows)
        func isInSight(_ id: UUID) -> Bool {
            let row = top.line.first { ($0 as? SidebarDraggable)?.dragItemID == id }
            return row.map { $0.visibleRect.width > $0.bounds.width - 1 } ?? false
        }
        browser.selectTab(id: third.id)
        let shown = await waitUntil(timeout: 3) { isInSight(third.id) }
        XCTAssertTrue(shown, "What is opened is brought in")
        for _ in 0..<5 { _ = workspace.openTab(url: fixtureURL("/page-b"), in: space, after: first.id, load: false) }
        let stays = await waitUntil(timeout: 3) { isInSight(third.id) }
        XCTAssertTrue(stays, "The tabs that come don't push it out")
        window.setContentSize(NSSize(width: window.frame.width - 200, height: window.frame.height))
        browser.rootView.layoutSubtreeIfNeeded()
        XCTAssertTrue(isInSight(third.id), "Nor does a narrower window")
    }

    /// Pinned tabs are icons at the start, a folder opens a card, its open tab stands beside it, and everything follows the names,
    /// the closes and the drags as in the sidebar.
    func testPinnedTabsFoldersDragsAndCloses() async throws {
        let (window, browser) = try onTop()
        let workspace = try workspace, space = browser.currentSpace, root = browser.rootView
        var tabs: [BrowserTabHandle] = []
        for name in ["One", "Two", "Three", "Four"] { tabs.append(try await openTabAndWait(fixtureURL("/page-a?title=\(name)"))) }
        XCTAssertEqual(lineIDs(browser), tabs.map(\.id))

        // Pinned: an icon at the left of the thin line.
        try chooseMenuItem("aere.menu.pin", for: .item(tabs[0].id), in: browser)
        root.layoutSubtreeIfNeeded()
        let pinned = try row(tabs[0].id, in: window)
        XCTAssertEqual(pinned.frame.width, TopTabs.iconWidth, accuracy: 0.5)
        XCTAssertLessThan(frame(pinned, in: root).maxX, try frame(row(tabs[1].id, in: window), in: root).minX)

        // Two is dragged to the right end: it is then the newest.
        let two = try row(tabs[1].id, in: window), four = try row(tabs[3].id, in: window)
        driver.dragPath(from: point(two), to: point(four, at: 0.85), in: window)
        XCTAssertEqual(lineIDs(browser), [tabs[2].id, tabs[3].id, tabs[1].id])
        XCTAssertEqual(workspace.todayItems(in: space).map(\.id), [tabs[1].id, tabs[3].id, tabs[2].id], "The list and the line are one order")

        // A folder with Three: it is closed and Three isn't in front, so the line has only the folder.
        browser.selectTab(id: tabs[3].id)
        let folder = browser.newFolder(containing: tabs[2].id)
        try workspace.renameFolder(folder.id, to: "Reading")
        root.layoutSubtreeIfNeeded()
        let folderRow = try XCTUnwrap((root.sidebar.pinnedRows + root.sidebar.top.line).first { ($0 as? FolderRowView)?.itemID == folder.id } as? FolderRowView)
        XCTAssertFalse(lineIDs(browser).contains(tabs[2].id))

        driver.clickInWindow(at: point(folderRow), in: window)
        let card = try XCTUnwrap(root.overlay?.card as? TabsCard, "A folder opens a card")
        root.overlay?.layoutSubtreeIfNeeded()
        XCTAssertEqual(card.rows.map(\.entry.id), [tabs[2].id])
        XCTAssertGreaterThan(frame(card, in: root).minY, frame(folderRow, in: root).minY, "Under the folder")
        XCTAssertTrue(root.bounds.contains(frame(card, in: root)))
        saveSnapshot(window: window, "top-tabs-folder-card")
        let inCard = try XCTUnwrap(card.rows.first).view
        driver.clickInWindow(at: point(inCard, at: 0.4), in: window)
        XCTAssertEqual(browser.selectedTabID, tabs[2].id)
        XCTAssertNil(root.overlay, "It goes once a tab is picked")
        root.layoutSubtreeIfNeeded()
        let beside = try row(tabs[2].id, in: window)
        XCTAssertEqual(frame(beside, in: root).minX, frame(folderRow, in: root).maxX, accuracy: TopTabs.gap + 1, "The open one stands beside its folder")

        // ⌃Tab goes along the line, and a tab closed from its menu goes.
        browser.selectTab(id: tabs[3].id)
        XCTAssertTrue(browser.perform(.nextTab))
        XCTAssertEqual(browser.selectedTabID, tabs[1].id, "To the right")
        browser.closeTab(id: tabs[1].id)
        root.layoutSubtreeIfNeeded()
        XCTAssertNil(rowIfAny(tabs[1].id, in: window))
        XCTAssertFalse(NSApp.isActive)
    }

    /// Many tabs scroll with the open one in sight; the number lists them all, and typing finds one.
    func testManyTabsScrollAndTheNumberListsThem() async throws {
        let (window, browser) = try onTop()
        let root = browser.rootView, workspace = try workspace, space = browser.currentSpace
        let first = try await openTabAndWait(fixtureURL("/page-a?title=Findme"))
        for index in 0..<40 { workspace.openTab(url: fixtureURL("/page-b?title=Tab\(index)"), in: space, load: false) }
        root.layoutSubtreeIfNeeded()
        let top = root.sidebar.top
        XCTAssertTrue(top.tabs.overflows)
        XCTAssertFalse(top.countButton.isHidden)
        XCTAssertEqual(top.countButton.accessibilityLabel(), "All Tabs, \(top.line.count)")

        browser.selectTab(id: first.id)
        root.layoutSubtreeIfNeeded()
        let clip = root.sidebar.scrollView.contentView, open = try row(first.id, in: window)
        XCTAssertTrue(clip.bounds.insetBy(dx: -1, dy: -4).contains(open.frame), "The open tab is in sight: \(open.frame) in \(clip.bounds)")
        XCTAssertGreaterThan(top.rightPile.count, 0, "What is further right shows as a pile")
        saveSnapshot(window: window, "top-tabs-many")

        driver.clickInWindow(at: point(top.countButton), in: window)
        let card = try XCTUnwrap(root.overlay?.card as? TabsCard)
        XCTAssertEqual(card.rows.count, workspace.todayItems(in: space).count)
        let field = try XCTUnwrap(driver.findView(identifier: "aere.top.tabsSearch", in: window))
        let text = try XCTUnwrap(field as? NSTextField ?? field.subviews.compactMap { $0 as? NSTextField }.first)
        driver.typeText("findme", into: text)
        XCTAssertEqual(card.rows.map(\.entry.id), [first.id])
        saveSnapshot(window: window, "top-tabs-all")
        browser.dismissOverlay()
        XCTAssertNil(root.overlay)
        XCTAssertFalse(NSApp.isActive)
    }

    /// ⌘S hides both lines; the window's top edge brings them over the page, which stays where it is.
    func testHiddenTheyComeBackAtTheTopEdge() async throws {
        let (window, browser) = try onTop()
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let root = browser.rootView
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "s", modifierFlags: .command, keyCode: 1, in: window))
        XCTAssertEqual(layout(browser), "top collapsed")
        root.layoutSubtreeIfNeeded()
        let card = root.container.frame
        XCTAssertLessThan(card.minY, 20, "The page has the window")
        movePointer(to: NSPoint(x: 3, y: root.bounds.midY), in: browser)
        XCTAssertFalse(root.isSidebarRevealed, "The left edge does nothing")
        movePointer(to: NSPoint(x: root.bounds.midX, y: 3), in: browser)
        XCTAssertTrue(root.isSidebarRevealed)
        XCTAssertEqual(root.sidebar.frame, root.floatingSidebarFrame)
        XCTAssertGreaterThan(root.sidebar.frame.width, root.bounds.width * 0.9)
        XCTAssertLessThan(root.sidebar.frame.maxY, 110)
        XCTAssertEqual(root.container.frame, card, "The page stays where it is")
        saveSnapshot(window: window, "top-tabs-revealed")
        movePointer(to: NSPoint(x: root.bounds.midX, y: root.bounds.midY), in: browser)
        let gone = await waitUntil(timeout: 3) { !root.isSidebarRevealed }
        XCTAssertTrue(gone)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "s", modifierFlags: .command, keyCode: 1, in: window))
        XCTAssertEqual(layout(browser), "top")
        XCTAssertFalse(NSApp.isActive)
    }

    /// Another Space brings its own tabs; the first line stays. Every width keeps everything inside the window and apart, in Light and Dark.
    func testSpacesNarrowWindowsAndDark() async throws {
        for dark in [false, true] {
            let (window, browser) = try onTop(dark: dark)
            let root = browser.rootView, workspace = try workspace
            let here = try await openTabAndWait(fixtureURL("/page-a?title=Here"))
            let work = try workspace.createSpace(name: "Work", theme: .blue)
            let there = workspace.openTab(url: fixtureURL("/page-b?title=There"), in: work, load: false)
            root.layoutSubtreeIfNeeded()
            let pill = root.sidebar.addressPill.frame, home = browser.currentSpace.id
            browser.switchToSpace(work.id, animated: false)
            XCTAssertEqual(lineIDs(browser), [there.id])
            XCTAssertEqual(root.sidebar.addressPill.frame, pill, "The first line is the same in every Space")
            browser.switchToSpace(home, animated: false)
            XCTAssertEqual(lineIDs(browser), [here.id])

            for name in ["Second", "Third"] { _ = try await openTabAndWait(fixtureURL("/page-a?title=\(name)")) }
            let size = window.frame.size
            for width in [size.width, 1000, 880, max(640, window.minSize.width)] {
                window.setContentSize(NSSize(width: width, height: size.height - 40))
                root.layoutSubtreeIfNeeded()
                let sidebar = root.sidebar, top = sidebar.top
                let shown = ([sidebar.addressPill, sidebar.newSpaceButton, sidebar.libraryButton, sidebar.agentButton, sidebar.favoritesGrid,
                              sidebar.extensionsToolbar, sidebar.newTabButton, top.agentsTab, sidebar.scrollView] as [NSView])
                    .filter { !$0.isHidden && $0.frame.width > 0 }
                for (index, view) in shown.enumerated() {
                    XCTAssertGreaterThanOrEqual(view.frame.minX, 0, "\(width) wide: \(view.accessibilityIdentifier())")
                    XCTAssertLessThanOrEqual(view.frame.maxX, sidebar.bounds.width + 0.5, "\(width) wide: \(view.accessibilityIdentifier())")
                    for other in shown[(index + 1)...] {
                        XCTAssertFalse(view.frame.insetBy(dx: 0.5, dy: 0.5).intersects(other.frame.insetBy(dx: 0.5, dy: 0.5)),
                                       "\(width) wide: \(view.accessibilityIdentifier()) over \(other.accessibilityIdentifier())")
                    }
                }
                saveSnapshot(window: window, "top-tabs-\(Int(width))-\(dark ? "dark" : "light")")
            }
        }
        XCTAssertFalse(NSApp.isActive)
    }

    /// What has no room for it in the line happens elsewhere, and nothing is left behind: a pinned tab's name is typed in a card, a
    /// closed pane leaves its split's other one in front, a new Space's dot gets its room, and the open tab is in sight at once.
    func testNamesSplitsNewSpacesAndComingUpWithManyTabs() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser, workspace = try workspace, root = browser.rootView, space = browser.currentSpace
        for index in 0..<40 { workspace.openTab(url: fixtureURL("/page-b?title=Tab\(index)"), in: space, load: false) }
        let a = try await openTabAndWait(fixtureURL("/page-a?title=Alpha")), b = try await openTabAndWait(fixtureURL("/page-a?title=Bravo"))
        AereSettings.shared.setTabsPlace(.top)
        root.layoutSubtreeIfNeeded()
        let clip = root.sidebar.scrollView.contentView
        XCTAssertTrue(root.sidebar.top.tabs.overflows)
        XCTAssertTrue(clip.bounds.insetBy(dx: -1, dy: -4).contains(try row(b.id, in: window).frame), "The open tab is in sight when the tabs come up")

        // A split's pane closed with the pointer in the line: the other pane stays in front.
        try chooseMenuItem("aere.menu.addToSplit", for: .item(a.id), in: browser)
        XCTAssertNotNil(workspace.splitGroup(containing: a.id))
        browser.selectTab(id: a.id)
        browser.closeTab(id: a.id)
        XCTAssertEqual(browser.selectedTabID, b.id)

        try chooseMenuItem("aere.menu.pin", for: .item(b.id), in: browser)
        root.layoutSubtreeIfNeeded()
        browser.beginRenaming(b.id)
        XCTAssertNotNil(root.overlay, "An icon has no room for a name: a card asks")
        XCTAssertFalse((root.sidebar.row(for: b.id) as? TabRowView)?.isRenaming ?? true)
        browser.dismissOverlay()

        let room = root.sidebar.spaceSwitcher.frame.width
        _ = try workspace.createSpace(name: "Work", theme: .blue)
        browser.reloadSidebar()
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(root.sidebar.spaceSwitcher.frame.width, room + TopTabs.dotWidth, accuracy: 0.5)
        XCTAssertTrue(root.sidebar.spaceDots.allSatisfy { $0.frame.width >= TopTabs.dotWidth - 0.5 })
        XCTAssertFalse(NSApp.isActive)
    }

    /// From side to side is what it was before there was a top: whatever is open stays open.
    func testFromSideToSideNothingCloses() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        browser.showProfileSwitcher()
        let overlay = try XCTUnwrap(browser.rootView.overlay)
        AereSettings.shared.setTabsPlace(.right)
        XCTAssertEqual(layout(browser), "right")
        XCTAssertTrue(browser.rootView.overlay === overlay)
        AereSettings.shared.setTabsPlace(.left)
        XCTAssertTrue(browser.rootView.overlay === overlay)
        browser.dismissOverlay()
        XCTAssertFalse(NSApp.isActive)
    }
}

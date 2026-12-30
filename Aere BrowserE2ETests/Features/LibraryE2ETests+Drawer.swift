@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (2026-12-14) The Library drawer: the footer's always-there shelf button leads to it and closes it (and ⇧⌘L), the five
/// sections switch from the rail, closing animates and only then takes the drawer away (back arrow, Esc, the button
/// again), a finished download opens with a click and shows in Finder, History lists the tabs put away (Restore brings
/// one back to its Space) and the pages visited (a click opens one), the + card's Downloads / Archived Tabs open their
/// sections, and a private window lists Downloads only. Fixture server only; Finder and apps are never opened.
@MainActor
extension LibraryE2ETests {
    private func drawerSection(_ section: LibrarySection, in window: NSWindow) {
        XCTAssertTrue(driver.pressElement(identifier: "aere.library.section.\(section.rawValue)", in: window), section.title)
        window.layoutIfNeeded()
    }

    /// A finished download of the fixture's sample file.
    private func finishedDownload(in browser: BrowserWindowController) async throws -> DownloadItem {
        let downloads = browser.engine.downloads
        browser.openTab(url: fixtureURL("/download/sample.txt"))
        let finished = await waitUntil { downloads.items.first { $0.filename == "aere-sample.txt" }?.status == .finished }
        XCTAssertTrue(finished)
        return try XCTUnwrap(downloads.items.first { $0.filename == "aere-sample.txt" })
    }

    // MARK: Footer button, rail, close

    func testFooterButtonOpensTheDrawerSectionsSwitchAndEveryCloseAnimates() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let sidebar = browser.rootView.sidebar

        // The footer: Library is always there, just left of +, with nothing downloading.
        let button = try XCTUnwrap(driver.findView(identifier: "aere.sidebar.libraryButton", in: window) as? DownloadsActivityButton)
        XCTAssertFalse(button.isHidden, "Always shown")
        XCTAssertEqual(button.accessibilityLabel(), "Downloads and Library")
        XCTAssertEqual(button.activity, .idle)
        XCTAssertLessThanOrEqual(button.frame.maxX, sidebar.newSpaceButton.frame.minX + 0.5, "Left of +")
        XCTAssertEqual(button.frame.midY, sidebar.newSpaceButton.frame.midY, accuracy: 1, "On the footer's one line")
        XCTAssertNil(driver.findView(identifier: "aere.downloadsButton", in: window), "The old Downloads button is gone")

        // The button opens the newest downloads, and their last row the drawer, at the window's edge.
        XCTAssertTrue(driver.pressElement(identifier: "aere.sidebar.libraryButton", in: window))
        XCTAssertNil(browser.libraryCard)
        XCTAssertTrue(driver.pressElement(identifier: "aere.downloadsMenu.library", in: window))
        let card = try XCTUnwrap(browser.libraryCard)
        window.layoutIfNeeded()
        let face = card.convert(card.bounds, to: nil)
        XCTAssertEqual(face.minX, 0, accuracy: 1, "At the window's left edge")
        XCTAssertEqual(face.width, LibraryCard.width, accuracy: 1)
        XCTAssertNil(driver.findView(identifier: "aere.library.section.spaces", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.library.close", in: window))
        XCTAssertEqual(card.railTabs.map(\.section), [.downloads, .history, .readingList, .highlights, .notes, .easels, .captures, .artifacts])

        // Every section from the rail: its title, subtitle and search placeholder follow.
        for section in LibrarySection.allCases {
            drawerSection(section, in: window)
            XCTAssertEqual(card.section, section)
            XCTAssertEqual(card.titleLabel.stringValue, section.title)
            XCTAssertEqual(card.searchBox.field.placeholderAttributedString?.string, "Search \(section.title)…")
            XCTAssertEqual(card.railTabs.filter(\.isChosen).map(\.section), [section], "One chosen section")
            XCTAssertEqual((driver.findView(identifier: "aere.library.historyFilter", in: window)?.isHidden) ?? true,
                           section != .history, "The filter only on History")
            XCTAssertEqual(driver.findView(identifier: "aere.library.openDownloadsFolder", in: window)?.isHidden ?? true,
                           section != .downloads, "Open folder only on Downloads")
        }
        drawerSection(.downloads, in: window)

        // The button again closes it.
        XCTAssertTrue(driver.pressElement(identifier: "aere.sidebar.libraryButton", in: window))
        XCTAssertNil(browser.libraryCard, "The shelf button closes it")

        // With motion: every way of closing animates first, and the drawer leaves only when its exit ends.
        AereMotion.durationOverride = 0.4
        AereMotion.holdsClock = true
        let closes: [(String, () -> Void)] = [
            ("back arrow", { XCTAssertTrue(self.driver.pressElement(identifier: "aere.library.close", in: window)) }),
            ("Esc", { self.driver.pressKey("\u{1b}", keyCode: 53, in: window) }),
            ("⇧⌘L", { XCTAssertTrue(self.driver.sendKeyEquivalent(characters: "l", modifierFlags: [.command, .shift], in: window)) }),
            ("shelf button", { XCTAssertTrue(self.driver.pressElement(identifier: "aere.sidebar.libraryButton", in: window)) }),
        ]
        for (name, close) in closes {
            browser.showLibrary()
            let open = try XCTUnwrap(browser.libraryCard, name)
            XCTAssertEqual(open.lastMotion, .in, "\(name): the entrance plays")
            AereMotion.finishAll()
            if name == "Esc" { window.makeFirstResponder(open.searchBox.field) }
            close()
            XCTAssertNil(browser.libraryCard, "\(name): closed at once for queries")
            XCTAssertEqual(open.lastMotion, .out, "\(name): the exit plays")
            XCTAssertTrue(open.isMoving, "\(name): still leaving")
            XCTAssertNotNil(open.window, "\(name): never vanishes mid-exit")
            AereMotion.finishAll()
            XCTAssertNil(open.window, "\(name): gone when the exit ends")
            XCTAssertNil(browser.rootView.overlay, name)
            XCTAssertEqual(browser.rootView.sidebar.frame.minX, BrowserRootView.bezelThickness, accuracy: 0.5, "\(name): the sidebar is back")
        }
        XCTAssertEqual(AereMotion.activeCount, 0, "An idle drawer runs nothing")

        // Switching sections draws the loop round the new one and the rows rise again.
        browser.showLibrary()
        let switching = try XCTUnwrap(browser.libraryCard)
        AereMotion.finishAll()
        let switches = switching.switchesPlayed
        drawerSection(.notes, in: window)
        XCTAssertEqual(switching.switchesPlayed, switches + 1)
        AereMotion.finishAll()
        XCTAssertEqual(AereMotion.activeCount, 0)
        browser.dismissOverlay()
        AereMotion.finishAll()

        // Reduce Motion: cross-fades only.
        AereSettings.shared.setAlwaysReduceMotion(true)
        defer { AereSettings.shared.setAlwaysReduceMotion(false) }
        browser.showLibrary()
        let reduced = try XCTUnwrap(browser.libraryCard)
        XCTAssertEqual(reduced.lastMotion, .reducedIn)
        XCTAssertEqual(browser.rootView.libraryPush.place, 1, "Pushed aside at once under Reduce Motion, only a fade")
        AereMotion.finishAll()
        browser.dismissOverlay()
        XCTAssertEqual(reduced.lastMotion, .reducedOut)
        AereMotion.finishAll()
        XCTAssertNil(reduced.window)
    }

    // MARK: Downloads

    func testAFinishedDownloadOpensWithAClickShowsInFinderAndDragsOut() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let downloads = browser.engine.downloads
        let item = try await finishedDownload(in: browser)
        let button = try XCTUnwrap(driver.findView(identifier: "aere.sidebar.libraryButton", in: window) as? DownloadsActivityButton)
        let unseen = await waitUntil { if case .unseen = button.activity { true } else { false } }
        XCTAssertTrue(unseen, "The red dot waits on the Library button: \(button.activity)")

        // + ▸ Downloads opens the drawer on Downloads; seeing the file there takes the dot away.
        XCTAssertTrue(driver.pressElement(identifier: "aere.newSpaceButton", in: window)
                      && driver.pressElement(identifier: "aere.menu.downloads", in: window), "+ ▸ Downloads")
        let card = try XCTUnwrap(browser.libraryCard)
        XCTAssertEqual(card.section, .downloads)
        let seen = await waitUntil { button.activity == .idle }
        XCTAssertTrue(seen, "Seen in the drawer: \(button.activity)")
        XCTAssertNotNil(driver.findView(identifier: "aere.library.header.today", in: window), "Grouped under Today")
        let row = try XCTUnwrap(driver.findView(identifier: "aere.libraryRow.downloads.\(item.id.uuidString)", in: window) as? LibraryRowView)
        XCTAssertTrue(row.detailLabel.stringValue.contains("Done"), row.detailLabel.stringValue)
        XCTAssertTrue(row.detailLabel.stringValue.contains("KB") || row.detailLabel.stringValue.contains("bytes"),
                      "The size: \(row.detailLabel.stringValue)")
        XCTAssertEqual(row.accessibilityValue() as? String, "Finished")
        XCTAssertTrue(row.subviews.contains { $0 is FileTypeTagView }, "A file-type tag")

        // A real click on the row opens the file with its app (recorded under tests), like Chrome.
        let point = row.convert(NSPoint(x: 90, y: row.bounds.midY), to: nil)
        driver.clickInWindow(at: point, in: window)
        XCTAssertEqual(downloads.openedURLs.last?.lastPathComponent, "aere-sample.txt", "Clicking a finished download opens it")
        XCTAssertNotNil(browser.libraryCard, "Opening a file keeps the drawer open")

        // The folder button shows it in Finder.
        XCTAssertTrue(driver.pressElement(identifier: "aere.libraryRevealButton.downloads.\(item.id.uuidString)", in: window))
        XCTAssertEqual(downloads.revealedURLs.last?.lastPathComponent, "aere-sample.txt")

        // Right-click. One command keeps the file; the last does what × and ⌫ do.
        let menu = try XCTUnwrap(DownloadRows.menu(item, actions: card.actions))
        XCTAssertEqual(menu.items.filter { !$0.isSeparatorItem }.map(\.title),
                       ["Open", "Show in Finder", "Copy Download Link", "Remove from List Only", "Move to Trash"])
        XCTAssertTrue(menu.items.filter { !$0.isSeparatorItem }.allSatisfy(\.isEnabled))
        XCTAssertNotNil(row.menu(for: NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                         clickCount: 1, pressure: 1)!))

        // It drags out as the file: the dragging item the row hands AppKit carries the file's URL, and a drag
        // operation outside the app is a copy. (A real session is never started here: it waits for a mouse-up.)
        let file = try XCTUnwrap(row.dragFileURL)
        XCTAssertEqual(file.lastPathComponent, "aere-sample.txt")
        let dragged = row.fileDraggingItem(file)
        XCTAssertEqual((dragged.item as? NSURL) as URL?, file, "The drag carries the file")
        XCTAssertFalse(dragged.draggingFrame.isEmpty)

        // The footer: Open folder.
        XCTAssertTrue(driver.pressElement(identifier: "aere.library.openDownloadsFolder", in: window))
        XCTAssertEqual(downloads.folderOpenCount, 1, "Open folder (recorded, Finder never opens)")
        saveSnapshot(window: window, "library-drawer-downloads-light")
        browser.dismissOverlay()
        AereMotion.finishAll()
    }

    func testARunningDownloadIsNotClickableAndWearsItsProgress() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let downloads = browser.engine.downloads
        browser.openTab(url: fixtureURL("/download/slow-large.bin"))
        let started = await waitUntil { downloads.items.contains { $0.filename == "slow-large.bin" && $0.progress > 0.02 } }
        XCTAssertTrue(started)
        let slow = try XCTUnwrap(downloads.items.first { $0.filename == "slow-large.bin" })
        let button = try XCTUnwrap(driver.findView(identifier: "aere.sidebar.libraryButton", in: window) as? DownloadsActivityButton)
        XCTAssertTrue(button.activity.isDownloading, "The shelf button wears the progress ring")
        browser.showDownloads()
        let card = try XCTUnwrap(browser.libraryCard)
        XCTAssertEqual(card.section, .downloads)
        let row = try XCTUnwrap(driver.findView(identifier: "aere.libraryRow.downloads.\(slow.id.uuidString)", in: window) as? LibraryRowView)
        XCTAssertTrue(row.isInert, "A running download isn't clickable")
        XCTAssertNotNil(row.progressLine, "…and draws its red progress line")
        XCTAssertNil(row.dragFileURL)
        let point = row.convert(NSPoint(x: 90, y: row.bounds.midY), to: nil)
        driver.clickInWindow(at: point, in: window)
        XCTAssertTrue(downloads.openedURLs.isEmpty, "Nothing opens")

        // (Review) Progress updates the rows in place: a finished row keeps its view while the other runs, and a
        // click on it opens the file (the list used to be rebuilt on every tick).
        browser.openTab(url: fixtureURL("/download/sample.txt"))
        let small = await waitUntil { downloads.items.first { $0.filename == "aere-sample.txt" }?.status == .finished }
        XCTAssertTrue(small)
        let done = try XCTUnwrap(downloads.items.first { $0.filename == "aere-sample.txt" })
        // Finishing rebuilds the list once, a turn after the status changes: wait for the finished row itself.
        let listed = await waitUntil {
            (self.driver.findView(identifier: "aere.libraryRow.downloads.\(done.id.uuidString)", in: window) as? LibraryRowView)?.isInert == false
        }
        XCTAssertTrue(listed, "The finished row can be clicked")
        window.layoutIfNeeded()
        let doneRow = try XCTUnwrap(driver.findView(identifier: "aere.libraryRow.downloads.\(done.id.uuidString)", in: window) as? LibraryRowView)
        let runningRow = try XCTUnwrap(driver.findView(identifier: "aere.libraryRow.downloads.\(slow.id.uuidString)", in: window) as? LibraryRowView)
        // A tab that comes or goes has the stored lists read again: the rows of Downloads stay all the same.
        let loads = browser.library.loadCount
        browser.openTab(url: fixtureURL("/page-a"), inBackground: true)
        let readAgain = await waitUntil { browser.library.loadCount > loads }
        XCTAssertTrue(readAgain)
        let before = slow.progress
        let ticked = await waitUntil(timeout: 8) { slow.progress > before + 0.01 }
        XCTAssertTrue(ticked, "The slow download moves on")
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(driver.findView(identifier: "aere.libraryRow.downloads.\(done.id.uuidString)", in: window) === doneRow,
                      "The finished row is the same view after progress ticks")
        XCTAssertTrue(driver.findView(identifier: "aere.libraryRow.downloads.\(slow.id.uuidString)", in: window) === runningRow)
        XCTAssertEqual(runningRow.progressLine ?? 0, max(0, slow.progress), accuracy: 0.05, "Its progress line follows in place")
        driver.clickInWindow(at: doneRow.convert(NSPoint(x: 90, y: doneRow.bounds.midY), to: nil), in: window)
        XCTAssertEqual(downloads.openedURLs.last?.lastPathComponent, "aere-sample.txt", "Clicked while another download runs")
        XCTAssertTrue(driver.pressElement(identifier: "aere.libraryCancelButton.downloads.\(slow.id.uuidString)", in: window))
        XCTAssertEqual(slow.status, .cancelled)
        browser.dismissOverlay()
        AereMotion.finishAll()
    }

    // MARK: History

    func testHistoryListsTabsPutAwayAndPagesVisitedAndRestoreBringsOneBack() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let away = try await openTabAndWait(fixtureURL("/page-a?title=Put%20Away"))
        _ = try await openTabAndWait(fixtureURL("/page-b"))
        let profileID = browser.currentSpace.profileID
        workspace.archive(away.id)
        let archived = await waitUntilAsync { await workspace.archivedTabs(for: profileID).contains { $0.id == away.id } }
        XCTAssertTrue(archived)
        let visited = await waitUntilAsync { await workspace.historyEntries(profileID: profileID).isEmpty == false }
        XCTAssertTrue(visited)

        let loads = browser.library.loadCount
        browser.showLibrary(section: .history)
        let card = try XCTUnwrap(browser.libraryCard)
        _ = await waitUntil(timeout: 5) { browser.library.loadCount > loads }
        window.layoutIfNeeded()
        XCTAssertEqual(card.section, .history)
        XCTAssertNotNil(driver.findView(identifier: "aere.library.header.away", in: window), "Tabs you put away come first")
        let header = try XCTUnwrap(driver.findView(identifier: "aere.library.header.away", in: window))
        XCTAssertEqual(header.accessibilityLabel(), "Tabs you put away · kept 30 days")
        XCTAssertNotNil(driver.findView(identifier: "aere.library.header.day.today", in: window), "Then the days")
        XCTAssertTrue(card.shown.visits.contains { $0.hit.url.path == "/page-b" }, "Pages visited are listed")
        let awayRow = try XCTUnwrap(archivedRow(0, in: window))
        XCTAssertEqual(awayRow.accessibilityLabel(), "Put Away")
        XCTAssertEqual(awayRow.accessibilityValue() as? String, "put away")
        XCTAssertNotNil(awayRow.pill, "A Restore pill")

        // The filter: only the tabs put away, only the pages visited, everything.
        XCTAssertTrue(driver.pressElement(identifier: "aere.library.historyFilter.away", in: window))
        XCTAssertTrue(card.items.allSatisfy { if case .visit = $0 { false } else { true } })
        XCTAssertTrue(driver.pressElement(identifier: "aere.library.historyFilter.visited", in: window))
        XCTAssertTrue(card.items.allSatisfy { if case .archived = $0 { false } else { true } })
        XCTAssertNil(archivedRow(0, in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.library.historyFilter.everything", in: window))
        saveSnapshot(window: window, "library-drawer-history-light")

        // Search filters the section.
        card.setSearch("put away")
        XCTAssertTrue(card.shown.visits.allSatisfy { $0.hit.title.lowercased().contains("put away") })
        XCTAssertEqual(card.shown.archived.map(\.id), [away.id])
        card.setSearch("")

        // Restore: back in its Space, selected.
        XCTAssertTrue(pressArchivedRestore(0, in: window))
        let restored = await waitUntil { workspace.items[away.id] != nil && browser.selectedTabID == away.id }
        XCTAssertTrue(restored, "Restored to its Space and selected")
        XCTAssertNil(browser.libraryCard, "Restoring closes the drawer")
        AereMotion.finishAll()

        // A visited page opens in a new tab.
        browser.showLibrary(section: .history, filter: .visited)
        let again = try XCTUnwrap(browser.libraryCard)
        _ = await waitUntil(timeout: 5) { !again.shown.visits.isEmpty }
        window.layoutIfNeeded()
        let visit = try XCTUnwrap(again.shown.visits.first { $0.hit.url.path == "/page-b" })
        let count = workspace.todayItems(in: browser.currentSpace).count
        let visitRow = try XCTUnwrap(driver.findView(identifier: "aere.libraryRow.history.visit.\(AereTheme.seed(for: visit.hit.url.absoluteString))",
                                                     in: window))
        let point = visitRow.convert(NSPoint(x: 90, y: visitRow.bounds.midY), to: nil)
        driver.clickInWindow(at: point, in: window)
        XCTAssertEqual(workspace.todayItems(in: browser.currentSpace).count, count + 1, "A new tab")
        XCTAssertEqual(browser.selectedTab?.state.url?.path, "/page-b")
        AereMotion.finishAll()
    }

    func testPlusCardArchivedTabsOpensHistoryOnTabsPutAwayAndIncognitoListsDownloadsOnly() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        XCTAssertTrue(driver.pressElement(identifier: "aere.newSpaceButton", in: window)
                      && driver.pressElement(identifier: "aere.menu.archivedTabs", in: window), "+ ▸ Archived Tabs")
        let card = try XCTUnwrap(browser.libraryCard)
        XCTAssertEqual(card.section, .history)
        XCTAssertEqual(card.filter, .away)
        // Asked for Downloads while open: it switches rather than closing.
        browser.showDownloads()
        XCTAssertTrue(browser.libraryCard === card)
        XCTAssertEqual(card.section, .downloads)
        browser.dismissOverlay()
        AereMotion.finishAll()

        let incognito = AereAppController.shared.openIncognitoWindow()
        defer { incognito.window?.close() }
        let incognitoWindow = try XCTUnwrap(incognito.window)
        let privateButton = try XCTUnwrap(driver.findView(identifier: "aere.sidebar.libraryButton", in: incognitoWindow))
        XCTAssertFalse(privateButton.isHidden, "A private window has the shelf button too")
        XCTAssertTrue(driver.pressElement(identifier: "aere.sidebar.libraryButton", in: incognitoWindow))
        XCTAssertTrue(driver.pressElement(identifier: "aere.downloadsMenu.library", in: incognitoWindow))
        let privateCard = try XCTUnwrap(incognito.libraryCard)
        XCTAssertEqual(privateCard.sections, [.downloads])
        XCTAssertEqual(privateCard.railTabs.map(\.section), [.downloads])
        XCTAssertNil(driver.findView(identifier: "aere.library.section.history", in: incognitoWindow))
        incognito.showArchiveDrawer()
        XCTAssertEqual(incognito.libraryCard?.section, .downloads, "No archive in a private window")
        incognito.dismissOverlay()
        AereMotion.finishAll()

        // (Review) A private window's red dot clears once its downloads menu shows the file.
        let privateActivity = try XCTUnwrap(privateButton as? DownloadsActivityButton)
        incognito.openTab(url: fixtureURL("/download/sample.txt"))
        let privateUnseen = await waitUntil(timeout: 8) { if case .unseen = privateActivity.activity { true } else { false } }
        XCTAssertTrue(privateUnseen, "The private window's dot: \(privateActivity.activity)")
        XCTAssertTrue(driver.pressElement(identifier: "aere.sidebar.libraryButton", in: incognitoWindow))
        let privateSeen = await waitUntil { privateActivity.activity == .idle }
        XCTAssertTrue(privateSeen, "Seen in the private window's menu: \(privateActivity.activity)")
        incognito.dismissOverlay()
        AereMotion.finishAll()
    }

    /// (Review) Restore into another Space lands there with the tab selected (the slide used to land on the Space's old
    /// selection), a tab put away while the drawer is open shows up in History, an explicit section never closes the
    /// drawer, and reopening during the close leaves the tab list in its place.
    func testRestoreIntoAnotherSpaceSelectsItAndHistoryFollowsTabsPutAwayWhileOpen() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let home = browser.currentSpace
        _ = try await openTabAndWait(fixtureURL("/page-b"))
        let other = try workspace.createSpace(name: "Errands", theme: .green)
        browser.switchToSpace(other.id)
        let keep = try await openTabAndWait(fixtureURL("/page-b?title=Stays"))
        let away = try await openTabAndWait(fixtureURL("/page-a?title=Elsewhere"))
        browser.selectTab(id: keep.id)
        browser.switchToSpace(home.id)
        XCTAssertEqual(browser.currentSpaceID, home.id)

        // The drawer is open on History when the other Space's tab is put away: it is listed without reopening.
        browser.showLibrary(section: .history, filter: .away)
        let card = try XCTUnwrap(browser.libraryCard)
        workspace.archive(away.id)
        let listed = await waitUntil(timeout: 8) { card.content.archived.contains { $0.id == away.id } }
        XCTAssertTrue(listed, "History follows a tab put away while the drawer is open")
        browser.showLibrary(section: .history)
        XCTAssertTrue(browser.libraryCard === card, "Asking for the section it shows keeps it open")
        window.layoutIfNeeded()

        // Restore it with a real slide (motion on, as for a person): it lands in Errands, selected.
        AereMotion.durationOverride = 0.3
        defer { AereMotion.durationOverride = nil }
        let index = card.content.archived.firstIndex { $0.id == away.id } ?? 0
        XCTAssertTrue(pressArchivedRestore(index, in: window))
        let sliding = await waitUntil(timeout: 5) { workspace.items[away.id] != nil }
        XCTAssertTrue(sliding)
        AereMotion.finishAll()
        let landed = await waitUntil(timeout: 5) { browser.currentSpaceID == other.id && browser.selectedTabID == away.id }
        XCTAssertTrue(landed, "In Errands with the restored tab selected (space \(browser.currentSpaceID == other.id), selected \(String(describing: browser.selectedTabID)))")
        XCTAssertEqual(browser.rootView.libraryPush.place, 0, "The tab list is back in its place")
        XCTAssertNil(browser.libraryCard)

        // Reopen while the drawer is still leaving: the new one goes on from there.
        browser.showLibrary(section: .downloads)
        AereMotion.finishAll()
        browser.dismissOverlay()
        browser.showLibrary(section: .downloads)
        XCTAssertTrue(browser.rootView.outgoingOverlays.allSatisfy { !($0.card is LibraryCard) }, "The new drawer took over from the leaving one")
        browser.dismissOverlay()
        AereMotion.finishAll()
        XCTAssertEqual(browser.rootView.libraryPush.place, 0)
        AereMotion.durationOverride = nil
    }

    func testTheDrawerInDark() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Dark"])
        let browser = try browser
        _ = try await finishedDownload(in: browser)
        browser.showLibrary(section: .downloads)
        let card = try XCTUnwrap(browser.libraryCard)
        XCTAssertTrue(AereTheme.Swatch.isDark(card.effectiveAppearance))
        window.layoutIfNeeded()
        assertRailInkIsUpright(card, in: window)
        saveSnapshot(window: window, "library-drawer-downloads-dark")
        drawerSection(.history, in: window)
        saveSnapshot(window: window, "library-drawer-history-dark")
        browser.dismissOverlay()
        AereMotion.finishAll()
    }
}

@MainActor
extension LibraryE2ETests {
    /// (2026-12-14, snapshot review) The rail's ink is drawn by shape layers with y-down paths inside flipped views,
    /// whose backing layers are y-down already: a root layer that flipped again drew every icon under its label and the
    /// loop round the wrong section (see docs/screenshots/library-drawer/). Checked in view terms plus the one flag.
    func assertRailInkIsUpright(_ card: LibraryCard, in window: NSWindow, file: StaticString = #filePath, line: UInt = #line) {
        let tabs = card.rail.tabs
        XCTAssertFalse(tabs.isEmpty, file: file, line: line)
        XCTAssertFalse(card.rail.loop.root.isGeometryFlipped, "The loop's layer is not flipped twice", file: file, line: line)
        for tab in tabs {
            XCTAssertFalse(tab.ink.root.isGeometryFlipped, "\(tab.section.title): not flipped twice", file: file, line: line)
            let glyph = tab.glyphShape.path?.boundingBoxOfPath ?? .null
            XCTAssertLessThan(glyph.maxY, tab.label.frame.minY + 0.5, "\(tab.section.title): the icon sits above its label", file: file, line: line)
        }
    }
}

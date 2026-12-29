@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (2026-12-27, docs/features/downloads-menu.md) The recent downloads: the shelf button opens and closes them, the note grows
/// into them, with the sidebar away they are at the page's corner; at most five, those still running first of all; taking
/// one off closes the gap, taking off the last closes the menu; "Library" leads on. Real downloads from fixture routes; no file,
/// folder or app is opened for real.
@MainActor
extension BrowserShellE2ETests {
    private func download(_ count: Int, in browser: BrowserWindowController) async throws {
        let downloads = browser.engine.downloads
        for _ in 0..<count {
            let before = downloads.items.filter { $0.status == .finished }.count
            browser.openTab(url: fixtureURL("/download/sample.txt"))
            let came = await waitUntil(timeout: 8) { downloads.items.filter { $0.status == .finished }.count > before }
            XCTAssertTrue(came)
        }
    }

    private func endMotion() {
        AereMotion.finishAll()
        AereMotion.durationOverride = nil
        AereMotion.holdsClock = false
    }

    func testTheShelfButtonOpensTheNewestDownloadsAndClosesThem() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let downloads = browser.engine.downloads
        let root = browser.rootView
        let button = root.sidebar.libraryButton
        func press() { XCTAssertTrue(driver.pressElement(identifier: "aere.sidebar.libraryButton", in: window)) }

        // Nothing yet: it says so, and the Library is a click away all the same.
        press()
        var menu = try XCTUnwrap(browser.downloadsMenu)
        XCTAssertFalse(menu.emptyLabel.isHidden)
        press()
        XCTAssertNil(browser.downloadsMenu, "Pressed again it closes")

        try await download(7, in: browser)
        root.downloadTag.fold()
        press()
        menu = try XCTUnwrap(browser.downloadsMenu)
        window.layoutIfNeeded()
        let newest = downloads.items.sorted { $0.startedAt > $1.startedAt }.prefix(5).map(\.id)
        XCTAssertEqual(menu.items.map(\.id), Array(newest), "The five newest")
        XCTAssertEqual(button.activity, .unseen(count: 2), "Only what it shows is seen")
        XCTAssertEqual(menu.shown, menu.target, "Without motion it is there at once")
        XCTAssertTrue(root.bounds.contains(menu.frame), "\(menu.frame)")
        let buttonRect = root.convert(button.bounds, from: button)
        XCTAssertLessThan(menu.shown.maxY, buttonRect.minY, "Above the button")
        XCTAssertTrue((menu.shown.minX...menu.shown.maxX).contains(buttonRect.midX))
        saveSnapshot(window: window, "downloads-menu")

        // Taking one off lets the next one in.
        let id = try XCTUnwrap(newest.first)
        XCTAssertTrue(driver.pressElement(identifier: "aere.libraryRemoveButton.downloads.\(id.uuidString)", in: window))
        XCTAssertFalse(menu.items.contains { $0.id == id })
        XCTAssertEqual(menu.items.count, 5)

        // Its folder button, and a click on a file: both leave Aere, so it closes.
        XCTAssertTrue(driver.pressElement(identifier: "aere.downloadsMenu.openFolder", in: window))
        XCTAssertEqual(downloads.folderOpenCount, 1)
        XCTAssertNil(browser.downloadsMenu)
        press()
        window.layoutIfNeeded()
        let row = try XCTUnwrap(driver.findView(identifier: "aere.libraryRow.downloads.\(newest[1].uuidString)", in: window))
        driver.clickInWindow(at: row.convert(NSPoint(x: 90, y: row.bounds.midY), to: nil), in: window)
        XCTAssertEqual(downloads.openedURLs.count, 1)
        XCTAssertNil(browser.downloadsMenu)

        // Esc and a click on the page.
        press()
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        XCTAssertNil(browser.downloadsMenu, "Esc")
        press()
        let page = root.container.convert(root.container.cardRect, to: nil)
        driver.clickInWindow(at: NSPoint(x: page.maxX - 40, y: page.midY), in: window)
        XCTAssertNil(browser.downloadsMenu, "A click beside it")

        // The Library, on Downloads; while that is open the button closes it.
        press()
        XCTAssertTrue(driver.pressElement(identifier: "aere.downloadsMenu.library", in: window))
        XCTAssertEqual(browser.libraryCard?.section, .downloads)
        XCTAssertNil(browser.downloadsMenu)
        press()
        XCTAssertNil(browser.libraryCard)
        XCTAssertNil(browser.downloadsMenu)

        // With one left, taking it off closes the menu.
        for item in downloads.items.dropLast() { downloads.remove(item) }
        press()
        menu = try XCTUnwrap(browser.downloadsMenu)
        let last = try XCTUnwrap(menu.items.first)
        XCTAssertEqual(menu.items.count, 1)
        XCTAssertTrue(driver.pressElement(identifier: "aere.libraryRemoveButton.downloads.\(last.id.uuidString)", in: window))
        XCTAssertNil(browser.downloadsMenu, "Nothing is left to do in it")
        downloads.clearInactive()
    }

    func testARunningDownloadStaysAmongTheNewest() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let downloads = browser.engine.downloads
        browser.openTab(url: fixtureURL("/download/slow-large.bin"))
        let started = await waitUntil(timeout: 8) { downloads.items.contains { $0.status == .inProgress } }
        XCTAssertTrue(started)
        let slow = try XCTUnwrap(downloads.items.first { $0.status == .inProgress })
        try await download(6, in: browser)
        let all = downloads.items.sorted { $0.startedAt > $1.startedAt }
        XCTAssertEqual(all.last?.id, slow.id, "The oldest of all")
        let shown = RecentDownloadsCard.recent(all)
        XCTAssertEqual(shown.map(\.id), all.prefix(4).map(\.id) + [slow.id], "Where it stands in the list")
        downloads.cancel(slow)
        XCTAssertEqual(RecentDownloadsCard.recent(all).map(\.id), all.prefix(5).map(\.id))
        downloads.clearInactive()
    }

    func testTheNoteGrowsIntoTheMenuAlsoAtThePagesCorner() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let root = browser.rootView, tag = root.downloadTag
        defer { endMotion() }
        for isAway in [false, true] {
            root.setSidebarCollapsed(isAway, animated: false)
            try await download(2, in: browser)
            let noted = await waitUntil { tag.stateDescription == "done" && !tag.isHidden }
            XCTAssertTrue(noted)
            window.layoutIfNeeded()
            AereMotion.durationOverride = 0.4
            AereMotion.holdsClock = true
            let note = root.convert(tag.cardRect, from: tag)
            XCTAssertTrue(tag.accessibilityPerformPress())
            let menu = try XCTUnwrap(browser.downloadsMenu)
            XCTAssertTrue(tag.isHidden, "The menu is in its place")
            XCTAssertTrue(menu.grewOutOfNote)
            XCTAssertEqual(menu.isAtCorner, isAway)
            XCTAssertEqual(menu.shown, note, "From where the note was")
            XCTAssertNotEqual(menu.target, note)
            XCTAssertTrue(menu.isMoving)
            AereMotion.finishAll()
            XCTAssertEqual(menu.shown, menu.target)
            XCTAssertTrue(root.bounds.contains(menu.frame))
            if isAway {
                let page = root.container.convert(root.container.cardRect, to: root)
                XCTAssertTrue(page.contains(menu.shown), "At the page's corner: \(menu.shown) in \(page)")
                XCTAssertGreaterThan(menu.shown.midY, page.midY)
            }

            // A row that goes: the others close up, the card gets smaller, nothing jumps.
            let height = menu.shown.height, count = menu.items.count, moves = menu.movesStarted
            let first = try XCTUnwrap(menu.items.first)
            XCTAssertTrue(driver.pressElement(identifier: "aere.libraryRemoveButton.downloads.\(first.id.uuidString)", in: window))
            XCTAssertEqual(menu.items.count, count - 1)
            XCTAssertEqual(menu.movesStarted, moves + 1)
            XCTAssertEqual(menu.shown.height, height, accuracy: 1, "Still as tall as it was")
            XCTAssertLessThan(menu.target.height, height)
            AereMotion.finishAll()
            XCTAssertEqual(menu.shown, menu.target)
            // Folding the sidebar away takes the menu along.
            if !isAway { root.setSidebarCollapsed(true, animated: false) } else { browser.dismissOverlay() }
            XCTAssertNil(browser.downloadsMenu)
            endMotion()
            XCTAssertEqual(AereMotion.activeCount, 0)
        }
        root.setSidebarCollapsed(false, animated: false)
        browser.engine.downloads.clearInactive()
    }
}

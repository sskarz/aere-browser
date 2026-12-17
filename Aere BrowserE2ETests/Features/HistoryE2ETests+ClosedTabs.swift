@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (Owner 2026-12-16) Clear Browsing Data with the browsing history also empties what ⇧⌘T can reopen. The rules (range,
/// profile, windows, folders, notes) are in `ClearClosedPagesUnitTests`; here the real card and the real key.
@MainActor
extension HistoryE2ETests {
    func testClearingTheHistoryEmptiesWhatReopenClosedItemBringsBack() async throws {
        let window = relaunchSession(storageID: UUID())
        let browser = try browser
        func reopen() async {
            XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: [.command, .shift], in: window), "⇧⌘T")
            await browser.waitForReopens()
        }
        func pages() -> [URL] { browser.workspace.todayItems(in: browser.currentSpace).compactMap { $0.tab?.state.url ?? $0.url } }

        let kept = pageURL("Kept"), closed = pageURL("Closed")
        _ = try await openTabAndWait(kept)
        browser.closeTab(id: try await openTabAndWait(closed).id)
        XCTAssertEqual(pages(), [kept])

        // Cookies only: ⇧⌘T still reopens it.
        try await clear(.all, history: false, siteData: true, in: window, browser: browser)
        await reopen()
        XCTAssertEqual(Set(pages()), [kept, closed])

        // With the history: nothing comes back, and an Undo from before doesn't either.
        browser.closeTab(id: try XCTUnwrap(browser.selectedItemID))
        let pinned = try await openTabAndWait(pageURL("Pinned")).id
        browser.workspace.pin(pinned)
        browser.deleteItem(pinned)
        let toast = try XCTUnwrap(browser.undoToasts.last)
        XCTAssertEqual(browser.closedItems.count, 2)
        try await clear(.lastHour, in: window, browser: browser)
        XCTAssertTrue(browser.closedItems.isEmpty)
        await reopen()
        XCTAssertEqual(pages(), [kept])
        toast.onUndo?()
        // (Review) Not "Already deleted": it is still in Tabs put away.
        let told = await waitUntil {
            let said = browser.rootView.pageNotice.message ?? ""
            return said.hasPrefix("The history was cleared, so “") && said.hasSuffix("” stays in Tabs put away.")
        }
        XCTAssertTrue(told)
        XCTAssertNil(browser.workspace.items[pinned])
    }
}

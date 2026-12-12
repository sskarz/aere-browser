@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (2026-12-09, docs/features/miniplayer-extensions-pill-2026-12-09.md) Clip to Easel and Boost left the address pill:
/// a page's own right-click menu has "Add Page to Easel ▸" and "Boost This Site…", a tab row's menu has "Add to
/// Easel ▸", both list New Easel and this Space's Easels.
extension EaselsE2ETests {
    func testAddToEaselAndBoostLiveInRightClickMenusNotThePill() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try XCTUnwrap(app.workspace)
        for gone in ["aere.clipToEaselButton", "aere.boostsButton"] {
            XCTAssertNil(driver.findView(identifier: gone, in: window), "\(gone) left the address pill")
        }

        // Page right-click: Add Page to Easel ▸ New Easel makes an Easel holding the clip; the page stays selected.
        let tab = try await openTabAndWait(fixtureURL("/easel-clip-target"))
        let pageMenu = try pageMenu(for: tab, in: browser)
        XCTAssertNotNil(pageMenu.item(withIdentifier: "aere.menu.pageAddToEasel"))
        XCTAssertNotNil(pageMenu.item(withIdentifier: "aere.menu.boostSite"))
        try choosePageMenuItem("aere.menu.pageAddToEasel.new", for: tab, in: browser)
        var easelID: UUID?
        let clipped = await waitUntil(timeout: 5) {
            easelID = workspace.items.values.first { $0.kind == .easel }?.id
            return easelID.map { workspace.easelDocument($0).clips.count == 1 } ?? false
        }
        XCTAssertTrue(clipped, "Add Page to Sketchbook ▸ New Sketchbook clips the page")
        XCTAssertEqual(browser.selectedTabID, tab.id, "The page stays selected")
        let id = try XCTUnwrap(easelID)
        let title = try XCTUnwrap(workspace.items[id]?.title)

        // Tab row right-click: Add to Easel ▸ <the Easel> adds to it (no second Easel).
        let other = try await openTabAndWait(fixtureURL("/easel-clip-other"))
        let rowIDs = menuIdentifiers(for: .item(other.id), in: browser)
        XCTAssertTrue(rowIDs.contains("aere.menu.addToEasel"))
        XCTAssertTrue(rowIDs.contains("aere.menu.addToEasel.new"))
        XCTAssertTrue(rowIDs.contains("aere.menu.addToEasel.\(title)"), "The row menu lists this Space's Sketchbooks: \(rowIDs)")
        try chooseMenuItem("aere.menu.addToEasel.\(title)", for: .item(other.id), in: browser)
        let second = await waitUntil(timeout: 5) { workspace.easelDocument(id).clips.count == 2 }
        XCTAssertTrue(second, "The row menu adds to the chosen Sketchbook")
        XCTAssertEqual(workspace.items.values.filter { $0.kind == .easel }.count, 1)

        // Boost This Site… from the page menu opens the Boosts editor for the page.
        try choosePageMenuItem("aere.menu.boostSite", for: other, in: browser)
        let boosts = await waitUntil(timeout: 3) { self.driver.findView(identifier: "aere.boostsCSSInput", in: window) != nil }
        XCTAssertTrue(boosts, "Touch Up This Site… opens the Touch-ups card")
    }
}

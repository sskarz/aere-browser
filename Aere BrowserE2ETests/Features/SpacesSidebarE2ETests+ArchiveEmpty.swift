//
//  SpacesSidebarE2ETests+ArchiveEmpty.swift
//  Aere BrowserE2ETests
//
//  (Polish 2026-12-13, #1925) The empty archive shows its whole sentence: it wraps onto as many lines as it needs, in
//  Light and Dark and at a narrow width. It was capped at two lines in a fixed 34 pt box and cut after "…closed
//  Sketchbooks". (2026-12-14) The archive is History's "Tabs put away" in the Library drawer now.
//

@testable import Aere_Browser
import AppKit
import XCTest

extension SpacesSidebarE2ETests {
    func testEmptyArchivedTabsCardShowsItsWholeSentence() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        XCTAssertTrue(driver.pressElement(identifier: "aere.newSpaceButton", in: window), "+")
        XCTAssertTrue(driver.pressElement(identifier: "aere.menu.archivedTabs", in: window), "+ ▸ Archived Tabs")
        let card = try XCTUnwrap(libraryDrawer(in: window), "The drawer opens")
        XCTAssertEqual(card.section, .history)
        XCTAssertEqual(card.filter, .away, "On the tabs put away")
        let shown = await waitUntil { self.driver.findView(identifier: "aere.libraryEmptyLabel", in: window).map { !$0.isHidden } ?? false }
        XCTAssertTrue(shown, "The empty drawer says so")
        let label = try XCTUnwrap(driver.findView(identifier: "aere.libraryEmptyLabel", in: window) as? NSTextField)
        XCTAssertEqual(label.stringValue, "No tabs put away.")

        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            window.appearance = NSAppearance(named: appearance)
            window.contentView?.layoutSubtreeIfNeeded()
            assertWholeSentence(label, in: card, "\(name)")
            saveSnapshot(of: card, "polish-archive-empty-\(name)")
        }

        // Any width: in a drawer narrower than a real window allows it is still whole.
        let wide = card.frame
        card.frame = NSRect(origin: wide.origin, size: NSSize(width: 300, height: wide.height))
        card.layoutSubtreeIfNeeded()
        assertWholeSentence(label, in: card, "narrow dark")
        saveSnapshot(of: card, "polish-archive-empty-narrow-dark")
        card.frame = wide
        window.appearance = nil
        browser.dismissOverlay()
    }

    @MainActor
    private func assertWholeSentence(_ label: NSTextField, in card: NSView, _ name: String) {
        card.layoutSubtreeIfNeeded()
        XCTAssertFalse(label.isHidden, name)
        XCTAssertEqual(label.maximumNumberOfLines, 0, "\(name): no line cap")
        XCTAssertNotEqual(label.lineBreakMode, NSLineBreakMode.byTruncatingTail, name)
        guard let cell = label.cell else { return XCTFail("\(name): no cell") }
        let needed = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: label.frame.width, height: .greatestFiniteMagnitude))
        XCTAssertLessThanOrEqual(ceil(needed.height), ceil(label.frame.height) + 0.5,
                                 "\(name): the wrapped sentence fits its frame (\(needed) in \(label.frame))")
        let inCard = card.convert(label.bounds, from: label)
        XCTAssertTrue(card.bounds.contains(inCard), "\(name): the sentence is inside the drawer (\(inCard) in \(card.bounds))")
    }
}

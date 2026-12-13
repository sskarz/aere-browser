//
//  SpacesSidebarE2ETests+ArchiveEmpty.swift
//  Aere BrowserE2ETests
//
//  (Polish 2026-12-13, #1925) The empty Archived Tabs card shows its whole sentence: it wraps onto as many lines as it
//  needs and the card grows, in Light and Dark and at a narrow width. It was capped at two lines in a fixed 34 pt box
//  and cut after "…closed Sketchbooks".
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
        let shown = await waitUntil { self.driver.findView(identifier: "aere.archiveEmptyLabel", in: window) != nil }
        XCTAssertTrue(shown, "The empty drawer opens")
        let card = try XCTUnwrap(driver.findView(identifier: "aere.archiveDrawer", in: window) as? ArchiveDrawerCard)
        let label = try XCTUnwrap(driver.findView(identifier: "aere.archiveEmptyLabel", in: window) as? NSTextField)
        XCTAssertTrue(label.stringValue.hasSuffix("move here."), label.stringValue)

        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            window.appearance = NSAppearance(named: appearance)
            window.contentView?.layoutSubtreeIfNeeded()
            assertWholeSentence(label, in: card, "\(name)")
            saveSnapshot(of: card, "polish-archive-empty-\(name)")
        }

        // Any width: sized for 240 pt (narrower than a real window allows, whose 560 pt minimum keeps the card at
        // 320 pt) the sentence takes more lines and is still whole.
        let wide = card.frame
        let narrow = card.preferredSize(maxWidth: 240)
        XCTAssertLessThanOrEqual(narrow.width, 240)
        XCTAssertGreaterThan(narrow.height, card.preferredSize(maxWidth: 1000).height, "Narrower card, more lines, taller card")
        card.frame = NSRect(origin: wide.origin, size: narrow)
        card.layoutSubtreeIfNeeded()
        assertWholeSentence(label, in: card, "narrow dark")
        saveSnapshot(of: card, "polish-archive-empty-narrow-dark")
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
        XCTAssertGreaterThan(label.frame.height, 34, "\(name): this sentence takes three or more lines at the card's width")
        // Independent of the code's own measurement: room for at least three lines of the label's font.
        let lineHeight = NSLayoutManager().defaultLineHeight(for: label.font ?? .systemFont(ofSize: 12))
        XCTAssertGreaterThanOrEqual(label.frame.height, 3 * lineHeight - 1, "\(name): three lines' room (line \(lineHeight))")
        let inCard = card.convert(label.bounds, from: label)
        XCTAssertTrue(card.bounds.contains(inCard), "\(name): the sentence is inside the card (\(inCard) in \(card.bounds))")
        if let face = (card as? OverlayCardView)?.faceRect {
            XCTAssertLessThanOrEqual(inCard.maxY, face.maxY - 8, "\(name): above the card face's bottom edge")
        }
    }
}

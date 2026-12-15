@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (2026-12-15, owner: "why can i not make a new sketchbook here seems kinda weird?" / "same thing with notes") The
/// Library drawer's create pill: Notes, Sketchbooks and Captures have "+ New …" on the title row
/// (`aere.library.new.<section>`), centred under the empty line when the section has nothing. New Note / New Sketchbook
/// make the item in the current Space, close the drawer with its exit motion and select it; New Capture closes it and
/// starts Capture Region. Downloads, History and private windows have none. Fixture server only.
@MainActor
extension LibraryE2ETests {
    private func openDrawer(_ browser: BrowserWindowController, on section: LibrarySection, in window: NSWindow) async throws -> LibraryCard {
        let loads = browser.library.loadCount
        browser.showLibrary(section: section)
        let card = try XCTUnwrap(browser.libraryCard)
        _ = await waitUntil(timeout: 5) { browser.library.loadCount > loads }
        AereMotion.finishAll()
        window.layoutIfNeeded()
        XCTAssertEqual(card.section, section)
        return card
    }

    private func createPill(_ section: LibrarySection, in window: NSWindow) -> ScribbleNSButton? {
        driver.findView(identifier: "aere.library.new.\(section.rawValue)", in: window) as? ScribbleNSButton
    }

    /// A real click in the middle of the pill.
    private func clickPill(_ pill: NSView, in window: NSWindow) {
        driver.clickInWindow(at: pill.convert(NSPoint(x: pill.bounds.midX - 2, y: pill.bounds.midY - 2), to: nil), in: window)
    }

    /// The pill sits centred under the empty line ("No notes yet.").
    private func assertEmptyState(_ card: LibraryCard, _ section: LibrarySection, message: String, in window: NSWindow,
                                  file: StaticString = #filePath, line: UInt = #line) throws {
        let empty = try XCTUnwrap(driver.findView(identifier: "aere.libraryEmptyLabel", in: window) as? NSTextField, file: file, line: line)
        XCTAssertFalse(empty.isHidden, file: file, line: line)
        XCTAssertEqual(empty.stringValue, message, file: file, line: line)
        XCTAssertTrue(card.showsEmptyCreate, file: file, line: line)
        let pill = try XCTUnwrap(createPill(section, in: window), "\(section.title): the pill", file: file, line: line)
        XCTAssertFalse(pill.isHidden, file: file, line: line)
        XCTAssertEqual(pill.title, "＋ \(section.createTitle ?? "")", file: file, line: line)
        XCTAssertEqual(pill.accessibilityLabel(), section.createTitle, file: file, line: line)
        XCTAssertGreaterThan(pill.frame.minY, empty.frame.maxY, "Under the empty line", file: file, line: line)
        XCTAssertEqual(pill.frame.midX, empty.frame.midX, accuracy: 1.5, "Centred under it", file: file, line: line)
        XCTAssertEqual(empty.alignment, .center, file: file, line: line)
        XCTAssertTrue(card.bounds.contains(pill.frame), "Inside the drawer", file: file, line: line)
    }

    /// The pill sits on the title row, right-aligned, clear of the title.
    private func assertTitleRow(_ card: LibraryCard, _ section: LibrarySection, in window: NSWindow,
                                file: StaticString = #filePath, line: UInt = #line) throws {
        let pill = try XCTUnwrap(createPill(section, in: window), "\(section.title): the pill", file: file, line: line)
        XCTAssertFalse(pill.isHidden, file: file, line: line)
        XCTAssertFalse(card.showsEmptyCreate, file: file, line: line)
        XCTAssertEqual(pill.frame.midY, card.titleLabel.frame.midY, accuracy: 3, "On the title row", file: file, line: line)
        XCTAssertGreaterThanOrEqual(pill.frame.minX, card.titleLabel.frame.maxX, "Clear of the title", file: file, line: line)
        XCTAssertLessThanOrEqual(ceil(card.titleLabel.attributedStringValue.size().width), card.titleLabel.frame.width,
                                 "\(section.title): the whole title fits beside the pill", file: file, line: line)
        let list = try XCTUnwrap(driver.findView(identifier: "aere.libraryList", in: window), file: file, line: line)
        XCTAssertEqual(pill.frame.maxX, list.frame.maxX - 6, accuracy: 1.5, "Right-aligned with the pane", file: file, line: line)
        XCTAssertLessThanOrEqual(pill.frame.maxY, card.searchBox.frame.minY, "Above the search field", file: file, line: line)
    }

    // MARK: Notes and Sketchbooks

    func testCreatePillMakesANoteAndASketchbookInTheCurrentSpaceClosesTheDrawerAndSelectsIt() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        // In a second Space: the new items go to the Space in front.
        let other = try workspace.createSpace(name: "Second", theme: .blue)
        browser.switchToSpace(other.id)
        AereMotion.finishAll()
        XCTAssertEqual(browser.currentSpaceID, other.id)

        for (section, kind, message) in [(LibrarySection.notes, SidebarItemKind.note, "No notes yet."),
                                         (.easels, .easel, "No Sketchbooks yet.")] {
            // Empty: the friendly empty state with the pill under it; a real click.
            var card = try await openDrawer(browser, on: section, in: window)
            try assertEmptyState(card, section, message: message, in: window)
            let before = Set(workspace.items.values.filter { $0.kind == kind }.map(\.id))
            AereMotion.durationOverride = 0.4
            AereMotion.holdsClock = true
            clickPill(try XCTUnwrap(createPill(section, in: window)), in: window)
            XCTAssertNil(browser.libraryCard, "\(section.title): the drawer closes")
            XCTAssertEqual(card.lastMotion, .out, "\(section.title): with its exit motion")
            AereMotion.finishAll()
            AereMotion.durationOverride = nil
            AereMotion.holdsClock = false
            XCTAssertNil(card.window, "\(section.title): gone when the exit ends")
            let made = workspace.items.values.filter { $0.kind == kind && !before.contains($0.id) }
            XCTAssertEqual(made.count, 1, "\(section.title): one new item")
            let first = try XCTUnwrap(made.first)
            XCTAssertEqual(first.spaceID, other.id, "\(section.title): in the current Space")
            XCTAssertEqual(browser.selectedItemID, first.id, "\(section.title): selected")
            if kind == .note {
                let responder = window.firstResponder as? NSView
                XCTAssertTrue(responder?.isDescendant(of: browser.noteEditor(for: first.id)) == true, "The insertion point is in the note")
            }

            // Not empty: the pill is on the title row; pressing it makes another.
            card = try await openDrawer(browser, on: section, in: window)
            XCTAssertTrue(driver.findView(identifier: "aere.libraryEmptyLabel", in: window)?.isHidden ?? true)
            try assertTitleRow(card, section, in: window)
            XCTAssertTrue(driver.pressElement(identifier: "aere.library.new.\(section.rawValue)", in: window))
            XCTAssertNil(browser.libraryCard)
            AereMotion.finishAll()
            let second = try XCTUnwrap(workspace.items.values.first { $0.kind == kind && !before.contains($0.id) && $0.id != first.id })
            XCTAssertEqual(second.spaceID, other.id)
            XCTAssertEqual(browser.selectedItemID, second.id)

            // A search that matches nothing keeps "Nothing in … matches" and the pill on the title row.
            card = try await openDrawer(browser, on: section, in: window)
            card.setSearch("zzqx")
            window.layoutIfNeeded()
            let empty = try XCTUnwrap(driver.findView(identifier: "aere.libraryEmptyLabel", in: window) as? NSTextField)
            XCTAssertEqual(empty.stringValue, "Nothing in \(section.title) matches “zzqx”.")
            try assertTitleRow(card, section, in: window)
            browser.dismissOverlay()
            AereMotion.finishAll()
        }

        // Downloads and History have no pill.
        let card = try await openDrawer(browser, on: .downloads, in: window)
        for section in [LibrarySection.downloads, .history] {
            choose(section, in: window)
            XCTAssertNil(card.createButton.isHidden ? nil : card.createButton, "\(section.title): no pill")
            for other in [LibrarySection.notes, .easels, .captures] {
                XCTAssertNil(createPill(other, in: window), "\(section.title): no \(other.title) pill")
            }
        }
        // Switching back shows it again.
        choose(.easels, in: window)
        try assertTitleRow(card, .easels, in: window)
        browser.dismissOverlay()
        AereMotion.finishAll()
    }

    // MARK: Captures

    func testNewCapturePillClosesTheDrawerAndStartsCaptureRegion() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let tab = browser.openTab(url: fixtureURL("/"))
        _ = await waitForLoad(of: tab)

        // Empty: the line and the pill.
        var card = try await openDrawer(browser, on: .captures, in: window)
        try assertEmptyState(card, .captures, message: "No captures yet. Capture part of any page.", in: window)
        let picks = browser.capture.pickCount
        AereMotion.durationOverride = 0.4
        AereMotion.holdsClock = true
        clickPill(try XCTUnwrap(createPill(.captures, in: window)), in: window)
        XCTAssertNil(browser.libraryCard, "The drawer closes")
        XCTAssertEqual(card.lastMotion, .out, "With its exit motion")
        AereMotion.finishAll()
        AereMotion.durationOverride = nil
        AereMotion.holdsClock = false
        let up = await waitUntil { browser.capture.overlay != nil }
        XCTAssertTrue(up, "The capture picker is up")
        XCTAssertEqual(browser.capture.pickCount, picks + 1)
        XCTAssertTrue(browser.cancelCapture(), "Cancel")
        XCTAssertNil(browser.capture.overlay)
        AereMotion.finishAll()

        // With a capture: the pill on the title row does the same.
        let store = try XCTUnwrap(try workspace.captures)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 30, pixelsHigh: 20, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        _ = store.save(png: try XCTUnwrap(rep.representation(using: .png, properties: [:])), profileID: browser.currentSpace.profileID,
                       sourceURL: nil, title: "Kept", pixelWidth: 30, pixelHeight: 20, kind: .region)
        store.drain()
        card = try await openDrawer(browser, on: .captures, in: window)
        _ = await waitUntil { card.shownCount == 1 }
        window.layoutIfNeeded()
        try assertTitleRow(card, .captures, in: window)
        XCTAssertTrue(driver.pressElement(identifier: "aere.library.new.captures", in: window))
        XCTAssertNil(browser.libraryCard)
        let again = await waitUntil { browser.capture.overlay != nil }
        XCTAssertTrue(again, "The capture picker is up again")
        XCTAssertTrue(browser.cancelCapture())
        AereMotion.finishAll()
    }

    // MARK: Before the stored lists arrive

    /// (Review) The drawer opens with the live content only; captures and archived items come a moment later. Until they
    /// do the pill keeps its place on the title row and no "No … yet" line shows, so nothing jumps when they land.
    func testCreatePillKeepsItsPlaceUntilTheStoredListsArrive() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let store = try XCTUnwrap(try workspace.captures)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 30, pixelsHigh: 20, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        _ = store.save(png: try XCTUnwrap(rep.representation(using: .png, properties: [:])), profileID: browser.currentSpace.profileID,
                       sourceURL: nil, title: "Kept", pixelWidth: 30, pixelHeight: 20, kind: .region)
        store.drain()

        for section in [LibrarySection.captures, .notes, .easels] {
            let loads = browser.library.loadCount
            browser.showLibrary(section: section)
            // No await since the drawer opened: the stored lists can't be in yet.
            let card = try XCTUnwrap(browser.libraryCard)
            window.layoutIfNeeded()
            XCTAssertEqual(browser.library.loadCount, loads)
            XCTAssertFalse(card.hasStoredContent)
            XCTAssertEqual(card.shownCount, 0, "\(section.title): nothing live")
            let empty = try XCTUnwrap(driver.findView(identifier: "aere.libraryEmptyLabel", in: window) as? NSTextField)
            XCTAssertTrue(empty.isHidden, "\(section.title): not called empty before that is known")
            try assertTitleRow(card, section, in: window)
            let place = try XCTUnwrap(createPill(section, in: window)).frame

            let loaded = await waitUntil(timeout: 5) { browser.library.loadCount > loads }
            XCTAssertTrue(loaded)
            AereMotion.finishAll()
            window.layoutIfNeeded()
            XCTAssertTrue(card.hasStoredContent)
            if section == .captures {
                XCTAssertEqual(card.shownCount, 1)
                XCTAssertTrue(empty.isHidden)
                try assertTitleRow(card, section, in: window)
                XCTAssertEqual(createPill(section, in: window)?.frame, place, "The pill didn't move")
            } else {
                try assertEmptyState(card, section, message: section.emptyMessage, in: window)
            }
            browser.dismissOverlay()
            AereMotion.finishAll()
        }
    }

    // MARK: Private windows, Dark

    func testPrivateDrawerHasNoCreatePillAndDarkEmptyStatesKeepThePill() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Dark"])
        let browser = try browser
        // Dark: each create section's empty state has its pill.
        var card = try await openDrawer(browser, on: .notes, in: window)
        XCTAssertTrue(AereTheme.Swatch.isDark(card.effectiveAppearance))
        for section in [LibrarySection.notes, .easels, .captures] {
            choose(section, in: window)
            try assertEmptyState(card, section, message: section.emptyMessage, in: window)
        }
        browser.dismissOverlay()
        AereMotion.finishAll()

        // A private window lists Downloads only, with no pill; nothing breaks.
        let incognito = AereAppController.shared.openIncognitoWindow()
        defer { incognito.window?.close() }
        let incognitoWindow = try XCTUnwrap(incognito.window)
        XCTAssertTrue(driver.pressElement(identifier: "aere.sidebar.libraryButton", in: incognitoWindow))
        card = try XCTUnwrap(incognito.libraryCard)
        incognitoWindow.layoutIfNeeded()
        XCTAssertEqual(card.sections, [.downloads])
        XCTAssertTrue(card.createButton.isHidden)
        XCTAssertFalse(card.showsEmptyCreate)
        for section in [LibrarySection.notes, .easels, .captures] {
            XCTAssertNil(createPill(section, in: incognitoWindow))
        }
        incognito.dismissOverlay()
    }
}

@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (M14 Library) The Library card: ⇧⌘L / Window ▸ Library / Command Bar, the five sections and what they list,
/// search across all of them with real typing, open / restore / delete (two presses), captures (copy to the private
/// pasteboard, add to an Easel, reveal recorded, delete removes the files), downloads (open and reveal recorded),
/// incognito (Downloads only), a rebound shortcut and the remembered section, animated open / close, and Light / Dark
/// snapshots with a layout walk. Fixture server only; nothing touches the real clipboard, Finder or network.
@MainActor
extension LibraryE2ETests {

    // MARK: Helpers

    private var engine: WebKitTabEngine {
        get throws { try XCTUnwrap(try browser.engine as? WebKitTabEngine) }
    }

    @discardableResult
    private func openLibrary(_ browser: BrowserWindowController, in window: NSWindow) async throws -> LibraryCard {
        let before = browser.library.openCount
        let loads = browser.library.loadCount
        browser.showLibrary()
        XCTAssertEqual(browser.library.openCount, before + 1)
        let card = try XCTUnwrap(browser.libraryCard)
        _ = await waitUntil(timeout: 5) { browser.library.loadCount > loads || browser.isIncognito }
        window.layoutIfNeeded()
        return card
    }

    func choose(_ section: LibrarySection, in window: NSWindow) {
        XCTAssertTrue(driver.pressElement(identifier: "aere.library.section.\(section.rawValue)", in: window))
        window.layoutIfNeeded()
    }

    func tabCount(_ section: LibrarySection, in window: NSWindow) -> Int? {
        (driver.findView(identifier: "aere.library.section.\(section.rawValue)", in: window) as? LibraryTabButton)?.count
    }

    func row(_ section: LibrarySection, _ id: UUID, in window: NSWindow) -> NSView? {
        driver.findView(identifier: "aere.libraryRow.\(section.rawValue).\(id.uuidString)", in: window)
    }

    /// A real click on the left part of a row (away from its buttons).
    func clickRow(_ section: LibrarySection, _ id: UUID, in window: NSWindow) throws {
        let view = try XCTUnwrap(row(section, id, in: window), "row \(section.rawValue) \(id)")
        let origin = view.convert(NSPoint(x: 90, y: view.bounds.midY), to: nil)
        driver.clickInWindow(at: origin, in: window)
    }

    func typeSearch(_ text: String, in window: NSWindow) throws {
        let field = try textField("aere.librarySearchField", in: window)
        if field.currentEditor() == nil { window.makeFirstResponder(field) }
        driver.typeKeys(text, in: window)
    }

    private func png(_ red: CGFloat = 0.8) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 60, pixelsHigh: 40, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(red: red, green: 0.3, blue: 0.2, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 60, height: 40).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }

    @discardableResult
    private func seedCapture(_ title: String, in browser: BrowserWindowController, url: String? = nil) throws -> CaptureRecord {
        let store = try XCTUnwrap(try workspace.captures)
        let record = store.save(png: png(), profileID: browser.currentSpace.profileID, sourceURL: url, title: title,
                                pixelWidth: 60, pixelHeight: 40, kind: .region)
        store.drain()
        return record
    }

    @discardableResult
    func seedNote(_ text: String, in browser: BrowserWindowController) throws -> UUID {
        let id = try XCTUnwrap(browser.newNote())
        browser.flushNoteEdits()
        try workspace.updateNote(id, document: NoteDocument.fromPlainText(text))
        return id
    }

    func seedEasel(_ title: String, in browser: BrowserWindowController) throws -> UUID {
        let id = try XCTUnwrap(browser.newEasel())
        try workspace.renameEasel(id, to: title)
        return id
    }

    // MARK: Opening

    /// [testOpensByShortcutMenuAndCommandBarAndClosesByEscapeOutsideClickAndAskingAgain] 
    /// [testOpeningAndClosingAnimateThroughTheMotionTokens] 
    func testOpensByEveryRouteClosesEveryWayAndAnimates() async throws {
        try scenario("LibrarySmokeE2ETests.testOpensByShortcutMenuAndCommandBarAndClosesByEscapeOutsideClickAndAskingAgain") {
            let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            _ = try workspace

            XCTAssertTrue(driver.sendKeyEquivalent(characters: "l", modifierFlags: [.command, .shift], in: window), "⇧⌘L is handled")
            XCTAssertNotNil(browser.libraryCard)
            XCTAssertNotNil(driver.findView(identifier: "aere.libraryCard", in: window))
            XCTAssertNotNil(driver.findView(identifier: "aere.librarySearchField", in: window))
            for section in LibrarySection.allCases {
                XCTAssertNotNil(driver.findView(identifier: "aere.library.section.\(section.rawValue)", in: window), section.title)
            }
            // Esc closes it.
            driver.pressKey("\u{1b}", keyCode: 53, in: window)
            XCTAssertNil(browser.libraryCard)

            // The menu action (Window ▸ Library) and asking again.
            AereAppController.shared.perform(.showLibrary)
            XCTAssertNotNil(browser.libraryCard)
            AereAppController.shared.perform(.showLibrary)
            XCTAssertNil(browser.libraryCard, "Asking again closes it")

            // The Command Bar.
            try runCommand("Library", in: browser)
            XCTAssertNotNil(browser.libraryCard)

            // An outside click closes it.
            let root = try XCTUnwrap(window.contentView)
            let card = try XCTUnwrap(browser.libraryCard)
            let cardRect = card.convert(card.bounds, to: nil)
            let outside = NSPoint(x: cardRect.maxX + 6, y: cardRect.midY)
            XCTAssertTrue(root.bounds.contains(root.convert(outside, from: nil)), "There is room beside the card: \(cardRect) in \(root.bounds)")
            driver.clickInWindow(at: outside, in: window)
            XCTAssertNil(browser.libraryCard)
            XCTAssertEqual(browser.library.openCount, 3)
        }

        try scenario("LibrarySmokeE2ETests.testOpeningAndClosingAnimateThroughTheMotionTokens") {
            AereMotion.durationOverride = 0.4
            AereMotion.holdsClock = true
            let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            browser.showLibrary()
            // (2026-12-14 drawer) The drawer plays its own entrance: the tab list turns away, the drawer slides in, the
            // ink draws (LibraryDrawerMotion.swift).
            let card = try XCTUnwrap(browser.libraryCard)
            XCTAssertEqual(card.entrancesPlayed, 1)
            XCTAssertEqual(card.lastMotion, .in)
            XCTAssertEqual(card.layer?.allowsGroupOpacity, true, "(Play-test) The drawer fades as one picture")
            XCTAssertTrue(card.isMoving, "The entrance is running")
            XCTAssertNotNil(card.pageLift, "The sidebar's tab list is lifted as a page")
            XCTAssertEqual(browser.rootView.sidebar.scrollView.alphaValue, 0, "…and the real list hides under it")
            XCTAssertNotNil(driver.findView(identifier: "aere.libraryCard", in: window), "Findable at once")
            AereMotion.advanceAll(toFraction: 1)
            XCTAssertFalse(card.isMoving)
            browser.dismissOverlay()
            XCTAssertNil(driver.findView(identifier: "aere.libraryOverlay", in: window), "Closing hides it from queries at once")
            XCTAssertNil(browser.libraryCard)
            XCTAssertEqual(card.exitsPlayed, 1)
            XCTAssertEqual(card.lastMotion, .out, "Closing animates")
            XCTAssertNotNil(card.window, "The drawer stays on screen while it leaves")
            AereMotion.finishAll()
            XCTAssertNil(card.window, "…and is gone when its exit ends")
            XCTAssertNil(browser.rootView.overlay)
            XCTAssertNil(card.pageLift)
            XCTAssertEqual(browser.rootView.sidebar.scrollView.alphaValue, 1, "The tab list is back")
            XCTAssertEqual(AereMotion.activeCount, 0)
        }

    }

    // MARK: Sections

    /// [testEachSectionListsTheRightItemsWithCounts] 
    /// [testSearchFiltersAcrossSectionsWithRealTyping] 
    /// [testAnEaselInAnotherSpaceOpensThatSpaceAndAnArchivedOneComesBackWithItsContent] 
    /// [testDeleteNeedsASecondPressAndRemovesLiveAndArchivedItems] 
    func testSectionsSearchAndDeletes() async throws {
        try await scenario("LibrarySmokeE2ETests.testEachSectionListsTheRightItemsWithCounts") {
            let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            let workspace = try workspace
            let engine = try engine
            let easel = try seedEasel("Sketch Alpha", in: browser)
            let note = try seedNote("Groceries\nmilk and eggs", in: browser)
            let capture = try seedCapture("Red Square", in: browser, url: "http://localhost/page")
            browser.openTab(url: fixtureURL("/download/sample.txt"))
            let finished = await waitUntil { engine.downloads.items.first { $0.filename == "aere-sample.txt" }?.status == .finished }
            XCTAssertTrue(finished)
            let download = try XCTUnwrap(engine.downloads.items.first)

            try await openLibrary(browser, in: window)
            XCTAssertEqual(tabCount(.downloads, in: window), 1)
            XCTAssertEqual(tabCount(.easels, in: window), 1)
            XCTAssertEqual(tabCount(.notes, in: window), 1)
            XCTAssertEqual(tabCount(.captures, in: window), 1)
            XCTAssertNotNil(tabCount(.history, in: window), "History is a section")

            choose(.downloads, in: window)
            XCTAssertNotNil(row(.downloads, download.id, in: window))
            choose(.easels, in: window)
            XCTAssertNotNil(row(.easels, easel, in: window))
            choose(.notes, in: window)
            let noteRow = try XCTUnwrap(row(.notes, note, in: window))
            XCTAssertEqual(noteRow.accessibilityLabel(), "Groceries")
            choose(.captures, in: window)
            XCTAssertNotNil(row(.captures, capture.id, in: window))
        }

        try await scenario("LibrarySmokeE2ETests.testSearchFiltersAcrossSectionsWithRealTyping") {
            let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            _ = try workspace
            _ = try seedEasel("Invoice sketch", in: browser)
            _ = try seedEasel("Garden plan", in: browser)
            try seedNote("Invoice notes\nsend by friday", in: browser)
            try seedNote("Recipes\nsoup", in: browser)
            try seedCapture("Invoice screenshot", in: browser)
            try seedCapture("Cat picture", in: browser)

            let card = try await openLibrary(browser, in: window)
            choose(.easels, in: window)
            XCTAssertEqual(tabCount(.easels, in: window), 2)
            try typeSearch("invoice", in: window)
            XCTAssertEqual(tabCount(.easels, in: window), 1)
            XCTAssertEqual(tabCount(.notes, in: window), 1)
            XCTAssertEqual(tabCount(.captures, in: window), 1)
            XCTAssertEqual(card.shownCount, 1)
            // A second word narrows further: nothing matches both.
            try typeSearch(" zebra", in: window)
            XCTAssertEqual(tabCount(.easels, in: window), 0)
            XCTAssertEqual(card.shownCount, 0)
            let empty = try XCTUnwrap(driver.findView(identifier: "aere.libraryEmptyLabel", in: window))
            XCTAssertFalse(empty.isHidden)
            // Clearing the text brings everything back.
            card.setSearch("")
            XCTAssertEqual(tabCount(.easels, in: window), 2)
            XCTAssertEqual(tabCount(.notes, in: window), 2)
        }

        try await scenario("LibrarySmokeE2ETests.testAnEaselInAnotherSpaceOpensThatSpaceAndAnArchivedOneComesBackWithItsContent") {
            let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            let workspace = try workspace
            let first = browser.currentSpace
            let easel = try seedEasel("Far Sketchbook", in: browser)
            let note = try seedNote("Kept Note\nthe body text", in: browser)
            let other = try workspace.createSpace(name: "Elsewhere", theme: .blue)
            browser.switchToSpace(other.id)
            XCTAssertEqual(browser.currentSpace.id, other.id)

            // The live Easel is in the first Space: opening it switches back.
            try await openLibrary(browser, in: window)
            choose(.easels, in: window)
            try clickRow(.easels, easel, in: window)
            XCTAssertEqual(browser.currentSpace.id, first.id)
            XCTAssertEqual(browser.selectedItemID, easel)
            XCTAssertNil(browser.libraryCard, "Opening closes the card")

            // Archive both, then restore them from the Library.
            browser.closeTab(id: easel)
            browser.closeTab(id: note)
            XCTAssertNil(workspace.items[easel])
            XCTAssertNil(workspace.items[note])
            let profileID = browser.currentSpace.profileID
            let archived = await waitUntilAsync { await workspace.archivedTabs(for: profileID).count >= 2 }
            XCTAssertTrue(archived)

            try await openLibrary(browser, in: window)
            choose(.easels, in: window)
            XCTAssertNotNil(row(.easels, easel, in: window), "An archived Sketchbook is listed")
            try clickRow(.easels, easel, in: window)
            let easelBack = await waitUntil { workspace.items[easel] != nil }
            XCTAssertTrue(easelBack, "Restored")
            XCTAssertEqual(workspace.items[easel]?.title, "Far Sketchbook")

            try await openLibrary(browser, in: window)
            choose(.notes, in: window)
            try clickRow(.notes, note, in: window)
            let noteBack = await waitUntil { workspace.items[note] != nil }
            XCTAssertTrue(noteBack)
            XCTAssertEqual(workspace.noteDocument(note).plainText, "Kept Note\nthe body text")
        }

        try await scenario("LibrarySmokeE2ETests.testDeleteNeedsASecondPressAndRemovesLiveAndArchivedItems") {
            let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            let workspace = try workspace
            let easel = try seedEasel("Doomed Sketchbook", in: browser)
            let note = try seedNote("Doomed Note\nbye", in: browser)
            let archivedNote = try seedNote("Archived Note\nold", in: browser)
            browser.closeTab(id: archivedNote)
            let profileID = browser.currentSpace.profileID
            let archived = await waitUntilAsync { await workspace.archivedTabs(for: profileID).contains { $0.id == archivedNote } }
            XCTAssertTrue(archived)

            try await openLibrary(browser, in: window)
            choose(.easels, in: window)
            XCTAssertTrue(driver.pressElement(identifier: "aere.libraryDeleteButton.easels.\(easel.uuidString)", in: window))
            XCTAssertNotNil(workspace.items[easel], "One press only arms")
            XCTAssertNotNil(row(.easels, easel, in: window))
            XCTAssertTrue(driver.pressElement(identifier: "aere.libraryDeleteButton.easels.\(easel.uuidString)", in: window))
            XCTAssertNil(workspace.items[easel])
            XCTAssertNil(row(.easels, easel, in: window))
            XCTAssertEqual(tabCount(.easels, in: window), 0)

            choose(.notes, in: window)
            XCTAssertTrue(driver.pressElement(identifier: "aere.libraryDeleteButton.notes.\(note.uuidString)", in: window))
            // Changing section disarms.
            choose(.easels, in: window)
            choose(.notes, in: window)
            XCTAssertTrue(driver.pressElement(identifier: "aere.libraryDeleteButton.notes.\(note.uuidString)", in: window))
            XCTAssertNotNil(workspace.items[note], "Disarmed by the section change; this press only armed again")
            XCTAssertTrue(driver.pressElement(identifier: "aere.libraryDeleteButton.notes.\(note.uuidString)", in: window))
            XCTAssertNil(workspace.items[note])

            XCTAssertTrue(driver.pressElement(identifier: "aere.libraryDeleteButton.notes.\(archivedNote.uuidString)", in: window))
            XCTAssertTrue(driver.pressElement(identifier: "aere.libraryDeleteButton.notes.\(archivedNote.uuidString)", in: window))
            let gone = await waitUntilAsync { await workspace.archivedTabs(for: profileID).allSatisfy { $0.id != archivedNote } }
            XCTAssertTrue(gone, "An archived Note is deleted from the archive")
            XCTAssertEqual(tabCount(.notes, in: window), 0)

            // Undo, newest first: the archived note is listed again, then the live one is back in the sidebar.
            for (id, title) in [(archivedNote, "Archived Note"), (note, "Doomed Note")] {
                let toast = try XCTUnwrap(browser.undoToasts.last { $0.itemID == id }, title)
                XCTAssertEqual(toast.message, "Deleted “\(title)”")
                toast.onUndo?()
                let listed = await waitUntil { self.row(.notes, id, in: window) != nil }
                XCTAssertTrue(listed, "\(title) is in the drawer again")
            }
            XCTAssertEqual(workspace.items[note]?.section, .today)
            XCTAssertNil(workspace.items[archivedNote], "It stays where it was: put away")
            let kept = await waitUntilAsync { await workspace.archivedTabs(for: profileID).map(\.id) == [archivedNote] }
            XCTAssertTrue(kept)
        }

    }

    // MARK: Open / restore / delete

    // MARK: Captures

    func testCapturesCopyAddToEaselRevealAndDeleteRemovesTheFiles() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let profileID = browser.currentSpace.profileID
        let first = try seedCapture("First capture", in: browser, url: "http://localhost/one")
        let second = try seedCapture("Second capture", in: browser)
        XCTAssertEqual(captureFiles(profileID: profileID).count, 4, "Two pictures and two sidecars")

        try await openLibrary(browser, in: window)
        choose(.captures, in: window)
        XCTAssertEqual(tabCount(.captures, in: window), 2)
        try clickRow(.captures, first.id, in: window)
        let detail = try XCTUnwrap(driver.findView(identifier: "aere.libraryCaptureDetail", in: window))
        XCTAssertFalse(detail.isHidden)

        XCTAssertNotEqual(CapturePasteboard.board.name, NSPasteboard.Name.general)
        XCTAssertTrue(driver.pressElement(identifier: "aere.libraryCaptureCopyButton", in: window))
        let copied = await waitUntil { CapturePasteboard.board.data(forType: .png) != nil }
        XCTAssertTrue(copied, "The picture is on the private pasteboard")

        XCTAssertTrue(driver.pressElement(identifier: "aere.libraryCaptureRevealButton", in: window))
        XCTAssertEqual(browser.library.revealedFiles.count, 1, "Reveal is recorded, Finder never opens")
        XCTAssertTrue(browser.library.revealedFiles[0].lastPathComponent.hasPrefix(first.id.uuidString))

        let easelsBefore = workspace.items.values.filter { $0.kind == .easel }.count
        XCTAssertTrue(driver.pressElement(identifier: "aere.libraryCaptureEaselButton", in: window))
        let added = await waitUntil(timeout: 10) { workspace.items.values.filter { $0.kind == .easel }.count > easelsBefore
            || workspace.easels.values.contains { !$0.document.clips.isEmpty } }
        XCTAssertTrue(added, "Add to Sketchbook makes or fills a Sketchbook")

        // Delete: armed first, then gone with both files.
        try clickRow(.captures, second.id, in: window)
        XCTAssertTrue(driver.pressElement(identifier: "aere.libraryCaptureDeleteButton", in: window))
        XCTAssertEqual(captureFiles(profileID: profileID).count, 4, "Armed only")
        XCTAssertTrue(driver.pressElement(identifier: "aere.libraryCaptureDeleteButton", in: window))
        let removed = await waitUntil { self.captureFiles(profileID: profileID).count == 2 }
        XCTAssertTrue(removed, "The picture and its sidecar are gone")
        XCTAssertNil(row(.captures, second.id, in: window))
        XCTAssertEqual(tabCount(.captures, in: window), 1)
    }

    // MARK: Downloads

    /// [testDownloadsOpenRevealAndRemoveFromTheList] 
    /// [testIncognitoListsOnlyItsOwnDownloads] 
    func testDownloadsAndIncognitoListOnlyTheirOwn() async throws {
        try await scenario("LibrarySmokeE2ETests.testDownloadsOpenRevealAndRemoveFromTheList") {
            let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            _ = try workspace
            let engine = try engine
            browser.openTab(url: fixtureURL("/download/sample.txt"))
            let finished = await waitUntil { engine.downloads.items.first { $0.filename == "aere-sample.txt" }?.status == .finished }
            XCTAssertTrue(finished)
            let item = try XCTUnwrap(engine.downloads.items.first)

            try await openLibrary(browser, in: window)
            XCTAssertNotNil(row(.downloads, item.id, in: window))
            XCTAssertTrue(driver.pressElement(identifier: "aere.libraryRevealButton.downloads.\(item.id.uuidString)", in: window))
            XCTAssertEqual(engine.downloads.revealedURLs.last?.lastPathComponent, "aere-sample.txt")
            try clickRow(.downloads, item.id, in: window)
            XCTAssertEqual(engine.downloads.openedURLs.last?.lastPathComponent, "aere-sample.txt")
            XCTAssertTrue(driver.pressElement(identifier: "aere.libraryRemoveButton.downloads.\(item.id.uuidString)", in: window))
            let rowGone = await waitUntil { self.row(.downloads, item.id, in: window) == nil }
            XCTAssertTrue(rowGone)
            XCTAssertTrue(engine.downloads.items.isEmpty)
        }

        try scenario("LibrarySmokeE2ETests.testIncognitoListsOnlyItsOwnDownloads") {
            let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let normal = try browser
            _ = try seedEasel("Private? no", in: normal)
            _ = window
            let incognito = AereAppController.shared.openIncognitoWindow()
            let incognitoWindow = try XCTUnwrap(incognito.window)
            incognito.showLibrary()
            XCTAssertNotNil(incognito.libraryCard)
            XCTAssertNotNil(driver.findView(identifier: "aere.libraryCard", in: incognitoWindow))
            let card = try XCTUnwrap(incognito.libraryCard)
            XCTAssertEqual(card.sections, [.downloads])
            XCTAssertNil(driver.findView(identifier: "aere.library.section.easels", in: incognitoWindow))
            XCTAssertNil(driver.findView(identifier: "aere.library.section.captures", in: incognitoWindow))
            XCTAssertNil(AereSettings.shared.librarySection, "Incognito doesn't remember a section")
            incognito.dismissOverlay()
            AereMotion.finishAll()
        }

    }

    // MARK: Incognito

    // MARK: Binding and remembered section

    func testARebindingAndTheChosenSectionSurviveARelaunch() async throws {
        let storage = UUID()
        var window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try browser
        XCTAssertNil(AereSettings.shared.shortcuts.bind(KeyCombo("j", [.command, .shift]), to: .showLibrary, swapping: false))
        XCTAssertFalse(driver.sendKeyEquivalent(characters: "l", modifierFlags: [.command, .shift], in: window) && browser.libraryCard != nil,
                       "The old combo no longer opens it")
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "j", modifierFlags: [.command, .shift], in: window))
        XCTAssertNotNil(browser.libraryCard)
        choose(.captures, in: window)
        browser.dismissOverlay()
        AereMotion.finishAll()

        window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "j", modifierFlags: [.command, .shift], in: window), "The binding is stored")
        let card = try XCTUnwrap(browser.libraryCard)
        XCTAssertEqual(card.section, .captures, "The last section is remembered")
        AereSettings.shared.shortcuts.resetAll()
    }

    // MARK: Motion

    // MARK: Light / Dark

    func testEverySectionIsLaidOutInLightAndDark() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        _ = try workspace
        let engine = try engine
        _ = try seedEasel("Sketch", in: browser)
        try seedNote("Shopping\nmilk eggs bread", in: browser)
        try seedCapture("Red square", in: browser, url: "http://localhost/a")
        try seedCapture("Another", in: browser)
        browser.openTab(url: fixtureURL("/download/sample.txt"))
        _ = await waitUntil { engine.downloads.items.first?.status == .finished }
        for style in ["Light", "Dark"] {
            window.appearance = NSAppearance(named: style == "Dark" ? .darkAqua : .aqua)
            let card = try await openLibrary(browser, in: window)
            for section in LibrarySection.allCases {
                choose(section, in: window)
                if section == .captures, let record = card.shown.captures.first?.record { card.selectCapture(record.id) }
                window.layoutIfNeeded()
                _ = await waitUntil(timeout: 0.3) { false }
                saveSnapshot(window: window, "m14-library-\(section.rawValue)-\(style.lowercased())")
                let problems = layoutProblems(in: card)
                XCTAssertEqual(problems, [], "\(section.title) \(style)")
            }
            browser.dismissOverlay()
            AereMotion.finishAll()
        }
    }

    /// Labels narrower than their text, buttons narrower than their title, controls outside their parent. Row
    /// titles and details truncate by design.
    private func layoutProblems(in root: NSView) -> [String] {
        var problems: [String] = []
        func name(_ view: NSView, _ text: String) -> String {
            "\(view.identifier?.rawValue ?? String(describing: type(of: view))) \"\(text.prefix(40))\""
        }
        func visit(_ view: NSView, inRow: Bool) {
            guard !view.isHidden, view.alphaValue > 0.01 else { return }
            let inRow = inRow || view is LibraryRowView || view is LibraryCaptureCell
            if let label = view as? NSTextField, !label.isEditable, !label.stringValue.isEmpty, label.frame.width > 0,
               !inRow, label.cell?.wraps != true, label.fittingSize.width > label.frame.width + 1.5 {
                problems.append("truncated (\(Int(label.fittingSize.width)) > \(Int(label.frame.width))): " + name(label, label.stringValue))
            }
            if let button = view as? NSButton, !button.title.isEmpty, button.frame.width > 0 {
                let font = AereTheme.nsBodyFont(size: 13, weight: .semibold)
                let text = (button.title as NSString).size(withAttributes: [.font: font]).width
                if text + 8 > button.frame.width { problems.append("button narrower than its title: " + name(button, button.title)) }
            }
            if (view is NSTextField || view is NSButton), let parent = view.superview, !(parent is NSClipView),
               !parent.bounds.insetBy(dx: -1, dy: -1).contains(view.frame), view.frame.width > 0 {
                problems.append("outside its parent: " + name(view, (view as? NSTextField)?.stringValue ?? (view as? NSButton)?.title ?? ""))
            }
            view.subviews.forEach { visit($0, inRow: inRow) }
        }
        visit(root, inRow: false)
        return problems
    }

    // MARK: Performance (M14 Library; ex LibraryPerformanceE2ETests + QA testRapidTypingOverAThousandItemsKeepsTheFinalAnswer)

    /// 1,000 Easels, Notes and captures: the card opens in under 200 ms and builds only the visible rows; then 21 real
    /// key presses over the 1,000 Easels keep the final answer. The seeding (`seedLibraryCollection`) is not what is
    /// measured: it spreads the items over Spaces and writes captures as files so it takes ~3 s, not 150 s.
    /// Lessons guarded: #595.
    func testAThousandItemsOpenFastBuildOnlyVisibleRowsAndRapidTypingKeepsTheFinalAnswer() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let started = CFAbsoluteTimeGetCurrent()
        try seedLibraryCollection(count: 1_000, easelPrefix: "Sketchbook", in: browser)
        print("LIBRARY-METRIC seed 3000 items: \(Int((CFAbsoluteTimeGetCurrent() - started) * 1000)) ms")

        for section in [LibrarySection.easels, .notes, .captures] {
            AereSettings.shared.setLibrarySection(section.rawValue)
            let loadsBefore = browser.library.loadCount
            browser.showLibrary()
            let card = try XCTUnwrap(browser.libraryCard)
            let openMs = browser.library.lastOpenSeconds * 1000
            let loaded = await waitUntil(timeout: 20) { browser.library.loadCount > loadsBefore }
            XCTAssertTrue(loaded)
            window.layoutIfNeeded()
            let loadMs = browser.library.lastLoadSeconds * 1000
            let built = card.list.builtCellCount
            print("LIBRARY-METRIC \(section.rawValue): open \(Int(openMs)) ms, stored lists merged \(Int(loadMs)) ms, "
                  + "\(card.shownCount) listed, \(built) rows built")
            XCTAssertLessThan(openMs, 200, "\(section.title) opens in under 200 ms")
            XCTAssertEqual(card.shownCount, 1_000)
            XCTAssertLessThan(built, 60, "Only the visible rows are built")
            browser.dismissOverlay()
            AereMotion.finishAll()
        }

        // Rapid typing over the same 1,000 Easels (ex AdversarialLibraryQA.testRapidTypingOverAThousandItems…).
        let card = try await openLibrary(browser, in: window)
        choose(.easels, in: window)
        XCTAssertEqual(card.shownCount, 1_000)
        let typingStarted = CFAbsoluteTimeGetCurrent()
        // The seeded titles are "Sketchbook <n>" (the Easels were renamed): the query's first word must be in them.
        let first = "sketchbook 99", second = "sketchbook 98"
        try typeSearch(first, in: window)
        for _ in 0..<first.count { driver.pressKey("\u{7f}", keyCode: 51, in: window) }
        try typeSearch(second, in: window)
        let elapsed = CFAbsoluteTimeGetCurrent() - typingStarted
        XCTAssertEqual(card.searchText, second)
        XCTAssertEqual(card.shownCount, 20, "Every word must occur: \"sketchbook\" and \"98\" (98, 198 … 998 and 980 … 989)")
        XCTAssertEqual(tabCount(.easels, in: window), 20)
        let keys = first.count * 2 + second.count
        XCTAssertLessThan(elapsed, 10, "Typing \(keys) keys over 1,000 items took \(elapsed) s")
        print("LIBRARY-QA-METRIC typing over 1000 items: \(Int(elapsed * 1000)) ms")
        browser.dismissOverlay()
        AereSettings.shared.setLibrarySection(LibrarySection.downloads.rawValue)
    }
}

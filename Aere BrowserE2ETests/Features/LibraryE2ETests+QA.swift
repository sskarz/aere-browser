@testable import Aere_Browser
import AppKit
import Foundation
import ImageIO
import XCTest

/// (M14 Library, QA) Attacks on the Library card: items that change while it is open (created, renamed, archived,
/// restored, deleted elsewhere), delete that must act on the item the row names, search with hostile text, incognito
/// and profile privacy, hostile pictures and Easel documents, and interaction (Esc, Command Bar, Peek, animation,
/// narrow windows, ids). Fixture server only; nothing touches the real clipboard, Finder or network.
@MainActor
extension LibraryE2ETests {

    // MARK: Helpers

    @discardableResult
    private func openLibrary(_ browser: BrowserWindowController, in window: NSWindow) async throws -> LibraryCard {
        let loads = browser.library.loadCount
        browser.showLibrary()
        let card = try XCTUnwrap(browser.libraryCard)
        _ = await waitUntil(timeout: 5) { browser.library.loadCount > loads || browser.isIncognito }
        window.layoutIfNeeded()
        return card
    }

    private func pressDelete(_ section: LibrarySection, _ id: UUID, in window: NSWindow) -> Bool {
        driver.pressElement(identifier: "aere.libraryDeleteButton.\(section.rawValue).\(id.uuidString)", in: window)
    }

    private func pngData(width: Int = 60, height: Int = 40) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.representation(using: .png, properties: [:])!
    }

    @discardableResult
    private func seedCapture(_ title: String, in browser: BrowserWindowController, url: String? = nil, png: Data? = nil) throws -> CaptureRecord {
        let store = try XCTUnwrap(try workspace.captures)
        let record = store.save(png: png ?? pngData(), profileID: browser.currentSpace.profileID, sourceURL: url, title: title,
                                pixelWidth: 60, pixelHeight: 40, kind: .region)
        store.drain()
        return record
    }

    private func archive(_ id: UUID, in browser: BrowserWindowController) async throws {
        let workspace = try workspace
        let profileID = browser.currentSpace.profileID
        browser.closeTab(id: id)
        let done = await waitUntilAsync { await workspace.archivedTabs(for: profileID).contains { $0.id == id } }
        XCTAssertTrue(done, "archived")
    }

    private func isArchived(_ id: UUID, in browser: BrowserWindowController) async throws -> Bool {
        let workspace = try workspace
        return await workspace.archivedTabs(for: browser.currentSpace.profileID).contains { $0.id == id }
    }

    // MARK: Items changing under an open card

    /// [testAnEaselArchivedElsewhereIsNotReportedDeletedWhileStillInTheArchive] 
    /// [testAnArchivedRowWhoseItemWasRestoredElsewhereStillOpensIt] 
    /// [testDeletingARowWhoseItemWasRestoredElsewhereDeletesTheLiveItem] 
    /// Lessons guarded: #597.
    func testArchivedAndRestoredItemsKeepTheirRowsHonest() async throws {
        try await scenario("AdversarialLibraryQAE2ETests.testAnEaselArchivedElsewhereIsNotReportedDeletedWhileStillInTheArchive (#597)") {
            let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            let easel = try seedEasel("Closed elsewhere", in: browser)
            try await openLibrary(browser, in: window)
            choose(.easels, in: window)
            XCTAssertNotNil(row(.easels, easel, in: window))
            try await archive(easel, in: browser)  // another window / ⌘W: the Easel moved to the archive

            if row(.easels, easel, in: window) != nil {
                _ = pressDelete(.easels, easel, in: window)
            }
            _ = await waitUntil(timeout: 1) { false }
            let archived = try await isArchived(easel, in: browser)
            let listed = row(.easels, easel, in: window) != nil
            // Either the row went away because the Easel is really gone, or it is still listed because it is still stored.
            XCTAssertEqual(listed, archived, "The Library shows the Sketchbook exactly while it is stored")
            browser.dismissOverlay()
        }

        try await scenario("AdversarialLibraryQAE2ETests.testAnArchivedRowWhoseItemWasRestoredElsewhereStillOpensIt (#597)") {
            let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            let workspace = try workspace
            let easel = try seedEasel("Back again", in: browser)
            let note = try seedNote("Back note\nbody", in: browser)
            try await archive(easel, in: browser)
            try await archive(note, in: browser)
            try await openLibrary(browser, in: window)
            choose(.easels, in: window)
            XCTAssertNotNil(row(.easels, easel, in: window))
            // Restored behind the card's back (another window's archive drawer).
            let space = browser.currentSpace
            let restoredEasel = await workspace.restoreArchived(easel, into: space)
            let restoredNote = await workspace.restoreArchived(note, into: space)
            XCTAssertNotNil(restoredEasel)
            XCTAssertNotNil(restoredNote)

            if row(.easels, easel, in: window) != nil { try clickRow(.easels, easel, in: window) }
            _ = await waitUntil(timeout: 2) { browser.selectedItemID == easel }
            XCTAssertEqual(browser.selectedItemID, easel, "A live Sketchbook is opened, not reported gone")
            XCTAssertNil(browser.libraryCard)
            XCTAssertNotNil(workspace.items[easel])
            XCTAssertEqual(workspace.items[easel]?.title, "Back again")
        }

        try await scenario("AdversarialLibraryQAE2ETests.testDeletingARowWhoseItemWasRestoredElsewhereDeletesTheLiveItem (#597)") {
            let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            let workspace = try workspace
            let note = try seedNote("Restored note\nbody", in: browser)
            try await archive(note, in: browser)
            try await openLibrary(browser, in: window)
            choose(.notes, in: window)
            XCTAssertNotNil(row(.notes, note, in: window))
            let restored = await workspace.restoreArchived(note, into: browser.currentSpace)
            XCTAssertNotNil(restored)

            if row(.notes, note, in: window) != nil {
                _ = pressDelete(.notes, note, in: window)
            }
            _ = await waitUntil(timeout: 1) { false }
            let listed = row(.notes, note, in: window) != nil
            let live = workspace.items[note] != nil
            XCTAssertEqual(listed, live, "A note is listed exactly while it exists")
            browser.dismissOverlay()
        }

    }

    /// [testItemsCreatedRenamedAndDeletedWhileOpenAreFollowed] 
    /// [testBackspaceStillTargetsTheSameItemWhenTheListReordersUnderIt] 
    /// [testARowForADeletedEaselDoesNotActOnAnything] 
    /// Lessons guarded: #597.
    func testTheCardFollowsCreatesRenamesAndDeletesAndTheMarkStaysOnItsItem() async throws {
        try await scenario("AdversarialLibraryQAE2ETests.testItemsCreatedRenamedAndDeletedWhileOpenAreFollowed (#597)") {
            let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            let workspace = try workspace
            let first = try seedEasel("Original", in: browser)
            let card = try await openLibrary(browser, in: window)
            choose(.easels, in: window)
            XCTAssertEqual(tabCount(.easels, in: window), 1)

            // Created in the background (another window): it is listed.
            let created = workspace.newEasel(in: browser.currentSpace)
            let appeared = await waitUntil(timeout: 5) { self.row(.easels, created.id, in: window) != nil }
            XCTAssertTrue(appeared, "A new Sketchbook shows up")
            // Renamed: the new title is shown.
            try workspace.renameEasel(first, to: "Renamed once")
            let renamed = await waitUntil(timeout: 5) { self.row(.easels, first, in: window)?.accessibilityLabel() == "Renamed once" }
            XCTAssertTrue(renamed, "A renamed Sketchbook shows its new title")
            // Search on the new title finds it.
            card.setSearch("renamed once")
            XCTAssertEqual(card.shownCount, 1)
            card.setSearch("")
            // Deleted: the row is gone and its search count drops.
            browser.deleteItem(created.id)
            let gone = await waitUntil(timeout: 5) { self.row(.easels, created.id, in: window) == nil }
            XCTAssertTrue(gone, "A deleted Sketchbook leaves the list")
            XCTAssertEqual(tabCount(.easels, in: window), 1)
            // A new Note appears in its section.
            _ = try seedNote("Fresh note\nbody", in: browser)
            let noted = await waitUntil(timeout: 5) { self.tabCount(.notes, in: window) == 1 }
            XCTAssertTrue(noted, "Notes \(String(describing: tabCount(.notes, in: window)))")
            browser.dismissOverlay()
        }

        try await scenario("AdversarialLibraryQAE2ETests.testBackspaceStillTargetsTheSameItemWhenTheListReordersUnderIt") {
            let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            let workspace = try workspace
            let doomed = try seedEasel("Doomed", in: browser)
            let keep = try seedEasel("Keeper", in: browser)
            try await openLibrary(browser, in: window)
            choose(.easels, in: window)
            let list = try XCTUnwrap(browser.libraryCard).list
            list.keyboard?.focus(on: list.index(ofEntry: doomed.uuidString))
            // A newer Easel arrives and the list re-sorts (the newest edit first).
            let newcomer = workspace.newEasel(in: browser.currentSpace)
            try workspace.renameEasel(newcomer.id, to: "Newcomer")
            _ = await waitUntil(timeout: 2) { self.row(.easels, newcomer.id, in: window) != nil }
            XCTAssertEqual(list.keyboard?.isFocused, true)
            driver.pressKey("\u{7F}", keyCode: 51, in: window)
            XCTAssertNil(workspace.items[doomed], "⌫ deletes the marked item, wherever it is now")
            XCTAssertNotNil(workspace.items[keep])
            XCTAssertNotNil(workspace.items[newcomer.id])
            browser.dismissOverlay()
        }

        try await scenario("AdversarialLibraryQAE2ETests.testARowForADeletedEaselDoesNotActOnAnything") {
            let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            let workspace = try workspace
            let gone = try seedEasel("Vanishes", in: browser)
            let other = try seedEasel("Stays", in: browser)
            try await openLibrary(browser, in: window)
            choose(.easels, in: window)
            workspace.deleteForGood(gone)
            if row(.easels, gone, in: window) != nil { try clickRow(.easels, gone, in: window) }
            XCTAssertNotNil(workspace.items[other])
            XCTAssertNil(workspace.items[gone])
            XCTAssertNotEqual(browser.selectedItemID, gone)
            browser.dismissOverlay()
        }

    }

    /// [testDeletingTheProfileUnderTheCardClosesItAndNothingIsListedAfterwards] 
    /// [testDeletesMadeInTheLibrarySurviveARelaunchAndTheClosedCardIsReleased] 
    func testDeletesAndProfileDeletionUnderTheCard() async throws {
        try await scenario("AdversarialLibraryQAE2ETests.testDeletingTheProfileUnderTheCardClosesItAndNothingIsListedAfterwards") {
            let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            let workspace = try workspace
            let work = try workspace.createProfile(name: "Work")
            let space = try workspace.createSpace(name: "Work Space", theme: .blue, profileID: work.id)
            browser.switchToSpace(space.id)
            let easel = try seedEasel("Work Sketchbook", in: browser)
            let capture = try seedCapture("Work capture", in: browser)
            let file = try XCTUnwrap(workspace.captures).fileURL(profileID: work.id, id: capture.id)
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
            try await openLibrary(browser, in: window)
            choose(.easels, in: window)
            XCTAssertNotNil(row(.easels, easel, in: window))
            try workspace.deleteProfile(work.id)
            let closed = await waitUntil(timeout: 10) { browser.libraryCard == nil }
            XCTAssertTrue(closed, "The card closes when its profile goes")
            XCTAssertNotEqual(browser.currentSpace.profileID, work.id)
            // Reopened: nothing of the deleted profile is listed.
            let card = try await openLibrary(browser, in: window)
            XCTAssertFalse(card.content.easels.contains { $0.id == easel })
            XCTAssertFalse(card.content.captures.contains { $0.id == capture.id })
            browser.dismissOverlay()
            _ = await waitUntil(timeout: 5) { !FileManager.default.fileExists(atPath: file.path) }
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "A deleted profile's capture pictures are removed")
        }

        try await scenario("AdversarialLibraryQAE2ETests.testDeletesMadeInTheLibrarySurviveARelaunchAndTheClosedCardIsReleased") {
            let storage = UUID()
            var window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
            var browser = try browser
            var workspace = try workspace
            let liveEasel = try seedEasel("Live doomed", in: browser)
            let keeper = try seedEasel("Keeper", in: browser)
            let archivedEasel = try seedEasel("Archived doomed", in: browser)
            let archivedNote = try seedNote("Archived note\nbye", in: browser)
            let capture = try seedCapture("Doomed capture", in: browser)
            let other = try seedCapture("Kept capture", in: browser)
            let profileID = browser.currentSpace.profileID
            try await archive(archivedEasel, in: browser)
            try await archive(archivedNote, in: browser)

            weak var weakCard: LibraryCard?
            do {
                let card = try await openLibrary(browser, in: window)
                weakCard = card
                choose(.easels, in: window)
                for id in [liveEasel, archivedEasel] {
                    XCTAssertTrue(pressDelete(.easels, id, in: window))
                }
                choose(.notes, in: window)
                XCTAssertTrue(pressDelete(.notes, archivedNote, in: window))
                choose(.captures, in: window)
                card.selectCapture(capture.id)
                try choose("aere.library.menu.delete", inPicker: "aere.libraryCaptureMoreButton", in: window)
                browser.dismissOverlay()
            }
            AereMotion.finishAll()
            _ = await waitUntil(timeout: 2) { weakCard == nil }
            XCTAssertNil(weakCard, "A closed Library card is released (no retain cycle through its closures)")
            let settled = await waitUntilAsync { await workspace.archivedTabs(for: profileID).isEmpty }
            XCTAssertTrue(settled)

            window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
            browser = try self.browser
            workspace = try self.workspace
            let card = try await openLibrary(browser, in: window)
            XCTAssertEqual(Set(card.content.easels.map(\.id)), [keeper], "Only the kept Sketchbook is left")
            XCTAssertEqual(card.content.notes.count, 0)
            XCTAssertEqual(card.content.captures.map(\.id), [other.id])
            XCTAssertEqual(captureFiles(profileID: profileID).count, 2)
            _ = workspace
            browser.dismissOverlay()
        }

    }

    // MARK: Search

    /// [testSearchSurvivesHostileTextAndFoldsCaseAndDiacritics] 
    /// [testReturnWithNoMatchesDoesNothingAndTheFilterSurvivesASectionChange] 
    func testSearchSurvivesHostileTextAndReturnWithNoMatches() async throws {
        try await scenario("AdversarialLibraryQAE2ETests.testSearchSurvivesHostileTextAndFoldsCaseAndDiacritics") {
            let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            _ = try seedEasel("Café Ünïcode ΑΒΓ", in: browser)
            _ = try seedEasel("שלום עולם", in: browser)
            _ = try seedEasel("regex (.*)[a-z]+ 100%", in: browser)
            _ = try seedEasel("Bobby'; DROP TABLE easels;--", in: browser)
            _ = try seedEasel("Ｆｕｌｌｗｉｄｔｈ", in: browser)
            let card = try await openLibrary(browser, in: window)
            choose(.easels, in: window)
            card.setSearch("CAFE UNICODE αβγ")
            XCTAssertEqual(card.shownCount, 1, "Case and diacritics are ignored")
            card.setSearch("שלום")
            XCTAssertEqual(card.shownCount, 1, "Right-to-left text")
            card.setSearch("(.*)[a-z]+")
            XCTAssertEqual(card.shownCount, 1, "Regex characters are plain text")
            card.setSearch("100%")
            XCTAssertEqual(card.shownCount, 1)
            card.setSearch("'; DROP TABLE")
            XCTAssertEqual(card.shownCount, 1, "SQL-looking text is only text")
            card.setSearch("fullwidth")
            XCTAssertEqual(card.shownCount, 1, "Width is ignored")
            card.setSearch("\\")
            XCTAssertEqual(card.shownCount, 0)
            // A huge query and a query of many words stay quick and match nothing.
            let started = CFAbsoluteTimeGetCurrent()
            card.setSearch(String(repeating: "word ", count: 20_000))
            card.setSearch(String(repeating: "x", count: 500_000))
            XCTAssertEqual(card.shownCount, 0)
            XCTAssertLessThan(CFAbsoluteTimeGetCurrent() - started, 5, "A huge query doesn't stall the card")
            card.setSearch("   \n\t ")
            XCTAssertEqual(card.shownCount, 5, "Whitespace only is no filter")
            let titles = card.shown.easels.map(\.title)
            XCTAssertEqual(titles.count, 5)
            browser.dismissOverlay()
        }

        try await scenario("AdversarialLibraryQAE2ETests.testReturnWithNoMatchesDoesNothingAndTheFilterSurvivesASectionChange") {
            let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            let workspace = try workspace
            let easel = try seedEasel("Alpha plan", in: browser)
            try seedNote("Alpha notes\nbody", in: browser)
            let card = try await openLibrary(browser, in: window)
            choose(.easels, in: window)
            try typeSearch("zzzz", in: window)
            driver.pressReturn(in: window)
            XCTAssertNotNil(browser.libraryCard, "Return with nothing to open leaves the card")
            XCTAssertEqual(card.shownCount, 0)
            let before = browser.selectedItemID
            card.setSearch("")
            try typeSearch("alpha", in: window)
            choose(.notes, in: window)
            XCTAssertEqual(card.shownCount, 1, "The filter stays when the section changes")
            XCTAssertEqual(card.searchText, "alpha")
            choose(.easels, in: window)
            driver.pressReturn(in: window)
            XCTAssertNil(browser.libraryCard, "Return opens the first match")
            XCTAssertEqual(browser.selectedItemID, easel)
            _ = before
            _ = workspace
        }

    }

    // MARK: Privacy

    /// [testIncognitoNeverListsTheNormalCollectionAndTheNormalCardNeverListsPrivateDownloads] 
    /// [testAnotherProfilesItemsAreNotListed] 
    func testIncognitoAndOtherProfilesNeverLeakIntoTheList() async throws {
        try await scenario("AdversarialLibraryQAE2ETests.testIncognitoNeverListsTheNormalCollectionAndTheNormalCardNeverListsPrivateDownloads") {
            let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let normal = try browser
            let engine = try XCTUnwrap(normal.engine as? WebKitTabEngine)
            let easel = try seedEasel("Secret Sketchbook", in: normal)
            try seedNote("Secret Note\nbody", in: normal)
            try seedCapture("Secret capture", in: normal)
            AereSettings.shared.setLibrarySection(LibrarySection.easels.rawValue)  // a remembered section from a normal window
            _ = window

            let incognito = AereAppController.shared.openIncognitoWindow()
            let incognitoWindow = try XCTUnwrap(incognito.window)
            incognito.openTab(url: fixtureURL("/download/sample.txt"))
            let finished = await waitUntil { engine.downloads.items.contains { $0.isPrivate && $0.status == .finished } }
            XCTAssertTrue(finished)
            incognito.showLibrary()
            let card = try XCTUnwrap(incognito.libraryCard)
            XCTAssertEqual(card.section, .downloads, "The remembered normal section is not used in a private window")
            XCTAssertEqual(card.content.easels.count + card.content.notes.count + card.content.captures.count, 0)
            XCTAssertEqual(card.content.downloads.count, 1, "The private download is this window's own")
            card.select(.easels)
            card.select(.captures)
            XCTAssertEqual(card.section, .downloads, "A section a private card doesn't have can't be chosen")
            card.setSearch("secret")
            XCTAssertEqual(card.shownCount, 0)
            card.activateFirst()
            XCTAssertNotEqual(incognito.selectedItemID, easel)
            XCTAssertNil(driver.findView(identifier: "aere.libraryRow.easels.\(easel.uuidString)", in: incognitoWindow))
            XCTAssertNil(driver.findView(identifier: "aere.library.section.spaces", in: incognitoWindow))
            // Give a stored read time to (wrongly) arrive.
            _ = await waitUntil(timeout: 0.5) { false }
            XCTAssertEqual(card.content.easels.count + card.content.notes.count + card.content.captures.count, 0)
            // A workspace change under the private card doesn't bring the normal collection in either.
            _ = try seedEasel("Another", in: normal)
            _ = await waitUntil(timeout: 0.5) { false }
            XCTAssertEqual(card.content.easels.count, 0)
            incognito.dismissOverlay()
            AereMotion.finishAll()

            // The normal card doesn't list the private download.
            let normalCard = try await openLibrary(normal, in: normal.window!)
            XCTAssertEqual(normalCard.content.downloads.filter { $0.item.isPrivate }.count, 0)
            normal.dismissOverlay()
            AereSettings.shared.setLibrarySection(LibrarySection.downloads.rawValue)
        }

        try await scenario("AdversarialLibraryQAE2ETests.testAnotherProfilesItemsAreNotListed") {
            let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            let workspace = try workspace
            let home = browser.currentSpace
            let homeEasel = try seedEasel("Home Sketchbook", in: browser)
            let homeCapture = try seedCapture("Home capture", in: browser)
            let work = try workspace.createProfile(name: "Work")
            let workSpace = try workspace.createSpace(name: "Work Space", theme: .blue, profileID: work.id)
            browser.switchToSpace(workSpace.id)
            let workEasel = try seedEasel("Work Sketchbook", in: browser)
            let workNote = try seedNote("Work Note\nbody", in: browser)
            let workCapture = try seedCapture("Work capture", in: browser)
            try await archive(workNote, in: browser)

            let card = try await openLibrary(browser, in: window)
            XCTAssertEqual(Set(card.content.easels.map(\.id)), [workEasel])
            XCTAssertEqual(Set(card.content.captures.map(\.id)), [workCapture.id])
            browser.dismissOverlay()
            AereMotion.finishAll()
            browser.switchToSpace(home.id)
            let homeCard = try await openLibrary(browser, in: window)
            XCTAssertEqual(Set(homeCard.content.easels.map(\.id)), [homeEasel])
            XCTAssertEqual(Set(homeCard.content.captures.map(\.id)), [homeCapture.id])
            XCTAssertFalse(homeCard.content.notes.contains { $0.id == workNote }, "An archived Note of another profile is not listed")
            browser.dismissOverlay()
        }

    }

    // MARK: Hostile pictures and documents

    func testHostilePicturesAndEaselDocumentsNeverBreakTheCard() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let store = try XCTUnwrap(workspace.captures)
        let profileID = browser.currentSpace.profileID
        let corrupt = try seedCapture("Corrupt picture", in: browser, png: Data("not a png at all".utf8))
        let truncated = try seedCapture("Truncated picture", in: browser, png: pngData(width: 200, height: 200).prefix(120))
        let wide = try seedCapture("Very wide", in: browser, png: pngData(width: 16_384, height: 8))
        let tall = try seedCapture("Very tall", in: browser, png: pngData(width: 8, height: 16_384))
        let orphanSidecar = try seedCapture("Sidecar only", in: browser)
        try FileManager.default.removeItem(at: store.fileURL(profileID: profileID, id: orphanSidecar.id))
        let orphanPicture = store.fileURL(profileID: profileID, id: UUID())
        try pngData().write(to: orphanPicture)

        // An Easel with 5,000 strokes and 5,000 cards, odd point arrays and absurd coordinates.
        let easel = try seedEasel("Heavy Sketchbook", in: browser)
        var document = EaselDocument()
        for index in 0..<5_000 {
            let big = Double(index % 3 == 0 ? Double.greatestFiniteMagnitude : Double(index))
            document.strokes.append(.init(points: [Double(index), Double(index), big, -big, 1.5], pressures: nil))
            document.texts.append(.init(x: -big, y: big, text: "t\(index)", width: big, height: -big))
        }
        document.strokes.append(.init(points: [], pressures: nil))
        document.strokes.append(.init(points: [1], pressures: nil))
        workspace.updateEasel(easel, document: document)
        let empty = try seedEasel("Empty Sketchbook", in: browser)

        let card = try await openLibrary(browser, in: window)
        choose(.captures, in: window)
        XCTAssertEqual(card.content.captures.count, 4, "Listed: corrupt, truncated, wide, tall (a sidecar without a picture and a picture without a sidecar aren't)")
        XCTAssertFalse(card.content.captures.contains { $0.id == orphanSidecar.id })
        for capture in [corrupt, truncated, wide, tall] { card.selectCapture(capture.id) }
        window.layoutIfNeeded()
        _ = await waitUntil(timeout: 1) { false }
        XCTAssertNotNil(browser.libraryCard, "Alive after decoding hostile pictures")
        _ = (corrupt, truncated)
        choose(.easels, in: window)
        window.layoutIfNeeded()
        XCTAssertNotNil(row(.easels, easel, in: window))
        XCTAssertNotNil(row(.easels, empty, in: window))
        let preview = EaselPreview(document)
        XCTAssertLessThanOrEqual(preview.strokes.count, EaselPreview.maxStrokes)
        XCTAssertLessThanOrEqual(preview.boxes.count, EaselPreview.maxBoxes)
        for stroke in preview.strokes { XCTAssertLessThanOrEqual(stroke.count, EaselPreview.maxPointsPerStroke + 1) }
        saveSnapshot(window: window, "m14-library-hostile-easel")
        browser.dismissOverlay()
        _ = await waitUntil(timeout: 0.3) { false }
        XCTAssertEqual(browser.library.openCount, 1)
    }

    // MARK: Interaction

    /// [testEscapeFromTheFocusedSearchFieldClosesTheCardAndCommandBarAndPeekAreHandled] 
    /// [testTheLibraryOverTheCapturePickerLeavesNeitherStuck] 
    /// [testAskingWhileTheCardAnimatesInAndOutLeavesNothingBehind] 
    func testEscapeCapturePickerAndAnimationsLeaveNothingStuck() async throws {
        try await scenario("AdversarialLibraryQAE2ETests.testEscapeFromTheFocusedSearchFieldClosesTheCardAndCommandBarAndPeekAreHandled") {
            let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            try await openLibrary(browser, in: window)
            try typeSearch("abc", in: window)
            driver.pressKey("\u{1b}", keyCode: 53, in: window)
            XCTAssertNil(browser.libraryCard, "Esc in the search field closes the card (the typed text goes with it)")

            // Over the Command Bar: the bar closes, the card opens.
            browser.showCommandBar(.newTab)
            XCTAssertTrue(browser.commandBar.isVisible)
            browser.showLibrary()
            XCTAssertFalse(browser.commandBar.isVisible)
            XCTAssertNotNil(browser.libraryCard)
            // And the Command Bar over the Library closes the card and its capture-notice hook.
            browser.showCommandBar(.newTab)
            XCTAssertNil(browser.libraryCard)
            XCTAssertNil(browser.capture.libraryNoticeOwner, "A closed card no longer owns the capture notice line")
            browser.commandBar.dismiss()
            AereMotion.finishAll()

            // Over a Peek.
            let source = try await openTabAndWait(fixtureURL("/peek-source"))
            _ = source
            browser.showPeek(fixtureURL("/"))
            XCTAssertNotNil(browser.peek)
            browser.showLibrary()
            XCTAssertNotNil(browser.libraryCard)
            XCTAssertNil(browser.peek, "One overlay at a time: the Library replaces the Fold, as every other card does")
            browser.showLibrary()
            XCTAssertNil(browser.libraryCard)
        }

        try await scenario("AdversarialLibraryQAE2ETests.testTheLibraryOverTheCapturePickerLeavesNeitherStuck") {
            registerCaptureFixtures()
            let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            _ = try await openCapturePage("/capture/blocks")
            XCTAssertTrue(driver.sendKeyEquivalent(characters: "2", modifierFlags: [.command, .shift], in: window))
            let picker = await waitForPicker(in: browser)
            XCTAssertTrue(picker, "The region picker is up")
            _ = driver.sendKeyEquivalent(characters: "l", modifierFlags: [.command, .shift], in: window)
            // Whatever order they end up in, Esc twice leaves a clean window.
            for _ in 0..<2 { driver.pressKey("\u{1b}", keyCode: 53, in: window) }
            _ = await waitUntil(timeout: 2) { false }
            XCTAssertNil(browser.capture.overlay, "No picker veil left")
            XCTAssertNil(browser.libraryCard, "No Library left")
            XCTAssertFalse(browser.capture.isRunning)
            XCTAssertNil(browser.capture.libraryNoticeOwner)
        }

        try scenario("AdversarialLibraryQAE2ETests.testAskingWhileTheCardAnimatesInAndOutLeavesNothingBehind") {
            AereMotion.durationOverride = 0.4
            AereMotion.holdsClock = true
            let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            for _ in 0..<3 {
                browser.showLibrary()          // opening
                XCTAssertNotNil(browser.libraryCard)
                AereMotion.advanceAll(toFraction: 0.4)
                browser.showLibrary()          // asked while animating in: closes
                XCTAssertNil(driver.findView(identifier: "aere.libraryOverlay", in: window), "Closing hides it from queries at once")
                browser.showLibrary()          // asked while animating out: opens again
                AereMotion.advanceAll(toFraction: 0.5)
                browser.dismissOverlay()
                AereMotion.finishAll()
            }
            AereMotion.finishAll()
            XCTAssertNil(browser.rootView.overlay)
            XCTAssertEqual(AereMotion.activeCount, 0)
            XCTAssertEqual(window.contentView?.subviews.filter { $0.identifier?.rawValue == "aere.libraryOverlay" }.count, 0)
        }

    }

    func testANarrowAndShortWindowKeepsTheCardInsideAndEveryIdIsUnique() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Dark", "--reduce-motion"])
        let browser = try browser
        let long = String(repeating: "Very long title ", count: 30)
        let easel = try seedEasel(long, in: browser)
        try seedNote(long + "\n" + long, in: browser)
        try seedCapture(long, in: browser, url: "http://localhost/" + String(repeating: "a", count: 500))
        window.setContentSize(NSSize(width: 560, height: 420))
        window.layoutIfNeeded()
        let card = try await openLibrary(browser, in: window)
        window.layoutIfNeeded()
        let rect = card.convert(card.bounds, to: nil)
        let content = window.contentView?.bounds ?? .zero
        XCTAssertTrue(content.insetBy(dx: -1, dy: -1).contains(rect), "Card \(rect) inside the window \(content)")
        var seen: [String: Int] = [:]
        for section in LibrarySection.allCases {
            choose(section, in: window)
            func visit(_ view: NSView) {
                if let id = view.identifier?.rawValue, id.hasPrefix("aere.") { seen[id, default: 0] += 1 }
                view.subviews.forEach(visit)
            }
            visit(card)
        }
        // Rows of different sections never share an id; within one section ids are unique.
        for section in LibrarySection.allCases {
            choose(section, in: window)
            var ids: [String] = []
            func collect(_ view: NSView) {
                if let id = view.identifier?.rawValue, id.hasPrefix("aere.library") { ids.append(id) }
                view.subviews.forEach(collect)
            }
            collect(card)
            XCTAssertEqual(ids.count, Set(ids).count, "Duplicate ids in \(section.title): \(ids.filter { id in ids.filter { $0 == id }.count > 1 })")
        }
        // History's three filters keep their words apart, also at the smallest size.
        choose(.history, in: window)
        window.layoutIfNeeded()
        let filters = try LibraryHistoryFilter.allCases.map { option in
            try XCTUnwrap(driver.findView(identifier: "aere.library.historyFilter.\(option.rawValue)", in: window) as? LibrarySegmentButton)
        }
        for filter in filters {
            // (`preferredWidth` is the words and 12 pt on each side of them.)
            XCTAssertGreaterThanOrEqual(filter.frame.width - (filter.preferredWidth - 24), 8, "Room round the words of \(filter.accessibilityLabel() ?? "")")
            XCTAssertLessThanOrEqual(filter.frame.maxX, (filter.superview?.bounds.width ?? 0) + 0.5)
        }
        saveSnapshot(window: window, "library-narrow-history-dark")
        // The title is whole and its red line ends with it; a create button without room for its words is a plus sign, and
        // still says what it makes.
        func checkTitleRow(_ section: LibrarySection, _ size: String) throws -> Bool {
            let words = try XCTUnwrap(section.createTitle)
            let pill = card.createButton!
            let titleWidth = ceil(card.titleLabel.attributedStringValue.size().width)
            XCTAssertLessThanOrEqual(titleWidth, card.titleLabel.frame.width, "\(section.title), \(size): the whole title")
            XCTAssertLessThanOrEqual(card.wave.frame.maxX, card.titleLabel.frame.minX + titleWidth, "\(section.title), \(size): the line ends with the title")
            XCTAssertGreaterThanOrEqual(pill.frame.minX, card.titleLabel.frame.maxX, "\(section.title), \(size): clear of the title")
            XCTAssertEqual(pill.frame.maxX, card.searchBox.frame.maxX, accuracy: 1, "\(section.title), \(size): at the pane's edge")
            XCTAssertEqual(pill.accessibilityLabel(), words)
            XCTAssertEqual(pill.toolTip, words)
            XCTAssertTrue(["＋", "＋ \(words)"].contains(pill.title), pill.title)
            return pill.title != "＋"
        }
        let making = LibrarySection.allCases.filter { $0.createTitle != nil }
        for section in making {
            choose(section, in: window)
            let hasWords = try checkTitleRow(section, "narrow")
            if section == .easels { XCTAssertFalse(hasWords, "No room for New Sketchbook") }
        }
        // With room again the words are back, one pill fading into the other; and away again.
        choose(.easels, in: window)
        AereMotion.durationOverride = 0.4
        AereMotion.holdsClock = true
        defer {
            AereMotion.durationOverride = nil
            AereMotion.holdsClock = false
        }
        /// The words just came or went: one fade, and no old pill over the title.
        func checkFade(ghosts: Int, _ size: String) {
            XCTAssertNotNil(card.createSettle, "\(size): the words fade")
            let left = card.subviews.filter { $0 is InkGhostView }
            XCTAssertEqual(left.count, ghosts, size)
            let titleEnd = card.titleLabel.frame.minX + ceil(card.titleLabel.attributedStringValue.size().width)
            for ghost in left { XCTAssertGreaterThanOrEqual(ghost.frame.minX, titleEnd, "\(size): clear of the title") }
            AereMotion.finishAll()
            XCTAssertNil(card.createSettle)
            XCTAssertFalse(card.subviews.contains { $0 is InkGhostView })
        }
        func resize(_ width: CGFloat, _ height: CGFloat) {
            window.setContentSize(NSSize(width: width, height: height))
            window.layoutIfNeeded()
        }
        resize(1100, 720)
        XCTAssertTrue(try checkTitleRow(.easels, "wide"))
        checkFade(ghosts: 1, "wide")
        // Narrower bit by bit, as by hand: the old pill fades beside the title.
        var width: CGFloat = 1100
        while card.createButton.title != "＋", width > 560 {
            width -= 10
            resize(width, 720)
        }
        XCTAssertFalse(try checkTitleRow(.easels, "just too narrow"))
        checkFade(ghosts: 1, "just too narrow")
        // In one jump the old pill would lie over the title: it goes at once, and the plus sign fades in.
        resize(1100, 720)
        AereMotion.finishAll()
        resize(560, 420)
        XCTAssertFalse(try checkTitleRow(.easels, "narrow in one jump"))
        checkFade(ghosts: 0, "narrow in one jump")
        window.setContentSize(NSSize(width: 1100, height: 720))
        window.layoutIfNeeded()
        AereMotion.finishAll()
        for section in making {
            choose(section, in: window)
            AereMotion.finishAll()
            XCTAssertTrue(try checkTitleRow(section, "wide"), "\(section.title): its words")
        }
        AereMotion.durationOverride = nil
        AereMotion.holdsClock = false
        window.setContentSize(NSSize(width: 560, height: 420))
        window.layoutIfNeeded()
        choose(.easels, in: window)
        let rowView = try XCTUnwrap(row(.easels, easel, in: window))
        XCTAssertFalse((rowView.accessibilityLabel() ?? "").isEmpty)
        let button = try XCTUnwrap(driver.findView(identifier: "aere.libraryDeleteButton.easels.\(easel.uuidString)", in: window))
        XCTAssertFalse((button.accessibilityLabel() ?? "").isEmpty)
        saveSnapshot(window: window, "m14-library-narrow-dark")
        browser.dismissOverlay()
    }

    func testDownloadsFollowCancelAndFinishWhileTheCardIsOpen() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let engine = try XCTUnwrap(browser.engine as? WebKitTabEngine)
        let card = try await openLibrary(browser, in: window)
        choose(.downloads, in: window)
        browser.openTab(url: fixtureURL("/download/slow-large.bin"))
        let started = await waitUntil(timeout: 10) { engine.downloads.items.contains { $0.status == .inProgress } }
        XCTAssertTrue(started)
        let item = try XCTUnwrap(engine.downloads.items.first)
        let listed = await waitUntil(timeout: 5) { self.row(.downloads, item.id, in: window) != nil }
        XCTAssertTrue(listed, "A download that starts while the card is open is listed")
        XCTAssertNotNil(driver.findView(identifier: "aere.libraryCancelButton.downloads.\(item.id.uuidString)", in: window))
        // Removing a running download is refused; cancelling works and the row then offers Remove.
        XCTAssertFalse(engine.downloads.items.isEmpty)
        engine.downloads.remove(item)
        XCTAssertTrue(engine.downloads.items.contains { $0.id == item.id }, "A running download can't be removed")
        XCTAssertTrue(driver.pressElement(identifier: "aere.libraryCancelButton.downloads.\(item.id.uuidString)", in: window))
        let cancelled = await waitUntil(timeout: 10) { item.status == .cancelled }
        XCTAssertTrue(cancelled)
        let removable = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.libraryRemoveButton.downloads.\(item.id.uuidString)", in: window) != nil }
        XCTAssertTrue(removable)
        // Return in the search field on a cancelled download opens nothing.
        let opened = engine.downloads.openedURLs.count
        card.activateFirst()
        XCTAssertEqual(engine.downloads.openedURLs.count, opened)
        XCTAssertTrue(driver.pressElement(identifier: "aere.libraryRemoveButton.downloads.\(item.id.uuidString)", in: window))
        XCTAssertTrue(engine.downloads.items.isEmpty)
        XCTAssertEqual(browser.undoToasts.last?.message, "Removed “\(item.displayName)” from the list", "There is no file to speak of")
        browser.dismissOverlay()
    }

    // MARK: Persistence and lifetime

}

@testable import Aere_Browser
import AppKit
import Foundation
import SQLite3
import WebKit
import XCTest

/// (M15b QA, M15 follow-ups) Easel documents under stress: hostile names, picture paths that try to leave their folder,
/// huge documents, one Easel in two windows, deletions under an open Easel (#349); a version-13 database with inline,
/// junk and damaged Easels migrating, and a v15 database opened twice (#336); a damaged document kept byte for byte
/// until the first edit, then copied to `damaged-<ms>.json` with a notice (#362). From the former
/// AdversarialM15bE2ETests and M15FollowUpsE2ETests (via the web / shell streams' Pending classes).
@MainActor
extension EaselsE2ETests {
    /// Merged from: AdversarialM15bE2ETests.testEaselNamesPathsHugeDocumentsTwoWindowsAndDeletionsUnderAnOpenEasel,
    /// AdversarialM15bE2ETests.testAVersion13DatabaseWithDamagedEaselsMigratesAndAV15DatabaseOpensTwice,
    /// M15FollowUpsE2ETests.testADamagedEaselKeepsItsBytesUntilAnEditThenKeepsThemInAFileAndSaysSo.
    /// Guards lessons: #349 (other windows' canvases follow each save), #336 (v15 migration skipped when the column
    /// exists), #362 (a damaged Easel keeps its bytes until the first edit, which copies them aside and says so).
    func testHostileDamagedAndLegacyEaselDocuments() async throws {
        try await scenario("AdversarialM15bE2ETests.testEaselNamesPathsHugeDocumentsTwoWindowsAndDeletionsUnderAnOpenEasel (#349)") {
            self.resetHooks()
            try await self.m15b_EaselNamesPathsHugeDocumentsTwoWindowsAndDeletionsUnderAnOpenEasel()
        }
        try await scenario("AdversarialM15bE2ETests.testAVersion13DatabaseWithDamagedEaselsMigratesAndAV15DatabaseOpensTwice (#336)") {
            self.resetHooks()
            try await self.m15b_Version13DatabaseWithDamagedEaselsMigratesAndAV15DatabaseOpensTwice()
        }
        try await scenario("M15FollowUpsE2ETests.testADamagedEaselKeepsItsBytesUntilAnEditThenKeepsThemInAFileAndSaysSo (#362)") {
            self.resetHooks()
            try await self.followUps_DamagedEaselKeepsItsBytesUntilAnEditThenKeepsThemInAFileAndSaysSo()
        }
    }

    // MARK: Helpers

    private func sqlite(_ file: URL, _ sql: String) {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        var error: UnsafeMutablePointer<CChar>?
        let status = sqlite3_exec(db, sql, nil, nil, &error)
        XCTAssertEqual(status, SQLITE_OK, error.map { String(cString: $0) } ?? sql)
        sqlite3_free(error)
        sqlite3_close(db)
    }

    private func userVersion(_ file: URL) -> Int {
        var db: OpaquePointer?
        var statement: OpaquePointer?
        defer {
            sqlite3_finalize(statement)
            sqlite3_close(db)
        }
        guard sqlite3_open(file.path, &db) == SQLITE_OK,
              sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &statement, nil) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW else { return -1 }
        return Int(sqlite3_column_int(statement, 0))
    }

    /// The stored `easels.document` bytes of the Easel titled `title`.
    private func storedDocument(_ file: URL, title: String) -> Data? {
        var db: OpaquePointer?
        var statement: OpaquePointer?
        defer {
            sqlite3_finalize(statement)
            sqlite3_close(db)
        }
        guard sqlite3_open(file.path, &db) == SQLITE_OK,
              sqlite3_prepare_v2(db, "SELECT document FROM easels WHERE title = ?", -1, &statement, nil) == SQLITE_OK
        else { return nil }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, title, -1, transient)
        guard sqlite3_step(statement) == SQLITE_ROW, let bytes = sqlite3_column_blob(statement, 0) else { return nil }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
    }

    /// A 32-bit solid PNG of `size` px (CoreGraphics fill, lesson #333).
    private func png(_ size: Int, red: CGFloat = 0.1, green: CGFloat = 0.5, blue: CGFloat = 0.9) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
        context.cgContext.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
        context.cgContext.fill(CGRect(x: 0, y: 0, width: size, height: size))
        context.flushGraphics()
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    private static let documentsBidiAndControls: Set<UInt32> = [0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068,
                                                       0x2069, 0x200E, 0x200F, 0x0A, 0x0D, 0x09]

    private func isClean(_ text: String) -> Bool {
        !text.unicodeScalars.contains { Self.documentsBidiAndControls.contains($0.value) }
    }

    // MARK: Parts

    /// Was AdversarialM15bE2ETests.testEaselNamesPathsHugeDocumentsTwoWindowsAndDeletionsUnderAnOpenEasel (#349).
    private func m15b_EaselNamesPathsHugeDocumentsTwoWindowsAndDeletionsUnderAnOpenEasel() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let window = try mainWindow(of: browser)
        let workspace = try workspace
        let images = try XCTUnwrap(workspace.easelImages)
        let easelID = try XCTUnwrap(browser.newEasel())
        let canvas = try shownCanvas(in: window)

        // Names.
        for blank in ["", "   ", "\n\t", "\u{202E}\u{202C}", "\u{2028}"] {
            XCTAssertThrowsError(try workspace.renameEasel(easelID, to: blank), blank.debugDescription)
        }
        try workspace.renameEasel(easelID, to: String(repeating: "Ω", count: 500))
        XCTAssertEqual(workspace.items[easelID]?.title.count, 120)
        try workspace.renameEasel(easelID, to: "\u{202E}draob\u{202C} trip\nplan\u{0}")
        let renamed = try XCTUnwrap(workspace.items[easelID]?.title)
        XCTAssertTrue(isClean(renamed) && !renamed.contains("\u{0}"), renamed.debugDescription)
        try workspace.renameEasel(easelID, to: "../../../aere.sqlite")
        XCTAssertEqual(canvas.title, "../../../aere.sqlite", "Only a title: no path is made from it")
        try workspace.renameEasel(easelID, to: "لوحة الرحلة 🧳")
        XCTAssertEqual(canvas.title, "لوحة الرحلة 🧳")
        saveSnapshot(window: window, "m15bqa-easel-rtl-title")

        // Picture names that try to leave the Easel's folder are never resolved, read or deleted.
        let profileID = try XCTUnwrap(workspace.items[easelID]?.profileID)
        let uuid = UUID().uuidString
        for bad in ["../../aere.sqlite", "/etc/passwd", "x.png", "\(uuid).png/../../../a.png", "\(uuid).PNG", "..\(uuid).png",
                    "\(uuid).png\u{0}", "\(uuid)/.png", "%2e%2e/\(uuid).png", ""] {
            XCTAssertNil(workspace.easelImageURL(easelID: easelID, fileName: bad), bad.debugDescription)
        }
        let folder = images.folder(profileID: profileID, easelID: easelID)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sentinelInside = folder.appendingPathComponent("notes.txt")
        let sentinelOutside = images.root.appendingPathComponent("escape.png")
        try Data("keep".utf8).write(to: sentinelInside)
        try Data("keep".utf8).write(to: sentinelOutside)
        var hostile = EaselDocument()
        hostile.clips.append(.init(x: 300, y: 40, url: "https://example.com/", title: "Hostile", imageFile: "../../escape.png"))
        hostile.clips.append(.init(x: 300, y: 240, url: "javascript:alert(1)", title: "Script clip", imageFile: "/etc/passwd"))
        canvas.setDocument(hostile)
        workspace.updateEasel(easelID, document: EaselDocument(), undo: [])
        images.drain()
        XCTAssertTrue(FileManager.default.fileExists(atPath: sentinelInside.path), "Prune deletes only names it wrote")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sentinelOutside.path), "Nothing outside the folder")

        // A huge document: 300 clips and 3,000 strokes load and draw.
        var huge = EaselDocument()
        for index in 0..<300 {
            huge.clips.append(.init(x: Double(index % 20) * 40, y: Double(index / 20) * 40, url: "https://example.com/\(index)",
                                    title: "Clip \(index)"))
        }
        for index in 0..<3000 {
            huge.strokes.append(.init(points: (0..<20).flatMap { [Double(index % 400) + Double($0), Double(index / 10) + Double($0)] }))
        }
        let hugeStart = Date()
        canvas.setDocument(huge)
        window.layoutIfNeeded()
        XCTAssertEqual(canvas.board.cards.count, 300)
        XCTAssertNotNil(driver.captureBitmap(for: canvas.board))
        XCTAssertLessThan(Date().timeIntervalSince(hugeStart), 20)
        // Undo bounds: 70 steps keep 50; the stored history stays under 512 KB (estimated).
        workspace.updateEasel(easelID, document: EaselDocument(), undo: [])
        let small = try XCTUnwrap(browser.newEasel())
        let smallCanvas = try shownCanvas(in: window)
        for index in 0..<70 { smallCanvas.addText("note \(index)") }
        XCTAssertEqual(smallCanvas.undoStack.count, EaselCanvasView.undoLimit)
        for _ in 0..<6 { smallCanvas.addText(String(repeating: "big ", count: 50_000)) }
        XCTAssertLessThanOrEqual(smallCanvas.undoStack.reduce(0) { $0 + $1.estimatedBytes }, EaselCanvasView.undoByteLimit)
        XCTAssertEqual(workspace.easelUndo(small), smallCanvas.undoStack, "What is kept is what is saved")

        // (#349) Two windows on one Easel: a clip added in the first stays (picture and all) when the second edits.
        let shared = try XCTUnwrap(browser.newEasel())
        let first = try shownCanvas(in: window)
        let second = try XCTUnwrap(app.openBrowserWindow())
        let secondWindow = try mainWindow(of: second)
        second.selectTab(id: shared)
        let other = try shownCanvas(in: secondWindow)
        XCTAssertFalse(first === other)
        let clipID = UUID()
        let file = try XCTUnwrap(workspace.storeEaselImage(try png(40, red: 0.9, green: 0.4, blue: 0.1), easelID: shared, clipID: clipID))
        var withClip = first.document
        withClip.clips.append(.init(id: clipID, x: 300, y: 40, url: "https://example.com/", title: "Shared clip", imageFile: file))
        first.setDocument(withClip)
        XCTAssertEqual(other.document.clips.map(\.id), [clipID], "The other window's canvas shows the new clip")
        other.addText("From the second window")
        images.drain()
        let pictureURL = try XCTUnwrap(workspace.easelImageURL(easelID: shared, fileName: file))
        XCTAssertTrue(images.fileExists(pictureURL), "The picture isn't pruned by the other window's save")
        XCTAssertEqual(workspace.easelDocument(shared).clips.count, 1)
        XCTAssertEqual(workspace.easelDocument(shared).texts.count, 1)
        XCTAssertEqual(first.document, other.document)
        other.undo()
        XCTAssertEqual(first.document.texts.count, 0, "Undo in one window shows in the other")
        XCTAssertEqual(first.undoStack, other.undoStack)
        second.window?.close()

        // A Space deleted while its Easel is open.
        let home = browser.currentSpace
        let doomed = try workspace.createSpace(name: "Doomed", theme: .green, profileID: home.profileID)
        browser.switchToSpace(doomed.id)
        let doomedEasel = try XCTUnwrap(browser.newEasel())
        let doomedFile = try XCTUnwrap(workspace.storeEaselImage(try png(20), easelID: doomedEasel, clipID: UUID()))
        let doomedFolder = try XCTUnwrap(workspace.easelImageURL(easelID: doomedEasel, fileName: doomedFile)).deletingLastPathComponent()
        XCTAssertNotNil(driver.findView(identifier: "aere.easelCanvas", in: window))
        try workspace.deleteSpace(doomed.id)
        XCTAssertNotEqual(browser.currentSpaceID, doomed.id)
        XCTAssertNil(workspace.items[doomedEasel])
        images.drain()
        XCTAssertFalse(FileManager.default.fileExists(atPath: doomedFolder.path), "Its pictures went with it")
        // …and a profile.
        let profile = try workspace.createProfile(name: "Temporary")
        let profileSpace = try workspace.createSpace(name: "Temporary Space", theme: .green, profileID: profile.id)
        browser.switchToSpace(profileSpace.id)
        let profileEasel = try XCTUnwrap(browser.newEasel())
        _ = try XCTUnwrap(workspace.storeEaselImage(try png(20), easelID: profileEasel, clipID: UUID()))
        var deleted = false
        try workspace.deleteProfile(profile.id) { _ in deleted = true }
        let done = await waitUntil(timeout: 10) { deleted }
        XCTAssertTrue(done)
        images.drain()
        XCTAssertFalse(FileManager.default.fileExists(atPath: images.root.appendingPathComponent(profile.id.uuidString).path))
        XCTAssertNil(workspace.items[profileEasel])
        XCTAssertNotNil(browser.window)
    }

    /// Was AdversarialM15bE2ETests.testAVersion13DatabaseWithDamagedEaselsMigratesAndAV15DatabaseOpensTwice (#336).
    private func m15b_Version13DatabaseWithDamagedEaselsMigratesAndAV15DatabaseOpensTwice() async throws {
        let storage = UUID()
        _ = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try browser
        var workspace = try workspace
        let space = browser.currentSpace
        let store = try XCTUnwrap(app.store)
        let file = app.launchOptions.databaseURL

        // Four Easels as an older Aere left them: plain, inline picture, junk + 5 MB inline pictures, damaged JSON.
        func legacy(_ title: String, _ document: EaselDocument) -> UUID {
            let item = workspace.newEasel(in: space)
            try? workspace.renameEasel(item.id, to: title)
            store.saveEasel(EaselRecord(id: item.id, spaceID: space.id, title: title, document: document, createdAt: Date(),
                                        updatedAt: Date()))
            return item.id
        }
        let plain = legacy("Plain", EaselDocument(texts: [.init(x: 10, y: 10, text: "hello")]))
        let picture = try png(30)
        let inlineClip = EaselDocument.Clip(x: 1, y: 1, url: "https://example.com/", title: "Inline", image: picture)
        let inline = legacy("Inline", EaselDocument(clips: [inlineClip]))
        let junkClip = EaselDocument.Clip(x: 1, y: 1, url: "https://example.com/", title: "Junk", image: Data("not a png".utf8))
        let bigClip = EaselDocument.Clip(x: 1, y: 200, url: "https://example.com/", title: "Big", image: Data(count: 5 * 1_048_576))
        let junk = legacy("Junk", EaselDocument(clips: [junkClip, bigClip]))
        let damaged = legacy("Damaged", EaselDocument())
        store.flush()
        teardownSession(removeStorage: false)

        // Back to v13: no undo column; one document damaged in place.
        sqlite(file, """
            ALTER TABLE easels DROP COLUMN undo;
            ALTER TABLE split_groups DROP COLUMN grid_fractions;
            ALTER TABLE split_groups DROP COLUMN layout;
            UPDATE easels SET document = CAST('{"texts": [ {"image": "' AS BLOB) WHERE title = 'Damaged';
            PRAGMA user_version = 13;
            """)
        XCTAssertEqual(userVersion(file), 13)
        startSession(arguments: ["-AppleInterfaceStyle", "Light", "--ui-testing-storage-id=\(storage.uuidString)"])
        XCTAssertNil(app.storeIssue, "A v13 database with damaged Sketchbooks opens")
        workspace = try self.workspace
        browser = try self.browser
        XCTAssertEqual(workspace.easelDocument(plain).texts.first?.text, "hello")
        let moved = try XCTUnwrap(workspace.easelDocument(inline).clips.first)
        XCTAssertNil(moved.image)
        let movedURL = try XCTUnwrap(workspace.easelImageURL(easelID: inline, fileName: try XCTUnwrap(moved.imageFile)))
        XCTAssertEqual(try Data(contentsOf: movedURL), picture)
        let junkDoc = workspace.easelDocument(junk)
        XCTAssertEqual(junkDoc.clips.count, 2)
        XCTAssertTrue(junkDoc.clips.allSatisfy { $0.image == nil && $0.imageFile != nil }, "Junk and huge pictures moved out too")
        XCTAssertEqual(workspace.easelDocument(damaged), EaselDocument(), "A damaged document opens empty")
        XCTAssertNotNil(workspace.items[damaged], "…and the Sketchbook is still there")
        // The junk picture's card shows no picture, without trouble.
        browser.selectTab(id: junk)
        let window = try mainWindow(of: browser)
        let junkCard = try XCTUnwrap(driver.findView(identifier: "aere.easelClipCard.0", in: window) as? EaselClipCardView)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertNil(junkCard.picture)
        try XCTUnwrap(app.store).flush()
        teardownSession(removeStorage: false)
        XCTAssertEqual(userVersion(file), AereStore.schemaVersion)

        // (#336) Set back to 14 by hand with the v15 column still there: opens.
        sqlite(file, "PRAGMA user_version = 14;")
        startSession(arguments: ["-AppleInterfaceStyle", "Light", "--ui-testing-storage-id=\(storage.uuidString)"])
        XCTAssertNil(app.storeIssue)
        XCTAssertEqual(try self.workspace.easelDocument(plain).texts.first?.text, "hello")

        // The same v15 database opened a second time while the session has it open.
        let (twice, snapshot) = try await AereStore.open(at: file, seedDefaults: false)
        XCTAssertEqual(Set(snapshot.easels.map(\.id)), Set([plain, inline, junk, damaged]))
        twice.close()
        let sessionStore = try XCTUnwrap(app.store)
        try self.workspace.renameEasel(plain, to: "Still Writable")
        let written = await waitUntilAsync { await sessionStore.storedEasels().first { $0.id == plain }?.title == "Still Writable" }
        XCTAssertTrue(written, "The session's store still writes after the second open closed")
    }

    /// Was M15FollowUpsE2ETests.testADamagedEaselKeepsItsBytesUntilAnEditThenKeepsThemInAFileAndSaysSo (#362).
    private func followUps_DamagedEaselKeepsItsBytesUntilAnEditThenKeepsThemInAFileAndSaysSo() async throws {
        let storage = UUID()
        _ = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try browser
        var workspace = try workspace
        let file = app.launchOptions.databaseURL
        let easel = workspace.newEasel(in: browser.currentSpace)
        let id = easel.id
        try workspace.renameEasel(id, to: "Trip")
        let clipID = UUID()
        let picture = try XCTUnwrap(workspace.storeEaselImage(Self.pngData(), easelID: id, clipID: clipID))
        workspace.updateEasel(id, document: EaselDocument(clips: [.init(id: clipID, x: 10, y: 10, url: "https://example.com/",
                                                                          title: "Clip", imageFile: picture)]))
        let images = try XCTUnwrap(workspace.easelImages)
        images.drain()
        let pictureURL = try XCTUnwrap(workspace.easelImageURL(easelID: id, fileName: picture))
        XCTAssertTrue(FileManager.default.fileExists(atPath: pictureURL.path))
        try XCTUnwrap(app.store).flush()
        teardownSession(removeStorage: false)

        // The document is damaged on disk (cut off mid-way), mentioning the picture.
        let damaged = #"{"texts":[{"text":"kept words","x":1,"y":2}],"clips":[{"imageFile":"\#(picture)","title":"Cl"#
        sqlite(file, "UPDATE easels SET document = CAST('\(damaged)' AS BLOB) WHERE title = 'Trip';")
        let damagedBytes = Data(damaged.utf8)
        XCTAssertEqual(storedDocument(file, title: "Trip"), damagedBytes)

        // It opens empty, says why, and saving nothing (opening, renaming, relaunching) leaves the bytes alone.
        startSession(arguments: ["-AppleInterfaceStyle", "Light", "--ui-testing-storage-id=\(storage.uuidString)"])
        XCTAssertNil(app.storeIssue)
        browser = try self.browser
        workspace = try self.workspace
        var window = try mainWindow(of: browser)
        XCTAssertEqual(workspace.easelDocument(id), EaselDocument())
        browser.selectTab(id: id)
        window.layoutIfNeeded()
        var notice = try XCTUnwrap(driver.findView(identifier: "aere.easelDamagedNotice", in: window) as? ScribbleBanner)
        XCTAssertFalse(notice.isHidden)
        XCTAssertTrue(notice.message?.contains("couldn't be read") == true, notice.message ?? "nil")
        saveSnapshot(window: window, "m15f-easel-damaged-notice")
        try workspace.renameEasel(id, to: "Trip Plans")
        try XCTUnwrap(app.store).flush()
        teardownSession(removeStorage: false)
        XCTAssertEqual(storedDocument(file, title: "Trip Plans"), damagedBytes, "A rename keeps the damaged bytes")
        startSession(arguments: ["-AppleInterfaceStyle", "Light", "--ui-testing-storage-id=\(storage.uuidString)"])
        browser = try self.browser
        workspace = try self.workspace
        window = try mainWindow(of: browser)
        browser.selectTab(id: id)
        try XCTUnwrap(app.store).flush()
        XCTAssertEqual(storedDocument(file, title: "Trip Plans"), damagedBytes, "Opening it again saves nothing")
        XCTAssertTrue(FileManager.default.fileExists(atPath: pictureURL.path), "Its picture isn't pruned")

        // The first edit keeps the damaged bytes in a file next to the pictures, then saves.
        let canvas = try XCTUnwrap(driver.findView(identifier: "aere.easelCanvas", in: window) as? EaselCanvasView)
        canvas.addText("fresh start")
        let folder = pictureURL.deletingLastPathComponent()
        let backups = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("damaged-") }
        XCTAssertEqual(backups.count, 1, "\(backups)")
        let backup = folder.appendingPathComponent(try XCTUnwrap(backups.first))
        XCTAssertEqual(try Data(contentsOf: backup), damagedBytes, "The damaged copy, byte for byte")
        let store = try XCTUnwrap(app.store)
        let saved = await waitUntilAsync {
            await store.storedEasels().first { $0.id == id }?.document.texts.map(\.text) == ["fresh start"]
        }
        XCTAssertTrue(saved, "The edit is saved")
        images.drain()
        try XCTUnwrap(workspace.easelImages).drain()
        XCTAssertTrue(FileManager.default.fileExists(atPath: pictureURL.path), "A picture the kept copy names isn't pruned")
        window.layoutIfNeeded()
        notice = try XCTUnwrap(driver.findView(identifier: "aere.easelDamagedNotice", in: window) as? ScribbleBanner)
        // (Polish 2026-12-13) Plain words: the notice says a copy was kept, without folder or file names.
        XCTAssertTrue(notice.message?.contains("a copy of the damaged Sketchbook was kept") == true, notice.message ?? "nil")
        XCTAssertFalse(notice.message?.contains(backup.lastPathComponent) == true, notice.message ?? "nil")
        canvas.addText("second")
        let backupsAfter = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("damaged-") }
        XCTAssertEqual(backupsAfter.count, 1, "One copy, made once")

        // Next launch: a readable Easel, no notice, the copy still there.
        store.flush()
        teardownSession(removeStorage: false)
        startSession(arguments: ["-AppleInterfaceStyle", "Light", "--ui-testing-storage-id=\(storage.uuidString)"])
        browser = try self.browser
        workspace = try self.workspace
        window = try mainWindow(of: browser)
        XCTAssertEqual(workspace.easelDocument(id).texts.map(\.text), ["fresh start", "second"])
        XCTAssertNil(workspace.easelDamageMessage(id))
        browser.selectTab(id: id)
        window.layoutIfNeeded()
        XCTAssertTrue((driver.findView(identifier: "aere.easelDamagedNotice", in: window) as? ScribbleBanner)?.isHidden ?? true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup.path))
        workspace.updateEasel(id, document: EaselDocument(texts: [.init(x: 1, y: 1, text: "only")]), undo: [])
        try XCTUnwrap(workspace.easelImages).drain()
        XCTAssertTrue(FileManager.default.fileExists(atPath: pictureURL.path), "Still kept for the damaged copy")
    }
}

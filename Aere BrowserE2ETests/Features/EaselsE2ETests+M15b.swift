@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// Scenarios merged out of `EaselsM15bSmokeE2ETests` (see the test list in `EaselsE2ETests.swift`).
@MainActor
extension EaselsE2ETests {
    func partRenameResizeAndUndoSurviveLeavingTheCanvasAndARelaunch() async throws {
        let storageID = UUID()
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try browser
        var window = try mainWindow(of: browser)
        let workspace = try XCTUnwrap(app.workspace)
        let easelID = try XCTUnwrap(browser.newEasel())
        var canvas = try shownCanvas(in: window)

        // Three undoable steps: a note, its text, a resize.
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelAddTextButton", in: window))
        driver.typeText("Pack the bags", into: try textField("aere.easelTextField.0", in: window))
        window.makeFirstResponder(canvas)
        XCTAssertEqual(try textCard_M15b(0, in: window).frame.size, EaselTextCardView.size)
        try resize("aere.easelTextResize.0", by: 120, 60, in: window)
        let resized = try XCTUnwrap(canvas.document.texts.first)
        XCTAssertEqual(resized.width ?? 0, Double(EaselTextCardView.size.width) + 120, accuracy: 1.5)
        XCTAssertEqual(resized.height ?? 0, Double(EaselTextCardView.size.height) + 60, accuracy: 1.5)
        XCTAssertEqual(try textCard_M15b(0, in: window).frame.width, EaselTextCardView.size.width + 120, accuracy: 1.5)
        XCTAssertEqual(canvas.undoStack.count, 3)

        // Limits: far past the maximum, then far below the minimum.
        try resize("aere.easelTextResize.0", by: 2000, 2000, in: window)
        XCTAssertEqual(try textCard_M15b(0, in: window).frame.size, EaselTextCardView.maximumSize)
        try resize("aere.easelTextResize.0", by: -2000, -2000, in: window)
        XCTAssertEqual(try textCard_M15b(0, in: window).frame.size, EaselTextCardView.minimumSize)
        XCTAssertEqual(canvas.document.texts[0].width, Double(EaselTextCardView.minimumSize.width))
        saveSnapshot(window: window, "m15b-easel-resized")
        // Back to the 330 × 170 step (two undos), so the saved history ends there.
        canvas.undo()
        canvas.undo()
        XCTAssertEqual(try textCard_M15b(0, in: window).frame.size,
                       NSSize(width: EaselTextCardView.size.width + 120, height: EaselTextCardView.size.height + 60))

        // Rename from the row's context menu: the row, the canvas title and the store follow.
        try chooseMenuItem("aere.menu.renameEasel", for: .item(easelID), in: browser)
        var name = try textField(SidebarRowRename.fieldIdentifier, in: window)
        XCTAssertEqual(name.stringValue, "Sketchbook", "It is typed over in its row")
        driver.typeText("   ", into: name)
        XCTAssertTrue(driver.performTextCommand(#selector(NSResponder.insertNewline(_:)), in: name))
        XCTAssertEqual(workspace.items[easelID]?.title, "Sketchbook", "An empty name keeps the old one")
        try chooseMenuItem("aere.menu.renameEasel", for: .item(easelID), in: browser)
        name = try textField(SidebarRowRename.fieldIdentifier, in: window)
        driver.typeText("Trip Board", into: name)
        XCTAssertTrue(driver.performTextCommand(#selector(NSResponder.insertNewline(_:)), in: name))
        XCTAssertEqual(workspace.items[easelID]?.title, "Trip Board")
        XCTAssertNotNil(driver.findView(identifier: "aere.easelRow.Trip Board", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.easelRow.Sketchbook", in: window))
        XCTAssertEqual(canvas.title, "Trip Board")
        XCTAssertEqual((driver.findView(identifier: "aere.easelTitle", in: window) as? NSTextField)?.stringValue, "Trip Board")
        saveSnapshot(window: window, "m15b-easel-renamed")

        // Another window builds its own canvas from what was saved: the same history, so undo works there.
        let store = try XCTUnwrap(app.store)
        let saved = await waitUntilAsync {
            guard let record = await store.storedEasels().first(where: { $0.id == easelID }) else { return false }
            return record.title == "Trip Board" && record.undo.count == 3 && record.document == canvas.document
        }
        XCTAssertTrue(saved, "Title, document and history are stored")
        let second = try XCTUnwrap(app.openBrowserWindow())
        let secondWindow = try mainWindow(of: second)
        second.selectTab(id: easelID)
        let otherCanvas = try shownCanvas(in: secondWindow)
        XCTAssertFalse(otherCanvas === canvas)
        XCTAssertEqual(otherCanvas.title, "Trip Board")
        XCTAssertEqual(otherCanvas.undoStack.count, 3)
        XCTAssertTrue(otherCanvas.undoButton.isEnabled)
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelUndoButton", in: secondWindow))
        XCTAssertNil(otherCanvas.document.texts.first?.width, "Undone in the other window: the default size again")
        XCTAssertEqual(workspace.easelDocument(easelID).texts.first?.width, nil)
        secondWindow.close()

        // A relaunch: the history is still there (two steps left), and runs out at the empty board.
        let savedAgain = await waitUntilAsync { await store.storedEasels().first { $0.id == easelID }?.undo.count == 2 }
        XCTAssertTrue(savedAgain)
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        window = try mainWindow(of: browser)
        browser.selectTab(id: easelID)
        canvas = try shownCanvas(in: window)
        XCTAssertEqual(canvas.title, "Trip Board")
        XCTAssertNotNil(driver.findView(identifier: "aere.easelRow.Trip Board", in: window))
        XCTAssertEqual(canvas.document.texts.map(\.text), ["Pack the bags"])
        XCTAssertTrue(canvas.undoButton.isEnabled, "Undo is available right after a relaunch")
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelUndoButton", in: window))
        XCTAssertEqual(canvas.document.texts.map(\.text), [""])
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelUndoButton", in: window))
        XCTAssertTrue(canvas.document.texts.isEmpty)
        XCTAssertFalse(canvas.undoButton.isEnabled)

        // Bounds: at most 50 steps, and no more than the size budget (oldest dropped first).
        let small = (0..<60).map { EaselDocument(texts: [.init(x: 0, y: 0, text: "step \($0)")]) }
        let kept = EaselCanvasView.bounded(small)
        XCTAssertEqual(kept.count, EaselCanvasView.undoLimit)
        XCTAssertEqual(kept.last?.texts.first?.text, "step 59", "The newest steps are kept")
        let bigStroke = EaselDocument.Stroke(points: Array(repeating: 123.4, count: 20_000))
        let big = (0..<10).map { _ in EaselDocument(strokes: [bigStroke]) }
        let keptBig = EaselCanvasView.bounded(big)
        XCTAssertLessThan(keptBig.count, 10)
        XCTAssertLessThanOrEqual(keptBig.map(\.estimatedBytes).reduce(0, +), EaselCanvasView.undoByteLimit)
    }

    func partClipPicturesAreFilesPrunedWithTheirHistoryAndOldInlinePicturesMoveOut() async throws {
        let storageID = UUID()
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try browser
        var window = try mainWindow(of: browser)
        var workspace = try XCTUnwrap(app.workspace)
        let images = try XCTUnwrap(workspace.easelImages)

        // A clip: its picture is a file of the Easel, the document holds only the name.
        _ = try await openTabAndWait(fixtureURL("/easel-clip-target"))
        XCTAssertTrue(try clipSelectedPageToEasel(in: browser))
        var easelID: UUID?
        let clipped = await waitUntil(timeout: 5) {
            easelID = workspace.items.values.first { $0.kind == .easel }?.id
            return easelID.map { workspace.easelDocument($0).clips.count == 1 } ?? false
        }
        XCTAssertTrue(clipped)
        let id = try XCTUnwrap(easelID)
        let profileID = try XCTUnwrap(workspace.items[id]?.profileID)
        let clip = try XCTUnwrap(workspace.easelDocument(id).clips.first)
        XCTAssertNil(clip.image, "No picture inside the document")
        let fileName = try XCTUnwrap(clip.imageFile)
        XCTAssertEqual(fileName, "\(clip.id.uuidString).png")
        let file = try XCTUnwrap(workspace.easelImageURL(easelID: id, fileName: fileName))
        XCTAssertTrue(file.path.hasPrefix("/tmp/aere-uitest-\(storageID.uuidString)/EaselImages/\(profileID.uuidString)/\(id.uuidString)/"),
                      file.path)
        XCTAssertTrue(images.fileExists(file))
        XCTAssertNotNil(NSImage(contentsOf: file), "A readable PNG")
        XCTAssertNil(workspace.easelImageURL(easelID: id, fileName: "../../aere.sqlite"), "Only names the store writes")
        let stored = await store().storedEasels().first { $0.id == id }
        XCTAssertNil(stored?.document.clips.first?.image)

        // The canvas reads the file (off the main thread).
        browser.selectTab(id: id)
        let card = try clipCard(0, in: window)
        let pictured = await waitUntil(timeout: 5) { card.picture != nil }
        XCTAssertTrue(pictured, "The clip shows its picture")

        // Deleted, the picture stays while undo can bring the clip back; undone, it is shown again.
        let canvas = try shownCanvas(in: window)
        canvas.select(clip.id)
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelDeleteButton", in: window))
        XCTAssertTrue(canvas.document.clips.isEmpty)
        images.drain()
        XCTAssertTrue(images.fileExists(file), "Kept for undo")
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelUndoButton", in: window))
        let back = await waitUntil(timeout: 5) { (try? self.clipCard(0, in: window).picture) != nil }
        XCTAssertTrue(back)
        // Out of the document and out of the history (the history is cut by a new, empty Easel document here):
        // pruned.
        workspace.updateEasel(id, document: EaselDocument(), undo: [])
        images.drain()
        XCTAssertFalse(images.fileExists(file), "No longer referenced: deleted")

        // Documents saved before M15b carried the PNG inline: the store moves it to a file when it opens.
        let legacyEasel = workspace.newEasel(in: browser.currentSpace)
        let png = Self.pngData()
        let legacyClip = EaselDocument.Clip(x: 30, y: 30, url: "https://example.com/", title: "Old clip", image: png)
        let older = EaselDocument(clips: [legacyClip])
        let legacy = EaselRecord(id: legacyEasel.id, spaceID: browser.currentSpace.id, title: legacyEasel.title,
                                 document: older, createdAt: Date(), updatedAt: Date(), undo: [older])
        try XCTUnwrap(app.store).saveEasel(legacy)
        let written = await waitUntilAsync { await self.store().storedEasels().first { $0.id == legacyEasel.id }?.document == older }
        XCTAssertTrue(written, "An old-style document is in the store")
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        window = try mainWindow(of: browser)
        workspace = try XCTUnwrap(app.workspace)
        let moved = try XCTUnwrap(workspace.easelDocument(legacyEasel.id).clips.first)
        XCTAssertNil(moved.image, "Moved out of the document")
        XCTAssertEqual(moved.imageFile, "\(legacyClip.id.uuidString).png")
        XCTAssertNil(workspace.easelUndo(legacyEasel.id).first?.clips.first?.image, "…and out of the saved history")
        let movedFile = try XCTUnwrap(workspace.easelImageURL(easelID: legacyEasel.id, fileName: "\(legacyClip.id.uuidString).png"))
        XCTAssertTrue(try XCTUnwrap(workspace.easelImages).fileExists(movedFile))
        XCTAssertEqual(try Data(contentsOf: movedFile), png, "The same picture")
        let migrated = await store().storedEasels().first { $0.id == legacyEasel.id }
        XCTAssertNil(migrated?.document.clips.first?.image)
        browser.selectTab(id: legacyEasel.id)
        let oldCard = try clipCard(0, in: window)
        let oldPictured = await waitUntil(timeout: 5) { oldCard.picture != nil }
        XCTAssertTrue(oldPictured)
        saveSnapshot(window: window, "m15b-easel-migrated-clip")

        // Deleting the Easel removes its picture folder.
        let folder = movedFile.deletingLastPathComponent()
        workspace.deleteForGood(legacyEasel.id)
        try XCTUnwrap(workspace.easelImages).drain()
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "The Sketchbook's folder is gone")
    }

    func partPenPressureDrawsThinAndThickInkAndAMouseStaysUniform() async throws {
        let storageID = UUID()
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let window = try mainWindow(of: browser)
        let easelID = try XCTUnwrap(browser.newEasel())
        let canvas = try shownCanvas(in: window)
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelDrawToolButton", in: window))
        window.layoutIfNeeded()
        let board = canvas.board.bounds

        // A pen stroke left to right, pressing harder as it goes.
        let y = (board.height * 0.4).rounded()
        let points = (0...20).map { CGPoint(x: board.width * 0.2 + CGFloat($0) * 20, y: y) }
        let pressures = (0...20).map { 0.1 + 0.9 * CGFloat($0) / 20 }
        penStroke(points, pressures: pressures, on: canvas, in: window)
        let stroke = try XCTUnwrap(canvas.document.strokes.first)
        let recorded = try XCTUnwrap(stroke.pressures, "The pen's pressure is kept")
        XCTAssertEqual(recorded.count, stroke.points.count / 2)
        XCTAssertEqual(recorded.first ?? 0, 0.1, accuracy: 0.01)
        XCTAssertEqual(recorded.last ?? 0, 1, accuracy: 0.01)

        // A mouse drag (pressure 1 throughout) stays a uniform stroke.
        driver.dragPath(from: canvas.board.convert(NSPoint(x: board.width * 0.2, y: board.height * 0.7), to: nil),
                        to: canvas.board.convert(NSPoint(x: board.width * 0.6, y: board.height * 0.75), to: nil),
                        steps: 10, in: window)
        XCTAssertEqual(canvas.document.strokes.count, 2)
        XCTAssertNil(canvas.document.strokes[1].pressures, "No pressure from a mouse")

        // Thin where the pen was light, thick where it pressed.
        let bitmap = try XCTUnwrap(driver.captureBitmap(for: canvas.board))
        let thin = inkThickness(bitmap, board: canvas.board, x: points[2].x, y: y)
        let thick = inkThickness(bitmap, board: canvas.board, x: points[18].x, y: y)
        XCTAssertGreaterThan(thin, 0, "The light end is drawn")
        // Compared in points, not bitmap pixels: the capture is at the screen's backing scale, 2 px a point on a
        // Retina laptop but 1 on a non-Retina display (the 5120 x 1440 ultrawide here). The ink widths are points
        // (`EaselBoardView.inkWidth(pressure:)`), so 3 px at 2x = 1.5 pt is the same requirement on every screen.
        let pixelsPerPoint = CGFloat(bitmap.pixelsWide) / canvas.board.bounds.width
        let thinPoints = CGFloat(thin) / pixelsPerPoint, thickPoints = CGFloat(thick) / pixelsPerPoint
        XCTAssertGreaterThanOrEqual(thickPoints - thinPoints, 1.5,
                                    "Light end \(thin) px, hard end \(thick) px at \(pixelsPerPoint) px per point")
        XCTAssertEqual(EaselBoardView.inkWidth(pressure: 0.5), EaselBoardView.inkWidth, accuracy: 0.01)
        saveSnapshot(window: window, "m15b-easel-pressure-ink")

        // Saved with the stroke.
        let store = try XCTUnwrap(app.store)
        let saved = await waitUntilAsync {
            await store.storedEasels().first { $0.id == easelID }?.document.strokes.first?.pressures == recorded
        }
        XCTAssertTrue(saved)
    }

}

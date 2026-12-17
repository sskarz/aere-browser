@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// Scenarios merged out of `EaselsSmokeE2ETests` (see the test list in `EaselsE2ETests.swift`).
@MainActor
extension EaselsE2ETests {
    func partTextCardsInkDeleteUndoAndPersistence() async throws {
        let storageID = UUID()
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try browser
        var window = try mainWindow(of: browser)
        let workspace = try XCTUnwrap(app.workspace)
        let home = browser.currentSpace

        // A new Easel: a Today row, selected, its canvas in the page card.
        XCTAssertTrue(driver.pressElement(identifier: "aere.newEaselButton", in: window))
        let easelID = try XCTUnwrap(browser.selectedEaselID, "The new Sketchbook is selected")
        XCTAssertEqual(workspace.items[easelID]?.section, .today, "A new Sketchbook opens in Today, like a tab")
        XCTAssertNotNil(driver.findView(identifier: "aere.easelRow.Sketchbook", in: window))
        var canvas = try shownCanvas(in: window)
        XCTAssertEqual(canvas.easelID, easelID)
        XCTAssertNil(browser.selectedTab, "No web page while the Sketchbook is shown")

        // Two text cards, typed into.
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelAddTextButton", in: window))
        driver.typeText("Plan the trip", into: try textField("aere.easelTextField.0", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelAddTextButton", in: window))
        driver.typeText("Book the hotel", into: try textField("aere.easelTextField.1", in: window))
        XCTAssertEqual(canvas.document.texts.map(\.text), ["Plan the trip", "Book the hotel"])

        // Drag the first card by its grip (real mouse events).
        window.layoutIfNeeded()
        let first = try textCard(0, in: window)
        let before = first.frame.origin
        let start = grip(of: first)
        let content = try XCTUnwrap(window.contentView)
        let hit = content.hitTest(content.superview?.convert(start, from: nil) ?? start)
        XCTAssertTrue(hit === first || hit?.isDescendant(of: first) == true,
                      "The grip of card 0 is hit-testable (hit \(hit.map { String(describing: type(of: $0)) } ?? "nothing"))")
        driver.dragPath(from: start, to: NSPoint(x: start.x + 240, y: start.y - 150), in: window)
        let moved = try XCTUnwrap(canvas.document.texts.first)
        XCTAssertEqual(moved.x, Double(before.x) + 240, accuracy: 1, "Dragged right")
        XCTAssertEqual(moved.y, Double(before.y) + 150, accuracy: 1, "Dragged down (window y grows upwards)")
        XCTAssertEqual(try textCard(0, in: window).frame.origin.x, before.x + 240, accuracy: 1)

        // Ink: the draw tool, then two real drags on empty board.
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelDrawToolButton", in: window))
        XCTAssertEqual(driver.findView(identifier: "aere.easelDrawToolButton", in: window)?.accessibilityValue() as? String, "on")
        let board = canvas.board.bounds
        driver.dragPath(from: boardPoint(canvas, x: board.width * 0.55, y: board.height * 0.65),
                        to: boardPoint(canvas, x: board.width * 0.85, y: board.height * 0.8), steps: 12, in: window)
        driver.dragPath(from: boardPoint(canvas, x: board.width * 0.55, y: board.height * 0.85),
                        to: boardPoint(canvas, x: board.width * 0.8, y: board.height * 0.6), steps: 12, in: window)
        XCTAssertEqual(canvas.document.strokes.count, 2)
        XCTAssertGreaterThanOrEqual(canvas.document.strokes[0].points.count, 2 * 10, "Every drag point is recorded")
        XCTAssertEqual(strokeCount(in: window), "2 strokes")
        saveSnapshot(window: window, "m6-easel-canvas")
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelDrawToolButton", in: window))

        // Undo the last stroke.
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelUndoButton", in: window))
        XCTAssertEqual(strokeCount(in: window), "1 stroke")

        // Select the second note (a click on its grip) and delete it; undo brings it back.
        driver.clickInWindow(at: grip(of: try textCard(1, in: window)), in: window)
        XCTAssertEqual(try textCard(1, in: window).accessibilityValue() as? String, "selected")
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelDeleteButton", in: window))
        XCTAssertEqual(canvas.document.texts.map(\.text), ["Plan the trip"])
        XCTAssertNil(driver.findView(identifier: "aere.easelTextCard.1", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelUndoButton", in: window))
        XCTAssertEqual(canvas.document.texts.map(\.text), ["Plan the trip", "Book the hotel"])
        let expected = canvas.document

        // Away to a tab and back: same canvas, same content.
        let tab = try await openTabAndWait(fixtureURL("/easel-clip-target"))
        XCTAssertNil(driver.findView(identifier: "aere.easelCanvas", in: window), "The page replaces the canvas")
        XCTAssertNotNil(browser.selectedTab)
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelRow.Sketchbook", in: window))
        canvas = try shownCanvas(in: window)
        XCTAssertEqual(canvas.document, expected)
        XCTAssertNotNil((tab as? WebKitTab)?.webView, "The tab is only detached")

        // Another Space and back.
        let other = try workspace.createSpace(name: "Elsewhere", theme: .blue)
        browser.switchToSpace(other.id)
        XCTAssertNil(driver.findView(identifier: "aere.easelRow.Sketchbook", in: window), "Sketchbooks belong to their Space")
        browser.switchToSpace(home.id)
        XCTAssertEqual(browser.selectedEaselID, easelID, "The Space remembers its selected Sketchbook")
        XCTAssertEqual(try shownCanvas(in: window).document, expected)

        // Saved, and back after a relaunch.
        let store = try XCTUnwrap(app.store)
        let saved = await waitUntilAsync { await store.storedEasels().first { $0.id == easelID }?.document == expected }
        XCTAssertTrue(saved, "The Sketchbook is saved in the easels table")
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        window = try mainWindow(of: browser)
        XCTAssertEqual(browser.selectedEaselID, easelID, "Restored with the Sketchbook selected")
        canvas = try shownCanvas(in: window)
        XCTAssertEqual(canvas.document, expected)
        XCTAssertEqual(strokeCount(in: window), "1 stroke")
        XCTAssertEqual(try textCard(0, in: window).frame.origin.x, CGFloat(expected.texts[0].x), accuracy: 0.5,
                       "The dragged position persisted")
        XCTAssertEqual(try textField("aere.easelTextField.1", in: window).stringValue, "Book the hotel")
    }

    func partWebClipsOpenOrFocusTheirPage() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let window = try mainWindow(of: browser)
        let workspace = try XCTUnwrap(app.workspace)

        // Clip a page: there's no Easel yet, so one is made; the page stays selected.
        let tab = try await openTabAndWait(fixtureURL("/easel-clip-target"))
        XCTAssertNil(driver.findView(identifier: "aere.clipToEaselButton", in: window), "Clip to Sketchbook left the pill")
        XCTAssertTrue(try clipSelectedPageToEasel(in: browser))
        var easelID: UUID?
        let clipped = await waitUntil(timeout: 5) {
            easelID = workspace.items.values.first { $0.kind == .easel }?.id
            return easelID.map { workspace.easelDocument($0).clips.count == 1 } ?? false
        }
        XCTAssertTrue(clipped, "The clip lands in a new Sketchbook")
        let id = try XCTUnwrap(easelID)
        XCTAssertEqual(browser.selectedTabID, tab.id, "Clipping doesn't leave the page")
        let clip = try XCTUnwrap(workspace.easelDocument(id).clips.first)
        XCTAssertEqual(clip.title, "Sketchbook Clip Target")
        XCTAssertEqual(clip.url, fixtureURL("/easel-clip-target").absoluteString)
        XCTAssertNotNil(clip.imageFile, "The clip carries a snapshot of the page (M15b: as a file)")

        // A second clip goes to the same (most recently used) Easel.
        let otherTab = try await openTabAndWait(fixtureURL("/easel-clip-other"))
        XCTAssertTrue(try clipSelectedPageToEasel("Sketchbook", in: browser))
        let second = await waitUntil(timeout: 5) { workspace.easelDocument(id).clips.count == 2 }
        XCTAssertTrue(second)
        XCTAssertEqual(workspace.items.values.filter { $0.kind == .easel }.count, 1)

        // On the Easel: clicking the first clip focuses the tab that already shows it (no new tab).
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelRow.Sketchbook", in: window))
        let canvas = try XCTUnwrap(driver.findView(identifier: "aere.easelCanvas", in: window) as? EaselCanvasView)
        XCTAssertEqual(canvas.document.clips.count, 2)
        let firstCard = try XCTUnwrap(driver.findView(identifier: "aere.easelClipCard.0", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.easelClipCard.1", in: window))
        saveSnapshot(window: window, "m6-easel-clips")
        let todayCount = workspace.todayItems(in: browser.currentSpace).count
        driver.clickInWindow(at: windowCenter(of: firstCard), in: window)
        XCTAssertEqual(browser.selectedTabID, tab.id, "The clip focuses its existing tab")
        XCTAssertEqual(workspace.todayItems(in: browser.currentSpace).count, todayCount)

        // With that tab closed, the clip opens the page again.
        browser.closeTab(id: tab.id)
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelRow.Sketchbook", in: window))
        let card = try XCTUnwrap(driver.findView(identifier: "aere.easelClipCard.0", in: window))
        driver.clickInWindow(at: windowCenter(of: card), in: window)
        let reopened = try XCTUnwrap(browser.selectedTab)
        XCTAssertNotEqual(reopened.id, tab.id)
        let loaded = await waitForLoad(of: reopened, title: "Sketchbook Clip Target")
        XCTAssertTrue(loaded, "The clip opened its page")
        XCTAssertEqual(browser.selectedTabID, reopened.id)
        _ = otherTab

        // Dragging a clip moves it instead of opening it.
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelRow.Sketchbook", in: window))
        let dragCard = try XCTUnwrap(driver.findView(identifier: "aere.easelClipCard.1", in: window))
        let origin = dragCard.frame.origin
        let from = windowCenter(of: dragCard)
        driver.dragPath(from: from, to: NSPoint(x: from.x - 80, y: from.y - 40), in: window)
        XCTAssertNotNil(browser.selectedEaselID, "Still on the Sketchbook")
        let movedClip = workspace.easelDocument(id).clips[1]
        XCTAssertEqual(movedClip.x, Double(origin.x) - 80, accuracy: 1)
        XCTAssertEqual(movedClip.y, Double(origin.y) + 40, accuracy: 1)

        // Delete the Easel from its context menu, take it back with its drawing, then let the Undo end: gone from the sidebar
        // and the store.
        let drawing = workspace.easelDocument(id)
        try chooseMenuItem("aere.menu.deleteEasel", for: .item(id), in: browser)
        XCTAssertNil(workspace.items[id])
        XCTAssertTrue(driver.pressElement(identifier: "aere.undoToast.undo", in: window))
        let isBack = await waitUntil { browser.selectedEaselID == id }
        XCTAssertTrue(isBack, "Undo shows it again")
        XCTAssertEqual(workspace.easelDocument(id), drawing)
        try chooseMenuItem("aere.menu.deleteEasel", for: .item(id), in: browser)
        XCTAssertNil(workspace.items[id])
        XCTAssertNil(driver.findView(identifier: "aere.easelRow.Sketchbook", in: window))
        workspace.deletions.finish(id)
        let store = try XCTUnwrap(app.store)
        let gone = await waitUntilAsync { await store.storedEasels().isEmpty }
        XCTAssertTrue(gone)
    }

}

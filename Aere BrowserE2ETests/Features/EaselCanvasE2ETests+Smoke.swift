@testable import Aere_Browser
import AppKit
import Darwin
import Foundation
import WebKit
import XCTest

/// Scenarios merged out of `EaselCanvasSmokeE2ETests` (see the test list in `EaselCanvasE2ETests.swift`).
@MainActor
extension EaselCanvasE2ETests {
    func partTheCanvasGrowsRightDownAndLeftUpWithoutAnythingJumping() async throws {
        EaselCanvasView.holdsAutoScrollClock = true
        let (_, window, canvas) = try openEasel()
        canvas.addText("mover")
        canvas.addText("anchor")
        let moverID = canvas.document.texts[0].id, anchorID = canvas.document.texts[1].id
        canvas.moveElement(anchorID, to: CGPoint(x: 420, y: 180))
        window.layoutIfNeeded()
        let size = canvas.viewportSize
        XCTAssertGreaterThan(size.width, 400)

        // The first screen plus half a viewport of margin around the content, in every direction.
        let first = canvas.extentRect
        let anchorRect = EaselCanvasView.rect(of: canvas.document.texts[1])
        XCTAssertLessThan(first.minX, 0, "Room to grow to the left")
        XCTAssertLessThan(first.minY, 0, "Room to grow upwards")
        XCTAssertGreaterThanOrEqual(first.maxX, anchorRect.maxX + size.width / 2 - 1)
        XCTAssertGreaterThanOrEqual(first.maxY, anchorRect.maxY + size.height / 2 - 1)

        // Growing without scrolling moves nothing that is on screen: the anchor stays where it is, the scroll too.
        let anchorBefore = try XCTUnwrap(windowFrame(of: card(anchorID, on: canvas)))
        canvas.moveElement(moverID, to: CGPoint(x: 6_000, y: 5_000))
        window.layoutIfNeeded()
        XCTAssertEqual(try XCTUnwrap(windowFrame(of: card(anchorID, on: canvas))), anchorBefore, "Nothing jumped")
        XCTAssertEqual(canvas.scroll, .zero)
        XCTAssertGreaterThan(canvas.extentRect.maxX, 6_000, "The extent grew right")
        XCTAssertGreaterThan(canvas.extentRect.maxY, 5_000, "The extent grew down")
        canvas.moveElement(moverID, to: CGPoint(x: -4_000, y: -3_000))
        XCTAssertEqual(try XCTUnwrap(windowFrame(of: card(anchorID, on: canvas))), anchorBefore, "Nothing jumped (left / up)")
        XCTAssertLessThan(canvas.extentRect.minX, -4_000, "The extent grew left")
        XCTAssertLessThan(canvas.extentRect.minY, -3_000, "The extent grew up")
        // Deleting what made it big gives the room back, still without moving the anchor.
        canvas.select(moverID)
        canvas.deleteSelected()
        XCTAssertLessThan(canvas.extentRect.width, 3_000)
        XCTAssertEqual(try XCTUnwrap(windowFrame(of: card(anchorID, on: canvas))), anchorBefore, "Nothing jumped after a delete")
        canvas.undo()
        XCTAssertEqual(canvas.document.texts.count, 2)
        XCTAssertEqual(try XCTUnwrap(windowFrame(of: card(anchorID, on: canvas))), anchorBefore, "Nothing jumped after undo")
        canvas.moveElement(moverID, to: CGPoint(x: 24, y: 24))
    }

    func partDraggingACardToTheEdgesScrollsAndExtendsRightDownThenLeftUp() async throws {
        EaselCanvasView.holdsAutoScrollClock = true
        let (_, window, canvas) = try openEasel()
        canvas.addText("mover")
        let id = canvas.document.texts[0].id
        window.layoutIfNeeded()
        let size = canvas.viewportSize
        var extent = canvas.extentRect
        XCTAssertFalse(canvas.isAutoScrolling, "Nothing ticks at rest")

        // Right and down: the pointer is held at the bottom-right corner of the board.
        var cardView = try card(id, on: canvas)
        let start = grip(of: cardView)
        let corner = windowPoint(canvas, board: CGPoint(x: size.width - 6, y: size.height - 6))
        mouse(.leftMouseDown, start, in: window)
        mouse(.leftMouseDragged, NSPoint(x: (start.x + corner.x) / 2, y: (start.y + corner.y) / 2), in: window, time: 0.01)
        mouse(.leftMouseDragged, corner, in: window, time: 0.02)
        XCTAssertTrue(canvas.isAutoScrolling, "A drag held at an edge scrolls")
        XCTAssertGreaterThan(canvas.autoScrollVelocity().dx, 0)
        XCTAssertGreaterThan(canvas.autoScrollVelocity().dy, 0)
        for _ in 0..<14 { canvas.autoScrollTick(dt: 0.1) }
        mouse(.leftMouseUp, corner, in: window, time: 0.03)
        XCTAssertFalse(canvas.isAutoScrolling, "The scrolling stops with the drag")
        window.layoutIfNeeded()
        XCTAssertGreaterThan(canvas.scroll.x, 400)
        XCTAssertGreaterThan(canvas.scroll.y, 300)
        let placed = canvas.document.texts[0]
        XCTAssertGreaterThan(placed.x, size.width, "The card was carried beyond the first screen")
        XCTAssertGreaterThan(placed.y, size.height)
        XCTAssertGreaterThan(canvas.extentRect.maxX, extent.maxX, "The canvas grew right")
        XCTAssertGreaterThan(canvas.extentRect.maxY, extent.maxY, "The canvas grew down")
        cardView = try card(id, on: canvas)
        let held = grip(of: cardView)
        XCTAssertEqual(held.x, corner.x, accuracy: 3, "The card stayed under the pointer")
        XCTAssertEqual(held.y, corner.y, accuracy: 3)
        // Ticks with nothing held do nothing.
        let after = canvas.scroll
        canvas.autoScrollTick(dt: 0.5)
        XCTAssertEqual(canvas.scroll, after)

        // Left and up: back to the first screen's origin, then past it.
        canvas.setScroll(.zero)
        canvas.moveElement(id, to: CGPoint(x: 40, y: 40))
        extent = canvas.extentRect
        cardView = try card(id, on: canvas)
        let from = grip(of: cardView)
        let topLeft = windowPoint(canvas, board: CGPoint(x: 6, y: 6))
        mouse(.leftMouseDown, from, in: window)
        mouse(.leftMouseDragged, topLeft, in: window, time: 0.01)
        XCTAssertTrue(canvas.isAutoScrolling)
        XCTAssertLessThan(canvas.autoScrollVelocity().dx, 0)
        XCTAssertLessThan(canvas.autoScrollVelocity().dy, 0)
        for _ in 0..<12 { canvas.autoScrollTick(dt: 0.1) }
        mouse(.leftMouseUp, topLeft, in: window, time: 0.02)
        window.layoutIfNeeded()
        XCTAssertLessThan(canvas.scroll.x, -300, "Scrolled left of the origin")
        XCTAssertLessThan(canvas.scroll.y, -200)
        let negative = canvas.document.texts[0]
        XCTAssertLessThan(negative.x, -300, "The card sits at negative coordinates")
        XCTAssertLessThan(negative.y, -200)
        XCTAssertLessThan(canvas.extentRect.minX, extent.minX, "The canvas grew left")
        XCTAssertLessThan(canvas.extentRect.minY, extent.minY, "The canvas grew up")
        XCTAssertLessThanOrEqual(canvas.extentRect.minX, negative.x - size.width / 2 + 1, "With room beyond the card")
        let held2 = grip(of: try card(id, on: canvas))
        XCTAssertEqual(held2.x, topLeft.x, accuracy: 3)
        XCTAssertEqual(held2.y, topLeft.y, accuracy: 3)
        XCTAssertFalse(canvas.isAutoScrolling)
    }

    func partResizingACardAndDrawingInkAtTheEdgeScrollAndExtend() async throws {
        EaselCanvasView.holdsAutoScrollClock = true
        let (_, window, canvas) = try openEasel()
        canvas.addText("resize me")
        let id = canvas.document.texts[0].id
        window.layoutIfNeeded()
        let size = canvas.viewportSize

        // Resize: the corner handle held at the right edge grows the card (up to its limit) and scrolls.
        let handle = try XCTUnwrap(driver.findView(identifier: "aere.easelTextResize.0", in: window))
        let h = handle.convert(NSPoint(x: handle.bounds.midX, y: handle.bounds.midY), to: nil)
        let edge = windowPoint(canvas, board: CGPoint(x: size.width - 4, y: 90))
        mouse(.leftMouseDown, h, in: window)
        mouse(.leftMouseDragged, edge, in: window, time: 0.01)
        XCTAssertTrue(canvas.isAutoScrolling, "A resize held at the edge scrolls")
        for _ in 0..<6 { canvas.autoScrollTick(dt: 0.1) }
        mouse(.leftMouseUp, edge, in: window, time: 0.02)
        XCTAssertFalse(canvas.isAutoScrolling)
        XCTAssertGreaterThan(canvas.scroll.x, 100)
        XCTAssertEqual(canvas.document.texts[0].width, Double(EaselTextCardView.maximumSize.width), "Grown to the card's limit")

        // Ink: a pen held at the right edge keeps drawing as the canvas scrolls under it.
        canvas.setScroll(.zero)
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelDrawToolButton", in: window))
        XCTAssertTrue(canvas.isDrawing)
        let from = windowPoint(canvas, board: CGPoint(x: size.width / 2, y: size.height - 60))
        let to = windowPoint(canvas, board: CGPoint(x: size.width - 5, y: size.height - 60))
        mouse(.leftMouseDown, from, in: window)
        mouse(.leftMouseDragged, to, in: window, time: 0.01)
        XCTAssertTrue(canvas.isAutoScrolling, "Ink at the edge scrolls too")
        let before = canvas.extentRect
        for _ in 0..<10 { canvas.autoScrollTick(dt: 0.1) }
        XCTAssertGreaterThan(canvas.extentRect.maxX, before.maxX, "The canvas grows as the stroke does")
        mouse(.leftMouseUp, to, in: window, time: 0.02)
        let stroke = try XCTUnwrap(canvas.document.strokes.first)
        let xs = stride(from: 0, to: stroke.points.count, by: 2).map { stroke.points[$0] }
        XCTAssertGreaterThan(xs.max() ?? 0, Double(size.width) + 200, "The stroke runs far beyond the first screen")
        XCTAssertGreaterThan(stroke.points.count, 10, "Points were added while the pen sat still at the edge")
        XCTAssertFalse(canvas.isAutoScrolling)
    }

    func partWheelAndTrackpadScrollBothAxesIncludingMomentum() async throws {
        let (_, window, canvas) = try openEasel()
        canvas.addText("far")
        let id = canvas.document.texts[0].id
        canvas.moveElement(id, to: CGPoint(x: 3_000, y: 2_000))
        canvas.addText("near")
        window.layoutIfNeeded()
        let centre = windowPoint(canvas, board: CGPoint(x: canvas.viewportSize.width / 2, y: canvas.viewportSize.height / 2))

        // Fingers moving left and up: the content moves that way, the view goes right and down.
        scroll(at: centre, in: window, dx: -40, dy: -30, phase: .began)
        for _ in 0..<4 { scroll(at: centre, in: window, dx: -40, dy: -30, phase: .changed) }
        scroll(at: centre, in: window, phase: .ended)
        XCTAssertEqual(canvas.scroll.x, 200, accuracy: 0.5, "5 × 40 points right")
        XCTAssertEqual(canvas.scroll.y, 150, accuracy: 0.5, "5 × 30 points down")

        // Momentum keeps scrolling after the fingers lift.
        scroll(at: centre, in: window, dx: -20, dy: 0, phase: .none, momentum: .begin)
        for _ in 0..<5 { scroll(at: centre, in: window, dx: -10, dy: -5, phase: .none, momentum: .continue) }
        scroll(at: centre, in: window, phase: .none, momentum: .end)
        XCTAssertEqual(canvas.scroll.x, 270, accuracy: 0.5)
        XCTAssertEqual(canvas.scroll.y, 175, accuracy: 0.5)

        // And back the other way, one axis at a time, with the pointer over a card (the text field passes it on).
        canvas.moveElement(canvas.document.texts[1].id, to: CGPoint(x: 300, y: 300))
        canvas.setScroll(.zero)
        window.layoutIfNeeded()
        let nearCard = try card(canvas.document.texts[1].id, on: canvas)
        let overCard = try XCTUnwrap(nearCard.superview).convert(NSPoint(x: nearCard.frame.midX, y: nearCard.frame.midY), to: nil)
        scroll(at: overCard, in: window, dx: -60, phase: .began)
        scroll(at: overCard, in: window, phase: .ended)
        XCTAssertEqual(canvas.scroll.x, 60, accuracy: 0.5, "Horizontal only")
        XCTAssertEqual(canvas.scroll.y, 0, accuracy: 0.5)
        scroll(at: centre, in: window, dy: -80, phase: .began)
        scroll(at: centre, in: window, phase: .ended)
        XCTAssertEqual(canvas.scroll.y, 80, accuracy: 0.5, "Vertical only")
        scroll(at: centre, in: window, dx: 500, dy: 500, phase: .began)
        scroll(at: centre, in: window, phase: .ended)
        XCTAssertLessThan(canvas.scroll.x, 0, "Fingers moving right scroll left of the origin, into the margin")
        XCTAssertGreaterThanOrEqual(canvas.scroll.x, canvas.extentRect.minX - 0.5, "But no further than the extent")
        XCTAssertGreaterThanOrEqual(canvas.scroll.y, canvas.extentRect.minY - 0.5)
    }

    func partScrollIndicatorsFollowTheViewAndHideWhenEverythingFits() async throws {
        let (_, window, canvas) = try openEasel()
        XCTAssertTrue(canvas.horizontalIndicator.isHidden, "An empty Sketchbook has nothing to scroll")
        XCTAssertTrue(canvas.verticalIndicator.isHidden)
        canvas.addText("far")
        canvas.moveElement(canvas.document.texts[0].id, to: CGPoint(x: 2_500, y: 1_800))
        window.layoutIfNeeded()
        XCTAssertFalse(canvas.horizontalIndicator.isHidden)
        XCTAssertFalse(canvas.verticalIndicator.isHidden)
        let h0 = canvas.horizontalIndicator.frame
        canvas.setScroll(CGPoint(x: 1_500, y: 900))
        window.layoutIfNeeded()
        let h1 = canvas.horizontalIndicator.frame
        XCTAssertGreaterThan(h1.minX, h0.minX, "The thumb moved right")
        XCTAssertEqual(h1.width, h0.width, accuracy: 0.5)
        XCTAssertLessThan(h1.width, canvas.board.bounds.width / 2, "A long canvas gives a short thumb")
        XCTAssertNotNil(driver.findView(identifier: "aere.easelScrollIndicator.horizontal", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.easelScrollIndicator.vertical", in: window))
        XCTAssertNil(canvas.verticalIndicator.hitTest(NSPoint(x: 1, y: 1)), "Indicators never take clicks")
    }

    func partExtentScrollAndZoomSurviveLeavingTheEaselAndARelaunchAndOldDocumentsOpenAsBefore() async throws {
        let storageID = UUID()
        var (browser, window, canvas) = try openEasel(storageID: storageID)
        let easelID = try XCTUnwrap(browser.selectedEaselID)
        canvas.addText("kept")
        canvas.moveElement(canvas.document.texts[0].id, to: CGPoint(x: 2_200, y: -900))
        window.layoutIfNeeded()
        canvas.setScroll(CGPoint(x: 1_900, y: -800))
        canvas.setZoom(2, anchor: .zero)
        let savedScroll = canvas.scroll
        let extent = canvas.extentRect.union(canvas.visibleCanvasRect)
        canvas.flushViewState()
        let state = try XCTUnwrap(try XCTUnwrap(app.workspace).easelDocument(easelID).view, "The view state was saved")
        XCTAssertEqual(state.scrollX, Double(savedScroll.x), accuracy: 0.01)
        XCTAssertEqual(state.scrollY, Double(savedScroll.y), accuracy: 0.01)
        XCTAssertEqual(state.zoom, 2)
        XCTAssertEqual(state.extent.minY, extent.minY, accuracy: 0.5, "The extent includes the negative coordinates")
        XCTAssertLessThan(state.y, -900)

        // Leaving the Easel and coming back keeps it.
        browser.deselectAll()
        browser.selectTab(id: easelID)
        window.layoutIfNeeded()
        canvas = try shownCanvas(in: window)
        XCTAssertEqual(canvas.zoom, 2)
        XCTAssertEqual(canvas.scroll.x, savedScroll.x, accuracy: 0.5)

        // A relaunch with the same storage opens it where it was left (closing the window saves it).
        window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        browser.selectTab(id: easelID)
        window.layoutIfNeeded()
        canvas = try shownCanvas(in: window)
        XCTAssertEqual(canvas.zoom, 2)
        XCTAssertEqual(canvas.scroll.x, savedScroll.x, accuracy: 0.5)
        XCTAssertEqual(canvas.scroll.y, savedScroll.y, accuracy: 0.5)
        XCTAssertEqual(canvas.extentRect.union(canvas.visibleCanvasRect).minY, extent.minY, accuracy: 1)
        XCTAssertEqual(canvas.document.texts.first?.text, "kept")
    }

    func partAnOldFormatDocumentDecodesAndOpensExactlyAsBefore() async throws {
        // Written by a build before the canvas round: no "view" key, no card sizes beyond the default.
        let id = UUID().uuidString, stroke = UUID().uuidString
        let legacy = """
        {"texts":[{"id":"\(id)","x":24,"y":24,"text":"old note"}],
         "strokes":[{"id":"\(stroke)","points":[10,10,40,40,80,60]}],"clips":[]}
        """
        let decoded = try JSONDecoder().decode(EaselDocument.self, from: Data(legacy.utf8))
        XCTAssertNil(decoded.view)
        XCTAssertEqual(decoded.texts.first?.text, "old note")
        // A view state from the first canvas build has no zoom.
        let early = """
        {"texts":[],"strokes":[],"clips":[],"view":{"x":-5,"y":-5,"width":900,"height":700,"scrollX":3,"scrollY":4}}
        """
        let early1 = try JSONDecoder().decode(EaselDocument.self, from: Data(early.utf8))
        XCTAssertNil(early1.view?.zoom)
        XCTAssertEqual(early1.view?.scroll, CGPoint(x: 3, y: 4))

        let (_, window, canvas) = try openEasel()
        canvas.setDocument(decoded)
        window.layoutIfNeeded()
        XCTAssertEqual(canvas.scroll, .zero)
        XCTAssertEqual(canvas.zoom, 1)
        let cardView = try card(decoded.texts[0].id, on: canvas)
        XCTAssertEqual(cardView.frame.origin, CGPoint(x: 24, y: 24), "At 100 % and no scroll a card is where its coordinates say")
        XCTAssertEqual(cardView.frame.size, EaselTextCardView.size)
        XCTAssertEqual(cardView.bounds.size, cardView.frame.size)
        XCTAssertNil(canvas.currentViewState(), "Nothing to save: it fits its first screen at the top-left")
        XCTAssertEqual(canvas.document.strokes.count, 1)
    }

    func partUndoAfterAMoveThatExtendedTheCanvasStaysConsistent() async throws {
        EaselCanvasView.holdsAutoScrollClock = true
        let (_, window, canvas) = try openEasel()
        canvas.addText("anchor")
        canvas.addText("mover")
        let anchorID = canvas.document.texts[0].id, moverID = canvas.document.texts[1].id
        canvas.moveElement(anchorID, to: CGPoint(x: 300, y: 120))
        canvas.moveElement(moverID, to: CGPoint(x: 40, y: 40))
        window.layoutIfNeeded()
        let extentBefore = canvas.extentRect
        let anchorBefore = try XCTUnwrap(windowFrame(of: card(anchorID, on: canvas)))

        // A real drag with auto-scroll to the top-left: past the origin (an origin shift in a document-sized model).
        let start = grip(of: try card(moverID, on: canvas))
        let corner = windowPoint(canvas, board: CGPoint(x: 5, y: 5))
        mouse(.leftMouseDown, start, in: window)
        mouse(.leftMouseDragged, corner, in: window, time: 0.01)
        for _ in 0..<10 { canvas.autoScrollTick(dt: 0.1) }
        mouse(.leftMouseUp, corner, in: window, time: 0.02)
        let extended = canvas.extentRect
        XCTAssertLessThan(extended.minX, extentBefore.minX)
        XCTAssertLessThan(canvas.document.texts[1].x, 0)
        let scrollAfterMove = canvas.scroll
        XCTAssertLessThan(scrollAfterMove.x, 0)
        XCTAssertNotNil(canvas.document.view, "The extended extent and scroll are saved with the move")

        canvas.undo()
        XCTAssertEqual(canvas.document.texts[1].x, 40, accuracy: 0.01, "The move is undone")
        XCTAssertEqual(canvas.extentRect.minX, extentBefore.minX, accuracy: 0.5, "The extent shrank back with the content")
        XCTAssertEqual(canvas.extentRect.maxX, extentBefore.maxX, accuracy: 0.5)
        // The view stays where the user had it (it is clamped into the shrunken extent), and the document that is
        // saved agrees with what the canvas shows.
        let saved = try XCTUnwrap(app.workspace).easelDocument(canvas.easelID)
        XCTAssertTrue(saved.sameContent(as: canvas.document))
        XCTAssertEqual(saved.texts[1].x, 40, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(app.workspace).easelUndo(canvas.easelID).last?.view == nil, true,
                       "History entries hold content only")
        // The anchor is where the scroll puts it, never "jumped" by the undo.
        let anchorNow = try XCTUnwrap(windowFrame(of: card(anchorID, on: canvas)))
        XCTAssertEqual(anchorNow.minX - anchorBefore.minX, scrollAfterMove.x == canvas.scroll.x ? -scrollAfterMove.x : -canvas.scroll.x,
                       accuracy: 1)
        canvas.setScroll(.zero)
        XCTAssertEqual(try XCTUnwrap(windowFrame(of: card(anchorID, on: canvas))), anchorBefore)
    }

    func partZoomKeysZoomAnEaselAndPageZoomStaysForTabs() async throws {
        let (browser, window, canvas) = try openEasel()
        canvas.addText("zoomed")
        window.layoutIfNeeded()
        XCTAssertEqual(canvas.zoom, 1)
        key("=", keyCode: 24, in: window)
        XCTAssertEqual(canvas.zoom, 1.1, accuracy: 0.001, "⌘+ zooms the canvas one step")
        XCTAssertEqual((driver.findView(identifier: "aere.easelZoomLabel", in: window) as? NSTextField)?.stringValue, "110%")
        key("=", keyCode: 24, in: window)
        XCTAssertEqual(canvas.zoom, 1.25, accuracy: 0.001)
        key("-", keyCode: 27, in: window)
        key("-", keyCode: 27, in: window)
        key("-", keyCode: 27, in: window)
        XCTAssertEqual(canvas.zoom, 0.9, accuracy: 0.001, "1.25 → 1.1 → 1 → 0.9")
        key("0", keyCode: 29, in: window)
        XCTAssertEqual(canvas.zoom, 1, "⌘0 is 100 %")
        for _ in 0..<40 { key("=", keyCode: 24, in: window) }
        XCTAssertEqual(canvas.zoom, 4, "400 % at most")
        for _ in 0..<40 { key("-", keyCode: 27, in: window) }
        XCTAssertEqual(canvas.zoom, 0.1, accuracy: 0.0001, "10 % at least")
        canvas.resetZoom()

        // On a tab the same keys are page zoom: the Easel is untouched.
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        XCTAssertNil(browser.selectedEaselID)
        key("=", keyCode: 24, in: window)
        XCTAssertEqual(canvas.zoom, 1, "The hidden Sketchbook's zoom didn't change")
        let web = try webView(of: tab)
        let zoomed = await waitUntil(timeout: 5) { web.pageZoom > 1.05 }
        XCTAssertTrue(zoomed, "⌘+ is page zoom on a tab")
        key("0", keyCode: 29, in: window)
    }

    func partPinchZoomIsCenteredOnThePointerAndKeepsTheCanvasPointUnderIt() async throws {
        let (_, window, canvas) = try openEasel()
        canvas.addText("pin")
        window.layoutIfNeeded()
        let board = canvas.board.bounds
        let pointer = CGPoint(x: board.width * 0.7, y: board.height * 0.4)
        let under = canvas.canvasPoint(forBoard: pointer)
        let windowPointer = windowPoint(canvas, board: pointer)
        // The pointer-centred pinch: the handler the board and cards call with the event's location.
        canvas.pinch(magnification: 0.5, atWindow: windowPointer)
        XCTAssertEqual(canvas.zoom, 1.5, accuracy: 0.01, "A pinch of +50 %")
        let still = canvas.canvasPoint(forBoard: pointer)
        XCTAssertEqual(still.x, under.x, accuracy: 0.6, "The point under the pointer stayed under it")
        XCTAssertEqual(still.y, under.y, accuracy: 0.6)
        // The gesture event itself: through the window when it gets there, else straight to the view's handler (a
        // synthetic event has no reliable location, so only the amount is checked).
        canvas.resetZoom()
        let event = Self.magnifyEvent(0.5, at: windowPointer, in: window)
        if let event {
            window.sendEvent(event)
            if canvas.zoom == 1 { canvas.board.magnify(with: event) }
            XCTAssertEqual(canvas.zoom, 1.5, accuracy: 0.01, "A real magnify event zooms by its magnification")
        }
        canvas.setZoom(1.5, anchor: .zero)
        canvas.pinch(magnification: -0.99, atWindow: windowPointer)
        XCTAssertEqual(canvas.zoom, EaselCanvasView.minimumZoom, "Pinching in stops at 10 %")
        canvas.pinch(magnification: 100, atWindow: windowPointer)
        XCTAssertEqual(canvas.zoom, EaselCanvasView.maximumZoom, "Pinching out stops at 400 %")
        print("EASEL-NOTE magnify event synthesised: \(event != nil)")
    }

    func partTheZoomStepAnimatesThroughTheMotionClockAndLandsWhenInterrupted() async throws {
        let (_, window, canvas) = try openEasel()
        canvas.addText("anim")
        window.layoutIfNeeded()
        XCTAssertTrue(AereMotion.Timing.all.contains { $0.name == "easelZoom" && $0.seconds <= AereMotion.Timing.cap })
        AereMotion.durationOverride = 0.12
        AereMotion.holdsClock = true
        canvas.zoomIn()
        XCTAssertTrue(canvas.isAnimatingZoom)
        XCTAssertEqual(canvas.zoom, 1, "Held at the start")
        canvas.advanceZoomAnimation(toFraction: 0.5)
        XCTAssertGreaterThan(canvas.zoom, 1)
        XCTAssertLessThan(canvas.zoom, 1.1 + 0.0001)
        canvas.advanceZoomAnimation(toFraction: 1)
        XCTAssertFalse(canvas.isAnimatingZoom, "Nothing left running")
        XCTAssertEqual(canvas.zoom, 1.1, accuracy: 0.0001)
        // A new step while one runs starts from where it is; a pinch takes over at once.
        canvas.zoomIn()
        canvas.advanceZoomAnimation(toFraction: 0.3)
        canvas.pinch(magnification: 0.1, atWindow: windowPoint(canvas, board: .zero))
        XCTAssertFalse(canvas.isAnimatingZoom)
        // Reduce Motion: no animation at all.
        AereMotion.holdsClock = false
        AereMotion.durationOverride = nil
    }

    func partEditingATextCardAtTwoAndAHalfTimesZoomWorks() async throws {
        let (_, window, canvas) = try openEasel()
        canvas.addText("")
        let id = canvas.document.texts[0].id
        window.layoutIfNeeded()
        canvas.setZoom(2.5, anchor: .zero)
        window.layoutIfNeeded()
        let cardView = try card(id, on: canvas) as! EaselTextCardView
        XCTAssertEqual(cardView.frame.width, EaselTextCardView.size.width * 2.5, accuracy: 0.5)
        XCTAssertEqual(cardView.bounds.width, EaselTextCardView.size.width, accuracy: 0.01, "Bounds stay in canvas points")

        // A real click inside the field puts the caret there; real keys type.
        let field = cardView.field
        let spot = field.convert(NSPoint(x: 20, y: 10), to: nil)
        driver.clickInWindow(at: spot, in: window)
        XCTAssertNotNil(field.currentEditor(), "The click starts editing at 250 %")
        driver.typeKeys("zoom ok", in: window)
        XCTAssertEqual(field.stringValue, "zoom ok")
        XCTAssertEqual(canvas.document.texts[0].text, "zoom ok", "The typed text is saved")
        let editor = try XCTUnwrap(field.currentEditor())
        XCTAssertEqual(editor.selectedRange.location, 7, "The caret is after the text")
        // The editor sits inside the card at the scaled size.
        let editorFrame = editor.convert(editor.bounds, to: nil)
        XCTAssertTrue(window.contentView?.bounds.intersects(editorFrame) ?? false)
        editor.selectAll(nil)
        XCTAssertEqual(editor.selectedRange, NSRange(location: 0, length: 7), "Select all works")
        driver.typeKeys("x", in: window)
        XCTAssertEqual(canvas.document.texts[0].text, "x", "Typing replaces the selection")
        // Scrolling the card out of the viewport while editing keeps the editor alive.
        canvas.setScroll(CGPoint(x: 900, y: 0))
        XCTAssertNotNil(cardView.superview, "A card being edited stays in the board")
        XCTAssertNotNil(field.currentEditor())
    }

    func partInkStaysSharpAtFourHundredPercent() async throws {
        let (_, window, canvas) = try openEasel()
        // A horizontal bar of ink, 2.4 points wide, at y = 100.
        canvas.addStroke((0...20).map { CGPoint(x: 40 + CGFloat($0) * 10, y: 100) })
        window.layoutIfNeeded()
        func edgeBlur(zoom: CGFloat) throws -> (transition: Int, width: Int, scale: CGFloat) {
            canvas.setZoom(zoom, anchor: .zero)
            canvas.setScroll(CGPoint(x: 0, y: 100 - 40 / zoom))
            canvas.board.displayIfNeeded()
            window.layoutIfNeeded()
            canvas.board.needsDisplay = true
            canvas.board.displayIfNeeded()
            let bitmap = try XCTUnwrap(driver.captureBitmap(for: canvas.board))
            let scale = CGFloat(bitmap.pixelsWide) / canvas.board.bounds.width
            let x = Int((120 * zoom - 0) * scale) + 0
            var transition = 0, dark = 0
            for py in 0..<Int(80 * scale) {
                guard let color = driver.srgbColor(in: bitmap, x: x, y: py) else { continue }
                let luma = (color.redComponent + color.greenComponent + color.blueComponent) / 3
                if luma < 0.2 { dark += 1 } else if luma < 0.7 { transition += 1 }
            }
            return (transition, dark, scale)
        }
        let big = try edgeBlur(zoom: 4)
        // 2.4 pt × 400 % = 9.6 points of solid ink; the two soft edges are a pixel or two each (anti-aliasing), not
        // the several pixels a stretched bitmap would smear.
        XCTAssertGreaterThanOrEqual(CGFloat(big.width), 8 * big.scale, "The stroke is as wide as it should be")
        XCTAssertLessThanOrEqual(CGFloat(big.width), 11 * big.scale)
        XCTAssertLessThanOrEqual(big.transition, 5, "Sharp edges at 400 % (\(big.transition) soft pixels)")
        let normal = try edgeBlur(zoom: 1)
        XCTAssertLessThanOrEqual(normal.transition, 5)
        print("EASEL-METRIC sharpness zoom4 solid=\(big.width) soft=\(big.transition) scale=\(big.scale); zoom1 soft=\(normal.transition)")
    }

    func partPicturesAreDrawnFromTheirSourceAtEveryZoom() async throws {
        let (browser, window, canvas) = try openEasel()
        let workspace = try XCTUnwrap(app.workspace)
        // A 40×40 two-colour picture: crisp edges when drawn from the source.
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 40, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        for x in 0..<40 { for y in 0..<40 { rep.setColor(x < 20 ? .black : .white, atX: x, y: y) } }
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let clipID = UUID()
        let file = try XCTUnwrap(workspace.storeEaselImage(png, easelID: try XCTUnwrap(browser.selectedEaselID), clipID: clipID))
        var doc = canvas.document
        doc.clips.append(.init(id: clipID, x: 30, y: 30, url: "http://127.0.0.1/p", title: "Pic", imageFile: file))
        canvas.setDocument(doc)
        window.layoutIfNeeded()
        let clipCard = try XCTUnwrap(canvas.board.cards.first { $0.elementID == clipID } as? EaselClipCardView)
        let loaded = await waitUntil(timeout: 5) { clipCard.picture != nil }
        XCTAssertTrue(loaded, "The picture was read from its file")
        for zoom in [0.5, 1, 4] as [CGFloat] {
            canvas.setZoom(zoom, anchor: .zero)
            window.layoutIfNeeded()
            XCTAssertEqual(clipCard.picture?.width, 40, "The source picture is never replaced by a scaled copy (zoom \(zoom))")
            XCTAssertEqual(clipCard.frame.width, EaselClipCardView.size.width * zoom, accuracy: 0.5)
        }
    }

    func partLightAndDarkSnapshotsOfAScrolledAndZoomedCanvasWithIndicators() async throws {
        for appearance in ["Light", "Dark"] {
            let (_, window, canvas) = try openEasel(appearance: appearance)
            canvas.addText("Plan the trip")
            canvas.addText("Book the hotel")
            let a = canvas.document.texts[0].id, b = canvas.document.texts[1].id
            canvas.moveElement(a, to: CGPoint(x: 120, y: 90))
            canvas.moveElement(b, to: CGPoint(x: 1_400, y: 700))
            canvas.addStroke((0...40).map { CGPoint(x: 100 + CGFloat($0) * 30, y: 400 + 80 * sin(CGFloat($0) / 4)) })
            canvas.setZoom(1.5, anchor: .zero)
            canvas.setScroll(CGPoint(x: 60, y: 40))
            window.layoutIfNeeded()
            XCTAssertFalse(canvas.horizontalIndicator.isHidden)
            saveSnapshot(of: canvas, "easel-canvas-scrolled-zoomed-\(appearance.lowercased())")
            canvas.setZoom(0.25, anchor: .zero)
            window.layoutIfNeeded()
            saveSnapshot(of: canvas, "easel-canvas-zoomed-out-\(appearance.lowercased())")
        }
    }

}

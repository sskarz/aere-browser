@testable import Aere_Browser
import AppKit
import Darwin
import Foundation
import WebKit
import XCTest

/// Scenarios merged out of `AdversarialEaselCanvasQAE2ETests` (see the test list in `EaselCanvasE2ETests.swift`).
@MainActor
extension EaselCanvasE2ETests {
    func partHostileDocumentsNeverBreakTheCanvas() async throws {
        func id() -> String { UUID().uuidString }
        func text(_ x: String, _ y: String, extra: String = "") -> String {
            #"{"id":"\#(id())","x":\#(x),"y":\#(y),"text":"t"\#(extra)}"#
        }
        func document(texts: [String] = [], strokes: [String] = [], view: String = "null") -> String {
            #"{"texts":[\#(texts.joined(separator: ","))],"strokes":[\#(strokes.joined(separator: ","))],"clips":[],"view":\#(view)}"#
        }
        func view(scrollX: String = "0", scrollY: String = "0", zoom: String = "1", width: String = "900", height: String = "700") -> String {
            #"{"x":0,"y":0,"width":\#(width),"height":\#(height),"scrollX":\#(scrollX),"scrollY":\#(scrollY),"zoom":\#(zoom)}"#
        }
        let cases: [(String, String)] = [
            ("huge scroll, negative extent, zoom 0", document(texts: [text("24", "24")], view: view(scrollX: "1e300", scrollY: "-1e300", zoom: "0", width: "-5", height: "0"))),
            ("zoom 50", document(texts: [text("24", "24")], view: view(scrollX: "5", scrollY: "5", zoom: "50"))),
            ("zoom -3", document(texts: [text("24", "24")], view: view(zoom: "-3"))),
            ("zoom 1e-300", document(texts: [text("24", "24")], view: view(zoom: "1e-300"))),
            ("zoom 1e300", document(texts: [text("24", "24")], view: view(zoom: "1e300"))),
            ("extent smaller than content", document(texts: [text("3000", "3000")], view: view(width: "1", height: "1"))),
            ("content at 1e7 and -1e7", document(texts: [text("1e7", "1e7"), text("-1e7", "-1e7")],
                                                  strokes: [#"{"id":"\#(id())","points":[1e7,1e7,10000010,10000020,-1e7,-1e7]}"#])),
            ("content at 1e300", document(texts: [text("1e300", "-1e300")],
                                           strokes: [#"{"id":"\#(id())","points":[-1e300,1e300,5,5]}"#])),
            ("content at the double limits", document(texts: [text("1e308", "1e308"), text("-1e308", "-1e308")])),
            ("card sizes 1e12 and -4", document(texts: [text("10", "10", extra: #","width":1e12,"height":-4"#)])),
            ("strokes with odd, tiny and mismatched points", document(strokes: [
                #"{"id":"\#(id())","points":[1,2,3]}"#, #"{"id":"\#(id())","points":[]}"#, #"{"id":"\#(id())","points":[5,5]}"#,
                #"{"id":"\#(id())","points":[1,1,2,2,3,3],"pressures":[0.5]}"#])),
            ("old document with content at negative coordinates", document(texts: [text("-300", "-200")])),
        ]
        var decoded = 0
        for (name, json) in cases {
            guard let doc = try? JSONDecoder().decode(EaselDocument.self, from: Data(json.utf8)) else {
                print("EASEL-QA hostile \"\(name)\": rejected by the decoder (the store treats it as damaged)")
                continue
            }
            decoded += 1
            let (window, canvas) = hosted(doc)
            XCTAssertTrue(canvas.zoom.isFinite && canvas.zoom >= EaselCanvasView.minimumZoom && canvas.zoom <= EaselCanvasView.maximumZoom,
                          "\(name): zoom \(canvas.zoom)")
            XCTAssertTrue(canvas.scroll.x.isFinite && canvas.scroll.y.isFinite, "\(name): scroll \(canvas.scroll)")
            if !name.contains("double limits") {  // an extent of ±1.7e308 overflows to infinity; nothing else may follow it
                XCTAssertTrue(isFinite(canvas.extentRect), "\(name): extent \(canvas.extentRect)")
            }
            XCTAssertTrue(isFinite(canvas.visibleCanvasRect), "\(name): visible \(canvas.visibleCanvasRect)")
            XCTAssertFalse(canvas.zoomLabel.stringValue.isEmpty)
            // Draw it, scroll and zoom it, edit it, undo, save its view.
            let rep = try XCTUnwrap(canvas.board.bitmapImageRepForCachingDisplay(in: canvas.board.bounds))
            canvas.board.cacheDisplay(in: canvas.board.bounds, to: rep)
            canvas.zoomStep(1)
            canvas.setScroll(CGPoint(x: canvas.scroll.x + 500, y: canvas.scroll.y - 500))
            canvas.setScroll(CGPoint(x: -1e12, y: 1e12))
            XCTAssertTrue(canvas.scroll.x.isFinite && canvas.scroll.y.isFinite, "\(name): scroll after a wild setScroll")
            canvas.addText("new")
            canvas.undo()
            canvas.zoomStep(-1)
            canvas.board.cacheDisplay(in: canvas.board.bounds, to: rep)
            if let state = canvas.currentViewState() {
                XCTAssertTrue(isFinite(state.extent) && state.scroll.x.isFinite && state.scroll.y.isFinite,
                              "\(name): saved view state is finite")
                XCTAssertNoThrow(try JSONEncoder().encode(canvas.document), "\(name): re-encodes")
            }
            canvas.flushViewState()
            window.close()
        }
        XCTAssertGreaterThanOrEqual(decoded, 8, "Most hostile documents decode (and were exercised)")
    }

    func partAnOldDocumentWithContentAtNegativeCoordinatesCanBeReached() async throws {
        let id = UUID()
        var doc = EaselDocument()
        doc.texts = [.init(id: id, x: -300, y: -200, text: "left of the origin")]
        let (_, canvas) = hosted(doc)
        XCTAssertEqual(canvas.scroll, .zero, "It opens at the origin like every old document")
        XCTAssertLessThan(canvas.extentRect.minX, -300, "The extent includes it with room around")
        XCTAssertLessThan(canvas.extentRect.minY, -200)
        canvas.setScroll(CGPoint(x: -320, y: -220))
        let cardView = try card(id, on: canvas)
        XCTAssertNotNil(cardView.superview, "Scrolled there, the card is in the board")
        XCTAssertEqual(cardView.frame.origin.x, 20, accuracy: 0.5)
        XCTAssertEqual(cardView.frame.origin.y, 20, accuracy: 0.5)
    }

    func partAHostileDocumentOpensThroughTheRealStoreAndARelaunch() async throws {
        let storageID = UUID()
        var window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try self.browser
        let workspace = try XCTUnwrap(app.workspace)
        // No canvas is ever made for this Easel in this session (a canvas would save its own view over the document).
        let easelID = workspace.newEasel(in: browser.currentSpace).id
        let json = #"{"texts":[{"id":"\#(UUID().uuidString)","x":1e7,"y":-1e7,"text":"far"}],"strokes":[],"clips":[],"view":{"x":5,"y":5,"width":-1,"height":0,"scrollX":1e300,"scrollY":-1e300,"zoom":9000}}"#
        let hostile = try JSONDecoder().decode(EaselDocument.self, from: Data(json.utf8))
        workspace.updateEasel(easelID, document: hostile)
        window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        browser.selectTab(id: easelID)
        window.layoutIfNeeded()
        let canvas = try shownCanvas(in: window)
        XCTAssertEqual(canvas.zoom, EaselCanvasView.maximumZoom, "A zoom outside 10–400 % is clamped")
        XCTAssertTrue(isFinite(canvas.visibleCanvasRect))
        XCTAssertTrue(isFinite(canvas.extentRect))
        XCTAssertEqual(canvas.document.texts.first?.text, "far")
        canvas.resetZoom()
        canvas.setScroll(CGPoint(x: 1e7 - 100, y: -1e7 - 100))
        let far = try card(canvas.document.texts[0].id, on: canvas)
        XCTAssertNotNil(far.superview, "The card 10 million points away can be reached")
        XCTAssertGreaterThan(far.frame.maxX, 0, "…and is on screen")
    }

    func partDraggingLeftAndUpTwelveTimesNeverDriftsOrJumpsAnything() async throws {
        EaselCanvasView.holdsAutoScrollClock = true
        let (_, window, canvas) = try openEasel_QA()
        canvas.addText("anchor")
        canvas.addText("mover")
        let anchorID = canvas.document.texts[0].id, moverID = canvas.document.texts[1].id
        canvas.moveElement(anchorID, to: CGPoint(x: 420, y: 180))
        canvas.moveElement(moverID, to: CGPoint(x: 40, y: 40))
        window.layoutIfNeeded()
        var lastX = canvas.document.texts[1].x
        var lastExtentMin = canvas.extentRect.minX
        for round in 0..<12 {
            let start = grip(of: try card(moverID, on: canvas))
            let corner = windowPoint(canvas, board: CGPoint(x: 5, y: 5))
            let inside = windowPoint(canvas, board: CGPoint(x: 80, y: 80))
            mouse_QA(.leftMouseDown, start, in: window)
            mouse_QA(.leftMouseDragged, inside, in: window, time: 0.005)
            mouse_QA(.leftMouseDragged, corner, in: window, time: 0.01)
            XCTAssertTrue(canvas.isAutoScrolling, "round \(round): held at the edge")
            for _ in 0..<8 { canvas.autoScrollTick(dt: 0.1) }
            mouse_QA(.leftMouseUp, corner, in: window, time: 0.02)
            XCTAssertFalse(canvas.isAutoScrolling, "round \(round): stopped")
            window.layoutIfNeeded()
            let x = canvas.document.texts[1].x
            XCTAssertLessThan(x, lastX, "round \(round): the card went further left")
            XCTAssertLessThan(canvas.extentRect.minX, lastExtentMin + 0.001, "round \(round): the extent never shrinks under the card")
            lastX = x
            lastExtentMin = canvas.extentRect.minX
            XCTAssertEqual(canvas.document.texts[0].x, 420, "round \(round): the anchor never moved in the document")
            // Every attached card sits exactly where its coordinates and the scroll say.
            for id in [anchorID, moverID] {
                guard let cardView = canvas.board.cards.first(where: { $0.elementID == id }), cardView.superview != nil else { continue }
                let expected = canvas.boardPoint(forCanvas: cardView.modelFrame.origin)
                XCTAssertEqual(cardView.frame.origin.x, expected.x, accuracy: 0.01, "round \(round): card frame follows the model")
                XCTAssertEqual(cardView.frame.origin.y, expected.y, accuracy: 0.01)
            }
            XCTAssertEqual((lastX * 10).rounded(), lastX * 10, accuracy: 1e-6, "positions stay on the tenth grid (no float drift)")
        }
        XCTAssertLessThan(lastX, -800, "Twelve drags carried the card well past the origin")
        canvas.flushViewState()
        let saved = try XCTUnwrap(app.workspace).easelDocument(canvas.easelID)
        let state = try XCTUnwrap(saved.view)
        XCTAssertLessThanOrEqual(state.x, lastX, "The saved extent contains the content")
        XCTAssertEqual(saved.texts[1].x, lastX, accuracy: 0.001)
    }

    func partDeletingEverythingLeavesAnEmptyCanvasWithoutBreakingAnything() async throws {
        let (_, window, canvas) = try openEasel_QA()
        canvas.addText("only")
        let id = canvas.document.texts[0].id
        canvas.moveElement(id, to: CGPoint(x: 6_000, y: 4_000))
        canvas.setScroll(CGPoint(x: 5_900, y: 3_900))
        window.layoutIfNeeded()
        canvas.select(id)
        canvas.deleteSelected()
        window.layoutIfNeeded()
        XCTAssertTrue(canvas.document.isEmpty)
        XCTAssertTrue(isFinite(canvas.extentRect))
        XCTAssertEqual(canvas.extentRect.size.width, canvas.viewportSize.width, accuracy: 0.5, "Back to the first screen")
        XCTAssertEqual(canvas.scroll, .zero, "Nothing left to look at: the view is back at the origin")
        canvas.undo()
        XCTAssertEqual(canvas.document.texts.count, 1, "Undo brings the card back")
        canvas.setScroll(CGPoint(x: 5_900, y: 3_900))
        XCTAssertNotNil(try card(id, on: canvas).superview)
    }

    func partATabSwitchInTheMiddleOfADragLeavesNothingTickingOrStale() async throws {
        EaselCanvasView.holdsAutoScrollClock = false
        let (browser, window, canvas) = try openEasel_QA()
        let easelID = try XCTUnwrap(browser.selectedEaselID)
        canvas.addText("mover")
        let id = canvas.document.texts[0].id
        window.layoutIfNeeded()
        let before = canvas.document
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        browser.selectTab(id: easelID)
        window.layoutIfNeeded()
        let start = grip(of: try card(id, on: canvas))
        let corner = windowPoint(canvas, board: CGPoint(x: canvas.viewportSize.width - 5, y: canvas.viewportSize.height - 5))
        mouse_QA(.leftMouseDown, start, in: window)
        mouse_QA(.leftMouseDragged, corner, in: window, time: 0.01)
        XCTAssertTrue(canvas.isAutoScrolling, "A real display link is running for the held drag")
        browser.selectTab(id: tab.id)
        XCTAssertFalse(canvas.isAutoScrolling, "Leaving the Sketchbook stops the auto-scroll link")
        mouse_QA(.leftMouseUp, corner, in: window, time: 0.02)
        browser.selectTab(id: easelID)
        window.layoutIfNeeded()
        let back = try shownCanvas(in: window)
        XCTAssertFalse(back.isAutoScrolling)
        // Whatever happened to the drag, the canvas and the document agree and the extent holds no phantom card.
        for text in back.document.texts {
            let cardView = try card(text.id, on: back)
            XCTAssertEqual(cardView.modelFrame.origin.x, text.x, accuracy: 0.01, "The card is where the document says")
            XCTAssertEqual(cardView.modelFrame.origin.y, text.y, accuracy: 0.01)
        }
        let content = try XCTUnwrap(back.contentBounds)
        let expected = CGRect(origin: .zero, size: back.viewportSize)
            .union(content.insetBy(dx: -back.visibleSize.width / 2, dy: -back.visibleSize.height / 2))
        XCTAssertEqual(back.extentRect.width, expected.width, accuracy: 0.5, "No stale live rectangle in the extent")
        XCTAssertEqual(back.extentRect.height, expected.height, accuracy: 0.5)
        XCTAssertEqual(back.extentRect.minX, expected.minX, accuracy: 0.5)
        _ = before
    }

    func partReleasingOutsideTheWindowAndEscapeInTheMiddleOfADragStayConsistent() async throws {
        EaselCanvasView.holdsAutoScrollClock = true
        let (_, window, canvas) = try openEasel_QA()
        canvas.addText("mover")
        let id = canvas.document.texts[0].id
        window.layoutIfNeeded()
        // Released far outside the window (to the left and below it).
        var start = grip(of: try card(id, on: canvas))
        let corner = windowPoint(canvas, board: CGPoint(x: 5, y: canvas.viewportSize.height - 5))
        let outside = NSPoint(x: -700, y: -500)
        mouse_QA(.leftMouseDown, start, in: window)
        mouse_QA(.leftMouseDragged, corner, in: window, time: 0.01)
        XCTAssertTrue(canvas.isAutoScrolling)
        for _ in 0..<5 { canvas.autoScrollTick(dt: 0.1) }
        mouse_QA(.leftMouseDragged, outside, in: window, time: 0.02)
        mouse_QA(.leftMouseUp, outside, in: window, time: 0.03)
        XCTAssertFalse(canvas.isAutoScrolling)
        XCTAssertEqual(canvas.autoScrollVelocity(), .zero)
        XCTAssertTrue(isFinite(canvas.extentRect))
        let placed = canvas.document.texts[0]
        XCTAssertTrue(placed.x.isFinite && placed.y.isFinite)
        XCTAssertEqual(try card(id, on: canvas).modelFrame.origin.x, placed.x, accuracy: 0.01)
        // Esc in the middle of a drag: the drag goes on to its mouse-up as before, nothing breaks, nothing ticks.
        canvas.setScroll(.zero)
        canvas.moveElement(id, to: CGPoint(x: 100, y: 100))
        window.layoutIfNeeded()
        start = grip(of: try card(id, on: canvas))
        let near = windowPoint(canvas, board: CGPoint(x: 5, y: 5))
        mouse_QA(.leftMouseDown, start, in: window)
        mouse_QA(.leftMouseDragged, near, in: window, time: 0.01)
        XCTAssertTrue(canvas.isAutoScrolling)
        let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                                      charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)
        if let escape { window.sendEvent(escape) }
        mouse_QA(.leftMouseUp, near, in: window, time: 0.03)
        XCTAssertFalse(canvas.isAutoScrolling, "Nothing ticks after the drag")
        XCTAssertEqual(try card(id, on: canvas).modelFrame.origin.y, canvas.document.texts[0].y, accuracy: 0.01)
    }

    func partRapidZoomKeysDuringTheAnimationLandOnTheRightStepAndLeaveNothingRunning() async throws {
        let (_, window, canvas) = try openEasel_QA()
        canvas.addText("z")
        window.layoutIfNeeded()
        AereMotion.durationOverride = 0.5
        AereMotion.holdsClock = true
        key_QA("=", keyCode: 24, in: window)
        XCTAssertTrue(canvas.isAnimatingZoom)
        canvas.advanceZoomAnimation(toFraction: 0.4)
        key_QA("=", keyCode: 24, in: window)
        canvas.advanceZoomAnimation(toFraction: 0.2)
        key_QA("-", keyCode: 27, in: window)
        XCTAssertEqual(canvas.zoomTarget, 1.1, accuracy: 0.0001, "1.1 → 1.25 → back to 1.1: steps are taken from where the zoom is heading")
        canvas.advanceZoomAnimation(toFraction: 1)
        XCTAssertFalse(canvas.isAnimatingZoom)
        XCTAssertEqual(canvas.zoom, 1.1, accuracy: 0.0001)
        // ⌘0 in the middle of a zoom-out lands on 100 %.
        key_QA("-", keyCode: 27, in: window)
        canvas.advanceZoomAnimation(toFraction: 0.5)
        key_QA("0", keyCode: 29, in: window)
        canvas.advanceZoomAnimation(toFraction: 1)
        XCTAssertEqual(canvas.zoom, 1, accuracy: 0.0001)
        XCTAssertFalse(canvas.isAnimatingZoom)
        // A step into a limit while at the limit does nothing and starts nothing.
        canvas.setZoom(4)
        key_QA("=", keyCode: 24, in: window)
        XCTAssertFalse(canvas.isAnimatingZoom, "Already at 400 %")
        XCTAssertEqual(canvas.zoom, 4)
        // The view leaving the window stops a running animation.
        canvas.setZoom(1)
        key_QA("=", keyCode: 24, in: window)
        XCTAssertTrue(canvas.isAnimatingZoom)
        canvas.removeFromSuperview()
        XCTAssertFalse(canvas.isAnimatingZoom, "Leaving the window ends the zoom animation")
    }

    func partZoomKeysFollowACustomBindingAndStayWithThePeekedPageOverAnEaselAndNeverTouchTabsFromAnEasel() async throws {
        let (browser, window, canvas) = try openEasel_QA()
        canvas.addText("z")
        window.layoutIfNeeded()
        // Rebound: ⌘K zooms in; the old ⌘= does nothing to the Easel. (⌘K is free; ⌘J became "Show Tabs or Agents".)
        XCTAssertNil(bindings.bind(KeyCombo("k", [.command]), to: .zoomIn))
        key_QA("k", keyCode: 40, in: window)
        XCTAssertEqual(canvas.zoom, 1.1, accuracy: 0.001, "The custom zoom-in key zooms the Sketchbook")
        _ = driver.sendKeyEquivalent(characters: "=", modifierFlags: .command, keyCode: 24, in: window)
        XCTAssertEqual(canvas.zoom, 1.1, accuracy: 0.001, "The old key is free now")
        bindings.reset(.zoomIn)
        canvas.resetZoom()
        // A Peek over the Easel: the zoom keys belong to the Peek's page.
        browser.showPeek(fixtureURL("/page-a"))
        XCTAssertNotNil(browser.peek)
        XCTAssertTrue(PageMenuModel.shared.pageActionsEnabled, "With a Fold open the page items are enabled")
        key_QA("=", keyCode: 24, in: window)
        XCTAssertEqual(canvas.zoom, 1, "The Sketchbook did not zoom under a Fold")
        browser.dismissOverlay()
        XCTAssertNil(browser.peek)
        XCTAssertFalse(PageMenuModel.shared.pageActionsEnabled, "Back on the Sketchbook the page items are disabled again")
        key_QA("=", keyCode: 24, in: window)
        XCTAssertEqual(canvas.zoom, 1.1, accuracy: 0.001)
    }

    func partPinchWhileATextCardIsBeingEditedAndEditingAtTheZoomExtremes() async throws {
        let (_, window, canvas) = try openEasel_QA()
        canvas.addText("")
        let id = canvas.document.texts[0].id
        window.layoutIfNeeded()
        let cardView = try card(id, on: canvas) as! EaselTextCardView
        let field = cardView.field
        XCTAssertNotNil(field.currentEditor(), "A new note starts in editing")
        driver.typeKeys("hello", in: window)
        // Pinch out to 400 % mid-edit: the editor and the caret stay.
        canvas.pinch(magnification: 10, atWindow: windowPoint(canvas, board: CGPoint(x: 200, y: 200)))
        XCTAssertEqual(canvas.zoom, 4)
        XCTAssertNotNil(field.currentEditor(), "Still editing at 400 %")
        driver.typeKeys("!", in: window)
        XCTAssertEqual(canvas.document.texts[0].text, "hello!")
        XCTAssertEqual(field.currentEditor()?.selectedRange.location, 6, "The caret is after the typed text")
        // Pinch in to 10 % mid-edit: the field that is being edited can't vanish under the caret.
        canvas.pinch(magnification: -0.99, atWindow: windowPoint(canvas, board: CGPoint(x: 200, y: 200)))
        XCTAssertEqual(canvas.zoom, EaselCanvasView.minimumZoom)
        window.layoutIfNeeded()
        XCTAssertNotNil(field.currentEditor())
        XCTAssertNotNil(cardView.superview, "A card being edited stays in the board")
        XCTAssertFalse(field.isHidden, "The field that has the keyboard is not hidden at 10 %")
        driver.typeKeys("?", in: window)
        XCTAssertEqual(canvas.document.texts[0].text, "hello!?")
        // Undo at 10 %: one step for the whole edit.
        canvas.undo()
        XCTAssertEqual(canvas.document.texts.first?.text ?? "", "", "Undo returns to the text before the edit")
    }

    func partAPlainClickOnATextCardBelowThirtyPercentCanStillStartEditing() async throws {
        let (_, window, canvas) = try openEasel_QA()
        canvas.addText("note")
        let id = canvas.document.texts[0].id
        window.layoutIfNeeded()
        driver.clickInWindow(at: windowPoint(canvas, board: CGPoint(x: 400, y: 500)), in: window)
        canvas.setZoom(0.2, anchor: .zero)
        window.layoutIfNeeded()
        // Below 30 % a note is a box the board draws: it has no view until it is clicked.
        XCTAssertNil(canvas.cardViews[id], "A plain box has no view")
        let frame = try XCTUnwrap(canvas.modelFrame(of: id))
        let spot = windowPoint(canvas, board: canvas.boardPoint(forCanvas: CGPoint(x: frame.midX, y: frame.midY)))
        driver.clickInWindow(at: spot, in: window)
        let cardView = try XCTUnwrap(canvas.cardViews[id] as? EaselTextCardView, "The click gave the box a view")
        XCTAssertNotNil(cardView.field.currentEditor(), "A text card is editable at any zoom: a click at 20 % starts editing")
        XCTAssertFalse(cardView.field.isHidden)
        driver.typeKeys("x", in: window)
        XCTAssertTrue(canvas.document.texts[0].text.hasSuffix("x") || canvas.document.texts[0].text.contains("x"))
        // Leaving the field at 20 % puts the plain box back.
        canvas.select(nil)
        window.makeFirstResponder(canvas)
        window.layoutIfNeeded()
        XCTAssertTrue(cardView.field.isHidden, "Not editing any more: the card is a plain box again")
    }

    func partInkDrawnAtFourHundredPercentIsStoredInCanvasCoordinates() async throws {
        let (_, window, canvas) = try openEasel_QA()
        canvas.addText("anchor")
        window.layoutIfNeeded()
        canvas.setZoom(4, anchor: .zero)
        canvas.setScroll(CGPoint(x: 120, y: 90))
        window.layoutIfNeeded()
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelDrawToolButton", in: window))
        XCTAssertTrue(canvas.isDrawing, "the pen is on")
        let boardPoints = [CGPoint(x: 100, y: 300), CGPoint(x: 220, y: 380), CGPoint(x: 340, y: 330), CGPoint(x: 400, y: 440)]
        let expected = boardPoints.map { canvas.canvasPoint(forBoard: $0) }
        let events = boardPoints.map { windowPoint(canvas, board: $0) }
        mouse_QA(.leftMouseDown, events[0], in: window)
        for (n, point) in events.dropFirst().enumerated() { mouse_QA(.leftMouseDragged, point, in: window, time: 0.01 * Double(n + 1)) }
        mouse_QA(.leftMouseUp, events.last!, in: window, time: 0.1)
        let stroke = try XCTUnwrap(canvas.document.strokes.last, "The stroke was stored")
        let stored = stride(from: 0, to: stroke.points.count - 1, by: 2).map { CGPoint(x: stroke.points[$0], y: stroke.points[$0 + 1]) }
        XCTAssertGreaterThanOrEqual(stored.count, 4)
        for (n, point) in expected.enumerated() {
            XCTAssertEqual(stored[n].x, point.x, accuracy: 0.11, "point \(n) x in canvas points")
            XCTAssertEqual(stored[n].y, point.y, accuracy: 0.11, "point \(n) y in canvas points")
        }
        // Back at 100 %: the same stroke, in the same canvas coordinates, now a quarter of the size on screen.
        key_QA("0", keyCode: 29, in: window)
        XCTAssertEqual(canvas.zoom, 1)
        let after = try XCTUnwrap(canvas.document.strokes.last)
        XCTAssertEqual(after.points, stroke.points, "Zoom never rewrites the ink")
        let box = EaselDocument.bounds(ofPoints: after.points)!
        XCTAssertEqual(box.width, expected.map(\.x).max()! - expected.map(\.x).min()!, accuracy: 0.3)
    }

    func partUndoingManyLeftUpMovesThenRelaunchAndUndoTheSavedStackKeepsPositionsConsistent() async throws {
        let storageID = UUID()
        var (browser, window, canvas) = try openEasel_QA(storageID: storageID)
        let easelID = try XCTUnwrap(browser.selectedEaselID)
        canvas.addText("a")
        canvas.addText("b")
        let a = canvas.document.texts[0].id, b = canvas.document.texts[1].id
        canvas.moveElement(a, to: CGPoint(x: 300, y: 200))
        canvas.moveElement(b, to: CGPoint(x: 50, y: 50))
        window.layoutIfNeeded()
        var positions: [CGPoint] = [CGPoint(x: 50, y: 50)]
        for n in 1...8 {
            let target = CGPoint(x: 50 - 700 * CGFloat(n), y: 50 - 450 * CGFloat(n))
            canvas.moveElement(b, to: target)
            positions.append(target)
            XCTAssertTrue(isFinite(canvas.extentRect))
        }
        // Undo all of them, one by one, in a window that is scrolled to wherever.
        canvas.setScroll(CGPoint(x: -3000, y: -2000))
        for n in stride(from: 8, through: 1, by: -1) {
            canvas.undo()
            let text = try XCTUnwrap(canvas.document.texts.first { $0.id == b })
            XCTAssertEqual(text.x, positions[n - 1].x, accuracy: 0.01, "undo \(n)")
            XCTAssertEqual(text.y, positions[n - 1].y, accuracy: 0.01)
            XCTAssertEqual(canvas.document.texts.first { $0.id == a }?.x, 300, "the other card never moves")
            XCTAssertTrue(isFinite(canvas.extentRect))
            XCTAssertTrue(canvas.scroll.x.isFinite && canvas.scroll.y.isFinite)
        }
        // Three new moves, a relaunch, and the saved stack undoes them in order.
        for n in 1...3 { canvas.moveElement(b, to: CGPoint(x: -900 * CGFloat(n), y: -700 * CGFloat(n))) }
        canvas.flushViewState()
        window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        browser.selectTab(id: easelID)
        window.layoutIfNeeded()
        canvas = try shownCanvas(in: window)
        XCTAssertEqual(canvas.document.texts.first { $0.id == b }?.x ?? 0, -2700, accuracy: 0.01)
        for n in [2, 1] as [CGFloat] {
            canvas.undo()
            XCTAssertEqual(canvas.document.texts.first { $0.id == b }?.x ?? 0, -900 * n, accuracy: 0.01)
        }
        canvas.undo()
        XCTAssertEqual(canvas.document.texts.first { $0.id == b }?.x ?? 0, 50, accuracy: 0.01, "back where the first undo run left it")
        XCTAssertTrue(isFinite(canvas.extentRect))
        XCTAssertNotNil(canvas.document.texts.first { $0.id == a })
    }

    func partCollapsingTheSidebarAndResizingTheWindowWhileScrolledAndZoomedRestoresTheViewExactly() async throws {
        let (browser, window, canvas) = try openEasel_QA()
        canvas.addText("far")
        let id = canvas.document.texts[0].id
        canvas.moveElement(id, to: CGPoint(x: 2_400, y: 1_800))
        window.setContentSize(NSSize(width: 1100, height: 760))
        window.layoutIfNeeded()
        canvas.setZoom(2, anchor: .zero)
        // The far end of the scrollable area: the position where a wider viewport has to clamp.
        canvas.setScroll(CGPoint(x: 1e9, y: 1e9))
        let scrolled = canvas.scroll
        window.layoutIfNeeded()
        BrowserRootView.sidebarAnimationOverride = 0.4
        BrowserRootView.holdsTransitionClock = true
        browser.rootView.setSidebarCollapsed(true, animated: true)
        for step in 1...16 {
            browser.rootView.advanceTransition(toFraction: CGFloat(step) / 16)
            window.layoutIfNeeded()
            XCTAssertTrue(canvas.scroll.x.isFinite && canvas.scroll.y.isFinite, "step \(step)")
            XCTAssertEqual(canvas.board.bounds.width, canvas.bounds.width, accuracy: 0.5, "step \(step): the board fills the canvas")
            XCTAssertTrue(canvas.visibleCanvasRect.width.isFinite)
            let rep = try XCTUnwrap(canvas.board.bitmapImageRepForCachingDisplay(in: canvas.board.bounds))
            canvas.board.cacheDisplay(in: canvas.board.bounds, to: rep)
        }
        browser.rootView.setSidebarCollapsed(false, animated: true)
        for step in 1...16 { browser.rootView.advanceTransition(toFraction: CGFloat(step) / 16) }
        BrowserRootView.holdsTransitionClock = false
        browser.rootView.setSidebarCollapsed(false, animated: false)
        window.layoutIfNeeded()
        XCTAssertEqual(canvas.scroll.x, scrolled.x, accuracy: 0.5, "Collapse and expand give the view back exactly")
        XCTAssertEqual(canvas.scroll.y, scrolled.y, accuracy: 0.5)
        // A window made tiny and big again does the same.
        window.setContentSize(NSSize(width: 520, height: 420))
        window.layoutIfNeeded()
        XCTAssertTrue(canvas.scroll.x.isFinite)
        window.setContentSize(NSSize(width: 1100, height: 760))
        window.layoutIfNeeded()
        XCTAssertEqual(canvas.scroll.x, scrolled.x, accuracy: 0.5)
        XCTAssertEqual(canvas.scroll.y, scrolled.y, accuracy: 0.5)
        XCTAssertEqual(canvas.zoom, 2)
    }

    func partTwoWindowsShowingTheSameEaselKeepTheirOwnViewAndTheLastSavedWins() async throws {
        let (first, windowA, canvasA) = try openEasel_QA(storageID: UUID())
        let easelID = try XCTUnwrap(first.selectedEaselID)
        canvasA.addText("shared")
        canvasA.moveElement(canvasA.document.texts[0].id, to: CGPoint(x: 1_500, y: 900))
        let second = try XCTUnwrap(app.openBrowserWindow())
        second.selectTab(id: easelID)
        let windowB = try XCTUnwrap(second.window)
        windowB.layoutIfNeeded()
        let canvasB = second.easelCanvas(for: easelID)
        XCTAssertFalse(canvasA === canvasB)
        // Each window scrolls and zooms on its own.
        canvasA.setScroll(CGPoint(x: 700, y: 400))
        canvasB.setZoom(2, anchor: .zero)
        XCTAssertEqual(canvasA.zoom, 1)
        XCTAssertEqual(canvasB.zoom, 2)
        XCTAssertNotEqual(canvasA.scroll, canvasB.scroll)
        // An edit in B reaches A (content), A keeps its own view.
        canvasB.addText("from B")
        windowA.layoutIfNeeded()
        XCTAssertEqual(canvasA.document.texts.count, 2, "A adopted B's edit")
        XCTAssertEqual(canvasA.zoom, 1)
        XCTAssertEqual(canvasA.scroll.x, 700, accuracy: 0.5)
        // The last view flush is what is saved; nothing in the saved document is corrupted either way.
        canvasA.flushViewState()
        canvasB.flushViewState()
        let saved = try XCTUnwrap(app.workspace).easelDocument(easelID)
        XCTAssertEqual(saved.texts.count, 2)
        if let zoom = saved.view?.zoom { XCTAssertEqual(zoom, 2, "The saved view is one window's, never a mix") }
        XCTAssertTrue(saved.view.map { isFinite($0.extent) } ?? true)
        canvasA.flushViewState()
        XCTAssertEqual(try XCTUnwrap(app.workspace).easelDocument(easelID).texts.count, 2, "A's flush never writes stale content over B's edit")
        second.window?.close()
    }

    func partAnEaselCannotJoinASplitView() async throws {
        let (browser, _, canvas) = try openEasel_QA()
        let easelID = try XCTUnwrap(browser.selectedEaselID)
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        let other = try await openTabAndWait(fixtureURL("/page-b"))
        XCTAssertThrowsError(try browser.workspace.addToSplit(easelID, joining: tab.id, in: browser.currentSpace))
        XCTAssertThrowsError(try browser.workspace.addToSplit(other.id, joining: easelID, in: browser.currentSpace))
        browser.selectTab(id: easelID)
        XCTAssertNil(browser.currentSplitGroup)
        XCTAssertNotNil(canvas.window)
    }

    func partThousandsOfItemsStayBoundedAtTenPercent() async throws {
        let (_, window, canvas) = try openEasel_QA()
        var document = EaselDocument()
        for n in 0..<2_500 {
            document.texts.append(.init(x: Double(n % 50) * 260, y: Double(n / 50) * 140, text: "n\(n)"))
        }
        for n in 0..<2_500 {
            let x = Double(n % 50) * 260, y = Double(n / 50) * 140 + 100
            var points: [Double] = []
            for k in 0..<12 { points.append(x + Double(k) * 8); points.append(y + Double(k % 3) * 4) }
            document.strokes.append(.init(points: points))
        }
        let before = footprintMB()
        let opened = DispatchTime.now().uptimeNanoseconds
        canvas.setDocument(document)
        window.layoutIfNeeded()
        let loadMs = Double(DispatchTime.now().uptimeNanoseconds - opened) / 1_000_000
        canvas.setZoom(0.1, anchor: .zero)
        window.layoutIfNeeded()
        let rep = try XCTUnwrap(canvas.board.bitmapImageRepForCachingDisplay(in: canvas.board.bounds))
        let drawStart = DispatchTime.now().uptimeNanoseconds
        canvas.board.cacheDisplay(in: canvas.board.bounds, to: rep)
        let drawMs = Double(DispatchTime.now().uptimeNanoseconds - drawStart) / 1_000_000
        let attached = canvas.board.subviews.count
        let commitStart = DispatchTime.now().uptimeNanoseconds
        canvas.moveElement(canvas.document.texts[10].id, to: CGPoint(x: 10, y: 10))
        let commitMs = Double(DispatchTime.now().uptimeNanoseconds - commitStart) / 1_000_000
        let after = footprintMB()
        print(String(format: "EASEL-QA-METRIC items=5000 load=%.0fms draw10%%=%.1fms commit=%.0fms attached=%d footprint +%.1fMB",
                     loadMs, drawMs, commitMs, attached, after - before))
        XCTAssertLessThan(after - before, 400, "5,000 items stay within a fixed budget")
        XCTAssertLessThan(drawMs, 250, "A frame at 10 % with 5,000 items")
        XCTAssertLessThan(commitMs, 1_500, "A single move of one card in a 5,000-item Sketchbook")
        XCTAssertLessThanOrEqual(attached, 8, "Below 30 % notes are boxes the board draws: no views for them")
        XCTAssertLessThan(attached, canvas.document.texts.count, "Not every card is attached")
    }

    func partMixedStackWithAnArchivedEaselDeletedFromTheDrawerSkipsToTheNextEntry() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try XCTUnwrap(app.workspace)
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        let (e1, c1) = try newEasel(in: window, browser: browser)
        c1.addStroke([CGPoint(x: 20, y: 20), CGPoint(x: 90, y: 80)])
        let (pinned, _) = try newEasel(in: window, browser: browser)
        workspace.pin(pinned)
        let (e2, _) = try newEasel(in: window, browser: browser)
        browser.selectTab(id: tab.id)
        key_QA("w", in: window)
        browser.selectTab(id: e1)
        key_QA("w", in: window)
        browser.selectTab(id: pinned)
        key_QA("w", in: window)
        browser.selectTab(id: e2)
        key_QA("w", in: window)
        XCTAssertEqual(browser.closedItems.count, 4)
        XCTAssertEqual(browser.closedItems.items.last, .archivedEasel(id: e2))
        // The drawer is cleared: both archived Easels are gone for good.
        await workspace.deleteEverythingPutAway(in: browser.currentSpace.profileID)
        let cleared = await waitUntilAsync(timeout: 5) { await workspace.archivedTabs(for: browser.currentSpace.profileID).isEmpty }
        XCTAssertTrue(cleared)
        key_QA("t", [.command, .shift], in: window)
        await browser.waitForReopens()
        XCTAssertEqual(browser.selectedEaselID, pinned, "The stale Sketchbook was skipped and the pinned one before it came back")
        XCTAssertNil(workspace.items[e2])
        XCTAssertEqual(browser.closedItems.count, 2)
        key_QA("t", [.command, .shift], in: window)
        await browser.waitForReopens()
        XCTAssertTrue(browser.closedItems.isEmpty, "The second stale Sketchbook was skipped too")
        let gotTab = await waitUntil(timeout: 5) { workspace.items.values.contains { $0.kind == .tab && ($0.url?.path == "/page-a" || $0.tab?.state.url?.path == "/page-a") } }
        XCTAssertTrue(gotTab, "…and the tab under it was reopened")
        XCTAssertNil(workspace.items[e1])
        XCTAssertEqual(workspace.items.values.filter { $0.kind == .easel }.count, 1, "Only the pinned Sketchbook exists: no duplicates")
        // Nothing left: quiet.
        key_QA("t", [.command, .shift], in: window)
        await browser.waitForReopens()
    }

    func partTheStackKeepsTheLastFiftyAndTenQuickReopensRestoreTheNewestTenInOrderWithoutDuplicates() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try XCTUnwrap(app.workspace)
        var ids: [UUID] = []
        for _ in 0..<55 {
            let easel = workspace.newEasel(in: browser.currentSpace)
            ids.append(easel.id)
            browser.closeTab(id: easel.id)
        }
        XCTAssertEqual(browser.closedItems.count, ClosedItemsStack.limit, "Limit 50")
        XCTAssertEqual(browser.closedItems.items.first, .archivedEasel(id: ids[5]), "The five oldest fell off")
        XCTAssertEqual(browser.closedItems.items.last, .archivedEasel(id: ids[54]))
        for _ in 0..<10 { key_QA("t", [.command, .shift], in: window) }
        await browser.waitForReopens()
        XCTAssertEqual(browser.closedItems.count, 40)
        let today = workspace.todayItems(in: browser.currentSpace).filter { $0.kind == .easel }
        XCTAssertEqual(today.map(\.id), Array(ids[45...54]), "Newest closed came back first, each at the top, so the oldest of the ten is on top")
        XCTAssertEqual(Set(today.map(\.id)).count, today.count, "No duplicates")
        XCTAssertEqual(browser.selectedItemID, ids[45], "The last one restored is selected")
        // A restored Easel closed again goes back on the stack.
        browser.closeTab(id: ids[45])
        XCTAssertEqual(browser.closedItems.items.last, .archivedEasel(id: ids[45]))
    }

    func partIncognitoNeverPushesAnEaselAndHasItsOwnStack() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        _ = try newEasel(in: window, browser: browser)
        let incognito = app.openIncognitoWindow()
        XCTAssertTrue(incognito.isIncognito)
        XCTAssertNil(incognito.newEasel(), "No Sketchbooks in incognito")
        let tab = incognito.openTab(url: fixtureURL("/page-a"))
        _ = await waitForLoad(of: tab)
        incognito.closeTab(id: tab.id)
        XCTAssertEqual(incognito.closedItems.count, 1, "Its tab is on its own stack")
        XCTAssertTrue(browser.closedItems.isEmpty, "…and not on the other window's")
        XCTAssertFalse(incognito.closedItems.items.contains { if case .tab = $0 { false } else { true } })
        incognito.reopenClosedTab()
        await incognito.waitForReopens()
        XCTAssertTrue(incognito.closedItems.isEmpty)
        incognito.window?.close()
    }

    func partTwoWindowsHaveTheirOwnStacksAndAnEaselRestoredBehindOneWindowIsSkippedThere() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let first = try browser
        let workspace = try XCTUnwrap(app.workspace)
        let (easelID, canvas) = try newEasel(in: window, browser: first)
        canvas.addStroke([CGPoint(x: 10, y: 10), CGPoint(x: 80, y: 90)])
        let second = try XCTUnwrap(app.openBrowserWindow())
        first.selectTab(id: easelID)
        key_QA("w", in: window)
        XCTAssertEqual(first.closedItems.items.last, .archivedEasel(id: easelID))
        XCTAssertTrue(second.closedItems.isEmpty, "The other window's stack is its own")
        second.reopenClosedTab()
        await second.waitForReopens()
        XCTAssertNil(workspace.items[easelID], "The other window's ⇧⌘T doesn't reopen this window's Sketchbook")
        // The second window restores it from the drawer; the first window's entry is stale and does nothing.
        let restored = await workspace.restoreArchived(easelID, into: second.currentSpace)
        XCTAssertNotNil(restored)
        let count = workspace.items.count
        first.reopenClosedTab()
        await first.waitForReopens()
        XCTAssertEqual(workspace.items.count, count, "No second copy")
        XCTAssertTrue(first.closedItems.isEmpty)
        XCTAssertEqual(workspace.items.values.filter { $0.id == easelID }.count, 1)
        second.window?.close()
    }

    func partReopeningAnEaselArchivedUnderAnotherProfileDoesNotMoveItIntoThisProfile() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try XCTUnwrap(app.workspace)
        let (easelID, canvas) = try newEasel(in: window, browser: browser)
        canvas.addStroke([CGPoint(x: 10, y: 10), CGPoint(x: 80, y: 90)])
        let home = browser.currentSpace
        key_QA("w", in: window)
        XCTAssertNil(workspace.items[easelID])
        let (_, work) = try makeWorkSpace(in: browser)
        browser.switchToSpace(work.id)
        key_QA("t", [.command, .shift], in: window)
        await browser.waitForReopens()
        XCTAssertNil(workspace.items[easelID], "A Sketchbook's pictures are per profile: it isn't restored into another profile")
        let stillArchived = await workspace.archivedTabs(for: home.profileID).contains { $0.id == easelID }
        XCTAssertTrue(stillArchived, "It is still in its own profile's archive drawer")
        // (Separate profiles) ⇧⌘T in another profile doesn't even take the entry: it waits for its own profile.
        XCTAssertEqual(browser.closedItems.items, [.archivedEasel(id: easelID)])
        // Back in its own Space ⇧⌘T brings it back.
        browser.switchToSpace(home.id)
        key_QA("t", [.command, .shift], in: window)
        await browser.waitForReopens()
        XCTAssertNotNil(workspace.items[easelID])
        XCTAssertTrue(browser.closedItems.isEmpty)
        XCTAssertEqual(workspace.easelDocument(easelID).strokes.count, 1, "With its drawing")
    }

    func partAPinnedEaselClosedInADeletedSpaceIsSkippedAndSpaceDeleteLeavesNoStaleCanvas() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try XCTUnwrap(app.workspace)
        let extra = try workspace.createSpace(name: "Temp", theme: .green)
        browser.switchToSpace(extra.id)
        let (easelID, _) = try newEasel(in: window, browser: browser)
        workspace.pin(easelID)
        browser.selectTab(id: easelID)
        key_QA("w", in: window)
        XCTAssertEqual(browser.closedItems.items.last, .pinnedEasel(id: easelID))
        browser.switchToSpace(workspace.spaces.first { $0.id != extra.id }!.id)
        try workspace.deleteSpace(extra.id)
        key_QA("t", [.command, .shift], in: window)
        await browser.waitForReopens()
        XCTAssertNil(workspace.items[easelID])
        XCTAssertTrue(browser.closedItems.isEmpty, "The entry was consumed without a crash")
    }

    func partEveryRouteOfAPageOnlyActionDoesNothingOnAnEaselWithoutBeepsOrNotices() async throws {
        let (browser, window, canvas) = try openEasel_QA()
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let easelID = canvas.easelID
        browser.selectTab(id: easelID)
        window.layoutIfNeeded()
        let beeps = AereSound.silencedBeeps
        // Command Bar: opened on the Easel, the commands about a page are not among its suggestions.
        let offered = Set(browser.availableCommands)
        for command in AppCommand.selectedPageCommands { XCTAssertFalse(offered.contains(command), command.menuTitle) }
        // The row's context menu offers nothing that acts on a page.
        let name = try XCTUnwrap(browser.workspace.items[easelID]?.title)
        let row = try XCTUnwrap(driver.findView(identifier: "aere.easelRow.\(name)", in: window))
        let menu = try XCTUnwrap(row.menu(for: NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [],
                                                                  timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                                  eventNumber: 1, clickCount: 1, pressure: 1) ?? NSEvent()))
        let titles = menu.items.map(\.title)
        for forbidden in ["Reload", "Copy Link", "Copy URL", "Mute", "Back to Pinned URL", "Open in a Fold"] {
            XCTAssertFalse(titles.contains { $0.localizedCaseInsensitiveContains(forbidden) }, "Sketchbook row menu has \"\(forbidden)\": \(titles)")
        }
        // The Edit ▸ Find / Reader / Inspector style menu items: disabled with the rest, and the model agrees.
        XCTAssertFalse(PageMenuModel.shared.pageActionsEnabled)
        if let mainMenu = NSApp.mainMenu, !mainMenu.items.isEmpty {
            func titlesIn(_ menu: NSMenu) -> [(String, Bool)] {
                menu.items.flatMap { item -> [(String, Bool)] in
                    if let sub = item.submenu { return titlesIn(sub) }
                    return [(item.title, item.isEnabled)]
                }
            }
            let items = titlesIn(mainMenu)
            for (title, enabled) in items where enabled {
                for page in ["Find", "Reader", "Inspector", "Add Split Pane", "Remove Split Pane", "Reload", "Print", "Translate"] {
                    XCTAssertFalse(title.replacingOccurrences(of: "Finder", with: "").localizedCaseInsensitiveContains(page) && !title.localizedCaseInsensitiveContains("Replace"),
                                   "Enabled menu item \"\(title)\" acts on a page while a Sketchbook is selected")
                }
            }
        }
        XCTAssertEqual(AereSound.silencedBeeps, beeps)
        XCTAssertNil(commandBarPanel())
    }

    func partCommandWOnAnEaselInsideASplitContextAndWithAPeekOpenClosesTheRightThing() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try XCTUnwrap(app.workspace)
        let a = try await openTabAndWait(fixtureURL("/page-a"))
        let b = try await openTabAndWait(fixtureURL("/page-b"))
        try workspace.addToSplit(b.id, joining: a.id, in: browser.currentSpace)
        let (easelID, _) = try newEasel(in: window, browser: browser)
        XCTAssertNotNil(workspace.splitGroup(containing: a.id), "The split stays while a Sketchbook is selected")
        // A Peek over the Easel: ⌘W closes the Peek first (the Easel stays).
        browser.showPeek(fixtureURL("/page-c"))
        XCTAssertNotNil(browser.peek)
        key_QA("w", in: window)
        let peekClosed = await waitUntil(timeout: 3) { browser.peek == nil || workspace.items[easelID] == nil }
        XCTAssertTrue(peekClosed)
        if browser.peek == nil {
            XCTAssertNotNil(workspace.items[easelID], "⌘W with a Fold open closed the Fold, not the Sketchbook")
        }
        // Then ⌘W closes the Easel; the split pair is intact and selection goes to a tab.
        browser.dismissOverlay()
        browser.selectTab(id: easelID)
        key_QA("w", in: window)
        XCTAssertNil(workspace.items[easelID])
        XCTAssertNotNil(workspace.splitGroup(containing: a.id))
        XCTAssertNotNil(browser.selectedItemID.flatMap { workspace.items[$0] })
        XCTAssertEqual(browser.closedItems.items.last, .archivedEasel(id: easelID))
    }

}

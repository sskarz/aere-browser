@testable import Aere_Browser
import AppKit
import CoreGraphics
import Darwin
import Foundation
import UniformTypeIdentifiers
import WebKit
import XCTest

/// Scenarios merged out of `CaptureSmokeE2ETests` (see the test list in `CaptureE2ETests.swift`).
@MainActor
extension CaptureE2ETests {
    func partRegionCaptureByShortcutHasTheRealPixelsOfTheDraggedArea() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let (tab, webView) = try await openCapturePage("/capture/blocks")
        XCTAssertNil(browser.capture.overlay)

        XCTAssertTrue(pressCaptureShortcut(in: window), "⇧⌘2 reaches the window")
        let up = await waitForPicker(in: browser)
        XCTAssertTrue(up, "The picker opens")
        let overlay = try XCTUnwrap(browser.capture.overlay)
        XCTAssertNotNil(driver.findView(identifier: "aere.captureOverlay", in: window))
        XCTAssertEqual(overlay.selection, nil)
        saveSnapshot(window: window, "capture-picker-empty-light")

        // Mid-drag: the selection reports its rectangle (web view points) and the size is drawn.
        let start = windowPoint(redRegion.from.x, redRegion.from.y, in: webView)
        let middle = windowPoint(150, 120, in: webView)
        let end = windowPoint(redRegion.to.x, redRegion.to.y, in: webView)
        func send(_ type: NSEvent.EventType, _ point: NSPoint, _ offset: Double) {
            if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime + offset,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                                              pressure: type == .leftMouseUp ? 0 : 1) {
                window.sendEvent(event)
            }
        }
        send(.leftMouseDown, start, 0)
        send(.leftMouseDragged, middle, 0.01)
        let selection = try XCTUnwrap(driver.findView(identifier: "aere.captureSelection", in: window))
        XCTAssertEqual(selection.accessibilityValue() as? String, "30,50,120,70")
        XCTAssertTrue(overlay.isDragging)
        window.layoutIfNeeded()
        saveSnapshot(window: window, "capture-picker-dragging-light")
        send(.leftMouseDragged, end, 0.02)
        XCTAssertEqual(selection.accessibilityValue() as? String, "30,50,230,150")
        send(.leftMouseUp, end, 0.03)

        let shown = await waitForCaptureCard(in: browser)
        XCTAssertTrue(shown, "The result card opens")
        XCTAssertNil(browser.capture.overlay, "The picker is gone")
        guard case .captured(let width, let height, .region)? = browser.capture.lastOutcome else {
            return XCTFail("Outcome: \(String(describing: browser.capture.lastOutcome))")
        }
        let picture = try XCTUnwrap(browser.capture.picture)
        let rep = try bitmap(of: picture.rendered.png)
        XCTAssertEqual(rep.pixelsWide, width)
        XCTAssertEqual(rep.pixelsHigh, height)
        let scale = Double(width) / 230
        print("CAPTURE-METRIC region 230x150 pt -> \(width)x\(height) px, scale \(scale), backing \(window.backingScaleFactor)")
        XCTAssertGreaterThanOrEqual(scale, 1)
        XCTAssertEqual(Double(height) / 150, scale, accuracy: 0.05, "Same scale in both directions")
        XCTAssertEqual(scale, window.backingScaleFactor, accuracy: 0.05, "Captured at the screen's backing scale")
        func at(_ x: Double, _ y: Double) -> (Int, Int) { (Int(x * scale), Int(y * scale)) }
        // Region-local points: the red block is (40, 60)..(240, 180) on the page, so (10, 10)..(210, 130) here.
        let red = at(110, 70), white = at(5, 5), whiteRight = at(225, 70)
        let redPixel = try rgb(rep, x: red.0, y: red.1)
        XCTAssertTrue(try pixel(rep, x: red.0, y: red.1, is: 0xE02020), "Inside the red block: \(redPixel)")
        XCTAssertTrue(try pixel(rep, x: white.0, y: white.1, is: 0xFFFFFF), "Page white at the corner")
        XCTAssertTrue(try pixel(rep, x: whiteRight.0, y: whiteRight.1, is: 0xFFFFFF), "Page white right of the block")
        let edge = at(9, 70), edgeIn = at(12, 70)
        XCTAssertTrue(try pixel(rep, x: edge.0, y: edge.1, is: 0xFFFFFF), "Left of the block's edge")
        XCTAssertTrue(try pixel(rep, x: edgeIn.0, y: edgeIn.1, is: 0xE02020), "Right of the block's edge")
        // Nothing of the veil, the outline or the card is in the picture.
        XCTAssertFalse(try pixel(rep, x: white.0, y: white.1, is: 0xE8E8E8, tolerance: 8), "No veil in the picture")

        // The card.
        for id in ["aere.captureCard", "aere.captureThumbnail", "aere.captureCaption", "aere.captureCopyButton",
                   "aere.captureSaveButton", "aere.captureEaselPicker", "aere.captureCloseButton", "aere.captureNotice"] {
            XCTAssertNotNil(driver.findView(identifier: id, in: window), "\(id) exists")
        }
        XCTAssertEqual(browser.capture.card?.notice, "")
        let caption = try XCTUnwrap(driver.findView(identifier: "aere.captureCaption", in: window)?.accessibilityValue() as? String)
        XCTAssertTrue(caption.contains("Region"), caption)
        saveSnapshot(window: window, "capture-card-light")
        XCTAssertEqual(tab.state.url?.path(), "/capture/blocks", "The page was not touched")
    }

    func partEscapeMidDragAndOutsideClicksCancelWithNoCardAndNoFile() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let profileID = browser.currentSpace.profileID
        let (_, webView) = try await openCapturePage("/capture/blocks")

        // Esc in the middle of a drag.
        pressCaptureShortcut(in: window)
        var up = await waitForPicker(in: browser)
        XCTAssertTrue(up)
        let overlay = try XCTUnwrap(browser.capture.overlay)
        let start = windowPoint(30, 50, in: webView), middle = windowPoint(150, 120, in: webView)
        func send(_ type: NSEvent.EventType, _ point: NSPoint, _ offset: Double) {
            if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime + offset,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                                              pressure: 1) {
                window.sendEvent(event)
            }
        }
        send(.leftMouseDown, start, 0)
        send(.leftMouseDragged, middle, 0.01)
        XCTAssertTrue(overlay.isDragging)
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        XCTAssertNil(browser.capture.overlay, "Esc closes the picker")
        XCTAssertEqual(browser.capture.lastOutcome, .cancelled)
        // The mouse-up that follows captures nothing.
        send(.leftMouseUp, middle, 0.02)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertNil(browser.capture.card, "No card")
        XCTAssertNil(driver.findView(identifier: "aere.captureOverlay", in: window))
        XCTAssertEqual(captureFiles(profileID: profileID), [], "No file")
        XCTAssertFalse(browser.capture.isRunning)

        // (A press on the window's own parts, outside the page, picks them: CaptureE2ETests+Snap.)

        // A right click cancels.
        pressCaptureShortcut(in: window)
        up = await waitForPicker(in: browser)
        XCTAssertTrue(up)
        if let event = NSEvent.mouseEvent(with: .rightMouseDown, location: windowPoint(100, 100, in: webView), modifierFlags: [],
                                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                          context: nil, eventNumber: 2, clickCount: 1, pressure: 1) {
            window.sendEvent(event)
        }
        XCTAssertNil(browser.capture.overlay, "A right click cancels")

        // The shortcut again closes an open picker; a plain click on bare page (no drag, no part under it) starts over.
        pressCaptureShortcut(in: window)
        up = await waitForPicker(in: browser)
        XCTAssertTrue(up)
        driver.clickInWindow(at: windowPoint(270, 220, in: webView), in: window)
        XCTAssertNotNil(browser.capture.overlay, "A click without a drag keeps the picker")
        XCTAssertNil(browser.capture.overlay?.selection)
        pressCaptureShortcut(in: window)
        XCTAssertNil(browser.capture.overlay, "⇧⌘2 again closes it")
        XCTAssertEqual(captureFiles(profileID: profileID), [])
        XCTAssertNil(browser.capture.card)
    }

    func partRegionCaptureFromTheCommandBar() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let (_, webView) = try await openCapturePage("/capture/blocks")
        try runCommand("Capture Region", in: browser)
        let up = await waitForPicker(in: browser)
        XCTAssertTrue(up, "The Command Bar opens the picker")
        XCTAssertNil(commandBarPanel(), "The Command Bar closed")
        // Green block: (300, 60)..(500, 180).
        dragOverPage(from: NSPoint(x: 290, y: 50), to: NSPoint(x: 510, y: 190), in: webView, window: window)
        let shown = await waitForCaptureCard(in: browser)
        XCTAssertTrue(shown)
        let rep = try bitmap(of: try XCTUnwrap(browser.capture.picture).rendered.png)
        let scale = Double(rep.pixelsWide) / 220
        XCTAssertTrue(try pixel(rep, x: Int(110 * scale), y: Int(70 * scale), is: 0x20A020), "Green in the middle")
        XCTAssertTrue(try pixel(rep, x: Int(3 * scale), y: Int(3 * scale), is: 0xFFFFFF))
    }

    func partWholePageCaptureOfATallPageIncludesTheBottom() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let (_, webView) = try await openCapturePage("/capture/tall?h=3000")
        browser.run(.captureWholePage)  // (the Command Bar would rank the open "Capture Tall" tab first)
        let shown = await waitForCaptureCard(in: browser, timeout: 30)
        XCTAssertTrue(shown, "The card opens: \(String(describing: browser.capture.lastOutcome))")
        let picture = try XCTUnwrap(browser.capture.picture)
        XCTAssertNil(picture.cutNote)
        let rep = try bitmap(of: picture.rendered.png)
        let scale = Double(rep.pixelsHigh) / 3000
        print("CAPTURE-METRIC page 3000 pt tall, view \(webView.bounds.width) pt wide -> \(rep.pixelsWide)x\(rep.pixelsHigh) px, scale \(scale)")
        XCTAssertEqual(Double(rep.pixelsWide), Double(webView.bounds.width) * scale, accuracy: 3 * scale, "The page's width")
        XCTAssertEqual(scale, window.backingScaleFactor, accuracy: 0.1)
        XCTAssertTrue(try pixel(rep, x: Int(100 * scale), y: Int(50 * scale), is: 0xE02020), "Top block")
        let greenPixel = try rgb(rep, x: Int(100 * scale), y: Int(1050 * scale))
        let bottomPixel = try rgb(rep, x: Int(100 * scale), y: Int(2950 * scale))
        XCTAssertTrue(try pixel(rep, x: Int(100 * scale), y: Int(1050 * scale), is: 0x20A020), "Block 1,000 pt down: \(greenPixel)")
        XCTAssertTrue(try pixel(rep, x: Int(100 * scale), y: Int(2950 * scale), is: 0x2040E0), "The bottom block is in the picture: \(bottomPixel)")
        XCTAssertTrue(try pixel(rep, x: Int(100 * scale), y: Int(1500 * scale), is: 0xFFFFFF), "White between")
        XCTAssertTrue(try pixel(rep, x: Int(400 * scale), y: Int(50 * scale), is: 0xFFFFFF), "White right of the blocks")
        XCTAssertEqual(browser.capture.card?.notice, "", "No cut, no notice")
        // The page's own scroll position wasn't touched.
        let scrollY = try await evaluateJavaScript("window.scrollY", in: webView) as? Double
        XCTAssertEqual(scrollY ?? -1, 0, accuracy: 0.5)
    }

    func partAPageOverTheCapIsCutAndTheNoticeSaysSo() async throws {
        _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        _ = try await openCapturePage("/capture/tall?h=20000")
        browser.run(.captureWholePage)  // (the Command Bar would rank the open "Capture Tall" tab first)
        let shown = await waitForCaptureCard(in: browser, timeout: 60)
        XCTAssertTrue(shown, "The card opens: \(String(describing: browser.capture.lastOutcome))")
        let picture = try XCTUnwrap(browser.capture.picture)
        let note = try XCTUnwrap(picture.cutNote)
        // (Polish 2026-12-13) Plain words: counted in screens, never "pt".
        XCTAssertTrue(note.hasPrefix("The page is too long for one picture, so only the top "), note)
        XCTAssertTrue(note.contains("screens of about"), note)
        XCTAssertFalse(note.contains(" pt"), note)
        XCTAssertEqual(browser.capture.card?.notice, note)
        let notice = try XCTUnwrap(driver.findView(identifier: "aere.captureNotice", in: try XCTUnwrap(browser.window)))
        XCTAssertEqual(notice.accessibilityValue() as? String, note)
        // (Polish 2026-12-13) The whole sentence shows: it wraps, the card grows, and it never meets the buttons.
        let window = try XCTUnwrap(browser.window)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            window.appearance = NSAppearance(named: appearance)
            window.contentView?.layoutSubtreeIfNeeded()
            try assertCaptureNoticeShowsWhole(in: browser, name)
            saveSnapshot(window: window, "polish-capture-cut-notice-\(name)")
        }
        window.appearance = nil
        let rep = try bitmap(of: picture.rendered.png)
        let width = Double(try webView(of: try XCTUnwrap(browser.selectedTab)).bounds.width)
        // The picture is at most the cap tall (points), and at most the pixel budget.
        XCTAssertLessThanOrEqual(Double(rep.pixelsWide * rep.pixelsHigh), Double(CaptureImage.pixelBudget) * 1.02)
        let scale = Double(rep.pixelsWide) / width
        XCTAssertLessThanOrEqual(Double(rep.pixelsHigh) / scale, Double(CaptureImage.maxPageHeight) + 2)
        XCTAssertGreaterThan(Double(rep.pixelsHigh) / scale, 8_000, "A large part of the page is in the picture")
        print("CAPTURE-METRIC over cap: 20000 pt page -> \(rep.pixelsWide)x\(rep.pixelsHigh) px (scale \(scale)), note: \(note)")

        let topPixel = try rgb(rep, x: Int(100 * scale), y: Int(50 * scale))
        XCTAssertTrue(try pixel(rep, x: Int(100 * scale), y: Int(50 * scale), is: 0xE02020), "Top block: \(topPixel)")
        XCTAssertTrue(try pixel(rep, x: Int(100 * scale), y: Int(1050 * scale), is: 0x20A020), "Block 1,000 pt down")
    }

    /// The notice label is not cut: it wraps (no ellipsis), its frame holds the whole wrapped text, it sits inside the
    /// card, and the buttons are below it.
    @MainActor
    private func assertCaptureNoticeShowsWhole(in browser: BrowserWindowController, _ name: String) throws {
        let card = try XCTUnwrap(browser.capture.card)
        card.layoutSubtreeIfNeeded()
        let label = try XCTUnwrap(card.subviews.first { $0.identifier?.rawValue == "aere.captureNotice" } as? NSTextField)
        XCTAssertNotEqual(label.lineBreakMode, NSLineBreakMode.byTruncatingMiddle, name)
        XCTAssertNotEqual(label.lineBreakMode, NSLineBreakMode.byTruncatingTail, name)
        XCTAssertEqual(label.maximumNumberOfLines, 0, name)
        let needed = try XCTUnwrap(label.cell).cellSize(forBounds: NSRect(x: 0, y: 0, width: label.frame.width,
                                                                          height: .greatestFiniteMagnitude))
        XCTAssertLessThanOrEqual(ceil(needed.height), ceil(label.frame.height) + 0.5,
                                 "\(name): the wrapped notice fits its frame (\(needed) in \(label.frame))")
        XCTAssertGreaterThan(label.frame.height, 20, "\(name): this long notice takes more than one line")
        XCTAssertTrue(card.bounds.contains(label.frame), "\(name): the notice is inside the card")
        for button in [card.copyButton, card.saveButton, card.closeButton].compactMap({ $0 as NSView? }) {
            let frame = card.convert(button.bounds, from: button), id = button.identifier?.rawValue ?? ""
            XCTAssertFalse(frame.intersects(label.frame), "\(name): the notice never overlaps \(id)")
            XCTAssertTrue(card.bounds.contains(frame), "\(name): \(id) is still inside the card")
        }
    }

}

@testable import Aere_Browser
import AppKit
import CoreGraphics
import Foundation
import WebKit
import XCTest

/// (Capture snapping) The picker outlines the part of the page under the pointer and a click captures it, fitted to
/// its edges: nested parts with ↑ / ↓, SVG shapes, inline text, a part pinned to the screen, a click with no hover
/// first, a click on bare page, a part taller than the screen on a scrolled page (drawn whole), page zoom, and
/// scrolling under the veil.
@MainActor
extension CaptureE2ETests {

    /// The part fixture: an article (with a paragraph holding inline text and an SVG) at (40, 40) 440 × 220, a tall
    /// bordered block at (40, 400) 300 × 2000 (red top half, blue bottom half), a fixed green box at the lower right,
    /// a hidden box, and bare page elsewhere.
    func registerSnapFixtures() {
        fixtureServer.registerRoute("/capture/parts") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Capture Parts</title>
            <style>html, body { margin: 0; padding: 0; background: #ffffff; font: 16px sans-serif }</style></head>
            <body style="height: 3000px">
              <article id="post" style="position:absolute; left:40px; top:40px; width:400px; padding:20px; background:#f0f0ff">
                <p id="para" style="margin:0; height:60px">Some words <span id="inline">inline words</span> more words</p>
                <svg id="pic" width="160" height="100" style="display:block; margin-top:20px"><rect id="shape" width="160" height="100" fill="#20a020"/></svg>
              </article>
              <div id="tall" style="position:absolute; left:40px; top:400px; width:296px; height:1996px; border:2px solid #000000">
                <div id="tallTop" style="height:998px; background:#e02020"></div><div style="height:998px; background:#2040e0"></div>
              </div>
              <div id="hidden" style="position:absolute; left:500px; top:40px; width:200px; height:100px; background:#e02020; visibility:hidden"></div>
              <div id="pinned" style="position:fixed; right:30px; bottom:30px; width:120px; height:60px; background:#20a020"></div>
            </body></html>
            """)
        }
    }

    /// A point on the page (web view points) in the overlay's coordinates.
    func overlayPoint(_ x: CGFloat, _ y: CGFloat, overlay: CaptureOverlayView, webView: WKWebView) -> NSPoint {
        overlay.convert(windowPoint(x, y, in: webView), from: nil)
    }

    /// Hovers at (x, y) web view points and waits until the page's answer to that hover is in and the outlined part is `label`.
    @discardableResult
    func hoverPart(_ x: CGFloat, _ y: CGFloat, expecting label: String?, overlay: CaptureOverlayView, webView: WKWebView) async -> Bool {
        let queries = overlay.snapQueryCount
        overlay.hover(at: overlayPoint(x, y, overlay: overlay, webView: webView))
        return await waitUntil(timeout: 5) {
            overlay.snapQueryCount > queries && !overlay.hasPendingSnapQuery && overlay.snapped?.label == label
        }
    }

    /// The element's box in web view points (CSS px × page zoom).
    func elementBox(_ id: String, in webView: WKWebView) async throws -> CGRect {
        let value = try await evaluateJavaScript("""
            (() => { const r = document.getElementById('\(id)').getBoundingClientRect(); return [r.left, r.top, r.width, r.height]; })()
            """, in: webView)
        let numbers = try XCTUnwrap(value as? [NSNumber]).map { CGFloat($0.doubleValue * webView.pageZoom) }
        return CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
    }

    func assertBox(_ rect: CGRect?, _ expected: CGRect, accuracy: CGFloat = 1.5, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let rect else { return XCTFail("\(message): nothing outlined", file: file, line: line) }
        XCTAssertEqual(rect.minX, expected.minX, accuracy: accuracy, "\(message) x", file: file, line: line)
        XCTAssertEqual(rect.minY, expected.minY, accuracy: accuracy, "\(message) y", file: file, line: line)
        XCTAssertEqual(rect.width, expected.width, accuracy: accuracy, "\(message) width", file: file, line: line)
        XCTAssertEqual(rect.height, expected.height, accuracy: accuracy, "\(message) height", file: file, line: line)
    }

    /// Hovering outlines the innermost part (inline text counts as its paragraph, an SVG's shape as the SVG, hidden
    /// boxes never); ↑ / ↓ walk out and back in, moving inside a grown part keeps it; Return captures it fitted to
    /// its edges; a click with no hover first captures what is under it; a click on bare page keeps picking.
    func partHoverOutlinesNestedPartsAndAClickCapturesThemFittedToTheirEdges() async throws {
        let window = start()
        let browser = try browser
        let (_, webView) = try await openCapturePage("/capture/parts")
        let up = await openPicker(in: browser, window: window)
        XCTAssertTrue(up, "The picker opens (outcome \(String(describing: browser.capture.lastOutcome)), url \(String(describing: webView.url)), picks \(browser.capture.pickCount), first responder \(String(describing: window.firstResponder)))")
        let overlay = try XCTUnwrap(browser.capture.overlay)
        let selection = try XCTUnwrap(driver.findView(identifier: "aere.captureSelection", in: window))
        XCTAssertNil(overlay.snapped, "Nothing is outlined before the pointer moves")

        // Inline text: its paragraph.
        let inline = try await elementBox("inline", in: webView)
        var found = await hoverPart(inline.midX, inline.midY, expecting: "p", overlay: overlay, webView: webView)
        XCTAssertTrue(found, "Inline words outline their paragraph, not the span (got \(String(describing: overlay.snapped?.label)))")
        assertBox(overlay.snapped?.frame, CGRect(x: 60, y: 60, width: 400, height: 60), "The paragraph")
        XCTAssertEqual(selection.accessibilityValue() as? String, "60,60,400,60", "The outline reports the part")
        XCTAssertFalse(selection.isHidden)
        window.layoutIfNeeded()
        saveSnapshot(window: window, "capture-snap-paragraph-light")

        // ↑: the article around it; ↓: back to the paragraph; ↑ at the top stays.
        driver.pressKey("\u{F700}", keyCode: 126, in: window)
        XCTAssertEqual(overlay.snapped?.label, "article")
        assertBox(overlay.snapped?.frame, CGRect(x: 40, y: 40, width: 440, height: 220), "The article")
        driver.pressKey("\u{F701}", keyCode: 125, in: window)
        XCTAssertEqual(overlay.snapped?.label, "p")
        XCTAssertFalse(overlay.changeLevel(by: -1), "↓ at the innermost part stays")
        driver.pressKey("\u{F700}", keyCode: 126, in: window)
        XCTAssertEqual(overlay.snapped?.label, "article")
        // Past the article (the body is the page itself): the page as shown, then the whole window.
        XCTAssertTrue(overlay.changeLevel(by: 1))
        XCTAssertEqual(overlay.snapped?.label, "page")
        XCTAssertEqual(overlay.snapped?.isWindow, true)
        assertBox(overlay.snapped?.frame, CGRect(origin: .zero, size: webView.bounds.size), "The page as shown")
        var steps = 1
        while overlay.changeLevel(by: 1) { steps += 1 }
        XCTAssertEqual(overlay.snapped?.label, "window", "↑ ends at the whole window")
        XCTAssertEqual(overlay.snapped?.isWindow, true)
        XCTAssertEqual(overlay.snapped?.frame.size, browser.rootView.bounds.size, "The whole window")
        for _ in 0..<steps { overlay.changeLevel(by: -1) }
        XCTAssertEqual(overlay.snapped?.label, "article")

        // Moving inside the article keeps the article outlined.
        let queries = overlay.snapQueryCount
        overlay.hover(at: overlayPoint(400, 100, overlay: overlay, webView: webView))
        _ = await waitUntil(timeout: 5) { overlay.snapQueryCount > queries && !overlay.isResolvingClick }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(overlay.snapped?.label, "article", "Still the article while the pointer stays in it")

        // An SVG's shape: the SVG (from bare page first: the grown article would otherwise stay outlined).
        _ = await hoverPart(700, 300, expecting: nil, overlay: overlay, webView: webView)
        found = await hoverPart(100, 180, expecting: "svg", overlay: overlay, webView: webView)
        XCTAssertTrue(found, "The SVG (got \(String(describing: overlay.snapped?.label)))")
        assertBox(overlay.snapped?.frame, CGRect(x: 60, y: 140, width: 160, height: 100), "The SVG")

        // A hidden box is never a part, and bare page has none.
        found = await hoverPart(600, 90, expecting: nil, overlay: overlay, webView: webView)
        XCTAssertTrue(found, "Nothing over the hidden box (got \(String(describing: overlay.snapped?.label)))")
        XCTAssertTrue(selection.isHidden)
        XCTAssertEqual(selection.accessibilityValue() as? String ?? "", "")

        // Return captures the outlined article, fitted to its edges.
        _ = await hoverPart(400, 100, expecting: "p", overlay: overlay, webView: webView)
        driver.pressKey("\u{F700}", keyCode: 126, in: window)
        XCTAssertEqual(overlay.snapped?.label, "article")
        var finished = browser.capture.finishedCount
        driver.pressKey("\r", keyCode: 36, in: window)
        var outcome = await waitForCaptureOutcome(after: finished, in: browser)
        guard case .captured(let width, let height, .region)? = outcome else { return XCTFail("Return: \(String(describing: outcome))") }
        let scale = window.backingScaleFactor
        XCTAssertEqual(Double(width), 440 * scale, accuracy: 2, "The article's width")
        XCTAssertEqual(Double(height), 220 * scale, accuracy: 2, "The article's height")
        var rep = try bitmap(of: try XCTUnwrap(browser.capture.picture).rendered.png)
        XCTAssertTrue(try pixel(rep, x: Int(5 * scale), y: Int(5 * scale), is: 0xF0F0FF, tolerance: 8), "The article's own background at its corner")
        XCTAssertTrue(try pixel(rep, x: Int(60 * scale), y: Int(150 * scale), is: 0x20A020), "The SVG inside it")
        XCTAssertNil(browser.capture.overlay, "The picker is gone")
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        _ = await waitUntil(timeout: 5) { browser.capture.card == nil }

        // A click with no hover first: the part under it (the SVG), asked of the page at the click.
        _ = await openPicker(in: browser, window: window)
        XCTAssertNil(browser.capture.overlay?.snapped)
        finished = browser.capture.finishedCount
        driver.clickInWindow(at: windowPoint(100, 180, in: webView), in: window)
        outcome = await waitForCaptureOutcome(after: finished, in: browser)
        guard case .captured(let svgWidth, let svgHeight, _)? = outcome else { return XCTFail("Click: \(String(describing: outcome))") }
        XCTAssertEqual(Double(svgWidth), 160 * scale, accuracy: 2)
        XCTAssertEqual(Double(svgHeight), 100 * scale, accuracy: 2)
        rep = try bitmap(of: try XCTUnwrap(browser.capture.picture).rendered.png)
        for (x, y) in [(2, 2), (rep.pixelsWide - 3, 2), (2, rep.pixelsHigh - 3), (rep.pixelsWide - 3, rep.pixelsHigh - 3)] {
            XCTAssertTrue(try pixel(rep, x: x, y: y, is: 0x20A020), "Green to every corner (\(x), \(y)): fitted to the SVG")
        }
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        _ = await waitUntil(timeout: 5) { browser.capture.card == nil }

        // A part pinned to the screen (position: fixed).
        let pinned = try await elementBox("pinned", in: webView)
        _ = await openPicker(in: browser, window: window)
        let pinnedOverlay = try XCTUnwrap(browser.capture.overlay)
        found = await hoverPart(pinned.midX, pinned.midY, expecting: "div", overlay: pinnedOverlay, webView: webView)
        XCTAssertTrue(found)
        XCTAssertEqual(pinnedOverlay.snapped?.isPinned, true)
        finished = browser.capture.finishedCount
        driver.clickInWindow(at: windowPoint(pinned.midX, pinned.midY, in: webView), in: window)
        outcome = await waitForCaptureOutcome(after: finished, in: browser)
        guard case .captured(let pw, let ph, _)? = outcome else { return XCTFail("Pinned: \(String(describing: outcome))") }
        XCTAssertEqual(Double(pw), 120 * scale, accuracy: 2)
        XCTAssertEqual(Double(ph), 60 * scale, accuracy: 2)
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        _ = await waitUntil(timeout: 5) { browser.capture.card == nil }

        // A click on bare page keeps picking.
        _ = await openPicker(in: browser, window: window)
        let bareOverlay = try XCTUnwrap(browser.capture.overlay)
        finished = browser.capture.finishedCount
        driver.clickInWindow(at: windowPoint(700, 300, in: webView), in: window)
        _ = await waitUntil(timeout: 5) { bareOverlay.snapQueryCount > 0 && !bareOverlay.isResolvingClick }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertTrue(browser.capture.overlay === bareOverlay, "Still picking")
        XCTAssertEqual(browser.capture.finishedCount, finished)
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
    }

    /// A part taller than the screen, on a scrolled page, is drawn whole (top and bottom, from the page's PDF) at its
    /// place in the page; the outline's size is the whole part's; page zoom scales the parts; scrolling over the veil
    /// scrolls the page and the outline follows.
    func partATallPartOnAScrolledOrZoomedPageIsCapturedWhole() async throws {
        let window = start()
        let browser = try browser
        let (_, webView) = try await openCapturePage("/capture/parts")
        try await evaluateJavaScript("window.scrollTo(0, 300); window.scrollY", in: webView)
        _ = await waitUntilAsync(timeout: 5) { ((try? await self.evaluateJavaScript("window.scrollY", in: webView)) as? NSNumber)?.intValue == 300 }
        XCTAssertLessThan(webView.bounds.height, 2_000 + 100, "The tall part runs past the screen")

        _ = await openPicker(in: browser, window: window)
        let overlay = try XCTUnwrap(browser.capture.overlay)
        // The tall block is at page y 400, so 100 on screen; its red half is a part of its own.
        var found = await hoverPart(150, 200, expecting: "div", overlay: overlay, webView: webView)
        XCTAssertTrue(found)
        assertBox(overlay.snapped?.frame, CGRect(x: 42, y: 102, width: 296, height: 998), "The red half")
        XCTAssertTrue(overlay.changeLevel(by: 1))
        assertBox(overlay.snapped?.frame, CGRect(x: 40, y: 100, width: 300, height: 2_000), "The whole bordered block")
        XCTAssertFalse(overlay.snapped?.isWhollyVisible ?? true)
        assertBox(overlay.snapped?.documentRect, CGRect(x: 40, y: 400, width: 300, height: 2_000), "Its place in the page")
        window.layoutIfNeeded()
        saveSnapshot(window: window, "capture-snap-tall-light")

        let finished = browser.capture.finishedCount
        driver.pressKey("\r", keyCode: 36, in: window)
        let outcome = await waitForCaptureOutcome(after: finished, in: browser, timeout: 40)
        guard case .captured(let width, let height, .region)? = outcome else { return XCTFail("Tall: \(String(describing: outcome))") }
        let scale = Double(width) / 300
        print("CAPTURE-SNAP-METRIC tall part 300x2000 pt -> \(width)x\(height) px, scale \(scale)")
        XCTAssertEqual(Double(height) / scale, 2_000, accuracy: 4, "All 2,000 pt of it")
        let rep = try bitmap(of: try XCTUnwrap(browser.capture.picture).rendered.png)
        func at(_ y: Double) -> Int { Int(y * scale) }
        XCTAssertTrue(try pixel(rep, x: at(1), y: at(500), is: 0x000000, tolerance: 40), "The border on the left edge")
        XCTAssertTrue(try pixel(rep, x: at(150), y: at(20), is: 0xE02020), "Red at its top")
        XCTAssertTrue(try pixel(rep, x: at(150), y: at(950), is: 0xE02020), "Still red at 950 pt: the part's own place in the page, not the scrolled screen's")
        XCTAssertTrue(try pixel(rep, x: at(150), y: at(1_050), is: 0x2040E0), "Blue below its middle")
        XCTAssertTrue(try pixel(rep, x: at(150), y: at(1_980), is: 0x2040E0), "Blue at its bottom")
        let scrollAfter = try await evaluateJavaScript("window.scrollY", in: webView) as? NSNumber
        XCTAssertEqual(scrollAfter?.intValue, 300, "Capturing never scrolled the page")
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        _ = await waitUntil(timeout: 5) { browser.capture.card == nil }

        // Scrolling over the veil scrolls the page; the outline follows the part.
        _ = await openPicker(in: browser, window: window)
        let scrolling = try XCTUnwrap(browser.capture.overlay)
        found = await hoverPart(150, 200, expecting: "div", overlay: scrolling, webView: webView)
        XCTAssertTrue(found)
        if let cgEvent = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -120, wheel2: 0, wheel3: 0),
           let event = NSEvent(cgEvent: cgEvent) {
            scrolling.scrollWheel(with: event)
            let moved = await waitUntilAsync(timeout: 5) {
                (((try? await self.evaluateJavaScript("window.scrollY", in: webView)) as? NSNumber)?.intValue ?? 300) > 300
            }
            XCTAssertTrue(moved, "The page scrolled under the veil")
            let followed = await waitUntil(timeout: 5) { (scrolling.snapped?.frame.minY ?? 102) < 101 }
            // (The pointer is the hover point above; the settle re-asks there.)
            XCTAssertTrue(followed, "The outline moved up with the page (\(String(describing: scrolling.snapped?.frame)))")
        }
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        _ = await waitUntil(timeout: 5) { browser.capture.overlay == nil }

        // Page zoom 150 %: parts are measured in zoomed points.
        try await evaluateJavaScript("window.scrollTo(0, 0); 0", in: webView)
        webView.pageZoom = 1.5
        let zoomedFrame = await nextFrame(in: webView)
        XCTAssertTrue(zoomedFrame, "The page rendered a frame at 150 % zoom")
        _ = await openPicker(in: browser, window: window)
        let zoomed = try XCTUnwrap(browser.capture.overlay)
        found = await hoverPart(100 * 1.5, 180 * 1.5, expecting: "svg", overlay: zoomed, webView: webView)
        XCTAssertTrue(found, "The SVG at 150 % (got \(String(describing: zoomed.snapped?.label)))")
        assertBox(zoomed.snapped?.frame, CGRect(x: 90, y: 210, width: 240, height: 150), accuracy: 2, "The SVG at 150 %")
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        webView.pageZoom = 1
    }
}

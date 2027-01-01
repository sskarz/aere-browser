@testable import Aere_Browser
import AppKit
import CoreGraphics
import Foundation
import WebKit
import XCTest

/// (Capture snapping, forgiving + whole window) The pointer needn't be pixel-perfect: a meaningful part within
/// `CaptureSnapRules.tolerance` is found, an outline holds steady near its edges (`CaptureOverlayView.stickiness`), and
/// the picker reaches the window's own parts (the sidebar, the page as shown, the whole window).
@MainActor
extension CaptureE2ETests {

    /// A card at (40, 40) 348 × 248 (24 pt padding, lavender) holding a green SVG at (64, 64) 252 × 120 and a caption
    /// paragraph at (64, 200) 300 × 40; two buttons at (40, 400) and (160, 400), 100 × 40 each (a 20 pt gap); bare page
    /// elsewhere.
    func registerNearFixtures() {
        fixtureServer.registerRoute("/capture/near") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Capture Near</title>
            <style>html, body { margin: 0; padding: 0; background: #ffffff; font: 16px sans-serif }
            button { margin: 0; padding: 0; border: 1px solid #000; background: #ffe080 }</style></head>
            <body style="height: 1200px">
              <div id="card" style="position:absolute; left:40px; top:40px; width:300px; padding:24px; background:#f0f0ff">
                <svg id="photo" width="252" height="120" style="display:block"><rect width="252" height="120" fill="#20a020"/></svg>
                <p id="caption" style="margin:16px 0 0; height:40px">A caption under the picture</p>
              </div>
              <button id="a" style="position:absolute; left:40px; top:400px; width:100px; height:40px">A</button>
              <button id="b" style="position:absolute; left:160px; top:400px; width:100px; height:40px">B</button>
            </body></html>
            """)
        }
    }

    /// Hovers at (x, y) web view points and waits for the page's answer (whatever it outlines).
    func hoverAndSettle(_ x: CGFloat, _ y: CGFloat, overlay: CaptureOverlayView, webView: WKWebView) async {
        let queries = overlay.snapQueryCount
        overlay.hover(at: overlayPoint(x, y, overlay: overlay, webView: webView))
        let answered = await waitUntil(timeout: 5) { overlay.snapQueryCount > queries && !overlay.hasPendingSnapQuery }
        XCTAssertTrue(answered, "The page answered the hover at \(x), \(y) (got \(String(describing: overlay.snapped?.label)))")
    }

    func partAPartNearThePointerIsFoundAndHoldsSteady() async throws {
        let window = start()
        let browser = try browser
        let (_, webView) = try await openCapturePage("/capture/near")
        let up = await openPicker(in: browser, window: window)
        XCTAssertTrue(up, "The picker opens (outcome \(String(describing: browser.capture.lastOutcome)), cancelReason \(String(describing: browser.capture.lastCancelReason)), url \(String(describing: webView.url)), picks \(browser.capture.pickCount), first responder \(String(describing: window.firstResponder)))")
        let overlay = try XCTUnwrap(browser.capture.overlay)
        let card = try await elementBox("card", in: webView)
        let photo = try await elementBox("photo", in: webView)

        // In the card's padding, 8 pt left of the picture: the picture, not the card.
        var found = await hoverPart(photo.minX - 8, photo.midY, expecting: "svg", overlay: overlay, webView: webView)
        XCTAssertTrue(found, "A pointer just beside the picture finds it (got \(String(describing: overlay.snapped?.label)))")
        assertBox(overlay.snapped?.frame, photo, "The picture")
        XCTAssertTrue(overlay.changeLevel(by: 1), "↑ reaches the card around it")
        assertBox(overlay.snapped?.frame, card, "The card")

        // Far from anything inside it, the card itself.
        _ = await hoverPart(650, 320, expecting: nil, overlay: overlay, webView: webView)
        found = await hoverPart(card.maxX - 6, card.minY + 12, expecting: "div", overlay: overlay, webView: webView)
        XCTAssertTrue(found, "The card's own corner (got \(String(describing: overlay.snapped?.label)))")
        assertBox(overlay.snapped?.frame, card, "The card")

        // On bare page, 6 pt left of the card: the card. 40 pt away: nothing.
        _ = await hoverPart(650, 320, expecting: nil, overlay: overlay, webView: webView)
        found = await hoverPart(card.minX - 6, card.minY + 40, expecting: "div", overlay: overlay, webView: webView)
        XCTAssertTrue(found, "Just beside the card on bare page (got \(String(describing: overlay.snapped?.label)))")
        assertBox(overlay.snapped?.frame, card, "The card")
        found = await hoverPart(card.maxX + 40, card.minY + 40, expecting: nil, overlay: overlay, webView: webView)
        XCTAssertTrue(found, "Far from everything: nothing (got \(String(describing: overlay.snapped?.label)))")
        window.layoutIfNeeded()

        // Two buttons 20 pt apart: in the gap the outline stays on the one it was on.
        let a = try await elementBox("a", in: webView), b = try await elementBox("b", in: webView)
        found = await hoverPart(a.midX, a.midY, expecting: "button", overlay: overlay, webView: webView)
        XCTAssertTrue(found)
        assertBox(overlay.snapped?.frame, a, "Button A")
        await hoverAndSettle(a.maxX + 11, a.midY, overlay: overlay, webView: webView)
        assertBox(overlay.snapped?.frame, a, "11 pt past A (9 from B): still A")
        await hoverAndSettle(b.midX, b.midY, overlay: overlay, webView: webView)
        assertBox(overlay.snapped?.frame, b, "Right on button B: B at once")
        await hoverAndSettle(b.minX - 11, b.midY, overlay: overlay, webView: webView)
        assertBox(overlay.snapped?.frame, b, "11 pt before B (9 from A): still B")
        await hoverAndSettle(a.maxX + 4, a.midY, overlay: overlay, webView: webView)
        assertBox(overlay.snapped?.frame, a, "4 pt past A: A")

        // A click just beside the picture captures the picture.
        _ = await hoverPart(650, 320, expecting: nil, overlay: overlay, webView: webView)
        let finished = browser.capture.finishedCount
        driver.clickInWindow(at: windowPoint(photo.maxX + 6, photo.midY, in: webView), in: window)
        let outcome = await waitForCaptureOutcome(after: finished, in: browser)
        guard case .captured(let width, let height, .region)? = outcome else { return XCTFail("Click: \(String(describing: outcome))") }
        let scale = window.backingScaleFactor
        XCTAssertEqual(Double(width), photo.width * scale, accuracy: 2, "The picture's width")
        XCTAssertEqual(Double(height), photo.height * scale, accuracy: 2, "The picture's height")
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        _ = await waitUntil(timeout: 5) { browser.capture.card == nil }
    }

    func partTheWindowsOwnPartsAreOutlinedAndCaptured() async throws {
        let window = start()
        let browser = try browser
        let (_, webView) = try await openCapturePage("/capture/near")
        let root = browser.rootView
        var up = await openPicker(in: browser, window: window)
        XCTAssertTrue(up, "The picker opens")
        var overlay = try XCTUnwrap(browser.capture.overlay)
        let page = webView.convert(webView.bounds, to: root)

        // The sidebar (when it shows): its own parts, outlined at once.
        let sidebar = root.sidebar
        if !sidebar.isHiddenOrHasHiddenAncestor, sidebar.frame.width > 40 {
            let point = NSPoint(x: sidebar.frame.midX, y: sidebar.frame.midY)
            overlay.hover(at: overlay.convert(point, from: root))
            let part = try XCTUnwrap(overlay.snapped, "Something of the sidebar is outlined")
            XCTAssertTrue(part.isWindow)
            XCTAssertNotEqual(part.label, "window", "A part of the sidebar, not the whole window")
            let inView = part.frame.offsetBy(dx: page.minX, dy: page.minY)
            XCTAssertTrue(inView.contains(point), "The part is under the pointer: \(inView) \(part.label)")
            window.layoutIfNeeded()
            saveSnapshot(window: window, "capture-snap-sidebar-light")
        }

        // A tab row holds steady just past its edge (the gap to the next row, where only its section or the sidebar is
        // under the pointer): the outline doesn't swing out to the section and back at every gap.
        if let tab = browser.selectedTab,
           let row = driver.findView(identifier: "aere.tabRow.\(tab.id.uuidString)", in: window), !row.isHiddenOrHasHiddenAncestor {
            let rowRect = row.convert(row.bounds, to: root)
            overlay.hover(at: overlay.convert(NSPoint(x: rowRect.midX, y: rowRect.midY), from: root))
            let held = try XCTUnwrap(overlay.snapped, "The tab row is outlined")
            XCTAssertEqual(held.label, "tabRow")
            // Past each edge, the first point where only something around the row (its section, the sidebar) is under the
            // pointer: the gap. The row stays outlined there.
            let rowInOverlay = overlay.convert(rowRect, from: root)
            for direction: CGFloat in [-1, 1] {
                overlay.hover(at: overlay.convert(NSPoint(x: rowRect.midX, y: rowRect.midY), from: root))
                var gap: NSPoint?
                for step in 1...Int(CaptureOverlayView.stickiness) - 1 {
                    let y = direction < 0 ? rowRect.minY - CGFloat(step) : rowRect.maxY + CGFloat(step)
                    let point = overlay.convert(NSPoint(x: rowRect.midX, y: y), from: root)
                    guard let first = overlay.findWindowParts?(point).first else { break }
                    if CaptureOverlayView.sameBox(first.rect, rowInOverlay) { continue }
                    if first.rect.insetBy(dx: -1, dy: -1).contains(rowInOverlay) { gap = point }
                    break
                }
                guard let gap else { continue }
                overlay.hover(at: gap)
                let now = try XCTUnwrap(overlay.snapped, "Something stays outlined in the gap past the row")
                XCTAssertTrue(CaptureOverlayView.sameBox(now.frame, held.frame), "In the gap past the row: the row holds, not \(now.label)")
            }
        }
        partWindowPartsHoldOnlyInTheirGaps()

        // From a part of the page, ↑ up to the whole window; Return captures it, pages and all.
        let card = try await elementBox("card", in: webView)
        let found = await hoverPart(card.maxX - 6, card.minY + 12, expecting: "div", overlay: overlay, webView: webView)
        XCTAssertTrue(found)
        while overlay.changeLevel(by: 1) {}
        XCTAssertEqual(overlay.snapped?.label, "window")
        window.layoutIfNeeded()
        saveSnapshot(window: window, "capture-snap-window-light")
        var finished = browser.capture.finishedCount
        driver.pressKey("\r", keyCode: 36, in: window)
        var outcome = await waitForCaptureOutcome(after: finished, in: browser)
        guard case .captured(let width, let height, .region)? = outcome else { return XCTFail("Window: \(String(describing: outcome))") }
        let scale = window.backingScaleFactor
        XCTAssertEqual(Double(width), root.bounds.width * scale, accuracy: 2, "The window's width")
        XCTAssertEqual(Double(height), root.bounds.height * scale, accuracy: 2, "The window's height")
        var rep = try bitmap(of: try XCTUnwrap(browser.capture.picture).rendered.png)
        let photo = try await elementBox("photo", in: webView)
        XCTAssertTrue(try pixel(rep, x: Int((page.minX + photo.midX) * scale), y: Int((page.minY + photo.midY) * scale), is: 0x20A020),
                      "The page is in the window's picture (green picture)")
        XCTAssertTrue(try pixel(rep, x: Int((page.minX + card.maxX - 6) * scale), y: Int((page.minY + card.minY + 12) * scale), is: 0xF0F0FF, tolerance: 8),
                      "No veil or outline in the picture (the card's own colour)")
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        _ = await waitUntil(timeout: 5) { browser.capture.card == nil }

        // A drag from left of the page into it: the window as it is there.
        up = await openPicker(in: browser, window: window)
        XCTAssertTrue(up)
        overlay = try XCTUnwrap(browser.capture.overlay)
        _ = overlay
        finished = browser.capture.finishedCount
        let from = windowPoint(-30, photo.minY, in: webView), to = windowPoint(photo.midX, photo.maxY, in: webView)
        driver.dragPath(from: from, to: to, steps: 6, in: window)
        outcome = await waitForCaptureOutcome(after: finished, in: browser)
        guard case .captured(let dw, let dh, .region)? = outcome else { return XCTFail("Drag: \(String(describing: outcome))") }
        XCTAssertEqual(Double(dw), (photo.midX + 30) * scale, accuracy: 2 * scale + 1, "The dragged width, past the page")
        XCTAssertEqual(Double(dh), photo.height * scale, accuracy: 2 * scale + 1, "The dragged height")
        rep = try bitmap(of: try XCTUnwrap(browser.capture.picture).rendered.png)
        XCTAssertTrue(try pixel(rep, x: rep.pixelsWide - Int(10 * scale), y: rep.pixelsHigh / 2, is: 0x20A020), "The picture's left half at the drag's right")
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        _ = await waitUntil(timeout: 5) { browser.capture.card == nil }
    }

    /// `CaptureOverlayView.sticks` for the window's own parts: a row holds against the section or sidebar around it
    /// within `stickiness`, never against another row, a page part, or past `stickiness`; the page as shown and the
    /// whole window never hold.
    func partWindowPartsHoldOnlyInTheirGaps() {
        func part(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ label: String, window: Bool = true) -> CaptureSnap {
            let rect = CGRect(x: x, y: y, width: w, height: h)
            return CaptureSnap(frame: rect, visible: rect, scroll: .zero, isPinned: window, label: label, isWindow: window)
        }
        // Page points: the sidebar is left of the page (negative x).
        let row = part(-230, 100, 200, 30, "tabRow")
        let next = part(-230, 136, 200, 30, "tabRow")
        let section = part(-240, 80, 220, 400, "today")
        let sidebar = part(-240, 0, 240, 800, "sidebar")
        let whole = part(-240, 0, 1240, 800, "window")
        let gap = CGPoint(x: -130, y: 133)
        let sticks = CaptureOverlayView.sticks
        XCTAssertTrue(sticks(row, CaptureSnapChain(parts: [section, sidebar, whole]), 0, gap), "In the gap: the row holds")
        XCTAssertTrue(sticks(row, CaptureSnapChain(parts: [sidebar, whole]), 0, gap), "Against the sidebar too")
        XCTAssertFalse(sticks(row, CaptureSnapChain(parts: [next, section, whole]), 0, gap), "Another row under the pointer wins")
        XCTAssertFalse(sticks(row, CaptureSnapChain(parts: [section, whole]), 0, CGPoint(x: -130, y: 160)), "Past stickiness: the section")
        XCTAssertFalse(sticks(row, CaptureSnapChain(parts: [part(-40, 120, 50, 50, "div", window: false)]), 0, gap), "A page part wins")
        XCTAssertFalse(sticks(row, CaptureSnapChain(parts: [whole], startsBare: true), -1, gap), "Bare page: nothing holds")
        XCTAssertFalse(sticks(row, CaptureSnapChain(parts: [row, section]), 0, CGPoint(x: -130, y: 110)), "The same row: a new chain")
        let page = part(0, 0, 1000, 800, "page")
        XCTAssertFalse(sticks(page, CaptureSnapChain(parts: [whole]), 0, CGPoint(x: 10, y: 10)), "The page as shown never holds")
        XCTAssertFalse(sticks(whole, CaptureSnapChain(parts: [row, whole]), 0, gap), "The whole window never holds")
    }
}

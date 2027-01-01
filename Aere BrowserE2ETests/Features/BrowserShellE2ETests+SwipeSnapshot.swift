//
//  BrowserShellE2ETests+SwipeSnapshot.swift
//  Aere BrowserE2ETests
//
//  (2026-12-11, owner: "the page is just blank no matter which way i swipe", #1760) WebKit's back / forward swipe
//  showed a snapshot of the page it went to only when the snapshot's size equalled the web view's, captured on whole
//  points; the owner's dragged sidebar width (280.33984375 pt) made the card 801.66 pt wide and every swipe slid in a
//  blank page. The page card and Split View panes sit on whole points since.
//
//  (Ink Nudge, 2026-12-13) In the page card the swipe is Aere's own now (HistorySwipeController): WebKit's gesture is
//  off there, so `_beginBackSwipeForTesting` no longer applies to it. This test was updated, not retired: with the
//  owner's dragged width and in a Split View pane it checks the panes are still on whole points, WebKit's swipe is off
//  in the card, and Aere's back swipe covers the swap with a picture of the page that is leaving (never blank) and lands
//  on the previous page.
//

@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

@MainActor
extension BrowserShellE2ETests {
    /// RGBA of a picture at the given fractions of its size (top-left origin).
    private func pixels(of image: CGImage, at points: [(Double, Double)]) -> [[UInt8]] {
        let width = image.width, height = image.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let drawn: Bool = data.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return [] }
        // The bitmap's first row is the picture's top.
        return points.map { fx, fy in
            let i = (Int(Double(height - 1) * fy) * width + Int(Double(width - 1) * fx)) * 4
            return Array(data[i..<i + 4])
        }
    }

    private func isOnWholePoints(_ view: NSView) -> Bool {
        let size = view.bounds.size
        return size.width == size.width.rounded() && size.height == size.height.rounded()
    }

    /// Swipes back over `webView` (held clock): returns the cover's picture while it hides the swap.
    private func coverDuringBackSwipe(_ browser: BrowserWindowController, over webView: WKWebView, _ label: String) async throws -> CGImage? {
        let hs = browser.historySwipe
        let point = webView.convert(NSPoint(x: webView.bounds.midX, y: webView.bounds.midY), to: nil)
        var gesture = TrackpadGesture(window: try XCTUnwrap(browser.window))
        gesture.send(at: point, phase: 128)
        _ = await waitUntil(timeout: 2) { hs.hasPageAnswer }
        gesture.send(at: point, phase: 1)
        for _ in 0..<4 { gesture.send(at: point, fingers: 20, phase: 2, dt: 0.03) }
        XCTAssertTrue(hs.isTracking, "\(label): Aere's swipe has the gesture")
        let pictured = await waitUntil(timeout: 3) { hs.session?.snapshot != nil }
        XCTAssertTrue(pictured, "\(label): the leaving page was pictured")
        let answered = await waitUntil(timeout: 1) { hs.wheelVerdict == .kept }
        XCTAssertTrue(answered, "\(label): the page left the wheel to the swipe")
        for _ in 0..<(Int(webView.bounds.width * 0.3 / 40) + 2) { gesture.send(at: point, fingers: 40, phase: 2, dt: 0.03) }
        gesture.send(at: point, phase: 4)
        XCTAssertEqual(hs.lastOutcome, .committed(.back), label)
        let cover = hs.session?.overlay.cover
        XCTAssertEqual(cover?.isHidden, false, "\(label): the swap is covered")
        let image = cover?.layer?.contents.map { $0 as! CGImage }
        print("SWIPE-SNAPSHOT \(label) size=\(webView.bounds.size) picture=\(image.map { "\($0.width)x\($0.height)" } ?? "none")")
        return image
    }

    /// Page B: blue with a green top-left and a yellow bottom-right quarter (colour-managed: dominant channels only).
    private func assertPageB(_ image: CGImage?, _ label: String) {
        guard let image else { return XCTFail("\(label): no picture of the leaving page (blank)") }
        let p = pixels(of: image, at: [(0.25, 0.25), (0.75, 0.25), (0.75, 0.75)])
        guard p.count == 3 else { return XCTFail("\(label): unreadable picture") }
        XCTAssertTrue(p[0][1] > 150 && p[0][0] < 140, "\(label): top-left is the page's green, got \(p[0])")
        XCTAssertTrue(p[1][2] > 150 && p[1][0] < 100, "\(label): top-right is the page's blue, got \(p[1])")
        XCTAssertTrue(p[2][0] > 150 && p[2][1] > 150 && p[2][2] < 140, "\(label): bottom-right is the page's yellow, got \(p[2])")
    }

    func testBackSwipeCoversTheSwapWithADraggedSidebarWidthAndInSplitPanes() async throws {
        for (name, colour) in [("a", "#e00000"), ("b", "#0000e0")] {
            fixtureServer.registerRoute("/swipe/\(name)") { _ in
                .html("""
                <!doctype html><html><head><title>SW \(name)</title><style>html,body{margin:0;height:100%;background:\(colour)}
                div{position:fixed;width:50%;height:50%}</style></head><body>
                <div style='left:0;top:0;background:#00e000'></div><div style='right:0;bottom:0;background:#e0e000'></div>
                </body></html>
                """)
            }
        }
        HistorySwipeController.trackingEnabledOverride = true
        AereMotion.durationOverride = 0.4
        AereMotion.holdsClock = true
        defer {
            HistorySwipeController.trackingEnabledOverride = nil
            AereMotion.finishAll()
            AereMotion.durationOverride = nil
            AereMotion.holdsClock = false
        }
        let browser = try browser
        // The owner's stored width: a trackpad drag leaves a fraction of a point.
        browser.rootView.sidebarWidth = 280.33984375

        let tab = try await openTabAndWait(fixtureURL("/swipe/a"))
        let webView = try XCTUnwrap((tab as? WebKitTab)?.webView)
        XCTAssertTrue(isOnWholePoints(webView), "The page's web view is whole points wide, got \(webView.bounds.size)")
        XCTAssertFalse(webView.allowsBackForwardNavigationGestures, "In the card the swipe is Aere's, not WebKit's")
        let paintedA = await nextFrame(in: webView, timeout: 5)
        XCTAssertTrue(paintedA, "The page paints before it is left")
        _ = try await evaluateJavaScript("location.href = '/swipe/b'; 0", in: webView)
        let loadedB = await waitForLoad(of: tab, title: "SW b")
        XCTAssertTrue(loadedB)
        let paintedB = await nextFrame(in: webView, timeout: 5)
        XCTAssertTrue(paintedB, "Page B paints before the swipe pictures it")
        assertPageB(try await coverDuringBackSwipe(browser, over: webView, "dragged sidebar width"), "dragged sidebar width")
        let backToA = await waitForLoad(of: tab, title: "SW a")
        XCTAssertTrue(backToA, "The swipe went back")
        AereMotion.finishAll()

        // Three panes side by side: thirds of the card are fractions of a point unless the panes are snapped.
        let second = try await openTabAndWait(fixtureURL("/swipe/b"))
        let third = try await openTabAndWait(fixtureURL("/swipe/a"))
        browser.selectTab(id: tab.id)
        try chooseMenuItem("aere.menu.addToSplit", for: .item(second.id), in: browser)
        try chooseMenuItem("aere.menu.addToSplit", for: .item(third.id), in: browser)
        let window = try XCTUnwrap(browser.window)
        let split = try XCTUnwrap(driver.findView(identifier: "aere.splitContainer", in: window) as? SplitContainerView)
        XCTAssertEqual(split.panes.count, 3)
        split.layoutSubtreeIfNeeded()
        for item in [tab, second, third] {
            let view = try XCTUnwrap((item as? WebKitTab)?.webView)
            XCTAssertTrue(isOnWholePoints(view), "Split pane web view is whole points, got \(view.bounds.size)")
            XCTAssertFalse(view.allowsBackForwardNavigationGestures, "Split pane: Aere's swipe")
        }
        let thirdView = try XCTUnwrap((third as? WebKitTab)?.webView)
        let thirdPaintedA = await nextFrame(in: thirdView, timeout: 5)
        XCTAssertTrue(thirdPaintedA, "The pane paints page A before it is left")
        _ = try await evaluateJavaScript("location.href = '/swipe/b'; 0", in: thirdView)
        let thirdLoaded = await waitForLoad(of: third, title: "SW b")
        XCTAssertTrue(thirdLoaded)
        let thirdPaintedB = await nextFrame(in: thirdView, timeout: 5)
        XCTAssertTrue(thirdPaintedB, "The split pane paints page B before it is pictured")
        assertPageB(try await coverDuringBackSwipe(browser, over: thirdView, "split pane"), "split pane")
        let thirdBack = await waitForLoad(of: third, title: "SW a")
        XCTAssertTrue(thirdBack, "The split pane went back")
    }
}

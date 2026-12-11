//
//  BrowserShellE2ETests+SwipeSnapshot.swift
//  Aere BrowserE2ETests
//
//  (2026-12-11, owner: "the page is just blank no matter which way i swipe", #1760) WebKit's back / forward swipe
//  shows a snapshot of the page it goes to, but only when the snapshot's size equals the web view's size, captured
//  on whole points. The owner's dragged sidebar width (280.33984375 pt) made the page card 801.66 pt wide, so the
//  snapshot was never used and every swipe slid in a blank page. The page card and Split View panes now sit on whole
//  points. Drives WebKit's own swipe (`_beginBackSwipeForTesting`) and reads the snapshot layer's pixels.
//

@testable import Aere_Browser
import AppKit
import Foundation
import IOSurface
import WebKit
import XCTest

@MainActor
extension BrowserShellE2ETests {
    /// RGBA of the swipe snapshot at the given fractions of its size, nil when WebKit shows no snapshot picture.
    private func swipeSnapshotPixels(of webView: WKWebView, at points: [(Double, Double)]) -> [[UInt8]]? {
        func find(_ layer: CALayer) -> CALayer? {
            if layer.name == "Gesture Swipe Snapshot Layer" { return layer }
            for sub in layer.sublayers ?? [] { if let found = find(sub) { return found } }
            return nil
        }
        guard let layer = webView.layer.flatMap(find), let surface = layer.contents as? IOSurface else { return nil }
        surface.lock(options: .readOnly, seed: nil)
        defer { surface.unlock(options: .readOnly, seed: nil) }
        let base = surface.baseAddress.assumingMemoryBound(to: UInt8.self)
        return points.map { fx, fy in
            let p = base + Int(Double(surface.height) * fy) * surface.bytesPerRow + Int(Double(surface.width) * fx) * 4
            return [p[2], p[1], p[0], p[3]]   // BGRA → RGBA
        }
    }

    private func isOnWholePoints(_ view: NSView) -> Bool {
        let size = view.bounds.size
        return size.width == size.width.rounded() && size.height == size.height.rounded()
    }

    /// Swipes back and returns the snapshot's pixels at three points, then finishes the swipe.
    private func backSwipeSnapshot(_ webView: WKWebView, _ label: String) async throws -> [[UInt8]]? {
        _ = webView.perform(Selector(("_resetNavigationGestureStateForTesting")))
        let began = webView.perform(Selector(("_beginBackSwipeForTesting"))) != nil
        XCTAssertTrue(began, "\(label): WebKit began the back swipe")
        try await Task.sleep(for: .milliseconds(300))
        let pixels = swipeSnapshotPixels(of: webView, at: [(0.25, 0.25), (0.75, 0.25), (0.75, 0.75)])
        print("SWIPE-SNAPSHOT \(label) size=\(webView.bounds.size) pixels=\(pixels.map { "\($0)" } ?? "none")")
        _ = webView.perform(Selector(("_completeBackSwipeForTesting")))
        return pixels
    }

    /// Page A: red with a green top-left and a yellow bottom-right quarter (colour-managed: dominant channels only).
    private func assertPageA(_ pixels: [[UInt8]]?, _ label: String) {
        guard let pixels else { return XCTFail("\(label): the swipe showed no snapshot of the previous page (blank)") }
        XCTAssertTrue(pixels[0][1] > 150 && pixels[0][0] < 140, "\(label): top-left is the page's green, got \(pixels[0])")
        XCTAssertTrue(pixels[1][0] > 150 && pixels[1][1] < 100, "\(label): top-right is the page's red, got \(pixels[1])")
        XCTAssertTrue(pixels[2][0] > 150 && pixels[2][1] > 150 && pixels[2][2] < 140,
                      "\(label): bottom-right is the page's yellow, got \(pixels[2])")
    }

    func testBackSwipeShowsThePreviousPageWithADraggedSidebarWidthAndInSplitPanes() async throws {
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
        let browser = try browser
        // The owner's stored width: a trackpad drag leaves a fraction of a point.
        browser.rootView.sidebarWidth = 280.33984375

        let tab = try await openTabAndWait(fixtureURL("/swipe/a"))
        let webView = try XCTUnwrap((tab as? WebKitTab)?.webView)
        XCTAssertTrue(isOnWholePoints(webView), "The page's web view is whole points wide, got \(webView.bounds.size)")
        try await Task.sleep(for: .milliseconds(500))
        _ = try await evaluateJavaScript("location.href = '/swipe/b'; 0", in: webView)
        let loadedB = await waitForLoad(of: tab, title: "SW b")
        XCTAssertTrue(loadedB)
        try await Task.sleep(for: .milliseconds(500))
        let first = try await backSwipeSnapshot(webView, "dragged sidebar width")
        assertPageA(first, "dragged sidebar width")
        let backToA = await waitForLoad(of: tab, title: "SW a")
        XCTAssertTrue(backToA, "The swipe went back")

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
        }
        let thirdView = try XCTUnwrap((third as? WebKitTab)?.webView)
        try await Task.sleep(for: .milliseconds(800))   // the pane paints page A before it is left
        _ = try await evaluateJavaScript("location.href = '/swipe/b'; 0", in: thirdView)
        let thirdLoaded = await waitForLoad(of: third, title: "SW b")
        XCTAssertTrue(thirdLoaded)
        try await Task.sleep(for: .milliseconds(500))
        let inSplit = try await backSwipeSnapshot(thirdView, "split pane")
        assertPageA(inSplit, "split pane")
    }
}

@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (M14 Capture) Fixture pages with known coloured blocks, real drags over them, and pixel reads of the result.
extension AereE2ETestCase {
    /// `/capture/blocks?r=&g=&b=&t=`: a red block at (40, 60) 200 x 120, a green one at (300, 60) 200 x 120 and a blue
    /// one at (40, 260) 200 x 120 on white (`r`, `g`, `b` are hex colours without the #). `/capture/tall?h=N`: N px
    /// tall, a red block at the top (0..100), a green one at 1000..1100 and a blue one at the very bottom (N-100..N).
    func registerCaptureFixtures() {
        fixtureServer.registerRoute("/capture/blocks") { request in
            let items = URLComponents(string: "http://x/?\(request.query)")?.queryItems ?? []
            func value(_ name: String, _ fallback: String) -> String {
                let raw = items.first { $0.name == name }?.value ?? fallback
                return raw.allSatisfy(\.isHexDigit) && raw.count == 6 ? raw : fallback
            }
            let title = (items.first { $0.name == "t" }?.value ?? "Capture Blocks").replacingOccurrences(of: "+", with: " ")
            let safe = title.replacingOccurrences(of: "<", with: "&lt;")
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>\(safe)</title>
            <style>html, body { margin: 0; padding: 0; background: #ffffff; } .b { position: absolute; }</style></head>
            <body style="height: 900px">
              <div id="load-token" style="position:absolute; left: 600px; top: 500px; font: 12px sans-serif">\(UUID().uuidString)</div>
              <div class="b" id="red" style="left:40px; top:60px; width:200px; height:120px; background:#\(value("r", "e02020"))"></div>
              <div class="b" id="green" style="left:300px; top:60px; width:200px; height:120px; background:#\(value("g", "20a020"))"></div>
              <div class="b" id="blue" style="left:40px; top:260px; width:200px; height:120px; background:#\(value("b", "2040e0"))"></div>
            </body></html>
            """)
        }
        fixtureServer.registerRoute("/capture/tall") { request in
            let items = URLComponents(string: "http://x/?\(request.query)")?.queryItems ?? []
            let height = max(200, min(40_000, Int(items.first { $0.name == "h" }?.value ?? "") ?? 3_000))
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Capture Tall \(height)</title>
            <style>html, body { margin: 0; padding: 0; background: #ffffff; } .b { position: absolute; left: 0; width: 300px; height: 100px; }</style></head>
            <body style="height: \(height)px; position: relative">
              <div class="b" id="top" style="top: 0; background: #e02020"></div>
              <div class="b" id="mid" style="top: 1000px; background: #20a020"></div>
              <div class="b" id="bottom" style="top: \(height - 100)px; background: #2040e0"></div>
            </body></html>
            """)
        }
    }

    /// A point of the page (web view points, top-left origin) in window coordinates (what mouse events use).
    func windowPoint(_ x: CGFloat, _ y: CGFloat, in webView: WKWebView) -> NSPoint {
        webView.convert(NSPoint(x: x, y: y), to: nil)
    }

    /// A real drag over the page from (x0, y0) to (x1, y1) in web view points.
    func dragOverPage(from a: NSPoint, to b: NSPoint, in webView: WKWebView, window: NSWindow, steps: Int = 6) {
        driver.dragPath(from: windowPoint(a.x, a.y, in: webView), to: windowPoint(b.x, b.y, in: webView), steps: steps, in: window)
    }

    /// The picture's bitmap.
    func bitmap(of png: Data) throws -> NSBitmapImageRep {
        try XCTUnwrap(NSBitmapImageRep(data: png), "The capture is a PNG")
    }

    /// 0...255 components of the pixel at (x, y), read as sRGB.
    func rgb(_ rep: NSBitmapImageRep, x: Int, y: Int) throws -> (r: Int, g: Int, b: Int) {
        let clampedX = min(max(0, x), rep.pixelsWide - 1), clampedY = min(max(0, y), rep.pixelsHigh - 1)
        let color = try XCTUnwrap(driver.srgbColor(in: rep, x: clampedX, y: clampedY))
        return (Int((color.redComponent * 255).rounded()), Int((color.greenComponent * 255).rounded()),
                Int((color.blueComponent * 255).rounded()))
    }

    /// Whether the pixel is within `tolerance` of the hex colour (e.g. 0xE02020) on every channel.
    func pixel(_ rep: NSBitmapImageRep, x: Int, y: Int, is hex: Int, tolerance: Int = 24) throws -> Bool {
        let p = try rgb(rep, x: x, y: y)
        return abs(p.r - ((hex >> 16) & 255)) <= tolerance && abs(p.g - ((hex >> 8) & 255)) <= tolerance
            && abs(p.b - (hex & 255)) <= tolerance
    }

    /// Opens a page, waits for it to be the shown, laid-out page in the window, and returns its web view.
    func openCapturePage(_ path: String) async throws -> (tab: BrowserTabHandle, webView: WKWebView) {
        let tab = try await openTabAndWait(fixtureURL(path))
        let webView = try webView(of: tab)
        let browser = try browser
        let ready = await waitUntil(timeout: 5) {
            browser.selectedTab?.id == tab.id && webView.shownWindow != nil && webView.shownWindow === browser.window
                && !webView.isHiddenOrHasHiddenAncestor && !webView.bounds.isEmpty
        }
        XCTAssertTrue(ready, "Expected \(path) web view to be shown with non-empty bounds before capture (window: \(String(describing: webView.shownWindow)), bounds: \(webView.bounds))")
        return (tab, webView)
    }

    /// Waits until the window's capture picker is up.
    func waitForPicker(in browser: BrowserWindowController) async -> Bool {
        await waitUntil(timeout: 10) { browser.capture.overlay != nil }
    }

    /// Waits until the window's capture card is up.
    func waitForCaptureCard(in browser: BrowserWindowController, timeout: TimeInterval = 20) async -> Bool {
        await waitUntil(timeout: timeout) { browser.capture.card != nil }
    }

    /// Waits for `capture.finishedCount` to pass `count`.
    func waitForCaptureOutcome(after count: Int, in browser: BrowserWindowController, timeout: TimeInterval = 20) async -> CaptureOutcome? {
        _ = await waitUntil(timeout: timeout) { browser.capture.finishedCount > count }
        return browser.capture.finishedCount > count ? browser.capture.lastOutcome : nil
    }

    /// ⇧⌘2 through the window's key equivalents.
    @discardableResult
    func pressCaptureShortcut(in window: NSWindow) -> Bool {
        driver.sendKeyEquivalent(characters: "2", modifierFlags: [.command, .shift], in: window)
    }

    /// The files in `<storage root>/Captures/<profile>` (sorted names), after the store's writes finished.
    func captureFiles(profileID: UUID) -> [String] {
        guard let store = (try? workspace)?.captures else { return [] }
        store.drain()
        return ((try? FileManager.default.contentsOfDirectory(atPath: store.folder(profileID: profileID).path)) ?? []).sorted()
    }
}

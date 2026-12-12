@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (M10) Typing and clicking the way a person does: real key-down / key-up `NSEvent`s through the window (so the
/// field editor or the web view's text input context handles them), and real clicks on page elements.
extension TestDriver {
    /// ANSI key codes for the characters tests type (lower-case form; upper-case adds ⇧).
    static let keyCodes: [Character: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
        "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25,
        "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38,
        "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, " ": 49, "`": 50,
        ":": 41, "_": 27, "+": 24, "?": 44,
    ]

    /// Characters typed with ⇧ on an ANSI keyboard.
    private static let shifted: Set<Character> = [":", "_", "+", "?"]

    /// One key press (down + up) through `window.sendEvent`, delivered to the window's first responder.
    func pressKey(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) {
        let uptime = ProcessInfo.processInfo.systemUptime
        for (type, offset) in [(NSEvent.EventType.keyDown, 0.0), (.keyUp, 0.01)] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                                               timestamp: uptime + offset, windowNumber: window.windowNumber,
                                               context: nil, characters: characters,
                                               charactersIgnoringModifiers: characters.lowercased(),
                                               isARepeat: false, keyCode: keyCode) else { continue }
            window.sendEvent(event)
        }
    }

    /// Types `text` key by key into whatever has keyboard focus in `window`.
    func typeKeys(_ text: String, in window: NSWindow) {
        for character in text {
            let lower = Character(character.lowercased())
            let code = Self.keyCodes[lower] ?? 0
            var flags: NSEvent.ModifierFlags = []
            if character.isUppercase || Self.shifted.contains(character) { flags.insert(.shift) }
            pressKey(String(character), keyCode: code, modifiers: flags, in: window)
        }
    }

    func pressReturn(in window: NSWindow) { pressKey("\r", keyCode: 36, in: window) }
}

extension AereE2ETestCase {
    /// The centre of the first element matching `selector` that is visible (non-zero box, inside the
    /// viewport after scrolling it into view), in the web view's coordinates. Nil when there is none.
    func visibleCenter(of selector: String, in webView: WKWebView) async throws -> NSPoint? {
        let escaped = selector.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
        let result = try await evaluateJavaScript("""
            (() => {
              for (const el of document.querySelectorAll('\(escaped)')) {
                const style = getComputedStyle(el);
                if (style.visibility === 'hidden' || style.display === 'none') { continue; }
                let r = el.getBoundingClientRect();
                if (r.width < 2 || r.height < 2) { continue; }
                if (r.top < 0 || r.bottom > innerHeight) { el.scrollIntoView({ block: 'center' }); r = el.getBoundingClientRect(); }
                return [r.left + r.width / 2, r.top + r.height / 2];
              }
              return null;
            })()
            """, in: webView) as? [Double]
        guard let result, result.count == 2 else { return nil }
        // Page coordinates are CSS pixels; the view's are points (page zoom scales them).
        let zoom = webView.pageZoom
        return NSPoint(x: result[0] * zoom, y: result[1] * zoom)
    }

    /// A real click (mouse down/up `NSEvent`s straight to the web view) on the first visible `selector`.
    @discardableResult
    func clickElement(_ selector: String, in webView: WKWebView, modifiers: NSEvent.ModifierFlags = []) async throws -> Bool {
        guard let point = try await visibleCenter(of: selector, in: webView) else { return false }
        // (#360) `clickDirectly` sends nothing to a web view that isn't in a window (another tab is shown): say so
        // instead of reporting a click that never happened.
        guard webView.window != nil else { return false }
        driver.clickDirectly(webView, at: webView.convert(point, to: nil), modifiers: modifiers)
        return true
    }

    /// The fraction of sampled pixels that differ from the image's most common colour, and how many distinct
    /// (quantised) colours were seen. A blank page is ~0 / 1.
    func inkCoverage(of image: NSImage, samples: Int = 96) -> (ratio: Double, colours: Int) {
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              bitmap.pixelsWide > 0, bitmap.pixelsHigh > 0 else { return (0, 0) }
        var counts: [Int: Int] = [:]
        var total = 0
        let stepX = max(1, bitmap.pixelsWide / samples)
        let stepY = max(1, bitmap.pixelsHigh / samples)
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: stepY) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: stepX) {
                guard let colour = driver.srgbColor(in: bitmap, x: x, y: y) else { continue }
                let key = (Int(colour.redComponent * 15.99) << 8) | (Int(colour.greenComponent * 15.99) << 4)
                    | Int(colour.blueComponent * 15.99)
                counts[key, default: 0] += 1
                total += 1
            }
        }
        guard total > 0, let dominant = counts.values.max() else { return (0, 0) }
        return (1 - Double(dominant) / Double(total), counts.count)
    }

    /// Focuses `selector` with a real click (the web view first responder first, as a person's click would make it).
    func focus(_ selector: String, in tab: BrowserTabHandle, window: NSWindow,
               file: StaticString = #filePath, line: UInt = #line) async throws {
        let web = try webView(of: tab)
        window.makeFirstResponder(web)
        let clicked = try await clickElement(selector, in: web)
        XCTAssertTrue(clicked, "Clicked \(selector)", file: file, line: line)
        let id = String(selector.dropFirst())
        let focused = await waitUntilAsync(timeout: 3) {
            ((try? await self.js("document.activeElement && document.activeElement.id", in: tab)) as? String) == id
        }
        XCTAssertTrue(focused, "\(selector) has focus", file: file, line: line)
    }
}

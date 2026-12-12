@testable import Aere_Browser
import AppKit
import CoreFoundation
import CoreGraphics
import Foundation
import QuartzCore
import SwiftUI
import WebKit
import XCTest

/// Adversarial: scenarios and helpers of OutlineCornersE2ETests, moved from AdversarialOutlineCornersE2ETests.swift.
@MainActor
extension OutlineCornersE2ETests {

    // MARK: 1. The checker never stretches

    func scenarioCheckerShadowIsTheSettledDrawingAtEveryFrameOfACollapseAndExpand() async throws {
        for collapsing in [true, false] {
            let (window, browser) = try await openWindow()
            let root = browser.rootView
            if !collapsing { root.setSidebarCollapsed(true, animated: false); root.layoutSubtreeIfNeeded() }
            _ = render(stripViews(in: root).shadow)
            toggle(window)
            var report: [String] = []
            for f: CGFloat in [0.25, 0.5, 0.75] {
                advance(root, window, to: f)
                let (shadow, _) = stripViews(in: root)
                let shown = render(shadow), want = fresh(shadow)
                let d = differing(shown, want, tolerance: 1)
                // The bottom shadow band: the last 8 device px of the picture (the shadow is 4 pt = 8 px tall).
                let row = shown.height - 3
                let from = 2 * 60, to = shown.width - 2 * 60
                let a = alternations(shown, row: row, from: from, to: to), b = alternations(want, row: row, from: from, to: to)
                report.append("f \(f): differing \(d.count) of \(d.ink) ink px, bottom-shadow alternations shown \(a) vs fresh \(b)")
                XCTAssertLessThan(Double(d.count) / Double(max(1, d.ink)), 0.01, "\(collapsing ? "collapse" : "expand") fraction \(f): the checker shadow is the settled drawing (\(report.last!))")
                XCTAssertEqual(a, b, accuracy: 2, "\(collapsing ? "collapse" : "expand") fraction \(f): the checker's period along the bottom shadow is unchanged")
            }
            print("OUTLINE-QA-METRIC checker \(collapsing ? "collapse" : "expand"): \(report.joined(separator: " | "))")
        }
    }

    func scenarioCardEdgesRedrawIsCheap() async throws {
        let (_, browser) = try await openWindow()
        let (shadow, _) = stripViews(in: browser.rootView)
        _ = render(shadow)
        let start = CFAbsoluteTimeGetCurrent()
        for _ in 0..<40 {
            shadow.redraw()
            shadow.displayIfNeeded()
            shadow.subviews.forEach { $0.displayIfNeeded() }
        }
        let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000 / 40
        print("OUTLINE-QA-METRIC card shadow+face redraw (4 strips, Debug): \(String(format: "%.2f", ms)) ms")
        XCTAssertLessThan(ms, 8, "redrawing the card's shadow every frame stays cheap")
    }

    // MARK: 2. The pop at settle

    func scenarioSettlePopOfTheOutlineIsSmall() async throws {
        let (window, browser) = try await openWindow()
        let root = browser.rootView
        _ = render(stripViews(in: root).outline)
        toggle(window)
        var lines: [String] = []
        for f: CGFloat in [0.5, 0.9, 0.99] {
            advance(root, window, to: f)
            let (_, outline) = stripViews(in: root)
            let shown = render(outline), want = fresh(outline)
            let d0 = differing(shown, want), d1 = differing(shown, want, tolerance: 1)
            lines.append("f \(f): \(d0.count) px differ exactly, \(d1.count) beyond 1 px, of \(d0.ink) ink px")
            if f >= 0.9 {
                XCTAssertLessThan(Double(d1.count) / Double(max(1, d1.ink)), 0.02, "the last frames' outline is within 1 px of the settled drawing (\(lines.last!))")
            }
        }
        print("OUTLINE-QA-METRIC settle pop: \(lines.joined(separator: " | "))")
    }

    // MARK: 3. The debounce under a slow resize

    func scenarioSlowResizeRedrawsMidWayAndEndsOnTheSettledDrawing() async throws {
        let (window, browser) = try await openWindow()
        let root = browser.rootView
        let (_, outline) = stripViews(in: root)
        _ = render(outline)
        let settledBefore = outline.settledRedraws
        for (step, width) in ([1180, 1160, 1140, 1120] as [CGFloat]).enumerated() {
            window.setContentSize(NSSize(width: width, height: 800))
            root.layoutSubtreeIfNeeded()
            let fired = await waitUntil(timeout: 0.4) { outline.settledRedraws > settledBefore + step }   // the 0.12 s debounce (EdgeStripsView) fires; the old fixed wait was 0.18 s, so keep an upper bound
            XCTAssertTrue(fired, "width \(Int(width)): the debounce redraws within 0.4 s of the last size change")
            let shown = render(outline), want = fresh(outline)
            let d = differing(shown, want, tolerance: 1)
            XCTAssertLessThan(Double(d.count) / Double(max(1, d.ink)), 0.005, "width \(Int(width)): a pause of 0.18 s shows the settled drawing")
        }
        XCTAssertEqual(outline.settledRedraws - settledBefore, 4, "each pause longer than the debounce redrew once")
        // Fast steps (0.03 s apart) never redraw until they stop.
        let mid = outline.settledRedraws
        for width in stride(from: CGFloat(1100), to: 1000, by: -20) {
            window.setContentSize(NSSize(width: width, height: 800))
            root.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertEqual(outline.settledRedraws, mid, "steps 0.03 s apart redraw nothing while they continue")
        let firedAfterStop = await waitUntil(timeout: 0.4) { outline.settledRedraws > mid }   // the 0.12 s debounce fires once they stop (old fixed wait 0.25 s)
        XCTAssertTrue(firedAfterStop, "the debounce redraws within 0.4 s once the steps stop")
        _ = render(outline)
        XCTAssertEqual(outline.settledRedraws, mid + 1, "and exactly once when they stop")
        XCTAssertFalse(outline.hasPendingRedraw)
    }

    // MARK: 4. Interruptions

    func scenarioSecondToggleMidTransitionLandsOnSettledPictures() async throws {
        let (window, browser) = try await openWindow()
        let root = browser.rootView
        _ = render(stripViews(in: root).outline)
        toggle(window)
        advance(root, window, to: 0.4)
        toggle(window)           // lands the first, starts the second
        advance(root, window, to: 0.6)
        advance(root, window, to: 1)
        _ = await waitUntil(timeout: 0.45) { self.allStrips(in: root).allSatisfy { !$0.hasPendingRedraw } }   // old fixed wait 0.25 s; the XCTAssertFalse below reports a pending one
        for strips in allStrips(in: root) {
            XCTAssertFalse(strips.hasPendingRedraw, "no redraw is left waiting")
        }
        let (shadow, outline) = stripViews(in: root)
        for s in [shadow, outline] {
            let d = differing(render(s), fresh(s), tolerance: 1)
            XCTAssertLessThan(Double(d.count) / Double(max(1, d.ink)), 0.005, "after two toggles the picture is the settled drawing")
        }
    }

    func scenarioAppearanceChangeMidTransitionRedrawsInTheNewLook() async throws {
        let (window, browser) = try await openWindow()
        let root = browser.rootView
        let (shadow, outline) = stripViews(in: root)
        _ = render(outline)
        toggle(window)
        advance(root, window, to: 0.5)
        window.appearance = NSAppearance(named: .darkAqua)
        advance(root, window, to: 0.7)
        advance(root, window, to: 1)
        for s in [shadow, outline] {
            let shown = render(s), want = fresh(s, appearance: .darkAqua)
            let d = differing(shown, want, tolerance: 1)
            XCTAssertLessThan(Double(d.count) / Double(max(1, d.ink)), 0.005, "the strips show the dark look after the change mid-move")
            // Colour, not just alpha: dark ink is light.
            var lightInk = 0, darkInk = 0
            for i in stride(from: 0, to: shown.rgba.count, by: 4) where shown.rgba[i + 3] > 200 {
                if shown.rgba[i] > 128 { lightInk += 1 } else { darkInk += 1 }
            }
            if s === outline { XCTAssertGreaterThan(lightInk, darkInk, "dark appearance: the outline ink is light") }
        }
        window.appearance = nil
    }

    func scenarioBackingScaleChangeMarksEveryStripForANewPicture() async throws {
        // The strips' own scale, not the 2x the picture comparisons ask for (see `resetHooks`).
        EdgeStripsView.pictureScaleOverride = nil
        defer { EdgeStripsView.pictureScaleOverride = 2 }
        let (_, browser) = try await openWindow()
        let root = browser.rootView
        for strips in allStrips(in: root) {
            _ = render(strips)
            let before = strips.layerPictureCount
            for strip in strips.subviews { strip.viewDidChangeBackingProperties() }
            _ = render(strips)
            XCTAssertGreaterThanOrEqual(strips.layerPictureCount, before + 4, "all four strips got a new picture after a backing change")
            for strip in strips.subviews {
                XCTAssertEqual(strip.layer?.contentsScale ?? 0, strip.window?.backingScaleFactor ?? 2, "the layer's contentsScale matches the picture's scale")
            }
        }
    }

    func scenarioTinyWindowAndBackKeepsTheSettledDrawing() async throws {
        let (window, browser) = try await openWindow()
        let root = browser.rootView
        let (shadow, outline) = stripViews(in: root)
        _ = render(outline)
        for size in [NSSize(width: 520, height: 380), NSSize(width: 1100, height: 760), NSSize(width: 700, height: 300), NSSize(width: 1200, height: 800)] {
            window.setContentSize(size)
            root.layoutSubtreeIfNeeded()
            let idle = await waitUntil(timeout: 0.45) { !outline.hasPendingRedraw && !shadow.hasPendingRedraw }   // the 0.12 s debounce (old fixed wait 0.25 s)
            XCTAssertTrue(idle, "\(Int(size.width)) x \(Int(size.height)): no redraw is left pending after the debounce")
            for s in [shadow, outline] {
                let d = differing(render(s), fresh(s), tolerance: 1)
                XCTAssertLessThan(Double(d.count) / Double(max(1, d.ink)), 0.005, "\(Int(size.width)) x \(Int(size.height)): settled drawing")
            }
        }
    }

    func scenarioMiniaturizeAndFullScreenSizeJumpsEndOnTheSettledDrawing() async throws {
        let (window, browser) = try await openWindow()
        let root = browser.rootView
        let (_, outline) = stripViews(in: root)
        _ = render(outline)
        // A big jump (full screen / zoom) as one size change, then a viewDidEndLiveResize.
        window.setContentSize(NSSize(width: 1700, height: 1000))
        root.layoutSubtreeIfNeeded()
        outline.viewDidEndLiveResize()
        XCTAssertFalse(outline.hasPendingRedraw, "the end of a live resize draws at once")
        let d = differing(render(outline), fresh(outline), tolerance: 1)
        XCTAssertLessThan(Double(d.count) / Double(max(1, d.ink)), 0.005)
    }

    func scenarioSpaceSwitchMidTransitionRepaintsTheBezelRing() async throws {
        let (window, browser) = try await openWindow()
        let root = browser.rootView
        let other = try browser.workspace.createSpace(name: "Second", theme: .red).id
        _ = render(stripViews(in: root).outline)
        toggle(window)
        advance(root, window, to: 0.5)
        let before = root.bezel.stripRedrawRequests
        browser.switchToSpace(other)
        advance(root, window, to: 1)
        XCTAssertGreaterThan(root.bezel.stripRedrawRequests, before, "#422: the ring redraws for the new Space even mid-collapse")
        let bezelStrips = allStrips(in: root).first { $0.superview === root.bezel }!
        let d = differing(render(bezelStrips), fresh(bezelStrips), tolerance: 1)
        XCTAssertLessThan(Double(d.count) / Double(max(1, d.ink)), 0.005, "the ring on screen is the one a redraw gives")
    }

    // MARK: 7. Core Animation realism

    func scenarioChangingAStripsPictureNeverStartsAnImplicitAnimation() async throws {
        let (_, browser) = try await openWindow()
        let root = browser.rootView
        for strips in allStrips(in: root) {
            // Inside an animation group that allows implicit animation (as a layout animation would),
            // a new picture, a new slice and a new frame must not leave animations on the layers.
            NSAnimationContext.beginGrouping()
            do {
                let context = NSAnimationContext.current
                context.allowsImplicitAnimation = true
                context.duration = 1
                for strip in strips.subviews { strip.needsDisplay = true; strip.viewDidChangeBackingProperties() }
                strips.frame.size.width -= 30
                strips.layoutSubtreeIfNeeded()
                strips.displayIfNeeded()
                strips.subviews.forEach { $0.displayIfNeeded() }
            }
            NSAnimationContext.endGrouping()
            for strip in strips.subviews {
                let keys = strip.layer?.animationKeys() ?? []
                XCTAssertFalse(keys.contains { ["contents", "contentsCenter", "contentsRect", "contentsGravity", "contentsScale"].contains($0) },
                               "no implicit animation of the strip's picture (keys \(keys))")
            }
            strips.frame.size.width += 30
        }
    }

    func scenarioContentsCenterAlwaysFitsAndStripsKeepThePictureSmallerThanTheLayerOrEqual() async throws {
        let (window, browser) = try await openWindow()
        let root = browser.rootView
        toggle(window)
        for f: CGFloat in [0, 0.3, 0.6, 0.9] {
            advance(root, window, to: f)
            for strips in allStrips(in: root) {
                _ = render(strips)
                for strip in strips.subviews {
                    guard let layer = strip.layer else { continue }
                    let c = layer.contentsCenter
                    XCTAssertTrue(c.minX >= 0 && c.minY >= 0 && c.maxX <= 1.0001 && c.maxY <= 1.0001, "contentsCenter inside the picture: \(c)")
                    XCTAssertGreaterThan(c.width, 0); XCTAssertGreaterThan(c.height, 0)
                    if let image = layer.contents {
                        // The two fixed corner pieces must never be larger than the layer (they'd overlap).
                        let cg = image as! CGImage
                        let pointsW = CGFloat(cg.width) / layer.contentsScale, pointsH = CGFloat(cg.height) / layer.contentsScale
                        let fixedW = (1 - c.width) * pointsW, fixedH = (1 - c.height) * pointsH
                        XCTAssertLessThanOrEqual(fixedW, layer.bounds.width + 0.5, "the fixed corner pieces fit the layer horizontally")
                        XCTAssertLessThanOrEqual(fixedH, layer.bounds.height + 0.5, "and vertically")
                    }
                }
            }
        }
    }

    // MARK: 5. Snapshots, accessibility, hit testing

    func scenarioSnapshotsDrawThroughDrawAndStripsAreInvisibleToAccessibilityAndClicks() async throws {
        let (_, browser) = try await openWindow()
        let root = browser.rootView
        let (shadow, outline) = stripViews(in: root)
        for s in [shadow, outline] {
            let rep = s.bitmapImageRepForCachingDisplay(in: s.bounds)!
            s.cacheDisplay(in: s.bounds, to: rep)
            // Counts the pixels with alpha > 0.3 straight from the bitmap bytes (a `colorAt` per pixel of a window-sized strip took seconds), stopping once 201 are found.
            let ink = opaquePixels(in: rep, atLeast: 201)
            XCTAssertGreaterThan(ink, 200, "cacheDisplay draws the strips' artwork")
            XCTAssertNil(s.hitTest(NSPoint(x: 50, y: 50)), "strips never take clicks")
            XCTAssertFalse(s.isAccessibilityElement())
            for strip in s.subviews { XCTAssertFalse(strip.isAccessibilityElement()); XCTAssertNil(strip.hitTest(NSPoint(x: 5, y: 5))) }
        }
    }

    // MARK: 6. Memory

    func scenarioStripPicturesAreSmall() async throws {
        let (_, browser) = try await openWindow()
        var total = 0
        for strips in allStrips(in: browser.rootView) {
            _ = render(strips)
            for strip in strips.subviews {
                if let image = strip.layer?.contents { let cg = image as! CGImage; total += cg.bytesPerRow * cg.height }
            }
        }
        print("OUTLINE-QA-METRIC strip pictures in one 1200 x 800 window: \(total) bytes (\(String(format: "%.2f", Double(total) / 1_048_576)) MB, 2x)")
        XCTAssertLessThan(total, 6 * 1_048_576, "the strips stay a few MB, never a window-sized bitmap (15 MB)")
    }

    // MARK: Other outlines: the pen at several heights (floating sidebar) is anchored

    func scenarioFloatingSidebarOutlineCornersDoNotMoveWithTheWindowHeight() {
        func ink(_ h: CGFloat) -> Ink {
            let w = Int((260 + 16) * 2), hh = Int((h + 16) * 2)
            var data = [UInt8](repeating: 0, count: w * hh * 4)
            data.withUnsafeMutableBytes { raw in
                guard let ctx = CGContext(data: raw.baseAddress, width: w, height: hh, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
                ctx.translateBy(x: 0, y: CGFloat(hh)); ctx.scaleBy(x: 2, y: -2); ctx.translateBy(x: 8, y: 8)
                let p = ScribblePen.roughRoundedRect(CGRect(x: 0, y: 0, width: 260, height: h), radius: SidebarView.floatingRadius,
                                                     seed: AereTheme.seed(for: "floatingSidebar"), wobble: 0.5, outline: true, anchored: true)
                ctx.addPath(p.cgPath); ctx.setStrokeColor(CGColor(gray: 0, alpha: 1)); ctx.setLineWidth(1.4); ctx.strokePath()
            }
            return Ink(width: w, height: hh, rgba: data)
        }
        let a = ink(600), b = ink(1000)
        for (name, c) in [("tl", 0), ("tr", 1), ("bl", 2), ("br", 3)] {
            let sq = 2 * 130
            let x0 = c % 2 == 0 ? 0 : a.width - sq, y0 = c < 2 ? 0 : a.height - sq
            let bx0 = c % 2 == 0 ? 0 : b.width - sq, by0 = c < 2 ? 0 : b.height - sq
            var inkA = 0, missing = 0
            for y in 0..<sq { for x in 0..<sq where a.on(x0 + x, y0 + y) {
                inkA += 1
                var hit = false
                outer: for dy in -1...1 { for dx in -1...1 where b.on(bx0 + x + dx, by0 + y + dy) { hit = true; break outer } }
                if !hit { missing += 1 }
            } }
            XCTAssertLessThan(Double(missing) / Double(max(1, inkA)), 0.03, "floating sidebar \(name) corner is the same at 600 and 1000 pt tall")
        }
    }

    /// (#643) A sidebar row's card keeps its corners when the sidebar is dragged wider.
    func scenarioSidebarRowCardCornersDoNotMoveWithTheSidebarWidth() {
        func ink(_ w: CGFloat) -> Ink {
            let pw = Int((w + 16) * 2), ph = Int((40 + 16) * 2)
            var data = [UInt8](repeating: 0, count: pw * ph * 4)
            data.withUnsafeMutableBytes { raw in
                guard let ctx = CGContext(data: raw.baseAddress, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: pw * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
                ctx.translateBy(x: 0, y: CGFloat(ph)); ctx.scaleBy(x: 2, y: -2); ctx.translateBy(x: 8, y: 8)
                ScribbleCardPainter.drawCard(ctx, rect: CGRect(x: 1, y: 1, width: w - 2, height: 38), seed: AereTheme.seed(for: "row"), dark: false,
                                             radius: 9, offset: 0, lineWidth: 1.2, wobble: 0.5, anchored: true)
            }
            return Ink(width: pw, height: ph, rgba: data)
        }
        let a = ink(200), b = ink(420)
        for c in [0, 1, 2, 3] {
            let sq = 2 * 60
            let x0 = c % 2 == 0 ? 0 : a.width - sq, y0 = c < 2 ? 0 : a.height - sq
            let bx0 = c % 2 == 0 ? 0 : b.width - sq, by0 = c < 2 ? 0 : b.height - sq
            var n = 0, missing = 0
            for y in 0..<sq { for x in 0..<sq where a.on(x0 + x, y0 + y) {
                n += 1
                var hit = false
                outer: for dy in -1...1 { for dx in -1...1 where b.on(bx0 + x + dx, by0 + y + dy) { hit = true; break outer } }
                if !hit { missing += 1 }
            } }
            XCTAssertLessThan(Double(missing) / Double(max(1, n)), 0.03, "row card corner \(c) is the same at 200 and 420 pt wide")
        }
    }

    // MARK: Helpers

    func allStrips(in root: BrowserRootView) -> [EdgeStripsView] {
        var found: [EdgeStripsView] = []
        func walk(_ v: NSView) { if let e = v as? EdgeStripsView { found.append(e) }; v.subviews.forEach(walk) }
        walk(root)
        return found
    }

    /// Number of ink / no-ink alternations along a row (a checker's period shows up as the count over a range).
    func alternations(_ a: Ink, row: Int, from: Int, to: Int) -> Int {
        var n = 0
        var last = a.on(from, row)
        for x in from..<to { let on = a.on(x, row); if on != last { n += 1; last = on } }
        return n
    }

    func toggle(_ window: NSWindow) {
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "s", modifierFlags: .command, keyCode: 1, in: window))
    }

    func advance(_ root: BrowserRootView, _ window: NSWindow, to f: CGFloat) {
        root.advanceTransition(toFraction: f)
        root.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
    }
}

extension OutlineCornersE2ETests {
    /// How many pixels of `rep` have alpha > 0.3, counting only up to `limit`.
    func opaquePixels(in rep: NSBitmapImageRep, atLeast limit: Int) -> Int {
        var n = 0
        guard let data = rep.bitmapData, rep.bitsPerSample == 8, rep.samplesPerPixel >= 4, !rep.isPlanar else {
            for y in 0..<rep.pixelsHigh { for x in 0..<rep.pixelsWide where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.3 { n += 1; if n >= limit { return n } } }
            return n
        }
        let spp = rep.samplesPerPixel
        let alphaIndex = rep.bitmapFormat.contains(.alphaFirst) ? 0 : spp - 1
        for y in 0..<rep.pixelsHigh {
            let row = data + y * rep.bytesPerRow
            for x in 0..<rep.pixelsWide where row[x * spp + alphaIndex] > 76 { n += 1; if n >= limit { return n } }
        }
        return n
    }
}

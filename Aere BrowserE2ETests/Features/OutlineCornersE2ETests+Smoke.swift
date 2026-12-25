@testable import Aere_Browser
import AppKit
import CoreFoundation
import CoreGraphics
import Foundation
import QuartzCore
import SwiftUI
import WebKit
import XCTest

/// Smoke: scenarios and helpers of OutlineCornersE2ETests, moved from OutlineCornersE2ETests.swift.
@MainActor
extension OutlineCornersE2ETests {

    func scenarioCollapsingTheSidebarKeepsEveryCornerAndOneOutline() async throws {
        try await runToggle(collapsing: true, onRight: false, sheet: "outline-collapse-left")
    }

    func scenarioExpandingTheSidebarKeepsEveryCornerAndOneOutline() async throws {
        try await runToggle(collapsing: false, onRight: false, sheet: "outline-expand-left")
    }

    func scenarioSidebarOnTheRightKeepsEveryCornerAndOneOutline() async throws {
        try await runToggle(collapsing: true, onRight: true, sheet: "outline-collapse-right")
    }

    func scenarioWindowResizeKeepsEveryCornerAndOneOutline() async throws {
        let (window, browser) = try await openWindow()
        let root = browser.rootView
        var previous: [Ink]?
        var frames: [(String, Ink)] = []
        _ = render(stripViews(in: root).outline)
        for width in stride(from: CGFloat(1200), through: 760, by: -80) {
            window.setContentSize(NSSize(width: width, height: 800 - (1200 - width) / 6))
            root.layoutSubtreeIfNeeded()
            checkFrame("window \(Int(width))", root: root, previous: &previous, frames: &frames)
        }
        writeSheet(frames, name: "outline-window-resize")
    }

    func scenarioSidebarWidthDragKeepsEveryCornerAndOneOutline() async throws {
        let (_, browser) = try await openWindow()
        let root = browser.rootView
        var previous: [Ink]?
        var frames: [(String, Ink)] = []
        _ = render(stripViews(in: root).outline)
        for width in [252, 300, 380, 440, 360, 252] as [CGFloat] {
            root.sidebarWidth = width
            root.layoutSubtreeIfNeeded()
            checkFrame("sidebar width \(Int(width))", root: root, previous: &previous, frames: &frames)
        }
        writeSheet(frames, name: "outline-sidebar-width")
    }

    func scenarioAnchoredOutlineCornersAreTheSameAtEverySize() {
        let seeds = ["page", "floatingSidebar", "a", "b", "c", "d", "e", "f", "g", "h", "i", "j"].map { AereTheme.seed(for: $0) }
        var movedWithoutAnchor = 0
        for seed in seeds {
            let small = strokeInk(width: 820, height: 640, seed: seed, anchored: true)
            for (w, h) in [(900, 640), (1100, 700), (1460, 900)] as [(CGFloat, CGFloat)] {
                let big = strokeInk(width: w, height: h, seed: seed, anchored: true)
                for (name, c) in corners {
                    XCTAssertLessThan(mismatch(small, big, square: 2 * 130, corner: c, tolerance: 1), 0.02, "seed \(seed) \(name) corner at \(Int(w)) x \(Int(h))")
                    XCTAssertLessThan(mismatch(big, small, square: 2 * 130, corner: c, tolerance: 1), 0.02, "seed \(seed) \(name) corner at \(Int(w)) x \(Int(h)) (reverse)")
                }
            }
            let a = strokeInk(width: 820, height: 640, seed: seed, anchored: false)
            let b = strokeInk(width: 1100, height: 700, seed: seed, anchored: false)
            if corners.contains(where: { mismatch(a, b, square: 260, corner: $0.1, tolerance: 1) > 0.05 || mismatch(b, a, square: 260, corner: $0.1, tolerance: 1) > 0.05 }) { movedWithoutAnchor += 1 }
        }
        // The control: without anchoring most boxes' tails / second passes / wobble land somewhere else at another size.
        XCTAssertGreaterThanOrEqual(movedWithoutAnchor, seeds.count / 4, "the old drawing moved its corners' pen strokes")
    }

    /// (#643, #827) The anchored pen's start, closing overlap and second pass are measured from a corner, so they lie inside the corner window
    /// the page outline's nine-slice keeps unstretched (`cornerExtent`, 120 pt). The same-corner ink check cannot see a start moved to a fixed
    /// distance along an edge (e.g. 200 pt): that is the same at every size too, but it lies in the part that stretches.
    func scenarioAnchoredPenStartAndClosingOverlapLieInsideTheCornerWindow() {
        let window: CGFloat = 120 // CardOutlineView.cornerExtent (private); the pen's own reach is smaller
        let seeds = (0..<24).map { AereTheme.seed(for: "pen-start-\($0)") } + ["page", "floatingSidebar"].map { AereTheme.seed(for: $0) }
        let sizes: [CGSize] = [CGSize(width: 820, height: 640), CGSize(width: 1100, height: 700), CGSize(width: 1460, height: 900),
                               CGSize(width: 520, height: 1200), CGSize(width: 900, height: 330)]
        var secondPasses = 0
        for seed in seeds {
            for size in sizes {
                let rect = CGRect(origin: .zero, size: size).insetBy(dx: 0.8, dy: 0.8)
                let cg = ScribblePen.roughRoundedRect(rect, radius: AereTheme.cornerRadius, seed: seed, wobble: 0.6, outline: true, anchored: true).cgPath
                // First and last point of every subpath (the pen loop, then an optional second pass).
                var ends: [(String, CGPoint)] = []
                var subpath = 0
                var last = CGPoint.zero
                cg.applyWithBlock { e in
                    let el = e.pointee
                    let pt = el.points[el.type == .addCurveToPoint ? 2 : (el.type == .addQuadCurveToPoint ? 1 : 0)]
                    switch el.type {
                    case .moveToPoint:
                        if subpath > 0 { ends.append(("subpath \(subpath - 1) end", last)) }
                        ends.append(("subpath \(subpath) start", pt)); subpath += 1; last = pt
                    case .addLineToPoint, .addQuadCurveToPoint, .addCurveToPoint: last = pt
                    default: break
                    }
                }
                if subpath > 0 { ends.append(("subpath \(subpath - 1) end", last)) }
                if subpath > 1 { secondPasses += 1 }
                XCTAssertGreaterThanOrEqual(ends.count, 2, "seed \(seed) at \(size): the outline has a pen loop")
                for (what, pt) in ends {
                    // Distance from the nearest corner along the box (the pen runs within ~1 pt of the edge).
                    let dx = min(pt.x - rect.minX, rect.maxX - pt.x), dy = min(pt.y - rect.minY, rect.maxY - pt.y)
                    XCTAssertLessThanOrEqual(dx + dy, window, "seed \(seed) at \(Int(size.width)) x \(Int(size.height)): \(what) (\(Int(pt.x)), \(Int(pt.y))) is \(Int(dx + dy)) pt from the nearest corner, outside the \(Int(window)) pt window the nine-slice keeps unstretched")
                }
            }
        }
        XCTAssertGreaterThan(secondPasses, 0, "the check saw at least one second pass")
    }

    // MARK: Helpers

    func stripViews(in root: BrowserRootView) -> (shadow: EdgeStripsView, outline: EdgeStripsView) {
        var found: [EdgeStripsView] = []
        func walk(_ v: NSView) { if let e = v as? EdgeStripsView { found.append(e) }; v.subviews.forEach(walk) }
        walk(root.container)
        return (found.first { $0.outset == 0 }!, found.first { $0.outset > 0 }!)
    }

    /// Ink bands (separate runs) along the perpendicular scan lines at 30 / 50 / 70 % of each edge.
    func bandCounts(_ a: Ink) -> [Int] {
        var out: [Int] = []
        for f in [0.3, 0.5, 0.7] {
            let x = Int(Double(a.width) * f), y = Int(Double(a.height) * f)
            for (fixed, horizontal, atEnd) in [(x, true, false), (x, true, true), (y, false, false), (y, false, true)] {
                var bands = 0, inRun = false
                let range = horizontal ? 0..<110 : 0..<110
                for d in range {
                    let on: Bool
                    if horizontal { on = a.on(fixed, atEnd ? a.height - 1 - d : d) } else { on = a.on(atEnd ? a.width - 1 - d : d, fixed) }
                    if on && !inRun { bands += 1 }
                    inRun = on
                }
                out.append(bands)
            }
        }
        return out
    }

    func png(_ a: Ink) -> NSImage {
        var data = a.rgba
        let image: CGImage? = data.withUnsafeMutableBytes { raw in
            CGContext(data: raw.baseAddress, width: a.width, height: a.height, bitsPerComponent: 8, bytesPerRow: a.width * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
        return NSImage(cgImage: image!, size: NSSize(width: a.width, height: a.height))
    }

    /// A before / after frame sheet: per frame the whole card (small) and its top-right and bottom-left corner at 3x.
    func writeSheet(_ frames: [(label: String, ink: Ink)], name: String) {
        let corner = 150
        let cellW = 520, cellH = 330
        let sheet = NSImage(size: NSSize(width: cellW * frames.count, height: cellH * 3))
        sheet.lockFocus()
        NSColor(calibratedRed: 0.96, green: 0.94, blue: 0.9, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: sheet.size.width, height: sheet.size.height).fill()
        for (i, frame) in frames.enumerated() {
            let img = png(frame.ink)
            let a = frame.ink
            let ox = CGFloat(i * cellW)
            let whole = NSRect(x: ox + 10, y: CGFloat(cellH * 2) + 20, width: 500, height: 290)
            img.draw(in: whole, from: .zero, operation: .sourceOver, fraction: 1)
            // top-right: y is flipped in NSImage drawing (origin bottom-left)
            let tr = NSRect(x: CGFloat(a.width - corner), y: CGFloat(a.height - corner), width: CGFloat(corner), height: CGFloat(corner))
            img.draw(in: NSRect(x: ox + 10, y: CGFloat(cellH) + 10, width: 300, height: 300), from: tr, operation: .sourceOver, fraction: 1)
            let bl = NSRect(x: 0, y: 0, width: CGFloat(corner), height: CGFloat(corner))
            img.draw(in: NSRect(x: ox + 10, y: 10, width: 300, height: 300), from: bl, operation: .sourceOver, fraction: 1)
            (frame.label as NSString).draw(at: NSPoint(x: ox + 330, y: 40), withAttributes: [.font: NSFont.systemFont(ofSize: 20), .foregroundColor: NSColor.black])
        }
        sheet.unlockFocus()
        if let tiff = sheet.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let data = rep.representation(using: .png, properties: [:]) {
            try? FileManager.default.createDirectory(at: Self.snapshotDirectory, withIntermediateDirectories: true)
            try? data.write(to: Self.snapshotDirectory.appendingPathComponent("\(name).png"))
        }
    }

    /// One frame: the picture on screen equals a fresh redraw at this size at every corner, has no hooks along the
    /// straight middles, and one outline band where the fresh redraw has one.
    func checkFrame(_ label: String, root: BrowserRootView, previous: inout [Ink]?, frames: inout [(String, Ink)],
                            file: StaticString = #filePath, line: UInt = #line) {
        let (shadow, outline) = stripViews(in: root)
        let shownOutline = render(outline)
        let shownShadow = render(shadow)
        frames.append((label, shownOutline))
        let square = 2 * Int(AereTheme.cornerRadius + 24)
        let outlineSquare = 2 * 120
        let freshOutline = fresh(outline)
        let freshShadow = fresh(shadow)
        for (name, c) in corners {
            XCTAssertLessThan(mismatch(shownOutline, freshOutline, square: outlineSquare, corner: c, tolerance: 2), 0.01, "\(label): the outline's \(name) corner is the settled drawing", file: file, line: line)
            XCTAssertLessThan(mismatch(freshOutline, shownOutline, square: outlineSquare, corner: c, tolerance: 2), 0.01, "\(label): and has nothing extra in its \(name) corner", file: file, line: line)
            XCTAssertLessThan(mismatch(shownShadow, freshShadow, square: square, corner: c, tolerance: 2), 0.01, "\(label): the shadow's \(name) corner is the settled drawing", file: file, line: line)
            XCTAssertGreaterThan(inkCount(shownOutline, square: outlineSquare, corner: c), 100, "\(label): the \(name) corner has its outline", file: file, line: line)
        }
        let runs = longestRuns(shownOutline, margin: 2 * 130)
        XCTAssertLessThanOrEqual(runs.horizontalEdges, 10, "\(label): no hook along the top / bottom middle (longest vertical ink run \(runs.horizontalEdges) px)", file: file, line: line)
        XCTAssertLessThanOrEqual(runs.verticalEdges, 10, "\(label): no hook along the left / right middle (longest horizontal ink run \(runs.verticalEdges) px)", file: file, line: line)
        let bands = bandCounts(shownOutline), freshBands = bandCounts(freshOutline)
        XCTAssertEqual(bands, freshBands, "\(label): the same number of outlines across every edge as a fresh drawing", file: file, line: line)
        XCTAssertLessThanOrEqual(bands.max() ?? 0, 2, "\(label): at most the outline and its faint second pass", file: file, line: line)
        // Corners do not move between consecutive frames (shape and size); only their place does.
        if let previous {
            for (name, c) in corners {
                XCTAssertLessThan(mismatch(shownOutline, previous[0], square: outlineSquare, corner: c, tolerance: 2), 0.01, "\(label): the \(name) corner is the one of the first frame", file: file, line: line)
            }
        }
        // A corner is the same drawing at every frame: its ink does not grow or shrink with the card's size.
        let counts = corners.map { inkCount(shownOutline, square: outlineSquare, corner: $0.1) }
        if let first = previous {
            let firstCounts = corners.map { inkCount(first[0], square: outlineSquare, corner: $0.1) }
            for (i, (name, _)) in corners.enumerated() {
                XCTAssertEqual(counts[i], firstCounts[i], accuracy: 6, "\(label): the \(name) corner's ink is the same amount as in the first frame", file: file, line: line)
            }
        }
        previous = previous ?? [shownOutline]
    }

    // MARK: Tests

    func runToggle(collapsing: Bool, onRight: Bool, sheet: String) async throws {
        let (window, browser) = try await openWindow()
        let root = browser.rootView
        if onRight { AereSettings.shared.setSidebarOnRight(true) }
        if !collapsing { root.setSidebarCollapsed(true, animated: false) }
        root.layoutSubtreeIfNeeded()
        // Start from a settled, drawn state.
        let (shadow, outline) = stripViews(in: root)
        _ = render(shadow); _ = render(outline)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "s", modifierFlags: .command, keyCode: 1, in: window))
        var previous: [Ink]?
        var frames: [(String, Ink)] = []
        for f in fractions {
            let (_, o) = stripViews(in: root)
            let picturesBefore = o.layerPictureCount
            root.advanceTransition(toFraction: f)
            root.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            if f > 0, f < 1 { XCTAssertEqual(o.layerPictureCount, picturesBefore, "fraction \(f): no new picture is made while the card moves") }
            checkFrame("fraction \(f)", root: root, previous: &previous, frames: &frames)
            if [0.25, 0.5, 0.75].contains(f) { checkCheckerShadow("\(collapsing ? "collapse" : "expand") fraction \(f)", root: root) }
        }
        XCTAssertFalse(root.container.isTransitioning)
        writeSheet(frames, name: sheet)
        // After the transition the strips are drawn at the final size: nothing pending, same as fresh.
        let after = render(outline)
        let again = fresh(outline)
        XCTAssertLessThan(mismatch(after, again, square: 240, corner: 0), 0.04)
    }

    // MARK: The pen itself: a corner is the same drawing at every size

    func strokeInk(width: CGFloat, height: CGFloat, seed: Int, anchored: Bool) -> Ink {
        let w = Int((width + 16) * 2), h = Int((height + 16) * 2)
        var data = [UInt8](repeating: 0, count: w * h * 4)
        data.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: 2, y: -2)
            ctx.translateBy(x: 8, y: 8)
            let path = ScribblePen.roughRoundedRect(CGRect(x: 0, y: 0, width: width, height: height).insetBy(dx: 0.8, dy: 0.8),
                                                    radius: AereTheme.cornerRadius, seed: seed, wobble: 0.6, outline: true, anchored: anchored)
            ctx.addPath(path.cgPath)
            ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
            ctx.setLineWidth(AereTheme.line)
            ctx.setLineCap(.round)
            ctx.strokePath()
        }
        return Ink(width: w, height: h, rgba: data)
    }
}

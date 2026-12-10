@testable import Aere_Browser
import AppKit
import CoreGraphics
import Foundation
import XCTest

/// The pixel kernels the outline tests use (`LayoutInk`: vImage, memcmp, memchr) must give exactly what the per-pixel
/// loops of the original tests gave. This reruns those original loops (copied, unoptimized) on the same pictures:
/// noisy synthetic ones and real strip pictures of the page card (rendered and freshly drawn), and compares every number.
extension OutlineCornersE2ETests {
    /// The original `Ink`: an alpha array read with `> 40`.
    struct ReferenceInk {
        var width: Int, height: Int
        var alpha: [UInt8]
        init(_ ink: LayoutInk) {
            width = ink.width; height = ink.height
            alpha = (0..<(ink.width * ink.height)).map { ink.rgba[$0 * 4 + 3] }
        }
        func on(_ x: Int, _ y: Int) -> Bool { x >= 0 && y >= 0 && x < width && y < height && alpha[y * width + x] > 40 }
    }

    static func referenceMismatch(_ a: ReferenceInk, _ b: ReferenceInk, square: Int, corner: Int, tolerance: Int) -> Double {
        let x0 = corner % 2 == 0 ? 0 : a.width - square
        let y0 = corner < 2 ? 0 : a.height - square
        let bx0 = corner % 2 == 0 ? 0 : b.width - square
        let by0 = corner < 2 ? 0 : b.height - square
        var ink = 0, missing = 0
        for y in 0..<square { for x in 0..<square where a.on(x0 + x, y0 + y) {
            ink += 1
            var hit = false
            outer: for dy in -tolerance...tolerance { for dx in -tolerance...tolerance where b.on(bx0 + x + dx, by0 + y + dy) { hit = true; break outer } }
            if !hit { missing += 1 }
        } }
        return ink == 0 ? 0 : Double(missing) / Double(ink)
    }

    static func referenceInkCount(_ a: ReferenceInk, square: Int, corner: Int) -> Int {
        let x0 = corner % 2 == 0 ? 0 : a.width - square
        let y0 = corner < 2 ? 0 : a.height - square
        var n = 0
        for y in 0..<square { for x in 0..<square where a.on(x0 + x, y0 + y) { n += 1 } }
        return n
    }

    static func referenceLongestRuns(_ a: ReferenceInk, margin: Int) -> (Int, Int) {
        var h = 0, v = 0
        for x in stride(from: margin, to: a.width - margin, by: 1) {
            var run = 0
            for y in 0..<a.height { if a.on(x, y) { run += 1; if y < 90 || y > a.height - 90 { h = max(h, run) } } else { run = 0 } }
        }
        for y in stride(from: margin, to: a.height - margin, by: 1) {
            var run = 0
            for x in 0..<a.width { if a.on(x, y) { run += 1; if x < 90 || x > a.width - 90 { v = max(v, run) } } else { run = 0 } }
        }
        return (h, v)
    }

    static func referenceDiffering(_ a: ReferenceInk, _ b: ReferenceInk, tolerance: Int) -> (Int, Int) {
        guard a.width == b.width, a.height == b.height else { return (Int.max, 1) }
        var count = 0, ink = 0
        for y in 0..<b.height { for x in 0..<b.width {
            let bo = b.on(x, y), ao = a.on(x, y)
            if bo { ink += 1 }
            if ao != bo {
                var near = false
                if tolerance > 0 {
                    outer: for dy in -tolerance...tolerance { for dx in -tolerance...tolerance where (ao ? b : a).on(x + dx, y + dy) { near = true; break outer } }
                }
                if !near { count += 1 }
            }
        } }
        return (count, ink)
    }

    /// Deterministic noisy picture: blobs and lines of ink with every alpha value around the 40 threshold.
    static func noisyInk(width: Int, height: Int, seed: UInt64, like base: LayoutInk? = nil) -> LayoutInk {
        var state = seed
        func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state >> 33 }
        var rgba = base?.rgba ?? [UInt8](repeating: 0, count: width * height * 4)
        for i in 0..<(width * height) where base == nil {
            let r = next() % 100
            rgba[i * 4 + 3] = r < 70 ? 0 : (r < 80 ? UInt8(38 + next() % 6) : UInt8(next() % 256))
        }
        if base != nil {
            for _ in 0..<(width * height / 40) {
                let i = Int(next() % UInt64(width * height))
                rgba[i * 4 + 3] = UInt8(next() % 3 == 0 ? 0 : 38 + next() % 6 + (next() % 2 == 0 ? 0 : 100))
            }
        }
        for y in stride(from: 5, to: height, by: 37) { for x in 0..<width { rgba[(y * width + x) * 4 + 3] = 200 } }
        return LayoutInk(width: width, height: height, rgba: rgba)
    }

    func compareKernels(_ a: LayoutInk, _ b: LayoutInk, square: Int, margin: Int, _ label: String) {
        let ra = ReferenceInk(a), rb = ReferenceInk(b)
        XCTAssertEqual(a.inkTotal, (0..<(a.width * a.height)).filter { ra.alpha[$0] > 40 }.count, "\(label): inkTotal")
        for c in 0..<4 {
            XCTAssertEqual(Self.referenceInkCount(ra, square: square, corner: c), LayoutInk.inkCount(a, square: square, corner: c), "\(label): inkCount corner \(c)")
            for t in [0, 1, 2] {
                XCTAssertEqual(Self.referenceMismatch(ra, rb, square: square, corner: c, tolerance: t), LayoutInk.mismatch(a, b, square: square, corner: c, tolerance: t), "\(label): mismatch corner \(c) tol \(t)")
            }
        }
        let rr = Self.referenceLongestRuns(ra, margin: margin), nr = LayoutInk.longestRuns(a, margin: margin)
        XCTAssertEqual(rr.0, nr.horizontalEdges, "\(label): longest run on horizontal edges")
        XCTAssertEqual(rr.1, nr.verticalEdges, "\(label): longest run on vertical edges")
        for t in [0, 1, 2] {
            let rd = Self.referenceDiffering(ra, rb, tolerance: t), nd = LayoutInk.differing(a, b, tolerance: t)
            XCTAssertEqual(rd.0, nd.count, "\(label): differing count tol \(t)")
            XCTAssertEqual(rd.1, nd.ink, "\(label): differing ink tol \(t)")
        }
    }

    /// Kernel check (no lesson of its own; it guards the test helpers the corner tests rely on).
    func testInkKernelsEqualThePerPixelReference() async throws {
        for (w, h) in [(701, 523), (320, 320), (97, 61)] {
            let a = Self.noisyInk(width: w, height: h, seed: UInt64(w))
            let b = Self.noisyInk(width: w, height: h, seed: UInt64(h), like: a)
            compareKernels(a, b, square: min(100, h / 2), margin: min(20, w / 4), "synthetic \(w)x\(h)")
        }
        // Real strip pictures: what the layers show vs a fresh redraw, plus a shifted copy of the fresh one.
        let (_, browser) = try await openWindow(width: 640, height: 480)
        let (shadow, outline) = stripViews(in: browser.rootView)
        for (name, strips) in [("outline", outline), ("shadow", shadow)] {
            let shown = render(strips), want = fresh(strips)
            compareKernels(shown, want, square: 2 * 120, margin: 2 * 130, "real \(name) shown vs fresh")
            compareKernels(want, Self.noisyInk(width: want.width, height: want.height, seed: 7, like: want), square: 2 * 120, margin: 2 * 130, "real \(name) fresh vs perturbed")
        }
    }
}

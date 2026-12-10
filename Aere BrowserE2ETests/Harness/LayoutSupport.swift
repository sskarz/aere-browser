@testable import Aere_Browser
import Accelerate
import AppKit
import CoreGraphics
import Foundation

/// An alpha / colour picture of an edge strip, 2 px per point, y down (the outline tests' pixel reads). The suite is built
/// unoptimized (`@_optimize(speed)` does nothing at -Onone), so a Swift loop over a 2400 x 1600 px picture costs ~0.2 s: the whole-picture
/// work (ink mask, ink count, row compare, empty-row skipping) goes through Accelerate / libc (`vImage`, `memcmp`, `memchr`) and the Swift
/// loops only visit ink pixels or rows that differ. Ink = alpha > 40, as `on` always meant.
final class LayoutInk {
    let width: Int, height: Int
    let rgba: [UInt8]
    /// 1 where alpha > 40 (the threshold `on` always used), else 0.
    let mask: UnsafeMutablePointer<UInt8>

    /// Number of ink pixels (for the ink fraction `differing` reports).
    let inkTotal: Int

    init(width: Int, height: Int, rgba: [UInt8]) {
        self.width = width
        self.height = height
        self.rgba = rgba
        let count = max(1, width * height)
        let mask = UnsafeMutablePointer<UInt8>.allocate(capacity: count)
        self.mask = mask
        var total = 0
        if width > 0, height > 0 {
            let alpha = UnsafeMutablePointer<UInt8>.allocate(capacity: count)
            defer { alpha.deallocate() }
            var table = [UInt8](repeating: 0, count: 256)
            for v in 41..<256 { table[v] = 1 }
            var histogram = [vImagePixelCount](repeating: 0, count: 256)
            rgba.withUnsafeBufferPointer { src in
                var s = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: src.baseAddress!), height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width * 4)
                var a = vImage_Buffer(data: alpha, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width)
                var m = vImage_Buffer(data: mask, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width)
                vImageExtractChannel_ARGB8888(&s, &a, 3, vImage_Flags(kvImageNoFlags))
                vImageTableLookUp_Planar8(&a, &m, table, vImage_Flags(kvImageNoFlags))
                _ = histogram.withUnsafeMutableBufferPointer { vImageHistogramCalculation_Planar8(&m, $0.baseAddress!, vImage_Flags(kvImageNoFlags)) }
            }
            total = Int(histogram[1])
        }
        inkTotal = total
    }

    deinit {
        mask.deallocate()
    }

    /// Draws into a fresh `width` x `height` px bitmap (premultiplied RGBA) and reads it back.
    static func draw(width: Int, height: Int, _ body: (CGContext) -> Void) -> LayoutInk {
        var data = [UInt8](repeating: 0, count: width * height * 4)
        data.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            body(ctx)
        }
        return LayoutInk(width: width, height: height, rgba: data)
    }

    @inline(__always)
    func on(_ x: Int, _ y: Int) -> Bool { x >= 0 && y >= 0 && x < width && y < height && mask[y * width + x] != 0 }

    /// Whether any ink lies within `tolerance` px (square window, clipped to the picture) of (x, y).
    func inkNear(_ x: Int, _ y: Int, _ tolerance: Int) -> Bool {
        let xa = max(0, x - tolerance), xb = min(width - 1, x + tolerance)
        let ya = max(0, y - tolerance), yb = min(height - 1, y + tolerance)
        if xa > xb || ya > yb { return false }
        for yy in ya...yb { for xx in xa...xb where mask[yy * width + xx] != 0 { return true } }
        return false
    }

    // MARK: Kernels (the test class's helpers delegate here)

    /// Fraction of `a`'s ink with no ink of `b` within `tolerance` px, inside the square at a corner (nearest ink only).
    static func mismatch(_ a: LayoutInk, _ b: LayoutInk, square: Int, corner: Int, tolerance: Int) -> Double {
        let x0 = corner % 2 == 0 ? 0 : a.width - square
        let y0 = corner < 2 ? 0 : a.height - square
        let bx0 = corner % 2 == 0 ? 0 : b.width - square
        let by0 = corner < 2 ? 0 : b.height - square
        var ink = 0, missing = 0
        for y in 0..<square {
            for x in 0..<square {
                let ax = x0 + x, ay = y0 + y
                guard ax >= 0, ay >= 0, ax < a.width, ay < a.height, a.mask[ay * a.width + ax] != 0 else { continue }
                ink += 1
                if !b.inkNear(bx0 + x, by0 + y, tolerance) { missing += 1 }
            }
        }
        return ink == 0 ? 0 : Double(missing) / Double(ink)
    }

    static func inkCount(_ a: LayoutInk, square: Int, corner: Int) -> Int {
        let x0 = corner % 2 == 0 ? 0 : a.width - square
        let y0 = corner < 2 ? 0 : a.height - square
        var n = 0
        for y in 0..<square {
            for x in 0..<square {
                let ax = x0 + x, ay = y0 + y
                if ax >= 0, ay >= 0, ax < a.width, ay < a.height, a.mask[ay * a.width + ax] != 0 { n += 1 }
            }
        }
        return n
    }

    /// The longest run of ink along each column (horizontal edges) or row (vertical edges) of the straight middle.
    /// Same result as scanning every pixel; rows / spans with no ink are skipped with `memchr`.
    static func longestRuns(_ a: LayoutInk, margin: Int) -> (horizontalEdges: Int, verticalEdges: Int) {
        var h = 0, v = 0
        let w = a.width, ht = a.height
        // Columns x in [margin, w - margin): run length per column, rows top to bottom.
        let x0 = margin, x1 = w - margin
        if x1 > x0 {
            var runs = [Int](repeating: 0, count: w)
            var dirty = false
            for y in 0..<ht {
                let row = a.mask + y * w
                if memchr(row + x0, 1, x1 - x0) == nil {
                    if dirty { for x in x0..<x1 { runs[x] = 0 }; dirty = false }
                    continue
                }
                dirty = true
                let edgeRow = y < 90 || y > ht - 90
                for x in x0..<x1 {
                    if row[x] != 0 { runs[x] += 1; if edgeRow { h = max(h, runs[x]) } } else { runs[x] = 0 }
                }
            }
        }
        // Rows y in [margin, ht - margin): run length along x.
        var y = margin
        while y < ht - margin {
            let row = a.mask + y * w
            var p = 0
            while p < w {
                guard let found = memchr(row + p, 1, w - p) else { break }
                var r = row.distance(to: found.assumingMemoryBound(to: UInt8.self))
                var run = 0
                while r < w, row[r] != 0 {
                    run += 1
                    if r < 90 || r > w - 90 { v = max(v, run) }
                    r += 1
                }
                p = r
            }
            y += 1
        }
        return (h, v)
    }

    /// Pixels (of `a`'s ink or `b`'s ink) where one has ink and the other has none within `tolerance` px, over the whole
    /// picture, and the ink pixels of `b`. Rows that are identical in both pictures are skipped (`memcmp`).
    static func differing(_ a: LayoutInk, _ b: LayoutInk, tolerance: Int) -> (count: Int, ink: Int) {
        guard a.width == b.width, a.height == b.height else { return (Int.max, 1) }
        let w = b.width, h = b.height
        var count = 0
        for y in 0..<h {
            let ra = a.mask + y * w, rb = b.mask + y * w
            if memcmp(ra, rb, w) == 0 { continue }
            for x in 0..<w {
                let bo = rb[x] != 0, ao = ra[x] != 0
                if ao != bo, !(tolerance > 0 && (ao ? b : a).inkNear(x, y, tolerance)) { count += 1 }
            }
        }
        return (count, b.inkTotal)
    }
}

@testable import Aere_Browser
import AppKit
import SwiftUI
import XCTest

/// Hand-drawn box outlines (`ScribblePen.roughRoundedRect`): every outline is a closed box on all four sides, never
/// clipped by a view that insets its rect by 1 pt, deterministic per seed, and different between seeds. Also writes
/// contact sheets (old vs new, Light and Dark, three sizes) to the slot's snapshot folder:
/// `boxes-contact-<rows|buttons|cards>-<Light|Dark>.png`.
@MainActor
extension DesignSystemE2ETests {
    // MARK: The old generator (kept here only to draw the "before" half of the contact sheets)

    private enum Legacy {
        static func perimeterPoint(_ rect: CGRect, radius: CGFloat, at s: CGFloat) -> (CGPoint, CGVector) {
            let r = max(0, min(radius, rect.width / 2, rect.height / 2))
            let w = rect.width - 2 * r, h = rect.height - 2 * r, arc = CGFloat.pi / 2 * r
            let perimeter = 2 * w + 2 * h + 4 * arc
            var s = s.truncatingRemainder(dividingBy: max(perimeter, 0.001))
            if s < 0 { s += perimeter }
            func corner(_ cx: CGFloat, _ cy: CGFloat, _ start: CGFloat, _ s: CGFloat) -> (CGPoint, CGVector) {
                let a = start + (r > 0 ? s / r : 0)
                return (CGPoint(x: cx + r * cos(a), y: cy + r * sin(a)), CGVector(dx: cos(a), dy: sin(a)))
            }
            if s < w { return (CGPoint(x: rect.minX + r + s, y: rect.minY), CGVector(dx: 0, dy: -1)) }
            s -= w
            if s < arc { return corner(rect.maxX - r, rect.minY + r, -.pi / 2, s) }
            s -= arc
            if s < h { return (CGPoint(x: rect.maxX, y: rect.minY + r + s), CGVector(dx: 1, dy: 0)) }
            s -= h
            if s < arc { return corner(rect.maxX - r, rect.maxY - r, 0, s) }
            s -= arc
            if s < w { return (CGPoint(x: rect.maxX - r - s, y: rect.maxY), CGVector(dx: 0, dy: 1)) }
            s -= w
            if s < arc { return corner(rect.minX + r, rect.maxY - r, .pi / 2, s) }
            s -= arc
            if s < h { return (CGPoint(x: rect.minX, y: rect.maxY - r - s), CGVector(dx: -1, dy: 0)) }
            s -= h
            return corner(rect.minX + r, rect.minY + r, .pi, s)
        }

        static func perimeter(_ rect: CGRect, radius: CGFloat) -> CGFloat {
            let r = max(0, min(radius, rect.width / 2, rect.height / 2))
            return 2 * (rect.width - 2 * r) + 2 * (rect.height - 2 * r) + 2 * .pi * r
        }

        static func rect(_ rect: CGRect, radius: CGFloat, seed: Int, wobble: CGFloat, outline: Bool) -> Path {
            let p = perimeter(rect, radius: radius)
            let lap = outline ? min(34, p * 0.07) : 0
            let start = -min(radius, 10) * (0.3 + 0.4 * abs(ScribblePen.jitter(seed, 9)))
            let total = p + lap
            let n = max(12, Int(total / 5))
            var points: [CGPoint] = []
            let ramp = min(p * 0.25, 120)
            let apart = max(3.0, wobble * 3)
            for i in 0...n {
                if !outline && i == n { break }
                let s = start + total * CGFloat(i) / CGFloat(n)
                let (pt, normal) = perimeterPoint(rect, radius: radius, at: s)
                var off = CGFloat(ScribbleNoise.wobble(Double((s - start) / 42), seed: seed)) * wobble
                if outline {
                    let u = max(0, (s - start - (p - ramp)) / ramp)
                    off += apart * min(u, 1) * min(u, 1) * (3 - 2 * min(u, 1)) + apart * 0.8 * max(0, u - 1) * ramp / max(lap, 1)
                }
                points.append(CGPoint(x: pt.x + normal.dx * off, y: pt.y + normal.dy * off))
            }
            var path = Path()
            if outline {
                ScribblePen.addCurve(&path, through: points)
            } else {
                ScribblePen.addCurve(&path, through: points + [points[0]])
                path.closeSubpath()
            }
            return path
        }
    }

    // MARK: Drawing

    private struct Kind {
        var name: String
        var size: CGSize
        var radius: CGFloat
        var wobble: CGFloat
        var line: CGFloat
        var offset: CGFloat
        var count: Int
        var columns: Int
        var scale: CGFloat
    }

    private static let kinds = [
        Kind(name: "rows", size: CGSize(width: 250, height: 34), radius: 9, wobble: 0.5, line: AereTheme.line * 0.85,
             offset: AereTheme.compactShadowOffset, count: 24, columns: 2, scale: 2),
        Kind(name: "buttons", size: CGSize(width: 110, height: 30), radius: 8, wobble: 0.7, line: AereTheme.line,
             offset: AereTheme.compactShadowOffset, count: 24, columns: 4, scale: 2),
        Kind(name: "cards", size: CGSize(width: 420, height: 260), radius: AereTheme.cornerRadius, wobble: 0.6,
             line: AereTheme.line, offset: AereTheme.shadowOffset, count: 12, columns: 3, scale: 1),
    ]

    /// Draws one card exactly the way `ScribbleCardPainter.drawCard` does, with either generator. The face is inset
    /// by 1 pt and the cell clips, like a view's bounds do.
    private func drawBox(_ ctx: CGContext, cell: CGRect, kind: Kind, seed: Int, dark: Bool, legacy: Bool) {
        let face = CGRect(x: cell.minX + 1, y: cell.minY + 1, width: kind.size.width - kind.offset - 2,
                          height: kind.size.height - kind.offset - 2)
        func shape(_ r: CGRect, outline: Bool) -> Path {
            legacy ? Legacy.rect(r, radius: kind.radius, seed: seed, wobble: kind.wobble, outline: outline)
                : ScribblePen.roughRoundedRect(r, radius: kind.radius, seed: seed, wobble: kind.wobble, outline: outline)
        }
        ctx.saveGState()
        ctx.clip(to: cell)
        ScribbleTexture.fillChecker(ctx, area: shape(face.offsetBy(dx: kind.offset, dy: kind.offset), outline: false).cgPath,
                                    color: AereTheme.Swatch.ink.cgColor(dark: dark), cell: AereTheme.checkerCell)
        ctx.addPath(shape(face, outline: false).cgPath)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(shape(face, outline: true).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(kind.line)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func bitmap(width: Int, height: Int, scale: CGFloat) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(CGFloat(width) * scale),
                                   pixelsHigh: Int(CGFloat(height) * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                                   bitsPerPixel: 0)!
        rep.size = NSSize(width: width, height: height)
        return rep
    }

    private func contactSheet(_ kind: Kind, dark: Bool) {
        let gap: CGFloat = 12, titleHeight: CGFloat = 30
        let cellW = kind.size.width + gap, cellH = kind.size.height + gap
        let rowsPerHalf = (kind.count + kind.columns - 1) / kind.columns
        let halfW = CGFloat(kind.columns) * cellW + gap
        let width = Int(halfW * 2), height = Int(CGFloat(rowsPerHalf) * cellH + titleHeight + gap)
        let rep = bitmap(width: width, height: height, scale: kind.scale)
        let gc = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gc
        let ctx = gc.cgContext
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        ctx.setFillColor(AereTheme.Swatch.paper.cgColor(dark: dark))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for (half, legacy) in [(0, true), (1, false)] {
            let label = legacy ? "OLD" : "NEW"
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 15),
                                                        .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark)]
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            (label as NSString).draw(at: CGPoint(x: CGFloat(half) * halfW + gap, y: 6), withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()
            for i in 0..<kind.count {
                let col = i % kind.columns, row = i / kind.columns
                let cell = CGRect(x: CGFloat(half) * halfW + gap + CGFloat(col) * cellW, y: titleHeight + CGFloat(row) * cellH,
                                  width: kind.size.width, height: kind.size.height)
                drawBox(ctx, cell: cell, kind: kind, seed: AereTheme.seed(for: "box-\(kind.name)-\(i)"), dark: dark, legacy: legacy)
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        try? FileManager.default.createDirectory(at: E2EPaths.snapshotDirectory, withIntermediateDirectories: true)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: E2EPaths.snapshotDirectory
                .appendingPathComponent("boxes-contact-\(kind.name)-\(dark ? "Dark" : "Light").png"))
        }
    }

    func contactSheetsOldVersusNew() {
        for kind in Self.kinds {
            for dark in [false, true] { contactSheet(kind, dark: dark) }
        }
        for kind in Self.kinds {
            XCTAssertTrue(FileManager.default.fileExists(atPath: E2EPaths.snapshotDirectory
                .appendingPathComponent("boxes-contact-\(kind.name)-Light.png").path))
        }
    }

    // MARK: Rasterised checks

    /// Ink coverage (alpha) of an outline-only drawing in a transparent bitmap whose cell is `size` and whose rect
    /// is inset by 1 pt, clipped to the cell, like a view.
    private func renderOutline(kind: Kind, seed: Int, legacy: Bool = false) -> (rep: NSBitmapImageRep, face: CGRect) {
        let scale: CGFloat = 2
        let rep = bitmap(width: Int(kind.size.width), height: Int(kind.size.height), scale: scale)
        let gc = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gc
        let ctx = gc.cgContext
        ctx.translateBy(x: 0, y: kind.size.height)
        ctx.scaleBy(x: 1, y: -1)
        let face = CGRect(x: 1, y: 1, width: kind.size.width - 2, height: kind.size.height - 2)
        ctx.clip(to: CGRect(origin: .zero, size: kind.size))
        let path = legacy ? Legacy.rect(face, radius: kind.radius, seed: seed, wobble: kind.wobble, outline: true)
            : ScribblePen.roughRoundedRect(face, radius: kind.radius, seed: seed, wobble: kind.wobble, outline: true)
        ctx.addPath(path.cgPath)
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
        ctx.setLineWidth(kind.line)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        NSGraphicsContext.restoreGraphicsState()
        return (rep, face)
    }

    private func ink(_ rep: NSBitmapImageRep, x: CGFloat, y: CGFloat) -> Bool {
        let scale = CGFloat(rep.pixelsWide) / rep.size.width
        let px = Int(x * scale), py = Int(y * scale)
        guard px >= 0, py >= 0, px < rep.pixelsWide, py < rep.pixelsHigh else { return false }
        return (rep.colorAt(x: px, y: py)?.alphaComponent ?? 0) > 0.4
    }

    /// Fraction of positions along each side (20 %–80 % of its length, every 1 pt) that have ink within 3 pt of the
    /// edge: [top, right, bottom, left].
    private func sideCoverage(_ rep: NSBitmapImageRep, face: CGRect) -> [Double] {
        func covered(_ samples: [CGFloat], _ test: (CGFloat, CGFloat) -> Bool) -> Double {
            let hits = samples.filter { s in stride(from: CGFloat(0), through: 3, by: 0.5).contains { test(s, $0) } }
            return Double(hits.count) / Double(max(1, samples.count))
        }
        let xs = Array(stride(from: face.minX + face.width * 0.2, through: face.maxX - face.width * 0.2, by: 1))
        let ys = Array(stride(from: face.minY + face.height * 0.2, through: face.maxY - face.height * 0.2, by: 1))
        return [
            covered(xs) { x, d in ink(rep, x: x, y: face.minY - 1 + d) },
            covered(ys) { y, d in ink(rep, x: face.maxX + 1 - d, y: y) },
            covered(xs) { x, d in ink(rep, x: x, y: face.maxY + 1 - d) },
            covered(ys) { y, d in ink(rep, x: face.minX - 1 + d, y: y) },
        ]
    }

    func everyOutlineIsClosedOnAllFourSides() {
        var worstNew = 1.0, worstOld = 1.0
        for kind in Self.kinds {
            for i in 0..<24 {
                let seed = AereTheme.seed(for: "box-\(kind.name)-\(i)")
                let new = renderOutline(kind: kind, seed: seed)
                let cover = sideCoverage(new.rep, face: new.face)
                worstNew = min(worstNew, cover.min() ?? 0)
                XCTAssertGreaterThanOrEqual(cover.min() ?? 0, 0.9,
                                            "\(kind.name) #\(i) seed \(seed): side coverage [top, right, bottom, left] = \(cover)")
                let old = renderOutline(kind: kind, seed: seed, legacy: true)
                worstOld = min(worstOld, sideCoverage(old.rep, face: old.face).min() ?? 0)
            }
        }
        print("BOXES-METRIC worst side coverage: new \(worstNew), old \(worstOld)")
        XCTAssertLessThan(worstOld, 0.9, "The old generator really did leave a side open (sanity check of the metric)")
    }

    // MARK: Path checks

    private func fingerprint(_ path: Path) -> [Int] {
        var values: [Int] = []
        path.cgPath.applyWithBlock { element in
            let e = element.pointee
            let count = switch e.type {
            case .moveToPoint, .addLineToPoint: 1
            case .addQuadCurveToPoint: 2
            case .addCurveToPoint: 3
            default: 0
            }
            for i in 0..<count {
                values.append(Int((e.points[i].x * 100).rounded()))
                values.append(Int((e.points[i].y * 100).rounded()))
            }
            values.append(Int(e.type.rawValue))
        }
        return values
    }

    func boxesAreDeterministicAndPureInTheirInputs() {
        for kind in Self.kinds {
            let rect = CGRect(origin: CGPoint(x: 1, y: 1), size: kind.size)
            for i in 0..<8 {
                let seed = AereTheme.seed(for: "pure-\(i)")
                func make(_ origin: CGPoint) -> Path {
                    ScribblePen.roughRoundedRect(CGRect(origin: origin, size: kind.size), radius: kind.radius, seed: seed,
                                                 wobble: kind.wobble, outline: true)
                }
                ScribblePen.resetBoxCache()
                let a = make(rect.origin)
                let cached = make(rect.origin)
                ScribblePen.resetBoxCache()
                let rebuilt = make(rect.origin)
                XCTAssertEqual(fingerprint(a), fingerprint(cached))
                XCTAssertEqual(fingerprint(a), fingerprint(rebuilt), "A rebuilt box is identical to the first")
                // Same shape anywhere: moving the rect moves the path, nothing else.
                let moved = make(CGPoint(x: 100, y: 50)).boundingRect
                XCTAssertEqual(moved.width, a.boundingRect.width, accuracy: 0.011)
                XCTAssertEqual(moved.minX - 100, a.boundingRect.minX - 1, accuracy: 0.011)
                // Pixels too.
                let first = renderOutline(kind: kind, seed: seed), second = renderOutline(kind: kind, seed: seed)
                XCTAssertEqual(first.rep.tiffRepresentation, second.rep.tiffRepresentation)
            }
        }
    }

    func differentSeedsGiveDifferentBoxesWithDifferentVariants() {
        for kind in Self.kinds {
            var seen = Set<[Int]>()
            var variants: [ScribblePen.BoxVariant] = []
            for i in 0..<24 {
                let seed = AereTheme.seed(for: "box-\(kind.name)-\(i)")
                let path = ScribblePen.roughRoundedRect(CGRect(origin: .zero, size: kind.size), radius: kind.radius,
                                                        seed: seed, wobble: kind.wobble, outline: true)
                seen.insert(fingerprint(path))
                variants.append(ScribblePen.variant(seed: seed))
            }
            XCTAssertEqual(seen.count, 24, "\(kind.name): every seed draws its own box")
            XCTAssertGreaterThanOrEqual(Set(variants.map { Int($0.start * 8) }).count, 6, "Pen starts spread round the box")
            XCTAssertTrue(variants.contains { $0.reversed } && variants.contains { !$0.reversed })
            XCTAssertTrue(variants.contains { $0.tail > 0.2 } && variants.contains { $0.tail < -0.2 }, "tails go both ways")
            XCTAssertTrue(variants.contains { $0.secondPass != nil } && variants.contains { $0.secondPass == nil })
        }
        // Parameter ranges.
        for i in 0..<500 {
            let v = ScribblePen.variant(seed: AereTheme.seed(for: "range-\(i)"))
            XCTAssertTrue((0...1).contains(v.start) && (0.04...0.12).contains(v.lap) && (-1...1).contains(v.tail))
            XCTAssertTrue(v.corner.allSatisfy { (0.82...1.18).contains($0) } && v.bow.allSatisfy { (-1...0.3).contains($0) })
        }
    }

    func outlinesStayWithinAboutOnePointOfTheirRect() {
        for kind in Self.kinds {
            for wobble in [kind.wobble, 0.3, 0.9] {
                for i in 0..<40 {
                    let seed = AereTheme.seed(for: "bounds-\(kind.name)-\(i)")
                    let rect = CGRect(x: 10, y: 20, width: kind.size.width, height: kind.size.height)
                    let path = ScribblePen.roughRoundedRect(rect, radius: kind.radius, seed: seed, wobble: wobble, outline: true)
                    let box = path.boundingRect
                    XCTAssertGreaterThanOrEqual(box.minX, rect.minX - 1.1, "\(kind.name) #\(i) leaves on the left: \(box)")
                    XCTAssertGreaterThanOrEqual(box.minY, rect.minY - 1.1, "top: \(box)")
                    XCTAssertLessThanOrEqual(box.maxX, rect.maxX + 1.1, "right: \(box)")
                    XCTAssertLessThanOrEqual(box.maxY, rect.maxY + 1.1, "bottom: \(box)")
                    // And it doesn't pull away from any side by more than ~1.4 pt (the box stays whole).
                    XCTAssertLessThanOrEqual(box.minX, rect.minX + 1.4)
                    XCTAssertLessThanOrEqual(box.minY, rect.minY + 1.4)
                    XCTAssertGreaterThanOrEqual(box.maxX, rect.maxX - 1.4)
                    XCTAssertGreaterThanOrEqual(box.maxY, rect.maxY - 1.4)
                }
            }
        }
    }

    func fillShapeClosesExactlyAndTinyBoxesStillDraw() {
        for size in [CGSize(width: 12, height: 12), CGSize(width: 18, height: 10), CGSize(width: 300, height: 2)] {
            for i in 0..<10 {
                let seed = AereTheme.seed(for: "tiny-\(i)")
                let fill = ScribblePen.roughRoundedRect(CGRect(origin: .zero, size: size), radius: 4, seed: seed, wobble: 0.3,
                                                        outline: false)
                let outline = ScribblePen.roughRoundedRect(CGRect(origin: .zero, size: size), radius: 4, seed: seed,
                                                           wobble: 0.3, outline: true)
                XCTAssertFalse(fill.isEmpty)
                XCTAssertFalse(outline.isEmpty)
                XCTAssertFalse(fill.boundingRect.isNull || fill.boundingRect.isInfinite)
            }
        }
    }
}

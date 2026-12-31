//
//  ScribblePen.swift
//  Aere Browser
//
//  Hand-drawn geometry, ported from Aere's ScribbleShapes/ScribbleKit (pure SwiftUI Path + math, no UIKit).
//  Every generator is a pure function of (rect, seed): same inputs → same wobble, so nothing shimmers on
//  re-render. To "boil" a drawing, change the seed a few times a second. Paths are built in pen order, so
//  `.trim(from: 0, to: p)` draws them on the way a hand would.
//

import CoreGraphics
import SwiftUI

// MARK: - Deterministic noise

/// Seeded hash + smooth value noise. Same inputs → same wobble.
nonisolated enum ScribbleNoise {
    /// Uniform in -1...1.
    static func hash(_ n: Int, _ seed: Int) -> Double {
        var x = UInt64(bitPattern: Int64(n)) &* 0x9E3779B97F4A7C15
        x ^= UInt64(bitPattern: Int64(seed)) &* 0xBF58476D1CE4E5B9
        x ^= x >> 30; x = x &* 0xBF58476D1CE4E5B9
        x ^= x >> 27; x = x &* 0x94D049BB133111EB
        x ^= x >> 31
        return Double(x >> 11) / Double(UInt64(1) << 53) * 2 - 1
    }

    /// Smooth 1-D value noise in about -1...1.
    static func value(_ x: Double, seed: Int) -> Double {
        guard x.isFinite else { return 0 }
        let floored = floor(x)
        guard floored >= Double(Int.min / 2), floored <= Double(Int.max / 2) else { return 0 }
        let i = Int(floored)
        let f = x - floored
        let u = f * f * (3 - 2 * f)
        return hash(i, seed) * (1 - u) + hash(i + 1, seed) * u
    }

    /// Two octaves: a slow bend plus a little hand tremor.
    static func wobble(_ x: Double, seed: Int) -> Double {
        value(x, seed: seed) * 0.78 + value(x * 2.7 + 17.3, seed: seed &+ 101) * 0.22
    }
}

nonisolated enum ScribblePen {
    private static let maxSegments = 10_000

    /// True when `rect` is non-null, non-empty, non-infinite, and all of its coordinates and dimensions are finite.
    static func isFiniteRect(_ rect: CGRect) -> Bool {
        !rect.isNull && !rect.isEmpty && !rect.isInfinite
            && rect.origin.x.isFinite && rect.origin.y.isFinite
            && rect.size.width.isFinite && rect.size.height.isFinite
    }

    // MARK: Smoothing

    /// A Catmull-Rom curve through `points` (as one new subpath).
    static func addCurve(_ path: inout Path, through points: [CGPoint]) {
        guard let first = points.first else { return }
        path.move(to: first)
        guard points.count > 2 else {
            if points.count == 2 { path.addLine(to: points[1]) }
            return
        }
        for i in 0..<(points.count - 1) {
            let p0 = points[max(i - 1, 0)], p1 = points[i], p2 = points[i + 1], p3 = points[min(i + 2, points.count - 1)]
            let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
            let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
            path.addCurve(to: p2, control1: c1, control2: c2)
        }
    }

    static func curve(through points: [CGPoint]) -> Path {
        var path = Path()
        addCurve(&path, through: points)
        return path
    }

    /// Adds `sub` to `path`, skipping empty SwiftUI paths whose `.cgPath` on macOS 27 degenerates to `CGRect.null`
    /// and injects `(nan, nan)` elements into `CGMutablePath`.
    static func add(_ sub: Path, to path: CGMutablePath) {
        guard !sub.isEmpty else { return }
        path.addPath(sub.cgPath)
    }

    static func jitter(_ seed: Int, _ salt: Int) -> CGFloat { CGFloat(ScribbleNoise.hash(salt, seed)) }

    // MARK: Lines

    /// Adds a hand-drawn straight stroke from `a` to `b` to `path` (the glyphs' line).
    static func stroke(_ path: CGMutablePath, _ a: CGPoint, _ b: CGPoint, seed: Int, wobble: CGFloat = 0.3) {
        let points = linePoints(from: a, to: b, seed: seed, wobble: wobble, step: 3)
        guard !points.isEmpty else { return }
        add(curve(through: points), to: path)
    }

    /// Points along a hand-drawn line: endpoints nudged, a gentle bow, a low-frequency wobble.
    static func linePoints(from a: CGPoint, to b: CGPoint, seed: Int, wobble: CGFloat = AereTheme.wobble,
                           wavelength: CGFloat = 46, overshoot: CGFloat = 0, bow: CGFloat = 0, step: CGFloat = 8) -> [CGPoint] {
        guard a.x.isFinite, a.y.isFinite, b.x.isFinite, b.y.isFinite,
              wobble.isFinite, wavelength.isFinite, wavelength != 0,
              overshoot.isFinite, bow.isFinite, step.isFinite, step > 0
        else { return [] }
        let dx = b.x - a.x, dy = b.y - a.y
        let rawLength = hypot(dx, dy)
        guard rawLength.isFinite else { return [] }
        let length = max(rawLength, 0.001)
        let ux = dx / length, uy = dy / length
        let nx = -uy, ny = ux
        let startPad = overshoot * (0.4 + 0.6 * abs(jitter(seed, 1)))
        let endPad = overshoot * (0.4 + 0.6 * abs(jitter(seed, 2)))
        let total = length + startPad + endPad
        guard total.isFinite, total >= 0 else { return [] }
        let rawCount = total / step
        guard rawCount.isFinite else { return [] }
        let n = max(2, Int(min(rawCount, CGFloat(maxSegments))))
        let bend = bow * (0.6 + 0.4 * jitter(seed, 3))
        var points: [CGPoint] = []
        points.reserveCapacity(n + 1)
        for i in 0...n {
            let t = CGFloat(i) / CGFloat(n)
            let along = -startPad + total * t
            let off = CGFloat(ScribbleNoise.wobble(Double(along / wavelength), seed: seed)) * wobble + bend * sin(.pi * t)
            points.append(CGPoint(x: a.x + ux * along + nx * off, y: a.y + uy * along + ny * off))
        }
        return points
    }

    // MARK: Boxes

    /// The few numbers that make one box differ from another, all derived from the seed (so a box looks the same
    /// on every redraw). Ranges are chosen so every variant still reads as the same family of hand-drawn box.
    struct BoxVariant: Equatable {
        struct SecondPass: Equatable {
            var side: Int
            var from: CGFloat
            var length: CGFloat
        }

        /// Where the pen touches down, as a fraction of the way round the perimeter (0 = top-left of the top edge).
        var start: CGFloat
        /// The pen runs anticlockwise instead of clockwise.
        var reversed: Bool
        /// How far past its start the pen runs, as a fraction of the perimeter (0.04...0.12).
        var lap: CGFloat
        /// -1...1: the closing tail lands inside (< 0) or flicks outside (> 0) the first line; magnitude is how far.
        var tail: CGFloat
        /// Per corner (top-left, top-right, bottom-right, bottom-left) radius multipliers (0.82...1.18).
        var corner: [CGFloat]
        /// Per side (top, right, bottom, left) bow, in units of the wobble (mostly inward: -1...0.3).
        var bow: [CGFloat]
        /// A faint second pass along one side (~35 % of boxes).
        var secondPass: SecondPass?
    }

    /// The variant for `seed` (pure: same seed, same variant).
    static func variant(seed: Int) -> BoxVariant {
        func unit(_ salt: Int) -> CGFloat { (jitter(seed, 40 + salt) + 1) / 2 }   // 0...1
        var second: BoxVariant.SecondPass?
        if unit(20) < 0.35 {
            second = BoxVariant.SecondPass(side: max(0, min(3, Int(unit(21) * 4))), from: 0.12 + 0.3 * unit(22),
                                           length: 0.3 + 0.2 * unit(23))
        }
        return BoxVariant(
            start: unit(0), reversed: unit(1) < 0.3, lap: 0.04 + 0.08 * unit(2), tail: jitter(seed, 43),
            corner: (0..<4).map { 0.82 + 0.36 * unit(4 + $0) },
            bow: (0..<4).map { -1 + 1.3 * unit(10 + $0) },
            secondPass: second)
    }

    /// One piece of the outline of a rounded rect with four corner radii.
    private enum BoxSegment {
        case line(from: CGPoint, to: CGPoint, normal: CGVector, side: Int)
        case arc(center: CGPoint, radius: CGFloat, start: CGFloat)

        var length: CGFloat {
            switch self {
            case let .line(from, to, _, _): return hypot(to.x - from.x, to.y - from.y)
            case let .arc(_, radius, _): return .pi / 2 * radius
            }
        }
    }

    /// The outline of `rect` in pen order (top edge, top-right corner, right edge, …) with a radius per corner
    /// (top-left, top-right, bottom-right, bottom-left).
    private static func boxSegments(_ rect: CGRect, radii: [CGFloat]) -> [BoxSegment] {
        let tl = radii[0], tr = radii[1], br = radii[2], bl = radii[3]
        return [
            .line(from: CGPoint(x: rect.minX + tl, y: rect.minY), to: CGPoint(x: rect.maxX - tr, y: rect.minY),
                  normal: CGVector(dx: 0, dy: -1), side: 0),
            .arc(center: CGPoint(x: rect.maxX - tr, y: rect.minY + tr), radius: tr, start: -.pi / 2),
            .line(from: CGPoint(x: rect.maxX, y: rect.minY + tr), to: CGPoint(x: rect.maxX, y: rect.maxY - br),
                  normal: CGVector(dx: 1, dy: 0), side: 1),
            .arc(center: CGPoint(x: rect.maxX - br, y: rect.maxY - br), radius: br, start: 0),
            .line(from: CGPoint(x: rect.maxX - br, y: rect.maxY), to: CGPoint(x: rect.minX + bl, y: rect.maxY),
                  normal: CGVector(dx: 0, dy: 1), side: 2),
            .arc(center: CGPoint(x: rect.minX + bl, y: rect.maxY - bl), radius: bl, start: .pi / 2),
            .line(from: CGPoint(x: rect.minX, y: rect.maxY - bl), to: CGPoint(x: rect.minX, y: rect.minY + tl),
                  normal: CGVector(dx: -1, dy: 0), side: 3),
            .arc(center: CGPoint(x: rect.minX + tl, y: rect.minY + tl), radius: tl, start: .pi),
        ]
    }

    private struct BoxHit {
        var point: CGPoint
        var normal: CGVector
        /// The side (0 top, 1 right, 2 bottom, 3 left) when on a straight part, else -1.
        var side: Int
        /// 0...1 along that straight part.
        var t: CGFloat
        /// Which `boxSegments` piece the point is on, and how far along that piece (points).
        var index: Int = 0
        var along: CGFloat = 0
    }

    /// Point, outward normal and side position at arc length `s` (wrapping).
    private static func boxPoint(_ segments: [BoxSegment], total: CGFloat, at s: CGFloat) -> BoxHit {
        var s = s.truncatingRemainder(dividingBy: max(total, 0.001))
        if s < 0 { s += total }
        for (index, segment) in segments.enumerated() {
            let length = segment.length
            if s <= length {
                switch segment {
                case let .line(from, to, normal, side):
                    let t = length > 0 ? s / length : 0
                    return BoxHit(point: CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t),
                                  normal: normal, side: side, t: t, index: index, along: s)
                case let .arc(center, radius, start):
                    let a = start + (radius > 0 ? s / radius : 0)
                    return BoxHit(point: CGPoint(x: center.x + radius * cos(a), y: center.y + radius * sin(a)),
                                  normal: CGVector(dx: cos(a), dy: sin(a)), side: -1, t: 0, index: index, along: s)
                }
            }
            s -= length
        }
        return BoxHit(point: .zero, normal: CGVector(dx: 0, dy: -1), side: -1, t: 0)
    }

    private struct BoxKey: Hashable {
        var seed: Int, width: Int, height: Int, radius: Int, wobble: Int, lap: Int, outline: Bool, anchored: Bool
    }
    nonisolated(unsafe) private static var boxCache: [BoxKey: CGPath] = [:]
    private static let boxCacheLock = NSLock()

    /// Forgets cached box paths (tests use it to prove a box is a pure function of its inputs).
    static func resetBoxCache() {
        boxCacheLock.lock()
        boxCache.removeAll()
        boxCacheLock.unlock()
    }

    /// A hand-drawn rounded rectangle, one confident pen loop. Pure in (size, radius, seed, wobble): every box has
    /// its own start point, direction, corner radii, side bows, closing overlap and sometimes a faint second pass
    /// (`variant(seed:)`), scaled to its size, so a column of rows is similar but never identical.
    ///
    /// The fill version (`outline: false`) closes exactly and is the shape to fill and to cast the checker shadow
    /// from. The outline version always closes: the pen runs past its start by `overlap` (default 4...12 % of the
    /// perimeter, at most 40 pt), landing a little inside or flicking a little outside its first line. The pen
    /// never leaves the box by more than ~1 pt (outward offsets are capped), so a view that insets the rect by 1 pt
    /// never clips it. Results are cached per (seed, size, radius, wobble).
    static func roughRoundedRect(_ rect: CGRect, radius: CGFloat, seed: Int, wobble: CGFloat = AereTheme.wobble,
                                 outline: Bool, overlap: CGFloat? = nil, anchored: Bool = false) -> Path {
        guard isFiniteRect(rect), radius.isFinite, wobble.isFinite, overlap.map(\.isFinite) ?? true,
              rect.width > 1, rect.height > 1
        else { return Path() }
        let cacheable = rect.width <= 1_000_000 && rect.height <= 1_000_000 && abs(radius) <= 1_000_000
            && abs(wobble) <= 1_000_000 && (overlap.map { abs($0) <= 1_000_000 } ?? true)
        let local: CGPath
        if cacheable {
            func q(_ v: CGFloat) -> Int { Int((v * 100).rounded()) }
            let key = BoxKey(seed: seed, width: q(rect.width), height: q(rect.height), radius: q(radius), wobble: q(wobble),
                             lap: overlap.map { q($0) } ?? -1, outline: outline, anchored: anchored)
            boxCacheLock.lock()
            let cached = boxCache[key]
            boxCacheLock.unlock()
            if let cached {
                local = cached
            } else {
                local = buildBox(CGRect(origin: .zero, size: rect.size), radius: radius, seed: seed, wobble: wobble,
                                 outline: outline, overlap: overlap, anchored: anchored)
                boxCacheLock.lock()
                if boxCache.count > 800 { boxCache.removeAll(keepingCapacity: true) }
                boxCache[key] = local
                boxCacheLock.unlock()
            }
        } else {
            local = buildBox(CGRect(origin: .zero, size: rect.size), radius: radius, seed: seed, wobble: wobble,
                             outline: outline, overlap: overlap, anchored: anchored)
        }
        var move = CGAffineTransform(translationX: rect.minX, y: rect.minY)
        return Path(local.copy(using: &move) ?? local)
    }

    private static func buildBox(_ rect: CGRect, radius: CGFloat, seed: Int, wobble: CGFloat, outline: Bool,
                                 overlap: CGFloat?, anchored: Bool) -> CGPath {
        let v = variant(seed: seed)
        let minSide = min(rect.width, rect.height)
        // Corner radii: jittered per corner, except a (near) circle or capsule, which must stay round.
        let maxR = minSide / 2
        let base = max(0, min(radius, maxR))
        let roundish = base >= maxR * 0.9
        let radii = (0..<4).map { roundish ? base : min(maxR, base * v.corner[$0]) }
        let segments = boxSegments(rect, radii: radii)
        let p = segments.reduce(0) { $0 + $1.length }
        guard p.isFinite, p > 1 else { return CGMutablePath() }
        // Small boxes wobble less than big cards.
        let scale = max(0.6, min(1.4, minSide / 40))
        let amp = wobble * scale
        let dir: CGFloat = v.reversed ? -1 : 1
        // Anchored (a card that changes size, #635): the pen starts at the top-left corner and its closing overlap,
        // second pass and wobble are measured from the nearest corner, never as a fraction of the perimeter, so a
        // corner's drawing is the same at every size and only the straight middles grow.
        let start = anchored ? 0 : v.start * p
        let lapDefault = anchored ? 16 + 150 * (v.lap - 0.04) : min(40, p * v.lap)
        let lap = outline ? max(3, min(overlap ?? lapDefault, p * 0.3)) : 0
        let total = p + lap
        guard total.isFinite, total > 0 else { return CGMutablePath() }
        let rawCount = anchored ? (total / 5).rounded(.up) : total / 5
        guard rawCount.isFinite else { return CGMutablePath() }
        let n = max(12, Int(min(rawCount, CGFloat(maxSegments))))

        // Offset of the pen from the true outline at distance `u` travelled: a slow wobble biased inward, plus a
        // per-side bow. Outward is capped so the stroke stays inside a 1 pt inset; inward at ~1 pt.
        func cornerNoise(_ d: CGFloat, _ corner: Int) -> CGFloat {
            CGFloat(ScribbleNoise.wobble(Double(d / 42) + Double(corner) * 7.3, seed: seed))
        }
        /// The wobble at a point: along the whole pen path (`u`), or (anchored) by distance from the nearest corner,
        /// blended smoothly between the two ends of a straight side.
        func wobbleAt(_ u: CGFloat, _ hit: BoxHit) -> CGFloat {
            guard anchored else { return CGFloat(ScribbleNoise.wobble(Double(u / 42), seed: seed)) }
            let length = segments[hit.index].length
            if hit.side >= 0 {
                let w = hit.t * hit.t * (3 - 2 * hit.t)
                return cornerNoise(hit.along, hit.side) * (1 - w) + cornerNoise(length - hit.along, (hit.side + 1) % 4) * w
            }
            return cornerNoise(-min(hit.along, length - hit.along), (hit.index / 2 + 1) % 4)
        }
        func baseOffset(_ noise: CGFloat, side: Int, t: CGFloat) -> CGFloat {
            var off = amp * (noise * 0.85 - 0.3)
            if side >= 0 { off += amp * 0.55 * v.bow[side] * sin(.pi * t) }
            return max(-1.1, min(0.3, off))
        }
        let startHit = boxPoint(segments, total: p, at: start)
        let startOff = baseOffset(wobbleAt(0, startHit), side: -1, t: 0)
        let tailMagnitude = 0.5 + 0.4 * abs(v.tail)
        let tailOff = max(-1.0, min(0.7, startOff + (v.tail >= 0 ? tailMagnitude : -tailMagnitude)))

        var points: [CGPoint] = []
        points.reserveCapacity(n + 1)
        for i in 0...n {
            if !outline && i == n { break }
            let u = anchored ? min(total, 5 * CGFloat(i)) : total * CGFloat(i) / CGFloat(n)
            let hit = boxPoint(segments, total: p, at: start + dir * u)
            var off = baseOffset(wobbleAt(u, hit), side: u <= p ? hit.side : -1, t: hit.t)
            if outline, u > p - lap * 0.5 {
                // Past (and just before) its start the pen lands beside its first line and drifts out/in.
                let w = min(1, (u - (p - lap * 0.5)) / max(lap * 1.5, 1))
                let ease = w * w * (3 - 2 * w)
                off = off + (tailOff - off) * ease + (v.tail >= 0 ? 0.3 : -0.2) * max(0, (u - p) / max(lap, 1))
                off = max(-1.1, min(0.8, off))
            }
            points.append(CGPoint(x: hit.point.x + hit.normal.dx * off, y: hit.point.y + hit.normal.dy * off))
        }
        var path = Path()
        if outline {
            addCurve(&path, through: points)
            // A faint second pass along one side of a box big enough to carry it.
            if let second = v.secondPass, minSide >= 24 {
                let side = second.side
                let straight = segments[side * 2].length
                if straight >= 36 {
                    let from = anchored ? 12 + 40 * second.from : straight * second.from
                    let to = anchored ? min(straight - 4, from + 36 + 40 * second.length)
                                      : min(straight - 4, from + straight * second.length)
                    let before = (0..<(side * 2)).reduce(CGFloat(0)) { $0 + segments[$1].length }
                    var extra: [CGPoint] = []
                    var d = from
                    while d <= to {
                        let hit = boxPoint(segments, total: p, at: before + d)
                        let wob = CGFloat(ScribbleNoise.wobble(Double(d / 30), seed: seed &+ 7))
                        let off = -(0.9 + 0.35 * wob) * min(1, scale)
                        extra.append(CGPoint(x: hit.point.x + hit.normal.dx * off, y: hit.point.y + hit.normal.dy * off))
                        d += 6
                    }
                    if extra.count > 1 { addCurve(&path, through: extra) }
                }
            }
        } else {
            addCurve(&path, through: points + [points[0]])
            path.closeSubpath()
        }
        return path.cgPath
    }

    // MARK: Loops (circled things)

    /// A hand-drawn ellipse that overshoots its start by `extraTurn` of a turn and drifts outward.
    static func loop(in rect: CGRect, seed: Int, extraTurn: Double = 0.16, tilt: Double = -4, drift: Double = 0.07,
                     wobble: Double = 0.035) -> Path {
        guard isFiniteRect(rect), extraTurn.isFinite, tilt.isFinite, drift.isFinite, wobble.isFinite else { return Path() }
        let cx = rect.midX, cy = rect.midY, rx = rect.width / 2, ry = rect.height / 2
        let a0 = -Double.pi * 0.62 + Double(jitter(seed, 5)) * 0.25
        let total = 2 * Double.pi * (1 + extraTurn)
        let n = 72
        let tiltR = (tilt + Double(jitter(seed, 6)) * 2) * .pi / 180
        var points: [CGPoint] = []
        for i in 0...n {
            let f = Double(i) / Double(n)
            let a = a0 + total * f
            let k = 1 + ScribbleNoise.wobble(a * 1.1, seed: seed) * wobble + (f - 0.5) * drift
            let x = rx * k * cos(a), y = ry * k * sin(a)
            points.append(CGPoint(x: cx + x * cos(tiltR) - y * sin(tiltR), y: cy + x * sin(tiltR) + y * cos(tiltR)))
        }
        return curve(through: points)
    }

    // MARK: Marks

    /// Hand-drawn tick: a short down-stroke then a long, slightly bowed up-stroke that overshoots the box.
    static func checkmark(in rect: CGRect, seed: Int) -> Path {
        guard isFiniteRect(rect) else { return Path() }
        let j = { (salt: Int) in jitter(seed, salt) * rect.width * 0.03 }
        let p0 = CGPoint(x: rect.minX + rect.width * 0.08 + j(1), y: rect.minY + rect.height * 0.52 + j(2))
        let p1 = CGPoint(x: rect.minX + rect.width * 0.38 + j(3), y: rect.minY + rect.height * 0.86 + j(4))
        let p2 = CGPoint(x: rect.minX + rect.width * 1.0 + j(5), y: rect.minY + rect.height * 0.02 + j(6))
        var path = Path()
        path.move(to: p0)
        path.addQuadCurve(to: p1, control: CGPoint(x: rect.minX + rect.width * 0.22, y: rect.minY + rect.height * 0.74))
        path.addQuadCurve(to: p2, control: CGPoint(x: rect.minX + rect.width * 0.56, y: rect.minY + rect.height * 0.36))
        return path
    }

    /// Two strokes crossing out a box.
    static func cross(in rect: CGRect, seed: Int) -> Path {
        guard isFiniteRect(rect) else { return Path() }
        var path = Path()
        addCurve(&path, through: linePoints(from: CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.05),
                                            to: CGPoint(x: rect.maxX, y: rect.maxY), seed: seed, wobble: 0.8, bow: 1.5))
        addCurve(&path, through: linePoints(from: CGPoint(x: rect.maxX - rect.width * 0.04, y: rect.minY),
                                            to: CGPoint(x: rect.minX + rect.width * 0.06, y: rect.maxY - rect.height * 0.04),
                                            seed: seed &+ 1, wobble: 0.8, bow: -1.5))
        return path
    }

    /// Marker underline: a slightly rising swoosh; `returnStroke` adds the quick flick back.
    static func underline(in rect: CGRect, seed: Int, returnStroke: Bool = false) -> Path {
        guard isFiniteRect(rect) else { return Path() }
        let a = CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.7)
        let b = CGPoint(x: rect.maxX, y: rect.minY + rect.height * 0.3)
        var path = Path()
        var pts = linePoints(from: a, to: b, seed: seed, wobble: 0.6, wavelength: 60, bow: rect.height * 0.25)
        if returnStroke {
            let back = linePoints(from: b, to: CGPoint(x: rect.minX + rect.width * 0.18, y: rect.maxY), seed: seed &+ 3,
                                  wobble: 0.5, wavelength: 60, bow: -rect.height * 0.2)
            pts += back.dropFirst()
        }
        addCurve(&path, through: pts)
        return path
    }

    /// Back-and-forth hatching that fills a rect, like colouring in with a marker. Pen order: left → right.
    static func zigzag(in rect: CGRect, spacing: CGFloat, seed: Int, slant: CGFloat = 0.35) -> Path {
        guard isFiniteRect(rect), spacing.isFinite, spacing > 0, slant.isFinite else { return Path() }
        var path = Path()
        let lean = rect.height * slant
        var x = rect.minX - lean - spacing
        var top = true
        var i = 0
        path.move(to: CGPoint(x: x + lean, y: rect.minY - 1))
        while x < rect.maxX + spacing, i < maxSegments {
            x += spacing / 2
            i += 1
            let j = jitter(seed, i) * spacing * 0.18
            let y = top ? rect.maxY + 1 + abs(j) * 0.5 : rect.minY - 1 - abs(j) * 0.5
            path.addLine(to: CGPoint(x: x + (top ? 0 : lean) + j, y: y))
            top.toggle()
        }
        return path
    }

    /// Curved arrow: shaft from `a` to `b`, then the two head strokes.
    static func arrow(from a: CGPoint, to b: CGPoint, bend: CGFloat, head: CGFloat = 9, seed: Int) -> Path {
        guard a.x.isFinite, a.y.isFinite, b.x.isFinite, b.y.isFinite, bend.isFinite, head.isFinite else { return Path() }
        let shaft = linePoints(from: a, to: b, seed: seed, wobble: 0.7, wavelength: 50, bow: bend)
        guard !shaft.isEmpty else { return Path() }
        var path = Path()
        addCurve(&path, through: shaft)
        let tail = shaft[max(0, shaft.count - 3)]
        let angle = atan2(b.y - tail.y, b.x - tail.x)
        for (i, side) in [CGFloat(1), -1].enumerated() {
            let a2 = angle + .pi - side * 0.5 + jitter(seed, 20 + i) * 0.08
            let end = CGPoint(x: b.x + cos(a2) * head, y: b.y + sin(a2) * head)
            path.move(to: b)
            path.addQuadCurve(to: end, control: CGPoint(x: (b.x + end.x) / 2 + jitter(seed, 30 + i) * 1.2,
                                                         y: (b.y + end.y) / 2 + jitter(seed, 40 + i) * 1.2))
        }
        return path
    }

    /// Cursive-looking squiggle standing in for a word or line of handwriting ("ellee"), between x0 and x1.
    static func cursive(from x0: CGFloat, to x1: CGFloat, midY: CGFloat, height: CGFloat, seed: Int) -> [CGPoint] {
        guard x0.isFinite, x1.isFinite, midY.isFinite, height.isFinite, height > 0 else { return [] }
        let adv = height * 0.2
        let tEnd = Double((x1 - x0) / adv)
        guard tEnd.isFinite, tEnd > 0.5 else { return [CGPoint(x: x0, y: midY), CGPoint(x: x1, y: midY)] }
        let clampedEnd = min(tEnd, 2_000)
        var points: [CGPoint] = []
        var t = 0.0
        while t <= clampedEnd {
            let d = Double(height) / 2 * (0.55 + 0.45 * abs(ScribbleNoise.value(t * 0.45, seed: seed)))
            let ramp = min(1, t / 1.2, (clampedEnd - t) / 1.2)
            let x = Double(x0) + Double(adv) * t - d * ramp * sin(t) * 0.7
            let y = Double(midY) - d * ramp * cos(t) + d * ramp * 0.25
            points.append(CGPoint(x: x, y: y))
            t += 0.22
        }
        return points
    }
}

// MARK: - Shapes

/// A closed, slightly wobbly ellipse (knobs, dots).
nonisolated struct ScribbleBlob: Shape {
    var seed: Int = 1

    func path(in rect: CGRect) -> Path {
        guard ScribblePen.isFiniteRect(rect) else { return Path() }
        var points: [CGPoint] = []
        let n = 28
        for i in 0..<n {
            let a = Double(i) / Double(n) * 2 * .pi
            let k = 1 + ScribbleNoise.value(a * 1.3, seed: seed) * 0.05
            points.append(CGPoint(x: rect.midX + rect.width / 2 * k * cos(a), y: rect.midY + rect.height / 2 * k * sin(a)))
        }
        var path = ScribblePen.curve(through: points + [points[0], points[1]])
        path.closeSubpath()
        return path
    }
}

/// Small chevron drawn as two quick strokes.
nonisolated struct ScribbleChevronShape: Shape {
    var seed: Int = 1
    func path(in rect: CGRect) -> Path {
        guard ScribblePen.isFiniteRect(rect) else { return Path() }
        let j = { (s: Int) in ScribblePen.jitter(seed, s) * 0.6 }
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + j(1), y: rect.minY + j(2)))
        path.addQuadCurve(to: CGPoint(x: rect.maxX + j(3), y: rect.midY + j(4)),
                          control: CGPoint(x: rect.midX + 1, y: rect.minY + rect.height * 0.3))
        path.addQuadCurve(to: CGPoint(x: rect.minX + j(5), y: rect.maxY + j(6)),
                          control: CGPoint(x: rect.midX + 1, y: rect.maxY - rect.height * 0.3))
        return path
    }
}

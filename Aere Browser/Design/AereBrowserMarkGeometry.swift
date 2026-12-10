//
//  AereBrowserMarkGeometry.swift
//  Aere Browser
//
//  The Aere Browser mark ("Window") as pure CoreGraphics geometry on a 1024-unit, y-down canvas.
//
//  One thick ink line draws a browser window. The pen starts on the title-bar edge, rolls three loops that
//  shrink as it goes (Aere's loops, standing in as the traffic lights), runs to the right edge and goes on
//  round the whole frame, finishing where the title bar meets the right edge. The page is blank except for
//  the red text cursor: a place to start. Only the cursor is red.
//
//  This file is compiled into the app (AereBrowserMark draws and animates it) AND into the icon generator
//  (tools/make-aere-browser-icon.sh), so the PNGs, SVGs and in-app mark always match.
//  It must only import CoreGraphics/Foundation.
//

import CoreGraphics
import Foundation

nonisolated enum AereBrowserMarkGeometry {
    // MARK: Canvas & strokes

    static let canvas: CGFloat = 1024
    /// Ink line width on the 1024 canvas (display cut).
    static let stroke: CGFloat = 50
    /// Heavier line for the small cut (16–48 px), where the shadow is dropped.
    static let smallStroke: CGFloat = 64
    /// Hard offset of the checkerboard shadow (down-right).
    static let shadowOffset: CGFloat = 28
    /// One dither cell of the checkerboard shadow.
    static let ditherCell: CGFloat = 8

    // MARK: Window

    /// The window frame (centre line of the stroke).
    static let frame = CGRect(x: 130, y: 210, width: 764, height: 590)
    /// Outer corner radius.
    static let cornerRadius: CGFloat = 80
    /// The title-bar edge (y of the line under the traffic lights).
    static let titleBarY: CGFloat = 396
    /// Radius of the small turn where the title-bar edge meets the right side.
    static let titleBarTurn: CGFloat = 44

    // MARK: Traffic lights (three loops standing on the title-bar edge, shrinking left to right)

    /// x where each loop touches the title-bar edge, and its radius.
    static let loopFeet: [CGFloat] = [262, 432, 586]
    static let loopRadii: [CGFloat] = [54, 46, 38]

    // MARK: Cursor (on the blank page, where you'd start typing)

    static let cursorWidth: CGFloat = 54
    static let cursorHeight: CGFloat = 230
    /// Content area: inside the frame, below the title bar.
    static var pageRect: CGRect {
        CGRect(x: frame.minX, y: titleBarY, width: frame.width, height: frame.maxY - titleBarY)
    }

    static var cursorRect: CGRect { cursorRect(atX: 0) }

    /// The cursor, slid `atX` (0 = home position at the left of the page, 1 = right of the page). The loading
    /// indicator moves it across the page as if typing.
    static func cursorRect(atX travel: CGFloat) -> CGRect {
        let home: CGFloat = 278, far: CGFloat = 692
        let x = home + (far - home) * travel
        return CGRect(x: x, y: pageRect.midY - cursorHeight / 2 + 2, width: cursorWidth, height: cursorHeight)
    }

    static func cursorRect(small: Bool, atX travel: CGFloat = 0) -> CGRect {
        let r = cursorRect(atX: travel)
        return small ? r.insetBy(dx: -10, dy: -14) : r
    }

    // MARK: Line

    /// Points of the ink line, in pen order: title-bar edge with the three loops → right side → bottom →
    /// left side → top → back down the right side to the title bar.
    ///
    /// - Parameters:
    ///   - loopScale: per-loop radius multipliers (the loading wave / hero motion). Missing entries mean 1.
    ///   - jitter: optional offset for a hand-drawn "boil", given the point's position along the line (0…1).
    static func linePoints(loopScale: [CGFloat] = [], jitter: ((CGFloat) -> CGPoint)? = nil) -> [CGPoint] {
        var pen: [CGPoint] = [CGPoint(x: frame.minX, y: titleBarY)]
        pen.reserveCapacity(900)

        func line(to p: CGPoint) {
            let a = pen[pen.count - 1]
            let n = max(1, Int(hypot(p.x - a.x, p.y - a.y) / 6))
            for i in 1...n {
                let f = CGFloat(i) / CGFloat(n)
                pen.append(CGPoint(x: a.x + (p.x - a.x) * f, y: a.y + (p.y - a.y) * f))
            }
        }
        /// Arc around `c` from angle `a0` to `a1` (radians, y-down: 0 = right, π/2 = down).
        func arc(_ c: CGPoint, _ r: CGFloat, _ a0: CGFloat, _ a1: CGFloat) {
            let n = max(10, Int(abs(a1 - a0) * r / 5))
            for i in 1...n {
                let t = a0 + (a1 - a0) * CGFloat(i) / CGFloat(n)
                pen.append(CGPoint(x: c.x + r * cos(t), y: c.y + r * sin(t)))
            }
        }

        let y = titleBarY, l = frame.minX, r = frame.maxX, top = frame.minY, bottom = frame.maxY
        let k = cornerRadius, turn = titleBarTurn

        // Title-bar edge with the three loops: the pen runs right, swings up and fully around a circle
        // standing on the line (heading right at its foot), and carries on.
        for (i, foot) in loopFeet.enumerated() {
            let radius = loopRadii[i] * (i < loopScale.count ? loopScale[i] : 1)
            line(to: CGPoint(x: foot, y: y))
            arc(CGPoint(x: foot, y: y - radius), radius, .pi / 2, .pi / 2 - 2 * .pi)
        }
        line(to: CGPoint(x: r - turn, y: y))
        arc(CGPoint(x: r - turn, y: y + turn), turn, -.pi / 2, 0)
        // Right side, bottom, left side, top, and back down to the title bar.
        line(to: CGPoint(x: r, y: bottom - k))
        arc(CGPoint(x: r - k, y: bottom - k), k, 0, .pi / 2)
        line(to: CGPoint(x: l + k, y: bottom))
        arc(CGPoint(x: l + k, y: bottom - k), k, .pi / 2, .pi)
        line(to: CGPoint(x: l, y: top + k))
        arc(CGPoint(x: l + k, y: top + k), k, .pi, 1.5 * .pi)
        line(to: CGPoint(x: r - k, y: top))
        arc(CGPoint(x: r - k, y: top + k), k, -.pi / 2, 0)
        line(to: CGPoint(x: r, y: y + turn))

        if let jitter {
            let n = CGFloat(max(pen.count - 1, 1))
            for i in pen.indices {
                let j = jitter(CGFloat(i) / n)
                pen[i].x += j.x
                pen[i].y += j.y
            }
        }
        return pen
    }

    /// The ink line as a polyline path (simplified for compact SVG output when `tolerance > 0`).
    static func linePath(tolerance: CGFloat = 0) -> CGPath {
        var pts = linePoints()
        if tolerance > 0 { pts = simplify(pts, tolerance: tolerance) }
        let path = CGMutablePath()
        path.addLines(between: pts)
        return path
    }

    // MARK: Framing

    /// Bounds of the drawing (ink + cursor + shadow) on the canvas. Independent of animation, so the mark
    /// never shifts or rescales while it moves.
    static func drawingBounds(small: Bool) -> CGRect {
        let width = small ? smallStroke : stroke
        var bounds = frame.insetBy(dx: -width / 2, dy: -width / 2)
            .union(cursorRect(small: small, atX: 0)).union(cursorRect(small: small, atX: 1))
        if !small {
            bounds = bounds.union(bounds.offsetBy(dx: shadowOffset, dy: shadowOffset))
        }
        return bounds
    }

    /// Square around the drawing with `pad` units of air, centred on it.
    static func squareBox(small: Bool, pad: CGFloat) -> CGRect {
        let b = drawingBounds(small: small)
        let side = (max(b.width, b.height) + 2 * pad).rounded(.up)
        return CGRect(x: (b.midX - side / 2).rounded(), y: (b.midY - side / 2).rounded(), width: side, height: side)
    }

    // MARK: Helpers

    /// Ramer–Douglas–Peucker simplification.
    static func simplify(_ pts: [CGPoint], tolerance: CGFloat) -> [CGPoint] {
        guard pts.count > 2 else { return pts }
        let a = pts.first!, b = pts.last!
        let dx = b.x - a.x, dy = b.y - a.y
        let len = hypot(dx, dy)
        var maxDist: CGFloat = 0, index = 0
        for i in 1..<(pts.count - 1) {
            let d = len < 0.0001
                ? hypot(pts[i].x - a.x, pts[i].y - a.y)
                : abs(dy * pts[i].x - dx * pts[i].y + b.x * a.y - b.y * a.x) / len
            if d > maxDist { maxDist = d; index = i }
        }
        guard maxDist > tolerance else { return [a, b] }
        let left = simplify(Array(pts[...index]), tolerance: tolerance)
        let right = simplify(Array(pts[index...]), tolerance: tolerance)
        return left.dropLast() + right
    }
}

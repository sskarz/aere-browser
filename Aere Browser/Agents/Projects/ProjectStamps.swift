//
//  ProjectStamps.swift
//  Aere Browser
//
//  (Agents redesign PR 3, 2026-12-14) A project's icon: one of 12 hand-drawn stamps in Aere's ink, stuck on slightly
//  tilted like a sticker (a tinted, wobbly-edged square), in one of 6 colours; or a picture the person dropped in,
//  tilted the same way. Drawn with ScribblePen (seeded wobble: the same stamp looks the same on every redraw), in
//  flipped views (y grows downward), light and dark.
//

import AppKit
import SwiftUI

enum ProjectStampPainter {
    /// Draws `icon` filling `rect` (a square). `seed` varies the wobble and tilt a little between places.
    static func draw(_ icon: ProjectIcon, in rect: CGRect, ctx: CGContext, dark: Bool, seed: Int = 7, faded: Bool = false) {
        let side = min(rect.width, rect.height)
        let square = CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
        ctx.saveGState()
        if faded { ctx.setAlpha(0.55) }
        // Stuck on a little crooked: -7°…-3° (a sticker, not a tile).
        let tilt = (-5 + ScribblePen.jitter(seed, 9) * 2) * .pi / 180
        ctx.translateBy(x: square.midX, y: square.midY)
        ctx.rotate(by: tilt)
        ctx.translateBy(x: -square.midX, y: -square.midY)
        let card = square.insetBy(dx: side * 0.06, dy: side * 0.06)
        let radius = side * 0.24
        let wobble = max(0.25, side / 60)
        switch icon {
        case .stamp(let shape, let color):
            let ink = color.swatch.cgColor(dark: dark)
            ctx.addPath(ScribblePen.roughRoundedRect(card, radius: radius, seed: seed, wobble: wobble, outline: false).cgPath)
            ctx.setFillColor(color.swatch.resolved(dark: dark).withAlphaComponent(dark ? 0.24 : 0.14).cgColor)
            ctx.fillPath()
            ctx.addPath(ScribblePen.roughRoundedRect(card, radius: radius, seed: seed, wobble: wobble, outline: true).cgPath)
            ctx.setStrokeColor(ink)
            ctx.setLineWidth(max(1, side / 24))
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.strokePath()
            let art = card.insetBy(dx: card.width * 0.2, dy: card.height * 0.2)
            ctx.addPath(path(for: shape, in: art, seed: seed &+ shape.rawValue.count))
            ctx.setStrokeColor(ink)
            ctx.setLineWidth(max(1.1, side / 15))
            ctx.strokePath()
        case .picture(let data):
            let clip = ScribblePen.roughRoundedRect(card, radius: radius, seed: seed, wobble: wobble, outline: false).cgPath
            if let image = NSImage(data: data), let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                ctx.saveGState()
                ctx.addPath(clip)
                ctx.clip()
                // The picture is drawn upright in this flipped view.
                ctx.translateBy(x: 0, y: card.maxY + card.minY)
                ctx.scaleBy(x: 1, y: -1)
                let scale = max(card.width / CGFloat(cg.width), card.height / CGFloat(cg.height))
                let size = CGSize(width: CGFloat(cg.width) * scale, height: CGFloat(cg.height) * scale)
                ctx.draw(cg, in: CGRect(x: card.midX - size.width / 2, y: card.midY - size.height / 2, width: size.width, height: size.height))
                ctx.restoreGState()
            }
            ctx.addPath(ScribblePen.roughRoundedRect(card, radius: radius, seed: seed, wobble: wobble, outline: true).cgPath)
            ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
            ctx.setLineWidth(max(1, side / 24))
            ctx.setLineCap(.round)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    /// The stamp's drawing in `rect` (y down), as wobbly pen strokes.
    static func path(for shape: ProjectStamp, in rect: CGRect, seed: Int) -> CGPath {
        let out = CGMutablePath()
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height) }
        let wobble = max(0.15, rect.width / 70)
        var salt = 0
        /// A hand-drawn polyline through unit points (closed: back to the first).
        func line(_ points: [(CGFloat, CGFloat)], closed: Bool = false) {
            var list = points.map { p($0.0, $0.1) }
            if closed, let first = list.first { list.append(first) }
            var path = Path()
            var all: [CGPoint] = []
            for i in 0..<(list.count - 1) {
                salt += 1
                let pts = ScribblePen.linePoints(from: list[i], to: list[i + 1], seed: seed &+ salt, wobble: wobble, step: max(2, rect.width / 8))
                all += i == 0 ? pts : Array(pts.dropFirst())
            }
            ScribblePen.addCurve(&path, through: all)
            out.addPath(path.cgPath)
        }
        /// A smooth hand curve through unit points (a light tremor added).
        func curve(_ points: [(CGFloat, CGFloat)]) {
            salt += 1
            let list = points.enumerated().map { index, point in
                CGPoint(x: p(point.0, point.1).x + ScribblePen.jitter(seed &+ salt, index) * wobble * 0.6,
                        y: p(point.0, point.1).y + ScribblePen.jitter(seed &+ salt, index + 50) * wobble * 0.6)
            }
            out.addPath(ScribblePen.curve(through: list).cgPath)
        }
        func ring(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, turn: Double = 0.1) {
            salt += 1
            let box = CGRect(x: rect.minX + (cx - r) * rect.width, y: rect.minY + (cy - r) * rect.height,
                             width: 2 * r * rect.width, height: 2 * r * rect.height)
            out.addPath(ScribblePen.loop(in: box, seed: seed &+ salt, extraTurn: turn, tilt: 0, drift: 0.02, wobble: 0.02).cgPath)
        }
        switch shape {
        case .star:
            var points: [(CGFloat, CGFloat)] = []
            for i in 0..<10 {
                let angle = -Double.pi / 2 + Double(i) * .pi / 5
                let r: Double = i % 2 == 0 ? 0.5 : 0.21
                points.append((CGFloat(0.5 + r * cos(angle)), CGFloat(0.53 + r * sin(angle))))
            }
            line(points, closed: true)
        case .rocket:
            curve([(0.5, 0.0), (0.68, 0.22), (0.7, 0.62), (0.5, 0.7), (0.3, 0.62), (0.32, 0.22), (0.5, 0.0)])
            line([(0.32, 0.5), (0.12, 0.78), (0.32, 0.7)])
            line([(0.68, 0.5), (0.88, 0.78), (0.68, 0.7)])
            line([(0.42, 0.78), (0.5, 1.0), (0.58, 0.78)])
            ring(0.5, 0.33, 0.08, turn: 0.05)
        case .leaf:
            curve([(0.12, 0.88), (0.15, 0.45), (0.45, 0.12), (0.9, 0.08)])
            curve([(0.9, 0.08), (0.85, 0.55), (0.55, 0.85), (0.12, 0.88)])
            line([(0.12, 0.88), (0.62, 0.38)])
        case .bolt:
            line([(0.6, 0.0), (0.2, 0.55), (0.48, 0.55), (0.36, 1.0), (0.82, 0.4), (0.53, 0.4), (0.6, 0.0)])
        case .heart:
            curve([(0.5, 0.92), (0.12, 0.55), (0.08, 0.25), (0.28, 0.1), (0.5, 0.28)])
            curve([(0.5, 0.28), (0.72, 0.1), (0.92, 0.25), (0.88, 0.55), (0.5, 0.92)])
        case .flag:
            line([(0.16, 1.0), (0.16, 0.0)])
            curve([(0.16, 0.06), (0.4, -0.02), (0.6, 0.14), (0.88, 0.06)])
            line([(0.88, 0.06), (0.88, 0.52)])
            curve([(0.88, 0.52), (0.6, 0.6), (0.4, 0.44), (0.16, 0.52)])
        case .book:
            line([(0.5, 0.18), (0.5, 0.92)])
            curve([(0.5, 0.18), (0.3, 0.08), (0.04, 0.12)])
            line([(0.04, 0.12), (0.04, 0.84)])
            curve([(0.04, 0.84), (0.3, 0.8), (0.5, 0.92)])
            curve([(0.5, 0.18), (0.7, 0.08), (0.96, 0.12)])
            line([(0.96, 0.12), (0.96, 0.84)])
            curve([(0.96, 0.84), (0.7, 0.8), (0.5, 0.92)])
        case .pencil:
            line([(0.72, 0.04), (0.96, 0.28), (0.3, 0.94), (0.06, 0.94), (0.06, 0.7), (0.72, 0.04)])
            line([(0.06, 0.7), (0.3, 0.94)])
            line([(0.6, 0.16), (0.84, 0.4)])
        case .flask:
            line([(0.38, 0.0), (0.62, 0.0)])
            line([(0.42, 0.0), (0.42, 0.34), (0.08, 0.92), (0.92, 0.92), (0.58, 0.34), (0.58, 0.0)])
            curve([(0.22, 0.68), (0.4, 0.62), (0.6, 0.72), (0.78, 0.66)])
        case .globe:
            ring(0.5, 0.5, 0.46)
            curve([(0.05, 0.5), (0.3, 0.56), (0.7, 0.56), (0.95, 0.5)])
            curve([(0.5, 0.04), (0.3, 0.3), (0.3, 0.7), (0.5, 0.96)])
            curve([(0.5, 0.04), (0.7, 0.3), (0.7, 0.7), (0.5, 0.96)])
        case .moon:
            curve([(0.62, 0.02), (0.18, 0.18), (0.1, 0.62), (0.45, 0.94), (0.92, 0.78)])
            curve([(0.92, 0.78), (0.52, 0.72), (0.36, 0.4), (0.62, 0.02)])
        case .spiral:
            var points: [(CGFloat, CGFloat)] = []
            for i in 0...40 {
                let t = Double(i) / 40
                let angle = t * 2.6 * 2 * .pi
                let r = 0.04 + 0.44 * t
                points.append((CGFloat(0.5 + r * cos(angle)), CGFloat(0.5 + r * sin(angle))))
            }
            curve(points)
        }
        return out
    }
}

/// A project's icon as a view (the sidebar's rows, the sheet's preview).
final class ProjectIconView: FlippedDrawnView {
    var icon: ProjectIcon = .stamp(.star, .ink) { didSet { if icon != oldValue { needsDisplay = true } } }
    var seed = 7 { didSet { needsDisplay = true } }
    var faded = false { didSet { needsDisplay = true } }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ProjectStampPainter.draw(icon, in: bounds, ctx: ctx, dark: AereTheme.Swatch.isDark(effectiveAppearance), seed: seed, faded: faded)
    }
}

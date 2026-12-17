//
//  ProjectNoteFlight.swift
//  Aere Browser
//
//  (2026-12-16, project page like Claude Projects) A paper note that flies between a thread's row in the panel and its
//  line in the coordinator chat, in a gentle arc with a dotted ink trail. It only decorates: what it stands for is
//  already on screen for VoiceOver and tests, it takes no clicks, and it is never shown under Reduce Motion.
//

import AppKit

/// The small sheet of paper, as drawn on a line and in the air.
enum ProjectNoteGlyph {
    static let size = CGSize(width: 16, height: 12)

    /// A sheet with a folded corner around the origin, and its two written lines.
    static func paths(_ size: CGSize) -> (sheet: CGPath, writing: CGPath) {
        let rect = CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
        let fold = size.height * 0.3
        let sheet = CGMutablePath()
        sheet.addLines(between: [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX - fold, y: rect.minY),
                                 CGPoint(x: rect.maxX, y: rect.minY + fold), CGPoint(x: rect.maxX, y: rect.maxY),
                                 CGPoint(x: rect.minX, y: rect.maxY)])
        sheet.closeSubpath()
        let writing = CGMutablePath()
        writing.move(to: CGPoint(x: rect.minX + size.width * 0.22, y: -size.height * 0.08))
        writing.addLine(to: CGPoint(x: rect.maxX - size.width * 0.28, y: -size.height * 0.08))
        writing.move(to: CGPoint(x: rect.minX + size.width * 0.22, y: size.height * 0.2))
        writing.addLine(to: CGPoint(x: rect.maxX - size.width * 0.4, y: size.height * 0.2))
        return (sheet, writing)
    }

    static func draw(_ ctx: CGContext, center: CGPoint, dark: Bool) {
        let (sheet, writing) = paths(size)
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: -6 * .pi / 180)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
        ctx.setLineWidth(1.4)
        ctx.addPath(sheet)
        ctx.drawPath(using: .fillStroke)
        ctx.setLineWidth(1.1)
        ctx.addPath(writing)
        ctx.strokePath()
        ctx.restoreGState()
    }
}

/// Covers the project's page for as long as a note is in the air.
final class ProjectNoteFlightView: FlippedView {
    static let duration: TimeInterval = 0.75
    private static let dots = 9
    private static let trailLeaves: TimeInterval = 0.35
    /// Flights so far (tests).
    static var flown = 0

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// One note from `start` to `end` (in `host`), after `delay`. The view takes itself away.
    static func fly(in host: NSView, from start: CGPoint, to end: CGPoint, lift: CGFloat = 70, after delay: TimeInterval = 0) {
        flown += 1
        let view = ProjectNoteFlightView(frame: host.bounds)
        view.autoresizingMask = [.width, .height]
        view.wantsLayer = true
        view.setAccessibilityElement(false)
        host.addSubview(view, positioned: .above, relativeTo: nil)
        view.launch(from: start, to: end, lift: lift, after: delay)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay + duration + trailLeaves + 0.1) { view.removeFromSuperview() }
    }

    /// Slow, quick, slow; and the moment a given share of the way is done.
    static func ease(_ t: CGFloat) -> CGFloat { t < 0.5 ? 4 * t * t * t : 1 - pow(2 - 2 * t, 3) / 2 }
    static func moment(_ share: CGFloat) -> CGFloat { share < 0.5 ? cbrt(share / 4) : 1 - cbrt(2 * (1 - share)) / 2 }

    /// The arc: up over the straight line between the two, by `lift` above the higher end.
    static func arc(_ u: CGFloat, from a: CGPoint, to b: CGPoint, lift: CGFloat) -> CGPoint {
        let c = CGPoint(x: (a.x + b.x) / 2, y: min(a.y, b.y) - lift)
        let v = 1 - u
        return CGPoint(x: v * v * a.x + 2 * v * u * c.x + u * u * b.x, y: v * v * a.y + 2 * v * u * c.y + u * u * b.y)
    }

    private func launch(from start: CGPoint, to end: CGPoint, lift wanted: CGFloat, after delay: TimeInterval) {
        guard let layer else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let lift = min(wanted, max(0, min(start.y, end.y) * 2 - 24))  // (the arc's top is half way up to its lift)
        let begin = CACurrentMediaTime() + delay

        // The trail: each dot shows as the note passes, then fades.
        for index in 1...Self.dots {
            let share = CGFloat(index) / CGFloat(Self.dots + 1)
            let dot = CALayer()
            dot.bounds = CGRect(x: 0, y: 0, width: 4, height: 4)
            dot.cornerRadius = 2
            dot.position = Self.arc(share, from: start, to: end, lift: lift)
            dot.backgroundColor = AereTheme.Swatch.ink.cgColor(dark: dark)
            dot.opacity = 0
            let total = Self.duration + Self.trailLeaves
            let passed = Double(Self.moment(share)) * Self.duration / total
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, 0, 0.5, 0]
            fade.keyTimes = [0, NSNumber(value: passed), NSNumber(value: min(0.98, passed + 0.02)), 1]
            fade.beginTime = begin
            fade.duration = total
            dot.add(fade, forKey: "trail")
            layer.addSublayer(dot)
        }

        let note = CAShapeLayer()
        let (sheet, writing) = ProjectNoteGlyph.paths(CGSize(width: 20, height: 15))
        note.path = sheet
        note.fillColor = AereTheme.Swatch.card.cgColor(dark: dark)
        note.strokeColor = AereTheme.Swatch.ink.cgColor(dark: dark)
        note.lineWidth = 1.6
        note.lineJoin = .round
        let lines = CAShapeLayer()
        lines.path = writing
        lines.strokeColor = AereTheme.Swatch.inkSecondary.cgColor(dark: dark)
        lines.lineWidth = 1.2
        lines.lineCap = .round
        note.addSublayer(lines)
        note.opacity = 0
        note.position = end
        let steps = 40
        let shares = (0...steps).map { Self.ease(CGFloat($0) / CGFloat(steps)) }
        let move = CAKeyframeAnimation(keyPath: "position")
        move.values = shares.map { NSValue(point: Self.arc($0, from: start, to: end, lift: lift)) }
        let lean = CAKeyframeAnimation(keyPath: "transform")
        let way: CGFloat = end.x < start.x ? -1 : 1
        lean.values = shares.map { share in
            let up = sin(share * .pi)
            let grow = 1 + 0.25 * up
            return NSValue(caTransform3D: CATransform3DRotate(CATransform3DMakeScale(grow, grow, 1), way * 14 * .pi / 180 * up, 0, 0, 1))
        }
        let shown = CAKeyframeAnimation(keyPath: "opacity")
        shown.values = [0, 1, 1, 0]
        shown.keyTimes = [0, 0.08, 0.92, 1]
        let flight = CAAnimationGroup()
        flight.animations = [move, lean, shown]
        flight.duration = Self.duration
        flight.beginTime = begin
        note.add(flight, forKey: "flight")
        layer.addSublayer(note)
    }
}

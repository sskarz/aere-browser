//
//  OnboardingPainter.swift
//  Aere Browser
//
//  (M8) The drawing kit for onboarding's motion graphic: easing curves, and a small CoreGraphics painter that
//  draws Scribble pieces *partially* — an outline inked up to a fraction, a card whose checker shadow pops
//  out, text typed up to a fraction with the red caret leading, a line revealed left to right. Every piece is
//  a pure function of its progress, so any frame can be drawn for any time.
//
//  Units: the painter draws on the onboarding "stage" (1200 × 720, y-down) that the canvas scales to fit the
//  window; `unit` is screen points per stage unit, used to keep the checkerboard cell at 1.5 pt on screen.
//

import AppKit
import CoreGraphics
import SwiftUI

// MARK: - Easing

nonisolated enum OnboardingEase {
    static func clamp(_ x: Double) -> Double { min(1, max(0, x)) }

    /// Linear 0…1 progress of a segment.
    static func lin(_ t: Double, _ start: Double, _ duration: Double) -> Double { clamp((t - start) / duration) }

    /// Smoothstep segment.
    static func seg(_ t: Double, _ start: Double, _ duration: Double) -> Double {
        let x = lin(t, start, duration)
        return x * x * (3 - 2 * x)
    }

    /// Cubic ease-out segment.
    static func out(_ t: Double, _ start: Double, _ duration: Double) -> Double {
        let x = 1 - lin(t, start, duration)
        return 1 - x * x * x
    }

    /// The pen curve, `cubic-bezier(0.3, 0, 0.2, 1)`: accelerates quickly, lands softly.
    static func pen(_ x: Double) -> Double {
        let x = clamp(x)
        guard x > 0, x < 1 else { return x }
        // Solve bezierX(s) = x for s (Newton), then return bezierY(s).
        func bx(_ s: Double) -> Double { 3 * (1 - s) * (1 - s) * s * 0.3 + 3 * (1 - s) * s * s * 0.2 + s * s * s }
        func by(_ s: Double) -> Double { 3 * (1 - s) * s * s * 1 + s * s * s }
        func dbx(_ s: Double) -> Double { 3 * (1 - s) * (1 - s) * 0.3 + 6 * (1 - s) * s * (0.2 - 0.3) + 3 * s * s * (1 - 0.2) }
        var s = x
        for _ in 0..<8 {
            let d = dbx(s)
            guard abs(d) > 1e-6 else { break }
            s = min(1, max(0, s - (bx(s) - x) / d))
        }
        return by(s)
    }

    static func penSeg(_ t: Double, _ start: Double, _ duration: Double) -> Double { pen(lin(t, start, duration)) }

    /// A bouncy settle (Aere's "pop": overshoots about 15 % and lands by x = 1).
    static func spring(_ x: Double) -> Double {
        guard x > 0 else { return 0 }
        guard x < 1 else { return 1 }
        return 1 - exp(-6.2 * x) * cos(10.5 * x)
    }

    static func springSeg(_ t: Double, _ start: Double, _ duration: Double) -> Double { spring(lin(t, start, duration)) }

    static func lerp(_ a: CGFloat, _ b: CGFloat, _ p: Double) -> CGFloat { a + (b - a) * CGFloat(p) }

    static func lerp(_ a: CGPoint, _ b: CGPoint, _ p: Double) -> CGPoint { CGPoint(x: lerp(a.x, b.x, p), y: lerp(a.y, b.y, p)) }

    static func lerp(_ a: CGRect, _ b: CGRect, _ p: Double) -> CGRect {
        CGRect(x: lerp(a.minX, b.minX, p), y: lerp(a.minY, b.minY, p), width: lerp(a.width, b.width, p),
               height: lerp(a.height, b.height, p))
    }

    /// A rect scaled about `anchor` (pop-ins grow out of the thing that caused them).
    static func scale(_ rect: CGRect, _ s: Double, about anchor: CGPoint) -> CGRect {
        CGRect(x: anchor.x + (rect.minX - anchor.x) * CGFloat(s), y: anchor.y + (rect.minY - anchor.y) * CGFloat(s),
               width: rect.width * CGFloat(s), height: rect.height * CGFloat(s))
    }
}

// MARK: - Painter

struct OnboardingPainter {
    let ctx: CGContext
    let dark: Bool
    /// Screen points per stage unit.
    let unit: CGFloat
    /// Reduce Motion: carets don't blink, nothing boils.
    let still: Bool

    var ink: CGColor { AereTheme.Swatch.ink.cgColor(dark: dark) }
    var inkSecondary: CGColor { AereTheme.Swatch.inkSecondary.cgColor(dark: dark) }
    var inkFaint: CGColor { AereTheme.Swatch.inkFaint.cgColor(dark: dark) }
    var accent: CGColor { AereTheme.Swatch.accent.cgColor(dark: dark) }
    var card: CGColor { AereTheme.Swatch.card.cgColor(dark: dark) }
    var paper: CGColor { AereTheme.Swatch.paper.cgColor(dark: dark) }

    func nsColor(_ swatch: AereTheme.Swatch) -> NSColor { swatch.resolved(dark: dark) }

    // MARK: Strokes and fills

    func stroke(_ path: CGPath, width: CGFloat, color: CGColor? = nil) {
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setStrokeColor(color ?? ink)
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        ctx.restoreGState()
    }

    func fill(_ path: CGPath, color: CGColor) {
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setFillColor(color)
        ctx.fillPath()
        ctx.restoreGState()
    }

    /// `path` inked from its start up to `progress` (pen order).
    func ink(_ path: Path, _ progress: Double, width: CGFloat, color: CGColor? = nil) {
        guard progress > 0.001 else { return }
        let drawn = progress >= 0.999 ? path : path.trimmedPath(from: 0, to: progress)
        stroke(drawn.cgPath, width: width, color: color)
    }

    /// A hand-drawn line through `points`, inked up to `progress`.
    func ink(points: [CGPoint], _ progress: Double, width: CGFloat, color: CGColor? = nil) {
        ink(ScribblePen.curve(through: points), progress, width: width, color: color)
    }

    /// A wobbly straight line from `a` to `b`, inked up to `progress`.
    func line(_ a: CGPoint, _ b: CGPoint, seed: Int, progress: Double = 1, width: CGFloat = 2.2, wobble: CGFloat = 0.9,
              color: CGColor? = nil) {
        ink(points: ScribblePen.linePoints(from: a, to: b, seed: seed, wobble: wobble, step: 6), progress, width: width,
            color: color)
    }

    /// The 50 % checkerboard filling `area` (hard shadow), 1.5 pt cells on screen.
    func checker(_ area: CGPath) {
        ScribbleTexture.fillChecker(ctx, area: area, color: ink, cell: AereTheme.checkerCell / unit)
    }

    // MARK: Cards

    /// A Scribble card drawn on: the outline inks itself (0…0.7), the face fills (0.55) and the hard checker
    /// shadow pops out from under it with a bounce (0.55…1).
    func card(_ rect: CGRect, seed: Int, progress p: Double, radius: CGFloat = 14, face: CGColor? = nil,
              lineWidth: CGFloat = 2.2, shadow: CGFloat = 6, wobble: CGFloat = 1.0) {
        guard p > 0.001, rect.width > 2, rect.height > 2 else { return }
        let fillShape = ScribblePen.roughRoundedRect(rect, radius: radius, seed: seed, wobble: wobble, outline: false)
        let fillP = OnboardingEase.clamp((p - 0.55) / 0.45)
        if fillP > 0 {
            let offset = shadow * CGFloat(OnboardingEase.spring(fillP))
            if offset > 0.4 {
                var move = CGAffineTransform(translationX: offset, y: offset)
                if let shifted = fillShape.cgPath.copy(using: &move) { checker(shifted) }
            }
            fill(fillShape.cgPath, color: face ?? card)
        }
        let outline = ScribblePen.roughRoundedRect(rect, radius: radius, seed: seed, wobble: wobble, outline: true)
        ink(outline, OnboardingEase.clamp(p / 0.7), width: lineWidth)
    }

    /// A small inked box (tab icons, glyphs): too small for a rough outline, whose overshoot would curl.
    func box(_ rect: CGRect, radius: CGFloat = 2.5, width: CGFloat = 1.3, color: CGColor? = nil) {
        guard rect.width > 0.5, rect.height > 0.5 else { return }
        stroke(CGPath(roundedRect: rect, cornerWidth: min(radius, rect.width / 2), cornerHeight: min(radius, rect.height / 2),
                      transform: nil), width: width, color: color)
    }

    /// Hand-drawn circle loop inked up to `progress`.
    func loop(_ rect: CGRect, seed: Int, progress: Double, width: CGFloat = 2.6, color: CGColor? = nil) {
        ink(ScribblePen.loop(in: rect, seed: seed), progress, width: width, color: color)
    }

    /// Three short ink ticks bursting out from `origin` (Aere's pop), 0…1.
    func burst(at origin: CGPoint, reach: CGFloat, progress: Double, width: CGFloat = 2.6, angles: [Double] = [-60, -20, 25]) {
        guard progress > 0.001, progress < 0.999 else { return }
        let path = CGMutablePath()
        let travel = CGFloat(OnboardingEase.pen(progress))
        let shrink = CGFloat(1 - OnboardingEase.clamp((progress - 0.45) / 0.55))
        for degrees in angles {
            let a = degrees * .pi / 180
            let start = reach * (0.2 + 0.55 * travel)
            let end = start + reach * 0.45 * shrink
            guard end > start + 0.5 else { continue }
            path.move(to: CGPoint(x: origin.x + cos(a) * start, y: origin.y + sin(a) * start))
            path.addLine(to: CGPoint(x: origin.x + cos(a) * end, y: origin.y + sin(a) * end))
        }
        stroke(path, width: width)
    }

    // MARK: Text

    func font(title size: CGFloat, weight: NSFont.Weight = .bold) -> NSFont { AereTheme.nsTitleFont(size: size, weight: weight) }
    func font(body size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont { AereTheme.nsBodyFont(size: size, weight: weight) }

    func size(_ text: String, font: NSFont) -> CGSize {
        (text as NSString).size(withAttributes: [.font: font])
    }

    /// Draws the first `typed` fraction of `text` with its top-left at `origin`; returns the x where the caret
    /// goes (just after the last typed character).
    @discardableResult
    func type(_ text: String, font: NSFont, color: NSColor, at origin: CGPoint, typed: Double = 1) -> CGFloat {
        let characters = Array(text)
        let count = typed >= 1 ? characters.count : Int((Double(characters.count) * max(0, typed)).rounded(.down))
        let shown = String(characters.prefix(count))
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        if !shown.isEmpty { (shown as NSString).draw(at: origin, withAttributes: attributes) }
        return origin.x + (shown as NSString).size(withAttributes: attributes).width
    }

    /// `text` revealed left to right like a marker writing it (a clip that slides across), top-left at `origin`.
    @discardableResult
    func write(_ text: String, font: NSFont, color: NSColor, at origin: CGPoint, reveal: Double) -> CGFloat {
        guard reveal > 0.001 else { return origin.x }
        let size = self.size(text, font: font)
        let edge = origin.x + (size.width + font.pointSize * 0.25) * CGFloat(OnboardingEase.clamp(reveal))
        ctx.saveGState()
        ctx.clip(to: CGRect(x: origin.x - font.pointSize, y: origin.y - font.pointSize, width: edge - origin.x + font.pointSize,
                            height: size.height + font.pointSize * 2))
        (text as NSString).draw(at: origin, withAttributes: [.font: font, .foregroundColor: color])
        ctx.restoreGState()
        return min(edge, origin.x + size.width + 2)
    }

    /// The red text cursor: a solid bar beside text set in `font` whose top-left is at `top`.
    func caret(x: CGFloat, top: CGFloat, font: NSFont, visible: Bool = true) {
        guard visible else { return }
        let baseline = top + font.ascender
        let capTop = baseline - font.capHeight * 1.22
        let bottom = baseline + abs(font.descender) * 0.45
        let width = max(2.5, font.pointSize * 0.085)
        ctx.setFillColor(accent)
        ctx.fill(CGRect(x: x + font.pointSize * 0.06, y: capTop, width: width, height: bottom - capTop))
    }

    /// The caret's blink at `time` seconds after it came to rest (on 0.53 s, off 0.53 s); always on when still.
    func blinkOn(_ time: Double) -> Bool { still || Int(max(0, time) / 0.53) % 2 == 0 }

    // MARK: Pointer

    /// The demo pointer: a small hand-drawn arrow with its tip at `tip`.
    static func pointerPath(tip: CGPoint, scale: CGFloat) -> CGPath {
        let points: [(CGFloat, CGFloat)] = [(0, 0), (0, 18), (4.6, 13.8), (8, 21), (11, 19.8), (7.8, 12.8), (13.6, 12.8)]
        let path = CGMutablePath()
        path.addLines(between: points.map { CGPoint(x: tip.x + $0.0 * scale, y: tip.y + $0.1 * scale) })
        path.closeSubpath()
        return path
    }
}

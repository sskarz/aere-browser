//
//  AgentBrandLogos.swift
//  Aere Browser
//
//  (2026-12-12, Sanskar: "hand-drawn versions of these harness / model provider logos in our Aere design language, in
//  their own colours. Make sure they're accurate.") The logos of the coding agents and the services they sign in to,
//  drawn the Aere way: each company's own mark (traced from its published logo, 24 × 24 units, absolute M / L / C / Z
//  only) is filled in its own colour a touch off its line, like a marker that missed, and outlined in ink with a
//  gentle wobble, so it reads as a sketch of the real thing rather than a new logo. Marks that are ink themselves
//  (GitHub Copilot, OpenCode, OpenAI) are just drawn in ink with the wobble.
//
//    `AgentBrandLogo.draw(_:in:ctx:dark:)` draws one into a rect (any size; the outline goes below 22 pt).
//    `AgentBrandLogoView` is an NSView that shows one (Settings rows, onboarding cards, the Agent pane).
//
//  The lines and colors themselves are in AereAgentKit (`AgentBrandMark`), which Aere Agents on an iPhone has too.
//
//  The marks are the companies' trademarks, shown only to name their own products (TRADEMARKS.md).
//

import AereAgentKit
import AppKit
import CoreGraphics
import Foundation

nonisolated enum AgentBrandLogo: String, CaseIterable, Sendable {
    case claude, codex, antigravity, copilot, opencode, openai

    /// The mark for each coding agent Aere works with.
    static func forAgent(_ name: String) -> AgentBrandLogo? { AgentBrandMark.forAgent(name).flatMap { Self(rawValue: $0.rawValue) } }

    /// Its lines and its color. (The same names in both.)
    private var mark: AgentBrandMark { AgentBrandMark(rawValue: rawValue) ?? .claude }
    var paint: AgentBrandMark.Paint { mark.paint }
    var pathData: String { mark.pathData }

    // MARK: Path

    /// The mark as a path in `rect`, every point nudged by a smooth hand wobble (`seed` picks the wobble; `amount` in
    /// mark units).
    func path(in rect: CGRect, seed: Int, amount: CGFloat = 0.22) -> CGPath { Self.path(of: pathData, in: rect, seed: seed, amount: amount) }

    /// The same for any drawing of 24 × 24 made of M, L, C and Z.
    static func path(of drawing: String, in rect: CGRect, seed: Int, amount: CGFloat = 0.22) -> CGPath {
        guard ScribblePen.isFiniteRect(rect) else { return CGMutablePath() }
        let scale = min(rect.width, rect.height) / 24
        let origin = CGPoint(x: rect.midX - 12 * scale, y: rect.midY - 12 * scale)
        let s = CGFloat(seed)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let dx = amount * sin(y * 0.9 + s * 1.7) + amount * 0.5 * sin(x * 2.3 + s)
            let dy = amount * cos(x * 0.8 + s * 2.1) + amount * 0.5 * cos(y * 2.1 + s * 0.7)
            return CGPoint(x: origin.x + (x + dx) * scale, y: origin.y + (y + dy) * scale)
        }
        let path = CGMutablePath()
        var command: Character = "M"
        var numbers: [CGFloat] = []
        func flush() {
            let arity: Int = switch command { case "M", "L": 2; case "C": 6; default: 0 }
            guard arity > 0 else { return }
            var i = 0
            while i + arity <= numbers.count {
                let n = numbers[i..<(i + arity)].map { $0 }
                switch command {
                case "M":
                    path.move(to: point(n[0], n[1]))
                    command = "L"   // Pairs after a move are lines.
                case "L": path.addLine(to: point(n[0], n[1]))
                default: path.addCurve(to: point(n[4], n[5]), control1: point(n[0], n[1]), control2: point(n[2], n[3]))
                }
                i += arity
            }
            numbers = []
        }
        var token = ""
        func endNumber() {
            if let value = Double(token) { numbers.append(CGFloat(value)) }
            token = ""
        }
        for ch in drawing {
            switch ch {
            case "M", "L", "C", "Z":
                endNumber()
                flush()
                if ch == "Z" { path.closeSubpath() }
                command = ch
            case "-":
                endNumber()
                token = "-"
            case " ", ",":
                endNumber()
            case ".":
                // "0.5.25" is two numbers.
                if token.contains(".") { endNumber() }
                token.append(ch)
            default:
                token.append(ch)
            }
        }
        endNumber()
        flush()
        return path
    }

    // MARK: Drawing

    /// Draws the mark in `rect` (y down: call it in a flipped view or with a flipped context).
    func draw(in rect: CGRect, ctx: CGContext, dark: Bool) {
        let size = min(rect.width, rect.height)
        let seed = AereTheme.seed(for: "aere.logo.\(rawValue)")
        let ink = AereTheme.Swatch.ink.cgColor(dark: dark)
        // The fill, a touch down and right of the line, like a marker that missed it.
        let nudge = size * 0.03
        let fill = path(in: rect.offsetBy(dx: nudge, dy: nudge), seed: seed &+ 3)
        ctx.saveGState()
        ctx.addPath(fill)
        switch paint {
        case .color(let hex):
            ctx.setFillColor(Self.color(hex))
            ctx.fillPath(using: .evenOdd)
        case .ink:
            ctx.setFillColor(ink)
            ctx.fillPath(using: .evenOdd)
        case .gradient(let stops, let from, let to):
            ctx.clip(using: .evenOdd)
            let scale = size / 24
            let origin = CGPoint(x: rect.midX - 12 * scale + nudge, y: rect.midY - 12 * scale + nudge)
            let colors = stops.map { Self.color($0.1) } as CFArray
            var locations = stops.map(\.0)
            if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: &locations) {
                ctx.drawLinearGradient(gradient, start: CGPoint(x: origin.x + from.x * scale, y: origin.y + from.y * scale),
                                       end: CGPoint(x: origin.x + to.x * scale, y: origin.y + to.y * scale),
                                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
        }
        ctx.restoreGState()
        // The ink line, on its own wobble (coloured marks only; small ones stay a clean fill).
        if case .ink = paint { return }
        guard size >= 22 else { return }
        ctx.saveGState()
        ctx.addPath(path(in: rect, seed: seed &+ 7))
        ctx.setStrokeColor(ink)
        ctx.setLineWidth(max(1, size / 34))
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.strokePath()
        ctx.restoreGState()
    }

    static func color(_ hex: UInt32) -> CGColor {
        CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// Shows one agent logo (`aere.logo.<name>` when given an identifier).
final class AgentBrandLogoView: NSView {
    var logo: AgentBrandLogo? {
        didSet {
            guard logo != oldValue else { return }
            needsDisplay = true
            isHidden = logo == nil
            superview?.needsLayout = true
        }
    }

    init(logo: AgentBrandLogo?, size: CGFloat = 24) {
        self.logo = logo
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        isHidden = logo == nil
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { frame.size }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let logo, let ctx = NSGraphicsContext.current?.cgContext else { return }
        logo.draw(in: bounds.insetBy(dx: 1, dy: 1), ctx: ctx, dark: AereTheme.Swatch.isDark(effectiveAppearance))
    }
}

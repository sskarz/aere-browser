//
//  CuePeek.swift
//  Aere Browser
//
//  (2026-12-24, docs/features/cue-mascot.md) "Peek": Cue looks over the edge of a line, as on the Aere Agents icon. It is the
//  mark of Aere's agents: the sidebar's Agents button, the Ask button by a selection on a page (`CuePeek.svg`), and in one
//  color the row of an agent's chat (`ScribbleGlyph.agent`).
//
//    at rest          his eyes show over the edge
//    pointer over it  he comes up, blinks and looks at the pointer
//    pressed          he ducks and is squashed
//    selected         he is up, and red ink runs along the edge
//    agents at work   the red pen goes along the edge and back, and his eyes go with it
//    needs you        he is up with a red "!", and knocks once
//    done             he turns over: happy eyes and a red check, for a moment
//

import AppKit
import QuartzCore

enum CuePeek {
    /// What he is drawn in, and where: the middle of his card, the edge that hides the rest of him.
    static let box = CGSize(width: 34, height: 28)
    static let scale: CGFloat = 0.265
    static let x: CGFloat = 17
    static let edgeY: CGFloat = 24.2
    static let lineWidth: CGFloat = 1.5
    static let inkWidth: CGFloat = 2
    /// How much of him shows.
    static let resting: CGFloat = 16.6, raised: CGFloat = 20.4, ducked: CGFloat = 12.5, standing: CGFloat = 21.5
    static let restingTilt: CGFloat = -6, raisedTilt: CGFloat = 4

    /// The edge he looks over, and the red ink on it.
    static var edge: CGPath { curve(24.7, 24.2, 25.1, 24.4) }
    static var ink: CGPath { curve(24.9, 24.3, 25.3, 24.4) }

    private static func curve(_ y0: CGFloat, _ y1: CGFloat, _ y2: CGFloat, _ y3: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 4, y: y0))
        path.addCurve(to: CGPoint(x: 30, y: y3), control1: CGPoint(x: 11, y: y1), control2: CGPoint(x: 20, y: y2))
        return path
    }

    /// Him at rest, for a button in a page: the same lines, with classes for the page's style sheet (`cue` comes up under the
    /// pointer; `face`, `ink` and `tip` have the colors). Double quotes only: it sits in a single-quoted JavaScript string.
    static var svg: String {
        func n(_ value: CGFloat) -> String { String(format: "%.2f", Double(value)) }
        func path(_ path: CGPath, _ rest: String) -> String { "<path d=\"\(ScribbleGlyph.svgPathData(path))\" \(rest)/>" }
        let card = path(CueArt.card, "class=\"face\"")
            + path(CueArt.rule, "class=\"tip\" fill=\"none\" stroke-width=\"\(n(CueArt.ruleWidth))\"")
            + path(CueArt.card, "class=\"ink\" fill=\"none\" stroke-width=\"\(n(CueArt.outline))\"")
        let eyes = [-CueArt.eyeX, CueArt.eyeX].map { x in
            "<ellipse class=\"eye\" cx=\"\(n(x))\" cy=\"\(n(CueArt.eyeY))\" rx=\"\(n(CueArt.eye.width))\" ry=\"\(n(CueArt.eye.height))\"/>"
                + "<circle class=\"face\" cx=\"\(n(x + CueArt.glintAt.x))\" cy=\"\(n(CueArt.eyeY + CueArt.glintAt.y))\" r=\"\(n(CueArt.glint))\"/>"
        }.joined()
        // (The inner svg cuts him off at the edge: a clip path would need a link inside the page.)
        return "<svg class=\"peek\" viewBox=\"4 2 26 24\" aria-hidden=\"true\" width=\"20\" height=\"18.5\">"
            + "<svg x=\"0\" y=\"0\" width=\"34\" height=\"\(n(edgeY))\" viewBox=\"0 0 34 \(n(edgeY))\"><g class=\"cue\">"
            + "<g transform=\"translate(\(n(x)) \(n(edgeY - resting))) scale(\(String(format: "%.3f", Double(scale)))) "
            + "rotate(\(n(restingTilt)) 0 \(n(CueArt.pivotY)))\">\(card)\(eyes)</g></g></svg>"
            + path(edge, "class=\"ink\" fill=\"none\" stroke-width=\"\(n(lineWidth))\" stroke-linecap=\"round\"") + "</svg>"
    }
}

/// The Agents button's picture (`AgentPaneButton`).
final class CueButtonView: CueStageView {
    /// What the agents are doing.
    enum Agents: String { case resting, working, needYou = "need you" }

    var agents = Agents.resting {
        didSet {
            guard agents != oldValue else { return }
            pose()
            if agents == .needYou { figure.play.perform(.knocks) }
        }
    }
    var isHovered = false {
        didSet {
            guard isHovered != oldValue else { return }
            pose()
            if isHovered { figure.blink() }
        }
    }
    var isPressed = false { didSet { if isPressed != oldValue { pose() } } }
    var isSelected = false {
        didSet {
            guard isSelected != oldValue else { return }
            pose()
            figure.blink()
        }
    }
    var isEnabled = true { didSet { if isEnabled != oldValue { alphaValue = isEnabled ? 1 : 0.4 } } }
    /// Something is done: he is happy until this is over.
    private(set) var isHappy = false
    private var happyEnd: DispatchWorkItem?
    static let happyLength: TimeInterval = 2.4

    private let edge = ToastMotion.shapeLayer(stroke: nil, width: CuePeek.lineWidth)
    private let ink = ToastMotion.shapeLayer(stroke: nil, width: CuePeek.inkWidth)
    private let pen = ToastMotion.shapeLayer(stroke: nil, width: CuePeek.inkWidth)
    private var pointerArea: NSTrackingArea?

    init() {
        super.init(castsShadow: false)
        figure.cut(at: 0)
        for layer in [edge, ink, pen] { figure.stage.addSublayer(layer) }
        edge.path = CuePeek.edge
        ink.path = CuePeek.ink
        let along = CGMutablePath()
        along.move(to: CGPoint(x: 4, y: 24.6))
        along.addLine(to: CGPoint(x: 30, y: 24.6))
        pen.path = along
        figure.stand(at: CGPoint(x: CuePeek.x, y: CuePeek.edgeY), scale: CuePeek.scale, feel: nil)
        figure.rise(to: CuePeek.resting, feel: nil)
        figure.set(ink, "strokeEnd", to: 0)
        figure.set(ink, "opacity", to: 0)
        figure.set(pen, "opacity", to: 0)
        holdPen()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        color()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        color()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        color()
    }

    override func updateMotion() {
        super.updateMotion()
        guard figure.mayLoop else { return stopPen() }
        if agents == .working { runPen() }
    }

    private func color() {
        let dark = AereTheme.Swatch.isDark(effectiveAppearance), pixels = window?.backingScaleFactor ?? 2
        edge.strokeColor = AereTheme.Swatch.ink.cgColor(dark: dark)
        for shape in [ink, pen] { shape.strokeColor = AereTheme.Swatch.accent.cgColor(dark: dark) }
        for shape in [edge, ink, pen] { shape.contentsScale = pixels }
    }

    // MARK: Poses

    /// An agent finished what it was asked.
    func celebrate() {
        happyEnd?.cancel()
        isHappy = true
        pose()
        if !isPressed, agents != .needYou { figure.play.perform(.finishes(isBig: false)) }
        let end = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.isHappy = false
                self?.pose()
            }
        }
        happyEnd = end
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.happyLength, execute: end)
    }

    private func pose() {
        figure.fadeIfReduced()
        let works = agents == .working, asks = agents == .needYou, done = isHappy && !asks
        let isUp = isSelected || asks || done
        figure.rise(to: isPressed ? CuePeek.ducked : isUp ? CuePeek.standing + (isHovered ? 1.2 : 0) : isHovered || works ? CuePeek.raised : CuePeek.resting)
        figure.show(.init(eyes: done ? .happy : .open, tilt: isPressed ? 0 : isUp || works ? -2 : isHovered ? CuePeek.raisedTilt : CuePeek.restingTilt,
                          squash: isPressed ? 0.78 : 1, isStamped: done, mark: asks ? .bang : nil))
        // (At work the red ink is the pen's.)
        let inked: CGFloat = isSelected && !works ? 1 : 0
        figure.set(ink, "strokeEnd", to: inked, .quiet)
        figure.set(ink, "opacity", to: inked, .quiet)
        figure.set(pen, "opacity", to: works ? 1 : 0, .quiet)
        if works { runPen() } else { restPen() }
        // His eyes go with the pen, or with the pointer while it is over him.
        let follows = works && !isHovered && !done
        figure.loop = follows ? .followPen : nil
        if !follows, !isHovered { figure.look(0, 0) }
    }

    // MARK: The pen

    private static let penKeys = ["strokeStart", "strokeEnd"]
    var isPenRunning: Bool { pen.animation(forKey: Self.penKeys[0]) != nil }

    /// The pen's stroke `wave` of the way (-1 to 1), its tail where it was a moment ago.
    private static func stroke(at wave: CGFloat, tail: CGFloat) -> (start: CGFloat, end: CGFloat) {
        func along(_ x: CGFloat) -> CGFloat { min(1, max(0, (CuePeek.x + 11.5 * x - 4) / 26)) }
        return (min(along(wave), along(tail)) - 0.02, max(along(wave), along(tail)) + 0.02)
    }

    /// Where the pen lies when it doesn't move.
    private func holdPen() {
        let still = Self.stroke(at: 0.55, tail: -0.2)
        (pen.strokeStart, pen.strokeEnd) = (still.start, still.end)
    }

    private func runPen() {
        penRest?.cancel()
        guard figure.mayLoop, !isPenRunning else { return }
        let strokes = (0...96).map { step -> (start: CGFloat, end: CGFloat) in
            let t = Double(step) / 96 * 2 * .pi
            return Self.stroke(at: CGFloat(sin(t)), tail: CGFloat(sin(t - 0.75)))
        }
        for (key, values) in zip(Self.penKeys, [strokes.map(\.start), strokes.map(\.end)]) {
            let run = CueLayers.keys(key, values, CueLayers.penPeriod)
            CueLayers.repeats(run)
            run.timeOffset = CueLayers.penOffset
            pen.add(run, forKey: key)
        }
    }

    private func stopPen() { Self.penKeys.forEach(pen.removeAnimation(forKey:)) }

    private var penRest: DispatchWorkItem?

    /// The pen stops once it is out of sight.
    private func restPen() {
        guard isPenRunning else { return }
        let rest = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.agents != .working else { return }
                self.stopPen()
            }
        }
        penRest?.cancel()
        penRest = rest
        DispatchQueue.main.asyncAfter(deadline: .now() + InkSettle.T.quietLength, execute: rest)
    }

    // MARK: The pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if pointerArea == nil {
            let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
            addTrackingArea(area)
            pointerArea = area
        }
    }

    override func mouseMoved(with event: NSEvent) {
        guard isHovered, figure.canMove else { return }
        figure.look(at: convert(event.locationInWindow, from: nil))
    }
}

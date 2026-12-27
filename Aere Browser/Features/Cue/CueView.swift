//
//  CueView.swift
//  Aere Browser
//
//  (2026-12-18) Cue, Aere's voice helper, drawn at the page card's bottom-left corner. Beside him a paper bubble shows the
//  words as they are heard, then what he did. (2026-12-24) He is the Cue of the agents now, whole (`CueFigure`): until then
//  he was a wider card of his own.
//    resting    eyes closed, a slow sway (still under Reduce Motion and tests)
//    listening  eyes open, sound comes to him and the words he hears scribble onto his card
//    thinking   eyes look up, the card turns round
//    done       happy eyes and a red check stamp; the bubble says what it did
//    confused / failed  tilted, one eye larger than the other, a red "?"; the bubble says why
//    `aere.cue`        the mascot (a button: click to talk / stop); accessibility value = the state code
//    `aere.cue.line`   the bubble's text
//

import AppKit
import QuartzCore

final class CueView: NSView {
    static let mascotSize: CGFloat = 44
    static let bubbleMaxWidth: CGFloat = 340
    static let height: CGFloat = 52

    var onClick: (() -> Void)?
    private(set) var state: CueState = .off

    private let mascot = CueMascotView()
    private let bubble = NSView()
    let lineLabel = ScribbleLabels.body("", size: 13, swatch: .ink, weight: .medium)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isHidden = true
        ScribbleLabels.identify(mascot, "aere.cue", label: "Cue")
        mascot.setAccessibilityElement(true)
        mascot.setAccessibilityRole(.button)
        mascot.setAccessibilityHelp("Hold Control and Option, or click, to talk to Aere")
        mascot.onPress = { [weak self] in self?.onClick?() }
        ScribbleLabels.identify(lineLabel, "aere.cue.line")
        lineLabel.setAccessibilityElement(true)
        bubble.wantsLayer = true
        bubble.layer?.cornerRadius = 10
        bubble.layer?.borderWidth = 1.5
        bubble.isHidden = true
        bubble.addSubview(lineLabel)
        addSubview(bubble)
        addSubview(mascot)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    /// The width it needs: the mascot, plus the bubble while it has words. `layout()` gives the bubble everything after
    /// the mascot and its 10 pt gap but 2 pt, and the words its width less 12 pt a side, so all of that is added here
    /// (without the 2 pt every line was cut short: "Pressed “Sign…", play-test 2026-12-18).
    func preferredWidth(maxWidth: CGFloat) -> CGFloat {
        guard !bubble.isHidden else { return Self.mascotSize + 4 }
        let text = min(Self.bubbleMaxWidth, ceil(lineLabel.intrinsicContentSize.width))
        return min(maxWidth, Self.mascotSize + 10 + text + 24 + 2)
    }

    /// A new width from the window (the words changed) lays the bubble out again at once.
    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { needsLayout = true }
    }

    func show(_ new: CueState) {
        state = new
        let oldWidth = isHidden ? -1 : preferredWidth(maxWidth: .greatestFiniteMagnitude)
        isHidden = new == .off
        mascot.pose = CueMascotView.Pose(new)
        mascot.setAccessibilityValue(new.code)
        lineLabel.stringValue = new.line
        bubble.isHidden = new.line.isEmpty
        needsLayout = true
        // The window lays Cue out again only when its width changes (not for every word heard).
        let newWidth = isHidden ? -1 : preferredWidth(maxWidth: .greatestFiniteMagnitude)
        if newWidth != oldWidth { superview?.needsLayout = true }
    }

    override func layout() {
        super.layout()
        let size = Self.mascotSize
        mascot.frame = NSRect(x: 0, y: bounds.height - size, width: size, height: size)
        let bubbleX = size + 10
        let bubbleHeight: CGFloat = 30
        bubble.frame = NSRect(x: bubbleX, y: bounds.height - size / 2 - bubbleHeight / 2,
                              width: max(0, bounds.width - bubbleX - 2), height: bubbleHeight)
        lineLabel.frame = NSRect(x: 12, y: (bubbleHeight - 18) / 2, width: max(0, bubble.frame.width - 24), height: 18)
        updateColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        bubble.layer?.backgroundColor = AereTheme.Swatch.card.cgColor(dark: dark)
        bubble.layer?.borderColor = AereTheme.Swatch.ink.cgColor(dark: dark)
    }

    /// Only the mascot and the bubble take clicks; the rest of the frame lets them through to the page.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

/// Cue himself, whole: the card with eyes that the agents have too (`CueFigure`, docs/features/cue-mascot.md).
final class CueMascotView: CueStageView {
    enum Pose: Equatable {
        case resting, listening, thinking, happy, puzzled

        init(_ state: CueState) {
            switch state {
            case .off, .resting: self = .resting
            case .listening, .asking: self = .listening
            case .thinking: self = .thinking
            case .done: self = .happy
            case .confused, .failed: self = .puzzled
            }
        }

        var face: CueFigure.Face {
            switch self {
            case .resting: .init(eyes: .shut, tilt: -4)
            case .listening: .init(tilt: -2, hasWords: true, hears: true)
            case .thinking: .init(tilt: 0)
            case .happy: .init(eyes: .happy, tilt: -4, isStamped: true)
            case .puzzled: .init(eyes: .puzzled, tilt: 6, mark: .question)
            }
        }

        var loop: CueFigure.Loop? {
            switch self {
            case .resting: .sway
            case .listening: .hear
            case .thinking: .turn
            case .happy, .puzzled: nil
            }
        }
    }

    private static let scale: CGFloat = 0.42

    var onPress: (() -> Void)?
    var pose: Pose = .resting {
        didSet { if pose != oldValue { take(animated: true) } }
    }

    /// In a box of 44 points.
    init(frame: NSRect = .zero) {
        super.init(castsShadow: false)
        self.frame = frame
        figure.stand(at: CGPoint(x: 20, y: 42.5), scale: Self.scale, feel: nil)
        figure.rise(to: CueArt.size.height * Self.scale, feel: nil)
        take(animated: false)
        // (Unlike the others he is a button.)
        setAccessibilityHidden(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func take(animated: Bool) {
        figure.loop = nil
        figure.show(pose.face, animated: animated)
        pose == .thinking ? figure.look(0.4, -0.7, animated: animated) : figure.look(0, 0, animated: animated)
        figure.loop = pose.loop
    }

    override func hitTest(_ point: NSPoint) -> NSView? { !isHidden && frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onPress?() }
    override func menu(for event: NSEvent) -> NSMenu? { AereTips.menu() }
    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }
}

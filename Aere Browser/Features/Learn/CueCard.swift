//
//  CueCard.swift
//  Aere Browser
//
//  (Learn Aere, docs/features/learn-aere.md) Cue's card: a small index card that teaches one thing. One red ink line circles
//  what the card is about, runs to the card and becomes its red rule; the card tips in; Cue looks over its top at the thing.
//  When the person has done it, Cue hops and a red stamp lands on the card.
//
//  The card never takes the keyboard and nothing waits for its motion: its buttons work from the first moment. Everything is
//  in one layer over the window (`CueCardLayer`) that lets every click through except those on the card.
//    `aere.cueCard`          the card (its value: what it says)
//    `aere.cueCard.go` / `.other` / `.close`
//

import AppKit
import QuartzCore

/// What a card says.
struct CueCard: Equatable {
    /// The red pips of a walk: how many steps there are and which one this is (past the last: all done).
    struct Pips: Equatable {
        var count: Int
        var now: Int
    }

    var title: String
    var text: String
    /// Keys as a shortcut shows them ("⇧⌘2", "⇧ click").
    var keys = ""
    var button: String?
    var other: String?
    var pips: Pips?

    /// The caps of a shortcut: one for each modifier and one for the rest ("⇧⌘2" → ⇧, ⌘, 2; "⌃⌥ hold" → ⌃, ⌥, hold).
    static func caps(_ keys: String) -> [String] {
        var caps: [String] = [], rest = ""
        for character in keys {
            if "⌃⌥⇧⌘".contains(character) {
                caps.append(String(character))
            } else if character == " " {
                if !rest.isEmpty { caps.append(rest) }
                rest = ""
            } else {
                rest.append(character)
            }
        }
        return rest.isEmpty ? caps : caps + [rest]
    }

    /// A shortcut in words, for VoiceOver ("Shift Command 2").
    static func spoken(_ keys: String) -> String {
        let names = ["⌃": "Control", "⌥": "Option", "⇧": "Shift", "⌘": "Command", "⇥": "Tab"]
        return caps(keys).map { names[$0] ?? $0 }.joined(separator: " ")
    }
}

// MARK: - The red line

/// The line from the thing to the card, y down.
enum CueInk {
    /// Where the card's red rule is under its top edge.
    static let ruleY: CGFloat = 39

    /// Circles `target` once and a bit, then runs into the rule of a card at `card` and along it. Without a target: the rule.
    static func path(target: CGRect?, card: CGRect) -> CGPath {
        let path = CGMutablePath(), y = card.minY + ruleY
        let isLeft = target.map { $0.midX < card.midX } ?? true
        let near = isLeft ? card.minX : card.maxX, far = isLeft ? card.maxX : card.minX, sign: CGFloat = isLeft ? 1 : -1
        func rule() {
            path.addLine(to: CGPoint(x: near + sign * card.width * 0.33, y: y - 1))
            path.addLine(to: CGPoint(x: near + sign * card.width * 0.66, y: y + 0.8))
            path.addLine(to: CGPoint(x: far, y: y - 0.4))
        }
        guard let target else {
            path.move(to: CGPoint(x: near, y: y))
            rule()
            return path
        }
        let points = loop(around: target, from: CGPoint(x: near, y: y))
        path.addLines(between: points)
        let end = points[points.count - 1], before = points[points.count - 3]
        let step = max(hypot(end.x - before.x, end.y - before.y), 0.001), reach = min(70, hypot(near - end.x, y - end.y) * 0.5)
        path.addCurve(to: CGPoint(x: near, y: y),
                      control1: CGPoint(x: end.x + (end.x - before.x) / step * reach * 0.6, y: end.y + (end.y - before.y) / step * reach * 0.6),
                      control2: CGPoint(x: near - sign * reach, y: y))
        rule()
        return path
    }

    /// A hand's loop round `target`, ending on the side the card is on.
    static func loop(around target: CGRect, from card: CGPoint) -> [CGPoint] {
        let rx = target.width / 2 + 7, ry = target.height / 2 + 6
        let start = atan2((card.y - target.midY) / ry, (card.x - target.midX) / rx) - 0.5, sweep = 2 * CGFloat.pi + 0.42
        return (0...64).map { index in
            let part = CGFloat(index) / 64, angle = start + part * sweep, reach = 1 + 0.05 * part + 0.012 * sin(part * 19)
            func bend(_ value: CGFloat) -> CGFloat { (value < 0 ? -1 : 1) * sqrt(abs(value)) }
            return CGPoint(x: target.midX + bend(cos(angle)) * rx * reach, y: target.midY + bend(sin(angle)) * ry * reach)
        }
    }

    /// Where a card of `size` goes for `target` in a window of `bounds`: beside it where there is more room, a little lower
    /// so the line has somewhere to run; for something in the sidebar on the page, so the sidebar's other things stay in sight;
    /// with no target (or no room) over the page.
    static func place(_ size: CGSize, target: CGRect?, page: CGRect, in bounds: CGRect) -> CGRect {
        let gap: CGFloat = 62, edge: CGFloat = 14, top: CGFloat = 50
        func clamped(_ x: CGFloat, _ y: CGFloat) -> CGRect {
            CGRect(x: min(max(edge, x), max(edge, bounds.width - size.width - edge)).rounded(),
                   y: min(max(top, y), max(top, bounds.height - size.height - 26)).rounded(), width: size.width, height: size.height)
        }
        let middle = CGPoint(x: page.midX - size.width / 2, y: page.minY + max(46, (page.height - size.height) * 0.42))
        guard let target else { return clamped(middle.x, middle.y) }
        let right = bounds.width - target.maxX - gap - edge, left = target.minX - gap - edge
        let inset: CGFloat = 40, y = target.midY + 58 - ruleY
        if target.maxX <= page.minX, page.minX + inset + size.width + edge <= bounds.width {
            return clamped(max(target.maxX + gap, page.minX + inset), y)
        }
        if target.minX >= page.maxX, page.maxX - inset - size.width >= edge {
            return clamped(min(target.minX - gap, page.maxX - inset) - size.width, y)
        }
        if max(left, right) >= size.width {
            return clamped(right >= left ? target.maxX + gap : target.minX - gap - size.width, y)
        }
        // Something as wide as the window: under it, or over it.
        let under = target.maxY + gap
        return clamped(middle.x, under + size.height + 26 <= bounds.height ? under : target.minY - gap - size.height)
    }
}

// MARK: - Keys

/// A shortcut drawn as keys.
final class KeyCapsView: FlippedDrawnView {
    var keys = "" {
        didSet {
            guard keys != oldValue else { return }
            caps = CueCard.caps(keys)
            setAccessibilityLabel(CueCard.spoken(keys))
            needsDisplay = true
        }
    }
    private var caps: [String] = []
    private let height: CGFloat

    init(height: CGFloat = 25) {
        self.height = height
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var font: NSFont { AereTheme.nsBodyFont(size: (height * 0.54).rounded(), weight: .bold) }
    private var gap: CGFloat { height > 20 ? 4 : 3 }

    private func width(_ cap: String) -> CGFloat {
        max(height, ceil((cap as NSString).size(withAttributes: [.font: font]).width) + height * 0.56)
    }

    var size: NSSize {
        guard !caps.isEmpty else { return .zero }
        return NSSize(width: caps.reduce(0) { $0 + width($1) } + gap * CGFloat(caps.count - 1), height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance), foot = height > 20 ? CGFloat(2) : 1.4
        var x: CGFloat = 0
        for cap in caps {
            let width = width(cap), body = CGRect(x: x + 0.7, y: 0.7, width: width - 1.4, height: height - 1.4)
            let radius = height * 0.26
            ScribbleFlat.fill(ctx, CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil), .ink, dark: dark)
            let face = CGRect(x: body.minX, y: body.minY, width: body.width, height: body.height - foot)
            let top = CGPath(roundedRect: face, cornerWidth: radius, cornerHeight: radius, transform: nil)
            ScribbleFlat.fill(ctx, top, .settingsCard, dark: dark)
            ScribbleFlat.stroke(ctx, top, .ink, width: 1.3, dark: dark)
            let text = NSAttributedString(string: cap, attributes: [.font: font, .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark)])
            let size = text.size()
            text.draw(at: NSPoint(x: face.midX - size.width / 2, y: face.midY - size.height / 2))
            x += width + gap
        }
    }
}

/// The red stamp of something done.
final class LearnStampView: FlippedDrawnView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance), scale = bounds.width / 34
        // Stamped a little askew.
        ctx.translateBy(x: bounds.midX, y: bounds.midY)
        ctx.rotate(by: 9 * .pi / 180)
        ctx.scaleBy(x: scale, y: scale)
        let circle = CGPath(ellipseIn: CGRect(x: -13, y: -13, width: 26, height: 26), transform: nil)
        ScribbleFlat.fill(ctx, circle, .settingsCard, dark: dark)
        ScribbleFlat.stroke(ctx, circle, .accent, width: 2.2, dark: dark)
        let tick = CGMutablePath()
        tick.addLines(between: [CGPoint(x: -6, y: 0.5), CGPoint(x: -1.5, y: 5.2), CGPoint(x: 6.5, y: -4.5)])
        ScribbleFlat.stroke(ctx, tick, .accent, width: 2.9, dark: dark)
    }
}

// MARK: - Cue, looking over the card

/// Cue behind the card's top edge: the index card with eyes, 85 × 63.
final class CuePeekView: NSView {
    static let size = NSSize(width: 85, height: 63)
    /// How far above the card it comes.
    static let rise: CGFloat = 35

    private let body = PictureLayer(), rule = PictureLayer(), eyes = PictureLayer(), pupils = PictureLayer(), smile = PictureLayer()
    private let head = CALayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        wantsLayer = true
        setAccessibilityElement(false)
        head.frame = CGRect(origin: .zero, size: Self.size)
        layer?.addSublayer(head)
        [body, rule, eyes, smile].forEach(head.addSublayer)
        eyes.addSublayer(pupils)
        let place = CGAffineTransform(translationX: Self.size.width / 2, y: Self.size.height / 2).scaledBy(x: 1.25, y: 1.25)
        func set(_ part: PictureLayer, _ data: CGPath) {
            var move = place
            part.path = data.copy(using: &move)
            part.frame = head.bounds
            part.lineCap = .round
        }
        set(body, CGPath(roundedRect: CGRect(x: -30, y: -21, width: 60, height: 42), cornerWidth: 5, cornerHeight: 5, transform: nil))
        set(rule, PicturePath.path("M-28 -12h56"))
        func ovals(_ rx: CGFloat, _ ry: CGFloat) -> CGPath {
            let path = CGMutablePath()
            for x in [CGFloat(-9), 9] { path.addEllipse(in: CGRect(x: x - rx, y: -4 - ry, width: 2 * rx, height: 2 * ry)) }
            return path
        }
        set(eyes, ovals(4.2, 5.2))
        set(pupils, ovals(2.2, 2.2))
        set(smile, PicturePath.path("M-13.2 -2q4.2-6.5 8.4 0M4.8 -2q4.2-6.5 8.4 0"))
        // A blink closes the eyes about their own middle.
        eyes.anchorPoint = CGPoint(x: 0.5, y: (Self.size.height / 2 - 4 * 1.25) / Self.size.height)
        eyes.position = CGPoint(x: Self.size.width / 2, y: Self.size.height / 2 - 4 * 1.25)
        body.lineWidth = 2.6
        rule.lineWidth = 1.9
        smile.lineWidth = 3
        smile.isHidden = true
        ink()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        ink()
    }

    private func ink() {
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        func color(_ swatch: AereTheme.Swatch) -> CGColor { swatch.cgColor(dark: dark) }
        body.fillColor = color(.settingsCard)
        body.strokeColor = color(.ink)
        rule.fillColor = nil
        rule.strokeColor = color(.accent).copy(alpha: 0.85)
        eyes.fillColor = color(.ink)
        pupils.fillColor = color(.settingsCard)
        smile.fillColor = nil
        smile.strokeColor = color(.ink)
    }

    /// Looks from the card's top edge toward a point `dx`, `dy` away.
    func look(dx: CGFloat, dy: CGFloat) {
        let angle = atan2(dy, dx)
        pupils.setAffineTransform(CGAffineTransform(translationX: cos(angle) * 2.4, y: sin(angle) * 2.5))
    }

    /// Glad: its eyes smile.
    var isHappy = false {
        didSet {
            eyes.isHidden = isHappy
            smile.isHidden = !isHappy
        }
    }

    func startBlinking() {
        let blink = CAKeyframeAnimation(keyPath: "transform.scale.y")
        blink.values = [1, 1, 0.08, 1]
        blink.keyTimes = [0, 0.92, 0.955, 1]
        blink.duration = 4.4
        blink.repeatCount = .infinity
        blink.isRemovedOnCompletion = false
        eyes.add(blink, forKey: "blink")
    }

    func hop(after delay: TimeInterval) {
        func pose(_ y: CGFloat, _ degrees: CGFloat) -> CATransform3D {
            CATransform3DRotate(CATransform3DMakeTranslation(0, y, 0), degrees * .pi / 180, 0, 0, 1)
        }
        let hop = CAKeyframeAnimation(keyPath: "transform")
        hop.values = [pose(0, 0), pose(-13, -5), pose(0, 2), pose(0, 0)]
        hop.keyTimes = [0, 0.35, 0.7, 1]
        hop.duration = 0.6
        hop.timingFunctions = Array(repeating: CAMediaTimingFunction(controlPoints: 0.3, 0.7, 0.4, 1), count: 3)
        ToastMotion.add(hop, to: head, key: "hop", delay: delay)
    }
}

// MARK: - The card

/// The paper of the card with its words and buttons.
final class CueCardView: FlippedDrawnView {
    static let width: CGFloat = 304
    private static let side: CGFloat = 15
    private static let shadow: CGFloat = 6

    let card: CueCard
    let titleLabel: NSTextField
    let textLabel: NSTextField
    let closeButton = ScribbleIconButton(glyph: .close, identifier: "aere.cueCard.close", label: "Close this card")
    private(set) var goButton: ScribbleNSButton?
    private(set) var otherButton: ScribbleNSButton?
    private let keyCaps = KeyCapsView()
    private let pips: CuePipsView?
    var onGo: (() -> Void)?
    var onOther: (() -> Void)?
    var onClose: (() -> Void)?

    init(_ card: CueCard) {
        self.card = card
        titleLabel = NSTextField(labelWithString: card.title)
        titleLabel.font = AereTheme.nsTitleFont(size: 18)
        titleLabel.textColor = AereTheme.Swatch.ink.nsColor
        titleLabel.lineBreakMode = .byTruncatingTail
        textLabel = SettingsText.wrapping(ScribbleLabels.body(card.text, size: 14, swatch: .ink, weight: .medium))
        pips = card.pips.map { CuePipsView($0) }
        super.init(frame: .zero)
        wantsLayer = true
        ScribbleLabels.identify(self, "aere.cueCard", label: card.title)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityValue(card.text)
        closeButton.target = self
        closeButton.action = #selector(closePressed)
        [titleLabel, textLabel, closeButton].forEach(addSubview)
        if let button = card.button {
            let go = ScribbleNSButton.make(button, identifier: "aere.cueCard.go", style: .primary, target: self, action: #selector(goPressed))
            go.look = .flat
            addSubview(go)
            goButton = go
        }
        if let other = card.other {
            let button = QuietButton(other, identifier: "aere.cueCard.other")
            button.target = self
            button.action = #selector(otherPressed)
            addSubview(button)
            otherButton = button
        }
        keyCaps.keys = card.keys
        keyCaps.isHidden = card.keys.isEmpty
        addSubview(keyCaps)
        if let pips { addSubview(pips) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
    /// (Tips from Cue) Right-clicking Cue's card is where tips are turned off.
    override func menu(for event: NSEvent) -> NSMenu? { AereTips.menu() }

    @objc private func goPressed() { onGo?() }
    @objc private func otherPressed() { onOther?() }
    @objc private func closePressed() { onClose?() }

    private var hasFoot: Bool { goButton != nil || otherButton != nil || pips != nil || !card.keys.isEmpty }
    /// At the width `layout()` gives it: 4 pt less left room for a line that isn't there.
    private var textHeight: CGFloat { SettingsText.height(textLabel, Self.width - 2 * Self.side + 4) }

    /// The paper's size (its shadow is drawn outside it).
    var paperSize: NSSize {
        NSSize(width: Self.width, height: CueInk.ruleY + 12 + textHeight + (hasFoot ? 11 + (goButton == nil ? 25 : 31) : 0) + 13)
    }

    var paper: NSRect { NSRect(origin: .zero, size: paperSize) }

    override func layout() {
        super.layout()
        let width = Self.width, side = Self.side
        titleLabel.frame = NSRect(x: side - 2, y: 8, width: width - side - 40, height: 24)
        closeButton.frame = NSRect(x: width - 33, y: 6, width: 27, height: 27)
        textLabel.frame = NSRect(x: side - 2, y: CueInk.ruleY + 12, width: width - 2 * side + 4, height: textHeight)
        let foot = textLabel.frame.maxY + 11, height: CGFloat = goButton == nil ? 25 : 31
        var x = side
        if let goButton {
            let wide = max(64, goButton.intrinsicContentSize.width)
            goButton.frame = NSRect(x: x, y: foot, width: wide, height: height)
            x += wide + 4
        }
        if let otherButton { otherButton.frame = NSRect(x: x, y: foot, width: otherButton.intrinsicContentSize.width, height: height) }
        pips?.frame = NSRect(x: side, y: foot, width: 140, height: height)
        let keys = keyCaps.size
        keyCaps.frame = NSRect(x: width - 14 - keys.width, y: foot + (height - keys.height) / 2, width: keys.width, height: keys.height)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance), paper = paper
        let drop = CGRect(x: paper.minX + 5, y: paper.minY + 6, width: paper.width, height: paper.height)
        ScribbleTexture.fillChecker(ctx, area: CGPath(roundedRect: drop, cornerWidth: 10, cornerHeight: 10, transform: nil),
                                    color: AereTheme.Swatch.ink.cgColor(dark: dark), cell: 1.5)
        let edge = CGPath(roundedRect: paper.insetBy(dx: 0.9, dy: 0.9), cornerWidth: 9.5, cornerHeight: 9.5, transform: nil)
        ScribbleFlat.fill(ctx, edge, .settingsCard, dark: dark)
        ScribbleFlat.stroke(ctx, edge, .ink, width: 1.75, dark: dark)
    }

    static func frame(for paper: NSRect) -> NSRect {
        NSRect(x: paper.minX, y: paper.minY, width: paper.width + shadow, height: paper.height + shadow + 1)
    }

    /// A word that can be pressed, without a box.
    final class QuietButton: ScribbleNSButton {
        init(_ title: String, identifier: String) {
            super.init(frame: .zero)
            self.title = title
            ScribbleLabels.identify(self, identifier, label: title)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        private var words: NSAttributedString {
            NSAttributedString(string: title, attributes: [
                .font: AereTheme.nsBodyFont(size: 13, weight: .semibold),
                .foregroundColor: (isHighlighted || showsKeyboardFocus ? AereTheme.Swatch.ink : .settingsInkSecondary).nsColor,
            ])
        }

        override var intrinsicContentSize: NSSize { NSSize(width: ceil(words.size().width) + 14, height: 31) }

        override func draw(_ dirtyRect: NSRect) {
            let words = words, size = words.size()
            words.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
            guard showsKeyboardFocus, let ctx = NSGraphicsContext.current?.cgContext else { return }
            ScribbleFlat.stroke(ctx, CGPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 2.5), cornerWidth: 8, cornerHeight: 8, transform: nil), .accent,
                                width: ScribbleFlat.focusLine, dark: AereTheme.Swatch.isDark(effectiveAppearance))
        }
    }
}

/// The steps of a walk as small strokes: done in ink, now in red.
final class CuePipsView: FlippedDrawnView {
    private let pips: CueCard.Pips

    init(_ pips: CueCard.Pips) {
        self.pips = pips
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("Move \(min(pips.now + 1, pips.count)) of \(pips.count)")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        for index in 0..<pips.count {
            ctx.saveGState()
            ctx.translateBy(x: 10 + CGFloat(index) * 26, y: bounds.midY)
            ctx.rotate(by: -4 * .pi / 180)
            let stroke = CGRect(x: -10, y: -2, width: 20, height: 4)
            ScribbleFlat.fill(ctx, CGPath(roundedRect: stroke, cornerWidth: 2, cornerHeight: 2, transform: nil),
                              index < pips.now ? .ink : index == pips.now ? .accent : .settingsLine, dark: dark)
            ctx.restoreGState()
        }
    }
}

// MARK: - The layer over the window

/// Shows one card at a time over a window.
final class CueCardLayer: NSView {
    private(set) var cardView: CueCardView?
    private var peek: CuePeekView?
    private var fingers: CueFingersView?
    private var stamp: LearnStampView?
    private let line = PictureLayer()
    private let lineHost = PassThroughView()
    /// Where the thing the card is about is now, in this layer (nil: nowhere in sight).
    private var target: () -> NSRect? = { nil }
    private(set) var shownTarget: NSRect?
    /// The page's place, where a card without a thing goes.
    var page: () -> NSRect = { .zero }
    var onGo: (() -> Void)?
    var onOther: (() -> Void)?
    /// × or Esc.
    var onClose: (() -> Void)?
    /// Something is being picked in the window (a region to capture): the card keeps out of the way.
    var isCovered: () -> Bool = { false }
    /// Asked with every look at where the thing is: a walk puts back what its step needs.
    var onFollow: (() -> Void)?
    private var follower: Timer?
    private(set) var isCelebrating = false
    /// The way a dragged tab goes, from its row to the page (nil: nothing to show now).
    private var way: () -> CueGlide? = { nil }
    private var shownWay: CueGlide?
    private var ghost: CueGhostView?
    /// Grows with every card shown or put away, so what was planned for an earlier card doesn't touch a later one.
    private var turn = 0

    private final class PassThroughView: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        autoresizingMask = [.width, .height]
        lineHost.wantsLayer = true
        line.fillColor = nil
        line.lineWidth = 2.5
        line.lineCap = .round
        line.lineJoin = .round
        lineHost.layer?.addSublayer(line)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    /// Only the card itself takes clicks.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let cardView, !isHidden else { return nil }
        let inside = convert(point, from: superview)
        guard cardView.convert(cardView.paper, to: self).contains(inside) else { return nil }
        return cardView.hitTest(inside) ?? cardView
    }

    var isShowing: Bool { cardView != nil }
    var card: CueCard? { cardView?.card }

    // MARK: Showing

    /// Shows a card about what is at `target`; the card there was goes at once. `way`: a tab to show being dragged.
    func show(_ card: CueCard, target: @escaping () -> NSRect? = { nil }, way: @escaping () -> CueGlide? = { nil }) {
        clear()
        turn += 1
        self.target = target
        self.way = way
        let view = CueCardView(card), peek = CuePeekView(), fingers = CueFingersView()
        view.onGo = { [weak self] in self?.onGo?() }
        view.onOther = { [weak self] in self?.onOther?() }
        view.onClose = { [weak self] in self?.onClose?() }
        let ghost = CueGhostView()
        [ghost, peek, view, fingers, lineHost].forEach(addSubview)
        self.ghost = ghost
        cardView = view
        self.peek = peek
        self.fingers = fingers
        lineHost.isHidden = false
        shownTarget = target()
        place()
        arrive()
        showWay(after: 1.6)
        NSAccessibility.post(element: window ?? self, notification: .announcementRequested, userInfo: [
            .announcement: "\(card.title). \(card.text) \(CueCard.spoken(card.keys))", .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
        // The thing may move under the card (a sidebar that scrolls, a window that grows): the line keeps to it.
        let follower = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.follow() } }
        RunLoop.main.add(follower, forMode: .common)
        self.follower = follower
    }

    /// Keeps to what the card is about.
    func follow() {
        guard cardView != nil else { return }
        isHidden = isCovered()
        onFollow?()
        if !isCelebrating, way() != shownWay { showWay(after: 0.6) }
        let new = target()
        guard new != shownTarget else { return }
        shownTarget = new
        guard new != nil, !isCelebrating else {
            // Out of sight, or done: the card stays where it is, and its line lets go of what isn't there any more.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            line.path = CueInk.path(target: nil, card: paperFrame)
            CATransaction.commit()
            return
        }
        place()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard cardView != nil else { return }
        shownTarget = target()
        place()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        ink()
    }

    private func ink() { line.strokeColor = AereTheme.Swatch.accent.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance)) }

    /// The card's paper in this layer (tests).
    var paperFrame: NSRect { cardView.map { NSRect(origin: $0.frame.origin, size: $0.paperSize) } ?? .zero }

    private func place() {
        guard let cardView, let peek, let fingers else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let paper = CueInk.place(cardView.paperSize, target: shownTarget, page: page(), in: bounds)
        cardView.frame = CueCardView.frame(for: paper)
        cardView.needsLayout = true
        let seat = NSRect(x: paper.maxX - 112, y: paper.minY - CuePeekView.rise, width: CuePeekView.size.width, height: CuePeekView.size.height)
        peek.frame = seat
        fingers.frame = seat
        stamp?.frame = Self.stampFrame(paper)
        lineHost.frame = bounds
        line.frame = bounds
        line.path = CueInk.path(target: shownTarget, card: paper)
        ink()
        let looksAt = shownTarget.map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGPoint(x: paper.minX + 60, y: paper.minY + 160)
        peek.look(dx: looksAt.x - seat.midX, dy: looksAt.y - paper.minY)
    }

    private static func stampFrame(_ paper: NSRect) -> NSRect { NSRect(x: paper.maxX - 32, y: paper.maxY - 30, width: 46, height: 46) }

    // MARK: Motion

    /// A pose of a view about its middle: AppKit's layers turn about a corner.
    private static func pose(_ view: NSView, y: CGFloat = 0, degrees: CGFloat = 0, scale: CGFloat = 1) -> CATransform3D {
        guard let layer = view.layer else { return CATransform3DIdentity }
        let x = layer.bounds.width * (0.5 - layer.anchorPoint.x), h = layer.bounds.height * (0.5 - layer.anchorPoint.y)
        var move = CATransform3DMakeTranslation(x, h + y, 0)
        move = CATransform3DRotate(move, degrees * .pi / 180, 0, 0, 1)
        move = CATransform3DScale(move, scale, scale, 1)
        return CATransform3DTranslate(move, -x, -h, 0)
    }

    private static func ease(_ a: Float, _ b: Float, _ c: Float, _ d: Float) -> CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: a, b, c, d)
    }

    private func play(_ view: NSView, _ path: String, from: Any?, to: Any?, _ duration: TimeInterval, delay: TimeInterval = 0, _ timing: CAMediaTimingFunction,
                      stays: Bool = false) {
        guard let layer = view.layer else { return }
        let motion = ToastMotion.basic(path, from: from, to: to, duration: duration, timing: timing)
        if stays {
            motion.isRemovedOnCompletion = false
            motion.fillMode = .forwards
        }
        ToastMotion.add(motion, to: layer, key: "aere.cueCard.\(path)", delay: delay)
    }

    private func arrive() {
        guard let cardView, let peek, let fingers, let plan = ToastMotion.plan(for: self) else { return }
        layoutSubtreeIfNeeded()
        let soft = CAMediaTimingFunction(name: .easeOut)
        guard !plan.reduced else {
            for view in [cardView, peek, fingers, lineHost] as [NSView] { play(view, "opacity", from: 0, to: 1, 0.2, soft) }
            return
        }
        ToastMotion.draw(line, delay: 0, duration: 0.62, timing: Self.ease(0.45, 0.05, 0.35, 1), key: "aere.cueCard.draw")
        play(cardView, "transform", from: Self.pose(cardView, y: -16, degrees: -2.4, scale: 0.94), to: CATransform3DIdentity, 0.5, delay: 0.3,
             Self.ease(0.3, 1.42, 0.5, 1))
        play(cardView, "opacity", from: 0, to: 1, 0.18, delay: 0.3, soft)
        for view in [peek, fingers] as [NSView] {
            play(view, "transform", from: Self.pose(view, y: 46), to: CATransform3DIdentity, 0.5, delay: 0.52, Self.ease(0.3, 1.6, 0.5, 1))
            // (Behind the card, but the card isn't there yet for the first moment.)
            play(view, "opacity", from: 0, to: 1, 0.01, delay: 0.5, soft)
        }
        peek.startBlinking()
    }

    /// Shows the tab being dragged, again and again; not under Reduce Motion (the words say it).
    private func showWay(after delay: TimeInterval) {
        shownWay = way()
        guard let ghost else { return }
        guard let shownWay, let plan = ToastMotion.plan(for: self), !plan.reduced else { return ghost.stop() }
        ghost.glide(shownWay, after: delay)
    }

    /// Done: Cue is glad and the stamp lands; the card goes after a moment. `saying`: what the card says now instead.
    func celebrate(saying last: CueCard? = nil, staying: TimeInterval = 1.7, then: @escaping () -> Void) {
        guard !isCelebrating else { return }
        if let last { turn(to: last) }
        guard let cardView, let peek else { return }
        isCelebrating = true
        peek.isHappy = true
        let stamp = LearnStampView(frame: Self.stampFrame(paperFrame))
        stamp.wantsLayer = true
        addSubview(stamp)
        self.stamp = stamp
        cardView.setAccessibilityValue("Done. \(cardView.card.text)")
        ghost?.stop()
        if let plan = ToastMotion.plan(for: self), !plan.reduced {
            peek.hop(after: 0.1)
            play(stamp, "transform", from: Self.pose(stamp, degrees: -23, scale: 1.9), to: CATransform3DIdentity, 0.3, delay: 0.22, Self.ease(0.3, 0.8, 0.3, 1))
            play(stamp, "opacity", from: 0, to: 1, 0.12, delay: 0.22, CAMediaTimingFunction(name: .linear))
        }
        let turn = turn
        DispatchQueue.main.asyncAfter(deadline: .now() + (AereLaunchOptions.current.isXCTestHost ? 0.05 : staying)) { [weak self] in
            guard let self, self.turn == turn else { return }
            leave(then: then)
        }
    }

    /// The same card with other words, where it is.
    private func turn(to card: CueCard) {
        guard let old = cardView else { return }
        let view = CueCardView(card)
        view.onClose = { [weak self] in self?.onClose?() }
        replaceSubview(old, with: view)
        cardView = view
        place()
        if ToastMotion.plan(for: self) != nil {
            layoutSubtreeIfNeeded()
            play(view, "opacity", from: 0.4, to: 1, 0.2, CAMediaTimingFunction(name: .easeOut))
        }
    }

    /// Puts the card away.
    func leave(then: @escaping () -> Void = {}) {
        guard let cardView, let peek, let fingers else { return then() }
        turn += 1
        let turn = turn
        guard let plan = ToastMotion.plan(for: self) else {
            clear()
            return then()
        }
        let away = Self.ease(0.5, 0, 0.9, 0.5)
        if !plan.reduced {
            play(cardView, "transform", from: CATransform3DIdentity, to: Self.pose(cardView, y: 14, degrees: 1.6), 0.2, away, stays: true)
            for view in [peek, fingers] as [NSView] { play(view, "transform", from: CATransform3DIdentity, to: Self.pose(view, y: 46), 0.15, away, stays: true) }
            let undraw = ToastMotion.basic("strokeEnd", from: 1, to: 0, duration: 0.2, timing: CAMediaTimingFunction(name: .easeIn))
            undraw.isRemovedOnCompletion = false
            undraw.fillMode = .forwards
            ToastMotion.add(undraw, to: line, key: "aere.cueCard.draw")
        }
        // Cue goes with the card: left whole, the face behind it would show through.
        for view in [cardView, stamp, peek, fingers, plan.reduced ? lineHost : nil].compactMap({ $0 }) as [NSView] {
            play(view, "opacity", from: 1, to: 0, 0.2, away, stays: true)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, self.turn == turn else { return }
            clear()
            then()
        }
    }

    /// Takes the card off at once.
    func clear() {
        turn += 1
        follower?.invalidate()
        follower = nil
        [ghost, cardView, peek, fingers, stamp].compactMap { $0 as NSView? }.forEach { $0.removeFromSuperview() }
        lineHost.removeFromSuperview()
        lineHost.layer?.removeAllAnimations()
        line.removeAllAnimations()
        (cardView, peek, fingers, stamp) = (nil, nil, nil, nil)
        (ghost, shownWay, way) = (nil, nil, { nil })
        isCelebrating = false
        isHidden = false
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { clear() }
    }

    isolated deinit { follower?.invalidate() }
}

/// A tab on its way from its row to the page.
struct CueGlide: Equatable {
    var title: String
    var from: NSRect
    /// Where its middle ends up.
    var to: NSPoint
}

/// A dashed tab that shows how to drag one.
private final class CueGhostView: FlippedDrawnView {
    private var title = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        isHidden = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func glide(_ way: CueGlide, after delay: TimeInterval) {
        title = way.title
        frame = way.from
        isHidden = false
        needsDisplay = true
        guard let layer else { return }
        layer.opacity = 0
        let seconds = 3.6, dx = way.to.x - way.from.midX, dy = way.to.y - way.from.midY
        let ease = CAMediaTimingFunction(controlPoints: 0.45, 0.05, 0.35, 1), even = CAMediaTimingFunction(name: .linear)
        func play(_ path: String, _ values: [CGFloat], _ times: [NSNumber], _ timing: [CAMediaTimingFunction]) {
            let motion = CAKeyframeAnimation(keyPath: path)
            motion.values = values
            motion.keyTimes = times
            motion.timingFunctions = timing
            motion.duration = seconds
            motion.repeatCount = .infinity
            motion.isRemovedOnCompletion = false
            motion.beginTime = CACurrentMediaTime() + delay
            layer.add(motion, forKey: "aere.cueGhost.\(path)")
        }
        play("transform.translation.x", [0, 0, dx, dx], [0, 0.12, 0.55, 1], [even, ease, even])
        play("transform.translation.y", [0, 0, dy, dy], [0, 0.12, 0.55, 1], [even, ease, even])
        play("opacity", [0, 0.75, 0.75, 0, 0], [0, 0.12, 0.68, 0.8, 1], [even, even, even, even])
    }

    func stop() {
        layer?.removeAllAnimations()
        isHidden = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let edge = CGPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), cornerWidth: 8, cornerHeight: 8, transform: nil)
        ScribbleFlat.fill(ctx, edge, .settingsCard, dark: dark)
        ctx.saveGState()
        ctx.setLineDash(phase: 0, lengths: [5, 4])
        ScribbleFlat.stroke(ctx, edge, .accent, width: 1.8, dark: dark)
        ctx.restoreGState()
        let words = NSAttributedString(string: title, attributes: [
            .font: AereTheme.nsBodyFont(size: 13, weight: .semibold), .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark),
        ])
        words.draw(with: NSRect(x: 14, y: bounds.midY - 9, width: max(0, bounds.width - 24), height: 18),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

/// The two fingertips Cue holds the card with, over its edge.
private final class CueFingersView: FlippedDrawnView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        for x in [CGFloat(12), 64] {
            let tip = CGPath(roundedRect: CGRect(x: x + 0.8, y: 29.8, width: 8, height: 10), cornerWidth: 4, cornerHeight: 4, transform: nil)
            ScribbleFlat.fill(ctx, tip, .settingsCard, dark: dark)
            ScribbleFlat.stroke(ctx, tip, .ink, width: 1.6, dark: dark)
        }
    }
}

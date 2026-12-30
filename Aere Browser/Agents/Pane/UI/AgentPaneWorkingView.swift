//
//  AgentPaneWorkingView.swift
//  Aere Browser
//
//  The line under a chat's last row while the agent works: a red pen that writes one endless wavy line (the "ink trail"; Sanskar
//  picked it over the three blinking loops, 2026-12-12) and what goes on, in one sentence that changes (2026-12-27: "a one liner that
//  updates showing what tools are happening instead of listing"). A press unfolds the steps above it. What it says and for how long is
//  `AgentStepLine`'s; this draws it (docs/features/agent-step-line.md).
//

import AereAgentKit
import AppKit
import QuartzCore

/// Words that change in their place: the old ones go up and fade, the new ones come in from below.
private final class AgentPaneWordsSlot: FlippedView {
    let field = AgentPaneRowView.label("", font: AgentPaneWorkingView.handFont, selectable: false)
    private var leaving: NSTextField?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        Self.oneLine(field)
        addSubview(field)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private static func oneLine(_ field: NSTextField) {
        field.maximumNumberOfLines = 1
        field.lineBreakMode = .byTruncatingTail
    }

    /// What the words need.
    var fullWidth: CGFloat { field.stringValue.isEmpty ? 0 : ceil(field.attributedStringValue.size().width) + 6 }

    func show(_ words: String, font: NSFont, swatch: AereTheme.Swatch, moves: Bool) {
        guard words != field.stringValue || font != field.font else {
            field.textColor = swatch.nsColor
            return
        }
        leaving?.removeFromSuperview()
        leaving = nil
        if moves, !field.stringValue.isEmpty, field.frame.width > 0, let old = field.font {
            let ghost = AgentPaneRowView.label(field.stringValue, font: old, selectable: false)
            Self.oneLine(ghost)
            ghost.textColor = field.textColor
            ghost.frame = field.frame
            ghost.setAccessibilityElement(false)
            ghost.wantsLayer = true
            addSubview(ghost, positioned: .below, relativeTo: field)
            leaving = ghost
            // (Gone at the end, also when the animation is dropped with the window.)
            ghost.alphaValue = 0
            CATransaction.begin()
            CATransaction.setCompletionBlock { [weak ghost] in ghost?.removeFromSuperview() }
            ghost.layer?.add(Self.move(from: 0, to: -Self.way, fade: (1, 0), over: 0.16, .easeIn), forKey: "leave")
            CATransaction.commit()
        }
        field.stringValue = words
        field.font = font
        field.textColor = swatch.nsColor
        if moves, !words.isEmpty {
            field.wantsLayer = true
            field.layer?.add(Self.move(from: Self.way, to: 0, fade: (0, 1), over: 0.24, .easeOut), forKey: "come")
        }
        superview?.needsLayout = true
    }

    private static let way: CGFloat = 9

    private static func move(from: CGFloat, to: CGFloat, fade: (CGFloat, CGFloat), over seconds: TimeInterval, _ timing: CAMediaTimingFunctionName) -> CAAnimation {
        let slide = CABasicAnimation(keyPath: "transform.translation.y"), blend = CABasicAnimation(keyPath: "opacity"), both = CAAnimationGroup()
        (slide.fromValue, slide.toValue) = (from, to)
        (blend.fromValue, blend.toValue) = (fade.0, fade.1)
        both.animations = AereTheme.reduceMotion ? [blend] : [slide, blend]
        both.duration = seconds
        both.timingFunction = CAMediaTimingFunction(name: timing)
        return both
    }

    override func layout() {
        super.layout()
        field.frame = bounds
    }
}

/// Core Animation only while the pen writes (no main-thread timer); still under Reduce Motion; nothing runs while it's hidden.
final class AgentPaneWorkingView: FlippedView {
    private let mark = InkFeedLayer()
    private let verb = AgentPaneWordsSlot(frame: .zero), rest = AgentPaneWordsSlot(frame: .zero), more = AgentPaneWordsSlot(frame: .zero)
    let elapsed = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 13), swatch: .inkSecondary, selectable: false)
    private let chevron = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 14), swatch: .inkSecondary, selectable: false)
    /// Over the words: opens and folds the steps.
    let button = NSButton(title: "", target: nil, action: nil)
    var height: CGFloat { style.room(28) }
    /// Beside a page the pen is shorter, and so are the words before a name.
    private static let narrow: CGFloat = 480
    private var isNarrow: Bool { bounds.width < Self.narrow }
    private var penWidth: CGFloat { isNarrow ? 46 : 64 }
    /// Where the pen writes (Cue looks at it).
    var penPoint: CGPoint { CGPoint(x: penWidth - 7, y: style.room(16)) }
    /// Animations running (tests: none while hidden or under Reduce Motion).
    var isAnimating: Bool { mark.isAnimating }

    static var handFont: NSFont { handFont(.side) }

    static func handFont(_ style: AgentPaneStyle) -> NSFont {
        NSFont(name: "Noteworthy-Bold", size: style.sized(15)) ?? AereTheme.nsBodyFont(size: style.sized(13), weight: .semibold)
    }

    /// The line was pressed.
    var onPress: (() -> Void)?
    /// Whether the steps are open; nil: there are none to open.
    var stepsAreOpen: Bool? { didSet { if stepsAreOpen != oldValue { showChevron() } } }
    var style = AgentPaneStyle.side {
        didSet {
            guard !style.isSameSize(as: oldValue) else { return }
            elapsed.font = AereTheme.nsBodyFont(size: style.sized(13))
            chevron.font = AereTheme.nsBodyFont(size: style.sized(14))
            draw(moves: false)
            needsLayout = true
        }
    }

    private var line = AgentStepLine()
    private var work: AgentStepLine.Work?
    private(set) var shown: AgentStepLine.Shown?
    /// When it has to look again by itself.
    private var clock: Timer?
    private var recentPhrases: [String] = []

    /// What the agent does, in short ("reading files", "waiting for you"; tests read this).
    private(set) var phrase = ""
    /// (Progress phrases) The playful words on show ("Doodling…"); nil while a step is named or it waits.
    var playfulPhrase: String? { shown.flatMap { $0.isByHand ? $0.verb : nil } }
    /// The sentence as it is drawn (tests).
    var words: String { [verb, rest, more].map(\.field.stringValue).filter { !$0.isEmpty }.joined(separator: " ") }
    /// It waits for the person, or for memory: the pen rests.
    var isWaiting: Bool { shown?.isStill ?? false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.addSublayer(mark)
        layOutMark()  // (laid out before the first layout pass, so it can start as soon as it's shown)
        button.isTransparent = true
        button.isBordered = false
        button.target = self
        button.action = #selector(pressed)
        button.refusesFirstResponder = true
        ScribbleLabels.identify(button, "aere.agentPane.working.steps", label: "Steps")
        [verb, rest, more, elapsed, chevron, button].forEach(addSubview)
        [verb.field, rest.field, more.field, elapsed, chevron].forEach { $0.setAccessibilityElement(false) }
        ScribbleLabels.identify(self, "aere.agentPane.working", label: "Working")
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        showChevron()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// `phrase`: in short, for Cue and for tests.
    func show(_ work: AgentStepLine.Work, phrase: String) {
        self.work = work
        self.phrase = phrase
        look()
    }

    private func look() {
        guard let work else { return }
        let now = Date()
        let (new, again) = line.look(at: now, work, holding: AgentPaneWorkingWords.holdSeconds) {
            let next = AgentPaneWorkingWords.next(avoiding: recentPhrases)
            recentPhrases = Array((recentPhrases + [next]).suffix(8))
            return next
        }
        let isNew = new != shown
        shown = new
        if isNew { draw(moves: window != nil && !isHidden) }
        let time = new.clock(at: now) ?? ""
        if elapsed.stringValue != time {
            elapsed.stringValue = time
            needsLayout = true
        }
        clock?.invalidate()
        clock = nil
        guard window != nil, !isHidden else { return }
        let timer = Timer(timeInterval: max(0.02, again.timeIntervalSince(now)), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
        timer.tolerance = 0.02
        RunLoop.main.add(timer, forMode: .common)
        clock = timer
    }

    private func draw(moves: Bool) {
        guard let shown else { return }
        let size = style.stepSize + style.sized(1)
        let font = shown.isByHand ? Self.handFont(style) : AereTheme.nsBodyFont(size: size, weight: shown.isStill ? .medium : .regular)
        let ink: AereTheme.Swatch = shown.isByHand || shown.isStill ? .ink : .inkSecondary
        let start = shown.link.isEmpty || isNarrow ? shown.verb : shown.verb + " " + shown.link
        // (A step's own words have no verb of their own: they are the rest, and are cut at their end.)
        verb.show(start, font: font, swatch: ink, moves: moves)
        rest.show(shown.rest, font: font, swatch: ink, moves: moves)
        more.show(shown.others(isShort: isNarrow), font: font, swatch: ink, moves: moves)
        // VoiceOver hears what the agent does, not the playful words nor the ticking seconds.
        let said = shown.isByHand ? phrase : shown.sentence
        if (accessibilityValue() as? String) != said { setAccessibilityValue(said) }
        button.setAccessibilityLabel(said)
        showChevron()
        updateAnimations()
    }

    private func showChevron() {
        let canOpen = stepsAreOpen != nil && !isWaiting
        button.isHidden = !canOpen
        chevron.isHidden = !canOpen
        chevron.stringValue = stepsAreOpen == true ? "⌄" : "›"
        button.setAccessibilityValue(stepsAreOpen == true ? "expanded" : "collapsed")
        needsLayout = true
    }

    @objc private func pressed() { onPress?() }

    override var isHidden: Bool {
        didSet {
            guard isHidden != oldValue else { return }
            updateAnimations()
            // The next turn starts with fresh words.
            if isHidden {
                clock?.invalidate()
                clock = nil
                line = AgentStepLine()
                work = nil
                shown = nil
                [verb, rest, more].forEach { $0.show("", font: Self.handFont(style), swatch: .ink, moves: false) }
                elapsed.stringValue = ""
            } else {
                look()
            }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateAnimations()
        if !isHidden { look() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    private var wasNarrow = false

    override func layout() {
        super.layout()
        layOutMark()
        if isNarrow != wasNarrow {
            wasNarrow = isNarrow
            draw(moves: false)
        }
        let left = penWidth + (isNarrow ? 6 : 8)
        // The seconds, how many more there are and the mark that it opens always stay whole: the name is cut. (Each digit as wide as a 0, so that nothing ticks to and fro.)
        let digits = NSAttributedString(string: String(elapsed.stringValue.map { $0.isNumber ? "0" : $0 }), attributes: [.font: elapsed.font as Any])
        let timeWidth = elapsed.stringValue.isEmpty ? 0 : ceil(digits.size().width) + 6
        let after = (timeWidth > 0 ? timeWidth + 4 : 0) + (chevron.isHidden ? 0 : style.room(14) + 4)
        let room = max(40, bounds.width - left - after)
        let moreWidth = more.fullWidth > 0 ? more.fullWidth - 3 : 0
        let verbWidth = min(verb.fullWidth, max(0, room - moreWidth))
        // (Tall enough for the hand font's g, y and p tails.)
        let isByHand = shown?.isByHand ?? true
        let y = style.room(isByHand ? 2 : 6), height = self.height - y
        verb.frame = NSRect(x: left, y: y, width: verbWidth, height: height)
        let restX = verbWidth > 0 ? verb.frame.maxX - 3 : left
        rest.frame = NSRect(x: restX, y: y, width: min(rest.fullWidth, max(0, left + room - restX - moreWidth)), height: height)
        var x = rest.frame.width > 0 ? rest.frame.maxX : verb.frame.maxX
        more.frame = NSRect(x: x - 3, y: y, width: min(more.fullWidth, max(0, left + room - x + 3)), height: height)
        if moreWidth > 0 { x = more.frame.maxX }
        if timeWidth > 0 {
            elapsed.frame = NSRect(x: x + 4, y: style.room(7), width: timeWidth, height: style.room(18))
            x = elapsed.frame.maxX
        } else {
            elapsed.frame = .zero
        }
        chevron.frame = NSRect(x: x + 4, y: style.room(6), width: style.room(14), height: style.room(20))
        button.frame = NSRect(x: left, y: 0, width: chevron.frame.maxX - left, height: self.height)
        updateAnimations()
    }

    /// One cursive line across the mark's width, written by a red pen that stays at its right end.
    private func layOutMark() {
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        mark.frame = CGRect(x: 0, y: 0, width: penWidth, height: height)
        mark.configure(geometry: .init(penX: penPoint.x, midY: penPoint.y, amplitude: 4.6, wavelength: 23, lineWidth: 2,
                                       fadeLeft: isNarrow ? 16 : 24),
                       ink: AereTheme.Swatch.ink.cgColor(dark: dark), penColor: AereTheme.Swatch.accent.cgColor(dark: dark))
    }

    private func updateAnimations() {
        let run = window != nil && !isHidden && !isWaiting && !AereTheme.reduceMotion
        guard run != isAnimating else { return }
        if run { mark.start() } else { mark.stop() }
    }
}

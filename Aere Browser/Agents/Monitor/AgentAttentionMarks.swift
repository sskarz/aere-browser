//
//  AgentAttentionMarks.swift
//  Aere Browser
//
//  (M18b, stream attention) The marks drawn over the agent monitor, in Scribble's language (one red accent, used like a
//  text cursor):
//    working  → the window mark (`AereBrowserMarkView` `.working`) boils, ≤ 24 fps          (`aere.agentAttention.mark`)
//    needsYou → a hand-drawn RED circle scribbled around the card, a note card with the note and a blinking red caret
//               under it                         (`aere.agentAttention.circle` / `.note` / `.caret`)
//    done     → an ink tick scribbled in                                                      (`aere.agentAttention.tick`)
//    failed   → an ink × and the reason in one line                      (`aere.agentAttention.cross` / `.reason`)
//  A card without a page has no note card, caret or reason: its caption line says it (`AgentMonitorCardView.message(for:)`).
//  Folded (the pill) draws smaller marks without the note card. Reduce Motion: the same marks, finished, no boil / blink /
//  draw-in. With no entry nothing is drawn and no display link, timer or boil runs; animations also stop while the view
//  isn't in an on-screen window. Under the XCTest host the draw-in and blink stay off unless `animatesUnderTests`.
//  The view is flipped (origin top-left); `cardRect` is in its coordinates.
//

import AppKit
import SwiftUI

extension AereMotion.Timing {
    /// The red circle / tick / × being scribbled in.
    static let agentAttentionDrawIn: TimeInterval = 0.25
    /// The caret's on / off period (not a transition).
    static let agentAttentionBlink: TimeInterval = 0.53
}

// MARK: - One scribbled stroke

final class AgentAttentionStrokeView: NSView {
    enum Kind { case circle, tick, cross }

    let kind: Kind
    /// The shape's box in this view's coordinates.
    var shapeRect: NSRect = .zero { didSet { if shapeRect != oldValue { needsDisplay = true } } }
    var progress: CGFloat = 1 { didSet { if progress != oldValue { needsDisplay = true } } }
    var useAccent: Bool { kind == .circle }

    init(kind: Kind, id: String) {
        self.kind = kind
        super.init(frame: .zero)
        ScribbleLabels.identify(self, id)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// A hand-drawn loop hugging `rect` (rounded corners): one and a bit turns with a little wobble, drifting outward so the
    /// end passes just outside the start. `rect` is the loop's own box (the card inset); it never leaves it by more than ~6 pt.
    static func scribbledRing(around rect: CGRect, seed: Int) -> Path {
        let r = max(4, min(22, min(rect.width, rect.height) / 2))
        let w = max(0, rect.width - 2 * r), h = max(0, rect.height - 2 * r)
        let perimeter = 2 * (w + h) + 2 * .pi * r
        let center = CGPoint(x: rect.midX, y: rect.midY)
        func point(_ distance: CGFloat) -> CGPoint {
            var s = distance.truncatingRemainder(dividingBy: perimeter)
            let quarter = .pi * r / 2
            if s < w { return CGPoint(x: rect.minX + r + s, y: rect.minY) }
            s -= w
            if s < quarter { let a = -CGFloat.pi / 2 + s / r; return CGPoint(x: rect.maxX - r + r * cos(a), y: rect.minY + r + r * sin(a)) }
            s -= quarter
            if s < h { return CGPoint(x: rect.maxX, y: rect.minY + r + s) }
            s -= h
            if s < quarter { let a = s / r; return CGPoint(x: rect.maxX - r + r * cos(a), y: rect.maxY - r + r * sin(a)) }
            s -= quarter
            if s < w { return CGPoint(x: rect.maxX - r - s, y: rect.maxY) }
            s -= w
            if s < quarter { let a = CGFloat.pi / 2 + s / r; return CGPoint(x: rect.minX + r + r * cos(a), y: rect.maxY - r + r * sin(a)) }
            s -= quarter
            if s < h { return CGPoint(x: rect.minX, y: rect.maxY - r - s) }
            s -= h
            let a = CGFloat.pi + s / r
            return CGPoint(x: rect.minX + r + r * cos(a), y: rect.minY + r + r * sin(a))
        }
        let turns: CGFloat = 1.08
        // Along the top edge. (2026-12-26) `jitter` is -1...1: a start below 0 lay left of the corner, so the loop began with
        // a straight stub sticking out past it.
        let start = perimeter * (0.06 + (ScribblePen.jitter(seed, 9) + 1) * 0.05)
        var points: [CGPoint] = []
        let count = 160
        for i in 0...count {
            let f = CGFloat(i) / CGFloat(count)
            let p = point(start + f * turns * perimeter)
            var dx = p.x - center.x, dy = p.y - center.y
            let length = max(1, hypot(dx, dy))
            dx /= length
            dy /= length
            let push = 3.5 * f + 1.4 * CGFloat(ScribbleNoise.wobble(Double(f) * 14, seed: seed))
            points.append(CGPoint(x: p.x + dx * push, y: p.y + dy * push))
        }
        return ScribblePen.curve(through: points)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard progress > 0, !shapeRect.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let path: Path
        let width: CGFloat
        switch kind {
        case .circle:
            path = Self.scribbledRing(around: shapeRect, seed: 7)
            width = 3
        case .tick:
            path = ScribblePen.checkmark(in: shapeRect, seed: 3)
            width = 3
        case .cross:
            path = ScribblePen.cross(in: shapeRect, seed: 5)
            width = 3
        }
        let drawn = progress >= 1 ? path : path.trimmedPath(from: 0, to: progress)
        ctx.addPath(drawn.cgPath)
        ctx.setStrokeColor((useAccent ? AereTheme.Swatch.accent : AereTheme.Swatch.ink).cgColor(dark: dark))
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}

// MARK: - Note card

private final class AgentAttentionNoteCard: NSView {
    private let label = ScribbleLabels.body("", size: 12, swatch: .ink, weight: .semibold)

    init(id: String = "aere.agentAttention.note") {
        super.init(frame: .zero)
        ScribbleLabels.identify(self, id)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        label.setAccessibilityElement(false)
        addSubview(label)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var text: String = "" {
        didSet {
            label.stringValue = text
            setAccessibilityValue(text)
            setAccessibilityLabel(text)
            needsLayout = true
            needsDisplay = true
        }
    }

    func fittingWidth(max limit: CGFloat) -> CGFloat {
        min(limit, ceil(label.attributedStringValue.size().width) + 28 + AereTheme.shadowOffset + 6)
    }

    static var height: CGFloat { 28 + AereTheme.shadowOffset }

    override func layout() {
        super.layout()
        let off = AereTheme.shadowOffset
        label.frame = NSRect(x: 14, y: (bounds.height - off - 16) / 2, width: max(0, bounds.width - off - 24), height: 16)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let off = AereTheme.shadowOffset
        let face = CGRect(x: 1.5, y: 1.5, width: bounds.width - off - 3, height: bounds.height - off - 3)
        let shadow = ScribblePen.roughRoundedRect(face.offsetBy(dx: off, dy: off), radius: 10, seed: 43, wobble: 0.5, outline: false)
        ScribbleTexture.fillChecker(ctx, area: shadow.cgPath, color: AereTheme.Swatch.ink.cgColor(dark: dark), cell: AereTheme.checkerCell)
        let body = ScribblePen.roughRoundedRect(face, radius: 10, seed: 43, wobble: 0.5, outline: false)
        ctx.addPath(body.cgPath)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fillPath()
        let ring = ScribblePen.roughRoundedRect(face, radius: 10, seed: 43, wobble: 0.5, outline: true)
        ctx.addPath(ring.cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(2)
        ctx.strokePath()
    }
}

// MARK: - Caret

private final class AgentAttentionCaretView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        ScribbleLabels.identify(self, "aere.agentAttention.caret")
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        wantsLayer = true
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The blink phase: false = the caret is between blinks.
    var isLit = true { didSet { if isLit != oldValue { needsDisplay = true } } }

    override func draw(_ dirtyRect: NSRect) {
        guard isLit else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        AereTheme.Swatch.accent.resolved(dark: dark).setFill()
        bounds.fill()
    }
}

// MARK: - The marks

@MainActor
final class AgentAttentionMarksView: AgentAttentionOverlayView {
    override class var outset: CGFloat { 18 }

    /// Tests: let the draw-in and the blink run under the XCTest host.
    nonisolated(unsafe) static var animatesUnderTests = false

    private let mark = AereBrowserMarkView(frame: .zero)
    private let circle = AgentAttentionStrokeView(kind: .circle, id: "aere.agentAttention.circle")
    private let tick = AgentAttentionStrokeView(kind: .tick, id: "aere.agentAttention.tick")
    private let cross = AgentAttentionStrokeView(kind: .cross, id: "aere.agentAttention.cross")
    private let note = AgentAttentionNoteCard()
    private let caret = AgentAttentionCaretView(frame: .zero)
    /// (#1630) The failure reason on a note card (a bare label over the live page was unreadable on light / busy pages).
    private let reasonLabel = AgentAttentionNoteCard(id: "aere.agentAttention.reason")

    private(set) var entry: AgentMonitorEntry?
    private var folded = false
    private var cardRect: NSRect = .zero
    private var reduceMotion = false
    private var shownKey = ""
    private var link: Timer?
    private var linkStart: CFTimeInterval = 0
    private var blinkTimer: Timer?
    private var occlusionObserver: NSObjectProtocol?

    /// The draw-in timer runs (30 fps while a stroke is being scribbled, nothing otherwise).
    var isDrawingIn: Bool { link != nil }
    /// The caret's blink timer runs.
    var isBlinking: Bool { blinkTimer != nil }
    /// Tests: the blink timer's tolerance.
    var blinkTolerance: TimeInterval? { blinkTimer?.tolerance }
    /// The boil of the working mark runs.
    var isBoiling: Bool { mark.isAnimating && mark.hasDisplayLink }
    /// 0…1, how much of the current stroke is drawn.
    var drawProgress: CGFloat {
        guard let state = entry?.state else { return 0 }
        switch state {
        case .needsYou: return circle.progress
        case .done: return tick.progress
        case .failed: return cross.progress
        case .working: return 1
        }
    }
    var caretIsLit: Bool { caret.isLit }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(mark, "aere.agentAttention.mark")
        mark.mode = .still
        mark.showsShadow = false
        mark.isHidden = true
        reasonLabel.isHidden = true
        for view in [circle, mark, tick, cross, note, caret, reasonLabel] as [NSView] { addSubview(view) }
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    isolated deinit {
        link?.invalidate()
        blinkTimer?.invalidate()
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
    }

    // MARK: apply

    override func apply(_ entry: AgentMonitorEntry?, folded: Bool, cardRect: NSRect, reduceMotion: Bool) {
        self.entry = entry
        self.folded = folded
        self.cardRect = cardRect
        self.reduceMotion = reduceMotion
        mark.reduceMotionOverride = reduceMotion
        guard let entry else {
            shownKey = ""
            stopAnimations()
            for view in [circle, mark, tick, cross, note, caret, reasonLabel] as [NSView] { view.isHidden = true }
            mark.mode = .still
            return
        }
        let key = Self.key(entry.state)
        let changed = key != shownKey
        shownKey = key
        layoutMarks(entry)
        if changed { beginStroke(for: entry.state) }
        updateAnimations()
    }

    private static func key(_ state: AgentAttentionState) -> String {
        switch state {
        case .working: "working"
        case .needsYou(let need): "needs:\(need.kind.rawValue):\(need.note)"
        case .done: "done"
        case .failed(let reason): "failed:\(reason)"
        }
    }

    private func layoutMarks(_ entry: AgentMonitorEntry) {
        for view in [circle, tick, cross] { view.frame = bounds }
        let working = entry.state == .working
        mark.isHidden = !working
        mark.mode = working ? .working : .still
        circle.isHidden = true
        tick.isHidden = true
        cross.isHidden = true
        note.isHidden = true
        caret.isHidden = true
        reasonLabel.isHidden = true
        // (2026-12-12) Unfolded: the header slot just left of Fold (it used to sit on top of Fold). Folded: the pill's
        // right end, where the pill's caption leaves room for it.
        func headerRect(_ size: CGFloat) -> NSRect {
            if folded {
                let pillFace = cardRect.width - AereTheme.shadowOffset
                return NSRect(x: cardRect.minX + pillFace - AgentMonitorLayout.pillMarkInset - size,
                              y: (cardRect.minY + (cardRect.height - AereTheme.shadowOffset - size) / 2).rounded(),
                              width: size, height: size)
            }
            return AgentMonitorLayout.headerMarkFrame(size: size).offsetBy(dx: cardRect.minX, dy: cardRect.minY)
        }
        switch entry.state {
        case .working:
            mark.frame = headerRect(folded ? AgentMonitorLayout.pillMarkSize : 22)
            mark.setAccessibilityValue(entry.caption)
        case .needsYou(let need):
            circle.shapeRect = cardRect.insetBy(dx: -6, dy: -6)
            circle.isHidden = false
            circle.setAccessibilityValue(need.note)
            circle.setAccessibilityLabel("Needs you")
            if !folded, showsNote {
                note.text = need.note
                let width = note.fittingWidth(max: max(120, cardRect.width - 16))
                note.frame = NSRect(x: (cardRect.midX - width / 2).rounded(), y: cardRect.minY + Self.noteTop(in: cardRect),
                                    width: width, height: AgentAttentionNoteCard.height)
                note.isHidden = false
                caret.frame = NSRect(x: note.frame.minX + 14, y: note.frame.maxY + 1, width: 2, height: 14)
                caret.isHidden = false
                caret.setAccessibilityLabel("Waiting for you")
            }
        case .done:
            tick.shapeRect = headerRect(folded ? AgentMonitorLayout.pillMarkSize : AgentMonitorLayout.headerMarkMaxSize)
            tick.isHidden = false
            tick.setAccessibilityLabel("Done")
        case .failed(let reason):
            cross.shapeRect = headerRect(folded ? AgentMonitorLayout.pillMarkSize : 20)
            cross.isHidden = false
            cross.setAccessibilityLabel("Failed")
            cross.setAccessibilityValue(reason)
            if !folded, showsNote {
                reasonLabel.text = reason
                let width = reasonLabel.fittingWidth(max: max(120, cardRect.width - 16))
                reasonLabel.frame = NSRect(x: (cardRect.midX - width / 2).rounded(), y: cardRect.minY + Self.noteTop(in: cardRect),
                                           width: width, height: AgentAttentionNoteCard.height)
                reasonLabel.isHidden = false
            }
        }
    }

    /// (#1631) Where the note / reason card sits: just under the monitor's header (inside the top of the page area), so
    /// the agent's name, the colour dot and Fold stay readable; a card too small for that keeps it near its top edge.
    static func noteTop(in cardRect: NSRect) -> CGFloat {
        cardRect.height >= 160 ? AgentMonitorLayout.headerHeight + 12 : 8
    }

    // MARK: Animation

    private var animates: Bool {
        guard !reduceMotion else { return false }
        return !AereLaunchOptions.current.isXCTestHost || Self.animatesUnderTests
    }

    /// The window was on screen once (ordered in). Before that a not-yet-visible window counts as on screen (the panel
    /// is filled before it is presented); after it, an ordered-out panel is off screen (review round, perf #9).
    private var wasShown = false

    private var isOnScreen: Bool {
        guard let window else { return false }
        if window.isVisible {
            wasShown = true
            return window.occlusionState.contains(.visible) || AereLaunchOptions.current.isXCTestHost
        }
        return !wasShown
    }

    /// A new state starts its stroke from nothing (or finished at once when motion is off).
    private func beginStroke(for state: AgentAttentionState) {
        let stroke: AgentAttentionStrokeView?
        switch state {
        case .needsYou: stroke = circle
        case .done: stroke = tick
        case .failed: stroke = cross
        case .working: stroke = nil
        }
        stopLink()
        for view in [circle, tick, cross] { view.progress = 1 }
        guard let stroke, animates, isOnScreen else { return }
        stroke.progress = 0
        linkStart = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.drawTick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        link = timer
    }

    private func drawTick() {
        guard let state = entry?.state else { return stopLink() }
        let t = min(1, (CACurrentMediaTime() - linkStart) / AereMotion.Timing.agentAttentionDrawIn)
        let eased = CGFloat(1 - pow(1 - t, 3))
        switch state {
        case .needsYou: circle.progress = eased
        case .done: tick.progress = eased
        case .failed: cross.progress = eased
        case .working: break
        }
        if t >= 1 { stopLink() }
    }

    private func stopLink() {
        link?.invalidate()
        link = nil
    }

    private func updateAnimations() {
        let needs = entry?.state.needsUser == true && !folded && showsNote
        if needs, animates, isOnScreen, window != nil {
            if blinkTimer == nil {
                let timer = Timer(timeInterval: AereMotion.Timing.agentAttentionBlink, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.caret.isLit.toggle() }
                }
                timer.tolerance = 0.1  // a caret blink needn't be exact: lets macOS coalesce wakeups
                RunLoop.main.add(timer, forMode: .common)
                blinkTimer = timer
            }
        } else {
            blinkTimer?.invalidate()
            blinkTimer = nil
            caret.isLit = true
        }
        if !isOnScreen || !animates {
            // Off screen, or Reduce Motion switched on mid-stroke: finish the stroke instead of ticking.
            if link != nil { stopLink(); for view in [circle, tick, cross] { view.progress = 1 } }
        }
    }

    private func stopAnimations() {
        stopLink()
        blinkTimer?.invalidate()
        blinkTimer = nil
        caret.isLit = true
        for view in [circle, tick, cross] { view.progress = 1 }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        wasShown = false
        if let occlusionObserver {
            NotificationCenter.default.removeObserver(occlusionObserver)
            self.occlusionObserver = nil
        }
        if let window {
            occlusionObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateAnimations() }
            }
        }
        if window == nil { stopAnimations() } else if entry != nil { updateAnimations() }
    }

    override func layout() {
        super.layout()
        if let entry, !circle.isHidden || !tick.isHidden || !cross.isHidden || !mark.isHidden { layoutMarks(entry) }
    }
}

// MARK: - Row dot

/// A small red dot on the agent tab's row while its session needs the user.
final class AgentAttentionRowDot: NSView {
    static let identifierValue = "aere.agentAttention.rowDot"
    let tabID: UUID
    /// (#1641) The session behind the tab, remembered from the last agent state: the dot outlives the agent's control
    /// of the tab when the ended session still needs the person.
    var sessionID: AgentSessionID? {
        didSet { if sessionID != oldValue { refresh() } }
    }
    private var observer: NSObjectProtocol?

    init(tabID: UUID) {
        self.tabID = tabID
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier(Self.identifierValue)
        setAccessibilityIdentifier(Self.identifierValue)
        setAccessibilityLabel("Needs you")
        autoresizingMask = [.minXMargin, .maxYMargin]
        observer = NotificationCenter.default.addObserver(forName: AgentMonitorCenter.didChangeNotification, object: nil,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The session behind the tab needs the user.
    var needsYou: Bool {
        let session: AgentSessionID
        if let live = AgentTabLookup.tab(AgentTabID(tabID))?.state.agentControl?.sessionID {
            session = live
        } else if let remembered = sessionID, AgentAttentionModel.shared.isWaitingForLook(remembered) {
            // (#1641) Only an ENDED session's need outlives the agent's control of the tab.
            session = remembered
        } else {
            return false
        }
        return AgentMonitorCenter.shared.entry(for: session)?.state.needsUser == true
    }

    private func refresh() {
        let on = needsYou
        // (#1641) Kept only for an ended session's "needs you": once the person looked (or the entry went) and the tab
        // is no longer the agent's, the kept slot goes (the row drops its reference at its next sync).
        if !on, let slot = superview as? AgentDecorationSlot, slot.surface == .row,
           AgentTabLookup.tab(AgentTabID(tabID))?.state.agentControl == nil,
           AgentMarkingHooks.keepRowSlot?(tabID) != true {
            slot.removeFromSuperview()
        }
        isHidden = !on
        setAccessibilityElement(on)
        setAccessibilityValue(on ? "needs you" : nil)
        if on { needsDisplay = true }
    }

    /// Placed at the slot's right edge, vertically centred.
    func place(in slotBounds: NSRect) {
        let size: CGFloat = 9
        frame = NSRect(x: slotBounds.width - size - 24, y: ((slotBounds.height - size) / 2).rounded(), width: size, height: size)
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        AereTheme.Swatch.accent.resolved(dark: dark).setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }
}

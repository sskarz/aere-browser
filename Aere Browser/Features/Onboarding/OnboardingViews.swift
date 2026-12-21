//
//  OnboardingViews.swift
//  Aere Browser
//
//  (M8) The AppKit views of the onboarding window: the canvas that draws the motion graphic, the bottom bar
//  (Skip · progress pips · Back / Next), and the small controls the interactive scenes use. Everything a test
//  finds, presses or captures is an NSView with an `aere.onboarding.*` identifier. Nothing here uses
//  alphaValue or layer animation: views appear by being un-hidden and draw their own progress, so
//  `cacheDisplay` (tests, the demo recorder) captures exactly what the screen shows.
//

import AppKit
import CoreGraphics
import SwiftUI

// MARK: - Stage geometry

/// Maps the 1200 × 720 stage onto a view: scaled to fit above the bottom bar, centred.
struct OnboardingStage {
    static let size = OnboardingArt.stage
    static let barHeight: CGFloat = 84

    let unit: CGFloat
    let origin: CGPoint
    let bounds: CGRect

    init(bounds: CGRect) {
        self.bounds = bounds
        let available = CGSize(width: bounds.width, height: max(100, bounds.height - Self.barHeight - 12))
        unit = max(0.2, min(available.width / Self.size.width, available.height / Self.size.height))
        origin = CGPoint(x: bounds.minX + (bounds.width - Self.size.width * unit) / 2,
                         y: bounds.minY + max(12, (available.height - Self.size.height * unit) / 2 + 6))
    }

    /// A stage rect in view points.
    func rect(_ r: CGRect) -> CGRect {
        CGRect(x: origin.x + r.minX * unit, y: origin.y + r.minY * unit, width: r.width * unit, height: r.height * unit)
    }

    /// The whole view, in stage units.
    var full: CGRect {
        CGRect(x: (bounds.minX - origin.x) / unit, y: (bounds.minY - origin.y) / unit, width: bounds.width / unit,
               height: bounds.height / unit)
    }
}

// MARK: - Canvas

/// Draws paper and the current frame of the motion graphic. Time is read from the timeline inside `draw`, so a
/// capture (`cacheDisplay`) at any moment shows that moment.
final class OnboardingCanvasView: NSView {
    var timeline: OnboardingTimeline?
    var artState = OnboardingArtState() { didSet { if artState != oldValue { needsDisplay = true } } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.onboarding.canvas", label: "Welcome to Aere")
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let scale = window?.backingScaleFactor ?? 2
        ScribbleTexture.fillPaper(ctx, rect: bounds, dark: dark, scale: scale)
        guard let timeline else { return }
        let stage = OnboardingStage(bounds: bounds)
        let painter = OnboardingPainter(ctx: ctx, dark: dark, unit: stage.unit, still: timeline.reduceMotion)

        func drawScene(_ scene: OnboardingScene, at t: Double) {
            ctx.saveGState()
            ctx.translateBy(x: stage.origin.x, y: stage.origin.y)
            ctx.scaleBy(x: stage.unit, y: stage.unit)
            OnboardingArt.draw(scene, t: t, painter: painter, state: artState)
            ctx.restoreGState()
        }

        if let exit = timeline.exitProgress {
            // The closing flourish: the scene lifts away and a sketch of the browser grows to fill the window.
            let fade = 1 - OnboardingEase.clamp(exit / 0.3)
            if fade > 0 {
                ctx.saveGState()
                ctx.setAlpha(fade)
                drawScene(timeline.scene, at: timeline.localTime)
                ctx.restoreGState()
            }
            ctx.saveGState()
            ctx.translateBy(x: stage.origin.x, y: stage.origin.y)
            ctx.scaleBy(x: stage.unit, y: stage.unit)
            if timeline.reduceMotion {
                ctx.setAlpha(OnboardingEase.clamp(exit))
                OnboardingArt.exit(painter, progress: 1, full: stage.full, state: artState)
            } else {
                OnboardingArt.exit(painter, progress: exit, full: stage.full, state: artState)
            }
            ctx.restoreGState()
            return
        }

        guard let progress = timeline.transitionProgress, let transition = timeline.transition else {
            drawScene(timeline.scene, at: timeline.localTime)
            return
        }
        if timeline.reduceMotion {
            // Reduce Motion: finished frames, crossfaded.
            ctx.saveGState()
            ctx.setAlpha(1 - progress)
            drawScene(transition.from, at: transition.from.introDuration)
            ctx.restoreGState()
            ctx.saveGState()
            ctx.setAlpha(progress)
            ScribbleTexture.fillPaper(ctx, rect: bounds, dark: dark, scale: scale)
            drawScene(timeline.scene, at: timeline.localTime)
            ctx.restoreGState()
            return
        }
        // The page turn: the scene on top is a sheet of paper that slides sideways with its hard checker shadow
        // and an inked edge. Going forward the old sheet slides off to the left and uncovers the new scene;
        // going back the earlier scene slides in from the left over the current one. Either way the moving
        // edge is the sheet's right edge, so its shadow falls down and to the right like every Scribble shadow.
        let travel = bounds.width + 40 * stage.unit
        let eased = CGFloat(OnboardingEase.pen(progress))
        let under: (OnboardingScene, Double)
        let sheet: (OnboardingScene, Double)
        let offset: CGFloat
        if transition.forward {
            under = (timeline.scene, timeline.localTime)
            sheet = (transition.from, transition.fromTime)
            offset = -travel * eased
        } else {
            under = (transition.from, transition.fromTime)
            sheet = (timeline.scene, timeline.localTime)
            offset = -travel * (1 - eased)
        }
        drawScene(under.0, at: under.1)
        let sheetRect = bounds.offsetBy(dx: offset, dy: 0)
        guard sheetRect.maxX > bounds.minX else { return }
        let ink = AereTheme.Swatch.ink.cgColor(dark: dark)
        let lift = 10 * stage.unit
        ScribbleTexture.fillChecker(ctx, area: CGPath(rect: sheetRect.offsetBy(dx: lift, dy: lift), transform: nil),
                                    color: ink, cell: AereTheme.checkerCell)
        ctx.saveGState()
        ctx.clip(to: sheetRect)
        ctx.translateBy(x: offset, y: 0)
        ScribbleTexture.fillPaper(ctx, rect: bounds, dark: dark, scale: scale)
        drawScene(sheet.0, at: sheet.1)
        ctx.restoreGState()
        // The sheet's edge, inked by hand.
        let edge = ScribblePen.curve(through: ScribblePen.linePoints(from: CGPoint(x: sheetRect.maxX - 1, y: bounds.minY - 8),
                                                                     to: CGPoint(x: sheetRect.maxX - 1, y: bounds.maxY + 8),
                                                                     seed: 5, wobble: 1.4))
        ctx.addPath(edge.cgPath)
        ctx.setStrokeColor(ink)
        ctx.setLineWidth(2.4 * stage.unit)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }
}

// MARK: - Buttons

/// A Scribble button that takes part in the keyboard loop (Tab / Shift-Tab, Space to press). While keyboard
/// navigation is in use the focused button is circled with the red loop: the one accent, like a cursor.
final class OnboardingButton: ScribbleNSButton {
    static func labelled(_ title: String, identifier: String, style: Style = .secondary, target: AnyObject?,
                     action: Selector?) -> OnboardingButton {
        let button = OnboardingButton(frame: .zero)
        button.title = title
        button.style = style
        button.seed = AereTheme.seed(for: identifier)
        button.target = target
        button.action = action
        ScribbleLabels.identify(button, identifier, label: title)
        return button
    }

    override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { isCircled = (window as? OnboardingWindow)?.isKeyboardNavigating ?? false }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { isCircled = false }
        return resigned
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76 {  // Space, Return, Enter
            performClick(nil)
        } else {
            super.keyDown(with: event)
        }
    }
}

/// The shared part of a choice button (Space colour, browser tile): borderless, in the keyboard loop, Space / Return
/// presses it, redrawn when it gains or loses focus; `isChosen` is its accessibility value.
class OnboardingChoiceButton: NSButton {
    var isChosen = false {
        didSet {
            setAccessibilityValue(isChosen ? "selected" : "")
            needsDisplay = true
        }
    }

    init(size: NSSize, identifier: String, label: String, target: AnyObject?, action: Selector?) {
        super.init(frame: NSRect(origin: .zero, size: size))
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .none
        self.target = target
        self.action = action
        ScribbleLabels.identify(self, identifier, label: label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var canBecomeKeyView: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        needsDisplay = true
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        needsDisplay = true
        return resigned
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 || event.keyCode == 36 { performClick(nil) } else { super.keyDown(with: event) }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// A Space colour: a blob of the theme's face colour. The chosen one is circled in ink.
final class OnboardingSwatchButton: OnboardingChoiceButton {
    let theme: SpaceTheme

    init(theme: SpaceTheme, target: AnyObject?, action: Selector?) {
        self.theme = theme
        super.init(size: NSSize(width: 36, height: 36), identifier: "aere.onboarding.spaceColor.\(theme.rawValue)",
                   label: theme.displayName, target: target, action: action)
        toolTip = theme.displayName
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: theme.rawValue)
        let dot = bounds.insetBy(dx: 9, dy: 9).offsetBy(dx: isHighlighted ? 1 : 0, dy: isHighlighted ? 1 : 0)
        let shape = ScribbleBlob(seed: seed).path(in: dot).cgPath
        ctx.addPath(shape)
        ctx.setFillColor(theme.face.cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(shape)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.line)
        ctx.strokePath()
        let focused = window?.firstResponder === self && ((window as? OnboardingWindow)?.isKeyboardNavigating ?? false)
        if isChosen || focused {
            ctx.addPath(ScribblePen.loop(in: bounds.insetBy(dx: 3, dy: 3), seed: seed &+ 3).cgPath)
            ctx.setStrokeColor((focused ? AereTheme.Swatch.accent : AereTheme.Swatch.ink).cgColor(dark: dark))
            ctx.setLineWidth(AereTheme.line)
            ctx.setLineCap(.round)
            ctx.strokePath()
        }
    }
}

// MARK: - Progress pips

/// Eight ink dots: visited ones filled, the current one bigger and circled.
final class OnboardingProgressView: NSView {
    var current: OnboardingScene = .welcome { didSet { refresh() } }
    var visited: Set<OnboardingScene> = [] { didSet { refresh() } }
    /// The scenes this tour has (the agents step only when the person asked for agents).
    var scenes: [OnboardingScene] = OnboardingScene.allCases {
        didSet { if scenes != oldValue { invalidateIntrinsicContentSize(); refresh() } }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.onboarding.progress", label: "Progress")
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: CGFloat(scenes.count) * 20 + 8, height: 28) }

    private func refresh() {
        setAccessibilityValue("\((scenes.firstIndex(of: current) ?? current.rawValue) + 1) of \(scenes.count)")
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let ink = AereTheme.Swatch.ink.cgColor(dark: dark)
        let count = scenes.count
        let spacing: CGFloat = 20
        let startX = bounds.midX - CGFloat(count - 1) * spacing / 2
        for (index, scene) in scenes.enumerated() {
            let center = CGPoint(x: startX + CGFloat(index) * spacing, y: bounds.midY)
            let isCurrent = scene == current
            let r: CGFloat = isCurrent ? 5 : 3.4
            let rect = CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r)
            let shape = ScribbleBlob(seed: 120 + scene.rawValue).path(in: rect).cgPath
            ctx.addPath(shape)
            if isCurrent || visited.contains(scene) {
                ctx.setFillColor(ink)
                ctx.fillPath()
            } else {
                ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
                ctx.setLineWidth(1.3)
                ctx.strokePath()
            }
            if isCurrent {
                ctx.addPath(ScribblePen.loop(in: rect.insetBy(dx: -5, dy: -5), seed: 130 + scene.rawValue).cgPath)
                ctx.setStrokeColor(ink)
                ctx.setLineWidth(1.5)
                ctx.setLineCap(.round)
                ctx.strokePath()
            }
        }
    }
}

// MARK: - Bottom bar

final class OnboardingBarView: NSView {
    let skipButton: OnboardingButton
    let backButton: OnboardingButton
    let nextButton: OnboardingButton
    let progress = OnboardingProgressView(frame: .zero)

    init(target: AnyObject, skip: Selector, back: Selector, next: Selector) {
        skipButton = OnboardingButton.labelled("Skip", identifier: "aere.onboarding.skipButton", target: target, action: skip)
        backButton = OnboardingButton.labelled("Back", identifier: "aere.onboarding.backButton", target: target, action: back)
        nextButton = OnboardingButton.labelled("Get Started", identifier: "aere.onboarding.nextButton", style: .primary,
                                           target: target, action: next)
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.onboarding.bar")
        skipButton.toolTip = "Skip the introduction (Esc)"
        for view in [skipButton, progress, backButton, nextButton] as [NSView] { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    func setNextTitle(_ title: String) {
        guard nextButton.title != title else { return }
        nextButton.title = title
        nextButton.setAccessibilityLabel(title)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let y = (bounds.height - 34) / 2 - 4
        let skip = skipButton.intrinsicContentSize
        skipButton.frame = NSRect(x: 28, y: y, width: max(70, skip.width), height: 34)
        let next = nextButton.intrinsicContentSize
        let nextWidth = max(112, next.width + 8)
        nextButton.frame = NSRect(x: bounds.maxX - 28 - nextWidth, y: y, width: nextWidth, height: 34)
        let backWidth = max(80, backButton.intrinsicContentSize.width)
        backButton.frame = NSRect(x: nextButton.frame.minX - 12 - backWidth, y: y, width: backWidth, height: 34)
        let pips = progress.intrinsicContentSize
        progress.frame = NSRect(x: bounds.midX - pips.width / 2, y: y + 3, width: pips.width, height: pips.height)
    }
}

// MARK: - Browser tiles (Import)

/// One browser found on this Mac: its app icon (or an inked initial) and name on a card. The chosen browser is
/// circled in ink.
final class OnboardingBrowserTile: OnboardingChoiceButton {
    let browser: DetectedBrowser
    private let icon: NSImage?
    /// Where the tile's icon comes from: the installed app, or the drawn fallback (initial in a rough box).
    var iconSource: BrowserIconSource { icon == nil ? .fallback : .app }

    init(browser: DetectedBrowser, icon: NSImage?, target: AnyObject?, action: Selector?) {
        self.browser = browser
        self.icon = icon
        super.init(size: NSSize(width: 104, height: 96), identifier: "aere.onboarding.browser.\(browser.kind.rawValue)",
                   label: browser.kind.displayName, target: target, action: action)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: browser.kind.rawValue)
        let off = AereTheme.shadowOffset
        let shift: CGFloat = isHighlighted ? off - 1 : 0
        let face = CGRect(x: 6, y: 6, width: bounds.width - 12 - off, height: bounds.height - 12 - off)
            .offsetBy(dx: shift, dy: shift)
        ScribbleCardPainter.drawCard(ctx, rect: face, seed: seed, dark: dark, radius: 12, offset: isHighlighted ? 1 : off,
                                     face: .card, lineWidth: AereTheme.line, wobble: 0.6)
        let iconRect = CGRect(x: face.midX - 20, y: face.minY + 11, width: 40, height: 40)
        if let icon {
            NSGraphicsContext.saveGraphicsState()
            icon.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
        } else {
            // No installed app (its data is still there, or this is a test): the browser's initial in a rough
            // box with a checker shadow. Never another company's logo.
            BrowserFallbackIcon.draw(ctx, kind: browser.kind, in: iconRect.insetBy(dx: 2, dy: 2), dark: dark)
        }
        let name = browser.kind.displayName
        let font = AereTheme.nsBodyFont(size: 13, weight: .semibold)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark)]
        let size = (name as NSString).size(withAttributes: attributes)
        (name as NSString).draw(at: CGPoint(x: face.midX - size.width / 2, y: face.maxY - size.height - 9),
                                withAttributes: attributes)
        let focused = window?.firstResponder === self && ((window as? OnboardingWindow)?.isKeyboardNavigating ?? false)
        if isChosen || focused {
            ctx.addPath(ScribblePen.loop(in: face.insetBy(dx: -4, dy: -3), seed: seed &+ 5).cgPath)
            ctx.setStrokeColor((focused ? AereTheme.Swatch.accent : AereTheme.Swatch.ink).cgColor(dark: dark))
            ctx.setLineWidth(AereTheme.marker)
            ctx.setLineCap(.round)
            ctx.strokePath()
        }
    }
}

// MARK: - Import status

/// The import's progress bar (an inked track that fills with hatching) and its message. When the import is
/// done the bar becomes a tick and the summary; the message is also the accessibility value.
final class OnboardingImportStatusView: NSView {
    enum State: Equatable {
        case idle
        case running(source: String, progress: Double)
        case done(String)
        case failed(String)
    }

    var state: State = .idle {
        didSet {
            guard state != oldValue else { return }
            switch state {
            case .idle: setAccessibilityValue("")
            case .running(let source, _): setAccessibilityValue("Importing from \(source)…")
            case .done(let text): setAccessibilityValue(text)
            case .failed(let text): setAccessibilityValue("Failed: \(text)")
            }
            isHidden = state == .idle
            needsDisplay = true
            superview?.needsLayout = true
        }
    }

    /// Summaries of the imports finished before this one (other browsers), listed under the current line.
    var earlier: [String] = [] {
        didSet {
            guard earlier != oldValue else { return }
            needsDisplay = true
            superview?.needsLayout = true
        }
    }

    /// (K4 play-test) Where the current line and each earlier line go, measured at `width`: a long summary wraps to
    /// two or three lines and every row below moves down by its real height, so rows never overlap or clip.
    struct TextLayout: Equatable {
        var current: CGRect
        var earlier: [CGRect]
        var height: CGFloat { max(earlier.last?.maxY ?? current.maxY, current.maxY) + 4 }
    }

    private static let trackBottom: CGFloat = 18
    private static var currentFont: NSFont { AereTheme.nsBodyFont(size: 14, weight: .semibold) }
    private static var earlierFont: NSFont { AereTheme.nsBodyFont(size: 13, weight: .medium) }

    private static func measuredHeight(_ text: String, width: CGFloat, font: NSFont) -> CGFloat {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        let rect = (text as NSString).boundingRect(with: CGSize(width: max(1, width), height: 10_000),
                                                   options: [.usesLineFragmentOrigin],
                                                   attributes: [.font: font, .paragraphStyle: paragraph])
        return ceil(rect.height)
    }

    /// The text shown on the current line (the phase while running, the summary, the failure).
    private var currentText: String {
        switch state {
        case .idle: ""
        case .running(let source, let progress): Self.phase(for: progress, source: source)
        case .done(let summary): summary
        case .failed(let message): message
        }
    }

    func textLayout(width: CGFloat) -> TextLayout {
        let currentRect = CGRect(x: 26, y: Self.trackBottom + 10, width: max(1, width - 52), height: 0)
        var current = currentRect
        current.size.height = max(18, Self.measuredHeight(currentText, width: currentRect.width, font: Self.currentFont))
        var rows: [CGRect] = []
        var y = current.maxY + 12
        for line in earlier.reversed() {
            let rect = CGRect(x: 26, y: y, width: max(1, width - 52), height: 0)
            let height = max(18, Self.measuredHeight(line, width: rect.width, font: Self.earlierFont))
            rows.append(CGRect(x: rect.minX, y: y, width: rect.width, height: height))
            y += height + 4
        }
        return TextLayout(current: current, earlier: rows)
    }

    /// The height the view needs at `width` for what it shows now (the panel lays it out with at least this).
    func height(forWidth width: CGFloat) -> CGFloat { textLayout(width: width).height }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.onboarding.importStatus", label: "Import status")
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    static func phase(for progress: Double, source: String) -> String {
        switch progress {
        case ..<0.42: "Reading \(source)…"
        case ..<0.72: "Adding bookmarks…"
        default: "Adding history…"
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let ink = AereTheme.Swatch.ink.cgColor(dark: dark)
        let text: String
        let swatch: AereTheme.Swatch
        var fill: Double = 0
        var tick = false
        switch state {
        case .idle: return
        case .running(let source, let progress):
            text = Self.phase(for: progress, source: source)
            swatch = .inkSecondary
            fill = progress
        case .done(let summary):
            text = summary
            swatch = .ink
            fill = 1
            tick = true
        case .failed(let message):
            text = message
            swatch = .warningText
        }
        let track = CGRect(x: 2, y: 4, width: bounds.width - 4, height: 14)
        let shape = ScribblePen.roughRoundedRect(track, radius: 7, seed: 141, wobble: 0.4, outline: false).cgPath
        if fill > 0 {
            ctx.saveGState()
            ctx.addPath(shape)
            ctx.clip()
            ctx.clip(to: CGRect(x: track.minX, y: track.minY - 2, width: track.width * CGFloat(OnboardingEase.clamp(fill)),
                                height: track.height + 4))
            ctx.addPath(ScribblePen.zigzag(in: track.insetBy(dx: -4, dy: 0), spacing: 5, seed: 142, slant: 0.6).cgPath)
            ctx.setStrokeColor(ink)
            ctx.setLineWidth(1.6)
            ctx.strokePath()
            ctx.restoreGState()
        }
        ctx.addPath(ScribblePen.roughRoundedRect(track, radius: 7, seed: 141, wobble: 0.4, outline: true).cgPath)
        ctx.setStrokeColor(ink)
        ctx.setLineWidth(AereTheme.line)
        ctx.setLineCap(.round)
        ctx.strokePath()

        let layout = textLayout(width: bounds.width)
        let font = AereTheme.nsBodyFont(size: 14, weight: tick ? .semibold : .medium)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: swatch.resolved(dark: dark),
                                                         .paragraphStyle: paragraph]
        let textRect = layout.current
        if tick {
            // The tick sits just before the (centred) summary's first line, not at the far left of the bar.
            let measured = (text as NSString).boundingRect(with: textRect.size, options: [.usesLineFragmentOrigin],
                                                           attributes: attributes)
            let lineStart = textRect.midX - min(textRect.width, ceil(measured.width)) / 2
            let check = CGRect(x: max(4, lineStart - 26), y: textRect.minY + 1, width: 18, height: 16)
            ctx.addPath(ScribblePen.checkmark(in: check, seed: 143).cgPath)
            ctx.setStrokeColor(ink)
            ctx.setLineWidth(2.4)
            ctx.strokePath()
        }
        (text as NSString).draw(with: textRect, options: [.usesLineFragmentOrigin], attributes: attributes)

        // Earlier imports this session, newest first, quieter; each row as tall as its wrapped text.
        guard !earlier.isEmpty else { return }
        let small: [NSAttributedString.Key: Any] = [.font: Self.earlierFont,
                                                    .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark),
                                                    .paragraphStyle: paragraph]
        for (line, lineRect) in zip(earlier.reversed(), layout.earlier) where lineRect.maxY <= bounds.height + 0.5 {
            let measured = (line as NSString).boundingRect(with: lineRect.size, options: [.usesLineFragmentOrigin],
                                                           attributes: small)
            let width = min(lineRect.width, ceil(measured.width))
            let check = CGRect(x: lineRect.midX - width / 2 - 20, y: lineRect.minY + 2, width: 13, height: 12)
            ctx.addPath(ScribblePen.checkmark(in: check, seed: 144).cgPath)
            ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
            ctx.setLineWidth(1.8)
            ctx.strokePath()
            (line as NSString).draw(with: lineRect, options: [.usesLineFragmentOrigin], attributes: small)
        }
    }
}

// MARK: - Cards

/// A Scribble card with a title, a message and buttons (the Full Disk Access card, the pending-link banner).
final class OnboardingNoticeCard: NSView {
    private let titleLabel: NSTextField
    private let messageLabel: NSTextField
    let buttons: [OnboardingButton]

    init(identifier: String, title: String, message: String, buttons: [OnboardingButton]) {
        titleLabel = ScribbleLabels.title(title, size: 17)
        messageLabel = ScribbleLabels.body(message, size: 13)
        self.buttons = buttons
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: title)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        messageLabel.lineBreakMode = .byWordWrapping
        messageLabel.maximumNumberOfLines = 3
        addSubview(titleLabel)
        addSubview(messageLabel)
        for button in buttons { addSubview(button) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    var title: String {
        get { titleLabel.stringValue }
        set {
            titleLabel.stringValue = newValue
            setAccessibilityLabel(newValue)
            needsLayout = true
        }
    }

    var message: String {
        get { messageLabel.stringValue }
        set {
            messageLabel.stringValue = newValue
            needsLayout = true
        }
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        messageLabel.preferredMaxLayoutWidth = width - 40
        return 18 + titleLabel.fittingSize.height + 6 + messageLabel.fittingSize.height + (buttons.isEmpty ? 18 : 54)
    }

    override func layout() {
        super.layout()
        // Not laid out yet (zero size): `insetBy` would return `CGRect.null`, whose origin is +infinity, and AppKit
        // logs "Invalid view geometry" for every label given that frame (lesson #76).
        guard bounds.width > 48, bounds.height > 0 else { return }
        let inner = bounds.insetBy(dx: 20, dy: 0)
        let titleHeight = titleLabel.fittingSize.height
        titleLabel.frame = NSRect(x: inner.minX, y: 16, width: inner.width - 4, height: titleHeight)
        messageLabel.preferredMaxLayoutWidth = inner.width - 4
        let messageHeight = messageLabel.fittingSize.height
        messageLabel.frame = NSRect(x: inner.minX, y: titleLabel.frame.maxY + 4, width: inner.width - 4, height: messageHeight)
        var x = inner.minX
        for button in buttons {
            let width = button.intrinsicContentSize.width + 6
            button.frame = NSRect(x: x, y: bounds.height - 48, width: width, height: 34)
            x += width + 10
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let off = AereTheme.shadowOffset
        ScribbleCardPainter.drawCard(ctx, rect: CGRect(x: 1.5, y: 1.5, width: bounds.width - off - 3, height: bounds.height - off - 3),
                                     seed: AereTheme.seed(for: identifier?.rawValue ?? "notice"), dark: dark)
    }
}

// MARK: - Customize preview

/// A small sketch of the browser as customised so far: the Space colour on the bezel, the Space and profile
/// names in the sidebar, the search engine in the address pill.
final class OnboardingPreviewView: NSView {
    var state = OnboardingArtState() { didSet { if state != oldValue { needsDisplay = true; refreshValue() } } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.onboarding.customizePreview", label: "Preview")
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        refreshValue()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    private func refreshValue() {
        setAccessibilityValue("\(state.spaceName), \(state.spaceTheme.rawValue), \(state.profileName), \(state.searchEngine.rawValue)")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let design = CGSize(width: 440, height: 300)
        let unit = min(bounds.width / design.width, bounds.height / design.height)
        ctx.saveGState()
        ctx.translateBy(x: (bounds.width - design.width * unit) / 2, y: (bounds.height - design.height * unit) / 2)
        ctx.scaleBy(x: unit, y: unit)
        let p = OnboardingPainter(ctx: ctx, dark: dark, unit: unit, still: true)
        let sketch = OnboardingArt.sketchWindow(p, CGRect(x: 6, y: 6, width: design.width - 20, height: design.height - 20),
                                                seed: 150, progress: 1, theme: state.spaceTheme, sidebarWidth: 120)
        let sidebar = sketch.sidebar
        // Sidebar: address pill with the search engine, the Space name, a few rows, the profile at the bottom.
        let pill = CGRect(x: sidebar.minX, y: sidebar.minY + 4, width: sidebar.width, height: 22)
        p.ink(ScribblePen.roughRoundedRect(pill, radius: 9, seed: 151, wobble: 0.5, outline: true), 1, width: 1.4)
        p.type("\(state.searchEngine.displayName)", font: p.font(body: 10, weight: .medium), color: p.nsColor(.inkSecondary),
               at: CGPoint(x: pill.minX + 9, y: pill.minY + 4))
        let name = state.spaceName.isEmpty ? "Space" : state.spaceName
        p.type(name, font: p.font(title: 16), color: p.nsColor(.ink), at: CGPoint(x: sidebar.minX + 2, y: sidebar.minY + 36))
        for row in 0..<4 {
            let y = sidebar.minY + 76 + CGFloat(row) * 22
            p.box(CGRect(x: sidebar.minX + 2, y: y - 5, width: 10, height: 10), width: 1.2)
            p.line(CGPoint(x: sidebar.minX + 20, y: y), CGPoint(x: sidebar.minX + 20 + CGFloat(50 + (row * 23) % 40), y: y),
                   seed: 156 + row, width: 1.6, wobble: 0.4, color: p.inkSecondary)
        }
        let profile = state.profileName.isEmpty ? "Profile" : state.profileName
        p.type(profile, font: p.font(body: 11, weight: .semibold), color: p.nsColor(.inkSecondary),
               at: CGPoint(x: sidebar.minX + 2, y: sidebar.maxY - 22))
        // The page: a search box under a title stroke.
        p.card(sketch.page, seed: 160, progress: 1, radius: 10, shadow: 3)
        let box = CGRect(x: sketch.page.minX + 24, y: sketch.page.midY - 16, width: sketch.page.width - 48, height: 32)
        p.ink(ScribblePen.roughRoundedRect(box, radius: 12, seed: 161, wobble: 0.5, outline: true), 1, width: 1.6)
        p.type("Search \(state.searchEngine.displayName)", font: p.font(body: 12), color: p.nsColor(.inkSecondary),
               at: CGPoint(x: box.minX + 14, y: box.minY + 8))
        p.line(CGPoint(x: sketch.page.minX + 24, y: sketch.page.minY + 34),
               CGPoint(x: sketch.page.minX + sketch.page.width * 0.55, y: sketch.page.minY + 32), seed: 162, width: 4.5,
               wobble: 0.5)
        ctx.restoreGState()
    }
}

// MARK: - Demo pointer

/// The drawn pointer the demo recorder moves around (never present in the real app). Doesn't take clicks.
final class OnboardingPointerView: NSView {
    var tip: CGPoint = CGPoint(x: -100, y: -100) { didSet { needsDisplay = true } }
    /// 0…1 while "pressing": an ink ring spreads from the tip.
    var press: Double = 0 { didSet { needsDisplay = true } }
    /// A text caret drawn over a field the demo is "typing" into. `cacheDisplay` doesn't draw the field editor's
    /// insertion point, so the recorder draws one here (red, like the captions' caret).
    var caret: CGRect? { didSet { if caret != oldValue { needsDisplay = true } } }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        if let caret {
            ctx.setFillColor(AereTheme.Swatch.accent.cgColor(dark: dark))
            ctx.fill(caret)
        }
        if press > 0.001 && press < 0.999 {
            let r = 8 + 16 * CGFloat(OnboardingEase.pen(press))
            ctx.saveGState()
            ctx.setAlpha(CGFloat(1 - press))
            ctx.addPath(ScribblePen.loop(in: CGRect(x: tip.x - r, y: tip.y - r, width: 2 * r, height: 2 * r), seed: 171).cgPath)
            ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
            ctx.setLineWidth(2)
            ctx.strokePath()
            ctx.restoreGState()
        }
        let squash: CGFloat = press > 0 && press < 0.5 ? 0.9 : 1
        let path = OnboardingPainter.pointerPath(tip: tip, scale: 1.3 * squash)
        var shadow = CGAffineTransform(translationX: 3, y: 3)
        if let shifted = path.copy(using: &shadow) {
            ScribbleTexture.fillChecker(ctx, area: shifted, color: AereTheme.Swatch.ink.cgColor(dark: dark), cell: AereTheme.checkerCell)
        }
        ctx.addPath(path)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(1.7)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}

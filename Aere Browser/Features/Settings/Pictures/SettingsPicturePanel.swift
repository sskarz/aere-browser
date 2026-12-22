//
//  SettingsPicturePanel.swift
//  Aere Browser
//
//  (Settings redesign, docs/design/settings-redesign) The picture on top of a page of Settings: a small moving picture of what
//  a setting does, and beside it its name, a sentence or two and how to use it. It shows the row the pointer or the keyboard
//  is on. Its height is fixed: if it grew with its words, the rows under it would move away from the pointer.
//    `aere.settings.picture`          the panel (its value: which tutorial it shows)
//    `aere.settings.picture.pause`    pause / play
//
//  `SettingsPictureStage` plays the picture. Core Animation runs it, so Aere does no work while it plays; it is taken off
//  completely while it is paused by hand, the window is closed, hidden or covered, or the page has none. Under Reduce Motion
//  the finished picture stands still and there is nothing to pause.
//

import AppKit

final class SettingsPictureStage: NSView {
    private(set) var tutorial: SettingsTutorial?
    /// (Learn Aere) The move it shows, when it isn't a setting's.
    private(set) var move: AereMove?
    private(set) var picture: PictureLayer?
    private var isDark = false
    private var scale: CGFloat = 0
    /// The person paused it: the picture holds where it is.
    var isPaused = false { didSet { if isPaused != oldValue { update() } } }
    /// (Learn Aere) False: the finished picture stands still (a card nobody points at).
    var isAwake = true { didSet { if isAwake != oldValue { update() } } }
    private var isClosing = false
    /// nonisolated(unsafe): only touched on main; read in deinit.
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        clipsToBounds = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    /// (AppKit then turns the layers' coordinates too: a picture is drawn from its top left.)
    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ tutorial: SettingsTutorial?) {
        guard tutorial != self.tutorial else { return }
        self.tutorial = tutorial
        move = nil
        redraw()
    }

    func show(_ move: AereMove) {
        guard move != self.move else { return }
        self.move = move
        tutorial = nil
        redraw()
    }

    private func drawn() -> PictureLayer? {
        tutorial.map { PictureKit.picture($0, dark: isDark, scale: scale) } ?? move.map { PictureKit.picture($0, dark: isDark, scale: scale) }
    }

    /// A stage that changed size: the same picture, larger or smaller.
    override func setFrameSize(_ newSize: NSSize) {
        let isNew = newSize != frame.size
        super.setFrameSize(newSize)
        guard isNew, let page = picture?.superlayer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        page.setAffineTransform(CGAffineTransform(scaleX: bounds.width / PictureKit.size.width, y: bounds.height / PictureKit.size.height))
        CATransaction.commit()
    }

    private func redraw() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture?.removeFromSuperlayer()
        picture = nil
        isDark = AereTheme.Swatch.isDark(effectiveAppearance)
        scale = window?.backingScaleFactor ?? 2
        if let new = drawn() {
            // Every picture is as large as the stage, whatever is drawn on it.
            let page = CALayer()
            page.frame = CGRect(origin: .zero, size: PictureKit.size)
            page.addSublayer(new)
            page.anchorPoint = .zero
            page.position = .zero
            page.setAffineTransform(CGAffineTransform(scaleX: bounds.width / PictureKit.size.width, y: bounds.height / PictureKit.size.height))
            layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
            layer?.addSublayer(page)
            picture = new
        } else {
            layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
        }
        CATransaction.commit()
        update()
    }

    /// Someone could see it. (Under the test host windows sit behind the person's own, covered by design.)
    private var isOnScreen: Bool {
        guard let window, window.isVisible, !isClosing, !isHiddenOrHasHiddenAncestor else { return false }
        return window.occlusionState.contains(.visible) || AereLaunchOptions.current.isXCTestHost
    }

    /// Whether the picture moves now.
    var isPlaying: Bool { picture.map { $0.isMoving && $0.speed != 0 } ?? false }

    /// Starts, holds or stops the picture for how things are now.
    func update() {
        guard let picture else { return }
        guard isOnScreen, isAwake, !AereTheme.reduceMotion else {
            picture.stop()
            hold(false)
            return
        }
        if isPaused {
            hold(true)
        } else {
            hold(false)
            if !picture.isMoving { picture.start() }
        }
    }

    /// Stops the picture's clock where it is, or lets it run on from there.
    private func hold(_ on: Bool) {
        guard let picture, on != (picture.speed == 0) else { return }
        if on {
            let now = picture.convertTime(CACurrentMediaTime(), from: nil)
            picture.speed = 0
            picture.timeOffset = now
        } else {
            let then = picture.timeOffset
            picture.speed = 1
            picture.timeOffset = 0
            picture.beginTime = 0
            picture.beginTime = picture.convertTime(CACurrentMediaTime(), from: nil) - then
        }
    }

    /// The window was shown again.
    func resume() {
        isClosing = false
        update()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard let window else { picture?.stop(); return }
        func observe(_ name: Notification.Name, _ object: Any?, _ body: @escaping @MainActor (SettingsPictureStage) -> Void) {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { body(self) } }
            })
        }
        observe(NSWindow.didChangeOcclusionStateNotification, window) { $0.resume() }
        observe(NSWindow.willCloseNotification, window) { $0.isClosing = true; $0.update() }
        observe(AereSettings.didChangeNotification, nil) {
            // (Tips from Cue) Cue falls asleep, or wakes up, with its switch.
            if $0.tutorial == .cueTips { $0.redraw() } else { $0.update() }
        }
        resume()
    }

    override func viewDidHide() { super.viewDidHide(); update() }
    override func viewDidUnhide() { super.viewDidUnhide(); update() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if picture != nil, AereTheme.Swatch.isDark(effectiveAppearance) != isDark { redraw() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if picture != nil, let new = window?.backingScaleFactor, new != scale { redraw() }
    }
}

/// The round pause button in the corner of the picture.
final class SettingsPauseButton: ScribbleDrawnButton {
    var isPaused = false {
        didSet {
            needsDisplay = true
            setAccessibilityLabel(isPaused ? "Play the picture" : "Pause the picture")
            toolTip = isPaused ? "Play" : "Pause"
        }
    }

    init() {
        super.init(frame: .zero)
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
        ScribbleLabels.identify(self, "aere.settings.picture.pause", label: "Pause the picture")
        toolTip = "Pause"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance), width = showsKeyboardFocus ? ScribbleFlat.focusLine : ScribbleFlat.line
        let circle = CGPath(ellipseIn: bounds.insetBy(dx: 1.2, dy: 1.2), transform: nil)
        ScribbleFlat.fill(ctx, circle, isHighlighted ? .settingsField : .settingsCard, dark: dark)
        ScribbleFlat.stroke(ctx, circle, showsKeyboardFocus ? .accent : .ink, width: width, dark: dark)
        let mark = CGMutablePath()
        if isPaused {
            mark.addLines(between: [CGPoint(x: bounds.midX - 3, y: bounds.midY - 4.5), CGPoint(x: bounds.midX + 5, y: bounds.midY),
                                    CGPoint(x: bounds.midX - 3, y: bounds.midY + 4.5)])
            mark.closeSubpath()
        } else {
            for x in [-3.8, 1.2] { mark.addRect(CGRect(x: bounds.midX + x, y: bounds.midY - 4.5, width: 2.6, height: 9)) }
        }
        ScribbleFlat.fill(ctx, mark, .ink, dark: dark)
    }
}

final class SettingsPicturePanel: FlippedDrawnView {
    static let height: CGFloat = 212
    /// To the rows under it.
    static let gap: CGFloat = 16
    private static let padding: CGFloat = 9
    private static let pictureSize = NSSize(width: 318, height: 189)
    private static let textGap: CGFloat = 14
    private static let numberSize: CGFloat = 17
    private static let pauseSize: CGFloat = 26

    let stage = SettingsPictureStage(frame: NSRect(origin: .zero, size: SettingsPicturePanel.pictureSize))
    let pauseButton = SettingsPauseButton()
    let titleLabel = SettingsText.wrapping(ScribbleLabels.title("", size: 18))
    let captionLabel = SettingsText.wrapping(ScribbleLabels.body("", size: 12.5, swatch: .ink))
    private(set) var stepLabels: [NSTextField] = []
    private var settingsObserver: NSObjectProtocol?
    private var motionObserver: NSObjectProtocol?

    init() {
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.settings.picture", label: "How it works")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        pauseButton.target = self
        pauseButton.action = #selector(pausePressed)
        [stage, titleLabel, captionLabel, pauseButton].forEach(addSubview)
        settingsObserver = NotificationCenter.default.addObserver(forName: AereSettings.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        // The Mac's own Reduce Motion.
        motionObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                                                                          object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stage.update()
                self?.refresh()
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit {
        settingsObserver.map(NotificationCenter.default.removeObserver)
        motionObserver.map(NSWorkspace.shared.notificationCenter.removeObserver)
    }

    var tutorial: SettingsTutorial? { stage.tutorial }

    /// Shows a tutorial from its start.
    func show(_ tutorial: SettingsTutorial) {
        guard tutorial != stage.tutorial else { return }
        stage.show(tutorial)
        setAccessibilityValue(tutorial.title)
        refresh()
    }

    /// Reads the words again (a shortcut in them may have changed) and whether there is something to pause.
    private func refresh() {
        pauseButton.isHidden = AereTheme.reduceMotion
        guard let tutorial else { return }
        titleLabel.stringValue = tutorial.title
        captionLabel.stringValue = tutorial.caption
        let steps = tutorial.steps
        if steps != stepLabels.map(\.stringValue) {
            stepLabels.forEach { $0.removeFromSuperview() }
            stepLabels = steps.map { SettingsText.wrapping(ScribbleLabels.body($0, size: 12.5, swatch: .ink)) }
            stepLabels.forEach(addSubview)
        }
        needsLayout = true
        needsDisplay = true
    }

    @objc private func pausePressed() {
        stage.isPaused.toggle()
        pauseButton.isPaused = stage.isPaused
    }

    private var number: (Int) -> NSRect {
        { index in
            let label = self.stepLabels[index].frame
            return NSRect(x: label.minX - Self.numberSize - 8, y: label.minY - 0.5, width: Self.numberSize, height: Self.numberSize)
        }
    }

    /// Where the words end (tests: they fit every time).
    private(set) var textBottom: CGFloat = 0

    override func layout() {
        super.layout()
        let size = Self.pictureSize
        stage.frame = NSRect(x: Self.padding, y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
        pauseButton.frame = NSRect(x: stage.frame.minX + 2, y: stage.frame.maxY - Self.pauseSize - 2, width: Self.pauseSize, height: Self.pauseSize)
        let x = stage.frame.maxX + Self.textGap, width = max(40, bounds.width - x - Self.padding - 6)
        var y = Self.padding + 5
        func place(_ label: NSTextField, _ left: CGFloat, gap: CGFloat) {
            let height = SettingsText.height(label, width - left)
            label.frame = NSRect(x: x + left, y: y, width: width - left, height: height)
            y += height + gap
        }
        place(titleLabel, 0, gap: 5)
        place(captionLabel, 0, gap: 8)
        for label in stepLabels { place(label, Self.numberSize + 8, gap: 5) }
        textBottom = y - 5
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let edge = bounds.insetBy(dx: SettingsMetrics.line / 2, dy: SettingsMetrics.line / 2)
        let path = CGPath(roundedRect: edge, cornerWidth: 14, cornerHeight: 14, transform: nil)
        ScribbleFlat.fill(ctx, path, .pictureStage, dark: dark)
        ScribbleFlat.stroke(ctx, path, .settingsLine, width: SettingsMetrics.line, dark: dark)
        for index in stepLabels.indices {
            let circle = number(index)
            ScribbleFlat.stroke(ctx, CGPath(ellipseIn: circle.insetBy(dx: 0.8, dy: 0.8), transform: nil), .accent, width: 1.4, dark: dark)
            let mark = NSAttributedString(string: stepLabels.count == 1 ? "✓" : "\(index + 1)", attributes: [
                .font: AereTheme.nsBodyFont(size: 10.5, weight: .bold), .foregroundColor: AereTheme.Swatch.accent.nsColor,
            ])
            let size = mark.size()
            mark.draw(at: NSPoint(x: circle.midX - size.width / 2, y: circle.midY - size.height / 2))
        }
    }
}

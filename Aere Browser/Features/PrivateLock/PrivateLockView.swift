//
//  PrivateLockView.swift
//  Aere Browser
//
//  (Apps 2026-12-10) What a locked private window shows instead of its content: dot paper, the window's own traffic
//  lights (closing a locked window is allowed) and a Scribble card "Private Window Locked" with Unlock
//  (`aere.privateLockUnlock`; Return presses it) and a one-line note after a failed or cancelled unlock.
//

import AppKit

@MainActor
final class PrivateLockView: FlippedDrawnView {
    let trafficLights = TrafficLightsView()
    let card = PrivateLockCardView()
    var onUnlock: (() -> Void)? {
        get { card.onUnlock }
        set { card.onUnlock = newValue }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.privateLockView", label: "Private window locked")
        addSubview(trafficLights)
        addSubview(card)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }

    override func layout() {
        super.layout()
        trafficLights.frame = NSRect(x: 18, y: 18, width: TrafficLightsView.fittingWidth, height: TrafficLightsView.buttonSize)
        let size = card.fittingSize
        card.frame = NSRect(x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2 - 20).rounded(),
                            width: size.width, height: size.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ScribbleTexture.fillPaper(ctx, rect: bounds, dark: AereTheme.Swatch.isDark(effectiveAppearance),
                                  scale: window?.backingScaleFactor ?? 2)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 {  // Return, keypad Enter
            card.pressUnlock()
        } else {
            super.keyDown(with: event)
        }
    }

    func setWaiting(_ waiting: Bool) { card.setWaiting(waiting) }
    func setNote(_ text: String) { card.setNote(text) }
}

@MainActor
final class PrivateLockCardView: FlippedDrawnView {
    private let title = ScribbleLabels.title("Private Window Locked", size: 21)
    private let message = ScribbleLabels.body("Unlock with Touch ID or your password to see this window again.", size: 13)
    private(set) lazy var unlockButton = ScribbleNSButton.make("Unlock", identifier: "aere.privateLockUnlock", style: .primary,
                                                               target: self, action: #selector(unlockPressed))
    private let note = ScribbleLabels.body("", size: 12, swatch: .ink)
    var onUnlock: (() -> Void)?

    static let width: CGFloat = 380
    private let padding: CGFloat = 26

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.privateLockCard", label: "Private Window Locked")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        ScribbleLabels.identify(note, "aere.privateLockNote")
        message.lineBreakMode = .byWordWrapping
        message.maximumNumberOfLines = 0
        message.preferredMaxLayoutWidth = Self.width - padding * 2
        note.isHidden = true
        [title, message, unlockButton, note].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var noteText: String { note.stringValue }
    var isWaiting: Bool { !unlockButton.isEnabled }

    override var fittingSize: NSSize {
        let inner = Self.width - padding * 2
        var height = padding + title.fittingSize.height + 12
        height += message.sizeThatFits(NSSize(width: inner, height: 1000)).height + 20
        height += unlockButton.intrinsicContentSize.height
        if !note.isHidden { height += 12 + note.fittingSize.height }
        return NSSize(width: Self.width + AereTheme.shadowOffset, height: height + padding + AereTheme.shadowOffset)
    }

    override func layout() {
        super.layout()
        let inner = Self.width - padding * 2
        var y = padding
        let titleSize = title.fittingSize
        title.frame = NSRect(x: padding, y: y, width: min(inner, titleSize.width), height: titleSize.height)
        y += titleSize.height + 12
        let messageHeight = message.sizeThatFits(NSSize(width: inner, height: 1000)).height
        message.frame = NSRect(x: padding, y: y, width: inner, height: messageHeight)
        y += messageHeight + 20
        let button = unlockButton.intrinsicContentSize
        unlockButton.frame = NSRect(x: padding, y: y, width: max(110, button.width), height: button.height)
        y += button.height + 12
        note.frame = NSRect(x: padding, y: y, width: inner, height: note.fittingSize.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let face = NSRect(x: 0, y: 0, width: Self.width, height: bounds.height - AereTheme.shadowOffset)
        let seed = AereTheme.seed(for: "aere.privateLockCard")
        ScribbleCardPainter.drawCard(ctx, rect: face.insetBy(dx: 1, dy: 1), seed: seed, dark: dark)
        let textWidth = (title.stringValue as NSString).size(withAttributes: [.font: title.font as Any]).width
        ScribbleCardPainter.drawUnderline(ctx, under: title.frame, textWidth: textWidth, seed: seed, dark: dark)
    }

    @objc private func unlockPressed() { pressUnlock() }

    func pressUnlock() { onUnlock?() }

    func setWaiting(_ waiting: Bool) {
        unlockButton.isEnabled = !waiting
        if waiting { setNote("Waiting for Touch ID or your password…", isProblem: false) }
        else if note.stringValue.hasPrefix("Waiting") { setNote("") }
    }

    func setNote(_ text: String, isProblem: Bool = true) {
        note.stringValue = text
        note.textColor = (isProblem ? AereTheme.Swatch.ink : AereTheme.Swatch.inkSecondary).nsColor
        note.isHidden = text.isEmpty
        setAccessibilityValue(text)
        superview?.needsLayout = true
        needsLayout = true
        needsDisplay = true
    }
}

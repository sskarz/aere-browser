//
//  AgentPaneHeader.swift
//  Aere Browser
//
//  (2026-12-25, docs/features/agent-chats-and-folders.md) What stands at the top of a chat: its name, underlined in red, and
//  the rule under them. A chat whose name is on its way shows a small pen writing instead; the name then writes itself in.
//  The state isn't there: the working line in the transcript has it, and so does the pane for VoiceOver.
//

import AppKit

/// A short line being written by a red pen: a name is on its way (the header, the sidebar's row).
final class AgentNamingPen: FlippedView {
    static let size = NSSize(width: 74, height: 20)
    private let mark = InkFeedLayer()
    /// (Tests.)
    var isAnimating: Bool { mark.isAnimating }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(mark)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isHidden: Bool { didSet { updateAnimation() } }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateAnimation()
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        mark.frame = bounds
        mark.configure(geometry: .init(penX: bounds.width - 5, midY: bounds.midY, amplitude: 3.4, wavelength: 17, lineWidth: 1.7, fadeLeft: 22),
                       ink: AereTheme.Swatch.inkSecondary.cgColor(dark: dark), penColor: AereTheme.Swatch.accent.cgColor(dark: dark))
        updateAnimation()
    }

    private func updateAnimation() {
        let runs = window != nil && !isHidden && !AereTheme.reduceMotion
        guard runs != isAnimating else { return }
        if runs { mark.start() } else { mark.stop() }
    }
}

extension NSView {
    /// The view's words appear from left to right, as if written (`run`: the change is on screen; Reduce Motion: they fade in).
    func writeIn(with run: InkSettle, after delay: TimeInterval = 0) {
        guard !run.reduced, bounds.width > 0 else { return run.fadeIn(self) }
        wantsLayer = true
        guard let layer else { return }
        let sheet = ToastMotion.plainLayer()
        sheet.backgroundColor = CGColor(gray: 0, alpha: 1)
        sheet.anchorPoint = CGPoint(x: 0, y: 0.5)
        let reach = bounds.insetBy(dx: -2, dy: -4)
        sheet.bounds = CGRect(origin: .zero, size: reach.size)
        sheet.position = CGPoint(x: reach.minX, y: reach.midY)
        layer.mask = sheet
        ToastMotion.add(ToastMotion.basic("bounds.size.width", from: 0, to: reach.width, duration: AgentPaneNameView.writing, timing: ToastMotion.easeOut),
                        to: sheet, key: "aere.name.write", delay: delay)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay + AgentPaneNameView.writing) { [weak layer] in
            MainActor.assumeIsolated { if layer?.mask === sheet { layer?.mask = nil } }
        }
    }
}

/// The chat's name and its red underline, or the pen while the name is on its way.
final class AgentPaneNameView: FlippedDrawnView {
    let label = AgentPaneRowView.label("Agent", font: AereTheme.nsTitleFont(size: 15, weight: .bold), selectable: false)
    let pen = AgentNamingPen(frame: .zero)
    /// How long a name takes to write itself, and its underline after it.
    static let writing: TimeInterval = 0.45
    /// Room under the words for the underline.
    static let foot: CGFloat = 8
    private(set) var isNaming = false
    private var chat: ObjectIdentifier?
    private var underline: CALayer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        pen.isHidden = true
        [label, pen].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// `chat`: whose name it is. The same chat's new name writes itself in; another chat's is there at once.
    func show(_ name: String, isNaming: Bool = false, of chat: ObjectIdentifier? = nil) {
        let isSame = chat != nil && chat == self.chat, wasNaming = self.isNaming
        self.chat = chat
        guard name != label.stringValue || isNaming != wasNaming else { return }
        // (On screen, else it is there at once.)
        let run = isSame && !isNaming && bounds.width > 0 ? InkSettle(in: self) : nil
        let before = run.flatMap { _ in InkPicture(of: self)?.ghost(bounds, frame: frame) }
        self.isNaming = isNaming
        label.layer?.mask = nil  // (another name came while one was being written)
        label.stringValue = name
        label.toolTip = name  // (a long name is cut short)
        label.isHidden = isNaming
        pen.isHidden = !isNaming
        underline?.removeFromSuperlayer()
        underline = nil
        needsLayout = true
        needsDisplay = true
        superview?.needsLayout = true
        guard let run, let superview else { return }
        // Its new width first: the words are written over it.
        superview.layoutSubtreeIfNeeded()
        if let before {
            superview.addSubview(before, positioned: .below, relativeTo: self)
            run.leave(before)
        }
        // (Hand check: written at once, the new words stood over the old ones for a moment.)
        let delay = before == nil ? 0 : InkSettle.T.fadeOut
        label.writeIn(with: run, after: delay)
        if run.reduced { run.fadeIn(self) } else { writeUnderline(after: delay) }
        run.start()
    }

    /// The width it wants.
    var naturalWidth: CGFloat { isNaming ? AgentNamingPen.size.width : ceil(label.attributedStringValue.size().width) + 6 }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - Self.foot))
        pen.frame = NSRect(x: 0, y: (label.frame.height - AgentNamingPen.size.height) / 2, width: min(bounds.width, AgentNamingPen.size.width),
                           height: AgentNamingPen.size.height)
        needsDisplay = true
    }

    private var wordsWidth: CGFloat { min(label.frame.width, label.attributedStringValue.size().width + 6) }
    private static let seed = AereTheme.seed(for: "aere.agentPane")

    override func draw(_ dirtyRect: NSRect) {
        guard !isNaming, underline == nil, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ScribbleCardPainter.drawUnderline(ctx, under: label.frame, textWidth: wordsWidth, seed: Self.seed,
                                          dark: AereTheme.Swatch.isDark(effectiveAppearance))
    }

    /// The red line follows the words.
    private func writeUnderline(after wait: TimeInterval) {
        wantsLayer = true
        let ink = ScribbleCardPainter.underlineLayer(under: label.frame, textWidth: wordsWidth, seed: Self.seed,
                                                     dark: AereTheme.Swatch.isDark(effectiveAppearance))
        layer?.addSublayer(ink)
        underline = ink
        needsDisplay = true
        let delay = wait + Self.writing * 0.6
        ToastMotion.add(ToastMotion.basic("strokeEnd", from: 0, to: 1, duration: InkSettle.T.underline, timing: ToastMotion.easeOut),
                        to: ink, key: "aere.settle.ink", delay: delay)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay + InkSettle.T.underline) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.underline === ink else { return }
                self.underline = nil
                self.display()
                ink.removeFromSuperlayer()
            }
        }
    }
}

/// The rule between the header and the chat.
final class AgentPaneHeaderRule: FlippedDrawnView {
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(AereTheme.Swatch.rule.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance)))
        ctx.fill(bounds)
    }
}

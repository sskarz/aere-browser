//
//  RemoteGuideKit.swift
//  Aere Browser
//
//  (Your Machines, step 1, 2026-12-22) What the setup guide is made of on both Macs (docs/features/your-machines.md, "The
//  setup guide"): a sheet as tall as its page, and the page's parts under each other.
//

import AppKit
import CoreImage.CIFilterBuiltins

/// One page of the guide: its parts, and buttons at the bottom.
class RemoteGuideView: FlippedDrawnView {
    static let width: CGFloat = 480
    private static let inset: CGFloat = 26

    private(set) var parts: [any SettingsMeasured] = []
    private(set) var buttons: [ScribbleNSButton] = []
    let closeButton: ScribbleNSButton
    /// The page got taller or shorter.
    var onHeight: ((CGFloat) -> Void)?
    var onClose: (() -> Void)?

    init(identifier: String, label: String) {
        closeButton = .flat("Cancel", identifier: identifier + ".close", target: nil, action: #selector(closePressed))
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 200))
        ScribbleLabels.identify(self, identifier, label: label)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        closeButton.target = self
        closeButton.keyEquivalent = "\u{1b}"
        addSubview(closeButton)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func closePressed() { onClose?() }

    /// `close`: what the button that ends the guide says here ("Cancel", or "Done" when nothing is left to do).
    func show(_ parts: [any SettingsMeasured], buttons: [ScribbleNSButton] = [], close: String = "Cancel") {
        for old in self.parts where !parts.contains(where: { $0 === old }) { old.removeFromSuperview() }
        for old in self.buttons where !buttons.contains(old) { old.removeFromSuperview() }
        self.parts = parts
        self.buttons = buttons
        for part in parts where part.superview !== self { addSubview(part) }
        for button in buttons where button.superview !== self { addSubview(button) }
        closeButton.title = close
        // Return presses the page's main button.
        closeButton.keyEquivalent = buttons.isEmpty && close == "Done" ? "\r" : "\u{1b}"
        for button in buttons { button.keyEquivalent = button.style == .primary ? "\r" : "" }
        relayout()
    }

    func relayout() {
        needsLayout = true
        onHeight?(height)
    }

    private static let gap: CGFloat = 12

    var height: CGFloat {
        let inner = Self.width - 2 * Self.inset
        let tall = parts.filter { !$0.isHidden }.map { $0.height(forWidth: inner) }.filter { $0 > 0 }
        return Self.inset + tall.reduce(0) { $0 + $1 + Self.gap } + 8 + closeButton.intrinsicContentSize.height + 20
    }

    override func layout() {
        super.layout()
        let inner = bounds.width - 2 * Self.inset
        var y = Self.inset
        for part in parts where !part.isHidden {
            let height = part.height(forWidth: inner)
            part.frame = NSRect(x: Self.inset, y: y, width: inner, height: height)
            if height > 0 { y += height + Self.gap }
        }
        let size = closeButton.intrinsicContentSize, bottom = bounds.height - 20
        var x = bounds.width - Self.inset
        for button in buttons.reversed() {
            let size = button.intrinsicContentSize
            x -= size.width
            button.frame = NSRect(x: x, y: bottom - size.height, width: size.width, height: size.height)
            x -= 10
        }
        // Alone it is what the page is left with, so it takes the main button's place.
        closeButton.frame = NSRect(x: buttons.isEmpty ? bounds.width - Self.inset - size.width : Self.inset, y: bottom - size.height, width: size.width, height: size.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(AereTheme.Swatch.settingsCard.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance)))
        ctx.fill(bounds)
    }
}

/// Shows a guide as a sheet of a window.
@MainActor
final class RemoteGuideSheet {
    let view: RemoteGuideView
    private var panel: NSPanel?
    private var closed: (() -> Void)?

    init(_ view: RemoteGuideView) { self.view = view }

    var isOpen: Bool { panel != nil }

    func begin(in window: NSWindow, closed: @escaping () -> Void) {
        self.closed = closed
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: RemoteGuideView.width, height: view.height), styleMask: [.titled, .docModalWindow],
                            backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.contentView = view
        panel.isReleasedWhenClosed = false
        // Nothing is lost when Aere quits with the guide open.
        panel.preventsApplicationTerminationWhenModal = false
        self.panel = panel
        view.onHeight = { [weak panel] height in
            guard let panel, abs(panel.contentRect(forFrameRect: panel.frame).height - height) > 0.5 else { return }
            // Its top edge stays where it is.
            var frame = panel.frameRect(forContentRect: NSRect(x: 0, y: 0, width: RemoteGuideView.width, height: height))
            frame.origin = NSPoint(x: panel.frame.minX, y: panel.frame.maxY - frame.height)
            panel.setFrame(frame, display: true)
        }
        view.onClose = { [weak self] in self?.end() }
        window.beginSheet(panel)
        panel.makeFirstResponder(view)
    }

    func end() {
        guard let panel else { return }
        self.panel = nil
        view.onHeight = nil
        if let parent = panel.sheetParent { parent.endSheet(panel) } else { panel.orderOut(nil) }
        let closed = closed
        self.closed = nil
        closed?()
    }
}

// MARK: - Parts

/// Words: a page's title, what stands under it, or what went wrong.
final class RemoteGuideText: FlippedDrawnView, SettingsMeasured {
    let label: NSTextField
    enum Kind { case title, text, problem }

    init(_ text: String, _ kind: Kind = .text, identifier: String? = nil) {
        label = SettingsText.wrapping(ScribbleLabels.body(text, size: kind == .title ? 20 : 13, swatch: kind == .title ? .ink : kind == .problem ? .warningText : .settingsInkSecondary,
                                                          weight: kind == .title ? .bold : .regular))
        super.init(frame: .zero)
        if kind == .title { label.font = AereTheme.nsTitleFont(size: 20, weight: .bold) }
        identifier.map { ScribbleLabels.identify(label, $0) }
        setAccessibilityElement(false)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var text: String {
        get { label.stringValue }
        set { label.stringValue = newValue }
    }

    func height(forWidth width: CGFloat) -> CGFloat { SettingsText.height(label, width) }
    override func layout() { super.layout(); label.frame = bounds }
}

/// A line with a mark at the left (a number, or a tick once it is done), its words, and what helps at the right.
final class RemoteGuideStep: FlippedDrawnView, SettingsMeasured {
    enum Mark: Equatable { case number(Int), todo, done }
    var mark: Mark {
        didSet {
            guard mark != oldValue else { return }
            button?.isHidden = mark == .done
            setAccessibilityValue(mark == .done ? "done" : "")
            needsDisplay = true
            needsLayout = true
        }
    }
    let label: NSTextField
    let note: NSTextField
    let button: ScribbleNSButton?
    private static let markSize: CGFloat = 26, textGap: CGFloat = 12

    init(_ mark: Mark, _ label: String, _ note: String, identifier: String? = nil, button: ScribbleNSButton? = nil) {
        self.mark = mark
        self.label = SettingsText.wrapping(ScribbleLabels.body(label, size: 13.5, swatch: .ink, weight: .bold))
        self.note = SettingsText.note(note)
        self.button = button
        super.init(frame: .zero)
        if let identifier { ScribbleLabels.identify(self, identifier, label: label) }
        setAccessibilityElement(identifier != nil)
        setAccessibilityRole(.group)
        setAccessibilityValue(mark == .done ? "done" : "")
        [self.label, self.note].forEach(addSubview)
        button.map { addSubview($0); $0.isHidden = mark == .done }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func textWidth(_ width: CGFloat) -> CGFloat {
        let shown = button.map { $0.isHidden ? 0 : $0.intrinsicContentSize.width + Self.textGap } ?? 0
        return max(80, width - Self.markSize - Self.textGap - shown)
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        let room = textWidth(width)
        return max(Self.markSize, SettingsText.height(label, room) + SettingsText.height(note, room), button.map { $0.isHidden ? 0 : $0.intrinsicContentSize.height } ?? 0) + 2
    }

    override func layout() {
        super.layout()
        let room = textWidth(bounds.width), x = Self.markSize + Self.textGap
        let first = SettingsText.height(label, room), second = SettingsText.height(note, room)
        let top = ((bounds.height - first - second) / 2).rounded()
        label.frame = NSRect(x: x, y: top, width: room, height: first)
        note.frame = NSRect(x: x, y: top + first, width: room, height: second)
        if let button {
            let size = button.intrinsicContentSize
            button.frame = NSRect(x: bounds.width - size.width, y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let circle = CGRect(x: 1, y: (bounds.height - Self.markSize) / 2 + 1, width: Self.markSize - 2, height: Self.markSize - 2)
        let path = CGPath(ellipseIn: circle, transform: nil)
        switch mark {
        case .number(let number):
            ScribbleFlat.stroke(ctx, path, .ink, width: ScribbleFlat.line, dark: dark)
            let text = String(number) as NSString
            let attributes: [NSAttributedString.Key: Any] = [.font: AereTheme.nsTitleFont(size: 13, weight: .bold), .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark)]
            let size = text.size(withAttributes: attributes)
            text.draw(at: CGPoint(x: circle.midX - size.width / 2, y: circle.midY - size.height / 2), withAttributes: attributes)
        case .todo: ScribbleFlat.stroke(ctx, path, .settingsLine, width: 2, dark: dark)
        case .done:
            ScribbleFlat.fill(ctx, path, .ink, dark: dark)
            let tick = CGMutablePath()
            tick.addLines(between: [CGPoint(x: circle.midX - 5, y: circle.midY + 0.5), CGPoint(x: circle.midX - 1.5, y: circle.midY + 4), CGPoint(x: circle.midX + 5.5, y: circle.midY - 4)])
            ScribbleFlat.stroke(ctx, tick, .onInk, width: 2.2, dark: dark)
        }
    }
}

/// One answer to a page's question: a wide button with a line of explanation.
final class RemoteGuideChoice: ScribbleDrawnButton, SettingsMeasured {
    private let label: NSTextField
    private let note: NSTextField
    private var trackingArea: NSTrackingArea?
    private var isHovering = false { didSet { needsDisplay = true } }
    private let onPick: () -> Void

    init(_ label: String, _ note: String, identifier: String, onPick: @escaping () -> Void) {
        self.label = SettingsText.wrapping(ScribbleLabels.body(label, size: 14, swatch: .ink, weight: .bold))
        self.note = SettingsText.note(note)
        self.onPick = onPick
        super.init(frame: .zero)
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
        ScribbleLabels.identify(self, identifier, label: label)
        setAccessibilityHelp(note)
        [self.label, self.note].forEach { $0.setAccessibilityElement(false); addSubview($0) }
        target = self
        action = #selector(pressed)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func pressed() { onPick() }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHoverArea(&trackingArea, active: .activeInActiveApp)
    }
    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    func height(forWidth width: CGFloat) -> CGFloat {
        let room = width - 56
        return max(58, SettingsText.height(label, room) + SettingsText.height(note, room) + 22)
    }

    override func layout() {
        super.layout()
        let room = bounds.width - 56, first = SettingsText.height(label, room), second = SettingsText.height(note, room)
        let top = ((bounds.height - first - second) / 2).rounded()
        label.frame = NSRect(x: 16, y: top, width: room, height: first)
        note.frame = NSRect(x: 16, y: top + first, width: room, height: second)
    }

    override func draw(_ dirtyRect: NSRect) {
        let edgeRect = bounds.insetBy(dx: 1.2, dy: 1.2)
        guard ScribblePen.isFiniteRect(edgeRect), let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let edge = CGPath(roundedRect: edgeRect, cornerWidth: 12, cornerHeight: 12, transform: nil)
        if isHovering || isHighlighted { ScribbleFlat.fill(ctx, edge, .settingsHover, dark: dark) }
        ScribbleFlat.stroke(ctx, edge, .ink, width: showsKeyboardFocus ? ScribbleFlat.focusLine : ScribbleFlat.line, dark: dark)
        let arrow = CGMutablePath()
        arrow.addLines(between: [CGPoint(x: bounds.maxX - 24, y: bounds.midY - 5), CGPoint(x: bounds.maxX - 19, y: bounds.midY), CGPoint(x: bounds.maxX - 24, y: bounds.midY + 5)])
        ScribbleFlat.stroke(ctx, arrow, .ink, width: 1.8, dark: dark)
    }
}

/// The six digits both Macs show.
final class RemoteGuideCode: FlippedDrawnView, SettingsMeasured {
    let label: NSTextField

    init(_ code: String, identifier: String) {
        label = NSTextField(labelWithString: code)
        super.init(frame: .zero)
        label.font = AereTheme.nsTitleFont(size: 38, weight: .bold)
        label.textColor = AereTheme.Swatch.ink.nsColor
        label.alignment = .center
        ScribbleLabels.identify(label, identifier, label: "Number")
        setAccessibilityElement(false)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func height(forWidth width: CGFloat) -> CGFloat { ceil(label.fittingSize.height) + 12 }
    override func layout() { super.layout(); label.frame = bounds.insetBy(dx: 0, dy: 6) }
}

/// A field the width of the page.
final class RemoteGuideField: FlippedDrawnView, SettingsMeasured {
    let box: ScribbleFieldBox

    init(identifier: String, placeholder: String) {
        box = ScribbleFieldBox(identifier: identifier, placeholder: placeholder)
        super.init(frame: .zero)
        setAccessibilityElement(false)
        addSubview(box)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func height(forWidth width: CGFloat) -> CGFloat { 36 }
    override func layout() { super.layout(); box.frame = bounds }
}

/// The setup link, in a box with its Copy button.
final class RemoteGuideLinkBox: FlippedDrawnView, SettingsMeasured {
    private let title = SettingsText.wrapping(ScribbleLabels.body("Your setup link", size: 13.5, swatch: .ink, weight: .bold))
    private let note = SettingsText.note("")
    private let preview = ScribbleLabels.body("", size: 12.5, swatch: .settingsInkSecondary)
    let button: ScribbleNSButton

    init(button: ScribbleNSButton) {
        self.button = button
        super.init(frame: .zero)
        preview.lineBreakMode = .byTruncatingTail
        preview.maximumNumberOfLines = 1
        // The link is a key: VoiceOver doesn't read it out, and only its start is on screen.
        preview.setAccessibilityElement(false)
        ScribbleLabels.identify(note, "aere.guide.host.linkNote")
        [title, note, preview, button].forEach(addSubview)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(link: String?, note text: String, button title: String) {
        preview.stringValue = link.map { String($0.prefix(26)) + "\u{2026}" } ?? ""
        note.stringValue = text
        button.title = title
        needsLayout = true
    }

    private static let inset: CGFloat = 14

    func height(forWidth width: CGFloat) -> CGFloat {
        let room = width - 2 * Self.inset
        return 2 * Self.inset + SettingsText.height(title, room) + SettingsText.height(note, room) + 9 + button.intrinsicContentSize.height
    }

    override func layout() {
        super.layout()
        let room = bounds.width - 2 * Self.inset
        var y = Self.inset
        for label in [title, note] {
            let height = SettingsText.height(label, room)
            label.frame = NSRect(x: Self.inset, y: y, width: room, height: height)
            y += height
        }
        let size = button.intrinsicContentSize
        button.frame = NSRect(x: bounds.width - Self.inset - size.width, y: y + 9, width: size.width, height: size.height)
        preview.frame = NSRect(x: Self.inset, y: y + 9 + (size.height - 17) / 2, width: room - size.width - 12, height: 17)
    }

    override func draw(_ dirtyRect: NSRect) {
        let edgeRect = bounds.insetBy(dx: 1.2, dy: 1.2)
        guard ScribblePen.isFiniteRect(edgeRect), let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let edge = CGPath(roundedRect: edgeRect, cornerWidth: 12, cornerHeight: 12, transform: nil)
        ScribbleFlat.fill(ctx, edge, .settingsHover, dark: dark)
        ScribbleFlat.stroke(ctx, edge, .ink, width: ScribbleFlat.line, dark: dark)
    }
}

/// (iPhone) The setup link as a picture for the phone's camera. Black on white in dark mode too: cameras want that.
final class RemoteGuideQR: FlippedDrawnView, SettingsMeasured {
    private let note: NSTextField
    private var modules: CGImage?
    private(set) var link: String?
    private static let side: CGFloat = 190

    init(_ words: String = "Or scan this with Aere Agents on your iPhone.", identifier: String = "aere.guide.host.qr") {
        note = SettingsText.note(words)
        super.init(frame: .zero)
        addSubview(note)
        ScribbleLabels.identify(self, identifier, label: "Setup code for your iPhone")
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(link: String) {
        guard link != self.link else { return }
        self.link = link
        modules = Self.modules(of: link)
        needsDisplay = true
    }

    /// One pixel for each square, with the empty edge a reader needs.
    static func modules(of text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "L"
        guard let image = filter.outputImage else { return nil }
        return CIContext(options: [.useSoftwareRenderer: true]).createCGImage(image, from: image.extent)
    }

    func height(forWidth width: CGFloat) -> CGFloat { SettingsText.height(note, width) + 8 + Self.side }

    override func layout() {
        super.layout()
        note.frame = NSRect(x: 0, y: 0, width: bounds.width, height: SettingsText.height(note, bounds.width))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let modules else { return }
        let card = CGRect(x: 0, y: note.frame.maxY + 8, width: Self.side, height: Self.side)
        ctx.addPath(CGPath(roundedRect: card, cornerWidth: 12, cornerHeight: 12, transform: nil))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fillPath()
        ctx.interpolationQuality = .none
        // Upright in a flipped view.
        let place = card.insetBy(dx: 10, dy: 10)
        ctx.saveGState()
        ctx.translateBy(x: 0, y: place.minY + place.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(modules, in: place)
        ctx.restoreGState()
    }
}

//
//  ScribbleForms.swift
//  Aere Browser
//
//  (M6) Form controls for the settings-style cards (Air Traffic Control, content blocking, Boosts,
//  extensions): an on/off toggle, a menu button (a Scribble button that pops an NSMenu whose items carry
//  `aere.*` identifiers), a multi-line code field and the warning banner. All AppKit, so E2E tests find and
//  press them like the rest of the chrome.
//

import AppKit
import Foundation
import SwiftUI

/// A hand-drawn check box. `state` is `.on` / `.off`; a click flips it and sends the action. Its
/// accessibility value is "on" / "off".
class ScribbleToggle: ScribbleDrawnButton {
    /// A check box, or (Settings) a switch at the end of a row.
    enum Look { case box, onOff }
    var look: Look = .box {
        didSet {
            guard look != oldValue else { return }
            setAccessibilitySubrole(look == .onOff ? .switch : nil)
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    var seed = 1 { didSet { needsDisplay = true } }

    init(identifier: String, label: String, isOn: Bool = false, target: AnyObject? = nil, action: Selector? = nil) {
        super.init(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
        isBordered = false
        title = ""
        setButtonType(.pushOnPushOff)
        focusRingType = .none
        seed = AereTheme.seed(for: identifier)
        state = isOn ? .on : .off
        self.target = target
        self.action = action
        ScribbleLabels.identify(self, identifier, label: label)
        toolTip = label
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// (2026-12-10) The tooltip follows a later relabel, as `ScribbleIconButton`'s does.
    override func setAccessibilityLabel(_ label: String?) {
        let mirrored = toolTip == nil || toolTip == accessibilityLabel()
        super.setAccessibilityLabel(label)
        if mirrored { toolTip = label }
    }

    var isOn: Bool {
        get { state == .on }
        set { state = newValue ? .on : .off }
    }

    override var state: NSControl.StateValue {
        didSet {
            setAccessibilityValue(state == .on ? "on" : "off")
            needsDisplay = true
        }
    }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var intrinsicContentSize: NSSize { look == .box ? NSSize(width: 24, height: 24) : Self.switchSize }
    override func accessibilityRole() -> NSAccessibility.Role? { .checkBox }
    /// (M12a, #111) Read from the live state: a click flips the cell's state without going through the `state`
    /// setter above, so a value stored there went stale ("on" after a click turned it off).
    override func accessibilityValue() -> Any? { state == .on ? "on" : "off" }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        guard look == .box else { return drawSwitch(ctx, dark: dark) }
        let box = NSRect(x: 3, y: 3, width: 16, height: 16)
        ScribbleCardPainter.drawCard(ctx, rect: box, seed: seed, dark: dark, radius: 4,
                                     offset: isOn ? 2 : 0, face: isOn ? .ink : .paper, lineWidth: AereTheme.hairline,
                                     wobble: 0.35)
        guard isOn else { return }
        let path = CGMutablePath()
        path.move(to: CGPoint(x: box.minX + 3.5, y: box.midY + 0.5))
        path.addLine(to: CGPoint(x: box.midX - 1, y: box.maxY - 4))
        path.addLine(to: CGPoint(x: box.maxX - 3, y: box.minY + 3.5))
        ctx.addPath(path)
        ctx.setStrokeColor(AereTheme.Swatch.onInk.cgColor(dark: dark))
        ctx.setLineWidth(2)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}

/// A Scribble button that opens a menu ("Little Arc ▾"). The menu is rebuilt on every click by
/// `menuProvider`; tests run an item by identifier through `menu(identifier:)` instead of popping it.
final class ScribbleMenuButton: NSView {
    let button: ScribbleNSButton
    var menuProvider: (() -> NSMenu)?

    init(identifier: String, title: String) {
        button = ScribbleNSButton.make(title, identifier: identifier, target: nil, action: nil)
        super.init(frame: .zero)
        button.target = self
        button.action = #selector(open)
        addSubview(button)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    /// (Settings) Flat, with the two arrows of a pop-up menu.
    func usePopUpLook() {
        button.look = .popUp
        sayChoice()
        invalidateIntrinsicContentSize()
    }

    /// (VoiceOver) A pop-up menu's name says what it is for (its row's); what is chosen in it is its value.
    private func sayChoice() {
        button.setAccessibilityValue(title.trimmingCharacters(in: CharacterSet(charactersIn: " ▾")))
    }

    var title: String {
        get { button.title }
        set {
            button.title = newValue
            switch button.look {
            case .solid, .bare, .row, .stop, .card: button.setAccessibilityLabel(newValue)
            case .popUp: sayChoice()
            case .flat: break
            }
            invalidateIntrinsicContentSize()
            needsLayout = true
            superview?.needsLayout = true
        }
    }

    override var intrinsicContentSize: NSSize { button.intrinsicContentSize }

    override func layout() {
        super.layout()
        button.frame = bounds
    }

    @objc private func open() {
        guard let menu = menuProvider?() else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY + 4), in: self)
    }
}

/// A multi-line Scribble input for code (CSS, JS, rule JSON): monospaced, wraps, Return inserts a line
/// break. The identifier goes on the NSTextField so tests type into it directly.
final class ScribbleCodeBox: ScribbleDrawnView, NSTextFieldDelegate {
    let field = NSTextField(string: "")
    var onChange: (() -> Void)?
    /// For words, not code: Tab goes on to the next field.
    var tabGoesOn = false
    /// (Project instructions) For text longer than the box: the field is as tall as its text, in here.
    private let scroll: NSScrollView?

    /// `font`: monospaced code by default; (Report Bug) a body font for prose.
    init(identifier: String, placeholder: String, font: NSFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
         scrolls: Bool = false) {
        scroll = scrolls ? NSScrollView() : nil
        super.init(frame: .zero)
        ScribbleLabels.makePlain(field, font: font, multiline: true, placeholder: placeholder)
        field.delegate = self
        ScribbleLabels.identify(field, identifier, label: placeholder)
        guard let scroll else {
            addSubview(field)
            return
        }
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = field
        addSubview(scroll)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    var text: String {
        get { field.stringValue }
        set {
            field.stringValue = newValue
            needsLayout = scroll != nil || needsLayout
        }
    }

    override func layout() {
        super.layout()
        let inner = bounds.insetBy(dx: 10, dy: 8)
        guard let scroll else { return field.frame = inner }
        scroll.frame = inner
        let height = ceil(field.sizeThatFits(NSSize(width: inner.width, height: .greatestFiniteMagnitude)).height)
        field.frame = NSRect(x: 0, y: 0, width: inner.width, height: max(inner.height, height))
    }

    func controlTextDidChange(_ obj: Notification) {
        if scroll != nil {
            needsLayout = true
            layoutSubtreeIfNeeded()
            if let editor = field.currentEditor() { editor.scrollRangeToVisible(editor.selectedRange) }
        }
        onChange?()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            textView.insertNewlineIgnoringFieldEditor(nil)
            return true
        }
        if commandSelector == #selector(NSResponder.insertTab(_:)), !tabGoesOn {
            textView.insertTabIgnoringFieldEditor(nil)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            // Esc closes the card the box sits in, unless something in it isn't saved (`leaveForm`).
            enclosing(OverlayCardView.self)?.cancelOperation(nil)
            return true
        }
        return enclosing(OverlayCardView.self)?.movesFocus(by: commandSelector) ?? false
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ScribbleCardPainter.drawCard(ctx, rect: bounds.insetBy(dx: 1, dy: 1),
                                     seed: AereTheme.seed(for: field.identifier?.rawValue ?? "code"), dark: dark, radius: 8,
                                     offset: 0, face: .paper, lineWidth: AereTheme.hairline, wobble: 0.4)
    }
}

/// A one-line warning under a form ("That regular expression doesn't compile."). Hidden while empty; the
/// message is also its accessibility value.
final class ScribbleBanner: ScribbleDrawnView {
    private let label = ScribbleLabels.body("", size: 12, swatch: .warningText, weight: .medium)

    init(identifier: String) {
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: "Problem")
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 3
        addSubview(label)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    var message: String? {
        didSet {
            label.stringValue = message ?? ""
            setAccessibilityValue(message)
            isHidden = (message ?? "").isEmpty
            superview?.needsLayout = true
        }
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        guard !isHidden else { return 0 }
        label.preferredMaxLayoutWidth = width - 14
        return label.fittingSize.height + 8
    }

    override func layout() {
        super.layout()
        label.preferredMaxLayoutWidth = bounds.width - 14
        label.frame = NSRect(x: 14, y: 4, width: bounds.width - 14, height: bounds.height - 8)
    }

    /// A short warning-coloured tick mark at the left, hand drawn.
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let points = ScribblePen.linePoints(from: CGPoint(x: 4, y: 5), to: CGPoint(x: 4, y: bounds.height - 5),
                                            seed: AereTheme.seed(for: identifier?.rawValue ?? "banner"), wobble: 0.4,
                                            step: 4)
        ctx.addPath(ScribblePen.curve(through: points).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.warningText.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.marker)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }
}

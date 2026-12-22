//
//  SyncCard.swift
//  Aere Browser
//
//  (Sync) A question or a notice about sync over a browser window: a title, a line or two, maybe two ways to choose from with
//  what each comes to, and one or two buttons.
//    `<card>.message`, `.option.<n>`, `.result`, `.footnote`, `.secondary`, `.primary`
//

import AppKit

final class SyncCard: OverlayCardView {
    let messageLabel: NSTextField
    private(set) var optionButtons: [SyncOptionButton] = []
    private let resultTitle: NSTextField
    let resultLabel: NSTextField
    private let result: ((Int) -> String)?
    private let footnoteLabel: NSTextField
    private(set) var secondaryButton: ScribbleNSButton?
    private(set) var primaryButton: ScribbleNSButton!
    private(set) var chosen = 0
    /// (#1214) A press meant for the page under it doesn't answer a card that just came up.
    private let ignoresPressesUntil: Date
    var onSecondary: (() -> Void)?
    var onPrimary: (() -> Void)?
    /// It is gone, whichever way.
    var onGone: (() -> Void)?

    init(identifier: String, title: String, message: String, options: [(title: String, detail: String)] = [], resultTitle: String = "",
         result: ((Int) -> String)? = nil, footnote: String = "", secondary: String?, primary: String, guardsFor seconds: TimeInterval = 0.5) {
        messageLabel = SettingsText.wrapping(ScribbleLabels.body(message, size: 13, swatch: .ink))
        self.resultTitle = ScribbleLabels.body(resultTitle, size: 12, swatch: .inkSecondary, weight: .semibold)
        resultLabel = SettingsText.wrapping(ScribbleLabels.body(result?(0) ?? "", size: 13, swatch: .ink, weight: .medium))
        footnoteLabel = SettingsText.wrapping(ScribbleLabels.body(footnote, size: 12))
        self.result = result
        ignoresPressesUntil = AereLaunchOptions.current.isXCTestHost ? .distantPast : Date().addingTimeInterval(seconds)
        super.init(identifier: identifier, title: title)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        for (label, name) in [(messageLabel, "message"), (resultLabel, "result"), (footnoteLabel, "footnote")] { ScribbleLabels.identify(label, "\(identifier).\(name)") }
        optionButtons = options.enumerated().map { index, option in
            let button = SyncOptionButton(identifier: "\(identifier).option.\(index)", title: option.title, detail: option.detail)
            button.target = self
            button.action = #selector(optionPressed(_:))
            button.onMove = { [weak self] step in self?.choose(((self?.chosen ?? 0) + step + options.count) % options.count, focusing: true) }
            return button
        }
        primaryButton = .make(primary, identifier: "\(identifier).primary", style: .primary, target: self, action: #selector(primaryPressed))
        if let secondary { secondaryButton = .make(secondary, identifier: "\(identifier).secondary", target: self, action: #selector(secondaryPressed)) }
        ([messageLabel] + optionButtons + [self.resultTitle, resultLabel, footnoteLabel]).forEach(addSubview)
        secondaryButton.map(addSubview)
        addSubview(primaryButton)
        choose(0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func choose(_ index: Int, focusing: Bool = false) {
        guard optionButtons.indices.contains(index) else { return }
        chosen = index
        for (place, button) in optionButtons.enumerated() {
            button.isChosen = place == index
            button.setAccessibilityValue(place == index ? "selected" : "")
        }
        if focusing { window?.makeFirstResponder(optionButtons[index]) }
        resultLabel.stringValue = result?(index) ?? ""
        needsLayout = true
        (superview as? OverlayView)?.needsLayout = true
    }

    @objc private func optionPressed(_ sender: SyncOptionButton) { optionButtons.firstIndex { $0 === sender }.map { choose($0) } }
    @objc private func primaryPressed() { if Date() >= ignoresPressesUntil { onPrimary?() } }
    @objc private func secondaryPressed() { if Date() >= ignoresPressesUntil { onSecondary?() } }
    /// Esc changes nothing.
    override func cancelOperation(_ sender: Any?) { onCancel?() }

    override func overlayDidDismiss() {
        super.overlayDidDismiss()
        onGone?()
    }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let width = min(optionButtons.isEmpty ? 420 : 470, maxWidth)
        let height = plan(top: 16 + titleLabel.fittingSize.height + 14, left: 0, width: width - 2 * Self.padding - AereTheme.shadowOffset - 2, apply: false)
        return NSSize(width: width, height: height + Self.padding + AereTheme.shadowOffset + 2)
    }

    override func layout() {
        super.layout()
        let rect = contentRect
        _ = plan(top: rect.minY, left: rect.minX, width: rect.width, apply: true)
    }

    /// Puts everything under each other; answers where it ends.
    private func plan(top: CGFloat, left: CGFloat, width: CGFloat, apply: Bool) -> CGFloat {
        var y = top
        func put(_ view: NSView, _ height: CGFloat, gap: CGFloat) {
            view.isHidden = height == 0
            guard height > 0 else { return }
            if apply { view.frame = NSRect(x: left, y: y, width: width, height: height) }
            y += height + gap
        }
        func text(_ label: NSTextField) -> CGFloat {
            guard !label.stringValue.isEmpty else { return 0 }
            label.preferredMaxLayoutWidth = width
            return ceil(label.sizeThatFits(NSSize(width: width, height: .greatestFiniteMagnitude)).height)
        }
        put(messageLabel, text(messageLabel), gap: 14)
        for (index, button) in optionButtons.enumerated() { put(button, button.height(forWidth: width), gap: index == optionButtons.count - 1 ? 14 : 8) }
        put(resultTitle, text(resultTitle), gap: 2)
        // As tall as the longest answer needs, so the card doesn't jump while choosing.
        let shown = resultLabel.stringValue
        let tallest = optionButtons.indices.map { index -> CGFloat in
            resultLabel.stringValue = result?(index) ?? ""
            return text(resultLabel)
        }.max() ?? 0
        resultLabel.stringValue = shown
        put(resultLabel, tallest, gap: 14)
        put(footnoteLabel, text(footnoteLabel), gap: 14)
        y += 2
        let primary = primaryButton.intrinsicContentSize
        if apply {
            primaryButton.frame = NSRect(x: left + width - primary.width, y: y, width: primary.width, height: primary.height)
            if let secondaryButton {
                let size = secondaryButton.intrinsicContentSize
                secondaryButton.frame = NSRect(x: primaryButton.frame.minX - 10 - size.width, y: y, width: size.width, height: size.height)
            }
        }
        return y + primary.height
    }
}

/// One of the ways to choose from: a dot, what it is and what it does.
final class SyncOptionButton: SettingsSidebarButton {
    private let nameLabel: NSTextField
    private let detailLabel: NSTextField
    private static let left: CGFloat = 38

    init(identifier: String, title: String, detail: String) {
        nameLabel = SettingsText.wrapping(ScribbleLabels.body(title, size: 13, swatch: .ink, weight: .semibold))
        detailLabel = SettingsText.wrapping(ScribbleLabels.body(detail, size: 12))
        super.init(identifier: identifier, label: title)
        setAccessibilityRole(.radioButton)
        setAccessibilityHelp(detail)
        [nameLabel, detailLabel].forEach {
            $0.setAccessibilityElement(false)
            addSubview($0)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    func height(forWidth width: CGFloat) -> CGFloat { plan(width: width, apply: false) }

    override func layout() {
        super.layout()
        _ = plan(width: bounds.width, apply: true)
    }

    private func plan(width: CGFloat, apply: Bool) -> CGFloat {
        var y: CGFloat = 9
        for label in [nameLabel, detailLabel] {
            let height = SettingsText.height(label, width - Self.left - 12)
            if apply { label.frame = NSRect(x: Self.left, y: y, width: width - Self.left - 12, height: height) }
            y += height + (label === nameLabel ? 2 : 0)
        }
        return y + 9
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let edge = CGPath(roundedRect: bounds.insetBy(dx: 1.4, dy: 1.4), cornerWidth: 9, cornerHeight: 9, transform: nil)
        if isHovering || isHighlighted { ScribbleFlat.fill(ctx, edge, .settingsHover, dark: dark) }
        ScribbleFlat.stroke(ctx, edge, showsKeyboardFocus ? .accent : isChosen ? .ink : .settingsLine,
                            width: showsKeyboardFocus ? ScribbleFlat.focusLine : ScribbleFlat.line, dark: dark)
        let circle = CGRect(x: 13, y: bounds.midY - 8, width: 16, height: 16)
        ScribbleFlat.stroke(ctx, CGPath(ellipseIn: circle, transform: nil), .ink, width: ScribbleFlat.line, dark: dark)
        if isChosen { ScribbleFlat.fill(ctx, CGPath(ellipseIn: circle.insetBy(dx: 4, dy: 4), transform: nil), .accent, dark: dark) }
    }
}

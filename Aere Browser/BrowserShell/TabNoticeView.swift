//
//  TabNoticeView.swift
//  Aere Browser
//
//  A Scribble card shown inside a tab's page area: crash card, navigation error, JavaScript
//  alert/confirm/prompt and permission prompts. Tab-scoped (like Safari), never app-modal, so one page
//  can't block the rest of the browser. Errors cover the page with paper; dialogs dim it with a paper scrim.
//

import AppKit
import SwiftUI

final class TabNoticeView: ScribbleDrawnView {
    struct ButtonSpec {
        var title: String
        var identifier: String
    }

    struct Content {
        var identifier: String
        var title: String
        var message: String
        var messageIdentifier: String? = nil
        var detail: String? = nil
        var inputDefault: String? = nil
        var inputIdentifier: String? = nil
        var primary: ButtonSpec
        var secondary: ButtonSpec? = nil
        /// (M7) A third, left-aligned button ("Block Dialogs").
        var tertiary: ButtonSpec? = nil
        var coversPage: Bool
        /// (M12c) A card at the top of the page that leaves the page usable: no scrim, clicks outside the card
        /// reach the page, no key equivalents and no focus taken ("Save password?").
        var isBanner = false
        /// (M12e) A permission question a page can trigger from its own click or key handler: no key equivalents, no
        /// focus taken, and button presses in the first `TabNoticeView.answerDelay` seconds are ignored.
        var guardsAnswers = false
    }

    /// (M12e) How long a guarded card ignores its buttons after it appeared.
    static var answerDelay: TimeInterval = 0.5
    private let shownAt = ProcessInfo.processInfo.systemUptime
    /// (M12e) Presses ignored because they came too soon (tests).
    private(set) var ignoredEarlyPresses = 0

    private var acceptsAnswer: Bool {
        guard content.guardsAnswers else { return true }
        guard ProcessInfo.processInfo.systemUptime - shownAt >= Self.answerDelay else {
            ignoredEarlyPresses += 1
            return false
        }
        return true
    }

    var onPrimary: ((String?) -> Void)?
    var onSecondary: (() -> Void)?
    var onTertiary: (() -> Void)?

    let content: Content
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let input: NSTextField?
    private let primaryButton = ScribbleNSButton(frame: .zero)
    private let secondaryButton: ScribbleNSButton?
    private let tertiaryButton: ScribbleNSButton?
    private var cardRect: NSRect = .zero

    /// (#1404) Changes the title and message of a shown notice in place (its buttons and press guard stay as they are).
    func updateText(title: String, message: String) {
        guard titleLabel.stringValue != title || messageLabel.stringValue != message else { return }
        titleLabel.stringValue = title
        messageLabel.stringValue = message
        setAccessibilityLabel(title)
        needsLayout = true
    }

    init(content: Content) {
        self.content = content
        input = content.inputDefault.map { NSTextField(string: $0) }
        secondaryButton = content.secondary == nil ? nil : ScribbleNSButton(frame: .zero)
        tertiaryButton = content.tertiary == nil ? nil : ScribbleNSButton(frame: .zero)
        super.init(frame: .zero)
        ScribbleLabels.identify(self, content.identifier)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(content.title)

        titleLabel.stringValue = content.title
        titleLabel.font = AereTheme.nsTitleFont(size: 21, weight: .bold)
        titleLabel.textColor = AereTheme.Swatch.ink.nsColor
        messageLabel.stringValue = content.message
        messageLabel.font = AereTheme.nsBodyFont(size: 13)
        messageLabel.textColor = AereTheme.Swatch.inkSecondary.nsColor
        if let id = content.messageIdentifier {
            ScribbleLabels.identify(messageLabel, id)
        }
        detailLabel.stringValue = content.detail ?? ""
        detailLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        detailLabel.textColor = AereTheme.Swatch.inkSecondary.nsColor
        detailLabel.lineBreakMode = .byTruncatingMiddle
        detailLabel.isHidden = content.detail == nil
        [titleLabel, messageLabel, detailLabel].forEach(addSubview)

        if let input, let id = content.inputIdentifier {
            ScribbleLabels.identify(input, id)
            input.font = AereTheme.nsBodyFont(size: 14)
            input.isBezeled = true
            input.bezelStyle = .roundedBezel
            input.focusRingType = .none
            input.target = self
            input.action = #selector(primaryClicked)
            addSubview(input)
        }

        configure(primaryButton, spec: content.primary, style: .primary)
        if !content.isBanner, !content.guardsAnswers { primaryButton.keyEquivalent = "\r" }
        primaryButton.action = #selector(primaryClicked)
        if let secondaryButton, let spec = content.secondary {
            configure(secondaryButton, spec: spec, style: .secondary)
            if !content.isBanner, !content.guardsAnswers { secondaryButton.keyEquivalent = "\u{1b}" }
            secondaryButton.action = #selector(secondaryClicked)
        }
        if let tertiaryButton, let spec = content.tertiary {
            configure(tertiaryButton, spec: spec, style: .secondary)
            tertiaryButton.action = #selector(tertiaryClicked)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func configure(_ button: ScribbleNSButton, spec: ButtonSpec, style: ScribbleNSButton.Style) {
        button.title = spec.title
        button.style = style
        button.seed = AereTheme.seed(for: spec.identifier)
        ScribbleLabels.identify(button, spec.identifier, label: spec.title)
        button.target = self
        addSubview(button)
    }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    // Swallow clicks so the page underneath can't be used while a dialog is up.
    override func mouseDown(with event: NSEvent) {}

    /// A banner only takes clicks on its card; the rest of the page works as usual.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard content.isBanner else { return super.hitTest(point) }
        let local = superview.map { convert(point, from: $0) } ?? point
        return cardRect.contains(local) ? super.hitTest(point) : nil
    }

    /// The card's face (tests click its buttons and check its place).
    var cardFrame: NSRect { cardRect }

    func focusDefaultControl() {
        guard !content.isBanner, !content.guardsAnswers else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            window.makeFirstResponder(self.input ?? self.primaryButton)
        }
    }

    @objc private func primaryClicked() {
        guard acceptsAnswer else { return }
        onPrimary?(input?.stringValue)
    }

    @objc private func secondaryClicked() {
        guard acceptsAnswer else { return }
        onSecondary?()
    }
    @objc private func tertiaryClicked() { onTertiary?() }

    override func layout() {
        super.layout()
        let width = min(440, max(240, bounds.width - 48))
        let inner = width - 48
        titleLabel.preferredMaxLayoutWidth = inner
        messageLabel.preferredMaxLayoutWidth = inner
        let titleHeight = titleLabel.fittingSize.height
        let messageHeight = messageLabel.fittingSize.height
        let detailHeight: CGFloat = detailLabel.isHidden ? 0 : 18
        let inputHeight: CGFloat = input == nil ? 0 : 28
        let buttonSize = primaryButton.intrinsicContentSize
        var height: CGFloat = 26 + titleHeight + 14 + messageHeight
        if detailHeight > 0 { height += 8 + detailHeight }
        if inputHeight > 0 { height += 14 + inputHeight }
        height += 20 + buttonSize.height + 22

        let off = AereTheme.shadowOffset
        let y = content.isBanner ? 14 : content.coversPage ? max(24, (bounds.height - height) * 0.38)
            : max(24, (bounds.height - height) * 0.3)
        cardRect = NSRect(x: (bounds.width - width) / 2, y: y, width: width, height: height)
        var cursor = cardRect.minY + 26
        titleLabel.frame = NSRect(x: cardRect.minX + 24, y: cursor, width: inner, height: titleHeight)
        cursor += titleHeight + 14
        messageLabel.frame = NSRect(x: cardRect.minX + 24, y: cursor, width: inner, height: messageHeight)
        cursor += messageHeight
        if detailHeight > 0 {
            cursor += 8
            detailLabel.frame = NSRect(x: cardRect.minX + 24, y: cursor, width: inner, height: detailHeight)
            cursor += detailHeight
        }
        if let input {
            cursor += 14
            input.frame = NSRect(x: cardRect.minX + 24, y: cursor, width: inner, height: inputHeight)
            cursor += inputHeight
        }
        cursor += 20
        var right = cardRect.maxX - 24 + off
        primaryButton.frame = NSRect(x: right - buttonSize.width, y: cursor, width: buttonSize.width, height: buttonSize.height)
        right = primaryButton.frame.minX - 10
        if let secondaryButton {
            let size = secondaryButton.intrinsicContentSize
            secondaryButton.frame = NSRect(x: right - size.width, y: cursor, width: size.width, height: size.height)
        }
        if let tertiaryButton {
            let size = tertiaryButton.intrinsicContentSize
            tertiaryButton.frame = NSRect(x: cardRect.minX + 24, y: cursor, width: size.width, height: size.height)
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        if content.isBanner {
            // No scrim: the page stays readable and usable around the card.
        } else if content.coversPage {
            ScribbleTexture.fillPaper(ctx, rect: bounds, dark: dark, scale: window?.backingScaleFactor ?? 2)
        } else {
            ctx.setFillColor(AereTheme.Swatch.paper.cgColor(dark: dark).copy(alpha: 0.78)!)
            ctx.fill(bounds)
        }
        let seed = AereTheme.seed(for: content.identifier)
        let off = AereTheme.shadowOffset
        let shadow = ScribblePen.roughRoundedRect(cardRect.offsetBy(dx: off, dy: off), radius: AereTheme.cornerRadius,
                                                  seed: seed, wobble: 0.6, outline: false).cgPath
        ScribbleTexture.fillChecker(ctx, area: shadow, color: AereTheme.Swatch.ink.cgColor(dark: dark),
                                    cell: AereTheme.checkerCell)
        ctx.addPath(ScribblePen.roughRoundedRect(cardRect, radius: AereTheme.cornerRadius, seed: seed, wobble: 0.6,
                                                 outline: false).cgPath)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(ScribblePen.roughRoundedRect(cardRect, radius: AereTheme.cornerRadius, seed: seed, wobble: 0.6,
                                                 outline: true).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.line)
        ctx.setLineCap(.round)
        ctx.strokePath()

        // The one red accent: a marker underline under the title, like the cursor in the mark.
        let title = titleLabel.frame
        let underlineWidth = min(title.width, (titleLabel.attributedStringValue.size().width) + 6)
        ctx.addPath(ScribblePen.underline(in: CGRect(x: title.minX - 2, y: title.maxY - 1, width: underlineWidth, height: 6),
                                          seed: seed).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.marker)
        ctx.strokePath()
    }
}

//
//  RemoteAllowCardView.swift
//  Aere Browser
//
//  (Your Machines, step 1, 2026-12-22) "Let Sam's MacBook open this Mac's projects?" (`aere.remoteAllowCard`): the six digits
//  the other Mac shows too, Don't Allow and Allow. Drawn and guarded like the agents' consent card (`AgentConsentCardView`):
//  presses in its first half second don't count, and no key answers it.
//

import AppKit
import SwiftUI

final class RemoteAllowCardView: ScribbleDrawnView {
    static let cardWidth: CGFloat = 420
    nonisolated(unsafe) static var answerGuardDelay: TimeInterval = 0.5

    let code: String
    var onAnswer: ((Bool) -> Void)?
    private let shownAt = ProcessInfo.processInfo.systemUptime
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let codeLabel = NSTextField(labelWithString: "")
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let denyButton = ScribbleNSButton(frame: .zero)
    private let allowButton = ScribbleNSButton(frame: .zero)
    private var cardRect: NSRect = .zero

    init(_ asking: RemoteHost.Asking) {
        let code = asking.code
        self.code = code
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        // It says its name itself: that can't end the quote and go on with words of its own.
        let name = asking.name.filter { !"\u{201C}\u{201D}\"".contains($0) }
        let title = asking.isDirect ? "Connect \u{201C}\(name)\u{201D} and this Mac?" : "Let \u{201C}\(name)\u{201D} open this Mac\u{2019}s projects?"
        ScribbleLabels.identify(self, "aere.remoteAllowCard", label: title)
        setAccessibilityValue(code)
        titleLabel.stringValue = title
        titleLabel.font = AereTheme.nsTitleFont(size: 16, weight: .bold)
        titleLabel.textColor = AereTheme.Swatch.ink.nsColor
        titleLabel.maximumNumberOfLines = 3
        codeLabel.stringValue = code
        codeLabel.alignment = .center
        codeLabel.font = AereTheme.nsTitleFont(size: 30, weight: .bold)
        codeLabel.textColor = AereTheme.Swatch.ink.nsColor
        ScribbleLabels.identify(codeLabel, "aere.remoteAllowCard.code", label: "Number")
        let unasked = asking.unaskedFrom.map { "Connect was just pressed on \($0), your machine on Tailscale. If that wasn\u{2019}t you, press Don\u{2019}t Allow. " } ?? ""
        messageLabel.stringValue = unasked + "Allow it only if your \(asking.itself) shows this number. \(asking.powers) You can remove it in Settings."
        messageLabel.font = AereTheme.nsBodyFont(size: 12)
        messageLabel.textColor = AereTheme.Swatch.inkSecondary.nsColor
        [titleLabel, codeLabel, messageLabel].forEach(addSubview)
        configure(denyButton, "Don\u{2019}t Allow", "aere.remoteAllowCard.deny", .secondary, #selector(denyPressed))
        configure(allowButton, "Allow", "aere.remoteAllowCard.allow", .primary, #selector(allowPressed))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}

    private func configure(_ button: ScribbleNSButton, _ title: String, _ identifier: String, _ style: ScribbleNSButton.Style, _ action: Selector) {
        button.title = title
        button.style = style
        button.seed = AereTheme.seed(for: identifier)
        ScribbleLabels.identify(button, identifier, label: title)
        button.target = self
        button.action = action
        button.refusesFirstResponder = true
        addSubview(button)
    }

    private var acceptsAnswer: Bool { ProcessInfo.processInfo.systemUptime - shownAt >= Self.answerGuardDelay }
    @objc private func denyPressed() { if acceptsAnswer { onAnswer?(false) } }
    @objc private func allowPressed() { if acceptsAnswer { onAnswer?(true) } }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = superview.map { convert(point, from: $0) } ?? point
        guard cardRect.insetBy(dx: -4, dy: -4).contains(local) else { return nil }
        return super.hitTest(point) ?? self
    }

    override func layout() {
        super.layout()
        let width = min(Self.cardWidth, max(280, bounds.width - 48))
        let inner = width - 48
        func height(_ label: NSTextField) -> CGFloat {
            label.preferredMaxLayoutWidth = inner
            return label.sizeThatFits(NSSize(width: inner, height: 300)).height
        }
        let titleHeight = height(titleLabel), codeHeight = height(codeLabel), messageHeight = height(messageLabel)
        let buttonHeight = allowButton.intrinsicContentSize.height
        cardRect = NSRect(x: (bounds.width - width) / 2 - AereTheme.shadowOffset / 2, y: 52, width: width,
                          height: 24 + titleHeight + 14 + codeHeight + 12 + messageHeight + 18 + buttonHeight + 22)
        let left = cardRect.minX + 24
        var y = cardRect.minY + 24
        for (label, height, gap) in [(titleLabel, titleHeight, 14.0), (codeLabel, codeHeight, 12), (messageLabel, messageHeight, 18)] {
            label.frame = NSRect(x: left, y: y, width: inner, height: height)
            y += height + gap
        }
        let deny = denyButton.intrinsicContentSize, allow = allowButton.intrinsicContentSize
        denyButton.frame = NSRect(x: left, y: y, width: deny.width, height: deny.height)
        allowButton.frame = NSRect(x: cardRect.maxX - 24 - allow.width, y: y, width: allow.width, height: allow.height)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: "aere.remoteAllowCard")
        let off = AereTheme.shadowOffset
        func outline(_ rect: NSRect, _ outline: Bool) -> CGPath {
            ScribblePen.roughRoundedRect(rect, radius: AereTheme.cornerRadius, seed: seed, wobble: 0.6, outline: outline).cgPath
        }
        ScribbleTexture.fillChecker(ctx, area: outline(cardRect.offsetBy(dx: off, dy: off), false), color: AereTheme.Swatch.ink.cgColor(dark: dark),
                                    cell: AereTheme.checkerCell)
        ctx.addPath(outline(cardRect, false))
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(outline(cardRect, true))
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.line)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }
}

//
//  AgentPanePermissionCard.swift
//  Aere Browser
//
//  (M18 Phase 5, pane-ui) The agent's own permission question (ACP `session/request_permission`, e.g. "run this
//  command?") as a card in the Agent pane (`aere.agentPane.permissionCard`), above the composer. Guarded like
//  `AgentGrantCardView`: no button answers Return or Esc, presses are ignored for `answerGuardDelay` after the card
//  appears or moves, and the card is never first responder. Buttons are the agent's options,
//  `aere.agentPane.permission.<kind>` (kind = the option's kind, e.g. allow_once, reject_once; a repeated kind gets
//  `.2`). Esc while it is up cancels the turn (the question is answered `.cancelled`), in the pane controller.
//
//  Grants to read / act on sites are NOT asked here: those are Aere's own `AgentGrantCardView` on the agent's tab.
//

import AereAgentKit
import AppKit
import Foundation

final class AgentPanePermissionCard: ScribbleDrawnView {
    /// How long a card ignores its buttons after it appeared or moved (tests lower it, never below zero).
    nonisolated(unsafe) static var answerGuardDelay: TimeInterval = 0.5

    let request: AgentChatPermissionRequest
    var onAnswer: ((String) -> Void)?
    private(set) var ignoredEarlyPresses = 0
    private var shownAt = ProcessInfo.processInfo.systemUptime
    private var lastWindowOrigin: NSPoint?
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private(set) var buttons: [(option: AgentChatPermissionRequest.Option, button: ScribbleNSButton)] = []
    private var cardRect: NSRect = .zero

    init(request: AgentChatPermissionRequest, agentName: String) {
        self.request = request
        super.init(frame: .zero)
        let what = AgentAttentionCaption.singleLine(request.toolCall.title, limit: 120)
        let title = "\(agentName) asks: \(what.isEmpty ? "may it go on?" : what)"
        ScribbleLabels.identify(self, "aere.agentPane.permissionCard", label: title)
        setAccessibilityValue(title)
        titleLabel.stringValue = title
        titleLabel.font = AereTheme.nsTitleFont(size: 14, weight: .bold)
        titleLabel.textColor = AereTheme.Swatch.ink.nsColor
        titleLabel.maximumNumberOfLines = 3
        detailLabel.stringValue = AgentAttentionCaption.singleLine(request.toolCall.detail ?? "", limit: 240)
        detailLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        detailLabel.textColor = AereTheme.Swatch.inkSecondary.nsColor
        detailLabel.maximumNumberOfLines = 3
        detailLabel.isHidden = detailLabel.stringValue.isEmpty
        // (Security audit 2026-12-12) The card shows 240 characters of the command; the rest of a longer one (where a
        // prompt-injected agent could put the harmful part) is in the tooltip, so the person can read all of it first.
        let fullDetail = AgentAttentionCaption.singleLine(request.toolCall.detail ?? "", limit: 4000)
        if fullDetail != detailLabel.stringValue { detailLabel.toolTip = fullDetail }
        [titleLabel, detailLabel].forEach(addSubview)
        var used: [String: Int] = [:]
        for option in request.options.prefix(6) {
            let base = Self.slug(option.kind.isEmpty ? option.id : option.kind)
            used[base, default: 0] += 1
            let id = "aere.agentPane.permission.\(base)\(used[base]! > 1 ? ".\(used[base]!)" : "")"
            let button = ScribbleNSButton(frame: .zero)
            button.title = AgentAttentionCaption.singleLine(option.name, limit: 32)
            button.style = option.kind.hasPrefix("allow") ? .primary : .secondary
            button.seed = AereTheme.seed(for: id)
            ScribbleLabels.identify(button, id, label: button.title)
            button.target = self
            button.action = #selector(pressed(_:))
            button.refusesFirstResponder = true
            addSubview(button)
            buttons.append((option, button))
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func slug(_ text: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789_-")
        let lowered = text.lowercased().map { allowed.contains($0) ? $0 : "_" }
        return String(String(lowered).prefix(32))
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}

    /// Starts the guard again (the card appeared or moved under the pointer).
    func rearmGuard() { shownAt = ProcessInfo.processInfo.systemUptime }

    var acceptsAnswer: Bool {
        guard ProcessInfo.processInfo.systemUptime - shownAt >= Self.answerGuardDelay else {
            ignoredEarlyPresses += 1
            return false
        }
        return true
    }

    @objc private func pressed(_ sender: ScribbleNSButton) {
        guard let match = buttons.first(where: { $0.button === sender }), acceptsAnswer else { return }
        onAnswer?(match.option.id)
    }

    /// The height the card needs at `width`.
    func height(forWidth width: CGFloat) -> CGFloat {
        let inner = max(40, width - 32)
        let titleHeight = titleLabel.sizeThatFits(NSSize(width: inner, height: 200)).height
        let detailHeight = detailLabel.isHidden ? 0 : detailLabel.sizeThatFits(NSSize(width: inner, height: 200)).height + 6
        return 14 + titleHeight + detailHeight + 12 + buttonRowsHeight(inner: inner) + 14 + AereTheme.shadowOffset
    }

    private func buttonRowsHeight(inner: CGFloat) -> CGFloat {
        var rows: CGFloat = 1, x: CGFloat = 0
        let height = buttons.first?.button.intrinsicContentSize.height ?? 28
        for (_, button) in buttons {
            let w = button.intrinsicContentSize.width
            if x > 0, x + w > inner { rows += 1; x = 0 }
            x += w + 6
        }
        return rows * height + (rows - 1) * 6
    }

    override func layout() {
        super.layout()
        if let window {
            let origin = convert(NSPoint.zero, to: nil)
            if let last = lastWindowOrigin, last != origin { rearmGuard() }
            lastWindowOrigin = origin
            _ = window
        }
        let off = AereTheme.shadowOffset
        cardRect = NSRect(x: 0, y: 0, width: bounds.width - off, height: bounds.height - off)
        let inner = max(40, cardRect.width - 32)
        var y: CGFloat = 14
        let titleHeight = titleLabel.sizeThatFits(NSSize(width: inner, height: 200)).height
        titleLabel.frame = NSRect(x: 16, y: y, width: inner, height: titleHeight)
        y += titleHeight
        if !detailLabel.isHidden {
            y += 6
            let h = detailLabel.sizeThatFits(NSSize(width: inner, height: 200)).height
            detailLabel.frame = NSRect(x: 16, y: y, width: inner, height: h)
            y += h
        }
        y += 12
        var x: CGFloat = 16
        for (_, button) in buttons {
            let size = button.intrinsicContentSize
            if x > 16, x + size.width > 16 + inner { x = 16; y += size.height + 6 }
            button.frame = NSRect(x: x, y: y, width: size.width, height: size.height)
            x += size.width + 6
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: "aere.agentPane.permissionCard")
        ScribbleCardPainter.drawCard(ctx, rect: cardRect, seed: seed, dark: dark, anchored: true)
        let width = min(titleLabel.frame.width, titleLabel.attributedStringValue.size().width + 6)
        ScribbleCardPainter.drawUnderline(ctx, under: titleLabel.frame, textWidth: width, seed: seed, dark: dark)
    }
}

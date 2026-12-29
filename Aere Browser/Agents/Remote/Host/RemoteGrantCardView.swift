//
//  RemoteGrantCardView.swift
//  Aere Browser
//
//  (Screen and terminal, 2026-12-29) A device wants a terminal on this Mac, or its screen (`aere.remoteGrantCard`): which device, and for
//  each thing what it may from now on, with what it asked for picked already. Guarded like the other questions about devices
//  (`AgentAskingCardView`): presses in its first half second don't count, and no key answers it.
//
//  `RemoteGrantPicker` is the same line of choices here and in Settings, Your Machines.
//

import AereAgentKit
import AppKit
import SwiftUI

final class RemoteGrantCardView: AgentAskingCardView {
    static let cardWidth: CGFloat = 372
    nonisolated(unsafe) static var answerGuardDelay: TimeInterval = 0.5
    override class var guardDelay: TimeInterval { answerGuardDelay }

    var onAnswer: ((RemoteGrants?) -> Void)?
    private let icon: RemoteMachineIconView
    let pickers: [RemoteGrantPicker]
    private let labels: [NSTextField]
    private let denyButton = ScribbleNSButton(frame: .zero)
    private let allowButton = ScribbleNSButton(frame: .zero)
    private(set) var picked: RemoteGrants

    init(_ asking: RemoteHostGrants.Asking, offers: [RemoteBytesKind]) {
        picked = asking.picked
        icon = RemoteMachineIconView(asking.isPhone ? .phone : RemoteMachineKind(named: asking.name), width: 34)
        let kinds = RemoteGrantPicker.shown.filter(offers.contains)
        pickers = kinds.map { RemoteGrantPicker($0, id: "aere.remoteGrantCard") }
        labels = kinds.map { kind in
            let label = NSTextField(labelWithString: RemoteGrantPicker.title(kind))
            label.font = AereTheme.nsBodyFont(size: 13.5, weight: .medium)
            label.textColor = AereTheme.Swatch.ink.nsColor
            return label
        }
        super.init(cardID: "aere.remoteGrantCard")
        setText(title: asking.name, message: "")
        ScribbleLabels.identify(self, "aere.remoteGrantCard", label: "\(asking.name) wants to use this Mac")
        ([icon, titleLabel] + labels + pickers).forEach(addSubview)
        for picker in pickers {
            picker.show(picked)
            picker.onPick = { [weak self] choice in
                guard let self else { return }
                // One that was under the pointer when the card came up.
                if acceptsAnswer { picked = choice(picked) }
                pickers.forEach { $0.show(self.picked) }
            }
        }
        configure(denyButton, "Don\u{2019}t Allow", "aere.remoteGrantCard.deny", .secondary, #selector(denyPressed))
        configure(allowButton, "Allow", "aere.remoteGrantCard.allow", .primary, #selector(allowPressed))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func denyPressed() { if acceptsAnswer { onAnswer?(nil) } }
    @objc private func allowPressed() { if acceptsAnswer { onAnswer?(picked) } }

    /// Drops in from above, and settles.
    func comeIn() {
        guard !AereTheme.reduceMotion, window != nil else { return }
        alphaValue = 0
        let place = frame
        setFrameOrigin(NSPoint(x: place.minX, y: place.minY + (superview?.isFlipped == true ? -24 : 24)))
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.28
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            animator().alphaValue = 1
            animator().setFrameOrigin(place.origin)
        }
    }

    override func layout() {
        super.layout()
        let width = min(Self.cardWidth, max(280, bounds.width - 48)), inner = width - 48
        let iconSize = icon.intrinsicContentSize
        titleLabel.maximumNumberOfLines = 2
        titleLabel.preferredMaxLayoutWidth = inner - iconSize.width - 12
        let title = titleLabel.sizeThatFits(NSSize(width: inner - iconSize.width - 12, height: 80))
        let head = max(iconSize.height, title.height), buttonHeight = allowButton.intrinsicContentSize.height, rowHeight: CGFloat = 40
        cardRect = NSRect(x: (bounds.width - width) / 2 - AereTheme.shadowOffset / 2, y: 52, width: width,
                          height: 22 + head + 16 + CGFloat(pickers.count) * rowHeight + 12 + buttonHeight + 22)
        let left = cardRect.minX + 24, right = cardRect.maxX - 24
        var y = cardRect.minY + 22
        icon.frame = NSRect(x: left, y: y + (head - iconSize.height) / 2, width: iconSize.width, height: iconSize.height)
        titleLabel.frame = NSRect(x: left + iconSize.width + 12, y: y + (head - title.height) / 2, width: inner - iconSize.width - 12, height: title.height)
        y += head + 16
        for (label, picker) in zip(labels, pickers) {
            let size = picker.intrinsicContentSize, text = label.intrinsicContentSize
            label.frame = NSRect(x: left, y: y + (rowHeight - text.height) / 2, width: right - size.width - 8 - left, height: text.height)
            picker.frame = NSRect(x: right - size.width, y: y + (rowHeight - size.height) / 2, width: size.width, height: size.height)
            y += rowHeight
        }
        y += 12
        let deny = denyButton.intrinsicContentSize, allow = allowButton.intrinsicContentSize
        denyButton.frame = NSRect(x: left, y: y, width: deny.width, height: deny.height)
        allowButton.frame = NSRect(x: right - allow.width, y: y, width: allow.width, height: allow.height)
        needsDisplay = true
    }
}

/// "Off, Look, Control" or "Off, On": one thing a device may on this Mac.
final class RemoteGrantPicker: FlippedDrawnView {
    /// In this order.
    static let shown: [RemoteBytesKind] = [.screen, .terminal]
    static func title(_ kind: RemoteBytesKind) -> String { kind == .screen ? "Screen" : "Terminal" }

    private struct Choice {
        var title: String
        var isOn: (RemoteGrants) -> Bool
        var pick: (RemoteGrants) -> RemoteGrants
    }
    private let kind: RemoteBytesKind
    private let choices: [Choice]
    let buttons: [LibrarySegmentButton]
    /// Changes what a device may to what was pressed.
    var onPick: ((@escaping (RemoteGrants) -> RemoteGrants) -> Void)?
    var isEnabled = true { didSet { buttons.forEach { $0.isEnabled = isEnabled } } }

    /// `id`: `<id>.terminal.On`.
    init(_ kind: RemoteBytesKind, id: String) {
        self.kind = kind
        func screen(_ title: String, _ grant: RemoteScreenGrant) -> Choice { Choice(title: title, isOn: { $0.screen == grant }, pick: { RemoteGrants(screen: grant, terminal: $0.terminal) }) }
        func terminal(_ title: String, _ on: Bool) -> Choice { Choice(title: title, isOn: { $0.terminal == on }, pick: { RemoteGrants(screen: $0.screen, terminal: on) }) }
        choices = kind == .screen ? [screen("Off", .off), screen("Look", .look), screen("Control", .control)] : [terminal("Off", false), terminal("On", true)]
        buttons = choices.map { LibrarySegmentButton(title: $0.title, identifier: "\(id).\(kind.rawValue).\($0.title)") }
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "\(id).\(kind.rawValue)", label: Self.title(kind))
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        for button in buttons {
            button.target = self
            button.action = #selector(pressed(_:))
            addSubview(button)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ grants: RemoteGrants) {
        for (button, choice) in zip(buttons, choices) {
            button.isChosen = choice.isOn(grants)
            if button.isChosen { setAccessibilityValue(choice.title) }
        }
    }

    @objc private func pressed(_ sender: LibrarySegmentButton) {
        guard let index = buttons.firstIndex(where: { $0 === sender }), !sender.isChosen else { return }
        onPick?(choices[index].pick)
    }

    /// As wide as each is when it is the chosen one, so that nothing moves with a press.
    private var widths: [CGFloat] {
        choices.map { max(44, ceil(($0.title as NSString).size(withAttributes: [.font: AereTheme.nsBodyFont(size: 11.5, weight: .semibold)]).width) + 24) }
    }
    override var intrinsicContentSize: NSSize { NSSize(width: widths.reduce(0, +), height: 28) }

    override func layout() {
        super.layout()
        var x: CGFloat = 0
        for (button, width) in zip(buttons, widths) {
            button.frame = NSRect(x: x, y: 0, width: width, height: bounds.height)
            x += width
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.addPath(ScribblePen.roughRoundedRect(bounds.insetBy(dx: 1, dy: 1), radius: 9, seed: AereTheme.seed(for: "aere.remoteGrant.\(kind.rawValue)"), wobble: 0.4, outline: true).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance)))
        ctx.setLineWidth(AereTheme.hairline)
        ctx.strokePath()
    }
}

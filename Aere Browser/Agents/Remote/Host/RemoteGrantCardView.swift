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
    override var isAnsweredFromAfar: Bool { false }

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
        // It says its name itself: that can't end the quote and go on with words of its own.
        func quoted(_ name: String) -> String { "\u{201C}" + name.filter { !"\u{201C}\u{201D}\"".contains($0) } + "\u{201D}" }
        let wish = switch asking.ask {
        case .terminal: "use a terminal on this Mac"
        case .look: "see this Mac\u{2019}s screen"
        case .control: "use this Mac\u{2019}s screen"
        }
        setText(title: "Let \(quoted(asking.name)) \(wish)?", message: asking.oldName.map { "It used to be called \(quoted($0))." } ?? "")
        messageLabel.isHidden = messageLabel.stringValue.isEmpty
        ([icon, titleLabel, messageLabel] + labels + pickers).forEach(addSubview)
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
        titleLabel.preferredMaxLayoutWidth = inner - iconSize.width - 12
        let title = titleLabel.sizeThatFits(NSSize(width: inner - iconSize.width - 12, height: 90))
        let message = messageLabel.isHidden ? .zero : messageLabel.sizeThatFits(NSSize(width: inner - iconSize.width - 12, height: 60))
        let words = title.height + (messageLabel.isHidden ? 0 : 4 + message.height)
        let head = max(iconSize.height, words), buttonHeight = allowButton.intrinsicContentSize.height, rowHeight: CGFloat = 40
        cardRect = NSRect(x: (bounds.width - width) / 2 - AereTheme.shadowOffset / 2, y: 52, width: width,
                          height: 22 + head + 16 + CGFloat(pickers.count) * rowHeight + 12 + buttonHeight + 22)
        let left = cardRect.minX + 24, right = cardRect.maxX - 24
        var y = cardRect.minY + 22
        icon.frame = NSRect(x: left, y: y + (head - iconSize.height) / 2, width: iconSize.width, height: iconSize.height)
        titleLabel.frame = NSRect(x: left + iconSize.width + 12, y: y + (head - words) / 2, width: inner - iconSize.width - 12, height: title.height)
        messageLabel.frame = NSRect(x: titleLabel.frame.minX, y: titleLabel.frame.maxY + 4, width: titleLabel.frame.width, height: message.height)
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

    /// What it is about, drawn before the choices where no word says it (Settings).
    private let icon: GlyphView?
    private static let iconSide: CGFloat = 20, iconGap: CGFloat = 6
    private var start: CGFloat { icon == nil ? 0 : Self.iconSide + Self.iconGap }

    /// `id`: `<id>.terminal.On`.
    init(_ kind: RemoteBytesKind, id: String, hasIcon: Bool = false) {
        self.kind = kind
        icon = hasIcon ? GlyphView(glyph: kind == .screen ? .screen : .terminal) : nil
        func screen(_ title: String, _ grant: RemoteScreenGrant) -> Choice { Choice(title: title, isOn: { $0.screen == grant }, pick: { RemoteGrants(screen: grant, terminal: $0.terminal) }) }
        func terminal(_ title: String, _ on: Bool) -> Choice { Choice(title: title, isOn: { $0.terminal == on }, pick: { RemoteGrants(screen: $0.screen, terminal: on) }) }
        let screens = [screen("Off", .off), screen("Look", .look)] + (RemoteHostGrants.hasControl ? [screen("Control", .control)] : [])
        choices = kind == .screen ? screens : [terminal("Off", false), terminal("On", true)]
        buttons = choices.map { LibrarySegmentButton(title: $0.title, identifier: "\(id).\(kind.rawValue).\($0.title)") }
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "\(id).\(kind.rawValue)", label: Self.title(kind))
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        if let icon {
            icon.toolTip = Self.title(kind)
            addSubview(icon)
        }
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
        // A device that uses this screen can't allow itself, or another one, more. Less, whoever presses: VoiceOver too.
        guard ScreenHands.isPersonHere || index < buttons.firstIndex(where: \.isChosen) ?? 0 else { return }
        onPick?(choices[index].pick)
    }

    /// As wide as each is when it is the chosen one, so that nothing moves with a press.
    private var widths: [CGFloat] {
        choices.map { max(44, ceil(($0.title as NSString).size(withAttributes: [.font: AereTheme.nsBodyFont(size: 11.5, weight: .semibold)]).width) + 24) }
    }
    override var intrinsicContentSize: NSSize { NSSize(width: start + widths.reduce(0, +), height: 28) }

    override func layout() {
        super.layout()
        icon?.frame = NSRect(x: 0, y: ((bounds.height - Self.iconSide) / 2).rounded(), width: Self.iconSide, height: Self.iconSide)
        var x = start
        for (button, width) in zip(buttons, widths) {
            button.frame = NSRect(x: x, y: 0, width: width, height: bounds.height)
            x += width
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let ring = NSRect(x: start, y: 0, width: bounds.width - start, height: bounds.height)
        let faceRect = ring.insetBy(dx: 1, dy: 1)
        guard ScribblePen.isFiniteRect(faceRect), faceRect.width > 1, faceRect.height > 1,
              let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.addPath(ScribblePen.roughRoundedRect(faceRect, radius: 9, seed: AereTheme.seed(for: "aere.remoteGrant.\(kind.rawValue)"), wobble: 0.4, outline: true).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance)))
        ctx.setLineWidth(AereTheme.hairline)
        ctx.strokePath()
    }
}

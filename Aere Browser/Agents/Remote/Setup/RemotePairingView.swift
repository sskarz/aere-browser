//
//  RemotePairingView.swift
//  Aere Browser
//
//  (Your Machines, simpler, 2026-12-23) The question both Macs ask while they are being connected, in the Your Machines page: the six
//  digits, large, whether the other Mac shows the same, and Allow. After it: whose turn it is.
//    `aere.settings.machines.pairing`, `.code`, `.deny`, `.allow`, `.cancel`
//

import AppKit

/// Six digits in six boxes, a little apart in the middle.
final class RemoteDigitsView: NSView {
    var code: String {
        didSet {
            guard code != oldValue else { return }
            setAccessibilityLabel(code.map(String.init).joined(separator: " "))
            needsDisplay = true
        }
    }
    /// "482 913" says where the wider gap is; the space gets no box.
    var boxes: [Character] { code.filter { !$0.isWhitespace } }
    private static let box = CGSize(width: 40, height: 50), gap: CGFloat = 7, middle: CGFloat = 12

    init(_ code: String) {
        self.code = code
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("aere.settings.machines.pairing.code")
        setAccessibilityIdentifier("aere.settings.machines.pairing.code")
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(code.map(String.init).joined(separator: " "))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 6 * Self.box.width + 5 * Self.gap + Self.middle, height: Self.box.height) }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let words: [NSAttributedString.Key: Any] = [.font: AereTheme.nsTitleFont(size: 27, weight: .bold), .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark)]
        var x = (bounds.width - intrinsicContentSize.width) / 2
        for (index, digit) in boxes.enumerated() {
            if index == 3 { x += Self.middle }
            let rect = CGRect(x: x, y: 0, width: Self.box.width, height: Self.box.height).insetBy(dx: 0.8, dy: 0.8)
            let path = CGPath(roundedRect: rect, cornerWidth: 9, cornerHeight: 9, transform: nil)
            ScribbleFlat.fill(ctx, path, .settingsPaper, dark: dark)
            ScribbleFlat.stroke(ctx, path, .ink, width: ScribbleFlat.line, dark: dark)
            let text = String(digit) as NSString, size = text.size(withAttributes: words)
            text.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: words)
            x += Self.box.width + Self.gap
        }
    }
}

final class RemotePairingView: FlippedDrawnView, SettingsMeasured {
    enum Shown: Equatable {
        /// Aere has to be opened there first.
        case opens(name: String)
        /// "Connecting to Mac mini…"
        case reaching(name: String)
        /// Both show the digits; the person here says yes or no.
        case asks(name: String, code: String, isPhone: Bool)
        /// The person here said yes: now the one there.
        case waits(name: String, code: String?)
    }
    private(set) var shown: Shown?
    /// `code`: the digits that were on screen when it was pressed.
    var onAllow: ((_ code: String) -> Void)?
    var onDeny: ((_ code: String) -> Void)?
    var onCancel: (() -> Void)?

    private let digits = RemoteDigitsView("")
    private let spinner = AgentPaneSpinnerView(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
    private let question = SettingsText.wrapping(ScribbleLabels.body("", size: 14, swatch: .ink, weight: .bold))
    private let note = SettingsText.note("")
    private(set) var allowButton: ScribbleNSButton!
    private(set) var denyButton: ScribbleNSButton!
    private(set) var cancelButton: ScribbleNSButton!
    /// The question came up by itself: a press meant for what was there before doesn't count.
    private var askedAt: TimeInterval = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.settings.machines.pairing")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        question.alignment = .center
        note.alignment = .center
        allowButton = .flat("Allow", identifier: "aere.settings.machines.allow", style: .primary, target: self, action: #selector(allowPressed))
        denyButton = .flat("Don\u{2019}t Allow", identifier: "aere.settings.machines.deny", target: self, action: #selector(denyPressed))
        cancelButton = .flat("Cancel", identifier: "aere.settings.machines.cancel", target: self, action: #selector(cancelPressed))
        [digits, spinner, question, note, allowButton, denyButton, cancelButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ new: Shown) {
        guard new != shown else { return }
        shown = new
        var asks = false
        switch new {
        case .opens(let name):
            question.stringValue = "Open Aere on \(name)"
            note.stringValue = "The newest one, at Settings, Your Machines."
            digits.isHidden = true
        case .reaching(let name):
            question.stringValue = "Connecting to \(name)\u{2026}"
            note.stringValue = "It needs a moment to answer."
            digits.isHidden = true
        case .asks(let name, let code, let isPhone):
            asks = true
            askedAt = ProcessInfo.processInfo.systemUptime
            digits.code = code
            digits.isHidden = false
            question.stringValue = "Does \(name) show this number?"
            note.stringValue = isPhone ? "Then it can open this Mac\u{2019}s projects, work with its agents and answer their questions."
                : "Then each Mac can open the other\u{2019}s projects and work with its agents. Press Allow on both."
        case .waits(let name, let code):
            digits.code = code ?? ""
            digits.isHidden = code == nil
            question.stringValue = "Now press Allow on \(name)"
            note.stringValue = "Then you\u{2019}re done."
        }
        setAccessibilityLabel(question.stringValue)
        spinner.isHidden = asks || !digits.isHidden
        allowButton.isHidden = !asks
        denyButton.isHidden = !asks
        cancelButton.isHidden = asks
        settingsHeightChanged()
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    private var code: String? {
        // (A device that uses this screen lets nobody in.)
        guard ScreenHands.isPersonHere, case .asks(_, let code, _) = shown, ProcessInfo.processInfo.systemUptime - askedAt >= RemoteAllowCardView.answerGuardDelay else { return nil }
        return code
    }

    @objc private func allowPressed() { if let code { onAllow?(code) } }
    @objc private func denyPressed() { if let code { onDeny?(code) } }
    @objc private func cancelPressed() { onCancel?() }

    func height(forWidth width: CGFloat) -> CGFloat { plan(width, apply: false) }
    override func layout() { super.layout(); _ = plan(bounds.width, apply: true) }

    private func plan(_ width: CGFloat, apply: Bool) -> CGFloat {
        let text = max(80, min(420, width - 2 * SettingsMetrics.rowInset))
        var y: CGFloat = 20
        func place(_ view: NSView, _ size: NSSize, gap: CGFloat) {
            guard !view.isHidden else { return }
            if apply { view.frame = NSRect(x: ((width - size.width) / 2).rounded(), y: y.rounded(), width: size.width, height: size.height) }
            y += size.height + gap
        }
        place(spinner, NSSize(width: 20, height: 20), gap: 12)
        place(digits, digits.intrinsicContentSize, gap: 14)
        place(question, NSSize(width: text, height: SettingsText.height(question, text)), gap: 3)
        place(note, NSSize(width: text, height: SettingsText.height(note, text)), gap: 14)
        let buttons = [denyButton, allowButton, cancelButton].compactMap { $0 }.filter { !$0.isHidden }, sizes = buttons.map(\.intrinsicContentSize)
        var x = (width - sizes.map(\.width).reduce(0, +) - CGFloat(max(0, buttons.count - 1)) * SettingsMetrics.controlGap) / 2
        for (button, size) in zip(buttons, sizes) {
            if apply { button.frame = NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height) }
            x += size.width + SettingsMetrics.controlGap
        }
        return y + (sizes.map(\.height).max() ?? 0) + 18
    }
}

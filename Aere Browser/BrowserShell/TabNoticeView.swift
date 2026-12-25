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

    /// (Pages 2026-12-13) A user name and a password field, and "Remember in Passwords" when it may be offered.
    struct CredentialSpec {
        var username: String
        var password: String
        var usernameIdentifier: String
        var passwordIdentifier: String
        /// Nil: no "Remember" box.
        var remember: ButtonSpec?
        var rememberByDefault = false
    }

    /// (Pages 2026-12-13) A "Show details" button that reveals more text and one more (risky) button under it.
    struct DisclosureSpec {
        var show: ButtonSpec
        var hideTitle: String
        var text: String
        var textIdentifier: String
        var action: ButtonSpec?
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
        /// (Pages 2026-12-13) A caution line under the message (plain http sign-in), in the warning colour.
        var warning: String? = nil
        var warningIdentifier: String? = nil
        /// (Pages 2026-12-13) A line in the accent colour ("That didn't work").
        var note: String? = nil
        var noteIdentifier: String? = nil
        var credentials: CredentialSpec? = nil
        var disclosure: DisclosureSpec? = nil
        /// (Ink Pop) A small mark before the text ("Pop-up blocked": a window, crossed out).
        var glyph: Glyph? = nil
    }

    enum Glyph { case blockedWindow }

    /// (M12e) How long a guarded card ignores its buttons after it appeared.
    static var answerDelay: TimeInterval = 0.5
    private let shownAt = ProcessInfo.processInfo.systemUptime
    /// (M12e) Presses ignored because they came too soon (tests).
    private(set) var ignoredEarlyPresses = 0

    /// Whether a press counts by now.
    var takesAnswers: Bool { !content.guardsAnswers || ProcessInfo.processInfo.systemUptime - shownAt >= Self.answerDelay }

    private var acceptsAnswer: Bool {
        let isTaken = takesAnswers
        if !isTaken { ignoredEarlyPresses += 1 }
        return isTaken
    }

    var onPrimary: ((String?) -> Void)?
    var onSecondary: (() -> Void)?
    var onTertiary: (() -> Void)?
    /// (Pages 2026-12-13) The primary button of a card with credentials: user name, password, "Remember" ticked.
    var onCredentials: ((String, String, Bool) -> Void)?
    /// (Pages 2026-12-13) The disclosure's own button ("Visit anyway").
    var onDisclosureAction: (() -> Void)?

    let content: Content
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let input: NSTextField?
    private let primaryButton = ScribbleNSButton(frame: .zero)
    private let secondaryButton: ScribbleNSButton?
    private let tertiaryButton: ScribbleNSButton?
    private var cardRect: NSRect = .zero
    private let warningLabel = NSTextField(wrappingLabelWithString: "")
    private let noteLabel = NSTextField(wrappingLabelWithString: "")
    private let usernameBox: ScribbleFieldBox?
    private let passwordBox: SecureFieldBox?
    private let rememberToggle: ScribbleToggle?
    private let rememberLabel = NSTextField(labelWithString: "")
    private let disclosureButton: ScribbleNSButton?
    private let disclosureLabel = NSTextField(wrappingLabelWithString: "")
    private let disclosureActionButton: ScribbleNSButton?
    /// (Pages 2026-12-13) The disclosure is open (tests read it).
    private(set) var isDisclosed = false

    // MARK: Ink Pop (docs/features/toast-motion.md)

    /// A banner drops in from the top of the page and sinks back when it goes; nothing else moves.
    private(set) lazy var motor = ToastMotor(view: self, edge: .top, face: { ($0 as? TabNoticeView)?.cardRect ?? $0.bounds },
                                             picture: { view in
        guard let notice = view as? TabNoticeView else { return view.bounds }
        let card = notice.cardRect, off = AereTheme.shadowOffset
        return NSRect(x: card.minX - 3, y: card.minY - 3, width: card.width + off + 6, height: card.height + off + 6)
    })
    /// The blocked-window glyph: a group (so it can pop and shake) holding the window and the red slash.
    private var glyphGroup: CALayer?
    private(set) var glyphSlash: CAShapeLayer?
    private static let glyphColumn: CGFloat = 32

    /// Put back because its tab came back (a tab switch), not because something new happened: no entrance.
    var entersQuietly = false
    /// Taken away because its tab went (a tab switch or a closed tab), not because the notice ended: no exit.
    var leavesQuietly = false

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        guard content.isBanner, superview != nil, !entersQuietly else { return }
        motor.show(again: false) { [weak self] show in self?.glyphFlourish() }
    }

    override func viewWillMove(toSuperview newSuperview: NSView?) {
        // Going away: its exit plays on a ghost in the page it leaves (only when the notice itself ended).
        if content.isBanner, newSuperview == nil, superview != nil {
            if leavesQuietly { motor.cancelShow() } else { motor.leave(hide: nil) }
        }
        super.viewWillMove(toSuperview: newSuperview)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if content.isBanner { motor.ink.restyle() }
    }

    private func layoutGlyph() {
        guard content.glyph == .blockedWindow else { return }
        let ink = motor.ink
        let group: CALayer
        if let glyphGroup { group = glyphGroup } else {
            group = ink.group()
            group.bounds = CGRect(x: 0, y: 0, width: 30, height: 30)
            let window = ink.stroke(.ink, width: 1.6, in: group)
            let frame = CGRect(x: 5, y: 7.5, width: 20, height: 15)
            let path = CGMutablePath()
            path.addPath(ScribblePen.roughRoundedRect(frame, radius: 3.5, seed: AereTheme.seed(for: "popupGlyph"), wobble: 0.5,
                                                      outline: true).cgPath)
            ScribblePen.stroke(path, CGPoint(x: frame.minX, y: frame.minY + 4.5), CGPoint(x: frame.maxX, y: frame.minY + 4.5),
                               seed: AereTheme.seed(for: "popupGlyph.bar"))
            window.path = path
            let slash = ink.stroke(.accent, width: 2.6, in: group)
            slash.path = ScribblePen.curve(through: ScribblePen.linePoints(from: CGPoint(x: 3, y: 25), to: CGPoint(x: 27, y: 5),
                                                                          seed: AereTheme.seed(for: "popupGlyph.slash"),
                                                                          wobble: 0.4, step: 3)).cgPath
            glyphGroup = group
            glyphSlash = slash
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        group.position = CGPoint(x: cardRect.minX + 24 + 10, y: (titleLabel.frame.minY + messageLabel.frame.maxY) / 2)
        CATransaction.commit()
    }

    /// Pop-up blocked: the glyph pops in, the slash draws across it, a short "nope" shake.
    private func glyphFlourish() {
        typealias T = AereMotion.Timing.Toast
        guard let group = glyphGroup, let slash = glyphSlash else { return }
        ToastMotion.add(ToastMotion.spring("transform.scale", from: 0.3, to: 1, zeta: 0.4, omega: 30, duration: 0.45),
                        to: group, key: "aere.toast.glyphPop", delay: T.glyphAt)
        ToastMotion.add(ToastMotion.basic("opacity", from: 0, to: 1, duration: 0.04, timing: ToastMotion.linear),
                        to: group, key: "aere.toast.glyphIn", delay: T.glyphAt)
        ToastMotion.draw(slash, delay: T.slashStart, duration: T.slash, timing: ToastMotion.easeOut)
        ToastMotion.add(ToastMotion.sampled("transform.translation.x", duration: T.nope, ToastMotionMath.nope),
                        to: group, key: "aere.toast.nope", delay: T.nopeAt)
    }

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
        usernameBox = content.credentials.map { ScribbleFieldBox(identifier: $0.usernameIdentifier, placeholder: "User name") }
        passwordBox = content.credentials.map { SecureFieldBox(identifier: $0.passwordIdentifier, placeholder: "Password") }
        rememberToggle = content.credentials?.remember.map {
            ScribbleToggle(identifier: $0.identifier, label: $0.title, isOn: content.credentials?.rememberByDefault ?? false)
        }
        disclosureButton = content.disclosure == nil ? nil : ScribbleNSButton(frame: .zero)
        disclosureActionButton = content.disclosure?.action == nil ? nil : ScribbleNSButton(frame: .zero)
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

        for (label, text, id, swatch) in [(warningLabel, content.warning, content.warningIdentifier, AereTheme.Swatch.warningText),
                                          (noteLabel, content.note, content.noteIdentifier, AereTheme.Swatch.accent)] {
            label.stringValue = text ?? ""
            label.font = AereTheme.nsBodyFont(size: 12.5, weight: .medium)
            label.textColor = swatch.nsColor
            label.isHidden = text == nil
            if let id { ScribbleLabels.identify(label, id) }
            if text != nil { addSubview(label) }
        }
        if let credentials = content.credentials, let usernameBox, let passwordBox {
            usernameBox.field.stringValue = credentials.username
            passwordBox.field.stringValue = credentials.password
            usernameBox.field.target = self
            usernameBox.field.action = #selector(usernameReturned)
            passwordBox.field.target = self
            passwordBox.field.action = #selector(primaryClicked)
            addSubview(usernameBox)
            addSubview(passwordBox)
            if let rememberToggle, let spec = credentials.remember {
                rememberLabel.stringValue = spec.title
                rememberLabel.font = AereTheme.nsBodyFont(size: 12.5, weight: .medium)
                rememberLabel.textColor = AereTheme.Swatch.ink.nsColor
                addSubview(rememberToggle)
                addSubview(rememberLabel)
            }
        }
        if let disclosure = content.disclosure, let disclosureButton {
            configure(disclosureButton, spec: disclosure.show, style: .secondary)
            disclosureButton.action = #selector(disclosureClicked)
            disclosureLabel.stringValue = disclosure.text
            disclosureLabel.font = AereTheme.nsBodyFont(size: 12.5)
            disclosureLabel.textColor = AereTheme.Swatch.ink.nsColor
            disclosureLabel.isHidden = true
            ScribbleLabels.identify(disclosureLabel, disclosure.textIdentifier)
            addSubview(disclosureLabel)
            if let disclosureActionButton, let action = disclosure.action {
                configure(disclosureActionButton, spec: action, style: .secondary)
                // The one way past the warning reads as a warning, not as a way on.
                disclosureActionButton.labelSwatch = .accent
                disclosureActionButton.action = #selector(disclosureActionClicked)
                disclosureActionButton.isHidden = true
            }
        }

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
    override func mouseUp(with event: NSEvent) {}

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
            if let usernameBox = self.usernameBox, let passwordBox = self.passwordBox {
                // The empty field first; with a saved login typed in, the password (Return logs in).
                window.makeFirstResponder(usernameBox.field.stringValue.isEmpty ? usernameBox.field : passwordBox.field)
                return
            }
            window.makeFirstResponder(self.input ?? self.primaryButton)
        }
    }

    @objc private func primaryClicked() {
        guard acceptsAnswer else { return }
        if let usernameBox, let passwordBox, let onCredentials {
            onCredentials(usernameBox.field.stringValue, passwordBox.field.stringValue, rememberToggle?.isOn ?? false)
            return
        }
        onPrimary?(input?.stringValue)
    }

    /// Return in the user name field moves to the password field.
    @objc private func usernameReturned() {
        guard let passwordBox else { return }
        window?.makeFirstResponder(passwordBox.field)
    }

    @objc private func disclosureClicked() {
        guard let disclosure = content.disclosure, let disclosureButton else { return }
        isDisclosed.toggle()
        disclosureButton.title = isDisclosed ? disclosure.hideTitle : disclosure.show.title
        disclosureButton.setAccessibilityLabel(disclosureButton.title)
        disclosureButton.setAccessibilityValue(isDisclosed ? "open" : "closed")
        disclosureLabel.isHidden = !isDisclosed
        disclosureActionButton?.isHidden = !isDisclosed
        needsLayout = true
    }

    @objc private func disclosureActionClicked() {
        guard isDisclosed else { return }
        onDisclosureAction?()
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
        // (Ink Pop) Room for the glyph before the title and message.
        let shift: CGFloat = content.glyph == nil ? 0 : Self.glyphColumn
        titleLabel.preferredMaxLayoutWidth = inner - shift
        messageLabel.preferredMaxLayoutWidth = inner - shift
        warningLabel.preferredMaxLayoutWidth = inner
        noteLabel.preferredMaxLayoutWidth = inner
        disclosureLabel.preferredMaxLayoutWidth = inner
        let titleHeight = titleLabel.fittingSize.height
        let messageHeight = messageLabel.fittingSize.height
        let warningHeight: CGFloat = warningLabel.isHidden ? 0 : warningLabel.fittingSize.height
        let noteHeight: CGFloat = noteLabel.isHidden ? 0 : noteLabel.fittingSize.height
        let fieldHeight: CGFloat = 32
        let credentialsHeight: CGFloat = usernameBox == nil ? 0 : fieldHeight * 2 + 10 + (rememberToggle == nil ? 0 : 10 + 24)
        let detailHeight: CGFloat = detailLabel.isHidden ? 0 : 18
        let inputHeight: CGFloat = input == nil ? 0 : 28
        let disclosedHeight: CGFloat = isDisclosed ? disclosureLabel.fittingSize.height : 0
        let actionSize = disclosureActionButton?.intrinsicContentSize ?? .zero
        let buttonSize = primaryButton.intrinsicContentSize
        var height: CGFloat = 26 + titleHeight + 14 + messageHeight
        if warningHeight > 0 { height += 8 + warningHeight }
        if noteHeight > 0 { height += 8 + noteHeight }
        if credentialsHeight > 0 { height += 14 + credentialsHeight }
        if detailHeight > 0 { height += 8 + detailHeight }
        if inputHeight > 0 { height += 14 + inputHeight }
        if isDisclosed {
            height += 14 + disclosedHeight
            if disclosureActionButton != nil { height += 12 + actionSize.height }
        }
        height += 20 + buttonSize.height + 22

        let off = AereTheme.shadowOffset
        let y = content.isBanner ? 14 : content.coversPage ? max(24, (bounds.height - height) * 0.38)
            : max(24, (bounds.height - height) * 0.3)
        cardRect = NSRect(x: (bounds.width - width) / 2, y: y, width: width, height: height)
        var cursor = cardRect.minY + 26
        titleLabel.frame = NSRect(x: cardRect.minX + 24 + shift, y: cursor, width: inner - shift, height: titleHeight)
        cursor += titleHeight + 14
        messageLabel.frame = NSRect(x: cardRect.minX + 24 + shift, y: cursor, width: inner - shift, height: messageHeight)
        cursor += messageHeight
        for (label, labelHeight) in [(warningLabel, warningHeight), (noteLabel, noteHeight)] where labelHeight > 0 {
            cursor += 8
            label.frame = NSRect(x: cardRect.minX + 24, y: cursor, width: inner, height: labelHeight)
            cursor += labelHeight
        }
        if let usernameBox, let passwordBox {
            cursor += 14
            usernameBox.frame = NSRect(x: cardRect.minX + 24, y: cursor, width: inner, height: fieldHeight)
            cursor += fieldHeight + 10
            passwordBox.frame = NSRect(x: cardRect.minX + 24, y: cursor, width: inner, height: fieldHeight)
            cursor += fieldHeight
            if let rememberToggle {
                cursor += 10
                rememberToggle.frame = NSRect(x: cardRect.minX + 22, y: cursor, width: 24, height: 24)
                let labelSize = rememberLabel.fittingSize
                rememberLabel.frame = NSRect(x: rememberToggle.frame.maxX + 6, y: cursor + (24 - labelSize.height) / 2,
                                             width: min(labelSize.width, inner - 30), height: labelSize.height)
                cursor += 24
            }
        }
        if detailHeight > 0 {
            cursor += 8
            detailLabel.frame = NSRect(x: cardRect.minX + 24 + shift, y: cursor, width: inner - shift, height: detailHeight)
            cursor += detailHeight
        }
        if let input {
            cursor += 14
            input.frame = NSRect(x: cardRect.minX + 24, y: cursor, width: inner, height: inputHeight)
            cursor += inputHeight
        }
        if isDisclosed {
            cursor += 14
            disclosureLabel.frame = NSRect(x: cardRect.minX + 24, y: cursor, width: inner, height: disclosedHeight)
            cursor += disclosedHeight
            if let disclosureActionButton {
                cursor += 12
                disclosureActionButton.frame = NSRect(x: cardRect.minX + 24, y: cursor, width: actionSize.width,
                                                      height: actionSize.height)
                cursor += actionSize.height
            }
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
        if let disclosureButton {
            let size = disclosureButton.intrinsicContentSize
            disclosureButton.frame = NSRect(x: cardRect.minX + 24, y: cursor, width: size.width, height: size.height)
        }
        needsDisplay = true
        if content.isBanner {
            layoutGlyph()
            motor.layoutDidFinish()
        }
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

/// (Pages 2026-12-13) A boxed password field (characters hidden), drawn like `ScribbleFieldBox`.
final class SecureFieldBox: ScribbleDrawnView {
    let field = NSSecureTextField(string: "")
    private let seed: Int

    init(identifier: String, placeholder: String) {
        seed = AereTheme.seed(for: identifier)
        super.init(frame: .zero)
        ScribbleLabels.makePlain(field, font: AereTheme.nsBodyFont(size: 14), multiline: false, placeholder: placeholder)
        ScribbleLabels.identify(field, identifier, label: placeholder)
        addSubview(field)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let height = field.fittingSize.height
        field.frame = NSRect(x: 10, y: (bounds.height - height) / 2, width: bounds.width - 20, height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ScribbleCardPainter.drawCard(ctx, rect: bounds.insetBy(dx: 1, dy: 1), seed: seed, dark: dark, radius: 8, offset: 0,
                                     face: .paper, lineWidth: AereTheme.hairline, wobble: 0.4)
    }
}

//
//  AINotice.swift
//  Aere Browser
//
//  (M16a) What a feature shows when AI can't answer: a Scribble card (never an alert) with a title, one sentence, and
//  at most one action button.
//    `aere.aiNotice`          the card; its accessibility value is the reason's code (`AIUnavailableReason.code`, or
//                             `AIService.code(failure)` for other failures)
//    `aere.aiNotice.action`   "Turn On…" (opens Settings ▸ AI) or "Open Apple Intelligence Settings…" (recorded, not
//                             opened, under tests); absent when nothing the user can do would help
//    `aere.aiNotice.close`    the × of a notice shown as a toast (`presentAINotice`), which also goes by itself after
//                             `AINoticeView.toastSeconds` (2026-12-17: it used to stay until the next run)
//  Embed it:  `let notice = AINoticeView(failure: failure)`; add it as a subview; size with
//  `notice.height(forWidth:)`. `AINotice.content(for:)` gives the same words for features that draw their own card.
//

import AppKit
import Foundation

nonisolated enum AINotice {
    struct Content: Equatable, Sendable {
        var title: String
        var message: String
        var actionTitle: String?
    }

    static func content(for reason: AIUnavailableReason) -> Content {
        switch reason {
        case .turnedOff:
            Content(title: "On-device AI is off", message: "Turn it on in Settings to use this. It runs on this Mac only.",
                    actionTitle: "Turn On…")
        case .featureOff:
            Content(title: "This AI feature is off", message: "Switch it on in Settings ▸ AI.", actionTitle: "Turn On…")
        case .appleIntelligenceOff:
            Content(title: "Turn on Apple Intelligence",
                    message: "Aere uses Apple's on-device model. Turn on Apple Intelligence in System Settings.",
                    actionTitle: "Open Apple Intelligence Settings…")
        case .modelNotReady:
            Content(title: "The model is still downloading",
                    message: "macOS is still getting Apple Intelligence ready. This works once it has finished.", actionTitle: nil)
        case .deviceNotEligible:
            Content(title: "This Mac can't run Apple's on-device model",
                    message: "On-device AI needs a Mac that supports Apple Intelligence.", actionTitle: nil)
        case .incognito:
            Content(title: "AI isn't used in private windows",
                    message: "Nothing from a private window is read by the model, and nothing is kept.", actionTitle: nil)
        case .powerRestricted:
            Content(title: "Waiting for power",
                    message: "This runs by itself only on power or with the battery at 50 % or more, and not in Low Power Mode or when the Mac is hot.",
                    actionTitle: nil)
        }
    }

    /// Words for any failure; nil for `.cancelled` (the user stopped it, nothing to show).
    static func content(for failure: AIFailure) -> Content? {
        switch failure {
        case .unavailable(let reason): content(for: reason)
        case .tooLong: Content(title: "That is too long for the on-device model", message: "Try a shorter page or a selection.", actionTitle: nil)
        case .unsupportedLanguage: Content(title: "The model doesn't support this language",
                                           message: "Apple's on-device model can't read this page's language.", actionTitle: nil)
        case .blockedBySafety: Content(title: "Blocked by Apple's safety checks", message: "The model won't work on this text.", actionTitle: nil)
        case .refused: Content(title: "The model declined", message: "It would not answer this one.", actionTitle: nil)
        case .busy: Content(title: "The model is busy", message: "Try again in a moment.", actionTitle: nil)
        case .cancelled: nil
        case .timedOut: Content(title: "That took too long", message: "The model didn't answer in time.", actionTitle: nil)
        case .malformedOutput: Content(title: "The answer couldn't be used", message: "The model answered in a shape Aere didn't expect. Try again.", actionTitle: nil)
        case .failed: Content(title: "The model couldn't do that", message: "Something went wrong on this Mac. Try again.", actionTitle: nil)
        }
    }
}

final class AINoticeView: NSView {
    let reason: AIUnavailableReason?
    private let titleLabel = ScribbleLabels.title("", size: 15)
    private let messageLabel = ScribbleLabels.body("", size: 12, swatch: .inkSecondary)
    private(set) var actionButton: ScribbleNSButton?
    /// The × of a toast (`showsCloseButton`); nil inside cards, which close with their card.
    private(set) var closeButton: ScribbleIconButton?
    /// Replaces the default action (`AIService.performNoticeAction`).
    var onAction: (() -> Void)?
    /// How long a toast stays (test hook). Long enough to read it and reach its button.
    static var toastSeconds: TimeInterval = 10
    private var hideWork: DispatchWorkItem?
    /// (Ink Pop) Only a notice shown as a toast (`presentAINotice`) moves; one inside a feature card doesn't.
    private(set) var motor: ToastMotor?
    /// The three waiting dots (ink, ink, red) beside the title of "still downloading" (`showsWaitingDots`).
    private(set) var waitingDots: [CAShapeLayer] = []
    private static let dotsColumn: CGFloat = 30

    /// (Ink Pop) Makes the notice a moving toast: it rises from the bottom and sinks away; with `waiting`, three dots
    /// beside the title wave while it shows. Before sizing it (the text moves over for the dots).
    func becomeToast(waiting: Bool) {
        guard motor == nil else { return }
        let motor = ToastMotor(view: self, edge: .bottom, face: { view in
            NSRect(x: 1.5, y: 1.5, width: view.bounds.width - AereTheme.shadowOffset - 3,
                   height: view.bounds.height - AereTheme.shadowOffset - 3)
        })
        self.motor = motor
        if waiting {
            waitingDots = (0..<3).map { motor.ink.dot($0 == 2 ? .accent : .ink, radius: 2.4) }
        }
        needsLayout = true
        motor.show(again: false) { [weak self] show in self?.wave() }
    }

    private var textInset: CGFloat { waitingDots.isEmpty ? 0 : Self.dotsColumn }

    /// The dots' gentle wave (each 4 pt up, staggered), repeating on the render server while the notice shows.
    private func wave() {
        typealias T = AereMotion.Timing.Toast
        let period = 1 / T.waveHz
        for (i, dot) in waitingDots.enumerated() {
            let animation = ToastMotion.sampled("transform.translation.y", duration: period, count: 36) {
                -ToastMotionMath.wave($0, index: i, hz: T.waveHz, height: Double(T.waveHeight))
            }
            animation.repeatCount = .infinity
            animation.isRemovedOnCompletion = false
            ToastMotion.add(animation, to: dot, key: "aere.toast.wave", delay: T.waveStart)
        }
    }

    convenience init?(failure: AIFailure) {
        guard let content = AINotice.content(for: failure) else { return nil }
        var reason: AIUnavailableReason?
        if case .unavailable(let known) = failure { reason = known }
        self.init(content: content, reason: reason, code: AIService.code(failure))
    }

    convenience init(reason: AIUnavailableReason) {
        self.init(content: AINotice.content(for: reason), reason: reason, code: reason.code)
    }

    private init(content: AINotice.Content, reason: AIUnavailableReason?, code: String) {
        self.reason = reason
        super.init(frame: NSRect(x: 0, y: 0, width: 320, height: 90))
        ScribbleLabels.identify(self, "aere.aiNotice", label: content.title)
        setAccessibilityValue(code)
        titleLabel.stringValue = content.title
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.maximumNumberOfLines = 2
        messageLabel.stringValue = content.message
        messageLabel.lineBreakMode = .byWordWrapping
        messageLabel.maximumNumberOfLines = 4
        addSubview(titleLabel)
        addSubview(messageLabel)
        if let actionTitle = content.actionTitle {
            let button = ScribbleNSButton.make(actionTitle, identifier: "aere.aiNotice.action", style: .primary,
                                               target: self, action: #selector(actionPressed))
            actionButton = button
            addSubview(button)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    // MARK: Toast

    /// Adds the × (`aere.aiNotice.close`) a floating notice needs; set before sizing it (the title makes room for it).
    var showsCloseButton: Bool {
        get { closeButton != nil }
        set {
            guard newValue != showsCloseButton else { return }
            if newValue {
                let button = ScribbleIconButton(glyph: .close, identifier: "aere.aiNotice.close", label: "Dismiss")
                button.target = self
                button.action = #selector(closePressed)
                button.toolTip = "Dismiss"
                closeButton = button
                addSubview(button)
            } else {
                closeButton?.removeFromSuperview()
                closeButton = nil
            }
            needsLayout = true
        }
    }

    /// True while the notice will hide by itself (test hook).
    var isDismissScheduled: Bool { hideWork.map { !$0.isCancelled } ?? false }

    /// Hides the notice after `seconds`, replacing a pending timer. While the pointer rests on it (on its way to "Turn
    /// On…"), it waits a little longer.
    func dismiss(after seconds: TimeInterval) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.isPointerInside { self.dismiss(after: 2) } else { self.dismiss() }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private var isPointerInside: Bool {
        guard let window, window.isVisible else { return false }
        return bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    @objc private func closePressed() { dismiss() }

    /// Removes the notice now (its timer goes with it). (Ink Pop) A toast's exit plays on a ghost unless `animated` is
    /// false (replaced by another notice).
    func dismiss(animated: Bool = true) {
        hideWork?.cancel()
        guard animated, let motor else { return removeFromSuperview() }
        motor.leave { self.removeFromSuperview() }
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if superview == nil { hideWork?.cancel() }
    }

    private static let pad: CGFloat = 16
    /// The × beside the title.
    private static let closeSide: CGFloat = 22

    /// The title's width: the text column, less the × when there is one.
    private func titleWidth(_ textWidth: CGFloat) -> CGFloat {
        closeButton == nil ? textWidth : textWidth - Self.closeSide - 4
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        let textWidth = width - 2 * Self.pad - AereTheme.shadowOffset - textInset
        titleLabel.preferredMaxLayoutWidth = titleWidth(textWidth)
        messageLabel.preferredMaxLayoutWidth = textWidth
        var height = Self.pad + titleLabel.fittingSize.height + 6 + messageLabel.fittingSize.height + Self.pad
        if actionButton != nil { height += 34 + 10 }
        return ceil(height + AereTheme.shadowOffset)
    }

    @objc private func actionPressed() {
        if let onAction { onAction(); return }
        guard let reason else { return }
        AereAppController.shared.aiService.performNoticeAction(for: reason)
    }

    override func layout() {
        super.layout()
        let inset = textInset
        let width = bounds.width - 2 * Self.pad - AereTheme.shadowOffset - inset
        let x = Self.pad + inset
        titleLabel.preferredMaxLayoutWidth = titleWidth(width)
        messageLabel.preferredMaxLayoutWidth = width
        var y = Self.pad
        let titleHeight = titleLabel.fittingSize.height
        titleLabel.frame = NSRect(x: x, y: y, width: titleWidth(width), height: titleHeight)
        closeButton?.frame = NSRect(x: x + width - Self.closeSide + 4, y: Self.pad - 3,
                                    width: Self.closeSide, height: Self.closeSide)
        y += titleHeight + 6
        let messageHeight = messageLabel.fittingSize.height
        messageLabel.frame = NSRect(x: x, y: y, width: width, height: messageHeight)
        y += messageHeight + 10
        if let actionButton {
            actionButton.frame = NSRect(x: x, y: y, width: min(width, actionButton.intrinsicContentSize.width + 6), height: 34)
        }
        // The waiting dots sit in their column, on the title's first line.
        let lineMiddle = titleLabel.frame.minY + (titleLabel.font.map { ceil($0.ascender - $0.descender + $0.leading) } ?? 18) / 2
        for (i, dot) in waitingDots.enumerated() {
            dot.position = CGPoint(x: Self.pad - 0.5 + CGFloat(i) * 8, y: lineMiddle)
        }
        motor?.layoutDidFinish()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        motor?.ink.restyle()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let face = CGRect(x: 1.5, y: 1.5, width: bounds.width - AereTheme.shadowOffset - 3, height: bounds.height - AereTheme.shadowOffset - 3)
        ScribbleCardPainter.drawCard(ctx, rect: face, seed: AereTheme.seed(for: "aere.aiNotice"), dark: dark)
    }
}

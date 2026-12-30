//
//  UndoToastView.swift
//  Aere Browser
//
//  The "<what happened>   [Undo]" notice at the bottom of the page card, shared by Tidy Tabs (`TidyUndoNoticeView`),
//  Tidy Tab Titles (`TidyTitlesUndoNoticeView`) and everything that is deleted (`ItemUndoToast`, Design/ItemRemoval.swift):
//  they differ only in their ids, label and card seed.
//

import AppKit
import SwiftUI

class UndoToastView: NSView {
    private let label = ScribbleLabels.body("", size: 13, swatch: .ink, weight: .semibold)
    private var button: ScribbleNSButton!
    private var hideWork: DispatchWorkItem?
    private let seedName: String
    var onUndo: (() -> Void)?
    private(set) var message = ""
    /// (Agent experience PR B) An optional second button before Undo ("Show in Finder" after Delete project).
    private(set) var linkButton: ScribbleNSButton?
    private var onLink: (() -> Void)?
    /// (Ink Pop) Rises from the bottom; its exit and Undo's flourish play on a ghost (docs/features/toast-motion.md).
    private(set) lazy var motor = ToastMotor(view: self, edge: .bottom, face: { view in
        let off = AereTheme.compactShadowOffset
        return NSRect(x: 1, y: 1, width: view.bounds.width - off - 2, height: view.bounds.height - off - 2)
    })
    /// The red strike through a deletion's quoted name (hidden when there is none).
    private(set) lazy var strike = motor.ink.stroke(.accent, width: 2.2)

    init(identifier: String, label accessibilityLabel: String, undoIdentifier: String, seedName: String) {
        self.seedName = seedName
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: accessibilityLabel)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        button = ScribbleNSButton.make("Undo", identifier: undoIdentifier, style: .primary, target: self,
                                       action: #selector(undoPressed))
        addSubview(button)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}

    /// Adds "Show in Finder"-like button before Undo (before `present`).
    func addLink(_ title: String, identifier: String, action: @escaping () -> Void) {
        let link = ScribbleNSButton.make(title, identifier: identifier, style: .secondary, target: self, action: #selector(linkPressed))
        addSubview(link)
        linkButton = link
        onLink = action
    }

    @objc private func linkPressed() { onLink?() }

    /// The Undo button's title ("Undo · 8").
    var undoTitle: String {
        get { button.title }
        set {
            hasOwnUndoTitle = true
            guard button.title != newValue else { return }
            let apply = { [self] in
                button.title = newValue
                button.invalidateIntrinsicContentSize()
                needsLayout = true
            }
            // (Ink Pop) The count rolls up while the toast shows ("Undo · 8" → "Undo · 7").
            let old = button.title
            guard motor.isShowing, let plan = ToastMotion.plan(for: self), !plan.reduced else { return apply() }
            apply()
            layoutSubtreeIfNeeded()
            rollCount(from: old, to: newValue)
        }
    }

    /// The last count roll (a newer one replaces it).
    private(set) weak var countRoll: CALayer?

    /// Two small text layers slide over the changed end of the title (after the part both share), in the button's
    /// face colour: no snapshot, nothing drawn again.
    private func rollCount(from old: String, to new: String) {
        let shared = String(zip(old, new).prefix { $0.0 == $0.1 }.map(\.0))
        let oldEnd = String(old.dropFirst(shared.count)), newEnd = String(new.dropFirst(shared.count))
        guard !newEnd.isEmpty || !oldEnd.isEmpty else { return }
        let font = button.titleFont
        let measure = { (text: String) in (text as NSString).size(withAttributes: [.font: font]) }
        let b = button.frame
        let face = CGRect(x: b.minX, y: b.minY, width: b.width - 2, height: b.height - 2)
        let size = measure(new)
        let textX = face.midX - size.width / 2 + measure(shared).width
        let rect = CGRect(x: textX - 1, y: face.minY + 4, width: max(measure(oldEnd).width, measure(newEnd).width) + 3,
                          height: face.height - 8)
        guard rect.width > 2, rect.height > 2 else { return }
        countRoll = ToastMotion.rollText(oldEnd, to: newEnd, font: font, color: motor.ink.color(.onInk), face: motor.ink.color(.ink),
                                         in: rect, textLeft: textX, textTop: face.midY - size.height / 2, host: motor.ink.root, up: true,
                                         duration: AereMotion.Timing.Toast.countRoll,
                                         scale: window?.backingScaleFactor ?? 2, replacing: countRoll)
    }

    /// Toasts that never set `undoTitle` keep the fixed size they always had (PerfAndDeadCodeE2ETests+Features).
    private var hasOwnUndoTitle = false
    private var undoWidth: CGFloat { hasOwnUndoTitle ? max(64, ceil(button.intrinsicContentSize.width)) + 8 : 64 }
    private var linkWidth: CGFloat { linkButton.map { ceil($0.intrinsicContentSize.width) + 8 } ?? 0 }

    func present(_ message: String, seconds: TimeInterval, in host: NSView, anchor: NSRect) {
        self.message = message
        label.stringValue = message
        setAccessibilityValue(message)
        let off = AereTheme.compactShadowOffset
        let buttonWidth: CGFloat = undoWidth + linkWidth
        let width = min(max(260, anchor.width - 40), ceil(label.fittingSize.width) + buttonWidth + 56 + off)
        let height: CGFloat = 46 + off
        frame = NSRect(x: (anchor.midX - width / 2).rounded(), y: (anchor.maxY - height - 16).rounded(), width: width, height: height)
        autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]
        host.addSubview(self)
        needsLayout = true
        let work = DispatchWorkItem { [weak self] in self?.fadeOut() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
        // (Ink Pop) A deletion's quoted name is struck through in red ink.
        motor.show(again: false) { [weak self] _ in
            guard let self, !strike.isHidden else { return }
            typealias T = AereMotion.Timing.Toast
            ToastMotion.draw(strike, delay: T.strikeStart, duration: T.strike)
        }
    }

    /// (Ink Pop) Its button undoes something (an "OK" notice has nothing to undo, so it just leaves).
    var playsUndoFlourish = true

    @objc private func undoPressed() {
        hideWork?.cancel()
        guard playsUndoFlourish else { return motor.leave { self.onUndo?() } }
        // (Ink Pop) The owner takes the toast away in `onUndo`, at once as before; a ghost plays the strike un-drawing,
        // a red arrow looping back over the button, a hop and the exit. No ghost if the owner keeps the toast.
        motor.leave(extra: { [weak self] ghost, dark in self?.undoFlourish(ghost, dark: dark) ?? 0 }) { self.onUndo?() }
    }

    /// Undo's flourish on the ghost; returns when the exit starts.
    private func undoFlourish(_ ghost: ToastGhost, dark: Bool) -> TimeInterval {
        typealias T = AereMotion.Timing.Toast
        if let strike = ghost.copy(of: strike) {
            strike.strokeEnd = 0
            ToastMotion.add(ToastMotion.basic("strokeEnd", from: 1, to: 0, duration: T.unstrike), to: strike,
                            key: "aere.toast.unstrike", delay: T.unstrikeStart)
        }
        // The curly arrow: a loop back over the Undo button, then its head.
        let b = button.frame
        let cx = b.midX - 2, cy = b.minY - 2
        var points: [CGPoint] = []
        for i in 0...30 {
            let a = CGFloat.pi * 0.1 + CGFloat(i) / 30 * CGFloat.pi * 1.55
            points.append(CGPoint(x: cx - cos(a) * 26, y: cy - sin(a) * 9))
        }
        let arrow = ToastMotion.shapeLayer(stroke: AereTheme.Swatch.accent.cgColor(dark: dark), width: 2)
        arrow.frame = ghost.ink.bounds
        arrow.path = ScribblePen.curve(through: points).cgPath
        let draw = T.undoArrow * 0.6
        ToastMotion.add(ToastMotion.basic("strokeEnd", from: 0, to: 1, duration: draw, timing: ToastMotion.easeOut),
                        to: arrow, key: "aere.toast.arrow", delay: T.undoArrowStart)
        let end = points[points.count - 1]
        let head = ToastMotion.shapeLayer(stroke: AereTheme.Swatch.accent.cgColor(dark: dark), width: 2)
        head.frame = ghost.ink.bounds
        let headPath = CGMutablePath()
        headPath.move(to: CGPoint(x: end.x - 4, y: end.y - 4))
        headPath.addLine(to: end)
        headPath.addLine(to: CGPoint(x: end.x + 4.5, y: end.y - 3))
        head.path = headPath
        // The arrow fades over the last 40 %; its head appears halfway.
        for (layer, values, times) in [(arrow, [1, 1, 0], [0, 0.6, 1]), (head, [0, 0, 1, 1, 0], [0, 0.5, 0.52, 0.6, 1])] {
            layer.opacity = 0
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = values
            fade.keyTimes = times.map { NSNumber(value: $0) }
            fade.duration = T.undoArrow
            ToastMotion.add(fade, to: layer, key: "aere.toast.arrowFade", delay: T.undoArrowStart)
            ghost.ink.addSublayer(layer)
        }
        // A small hop.
        ToastMotion.add(ToastMotion.sampled("transform.translation.y", duration: T.undoHop) {
            Double(ghost.up(CGFloat(ToastMotionMath.hop($0, duration: T.undoHop, height: Double(T.undoHopHeight)))))
        }, to: ghost.layer, key: "aere.toast.hop", delay: T.undoHopStart)
        return T.undoExitStart
    }

    /// A notice that is replaced or removed has no timer left behind (QA finding, feature doc). Test hook: the fade is still scheduled.
    var isFadeScheduled: Bool { hideWork.map { !$0.isCancelled } ?? false }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if superview == nil { hideWork?.cancel() }
    }

    /// (Ink Pop) It goes at once, as under the test host before; the exit plays on a ghost.
    private func fadeOut() {
        motor.leave { self.removeFromSuperview() }
    }

    override func layout() {
        super.layout()
        let off = AereTheme.compactShadowOffset
        let buttonWidth: CGFloat = undoWidth - (hasOwnUndoTitle ? 8 : 0)
        let buttonHeight: CGFloat = 28
        button.frame = NSRect(x: bounds.width - off - buttonWidth - 12, y: (bounds.height - off - buttonHeight) / 2,
                              width: buttonWidth, height: buttonHeight)
        var labelEnd = button.frame.minX
        if let linkButton {
            let w = linkWidth - 8
            linkButton.frame = NSRect(x: button.frame.minX - 8 - w, y: button.frame.minY, width: w, height: buttonHeight)
            labelEnd = linkButton.frame.minX
        }
        let labelHeight = label.fittingSize.height
        label.frame = NSRect(x: 16, y: (bounds.height - off - labelHeight) / 2,
                             width: max(0, labelEnd - 24), height: labelHeight)
        let shown = label.fitted(message)
        if label.stringValue != shown { label.stringValue = shown }
        layoutStrike()
        motor.layoutDidFinish()
    }

    /// The strike's path: through the quoted name of a deletion, as far as the label shows it.
    private func layoutStrike() {
        let message = label.stringValue
        guard let range = ToastMotionMath.strikeRange(in: message), let font = label.font else {
            strike.isHidden = true
            return
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        let start = label.frame.minX + 2 + (String(message[..<range.lowerBound]) as NSString).size(withAttributes: attributes).width
        let end = min(label.frame.maxX - 2, start + (String(message[range]) as NSString).size(withAttributes: attributes).width)
        guard end - start > 6 else {
            strike.isHidden = true
            return
        }
        strike.isHidden = false
        let y = label.frame.midY + 0.5
        let points = ScribblePen.linePoints(from: CGPoint(x: start - 2, y: y + 1), to: CGPoint(x: end + 2, y: y - 1),
                                            seed: AereTheme.seed(for: "undoToast.strike"), wobble: 0.5, step: 3)
        strike.path = ScribblePen.curve(through: points).cgPath
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        motor.ink.restyle()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let off = AereTheme.compactShadowOffset
        let face = NSRect(x: 1, y: 1, width: bounds.width - off - 2, height: bounds.height - off - 2)
        ScribbleCardPainter.drawCard(ctx, rect: face, seed: AereTheme.seed(for: seedName), dark: dark,
                                     radius: AereTheme.compactCornerRadius, offset: off)
    }
}

extension NSTextField {
    /// `message` as this line has room for it (`ToastMotionMath.fitted`). The whole of it is for `present`, tests and VoiceOver.
    func fitted(_ message: String) -> String {
        guard let font else { return message }
        // (A label's text stands 2 in from its edges.)
        return ToastMotionMath.fitted(message, width: frame.width - 5) { ($0 as NSString).size(withAttributes: [.font: font]).width }
    }
}

extension BrowserWindowController {
    /// An AI-unavailable notice (`aere.aiNotice`) centred near the bottom of `anchor`, or a page notice when the failure has none.
    /// It replaces an earlier one, has a ×, and goes by itself after `AINoticeView.toastSeconds`. (2026-12-17: it had no
    /// way to go except running the feature again, so "The model is still downloading" stayed on the page for good.)
    func presentAINotice(for failure: AIFailure, fallback: String, anchor: NSRect) {
        rootView.subviews.compactMap { $0 as? AINoticeView }.forEach { $0.dismiss(animated: false) }
        guard let notice = AINoticeView(failure: failure) else {
            rootView.pageNotice.show(fallback, kind: .problem)
            return
        }
        notice.showsCloseButton = true
        // (Ink Pop) Rises from the bottom; "still downloading" waits with three waving dots.
        notice.becomeToast(waiting: notice.reason == .modelNotReady)
        let width = min(340, max(220, anchor.width - 40))
        let height = notice.height(forWidth: width)
        notice.frame = NSRect(x: anchor.midX - width / 2, y: anchor.maxY - height - 16, width: width, height: height)
        notice.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]
        rootView.addSubview(notice)
        notice.dismiss(after: AINoticeView.toastSeconds)
    }
}

//
//  SummaryCard.swift
//  Aere Browser
//
//  (M16c) The Summarise Page card (`aere.summaryCard`): an in-window Scribble card, anchored to the address pill's
//  AI glyph (or the address pill).
//
//    Summary                                        title (New York italic, red underline)
//    • first bullet                                 aere.summaryBullet.0 … .4 (accessibility value = the text)
//    • second bullet
//    [mark] Part 2 of 4                             aere.summaryProgress (only while working)
//    Summarised the first 60 % of this page.        aere.summaryNote
//    On-device AI · may be wrong                    aere.aiLabel
//    [Ask a question…]  [Copy]  [Stop]              aere.summaryAsk, aere.summaryCopy, aere.aiStop (Stop while working)
//
//  When the model can't answer (off, unavailable, unsupported language, incognito) the bullets are replaced by the
//  foundation's `AINoticeView` (`aere.aiNotice`); an empty page shows `aere.summaryMessage`.
//  The card only shows a `Model`; `SummarySession` (SummaryCommands.swift) decides what it says.
//

import AppKit
import Foundation

final class SummaryCard: OverlayCardView {
    struct Model: Equatable {
        enum Phase: Equatable {
            case working
            case done
            /// Stop was pressed; whatever had arrived stays.
            case stopped
            /// The page has no text worth summarising.
            case empty
            case failed(AIFailure)
        }

        var phase: Phase = .working
        var bullets: [String] = []
        var progress = "Reading the page…"
        var note: String?
        var canAsk = true
    }

    static let width: CGFloat = 380
    private static let bulletIdentifiers = (0..<PageSummaryFormat.maxBullets).map { "aere.summaryBullet.\($0)" }

    private var bulletLabels: [NSTextField] = []
    private let mark = AereBrowserMarkView()
    private let progressLabel = ScribbleLabels.body("", size: 12, swatch: .inkSecondary)
    private let noteLabel = ScribbleLabels.body("", size: 11.5, swatch: .inkSecondary)
    private let messageLabel = ScribbleLabels.body("", size: 13, swatch: .ink)
    private let aiLabel = ScribbleLabels.body("On-device AI · may be wrong", size: 11, swatch: .inkSecondary)
    private(set) var askButton: ScribbleNSButton!
    private(set) var copyButton: ScribbleNSButton!
    private(set) var stopButton: ScribbleNSButton!
    private var noticeView: AINoticeView?

    var onAsk: (() -> Void)?
    var onCopy: (() -> Void)?
    var onStop: (() -> Void)?
    /// Called once when the card leaves the window.
    var onDismissed: (() -> Void)?

    private(set) var model = Model()
    /// (Peek summary) Shown inside a Peek card's panel: no card face, outline or title of its own; it fills its bounds.
    let isEmbedded: Bool

    init(embedded: Bool = false) {
        isEmbedded = embedded
        super.init(identifier: "aere.summaryCard", title: "Summary")
        titleLabel.isHidden = embedded
        for identifier in Self.bulletIdentifiers {
            let label = ScribbleLabels.body("", size: 13, swatch: .ink)
            label.lineBreakMode = .byWordWrapping
            label.maximumNumberOfLines = 0
            ScribbleLabels.identify(label, identifier)
            label.isHidden = true
            bulletLabels.append(label)
            addSubview(label)
        }
        mark.mode = .still
        mark.showsShadow = false
        ScribbleLabels.identify(mark, "aere.summaryMark", label: "Working")
        ScribbleLabels.identify(progressLabel, "aere.summaryProgress", label: "Progress")
        ScribbleLabels.identify(noteLabel, "aere.summaryNote", label: "Note")
        noteLabel.lineBreakMode = .byWordWrapping
        noteLabel.maximumNumberOfLines = 3
        ScribbleLabels.identify(messageLabel, "aere.summaryMessage", label: "Message")
        messageLabel.lineBreakMode = .byWordWrapping
        messageLabel.maximumNumberOfLines = 3
        ScribbleLabels.identify(aiLabel, "aere.aiLabel", label: "On-device AI, may be wrong")
        askButton = .make("Ask a question…", identifier: "aere.summaryAsk", target: self, action: #selector(askClicked))
        copyButton = .make("Copy", identifier: "aere.summaryCopy", target: self, action: #selector(copyClicked))
        stopButton = .make("Stop", identifier: "aere.aiStop", target: self, action: #selector(stopClicked))
        stopButton.look = .stop
        stopButton.toolTip = "Stop"
        [mark, progressLabel, noteLabel, messageLabel, aiLabel, askButton, copyButton, stopButton].forEach(addSubview)
        apply(model)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Model

    func apply(_ model: Model) {
        self.model = model
        let working = model.phase == .working
        var failure: AIFailure?
        if case .failed(let found) = model.phase { failure = found }

        // Bullets (hidden when a notice or the empty message replaces them).
        let showsBullets = failure == nil && model.phase != .empty
        for (index, label) in bulletLabels.enumerated() {
            if showsBullets, index < model.bullets.count {
                let text = model.bullets[index]
                label.stringValue = "•  " + text
                label.setAccessibilityValue(text)
                label.isHidden = false
            } else {
                label.isHidden = true
                label.stringValue = ""
                label.setAccessibilityValue("")
            }
        }
        mark.mode = working ? .working : .still
        mark.isHidden = !working
        progressLabel.isHidden = !working
        progressLabel.stringValue = model.progress
        progressLabel.setAccessibilityValue(model.progress)

        var note = model.note
        if model.phase == .stopped { note = ["Stopped.", note].compactMap { $0 }.joined(separator: " ") }
        noteLabel.stringValue = note ?? ""
        noteLabel.setAccessibilityValue(note ?? "")
        noteLabel.isHidden = (note ?? "").isEmpty || failure != nil

        messageLabel.isHidden = model.phase != .empty
        if model.phase == .empty {
            messageLabel.stringValue = "There's no text on this page to summarise."
            messageLabel.setAccessibilityValue(messageLabel.stringValue)
        }

        noticeView?.removeFromSuperview()
        noticeView = nil
        if let failure, let notice = AINoticeView(failure: failure) {
            noticeView = notice
            addSubview(notice)
        }
        aiLabel.isHidden = failure != nil && noticeView != nil
        stopButton.isHidden = !working
        askButton.isHidden = failure != nil || !model.canAsk
        copyButton.isHidden = failure != nil || model.bullets.isEmpty || model.phase == .empty
        setEnabled(copyButton, !model.bullets.isEmpty)
        superview?.needsLayout = true
        needsLayout = true
    }

    private func setEnabled(_ button: NSButton, _ enabled: Bool) {
        button.isEnabled = enabled
        button.alphaValue = enabled ? 1 : 0.4
    }

    @objc private func askClicked() { onAsk?() }
    @objc private func copyClicked() { onCopy?() }
    @objc private func stopClicked() { onStop?() }

    override func overlayDidDismiss() {
        mark.mode = .still
        onDismissed?()
        onDismissed = nil
    }

    // MARK: Layout

    override var contentRect: NSRect {
        isEmbedded ? bounds.insetBy(dx: 4, dy: 4) : super.contentRect
    }

    override func draw(_ dirtyRect: NSRect) {
        if !isEmbedded { super.draw(dirtyRect) }
    }

    private var innerWidth: CGFloat { Self.width - AereTheme.shadowOffset - 2 - 2 * Self.padding }

    private var buttonRow: [NSButton] { [askButton, copyButton, stopButton].filter { !$0.isHidden } }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let width = min(innerWidth, maxWidth - AereTheme.shadowOffset - 2 - 2 * Self.padding)
        var h = 16 + titleLabel.fittingSize.height + 14
        if let noticeView {
            h += noticeView.height(forWidth: width) + 6
        } else {
            for label in bulletLabels where !label.isHidden { h += fittedHeight(of: label, width: width) + 8 }
            if !messageLabel.isHidden { h += fittedHeight(of: messageLabel, width: width) + 8 }
            if !progressLabel.isHidden { h += 22 + 6 }
            if !noteLabel.isHidden { h += fittedHeight(of: noteLabel, width: width) + 6 }
            h += aiLabel.fittingSize.height + 10
        }
        if let first = buttonRow.first { h += first.intrinsicContentSize.height + 4 }
        h += Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: min(Self.width, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        let rect = contentRect
        var y = rect.minY
        if let noticeView {
            let noticeHeight = noticeView.height(forWidth: rect.width)
            noticeView.frame = NSRect(x: rect.minX, y: y, width: rect.width, height: noticeHeight)
            y += noticeHeight + 6
        } else {
            for label in bulletLabels where !label.isHidden {
                let h = fittedHeight(of: label, width: rect.width)
                label.frame = NSRect(x: rect.minX, y: y, width: rect.width, height: h)
                y += h + 8
            }
            if !messageLabel.isHidden {
                let h = fittedHeight(of: messageLabel, width: rect.width)
                messageLabel.frame = NSRect(x: rect.minX, y: y, width: rect.width, height: h)
                y += h + 8
            }
            if !progressLabel.isHidden {
                mark.frame = NSRect(x: rect.minX, y: y, width: 30, height: 22)
                let labelHeight = progressLabel.fittingSize.height
                progressLabel.frame = NSRect(x: rect.minX + 36, y: y + (22 - labelHeight) / 2, width: rect.width - 36, height: labelHeight)
                y += 22 + 6
            }
            if !noteLabel.isHidden {
                let h = fittedHeight(of: noteLabel, width: rect.width)
                noteLabel.frame = NSRect(x: rect.minX, y: y, width: rect.width, height: h)
                y += h + 6
            }
            let labelHeight = aiLabel.fittingSize.height
            aiLabel.frame = NSRect(x: rect.minX, y: y, width: rect.width, height: labelHeight)
            y += labelHeight + 10
        }
        // Ask on the left, Copy and Stop on the right.
        var right = rect.maxX
        for button in [stopButton!, copyButton!] where !button.isHidden {
            let size = button.intrinsicContentSize
            button.frame = NSRect(x: right - size.width, y: y, width: size.width, height: size.height)
            right = button.frame.minX - 6
        }
        if !askButton.isHidden {
            let size = askButton.intrinsicContentSize
            askButton.frame = NSRect(x: rect.minX, y: y, width: min(size.width, max(60, right - rect.minX)), height: size.height)
        }
    }
}

/// The height a wrapping label needs at `width` (shared by the Summary and Ask cards).
@MainActor
func fittedHeight(of label: NSTextField, width: CGFloat) -> CGFloat {
    label.preferredMaxLayoutWidth = width
    return ceil(label.fittingSize.height)
}

//
//  AskCard.swift
//  Aere Browser
//
//  (M16c) The Ask on Page answer card (`aere.askCard`): a Scribble card under the find bar (not an overlay: the find
//  bar stays usable and focused). It only shows an `AskCardView.Model`; `AskSession` (AskCommands.swift) decides it.
//
//    "How many raised beds?"                      aere.askQuestion
//    [mark] Reading the page…                     aere.askProgress (while working)
//    Forty raised beds.                           aere.askAnswer (or "The page doesn't say." / "Couldn't find this on
//                                                 the page.")
//    ❝ It has forty raised beds ❞                 aere.askQuote.0 … .2: press to scroll to and highlight the passage
//    On-device AI · may be wrong     [Stop]       aere.aiLabel, aere.aiStop (Stop while working)
//    ×                                            aere.askCloseButton
//  A refusal (AI off, unavailable, language, incognito) replaces the answer with the foundation's `AINoticeView`.
//

import AppKit
import Foundation

final class AskCardView: NSView {
    struct Model: Equatable {
        enum Phase: Equatable {
            case working
            case answered
            /// The page doesn't say (found = false).
            case notOnPage
            /// The model claimed an answer but none of its quotes is on the page: no answer is shown.
            case ungrounded
            case stopped
            /// The page has no text.
            case empty
            case failed(AIFailure)
        }

        var question = ""
        var phase: Phase = .working
        var progress = "Reading the page…"
        var answer = ""
        var quotes: [String] = []
        /// The quote whose passage is highlighted now, and the ones the page no longer shows.
        var highlighted: Int?
        var missing: Set<Int> = []
        var note: String?
    }

    static let maxQuotes = 3
    static let accessibilityIdentifier = "aere.askCard"

    private let questionLabel = ScribbleLabels.body("", size: 12, swatch: .ink, weight: .semibold)
    private let mark = AereBrowserMarkView()
    private let progressLabel = ScribbleLabels.body("", size: 12, swatch: .inkSecondary)
    private let answerLabel = ScribbleLabels.body("", size: 13, swatch: .ink)
    private let noteLabel = ScribbleLabels.body("", size: 11, swatch: .inkSecondary)
    private let aiLabel = ScribbleLabels.body("On-device AI · may be wrong", size: 11, swatch: .inkSecondary)
    let closeButton = ScribbleIconButton(glyph: .close, identifier: "aere.askCloseButton", label: "Close Answer")
    private(set) var stopButton: ScribbleNSButton!
    private(set) var quoteButtons: [ScribbleNSButton] = []
    private var noticeView: AINoticeView?

    var onStop: (() -> Void)?
    var onQuote: ((Int) -> Void)?
    var onClose: (() -> Void)?

    private(set) var model = Model()

    private static let padding: CGFloat = 14
    private static let closeSize: CGFloat = 24

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, Self.accessibilityIdentifier, label: "Answer")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        ScribbleLabels.identify(questionLabel, "aere.askQuestion", label: "Question")
        questionLabel.lineBreakMode = .byTruncatingTail
        questionLabel.maximumNumberOfLines = 2
        mark.mode = .still
        mark.showsShadow = false
        ScribbleLabels.identify(mark, "aere.askMark", label: "Working")
        ScribbleLabels.identify(progressLabel, "aere.askProgress", label: "Progress")
        ScribbleLabels.identify(answerLabel, "aere.askAnswer", label: "Answer")
        answerLabel.lineBreakMode = .byWordWrapping
        answerLabel.maximumNumberOfLines = 0
        ScribbleLabels.identify(noteLabel, "aere.askNote", label: "Note")
        noteLabel.lineBreakMode = .byWordWrapping
        noteLabel.maximumNumberOfLines = 3
        ScribbleLabels.identify(aiLabel, "aere.aiLabel", label: "On-device AI, may be wrong")
        stopButton = .make("Stop", identifier: "aere.aiStop", target: self, action: #selector(stopClicked))
        stopButton.look = .stop
        stopButton.toolTip = "Stop"
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        for index in 0..<Self.maxQuotes {
            let button = ScribbleNSButton.make("", identifier: "aere.askQuote.\(index)", target: self, action: #selector(quoteClicked(_:)))
            button.tag = index
            button.isHidden = true
            quoteButtons.append(button)
            addSubview(button)
        }
        [questionLabel, mark, progressLabel, answerLabel, noteLabel, aiLabel, stopButton, closeButton].forEach(addSubview)
        apply(model)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}

    // MARK: Model

    func apply(_ model: Model) {
        self.model = model
        let working = model.phase == .working
        var failure: AIFailure?
        if case .failed(let found) = model.phase { failure = found }

        questionLabel.stringValue = model.question
        questionLabel.setAccessibilityValue(model.question)
        mark.mode = working ? .working : .still
        mark.isHidden = !working
        progressLabel.isHidden = !working
        progressLabel.stringValue = model.progress
        progressLabel.setAccessibilityValue(model.progress)

        var answerText = ""
        switch model.phase {
        case .answered: answerText = model.answer
        case .notOnPage: answerText = "The page doesn't say."
        case .ungrounded: answerText = "Couldn't find this on the page."
        case .stopped: answerText = model.answer.isEmpty ? "Stopped." : model.answer
        case .empty: answerText = "There's no text on this page to ask about."
        case .working, .failed: break
        }
        answerLabel.stringValue = answerText
        answerLabel.setAccessibilityValue(answerText)
        answerLabel.isHidden = answerText.isEmpty

        for (index, button) in quoteButtons.enumerated() {
            if model.phase == .answered, index < model.quotes.count {
                let quote = model.quotes[index]
                let shortened = quote.count > 90 ? String(quote.prefix(89)) + "…" : quote
                button.title = "“" + shortened + "”"
                button.setAccessibilityLabel(button.title)
                button.setAccessibilityValue(model.missing.contains(index) ? "not on the page now"
                                             : (model.highlighted == index ? "highlighted" : "ready"))
                button.isCircled = model.highlighted == index
                button.isHidden = false
            } else {
                button.isHidden = true
            }
        }
        noteLabel.stringValue = model.note ?? ""
        noteLabel.setAccessibilityValue(model.note ?? "")
        noteLabel.isHidden = (model.note ?? "").isEmpty || failure != nil

        noticeView?.removeFromSuperview()
        noticeView = nil
        if let failure, let notice = AINoticeView(failure: failure) {
            noticeView = notice
            addSubview(notice)
        }
        aiLabel.isHidden = noticeView != nil
        stopButton.isHidden = !working
        needsLayout = true
        needsDisplay = true
        superview?.needsLayout = true
    }

    @objc private func stopClicked() { onStop?() }
    @objc private func closeClicked() { onClose?() }
    @objc private func quoteClicked(_ sender: NSButton) { onQuote?(sender.tag) }

    // MARK: Layout

    private var offset: CGFloat { AereTheme.compactShadowOffset }

    /// The tallest the card may be (the room under the find bar); a long answer is cut with "…" to fit it, so the
    /// quote chips and the label stay inside the card instead of spilling out of it.
    var heightLimit: CGFloat = .greatestFiniteMagnitude

    func height(forWidth width: CGFloat) -> CGFloat {
        answerLabel.maximumNumberOfLines = 0
        answerLabel.lineBreakMode = .byWordWrapping
        let full = unlimitedHeight(forWidth: width)
        guard full > heightLimit, !answerLabel.isHidden else { return full }
        let inner = width - offset - 2 * Self.padding
        let answerHeight = fittedHeight(of: answerLabel, width: inner)
        let lineHeight = max(1, ceil(answerLabel.font?.boundingRectForFont.height ?? 16))
        let room = answerHeight - (full - heightLimit)
        answerLabel.maximumNumberOfLines = max(2, Int(room / lineHeight))
        answerLabel.lineBreakMode = .byTruncatingTail
        return unlimitedHeight(forWidth: width)
    }

    private func unlimitedHeight(forWidth width: CGFloat) -> CGFloat {
        let inner = width - offset - 2 * Self.padding
        var h = Self.padding
        h += fittedHeight(of: questionLabel, width: inner - Self.closeSize - 6) + 8
        if let noticeView {
            h += noticeView.height(forWidth: inner) + 6
        } else {
            if !progressLabel.isHidden { h += 22 + 6 }
            if !answerLabel.isHidden { h += fittedHeight(of: answerLabel, width: inner) + 8 }
            for button in quoteButtons where !button.isHidden { h += 30 + 4 }
            if !noteLabel.isHidden { h += fittedHeight(of: noteLabel, width: inner) + 6 }
            h += max(aiLabel.fittingSize.height, stopButton.isHidden ? 0 : stopButton.intrinsicContentSize.height) + 4
        }
        return ceil(h + Self.padding - 4 + offset)
    }

    override func layout() {
        super.layout()
        let left = Self.padding
        let inner = bounds.width - offset - 2 * Self.padding
        closeButton.frame = NSRect(x: bounds.width - offset - Self.padding - Self.closeSize + 4, y: Self.padding - 4,
                                   width: Self.closeSize, height: Self.closeSize)
        var y = Self.padding
        let questionHeight = fittedHeight(of: questionLabel, width: inner - Self.closeSize - 6)
        questionLabel.frame = NSRect(x: left, y: y, width: inner - Self.closeSize - 6, height: questionHeight)
        y += questionHeight + 8
        if let noticeView {
            let h = noticeView.height(forWidth: inner)
            noticeView.frame = NSRect(x: left, y: y, width: inner, height: h)
            return
        }
        if !progressLabel.isHidden {
            mark.frame = NSRect(x: left, y: y, width: 30, height: 22)
            let labelHeight = progressLabel.fittingSize.height
            progressLabel.frame = NSRect(x: left + 36, y: y + (22 - labelHeight) / 2, width: inner - 36, height: labelHeight)
            y += 22 + 6
        }
        if !answerLabel.isHidden {
            let h = fittedHeight(of: answerLabel, width: inner)
            answerLabel.frame = NSRect(x: left, y: y, width: inner, height: h)
            y += h + 8
        }
        for button in quoteButtons where !button.isHidden {
            button.frame = NSRect(x: left, y: y, width: inner, height: 30)
            y += 30 + 4
        }
        if !noteLabel.isHidden {
            let h = fittedHeight(of: noteLabel, width: inner)
            noteLabel.frame = NSRect(x: left, y: y, width: inner, height: h)
            y += h + 6
        }
        let labelHeight = aiLabel.fittingSize.height
        if !stopButton.isHidden {
            let size = stopButton.intrinsicContentSize
            stopButton.frame = NSRect(x: left + inner - size.width, y: y, width: size.width, height: size.height)
            aiLabel.frame = NSRect(x: left, y: y + (size.height - labelHeight) / 2, width: inner - size.width - 8, height: labelHeight)
        } else {
            aiLabel.frame = NSRect(x: left, y: y, width: inner, height: labelHeight)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ScribbleCardPainter.drawCard(ctx, rect: NSRect(x: 1, y: 1, width: bounds.width - offset - 2, height: bounds.height - offset - 2),
                                     seed: AereTheme.seed(for: Self.accessibilityIdentifier), dark: dark,
                                     radius: AereTheme.compactCornerRadius, offset: offset)
    }
}

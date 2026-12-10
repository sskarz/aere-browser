//
//  AskAICopyCard.swift
//  Aere Browser
//
//  (M16d) Shown after "Ask <provider>" opened a provider that has no reliable prefill address: the question in a small
//  Scribble card with a Copy button, so the user pastes it into the provider's box. Not modal; Esc, a click elsewhere
//  or Close removes it.
//    `aere.askAICopyCard`   the card (accessibility value = the question)
//    `aere.askAICopyButton` Copy (the question goes to the pasteboard; a private pasteboard under tests)
//    `aere.askAICopyClose`  Close
//

import AppKit
import Foundation

@MainActor
enum AskAIPasteboard {
    private static var testBoard: NSPasteboard?
    /// Questions copied in this session (tests only; the app keeps no list).
    private(set) static var copied: [String] = []

    private static var isTesting: Bool { AereLaunchOptions.current.isXCTestHost || AereLaunchOptions.current.isUITesting }

    static var pasteboard: NSPasteboard {
        guard isTesting else { return .general }
        let name = NSPasteboard.Name("\(AereBuildIdentity.current.testNamePrefix).test-ask.\(AereLaunchOptions.current.storageID)")
        if let testBoard, testBoard.name == name { return testBoard }
        testBoard?.releaseGlobally()
        let board = NSPasteboard(name: name)
        testBoard = board
        return board
    }

    static func copy(_ question: String) {
        let board = pasteboard
        board.clearContents()
        board.setString(question, forType: .string)
        if isTesting { copied.append(question) }
    }

    static func endTestSession() {
        testBoard?.releaseGlobally()
        testBoard = nil
        copied.removeAll()
    }
}

final class AskAICopyCardView: NSView {
    static let identifier = "aere.askAICopyCard"
    static let width: CGFloat = 360

    let question: String
    private let titleLabel: NSTextField
    private let questionLabel: NSTextField
    private let hintLabel = ScribbleLabels.body("Paste it into the box on the page.", size: 11, swatch: .inkSecondary)
    private(set) var copyButton: ScribbleNSButton!
    private(set) var closeButton: ScribbleNSButton!
    var onClose: (() -> Void)?
    private(set) var copyCount = 0

    init(providerName: String, question: String, shortened: Bool = false) {
        self.question = question
        titleLabel = ScribbleLabels.title("Ask \(providerName)", size: 15)
        questionLabel = ScribbleLabels.body(question, size: 13, swatch: .ink)
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 150))
        ScribbleLabels.identify(self, Self.identifier, label: "Ask \(providerName)")
        setAccessibilityValue(question)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        questionLabel.lineBreakMode = .byTruncatingTail
        questionLabel.maximumNumberOfLines = 6
        questionLabel.usesSingleLineMode = false
        questionLabel.cell?.wraps = true
        questionLabel.isSelectable = true
        ScribbleLabels.identify(questionLabel, "aere.askAICopyQuestion")
        copyButton = ScribbleNSButton.make("Copy", identifier: "aere.askAICopyButton", style: .primary, target: self,
                                           action: #selector(copyPressed))
        closeButton = ScribbleNSButton.make("Close", identifier: "aere.askAICopyClose", style: .secondary, target: self,
                                            action: #selector(closePressed))
        // (QA) A question over the cap is cut: the card says so rather than copying less than was typed in silence.
        if shortened { hintLabel.stringValue = "Shortened to \(AskAI.maxQuestionLength) characters. Paste it into the box on the page." }
        [titleLabel, questionLabel, hintLabel, copyButton, closeButton].forEach(addSubview)
        setFrameSize(NSSize(width: Self.width, height: preferredHeight()))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func mouseDown(with event: NSEvent) {}

    private static let pad: CGFloat = 16
    private var textWidth: CGFloat { Self.width - 2 * Self.pad - AereTheme.compactShadowOffset }

    private func preferredHeight() -> CGFloat {
        questionLabel.preferredMaxLayoutWidth = textWidth
        let q = ceil(questionLabel.sizeThatFits(NSSize(width: textWidth, height: .greatestFiniteMagnitude)).height)
        return ceil(Self.pad + titleLabel.fittingSize.height + 6 + q + 6 + hintLabel.fittingSize.height + 10 + 34 + Self.pad - 4
            + AereTheme.compactShadowOffset)
    }

    override func layout() {
        super.layout()
        var y = Self.pad
        let titleHeight = titleLabel.fittingSize.height
        titleLabel.frame = NSRect(x: Self.pad, y: y, width: textWidth, height: titleHeight)
        y += titleHeight + 6
        questionLabel.preferredMaxLayoutWidth = textWidth
        let q = ceil(questionLabel.sizeThatFits(NSSize(width: textWidth, height: .greatestFiniteMagnitude)).height)
        questionLabel.frame = NSRect(x: Self.pad, y: y, width: textWidth, height: q)
        y += q + 6
        let hint = hintLabel.fittingSize.height
        hintLabel.frame = NSRect(x: Self.pad, y: y, width: textWidth, height: hint)
        y += hint + 10
        copyButton.frame = NSRect(x: Self.pad - 2, y: y, width: copyButton.intrinsicContentSize.width, height: 34)
        closeButton.frame = NSRect(x: copyButton.frame.maxX + 6, y: y, width: closeButton.intrinsicContentSize.width, height: 34)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let off = AereTheme.compactShadowOffset
        let face = CGRect(x: 1.5, y: 1.5, width: bounds.width - off - 3, height: bounds.height - off - 3)
        ScribbleCardPainter.drawCard(ctx, rect: face, seed: AereTheme.seed(for: Self.identifier), dark: dark,
                                     radius: AereTheme.compactCornerRadius, offset: off)
    }

    @objc private func copyPressed() {
        AskAIPasteboard.copy(question)
        copyCount += 1
        copyButton.title = "Copied"
    }

    @objc private func closePressed() { onClose?() }
}

extension BrowserWindowController {
    /// Picking an "Ask <provider>" row: the provider's page in a NEW tab (in this window, so an incognito window keeps it
    /// private), then the copy card when the question wasn't put in the address.
    func askAI(_ destination: AskAIDestination) {
        openTab(url: destination.url)
        focusSelectedContent()
        guard destination.needsPaste else { return }
        showAskCopyCard(destination)
    }

    var askCopyCard: AskAICopyCardView? { rootView.subviews.compactMap { $0 as? AskAICopyCardView }.first }

    func showAskCopyCard(_ destination: AskAIDestination) {
        dismissAskCopyCard()
        let card = AskAICopyCardView(providerName: destination.providerName, question: destination.question,
                                     shortened: destination.wasShortened)
        card.onClose = { [weak self] in self?.dismissAskCopyCard() }
        rootView.addSubview(card)
        let anchor = rootView.container.convert(rootView.container.cardRect, to: rootView)
        let y = rootView.isFlipped ? anchor.minY + 18 : anchor.maxY - 18 - card.frame.height
        card.frame.origin = NSPoint(x: (anchor.midX - card.frame.width / 2).rounded(), y: y.rounded())
    }

    @discardableResult
    func dismissAskCopyCard() -> Bool {
        guard let card = askCopyCard else { return false }
        card.removeFromSuperview()
        return true
    }
}

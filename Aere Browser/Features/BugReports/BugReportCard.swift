//
//  BugReportCard.swift
//  Aere Browser
//
//  (Report Bug) The card that sends a bug report (`aere.bugReportCard`): a line on what happened, a box for what the person
//  was doing, "Show What's Sent" (every line that leaves the Mac, before it does), and Send. Sending needs no GitHub account:
//  the relay files the issue. Without a relay the card offers Copy Report and Open on GitHub instead.
//  After sending it says which issue the report became, with View Issue and Done.
//

import AppKit

final class BugReportCard: OverlayCardView {
    enum Phase: Equatable {
        case writing
        case sending
        case sent(BugReportSender.Filed)
    }

    let report: BugReport
    /// Send through the relay; false: Copy Report and Open on GitHub.
    let canSend: Bool
    private(set) var phase: Phase = .writing

    let introLabel: NSTextField
    let descriptionBox: ScribbleCodeBox
    let detailsScroll = NSScrollView()
    let detailsText = NSTextView()
    let statusLabel: NSTextField
    private(set) var detailsButton: ScribbleNSButton!
    private(set) var cancelButton: ScribbleNSButton!
    private(set) var sendButton: ScribbleNSButton!
    private(set) var copyButton: ScribbleNSButton!
    private(set) var githubButton: ScribbleNSButton!
    private(set) var viewIssueButton: ScribbleNSButton!
    private(set) var doneButton: ScribbleNSButton!

    var onSend: ((String) -> Void)?
    var onOpenOnGitHub: ((String) -> Void)?
    var onCopy: ((String) -> Void)?
    var onViewIssue: ((URL) -> Void)?
    var onDone: (() -> Void)?

    private(set) var showsDetails = false

    private let scrubber: BugReportScrubber

    init(report: BugReport, canSend: Bool, scrubber: BugReportScrubber = .forThisMac) {
        self.report = report
        self.scrubber = scrubber
        self.canSend = canSend
        introLabel = ScribbleLabels.body(Self.intro(for: report.kind, canSend: canSend), size: 13, swatch: .ink)
        descriptionBox = ScribbleCodeBox(identifier: "aere.bugReport.description",
                                         placeholder: report.kind == .manual ? "What went wrong, and what were you doing?"
                                             : "What were you doing when it happened? (optional)",
                                         font: AereTheme.nsBodyFont(size: 13, weight: .regular))
        statusLabel = ScribbleLabels.body("", size: 12, swatch: .inkSecondary)
        super.init(identifier: "aere.bugReportCard", title: Self.title(for: report.kind))
        introLabel.lineBreakMode = .byWordWrapping
        introLabel.maximumNumberOfLines = 0
        ScribbleLabels.identify(introLabel, "aere.bugReport.intro")
        statusLabel.lineBreakMode = .byWordWrapping
        statusLabel.maximumNumberOfLines = 0
        ScribbleLabels.identify(statusLabel, "aere.bugReport.status")

        detailsText.isEditable = false
        detailsText.isSelectable = true
        detailsText.drawsBackground = false
        detailsText.font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
        detailsText.textColor = AereTheme.Swatch.inkSecondary.nsColor
        detailsText.textContainerInset = NSSize(width: 4, height: 4)
        detailsText.isVerticallyResizable = true
        detailsText.autoresizingMask = [.width]
        ScribbleLabels.identify(detailsText, "aere.bugReport.detailsText", label: "What's sent")
        detailsScroll.documentView = detailsText
        detailsScroll.hasVerticalScroller = true
        detailsScroll.drawsBackground = false
        detailsScroll.borderType = .noBorder
        detailsScroll.isHidden = true

        detailsButton = .make("Show What's Sent", identifier: "aere.bugReport.details", target: self, action: #selector(toggleDetails))
        cancelButton = .make(report.kind == .manual ? "Cancel" : "Don't Send", identifier: "aere.bugReport.cancel", target: self,
                             action: #selector(cancelPressed))
        sendButton = .make("Send Report", identifier: "aere.bugReport.send", style: .primary, target: self, action: #selector(sendPressed))
        copyButton = .make("Copy Report", identifier: "aere.bugReport.copy", target: self, action: #selector(copyPressed))
        githubButton = .make("Open on GitHub", identifier: "aere.bugReport.openGitHub", style: .primary, target: self,
                             action: #selector(githubPressed))
        viewIssueButton = .make("View Issue", identifier: "aere.bugReport.viewIssue", target: self, action: #selector(viewIssuePressed))
        doneButton = .make("Done", identifier: "aere.bugReport.done", style: .primary, target: self, action: #selector(donePressed))
        [introLabel, descriptionBox, detailsButton, detailsScroll, statusLabel, cancelButton, sendButton, copyButton, githubButton,
         viewIssueButton, doneButton].forEach(addSubview)
        descriptionBox.onChange = { [weak self] in self?.showDetails() }
        showDetails()
        updateButtons()
        focus(descriptionBox.field)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func title(for kind: BugReport.Kind) -> String {
        switch kind {
        case .crash: "Aere quit unexpectedly"
        case .problem: "Something went wrong in Aere"
        case .manual: "Report a Bug"
        }
    }

    static func intro(for kind: BugReport.Kind, canSend: Bool) -> String {
        let what = switch kind {
        case .crash: "Aere closed by itself last time. A report helps get it fixed."
        case .problem: "Aere kept running, but part of it failed. A report helps get it fixed."
        case .manual: "Tell the Aere team what went wrong."
        }
        let how = canSend
            ? "It becomes a public issue on Aere's GitHub page. You don't need an account. Nothing personal is sent: no sites, tabs, files or chats."
            : "It opens as a new issue on Aere's GitHub page, ready to post. Nothing personal is in it: no sites, tabs, files or chats."
        return "\(what) \(how)"
    }

    /// What the person typed.
    var typedDescription: String { descriptionBox.text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// "What's sent" follows what is typed, while it is open.
    private func showDetails() {
        let text = report.shownLines(writing: showsDetails ? descriptionBox.text : "", scrubber: scrubber).joined(separator: "\n")
        guard detailsText.string != text else { return }
        detailsText.string = text
        needsLayout = true
    }

    // MARK: Phases

    func setSending() {
        phase = .sending
        statusLabel.stringValue = "Sending…"
        statusLabel.textColor = AereTheme.Swatch.inkSecondary.nsColor
        descriptionBox.field.isEditable = false
        updateButtons()
    }

    func setSent(_ filed: BugReportSender.Filed) {
        phase = .sent(filed)
        statusLabel.stringValue = Self.sentMessage(filed, kind: report.kind)
        statusLabel.textColor = AereTheme.Swatch.ink.nsColor
        updateButtons()
        focus(doneButton)
    }

    /// What the card says once the relay took the report. When the issue had too many reports today, the relay only
    /// counted it, and the card says so rather than "added".
    static func sentMessage(_ filed: BugReportSender.Filed, kind: BugReport.Kind) -> String {
        guard filed.repeat else { return "Thanks! Your report is issue #\(filed.number) on GitHub." }
        guard filed.added else {
            let what = switch kind {
            case .crash: "crash"
            case .problem: "problem"
            case .manual: "bug"
            }
            return "This \(what) was already reported as issue #\(filed.number). "
                + "Your note wasn't added because that issue got many reports today."
        }
        return "Thanks! Someone already reported this, so your report was added to issue #\(filed.number)."
    }

    func setFailed(_ message: String) {
        phase = .writing
        statusLabel.stringValue = message
        statusLabel.textColor = AereTheme.Swatch.warningText.nsColor
        descriptionBox.field.isEditable = true
        updateButtons()
    }

    private func updateButtons() {
        let sent: Bool
        if case .sent = phase { sent = true } else { sent = false }
        cancelButton.isHidden = sent
        sendButton.isHidden = sent || !canSend
        copyButton.isHidden = sent || canSend
        githubButton.isHidden = sent || canSend
        viewIssueButton.isHidden = !sent
        doneButton.isHidden = !sent
        let busy = phase == .sending
        sendButton.isEnabled = !busy
        cancelButton.isEnabled = !busy
        sendButton.title = busy ? "Sending…" : "Send Report"
        sendButton.invalidateIntrinsicContentSize()
        needsLayout = true
        superview?.needsLayout = true
    }

    // MARK: Actions

    @objc private func toggleDetails() {
        showsDetails.toggle()
        showDetails()
        detailsScroll.isHidden = !showsDetails
        detailsButton.title = showsDetails ? "Hide What's Sent" : "Show What's Sent"
        detailsButton.setAccessibilityLabel(detailsButton.title)
        detailsButton.invalidateIntrinsicContentSize()
        needsLayout = true
        superview?.needsLayout = true
    }

    @objc private func cancelPressed() { onCancel?() }
    @objc private func sendPressed() {
        guard phase == .writing else { return }
        onSend?(typedDescription)
    }
    @objc private func copyPressed() { onCopy?(typedDescription) }
    @objc private func githubPressed() { onOpenOnGitHub?(typedDescription) }
    @objc private func viewIssuePressed() {
        if case .sent(let filed) = phase { onViewIssue?(filed.url) }
    }
    @objc private func donePressed() { onDone?() }

    /// Esc while sending does nothing: the answer would have nowhere to go.
    override func cancelOperation(_ sender: Any?) {
        guard phase != .sending else { return }
        if case .sent = phase { onDone?() } else { onCancel?() }
    }

    // MARK: Layout

    private let width: CGFloat = 470
    private let boxHeight: CGFloat = 84
    private let detailsHeight: CGFloat = 170

    private var visibleButtons: [ScribbleNSButton] {
        [cancelButton, copyButton, sendButton, githubButton, viewIssueButton, doneButton].filter { !$0.isHidden }
    }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let cardWidth = min(width, maxWidth)
        let inner = cardWidth - 2 * Self.padding - AereTheme.shadowOffset - 2
        introLabel.preferredMaxLayoutWidth = inner
        statusLabel.preferredMaxLayoutWidth = inner
        var h = 16 + titleLabel.fittingSize.height + 14 + introLabel.fittingSize.height + 12 + boxHeight + 10
            + detailsButton.intrinsicContentSize.height
        if showsDetails { h += 8 + detailsHeight }
        if !statusLabel.stringValue.isEmpty { h += 10 + statusLabel.fittingSize.height }
        h += 16 + (visibleButtons.map(\.intrinsicContentSize.height).max() ?? 0) + Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: cardWidth, height: h)
    }

    override func layout() {
        super.layout()
        let rect = contentRect
        var y = rect.minY
        introLabel.preferredMaxLayoutWidth = rect.width
        let intro = introLabel.fittingSize.height
        introLabel.frame = NSRect(x: rect.minX, y: y, width: rect.width, height: intro)
        y += intro + 12
        descriptionBox.frame = NSRect(x: rect.minX, y: y, width: rect.width, height: boxHeight)
        y += boxHeight + 10
        let details = detailsButton.intrinsicContentSize
        detailsButton.frame = NSRect(x: rect.minX, y: y, width: details.width, height: details.height)
        y += details.height
        if showsDetails {
            y += 8
            detailsScroll.frame = NSRect(x: rect.minX, y: y, width: rect.width, height: detailsHeight)
            detailsText.frame = NSRect(x: 0, y: 0, width: detailsScroll.contentSize.width, height: detailsText.frame.height)
            detailsText.textContainer?.containerSize = NSSize(width: detailsScroll.contentSize.width, height: .greatestFiniteMagnitude)
            detailsText.textContainer?.widthTracksTextView = true
            detailsText.sizeToFit()
            y += detailsHeight
        }
        if !statusLabel.stringValue.isEmpty {
            y += 10
            statusLabel.preferredMaxLayoutWidth = rect.width
            let status = statusLabel.fittingSize.height
            statusLabel.frame = NSRect(x: rect.minX, y: y, width: rect.width, height: status)
            y += status
        } else {
            statusLabel.frame = .zero
        }
        y += 16
        var x = rect.maxX
        for button in visibleButtons.reversed() {
            let size = button.intrinsicContentSize
            x -= size.width
            button.frame = NSRect(x: x, y: y, width: size.width, height: size.height)
            x -= 10
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard showsDetails, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ScribbleCardPainter.drawCard(ctx, rect: detailsScroll.frame.insetBy(dx: -1, dy: -1), seed: AereTheme.seed(for: "aere.bugReport.detailsText"),
                                     dark: dark, radius: 8, offset: 0, face: .paper, lineWidth: AereTheme.hairline, wobble: 0.4)
    }
}

//
//  LinkPreviewCard.swift
//  Aere Browser
//
//  (M16d) The Scribble card of a link preview, near the link (not modal; the pointer stays free).
//    `aere.linkPreviewCard`   the card; accessibility value = its state: loading, ready, needsPeek, failed.<code>,
//                             refused.<reason>, notice.<reason code> (AI can't run: the notice is inside)
//    `aere.linkPreviewGist`   the one-sentence summary
//    `aere.linkPreviewPoint.<n>` the key points
//    `aere.linkPreviewStatus` "Reading the page…", "Open in Peek to see this page" and the other plain messages
//    `aere.aiLabel`           "Summary by on-device AI" (shown with a summary, so it is never mistaken for the page)
//    `aere.linkPreviewPeek`   "Open in Peek"      `aere.linkPreviewOpen`   "Open"
//  The text is plain (never Markdown or links). Titles and summaries are untrusted: shown, never acted on.
//

import AppKit
import Foundation

final class LinkPreviewCardView: NSView {
    static let identifier = "aere.linkPreviewCard"
    static let width: CGFloat = 340

    enum Content {
        case loading
        case ready(LinkPreviewContent)
        case needsPeek(title: String)
        case failed(String)
        case refused(LinkSafety.Refusal)
        case notice(AIFailure)
    }

    let url: URL
    private(set) var content: Content = .loading
    var onPeek: (() -> Void)?
    var onOpen: (() -> Void)?
    /// The pointer entered / left the card (the controller keeps it open while the pointer is on it).
    var onPointerChange: ((Bool) -> Void)?

    private let titleLabel = ScribbleLabels.title("", size: 15)
    private let aiLabel = ScribbleLabels.body("Summary by on-device AI", size: 10, swatch: .inkSecondary, weight: .medium)
    private let gistLabel = ScribbleLabels.body("", size: 13, swatch: .ink)
    private let statusLabel = ScribbleLabels.body("", size: 12, swatch: .inkSecondary)
    private var pointLabels: [NSTextField] = []
    private var notice: AINoticeView?
    private var trackingArea: NSTrackingArea?
    private(set) var peekButton: ScribbleNSButton!
    private(set) var openButton: ScribbleNSButton!
    private var hostLabel: String { url.host(percentEncoded: false) ?? url.absoluteString }

    init(url: URL) {
        self.url = url
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 120))
        ScribbleLabels.identify(self, Self.identifier, label: "Link preview")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        ScribbleLabels.identify(aiLabel, "aere.aiLabel", label: "Summary by on-device AI")
        aiLabel.setAccessibilityElement(true)
        ScribbleLabels.identify(gistLabel, "aere.linkPreviewGist")
        ScribbleLabels.identify(statusLabel, "aere.linkPreviewStatus")
        for label in [titleLabel, gistLabel, statusLabel] {
            label.lineBreakMode = .byWordWrapping
            label.isSelectable = false
        }
        titleLabel.maximumNumberOfLines = 2
        gistLabel.maximumNumberOfLines = 5
        statusLabel.maximumNumberOfLines = 4
        peekButton = ScribbleNSButton.make("Open in a Fold", identifier: "aere.linkPreviewPeek", style: .primary,
                                           target: self, action: #selector(peekPressed))
        openButton = ScribbleNSButton.make("Open", identifier: "aere.linkPreviewOpen", style: .secondary,
                                           target: self, action: #selector(openPressed))
        [titleLabel, aiLabel, gistLabel, statusLabel, peekButton, openButton].forEach(addSubview)
        apply(.loading)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    // Clicks on the card never fall through to the page.
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}

    private static let pad: CGFloat = 16
    private var textWidth: CGFloat { Self.width - 2 * Self.pad - AereTheme.compactShadowOffset }

    // MARK: Content

    func apply(_ content: Content) {
        self.content = content
        notice?.removeFromSuperview()
        notice = nil
        pointLabels.forEach { $0.removeFromSuperview() }
        pointLabels = []
        let showsButtons: Bool
        switch content {
        case .loading:
            titleLabel.stringValue = hostLabel
            statusLabel.stringValue = "Reading the page…"
            setAccessibilityValue("loading")
            showsButtons = true
        case .ready(let preview):
            titleLabel.stringValue = preview.title.isEmpty ? hostLabel : preview.title
            gistLabel.stringValue = preview.gist
            statusLabel.stringValue = ""
            for (index, point) in preview.points.enumerated() {
                let label = ScribbleLabels.body("–  " + point, size: 12, swatch: .inkSecondary)
                label.lineBreakMode = .byWordWrapping
                label.maximumNumberOfLines = 3
                ScribbleLabels.identify(label, "aere.linkPreviewPoint.\(index + 1)")
                addSubview(label)
                pointLabels.append(label)
            }
            setAccessibilityValue("ready")
            showsButtons = true
        case .needsPeek(let title):
            titleLabel.stringValue = title.isEmpty ? hostLabel : title
            statusLabel.stringValue = "Open in a Fold to see this page."
            setAccessibilityValue("needsPeek")
            showsButtons = true
        case .failed(let code):
            titleLabel.stringValue = hostLabel
            statusLabel.stringValue = "This page couldn't be read here. Open it in a Fold to see it."
            setAccessibilityValue("failed.\(code)")
            showsButtons = true
        case .refused(let why):
            titleLabel.stringValue = hostLabel
            statusLabel.stringValue = "Aere doesn't read this kind of address for a preview. Open it in a Fold to see it."
            setAccessibilityValue("refused.\(why.rawValue)")
            showsButtons = true
        case .notice(let failure):
            if let view = AINoticeView(failure: failure) {
                notice = view
                addSubview(view)
                setAccessibilityValue("notice.\(AIService.code(failure))")
            }
            showsButtons = false
        }
        let isNotice = notice != nil
        titleLabel.isHidden = isNotice
        aiLabel.isHidden = !{ if case .ready = content { return true } else { return false } }()
        gistLabel.isHidden = { if case .ready = content { return false } else { return true } }()
        statusLabel.isHidden = isNotice || statusLabel.stringValue.isEmpty
        peekButton.isHidden = !showsButtons
        openButton.isHidden = !showsButtons
        setFrameSize(NSSize(width: Self.width, height: preferredHeight()))
        needsLayout = true
        needsDisplay = true
    }

    func preferredHeight() -> CGFloat {
        let off = AereTheme.compactShadowOffset
        if let notice { return notice.height(forWidth: Self.width) }
        var height = Self.pad
        titleLabel.preferredMaxLayoutWidth = textWidth
        height += measure(titleLabel) + 4
        if !aiLabel.isHidden { height += measure(aiLabel) + 6 }
        if !gistLabel.isHidden { height += measure(gistLabel) + 6 }
        for label in pointLabels { height += measure(label) + 3 }
        if !statusLabel.isHidden { height += measure(statusLabel) + 6 }
        if !peekButton.isHidden { height += 10 + 34 }
        return ceil(height + Self.pad - 4 + off)
    }

    private func measure(_ label: NSTextField) -> CGFloat {
        label.preferredMaxLayoutWidth = textWidth
        return ceil(label.sizeThatFits(NSSize(width: textWidth, height: .greatestFiniteMagnitude)).height)
    }

    // MARK: Layout and drawing

    override func layout() {
        super.layout()
        if let notice {
            notice.frame = bounds
            return
        }
        var y = Self.pad
        func place(_ label: NSTextField, gap: CGFloat) {
            guard !label.isHidden else { return }
            let height = measure(label)
            label.frame = NSRect(x: Self.pad, y: y, width: textWidth, height: height)
            y += height + gap
        }
        place(titleLabel, gap: 4)
        place(aiLabel, gap: 6)
        place(gistLabel, gap: 6)
        for label in pointLabels { place(label, gap: 3) }
        place(statusLabel, gap: 6)
        if !peekButton.isHidden {
            y += 10
            let peekWidth = peekButton.intrinsicContentSize.width
            peekButton.frame = NSRect(x: Self.pad - 2, y: y, width: peekWidth, height: 34)
            openButton.frame = NSRect(x: peekButton.frame.maxX + 6, y: y, width: openButton.intrinsicContentSize.width, height: 34)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self,
                                  userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { onPointerChange?(true) }
    override func mouseExited(with event: NSEvent) { onPointerChange?(false) }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard notice == nil, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let off = AereTheme.compactShadowOffset
        let face = CGRect(x: 1.5, y: 1.5, width: bounds.width - off - 3, height: bounds.height - off - 3)
        ScribbleCardPainter.drawCard(ctx, rect: face, seed: AereTheme.seed(for: Self.identifier), dark: dark,
                                     radius: AereTheme.compactCornerRadius, offset: off)
    }

    @objc private func peekPressed() { onPeek?() }
    @objc private func openPressed() { onOpen?() }
}

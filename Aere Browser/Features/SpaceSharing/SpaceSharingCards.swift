//
//  SpaceSharingCards.swift
//  Aere Browser
//
//  (2026-12-10) The three surfaces of Space sharing: the Share card (`aere.shareSpaceCard`), the preview a shared file
//  gets before anything is added (`aere.sharedSpacePreview`) and the offer shown over a shared page that is open in a tab
//  (`aere.sharedSpaceOffer`).
//

import AppKit

/// Copy Links / Save as Web Page / Save as Markdown for one Space, folder or Split View, as rows.
final class ShareSpaceCard: OverlayCardView {
    enum Action { case webPage, markdown, links }

    let summaryLabel = ScribbleLabels.body("", size: 12.5)
    private(set) var webPageButton: ScribbleNSButton!
    private(set) var markdownButton: ScribbleNSButton!
    private(set) var linksButton: ScribbleNSButton!
    let closeButton = ScribbleIconButton(glyph: .close, identifier: "aere.shareSpace.cancel", label: "Close")
    var onAction: ((Action) -> Void)?

    init(title: String, summary: String) {
        super.init(identifier: "aere.shareSpaceCard", title: title)
        summaryLabel.stringValue = summary
        summaryLabel.lineBreakMode = .byWordWrapping
        summaryLabel.maximumNumberOfLines = 3
        ScribbleLabels.identify(summaryLabel, "aere.shareSpace.summary")
        webPageButton = .row("Save as Web Page…", icon: .globe, identifier: "aere.shareSpace.saveHTML", target: self,
                             action: #selector(webPageClicked))
        markdownButton = .row("Save as Markdown…", icon: .text, identifier: "aere.shareSpace.saveMarkdown", target: self,
                              action: #selector(markdownClicked))
        linksButton = .row("Copy Links", icon: .link, identifier: "aere.shareSpace.copyLinks", target: self, action: #selector(linksClicked))
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        [summaryLabel, webPageButton, markdownButton, linksButton, closeButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func webPageClicked() { onAction?(.webPage) }
    @objc private func markdownClicked() { onAction?(.markdown) }
    @objc private func linksClicked() { onAction?(.links) }
    @objc private func closeClicked() { onCancel?() }

    private let width: CGFloat = 340

    private var rows: [ScribbleNSButton] { [linksButton, webPageButton, markdownButton] }

    private func summaryHeight(width: CGFloat) -> CGFloat { min(48, fittedHeight(of: summaryLabel, width: width)) }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let cardWidth = min(width, maxWidth), inner = cardWidth - 2 * Self.padding - AereTheme.shadowOffset - 2
        return NSSize(width: cardWidth, height: headHeight + summaryHeight(width: inner) + 10 + CGFloat(rows.count) * ScribbleNSButton.solidHeight
            + 12 + AereTheme.shadowOffset + 2)
    }

    override func layout() {
        super.layout()
        let r = contentRect, side: CGFloat = 28
        closeButton.frame = NSRect(x: faceRect.maxX - side - 10, y: (titleLabel.frame.midY - side / 2).rounded(), width: side, height: side)
        titleLabel.frame.size.width = closeButton.frame.minX - 6 - titleLabel.frame.minX
        let summary = summaryHeight(width: r.width)
        summaryLabel.frame = NSRect(x: r.minX, y: r.minY, width: r.width, height: summary)
        ScribbleButtonRow.stack(rows, x: r.minX, width: r.width, top: r.minY + summary + 10)
    }
}

/// What a shared file holds, before it is added: its name, counts, the first rows and how many links were dropped.
final class SharedSpacePreviewCard: OverlayCardView {
    let document: SharedSpaceDocument
    let countsLabel = ScribbleLabels.body("", size: 12.5)
    let skippedLabel = ScribbleLabels.body("", size: 12, swatch: .warningText)
    private var rowLabels: [NSTextField] = []
    private(set) var addButton: ScribbleNSButton!
    private(set) var cancelButton: ScribbleNSButton!
    var onAdd: (() -> Void)?

    static let maxRows = 8

    init(document: SharedSpaceDocument) {
        self.document = document
        let noun: String
        switch document.kind {
        case .space: noun = "Space"
        case .folder: noun = "Folder"
        case .split: noun = "Split View"
        }
        super.init(identifier: "aere.sharedSpacePreview", title: "Add Shared \(noun)")
        let tabs = document.tabCount
        var counts = "\(document.name)  ·  \(tabs) link\(tabs == 1 ? "" : "s")"
        if document.kind == .space { counts += "  ·  \(document.pinnedTabCount) pinned, \(document.todayTabCount) in Today" }
        countsLabel.stringValue = counts
        ScribbleLabels.identify(countsLabel, "aere.sharedSpacePreview.counts")
        countsLabel.setAccessibilityValue(counts)
        skippedLabel.stringValue = document.skipped == 1 ? "1 link skipped (not a web address)" : "\(document.skipped) links skipped (not web addresses)"
        ScribbleLabels.identify(skippedLabel, "aere.sharedSpacePreview.skipped")
        skippedLabel.setAccessibilityValue(skippedLabel.stringValue)
        skippedLabel.isHidden = document.skipped == 0

        var rows: [String] = []
        func collect(_ nodes: [SharedSpaceNode], depth: Int) {
            for node in nodes where rows.count < Self.maxRows + 1 {
                rows.append(String(repeating: "   ", count: depth) + (node.isFolder ? "▸ " : "") + node.title)
                if node.isFolder { collect(node.children, depth: depth + 1) }
            }
        }
        collect(document.pinned, depth: 0)
        collect(document.today, depth: 0)
        let more = max(0, rows.count - Self.maxRows)
        rowLabels = rows.prefix(Self.maxRows).enumerated().map { index, text in
            let label = ScribbleLabels.body(text, size: 12.5, swatch: .ink)
            ScribbleLabels.identify(label, "aere.sharedSpacePreview.row.\(index)")
            label.setAccessibilityValue(text)
            return label
        }
        if more > 0 {
            let label = ScribbleLabels.body("and more…", size: 12)
            ScribbleLabels.identify(label, "aere.sharedSpacePreview.more")
            rowLabels.append(label)
        }
        addButton = .make("Add", identifier: "aere.sharedSpacePreview.add", style: .primary, target: self, action: #selector(addClicked))
        cancelButton = .make("Cancel", identifier: "aere.sharedSpacePreview.cancel", target: self, action: #selector(cancelClicked))
        ([countsLabel, skippedLabel, addButton, cancelButton] as [NSView] + rowLabels).forEach(addSubview)
        onSubmit = { [weak self] in self?.addClicked() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// One Add per card: a double click or a held Return must not add the Space twice.
    private var added = false

    @objc private func addClicked() {
        guard !added else { return }
        added = true
        onAdd?()
    }
    @objc private func cancelClicked() { onCancel?() }

    private let width: CGFloat = 400
    private let rowHeight: CGFloat = 18

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let h = 16 + titleLabel.fittingSize.height + 14 + 20 + (document.skipped > 0 ? 22 : 0) + 8
            + CGFloat(rowLabels.count) * rowHeight + 14 + 36 + Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: min(width, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        let r = contentRect
        var y = r.minY
        countsLabel.frame = NSRect(x: r.minX, y: y, width: r.width, height: 18)
        y += 20
        if !skippedLabel.isHidden {
            skippedLabel.frame = NSRect(x: r.minX, y: y, width: r.width, height: 18)
            y += 22
        }
        y += 8
        for label in rowLabels {
            label.frame = NSRect(x: r.minX, y: y, width: r.width, height: rowHeight)
            y += rowHeight
        }
        y += 14
        let add = addButton.intrinsicContentSize, cancel = cancelButton.intrinsicContentSize
        addButton.frame = NSRect(x: r.maxX - add.width, y: y, width: add.width, height: add.height)
        cancelButton.frame = NSRect(x: addButton.frame.minX - 8 - cancel.width, y: y, width: cancel.width, height: cancel.height)
    }
}

/// "This page is a shared Space. Add as Space": over the top of the page card while such a file is open in a tab.
final class SharedSpaceOfferView: ScribbleDrawnView {
    private let label = ScribbleLabels.body("", size: 13, swatch: .ink, weight: .semibold)
    private(set) var addButton: ScribbleNSButton!
    private(set) var dismissButton: ScribbleNSButton!
    var onAdd: (() -> Void)?
    var onDismiss: (() -> Void)?
    /// The shared file this offer is showing.
    private(set) var fileURL: URL?
    /// The file page last looked at (offered or not, dismissed or not): the same page is read once.
    var checkedURL: URL?

    func forgetChecked() { checkedURL = nil }

    init() {
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.sharedSpaceOffer", label: "Shared Space")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        addButton = .make("Add as Space", identifier: "aere.sharedSpaceOffer.add", style: .primary, target: self,
                          action: #selector(addClicked))
        dismissButton = .make("Not Now", identifier: "aere.sharedSpaceOffer.dismiss", target: self, action: #selector(dismissClicked))
        [label, addButton, dismissButton].forEach(addSubview)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    static let height: CGFloat = 52

    /// (Ink Pop) Drops in from the top of the page and sinks back (docs/features/toast-motion.md).
    private(set) lazy var motor = ToastMotor(view: self, edge: .top, face: { view in
        let off = AereTheme.compactShadowOffset
        return NSRect(x: 1, y: 1, width: view.bounds.width - off - 2, height: view.bounds.height - off - 2)
    })

    func show(_ message: String, file: URL) {
        let again = motor.isShowing
        let changed = fileURL != file || label.stringValue != message
        fileURL = file
        label.stringValue = message
        setAccessibilityValue(message)
        isHidden = false
        superview?.needsLayout = true
        needsLayout = true
        needsDisplay = true
        if !again || changed { motor.show(again: again) }
    }

    func hide() {
        fileURL = nil
        guard !isHidden else { return }
        motor.leave { self.isHidden = true }
    }

    @objc private func addClicked() { onAdd?() }
    @objc private func dismissClicked() { onDismiss?() }

    func preferredWidth(maxWidth: CGFloat) -> CGFloat {
        let content = 16 + label.fittingSize.width + 14 + addButton.intrinsicContentSize.width + 8
            + dismissButton.intrinsicContentSize.width + 16 + AereTheme.compactShadowOffset
        return min(maxWidth, max(320, content))
    }

    override func layout() {
        super.layout()
        let off = AereTheme.compactShadowOffset
        let faceHeight = bounds.height - off
        let dismiss = dismissButton.intrinsicContentSize, add = addButton.intrinsicContentSize
        addButton.frame = NSRect(x: bounds.width - off - 9 - add.width, y: (faceHeight - add.height) / 2 + 1, width: add.width, height: add.height)
        dismissButton.frame = NSRect(x: addButton.frame.minX - 6 - dismiss.width, y: addButton.frame.minY, width: dismiss.width, height: dismiss.height)
        let height = label.fittingSize.height
        label.frame = NSRect(x: 16, y: (faceHeight - height) / 2, width: max(0, dismissButton.frame.minX - 24), height: height)
        motor.layoutDidFinish()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let off = AereTheme.compactShadowOffset
        let face = NSRect(x: 1, y: 1, width: bounds.width - off - 2, height: bounds.height - off - 2)
        ScribbleCardPainter.drawCard(ctx, rect: face, seed: AereTheme.seed(for: "sharedSpaceOffer"), dark: dark,
                                     radius: AereTheme.compactCornerRadius, offset: off)
    }
}

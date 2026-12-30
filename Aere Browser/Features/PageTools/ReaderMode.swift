//
//  ReaderMode.swift
//  Aere Browser
//
//  Reader (M5): what `ReaderPage` found is laid out in a Scribble card over the page; the page itself is
//  untouched. Pages without enough prose leave the button disabled.
//

import AppKit
import Foundation

extension ReaderContent {
    /// The text as one attributed string: New York for reading, SF Rounded for headings' small caps feel.
    func attributedBody() -> NSAttributedString {
        let result = NSMutableAttributedString()
        let ink = AereTheme.Swatch.ink.nsColor
        let secondary = AereTheme.Swatch.inkSecondary.nsColor
        let bodyFont = AereTheme.nsReadingFont(size: 16)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 5
        paragraph.paragraphSpacing = 12
        if !byline.isEmpty {
            result.append(NSAttributedString(string: byline + "\n", attributes: [
                .font: AereTheme.nsBodyFont(size: 12, weight: .medium), .foregroundColor: secondary,
                .paragraphStyle: paragraph,
            ]))
        }
        for block in blocks {
            switch block.kind {
            case .heading:
                result.append(NSAttributedString(string: block.text + "\n", attributes: [
                    .font: AereTheme.nsTitleFont(size: 19), .foregroundColor: ink, .paragraphStyle: paragraph,
                ]))
            case .text:
                result.append(NSAttributedString(string: block.text + "\n", attributes: [
                    .font: bodyFont, .foregroundColor: ink, .paragraphStyle: paragraph,
                ]))
            case .item:
                result.append(NSAttributedString(string: "–  " + block.text + "\n", attributes: [
                    .font: bodyFont, .foregroundColor: ink, .paragraphStyle: paragraph,
                ]))
            }
        }
        return result
    }
}

/// The Reader card: the article's title, then the text in a scroll view. (Reading round 2026-12-10) A Listen button
/// (`aere.readerListenButton`) reads the article aloud; while its page is being read, the sentence being spoken is
/// underlined in red (`markedRange`).
final class ReaderCard: OverlayCardView, ZoomingCard {
    /// ⌘+ and ⌘− in it: one size for all articles, kept across launches.
    static let zoomKey = "aere.reader.zoom"
    private static var zoom: Double {
        let kept = AereSettings.shared.defaults.double(forKey: zoomKey)
        return kept.isFinite && kept > 0 ? min(max(kept, Workspace.zoomSteps.first!), Workspace.zoomSteps.last!) : 1
    }

    func stepZoom(_ direction: Int) -> Double {
        let next = Workspace.zoomStep(direction, from: Self.zoom)
        guard next != Self.zoom else { return next }
        AereSettings.shared.defaults.set(next == 1 ? nil : next, forKey: Self.zoomKey)
        // (The reader stays at the same part of the article.)
        let clip = scrollView.contentView, before = textView.frame.height
        let read = before > clip.bounds.height ? clip.bounds.minY / before : 0
        drawBody()
        needsLayout = true
        layoutSubtreeIfNeeded()
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: read * textView.frame.height), size: clip.bounds.size)).origin)
        scrollView.reflectScrolledClipView(clip)
        return next
    }

    private func drawBody() {
        textView.textStorage?.setAttributedString(content.attributedBody().sized(by: Self.zoom))
        let marked = markedRange
        markedRange = nil
        mark(marked)
    }

    let content: ReaderContent
    let closeButton = ScribbleIconButton(glyph: .close, identifier: "aere.readerCloseButton", label: "Close Reader")
    let listenButton = ScribbleIconButton(glyph: .speaker, identifier: "aere.readerListenButton", label: "Listen to Page")
    /// The range of the card's text marked as being read aloud (nil: none).
    private(set) var markedRange: NSRange?
    /// The tab whose page the card shows (the window's selected tab when the card appeared).
    private(set) var tabID: UUID?
    private var listenBinding: ObservationLoop?
    private lazy var blockRanges = content.blockRanges()
    let textView = NSTextView()
    private let scrollView = NSScrollView()

    init(content: ReaderContent) {
        self.content = content
        super.init(identifier: "aere.readerOverlay", title: content.title)
        titleLabel.font = AereTheme.nsTitleFont(size: 24)
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.maximumNumberOfLines = 2
        closeButton.target = self
        closeButton.action = #selector(closeAction)
        listenButton.target = self
        listenButton.action = #selector(listenAction)
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 0, height: 4)
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        ScribbleLabels.identify(textView, "aere.readerText")
        textView.textStorage?.setAttributedString(content.attributedBody().sized(by: Self.zoom))
        scrollView.documentView = textView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        [scrollView, closeButton, listenButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var onClose: (() -> Void)?

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        NSSize(width: min(720, maxWidth), height: superview?.bounds.height ?? 800)
    }

    override func layout() {
        super.layout()
        let face = faceRect
        closeButton.frame = NSRect(x: face.maxX - Self.padding - 28, y: face.minY + 12, width: 28, height: 28)
        listenButton.frame = closeButton.frame.offsetBy(dx: -34, dy: 0)
        var title = titleLabel.frame
        title.size.width = listenButton.frame.minX - 8 - title.minX
        title.size.height = titleLabel.sizeThatFits(NSSize(width: title.width, height: 200)).height
        titleLabel.frame = title
        let rect = contentRect
        scrollView.frame = rect
        textView.frame = NSRect(x: 0, y: 0, width: rect.width, height: max(rect.height, textView.frame.height))
        textView.textContainer?.containerSize = NSSize(width: rect.width, height: .greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.sizeToFit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        drawBody()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else {
            listenBinding?.cancel()
            listenBinding = nil
            return
        }
        if tabID == nil {
            let browser = AereAppController.shared.browserControllers.first { $0.window === window }
            tabID = (browser?.peek?.tab ?? browser?.selectedTab)?.id
        }
        ListenToPage.shared.bringPlayerToFront()
        listenBinding?.cancel()
        listenBinding = ObservationLoop { [weak self] in self?.followListening() }
    }

    override func overlayDidDismiss() {
        listenBinding?.cancel()
        listenBinding = nil
    }

    @objc private func closeAction() { onClose?() }

    /// Reads the card's own content aloud (no second extraction), or pauses / resumes when this page is being read.
    @objc private func listenAction() {
        guard let window, let browser = AereAppController.shared.browserControllers.first(where: { $0.window === window }),
              let tab = (browser.peek?.tab ?? browser.selectedTab) as? WebKitTab, tab.id == tabID,
              ListenToPage.canListen(to: tab) else { return AereSound.beep() }
        let listen = ListenToPage.shared
        if listen.speakingTabID == tab.id {
            listen.togglePlayPause()
        } else {
            listen.start(tab: tab, in: browser, reader: content)
            listen.bringPlayerToFront()
        }
    }

    /// Marks the sentence being read when it belongs to this card's page and text.
    private func followListening() {
        let listen = ListenToPage.shared
        let speaking = listen.speakingTabID != nil && listen.speakingTabID == tabID
        listenButton.glyph = speaking && listen.status == .playing ? .pause : .speaker
        guard speaking, let plan = listen.plan, let sentence = listen.currentSentence, let block = sentence.block,
              block < content.blocks.count, block < plan.readerBlocks.count,
              plan.readerBlocks[block] == content.blocks[block].text else {
            return mark(nil)
        }
        let blockRange = blockRanges[block]
        guard NSMaxRange(sentence.range) <= blockRange.length else { return mark(nil) }
        mark(NSRange(location: blockRange.location + sentence.range.location, length: sentence.range.length))
    }

    /// Underlines `range` in the accent colour (the reading "cursor") and scrolls it into view; nil clears.
    private func mark(_ range: NSRange?) {
        guard range != markedRange, let storage = textView.textStorage else { return }
        if let old = markedRange, NSMaxRange(old) <= storage.length {
            storage.removeAttribute(.underlineStyle, range: old)
            storage.removeAttribute(.underlineColor, range: old)
        }
        markedRange = nil
        guard let range, NSMaxRange(range) <= storage.length else { return }
        storage.addAttributes([
            .underlineStyle: NSUnderlineStyle.thick.rawValue,
            .underlineColor: AereTheme.Swatch.accent.nsColor,
        ], range: range)
        markedRange = range
        textView.scrollRangeToVisible(range)
    }
}

// MARK: - Reading a tab for the AI features

extension WebKitTab {
    /// The page's text for the AI features, nil when the page has none worth reading (or isn't loaded). Reader's
    /// extraction first (articles), else the rendered-text walk.
    func extractAIPageText() async -> AIPageText? {
        guard isLoaded, !isClosed else { return nil }
        let reader: ReaderContent? = await withCheckedContinuation { continuation in
            extractReaderContent { continuation.resume(returning: $0) }
        }
        var fallback: String?
        if reader == nil || (reader?.blocks.isEmpty ?? true) {
            fallback = await evaluateInAereWorld(AIPageTextExtraction.fallbackScript) as? String
        }
        let title = state.title
        return await Task.detached { AIPageTextExtraction.make(reader: reader, fallback: fallback, pageTitle: title) }.value
    }
}

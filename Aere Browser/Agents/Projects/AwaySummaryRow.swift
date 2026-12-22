//
//  AwaySummaryRow.swift
//  Aere Browser
//
//  (2026-12-22) The "While you were away" card in a coordinator chat: a heading and one line (`AwaySummary`). As many
//  threads as fit on the line are named, the rest are counted ("+5 more"); only a chat too narrow for the first one wraps.
//  Each thread's words open it (underlined under the pointer), "+5 more" opens the list of threads.
//
//  Identifiers: the card `aere.card.<entry id>` (value: the whole line), a thread's words
//  `aere.card.<entry id>.thread.<n>`, "+5 more" `aere.card.<entry id>.more`.
//

import AppKit

final class AwaySummaryRow: AgentPaneRowView {
    /// What `onAction` gets for a thread's words: "thread.<its key>", and for "+5 more".
    static let threadAction = "thread."
    static let moreAction = "more"

    var onAction: ((AgentPaneCard, String) -> Void)?
    private let heading = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 10.5, weight: .bold), swatch: .inkSecondary, selectable: false)
    let line = AwaySummaryLineView()
    private static let pad: CGFloat = 12
    private static let lineY: CGFloat = 28

    override init(entry: AgentPaneEntry) {
        super.init(entry: entry)
        heading.maximumNumberOfLines = 1
        heading.lineBreakMode = .byTruncatingTail
        [heading, line].forEach(addSubview)
        line.onOpen = { [weak self] action in
            guard let self, case .card(let card) = self.entry.kind else { return }
            self.onAction?(card, action)
        }
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func update(_ entry: AgentPaneEntry) {
        let old = self.entry
        super.update(entry)
        if old != entry { apply() }
    }

    private func apply() {
        guard case .card(let card) = entry.kind, case .away(let summary) = card.kind else { return }
        heading.stringValue = "While you were away · \(summary.away)".uppercased()
        line.show(summary, identifier: "aere.card.\(entry.id)")
        ScribbleLabels.identify(self, "aere.card.\(entry.id)", label: heading.stringValue)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityValue(summary.text)
        needsLayout = true
        needsDisplay = true
        onHeightChange?()
    }

    private func inner(_ width: CGFloat) -> CGFloat { max(60, width - 2 * Self.pad - 4) }

    override func height(forWidth width: CGFloat) -> CGFloat { Self.lineY + line.fit(width: inner(width)) + 18 }

    override func layout() {
        super.layout()
        let width = inner(bounds.width)
        heading.frame = NSRect(x: Self.pad, y: 10, width: width, height: 14)
        line.frame = NSRect(x: Self.pad + 2, y: Self.lineY, width: width, height: line.fit(width: width))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = NSRect(x: 2, y: 2, width: bounds.width - 4 - AereTheme.shadowOffset, height: bounds.height - 4 - AereTheme.shadowOffset)
        ScribbleCardPainter.drawCard(ctx, rect: rect, seed: AereTheme.seed(for: "aere.card.\(entry.id)"),
                                     dark: AereTheme.Swatch.isDark(effectiveAppearance), anchored: true)
    }
}

/// The line itself: text that knows where each thread's words are.
final class AwaySummaryLineView: FlippedView {
    static let font = AereTheme.nsBodyFont(size: 12.5)
    static let boldFont = AereTheme.nsBodyFont(size: 12.5, weight: .bold)

    var onOpen: ((String) -> Void)?
    private(set) var links: [AwaySummaryLink] = []
    /// The line as shown at the current width.
    var shownText: String { storage.string }

    private var summary: AwaySummary?
    private var baseID = ""
    private var fitted: (width: CGFloat, height: CGFloat)?
    private let storage = NSTextStorage()
    private let manager = NSLayoutManager()
    private let container = NSTextContainer()

    init() {
        super.init(frame: .zero)
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ summary: AwaySummary, identifier: String) {
        guard summary != self.summary || identifier != baseID else { return }
        self.summary = summary
        baseID = identifier
        fitted = nil
        needsDisplay = true
    }

    /// Lays the line out for `width` (naming as many threads as fit on one line) and returns its height.
    func fit(width: CGFloat) -> CGFloat {
        if let fitted, fitted.width == width { return fitted.height }
        guard let summary, !summary.parts.isEmpty else { return 0 }
        var pieces = summary.pieces(showing: 1)
        // Each part adds words, so the first count that fits, from the most down, is the most that fits.
        for count in stride(from: min(summary.parts.count, 8), to: 1, by: -1) {
            let candidate = summary.pieces(showing: count)
            if ceil(Self.string(candidate).size().width) <= width {
                pieces = candidate
                break
            }
        }
        storage.setAttributedString(Self.string(pieces))
        container.size = NSSize(width: width, height: .greatestFiniteMagnitude)
        manager.ensureLayout(for: container)
        let height = ceil(manager.usedRect(for: container).height)
        fitted = (width, height)
        placeLinks(pieces)
        needsDisplay = true
        return height
    }

    private static func string(_ pieces: [AwaySummary.Piece]) -> NSAttributedString {
        let whole = NSMutableAttributedString()
        for piece in pieces {
            let isBold = if case .bold = piece { true } else { false }
            whole.append(NSAttributedString(string: piece.string, attributes: [.font: isBold ? boldFont : font,
                                                                              .foregroundColor: AereTheme.Swatch.ink.nsColor]))
        }
        return whole
    }

    /// One link per thread named and one for "+5 more", over their words. The same links stay while only the width changes.
    private func placeLinks(_ pieces: [AwaySummary.Piece]) {
        var wanted: [(id: String, action: String, label: String, range: NSRange)] = []
        var at = 0
        for piece in pieces {
            let range = NSRange(location: at, length: (piece.string as NSString).length)
            at += range.length
            switch piece {
            case .part(let part, _):
                wanted.append(("\(baseID).thread.\(wanted.count + 1)", AwaySummaryRow.threadAction + part.thread.uuidString,
                               "Open \(part.name)", range))
            case .more(let count):
                wanted.append(("\(baseID).more", AwaySummaryRow.moreAction, "Show the \(count) other thread\(count == 1 ? "" : "s")", range))
            case .bold, .text: break
            }
        }
        if links.map(\.action) != wanted.map(\.action) {
            links.forEach { $0.removeFromSuperview() }
            links = wanted.map { item in
                let link = AwaySummaryLink(action: item.action)
                link.onPress = { [weak self] in self?.onOpen?(item.action) }
                addSubview(link)
                return link
            }
        }
        for (link, item) in zip(links, wanted) {
            ScribbleLabels.identify(link, item.id, label: item.label)
            link.identifier = NSUserInterfaceItemIdentifier(item.id)
            link.toolTip = item.label
            var rects: [NSRect] = []
            manager.enumerateEnclosingRects(forGlyphRange: manager.glyphRange(forCharacterRange: item.range, actualCharacterRange: nil),
                                            withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { rect, _ in
                rects.append(rect)
            }
            link.place(rects)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        manager.drawGlyphs(forGlyphRange: manager.glyphRange(for: container), at: .zero)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// Words in the line that open something (they can go on over two lines in a narrow chat).
final class AwaySummaryLink: FlippedView {
    let action: String
    var onPress: (() -> Void)?
    private var rects: [NSRect] = []
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }

    init(action: String) {
        self.action = action
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// `lines`: where the words are, in the line view.
    func place(_ lines: [NSRect]) {
        let whole = lines.reduce(NSRect.null) { $0.union($1) }
        frame = whole.isNull ? .zero : whole
        rects = lines.map { $0.offsetBy(dx: -frame.minX, dy: -frame.minY) }
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    private func covers(_ point: NSPoint) -> Bool { rects.contains { $0.contains(point) } }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        !isHidden && covers(NSPoint(x: point.x - frame.minX, y: point.y - frame.minY)) ? self : nil
    }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if covers(convert(event.locationInWindow, from: nil)) { onPress?() }
    }
    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }

    override func resetCursorRects() { rects.forEach { addCursorRect($0, cursor: .pointingHand) } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) { hovering = covers(convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        guard hovering, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance)))
        ctx.setLineWidth(1.2)
        for rect in rects {
            ctx.move(to: CGPoint(x: rect.minX, y: rect.maxY - 1))
            ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - 1))
        }
        ctx.strokePath()
    }
}

//
//  SuggestionsLayer.swift
//  Aere Browser
//
//  (M17) The suggestion card shown under a focused page field, shared by passwords (M12c,
//  `PasswordSuggestionKind`) and addresses (M12f, `AddressSuggestionKind`): a transparent layer over the tab's page
//  holding a small Scribble card with a header and ≤ `maxRows` rows. A click or ↓/↑ + Return chooses a row; Esc, a
//  click elsewhere, a blur or a new page dismisses it. Pointer clicks on a card that was just shown, shown again or
//  moved are ignored for `clickDelay` (#132), so a page can't open the card under a pointer that is about to click.
//
//  A kind supplies the identifiers, sizes and row content; everything else (placement next to the field, the click
//  guard, keyboard highlight, hit testing, drawing) is the same for both.
//

import AppKit
import Foundation
import SwiftUI
import WebKit

/// What one kind of suggestion card shows (identifiers, sizes, rows).
protocol SuggestionCardKind {
    associatedtype Suggestions
    associatedtype Item: Equatable

    /// `aere.passwordSuggestionsLayer`, …
    static var layerIdentifier: String { get }
    /// The card's identifier (also its drawing seed) and accessibility label.
    static var cardIdentifier: String { get }
    static var cardLabel: String { get }
    /// Rows are `<rowIdentifier>.<n>`.
    static var rowIdentifier: String { get }
    static var rowHeight: CGFloat { get }
    /// The card is as wide as the field, kept within this range.
    static var cardWidths: ClosedRange<CGFloat> { get }
    static var maxRows: Int { get }
    /// Whether a card reused for suggestions with other rows starts its click guard again (as a new card does).
    static var rearmsWhenRowsChange: Bool { get }

    static func items(of suggestions: Suggestions) -> [Item]
    static func fieldRect(of suggestions: Suggestions) -> CGRect
    static func header(for suggestions: Suggestions) -> String
    /// True when `new` keeps the rows shown for `old` (and what they mean): the card stays as it is.
    static func showsSameRows(_ new: Suggestions, as old: Suggestions) -> Bool
    static func row(for item: Item) -> SuggestionRowContent
}

/// One row's text, accessibility and glyph.
struct SuggestionRowContent {
    var title: String
    var titleSwatch: AereTheme.Swatch = .ink
    /// A second line under the title; nil: the row has none (not even an empty label).
    var detail: String?
    var accessibilityValue: String
    var glyph: ScribbleGlyph
    var glyphSeed: String
}

/// Layers on screen, of every kind (a window's Esc / arrow keys / clicks elsewhere reach the one in that window).
private let liveSuggestionLayers = NSHashTable<NSView>.weakObjects()

/// A transparent layer over a tab's page holding the suggestion card; only the card takes clicks.
final class SuggestionsLayer<Kind: SuggestionCardKind>: NSView {
    static func visible(in window: NSWindow?) -> SuggestionsLayer? {
        guard let window else { return nil }
        return liveSuggestionLayers.allObjects.lazy.compactMap { $0 as? SuggestionsLayer }
            .first { $0.window === window && !$0.isHiddenOrHasHiddenAncestor }
    }

    private(set) var suggestions: Kind.Suggestions
    weak var webView: NSView?
    /// The chosen item and the suggestions (card) it was chosen from.
    var onChoose: ((Kind.Item, Kind.Suggestions) -> Void)?
    var onDismiss: (() -> Void)?
    let card = SuggestionsCard<Kind>()
    /// The row ↓ / ↑ moved to (Return chooses it).
    private(set) var highlighted: Int? { didSet { card.highlighted = highlighted } }

    static var maxRows: Int { Kind.maxRows }
    /// (M12c QA) Pointer clicks on a card this young (just shown, shown again or moved) are ignored, so a page
    /// can't open the card under a pointer that is about to click ("click twice" bait: the first click focuses
    /// the field, the second lands on a row). Chrome ignores early clicks on its autofill popup the same way.
    static var clickDelay: TimeInterval { 0.5 }
    /// When the card was last placed somewhere new (shown or moved).
    private(set) var placedAt = Date()
    /// Clicks ignored because the card had only just appeared (tests).
    private(set) var ignoredEarlyClicks = 0

    init(suggestions: Kind.Suggestions, webView: NSView?) {
        self.suggestions = suggestions
        self.webView = webView
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier(Kind.layerIdentifier)
        addSubview(card)
        card.onChoose = { [weak self] index, byPointer in self?.choose(index, byPointer: byPointer) }
        card.show(suggestions)
        liveSuggestionLayers.add(self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = superview.map { convert(point, from: $0) } ?? point
        return card.frame.contains(local) ? super.hitTest(point) : nil
    }

    private var items: [Kind.Item] { Kind.items(of: suggestions) }

    func update(_ suggestions: Kind.Suggestions) {
        // (M12f QA, #174) For addresses, another field or another document reusing this card: its rows now mean
        // something else, so the click guard starts again (as for a new card).
        let unchanged = Kind.showsSameRows(suggestions, as: self.suggestions)
        self.suggestions = suggestions
        if isHidden || (Kind.rearmsWhenRowsChange && !unchanged) { placedAt = Date() }
        isHidden = false
        if !unchanged {
            card.show(suggestions)
            highlighted = nil
        }
        placeCardNow()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let resized = newSize != frame.size
        super.setFrameSize(newSize)
        if resized { needsLayout = true }
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        placeCardNow()
    }

    /// The layer can be added while the page's container is out of the window (between tabs, for one) and come
    /// into it later with no display pass of its own.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        placeCardNow()
    }

    /// Puts the card next to the field at once instead of on the next display pass. Until then its frame is stale
    /// (zero for a new card), and a window that isn't drawing (in the background, occluded) may not get a pass for a
    /// while: hit testing, the click guard and anyone reading the frame would see the card in the wrong place.
    /// Always marks the layer for layout first: a new view isn't marked, so without it the call would do nothing and
    /// the card would wait for the display pass after all (and when the guard fails, that pass still places it).
    private func placeCardNow() {
        needsLayout = true
        guard superview != nil, let window, webView?.window === window else { return }
        layoutSubtreeIfNeeded()
    }

    func moveHighlight(_ delta: Int) {
        let count = min(items.count, Self.maxRows)
        guard count > 0 else { return }
        if let current = highlighted {
            highlighted = (current + delta + count) % count
        } else {
            highlighted = delta > 0 ? 0 : count - 1
        }
    }

    /// Return: chooses the highlighted row; false when nothing is highlighted (Return then reaches the page).
    func chooseHighlighted() -> Bool {
        guard let highlighted else { return false }
        choose(highlighted)
        return true
    }

    /// `byPointer`: a mouse click, ignored while the card is younger than `clickDelay`.
    func choose(_ index: Int, byPointer: Bool = false) {
        let items = items
        guard items.indices.contains(index) else { return }
        if byPointer, Date().timeIntervalSince(placedAt) < Self.clickDelay {
            ignoredEarlyClicks += 1
            return
        }
        // Hidden at once: the tab state that removes this layer reaches the pane on the next turn of the run loop,
        // and a second Esc / Return / click must not reach a card that is on its way out.
        isHidden = true
        onChoose?(items[index], suggestions)
    }

    func dismiss() {
        isHidden = true
        onDismiss?()
    }

    /// A click anywhere but the card closes it.
    func dismissUnlessHit(by event: NSEvent) {
        if !card.bounds.contains(card.convert(event.locationInWindow, from: nil)) { dismiss() }
    }

    /// The field's box in this view (CSS pixels × page zoom × magnification, from the web view's top-left).
    private var fieldFrame: NSRect {
        let rect = Kind.fieldRect(of: suggestions)
        guard let webView else { return rect }
        let scale = (webView as? WKWebView).map { $0.pageZoom * $0.magnification } ?? 1
        var inWeb = NSRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
        if !webView.isFlipped { inWeb.origin.y = webView.bounds.height - inWeb.maxY }
        return convert(inWeb, from: webView)
    }

    override func layout() {
        super.layout()
        let field = fieldFrame
        let size = card.preferredSize(fieldWidth: field.width)
        var y = field.maxY + 4
        if y + size.height > bounds.height - 6, field.minY - 4 - size.height >= 6 { y = field.minY - 4 - size.height }
        let x = min(max(6, field.minX), max(6, bounds.width - size.width - 6))
        let frame = NSRect(x: x, y: y, width: size.width, height: size.height)
        if card.frame.origin != frame.origin { placedAt = Date() }
        card.frame = frame
    }
}

/// The small card: a header, then one row per item.
final class SuggestionsCard<Kind: SuggestionCardKind>: ScribbleDrawnView {
    private let header = ScribbleLabels.body("", size: 11, swatch: .inkSecondary, weight: .semibold)
    private(set) var rows: [SuggestionRowView<Kind>] = []
    /// A row was chosen: its index, and whether by a pointer click (rather than keys or accessibility).
    var onChoose: ((Int, Bool) -> Void)?
    var highlighted: Int? {
        didSet { for (index, row) in rows.enumerated() { row.isHighlighted = index == highlighted } }
    }

    static var rowHeight: CGFloat { Kind.rowHeight }

    init() {
        super.init(frame: .zero)
        ScribbleLabels.identify(self, Kind.cardIdentifier, label: Kind.cardLabel)
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
        addSubview(header)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}

    func show(_ suggestions: Kind.Suggestions) {
        rows.forEach { $0.removeFromSuperview() }
        header.stringValue = Kind.header(for: suggestions)
        header.setAccessibilityValue(header.stringValue)
        rows = Kind.items(of: suggestions).prefix(Kind.maxRows).enumerated().map { index, item in
            let row = SuggestionRowView<Kind>(index: index, item: item)
            row.onChoose = { [weak self] byPointer in self?.onChoose?(index, byPointer) }
            addSubview(row)
            return row
        }
        needsLayout = true
    }

    func preferredSize(fieldWidth: CGFloat) -> NSSize {
        let width = min(Kind.cardWidths.upperBound, max(Kind.cardWidths.lowerBound, fieldWidth))
        return NSSize(width: width, height: 8 + 20 + CGFloat(rows.count) * Self.rowHeight + 8 + AereTheme.shadowOffset)
    }

    private var faceRect: NSRect {
        let off = AereTheme.shadowOffset
        return NSRect(x: 1, y: 1, width: bounds.width - off - 2, height: bounds.height - off - 2)
    }

    override func layout() {
        super.layout()
        let face = faceRect
        header.frame = NSRect(x: face.minX + 12, y: face.minY + 8, width: face.width - 24, height: 16)
        var y = face.minY + 28
        for row in rows {
            row.frame = NSRect(x: face.minX + 4, y: y, width: face.width - 8, height: Self.rowHeight)
            y += Self.rowHeight
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ScribbleCardPainter.drawCard(ctx, rect: faceRect, seed: AereTheme.seed(for: Kind.cardIdentifier),
                                     dark: AereTheme.Swatch.isDark(effectiveAppearance), radius: 9)
    }
}

/// One suggestion: a glyph, the title, and (for some kinds) a detail line under it.
final class SuggestionRowView<Kind: SuggestionCardKind>: PressableRowView {
    let item: Kind.Item
    let label: NSTextField
    let detailLabel: NSTextField
    private let glyph: ScribbleGlyph
    private let glyphSeed: String
    /// Chosen; true for a pointer click.
    var onChoose: ((Bool) -> Void)?
    var isHighlighted = false { didSet { needsDisplay = true } }

    init(index: Int, item: Kind.Item) {
        self.item = item
        let content = Kind.row(for: item)
        glyph = content.glyph
        glyphSeed = content.glyphSeed
        label = ScribbleLabels.body(content.title, size: 13, swatch: content.titleSwatch, weight: .medium)
        detailLabel = ScribbleLabels.body(content.detail ?? "", size: 11.5, swatch: .inkSecondary)
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "\(Kind.rowIdentifier).\(index)", label: content.title)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityValue(content.accessibilityValue)
        addSubview(label)
        if content.detail != nil { addSubview(detailLabel) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func activate(byPointer pointer: Bool) { onChoose?(pointer) }

    override func layout() {
        super.layout()
        let width = max(0, bounds.width - 38)
        if detailLabel.stringValue.isEmpty {
            label.frame = NSRect(x: 30, y: (bounds.height - 18) / 2, width: width, height: 18)
        } else {
            label.frame = NSRect(x: 30, y: 3, width: width, height: 18)
            detailLabel.frame = NSRect(x: 30, y: 21, width: width, height: 16)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        if isHovering || isHighlighted {
            let face = ScribblePen.roughRoundedRect(bounds.insetBy(dx: 2, dy: 2), radius: 7,
                                                    seed: AereTheme.seed(for: identifier?.rawValue ?? "suggestion"),
                                                    wobble: 0.5, outline: false).cgPath
            ctx.addPath(face)
            ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: isHighlighted ? 0.55 : 0.35)!)
            ctx.fillPath()
        }
        ctx.addPath(glyph.path(in: CGRect(x: 7, y: (bounds.height - 18) / 2, width: 18, height: 18),
                               seed: AereTheme.seed(for: glyphSeed)))
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
        ctx.setLineWidth(1.4)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}

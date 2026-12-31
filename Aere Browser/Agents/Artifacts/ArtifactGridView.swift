//
//  ArtifactGridView.swift
//  Aere Browser
//
//  (Agent experience PR C) The artifact grid that "All ›" puts in place of the threads panel's list (design.md mockup
//  14): "← Threads" and "5 artifacts · 6.1 MB" above the search field, the Kind and Made by filters under it, then two
//  columns of cards, the newest change first. The cards are rows of the panel's own table (`ArtifactGridRowView`, two
//  each), so 500 artifacts make views only for what is in view.
//

import AppKit
import SwiftUI

/// What the grid's two menus chose.
struct ArtifactGridFilters: Equatable {
    var kind: ArtifactKind?
    /// "coordinator", "t3".
    var madeBy: String?

    var isEmpty: Bool { self == ArtifactGridFilters() }
    var kindTitle: String { "Kind: \(kind?.label.lowercased() ?? "all")" }
    var madeByTitle: String { "Made by: \(madeBy ?? "anyone")" }
}

/// "← Threads" and "5 artifacts · 6.1 MB".
final class ArtifactGridHeaderView: FlippedDrawnView {
    let backButton = ArtifactLinkButton(identifier: "aere.artifacts.grid.back", title: "Threads", arrow: true)
    private let summary = ScribbleLabels.body("", size: 13)
    static let height: CGFloat = 28

    init() {
        super.init(frame: .zero)
        backButton.setAccessibilityLabel("Back to Threads")
        ScribbleLabels.identify(summary, "aere.artifacts.grid.summary")
        summary.alignment = .right
        [backButton, summary].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var text: String { summary.stringValue }

    func show(count: Int, bytes: Int64) {
        summary.stringValue = ArtifactLook.summary(count: count, bytes: bytes)
    }

    override func layout() {
        super.layout()
        backButton.frame = NSRect(x: 0, y: 0, width: backButton.preferredWidth, height: bounds.height)
        let left = backButton.frame.maxX + 8
        summary.frame = NSRect(x: left, y: (bounds.height - 16) / 2, width: max(0, bounds.width - left), height: 16)
    }
}

/// The Kind and Made by chips (each opens a menu) and the order the cards are in.
final class ArtifactGridFilterBar: FlippedDrawnView {
    let kindChip = ArtifactFilterChip(identifier: "aere.artifacts.grid.kind")
    let makerChip = ArtifactFilterChip(identifier: "aere.artifacts.grid.madeBy")
    private let order = ScribbleLabels.body("Newest first", size: 11)
    static let height: CGFloat = 22

    init() {
        super.init(frame: .zero)
        order.alignment = .right
        ScribbleLabels.identify(order, "aere.artifacts.grid.order")
        [kindChip, makerChip, order].forEach(addSubview)
        show(ArtifactGridFilters())
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ filters: ArtifactGridFilters) {
        kindChip.show(filters.kindTitle, isOn: filters.kind != nil)
        makerChip.show(filters.madeByTitle, isOn: filters.madeBy != nil)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        var x: CGFloat = 0
        for chip in [kindChip, makerChip] {
            chip.frame = NSRect(x: x, y: 0, width: chip.preferredWidth, height: bounds.height)
            x = chip.frame.maxX + 8
        }
        order.isHidden = bounds.width - x < 70
        order.frame = NSRect(x: x, y: (bounds.height - 15) / 2, width: max(0, bounds.width - x), height: 15)
    }
}

/// "Kind: all": a small outlined chip that opens a menu (ink outline while it filters).
final class ArtifactFilterChip: FlippedDrawnView {
    private let label = ScribbleLabels.body("", size: 11, swatch: .ink, weight: .medium)
    private var isOn = false
    var onPress: ((NSView) -> Void)?

    init(identifier: String) {
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier)
        setAccessibilityElement(true)
        setAccessibilityRole(.popUpButton)
        label.setAccessibilityElement(false)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var title: String { label.stringValue }
    var preferredWidth: CGFloat { ceil(label.attributedStringValue.size().width) + 32 }

    func show(_ title: String, isOn: Bool) {
        label.stringValue = title
        self.isOn = isOn
        setAccessibilityLabel(title)
        needsLayout = true
        needsDisplay = true
    }

    /// (Tests) Presses it.
    func performClick(_ sender: Any?) { onPress?(self) }
    override func accessibilityPerformPress() -> Bool { onPress?(self); return true }
    override func hitTest(_ point: NSPoint) -> NSView? { !isHidden && frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onPress?(self) }

    override func layout() {
        super.layout()
        let h = ceil(label.fittingSize.height)
        label.frame = NSRect(x: 8, y: (bounds.height - h) / 2, width: max(0, bounds.width - 24), height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.addPath(ScribblePen.roughRoundedRect(bounds.insetBy(dx: 0.5, dy: 0.5), radius: 5, seed: AereTheme.seed(for: title), wobble: 0.3,
                                                 outline: true).cgPath)
        ctx.setStrokeColor((isOn ? AereTheme.Swatch.ink : AereTheme.Swatch.inkFaint).cgColor(dark: dark))
        ctx.setLineWidth(isOn ? 1.4 : 1.1)
        ctx.strokePath()
        let x = bounds.maxX - 12, y = bounds.midY
        ctx.move(to: CGPoint(x: x - 3, y: y - 1.5))
        ctx.addLine(to: CGPoint(x: x, y: y + 1.5))
        ctx.addLine(to: CGPoint(x: x + 3, y: y - 1.5))
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
        ctx.setLineWidth(1.2)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }
}

/// Two cards of the grid (one on an odd last row), reused as the list scrolls.
final class ArtifactGridRowView: FlippedView {
    static let reuse = NSUserInterfaceItemIdentifier("aere.artifacts.grid.row")
    static let columns = 2
    static let padding: CGFloat = 20
    static let gap: CGFloat = 12
    private let views = (0..<ArtifactGridRowView.columns).map { _ in ArtifactCardView(style: .grid) }

    init() {
        super.init(frame: .zero)
        identifier = Self.reuse
        views.forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var cards: [ArtifactCardView] { views.filter { !$0.isHidden } }

    static func cardWidth(_ width: CGFloat) -> CGFloat { floor((width - 2 * padding - CGFloat(columns - 1) * gap) / CGFloat(columns)) }
    static func height(width: CGFloat) -> CGFloat { ArtifactCardView.gridHeight(width: cardWidth(width)) + gap }

    func configure(_ items: [ArtifactListItem], query: String, imageProvider: ((UUID) -> NSImage?)? = nil,
                   onOpen: @escaping (UUID) -> Void, menu: @escaping (UUID, NSView) -> NSMenu?) {
        for (index, view) in views.enumerated() {
            view.isHidden = index >= items.count
            guard index < items.count else { continue }
            view.imageProvider = imageProvider
            view.configure(items[index], query: query)
            view.onOpen = onOpen
            view.menuProvider = menu
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let width = Self.cardWidth(bounds.width)
        for (index, view) in views.enumerated() {
            view.frame = NSRect(x: Self.padding + CGFloat(index) * (width + Self.gap), y: 0, width: width, height: ArtifactCardView.gridHeight(width: width))
        }
    }
}

extension ArtifactLook {
    /// "6 artifacts · 6.1 MB", "1 artifact · 12 KB".
    static func summary(count: Int, bytes: Int64) -> String {
        "\(count) \(count == 1 ? "artifact" : "artifacts") · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))"
    }

    /// The bytes of every kept version of `ids`.
    static func bytes(of ids: some Sequence<UUID>) -> Int64 { ids.reduce(0) { $0 + Int64(AereArtifacts.bytes(of: $1)) } }
}

//
//  SpaceIconPicker.swift
//  Aere Browser
//
//  (2026-12-10; 2026-12-31 a20 v3) The paged icon picker of the Space editor: 48 cohesive hand-drawn ink choices
//  (Dot + 47 hand-inked icons) across 3 clean 8×2 pages (`< 1/3 >`), matching the preset colour row's paging.
//  Identifiers: `aere.spaceIconClear` for Dot, `aere.spaceIcon.sf.<name>` for every ink icon (value "selected"),
//  `aere.spaceIconPagePrevious`, `aere.spaceIconPageNext`, `aere.spaceIconPageLabel`.
//

import AppKit
import SwiftUI

final class SpaceIconChoiceButton: ScribbleDrawnButton {
    let symbol: String
    var isDot: Bool { symbol == SpaceIcon.dotToken }
    var isChosen = false {
        didSet {
            guard isChosen != oldValue else { return }
            setAccessibilityValue(isChosen ? "selected" : "")
            needsDisplay = true
        }
    }

    init(symbol: String) {
        self.symbol = symbol
        super.init(frame: NSRect(x: 0, y: 0, width: 34, height: 34))
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .none
        let id = symbol == SpaceIcon.dotToken ? "aere.spaceIconClear" : "aere.spaceIcon.sf.\(symbol)"
        identifier = NSUserInterfaceItemIdentifier(id)
        setAccessibilityIdentifier(id)
        setAccessibilityLabel(SpaceIcon.displayName(for: symbol))
        setAccessibilityValue("")
        toolTip = SpaceIcon.displayName(for: symbol)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: symbol)
        let sink: CGFloat = isHighlighted ? 1 : 0
        let face = bounds.insetBy(dx: 1.5, dy: 1.5).offsetBy(dx: sink, dy: sink)

        if isChosen {
            ScribbleTexture.fillChecker(ctx, area: ScribblePen.roughRoundedRect(face.offsetBy(dx: 2, dy: 2), radius: 9,
                                                                                seed: seed, wobble: 0.4, outline: false).cgPath,
                                        color: AereTheme.Swatch.ink.cgColor(dark: dark), cell: AereTheme.checkerCell)
            ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 9, seed: seed, wobble: 0.4, outline: false).cgPath)
            ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
            ctx.fillPath()
            ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 9, seed: seed, wobble: 0.4, outline: true).cgPath)
            ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
            ctx.setLineWidth(1.6)
            ctx.strokePath()
        } else {
            ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 9, seed: seed, wobble: 0.35, outline: false).cgPath)
            ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.16)!)
            ctx.fillPath()
        }

        let iconRect = bounds.insetBy(dx: 7.5, dy: 7.5).offsetBy(dx: 0, dy: sink)
        if isDot {
            let dotSize: CGFloat = 9.5
            let dot = CGRect(x: iconRect.midX - dotSize / 2, y: iconRect.midY - dotSize / 2, width: dotSize, height: dotSize)
            ctx.setFillColor(AereTheme.Swatch.ink.cgColor(dark: dark))
            ctx.fillEllipse(in: dot)
        } else {
            SpaceIcon.draw(SpaceIcon.symbolValue(symbol), in: iconRect, dark: dark, strokeWidth: 2.05)
        }
    }
}

/// Paged 8 × 2 grid of the 48 cohesive hand-drawn ink icons (3 pages of 16).
final class SpaceIconGridView: ScribbleDrawnView {
    static let columns = 8
    static let rowsPerPage = 2
    static let cellHeight: CGFloat = 34
    static let gap: CGFloat = 5

    private(set) var page = 0
    private(set) var buttons: [SpaceIconChoiceButton] = []
    var onChoose: ((String?) -> Void)?
    var onPageChange: ((Int) -> Void)?

    /// Selected canonical ink symbol name, or `nil` for the plain dot.
    var selected: String? {
        didSet { syncSelection() }
    }

    init(initialPage: Int = 0) {
        super.init(frame: .zero)
        showPage(initialPage, notify: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    static var height: CGFloat {
        CGFloat(rowsPerPage) * cellHeight + CGFloat(rowsPerPage - 1) * gap
    }

    func showPage(_ index: Int, notify: Bool = true) {
        let clamped = min(max(index, 0), SpaceIcon.pageCount - 1)
        page = clamped
        buttons.forEach { $0.removeFromSuperview() }
        buttons = SpaceIcon.pages[clamped].map { name in
            let button = SpaceIconChoiceButton(symbol: name)
            button.target = self
            button.action = #selector(chosen(_:))
            addSubview(button)
            return button
        }
        syncSelection()
        needsLayout = true
        if notify { onPageChange?(clamped) }
    }

    private func syncSelection() {
        let canonical = selected.flatMap { SpaceIcon.inkID(for: $0) }
        for button in buttons {
            button.isChosen = button.isDot ? (canonical == nil && !hasCustomEmoji) : (button.symbol == canonical)
        }
    }

    /// When an emoji is typed in the quiet Emoji field, neither Dot nor an ink icon looks selected.
    var hasCustomEmoji = false {
        didSet { syncSelection() }
    }

    @objc private func chosen(_ sender: SpaceIconChoiceButton) {
        onChoose?(sender.isDot ? nil : sender.symbol)
    }

    override func layout() {
        super.layout()
        let cols = CGFloat(Self.columns)
        let cellW = max(24, (bounds.width - (cols - 1) * Self.gap) / cols)
        for (index, button) in buttons.enumerated() {
            let col = CGFloat(index % Self.columns)
            let row = CGFloat(index / Self.columns)
            button.frame = NSRect(x: col * (cellW + Self.gap), y: row * (Self.cellHeight + Self.gap),
                                  width: cellW, height: Self.cellHeight)
        }
    }
}

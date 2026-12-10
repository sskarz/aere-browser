//
//  SpaceIconPicker.swift
//  Aere Browser
//
//  (2026-12-10) The symbol grid of the Space editor's Icon row: 16 ink-drawn SF Symbols, one chosen at most
//  (`aere.spaceIcon.sf.<name>`, value "selected").
//

import AppKit
import SwiftUI

final class SpaceIconChoiceButton: ScribbleDrawnButton {
    let symbol: String
    var isChosen = false {
        didSet {
            guard isChosen != oldValue else { return }
            setAccessibilityValue(isChosen ? "selected" : "")
            needsDisplay = true
        }
    }

    init(symbol: String) {
        self.symbol = symbol
        super.init(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .none
        let id = "aere.spaceIcon.sf.\(symbol)"
        identifier = NSUserInterfaceItemIdentifier(id)
        setAccessibilityIdentifier(id)
        setAccessibilityLabel(symbol)
        setAccessibilityValue("")
        toolTip = symbol
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        if isChosen {
            ctx.addPath(ScribblePen.roughRoundedRect(bounds.insetBy(dx: 1.5, dy: 1.5), radius: 8,
                                                     seed: AereTheme.seed(for: symbol), wobble: 0.5, outline: true).cgPath)
            ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
            ctx.setLineWidth(1.5)
            ctx.strokePath()
        }
        SpaceIcon.draw(SpaceIcon.symbolValue(symbol), in: bounds.insetBy(dx: 5, dy: 5).offsetBy(dx: 0, dy: isHighlighted ? 1 : 0),
                       dark: dark)
    }
}

/// Rows of symbol buttons.
final class SpaceIconGridView: ScribbleDrawnView {
    private(set) var buttons: [SpaceIconChoiceButton] = []
    var onChoose: ((String) -> Void)?
    static let columns = 8
    static let cell: CGFloat = 36

    var selected: String? {
        didSet { for button in buttons { button.isChosen = button.symbol == selected } }
    }

    init() {
        super.init(frame: .zero)
        buttons = SpaceIcon.symbols.map { name in
            let button = SpaceIconChoiceButton(symbol: name)
            button.target = self
            button.action = #selector(chosen(_:))
            addSubview(button)
            return button
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    static var height: CGFloat { CGFloat((SpaceIcon.symbols.count + columns - 1) / columns) * cell }

    @objc private func chosen(_ sender: SpaceIconChoiceButton) { onChoose?(sender.symbol) }

    override func layout() {
        super.layout()
        for (index, button) in buttons.enumerated() {
            button.frame = NSRect(x: CGFloat(index % Self.columns) * Self.cell + 2, y: CGFloat(index / Self.columns) * Self.cell + 2,
                                  width: 32, height: 32)
        }
    }
}

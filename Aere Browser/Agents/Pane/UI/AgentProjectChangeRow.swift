//
//  AgentProjectChangeRow.swift
//  Aere Browser
//
//  (Agents set up their project, 2026-12-29, docs/features/project-changes.md) What a chat's agent changed about its project, as one quiet
//  line: "Parcels added to Kettle shop · Undo", then "Parcels removed". Later it can be undone, or put back, in the project's settings.
//
//  Identifiers: the line `aere.card.<entry id>` (value: its state), Undo `aere.card.<entry id>.undo`.
//

import AereAgentKit
import AppKit

final class AgentProjectChangeRow: AgentPaneRowView {
    var onUndo: ((AgentPaneCard) -> Void)?
    let undoButton = AgentPaneLinkButton(frame: .zero)
    private let words = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 13), swatch: .inkSecondary, selectable: false)
    private static let least: CGFloat = 24, gap: CGFloat = 8

    override init(entry: AgentPaneEntry) {
        super.init(entry: entry)
        words.cell?.setAccessibilityElement(false)
        undoButton.title = "Undo"
        undoButton.target = self
        undoButton.action = #selector(undoPressed)
        [words, undoButton].forEach(addSubview)
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func update(_ entry: AgentPaneEntry) {
        let isSame = self.entry.kind == entry.kind
        super.update(entry)
        guard !isSame else { return }
        apply()
        onHeightChange?()
    }

    override func restyle() {
        super.restyle()
        apply()
    }

    private var card: AgentPaneCard? { if case .card(let card) = entry.kind { card } else { nil } }

    private func apply() {
        guard case .projectChange(_, let record, let said, let state)? = card?.kind else { return }
        words.font = AereTheme.nsBodyFont(size: style.stepSize)
        words.stringValue = AgentAttentionCaption.withoutMarks(said)
        undoButton.textSize = style.stepSize
        undoButton.isHidden = record == nil || state != .done
        undoButton.isEnabled = true
        ScribbleLabels.identify(self, "aere.card.\(entry.id)", label: said)
        setAccessibilityValue(state.rawValue)
        ScribbleLabels.identify(undoButton, "aere.card.\(entry.id).undo", label: "Undo: \(said)")
        needsLayout = true
        needsDisplay = true
    }

    @objc private func undoPressed() {
        guard let card, undoButton.isEnabled else { return }
        // (Once: it takes a moment. When it can't be done, the row is there to be pressed again.)
        undoButton.isEnabled = false
        onUndo?(card)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.undoButton.isEnabled = true }
    }

    // MARK: Layout

    private var buttonHeight: CGFloat { style.room(18) }
    private var buttonWidth: CGFloat { undoButton.isHidden ? 0 : undoButton.textWidth + 4 }

    /// The words' own width, and how much of it they get beside Undo (nil: Undo stands under them).
    private func widths(_ width: CGFloat) -> (words: CGFloat, isBeside: Bool) {
        let natural = ceil(words.attributedStringValue.size().width) + 5
        guard !undoButton.isHidden else { return (max(20, width), true) }
        let beside = width - buttonWidth - Self.gap
        return natural <= beside ? (natural, true) : (max(20, width), false)
    }

    override func height(forWidth width: CGFloat) -> CGFloat {
        let (room, isBeside) = widths(width)
        return max(Self.least, Self.textHeight(words, width: room) + 6) + (isBeside ? 0 : buttonHeight + 2)
    }

    override func layout() {
        super.layout()
        let (room, isBeside) = widths(bounds.width)
        let height = Self.textHeight(words, width: room)
        // (A label draws its words 2 pt in from its sides.)
        words.frame = NSRect(x: -2, y: 3, width: room, height: height)
        undoButton.frame = isBeside ? NSRect(x: words.frame.maxX + Self.gap - 2, y: 3 + (height - buttonHeight) / 2, width: buttonWidth, height: buttonHeight)
            : NSRect(x: 0, y: words.frame.maxY + 2, width: buttonWidth, height: buttonHeight)
    }
}

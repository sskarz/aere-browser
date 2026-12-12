//
//  AgentPaneMenu.swift
//  Aere Browser
//
//  (Agent pane redesign) The pane's own pop-up menus: the add menu (+), the model menu and the options menu. A paper
//  card that rises from its button inside the pane (`aere.agentPane.menu`), not an NSMenu: tests press its rows with
//  real clicks, and it looks like the rest of Aere. A click outside it, Esc, or picking a row that isn't a toggle
//  closes it. Rows: section headings, plain actions ("Photos and files…  ⌘U"), choices with a red tick on the current
//  one, and toggles that stay open (page context).
//

import AppKit
import Foundation
import SwiftUI

struct AgentPaneMenuItem {
    enum Kind { case heading, action, choice, toggle, note }
    var kind: Kind
    /// The row's identifier (`aere.agentPane.add.files`, `aere.agentPane.option.model.2`); headings have none.
    var id: String
    var title: String
    var detail: String?
    var shortcut: String?
    /// Choice: the current one. Toggle: on.
    var isOn = false
    var isEnabled = true

    static func heading(_ title: String) -> AgentPaneMenuItem { AgentPaneMenuItem(kind: .heading, id: "", title: title) }
    static func note(_ title: String) -> AgentPaneMenuItem { AgentPaneMenuItem(kind: .note, id: "", title: title) }
}

/// One pressable row.
final class AgentPaneMenuRow: ScribbleDrawnButton {
    var item: AgentPaneMenuItem {
        didSet {
            isEnabled = item.isEnabled
            if item.kind == .choice || item.kind == .toggle { setAccessibilityValue(item.isOn ? "on" : "off") }
            needsDisplay = true
        }
    }
    private var isHovering = false { didSet { if isHovering != oldValue { needsDisplay = true } } }
    private var trackingArea: NSTrackingArea?

    init(item: AgentPaneMenuItem) {
        self.item = item
        super.init(frame: .zero)
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .none
        refusesFirstResponder = true
        isEnabled = item.isEnabled
        ScribbleLabels.identify(self, item.id, label: item.title)
        if item.kind == .choice || item.kind == .toggle {
            setAccessibilityValue(item.isOn ? "on" : "off")
        }
        toolTip = item.detail
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    static let titleFont = AereTheme.nsBodyFont(size: 12.5, weight: .medium)
    static let detailFont = AereTheme.nsBodyFont(size: 10.5)

    func height(forWidth width: CGFloat) -> CGFloat {
        switch item.kind {
        case .heading: return 24
        case .note: return 22
        default: return item.detail == nil ? 28 : 40
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        if item.kind == .heading || item.kind == .note {
            let font = item.kind == .heading ? AereTheme.nsBodyFont(size: 10, weight: .bold) : AereTheme.nsBodyFont(size: 10.5)
            let text = (item.kind == .heading ? item.title.uppercased() : item.title) as NSString
            text.draw(at: NSPoint(x: 10, y: item.kind == .heading ? 8 : 4), withAttributes: [
                .font: font, .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark), .kern: item.kind == .heading ? 0.6 : 0,
            ])
            return
        }
        if (isHovering || isHighlighted) && isEnabled {
            let box = bounds.insetBy(dx: 3, dy: 1)
            ctx.addPath(CGPath(roundedRect: box, cornerWidth: 6, cornerHeight: 6, transform: nil))
            ctx.setFillColor(AereTheme.Swatch.paper.cgColor(dark: dark))
            ctx.fillPath()
        }
        let ink = (isEnabled ? AereTheme.Swatch.ink : AereTheme.Swatch.inkFaint).resolved(dark: dark)
        var x: CGFloat = 10
        if item.kind == .choice || item.kind == .toggle {
            // A box for toggles, room for a tick for choices.
            let mark = CGRect(x: 10, y: 8, width: 12, height: 12)
            if item.kind == .toggle {
                ctx.addPath(CGPath(roundedRect: mark, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil))
                ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
                ctx.setLineWidth(1.2)
                ctx.strokePath()
            }
            if item.isOn {
                ctx.addPath(ScribblePen.checkmark(in: mark.insetBy(dx: -1, dy: -1), seed: AereTheme.seed(for: item.id)).cgPath)
                ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
                ctx.setLineWidth(2)
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                ctx.strokePath()
            }
            x = 30
        }
        let shortcutWidth: CGFloat = item.shortcut.map { ($0 as NSString).size(withAttributes: [.font: Self.detailFont]).width + 14 } ?? 0
        let titleRect = NSRect(x: x, y: 6, width: max(0, bounds.width - x - 10 - shortcutWidth), height: 17)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        (item.title as NSString).draw(with: titleRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: [
            .font: item.kind == .choice && item.isOn ? AereTheme.nsBodyFont(size: 12.5, weight: .semibold) : Self.titleFont,
            .foregroundColor: ink, .paragraphStyle: style,
        ])
        if let detail = item.detail {
            let rect = NSRect(x: x, y: 22, width: max(0, bounds.width - x - 10), height: 14)
            (detail as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: [
                .font: Self.detailFont, .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark), .paragraphStyle: style,
            ])
        }
        if let shortcut = item.shortcut {
            let size = (shortcut as NSString).size(withAttributes: [.font: Self.detailFont])
            (shortcut as NSString).draw(at: NSPoint(x: bounds.width - 10 - size.width, y: 8), withAttributes: [
                .font: Self.detailFont, .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark),
            ])
        }
    }
}

/// The menu card.
final class AgentPaneMenuView: FlippedDrawnView {
    let name: String
    private(set) var rows: [AgentPaneMenuRow] = []
    private let scroll = NSScrollView()
    private let content = FlippedView()
    var onPick: ((AgentPaneMenuItem) -> Void)?
    static let maxHeight: CGFloat = 380

    /// `name` says which menu it is (`add`, `model`, `options`); the card's identifier is `aere.agentPane.menu`.
    init(name: String, items: [AgentPaneMenuItem]) {
        self.name = name
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.agentPane.menu", label: "Menu")
        setAccessibilityElement(true)
        setAccessibilityRole(.menu)
        setAccessibilityValue(name)
        scroll.documentView = content
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        addSubview(scroll)
        setItems(items)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setItems(_ items: [AgentPaneMenuItem]) {
        // The same rows (a toggle flipped, a choice changed): updated in place, so the menu doesn't flicker.
        if items.map(\.id) == rows.map(\.item.id), items.map(\.title) == rows.map(\.item.title) {
            for (row, item) in zip(rows, items) { row.item = item }
            return
        }
        rows.forEach { $0.removeFromSuperview() }
        rows = items.map { item in
            let row = AgentPaneMenuRow(item: item)
            if item.kind != .heading && item.kind != .note {
                row.target = self
                row.action = #selector(rowPressed(_:))
            }
            content.addSubview(row)
            return row
        }
        needsLayout = true
    }

    /// The row with identifier `id` (tests).
    func row(_ id: String) -> AgentPaneMenuRow? { rows.first { $0.item.id == id } }

    @objc private func rowPressed(_ sender: AgentPaneMenuRow) { onPick?(sender.item) }

    var preferredWidth: CGFloat {
        let widest = rows.map { row -> CGFloat in
            let title = (row.item.title as NSString).size(withAttributes: [.font: AgentPaneMenuRow.titleFont]).width
            let detail = row.item.detail.map { ($0 as NSString).size(withAttributes: [.font: AgentPaneMenuRow.detailFont]).width } ?? 0
            let shortcut: CGFloat = row.item.shortcut == nil ? 0 : 44
            return max(title + shortcut, detail) + 44
        }.max() ?? 160
        return min(320, max(200, ceil(widest)))
    }

    private var contentHeight: CGFloat { rows.reduce(CGFloat(8)) { $0 + $1.height(forWidth: 200) } + 8 }

    func height(forWidth width: CGFloat) -> CGFloat { min(Self.maxHeight, contentHeight) + AereTheme.compactShadowOffset }

    override func layout() {
        super.layout()
        let off = AereTheme.compactShadowOffset
        let card = NSRect(x: 0, y: 0, width: bounds.width - off, height: bounds.height - off)
        scroll.frame = card.insetBy(dx: 3, dy: 3)
        let width = scroll.contentSize.width
        var y: CGFloat = 5
        for row in rows {
            let h = row.height(forWidth: width)
            row.frame = NSRect(x: 0, y: y, width: width, height: h)
            y += h
        }
        content.frame = NSRect(x: 0, y: 0, width: width, height: y + 5)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let off = AereTheme.compactShadowOffset
        let card = NSRect(x: 0, y: 0, width: bounds.width - off, height: bounds.height - off)
        ScribbleCardPainter.drawCard(ctx, rect: card, seed: AereTheme.seed(for: "aere.agentPane.menu.\(name)"), dark: dark,
                                     radius: 10, offset: off, lineWidth: AereTheme.line * 0.9)
    }
}

/// Catches a click outside the open menu (closes it). Clear; covers the pane under the menu.
final class AgentPaneMenuShield: NSView {
    var onClick: (() -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }
    override var mouseDownCanMoveWindow: Bool { false }
}

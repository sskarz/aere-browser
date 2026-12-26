//
//  NoteRowView.swift
//  Aere Browser
//
//  (M14) The sidebar row of a Note: page glyph + the note's first line; selected like a tab row. Its class,
//  GlyphItemRowView, is an Easel's row too (EaselRowView).
//

import AppKit
import SwiftUI

/// (M14) The sidebar row of a Note: page glyph + name; selected like a tab row.
final class NoteRowView: GlyphItemRowView {
    init(itemID: UUID) {
        super.init(itemID: itemID, glyph: .note, kind: "note", closeLabel: "Close Note") { [itemID] _ in
            "aere.noteRow.\(itemID.uuidString)"
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// (2026-12-12) The sidebar row of the window's agent chat opened as a tab: the agent glyph + the agent's name.
final class AgentChatRowView: WindowTabRowView {
    init(itemID: UUID) {
        super.init(itemID: itemID, glyph: .agent, kind: "agentChat", closeLabel: "Close Chat") { _ in
            "aere.agentChatRow"
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// The sidebar row of Learn Aere, opened as a tab.
final class LearnRowView: WindowTabRowView {
    init(itemID: UUID) {
        super.init(itemID: itemID, glyph: .learn, kind: "learn", closeLabel: "Close Learn Aere") { _ in "aere.learnRow" }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// The row of a tab that belongs to its window alone.
class WindowTabRowView: GlyphItemRowView {
    // Not a workspace item: it can't be dragged anywhere, a click selects it.
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onSelect?()
    }
}

/// The sidebar row of an Easel or a Note: glyph + name, a × on hover or selection; selected like a tab row.
class GlyphItemRowView: ScribbleDrawnView, SidebarRenamableRow {
    let itemID: UUID
    var dragItemID: UUID { itemID }
    var onSelect: (() -> Void)?
    /// The × (and a middle click): what closing means is up to the window (Pinned: unload, Today: archive).
    var onClose: (() -> Void)?
    var menuProvider: (() -> NSMenu?)?
    var keysProvider: (() -> ItemRowKeys)?
    private let rename = SidebarRowRename()
    private(set) var name = ""
    private(set) var depth = 0
    /// Whether the row is in Pinned (its × says "Close Easel" / "Close Note", as a pinned site's does; both leave the row).
    private(set) var isPinned = false
    var isSelected = false {
        didSet {
            guard isSelected != oldValue else { return }
            setAccessibilityValue(isSelected ? "selected" : "")
            updateCloseVisibility()
            needsDisplay = true
        }
    }
    private let titleLabel = NSTextField(labelWithString: "")
    /// Same glyph, size and show rules as a tab row's (hover or selected).
    let closeButton: ScribbleIconButton
    private var isHovering = false {
        didSet {
            updateCloseVisibility()
            needsDisplay = true
        }
    }
    private var trackingArea: NSTrackingArea?
    private let glyph: ScribbleGlyph
    /// The row's accessibility id for a name.
    private let rowIdentifier: (String) -> String

    /// `kind` names the × (`aere.<kind>CloseButton.<id>`).
    init(itemID: UUID, glyph: ScribbleGlyph, kind: String, closeLabel: String, rowIdentifier: @escaping (String) -> String) {
        self.itemID = itemID
        self.glyph = glyph
        self.rowIdentifier = rowIdentifier
        closeButton = ScribbleIconButton(glyph: .close, identifier: "aere.\(kind)CloseButton.\(itemID.uuidString)",
                                         label: closeLabel)
        super.init(frame: NSRect(x: 0, y: 0, width: 200, height: TabRowView.height))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        titleLabel.font = AereTheme.nsBodyFont(size: 13, weight: .medium)
        titleLabel.textColor = AereTheme.Swatch.ink.nsColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.cell?.usesSingleLineMode = true
        closeButton.lineWidth = 1.4
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        [titleLabel, closeButton].forEach(addSubview)
        updateCloseVisibility()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The row takes its own clicks (so presses and drags start here); only the × keeps its own.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if rename.takes(hit) || !closeButton.isHidden && hit.isDescendant(of: closeButton) { return hit }
        return self
    }

    func beginInlineRename(_ done: @escaping (String?) -> Void) {
        rename.begin(on: self, name: name, placeholder: "Name", covering: [titleLabel], done)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        rename.rowWillMove(to: newWindow)
        super.viewWillMove(toWindow: newWindow)
    }

    func configure(name: String, depth: Int, isSelected: Bool, isPinned: Bool = true) {
        // (#804) Only a change of what the layout reads asks for one: every row is configured on every sidebar
        // rebuild, and a layout of each row (a text measurement) was most of an insert's cost.
        let layoutChanged = name != self.name || depth != self.depth || isPinned != self.isPinned
        if name != self.name {
            self.name = name
            ScribbleLabels.identify(self, rowIdentifier(name), label: name)
            titleLabel.stringValue = name
        }
        self.depth = depth
        self.isPinned = isPinned
        self.isSelected = isSelected
        if layoutChanged { needsLayout = true }
    }

    private func updateCloseVisibility() {
        let shows = !isIcon && (isSelected || isHovering)
        if divider != nil, closeButton.isHidden == shows { needsLayout = true }
        closeButton.isHidden = !shows
    }

    @objc private func closeClicked() { onClose?() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHoverArea(&trackingArea)
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }
    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2 { onClose?() }
    }

    private var indent: CGFloat { divider == nil ? CGFloat(depth) * 14 : 0 }

    /// (Tabs on top) It stands in the line across the top (nil: a row of the list).
    var divider: DividerLook? {
        didSet {
            guard divider != oldValue else { return }
            updateCloseVisibility()
            needsLayout = true
            needsDisplay = true
        }
    }
    private var isIcon: Bool { divider != nil && bounds.width < DividerFace.iconOnly }
    var isRenaming: Bool { rename.isActive }

    override func setFrameSize(_ newSize: NSSize) {
        let wasIcon = isIcon
        super.setFrameSize(newSize)
        guard wasIcon != isIcon else { return }
        updateCloseVisibility()
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let labelHeight = titleLabel.fittingSize.height
        titleLabel.isHidden = isIcon || rename.isActive
        if divider != nil {
            let middle = (bounds.height - TopTabs.join) / 2 + 1
            closeButton.frame = NSRect(x: bounds.width - 27, y: middle - 11, width: 22, height: 22)
            titleLabel.frame = NSRect(x: 32, y: middle - labelHeight / 2, width: max(0, bounds.width - 32 - (closeButton.isHidden ? 7 : 28)), height: labelHeight)
            rename.box?.frame = NSRect(x: 26, y: middle - 12.5, width: max(60, bounds.width - 30), height: 25)
            return
        }
        closeButton.frame = NSRect(x: bounds.width - 30, y: (bounds.height - 24) / 2 - 1, width: 24, height: 24)
        titleLabel.frame = NSRect(x: 38 + indent, y: (bounds.height - AereTheme.compactShadowOffset - labelHeight) / 2,
                                  width: bounds.width - 38 - 34 - indent, height: labelHeight)
        let height: CGFloat = 26
        rename.box?.frame = NSRect(x: 30 + indent, y: (bounds.height - AereTheme.compactShadowOffset - height) / 2,
                                   width: max(60, bounds.width - 36 - indent), height: height)
    }

    // (M9) Select on release unless the press became a drag.
    override func mouseDown(with event: NSEvent) {
        if rename.isActive { return }  // a press beside the name box
        if let sidebar = enclosingSidebar { sidebar.beginPress(self, event: event) } else { onSelect?() }
    }
    override func mouseDragged(with event: NSEvent) { enclosingSidebar?.continuePress(event) }
    override func mouseUp(with event: NSEvent) {
        guard let sidebar = enclosingSidebar, sidebar.press != nil, !sidebar.endPress(event) else { return }
        // The first click of a double-click has selected it already.
        if titleLabel.frame.contains(convert(event.locationInWindow, from: nil)), keysProvider?().handleDoubleClick(event) == true { return }
        onSelect?()
    }
    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }

    override func accessibilityPerformPress() -> Bool {
        onSelect?()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: itemID.uuidString)
        let off = AereTheme.compactShadowOffset
        let face = CGRect(x: 1 + indent, y: 1, width: bounds.width - off - 2 - indent, height: bounds.height - off - 2)
        if let divider {
            DividerFace.draw(ctx, in: bounds, look: divider, state: isSelected ? .open : isHovering ? .hovered : .rest, seed: seed, dark: dark)
        } else if isSelected {
            ScribbleCardPainter.drawCard(ctx, rect: face, seed: seed, dark: dark, radius: 9, offset: off,
                                         lineWidth: AereTheme.line * 0.85, wobble: 0.5)
        } else if isHovering {
            // The same faint wash a tab row shows under the pointer.
            ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 9, seed: seed, wobble: 0.5, outline: false).cgPath)
            ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.35)!)
            ctx.fillPath()
        }
        ctx.addPath(glyph.path(in: CGRect(x: isIcon ? (bounds.width - 20) / 2 : 9 + indent + (divider == nil ? 1 : 0),
                                              y: divider == nil ? face.midY - 10 : (bounds.height - TopTabs.join) / 2 - 9, width: 20, height: 20), seed: seed))
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(1.4)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}


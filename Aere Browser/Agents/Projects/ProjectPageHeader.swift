//
//  ProjectPageHeader.swift
//  Aere Browser
//
//  (Agent experience PR A, 2026-12-15) The project page's one 56 pt header row (design.md "Header"), left to right:
//  the project's stamp (26 pt), its name (17 pt semibold in the notebook face, with the red hand-drawn underline) and
//  ▾ — name and ▾ are one button that opens the project menu (`aere.project.header.menu`; a double-click on the name
//  renames it in place) — then flexible space, the Needs you pill while any thread waits on the person
//  (`aere.project.header.needsYou`, "! Needs you · 2"), and, only while the threads panel is hidden, the button that
//  brings it back (`aere.project.header.panel`, ⌥⌘P: the panel has its own while it shows). (2026-12-16) No ×: the
//  sidebar and ⌘W leave the project.
//
//  A thread opens in the panel beside it (`ProjectThreadBar`), so this row is always the project's.
//

import AppKit
import SwiftUI
import Foundation

final class ProjectPageHeaderView: FlippedDrawnView, NSTextFieldDelegate {
    struct Model: Equatable {
        var projectName: String
        var icon: ProjectIcon
        var needsYou = 0
        var panelShown = true
    }

    private(set) var model = Model(projectName: "", icon: .stamp(.star, .ink))
    var onMenu: ((NSView) -> Void)?
    var onNeedsYou: (() -> Void)?
    var onPanel: (() -> Void)?
    /// A new name typed in place, and the header as it was when the field opened (the project it renames).
    var onRename: ((String, Model) -> Void)?

    let stamp = ProjectIconView(frame: .zero)
    /// The project's name and ▾: one button.
    let nameButton = ProjectHeaderTitleButton(identifier: "aere.project.header.menu", label: "Project menu")
    let needsYouPill = ProjectNeedsYouPill(frame: .zero)
    /// (Inkwell) The chat's usage ring (set by the agent pane; hidden until its agent reports usage).
    let usageButton = AgentInkwellButton(identifier: "aere.project.header.usage")
    var onUsage: ((NSView) -> Void)?
    let machineChip = AgentMachineChip(identifier: "aere.project.header.machine")
    let panelButton = ProjectPanelToggleButton()
    /// (Screen and terminal)
    let terminalButton = ScribbleIconButton(glyph: .terminal, identifier: "aere.project.header.terminal", label: "Terminal")
    var onTerminal: (() -> Void)?
    /// The rename field (shown while renaming in place).
    let renameField = NSTextField(string: "")
    private(set) var isRenaming = false
    /// What the open rename field renames (the header as it was when it opened).
    private(set) var renameTarget: Model?

    static let height: CGFloat = 56
    static let sidePadding: CGFloat = 20
    /// The name truncates in the middle past this.
    static let maxNameWidth: CGFloat = 320

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.project.header", label: "Project")
        setAccessibilityElement(false)
        nameButton.titleFont = AereTheme.nsTitleFont(size: 17, weight: .semibold)
        nameButton.underlined = true
        nameButton.onPress = { [weak self] in guard let self else { return }; self.onMenu?(self.nameButton) }
        nameButton.onDoubleClick = { [weak self] in self?.beginRename() }
        needsYouPill.onPress = { [weak self] in self?.onNeedsYou?() }
        usageButton.onPress = { [weak self] view in self?.onUsage?(view) }
        panelButton.target = self
        panelButton.action = #selector(panelPressed)
        terminalButton.toolTip = "Terminal"
        terminalButton.target = self
        terminalButton.action = #selector(terminalPressed)
        ScribbleLabels.makePlain(renameField, font: AereTheme.nsTitleFont(size: 17, weight: .semibold), multiline: false)
        ScribbleLabels.identify(renameField, "aere.project.header.rename", label: "Name")
        renameField.delegate = self
        renameField.isHidden = true
        [stamp, nameButton, needsYouPill, usageButton, machineChip, terminalButton, panelButton, renameField]
            .forEach(addSubview)
        apply(model)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func apply(_ model: Model) {
        let old = self.model
        self.model = model
        stamp.icon = model.icon
        nameButton.title = model.projectName
        nameButton.setAccessibilityValue(model.projectName)
        needsYouPill.count = model.needsYou
        needsYouPill.isHidden = model.needsYou == 0
        panelButton.isOn = model.panelShown
        panelButton.isHidden = model.panelShown
        // (Review M1) A rename left open is cancelled when what it renames changes (another project, or renamed elsewhere).
        if old.projectName != model.projectName { endRename(commit: false) }
        if old != model { needsLayout = true; needsDisplay = true }
    }

    @objc private func panelPressed() { onPanel?() }
    @objc private func terminalPressed() { onTerminal?() }

    // MARK: Renaming in place

    func beginRename() {
        guard !isRenaming else { return }
        isRenaming = true
        renameTarget = model
        renameField.stringValue = model.projectName
        renameField.isHidden = false
        nameButton.isHidden = true
        needsLayout = true
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(renameField)
        renameField.currentEditor()?.selectAll(nil)
    }

    func endRename(commit: Bool) {
        guard isRenaming else { return }
        isRenaming = false
        let target = renameTarget ?? model
        renameTarget = nil
        let text = renameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        renameField.isHidden = true
        nameButton.isHidden = false
        if window?.firstResponder === renameField.currentEditor() { window?.makeFirstResponder(nil) }
        apply(model)
        if commit, !text.isEmpty { onRename?(text, target) }
        needsLayout = true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) { endRename(commit: false); return true }
        if selector == #selector(NSResponder.insertNewline(_:)) { endRename(commit: true); return true }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) { endRename(commit: true) }

    // MARK: Layout

    override func layout() {
        super.layout()
        let pad = Self.sidePadding
        let mid = Self.height / 2
        // Right side: the panel button (the panel is hidden), the terminal, then the ring and the pill.
        panelButton.frame = NSRect(x: bounds.width - 14 - 28, y: mid - 14, width: 28, height: 28)
        terminalButton.frame = NSRect(x: (panelButton.isHidden ? bounds.width - 14 : panelButton.frame.minX - 4) - 28, y: mid - 14, width: 28, height: 28)
        var right = terminalButton.frame.minX - 12
        if usageButton.hasUsage {
            usageButton.isCompact = right - usageButton.preferredWidth - (needsYouPill.isHidden ? 0 : needsYouPill.preferredWidth + 12) - pad - 38 < 180
            let w = usageButton.isCompact ? AgentInkwellButton.compactWidth : usageButton.preferredWidth
            usageButton.frame = NSRect(x: right - w, y: mid - 12, width: w, height: 24)
            right = usageButton.frame.minX - 10
        }
        if machineChip.hasMachines {
            machineChip.isCompact = right - machineChip.preferredWidth - (needsYouPill.isHidden ? 0 : needsYouPill.preferredWidth + 12) - pad - 38 < 240
            let w = machineChip.isCompact ? AgentMachineChip.compactWidth : machineChip.preferredWidth
            machineChip.frame = NSRect(x: right - w, y: mid - AgentMachineChip.height / 2, width: w, height: AgentMachineChip.height)
            right = machineChip.frame.minX - 10
        }
        if !needsYouPill.isHidden {
            let w = needsYouPill.preferredWidth
            needsYouPill.frame = NSRect(x: right - w, y: mid - 13, width: w, height: 26)
            right = needsYouPill.frame.minX - 12
        }
        stamp.frame = NSRect(x: pad, y: mid - 13, width: 26, height: 26)
        let x = stamp.frame.maxX + 12
        nameButton.frame = NSRect(x: x, y: mid - 15, width: min(Self.maxNameWidth + 20, nameButton.preferredWidth, max(40, right - x)), height: 30)
        if isRenaming { renameField.frame = NSRect(x: x, y: mid - 11, width: min(320, max(80, right - x)), height: 22) }
    }
}

// MARK: - Pieces

/// Text and a ▾ as one button: the project's name (underlined in red). A click opens its menu;
/// a double-click on the text renames (the menu waits out the double-click time when the text was clicked).
final class ProjectHeaderTitleButton: FlippedDrawnView {
    let label = NSTextField(labelWithString: "")
    var onPress: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    var title = "" { didSet { label.stringValue = title; toolTip = title; needsDisplay = true } }
    var titleFont = AereTheme.nsBodyFont(size: 15, weight: .semibold) { didSet { label.font = titleFont } }
    var underlined = false
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    private var pending: DispatchWorkItem?

    init(identifier: String, label name: String) {
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: name)
        setAccessibilityElement(true)
        setAccessibilityRole(.popUpButton)
        label.font = titleFont
        label.textColor = AereTheme.Swatch.ink.nsColor
        label.lineBreakMode = .byTruncatingMiddle
        label.maximumNumberOfLines = 1
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, frame.contains(point) else { return nil }
        return self
    }

    var textWidth: CGFloat { ceil(label.attributedStringValue.size().width) + 4 }
    /// Text, 8 pt gap, ▾.
    var preferredWidth: CGFloat { min(ProjectPageHeaderView.maxNameWidth, textWidth) + 8 + 12 + 4 }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityPerformPress() -> Bool { onPress?(); return true }
    override func accessibilityPerformShowMenu() -> Bool { onPress?(); return true }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let onText = point.x < label.frame.maxX
        if event.clickCount >= 2, onText {
            pending?.cancel()
            pending = nil
            onDoubleClick?()
            return
        }
        guard event.clickCount == 1 else { return }
        if onText, onDoubleClick != nil {
            // The text: wait out a double-click before opening the menu.
            let work = DispatchWorkItem { [weak self] in
                self?.pending = nil
                self?.onPress?()
            }
            pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + min(NSEvent.doubleClickInterval, 0.35), execute: work)
        } else {
            onPress?()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func layout() {
        super.layout()
        let tw = min(textWidth, bounds.width - 24)
        let h = ceil(label.fittingSize.height)
        label.frame = NSRect(x: 2, y: (bounds.height - h) / 2 - (underlined ? 2 : 0), width: tw, height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        if hovering {
            ctx.addPath(ScribblePen.roughRoundedRect(bounds.insetBy(dx: 0, dy: 1), radius: 6, seed: 5, wobble: 0.4, outline: false).cgPath)
            ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.3)!)
            ctx.fillPath()
        }
        if underlined {
            ScribbleCardPainter.drawUnderline(ctx, under: label.frame.offsetBy(dx: 0, dy: 1), textWidth: label.frame.width - 4,
                                              seed: AereTheme.seed(for: title), dark: dark)
        }
        // ▾, 8 pt right of the text.
        let cx = label.frame.maxX + 8 + 5
        let cy = bounds.midY - (underlined ? 2 : 0)
        ctx.move(to: CGPoint(x: cx - 4, y: cy - 2))
        ctx.addLine(to: CGPoint(x: cx, y: cy + 2))
        ctx.addLine(to: CGPoint(x: cx + 4, y: cy - 2))
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
        ctx.setLineWidth(1.5)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}

/// A plain text button (an artifact's bar: its thread).
final class ProjectHeaderTextButton: FlippedDrawnView {
    private let label = NSTextField(labelWithString: "")
    var onPress: (() -> Void)?
    var title = "" { didSet { label.stringValue = title; setAccessibilityValue(title) } }
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }

    init(identifier: String, label name: String) {
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: name)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        label.font = AereTheme.nsBodyFont(size: 14)
        label.textColor = AereTheme.Swatch.inkSecondary.nsColor
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// (Play-test) The text field's own padding counts: "Aere Site" was cut to "Aere S…".
    var preferredWidth: CGFloat { ceil(max(label.fittingSize.width, label.attributedStringValue.size().width + 4)) + 12 }

    override func hitTest(_ point: NSPoint) -> NSView? { !isHidden && frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityPerformPress() -> Bool { onPress?(); return true }
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func layout() {
        super.layout()
        let h = ceil(label.fittingSize.height)
        label.frame = NSRect(x: 6, y: (bounds.height - h) / 2, width: bounds.width - 12, height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard hovering, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.addPath(ScribblePen.roughRoundedRect(bounds.insetBy(dx: 0, dy: 1), radius: 6, seed: 9, wobble: 0.4, outline: false).cgPath)
        ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.3)!)
        ctx.fillPath()
    }
}

/// "! Needs you · 2": red words on a pale red capsule.
final class ProjectNeedsYouPill: FlippedDrawnView {
    var onPress: (() -> Void)?
    var count = 0 {
        didSet {
            guard count != oldValue else { return }
            setAccessibilityValue(String(count))
            setAccessibilityLabel("Needs you, \(count)")
            needsDisplay = true
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.project.header.needsYou", label: "Needs you")
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        toolTip = "Threads waiting on you"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var text: String { "Needs you · \(count)" }
    private var font: NSFont { AereTheme.nsBodyFont(size: 12.5, weight: .semibold) }
    var preferredWidth: CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) + 12 + 16 + 6 + 12 }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityPerformPress() -> Bool { onPress?(); return true }
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let red = AereTheme.Swatch.accent.cgColor(dark: dark)
        let face = bounds.insetBy(dx: 1, dy: 1)
        let path = ScribblePen.roughRoundedRect(face, radius: face.height / 2, seed: 17, wobble: 0.4, outline: false).cgPath
        ctx.addPath(path)
        ctx.setFillColor(AereTheme.Swatch.accentTint.cgColor(dark: dark))
        ctx.fillPath()
        // The "!" disc.
        let disc = CGRect(x: 12, y: bounds.midY - 8, width: 16, height: 16)
        ctx.setFillColor(red)
        ctx.fillEllipse(in: disc)
        let bang = NSAttributedString(string: "!", attributes: [.font: AereTheme.nsBodyFont(size: 11, weight: .heavy),
                                                                .foregroundColor: AereTheme.Swatch.card.resolved(dark: dark)])
        let bs = bang.size()
        bang.draw(at: NSPoint(x: disc.midX - bs.width / 2, y: disc.midY - bs.height / 2))
        let label = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: AereTheme.Swatch.accent.resolved(dark: dark)])
        let ls = label.size()
        label.draw(at: NSPoint(x: disc.maxX + 6, y: bounds.midY - ls.height / 2))
    }
}

/// The sidebar-right glyph: a box with its right part filled while the panel shows.
final class ProjectPanelToggleButton: ScribbleDrawnButton {
    var isOn = true {
        didSet {
            guard isOn != oldValue else { return }
            setAccessibilityValue(isOn ? "shown" : "hidden")
            setAccessibilityLabel(isOn ? "Hide the threads panel" : "Show the threads panel")
            needsDisplay = true
        }
    }
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }

    convenience init() { self.init(identifier: "aere.project.header.panel") }

    init(identifier: String) {
        super.init(frame: .zero)
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .none
        ScribbleLabels.identify(self, identifier, label: "Hide the threads panel")
        setAccessibilityValue("shown")
        toolTip = "Show or hide the threads panel (⌥⌘P)"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 28, height: 28) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        // Pressed in while the panel shows.
        if hovering || isHighlighted || isOn {
            ctx.addPath(ScribblePen.roughRoundedRect(bounds.insetBy(dx: 1, dy: 1), radius: 7, seed: 3, wobble: 0.5, outline: false).cgPath)
            ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: hovering || isHighlighted ? 0.45 : 0.22)!)
            ctx.fillPath()
        }
        let box = CGRect(x: bounds.midX - 8, y: bounds.midY - 7, width: 16, height: 14)
        let ink = AereTheme.Swatch.ink.cgColor(dark: dark)
        if isOn {
            ctx.addPath(CGPath(roundedRect: CGRect(x: box.midX + 1, y: box.minY, width: box.width / 2 - 1, height: box.height),
                               cornerWidth: 2, cornerHeight: 2, transform: nil))
            ctx.setFillColor(ink)
            ctx.fillPath()
        } else {
            ctx.move(to: CGPoint(x: box.midX + 1.5, y: box.minY))
            ctx.addLine(to: CGPoint(x: box.midX + 1.5, y: box.maxY))
        }
        ctx.addPath(CGPath(roundedRect: box, cornerWidth: 3, cornerHeight: 3, transform: nil))
        ctx.setStrokeColor(ink)
        ctx.setLineWidth(1.6)
        ctx.strokePath()
    }
}

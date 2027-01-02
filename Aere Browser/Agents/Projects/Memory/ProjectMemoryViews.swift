//
//  ProjectMemoryViews.swift
//  Aere Browser
//
//  (Project memory, part 2, 2026-12-17) What the person sees of a project's memory, under Memory
//  in the project's settings (`ProjectSettingsCard`):
//
//  - `ProjectMemoryRowView`: the index ("Index · MEMORY.md") and one row per note: its name, its one-line description,
//    and who changed it last and when ("Saved by t3 (Claude Code) · Dec 17, 9:15 AM", "Your rule", "Changed outside
//    Aere"). Click or ⌘↓ opens it in the editor, Return or Rename… renames a note, × / ⌫ / Delete Note removes it at
//    once with Undo; Earlier Versions puts back what a save replaced; Show in Finder.
//  - `ProjectMemoryEditorCard`: a card to write or change a note (name, when to read it, the text, "This is my rule")
//    or the index (its text only). Save writes it as the person's; what Aere refuses (a second note on the subject, a
//    secret, too long) shows under it.
//

import AereAgentKit
import AppKit
import Foundation
import SwiftUI

/// One memory row: the index or a note.
final class ProjectMemoryRowView: KeyedItemView {
    private(set) var item: ProjectContextView.MemoryItem
    var onShowInFinder: (() -> Void)?
    /// Earlier versions (newest first) and putting one back.
    var versions: (() -> [(title: String, url: URL)])?
    var onRestore: ((URL) -> Void)?
    /// The line of the Context tab that has this row's menu.
    weak var standIn: NSView?
    private let nameLabel = ScribbleLabels.body("", size: 15, swatch: .ink, weight: .medium)
    private let detailLabel = ScribbleLabels.body("", size: 13)
    var shownDetail: String { detailLabel.stringValue }
    private let lineLabel = ScribbleLabels.body("", size: 12.5)
    let deleteButton: ScribbleIconButton
    private let baseID: String
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    private var area: NSTrackingArea?

    init(item: ProjectContextView.MemoryItem, identifier: String) {
        self.item = item
        baseID = identifier
        deleteButton = ScribbleIconButton(glyph: .close, identifier: identifier + ".delete", label: "Delete “\(item.name)”")
        super.init(itemID: item.file, kind: item.isIndex ? "memory index" : "memory note")
        ScribbleLabels.identify(self, identifier, label: item.name)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        for label in [nameLabel, detailLabel, lineLabel] {
            label.lineBreakMode = .byTruncatingTail
            label.setAccessibilityElement(false)
        }
        deleteButton.target = self
        deleteButton.action = #selector(deletePressed)
        deleteButton.lineWidth = 1.3
        deleteButton.toolTip = "Delete this note"
        itemMenu = { [weak self] in self?.rowMenu() ?? ItemMenu() }
        [nameLabel, detailLabel, lineLabel, deleteButton].forEach(addSubview)
        apply(item)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func apply(_ item: ProjectContextView.MemoryItem) {
        cachedActions = nil
        self.item = item
        nameLabel.stringValue = item.isRule ? "\(item.name) · Rule" : item.name
        detailLabel.stringValue = item.detail
        lineLabel.stringValue = item.line
        deleteButton.isHidden = item.isIndex || !hovering
        setAccessibilityLabel(item.name)
        // (The line already starts "Your rule" for the person's own rule: say it once.)
        let rule = item.isRule && !item.line.hasPrefix("Your rule") ? "Your rule" : nil
        setAccessibilityValue([rule, item.detail, item.line].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "))
        toolTip = item.isIndex ? "MEMORY.md: the index agents read first" : item.file
        needsLayout = true
        needsDisplay = true
    }

    static let preferredHeight: CGFloat = 68

    private func rowMenu() -> ItemMenu {
        var menu = ItemMenu()
        menu.open = [.init("Open", "\(baseID).open") { [weak self] in self?.onOpen?() }]
        let earlier = versions?() ?? []
        let submenu = NSMenu()
        for (index, version) in earlier.prefix(10).enumerated() {
            submenu.addAction(version.title, "\(baseID).version.\(index)") { [weak self] in self?.onRestore?(version.url) }
        }
        if !earlier.isEmpty { menu.own.append(.submenu(title: "Put Back an Earlier Version", identifier: "\(baseID).versions", submenu)) }
        menu.own.append(.action(.init("Show in Finder", "\(baseID).finder") { [weak self] in self?.onShowInFinder?() }))
        if !item.isIndex {
            menu.rename = .init("Rename…", "\(baseID).rename") { [weak self] in self?.onRename?() }
            menu.delete = [.init("Delete Note", "\(baseID).deleteItem") { [weak self] in self?.onDelete?() }]
        }
        return menu
    }

    func menu() -> NSMenu { rowMenu().build() ?? NSMenu() }

    @objc private func deletePressed() { onDelete?() }

    // The row is one accessibility element (its × only shows on hover), so VoiceOver gets what a click and the menu do:
    // press opens it, and the menu's commands are its actions.
    override func accessibilityPerformPress() -> Bool {
        guard let onOpen else { return false }
        onOpen()
        return true
    }

    /// (Review) Built once per item: VoiceOver asks often, and the menu lists the note's versions on disk.
    private var cachedActions: [NSAccessibilityCustomAction]??

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        if let cachedActions { return cachedActions }
        let actions = rowMenu().build().map { Self.actions(in: $0, prefix: "") }
        cachedActions = .some(actions)
        return actions
    }

    private static func actions(in menu: NSMenu, prefix: String) -> [NSAccessibilityCustomAction] {
        menu.items.flatMap { item -> [NSAccessibilityCustomAction] in
            if let submenu = item.submenu { return actions(in: submenu, prefix: item.title + ": ") }
            guard !item.isSeparatorItem, item.isEnabled, item.action != nil else { return [] }
            return [NSAccessibilityCustomAction(name: prefix + item.title) {
                guard let index = menu.items.firstIndex(of: item) else { return false }
                menu.performActionForItem(at: index)
                return true
            }]
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        // (Mini, 2026-12-25) Once: it follows the row by itself, and one that is made anew under the pointer never says that it left.
        guard area == nil else { return }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        self.area = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        deleteButton.isHidden = item.isIndex
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        deleteButton.isHidden = true
    }

    override func mouseUp(with event: NSEvent) {
        guard event.clickCount == 1, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onOpen?()
    }

    override func layout() {
        super.layout()
        let x: CGFloat = 36
        let right = bounds.width - 34
        deleteButton.frame = NSRect(x: right + 4, y: (bounds.height - 22) / 2, width: 22, height: 22)
        nameLabel.frame = NSRect(x: x, y: 6, width: right - x - 4, height: 21)
        detailLabel.frame = NSRect(x: x, y: 27, width: right - x - 4, height: 18)
        lineLabel.frame = NSRect(x: x, y: 45, width: right - x - 4, height: 17)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        if hovering {
            ctx.addPath(ScribblePen.roughRoundedRect(bounds.insetBy(dx: 1, dy: 1), radius: 8, seed: AereTheme.seed(for: item.file),
                                                     wobble: 0.35, outline: false).cgPath)
            ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.16) ?? .clear)
            ctx.fillPath()
        }
        // A sheet of paper with lines (a rule gets a heavier pen).
        let sheet = CGRect(x: 11, y: 10, width: 15, height: 19)
        ctx.addPath(ScribblePen.roughRoundedRect(sheet, radius: 2.5, seed: AereTheme.seed(for: item.name), wobble: 0.3, outline: true).cgPath)
        for line in 0..<3 {
            let y = sheet.minY + 6 + CGFloat(line) * 4
            ctx.move(to: CGPoint(x: sheet.minX + 3.5, y: y))
            ctx.addLine(to: CGPoint(x: sheet.maxX - (line == 2 ? 6 : 3.5), y: y))
        }
        ctx.setStrokeColor((item.isRule ? AereTheme.Swatch.accent : AereTheme.Swatch.ink).cgColor(dark: dark))
        ctx.setLineWidth(item.isRule ? 1.8 : 1.3)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}

/// Reads (rendered Markdown) or edits (raw Markdown) a note or the index as the person.
final class ProjectMemoryEditorCard: OverlayCardView {
    enum Mode: Equatable { case reading, editing }

    struct Result: Equatable {
        var name: String
        var description: String
        var body: String
        var isRule: Bool
    }

    let nameBox = ScribbleFieldBox(identifier: "aere.memoryEditor.name", placeholder: "Name")
    let descriptionBox = ScribbleFieldBox(identifier: "aere.memoryEditor.description", placeholder: "In one line (optional)")
    let bodyBox = ScribbleCodeBox(identifier: "aere.memoryEditor.body", placeholder: "What agents should know")
    let ruleToggle = ScribbleToggle(identifier: "aere.memoryEditor.rule", label: "This is my rule")
    private let ruleLabel = ScribbleLabels.body("This is my rule: agents follow it, and only I can remove it", size: 12)
    private let readHeaderLabel = ScribbleLabels.body("", size: 16, swatch: .ink, weight: .semibold)
    private let readSubtitleLabel = ScribbleLabels.body("", size: 12.5, swatch: .inkSecondary)
    var shownSubtitle: String { readSubtitleLabel.stringValue }
    private let markdownScroll = NSScrollView()
    let markdownView = AgentPaneMarkdownView(frame: .zero)
    let errorLabel = ScribbleLabels.body("", size: 11.5, swatch: .warningText)
    private(set) var editButton: ScribbleNSButton!
    private(set) var saveButton: ScribbleNSButton!
    private(set) var cancelButton: ScribbleNSButton!
    private(set) var mode: Mode = .editing
    /// The index: only its text.
    let isIndex: Bool
    var onSave: ((Result) -> Void)?
    /// As it was opened, and as it was when closing it was held back.
    private var opened: Result?, held: Result?

    init(title: String, isIndex: Bool, name: String = "", description: String = "", body: String = "", isRule: Bool = false) {
        self.isIndex = isIndex
        super.init(identifier: "aere.memoryEditor", title: title)
        keepsTabInside = true
        nameBox.field.stringValue = name
        descriptionBox.field.stringValue = description
        bodyBox.text = body
        bodyBox.tabGoesOn = !isIndex
        ruleToggle.isOn = isRule
        nameBox.field.delegate = self
        descriptionBox.field.delegate = self
        ScribbleLabels.identify(errorLabel, "aere.memoryEditor.error")
        errorLabel.isHidden = true
        errorLabel.lineBreakMode = .byWordWrapping
        errorLabel.maximumNumberOfLines = 4
        errorLabel.cell?.wraps = true
        ruleLabel.setAccessibilityElement(false)

        readHeaderLabel.maximumNumberOfLines = 2
        readHeaderLabel.lineBreakMode = .byWordWrapping
        readSubtitleLabel.maximumNumberOfLines = 2
        readSubtitleLabel.lineBreakMode = .byWordWrapping
        markdownView.style = .side
        markdownScroll.drawsBackground = false
        markdownScroll.hasVerticalScroller = true
        markdownScroll.autohidesScrollers = true
        markdownScroll.borderType = .noBorder
        markdownScroll.scrollerStyle = .overlay
        markdownScroll.documentView = markdownView

        editButton = .make("Edit", identifier: "aere.memoryEditor.edit", style: .primary, target: self, action: #selector(editClicked))
        saveButton = .make("Save", identifier: "aere.memoryEditor.save", style: .primary, target: self, action: #selector(saveClicked))
        cancelButton = .make("Cancel", identifier: "aere.memoryEditor.cancel", target: self, action: #selector(cancelClicked))
        onSubmit = { [weak self] in self?.saveClicked() }

        let readViews: [NSView] = [readHeaderLabel, readSubtitleLabel, markdownScroll, editButton]
        let editViews: [NSView] = isIndex
            ? [bodyBox, errorLabel, saveButton, cancelButton]
            : [nameBox, descriptionBox, bodyBox, ruleToggle, ruleLabel, errorLabel, saveButton, cancelButton]
        (readViews + editViews).forEach(addSubview)

        let hasContent = !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        setMode(hasContent ? .reading : .editing, focuses: true)
        opened = result
    }

    func setMode(_ newMode: Mode, focuses: Bool = true) {
        mode = newMode
        let isReading = newMode == .reading
        if isReading {
            let current = result
            readHeaderLabel.stringValue = isIndex ? "MEMORY.md" : (current.isRule ? "\(current.name) \u{00B7} Rule" : current.name)
            readSubtitleLabel.stringValue = isIndex ? "" : ProjectMemoryStore.previewDescription(current.description, body: current.body)
            markdownView.show(current.body)
        }
        readHeaderLabel.isHidden = !isReading || readHeaderLabel.stringValue.isEmpty
        readSubtitleLabel.isHidden = !isReading || readSubtitleLabel.stringValue.isEmpty
        markdownScroll.isHidden = !isReading
        editButton.isHidden = !isReading

        nameBox.isHidden = isReading || isIndex
        descriptionBox.isHidden = isReading || isIndex
        bodyBox.isHidden = isReading
        ruleToggle.isHidden = isReading || isIndex
        ruleLabel.isHidden = isReading || isIndex
        saveButton.isHidden = isReading
        cancelButton.title = isReading ? "Done" : "Cancel"
        cancelButton.setAccessibilityLabel(isReading ? "Done" : "Cancel")
        cancelButton.invalidateIntrinsicContentSize()

        if focuses, !isReading {
            focus(isIndex ? bodyBox.field : (nameBox.field.stringValue.isEmpty ? nameBox.field : bodyBox.field))
        }
        superview?.needsLayout = true
        needsLayout = true
    }

    @objc func editClicked() {
        setMode(.editing, focuses: true)
    }

    /// Esc, or a click beside the card, with something written in it: the first one only says so.
    override func leaveForm() -> Bool {
        let result = result
        guard result != opened, result != held else { return false }
        held = result
        showError("Not saved yet. Once more throws it away.")
        return true
    }
    override var staysForClickBeside: Bool { leaveForm() }

    /// ⌘Return saves, also from the text, where Return is a new line.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        guard mode == .editing, isReturn, event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command, window?.isKeyWindow == true,
              (superview as? OverlayView)?.isOutgoing != true else { return super.performKeyEquivalent(with: event) }
        saveClicked()
        return true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var result: Result {
        Result(name: nameBox.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
               description: descriptionBox.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
               body: bodyBox.text, isRule: ruleToggle.isOn)
    }

    func showError(_ message: String) {
        errorLabel.stringValue = message
        errorLabel.isHidden = false
        superview?.needsLayout = true
        needsLayout = true
    }

    @objc func saveClicked() { onSave?(result) }
    @objc private func cancelClicked() { onCancel?() }

    private var errorHeight: CGFloat { errorLabel.isHidden ? 0 : 58 }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        if mode == .reading {
            let width = min(560, maxWidth)
            let inner = max(120, width - 2 * Self.padding - AereTheme.shadowOffset - 2)
            let headerH: CGFloat = readHeaderLabel.isHidden ? 0 : ceil(readHeaderLabel.sizeThatFits(NSSize(width: inner, height: 60)).height) + 4
            let subH: CGFloat = readSubtitleLabel.isHidden ? 0 : ceil(readSubtitleLabel.sizeThatFits(NSSize(width: inner, height: 48)).height) + 8
            let contentH = min(380, max(120, markdownView.height(forWidth: inner - 8) + 8))
            let h = 16 + titleLabel.fittingSize.height + 14 + headerH + subH + contentH + 12 + errorHeight + 40 + Self.padding + AereTheme.shadowOffset + 2
            return NSSize(width: width, height: h)
        }
        let fields: CGFloat = isIndex ? 0 : 2 * 44 + 34
        let h = 16 + titleLabel.fittingSize.height + 14 + fields + 220 + 8 + errorHeight + 40 + Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: min(520, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        let r = contentRect
        var y = r.minY
        if mode == .reading {
            if !readHeaderLabel.isHidden {
                let h = ceil(readHeaderLabel.sizeThatFits(NSSize(width: r.width, height: 60)).height)
                readHeaderLabel.frame = NSRect(x: r.minX, y: y, width: r.width, height: h)
                y += h + 4
            }
            if !readSubtitleLabel.isHidden {
                let h = ceil(readSubtitleLabel.sizeThatFits(NSSize(width: r.width, height: 48)).height)
                readSubtitleLabel.frame = NSRect(x: r.minX, y: y, width: r.width, height: h)
                y += h + 8
            }
            let scrollH = max(80, r.maxY - y - errorHeight - 44)
            markdownScroll.frame = NSRect(x: r.minX, y: y, width: r.width, height: scrollH)
            let docWidth = max(60, r.width - 8)
            let docHeight = max(scrollH, markdownView.height(forWidth: docWidth) + 8)
            markdownView.frame = NSRect(x: 0, y: 0, width: docWidth, height: docHeight)
            y += scrollH + 8
            errorLabel.frame = NSRect(x: r.minX, y: y, width: r.width, height: errorHeight)
            y += errorHeight
            let edit = editButton.intrinsicContentSize, cancel = cancelButton.intrinsicContentSize
            editButton.frame = NSRect(x: r.maxX - edit.width, y: y + 4, width: edit.width, height: edit.height)
            cancelButton.frame = NSRect(x: r.maxX - edit.width - 8 - cancel.width, y: y + 4, width: cancel.width, height: cancel.height)
            return
        }
        if !isIndex {
            nameBox.frame = NSRect(x: r.minX, y: y, width: r.width, height: 38)
            y += 44
            descriptionBox.frame = NSRect(x: r.minX, y: y, width: r.width, height: 38)
            y += 44
        }
        bodyBox.frame = NSRect(x: r.minX, y: y, width: r.width, height: 220)
        y += 228
        if !isIndex {
            ruleToggle.frame = NSRect(x: r.minX - 3, y: y, width: 24, height: 24)
            ruleLabel.frame = NSRect(x: r.minX + 24, y: y + 4, width: r.width - 24, height: 17)
            y += 34
        }
        errorLabel.frame = NSRect(x: r.minX, y: y, width: r.width, height: errorHeight)
        y += errorHeight
        let save = saveButton.intrinsicContentSize, cancel = cancelButton.intrinsicContentSize
        saveButton.frame = NSRect(x: r.maxX - save.width, y: y + 4, width: save.width, height: save.height)
        cancelButton.frame = NSRect(x: r.maxX - save.width - 8 - cancel.width, y: y + 4, width: cancel.width, height: cancel.height)
    }
}

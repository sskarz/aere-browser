//
//  HighlightsCards.swift
//  Aere Browser
//
//  (Reading round 2026-12-10) The two Highlights cards, drawn in Scribble:
//  • `aere.highlightCard` (Edit Highlight): the quote, four colour swatches (`aere.highlight.color.<colour>`, the
//    chosen one circled, value "chosen"), a note field (`aere.highlight.note`), Remove (`aere.highlight.remove`) and
//    Done (`aere.highlight.done`). Colour and note apply at once (the page redraws, the store saves).
//  • `aere.highlightsCard` (this page's highlights): rows `aere.highlightRow.<id>` (value "found" / "missing"), the
//    ones the page no longer holds under "Not found on this page" (`aere.highlightsMissingHeader`); per row Send to
//    Note (`aere.highlightSendToNote.<id>`), Add to Easel (`aere.highlightAddToEasel.<id>`), Edit
//    (`aere.highlightEdit.<id>`) and Remove (`aere.highlightRemove.<id>`, at once with an Undo toast); for all: Send All to Note
//    (`aere.highlightsSendAllToNote`) and Add All to Easel ▾ (`aere.highlightsAddAllToEasel`, a menu of New Easel and
//    this Space's Easels: `aere.highlightsEasel.new`, `aere.highlightsEasel.<title>`). A notice line
//    (`aere.highlightsNotice`) says what happened. A row's right-click menu has the same (`aere.highlights.menu.*`); ↓, Return
//    and ⌫ as in the Library. All Highlights (`aere.highlightsShowAll`) opens the Library's, with those of every page.
//

import AppKit
import Foundation
import SwiftUI

extension HighlightColor {
    /// The same marker for Aere's own cards (swatches, Library dots).
    @MainActor var swatch: AereTheme.Swatch {
        switch self {
        case .yellow: AereTheme.Swatch(light: 0xF5C400, dark: 0xD9AE00)
        case .green: AereTheme.Swatch(light: 0x3FAE5A, dark: 0x4CC46A)
        case .blue: AereTheme.Swatch(light: 0x3F86E0, dark: 0x5B9CF0)
        case .pink: AereTheme.Swatch(light: 0xE0559A, dark: 0xF06AAE)
        }
    }
}

/// A round colour swatch: the marker colour in a hand-drawn ring, circled again when chosen.
final class HighlightSwatchButton: ScribbleDrawnButton {
    let color: HighlightColor
    var isChosen = false {
        didSet {
            guard isChosen != oldValue else { return }
            setAccessibilityValue(isChosen ? "chosen" : "")
            needsDisplay = true
        }
    }

    init(color: HighlightColor, identifier: String) {
        self.color = color
        super.init(frame: NSRect(x: 0, y: 0, width: 34, height: 34))
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        ScribbleLabels.identify(self, identifier, label: color.title)
        setAccessibilityValue("")
        toolTip = color.title
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 34, height: 34) }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: "highlight.swatch.\(color.rawValue)")
        let dot = bounds.insetBy(dx: 8, dy: 8)
        ctx.addEllipse(in: dot)
        ctx.setFillColor(color.swatch.cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(ScribblePen.loop(in: dot, seed: seed, extraTurn: 0.08).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.hairline)
        ctx.strokePath()
        if isChosen {
            ctx.addPath(ScribblePen.loop(in: bounds.insetBy(dx: 2.5, dy: 2.5), seed: seed &+ 7).cgPath)
            ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
            ctx.setLineWidth(AereTheme.line)
            ctx.setLineCap(.round)
            ctx.strokePath()
        }
    }
}

/// A small marker dot for rows (the Library, the page card).
final class HighlightDotView: ScribbleDrawnView {
    let color: HighlightColor

    init(color: HighlightColor) {
        self.color = color
        super.init(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        // A short marker stroke, like a highlighter's.
        let band = CGRect(x: 4, y: bounds.midY - 6, width: bounds.width - 8, height: 12)
        ctx.addPath(ScribblePen.roughRoundedRect(band, radius: 4, seed: AereTheme.seed(for: color.rawValue), wobble: 0.5,
                                                 outline: false).cgPath)
        ctx.setFillColor(color.swatch.resolved(dark: dark).withAlphaComponent(0.75).cgColor)
        ctx.fillPath()
    }
}

// MARK: - Edit Highlight

final class HighlightEditCard: OverlayCardView {
    private(set) var record: HighlightRecord
    private let quoteLabel: NSTextField
    private let sourceLabel: NSTextField
    let noteBox = ScribbleFieldBox(identifier: "aere.highlight.note", placeholder: "Add a note")
    private(set) var swatches: [HighlightSwatchButton] = []
    private(set) var removeButton: ScribbleNSButton!
    private(set) var doneButton: ScribbleNSButton!

    var onColor: ((HighlightColor) -> Void)?
    var onNote: ((String) -> Void)?
    var onRemove: (() -> Void)?
    var onDone: (() -> Void)?

    init(record: HighlightRecord) {
        self.record = record
        quoteLabel = ScribbleLabels.body("“\(record.oneLine)”", size: 13, swatch: .ink)
        sourceLabel = ScribbleLabels.body(record.pageTitle.isEmpty ? record.host : "\(record.pageTitle) · \(record.host)", size: 11)
        super.init(identifier: "aere.highlightCard", title: "Edit Highlight")
        quoteLabel.lineBreakMode = .byTruncatingTail
        quoteLabel.maximumNumberOfLines = 3
        quoteLabel.cell?.wraps = true
        ScribbleLabels.identify(quoteLabel, "aere.highlight.quote", label: record.oneLine)
        sourceLabel.lineBreakMode = .byTruncatingMiddle
        for color in HighlightColor.allCases {
            let swatch = HighlightSwatchButton(color: color, identifier: "aere.highlight.color.\(color.rawValue)")
            swatch.isChosen = color == record.color
            swatch.target = self
            swatch.action = #selector(swatchPressed(_:))
            swatches.append(swatch)
        }
        noteBox.field.stringValue = record.note
        noteBox.field.delegate = self
        removeButton = .make("Remove", identifier: "aere.highlight.remove", target: self, action: #selector(removePressed))
        removeButton.removesAtOnce = true
        doneButton = .make("Done", identifier: "aere.highlight.done", style: .primary, target: self, action: #selector(donePressed))
        ([quoteLabel, sourceLabel, noteBox, removeButton, doneButton] + swatches).forEach(addSubview)
        onSubmit = { [weak self] in self?.donePressed() }
        onCancel = { [weak self] in self?.donePressed() }
        focus(noteBox.field)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func swatchPressed(_ sender: HighlightSwatchButton) {
        record.color = sender.color
        for swatch in swatches { swatch.isChosen = swatch.color == sender.color }
        onColor?(sender.color)
    }

    @objc func controlTextDidChange(_ obj: Notification) {
        record.note = noteBox.field.stringValue
        onNote?(noteBox.field.stringValue)
    }

    @objc private func removePressed() { onRemove?() }
    @objc private func donePressed() { onDone?() }
    override func cancelOperation(_ sender: Any?) { donePressed() }

    private let width: CGFloat = 420

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let cardWidth = min(width, maxWidth)
        let inner = cardWidth - 2 * Self.padding - AereTheme.shadowOffset - 2
        quoteLabel.preferredMaxLayoutWidth = inner
        let quote = min(quoteLabel.fittingSize.height, 60)
        let h = 16 + titleLabel.fittingSize.height + 14 + quote + 4 + 16 + 12 + 34 + 12 + 36 + 16
            + doneButton.intrinsicContentSize.height + Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: cardWidth, height: h)
    }

    override func layout() {
        super.layout()
        let r = contentRect
        quoteLabel.preferredMaxLayoutWidth = r.width
        var y = r.minY
        let quote = min(quoteLabel.fittingSize.height, 60)
        quoteLabel.frame = NSRect(x: r.minX, y: y, width: r.width, height: quote)
        y += quote + 4
        sourceLabel.frame = NSRect(x: r.minX, y: y, width: r.width, height: 16)
        y += 16 + 12
        var x = r.minX - 4
        for swatch in swatches {
            swatch.frame = NSRect(x: x, y: y, width: 34, height: 34)
            x += 40
        }
        y += 34 + 12
        noteBox.frame = NSRect(x: r.minX, y: y, width: r.width, height: 36)
        y += 36 + 16
        let done = doneButton.intrinsicContentSize
        doneButton.frame = NSRect(x: r.maxX - done.width, y: y, width: done.width, height: done.height)
        let remove = removeButton.intrinsicContentSize
        removeButton.frame = NSRect(x: r.minX, y: y, width: remove.width, height: remove.height)
    }
}

// MARK: - This page's highlights

/// What the page card asks of its window.
struct HighlightsCardActions {
    var jump: (HighlightRecord) -> Void = { _ in }
    /// The Library's Highlights.
    var showAll: () -> Void = {}
    var edit: (HighlightRecord) -> Void = { _ in }
    var remove: (HighlightRecord) -> Void = { _ in }
    var sendToNote: ([HighlightRecord]) -> Void = { _ in }
    var addToEasel: ([HighlightRecord], BrowserWindowController.EaselClipTarget) -> Void = { _, _ in }
    /// New Easel and this Space's Easels (title, id), most recently used first.
    var easels: () -> [(title: String, id: UUID)] = { [] }
}

final class HighlightsCard: OverlayCardView {
    let list = LibraryListView(identifier: "aere.highlightsList")
    private let subtitle: NSTextField
    private let emptyLabel = ScribbleLabels.body("No highlights yet. Select text, then right-click.", size: 12.5)
    private let noticeLabel = ScribbleLabels.body("", size: 11.5, swatch: .inkSecondary, weight: .medium)
    private(set) var sendAllButton: ScribbleNSButton!
    private(set) var showAllButton: ScribbleNSButton!
    let easelPicker = ScribbleMenuButton(identifier: "aere.highlightsAddAllToEasel", title: "Add All to Sketchbook ▾")
    var actions = HighlightsCardActions()
    /// Called once when the card leaves the window.
    var onDismissed: (() -> Void)?
    /// Notes and Easels are refused in private windows.
    let isPrivate: Bool

    private enum Row { case item(HighlightRecord, HighlightPlacement), missingHeader }
    private var rows: [Row] = []
    private(set) var records: [HighlightRecord] = []
    private(set) var placements: [UUID: HighlightPlacement] = [:]
    private(set) var noticeText = ""

    static let width: CGFloat = 600
    static let height: CGFloat = 520

    init(pageTitle: String, isPrivate: Bool) {
        self.isPrivate = isPrivate
        subtitle = ScribbleLabels.body(pageTitle, size: 12)
        super.init(identifier: "aere.highlightsCard", title: "Highlights")
        subtitle.lineBreakMode = .byTruncatingMiddle
        ScribbleLabels.identify(subtitle, "aere.highlightsPageTitle", label: pageTitle)
        ScribbleLabels.identify(emptyLabel, "aere.highlightsEmpty")
        emptyLabel.setAccessibilityElement(true)
        emptyLabel.lineBreakMode = .byWordWrapping
        emptyLabel.maximumNumberOfLines = 2
        ScribbleLabels.identify(noticeLabel, "aere.highlightsNotice")
        noticeLabel.setAccessibilityElement(true)
        sendAllButton = .make("Send All to Note", identifier: "aere.highlightsSendAllToNote", target: self, action: #selector(sendAllPressed))
        showAllButton = .make("All Highlights", identifier: "aere.highlightsShowAll", target: self, action: #selector(showAllPressed))
        showAllButton.isHidden = isPrivate
        easelPicker.menuProvider = { [weak self] in self?.easelMenu() ?? NSMenu() }
        list.makeCell = { [weak self] in self?.makeRow($0) ?? NSView() }
        list.entryID = { [weak self] in self?.item(at: $0)?.record.id.uuidString }
        list.keysForEntry = { [weak self] index in
            guard let self, let item = self.item(at: index) else { return ItemRowKeys() }
            return ItemRowKeys(open: { [weak self] in self?.open(item.record, placement: item.placement) },
                               delete: { [weak self] in self?.actions.remove(item.record) })
        }
        list.keyboard.onEscape = { [weak self] in self?.onCancel?() }
        list.keyboard.onLeave = { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self)
        }
        focus(self)
        sendAllButton.isEnabled = !isPrivate
        easelPicker.button.isEnabled = !isPrivate
        [subtitle, list, emptyLabel, noticeLabel, showAllButton, sendAllButton, easelPicker].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The page's highlights and where each one is on the page now.
    func setContent(_ records: [HighlightRecord], placements: [UUID: HighlightPlacement]) {
        self.records = records
        self.placements = placements
        let shown = records.filter { placements[$0.id] != .missing }
        let missing = records.filter { placements[$0.id] == .missing }
        rows = shown.map { .item($0, placements[$0.id] ?? .pending) }
        if !missing.isEmpty { rows += [.missingHeader] + missing.map { .item($0, .missing) } }
        emptyLabel.isHidden = !records.isEmpty
        list.isHidden = records.isEmpty && !list.keyboard.isFocused
        sendAllButton.isEnabled = !isPrivate && !records.isEmpty
        easelPicker.button.isEnabled = !isPrivate && !records.isEmpty
        list.reload(count: rows.count, style: .rows(heights: Array(repeating: LibraryRowView.height, count: rows.count)), resetScroll: false)
        needsLayout = true
    }

    override func overlayDidDismiss() {
        onDismissed?()
        onDismissed = nil
    }

    func setNotice(_ text: String) {
        noticeText = text
        noticeLabel.stringValue = text
        noticeLabel.setAccessibilityValue(text)
        noticeLabel.toolTip = text
    }

    private func item(at index: Int) -> (record: HighlightRecord, placement: HighlightPlacement)? {
        guard rows.indices.contains(index), case .item(let record, let placement) = rows[index] else { return nil }
        return (record, placement)
    }

    private func open(_ record: HighlightRecord, placement: HighlightPlacement) {
        guard placement != .missing else { return setNotice("That text isn't on this page any more.") }
        actions.jump(record)
    }

    private func menu(for record: HighlightRecord, placement: HighlightPlacement) -> NSMenu? {
        var own: [ItemMenu.Entry] = [.action(.init("Edit Highlight…", "aere.highlights.menu.edit") { [weak self] in self?.actions.edit(record) })]
        if !isPrivate {
            own.append(.action(.init("Send to Note", "aere.highlights.menu.sendToNote") { [weak self] in self?.actions.sendToNote([record]) }))
            own.append(.action(.init("Add to Sketchbook", "aere.highlights.menu.addToEasel") { [weak self] in
                self?.actions.addToEasel([record], .lastUsed)
            }))
        }
        return ItemMenu(open: [.init("Show on the Page", "aere.highlights.menu.open", isEnabled: placement != .missing) { [weak self] in
                            self?.open(record, placement: placement)
                        }],
                        own: own,
                        delete: [.init("Remove Highlight", "aere.highlights.menu.remove") { [weak self] in self?.actions.remove(record) }]).build()
    }

    /// There is no search field, so the card itself has the keyboard until ↓ takes it to the list.
    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 125, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty, list.keyboard.focus() { return }
        super.keyDown(with: event)
    }

    @objc private func showAllPressed() { actions.showAll() }

    private func makeRow(_ index: Int) -> NSView {
        guard rows.indices.contains(index) else { return NSView() }
        switch rows[index] {
        case .missingHeader:
            let label = ScribbleLabels.body("Not found on this page", size: 12, swatch: .ink, weight: .semibold)
            ScribbleLabels.identify(label, "aere.highlightsMissingHeader")
            label.setAccessibilityElement(true)
            let holder = FlippedView()
            holder.addSubview(label)
            label.frame = NSRect(x: 10, y: LibraryRowView.height - 24, width: 400, height: 18)
            return holder
        case .item(let record, let placement):
            return itemRow(record, placement: placement)
        }
    }

    private func itemRow(_ record: HighlightRecord, placement: HighlightPlacement) -> NSView {
        let id = record.id.uuidString
        var detail = record.note.isEmpty ? "" : record.note.split(whereSeparator: \.isNewline).joined(separator: " ")
        if placement == .missing { detail = detail.isEmpty ? "Not found on this page" : "Not found on this page · \(detail)" }
        var buttons: [LibraryRowView.ButtonSpec] = []
        if !isPrivate {
            buttons.append(.init(glyph: .note, identifier: "aere.highlightSendToNote.\(id)", label: "Send to Note") { [weak self] in
                self?.actions.sendToNote([record])
            })
            buttons.append(.init(glyph: .easel, identifier: "aere.highlightAddToEasel.\(id)", label: "Add to Sketchbook") { [weak self] in
                self?.actions.addToEasel([record], .lastUsed)
            })
        }
        buttons.append(.init(glyph: .pen, identifier: "aere.highlightEdit.\(id)", label: "Edit Highlight") { [weak self] in
            self?.actions.edit(record)
        })
        buttons.append(.init(glyph: .close, identifier: "aere.highlightRemove.\(id)", label: "Remove Highlight",
                             removesAtOnce: true) { [weak self] in
            self?.actions.remove(record)
        })
        let row = LibraryRowView(identifier: "aere.highlightRow.\(id)", title: "“\(record.oneLine)”", detail: detail,
                                 leading: HighlightDotView(color: record.color), buttons: buttons,
                                 primaryLabel: placement == .missing ? "Not found on this page" : "Show on the Page")
        row.setAccessibilityValue(placement.rawValue)
        row.onPrimary = { [weak self] in self?.open(record, placement: placement) }
        row.contextMenu = { [weak self] in self?.menu(for: record, placement: placement) }
        return row
    }

    @objc private func sendAllPressed() { actions.sendToNote(records) }

    private func easelMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(ClosureMenuItem(title: "New Sketchbook", identifier: "aere.highlightsEasel.new") { [weak self] in
            guard let self else { return }
            self.actions.addToEasel(self.records, .newEasel)
        })
        let easels = actions.easels()
        if !easels.isEmpty { menu.addItem(.separator()) }
        for easel in easels.prefix(12) {
            menu.addItem(ClosureMenuItem(title: easel.title, identifier: "aere.highlightsEasel.\(easel.title)") { [weak self] in
                guard let self else { return }
                self.actions.addToEasel(self.records, .easel(easel.id))
            })
        }
        return menu
    }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        NSSize(width: min(Self.width, maxWidth), height: Self.height)
    }

    override func layout() {
        super.layout()
        let r = contentRect
        subtitle.frame = NSRect(x: r.minX, y: r.minY - 6, width: r.width, height: 16)
        let buttonHeight = sendAllButton.intrinsicContentSize.height
        let noticeHeight: CGFloat = 18
        let footerY = r.maxY - noticeHeight - 8 - buttonHeight
        let top = r.minY + 18
        list.frame = NSRect(x: r.minX - 6, y: top, width: r.width + 12, height: max(0, footerY - 10 - top))
        emptyLabel.frame = NSRect(x: r.minX, y: top + 6, width: r.width, height: 36)
        let send = sendAllButton.intrinsicContentSize
        sendAllButton.frame = NSRect(x: r.minX, y: footerY, width: send.width, height: send.height)
        let picker = easelPicker.intrinsicContentSize
        easelPicker.frame = NSRect(x: r.minX + send.width + 10, y: footerY, width: picker.width, height: picker.height)
        let all = showAllButton.intrinsicContentSize
        showAllButton.frame = NSRect(x: r.maxX - all.width, y: footerY, width: all.width, height: all.height)
        noticeLabel.frame = NSRect(x: r.minX, y: r.maxY - noticeHeight, width: r.width, height: noticeHeight)
    }
}

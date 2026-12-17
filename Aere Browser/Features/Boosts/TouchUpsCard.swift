//
//  TouchUpsCard.swift
//  Aere Browser
//
//  (Managing things) Every Touch-up of the profile, by site (`aere.touchUps`): on/off, Edit…, Delete with Undo, the same on
//  right-click, and the keys on the marked row (⌫ deletes, Return edits, Space turns it on or off, the arrows move). Opened by
//  Manage Touch-ups in the Command Bar and the Tools menu, and by All Touch-ups… on a site's own card.
//

import AppKit
import Foundation

final class TouchUpsCard: OverlayCardView {
    private let emptyLabel = ScribbleLabels.body("No Touch-ups yet. Open a site and choose Touch Up This Site from the Command Bar or the page’s right-click menu.",
                                                 size: 12)
    private let scrollView = NSScrollView()
    private let listView = FlippedView()
    private(set) var rows: [TouchUpRowView] = []
    private var doneButton: ScribbleNSButton!

    var onOpenSite: ((BoostRecord) -> Void)?
    var onEdit: ((BoostRecord) -> Void)?
    var onToggle: ((BoostRecord, Bool) -> Void)?
    var onDelete: ((BoostRecord) -> Void)?

    init() {
        super.init(identifier: "aere.touchUps", title: "Touch-ups")
        ScribbleLabels.identify(emptyLabel, "aere.touchUps.empty")
        emptyLabel.lineBreakMode = .byWordWrapping
        emptyLabel.maximumNumberOfLines = 3
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.documentView = listView
        doneButton = .make("Done", identifier: "aere.touchUps.done", style: .primary, target: self, action: #selector(doneClicked))
        [emptyLabel, scrollView, doneButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Shows `records` by site. The mark stays on its row, or goes to the one that took its place; `focusing` puts it on a row.
    func reload(_ records: [BoostRecord], focusing id: UUID? = nil) {
        let focused = rows.firstIndex { window?.firstResponder === $0 }
        let focusedID = id ?? focused.map { rows[$0].record.id }
        rows.forEach { $0.removeFromSuperview() }
        rows = records.sorted { TouchUpRowView.name(of: $0.origin).localizedStandardCompare(TouchUpRowView.name(of: $1.origin)) == .orderedAscending }.map { record in
            let row = TouchUpRowView(record: record)
            row.onOpenSite = { [weak self] in self?.onOpenSite?(record) }
            row.onEdit = { [weak self] in self?.onEdit?(record) }
            row.onToggle = { [weak self] on in self?.onToggle?(record, on) }
            row.onDelete = { [weak self] in self?.onDelete?(record) }
            row.onMove = { [weak self, weak row] step in
                guard let self, let row, let index = self.rows.firstIndex(of: row), self.rows.indices.contains(index + step) else { return }
                self.window?.makeFirstResponder(self.rows[index + step])
            }
            row.onEscape = { [weak self] in self?.onCancel?() }
            listView.addSubview(row)
            return row
        }
        emptyLabel.isHidden = !rows.isEmpty
        scrollView.isHidden = rows.isEmpty
        needsLayout = true
        superview?.needsLayout = true
        if let next = rows.first(where: { $0.record.id == focusedID }) ?? rows[safe: min(focused ?? 0, rows.count - 1)] { focus(next) }
    }

    @objc private func doneClicked() { onCancel?() }

    private let width: CGFloat = 520
    private var listHeight: CGFloat { rows.isEmpty ? 48 : CGFloat(min(rows.count, 7)) * TouchUpRowView.height }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let h = 16 + titleLabel.fittingSize.height + 14 + listHeight + 12 + 36 + Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: min(width, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        let r = contentRect
        emptyLabel.frame = NSRect(x: r.minX, y: r.minY, width: r.width, height: 48)
        scrollView.frame = NSRect(x: r.minX, y: r.minY, width: r.width, height: listHeight)
        listView.frame = NSRect(x: 0, y: 0, width: r.width, height: CGFloat(rows.count) * TouchUpRowView.height)
        for (index, row) in rows.enumerated() {
            row.frame = NSRect(x: 0, y: CGFloat(index) * TouchUpRowView.height, width: r.width, height: TouchUpRowView.height)
        }
        let done = doneButton.intrinsicContentSize
        doneButton.frame = NSRect(x: r.maxX - done.width, y: r.minY + listHeight + 12, width: done.width, height: done.height)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// One site's Touch-up. A click puts the keyboard on it.
final class TouchUpRowView: FlippedView {
    static let height: CGFloat = 44

    let record: BoostRecord
    private let toggle: ScribbleToggle
    private let siteLabel: NSTextField
    private var editButton: ScribbleNSButton!
    private var deleteButton: ScribbleNSButton!
    private let mark = ItemFocusMark(identifier: "aere.touchUps.focusMark")
    var onOpenSite: (() -> Void)?
    var onEdit: (() -> Void)?
    var onToggle: ((Bool) -> Void)?
    var onDelete: (() -> Void)?
    var onMove: ((Int) -> Void)?
    var onEscape: (() -> Void)?

    /// "github.com", "http://localhost:3000"
    static func name(of origin: String) -> String { origin.hasPrefix("https://") ? String(origin.dropFirst(8)) : origin }

    init(record: BoostRecord) {
        self.record = record
        let name = Self.name(of: record.origin), id = record.id.uuidString
        siteLabel = ScribbleLabels.body(name, size: 13, swatch: .ink, weight: .medium)
        toggle = ScribbleToggle(identifier: "aere.touchUps.toggle.\(id)", label: "Touch-up for \(name)", isOn: record.isEnabled)
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.touchUps.row.\(id)", label: name)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        siteLabel.lineBreakMode = .byTruncatingMiddle
        toggle.target = self
        toggle.action = #selector(toggled)
        editButton = .make("Edit…", identifier: "aere.touchUps.edit.\(id)", target: self, action: #selector(editClicked))
        deleteButton = .make("Delete", identifier: "aere.touchUps.delete.\(id)", target: self, action: #selector(deleteClicked))
        deleteButton.removesAtOnce = true
        [toggle, siteLabel, editButton, deleteButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func toggled() { onToggle?(toggle.isOn) }
    @objc private func editClicked() { onEdit?() }
    @objc private func deleteClicked() { onDelete?() }

    private var itemMenu: ItemMenu {
        ItemMenu(
            open: [.init("Open Site", "aere.menu.openTouchUpSite") { [weak self] in self?.onOpenSite?() }],
            own: [.action(.init("Edit…", "aere.menu.editTouchUp") { [weak self] in self?.onEdit?() }),
                  .action(.init("Touch-up On", "aere.menu.toggleTouchUp", isOn: record.isEnabled) { [weak self] in
                      guard let self else { return }
                      self.onToggle?(!self.record.isEnabled)
                  })],
            delete: [.init("Delete Touch-up", "aere.menu.deleteTouchUp") { [weak self] in self?.onDelete?() }]
        )
    }

    override func menu(for event: NSEvent) -> NSMenu? { itemMenu.build() }

    // MARK: Keys

    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if event.clickCount == 2 { onEdit?() }
    }

    override func becomeFirstResponder() -> Bool {
        mark.mark(self)
        scrollToVisible(bounds)
        return true
    }

    override func resignFirstResponder() -> Bool {
        mark.removeFromSuperview()
        return true
    }

    override func keyDown(with event: NSEvent) {
        // No name of its own to change: Return opens its editor.
        if ItemRowKeys(open: onEdit, delete: onDelete).handle(event) { return }
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 125: onMove?(1)
        case 126: onMove?(-1)
        case 49: if !event.isARepeat { onToggle?(!record.isEnabled) }
        case 53: onEscape?()
        default: super.keyDown(with: event)
        }
    }

    override func layout() {
        super.layout()
        toggle.frame = NSRect(x: 8, y: (bounds.height - 24) / 2, width: 24, height: 24)
        var x = bounds.width - 10
        for button in [deleteButton!, editButton!] {
            let size = button.intrinsicContentSize
            x -= size.width
            button.frame = NSRect(x: x, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
            x -= 6
        }
        let height = siteLabel.fittingSize.height
        siteLabel.frame = NSRect(x: 40, y: (bounds.height - height) / 2, width: max(0, x - 44), height: height)
    }
}

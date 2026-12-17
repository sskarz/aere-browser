//
//  BackupCards.swift
//  Aere Browser
//
//  (Gap round 2026-12-10, local backups) The two in-window cards: the restore list (`aere.backupRestoreCard`, rows
//  `aere.backupRow.<n>`, `aere.backupReveal.<n>`, `aere.backupDelete.<n>`, `aere.backupRestoreConfirm`, `aere.backupRestoreStatus`) and the one-button notice
//  (`aere.backupNoticeCard`, `aere.backupNoticeMessage`, `aere.backupNoticeOK`) used for "restore scheduled",
//  "backup restored" and "backup refused".
//

import AppKit
import Foundation

final class BackupNoticeCard: OverlayCardView {
    let messageLabel: NSTextField
    private(set) var okButton: ScribbleNSButton!
    var onDone: (() -> Void)?

    init(title: String, message: String) {
        messageLabel = ScribbleLabels.body(message, size: 13, swatch: .ink)
        super.init(identifier: "aere.backupNoticeCard", title: title)
        messageLabel.lineBreakMode = .byWordWrapping
        messageLabel.maximumNumberOfLines = 0
        ScribbleLabels.identify(messageLabel, "aere.backupNoticeMessage", label: message)
        okButton = .make("OK", identifier: "aere.backupNoticeOK", style: .primary, target: self, action: #selector(okClicked))
        [messageLabel, okButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func okClicked() { onDone?() }
    override func cancelOperation(_ sender: Any?) { onDone?() }

    private let width: CGFloat = 420

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let cardWidth = min(width, maxWidth)
        messageLabel.preferredMaxLayoutWidth = cardWidth - 2 * Self.padding - AereTheme.shadowOffset - 2
        let h = 16 + titleLabel.fittingSize.height + 14 + messageLabel.fittingSize.height + 16
            + okButton.intrinsicContentSize.height + Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: cardWidth, height: h)
    }

    override func layout() {
        super.layout()
        let rect = contentRect
        messageLabel.preferredMaxLayoutWidth = rect.width
        let height = messageLabel.fittingSize.height
        messageLabel.frame = NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: height)
        let ok = okButton.intrinsicContentSize
        okButton.frame = NSRect(x: rect.maxX - ok.width, y: rect.minY + height + 16, width: ok.width, height: ok.height)
    }
}

/// One backup: its date, size and what is inside (press to pick it for Restore), Show in Finder, Delete.
final class BackupRowView: KeyedItemView {
    let listing: BackupListing
    let pickButton: ScribbleNSButton
    private let finderButton: ScribbleIconButton
    private let deleteButton: ScribbleIconButton
    var onPick: (() -> Void)?
    var onShowInFinder: (() -> Void)?

    static let height: CGFloat = 38

    init(index: Int, listing: BackupListing) {
        self.listing = listing
        let title = BackupRestoreCard.rowTitle(listing)
        pickButton = .make(title, identifier: "aere.backupRow.\(index)", target: nil, action: nil)
        pickButton.setAccessibilityLabel(title)
        pickButton.setAccessibilityValue(listing.isDamaged ? "damaged" : "")
        pickButton.isEnabled = !listing.isDamaged
        finderButton = ScribbleIconButton(glyph: .folder, identifier: "aere.backupReveal.\(index)", label: "Show in Finder")
        deleteButton = ScribbleIconButton(glyph: .close, identifier: "aere.backupDelete.\(index)", label: "Move Backup to Trash")
        super.init(itemID: listing.name)
        ScribbleLabels.identify(self, "aere.backupItem.\(index)", label: title)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        deleteButton.removesAtOnce = true
        for (button, action) in [(pickButton, #selector(pickClicked)), (finderButton, #selector(finderClicked)),
                                 (deleteButton, #selector(deleteClicked))] as [(NSButton, Selector)] {
            button.target = self
            button.action = action
            addSubview(button)
        }
        onOpen = { [weak self] in self?.onPick?() }
        itemMenu = { [weak self] in
            ItemMenu(own: [.action(.init("Pick for Restore", "aere.menu.backup.pick", isEnabled: !listing.isDamaged) { self?.onPick?() }),
                           .action(.init("Show in Finder", "aere.menu.backup.reveal") { self?.onShowInFinder?() })],
                     delete: [.init("Move to Trash", "aere.menu.backup.delete") { self?.onDelete?() }])
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func pickClicked() { onPick?() }
    @objc private func finderClicked() { onShowInFinder?() }
    @objc private func deleteClicked() { onDelete?() }

    override func layout() {
        super.layout()
        deleteButton.frame = NSRect(x: bounds.width - 32, y: 5, width: 28, height: 28)
        finderButton.frame = NSRect(x: deleteButton.frame.minX - 30, y: 5, width: 28, height: 28)
        pickButton.frame = NSRect(x: 4, y: 4, width: finderButton.frame.minX - 10, height: Self.height - 8)
    }
}

/// The list of backups, newest first, one of them picked, then Restore. Restoring never happens in
/// this session: it is checked now and swapped in at the next launch, with the current data kept in `Replaced-*`.
/// (Managing things) Each can be shown in Finder and moved to the Trash (with Undo), by button, right-click and keys.
final class BackupRestoreCard: OverlayCardView {
    private static let visibleRows = 8

    private(set) var listings: [BackupListing] = []
    private let intro = ScribbleLabels.body("Pick a backup to restore. Aere checks it now and swaps it in the next time it starts; your current data is moved aside, never deleted.",
                                            size: 12)
    private let emptyLabel = ScribbleLabels.body("No backups yet. Use Back Up Now in Settings.", size: 12)
    private let statusLabel = ScribbleLabels.body("", size: 12, swatch: .ink)
    private let scrollView = NSScrollView()
    private let list = FlippedView()
    private(set) var rows: [BackupRowView] = []
    private let keyed = KeyedItemList(markIdentifier: "aere.backups.focusMark")
    private(set) var restoreButton: ScribbleNSButton!
    private var selectedName: String?
    /// (#1214) Presses before this moment are ignored, like every card that does something that can't be undone.
    private var ignoresPressesUntil: Date
    private var isBusy = false
    var onRestore: ((BackupListing) -> Void)?
    var onShowInFinder: ((BackupListing) -> Void)?
    var onDelete: ((BackupListing) -> Void)?

    static func rowTitle(_ listing: BackupListing) -> String {
        let date = listing.created.formatted(date: .abbreviated, time: .shortened)
        let size = ByteCountFormatter.string(fromByteCount: listing.bytes, countStyle: .file)
        if listing.isDamaged { return "\(date) · damaged (\(size))" }
        let counts = listing.manifest?.counts
        func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }
        let detail = counts.map { "\(plural($0.spaces, "Space")), \(plural($0.notes, "note"))" } ?? ""
        return "\(date) · \(size)" + (detail.isEmpty ? "" : " · \(detail)")
    }

    init(listings: [BackupListing], guardsFor seconds: TimeInterval = 0.5) {
        ignoresPressesUntil = Date().addingTimeInterval(seconds)
        super.init(identifier: "aere.backupRestoreCard", title: "Backups")
        for label in [intro, statusLabel, emptyLabel] {
            label.lineBreakMode = .byWordWrapping
            label.maximumNumberOfLines = 0
        }
        ScribbleLabels.identify(statusLabel, "aere.backupRestoreStatus")
        ScribbleLabels.identify(emptyLabel, "aere.backupEmptyLabel")
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.documentView = list
        ScribbleLabels.identify(scrollView, "aere.backupList", label: "Backups")
        restoreButton = .make("Restore", identifier: "aere.backupRestoreConfirm", style: .primary, target: self,
                              action: #selector(restorePressed))
        [intro, statusLabel, emptyLabel, scrollView, restoreButton].forEach(addSubview)
        restoreButton.keyEquivalent = ""
        keyed.onEscape = { [weak self] in self?.onCancel?() }
        reload(listings)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Lists them anew (one was deleted or came back). The picked one stays picked.
    func reload(_ listings: [BackupListing]) {
        self.listings = listings
        keyed.update {
            rows.forEach { $0.removeFromSuperview() }
            rows = listings.enumerated().map { index, listing in
                let row = BackupRowView(index: index, listing: listing)
                row.onPick = { [weak self] in self?.pick(listing) }
                row.onShowInFinder = { [weak self] in self?.onShowInFinder?(listing) }
                row.onDelete = { [weak self] in
                    guard let self, !self.isBusy else { return }
                    self.onDelete?(listing)
                }
                list.addSubview(row)
                return row
            }
            return rows
        }
        if !listings.contains(where: { $0.name == selectedName }) { selectedName = nil }
        showPicked()
        emptyLabel.isHidden = !listings.isEmpty
        scrollView.isHidden = listings.isEmpty
        restoreButton.isHidden = listings.isEmpty
        resize()
    }

    func setStatus(_ text: String) {
        statusLabel.stringValue = text
        statusLabel.setAccessibilityLabel(text)
        resize()
    }

    /// The card's height depends on its rows and its status text.
    private func resize() {
        needsLayout = true
        (superview as? OverlayView)?.needsLayout = true
    }

    func setBusy(_ busy: Bool) { isBusy = busy }

    private func pick(_ listing: BackupListing) {
        guard !isBusy, !listing.isDamaged else { return }
        selectedName = listing.name
        showPicked()
        setStatus("")
    }

    private func showPicked() {
        for row in rows {
            let isPicked = row.listing.name == selectedName
            row.pickButton.isCircled = isPicked
            row.pickButton.setAccessibilityValue(isPicked ? "selected" : (row.listing.isDamaged ? "damaged" : ""))
        }
    }

    @objc private func restorePressed() {
        guard Date() >= ignoresPressesUntil, !isBusy else { return }
        guard let listing = listings.first(where: { $0.name == selectedName }) else { return setStatus("Pick a backup first.") }
        onRestore?(listing)
    }

    private let width: CGFloat = 480
    private var listHeight: CGFloat { listings.isEmpty ? 24 : CGFloat(min(listings.count, Self.visibleRows)) * BackupRowView.height }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let cardWidth = min(width, maxWidth)
        let inner = cardWidth - 2 * Self.padding - AereTheme.shadowOffset - 2
        intro.preferredMaxLayoutWidth = inner
        statusLabel.preferredMaxLayoutWidth = inner
        var h = 16 + titleLabel.fittingSize.height + 14 + intro.fittingSize.height + 12
        h += listHeight + 8
        h += (statusLabel.stringValue.isEmpty ? 0 : statusLabel.fittingSize.height + 8)
        h += restoreButton.intrinsicContentSize.height + Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: cardWidth, height: h)
    }

    override func layout() {
        super.layout()
        let rect = contentRect
        intro.preferredMaxLayoutWidth = rect.width
        statusLabel.preferredMaxLayoutWidth = rect.width
        var y = rect.minY
        let introHeight = intro.fittingSize.height
        intro.frame = NSRect(x: rect.minX, y: y, width: rect.width, height: introHeight)
        y += introHeight + 12
        emptyLabel.frame = NSRect(x: rect.minX, y: y, width: rect.width, height: 18)
        scrollView.frame = NSRect(x: rect.minX - 4, y: y, width: rect.width + 8, height: listHeight)
        list.frame = NSRect(x: 0, y: 0, width: scrollView.contentSize.width, height: CGFloat(rows.count) * BackupRowView.height)
        for (index, row) in rows.enumerated() {
            row.frame = NSRect(x: 0, y: CGFloat(index) * BackupRowView.height, width: list.frame.width, height: BackupRowView.height)
        }
        y += listHeight + 8
        if !statusLabel.stringValue.isEmpty {
            let h = statusLabel.fittingSize.height
            statusLabel.frame = NSRect(x: rect.minX, y: y, width: rect.width, height: h)
            y += h + 8
        } else {
            statusLabel.frame = .zero
        }
        let button = restoreButton.intrinsicContentSize
        restoreButton.frame = NSRect(x: rect.maxX - button.width, y: y, width: button.width, height: button.height)
    }
}

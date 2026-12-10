//
//  BackupCards.swift
//  Aere Browser
//
//  (Gap round 2026-12-10, local backups) The two in-window cards: the restore list (`aere.backupRestoreCard`, rows
//  `aere.backupRow.<n>`, `aere.backupRestoreConfirm`, `aere.backupRestoreStatus`) and the one-button notice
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

/// The list of backups, newest first (at most 8), one pressed row chosen, then Restore. Restoring never happens in
/// this session: it is checked now and swapped in at the next launch, with the current data kept in `Replaced-*`.
final class BackupRestoreCard: OverlayCardView {
    static let maxRows = 8

    let listings: [BackupListing]
    private let intro = ScribbleLabels.body("Pick a backup. Aere checks it now and swaps it in the next time it starts; your current data is moved aside, never deleted.",
                                            size: 12)
    private let emptyLabel = ScribbleLabels.body("No backups yet. Use Back Up Now in Settings.", size: 12)
    private let statusLabel = ScribbleLabels.body("", size: 12, swatch: .ink)
    private var rows: [ScribbleNSButton] = []
    private(set) var restoreButton: ScribbleNSButton!
    private(set) var selectedIndex: Int?
    /// (#1214) Presses before this moment are ignored, like every card that does something that can't be undone.
    private var ignoresPressesUntil: Date
    private var isBusy = false
    var onRestore: ((BackupListing) -> Void)?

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
        self.listings = Array(listings.prefix(Self.maxRows))
        ignoresPressesUntil = Date().addingTimeInterval(seconds)
        super.init(identifier: "aere.backupRestoreCard", title: "Restore a Backup")
        for label in [intro, statusLabel, emptyLabel] {
            label.lineBreakMode = .byWordWrapping
            label.maximumNumberOfLines = 0
        }
        ScribbleLabels.identify(statusLabel, "aere.backupRestoreStatus")
        ScribbleLabels.identify(emptyLabel, "aere.backupEmptyLabel")
        emptyLabel.isHidden = !self.listings.isEmpty
        rows = self.listings.enumerated().map { index, listing in
            let title = Self.rowTitle(listing)
            let row = ScribbleNSButton.make(title, identifier: "aere.backupRow.\(index)", target: self, action: #selector(rowPressed(_:)))
            row.tag = index
            row.setAccessibilityLabel(title)
            row.setAccessibilityValue(listing.isDamaged ? "damaged" : "")
            row.isEnabled = !listing.isDamaged
            return row
        }
        restoreButton = .make("Restore", identifier: "aere.backupRestoreConfirm", style: .primary, target: self,
                              action: #selector(restorePressed))
        let fixed: [NSView] = [intro, statusLabel, emptyLabel, restoreButton]
        (fixed + rows).forEach(addSubview)
        restoreButton.isHidden = self.listings.isEmpty
        restoreButton.keyEquivalent = ""
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func setStatus(_ text: String) {
        statusLabel.stringValue = text
        statusLabel.setAccessibilityLabel(text)
        needsLayout = true
        // The card's height depends on the status text.
        if let overlay = superview as? OverlayView { overlay.needsLayout = true }
    }

    func setBusy(_ busy: Bool) { isBusy = busy }

    @objc private func rowPressed(_ sender: NSButton) {
        guard !isBusy, listings.indices.contains(sender.tag), !listings[sender.tag].isDamaged else { return }
        selectedIndex = sender.tag
        for (index, row) in rows.enumerated() {
            row.isCircled = index == sender.tag
            row.setAccessibilityValue(index == sender.tag ? "selected" : (listings[index].isDamaged ? "damaged" : ""))
        }
        setStatus("")
    }

    @objc private func restorePressed() {
        guard Date() >= ignoresPressesUntil, !isBusy else { return }
        guard let selectedIndex else { return setStatus("Pick a backup first.") }
        onRestore?(listings[selectedIndex])
    }

    private let width: CGFloat = 440
    private let rowHeight: CGFloat = 34

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let cardWidth = min(width, maxWidth)
        let inner = cardWidth - 2 * Self.padding - AereTheme.shadowOffset - 2
        intro.preferredMaxLayoutWidth = inner
        statusLabel.preferredMaxLayoutWidth = inner
        var h = 16 + titleLabel.fittingSize.height + 14 + intro.fittingSize.height + 12
        h += listings.isEmpty ? 24 : CGFloat(listings.count) * rowHeight + 8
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
        if listings.isEmpty {
            emptyLabel.frame = NSRect(x: rect.minX, y: y, width: rect.width, height: 18)
            y += 24
        }
        for row in rows {
            row.frame = NSRect(x: rect.minX, y: y, width: rect.width, height: rowHeight - 4)
            y += rowHeight
        }
        y += 8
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

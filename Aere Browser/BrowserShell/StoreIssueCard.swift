//
//  StoreIssueCard.swift
//  Aere Browser
//
//  (M7) Tells the user what happened when the database couldn't be opened normally at launch: a damaged
//  file was moved aside and a fresh one started, a newer Aere's file was left alone, or nothing can be saved.
//  An in-window overlay card (`aere.storeIssueCard`) with one OK button, shown once in the first window.
//

import AppKit
import Foundation

final class StoreIssueCard: OverlayCardView {
    let messageLabel: NSTextField
    private(set) var okButton: ScribbleNSButton!
    var onDone: (() -> Void)?

    init(issue: AereStore.OpenIssue) {
        messageLabel = ScribbleLabels.body(issue.message, size: 13, swatch: .ink)
        super.init(identifier: "aere.storeIssueCard", title: issue.title)
        messageLabel.lineBreakMode = .byWordWrapping
        messageLabel.maximumNumberOfLines = 0
        messageLabel.identifier = NSUserInterfaceItemIdentifier("aere.storeIssueMessage")
        messageLabel.setAccessibilityIdentifier("aere.storeIssueMessage")
        okButton = .make("OK", identifier: "aere.storeIssueOKButton", style: .primary, target: self,
                         action: #selector(okClicked))
        [messageLabel, okButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func okClicked() { onDone?() }

    private let width: CGFloat = 400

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

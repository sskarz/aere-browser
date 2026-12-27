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

/// A card with a title, a message and one OK button.
class OneButtonCard: OverlayCardView {
    let messageLabel: NSTextField
    private(set) var okButton: ScribbleNSButton!
    var onDone: (() -> Void)?
    private let width: CGFloat

    init(identifier: String, title: String, message: String, messageID: String, okID: String, width: CGFloat) {
        messageLabel = ScribbleLabels.body(message, size: 13, swatch: .ink)
        self.width = width
        super.init(identifier: identifier, title: title)
        messageLabel.lineBreakMode = .byWordWrapping
        messageLabel.maximumNumberOfLines = 0
        ScribbleLabels.identify(messageLabel, messageID)
        okButton = .make("OK", identifier: okID, style: .primary, target: self, action: #selector(okClicked))
        [messageLabel, okButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func okClicked() { onDone?() }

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

final class StoreIssueCard: OneButtonCard {
    init(issue: AereStore.OpenIssue) {
        super.init(identifier: "aere.storeIssueCard", title: issue.title, message: issue.message,
                   messageID: "aere.storeIssueMessage", okID: "aere.storeIssueOKButton", width: 400)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

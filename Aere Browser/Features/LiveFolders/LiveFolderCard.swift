//
//  LiveFolderCard.swift
//  Aere Browser
//
//  (M14 Live Folders) The in-window card that makes a Live Folder from a feed address (`aere.liveFolderCard`).
//

import AppKit

final class LiveFolderCard: OverlayCardView {
    let urlBox: ScribbleFieldBox
    let hintLabel = ScribbleLabels.body("An RSS or Atom address. New items appear as rows, newest first.", size: 11.5,
                                        swatch: .inkSecondary)
    let errorLabel = ScribbleLabels.body("", size: 11.5, swatch: .warningText)
    private(set) var createButton: ScribbleNSButton!
    /// The address typed; return true when it became a folder (the card closes), false to keep it open.
    var onCreate: ((String) -> Bool)?

    init(initialAddress: String = "") {
        urlBox = ScribbleFieldBox(identifier: "aere.liveFolderURLField", placeholder: "https://example.com/feed.xml")
        super.init(identifier: "aere.liveFolderCard", title: "New Live Folder")
        urlBox.field.stringValue = initialAddress
        urlBox.field.delegate = self
        errorLabel.isHidden = true
        hintLabel.maximumNumberOfLines = 2
        hintLabel.lineBreakMode = .byWordWrapping
        createButton = .make("Create", identifier: "aere.liveFolderCreateButton", style: .primary, target: self,
                             action: #selector(createClicked))
        onSubmit = { [weak self] in self?.createClicked() }
        [urlBox, hintLabel, errorLabel, createButton].forEach(addSubview)
        focus(urlBox.field)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func showError(_ message: String) {
        errorLabel.stringValue = message
        errorLabel.isHidden = false
        needsLayout = true
    }

    @objc private func createClicked() {
        let address = urlBox.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else {
            showError("Type the feed's address first.")
            return
        }
        guard LiveFeedText.link(address, relativeTo: nil) != nil else {
            showError("That isn't a web address (http or https).")
            return
        }
        if onCreate?(address) == false { return }
    }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let h = 16 + titleLabel.fittingSize.height + 14 + 38 + 8 + 32 + (errorLabel.isHidden ? 0 : 22) + 8 + 30
            + Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: min(380, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        let r = contentRect
        urlBox.frame = NSRect(x: r.minX, y: r.minY, width: r.width, height: 38)
        hintLabel.frame = NSRect(x: r.minX, y: urlBox.frame.maxY + 8, width: r.width, height: 32)
        var y = hintLabel.frame.maxY
        if !errorLabel.isHidden {
            errorLabel.frame = NSRect(x: r.minX, y: y, width: r.width, height: 18)
            y = errorLabel.frame.maxY + 4
        }
        let size = createButton.intrinsicContentSize
        createButton.frame = NSRect(x: r.maxX - size.width, y: y + 8, width: size.width, height: size.height)
    }
}

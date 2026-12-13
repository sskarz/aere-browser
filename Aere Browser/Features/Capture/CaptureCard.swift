//
//  CaptureCard.swift
//  Aere Browser
//
//  (M14 Capture) What a capture shows when it is made: a thumbnail, its size, and where it can go. An in-window
//  card (`OverlayCardView`), like every other card.
//
//  Ids: `aere.captureCard`, `aere.captureThumbnail`, `aere.captureCaption`, `aere.captureNotice` (a message under
//  the picture: a cut page, "Copied", "Saved …", or why something failed; its value is the text; it wraps and the
//  card grows, never cut with an ellipsis),
//  `aere.captureCopyButton`, `aere.captureSaveButton`, `aere.captureEaselButton` (the Space's most recently used
//  Easel, or a new one), `aere.captureEaselPicker` (a menu: New Easel, or one of this Space's Easels; items
//  `aere.captureEaselPicker.new` / `.<easel id>`), `aere.captureDoneButton`.
//
//  An incognito window's card has no Easel buttons at all (incognito has no Easels).
//

import AppKit

/// Which Easel a capture goes to.
enum CaptureEaselChoice: Equatable {
    /// The Space's most recently used Easel; a new one when it has none.
    case lastUsed
    case new
    case easel(UUID)
}

final class CaptureCard: OverlayCardView {
    static let identifier = "aere.captureCard"

    private let thumbnail = CaptureThumbnailView()
    private let caption = ScribbleLabels.body("", size: 12)
    private let noticeLabel = ScribbleLabels.body("", size: 12, swatch: .ink, weight: .medium)
    private(set) var copyButton: ScribbleNSButton!
    private(set) var saveButton: ScribbleNSButton!
    private(set) var easelButton: ScribbleNSButton!
    let easelPicker = ScribbleMenuButton(identifier: "aere.captureEaselPicker", title: "▾")
    private(set) var doneButton: ScribbleNSButton!

    /// A destination was pressed.
    var onCopy: (() -> Void)?
    var onSave: (() -> Void)?
    var onAddToEasel: ((CaptureEaselChoice) -> Void)?
    /// Easels the picker lists (id, name), most recently used first. Asked each time the menu opens.
    var easelChoices: () -> [(id: UUID, name: String)] = { [] }

    /// Whether this card offers Easels at all (false in incognito windows).
    let offersEasel: Bool
    private(set) var notice = ""
    /// Destination buttons rest while one of them is working (a second press would make a second copy).
    private(set) var isBusy = false

    init(thumbnail data: Data, pixelWidth: Int, pixelHeight: Int, kind: CaptureKind, offersEasel: Bool, note: String?) {
        self.offersEasel = offersEasel
        super.init(identifier: Self.identifier, title: "Capture")
        thumbnail.image = NSImage(data: data)
        caption.stringValue = "\(pixelWidth.formatted()) × \(pixelHeight.formatted()) px · \(kind == .region ? "Region" : "Whole page")"
        ScribbleLabels.identify(caption, "aere.captureCaption", label: "Size")
        caption.setAccessibilityValue(caption.stringValue)
        ScribbleLabels.identify(noticeLabel, "aere.captureNotice", label: "Notice")
        // (Polish 2026-12-13) The notice wraps onto as many lines as it needs and the card grows: cut in the middle it
        // hid the part that matters ("…screens of about 78 were captured" without how many were kept).
        noticeLabel.lineBreakMode = .byWordWrapping
        noticeLabel.maximumNumberOfLines = 0
        noticeLabel.cell?.wraps = true
        noticeLabel.cell?.truncatesLastVisibleLine = false
        copyButton = .make("Copy", identifier: "aere.captureCopyButton", style: .primary, target: self, action: #selector(copyClicked))
        saveButton = .make("Save…", identifier: "aere.captureSaveButton", target: self, action: #selector(saveClicked))
        easelButton = .make("Add to Sketchbook", identifier: "aere.captureEaselButton", target: self, action: #selector(easelClicked))
        doneButton = .make("Done", identifier: "aere.captureDoneButton", target: self, action: #selector(doneClicked))
        easelPicker.menuProvider = { [weak self] in self?.easelMenu() ?? NSMenu() }
        easelPicker.button.setAccessibilityLabel("Choose a Sketchbook")
        [thumbnail, caption, noticeLabel, copyButton, saveButton, doneButton].forEach(addSubview)
        if offersEasel { [easelButton, easelPicker].forEach(addSubview) }
        setNotice(note ?? "")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Notice

    func setNotice(_ text: String) {
        notice = text
        noticeLabel.stringValue = text
        noticeLabel.setAccessibilityValue(text)
        noticeLabel.isHidden = text.isEmpty
        needsLayout = true
        superview?.needsLayout = true   // the card's height follows the notice's lines
    }

    /// While a destination works the buttons rest (nothing is pressed twice).
    func setBusy(_ busy: Bool) {
        isBusy = busy
        [copyButton, saveButton, easelButton].forEach { $0?.isEnabled = !busy }
        easelPicker.button.isEnabled = !busy
    }

    // MARK: Actions

    @objc private func copyClicked() { if !isBusy { onCopy?() } }
    @objc private func saveClicked() { if !isBusy { onSave?() } }
    @objc private func easelClicked() { if !isBusy { onAddToEasel?(.lastUsed) } }
    @objc private func doneClicked() { onCancel?() }

    private func easelMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addAction("New Sketchbook", "aere.captureEaselPicker.new") { [weak self] in
            guard let self, !self.isBusy else { return }
            self.onAddToEasel?(.new)
        }
        let choices = easelChoices()
        if !choices.isEmpty { menu.addItem(.separator()) }
        for choice in choices {
            menu.addAction(choice.name, "aere.captureEaselPicker.\(choice.id.uuidString)") { [weak self] in
                guard let self, !self.isBusy else { return }
                self.onAddToEasel?(.easel(choice.id))
            }
        }
        return menu
    }

    // MARK: Layout

    private let cardWidth: CGFloat = 470
    private let thumbnailHeight: CGFloat = 210

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let width = min(cardWidth, maxWidth)
        let contentWidth = width - AereTheme.shadowOffset - 2 - 2 * Self.padding
        let height = 16 + titleLabel.fittingSize.height + 14 + thumbnailHeight + 8 + 18 + noticeRowHeight(contentWidth)
            + 8 + 36 + Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: width, height: height)
    }

    /// The notice's height when wrapped to `width` (one line's worth when there is no notice).
    func noticeTextHeight(_ width: CGFloat) -> CGFloat {
        guard !notice.isEmpty, width > 0, let cell = noticeLabel.cell else { return 18 }
        let size = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude))
        return max(18, ceil(size.height))
    }

    private func noticeRowHeight(_ width: CGFloat) -> CGFloat { noticeTextHeight(width) + 4 }

    override func layout() {
        super.layout()
        let r = contentRect
        var y = r.minY
        thumbnail.frame = NSRect(x: r.minX, y: y, width: r.width, height: thumbnailHeight)
        y += thumbnailHeight + 8
        caption.frame = NSRect(x: r.minX, y: y, width: r.width, height: 18)
        y += 18
        let noticeHeight = noticeTextHeight(r.width)
        noticeLabel.frame = NSRect(x: r.minX, y: y + 2, width: r.width, height: noticeHeight)
        y += noticeHeight + 4 + 8
        let copy = copyButton.intrinsicContentSize, save = saveButton.intrinsicContentSize
        let easel = easelButton.intrinsicContentSize, done = doneButton.intrinsicContentSize
        let picker = easelPicker.intrinsicContentSize
        var x = r.minX
        copyButton.frame = NSRect(x: x, y: y, width: copy.width, height: copy.height)
        x += copy.width + 6
        saveButton.frame = NSRect(x: x, y: y, width: save.width, height: save.height)
        x += save.width + 6
        if offersEasel {
            easelButton.frame = NSRect(x: x, y: y, width: easel.width, height: easel.height)
            x += easel.width + 2
            easelPicker.frame = NSRect(x: x, y: y, width: picker.width, height: picker.height)
        }
        doneButton.frame = NSRect(x: r.maxX - done.width, y: y, width: done.width, height: done.height)
    }
}

/// The picture, drawn to fit the box with a hairline outline (a tall page capture shows its top).
final class CaptureThumbnailView: ScribbleDrawnView {
    var image: NSImage? { didSet { needsDisplay = true } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.captureThumbnail", label: "Captured picture")
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    /// Where the picture is drawn (aspect fit, centred).
    var pictureRect: NSRect {
        guard let image, image.size.width > 0, image.size.height > 0 else { return bounds }
        let scale = min(bounds.width / image.size.width, bounds.height / image.size.height, 1)
        let size = NSSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        return NSRect(x: bounds.minX + ((bounds.width - size.width) / 2).rounded(),
                      y: bounds.minY + ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let rect = pictureRect
        if let image {
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSNumber(value: NSImageInterpolation.high.rawValue)])
        } else {
            ctx.setFillColor(AereTheme.Swatch.paper.cgColor(dark: dark))
            ctx.fill(rect)
        }
        ctx.addRect(rect.insetBy(dx: -0.5, dy: -0.5))
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.hairline)
        ctx.strokePath()
    }
}

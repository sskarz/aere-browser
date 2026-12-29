//
//  CaptureCard.swift
//  Aere Browser
//
//  (M14 Capture) What a capture shows when it is made: a thumbnail, its size, and where it can go. An in-window
//  card (`OverlayCardView`), like every other card.
//
//  (2026-12-14) The preview follows the capture's shape: the whole picture, aspect-fit, in a box as tall or as wide
//  as the window allows (`CapturePreviewFit`). The card grows wider for wide shots and taller for tall ones. A
//  shape too extreme to read when fitted (a strip, a whole long page) is shown at a readable size in a preview that
//  scrolls, starting at the top or the left edge.
//
//  (2026-12-29, docs/design/cards-and-buttons.md) The buttons lie on the picture, on a dock at its bottom; under a picture too
//  small for that. The size stands beside the title, ✕ closes, and "Copied" is said by the Copy button itself.
//
//  Ids: `aere.captureCard`, `aere.capturePreview` (the scrolling box; its value is `fits`, `scrollsDown` or
//  `scrollsAcross`), `aere.captureThumbnail`, `aere.captureCaption`, `aere.captureNotice` (a message under
//  the picture: a cut page, "Saved …", or why something failed; its value is the text, "Copied to the clipboard" too,
//  which it doesn't show; it wraps and the card grows, never cut with an ellipsis), `aere.captureDock` with
//  `aere.captureSaveButton`, `aere.captureEaselPicker` (a menu: New Easel, or one of this Space's Easels, the last used first;
//  items `aere.captureEaselPicker.new` / `.<easel id>`) and `aere.captureCopyButton`; `aere.captureCloseButton`.
//
//  An incognito window's card has no Easel button at all (incognito has no Easels).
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

    private let previewScroll = NSScrollView()
    private let thumbnail = CaptureThumbnailView()
    /// The capture's size in pixels (the preview's shape).
    let pixelSize: NSSize
    /// How the preview was last laid out (tests and the play-test read it).
    private(set) var previewFit: CapturePreviewFit?
    /// Shows the size alone; VoiceOver also hears that it is pixels, and of what (a plain label would only say its text).
    private let caption = PrivacyReportLabel.make("", size: 12)
    private let noticeLabel = ScribbleLabels.body("", size: 12, swatch: .ink, weight: .medium)
    private(set) var copyButton: ScribbleNSButton!
    private(set) var saveButton: ScribbleNSButton!
    let easelPicker = ScribbleMenuButton(identifier: "aere.captureEaselPicker", title: "")
    let dock = ScribbleDockView()
    let closeButton = ScribbleIconButton(glyph: .close, identifier: "aere.captureCloseButton", label: "Close")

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
        pixelSize = NSSize(width: max(1, pixelWidth), height: max(1, pixelHeight))
        super.init(identifier: Self.identifier, title: "Capture")
        thumbnail.image = NSImage(data: data)
        previewScroll.documentView = thumbnail
        previewScroll.drawsBackground = false
        previewScroll.borderType = .noBorder
        previewScroll.autohidesScrollers = true
        previewScroll.hasVerticalScroller = false
        previewScroll.hasHorizontalScroller = false
        ScribbleLabels.identify(previewScroll, "aere.capturePreview", label: "Preview")
        caption.stringValue = "\(pixelWidth.formatted()) × \(pixelHeight.formatted())"
        ScribbleLabels.identify(caption, "aere.captureCaption", label: "Size")
        caption.reportValue = "\(caption.stringValue) px · \(kind == .region ? "Region" : "Whole page")"
        ScribbleLabels.identify(noticeLabel, "aere.captureNotice", label: "Notice")
        // (Polish 2026-12-13) The notice wraps onto as many lines as it needs and the card grows: cut in the middle it
        // hid the part that matters ("…screens of about 78 were captured" without how many were kept).
        noticeLabel.lineBreakMode = .byWordWrapping
        noticeLabel.maximumNumberOfLines = 0
        noticeLabel.cell?.wraps = true
        noticeLabel.cell?.truncatesLastVisibleLine = false
        copyButton = .make("Copy", identifier: "aere.captureCopyButton", style: .primary, target: self, action: #selector(copyClicked))
        copyButton.doneTitle = "Copied"
        saveButton = .icon(.download, label: "Save…", identifier: "aere.captureSaveButton", target: self, action: #selector(saveClicked))
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        easelPicker.menuProvider = { [weak self] in self?.easelMenu() ?? NSMenu() }
        easelPicker.button.look = .bare
        easelPicker.button.icon = .sketchbook
        easelPicker.button.setAccessibilityLabel("Add to Sketchbook")
        easelPicker.button.toolTip = "Add to Sketchbook"
        ScribbleLabels.identify(dock, "aere.captureDock")
        dock.setButtons(offersEasel ? [saveButton, easelPicker, copyButton] : [saveButton, copyButton])
        [previewScroll, dock, caption, closeButton, noticeLabel].forEach(addSubview)
        setNotice(note ?? "")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Notice

    func setNotice(_ text: String) {
        notice = text
        noticeLabel.stringValue = text
        noticeLabel.setAccessibilityValue(text)
        noticeLabel.isHidden = !showsNotice
        needsLayout = true
        superview?.needsLayout = true   // the card's height follows the notice's lines
    }

    /// It is on the clipboard: the Copy button says so itself, not the notice line.
    func showCopied(_ text: String) {
        quietNotice = text
        setNotice(text)
        copyButton.flashDone()
    }

    private var quietNotice: String?
    private var showsNotice: Bool { !notice.isEmpty && notice != quietNotice }

    /// While a destination works the buttons rest (nothing is pressed twice).
    func setBusy(_ busy: Bool) {
        isBusy = busy
        [copyButton, saveButton].forEach { $0?.isEnabled = !busy }
        easelPicker.button.isEnabled = !busy
    }

    // MARK: Actions

    @objc private func copyClicked() { if !isBusy { onCopy?() } }
    @objc private func saveClicked() { if !isBusy { onSave?() } }
    @objc private func closeClicked() { onCancel?() }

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

    /// The card's width before it grows for a wide capture.
    private static let baseContentWidth: CGFloat = 400
    /// The widest and tallest the preview gets, however big the window.
    private static let maxPreviewWidth: CGFloat = 760
    private static let maxPreviewHeight: CGFloat = 640
    /// The space `OverlayView` keeps around a card.
    private static let overlayMargin: CGFloat = 16

    /// The capture's size in points on this screen (a tiny capture is never blown up past it).
    private var naturalSize: NSSize {
        let scale = max(1, window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
        return NSSize(width: pixelSize.width / scale, height: pixelSize.height / scale)
    }

    /// Under a picture lower than this the buttons get a strip of their own: they would cover too much of it.
    private static let dockedHeight: CGFloat = 220
    private static let dockLane = ScribbleNSButton.solidHeight + 2 * ScribbleDockView.pad + 2 * ScribbleDockView.lift - 6

    private var horizontalChrome: CGFloat { AereTheme.shadowOffset + 2 + 2 * Self.padding }
    private var headerHeight: CGFloat { 16 + titleLabel.fittingSize.height + 14 }
    private var footerChrome: CGFloat { Self.padding + AereTheme.shadowOffset + 2 }
    /// The notice under the preview, for a content width.
    private func belowPreview(_ width: CGFloat) -> CGFloat { showsNotice ? 8 + noticeTextHeight(width) : 0 }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let minContent = Self.baseContentWidth
        let maxContent = max(minContent, min(Self.maxPreviewWidth, maxWidth - horizontalChrome))
        // The window's height (the overlay's) bounds the preview, so a tall capture fits without pushing the notice off.
        let available = (superview?.bounds.height ?? 900) - 2 * Self.overlayMargin
        let room = available - headerHeight - belowPreview(minContent) - footerChrome
        let maxPreviewHeight = max(CapturePreviewFit.minBoxHeight, min(Self.maxPreviewHeight, floor(room)))
        let fit = fitPreview(maxWidth: maxContent, maxHeight: maxPreviewHeight, minWidth: minContent)
        let contentWidth = min(maxContent, max(minContent, fit.preview.box.width))
        let height = headerHeight + fit.preview.box.height + fit.lane + belowPreview(contentWidth) + footerChrome
        return NSSize(width: min(maxWidth, contentWidth + horizontalChrome), height: ceil(height))
    }

    /// The preview in at most `maxHeight`, with the strip the buttons need under it (0: they lie on the picture).
    private func fitPreview(maxWidth: CGFloat, maxHeight: CGFloat, minWidth: CGFloat) -> (preview: CapturePreviewFit, lane: CGFloat) {
        let whole = CapturePreviewFit.fit(natural: naturalSize, maxWidth: maxWidth, maxHeight: maxHeight, minWidth: minWidth)
        guard whole.box.height < Self.dockedHeight else { return (whole, 0) }
        return (CapturePreviewFit.fit(natural: naturalSize, maxWidth: maxWidth, maxHeight: max(1, maxHeight - Self.dockLane), minWidth: minWidth),
                Self.dockLane)
    }

    /// The notice's height when wrapped to `width` (one line's worth when there is no notice).
    func noticeTextHeight(_ width: CGFloat) -> CGFloat {
        guard !notice.isEmpty, width > 0, let cell = noticeLabel.cell else { return 18 }
        let size = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude))
        return max(18, ceil(size.height))
    }

    /// The preview fills what the card has left above the notice; the picture is fitted again to that (the overlay
    /// may have given the card less height than it asked for).
    private func layoutPreview(in rect: NSRect) {
        var fit = CapturePreviewFit.fit(natural: naturalSize, maxWidth: rect.width, maxHeight: rect.height, minWidth: rect.width)
        let scrollChanged = fit.scroll != previewFit?.scroll
        previewScroll.hasVerticalScroller = fit.scroll == .vertical
        previewScroll.hasHorizontalScroller = fit.scroll == .horizontal
        previewScroll.frame = rect
        var viewport = previewScroll.contentSize
        if viewport.width <= 0 || viewport.height <= 0 { viewport = rect.size }
        if fit.scroll != .none, viewport != rect.size {
            // Always-shown scroll bars take room from the box: fit to what is left, so nothing hides under the scroller
            // and the preview doesn't also scroll the other way.
            let scroll = fit.scroll
            fit = CapturePreviewFit.fit(natural: naturalSize, maxWidth: viewport.width,
                                        maxHeight: scroll == .horizontal ? viewport.height : rect.height, minWidth: viewport.width)
            fit.scroll = scroll
        }
        previewFit = fit
        thumbnail.pictureSize = fit.picture
        thumbnail.frame = NSRect(x: 0, y: 0,
                                 width: fit.scroll == .vertical ? viewport.width : max(viewport.width, fit.picture.width),
                                 height: fit.scroll == .horizontal ? viewport.height : max(viewport.height, fit.picture.height))
        previewScroll.setAccessibilityValue(fit.scroll.rawValue)
        if scrollChanged {
            // A new shape starts at the top / left edge, and the scroller shows for a moment so it reads as scrollable.
            previewScroll.contentView.scroll(to: .zero)
            previewScroll.reflectScrolledClipView(previewScroll.contentView)
            if fit.scroll != .none { previewScroll.flashScrollers() }
        }
    }

    override func layout() {
        super.layout()
        let r = contentRect
        let titleWidth = ceil(titleLabel.attributedStringValue.size().width), side = ScribbleIconButton.defaultSide
        closeButton.frame = NSRect(x: r.maxX - side + 6, y: (titleLabel.frame.midY - side / 2).rounded(), width: side, height: side)
        let captionX = r.minX + titleWidth + 14
        caption.frame = NSRect(x: captionX, y: (titleLabel.frame.midY - 7).rounded(), width: max(0, closeButton.frame.minX - 8 - captionX), height: 17)
        let area = NSRect(x: r.minX, y: r.minY, width: r.width, height: max(1, floor(r.height - belowPreview(r.width))))
        let lane = min(area.height - 1, fitPreview(maxWidth: area.width, maxHeight: area.height, minWidth: area.width).lane)
        layoutPreview(in: NSRect(x: area.minX, y: area.minY, width: area.width, height: area.height - lane))
        dock.place(on: NSRect(x: area.minX, y: area.minY, width: area.width, height: area.height + (lane > 0 ? ScribbleDockView.lift - 4 : 0)))
        noticeLabel.frame = NSRect(x: r.minX, y: area.maxY + 8, width: r.width, height: noticeTextHeight(r.width))
    }
}

/// (2026-12-14) How a capture's preview is shaped: the box it takes in the card, the size the picture is drawn at,
/// and whether the box scrolls. Pure arithmetic in points, so it is unit-tested apart from the card.
struct CapturePreviewFit: Equatable {
    enum Scroll: String { case none = "fits", vertical = "scrollsDown", horizontal = "scrollsAcross" }

    /// The preview's size in the card.
    var box: NSSize
    /// The picture's drawn size (inside the scrolling box when it is larger than the box).
    var picture: NSSize
    var scroll: Scroll

    /// The shortest the preview box gets (a tiny or very wide capture sits centred in it).
    static let minBoxHeight: CGFloat = 96
    /// A fitted picture whose short side would be under this is too thin to read: it is shown larger and scrolls.
    static let sliver: CGFloat = 64
    /// The height a very wide strip is shown at, at most (it scrolls across).
    static let stripHeight: CGFloat = 160

    /// `natural`: the capture's size in points. The picture is never enlarged past it. `maxWidth` / `maxHeight`: the
    /// most room the preview has. `minWidth`: the card's content width before it grows (the box is never narrower).
    static func fit(natural: NSSize, maxWidth: CGFloat, maxHeight: CGFloat, minWidth: CGFloat) -> CapturePreviewFit {
        let w = max(1, natural.width), h = max(1, natural.height)
        let maxW = max(1, maxWidth), maxH = max(1, maxHeight)
        let minW = min(max(1, minWidth), maxW)
        let scale = min(1, maxW / w, maxH / h)
        var picture = NSSize(width: w * scale, height: h * scale)
        var scroll = Scroll.none
        if picture.width < sliver, h > maxH, w > picture.width {
            // Very tall: as wide as the card (or the capture), scrolling down.
            let width = min(w, minW)
            picture = NSSize(width: width, height: h * width / w)
            scroll = picture.height > maxH ? .vertical : .none
        } else if picture.height < sliver, w > maxW, h > picture.height {
            // Very wide: a readable strip, scrolling across.
            let height = min(h, maxH, stripHeight)
            picture = NSSize(width: w * height / h, height: height)
            scroll = picture.width > maxW ? .horizontal : .none
        }
        picture = NSSize(width: max(1, picture.width.rounded()), height: max(1, picture.height.rounded()))
        let boxWidth = scroll == .horizontal ? maxW : min(maxW, max(minW, picture.width))
        let boxHeight = scroll == .vertical ? maxH : min(maxH, max(min(minBoxHeight, maxH), picture.height))
        return CapturePreviewFit(box: NSSize(width: boxWidth.rounded(.up), height: boxHeight.rounded(.up)), picture: picture,
                                 scroll: scroll)
    }
}

/// The whole picture, drawn at `pictureSize` (centred; shrunk to fit when the view is smaller) with a hairline outline.
final class CaptureThumbnailView: ScribbleDrawnView {
    var image: NSImage? { didSet { needsDisplay = true } }
    /// The size the card wants the picture drawn at (zero: fit the view).
    var pictureSize: NSSize = .zero { didSet { if pictureSize != oldValue { needsDisplay = true } } }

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
        let wanted = pictureSize.width > 0 && pictureSize.height > 0 ? pictureSize : image.size
        let scale = min(bounds.width / wanted.width, bounds.height / wanted.height, 1)
        let size = NSSize(width: (wanted.width * scale).rounded(), height: (wanted.height * scale).rounded())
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

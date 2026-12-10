//
//  LibraryViews.swift
//  Aere Browser
//
//  (M14 Library) The pieces the Library card is made of: the section tabs, a list that builds only the rows (or grid
//  cells) you can see, the rows, the capture cells, the Easel thumbnail and the cache that decodes pictures off the
//  main actor. Every control is an AppKit view with an `aere.library…` identifier.
//
//  `LibraryListView` is the one list for every section. It knows a count and a fixed cell size, so the document is
//  `count × row height` tall without any view behind the rows you can't see; scrolling builds the cells that come
//  into view (and a screenful beyond) and lets go of the ones that left. 1,000 entries cost what 12 do.
//

import AppKit
import Foundation
import ImageIO
import SwiftUI

// MARK: - Tabs

/// One section tab: the section's title with its number of entries, a hand-drawn box when chosen (checker shadow, one
/// red bar under the title like a text cursor).
final class LibraryTabButton: ScribbleDrawnButton {
    let section: LibrarySection
    private let seed: Int
    private(set) var count = 0
    var isChosen = false { didSet { needsDisplay = true } }
    private var isHovering = false { didSet { needsDisplay = true } }
    private var trackingArea: NSTrackingArea?

    init(section: LibrarySection) {
        self.section = section
        let identifier = "aere.library.section.\(section.rawValue)"
        seed = AereTheme.seed(for: identifier)
        super.init(frame: NSRect(x: 0, y: 0, width: 100, height: 38))
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
        self.identifier = NSUserInterfaceItemIdentifier(identifier)
        setAccessibilityIdentifier(identifier)
        setAccessibilityLabel(section.title)
        setAccessibilityRole(.radioButton)
        setAccessibilityValue("0")
        toolTip = section.title
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    /// One click chooses the section even while the window is inactive.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setCount(_ count: Int) {
        guard count != self.count else { return }
        self.count = count
        setAccessibilityValue("\(count)")
        needsDisplay = true
    }

    /// The width the title and count need.
    var preferredWidth: CGFloat {
        ceil(titleSize.width + 18 + AereTheme.shadowOffset) + (countText.isEmpty ? 0 : ceil(countSize.width) + 6)
    }

    private var countText: String { count > 0 ? "\(count)" : "" }
    private var titleFont: NSFont { AereTheme.nsBodyFont(size: 12.5, weight: isChosen ? .semibold : .medium) }
    private var countFont: NSFont { AereTheme.nsBodyFont(size: 10.5, weight: .medium) }
    private var titleSize: NSSize { (section.title as NSString).size(withAttributes: [.font: AereTheme.nsBodyFont(size: 12.5, weight: .semibold)]) }
    private var countSize: NSSize { (countText as NSString).size(withAttributes: [.font: countFont]) }

    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " " || event.keyCode == 36 || event.keyCode == 76 {
            performClick(nil)
        } else {
            super.keyDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        performClick(nil)
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHoverArea(&trackingArea, active: .activeInActiveApp)
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let off = AereTheme.shadowOffset
        let sink: CGFloat = isHighlighted ? off - 1 : 0
        let face = CGRect(x: 1.5, y: 1.5, width: bounds.width - off - 3, height: bounds.height - off - 3).offsetBy(dx: sink, dy: sink)
        if isChosen {
            let shadow = ScribblePen.roughRoundedRect(face.offsetBy(dx: off - sink, dy: off - sink), radius: AereTheme.compactCornerRadius,
                                                      seed: seed, wobble: 0.7, outline: false).cgPath
            ScribbleTexture.fillChecker(ctx, area: shadow, color: AereTheme.Swatch.ink.cgColor(dark: dark), cell: AereTheme.checkerCell)
            ctx.addPath(ScribblePen.roughRoundedRect(face, radius: AereTheme.compactCornerRadius, seed: seed, wobble: 0.7, outline: false).cgPath)
            ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
            ctx.fillPath()
            ctx.addPath(ScribblePen.roughRoundedRect(face, radius: AereTheme.compactCornerRadius, seed: seed, wobble: 0.7, outline: true).cgPath)
            ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
            ctx.setLineWidth(AereTheme.line)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.strokePath()
        } else if isHovering || isHighlighted {
            ctx.addPath(ScribblePen.roughRoundedRect(face, radius: AereTheme.compactCornerRadius, seed: seed, wobble: 0.7, outline: false).cgPath)
            ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.4)!)
            ctx.fillPath()
        }
        let swatch: AereTheme.Swatch = isChosen ? .ink : .inkSecondary
        let titleAttributes: [NSAttributedString.Key: Any] = [.font: titleFont, .foregroundColor: swatch.resolved(dark: dark)]
        let countAttributes: [NSAttributedString.Key: Any] = [.font: countFont,
                                                              .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark)]
        let titleWidth = (section.title as NSString).size(withAttributes: titleAttributes).width
        let countWidth = countText.isEmpty ? 0 : (countText as NSString).size(withAttributes: countAttributes).width + 6
        let startX = face.midX - (titleWidth + countWidth) / 2
        let titleHeight = (section.title as NSString).size(withAttributes: titleAttributes).height
        let titleY = face.minY + (face.height - titleHeight) / 2 - (isChosen ? 1.5 : 0)
        (section.title as NSString).draw(at: CGPoint(x: startX, y: titleY), withAttributes: titleAttributes)
        if !countText.isEmpty {
            let countHeight = (countText as NSString).size(withAttributes: countAttributes).height
            (countText as NSString).draw(at: CGPoint(x: startX + titleWidth + 6, y: face.minY + (face.height - countHeight) / 2 - (isChosen ? 1.5 : 0)),
                                         withAttributes: countAttributes)
        }
        if isChosen {
            let barY = titleY + titleHeight + 1
            ctx.addPath(ScribblePen.curve(through: ScribblePen.linePoints(
                from: CGPoint(x: startX, y: barY), to: CGPoint(x: startX + titleWidth, y: barY), seed: seed &+ 5, wobble: 0.3)).cgPath)
            ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
            ctx.setLineWidth(2)
            ctx.setLineCap(.round)
            ctx.strokePath()
        }
    }
}

// MARK: - The list

/// A scrolling list or grid of `count` fixed-size cells that builds only what is on screen.
final class LibraryListView: NSScrollView {
    enum Style {
        case rows(height: CGFloat)
        case grid(cell: NSSize, spacing: CGFloat)
    }

    private let content = FlippedView()
    private(set) var count = 0
    private(set) var style = Style.rows(height: 56)
    private(set) var cells: [Int: NSView] = [:]
    /// Builds the view for entry `index` (called only for entries in or near the visible area).
    var makeCell: ((Int) -> NSView)?
    /// Cells built since the list was created (tests: proves only the visible ones exist).
    private(set) var builtCellCount = 0
    private var lastWidth: CGFloat = -1

    /// Screens of cells kept built above and below the visible area.
    static let overscan: CGFloat = 0.5

    init(identifier: String) {
        super.init(frame: .zero)
        documentView = content
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        borderType = .noBorder
        self.identifier = NSUserInterfaceItemIdentifier(identifier)
        setAccessibilityIdentifier(identifier)
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
                                               object: contentView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit { NotificationCenter.default.removeObserver(self) }

    @objc private func scrolled() { buildVisibleCells() }

    private var width: CGFloat { max(0, contentSize.width) }

    private var columns: Int {
        switch style {
        case .rows: 1
        case .grid(let cell, let spacing): max(1, Int((width - 2 + spacing) / (cell.width + spacing)))
        }
    }

    private var step: CGFloat {
        switch style {
        case .rows(let height): height
        case .grid(let cell, let spacing): cell.height + spacing
        }
    }

    func frame(forIndex index: Int) -> NSRect {
        switch style {
        case .rows(let height):
            return NSRect(x: 0, y: CGFloat(index) * height, width: width, height: height)
        case .grid(let cell, let spacing):
            let column = index % columns, row = index / columns
            return NSRect(x: 2 + CGFloat(column) * (cell.width + spacing), y: CGFloat(row) * step, width: cell.width, height: cell.height)
        }
    }

    /// Replaces the list's content: `count` entries in `style`. Every built cell is rebuilt (the scroll position stays
    /// unless `resetScroll`).
    func reload(count: Int, style: Style, resetScroll: Bool = false) {
        self.count = count
        self.style = style
        cells.values.forEach { $0.removeFromSuperview() }
        cells = [:]
        resizeDocument()
        if resetScroll { contentView.scroll(to: .zero) }
        reflectScrolledClipView(contentView)
        buildVisibleCells()
    }

    /// Rebuilds the cells in view (an entry changed).
    func refreshVisible() {
        cells.values.forEach { $0.removeFromSuperview() }
        cells = [:]
        buildVisibleCells()
    }

    private func resizeDocument() {
        let rows = columns > 0 ? (count + columns - 1) / columns : 0
        let height: CGFloat
        switch style {
        case .rows(let rowHeight): height = CGFloat(count) * rowHeight
        case .grid(let cell, _): height = rows == 0 ? 0 : CGFloat(rows) * step - (step - cell.height)
        }
        content.frame = NSRect(x: 0, y: 0, width: width, height: max(height, contentSize.height))
    }

    override func layout() {
        super.layout()
        if abs(width - lastWidth) > 0.5 {
            lastWidth = width
            resizeDocument()
            cells.values.forEach { $0.removeFromSuperview() }
            cells = [:]
        }
        buildVisibleCells()
    }

    /// Indices whose cells should exist: the visible rows plus half a screen each side.
    var wantedRange: Range<Int> {
        guard count > 0 else { return 0..<0 }
        let visible = contentView.bounds
        let margin = visible.height * Self.overscan
        let first = max(0, Int(floor((visible.minY - margin) / step)))
        let last = min((count + columns - 1) / columns - 1, Int(ceil((visible.maxY + margin) / step)))
        guard last >= first else { return 0..<0 }
        return (first * columns)..<min(count, (last + 1) * columns)
    }

    private func buildVisibleCells() {
        guard let makeCell, width > 0 else { return }
        let wanted = wantedRange
        for (index, cell) in cells where !wanted.contains(index) {
            cell.removeFromSuperview()
            cells[index] = nil
        }
        for index in wanted where cells[index] == nil {
            let cell = makeCell(index)
            cell.frame = frame(forIndex: index)
            content.addSubview(cell)
            cells[index] = cell
            builtCellCount += 1
        }
    }

    /// Scrolls so entry `index` is in view.
    func scrollToVisible(index: Int) {
        guard index >= 0, index < count else { return }
        content.scrollToVisible(frame(forIndex: index))
        buildVisibleCells()
    }
}

// MARK: - Small pictures

/// A hand-drawn glyph at a fixed size (a row's leading picture).
final class LibraryGlyphView: ScribbleDrawnView {
    let glyph: ScribbleGlyph
    private let seed: Int

    init(glyph: ScribbleGlyph, seed: Int) {
        self.glyph = glyph
        self.seed = seed
        super.init(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.addPath(glyph.path(in: bounds.insetBy(dx: 3, dy: 3), seed: seed))
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
        ctx.setLineWidth(1.6)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}

/// A Space's colour: an inked dot filled with its theme (or the first stop of its own colour). (2026-12-10) A Space
/// with an icon (`SpaceIcon`) shows the icon instead, as in the sidebar's Space dots.
final class LibrarySpaceDot: ScribbleDrawnView {
    private let theme: SpaceTheme
    private let color: SpaceColor?
    private let icon: String?

    init(theme: SpaceTheme, color: SpaceColor?, icon: String? = nil) {
        self.theme = theme
        self.color = color
        self.icon = SpaceIcon.clean(icon)
        super.init(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let circle = bounds.insetBy(dx: 5, dy: 5)
        if let icon {
            SpaceIcon.draw(icon, in: bounds.insetBy(dx: 4, dy: 4), dark: dark, look: .init(color: color, theme: theme))
            return
        }
        let fill: CGColor
        if let stop = color?.stops.first {
            fill = SpaceColor.dotColor(stop, dark: dark).cgColor
        } else {
            fill = theme.face.cgColor(dark: dark)
        }
        ctx.setFillColor(fill)
        ctx.fillEllipse(in: circle)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.hairline * 1.4)
        ctx.strokeEllipse(in: circle)
    }
}

/// An Easel drawn small: its strokes and cards from an `EaselPreview`, inside a hand-drawn paper box. Draws only the
/// preview's few shapes; an empty Easel shows the Easel glyph.
final class EaselThumbView: ScribbleDrawnView {
    private var preview: EaselPreview?
    private let seed: Int

    init(seed: Int) {
        self.seed = seed
        super.init(frame: NSRect(x: 0, y: 0, width: 64, height: 44))
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func setPreview(_ preview: EaselPreview?) {
        guard self.preview != preview else { return }
        self.preview = preview
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let box = bounds.insetBy(dx: 1, dy: 1)
        ScribbleCardPainter.drawCard(ctx, rect: box, seed: seed, dark: dark, radius: 6, offset: 0, face: .paper,
                                     lineWidth: AereTheme.hairline, wobble: 0.4)
        guard let preview, !preview.isEmpty else {
            let glyph = ScribbleGlyph.easel.path(in: bounds.insetBy(dx: 16, dy: 8), seed: seed)
            ctx.addPath(glyph)
            ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
            ctx.setLineWidth(1.3)
            ctx.setLineCap(.round)
            ctx.strokePath()
            return
        }
        let area = box.insetBy(dx: 5, dy: 5)
        let (scale, origin) = preview.transform(into: area)
        func map(_ point: CGPoint) -> CGPoint { CGPoint(x: origin.x + point.x * scale, y: origin.y + point.y * scale) }
        ctx.saveGState()
        ctx.clip(to: area.insetBy(dx: -1, dy: -1))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for item in preview.boxes {
            let rect = CGRect(origin: map(item.rect.origin), size: CGSize(width: max(2, item.rect.width * scale), height: max(2, item.rect.height * scale)))
            if item.kind == .clip {
                ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.45)!)
                ctx.fill(rect)
            }
            ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
            ctx.setLineWidth(0.8)
            ctx.stroke(rect)
        }
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(1)
        for stroke in preview.strokes {
            guard let first = stroke.first else { continue }
            let start = map(first)
            if stroke.count == 1 {
                ctx.fill(CGRect(x: start.x - 0.5, y: start.y - 0.5, width: 1, height: 1))
                continue
            }
            ctx.move(to: start)
            for point in stroke.dropFirst() { ctx.addLine(to: map(point)) }
            ctx.strokePath()
        }
        ctx.restoreGState()
    }
}

/// A picture in a hand-drawn paper box (a capture's thumbnail).
final class LibraryPictureView: ScribbleDrawnView {
    var image: NSImage? { didSet { needsDisplay = true } }
    private let seed: Int

    init(seed: Int) {
        self.seed = seed
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let box = bounds.insetBy(dx: 1, dy: 1)
        ScribbleCardPainter.drawCard(ctx, rect: box, seed: seed, dark: dark, radius: 6, offset: 0, face: .paper,
                                     lineWidth: AereTheme.hairline, wobble: 0.4)
        guard let image, image.size.width > 0, image.size.height > 0 else { return }
        let area = box.insetBy(dx: 3, dy: 3)
        let scale = min(area.width / image.size.width, area.height / image.size.height)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let target = NSRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height)
        image.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

// MARK: - Rows

/// One entry in a list section: a leading picture, a title, a detail line, and up to three icon buttons. Pressing
/// anywhere but a button runs the row's main action (open, switch to the Space).
final class LibraryRowView: PressableRowView {
    struct ButtonSpec {
        var glyph: ScribbleGlyph
        var identifier: String
        var label: String
        var action: () -> Void
    }

    let titleLabel: NSTextField
    let detailLabel: NSTextField
    private(set) var buttons: [ScribbleIconButton] = []
    private let leading: NSView?
    private let accessory: NSTextField?
    var onPrimary: (() -> Void)?
    private var actions: [ObjectIdentifier: () -> Void] = [:]
    static let height: CGFloat = 56

    init(identifier: String, title: String, detail: String, accessory accessoryText: String? = nil, leading: NSView?,
         buttons specs: [ButtonSpec], primaryLabel: String) {
        titleLabel = ScribbleLabels.body(title, size: 13, swatch: .ink, weight: .medium)
        detailLabel = ScribbleLabels.body(detail, size: 11)
        accessory = accessoryText.map { ScribbleLabels.body($0, size: 10.5, swatch: .inkSecondary, weight: .medium) }
        self.leading = leading
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: title)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityValue(detail)
        setAccessibilityHelp(primaryLabel)
        toolTip = title
        [titleLabel, detailLabel].forEach(addSubview)
        if let accessory {
            accessory.alignment = .right
            addSubview(accessory)
        }
        if let leading { addSubview(leading) }
        for spec in specs {
            let button = ScribbleIconButton(glyph: spec.glyph, identifier: spec.identifier, label: spec.label)
            button.target = self
            button.action = #selector(buttonPressed(_:))
            actions[ObjectIdentifier(button)] = spec.action
            buttons.append(button)
            addSubview(button)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func buttonPressed(_ sender: ScribbleIconButton) { actions[ObjectIdentifier(sender)]?() }

    /// The labels and pictures never take the click: anywhere but a button is the row itself.
    override func passesClick(to view: NSView) -> Bool { buttons.contains { view === $0 } }

    override func activate(byPointer pointer: Bool) { onPrimary?() }

    override func layout() {
        super.layout()
        let button: CGFloat = 28
        var right = bounds.width - 4
        for control in buttons.reversed() {
            control.frame = NSRect(x: right - button, y: (bounds.height - button) / 2, width: button, height: button)
            right -= button
        }
        var left: CGFloat = 8
        if let leading {
            let size = leading.frame.size
            leading.frame = NSRect(x: left, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
            left += size.width + 10
        }
        var textRight = right - 6
        if let accessory {
            let width = min(120, ceil(accessory.fittingSize.width) + 2)
            accessory.frame = NSRect(x: textRight - width, y: 10, width: width, height: 16)
            textRight -= width + 8
        }
        let width = max(0, textRight - left)
        titleLabel.frame = NSRect(x: left, y: 10, width: width, height: 18)
        detailLabel.frame = NSRect(x: left, y: 30, width: max(0, right - 6 - left), height: 16)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isHovering, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let face = ScribblePen.roughRoundedRect(bounds.insetBy(dx: 2, dy: 2), radius: 8,
                                                seed: AereTheme.seed(for: identifier?.rawValue ?? "libraryRow"),
                                                wobble: 0.5, outline: false).cgPath
        ctx.addPath(face)
        ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.35)!)
        ctx.fillPath()
    }
}

/// One capture in the grid: its thumbnail and its date. A press selects it (the detail pane shows it larger).
final class LibraryCaptureCell: PressableRowView {
    let record: CaptureRecord
    let picture: LibraryPictureView
    private let caption: NSTextField
    var isSelected = false { didSet { needsDisplay = true } }
    var onSelect: (() -> Void)?

    static let size = NSSize(width: 124, height: 104)

    init(record: CaptureRecord) {
        self.record = record
        let identifier = "aere.libraryRow.captures.\(record.id.uuidString)"
        picture = LibraryPictureView(seed: AereTheme.seed(for: identifier))
        caption = ScribbleLabels.body(record.title.isEmpty ? LibraryFormat.date(record.date) : record.title, size: 10.5,
                                      swatch: .inkSecondary, weight: .medium)
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        ScribbleLabels.identify(self, identifier, label: record.title.isEmpty ? "Capture" : record.title)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityValue("\(record.pixelWidth) × \(record.pixelHeight) px")
        toolTip = "\(record.title.isEmpty ? "Capture" : record.title)\n\(LibraryFormat.date(record.date))"
        addSubview(picture)
        addSubview(caption)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func activate(byPointer pointer: Bool) { onSelect?() }

    override func layout() {
        super.layout()
        picture.frame = NSRect(x: 4, y: 4, width: bounds.width - 8, height: 72)
        caption.frame = NSRect(x: 6, y: 80, width: bounds.width - 12, height: 16)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isSelected || isHovering, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let shape = ScribblePen.roughRoundedRect(bounds.insetBy(dx: 1, dy: 1), radius: 8,
                                                 seed: AereTheme.seed(for: identifier?.rawValue ?? "libraryCapture"),
                                                 wobble: 0.5, outline: isSelected).cgPath
        ctx.addPath(shape)
        if isSelected {
            ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
            ctx.setLineWidth(AereTheme.line)
            ctx.strokePath()
        } else {
            ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.35)!)
            ctx.fillPath()
        }
    }
}

// MARK: - Thumbnails

/// A decoded picture handed from a background task to the main actor.
private nonisolated struct DecodedPicture: @unchecked Sendable {
    let image: CGImage
}

/// Capture thumbnails (decoded off the main actor with ImageIO, at most `maxPixel` on a side, kept in a bounded cache)
/// and Easel previews (cached per Easel and revision). The card owns one; it goes with the card.
@MainActor
final class LibraryThumbnails {
    private let pictures = NSCache<NSString, NSImage>()
    private var waiting: [String: [(NSImage?) -> Void]] = [:]
    private var previews: [String: EaselPreview] = [:]
    /// Pictures decoded and previews built (tests).
    private(set) var decodedPictures = 0
    private(set) var builtPreviews = 0
    private(set) var previewCacheHits = 0

    static let previewLimit = 400
    static let thumbnailPixels = 220
    static let detailPixels = 440

    init() {
        pictures.countLimit = 160
    }

    /// The picture at once if it is cached; otherwise nil now and `completion` with the decoded picture later (nil if the
    /// file can't be read).
    func picture(at url: URL, maxPixel: Int, completion: @escaping (NSImage?) -> Void) -> NSImage? {
        let key = "\(url.lastPathComponent)-\(maxPixel)"
        if let cached = pictures.object(forKey: key as NSString) { return cached }
        if waiting[key] != nil {
            waiting[key]?.append(completion)
            return nil
        }
        waiting[key] = [completion]
        Task { [weak self] in
            let decoded = await Task.detached(priority: .utility) { Self.decode(url, maxPixel: maxPixel) }.value
            guard let self else { return }
            let image = decoded.map { NSImage(cgImage: $0.image, size: NSSize(width: $0.image.width, height: $0.image.height)) }
            if let image { self.pictures.setObject(image, forKey: key as NSString) }
            self.decodedPictures += image == nil ? 0 : 1
            let callbacks = self.waiting.removeValue(forKey: key) ?? []
            callbacks.forEach { $0(image) }
        }
        return nil
    }

    private nonisolated static func decode(_ url: URL, maxPixel: Int) -> DecodedPicture? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCache: false,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map(DecodedPicture.init)
    }

    /// The preview of an Easel's document at `revision` (its last save time): cached, so scrolling back over an Easel
    /// draws without reading the document again.
    func preview(id: UUID, revision: Date, document: @autoclosure () -> EaselDocument) -> EaselPreview {
        let key = "\(id.uuidString)@\(revision.timeIntervalSince1970)"
        if let cached = previews[key] {
            previewCacheHits += 1
            return cached
        }
        if previews.count >= Self.previewLimit { previews.removeAll(keepingCapacity: true) }
        let built = EaselPreview(document())
        previews[key] = built
        builtPreviews += 1
        return built
    }

    /// A preview built elsewhere (an archived Easel's document, read from the store).
    func store(preview: EaselPreview, id: UUID, revision: Date) {
        if previews.count >= Self.previewLimit { previews.removeAll(keepingCapacity: true) }
        previews["\(id.uuidString)@\(revision.timeIntervalSince1970)"] = preview
    }

    func cachedPreview(id: UUID, revision: Date) -> EaselPreview? {
        previews["\(id.uuidString)@\(revision.timeIntervalSince1970)"]
    }

    func forgetPicture(named fileName: String) {
        for pixels in [Self.thumbnailPixels, Self.detailPixels] { pictures.removeObject(forKey: "\(fileName)-\(pixels)" as NSString) }
    }
}

//
//  LibraryViews.swift
//  Aere Browser
//
//  (M14 Library; 2026-12-14 the drawer) The pieces the Library drawer is made of: the icon rail (`LibraryRailView`,
//  `LibraryTabButton`, ink drawn with `CAShapeLayer`s so it can draw itself), History's filter, the footer links, a
//  list that builds only the rows (or grid cells) you can see, the rows (downloads with a file-type tag, a progress
//  line, a right-click menu and drag-out; tabs put away with a Restore pill; visited pages), the Note cards, the
//  Sketchbook tiles, the capture cells, the Easel thumbnail and the cache that decodes pictures off the main actor.
//  Every control is an AppKit view with an `aere.library…` identifier.
//
//  `LibraryListView` is the one list for every section. It knows a count and each row's height (or a grid's columns
//  and cell height), so the document is as tall as its rows without any view behind the rows you can't see; scrolling
//  builds the cells that come into view (and a screenful beyond) and lets go of the ones that left. 1,000 entries
//  cost what 12 do.
//

import AppKit
import Foundation
import ImageIO
import SwiftUI

// MARK: - Ink

/// (2026-12-14, Library drawer) A layer-backed view that draws ink with `CAShapeLayer`s in y-down coordinates, so a
/// stroke can draw itself (`strokeEnd` 0 → 1) on the render server. Takes no clicks.
class InkLayerView: NSView {
    let root = CALayer()
    private(set) var shapes: [CAShapeLayer] = []
    /// The swatch each shape strokes with (re-resolved on an appearance change).
    private var swatches: [ObjectIdentifier: AereTheme.Swatch] = [:]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.addSublayer(root)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// A stroked shape in `swatch`, `width` wide, round caps.
    func addShape(_ swatch: AereTheme.Swatch, width: CGFloat) -> CAShapeLayer {
        let shape = CAShapeLayer()
        shape.fillColor = nil
        shape.lineWidth = width
        shape.lineCap = .round
        shape.lineJoin = .round
        shape.actions = ["strokeEnd": NSNull(), "path": NSNull(), "strokeColor": NSNull(), "opacity": NSNull(),
                         "position": NSNull(), "bounds": NSNull(), "transform": NSNull()]
        root.addSublayer(shape)
        shapes.append(shape)
        swatches[ObjectIdentifier(shape)] = swatch
        restyle()
        return shape
    }

    func setSwatch(_ swatch: AereTheme.Swatch, of shape: CAShapeLayer) {
        swatches[ObjectIdentifier(shape)] = swatch
        restyle()
    }

    override func layout() {
        super.layout()
        placeRoot()
    }

    /// (2026-12-14, review of the snapshots) AppKit gives a flipped view's backing layer y-down geometry already, so
    /// the root layer must not flip again: it did (from `contentsAreFlipped()`, which reports false here), and the
    /// rail drew every icon under its label and the loop round the wrong section. Placed again whenever the view moves.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        placeRoot()
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        placeRoot()
    }

    private func placeRoot() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.isGeometryFlipped = false
        root.frame = layer?.bounds ?? bounds
        for shape in shapes { shape.frame = root.bounds }
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }

    func restyle() {
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for shape in shapes { shape.strokeColor = swatches[ObjectIdentifier(shape)]?.cgColor(dark: dark) }
        CATransaction.commit()
    }
}

// MARK: - The rail

/// One section in the drawer's icon rail: its glyph (22 pt, drawn as a shape layer so it can ink itself in) over a
/// small label. The chosen section gets the rail's red loop (`LibraryRailView`). The accessibility value is the
/// section's number of entries (matches while searching).
final class LibraryTabButton: ScribbleDrawnButton {
    let section: LibrarySection
    private let seed: Int
    private(set) var count = 0
    let ink = InkLayerView()
    let label: NSTextField
    private(set) var glyphShape: CAShapeLayer!
    var isChosen = false {
        didSet {
            guard isChosen != oldValue else { return }
            label.font = AereTheme.nsBodyFont(size: 10.5, weight: isChosen ? .semibold : .medium)
            label.textColor = (isChosen ? AereTheme.Swatch.ink : AereTheme.Swatch.inkSecondary).nsColor
            ink.setSwatch(isChosen ? .ink : .inkSecondary, of: glyphShape)
            setAccessibilityValue("\(count)")
            needsDisplay = true
        }
    }
    private var isHovering = false { didSet { if isHovering != oldValue { needsDisplay = true } } }
    private var trackingArea: NSTrackingArea?

    static let size = NSSize(width: 80, height: 58)
    static let glyphSide: CGFloat = 22

    init(section: LibrarySection) {
        self.section = section
        let identifier = "aere.library.section.\(section.rawValue)"
        seed = AereTheme.seed(for: identifier)
        label = ScribbleLabels.body(section.title, size: 10.5, swatch: .inkSecondary, weight: .medium)
        super.init(frame: NSRect(origin: .zero, size: Self.size))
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
        label.alignment = .center
        label.wantsLayer = true
        label.setAccessibilityElement(false)
        glyphShape = ink.addShape(.inkSecondary, width: 1.7)
        addSubview(ink)
        addSubview(label)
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
    }

    /// The shortest windows leave no room for the glyph at its size with the label under it.
    var isShort: Bool { bounds.height < 52 }

    /// Where the glyph sits (the loop is drawn round it).
    var glyphRect: NSRect {
        let side = isShort ? 18 : Self.glyphSide
        return NSRect(x: (bounds.width - side) / 2, y: isShort ? 3 : 8, width: side, height: side)
    }

    override func layout() {
        super.layout()
        ink.frame = bounds
        glyphShape.path = section.glyph.path(in: glyphRect, seed: seed)
        label.frame = NSRect(x: 0, y: glyphRect.maxY + (isShort ? 3 : 6), width: bounds.width, height: 15)
    }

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
        guard (isHovering || isHighlighted) && !isChosen, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.addPath(ScribblePen.roughRoundedRect(bounds.insetBy(dx: 4, dy: 2), radius: 9, seed: seed, wobble: 0.5,
                                                 outline: false).cgPath)
        ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.35)!)
        ctx.fillPath()
    }
}

/// The drawer's left column: a slightly darker paper with a hairline on its right, the sections stacked and centred,
/// the red loop round the chosen one, and the back arrow at the bottom (`aere.library.close`).
final class LibraryRailView: FlippedDrawnView {
    let loop = InkLayerView()
    private(set) var loopShape: CAShapeLayer!
    private(set) var tabs: [LibraryTabButton] = []
    let closeButton = ScribbleIconButton(glyph: .back, identifier: "aere.library.close", label: "Close Library")
    private let seed = AereTheme.seed(for: "aere.library.rail")

    static let width: CGFloat = 84

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.library.rail", label: "Library sections")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        loopShape = loop.addShape(.accent, width: 2.2)
        closeButton.toolTip = "Close (Esc)"
        addSubview(closeButton)
        addSubview(loop)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func setTabs(_ tabs: [LibraryTabButton]) {
        self.tabs.forEach { $0.removeFromSuperview() }
        self.tabs = tabs
        for tab in tabs { addSubview(tab, positioned: .below, relativeTo: loop) }
        needsLayout = true
    }

    /// The loop's path round `tab`'s glyph, in this view's coordinates.
    func loopPath(around tab: LibraryTabButton) -> CGPath {
        let glyph = convert(tab.glyphRect, from: tab).insetBy(dx: tab.isShort ? -7 : -9, dy: tab.isShort ? -4 : -8)
        return ScribblePen.loop(in: glyph, seed: seed &+ (tab.section.rawValue.count * 7), extraTurn: 0.14).cgPath
    }

    override func layout() {
        super.layout()
        var size = LibraryTabButton.size
        var gap: CGFloat = 6
        // (PR C) Too many sections for a short window: they close up, so none sits under the back arrow.
        let room = bounds.height - 8 - 48
        if tabs.count > 0, CGFloat(tabs.count) * (size.height + gap) - gap > room {
            gap = 0
            size.height = min(size.height, floor(room / CGFloat(tabs.count)))
        }
        let total = CGFloat(tabs.count) * size.height + CGFloat(max(0, tabs.count - 1)) * gap
        var y = max(gap == 0 ? 8 : 16, (bounds.height - total) / 2 - 10)
        for tab in tabs {
            tab.frame = NSRect(x: (bounds.width - size.width) / 2, y: y, width: size.width, height: size.height)
            y += size.height + gap
        }
        closeButton.frame = NSRect(x: (bounds.width - 28) / 2, y: bounds.height - 28 - 16, width: 28, height: 28)
        loop.frame = bounds
        if let chosen = tabs.first(where: \.isChosen) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            loopShape.path = loopPath(around: chosen)
            CATransaction.commit()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        // Slightly darker paper than the pane.
        ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: dark ? 0.22 : 0.16)!)
        ctx.fill(bounds)
        let line = ScribblePen.linePoints(from: CGPoint(x: bounds.maxX - 0.5, y: 6), to: CGPoint(x: bounds.maxX - 0.5, y: bounds.maxY - 6),
                                          seed: seed, wobble: 0.3)
        ctx.addPath(ScribblePen.curve(through: line).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.hairline)
        ctx.strokePath()
    }
}

// MARK: - Small controls

/// The History filter: Everything / Tabs put away / Pages visited (`aere.library.historyFilter.<raw>`).
final class LibraryFilterControl: FlippedDrawnView {
    private(set) var buttons: [LibraryHistoryFilter: LibrarySegmentButton] = [:]
    private(set) var filter: LibraryHistoryFilter = .everything
    var onChange: ((LibraryHistoryFilter) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.library.historyFilter", label: "Show")
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        for option in LibraryHistoryFilter.allCases {
            let button = LibrarySegmentButton(title: option.title, identifier: "aere.library.historyFilter.\(option.rawValue)")
            button.target = self
            button.action = #selector(pressed(_:))
            button.isChosen = option == filter
            buttons[option] = button
            addSubview(button)
        }
        setAccessibilityValue(filter.rawValue)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func set(_ filter: LibraryHistoryFilter) {
        self.filter = filter
        for (key, button) in buttons { button.isChosen = key == filter }
        setAccessibilityValue(filter.rawValue)
    }

    @objc private func pressed(_ sender: LibrarySegmentButton) {
        guard let option = buttons.first(where: { $0.value === sender })?.key, option != filter else { return }
        set(option)
        onChange?(option)
    }

    override func layout() {
        super.layout()
        var x: CGFloat = 0
        let widths = LibraryHistoryFilter.allCases.map { buttons[$0]?.preferredWidth ?? 80 }
        let total = widths.reduce(0, +)
        let scale = total > bounds.width ? bounds.width / total : 1
        for (option, width) in zip(LibraryHistoryFilter.allCases, widths) {
            buttons[option]?.frame = NSRect(x: x, y: 0, width: floor(width * scale), height: bounds.height)
            x += floor(width * scale)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let box = bounds.insetBy(dx: 1, dy: 1)
        ctx.addPath(ScribblePen.roughRoundedRect(box, radius: 9, seed: AereTheme.seed(for: "aere.library.historyFilter"),
                                                 wobble: 0.4, outline: true).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.hairline)
        ctx.strokePath()
    }
}

/// One option of `LibraryFilterControl`: the chosen one sits on an inked chip.
final class LibrarySegmentButton: ScribbleDrawnButton {
    var isChosen = false {
        didSet {
            guard isChosen != oldValue else { return }
            setAccessibilityValue(isChosen ? "chosen" : "")
            needsDisplay = true
        }
    }
    private let text: String

    init(title text: String, identifier: String) {
        self.text = text
        super.init(frame: .zero)
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
        self.identifier = NSUserInterfaceItemIdentifier(identifier)
        setAccessibilityIdentifier(identifier)
        setAccessibilityLabel(text)
        setAccessibilityRole(.radioButton)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var textFont: NSFont { AereTheme.nsBodyFont(size: 11.5, weight: isChosen ? .semibold : .medium) }
    var preferredWidth: CGFloat { ceil((text as NSString).size(withAttributes: [.font: textFont]).width) + 24 }

    override func accessibilityPerformPress() -> Bool {
        performClick(nil)
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        if isChosen {
            ctx.addPath(ScribblePen.roughRoundedRect(bounds.insetBy(dx: 3, dy: 3), radius: 7,
                                                     seed: AereTheme.seed(for: identifier?.rawValue ?? text), wobble: 0.4,
                                                     outline: false).cgPath)
            ctx.setFillColor(AereTheme.Swatch.ink.cgColor(dark: dark))
            ctx.fillPath()
        }
        let color = isChosen ? AereTheme.Swatch.onInk.resolved(dark: dark) : AereTheme.Swatch.inkSecondary.resolved(dark: dark)
        let attributes: [NSAttributedString.Key: Any] = [.font: textFont, .foregroundColor: color]
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: CGPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2),
                                withAttributes: attributes)
    }
}

/// A quiet text link ("Open folder"): secondary ink, red and underlined while pointed at.
final class LibraryLinkButton: ScribbleDrawnButton {
    private let text: String
    private var isHovering = false { didSet { if isHovering != oldValue { needsDisplay = true } } }
    private var trackingArea: NSTrackingArea?

    init(title text: String, identifier: String) {
        self.text = text
        super.init(frame: .zero)
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
        self.identifier = NSUserInterfaceItemIdentifier(identifier)
        setAccessibilityIdentifier(identifier)
        setAccessibilityLabel(text)
        setAccessibilityRole(.link)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private var textFont: NSFont { AereTheme.nsBodyFont(size: 11.5, weight: .semibold) }
    override var intrinsicContentSize: NSSize {
        NSSize(width: ceil((text as NSString).size(withAttributes: [.font: textFont]).width) + 4, height: 18)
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
        let swatch: AereTheme.Swatch = isHovering ? .accent : .ink
        let attributes: [NSAttributedString.Key: Any] = [.font: textFont, .foregroundColor: swatch.resolved(dark: dark)]
        let size = (text as NSString).size(withAttributes: attributes)
        let origin = CGPoint(x: 2, y: (bounds.height - size.height) / 2)
        (text as NSString).draw(at: origin, withAttributes: attributes)
        let y = origin.y + size.height - 1
        ctx.addPath(ScribblePen.curve(through: ScribblePen.linePoints(from: CGPoint(x: 2, y: y), to: CGPoint(x: 2 + size.width, y: y),
                                                                      seed: AereTheme.seed(for: text), wobble: 0.25)).cgPath)
        ctx.setStrokeColor((isHovering ? AereTheme.Swatch.accent : AereTheme.Swatch.inkFaint).cgColor(dark: dark))
        ctx.setLineWidth(1.2)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }
}

// MARK: - The list

/// A scrolling list or grid of cells that builds only what is on screen. Rows may differ in height (a day heading
/// is shorter than an entry); a grid has a fixed number of columns that share the width.
final class LibraryListView: NSScrollView {
    enum Style {
        /// One cell per row, each `heights[i]` tall.
        case rows(heights: [CGFloat])
        /// `columns` cells per row, `height` tall, `spacing` apart.
        case grid(columns: Int, height: CGFloat, spacing: CGFloat)
    }

    private let content = FlippedView()
    private(set) var count = 0
    private(set) var style = Style.rows(heights: [])
    private(set) var cells: [Int: NSView] = [:]
    /// Builds the view for entry `index` (called only for entries in or near the visible area).
    var makeCell: ((Int) -> NSView)?
    /// A cell was just built (the drawer lets it rise in while its entrance runs).
    var onCellBuilt: ((NSView, Int) -> Void)?
    /// Cells built since the list was created (tests: proves only the visible ones exist).
    private(set) var builtCellCount = 0
    private var lastWidth: CGFloat = -1
    /// (Managing things) What entry `index` is, the same after every reload; nil for a heading. With `keysForEntry` it lets the
    /// keyboard in (`LibraryListKeyboard`).
    var entryID: ((Int) -> String?)?
    /// What ⌫ and Return do on entry `index`.
    var keysForEntry: ((Int) -> ItemRowKeys)?
    private(set) var keyboard: LibraryListKeyboard!
    /// Top of each row (rows style), plus the total height at the end.
    private var offsets: [CGFloat] = [0]

    /// Screens of cells kept built above and below the visible area.
    static let overscan: CGFloat = 0.5
    /// A list with a cap of its own builds every cell (the History card).
    var buildsEveryCell = false

    init(identifier: String) {
        super.init(frame: .zero)
        documentView = content
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        borderType = .noBorder
        self.identifier = NSUserInterfaceItemIdentifier(identifier)
        setAccessibilityIdentifier(identifier)
        keyboard = LibraryListKeyboard(list: self, identifier: identifier)
        content.addSubview(keyboard)
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
                                               object: contentView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit { NotificationCenter.default.removeObserver(self) }

    @objc private func scrolled() { buildVisibleCells() }

    private var width: CGFloat { max(0, contentSize.width) }

    var columns: Int {
        switch style {
        case .rows: 1
        case .grid(let columns, _, _): max(1, columns)
        }
    }

    private func gridCellWidth(spacing: CGFloat) -> CGFloat {
        max(1, floor((width - 4 - spacing * CGFloat(columns - 1)) / CGFloat(columns)))
    }

    func frame(forIndex index: Int) -> NSRect {
        switch style {
        case .rows:
            let top = offsets[min(index, offsets.count - 1)]
            let bottom = offsets[min(index + 1, offsets.count - 1)]
            return NSRect(x: 0, y: top, width: width, height: bottom - top)
        case .grid(_, let height, let spacing):
            let cellWidth = gridCellWidth(spacing: spacing)
            let column = index % columns, row = index / columns
            return NSRect(x: 2 + CGFloat(column) * (cellWidth + spacing), y: CGFloat(row) * (height + spacing), width: cellWidth,
                          height: height)
        }
    }

    /// Replaces the list's content: `count` entries in `style`. Every built cell is rebuilt (the scroll position stays
    /// unless `resetScroll`).
    func reload(count: Int, style: Style, resetScroll: Bool = false) {
        self.count = count
        self.style = style
        if case .rows(let heights) = style {
            var running: CGFloat = 0
            offsets = [0]
            for index in 0..<count {
                running += index < heights.count ? heights[index] : 56
                offsets.append(running)
            }
        }
        dropCells()
        resizeDocument()
        if resetScroll { contentView.scroll(to: .zero) }
        reflectScrolledClipView(contentView)
        keyboard.entriesDidChange()
        buildVisibleCells()
    }

    /// Rebuilds the cells in view (an entry changed).
    func refreshVisible() {
        dropCells()
        buildVisibleCells()
    }

    /// Every cell is built again, but the one whose name is being typed over: what is typed stays.
    private func dropCells() {
        let typing = cells.values.first { ($0 as? LibraryRenamableEntry)?.rename.isActive == true }
        for cell in cells.values where cell !== typing { cell.removeFromSuperview() }
        cells = [:]
        guard let typing else { return }
        if let index = typingEntryID.flatMap(index(ofEntry:)) {
            typing.frame = frame(forIndex: index)
            cells[index] = typing
        } else {
            typing.removeFromSuperview()
        }
    }

    // MARK: Entries

    /// The entry whose name is being typed over.
    private var typingEntryID: String?

    func index(ofEntry id: String) -> Int? { (0..<count).first { entryID?($0) == id } }

    /// The first entry from `index` on in steps of `step`, past headings.
    func entry(from index: Int, by step: Int) -> Int? {
        var index = index
        while index >= 0, index < count {
            if entryID?(index) != nil { return index }
            index += step
        }
        return nil
    }

    /// Scrolls entry `index` into view and builds it.
    func scrollToEntry(_ index: Int) {
        var target = frame(forIndex: index)
        // The first entry brings the heading above it along.
        if entry(from: 0, by: 1) == index { target = target.union(NSRect(x: target.minX, y: 0, width: 1, height: 1)) }
        content.scrollToVisible(target)
        buildVisibleCells()
    }

    /// Types over the name of the entry `id` in its place. `done` gets nil for Escape. The keyboard then goes to the entry.
    func beginRename(_ id: String, name: String, _ done: @escaping (String?) -> Void) {
        guard let index = index(ofEntry: id) else { return }
        scrollToEntry(index)
        guard let cell = cells[index] as? LibraryRenamableEntry, !cell.rename.isActive else { return }
        typingEntryID = id
        cell.beginRename(name) { [weak self] typed in
            let goesToEntry = self?.typingEntryID == id
            self?.typingEntryID = nil
            done(typed)
            guard goesToEntry else { return }
            // A turn later: a click or Tab that ended it has put the keyboard where it goes by then.
            DispatchQueue.main.async {
                guard let self, let window = self.window, window.firstResponder === window, let index = self.index(ofEntry: id) else { return }
                self.keyboard.focus(on: index)
            }
        }
    }

    /// What is being typed is kept (another section, the drawer closes).
    func endRename() {
        typingEntryID = nil
        for cell in cells.values { (cell as? LibraryRenamableEntry)?.rename.end(commit: true) }
    }

    private var documentHeight: CGFloat {
        switch style {
        case .rows: return offsets.last ?? 0
        case .grid(_, let height, let spacing):
            let rows = (count + columns - 1) / columns
            return rows == 0 ? 0 : CGFloat(rows) * (height + spacing) - spacing
        }
    }

    private func resizeDocument() {
        content.frame = NSRect(x: 0, y: 0, width: width, height: max(documentHeight + 6, contentSize.height))
    }

    override func layout() {
        super.layout()
        if abs(width - lastWidth) > 0.5 {
            lastWidth = width
            resizeDocument()
            dropCells()
        }
        buildVisibleCells()
    }

    /// Indices whose cells should exist: the visible rows plus half a screen each side.
    var wantedRange: Range<Int> {
        guard count > 0 else { return 0..<0 }
        if buildsEveryCell { return 0..<count }
        let visible = contentView.bounds
        let margin = visible.height * Self.overscan
        let top = visible.minY - margin, bottom = visible.maxY + margin
        switch style {
        case .rows:
            // First row whose bottom is below `top`, last row whose top is above `bottom`.
            var lo = 0, hi = count
            while lo < hi {
                let mid = (lo + hi) / 2
                if offsets[mid + 1] <= top { lo = mid + 1 } else { hi = mid }
            }
            var end = lo
            while end < count, offsets[end] < bottom { end += 1 }
            return lo..<max(lo, end)
        case .grid(_, let height, let spacing):
            let step = height + spacing
            let first = max(0, Int(floor(top / step)))
            let last = min((count + columns - 1) / columns - 1, Int(ceil(bottom / step)))
            guard last >= first else { return 0..<0 }
            return (first * columns)..<min(count, (last + 1) * columns)
        }
    }

    private func buildVisibleCells() {
        guard let makeCell, width > 0 else { return }
        let wanted = wantedRange
        for (index, cell) in cells where !wanted.contains(index) && (cell as? LibraryRenamableEntry)?.rename.isActive != true {
            cell.removeFromSuperview()
            cells[index] = nil
        }
        for index in wanted where cells[index] == nil {
            let cell = makeCell(index)
            cell.frame = frame(forIndex: index)
            content.addSubview(cell)
            cells[index] = cell
            builtCellCount += 1
            onCellBuilt?(cell, index)
        }
        keyboard.cellsDidChange()
    }

    /// The built cells, top to bottom (the drawer's row motion).
    var cellsInOrder: [NSView] { cells.keys.sorted().compactMap { cells[$0] } }
}

// MARK: - Small pictures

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

/// One entry in a list section: a leading picture, a title, a detail line, an accessory on the right, and up to three
/// icon buttons. Pressing anywhere but a button runs the row's main action (open). (2026-12-14, Library drawer) A row
/// can also carry a red progress line (a running download), a quiet pill shown while pointed at (History's Restore),
/// a right-click menu, and a file to drag out to Finder; an inert row (a running download) has no main action.
class LibraryRowView: PressableRowView, NSDraggingSource, LibraryRenamableEntry {
    struct ButtonSpec {
        var glyph: ScribbleGlyph
        var identifier: String
        var label: String
        /// See `ScribbleDrawnButton.removesAtOnce`.
        var removesAtOnce = false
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

    /// 0…1: a red line along the bottom (a running download); nil: none.
    var progressLine: Double? { didSet { if progressLine != oldValue { needsDisplay = true } } }
    /// No main action: no hover face, the press does nothing (a running download).
    var isInert = false
    /// What a right-click shows.
    var contextMenu: (() -> NSMenu?)?
    let rename = SidebarRowRename()
    /// A file a drag carries out of the row (to Finder, the Desktop, another app).
    var dragFileURL: URL?
    /// A pill shown only while the row is pointed at (and always to VoiceOver).
    private(set) var pill: ScribbleNSButton?
    private var mouseDownPoint: NSPoint?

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
        titleLabel.lineBreakMode = .byTruncatingMiddle
        detailLabel.lineBreakMode = .byTruncatingTail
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
            button.removesAtOnce = spec.removesAtOnce
            actions[ObjectIdentifier(button)] = spec.action
            buttons.append(button)
            addSubview(button)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Adds the hover pill (`identifier`, `title`) that runs `action`.
    func setPill(_ title: String, identifier: String, action: @escaping () -> Void) {
        let button = ScribbleNSButton.make(title, identifier: identifier, target: self, action: #selector(pillPressed(_:)))
        button.titleSize = 11.5
        button.alphaValue = 0
        actions[ObjectIdentifier(button)] = action
        pill = button
        addSubview(button)
    }

    @objc private func buttonPressed(_ sender: NSButton) { actions[ObjectIdentifier(sender)]?() }
    @objc private func pillPressed(_ sender: NSButton) { actions[ObjectIdentifier(sender)]?() }

    /// The labels and pictures never take the click: anywhere but a button is the row itself.
    override func passesClick(to view: NSView) -> Bool { buttons.contains { view === $0 } || view === pill || rename.takes(view) }

    override func activate(byPointer pointer: Bool) {
        guard !isInert, !rename.isActive else { return }
        onPrimary?()
    }

    func beginRename(_ name: String, _ done: @escaping (String?) -> Void) {
        rename.begin(on: self, name: name, placeholder: "Name", covering: [titleLabel, detailLabel], done)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        rename.rowWillMove(to: newWindow)
    }

    override func refreshHoverForCapture() {
        super.refreshHoverForCapture()
        pill?.alphaValue = isHovering ? 1 : 0
    }

    override func menu(for event: NSEvent) -> NSMenu? { contextMenu?() ?? super.menu(for: event) }

    // MARK: Drag out

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint, let file = dragFileURL else { return super.mouseDragged(with: event) }
        let point = convert(event.locationInWindow, from: nil)
        guard hypot(point.x - start.x, point.y - start.y) > 4 else { return }
        mouseDownPoint = nil
        beginFileDrag(file, event: event)
    }

    /// Starts dragging `file` out of the row (a real drag from `mouseDragged`, or a test's event).
    @discardableResult
    func beginFileDrag(_ file: URL, event: NSEvent) -> NSDraggingSession? {
        return beginDraggingSession(with: [fileDraggingItem(file)], event: event, source: self)
    }

    /// What a drag out of the row carries: the file itself (Finder copies it), with its icon over the file-type tag.
    /// (Tests check this; a real drag session in the test host waits for a mouse-up that never comes.)
    func fileDraggingItem(_ file: URL) -> NSDraggingItem {
        let item = NSDraggingItem(pasteboardWriter: file as NSURL)
        let frame = leading?.frame ?? bounds
        let image = NSWorkspace.shared.icon(forFile: file.path)
        image.size = NSSize(width: 36, height: 36)
        item.setDraggingFrame(NSRect(x: frame.midX - 18, y: frame.midY - 18, width: 36, height: 36), contents: image)
        return item
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy] : [.copy, .generic]
    }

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
            accessory.frame = NSRect(x: textRight - width, y: (bounds.height - 16) / 2, width: width, height: 16)
            textRight -= width + 8
        }
        if let pill {
            let size = pill.intrinsicContentSize
            let height = min(size.height, bounds.height - 8)
            pill.frame = NSRect(x: right - 4 - size.width, y: (bounds.height - height) / 2, width: size.width, height: height)
        }
        let width = max(0, textRight - left)
        titleLabel.frame = NSRect(x: left, y: bounds.height / 2 - 18, width: width, height: 18)
        detailLabel.frame = NSRect(x: left, y: bounds.height / 2 + 2, width: width, height: 16)
        rename.box?.frame = NSRect(x: left - 4, y: (bounds.height - 28) / 2, width: width + 8, height: 28)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: identifier?.rawValue ?? "libraryRow")
        if isHovering && !isInert {
            let face = ScribblePen.roughRoundedRect(bounds.insetBy(dx: 2, dy: 2), radius: 8, seed: seed, wobble: 0.5, outline: false).cgPath
            ctx.addPath(face)
            ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.35)!)
            ctx.fillPath()
        }
        if let progress = progressLine {
            let left = titleLabel.frame.minX, right = max(left + 1, bounds.width - 12)
            let y = bounds.height - 5
            let track = ScribblePen.linePoints(from: CGPoint(x: left, y: y), to: CGPoint(x: right, y: y), seed: seed, wobble: 0.25)
            ctx.addPath(ScribblePen.curve(through: track).cgPath)
            ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
            ctx.setLineWidth(1.4)
            ctx.setLineCap(.round)
            ctx.strokePath()
            let fraction = max(0, min(1, progress))
            if fraction > 0.005 {
                let ink = ScribblePen.linePoints(from: CGPoint(x: left, y: y), to: CGPoint(x: left + (right - left) * fraction, y: y),
                                                 seed: seed &+ 3, wobble: 0.25)
                ctx.addPath(ScribblePen.curve(through: ink).cgPath)
                ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
                ctx.setLineWidth(2.2)
                ctx.strokePath()
            }
        }
    }
}

/// A day or group heading between rows ("Today", "Tabs you put away · kept 30 days").
final class LibraryHeaderCell: FlippedView {
    let label: NSTextField
    static let height: CGFloat = 30

    init(title: String, identifier: String) {
        label = ScribbleLabels.body(title.uppercased(), size: 10.5, swatch: .inkSecondary, weight: .bold)
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: title)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: 8, y: bounds.height - 20, width: bounds.width - 16, height: 15)
    }
}

/// A downloaded file's tag: a small page with a folded corner and the file's extension on it.
final class FileTypeTagView: ScribbleDrawnView {
    let text: String
    private let seed: Int

    init(fileName: String, seed: Int) {
        text = LibraryFormat.fileTag(fileName)
        self.seed = seed
        super.init(frame: NSRect(x: 0, y: 0, width: 30, height: 36))
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let page = bounds.insetBy(dx: 2, dy: 1.5)
        let fold: CGFloat = 8
        var outline = Path()
        let corners = [CGPoint(x: page.minX, y: page.minY), CGPoint(x: page.maxX - fold, y: page.minY),
                       CGPoint(x: page.maxX, y: page.minY + fold), CGPoint(x: page.maxX, y: page.maxY),
                       CGPoint(x: page.minX, y: page.maxY), CGPoint(x: page.minX, y: page.minY)]
        for (i, (a, b)) in zip(corners, corners.dropFirst()).enumerated() {
            ScribblePen.addCurve(&outline, through: ScribblePen.linePoints(from: a, to: b, seed: seed &+ i, wobble: 0.25, step: 3))
        }
        ctx.addPath(outline.cgPath)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(outline.cgPath)
        var dog = Path()
        dog.move(to: CGPoint(x: page.maxX - fold, y: page.minY))
        dog.addLine(to: CGPoint(x: page.maxX - fold, y: page.minY + fold))
        dog.addLine(to: CGPoint(x: page.maxX, y: page.minY + fold))
        ctx.addPath(dog.cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(1.3)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        let font = AereTheme.nsBodyFont(size: text.count > 3 ? 7 : 8, weight: .heavy)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: AereTheme.Swatch.accent.resolved(dark: dark)]
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: CGPoint(x: page.midX - size.width / 2, y: page.maxY - size.height - 4), withAttributes: attributes)
    }
}

/// A page's icon (or its first letter in a hand-drawn box, or a glyph), with a tiny archive box at its corner for a
/// tab put away.
final class LibraryFaviconView: ScribbleDrawnView {
    private let image: NSImage?
    private let letter: String
    private let glyph: ScribbleGlyph?
    let archived: Bool
    private let seed: Int

    init(image: NSImage?, title: String, glyph: ScribbleGlyph? = nil, archived: Bool, seed: Int) {
        self.image = image
        letter = title.trimmingCharacters(in: .whitespacesAndNewlines).first.map { String($0).uppercased() } ?? "•"
        self.glyph = glyph
        self.archived = archived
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
        let box = NSRect(x: 2, y: 2, width: 22, height: 22)
        if let image {
            image.draw(in: box.insetBy(dx: 2, dy: 2), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                       hints: [.interpolation: NSImageInterpolation.high.rawValue])
        } else if let glyph {
            ctx.addPath(glyph.path(in: box, seed: seed))
            ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
            ctx.setLineWidth(1.5)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.strokePath()
        } else {
            ScribbleCardPainter.drawCard(ctx, rect: box.insetBy(dx: 1, dy: 1), seed: seed, dark: dark, radius: 6, offset: 0,
                                         face: .card, lineWidth: AereTheme.hairline, wobble: 0.4)
            let attributes: [NSAttributedString.Key: Any] = [.font: AereTheme.nsBodyFont(size: 11, weight: .bold),
                                                             .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark)]
            let size = (letter as NSString).size(withAttributes: attributes)
            (letter as NSString).draw(at: CGPoint(x: box.midX - size.width / 2, y: box.midY - size.height / 2), withAttributes: attributes)
        }
        guard archived else { return }
        let badge = NSRect(x: bounds.maxX - 13, y: bounds.maxY - 13, width: 13, height: 13)
        ctx.addPath(ScribblePen.roughRoundedRect(badge, radius: 4, seed: seed &+ 9, wobble: 0.2, outline: false).cgPath)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(ScribbleGlyph.archive.path(in: badge.insetBy(dx: -1, dy: -1), seed: seed &+ 11))
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(1.1)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }
}

/// A Note as a small card: its title in bold, its first line, and "Space · date". A × on the card deletes it, with Undo.
final class LibraryNoteCardCell: PressableRowView {
    let titleLabel: NSTextField
    let snippetLabel: NSTextField
    let metaLabel: NSTextField
    let deleteButton: ScribbleIconButton
    var onPrimary: (() -> Void)?
    var onDelete: (() -> Void)?
    /// What a right-click shows.
    var contextMenu: (() -> NSMenu?)?

    static let height: CGFloat = 86

    init(identifier: String, title: String, snippet: String, meta: String, deleteIdentifier: String, deleteLabel: String) {
        titleLabel = ScribbleLabels.body(title, size: 13.5, swatch: .ink, weight: .bold)
        snippetLabel = ScribbleLabels.body(snippet, size: 11.5)
        metaLabel = ScribbleLabels.body(meta, size: 10.5, swatch: .inkSecondary, weight: .medium)
        deleteButton = ScribbleIconButton(glyph: .close, identifier: deleteIdentifier, label: deleteLabel)
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: title)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityValue(meta)
        setAccessibilityHelp("Open")
        toolTip = title
        [titleLabel, snippetLabel, metaLabel].forEach { $0.lineBreakMode = .byTruncatingTail }
        deleteButton.target = self
        deleteButton.action = #selector(deletePressed)
        deleteButton.removesAtOnce = true
        [titleLabel, snippetLabel, metaLabel, deleteButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func deletePressed() { onDelete?() }
    override func passesClick(to view: NSView) -> Bool { view === deleteButton }
    override func activate(byPointer pointer: Bool) { onPrimary?() }
    override func menu(for event: NSEvent) -> NSMenu? { contextMenu?() ?? super.menu(for: event) }

    override func layout() {
        super.layout()
        let card = bounds.insetBy(dx: 4, dy: 4)
        deleteButton.frame = NSRect(x: card.maxX - 32, y: card.minY + 4, width: 28, height: 28)
        titleLabel.frame = NSRect(x: card.minX + 14, y: card.minY + 10, width: card.width - 28 - 30, height: 18)
        snippetLabel.frame = NSRect(x: card.minX + 14, y: card.minY + 31, width: card.width - 28, height: 16)
        metaLabel.frame = NSRect(x: card.minX + 14, y: card.maxY - 24, width: card.width - 28, height: 15)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: identifier?.rawValue ?? "noteCard")
        let card = bounds.insetBy(dx: 4, dy: 4)
        let face = NSRect(x: card.minX, y: card.minY, width: card.width - 3, height: card.height - 3)
        ScribbleCardPainter.drawCard(ctx, rect: face, seed: seed, dark: dark, radius: 9, offset: isHovering ? 3 : 0, face: .card,
                                     lineWidth: AereTheme.hairline * 1.2, wobble: 0.45)
    }
}

/// A Sketchbook as a tile: its drawing small, its name and "Space · date". A × on the tile deletes it, with Undo.
final class LibrarySketchTile: PressableRowView, LibraryRenamableEntry {
    let thumb: EaselThumbView
    let titleLabel: NSTextField
    let metaLabel: NSTextField
    let deleteButton: ScribbleIconButton
    var onPrimary: (() -> Void)?
    var onDelete: (() -> Void)?
    /// What a right-click shows.
    var contextMenu: (() -> NSMenu?)?
    let rename = SidebarRowRename()

    static let height: CGFloat = 150

    init(identifier: String, title: String, meta: String, seed: Int, deleteIdentifier: String, deleteLabel: String) {
        thumb = EaselThumbView(seed: seed)
        titleLabel = ScribbleLabels.body(title, size: 12.5, swatch: .ink, weight: .semibold)
        metaLabel = ScribbleLabels.body(meta, size: 10.5, swatch: .inkSecondary, weight: .medium)
        deleteButton = ScribbleIconButton(glyph: .close, identifier: deleteIdentifier, label: deleteLabel)
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: title)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityValue(meta)
        toolTip = title
        [titleLabel, metaLabel].forEach { $0.lineBreakMode = .byTruncatingTail }
        deleteButton.target = self
        deleteButton.action = #selector(deletePressed)
        deleteButton.removesAtOnce = true
        [thumb, titleLabel, metaLabel, deleteButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func deletePressed() { onDelete?() }
    override func passesClick(to view: NSView) -> Bool { view === deleteButton || rename.takes(view) }
    override func activate(byPointer pointer: Bool) { if !rename.isActive { onPrimary?() } }
    override func menu(for event: NSEvent) -> NSMenu? { contextMenu?() ?? super.menu(for: event) }

    func beginRename(_ name: String, _ done: @escaping (String?) -> Void) {
        rename.begin(on: self, name: name, placeholder: "Name", covering: [titleLabel, metaLabel], done)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        rename.rowWillMove(to: newWindow)
    }

    override func layout() {
        super.layout()
        thumb.frame = NSRect(x: 4, y: 4, width: bounds.width - 8, height: bounds.height - 52)
        deleteButton.frame = NSRect(x: bounds.width - 36, y: 8, width: 28, height: 28)
        titleLabel.frame = NSRect(x: 8, y: thumb.frame.maxY + 6, width: bounds.width - 16, height: 17)
        metaLabel.frame = NSRect(x: 8, y: thumb.frame.maxY + 24, width: bounds.width - 16, height: 15)
        rename.box?.frame = NSRect(x: 4, y: thumb.frame.maxY + 6, width: bounds.width - 8, height: 28)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isHovering, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let shape = ScribblePen.roughRoundedRect(bounds.insetBy(dx: 1, dy: 1), radius: 9,
                                                 seed: AereTheme.seed(for: identifier?.rawValue ?? "sketchTile"),
                                                 wobble: 0.5, outline: false).cgPath
        ctx.addPath(shape)
        ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.3)!)
        ctx.fillPath()
    }
}

/// One capture in the grid: its thumbnail and its title or date. A press selects it (the detail pane shows it larger).
final class LibraryCaptureCell: PressableRowView, LibraryRenamableEntry {
    let picture: LibraryPictureView
    private let caption: NSTextField
    var isSelected = false { didSet { needsDisplay = true } }
    var onSelect: (() -> Void)?
    /// What a right-click shows.
    var contextMenu: (() -> NSMenu?)?
    let rename = SidebarRowRename()

    static let height: CGFloat = 104

    init(record: CaptureRecord) {
        let identifier = "aere.libraryRow.captures.\(record.id.uuidString)"
        picture = LibraryPictureView(seed: AereTheme.seed(for: identifier))
        caption = ScribbleLabels.body(record.title.isEmpty ? LibraryFormat.date(record.date) : record.title, size: 10.5,
                                      swatch: .inkSecondary, weight: .medium)
        caption.lineBreakMode = .byTruncatingTail
        super.init(frame: NSRect(x: 0, y: 0, width: 124, height: Self.height))
        ScribbleLabels.identify(self, identifier, label: record.title.isEmpty ? "Capture" : record.title)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityValue("\(record.pixelWidth) × \(record.pixelHeight) px")
        toolTip = "\(record.title.isEmpty ? "Capture" : record.title)\n\(LibraryFormat.date(record.date))"
        addSubview(picture)
        addSubview(caption)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func passesClick(to view: NSView) -> Bool { rename.takes(view) }
    override func activate(byPointer pointer: Bool) { if !rename.isActive { onSelect?() } }
    override func menu(for event: NSEvent) -> NSMenu? { contextMenu?() ?? super.menu(for: event) }

    func beginRename(_ name: String, _ done: @escaping (String?) -> Void) {
        rename.begin(on: self, name: name, placeholder: "Name", covering: [caption], done)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        rename.rowWillMove(to: newWindow)
    }

    override func layout() {
        super.layout()
        picture.frame = NSRect(x: 4, y: 4, width: bounds.width - 8, height: bounds.height - 32)
        caption.frame = NSRect(x: 6, y: bounds.height - 24, width: bounds.width - 12, height: 16)
        rename.box?.frame = NSRect(x: 2, y: bounds.height - 30, width: bounds.width - 4, height: 28)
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
        if let cached = previews[key] { return cached }
        if previews.count >= Self.previewLimit { previews.removeAll(keepingCapacity: true) }
        let built = EaselPreview(document())
        previews[key] = built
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

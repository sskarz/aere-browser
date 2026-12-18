//
//  SplitContainerView.swift
//  Aere Browser
//
//  Split View (M5): 2–4 tabs side by side inside the page card. Each pane is a slim header (title, close)
//  over a `TabPaneView` that hosts the tab's live WKWebView — panes are kept per tab, so swapping or
//  resizing moves views around without reparenting, and entering or leaving a split only reparents (no
//  reload). Dividers drag with plain mouseDown/mouseDragged/mouseUp and keep every pane ≥ 180 pt wide.
//
//  The focused pane (the window's selected tab) carries the one red accent: a cursor-red underline under
//  its title. ⌘L, ⌘F, zoom and reload act on it. Its header also holds the swap and unsplit buttons.
//
//  Ids: aere.splitContainer, aere.splitPane.<i> (value "focused" on the focused one), aere.splitDivider.<i>
//  (between pane i and i+1), aere.splitClosePaneButton.<i>, aere.splitSwapButton, aere.splitUnsplitButton.
//
//  (M15a) Three layouts: side by side (M5), stacked (dividers drag up / down, panes ≥ 120 pt tall) and a 2 × 2 grid
//  (aere.splitDivider.column / .row; a third pane spans the bottom row). The container's accessibility value is
//  the layout ("horizontal", "vertical", "grid"); aere.splitLayoutButton in the focused header cycles it, and a
//  right-click on a header opens the split's menu (layouts, swap, unsplit).
//

import AppKit
import SwiftUI

final class SplitContainerView: FlippedDrawnView {
    struct Layout {
        var tabs: [BrowserTabHandle]
        /// Pane sizes along the layout's axis as fractions (same count as `tabs`): widths side by side, heights
        /// stacked (unused by the grid).
        var fractions: [Double]
        var focusedIndex: Int
        /// (M15a) Side by side, stacked or a 2 × 2 grid.
        var kind: SplitLayout = .horizontal
        /// (M15a) The grid's left column width and top row height (fractions).
        var gridFractions: [Double] = [0.5, 0.5]
    }

    var onFocusPane: ((Int) -> Void)?
    var onClosePane: ((Int) -> Void)?
    var onSwap: (() -> Void)?
    var onUnsplit: (() -> Void)?
    /// (M15a) The focused header's layout button (cycles side by side → stacked → grid).
    var onCycleLayout: (() -> Void)?
    /// (M15a) The split's context menu (right-click a pane header), for the pane at that index.
    var menuProvider: ((Int) -> NSMenu?)?
    /// The pane sizes after a divider drag ends (to persist).
    var onFractionsChanged: (([Double]) -> Void)?
    /// (M15a) The grid's column / row split after a divider drag ends (to persist).
    var onGridFractionsChanged: ((Double, Double) -> Void)?
    var paneReload: ((BrowserTabHandle) -> Void)? { didSet { panes.forEach { $0.content.onReloadAfterCrash = paneReload } } }
    var paneRetry: ((BrowserTabHandle) -> Void)? { didSet { panes.forEach { $0.content.onRetryNavigation = paneRetry } } }

    private(set) var panes: [SplitPaneView] = []
    private(set) var dividers: [SplitDividerView] = []
    private(set) var fractions: [Double] = []
    private(set) var focusedIndex = 0
    /// (M15a) The arrangement shown (the container's accessibility value is its raw value).
    private(set) var kind: SplitLayout = .horizontal
    /// (M15a) The grid's left column width and top row height (fractions of the room for panes).
    private(set) var gridFractions: [Double] = [0.5, 0.5]
    let swapButton = ScribbleIconButton(glyph: .swap, identifier: "aere.splitSwapButton", label: "Swap Panes")
    let unsplitButton = ScribbleIconButton(glyph: .unsplit, identifier: "aere.splitUnsplitButton", label: "Unsplit")
    let layoutButton = ScribbleIconButton(glyph: .splitLayout, identifier: "aere.splitLayoutButton", label: "Split Layout")

    static let minPaneWidth: CGFloat = 180
    /// (M15a) Stacked and grid panes stay at least this tall (a header and some page).
    static let minPaneHeight: CGFloat = 120
    static let dividerWidth: CGFloat = 8

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.splitContainer", label: "Split View")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityValue(kind.rawValue)
        swapButton.target = self
        swapButton.action = #selector(swapClicked)
        swapButton.toolTip = "Swap with the next pane"
        unsplitButton.target = self
        unsplitButton.action = #selector(unsplitClicked)
        unsplitButton.toolTip = "Unsplit (⌃⇧−)"
        layoutButton.target = self
        layoutButton.action = #selector(layoutClicked)
        layoutButton.toolTip = "Layout: side by side, stacked or grid"
        for button in [swapButton, unsplitButton, layoutButton] { button.lineWidth = 1.4 }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isOpaque: Bool { true }

    /// Shows the layout. Panes are matched to tabs by identity: a tab that stays in the split keeps its pane
    /// (and its web view never moves); new tabs get new panes; panes of departed tabs release their view.
    /// (M15a) Changing the arrangement only moves the panes: no web view is reparented.
    func apply(_ layout: Layout) {
        var existing: [ObjectIdentifier: SplitPaneView] = [:]
        for pane in panes { if let tab = pane.tab { existing[ObjectIdentifier(tab)] = pane } }
        var next: [SplitPaneView] = []
        for tab in layout.tabs {
            if let pane = existing.removeValue(forKey: ObjectIdentifier(tab)) {
                next.append(pane)
            } else {
                next.append(makePane())
            }
        }
        // Release first, then attach: a web view must leave its old pane before a new one takes it.
        for pane in existing.values {
            pane.unbind()
            pane.removeFromSuperview()
        }
        panes = next
        for (index, pane) in panes.enumerated() {
            pane.index = index
            if pane.superview !== self { addSubview(pane) }
        }
        kind = layout.kind
        setAccessibilityValue(kind.rawValue)
        syncDividers()

        fractions = layout.fractions.count == panes.count ? layout.fractions
            : Array(repeating: 1 / Double(max(1, panes.count)), count: panes.count)
        gridFractions = layout.gridFractions.count == 2 ? layout.gridFractions : [0.5, 0.5]
        // (2026-12-17, no pop-in) The panes have their frames before a page goes in: a web view put into a new pane
        // while it was still zero-sized was resized from nothing to its full size, and WebKit drew one frame with no text.
        needsLayout = true
        layoutSubtreeIfNeeded()
        for (pane, tab) in zip(next, layout.tabs) where pane.tab !== tab { pane.bind(to: tab) }
        setFocused(layout.focusedIndex)
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    /// (M15a) The dividers the arrangement needs: one between each pair of panes along the axis (ids
    /// `aere.splitDivider.<i>`), or for the grid one between the columns (`aere.splitDivider.column`) and, with a
    /// second row, one between the rows (`aere.splitDivider.row`).
    private func syncDividers() {
        var roles: [SplitDividerView.Role] = []
        switch kind {
        case .horizontal, .vertical:
            roles = (0..<max(0, panes.count - 1)).map { .between($0) }
        case .grid:
            if panes.count > 1 { roles.append(.column) }
            if panes.count > 2 { roles.append(.row) }
        }
        let axis: SplitDividerView.Axis = kind == .vertical ? .horizontalBar : .verticalBar
        while dividers.count < roles.count {
            let divider = SplitDividerView()
            divider.onDrag = { [weak self, weak divider] delta in
                guard let self, let divider else { return }
                self.dragDivider(divider.role, by: delta)
            }
            divider.onDragEnded = { [weak self] in self?.dividerDragEnded() }
            dividers.append(divider)
            addSubview(divider)
        }
        while dividers.count > roles.count { dividers.removeLast().removeFromSuperview() }
        for (divider, role) in zip(dividers, roles) {
            divider.role = role
            switch role {
            case .between: divider.axis = axis
            case .column: divider.axis = .verticalBar
            case .row: divider.axis = .horizontalBar
            }
        }
        // The row divider is drawn over the column divider where they cross.
        if let row = dividers.first(where: { $0.role == .row }) { addSubview(row, positioned: .above, relativeTo: nil) }
    }

    /// Releases every pane's web view (leaving the split).
    func clear() {
        for pane in panes {
            pane.unbind()
            pane.removeFromSuperview()
        }
        panes = []
        dividers.forEach { $0.removeFromSuperview() }
        dividers = []
    }

    func setFocused(_ index: Int) {
        focusedIndex = panes.isEmpty ? 0 : min(max(0, index), panes.count - 1)
        for (i, pane) in panes.enumerated() { pane.isFocused = i == focusedIndex }
        if panes.indices.contains(focusedIndex) {
            panes[focusedIndex].header.adopt([swapButton, unsplitButton, layoutButton])
        }
    }

    /// The pane under a point in window coordinates (focus follows clicks into a pane).
    func paneIndex(atWindowPoint point: NSPoint) -> Int? {
        let local = convert(point, from: nil)
        return panes.firstIndex { $0.frame.contains(local) }
    }

    private func makePane() -> SplitPaneView {
        let pane = SplitPaneView()
        pane.content.onReloadAfterCrash = paneReload
        pane.content.onRetryNavigation = paneRetry
        pane.onFocus = { [weak self, weak pane] in
            guard let self, let pane else { return }
            self.onFocusPane?(pane.index)
        }
        pane.onClose = { [weak self, weak pane] in
            guard let self, let pane else { return }
            self.onClosePane?(pane.index)
        }
        pane.header.menuProvider = { [weak self, weak pane] in
            guard let self, let pane else { return nil }
            return self.menuProvider?(pane.index)
        }
        return pane
    }

    @objc private func swapClicked() { onSwap?() }
    @objc private func unsplitClicked() { onUnsplit?() }
    @objc private func layoutClicked() { onCycleLayout?() }

    // MARK: Layout

    /// The length the panes share along the layout's axis (width side by side, height stacked).
    private var axisLength: CGFloat { kind == .vertical ? bounds.height : bounds.width }
    private var axisMinimum: CGFloat { kind == .vertical ? Self.minPaneHeight : Self.minPaneWidth }

    /// Pane sizes along the axis for the current fractions, each at least the minimum (or an equal share when the
    /// card is too small for that). Side by side these are the widths.
    func paneLengths() -> [CGFloat] {
        let count = panes.count
        guard count > 0 else { return [] }
        let available = max(0, axisLength - Self.dividerWidth * CGFloat(count - 1))
        let minimum = swipeAligned(min(axisMinimum, available / CGFloat(count)))
        // (#1760) Whole points, so every pane's web view keeps WebKit's back / forward swipe snapshots.
        var lengths = fractions.map { swipeAligned(CGFloat($0) * available) }
        // Clamp: take what small panes lack from the largest ones.
        for _ in 0..<count {
            guard let small = lengths.indices.first(where: { lengths[$0] < minimum - 0.5 }) else { break }
            let lack = minimum - lengths[small]
            lengths[small] = minimum
            if let largest = lengths.indices.max(by: { lengths[$0] < lengths[$1] }) { lengths[largest] -= lack }
        }
        return lengths
    }

    /// Side by side: the pane widths (M5's name; stacked it returns the heights).
    func paneWidths() -> [CGFloat] { paneLengths() }

    /// (M15a) The grid's geometry: the left column's width and the top row's height, clamped so every pane keeps
    /// its minimum size; `rows` is 1 for two panes, else 2.
    func gridGeometry() -> (columnWidth: CGFloat, rowHeight: CGFloat, rows: Int) {
        let d = Self.dividerWidth
        let rows = panes.count > 2 ? 2 : 1
        let width = max(0, bounds.width - d)
        let height = rows == 2 ? max(0, bounds.height - d) : bounds.height
        let minW = min(Self.minPaneWidth, width / 2), minH = min(Self.minPaneHeight, height / 2)
        let column = swipeAligned(min(max(CGFloat(gridFractions[0]) * width, minW), width - minW))
        let row = rows == 2 ? swipeAligned(min(max(CGFloat(gridFractions[1]) * height, minH), height - minH)) : height
        return (column, row, rows)
    }

    override func layout() {
        super.layout()
        let d = Self.dividerWidth
        switch kind {
        case .horizontal, .vertical:
            let lengths = paneLengths()
            let vertical = kind == .vertical
            var offset: CGFloat = 0
            for (index, pane) in panes.enumerated() {
                let length = index == panes.count - 1 ? max(0, axisLength - offset) : lengths[index]
                pane.frame = vertical ? NSRect(x: 0, y: offset, width: bounds.width, height: length)
                    : NSRect(x: offset, y: 0, width: length, height: bounds.height)
                offset += length
                if index < dividers.count {
                    dividers[index].frame = vertical ? NSRect(x: 0, y: offset, width: bounds.width, height: d)
                        : NSRect(x: offset, y: 0, width: d, height: bounds.height)
                    offset += d
                }
            }
        case .grid:
            let (column, row, rows) = gridGeometry()
            let rightWidth = max(0, bounds.width - column - d)
            let bottomHeight = max(0, bounds.height - row - d)
            for (index, pane) in panes.enumerated() {
                let r = index / 2, c = index % 2
                let spans = panes.count == 3 && index == 2
                let x: CGFloat = c == 0 ? 0 : column + d
                let width = spans ? bounds.width : (c == 0 ? column : rightWidth)
                let y: CGFloat = r == 0 ? 0 : row + d
                let height = rows == 1 ? bounds.height : (r == 0 ? row : bottomHeight)
                pane.frame = NSRect(x: x, y: y, width: width, height: height)
            }
            for divider in dividers {
                switch divider.role {
                case .column:
                    divider.frame = NSRect(x: column, y: 0, width: d, height: panes.count == 3 ? row : bounds.height)
                case .row:
                    divider.frame = NSRect(x: 0, y: row, width: bounds.width, height: d)
                case .between:
                    break
                }
            }
        }
    }

    private func dragDivider(_ role: SplitDividerView.Role, by delta: CGFloat) {
        switch role {
        case .between(let index):
            guard panes.indices.contains(index + 1) else { return }
            let available = max(1, axisLength - Self.dividerWidth * CGFloat(panes.count - 1))
            var lengths = paneLengths()
            let pair = lengths[index] + lengths[index + 1]
            let minimum = min(axisMinimum, pair / 2)
            let first = min(max(minimum, lengths[index] + delta), pair - minimum)
            lengths[index] = first
            lengths[index + 1] = pair - first
            fractions = lengths.map { Double($0 / available) }
        case .column, .row:
            let (column, row, _) = gridGeometry()
            let d = Self.dividerWidth
            if role == .column {
                let width = max(1, bounds.width - d)
                gridFractions[0] = Double((column + delta) / width)
            } else {
                let height = max(1, bounds.height - d)
                gridFractions[1] = Double((row + delta) / height)
            }
            // Keep the stored value where the clamped geometry puts it (no dead zone past the minimum).
            let clamped = gridGeometry()
            gridFractions = [Double(clamped.columnWidth / max(1, bounds.width - d)),
                             panes.count > 2 ? Double(clamped.rowHeight / max(1, bounds.height - d)) : gridFractions[1]]
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    private func dividerDragEnded() {
        if kind == .grid {
            onGridFractionsChanged?(gridFractions[0], gridFractions[1])
        } else {
            onFractionsChanged?(fractions)
        }
    }

    /// (M17 pass 2) The card colour between the panes is the layer's background on screen (no page-sized bitmap,
    /// which this view kept even while hidden); `draw(_:)` paints the same for `cacheDisplay` (snapshots).
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = AereTheme.Swatch.card.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance)))
        ctx.fill(dirtyRect)
    }
}

// MARK: - Pane

/// One Split View pane: a header strip over the tab's page.
final class SplitPaneView: FlippedView {
    let header = SplitPaneHeaderView()
    let content = TabPaneView.cardPane()
    private(set) weak var tab: BrowserTabHandle?
    var onFocus: (() -> Void)?
    var onClose: (() -> Void)? { didSet { header.onClose = onClose } }
    private var binding: ObservationLoop?

    var index = 0 {
        didSet {
            ScribbleLabels.identify(self, "aere.splitPane.\(index)")
            header.index = index
        }
    }

    var isFocused = false {
        didSet {
            setAccessibilityValue(isFocused ? "focused" : "")
            header.isFocused = isFocused
        }
    }

    static let headerHeight: CGFloat = 28

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        header.onFocus = { [weak self] in self?.onFocus?() }
        addSubview(content)
        addSubview(header)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func bind(to tab: BrowserTabHandle) {
        self.tab = tab
        content.show(tab: tab)
        binding?.cancel()
        binding = ObservationLoop { [weak self, weak tab] in
            guard let self, let tab else { return }
            let title = tab.state.displayTitle
            self.header.title = title
            self.setAccessibilityLabel(title)
        }
    }

    func unbind() {
        binding?.cancel()
        binding = nil
        content.detachAll()
        tab = nil
    }

    override func layout() {
        super.layout()
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Self.headerHeight)
        content.frame = NSRect(x: 0, y: Self.headerHeight, width: bounds.width,
                               height: max(0, bounds.height - Self.headerHeight))
    }

    override func accessibilityPerformPress() -> Bool {
        onFocus?()
        return true
    }
}

/// Title + close button; the focused pane's header also carries swap/unsplit and the red cursor underline.
final class SplitPaneHeaderView: FlippedDrawnView {
    var onFocus: (() -> Void)?
    var onClose: (() -> Void)?
    var title = "" {
        didSet {
            guard title != oldValue else { return }
            titleLabel.stringValue = title
            needsLayout = true
            needsDisplay = true
        }
    }
    var index = 0 {
        didSet { ScribbleLabels.identify(closeButton, "aere.splitClosePaneButton.\(index)", label: "Close Pane") }
    }
    var isFocused = false {
        didSet {
            titleLabel.textColor = (isFocused ? AereTheme.Swatch.ink : AereTheme.Swatch.inkSecondary).nsColor
            needsLayout = true
            needsDisplay = true
        }
    }

    private let titleLabel = NSTextField(labelWithString: "")
    let closeButton = ScribbleIconButton(glyph: .close, identifier: "aere.splitClosePaneButton.0", label: "Close Pane")
    /// The split-wide buttons while this is the focused pane's header (swap, unsplit, layout).
    private var splitButtons: [NSView] = []
    /// (M15a) The split's context menu (layouts, swap, unsplit).
    var menuProvider: (() -> NSMenu?)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        titleLabel.font = AereTheme.nsBodyFont(size: 12, weight: .medium)
        titleLabel.textColor = AereTheme.Swatch.inkSecondary.nsColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.cell?.usesSingleLineMode = true
        closeButton.lineWidth = 1.3
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        closeButton.toolTip = "Close Pane"
        [titleLabel, closeButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Moves the split-wide buttons into this (focused) header, right to left after the close button.
    func adopt(_ buttons: [NSView]) {
        splitButtons = buttons
        for button in buttons where button.superview !== self { addSubview(button) }
        needsLayout = true
    }

    @objc private func closeClicked() { onClose?() }

    override func mouseDown(with event: NSEvent) { onFocus?() }

    /// (M15a) Right-click: the split's menu (layouts, swap, unsplit).
    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }

    override func layout() {
        super.layout()
        let h = bounds.height
        let size: CGFloat = 22
        var right = bounds.width - 6
        closeButton.frame = NSRect(x: right - size, y: (h - size) / 2, width: size, height: size)
        right = closeButton.frame.minX - 2
        for button in splitButtons.reversed() where button.superview === self {
            button.frame = NSRect(x: right - size, y: (h - size) / 2, width: size, height: size)
            right = button.frame.minX - 2
        }
        let labelHeight = titleLabel.fittingSize.height
        titleLabel.frame = NSRect(x: 12, y: (h - labelHeight) / 2 - 1, width: max(0, right - 16), height: labelHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fill(bounds)
        // Hand-drawn rule under the header.
        let seed = AereTheme.seed(for: "splitHeader.\(index)")
        ctx.addPath(ScribblePen.curve(through: ScribblePen.linePoints(
            from: CGPoint(x: 6, y: bounds.maxY - 1), to: CGPoint(x: bounds.maxX - 6, y: bounds.maxY - 1), seed: seed,
            wobble: 0.35, step: 8)).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.hairline)
        ctx.strokePath()
        guard isFocused else { return }
        // The focused pane: the cursor-red underline under its title (the split's one accent).
        let textWidth = min(titleLabel.frame.width, titleLabel.attributedStringValue.size().width)
        ScribbleCardPainter.drawUnderline(ctx, under: titleLabel.frame.insetBy(dx: 0, dy: 1),
                                          textWidth: max(24, textWidth), seed: seed, dark: dark)
    }
}

// MARK: - Divider

/// The draggable gap between two panes: paper with a hand-drawn ink rule and a small grip. (M15a) A vertical bar
/// resizes left / right (side by side, the grid's columns); a horizontal bar resizes up / down (stacked, the grid's
/// rows). Accessibility value: "vertical" or "horizontal".
final class SplitDividerView: ScribbleDrawnView {
    enum Axis { case verticalBar, horizontalBar }
    enum Role: Equatable {
        /// Between pane i and i + 1 (side by side or stacked): `aere.splitDivider.<i>`.
        case between(Int)
        /// The grid's divider between its columns / rows: `aere.splitDivider.column` / `.row`.
        case column, row
    }

    var onDrag: ((CGFloat) -> Void)?
    var onDragEnded: (() -> Void)?
    var role: Role = .between(0) {
        didSet {
            let name = switch role {
            case .between(let index): "\(index)"
            case .column: "column"
            case .row: "row"
            }
            ScribbleLabels.identify(self, "aere.splitDivider.\(name)", label: "Resize Panes")
        }
    }
    var axis: Axis = .verticalBar {
        didSet {
            guard axis != oldValue else { return }
            setAccessibilityValue(axis == .verticalBar ? "vertical" : "horizontal")
            window?.invalidateCursorRects(for: self)
            needsDisplay = true
        }
    }
    private var last: NSPoint?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityValue("vertical")
        ScribbleLabels.identify(self, "aere.splitDivider.0", label: "Resize Panes")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    // Dragging a divider works on the first click, even while the window is inactive (and under the test host).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: axis == .verticalBar ? .resizeLeftRight : .resizeUpDown)
    }

    /// How far the pointer moved along the divider's axis, in the (flipped) split's coordinates.
    private func delta(from a: NSPoint, to b: NSPoint) -> CGFloat {
        axis == .verticalBar ? b.x - a.x : a.y - b.y
    }

    override func mouseDown(with event: NSEvent) {
        last = event.locationInWindow
    }

    override func mouseDragged(with event: NSEvent) {
        guard let last else { return }
        let point = event.locationInWindow
        self.last = point
        onDrag?(delta(from: last, to: point))
    }

    override func mouseUp(with event: NSEvent) {
        if let last, event.locationInWindow != last { onDrag?(delta(from: last, to: event.locationInWindow)) }
        last = nil
        onDragEnded?()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.setFillColor(AereTheme.Swatch.paper.cgColor(dark: dark))
        ctx.fill(bounds)
        let seed = AereTheme.seed(for: "splitDivider.\(identifier?.rawValue ?? "")")
        let vertical = axis == .verticalBar
        let from = vertical ? CGPoint(x: bounds.midX, y: 6) : CGPoint(x: 6, y: bounds.midY)
        let to = vertical ? CGPoint(x: bounds.midX, y: bounds.maxY - 6) : CGPoint(x: bounds.maxX - 6, y: bounds.midY)
        ctx.addPath(ScribblePen.curve(through: ScribblePen.linePoints(from: from, to: to, seed: seed, wobble: 0.4,
                                                                       step: 10)).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.hairline)
        ctx.setLineCap(.round)
        ctx.strokePath()
        // Grip: three short dashes across the rule.
        for i in -1...1 {
            let o = CGFloat(i) * 5
            if vertical {
                ctx.move(to: CGPoint(x: bounds.midX - 2.5, y: bounds.midY + o))
                ctx.addLine(to: CGPoint(x: bounds.midX + 2.5, y: bounds.midY + o))
            } else {
                ctx.move(to: CGPoint(x: bounds.midX + o, y: bounds.midY - 2.5))
                ctx.addLine(to: CGPoint(x: bounds.midX + o, y: bounds.midY + 2.5))
            }
        }
        ctx.setLineWidth(1.4)
        ctx.strokePath()
    }
}

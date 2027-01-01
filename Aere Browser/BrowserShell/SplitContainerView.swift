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
//  (2026-12-21, Ink spring) Changes move on a spring (SplitSpring.swift, docs/features/split-spring.md). The frames here
//  are always the final ones; only the layers are on their way.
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

    /// (Ink spring) The change on its way, if any.
    private(set) var springRun: SplitSpringRun?
    /// (Ink spring) How far the divider being dragged is held past its limit (points it gives; 0 = not past it).
    private(set) var rubber: CGFloat = 0
    /// How far the pointer is past the limit of the divider it drags.
    private var dragOver: CGFloat = 0
    private var dragRole: SplitDividerView.Role?

    /// (Ink spring) The tab that filled the card until now, when a split opens around it: where its page is on screen.
    struct Opening {
        var tab: BrowserTabHandle
        var pose: SplitSpringMath.Pose
    }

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
    /// (Ink spring) `animated`: panes that stay glide from where they are on screen (`opening`: the page that filled the
    /// card), new ones come in from their edge. A split none of whose tabs were on screen just appears.
    func apply(_ layout: Layout, opening: Opening? = nil, animated: Bool = false) {
        let before = Before(self)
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
        let stays = opening.map { opening in layout.tabs.contains { $0 === opening.tab } } ?? before.panes.contains { next.contains($0) }
        let plan = animated && stays ? ToastMotion.plan(for: self) : nil
        let springs = plan.map { !$0.reduced } ?? false
        // (Ink spring) What leaving panes show goes on their ghosts while they still have it, and a pane that gets smaller
        // keeps its page at its size until its edge is at its mark.
        let ghosts = springs ? makeGhosts(before: before, next: next) : []
        if springs { hold(before: before, opening: opening, next: next, tabs: layout.tabs) }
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
        let moves = before.panes != panes || zip(panes, before.frames).contains { $0.frame != $1 }
        if !moves {
            // The same split again (a refresh for any model change): a change on its way goes on.
            for (pane, size) in zip(panes, before.held) { pane.heldSize = size }
        } else if !springs {
            landSpring()
        }
        for (pane, tab) in zip(next, layout.tabs) where pane.tab !== tab { pane.bind(to: tab) }
        setFocused(layout.focusedIndex)
        needsLayout = true
        layoutSubtreeIfNeeded()
        guard moves, plan != nil else { return }
        if springs {
            spring(from: before, opening: opening, ghosts: ghosts)
        } else {
            for pane in panes where !before.panes.contains(pane) && pane.tab !== opening?.tab { SplitSpringRun.fadeIn(pane) }
        }
    }

    // MARK: Motion (Ink spring)

    /// The split as it was before a change.
    private struct Before {
        let kind: SplitLayout
        let panes: [SplitPaneView]
        let frames: [CGRect]
        /// Where each pane is on screen (a change may come in the middle of another).
        let poses: [SplitSpringMath.Pose]
        /// The size each pane's page is laid out at now.
        let sizes: [CGSize]
        let held: [CGSize?]
        let dividers: [(role: SplitDividerView.Role, axis: SplitDividerView.Axis, bow: (offset: CGFloat, speed: CGFloat))]

        @MainActor init(_ split: SplitContainerView) {
            kind = split.kind
            panes = split.panes
            frames = split.panes.map(\.frame)
            let shown = split.shifted(by: split.rubber)
            poses = split.panes.indices.map { split.springRun?.pose(of: split.panes[$0]) ?? .init(shown[$0]) }
            sizes = split.panes.map(\.layoutSize)
            held = split.panes.map(\.heldSize)
            dividers = split.dividers.map { ($0.role, $0.axis, split.springRun?.bow(of: $0) ?? (0, 0)) }
        }

        func index(of pane: SplitPaneView) -> Int? { panes.firstIndex { $0 === pane } }
    }

    /// Ends a change on its way: everything is where its frame says.
    func landSpring() {
        springRun?.finish()
        if rubber != 0 {
            rubber = 0
            for view in panes as [NSView] + dividers { SplitSpringRun.rest(view) }
        }
    }

    /// Ghosts of the panes that are not in `next`, in pane order (`spring` sends them on their way).
    private func makeGhosts(before: Before, next: [SplitPaneView]) -> [SplitGhostView] {
        before.panes.indices.filter { !next.contains(before.panes[$0]) }.map {
            SplitGhostView(of: before.panes[$0], place: before.poses[$0], index: $0)
        }
    }

    private func hold(before: Before, opening: Opening?, next: [SplitPaneView], tabs: [BrowserTabHandle]) {
        for (pane, tab) in zip(next, tabs) {
            if let index = before.index(of: pane) {
                pane.heldSize = before.sizes[index]
            } else if let opening, tab === opening.tab {
                // The page filled the card; under a header it keeps that size.
                pane.heldSize = CGSize(width: bounds.width, height: bounds.height + SplitPaneView.headerHeight)
            }
        }
    }

    private func spring(from before: Before, opening: Opening?, ghosts: [SplitGhostView]) {
        let now = SplitArrangement(kind: kind, rects: panes.map(\.frame))
        func old(_ pane: SplitPaneView) -> SplitSpringMath.Pose? {
            before.index(of: pane).map { before.poses[$0] } ?? (pane.tab === opening?.tab ? opening?.pose : nil)
        }
        let was = SplitArrangement(kind: before.kind, rects: before.frames)
        for ghost in ghosts {
            // Another tab in its place (dropped on its middle): it stays under the page that fades in.
            let isReplaced = before.panes.count == panes.count && !before.panes.contains(panes[ghost.index])
            ghost.go(to: isReplaced ? nil : was.offstage(ghost.index, card: bounds, gap: Self.dividerWidth) { i in
                panes.contains(before.panes[i]) ? before.panes[i].frame : nil
            })
        }
        let isReplacement = ghosts.contains { $0.isCovered }
        var movers: [SplitSpringRun.Mover] = []
        for (index, pane) in panes.enumerated() {
            let from = old(pane) ?? .init(isReplacement ? pane.frame : now.offstage(index, card: bounds, gap: Self.dividerWidth) {
                old(panes[$0])?.rect
            })
            movers.append(.init(view: pane, path: .init(from: from, to: pane.frame), heldSize: pane.layoutSize,
                                restSize: pane.frame.size, isOnTop: index == focusedIndex))
        }
        // The run before this one hands over: the panes go on from where they are, at the speed they have.
        springRun?.handOver()
        rubber = 0
        for ghost in ghosts { addSubview(ghost, positioned: .below, relativeTo: nil) }
        let paths = movers.map(\.path)
        let isNewLayout = before.kind != kind && before.panes.count > 1
        let lines = dividers.map { divider -> SplitSpringRun.DividerMover in
            let was = before.dividers.first { $0.role == divider.role && $0.axis == divider.axis }
            // A grid's upper divider ends where its panes do.
            let top = divider.role == .column && paths.count == 3 ? paths[0].maxY : nil
            return .init(divider: divider, position: Self.position(of: divider, paths: paths),
                         length: top.map { edge in { edge.value(at: $0) } },
                         inksFrom: isNewLayout ? AereMotion.Timing.SplitSpring.inkWait : was == nil ? 0 : nil,
                         bow: isNewLayout ? (0, 0) : was?.bow ?? (0, 0))
        }
        let run = SplitSpringRun(movers: movers, dividers: lines, ghosts: ghosts, card: bounds,
                                 onCross: { [weak self] in self?.releaseHeld() },
                                 onFinish: { [weak self] in self?.springRun = nil })
        springRun = run
        if isReplacement { for pane in panes where old(pane) == nil { SplitSpringRun.fadeIn(pane) } }
        if let opening, let pane = panes.first(where: { $0.tab === opening.tab }) { pane.bringHeaderIn() }
        run.start()
    }

    private func releaseHeld() {
        for pane in panes where pane.heldSize != nil {
            pane.heldSize = nil
            pane.layoutSubtreeIfNeeded()
        }
    }

    /// Where a divider is while the panes at its sides move: between them.
    private static func position(of divider: SplitDividerView, paths: [SplitSpringMath.Path]) -> (TimeInterval) -> CGFloat {
        let edges: (SplitSpringMath.Edge, SplitSpringMath.Edge)
        switch divider.role {
        case .between(let i):
            edges = divider.axis == .horizontalBar ? (paths[i].maxY, paths[i + 1].minY) : (paths[i].maxX, paths[i + 1].minX)
        case .column: edges = (paths[0].maxX, paths[1].minX)
        case .row: edges = (paths[0].maxY, paths[2].minY)
        }
        return { (edges.0.value(at: $0) + edges.1.value(at: $0) - dividerWidth) / 2 }
    }

    /// The panes' frames with the dragged divider `by` points past where it rests.
    private func shifted(by amount: CGFloat, role: SplitDividerView.Role? = nil) -> [CGRect] {
        var rects = panes.map(\.frame)
        guard amount != 0, let role = role ?? dragRole else { return rects }
        for i in rects.indices {
            let r = rects[i]
            let vertical: Bool, isBefore: Bool
            switch role {
            case .between(let d):
                guard i == d || i == d + 1 else { continue }
                (vertical, isBefore) = (kind == .vertical, i == d)
            case .column:
                if rects.count == 3, i == 2 { continue }
                (vertical, isBefore) = (false, i % 2 == 0)
            case .row: (vertical, isBefore) = (true, i < 2)
            }
            let low = isBefore ? 0 : amount, size = isBefore ? amount : -amount
            rects[i] = vertical ? CGRect(x: r.minX, y: r.minY + low, width: r.width, height: max(0, r.height + size))
                : CGRect(x: r.minX + low, y: r.minY, width: max(0, r.width + size), height: r.height)
        }
        return rects
    }

    /// Holds the dragged divider a little past its limit, the panes at its sides with it.
    private func holdRubber(_ amount: CGFloat, role: SplitDividerView.Role) {
        // Not past it: the views' own frames are all there is.
        guard amount != 0 || rubber != 0 else { return }
        rubber = amount
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for (pane, rect) in zip(panes, shifted(by: amount, role: role)) {
            if rect == pane.frame { SplitSpringRun.rest(pane) } else { SplitSpringRun.hold(pane, at: rect, content: pane.frame.size) }
        }
        if role == .row, panes.count == 3, let column = dividers.first(where: { $0.role == .column }) {
            // The divider above ends at this one.
            var rect = column.frame
            rect.size.height = max(0, rect.height + amount)
            if amount == 0 { SplitSpringRun.rest(column) } else { SplitSpringRun.hold(column, at: rect, content: rect.size) }
        }
        for divider in dividers where divider.role == role {
            if amount == 0 { SplitSpringRun.rest(divider); continue }
            let vertical = divider.axis == .verticalBar
            SplitSpringRun.hold(divider, at: divider.frame.offsetBy(dx: vertical ? amount : 0, dy: vertical ? 0 : amount),
                                content: divider.frame.size)
        }
    }

    /// A tab is about to fill the card again (`tab`'s pane stays, the others go): where its page is, and the ghosts of the
    /// panes that go. Nil: `tab` isn't in this split. Call before `clear()`.
    func beginCollapse(to tab: BrowserTabHandle) -> (page: SplitSpringMath.Pose, ghosts: [SplitGhostView])? {
        let before = Before(self)
        guard let staying = panes.firstIndex(where: { $0.tab === tab }) else { return nil }
        let old = SplitArrangement(kind: kind, rects: before.frames)
        let ghosts = panes.indices.filter { $0 != staying }.map { index in
            let ghost = SplitGhostView(of: panes[index], place: before.poses[index], index: index)
            ghost.go(to: old.offstage(index, card: bounds, gap: Self.dividerWidth) { $0 == staying ? bounds : nil })
            return ghost
        }
        var page = before.poses[staying]
        page.minY = min(page.maxY, page.minY + SplitPaneView.headerHeight)
        return (page, ghosts)
    }

    /// The card has another size (window, sidebar): nothing glides across it.
    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size { landSpring() }
        super.setFrameSize(newSize)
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
        landSpring()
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
        // (2026-12-21) What `SplitGroup` saves is never outside its range: a divider let go at its limit stays there.
        let least = CGFloat(SplitGroup.gridFractionRange.lowerBound)
        let minW = min(max(Self.minPaneWidth, least * width), width / 2)
        let minH = min(max(Self.minPaneHeight, least * height), height / 2)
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
        if springRun != nil { landSpring() }
        dragRole = role
        // (Ink spring) The pointer keeps the place it took the divider at: past the limit the divider only gives a little,
        // and it moves again once the pointer is back.
        switch role {
        case .between(let index):
            guard panes.indices.contains(index + 1) else { return }
            let available = max(1, axisLength - Self.dividerWidth * CGFloat(panes.count - 1))
            var lengths = paneLengths()
            let pair = lengths[index] + lengths[index + 1]
            let minimum = min(axisMinimum, pair / 2)
            let wanted = lengths[index] + dragOver + delta
            let first = min(max(minimum, wanted), pair - minimum)
            dragOver = wanted - first
            lengths[index] = first
            lengths[index + 1] = pair - first
            fractions = lengths.map { Double($0 / available) }
        case .column, .row:
            let (column, row, _) = gridGeometry()
            let d = Self.dividerWidth
            let wanted = (role == .column ? column : row) + dragOver + delta
            if role == .column {
                let width = max(1, bounds.width - d)
                gridFractions[0] = Double(wanted / width)
            } else {
                let height = max(1, bounds.height - d)
                gridFractions[1] = Double(wanted / height)
            }
            // Keep the stored value where the clamped geometry puts it (no dead zone past the minimum).
            let clamped = gridGeometry()
            let over = wanted - (role == .column ? clamped.columnWidth : clamped.rowHeight)
            dragOver = abs(over) < 1 ? 0 : over  // under a point is only the rounding to whole points
            gridFractions = [Double(clamped.columnWidth / max(1, bounds.width - d)),
                             panes.count > 2 ? Double(clamped.rowHeight / max(1, bounds.height - d)) : gridFractions[1]]
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
        let gives = ToastMotion.plan(for: self).map { !$0.reduced } ?? false
        holdRubber(gives ? SplitSpringMath.rubberBand(dragOver) : 0, role: role)
    }

    private func dividerDragEnded() {
        dragOver = 0
        if kind == .grid {
            onGridFractionsChanged?(gridFractions[0], gridFractions[1])
        } else {
            onFractionsChanged?(fractions)
        }
        // (Ink spring) Let go past the limit: it springs back to it.
        if rubber != 0 { spring(from: Before(self), opening: nil, ghosts: []) }
        dragRole = nil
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

    /// (Ink spring) While its edges are on their way to a smaller frame the pane keeps its header and page at this size, cut
    /// off at its edge (nil at rest).
    var heldSize: CGSize? {
        didSet { if heldSize != oldValue { needsLayout = true } }
    }
    /// The size the header and the page are laid out in.
    var layoutSize: CGSize {
        CGSize(width: max(bounds.width, heldSize?.width ?? 0), height: max(bounds.height, heldSize?.height ?? 0))
    }

    /// (Ink spring) A page that filled the card gets its header: it comes down over the card's top edge, the page with it.
    func bringHeaderIn() {
        for view in [header, content] {
            guard let layer = view.layer else { continue }
            SplitSpringRun.addHeld(ToastMotion.basic("transform.translation.y", from: -Self.headerHeight, to: 0,
                                                     duration: AereMotion.Timing.SplitSpring.header,
                                                     timing: AereMotion.Curve.fastStart.timingFunction),
                                   to: layer, key: SplitSpringRun.headerKey)
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // (Ink spring) Their layers now, not at the next display: a new pane is on its way before it is first drawn.
        for view in [self, header, content] { view.wantsLayer = true }
        clipsToBounds = true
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
        let size = layoutSize
        header.frame = NSRect(x: 0, y: 0, width: size.width, height: Self.headerHeight)
        content.frame = NSRect(x: 0, y: Self.headerHeight, width: size.width,
                               height: max(0, size.height - Self.headerHeight))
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
    /// (Ink spring) The line and its grip while they draw themselves and bend (nil at rest: `draw` has them).
    private(set) var inkLayer: CALayer?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true  // (Ink spring) as in `SplitPaneView`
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
        guard inkLayer == nil else { return }
        ctx.addPath(rule())
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.hairline)
        ctx.setLineCap(.round)
        ctx.strokePath()
        ctx.addPath(grip(around: CGPoint(x: bounds.midX, y: bounds.midY)))
        ctx.setLineWidth(1.4)
        ctx.strokePath()
    }

    /// The hand-drawn rule, its middle `bow` points off (the ends stay).
    private func rule(bow: CGFloat = 0) -> CGPath {
        let vertical = axis == .verticalBar
        let from = vertical ? CGPoint(x: bounds.midX, y: 6) : CGPoint(x: 6, y: bounds.midY)
        let to = vertical ? CGPoint(x: bounds.midX, y: bounds.maxY - 6) : CGPoint(x: bounds.maxX - 6, y: bounds.midY)
        let seed = AereTheme.seed(for: "splitDivider.\(identifier?.rawValue ?? "")")
        var points = ScribblePen.linePoints(from: from, to: to, seed: seed, wobble: 0.4, step: 10)
        if bow != 0 {
            let last = CGFloat(max(1, points.count - 1))
            for i in points.indices {
                let off = bow * sin(.pi * CGFloat(i) / last)
                if vertical { points[i].x += off } else { points[i].y += off }
            }
        }
        return ScribblePen.curve(through: points).cgPath
    }

    /// Grip: three short dashes across the rule.
    private func grip(around center: CGPoint) -> CGPath {
        let path = CGMutablePath()
        for i in -1...1 {
            let o = CGFloat(i) * 5
            if axis == .verticalBar {
                path.move(to: CGPoint(x: center.x - 2.5, y: center.y + o))
                path.addLine(to: CGPoint(x: center.x + 2.5, y: center.y + o))
            } else {
                path.move(to: CGPoint(x: center.x + o, y: center.y - 2.5))
                path.addLine(to: CGPoint(x: center.x + o, y: center.y + 2.5))
            }
        }
        return path
    }

    /// (Ink spring) The line bends through `bow` (points off its place, evenly spaced over `duration`), its paper and its
    /// grip with it; `inksFrom`: a new line draws itself from then on, and its grip pops.
    func playInk(bow: [CGFloat], duration: TimeInterval, inksFrom: TimeInterval?) {
        endInk()
        guard let layer, bounds.width > 0, bounds.height > 0 else { return }
        typealias T = AereMotion.Timing.SplitSpring
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let ink = AereTheme.Swatch.ink.cgColor(dark: dark), scale = window?.backingScaleFactor ?? 2
        let root = CALayer()
        root.frame = bounds
        let paper = ToastMotion.shapeLayer(stroke: AereTheme.Swatch.paper.cgColor(dark: dark), width: min(bounds.width, bounds.height))
        paper.lineCap = .butt
        let line = ToastMotion.shapeLayer(stroke: ink, width: AereTheme.hairline)
        let mark = ToastMotion.shapeLayer(stroke: ink, width: 1.4)
        mark.frame = CGRect(x: bounds.midX - 8, y: bounds.midY - 8, width: 16, height: 16)
        mark.path = grip(around: CGPoint(x: 8, y: 8))
        paper.path = rule()
        line.path = paper.path
        for shape in [paper, line, mark] {
            shape.contentsScale = scale
            root.addSublayer(shape)
        }
        layer.addSublayer(root)
        inkLayer = root
        needsDisplay = true
        if bow.contains(where: { abs($0) > 0.1 }) {
            let paths = bow.map { rule(bow: $0) }
            for shape in [paper, line] {
                let bend = CAKeyframeAnimation(keyPath: "path")
                bend.values = paths
                bend.duration = duration
                ToastMotion.add(bend, to: shape, key: "aere.split.bow")
            }
            let sway = CAKeyframeAnimation(keyPath: axis == .verticalBar ? "position.x" : "position.y")
            let rest = axis == .verticalBar ? mark.position.x : mark.position.y
            sway.values = bow.map { rest + $0 }
            sway.duration = duration
            ToastMotion.add(sway, to: mark, key: "aere.split.bow")
        }
        guard let inksFrom else { return }
        ToastMotion.draw(line, delay: inksFrom, duration: T.ink, timing: AereMotion.Curve.fastStart.timingFunction,
                         key: "aere.split.ink")
        let pop = ToastMotion.spring("transform.scale", from: 0, to: 1, zeta: T.gripDamping, omega: T.gripOmega,
                                     duration: max(0.1, duration - inksFrom - T.gripDelay))
        ToastMotion.add(pop, to: mark, key: "aere.split.grip", delay: inksFrom + T.gripDelay)
    }

    /// The line is at rest: `draw` has it again.
    func endInk() {
        guard let inkLayer else { return }
        inkLayer.removeFromSuperlayer()
        self.inkLayer = nil
        needsDisplay = true
        displayIfNeeded()
    }
}

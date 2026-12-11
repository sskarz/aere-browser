//
//  SplitStaples.swift
//  Aere Browser
//
//  (Split staples, 2026-12-11) The tabs of a Split View share one card in the sidebar: one row per pane, top to bottom
//  in pane order, split by a dotted seam like the panes on the page. The split on screen gets the selected tab's
//  checker card and a red cursor on the focused pane's row; a split that isn't on screen gets the quiet outline.
//
//  Grouping is presentation only. `SplitStapling.arrange` moves a split's tabs next to the first of them for the
//  sidebar's rows; the stored order never changes, so leaving the split puts every tab back where it was.
//  Docs: docs/features/split-staples.md.
//

import AppKit
import QuartzCore
import SwiftUI

// MARK: - Grouping (pure)

nonisolated enum SplitStapling {
    /// One row of a sidebar section, as the grouping sees it.
    struct Entry: Equatable {
        let id: UUID
        let parentID: UUID?
        let isTab: Bool
    }

    /// One card: a split's tabs that sit together in a section, top to bottom.
    struct Run: Equatable {
        let groupID: UUID
        let itemIDs: [UUID]
    }

    /// The rows' new order (indices into `entries`) and the cards. For each split, the tabs that share a parent
    /// (folder, or none) with the split's first tab in the list move up to sit right after it, in pane order, starting
    /// where that first tab was. Tabs of the split elsewhere (another folder, a collapsed folder, the other section)
    /// stay where they are and aren't in the card. A split with fewer than two tabs together gets no card.
    static func arrange(_ entries: [Entry], splits: [(id: UUID, itemIDs: [UUID])]) -> (order: [Int], runs: [Run]) {
        var order = Array(entries.indices)
        var runs: [Run] = []
        for split in splits {
            var present: [(id: UUID, position: Int)] = []
            for id in split.itemIDs {
                if let position = order.firstIndex(where: { entries[$0].id == id && entries[$0].isTab }) {
                    present.append((id, position))
                }
            }
            guard present.count >= 2, let first = present.min(by: { $0.position < $1.position }) else { continue }
            let parent = entries[order[first.position]].parentID
            let members = present.filter { entries[order[$0.position]].parentID == parent }
            guard members.count >= 2 else { continue }
            let anchor = first.position
            let block = members.map { order[$0.position] }
            for position in members.map(\.position).sorted(by: >) { order.remove(at: position) }
            order.insert(contentsOf: block, at: anchor)
            runs.append(Run(groupID: split.id, itemIDs: members.map(\.id)))
        }
        return (order, runs)
    }
}

/// A card in the sidebar: which section it is in and which tabs it holds.
struct SidebarStaple: Equatable {
    enum Section: String { case pinned, today }
    let section: Section
    let groupID: UUID
    /// Top to bottom (pane order).
    let itemIDs: [UUID]
    var key: String { "\(section.rawValue).\(groupID.uuidString)" }
}

extension SidebarContent {
    /// Puts each split's tabs together (see `SplitStapling.arrange`) and lists the cards. `parent` answers an item's
    /// folder.
    mutating func applySplitStaples(_ splits: [(id: UUID, itemIDs: [UUID])], parent: (UUID) -> UUID?) {
        staples = []
        guard !splits.isEmpty else { return }
        var cards: [SidebarStaple] = []
        for section in [SidebarStaple.Section.pinned, .today] {
            let rows = section == .pinned ? pinned : today
            let entries = rows.map { row -> SplitStapling.Entry in
                if case .tab = row.kind { return .init(id: row.id, parentID: parent(row.id), isTab: true) }
                return .init(id: row.id, parentID: parent(row.id), isTab: false)
            }
            let (order, runs) = SplitStapling.arrange(entries, splits: splits)
            cards += runs.map { SidebarStaple(section: section, groupID: $0.groupID, itemIDs: $0.itemIDs) }
            let arranged = order.map { rows[$0] }
            if section == .pinned { pinned = arranged } else { today = arranged }
        }
        staples = cards
    }
}

// MARK: - The card

/// Draws one split's card behind its rows (the rows draw no card of their own while stapled). Never takes a click:
/// the rows above it do.
final class SplitStapleView: FlippedDrawnView {
    /// Its tabs change in place when a pane joins or leaves (the card then grows / shrinks).
    var staple: SidebarStaple
    /// Each row's face, in this view's coordinates, top to bottom.
    private(set) var faces: [CGRect] = []
    /// The split is on screen (the selected tab is in it): checker card + cursor. Otherwise a quiet outline.
    private(set) var isShown = false
    /// The focused pane's row (only while shown).
    private(set) var focusedIndex: Int?
    let seamLayer = CAShapeLayer()
    let cursorLayer = CALayer()
    private let seed: Int

    static let cursorSize = CGSize(width: 2.6, height: 16)

    init(staple: SidebarStaple) {
        self.staple = staple
        seed = AereTheme.seed(for: staple.groupID.uuidString)
        super.init(frame: .zero)
        let id = "aere.splitStaple.\(staple.groupID.uuidString)"
        identifier = NSUserInterfaceItemIdentifier(id)
        setAccessibilityIdentifier(id)
        setAccessibilityElement(false)
        wantsLayer = true
        seamLayer.fillColor = nil
        seamLayer.lineWidth = AereTheme.hairline
        seamLayer.lineCap = .round
        seamLayer.lineDashPattern = [4, 3.5]
        cursorLayer.cornerRadius = Self.cursorSize.width / 2
        layer?.addSublayer(seamLayer)
        layer?.addSublayer(cursorLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The card's face: from the first row's face to the last one's.
    var cardRect: CGRect {
        guard let first = faces.first, let last = faces.last else { return .zero }
        return CGRect(x: first.minX, y: first.minY, width: first.width, height: last.maxY - first.minY)
    }

    /// The cursor's frame on row `index`.
    func cursorFrame(at index: Int) -> CGRect {
        guard faces.indices.contains(index) else { return .zero }
        let face = faces[index]
        return CGRect(x: face.minX + 3, y: face.midY - Self.cursorSize.height / 2, width: Self.cursorSize.width,
                      height: Self.cursorSize.height)
    }

    func configure(faces: [CGRect], shown: Bool, focusedIndex: Int?) {
        let changed = faces != self.faces || shown != isShown || focusedIndex != self.focusedIndex
        self.faces = faces
        isShown = shown
        self.focusedIndex = shown ? focusedIndex : nil
        setAccessibilityValue(shown ? "shown" : "resting")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        seamLayer.frame = bounds
        seamLayer.path = seamPath()
        if let index = self.focusedIndex {
            cursorLayer.frame = cursorFrame(at: index)
            cursorLayer.isHidden = false
        } else {
            cursorLayer.isHidden = true
        }
        CATransaction.commit()
        if changed { needsDisplay = true }
    }

    /// One hand-drawn dotted line between each pair of rows.
    private func seamPath() -> CGPath {
        let path = CGMutablePath()
        let card = cardRect
        for i in faces.indices.dropLast() {
            let y = ((faces[i].maxY + faces[i + 1].minY) / 2).rounded() + 0.5
            let points = ScribblePen.linePoints(from: CGPoint(x: card.minX + 12, y: y), to: CGPoint(x: card.maxX - 12, y: y),
                                                seed: seed &+ i, wobble: 0.5, wavelength: 60)
            path.addPath(ScribblePen.curve(through: points).cgPath)
        }
        return path
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, !faces.isEmpty else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let card = cardRect
        let off = AereTheme.compactShadowOffset
        let radius: CGFloat = 10
        if isShown {
            let shadow = ScribblePen.roughRoundedRect(card.offsetBy(dx: off, dy: off), radius: radius, seed: seed, wobble: 0.5,
                                                      outline: false).cgPath
            ScribbleTexture.fillChecker(ctx, area: shadow, color: AereTheme.Swatch.ink.cgColor(dark: dark), cell: AereTheme.checkerCell)
        }
        ctx.addPath(ScribblePen.roughRoundedRect(card, radius: radius, seed: seed, wobble: 0.5, outline: false).cgPath)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(ScribblePen.roughRoundedRect(card, radius: radius, seed: seed, wobble: 0.5, outline: true).cgPath)
        ctx.setStrokeColor((isShown ? AereTheme.Swatch.ink : AereTheme.Swatch.inkSecondary).cgColor(dark: dark))
        ctx.setLineWidth(isShown ? AereTheme.line * 0.85 : AereTheme.hairline)
        ctx.strokePath()
        // Sublayer colours follow the appearance too (draw runs again when it changes).
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        seamLayer.strokeColor = (isShown ? AereTheme.Swatch.inkSecondary : AereTheme.Swatch.inkFaint).cgColor(dark: dark)
        cursorLayer.backgroundColor = AereTheme.Swatch.accent.cgColor(dark: dark)
        CATransaction.commit()
    }
}

// MARK: - Sidebar wiring

extension SidebarView {
    /// What a card looked like before a change (where it was in its section, which row had the cursor).
    struct StapleSnapshot {
        let frame: CGRect
        let focusedIndex: Int?
        let isShown: Bool
    }

    func stapleSnapshots() -> [String: StapleSnapshot] {
        stapleViews.mapValues { .init(frame: $0.frame, focusedIndex: $0.focusedIndex, isShown: $0.isShown) }
    }

    private func section(for staple: SidebarStaple) -> NSView {
        staple.section == .pinned ? pinnedSection : todaySection
    }

    /// Marks stapled rows and makes / drops the card views (after `apply` has placed the rows in their sections).
    /// Returns the cards that went away, still in their sections, for `animateStaples` to fold back.
    func syncStapleViews() -> [SplitStapleView] {
        let stapled = Set(content.staples.flatMap(\.itemIDs))
        for row in rows { row.isStapled = stapled.contains(row.tab.id) }
        var gone: [SplitStapleView] = []
        let wanted = Dictionary(content.staples.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        for (key, view) in stapleViews {
            if let staple = wanted[key] {
                view.staple = staple
            } else {
                stapleViews[key] = nil
                gone.append(view)
            }
        }
        for (key, staple) in wanted where stapleViews[key] == nil {
            let view = SplitStapleView(staple: staple)
            // Behind every row of its section.
            section(for: staple).addSubview(view, positioned: .below, relativeTo: nil)
            stapleViews[key] = view
        }
        for view in stapleViews.values where view.superview == nil {
            section(for: view.staple).addSubview(view, positioned: .below, relativeTo: nil)
        }
        return gone
    }

    /// Places each card over its rows (from `layoutList`).
    func layoutStaples() {
        let byID = Dictionary(rows.map { ($0.tab.id, $0) }, uniquingKeysWith: { first, _ in first })
        for view in stapleViews.values {
            let rowViews = view.staple.itemIDs.compactMap { byID[$0] }
            guard rowViews.count == view.staple.itemIDs.count, let first = rowViews.first, let last = rowViews.last else {
                view.isHidden = true
                continue
            }
            view.isHidden = false
            let frame = CGRect(x: 0, y: first.frame.minY, width: first.frame.width,
                               height: last.frame.maxY - first.frame.minY)
            view.frame = frame
            let faces = rowViews.map { $0.faceRect.offsetBy(dx: $0.frame.minX - frame.minX, dy: $0.frame.minY - frame.minY) }
            let selected = content.selectedID
            let shown = selected.map { view.staple.itemIDs.contains($0) && content.splitIDs.contains($0) } ?? false
            view.configure(faces: faces, shown: shown,
                           focusedIndex: selected.flatMap { view.staple.itemIDs.firstIndex(of: $0) })
        }
    }

    /// Cards that appeared grow out of the focused row's card, their seams stitch across and the cursor comes in;
    /// cards that changed size grow / shrink from their old size; a cursor that moved hops; cards that went away fold
    /// back into the selected row and are then removed. Reduce Motion: fades only.
    func animateStaples(from before: [String: StapleSnapshot], gone: [SplitStapleView], animated: Bool) {
        let plan = animated ? AereMotion.plan(.splitStapleIn, window: window) : nil
        guard let plan else {
            gone.forEach { $0.removeFromSuperview() }
            return
        }
        var steps: [AereMotion.Step] = []
        var cursorSteps: [AereMotion.Step] = []
        var masked: [SplitStapleView] = []
        func rectPath(_ rect: CGRect) -> CGPath { CGPath(rect: rect, transform: nil) }
        func grow(_ view: SplitStapleView, from rect: CGRect) {
            guard let layer = view.layer else { return }
            let mask = CAShapeLayer()
            let full = view.bounds.insetBy(dx: -2, dy: -2)
            mask.path = rectPath(full)
            layer.mask = mask
            masked.append(view)
            steps.append(.init(layer: mask, keyPath: "path", from: rectPath(rect), to: rectPath(full)))
        }
        func reveal(_ rect: CGRect) -> CGRect {
            // A row's card with room for its checker shadow.
            let off = AereTheme.compactShadowOffset + 1
            return rect.insetBy(dx: -1, dy: -1).union(rect.offsetBy(dx: off, dy: off))
        }
        for (key, view) in stapleViews where !view.isHidden {
            guard let layer = view.layer else { continue }
            if let old = before[key] {
                // Grew / shrank (a pane joined or left the split).
                if !plan.reduced, abs(old.frame.height - view.frame.height) > 0.5 || abs(old.frame.minY - view.frame.minY) > 0.5 {
                    let oldRect = old.frame.offsetBy(dx: -view.frame.minX, dy: -view.frame.minY)
                    grow(view, from: oldRect.insetBy(dx: -2, dy: -2))
                }
                // The split came on screen: its cursor comes in.
                if !old.isShown, view.isShown {
                    cursorSteps.append(.init(layer: view.cursorLayer, keyPath: "opacity", from: Float(0), to: Float(1)))
                }
                // The cursor hops to the newly focused pane.
                if old.isShown, view.isShown, let from = old.focusedIndex, let to = view.focusedIndex, from != to,
                   view.faces.indices.contains(from) {
                    if plan.reduced {
                        cursorSteps.append(.init(layer: view.cursorLayer, keyPath: "opacity", from: Float(0), to: Float(1)))
                    } else {
                        let a = view.cursorFrame(at: from), b = view.cursorFrame(at: to)
                        cursorSteps.append(.init(layer: view.cursorLayer, keyPath: "position",
                                                 from: NSValue(point: CGPoint(x: a.midX, y: a.midY)),
                                                 to: NSValue(point: CGPoint(x: b.midX, y: b.midY))))
                    }
                }
            } else if plan.reduced {
                steps.append(.init(layer: layer, keyPath: "opacity", from: Float(0), to: Float(1)))
            } else {
                // New: out of the selected row's card (or the first row's), seam stitched on, cursor faded in.
                let start = view.focusedIndex ?? 0
                grow(view, from: reveal(view.faces.indices.contains(start) ? view.faces[start] : view.cardRect))
                steps.append(.init(layer: view.seamLayer, keyPath: "strokeEnd", from: CGFloat(0), to: CGFloat(1)))
                if view.isShown {
                    steps.append(.init(layer: view.cursorLayer, keyPath: "opacity", from: Float(0), to: Float(1)))
                }
            }
        }
        if !steps.isEmpty {
            stapleRun?.finish()
            stapleRun = AereMotion.start(.splitStapleIn, plan: plan, steps: steps) {
                for view in masked { view.layer?.mask = nil }
            }
        } else {
            for view in masked { view.layer?.mask = nil }
        }
        if !cursorSteps.isEmpty, let cursorPlan = AereMotion.plan(.splitCursor, window: window) {
            AereMotion.start(.splitCursor, plan: cursorPlan, steps: cursorSteps)
        }
        foldAway(gone)
    }

    /// Cards that went away shrink into the selected row's card (or fade, under Reduce Motion), then leave.
    private func foldAway(_ gone: [SplitStapleView]) {
        guard !gone.isEmpty else { return }
        guard let plan = AereMotion.plan(.splitStapleOut, window: window) else {
            gone.forEach { $0.removeFromSuperview() }
            return
        }
        var steps: [AereMotion.Step] = []
        let byID = Dictionary(rows.map { ($0.tab.id, $0) }, uniquingKeysWith: { first, _ in first })
        for view in gone {
            guard let layer = view.layer, view.superview != nil else { continue }
            view.cursorLayer.isHidden = true
            let target = content.selectedID.flatMap { byID[$0] }.flatMap { row -> CGRect? in
                guard row.superview === view.superview, view.staple.itemIDs.contains(row.tab.id) else { return nil }
                return row.faceRect.offsetBy(dx: row.frame.minX - view.frame.minX, dy: row.frame.minY - view.frame.minY)
            }
            if plan.reduced || target == nil {
                steps.append(.init(layer: layer, keyPath: "opacity", from: Float(1), to: Float(0)))
            } else if let target {
                let mask = CAShapeLayer()
                let to = CGPath(rect: target.insetBy(dx: -1, dy: -1), transform: nil)
                mask.path = to
                layer.mask = mask
                steps.append(.init(layer: mask, keyPath: "path", from: CGPath(rect: view.bounds.insetBy(dx: -2, dy: -2), transform: nil),
                                   to: to))
                steps.append(.init(layer: view.seamLayer, keyPath: "opacity", from: Float(1), to: Float(0)))
                // The row draws its own card again under the shrinking one; this one fades as it lands.
                steps.append(.init(layer: layer, keyPath: "opacity", from: Float(1), to: Float(0)))
            }
        }
        guard !steps.isEmpty else {
            gone.forEach { $0.removeFromSuperview() }
            return
        }
        AereMotion.start(.splitStapleOut, plan: plan, steps: steps) {
            gone.forEach { $0.removeFromSuperview() }
        }
    }
}

//
//  RecentDownloadsCard.swift
//  Aere Browser
//
//  (2026-12-27, docs/features/downloads-menu.md) The newest downloads in a small card at the sidebar's shelf button
//  (`aere.downloadsMenu`): five rows, the same as the Library's (DownloadRows.swift), then "Library"
//  (`aere.downloadsMenu.library`) and the downloads folder (`aere.downloadsMenu.openFolder`).
//
//  It opens out of the button, or grows out of the note that says a file was saved (DownloadNotice.swift) when that was
//  clicked: with the sidebar away the note is at the page's corner, and so is the card then. A row that goes slides off while
//  the others close up; the card changes its size with them. Opening a file, its folder or the Library closes it, and so do
//  Esc, a click beside it, the last row going and the sidebar being folded away.
//
//  The root view says where it stands (`BrowserRootView.placeDownloadsMenu`) and it stands there at once; a spring moves its
//  real frame on the way (`SpringClock`), so its paper, its tail and its rows go together. Without motion all of it is at
//  once, and Reduce Motion only fades.
//

import AppKit
import QuartzCore
import SwiftUI

final class RecentDownloadsCard: OverlayCardView, DownloadListCard {
    private typealias T = AereMotion.Timing.DownloadsMenu

    /// How many downloads it lists.
    nonisolated static let limit = 5
    /// With its shadow, like the note's.
    static let width: CGFloat = 304
    private static let top: CGFloat = 5
    private static let emptyHeight: CGFloat = 46

    /// The note it grows out of: where that is (in the root view, shadow included) and what it says.
    struct Note {
        let rect: NSRect
        let words: InkGhostView?
    }

    let list = LibraryListView(identifier: "aere.downloadsMenu.list")
    let emptyLabel = ScribbleLabels.body(LibrarySection.downloads.emptyMessage, size: 12.5)
    let footer = DownloadsMenuFooter()
    /// What is on the card, cut off at its edge while that moves.
    private let paper = FlippedView()
    var actions = LibraryActions()
    var onLibrary: (() -> Void)? { didSet { footer.library.onPress = onLibrary } }
    var onOpenFolder: (() -> Void)?
    /// It stands at the page's corner, not at the shelf button.
    let isAtCorner: Bool

    private(set) var items: [DownloadItem] = []
    private var provider: () -> [DownloadItem] = { [] }
    private var binding: ObservationLoop?
    private var signature = ""
    private var structure = ""

    /// Where it belongs and where it is now, in the root view, shadow included; and what its tail points at.
    private(set) var target = NSRect.zero
    private(set) var shown = NSRect.zero
    private var tip = CGPoint.zero
    private var tail = DownloadTagView.Tail.below
    /// Its paper, in its own coordinates.
    private var face = NSRect.zero

    private var note: Note?
    private lazy var clock = SpringClock(onStep: { [weak self] in self?.step($0) }, onEnd: { [weak self] in self?.land() })
    private var elapsed: TimeInterval = 0
    /// Its edges on their way (left, top, right, bottom), and the rows' tops by download.
    private var edges: [SplitSpringMath.Edge] = []
    private var rows: [UUID: SplitSpringMath.Edge] = [:]
    /// The next place it is given is one to go to, not to be in: its rows changed.
    private var goesThere = false
    /// Pictures of rows that just went, and where they were in the root view.
    private var leaving: [(ghost: InkGhostView, top: CGFloat)] = []
    private var settle: InkSettle?
    private var exit: LibraryDrawerRun?
    /// Whether it opened out of the note, and how often its edges set off (tests).
    private(set) var grewOutOfNote = false
    private(set) var movesStarted = 0
    var isMoving: Bool { clock.isRunning || exit != nil }

    init(isAtCorner: Bool, note: Note?) {
        self.isAtCorner = isAtCorner
        self.note = note
        super.init(identifier: "aere.downloadsMenu", title: "Downloads")
        titleLabel.isHidden = true
        focusRingType = .none
        paper.clipsToBounds = true
        list.buildsEveryCell = true
        list.verticalScrollElasticity = .none
        ScribbleLabels.identify(emptyLabel, "aere.downloadsMenu.empty")
        emptyLabel.setAccessibilityElement(true)
        emptyLabel.alignment = .center
        [list, emptyLabel, footer].forEach(paper.addSubview)
        addSubview(paper)
        list.makeCell = { [weak self] index in
            guard let self, self.items.indices.contains(index) else { return NSView() }
            return DownloadRows.row(self.items[index], actions: self.actions)
        }
        list.entryID = { [weak self] index in
            guard let self, self.items.indices.contains(index) else { return nil }
            return self.items[index].id.uuidString
        }
        list.keysForEntry = { [weak self] index in
            guard let self, self.items.indices.contains(index) else { return ItemRowKeys() }
            return DownloadRows.keys(self.items[index], actions: self.actions)
        }
        list.keyboard.onLeave = { [weak self] in self?.window?.makeFirstResponder(self) }
        list.keyboard.onEscape = { [weak self] in self?.onCancel?() }
        footer.folder.target = self
        footer.folder.action = #selector(folderPressed)
        focus(self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func folderPressed() { onOpenFolder?() }

    // MARK: Downloads

    /// The running and paused ones however old, then the newest, `limit` in all; in the order they came.
    static func recent(_ all: [DownloadItem]) -> [DownloadItem] {
        let active = all.filter(\.status.isActive).prefix(limit)
        let rest = all.filter { !$0.status.isActive }.prefix(limit - active.count)
        let chosen = Set((active + rest).map(\.id))
        return all.filter { chosen.contains($0.id) }
    }

    /// Follows the window's downloads (newest first) while it is open.
    func follow(_ provider: @escaping () -> [DownloadItem]) {
        self.provider = provider
        binding = ObservationLoop { [weak self] in self?.downloadsChanged() }
    }

    func downloadsChanged() {
        let all = provider()
        let next = Self.recent(all)
        let finished = next.filter { $0.status == .finished }.map(\.id)
        if !finished.isEmpty { actions.markDownloadsSeen(finished) }
        let signature = DownloadRows.signature(of: next), structure = DownloadRows.structure(of: next)
        guard signature != self.signature else { return }
        self.signature = signature
        if structure == self.structure { return DownloadRows.update(list.cellsInOrder, from: next) }
        self.structure = structure
        // The last one was taken off: there is nothing left to do here.
        if next.isEmpty, !items.isEmpty, window != nil {
            onCancel?()
            return
        }
        show(next)
    }

    private func show(_ next: [DownloadItem]) {
        let settle = shown.width > 0 ? InkSettle(in: self) : nil
        settle?.take(over: self.settle)
        var tops: [UUID: (top: CGFloat, speed: CGFloat)] = [:]
        if let settle {
            let kept = Set(next.map(\.id))
            for (index, cell) in list.cells where items.indices.contains(index) {
                let id = items[index].id
                tops[id] = (cell.frame.minY, rows[id]?.velocity(at: elapsed) ?? 0)
                guard !kept.contains(id), let ghost = InkPicture(of: cell)?.ghost(cell.bounds, frame: cell.convert(cell.bounds, to: paper)) else { continue }
                paper.addSubview(ghost, positioned: .below, relativeTo: list)
                leaving.append((ghost, ghost.frame.minY + paper.frame.minY + frame.minY))
                settle.leave(ghost, by: CGVector(dx: -T.rowAway, dy: 0))
            }
        }
        items = next
        rows = [:]
        list.reload(count: next.count, style: .rows(heights: next.map { _ in DownloadRows.height }))
        list.isHidden = next.isEmpty
        emptyLabel.isHidden = !next.isEmpty
        if let settle {
            for (index, cell) in list.cells {
                let id = next[index].id
                if let old = tops[id] {
                    rows[id] = settle.feel.edge(from: old.top, to: cell.frame.minY, velocity: old.speed)
                } else {
                    settle.fadeIn(cell)
                }
            }
            self.settle = settle
            settle.then { [weak self] in self?.leaving.removeAll { $0.ghost.superview == nil } }
            settle.start()
            if settle.reduced { rows = [:] } else { goesThere = true }
        }
        superview?.needsLayout = true
        if window != nil { superview?.layoutSubtreeIfNeeded() }
    }

    // MARK: Its place

    /// How big it is with what it lists, at most `height` tall (then its rows scroll).
    func size(within height: CGFloat) -> NSSize {
        let content = items.isEmpty ? Self.emptyHeight : CGFloat(items.count) * DownloadRows.height + Self.listEnd
        let whole = Self.top + content + DownloadsMenuFooter.height + 2 * Self.edge + AereTheme.compactShadowOffset
        list.hasVerticalScroller = whole > height
        return NSSize(width: Self.width, height: min(whole, max(height, 140)))
    }

    /// The list view's own margin below its last row.
    private static let listEnd: CGFloat = 6
    /// From the card's outside to what is on it.
    private static let edge: CGFloat = 3

    /// The root view laid itself out: the card's face with its shadow is at `rect`, its tail points at `tip`.
    func stand(at rect: NSRect, tip: CGPoint, tail: DownloadTagView.Tail) {
        let isNew = rect != target
        (target, self.tip, self.tail) = (rect, tip, tail)
        if goesThere {
            goesThere = false
            setOff(damping: AereMotion.Timing.InkSettle.quietDamping, omega: AereMotion.Timing.InkSettle.quietOmega)
        } else if isNew {
            clock.stop()
            settleIn()
        }
        arrange()
    }

    private func setOff(damping: Double, omega: Double) {
        let from = [shown.minX, shown.minY, shown.maxX, shown.maxY]
        let to = [target.minX, target.minY, target.maxX, target.maxY]
        let speeds = edges.isEmpty ? [0, 0, 0, 0] : edges.map { $0.velocity(at: elapsed) }
        edges = zip(zip(from, to), speeds).map { SplitSpringMath.Edge(from: $0.0, to: $0.1, velocity: $1, damping: damping, omega: omega) }
        elapsed = 0
        placeRows(\.from)
        movesStarted += 1
        clock.start(in: self, limit: 2 * T.length)
    }

    private func step(_ seconds: TimeInterval) {
        elapsed += seconds
        guard elapsed < T.length, edges.count == 4 else { return clock.finish() }
        let now = edges.map { $0.value(at: elapsed) }
        shown = NSRect(x: now[0], y: now[1], width: max(0, now[2] - now[0]), height: max(0, now[3] - now[1]))
        placeRows { $0.value(at: elapsed) }
        arrange()
    }

    private func land() {
        settleIn()
        arrange()
    }

    /// Everything is where it was going.
    private func settleIn() {
        shown = target
        placeRows(\.to)
        edges = []
        rows = [:]
    }

    private func placeRows(_ top: (SplitSpringMath.Edge) -> CGFloat) {
        guard !rows.isEmpty else { return }
        for (index, cell) in list.cells where items.indices.contains(index) {
            if let edge = rows[items[index].id] { cell.frame.origin.y = top(edge) }
        }
    }

    /// The view is as big as the card is and will be, with its tail; what is on it stands at its top, the footer at its bottom.
    private func arrange() {
        let outer = shown.union(target).union(NSRect(x: tip.x - 1, y: tip.y - 1, width: 2, height: 2)).insetBy(dx: -2, dy: -2).integral
        if frame != outer { frame = outer }
        let off = AereTheme.compactShadowOffset
        face = NSRect(x: shown.minX - outer.minX + 1, y: shown.minY - outer.minY + 1, width: max(0, shown.width - off - 2),
                      height: max(0, shown.height - off - 2))
        paper.frame = face.insetBy(dx: min(2, face.width / 2), dy: min(2, face.height / 2))
        // (As wide as it will be: words don't break anew on the way.)
        let width = target.width - off - 6
        footer.frame = NSRect(x: 0, y: paper.bounds.height - DownloadsMenuFooter.height, width: width, height: DownloadsMenuFooter.height)
        list.frame = NSRect(x: 2, y: Self.top, width: width - 4, height: max(0, footer.frame.minY - Self.top))
        emptyLabel.frame = NSRect(x: 12, y: Self.top + (Self.emptyHeight - 18) / 2 + 2, width: width - 24, height: 18)
        for row in leaving { row.ghost.frame.origin.y = row.top - outer.minY - paper.frame.minY }
        needsDisplay = true
    }

    override var faceRect: NSRect { face }

    /// What its tail points at, in its own coordinates.
    private var ownTip: CGPoint { CGPoint(x: tip.x - frame.minX, y: tip.y - frame.minY) }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, face.width > 20, face.height > 20 else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: DownloadTagView.identifier)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ScribbleCardPainter.drawCard(ctx, rect: face, seed: seed, dark: dark, radius: AereTheme.compactCornerRadius,
                                     offset: AereTheme.compactShadowOffset)
        DownloadTagView.drawTail(ctx, tail, from: face, to: ownTip, seed: seed, dark: dark)
    }

    // MARK: Keys

    override var acceptsFirstResponder: Bool { true }

    /// ↓ goes to the rows, as from the Library's search field.
    override func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        if plain, event.keyCode == 125, !items.isEmpty, list.keyboard.focus() { return }
        super.keyDown(with: event)
    }

    override func overlayDidDismiss() {
        binding?.cancel()
        binding = nil
    }
}

// MARK: - Opening and closing

extension RecentDownloadsCard: OverlayChoreography {
    func playEntrance() {
        let note = note
        self.note = nil
        guard let settle = InkSettle(in: self) else { return }
        self.settle = settle
        wantsLayer = true
        layer?.allowsGroupOpacity = true
        if settle.reduced {
            settle.fadeIn(self)
        } else if let note {
            grewOutOfNote = true
            shown = note.rect
            setOff(damping: T.growDamping, omega: T.growOmega)
            arrange()
            for view in [list, emptyLabel, footer] where !view.isHidden { settle.fadeIn(view) }
            if let words = note.words {
                words.frame.origin = .zero
                paper.addSubview(words)
                settle.leave(words)
            }
        } else {
            settle.grow(self, from: T.openScale, about: ownTip)
            settle.fadeIn(self, over: T.openFade)
        }
        settle.start()
    }

    func playExit(_ done: @escaping () -> Void) {
        // It goes from where it is.
        clock.stop()
        guard let plan = AereMotion.plan(.overlayOut, window: window), let layer else {
            settle?.finish()
            return done()
        }
        let now = layer.presentation()
        let opacity = now?.opacity ?? 1, pose = now?.transform ?? CATransform3DIdentity
        settle?.finish()
        let run = LibraryDrawerRun { [weak self] in
            self?.exit = nil
            done()
        }
        exit = run
        run.add(layer, "opacity", from: opacity, to: Float(0), duration: T.close, curve: .linear)
        if !plan.reduced {
            run.add(layer, "transform", from: NSValue(caTransform3D: pose),
                    to: NSValue(caTransform3D: InkSettle.scaled(layer, to: T.closeScale, about: ownTip)), duration: T.close)
        }
        run.start()
    }

    func landMotion() {
        clock.finish()
        settle?.finish()
        exit?.finish()
    }
}

// MARK: - The footer

/// "Library", and the downloads folder.
final class DownloadsMenuFooter: FlippedDrawnView {
    static let height: CGFloat = 42

    let library = DownloadsMenuLibraryRow()
    let folder = ScribbleIconButton(glyph: .folder, identifier: "aere.downloadsMenu.openFolder", label: "Open Downloads Folder")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        [library, folder].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        // (The folder stands under the rows' last buttons.)
        folder.frame = NSRect(x: bounds.width - 34, y: 9, width: 28, height: 28)
        library.frame = NSRect(x: 2, y: 6, width: max(0, folder.frame.minX - 6), height: 34)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let line = ScribblePen.linePoints(from: CGPoint(x: 10, y: 2), to: CGPoint(x: bounds.width - 10, y: 2),
                                          seed: AereTheme.seed(for: "aere.downloadsMenu"), wobble: 0.3)
        ctx.addPath(ScribblePen.curve(through: line).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance)))
        ctx.setLineWidth(AereTheme.hairline)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }
}

/// The way to the whole Library: its shelf and its name.
final class DownloadsMenuLibraryRow: PressableRowView {
    var onPress: (() -> Void)?
    private let seed = AereTheme.seed(for: "aere.downloadsMenu.library")

    init() {
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.downloadsMenu.library", label: "Library")
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func activate(byPointer pointer: Bool) { onPress?() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        if isHovering {
            ctx.addPath(ScribblePen.roughRoundedRect(bounds.insetBy(dx: 2, dy: 2), radius: 8, seed: seed, wobble: 0.5, outline: false).cgPath)
            ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.35)!)
            ctx.fillPath()
        }
        // (Under the rows' file tags, its name under theirs.)
        ctx.addPath(ScribbleGlyph.library.path(in: CGRect(x: 11, y: bounds.midY - 12, width: 24, height: 24), seed: seed))
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(ScribbleIconButton.defaultLineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        let name = NSAttributedString(string: "Library", attributes: [
            .font: AereTheme.nsBodyFont(size: 13, weight: .semibold), .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark),
        ])
        name.draw(at: CGPoint(x: 48, y: bounds.midY - name.size().height / 2))
    }
}

//
//  ArtifactShelfView.swift
//  Aere Browser
//
//  (Agent experience PR C) The Artifacts shelf at the top of the threads panel's list (design.md "Artifacts shelf"):
//  the heading ("⌄ ARTIFACTS · 6", folds; "All" opens the grid), then a row of 166 × 130 cards that scrolls sideways
//  (a sideways swipe, or the arrow buttons), the newest change first. It is one row of the panel's table, so it scrolls
//  with the threads; the panel keeps this one view, so its place and its motion survive a reload.
//
//  - A new artifact's card slides in at the front (Reduce Motion: it appears). An updated one moves to the front and
//    wears a red "v4" tick for 2 s.
//  - A thread's "▤ 2" chip shows only that thread's ("ARTIFACTS BY T3 · 2"); "Show all" goes back.
//  - While a query is in the search field: only the matches, unfolded ("ARTIFACTS · 1 MATCH").
//  - Only the cards in view (and one on each side) have views.
//
//  `ArtifactCardView` draws a card here and in the grid (ArtifactGridView.swift).
//

import AppKit
import SwiftUI

/// One artifact's card: its picture (or its kind's glyph on paper), the title and a quiet line or two. Click: open.
final class ArtifactCardView: PressableRowView {
    enum Style { case shelf, grid }

    let style: Style
    private(set) var item: ArtifactListItem?
    private(set) var query = ""
    var onOpen: ((UUID) -> Void)?
    var menuProvider: ((UUID, NSView) -> NSMenu?)?
    /// Custom thumbnail lookup (used for remote Mac artifacts); nil falls back to local `AereArtifacts`.
    var imageProvider: ((UUID) -> NSImage?)?
    /// The red "v4" mark of a card an agent just updated.
    var tick: String? {
        didSet {
            guard tick != oldValue else { return }
            setAccessibilityValue(tick.map { "updated to \($0)" } ?? "")
            needsDisplay = true
        }
    }

    static let shelfSize = NSSize(width: 166, height: 130)
    static let shelfPicture: CGFloat = 92

    init(style: Style) {
        self.style = style
        super.init(frame: NSRect(origin: .zero, size: Self.shelfSize))
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp("Opens it beside the chat")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// `aere.artifacts.card.a4` on the shelf, `aere.artifacts.grid.card.a4` in the grid.
    func configure(_ item: ArtifactListItem, query: String) {
        self.item = item
        self.query = query
        ScribbleLabels.identify(self, (style == .shelf ? "aere.artifacts.card." : "aere.artifacts.grid.card.") + item.handle, label: item.spoken)
        toolTip = "\(item.title)\n\(item.handle) · \(item.kind.label) · v\(item.version) · \(item.maker)"
        needsDisplay = true
    }

    override func activate(byPointer pointer: Bool) { if let item { onOpen?(item.id) } }
    /// (Tests) Presses it.
    func performClick(_ sender: Any?) { activate(byPointer: true) }
    override func menu(for event: NSEvent) -> NSMenu? { item.flatMap { menuProvider?($0.id, self) } }

    /// A grid card's picture, and its whole height, at `width`.
    static func gridPicture(width: CGFloat) -> CGFloat { (width * 0.57).rounded() }
    static func gridHeight(width: CGFloat) -> CGFloat { gridPicture(width: width) + 64 }

    /// "2h" on the shelf, after the title; "a4 · Page · v2" and "by t1 · 12m" in the grid.
    var lines: [String] {
        guard let item else { return [] }
        let ago = AgentsSideRowView.ago(item.updatedAt)
        return style == .shelf ? [ago] : ["\(item.handle) · \(item.kind.label) · v\(item.version)", "\(item.maker) · \(ago)"]
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let item, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: item.id.uuidString)
        let face = bounds.insetBy(dx: 1, dy: 1)
        let radius: CGFloat = style == .shelf ? 12 : 9
        let outline = ScribblePen.roughRoundedRect(face, radius: radius, seed: seed, wobble: 0.3, outline: false).cgPath
        let pictureHeight = style == .shelf ? Self.shelfPicture : Self.gridPicture(width: bounds.width)
        let picture = CGRect(x: 0, y: 0, width: bounds.width, height: pictureHeight)
        ctx.addPath(outline)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fillPath()
        ctx.saveGState()
        ctx.addPath(outline)
        ctx.clip()
        drawPicture(item, in: picture, ctx: ctx, dark: dark, seed: seed)
        ctx.restoreGState()
        ctx.setStrokeColor(AereTheme.Swatch.rule.cgColor(dark: dark))
        ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: 1.5, y: picture.maxY - 0.5))
        ctx.addLine(to: CGPoint(x: bounds.width - 1.5, y: picture.maxY - 0.5))
        ctx.strokePath()
        drawText(item, below: picture.maxY, ctx: ctx, dark: dark, seed: seed)
        ctx.addPath(ScribblePen.roughRoundedRect(face, radius: radius, seed: seed, wobble: 0.3, outline: true).cgPath)
        ctx.setStrokeColor((isHovering ? AereTheme.Swatch.inkSecondary : AereTheme.Swatch.rule).cgColor(dark: dark))
        ctx.setLineWidth(1.2)
        ctx.strokePath()
        if item.isPinned { drawPin(dark: dark, ctx: ctx) }
        if style == .shelf, item.isNew, tick == nil { drawNew(dark: dark, ctx: ctx, shifted: item.isPinned) }
        if let tick { drawTick(tick, ctx: ctx, dark: dark, seed: seed) }
    }

    /// The thumbnail filling the top of the card (cut at the bottom, as a page is), or the kind's glyph on paper.
    private func drawPicture(_ item: ArtifactListItem, in rect: CGRect, ctx: CGContext, dark: Bool, seed: Int) {
        ctx.setFillColor((style == .shelf ? AereTheme.Swatch.field : AereTheme.Swatch.paper).cgColor(dark: dark))
        ctx.fill(rect)
        if let image = imageProvider?(item.id) ?? (imageProvider == nil ? AereArtifacts.artifact(item.id).flatMap(ArtifactLook.picture) : nil) {
            ctx.saveGState()
            ctx.clip(to: rect)
            ArtifactLook.fill(rect, with: image)
            ctx.restoreGState()
            return
        }
        let side: CGFloat = 34
        ctx.addPath(ArtifactLook.glyph(item.kind).path(in: CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side), seed: seed))
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
        ctx.setLineWidth(1.5)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }

    private func drawText(_ item: ArtifactListItem, below top: CGFloat, ctx: CGContext, dark: Bool, seed: Int) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        func title(_ font: NSFont) -> NSAttributedString {
            let text = NSMutableAttributedString(attributedString: ProjectThreadsRowView.highlighted(item.title, query: query, font: font, color: .ink))
            text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
            return text
        }
        if style == .shelf {
            // One line: the title, and when it changed at the right.
            let time = NSAttributedString(string: lines.first ?? "", attributes: [.font: AereTheme.nsBodyFont(size: 13.5),
                                                                                 .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark)])
            let timeWidth = ceil(time.size().width)
            time.draw(at: NSPoint(x: bounds.width - 11 - timeWidth, y: top + 9))
            title(AereTheme.nsBodyFont(size: 13.5, weight: .medium)).draw(
                with: NSRect(x: 11, y: top + 9, width: max(0, bounds.width - 22 - 8 - timeWidth), height: 18),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            return
        }
        let inset: CGFloat = 10
        title(AereTheme.nsBodyFont(size: 13, weight: .semibold)).draw(
            with: NSRect(x: inset, y: top + 7, width: bounds.width - 2 * inset, height: 18), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        var y = top + 26
        for (index, line) in lines.enumerated() {
            var x = inset
            if index == 0 {
                ctx.addPath(ArtifactLook.glyph(item.kind).path(in: CGRect(x: inset - 3, y: y - 1, width: 16, height: 16), seed: seed))
                ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
                ctx.setLineWidth(1)
                ctx.strokePath()
                x += 15
            }
            let text = NSMutableAttributedString(attributedString: ProjectThreadsRowView.highlighted(
                line, query: index == 0 && item.handle.contains(ProjectThreadsSearch.fold(query)) ? query : "",
                font: AereTheme.nsBodyFont(size: 11), color: .inkSecondary))
            text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
            text.draw(with: NSRect(x: x, y: y, width: bounds.width - inset - x, height: 14), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            y += 16
        }
    }

    /// Subtle pin mark at the picture's top left for pinned foundation artifacts.
    private func drawPin(dark: Bool, ctx: CGContext) {
        let box = CGRect(x: 8, y: 8, width: 18, height: 18)
        ctx.addPath(CGPath(roundedRect: box, cornerWidth: 6, cornerHeight: 6, transform: nil))
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(CGPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 5.5, cornerHeight: 5.5, transform: nil))
        ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
        ctx.setLineWidth(1)
        ctx.strokePath()
        if let symbol = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: nil) {
            let tinted = symbol.withSymbolConfiguration(.init(pointSize: 9.5, weight: .semibold)) ?? symbol
            let tint = AereTheme.Swatch.accent.resolved(dark: dark)
            let drawRect = NSRect(x: box.midX - 5, y: box.midY - 5, width: 10, height: 10)
            let painted = NSImage(size: drawRect.size, flipped: false) { rect in
                tinted.draw(in: rect)
                tint.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            painted.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    /// (Roomier project page) "New", at the picture's top left: its thread finished and wasn't looked at since.
    private func drawNew(dark: Bool, ctx: CGContext, shifted: Bool = false) {
        let label = NSAttributedString(string: "New", attributes: [.font: AereTheme.nsBodyFont(size: 11.5, weight: .semibold),
                                                                   .foregroundColor: AereTheme.Swatch.card.resolved(dark: dark)])
        let size = label.size()
        let box = CGRect(x: shifted ? 30 : 8, y: 8, width: ceil(size.width) + 14, height: 18)
        ctx.addPath(CGPath(roundedRect: box, cornerWidth: 6, cornerHeight: 6, transform: nil))
        ctx.setFillColor(AereTheme.Swatch.unread.cgColor(dark: dark))
        ctx.fillPath()
        label.draw(at: CGPoint(x: box.minX + 7, y: box.midY - size.height / 2))
    }

    /// A red mark with a check and "v4", at the picture's top right.
    private func drawTick(_ text: String, ctx: CGContext, dark: Bool, seed: Int) {
        let label = NSAttributedString(string: text, attributes: [.font: AereTheme.nsBodyFont(size: 10.5, weight: .bold),
                                                                  .foregroundColor: AereTheme.Swatch.onInk.resolved(dark: dark)])
        let size = label.size()
        let box = CGRect(x: bounds.width - size.width - 28, y: 6, width: size.width + 22, height: 17)
        ctx.addPath(ScribblePen.roughRoundedRect(box, radius: 8, seed: seed, wobble: 0.3, outline: false).cgPath)
        ctx.setFillColor(AereTheme.Swatch.accent.cgColor(dark: dark))
        ctx.fillPath()
        ctx.move(to: CGPoint(x: box.minX + 6, y: box.midY))
        ctx.addLine(to: CGPoint(x: box.minX + 8.5, y: box.midY + 3))
        ctx.addLine(to: CGPoint(x: box.minX + 13, y: box.midY - 3.5))
        ctx.setStrokeColor(AereTheme.Swatch.onInk.cgColor(dark: dark))
        ctx.setLineWidth(1.6)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        label.draw(at: CGPoint(x: box.minX + 16, y: box.midY - size.height / 2))
    }
}

/// What the shelf shows.
struct ArtifactShelfState: Equatable {
    var items: [ArtifactListItem] = []
    var isFolded = false
    /// The thread whose chip filters the shelf ("t3").
    var madeBy: String?
    var query = ""

    /// "Artifacts · 6", "Artifacts by t3 · 2", "Artifacts · 1 match".
    var heading: String {
        let name = madeBy.map { "Artifacts by \($0)" } ?? "Artifacts"
        guard !query.isEmpty else { return "\(name) · \(items.count)" }
        return "\(name) · \(items.count) \(items.count == 1 ? "match" : "matches")"
    }

    /// A search, or a thread's chip, shows its cards whatever the fold says.
    var showsCards: Bool { !isFolded || !query.isEmpty || madeBy != nil }
}

final class ArtifactShelfView: FlippedDrawnView {
    let heading = ArtifactShelfHeadingView()
    /// "All" (the grid), or "Show all" while a thread's chip filters the shelf.
    let allButton = ArtifactLinkButton(identifier: "aere.artifacts.shelf.all")
    let previousButton = ArtifactArrowButton(forward: false, identifier: "aere.artifacts.shelf.previous", label: "Earlier artifacts")
    let nextButton = ArtifactArrowButton(forward: true, identifier: "aere.artifacts.shelf.next", label: "More artifacts")
    private let scroll = ArtifactShelfScrollView()
    private let strip = FlippedView()
    private var cards: [UUID: ArtifactCardView] = [:]
    private(set) var state = ArtifactShelfState()
    /// Cards wearing a tick, and its text.
    private(set) var ticks: [UUID: String] = [:]
    private var tickTasks: [UUID: Task<Void, Never>] = [:]

    var onOpen: ((UUID) -> Void)?
    var menuProvider: ((UUID, NSView) -> NSMenu?)?
    /// Custom thumbnail lookup (used for remote Mac artifacts); nil falls back to local `AereArtifacts`.
    var imageProvider: ((UUID) -> NSImage?)? {
        didSet { cards.values.forEach { $0.imageProvider = imageProvider; $0.needsDisplay = true } }
    }
    var onFold: (() -> Void)?
    var onAll: (() -> Void)?
    var onShowAll: (() -> Void)?

    static let headingHeight: CGFloat = 40
    static let padding: CGFloat = 20
    static let gap: CGFloat = 12
    /// How long the red tick stays.
    static var tickSeconds: TimeInterval = 2

    static func height(for state: ArtifactShelfState) -> CGFloat {
        state.showsCards ? headingHeight + 2 + ArtifactCardView.shelfSize.height + 4 : headingHeight
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.artifacts.shelf", label: "Artifacts")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.horizontalScrollElasticity = .automatic
        scroll.verticalScrollElasticity = .none
        scroll.documentView = strip
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
                                               object: scroll.contentView)
        heading.onPress = { [weak self] in self?.onFold?() }
        allButton.onPress = { [weak self] in
            guard let self else { return }
            if self.state.madeBy == nil { self.onAll?() } else { self.onShowAll?() }
        }
        previousButton.onPress = { [weak self] in self?.page(forward: false) }
        nextButton.onPress = { [weak self] in self?.page(forward: true) }
        [heading, allButton, scroll, previousButton, nextButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Redraws visible cards (e.g. when remote thumbnails finish loading).
    func refreshCards() { cards.values.forEach { $0.needsDisplay = true } }

    /// The cards that have views, left to right (tests and VoiceOver).
    var shownCards: [ArtifactCardView] { cards.values.sorted { $0.frame.minX < $1.frame.minX } }
    var titles: [String] { state.items.map(\.title) }

    /// Shows `state`. `new` cards slide in, `updated` ones wear the tick (an agent's changes, not a search or a filter).
    func show(_ state: ArtifactShelfState, new: Set<UUID> = [], updated: Set<UUID> = []) {
        let before = self.state
        self.state = state
        for item in state.items where updated.contains(item.id) { startTick(item) }
        guard before != state || !updated.isEmpty else {
            cards.values.forEach { $0.needsDisplay = true }  // "2h" moves on
            return
        }
        heading.show(state.heading, count: state.items.count, folded: !state.showsCards)
        let filtered = state.madeBy != nil
        ScribbleLabels.identify(allButton, filtered ? "aere.artifacts.shelf.showAll" : "aere.artifacts.shelf.all",
                                label: filtered ? "Show all artifacts" : "All artifacts")
        allButton.title = filtered ? "Show all" : "All"
        for view in [scroll, previousButton, nextButton] { view.isHidden = !state.showsCards }
        // Another query or filter starts at the left; so does an agent's change when the shelf was there already.
        if before.query != state.query || before.madeBy != state.madeBy { scrollTo(0) }
        let places = Dictionary(uniqueKeysWithValues: cards.map { ($0.key, $0.value.frame.minX) })
        needsLayout = true
        needsDisplay = true
        guard window != nil else { return }
        layoutSubtreeIfNeeded()
        if !new.isEmpty || !updated.isEmpty { playArrivals(new: new, from: places) }
    }

    // MARK: Motion

    /// New cards slide in from the left while the others make room. Reduce Motion (and a window not on screen): they
    /// are simply there.
    private func playArrivals(new: Set<UUID>, from places: [UUID: CGFloat]) {
        guard state.showsCards, let plan = AereMotion.plan(.sidebarRows, window: window), !plan.reduced else { return }
        var steps: [AereMotion.Step] = []
        for (id, card) in cards {
            guard let layer = card.layer else { continue }
            if let old = places[id] {
                let dx = old - card.frame.minX
                if abs(dx) > 0.5 { steps.append(.init(layer: layer, keyPath: "transform.translation.x", from: dx, to: CGFloat(0))) }
            } else if new.contains(id) {
                steps.append(.init(layer: layer, keyPath: "transform.translation.x", from: -ArtifactCardView.shelfSize.width, to: CGFloat(0)))
                steps.append(.init(layer: layer, keyPath: "opacity", from: Float(0), to: Float(1)))
            }
        }
        if !steps.isEmpty { AereMotion.start(.sidebarRows, plan: plan, steps: steps) }
    }

    private func startTick(_ item: ArtifactListItem) {
        ticks[item.id] = "v\(item.version)"
        cards[item.id]?.tick = ticks[item.id]
        tickTasks[item.id]?.cancel()
        let id = item.id, seconds = Self.tickSeconds
        tickTasks[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            self.ticks[id] = nil
            self.tickTasks[id] = nil
            self.cards[id]?.tick = nil
        }
    }

    // MARK: Scrolling

    private func x(of index: Int) -> CGFloat { Self.padding + CGFloat(index) * (ArtifactCardView.shelfSize.width + Self.gap) }
    private var contentWidth: CGFloat { max(scroll.frame.width, x(of: state.items.count) - Self.gap + Self.padding) }
    private var offset: CGFloat { scroll.contentView.bounds.minX }
    private var maxOffset: CGFloat { max(0, contentWidth - scroll.frame.width) }

    @objc private func scrolled() { tile() }

    private func scrollTo(_ x: CGFloat) {
        scroll.contentView.scroll(to: NSPoint(x: min(max(0, x), maxOffset), y: 0))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// Scrolls to the artifact's card (nil: it isn't on the shelf).
    func reveal(_ id: UUID) -> ArtifactCardView? {
        guard let index = state.items.firstIndex(where: { $0.id == id }) else { return nil }
        let left = x(of: index), right = left + ArtifactCardView.shelfSize.width
        if left - Self.padding < offset { scrollTo(left - Self.padding) } else if right + Self.padding > offset + scroll.frame.width {
            scrollTo(right + Self.padding - scroll.frame.width)
        }
        tile()
        return cards[id]
    }

    /// The arrow buttons: as many whole cards as fit.
    private func page(forward: Bool) {
        let step = ArtifactCardView.shelfSize.width + Self.gap
        let cardsPerPage = max(1, floor((scroll.frame.width - Self.padding) / step))
        scrollTo(offset + (forward ? 1 : -1) * cardsPerPage * step)
        tile()
    }

    /// Makes the cards in view (one more on each side), drops the others.
    private func tile() {
        previousButton.isHidden = !state.showsCards || offset < 1
        nextButton.isHidden = !state.showsCards || offset > maxOffset - 1
        guard state.showsCards, !state.items.isEmpty else {
            cards.values.forEach { $0.removeFromSuperview() }
            cards = [:]
            return
        }
        let step = ArtifactCardView.shelfSize.width + Self.gap
        let first = max(0, Int((offset - Self.padding) / step) - 1)
        let last = min(state.items.count - 1, Int((offset + scroll.frame.width) / step) + 1)
        let wanted = first <= last ? state.items[first...last] : []
        let ids = Set(wanted.map(\.id))
        for (id, card) in cards where !ids.contains(id) {
            card.removeFromSuperview()
            cards[id] = nil
        }
        for (index, item) in zip(first..., wanted) {
            let card = cards[item.id] ?? makeCard(item.id)
            card.frame = NSRect(origin: NSPoint(x: x(of: index), y: 0), size: ArtifactCardView.shelfSize)
            if card.item != item || card.query != state.query { card.configure(item, query: state.query) }
            card.tick = ticks[item.id]
        }
    }

    private func makeCard(_ id: UUID) -> ArtifactCardView {
        let card = ArtifactCardView(style: .shelf)
        card.onOpen = { [weak self] id in self?.onOpen?(id) }
        card.menuProvider = { [weak self] id, card in self?.menuProvider?(id, card) }
        card.imageProvider = imageProvider
        cards[id] = card
        strip.addSubview(card)
        return card
    }

    override func layout() {
        super.layout()
        let height = Self.headingHeight
        let allWidth = allButton.preferredWidth
        allButton.frame = NSRect(x: bounds.width - Self.padding - allWidth + 6, y: 9, width: allWidth, height: 22)
        heading.frame = NSRect(x: 0, y: 0, width: max(0, allButton.frame.minX - 4), height: height)
        scroll.frame = NSRect(x: 0, y: height + 2, width: bounds.width, height: ArtifactCardView.shelfSize.height)
        strip.frame = NSRect(x: 0, y: 0, width: contentWidth, height: ArtifactCardView.shelfSize.height)
        if offset > maxOffset { scrollTo(maxOffset) }
        let side: CGFloat = 26
        let y = scroll.frame.minY + (ArtifactCardView.shelfPicture - side) / 2
        previousButton.frame = NSRect(x: 5, y: y, width: side, height: side)
        nextButton.frame = NSRect(x: bounds.width - side - 5, y: y, width: side, height: side)
        tile()
    }
}

/// Scrolls sideways only: an up-and-down wheel goes on to the panel's list.
private final class ArtifactShelfScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) || event.scrollingDeltaX == 0 && event.phase.isEmpty && event.momentumPhase.isEmpty {
            nextResponder?.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

/// The table's row around the panel's one shelf view (the table may make and drop rows; the shelf stays).
final class ArtifactShelfHostView: FlippedView {
    private let shelf: ArtifactShelfView

    init(_ shelf: ArtifactShelfView) {
        self.shelf = shelf
        super.init(frame: .zero)
        addSubview(shelf)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        if shelf.superview === self { shelf.frame = bounds }
    }
}

/// "Artifacts · 6 ⌄", like the groups' headings; a click folds the shelf.
final class ArtifactShelfHeadingView: FlippedDrawnView {
    private let label = NSTextField(labelWithString: "")
    private(set) var isFolded = false
    var onPress: (() -> Void)?

    init() {
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.artifacts.shelf.heading", label: "Artifacts")
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        label.setAccessibilityElement(false)
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var text: String { label.stringValue }

    func show(_ text: String, count: Int, folded: Bool) {
        isFolded = folded
        label.attributedStringValue = ProjectThreadsHeadingView.styled(text, red: false)
        setAccessibilityLabel(text)
        setAccessibilityValue(String(count))
        setAccessibilityExpanded(!folded)
        setAccessibilityHelp(folded ? "Folded. Press to show." : "Press to fold.")
        needsLayout = true
        needsDisplay = true
    }

    /// (Tests) Presses it.
    func performClick(_ sender: Any?) { onPress?() }
    override func accessibilityPerformPress() -> Bool { onPress?(); return true }
    override func hitTest(_ point: NSPoint) -> NSView? { !isHidden && frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() } }

    override func layout() {
        super.layout()
        let width = min(ceil(label.attributedStringValue.size().width) + 6, max(0, bounds.width - ProjectThreadsHeadingView.textX - 18))
        label.frame = NSRect(x: ProjectThreadsHeadingView.textX, y: 11, width: width, height: 18)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ProjectThreadsHeadingView.drawChevron(ctx, after: label.frame, folded: isFolded, swatch: .inkSecondary,
                                              dark: AereTheme.Swatch.isDark(effectiveAppearance))
    }
}

/// A small text button ("All", "Show all", "Threads").
final class ArtifactLinkButton: FlippedDrawnView {
    private let label = ScribbleLabels.body("", size: 14, swatch: .inkSecondary)
    /// A back arrow before the words (the grid's way back).
    private let showsArrow: Bool
    var onPress: (() -> Void)?

    init(identifier: String, title: String = "", arrow: Bool = false) {
        showsArrow = arrow
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: title)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        label.setAccessibilityElement(false)
        addSubview(label)
        self.title = title
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var title: String {
        get { label.stringValue }
        set {
            label.stringValue = newValue
            needsLayout = true
        }
    }

    var preferredWidth: CGFloat { ceil(label.attributedStringValue.size().width) + 12 + (showsArrow ? 20 : 0) }

    /// (Tests) Presses it.
    func performClick(_ sender: Any?) { onPress?() }
    override func accessibilityPerformPress() -> Bool { onPress?(); return true }
    override func hitTest(_ point: NSPoint) -> NSView? { !isHidden && frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() } }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func layout() {
        super.layout()
        let h = ceil(label.fittingSize.height)
        let left: CGFloat = showsArrow ? 24 : 4
        label.frame = NSRect(x: left, y: (bounds.height - h) / 2, width: max(0, bounds.width - left), height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard showsArrow, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.addPath(ScribbleGlyph.back.path(in: CGRect(x: 0, y: bounds.midY - 10, width: 20, height: 20), seed: 5))
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance)))
        ctx.setLineWidth(1.5)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}

/// The shelf's round arrow buttons, over its first and last card.
final class ArtifactArrowButton: FlippedDrawnView {
    private let forward: Bool
    var onPress: (() -> Void)?

    init(forward: Bool, identifier: String, label: String) {
        self.forward = forward
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: label)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        toolTip = label
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// (Tests) Presses it.
    func performClick(_ sender: Any?) { onPress?() }
    override func accessibilityPerformPress() -> Bool { onPress?(); return true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() } }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ScribbleCardPainter.drawCard(ctx, rect: bounds.insetBy(dx: 1, dy: 1), seed: forward ? 11 : 12, dark: dark, radius: bounds.width / 2 - 1,
                                     offset: 0, face: .card, lineWidth: 1.4, wobble: 0.3)
        let c = CGPoint(x: bounds.midX, y: bounds.midY), d: CGFloat = forward ? 1 : -1
        ctx.move(to: CGPoint(x: c.x - 2 * d, y: c.y - 4))
        ctx.addLine(to: CGPoint(x: c.x + 2 * d, y: c.y))
        ctx.addLine(to: CGPoint(x: c.x - 2 * d, y: c.y + 4))
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(1.6)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}

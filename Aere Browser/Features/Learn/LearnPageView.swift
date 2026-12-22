//
//  LearnPageView.swift
//  Aere Browser
//
//  (Learn Aere, docs/features/learn-aere.md) The Learn Aere page: every move on a card with its picture, name and keys, in
//  groups, with a search. A card's picture moves while the pointer or the keyboard is on it; a click opens the move with its
//  picture large, what it does, how to do it and "Show Me in My Tabs". A red stamp marks the moves this person has used.
//    `aere.learn.page` / `.search` / `.count` / `.fiveMoves`
//    `aere.learn.group.<all|group>`     the list at the left
//    `aere.learn.card.<move>`           a card (its value: "done" once used)
//    `aere.learn.detail` with `.back` / `.previous` / `.next` / `.showMe`
//

import AppKit

final class LearnPageView: FlippedDrawnView, NSTextFieldDelegate {
    private static let railWidth: CGFloat = 174
    /// Narrower than this the page has no list at the left.
    private static let railNeeds: CGFloat = 600

    var onShowMe: ((AereMove) -> Void)?
    var onFiveMoves: (() -> Void)?

    private let titleLabel = ScribbleLabels.title("Learn Aere", size: 23)
    private let countLabel = ScribbleLabels.body("", size: 12.5, swatch: .settingsInkSecondary, weight: .medium)
    private var groupButtons: [LearnGroupButton] = []
    private let fiveMovesButton = ScribbleNSButton.make("Five Quick Moves", identifier: "aere.learn.fiveMoves", style: .secondary, target: nil, action: nil)
    private let searchBox = LearnSearchBox()
    private let scroll = NSScrollView()
    private let list = FlippedDrawnView()
    private var headings: [AereMoveGroup: NSTextField] = [:]
    private(set) var cards: [AereMove: LearnMoveCard] = [:]
    private let nothingLabel = SettingsText.wrapping(ScribbleLabels.body("Nothing by that name. Try a plainer word, like “video” or “tabs”.", size: 14,
                                                                         swatch: .settingsInkSecondary))
    private(set) var detail: LearnMoveView?
    /// The group shown (nil: every one).
    private(set) var group: AereMoveGroup?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    var searchField: NSTextField { searchBox.field }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        ScribbleLabels.identify(self, "aere.learn.page", label: "Learn Aere")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        countLabel.setAccessibilityIdentifier("aere.learn.count")
        groupButtons = [LearnGroupButton(group: nil)] + AereMoveGroup.allCases.map { LearnGroupButton(group: $0) }
        for button in groupButtons {
            button.target = self
            button.action = #selector(groupPressed(_:))
        }
        fiveMovesButton.look = .flat
        fiveMovesButton.target = self
        fiveMovesButton.action = #selector(fiveMovesPressed)
        searchBox.field.delegate = self
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = list
        scroll.contentView.postsBoundsChangedNotifications = true
        for group in AereMoveGroup.allCases {
            let heading = ScribbleLabels.title(group.title, size: 17)
            headings[group] = heading
            list.addSubview(heading)
        }
        for move in AereMove.allCases {
            let card = LearnMoveCard(move)
            card.target = self
            card.action = #selector(cardPressed(_:))
            cards[move] = card
            list.addSubview(card)
        }
        list.addSubview(nothingLabel)
        ([titleLabel, countLabel, fiveMovesButton, searchBox, scroll] as [NSView] + groupButtons).forEach(addSubview)
        func observe(_ name: Notification.Name, _ object: Any? = nil, _ body: @escaping @MainActor (LearnPageView) -> Void) {
            let center = NotificationCenter.default
            observers.append((center, center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { body(self) } }
            }))
        }
        observe(AereMoveLog.didChangeNotification) { if $0.window != nil { $0.refresh() } }
        observe(AereSettings.didChangeNotification) { if $0.window != nil { $0.refresh() } }
        observe(NSView.boundsDidChangeNotification, scroll.contentView) { $0.drawPicturesInSight() }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit { observers.forEach { $0.removeObserver($1) } }

    override var mouseDownCanMoveWindow: Bool { false }

    /// Out of the window it wasn't kept up to date.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { refresh() }
    }

    // MARK: Contents

    /// What the search and the group leave, in the page's order.
    var shownMoves: [AereMove] {
        let query = searchField.stringValue
        return AereMove.allCases.filter { (group == nil || $0.group == group || !query.isEmpty) && $0.matches(query) }
    }

    /// Reads the keys, words and stamps again.
    private func refresh() {
        let used = AereMoveLog.firstUses
        countLabel.stringValue = "\(AereMoveLog.usedCount) of \(AereMove.allCases.count) done"
        for button in groupButtons {
            let moves = button.group?.moves ?? AereMove.allCases
            button.count = (moves.count { used[$0.rawValue] != nil }, moves.count)
            button.isChosen = button.group == group && searchField.stringValue.isEmpty
        }
        for (move, card) in cards { card.refresh(isDone: used[move.rawValue] != nil) }
        detail?.refresh()
        needsLayout = true
    }

    @objc private func groupPressed(_ sender: LearnGroupButton) {
        group = sender.group
        searchField.stringValue = ""
        close()
        refresh()
        layoutSubtreeIfNeeded()
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    @objc private func fiveMovesPressed() { onFiveMoves?() }
    @objc private func cardPressed(_ sender: LearnMoveCard) { open(sender.move) }

    func controlTextDidChange(_ notification: Notification) {
        close()
        refresh()
        layoutSubtreeIfNeeded()
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// Return in the search opens the first move it found.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
        if !searchField.stringValue.isEmpty, let first = shownMoves.first { open(first) }
        return true
    }

    // MARK: One move

    /// Shows a move large, in place of the cards.
    func open(_ move: AereMove) {
        if let detail {
            detail.show(move)
        } else {
            let view = LearnMoveView(move)
            view.onBack = { [weak self] in self?.closeAndReturn() }
            view.onStep = { [weak self] step in self?.step(step) }
            view.onShowMe = { [weak self] move in self?.onShowMe?(move) }
            addSubview(view)
            detail = view
            scroll.isHidden = true
            searchBox.isHidden = true
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
        // Its card is hidden now: the keyboard goes on from the move's button.
        if let detail, window?.firstResponder === cards[move] { window?.makeFirstResponder(detail.showMeButton) }
        NSAccessibility.post(element: detail as Any, notification: .layoutChanged, userInfo: [.uiElements: [detail as Any]])
    }

    /// The move before or after, round the ends, within what the page shows.
    private func step(_ step: Int) {
        guard let detail else { return }
        let moves = shownMoves.contains(detail.move) ? shownMoves : AereMove.allCases
        guard let index = moves.firstIndex(of: detail.move) else { return }
        open(moves[(index + step + moves.count) % moves.count])
    }

    private func close() {
        detail?.removeFromSuperview()
        detail = nil
        scroll.isHidden = false
        searchBox.isHidden = false
        needsLayout = true
    }

    private func closeAndReturn() {
        guard let move = detail?.move else { return }
        close()
        layoutSubtreeIfNeeded()
        guard let card = cards[move], !card.isHidden else { return }
        list.scrollToVisible(card.frame.insetBy(dx: 0, dy: -20))
        // Whatever had the keyboard went with the move.
        if window?.firstResponder === window, !(window?.makeFirstResponder(card) ?? false) { window?.makeFirstResponder(searchField) }
    }

    /// Esc: the move closes, then the search empties. False when there was neither.
    func escape() -> Bool {
        if detail != nil {
            closeAndReturn()
            return true
        }
        guard !searchField.stringValue.isEmpty else { return false }
        searchField.stringValue = ""
        refresh()
        return true
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        let hasRail = bounds.width >= Self.railNeeds, rail = hasRail ? Self.railWidth : 0
        for view in [titleLabel, countLabel, fiveMovesButton] as [NSView] + groupButtons { view.isHidden = !hasRail }
        if hasRail {
            titleLabel.frame = NSRect(x: 18, y: 20, width: rail - 20, height: 30)
            countLabel.frame = NSRect(x: 19, y: 51, width: rail - 20, height: 18)
            for (index, button) in groupButtons.enumerated() {
                button.frame = NSRect(x: 10, y: 84 + CGFloat(index) * 31, width: rail - 14, height: 29)
            }
            let below = 84 + CGFloat(groupButtons.count) * 31 + 12
            let size = fiveMovesButton.intrinsicContentSize
            fiveMovesButton.frame = NSRect(x: 18, y: max(below, bounds.height - size.height - 18), width: min(rail - 22, size.width + 6), height: size.height)
        }
        let side: CGFloat = hasRail ? 16 : 14
        let area = NSRect(x: rail, y: 0, width: bounds.width - rail, height: bounds.height)
        searchBox.frame = NSRect(x: area.minX + side + 4, y: 17, width: max(80, area.width - 2 * side - 8), height: 36)
        scroll.frame = NSRect(x: area.minX, y: 62, width: area.width, height: max(0, bounds.height - 62))
        detail?.frame = area
        layoutCards(width: area.width, side: side)
        drawPicturesInSight()
        // What moved away from a still pointer hears of no exit.
        cards.values.forEach { $0.checkPointer() }
        groupButtons.forEach { $0.checkPointer() }
        needsDisplay = true
    }

    private func layoutCards(width: CGFloat, side: CGFloat) {
        let gap: CGFloat = 12, inner = max(120, width - 2 * side - 8)
        let columns = max(1, Int((inner + gap) / (178 + gap)))
        let cardWidth = ((inner - CGFloat(columns - 1) * gap) / CGFloat(columns)).rounded(.down)
        let shown = Set(shownMoves)
        var y: CGFloat = 4
        for group in AereMoveGroup.allCases {
            let moves = group.moves.filter(shown.contains)
            headings[group]?.isHidden = moves.isEmpty
            for move in group.moves where !shown.contains(move) { cards[move]?.isHidden = true }
            guard !moves.isEmpty else { continue }
            headings[group]?.frame = NSRect(x: side + 4, y: y, width: inner, height: 23)
            y += 31
            for start in stride(from: 0, to: moves.count, by: columns) {
                let line = moves[start..<min(start + columns, moves.count)].compactMap { cards[$0] }
                let height = line.map { $0.height(forPaper: cardWidth) }.max() ?? 0
                for (column, card) in line.enumerated() {
                    card.isHidden = false
                    let paper = NSRect(x: side + 4 + CGFloat(column) * (cardWidth + gap), y: y, width: cardWidth, height: height)
                    card.frame = paper.insetBy(dx: -LearnMoveCard.margin, dy: -LearnMoveCard.margin)
                }
                y += height + gap
            }
            y += 8
        }
        nothingLabel.isHidden = !shown.isEmpty
        if shown.isEmpty {
            nothingLabel.frame = NSRect(x: side + 6, y: 28, width: inner - 8, height: SettingsText.height(nothingLabel, inner - 8))
            y = 90
        }
        list.frame = NSRect(x: 0, y: 0, width: width, height: max(y + 14, scroll.contentView.bounds.height))
    }

    /// Only the pictures in sight, and those just under, are drawn.
    private func drawPicturesInSight() {
        let sight = scroll.contentView.bounds.insetBy(dx: 0, dy: -260)
        for card in cards.values where !card.isHidden && card.frame.intersects(sight) { card.drawPicture() }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(AereTheme.Swatch.settingsCard.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance)))
        ctx.fill(bounds)
    }
}

private extension NSView {
    var isUnderPointer: Bool {
        guard let window else { return false }
        return visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }
}

// MARK: - The list at the left

final class LearnGroupButton: ScribbleDrawnButton {
    let group: AereMoveGroup?
    var isChosen = false {
        didSet {
            setAccessibilityValue(isChosen ? "selected" : "")
            needsDisplay = true
        }
    }
    var count: (done: Int, all: Int) = (0, 0) {
        didSet {
            setAccessibilityLabel("\(title), \(count.done) of \(count.all) done")
            needsDisplay = true
        }
    }
    private var isHovering = false { didSet { if isHovering != oldValue { needsDisplay = true } } }
    private var area: NSTrackingArea?

    init(group: AereMoveGroup?) {
        self.group = group
        super.init(frame: .zero)
        title = group?.title ?? "Everything"
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
        ScribbleLabels.identify(self, "aere.learn.group.\(group?.rawValue ?? "all")", label: title)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        area.map(removeTrackingArea)
        let new = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(new)
        area = new
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    /// The pointer may not be over it any more.
    func checkPointer() { if isHovering, !isUnderPointer { isHovering = false } }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let face = CGPath(roundedRect: bounds.insetBy(dx: 1.2, dy: 1.2), cornerWidth: 8, cornerHeight: 8, transform: nil)
        if isChosen || isHovering || isHighlighted { ScribbleFlat.fill(ctx, face, .settingsField, dark: dark) }
        if showsKeyboardFocus { ScribbleFlat.stroke(ctx, face, .accent, width: ScribbleFlat.focusLine, dark: dark) }
        func words(_ string: String, _ size: CGFloat, _ weight: NSFont.Weight, _ swatch: AereTheme.Swatch) -> NSAttributedString {
            NSAttributedString(string: string, attributes: [.font: AereTheme.nsBodyFont(size: size, weight: weight), .foregroundColor: swatch.resolved(dark: dark)])
        }
        let name = words(title, 12.5, isChosen ? .bold : .medium, .ink), size = name.size()
        name.draw(at: NSPoint(x: 9, y: bounds.midY - size.height / 2))
        let number = words(count.done == 0 ? "\(count.all)" : "\(count.done)/\(count.all)", 11.5, .medium, .settingsInkSecondary), wide = number.size()
        number.draw(at: NSPoint(x: bounds.maxX - 9 - wide.width, y: bounds.midY - wide.height / 2))
    }
}

// MARK: - The search

final class LearnSearchBox: FlippedDrawnView {
    let field = NSTextField()

    init() {
        super.init(frame: .zero)
        ScribbleLabels.makePlain(field, font: AereTheme.nsBodyFont(size: 14, weight: .medium), multiline: false, placeholder: "What do you want to do?")
        ScribbleLabels.identify(field, "aere.learn.search", label: "What do you want to do?")
        addSubview(field)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(field) }

    override func layout() {
        super.layout()
        field.frame = NSRect(x: 34, y: (bounds.height - 20) / 2, width: max(0, bounds.width - 44), height: 20)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let box = CGPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerWidth: 10, cornerHeight: 10, transform: nil)
        ScribbleFlat.fill(ctx, box, .settingsPaper, dark: dark)
        ScribbleFlat.stroke(ctx, box, .ink, width: ScribbleFlat.line, dark: dark)
        let glass = CGMutablePath()
        glass.addEllipse(in: CGRect(x: 12, y: bounds.midY - 6.5, width: 11, height: 11))
        glass.move(to: CGPoint(x: 21.5, y: bounds.midY + 3))
        glass.addLine(to: CGPoint(x: 25.5, y: bounds.midY + 7))
        ScribbleFlat.stroke(ctx, glass, .ink, width: 1.7, dark: dark)
    }
}

// MARK: - A card

/// A move on the page: its picture, name and keys.
final class LearnMoveCard: ScribbleDrawnButton {
    /// Room round the paper for its shadow and the stamp.
    static let margin: CGFloat = 8

    let move: AereMove
    let stage = SettingsPictureStage(frame: .zero)
    private let nameLabel: NSTextField
    private let keys = KeyCapsView(height: 18)
    private let stamp = LearnStampView(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
    private var area: NSTrackingArea?
    private var isHovering = false { didSet { if isHovering != oldValue { wake() } } }
    /// The pointer or the keyboard is on it: it lifts a little and its picture moves.
    var isLifted: Bool { isHovering || showsKeyboardFocus }

    init(_ move: AereMove) {
        self.move = move
        nameLabel = SettingsText.wrapping(ScribbleLabels.body(move.title, size: 12.5, swatch: .ink, weight: .semibold))
        super.init(frame: .zero)
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
        ScribbleLabels.identify(self, "aere.learn.card.\(move.rawValue)", label: move.title)
        stage.isAwake = false
        stamp.isHidden = true
        [stage, nameLabel, keys, stamp].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    /// The words and the picture never take the click.
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    func drawPicture() { stage.show(move) }

    func refresh(isDone: Bool) {
        keys.keys = move.keys
        stamp.isHidden = !isDone
        setAccessibilityValue(isDone ? "done" : "")
        setAccessibilityHelp(move.keys.isEmpty ? move.caption : "\(move.caption) \(CueCard.spoken(move.keys))")
        needsLayout = true
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        wake()
        if showsKeyboardFocus { superview?.scrollToVisible(frame.insetBy(dx: 0, dy: -20)) }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        wake()
        return resigned
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        area.map(removeTrackingArea)
        let new = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(new)
        area = new
        // A card that scrolled away from the pointer hears of no exit.
        checkPointer()
    }

    /// The pointer may not be over it any more.
    func checkPointer() { if isHovering, !isUnderPointer { isHovering = false } }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func viewDidHide() {
        super.viewDidHide()
        isHovering = false
    }

    private func wake() {
        if isLifted { drawPicture() }
        stage.isAwake = isLifted
        needsLayout = true
        needsDisplay = true
    }

    private static func pictureHeight(_ width: CGFloat) -> CGFloat { ((width - 3) * PictureKit.size.height / PictureKit.size.width).rounded() }

    func height(forPaper width: CGFloat) -> CGFloat {
        Self.pictureHeight(width) + 9 + SettingsText.height(nameLabel, width - 20) + 6 + 18 + 9
    }

    private var paper: NSRect {
        let paper = bounds.insetBy(dx: Self.margin, dy: Self.margin)
        return isLifted ? paper.offsetBy(dx: -2, dy: -2) : paper
    }

    override func layout() {
        super.layout()
        let paper = paper, picture = Self.pictureHeight(paper.width)
        stage.frame = NSRect(x: paper.minX + 1.5, y: paper.minY + 1.5, width: paper.width - 3, height: picture)
        nameLabel.frame = NSRect(x: paper.minX + 8, y: stage.frame.maxY + 7, width: paper.width - 16, height: SettingsText.height(nameLabel, paper.width - 20))
        let size = keys.size
        keys.frame = NSRect(x: paper.minX + 10, y: paper.maxY - 9 - 18, width: size.width, height: size.height)
        stamp.frame = NSRect(x: paper.maxX - 22, y: paper.minY - 7, width: 28, height: 28)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance), paper = paper
        func round(_ rect: CGRect) -> CGPath { CGPath(roundedRect: rect, cornerWidth: 11, cornerHeight: 11, transform: nil) }
        if isLifted {
            ScribbleTexture.fillChecker(ctx, area: round(paper.offsetBy(dx: 5, dy: 6)), color: AereTheme.Swatch.ink.cgColor(dark: dark), cell: 1.5)
        }
        let edge = round(paper.insetBy(dx: 0.8, dy: 0.8))
        ScribbleFlat.fill(ctx, edge, .settingsCard, dark: dark)
        ctx.saveGState()
        ctx.addPath(edge)
        ctx.clip()
        ctx.setFillColor(AereTheme.Swatch.pictureStage.cgColor(dark: dark))
        ctx.fill(CGRect(x: paper.minX, y: paper.minY, width: paper.width, height: stage.frame.maxY - paper.minY))
        ctx.setFillColor(AereTheme.Swatch.settingsLine.cgColor(dark: dark))
        ctx.fill(CGRect(x: paper.minX, y: stage.frame.maxY, width: paper.width, height: 1.3))
        ctx.restoreGState()
        ScribbleFlat.stroke(ctx, edge, showsKeyboardFocus ? .accent : .ink, width: showsKeyboardFocus ? ScribbleFlat.focusLine : ScribbleFlat.line, dark: dark)
    }
}

// MARK: - One move, large

final class LearnMoveView: FlippedDrawnView {
    private(set) var move: AereMove
    var onBack: (() -> Void)?
    var onStep: ((Int) -> Void)?
    var onShowMe: ((AereMove) -> Void)?

    private let backButton = CueCardView.QuietButton("‹ All moves", identifier: "aere.learn.detail.back")
    private let previousButton = ScribbleIconButton(glyph: .back, identifier: "aere.learn.detail.previous", label: "Previous Move")
    private let nextButton = ScribbleIconButton(glyph: .forward, identifier: "aere.learn.detail.next", label: "Next Move")
    private let scroll = NSScrollView()
    private let body = LearnMoveBody()
    let showMeButton = ScribbleNSButton.make("Show Me in My Tabs", identifier: "aere.learn.detail.showMe", style: .primary, target: nil, action: nil)
    let noteLabel = SettingsText.wrapping(ScribbleLabels.body("", size: 13, swatch: .settingsInkSecondary))

    init(_ move: AereMove) {
        self.move = move
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.learn.detail", label: move.title)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        for (button, action) in [(backButton, #selector(backPressed)), (previousButton, #selector(previousPressed)), (nextButton, #selector(nextPressed)),
                                 (showMeButton, #selector(showMePressed))] as [(NSButton, Selector)] {
            button.target = self
            button.action = action
        }
        showMeButton.look = .flat
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = body
        [scroll, backButton, previousButton, nextButton].forEach(addSubview)
        body.addSubview(showMeButton)
        body.addSubview(noteLabel)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ move: AereMove) {
        self.move = move
        setAccessibilityLabel(move.title)
        refresh()
    }

    func refresh() {
        body.show(move, isDone: AereMoveLog.isUsed(move))
        showMeButton.isHidden = move.isAutomatic
        noteLabel.stringValue = move.isAutomatic ? "Already on. Nothing for you to do." : move.needsAI ? "Needs On-Device AI, in Settings." : ""
        noteLabel.isHidden = noteLabel.stringValue.isEmpty
        needsLayout = true
    }

    @objc private func backPressed() { onBack?() }
    @objc private func previousPressed() { onStep?(-1) }
    @objc private func nextPressed() { onStep?(1) }
    @objc private func showMePressed() { onShowMe?(move) }

    override func layout() {
        super.layout()
        backButton.frame = NSRect(x: 14, y: 15, width: backButton.intrinsicContentSize.width, height: 31)
        nextButton.frame = NSRect(x: bounds.width - 48, y: 16, width: 28, height: 28)
        previousButton.frame = NSRect(x: bounds.width - 80, y: 16, width: 28, height: 28)
        scroll.frame = NSRect(x: 0, y: 54, width: bounds.width, height: max(0, bounds.height - 54))
        var y = body.arrange(width: bounds.width) + 24
        let size = showMeButton.intrinsicContentSize
        var x: CGFloat = 24
        if !showMeButton.isHidden {
            showMeButton.frame = NSRect(x: x, y: y, width: size.width + 10, height: 34)
            x = showMeButton.frame.maxX + 14
        }
        if !noteLabel.isHidden {
            // Beside the button, or under it where there is no room.
            let room = bounds.width - x - 24
            if room < 190, !showMeButton.isHidden {
                y += 42
                x = 24
            }
            let height = SettingsText.height(noteLabel, bounds.width - x - 24)
            noteLabel.frame = NSRect(x: x, y: y + max(0, (34 - height) / 2), width: bounds.width - x - 24, height: height)
        }
        body.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(y + 34 + 20, scroll.contentView.bounds.height))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(AereTheme.Swatch.settingsCard.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance)))
        ctx.fill(bounds)
    }
}

/// The picture, the words and the steps of a move.
final class LearnMoveBody: FlippedDrawnView {
    let stage = SettingsPictureStage(frame: .zero)
    private let titleLabel = SettingsText.wrapping(ScribbleLabels.title("", size: 25))
    private let captionLabel = SettingsText.wrapping(ScribbleLabels.body("", size: 14, swatch: .ink))
    private let keys = KeyCapsView()
    private let stamp = LearnStampView(frame: NSRect(x: 0, y: 0, width: 40, height: 40))
    private var stepLabels: [NSTextField] = []
    private var numberLabels: [NSTextField] = []

    init() {
        super.init(frame: .zero)
        [stage, titleLabel, captionLabel, keys, stamp].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ move: AereMove, isDone: Bool) {
        stage.show(move)
        titleLabel.stringValue = move.title
        captionLabel.stringValue = move.caption
        keys.keys = move.keys
        stamp.isHidden = !isDone
        guard move.steps != stepLabels.map(\.stringValue) else { return }
        (stepLabels + numberLabels).forEach { $0.removeFromSuperview() }
        stepLabels = move.steps.map { SettingsText.wrapping(ScribbleLabels.body($0, size: 14.5, swatch: .ink)) }
        numberLabels = move.steps.indices.map { index in
            let label = ScribbleLabels.title("\(index + 1)", size: 17)
            label.textColor = AereTheme.Swatch.accent.nsColor
            label.setAccessibilityElement(false)
            return label
        }
        (stepLabels + numberLabels).forEach(addSubview)
    }

    /// Lays it out at `width` and says where it ends.
    func arrange(width: CGFloat) -> CGFloat {
        let side: CGFloat = 24, isWide = width >= 620
        let pictureWidth = min(isWide ? min(460, (width - 2 * side) * 0.6) : 460, width - 2 * side).rounded()
        stage.frame = NSRect(x: side + 1.5, y: 5.5, width: pictureWidth - 3, height: (pictureWidth * PictureKit.size.height / PictureKit.size.width).rounded() - 3)
        let x = isWide ? stage.frame.maxX + 24 : side, textWidth = max(80, width - x - side)
        var y = isWide ? CGFloat(12) : stage.frame.maxY + 20
        func place(_ label: NSTextField, gap: CGFloat) {
            let height = SettingsText.height(label, textWidth)
            label.frame = NSRect(x: x, y: y, width: textWidth, height: height)
            y += height + gap
        }
        place(titleLabel, gap: 8)
        place(captionLabel, gap: 14)
        let size = keys.size
        keys.frame = NSRect(x: x, y: y, width: size.width, height: size.height)
        if size.height > 0 { y += size.height + 6 }
        y = max(y, stage.frame.maxY) + 20
        stamp.frame = NSRect(x: stage.frame.maxX - 24, y: stage.frame.maxY - 24, width: 40, height: 40)
        for (step, number) in zip(stepLabels, numberLabels) {
            let height = SettingsText.height(step, width - 2 * side - 26)
            number.frame = NSRect(x: side, y: y - 3, width: 22, height: 24)
            step.frame = NSRect(x: side + 24, y: y, width: width - 2 * side - 24, height: height)
            y += height + 10
        }
        needsDisplay = true
        return y - 10
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let edge = CGPath(roundedRect: stage.frame.insetBy(dx: -0.8, dy: -0.8), cornerWidth: 13, cornerHeight: 13, transform: nil)
        ScribbleFlat.fill(ctx, edge, .pictureStage, dark: dark)
        ScribbleFlat.stroke(ctx, edge, .ink, width: 1.6, dark: dark)
    }
}

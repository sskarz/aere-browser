//
//  ArtifactCommentTray.swift
//  Aere Browser
//
//  (Agent experience PR D) The tray under an artifact (mockup 13): a row for each comment, then "2 comments on v2", Clear
//  and "Send to t1 · Claude Code ▾". It lists every comment that isn't done, also one whose element is gone from the page.
//

import AppKit

@MainActor
final class ArtifactCommentTray: FlippedDrawnView {
    struct Row: Equatable {
        var id: UUID
        var number: Int
        var place: String
        var body: String
        /// "Sent to t1" (nil: not sent).
        var sentTo: String?
        var isMissing: Bool
    }

    struct Look: Equatable {
        var rows: [Row] = []
        /// "2 comments on v2", or why they weren't sent.
        var caption = ""
        var isProblem = false
        /// "t1 · Claude Code" (nil: nothing to send).
        var target: String?
        var canPick = false
        var isBusy = false
        var showsClear = false
        /// (SEC-R2) The message Send sends, word for word (the Send button's tooltip).
        var message: String?
    }

    static let rowHeight: CGFloat = 28
    static let barHeight: CGFloat = 46

    private(set) var look = Look()
    private(set) var rows: [ArtifactCommentRowView] = []
    let captionLabel = ScribbleLabels.body("", size: 12)
    let clearButton: ScribbleNSButton
    let sendButton: ScribbleNSButton
    let pickButton: ScribbleNSButton
    private let scroll = NSScrollView()
    private let list = FlippedView()
    var onSend: (() -> Void)?
    var onPick: (() -> Void)?
    var onClear: (() -> Void)?
    var onOpen: ((UUID) -> Void)?
    var onRemove: ((UUID) -> Void)?
    /// The keyboard on the rows: Return opens a comment's note, ⌫ removes it.
    let keyed = KeyedItemList(markIdentifier: "aere.artifact.comments.focusMark")

    init() {
        clearButton = .make("Clear", identifier: "aere.artifact.comments.clear", target: nil, action: nil)
        sendButton = .make("Send", identifier: "aere.artifact.comments.send", style: .primary, target: nil, action: nil)
        pickButton = .make("▾", identifier: "aere.artifact.comments.pick", style: .primary, target: nil, action: nil)
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.artifact.comments.tray", label: "Comments")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        ScribbleLabels.identify(captionLabel, "aere.artifact.comments.caption")
        pickButton.setAccessibilityLabel("Send to another chat")
        pickButton.toolTip = "Send to another chat"
        for button in [clearButton, sendButton, pickButton] {
            button.titleSize = 12
            button.target = self
        }
        clearButton.action = #selector(clearPressed)
        sendButton.action = #selector(sendPressed)
        pickButton.action = #selector(pickPressed)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = list
        [scroll, captionLabel, clearButton, sendButton, pickButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}

    private var hasBar: Bool { look.target != nil || look.showsClear }

    override var intrinsicContentSize: NSSize {
        guard !look.rows.isEmpty || !look.caption.isEmpty else { return NSSize(width: NSView.noIntrinsicMetric, height: 0) }
        let list = look.rows.isEmpty ? 0 : CGFloat(look.rows.count) * Self.rowHeight + 8
        return NSSize(width: NSView.noIntrinsicMetric, height: list + (hasBar ? Self.barHeight : 34))
    }

    func show(_ next: Look) {
        guard next != look else { return }
        let added = next.rows.count > look.rows.count
        look = next
        // A row that stays keeps its view: one replaced under a pressed mouse button would lose the click.
        let old = Dictionary(uniqueKeysWithValues: rows.map { ($0.row.id, $0) })
        keyed.update {
            rows = next.rows.map { row in
                if let view = old[row.id] {
                    view.row = row
                    return view
                }
                let view = ArtifactCommentRowView(row)
                view.onOpen = { [weak self] in self?.onOpen?(row.id) }
                view.onDelete = { [weak self] in self?.onRemove?(row.id) }
                list.addSubview(view)
                return view
            }
            return rows
        }
        let kept = Set(rows.map(ObjectIdentifier.init))
        for view in old.values where !kept.contains(ObjectIdentifier(view)) { view.removeFromSuperview() }
        captionLabel.stringValue = next.caption
        captionLabel.toolTip = next.caption
        captionLabel.textColor = (next.isProblem ? AereTheme.Swatch.accent : .inkSecondary).nsColor
        sendButton.title = "Send to \(next.target ?? "")"
        sendButton.setAccessibilityLabel(sendButton.title)
        sendButton.toolTip = next.message
        sendButton.isEnabled = !next.isBusy
        pickButton.isEnabled = !next.isBusy
        clearButton.isEnabled = !next.isBusy
        setAccessibilityValue(next.caption)
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
        if added {
            layoutSubtreeIfNeeded()
            list.scroll(NSPoint(x: 0, y: max(0, list.frame.height - scroll.contentSize.height)))
        }
    }

    @objc private func clearPressed() { onClear?() }
    @objc private func sendPressed() { onSend?() }
    @objc private func pickPressed() { onPick?() }

    override func layout() {
        super.layout()
        let bar = hasBar ? Self.barHeight : 34
        scroll.frame = NSRect(x: 0, y: 6, width: bounds.width, height: max(0, bounds.height - bar - 6))
        list.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(scroll.frame.height, CGFloat(rows.count) * Self.rowHeight))
        for (index, row) in rows.enumerated() {
            row.frame = NSRect(x: 0, y: CGFloat(index) * Self.rowHeight, width: bounds.width, height: Self.rowHeight)
        }
        let top = bounds.height - bar, height = 28 + AereTheme.shadowOffset
        var right = bounds.width - 14
        func place(_ button: NSButton, shown: Bool, width: CGFloat, gap: CGFloat) {
            button.isHidden = !shown
            guard shown else { return }
            right -= width
            button.frame = NSRect(x: right, y: top + (bar - height) / 2, width: width, height: height)
            right -= gap
        }
        let sends = look.target != nil
        place(pickButton, shown: sends && look.canPick, width: 34, gap: -2)
        place(sendButton, shown: sends, width: min(sendButton.intrinsicContentSize.width, max(90, bounds.width * 0.5)), gap: 8)
        place(clearButton, shown: look.showsClear, width: clearButton.intrinsicContentSize.width, gap: 10)
        let text = ceil(captionLabel.fittingSize.height)
        captionLabel.frame = NSRect(x: 16, y: top + (bar - text) / 2, width: max(0, right - 16), height: text)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fill(bounds)
        ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
        ctx.fill(CGRect(x: 0, y: 0, width: bounds.width, height: 1))
    }
}

/// "② On “Start free”: say “Download free” since it’s an app." A click or Return opens its note; × or ⌫ removes it.
@MainActor
final class ArtifactCommentRowView: KeyedItemView {
    var row: ArtifactCommentTray.Row { didSet { if row != oldValue { refresh() } } }
    let label = ScribbleLabels.body("", size: 13)
    let removeButton: ScribbleIconButton

    init(_ row: ArtifactCommentTray.Row) {
        self.row = row
        removeButton = ScribbleIconButton(glyph: .close, identifier: "", label: "")
        super.init(itemID: row.id.uuidString)
        itemMenu = { [weak self] in
            ItemMenu(open: [.init("Open Comment", "aere.menu.artifact.comment.open") { self?.onOpen?() }],
                     delete: [.init("Remove Comment", "aere.menu.artifact.comment.remove") { self?.onDelete?() }])
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        removeButton.target = self
        removeButton.action = #selector(removePressed)
        removeButton.removesAtOnce = true
        removeButton.glyphColor = .inkSecondary
        [label, removeButton].forEach(addSubview)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func refresh() {
        let name = row.sentTo == nil ? "row.\(row.number)" : "sent.\(row.number)"
        ScribbleLabels.identify(removeButton, "aere.artifact.comments.\(name).remove", label: "Remove comment \(row.number)")
        let text = NSMutableAttributedString()
        func add(_ part: String, _ swatch: AereTheme.Swatch) {
            text.append(NSAttributedString(string: part, attributes: [.font: AereTheme.nsBodyFont(size: 13), .foregroundColor: swatch.nsColor]))
        }
        // (A long place would push the person's own words out of the line.)
        add(Self.short(row.place) + ": ", .inkSecondary)
        add(row.body, row.sentTo == nil ? .ink : .inkSecondary)
        let state = (row.isMissing ? " · not on this version" : "") + (row.sentTo.map { " · sent to \($0)" } ?? "")
        add(state, .inkSecondary)
        let oneLine = NSMutableParagraphStyle()
        oneLine.lineBreakMode = .byTruncatingTail
        text.addAttribute(.paragraphStyle, value: oneLine, range: NSRange(location: 0, length: text.length))
        label.attributedStringValue = text
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        let whole = "\(row.place): \(row.body)\(state)"
        toolTip = whole
        ScribbleLabels.identify(self, "aere.artifact.comments.\(name)", label: "Comment \(row.number). \(whole)")
        needsLayout = true
        needsDisplay = true
    }

    /// "On “Starter $0/mo 1 project Comm…”"
    static func short(_ place: String) -> String {
        guard place.count > 36 else { return place }
        let cut = place.prefix(32).trimmingCharacters(in: .whitespaces) + "…"
        return place.hasSuffix("”") && cut.contains("“") ? cut + "”" : cut
    }

    @objc private func removePressed() { onDelete?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// (A click opens it, so a double-click is nothing more.)
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onOpen?() } }
    override func accessibilityPerformPress() -> Bool { onOpen?(); return true }
    override func accessibilityChildren() -> [Any]? { [removeButton] }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === label ? self : hit
    }

    override func layout() {
        super.layout()
        let height = ceil(label.fittingSize.height)
        removeButton.frame = NSRect(x: bounds.width - 38, y: 2, width: 24, height: 24)
        label.frame = NSRect(x: 46, y: (bounds.height - height) / 2, width: max(0, bounds.width - 46 - 44), height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ArtifactPinView.draw(row.number, isSent: row.sentTo != nil, in: NSRect(x: 16, y: 4, width: 20, height: 20), hasTail: false, ctx: ctx,
                             dark: AereTheme.Swatch.isDark(effectiveAppearance))
    }
}

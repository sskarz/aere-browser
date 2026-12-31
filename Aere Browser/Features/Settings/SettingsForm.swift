//
//  SettingsForm.swift
//  Aere Browser
//
//  (Settings redesign, docs/design/settings-redesign) What every page of Settings is made of:
//
//  - `SettingsFormView` is a page: groups under each other, as tall as they need (the window scrolls it).
//  - `SettingsGroupView` is a group: a heading and a box of rows with a line between them.
//  - `SettingsRowView` is a row: a label with notes under it at the left, a play mark when a picture explains it
//    (`SettingsTutorial`), and its switch, menu or buttons at the right.
//
//  Anything that can say how tall it is at a width (`SettingsMeasured`) can be a block of a group, so the lists of keywords,
//  websites and agents sit in the same boxes.
//

import AppKit

/// A view that knows its height at a width.
@MainActor
protocol SettingsMeasured: NSView {
    func height(forWidth width: CGFloat) -> CGFloat
}

/// The sizes of the Settings window (docs/design/settings-redesign/mockup/Main.dc.html).
enum SettingsMetrics {
    /// From the page's edge to its groups.
    static let inset: CGFloat = 22
    static let groupGap: CGFloat = 18
    static let pageBottom: CGFloat = 14
    static let headingGap: CGFloat = 6
    static let boxRadius: CGFloat = 12
    static let rowInset: CGFloat = 13
    static let rowPadding: CGFloat = 8
    static let rowMinimum: CGFloat = 42
    /// How much further in a row starts that belongs to the one above it.
    static let indent: CGFloat = 17
    static let controlGap: CGFloat = 8
    static let textGap: CGFloat = 12
    static let playSize: CGFloat = 22
    static let line: CGFloat = 1.4
    static let separator: CGFloat = 1.2
}

enum SettingsText {
    static func label(_ text: String) -> NSTextField { wrapping(ScribbleLabels.body(text, size: 13, swatch: .ink, weight: .medium)) }
    static func note(_ text: String) -> NSTextField { wrapping(ScribbleLabels.body(text, size: 12, swatch: .settingsInkSecondary)) }
    static func heading(_ text: String) -> NSTextField { ScribbleLabels.body(text, size: 12.5, swatch: .settingsInkSecondary, weight: .bold) }

    static func wrapping(_ label: NSTextField) -> NSTextField {
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
        label.cell?.wraps = true
        return label
    }

    /// Configures a row label (e.g. a Mac name) to truncate cleanly on one line with an ellipsis (`…`).
    @discardableResult
    static func singleLine(_ label: NSTextField) -> NSTextField {
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.cell?.wraps = false
        label.cell?.truncatesLastVisibleLine = true
        return label
    }

    /// The label's height at `width` (0 while it is hidden or says nothing).
    static func height(_ label: NSTextField, _ width: CGFloat) -> CGFloat {
        guard !label.isHidden, !label.stringValue.isEmpty else { return 0 }
        label.preferredMaxLayoutWidth = width
        return ceil(label.sizeThatFits(NSSize(width: width, height: .greatestFiniteMagnitude)).height)
    }
}

extension NSView {
    /// Something in a page of Settings got taller or shorter: everything up to the window lays out again.
    func settingsHeightChanged() {
        var view: NSView? = self
        while let current = view {
            current.needsLayout = true
            if current is AereSettingsTabsView { return }
            view = current.superview
        }
    }

    /// The nearest `kind` around this view.
    func enclosing<Kind: NSView>(_ kind: Kind.Type) -> Kind? {
        var view = superview
        while let current = view {
            if let match = current as? Kind { return match }
            view = current.superview
        }
        return nil
    }
}

/// A flipped container for the scrolling lists in Settings, with a box round the rows of each part.
final class SettingsListDocumentView: FlippedDrawnView {
    struct Box: Equatable {
        var frame: NSRect
        /// Where a line runs between two rows.
        var lines: [CGFloat] = []
    }
    var boxes: [Box] = [] { didSet { if boxes != oldValue { needsDisplay = true } } }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        for box in boxes where box.frame.height > 0 && box.frame.intersects(dirtyRect) {
            let edge = box.frame.insetBy(dx: SettingsMetrics.line / 2, dy: SettingsMetrics.line / 2)
            let path = CGPath(roundedRect: edge, cornerWidth: SettingsMetrics.boxRadius, cornerHeight: SettingsMetrics.boxRadius, transform: nil)
            ScribbleFlat.fill(ctx, path, .settingsCard, dark: dark)
            ctx.setFillColor(AereTheme.Swatch.settingsLine.cgColor(dark: dark))
            for y in box.lines { ctx.fill(CGRect(x: box.frame.minX, y: y - SettingsMetrics.separator / 2, width: box.frame.width, height: SettingsMetrics.separator)) }
            ScribbleFlat.stroke(ctx, path, .settingsLine, width: SettingsMetrics.line, dark: dark)
        }
    }
}

/// A setting that search can find and show.
@MainActor
protocol SettingsFindable: NSView {
    /// Its main control's identifier.
    var rowID: String { get }
    var name: String { get }
    /// What search looks through.
    var searchText: String { get }
    /// Search opened it.
    func showFound()
}

// MARK: - Row

/// The small red play mark of a row that has a picture. Pressing it shows that picture.
final class SettingsPlayButton: ScribbleDrawnButton {
    /// The picture on top is this row's.
    var isShowing = false { didSet { if isShowing != oldValue { needsDisplay = true; setAccessibilityValue(isShowing ? "showing" : "") } } }

    init(rowID: String, label: String) {
        super.init(frame: NSRect(x: 0, y: 0, width: SettingsMetrics.playSize, height: SettingsMetrics.playSize))
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
        ScribbleLabels.identify(self, "aere.settings.play.\(rowID.split(separator: ".").last ?? "")", label: "Show how “\(label)” works")
        toolTip = "Show how it works"
        target = self
        action = #selector(pressed)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func pressed() { enclosing(SettingsRowView.self)?.point() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var intrinsicContentSize: NSSize { NSSize(width: SettingsMetrics.playSize, height: SettingsMetrics.playSize) }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let circle = CGPath(ellipseIn: bounds.insetBy(dx: 1.2, dy: 1.2), transform: nil)
        if isShowing || isHighlighted { ScribbleFlat.fill(ctx, circle, .accent, dark: dark) }
        ScribbleFlat.stroke(ctx, circle, .accent, width: showsKeyboardFocus ? ScribbleFlat.focusLine : ScribbleFlat.line, dark: dark)
        let middle = CGPoint(x: bounds.midX + 1, y: bounds.midY)
        let triangle = CGMutablePath()
        triangle.addLines(between: [CGPoint(x: middle.x - 3.5, y: middle.y - 4.5), CGPoint(x: middle.x + 4.5, y: middle.y), CGPoint(x: middle.x - 3.5, y: middle.y + 4.5)])
        triangle.closeSubpath()
        ScribbleFlat.fill(ctx, triangle, isShowing || isHighlighted ? .settingsCard : .accent, dark: dark)
    }
}

/// One setting: its label and notes, and its controls at the right.
final class SettingsRowView: FlippedDrawnView, SettingsMeasured, SettingsFindable {
    /// Its main control's identifier (search finds and opens a row by it).
    let rowID: String
    let label: NSTextField
    let notes: [NSTextField]
    let controls: [NSView]
    let tutorial: SettingsTutorial?
    let isIndented: Bool
    private(set) var playButton: SettingsPlayButton?
    /// Something as wide as the row under its label and controls (a field, a question).
    let detail: (any SettingsMeasured)?
    /// A picture before the words (a machine).
    let leading: NSView?
    /// Words that find it in search, but aren't on the page.
    var otherWords = ""
    private var trackingArea: NSTrackingArea?

    /// The setting it depends on is on; dim when not.
    var isAvailable = true {
        didSet {
            guard isAvailable != oldValue else { return }
            for view in [label] + notes { view.alphaValue = isAvailable ? 1 : ScribbleFlat.dimmed }
        }
    }

    /// The picture on top is about this row, or search just opened it.
    var isMarked = false {
        didSet {
            guard isMarked != oldValue else { return }
            enclosing(SettingsGroupView.self)?.markedRow = isMarked ? self : nil
        }
    }

    init(rowID: String, label: String, notes: [NSTextField] = [], controls: [NSView] = [], tutorial: SettingsTutorial? = nil,
         isIndented: Bool = false, detail: (any SettingsMeasured)? = nil, leading: NSView? = nil) {
        self.leading = leading
        self.rowID = rowID
        self.label = SettingsText.label(label)
        self.notes = notes
        self.controls = controls
        self.tutorial = tutorial
        self.isIndented = isIndented
        self.detail = detail
        super.init(frame: .zero)
        if tutorial != nil { playButton = SettingsPlayButton(rowID: rowID, label: label) }
        setAccessibilityElement(false)
        ([self.label] + notes).forEach(addSubview)
        playButton.map(addSubview)
        controls.forEach(addSubview)
        detail.map { addSubview($0) }
        leading.map(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var name: String { label.stringValue }

    var searchText: String {
        ([label.stringValue] + notes.filter { !$0.isHidden }.map(\.stringValue) + (tutorial.map { [$0.title, $0.caption] } ?? []) + [otherWords]).joined(separator: " ")
    }

    func showFound() { enclosing(AereSettingsTabsView.self)?.mark(self) }

    // MARK: Pointing

    /// The pointer or the keyboard is on the row: its picture shows.
    func point() { enclosing(AereSettingsTabsView.self)?.rowPointed(self) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard tutorial != nil else { return }
        refreshHoverArea(&trackingArea, active: .activeInActiveApp)
    }

    /// The pointer has to rest on a row for a moment: scrolling a page under it, or crossing rows on the way to one, changes
    /// nothing.
    static let pointDelay: TimeInterval = 0.12
    private var pointTimer: Timer?

    override func mouseEntered(with event: NSEvent) {
        pointTimer?.invalidate()
        pointTimer = Timer.scheduledTimer(withTimeInterval: Self.pointDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.point() }
        }
    }

    override func mouseExited(with event: NSEvent) {
        pointTimer?.invalidate()
        pointTimer = nil
    }

    // MARK: Layout

    func height(forWidth width: CGFloat) -> CGFloat { plan(width: width, apply: false) }

    override func layout() {
        super.layout()
        _ = plan(width: bounds.width, apply: true)
    }

    /// The smallest room the words keep; wider controls go under them.
    private static let leastText: CGFloat = 180

    private func plan(width: CGFloat, apply: Bool) -> CGFloat {
        let picture: NSSize = {
            guard let leading else { return .zero }
            let intrinsic = leading.intrinsicContentSize
            return NSSize(
                width: intrinsic.width == NSView.noIntrinsicMetric ? max(0, leading.bounds.width) : max(0, intrinsic.width),
                height: intrinsic.height == NSView.noIntrinsicMetric ? max(0, leading.bounds.height) : max(0, intrinsic.height)
            )
        }()
        let edge = SettingsMetrics.rowInset + (isIndented ? SettingsMetrics.indent : 0), right = width - SettingsMetrics.rowInset
        let left = edge + (leading == nil ? 0 : picture.width + SettingsMetrics.textGap)
        let shown = ((playButton.map { [$0 as NSView] } ?? []) + controls).filter { !$0.isHidden }
        let sizes = shown.map(\.intrinsicContentSize)
        let controlsWidth = sizes.map(\.width).reduce(0, +) + CGFloat(max(0, shown.count - 1)) * SettingsMetrics.controlGap
        let controlsHeight = sizes.map(\.height).max() ?? 0
        let isBeside = shown.isEmpty || right - left - controlsWidth - SettingsMetrics.textGap >= Self.leastText
        let textWidth = max(40, right - left - (isBeside && !shown.isEmpty ? controlsWidth + SettingsMetrics.textGap : 0))

        let heights = ([label] + notes).map { SettingsText.height($0, textWidth) }
        let textHeight = heights.reduce(0, +)
        let main = max(SettingsMetrics.rowMinimum, (isBeside ? max(textHeight, controlsHeight, picture.height) : max(textHeight, picture.height)) + 2 * SettingsMetrics.rowPadding)
        if apply { leading?.frame = NSRect(x: edge, y: ((main - picture.height) / 2).rounded(), width: picture.width, height: picture.height) }
        if apply {
            var y = isBeside ? ((main - textHeight) / 2).rounded() : SettingsMetrics.rowPadding
            for (view, height) in zip([label] + notes, heights) {
                view.frame = NSRect(x: left, y: y, width: textWidth, height: height)
                y += height
            }
        }
        var bottom = main
        let middle = isBeside ? main / 2 : main + controlsHeight / 2
        if !isBeside { bottom += controlsHeight + SettingsMetrics.rowPadding }
        if apply {
            var x = isBeside ? right - controlsWidth : left
            for (view, size) in zip(shown, sizes) {
                view.frame = NSRect(x: x.rounded(), y: (middle - size.height / 2).rounded(), width: size.width, height: size.height)
                x += size.width + SettingsMetrics.controlGap
            }
        }
        if let detail, !detail.isHidden {
            let height = detail.height(forWidth: right - left)
            if apply { detail.frame = NSRect(x: left, y: bottom - 2, width: right - left, height: height) }
            if height > 0 { bottom += height + SettingsMetrics.rowPadding }
        }
        return bottom
    }
}

// MARK: - Group

/// A block that is several rows, drawn like any others.
@MainActor
protocol SettingsRowStack: SettingsMeasured {
    var rows: [SettingsRowView] { get }
}

/// A heading and a box of rows.
final class SettingsGroupView: FlippedDrawnView, SettingsMeasured {
    let headingLabel: NSTextField
    /// A button at the end of the heading's line.
    let accessory: NSView?
    private(set) var blocks: [any SettingsMeasured]
    /// The row that is lit up.
    fileprivate(set) weak var markedRow: SettingsRowView? { didSet { needsDisplay = true } }

    convenience init(_ blocks: [any SettingsMeasured]) { self.init(nil, blocks) }

    init(_ heading: String?, accessory: NSView? = nil, _ blocks: [any SettingsMeasured]) {
        headingLabel = SettingsText.heading(heading ?? "")
        self.accessory = accessory
        self.blocks = blocks
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(heading)
        addSubview(headingLabel)
        accessory.map(addSubview)
        blocks.forEach { addSubview($0) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var heading: String {
        get { headingLabel.stringValue }
        set {
            guard newValue != headingLabel.stringValue else { return }
            headingLabel.stringValue = newValue
            setAccessibilityLabel(newValue)
            settingsHeightChanged()
        }
    }

    /// Puts other rows in the box.
    func setBlocks(_ new: [any SettingsMeasured]) {
        for old in blocks where !new.contains(where: { $0 === old }) { old.removeFromSuperview() }
        blocks = new
        for block in new where block.superview !== self { addSubview(block) }
        settingsHeightChanged()
        needsDisplay = true
    }

    private var shownBlocks: [any SettingsMeasured] { blocks.filter { !$0.isHidden } }
    private var headingHeight: CGFloat {
        guard !heading.isEmpty else { return 0 }
        return max(ceil(headingLabel.fittingSize.height), accessory?.intrinsicContentSize.height ?? 0) + SettingsMetrics.headingGap
    }
    private var box: NSRect { NSRect(x: 0, y: headingHeight, width: bounds.width, height: bounds.height - headingHeight) }

    func height(forWidth width: CGFloat) -> CGFloat {
        let rows = shownBlocks.map { $0.height(forWidth: width) }.reduce(0, +)
        return rows == 0 ? 0 : headingHeight + rows
    }

    override func layout() {
        super.layout()
        let size = headingLabel.fittingSize, top = headingHeight
        headingLabel.frame = NSRect(x: 3, y: max(0, top - SettingsMetrics.headingGap - ceil(size.height)), width: min(ceil(size.width) + 2, bounds.width - 6), height: ceil(size.height))
        if let accessory {
            let size = accessory.intrinsicContentSize
            accessory.frame = NSRect(x: bounds.width - size.width, y: 0, width: size.width, height: size.height)
        }
        var y = top
        for block in shownBlocks {
            let height = block.height(forWidth: bounds.width)
            block.frame = NSRect(x: 0, y: y, width: bounds.width, height: height)
            y += height
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, !shownBlocks.isEmpty else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let edge = box.insetBy(dx: SettingsMetrics.line / 2, dy: SettingsMetrics.line / 2)
        let path = CGPath(roundedRect: edge, cornerWidth: SettingsMetrics.boxRadius, cornerHeight: SettingsMetrics.boxRadius, transform: nil)
        ScribbleFlat.fill(ctx, path, .settingsCard, dark: dark)
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        ctx.setFillColor(AereTheme.Swatch.settingsHover.cgColor(dark: dark))
        if let markedRow, markedRow.isDescendant(of: self) { ctx.fill(convert(markedRow.bounds, from: markedRow)) }
        ctx.setFillColor(AereTheme.Swatch.settingsLine.cgColor(dark: dark))
        let parts = shownBlocks.flatMap { block -> [NSView] in (block as? any SettingsRowStack)?.rows.filter { !$0.isHidden } ?? [block] }
        for part in parts.dropFirst() where part.frame.height > 0 {
            let top = convert(part.bounds, from: part).minY
            ctx.fill(CGRect(x: 0, y: top - SettingsMetrics.separator / 2, width: bounds.width, height: SettingsMetrics.separator))
        }
        ctx.restoreGState()
        ScribbleFlat.stroke(ctx, path, .settingsLine, width: SettingsMetrics.line, dark: dark)
    }
}

// MARK: - Page

/// A page of groups.
class SettingsFormView: FlippedDrawnView, AereSettingsPage {
    private(set) var groups: [SettingsGroupView] = []
    /// What stands above the groups, without a box (a row of tabs, a field to search in).
    private(set) var top: [any SettingsMeasured] = []
    /// (Here, not only in the protocol's extension, so that a page can have its own.)
    var headerControls: [NSView] { [] }
    var pageTitle: String? { nil }

    func setTop(_ new: [any SettingsMeasured]) {
        for old in top where !new.contains(where: { $0 === old }) { old.removeFromSuperview() }
        top = new
        for view in new where view.superview !== self { addSubview(view) }
        settingsHeightChanged()
    }

    private var blocks: [any SettingsMeasured] { (top + groups).filter { !$0.isHidden } }

    func setGroups(_ new: [SettingsGroupView]) {
        for old in groups where !new.contains(where: { $0 === old }) { old.removeFromSuperview() }
        groups = new
        for group in new where group.superview !== self { addSubview(group) }
        settingsHeightChanged()
    }

    func refresh() {}

    func pageHeight(forWidth width: CGFloat) -> CGFloat? {
        let heights = blocks.map { $0.height(forWidth: width - 2 * SettingsMetrics.inset) }.filter { $0 > 0 }
        return heights.reduce(0, +) + CGFloat(max(0, heights.count - 1)) * SettingsMetrics.groupGap + SettingsMetrics.pageBottom
    }

    override func layout() {
        super.layout()
        let width = bounds.width - 2 * SettingsMetrics.inset
        var y: CGFloat = 0
        for block in blocks {
            let height = block.height(forWidth: width)
            block.frame = NSRect(x: SettingsMetrics.inset, y: y, width: width, height: height)
            if height > 0 { y += height + SettingsMetrics.groupGap }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(AereTheme.Swatch.settingsPaper.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance)))
        ctx.fill(dirtyRect)
    }
}

/// A page of the Settings window (`AereSettingsTabsView`).
@MainActor
protocol AereSettingsPage: NSView {
    /// Re-read the settings (the window was shown, or another window changed them).
    func refresh()
    /// How tall the page is at `width`; nil: it fills the window and scrolls its own list.
    func pageHeight(forWidth width: CGFloat) -> CGFloat?
    /// Its settings, top to bottom (search lists them, and their pictures show on top).
    var settingsRows: [any SettingsFindable] { get }
    /// What stands at the end of the line with the page's name, left to right.
    var headerControls: [NSView] { get }
    /// Its name when it isn't always the same; nil: its section's (`AereSettingsTabsView.Page.title`).
    var pageTitle: String? { get }
}

extension AereSettingsPage {
    var headerControls: [NSView] { [] }
    var pageTitle: String? { nil }

    func pageHeight(forWidth width: CGFloat) -> CGFloat? { nil }

    var settingsRows: [any SettingsFindable] {
        func rows(in view: NSView) -> [any SettingsFindable] {
            view.subviews.flatMap { sub -> [any SettingsFindable] in
                if sub.isHidden { return [] }
                return (sub as? any SettingsFindable).map { [$0] } ?? rows(in: sub)
            }
        }
        return rows(in: self)
    }
}

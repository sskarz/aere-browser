//
//  AgentsInlineCard.swift
//  Aere Browser
//
//  (M18 Phase 4, settings-ui) The in-page cards of Settings ▸ Agents (Connect preview, signed-in-sessions consent) and
//  the small layout helpers the sections share. A card is a Scribble card drawn inside the page (no sheet, no alert):
//  its two buttons ignore presses for the first `AgentSettingsHooks.answerDelay` (0.5 s) after it was shown, like every
//  guarded card (a page, a script or a double click can't answer it before the user has seen it). Esc cancels at once
//  (cancelling is the safe answer).
//

import AppKit
import Foundation

@MainActor
enum AgentsLayout {
    static let inset: CGFloat = 28
    /// A section's load older than this is read again when the page is shown (the many settings notifications reuse it).
    static var staleAfter: TimeInterval = 30

    static func wrap(_ label: NSTextField) {
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
    }

    static func height(of label: NSTextField, width: CGFloat) -> CGFloat {
        guard !label.isHidden, !label.stringValue.isEmpty, width > 10 else { return 0 }
        label.preferredMaxLayoutWidth = width
        return ceil(label.sizeThatFits(NSSize(width: width, height: .greatestFiniteMagnitude)).height)
    }

    /// A label whose accessibility value is set apart from its text (an `NSTextField` reports its text as its value).
    static func valueLabel(_ text: String = "", size: CGFloat = 12, swatch: AereTheme.Swatch = .inkSecondary,
                           weight: NSFont.Weight = .regular) -> AgentsValueLabel {
        let label = AgentsValueLabel(labelWithString: text)
        label.font = AereTheme.nsBodyFont(size: size, weight: weight)
        label.textColor = swatch.nsColor
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    /// Makes a label a read-only accessibility element with `value` as its accessibility value.
    static func expose(_ label: NSTextField, _ identifier: String, value: String? = nil) {
        ScribbleLabels.identify(label, identifier)
        label.setAccessibilityElement(true)
        if let label = label as? AgentsValueLabel { label.expose(value: value ?? label.stringValue) }
        else { label.setAccessibilityValue(value ?? label.stringValue) }
    }

    /// Switches the controls inside `view` on or off (labels stay as they are); the view dims while off.
    static func setControls(in view: NSView, enabled: Bool) { setControls(in: view, enabled: enabled, dims: true) }

    private static func setControls(in view: NSView, enabled: Bool, dims: Bool) {
        for subview in view.subviews {
            // (What a row does can be looked at while agents are off.)
            if subview is SettingsPlayButton { continue }
            if let button = subview as? NSButton { button.isEnabled = enabled }
            else if let field = subview as? NSTextField, field.isEditable { field.isEnabled = enabled }
            setControls(in: subview, enabled: enabled, dims: false)
        }
        // (A row's labels and buttons dim themselves; the row on top of that would make them too faint to read.)
        if !(view is KeyedItemView) { view.alphaValue = enabled || !dims ? 1 : 0.55 }
    }
}

final class AgentsValueLabel: NSTextField {
    private var exposed: String?

    func expose(value: String) { exposed = value }

    override func accessibilityValue() -> String? { exposed ?? stringValue }
}

final class AgentsInlineCardView: ScribbleDrawnView, SettingsMeasured {
    let titleLabel = ScribbleLabels.body("", size: 13, swatch: .ink, weight: .semibold)
    let bodyLabel = ScribbleLabels.body("", size: 12, swatch: .ink)
    let detailLabel = ScribbleLabels.body("", size: 12, swatch: .settingsInkSecondary)
    let errorLabel = ScribbleLabels.body("", size: 12, swatch: .accent)
    let primaryButton: ScribbleNSButton
    let secondaryButton: ScribbleNSButton
    var onPrimary: (() -> Void)?
    var onSecondary: (() -> Void)?
    /// Presses that arrived inside the guard window and were ignored (tests).
    private(set) var ignoredPresses = 0
    private var shownAt: TimeInterval = 0
    private let seed: Int

    init(identifier: String, primaryID: String, primaryTitle: String, secondaryID: String, secondaryTitle: String) {
        primaryButton = ScribbleNSButton.flat(primaryTitle, identifier: primaryID, style: .primary, target: nil, action: nil)
        secondaryButton = ScribbleNSButton.flat(secondaryTitle, identifier: secondaryID, target: nil, action: nil)
        seed = AereTheme.seed(for: identifier)
        super.init(frame: .zero)
        primaryButton.target = self
        primaryButton.action = #selector(primaryPressed)
        secondaryButton.target = self
        secondaryButton.action = #selector(secondaryPressed)
        ScribbleLabels.identify(self, identifier, label: titleLabel.stringValue)
        for label in [bodyLabel, detailLabel, errorLabel] { AgentsLayout.wrap(label) }
        AgentsLayout.wrap(titleLabel)
        detailLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        for view in [titleLabel, bodyLabel, detailLabel, errorLabel, primaryButton, secondaryButton] as [NSView] { addSubview(view) }
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    /// Shows the card and (re)starts the press guard.
    func present() {
        shownAt = ProcessInfo.processInfo.systemUptime
        ignoredPresses = 0
        isHidden = false
        needsLayout = true
        window?.makeFirstResponder(self)
    }

    func dismiss() {
        isHidden = true
        if window?.firstResponder === self { window?.makeFirstResponder(nil) }
    }

    var acceptsAnswer: Bool {
        ProcessInfo.processInfo.systemUptime - shownAt >= AgentSettingsHooks.answerDelay
    }

    @objc private func primaryPressed() {
        guard acceptsAnswer else { ignoredPresses += 1; return }
        onPrimary?()
    }

    @objc private func secondaryPressed() {
        guard acceptsAnswer else { ignoredPresses += 1; return }
        onSecondary?()
    }

    override func cancelOperation(_ sender: Any?) { onSecondary?() }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { cancelOperation(nil) } else { super.keyDown(with: event) }
    }

    // MARK: Layout

    private let pad: CGFloat = 14
    private let shadowSize = AereTheme.shadowOffset

    func height(forWidth width: CGFloat) -> CGFloat {
        guard !isHidden else { return 0 }
        return plan(width: width, apply: false)
    }

    override func layout() {
        super.layout()
        _ = plan(width: bounds.width, apply: true)
    }

    @discardableResult
    private func plan(width: CGFloat, apply: Bool) -> CGFloat {
        let inner = width - 2 * pad - shadowSize
        var y = pad
        for label in [titleLabel, bodyLabel, detailLabel, errorLabel] {
            let height = AgentsLayout.height(of: label, width: inner)
            guard height > 0 else { continue }
            if apply { label.frame = NSRect(x: pad, y: y, width: inner, height: height) }
            y += height + 6
        }
        y += 4
        let primary = primaryButton.intrinsicContentSize
        let secondary = secondaryButton.intrinsicContentSize
        if apply {
            secondaryButton.frame = NSRect(x: pad + inner - secondary.width, y: y, width: secondary.width, height: secondary.height)
            primaryButton.frame = NSRect(x: secondaryButton.frame.minX - 8 - primary.width, y: y, width: primary.width,
                                         height: primary.height)
        }
        return y + max(primary.height, secondary.height) + pad + shadowSize
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ScribbleCardPainter.drawCard(ctx, rect: NSRect(x: 2, y: 2, width: bounds.width - 4 - shadowSize, height: bounds.height - 4 - shadowSize),
                                     seed: seed, dark: dark)
    }
}

/// A section of the Agents page: a header, content, its own height. The page lays sections out in order.
@MainActor
class AgentsSectionView: NSView, SettingsMeasured {
    var onNeedsRelayout: (() -> Void)?
    /// Whether the master switch is on (controls dim while it is off; the sections stay findable).
    private(set) var agentsOn = false
    private var appliedState: Bool?
    let headerLabel: NSTextField

    init(title: String, identifier: String) {
        headerLabel = ScribbleLabels.body(title, size: 15, swatch: .ink, weight: .semibold)
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: title)
        addSubview(headerLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    /// Re-reads settings (cheap, synchronous); starts a load only when the section has never loaded or is stale.
    func refresh() {}

    /// Called by the page with the master switch's state; loads start here when `on` and the page is in a window.
    func setAgentsOn(_ on: Bool) {
        guard on != appliedState else { return }
        appliedState = on
        agentsOn = on
        AgentsLayout.setControls(in: self, enabled: on)
        refresh()
    }

    /// Lays the section out (`apply`: puts its views there) and returns its height.
    func plan(width: CGFloat, apply: Bool) -> CGFloat { 0 }

    func height(forWidth width: CGFloat) -> CGFloat { plan(width: width, apply: false) }

    override func layout() {
        super.layout()
        _ = plan(width: bounds.width, apply: true)
    }

    /// (Settings redesign) False when the page groups this section under a shared header ("What agents can do"):
    /// the section's own title is hidden and takes no room.
    var showsHeader = true {
        didSet { headerLabel.isHidden = !showsHeader; relayout() }
    }

    /// Lays out the header (when shown); returns where the content starts.
    func headerBlock(width: CGFloat, apply: Bool) -> CGFloat {
        guard showsHeader else { return 0 }
        let headerHeight = ceil(headerLabel.fittingSize.height)
        if apply { headerLabel.frame = NSRect(x: 0, y: 0, width: width, height: headerHeight) }
        return headerHeight + 8
    }

    func relayout() {
        needsLayout = true
        onNeedsRelayout?()
    }

    /// `reveal`, with the page laid out first.
    func revealAfterLayout(_ view: NSView) {
        window?.contentView?.layoutSubtreeIfNeeded()
        reveal(view)
    }

    /// Scrolls the Settings window so `view` is visible.
    func reveal(_ view: NSView) {
        var ancestor: NSView? = superview
        while let current = ancestor {
            if let tabs = current as? AereSettingsTabsView { tabs.scrollToVisible(view); return }
            ancestor = current.superview
        }
    }
}

/// A section that is rows of Settings, one or more, each as wide as the group.
class AgentsRowsSection: AgentsSectionView, SettingsRowStack {
    private(set) var rows: [SettingsRowView] = []

    func setRows(_ rows: [SettingsRowView]) {
        showsHeader = false
        self.rows = rows
        rows.forEach { addSubview($0) }
    }

    private var shownRows: [SettingsRowView] { rows.filter { !$0.isHidden } }

    override func height(forWidth width: CGFloat) -> CGFloat { shownRows.map { $0.height(forWidth: width) }.reduce(0, +) }

    override func layout() {
        super.layout()
        var y: CGFloat = 0
        for row in shownRows {
            let height = row.height(forWidth: bounds.width)
            row.frame = NSRect(x: 0, y: y, width: bounds.width, height: height)
            y += height
        }
    }
}

/// A section set in from the edges of its group. Search finds it by its title and `words`: the names of what is, or can be, in it.
final class AgentsSectionBox: FlippedDrawnView, SettingsMeasured, SettingsFindable {
    private let words: [String]
    let section: AgentsSectionView
    private let insets: NSEdgeInsets

    init(_ section: AgentsSectionView, left: CGFloat = SettingsMetrics.rowInset, words: [String] = []) {
        self.section = section
        self.words = words
        insets = NSEdgeInsets(top: 10, left: left, bottom: 12, right: SettingsMetrics.rowInset)
        super.init(frame: .zero)
        section.showsHeader = false
        addSubview(section)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var rowID: String { section.accessibilityIdentifier() }
    var name: String { section.headerLabel.stringValue }
    var searchText: String { ([name] + words).joined(separator: " ") }
    func showFound() {}

    func height(forWidth width: CGFloat) -> CGFloat {
        ceil(section.height(forWidth: width - insets.left - insets.right)) + insets.top + insets.bottom
    }

    override func layout() {
        super.layout()
        section.frame = NSRect(x: insets.left, y: insets.top, width: bounds.width - insets.left - insets.right,
                               height: bounds.height - insets.top - insets.bottom)
    }
}

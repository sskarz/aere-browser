//
//  AgentPluginViews.swift
//  Aere Browser
//
//  (Plugins & Skills in Settings, 2026-12-29) What its pages are made of:
//    `aere.plugins.agent.<agent>`     the agents across the top, one chosen (`AgentPluginTabsView`)
//    `aere.plugins.row.<item>`        a plugin, tool, skill, command or helper agent (`AgentPluginRowView`): its `.switch`,
//                                     `.more` (the ··· menu) and `.action` (Update, Sign In)
//    `aere.plugins.form`              a field or two, Add and Cancel (`AgentPluginFormView`)
//    `aere.plugins.card.<n>`          a card in an agent's marketplace (`AgentPluginGridView`)
//

import AppKit
import Foundation
import SwiftUI

// MARK: - The agents

/// One agent: its mark and its name.
final class AgentPluginTabButton: SettingsSidebarButton, SettingsFindable {
    let kind: AgentPaneAgentKind
    private let agentName: String
    private let logo: AgentBrandLogo?
    static let height: CGFloat = 38

    init(_ kind: AgentPaneAgentKind) {
        self.kind = kind
        agentName = AereAgent(kind: kind).displayName
        logo = AereAgent(kind: kind).logo
        super.init(identifier: "aere.plugins.agent.\(kind.rawValue)", label: agentName)
        setAccessibilityRole(.radioButton)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // (Search in Settings finds each agent's page by it, before anything of the agent's has been read.)
    var rowID: String { accessibilityIdentifier() }
    var name: String { agentName }
    var searchText: String { "\(agentName) plugins skills tools MCP servers connectors commands helper agents instructions marketplace" }
    func showFound() { performClick(nil) }

    /// ← and → too: they stand side by side.
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 124 where onMove != nil: onMove?(1)
        case 123 where onMove != nil: onMove?(-1)
        default: super.keyDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        drawFace(ctx, dark: dark, radius: 10)
        let words = NSAttributedString(string: agentName, attributes: [.font: AereTheme.nsBodyFont(size: 13, weight: isChosen ? .bold : .semibold),
                                                                    .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark)])
        let size = words.size(), mark: CGFloat = 17, gap: CGFloat = 7, x = max(6, ((bounds.width - size.width - mark - gap) / 2).rounded())
        logo?.draw(in: CGRect(x: x, y: (bounds.midY - mark / 2).rounded(), width: mark, height: mark), ctx: ctx, dark: dark)
        let left = x + mark + gap, y = (bounds.midY - size.height / 2).rounded()
        words.draw(at: CGPoint(x: left, y: y))
        guard isChosen else { return }
        let line = ScribblePen.curve(through: ScribblePen.linePoints(from: CGPoint(x: left, y: y + size.height + 0.5), to: CGPoint(x: left + size.width, y: y + size.height + 0.5),
                                                                     seed: AereTheme.seed(for: agentName), wobble: 0.3)).cgPath
        ScribbleFlat.stroke(ctx, line, .accent, width: 2, dark: dark)
    }
}

final class AgentPluginTabsView: FlippedDrawnView, SettingsMeasured {
    let buttons = AgentPluginsBoard.kinds.map { AgentPluginTabButton($0) }
    var onPick: ((AgentPaneAgentKind) -> Void)?
    var chosen: AgentPaneAgentKind? {
        didSet {
            for button in buttons {
                button.isChosen = button.kind == chosen
                button.setAccessibilityValue(button.isChosen ? "selected" : "")
            }
        }
    }

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(false)
        for (index, button) in buttons.enumerated() {
            button.target = self
            button.action = #selector(pressed(_:))
            button.onMove = { [weak self] step in
                guard let self, self.buttons.indices.contains(index + step) else { return }
                self.window?.makeFirstResponder(self.buttons[index + step])
                self.buttons[index + step].performClick(nil)
            }
            addSubview(button)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func pressed(_ sender: AgentPluginTabButton) { onPick?(sender.kind) }

    func height(forWidth width: CGFloat) -> CGFloat { AgentPluginTabButton.height }

    override func layout() {
        super.layout()
        let gap: CGFloat = 6, width = (bounds.width - CGFloat(buttons.count - 1) * gap) / CGFloat(buttons.count)
        for (index, button) in buttons.enumerated() {
            button.frame = NSRect(x: (CGFloat(index) * (width + gap)).rounded(), y: 0, width: width.rounded(.down), height: AgentPluginTabButton.height)
        }
    }
}

// MARK: - A row

final class AgentPluginRowView: KeyedItemView, SettingsMeasured, SettingsFindable {
    enum Action: Equatable {
        case update, signIn
        var title: String { self == .update ? "Update" : "Sign In" }
    }

    struct Look: Equatable {
        var name: String
        var line: String
        var isProblem = false
        var picture: ProjectItemPictureView.Face
        /// Nil: it has no switch.
        var isOn: Bool?
        /// Other agents that read the same folder.
        var others: [AgentBrandLogo] = []
        var action: Action?
        var isBusy = false
        /// It opens something when it is pressed.
        var opens = false
    }

    let baseID: String
    private(set) var look: Look
    let toggle: ScribbleToggle
    let moreButton: ScribbleIconButton
    let actionButton: ScribbleNSButton
    var onSwitch: ((Bool) -> Void)?
    var onAction: ((Action) -> Void)?
    private let picture: ProjectItemPictureView
    private let nameLabel = ScribbleLabels.body("", size: 13.5, swatch: .ink, weight: .semibold)
    private let lineLabel = ScribbleLabels.body("", size: 12, swatch: .settingsInkSecondary)
    private var logos: [AgentBrandLogoView] = []
    private var isHovering = false { didSet { if isHovering != oldValue { needsDisplay = true } } }
    private var trackingArea: NSTrackingArea?
    static let height: CGFloat = 54

    init(itemID: String, kind: String, look: Look) {
        baseID = "aere.plugins.row.\(itemID)"
        self.look = look
        picture = ProjectItemPictureView(look.picture)
        toggle = ScribbleToggle(identifier: baseID + ".switch", label: look.name)
        moreButton = ScribbleIconButton(glyph: .more, identifier: baseID + ".more", label: "Options for \(look.name)")
        actionButton = .flat("", identifier: baseID + ".action", target: nil, action: nil)
        super.init(itemID: itemID, kind: kind)
        ScribbleLabels.identify(self, baseID, label: look.name)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        toggle.look = .onOff
        toggle.target = self
        toggle.action = #selector(switched)
        moreButton.target = self
        moreButton.action = #selector(morePressed)
        actionButton.target = self
        actionButton.action = #selector(actionPressed)
        for label in [nameLabel, lineLabel] {
            label.lineBreakMode = .byTruncatingTail
            label.setAccessibilityElement(false)
        }
        let parts: [NSView] = [picture, nameLabel, lineLabel, actionButton, toggle, moreButton]
        parts.forEach(addSubview)
        onSpace = { [weak self] in
            guard let self, !self.toggle.isHidden else { return }
            self.toggle.performClick(nil)
        }
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ look: Look) {
        guard look != self.look else { return }
        self.look = look
        apply()
    }

    private func apply() {
        let isOff = look.isOn == false
        nameLabel.stringValue = look.name
        nameLabel.textColor = (isOff ? AereTheme.Swatch.settingsInkSecondary : .ink).nsColor
        lineLabel.stringValue = look.line
        lineLabel.textColor = (look.isProblem ? AereTheme.Swatch.warningText : .settingsInkSecondary).nsColor
        toolTip = look.line.isEmpty ? nil : look.line
        picture.face = look.picture
        picture.isDim = isOff
        toggle.isHidden = look.isOn == nil
        toggle.isOn = look.isOn ?? true
        actionButton.isHidden = look.action == nil
        if let action = look.action {
            actionButton.title = look.isBusy && action == .update ? "Updating…" : action.title
            actionButton.setAccessibilityLabel("\(action.title) \(look.name)")
            actionButton.style = action == .signIn ? .primary : .secondary
            actionButton.faceSwatch = action == .signIn ? .accent : nil
            actionButton.isEnabled = !look.isBusy
        }
        if logos.compactMap(\.logo) != look.others {
            logos.forEach { $0.removeFromSuperview() }
            logos = look.others.map { AgentBrandLogoView(logo: $0, size: 15) }
            logos.forEach(addSubview)
        }
        setAccessibilityLabel(look.name)
        setAccessibilityValue([look.line, look.isOn.map { $0 ? "on" : "off" } ?? ""].filter { !$0.isEmpty }.joined(separator: ", "))
        needsLayout = true
        needsDisplay = true
    }

    // Search
    var rowID: String { baseID }
    var name: String { look.name }
    var searchText: String { look.name + " " + look.line }
    func showFound() { window?.makeFirstResponder(self) }

    @objc private func switched() { onSwitch?(toggle.isOn) }
    @objc private func actionPressed() { look.action.map { onAction?($0) } }
    @objc private func morePressed() {
        itemMenu?().build()?.popUp(positioning: nil, at: NSPoint(x: moreButton.frame.minX, y: moreButton.frame.maxY + 2), in: self)
    }

    override func accessibilityPerformPress() -> Bool {
        guard let onOpen else { return false }
        onOpen()
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHoverArea(&trackingArea, active: .activeInActiveApp)
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    /// One click opens a row that has a page; Finder takes a double-click.
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }
    override func mouseUp(with event: NSEvent) {
        guard event.clickCount == (look.opens ? 1 : 2), bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onOpen?()
    }

    func height(forWidth width: CGFloat) -> CGFloat { Self.height }

    override func layout() {
        super.layout()
        let side: CGFloat = 34, middle = bounds.midY
        picture.place(NSRect(x: SettingsMetrics.rowInset, y: middle - side / 2, width: side, height: side))
        var right = bounds.width - SettingsMetrics.rowInset + 5
        func put(_ view: NSView, _ size: NSSize, gap: CGFloat) {
            guard !view.isHidden else { return }
            view.frame = NSRect(x: (right - size.width).rounded(), y: (middle - size.height / 2).rounded(), width: size.width, height: size.height)
            right = view.frame.minX - gap
        }
        put(moreButton, NSSize(width: 28, height: 28), gap: 6)
        put(toggle, ScribbleToggle.switchSize, gap: 12)
        put(actionButton, actionButton.intrinsicContentSize, gap: 12)
        for logo in logos.reversed() { put(logo, NSSize(width: 15, height: 15), gap: 6) }
        let left = SettingsMetrics.rowInset + side + 11, width = max(0, right - left)
        let high = ceil(nameLabel.fittingSize.height), low = look.line.isEmpty ? 0 : ceil(lineLabel.fittingSize.height), top = ((bounds.height - high - low) / 2).rounded()
        nameLabel.frame = NSRect(x: left, y: top, width: width, height: high)
        lineLabel.frame = NSRect(x: left, y: top + high, width: width, height: low)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isHovering, look.opens, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ScribbleFlat.fill(ctx, CGPath(roundedRect: bounds.insetBy(dx: 5, dy: 4), cornerWidth: 9, cornerHeight: 9, transform: nil), .settingsHover,
                          dark: AereTheme.Swatch.isDark(effectiveAppearance))
    }
}

// MARK: - A form

/// A field or two under each other, what is wrong with them, and Add and Cancel.
final class AgentPluginFormView: FlippedDrawnView, SettingsMeasured, NSTextFieldDelegate {
    let fields: [ScribbleFieldBox]
    let addButton: ScribbleNSButton
    let cancelButton: ScribbleNSButton
    let problemLabel = SettingsText.note("")
    var onAdd: (([String]) -> Void)?
    var onCancel: (() -> Void)?
    private static let fieldHeight: CGFloat = 36, gap: CGFloat = 8

    /// `fields`: what each is called (VoiceOver) and says while it is empty, and its identifier.
    init(_ fields: [(identifier: String, placeholder: String)], add: String, canCancel: Bool = true) {
        self.fields = fields.map { ScribbleFieldBox(identifier: $0.identifier, placeholder: $0.placeholder) }
        addButton = .flat(add, identifier: "aere.plugins.form.add", style: .primary, target: nil, action: nil)
        cancelButton = .flat("Cancel", identifier: "aere.plugins.form.cancel", target: nil, action: nil)
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.plugins.form", label: add)
        setAccessibilityElement(false)
        ScribbleLabels.identify(problemLabel, "aere.plugins.form.problem")
        problemLabel.textColor = AereTheme.Swatch.warningText.nsColor
        addButton.target = self
        addButton.action = #selector(addPressed)
        cancelButton.target = self
        cancelButton.action = #selector(cancelPressed)
        cancelButton.isHidden = !canCancel
        for box in self.fields {
            box.field.delegate = self
            addSubview(box)
        }
        [problemLabel, addButton, cancelButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var isBusy = false {
        didSet {
            addButton.isEnabled = !isBusy
            fields.forEach { $0.field.isEditable = !isBusy }
        }
    }

    func say(_ problem: String) {
        guard problem != problemLabel.stringValue else { return }
        problemLabel.stringValue = problem
        problemLabel.setAccessibilityLabel(problem)
        settingsHeightChanged()
    }

    @objc private func addPressed() {
        guard !isBusy else { return }
        onAdd?(fields.map { $0.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) })
    }
    @objc private func cancelPressed() { onCancel?() }

    func controlTextDidChange(_ notification: Notification) { say("") }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): addPressed()
        case #selector(NSResponder.cancelOperation(_:)) where !cancelButton.isHidden: cancelPressed()
        default: return false
        }
        return true
    }

    func height(forWidth width: CGFloat) -> CGFloat { plan(width, apply: false) }

    override func layout() {
        super.layout()
        _ = plan(bounds.width, apply: true)
    }

    private func plan(_ width: CGFloat, apply: Bool) -> CGFloat {
        let left = SettingsMetrics.rowInset, wide = width - 2 * left
        var y = left
        for box in fields {
            if apply { box.frame = NSRect(x: left, y: y, width: wide, height: Self.fieldHeight) }
            y += Self.fieldHeight + Self.gap
        }
        let problem = SettingsText.height(problemLabel, wide)
        if apply { problemLabel.frame = NSRect(x: left, y: y, width: wide, height: problem) }
        if problem > 0 { y += problem + Self.gap }
        let add = addButton.intrinsicContentSize, cancel = cancelButton.intrinsicContentSize
        if apply {
            addButton.frame = NSRect(x: left + wide - add.width, y: y, width: add.width, height: add.height)
            cancelButton.frame = NSRect(x: addButton.frame.minX - SettingsMetrics.controlGap - cancel.width, y: y, width: cancel.width, height: cancel.height)
        }
        return y + add.height + left
    }
}

// MARK: - The marketplace's cards

final class AgentPluginGridView: FlippedDrawnView, SettingsMeasured {
    private(set) var cards: [ProjectMarketItemView] = []
    let moreButton = ProjectTextLinkButton(title: "Show more", identifier: "aere.plugins.showMore")
    var onOpen: ((ProjectPluginListing) -> Void)?
    var onMore: (() -> Void)?
    private var settling: InkSettle?
    private static let gap: CGFloat = 12, least: CGFloat = 184, moreHeight: CGFloat = 32

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(false)
        moreButton.onPress = { [weak self] in self?.onMore?() }
        moreButton.isHidden = true
        addSubview(moreButton)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// As they are seen, "Show more" last: cards are kept and made anew, so they were added in another order.
    override func accessibilityChildren() -> [Any]? {
        NSAccessibility.unignoredChildren(from: cards + (moreButton.isHidden ? [] : [moreButton]))
    }

    func show(_ listings: [ProjectPluginListing], added: Set<String>, hasMore: Bool) {
        let old = cards.map { ($0, InkSettle.place(of: $0)) }
        let known = Dictionary(cards.map { ($0.listing.id, $0) }, uniquingKeysWith: { first, _ in first })
        cards = listings.enumerated().map { index, listing in
            let identifier = "aere.plugins.card.\(index)", isAdded = added.contains(listing.id)
            if let card = known[listing.id], card.listing == listing, card.isAdded == isAdded {
                ScribbleLabels.identify(card, identifier, label: listing.name)
                return card
            }
            let card = ProjectMarketItemView(listing: listing, isAdded: isAdded, identifier: identifier)
            card.onOpen = { [weak self] in self?.onOpen?(listing) }
            addSubview(card)
            return card
        }
        let staying = Set(cards.map(ObjectIdentifier.init))
        for (card, _) in old where !staying.contains(ObjectIdentifier(card)) { card.removeFromSuperview() }
        moreButton.isHidden = !hasMore
        needsLayout = true
        settingsHeightChanged()
        enclosing(AereSettingsTabsView.self)?.layoutSubtreeIfNeeded()
        settle(from: old)
    }

    /// Only the ones on screen: the others are where they belong already.
    private func settle(from old: [(ProjectMarketItemView, InkSettle.Place)]) {
        guard window != nil, let run = InkSettle(in: self) else { return }
        run.take(over: settling)
        let places = Dictionary(old.map { (ObjectIdentifier($0.0), $0.1) }, uniquingKeysWith: { first, _ in first })
        for card in cards where card.frame.intersects(visibleRect) {
            guard let place = places[ObjectIdentifier(card)] else {
                run.fadeIn(card)
                continue
            }
            if place.frame.origin != card.frame.origin { run.glide(card, from: place) }
        }
        settling = run
        run.start()
    }

    private func columns(_ width: CGFloat) -> Int { max(1, Int((width + Self.gap) / (Self.least + Self.gap))) }

    func height(forWidth width: CGFloat) -> CGFloat {
        let columns = columns(width), rows = (cards.count + columns - 1) / columns
        return CGFloat(rows) * ProjectMarketItemView.height + CGFloat(max(0, rows - 1)) * Self.gap + (moreButton.isHidden ? 0 : Self.moreHeight)
    }

    override func layout() {
        super.layout()
        let columns = columns(bounds.width), side = ((bounds.width - CGFloat(columns - 1) * Self.gap) / CGFloat(columns)).rounded(.down)
        for (index, card) in cards.enumerated() {
            card.frame = NSRect(x: CGFloat(index % columns) * (side + Self.gap), y: CGFloat(index / columns) * (ProjectMarketItemView.height + Self.gap),
                                width: side, height: ProjectMarketItemView.height)
        }
        moreButton.frame = NSRect(x: ((bounds.width - moreButton.preferredWidth) / 2).rounded(), y: bounds.height - 24, width: moreButton.preferredWidth, height: 24)
    }
}

// MARK: - Text

/// A few words on the page itself, without a box.
final class AgentPluginNoteView: FlippedDrawnView, SettingsMeasured {
    let label: NSTextField

    init(_ label: NSTextField) {
        self.label = SettingsText.wrapping(label)
        super.init(frame: .zero)
        setAccessibilityElement(false)
        addSubview(label)
    }

    convenience init(identifier: String) {
        self.init(SettingsText.note(""))
        ScribbleLabels.identify(label, identifier)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var words: String {
        get { label.stringValue }
        set {
            guard newValue != label.stringValue else { return }
            label.stringValue = newValue
            label.setAccessibilityLabel(newValue)
            settingsHeightChanged()
        }
    }

    func height(forWidth width: CGFloat) -> CGFloat { SettingsText.height(label, width) }

    override func layout() {
        super.layout()
        label.frame = bounds
    }
}

/// The top of a plugin's page: its picture, who made it and where it is from, and what it says of itself.
final class AgentPluginHeadView: FlippedDrawnView, SettingsMeasured {
    private let picture = ProjectItemPictureView(.glyph(.puzzle))
    private let byLabel = SettingsText.note("")
    private let summaryLabel = SettingsText.label("")
    let pageButton = ProjectTextLinkButton(title: "Open its page", identifier: "aere.plugins.detail.page")
    private static let side: CGFloat = 60

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(false)
        ScribbleLabels.identify(byLabel, "aere.plugins.detail.by")
        ScribbleLabels.identify(summaryLabel, "aere.plugins.detail.summary")
        let parts: [NSView] = [picture, byLabel, summaryLabel, pageButton]
        parts.forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ listing: ProjectPluginListing) {
        picture.face = .plugin(name: listing.name, logo: listing.logo)
        byLabel.stringValue = [listing.maker.map { "By \($0)" } ?? "", listing.offers.isEmpty ? "" : listing.from].filter { !$0.isEmpty }.joined(separator: " · ")
        summaryLabel.stringValue = listing.summary
        let page = listing.homepage ?? listing.offers.first?.source.page
        pageButton.isHidden = page == nil
        pageButton.onPress = { page.map(AgentPluginLinks.open) }
        settingsHeightChanged()
    }

    func height(forWidth width: CGFloat) -> CGFloat { plan(width, apply: false) }

    override func layout() {
        super.layout()
        _ = plan(bounds.width, apply: true)
    }

    private func plan(_ width: CGFloat, apply: Bool) -> CGFloat {
        let left = Self.side + 16, wide = max(40, width - left)
        let by = SettingsText.height(byLabel, wide), summary = SettingsText.height(summaryLabel, wide), page: CGFloat = pageButton.isHidden ? 0 : 24
        let total = summary + by + page, y = max(0, ((Self.side - total) / 2).rounded())
        if apply {
            picture.place(NSRect(x: 2, y: 0, width: Self.side, height: Self.side))
            summaryLabel.frame = NSRect(x: left, y: y, width: wide, height: summary)
            byLabel.frame = NSRect(x: left, y: y + summary, width: wide, height: by)
            pageButton.frame = NSRect(x: left - 4, y: y + summary + by, width: pageButton.preferredWidth, height: 22)
        }
        return max(Self.side, total)
    }
}

/// What a plugin runs, line by line.
final class AgentPluginScriptView: FlippedDrawnView, SettingsMeasured {
    let label: NSTextField

    init(_ text: String) {
        label = SettingsText.wrapping(ScribbleLabels.body(text, size: 11.5, swatch: .settingsInkSecondary))
        label.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        label.isSelectable = true
        super.init(frame: .zero)
        setAccessibilityElement(false)
        ScribbleLabels.identify(label, "aere.plugins.detail.script", label: text)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func height(forWidth width: CGFloat) -> CGFloat { SettingsText.height(label, width) }

    override func layout() {
        super.layout()
        label.frame = bounds
    }
}

@MainActor
enum AgentPluginLinks {
    /// A web page, in a tab of Aere.
    static func open(_ url: URL) {
        guard !AereLaunchOptions.current.isXCTestHost else { return }
        guard let scheme = url.scheme, ["http", "https"].contains(scheme) else { return }
        let app = AereAppController.shared
        guard let browser = app.currentBrowser ?? app.openBrowserWindow() else { return }
        browser.openTab(url: url)
        browser.window?.makeKeyAndOrderFront(nil)
    }

    /// Makes the file when there is none yet, so that the person can write it.
    static func edit(_ file: URL) throws {
        let manager = FileManager.default
        if !manager.fileExists(atPath: file.path) {
            try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard manager.createFile(atPath: file.path, contents: nil) else { throw AgentToolsFailure("Aere couldn’t make \(file.lastPathComponent).") }
        }
        guard !AereLaunchOptions.current.isXCTestHost else { return }
        NSWorkspace.shared.open(file)
    }

    static func show(_ file: URL) {
        guard !AereLaunchOptions.current.isXCTestHost else { return }
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }
}

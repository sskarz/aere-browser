//
//  ProjectAgentItemViews.swift
//  Aere Browser
//
//  (Plugins & Skills in Settings, 2026-12-29) What the person's agents have for every chat (`ProjectAgentItems`), as a project
//  shows it:
//
//    - `ProjectAgentItemsBox`, "From your agents" under "Tools and skills" in the project's settings: a row for each, with one
//      switch for all of its agents. (For servers since 2026-12-22.)
//    - `ProjectAgentItemPopover`, what a picture under "From your agents" in the Context tab opens: a switch for each agent.
//
//  Off means: this project's chats go without it. The agents' settings stay as they are.
//

import AereAgentKit
import AppKit
import Foundation

enum ProjectAgentItemWords {
    /// "Claude Code and Codex", and for whom it is off here.
    static func line(_ item: ProjectAgentItem, _ off: [String: AgentChatLeftOut]) -> String {
        let agents = ProjectSharedTools.names(item.agents), without = item.agentsWithout(off), stay = item.owners.filter { $0.leftOut == nil }.map(\.kind)
        if stay.count == item.owners.count { return "\(agents) · can’t be turned off for one project" }
        if item.isOn(off) { return without.isEmpty ? agents : "\(agents) · Off here for \(ProjectSharedTools.names(without)) only" }
        return stay.isEmpty ? "\(agents) · Off in this project" : "Off in this project, but \(ProjectSharedTools.names(stay)) can’t leave it out"
    }
}

// MARK: - In the settings

/// One thing of the agents' own in the project's settings: "GitHub", "Claude Code and Codex", and its switch for this project.
final class ProjectAgentItemRowView: FlippedDrawnView {
    private(set) var item: ProjectAgentItem
    let toggle: ScribbleToggle
    let lineLabel = ScribbleLabels.body("", size: 13)
    private let picture: ProjectItemPictureView
    private let nameLabel = ScribbleLabels.body("", size: 15, swatch: .ink, weight: .medium)

    init(_ item: ProjectAgentItem, index: Int) {
        self.item = item
        picture = ProjectItemPictureView(item.picture)
        toggle = ScribbleToggle(identifier: "aere.context.shared.\(index).switch", label: "\(item.name) in this project")
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.context.shared.\(index)", label: item.name)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        toggle.look = .onOff
        for label in [nameLabel, lineLabel] {
            label.lineBreakMode = .byTruncatingTail
            label.setAccessibilityElement(false)
        }
        let parts: [NSView] = [picture, nameLabel, lineLabel, toggle]
        parts.forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ item: ProjectAgentItem, off: [String: AgentChatLeftOut], isReadOnly: Bool) {
        self.item = item
        let isOn = item.isOn(off)
        toggle.isHidden = isReadOnly || item.owners.allSatisfy { $0.leftOut == nil }
        toggle.isOn = isOn
        picture.face = item.picture
        picture.isDim = !isOn
        nameLabel.stringValue = item.name
        lineLabel.stringValue = ProjectAgentItemWords.line(item, off)
        lineLabel.toolTip = lineLabel.stringValue
        setAccessibilityLabel(item.name)
        setAccessibilityValue(lineLabel.stringValue)
        needsLayout = true
    }

    static let height: CGFloat = 56

    override func layout() {
        super.layout()
        picture.place(NSRect(x: 14, y: (bounds.height - 36) / 2, width: 36, height: 36))
        let size = toggle.isHidden ? .zero : toggle.intrinsicContentSize, right = bounds.width - SettingsMetrics.rowInset
        toggle.frame = NSRect(x: right - size.width, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        let width = max(0, right - 62 - (toggle.isHidden ? 0 : size.width + 10))
        nameLabel.frame = NSRect(x: 62, y: 8, width: width, height: 21)
        lineLabel.frame = NSRect(x: 62, y: 29, width: width, height: 18)
    }
}

/// "From your agents": what they have everywhere, with a switch for each. The agents are read when the page that shows it opens.
final class ProjectAgentItemsBox: FlippedDrawnView, SettingsMeasured {
    private let note = SettingsText.note("")
    private(set) var rows: [ProjectAgentItemRowView] = []
    private var project: UUID?
    private var look = ProjectAgentItems.Look()
    private var off: [String: AgentChatLeftOut] = [:]
    private var isReadOnly = false
    /// What the agents have is wanted now.
    var onOpen: (() -> Void)?
    var onSwitch: ((ProjectAgentItem, Bool) -> Void)?

    init() {
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.context.shared", label: "From your agents")
        setAccessibilityElement(false)
        ScribbleLabels.identify(note, "aere.context.shared.note")
        addSubview(note)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var noteLine: String { note.stringValue }

    /// Its page is on screen.
    func open() { onOpen?() }

    func apply(project: UUID?, _ look: ProjectAgentItems.Look, off: [String: AgentChatLeftOut], isReadOnly: Bool) {
        let isSameProject = project == self.project, ids = rows.map(\.item.id)
        (self.project, self.look, self.off, self.isReadOnly) = (project, look, off, isReadOnly)
        guard look.items.map(\.id) != ids else { return update() }
        let known = Dictionary(rows.map { ($0.item.id, $0) }, uniquingKeysWith: { first, _ in first })
        var fresh: [ProjectAgentItemRowView] = []
        rows.forEach { $0.removeFromSuperview() }
        // (Their places are in their identifiers, so they are made again.)
        rows = look.items.enumerated().map { index, item in
            let row = ProjectAgentItemRowView(item, index: index)
            row.toggle.target = self
            row.toggle.action = #selector(switched(_:))
            addSubview(row)
            if known[item.id] == nil { fresh.append(row) }
            return row
        }
        update()
        guard isSameProject, window != nil, !fresh.isEmpty, let run = InkSettle(in: self) else { return }
        fresh.forEach { run.fadeIn($0) }
        run.start()
    }

    @objc private func switched(_ sender: ScribbleToggle) {
        guard let row = rows.first(where: { $0.toggle === sender }) else { return }
        onSwitch?(row.item, sender.isOn)
    }

    /// (Nothing could be saved: the switches say how it is.)
    func showAgain() { update() }

    private func update() {
        for (row, item) in zip(rows, look.items) { row.show(item, off: off, isReadOnly: isReadOnly) }
        var words: [String] = []
        if look.isLoading { if rows.isEmpty { words.append("Looking at what your agents have…") } } else if rows.isEmpty { words.append("Nothing yet.") }
        if !look.unread.isEmpty { words.append("Aere couldn’t read what \(ProjectSharedTools.names(look.unread)) has.") }
        note.stringValue = words.joined(separator: " ")
        note.setAccessibilityLabel(note.stringValue)
        needsLayout = true
        needsDisplay = true
        settingsHeightChanged()
    }

    private func noteHeight(_ width: CGFloat) -> CGFloat {
        let height = SettingsText.height(note, width - 2 * SettingsMetrics.rowInset)
        return height == 0 ? 0 : max(SettingsMetrics.rowMinimum, height + 2 * SettingsMetrics.rowPadding)
    }

    func height(forWidth width: CGFloat) -> CGFloat { CGFloat(rows.count) * ProjectAgentItemRowView.height + noteHeight(width) }

    override func layout() {
        super.layout()
        var y: CGFloat = 0
        for row in rows {
            row.frame = NSRect(x: 0, y: y, width: bounds.width, height: ProjectAgentItemRowView.height)
            y += ProjectAgentItemRowView.height
        }
        let height = noteHeight(bounds.width), text = SettingsText.height(note, bounds.width - 2 * SettingsMetrics.rowInset)
        note.frame = NSRect(x: SettingsMetrics.rowInset, y: y + (height - text) / 2, width: bounds.width - 2 * SettingsMetrics.rowInset, height: text)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(AereTheme.Swatch.settingsLine.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance)))
        for row in (rows as [NSView] + (noteLine.isEmpty ? [] : [note])).dropFirst() {
            let top = row === note ? CGFloat(rows.count) * ProjectAgentItemRowView.height : row.frame.minY
            ctx.fill(CGRect(x: 0, y: top - SettingsMetrics.separator / 2, width: bounds.width, height: SettingsMetrics.separator))
        }
    }
}

// MARK: - At its picture

/// A switch for each agent that has it, at its picture in the Context tab.
@MainActor
final class ProjectAgentItemPopover: NSObject, NSPopoverDelegate {
    let view: ProjectAgentItemCardView
    private var popover: NSPopover?
    private(set) var isOpen = false
    var onClose: (() -> Void)?

    init(_ item: ProjectAgentItem, off: [String: AgentChatLeftOut]) {
        view = ProjectAgentItemCardView(item)
        super.init()
        view.show(item, off: off)
        view.onEscape = { [weak self] in self?.close() }
    }

    /// (Tests) Nothing pops up in a test: press what is in `view`.
    func show(at anchor: NSView) {
        isOpen = true
        guard !AereLaunchOptions.current.isXCTestHost, anchor.window != nil else { return }
        let controller = NSViewController(), popover = NSPopover()
        controller.view = view
        // (As the question before something is removed: `ItemDeleteConfirm`.)
        let look = NSAppearance(named: AereTheme.Swatch.isDark(anchor.effectiveAppearance) ? .darkAqua : .aqua)
        view.appearance = look
        popover.appearance = look
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = controller
        popover.contentSize = view.frame.size
        self.popover = popover
        popover.show(relativeTo: anchor.bounds.insetBy(dx: 0, dy: 8), of: anchor, preferredEdge: .maxY)
        ItemDeleteConfirmPaper.lay(under: view)
        view.window?.makeKey()
        view.window?.makeFirstResponder(view)
    }

    func close() {
        if let popover, popover.isShown { return popover.close() }
        ended()
    }

    private func ended() {
        guard isOpen else { return }
        isOpen = false
        onClose?()
    }

    func popoverWillClose(_ notification: Notification) { ended() }
}

final class ProjectAgentItemCardView: FlippedView {
    private(set) var item: ProjectAgentItem
    private(set) var rows: [AgentLine] = []
    var onSwitch: ((AgentPaneAgentKind, Bool) -> Void)?
    var onEscape: (() -> Void)?
    private let nameLabel: NSTextField
    let settingsButton = ProjectTextLinkButton(title: "Open in Settings", identifier: "aere.context.agentItem.settings", size: 13)

    static let width: CGFloat = 270, pad: CGFloat = 14, rowHeight: CGFloat = 36

    /// An agent's logo and name, and its switch or "Always on".
    final class AgentLine: FlippedDrawnView {
        let kind: AgentPaneAgentKind
        let toggle: ScribbleToggle
        let alwaysLabel = ScribbleLabels.body("Always on", size: 12.5)
        private let logo: AgentBrandLogoView
        private let label: NSTextField

        init(_ kind: AgentPaneAgentKind, of item: String) {
            self.kind = kind
            let agent = AereAgent(kind: kind)
            logo = AgentBrandLogoView(logo: agent.logo, size: 18)
            label = ScribbleLabels.body(agent.displayName, size: 13.5, swatch: .ink, weight: .medium)
            toggle = ScribbleToggle(identifier: "aere.context.agentItem.\(kind.rawValue)", label: "\(item) in this project for \(agent.displayName)")
            super.init(frame: .zero)
            toggle.look = .onOff
            let parts: [NSView] = [logo, label, alwaysLabel, toggle]
            parts.forEach(addSubview)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func layout() {
            super.layout()
            let size = toggle.intrinsicContentSize, always = ceil(alwaysLabel.attributedStringValue.size().width) + 4
            logo.frame = NSRect(x: 0, y: (bounds.height - 18) / 2, width: 18, height: 18)
            toggle.frame = NSRect(x: bounds.width - size.width, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
            alwaysLabel.frame = NSRect(x: bounds.width - always, y: (bounds.height - 18) / 2, width: always, height: 18)
            label.frame = NSRect(x: 27, y: (bounds.height - 19) / 2, width: max(0, bounds.width - 27 - max(size.width, always) - 8), height: 19)
        }
    }

    init(_ item: ProjectAgentItem) {
        self.item = item
        nameLabel = ScribbleLabels.body(item.name, size: 14, swatch: .ink, weight: .semibold)
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.context.agentItem", label: item.name)
        nameLabel.lineBreakMode = .byTruncatingTail
        [nameLabel, settingsButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ item: ProjectAgentItem, off: [String: AgentChatLeftOut]) {
        self.item = item
        if rows.map(\.kind) != item.agents {
            rows.forEach { $0.removeFromSuperview() }
            rows = item.agents.map { kind in
                let row = AgentLine(kind, of: item.name)
                row.toggle.target = self
                row.toggle.action = #selector(switched(_:))
                addSubview(row)
                return row
            }
        }
        for (row, owner) in zip(rows, item.owners) {
            row.toggle.isHidden = owner.leftOut == nil
            row.alwaysLabel.isHidden = owner.leftOut != nil
            row.toggle.isOn = item.isOn(for: owner.kind, off)
        }
        setFrameSize(NSSize(width: Self.width, height: Self.pad + 28 + CGFloat(rows.count) * Self.rowHeight + 13 + 26 + 10))
        needsLayout = true
    }

    @objc private func switched(_ sender: ScribbleToggle) {
        guard let row = rows.first(where: { $0.toggle === sender }) else { return }
        onSwitch?(row.kind, sender.isOn)
    }

    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) { if event.keyCode == 53 { onEscape?() } else { super.keyDown(with: event) } }
    override func cancelOperation(_ sender: Any?) { onEscape?() }

    override func layout() {
        super.layout()
        let inner = bounds.width - 2 * Self.pad
        nameLabel.frame = NSRect(x: Self.pad, y: Self.pad, width: inner, height: 20)
        var y = Self.pad + 28
        for row in rows {
            row.frame = NSRect(x: Self.pad, y: y, width: inner, height: Self.rowHeight)
            y += Self.rowHeight
        }
        settingsButton.frame = NSRect(x: Self.pad - 4, y: y + 13, width: settingsButton.preferredWidth, height: 26)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        AereTheme.Swatch.ink.nsColor.setStroke()
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), xRadius: 14.5, yRadius: 14.5)
        outline.lineWidth = 1.5
        outline.stroke()
        AereTheme.Swatch.rule.nsColor.setFill()
        NSRect(x: Self.pad, y: settingsButton.frame.minY - 7, width: bounds.width - 2 * Self.pad, height: 1).fill()
    }
}

// MARK: - The window

extension BrowserWindowController {
    func wireProjectAgentItems(_ context: ProjectContextActions) {
        // (Asked for while the page is being filled in.)
        context.onLookAtAgents = { [weak self] in DispatchQueue.main.async { self?.lookAtAgentItems() } }
        context.onSwitchAgentItem = { [weak self] item, kind, isOn in
            guard let self, let project = self.openProjectID else { return false }
            guard ProjectSharedTools.turn(isOn, item.parts(for: kind), in: project) else {
                self.rootView.pageNotice.show(ProjectKit.saveFailure, kind: .problem)
                return false
            }
            self.projectKitChanged(in: project)
            return true
        }
        context.onOpenAgentSettings = { kind in
            if let kind { AgentPluginsBoard.shared.agent = kind }
            AereAppController.shared.showSettings().tabsView.select("plugins", animated: false)
        }
    }

    /// What the agents have is on screen in a project: read now, and followed while a project is.
    private func lookAtAgentItems() {
        let board = AgentPluginsBoard.shared, market = ProjectMarketplace.shared
        guard AereSettings.shared.agentsEnabled, openProject?.isArchived == false else { return }
        // (A test never starts the agents of the Mac it runs on.)
        guard !AereLaunchOptions.current.isXCTestHost || AgentPluginsServices.testHarness != nil else { return }
        var hasAsked = !market.listings.isEmpty || (AereLaunchOptions.current.isXCTestHost && ProjectMarketplace.testLists == nil)
        let changed: () -> Void = { [weak self] in
            guard let self, self.showsProjectPage, let project = self.openProjectID,
                  self.projectSettingsCard != nil || self.projectDeskStorage?.threadsPanel.tab == .context else { return }
            ProjectAgentItems.tidy(project)
            self.refreshProjectDesk()
            // (The marketplaces know a plugin's picture and the way its name is written.)
            if !hasAsked, AgentPluginsBoard.kinds.contains(where: { !board.look($0).setup.plugins.isEmpty }) {
                hasAsked = true
                market.load()
            }
        }
        board.watch(self, changed)
        market.watch(self, changed)
        board.glance()
        changed()
    }
}

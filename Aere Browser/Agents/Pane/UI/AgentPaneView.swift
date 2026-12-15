//
//  AgentPaneView.swift
//  Aere Browser
//
//  (M18 Phase 5, pane-ui) The Agent pane's views (`aere.agentPane`): a card beside the page card, drawn in Scribble.
//  Top to bottom: the header (agent name and state, chat history `aere.agentPane.history`, open as a tab / back to the
//  side `aere.agentPane.placement`, New Chat `aere.agentPane.newChat`, close `aere.agentPane.close`), other agents'
//  sessions (MCP / command line) as condensed rows, then the chat: the transcript, the plan, the permission card and
//  the composer card (`AgentPaneComposerView`: files, context tokens, message, + menu, the agent / model / folder chips,
//  options pills, Send / Stop). (Agents redesign PR 2) There is no agent chooser: before the first message the chat is
//  the new chat box — the heading (`aere.agentPane.empty`), the composer under it and "Recent" under that
//  (`aere.agentPane.recent`); with no chat (no agent ready, or still looking) only the heading and its line show. The
//  pane's pop-up menus (`AgentPaneMenuView`) open above their buttons. Files dropped anywhere on the chat attach to the
//  next message. (2026-12-12) Pages the agent works on are no longer shown inside the pane: they are tabs in the
//  window's sidebar, marked as the agent's. In a tab (`isInTab`) the same view fills the page card, its content in a
//  centred column.
//  Every control is an AppKit view (tests press them with real events). `AgentPaneController` drives it.
//

import AppKit
import Foundation

/// One other agent's session (MCP / command line): what it does now, Watch / Take over / Stop; a click on the line
/// shows its last steps.
/// (2026-12-14, chat UI while agents work) The line is a plain left-aligned link (it was a full-width pill with its
/// text centred), and the buttons are laid out again whenever one shows or hides: a row first shown before its agent
/// had a tab kept Watch / Take over at a zero frame, drawn on top of each other above the row.
final class AgentPaneExternalRow: FlippedView {
    let sessionID: AgentSessionID
    let line = AgentPaneExternalLine(frame: .zero)
    let watchButton = ScribbleNSButton(frame: .zero)
    let takeOverButton = ScribbleNSButton(frame: .zero)
    let stopButton = ScribbleNSButton(frame: .zero)
    private let steps = AgentPaneRowView.label("", font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular),
                                               swatch: .inkSecondary, selectable: false)
    private(set) var isExpanded = false
    var onToggle: (() -> Void)?
    static let lineHeight: CGFloat = 20
    static let buttonHeight: CGFloat = 26

    init(sessionID: AgentSessionID, index: Int) {
        self.sessionID = sessionID
        super.init(frame: .zero)
        line.target = self
        line.action = #selector(toggled)
        ScribbleLabels.identify(line, "aere.agentPane.external.\(index)", label: "Agent session")
        addSubview(line)
        for (button, id, title) in [(watchButton, "aere.agentPane.external.watch.\(index)", "Watch"),
                                    (takeOverButton, "aere.agentPane.external.takeOver.\(index)", "Take over"),
                                    (stopButton, "aere.agentPane.external.stop.\(index)", "Stop")] {
            button.title = title
            button.style = .secondary
            button.titleSize = 12
            button.seed = AereTheme.seed(for: id)
            button.refusesFirstResponder = true
            ScribbleLabels.identify(button, id, label: title)
            addSubview(button)
        }
        steps.isHidden = true
        addSubview(steps)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// `canWatch`: the session has a tab (Watch and Take over show).
    func show(summary: String, history: [String], canWatch: Bool = true) {
        let title = (isExpanded ? "⌄ " : "› ") + summary
        if line.title != title { line.title = title }
        line.toolTip = summary
        line.setAccessibilityValue(isExpanded ? "expanded" : "collapsed")
        let text = history.suffix(8).joined(separator: "\n")
        let stepsHidden = !isExpanded || history.isEmpty
        let changed = steps.stringValue != text || steps.isHidden != stepsHidden
            || watchButton.isHidden == canWatch || takeOverButton.isHidden == canWatch
        steps.stringValue = text
        steps.isHidden = stepsHidden
        watchButton.isHidden = !canWatch
        takeOverButton.isHidden = !canWatch
        if changed { needsLayout = true }
    }

    @objc private func toggled() {
        isExpanded.toggle()
        onToggle?()
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        var h: CGFloat = Self.lineHeight + 4 + Self.buttonHeight
        if !steps.isHidden { h += AgentPaneRowView.textHeight(steps, width: width - 16) + 4 }
        return h
    }

    override func layout() {
        super.layout()
        line.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Self.lineHeight)
        var y: CGFloat = Self.lineHeight + 4
        if !steps.isHidden {
            let h = AgentPaneRowView.textHeight(steps, width: bounds.width - 16)
            steps.frame = NSRect(x: 12, y: y, width: bounds.width - 16, height: h)
            y += h + 4
        }
        var x: CGFloat = 12
        for button in [watchButton, takeOverButton, stopButton] {
            guard !button.isHidden else { button.frame = .zero; continue }
            let size = button.intrinsicContentSize
            let width = min(size.width, max(0, bounds.width - x))
            button.frame = NSRect(x: x, y: y, width: width, height: Self.buttonHeight)
            x += width + 6
        }
    }
}

/// The other agent's line: "› Claude Code · Reading the page", left-aligned on one line, the tail cut with "…"; the
/// agent's name in ink, what it does in grey. Underlined under the pointer.
final class AgentPaneExternalLine: ScribbleDrawnButton {
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .none
        refusesFirstResponder = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override var title: String { didSet { if title != oldValue { needsDisplay = true } } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHoverArea(&trackingArea, active: .activeInActiveApp)
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    /// The line as drawn (the name up to the first " · " in ink, the rest grey).
    func attributedLine(dark: Bool) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let text = NSMutableAttributedString(string: title, attributes: [
            .font: AereTheme.nsBodyFont(size: 12, weight: .medium),
            .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark),
            .paragraphStyle: paragraph,
        ])
        let name = (title as NSString).range(of: " · ")
        let nameEnd = name.location == NSNotFound ? text.length : name.location
        text.addAttributes([.font: AereTheme.nsBodyFont(size: 12, weight: .bold), .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark)],
                           range: NSRange(location: 0, length: nameEnd))
        if hovering { text.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: NSRange(location: 0, length: text.length)) }
        return text
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let rect = NSRect(x: 0, y: (bounds.height - 16) / 2, width: bounds.width, height: 17)
        attributedLine(dark: dark).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

/// (Agents redesign PR 2) The new chat box's heading: the Aere mark and "What should we work on?". With no agent ready,
/// one quiet line under it links to Settings ▸ AI Agents (`aere.agentPane.noAgent`) and nothing more.
final class AgentPaneEmptyView: FlippedView {
    let mark = AereBrowserMarkView()
    let title = AgentPaneRowView.label("What should we work on?", font: AereTheme.nsTitleFont(size: 19, weight: .bold), selectable: false)
    let noAgentLink = AgentPaneLinkButton(frame: .zero)
    var onOpenSettings: (() -> Void)?
    static let heading = "What should we work on?"

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.agentPane.empty", label: "New chat")
        title.alignment = .center
        ScribbleLabels.identify(title, "aere.agentPane.heading", label: Self.heading)
        noAgentLink.title = AgentPaneAgentPicking.noAgentLine
        noAgentLink.toolTip = "Open Settings ▸ AI Agents"
        noAgentLink.target = self
        noAgentLink.action = #selector(settingsPressed)
        ScribbleLabels.identify(noAgentLink, "aere.agentPane.noAgent", label: AgentPaneAgentPicking.noAgentLine)
        noAgentLink.isHidden = true
        [mark, title, noAgentLink].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// `noAgent`: no agent is ready (the line to Settings shows).
    func show(noAgent: Bool) {
        title.stringValue = Self.heading
        noAgentLink.isHidden = !noAgent
        needsLayout = true
    }

    @objc private func settingsPressed() { onOpenSettings?() }

    func preferredHeight(width: CGFloat) -> CGFloat {
        let inner = max(40, width - 16)
        var h: CGFloat = 42 + 10 + AgentPaneRowView.textHeight(title, width: inner)
        if !noAgentLink.isHidden { h += 10 + 18 }
        return h
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let inner = max(40, width - 16)
        var y: CGFloat = 0
        mark.frame = NSRect(x: (width - 60) / 2, y: y, width: 60, height: 42)
        y += 42 + 10
        let th = AgentPaneRowView.textHeight(title, width: inner)
        title.frame = NSRect(x: 8, y: y, width: inner, height: th)
        y += th + 10
        if !noAgentLink.isHidden {
            let w = min(inner, noAgentLink.textWidth + 4)
            noAgentLink.frame = NSRect(x: (width - w) / 2, y: y, width: w, height: 18)
        }
    }
}

/// (Agents redesign PR 4) The coordinator chat's sub-line: "Coordinator · <agent> ·", a chip per project folder (a click
/// shows it in Finder) and "How the coordinator works" (Starts threads / Plans first).
final class AgentPaneCoordinatorLine: FlippedView {
    private let label = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 11.5), swatch: .inkSecondary, selectable: false)
    private(set) var folderChips: [AgentPanePillButton] = []
    let modeChip = AgentPanePillButton(identifier: "aere.coordinator.mode", label: "How the coordinator works")
    var onFolder: ((URL) -> Void)?
    var onMode: ((NSView) -> Void)?
    private var folders: [URL] = []
    /// "Coordinator · Antigravity" (the label adds " ·" only when a folder chip follows).
    private var baseText = ""
    static let height: CGFloat = 26

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.coordinator.line", label: "Coordinator")
        label.maximumNumberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        modeChip.target = self
        modeChip.action = #selector(modePressed)
        modeChip.toolTip = "How the coordinator works: it starts threads itself, or plans first and you start them."
        [label, modeChip].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func apply(agent: String, folders: [URL], plansFirst: Bool) {
        // The dot only leads into folder chips (layout drops it again when none fits).
        baseText = "Coordinator · \(agent)"
        label.stringValue = baseText + (folders.isEmpty ? "" : " ·")
        label.setAccessibilityValue("Coordinator · \(agent)")
        setAccessibilityValue("Coordinator · \(agent)")
        modeChip.title = ProjectCoordinator.modeName(plansFirst: plansFirst)
        modeChip.setAccessibilityValue(plansFirst ? "plans" : "starts")
        if folders != self.folders {
            self.folders = folders
            folderChips.forEach { $0.removeFromSuperview() }
            folderChips = folders.enumerated().map { index, folder in
                let chip = AgentPanePillButton(identifier: "aere.coordinator.folder.\(index)", label: folder.lastPathComponent)
                chip.title = FileManager.default.displayName(atPath: folder.path)
                chip.toolTip = "Show \(folder.path) in Finder"
                chip.tag = index
                chip.target = self
                chip.action = #selector(folderPressed(_:))
                addSubview(chip)
                return chip
            }
        }
        needsLayout = true
    }

    @objc private func folderPressed(_ sender: NSButton) {
        guard sender.tag < folders.count else { return }
        onFolder?(folders[sender.tag])
    }

    @objc private func modePressed() { onMode?(modeChip) }

    override func layout() {
        super.layout()
        // (2026-12-14) "Coordinator · Antigravity ·" ends in a dot only when a folder chip follows it.
        let full = baseText
        let font = label.font ?? AereTheme.nsBodyFont(size: 11.5)
        let lw = min(bounds.width * 0.5, ceil(NSAttributedString(string: full + " ·", attributes: [.font: font]).size().width) + 6)
        var x = lw + 4
        let modeWidth = modeChip.intrinsicContentSize.width
        let room = bounds.width - modeWidth - 8
        for chip in folderChips {
            let w = min(chip.intrinsicContentSize.width, 160)
            chip.isHidden = x + w > room
            if !chip.isHidden { chip.frame = NSRect(x: x, y: 1, width: w, height: AgentPanePillButton.height) }
            x += w + 4
        }
        let shown = folderChips.allSatisfy(\.isHidden) ? full : full + " ·"
        if label.stringValue != shown { label.stringValue = shown }
        label.frame = NSRect(x: 0, y: 5, width: lw, height: 16)
        modeChip.frame = NSRect(x: max(lw + 4, bounds.width - modeWidth), y: 1, width: modeWidth, height: AgentPanePillButton.height)
    }
}

final class AgentPaneView: ScribbleDrawnView {
    /// (Agents redesign PR 4) What the header shows for a project's coordinator chat (nil: an ordinary chat).
    struct CoordinatorHeader: Equatable {
        var name: String
        var icon: ProjectIcon
        var agent: String
        var folders: [URL]
        var plansFirst: Bool
    }

    var coordinatorHeader: CoordinatorHeader? {
        didSet {
            guard coordinatorHeader != oldValue else { return }
            if let header = coordinatorHeader {
                headerStamp.icon = header.icon
                titleLabel.stringValue = header.name
                coordinatorLine.apply(agent: header.agent, folders: header.folders, plansFirst: header.plansFirst)
            }
            headerStamp.isHidden = coordinatorHeader == nil
            coordinatorMoreButton.isHidden = coordinatorHeader == nil
            coordinatorLine.isHidden = coordinatorHeader == nil
            needsLayout = true
            needsDisplay = true
        }
    }
    /// The project's stamp before its name, and its ··· (the project menu).
    let headerStamp = ProjectIconView(frame: .zero)
    let coordinatorMoreButton = NSButton(title: "···", target: nil, action: nil)
    let coordinatorLine = AgentPaneCoordinatorLine(frame: .zero)
    var onCoordinatorMore: ((NSView) -> Void)?
    var onCoordinatorFolder: ((URL) -> Void)? {
        get { coordinatorLine.onFolder }
        set { coordinatorLine.onFolder = newValue }
    }
    var onCoordinatorMode: ((NSView) -> Void)? {
        get { coordinatorLine.onMode }
        set { coordinatorLine.onMode = newValue }
    }

    // Header
    /// (2026-12-12) The chat's agent logo before its name.
    let headerLogo = AgentBrandLogoView(logo: nil, size: 20)
    let titleLabel = AgentPaneRowView.label("Agent", font: AereTheme.nsTitleFont(size: 15, weight: .bold), selectable: false)
    let statusLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 11), swatch: .inkSecondary, selectable: false)
    /// (2026-12-14) The header's state ("working · 1:24"); a change lays the header out again (the title gives it room).
    var status: String {
        get { statusLabel.stringValue }
        set {
            guard newValue != statusLabel.stringValue else { return }
            statusLabel.stringValue = newValue
            needsLayout = true
        }
    }
    let newChatButton = ScribbleIconButton(glyph: .plus, identifier: "aere.agentPane.newChat", label: "New Chat")
    let closeButton = ScribbleIconButton(glyph: .close, identifier: "aere.agentPane.close", label: "Close Agent Pane")
    /// (2026-12-12) The agent's own earlier chats (listed by the agent, not by Aere).
    let historyButton = ScribbleIconButton(glyph: .clock, identifier: "aere.agentPane.history", label: "Earlier chats")
    /// (2026-12-12) Opens the chat as a tab (full width), or puts it back beside the page.
    let placementButton = ScribbleIconButton(glyph: .expand, identifier: "aere.agentPane.placement", label: "Open as a Tab")
    // Body
    let unavailableLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 12.5), swatch: .inkSecondary, selectable: false)
    /// (2026-12-11) Under the off note: switches Agents on right here (the same switch as Settings ▸ Agents).
    let turnOnButton = ScribbleNSButton(frame: .zero)
    /// (Project Spaces, step 1) The chats of this window, under the header (`showsChatStrip`).
    let chatStrip = AgentPaneChatStrip(frame: .zero)
    /// (Project Spaces, step 1) Where the chat on screen works ("aere-browser · own copy · aere/claude-3f2a"); a click
    /// shows the folder in Finder.
    let workplaceButton = AgentPaneLinkButton(frame: .zero)
    var showsChatStrip = false { didSet { if showsChatStrip != oldValue { needsLayout = true } } }
    /// The chat on screen's folder line (nil: no line).
    var workplaceLine: String? {
        didSet {
            guard workplaceLine != oldValue else { return }
            workplaceButton.title = workplaceLine ?? ""
            workplaceButton.setAccessibilityValue(workplaceLine ?? "")
            needsLayout = true
        }
    }
    let transcript = AgentPaneTranscriptView(frame: .zero)
    /// (Agents redesign PR 2) The new chat box's heading, and "Recent" under the box.
    let empty = AgentPaneEmptyView(frame: .zero)
    let recentList = AgentPaneRecentList(frame: .zero)
    let plan = AgentPanePlanView(frame: .zero)
    private(set) var permissionCard: AgentPanePermissionCard?
    private(set) var externalRows: [AgentPaneExternalRow] = []
    let composerCard = AgentPaneComposerView(frame: .zero)
    /// The message field (`aere.agentPane.composer`).
    var composer: AgentPaneComposerTextView { composerCard.textView }
    var sendButton: AgentPaneRoundButton { composerCard.sendButton }
    var stopButton: AgentPaneRoundButton { composerCard.stopButton }
    /// The open pop-up menu (add, model, options), with the shield that closes it on a click outside.
    private(set) var popUpMenu: AgentPaneMenuView?
    private weak var menuAnchor: NSView?
    private let menuShield = AgentPaneMenuShield()
    var onMenuClosed: (() -> Void)?
    /// Files dropped on the pane (the pasteboard is handed over).
    var onDropFiles: ((NSPasteboard) -> Bool)?

    /// `newChat`: no chat on screen (no agent is ready, or the pane is still looking): the heading and its line, and
    /// Recent. `chat`: a chat (before its first message, the new chat box).
    enum Mode { case newChat, chat, unavailable }
    var mode: Mode = .newChat { didSet { if mode != oldValue { closeMenu(); needsLayout = true } } }
    /// The off note shows "Turn on Agents" (Agents are switched off, rather than unavailable for another reason).
    var offersTurnOn = false { didSet { if offersTurnOn != oldValue { needsLayout = true } } }
    /// (2026-12-12) Shown in the page card as a tab (full width) instead of beside it.
    var isInTab = false {
        didSet {
            guard isInTab != oldValue else { return }
            placementButton.setAccessibilityLabel(isInTab ? "Move to the Side" : "Open as a Tab")
            placementButton.toolTip = isInTab ? "Move to the side" : "Open as a tab"
            placementButton.setAccessibilityValue(isInTab ? "tab" : "side")
            closeMenu()
            needsLayout = true
            needsDisplay = true
        }
    }
    /// The agent can list its earlier chats (the history button shows).
    var offersHistory = false { didSet { if offersHistory != oldValue { needsLayout = true } } }
    /// The widest the content gets in a tab (a chat column, not the whole card).
    static let tabColumnWidth: CGFloat = 780
    /// A turn runs: Stop instead of Send.
    var isTurnRunning = false {
        didSet {
            guard isTurnRunning != oldValue else { return }
            composerCard.isTurnRunning = isTurnRunning
            needsLayout = true
        }
    }
    /// The chat has nothing in it yet: the empty state shows instead of the transcript.
    var showsEmpty = false { didSet { if showsEmpty != oldValue { needsLayout = true } } }
    private var cardRect: NSRect = .zero

    static let headerHeight: CGFloat = 46

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.agentPane", label: "Agent pane")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)

        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        ScribbleLabels.identify(statusLabel, "aere.agentPane.status", label: "Agent state")
        statusLabel.maximumNumberOfLines = 1
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.cell?.wraps = false
        placementButton.toolTip = "Open as a tab"
        placementButton.setAccessibilityValue("side")
        historyButton.toolTip = "Earlier chats"
        ScribbleLabels.identify(unavailableLabel, "aere.agentPane.unavailable", label: "Agents unavailable")
        turnOnButton.title = "Turn on Agents"
        turnOnButton.style = .primary
        turnOnButton.seed = AereTheme.seed(for: "aere.agentPane.turnOn")
        turnOnButton.refusesFirstResponder = true
        ScribbleLabels.identify(turnOnButton, "aere.agentPane.turnOn", label: "Turn on Agents")
        workplaceButton.toolTip = "Show in Finder"
        ScribbleLabels.identify(workplaceButton, "aere.agentPane.workplace", label: "Where this chat works")
        menuShield.onClick = { [weak self] in self?.closeMenu() }
        headerStamp.isHidden = true
        coordinatorMoreButton.isHidden = true
        coordinatorMoreButton.isBordered = false
        coordinatorMoreButton.font = AereTheme.nsBodyFont(size: 14, weight: .heavy)
        coordinatorMoreButton.contentTintColor = AereTheme.Swatch.inkSecondary.nsColor
        coordinatorMoreButton.target = self
        coordinatorMoreButton.action = #selector(coordinatorMorePressed)
        coordinatorMoreButton.toolTip = "Rename, folders, coordinator, things threads may do without asking, archive"
        ScribbleLabels.identify(coordinatorMoreButton, "aere.coordinator.menu", label: "Project options")
        coordinatorLine.isHidden = true

        [headerStamp, coordinatorMoreButton, coordinatorLine, headerLogo, titleLabel, statusLabel, historyButton, placementButton, newChatButton, closeButton, chatStrip, workplaceButton,
         unavailableLabel, turnOnButton, transcript, empty, recentList, plan, composerCard].forEach(addSubview)
        registerForDraggedTypes(AgentPaneAttachmentStore.pasteboardTypes)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    @objc private func coordinatorMorePressed() { onCoordinatorMore?(coordinatorMoreButton) }

    // MARK: Content

    func setPermissionCard(_ card: AgentPanePermissionCard?) {
        permissionCard?.removeFromSuperview()
        permissionCard = card
        if let card { addSubview(card) }
        needsLayout = true
    }

    func setExternalRows(_ rows: [AgentPaneExternalRow]) {
        let keep = Set(rows.map { ObjectIdentifier($0) })
        externalRows.filter { !keep.contains(ObjectIdentifier($0)) }.forEach { $0.removeFromSuperview() }
        for row in rows where row.superview !== self { addSubview(row) }
        externalRows = rows
        needsLayout = true
    }

    // MARK: Menus

    /// Opens `newMenu` above `anchor` (a button in the pane), closing any other.
    func openMenu(_ newMenu: AgentPaneMenuView, from anchor: NSView) {
        closeMenu()
        popUpMenu = newMenu
        menuAnchor = anchor
        menuShield.frame = bounds
        addSubview(menuShield)
        addSubview(newMenu)
        (anchor as? AgentPanePillButton)?.isOpen = true
        placeMenu()
        if !AereTheme.reduceMotion {
            // Rises from its button.
            newMenu.alphaValue = 0
            let final = newMenu.frame
            newMenu.frame = final.offsetBy(dx: 0, dy: 6)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                newMenu.animator().alphaValue = 1
                newMenu.animator().frame = final
            }
        }
    }

    func closeMenu() {
        guard let open = popUpMenu else { return }
        (menuAnchor as? AgentPanePillButton)?.isOpen = false
        open.removeFromSuperview()
        menuShield.removeFromSuperview()
        popUpMenu = nil
        menuAnchor = nil
        onMenuClosed?()
    }

    /// Sizes and places the open menu for its rows now (also called when its rows change while open).
    func placeMenu() {
        guard let menu = popUpMenu, let anchor = menuAnchor else { return }
        var a = convert(anchor.bounds, from: anchor)
        // Menus from the composer rise above the whole card, clear of its files and tokens.
        let fromComposer = anchor.isDescendant(of: composerCard)
        let width = min(menu.preferredWidth, bounds.width - 20)
        if fromComposer {
            // (Agents redesign PR 2) In the new chat box the composer sits high: a menu that doesn't fit above it drops
            // below it instead.
            let wanted = menu.height(forWidth: width)
            let above = composerCard.frame.minY - Self.headerHeight - 10
            let below = bounds.height - composerCard.frame.maxY - 10
            if wanted > above, below > above {
                let x = min(max(8, a.minX - 4), bounds.width - width - 10)
                menu.frame = NSRect(x: x, y: composerCard.frame.maxY + 2, width: width, height: min(wanted, max(80, below)))
                menuShield.frame = bounds
                return
            }
            a.origin.y = composerCard.frame.minY + 4
            a.size.height = 0
        }
        // (2026-12-12) A header button's menu (history) drops down below the header instead of rising off the top; so
        // do the chat strip's and the picker's "Work in" menus (anything in the top half of the pane).
        if a.maxY <= Self.headerHeight || (!a.isEmpty && a.midY < bounds.height / 2 && !anchor.isDescendant(of: composerCard)) {
            let top = a.maxY + 6
            let height = min(menu.height(forWidth: width), max(80, bounds.height - top - 10))
            let x = min(max(8, a.maxX - width + 4), bounds.width - width - 10)
            menu.frame = NSRect(x: x, y: top, width: width, height: height)
            menuShield.frame = bounds
            return
        }
        let height = min(menu.height(forWidth: width), max(80, a.minY - Self.headerHeight - 6))
        let x = min(max(8, a.minX - 4), bounds.width - width - 10)
        menu.frame = NSRect(x: x, y: a.minY - 6 - height, width: width, height: height)
        menuShield.frame = bounds
    }

    // MARK: Drop

    private func acceptsDrop(_ info: NSDraggingInfo) -> Bool {
        guard mode == .chat else { return false }
        let board = info.draggingPasteboard
        return board.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            || board.canReadItem(withDataConformingToTypes: [NSPasteboard.PasteboardType.png.rawValue, NSPasteboard.PasteboardType.tiff.rawValue])
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let ok = acceptsDrop(sender)
        composerCard.isDropTarget = ok
        return ok ? .copy : []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { acceptsDrop(sender) ? .copy : [] }
    override func draggingExited(_ sender: NSDraggingInfo?) { composerCard.isDropTarget = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { composerCard.isDropTarget = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        composerCard.isDropTarget = false
        guard acceptsDrop(sender) else { return false }
        return onDropFiles?(sender.draggingPasteboard) ?? false
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        let off = AereTheme.shadowOffset
        if isInTab {
            // In the page card: no card of its own; the content is one centred column.
            let width = min(bounds.width, Self.tabColumnWidth)
            cardRect = NSRect(x: floor((bounds.width - width) / 2), y: 0, width: width, height: bounds.height)
        } else {
            cardRect = NSRect(x: 0, y: 0, width: bounds.width - off, height: bounds.height - off)
        }
        let left = cardRect.minX
        let pad: CGFloat = 14
        let inner = max(40, cardRect.width - 2 * pad)
        // Header (right to left: close, new chat, placement, history)
        let buttonSize: CGFloat = 28
        closeButton.frame = NSRect(x: cardRect.maxX - 10 - buttonSize, y: 10, width: buttonSize, height: buttonSize)
        newChatButton.frame = NSRect(x: closeButton.frame.minX - 4 - buttonSize, y: 10, width: buttonSize, height: buttonSize)
        placementButton.frame = NSRect(x: newChatButton.frame.minX - 4 - buttonSize, y: 10, width: buttonSize, height: buttonSize)
        historyButton.isHidden = !offersHistory
        historyButton.frame = NSRect(x: placementButton.frame.minX - 4 - buttonSize, y: 10, width: buttonSize, height: buttonSize)
        let leftmostButton = historyButton.isHidden ? placementButton.frame.minX : historyButton.frame.minX
        let isCoordinator = coordinatorHeader != nil
        headerLogo.isHidden = isCoordinator
        let logoWidth: CGFloat = isCoordinator ? 28 : (headerLogo.isHidden ? 0 : 26)
        headerLogo.frame = NSRect(x: left + pad, y: 12, width: 20, height: 20)
        headerStamp.frame = NSRect(x: left + pad, y: 10, width: 22, height: 22)
        let titleX = left + pad + logoWidth
        let moreWidth: CGFloat = isCoordinator ? 30 : 0
        let titleWidth = max(20, leftmostButton - 8 - titleX - moreWidth)
        // The status sits beside the title, clear of the title's underline.
        // (2026-12-14) The status keeps room for "working · 1:24" (in a narrow side pane it wrapped and showed only
        // "working ·"); the title gives way first, down to a short stub.
        let statusWanted = min(110, ceil(statusLabel.attributedStringValue.size().width) + 4)
        let titleRoom = max(min(titleWidth * 0.7, 60), titleWidth - 6 - statusWanted)
        let titleText = min(titleRoom, ceil(titleLabel.attributedStringValue.size().width) + 6)
        titleLabel.frame = NSRect(x: titleX, y: 12, width: titleText, height: 20)
        coordinatorMoreButton.frame = NSRect(x: titleX + titleText + 2, y: 10, width: 26, height: 22)
        statusLabel.frame = NSRect(x: titleX + titleText + 6 + moreWidth, y: 16, width: max(0, titleWidth - titleText - 6), height: 15)
        var y = Self.headerHeight
        if isCoordinator, mode == .chat {
            coordinatorLine.frame = NSRect(x: left + pad, y: y - 6, width: inner, height: AgentPaneCoordinatorLine.height)
            y += AgentPaneCoordinatorLine.height - 2
        }
        let bodyBottom = cardRect.maxY - 10
        // (Project Spaces, step 1) The window's chats, then where the chat on screen works.
        chatStrip.isHidden = !showsChatStrip || mode == .unavailable
        if !chatStrip.isHidden {
            chatStrip.frame = NSRect(x: left + pad - 2, y: y - 6, width: inner + 4, height: AgentPaneChatStrip.height)
            y += AgentPaneChatStrip.height - 2
        }
        workplaceButton.isHidden = mode != .chat || (workplaceLine ?? "").isEmpty || isCoordinator
        coordinatorLine.isHidden = !(isCoordinator && mode == .chat)
        if !workplaceButton.isHidden {
            workplaceButton.frame = NSRect(x: left + pad, y: y - 4, width: min(inner, workplaceButton.textWidth + 4), height: 18)
            y += 18
        }
        // Other agents' sessions
        for row in externalRows {
            let h = row.height(forWidth: inner)
            row.frame = NSRect(x: left + pad, y: y, width: inner, height: h)
            y += h + 6
        }
        // (Agents redesign PR 2) The new chat box: the heading, the composer under it, Recent under that.
        let isBox = mode == .newChat || (mode == .chat && showsEmpty)
        var bottom = bodyBottom
        let showsComposer = mode == .chat
        composerCard.isHidden = !showsComposer
        let side: CGFloat = 10
        let composerWidth = cardRect.width - 2 * side
        if showsComposer, !isBox {
            let h = composerCard.height(forWidth: composerWidth)
            composerCard.frame = NSRect(x: left + side, y: bottom - h, width: composerWidth, height: h)
            bottom -= h + 8
        }
        // Permission card above the composer
        if let card = permissionCard {
            let h = card.height(forWidth: inner)
            card.frame = NSRect(x: left + pad, y: bottom - h, width: inner, height: h)
            bottom -= h + 8
        }
        // Plan
        let planHeight = plan.height(forWidth: inner)
        plan.isHidden = mode != .chat || isBox || planHeight == 0
        if !plan.isHidden {
            let h = min(planHeight, max(0, (bottom - y) / 2))
            plan.frame = NSRect(x: left + pad, y: bottom - h, width: inner, height: h)
            bottom -= h + 8
        }
        // Middle: the transcript, the new chat box, or the off note.
        transcript.isHidden = mode != .chat || isBox
        empty.isHidden = !isBox
        recentList.isHidden = !isBox || recentList.rows.isEmpty
        unavailableLabel.isHidden = mode != .unavailable
        turnOnButton.isHidden = unavailableLabel.isHidden || !offersTurnOn
        if !transcript.isHidden { transcript.frame = NSRect(x: left, y: y, width: cardRect.width, height: max(0, bottom - y)) }
        if !unavailableLabel.isHidden {
            unavailableLabel.frame = NSRect(x: left + pad, y: y + 12, width: inner, height: AgentPaneRowView.textHeight(unavailableLabel, width: inner))
            if !turnOnButton.isHidden {
                let size = turnOnButton.intrinsicContentSize
                turnOnButton.frame = NSRect(x: left + pad, y: unavailableLabel.frame.maxY + 12, width: min(inner, size.width), height: size.height)
            }
        }
        if isBox {
            let room = max(0, bottom - y)
            let eh = empty.preferredHeight(width: inner)
            let ch = showsComposer ? composerCard.height(forWidth: composerWidth) : 0
            // Recent shows the rows that fit under the box.
            let fixed = eh + (ch > 0 ? 16 + ch : 0)
            var rows = min(recentList.rows.count, 5)
            while rows > 0, fixed + 22 + recentList.height(forRows: rows) > room - 16 { rows -= 1 }
            recentList.maxRows = rows
            if rows == 0 { recentList.isHidden = true }
            let rh = recentList.isHidden ? 0 : 22 + recentList.height(forRows: rows)
            var top = y + max(16, (room - fixed - rh) * 0.38)
            empty.frame = NSRect(x: left + pad, y: top, width: inner, height: eh)
            top += eh
            if showsComposer {
                top += 16
                composerCard.frame = NSRect(x: left + side, y: top, width: composerWidth, height: ch)
                top += ch
            }
            if !recentList.isHidden {
                top += 22
                recentList.frame = NSRect(x: left + pad - 2, y: top, width: inner + 4, height: recentList.height(forRows: rows))
            }
        }
        if popUpMenu != nil {
            if composerCard.isHidden { closeMenu() } else { placeMenu() }
        }
        needsDisplay = true
    }

    /// Composer text or attachments changed (its height may change).
    func composerDidChange() { needsLayout = true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: "aere.agentPane")
        if isInTab {
            // As a tab it fills the page card: opaque paper, so nothing of the card's empty page shows through.
            ctx.setFillColor(AereTheme.Swatch.paper.cgColor(dark: dark))
            ctx.fill(bounds)
        } else {
            ScribbleCardPainter.drawCard(ctx, rect: cardRect, seed: seed, dark: dark, anchored: true)
        }
        // Title underline (the pane's one red line while nothing needs the person).
        let width = min(titleLabel.frame.width, titleLabel.attributedStringValue.size().width + 6)
        ScribbleCardPainter.drawUnderline(ctx, under: titleLabel.frame, textWidth: width, seed: seed, dark: dark)
    }
}

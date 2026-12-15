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
final class AgentPaneExternalRow: FlippedView {
    let sessionID: AgentSessionID
    let line = ScribbleNSButton(frame: .zero)
    let watchButton = ScribbleNSButton(frame: .zero)
    let takeOverButton = ScribbleNSButton(frame: .zero)
    let stopButton = ScribbleNSButton(frame: .zero)
    private let steps = AgentPaneRowView.label("", font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular),
                                               swatch: .inkSecondary, selectable: false)
    private(set) var isExpanded = false
    var onToggle: (() -> Void)?

    init(sessionID: AgentSessionID, index: Int) {
        self.sessionID = sessionID
        super.init(frame: .zero)
        for (button, id, title) in [(line, "aere.agentPane.external.\(index)", ""),
                                    (watchButton, "aere.agentPane.external.watch.\(index)", "Watch"),
                                    (takeOverButton, "aere.agentPane.external.takeOver.\(index)", "Take over"),
                                    (stopButton, "aere.agentPane.external.stop.\(index)", "Stop")] {
            button.title = title
            button.style = .secondary
            button.seed = AereTheme.seed(for: id)
            button.refusesFirstResponder = true
            ScribbleLabels.identify(button, id, label: title.isEmpty ? "Agent session" : title)
            addSubview(button)
        }
        line.isBordered = false
        line.target = self
        line.action = #selector(toggled)
        steps.isHidden = true
        addSubview(steps)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(summary: String, history: [String]) {
        let title = (isExpanded ? "⌄ " : "› ") + summary
        if line.title != title { line.title = title }
        line.setAccessibilityValue(isExpanded ? "expanded" : "collapsed")
        steps.stringValue = history.suffix(8).joined(separator: "\n")
        steps.isHidden = !isExpanded || history.isEmpty
    }

    @objc private func toggled() {
        isExpanded.toggle()
        onToggle?()
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        var h: CGFloat = 26 + 28
        if !steps.isHidden { h += AgentPaneRowView.textHeight(steps, width: width - 16) + 4 }
        return h
    }

    override func layout() {
        super.layout()
        line.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 24)
        var y: CGFloat = 26
        if !steps.isHidden {
            let h = AgentPaneRowView.textHeight(steps, width: bounds.width - 16)
            steps.frame = NSRect(x: 12, y: y, width: bounds.width - 16, height: h)
            y += h + 4
        }
        var x: CGFloat = 12
        for button in [watchButton, takeOverButton, stopButton] where !button.isHidden {
            let size = button.intrinsicContentSize
            button.frame = NSRect(x: x, y: y, width: size.width, height: min(26, size.height))
            x += size.width + 6
        }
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

/// (Agent experience PR A) A project's page before its first message (design.md "Page states"): the project's stamp
/// (56 pt), its name (28 pt, underlined in red), "Coordinator · <agent>", then (under the composer) where threads work
/// and "Change in Context".
final class ProjectEmptyHeroView: FlippedDrawnView {
    let stamp = ProjectIconView(frame: .zero)
    let nameLabel = AgentPaneRowView.label("", font: AereTheme.nsTitleFont(size: 28, weight: .bold), selectable: false)
    let agentLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 12), swatch: .inkSecondary, selectable: false)
    static let stampSize: CGFloat = 56

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.project.empty", label: "New project")
        nameLabel.alignment = .center
        nameLabel.lineBreakMode = .byTruncatingMiddle
        agentLabel.alignment = .center
        agentLabel.lineBreakMode = .byTruncatingTail
        ScribbleLabels.identify(nameLabel, "aere.project.empty.name", label: "Project")
        ScribbleLabels.identify(agentLabel, "aere.project.empty.coordinator", label: "Coordinator")
        stamp.setAccessibilityElement(false)
        [stamp, nameLabel, agentLabel].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(name: String, icon: ProjectIcon, agent: String) {
        stamp.icon = icon
        nameLabel.stringValue = name
        nameLabel.setAccessibilityValue(name)
        agentLabel.stringValue = agent.isEmpty ? "Coordinator" : "Coordinator · \(agent)"
        agentLabel.setAccessibilityValue(agentLabel.stringValue)
        needsLayout = true
        needsDisplay = true
    }

    var preferredHeight: CGFloat { Self.stampSize + 16 + 38 + 10 + 18 }

    override func layout() {
        super.layout()
        stamp.frame = NSRect(x: (bounds.width - Self.stampSize) / 2, y: 0, width: Self.stampSize, height: Self.stampSize)
        let nameWidth = min(bounds.width, ceil(nameLabel.attributedStringValue.size().width) + 8)
        nameLabel.frame = NSRect(x: (bounds.width - nameWidth) / 2, y: stamp.frame.maxY + 14, width: nameWidth, height: 36)
        agentLabel.frame = NSRect(x: 0, y: nameLabel.frame.maxY + 12, width: bounds.width, height: 17)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ScribbleCardPainter.drawUnderline(ctx, under: nameLabel.frame, textWidth: nameLabel.frame.width - 8,
                                          seed: AereTheme.seed(for: nameLabel.stringValue), dark: AereTheme.Swatch.isDark(effectiveAppearance))
    }
}

final class AgentPaneView: ScribbleDrawnView {
    /// (Agent experience PR A) The chat is on a project's page: the page's own header (`ProjectPageHeaderView`, in the
    /// desk) replaces the pane's, the column is at most 720 pt wide, and the coordinator's first box is the project's
    /// empty state. Nil: an ordinary chat.
    struct ProjectPage: Equatable {
        var name: String
        var icon: ProjectIcon
        /// The coordinator's agent ("Antigravity").
        var agent: String
        var isCoordinator: Bool
        /// Where threads work, under the empty state's composer ("aere-docs · own copy per thread").
        var folderLine: String
        var isArchived = false
    }

    var projectPage: ProjectPage? {
        didSet {
            guard projectPage != oldValue else { return }
            if let page = projectPage {
                projectHero.show(name: page.name, icon: page.icon, agent: page.agent)
                folderLineLabel.stringValue = page.folderLine
                folderLineLabel.setAccessibilityValue(page.folderLine)
            }
            composerCard.isArchivedOff = projectPage?.isArchived ?? false
            closeMenu()
            needsLayout = true
            needsDisplay = true
        }
    }
    /// The project's empty state, and the line under its composer.
    let projectHero = ProjectEmptyHeroView(frame: .zero)
    let folderLineLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 11.5), swatch: .inkSecondary, selectable: false)
    let changeInContextButton = AgentPaneLinkButton(frame: .zero)
    var onChangeInContext: (() -> Void)?
    /// The page's chat column: at most this wide, centred.
    static let projectColumnWidth: CGFloat = 720
    static let projectMinColumnWidth: CGFloat = 420
    /// The empty state's composer.
    static let projectHeroComposerWidth: CGFloat = 640

    // Header
    /// (2026-12-12) The chat's agent logo before its name.
    let headerLogo = AgentBrandLogoView(logo: nil, size: 20)
    let titleLabel = AgentPaneRowView.label("Agent", font: AereTheme.nsTitleFont(size: 15, weight: .bold), selectable: false)
    let statusLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 11), swatch: .inkSecondary, selectable: false)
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
        projectHero.isHidden = true
        folderLineLabel.lineBreakMode = .byTruncatingMiddle
        folderLineLabel.alignment = .right
        folderLineLabel.isHidden = true
        ScribbleLabels.identify(folderLineLabel, "aere.project.empty.folders", label: "Where threads work")
        changeInContextButton.title = "Change in Context"
        changeInContextButton.target = self
        changeInContextButton.action = #selector(changeInContextPressed)
        changeInContextButton.isHidden = true
        ScribbleLabels.identify(changeInContextButton, "aere.project.empty.changeInContext", label: "Change in Context")

        [projectHero, folderLineLabel, changeInContextButton, headerLogo, titleLabel, statusLabel, historyButton, placementButton, newChatButton, closeButton, chatStrip, workplaceButton,
         unavailableLabel, turnOnButton, transcript, empty, recentList, plan, composerCard].forEach(addSubview)
        registerForDraggedTypes(AgentPaneAttachmentStore.pasteboardTypes)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    @objc private func changeInContextPressed() { onChangeInContext?() }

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
        let page = projectPage
        if page != nil, isInTab {
            // (Agent experience PR A) A project's page: a centred column, at most 720 pt (at least 420 pt when there is
            // room), under the page's own header.
            let width = min(bounds.width, max(min(bounds.width - 48, Self.projectColumnWidth), Self.projectMinColumnWidth))
            cardRect = NSRect(x: floor((bounds.width - width) / 2), y: 0, width: width, height: bounds.height)
        } else if isInTab {
            // In the page card: no card of its own; the content is one centred column.
            let width = min(bounds.width, Self.tabColumnWidth)
            cardRect = NSRect(x: floor((bounds.width - width) / 2), y: 0, width: width, height: bounds.height)
        } else {
            cardRect = NSRect(x: 0, y: 0, width: bounds.width - off, height: bounds.height - off)
        }
        let onPage = page != nil && isInTab
        let left = cardRect.minX
        let pad: CGFloat = 14
        let inner = max(40, cardRect.width - 2 * pad)
        // Header (right to left: close, new chat, placement, history). On a project's page the page's header replaces it.
        let buttonSize: CGFloat = 28
        for view in [closeButton, newChatButton, placementButton, headerLogo, titleLabel, statusLabel] as [NSView] { view.isHidden = onPage }
        closeButton.frame = NSRect(x: cardRect.maxX - 10 - buttonSize, y: 10, width: buttonSize, height: buttonSize)
        newChatButton.frame = NSRect(x: closeButton.frame.minX - 4 - buttonSize, y: 10, width: buttonSize, height: buttonSize)
        placementButton.frame = NSRect(x: newChatButton.frame.minX - 4 - buttonSize, y: 10, width: buttonSize, height: buttonSize)
        historyButton.isHidden = !offersHistory || onPage
        historyButton.frame = NSRect(x: placementButton.frame.minX - 4 - buttonSize, y: 10, width: buttonSize, height: buttonSize)
        let leftmostButton = historyButton.isHidden ? placementButton.frame.minX : historyButton.frame.minX
        let logoWidth: CGFloat = headerLogo.isHidden ? 0 : 26
        headerLogo.frame = NSRect(x: left + pad, y: 12, width: 20, height: 20)
        let titleX = left + pad + logoWidth
        let titleWidth = max(20, leftmostButton - 8 - titleX)
        // The status sits beside the title, clear of the title's underline.
        let titleText = min(titleWidth * 0.7, ceil(titleLabel.attributedStringValue.size().width) + 6)
        titleLabel.frame = NSRect(x: titleX, y: 12, width: titleText, height: 20)
        statusLabel.frame = NSRect(x: titleX + titleText + 6, y: 16, width: max(0, titleWidth - titleText - 6), height: 15)
        var y = onPage ? 12 : Self.headerHeight
        let bodyBottom = cardRect.maxY - (onPage ? 16 : 10)
        // (Project Spaces, step 1) The window's chats, then where the chat on screen works.
        chatStrip.isHidden = !showsChatStrip || mode == .unavailable || onPage
        if !chatStrip.isHidden {
            chatStrip.frame = NSRect(x: left + pad - 2, y: y - 6, width: inner + 4, height: AgentPaneChatStrip.height)
            y += AgentPaneChatStrip.height - 2
        }
        workplaceButton.isHidden = mode != .chat || (workplaceLine ?? "").isEmpty || onPage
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
        // (Agents redesign PR 2) The new chat box: the heading, the composer under it, Recent under that. (PR A) On a
        // project's page the coordinator's box is the project's empty state.
        let isBox = mode == .newChat || (mode == .chat && showsEmpty)
        let isHero = onPage && isBox && page?.isCoordinator == true && mode == .chat
        var bottom = bodyBottom
        let showsComposer = mode == .chat
        composerCard.isHidden = !showsComposer
        let side: CGFloat = 10
        let composerWidth = isHero ? min(cardRect.width - 2 * side, Self.projectHeroComposerWidth) : cardRect.width - 2 * side
        let composerX = isHero ? floor(cardRect.midX - composerWidth / 2) : left + side
        if showsComposer, !isBox {
            let h = composerCard.height(forWidth: composerWidth)
            composerCard.frame = NSRect(x: composerX, y: bottom - h, width: composerWidth, height: h)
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
        empty.isHidden = !isBox || isHero
        projectHero.isHidden = !isHero
        folderLineLabel.isHidden = !isHero || (page?.folderLine ?? "").isEmpty
        changeInContextButton.isHidden = !isHero
        recentList.isHidden = !isBox || recentList.rows.isEmpty || onPage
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
        if isHero {
            // Centred: the stamp, the name, the coordinator line; the composer; where threads work.
            let room = max(0, bottom - y)
            let hh = projectHero.preferredHeight
            let ch = composerCard.height(forWidth: composerWidth)
            let fixed = hh + 24 + ch + 14 + 18
            var top = y + max(16, (room - fixed) * 0.45)
            projectHero.frame = NSRect(x: left + pad, y: top, width: inner, height: hh)
            top += hh + 24
            composerCard.frame = NSRect(x: composerX, y: top, width: composerWidth, height: ch)
            top += ch + 14
            let linkWidth = changeInContextButton.textWidth + 4
            let lineWidth = folderLineLabel.isHidden ? 0 : min(composerWidth - linkWidth - 24, ceil(folderLineLabel.attributedStringValue.size().width) + 4)
            let total = lineWidth + (lineWidth > 0 ? 17 : 0) + linkWidth
            let x0 = floor(cardRect.midX - total / 2)
            folderLineLabel.frame = NSRect(x: x0, y: top, width: lineWidth, height: 16)
            changeInContextButton.frame = NSRect(x: x0 + total - linkWidth, y: top - 1, width: linkWidth, height: 18)
        } else if isBox {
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
                composerCard.frame = NSRect(x: composerX, y: top, width: composerWidth, height: ch)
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
        if projectPage != nil, isInTab {
            // The bar between where threads work and "Change in Context".
            if !folderLineLabel.isHidden {
                let x = folderLineLabel.frame.maxX + 8.5
                ctx.move(to: CGPoint(x: x, y: folderLineLabel.frame.minY + 1))
                ctx.addLine(to: CGPoint(x: x, y: folderLineLabel.frame.maxY - 1))
                ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
                ctx.setLineWidth(1)
                ctx.strokePath()
            }
            return
        }
        // Title underline (the pane's one red line while nothing needs the person).
        let width = min(titleLabel.frame.width, titleLabel.attributedStringValue.size().width + 6)
        ScribbleCardPainter.drawUnderline(ctx, under: titleLabel.frame, textWidth: width, seed: seed, dark: dark)
    }
}

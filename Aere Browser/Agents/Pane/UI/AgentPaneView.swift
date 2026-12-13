//
//  AgentPaneView.swift
//  Aere Browser
//
//  (M18 Phase 5, pane-ui) The Agent pane's views (`aere.agentPane`): a card beside the page card, drawn in Scribble.
//  Top to bottom: the header (agent name and state, chat history `aere.agentPane.history`, open as a tab / back to the
//  side `aere.agentPane.placement`, New Chat `aere.agentPane.newChat`, close `aere.agentPane.close`), other agents'
//  sessions (MCP / command line) as condensed rows, then either the agent
//  chooser (`aere.agentPane.agent.<kind>`, unavailable rows say why), or the chat: the transcript (or, before the first
//  message, the empty state `aere.agentPane.empty` with suggestions), the plan, the permission card and the composer
//  card (`AgentPaneComposerView`: files, context tokens, message, + menu, model and options pills, Send / Stop). The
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

/// The empty chat: the Aere mark, "What should Codex do?" and a few things to try with the open page.
final class AgentPaneEmptyView: FlippedView {
    let mark = AereBrowserMarkView()
    let title = AgentPaneRowView.label("", font: AereTheme.nsTitleFont(size: 17, weight: .bold), selectable: false)
    let subtitle = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 12), swatch: .inkSecondary, selectable: false)
    private(set) var suggestions: [ScribbleNSButton] = []
    var onSuggestion: ((String) -> Void)?
    static let prompts = ["Summarize this page", "What are the key points here?", "Explain this page simply"]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.agentPane.empty", label: "New chat")
        title.alignment = .center
        subtitle.alignment = .center
        [mark, title, subtitle].forEach(addSubview)
        suggestions = Self.prompts.enumerated().map { index, prompt in
            let button = ScribbleNSButton(frame: .zero)
            button.title = prompt
            button.style = .secondary
            button.seed = AereTheme.seed(for: "aere.agentPane.suggestion.\(index)")
            button.refusesFirstResponder = true
            button.target = self
            button.action = #selector(suggestionPressed(_:))
            ScribbleLabels.identify(button, "aere.agentPane.suggestion.\(index)", label: prompt)
            addSubview(button)
            return button
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(agentName: String, canSend: Bool) {
        title.stringValue = "What should \(agentName) do?"
        subtitle.stringValue = "It can look at your tabs and this page itself. Add files with +, or drop them here."
        suggestions.forEach { $0.isEnabled = canSend }
        needsLayout = true
    }

    @objc private func suggestionPressed(_ sender: ScribbleNSButton) { onSuggestion?(sender.title) }

    override func layout() {
        super.layout()
        let width = bounds.width
        let inner = max(40, width - 32)
        let titleHeight = AgentPaneRowView.textHeight(title, width: inner)
        let subtitleHeight = AgentPaneRowView.textHeight(subtitle, width: inner)
        let buttons = suggestions.map { min(inner, $0.intrinsicContentSize.width) }
        let total = 56 + 14 + titleHeight + 6 + subtitleHeight + 16 + CGFloat(buttons.count) * 38
        var y = max(10, (bounds.height - total) / 2)
        mark.frame = NSRect(x: (width - 80) / 2, y: y, width: 80, height: 56)
        y += 56 + 14
        title.frame = NSRect(x: 16, y: y, width: inner, height: titleHeight)
        y += titleHeight + 6
        subtitle.frame = NSRect(x: 16, y: y, width: inner, height: subtitleHeight)
        y += subtitleHeight + 16
        for (button, w) in zip(suggestions, buttons) {
            button.frame = NSRect(x: (width - w) / 2, y: y, width: w, height: 33)
            y += 38
        }
    }
}

final class AgentPaneView: ScribbleDrawnView {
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
    let chooser = FlippedView()
    /// (2026-12-13) Scrolls the chooser when its card and rows don't fit (a short window).
    let chooserScroll = NSScrollView()
    let chooserTitle = AgentPaneRowView.label("Pick an agent", font: AereTheme.nsTitleFont(size: 16, weight: .bold), selectable: false)
    let chooserNote = AgentPaneRowView.label("Its pages show up as tabs in your sidebar. It asks before anything risky.",
                                             font: AereTheme.nsBodyFont(size: 11.5), swatch: .inkSecondary, selectable: false)
    private(set) var chooserButtons: [(choice: AgentPaneAgentChoice, button: ScribbleNSButton, reason: NSTextField?)] = []
    /// (2026-12-13, design B) The big card for the agent used last ("Keep going" / "New chat"); hidden when there is none.
    let chooserHero = AgentPaneChooserHero(frame: .zero)
    /// "OR SWITCH AGENT", above the rows when the big card shows.
    let chooserSwitchCaption = AgentPaneRowView.label("OR SWITCH AGENT", font: AereTheme.nsBodyFont(size: 10.5, weight: .heavy),
                                                      swatch: .inkSecondary, selectable: false)
    /// Under the rows when an agent can be installed: Aere sets it up.
    let chooserFootnote = AgentPaneRowView.label("Aere sets up missing agents for you. One time, no password needed.",
                                                 font: AereTheme.nsBodyFont(size: 11), swatch: .inkSecondary, selectable: false)
    /// Every agent but the one on the big card, one row each.
    private(set) var chooserRows: [AgentPaneChooserRow] = []
    /// (2026-12-13, agent lists) Agents Aere knows but can't run chats for (Cursor), each in its roster place.
    private(set) var chooserNoChatRows: [AgentPaneChooserNoChatRow] = []
    /// Every card under the big one, top to bottom (the chat rows and the no-chat rows in the roster's order).
    private(set) var chooserCards: [AgentPaneChooserCard] = []
    /// "Keep going" (the big card's resume button).
    var resumeLastButton: ScribbleNSButton { chooserHero.resumeButton }
    /// (Project Spaces, step 1) "Work in": the folder the next chat works in, at the top of the picker.
    let workplacePicker = AgentPaneWorkplacePicker(frame: .zero)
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
    let empty = AgentPaneEmptyView(frame: .zero)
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

    enum Mode { case chooser, chat, unavailable }
    var mode: Mode = .chooser { didSet { if mode != oldValue { closeMenu(); needsLayout = true } } }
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
        ScribbleLabels.identify(chooser, "aere.agentPane.chooser", label: "Choose an agent")
        [workplacePicker, chooserTitle, chooserNote, chooserHero, chooserSwitchCaption, chooserFootnote].forEach(chooser.addSubview)
        workplaceButton.toolTip = "Show in Finder"
        ScribbleLabels.identify(workplaceButton, "aere.agentPane.workplace", label: "Where this chat works")
        chooserScroll.drawsBackground = false
        chooserScroll.hasVerticalScroller = true
        chooserScroll.autohidesScrollers = true
        chooserScroll.scrollerStyle = .overlay
        chooserScroll.borderType = .noBorder
        chooserScroll.documentView = chooser
        chooserHero.isHidden = true
        chooserSwitchCaption.isHidden = true
        chooserFootnote.isHidden = true
        menuShield.onClick = { [weak self] in self?.closeMenu() }

        [headerLogo, titleLabel, statusLabel, historyButton, placementButton, newChatButton, closeButton, chatStrip, workplaceButton,
         unavailableLabel, turnOnButton, chooserScroll, transcript, empty, plan, composerCard].forEach(addSubview)
        registerForDraggedTypes(AgentPaneAttachmentStore.pasteboardTypes)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    // MARK: Content

    /// Shows the chooser: a big card for `last` (when its agent is ready), then a row for every other agent.
    /// `signedOut`: agents that last failed to start because they weren't signed in.
    /// `listings`: the roster with its states (`AereAgentRoster`); rows follow its order and say its words, and agents
    /// it lists that the pane can't chat with get a row saying so. Nil: only `choices`, in their own order.
    func setChoices(_ choices: [AgentPaneAgentChoice], listings: [AereAgentListing]? = nil, last: AgentPaneChooserLast? = nil,
                    signedOut: Set<AgentPaneAgentKind> = [], target: AnyObject, action: Selector, resumeAction: Selector? = nil) {
        chooserCards.forEach { $0.removeFromSuperview() }
        chooserRows = []
        chooserNoChatRows = []
        chooserCards = []
        // The roster's order: chat choices by their agent's place, then any choice the roster doesn't know.
        let order = AereAgent.allCases
        let choices = choices.sorted { a, b in
            (order.firstIndex(of: AereAgent(kind: a.kind)) ?? .max) < (order.firstIndex(of: AereAgent(kind: b.kind)) ?? .max)
        }
        func state(_ agent: AereAgent) -> AereAgentState? { listings?.first { $0.agent == agent }?.state }
        var entries: [(choice: AgentPaneAgentChoice, button: ScribbleNSButton, reason: NSTextField?)] = []
        let heroChoice = last.flatMap { last in choices.first { $0.kind == last.kind && $0.isAvailable } }
        if let last, let heroChoice {
            chooserHero.show(last, choice: heroChoice, signedOut: signedOut.contains(last.kind), canResume: resumeAction != nil)
            chooserHero.newChatButton.target = target
            chooserHero.newChatButton.action = action
            chooserHero.resumeButton.target = target
            chooserHero.resumeButton.action = resumeAction
            let reason: NSTextField? = signedOut.contains(last.kind) ? chooserHero.detailLabel : nil
            entries.append((heroChoice, chooserHero.newChatButton, reason))
        } else {
            chooserHero.hide()
        }
        var noChat = (listings ?? []).filter { $0.agent.paneKind == nil }
        func addNoChatRows(before agent: AereAgent?) {
            let limit = agent.flatMap { order.firstIndex(of: $0) } ?? order.count
            while let next = noChat.first, (order.firstIndex(of: next.agent) ?? 0) < limit {
                noChat.removeFirst()
                let row = AgentPaneChooserNoChatRow(agent: next.agent, state: next.state)
                row.refusesFirstResponder = true
                ScribbleLabels.identify(row, "aere.agentPane.agent.\(next.agent.rawValue)", label: next.agent.displayName)
                row.setAccessibilityValue("noChat")
                ScribbleLabels.identify(row.statusLabel, "aere.agentPane.agentReason.\(next.agent.rawValue)", label: row.statusLabel.stringValue)
                chooser.addSubview(row)
                chooserNoChatRows.append(row)
                chooserCards.append(row)
            }
        }
        for choice in choices where choice.kind != heroChoice?.kind {
            addNoChatRows(before: AereAgent(kind: choice.kind))
            let row = AgentPaneChooserRow(choice: choice, signedOut: signedOut.contains(choice.kind), state: state(AereAgent(kind: choice.kind)))
            row.refusesFirstResponder = true
            row.target = target
            row.action = action
            ScribbleLabels.identify(row, "aere.agentPane.agent.\(choice.kind.rawValue)", label: choice.displayName)
            row.setAccessibilityValue(choice.isAvailable ? "available" : (choice.needsSetup ? "needsSetup" : "unavailable"))
            if row.showsReason {
                ScribbleLabels.identify(row.statusLabel, "aere.agentPane.agentReason.\(choice.kind.rawValue)", label: row.statusLabel.stringValue)
            }
            chooser.addSubview(row)
            chooserRows.append(row)
            chooserCards.append(row)
            entries.append((choice, row, row.showsReason ? row.statusLabel : nil))
        }
        addNoChatRows(before: nil)
        chooserButtons = entries
        let showsHero = !chooserHero.isHidden
        chooserTitle.isHidden = showsHero
        chooserNote.isHidden = showsHero
        chooserSwitchCaption.isHidden = !showsHero || chooserCards.isEmpty
        chooserFootnote.isHidden = !choices.contains { $0.setupInstallsAgent && !$0.isAvailable }
        needsLayout = true
    }

    /// (Agent setup) Replaces the status line of `kind`'s row ("Setting up…", or why the setup failed) and enables or
    /// disables its button.
    func setChoiceNote(_ kind: AgentPaneAgentKind, _ text: String, buttonEnabled: Bool) {
        guard let entry = chooserButtons.first(where: { $0.choice.kind == kind }) else { return }
        if let row = entry.button as? AgentPaneChooserRow {
            row.setNote(text, enabled: buttonEnabled)
            ScribbleLabels.identify(row.statusLabel, "aere.agentPane.agentReason.\(kind.rawValue)", label: text)
            if entry.reason == nil, let index = chooserButtons.firstIndex(where: { $0.choice.kind == kind }) {
                chooserButtons[index].reason = row.statusLabel
            }
        } else {
            entry.button.isEnabled = buttonEnabled
            chooserHero.detailLabel.stringValue = text
            chooserHero.detailLabel.setAccessibilityLabel(text)
            ScribbleLabels.identify(chooserHero.detailLabel, "aere.agentPane.agentReason.\(kind.rawValue)", label: text)
            if entry.reason == nil, let index = chooserButtons.firstIndex(where: { $0.choice.kind == kind }) {
                chooserButtons[index].reason = chooserHero.detailLabel
            }
            chooserHero.needsLayout = true
        }
        needsLayout = true
    }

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
        if anchor.isDescendant(of: composerCard) { a.origin.y = composerCard.frame.minY + 4; a.size.height = 0 }
        let width = min(menu.preferredWidth, bounds.width - 20)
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
        let logoWidth: CGFloat = headerLogo.isHidden ? 0 : 26
        headerLogo.frame = NSRect(x: left + pad, y: 12, width: 20, height: 20)
        let titleX = left + pad + logoWidth
        let titleWidth = max(20, leftmostButton - 8 - titleX)
        // The status sits beside the title, clear of the title's underline.
        let titleText = min(titleWidth * 0.7, ceil(titleLabel.attributedStringValue.size().width) + 6)
        titleLabel.frame = NSRect(x: titleX, y: 12, width: titleText, height: 20)
        statusLabel.frame = NSRect(x: titleX + titleText + 6, y: 16, width: max(0, titleWidth - titleText - 6), height: 15)
        var y = Self.headerHeight
        let bodyBottom = cardRect.maxY - 10
        // (Project Spaces, step 1) The window's chats, then where the chat on screen works.
        chatStrip.isHidden = !showsChatStrip || mode == .unavailable
        if !chatStrip.isHidden {
            chatStrip.frame = NSRect(x: left + pad - 2, y: y - 6, width: inner + 4, height: AgentPaneChatStrip.height)
            y += AgentPaneChatStrip.height - 2
        }
        workplaceButton.isHidden = mode != .chat || (workplaceLine ?? "").isEmpty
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
        // Composer card (bottom up)
        let showsComposer = mode == .chat
        var bottom = bodyBottom
        composerCard.isHidden = !showsComposer
        if showsComposer {
            let side: CGFloat = 10
            let width = cardRect.width - 2 * side
            let h = composerCard.height(forWidth: width)
            composerCard.frame = NSRect(x: left + side, y: bottom - h, width: width, height: h)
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
        plan.isHidden = mode != .chat || planHeight == 0
        if !plan.isHidden {
            let h = min(planHeight, max(0, (bottom - y) / 2))
            plan.frame = NSRect(x: left + pad, y: bottom - h, width: inner, height: h)
            bottom -= h + 8
        }
        // Middle: transcript (or the empty chat), chooser or the off note.
        transcript.isHidden = mode != .chat || showsEmpty
        empty.isHidden = mode != .chat || !showsEmpty
        chooser.isHidden = mode != .chooser
        chooserScroll.isHidden = chooser.isHidden
        unavailableLabel.isHidden = mode != .unavailable
        turnOnButton.isHidden = unavailableLabel.isHidden || !offersTurnOn
        let middle = NSRect(x: left + pad - 6, y: y, width: inner + 12, height: max(0, bottom - y))
        if !transcript.isHidden { transcript.frame = NSRect(x: left, y: y, width: cardRect.width, height: max(0, bottom - y)) }
        if !empty.isHidden { empty.frame = NSRect(x: left + pad, y: y, width: inner, height: max(0, bottom - y)) }
        if !unavailableLabel.isHidden {
            unavailableLabel.frame = NSRect(x: left + pad, y: y + 12, width: inner, height: AgentPaneRowView.textHeight(unavailableLabel, width: inner))
            if !turnOnButton.isHidden {
                let size = turnOnButton.intrinsicContentSize
                turnOnButton.frame = NSRect(x: left + pad, y: unavailableLabel.frame.maxY + 12, width: min(inner, size.width), height: size.height)
            }
        }
        if !chooser.isHidden {
            chooserScroll.frame = middle
            var cy: CGFloat = 14
            let textWidth = middle.width - 12
            let ph = workplacePicker.height(for: textWidth)
            workplacePicker.frame = NSRect(x: 6, y: cy, width: textWidth, height: ph)
            cy += ph + 16
            let th = AgentPaneRowView.textHeight(chooserTitle, width: textWidth)
            chooserTitle.frame = NSRect(x: 6, y: cy, width: textWidth, height: th)
            cy += th + 2
            let nh = AgentPaneRowView.textHeight(chooserNote, width: textWidth)
            chooserNote.frame = NSRect(x: 6, y: cy, width: textWidth, height: nh)
            if !chooserTitle.isHidden { cy += nh + 14 } else { cy -= th + 2 }
            if !chooserHero.isHidden {
                let hh = chooserHero.height(for: textWidth)
                chooserHero.frame = NSRect(x: 6, y: cy, width: textWidth, height: hh)
                cy += hh + 18
            }
            if !chooserSwitchCaption.isHidden {
                chooserSwitchCaption.frame = NSRect(x: 6, y: cy, width: textWidth, height: 14)
                cy += 14 + 10
            }
            for row in chooserCards {
                let rh = row.height(for: textWidth)
                row.frame = NSRect(x: 6, y: cy, width: textWidth, height: rh)
                cy += rh + 10
            }
            if !chooserFootnote.isHidden {
                let fh = AgentPaneRowView.textHeight(chooserFootnote, width: textWidth)
                chooserFootnote.frame = NSRect(x: 6, y: cy + 6, width: textWidth, height: fh)
                cy += 6 + fh
            }
            chooser.frame = NSRect(x: 0, y: 0, width: middle.width, height: max(middle.height, cy + 12))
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

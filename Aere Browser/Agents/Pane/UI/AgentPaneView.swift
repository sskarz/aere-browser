//
//  AgentPaneView.swift
//  Aere Browser
//
//  (M18 Phase 5, pane-ui) The Agent pane's views (`aere.agentPane`): a card beside the page card, drawn in Scribble.
//  Top to bottom: the header (the agent's logo and the chat's name, chat history `aere.agentPane.history`, open as a tab /
//  back to the side `aere.agentPane.placement`, New Chat `aere.agentPane.newChat`, close `aere.agentPane.close`; under the
//  name, the chat's folder `aere.agentPane.workplace` and its state `aere.agentPane.status`), other agents'
//  sessions (MCP / command line) as condensed rows, then the chat: the transcript, the plan, the permission card and
//  the composer card (`AgentPaneComposerView`: files, context tokens, message, + menu, the agent / model / permissions / thinking
//  chips, Send / Stop). (Agents redesign PR 2) There is no agent chooser: before the first message the chat is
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
/// (Managing things) A right-click has the same, Return watches, ⌫ stops it.
final class AgentPaneExternalRow: KeyedItemView {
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
    /// The room for the focus line; what is in the row starts at 0, 0 inside it.
    private static let outset = NSSize(width: 6, height: 3)

    /// Puts the row round `rect` of the pane.
    func place(_ rect: NSRect) {
        frame = rect.insetBy(dx: -Self.outset.width, dy: -Self.outset.height)
        setBoundsOrigin(NSPoint(x: -Self.outset.width, y: -Self.outset.height))
    }

    init(sessionID: AgentSessionID, index: Int) {
        self.sessionID = sessionID
        super.init(itemID: sessionID.rawValue)
        ScribbleLabels.identify(self, "aere.agentPane.external.row.\(index)", label: "Agent at work")
        itemMenu = { [weak self] in self?.rowMenu ?? ItemMenu() }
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
        onOpen = canWatch ? { [weak self] in self?.watchButton.performClick(nil) } : nil
        onDelete = { [weak self] in self?.stopButton.performClick(nil) }
        if changed { needsLayout = true }
    }

    @objc private func toggled() {
        isExpanded.toggle()
        onToggle?()
    }

    private var rowMenu: ItemMenu {
        var menu = ItemMenu()
        if !watchButton.isHidden {
            menu.open = [.init("Watch", "aere.menu.agentAtWork.watch") { [weak self] in self?.watchButton.performClick(nil) }]
            menu.own = [.action(.init("Take Over", "aere.menu.agentAtWork.takeOver") { [weak self] in self?.takeOverButton.performClick(nil) })]
        }
        menu.own.append(.action(.init(isExpanded ? "Hide Its Steps" : "Show Its Steps", "aere.menu.agentAtWork.steps") { [weak self] in self?.toggled() }))
        menu.close = .init("Stop", "aere.menu.agentAtWork.stop") { [weak self] in self?.stopButton.performClick(nil) }
        return menu
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        var h: CGFloat = Self.lineHeight + 4 + Self.buttonHeight
        if !steps.isHidden { h += AgentPaneRowView.textHeight(steps, width: width - 16) + 4 }
        return h
    }

    override func layout() {
        super.layout()
        let width = bounds.width - 2 * Self.outset.width
        line.frame = NSRect(x: 0, y: 0, width: width, height: Self.lineHeight)
        var y: CGFloat = Self.lineHeight + 4
        if !steps.isHidden {
            let h = AgentPaneRowView.textHeight(steps, width: width - 16)
            steps.frame = NSRect(x: 12, y: y, width: width - 16, height: h)
            y += h + 4
        }
        var x: CGFloat = 12
        for button in [watchButton, takeOverButton, stopButton] {
            guard !button.isHidden else { button.frame = .zero; continue }
            let size = button.intrinsicContentSize
            let buttonWidth = min(size.width, max(0, width - x))
            button.frame = NSRect(x: x, y: y, width: buttonWidth, height: Self.buttonHeight)
            x += buttonWidth + 6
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
    /// (PR agent commands) A link under the heading that does what it says (the window is full: "Close … and start a new
    /// chat", `aere.agentPane.closeOldest`).
    let actionLink = AgentPaneLinkButton(frame: .zero)
    var onAction: (() -> Void)?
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
        actionLink.target = self
        actionLink.action = #selector(actionPressed)
        actionLink.isHidden = true
        [mark, title, noAgentLink, actionLink].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// `noAgent`: no agent is ready (the line to Settings shows). `heading`: said instead of the usual question.
    /// `action`: the words of a link under it (nil: none).
    func show(noAgent: Bool, heading: String? = nil, action: String? = nil) {
        title.stringValue = heading ?? Self.heading
        ScribbleLabels.identify(title, "aere.agentPane.heading", label: title.stringValue)
        noAgentLink.isHidden = !noAgent
        actionLink.isHidden = action == nil || noAgent
        if let action {
            actionLink.title = action
            ScribbleLabels.identify(actionLink, "aere.agentPane.closeOldest", label: action)
        }
        needsLayout = true
    }

    @objc private func settingsPressed() { onOpenSettings?() }
    @objc private func actionPressed() { onAction?() }

    /// The link under the heading, if one shows.
    private var link: AgentPaneLinkButton? { !noAgentLink.isHidden ? noAgentLink : !actionLink.isHidden ? actionLink : nil }

    func preferredHeight(width: CGFloat) -> CGFloat {
        let inner = max(40, width - 16)
        var h: CGFloat = 42 + 10 + AgentPaneRowView.textHeight(title, width: inner)
        if link != nil { h += 10 + 18 }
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
        if let link {
            let w = min(inner, link.textWidth + 4)
            link.frame = NSRect(x: (width - w) / 2, y: y, width: w, height: 18)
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
    /// desk) replaces the pane's, the text keeps a centred reading column (`PageColumn`) in a scroll view as wide as the
    /// chat side, and the coordinator's first box is the project's empty state. Nil: an ordinary chat.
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
            refreshStyle()
            closeMenu()
            needsLayout = true
            needsDisplay = true
        }
    }
    /// (2026-12-22, roomier project page) A chat on a project's page has room; anywhere else it is compact.
    private func refreshStyle() {
        var style = AgentPaneStyle.compact
        if let page = projectPage, isInTab {
            style.kind = isThreadPane ? .panel : .page
            if case .stamp(_, let color) = page.icon { style.tint = color }
        }
        composerCard.style = style
        transcript.style = style
    }
    /// The project's empty state, and the line under its composer.
    let projectHero = ProjectEmptyHeroView(frame: .zero)
    /// (Play-test) How much of the pane's right side the project panel lies over (a narrow window): the empty project's
    /// stamp, name and composer centre in the part that shows instead of being cut off under the panel.
    var coveredTrailing: CGFloat = 0 { didSet { if coveredTrailing != oldValue { needsLayout = true } } }
    let folderLineLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 11.5), swatch: .inkSecondary, selectable: false)
    let changeInContextButton = AgentPaneLinkButton(frame: .zero)
    var onChangeInContext: (() -> Void)?
    /// (2026-12-16, project page like Claude Projects) The page's reading column: bubbles, answers, cards and the composer
    /// share its two edges. At most `maxWidth`, centred, with `margin` each side while there is room for it.
    struct PageColumn: Equatable {
        var maxWidth: CGFloat
        var margin: CGFloat
        /// The coordinator chat beside the panel.
        static let chat = PageColumn(maxWidth: 880, margin: 48)
        /// A thread in the panel (and filling the page).
        static let thread = PageColumn(maxWidth: 760, margin: 20)
        /// Under this width the margins give way first, down to `tightMargin`.
        static let minWidth: CGFloat = 420
        static let tightMargin: CGFloat = 16

        func width(in room: CGFloat) -> CGFloat {
            max(min(room - 2 * margin, maxWidth), min(room - 2 * Self.tightMargin, Self.minWidth), min(room, 60))
        }
    }
    /// (2026-12-16) A thread in a project's panel: card paper under it, a thread's reading column.
    var isThreadPane = false {
        didSet {
            guard isThreadPane != oldValue else { return }
            pageColumn = isThreadPane ? .thread : .chat
            refreshStyle()
            needsDisplay = true
        }
    }
    var pageColumn = PageColumn.chat { didSet { if pageColumn != oldValue { needsLayout = true } } }
    /// The empty state's composer.
    static let projectHeroComposerWidth: CGFloat = 640

    // Header
    /// (2026-12-12) The chat's agent logo before its name.
    let headerLogo = AgentBrandLogoView(logo: nil, size: 20)
    /// (2026-12-16) The chat's name (as in the sidebar's Chats), not the agent's: the logo says which agent.
    let titleLabel = AgentPaneRowView.label("Agent", font: AereTheme.nsTitleFont(size: 15, weight: .bold), selectable: false)
    let statusLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 11), swatch: .inkSecondary, selectable: false)
    /// (2026-12-16) "·" between the folder and the state.
    let statusDot = AgentPaneRowView.label("·", font: AereTheme.nsBodyFont(size: 11), swatch: .inkSecondary, selectable: false)
    /// (2026-12-16) The header's name; a change lays the header out again (and moves the underline).
    var title: String {
        get { titleLabel.stringValue }
        set {
            guard newValue != titleLabel.stringValue else { return }
            titleLabel.stringValue = newValue
            titleLabel.toolTip = newValue  // (a long name is cut short)
            needsLayout = true
            needsDisplay = true
        }
    }
    /// (2026-12-14) The state under the name ("working · 1:24"); a change lays the header out again.
    var status: String {
        get { statusLabel.stringValue }
        set {
            guard newValue != statusLabel.stringValue else { return }
            statusLabel.stringValue = newValue
            statusLabel.toolTip = newValue.isEmpty ? nil : newValue
            needsLayout = true
        }
    }
    let newChatButton = ScribbleIconButton(glyph: .plus, identifier: "aere.agentPane.newChat", label: "New Chat")
    let closeButton = ScribbleIconButton(glyph: .close, identifier: "aere.agentPane.close", label: "Close Agent Pane")
    /// (2026-12-12) The agent's own earlier chats (listed by the agent, not by Aere).
    let historyButton = ScribbleIconButton(glyph: .clock, identifier: "aere.agentPane.history", label: "Earlier chats")
    /// (2026-12-12) Opens the chat as a tab (full width), or puts it back beside the page.
    let placementButton = ScribbleIconButton(glyph: .expand, identifier: "aere.agentPane.placement", label: "Open as a Tab")
    /// (Inkwell) How full the chat's context is; a press opens its limits and details. Hidden until the agent reports.
    let usageButton = AgentInkwellButton(identifier: "aere.agentPane.usage")
    // Body
    let unavailableLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 12.5), swatch: .inkSecondary, selectable: false)
    /// (2026-12-11) Under the off note: switches Agents on right here (the same switch as Settings ▸ Agents).
    let turnOnButton = ScribbleNSButton(frame: .zero)
    /// (Project Spaces, step 1) Where the chat on screen works: (2026-12-16) a folder icon and the folder's name under
    /// the chat's name; a click opens the folder in Finder. The tooltip has the whole line (own copy and its branch).
    let workplaceButton = AgentPaneLinkButton(frame: .zero)
    /// The chat on screen's folder and how it works there ("aere-browser · own copy · aere/claude-3f2a"; nil: no folder).
    var workplaceLine: String? { didSet { if workplaceLine != oldValue { refreshWorkplaceButton() } } }
    /// The folder's name the line shows ("aere-browser"; nil: the whole `workplaceLine`).
    var workplaceName: String? { didSet { if workplaceName != oldValue { refreshWorkplaceButton() } } }

    private func refreshWorkplaceButton() {
        let line = workplaceLine ?? ""
        workplaceButton.title = line.isEmpty ? "" : (workplaceName ?? line)
        workplaceButton.setAccessibilityValue(line)
        workplaceButton.toolTip = line.isEmpty || line == workplaceButton.title ? "Open in Finder" : "Open in Finder\n\(line)"
        needsLayout = true
    }
    let transcript = AgentPaneTranscriptView(frame: .zero)
    /// (Agents redesign PR 2) The new chat box's heading, and "Recent" under the box.
    let empty = AgentPaneEmptyView(frame: .zero)
    let recentList = AgentPaneRecentList(frame: .zero)
    let plan = AgentPanePlanView(frame: .zero)
    private(set) var permissionCard: AgentPanePermissionCard?
    /// (Question card) The card on screen, when it is the agent's own question.
    var questionCard: AgentPaneQuestionCard? { permissionCard as? AgentPaneQuestionCard }
    /// (Question card) The question stands where the message box was. Never over something written there: a box with words
    /// or files in it stays, under the card, and one that gets some comes back.
    private(set) var questionTakesBox = false
    private(set) var externalRows: [AgentPaneExternalRow] = []
    private let externalKeys = KeyedItemList(markIdentifier: "aere.agentPane.externalFocusMark")
    let composerCard = AgentPaneComposerView(frame: .zero)
    /// Everything under the transcript (the box, a card, the plan, what waits); in a new chat only the box.
    var controlsRect: NSRect {
        guard transcript.isHidden else {
            return NSRect(x: transcript.frame.minX, y: transcript.frame.maxY, width: transcript.frame.width, height: max(0, bounds.height - transcript.frame.maxY))
        }
        return composerCard.isHidden ? .zero : composerCard.frame
    }
    /// (2026-12-17) Messages written while the agent works, above the box.
    let queueView = AgentPaneQueueView(frame: .zero)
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
    /// (2026-12-16) `newChat` on a project's page whose coordinator is on its way: the saved chat (nil: still being read)
    /// in the transcript, or the project's empty state, with the composer where it will be. `why`: the coordinator can't
    /// start (said under the history; no composer).
    enum Opening: Equatable {
        case history(ProjectChatRecord?, why: String?)
        case empty
        static func == (a: Opening, b: Opening) -> Bool {
            switch (a, b) {
            case (.empty, .empty): true
            case (.history(let a, let whyA), .history(let b, let whyB)): a?.key == b?.key && a?.updatedAt == b?.updatedAt && whyA == whyB
            default: false
            }
        }
    }
    var opening: Opening? { didSet { if opening != oldValue { needsLayout = true } } }
    /// The off note shows "Turn on Agents" (Agents are switched off, rather than unavailable for another reason).
    var offersTurnOn = false { didSet { if offersTurnOn != oldValue { needsLayout = true } } }
    /// (2026-12-12) Shown in the page card as a tab (full width) instead of beside it.
    var isInTab = false {
        didSet {
            guard isInTab != oldValue else { return }
            placementButton.setAccessibilityLabel(isInTab ? "Move to the Side" : "Open as a Tab")
            placementButton.toolTip = isInTab ? "Move to the side" : "Open as a tab"
            placementButton.setAccessibilityValue(isInTab ? "tab" : "side")
            refreshStyle()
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
    /// (2026-12-16) The line under the name (folder and state): its top, and where the body starts under it.
    static let headerLineY: CGFloat = 40
    static let headerBottom: CGFloat = 68
    /// Where the body starts (under the header; near the top on a project's page, which has its own header).
    private var bodyTop: CGFloat = headerBottom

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
        workplaceButton.toolTip = "Open in Finder"
        workplaceButton.glyph = .folder
        ScribbleLabels.identify(workplaceButton, "aere.agentPane.workplace", label: "Where this chat works")
        statusDot.setAccessibilityElement(false)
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

        [projectHero, folderLineLabel, changeInContextButton, headerLogo, titleLabel, workplaceButton, statusDot, statusLabel, usageButton, historyButton, placementButton, newChatButton, closeButton,
         unavailableLabel, turnOnButton, transcript, empty, recentList, plan, composerCard, queueView].forEach(addSubview)
        queueView.isHidden = true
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
        // (`ask_person` holds no turn up: the person may write on, so the box stays.)
        questionTakesBox = questionCard?.holdsTurn == true && !composerCard.hasContent
        if let card {
            // Under an open menu.
            if popUpMenu != nil { addSubview(card, positioned: .below, relativeTo: menuShield) } else { addSubview(card) }
        }
        needsLayout = true
    }

    /// The message box comes back when something was put in it under the question.
    func settleQuestionBox() {
        guard questionTakesBox, composerCard.hasContent else { return }
        questionTakesBox = false
        composerCard.isHidden = false
        needsLayout = true
    }

    func setExternalRows(_ rows: [AgentPaneExternalRow]) {
        externalKeys.update {
            let keep = Set(rows.map { ObjectIdentifier($0) })
            externalRows.filter { !keep.contains(ObjectIdentifier($0)) }.forEach { $0.removeFromSuperview() }
            for row in rows where row.superview !== self { addSubview(row) }
            externalRows = rows
            return rows
        }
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
            let above = composerCard.frame.minY - bodyTop - 10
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
        // does anything else in the top half of the pane.
        if a.maxY <= Self.headerHeight || (!a.isEmpty && a.midY < bounds.height / 2 && !anchor.isDescendant(of: composerCard)) {
            // (Inkwell) A project page's header sits above the pane: its menu starts at the pane's top.
            let top = max(8, a.maxY + 6)
            let height = min(menu.height(forWidth: width), max(80, bounds.height - top - 10))
            let x = min(max(8, a.maxX - width + 4), bounds.width - width - 10)
            menu.frame = NSRect(x: x, y: top, width: width, height: height)
            menuShield.frame = bounds
            return
        }
        let height = min(menu.height(forWidth: width), max(80, a.minY - bodyTop - 6))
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

    /// (Inkwell) What gives way when the header can't hold the title, the status and the ring with its words: first a
    /// status that says nothing is going on ("ready"), then the ring's words. A status that matters ("working · 1:24",
    /// "waiting for you") always stays, and the title is only cut short when that isn't enough.
    static func usageFit(room: CGFloat, title: CGFloat, status: CGFloat, statusIsQuiet: Bool, ring: CGFloat) -> (compact: Bool, showsStatus: Bool) {
        let gap: CGFloat = 6
        let withRing = room - gap - ring
        if title + gap + status <= withRing { return (false, true) }
        if statusIsQuiet { return (title > withRing, false) }
        return (true, true)
    }

    override func layout() {
        super.layout()
        let off = AereTheme.shadowOffset
        let page = projectPage
        if page != nil, isInTab {
            // (Agent experience PR A) A project's page: a centred reading column under the page's own header.
            let width = pageColumn.width(in: bounds.width)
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
        // On a page everything shares the column's edges.
        let pad: CGFloat = onPage ? 0 : 14
        let inner = max(40, cardRect.width - 2 * pad)
        // Header (right to left: close, new chat, placement, history). On a project's page the page's header replaces it.
        let buttonSize: CGFloat = 28
        for view in [closeButton, newChatButton, placementButton, headerLogo, titleLabel, statusLabel] as [NSView] { view.isHidden = onPage }
        if headerLogo.logo == nil { headerLogo.isHidden = true }  // no chat: "Agent" starts at the edge, over its state
        closeButton.frame = NSRect(x: cardRect.maxX - 10 - buttonSize, y: 10, width: buttonSize, height: buttonSize)
        newChatButton.frame = NSRect(x: closeButton.frame.minX - 4 - buttonSize, y: 10, width: buttonSize, height: buttonSize)
        placementButton.frame = NSRect(x: newChatButton.frame.minX - 4 - buttonSize, y: 10, width: buttonSize, height: buttonSize)
        historyButton.isHidden = !offersHistory || onPage
        historyButton.frame = NSRect(x: placementButton.frame.minX - 4 - buttonSize, y: 10, width: buttonSize, height: buttonSize)
        var leftmostButton = historyButton.isHidden ? placementButton.frame.minX : historyButton.frame.minX
        // (Inkwell) The ring sits left of the buttons, only in a chat (and not on a project's page: its header has one).
        usageButton.isHidden = !usageButton.hasUsage || onPage || mode != .chat
        let logoWidth: CGFloat = headerLogo.isHidden ? 0 : 26
        headerLogo.frame = NSRect(x: left + pad, y: 12, width: 20, height: 20)
        // (2026-12-16) The name has the line to itself, up to the buttons (the state moved under it: beside it, a side
        // pane left the name two words).
        let titleX = left + pad + logoWidth
        if !usageButton.isHidden {
            // (2026-12-16) The state is on the line under the name now: only the name shares this line with the ring,
            // which drops its words when the name wouldn't fit beside them.
            let fit = Self.usageFit(room: leftmostButton - 8 - titleX, title: ceil(titleLabel.attributedStringValue.size().width) + 6,
                                    status: 0, statusIsQuiet: false, ring: usageButton.preferredWidth)
            usageButton.isCompact = fit.compact
            let width = fit.compact ? AgentInkwellButton.compactWidth : usageButton.preferredWidth
            usageButton.frame = NSRect(x: leftmostButton - 6 - width, y: 12, width: width, height: 24)
            leftmostButton = usageButton.frame.minX
        }
        let titleWidth = max(20, leftmostButton - 8 - titleX)
        titleLabel.frame = NSRect(x: titleX, y: 12, width: min(titleWidth, ceil(titleLabel.attributedStringValue.size().width) + 6), height: 20)
        // Under the name: the folder (a project's chats have none), "·", then the state.
        let lineY = Self.headerLineY
        workplaceButton.isHidden = mode != .chat || (workplaceLine ?? "").isEmpty || onPage
        var lineX = left + pad
        if !workplaceButton.isHidden {
            let width = min(workplaceButton.textWidth + 4, max(60, (inner - 20) * 0.6))
            workplaceButton.frame = NSRect(x: lineX, y: lineY, width: width, height: 18)
            lineX += width + 3
        }
        statusDot.isHidden = workplaceButton.isHidden || statusLabel.stringValue.isEmpty || onPage
        if !statusDot.isHidden {
            statusDot.frame = NSRect(x: lineX, y: lineY + 1.5, width: 8, height: 15)
            lineX += 11
        }
        statusLabel.frame = NSRect(x: lineX, y: lineY + 1.5, width: max(0, left + pad + inner - lineX), height: 15)
        var y = onPage ? 12 : Self.headerBottom
        bodyTop = y
        let bodyBottom = cardRect.maxY - (onPage ? (isThreadPane ? 20 : 22) : 10)
        // Other agents' sessions
        for row in externalRows {
            let h = row.height(forWidth: inner)
            row.place(NSRect(x: left + pad, y: y, width: inner, height: h))
            y += h + 6
        }
        // (Agents redesign PR 2) The new chat box: the heading, the composer under it, Recent under that. (PR A) On a
        // project's page the coordinator's box is the project's empty state.
        let opening = onPage && mode == .newChat ? opening : nil
        let opensHistory = if case .history = opening { true } else { false }
        let isBox = (mode == .newChat && !opensHistory) || (mode == .chat && showsEmpty)
        let isHero = onPage && isBox && page?.isCoordinator == true && (mode == .chat || opening == .empty)
        var bottom = bodyBottom
        let canWrite = switch opening { case .history(_, let why): why == nil; case .empty: true; case nil: false }
        let showsComposer = mode == .chat || canWrite
        settleQuestionBox()
        let boxIsTaken = questionTakesBox && !isBox
        composerCard.isHidden = !showsComposer || boxIsTaken
        questionCard?.standsForBox = boxIsTaken
        let side: CGFloat = onPage ? 0 : 10
        // The part of the page the panel leaves (all of it unless a narrow window's panel lies over it).
        let uncovered = bounds.width - coveredTrailing
        let shownWidth = isHero && coveredTrailing > 0 && uncovered >= 280 ? uncovered - 2 * PageColumn.tightMargin
            : isHero ? max(cardRect.width, bounds.width - 2 * PageColumn.tightMargin) : cardRect.width
        let shownMidX = isHero && coveredTrailing > 0 && uncovered >= 280 ? uncovered / 2 : cardRect.midX
        let composerWidth = isHero ? min(shownWidth - 2 * side, Self.projectHeroComposerWidth) : cardRect.width - 2 * side
        let composerX = isHero ? floor(shownMidX - composerWidth / 2) : left + side
        if showsComposer, !isBox, !boxIsTaken {
            let h = composerCard.height(forWidth: composerWidth)
            composerCard.frame = NSRect(x: composerX, y: bottom - h, width: composerWidth, height: h)
            bottom -= h + 8
        }
        // (2026-12-17) Queued messages right above the box.
        let queueHeight = showsComposer && !isBox ? queueView.height(forWidth: composerWidth) : 0
        queueView.isHidden = queueHeight == 0
        if queueHeight > 0 {
            queueView.frame = NSRect(x: composerX + 4, y: bottom - queueHeight, width: composerWidth - 8 - AereTheme.compactShadowOffset,
                                     height: queueHeight)
            bottom -= queueHeight + 6
        }
        // Permission card above the composer; a question's as wide as the composer, and in its place when that is empty.
        if let card = questionCard {
            let margins = AgentPaneQuestionCard.margins
            let width = composerWidth + margins.left + margins.right
            // Never past the top of the pane: its rows scroll then.
            let h = min(card.height(forWidth: width), max(120, bottom - y) + margins.bottom)
            card.frame = NSRect(x: composerX - margins.left, y: bottom + margins.bottom - h, width: width, height: h)
            bottom = card.frame.minY
        } else if let card = permissionCard {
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
        transcript.isHidden = (mode != .chat && !opensHistory) || isBox
        empty.isHidden = !isBox || isHero
        projectHero.isHidden = !isHero
        folderLineLabel.isHidden = !isHero || (page?.folderLine ?? "").isEmpty
        changeInContextButton.isHidden = !isHero
        recentList.isHidden = !isBox || recentList.rows.isEmpty || onPage
        unavailableLabel.isHidden = mode != .unavailable
        turnOnButton.isHidden = unavailableLabel.isHidden || !offersTurnOn
        // On a page the scroll view is the whole chat side, under the header's rule to the composer: the wheel scrolls it in
        // the margins too, and its scroller is at the panel's edge.
        transcript.column = onPage ? .init(x: left, width: cardRect.width) : nil
        if !transcript.isHidden {
            transcript.frame = NSRect(x: onPage ? 0 : left, y: onPage && externalRows.isEmpty ? 0 : y, width: onPage ? bounds.width : cardRect.width,
                                      height: max(0, bottom - (onPage && externalRows.isEmpty ? 0 : y)))
        }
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
            projectHero.frame = NSRect(x: floor(shownMidX - shownWidth / 2), y: top, width: max(0, shownWidth), height: hh)
            top += hh + 24
            composerCard.frame = NSRect(x: composerX, y: top, width: composerWidth, height: ch)
            top += ch + 14
            let linkWidth = changeInContextButton.textWidth + 4
            let lineWidth = folderLineLabel.isHidden ? 0 : min(composerWidth - linkWidth - 24, ceil(folderLineLabel.attributedStringValue.size().width) + 4)
            let total = lineWidth + (lineWidth > 0 ? 17 : 0) + linkWidth
            let x0 = floor(shownMidX - total / 2)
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
            let isGone = !showsComposer || (composerCard.isHidden && menuAnchor?.isDescendant(of: composerCard) == true)
            if isGone { closeMenu() } else { placeMenu() }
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
            ctx.setFillColor((isThreadPane ? AereTheme.Swatch.card : .paper).cgColor(dark: dark))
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

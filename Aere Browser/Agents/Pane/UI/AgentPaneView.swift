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

/// (Agents redesign PR 2) The new chat box's heading, "What should we work on?"; Cue stands under it (`CuePerchView`). With no
/// agent ready, one quiet line under it links to Settings ▸ AI Agents (`aere.agentPane.noAgent`) and nothing more.
final class AgentPaneEmptyView: FlippedDrawnView {
    /// In a tab, where there is room for a large heading.
    var isLarge = false { didSet { if isLarge != oldValue { setFonts() } } }
    let title = AgentPaneRowView.label("What should we work on?", font: AereTheme.nsTitleFont(size: 22, weight: .bold), selectable: false)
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
        setFonts()
        [noAgentLink, actionLink].forEach { $0.textSize = 13.5 }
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
        [title, noAgentLink, actionLink].forEach(addSubview)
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

    private func setFonts() {
        title.font = AereTheme.nsTitleFont(size: isLarge ? 28 : 22, weight: .bold)
        needsLayout = true
        superview?.needsLayout = true
    }

    @objc private func settingsPressed() { onOpenSettings?() }
    @objc private func actionPressed() { onAction?() }

    /// The link under the heading, if one shows.
    private var link: AgentPaneLinkButton? { !noAgentLink.isHidden ? noAgentLink : !actionLink.isHidden ? actionLink : nil }

    func preferredHeight(width: CGFloat) -> CGFloat {
        let inner = max(40, width - 16)
        // (The last 6: the heading's underline.)
        return AgentPaneRowView.textHeight(title, width: inner) + (link == nil ? 6 : 14 + 20)
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let inner = max(40, width - 16)
        let th = AgentPaneRowView.textHeight(title, width: inner)
        title.frame = NSRect(x: 8, y: 0, width: inner, height: th)
        if let link {
            let w = min(inner, link.textWidth + 4)
            link.frame = NSRect(x: (width - w) / 2, y: th + 14, width: w, height: 20)
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        // Red under the words, when they are on one line.
        let words = ceil(title.attributedStringValue.size().width)
        guard words + 6 < title.frame.width else { return }
        let under = NSRect(x: title.frame.midX - words / 2, y: title.frame.minY, width: words + 6, height: title.frame.height)
        ScribbleCardPainter.drawUnderline(ctx, under: under, textWidth: words, seed: AereTheme.seed(for: "aere.agentPane.heading"),
                                          dark: AereTheme.Swatch.isDark(effectiveAppearance))
    }
}

/// (Agent experience PR A) A project's page before its first message: "What's next for aere-docs?" (28 pt, underlined in red);
/// Cue stands between it and the composer, and under that is where threads work and "Change in Context".
final class ProjectEmptyHeroView: FlippedDrawnView {
    let nameLabel = AgentPaneRowView.label("", font: AereTheme.nsTitleFont(size: 28, weight: .bold), selectable: false)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.project.empty", label: "New project")
        nameLabel.alignment = .center
        nameLabel.lineBreakMode = .byTruncatingMiddle
        ScribbleLabels.identify(nameLabel, "aere.project.empty.name", label: "Project")
        addSubview(nameLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(name: String) {
        nameLabel.stringValue = "What\u{2019}s next for \(name)?"
        nameLabel.setAccessibilityValue(name)
        needsLayout = true
        needsDisplay = true
    }

    var preferredHeight: CGFloat { 36 + 6 }

    override func layout() {
        super.layout()
        let nameWidth = min(bounds.width, ceil(nameLabel.attributedStringValue.size().width) + 8)
        nameLabel.frame = NSRect(x: (bounds.width - nameWidth) / 2, y: 0, width: nameWidth, height: 36)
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
        var isCoordinator: Bool
        /// Where threads work, under the empty state's composer ("aere-docs · own copy per thread").
        var folderLine: String
        var isArchived = false
    }

    var projectPage: ProjectPage? {
        didSet {
            guard projectPage != oldValue else { return }
            if let page = projectPage {
                projectHero.show(name: page.name)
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
    /// A chat in a tab has the page's room, whoever's it is; only a project's chats wear its colour.
    private func refreshStyle() {
        var style = AgentPaneStyle.side
        if isInTab {
            style.kind = isThreadPane ? .panel : .page
            if let page = projectPage, case .stamp(_, let color) = page.icon { style.tint = color }
        }
        composerCard.style = style
        transcript.style = style
        plan.style = style
        empty.isLarge = isInTab
        for label in [statusLabel, statusDot] { label.font = AereTheme.nsBodyFont(size: style.noteSize) }
        workplaceButton.textSize = style.noteSize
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
    /// (2026-12-14) The state, under the name or beside it in a tab ("working · 1:24"); a change lays the header out again.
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
    /// the chat's name (beside it in a tab); a click opens the folder in Finder. The tooltip has the whole line (own copy and its branch).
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
    /// Cue, over what stands under the transcript (docs/features/cue-mascot.md), and where he stands.
    let cue = CuePerchView()
    private(set) var cueLedge: CuePerchView.Ledge?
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
        /// (2026-12-24) A saved chat of no project, picked before the agents are known: nothing to draw yet.
        case chat
        static func == (a: Opening, b: Opening) -> Bool {
            switch (a, b) {
            case (.empty, .empty), (.chat, .chat): true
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
    /// (AgentPaneMotion.swift)
    var laid = Laid()
    var leavingParts: [(part: NSView, ghost: InkGhostView)] = []
    var partMotion: InkSettle?

    /// The header in a tab (as high as a project page's), and beside a page, where the folder and state have a second line.
    static let tabHeaderHeight = ProjectPageHeaderView.height
    static let sideHeaderHeight: CGFloat = 70
    /// A tab narrower than this has the two lines too.
    static let oneRowWidth: CGFloat = 620
    /// Where the body starts (under the header; near the top on a project's page, which has its own header).
    private var bodyTop: CGFloat = sideHeaderHeight + 12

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
         unavailableLabel, turnOnButton, transcript, cue, empty, recentList, plan, composerCard, queueView].forEach(addSubview)
        queueView.isHidden = true
        registerForDraggedTypes(AgentPaneAttachmentStore.pasteboardTypes)
        cue.pen = { [weak self] in
            guard let self, !self.transcript.working.isHidden else { return nil }
            return self.cue.convert(AgentPaneWorkingView.penPoint, from: self.transcript.working)
        }
        cue.caret = { [weak self] in self.flatMap { $0.composer.caret(in: $0.cue) } }
        refreshStyle()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    @objc private func changeInContextPressed() { onChangeInContext?() }

    // MARK: Content

    func setPermissionCard(_ card: AgentPanePermissionCard?) {
        if let old = permissionCard, card !== old {
            willRemove(old)
            old.removeFromSuperview()
        }
        permissionCard = card
        // (`ask_person` holds no turn up: the person may write on, so the box stays.)
        questionTakesBox = questionCard?.holdsTurn == true && !composerCard.hasContent
        if questionTakesBox { willRemove(composerCard) }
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
        fadeMenu(open)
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
                // + ▸ Folder a few rows too tall: it slides up over the box, as macOS menus do, so no row hides under its edge.
                // Longer lists scroll, clear of the pressed choice and of what is being typed ("/").
                let short = wanted - below
                let lift = anchor === composerCard.addButton && short > 0 && short <= composerCard.frame.height ? short : 0
                menu.frame = NSRect(x: x, y: composerCard.frame.maxY + 2 - lift, width: width, height: min(wanted, max(80, below + lift)))
                menuShield.frame = bounds
                return
            }
            a.origin.y = composerCard.frame.minY + 4
            a.size.height = 0
        }
        // (2026-12-12) A header button's menu (history) drops down below the header instead of rising off the top; so
        // does anything else in the top half of the pane.
        if a.maxY <= bodyTop || (!a.isEmpty && a.midY < bounds.height / 2 && !anchor.isDescendant(of: composerCard)) {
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

    /// The header of a chat beside a page (or in a narrow tab): the name and the buttons, then a line with the folder, the
    /// state and the usage ring. Returns its height.
    private func layOutTwoLineHeader() -> CGFloat {
        let box = isInTab ? bounds : cardRect, left = box.minX + 16
        let buttons = layOutHeaderButtons(right: box.maxX - 10, middle: 25)
        headerLogo.frame = NSRect(x: left, y: 15, width: 20, height: 20)
        let titleX = left + (headerLogo.isHidden ? 0 : 28)
        setTitleSize(16.5)
        titleLabel.frame = NSRect(x: titleX, y: 13, width: max(20, min(buttons - 8 - titleX, naturalWidth(titleLabel))), height: 23)
        // Under the name: the folder (a project's chats have none), "·", then the state, and the ring at the right.
        let middle: CGFloat = 52, right = box.maxX - 12
        var end = right
        if !usageButton.isHidden {
            let words = (workplaceButton.isHidden ? 0 : min(workplaceButton.textWidth, 80) + 18) + naturalWidth(statusLabel)
            usageButton.isCompact = left + words + 8 + usageButton.preferredWidth > right
            let width = usageButton.isCompact ? AgentInkwellButton.compactWidth : usageButton.preferredWidth
            usageButton.frame = NSRect(x: right - width, y: middle - 12, width: width, height: 24)
            end = usageButton.frame.minX - 8
        }
        layOutPlaceAndState(from: left, to: end, middle: middle)
        return Self.sideHeaderHeight
    }

    /// The header of a chat in its own tab, one row like a project page's: the name, the folder and the state beside it, the
    /// ring and the buttons at the right. A long name is what gives way.
    private func layOutTabHeader() -> CGFloat {
        let middle = Self.tabHeaderHeight / 2
        var end = layOutHeaderButtons(right: bounds.width - 14, middle: middle)
        if !usageButton.isHidden {
            usageButton.isCompact = false
            let width = usageButton.preferredWidth
            usageButton.frame = NSRect(x: end - 10 - width, y: middle - 12, width: width, height: 24)
            end = usageButton.frame.minX
        }
        headerLogo.frame = NSRect(x: 20, y: middle - 11, width: 22, height: 22)
        let titleX: CGFloat = headerLogo.isHidden ? 20 : 52
        setTitleSize(19)
        let folder = workplaceButton.isHidden ? 0 : min(workplaceButton.textWidth + 4, Self.maxFolderWidth) + 14
        let room = end - 16 - titleX - 16 - folder - naturalWidth(statusLabel)
        titleLabel.frame = NSRect(x: titleX, y: middle - 13, width: max(80, min(room, naturalWidth(titleLabel))), height: 26)
        layOutPlaceAndState(from: titleLabel.frame.maxX + 16, to: end - 16, middle: middle)
        return Self.tabHeaderHeight
    }

    private func setTitleSize(_ size: CGFloat) {
        if titleLabel.font?.pointSize != size { titleLabel.font = AereTheme.nsTitleFont(size: size, weight: .bold) }
    }

    private func naturalWidth(_ label: NSTextField) -> CGFloat { ceil(label.attributedStringValue.size().width) + 6 }

    /// Right to left: close, new chat, placement, history. Returns where the leftmost starts.
    private func layOutHeaderButtons(right: CGFloat, middle: CGFloat) -> CGFloat {
        let side: CGFloat = 28
        var x = right
        for button in [closeButton, newChatButton, placementButton, historyButton] where !button.isHidden {
            button.frame = NSRect(x: x - side, y: middle - side / 2, width: side, height: side)
            x -= side + 4
        }
        return x + 4
    }

    private static let maxFolderWidth: CGFloat = 220

    /// "aere-site · working · 1:24".
    private func layOutPlaceAndState(from start: CGFloat, to end: CGFloat, middle: CGFloat) {
        var x = start
        if !workplaceButton.isHidden {
            // (The state is never cut for a long folder's name.)
            let room = end - start - (statusDot.isHidden ? 0 : 14 + naturalWidth(statusLabel))
            let width = min(workplaceButton.textWidth + 4, Self.maxFolderWidth, max(60, room))
            workplaceButton.frame = NSRect(x: x, y: middle - 10, width: width, height: 20)
            x += width + 3
        }
        if !statusDot.isHidden {
            statusDot.frame = NSRect(x: x, y: middle - 8, width: 8, height: 18)
            x += 11
        }
        statusLabel.frame = NSRect(x: x, y: middle - 8, width: max(0, end - x), height: 18)
    }

    override func layout() {
        super.layout()
        let pictures = partsBeforeLayout()
        defer { settleParts(pictures) }
        let off = AereTheme.shadowOffset
        let page = projectPage
        if isInTab {
            // In the page card: no card of its own, a centred reading column.
            let width = pageColumn.width(in: bounds.width)
            cardRect = NSRect(x: floor((bounds.width - width) / 2), y: 0, width: width, height: bounds.height)
        } else {
            cardRect = NSRect(x: 0, y: 0, width: bounds.width - off, height: bounds.height - off)
        }
        let onPage = page != nil && isInTab
        let left = cardRect.minX
        // In a tab everything shares the column's edges.
        let pad: CGFloat = isInTab ? 0 : 16
        let inner = max(40, cardRect.width - 2 * pad)
        // On a project's page the page's header replaces this one.
        for view in [closeButton, newChatButton, placementButton, headerLogo, titleLabel, statusLabel] as [NSView] { view.isHidden = onPage }
        if headerLogo.logo == nil { headerLogo.isHidden = true }  // no chat: "Agent" starts at the edge
        historyButton.isHidden = !offersHistory || onPage
        usageButton.isHidden = !usageButton.hasUsage || onPage || mode != .chat
        workplaceButton.isHidden = mode != .chat || (workplaceLine ?? "").isEmpty || onPage
        statusDot.isHidden = workplaceButton.isHidden || statusLabel.stringValue.isEmpty
        let headerHeight = onPage ? 0 : isInTab && bounds.width >= Self.oneRowWidth ? layOutTabHeader() : layOutTwoLineHeader()
        // The chat scrolls right up to the header's rule.
        let chatTop = headerHeight
        var y = headerHeight + 12
        bodyTop = y
        let bodyBottom = cardRect.maxY - (isInTab ? (isThreadPane ? 20 : 22) : 10)
        // Other agents' sessions
        for row in externalRows {
            let h = row.height(forWidth: inner)
            row.place(NSRect(x: left + pad, y: y, width: inner, height: h))
            y += h + 6
        }
        // (Agents redesign PR 2) The new chat box: the heading, the composer under it, Recent under that. (PR A) On a
        // project's page the coordinator's box is the project's empty state.
        let opening = (onPage || opening == .chat) && mode == .newChat ? opening : nil
        let opensHistory = switch opening { case .history, .chat: true; case .empty, nil: false }
        let isBox = (mode == .newChat && !opensHistory) || (mode == .chat && showsEmpty)
        let isHero = onPage && isBox && page?.isCoordinator == true && (mode == .chat || opening == .empty)
        var bottom = bodyBottom
        cue.frame = bounds
        let hasCue = !isThreadPane && mode != .unavailable && page?.isArchived != true
        cueLedge = nil
        let canWrite = switch opening { case .history(_, let why): why == nil; case .empty, .chat: true; case nil: false }
        let showsComposer = mode == .chat || canWrite
        settleQuestionBox()
        let boxIsTaken = questionTakesBox && !isBox
        composerCard.isHidden = !showsComposer || boxIsTaken
        questionCard?.standsForBox = boxIsTaken
        let side: CGFloat = isInTab ? 0 : 10
        // The part of the page the panel leaves (all of it unless a narrow window's panel lies over it).
        let uncovered = bounds.width - coveredTrailing
        let shownWidth = isHero && coveredTrailing > 0 && uncovered >= 280 ? uncovered - 2 * PageColumn.tightMargin
            : isHero ? max(cardRect.width, bounds.width - 2 * PageColumn.tightMargin) : cardRect.width
        let shownMidX = isHero && coveredTrailing > 0 && uncovered >= 280 ? uncovered / 2 : cardRect.midX
        // A new chat's box is centred in a tab, no wider than reads as one (a new thread's has its column).
        let boxWidth = isBox && isInTab && (!onPage || isHero) ? AgentPaneStyle.newChatWidth : .greatestFiniteMagnitude
        let composerWidth = min(shownWidth - 2 * side, boxWidth)
        let composerX = isBox ? floor(shownMidX - composerWidth / 2) : left + side
        if showsComposer, !isBox, !boxIsTaken {
            let h = composerCard.height(forWidth: composerWidth)
            composerCard.frame = NSRect(x: composerX, y: bottom - h, width: composerWidth, height: h)
            bottom -= h + 8
        }
        // (2026-12-17) Queued messages right above the box.
        let fieldWidth = composerWidth - AereTheme.compactShadowOffset  // (the box's own shadow)
        let queueHeight = showsComposer && !isBox ? queueView.height(forWidth: composerWidth) : 0
        queueView.isHidden = queueHeight == 0
        if queueHeight > 0 {
            queueView.frame = NSRect(x: composerX, y: bottom - queueHeight, width: fieldWidth, height: queueHeight)
            bottom -= queueHeight + 8
        }
        // A card that waits for the person is as wide as the composer: above it, or (a question) in its place when it is empty.
        if let card = permissionCard {
            card.frame = card.frame(over: NSRect(x: composerX, y: y, width: composerWidth, height: bottom - y))
            bottom = card.frame.minY
        }
        // Plan
        let planHeight = plan.height(forWidth: fieldWidth)
        plan.isHidden = mode != .chat || isBox || planHeight == 0
        if !plan.isHidden {
            let h = min(planHeight, max(0, (bottom - y) / 2))
            plan.frame = NSRect(x: composerX, y: bottom - h, width: fieldWidth, height: h)
            bottom -= h + 8
        }
        // Cue looks over the topmost of them, while that leaves enough of the chat.
        if hasCue, !isBox, showsComposer {
            let top = !plan.isHidden ? plan.frame.minY : permissionCard.map { $0.frame.minY + $0.sheetRect.minY }
                ?? (queueHeight > 0 ? queueView.frame.minY : composerCard.frame.minY)
            if bottom - CuePerchView.room - y > 90 {
                cueLedge = .init(point: CGPoint(x: composerX + 54, y: top))
                bottom -= CuePerchView.room
            }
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
        // In a tab the scroll view is the whole chat side, under the header's rule to the composer: the wheel scrolls it in
        // the margins too, and its scroller is at the edge.
        transcript.column = isInTab ? .init(x: left, width: cardRect.width) : nil
        if !transcript.isHidden {
            let top = externalRows.isEmpty ? chatTop : y
            transcript.staysStill = onlyTypes
            defer { transcript.staysStill = false }
            transcript.frame = NSRect(x: isInTab ? 0 : left, y: top, width: isInTab ? bounds.width : cardRect.width, height: max(0, bottom - top))
        }
        if !unavailableLabel.isHidden {
            unavailableLabel.frame = NSRect(x: left + pad, y: y + 12, width: inner, height: AgentPaneRowView.textHeight(unavailableLabel, width: inner))
            if !turnOnButton.isHidden {
                let size = turnOnButton.intrinsicContentSize
                turnOnButton.frame = NSRect(x: left + pad, y: unavailableLabel.frame.maxY + 12, width: min(inner, size.width), height: size.height)
            }
        }
        if isHero {
            // Centred: the heading, Cue on the composer, where threads work.
            let room = max(0, bottom - y)
            let hh = projectHero.preferredHeight
            let ch = composerCard.height(forWidth: composerWidth)
            let gap = hasCue && room - hh - ch - 32 >= CuePerchView.newRoom(isLarge: true) + 16 ? CuePerchView.newRoom(isLarge: true) : 24
            let fixed = hh + gap + ch + 14 + 18
            var top = y + max(16, (room - fixed) * 0.45)
            projectHero.frame = NSRect(x: floor(shownMidX - shownWidth / 2), y: top, width: max(0, shownWidth), height: hh)
            top += hh + gap
            composerCard.frame = NSRect(x: composerX, y: top, width: composerWidth, height: ch)
            if gap > 24 { cueLedge = .init(point: CGPoint(x: composerCard.frame.midX, y: top), isNew: true, isLarge: true) }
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
            // Cue stands on the box, or whole under the heading while there is no box. Not without room for him.
            let isWhole = ch == 0
            let ledge = CuePerchView.Ledge(point: .zero, isNew: true, isLarge: isInTab, isWhole: isWhole)
            let cueRoom = isWhole ? 24 + ledge.up : CuePerchView.newRoom(isLarge: isInTab)
            let standsHere = hasCue && room - eh - ch >= cueRoom + 16
            let gap = standsHere ? cueRoom : isWhole ? 0 : 24
            // Recent shows the rows that fit under the box.
            let fixed = eh + gap + ch
            var rows = min(recentList.rows.count, 5)
            while rows > 0, fixed + 22 + recentList.height(forRows: rows) > room - 16 { rows -= 1 }
            recentList.maxRows = rows
            if rows == 0 { recentList.isHidden = true }
            let rh = recentList.isHidden ? 0 : 22 + recentList.height(forRows: rows)
            var top = y + max(16, (room - fixed - rh) * 0.38)
            empty.frame = NSRect(x: left + pad, y: top, width: inner, height: eh)
            top += eh + gap
            if standsHere { cueLedge = .init(point: CGPoint(x: floor(shownMidX), y: top), isNew: true, isLarge: isInTab, isWhole: isWhole) }
            if showsComposer {
                composerCard.frame = NSRect(x: composerX, y: top, width: composerWidth, height: ch)
                top += ch
            }
            if !recentList.isHidden {
                top += 22
                recentList.frame = NSRect(x: composerX, y: top, width: composerWidth, height: recentList.height(forRows: rows))
            }
        }
        if popUpMenu != nil {
            let isGone = !showsComposer || (composerCard.isHidden && menuAnchor?.isDescendant(of: composerCard) == true)
            if isGone { closeMenu() } else { placeMenu() }
        }
        needsDisplay = true
    }

    /// Composer text or attachments changed (its height may change).
    func composerDidChange() {
        needsLayout = true
        cue.typed()
    }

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
        // The rule under the header, and the name's underline (the chat's one red line while nothing needs the person).
        let rule = cardRect.minY + (isInTab && bounds.width >= Self.oneRowWidth ? Self.tabHeaderHeight : Self.sideHeaderHeight) - 0.5
        ctx.move(to: CGPoint(x: isInTab ? 0 : cardRect.minX + 2, y: rule))
        ctx.addLine(to: CGPoint(x: isInTab ? bounds.width : cardRect.maxX - 2, y: rule))
        ctx.setStrokeColor(AereTheme.Swatch.rule.cgColor(dark: dark))
        ctx.setLineWidth(1)
        ctx.strokePath()
        let width = min(titleLabel.frame.width, titleLabel.attributedStringValue.size().width + 6)
        ScribbleCardPainter.drawUnderline(ctx, under: titleLabel.frame, textWidth: width, seed: seed, dark: dark)
    }
}

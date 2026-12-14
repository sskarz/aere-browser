//
//  ProjectSectionView.swift
//  Aere Browser
//
//  (Agents redesign PR 3, 2026-12-14) The top of every Space's sidebar: the Tabs | Agents switch (⌘J). The Agents side
//  lists the profile's projects and the chats outside them; the open project shows its Lead and threads under its row.
//
//    [ Tabs 7 | Agents 4 ]
//    +  New chat                          ⌘N
//    PROJECTS                              +
//    (stamp) aere-browser          (1)   ···
//       ~/GitHub/aere-browser   [Needs you · 1] [+]
//       LEAD
//       (nib) Lead · Claude Code   planning tonight's work
//       THREADS · 2 WORKING
//       (logo) Fix Safari export button  own copy · aere/claude-3f2a   •
//    (stamp) website
//    ▢ Archived · 2
//    CHATS
//    (logo) Why is the build slow?        5m
//
//  (Project Spaces, step 2, 2026-12-13) The project's part: its folder line, "Needs you · N" (the inbox, only while
//  something waits) and + (a new thread), then the Lead (step 3), then the threads with their state, each with the tabs
//  its agent opened right under it.
//
//  Identifiers (tests): the section `aere.project`, "+ New chat" `aere.agents.newChat`, + by Projects
//  `aere.agents.newProject`, project rows `aere.agents.project.<n>` (value "open" / "<n> need you"), the open project's
//  ··· `aere.project.menu`, "Archived" `aere.agents.archived`, chat rows `aere.agents.chat.<n>`, finished threads
//  `aere.agents.finished.<n>`; the open project's folder line `aere.project.folder`, inbox `aere.project.inbox` (value =
//  the count; hidden at 0), + `aere.project.newThread`, the Lead button `aere.project.addLead`, thread rows
//  `aere.project.thread.<n>` (value = the status word, help = the line), the Lead's row `aere.project.lead`, tab rows
//  `aere.project.tab.<uuid>` and their × `aere.project.tabClose.<uuid>`, the empty note `aere.project.empty`.
//

import AppKit
import Foundation
import SwiftUI

final class ProjectSectionView: FlippedView {
    private(set) var model: ProjectSectionModel?
    var onOpenThread: ((ObjectIdentifier) -> Void)?
    var onSelectTab: ((UUID) -> Void)?
    var onCloseTab: ((UUID) -> Void)?
    var onNewThread: ((NSView) -> Void)?
    var onInbox: ((NSView) -> Void)?
    var onFolder: (() -> Void)?
    var onAddLead: ((NSView) -> Void)?
    /// (Flip side) The switch at the top was pressed.
    var onPickSide: ((ProjectSide) -> Void)?
    /// (Front door) The first-run card's agent buttons, and its "no agent is ready" line (opens Settings ▸ AI Agents).
    var onStartAgent: ((AgentPaneAgentKind) -> Void)?
    var onSetUpAgent: (() -> Void)?
    /// (Flip side) The answer card's button (Tabs side): the thread waiting on the person.
    var onAnswer: ((ObjectIdentifier) -> Void)?
    var threadMenu: ((ObjectIdentifier) -> NSMenu?)?
    /// (Step 3) Whether "Add a Lead" shows when the project has none.
    var offersLead = false { didSet { if offersLead != oldValue { needsLayout = true } } }
    /// (PR 3) The Agents side's lists.
    var onNewChat: (() -> Void)?
    var onNewProject: (() -> Void)?
    var onOpenProject: ((UUID) -> Void)?
    var projectMenu: ((UUID) -> NSMenu?)?
    /// The open project's ··· button.
    var onProjectMore: ((UUID, NSView) -> Void)?
    var onOpenChat: ((ProjectSectionModel.ChatRow) -> Void)?
    var onArchived: ((NSView) -> Void)?

    let sideSwitch = ProjectSideSwitch()
    private let folderButton = NSButton(title: "", target: nil, action: nil)
    let inboxButton = ScribbleNSButton(frame: .zero)
    let newThreadButton = ScribbleIconButton(glyph: .plus, identifier: "aere.project.newThread", label: "New Thread")
    /// (Front door) A quiet link under the threads: the Lead is for splitting big jobs, not step one.
    let addLeadButton = NSButton(title: "", target: nil, action: nil)
    private let addLeadNote = ScribbleLabels.body("Want one agent to split the work?", size: 11.5)
    private let leadLabel = ProjectSectionView.smallCaps("LEAD")
    private let threadsLabel = ProjectSectionView.smallCaps("THREADS")
    private let finishedLabel = ProjectSectionView.smallCaps("FINISHED")
    private let projectsLabel = ProjectSectionView.smallCaps("PROJECTS")
    private let chatsLabel = ProjectSectionView.smallCaps("CHATS")
    private let chatsEmpty = ScribbleLabels.body("Chats outside projects show up here.", size: 11.5)
    private let projectsEmpty = ScribbleLabels.body("Group work by project: a name and its folders.", size: 11.5)
    let newChatRow = AgentsSideRowView(leading: .plus, title: "New chat", detail: "⌘N", identifier: "aere.agents.newChat")
    let newProjectButton = ScribbleIconButton(glyph: .plus, identifier: "aere.agents.newProject", label: "New Project")
    let firstRunCard = ProjectFirstRunCard()
    let answerCard = ProjectAnswerCard()
    private(set) var leadRow: ProjectThreadRowView?
    private(set) var threadRows: [ProjectThreadRowView] = []
    private(set) var tabRows: [ProjectTabRowView] = []
    private(set) var projectRows: [AgentsSideRowView] = []
    private(set) var chatRows: [AgentsSideRowView] = []
    private(set) var finishedRows: [AgentsSideRowView] = []
    private(set) var archivedRow: AgentsSideRowView?
    /// (#1960) Whether the "Needs you" pill shows: only while something waits (count > 0). Its fade, if one runs.
    private(set) var showsInbox = false
    private var inboxRun: AereMotion.Run?
    /// The height the section needs at the width it was last laid out at.
    private(set) var preferredHeight: CGFloat = 0

    static let threadHeight: CGFloat = 40
    static let tabHeight: CGFloat = 26
    /// The open project's part sits this far in under its row.
    static let indent: CGFloat = 12

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.project", label: "Agents")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        sideSwitch.onPick = { [weak self] side in self?.onPickSide?(side) }
        folderButton.isBordered = false
        folderButton.font = AereTheme.nsBodyFont(size: 11.5)
        folderButton.contentTintColor = AereTheme.Swatch.inkSecondary.nsColor
        folderButton.alignment = .left
        folderButton.lineBreakMode = .byTruncatingMiddle
        folderButton.target = self
        folderButton.action = #selector(folderPressed)
        folderButton.setAccessibilityIdentifier("aere.project.folder")
        folderButton.identifier = NSUserInterfaceItemIdentifier("aere.project.folder")
        folderButton.toolTip = "Show the project's folder in Finder"
        inboxButton.title = "Needs you"
        inboxButton.titleSize = 11.5
        inboxButton.style = .primary
        inboxButton.faceSwatch = .accent
        inboxButton.labelSwatch = .onInk
        inboxButton.isHidden = true
        inboxButton.target = self
        inboxButton.action = #selector(inboxPressed)
        ScribbleLabels.identify(inboxButton, "aere.project.inbox", label: "What needs you")
        inboxButton.toolTip = "What needs you in this project"
        newThreadButton.target = self
        newThreadButton.action = #selector(newThreadPressed)
        newThreadButton.toolTip = "New thread in this project"
        newProjectButton.target = self
        newProjectButton.action = #selector(newProjectPressed)
        newProjectButton.toolTip = "New project"
        newChatRow.onSelect = { [weak self] in self?.onNewChat?() }
        newChatRow.toolTip = "A new chat outside projects (⌘N)"
        addLeadButton.isBordered = false
        addLeadButton.attributedTitle = NSAttributedString(string: "Add a Lead", attributes: [
            .font: AereTheme.nsBodyFont(size: 11.5, weight: .semibold), .foregroundColor: AereTheme.Swatch.accent.nsColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
        ])
        addLeadButton.alignment = .left
        addLeadButton.target = self
        addLeadButton.action = #selector(addLeadPressed)
        ScribbleLabels.identify(addLeadButton, "aere.project.addLead", label: "Add a Lead")
        addLeadButton.toolTip = "A Lead is an agent that plans the work and hands it to threads. Only you answer their questions."
        firstRunCard.onStart = { [weak self] kind in self?.onStartAgent?(kind) }
        firstRunCard.onSetUp = { [weak self] in self?.onSetUpAgent?() }
        answerCard.onAnswer = { [weak self] in
            guard let key = self?.model?.attention?.chat else { return }
            self?.onAnswer?(key)
        }
        chatsEmpty.identifier = NSUserInterfaceItemIdentifier("aere.agents.chatsEmpty")
        projectsEmpty.identifier = NSUserInterfaceItemIdentifier("aere.agents.projectsEmpty")
        [sideSwitch, newChatRow, projectsLabel, newProjectButton, projectsEmpty, chatsLabel, chatsEmpty, folderButton, inboxButton,
         newThreadButton, addLeadNote, addLeadButton, leadLabel, threadsLabel, finishedLabel, firstRunCard, answerCard]
            .forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func smallCaps(_ text: String) -> NSTextField {
        let label = ScribbleLabels.body(text, size: 10.5, swatch: .inkSecondary, weight: .heavy)
        label.attributedStringValue = NSAttributedString(string: text, attributes: [
            .font: AereTheme.nsBodyFont(size: 10.5, weight: .heavy), .kern: 0.8,
            .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor,
        ])
        return label
    }

    /// The open project's row (tests).
    var openProjectRow: AgentsSideRowView? {
        guard let index = model?.projects.firstIndex(where: \.isOpen), index < projectRows.count else { return nil }
        return projectRows[index]
    }

    // MARK: Content

    func apply(_ model: ProjectSectionModel?) {
        guard model != self.model else { return }
        let rebuildsRows = model?.lead != self.model?.lead || model?.threads != self.model?.threads
            || model?.side != self.model?.side || model?.projects != self.model?.projects || model?.chats != self.model?.chats
            || model?.finished != self.model?.finished || model?.archivedCount != self.model?.archivedCount
        // Another project (a Space switch) shows its own state at once: no fade carried over from the last one.
        let sameProject = model?.spaceID == self.model?.spaceID && model?.side == self.model?.side
        self.model = model
        isHidden = model == nil
        guard let model else {
            preferredHeight = 0
            // A later project starts with no pill (no fade left over from this one).
            inboxRun?.finish()
            showsInbox = false
            inboxButton.isEnabled = false
            inboxButton.isHidden = true
            inboxButton.layer?.opacity = 1
            return
        }
        sideSwitch.apply(side: model.side, tabs: model.tabsCount, agents: model.agentsCount, attention: model.waitingCount)
        folderButton.title = model.folderMissing ? "A folder isn't there any more. Change it in Folders…." : model.folderLine
        folderButton.toolTip = model.folderLine.contains(" folders") || model.folderLine.hasPrefix("No folder")
            ? "The project's folders" : "Show the project's folder in Finder"
        // (#1960) Nothing waiting: no pill at all.
        if model.inboxCount > 0 { inboxButton.title = "Needs you · \(model.inboxCount)" }
        inboxButton.setAccessibilityValue(String(model.inboxCount))
        // (Flip side) Only on the Agents side, with a project open: on the Tabs side the switch carries the count.
        setInboxShown(model.side == .agents && model.spaceID != nil && model.inboxCount > 0, animated: sameProject)
        threadsLabel.stringValue = ""
        let working = model.workingCount > 0 ? " · \(model.workingCount) WORKING" : ""
        threadsLabel.attributedStringValue = NSAttributedString(string: "THREADS" + working, attributes: [
            .font: AereTheme.nsBodyFont(size: 10.5, weight: .heavy), .kern: 0.8,
            .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor,
        ])
        firstRunCard.apply(kinds: model.agentKinds)
        answerCard.apply(model.side == .tabs ? model.attention : nil)
        if rebuildsRows { rebuild() }
        needsLayout = true
    }

    /// Shows or hides the pill with a short fade (AereMotion: instant when motion is off). Only the pill fades; the
    /// header's other parts keep their places, so nothing below moves.
    private func setInboxShown(_ shown: Bool, animated: Bool) {
        guard shown != showsInbox else { return }
        showsInbox = shown
        // Fading out, it's no longer something to press (its menu would say nothing needed you).
        inboxButton.isEnabled = shown
        let from = inboxButton.isHidden ? Float(0) : (inboxButton.layer?.presentation()?.opacity ?? inboxButton.layer?.opacity ?? 1)
        inboxRun?.finish()
        inboxRun = nil
        inboxButton.isHidden = false
        guard animated, let plan = AereMotion.plan(.sidebarRows, window: window) else {
            inboxButton.isHidden = !shown
            inboxButton.layer?.opacity = 1
            return
        }
        inboxButton.wantsLayer = true
        guard let layer = inboxButton.layer else {
            inboxButton.isHidden = !shown
            return
        }
        let step = AereMotion.Step(layer: layer, keyPath: "opacity", from: from, to: Float(shown ? 1 : 0))
        inboxRun = AereMotion.start(.sidebarRows, plan: plan, steps: [step]) { [weak self] in
            guard let self else { return }
            self.inboxRun = nil
            if !self.showsInbox {
                self.inboxButton.isHidden = true
                self.inboxButton.layer?.opacity = 1
            }
        }
    }

    private func rebuild() {
        leadRow?.removeFromSuperview()
        leadRow = nil
        (threadRows as [NSView] + tabRows + projectRows + chatRows + finishedRows).forEach { $0.removeFromSuperview() }
        archivedRow?.removeFromSuperview()
        archivedRow = nil
        threadRows = []
        tabRows = []
        projectRows = []
        chatRows = []
        finishedRows = []
        // (Flip side) The Tabs side lists no threads: they live on the Agents side.
        guard let model, model.side == .agents else {
            needsLayout = true
            return
        }
        for (index, project) in model.projects.enumerated() {
            let row = AgentsSideRowView(leading: .icon(project.icon), title: project.name, badge: project.needsYou,
                                        isSelected: project.isOpen && model.lead?.isSelected != true && !model.threads.contains { $0.isSelected },
                                        showsMore: project.isOpen, identifier: "aere.agents.project.\(index)")
            let id = project.id
            row.onSelect = { [weak self] in self?.onOpenProject?(id) }
            row.menuProvider = { [weak self] in self?.projectMenu?(id) }
            row.onMore = { [weak self] button in self?.onProjectMore?(id, button) }
            addSubview(row)
            projectRows.append(row)
        }
        if model.archivedCount > 0 {
            let row = AgentsSideRowView(leading: .archive, title: "Archived", detail: String(model.archivedCount), faded: true,
                                        identifier: "aere.agents.archived")
            row.onSelect = { [weak self, weak row] in
                guard let row else { return }
                self?.onArchived?(row)
            }
            addSubview(row)
            archivedRow = row
        }
        for (index, chat) in model.chats.enumerated() {
            let row = AgentsSideRowView(leading: .agent(chat.kind), title: chat.title, detail: AgentsSideRowView.ago(chat.at),
                                        badge: chat.needsYou ? 1 : 0, isSelected: chat.isSelected,
                                        identifier: "aere.agents.chat.\(index)")
            row.onSelect = { [weak self] in self?.onOpenChat?(chat) }
            addSubview(row)
            chatRows.append(row)
        }
        for (index, finished) in model.finished.enumerated() {
            let row = AgentsSideRowView(leading: .agent(finished.saved.kind), title: finished.title,
                                        detail: AgentsSideRowView.ago(finished.saved.savedAt ?? .distantPast), faded: true,
                                        identifier: "aere.agents.finished.\(index)")
            let chat = ProjectSectionModel.ChatRow(id: .recent(finished.saved), kind: finished.saved.kind, title: finished.title,
                                                   at: finished.saved.savedAt ?? .distantPast, needsYou: false, isSelected: false)
            row.onSelect = { [weak self] in self?.onOpenChat?(chat) }
            addSubview(row)
            finishedRows.append(row)
        }
        if let lead = model.lead {
            let row = makeRow(lead, identifier: "aere.project.lead")
            leadRow = row
        }
        for (index, thread) in model.threads.enumerated() {
            threadRows.append(makeRow(thread, identifier: "aere.project.thread.\(index)"))
        }
        needsLayout = true
    }

    private func makeRow(_ thread: ProjectSectionModel.Thread, identifier: String) -> ProjectThreadRowView {
        let row = ProjectThreadRowView(thread: thread, identifier: identifier)
        let key = thread.key
        row.onSelect = { [weak self] in self?.onOpenThread?(key) }
        row.menuProvider = { [weak self] in self?.threadMenu?(key) }
        addSubview(row)
        // (Flip side) A thread's tabs sit in the desk's "Pages it opened" column; here only while one of them is in front, so
        // the person sees where they are and the thread's row brings its chat back.
        for tab in thread.tabs where thread.showsTabs {
            let tabRow = ProjectTabRowView(tab: tab)
            let id = tab.id
            tabRow.onSelect = { [weak self] in self?.onSelectTab?(id) }
            tabRow.onClose = { [weak self] in self?.onCloseTab?(id) }
            addSubview(tabRow)
            tabRows.append(tabRow)
            row.tabRows.append(tabRow)
        }
        return row
    }

    // MARK: Layout

    /// Lays the section out for `width` and returns its height.
    @discardableResult
    func layout(width: CGFloat) -> CGFloat {
        guard let model else {
            preferredHeight = 0
            return 0
        }
        let agents = model.side == .agents
        var y: CGFloat = 0
        sideSwitch.frame = NSRect(x: 0, y: y, width: width, height: ProjectSideSwitch.height)
        y += ProjectSideSwitch.height + 10

        answerCard.isHidden = agents || model.attention == nil
        if !answerCard.isHidden {
            answerCard.frame = NSRect(x: 0, y: y, width: width, height: ProjectAnswerCard.height)
            y += ProjectAnswerCard.height + 4
        }
        let open = agents && model.spaceID != nil
        let hasLead = model.lead != nil
        let empty = open && model.threads.isEmpty && !hasLead
        for view in [newChatRow, projectsLabel, newProjectButton, chatsLabel] as [NSView] { view.isHidden = !agents }
        projectsEmpty.isHidden = !agents || !model.projects.isEmpty
        chatsEmpty.isHidden = !agents || !model.chats.isEmpty
        folderButton.isHidden = !open
        newThreadButton.isHidden = !open
        leadLabel.isHidden = !open || !hasLead
        threadsLabel.isHidden = !open || model.threads.isEmpty
        finishedLabel.isHidden = !open || model.finished.isEmpty
        firstRunCard.isHidden = !empty
        let offersLink = open && !hasLead && offersLead
        addLeadNote.isHidden = !offersLink
        addLeadButton.isHidden = !offersLink
        if !open { inboxButton.isHidden = true }
        guard agents else {
            preferredHeight = y
            return y
        }
        newChatRow.frame = NSRect(x: 0, y: y, width: width, height: AgentsSideRowView.height)
        y += AgentsSideRowView.height + 12
        projectsLabel.frame = NSRect(x: 4, y: y + 5, width: width - 40, height: 14)
        newProjectButton.frame = NSRect(x: width - 28, y: y - 1, width: 26, height: 26)
        y += 26
        if model.projects.isEmpty {
            projectsEmpty.frame = NSRect(x: 4, y: y, width: width - 8, height: 16)
            y += 22
        }
        for (index, row) in projectRows.enumerated() {
            row.frame = NSRect(x: 0, y: y, width: width, height: AgentsSideRowView.height)
            y += AgentsSideRowView.height + 2
            if index < model.projects.count, model.projects[index].isOpen {
                y = layoutOpenProject(model, top: y, width: width, empty: empty, offersLink: offersLink) + 6
            }
        }
        if let archivedRow {
            archivedRow.frame = NSRect(x: 0, y: y, width: width, height: AgentsSideRowView.height)
            y += AgentsSideRowView.height + 2
        }
        y += 12
        chatsLabel.frame = NSRect(x: 4, y: y + 5, width: width - 8, height: 14)
        y += 26
        if model.chats.isEmpty {
            chatsEmpty.frame = NSRect(x: 4, y: y, width: width - 8, height: 16)
            y += 22
        }
        for row in chatRows {
            row.frame = NSRect(x: 0, y: y, width: width, height: AgentsSideRowView.height)
            y += AgentsSideRowView.height + 2
        }
        preferredHeight = y
        return y
    }

    /// The open project's part, under its row: folder line, Needs you and +, the Lead, the threads.
    private func layoutOpenProject(_ model: ProjectSectionModel, top: CGFloat, width: CGFloat, empty: Bool, offersLink: Bool) -> CGFloat {
        let x = Self.indent
        let inner = width - x
        var y = top
        newThreadButton.frame = NSRect(x: width - 28, y: y - 3, width: 26, height: 26)
        var right = newThreadButton.frame.minX - 6
        if showsInbox {
            let inboxWidth = min(130, ceil(inboxButton.intrinsicContentSize.width) - 8)
            let inboxHeight = 21 + AereTheme.shadowOffset
            inboxButton.frame = NSRect(x: newThreadButton.frame.minX - 4 - inboxWidth, y: y + 10 - inboxHeight / 2,
                                       width: inboxWidth, height: inboxHeight)
            right = inboxButton.frame.minX - 6
        }
        folderButton.frame = NSRect(x: x + 2, y: y + 2, width: max(30, right - x - 2), height: 16)
        y += 24
        if let leadRow {
            leadLabel.frame = NSRect(x: x + 4, y: y, width: inner - 8, height: 14)
            y += 18
            y = place(leadRow, at: y, x: x, width: inner) + 4
        }
        if !model.threads.isEmpty {
            threadsLabel.frame = NSRect(x: x + 4, y: y, width: inner - 8, height: 14)
            y += 18
            for row in threadRows { y = place(row, at: y, x: x, width: inner) }
        }
        if empty {
            let height = firstRunCard.layout(width: inner)
            firstRunCard.frame = NSRect(x: x, y: y + 2, width: inner, height: height)
            y += height + 8
        }
        if offersLink {
            let noteWidth = ceil(addLeadNote.intrinsicContentSize.width)
            let linkWidth = ceil(addLeadButton.intrinsicContentSize.width)
            if noteWidth + linkWidth + 10 <= inner {
                addLeadNote.frame = NSRect(x: x + 4, y: y + 4, width: noteWidth, height: 16)
                addLeadButton.frame = NSRect(x: x + 4 + noteWidth + 4, y: y + 2, width: linkWidth, height: 20)
                y += 26
            } else {
                addLeadNote.frame = NSRect(x: x + 4, y: y + 2, width: inner - 8, height: 16)
                addLeadButton.frame = NSRect(x: x + 2, y: y + 18, width: linkWidth, height: 20)
                y += 42
            }
        }
        if !finishedRows.isEmpty {
            finishedLabel.frame = NSRect(x: x + 4, y: y + 2, width: inner - 8, height: 14)
            y += 20
            for row in finishedRows {
                row.frame = NSRect(x: x, y: y, width: inner, height: AgentsSideRowView.height)
                y += AgentsSideRowView.height + 2
            }
        }
        return y
    }

    private func place(_ row: ProjectThreadRowView, at top: CGFloat, x: CGFloat, width: CGFloat) -> CGFloat {
        var y = top
        row.frame = NSRect(x: x, y: y, width: width, height: Self.threadHeight)
        y += Self.threadHeight + 2
        for tab in row.tabRows {
            tab.frame = NSRect(x: x + 22, y: y, width: width - 22, height: Self.tabHeight)
            y += Self.tabHeight + 1
        }
        return y + 2
    }

    override func layout() {
        super.layout()
        layout(width: bounds.width)
    }

    // MARK: Actions

    @objc private func folderPressed() { onFolder?() }
    @objc private func inboxPressed() { onInbox?(inboxButton) }
    @objc private func newThreadPressed() { onNewThread?(newThreadButton) }
    @objc private func addLeadPressed() { onAddLead?(addLeadButton) }
    @objc private func newProjectPressed() { onNewProject?() }
}

// MARK: - A thread's row

final class ProjectThreadRowView: FlippedDrawnView {
    let thread: ProjectSectionModel.Thread
    var onSelect: (() -> Void)?
    var menuProvider: (() -> NSMenu?)?
    /// The tab rows under it (laid out right below).
    var tabRows: [ProjectTabRowView] = []
    private let titleLabel = ScribbleLabels.body("", size: 13, swatch: .ink, weight: .medium)
    private let lineLabel = ScribbleLabels.body("", size: 11, swatch: .inkSecondary)
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    private var trackingArea: NSTrackingArea?
    private let seed: Int

    init(thread: ProjectSectionModel.Thread, identifier: String) {
        self.thread = thread
        seed = AereTheme.seed(for: identifier + thread.title)
        super.init(frame: NSRect(x: 0, y: 0, width: 200, height: ProjectSectionView.threadHeight))
        titleLabel.stringValue = thread.title
        lineLabel.stringValue = thread.line
        [titleLabel, lineLabel].forEach(addSubview)
        ScribbleLabels.identify(self, identifier, label: thread.title)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityValue(thread.unseen && thread.status == .ready ? "ready to review" : thread.status.rawValue)
        setAccessibilityHelp(thread.line)
        toolTip = "\(thread.title)\n\(thread.line)"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { !isHidden && frame.contains(point) ? self : nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    /// The pointer is over the view, whether or not it lights up (it doesn't under a capture picker's veil).
    private var pointerInside = false
    override func mouseEntered(with event: NSEvent) { pointerInside = true; refreshHoverForCapture() }
    override func mouseExited(with event: NSEvent) { pointerInside = false; refreshHoverForCapture() }
    /// Lights up while the pointer is over it, except while a capture picker is up in its window.
    func refreshHoverForCapture() { hovering = pointerInside && !CaptureOverlayView.isPicking(in: window) }
    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onSelect?()
    }
    override func accessibilityPerformPress() -> Bool {
        onSelect?()
        return true
    }
    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }

    /// The mark at the row's end: "!" needs you, "…" waiting, "z" resting, "×" stopped; a red dot while it works or
    /// when its finished work hasn't been looked at.
    private var mark: String? {
        switch thread.status {
        case .needsYou: "!"
        case .waiting: "…"
        case .resting: "z"
        case .failed: "×"
        default: nil
        }
    }

    private var showsDot: Bool { mark == nil && (thread.status == .working || thread.unseen) }

    override func layout() {
        super.layout()
        let right = bounds.width - 22
        titleLabel.frame = NSRect(x: 30, y: 4, width: max(0, right - 30), height: 17)
        lineLabel.frame = NSRect(x: 30, y: 21, width: max(0, right - 30), height: 15)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        if thread.isSelected || hovering {
            let face = bounds.insetBy(dx: 1, dy: 1)
            ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 10, seed: seed, wobble: 0.5, outline: false).cgPath)
            ctx.setFillColor((thread.isSelected ? AereTheme.Swatch.card : AereTheme.Swatch.paper).cgColor(dark: dark))
            ctx.fillPath()
            ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 10, seed: seed, wobble: 0.5, outline: true).cgPath)
            ctx.setStrokeColor((thread.isSelected ? AereTheme.Swatch.ink : AereTheme.Swatch.inkSecondary).cgColor(dark: dark))
            ctx.setLineWidth(thread.isSelected ? AereTheme.line : 1)
            ctx.setLineCap(.round)
            ctx.strokePath()
        }
        if let logo = AgentBrandLogo.forAgent(thread.kind.rawValue) {
            ctx.saveGState()
            if thread.status == .resting || thread.status == .failed { ctx.setAlpha(0.5) }
            logo.draw(in: CGRect(x: 8, y: (bounds.height - 16) / 2, width: 16, height: 16), ctx: ctx, dark: dark)
            ctx.restoreGState()
        }
        let markX = bounds.width - 16
        if let mark {
            let color: AereTheme.Swatch = thread.status == .needsYou ? .accent : .inkSecondary
            let attributes: [NSAttributedString.Key: Any] = [.font: AereTheme.nsBodyFont(size: 12, weight: .heavy),
                                                             .foregroundColor: color.resolved(dark: dark)]
            let size = (mark as NSString).size(withAttributes: attributes)
            (mark as NSString).draw(at: CGPoint(x: markX - size.width / 2, y: (bounds.height - size.height) / 2), withAttributes: attributes)
        } else if showsDot {
            ctx.setFillColor(AereTheme.Swatch.accent.cgColor(dark: dark))
            ctx.fillEllipse(in: CGRect(x: markX - 3, y: bounds.midY - 3, width: 6, height: 6))
        }
    }
}

// MARK: - A tab under its thread

final class ProjectTabRowView: FlippedDrawnView {
    let tab: ProjectSectionModel.Tab
    var onSelect: (() -> Void)?
    var onClose: (() -> Void)?
    private let titleLabel = ScribbleLabels.body("", size: 12, swatch: .ink)
    let closeButton: ScribbleIconButton
    private var hovering = false {
        didSet {
            guard hovering != oldValue else { return }
            closeButton.isHidden = !closes || !(hovering || tab.isSelected)
            needsDisplay = true
        }
    }
    private var trackingArea: NSTrackingArea?

    /// `closes` false: no × (the desk's "Pages it opened" column only shows the pages).
    private let closes: Bool

    init(tab: ProjectSectionModel.Tab, identifier: String? = nil, closes: Bool = true) {
        self.tab = tab
        self.closes = closes
        closeButton = ScribbleIconButton(glyph: .close, identifier: "aere.project.tabClose.\(tab.id.uuidString)", label: "Close Tab")
        super.init(frame: NSRect(x: 0, y: 0, width: 200, height: ProjectSectionView.tabHeight))
        titleLabel.stringValue = tab.title
        closeButton.lineWidth = 1.3
        closeButton.target = self
        closeButton.action = #selector(closePressed)
        closeButton.isHidden = !closes || !tab.isSelected
        [titleLabel, closeButton].forEach(addSubview)
        ScribbleLabels.identify(self, identifier ?? "aere.project.tab.\(tab.id.uuidString)", label: tab.title)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityValue(tab.isSelected ? "selected" : "")
        toolTip = tab.title
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, frame.contains(point) else { return nil }
        let local = convert(point, from: superview)
        if !closeButton.isHidden, closeButton.frame.contains(local) { return closeButton }
        return self
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    /// The pointer is over the view, whether or not it lights up (it doesn't under a capture picker's veil).
    private var pointerInside = false
    override func mouseEntered(with event: NSEvent) { pointerInside = true; refreshHoverForCapture() }
    override func mouseExited(with event: NSEvent) { pointerInside = false; refreshHoverForCapture() }
    /// Lights up while the pointer is over it, except while a capture picker is up in its window.
    func refreshHoverForCapture() { hovering = pointerInside && !CaptureOverlayView.isPicking(in: window) }
    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onSelect?()
    }
    override func accessibilityPerformPress() -> Bool {
        onSelect?()
        return true
    }

    @objc private func closePressed() { onClose?() }

    override func layout() {
        super.layout()
        closeButton.frame = NSRect(x: bounds.width - 24, y: (bounds.height - 22) / 2, width: 22, height: 22)
        titleLabel.frame = NSRect(x: 24, y: (bounds.height - 16) / 2, width: max(0, closeButton.frame.minX - 28), height: 16)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: "aere.project.tab.\(tab.id.uuidString)")
        if tab.isSelected || hovering {
            let face = bounds.insetBy(dx: 1, dy: 1)
            ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 8, seed: seed, wobble: 0.5, outline: false).cgPath)
            ctx.setFillColor((tab.isSelected ? AereTheme.Swatch.card : AereTheme.Swatch.paper).cgColor(dark: dark))
            ctx.fillPath()
            if tab.isSelected {
                ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 8, seed: seed, wobble: 0.5, outline: true).cgPath)
                ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
                ctx.setLineWidth(1.2)
                ctx.strokePath()
            }
        }
        // The agent's nib: this tab is one the thread's agent opened.
        let glyphRect = CGRect(x: 4, y: (bounds.height - 16) / 2, width: 16, height: 16)
        ctx.addPath(ScribbleGlyph.agent.path(in: glyphRect, seed: seed))
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
        ctx.setLineWidth(1.3)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        ctx.addPath(ScribbleGlyph.agentTip(in: glyphRect))
        ctx.setFillColor(AereTheme.Swatch.accent.cgColor(dark: dark))
        ctx.fillPath()
    }
}

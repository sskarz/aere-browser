//
//  ProjectSectionView.swift
//  Aere Browser
//
//  (Agents redesign PR 3, 2026-12-14) The top of every Space's sidebar: the Tabs | Agents switch (⌘J). The Agents side
//  lists the profile's projects and the chats outside them. (PR 4) The project's page is its coordinator chat with the
//  threads panel beside it. (PR 97 review) Threads live only in that panel: a project's row shows its stamp, name,
//  how many things need the person, and ···; nothing is listed under it.
//
//    [ Tabs 7 | Agents 4 ]
//    +  New chat
//    PROJECTS                              +
//    (stamp) aere-browser          (1)   ···
//    (stamp) website
//    ▢ Archived · 2
//    (mini) Mac mini              asleep   +   (Your Machines: each other machine, its projects and its chats outside them
//    (stamp) website                            under it; with one of them connected this Mac has such a heading too)
//    (logo) Fix the login test
//    CHATS
//    (logo) Why is the build slow?        5m
//
//  Identifiers (tests): the section `aere.project`, "+ New chat" `aere.agents.newChat`, + by Projects
//  `aere.agents.newProject`, project rows `aere.agents.project.<n>` (value "open" / "<n> need you"), the open project's
//  ··· `aere.project.menu`, "Archived" `aere.agents.archived`, chat rows `aere.agents.chat.<n>`.
//

import AereAgentKit
import AppKit
import Foundation
import SwiftUI

final class ProjectSectionView: FlippedView {
    private(set) var model: ProjectSectionModel?
    /// (Flip side) The switch at the top was pressed.
    var onPickSide: ((ProjectSide) -> Void)?
    /// (Flip side) The answer card's button (Tabs side): the thread waiting on the person.
    var onAnswer: ((ObjectIdentifier) -> Void)?
    /// (PR 3) The Agents side's lists.
    var onNewChat: (() -> Void)?
    var onNewProject: (() -> Void)?
    var onOpenProject: ((UUID) -> Void)?
    var projectMenu: ((UUID) -> NSMenu?)?
    /// The open project's ··· button.
    var onProjectMore: ((UUID, NSView) -> Void)?
    var onOpenChat: ((ProjectSectionModel.ChatRow) -> Void)?
    /// (2026-12-16) A Chats row's right-click menu, with the row to show a question on.
    var chatMenu: ((ProjectSectionModel.ChatRow, NSView) -> NSMenu?)?
    /// What a double-click does on a project's or a chat's row.
    var keys: ((SidebarMenuTarget) -> ItemRowKeys)?
    var onArchived: ((NSView) -> Void)?
    /// (Your Machines) Another Mac's heading, and a project of it: machine, then project.
    var onMachine: ((UUID) -> Void)?
    var machineMenu: ((UUID) -> NSMenu?)?
    var onOpenRemoteProject: ((UUID, UUID) -> Void)?
    var remoteProjectMenu: ((UUID, UUID) -> NSMenu?)?
    var onOpenRemoteChat: ((UUID, UUID) -> Void)?
    /// The + of a machine's heading: what can be started there, under the button.
    var onMachinePlus: ((UUID, NSView) -> Void)?

    let sideSwitch = ProjectSideSwitch()
    private let projectsLabel = ProjectSectionView.smallCaps("PROJECTS")
    /// (Your Machines) This Mac's heading, in the place of "PROJECTS" while there are others under it.
    private(set) var thisMacHeading: MachineHeadingView?
    private let chatsLabel = ProjectSectionView.smallCaps("CHATS")
    private let chatsEmpty = ScribbleLabels.body("Chats outside projects show up here.", size: 11.5)
    private let projectsEmpty = ScribbleLabels.body("No projects yet.", size: 11.5)
    /// (Beta 34 fix) No key beside it: it showed ⌘N, which opens a new window (ManagedItems gap "New chat ⌘N" label).
    let newChatRow = AgentsSideRowView(leading: .plus, title: "New chat", identifier: "aere.agents.newChat")
    let newProjectButton = ScribbleIconButton(glyph: .plus, identifier: "aere.agents.newProject", label: "New Project")
    let answerCard = ProjectAnswerCard()
    private(set) var projectRows: [AgentsSideRowView] = []
    /// The Chats rows there are, by their place in the model: only those in view and a few around them, since every chat is listed
    /// however old (`fillChats`).
    private var chatViews: [Int: AgentsSideRowView] = [:]
    var chatRows: [AgentsSideRowView] { chatViews.sorted { $0.key < $1.key }.map(\.value) }
    /// Where the first Chats row stands (nil: not laid out since the rows were made anew).
    private var chatsTop: CGFloat?
    private(set) var archivedRow: AgentsSideRowView?
    /// (Your Machines) For each other Mac: its heading, then the rows of its projects and its chats.
    private(set) var machineViews: [(heading: MachineHeadingView, rows: [AgentsSideRowView])] = []
    /// What changed while a row's name is typed over: shown when the name is in (the row would be made again under it).
    private var waiting: ProjectSectionModel?
    /// The height the section needs at the width it was last laid out at.
    private(set) var preferredHeight: CGFloat = 0

    static let tabHeight: CGFloat = 26
    /// The open project's part sits this far in under its row.
    static let indent: CGFloat = 12

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.project", label: "Agents")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        sideSwitch.onPick = { [weak self] side in self?.onPickSide?(side) }
        newProjectButton.target = self
        newProjectButton.action = #selector(newProjectPressed)
        newProjectButton.toolTip = "New project"
        newChatRow.onSelect = { [weak self] in self?.onNewChat?() }
        newChatRow.toolTip = "A new chat outside projects"
        answerCard.onAnswer = { [weak self] in
            guard let key = self?.model?.attention?.chat else { return }
            self?.onAnswer?(key)
        }
        chatsEmpty.identifier = NSUserInterfaceItemIdentifier("aere.agents.chatsEmpty")
        projectsEmpty.identifier = NSUserInterfaceItemIdentifier("aere.agents.projectsEmpty")
        [sideSwitch, newChatRow, projectsLabel, newProjectButton, projectsEmpty, chatsLabel, chatsEmpty, answerCard]
            .forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func smallCaps(_ text: String) -> NSTextField {
        let label = ScribbleLabels.body(text, size: 10.5, swatch: .inkSecondary, weight: .heavy)
        // The text's own style wins over the label's: without one a long name wraps, and the rest of it is just gone.
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        label.attributedStringValue = NSAttributedString(string: text, attributes: [
            .font: AereTheme.nsBodyFont(size: 10.5, weight: .heavy), .kern: 0.8,
            .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor, .paragraphStyle: style,
        ])
        return label
    }

    /// The open project's row (tests).
    var openProjectRow: AgentsSideRowView? {
        guard let index = model?.projects.firstIndex(where: \.isOpen), index < projectRows.count else { return nil }
        return projectRows[index]
    }

    // MARK: Content

    /// `settles`: rows that stay glide to their new places (another Space's come in with it, another side's with the list).
    func apply(_ model: ProjectSectionModel?, settles: Bool = false) {
        let moves = settles && model?.side == self.model?.side
        waiting = nil
        guard model != self.model else { return }
        if let model, model.side == self.model?.side, chatViews.values.contains(where: \.isRenaming) {
            waiting = model
            return
        }
        let rebuildsRows = model?.threads != self.model?.threads
            || model?.side != self.model?.side || model?.projects != self.model?.projects || model?.chats != self.model?.chats
            || model?.finished != self.model?.finished || model?.archivedCount != self.model?.archivedCount
            || model?.machines != self.model?.machines
        // The rows on screen are still the old model's: known by what they stood for in it.
        let before = moves && rebuildsRows ? places : []
        let earlier = before.isEmpty ? [] : self.model.map { Self.placeIDs($0) } ?? []
        // The chats whose new names write themselves in.
        let was = Dictionary((self.model?.chats ?? []).map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        renamed = Set((model?.chats ?? []).filter { chat in was[chat.key].map { $0.isNaming != chat.isNaming || $0.title != chat.title } ?? false }.map(\.key))
        self.model = model
        isHidden = model == nil
        guard let model else {
            preferredHeight = 0
            return
        }
        sideSwitch.apply(side: model.side, attention: model.waitingCount)
        answerCard.apply(model.side == .tabs ? model.attention : nil)
        let answers = !answerCard.isHidden
        // Chats out of view have no row: the same list as before is no change of places.
        let next = moves && rebuildsRows ? Self.placeIDs(model) : []
        let moving = moves && rebuildsRows ? InkPlaces(before, in: self, next: next == earlier ? before.map(\.id) : next, earlier: motion) : nil
        if rebuildsRows { rebuild() }
        needsLayout = true
        guard moves, moving != nil || (model.side == .tabs && !answers && model.attention != nil) else { return }
        layout(width: bounds.width)
        if let moving { motion = moving.settle(places) }
        if !answers, !answerCard.isHidden, let run = InkSettle(in: self) {
            run.arrive(answerCard, from: CGVector(dx: 0, dy: -InkSettle.T.rise))
            run.start()
        }
    }

    private var motion: InkSettle?
    /// (Rows are made when they come in view, so it holds until the next change.)
    private var renamed: Set<String> = []

    /// What the Agents side lists, by what it stands for.
    private var places: [(id: AnyHashable, view: NSView)] {
        guard let model, model.side == .agents else { return [] }
        var places: [(id: AnyHashable, view: NSView)] = []
        if let thisMacHeading { places.append(("thisMac", thisMacHeading)) }
        for (project, row) in zip(model.projects, projectRows) { places.append((project.id, row)) }
        if let archivedRow { places.append(("archived", archivedRow)) }
        for (machine, views) in zip(model.machines, machineViews) {
            places.append(("machine \(machine.id)", views.heading))
            for (project, row) in zip(machine.projects, views.rows) { places.append(("machine \(machine.id) \(project.id)", row)) }
            for (chat, row) in zip(machine.chats, views.rows.dropFirst(machine.projects.count)) { places.append(("machine \(machine.id) chat \(chat.id)", row)) }
        }
        places.append(("chats", chatsLabel))
        for (index, row) in chatViews.sorted(by: { $0.key < $1.key }) { places.append(("chat \(model.chats[index].key)", row)) }
        return places
    }

    private static func placeIDs(_ model: ProjectSectionModel) -> [AnyHashable] {
        guard model.side == .agents else { return [] }
        var ids: [AnyHashable] = []
        if !model.machines.isEmpty { ids.append("thisMac") }
        for project in model.projects { ids.append(project.id) }
        if model.archivedCount > 0 { ids.append("archived") }
        for machine in model.machines {
            ids.append("machine \(machine.id)")
            for project in machine.projects { ids.append("machine \(machine.id) \(project.id)") }
            for chat in machine.chats { ids.append("machine \(machine.id) chat \(chat.id)") }
        }
        ids.append("chats")
        for chat in model.chats { ids.append("chat \(chat.key)") }
        return ids
    }

    // MARK: Rows by what they are (menus and keys)

    /// The projects and chats with a row, from top to bottom.
    var targets: [SidebarMenuTarget] {
        guard let model, model.side == .agents, !isHiddenOrHasHiddenAncestor else { return [] }
        return model.projects.map { .project($0.id) } + model.chats.map { .chat($0.key) }
    }

    var selectedTarget: SidebarMenuTarget? {
        guard let model, model.side == .agents else { return nil }
        return model.projects.first(where: \.isOpen).map { .project($0.id) } ?? model.chats.first(where: \.isSelected).map { .chat($0.key) }
    }

    func chat(_ key: String) -> ProjectSectionModel.ChatRow? { model?.chats.first { $0.key == key } }

    func row(for target: SidebarMenuTarget) -> AgentsSideRowView? {
        let row: AgentsSideRowView?
        switch target {
        case .project(let id): row = model?.projects.firstIndex { $0.id == id }.flatMap { projectRows.indices.contains($0) ? projectRows[$0] : nil }
        case .chat(let key): row = model?.chats.firstIndex { $0.key == key }.map(chatRow(at:))
        case .item, .space, .extensionAction: row = nil
        }
        return row
    }

    func machineRow(_ id: UUID) -> NSView? { machineViews.first { $0.heading.machine == id }?.heading }

    func remoteProjectRow(_ project: UUID, on machine: UUID) -> NSView? {
        guard let group = model?.machines.first(where: { $0.id == machine }), let index = group.projects.firstIndex(where: { $0.id == project }),
              let rows = machineViews.first(where: { $0.heading.machine == machine })?.rows, rows.indices.contains(index) else { return nil }
        return rows[index]
    }

    private func rebuildMachines(_ machines: [ProjectSectionModel.MachineGroup]) {
        thisMacHeading?.removeFromSuperview()
        thisMacHeading = nil
        guard let model, !machines.isEmpty else { return }
        // (Your Machines) With others under it, the first list says whose it is. Its + is the one that is there always.
        let own = MachineHeadingView(.init(id: UUID(), name: model.thisMac, isOn: false, status: "", kind: model.thisMacKind, projects: []), identifier: "aere.agents.thisMac", isThisMac: true)
        addSubview(own, positioned: .below, relativeTo: newProjectButton)
        thisMacHeading = own
        for (index, machine) in machines.enumerated() {
            let id = machine.id, heading = MachineHeadingView(machine, identifier: "aere.agents.machine.\(index)")
            heading.onPlus = { [weak self] button in self?.onMachinePlus?(id, button) }
            heading.onPress = { [weak self] in self?.onMachine?(id) }
            heading.menuProvider = { [weak self] in self?.machineMenu?(id) }
            addSubview(heading)
            var rows = machine.projects.enumerated().map { number, project in
                let row = AgentsSideRowView(leading: .icon(project.icon), title: project.name, badge: project.needsYou, isSelected: project.isOpen,
                                            faded: !machine.isOn, identifier: "aere.agents.machine.\(index).project.\(number)")
                let key = project.id
                row.onSelect = { [weak self] in self?.onOpenRemoteProject?(id, key) }
                row.menuProvider = { [weak self] in self?.remoteProjectMenu?(id, key) }
                addSubview(row)
                return row
            }
            rows += machine.chats.enumerated().map { number, chat in
                let row = AgentsSideRowView(leading: .logo(chat.agent), title: chat.title, detail: chat.at.map { AgentsSideRowView.ago($0) }, badge: chat.needsYou ? 1 : 0,
                                            isSelected: chat.isOpen, faded: !machine.isOn, identifier: "aere.agents.machine.\(index).chat.\(number)")
                let key = chat.id
                row.onSelect = { [weak self] in self?.onOpenRemoteChat?(id, key) }
                addSubview(row)
                return row
            }
            machineViews.append((heading, rows))
        }
    }

    private func rebuild() {
        for (heading, rows) in machineViews { ([heading] + rows as [NSView]).forEach { $0.removeFromSuperview() } }
        machineViews = []
        thisMacHeading?.removeFromSuperview()
        thisMacHeading = nil
        (projectRows + chatViews.values).forEach { $0.removeFromSuperview() }
        archivedRow?.removeFromSuperview()
        archivedRow = nil
        projectRows = []
        chatViews = [:]
        chatsTop = nil
        // (Flip side) The Tabs side lists no threads: they live on the Agents side.
        guard let model, model.side == .agents else {
            needsLayout = true
            return
        }
        for (index, project) in model.projects.enumerated() {
            let row = AgentsSideRowView(leading: .icon(project.icon), title: project.name, badge: project.needsYou,
                                        isSelected: project.isOpen,
                                        showsMore: project.isOpen, identifier: "aere.agents.project.\(index)")
            let id = project.id
            row.onSelect = { [weak self] in self?.onOpenProject?(id) }
            row.menuProvider = { [weak self] in self?.projectMenu?(id) }
            row.keysProvider = { [weak self] in self?.keys?(.project(id)) ?? ItemRowKeys() }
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
        rebuildMachines(model.machines)
        needsLayout = true
    }

    // MARK: Chats rows, made as they come into view

    private static let chatStep = AgentsSideRowView.height + 2

    private func chatFrame(_ index: Int, top: CGFloat, width: CGFloat) -> NSRect {
        NSRect(x: 0, y: top + CGFloat(index) * Self.chatStep, width: width, height: AgentsSideRowView.height)
    }

    /// Makes the rows in view and those up to `margin` above and below. Rows once made stay until the list changes.
    private func fillChats(around margin: CGFloat, width: CGFloat) {
        guard let top = chatsTop, let count = model?.chats.count, count > 0 else { return }
        var wanted = 0..<count
        if let clip = enclosingScrollView?.contentView {
            let seen = convert(clip.bounds, from: clip)
            let first = Int(max(0, seen.minY - margin - top) / Self.chatStep), last = Int(max(0, seen.maxY + margin - top) / Self.chatStep)
            wanted = min(first, count)..<min(last + 1, count)
        }
        for index in wanted where chatViews[index] == nil { makeChatRow(index).frame = chatFrame(index, top: top, width: width) }
    }

    /// The row of a chat, made now when it isn't in view (the keyboard and menus go to any of them).
    private func chatRow(at index: Int) -> AgentsSideRowView {
        if let row = chatViews[index] { return row }
        if chatsTop == nil { layout(width: bounds.width) }
        if let row = chatViews[index] { return row }
        let row = makeChatRow(index)
        row.frame = chatFrame(index, top: chatsTop ?? 0, width: bounds.width)
        return row
    }

    private func makeChatRow(_ index: Int) -> AgentsSideRowView {
        let chat = model!.chats[index], key = chat.key
        let row = AgentsSideRowView(leading: .agent(chat.kind), title: chat.title, detail: AgentsSideRowView.ago(chat.at),
                                    badge: chat.needsYou ? 1 : 0, isSelected: chat.isSelected,
                                    identifier: "aere.agents.chat.\(index)")
        row.isNaming = chat.isNaming
        row.writesTitle = renamed.contains(key) && !chat.isNaming
        row.onSelect = { [weak self] in self?.onOpenChat?(chat) }
        row.menuProvider = { [weak self, weak row] in
            guard let row else { return nil }
            return self?.chatMenu?(chat, row)
        }
        row.keysProvider = { [weak self] in self?.keys?(.chat(key)) ?? ItemRowKeys() }
        row.onRenameEnd = { [weak self] in
            guard let self, let waiting = self.waiting else { return }
            self.apply(waiting)
        }
        addSubview(row)
        chatViews[index] = row
        return row
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil)
        guard window != nil, let clip = enclosingScrollView?.contentView else { return }
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: clip)
    }

    @objc private func scrolled(_ note: Notification) {
        guard model?.side == .agents, let clip = note.object as? NSView else { return }
        fillChats(around: clip.bounds.height, width: bounds.width)
    }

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
        for view in [newChatRow, projectsLabel, newProjectButton, chatsLabel] as [NSView] { view.isHidden = !agents }
        projectsEmpty.isHidden = !agents || !model.projects.isEmpty
        chatsEmpty.isHidden = !agents || !model.chats.isEmpty
        guard agents else {
            preferredHeight = y
            return y
        }
        newChatRow.frame = NSRect(x: 0, y: y, width: width, height: AgentsSideRowView.height)
        y += AgentsSideRowView.height + 12
        projectsLabel.frame = NSRect(x: 4, y: y + 5, width: width - 40, height: 14)
        projectsLabel.isHidden = thisMacHeading != nil
        thisMacHeading?.frame = NSRect(x: 0, y: y - 1, width: width - 30, height: MachineHeadingView.height)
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
                // (PR 97 review) The open project is its row only (stamp, name, count, ···): its threads, folder
                // line and + are in the threads panel beside its coordinator chat.
                y += 4
            }
        }
        if let archivedRow {
            archivedRow.frame = NSRect(x: 0, y: y, width: width, height: AgentsSideRowView.height)
            y += AgentsSideRowView.height + 2
        }
        for (heading, rows) in machineViews {
            y += 12
            heading.frame = NSRect(x: 0, y: y, width: width, height: MachineHeadingView.height)
            y += MachineHeadingView.height + 2
            for row in rows {
                row.frame = NSRect(x: 0, y: y, width: width, height: AgentsSideRowView.height)
                y += AgentsSideRowView.height + 2
            }
        }
        y += 12
        chatsLabel.frame = NSRect(x: 4, y: y + 5, width: width - 8, height: 14)
        y += 26
        if model.chats.isEmpty {
            chatsEmpty.frame = NSRect(x: 4, y: y, width: width - 8, height: 16)
            y += 22
        }
        chatsTop = y
        for (index, row) in chatViews { row.frame = chatFrame(index, top: y, width: width) }
        y += CGFloat(model.chats.count) * Self.chatStep
        preferredHeight = y
        fillChats(around: 8 * Self.chatStep, width: width)
        return y
    }

    override func layout() {
        super.layout()
        layout(width: bounds.width)
    }

    // MARK: Actions

    @objc private func newProjectPressed() { onNewProject?() }
}

// MARK: - Another Mac's heading

/// (Your Machines) A machine's picture and name, with a green dot at the picture while it is connected and in words what is wrong when
/// it isn't. Pressing it does what helps; its + starts something there.
final class MachineHeadingView: FlippedDrawnView {
    let machine: UUID
    var onPress: (() -> Void)?
    var onPlus: ((NSView) -> Void)?
    var menuProvider: (() -> NSMenu?)?
    private let icon: RemoteMachineIconView
    private let label: NSTextField
    private let status: NSTextField
    let plusButton: ScribbleIconButton
    private let isThisMac: Bool
    static let height: CGFloat = 27

    init(_ group: ProjectSectionModel.MachineGroup, identifier: String, isThisMac: Bool = false) {
        machine = group.id
        self.isThisMac = isThisMac
        icon = RemoteMachineIconView(group.kind, width: 24)
        icon.isOn = group.isOn
        icon.alphaValue = isThisMac || group.isOn ? 1 : 0.55
        label = ScribbleLabels.body(group.name, size: 12.5, swatch: .ink, weight: .bold)
        status = ScribbleLabels.body(group.status, size: 11)
        plusButton = ScribbleIconButton(glyph: .plus, identifier: identifier + ".plus", label: "New on \(group.name)")
        super.init(frame: NSRect(x: 0, y: 0, width: 200, height: Self.height))
        label.lineBreakMode = .byTruncatingTail
        status.alignment = .right
        status.lineBreakMode = .byTruncatingTail
        plusButton.isHidden = !group.hasPlus
        plusButton.toolTip = "New chat or project on \(group.name)"
        plusButton.target = self
        plusButton.action = #selector(plusPressed)
        [icon, label, status, plusButton].forEach(addSubview)
        ScribbleLabels.identify(self, identifier, label: group.name)
        setAccessibilityElement(true)
        setAccessibilityRole(isThisMac ? .staticText : .button)
        guard !isThisMac else { return }
        setAccessibilityValue(group.isOn ? "connected" : group.status)
        toolTip = group.isOn ? "\(group.name) is connected" : "\(group.name): \(group.status)"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func plusPressed() { onPlus?(plusButton) }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, frame.contains(point) else { return nil }
        return !plusButton.isHidden && plusButton.frame.contains(convert(point, from: superview)) ? plusButton : self
    }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() } }
    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }
    override func accessibilityPerformPress() -> Bool { onPress?(); return true }
    override func accessibilityPerformShowMenu() -> Bool {
        guard let menu = menuProvider?() else { return false }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY), in: self)
        return true
    }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 5, y: (bounds.height - 21) / 2, width: 24, height: 21)
        let right = bounds.width - (plusButton.isHidden ? 8 : 32), room = max(0, right - 36)
        let name = min(ceil(label.attributedStringValue.size().width) + 4, status.stringValue.isEmpty ? room : room * 0.6)
        label.frame = NSRect(x: 36, y: (bounds.height - 17) / 2, width: name, height: 17)
        status.frame = NSRect(x: 36 + name + 6, y: (bounds.height - 15) / 2, width: max(0, room - name - 6), height: 15)
        plusButton.frame = NSRect(x: bounds.width - 28, y: (bounds.height - 26) / 2, width: 26, height: 26)
    }
}

// MARK: - A thread's row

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
        // Cue: this tab is one the thread's agent opened.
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

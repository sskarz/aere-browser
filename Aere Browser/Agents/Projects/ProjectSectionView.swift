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
//    CHATS
//    (logo) Why is the build slow?        5m
//
//  (Your Machines) With other machines connected each one has a heading, this Mac too, and a line down what is on it:
//
//    (book) MacBook Pro ⌄                   +
//     | (stamp) aere-browser          (1)
//     | (logo) Why is the build slow?     5m    the four chats used last, the others behind "Show more"
//     | ⌄ Show 12 more
//    (mini) Mac mini ›            asleep   (1)  folded: a press on the name shows what is on it
//
//  Identifiers (tests): the section `aere.project`, "+ New chat" `aere.agents.newChat`, + by Projects
//  `aere.agents.newProject`, project rows `aere.agents.project.<n>` (value "open" / "<n> need you"), the open project's
//  ··· `aere.project.menu`, "Archived" `aere.agents.archived`, chat rows `aere.agents.chat.<n>`;
//  machines `aere.agents.thisMac` and `aere.agents.machine.<n>`, with `.plus`, `.more`, `.project.<n>` and `.chat.<n>` after it.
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
    /// (Your Machines) What is wrong with another machine was pressed, or its name with nothing under it.
    var onMachine: ((UUID) -> Void)?
    /// A machine's name (`MachineFolds.thisMac`: this one's), and its "Show more" or "Show less".
    var onFold: ((UUID) -> Void)?
    var onShowMore: ((UUID) -> Void)?
    /// A project of another machine: machine, then project.
    var machineMenu: ((UUID) -> NSMenu?)?
    var onOpenRemoteProject: ((UUID, UUID) -> Void)?
    var remoteProjectMenu: ((UUID, UUID) -> NSMenu?)?
    var onOpenRemoteChat: ((UUID, UUID) -> Void)?
    /// The + of a machine's heading: what can be started there, under the button.
    var onMachinePlus: ((UUID, NSView) -> Void)?
    var onMachineTerminal: ((UUID) -> Void)?
    var onMachineScreen: ((UUID) -> Void)?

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
    /// The chats' rows there are, by machine (`MachineFolds.thisMac`: this one) and place in the model: only those in view and a few
    /// around them, since every chat is listed however old (`fillChats`).
    private var chatViews: [UUID: [Int: AgentsSideRowView]] = [:]
    var chatRows: [AgentsSideRowView] { chatRows(on: MachineFolds.thisMac) }
    /// Where a machine's first chat stands (nil: not laid out since the rows were made anew).
    private var chatsTops: [UUID: CGFloat] = [:]
    private(set) var archivedRow: AgentsSideRowView?
    /// (Your Machines) For each other Mac: its heading, and the rows of its projects.
    private var machineLists: [(heading: MachineHeadingView, projects: [AgentsSideRowView])] = []
    /// The same with the rows of its chats that are made (tests).
    var machineViews: [(heading: MachineHeadingView, rows: [AgentsSideRowView])] { machineLists.map { ($0.heading, $0.projects + chatRows(on: $0.heading.machine)) } }
    /// "Show more" and "Show less", by machine.
    private(set) var moreRows: [UUID: AgentsSideRowView] = [:]
    /// The line beside each row that stands under a machine.
    private(set) var lines: [ObjectIdentifier: MachineLineView] = [:]
    /// Where the rows are that come and go together, as last laid out.
    private var parts: [MachinePart: NSRect] = [:]
    private let curtain = MachineCurtain()
    private var turning: InkSettle?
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
    /// `sameSpace`: it is still the same Space's (then the switch slides to another side).
    func apply(_ model: ProjectSectionModel?, settles: Bool = false, sameSpace: Bool = true) {
        let moves = settles && model?.side == self.model?.side
        waiting = nil
        guard model != self.model else { return }
        if let model, model.side == self.model?.side, chatRows.contains(where: \.isRenaming) {
            waiting = model
            return
        }
        let rebuildsRows = model?.threads != self.model?.threads
            || model?.side != self.model?.side || model?.projects != self.model?.projects || model?.chats != self.model?.chats
            || model?.finished != self.model?.finished || model?.archivedCount != self.model?.archivedCount
            || model?.machines != self.model?.machines || model?.isThisMacFolded != self.model?.isThisMacFolded
            || model?.showsAllChats != self.model?.showsAllChats
        // The rows on screen are still the old model's: known by what they stood for in it.
        var before = moves && rebuildsRows ? places : []
        let earlier = before.isEmpty ? [] : self.model.map { Self.placeIDs($0) } ?? []
        if !moves { motion?.finish() }
        let headings = headings, chevrons = chevrons.mapValues(\.angle), earlierModel = self.model
        // The chats whose new names write themselves in.
        let was = Dictionary((self.model?.chats ?? []).map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        renamed = Set((model?.chats ?? []).filter { chat in was[chat.key].map { $0.isNaming != chat.isNaming || $0.title != chat.title } ?? false }.map(\.key))
        self.model = model
        isHidden = model == nil
        guard let model else {
            preferredHeight = 0
            return
        }
        sideSwitch.apply(side: model.side, attention: model.waitingCount, slides: sameSpace)
        answerCard.apply(model.side == .tabs ? model.attention : nil)
        let answers = !answerCard.isHidden
        // Chats out of view have no row: the same list as before is no change of places.
        let next = moves && rebuildsRows ? Self.placeIDs(model) : []
        // (The first machine beside this Mac, or none left: rows only go to other places.)
        let keepsParts = moves && (earlierModel?.isByMachine == model.isByMachine), will = Self.openParts(model)
        let cut = keepsParts && rebuildsRows && model.isByMachine
            ? MachineCurtain.gone(parts, will: will).reduce(0) { $0 + min($1.height, max(0, seen.minY - $1.minY)) } : 0
        cutAbove += cut
        if !keepsParts { curtain.finish() } else if rebuildsRows { curtain.begin(in: self, was: parts, will: will, seen: seen) }
        let rolls = moves && rebuildsRows && !curtain.moving.isEmpty
        if rolls { before.removeAll { curtain.covers($0.part) } }
        // (Where every chat stood, with a row or without: far ones come into sight as something above them closes.)
        let stood = rolls ? earlierModel.map(chatFrames) ?? [:] : [:], sight = seen
        let moving = moves && rebuildsRows ? InkPlaces(before.map { ($0.id, $0.view) }, in: self, next: next == earlier ? before.map(\.id) : next, earlier: motion,
                                                       moves: rolls) : nil
        if rebuildsRows { rebuild() }
        needsLayout = true
        if rebuildsRows, headings.values.contains(where: \.isHovering) {
            layout(width: bounds.width)
            for (id, heading) in self.headings { headings[id].map(heading.takeHover) }
        }
        guard moves, moving != nil || (model.side == .tabs && !answers && model.attention != nil) else { return }
        layout(width: bounds.width)
        if rolls {
            // (The rows are pictured: all of them have to be inside.)
            setFrameSize(NSSize(width: bounds.width, height: preferredHeight))
            layoutSubtreeIfNeeded()
            // What is in sight on the way: the chats that were, and those where the list will be.
            fillChats(around: 8 * Self.rowStep, width: bounds.width, seen: sight.offsetBy(dx: 0, dy: min(-cut, preferredHeight - sight.maxY)))
            for (machine, top) in chatsTops {
                for index in 0..<chatList(on: machine).count where chatViews[machine]?[index] == nil && stood[chatID(index, on: machine, in: model)]?.intersects(sight) == true {
                    standChat(index, makeChatRow(index, on: machine), on: machine, top: top, width: bounds.width)
                }
            }
            // (The new ones lay out what is in them before they are pictured.)
            layoutSubtreeIfNeeded()
            // (The list may still be on its way after the change before this one.)
            let away = enclosingScrollView?.documentView.map { InkSettle.place(of: $0).shift.dy } ?? 0
            curtain.settle(in: self, now: parts, seen: seen.offsetBy(dx: 0, dy: -away)) { [weak self] in self?.views(of: $0) ?? [] }
        }
        if let moving {
            motion = moving.settle(places.filter { !rolls || !curtain.covers($0.part) }.map { ($0.id, $0.view) }, known: stood, lifted: rolls ? 0 : cut,
                                   way: rolls ? { [curtain] in curtain.way(from: $0, to: $1) } : nil)
        }
        turnChevrons(from: chevrons)
        if !answers, !answerCard.isHidden, let run = InkSettle(in: self) {
            run.arrive(answerCard, from: CGVector(dx: 0, dy: -InkSettle.T.rise))
            run.start()
        }
    }

    private var motion: InkSettle?
    /// How much went out of the list above what is in sight.
    private var cutAbove: CGFloat = 0
    /// (Rows are made when they come in view, so it holds until the next change.)
    private var renamed: Set<String> = []

    /// How far the list has to go back so that what is in sight stays there (once: then it is taken).
    func takeCutAbove() -> CGFloat {
        defer { cutAbove = 0 }
        return cutAbove
    }

    /// What the Agents side lists, by what it stands for. `part`: what of a machine it comes and goes with.
    private var places: [(id: AnyHashable, view: NSView, part: MachinePart?)] {
        guard let model, model.side == .agents else { return [] }
        var places: [(id: AnyHashable, view: NSView, part: MachinePart?)] = []
        func add(_ id: AnyHashable, _ row: AgentsSideRowView, _ part: MachinePart) {
            places.append((id, row, model.isByMachine ? part : nil))
            if let line = lines[ObjectIdentifier(row)] { places.append((["line", id] as [AnyHashable], line, part)) }
        }
        let own = MachineFolds.thisMac
        if let thisMacHeading { places.append(("thisMac", thisMacHeading, nil)) }
        for (project, row) in zip(model.shownProjects, projectRows) { add(project.id, row, .body(own)) }
        if let archivedRow { add("archived", archivedRow, .body(own)) }
        for (machine, views) in zip(model.machines, machineLists) {
            places.append(("machine \(machine.id)", views.heading, nil))
            for (project, row) in zip(machine.shownProjects, views.projects) { add("machine \(machine.id) \(project.id)", row, .body(machine.id)) }
        }
        for (machine, row) in moreRows { add("more \(machine)", row, .body(machine)) }
        if !model.isByMachine { places.append(("chats", chatsLabel, nil)) }
        for id in [own] + model.machines.map(\.id) {
            for (index, row) in (chatViews[id] ?? [:]).sorted(by: { $0.key < $1.key }) {
                add(chatID(index, on: id, in: model), row, index < ProjectSectionModel.fewChats ? .body(id) : .rest(id))
            }
        }
        return places
    }

    private func chatID(_ index: Int, on machine: UUID, in model: ProjectSectionModel) -> AnyHashable {
        model.machines.first { $0.id == machine }.map { "machine \(machine) chat \($0.chats[index].id)" } ?? "chat \(model.chats[index].key)"
    }

    /// Where the chats of `model` stand, as last laid out for it, and their pieces of the line.
    private func chatFrames(_ model: ProjectSectionModel) -> [AnyHashable: NSRect] {
        var frames: [AnyHashable: NSRect] = [:]
        for (machine, top) in chatsTops {
            let group = model.machines.first { $0.id == machine }, count = group?.shownChats.count ?? model.shownChatCount
            let hasRowsAbove = group.map { !$0.shownProjects.isEmpty } ?? (!model.shownProjects.isEmpty || model.showsArchived)
            for index in 0..<count {
                let id = chatID(index, on: machine, in: model), y = top + CGFloat(index) * Self.rowStep
                frames[id] = NSRect(x: MachineLineView.indent, y: y, width: bounds.width - MachineLineView.indent, height: AgentsSideRowView.height)
                let gap = index == 0 && hasRowsAbove ? Self.partGap : 0
                frames[["line", id] as [AnyHashable]] = NSRect(x: 0, y: y - gap, width: MachineLineView.indent, height: Self.rowStep + gap)
            }
        }
        return frames
    }

    private static func placeIDs(_ model: ProjectSectionModel) -> [AnyHashable] {
        guard model.side == .agents else { return [] }
        var ids: [AnyHashable] = []
        func add(_ id: AnyHashable) {
            ids.append(id)
            if model.isByMachine { ids.append(["line", id] as [AnyHashable]) }
        }
        if model.isByMachine { ids.append("thisMac") }
        for project in model.shownProjects { add(project.id) }
        if model.showsArchived { add("archived") }
        for machine in model.machines {
            ids.append("machine \(machine.id)")
            for project in machine.shownProjects { add("machine \(machine.id) \(project.id)") }
            for chat in machine.shownChats { add("machine \(machine.id) chat \(chat.id)") }
            if machine.hasMore { add("more \(machine.id)") }
        }
        if model.hasMoreChats { add("more \(MachineFolds.thisMac)") }
        if !model.isByMachine { ids.append("chats") }
        for chat in model.chats.prefix(model.shownChatCount) { add("chat \(chat.key)") }
        return ids
    }

    // MARK: Folding

    /// The parts that have rows, before they are laid out.
    private static func openParts(_ model: ProjectSectionModel) -> Set<MachinePart> {
        guard model.side == .agents, model.isByMachine else { return [] }
        var parts: Set<MachinePart> = []
        let own = MachineFolds.thisMac
        if !model.shownProjects.isEmpty || model.showsArchived || model.shownChatCount > 0 { parts.insert(.body(own)) }
        if model.shownChatCount > ProjectSectionModel.fewChats { parts.insert(.rest(own)) }
        for machine in model.machines {
            if !machine.isEmpty, !machine.isFolded { parts.insert(.body(machine.id)) }
            if machine.shownChats.count > ProjectSectionModel.fewChats { parts.insert(.rest(machine.id)) }
        }
        return parts
    }

    /// The rows of a part, with their lines.
    private func views(of part: MachinePart) -> [NSView] {
        places.filter { $0.part == part || ($0.part?.machine == part.machine && part == .body(part.machine)) }.map(\.view)
    }

    /// What of the section is in sight.
    private var seen: NSRect { enclosingScrollView.map { convert($0.contentView.bounds, from: $0.contentView) } ?? bounds }

    private var headings: [UUID: MachineHeadingView] {
        var headings = machineLists.reduce(into: [UUID: MachineHeadingView]()) { $0[$1.heading.machine] = $1.heading }
        headings[MachineFolds.thisMac] = thisMacHeading
        return headings
    }

    private var chevrons: [MachinePart: InkChevronView] {
        var chevrons: [MachinePart: InkChevronView] = [:]
        for (id, heading) in headings { chevrons[.body(id)] = heading.chevron }
        for (id, row) in moreRows { chevrons[.rest(id)] = row.chevron }
        return chevrons
    }

    private func turnChevrons(from angles: [MachinePart: CGFloat]) {
        guard !angles.isEmpty, let run = InkSettle(in: self) else { return }
        for (part, chevron) in chevrons { angles[part].map { chevron.turn(from: $0, in: run) } }
        turning?.finish()
        turning = run
        run.start()
    }

    // MARK: Rows by what they are (menus and keys)

    /// The projects and chats with a row, from top to bottom.
    var targets: [SidebarMenuTarget] {
        guard let model, model.side == .agents, !isHiddenOrHasHiddenAncestor else { return [] }
        return model.shownProjects.map { .project($0.id) } + model.chats.prefix(model.shownChatCount).map { .chat($0.key) } + (model.hasMoreChats ? [.moreChats] : [])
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
        case .chat(let key): row = model?.chats.prefix(model?.shownChatCount ?? 0).firstIndex { $0.key == key }.map(chatRow(at:))
        case .moreChats: row = moreRows[MachineFolds.thisMac]
        case .item, .space, .extensionAction: row = nil
        }
        return row
    }

    func machineRow(_ id: UUID) -> NSView? { machineLists.first { $0.heading.machine == id }?.heading }

    func remoteProjectRow(_ project: UUID, on machine: UUID) -> NSView? {
        guard let group = model?.machines.first(where: { $0.id == machine }), let index = group.projects.firstIndex(where: { $0.id == project }),
              let rows = machineLists.first(where: { $0.heading.machine == machine })?.projects, rows.indices.contains(index) else { return nil }
        return rows[index]
    }

    private func rebuildMachines(_ machines: [ProjectSectionModel.MachineGroup]) {
        thisMacHeading?.removeFromSuperview()
        thisMacHeading = nil
        guard let model, !machines.isEmpty else { return }
        // (Your Machines) With others under it, the first list says whose it is. Its + is the one that is there always.
        let thisMac = MachineFolds.thisMac
        let own = MachineHeadingView(.init(id: thisMac, name: model.thisMac, isOn: false, status: "", kind: model.thisMacKind, projects: [], isFolded: model.isThisMacFolded),
                                     identifier: "aere.agents.thisMac", isThisMac: true,
                                     folds: !model.projects.isEmpty || model.archivedCount > 0 || !model.chats.isEmpty, badge: model.isThisMacFolded ? model.hiddenNeeds : 0)
        own.onFold = { [weak self] in self?.onFold?(thisMac) }
        addSubview(own, positioned: .below, relativeTo: newProjectButton)
        thisMacHeading = own
        if model.hasMoreChats {
            addMoreRow(thisMac, hidden: model.chats.count - model.shownChatCount, needsYou: model.hiddenNeeds, isOn: true, identifier: "aere.agents.thisMac.more")
        }
        for (index, machine) in machines.enumerated() {
            let id = machine.id, heading = MachineHeadingView(machine, identifier: "aere.agents.machine.\(index)", folds: !machine.isEmpty, badge: machine.isFolded ? machine.hiddenNeeds : 0)
            heading.onPlus = { [weak self] button in self?.onMachinePlus?(id, button) }
            heading.onTerminal = { [weak self] in self?.onMachineTerminal?(id) }
            heading.onScreen = { [weak self] in self?.onMachineScreen?(id) }
            heading.onPress = { [weak self] in self?.onMachine?(id) }
            heading.onFold = { [weak self] in self?.onFold?(id) }
            heading.menuProvider = { [weak self] in self?.machineMenu?(id) }
            addSubview(heading)
            let rows = machine.shownProjects.enumerated().map { number, project in
                let row = AgentsSideRowView(leading: .icon(project.icon), title: project.name, badge: project.needsYou, isSelected: project.isOpen,
                                            faded: !machine.isOn, identifier: "aere.agents.machine.\(index).project.\(number)")
                let key = project.id
                row.onSelect = { [weak self] in self?.onOpenRemoteProject?(id, key) }
                row.menuProvider = { [weak self] in self?.remoteProjectMenu?(id, key) }
                addRow(row, seed: key.uuidString, isOn: machine.isOn)
                return row
            }
            machineLists.append((heading, rows))
            if machine.hasMore {
                addMoreRow(id, hidden: machine.chats.count - machine.shownChats.count, needsYou: machine.hiddenNeeds, isOn: machine.isOn,
                           identifier: "aere.agents.machine.\(index).more")
            }
        }
    }

    /// Adds a row, with its piece of the line when machines are listed.
    private func addRow(_ row: AgentsSideRowView, seed: String, isOn: Bool = true) {
        addSubview(row)
        guard model?.isByMachine == true else { return }
        let line = MachineLineView(seed: AereTheme.seed(for: seed), isDashed: !isOn)
        addSubview(line)
        lines[ObjectIdentifier(row)] = line
    }

    private func addMoreRow(_ machine: UUID, hidden: Int, needsYou: Int, isOn: Bool, identifier: String) {
        let row = AgentsSideRowView(leading: .more(isOpen: hidden == 0), title: hidden == 0 ? "Show less" : "Show \(hidden) more", badge: needsYou, faded: true,
                                    identifier: identifier)
        row.onSelect = { [weak self] in self?.onShowMore?(machine) }
        addRow(row, seed: machine.uuidString, isOn: isOn)
        moreRows[machine] = row
    }

    private func rebuild() {
        for (heading, rows) in machineLists { ([heading] + rows as [NSView]).forEach { $0.removeFromSuperview() } }
        machineLists = []
        thisMacHeading?.removeFromSuperview()
        thisMacHeading = nil
        (projectRows + chatViews.values.flatMap(\.values) + moreRows.values).forEach { $0.removeFromSuperview() }
        lines.values.forEach { $0.removeFromSuperview() }
        (moreRows, lines, parts) = ([:], [:], [:])
        archivedRow?.removeFromSuperview()
        archivedRow = nil
        projectRows = []
        (chatViews, chatsTops) = ([:], [:])
        // (Flip side) The Tabs side lists no threads: they live on the Agents side.
        guard let model, model.side == .agents else {
            needsLayout = true
            return
        }
        for (index, project) in model.shownProjects.enumerated() {
            let row = AgentsSideRowView(leading: .icon(project.icon), title: project.name, badge: project.needsYou,
                                        isSelected: project.isOpen,
                                        showsMore: project.isOpen, identifier: "aere.agents.project.\(index)")
            let id = project.id
            row.onSelect = { [weak self] in self?.onOpenProject?(id) }
            row.menuProvider = { [weak self] in self?.projectMenu?(id) }
            row.keysProvider = { [weak self] in self?.keys?(.project(id)) ?? ItemRowKeys() }
            row.onMore = { [weak self] button in self?.onProjectMore?(id, button) }
            addRow(row, seed: id.uuidString)
            projectRows.append(row)
        }
        if model.showsArchived {
            let row = AgentsSideRowView(leading: .archive, title: "Archived", detail: String(model.archivedCount), faded: true,
                                        identifier: "aere.agents.archived")
            row.onSelect = { [weak self, weak row] in
                guard let row else { return }
                self?.onArchived?(row)
            }
            addRow(row, seed: "archived")
            archivedRow = row
        }
        rebuildMachines(model.machines)
        needsLayout = true
    }

    // MARK: Chats rows, made as they come into view

    /// From a row's top to the next one's.
    static let rowStep = AgentsSideRowView.height + 2
    /// Between a machine's projects and its chats.
    private static let partGap: CGFloat = 5

    /// Puts a row at `y`, and its piece of the line (`gap`: that starts so far above it). Returns where the next one goes.
    @discardableResult
    private func stand(_ row: AgentsSideRowView, at y: CGFloat, width: CGFloat, gap: CGFloat = 0, isLast: Bool = false) -> CGFloat {
        let line = lines[ObjectIdentifier(row)], inset = line == nil ? 0 : MachineLineView.indent
        row.frame = NSRect(x: inset, y: y, width: width - inset, height: AgentsSideRowView.height)
        line?.stand(at: y, gap: gap, isLast: isLast)
        return y + Self.rowStep
    }

    private func chatRows(on machine: UUID) -> [AgentsSideRowView] { (chatViews[machine] ?? [:]).sorted { $0.key < $1.key }.map(\.value) }

    /// How many chats of a machine are listed, and whether something stands over them under its name.
    private func chatList(on machine: UUID) -> (count: Int, hasRowsAbove: Bool) {
        guard let model else { return (0, false) }
        if machine == MachineFolds.thisMac { return (model.shownChatCount, !projectRows.isEmpty || archivedRow != nil) }
        return model.machines.first { $0.id == machine }.map { ($0.shownChats.count, !$0.shownProjects.isEmpty) } ?? (0, false)
    }

    private func standChat(_ index: Int, _ row: AgentsSideRowView, on machine: UUID, top: CGFloat, width: CGFloat) {
        let list = chatList(on: machine)
        stand(row, at: top + CGFloat(index) * Self.rowStep, width: width, gap: index == 0 && list.hasRowsAbove ? Self.partGap : 0,
              isLast: index == list.count - 1 && moreRows[machine] == nil)
    }

    /// Notes where a machine's chats start, and puts those there are in their places. Returns where they end.
    private func standChats(on machine: UUID, at top: CGFloat, width: CGFloat) -> CGFloat {
        chatsTops[machine] = top
        for (index, row) in chatViews[machine] ?? [:] { standChat(index, row, on: machine, top: top, width: width) }
        return top + CGFloat(chatList(on: machine).count) * Self.rowStep
    }

    /// Makes the rows in view and those up to `margin` above and below. Rows once made stay until the list changes.
    private func fillChats(around margin: CGFloat, width: CGFloat, seen sight: NSRect? = nil) {
        let seen = sight ?? enclosingScrollView.map { convert($0.contentView.bounds, from: $0.contentView) }
        for (machine, top) in chatsTops {
            let count = chatList(on: machine).count
            var wanted = 0..<count
            if let seen {
                guard seen.maxY + margin >= top else { continue }
                let first = Int(max(0, seen.minY - margin - top) / Self.rowStep), last = Int(max(0, seen.maxY + margin - top) / Self.rowStep)
                wanted = min(first, count)..<min(last + 1, count)
            }
            for index in wanted where chatViews[machine]?[index] == nil { standChat(index, makeChatRow(index, on: machine), on: machine, top: top, width: width) }
        }
    }

    /// The row of a chat of this Mac, made now when it isn't in view (the keyboard and menus go to any of them).
    private func chatRow(at index: Int) -> AgentsSideRowView {
        let own = MachineFolds.thisMac
        if let row = chatViews[own]?[index] { return row }
        if chatsTops[own] == nil { layout(width: bounds.width) }
        if let row = chatViews[own]?[index] { return row }
        let row = makeChatRow(index, on: own)
        standChat(index, row, on: own, top: chatsTops[own] ?? 0, width: bounds.width)
        return row
    }

    private func makeChatRow(_ index: Int, on machine: UUID) -> AgentsSideRowView {
        let row = machine == MachineFolds.thisMac ? makeOwnChatRow(index) : makeRemoteChatRow(index, on: machine)
        chatViews[machine, default: [:]][index] = row
        return row
    }

    private func makeRemoteChatRow(_ index: Int, on id: UUID) -> AgentsSideRowView {
        let number = model!.machines.firstIndex { $0.id == id }!, machine = model!.machines[number], chat = machine.chats[index], key = chat.id
        let row = AgentsSideRowView(leading: .logo(chat.agent), title: chat.title, detail: chat.at.map { AgentsSideRowView.ago($0) }, badge: chat.needsYou ? 1 : 0,
                                    isSelected: chat.isOpen, faded: !machine.isOn, identifier: "aere.agents.machine.\(number).chat.\(index)")
        row.onSelect = { [weak self] in self?.onOpenRemoteChat?(id, key) }
        addRow(row, seed: key.uuidString, isOn: machine.isOn)
        return row
    }

    private func makeOwnChatRow(_ index: Int) -> AgentsSideRowView {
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
        addRow(row, seed: key)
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
        // (What opens is pictured only as far as it was in sight.)
        if curtain.opensPastView {
            curtain.finish()
            motion?.finish()
        }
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
        for view in [newChatRow, newProjectButton] as [NSView] { view.isHidden = !agents }
        let lists = agents && !model.isByMachine
        for view in [projectsLabel, chatsLabel] { view.isHidden = !lists }
        projectsEmpty.isHidden = !lists || !model.projects.isEmpty || archivedRow != nil
        chatsEmpty.isHidden = !lists || !model.chats.isEmpty
        guard agents else {
            preferredHeight = y
            return y
        }
        newChatRow.frame = NSRect(x: 0, y: y, width: width, height: AgentsSideRowView.height)
        y += AgentsSideRowView.height + 12
        projectsLabel.frame = NSRect(x: 4, y: y + 5, width: width - 40, height: 14)
        thisMacHeading?.frame = NSRect(x: 0, y: y - 1, width: width - 30, height: MachineHeadingView.height)
        newProjectButton.frame = NSRect(x: width - 28, y: y - 1, width: 26, height: 26)
        y += 26
        parts = [:]
        let own = MachineFolds.thisMac, top = y
        if !projectsEmpty.isHidden {
            projectsEmpty.frame = NSRect(x: 4, y: y, width: width - 8, height: 16)
            y += 22
        }
        let endsHere = model.shownChatCount == 0
        for (index, row) in projectRows.enumerated() {
            y = stand(row, at: y, width: width, isLast: endsHere && archivedRow == nil && index == projectRows.count - 1)
            if !model.isByMachine, index < model.projects.count, model.projects[index].isOpen {
                // (PR 97 review) The open project is its row only (stamp, name, count, ···): its threads, folder
                // line and + are in the threads panel beside its coordinator chat.
                y += 4
            }
        }
        if let archivedRow { y = stand(archivedRow, at: y, width: width, isLast: endsHere) }
        if model.isByMachine {
            if y > top, !endsHere { y += Self.partGap }
        } else {
            y += 12
            chatsLabel.frame = NSRect(x: 4, y: y + 5, width: width - 8, height: 14)
            y += 26
            if model.chats.isEmpty {
                chatsEmpty.frame = NSRect(x: 4, y: y, width: width - 8, height: 16)
                y += 22
            }
        }
        y = standChats(on: own, at: y, width: width)
        if model.isByMachine { y = endPart(own, top: top, y, chats: model.shownChatCount, width: width) }
        for (machine, (heading, projects)) in zip(model.machines, machineLists) {
            y += 12
            heading.frame = NSRect(x: 0, y: y, width: width, height: MachineHeadingView.height)
            y += MachineHeadingView.height + 2
            let top = y, endsHere = machine.shownChats.isEmpty
            for (index, row) in projects.enumerated() { y = stand(row, at: y, width: width, isLast: endsHere && index == projects.count - 1) }
            if !projects.isEmpty, !endsHere { y += Self.partGap }
            y = standChats(on: machine.id, at: y, width: width)
            y = endPart(machine.id, top: top, y, chats: machine.shownChats.count, width: width)
        }
        preferredHeight = y
        fillChats(around: 8 * Self.rowStep, width: width)
        return y
    }

    /// Under a machine's last chat at `y`: its "Show more", and where its rows are (from `top` on). Returns where they end.
    private func endPart(_ machine: UUID, top: CGFloat, _ y: CGFloat, chats: Int, width: CGFloat) -> CGFloat {
        let more = chats - ProjectSectionModel.fewChats
        if more > 0 {
            let height = CGFloat(more) * Self.rowStep
            parts[.rest(machine)] = NSRect(x: 0, y: y - height, width: width, height: height)
        }
        let end = moreRows[machine].map { stand($0, at: y, width: width, isLast: true) } ?? y
        if end > top { parts[.body(machine)] = NSRect(x: 0, y: top, width: width, height: end - top) }
        return end
    }

    override func layout() {
        super.layout()
        layout(width: bounds.width)
    }

    /// From top to bottom: rows are made as they come into view, so they were added in another order.
    override func accessibilityChildren() -> [Any]? {
        let children = (super.accessibilityChildren() ?? []).map { (child: $0, frame: ($0 as? NSAccessibilityProtocol)?.accessibilityFrame() ?? .zero) }
            .sorted { $0.frame.midY > $1.frame.midY }
        // What stands beside each other (a name and its +) isn't level to the half point.
        var line = 0, top = children.first?.frame.midY ?? 0
        return children.map { child, frame in
            if top - frame.midY > 4 { (line, top) = (line + 1, frame.midY) }
            return (child: child, line: line, x: frame.minX)
        }.sorted { ($0.line, $0.x) < ($1.line, $1.x) }.map(\.child)
    }

    // MARK: Actions

    @objc private func newProjectPressed() { onNewProject?() }
}

// MARK: - Another Mac's heading

/// (Your Machines) A machine's picture and name, with a green dot at the picture while it is connected and in words what is wrong when
/// it isn't. Pressing its name folds what is on it away, or shows it; pressing what is wrong does what helps. Its + starts
/// something there.
final class MachineHeadingView: FlippedDrawnView {
    let machine: UUID
    /// What is wrong was pressed, or a name with nothing under it.
    var onPress: (() -> Void)?
    var onFold: (() -> Void)?
    var onPlus: ((NSView) -> Void)?
    var onTerminal: (() -> Void)?
    var onScreen: (() -> Void)?
    var menuProvider: (() -> NSMenu?)?
    private let icon: RemoteMachineIconView
    private let label: NSTextField
    private let status: NSTextField
    let plusButton: ScribbleIconButton
    let terminalButton: ScribbleIconButton
    let screenButton: ScribbleIconButton
    /// Its own page is the one that shows.
    private let isOpen: Bool
    /// While there is something to fold. It shows under the pointer, and always while the machine is folded.
    let chevron: InkChevronView?
    let isFolded: Bool
    /// What waits for the person in what is folded away.
    let badge: Int
    private let seed: Int
    var isHovering: Bool { hovering }
    private var hovering = false {
        didSet {
            guard hovering != oldValue else { return }
            needsDisplay = true
            showChevron()
        }
    }
    private var trackingArea: NSTrackingArea?
    static let height: CGFloat = 27

    init(_ group: ProjectSectionModel.MachineGroup, identifier: String, isThisMac: Bool = false, folds: Bool = false, badge: Int = 0) {
        machine = group.id
        isFolded = folds && group.isFolded
        self.badge = badge
        seed = AereTheme.seed(for: identifier)
        chevron = folds ? InkChevronView(isFolded ? .right : .down, seed: seed) : nil
        icon = RemoteMachineIconView(group.kind, width: 24)
        icon.isOn = group.isOn
        icon.alphaValue = isThisMac || group.isOn ? 1 : 0.55
        label = ScribbleLabels.body(group.name, size: 12.5, swatch: .ink, weight: .bold)
        status = ScribbleLabels.body(group.status, size: 11)
        plusButton = ScribbleIconButton(glyph: .plus, identifier: identifier + ".plus", label: "New on \(group.name)")
        terminalButton = ScribbleIconButton(glyph: .terminal, identifier: identifier + ".terminal", label: "Terminal on \(group.name)")
        screenButton = ScribbleIconButton(glyph: .screen, identifier: identifier + ".screen", label: "Screen of \(group.name)")
        isOpen = group.isOpen
        super.init(frame: NSRect(x: 0, y: 0, width: 200, height: Self.height))
        label.lineBreakMode = .byTruncatingTail
        status.alignment = .right
        status.lineBreakMode = .byTruncatingTail
        plusButton.isHidden = !group.hasPlus
        plusButton.toolTip = "New chat or project on \(group.name)"
        plusButton.target = self
        plusButton.action = #selector(plusPressed)
        terminalButton.isHidden = !group.hasTerminal
        terminalButton.toolTip = "Terminal on \(group.name)"
        terminalButton.target = self
        terminalButton.action = #selector(terminalPressed)
        screenButton.isHidden = !group.hasScreen
        screenButton.toolTip = "Screen of \(group.name)"
        screenButton.target = self
        screenButton.action = #selector(screenPressed)
        [icon, label, status, screenButton, terminalButton, plusButton].forEach(addSubview)
        if let chevron {
            chevron.alphaValue = isFolded ? 1 : 0
            addSubview(chevron)
        }
        ScribbleLabels.identify(self, identifier, label: group.name)
        setAccessibilityElement(true)
        setAccessibilityRole(isThisMac && !folds ? .staticText : .button)
        let state = isThisMac ? [] : [group.isOn ? "connected" : group.status]
        setAccessibilityValue((state + (folds ? [isFolded ? "collapsed" : "expanded"] : []) + (badge > 0 ? ["\(badge) need you"] : [])).joined(separator: ", "))
        guard !isThisMac else { return }
        toolTip = group.isOn ? "\(group.name) is connected" : "\(group.name): \(group.status)"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func plusPressed() { onPlus?(plusButton) }
    @objc private func terminalPressed() { onTerminal?() }
    @objc private func screenPressed() { onScreen?() }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, frame.contains(point) else { return nil }
        let inside = convert(point, from: superview)
        return buttons.first { !$0.isHidden && $0.frame.contains(inside) } ?? self
    }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else { return }
        let words = status.stringValue.isEmpty ? 0 : min(status.frame.width, ceil(status.attributedStringValue.size().width) + 8)
        if chevron == nil || (point.x >= status.frame.maxX - words && point.x < status.frame.maxX) { onPress?() } else { onFold?() }
    }
    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }
    override func accessibilityPerformPress() -> Bool {
        if chevron == nil { onPress?() } else { onFold?() }
        return true
    }
    override func accessibilityPerformShowMenu() -> Bool {
        guard let menu = menuProvider?() else { return false }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY), in: self)
        return true
    }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 5, y: (bounds.height - 21) / 2, width: 24, height: 21)
        let mark = chevron == nil ? 0 : InkChevronView.side + 2, right = badgeRight - (badge > 0 ? AgentsSideRowView.badgeWidth(badge) + 6 : 0)
        let room = max(0, right - 36 - mark)
        let name = min(ceil(label.attributedStringValue.size().width) + 4, status.stringValue.isEmpty ? room : room * 0.6)
        label.frame = NSRect(x: 36, y: (bounds.height - 17) / 2, width: name, height: 17)
        chevron?.frame = NSRect(x: 36 + name, y: (bounds.height - InkChevronView.side) / 2 + 1, width: InkChevronView.side, height: InkChevronView.side)
        status.frame = NSRect(x: 36 + name + mark + 6, y: (bounds.height - 15) / 2, width: max(0, room - name - 6), height: 15)
        plusButton.frame = NSRect(x: bounds.width - 28, y: (bounds.height - 26) / 2, width: 26, height: 26)
        terminalButton.frame = plusButton.frame.offsetBy(dx: plusButton.isHidden ? 0 : -26, dy: 0)
        screenButton.frame = terminalButton.frame.offsetBy(dx: terminalButton.isHidden ? 0 : -26, dy: 0)
    }

    /// Where its buttons begin.
    private var buttons: [ScribbleIconButton] { [plusButton, terminalButton, screenButton] }
    private var buttonsWidth: CGFloat { buttons.reduce(0) { $0 + ($1.isHidden ? 0 : 26) } }
    private var badgeRight: CGFloat { bounds.width - (buttonsWidth == 0 ? 8 : buttonsWidth + 6) }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        if isOpen || (hovering && chevron != nil) {
            let face = NSRect(x: 0, y: 0, width: bounds.width - (buttonsWidth == 0 ? 0 : buttonsWidth + 4), height: bounds.height).insetBy(dx: 1, dy: 0.5)
            AgentsSideRowView.drawFace(face, isSelected: isOpen, seed: seed, in: ctx, dark: dark)
        }
        AgentsSideRowView.drawBadge(badge, right: badgeRight, midY: bounds.midY, seed: seed, in: ctx, dark: dark)
    }

    // MARK: Under the pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea, trackingAreas.contains(trackingArea) { return }
        var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect]
        // (The first thing it says is then that the pointer left.)
        if pointerInside { options.insert(.assumeInside) }
        let area = NSTrackingArea(rect: bounds, options: options, owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    private var pointerInside = false
    override func mouseEntered(with event: NSEvent) { pointerInside = true; refreshHoverForCapture() }
    override func mouseExited(with event: NSEvent) { pointerInside = false; refreshHoverForCapture() }
    func refreshHoverForCapture() { hovering = pointerInside && !CaptureOverlayView.isPicking(in: window) }

    /// It stands where `old` stood, made anew under the pointer (a press folded it).
    func takeHover(from old: MachineHeadingView) {
        guard old.hovering, let window, bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) else { return }
        trackingArea.map(removeTrackingArea)
        trackingArea = nil
        pointerInside = true
        updateTrackingAreas()
        // (Without its fade: it was there.)
        chevron?.alphaValue = 1
        hovering = true
    }

    private func showChevron() {
        guard let chevron, !isFolded else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = InkSettle.T.fadeIn
            chevron.animator().alphaValue = hovering ? 1 : 0
        }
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
            updateCloseVisibility()
            needsDisplay = true
        }
    }
    private var isFocused = false {
        didSet {
            guard isFocused != oldValue else { return }
            updateCloseVisibility()
            needsDisplay = true
        }
    }
    private var showsKeyboardFocus = false {
        didSet {
            guard showsKeyboardFocus != oldValue else { return }
            needsDisplay = true
        }
    }
    private var trackingArea: NSTrackingArea?

    /// `closes` false: no × (when a row only displays a page).
    private let closes: Bool
    /// `showsCloseAlways`: keep × visible without waiting for hover (used in the desk's "Pages it opened" list).
    private let showsCloseAlways: Bool

    private func updateCloseVisibility() {
        closeButton.isHidden = !closes || !(showsCloseAlways || hovering || isFocused || tab.isSelected)
    }

    init(tab: ProjectSectionModel.Tab, identifier: String? = nil, closes: Bool = true, showsCloseAlways: Bool = false) {
        self.tab = tab
        self.closes = closes
        self.showsCloseAlways = showsCloseAlways
        closeButton = ScribbleIconButton(glyph: .close, identifier: "aere.project.tabClose.\(tab.id.uuidString)", label: "Close Tab")
        super.init(frame: NSRect(x: 0, y: 0, width: 200, height: ProjectSectionView.tabHeight))
        titleLabel.stringValue = tab.title
        closeButton.lineWidth = 1.3
        closeButton.target = self
        closeButton.action = #selector(closePressed)
        updateCloseVisibility()
        [titleLabel, closeButton].forEach(addSubview)
        ScribbleLabels.identify(self, identifier ?? "aere.project.tab.\(tab.id.uuidString)", label: tab.title)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityValue(tab.isSelected ? "selected" : "")
        if closes {
            setAccessibilityCustomActions([
                NSAccessibilityCustomAction(name: "Close Tab") { [weak self] in
                    self?.onClose?()
                    return true
                }
            ])
        }
        toolTip = tab.title
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var acceptsFirstResponder: Bool { closes }
    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            isFocused = true
            let byKeyboard = NSApp.currentEvent.map { $0.type == .keyDown && !$0.modifierFlags.contains(.command) } ?? false
            showsKeyboardFocus = byKeyboard
        }
        return ok
    }
    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok {
            isFocused = false
            showsKeyboardFocus = false
        }
        return ok
    }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76, 49:  // Return, Enter, Space
            onSelect?()
        case 51, 117 where closes:  // Delete, Forward Delete
            onClose?()
        default:
            super.keyDown(with: event)
        }
    }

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
        if tab.isSelected || hovering || showsKeyboardFocus {
            let face = bounds.insetBy(dx: 1, dy: 1)
            let path = ScribblePen.roughRoundedRect(face, radius: 8, seed: seed, wobble: 0.5, outline: false).cgPath
            if tab.isSelected || hovering {
                ctx.addPath(path)
                ctx.setFillColor((tab.isSelected ? AereTheme.Swatch.card : AereTheme.Swatch.paper).cgColor(dark: dark))
                ctx.fillPath()
            }
            if showsKeyboardFocus {
                ScribbleFlat.stroke(ctx, ScribblePen.roughRoundedRect(face, radius: 8, seed: seed, wobble: 0.5, outline: true).cgPath,
                                    .accent, width: ScribbleFlat.focusLine, dark: dark)
            } else if tab.isSelected {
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

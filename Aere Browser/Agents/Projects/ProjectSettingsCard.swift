//
//  ProjectSettingsCard.swift
//  Aere Browser
//
//  (Context tab redesign, 2026-12-26, Sanskar's pick "Tools as pictures") A project's settings: everything about it that is set
//  rather than looked at, in five pages. It opens from the instructions in the Context tab, which only shows what there is.
//
//    `aere.projectSettings.tab.<section>`   the pages
//    General            its name and icon, the instructions, the models, notifications, archive, delete
//    Memory             the background tidy, the notes, earlier memory, forget everything
//    Tools and skills   the project's own, each with its switch; what the person's agents have everywhere, with a switch for here
//    Folders            where threads work, and how
//    Allowed            what threads may do without asking
//
//  The rows are the project's (`ProjectContextRows`), so they do and offer what the Context tab's tiles and lines do. A card
//  that is opened from here (a note, a tool, the marketplace) comes back here when it closes
//  (`BrowserWindowController.projectSettingsReturn`).
//

import AereAgentKit
import AppKit
import Foundation

final class ProjectSettingsCard: ProjectPanelCard {
    typealias Model = ProjectContextView.Model

    enum Section: String, CaseIterable {
        case general, memory, kit, artifacts, folders, allowed

        var title: String {
            switch self {
            case .general: "General"
            case .memory: "Memory"
            case .kit: "Tools and skills"
            case .artifacts: "Artifacts"
            case .folders: "Folders"
            case .allowed: "Allowed"
            }
        }

        var icon: SettingsIcon {
            switch self {
            case .general: .gear
            case .memory: .note
            case .kit: .puzzle
            case .artifacts: .brush
            case .folders: .folder
            case .allowed: .shield
            }
        }

        var tile: AereTheme.Swatch {
            switch self {
            case .general, .memory: .settingsTileInk
            case .kit, .artifacts, .folders: .settingsTileBlue
            case .allowed: .settingsTileMoss
            }
        }

        /// A little more room above it.
        var startsGroup: Bool { self == .kit || self == .allowed }
    }

    /// Where a person was, for when they come back.
    nonisolated struct Place {
        var section = Section.general
        var scrolled: CGFloat = 0
        /// The keyboard is in the instructions: the person came to write them.
        var writes = false
    }

    let actions: ProjectContextActions
    /// The keyboard: arrows go through the page's rows; ⌫ takes one away, Return opens it, Space is its switch.
    let keyed = KeyedItemList(markIdentifier: "aere.projectSettings.focusMark")
    private(set) var model = Model()
    private(set) var section = Section.general
    private let rows: ProjectContextRows
    private var settling: InkSettle?
    private var scrollAfterShow: CGFloat?

    // The column
    private let sideIcon = ProjectIconView()
    private let sideName = ScribbleLabels.body("", size: 14, swatch: .ink, weight: .bold)
    private(set) var tabButtons: [SettingsTabButton] = []
    private var pages: [Section: SettingsFormView] = [:]
    // Beside the title
    private(set) var newNoteButton: ScribbleNSButton!
    private(set) var marketButton: ScribbleNSButton!
    private(set) var addFolderButton: ScribbleNSButton!
    // General
    let nameBlock = ProjectNameBlock()
    let instructions = ProjectInstructionsBox()
    let modelsView = ProjectModelsView()
    private let modelsGroup: SettingsGroupView
    private let usageGroup = SettingsGroupView("Usage", [])
    let notificationsSwitch = ScribbleToggle(identifier: "aere.projectSettings.notifications", label: "Notifications")
    private(set) var archiveButton: ScribbleNSButton!
    private(set) var deleteButton: ScribbleNSButton!
    private var archiveRow: SettingsRowView!
    // Memory
    private let tidyLabel = SettingsText.note("")
    private(set) var tidyNowButton: ScribbleNSButton!
    private(set) var undoTidyButton: ScribbleNSButton!
    private(set) var allowTidyButton: ScribbleNSButton!
    let tidySwitch = ScribbleToggle(identifier: "aere.context.memory.tidySwitch", label: "Tidy by itself")
    private let tidyGroup = SettingsGroupView([])
    private let notesGroup = SettingsGroupView([])
    private let noMemory = ProjectEmptyBlock("No notes yet.", identifier: "aere.context.memory.none")
    private(set) var earlierSetsButton: ScribbleNSButton!
    private(set) var forgetMemoryButton: ScribbleNSButton!
    private var earlierRow: SettingsRowView!
    private var forgetRow: SettingsRowView!
    private let memoryEndGroup = SettingsGroupView([])
    // Tools and skills
    private let kitGroup = SettingsGroupView("Only in this project", [])
    private lazy var agentsGroup = SettingsGroupView("From your agents", [agentItems])
    private let noKit = ProjectEmptyBlock("No tools or skills yet.", identifier: "aere.context.tools.none")
    let agentItems = ProjectAgentItemsBox()
    // Artifacts
    let artifactSpecSection = ProjectArtifactSpecSection()
    // Folders, Allowed
    private let foldersGroup = SettingsGroupView([])
    private let noFolders = ProjectEmptyBlock("No folders yet.", identifier: "aere.context.folders.none")
    private(set) var agentsMayMenu: ScribbleMenuButton!
    private let changesGroup = SettingsGroupView("Changed by agents", [])
    private(set) var changeButtons: [ScribbleNSButton] = []
    private let allowedGroup = SettingsGroupView("Allowed without asking", [])
    private let noAllowed = ProjectEmptyBlock("Threads ask before they act.", identifier: "aere.context.allowed.none")

    init(model: Model, actions: ProjectContextActions, place: Place = Place()) {
        self.actions = actions
        rows = ProjectContextRows(actions)
        modelsGroup = SettingsGroupView("Models", [modelsView])
        super.init(identifier: "aere.projectSettings", label: "Project settings", title: Section.general.title)
        section = place.section
        scrollAfterShow = place.scrolled
        makeSide()
        makeControls()
        makePages()
        wire()
        apply(model)
        if !model.isArchived, let project = model.project, let draft = Self.drafts.removeValue(forKey: project) { instructions.take(draft) }
        showSection()
        if place.writes, !model.isArchived {
            focus(instructions.bodyBox.field)
            // (After what is there: a field that gets the keyboard selects all of it, and the first key would replace it.)
            DispatchQueue.main.async { [weak self] in
                guard let field = self?.instructions.bodyBox.field else { return }
                field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
            }
        } else if let chosen = tabButtons.first(where: \.isChosen) {
            focus(chosen)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var place: Place { .init(section: section, scrolled: scroll.contentView.bounds.minY) }

    /// Instructions that weren't saved when the settings closed, by project: they are in the box again the next time, unless the
    /// person threw them away.
    private static var drafts: [UUID: ProjectInstructionsBox.Draft] = [:]

    // MARK: What it is made of

    private func makeSide() {
        ScribbleLabels.identify(sideName, "aere.projectSettings.project")
        sideIcon.setAccessibilityElement(false)
        tabButtons = Section.allCases.enumerated().map { index, section in
            let button = SettingsTabButton(title: section.title, icon: section.icon, tile: section.tile, identifier: "aere.projectSettings.tab.\(section.rawValue)")
            button.target = self
            button.action = #selector(tabPressed(_:))
            button.onMove = { [weak self] step in self?.moveTab(from: index, by: step) }
            return button
        }
        [sideIcon, sideName].forEach(addSubview)
        tabButtons.forEach(addSubview)
    }

    private func makeControls() {
        func button(_ title: String, _ identifier: String, _ action: Selector) -> ScribbleNSButton {
            .flat(title, identifier: identifier, target: self, action: action)
        }
        newNoteButton = button("New Note", "aere.context.memory.new", #selector(newNotePressed))
        marketButton = button("Marketplace", "aere.context.tools.add", #selector(marketPressed))
        addFolderButton = button("Add…", "aere.context.addFolder", #selector(addFolderPressed))
        archiveButton = button("Archive", "aere.projectSettings.archive", #selector(archivePressed))
        deleteButton = button("Delete…", "aere.projectSettings.delete", #selector(deletePressed))
        deleteButton.labelSwatch = .warningText
        tidyNowButton = button("Tidy Now", "aere.context.memory.tidyNow", #selector(tidyNowPressed))
        undoTidyButton = button("Undo", "aere.context.memory.tidyUndo", #selector(undoTidyPressed))
        allowTidyButton = button("Allow and Tidy", "aere.context.memory.tidyAllow", #selector(allowTidyPressed))
        earlierSetsButton = button("Put Back…", "aere.context.memory.earlierSets", #selector(earlierSetsPressed))
        forgetMemoryButton = button("Forget…", "aere.context.memory.forget", #selector(forgetPressed))
        forgetMemoryButton.labelSwatch = .warningText
        agentsMayMenu = .popUp(identifier: "aere.context.agentsMay", title: model.agentsMay.name, label: "Agents may change this project")
        agentsMayMenu.menuProvider = { [weak self] in self?.agentsMayChoices() ?? NSMenu() }
        for toggle in [notificationsSwitch, tidySwitch] {
            toggle.look = .onOff
            toggle.target = self
        }
        notificationsSwitch.action = #selector(notificationsSwitched)
        tidySwitch.action = #selector(tidySwitched)
        let beside: [NSView] = [newNoteButton, marketButton, addFolderButton]
        beside.forEach(addSubview)
    }

    private func makePages() {
        archiveRow = SettingsRowView(rowID: "aere.projectSettings.archive", label: "Archive project", controls: [archiveButton])
        let delete = SettingsRowView(rowID: "aere.projectSettings.delete", label: "Delete project", controls: [deleteButton])
        let notifications = SettingsRowView(rowID: "aere.projectSettings.notifications", label: "Notifications", controls: [notificationsSwitch])
        ScribbleLabels.identify(tidyLabel, "aere.context.memory.tidy", label: "Background tidy")
        tidyGroup.setBlocks([SettingsRowView(rowID: "aere.context.memory.tidySwitch", label: "Tidy by itself", notes: [tidyLabel],
                                             controls: [undoTidyButton, allowTidyButton, tidyNowButton, tidySwitch])])
        earlierRow = SettingsRowView(rowID: "aere.context.memory.earlierSets", label: "Earlier memory", controls: [earlierSetsButton])
        forgetRow = SettingsRowView(rowID: "aere.context.memory.forget", label: "Forget everything", controls: [forgetMemoryButton])
        memoryEndGroup.setBlocks([earlierRow, forgetRow])
        let groups: [Section: [SettingsGroupView]] = [
            .general: [SettingsGroupView([nameBlock]), SettingsGroupView("Instructions", [instructions]), modelsGroup, usageGroup, SettingsGroupView([notifications, archiveRow, delete])],
            .memory: [tidyGroup, notesGroup, memoryEndGroup],
            .kit: [kitGroup, agentsGroup],
            .folders: [foldersGroup],
            .allowed: [SettingsGroupView([SettingsRowView(rowID: "aere.context.agentsMay", label: "Agents may change this project", controls: [agentsMayMenu])]),
                       changesGroup, allowedGroup],
        ]
        for section in Section.allCases {
            if section == .artifacts {
                artifactSpecSection.isHidden = true
                ScribbleLabels.identify(artifactSpecSection, "aere.projectSettings.page.artifacts", label: section.title)
                document.addSubview(artifactSpecSection)
                continue
            }
            let page = SettingsFormView()
            page.setGroups(groups[section] ?? [])
            page.isHidden = true
            ScribbleLabels.identify(page, "aere.projectSettings.page.\(section.rawValue)", label: section.title)
            pages[section] = page
            document.addSubview(page)
        }
    }

    private func wire() {
        nameBlock.nameBox.field.delegate = self
        nameBlock.iconButton.onPress = { [weak self] in
            guard let self, !self.model.isArchived else { return }
            self.actions.onPickIcon?(self.nameBlock.iconButton)
        }
        onSubmit = { [weak self] in self?.commitName() }
        instructions.save = { [weak self] text, before in self?.actions.onSaveInstructions?(text, before) }
        modelsView.onPress = { [weak self] role, view in self?.actions.onPressModel?(role, view) }
        modelsView.onPressEffort = { [weak self] role, view in self?.actions.onPressModelEffort?(role, view) }
        modelsView.onResetToDefaults = { [weak self] in self?.actions.onResetModels?() }
        agentItems.onOpen = { [weak self] in self?.actions.onLookAtAgents?() }
        agentItems.onSwitch = { [weak self] item, isOn in
            guard let self, self.actions.onSwitchAgentItem?(item, nil, isOn) != true else { return }
            self.agentItems.showAgain()
        }
    }

    // MARK: What it shows

    func apply(_ model: Model) {
        guard model != self.model else { return }
        let isFirst = self.model.project == nil
        let old = isFirst ? [] : movingViews.map { ($0, InkSettle.place(of: $0)) }
        self.model = model
        let isArchived = model.isArchived
        rows.show(model)
        sideIcon.icon = model.icon
        sideName.stringValue = model.name
        nameBlock.show(name: model.name, icon: model.icon, about: model.about, isReadOnly: isArchived)
        instructions.apply(model.instructions, isReadOnly: isArchived)
        modelsGroup.isHidden = model.models.isEmpty
        modelsView.apply(model.models, summary: model.modelSummary, isReadOnly: isArchived)
        let projectTotals = model.project.map(ProjectTokenRollup.totals(in:)) ?? .zero
        usageGroup.isHidden = projectTotals.isEmpty
        if !projectTotals.isEmpty {
            var blocks: [any SettingsMeasured] = [
                AgentUsageTokenSummaryBlock(title: "Total tokens", totals: projectTotals, identifier: "aere.projectSettings.usage.total")
            ]
            if let models = projectTotals.byModel, !models.isEmpty {
                for entry in models {
                    let agentName = AgentPaneAgentKind(rawValue: entry.agent).map { AereAgent(kind: $0).displayName } ?? entry.agent.capitalized
                    let entryTotals = RemoteUsage.TokenTotals(total: entry.total, input: entry.input, output: entry.output,
                                                              cacheRead: entry.cacheRead, cacheWrite: entry.cacheWrite)
                    blocks.append(AgentUsageTokenSummaryBlock(
                        title: "\(agentName) \u{B7} \(entry.model)",
                        totals: entryTotals,
                        identifier: "aere.projectSettings.usage.model.\(entry.agent).\(entry.model)",
                        showsBreakdown: false
                    ))
                }
            }
            usageGroup.setBlocks(blocks)
        }
        notificationsSwitch.isOn = !model.isMuted
        archiveRow.label.stringValue = isArchived ? "Archived" : "Archive project"
        archiveButton.title = isArchived ? "Unarchive" : "Archive"
        archiveButton.setAccessibilityLabel(archiveButton.title)
        // Memory
        let hasNotes = model.memory.contains { !$0.isIndex }
        tidyGroup.isHidden = model.tidy == nil
        tidyLabel.stringValue = model.tidy?.line ?? ""
        tidyLabel.setAccessibilityValue(tidyLabel.stringValue)
        tidyLabel.isHidden = tidyLabel.stringValue.isEmpty
        tidyNowButton.isHidden = model.tidy?.canTidyNow != true || model.tidy?.needsRule == true || isArchived
        undoTidyButton.isHidden = model.tidy?.canUndo != true
        allowTidyButton.isHidden = model.tidy?.needsRule != true || isArchived
        tidySwitch.isHidden = isArchived
        tidySwitch.isOn = model.tidy?.isOn ?? true
        earlierRow.isHidden = model.tidy == nil || model.tidy?.isRunning == true
        forgetRow.isHidden = !hasNotes && model.memory.isEmpty
        memoryEndGroup.isHidden = earlierRow.isHidden && forgetRow.isHidden
        notesGroup.setBlocks(rows.memory.isEmpty ? [noMemory] : rows.memory.map { ProjectRowBlock.around($0) { ProjectMemoryRowView.preferredHeight } })
        // The others
        let kit: [ProjectKitItemView] = rows.plugins as [ProjectKitItemView] + rows.tools + rows.skills
        kitGroup.setBlocks(kit.isEmpty ? [noKit] : kit.map { ProjectRowBlock.around($0) { ProjectKitItemView.preferredHeight } })
        // (An archived project has no chats to go without anything.)
        agentsGroup.isHidden = isArchived
        agentItems.apply(project: model.project, model.agents, off: model.leftOut, isReadOnly: isArchived)
        artifactSpecSection.apply(projectID: model.project, isReadOnly: isArchived)
        foldersGroup.setBlocks(rows.folders.isEmpty ? [noFolders] : rows.folders.map { row in ProjectRowBlock.around(row) { row.preferredHeight } })
        allowedGroup.setBlocks(rows.allowed.isEmpty ? [noAllowed] : rows.allowed.map { ProjectRowBlock.around($0) { ProjectAllowedRowView.preferredHeight } })
        agentsMayMenu.title = model.agentsMay.name
        agentsMayMenu.button.isEnabled = !isArchived
        if isFirst || changes != model.changes || changesAreReadOnly != isArchived { showChanges() }
        showButtons()
        listRows()
        for page in pages.values {
            for group in page.groups {
                for block in group.blocks { block.needsLayout = true }
                group.needsLayout = true
            }
            page.needsLayout = true
        }
        needsLayout = true
        settle(from: old)
    }

    // (Agents set up their project) What agents changed, each with its way back.
    private var changes: [RemoteProjectSettings.AgentChange] = []
    private var changesAreReadOnly = false

    private func showChanges() {
        changes = model.changes
        changesAreReadOnly = model.isArchived
        changesGroup.isHidden = changes.isEmpty
        changeButtons = []
        changesGroup.setBlocks(changes.enumerated().map { index, change in
            let button = ScribbleNSButton.flat(change.isUndone ? "Put Back" : "Undo", identifier: "aere.context.changes.\(index).undo", target: self,
                                               action: #selector(changePressed(_:)))
            button.tag = index
            button.isHidden = model.isArchived
            button.setAccessibilityLabel("\(button.title): \(change.title)")
            changeButtons.append(button)
            let note = SettingsText.note("\(change.by) \u{00B7} \(change.date.formatted(date: .abbreviated, time: .shortened))" + (change.isUndone ? " \u{00B7} Undone" : ""))
            return SettingsRowView(rowID: "aere.context.changes.\(index)", label: change.title, notes: [note], controls: [button])
        })
    }

    @objc private func changePressed(_ sender: NSButton) {
        guard changes.indices.contains(sender.tag) else { return }
        actions.onUndoChange?(changes[sender.tag].id, !changes[sender.tag].isUndone)
    }

    func agentsMayChoices() -> NSMenu {
        let menu = NSMenu()
        for rule in ProjectChanges.Rule.allCases {
            menu.addAction(rule.name, "aere.context.agentsMay.\(rule.rawValue)") { [weak self] in self?.actions.onAgentsMay?(rule) }
                .state = rule == model.agentsMay ? .on : .off
        }
        return menu
    }

    /// What is on the page now that may move: the boxes, and the rows in them.
    private var movingViews: [NSView] { (pages[section]?.groups ?? []).filter { !$0.isHidden }.flatMap { [$0 as NSView] + $0.blocks.map { $0 as NSView } } }

    private func settle(from old: [(NSView, InkSettle.Place)]) {
        guard !old.isEmpty, window != nil, let run = InkSettle(in: self) else { return }
        layoutSubtreeIfNeeded()
        run.take(over: settling)
        let known = Set(old.map { ObjectIdentifier($0.0) })
        for (view, place) in old where view.superview != nil && !view.isHidden && view.frame.origin != place.frame.origin { run.glide(view, from: place) }
        for view in movingViews where !known.contains(ObjectIdentifier(view)) { run.fadeIn(view) }
        settling = run
        run.start()
    }

    private func showButtons() {
        newNoteButton.isHidden = section != .memory || model.isArchived
        marketButton.isHidden = section != .kit || model.isArchived
        addFolderButton.isHidden = section != .folders || model.isArchived
    }

    private func listRows() {
        keyed.update {
            switch section {
            case .general: []
            case .memory: rows.memory
            case .kit: rows.plugins as [KeyedItemView] + rows.tools + rows.skills
            case .artifacts: []
            case .folders: rows.folders
            case .allowed: rows.allowed
            }
        }
    }

    // MARK: Pages

    @objc private func tabPressed(_ sender: SettingsTabButton) {
        guard let index = tabButtons.firstIndex(where: { $0 === sender }) else { return }
        // (What had the keyboard goes with its page: the arrows go on from here.)
        window?.makeFirstResponder(sender)
        select(Section.allCases[index])
    }

    private func moveTab(from index: Int, by step: Int) {
        guard tabButtons.indices.contains(index + step) else { return }
        window?.makeFirstResponder(tabButtons[index + step])
        tabButtons[index + step].performClick(nil)
    }

    func select(_ section: Section) {
        guard section != self.section else { return }
        if nameBlock.nameBox.field.currentEditor() != nil { window?.makeFirstResponder(nil) }
        self.section = section
        scrollAfterShow = 0
        showSection()
        guard let page = pages[section], window != nil, let run = InkSettle(in: self) else { return }
        layoutSubtreeIfNeeded()
        run.take(over: settling)
        run.fadeIn(page)
        run.fadeIn(titleLabel)
        settling = run
        run.start()
    }

    private func showSection() {
        titleLabel.stringValue = section.title
        for (button, section) in zip(tabButtons, Section.allCases) {
            button.isChosen = section == self.section
            button.setAccessibilityValue(section == self.section ? "selected" : "")
        }
        for (section, page) in pages { page.isHidden = section != self.section }
        artifactSpecSection.isHidden = self.section != .artifacts
        showButtons()
        listRows()
        if section == .kit { agentItems.open() }
        needsLayout = true
        needsDisplay = true
    }

    // MARK: What is pressed

    @objc private func newNotePressed() { actions.onNewNote?() }
    @objc private func marketPressed() { actions.onOpenMarket?() }
    @objc private func addFolderPressed() { actions.onAddFolder?() }
    @objc private func archivePressed() { model.isArchived ? actions.onUnarchive?() : actions.onArchive?() }
    @objc private func deletePressed() { actions.onDeleteProject?() }
    @objc private func notificationsSwitched() { actions.onSwitchNotifications?(notificationsSwitch.isOn) }
    @objc private func tidyNowPressed() { actions.onTidyNow?() }
    @objc private func undoTidyPressed() { actions.onUndoTidy?() }
    @objc private func allowTidyPressed() { actions.onAllowTidy?() }
    @objc private func tidySwitched() { actions.onSwitchTidy?(tidySwitch.isOn) }
    @objc private func forgetPressed() { actions.onForgetMemory?(forgetMemoryButton) }
    @objc private func earlierSetsPressed() { actions.popUpMenu?(earlierSetsMenu(), earlierSetsButton) }

    /// The memory before each tidy and each put back, to put back.
    func earlierSetsMenu() -> NSMenu {
        let sets = actions.earlierSets?() ?? [], menu = NSMenu()
        menu.autoenablesItems = false
        if sets.isEmpty {
            let item = NSMenuItem(title: "No earlier sets yet", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        for (index, set) in sets.enumerated() {
            menu.addAction("Put Back the Memory of \(set.title)", "aere.context.memory.set.\(index)") { [weak self] in self?.actions.onPutBackSet?(set.name) }
        }
        return menu
    }

    // MARK: The name, and leaving

    /// Return, or going on to something else. Empty: it keeps the one it has.
    private func commitName() {
        guard let project = model.project, !model.isArchived else { return }
        let field = nameBlock.nameBox.field, typed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, typed != model.name else { return field.stringValue = model.name }
        actions.onRenameProject?(project, typed)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if obj.object as? NSTextField === nameBlock.nameBox.field { commitName() }
    }

    private var held: String?
    /// The person closed it, knowing that something wasn't saved.
    private var throwsAway = false

    /// Esc puts a name back that is being typed. Instructions that aren't saved: the first time only says so.
    override func leaveForm() -> Bool {
        let field = nameBlock.nameBox.field
        if field.currentEditor() != nil, field.stringValue != model.name {
            field.stringValue = model.name
            return true
        }
        return holdsInstructions()
    }

    /// (Going with the pointer keeps a name, as going to another page does.)
    override func staysOnClick() -> Bool {
        commitName()
        return holdsInstructions()
    }
    override var staysForClickBeside: Bool { staysOnClick() }

    private func holdsInstructions() -> Bool {
        guard instructions.isEdited, instructions.bodyBox.text != held else {
            throwsAway = true
            return false
        }
        held = instructions.bodyBox.text
        select(.general)
        instructions.say("Not saved yet. Once more throws it away.")
        return true
    }

    override func overlayDidDismiss() {
        commitName()
        if !throwsAway, let project = model.project, AereProjects.project(project) != nil { Self.drafts[project] = instructions.unsaved }
    }

    // MARK: What is shown (tests)

    var pluginRows: [ProjectPluginRowView] { rows.plugins }
    var toolRows: [ProjectToolRowView] { rows.tools }
    var skillRows: [ProjectSkillRowView] { rows.skills }
    var folderRows: [ProjectFolderRowView] { rows.folders }
    var allowedRows: [ProjectAllowedRowView] { rows.allowed }
    var memoryRows: [ProjectMemoryRowView] { rows.memory }
    var noKitLine: String? { noKit.superview == nil ? nil : noKit.text }
    var noFoldersLine: String? { noFolders.superview == nil ? nil : noFolders.text }
    var noAllowedLine: String? { noAllowed.superview == nil ? nil : noAllowed.text }
    var noMemoryLine: String? { noMemory.superview == nil ? nil : noMemory.text }
    var tidyLine: String? { model.tidy == nil ? nil : tidyLabel.stringValue }
    var aboutText: String { nameBlock.aboutLabel.stringValue }

    // MARK: Layout

    override func layout() {
        super.layout()
        layoutTitle(beside: [newNoteButton, marketButton, addFolderButton])
        let side = sideRect, inset = Self.inset, width = side.width - 2 * inset
        sideIcon.frame = NSRect(x: side.minX + inset + 6, y: side.minY + 18, width: 28, height: 28)
        let nameHeight = ceil(sideName.fittingSize.height)
        sideName.frame = NSRect(x: sideIcon.frame.maxX + 10, y: sideIcon.frame.midY - nameHeight / 2, width: max(0, side.maxX - inset - sideIcon.frame.maxX - 10), height: nameHeight)
        var y = side.minY + 64
        for (button, section) in zip(tabButtons, Section.allCases) {
            if section.startsGroup { y += 10 }
            button.frame = NSRect(x: side.minX + inset, y: y, width: width, height: SettingsTabButton.rowHeight)
            y += SettingsTabButton.rowHeight + 1
        }
        let page = pageRect, top = page.minY + 64
        scroll.frame = NSRect(x: page.minX, y: top, width: page.width, height: max(0, page.maxY - top - 4))
        let wide = scroll.contentSize.width
        let pageHeight: CGFloat? = section == .artifacts ? artifactSpecSection.pageHeight(forWidth: wide) : pages[section]?.pageHeight(forWidth: wide)
        guard section == .artifacts || pages[section] != nil else { return }
        let height = max(pageHeight ?? 0, scroll.contentSize.height)
        document.frame = NSRect(x: 0, y: 0, width: wide, height: height)
        if section == .artifacts {
            artifactSpecSection.frame = document.bounds
        } else {
            pages[section]?.frame = document.bounds
        }
        if let place = scrollAfterShow, window != nil {
            scrollAfterShow = nil
            scroll.contentView.scroll(to: NSPoint(x: 0, y: min(place, max(0, height - scroll.contentSize.height))))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }
}

// MARK: - Its blocks

/// A row of the project's, as a block of a group in its settings.
final class ProjectRowBlock: FlippedDrawnView, SettingsMeasured {
    let row: KeyedItemView
    private let rowHeight: () -> CGFloat
    private static let edge: CGFloat = 4

    private init(_ row: KeyedItemView, height: @escaping () -> CGFloat) {
        self.row = row
        rowHeight = height
        super.init(frame: .zero)
        setAccessibilityElement(false)
        addSubview(row)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The block `row` is in, or a new one.
    static func around(_ row: KeyedItemView, height: @escaping () -> CGFloat) -> any SettingsMeasured {
        row.superview as? ProjectRowBlock ?? ProjectRowBlock(row, height: height)
    }

    func height(forWidth width: CGFloat) -> CGFloat { rowHeight() + 2 * Self.edge }

    override func layout() {
        super.layout()
        row.frame = bounds.insetBy(dx: Self.edge, dy: Self.edge)
    }
}

/// "No folders yet."
final class ProjectEmptyBlock: FlippedDrawnView, SettingsMeasured {
    private let label: NSTextField
    var text: String { label.stringValue }

    init(_ text: String, identifier: String) {
        label = SettingsText.note(text)
        super.init(frame: .zero)
        setAccessibilityElement(false)
        ScribbleLabels.identify(label, identifier, label: text)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func height(forWidth width: CGFloat) -> CGFloat {
        max(SettingsMetrics.rowMinimum, SettingsText.height(label, width - 2 * SettingsMetrics.rowInset) + 2 * SettingsMetrics.rowPadding)
    }

    override func layout() {
        super.layout()
        let width = bounds.width - 2 * SettingsMetrics.rowInset, height = SettingsText.height(label, width)
        label.frame = NSRect(x: SettingsMetrics.rowInset, y: (bounds.height - height) / 2, width: width, height: height)
    }
}

/// The project's icon and name, and when it was made.
final class ProjectNameBlock: FlippedDrawnView, SettingsMeasured {
    let iconButton = ProjectSheetIconButton()
    let nameBox = ScribbleFieldBox(identifier: "aere.projectSettings.name", placeholder: "Name")
    let aboutLabel = SettingsText.note("")

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(false)
        ScribbleLabels.identify(iconButton, "aere.projectSettings.icon", label: "Icon")
        ScribbleLabels.identify(aboutLabel, "aere.context.about")
        let parts: [NSView] = [iconButton, nameBox, aboutLabel]
        parts.forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(name: String, icon: ProjectIcon, about: String, isReadOnly: Bool) {
        // (What is being typed stays.)
        if nameBox.field.currentEditor() == nil { nameBox.field.stringValue = name }
        nameBox.field.isEditable = !isReadOnly
        iconButton.icon = icon
        aboutLabel.stringValue = about
        settingsHeightChanged()
    }

    private static let edge: CGFloat = 13

    func height(forWidth width: CGFloat) -> CGFloat { 13 + 48 + 8 + SettingsText.height(aboutLabel, width - 2 * Self.edge) + 11 }

    override func layout() {
        super.layout()
        let edge = Self.edge
        iconButton.frame = NSRect(x: edge, y: 13, width: 50, height: 50)
        nameBox.frame = NSRect(x: edge + 60, y: 17, width: max(0, bounds.width - 2 * edge - 60), height: 38)
        let height = SettingsText.height(aboutLabel, bounds.width - 2 * edge)
        aboutLabel.frame = NSRect(x: edge, y: 69, width: bounds.width - 2 * edge, height: height)
    }
}

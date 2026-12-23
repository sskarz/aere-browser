//
//  ProjectContextView.swift
//  Aere Browser
//
//  (Agent experience PR A, 2026-12-15) The panel's Context tab (design.md "Context tab"): what the project is made of.
//  Aere writes no prompt of its own into any of it (owner's rule). The Instructions are the person's own words, sent to the
//  project's agents unchanged (Sanskar's pick, 2026-12-22: the one exception).
//
//    - Instructions (`aere.context.instructions`, project instructions, 2026-12-22): what the person wrote for every chat of
//      the project, "Edit" at the right (`ProjectInstructionsRowView`, `ProjectInstructionsCard`).
//    - From the marketplace (`aere.context.plugins`, project marketplace, 2026-12-22; only when there are any): a row per plugin
//      the project has (`ProjectPluginRowView`: what it brings, `···` with Details…, Update…, Check Again, Sign In…, Sign Out, Turn Off, Remove).
//      "+ Add" here, at Tools and at Skills opens the marketplace (`ProjectMarketCard`).
//    - Tools (`aere.context.tools`, project tools, 2026-12-22): MCP servers of this project only, "+ Add" at the right; a row
//      per tool (`ProjectToolRowView`: what it is, whether it works, `···` with Edit…, Check Again, Sign In…, Sign Out, Turn Off, Remove). Under them "From
//      your agents' own settings" opens a switch for each server the agents have everywhere (`ProjectSharedToolsBox`).
//    - Skills (`aere.context.skills`, project skills, 2026-12-22): the same for the project's own skills (`ProjectSkillRowView`:
//      Open, Show in Finder, Turn Off, Remove).
//    - Folders (`aere.context.folders`): "Folders" with "+ Add" at the right; a row per folder (`ProjectFolderRowView`:
//      folder glyph, name, parent path, "Own copy per thread" or "Threads share this folder" (2026-12-18), `···` with Show in
//      Finder, the own-copy choice and Remove from Project; a missing folder says "Can't find this folder" and offers
//      Locate…). No folders: "No folders. Threads work in a scratch folder of their own." and "+ Add a folder". A folder
//      dropped anywhere on the tab is added.
//    - Models (`aere.context.models`, 2026-12-22): the coordinator's model and the threads' (`ProjectModelsView`).
//    - Allowed without asking (`aere.context.allowed`): the rules made with "Always allow in this project", each with ×
//      to take it back at once, with Undo (the logic is PR 97's `ProjectCoordinator`; only its home moved here from a menu item).
//    - Memory (`aere.context.memory`, project memory part 2, 2026-12-17): the project's shared memory, the index first,
//      then a row per note (`ProjectMemoryRowView`), "+ New note", and "Forget this project's memory…" under them.
//    - About (`aere.context.about`): when it was made, its threads, and the coordinator's agent.
//
//  Also here: `ProjectNewThreadCard`, the small card the panel's + opens (task, agent chip, Start).
//

import AereAgentKit
import AppKit
import SwiftUI
import Foundation

final class ProjectContextView: FlippedDrawnView {
    struct Model: Equatable {
        var project: UUID?
        /// (Project instructions) "" when there are none.
        var instructions = ""
        /// (Project marketplace) What was added from a marketplace.
        var plugins: [PluginItem] = []
        /// (Project tools) The project's own MCP servers.
        var tools: [ToolItem] = []
        /// (Project tools, part 3) The agents' own servers that are off here: their names, by agent.
        var sharedOff: [String: [String]] = [:]
        /// (Project skills)
        var skills: [ProjectOwnSkill] = []
        var folders: [AereProject.Folder] = []
        /// Folders that aren't there (paths).
        var missing: Set<String> = []
        /// (Project models) The coordinator's and the threads' models (none: no agent known yet).
        var models: [ProjectModelsView.Row] = []
        /// The "without asking" rules: (rule key, its words).
        var allowed: [Allowed] = []
        var about = ""
        var coordinator = ""
        var isArchived = false
        /// (Project memory) The index, then the notes (newest change first). Empty: nothing saved yet.
        var memory: [MemoryItem] = []
        /// (Project memory, part 3) The background tidy's line under the notes; nil: not shown.
        var tidy: TidyLine?
    }

    /// (Project memory, part 3) "Tidied Dec 17, 3:10 AM: updated 2 notes, removed 1." with Undo, Tidy now…
    struct TidyLine: Equatable {
        var line: String
        var canUndo = false
        var isRunning = false
        var needsRule = false
        var canTidyNow = false
        /// The background tidy is on for this project (the person can turn it off here).
        var isOn = true
    }

    /// (Project memory) A row of the Memory section.
    struct MemoryItem: Equatable {
        var file: String
        var name: String
        /// Its one-line description ("When to read it").
        var detail: String
        /// "Saved by t3 (Claude Code) · Dec 17, 9:15 AM"
        var line: String
        var isRule = false
        var isIndex = false
    }

    struct Allowed: Equatable {
        var kind: String
        var name: String
    }

    // (Project instructions)
    var onEditInstructions: (() -> Void)?
    var onDeleteInstructions: (() -> Void)?
    // (Project marketplace)
    var onAddPlugin: (() -> Void)?
    var onOpenPlugin: ((String) -> Void)?
    var onUpdatePlugin: ((String) -> Void)?
    var onCheckPlugin: ((String) -> Void)?
    var onSwitchPlugin: ((String, Bool) -> Void)?
    var onRemovePlugin: ((String) -> Void)?
    // (Project sign-in)
    var onSignInTool: ((UUID) -> Void)?
    var onSignOutTool: ((UUID) -> Void)?
    var onSignInPlugin: ((String) -> Void)?
    var onSignOutPlugin: ((String) -> Void)?
    // (Project tools)
    var onMoveBackTool: ((UUID) -> Void)?
    var onAddTool: (() -> Void)?
    var onEditTool: ((UUID) -> Void)?
    var onCheckTool: ((UUID) -> Void)?
    var onSwitchTool: ((UUID, Bool) -> Void)?
    var onRemoveTool: ((UUID) -> Void)?
    // (Project skills)
    var onAddSkill: (() -> Void)?
    var onOpenSkill: ((String) -> Void)?
    var onShowSkillInFinder: ((String) -> Void)?
    var onSwitchSkill: ((String, Bool) -> Void)?
    var onRemoveSkill: ((String) -> Void)?
    var onAddFolder: (() -> Void)?
    var onAddFolders: (([URL]) -> Void)?
    var onRemoveFolder: ((Int) -> Void)?
    var onMode: ((Int, AereProject.Folder.Mode) -> Void)?
    var onLocate: ((Int) -> Void)?
    var onShowInFinder: ((Int) -> Void)?
    var onRevoke: ((String) -> Void)?
    // (Project memory)
    var onNewNote: (() -> Void)?
    var onOpenNote: ((String) -> Void)?
    var onRenameNote: ((String, NSView) -> Void)?
    var onDeleteNote: ((String) -> Void)?
    var onRestoreNote: ((String, URL) -> Void)?
    var noteVersions: ((String) -> [(title: String, url: URL)])?
    var onShowMemoryInFinder: ((String?) -> Void)?
    var onForgetMemory: (() -> Void)?
    var onTidyNow: (() -> Void)?
    var onUndoTidy: (() -> Void)?
    var onAllowTidy: (() -> Void)?
    var earlierSets: (() -> [(title: String, name: String)])?
    var onPutBackSet: ((String) -> Void)?
    var onSwitchTidy: ((Bool) -> Void)?

    /// The keyboard on the folders and rules: ⌫ takes one away, Return shows a folder in Finder.
    let keyed = KeyedItemList(markIdentifier: "aere.context.focusMark")
    private(set) var model = Model()
    private let scroll = NSScrollView()
    private let document = FlippedView()
    private let instructionsSection = FlippedView()
    private let instructionsHeading = ProjectContextView.heading("Instructions")
    let editInstructionsButton = ProjectTextLinkButton(title: "Edit", identifier: "aere.context.instructions.edit", size: 14, isQuiet: true)
    let instructionsRow = ProjectInstructionsRowView()
    private let noInstructions = ScribbleLabels.body("Nothing yet. Write what every chat in this project should know, and each "
                                                     + "agent gets it word for word.", size: 14)
    let writeInstructionsButton = ProjectTextLinkButton(title: "Write instructions", identifier: "aere.context.instructions.write", size: 14, isQuiet: true)
    private let pluginsSection = FlippedView()
    private let pluginsHeading = ProjectContextView.heading("From the marketplace")
    let addPluginButton = ProjectTextLinkButton(title: "+ Add", identifier: "aere.context.plugins.add", size: 14, isQuiet: true)
    private(set) var pluginRows: [ProjectPluginRowView] = []
    private let noPlugins = ScribbleLabels.body("", size: 14)
    private let toolsSection = FlippedView()
    private let toolsHeading = ProjectContextView.heading("Tools")
    let addToolButton = ProjectTextLinkButton(title: "+ Add", identifier: "aere.context.tools.add", size: 14, isQuiet: true)
    private(set) var toolRows: [ProjectToolRowView] = []
    private let noTools = ScribbleLabels.body(ProjectContextView.noToolsWords, size: 14)
    private static let noToolsWords = "Nothing yet. Add a tool, like Discord or a calendar, from your agents’ marketplaces or your own. "
        + "Only this project’s chats use it."
    let sharedTools = ProjectSharedToolsBox()
    private let skillsSection = FlippedView()
    private let skillsHeading = ProjectContextView.heading("Skills")
    let addSkillButton = ProjectTextLinkButton(title: "+ Add", identifier: "aere.context.skills.add", size: 14, isQuiet: true)
    private(set) var skillRows: [ProjectSkillRowView] = []
    private let noSkills = ScribbleLabels.body("Nothing yet. A skill is a folder with a SKILL.md that teaches agents a task. "
                                               + "Only this project’s chats use the ones here.", size: 14)
    private let foldersSection = FlippedView()
    private let foldersHeading = ProjectContextView.heading("Folders")
    let addFolderButton = ProjectTextLinkButton(title: "+ Add", identifier: "aere.context.addFolder", size: 14, isQuiet: true)
    private(set) var folderRows: [ProjectFolderRowView] = []
    private let noFolders = ScribbleLabels.body("No folders. Threads work in a scratch folder of their own.", size: 14)
    let addFirstFolderButton = ProjectTextLinkButton(title: "+ Add a folder", identifier: "aere.context.addFirstFolder", size: 14, isQuiet: true)
    let modelsSection = ProjectModelsView(frame: .zero)
    private let allowedSection = FlippedView()
    private let allowedHeading = ProjectContextView.heading("Allowed without asking")
    private(set) var allowedRows: [ProjectAllowedRowView] = []
    private let noAllowed = ScribbleLabels.body("Nothing yet. Threads ask before they act.", size: 14)
    private let memorySection = FlippedView()
    private let memoryHeading = ProjectContextView.heading("Memory")
    let newNoteButton = ProjectTextLinkButton(title: "+ New note", identifier: "aere.context.memory.new", size: 14, isQuiet: true)
    private(set) var memoryRows: [ProjectMemoryRowView] = []
    private let noMemory = ScribbleLabels.body("Nothing yet. Agents save what later chats need here: your decisions, "
                                               + "preferences and facts about the project.", size: 14)
    let forgetMemoryButton = ProjectTextLinkButton(title: "Forget this project's memory…", identifier: "aere.context.memory.forget", size: 13)
    private let tidyLabel = ScribbleLabels.body("", size: 13)
    let tidyNowButton = ProjectTextLinkButton(title: "Tidy now", identifier: "aere.context.memory.tidyNow", size: 13)
    let undoTidyButton = ProjectTextLinkButton(title: "Undo", identifier: "aere.context.memory.tidyUndo", size: 13)
    let allowTidyButton = ProjectTextLinkButton(title: "Allow and tidy", identifier: "aere.context.memory.tidyAllow", size: 13)
    let earlierSetsButton = ProjectTextLinkButton(title: "Earlier sets…", identifier: "aere.context.memory.earlierSets", size: 13)
    let tidyOffButton = ProjectTextLinkButton(title: "Turn off", identifier: "aere.context.memory.tidySwitch", size: 13)
    private let aboutSection = FlippedView()
    private let aboutHeading = ProjectContextView.heading("About")
    private let aboutLabel = ScribbleLabels.body("", size: 14)
    private let coordinatorLabel = ScribbleLabels.body("", size: 14)
    private var dropping = false { didSet { if dropping != oldValue { needsDisplay = true } } }

    static let padding: CGFloat = 20
    /// (2026-12-22, roomier project page) From a section's heading to what is in it, and from one section to the next (a
    /// quiet rule halfway).
    static let headingHeight: CGFloat = 34
    private static let sectionGap: CGFloat = 40
    private let rules = ProjectContextRules(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.context", label: "Context")
        setAccessibilityElement(false)
        ScribbleLabels.identify(instructionsSection, "aere.context.instructions", label: "Instructions")
        ScribbleLabels.identify(noInstructions, "aere.context.instructions.empty", label: noInstructions.stringValue)
        ScribbleLabels.identify(pluginsSection, "aere.context.plugins", label: "From the marketplace")
        ScribbleLabels.identify(toolsSection, "aere.context.tools", label: "Tools")
        ScribbleLabels.identify(noTools, "aere.context.tools.empty", label: noTools.stringValue)
        ScribbleLabels.identify(skillsSection, "aere.context.skills", label: "Skills")
        ScribbleLabels.identify(noSkills, "aere.context.skills.empty", label: noSkills.stringValue)
        ScribbleLabels.identify(foldersSection, "aere.context.folders", label: "Folders")
        ScribbleLabels.identify(allowedSection, "aere.context.allowed", label: "Allowed without asking")
        ScribbleLabels.identify(aboutSection, "aere.context.about", label: "About")
        ScribbleLabels.identify(memorySection, "aere.context.memory", label: "Memory")
        ScribbleLabels.identify(noMemory, "aere.context.memory.empty", label: noMemory.stringValue)
        ScribbleLabels.identify(tidyLabel, "aere.context.memory.tidy", label: "Background tidy")
        tidyLabel.textColor = AereTheme.Swatch.inkSecondary.nsColor
        for section in [instructionsSection, pluginsSection, toolsSection, skillsSection, foldersSection, allowedSection, memorySection, aboutSection] {
            section.setAccessibilityElement(true)
            section.setAccessibilityRole(.group)
        }
        ScribbleLabels.identify(noFolders, "aere.context.folders.empty", label: noFolders.stringValue)
        ScribbleLabels.identify(noAllowed, "aere.context.allowed.empty", label: noAllowed.stringValue)
        ScribbleLabels.identify(aboutLabel, "aere.context.about.text", label: "About")
        ScribbleLabels.identify(coordinatorLabel, "aere.context.about.coordinator", label: "Coordinator")
        for label in [noInstructions, noTools, noSkills, noFolders, noAllowed, noMemory, tidyLabel, aboutLabel, coordinatorLabel] {
            label.lineBreakMode = .byWordWrapping
            label.maximumNumberOfLines = 5  // (in the narrowest panel)
            label.cell?.wraps = true
        }
        for button in [editInstructionsButton, writeInstructionsButton] { button.onPress = { [weak self] in self?.onEditInstructions?() } }
        instructionsRow.onDelete = { [weak self] in self?.onDeleteInstructions?() }
        sharedTools.onResize = { [weak self] in self?.needsLayout = true }
        addPluginButton.onPress = { [weak self] in self?.onAddPlugin?() }
        addToolButton.onPress = { [weak self] in self?.onAddTool?() }
        addSkillButton.onPress = { [weak self] in self?.onAddSkill?() }
        addFolderButton.onPress = { [weak self] in self?.onAddFolder?() }
        addFirstFolderButton.onPress = { [weak self] in self?.onAddFolder?() }
        newNoteButton.onPress = { [weak self] in self?.onNewNote?() }
        forgetMemoryButton.onPress = { [weak self] in self?.onForgetMemory?() }
        forgetMemoryButton.swatch = .warningText
        tidyNowButton.onPress = { [weak self] in self?.onTidyNow?() }
        undoTidyButton.onPress = { [weak self] in self?.onUndoTidy?() }
        allowTidyButton.onPress = { [weak self] in self?.onAllowTidy?() }
        earlierSetsButton.onPress = { [weak self] in self?.showEarlierSets() }
        tidyOffButton.onPress = { [weak self] in
            guard let self, let tidy = self.model.tidy else { return }
            self.onSwitchTidy?(!tidy.isOn)
        }
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = document
        addSubview(scroll)
        [instructionsHeading, editInstructionsButton, instructionsRow, noInstructions, writeInstructionsButton].forEach(instructionsSection.addSubview)
        [pluginsHeading, addPluginButton].forEach(pluginsSection.addSubview)
        [toolsHeading, addToolButton, noTools, sharedTools].forEach(toolsSection.addSubview)
        [skillsHeading, addSkillButton, noSkills].forEach(skillsSection.addSubview)
        [foldersHeading, addFolderButton, noFolders, addFirstFolderButton].forEach(foldersSection.addSubview)
        [allowedHeading, noAllowed].forEach(allowedSection.addSubview)
        [aboutHeading, aboutLabel, coordinatorLabel].forEach(aboutSection.addSubview)
        [memoryHeading, newNoteButton, noMemory, tidyLabel, tidyNowButton, undoTidyButton, allowTidyButton, earlierSetsButton,
         tidyOffButton, forgetMemoryButton].forEach(memorySection.addSubview)
        document.addSubview(rules)
        [instructionsSection, pluginsSection, toolsSection, skillsSection, foldersSection, modelsSection, allowedSection, memorySection, aboutSection].forEach(document.addSubview)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func heading(_ text: String) -> NSTextField {
        ScribbleLabels.body(text, size: 15, swatch: .ink, weight: .semibold)
    }

    func apply(_ model: Model) {
        guard model != self.model || folderRows.count != model.folders.count else { return }
        self.model = model
        keyed.update {
            showRows(model)
            return (model.instructions.isEmpty ? [] : [instructionsRow]) + pluginRows + toolRows + skillRows + folderRows + allowedRows + memoryRows
        }
        let hasInstructions = !model.instructions.isEmpty
        instructionsRow.isHidden = !hasInstructions
        editInstructionsButton.isHidden = !hasInstructions || model.isArchived
        noInstructions.isHidden = hasInstructions
        writeInstructionsButton.isHidden = hasInstructions || model.isArchived
        instructionsSection.setAccessibilityValue(model.instructions)
        sharedTools.isHidden = model.isArchived
        sharedTools.apply(project: model.project, off: model.sharedOff)
        pluginsSection.isHidden = model.plugins.isEmpty
        addPluginButton.isHidden = model.isArchived
        pluginsSection.setAccessibilityValue("\(model.plugins.count)")
        noTools.stringValue = model.plugins.isEmpty ? Self.noToolsWords : "None of your own."
        noTools.setAccessibilityLabel(noTools.stringValue)
        noTools.isHidden = !model.tools.isEmpty
        addToolButton.isHidden = model.isArchived
        toolsSection.setAccessibilityValue("\(model.tools.count)")
        modelsSection.apply(model.models, isReadOnly: model.isArchived)
        modelsSection.isHidden = model.models.isEmpty
        noSkills.isHidden = !model.skills.isEmpty
        addSkillButton.isHidden = model.isArchived
        skillsSection.setAccessibilityValue("\(model.skills.count)")
        noFolders.isHidden = !model.folders.isEmpty
        addFirstFolderButton.isHidden = !model.folders.isEmpty
        addFolderButton.isHidden = model.folders.isEmpty
        noAllowed.isHidden = !model.allowed.isEmpty
        noMemory.isHidden = !model.memory.isEmpty
        forgetMemoryButton.isHidden = model.memory.isEmpty
        newNoteButton.isHidden = model.isArchived
        memorySection.setAccessibilityValue("\(model.memory.filter { !$0.isIndex }.count)")
        tidyLabel.stringValue = model.tidy?.line ?? ""
        tidyLabel.setAccessibilityValue(model.tidy?.line ?? "")
        tidyLabel.isHidden = model.tidy == nil
        tidyNowButton.isHidden = !(model.tidy?.canTidyNow ?? false) || model.tidy?.needsRule == true || model.isArchived
        undoTidyButton.isHidden = !(model.tidy?.canUndo ?? false)
        allowTidyButton.isHidden = !(model.tidy?.needsRule ?? false) || model.isArchived
        earlierSetsButton.isHidden = model.tidy == nil || model.tidy?.isRunning == true
        tidyOffButton.isHidden = model.tidy == nil || model.isArchived
        tidyOffButton.title = model.tidy?.isOn == false ? "Turn on" : "Turn off"
        aboutLabel.stringValue = model.about
        aboutLabel.setAccessibilityValue(model.about)
        coordinatorLabel.stringValue = model.coordinator
        coordinatorLabel.setAccessibilityValue(model.coordinator)
        foldersSection.setAccessibilityValue("\(model.folders.count)")
        allowedSection.setAccessibilityValue("\(model.allowed.count)")
        aboutSection.setAccessibilityValue(model.about)
        needsLayout = true
    }

    private func showRows(_ model: Model) {
        instructionsRow.show(model.instructions)
        instructionsRow.onOpen = model.isArchived ? nil : { [weak self] in self?.onEditInstructions?() }
        // (Project marketplace)
        if pluginRows.map(\.itemID) != model.plugins.map(\.id) {
            pluginRows.forEach { $0.removeFromSuperview() }
            pluginRows = model.plugins.enumerated().map { index, item in
                let row = ProjectPluginRowView(item: item, identifier: "aere.context.plugins.\(index)")
                let id = item.id
                row.onDelete = { [weak self] in self?.onRemovePlugin?(id) }
                row.onUpdate = { [weak self] in self?.onUpdatePlugin?(id) }
                row.onCheck = { [weak self] in self?.onCheckPlugin?(id) }
                row.onSwitch = { [weak self] isOn in self?.onSwitchPlugin?(id, isOn) }
                row.onAction = { [weak self] in self?.onSignInPlugin?(id) }
                row.onSignOut = { [weak self] in self?.onSignOutPlugin?(id) }
                pluginsSection.addSubview(row)
                return row
            }
        }
        for (row, item) in zip(pluginRows, model.plugins) {
            let id = item.id
            row.isReadOnly = model.isArchived
            row.onOpen = model.isArchived ? nil : { [weak self] in self?.onOpenPlugin?(id) }
            row.apply(item)
        }
        // (Project tools) Rows are kept while the same tools are shown, so a redraw doesn't lose the keyboard's place.
        if toolRows.map(\.itemID) != model.tools.map(\.id.uuidString) {
            toolRows.forEach { $0.removeFromSuperview() }
            toolRows = model.tools.enumerated().map { index, item in
                let row = ProjectToolRowView(item: item, identifier: "aere.context.tools.\(index)")
                let id = item.id
                row.onDelete = { [weak self] in self?.onRemoveTool?(id) }
                row.onCheck = { [weak self] in self?.onCheckTool?(id) }
                row.onSwitch = { [weak self] isOn in self?.onSwitchTool?(id, isOn) }
                row.onMoveBack = { [weak self] in self?.onMoveBackTool?(id) }
                row.onAction = { [weak self] in self?.onSignInTool?(id) }
                row.onSignOut = { [weak self] in self?.onSignOutTool?(id) }
                toolsSection.addSubview(row)
                return row
            }
        }
        for (row, item) in zip(toolRows, model.tools) {
            let id = item.id
            row.isReadOnly = model.isArchived
            row.onOpen = model.isArchived ? nil : { [weak self] in self?.onEditTool?(id) }
            row.apply(item)
        }
        // (Project skills)
        if skillRows.map(\.itemID) != model.skills.map(\.id) {
            skillRows.forEach { $0.removeFromSuperview() }
            skillRows = model.skills.enumerated().map { index, skill in
                let row = ProjectSkillRowView(skill: skill, identifier: "aere.context.skills.\(index)")
                let id = skill.id
                row.onOpen = { [weak self] in self?.onOpenSkill?(id) }
                row.onShowInFinder = { [weak self] in self?.onShowSkillInFinder?(id) }
                row.onSwitch = { [weak self] isOn in self?.onSwitchSkill?(id, isOn) }
                row.onDelete = { [weak self] in self?.onRemoveSkill?(id) }
                skillsSection.addSubview(row)
                return row
            }
        }
        for (row, skill) in zip(skillRows, model.skills) {
            row.isReadOnly = model.isArchived
            row.apply(skill)
        }
        if folderRows.map(\.itemID) != model.folders.map(\.path) {
            folderRows.forEach { $0.removeFromSuperview() }
            folderRows = model.folders.enumerated().map { index, folder in
                let row = ProjectFolderRowView(identifier: "aere.context.folder.\(index)", path: folder.path)
                row.onDelete = { [weak self] in self?.onRemoveFolder?(index) }
                row.onMode = { [weak self] mode in self?.onMode?(index, mode) }
                row.onLocate = { [weak self] in self?.onLocate?(index) }
                row.onShowInFinder = { [weak self] in self?.onShowInFinder?(index) }
                foldersSection.addSubview(row)
                return row
            }
        }
        for (row, folder) in zip(folderRows, model.folders) { row.apply(folder, missing: model.missing.contains(folder.path)) }
        allowedRows.forEach { $0.removeFromSuperview() }
        allowedRows = model.allowed.map { rule in
            let row = ProjectAllowedRowView(rule: rule)
            row.onDelete = { [weak self] in self?.onRevoke?(rule.kind) }
            allowedSection.addSubview(row)
            return row
        }
        // (Project memory) Rows are kept while the same notes are shown, so a redraw doesn't lose the keyboard's place.
        if memoryRows.map(\.itemID) != model.memory.map(\.file) {
            memoryRows.forEach { $0.removeFromSuperview() }
            memoryRows = model.memory.enumerated().map { index, item in
                let row = ProjectMemoryRowView(item: item, identifier: "aere.context.memory.\(index)")
                let file = item.file
                row.onOpen = { [weak self] in self?.onOpenNote?(file) }
                if !item.isIndex {
                    row.onRename = { [weak self, weak row] in
                        guard let self, let row else { return }
                        self.onRenameNote?(file, row)
                    }
                    row.onDelete = { [weak self] in self?.onDeleteNote?(file) }
                }
                row.onShowInFinder = { [weak self] in self?.onShowMemoryInFinder?(file) }
                row.versions = { [weak self] in self?.noteVersions?(file) ?? [] }
                row.onRestore = { [weak self] url in self?.onRestoreNote?(file, url) }
                memorySection.addSubview(row)
                return row
            }
        }
        for (row, item) in zip(memoryRows, model.memory) { row.apply(item) }
    }

    /// The empty-folders line (tests).
    var noFoldersLine: String? { noFolders.isHidden ? nil : noFolders.stringValue }
    var noInstructionsLine: String? { noInstructions.isHidden ? nil : noInstructions.stringValue }
    var noToolsLine: String? { noTools.isHidden ? nil : noTools.stringValue }
    var noSkillsLine: String? { noSkills.isHidden ? nil : noSkills.stringValue }
    var noAllowedLine: String? { noAllowed.isHidden ? nil : noAllowed.stringValue }
    var noMemoryLine: String? { noMemory.isHidden ? nil : noMemory.stringValue }
    /// The background tidy's line (tests).
    var tidyLine: String? { tidyLabel.isHidden ? nil : tidyLabel.stringValue }

    /// (Project memory, part 3) "Earlier sets…": the memory before each tidy and each put back, to put back.
    private func showEarlierSets() {
        let sets = earlierSets?() ?? []
        let menu = NSMenu()
        menu.autoenablesItems = false
        if sets.isEmpty {
            let item = NSMenuItem(title: "No earlier sets yet", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        for (index, set) in sets.enumerated() {
            menu.addAction("Put Back the Memory of \(set.title)", "aere.context.memory.set.\(index)") { [weak self] in
                self?.onPutBackSet?(set.name)
            }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: earlierSetsButton.bounds.maxY + 4), in: earlierSetsButton)
    }
    var aboutText: String { aboutLabel.stringValue }

    // MARK: Dropping folders

    private func folders(in sender: NSDraggingInfo) -> [URL] {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { AgentWorkplaceMemory.isFolder($0.path) }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !model.isArchived, !folders(in: sender).isEmpty else { return [] }
        dropping = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { dropping = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropping = false
        let urls = folders(in: sender)
        guard !urls.isEmpty else { return false }
        onAddFolders?(urls)
        return true
    }

    // MARK: Layout

    /// The marketplace's, the Tools or the Skills section, inside its own view; how high it is.
    private func layOutKit(_ heading: NSTextField, _ add: ProjectTextLinkButton, empty: NSTextField, rows: [ProjectKitItemView],
                           width: CGFloat) -> CGFloat {
        heading.frame = NSRect(x: 0, y: 0, width: width - 80, height: 22)
        add.frame = NSRect(x: width - add.preferredWidth, y: 0, width: add.preferredWidth, height: 22)
        guard !rows.isEmpty else {
            let height = ceil(empty.sizeThatFits(NSSize(width: width, height: 120)).height)
            empty.frame = NSRect(x: 0, y: Self.headingHeight, width: width, height: height)
            return Self.headingHeight + height
        }
        var y = Self.headingHeight
        for row in rows {
            row.frame = NSRect(x: -6, y: y, width: width + 12, height: ProjectKitItemView.preferredHeight)
            y += ProjectKitItemView.preferredHeight + 2
        }
        return y
    }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        let pad = Self.padding
        let width = max(120, scroll.contentSize.width)
        let inner = width - 2 * pad
        var y: CGFloat = 22
        var ruleYs: [CGFloat] = []
        /// Closes a section that ends at `end`.
        func next(_ end: CGFloat) {
            ruleYs.append(end + Self.sectionGap / 2)
            y = end + Self.sectionGap
        }

        // Instructions.
        var sy = Self.headingHeight
        instructionsHeading.frame = NSRect(x: 0, y: 0, width: inner - 80, height: 22)
        editInstructionsButton.frame = NSRect(x: inner - editInstructionsButton.preferredWidth, y: 0, width: editInstructionsButton.preferredWidth, height: 22)
        if model.instructions.isEmpty {
            let height = ceil(noInstructions.sizeThatFits(NSSize(width: inner, height: 120)).height)
            noInstructions.frame = NSRect(x: 0, y: sy, width: inner, height: height)
            sy += height
            if !writeInstructionsButton.isHidden {
                writeInstructionsButton.frame = NSRect(x: 0, y: sy + 4, width: writeInstructionsButton.preferredWidth, height: 22)
                sy += 26
            }
        } else {
            let height = instructionsRow.height(width: inner)
            instructionsRow.frame = NSRect(x: 0, y: sy, width: inner, height: height)
            sy += height
        }
        instructionsSection.frame = NSRect(x: pad, y: y, width: inner, height: sy)
        next(y + sy)

        // From the marketplace.
        if !pluginsSection.isHidden {
            sy = layOutKit(pluginsHeading, addPluginButton, empty: noPlugins, rows: pluginRows, width: inner)
            pluginsSection.frame = NSRect(x: pad, y: y, width: inner, height: sy)
            next(y + sy)
        }

        // Tools.
        sy = layOutKit(toolsHeading, addToolButton, empty: noTools, rows: toolRows, width: inner)
        if !sharedTools.isHidden {
            let height = sharedTools.height(width: inner)
            sharedTools.frame = NSRect(x: 0, y: sy + 6, width: inner, height: height)
            sy += 6 + height
        }
        toolsSection.frame = NSRect(x: pad, y: y, width: inner, height: sy)
        next(y + sy)

        // Skills.
        sy = layOutKit(skillsHeading, addSkillButton, empty: noSkills, rows: skillRows, width: inner)
        skillsSection.frame = NSRect(x: pad, y: y, width: inner, height: sy)
        next(y + sy)

        // Folders.
        sy = 0
        foldersHeading.frame = NSRect(x: 0, y: sy, width: inner - 80, height: 22)
        let addWidth = addFolderButton.preferredWidth
        addFolderButton.frame = NSRect(x: inner - addWidth, y: sy, width: addWidth, height: 22)
        sy += Self.headingHeight
        if model.folders.isEmpty {
            noFolders.frame = NSRect(x: 0, y: sy, width: inner, height: 38)
            sy += 40
            addFirstFolderButton.frame = NSRect(x: 0, y: sy, width: addFirstFolderButton.preferredWidth, height: 22)
            sy += 26
        }
        for row in folderRows {
            let h = row.preferredHeight
            row.frame = NSRect(x: -6, y: sy, width: inner + 12, height: h)
            sy += h + 4
        }
        foldersSection.frame = NSRect(x: pad, y: y, width: inner, height: sy)
        next(y + sy)

        // Models.
        if !model.models.isEmpty {
            modelsSection.frame = NSRect(x: pad, y: y, width: inner, height: modelsSection.preferredHeight)
            next(y + modelsSection.preferredHeight)
        }

        // Allowed without asking.
        sy = 0
        allowedHeading.frame = NSRect(x: 0, y: sy, width: inner, height: 22)
        sy += Self.headingHeight
        if model.allowed.isEmpty {
            noAllowed.frame = NSRect(x: 0, y: sy, width: inner, height: 34)
            sy += 34
        }
        for row in allowedRows {
            row.frame = NSRect(x: -6, y: sy, width: inner + 12, height: 34)
            sy += 36
        }
        allowedSection.frame = NSRect(x: pad, y: y, width: inner, height: sy)
        next(y + sy)

        // Memory.
        sy = 0
        memoryHeading.frame = NSRect(x: 0, y: sy, width: inner - 100, height: 22)
        let newWidth = newNoteButton.preferredWidth
        newNoteButton.frame = NSRect(x: inner - newWidth, y: sy, width: newWidth, height: 22)
        sy += Self.headingHeight
        if model.memory.isEmpty {
            let height = ceil(noMemory.sizeThatFits(NSSize(width: inner, height: 120)).height)
            noMemory.frame = NSRect(x: 0, y: sy, width: inner, height: height)
            sy += height + 6
        }
        for row in memoryRows {
            row.frame = NSRect(x: -6, y: sy, width: inner + 12, height: ProjectMemoryRowView.preferredHeight)
            sy += ProjectMemoryRowView.preferredHeight + 2
        }
        if model.tidy != nil {
            tidyLabel.frame = NSRect(x: 0, y: sy + 4, width: inner, height: 32)
            sy += 38
            var x: CGFloat = 0
            for button in [allowTidyButton, tidyNowButton, undoTidyButton, earlierSetsButton, tidyOffButton] where !button.isHidden {
                if x > 0, x + button.preferredWidth > inner {
                    x = 0
                    sy += 24
                }
                button.frame = NSRect(x: x, y: sy, width: button.preferredWidth, height: 22)
                x += button.preferredWidth + 12
            }
            sy += 26
        }
        if !model.memory.isEmpty {
            forgetMemoryButton.frame = NSRect(x: 0, y: sy + 4, width: forgetMemoryButton.preferredWidth, height: 22)
            sy += 30
        }
        memorySection.frame = NSRect(x: pad, y: y, width: inner, height: sy)
        next(y + sy)

        // About.
        sy = 0
        aboutHeading.frame = NSRect(x: 0, y: sy, width: inner, height: 22)
        sy += Self.headingHeight
        aboutLabel.frame = NSRect(x: 0, y: sy, width: inner, height: 32)
        aboutLabel.sizeToFit()
        aboutLabel.frame.size.width = inner
        sy += aboutLabel.frame.height + 4
        coordinatorLabel.frame = NSRect(x: 0, y: sy, width: inner, height: 32)
        coordinatorLabel.sizeToFit()
        coordinatorLabel.frame.size.width = inner
        sy += coordinatorLabel.frame.height
        aboutSection.frame = NSRect(x: pad, y: y, width: inner, height: sy)
        y += sy + 24

        document.frame = NSRect(x: 0, y: 0, width: width, height: max(scroll.contentSize.height, y))
        rules.frame = NSRect(x: pad, y: 0, width: inner, height: y)
        rules.ys = ruleYs
    }

    override func draw(_ dirtyRect: NSRect) {
        guard dropping, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let box = bounds.insetBy(dx: 8, dy: 8)
        ctx.addPath(ScribblePen.roughRoundedRect(box, radius: 10, seed: 7, wobble: 0.5, outline: true).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
        ctx.setLineWidth(1.6)
        ctx.setLineDash(phase: 0, lengths: [5, 4])
        ctx.strokePath()
    }
}

/// The quiet rules between the Context tab's sections.
private final class ProjectContextRules: FlippedDrawnView {
    var ys: [CGFloat] = [] { didSet { if ys != oldValue { needsDisplay = true } } }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(AereTheme.Swatch.rule.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance)))
        for y in ys { ctx.fill(CGRect(x: 0, y: y.rounded(), width: bounds.width, height: 1)) }
    }
}

/// A quiet text button ("+ Add", "Locate…", "Unarchive").
final class ProjectTextLinkButton: FlippedDrawnView {
    private let label = NSTextField(labelWithString: "")
    var onPress: (() -> Void)?
    var swatch: AereTheme.Swatch = .ink { didSet { label.textColor = swatch.nsColor } }

    init(title: String, identifier: String, size: CGFloat = 12.5, isQuiet: Bool = false) {
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: title)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        label.stringValue = title
        label.font = AereTheme.nsBodyFont(size: size, weight: isQuiet ? .medium : .semibold)
        if isQuiet { swatch = .inkSecondary }
        label.textColor = swatch.nsColor
        label.setAccessibilityElement(false)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var title: String {
        get { label.stringValue }
        set {
            label.stringValue = newValue
            setAccessibilityLabel(newValue)
            needsLayout = true
        }
    }
    var preferredWidth: CGFloat { ceil(label.attributedStringValue.size().width) + 8 }

    override func hitTest(_ point: NSPoint) -> NSView? { !isHidden && frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityPerformPress() -> Bool { onPress?(); return true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() } }
    /// (Tests) Presses it.
    func performClick(_ sender: Any?) { onPress?() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func layout() {
        super.layout()
        let h = ceil(label.fittingSize.height)
        label.frame = NSRect(x: 4, y: (bounds.height - h) / 2, width: bounds.width - 4, height: h)
    }
}

/// One project folder (the Context tab and the New project sheet): glyph, name, parent path, how threads work in it,
/// and `···` (Show in Finder, Own copy per thread / Work right in it, Remove from Project). Missing: "Can't find this
/// folder" and Locate….
final class ProjectFolderRowView: KeyedItemView {
    var onMode: ((AereProject.Folder.Mode) -> Void)?
    var onLocate: (() -> Void)?
    var onShowInFinder: (() -> Void)?
    /// The sheet's rows offer no Show in Finder / Locate (the folder was just picked).
    var inSheet = false {
        didSet {
            nameLabel.font = AereTheme.nsBodyFont(size: inSheet ? 13 : 15, weight: .medium)
            for label in [pathLabel, modeLabel] { label.font = AereTheme.nsBodyFont(size: inSheet ? 11 : 13) }
            needsLayout = true
        }
    }
    private(set) var folder = AereProject.Folder(path: "/", mode: .inPlace, isGit: false)
    private(set) var isMissing = false
    /// (2026-12-18, thread safety) A folder threads work right in (a plain folder, or a git folder set to "Work right in it").
    static let sharedLabel = "Threads share this folder"
    private let nameLabel = ScribbleLabels.body("", size: 15, swatch: .ink, weight: .medium)
    private let pathLabel = ScribbleLabels.body("", size: 13)
    private let modeLabel = ScribbleLabels.body("", size: 13)
    let moreButton: ScribbleIconButton
    let locateButton: ProjectTextLinkButton
    private let baseID: String
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }

    init(identifier: String, path: String) {
        baseID = identifier
        moreButton = ScribbleIconButton(glyph: .chevronDown, identifier: identifier + ".more", label: "Folder options")
        locateButton = ProjectTextLinkButton(title: "Locate…", identifier: identifier + ".locate", size: 11.5)
        super.init(itemID: path, kind: "folder")
        itemMenu = { [weak self] in self?.rowMenu() ?? ItemMenu() }
        ScribbleLabels.identify(self, identifier, label: "Folder")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        nameLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.lineBreakMode = .byTruncatingMiddle
        modeLabel.lineBreakMode = .byTruncatingTail
        moreButton.target = self
        moreButton.action = #selector(morePressed)
        moreButton.lineWidth = 1.3
        locateButton.onPress = { [weak self] in self?.onLocate?() }
        locateButton.swatch = .warningText
        [nameLabel, pathLabel, modeLabel, moreButton, locateButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func apply(_ folder: AereProject.Folder, missing: Bool) {
        self.folder = folder
        isMissing = missing
        nameLabel.stringValue = folder.name
        pathLabel.stringValue = ProjectSpaces.shortPath(folder.url.deletingLastPathComponent())
        if missing {
            modeLabel.stringValue = "Can't find this folder"
            modeLabel.textColor = AereTheme.Swatch.warningText.nsColor
        } else {
            // (2026-12-18, thread safety) A folder threads work right in is shared by all of them: said so.
            modeLabel.stringValue = folder.isGit && folder.mode == .ownCopy ? "Own copy per thread" : Self.sharedLabel
            modeLabel.textColor = AereTheme.Swatch.inkSecondary.nsColor
        }
        locateButton.isHidden = !missing || inSheet
        onOpen = inSheet ? nil : { [weak self] in missing ? self?.onLocate?() : self?.onShowInFinder?() }
        setAccessibilityLabel(folder.name)
        setAccessibilityValue([pathLabel.stringValue, modeLabel.stringValue].filter { !$0.isEmpty }.joined(separator: ", "))
        toolTip = folder.path
        needsLayout = true
        needsDisplay = true
    }

    private var nameHeight: CGFloat { inSheet ? 18 : 21 }
    private var lineHeight: CGFloat { inSheet ? 15 : 18 }
    var preferredHeight: CGFloat {
        let hasMode = !modeLabel.stringValue.isEmpty
        return inSheet ? (hasMode ? 58 : 44) : (hasMode ? 69 : 51)
    }

    /// The `···` menu, and the right-click.
    private func rowMenu() -> ItemMenu {
        var menu = ItemMenu()
        if !inSheet {
            menu.own.append(.action(.init("Show in Finder", "\(baseID).finder", isEnabled: !isMissing) { [weak self] in self?.onShowInFinder?() }))
            if isMissing { menu.own.append(.action(.init("Locate…", "\(baseID).locateItem") { [weak self] in self?.onLocate?() })) }
        }
        if folder.isGit {
            menu.own += [.separator,
                         .action(.init("Own copy per thread", "\(baseID).ownCopy", isOn: folder.mode == .ownCopy) { [weak self] in self?.onMode?(.ownCopy) }),
                         .action(.init("Work right in it", "\(baseID).inPlace", isOn: folder.mode == .inPlace) { [weak self] in self?.onMode?(.inPlace) })]
        }
        menu.delete = [.init(inSheet ? "Remove" : "Remove from Project", "\(baseID).remove") { [weak self] in self?.onDelete?() }]
        return menu
    }

    func menu() -> NSMenu { rowMenu().build() ?? NSMenu() }

    @objc private func morePressed() {
        menu().popUp(positioning: nil, at: NSPoint(x: moreButton.frame.minX, y: moreButton.frame.maxY + 2), in: self)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func layout() {
        super.layout()
        let x: CGFloat = 36
        let right = bounds.width - 34
        moreButton.frame = NSRect(x: right + 4, y: 10, width: 24, height: 24)
        nameLabel.frame = NSRect(x: x, y: 6, width: right - x - 4, height: nameHeight)
        pathLabel.frame = NSRect(x: x, y: 6 + nameHeight, width: right - x - 4, height: lineHeight)
        if !modeLabel.stringValue.isEmpty {
            let locate = locateButton.isHidden ? 0 : locateButton.preferredWidth + 6
            let y = 6 + nameHeight + lineHeight
            modeLabel.frame = NSRect(x: x, y: y, width: right - x - 4 - locate, height: lineHeight)
            locateButton.frame = NSRect(x: right - locate + 2, y: y - 3, width: locate - 6, height: 20)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        if hovering {
            ctx.addPath(ScribblePen.roughRoundedRect(bounds.insetBy(dx: 1, dy: 1), radius: 8, seed: AereTheme.seed(for: folder.path),
                                                     wobble: 0.35, outline: false).cgPath)
            ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.16) ?? .clear)
            ctx.fillPath()
        }
        ctx.addPath(ScribbleGlyph.folder.path(in: CGRect(x: 10, y: 9, width: 18, height: 18), seed: AereTheme.seed(for: folder.name)))
        ctx.setStrokeColor((isMissing ? AereTheme.Swatch.warningText : AereTheme.Swatch.ink).cgColor(dark: dark))
        ctx.setLineWidth(1.4)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}

/// One "without asking" rule and its ×.
final class ProjectAllowedRowView: KeyedItemView {
    let rule: ProjectContextView.Allowed
    private let label = ScribbleLabels.body("", size: 14, swatch: .ink)
    let revokeButton: ScribbleIconButton

    init(rule: ProjectContextView.Allowed) {
        self.rule = rule
        revokeButton = ScribbleIconButton(glyph: .close, identifier: "aere.context.allowed.\(rule.kind).revoke", label: "Take back “\(rule.name)”")
        super.init(itemID: rule.kind, kind: "rule")
        itemMenu = { [weak self] in
            ItemMenu(delete: [.init("Remove Permission", "aere.menu.allowed.revoke") { self?.onDelete?() }])
        }
        ScribbleLabels.identify(self, "aere.context.allowed.\(rule.kind)", label: rule.name)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        label.stringValue = rule.name
        label.lineBreakMode = .byTruncatingTail
        revokeButton.target = self
        revokeButton.action = #selector(revokePressed)
        revokeButton.lineWidth = 1.3
        revokeButton.toolTip = "Ask again before doing this"
        [label, revokeButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func revokePressed() { onDelete?() }

    override func layout() {
        super.layout()
        revokeButton.frame = NSRect(x: bounds.width - 30, y: (bounds.height - 22) / 2, width: 22, height: 22)
        label.frame = NSRect(x: 10, y: (bounds.height - 19) / 2, width: bounds.width - 46, height: 19)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.addPath(CGPath(roundedRect: bounds, cornerWidth: 9, cornerHeight: 9, transform: nil))
        ctx.setFillColor(AereTheme.Swatch.field.cgColor(dark: dark))
        ctx.fillPath()
    }
}

// MARK: - New thread card

/// The card under the panel's +: "What should this thread do?", the agent chip (last used), Start. Return starts,
/// Esc closes it.
final class ProjectNewThreadCard: FlippedDrawnView, NSTextFieldDelegate {
    var onStart: ((AgentPaneAgentKind, String) -> Void)?
    var onCancel: (() -> Void)?
    let taskField = NSTextField(string: "")
    let agentChip = ProjectAgentChip(frame: .zero)
    let startButton = ScribbleNSButton.make("Start", identifier: "aere.threads.newThread.start", style: .primary, target: nil, action: nil)
    private let titleLabel = ScribbleLabels.body("New thread", size: 12, swatch: .inkSecondary, weight: .bold)
    private(set) var agents: [AgentPaneAgentKind] = []
    private(set) var agent: AgentPaneAgentKind?

    static let placeholder = "What should this thread do?"

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.threads.newThread.card", label: "New thread")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        ScribbleLabels.makePlain(taskField, font: AereTheme.nsBodyFont(size: 13), multiline: true, placeholder: Self.placeholder)
        ScribbleLabels.identify(taskField, "aere.threads.newThread.task", label: Self.placeholder)
        taskField.delegate = self
        taskField.maximumNumberOfLines = 4
        taskField.lineBreakMode = .byWordWrapping
        taskField.cell?.wraps = true
        taskField.cell?.isScrollable = false
        agentChip.onChoose = { [weak self] kind in self?.choose(kind) }
        agentChip.agents = { [weak self] in self?.agents ?? [] }
        startButton.target = self
        startButton.action = #selector(startPressed)
        titleLabel.setAccessibilityElement(false)
        [titleLabel, taskField, agentChip, startButton].forEach(addSubview)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var mouseDownCanMoveWindow: Bool { false }
    /// A click on the card ends here. The list lies under it, and a release that nothing on the card took folded the
    /// group there (#2350).
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}

    func prepare(agents: [AgentPaneAgentKind], chosen: AgentPaneAgentKind?) {
        self.agents = agents
        agent = chosen.flatMap { agents.contains($0) ? $0 : nil } ?? agents.first
        taskField.stringValue = ""
        refresh()
    }

    func choose(_ kind: AgentPaneAgentKind) {
        agent = kind
        refresh()
    }

    func fill(_ kind: AgentPaneAgentKind, task: String) {
        if agents.contains(kind) { agent = kind }
        taskField.stringValue = task
        taskField.currentEditor()?.selectedRange = NSRange(location: (task as NSString).length, length: 0)
        refresh()
    }

    var task: String { taskField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func refresh() {
        agentChip.show(agent)
        startButton.isEnabled = agent != nil && !task.isEmpty
        needsLayout = true
    }

    var preferredHeight: CGFloat { 136 }

    func controlTextDidChange(_ obj: Notification) { refresh() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                textView.insertNewlineContinuingList()
                return true
            }
            startPressed()
            return true
        case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):  // ⌥Return
            textView.insertNewlineContinuingList()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            onCancel?()
            return true
        default:
            return false
        }
    }

    @objc func startPressed() {
        guard let agent, !task.isEmpty else { return }
        AgentPaneLastAgent.save(agent)
        onStart?(agent, task)
    }

    override func layout() {
        super.layout()
        let pad: CGFloat = 14
        let inner = bounds.width - 2 * pad - AereTheme.shadowOffset
        titleLabel.frame = NSRect(x: pad, y: 12, width: inner, height: 15)
        taskField.frame = NSRect(x: pad, y: 32, width: inner, height: 54)
        let bottom = bounds.height - AereTheme.shadowOffset - 12 - 28
        agentChip.frame = NSRect(x: pad - 2, y: bottom, width: min(inner - 90, agentChip.preferredWidth), height: 28)
        let size = startButton.intrinsicContentSize
        startButton.frame = NSRect(x: pad + inner - size.width + AereTheme.shadowOffset, y: bottom - 1, width: size.width, height: size.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let face = NSRect(x: 1, y: 1, width: bounds.width - AereTheme.shadowOffset - 2, height: bounds.height - AereTheme.shadowOffset - 2)
        ScribbleCardPainter.drawCard(ctx, rect: face, seed: 117, dark: dark, radius: 10)
    }
}

/// The agent chip: the agent's logo and name and ▾; a click lists the agents.
final class ProjectAgentChip: FlippedDrawnView {
    var onChoose: ((AgentPaneAgentKind) -> Void)?
    var agents: () -> [AgentPaneAgentKind] = { [] }
    private let logo = AgentBrandLogoView(logo: nil, size: 14)
    private let label = ScribbleLabels.body("", size: 12, swatch: .ink, weight: .medium)
    private(set) var kind: AgentPaneAgentKind?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.threads.newThread.agent", label: "Agent")
        setAccessibilityElement(true)
        setAccessibilityRole(.popUpButton)
        logo.setAccessibilityElement(false)
        label.setAccessibilityElement(false)
        [logo, label].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ kind: AgentPaneAgentKind?) {
        self.kind = kind
        logo.logo = kind.flatMap { AgentBrandLogo.forAgent($0.rawValue) }
        label.stringValue = kind.map { AereAgent(kind: $0).displayName } ?? "No agent set up"
        setAccessibilityValue(label.stringValue)
        needsLayout = true
        needsDisplay = true
    }

    var preferredWidth: CGFloat { ceil(label.attributedStringValue.size().width) + 8 + 14 + 6 + 22 }

    func menu() -> NSMenu {
        let menu = NSMenu()
        for kind in agents() {
            menu.addAction(AereAgent(kind: kind).displayName, "aere.threads.newThread.agent.\(kind.rawValue)") { [weak self] in
                self?.onChoose?(kind)
            }
            menu.items.last?.state = kind == self.kind ? .on : .off
        }
        return menu
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        menu().popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY + 2), in: self)
    }
    override func accessibilityPerformPress() -> Bool {
        menu().popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY + 2), in: self)
        return true
    }

    override func layout() {
        super.layout()
        logo.frame = NSRect(x: 8, y: (bounds.height - 14) / 2, width: 14, height: 14)
        label.frame = NSRect(x: 28, y: (bounds.height - 16) / 2, width: max(0, bounds.width - 28 - 18), height: 16)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.addPath(ScribblePen.roughRoundedRect(bounds.insetBy(dx: 1, dy: 1), radius: bounds.height / 2, seed: 23, wobble: 0.35, outline: true).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
        ctx.setLineWidth(1.1)
        ctx.strokePath()
        let cx = bounds.width - 12, cy = bounds.midY
        ctx.move(to: CGPoint(x: cx - 3.5, y: cy - 1.5)); ctx.addLine(to: CGPoint(x: cx, y: cy + 2)); ctx.addLine(to: CGPoint(x: cx + 3.5, y: cy - 1.5))
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
        ctx.setLineWidth(1.3)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }
}

//
//  ProjectContextActions.swift
//  Aere Browser
//
//  (Context tab redesign, 2026-12-26) What can be done with what a project is made of. The Context tab (`ProjectContextView`)
//  and the project's settings (`ProjectSettingsCard`) show the same things and do the same with them: both go through
//  `ProjectContextActions`, which the window fills in once (`wireProjectPage`), and both take their menus from the rows of
//  `ProjectContextRows`.
//

import AereAgentKit
import AppKit
import Foundation

@MainActor
final class ProjectContextActions {
    var popUpMenu: ((NSMenu, NSView) -> Void)?
    // (Project settings)
    /// Opens the project's settings at a page.
    var onOpenSettings: ((ProjectSettingsCard.Section) -> Void)?
    var onOpenInstructions: (() -> Void)?
    var onRenameProject: ((UUID, String) -> Void)?
    var onPickIcon: ((NSView) -> Void)?
    var onSwitchNotifications: ((Bool) -> Void)?
    var onArchive: (() -> Void)?
    var onUnarchive: (() -> Void)?
    var onDeleteProject: (() -> Void)?
    // (Project instructions)
    /// Saves the words. `before`: what they were when they were last looked at. Why it couldn't, or nil.
    var onSaveInstructions: ((_ text: String, _ before: String) -> String?)?
    var onDeleteInstructions: (() -> Void)?
    // (Project models)
    var onPressModel: ((ProjectModelRole, NSView) -> Void)?
    var onPressModelEffort: ((ProjectModelRole, NSView) -> Void)?
    var onResetModels: (() -> Void)?
    // (Project marketplace)
    var onOpenMarket: (() -> Void)?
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
    /// (From your agents) They are on screen now: what each agent has is read, and what is found comes with the next model.
    var onLookAtAgents: (() -> Void)?
    /// On or off here for one agent, or (nil) for every agent that can leave it out. False when it couldn't be saved.
    var onSwitchAgentItem: ((ProjectAgentItem, AgentPaneAgentKind?, Bool) -> Bool)?
    /// Settings ▸ Plugins & Skills, at an agent's page.
    var onOpenAgentSettings: ((AgentPaneAgentKind?) -> Void)?
    /// "Your own tool…" and "Skill folder…", without the marketplace.
    var onAddOwnTool: (() -> Void)?
    var onAddOwnSkill: (() -> Void)?
    var onMoveBackTool: ((UUID) -> Void)?
    var onEditTool: ((UUID) -> Void)?
    var onCheckTool: ((UUID) -> Void)?
    var onSwitchTool: ((UUID, Bool) -> Void)?
    var onRemoveTool: ((UUID) -> Void)?
    // (Project skills)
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
    // (Agents set up their project)
    var onAgentsMay: ((ProjectChanges.Rule) -> Void)?
    /// Undo (true) or Put Back.
    var onUndoChange: ((UUID, Bool) -> Void)?
    // (Project memory)
    var onNewNote: (() -> Void)?
    var onOpenNote: ((String) -> Void)?
    var onRenameNote: ((String, NSView) -> Void)?
    var onDeleteNote: ((String) -> Void)?
    var onRestoreNote: ((String, URL) -> Void)?
    var noteVersions: ((String) -> [(title: String, url: URL)])?
    var onShowMemoryInFinder: ((String?) -> Void)?
    /// Asks beside the view first.
    var onForgetMemory: ((NSView) -> Void)?
    var onTidyNow: (() -> Void)?
    var onUndoTidy: (() -> Void)?
    var onAllowTidy: (() -> Void)?
    var earlierSets: (() -> [(title: String, name: String)])?
    var onPutBackSet: ((String) -> Void)?
    var onSwitchTidy: ((Bool) -> Void)?
}

/// A row for each thing a project has, with everything it does. The settings show them; a tile or a line of the Context tab
/// only takes its row's menu, and does what the row does.
@MainActor
final class ProjectContextRows {
    typealias Model = ProjectContextView.Model

    let actions: ProjectContextActions
    private(set) var plugins: [ProjectPluginRowView] = []
    private(set) var tools: [ProjectToolRowView] = []
    private(set) var skills: [ProjectSkillRowView] = []
    private(set) var folders: [ProjectFolderRowView] = []
    private(set) var allowed: [ProjectAllowedRowView] = []
    private(set) var memory: [ProjectMemoryRowView] = []

    init(_ actions: ProjectContextActions) { self.actions = actions }

    /// Rows are kept while the same things are shown, so a redraw doesn't lose the keyboard's place.
    func show(_ model: Model) {
        let actions = actions
        if plugins.map(\.itemID) != model.plugins.map(\.id) {
            plugins = model.plugins.enumerated().map { index, item in
                let row = ProjectPluginRowView(item: item, identifier: "aere.context.plugins.\(index)"), id = item.id
                row.onDelete = { actions.onRemovePlugin?(id) }
                row.onUpdate = { actions.onUpdatePlugin?(id) }
                row.onCheck = { actions.onCheckPlugin?(id) }
                row.onSwitch = { actions.onSwitchPlugin?(id, $0) }
                row.onAction = { actions.onSignInPlugin?(id) }
                row.onSignOut = { actions.onSignOutPlugin?(id) }
                return row
            }
        }
        for (row, item) in zip(plugins, model.plugins) {
            let id = item.id
            row.isReadOnly = model.isArchived
            row.onOpen = model.isArchived ? nil : { actions.onOpenPlugin?(id) }
            row.apply(item)
        }
        if tools.map(\.itemID) != model.tools.map(\.id.uuidString) {
            tools = model.tools.enumerated().map { index, item in
                let row = ProjectToolRowView(item: item, identifier: "aere.context.tools.\(index)"), id = item.id
                row.onDelete = { actions.onRemoveTool?(id) }
                row.onCheck = { actions.onCheckTool?(id) }
                row.onSwitch = { actions.onSwitchTool?(id, $0) }
                row.onMoveBack = { actions.onMoveBackTool?(id) }
                row.onAction = { actions.onSignInTool?(id) }
                row.onSignOut = { actions.onSignOutTool?(id) }
                return row
            }
        }
        for (row, item) in zip(tools, model.tools) {
            let id = item.id
            row.isReadOnly = model.isArchived
            row.onOpen = model.isArchived ? nil : { actions.onEditTool?(id) }
            row.apply(item)
        }
        if skills.map(\.itemID) != model.skills.map(\.id) {
            skills = model.skills.enumerated().map { index, skill in
                let row = ProjectSkillRowView(skill: skill, identifier: "aere.context.skills.\(index)"), id = skill.id
                row.onOpen = { actions.onOpenSkill?(id) }
                row.onShowInFinder = { actions.onShowSkillInFinder?(id) }
                row.onSwitch = { actions.onSwitchSkill?(id, $0) }
                row.onDelete = { actions.onRemoveSkill?(id) }
                return row
            }
        }
        for (row, skill) in zip(skills, model.skills) {
            row.isReadOnly = model.isArchived
            row.apply(skill)
        }
        if folders.map(\.itemID) != model.folders.map(\.path) {
            folders = model.folders.enumerated().map { index, folder in
                let row = ProjectFolderRowView(identifier: "aere.context.folder.\(index)", path: folder.path)
                row.onDelete = { actions.onRemoveFolder?(index) }
                row.onMode = { actions.onMode?(index, $0) }
                row.onLocate = { actions.onLocate?(index) }
                row.onShowInFinder = { actions.onShowInFinder?(index) }
                return row
            }
        }
        for (row, folder) in zip(folders, model.folders) { row.apply(folder, missing: model.missing.contains(folder.path)) }
        if allowed.map(\.rule) != model.allowed {
            allowed = model.allowed.map { rule in
                let row = ProjectAllowedRowView(rule: rule)
                row.onDelete = { actions.onRevoke?(rule.kind) }
                return row
            }
        }
        if memory.map(\.itemID) != model.memory.map(\.file) {
            memory = model.memory.enumerated().map { index, item in
                let row = ProjectMemoryRowView(item: item, identifier: "aere.context.memory.\(index)"), file = item.file
                row.onOpen = { actions.onOpenNote?(file) }
                if !item.isIndex {
                    row.onRename = { [weak row] in
                        guard let row else { return }
                        actions.onRenameNote?(file, row.standIn ?? row)
                    }
                    row.onDelete = { actions.onDeleteNote?(file) }
                }
                row.onShowInFinder = { actions.onShowMemoryInFinder?(file) }
                row.versions = { actions.noteVersions?(file) ?? [] }
                row.onRestore = { actions.onRestoreNote?(file, $0) }
                return row
            }
        }
        for (row, item) in zip(memory, model.memory) { row.apply(item) }
    }
}

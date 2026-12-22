//
//  BrowserWindowController+ProjectModels.swift
//  Aere Browser
//
//  (Project models, 2026-12-22) The Context tab's Models section: its rows and the menu that changes one. The models
//  listed are the agent's own (as it last sent them), never a list of Aere's.
//

import AereAgentKit
import AppKit
import Foundation

extension BrowserWindowController {
    func wireProjectModels(_ context: ProjectContextView) {
        context.modelsSection.onPress = { [weak self] role, view in
            guard let self, let project = self.openProject, !project.isArchived else { return }
            self.popUpProjectMenu(self.projectModelMenu(role, for: project), from: view)
        }
    }

    /// The agent a project's rows are about: its coordinator's (its threads use it too unless told otherwise).
    private func modelAgent(of project: AereProject) -> AgentPaneAgentKind? {
        ProjectSpaces.coordinator(in: project.id)?.choice.kind ?? project.coordinator ?? AgentPaneLastAgent.load()
            ?? AgentPaneAgentKind.allCases.first { ProjectSpaces.availableKinds?.contains($0) ?? false }
    }

    func projectModelRows(for project: AereProject) -> [ProjectModelsView.Row] {
        // The Threads menu lists the agents set up here: look once if nobody has yet.
        if ProjectSpaces.availableKinds == nil, ProjectSpaces.availableKindsCheckedAt == nil { lookForAvailableAgents() }
        guard let kind = modelAgent(of: project) else { return [] }
        return ProjectModelRole.allCases.map { ProjectModels.row($0, kind, in: project.id) }
    }

    /// The coordinator's menu is its agent's models. Threads can use any agent, so theirs has the other agents set up here
    /// too, a submenu each.
    func projectModelMenu(_ role: ProjectModelRole, for project: AereProject) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        guard let main = modelAgent(of: project) else { return menu }
        addModels(of: main, role, project.id, to: menu)
        guard role == .thread else { return menu }
        let others = AgentPaneAgentKind.allCases.filter { $0 != main && ProjectSpaces.availableKinds?.contains($0) ?? false }
        guard !others.isEmpty else { return menu }
        menu.addItem(.separator())
        for kind in others {
            let submenu = NSMenu()
            submenu.autoenablesItems = false
            addModels(of: kind, role, project.id, to: submenu)
            menu.addSubmenu("\(AereAgent(kind: kind).displayName) Threads", "aere.context.models.agent.\(kind.rawValue)", submenu)
        }
        return menu
    }

    private func addModels(of kind: AgentPaneAgentKind, _ role: ProjectModelRole, _ project: UUID, to menu: NSMenu) {
        let agent = AereAgent(kind: kind).displayName
        let option = AgentPaneOptionsMemory.last(for: kind).first(where: \.isModel)
        let prefix = "aere.context.models.\(role.rawValue).\(kind.rawValue)"
        let pick = ProjectModels.picked(role, kind, in: project).flatMap { value in
            option.map { AgentPaneOptionsMemory.isValid(value, for: $0) } ?? true ? value : nil
        }
        let now = option.flatMap { option in
            ProjectModels.automatic(role, kind, from: option).map { ProjectModels.name(of: $0, in: option) }
        }
        let title = ProjectModels.hasAutomatic(kind) ? "Automatic" + (now.map { " (\($0))" } ?? "") : "Same as Other \(agent) Chats"
        menu.addAction(title, "\(prefix).automatic") { [weak self] in self?.pickProjectModel(nil, for: role, kind, in: project) }
            .state = pick == nil ? .on : .off
        menu.addItem(.separator())
        guard let option else {
            let note = NSMenuItem(title: "\(agent) lists its models once it has started", action: nil, keyEquivalent: "")
            note.isEnabled = false
            menu.addItem(note)
            return
        }
        for (index, choice) in option.choices.enumerated() {
            menu.addAction(choice.name, "\(prefix).\(index)") { [weak self] in
                self?.pickProjectModel(choice.value, for: role, kind, in: project)
            }
            .state = pick == choice.value ? .on : .off
        }
    }

    func pickProjectModel(_ value: String?, for role: ProjectModelRole, _ kind: AgentPaneAgentKind, in project: UUID) {
        let before = ProjectModels.picked(role, kind, in: project)
        ProjectModels.pick(value, for: role, kind, in: project)
        // The coordinator takes it at once; threads when they start or wake.
        if role == .coordinator, let chat = ProjectSpaces.coordinator(in: project), chat.choice.kind == kind {
            chat.takeProjectModel { ProjectModels.putBack(before, insteadOf: value, for: role, kind, in: project) }
        }
        refreshProjectDesk()
    }
}

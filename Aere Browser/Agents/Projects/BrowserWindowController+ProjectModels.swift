//
//  BrowserWindowController+ProjectModels.swift
//  Aere Browser
//
//  (Project models, 2026-12-22) The Models in a project's settings: its rows and the menu that changes one. The models
//  listed are the agent's own (as it last sent them), never a list of Aere's.
//

import AereAgentKit
import AppKit
import Foundation

extension BrowserWindowController {
    func wireProjectModels(_ context: ProjectContextActions) {
        context.onPressModel = { [weak self] role, view in
            guard let self, let project = self.openProject, !project.isArchived else { return }
            self.popUpProjectMenu(self.projectModelMenu(role, for: project), from: view)
        }
        context.onPressModelEffort = { [weak self] role, view in
            guard let self, let project = self.openProject, !project.isArchived else { return }
            self.popUpProjectMenu(self.projectEffortMenu(role, for: project), from: view)
        }
        context.onResetModels = { [weak self] in
            guard let self, let project = self.openProject, !project.isArchived else { return }
            ProjectModels.clearCustomModels(in: project.id)
            self.refreshProjectDesk()
        }
    }

    func projectModelRows(for project: AereProject) -> [ProjectModelsView.Row] {
        // The Threads menu lists the agents set up here: look once if nobody has yet.
        if ProjectSpaces.availableKinds == nil, ProjectSpaces.availableKindsCheckedAt == nil { lookForAvailableAgents() }
        // Silently refresh any ready harness whose cached options are stale (catches external CLI sign-ins).
        RemoteHostOptions.refreshStaleAgents()
        return ProjectModelRole.allCases.compactMap { role in
            ProjectModels.agent(for: role, of: project).map { ProjectModels.row(role, $0, in: project.id) }
        }
    }

    /// The coordinator's menu is its agent's models. Threads can use any agent, so theirs has the other agents set up here
    /// too, a submenu each. What is picked there is the threads' agent and model at once, so one row in all of it is ticked
    /// (and the submenu it is in).
    func projectModelMenu(_ role: ProjectModelRole, for project: AereProject) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        guard let main = ProjectModels.agent(of: project) else { return menu }
        let used = ProjectModels.agent(for: role, of: project)
        addModels(of: main, role, project.id, to: menu, isUsed: main == used)
        guard role == .thread else { return menu }
        let others = AgentPaneAgentKind.allCases.filter { $0 != main && ($0 == used || ProjectSpaces.availableKinds?.contains($0) ?? false) }
        guard !others.isEmpty else { return menu }
        menu.addItem(.separator())
        for kind in others {
            let submenu = NSMenu()
            submenu.autoenablesItems = false
            addModels(of: kind, role, project.id, to: submenu, isUsed: kind == used)
            menu.addSubmenu("\(AereAgent(kind: kind).displayName) Threads", "aere.context.models.agent.\(kind.rawValue)", submenu)
            menu.items.last?.state = kind == used ? .on : .off
        }
        return menu
    }

    private func addModels(of kind: AgentPaneAgentKind, _ role: ProjectModelRole, _ project: UUID, to menu: NSMenu, isUsed: Bool) {
        let prefix = "aere.context.models.\(role.rawValue).\(kind.rawValue)"
        let pick = ProjectModels.picked(role, kind, in: project)
        ProjectModelMenus.addGroupedModels(of: kind, role: role, prefix: prefix, pick: pick, isUsed: isUsed, to: menu) { [weak self] value in
            self?.pickProjectModel(value, for: role, kind, in: project)
        }
    }

    func projectEffortMenu(_ role: ProjectModelRole, for project: AereProject) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        guard let kind = ProjectModels.agent(for: role, of: project),
              let modelValue = ProjectModels.effectiveModelValue(for: role, kind, in: project.id),
              let effortOpt = AgentPaneOptionsMemory.effortOption(for: kind, model: modelValue) else { return menu }
        let prefix = "aere.context.models.\(role.rawValue).effort.\(kind.rawValue)"
        let pick = ProjectModels.pickedEffort(role, kind, model: modelValue, in: project.id)
        ProjectModelMenus.addEffortChoices(for: effortOpt, prefix: prefix, pick: pick, to: menu) { [weak self] value in
            ProjectModels.useEffort(value, for: role, kind, model: modelValue, in: project.id)
            self?.refreshProjectDesk()
        }
        return menu
    }

    func pickProjectModel(_ value: String?, for role: ProjectModelRole, _ kind: AgentPaneAgentKind, in project: UUID) {
        ProjectModels.use(value, for: role, kind, in: project)
        refreshProjectDesk()
    }
}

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
    }

    func projectModelRows(for project: AereProject) -> [ProjectModelsView.Row] {
        // The Threads menu lists the agents set up here: look once if nobody has yet.
        if ProjectSpaces.availableKinds == nil, ProjectSpaces.availableKindsCheckedAt == nil { lookForAvailableAgents() }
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
            .state = isUsed && pick == nil ? .on : .off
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
            .state = isUsed && pick == choice.value ? .on : .off
        }
    }

    func pickProjectModel(_ value: String?, for role: ProjectModelRole, _ kind: AgentPaneAgentKind, in project: UUID) {
        ProjectModels.use(value, for: role, kind, in: project)
        refreshProjectDesk()
    }
}

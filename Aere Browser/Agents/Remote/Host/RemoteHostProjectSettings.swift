//
//  RemoteHostProjectSettings.swift
//  Aere Browser
//
//  (iPhone, 2026-12-25) A project of this Mac, muted, archived and set up from a phone: what its Context tab and its menu do here, with
//  nothing coming forward on this Mac's screen (docs/features/iphone-app.md).
//

import AereAgentKit
import Foundation

@MainActor
enum RemoteHostProjectSettings {
    private static let gone = "This project isn\u{2019}t open on that Mac any more."

    static func look(at id: UUID) async -> RemoteProjectSettings? {
        // (Which agents are ready here is looked up when a device connects, and that may still be under way.)
        if RemoteHostProjects.agents == nil { await RemoteHostProjects.lookForAgents() }
        guard RemoteHostChats.isOpen(id), let project = AereProjects.project(id) else { return nil }
        return RemoteProjectSettings(instructions: ProjectInstructions.text(in: id), most: ProjectInstructions.maxLength, models: models(of: project))
    }

    static func change(_ change: RemoteProjectChange) async -> String? {
        switch change {
        case .mute(let id, let muted):
            guard RemoteHostChats.isOpen(id) else { return gone }
            if ProjectSpaces.isMuted(id) != muted { ProjectSpaces.setMuted(id, muted) }
        case .archive(let id):
            // (Asked once more after a line that broke, or archived here meanwhile.)
            guard RemoteHostChats.isOpen(id) else { return nil }
            archive(id)
        case .instruct(let id, let text, let before):
            guard RemoteHostChats.isOpen(id) else { return gone }
            // (Nothing but spaces is kept as none.)
            let now = ProjectInstructions.text(in: id), text = text.allSatisfy(\.isWhitespace) ? "" : text
            guard now != text else { return nil }
            guard now == (before.allSatisfy(\.isWhitespace) ? "" : before) else { return "The instructions were changed on that Mac meanwhile. Save again to replace them." }
            if let problem = ProjectInstructions.problem(text) { return problem }
            guard ProjectInstructions.save(text, in: id) else { return ProjectKit.saveFailure }
            // One that shows a new chat of it starts that one again, with them.
            for browser in AereAppController.shared.browserControllers where !browser.isIncognito && browser.hasAgentPaneController { browser.projectKitChanged(in: id, says: false) }
        case .model(let id, let option, let value):
            guard RemoteHostChats.isOpen(id), let project = AereProjects.project(id) else { return gone }
            guard let (role, kind) = part(option), let offered = models(of: project).first(where: { $0.id == option }), offered.takes(value) else {
                return "That model isn\u{2019}t offered any more."
            }
            if offered.value != value { ProjectModels.use(value.isEmpty ? nil : value, for: role, kind, in: id) }
        default: return RemotePhoneLimits.onlyOnTheMac
        }
        return nil
    }

    /// As `BrowserWindowController.archiveProject`: a page of it that is on screen here stays, readable, and says so.
    private static func archive(_ id: UUID) {
        let app = AereAppController.shared, browsers = app.browserControllers.filter { !$0.isIncognito }
        AereProjects.edit(id) { $0.isArchived = true }
        let shown = Set(browsers.filter { $0.showsProjectPage && $0.openProjectID == id }.map(\.currentSpace.id))
        for space in app.workspace?.spaces ?? [] where AereProjects.openProject(in: space.id) == id && !shown.contains(space.id) { AereProjects.setOpenProject(nil, in: space.id) }
        for browser in browsers {
            if browser.hasAgentPaneController { browser.agentPaneController.projectContextChanged() }
            browser.refreshProjectDesk()
        }
    }

    // MARK: Models

    /// The coordinator's, and one for the threads of each agent that is ready here: that of the project's own agent first.
    private static func models(of project: AereProject) -> [RemoteOption] {
        let ready = RemoteHostProjects.ready.map(\.kind)
        guard let main = ProjectModels.agent(of: project) ?? ready.first else { return [] }
        return ([(ProjectModelRole.coordinator, main), (.thread, main)] + ready.filter { $0 != main }.map { (.thread, $0) }).compactMap { role, kind in
            option(role, kind, in: project.id, name: role == .coordinator || kind == main ? role.title : "\(AereAgent(kind: kind).displayName) threads")
        }
    }

    /// Nil: its agent hasn't said yet which models it has.
    private static func option(_ role: ProjectModelRole, _ kind: AgentPaneAgentKind, in project: UUID, name: String) -> RemoteOption? {
        guard let option = AgentPaneOptionsMemory.last(for: kind).first(where: \.isModel) else { return nil }
        let itself = ProjectModels.automatic(role, kind, from: option).map { ProjectModels.name(of: $0, in: option) }
        let first = RemoteOption.Choice(value: "", name: ProjectModels.hasAutomatic(kind) ? "Automatic" + (itself.map { " (\($0))" } ?? "") : "Same as other \(AereAgent(kind: kind).displayName) chats")
        let pick = ProjectModels.picked(role, kind, in: project).flatMap { AgentPaneOptionsMemory.isValid($0, for: option) ? $0 : nil }
        var choices = option.choices.prefix(RemoteOption.maxChoices).map { choice in
            RemoteOption.Choice(value: choice.value, name: choice.name, line: choice.description.map { AgentAttentionCaption.singleLine($0, limit: 160) }, group: choice.group)
        }
        if let pick, !choices.contains(where: { $0.value == pick }) { choices.append(.init(value: pick, name: ProjectModels.name(of: pick, in: option))) }
        return RemoteOption(id: "\(role.rawValue).\(kind.rawValue)", name: name, kind: "model", value: pick ?? "", choices: [first] + choices)
    }

    private static func part(_ option: String) -> (ProjectModelRole, AgentPaneAgentKind)? {
        let parts = option.split(separator: ".", maxSplits: 1).map(String.init)
        guard parts.count == 2, let role = ProjectModelRole(rawValue: parts[0]), let kind = AgentPaneAgentKind(rawValue: parts[1]) else { return nil }
        return (role, kind)
    }
}

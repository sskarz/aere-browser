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
        RemoteHostOptions.refreshStaleAgents()
        guard RemoteHostChats.isOpen(id), let project = AereProjects.project(id) else { return nil }
        RemoteHostPlugins.glance()
        ProjectAgentItems.tidy(id)
        return settings(of: project)
    }

    static func settings(of project: AereProject) -> RemoteProjectSettings {
        var settings = RemoteProjectSettings(instructions: ProjectInstructions.text(in: project.id), most: ProjectInstructions.maxLength, models: models(of: project),
                              folders: project.folders.map(folder), parts: parts(of: project.id),
                              allowed: ProjectCoordinator.allowedKinds(in: project.id).map { .init(id: $0, name: ProjectCoordinator.kindName($0).replacing("`", with: "")) }, agentItems: RemoteHostPlugins.items(in: project.id))
        if RemoteHostPlugins.isReadingItems { settings.isReadingAgentItems = true }
        settings.agentsMay = ProjectChanges.rule(in: project.id).rawValue
        settings.changes = ProjectChanges.listed(in: project.id)
        settings.usesCustomModels = ProjectModels.hasCustomModels(in: project.id)
        let efforts = modelEfforts(of: project)
        settings.modelEfforts = efforts.isEmpty ? nil : efforts
        return settings
    }

    static func change(_ change: RemoteProjectChange) async -> String? {
        switch change {
        case .mute(let id, let muted):
            guard RemoteHostChats.isOpen(id) else { return gone }
            if ProjectSpaces.isMuted(id) != muted { ProjectSpaces.setMuted(id, muted) }
        case .unarchive(let id):
            guard let project = AereProjects.project(id) else { return gone }
            guard project.isArchived else { return nil }
            AereProjects.edit(id) { $0.isArchived = false }
            showAnew()
        case .icon(let id, let stored):
            guard RemoteHostChats.isOpen(id) else { return gone }
            // (One of Aere's stamps. A picture is dropped in here.)
            let icon = ProjectIcon(stored: stored, picture: nil)
            guard icon.stored.icon == stored else { return "Pick that icon on the Mac itself." }
            AereProjects.edit(id) { $0.icon = icon }
        case .newCoordinator(let id, let chat):
            await ProjectChatStore.waitUntilLoaded()
            guard RemoteHostChats.isOpen(id) else { return gone }
            // (Gone already, or another one by now.)
            guard ProjectDeletion.coordinatorKey(in: id) == chat, !ProjectDeletion.isHidden(thread: chat) else { return nil }
            ProjectDeletion.beginThread(chat, in: nil)
        case .folder(let id, let path, let change):
            guard RemoteHostChats.isOpen(id) else { return gone }
            return await make(change, of: path, in: id)
        case .part(let id, let part, let change):
            guard RemoteHostChats.isOpen(id) else { return gone }
            return await make(change, of: part, in: id)
        case .agentItem(let id, let item, let isOn):
            guard RemoteHostChats.isOpen(id) else { return gone }
            if let problem = RemoteHostPlugins.turn(isOn, item, in: id) { return problem }
            startNewChatsAgain(in: id)
        case .disallow(let id, let rule):
            guard RemoteHostChats.isOpen(id) else { return gone }
            if ProjectCoordinator.allowedKinds(in: id).contains(rule) { ProjectCoordinator.revoke(rule, in: id) }
        case .agentsMay(let id, let rule):
            guard RemoteHostChats.isOpen(id) else { return gone }
            guard let rule = ProjectChanges.Rule(rawValue: rule) else { return RemotePhoneLimits.onlyOnTheMac }
            guard ProjectChanges.rule(in: id) == rule || ProjectChanges.setRule(rule, in: id) else { return ProjectKit.saveFailure }
        case .agentChange(let id, let change, let isUndone):
            guard RemoteHostChats.isOpen(id) else { return gone }
            return await ProjectChanges.setUndone(isUndone, change, in: id)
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
            startNewChatsAgain(in: id)
        case .model(let id, let option, let value):
            guard RemoteHostChats.isOpen(id), let project = AereProjects.project(id) else { return gone }
            guard let (role, kind) = part(option), let offered = models(of: project).first(where: { $0.id == option }), offered.takes(value) else {
                return "That model isn\u{2019}t offered any more."
            }
            // (A model of another agent than the threads have now is a change of agent, also when it was picked there before.)
            if offered.value != value || role == .thread && ProjectModels.threadAgent(of: project) != kind { ProjectModels.use(value.isEmpty ? nil : value, for: role, kind, in: id) }
        case .modelEffort(let id, let option, let model, let value):
            guard RemoteHostChats.isOpen(id) else { return gone }
            guard let (role, kind) = part(option) else { return "That effort level isn\u{2019}t offered any more." }
            if value.isEmpty {
                ProjectModels.useEffort(nil, for: role, kind, model: model, in: id)
            } else {
                guard RemoteHostProjects.agents?.contains(where: { $0.kind == kind.rawValue && $0.isSignedOut != true }) == true,
                      !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      let modelOption = AgentPaneOptionsMemory.last(for: kind).first(where: \.isModel),
                      AgentPaneOptionsMemory.isValid(model, for: modelOption),
                      let effortOpt = AgentPaneOptionsMemory.effortOption(for: kind, model: model),
                      AgentPaneOptionsMemory.isValid(value, for: effortOpt) else {
                    return "That effort level isn\u{2019}t offered for this model."
                }
                ProjectModels.useEffort(value, for: role, kind, model: model, in: id)
            }
        case .resetModels(let id):
            guard RemoteHostChats.isOpen(id) else { return gone }
            ProjectModels.clearCustomModels(in: id)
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

    /// Windows here that show it, or the list it is in.
    private static func showAnew() {
        for browser in AereAppController.shared.browserControllers where !browser.isIncognito {
            if browser.hasAgentPaneController { browser.agentPaneController.projectContextChanged() }
            browser.refreshProjectDesk()
        }
    }

    /// Agents read what a project gives them when they start: one that waits in a new chat's box here starts again.
    private static func startNewChatsAgain(in id: UUID) {
        for browser in AereAppController.shared.browserControllers where !browser.isIncognito && browser.hasAgentPaneController { browser.projectKitChanged(in: id, says: false) }
    }

    // MARK: Folders

    private static func folder(_ folder: AereProject.Folder) -> RemoteProjectSettings.Folder {
        .init(path: folder.path, name: folder.name, line: ProjectSpaces.shortPath(folder.url.deletingLastPathComponent()), ownCopy: folder.isGit ? folder.mode == .ownCopy : nil,
              isMissing: ProjectFolderPresence.isMissing(folder.path) ? true : nil)
    }

    /// (Which folders a phone may add is `RemoteHostProjects.changeFromPhone`'s to say.)
    private static func make(_ change: RemoteFolderChange, of path: String, in id: UUID) async -> String? {
        switch change {
        case .add:
            let home = RemoteHostProjects.home, path = URL(fileURLWithPath: RemoteFolderLook.whole(path, home: home), isDirectory: true).standardizedFileURL.path
            guard path != "/" else { return "A whole disk can\u{2019}t be in a project." }
            guard await RemoteHostProjects.offMain({ AgentWorkplaceMemory.isFolder(path) }) else { return "There is no folder \(RemoteFolderLook.short(path, home: home)) there." }
            var isGit = false
            if case .project = await AgentWorktrees.kind(of: URL(fileURLWithPath: path, isDirectory: true)) { isGit = true }
            guard RemoteHostChats.isOpen(id) else { return gone }
            AereProjects.edit(id) { project in
                guard !project.folders.contains(where: { $0.path == path }) else { return }
                project.folders.append(.init(path: path, mode: isGit ? .ownCopy : .inPlace, isGit: isGit))
            }
        case .remove: AereProjects.edit(id) { $0.folders.removeAll { $0.path == path } }
        case .ownCopy(let isOwn):
            guard let folder = AereProjects.project(id)?.folders.first(where: { $0.path == path }) else { return "That folder isn\u{2019}t in the project any more." }
            guard folder.isGit || !isOwn else { return "Only a git project can have a copy for each thread." }
            AereProjects.edit(id) { project in
                if let index = project.folders.firstIndex(where: { $0.path == path }) { project.folders[index].mode = isOwn ? .ownCopy : .inPlace }
            }
        }
        return nil
    }

    // MARK: Plugins, tools and skills

    private static let plugin = "plugin.", tool = "tool.", skill = "skill."

    /// In the Context tab's order and words.
    private static func parts(of id: UUID) -> [RemoteProjectSettings.Part] {
        func line(_ words: String) -> String { AgentAttentionCaption.singleLine(words, limit: 160) }
        let plugins = ProjectPlugins.plugins(in: id).map { ProjectContextView.PluginItem($0, in: id) }.map {
            RemoteProjectSettings.Part(id: plugin + $0.id, kind: "plugin", name: $0.name, line: line($0.line), isOn: $0.isOn, isProblem: $0.hasProblem ? true : nil,
                                       picture: RemoteHostPlugins.picture(.letter, logo: $0.logo))
        }
        // (A plugin's tools are in its row.)
        let tools = ProjectKit.tools(in: id).filter { $0.plugin == nil }.map { ProjectContextView.ToolItem($0) }.map {
            RemoteProjectSettings.Part(id: tool + $0.id.uuidString, kind: "tool", name: $0.name, line: line($0.line), isOn: $0.isOn, isProblem: $0.hasProblem ? true : nil, picture: .init(.plug))
        }
        let skills = ProjectSkills.skills(in: id).map {
            RemoteProjectSettings.Part(id: skill + $0.id, kind: "skill", name: $0.name, line: line($0.problem ?? $0.summary), isOn: $0.isOn, isProblem: $0.isOn && $0.problem != nil ? true : nil, picture: .init(.skill))
        }
        return plugins + tools + skills
    }

    /// As its switch and Remove here, without Undo: the phone asks first. A tool's keys go, and a skill goes to the Trash.
    private static func make(_ change: RemotePartChange, of part: String, in id: UUID) async -> String? {
        // (Removed already is what was asked.)
        let missing = change == .remove ? nil : "The project doesn\u{2019}t have that any more."
        if part.hasPrefix(plugin) {
            let name = String(part.dropFirst(plugin.count))
            guard let there = ProjectPlugins.plugin(name, in: id) else { return missing }
            switch change {
            case .turn(let isOn):
                ProjectPlugins.setOn(isOn, name, in: id)
                guard ProjectPlugins.plugin(name, in: id)?.isOn == isOn else { return ProjectKit.saveFailure }
            case .remove:
                guard let removed = ProjectPlugins.remove(there.id, in: id) else { return ProjectKit.saveFailure }
                for tool in removed.tools where !tool.keyNames.isEmpty || tool.signIn != nil { _ = await ProjectKit.takeKeys(of: tool.id, in: id) }
                ProjectPlugins.finish(removed, in: id)
            }
        } else if part.hasPrefix(tool) {
            // (One of a plugin goes with that.)
            guard let key = UUID(uuidString: String(part.dropFirst(tool.count))), ProjectKit.tool(key, in: id)?.plugin == nil, ProjectKit.tool(key, in: id) != nil else { return missing }
            switch change {
            case .turn(let isOn):
                ProjectKit.setOn(isOn, key, in: id)
                guard ProjectKit.tool(key, in: id)?.isOn == isOn else { return ProjectKit.saveFailure }
            case .remove:
                guard ProjectKit.remove(key, in: id) != nil else { return ProjectKit.saveFailure }
                _ = await ProjectKit.takeKeys(of: key, in: id)
            }
        } else if part.hasPrefix(skill) {
            let name = String(part.dropFirst(skill.count))
            guard ProjectSkills.skills(in: id).contains(where: { $0.id == name }) else { return missing }
            switch change {
            case .turn(let isOn): guard ProjectSkills.setOn(isOn, name, in: id) else { return ProjectKit.saveFailure }
            case .remove: guard ProjectSkills.remove(name, in: id) != nil else { return "Aere couldn\u{2019}t move that skill to the Trash." }
            }
        } else { return missing }
        startNewChatsAgain(in: id)
        return nil
    }

    // MARK: Models

    /// The coordinator's, and one for the threads of each agent that is ready here: "Threads", first, is that of the agent they use.
    private static func models(of project: AereProject) -> [RemoteOption] {
        let ready = RemoteHostProjects.ready.map(\.kind)
        guard let main = ProjectModels.agent(of: project) ?? ready.first else { return [] }
        let used = ProjectModels.threadAgent(of: project) ?? main
        return ([(ProjectModelRole.coordinator, main), (.thread, used)] + ready.filter { $0 != used }.map { (.thread, $0) }).compactMap { role, kind in
            option(role, kind, in: project.id, name: role == .coordinator || kind == used ? role.title : "\(AereAgent(kind: kind).displayName) threads")
        }
    }

    /// Nil: its agent hasn't said yet which models it has.
    private static func option(_ role: ProjectModelRole, _ kind: AgentPaneAgentKind, in project: UUID, name: String) -> RemoteOption? {
        guard let option = AgentPaneOptionsMemory.last(for: kind).first(where: \.isModel) else {
            // (The one used for threads all the same — picked or global default — so its row is visible.)
            guard role == .thread, let owner = AereProjects.project(project), ProjectModels.threadAgent(of: owner) == kind else { return nil }
            return RemoteOption(id: "\(role.rawValue).\(kind.rawValue)", name: name, kind: "model", value: "", choices: [itsOwn(kind, now: nil)])
        }
        let itself = ProjectModels.automatic(role, kind, from: option).map { ProjectModels.name(of: $0, in: option) }
        let first = itsOwn(kind, now: itself)
        let pick = ProjectModels.picked(role, kind, in: project).flatMap { AgentPaneOptionsMemory.isValid($0, for: option) ? $0 : nil }
        var choices = option.choices.prefix(RemoteOption.maxChoices).map { choice in
            let observed = RemoteHostOptions.observedModelEfforts(for: choice, of: kind)
            return RemoteOption.Choice(value: choice.value, name: choice.name, line: choice.description.map { AgentAttentionCaption.singleLine($0, limit: 160) }, group: choice.group,
                                supportedEfforts: observed.0, defaultEffort: observed.1)
        }
        if let pick, !choices.contains(where: { $0.value == pick }) { choices.append(.init(value: pick, name: ProjectModels.name(of: pick, in: option))) }
        return RemoteOption(id: "\(role.rawValue).\(kind.rawValue)", name: name, kind: "model", value: pick ?? "", choices: [first] + choices)
    }

    /// Live effort options for each `models(of:)` slot whose effective model advertises effort choices.
    private static func modelEfforts(of project: AereProject) -> [String: RemoteOption] {
        var result: [String: RemoteOption] = [:]
        for item in models(of: project) {
            guard let (role, kind) = part(item.id),
                  let modelValue = ProjectModels.effectiveModelValue(for: role, kind, in: project.id),
                  let effortOpt = AgentPaneOptionsMemory.effortOption(for: kind, model: modelValue) else { continue }
            let pick = ProjectModels.pickedEffort(role, kind, model: modelValue, in: project.id)
                .flatMap { AgentPaneOptionsMemory.isValid($0, for: effortOpt) ? $0 : nil } ?? ""
            let choices = [RemoteOption.Choice(value: "", name: "Default")] + effortOpt.choices.map {
                RemoteOption.Choice(value: $0.value, name: $0.name, line: $0.description.map { AgentAttentionCaption.singleLine($0, limit: 160) })
            }
            // `line` carries the active model id so the client sends back the exact `(option, model, value)` pair.
            result[item.id] = RemoteOption(id: item.id, name: effortOpt.name, kind: "thought_level", value: pick, choices: choices, line: modelValue)
        }
        return result
    }

    /// No pick.
    private static func itsOwn(_ kind: AgentPaneAgentKind, now: String?) -> RemoteOption.Choice {
        let agent = AereAgent(kind: kind).displayName
        return .init(value: "", name: ProjectModels.hasAutomatic(kind) ? "Automatic" + (now.map { " (\($0))" } ?? "") : "Same as other \(agent) chats")
    }

    private static func part(_ option: String) -> (ProjectModelRole, AgentPaneAgentKind)? {
        let parts = option.split(separator: ".", maxSplits: 1).map(String.init)
        guard parts.count == 2, let role = ProjectModelRole(rawValue: parts[0]), let kind = AgentPaneAgentKind(rawValue: parts[1]) else { return nil }
        return (role, kind)
    }
}

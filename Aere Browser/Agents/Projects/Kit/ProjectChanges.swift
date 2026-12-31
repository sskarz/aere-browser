//
//  ProjectChanges.swift
//  Aere Browser
//
//  (Agents set up their project, 2026-12-29, Sanskar: "Make the agents be able to configure more on it's own environment and
//  abilities") An agent of a project asks for a tool, a skill, other instructions or models with Aere's `project_setup` tool
//  (`ProjectMCPTools+Setup.swift`). What it asks for is an `AgentProjectChange`; this decides, makes it, keeps it and takes it back.
//
//    - The person decides, for each project, in its settings ▸ Allowed: "Ask me" (from the start), "By themselves" or "Never".
//      Asked, a card shows the whole change (`AgentProjectChangeCard`), and only that card can say yes.
//    - "By themselves" is for skills, instructions and models. A tool always asks: a program an agent chose would run outside its harness's
//      sandbox and permissions, and Aere itself would talk to an address it chose. So does a skill with commands that run as it is read.
//      And after a few in a row that nobody was asked about, the next one asks (`maxAlone`).
//    - Everything made is in `<storage folder>/Project Kits/<project>/changes.json` with what it takes to undo it. Undo takes back only what
//      the agent did: instructions or a model somebody changed since stay as they are.
//    - The keys of a tool are typed on the card and go to the Keychain. They are never in that file, the chat or what the agent is told.
//    - An agent never changes its own permission mode, nor this setting: there is no word for either in the tool.
//

import AereAgentKit
import Foundation

@MainActor
enum ProjectChanges {
    typealias Rule = RemoteProjectSettings.AgentsMay

    /// What it takes to undo a change, or to do it again.
    struct Undo: Codable, Equatable {
        struct Model: Codable, Equatable {
            var role: String
            var agent: String
            /// What was picked there before; nil: Automatic.
            var value: String?
            /// (Threads) The agent that was picked for them before; nil: the coordinator's.
            var threadAgent: String?
        }
        var tool: UUID?
        /// Put back made the tool without its keys (Aere was started again since): that it names none is nobody's change.
        var lacksKeys: Bool?
        /// Its folder's name.
        var skill: String?
        var models: [Model]?
    }

    struct Record: Codable, Equatable, Identifiable {
        var id = UUID()
        var date = Date()
        /// "Claude Code in t3".
        var by: String
        var change: AgentProjectChange
        var undo: Undo
        var isUndone = false
    }

    private struct File: Codable {
        /// As text: a rule from a newer Aere is "Ask me" here, and nothing else in the file is lost.
        var rule: String?
        var records: [Record] = []

        init() {}
        /// One that can't be read (from a newer Aere) is left out, and takes neither the rule nor the others with it.
        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            rule = try? values.decodeIfPresent(String.self, forKey: .rule)
            records = ((try? values.decodeIfPresent([Readable].self, forKey: .records)) ?? []).compactMap(\.record)
        }
        private struct Readable: Decodable {
            var record: Record?
            init(from decoder: any Decoder) throws { record = try? Record(from: decoder) }
        }
    }

    /// The oldest go first.
    static let maxRecords = 60

    private static func url(for project: UUID) -> URL { ProjectKit.folder(for: project).appendingPathComponent("changes.json") }

    private static func read(_ project: UUID) -> File {
        (try? Data(contentsOf: url(for: project))).flatMap { try? JSONDecoder().decode(File.self, from: $0) } ?? File()
    }

    /// Test hook: when true, saving `changes.json` fails without writing to disk.
    static var failHistoryWriteForTests = false
    /// Test hook: invoked right before returning false on an injected `changes.json` save failure.
    static var onHistoryWriteFailureForTests: (() -> Void)?

    private static func write(_ project: UUID, _ change: (inout File) -> Void) -> Bool {
        if failHistoryWriteForTests {
            onHistoryWriteFailureForTests?()
            return false
        }
        // (The project may have been deleted meanwhile: its folder must not come back.)
        guard AereProjects.project(project) != nil else { return false }
        var file = read(project)
        change(&file)
        let encoder = JSONEncoder(), url = url(for: project)
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            try FileManager.default.createDirectory(at: ProjectKit.folder(for: project), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try encoder.encode(file).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            return false
        }
        ProjectSpaces.changed()
        return true
    }

    // MARK: Whether they may

    static func rule(in project: UUID) -> Rule { read(project).rule.flatMap(Rule.init(rawValue:)) ?? .ask }

    @discardableResult
    static func setRule(_ rule: Rule, in project: UUID) -> Bool { write(project) { $0.rule = rule == .ask ? nil : rule.rawValue } }

    /// Whether the person is asked about `change`.
    static func asks(_ change: AgentProjectChange, in project: UUID) -> Bool {
        rule(in: project) != .alone || change.tool != nil || change.skill.map(runsCommands) == true || alone[project, default: 0] >= maxAlone
    }

    /// Claude Code runs what stands behind such a mark when it reads the skill, before its model sees it. All of the file counts, its head too.
    /// What stands for `$1` and the like is put in first: that shouldn't make a mark of its own, and in Claude Code 2.1.358 it doesn't, but who knows of the next.
    static func runsCommands(_ skill: AgentProjectChange.Skill) -> Bool {
        // (Swift takes a letter and the accent on it for one; whoever looks for the marks doesn't.)
        let text = String(String.UnicodeScalarView(file(of: skill).unicodeScalars.filter(\.isASCII)))
        let bare = text.replacingOccurrences(of: #"\$(\{[^}]*\}|\w+(\[\w*\])?)"#, with: "", options: .regularExpression)
        return text.contains("!$") || [text, bare].contains { $0.contains("!`") || $0.contains("```!") }
    }

    /// Changes nobody was asked about since the person last wrote in the project. Each one gives its agent another turn, so there is an end to it.
    private static var alone: [UUID: Int] = [:]
    static let maxAlone = 5
    static func madeAlone(in project: UUID) { alone[project, default: 0] += 1 }
    static func personWrote(in project: UUID) { alone[project] = nil }

    /// The newest first.
    static func records(in project: UUID) -> [Record] { read(project).records.reversed() }

    /// As the settings here and on other devices list them.
    static func listed(in project: UUID) -> [RemoteProjectSettings.AgentChange] {
        records(in: project).map { .init(id: $0.id, title: $0.change.title, by: $0.by, date: $0.date, isUndone: $0.isUndone) }
    }

    static func record(_ id: UUID, in project: UUID) -> Record? { read(project).records.first { $0.id == id } }

    // MARK: Making one

    static let gone = "The project isn’t there any more."
    static let changedMeanwhile = "It was changed meanwhile."

    /// Why a yes with `keys` can't be taken, in a sentence for the card (nil: it can).
    static func problem(_ change: AgentProjectChange, keys: [String: String], in project: UUID?) -> String? {
        guard let project, let its = AereProjects.project(project), !its.isArchived else { return gone }
        guard let tool = change.tool else { return nil }
        let draft = ProjectToolDraft(name: tool.name, target: tool.target, keys: tool.keys.map { .init(name: $0, value: keys[$0] ?? "") })
        return draft.problem(others: ProjectKit.tools(in: project))
    }

    struct Failure: Error, Equatable { var why: String }

    /// What was made, in words for the agent.
    struct Made { var record: Record; var said: String }

    /// Does it. Nothing of it is left when it can't be done.
    static func make(_ change: AgentProjectChange, keys: [String: String] = [:], by: String, in project: UUID) async -> Result<Made, Failure> {
        if let problem = problem(change, keys: keys, in: project) { return .failure(.init(why: problem)) }
        var undo = Undo(), said: [String] = []
        if let wanted = change.tool {
            let tool = ProjectTool(name: wanted.name, target: wanted.target, keyNames: wanted.keys)
            switch await add(tool, keys: keys, in: project) {
            case .failure(let why): return .failure(why)
            case .success(let words): said.append(words)
            }
            undo.tool = tool.id
        }
        if let wanted = change.skill {
            do {
                undo.skill = try await add(wanted, to: project)
                said.append("The skill \(wanted.name) is in the project now.")
            } catch {
                return .failure(.init(why: error.localizedDescription))
            }
        }
        // Both are looked at before either is changed.
        if let wanted = change.instructions, ProjectInstructions.text(in: project) != wanted.old { return .failure(.init(why: changedMeanwhile)) }
        if let models = change.models {
            guard let its = AereProjects.project(project), models.allSatisfy({ shown($0.role, in: its, beside: $0.agent) == $0.old }) else {
                return .failure(.init(why: changedMeanwhile))
            }
        }
        if let wanted = change.instructions {
            guard ProjectInstructions.save(wanted.new, in: project) else { return .failure(.init(why: ProjectKit.saveFailure)) }
            said.append("The project’s instructions are changed.")
        }
        if let models = change.models {
            undo.models = models.compactMap { use($0, in: project) }
            said.append(models.map { "\($0.title) \($0.new) now." }.joined(separator: " "))
        }
        let record = Record(by: by, change: change, undo: undo)
        guard write(project, { file in
            file.records.append(record)
            file.records.removeFirst(max(0, file.records.count - maxRecords))
        }) else {
            // What nobody could undo later isn't done.
            _ = await takeBack(record, in: project)
            return .failure(.init(why: ProjectKit.saveFailure))
        }
        return .success(Made(record: record, said: said.joined(separator: " ")))
    }

    /// Tries it first: one that doesn't start isn't added, and the agent hears why.
    private static func add(_ tool: ProjectTool, keys: [String: String], in project: UUID) async -> Result<String, Failure> {
        var tool = tool
        let found = await ProjectToolStarter.check(tool, keys: keys, in: project)
        if let problem = found.problem, found.signIn == nil { return .failure(.init(why: problem)) }
        // (It took a while: another of that name may be there now.)
        if let problem = ProjectToolDraft(name: tool.name, target: tool.target, keys: tool.keyNames.map { .init(name: $0, value: keys[$0] ?? "") })
            .problem(others: ProjectKit.tools(in: project)) { return .failure(.init(why: problem)) }
        tool.problem = found.problem
        tool.toolCount = found.problem == nil ? found.tools.count : nil
        if let wanted = found.signIn { tool.signIn = .init(isDone: false, metadata: wanted.metadata, scope: wanted.scope) }
        if let problem = await ProjectKit.save(tool, keys: keys, in: project) { return .failure(.init(why: problem)) }
        guard found.signIn == nil else {
            return .success("\(tool.name) is in the project now, but the person has to sign in to it first: in the project’s settings, under its tools.")
        }
        let names = found.tools.prefix(30).map { AgentAttentionCaption.singleLine($0, limit: 60) }.joined(separator: ", ")
        return .success("\(tool.name) is in the project now (server \(tool.serverName))" + (names.isEmpty ? "." : ", with: \(names)."))
    }

    /// Its folder's name.
    private static func add(_ skill: AgentProjectChange.Skill, to project: UUID) async throws -> String {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aere-skill-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try Data(file(of: skill).utf8).write(to: folder.appendingPathComponent("SKILL.md"))
        return try await ProjectSkills.add(folder, to: project).id
    }

    /// Its SKILL.md. The front matter is only ever these two lines, so a skill can't bring along what an agent may do unasked.
    static func file(of skill: AgentProjectChange.Skill) -> String {
        let summary = skill.summary.replacingOccurrences(of: "\\", with: "/").replacingOccurrences(of: "\"", with: "'")
            // Claude Code takes these for the end of the head, in the middle of a line too.
            .replacingOccurrences(of: "-{3,}", with: "--", options: .regularExpression)
        return "---\nname: \(skill.name)\ndescription: \"\(summary)\"\n---\n\n\(skill.text.trimmingCharacters(in: .newlines))\n"
    }

    // MARK: Models

    /// What `role` uses now, as a card says it. `agent`: the one it is to use; when that is another one, both are named.
    static func shown(_ role: String, in project: AereProject, beside agent: String) -> String? {
        guard let role = ProjectModelRole(rawValue: role), let kind = ProjectModels.agent(for: role, of: project) else { return nil }
        let model = ProjectModels.row(role, kind, in: project.id).value
        return kind.rawValue == agent ? model : "\(AereAgent(kind: kind).displayName) · \(model)"
    }

    private static func use(_ model: AgentProjectChange.Model, in project: UUID) -> Undo.Model? {
        guard let role = ProjectModelRole(rawValue: model.role), let kind = AgentPaneAgentKind(rawValue: model.agent) else { return nil }
        let before = Undo.Model(role: model.role, agent: model.agent, value: ProjectModels.picked(role, kind, in: project),
                                threadAgent: role == .thread ? ProjectModels.pickedThreadAgent(in: project)?.rawValue : nil)
        ProjectModels.use(model.value, for: role, kind, in: project)
        return before
    }

    /// The person, or another change, picked something else since.
    private static func isStill(_ models: [AgentProjectChange.Model], in project: UUID) -> Bool {
        guard let its = AereProjects.project(project) else { return false }
        return models.allSatisfy { model in
            guard let role = ProjectModelRole(rawValue: model.role), let kind = AgentPaneAgentKind(rawValue: model.agent) else { return false }
            return ProjectModels.picked(role, kind, in: project) == model.value && ProjectModels.agent(for: role, of: its) == kind
        }
    }

    // MARK: Undo and Put back

    /// Keys, sign-ins and skills' own files of what was undone since Aere started: only in memory, so nothing is left behind.
    private struct Kept {
        var tool: ProjectKit.Removed?
        /// Set when Put Back already wrote `tool.id` back into `ProjectKit`, but restoring its keys and rolling back failed.
        var restoredToolID: UUID?
        var keys: ProjectKit.TakenKeys?
        var skill: ProjectSkills.Removed?
    }
    private static var kept: [UUID: Kept] = [:]
    /// Being undone or put back just now.
    private static var busy: Set<UUID> = []

    /// Nil: done (or it was already). Else why not, or what is left to do for the person, in a sentence.
    static func setUndone(_ isUndone: Bool, _ id: UUID, in project: UUID) async -> String? {
        guard AereProjects.project(project) != nil, let record = record(id, in: project) else { return gone }
        guard record.isUndone != isUndone else {
            show(record, in: project)
            return nil
        }
        guard busy.insert(id).inserted else { return "That is being done just now." }
        defer { busy.remove(id) }
        let hadKept = kept[id]
        if let problem = isUndone ? await takeBack(record, in: project) : await putBack(record, in: project) { return problem }
        // (What Put back made may have other ids.)
        let applied = isUndone ? record : redone.removeValue(forKey: id) ?? record
        var now = applied
        now.isUndone = isUndone
        guard write(project, { file in
            if let index = file.records.firstIndex(where: { $0.id == id }) { file.records[index] = now }
        }) else {
            // Keep tool/keys, skill, instructions, and models coherent with the unchanged record in `changes.json`.
            if isUndone {
                let restored = await restoreAfterFailedUndo(record, in: project)
                if !restored { return "\(ProjectKit.saveFailure) Undo couldn’t restore everything either." }
            } else if await takeBack(applied, in: project) == nil, hadKept == nil, applied.undo.lacksKeys == true {
                kept[id] = nil
            }
            return ProjectKit.saveFailure
        }
        show(now, in: project)
        tellWindows(project)
        if !isUndone, let tool = now.undo.tool.flatMap({ ProjectKit.tool($0, in: project) }), let missing = tool.missingKeys {
            return "\(tool.name) is back, but off: type its \(missing.count == 1 ? "key" : "keys") again in the project’s settings on your Mac."
        }
        return nil
    }

    private static func restoreAfterFailedUndo(_ record: Record, in project: UUID, restoreInstructions: Bool = true) async -> Bool {
        var ok = true
        var remaining = kept[record.id]
        if let removedTool = remaining?.tool {
            if ProjectKit.putBack(removedTool, in: project) {
                remaining?.tool = nil
                if let keys = remaining?.keys {
                    let unrestored = await ProjectKit.giveBackKeys(keys, of: removedTool.tool.id, in: project)
                    if unrestored.keys.isEmpty && unrestored.signIn.isEmpty {
                        remaining?.keys = nil
                    } else {
                        remaining?.keys = unrestored
                        ok = false
                    }
                }
            } else {
                ok = false
            }
        } else if let keys = remaining?.keys, let toolID = record.undo.tool, ProjectKit.tool(toolID, in: project) != nil {
            let unrestored = await ProjectKit.giveBackKeys(keys, of: toolID, in: project)
            if unrestored.keys.isEmpty && unrestored.signIn.isEmpty {
                remaining?.keys = nil
            } else {
                remaining?.keys = unrestored
                ok = false
            }
        }
        if let removedSkill = remaining?.skill {
            if ProjectSkills.putBack(removedSkill, in: project) {
                remaining?.skill = nil
            } else {
                ok = false
            }
        }
        if remaining?.tool == nil && remaining?.keys == nil && remaining?.skill == nil {
            kept[record.id] = nil
        } else {
            kept[record.id] = remaining
        }
        if restoreInstructions, let wanted = record.change.instructions, !ProjectInstructions.save(wanted.new, in: project) {
            ok = false
        }
        if let models = record.change.models {
            for model in models { _ = use(model, in: project) }
        }
        return ok
    }

    private static func changedSince(_ name: String) -> String { "\(name) was changed since. Remove it in the project’s settings." }

    private static func takeBack(_ record: Record, in project: UUID) async -> String? {
        let change = record.change
        if let wanted = change.instructions, ProjectInstructions.text(in: project) != wanted.new {
            return "The instructions were changed since. Change them in the project’s settings."
        }
        if let models = change.models, !isStill(models, in: project) { return "Another model was picked since. Pick one in the project’s settings." }
        if let tool = record.undo.tool {
            if let now = ProjectKit.tool(tool, in: project), let made = change.tool,
               now.name != made.name || now.target != made.target
                || (now.keyNames != made.keys && !(record.undo.lacksKeys == true && now.keyNames.isEmpty)) { return changedSince(made.name) }
            guard let removed = ProjectKit.remove(tool, in: project) else {
                return ProjectKit.tool(tool, in: project) == nil ? "\(change.added ?? "It") isn’t in the project any more." : ProjectKit.saveFailure
            }
            var saved = kept[record.id] ?? Kept()
            saved.tool = removed
            saved.restoredToolID = nil
            let taken = await ProjectKit.takeKeys(of: tool, in: project)
            // Keep any previously retained unrestored keys/sign-in if the Keychain didn't have them yet.
            var mergedKeys = saved.keys ?? .init()
            mergedKeys.keys.merge(taken.keys) { _, newer in newer }
            mergedKeys.signIn.merge(taken.signIn) { _, newer in newer }
            saved.keys = mergedKeys
            kept[record.id] = saved
        }
        if let skill = record.undo.skill {
            let file = ProjectSkills.folder(for: project).appendingPathComponent(skill, isDirectory: true).appendingPathComponent("SKILL.md")
            if let now = try? String(contentsOf: file, encoding: .utf8), let made = change.skill, now != self.file(of: made) {
                _ = await restoreAfterFailedUndo(record, in: project, restoreInstructions: false)
                return changedSince(made.name)
            }
            guard let removed = ProjectSkills.remove(skill, in: project) else {
                _ = await restoreAfterFailedUndo(record, in: project, restoreInstructions: false)
                let isThere = ProjectSkills.skills(in: project).contains { $0.id == skill }
                return isThere ? "Aere couldn’t move that skill to the Trash." : "\(change.added ?? "It") isn’t in the project any more."
            }
            var saved = kept[record.id] ?? Kept()
            saved.skill = removed
            kept[record.id] = saved
        }
        if let wanted = change.instructions, !ProjectInstructions.save(wanted.old, in: project) {
            _ = await restoreAfterFailedUndo(record, in: project, restoreInstructions: false)
            return ProjectKit.saveFailure
        }
        for model in record.undo.models ?? [] {
            guard let role = ProjectModelRole(rawValue: model.role), let kind = AgentPaneAgentKind(rawValue: model.agent) else { continue }
            ProjectModels.use(model.value, for: role, kind, in: project)
            if role == .thread { ProjectModels.setThreadAgent(model.threadAgent.flatMap(AgentPaneAgentKind.init(rawValue:)), in: project) }
        }
        return nil
    }

    /// Records as Put back left them, until they are written.
    private static var redone: [UUID: Record] = [:]

    private static func putBack(_ record: Record, in project: UUID) async -> String? {
        let change = record.change
        var now = record
        if let wanted = change.instructions, ProjectInstructions.text(in: project) != wanted.old {
            return "The instructions were changed since. Change them in the project’s settings."
        }
        if let models = change.models {
            guard let its = AereProjects.project(project), models.allSatisfy({ shown($0.role, in: its, beside: $0.agent) == $0.old }) else {
                return "Another model was picked since. Pick one in the project’s settings."
            }
        }
        // (Kept until it is back: what fails now can be tried again.)
        let had = kept[record.id]
        if let wanted = change.tool {
            let resumingToolID = had?.restoredToolID.flatMap { ProjectKit.tool($0, in: project)?.id }
            if ProjectKit.tools(in: project).contains(where: {
                $0.id != resumingToolID && $0.name.localizedCaseInsensitiveCompare(wanted.name) == .orderedSame
            }) {
                return "This project already has a tool called \(wanted.name)."
            }
            if let resumingToolID {
                if let keys = had?.keys {
                    let unrestored = await ProjectKit.giveBackKeys(keys, of: resumingToolID, in: project)
                    if !unrestored.keys.isEmpty || !unrestored.signIn.isEmpty {
                        kept[record.id] = Kept(tool: nil, restoredToolID: resumingToolID, keys: unrestored, skill: had?.skill)
                        return ProjectKit.keyFailure
                    }
                }
                now.undo.tool = resumingToolID
            } else if let removed = had?.tool, ProjectKit.putBack(removed, in: project) {
                if let keys = had?.keys {
                    let unrestored = await ProjectKit.giveBackKeys(keys, of: removed.tool.id, in: project)
                    if !unrestored.keys.isEmpty || !unrestored.signIn.isEmpty {
                        let rolledBack = ProjectKit.remove(removed.tool.id, in: project) != nil
                        if rolledBack { await ProjectKit.keys.remove(tool: removed.tool.id, project: project) }
                        kept[record.id] = Kept(
                            tool: rolledBack ? removed : nil,
                            restoredToolID: rolledBack ? nil : removed.tool.id,
                            keys: rolledBack ? keys : unrestored,
                            skill: had?.skill
                        )
                        return ProjectKit.keyFailure
                    }
                }
            } else {
                // Aere was started again since: its keys are gone for good.
                var tool = ProjectTool(id: UUID(), name: wanted.name, target: wanted.target, keyNames: [])
                if !wanted.keys.isEmpty {
                    tool.isOn = false
                    tool.missingKeys = wanted.keys
                    tool.problem = "Its key has to be typed again: \(wanted.keys.joined(separator: ", "))"
                }
                if let problem = await ProjectKit.save(tool, keys: [:], in: project) { return problem }
                now.undo.tool = tool.id
                now.undo.lacksKeys = wanted.keys.isEmpty ? nil : true
            }
        }
        if let wanted = change.skill {
            if let removed = had?.skill, ProjectSkills.putBack(removed, in: project) {} else {
                do { now.undo.skill = try await add(wanted, to: project) } catch { return error.localizedDescription }
            }
        }
        if let wanted = change.instructions, !ProjectInstructions.save(wanted.new, in: project) { return ProjectKit.saveFailure }
        if let models = change.models { now.undo.models = models.compactMap { use($0, in: project) } }
        redone[record.id] = now
        kept[record.id] = nil
        return nil
    }

    // MARK: In the chats and windows

    /// The lines about it in open chats say what it is now.
    static func show(_ record: Record, in project: UUID, chats: [AgentPaneChat]? = nil) {
        for chat in chats ?? ProjectSpaces.allChats where chat.projectSpaceID == project {
            for entry in chat.entries {
                guard case .card(let card) = entry.kind, case .projectChange(_, let id?, _, _) = card.kind, id == record.id else { continue }
                chat.updateCard(card.id) { $0.kind = Self.card(record, in: project) }
            }
        }
    }

    static func card(_ record: Record, in project: UUID) -> AgentPaneCard.Kind {
        let state: AgentProjectChange.State = record.isUndone ? .undone : .done
        return .projectChange(project: project, record: record.id, words: record.change.line(state), state: state)
    }

    /// The project's page and settings, and the box of a chat nobody has written in yet.
    static func tellWindows(_ project: UUID) {
        for browser in AereAppController.shared.browserControllers where !browser.isIncognito && browser.hasAgentPaneController {
            browser.projectKitChanged(in: project, says: false)
        }
    }

    static func resetForTests() {
        kept = [:]
        busy = []
        redone = [:]
        alone = [:]
        failHistoryWriteForTests = false
        onHistoryWriteFailureForTests = nil
    }
}

// MARK: - A chat that asks

extension AgentPaneChat {
    /// Makes a change this chat's agent asked for, after the person's yes or because they let agents do it by themselves. The chat says so in
    /// a quiet line, and the agent hears it as its next message.
    func makeProjectChange(_ change: AgentProjectChange, keys: [String: String] = [:], isAllowed: Bool) {
        guard let project = projectSpaceID else { return }
        let card = AgentPaneCard(kind: .projectChange(project: project, record: nil, words: change.line(.working), state: .working))
        if isAllowed { placeAnswer(.card(card)) } else { appendCard(card) }
        let by = choice.displayName + (ProjectSpaces.threadID(of: self).map { " in \($0)" } ?? "")
        Task { [weak self] in
            let result = await ProjectChanges.make(change, keys: keys, by: by, in: project)
            let yes = isAllowed ? "The person said yes. " : ""
            // (Another agent may have this chat meanwhile, and gives it back when it can't start.)
            var shown = ProjectSpaces.allChats.filter { $0.shows(card: card.id) }
            let asker = shown.last { !$0.isBehind && !$0.isSetAside } ?? self
            if let self, !shown.contains(where: { $0 === self }) { shown.append(self) }
            switch result {
            case .success(let made):
                ProjectChanges.tellWindows(project)
                for chat in shown { chat.updateCard(card.id) { $0.kind = ProjectChanges.card(made.record, in: project) } }
                let loads = change.tool != nil || change.skill != nil || change.instructions != nil
                asker?.hearAboutChange(yes + made.said + (loads ? " If you don’t have it yet, you will when your agent next starts." : ""), startsAgain: loads)
            case .failure(let failure):
                for chat in shown {
                    chat.updateCard(card.id) {
                        $0.kind = .projectChange(project: project, record: nil, words: "\(change.line(.failed)): \(failure.why)", state: .failed)
                    }
                }
                asker?.hearAboutChange("\(yes)But it couldn’t be done, and nothing was changed: \(failure.why)", startsAgain: false)
            }
        }
    }
}

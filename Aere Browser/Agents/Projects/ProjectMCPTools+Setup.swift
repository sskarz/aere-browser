//
//  ProjectMCPTools+Setup.swift
//  Aere Browser
//
//  (Agents set up their project, 2026-12-29) `project_setup`: an agent of a project asks for a tool or a skill it is missing, or for other
//  instructions or models. One tool for all of it (docs/features/context-budget.md); without arguments it tells what is there. The person
//  sees the whole change on a card and says yes (`ProjectChanges` has the rules). It says nothing about keys' values, and there is no way
//  here to change a permission mode or whether the person is asked.
//

import AereAgentKit
import Foundation

extension ProjectMCPTools {
    static let setupTool = "project_setup"

    static var setupDefinition: (String, [String: Any], [String], Bool) {
        let string: [String: Any] = ["type": "string"]
        func object(_ properties: [String: Any], _ required: [String] = []) -> [String: Any] {
            var object: [String: Any] = ["type": "object", "properties": properties]
            if !required.isEmpty { object["required"] = required }
            return object
        }
        return ("See (no arguments) or change what this project's agents have. The person decides on a card. Ask only for what "
                    + "the work needs, one a call: a tool (MCP server), a skill, or instructions and models.",
                ["tool": object(["name": string,
                                 "run": ["type": "string", "description": "Command or https address, no key in it."],
                                 "keys": ["type": "array", "items": string,
                                          "description": "Names of environment variables or headers; the person types their values."]],
                                ["name", "run"]),
                 "skill": object(["name": string, "description": string, "text": string], ["name", "description", "text"]),
                 "instructions": ["type": "string", "description": "All of the new text."],
                 "models": object(["coordinator": string, "threads": string, "threads_agent": string])],
                [], false)
    }

    // MARK: Asking

    static let maxToolTarget = 1_000, maxSkillSummary = 500

    static func setup(from chat: AgentPaneChat, in space: UUID, _ arguments: [String: Any]) async -> [String: Any] {
        guard let project = AereProjects.project(space), !project.isArchived else { return error(ProjectChanges.gone) }
        let given = arguments.filter { !($0.value is NSNull) }
        guard !given.isEmpty else { return text(setupNow(of: project)) }
        guard ProjectChanges.rule(in: space) != .never else {
            return error("The person doesn't let agents change this project. Don't work around it: say what you'd need, and they can add it in the project's settings.")
        }
        var kinds = 0
        if given["tool"] != nil { kinds += 1 }
        if given["skill"] != nil { kinds += 1 }
        if given["instructions"] != nil || given["models"] != nil { kinds += 1 }
        guard kinds == 1 else { return error("Ask for one thing at a time: a tool, or a skill, or instructions and models.") }
        var change = AgentProjectChange(project: project.name)
        do {
            if let tool = given["tool"] {
                change.tool = try wantedTool(tool, in: space)
            } else if let skill = given["skill"] {
                change.skill = try wantedSkill(skill, in: space)
            } else {
                if let words = given["instructions"] { change.instructions = try wantedInstructions(words, in: space) }
                if let models = given["models"] {
                    let wanted = try await wantedModels(models, in: project)
                    change.models = wanted.isEmpty ? nil : wanted
                }
                guard change.instructions != nil || change.models != nil else { return text("That is how it is already. Nothing was changed.") }
            }
        } catch let refusal as Refusal {
            return error(refusal.text)
        } catch {
            return self.error(error.localizedDescription)
        }
        // (As for ask_person: what the card shows is all there is.)
        guard !change.hidesAnyText else { return error("It has characters that don't show on the person's card. Write it in plain text.") }
        guard ProjectChanges.asks(change, in: space) else {
            guard !chat.isChangingProject else { return error("Aere is still making your last change. End your turn; you hear when it's done.") }
            ProjectChanges.madeAlone(in: space)
            chat.makeProjectChange(change, isAllowed: false)
            return text("Aere is making the change. End your turn now; it tells you how it went in your next message.")
        }
        guard !chat.hasAsked(change) else { return error("That already waits for the person.") }
        guard chat.askPerson(change.asked) else {
            return error("\(AgentPaneChat.maxLocalQuestions) questions already wait for the person. Wait for their answers.")
        }
        return text("Asked. The person sees all of it on a card"
                    + (change.keys.isEmpty ? "" : ", and types the key there: never ask for it in the chat")
                    + ". End your turn now; Aere tells you their answer in your next message.")
    }

    private static func words(_ raw: Any?) -> String { (raw as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

    private static func wantedTool(_ raw: Any, in space: UUID) throws -> AgentProjectChange.Tool {
        guard let raw = raw as? [String: Any] else { throw Refusal(text: "tool needs a name and what to run.") }
        let keys = ((raw["keys"] as? [Any]) ?? []).map { words($0) }.filter { !$0.isEmpty }
        // (The values are the person's to type. Something stands for them while the rest is looked at.)
        let draft = ProjectToolDraft(name: words(raw["name"]), target: words(raw["run"]), keys: keys.map { .init(name: $0, value: "typed") })
        if let problem = draft.problem(others: ProjectKit.tools(in: space)) { throw Refusal(text: problem) }
        guard draft.trimmedTarget.count <= maxToolTarget else { throw Refusal(text: "The command is too long (at most \(maxToolTarget) characters).") }
        return .init(name: draft.trimmedName, target: draft.trimmedTarget, isProgram: !draft.isWeb, keys: keys)
    }

    private static func wantedSkill(_ raw: Any, in space: UUID) throws -> AgentProjectChange.Skill {
        guard let raw = raw as? [String: Any] else { throw Refusal(text: "skill needs a name, a description and its text.") }
        let name = words(raw["name"]), summary = words(raw["description"]), body = words(raw["text"])
        guard name.count <= 64, name.range(of: "^[a-z0-9]+(-[a-z0-9]+)*$", options: .regularExpression) != nil else {
            throw Refusal(text: "Name the skill in small letters, digits and dashes, like release-notes.")
        }
        guard name != "aere", !name.hasPrefix("aere-") else { throw Refusal(text: "That is one of Aere's own skills. Give yours another name.") }
        let skills = ProjectSkills.skills(in: space)
        guard !skills.contains(where: { $0.id == name }) else { throw Refusal(text: "This project already has a skill called \(name).") }
        guard skills.count < ProjectSkills.maxSkills else { throw Refusal(text: "A project can have \(ProjectSkills.maxSkills) skills of its own.") }
        guard !summary.isEmpty, summary.count <= maxSkillSummary, !summary.contains(where: \.isNewline) else {
            throw Refusal(text: "description says in one line when to use the skill (at most \(maxSkillSummary) characters).")
        }
        guard !body.isEmpty, body.count <= AgentProjectChange.maxSkillCharacters else {
            throw Refusal(text: "text is all the skill says (at most \(AgentProjectChange.maxSkillCharacters) characters: the person reads all of it).")
        }
        return .init(name: name, summary: summary, text: body)
    }

    /// Nil: they say that already.
    private static func wantedInstructions(_ raw: Any, in space: UUID) throws -> AgentProjectChange.Instructions? {
        guard let raw = raw as? String else { throw Refusal(text: "instructions is the whole new text.") }
        let old = ProjectInstructions.text(in: space), new = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = ProjectInstructions.problem(new) { throw Refusal(text: problem) }
        return new == old.trimmingCharacters(in: .whitespacesAndNewlines) ? nil : .init(old: old, new: new)
    }

    /// Those that are something else than now.
    private static func wantedModels(_ raw: Any, in project: AereProject) async throws -> [AgentProjectChange.Model] {
        guard let raw = raw as? [String: Any] else { throw Refusal(text: "models takes coordinator, threads and threads_agent.") }
        var wanted: [AgentProjectChange.Model] = []
        let coordinator = words(raw["coordinator"]), threads = words(raw["threads"]), agent = words(raw["threads_agent"])
        if !coordinator.isEmpty {
            guard let kind = ProjectModels.agent(for: .coordinator, of: project) else { throw Refusal(text: "The project has no coordinator yet.") }
            if let model = try model(coordinator, for: .coordinator, kind, in: project) { wanted.append(model) }
        }
        if !threads.isEmpty || !agent.isEmpty {
            guard let kind = agent.isEmpty ? ProjectModels.agent(for: .thread, of: project) : agentKind(agent) else {
                throw Refusal(text: "threads_agent is one of \(AgentPaneAgentKind.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            guard await ProjectSpaces.availableChoice(kind) != nil else {
                throw Refusal(text: "\(kind.rawValue) isn't set up on this Mac. The person can set it up in Aere.")
            }
            if let model = try model(threads.isEmpty ? "automatic" : threads, for: .thread, kind, in: project) { wanted.append(model) }
        }
        return wanted
    }

    private static func model(_ asked: String, for role: ProjectModelRole, _ kind: AgentPaneAgentKind, in project: AereProject) throws -> AgentProjectChange.Model? {
        let agent = AereAgent(kind: kind).displayName
        let option = AgentPaneOptionsMemory.last(for: kind).first(where: \.isModel)
        var value: String?, name: String
        if asked.lowercased() == "automatic" {
            let automatic = option.flatMap { option in ProjectModels.automatic(role, kind, from: option).map { ProjectModels.name(of: $0, in: option) } }
            name = automatic.map { "Automatic (\($0))" } ?? (ProjectModels.hasAutomatic(kind) ? "Automatic" : "\(agent)’s own")
        } else {
            guard let option else { throw Refusal(text: "\(agent) lists its models once it has started here. Until then only \"automatic\" can be picked.") }
            func isSame(_ one: String) -> Bool { one.localizedCaseInsensitiveCompare(asked) == .orderedSame }
            guard let choice = option.choices.first(where: { $0.value == asked })
                    ?? option.choices.first(where: { isSame($0.value) || isSame($0.name) || isSame(ProjectModels.name(of: $0.value, in: option)) }) else {
                throw Refusal(text: "\(agent) doesn't offer \(AgentAttentionCaption.singleLine(asked, limit: 60)). It offers: \(offered(option)).")
            }
            value = choice.value
            name = ProjectModels.name(of: choice.value, in: option)
        }
        let isSameAgent = ProjectModels.agent(for: role, of: project) == kind
        if isSameAgent, ProjectModels.picked(role, kind, in: project.id) == value { return nil }
        guard let old = ProjectChanges.shown(role.rawValue, in: project, beside: kind.rawValue) else { return nil }
        return .init(role: role.rawValue, agent: kind.rawValue, value: value, old: old, new: isSameAgent ? name : "\(agent) · \(name)")
    }

    private static func offered(_ option: AgentChatConfigOption) -> String {
        let names = option.choices.prefix(30).map { AgentAttentionCaption.singleLine(ProjectModels.name(of: $0.value, in: option), limit: 60) }
        return names.joined(separator: ", ") + (option.choices.count > 30 ? "…" : "")
    }

    // MARK: What is there

    /// Not what a tool runs, nor what it said when it failed: a person may have put a key into its command.
    static func setupNow(of project: AereProject) -> String {
        func line(_ text: String, limit: Int = 200) -> String { AgentAttentionCaption.singleLine(text, limit: limit) }
        func state(_ isOn: Bool, _ problem: String?) -> String { !isOn ? " (off)" : problem != nil ? " (doesn't work)" : "" }
        var out: [String] = []
        let tools = ProjectKit.tools(in: project.id)
        out.append("Tools: " + (tools.isEmpty ? "none" : tools.map { line($0.name, limit: 60) + state($0.isOn, $0.problem) }.joined(separator: ", ")))
        let skills = ProjectSkills.skills(in: project.id)
        out.append("Skills: " + (skills.isEmpty ? "none" : skills.map { line($0.name, limit: 64) + state($0.isOn, $0.problem) }.joined(separator: ", ")))
        for role in [ProjectModelRole.coordinator, .thread] {
            guard let kind = ProjectModels.agent(for: role, of: project) else { continue }
            let models = AgentPaneOptionsMemory.last(for: kind).first(where: \.isModel).map { " It offers: \(offered($0))." } ?? ""
            let who = role == .coordinator ? "The coordinator" : "New threads"
            out.append("\(who): \(AereAgent(kind: kind).displayName), \(line(ProjectModels.row(role, kind, in: project.id).value, limit: 80))"
                       + (ProjectModels.picked(role, kind, in: project.id) == nil ? " (automatic)." : ".") + models)
        }
        let rule = switch ProjectChanges.rule(in: project.id) {
        case .ask: "Changes: the person is asked about each."
        case .alone: "Changes: you may make them; the person is asked about tools, and sees and can undo all."
        case .never: "Changes: the person doesn't let agents make any."
        }
        out.append(rule)
        let instructions = ProjectInstructions.text(in: project.id)
        out.append(instructions.isEmpty ? "Instructions: none" : "Instructions (all of them):\n\(instructions)")
        return out.joined(separator: "\n")
    }
}

extension AgentPaneChat {
    /// A change of its is being made just now.
    var isChangingProject: Bool {
        entries.suffix(40).contains { entry in
            if case .card(let card) = entry.kind, case .projectChange(_, _, _, .working) = card.kind { true } else { false }
        }
    }

    /// The same change waits for the person already.
    func hasAsked(_ change: AgentProjectChange) -> Bool { permissionQueue.contains { $0.question?.change == change } }
}

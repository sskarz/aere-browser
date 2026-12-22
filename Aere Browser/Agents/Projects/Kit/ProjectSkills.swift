//
//  ProjectSkills.swift
//  Aere Browser
//
//  (Project skills, 2026-12-22, part 2 of "Build all three") A project's own skills: folders with a SKILL.md that only that
//  project's chats load, whichever agent runs them.
//
//    - Kept in `<storage folder>/Project Kits/<project>/skills/<name>`, copied from the folder the person picked. The person
//      may change the files there (Show in Finder); new chats have what they say then. `skills.json` beside it names the
//      ones that are turned off.
//    - Only the person adds and removes them (the Context tab). An agent is given a read-only copy (`ProjectSkillCopies`).
//

import Foundation

/// A skill of a project, as its files are now.
nonisolated struct ProjectOwnSkill: Equatable, Identifiable, Sendable {
    /// Its folder's name.
    var id: String
    /// What its SKILL.md calls it, and when to use it.
    var name: String
    var summary: String
    var isOn = true
    /// Why agents can't use it (its files were changed since it was added).
    var problem: String?
    /// The last chat that started couldn't be given it (`problem` says why); the next one tries again.
    var isLeftOut = false
    /// The agents that have one of that name among their own skills too, and so load it in every chat of theirs.
    var alsoLoadedBy: [String] = []
}

@MainActor
enum ProjectSkills {
    static let maxSkills = 20

    private struct File: Codable { var off: [String] = [] }

    /// Skills the last copy had to leave out, and why.
    private static var leftOut: [UUID: [String: String]] = [:]
    private static var shown: [UUID: (stamp: [String], skills: [ProjectOwnSkill])] = [:]

    static func folder(for project: UUID) -> URL {
        ProjectKit.folder(for: project).appendingPathComponent("skills", isDirectory: true)
    }

    private static func file(for project: UUID) -> URL { ProjectKit.folder(for: project).appendingPathComponent("skills.json") }

    /// Where the agents' copies are: `~/.aere/skills` (`~/.aere-dev` for Dev builds), beside the copies of folders.
    static var copies: URL {
        if let tests = ProjectKit.folderOverride { return tests.appendingPathComponent("Copies", isDirectory: true) }
        let name = AereBuildIdentity.current.isDev ? ".aere-dev" : ".aere"
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent(name, isDirectory: true).appendingPathComponent("skills", isDirectory: true)
    }

    // MARK: The list

    private static func off(in project: UUID) -> Set<String> {
        let file = (try? Data(contentsOf: file(for: project))).flatMap { try? JSONDecoder().decode(File.self, from: $0) }
        return Set(file?.off ?? [])
    }

    private static func writeOff(_ off: Set<String>, in project: UUID) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try encoder.encode(File(off: off.sorted())).write(to: file(for: project), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// By name.
    static func skills(in project: UUID) -> [ProjectOwnSkill] {
        read(in: project).map { skill in
            guard skill.problem == nil, skill.isOn, let why = leftOut[project]?[skill.id] else { return skill }
            var skill = skill
            skill.problem = why
            skill.isLeftOut = true
            return skill
        }
    }

    /// As their SKILL.md files say; read again only when one changed.
    private static func read(in project: UUID) -> [ProjectOwnSkill] {
        let manager = FileManager.default, root = folder(for: project)
        let names = ((try? manager.contentsOfDirectory(atPath: root.path)) ?? []).filter { !$0.hasPrefix(".") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        guard !names.isEmpty else {
            shown[project] = nil
            return []
        }
        let off = off(in: project), ownFolders = agentsOwnFolders()
        func skillFile(_ name: String) -> URL { root.appendingPathComponent(name).appendingPathComponent("SKILL.md") }
        let elsewhere = names.map { agentsWithTheirOwn($0, in: ownFolders) }
        let stamp = zip(names, elsewhere).map { name, agents in
            let attributes = try? manager.attributesOfItem(atPath: skillFile(name).path)
            let date = (attributes?[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
            return "\(name)|\(date)|\((attributes?[.size] as? NSNumber)?.intValue ?? -1)|\(off.contains(name))|\(agents)"
        }
        if let kept = shown[project], kept.stamp == stamp { return kept.skills }
        let skills = zip(names, elsewhere).map { name, agents in
            let words = AgentToolsSkills.frontMatter(skillFile(name))
            return ProjectOwnSkill(id: name, name: words.name ?? name, summary: words.description ?? "", isOn: !off.contains(name),
                                   problem: problem(of: words, called: name, file: skillFile(name))
                                       .map { $0.isMissing ? "Its SKILL.md is gone." : $0.text },
                                   alsoLoadedBy: agents)
        }
        shown[project] = (stamp, skills)
        return skills
    }

    private static func agentsOwnFolders() -> [(agent: String, folders: [URL])] {
        // Where CLAUDE_CONFIG_DIR has moved Claude Code's (known once Aere has looked for the agents).
        let moved = AgentToolsServices.testHome == nil ? AgentWorktrees.loginEnvironment?["CLAUDE_CONFIG_DIR"] : nil
        let claudeDir = moved.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
        return AgentToolsServices.kinds.map { kind in
            (AereAgent(kind: kind).displayName,
             AgentToolsSkills.folders(kind, home: AgentToolsServices.home, project: nil, claudeDir: claudeDir).map(\.0))
        }
    }

    private static func agentsWithTheirOwn(_ id: String, in folders: [(agent: String, folders: [URL])]) -> [String] {
        folders.filter { $0.folders.contains { FileManager.default.fileExists(atPath: "\($0.path)/\(id)/SKILL.md") } }.map(\.agent)
    }

    /// Whether a chat of the project has any to load.
    static func hasSkills(in project: UUID) -> Bool { !usable(in: project).isEmpty || ProjectPlugins.hasFiles(in: project) }

    private static func usable(in project: UUID) -> [String] { read(in: project).filter { $0.isOn && $0.problem == nil }.map(\.id) }

    /// Agents choose a skill by its name and its description: one without either is never used, or isn't loaded at all.
    private nonisolated static func problem(of words: (name: String?, description: String?), called name: String, file: URL) -> (text: String, isMissing: Bool)? {
        guard FileManager.default.fileExists(atPath: file.path) else {
            return ("\(name) has no SKILL.md. Pick the folder that has one.", true)
        }
        if words.name == nil || words.description == nil {
            let missing = words.name != nil ? "a description" : words.description != nil ? "a name" : "a name and a description"
            return ("Its SKILL.md needs \(missing) at the top.", false)
        }
        return nil
    }

    // MARK: Changes

    /// What the skill's folder is called here: its name in small letters, digits and dashes.
    nonisolated static func folderName(_ name: String) -> String {
        let out = ProjectTool.dashed(name, limit: 64)
        return out.isEmpty ? "skill" : out
    }

    /// Copies the skill in `picked` into the project. Throws, in a sentence, when it can't be.
    static func add(_ picked: URL, to project: UUID) async throws -> ProjectOwnSkill {
        let source = picked.resolvingSymlinksInPath(), root = folder(for: project)
        let words = AgentToolsSkills.frontMatter(source.appendingPathComponent("SKILL.md"))
        if let problem = problem(of: words, called: picked.lastPathComponent, file: source.appendingPathComponent("SKILL.md")) {
            throw AgentToolsFailure(problem.text)
        }
        let name = words.name ?? picked.lastPathComponent, id = folderName(name)
        if id == "aere" || id.hasPrefix("aere-") {
            throw AgentToolsFailure("“\(name)” is one of Aere’s own skills. Give yours another name.")
        }
        let taken = AgentToolsFailure("This project already has a skill called \(name).")
        let now = skills(in: project)
        if now.contains(where: { $0.id == id }) { throw taken }
        guard now.count < maxSkills else { throw AgentToolsFailure("A project can have \(maxSkills) skills of its own.") }
        try FileManager.default.createDirectory(at: ProjectKit.folder(for: project), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        leftOut[project]?[id] = nil
        let making = root.appendingPathComponent(".adding-\(UUID().uuidString)", isDirectory: true)
        try await Task.detached(priority: .userInitiated) {
            do { try ProjectSkillCopies.copy(source, to: making) } catch {
                ProjectSkillCopies.erase(making)
                throw error
            }
        }.value
        let target = root.appendingPathComponent(id, isDirectory: true)
        do {
            // (The project may be gone, or have one of that name, since the copy began.)
            guard AereProjects.project(project) != nil else { throw AgentToolsFailure("The project is gone.") }
            guard !FileManager.default.fileExists(atPath: target.path) else { throw taken }
            try FileManager.default.moveItem(at: making, to: target)
        } catch {
            ProjectSkillCopies.erase(making)
            throw error
        }
        // One of that name may have been turned off and removed before.
        let off = off(in: project)
        if off.contains(id) { _ = writeOff(off.subtracting([id]), in: project) }
        ProjectSpaces.changed()
        return ProjectOwnSkill(id: id, name: name, summary: words.description ?? "")
    }

    /// False when it couldn't be saved.
    @discardableResult
    static func setOn(_ isOn: Bool, _ id: String, in project: UUID) -> Bool {
        let off = off(in: project)
        guard writeOff(isOn ? off.subtracting([id]) : off.union([id]), in: project) else { return false }
        ProjectSpaces.changed()
        return true
    }

    /// A skill that is in the Trash, for Undo.
    struct Removed: Sendable {
        let skill: ProjectOwnSkill
        fileprivate let trashed: URL
        fileprivate let folder: URL
    }

    /// (Tests) Instead of the person's Trash.
    static var trash: (URL) throws -> URL? = moveToTrash

    private static func moveToTrash(_ folder: URL) throws -> URL? {
        var trashed: NSURL?
        try FileManager.default.trashItem(at: folder, resultingItemURL: &trashed)
        return trashed as URL?
    }

    /// Moves it to the Trash: the person may have changed its files here.
    static func remove(_ id: String, in project: UUID) -> Removed? {
        guard let skill = skills(in: project).first(where: { $0.id == id }) else { return nil }
        let folder = folder(for: project).appendingPathComponent(id, isDirectory: true)
        guard let trashed = try? trash(folder) else { return nil }
        ProjectSpaces.changed()
        return Removed(skill: skill, trashed: trashed, folder: folder)
    }

    static func putBack(_ removed: Removed, in project: UUID) -> Bool {
        guard AereProjects.project(project) != nil, AgentToolsSkills.putBack(removed.trashed, to: removed.folder) else { return false }
        ProjectSpaces.changed()
        return true
    }

    // MARK: Chats

    /// The project's skills that are on, as `kind` reads them. Nil when there is none, or the agent can't be given any.
    static func copy(for kind: AgentPaneAgentKind, in project: UUID) async throws -> ProjectSkillCopy? {
        guard let layout = ProjectSkillCopies.Layout(kind) else { return nil }
        let master = folder(for: project), home = home(of: project)
        var sources = usable(in: project).map {
            ProjectSkillCopies.Source(name: $0, folder: master.appendingPathComponent($0, isDirectory: true))
        }
        let own = Set(sources.map(\.name))
        // (Project marketplace) Claude Code is given whole plugins, with the skills in them.
        if kind != .claude { sources += try await ProjectPlugins.skills(in: project).filter { !own.contains($0.name) } }
        guard !sources.isEmpty else { return nil }
        let made = try await Task.detached(priority: .userInitiated) { [sources] in
            try ProjectSkillCopies.make(sources, layout: layout, in: home)
        }.value
        let left = made.leftOut.filter { own.contains($0.key) }
        if left != leftOut[project] ?? [:] {
            leftOut[project] = left
            ProjectSpaces.changed()
        }
        return made.copy
    }

    /// Where the project's copies are.
    static func home(of project: UUID) -> URL { copies.appendingPathComponent(project.uuidString, isDirectory: true) }

    /// The project was deleted (`ProjectKit.forget` takes its own files).
    static func forgetCopies(of project: UUID) {
        shown[project] = nil
        leftOut[project] = nil
        let home = home(of: project)
        Task.detached(priority: .utility) { ProjectSkillCopies.forget(home) }
    }

    /// At launch.
    static func tidyCopies() async {
        let base = copies
        await Task.detached(priority: .utility) { ProjectSkillCopies.tidy(base) }.value
    }

    static func resetForTests() {
        shown = [:]
        leftOut = [:]
        trash = moveToTrash
    }
}

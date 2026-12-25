//
//  AereSkillFile.swift
//  Aere Browser
//
//  One of Aere's skills for chats (`ArtifactSkill`, `ChatMemorySkill`): a `SKILL.md` in each agent's own skills folder.
//  Only Aere's own file is replaced (it begins with its name), and never from a /tmp or test build (`ProjectSkill`).
//

import Foundation

nonisolated struct AereSkillFile {
    var name: String
    var text: String

    func relativeFolder(for kind: AgentPaneAgentKind) -> String? {
        ProjectSkill.relativeFolder(for: kind).map { ($0 as NSString).deletingLastPathComponent + "/" + name }
    }

    private var start: String { "---\nname: \(name)\n" }

    /// The home folder to write in; nil: none (a test or /tmp build).
    private static func home(_ given: URL?) -> URL? {
        if given == nil && ProjectSkill.homeOverride == nil && !ProjectSkill.mayWriteRealHome { return nil }
        return given ?? ProjectSkill.homeOverride ?? FileManager.default.homeDirectoryForCurrentUser
    }

    /// Brings installed copies up to date (only Aere's own file, only when its text changed). Off the main thread.
    func migrateInstalled(home given: URL? = nil) {
        guard let home = Self.home(given) else { return }
        for kind in AgentPaneAgentKind.allCases {
            guard let relative = relativeFolder(for: kind) else { continue }
            let file = home.appendingPathComponent(relative, isDirectory: true).appendingPathComponent("SKILL.md")
            guard let existing = try? String(contentsOf: file, encoding: .utf8), existing != text, existing.hasPrefix(start) else { continue }
            install(for: kind, home: home)
        }
    }

    /// Writes the skill for `kind` under `home` unless it's already there with this text. Returns where (nil: none).
    @discardableResult
    func install(for kind: AgentPaneAgentKind, home given: URL? = nil) -> String? {
        guard let home = Self.home(given), let relative = relativeFolder(for: kind) else { return nil }
        let file = home.appendingPathComponent(relative, isDirectory: true).appendingPathComponent("SKILL.md")
        let existing = try? String(contentsOf: file, encoding: .utf8)
        if existing == text { return file.path }
        let ours = existing?.hasPrefix(start) ?? true
        do {
            try AgentConnectFiles.write(Data(text.utf8), to: file, home: home, backup: !ours, insideHome: true)
            return file.path
        } catch {
            AgentPaneLog.notice("couldn't write the \(name) skill for \(kind.rawValue): \(error.localizedDescription)")
            return nil
        }
    }
}

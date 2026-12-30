//
//  AereSkillFile.swift
//  Aere Browser
//
//  One of Aere's skills for chats (`ArtifactSkill`, `ChatMemorySkill`): a `SKILL.md` in each agent's own skills folder,
//  and beside it at most one more file, which only an agent that needs it reads.
//  Only Aere's own file is replaced (it begins with its name), and never from a /tmp or test build (`ProjectSkill`).
//

import Foundation

nonisolated struct AereSkillFile {
    var name: String
    var text: String
    var guide: Guide?

    /// A file beside `SKILL.md`, which points to it. Its first line is Aere's mark.
    struct Guide {
        var file: String
        var text: String
        var start: String { String(text.prefix { $0 != "\n" }) + "\n" }
    }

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
            guard let existing = try? String(contentsOf: file, encoding: .utf8), existing.hasPrefix(start) else { continue }
            let beside = guide.flatMap { try? String(contentsOf: file.deletingLastPathComponent().appendingPathComponent($0.file), encoding: .utf8) }
            guard existing != text || beside != guide?.text else { continue }
            install(for: kind, home: home)
        }
    }

    /// Writes the skill for `kind` under `home` unless it's already there with this text. Returns where (nil: none).
    @discardableResult
    func install(for kind: AgentPaneAgentKind, home given: URL? = nil) -> String? {
        guard let home = Self.home(given), let relative = relativeFolder(for: kind) else { return nil }
        let folder = home.appendingPathComponent(relative, isDirectory: true), file = folder.appendingPathComponent("SKILL.md")
        func put(_ text: String, _ start: String, at file: URL) throws {
            let existing = try? String(contentsOf: file, encoding: .utf8)
            guard existing != text else { return }
            _ = try AgentConnectFiles.write(Data(text.utf8), to: file, home: home, backup: existing?.hasPrefix(start) == false, insideHome: true)
        }
        do {
            // (First, so that `SKILL.md` never points to nothing.)
            if let guide { try put(guide.text, guide.start, at: folder.appendingPathComponent(guide.file)) }
            try put(text, start, at: file)
            return file.path
        } catch {
            AgentPaneLog.notice("couldn't write the \(name) skill for \(kind.rawValue): \(error.localizedDescription)")
            return nil
        }
    }
}

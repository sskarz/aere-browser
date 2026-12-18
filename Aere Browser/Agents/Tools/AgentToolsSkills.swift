//
//  AgentToolsSkills.swift
//  Aere Browser
//
//  (PR MCP servers & skills, 2026-12-17) The skills each agent reads: every folder with a SKILL.md in its skills
//  folders, as its docs list them.
//
//    Claude Code  ~/.claude/skills                                  project .claude/skills
//    Codex        ~/.codex/skills, ~/.agents/skills                  project .codex/skills, .agents/skills
//    OpenCode     ~/.config/opencode/skills|skill, ~/.claude/skills, project .opencode/skills|skill, .claude/skills,
//                 ~/.agents/skills                                   .agents/skills
//    Antigravity  ~/.gemini/config/skills, ~/.agents/skills,         project .agents/skills
//                 ~/.gemini/antigravity-cli/skills, ~/.gemini/skills
//
//  "Add a skill…" copies a chosen folder (it must hold a SKILL.md) into the agent's own folder (the first of each list:
//  ~/.claude/skills, ~/.agents/skills, ~/.config/opencode/skills, ~/.gemini/skills, or the project's). Removing moves the
//  folder to the Trash, with Undo. Aere's own skills ("aere", "aere-projects") are listed but taken out only by
//  Disconnect in "Your agents".
//

import Foundation

nonisolated struct AgentToolsSkill: Sendable, Equatable, Identifiable {
    var name: String
    var summary: String
    var folder: URL
    var scope: AgentToolsScope
    /// Aere's own skill (Disconnect removes it).
    var isAeres: Bool
    /// Other agents read this folder too ("~/.agents/skills").
    var sharedWith: [String]

    var id: String { folder.path }
}

nonisolated enum AgentToolsSkills {
    /// Aere's own skills' folder names.
    static let aereNames: Set<String> = ["aere", ProjectSkill.folderName]

    /// Where `kind` reads skills, most specific first (the first of a scope is where new ones go).
    /// `claudeDir`: Claude Code's config folder when CLAUDE_CONFIG_DIR moves it (else ~/.claude).
    static func folders(_ kind: AgentPaneAgentKind, home: URL, project: URL?, claudeDir: URL? = nil) -> [(URL, AgentToolsScope)] {
        func h(_ path: String) -> (URL, AgentToolsScope) { (home.appendingPathComponent(path, isDirectory: true), .everywhere) }
        func p(_ path: String) -> (URL, AgentToolsScope)? {
            project.map { ($0.appendingPathComponent(path, isDirectory: true), .project) }
        }
        switch kind {
        case .claude:
            let user = claudeDir.map { ($0.appendingPathComponent("skills", isDirectory: true), AgentToolsScope.everywhere) }
            return [p(".claude/skills")].compactMap { $0 } + [user ?? h(".claude/skills")]
        case .codex:
            return [p(".agents/skills"), p(".codex/skills")].compactMap { $0 } + [h(".agents/skills"), h(".codex/skills")]
        case .opencode:
            return [p(".opencode/skills"), p(".opencode/skill"), p(".claude/skills"), p(".agents/skills")].compactMap { $0 }
                + [h(".config/opencode/skills"), h(".config/opencode/skill"), h(".claude/skills"), h(".agents/skills")]
        case .antigravity:
            return [p(".agents/skills")].compactMap { $0 }
                + [h(".gemini/skills"), h(".gemini/config/skills"), h(".agents/skills"), h(".gemini/antigravity-cli/skills")]
        case .copilot:
            return []
        }
    }

    /// Where "Add a skill…" puts one for `scope`.
    static func destination(_ kind: AgentPaneAgentKind, home: URL, project: URL?, scope: AgentToolsScope,
                            claudeDir: URL? = nil) -> URL? {
        folders(kind, home: home, project: project, claudeDir: claudeDir).first { $0.1 == scope }?.0
    }

    /// The agents (other than `kind`) that read `folder`.
    static func readers(of folder: URL, besides kind: AgentPaneAgentKind, home: URL, project: URL?,
                        claudeDir: URL? = nil) -> [String] {
        AgentToolsServices.kinds.filter { $0 != kind }.filter { other in
            folders(other, home: home, project: project, claudeDir: claudeDir).contains { $0.0.standardizedFileURL == folder.standardizedFileURL }
        }.map { AereAgent(kind: $0).displayName }
    }

    static func list(_ kind: AgentPaneAgentKind, home: URL, project: URL?, claudeDir: URL? = nil) -> [AgentToolsSkill] {
        let manager = FileManager.default
        var skills: [AgentToolsSkill] = []
        var seen: Set<String> = []
        for (folder, scope) in folders(kind, home: home, project: project, claudeDir: claudeDir) {
            guard let names = try? manager.contentsOfDirectory(atPath: folder.path) else { continue }
            let shared = readers(of: folder, besides: kind, home: home, project: project, claudeDir: claudeDir)
            for name in names.sorted() where !name.hasPrefix(".") {
                let skillFolder = folder.appendingPathComponent(name, isDirectory: true)
                let file = skillFolder.appendingPathComponent("SKILL.md")
                guard manager.fileExists(atPath: file.path), seen.insert(skillFolder.standardizedFileURL.path).inserted else { continue }
                let (title, summary) = frontMatter(file)
                skills.append(AgentToolsSkill(name: title ?? name, summary: summary ?? "", folder: skillFolder, scope: scope,
                                              isAeres: aereNames.contains(name), sharedWith: shared))
            }
        }
        return skills
    }

    /// `name:` and `description:` from SKILL.md's front matter.
    static func frontMatter(_ file: URL) -> (name: String?, description: String?) {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return (nil, nil) }
        defer { try? handle.close() }
        let text = String(decoding: (try? handle.read(upToCount: 16_384)) ?? Data(), as: UTF8.self)
        let lines = text.components(separatedBy: .newlines)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return (nil, nil) }
        var name: String?
        var description: String?
        for line in lines.dropFirst() {
            if line.trimmingCharacters(in: .whitespaces) == "---" { break }
            func value(_ key: String) -> String? {
                guard line.hasPrefix(key + ":") else { return nil }
                var text = line.dropFirst(key.count + 1).trimmingCharacters(in: .whitespaces)
                if text.count >= 2, let first = text.first, first == text.last, first == "\"" || first == "'" {
                    text = String(text.dropFirst().dropLast())
                }
                return text.isEmpty ? nil : text
            }
            name = name ?? value("name")
            description = description ?? value("description")
        }
        return (name, description)
    }

    /// Why `folder` can't be added as a skill (nil: it can).
    static func problem(adding folder: URL, to destination: URL) -> String? {
        let manager = FileManager.default
        guard manager.fileExists(atPath: folder.appendingPathComponent("SKILL.md").path) else {
            return "\(folder.lastPathComponent) has no SKILL.md, so it isn't a skill. Pick the folder that holds SKILL.md."
        }
        if folder.standardizedFileURL.deletingLastPathComponent() == destination.standardizedFileURL {
            return "\(folder.lastPathComponent) is already in that skills folder."
        }
        if manager.fileExists(atPath: destination.appendingPathComponent(folder.lastPathComponent).path) {
            return "There's already a skill called \(folder.lastPathComponent) there."
        }
        return nil
    }

    /// Copies the skill folder into `destination` (made when missing). Returns where it went.
    static func add(_ folder: URL, to destination: URL) throws -> URL {
        if let problem = problem(adding: folder, to: destination) { throw AgentToolsFailure(problem) }
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let target = destination.appendingPathComponent(folder.lastPathComponent, isDirectory: true)
        try FileManager.default.copyItem(at: folder, to: target)
        return target
    }

    /// Moves the skill's folder to the Trash; returns where it is there (for Undo).
    static func trash(_ skill: AgentToolsSkill) throws -> URL? {
        var trashed: NSURL?
        try FileManager.default.trashItem(at: skill.folder, resultingItemURL: &trashed)
        return trashed as URL?
    }

    /// Undo: back from the Trash to where it was. False when either place changed meanwhile.
    static func putBack(_ trashed: URL, to folder: URL) -> Bool {
        let manager = FileManager.default
        guard manager.fileExists(atPath: trashed.path), !manager.fileExists(atPath: folder.path) else { return false }
        return (try? manager.moveItem(at: trashed, to: folder)) != nil
    }
}

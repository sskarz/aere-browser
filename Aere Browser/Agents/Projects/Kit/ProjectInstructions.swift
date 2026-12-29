//
//  ProjectInstructions.swift
//  Aere Browser
//
//  (Project instructions, 2026-12-22, part 3 of "Build all three") What the person wrote for every chat of one project.
//
//    - One text, `<storage folder>/Project Kits/<project>/instructions.md`, written only in the project’s
//      settings (`ProjectInstructionsBox`), or as an agent asked and the person allowed (`ProjectChanges`).
//    - A chat of the project, with any agent, gets it word for word when its agent starts, through that agent's own way of
//      adding to its instructions; Aere puts nothing before, after or into it. This is the one text of the person's that
//      Aere hands to an agent as instructions (Sanskar's pick, 2026-12-22, an exception to "no injected prompts"):
//
//        Claude Code   ACP `systemPrompt` {mode: append}
//        Codex         the thread's `developerInstructions`, before the person's own from config.toml
//        Antigravity   `_meta.antigravity.systemPrompt.append`
//        OpenCode      a file named in its inline config's `instructions` (a read-only copy, `ProjectSkillCopies.file`)
//
//    - A chat of another project, or of none, never has it. A chat that is already open may keep the words it started with.
//

import AereAgentKit
import Foundation

/// What a chat's project has of its own beside its tools, ready for the agent that is about to start.
nonisolated struct ProjectChatKit: Equatable, Sendable {
    var skills: ProjectSkillCopy?
    /// (Project marketplace) Its plugins, whole, for Claude Code.
    var plugins: [URL] = []
    var instructions: String?
    /// The same words in a file, for an agent that reads them from one (OpenCode).
    var instructionsFile: URL?
    /// Servers of the agent's own settings that are off in this project (`ProjectSharedTools`).
    var hiddenServers: [String] = []
}

@MainActor
enum ProjectInstructions {
    static let maxLength = 4_000

    private static func file(for project: UUID) -> URL { ProjectKit.folder(for: project).appendingPathComponent("instructions.md") }

    /// "" when there are none.
    static func text(in project: UUID) -> String {
        (try? String(contentsOf: file(for: project), encoding: .utf8)) ?? ""
    }

    /// What is wrong with `text`, in a sentence (nil: it can be saved).
    static func problem(_ text: String) -> String? {
        let extra = text.count - maxLength
        if extra > 0 { return "That’s \(extra) \(extra == 1 ? "character" : "characters") too many. Longer notes fit in the project’s memory or in a skill." }
        return text.contains("\0") ? "There is a hidden character in it. Paste it as plain text." : nil
    }

    /// Saves `text` as it is; nothing but spaces and empty lines counts as none. False (and nothing changed) when it couldn't be.
    static func save(_ text: String, in project: UUID) -> Bool {
        guard problem(text) == nil else { return false }
        let url = file(for: project), manager = FileManager.default
        do {
            if text.allSatisfy(\.isWhitespace) {
                if manager.fileExists(atPath: url.path) { try manager.removeItem(at: url) }
            } else {
                try manager.createDirectory(at: ProjectKit.folder(for: project), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try Data(text.utf8).write(to: url, options: .atomic)
                try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
        } catch {
            return false
        }
        ProjectSpaces.changed()
        return true
    }

    /// The words in a file an agent may read (nil: there are none).
    static func copy(in project: UUID) async throws -> URL? {
        let text = text(in: project), home = ProjectSkills.copies.appendingPathComponent(project.uuidString, isDirectory: true)
        guard !text.isEmpty else { return nil }
        return try await Task.detached(priority: .userInitiated) { try ProjectSkillCopies.file(of: text, in: home) }.value
    }
}

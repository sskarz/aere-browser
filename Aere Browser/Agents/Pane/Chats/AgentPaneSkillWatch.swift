//
//  AgentPaneSkillWatch.swift
//  Aere Browser
//
//  (PR 2, agent commands) A skill the person adds while a chat is open shows in its "/" menu, as in the agent's own
//  terminal (which reads its skill folders again). Over ACP, Claude Code sends its list again only after the next turn,
//  and OpenCode and Antigravity never do; so while a chat runs, Aere watches the folders that agent reads skills from
//  (FSEvents: no polling) and adds the skills that appear there and the agent didn't list, with the name and
//  description of their SKILL.md. Checked per agent (2026-12-17, a skill made mid-chat, then "/name" in the same
//  chat): Claude Code and OpenCode run it there, so it's listed as is; Antigravity runs only the skills it had when the
//  chat started, so it's listed "in a new chat". Codex sends `skills/changed` and its client lists its skills again
//  (no watch). Only skills that weren't there when the watch started are added: what the agent didn't list then it
//  chose not to list (another plugin's, a disabled one).
//

import AereAgentKit
import CoreServices
import Foundation

@MainActor
final class AgentPaneSkillWatch {
    /// The skill folders `kind` reads for a chat in `folder` (that folder and the ones above it, up to its git
    /// project's top or the home folder, and the person's own).
    static func folders(for kind: AgentPaneAgentKind, in folder: URL?, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        let ancestors = folder.map { projectFolders(from: $0, home: home) } ?? []
        func each(_ names: [String]) -> [URL] { ancestors.flatMap { dir in names.map { dir.appendingPathComponent($0, isDirectory: true) } } }
        func mine(_ paths: [String]) -> [URL] { paths.map { home.appendingPathComponent($0, isDirectory: true) } }
        switch kind {
        case .claude:
            return each([".claude/skills"]) + mine([".claude/skills"])
        case .opencode:
            return each([".opencode/skills", ".opencode/skill", ".claude/skills", ".agents/skills"])
                + mine([".config/opencode/skills", ".config/opencode/skill", ".claude/skills", ".agents/skills"])
        case .antigravity:
            return each([".agents/skills", ".agent/skills", "_agents/skills", "_agent/skills"])
                + mine([".gemini/config/skills", ".agents/skills", ".gemini/antigravity-cli/skills", ".gemini/skills"])
        case .codex, .copilot:
            return []
        }
    }

    /// Whether `kind` runs a skill added mid-chat in that same chat.
    static func runsNewSkillsAtOnce(_ kind: AgentPaneAgentKind) -> Bool { kind != .antigravity }

    /// `folder` and the folders above it up to the one holding `.git` (12 at most, never the home folder or above). A
    /// folder in no git repository is only itself (an Aere chat's scratch folder in $TMPDIR, a plain folder anywhere):
    /// the folders above it aren't the project's.
    static func projectFolders(from folder: URL, home: URL) -> [URL] {
        var found: [URL] = []
        var dir = folder.standardizedFileURL
        let homePath = home.standardizedFileURL.path
        for _ in 0..<12 {
            if dir.path == homePath || dir.path == "/" { return [folder.standardizedFileURL] }
            found.append(dir)
            if FileManager.default.fileExists(atPath: dir.appendingPathComponent(".git").path) { return found }
            dir = dir.deletingLastPathComponent()
        }
        return [folder.standardizedFileURL]
    }

    /// The skills in `folders` (each a folder with a SKILL.md): their front matter's name (else the folder's) and description.
    nonisolated static func skills(in folders: [URL]) -> [(name: String, description: String)] {
        var found: [(name: String, description: String)] = []
        var names = Set<String>()
        let files = FileManager.default
        for folder in folders {
            guard let entries = try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).prefix(500) {
                let file = entry.appendingPathComponent("SKILL.md")
                guard let handle = try? FileHandle(forReadingFrom: file) else { continue }
                let head = (try? handle.read(upToCount: 16 * 1024)) ?? Data()
                try? handle.close()
                let meta = frontMatter(String(decoding: head, as: UTF8.self))
                let name = meta["name"] ?? entry.lastPathComponent
                guard !name.isEmpty, !name.contains(where: { $0.isWhitespace || $0 == "/" }), !names.contains(name.lowercased()) else { continue }
                names.insert(name.lowercased())
                found.append((name, AgentAttentionCaption.singleLine(meta["description"] ?? "", limit: 300)))
            }
        }
        return found
    }

    /// `name:` and `description:` of a SKILL.md's front matter (`---` … `---`), plain or quoted, one line or folded.
    nonisolated static func frontMatter(_ text: String) -> [String: String] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .init(charactersIn: "\r")) }
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return [:] }
        var values: [String: String] = [:]
        var key: String?
        for line in lines.dropFirst() {
            if line.trimmingCharacters(in: .whitespaces) == "---" { break }
            if let current = key, line.first == " " || line.first == "\t" {
                // A folded value's next line.
                let more = line.trimmingCharacters(in: .whitespaces)
                values[current] = [values[current] ?? "", more].filter { !$0.isEmpty }.joined(separator: " ")
                continue
            }
            key = nil
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces)
            guard name == "name" || name == "description" else { continue }
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if value == ">" || value == "|" || value == ">-" || value == "|-" { value = "" }
            if value.count >= 2, let first = value.first, first == "\"" || first == "'", value.last == first {
                value = String(value.dropFirst().dropLast())
            }
            values[name] = value
            key = name
        }
        return values
    }

    private let folders: [URL]
    private let onChange: ([(name: String, description: String)]) -> Void
    nonisolated(unsafe) private var stream: FSEventStreamRef?
    /// Skills there when the watch started: never added.
    private var startedWith = Set<String>()
    /// Rescans (tests).
    private(set) var scans = 0

    /// Starts watching `folders`; `onChange` gets the skills that appeared since (none: an empty list).
    init?(folders: [URL], home: URL = FileManager.default.homeDirectoryForCurrentUser,
          onChange: @escaping ([(name: String, description: String)]) -> Void) {
        guard !folders.isEmpty else { return nil }
        self.folders = folders
        self.onChange = onChange
        startedWith = Set(Self.skills(in: folders).map { $0.name.lowercased() })
        let roots = Self.watchRoots(for: folders, home: home)
        guard !roots.isEmpty else { return nil }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            // Only a change in a skills folder counts (a project's own files change all the time).
            guard list.prefix(count).contains(where: { $0.contains("/skills") || $0.contains("/skill/") || $0.hasSuffix("/skill") }) else { return }
            let watch = Unmanaged<AgentPaneSkillWatch>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated { watch.rescan() }
        }
        guard let stream = FSEventStreamCreate(nil, callback, &context, Array(roots) as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3,
                                               FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer))
        else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    /// FSEvents watches folders that exist: each skill folder's nearest one that does, two levels up at most (`skills`,
    /// then `.claude`, then the project folder), and never the home folder, "/", the system's folders or the folders
    /// macOS guards (~/Documents, ~/Desktop, ~/Downloads themselves). A skill folder with no such folder yet
    /// (`~/.agents` missing) is left out, and seen in the next chat.
    nonisolated static func watchRoots(for folders: [URL], home: URL) -> [String] {
        let homePath = home.standardizedFileURL.path
        let refused = Set([homePath, "/", "/private", "/var", "/private/var", "/tmp", "/private/tmp", "/Users", "/Volumes",
                           "/var/folders", "/private/var/folders"]
                          + ["Documents", "Desktop", "Downloads", "Library"].map { home.appendingPathComponent($0).standardizedFileURL.path })
        var roots: [String] = []
        for folder in folders {
            var dir = folder.standardizedFileURL
            var climbed = 0
            while !FileManager.default.fileExists(atPath: dir.path), climbed < 2 {
                dir = dir.deletingLastPathComponent()
                climbed += 1
            }
            guard !refused.contains(dir.path), dir.pathComponents.count > 2, FileManager.default.fileExists(atPath: dir.path),
                  !roots.contains(dir.path) else { continue }
            roots.append(dir.path)
        }
        return roots
    }

    /// Reads the folders again (also from tests).
    func rescan() {
        scans += 1
        onChange(Self.skills(in: folders).filter { !startedWith.contains($0.name.lowercased()) })
    }

    func stop() {
        guard let stream else { return }
        self.stream = nil
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}

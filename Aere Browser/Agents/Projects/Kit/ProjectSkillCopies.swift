//
//  ProjectSkillCopies.swift
//  Aere Browser
//
//  (Project skills, 2026-12-22, part 2 of "Build all three") The files of a project's own skills: what may be added, and the
//  read-only copy an agent is given.
//
//  The project's own files are never handed to an agent: it could change what the project's other chats are taught. It gets
//  a copy in `~/.aere/skills/<project>/<what is in it>-<layout>/`, laid out where that agent looks for skills:
//
//    Claude Code   the copy is an extra root (ACP `additionalDirectories`), skills in its `.claude/skills`
//    Antigravity   the same, in `.agents/skills`
//    Codex         `skills/extraRoots/set` with the copy's skills folder
//    OpenCode      the same folder in its inline config (`AgentOpenCodeEnvironment.addingSkills`)
//
//  The copy is named after its contents, so chats with the same skills share one, a reopened chat finds the same path (the
//  agent's saved context names it), and one an agent changed is noticed and made again before the next chat starts with it. Not in the storage
//  folder ("Application Support" has a space in it): skills run their scripts by path, and not all of them quote it.
//

import CryptoKit
import Foundation

/// The copy an agent is given: the folder to name as an extra root, and the one in it that holds the skills.
nonisolated struct ProjectSkillCopy: Equatable, Sendable {
    let root: URL
    let skills: URL
}

nonisolated enum ProjectSkillCopies {
    enum Layout: String, Sendable {
        case claude, agents

        init?(_ kind: AgentPaneAgentKind) {
            switch kind {
            case .claude: self = .claude
            case .codex, .opencode, .antigravity: self = .agents
            case .copilot: return nil
            }
        }

        var folder: String { self == .claude ? ".claude" : ".agents" }
    }

    /// The agents that read skills in the extra roots of a session.
    static func readsExtraRoots(_ kind: AgentPaneAgentKind) -> Bool { kind == .claude || kind == .antigravity }

    static let maxFiles = 500
    static let maxBytes = 20 * 1_048_576
    /// A copy no chat has started with for this long goes at launch; it is made again when one needs it.
    static let keptFor: TimeInterval = 7 * 24 * 3600

    // MARK: What is in a skill

    struct Entry: Equatable {
        enum Kind: Equatable { case folder, file(isExecutable: Bool), link(String) }
        /// From the skill's folder.
        let path: String
        let kind: Kind
    }

    private static let leftOut: Set<String> = [".git", ".DS_Store"]

    /// Everything in `folder`, in a fixed order. Throws, in a sentence, for what can't be a skill: too much, or a link to
    /// something outside it (the copy would lead an agent there).
    static func entries(of folder: URL) throws -> [Entry] {
        let manager = FileManager.default, name = folder.lastPathComponent
        guard let walk = manager.enumerator(atPath: folder.path) else { throw AgentToolsFailure("Aere couldn't read \(name).") }
        var entries: [Entry] = []
        var bytes = 0
        while let path = walk.nextObject() as? String {
            let attributes = try manager.attributesOfItem(atPath: folder.path + "/" + path)
            let type = attributes[.type] as? FileAttributeType
            if leftOut.contains((path as NSString).lastPathComponent) {
                if type == .typeDirectory { walk.skipDescendants() }
                continue
            }
            switch type {
            case .typeDirectory?:
                entries.append(Entry(path: path, kind: .folder))
            case .typeRegular?:
                bytes += (attributes[.size] as? NSNumber)?.intValue ?? 0
                let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
                entries.append(Entry(path: path, kind: .file(isExecutable: mode & 0o100 != 0)))
            case .typeSymbolicLink?:
                let destination = try manager.destinationOfSymbolicLink(atPath: folder.path + "/" + path)
                guard stays(destination, from: path) else {
                    throw AgentToolsFailure("\(name) has a link to something outside it (\(path)).")
                }
                entries.append(Entry(path: path, kind: .link(destination)))
            default:
                throw AgentToolsFailure("\(name) has something in it that isn't a file (\(path)).")
            }
            guard entries.count <= maxFiles else { throw AgentToolsFailure("\(name) has more than \(maxFiles) files in it.") }
            guard bytes <= maxBytes else { throw AgentToolsFailure("\(name) is bigger than \(maxBytes / 1_048_576) MB.") }
        }
        return entries.sorted { $0.path < $1.path }
    }

    /// Whether a link at `path` (in the skill) to `destination` ends inside the skill. Up first, then only down: a ".." after
    /// a name could go up from wherever another link leads.
    private static func stays(_ destination: String, from path: String) -> Bool {
        guard !destination.hasPrefix("/") else { return false }
        let parts = destination.split(separator: "/").filter { $0 != "." }
        let ups = parts.prefix { $0 == ".." }.count
        return ups < path.split(separator: "/").count && !parts.dropFirst(ups).contains("..")
    }

    /// Copies a skill's files. `target` must not be there yet.
    static func copy(_ source: URL, to target: URL) throws {
        let entries = try entries(of: source), manager = FileManager.default
        try manager.createDirectory(at: target, withIntermediateDirectories: true)
        for entry in entries {
            let place = target.path + "/" + entry.path
            switch entry.kind {
            case .folder:
                try manager.createDirectory(atPath: place, withIntermediateDirectories: true)
            case .file(let isExecutable):
                try Data(contentsOf: URL(fileURLWithPath: source.path + "/" + entry.path)).write(to: URL(fileURLWithPath: place))
                try manager.setAttributes([.posixPermissions: isExecutable ? 0o700 : 0o600], ofItemAtPath: place)
            case .link(let destination):
                try manager.createSymbolicLink(atPath: place, withDestinationPath: destination)
            }
        }
    }

    /// What tells one set of skills from another: every name, link and byte in the folders `names` of `folder`.
    static func fingerprint(of names: [String], in folder: URL) throws -> String {
        var hash = SHA256()
        func add(_ text: String) {
            hash.update(data: Data("\(text.utf8.count):\(text)".utf8))
        }
        for name in names.sorted() {
            add(name)
            let skill = folder.appendingPathComponent(name, isDirectory: true)
            for entry in try entries(of: skill) {
                add(entry.path)
                switch entry.kind {
                case .folder: add("folder")
                case .link(let destination): add("link"); add(destination)
                case .file(let isExecutable):
                    let data = try Data(contentsOf: URL(fileURLWithPath: skill.path + "/" + entry.path))
                    add(isExecutable ? "program" : "file")
                    add("\(data.count)")
                    hash.update(data: data)
                }
            }
        }
        return hash.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: The copy

    /// One at a time: chats that start together would take each other's copy away while they make it.
    private static let lock = NSLock()

    /// The copy of the skills `names` of `master` for `layout`, made when it isn't there (or isn't as it was made). A skill
    /// that can't be copied (the person may have put anything in its folder since) is left out, with the reason.
    static func make(_ names: [String], from master: URL, layout: Layout, in home: URL) throws -> (copy: ProjectSkillCopy?, leftOut: [String: String]) {
        var leftOut: [String: String] = [:]
        let good = names.filter { name in
            do { _ = try entries(of: master.appendingPathComponent(name, isDirectory: true)) } catch { leftOut[name] = error.localizedDescription }
            return leftOut[name] == nil
        }
        guard !good.isEmpty else { return (nil, leftOut) }
        return (try lock.withLock { try makeAlone(good, from: master, layout: layout, in: home) }, leftOut)
    }

    private static func makeAlone(_ names: [String], from master: URL, layout: Layout, in home: URL) throws -> ProjectSkillCopy {
        let manager = FileManager.default
        func place(_ fingerprint: String) -> ProjectSkillCopy {
            let root = home.appendingPathComponent("\(fingerprint)-\(layout.rawValue)", isDirectory: true)
            return ProjectSkillCopy(root: root, skills: skills(in: root, layout))
        }
        let wanted = place(try fingerprint(of: names, in: master))
        if isWhole(wanted, layout) {
            protect(wanted.root, isReadOnly: true)
            try? manager.setAttributes([.modificationDate: Date()], ofItemAtPath: wanted.root.path)
            return wanted
        }
        try manager.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let making = home.appendingPathComponent(".making-\(UUID().uuidString)", isDirectory: true)
        defer { erase(making) }
        for name in names {
            try copy(master.appendingPathComponent(name, isDirectory: true),
                     to: skills(in: making, layout).appendingPathComponent(name, isDirectory: true))
        }
        // Named after what was copied: the person may have saved a file meanwhile.
        let made = place(try fingerprint(of: names, in: skills(in: making, layout)))
        if !isWhole(made, layout) {
            erase(made.root)
            try manager.moveItem(at: making, to: made.root)
        }
        protect(made.root, isReadOnly: true)
        return made
    }

    /// (Project instructions) `text` in a read-only file of its own beside the copies, for an agent that reads the project's
    /// instructions from a file (OpenCode). Named after what is in it, as they are.
    static func file(of text: String, in home: URL) throws -> URL {
        try lock.withLock {
            let manager = FileManager.default, data = Data(text.utf8)
            let name = SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
            let root = home.appendingPathComponent("\(name)-instructions", isDirectory: true)
            let file = root.appendingPathComponent("instructions.md")
            if (try? Data(contentsOf: file)) != data {
                erase(root)
                try manager.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try data.write(to: file)
            }
            try? manager.setAttributes([.modificationDate: Date()], ofItemAtPath: root.path)
            protect(root, isReadOnly: true)
            return file
        }
    }

    private static func skills(in root: URL, _ layout: Layout) -> URL {
        root.appendingPathComponent(layout.folder, isDirectory: true).appendingPathComponent("skills", isDirectory: true)
    }

    /// Whether the copy is there and holds what its name says, and nothing else: an agent also reads settings in a root's
    /// `.claude`, so a file put beside the skills counts as a change too.
    private static func isWhole(_ copy: ProjectSkillCopy, _ layout: Layout) -> Bool {
        func names(in folder: URL) -> [String]? {
            (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.filter { $0 != ".DS_Store" }
        }
        guard names(in: copy.root) == [layout.folder], names(in: copy.skills.deletingLastPathComponent()) == ["skills"],
              let skills = names(in: copy.skills), let found = try? fingerprint(of: skills, in: copy.skills) else { return false }
        return copy.root.lastPathComponent == "\(found)-\(layout.rawValue)"
    }

    /// Read-only (or writable again) all the way down; links are left alone.
    private static func protect(_ root: URL, isReadOnly: Bool) {
        let manager = FileManager.default
        func set(_ path: String) {
            guard let attributes = try? manager.attributesOfItem(atPath: path), let type = attributes[.type] as? FileAttributeType,
                  type != .typeSymbolicLink else { return }
            let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
            let runs = type == .typeDirectory || mode & 0o100 != 0
            try? manager.setAttributes([.posixPermissions: (isReadOnly ? 0o400 : 0o600) | (runs ? 0o100 : 0)], ofItemAtPath: path)
        }
        // A folder that can't be opened can't be walked: open before, close after.
        if !isReadOnly { set(root.path) }
        let walk = manager.enumerator(atPath: root.path)
        var paths: [String] = []
        while let path = walk?.nextObject() as? String {
            if isReadOnly { paths.append(path) } else { set(root.path + "/" + path) }
        }
        for path in paths { set(root.path + "/" + path) }
        if isReadOnly { set(root.path) }
    }

    /// A read-only folder can't be emptied, so it is made writable first.
    static func erase(_ root: URL) {
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        protect(root, isReadOnly: false)
        try? FileManager.default.removeItem(at: root)
    }

    /// The project was deleted.
    static func forget(_ home: URL) { lock.withLock { erase(home) } }

    /// At launch: copies no chat has started with for a while, and ones left half made.
    static func tidy(_ base: URL, now: Date = Date()) {
        let manager = FileManager.default
        func inside(_ folder: URL) -> [String] { (try? manager.contentsOfDirectory(atPath: folder.path)) ?? [] }
        for project in inside(base) where UUID(uuidString: project) != nil {
            let home = base.appendingPathComponent(project, isDirectory: true)
            for name in inside(home) {
                let copy = home.appendingPathComponent(name, isDirectory: true)
                lock.withLock {
                    // (Read under the lock: a chat may have taken it into use just now.)
                    let used = (try? manager.attributesOfItem(atPath: copy.path))?[.modificationDate] as? Date ?? now
                    if now.timeIntervalSince(used) > keptFor { erase(copy) }
                }
            }
            lock.withLock { if inside(home).isEmpty { try? manager.removeItem(at: home) } }
        }
    }
}

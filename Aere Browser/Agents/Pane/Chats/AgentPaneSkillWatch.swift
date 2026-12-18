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

    typealias Found = (name: String, description: String)

    /// The skills in `folders` (each a folder with a SKILL.md): their front matter's name (else the folder's) and description.
    nonisolated static func skills(in folders: [URL]) -> [Found] {
        merge(folders.map { skills(inFolder: $0) })
    }

    /// The skills of one skill folder (500 at most), in name order.
    nonisolated static func skills(inFolder folder: URL) -> [Found] {
        var found: [Found] = []
        guard let entries = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        else { return [] }
        for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).prefix(500) {
            let file = entry.appendingPathComponent("SKILL.md")
            guard let handle = try? FileHandle(forReadingFrom: file) else { continue }
            let head = (try? handle.read(upToCount: 16 * 1024)) ?? Data()
            try? handle.close()
            let meta = frontMatter(String(decoding: head, as: UTF8.self))
            let name = meta["name"] ?? entry.lastPathComponent
            guard !name.isEmpty, !name.contains(where: { $0.isWhitespace || $0 == "/" }) else { continue }
            found.append((name, AgentAttentionCaption.singleLine(meta["description"] ?? "", limit: 300)))
        }
        return found
    }

    /// Each folder's skills in turn, the first of a name winning (as the agents read them).
    nonisolated static func merge(_ lists: [[Found]]) -> [Found] {
        var found: [Found] = []
        var names = Set<String>()
        for list in lists {
            for skill in list where names.insert(skill.name.lowercased()).inserted { found.append(skill) }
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

    // MARK: The watch
    //
    // (Review) Only the skill folders themselves are watched: an FSEvents stream on each that exists (a new skill is a
    // folder with a SKILL.md inside it), and only events under one of them count. A skill folder that isn't there yet is
    // waited for with a vnode source on its nearest folder that is (one or two levels up, never recursive, never the
    // home folder or the system's), which says only that an entry of that folder came or went; when the missing one
    // appears, the watch is set up again. Reading SKILL.md files happens on the watch's own queue, coalesced and only
    // for the folders that changed; the list reaches `onChange` on the main thread.

    /// What is watched for `folders`: the ones that exist (streamed), and for each missing one its nearest existing
    /// folder, two levels up at most (`skills`, then `.claude`, then the project folder), unless that is the home
    /// folder, "/", a system folder or one macOS guards (~/Documents, ~/Desktop, ~/Downloads, ~/Library themselves).
    /// A skill folder with neither (`~/.agents` missing) is left out, and seen in the next chat.
    nonisolated struct Plan: Equatable, Sendable {
        var streamed: [String] = []
        var parents: [String] = []
    }

    nonisolated static func plan(for folders: [URL], home: URL) -> Plan {
        let homePath = home.standardizedFileURL.path
        let refused = Set([homePath, "/", "/private", "/var", "/private/var", "/tmp", "/private/tmp", "/Users", "/Volumes",
                           "/var/folders", "/private/var/folders"]
                          + ["Documents", "Desktop", "Downloads", "Library"].map { home.appendingPathComponent($0).standardizedFileURL.path })
        var plan = Plan()
        let files = FileManager.default
        for folder in folders {
            let path = folder.standardizedFileURL.path
            var isFolder: ObjCBool = false
            if files.fileExists(atPath: path, isDirectory: &isFolder) {
                if isFolder.boolValue, !refused.contains(path), !plan.streamed.contains(path) { plan.streamed.append(path) }
                continue
            }
            var dir = folder.standardizedFileURL.deletingLastPathComponent()
            var climbed = 1
            while !files.fileExists(atPath: dir.path), climbed < 2 {
                dir = dir.deletingLastPathComponent()
                climbed += 1
            }
            guard !refused.contains(dir.path), dir.pathComponents.count > 2, files.fileExists(atPath: dir.path),
                  !plan.parents.contains(dir.path) else { continue }
            plan.parents.append(dir.path)
        }
        return plan
    }

    /// `path` with its symbolic links resolved as FSEvents reports it (/tmp → /private/tmp), else as given.
    nonisolated static func realPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Whether `event` (a path FSEvents reported) is in `folder` (a real path).
    nonisolated static func event(_ event: String, isIn folder: String) -> Bool {
        let path = event.hasSuffix("/") && event.count > 1 ? String(event.dropLast()) : event
        return path == folder || path.hasPrefix(folder + "/")
    }

    /// The watch itself, on its own queue. FSEvents and the vnode sources hold it (retained in the stream's context), so
    /// it outlives this object until `stop` has ended them on that queue.
    private let core: Core
    /// (Main thread) Set up and watching (tests wait for it); stopped.
    private(set) var isWatching = false
    private var stopped = false
    /// Folder reads (tests).
    var scans: Int { core.scanCount }

    /// Starts watching `folders` (set up on the watch's queue); `onChange` gets, on the main thread, the skills that
    /// appeared since (none: an empty list). Nil when there's nothing it could watch.
    init?(folders: [URL], home: URL = FileManager.default.homeDirectoryForCurrentUser,
          onChange: @escaping ([(name: String, description: String)]) -> Void) {
        let plan = Self.plan(for: folders, home: home)
        guard !plan.streamed.isEmpty || !plan.parents.isEmpty else { return nil }
        core = Core(folders: folders, home: home)
        core.deliver = { [weak self] found in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, !self.stopped else { return }
                    onChange(found)
                }
            }
        }
        core.ready = { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, !self.stopped else { return }
                    self.isWatching = true
                }
            }
        }
        core.start()
    }

    /// Reads every folder again now (tests).
    func rescan() { core.rescan() }

    func stop() {
        guard !stopped else { return }
        stopped = true
        isWatching = false
        core.stop()
    }

    deinit { core.stop() }

    /// Everything here runs on `queue`.
    nonisolated final class Core: @unchecked Sendable {
        let folders: [URL]
        let home: URL
        let queue = DispatchQueue(label: "aere.agentPane.skillWatch", qos: .utility)
        var deliver: (@Sendable ([Found]) -> Void)?
        var ready: (@Sendable () -> Void)?
        private var stream: FSEventStreamRef?
        private var parentSources: [DispatchSourceFileSystemObject] = []
        private var plan = Plan()
        /// Each streamed folder's real path → its skills, as last read.
        private var byFolder: [String: [Found]] = [:]
        private var dirty = Set<String>()
        private var scanQueued = false
        /// Skills there when the watch started: never added.
        private var startedWith = Set<String>()
        private var ended = false
        private let countLock = NSLock()
        private var scans = 0
        var scanCount: Int { countLock.lock(); defer { countLock.unlock() }; return scans }

        init(folders: [URL], home: URL) {
            self.folders = folders
            self.home = home
        }

        func start() {
            queue.async { [self] in
                arm()
                // What was there once the watch ran: anything made after is seen by it.
                startedWith = Set(AgentPaneSkillWatch.merge(byFolder.values.map { $0 }).map { $0.name.lowercased() })
                ready?()
            }
        }

        /// Watches what the plan says now, and only then reads the streamed folders (a skill made meanwhile is either
        /// read here or seen by the watch). A folder that appeared while arming is armed again.
        private func arm() {
            for _ in 0..<4 {
                disarm()
                guard !ended else { return }
                plan = AgentPaneSkillWatch.plan(for: folders, home: home)
                let streamed = plan.streamed.map(AgentPaneSkillWatch.realPath)
                if !streamed.isEmpty {
                    let info = Unmanaged.passRetained(self).toOpaque()
                    var context = FSEventStreamContext(version: 0, info: info, retain: nil, release: nil, copyDescription: nil)
                    let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
                        guard let info else { return }
                        let list = Array((unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []).prefix(count))
                        let marks = (0..<count).map { flags[$0] }
                        Unmanaged<Core>.fromOpaque(info).takeUnretainedValue().changed(list, marks)
                    }
                    if let stream = FSEventStreamCreate(nil, callback, &context, streamed as CFArray,
                                                        FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3,
                                                        FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)) {
                        self.stream = stream
                        FSEventStreamSetDispatchQueue(stream, queue)
                        FSEventStreamStart(stream)
                    } else {
                        Unmanaged<Core>.fromOpaque(info).release()
                    }
                }
                for parent in plan.parents {
                    let fd = open(parent, O_EVTONLY)
                    guard fd >= 0 else { continue }
                    let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: queue)
                    source.setEventHandler { [weak self] in self?.parentChanged() }
                    source.setCancelHandler { close(fd) }
                    source.resume()
                    parentSources.append(source)
                }
                byFolder = [:]
                for path in streamed { byFolder[path] = AgentPaneSkillWatch.skills(inFolder: URL(fileURLWithPath: path, isDirectory: true)) }
                if AgentPaneSkillWatch.plan(for: folders, home: home) == plan { return }
            }
        }

        /// Ends every stream and source (the stream's hold on this object with it).
        private func disarm() {
            if let stream {
                self.stream = nil
                FSEventStreamStop(stream)
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
                Unmanaged.passUnretained(self).release()
            }
            parentSources.forEach { $0.cancel() }
            parentSources = []
        }

        /// FSEvents: only a change inside a skill folder counts; one FSEvents couldn't follow (dropped events, the folder
        /// itself moved or one above it) reads them all.
        private func changed(_ paths: [String], _ flags: [FSEventStreamEventFlags]) {
            let everything = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged
                                                     | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped)
            if flags.contains(where: { $0 & everything != 0 })
                || paths.contains(where: { path in byFolder.keys.contains { $0.hasPrefix(path.hasSuffix("/") ? path : path + "/") } }) {
                dirty.formUnion(byFolder.keys)
                if AgentPaneSkillWatch.plan(for: folders, home: home) != plan { arm() }
                return queueScan()
            }
            let hit = byFolder.keys.filter { folder in paths.contains { AgentPaneSkillWatch.event($0, isIn: folder) } }
            guard !hit.isEmpty else { return }
            dirty.formUnion(hit)
            queueScan()
        }

        /// An entry of a waited-for skill folder's parent came or went: set up again if what is there changed.
        private func parentChanged() {
            guard AgentPaneSkillWatch.plan(for: folders, home: home) != plan else { return }
            arm()
            dirty.formUnion(byFolder.keys)
            queueScan()
        }

        /// One read for a burst of changes.
        private func queueScan() {
            guard !scanQueued, !ended else { return }
            scanQueued = true
            queue.asyncAfter(deadline: .now() + 0.2) { [self] in scan() }
        }

        /// Reads the changed folders again and hands the new skills on.
        private func scan() {
            scanQueued = false
            guard !ended else { return }
            countLock.lock(); scans += 1; countLock.unlock()
            for path in dirty where byFolder[path] != nil {
                byFolder[path] = AgentPaneSkillWatch.skills(inFolder: URL(fileURLWithPath: path, isDirectory: true))
            }
            dirty = []
            let order = plan.streamed.map(AgentPaneSkillWatch.realPath)
            let found = AgentPaneSkillWatch.merge(order.map { byFolder[$0] ?? [] }).filter { !startedWith.contains($0.name.lowercased()) }
            deliver?(found)
        }

        func rescan() {
            queue.async { [self] in
                dirty = Set(byFolder.keys)
                scan()
            }
        }

        /// Ends the watch on its queue; after it no callback comes and nothing is handed on.
        func stop() {
            queue.async { [self] in
                ended = true
                disarm()
                deliver = nil
                ready = nil
            }
        }
    }
}

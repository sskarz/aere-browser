//
//  ProjectThreadEdits.swift
//  Aere Browser
//
//  (2026-12-18, thread safety PR 2) Which files each thread of a project changed, from its agent's own edit steps (ACP
//  `tool_call` kinds edit / delete / move with their `locations` and diffs; Codex's `fileChange`, read the same way by
//  the clients). Nothing is asked of the agent and nothing it does is stopped: Aere only watches what it reports.
//    • Overlap. Two threads that work right in the same folder and change the same file within two hours: both rows
//      say "Also changed by t1: App.tsx", and the coordinator is told once.
//    • Outside its copy. A thread with its own copy that changes a file in the project's real folder: its row says
//      "Changed the real folder, not its copy: App.tsx", and the coordinator is told once.
//  `list_threads` lists the last files a thread changed. Kept for this run of Aere.
//

import AereAgentKit
import Foundation

@MainActor
enum ProjectThreadEdits {
    /// Edit steps' files until the step finishes (thread key: call id: paths).
    private static var pending: [UUID: [String: [String]]] = [:]
    /// Files each thread changed (thread key: resolved absolute path: when), newest kept.
    private static var edited: [UUID: [String: Date]] = [:]
    /// The warnings on each thread's row, newest first, with when each was last seen (they fade after `overlapWindow`).
    private static var warnings: [UUID: [(text: String, at: Date)]] = [:]
    /// What the coordinator was already told ("key|kind|path").
    private static var told: Set<String> = []

    static let overlapWindow: TimeInterval = 2 * 60 * 60
    static let maxPaths = 200
    static let editKinds: Set<String> = ["edit", "delete", "move"]

    // MARK: Watching

    /// A tool step of `chat` arrived or changed (`AgentPaneChat`'s tool events).
    static func note(_ call: AgentChatToolCall, of chat: AgentPaneChat) {
        guard chat.projectSpaceID != nil, !chat.isCoordinator else { return }
        let key = chat.projectKey
        let paths = call.paths + call.diffs.map(\.path)
        if editKinds.contains(call.kind), !paths.isEmpty {
            var calls = pending[key] ?? [:]
            var known = calls[call.id] ?? []
            for path in paths where !known.contains(path) { known.append(path) }
            calls[call.id] = Array(known.prefix(40))
            // Steps that never finish (the agent stopped) aren't kept forever.
            if calls.count > 50, let stale = calls.keys.first(where: { $0 != call.id }) { calls[stale] = nil }
            pending[key] = calls
        }
        switch call.status {
        case .completed:
            guard let done = pending[key]?.removeValue(forKey: call.id) else { return }
            for path in done { record(path, by: chat) }
        case .failed:
            pending[key]?[call.id] = nil
        case .pending, .inProgress:
            break
        }
    }

    /// `path` (absolute, or relative to the thread's folder) as one resolved absolute path.
    static func resolve(_ path: String, in chat: AgentPaneChat) -> String? {
        let base = chat.sessionWorkingFolder ?? chat.workplace.workingFolder?.path
        let full: String
        if path.hasPrefix("/") { full = path } else if let base { full = (base as NSString).appendingPathComponent(path) } else { return nil }
        let url = URL(fileURLWithPath: full).standardizedFileURL
        // The file may be gone (a delete): its folder's links are followed instead.
        let folder = url.deletingLastPathComponent().resolvingSymlinksInPath()
        return folder.appendingPathComponent(url.lastPathComponent).path
    }

    static func record(_ raw: String, by chat: AgentPaneChat, at now: Date = Date()) {
        guard let space = chat.projectSpaceID, let path = resolve(raw, in: chat) else { return }
        let key = chat.projectKey
        var mine = edited[key] ?? [:]
        mine[path] = now
        if mine.count > maxPaths, let oldest = mine.min(by: { $0.value < $1.value })?.key { mine[oldest] = nil }
        edited[key] = mine
        checkOutsideCopy(path, by: chat, in: space, now: now)
        checkOverlap(path, by: chat, in: space, now: now)
    }

    // MARK: Warnings

    private static func real(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }

    private static func inside(_ path: String, _ folder: String) -> Bool { path == folder || path.hasPrefix(folder + "/") }

    /// The project's folder `path` is in, as it is on disk.
    private static func projectFolder(of path: String, in space: UUID) -> String? {
        (AereProjects.project(space)?.folders ?? []).map { real($0.url) }.first { inside(path, $0) }
    }

    /// A thread with its own copy changed the real folder.
    private static func checkOutsideCopy(_ path: String, by chat: AgentPaneChat, in space: UUID, now: Date) {
        let place = chat.workplace
        guard place.mode == .ownCopy || place.mode == .workbench, let mine = place.workingFolder.map(real),
              !inside(path, mine), let folder = projectFolder(of: path, in: space) else { return }
        // A workbench's linked folders are worked in right there, on purpose.
        if place.mode == .workbench, ProjectThreadSafety.directFolders(of: place).map(real).contains(where: { inside(path, $0) }) { return }
        let relative = String(path.dropFirst(folder.count + 1))
        let name = (path as NSString).lastPathComponent
        warn(chat.projectKey, "Changed the real folder, not its copy: \(name)", at: now)
        // (Review) Once per thread, not once per file.
        tellOnce("\(chat.projectKey)|outside", about: chat, what: "changed the project's real folder instead of its own copy",
                 text: "\(relative) in \(ProjectSpaces.shortPath(URL(fileURLWithPath: folder)))")
    }

    /// Two threads in one shared folder changed the same file.
    private static func checkOverlap(_ path: String, by chat: AgentPaneChat, in space: UUID, now: Date) {
        let shared = ProjectThreadSafety.directFolders(of: chat.workplace).map(real).filter { !AereProjects.isThreadScratch(URL(fileURLWithPath: $0)) }
        guard let folder = shared.first(where: { inside(path, $0) }) else { return }
        let name = (path as NSString).lastPathComponent
        let relative = path == folder ? name : String(path.dropFirst(folder.count + 1))
        for other in ProjectSpaces.threads(in: space) where other !== chat {
            guard let when = edited[other.projectKey]?[path], now.timeIntervalSince(when) <= overlapWindow,
                  let otherID = ProjectSpaces.threadID(of: other), let myID = ProjectSpaces.threadID(of: chat) else { continue }
            warn(chat.projectKey, "Also changed by \(otherID): \(name)", at: now)
            warn(other.projectKey, "Also changed by \(myID): \(name)", at: now)
            // (Review) Once per pair of threads: the rows name each later file.
            let pair = [chat.projectKey.uuidString, other.projectKey.uuidString].sorted().joined(separator: "+")
            tellOnce("\(pair)|overlap", about: chat, what: "changed a file \(otherID) also changed",
                     text: "\(relative) in \(ProjectSpaces.shortPath(URL(fileURLWithPath: folder))). Make sure neither undid the other's work.")
        }
    }

    private static func warn(_ key: UUID, _ text: String, at now: Date) {
        var list = warnings[key] ?? []
        list.removeAll { $0.text == text }
        list.insert((text, now), at: 0)
        warnings[key] = Array(list.prefix(3))
        ProjectSpaces.changed()
    }

    private static func tellOnce(_ id: String, about chat: AgentPaneChat, what: String, text: String) {
        guard told.insert(id).inserted else { return }
        ProjectInbox.tellCoordinator(about: chat, what: what, text: text)
    }

    // MARK: Reading

    /// The newest warning on a thread's row (nil: none).
    static func alert(of key: UUID, now: Date = Date()) -> String? { alerts(of: key, now: now).first }

    /// A thread's warnings, newest first; one not seen again for `overlapWindow` is gone.
    static func alerts(of key: UUID, now: Date = Date()) -> [String] {
        (warnings[key] ?? []).filter { now.timeIntervalSince($0.at) <= overlapWindow }.map(\.text)
    }

    /// (Review) Its work was brought in: its warnings go.
    static func clearAlerts(of key: UUID) {
        guard warnings.removeValue(forKey: key) != nil else { return }
        ProjectSpaces.changed()
    }

    /// The files a thread changed, newest first, as names under its folder ("src/App.tsx").
    static func changedFiles(of chat: AgentPaneChat, limit: Int = 5) -> [String] {
        let base = (chat.sessionWorkingFolder ?? chat.workplace.workingFolder?.path).map { real(URL(fileURLWithPath: $0)) }
        return (edited[chat.projectKey] ?? [:]).sorted { $0.value > $1.value }.prefix(limit).map { entry in
            let path = entry.key
            if let base, inside(path, base), path != base { return String(path.dropFirst(base.count + 1)) }
            return ProjectSpaces.shortPath(URL(fileURLWithPath: path))
        }
    }

    /// (Tests) Forgets everything.
    static func resetForTests() {
        pending = [:]
        edited = [:]
        warnings = [:]
        told = []
    }
}

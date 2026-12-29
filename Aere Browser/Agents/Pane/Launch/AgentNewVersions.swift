//
//  AgentNewVersions.swift
//  Aere Browser
//
//  (2026-12-27) An agent was updated while chats with it are open. Its programs say "please restart": nobody can do that in Aere, and
//  nobody has to. Each chat takes the new version by itself, with its conversation, its settings and what is typed in its box: at
//  once when nothing goes on in it, else when that is over (`AgentPaneChat.takeNewVersion`).
//
//  It doesn't matter who updated it: "Update" here or on an iPhone, the agent itself, or the person in Terminal. A chat knows which
//  files its agent was started from (`AgentProgramStamp`) and compares them with what would be started now: right after an update from Aere,
//  and whenever it becomes idle.
//
//  A version that doesn't start is left alone: it is started once by itself first, and the chats keep the one that works.
//

import AereAgentKit
import Darwin
import Foundation

/// The files an agent runs from, as they are at one moment. An update changes them, however it was installed (another folder behind a
/// link, or another file in the same place; npm gives every version's files one and the same date).
nonisolated struct AgentProgramStamp: Equatable, Sendable {
    private let files: [String]

    /// Nil when one of them isn't there (it is being replaced just now).
    init?(_ programs: [String]) {
        var files: [String] = []
        for program in programs {
            let real = URL(fileURLWithPath: program).resolvingSymlinksInPath().path
            guard let about = try? FileManager.default.attributesOfItem(atPath: real) else { return nil }
            let number = (about[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0, size = (about[.size] as? NSNumber)?.uint64Value ?? 0
            let date = (about[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            files.append("\(real)|\(number)|\(size)|\(date)")
        }
        self.files = files
    }
}

@MainActor
enum AgentNewVersions {
    /// The version tried last, and why it didn't start (nil: it did). `failedAt`: a busy Mac can be the reason, so it is tried again
    /// after ten minutes, and at every Update.
    private static var tried: [AgentPaneAgentKind: (stamp: AgentProgramStamp, problem: Task<String?, Never>, failedAt: Date?)] = [:]

    /// Why the version of `kind` that is on this Mac now can't be used. Nil: it starts, or it isn't known what would be started.
    static func problem(_ kind: AgentPaneAgentKind) async -> String? {
        // (The person's own Claude Code opens a chat nobody sees before any other runs it: until then it isn't what would be started.)
        if kind == .claude {
            await AgentPaneLauncher.shared.ownClaudeCode()
            if AgentPaneLauncher.shared.ownClaudeCodeIsBroken { return "it couldn't open a chat" }
        }
        guard let launcher = AgentPaneServices.launcher, let stamp = launcher.programStamp(for: kind) else { return nil }
        if let last = tried[kind], last.stamp == stamp, last.failedAt.map({ Date().timeIntervalSince($0) < 600 }) ?? true {
            return await last.problem.value
        }
        let task = Task { await tryToStart(kind, with: launcher) }
        tried[kind] = (stamp, task, nil)
        let problem = await task.value
        if problem != nil, tried[kind]?.stamp == stamp { tried[kind]?.failedAt = Date() }
        return problem
    }

    private static func tryToStart(_ kind: AgentPaneAgentKind, with launcher: any AgentPaneLaunching) async -> String? {
        do {
            let client = try launcher.makeClient(for: kind, model: nil, projectFolder: nil, profileID: nil)
            defer { Task { await client.close() } }
            _ = try await client.startForSessions()
        } catch AgentChatError.notSignedIn {
            return nil
        } catch {
            return AgentPaneChat.reopenReason(error, agent: AereAgent(kind: kind).displayName)
        }
        return nil
    }

    /// `kind` was just updated: its open chats go on with the new version. Throws when that one doesn't start, and they stay as they are.
    static func arrived(_ kind: AgentPaneAgentKind, name: String) async throws {
        guard ProjectSpaces.allChats.contains(where: { chat in
            chat.choice.kind == kind && (chat.runsOlderVersion || chat.isNewBox)
        }) else { return }
        if tried[kind]?.failedAt != nil { tried[kind] = nil }
        if let problem = await problem(kind) { throw AgentUpdater.Failure.doesNotStart(name: name, why: problem) }
        for pane in AgentPaneController.all { pane.startNewChatAgain(with: kind) }
        for chat in ProjectSpaces.allChats where chat.choice.kind == kind { chat.takeNewVersionSoon(after: .zero) }
    }

    /// Starting it makes macOS ask the person to confirm a saved key: only for a message of theirs, never by itself.
    static func asksThePerson(_ kind: AgentPaneAgentKind, profileID: UUID?) async -> Bool {
        guard kind == .opencode, let profileID else { return false }
        return await AgentPaneLauncher.readsSavedKeys(profileID: profileID)
    }

    static func resetForTests() { tried = [:] }
}

/// What an agent left running, for those that don't say (Antigravity, OpenCode, Copilot): a dev server ends with the agent's program.
nonisolated enum AgentLeftCommands {
    /// Whether a program under `pid` was started after `date` (the chat's first message: most of the agent's own helpers are up by then).
    static func areRunning(under pid: Int32, since date: Date) -> Bool {
        var left = [pid], seen: Set<Int32> = [pid]
        while let parent = left.popLast(), seen.count < 500 {
            for child in children(of: parent) where seen.insert(child).inserted {
                if let started = startDate(child), started > date, !isHelper(name(child), of: name(parent)) { return true }
                left.append(child)
            }
        }
        return false
    }

    /// OpenCode starts `opencode-pty` with its first command and keeps it, and runs each command under it. Codex has such helpers too.
    static func isHelper(_ program: String?, of parent: String?) -> Bool {
        guard let program, let parent, !parent.isEmpty else { return false }
        return program.hasPrefix(parent + "-")
    }

    /// (Its process name is cut off after 16 characters.)
    private static func name(_ pid: Int32) -> String? { AgentBridgeCaller.executableName(pid) }

    private static func children(of pid: Int32) -> [Int32] {
        var list = [Int32](repeating: 0, count: 256)
        let count = proc_listchildpids(pid, &list, Int32(list.count * MemoryLayout<Int32>.stride))
        return count > 0 ? list.prefix(Int(count)).filter { $0 > 0 } : []
    }

    private static func startDate(_ pid: Int32) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000)
    }
}

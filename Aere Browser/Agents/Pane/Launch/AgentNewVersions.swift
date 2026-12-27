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
    /// The version tried last, and why it didn't start (nil: it did).
    private static var tried: [AgentPaneAgentKind: (stamp: AgentProgramStamp, problem: Task<String?, Never>)] = [:]

    /// Why the version of `kind` that is on this Mac now can't be used. Nil: it starts, or it isn't known what would be started.
    static func problem(_ kind: AgentPaneAgentKind) async -> String? {
        // (The person's own Claude Code opens a chat nobody sees before any other runs it: until then it isn't what would be started.)
        if kind == .claude { await AgentPaneLauncher.shared.ownClaudeCode() }
        guard let launcher = AgentPaneServices.launcher, let stamp = launcher.programStamp(for: kind) else { return nil }
        if let last = tried[kind], last.stamp == stamp { return await last.problem.value }
        let task = Task { await tryToStart(kind, with: launcher) }
        tried[kind] = (stamp, task)
        return await task.value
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
            chat.choice.kind == kind && (chat.runsOlderVersion || chat.isNewBox && !chat.runsNewestVersion)
        }) else { return }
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

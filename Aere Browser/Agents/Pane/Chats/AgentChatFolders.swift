//
//  AgentChatFolders.swift
//  Aere Browser
//
//  (2026-12-25, docs/features/agent-chats-and-folders.md) The folders of chats without a folder: each gets an empty one of its own,
//  `~/.aere/chats/aere-agent-chat-<uuid>` (`~/.aere-dev/…` for Dev builds), so its agent never works among the person's files.
//  What the agent makes there stays as long as the chat does: closed and opened again, its files are still there. The folder
//  goes when the chat is deleted, or when it closes with nothing in it. (It was a temporary folder, gone with every close.)
//

import AereAgentKit
import Foundation

@MainActor
enum AgentChatFolders {
    /// (Tests) They go here instead; without it, tests that start agents of their own have the folders those say.
    static var rootOverride: URL? { didSet { AgentChatResumeFolder.testRoot = rootOverride } }

    static var root: URL {
        if let rootOverride { return rootOverride }
        let name = AereBuildIdentity.current.isDev ? ".aere-dev" : ".aere"
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent(name, isDirectory: true).appendingPathComponent("chats", isDirectory: true)
    }

    /// The folder of a chat without one: the one it had (`cwd`, a chat opened again), made again when it is gone, else a new one.
    /// nil: it couldn't be made (the agent then has a temporary one).
    static func folder(for cwd: String?) -> URL? {
        guard AgentPaneServices.testLaunchOverride == nil || rootOverride != nil else { return nil }
        let earlier = cwd.map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL }.flatMap { isOurs($0) ? $0 : nil }
        let folder = earlier ?? root.appendingPathComponent(AgentChatResumeFolder.aereChatPrefix + UUID().uuidString.lowercased(), isDirectory: true)
        sweep(except: folder)
        let isThere = AgentWorkplaceMemory.isFolder(folder.path)
        do {
            if !isThere { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
            return folder
        } catch {
            return nil
        }
    }

    /// Only those are ever removed.
    static func isOurs(_ folder: URL) -> Bool {
        AgentChatResumeFolder.isAereChatFolder(folder)
            && folder.deletingLastPathComponent().resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().path
    }

    /// The folder of a chat without one (`cwd`), when its agent has made something there.
    static func withFiles(_ cwd: String?) -> URL? {
        guard let folder = cwd.map({ URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL }), isOurs(folder),
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        else { return nil }
        return files.isEmpty ? nil : folder
    }

    /// The chat that worked in `folder` closed: an empty one goes (the chat gets it again when it is opened again).
    static func closed(_ folder: URL) {
        guard isOurs(folder), !isInUse(folder.path) else { return }
        rmdir(folder.path)  // (Only ever removes an empty one.)
    }

    /// The chats that worked in these were deleted, and their agents have ended.
    static func deleted(_ paths: Set<String>) {
        for path in paths {
            let folder = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            // (A chat that goes on from another can share its folder.)
            guard isOurs(folder), !isInUse(folder.path), !isSaved(folder.path) else { continue }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private static func same(_ cwd: String?, _ path: String) -> Bool {
        cwd.map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL.path == path } ?? false
    }

    private static func isInUse(_ path: String) -> Bool {
        (AgentPaneController.all.flatMap(\.chats) + AgentChatRemoval.chatsAside).contains { same($0.sessionWorkingFolder ?? $0.resume?.cwd, path) }
    }

    private static func isSaved(_ path: String) -> Bool {
        AgentPaneRecentChats.load().contains { same($0.cwd, path) } || AgentChatRemoval.pending.values.contains { same($0.saved?.cwd, path) }
    }

    private static var hasSwept = false

    /// Once a run: empty ones left behind when Aere ended before its chats had closed. Never `folder` or a listed chat's: that
    /// chat may be opening right now.
    private static func sweep(except folder: URL) {
        guard !hasSwept else { return }
        hasSwept = true
        let root = root
        let kept = Set(([folder.path] + AgentPaneRecentChats.load().compactMap(\.cwd)).map { ($0 as NSString).lastPathComponent })
        Task.detached(priority: .utility) {
            let old = Date().addingTimeInterval(-24 * 3600)
            let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for folder in folders where folder.lastPathComponent.hasPrefix(AgentChatResumeFolder.aereChatPrefix) && !kept.contains(folder.lastPathComponent) {
                let changed = try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                if let changed, changed < old { rmdir(folder.path) }
            }
        }
    }
}

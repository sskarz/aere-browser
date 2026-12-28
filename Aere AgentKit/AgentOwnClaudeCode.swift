//
//  AgentOwnClaudeCode.swift
//
//  (2026-12-26, owner's pick) The person's own Claude Code runs Aere's chats when it is newer than the one in Aere's copy, so new models
//  come as soon as they, or its own updater, update it. Aere never updates it unasked. The adapter is told of it in the variable it has
//  for that (`CLAUDE_CODE_EXECUTABLE`). Shared by the Mac app and `aere` for Linux.
//
//  A version is used once it has opened a chat, which nobody sees, and said which models it has. Until then, and when it can't, Aere's
//  copy runs. One that changed is tried again before the next chat.
//

import Foundation

@MainActor
public final class AgentOwnClaudeCode {
    nonisolated public static let variable = "CLAUDE_CODE_EXECUTABLE"

    /// One that has opened a chat. Kept in Aere's agents folder, so that it needn't at every start of Aere.
    private struct Tried: Codable {
        var file: String
        var version: String
    }

    private let copies: () -> AgentAdapterCopies
    /// Older than the copy, or it couldn't open a chat: not looked at again for an hour.
    private var passedOver: (file: String, at: Date, isBroken: Bool)?
    private var trying: Task<[AgentChatConfigOption]?, Never>?

    public init(copies: @escaping () -> AgentAdapterCopies) { self.copies = copies }

    private var note: URL { copies().root.appendingPathComponent("own-claude-code.json") }
    private var tried: Tried? { (try? Data(contentsOf: note)).flatMap { try? JSONDecoder().decode(Tried.self, from: $0) } }

    /// The file behind `program` as it is now, with the copy that is to run it: an update of either changes this. `isWhole`: it is Claude Code
    /// itself (over 100 MB), not a small program that starts the version somebody picked (Volta's, a script) and stays the same.
    private func file(_ program: String) -> (id: String, isWhole: Bool)? {
        let real = URL(fileURLWithPath: program).resolvingSymlinksInPath().path
        guard let copy = copies().current?.version, let about = try? FileManager.default.attributesOfItem(atPath: real),
              let date = about[.modificationDate] as? Date else { return nil }
        let size = (about[.size] as? NSNumber)?.intValue ?? 0
        return ("\(program)|\(real)|\(size)|\(date.timeIntervalSince1970)|\(copy)", size > 50_000_000)
    }

    /// A chat with it didn't start, or the person updated it: it opens a first chat again.
    public func forget() {
        try? FileManager.default.removeItem(at: note)
        passedOver = nil
    }

    /// "2.1.358 (Claude Code)" is 2.1.358.
    nonisolated static func number(_ line: String) -> String? {
        let first = line.trimmingCharacters(in: .whitespacesAndNewlines).prefix { $0.isNumber || $0 == "." }
        return first.contains(".") ? String(first) : nil
    }

    private func isNewer(_ version: String) -> Bool {
        copies().claudeVersion.map { AgentAdapterCopies.isOlder($0, than: version) } ?? false
    }

    /// `program` when chats run it, nil when they run the copy's.
    public func used(_ program: String?) -> String? {
        guard let program, let tried, tried.file == file(program)?.id, isNewer(tried.version) else { return nil }
        return program
    }

    /// Whether `program`, as it is now, was tried already (`look`), however that went.
    public func isKnown(_ program: String) -> Bool {
        guard let file = file(program)?.id else { return true }
        return tried?.file == file || passedOver?.file == file
    }

    /// `program`, as it is now, is newer than the copy but couldn't open a chat.
    public func isBroken(_ program: String) -> Bool { passedOver.map { $0.isBroken && $0.file == file(program)?.id } ?? false }

    /// Tries `program` (the person's `claude`) when it isn't known yet. What it lists when chats use it from now on, else nil.
    /// `version`: what its `--version` prints. `launch`: the adapter, set to run it, in the folder it is given.
    public func look(at program: String?, version: @escaping @MainActor (String) async -> String?,
                     launch: @escaping @MainActor (String, URL) -> AgentChatLaunch?) async -> [AgentChatConfigOption]? {
        if let trying {
            _ = await trying.value
            return nil
        }
        guard let program, let (file, isWhole) = file(program), !isWhole || tried?.file != file,
              passedOver.map({ $0.file != file || Date().timeIntervalSince($0.at) > 3600 }) ?? true else { return nil }
        var isBroken = false
        let task = Task { () -> [AgentChatConfigOption]? in
            guard let number = await version(program).flatMap(Self.number) else { return nil }
            if let tried, tried.file == file, tried.version == number { return [] }
            // Always the same folder: Claude Code keeps a note of every folder it was in.
            let folder = copies().root.appendingPathComponent("Claude Code/\(AgentAdapterCopies.firstLook)", isDirectory: true)
            guard isNewer(number) else { return nil }
            isBroken = true
            guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
                  let launch = launch(program, folder), let options = await Self.opensAChat(launch), self.file(program)?.id == file,
                  let kept = try? JSONEncoder().encode(Tried(file: file, version: number)),
                  (try? kept.write(to: note, options: .atomic)) != nil else { return nil }
            return options
        }
        trying = task
        let options = await task.value
        trying = nil
        if options == nil {
            forget()
            passedOver = (file, Date(), isBroken)
        }
        return options?.isEmpty == true ? nil : options
    }

    /// Opens a chat, sends nothing, and closes it. Its settings with the models, or nil when it can't within 20 seconds.
    private static func opensAChat(_ launch: AgentChatLaunch) async -> [AgentChatConfigOption]? {
        let client = ACPClient(launch: launch, projectFolder: nil)
        let clock = Task {
            guard (try? await Task.sleep(for: .seconds(20))) != nil else { return }
            await client.close()   // This ends whatever is waited for below.
        }
        defer { clock.cancel() }
        var options: [AgentChatConfigOption]?
        if (try? await client.start()) != nil,
           (try? await client.newSession(AgentChatSessionOptions(mcpServer: AgentChatMCPServer(command: "", environment: [:])))) != nil {
            for await event in client.events {
                guard case .configOptions(let list) = event, list.contains(where: \.isModel) else { continue }
                options = list
                break
            }
        }
        await client.close()
        return options
    }
}

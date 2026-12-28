//
//  ProjectMarketplace.swift
//  Aere Browser
//
//  (Project marketplace, 2026-12-22) Asks each agent for its marketplace, and keeps the list while Aere runs. Only when the
//  person opens the marketplace, never by itself.
//
//    Claude Code   its marketplace file on GitHub (so it is there for someone without Claude Code too), then
//                  `claude plugin list --available --json` for how often each was installed and the wider directory
//    Codex         OpenAI's public repository of plugins on GitHub, with or without Codex; and `plugin/list` of `codex app-server`
//                  for the marketplaces the person added to Codex. (Codex's own list isn't used: it asks OpenAI's server, slowly,
//                  and names no files another agent could have.)
//    Antigravity   its two marketplace files on Google's server (it has no command for them), with or without Antigravity
//    others        a repository on GitHub with a marketplace file, added by the person ("Another marketplace…"); kept by name in
//                  `<storage folder>/Project Kits/marketplaces.json`, for every project
//
//  The lists arrive one by one, so the first can be used while a slower one is on its way. One that can't be read is said by
//  name, and the others stay. Each is kept for an hour; one that couldn't be read is asked again by itself, two minutes later at
//  the earliest.
//

import AereAgentKit
import Foundation

/// What the tasks asking for OpenAI's plugin manifests have found so far. They leave their answer here and return nothing,
/// rather than carrying a path and its manifest out of the task group: Swift 6.4.4 in Release dropped that `String` store into
/// the child's indirect result buffer, and `TaskGroup::offer` dereferenced the uninitialised value (a crash at 0x20).
/// A class with a lock, because the tasks finish side by side.
private nonisolated final class CodexManifestReads: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [String: Data] = [:]
    private var stopped = false

    var manifests: [String: Data] { lock.withLock { kept } }
    var isStopped: Bool { lock.withLock { stopped } }
    func keep(_ path: String, _ data: Data) { lock.withLock { kept[path] = data } }
    func stop() { lock.withLock { stopped = true } }
}

@MainActor
final class ProjectMarketplace {
    static let shared = ProjectMarketplace()

    private(set) var listings: [ProjectPluginListing] = []
    private(set) var isLoading = false
    /// Marketplaces that couldn't be read, with nothing older to show.
    var failed: [ProjectMarket] {
        Set(failures.filter { lists[$0.key] == nil }.values.map(\.market)).sorted { ($0.order, $0.name) < ($1.order, $1.name) }
    }
    /// The marketplaces that are open, one in a window.
    private var watchers: [(owner: () -> AnyObject?, changed: () -> Void)] = []

    /// `changed` is called for every change while `owner` is there.
    func watch(_ owner: AnyObject, _ changed: @escaping () -> Void) {
        watchers.removeAll { $0.owner() == nil || $0.owner() === owner }
        watchers.append(({ [weak owner] in owner }, changed))
    }

    private func tell() {
        watchers.removeAll { $0.owner() == nil }
        watchers.forEach { $0.changed() }
    }

    /// (Tests) The lists to use instead of asking anyone.
    static var testLists: [[ProjectPluginListing]]?
    /// Read again after this long.
    static let keptFor: TimeInterval = 3600
    /// One that couldn't be read, or not all of it.
    static let askedAgainAfter: TimeInterval = 120

    /// One list to ask for. Nil: its agent isn't on this Mac.
    struct Ask {
        var key: String
        var market: ProjectMarket
        var read: @MainActor (_ older: [ProjectPluginListing]) async throws -> Reading?
    }

    /// What was read. `isWhole`: false, some of it is missing, and is asked for again soon.
    nonisolated struct Reading: Sendable {
        var list: [ProjectPluginListing]
        var isWhole = true
    }

    /// (Tests) Others to ask, and another clock.
    var testAsks: [Ask]?
    var now: () -> Date = Date.init

    private var lists: [String: [ProjectPluginListing]] = [:]
    private var readAt: [String: Date] = [:]
    private var failures: [String: (market: ProjectMarket, at: Date)] = [:]
    /// Counts the times the lists were joined: only the newest is shown.
    private var joins = 0
    private(set) var task: Task<Void, Never>?

    func listing(_ id: String) -> ProjectPluginListing? { listings.first { $0.id == id } }

    /// The version of `plugin` its own marketplace has now, when that is another one than the project's.
    func update(for plugin: ProjectPlugin) -> ProjectPluginListing.Offer? {
        listing(of: plugin)?.offers.first { plugin.isOlder(than: $0) }
    }

    /// The card of a plugin a project has: by where its files are from, for another may have its name by now.
    func listing(of plugin: ProjectPlugin) -> ProjectPluginListing? {
        func isIts(_ listing: ProjectPluginListing) -> Bool { listing.offers.contains { $0.source.isSamePlace(as: plugin.source) } }
        return listing(plugin.listing).flatMap { isIts($0) ? $0 : nil } ?? listings.first(where: isIts)
    }

    /// Every marketplace something came from, in their order.
    var markets: [ProjectMarket] {
        Set(listings.flatMap(\.markets)).sorted { ($0.order, $0.name) < ($1.order, $1.name) }
    }

    private static var asks: [Ask] {
        [.init(key: "claude", market: .claude) { _ in .init(list: try await file(of: ProjectPluginCatalog.claudeRepo, market: .claude)) },
         .init(key: "claude-list", market: .directory) { _ in try await claudeList().map { .init(list: $0) } },
         .init(key: "codex", market: .codex) { older in try await codexPublicList(older: older) },
         .init(key: "codex-own", market: .own("codex", "your own Codex marketplaces")) { _ in try await codexList().map { .init(list: $0) } }]
            + ProjectPluginCatalog.antigravityFiles.map { file in .init(key: file, market: .antigravity) { _ in .init(list: try await antigravityList(file)) } }
            + added.map { repo in .init(key: "github:" + repo, market: .repo(repo)) { _ in .init(list: try await file(of: repo, market: .repo(repo))) } }
    }

    private func isDue(_ ask: Ask) -> Bool {
        if let failure = failures[ask.key] { return now().timeIntervalSince(failure.at) >= Self.askedAgainAfter }
        return readAt[ask.key].map { now().timeIntervalSince($0) > Self.keptFor } ?? true
    }

    /// Asks for the lists that are due.
    func load() {
        if let lists = Self.testLists {
            listings = ProjectPluginCatalog.merged(lists)
            tell()
            return
        }
        let due = (testAsks ?? Self.asks).filter(isDue)
        guard !isLoading, !due.isEmpty else { return }
        isLoading = true
        due.forEach { failures[$0.key] = nil }
        tell()
        task = Task { @MainActor [weak self] in
            await withTaskGroup(of: Void.self) { group in
                for ask in due { group.addTask { await self?.read(ask) } }
            }
            guard let self, !Task.isCancelled else { return }
            self.isLoading = false
            self.tell()
        }
    }

    private func read(_ ask: Ask) async {
        do {
            let reading = try await ask.read(lists[ask.key] ?? [])
            guard !Task.isCancelled else { return }
            readAt[ask.key] = now()
            guard let reading else { return }
            lists[ask.key] = reading.list
            if !reading.isWhole { failures[ask.key] = (ask.market, now()) }
            // (The next card has files at least as new as what the list says.)
            ProjectPluginArchives.shared.forget()
        } catch {
            guard !Task.isCancelled else { return }
            // (An older list is better than none.)
            failures[ask.key] = (ask.market, now())
        }
        await show()
    }

    private func show() async {
        joins += 1
        let join = joins, all = lists.sorted { $0.key < $1.key }.map(\.value)
        let merged = await AgentToolsFiles.offMain { ProjectPluginCatalog.merged(all) }
        // (Another list may have come in meanwhile, and shows both.)
        guard join == joins else { return }
        listings = merged
        tell()
    }

    // MARK: Asking

    /// A marketplace file, wherever the repository has it.
    nonisolated static func file(of repo: String, market: ProjectMarket) async throws -> [ProjectPluginListing] {
        var last: Error = ProjectPluginArchive.broken
        for path in [".claude-plugin/marketplace.json", ".agents/plugins/marketplace.json"] {
            guard let url = URL(string: "https://raw.githubusercontent.com/\(repo)/HEAD/\(path)") else { continue }
            do {
                let list = ProjectPluginCatalog.file(try await ProjectPluginDownload.get(url, limit: 20 * 1_048_576, tries: 6), market: market, repo: repo)
                if !list.isEmpty { return list }
            } catch {
                last = error
            }
        }
        throw last
    }

    nonisolated static func antigravityList(_ file: String) async throws -> [ProjectPluginListing] {
        guard let url = URL(string: file) else { throw ProjectPluginArchive.broken }
        let list = ProjectPluginCatalog.antigravityFile(try await ProjectPluginDownload.get(url, limit: 20 * 1_048_576, tries: 6))
        guard !list.isEmpty else { throw ProjectPluginArchive.broken }
        return list
    }

    /// Nil without Claude Code on this Mac.
    private static func claudeList() async throws -> [ProjectPluginListing]? {
        guard let program = await AgentToolsServices.program(for: .claude) else { return nil }
        let answer = await AgentToolsCLI.run(program, ["plugin", "list", "--available", "--json"], nil, AgentToolsCLI.listTimeout)
        guard answer.succeeded else { throw AgentToolsFailure(answer.reason) }
        return await AgentToolsFiles.offMain { ProjectPluginCatalog.claudeList(Data(answer.output.utf8)) }
    }

    /// Nil without Codex on this Mac.
    private static func codexList() async throws -> [ProjectPluginListing]? {
        guard let program = await AgentToolsServices.program(for: .codex) else { return nil }
        return try await codexList(program)
    }

    nonisolated static func codexList(_ program: AgentToolsProgram) async throws -> [ProjectPluginListing] {
        let channel = AgentRPCChannel(sendsVersionMember: true)
        try channel.start(AgentChatLaunch(protocolKind: .codexAppServer, executable: program.executable, arguments: program.prefix + ["app-server"],
                                          environment: program.environment, workingDirectory: program.workFolder))
        let reader = Task.detached {
            for await message in channel.messages {
                switch message {
                case .response(let id, let result, let error): channel.complete(id: id, result: result, error: error)
                case .request(let id, _, _): channel.replyError(to: id, code: -32601, message: "Not available while Aere reads the marketplace.")
                case .exited: channel.failAll(AgentChatError.closed)
                case .notification, .invalid, .oversize: break
                }
            }
            channel.failAll(AgentChatError.closed)
        }
        defer {
            reader.cancel()
            Task.detached { await channel.close() }
        }
        _ = try await channel.request("initialize", ["clientInfo": ["name": "aere", "title": "Aere Browser", "version": "1"],
                                                     "capabilities": ["experimentalApi": true]], timeout: 30)
        channel.notify("initialized", nil)
        // (Only the ones on this Mac: for its own marketplace Codex asks OpenAI's server, which can take minutes.)
        let answer = try await channel.request("plugin/list", ["marketplaceKinds": ["local"]], timeout: 30)
        return ProjectPluginCatalog.codexList(answer?.object ?? [:])
    }

    /// OpenAI's public marketplace: its file, and each plugin's manifest, which has the words and the picture for people. One whose
    /// manifest can't be read is as it was in `older`, or has only its name; then the reading isn't whole. After an answer that
    /// says it was asked too often, no more are asked for. `get`: what is at a path of the repository.
    nonisolated static func codexPublicList(older: [ProjectPluginListing] = [], limit: TimeInterval = 40,
                                            get: @escaping @Sendable (String) async throws -> Data = ProjectMarketplace.codexFile) async throws -> Reading {
        let file = try await get(ProjectPluginCatalog.codexFile), end = Date().addingTimeInterval(limit)
        let paths = ProjectPluginCatalog.codexManifests(file)
        guard !paths.isEmpty else { throw ProjectPluginArchive.broken }
        let reads = CodexManifestReads()
        await withTaskGroup(of: Void.self) { group in
            var rest = paths[...]
            func next() {
                guard !Task.isCancelled, !reads.isStopped, Date() < end, let path = rest.popFirst() else { return }
                group.addTask {
                    do {
                        let data = try await get(path)
                        reads.keep(path, data)
                    } catch ProjectPluginDownload.Failure.notThere {
                        // (It has none: that is all there is to know.)
                        reads.keep(path, Data("{}".utf8))
                    } catch ProjectPluginDownload.Failure.tooOften {
                        // (Asked too often: no more are asked for; those already on their way still count.)
                        reads.stop()
                    } catch {
                        // (Not read: as it was in `older`, or has only its name.)
                    }
                }
            }
            // (Eight at a time.)
            for _ in 0..<8 { next() }
            for await _ in group { next() }
        }
        try Task.checkCancellation()
        let manifests = reads.manifests
        guard !manifests.isEmpty else { throw ProjectPluginArchive.broken }
        return .init(list: ProjectPluginCatalog.codexPublic(file, manifests: manifests, older: older), isWhole: manifests.count == Set(paths).count)
    }

    nonisolated static func codexFile(_ path: String) async throws -> Data {
        guard let url = URL(string: ProjectPluginCatalog.codexHome + path) else { throw ProjectPluginArchive.broken }
        return try await ProjectPluginDownload.get(url, limit: 2 * 1_048_576, staysOnHost: true, tries: 6, stopsWhenTooOften: path != ProjectPluginCatalog.codexFile)
    }

    // MARK: Marketplaces the person added

    private static var file: URL { ProjectKit.folder(for: UUID()).deletingLastPathComponent().appendingPathComponent("marketplaces.json") }
    private struct File: Codable { var github: [String] }
    static let maxAdded = 20

    static var added: [String] { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(File.self, from: $0) }?.github ?? [] }

    private static func write(_ repos: [String]) -> Bool {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(File(github: repos)).write(to: file, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// Adds the marketplace at `typed` ("owner/name", or its page on GitHub). Why it couldn't, in a sentence, or nil.
    func add(_ typed: String) async -> String? {
        if typed.contains("#") { return "Leave out what follows the #: Aere reads a repository as it is now." }
        guard let repo = ProjectPluginSource.repo(typed) else {
            return "Type a repository on GitHub, like owner/name."
        }
        if repo.lowercased() == ProjectPluginCatalog.claudeRepo { return "Claude Code’s own marketplace is here already." }
        if Self.added.contains(where: { $0.lowercased() == repo.lowercased() }) { return "\(repo) is here already." }
        guard Self.added.count < Self.maxAdded else { return "Aere can keep \(Self.maxAdded) marketplaces. Remove one first." }
        do {
            let list = try await Self.file(of: repo, market: .repo(repo))
            guard Self.write(Self.added + [repo]) else { return ProjectKit.saveFailure }
            lists["github:" + repo] = list
            readAt["github:" + repo] = now()
            failures["github:" + repo] = nil
            await show()
            return nil
        } catch {
            return "\(repo) has no marketplace Aere can read."
        }
    }

    /// Its plugins stay in the projects that have them. What Undo does, and whether it could; nil: it couldn't be removed.
    func remove(_ repo: String) -> (() -> Bool)? {
        let added = Self.added
        guard let index = added.firstIndex(of: repo), Self.write(added.filter { $0 != repo }) else { return nil }
        let list = lists.removeValue(forKey: "github:" + repo)
        failures["github:" + repo] = nil
        Task { await show() }
        return {
            var now = Self.added
            guard !now.contains(where: { $0.lowercased() == repo.lowercased() }) else { return false }
            now.insert(repo, at: min(index, now.count))
            guard Self.write(now) else { return false }
            if let list { self.lists["github:" + repo] = list } else { self.readAt["github:" + repo] = nil }
            Task { await self.show() }
            return true
        }
    }

    func resetForTests() {
        task?.cancel()
        Self.testLists = nil
        listings = []
        lists = [:]
        failures = [:]
        isLoading = false
        readAt = [:]
        watchers = []
    }
}

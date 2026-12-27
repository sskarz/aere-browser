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
//  name, and the others stay.
//

import AereAgentKit
import Foundation

@MainActor
final class ProjectMarketplace {
    static let shared = ProjectMarketplace()

    private(set) var listings: [ProjectPluginListing] = []
    private(set) var isLoading = false
    /// Marketplaces that couldn't be read this time.
    private(set) var failed: [ProjectMarket] = []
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

    private var lists: [String: [ProjectPluginListing]] = [:]
    private var readAt: Date?
    private var task: Task<Void, Never>?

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

    func load(again: Bool = false) {
        if let lists = Self.testLists {
            listings = ProjectPluginCatalog.merged(lists)
            tell()
            return
        }
        guard !isLoading, again || readAt.map({ Date().timeIntervalSince($0) > Self.keptFor }) ?? true else { return }
        isLoading = true
        failed = []
        tell()
        task = Task { @MainActor [weak self] in
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await self?.read("claude", .claude) { try await Self.file(of: ProjectPluginCatalog.claudeRepo, market: .claude) } }
                group.addTask { await self?.read("claude-list", .directory) { try await Self.claudeList() } }
                group.addTask { await self?.read("codex", .codex) { try await Self.codexPublicList(older: self?.lists["codex"] ?? []) } }
                group.addTask { await self?.read("codex-own", .own("codex", "your own Codex marketplaces")) { try await Self.codexList() } }
                for file in ProjectPluginCatalog.antigravityFiles { group.addTask { await self?.read(file, .antigravity) { try await Self.antigravityList(file) } } }
                for repo in Self.added { group.addTask { await self?.read("github:" + repo, .repo(repo)) { try await Self.file(of: repo, market: .repo(repo)) } } }
            }
            guard let self else { return }
            self.isLoading = false
            // (With one of them not read, opening it again tries again; what was read stays meanwhile.)
            self.readAt = self.listings.isEmpty || !self.failed.isEmpty ? nil : Date()
            self.tell()
        }
    }

    private func read(_ key: String, _ market: ProjectMarket, _ ask: @Sendable () async throws -> [ProjectPluginListing]?) async {
        do {
            guard let list = try await ask() else { return }
            lists[key] = list
        } catch {
            // (An older list is better than none.)
            if lists[key] == nil, !failed.contains(market) { failed.append(market) }
        }
        await show()
    }

    private func show() async {
        let all = lists.sorted { $0.key < $1.key }.map(\.value)
        let merged = await AgentToolsFiles.offMain { ProjectPluginCatalog.merged(all) }
        // (Another list may have come in meanwhile, and shows both.)
        guard all.count == lists.count else { return }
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
    /// manifest can't be read is as it was in `older`, or has only its name. `get`: what is at a path of the repository.
    nonisolated static func codexPublicList(older: [ProjectPluginListing] = [], limit: TimeInterval = 40,
                                            get: @escaping @Sendable (String) async throws -> Data = ProjectMarketplace.codexFile) async throws -> [ProjectPluginListing] {
        let file = try await get(ProjectPluginCatalog.codexFile), end = Date().addingTimeInterval(limit)
        let paths = ProjectPluginCatalog.codexManifests(file)
        guard !paths.isEmpty else { throw ProjectPluginArchive.broken }
        let manifests = await withTaskGroup(of: (String, Data?).self) { group in
            var rest = paths[...], found: [String: Data] = [:]
            func next() {
                guard Date() < end, let path = rest.popFirst() else { return }
                group.addTask { (path, try? await get(path)) }
            }
            // (Eight at a time.)
            for _ in 0..<8 { next() }
            for await (path, data) in group {
                found[path] = data
                next()
            }
            return found
        }
        guard !manifests.isEmpty else { throw ProjectPluginArchive.broken }
        return ProjectPluginCatalog.codexPublic(file, manifests: manifests, older: older)
    }

    nonisolated static func codexFile(_ path: String) async throws -> Data {
        guard let url = URL(string: ProjectPluginCatalog.codexHome + path) else { throw ProjectPluginArchive.broken }
        return try await ProjectPluginDownload.get(url, limit: 2 * 1_048_576, staysOnHost: true, tries: 6)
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
        failed.removeAll { $0 == .repo(repo) }
        Task { await show() }
        return {
            var now = Self.added
            guard !now.contains(where: { $0.lowercased() == repo.lowercased() }) else { return false }
            now.insert(repo, at: min(index, now.count))
            guard Self.write(now) else { return false }
            if let list { self.lists["github:" + repo] = list } else { self.readAt = nil }
            Task { await self.show() }
            return true
        }
    }

    func resetForTests() {
        task?.cancel()
        Self.testLists = nil
        listings = []
        lists = [:]
        failed = []
        isLoading = false
        readAt = nil
        watchers = []
    }
}

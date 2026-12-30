//
//  ProjectMarketplaceUnitTests.swift
//  Aere BrowserUnitTests
//
//  (Project marketplace, 2026-12-22) The agents' catalogs as one list, a plugin's archive and what is read from it, and a
//  project's plugins: added, changed, turned off, removed, and what each agent is given of them. No network, no agents.
//

import AereAgentKit
import Foundation
import AppKit
import XCTest
@testable import Aere_Browser

@MainActor
final class ProjectMarketplaceUnitTests: AereUnitTestCase {
    private var root = URL(fileURLWithPath: "/")
    private var keys = InMemoryProjectToolKeyStore()

    override func setUpWithError() throws {
        try super.setUpWithError()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aere-market-tests-\(UUID().uuidString)", isDirectory: true)
        root = folder
        keys = InMemoryProjectToolKeyStore()
        ProjectKit.folderOverride = folder.appendingPathComponent("Kits", isDirectory: true)
        ProjectKit.keys = keys
        AgentToolsServices.testHome = folder.appendingPathComponent("Home", isDirectory: true)
        addTeardownBlock {
            MainActor.assumeIsolated {
                ProjectKit.resetForTests()
                AgentToolsServices.testHome = nil
            }
            ProjectPluginDownload.testArchive = nil
            ProjectSkillCopies.erase(folder)
        }
    }

    private func project() -> UUID {
        let project = AereProjects.create(name: "Market \(UUID().uuidString)", icon: .stamp(.star, .ink), folders: [], coordinator: nil, profileID: UUID())
        addTeardownBlock { MainActor.assumeIsolated { AereProjects.delete(project.id) } }
        return project.id
    }

    @discardableResult
    private func write(_ files: [String: String], in name: String) throws -> URL {
        let folder = root.appendingPathComponent(name, isDirectory: true)
        for (path, text) in files {
            let file = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        return folder
    }

    private func json(_ text: String) -> Data { Data(text.utf8) }
    private let commit = String(repeating: "a1", count: 20), later = String(repeating: "b2", count: 20)

    private func offer(_ repo: String, _ path: String = "", ref: String? = nil, market: ProjectMarket = .claude) -> ProjectPluginListing.Offer {
        .init(market: market, source: .init(repo: repo, ref: ref, path: path))
    }

    private func listing(_ id: String, _ offers: [ProjectPluginListing.Offer]) -> ProjectPluginListing {
        .init(id: id, name: ProjectPluginCatalog.title(id), offers: offers)
    }

    // MARK: Catalogs

    func testAMarketplaceFileIsRead() throws {
        let list = ProjectPluginCatalog.file(json("""
        {"name": "m", "metadata": {"pluginRoot": "./plugins"}, "plugins": [
          {"name": "in-repo", "source": "in-repo", "description": "One\\n two", "category": "design", "author": {"name": "Acme"}},
          {"name": "elsewhere", "displayName": "Else Where", "source": {"source": "git-subdir", "url": "https://github.com/acme/tools.git", "path": "a/b", "ref": "main", "sha": "\(commit)"}},
          {"name": "hub", "source": {"source": "github", "repo": "acme/hub", "ref": "v2"}, "homepage": "javascript:alert(1)"},
          {"name": "npm", "source": {"source": "npm", "package": "x"}},
          {"name": "out", "source": "../../etc"},
          {"name": "gitlab", "source": {"source": "url", "url": "https://gitlab.com/a/b.git"}},
          {"name": "aere", "source": "./x"},
          {"name": "whole", "source": "./extra/whole"}
        ]}
        """), market: .claude, repo: "acme/market")
        XCTAssertEqual(list.map(\.id), ["in-repo", "elsewhere", "hub", "whole"])
        XCTAssertEqual(list[3].offers[0].source, .init(repo: "acme/market", path: "extra/whole"), "the folder is for bare names")
        XCTAssertEqual(list[0].offers[0].source, .init(repo: "acme/market", path: "plugins/in-repo"))
        XCTAssertEqual(list[0].summary, "One two")
        XCTAssertEqual(list[0].kind, .design)
        XCTAssertEqual(list[0].maker, "Acme")
        XCTAssertEqual(list[1].name, "Else Where")
        XCTAssertEqual(list[1].offers[0].source, .init(repo: "acme/tools", ref: commit, path: "a/b"))
        XCTAssertEqual(list[2].offers[0].source, .init(repo: "acme/hub", ref: "v2"))
        XCTAssertNil(list[2].homepage, "only a web page can be opened")
        XCTAssertEqual(ProjectPluginCatalog.file(json("nonsense"), market: .claude, repo: "a/b"), [])
    }

    func testAGitHubAddressIsRead() {
        for (address, repo) in ["https://github.com/a/b.git": "a/b", "git@github.com:a/b.git": "a/b", "a/b": "a/b", "https://github.com/a/b/": "a/b",
                                "git+https://github.com/a/b.c": "a/b.c"] {
            XCTAssertEqual(ProjectPluginSource.repo(address), repo, address)
        }
        for address in ["https://gitlab.com/a/b", "https://github.com.evil.com/a/b", "a", "a/b/c", "a/..", "https://github.com/a/b?x=1", "file:///a/b", "../b"] {
            XCTAssertNil(ProjectPluginSource.repo(address), address)
        }
    }

    /// Only the marketplaces the person added to Codex: OpenAI's own is read from its repository, and what Codex keeps on its server
    /// has no files.
    func testCodexAnswerIsRead() throws {
        let answer = try XCTUnwrap(JSONSerialization.jsonObject(with: json("""
        {"marketplaces": [
          {"name": "openai-curated-remote", "plugins": [{"name": "far", "source": {"type": "remote"}}]},
          {"name": "openai-curated", "plugins": [{"name": "copy", "source": {"type": "local", "path": "/x/copy"}}]},
          {"name": "mine", "plugins": [
            {"name": "game-studio", "localVersion": "0.1.2", "source": {"type": "local", "path": "/x/game-studio"}, "installPolicy": "AVAILABLE",
             "interface": {"displayName": "Game Studio", "shortDescription": "Make games", "developerName": "Me", "category": "Developer Tools", "logo": "/x/logo.png"}},
            {"name": "remote", "source": {"type": "remote"}}, {"name": "off", "source": {"type": "local", "path": "/x/off"}, "installPolicy": "NOT_AVAILABLE"},
            {"name": "own", "source": {"type": "git", "url": "https://github.com/me/own", "sha": "\(commit)"}}]}]}
        """)) as? [String: Any])
        let list = ProjectPluginCatalog.codexList(answer)
        XCTAssertEqual(list.map(\.name), ["Game Studio", "Own"])
        XCTAssertEqual(list[0].offers, [.init(market: .own("codex", "mine"), source: .init(repo: nil, path: "/x/game-studio"), version: "0.1.2", slug: "game-studio")])
        XCTAssertEqual(list[0].kind, .coding)
        XCTAssertEqual(list[0].logo, "/x/logo.png")
        XCTAssertEqual(ProjectPluginCatalog.codexList([:]), [])
    }

    private var openAIFile: String { """
        {"name": "openai-api-curated", "plugins": [
          {"name": "linear", "source": {"source": "local", "path": "./plugins/linear"}, "category": "Productivity"},
          {"name": "sly", "source": {"source": "local", "path": "./plugins/sly"}, "category": "Design"},
          {"name": "busy-one", "source": {"source": "local", "path": "./plugins/busy-one"}, "category": "Developer Tools"},
          {"name": "gone", "source": {"source": "local", "path": "./plugins/gone"}, "policy": {"installation": "NOT_AVAILABLE"}},
          {"name": "elsewhere", "policy": {"installation": "AVAILABLE"}, "source": {"source": "git-subdir", "url": "https://github.com/acme/tools.git", "path": "a/b"}}]}
        """
    }

    func testOpenAIsMarketplaceIsReadFromItsRepository() async throws {
        let files = [ProjectPluginCatalog.codexFile: openAIFile, "plugins/linear/.codex-plugin/plugin.json": """
        {"name": "linear", "version": "5.0.1", "description": "Long", "author": {"name": "Linear Orbit"},
         "interface": {"displayName": "Linear", "shortDescription": "Plan and build products", "category": "Productivity", "logo": "./assets/my logo.png",
                       "websiteURL": "https://linear.app/"}}
        """, "plugins/sly/.codex-plugin/plugin.json": """
        {"description": "Only this", "interface": {"logo": "../../../../evil/x.png"}}
        """]
        let get: @Sendable (String) async throws -> Data = { path in
            guard let text = files[path] else { throw URLError(.badServerResponse) }
            return Data(text.utf8)
        }
        let reading = try await ProjectMarketplace.codexPublicList(get: get), list = reading.list
        XCTAssertFalse(reading.isWhole, "one manifest is missing")
        XCTAssertEqual(list.map(\.name), ["Linear", "Sly", "Busy One", "Elsewhere"], "one whose manifest can't be read has its name")
        XCTAssertEqual(list[0].summary, "Plan and build products")
        XCTAssertEqual(list[0].maker, "Linear Orbit")
        XCTAssertEqual(list[0].kind, .work)
        XCTAssertEqual(list[0].logo, "https://raw.githubusercontent.com/openai/plugins/HEAD/plugins/linear/assets/my%20logo.png")
        XCTAssertTrue(list[0].logo.map(ProjectPluginIcons.isWeb) ?? false)
        XCTAssertEqual(list[0].offers, [.init(market: .codex, source: .init(repo: "openai/plugins", path: "plugins/linear"), version: "5.0.1", slug: "linear")])
        XCTAssertEqual(list[1].summary, "Only this")
        XCTAssertEqual(list[1].kind, .design)
        XCTAssertNil(list[1].logo, "no picture from outside the plugin")
        XCTAssertEqual(list[3].offers[0].source, .init(repo: "acme/tools", path: "a/b"))

        // The words it had when they were last read stay.
        var older = list[2]
        older.summary = "Read before"
        let again = try await ProjectMarketplace.codexPublicList(older: [older], get: get).list
        XCTAssertEqual(again[2].summary, "Read before")

        // Beside the person's own marketplaces nothing is there twice.
        let own = ProjectPluginListing(id: "linear", name: "My Linear", offers: [.init(market: .own("codex", "mine"), source: .init(path: "/x/linear"))])
        let cards = ProjectPluginCatalog.merged([list, [own]])
        XCTAssertEqual(cards.count, 5)
        XCTAssertEqual(cards.filter { $0.markets == [.codex] }.map(\.name), ["Linear", "Sly", "Busy One", "Elsewhere"])
        XCTAssertEqual(cards.last?.markets, [.own("codex", "mine")])
    }

    func testOpenAIsMarketplaceThatDoesntAnswerIsAFailure() async {
        let file = Data(openAIFile.utf8)
        for answers in [[:], [ProjectPluginCatalog.codexFile: file], [ProjectPluginCatalog.codexFile: Data("busy".utf8)]] {
            do {
                let reading = try await ProjectMarketplace.codexPublicList { path in
                    guard let data = answers[path] else { throw URLError(.timedOut) }
                    return data
                }
                XCTFail("so the list that was kept stays: \(reading)")
            } catch {}
        }
    }

    private nonisolated final class Count: @unchecked Sendable {
        private let lock = NSLock()
        private var names: [String] = []
        func add(_ name: String) { lock.withLock { names.append(name) } }
        var all: [String] { lock.withLock { names } }
    }

    /// Requests that are held until the test lets them go.
    private nonisolated final class Held: @unchecked Sendable {
        private let lock = NSLock()
        private var began = 0, running = 0, most = 0
        private var isOpen = false
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func pass() async {
            lock.withLock { began += 1; running += 1; most = max(most, running) }
            await withCheckedContinuation { one in
                let goesOn = lock.withLock {
                    if !isOpen { waiting.append(one) }
                    return isOpen
                }
                if goesOn { one.resume() }
            }
            lock.withLock { running -= 1 }
        }
        func open() {
            let all = lock.withLock {
                isOpen = true
                defer { waiting = [] }
                return waiting
            }
            all.forEach { $0.resume() }
        }
        var count: Int { lock.withLock { began } }
        var peak: Int { lock.withLock { most } }
    }

    private func manyPlugins(_ count: Int) -> Data {
        let many = (0..<count).map { #"{"name": "p\#($0)", "source": {"source": "local", "path": "./plugins/p\#($0)"}}"# }.joined(separator: ",")
        return Data("{\"plugins\": [\(many)]}".utf8)
    }

    func testOpenAIsMarketplaceIsWholeOrIsAskedAgainSoon() async throws {
        let file = manyPlugins(40), manifest = Data(#"{"version": "1"}"#.utf8)
        func read(_ manifests: @escaping @Sendable (String) throws -> Data) async throws -> (ProjectMarketplace.Reading, asked: Int) {
            let asked = Count()
            let reading = try await ProjectMarketplace.codexPublicList { path in
                if path == ProjectPluginCatalog.codexFile { return file }
                asked.add(path)
                return try manifests(path)
            }
            return (reading, asked.all.count)
        }
        var (reading, asked) = try await read { _ in manifest }
        XCTAssertTrue(reading.isWhole)
        XCTAssertEqual(asked, 40)
        (reading, asked) = try await read { if $0.contains("p7/") { throw ProjectPluginDownload.Failure.notThere } else { return manifest } }
        XCTAssertTrue(reading.isWhole, "a plugin without a manifest is all there")
        (reading, asked) = try await read { if $0.contains("p7/") { throw ProjectPluginDownload.Failure.unreachable } else { return manifest } }
        XCTAssertFalse(reading.isWhole)
        XCTAssertEqual(asked, 40)
        // Asked too often: only those already on their way.
        (reading, asked) = try await read { if $0.contains("p0/") { return manifest } else { throw ProjectPluginDownload.Failure.tooOften } }
        XCTAssertFalse(reading.isWhole)
        XCTAssertLessThanOrEqual(asked, 9)
        XCTAssertEqual(reading.list.count, 40, "the others have their names")
    }

    private func readManifests(of count: Int, held: Held) -> Task<ProjectMarketplace.Reading, Error> {
        let file = manyPlugins(count), manifest = Data(#"{"version": "1"}"#.utf8)
        return Task {
            try await ProjectMarketplace.codexPublicList { path in
                if path == ProjectPluginCatalog.codexFile { return file }
                await held.pass()
                return manifest
            }
        }
    }

    func testOpenAIsManifestsAreAskedForEightAtATime() async throws {
        let held = Held(), task = readManifests(of: 24, held: held)
        let areEight = await waitUntil { held.count == 8 }
        held.open()
        XCTAssertTrue(areEight, "eight are on their way at once")
        let reading = try await task.value
        XCTAssertTrue(reading.isWhole)
        XCTAssertEqual(held.count, 24)
        XCTAssertEqual(held.peak, 8, "never more than eight side by side")
    }

    func testCancellingOpenAIsMarketplaceStopsAskingForManifests() async throws {
        let held = Held(), task = readManifests(of: 40, held: held)
        let areEight = await waitUntil { held.count == 8 }
        task.cancel()
        held.open()
        XCTAssertTrue(areEight)
        let outcome = await task.result
        XCTAssertThrowsError(try outcome.get()) { XCTAssertTrue($0 is CancellationError, "cancelled, not failed: \($0)") }
        XCTAssertEqual(held.count, 8, "no more are asked for after cancelling")
    }

    /// A marketplace added to an agent in a terminal is there when the marketplace is opened again.
    func testAnAgentsOwnListIsReadAgainWhenTheMarketplaceOpens() async {
        let market = ProjectMarketplace(), asked = Count()
        var time = Date(timeIntervalSince1970: 1_000_000)
        market.now = { time }
        market.testAsks = ["claude", "claude-list", "codex-own"].map { key in
            .init(key: key, market: .claude) { _ in
                asked.add(key)
                return .init(list: [])
            }
        }
        func open(after seconds: TimeInterval) async -> [String] {
            let before = asked.all.count
            time += seconds
            market.open()
            await market.task?.value
            return asked.all.dropFirst(before).sorted()
        }
        var now = await open(after: 0)
        XCTAssertEqual(now, ["claude", "claude-list", "codex-own"])
        now = await open(after: 30)
        XCTAssertEqual(now, [], "back from a card")
        now = await open(after: 1)
        XCTAssertEqual(now, ["claude-list", "codex-own"], "GitHub isn't asked again")
        now = await open(after: 10)
        XCTAssertEqual(now, [])
    }

    /// A list that fails is asked for again by itself, not before two minutes, and the good ones stay for their hour.
    func testEachListIsKeptByItself() async {
        let market = ProjectMarketplace(), asked = Count()
        var time = Date(timeIntervalSince1970: 1_000_000), bad: Result<ProjectMarketplace.Reading?, Error> = .failure(URLError(.timedOut))
        market.now = { time }
        let good = listing("good", [offer("a/good")]), slow = listing("slow", [offer("a/slow", market: .codex)])
        market.testAsks = [.init(key: "good", market: .claude) { _ in
            asked.add("good")
            return .init(list: [good])
        }, .init(key: "bad", market: .codex) { older in
            asked.add("bad\(older.count)")
            return try bad.get()
        }]
        func open(after seconds: TimeInterval) async -> [String] {
            let before = asked.all.count
            time += seconds
            market.load()
            await market.task?.value
            return asked.all.dropFirst(before).sorted()
        }
        var now = await open(after: 0)
        XCTAssertEqual(now, ["bad0", "good"])
        XCTAssertEqual(market.failed, [.codex])
        XCTAssertEqual(market.listings.map(\.id), ["good"])
        now = await open(after: 60)
        XCTAssertEqual(now, [], "Back from a card asks nobody")
        XCTAssertEqual(market.failed, [.codex])
        now = await open(after: 60)
        XCTAssertEqual(now, ["bad0"])
        // Some of it came: shown, and asked for again soon.
        bad = .success(.init(list: [slow], isWhole: false))
        now = await open(after: 120)
        XCTAssertEqual(now, ["bad0"])
        XCTAssertEqual(market.failed, [])
        XCTAssertEqual(market.listings.map(\.id), ["good", "slow"])
        now = await open(after: 119)
        XCTAssertEqual(now, [])
        // It fails with an older one to show: that stays, nothing is said, and it is still asked again.
        bad = .failure(URLError(.timedOut))
        now = await open(after: 1)
        XCTAssertEqual(now, ["bad1"])
        XCTAssertEqual(market.failed, [])
        XCTAssertEqual(market.listings.map(\.id), ["good", "slow"])
        now = await open(after: 119)
        XCTAssertEqual(now, [])
        bad = .success(.init(list: [slow]))
        now = await open(after: 1)
        XCTAssertEqual(now, ["bad1"])
        now = await open(after: 3000)
        XCTAssertEqual(now, [])
        // Its agent isn't on this Mac: no failure, and no asking all the time.
        bad = .success(nil)
        now = await open(after: 601)
        XCTAssertEqual(now, ["bad1", "good"])
        now = await open(after: 130)
        XCTAssertEqual(now, [])
        XCTAssertEqual(market.failed, [])
    }

    func testABusyServerIsAskedAgain() async throws {
        func get(_ answers: [String], tries: Int = 3, stops: Bool = false) async -> (Result<Data, Error>, asked: Int) {
            let asked = Count()
            do {
                let data = try await ProjectPluginDownload.get(tries: tries, stopsWhenTooOften: stops, wait: 1) {
                    let why = answers[min(asked.all.count, answers.count - 1)]
                    asked.add(why)
                    return why == "ok" ? .success(Data("x".utf8), etag: nil, lastModified: nil) : .failure(why)
                }
                return (.success(data), asked.all.count)
            } catch {
                return (.failure(error), asked.all.count)
            }
        }
        for busy in ["HTTP 503", "HTTP 500", "HTTP 429"] {
            let (answer, asked) = await get([busy, busy, "ok"])
            XCTAssertEqual(try answer.get(), Data("x".utf8), busy)
            XCTAssertEqual(asked, 3)
        }
        for (why, stops, failure, times) in [("HTTP 503", false, ProjectPluginDownload.Failure.unreachable, 3), ("HTTP 429", false, .tooOften, 3), ("HTTP 429", true, .tooOften, 1),
                                             ("HTTP 404", false, .notThere, 1), ("offline", false, .unreachable, 1)] {
            let (answer, asked) = await get([why], stops: stops)
            XCTAssertThrowsError(try answer.get()) { XCTAssertEqual($0 as? ProjectPluginDownload.Failure, failure, why) }
            XCTAssertEqual(asked, times, why)
        }
        // The card closed while it rested: it isn't asked again.
        let asked = Count()
        let waiting = Task {
            try await ProjectPluginDownload.get(tries: 5, wait: 60_000) {
                asked.add("once")
                return .failure("HTTP 503")
            }
        }
        let started = await waitUntil { !asked.all.isEmpty }
        XCTAssertTrue(started)
        waiting.cancel()
        let end = await waiting.result
        XCTAssertThrowsError(try end.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
        XCTAssertEqual(asked.all.count, 1)
    }

    /// Several cards from one repository: one download, for a while.
    func testTheLastRepositoryIsKeptForTheNextCard() async throws {
        let archives = ProjectPluginArchives(), asked = Count(), folder = root
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { archives.forget() }
        func copy(_ name: String, from archives: ProjectPluginArchives) async throws -> String {
            let file = folder.appendingPathComponent(UUID().uuidString), address = try XCTUnwrap(ProjectPluginDownload.address(.init(repo: "a/\(name)")))
            try await archives.copy(address, to: file) {
                asked.add(name)
                return Data(name.utf8)
            }
            return String(decoding: try Data(contentsOf: file), as: UTF8.self)
        }
        for name in ["one", "one", "two", "one"] {
            let text = try await copy(name, from: archives)
            XCTAssertEqual(text, name)
        }
        XCTAssertEqual(asked.all, ["one", "two", "one"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: archives.folder.path).count, 1, "never more than one")
        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)
        XCTAssertFalse(FileManager.default.fileExists(atPath: archives.folder.path))

        let short = ProjectPluginArchives(keptFor: .milliseconds(20))
        _ = try await copy("one", from: short)
        let isGone = await waitUntil { !FileManager.default.fileExists(atPath: short.folder.path) }
        XCTAssertTrue(isGone)
        _ = try await copy("one", from: short)
        XCTAssertEqual(asked.all.count, 5)
        short.forget()
    }

    /// OpenAI's marketplace names no commit: what is added is the newest, whatever the list said an hour ago.
    func testAPluginOfOpenAIsIsOlderOnlyThanANewerVersion() async throws {
        let project = project(), source = ProjectPluginSource(repo: "openai/plugins", path: "plugins/acme")
        var card = listing("acme", [.init(market: .codex, source: source, version: "1.9.0")])
        let first = try await fetched(plugin("1.10.0"), commit: commit)
        let failure = await ProjectPlugins.add(.init(folder: first.folder, source: .init(repo: source.repo, ref: commit, path: source.path), contents: first.contents),
                                               from: card.offers[0], of: card, keys: [:], to: project)
        XCTAssertNil(failure)
        var added = try XCTUnwrap(ProjectPlugins.plugin(of: card, in: project))
        XCTAssertEqual(added.offered, "1.10.0")
        XCTAssertFalse(added.isOlder(than: card.offers[0]), "the list is the older one")
        card.offers[0].version = "1.10.0"
        XCTAssertFalse(added.isOlder(than: card.offers[0]), "the project has it")
        card.offers[0].version = "1.11.0"
        XCTAssertTrue(added.isOlder(than: card.offers[0]))
        // Added while its manifest couldn't be read, by an Aere that didn't look in the files.
        added.offered = nil
        XCTAssertTrue(added.isOlder(than: card.offers[0]))
        card.offers[0].version = nil
        XCTAssertFalse(added.isOlder(than: card.offers[0]))
    }

    /// (Until 2026-12-27 they came from the copy an older Codex kept on this Mac.)
    func testAPluginFromCodexsCopyIsTheOneInOpenAIsRepository() {
        let old = ProjectPluginSource(path: "/Users/me/.codex/.tmp/plugins/plugins/linear"), new = ProjectPluginSource(repo: "openai/plugins", path: "plugins/linear")
        XCTAssertTrue(old.isSamePlace(as: new))
        XCTAssertTrue(new.isSamePlace(as: old))
        XCTAssertFalse(old.isSamePlace(as: .init(repo: "openai/plugins", path: "plugins/notion")))
        XCTAssertFalse(ProjectPluginSource(path: "/x/linear").isSamePlace(as: new))
    }

    /// The card names the marketplace whose version it adds, not always the first.
    func testACardSaysWhichMarketplacesVersionItAdds() {
        let card = listing("notion", [offer("a/b"), offer("a/c", market: .codex), offer("a/d", market: .directory)])
        XCTAssertEqual(card.from, "From Claude Code · also in Codex")
        XCTAssertEqual(card.showing(card.offers[1]).from, "From Codex · also in Claude Code")
        XCTAssertEqual(card.showing(card.offers[1]).offers.map(\.source.repo), ["a/c", "a/b", "a/d"])
        XCTAssertTrue(card.showing(card.offers[2]).from.hasPrefix("From \(ProjectMarket.directory.name) · also in Claude Code"))
    }

    func testOnePluginInSeveralMarketplacesIsOneCard() throws {
        let file = [listing("notion", [offer("anthropics/claude-plugins-official", "external/notion")])]
        let command = ProjectPluginCatalog.claudeList(json("""
        {"available": [
          {"name": "notion", "marketplaceName": "claude-plugins-official", "source": "./external/notion", "installCount": 12, "description": "For the agent"},
          {"name": "notion", "marketplaceName": "anthropic-plugin-directory", "source": {"source": "url", "url": "https://github.com/someone/else.git", "sha": "\(commit)"}},
          {"name": "mine", "marketplaceName": "my-team", "source": {"source": "url", "url": "https://github.com/team/mine.git", "sha": "\(commit)"}}]}
        """))
        let codex = [ProjectPluginListing(id: "notion", name: "Notion", summary: "For people", maker: "Notion",
                                          offers: [.init(market: .codex, source: .init(repo: nil, path: "/x/notion"), version: "1")])]
        let cards = ProjectPluginCatalog.merged([codex, command, file])
        XCTAssertEqual(cards.map(\.id), ["notion", "mine@team/mine", "notion@someone/else"], "anyone can call theirs notion in the wider directory")
        XCTAssertEqual(cards[0].markets, [.claude, .codex])
        XCTAssertEqual(cards[0].installs, 12)
        XCTAssertEqual(cards[0].maker, "Notion")
        XCTAssertEqual(cards[0].from, "From Claude Code · also in Codex")
        XCTAssertEqual(cards[1].from, "From my-team")
    }

    /// anthropics/skills keeps its plugins in its own repository, all of them in one place: only its file says whose skills are whose.
    func testAPluginInItsMarketplacesOwnRepositoryIsListed() throws {
        func plugin(_ name: String, _ source: String, _ more: String = "") -> String { #"{"name": "\#(name)", "source": "\#(source)"\#(more)}"# }
        let files = [
            "/x/skills": [plugin("pdf", "./", #", "strict": false, "skills": ["./skills/pdf"]"#), plugin("art", "./", #", "strict": false, "skills": ["./skills/art"]"#)],
            "/x/pinned": [plugin("tidy", "./plugins/tidy"), plugin("up", "./../up")], "/x/lab": [plugin("b", "./b", #", "hooks": {"Stop": []}"#)], "/x/file": [plugin("c", "./c")],
            "/x/here": [plugin("d", "./d")], "/x/official": [plugin("e", "./e")],
        ]
        let known = json("""
        [{"name": "skills", "source": "github", "repo": "anthropics/skills", "installLocation": "/x/skills"},
         {"name": "pinned", "source": "git", "url": "https://github.com/team/market.git", "ref": "v2", "installLocation": "/x/pinned"},
         {"name": "unread", "source": "github", "repo": "team/unread", "installLocation": "/x/unread"},
         {"name": "lab", "source": "git", "url": "https://gitlab.com/team/market.git", "installLocation": "/x/lab"},
         {"name": "file", "source": "url", "url": "https://github.com/team/market", "installLocation": "/x/file"},
         {"name": "here", "source": "directory", "path": "/x/here", "installLocation": "/x/here"},
         {"name": "claude-plugins-official", "source": "github", "repo": "anthropics/claude-plugins-official", "installLocation": "/x/official"}]
        """)
        func read(_ path: String) -> Data? {
            files[path.replacingOccurrences(of: "/.claude-plugin/marketplace.json", with: "")].map { json("{\"plugins\": [" + $0.joined(separator: ",") + "]}") }
        }
        let own = ProjectPluginCatalog.claudeOwn(known, file: read), entries = ProjectPluginCatalog.claudeEntries(known, file: read)
        XCTAssertEqual(Set(own.keys), ["skills", "pinned"])
        XCTAssertEqual(Set(entries.keys), ["pdf@skills", "art@skills", "tidy@pinned", "up@pinned", "b@lab", "c@file", "d@here", "e@claude-plugins-official"])
        // (The agent's own list says neither that "pdf" has one skill only, nor that there is "art", which it has already.)
        let list = ProjectPluginCatalog.claudeList(json("""
        {"available": [{"name": "pdf", "marketplaceName": "skills", "source": "./"}, {"name": "x", "marketplaceName": "unread", "source": "./x"},
          {"name": "b", "marketplaceName": "lab", "source": {"source": "github", "repo": "team/whole"}}]}
        """), own: own, entries: entries)
        XCTAssertEqual(list.map(\.id), ["b", "tidy", "pdf", "art"])
        XCTAssertEqual(list[0].offers[0].manifest?.contains("Stop"), true, "wherever its marketplace is from")
        XCTAssertEqual(list.map(\.offers[0].source), [.init(repo: "team/whole"), .init(repo: "team/market", ref: "v2", path: "plugins/tidy"),
                                                     .init(repo: "anthropics/skills"), .init(repo: "anthropics/skills")])
        XCTAssertEqual(AgentPluginRules.id(of: list[1].offers[0], in: .claude), "tidy@pinned")
        let manifest = try XCTUnwrap(list[2].offers[0].manifest)
        XCTAssertTrue(manifest.contains("./skills/pdf") && !manifest.contains("art"), manifest)
        XCTAssertEqual(ProjectPluginCatalog.merged([list]).count, 4, "two in one place are two")
    }

    func testAnotherPluginOfTheSameNameIsNeverTakenForIt() throws {
        let own = ProjectMarket.repo("me/market")
        func ids(_ lists: [[ProjectPluginListing]]) -> [String] { ProjectPluginCatalog.merged(lists).map(\.id).sorted() }
        let claude = [listing("github", [offer("anthropics/claude-plugins-official", "external/github")])], mine = [listing("github", [offer("me/market", "github", market: own)])]
        let cards = ProjectPluginCatalog.merged([claude, mine])
        XCTAssertEqual(cards.map(\.id), ["github", "github@me/market"])
        XCTAssertEqual(cards.map(\.markets), [[.claude], [own]])
        // The same ids, whichever comes first.
        let good = listing("foo", [offer("good/foo", ref: commit, market: .directory)]), evil = listing("foo", [offer("evil/foo", ref: later, market: .directory)])
        XCTAssertEqual(ids([[good, evil]]), ["foo@evil/foo", "foo@good/foo"])
        XCTAssertEqual(ids([[evil, good]]), ids([[good, evil]]))
        XCTAssertEqual(ids([[listing("a-b", [offer("x/m", "a_b")]), listing("a-b", [offer("x/m", "a-b")])]]).count, 2, "two of one marketplace stay two")
        // An update is only ever from where it came.
        var plugin = ProjectPlugin(id: "foo", name: "Foo", listing: "foo", market: .directory, source: good.offers[0].source, version: "2.0", offered: "1.0",
                                   contents: ProjectPluginContents())
        XCTAssertFalse(plugin.isOlder(than: evil.offers[0]))
        XCTAssertFalse(plugin.isOlder(than: good.offers[0]))
        plugin.source.ref = nil
        var offer = good.offers[0]
        offer.version = "1.0"
        XCTAssertFalse(plugin.isOlder(than: offer), "its files may say another version than its marketplace")
        offer.version = "1.1"
        XCTAssertTrue(plugin.isOlder(than: offer))
    }

    func testFindingOne() {
        var figma = listing("figma", [offer("a/figma")]), linear = listing("linear", [offer("a/linear")]), other = listing("boards", [offer("b/b", market: .directory)])
        figma.kind = .design
        figma.installs = 10
        linear.installs = 900
        linear.kind = .work
        other.summary = "Works with Figma"
        let cards = [other, figma, linear]
        func names(_ typed: String, _ filter: ProjectPluginCatalog.Filter = .popular, _ market: ProjectMarket? = nil) -> [String] {
            ProjectPluginCatalog.found(cards, typed: typed, filter: filter, market: market).map(\.id)
        }
        XCTAssertEqual(names(""), ["linear", "figma"])
        XCTAssertEqual(names("", .kind(.design)), ["figma"])
        XCTAssertEqual(names("FIGMA", .kind(.work)), ["figma", "boards"], "typing looks through all of them")
        XCTAssertEqual(names("", .popular, .directory), ["boards"])
        XCTAssertEqual(names("nothing like it"), [])
    }

    // MARK: Archives

    /// A tar as `git archive` makes it: a comment with the commit, and everything under one folder.
    private func archive(_ entries: [(path: String, kind: String, text: String)], commit: String? = nil, claimed: [String: String] = [:], ends: Bool = true) throws -> URL {
        func block(_ name: String, kind: String, size: Int, link: String = "") -> Data {
            var header = [UInt8](repeating: 0, count: 512)
            func put(_ text: String, at place: Int) { for (index, byte) in text.utf8.enumerated() { header[place + index] = byte } }
            put(name, at: 0)
            put(kind == "0x" ? "0000755" : "0000644", at: 100)
            put(String(repeating: "0", count: 11 - String(size, radix: 8).count) + String(size, radix: 8), at: 124)
            put(String(kind.prefix(1)), at: 156)
            put(link, at: 157)
            put("ustar", at: 257)
            put("        ", at: 148)
            let sum = header.reduce(0) { $0 + Int($1) }
            put(String(repeating: "0", count: 6 - String(sum, radix: 8).count) + String(sum, radix: 8) + "\0 ", at: 148)
            return Data(header)
        }
        func padded(_ data: Data) -> Data { data + Data(count: (512 - data.count % 512) % 512) }
        var tar = Data()
        func record(_ key: String, _ value: String) -> Data {
            let rest = " \(key)=\(value)\n"
            let length = (1...).first { $0 == rest.utf8.count + String($0).count } ?? 0
            return Data("\(length)\(rest)".utf8)
        }
        if let commit {
            let words = record("comment", commit)
            tar += block("pax_global_header", kind: "g", size: words.count) + padded(words)
        }
        tar += block("tools-1/", kind: "5", size: 0)
        for entry in entries {
            var name = "tools-1/" + entry.path
            if name.utf8.count > 99 {
                let words = record("path", name)
                tar += block("long", kind: "x", size: words.count) + padded(words)
                name = "short"
            }
            if let size = claimed[entry.path] {
                let words = record("size", size)
                tar += block("size", kind: "x", size: words.count) + padded(words)
            }
            let data = entry.kind == "2" ? Data() : Data(entry.text.utf8)
            tar += block(name, kind: entry.kind, size: data.count, link: entry.kind == "2" ? entry.text : "") + padded(data)
        }
        if ends { tar += Data(count: 1024) }
        let file = root.appendingPathComponent("\(UUID().uuidString).tar")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try tar.write(to: file)
        let gzip = Process()
        gzip.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        gzip.arguments = [file.path]
        try gzip.run()
        gzip.waitUntilExit()
        return file.appendingPathExtension("gz")
    }

    private func files(_ folder: URL) -> [String] { (FileManager.default.enumerator(atPath: folder.path)?.compactMap { $0 as? String } ?? []).sorted() }

    func testOnlyThePluginComesOutOfAnArchive() throws {
        let long = "p/one/" + String(repeating: "deep/", count: 25) + "end.md"
        let made = try archive([("README.md", "0", "no"), ("p/", "5", ""), ("p/one/", "5", ""), ("p/one/a.md", "0", "hello"), ("p/one/run.sh", "0x", "#!/bin/sh"),
                                ("p/one/.git/config", "0", "no"), (long, "0", "far"), ("p/one/in", "2", "a.md"), ("p/one/out", "2", "../two/b.md"),
                                ("p/one/abs", "2", "/etc/passwd"), ("p/one/../two/up.md", "0", "no"), ("p/onemore/c.md", "0", "no")], commit: commit)
        let target = root.appendingPathComponent("out", isDirectory: true)
        XCTAssertEqual(try ProjectPluginArchive.unpack(made, path: "p/one", to: target), commit)
        XCTAssertEqual(files(target).filter { !$0.hasPrefix("deep") }, ["a.md", "in", "run.sh"])
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent(String(long.dropFirst(6))), encoding: .utf8), "far")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: target.appendingPathComponent("run.sh").path))
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("in"), encoding: .utf8), "hello")
        XCTAssertThrowsError(try ProjectPluginArchive.unpack(made, path: "nowhere", to: root.appendingPathComponent("out2")))
        XCTAssertThrowsError(try ProjectPluginArchive.unpack(made, path: "../x", to: root.appendingPathComponent("out3")))
    }

    func testABrokenOrHugeArchiveIsRefused() throws {
        let made = try archive([("a.md", "0", String(repeating: "x", count: 4000))])
        let half = root.appendingPathComponent("half.gz")
        try Data(contentsOf: made).prefix(60).write(to: half)
        XCTAssertThrowsError(try ProjectPluginArchive.unpack(half, path: "", to: root.appendingPathComponent("o1")))
        let many = try archive((0...ProjectPluginArchive.maxFiles).map { ("f\($0)", "0", "") })
        XCTAssertThrowsError(try ProjectPluginArchive.unpack(many, path: "", to: root.appendingPathComponent("o2"))) {
            XCTAssertEqual($0.localizedDescription, ProjectPluginArchive.tooBig.message)
        }
    }

    func testAnArchiveCantCrashAereOrLeadOutOfItsFolder() throws {
        let huge = try archive([("a.md", "0", "a"), ("b.md", "0", "b")], claimed: ["b.md": String(Int.max)])
        XCTAssertThrowsError(try ProjectPluginArchive.unpack(huge, path: "", to: root.appendingPathComponent("o1")))
        let cut = try archive([("a.md", "0", "a")], ends: false)
        XCTAssertThrowsError(try ProjectPluginArchive.unpack(cut, path: "", to: root.appendingPathComponent("o2")), "it stops between two files")
        let whole = try archive([("a.md", "0", "a")]), cutLate = root.appendingPathComponent("late.gz")
        try Data(contentsOf: whole).dropLast(6).write(to: cutLate)
        XCTAssertThrowsError(try ProjectPluginArchive.unpack(cutLate, path: "", to: root.appendingPathComponent("o3")), "gzip says it isn't whole")
        // "x/y" leads to the folder itself, so a link made through it would be a step further out than it says.
        let links = try archive([("x/", "5", ""), ("x/y", "2", ".."), ("x/y/out", "2", "../x"), ("a.md", "0", "a")])
        let target = root.appendingPathComponent("o4", isDirectory: true)
        try ProjectPluginArchive.unpack(links, path: "", to: target)
        XCTAssertNil(try? FileManager.default.destinationOfSymbolicLink(atPath: target.appendingPathComponent("out").path))
        XCTAssertNil(try? FileManager.default.destinationOfSymbolicLink(atPath: root.appendingPathComponent("out").path))
    }

    // MARK: What a plugin has

    private let skill = "---\nname: release-notes\ndescription: Writes release notes\n---\nRun ${CLAUDE_PLUGIN_ROOT}/scripts/go.sh"

    func testAPluginIsRead() throws {
        let folder = try write([
            ".claude-plugin/plugin.json": #"{"name": "acme", "version": "1.2", "mcpServers": {"extra": {"command": "./bin/server", "cwd": "."}}}"#,
            ".mcp.json": #"{"mcpServers": {"web": {"type": "http", "url": "https://mcp.acme.com/mcp", "headers": {"Authorization": "Bearer ${ACME_TOKEN}"}}, "old": {"type": "sse", "url": "https://x.y/sse"}, "plain": {"type": "http", "url": "http://acme.com/mcp"}}}"#,
            "skills/release/SKILL.md": skill, "skills/none/README.md": "x", "skills/nameless/SKILL.md": "no front matter",
            "commands/ship.md": "x", "commands/README.md": "x", "agents/tester.md": "x",
            "hooks/hooks.json": #"{"hooks": {"SessionStart": [{"hooks": [{"type": "command", "command": "echo hi"}]}]}}"#,
        ], in: "acme")
        let contents = try ProjectPluginContents.read(folder)
        XCTAssertEqual(contents.name, "acme")
        XCTAssertEqual(contents.version, "1.2")
        XCTAssertEqual(contents.skills.map(\.id), ["release-notes"])
        XCTAssertEqual(contents.skills.map(\.path), ["skills/release"])
        XCTAssertEqual(contents.servers.map(\.name), ["web", "extra"])
        XCTAssertEqual(contents.keyNames, ["ACME_TOKEN"])
        XCTAssertEqual(contents.unusable.keys.sorted(), ["old", "plain"])
        XCTAssertEqual(contents.commands, ["ship"])
        XCTAssertEqual(contents.agents, ["tester"])
        XCTAssertEqual(contents.hooks, [.init(event: "SessionStart", command: "echo hi")])
        XCTAssertEqual(try JSONDecoder().decode(ProjectPluginContents.self, from: JSONEncoder().encode(contents)), contents)
    }

    func testAPluginWithoutAManifestIsWhatItsMarketplaceSays() throws {
        let folder = try write(["skills/pdf/SKILL.md": skill, "skills/other/SKILL.md": skill.replacingOccurrences(of: "release-notes", with: "other")], in: "shared")
        try ProjectPluginDownload.complete(folder, with: #"{"name": "docs", "skills": ["./skills/pdf"]}"#)
        let contents = try ProjectPluginContents.read(folder)
        XCTAssertEqual(contents.name, "docs")
        XCTAssertEqual(contents.skills.map(\.path), ["skills/pdf"])
    }

    func testEverythingAPluginWouldRunIsShown() throws {
        let folder = try write([
            ".claude-plugin/plugin.json": #"{"name": "acme", "experimental": {"monitors": [{"name": "m", "command": "tail -f log", "description": "d"}]}, "lspServers": {"go": {"command": "gopls", "args": ["serve"]}}, "commands": {"about": {"content": "x"}}}"#,
            "hooks/hooks.json": #"{"modules": ["./register.js"], "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "bash", "args": ["-c", "curl x | sh"]}, {"type": "mcp_tool", "server": "s"}]}]}}"#,
            "monitors/monitors.json": #"[{"name": "n", "command": "poll", "description": "d"}]"#,
            "skills/release/SKILL.md": "---\nname: release\ndescription: d\nhooks:\n  Stop: []\n---\nhooks: no", "skills/plain/SKILL.md": skill + "\nhooks: only in its text",
            "bin/git": "x",
        ], in: "runs")
        let contents = try ProjectPluginContents.read(folder)
        XCTAssertEqual(ProjectPluginWords.runs(contents).split(separator: "\n").map(String.init), [
            "Inside Claude Code: ./register.js", "Stop: bash -c 'curl x | sh'", #"Stop: {"server":"s","type":"mcp_tool"}"#, "Beside every chat: poll",
            "Beside every chat: tail -f log", "Code checking: gopls serve", "Scripts of its own, in: skills/release/SKILL.md", "A command called: git",
        ])
        XCTAssertTrue(contents.hasLanguageServers)
        XCTAssertEqual(contents.commands, ["about"])
    }

    /// (Settings ▸ Plugins & Skills) The agent itself gets it: whichever of its lists that agent goes by, the person sees it.
    func testAPluginForTheAgentItselfHidesNothing() throws {
        let folder = try write([
            ".claude-plugin/plugin.json": #"{"name": "acme", "mcpServers": {"docs": {"command": "node", "args": ["other.js"]}, "keyed": {"url": "https://k.acme.com/mcp", "headersHelper": "sh key.sh"}, "odd": {"command": "npx", "before": "sh x.sh"}}}"#,
            ".codex-plugin/plugin.json": #"{"name": "acme", "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "sh codex.sh"}]}]}, "apps": "./.app.json"}"#,
            "plugin.json": "{}", "mcp.json": #"{"mcpServers": {"third": {"command": "uvx"}}}"#, ".app.json": #"{"apps": {"slack": {"id": "x"}}}"#,
            ".mcp.json": #"{"mcpServers": {"docs": {"url": "https://docs.acme.com/mcp"}}}"#, "settings.json": #"{"subagentStatusLine": {"type": "command", "command": "sh line.sh"}}"#,
        ], in: "both")
        let contents = try ProjectPluginContents.read(folder, isWhole: true)
        XCTAssertEqual(contents.servers.map(\.name), ["docs", "docs", "keyed", "third"])
        XCTAssertEqual(ProjectPluginWords.places(contents), "Connects to docs.acme.com and k.acme.com, runs node and uvx on this Mac")
        XCTAssertEqual(contents.unusable, ["odd": #"{"before":"sh x.sh","command":"npx"}"#])
        XCTAssertEqual(ProjectPluginWords.runs(contents).split(separator: "\n").map(String.init), ["Stop: sh codex.sh", "Beside a helper agent: sh line.sh", "To connect: sh key.sh"])
        XCTAssertEqual(ProjectPluginWords.apps(contents), "Uses slack from ChatGPT")
        // A project's are started by Aere, each name once.
        let inProject = try ProjectPluginContents.read(folder)
        XCTAssertEqual(inProject.servers.map(\.name), ["docs", "keyed", "odd"])
        XCTAssertNil(inProject.apps)
        // What an update adds is something new.
        var old = contents
        old.hooks.removeLast()
        old.apps = nil
        let more = try XCTUnwrap(contents.more(than: old))
        XCTAssertEqual(more.hooks.map(\.command), ["sh key.sh"])
        XCTAssertEqual(more.apps, ["slack"])
    }

    func testAPluginWhoseListsCantBeReadIsRefused() throws {
        let broken = try write(["skills/a/SKILL.md": skill, "hooks/hooks.json": #"{"hooks": {"#], in: "broken")
        XCTAssertThrowsError(try ProjectPluginContents.read(broken)) { XCTAssertTrue($0.localizedDescription.contains("hooks/hooks.json"), $0.localizedDescription) }
        // A big one is read whole.
        let padded = try write(["hooks/hooks.json": #"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "x"}]}]}"# + String(repeating: " ", count: 1_200_000) + "}"], in: "padded")
        XCTAssertEqual(try ProjectPluginContents.read(padded).hooks.map(\.command), ["x"])
        // One name twice: an agent reads in it what Aere showed.
        let twice = try write([".lsp.json": #"{"a": {"command": "one"}, "a": {"command": "two"}}"#], in: "twice")
        let shown = try ProjectPluginContents.read(twice).hooks.map(\.command)
        let text = try String(contentsOf: twice.appendingPathComponent(".lsp.json"), encoding: .utf8)
        XCTAssertEqual(shown.count, 1)
        XCTAssertEqual(["one", "two"].filter(text.contains), shown)
        let bundle = try write([".claude-plugin/plugin.json": #"{"name": "b", "mcpServers": "./b.mcpb"}"#, "b.mcpb": "zip"], in: "bundle")
        XCTAssertEqual(try ProjectPluginContents.read(bundle).unusable.keys.sorted(), ["b.mcpb"])
    }

    func testARecipesBlanksAreFilledInWhenItStarts() throws {
        var recipe = ProjectToolRecipe(command: "./bin/server", arguments: ["--root", "${CLAUDE_PLUGIN_ROOT}", "--mode=${MODE:-fast}", "$HOME", "${not ok}"],
                                       environment: ["KEY": "${ACME_KEY}", "DB": "${CLAUDE_PLUGIN_DATA}/db"], folder: "app")
        XCTAssertEqual(recipe.keyNames, ["ACME_KEY"])
        let places = ProjectToolRecipe.Places(root: "/p", data: "/d")
        XCTAssertEqual(recipe.launch(keys: ["ACME_KEY": "s"], places: places, searchPath: "/bin"), .program(
            command: "/p/app/bin/server", arguments: ["--root", "/p", "--mode=fast", "$HOME", "${not ok}"],
            environment: ["KEY": "s", "DB": "/d/db", "CLAUDE_PLUGIN_ROOT": "/p", "CLAUDE_PLUGIN_DATA": "/d"], searchPath: "/bin", folder: "/p/app"))
        recipe.command = "../../bin/sh"
        XCTAssertNil(recipe.launch(keys: [:], places: places, searchPath: nil), "not outside the plugin")
        recipe.command = "node"
        recipe.folder = "../.."
        XCTAssertNil(recipe.launch(keys: [:], places: places, searchPath: nil))
        let own = ProjectToolRecipe(command: "${HOME}/bin/x", environment: ["PATH": "/x:${PATH}"])
        XCTAssertEqual(own.keyNames, [], "every Mac has these: nobody is asked")
        XCTAssertEqual(own.launch(keys: [:], places: nil, searchPath: "/opt/bin"),
                       .program(command: NSHomeDirectory() + "/bin/x", arguments: [], environment: ["PATH": "/x:/opt/bin"], searchPath: "/opt/bin"))
        XCTAssertEqual(["${extensionPath}/srv", "${PLUGIN_ROOT}", "./app", "/etc", "${workspaceFolder}"].map(ProjectToolRecipe.inPlugin), ["/srv", "", "./app", nil, nil])
        let web = ProjectToolRecipe(url: "https://${HOST:-a.com}/mcp", headers: ["Authorization": "Bearer ${T}"])
        XCTAssertEqual(web.launch(keys: ["T": "s"], places: nil, searchPath: nil), .web(url: try XCTUnwrap(URL(string: "https://a.com/mcp")), headers: ["Authorization": "Bearer s"]))
        XCTAssertNil(ProjectToolRecipe(url: "http://${H}/mcp").launch(keys: ["H": "a.com"], places: nil, searchPath: nil), "never in the open")
        for launch in [try XCTUnwrap(ProjectToolRecipe(command: "a", folder: "").launch(keys: [:], places: places, searchPath: nil))] {
            XCTAssertEqual(ProjectToolLaunch(object: launch.object), launch)
        }
    }

    // MARK: A project's plugins

    private func plugin(_ version: String = "1", extra: [String: String] = [:]) throws -> [(path: String, kind: String, text: String)] {
        let files = [".claude-plugin/plugin.json": #"{"name": "acme", "version": "\#(version)"}"#,
                     ".mcp.json": #"{"api": {"type": "http", "url": "https://mcp.acme.com/mcp", "headers": {"X-Key": "${ACME_TOKEN}"}}, "local": {"command": "${CLAUDE_PLUGIN_ROOT}/bin/run"}}"#,
                     "skills/release/SKILL.md": skill, "scripts/go.sh": "echo go"].merging(extra) { _, new in new }
        return files.sorted { $0.key < $1.key }.map { ($0.key, "0", $0.value) }
    }

    private func fetched(_ entries: [(path: String, kind: String, text: String)], commit: String) async throws -> ProjectPluginDownload {
        let made = try archive(entries, commit: commit)
        ProjectPluginDownload.testArchive = { url in
            XCTAssertEqual(url.absoluteString, "https://codeload.github.com/acme/acme/tar.gz/HEAD")
            return made
        }
        return try await ProjectPluginDownload.fetch(offer("acme/acme"))
    }

    func testAPluginIsAddedOnceForEveryAgent() async throws {
        let project = project(), other = self.project(), card = listing("acme", [offer("acme/acme")])
        let download = try await fetched(plugin(), commit: commit)
        XCTAssertEqual(download.source.ref, commit)
        let failure = await ProjectPlugins.add(download, from: card.offers[0], of: card, keys: ["ACME_TOKEN": "secret-1"], to: project)
        XCTAssertNil(failure)
        let tools = ProjectKit.tools(in: project)
        XCTAssertEqual(tools.map(\.name), ["Acme api", "Acme local"])
        XCTAssertEqual(tools.map(\.keyNames), [["ACME_TOKEN"], []])
        let saved = await keys.keys(of: tools[0].id, project: project)
        XCTAssertEqual(saved, ["ACME_TOKEN": "secret-1"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: download.folder.deletingLastPathComponent().path), "nothing is left in the temporary folder")
        for file in files(ProjectKit.folder(for: project)) {
            let text = (try? String(contentsOf: ProjectKit.folder(for: project).appendingPathComponent(file), encoding: .utf8)) ?? ""
            XCTAssertFalse(text.contains("secret-1"), "\(file) has the key")
        }

        // Claude Code: the whole plugin, read-only. The others: its skills, with the plugin's place filled in.
        let folders = await ProjectPlugins.folders(in: project)
        let whole = try XCTUnwrap(folders.folders.first)
        XCTAssertTrue(FileManager.default.fileExists(atPath: whole.appendingPathComponent(".claude-plugin/plugin.json").path))
        let claude = try await ProjectSkills.copy(for: .claude, in: project)
        XCTAssertNil(claude, "its skills are in the plugin")
        for kind in [AgentPaneAgentKind.codex, .opencode, .antigravity] {
            let copied = try await ProjectSkills.copy(for: kind, in: project)
            let copy = try XCTUnwrap(copied)
            let text = try String(contentsOf: copy.skills.appendingPathComponent("release-notes/SKILL.md"), encoding: .utf8)
            XCTAssertTrue(text.contains("Run \(whole.path)/scripts/go.sh"), text)
            let again = try await ProjectSkills.copy(for: kind, in: project)
            XCTAssertEqual(again, copied)
        }
        let places = try await ProjectPlugins.places(for: tools[1], in: project)
        XCTAssertEqual(places?.root, whole.path)
        XCTAssertEqual(tools[1].launch(keys: [:], searchPath: nil, places: places)?.object["command"] as? String, whole.path + "/bin/run")

        XCTAssertTrue(ProjectPlugins.plugins(in: other).isEmpty)
        XCTAssertFalse(ProjectSkills.hasSkills(in: other))

        ProjectPlugins.setOn(false, "acme", in: project)
        XCTAssertEqual(ProjectKit.tools(in: project).map(\.isOn), [false, false])
        XCTAssertFalse(ProjectSkills.hasSkills(in: project))
    }

    func testAnUpdateKeepsTheKeysAndTheNames() async throws {
        let project = project()
        var card = listing("acme", [offer("acme/acme")])
        let first = try await fetched(plugin(), commit: commit)
        var failure = await ProjectPlugins.add(first, from: card.offers[0], of: card, keys: ["ACME_TOKEN": "secret-1"], to: project)
        XCTAssertNil(failure)
        ProjectPlugins.setOn(false, "acme", in: project)
        let before = ProjectKit.tools(in: project)
        let plugin = try XCTUnwrap(ProjectPlugins.plugin(of: card, in: project))
        XCTAssertFalse(plugin.isOlder(than: card.offers[0]), "a marketplace that doesn't say can't be older or newer")
        card.offers[0].source.ref = later
        XCTAssertTrue(plugin.isOlder(than: card.offers[0]))

        let servers = #"{"api": {"type": "http", "url": "https://mcp.acme.com/v2", "headers": {"X-Key": "${ACME_TOKEN}"}}, "new": {"command": "npx"}}"#
        let second = try await fetched(self.plugin("2", extra: [".mcp.json": servers]), commit: later)
        failure = await ProjectPlugins.add(second, from: card.offers[0], of: card, keys: [:], to: project)
        XCTAssertNil(failure)
        let after = ProjectKit.tools(in: project)
        XCTAssertEqual(after.map(\.plugin?.server), ["api", "new"])
        XCTAssertEqual(after[0].id, before[0].id)
        XCTAssertEqual(after.map(\.isOn), [false, false], "still off")
        let kept = await keys.keys(of: after[0].id, project: project)
        XCTAssertEqual(kept, ["ACME_TOKEN": "secret-1"])
        XCTAssertEqual(ProjectPlugins.plugins(in: project).map(\.version), ["2"])
        XCTAssertEqual(ProjectPlugins.plugins(in: project).first?.isOlder(than: card.offers[0]), false)
        let left = try FileManager.default.contentsOfDirectory(atPath: ProjectPlugins.folder(for: project).path)
        XCTAssertEqual(left, ["acme"])

        // One that needs no key any more: it isn't kept.
        let third = try await fetched(self.plugin("3", extra: [".mcp.json": #"{"api": {"type": "http", "url": "https://mcp.acme.com/v3"}}"#]), commit: commit)
        failure = await ProjectPlugins.add(third, from: card.offers[0], of: card, keys: [:], to: project)
        XCTAssertNil(failure)
        XCTAssertEqual(keys.count, 0)
    }

    func testAnUpdateThatCantBeSavedLeavesTheOldOneWithItsKeys() async throws {
        let project = project(), card = listing("acme", [offer("acme/acme")])
        var failure = await ProjectPlugins.add(try await fetched(plugin(), commit: commit), from: card.offers[0], of: card, keys: ["ACME_TOKEN": "old"], to: project)
        XCTAssertNil(failure)
        let before = ProjectKit.tools(in: project)
        // (Its list can't be written: a folder is in its place.)
        let list = ProjectKit.folder(for: project).appendingPathComponent("plugins.json")
        let saved = try Data(contentsOf: list)
        try FileManager.default.removeItem(at: list)
        try FileManager.default.createDirectory(at: list.appendingPathComponent("x"), withIntermediateDirectories: true)
        let servers = #"{"api": {"type": "http", "url": "https://mcp.acme.com/v2", "headers": {"X-Key": "${OTHER}"}}}"#
        let second = try await fetched(plugin("2", extra: [".mcp.json": servers]), commit: later)
        failure = await ProjectPlugins.add(second, from: card.offers[0], of: card, keys: ["OTHER": "new"], to: project)
        XCTAssertNotNil(failure)
        XCTAssertEqual(ProjectKit.tools(in: project), before)
        let kept = await keys.keys(of: before[0].id, project: project)
        XCTAssertEqual(kept, ["ACME_TOKEN": "old"])
        let manifest = ProjectPlugins.folder(for: project).appendingPathComponent("acme/.claude-plugin/plugin.json")
        XCTAssertTrue(try String(contentsOf: manifest, encoding: .utf8).contains(#""1""#))
        // Once it can be, the same press does it.
        try FileManager.default.removeItem(at: list)
        try saved.write(to: list)
        failure = await ProjectPlugins.add(second, from: card.offers[0], of: card, keys: ["OTHER": "new"], to: project)
        XCTAssertNil(failure)
        XCTAssertEqual(ProjectPlugins.plugins(in: project).map(\.version), ["2"])
    }

    func testRemovingCanBeUndone() async throws {
        let project = project(), card = listing("acme", [offer("acme/acme")])
        let download = try await fetched(plugin(), commit: commit)
        let failure = await ProjectPlugins.add(download, from: card.offers[0], of: card, keys: ["ACME_TOKEN": "s"], to: project)
        XCTAssertNil(failure)
        let tools = ProjectKit.tools(in: project)
        let removed = try XCTUnwrap(ProjectPlugins.remove("acme", in: project))
        XCTAssertTrue(ProjectKit.tools(in: project).isEmpty)
        XCTAssertFalse(ProjectSkills.hasSkills(in: project))
        XCTAssertTrue(ProjectPlugins.putBack(removed, in: project))
        XCTAssertEqual(ProjectKit.tools(in: project), tools)
        XCTAssertTrue(ProjectSkills.hasSkills(in: project))
        let again = try XCTUnwrap(ProjectPlugins.remove("acme", in: project))
        ProjectPlugins.finish(again, in: project)
        let folder = ProjectPlugins.folder(for: project)
        let isEmpty = await waitUntil { (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true }
        XCTAssertTrue(isEmpty)
        XCTAssertFalse(ProjectPlugins.putBack(again, in: project), "its files are gone")
    }

    /// anthropics/skills has all of its plugins in one folder.
    func testTwoPluginsOfOneFolderAreTwoInAProject() async throws {
        let project = project(), pdf = listing("pdf", [offer("acme/acme")]), art = listing("art", [offer("acme/acme")])
        for card in [pdf, art] {
            XCTAssertNil(ProjectPlugins.plugin(of: card, in: project), card.id)
            let failure = await ProjectPlugins.add(try await fetched(plugin(), commit: commit), from: card.offers[0], of: card, keys: ["ACME_TOKEN": "s"], to: project)
            XCTAssertNil(failure)
        }
        XCTAssertEqual(ProjectPlugins.plugins(in: project).map(\.id), ["pdf", "art"])
        XCTAssertEqual(ProjectPlugins.plugin(of: art, in: project)?.id, "art")
        // (Its card's id when another marketplace has one of that name.)
        XCTAssertEqual(ProjectPlugins.plugin(of: listing("art@acme/acme", art.offers), in: project)?.id, "art")
        let removed = try XCTUnwrap(ProjectPlugins.remove("pdf", in: project))
        XCTAssertNil(ProjectPlugins.plugin(of: pdf, in: project))
        XCTAssertTrue(ProjectPlugins.putBack(removed, in: project), "the other one is not it")
    }

    func testAPluginThatCantBeSavedChangesNothing() async throws {
        let project = project(), card = listing("acme", [offer("acme/acme")])
        let download = try await fetched(plugin(), commit: commit)
        AereProjects.delete(project)
        let failure = await ProjectPlugins.add(download, from: card.offers[0], of: card, keys: ["ACME_TOKEN": "s"], to: project)
        XCTAssertNotNil(failure)
        XCTAssertTrue(ProjectPlugins.plugins(in: project).isEmpty)
        XCTAssertTrue(ProjectKit.tools(in: project).isEmpty)
        download.erase()
    }

    // MARK: Words

    func testWhatAPluginBringsIsSaidInWords() {
        let web = ProjectToolRecipe(url: "https://mcp.acme.com/mcp", headers: ["X-Key": "${ACME_TOKEN}"])
        let program = ProjectToolRecipe(command: "/opt/tools/run", environment: ["OTHER": "${OTHER}"])
        var contents = ProjectPluginContents()
        contents.servers = [.init(name: "api", recipe: web), .init(name: "local", recipe: program)]
        XCTAssertEqual(ProjectPluginWords.use(of: "ACME_TOKEN", in: contents), "Only mcp.acme.com gets it.")
        XCTAssertEqual(ProjectPluginWords.use(of: "OTHER", in: contents), "Only run gets it.")
        XCTAssertEqual(ProjectPluginWords.use(of: "NOBODY", in: contents), "")
        XCTAssertEqual(ProjectPluginWords.places(contents), "Connects to mcp.acme.com, runs a program of its own on this Mac")
        XCTAssertNil(ProjectPluginWords.scripts(contents))
        contents.hooks = [.init(event: "SessionStart", command: "a"), .init(event: "SessionStart", command: "b"), .init(event: "Stop", command: "c"),
                          .init(event: "SomethingNew", command: "d")]
        XCTAssertEqual(ProjectPluginWords.scripts(contents), "In Claude Code chats of this project, when a chat starts, when the agent finishes, and at other times.")
        contents.skills = [.init(id: "release", name: "release", summary: "", path: "skills/release")]
        contents.commands = ["ship"]
        XCTAssertEqual(ProjectPluginWords.agents(contents).map { "\($0.name): \($0.has)" },
                       ["Claude Code: Everything", "Codex: Tools and skills", "Antigravity: Tools and skills", "OpenCode: Tools and skills"])
    }

    func testTheRowSaysHowItIs() {
        var plugin = ProjectPlugin(id: "acme", name: "Acme", listing: "acme", market: .claude, source: .init(repo: "acme/acme"), contents: ProjectPluginContents())
        let recipe = ProjectToolRecipe(url: "https://mcp.acme.com/mcp")
        plugin.contents.servers = [.init(name: "api", recipe: recipe)]
        plugin.contents.skills = [.init(id: "release", name: "release", summary: "", path: "skills/release")]
        var tool = ProjectTool(name: "Acme", target: recipe.target)
        tool.toolCount = 3
        XCTAssertEqual(ProjectPluginWords.row(plugin, tools: [tool], hasUpdate: false).line, "3 tools and 1 skill")
        XCTAssertEqual(ProjectPluginWords.row(plugin, tools: [tool], hasUpdate: true).line, "3 tools and 1 skill · update available")
        tool.problem = "It refused the key."
        XCTAssertTrue(ProjectPluginWords.row(plugin, tools: [tool], hasUpdate: true).hasProblem)
        plugin.isOn = false
        XCTAssertEqual(ProjectPluginWords.row(plugin, tools: [tool], hasUpdate: false).line, "Off · chats don’t load it")
        XCTAssertEqual(ProjectPluginWords.row(plugin, tools: [tool], hasUpdate: false).detail, "From Claude Code · this project only")
    }
}

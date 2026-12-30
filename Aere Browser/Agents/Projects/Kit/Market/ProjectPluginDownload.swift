//
//  ProjectPluginDownload.swift
//  Aere Browser
//
//  (Project marketplace, 2026-12-22) A plugin's files, from where its marketplace says they are, in a folder of their own.
//
//  From GitHub over https, as one archive of the very commit the marketplace names (or the newest, where it names none); from
//  Google, as the very zip Antigravity's marketplace names; or from Codex's own copy of its marketplace on this Mac. Nothing
//  is asked for but the public archive: no sign-in, no cookies, and nothing about the person or the project. Nothing in it is run; it is read, shown, and kept only when the
//  person presses Add (`ProjectPlugins`). The last archive stays for the next card (`ProjectPluginArchives`).
//

import AppKit
import CryptoKit
import Foundation

nonisolated struct ProjectPluginDownload: Equatable, Sendable {
    /// The plugin's files, in a temporary folder that goes with `erase()`.
    var folder: URL
    /// What it came from; the commit it really was, when that is known.
    var source: ProjectPluginSource
    var contents: ProjectPluginContents
    /// What its marketplace says it is, for one that doesn't say so itself.
    var manifest: String?

    static let maxArchive = 80 * 1_048_576

    /// (Tests) An archive instead of the one on the web.
    nonisolated(unsafe) static var testArchive: ((URL) throws -> URL)?

    static let session: URLSession = {
        let configuration = URLSessionConfiguration.statelessEphemeral()
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 600
        return URLSession(configuration: configuration)
    }()

    /// Throws, in a sentence. `isWhole`: for the agent itself (`ProjectPluginContents.read`).
    static func fetch(_ offer: ProjectPluginListing.Offer, isWhole: Bool = false) async throws -> ProjectPluginDownload {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("aere-plugin-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let folder = home.appendingPathComponent("plugin", isDirectory: true)
            var source = offer.source
            if source.archive != nil {
                let archive = home.appendingPathComponent("archive.zip"), sum = source.ref
                try await download(source, to: archive)
                try await AgentToolsFiles.offMain {
                    let data = try Data(contentsOf: archive)
                    guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == sum else {
                        throw AgentToolsFailure("Its files aren’t the ones its marketplace describes. Try again later.")
                    }
                    try ProjectPluginArchive.unzip(data, to: folder)
                }
            } else if source.repo == nil {
                let own = URL(fileURLWithPath: source.path, isDirectory: true)
                try await AgentToolsFiles.offMain { try ProjectSkillCopies.copy(own, to: folder, limits: .plugin) }
            } else {
                let archive = home.appendingPathComponent("archive.tar.gz")
                try await download(source, to: archive)
                let path = source.path
                let commit = try await AgentToolsFiles.offMain { try ProjectPluginArchive.unpack(archive, path: path, to: folder) }
                if let commit, ProjectPluginSource(ref: commit).isFixed { source.ref = commit }
            }
            let manifest = offer.manifest, isAntigravity = offer.market == .antigravity
            let contents = try await AgentToolsFiles.offMain {
                // (Throws for a link that leads out of it.)
                _ = try ProjectSkillCopies.entries(of: folder, limits: .plugin)
                let hasOwn = FileManager.default.fileExists(atPath: folder.appendingPathComponent(ProjectPluginContents.manifests[0]).path)
                let entry = hasOwn ? manifest.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } : nil
                if let manifest { try complete(folder, with: manifest) }
                return try ProjectPluginContents.read(folder, isAntigravity: isAntigravity, isWhole: isWhole, entry: entry ?? [:])
            }
            guard !contents.isEmpty || isWhole && !(contents.unusable.isEmpty && contents.apps == nil) else { throw AgentToolsFailure("There is nothing in it that agents can use.") }
            return ProjectPluginDownload(folder: folder, source: source, contents: contents, manifest: manifest)
        } catch {
            try? FileManager.default.removeItem(at: home)
            throw error
        }
    }

    /// A plugin with no manifest of its own is what its marketplace says it is. Several of them may share one folder of skills:
    /// the others' are taken out.
    static func complete(_ folder: URL, with manifest: String) throws {
        let manager = FileManager.default, data = Data(manifest.utf8)
        guard !manager.fileExists(atPath: folder.appendingPathComponent(ProjectPluginContents.manifests[0]).path),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        let file = folder.appendingPathComponent(ProjectPluginContents.manifests[0])
        try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
        let listed = Set((object["skills"] as? [String] ?? []).compactMap { ProjectToolRecipe.path($0, in: folder.path) })
        let shared = folder.appendingPathComponent("skills", isDirectory: true).standardizedFileURL
        guard !listed.isEmpty, !listed.contains(shared.path), listed.contains(where: { $0.hasPrefix(shared.path + "/") }) else { return }
        for name in try manager.contentsOfDirectory(atPath: shared.path) where !listed.contains(shared.path + "/" + name) {
            try manager.removeItem(at: shared.appendingPathComponent(name))
        }
    }

    func erase() { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }

    static func address(_ source: ProjectPluginSource) -> URL? {
        if let archive = source.archive { return URL(string: archive) }
        guard let repo = source.repo else { return nil }
        var parts = URLComponents(string: "https://codeload.github.com")
        parts?.path = "/\(repo)/tar.gz/\(source.ref ?? "HEAD")"
        return parts?.url
    }

    private static func download(_ source: ProjectPluginSource, to file: URL) async throws {
        guard let url = address(source) else { throw AgentToolsFailure("Its marketplace doesn’t say where its files are.") }
        if let testArchive {
            try FileManager.default.copyItem(at: testArchive(url), to: file)
            return
        }
        guard source.repo != nil else { return try await get(url, limit: maxArchive).write(to: file) }
        try await ProjectPluginArchives.shared.copy(url, to: file) { try await get(url, limit: maxArchive) }
    }

    enum Failure: LocalizedError, Equatable {
        case notThere, tooOften, unreachable

        var errorDescription: String? {
            switch self {
            case .notThere: "Its files aren’t where its marketplace says they are."
            case .tooOften: "Its server was asked too often. Try again in a few minutes."
            case .unreachable: "Aere couldn’t download it. Check your connection, then try again."
            }
        }
    }

    /// One capped GET over https. `staysOnHost`: another server it is sent on to is refused. `tries`: how often to ask a server
    /// that says it is busy (GitHub's does at times, for a few seconds). `stopsWhenTooOften`: not when it
    /// says it was asked too often.
    static func get(_ url: URL, limit: Int, staysOnHost: Bool = false, tries: Int = 1, stopsWhenTooOften: Bool = false) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        return try await get(tries: tries, stopsWhenTooOften: stopsWhenTooOften) { await CappedFetcher(limit: limit, host: staysOnHost ? url.host() : nil).run(request, session: session) }
    }

    /// `ask`, until it has an answer. `wait`: before the second time, in milliseconds.
    static func get(tries: Int, stopsWhenTooOften: Bool = false, wait: Int = 400, ask: () async -> FilterListManager.FetchResult) async throws -> Data {
        switch await ask() {
        case .success(let data, _, _): return data
        case .notModified: throw ProjectPluginArchive.broken
        case .failure("too large"): throw ProjectPluginArchive.tooBig
        case .failure(let why) where tries > 1 && (why.hasPrefix("HTTP 5") || why == "HTTP 429" && !stopsWhenTooOften):
            // (A longer rest each time, and not all of them at once.)
            try await Task.sleep(for: .milliseconds(wait * Int.random(in: 70...130) / 100))
            return try await get(tries: tries - 1, stopsWhenTooOften: stopsWhenTooOften, wait: wait * 2, ask: ask)
        case .failure("HTTP 404"): throw Failure.notThere
        case .failure("HTTP 429"): throw Failure.tooOften
        case .failure: throw Failure.unreachable
        }
    }
}

/// The last repository that was downloaded, for the next card from the same one: OpenAI's, with all its plugins, is 31 MB. One
/// file in the temporary folder, for ten minutes at most, and never after Aere quits.
nonisolated final class ProjectPluginArchives: @unchecked Sendable {
    static let shared = ProjectPluginArchives()

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aere-plugin-archive-\(UUID().uuidString)", isDirectory: true)
    private let keptFor: Duration
    private let lock = NSLock()
    private var kept: (address: URL, file: URL)?
    private var end: Task<Void, Never>?
    private var quitObserver: NSObjectProtocol?

    init(keptFor: Duration = .seconds(600)) { self.keptFor = keptFor }

    /// The archive at `address` (a repository and which version of it), as `file`. `get`: when it isn't the one that is kept.
    func copy(_ address: URL, to file: URL, get: () async throws -> Data) async throws {
        // (A copy: another card may put its own in this one's place meanwhile. On this Mac's disk that takes no room.)
        let isHere = lock.withLock { kept?.address == address && (try? FileManager.default.copyItem(at: kept!.file, to: file)) != nil }
        guard !isHere else { return }
        try await get().write(to: file)
        try Task.checkCancellation()
        keep(file, of: address)
    }

    private func keep(_ file: URL, of address: URL) {
        forget()
        lock.withLock {
            let place = folder.appendingPathComponent(UUID().uuidString)
            guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil,
                  (try? FileManager.default.copyItem(at: file, to: place)) != nil else { return }
            kept = (address, place)
            end = Task { [weak self, keptFor] in
                guard (try? await Task.sleep(for: keptFor)) != nil else { return }
                self?.forget()
            }
            if quitObserver == nil {
                quitObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in self?.forget() }
            }
        }
    }

    func forget() {
        lock.withLock {
            end?.cancel()
            end = nil
            kept = nil
            try? FileManager.default.removeItem(at: folder)
        }
    }
}

//
//  AgentAdapterCopies.swift
//
//  (2026-12-25) The copies Aere keeps of what Claude Code's chats run: `claude-agent-acp`, which brings a Claude Code of its own. That
//  Claude Code decides which models a chat can pick (unless the person's own is newer, `AgentOwnClaudeCode`), so a copy left behind hides the
//  new ones. Shared by the Mac app and `aere` for Linux.
//
//      <Aere's agents folder>/Claude Code/<version>/node_modules/.bin/claude-agent-acp
//
//  Each version has a folder of its own: a new one is put beside the one that runs, never over it, and counts only once it is whole.
//  A chat keeps the copy it started with. Older ones go when Aere starts the next time, before any chat does.
//

import Foundation

nonisolated public struct AgentAdapterCopies: Sendable {
    public static let package = "@agentclientprotocol/claude-agent-acp"
    /// The version Aere has checked. Moving it also moves the copies that are there. Look at its `engines.node` too.
    public static let version = "0.119.2"
    /// (AG-6) npm takes nothing published after this. It moves with `version`.
    public static let reviewed = "2026-12-23T00:00:00Z"
    public static let program = "claude-agent-acp"

    /// Aere's agents folder.
    public let root: URL
    public init(root: URL) { self.root = root }

    private var folder: URL { root.appendingPathComponent("Claude Code", isDirectory: true) }
    /// Until beta 51 there was one copy, installed together with the other agents'.
    private var early: URL { root.appendingPathComponent("node_modules", isDirectory: true) }

    private static func program(in modules: URL) -> String? {
        let path = modules.appendingPathComponent(".bin/\(program)").path
        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }

    /// Where the person's own Claude Code opens its first chat (`AgentOwnClaudeCode`).
    static let firstLook = ".first-look"

    private var versions: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.first?.isNumber == true }
    }

    /// The copy new chats run: the checked version, else the newest there is.
    public var current: (program: String, version: String)? {
        let own = versions.sorted { $0 == Self.version || ($1 != Self.version && Self.isOlder($1, than: $0)) }
        for version in own {
            if let program = Self.program(in: folder.appendingPathComponent("\(version)/node_modules", isDirectory: true)) { return (program, version) }
        }
        guard let program = Self.program(in: early) else { return nil }
        let about = (try? Data(contentsOf: early.appendingPathComponent("\(Self.package)/package.json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        return (program, about?["version"] as? String ?? "0")
    }

    /// The version of the Claude Code in `current`.
    public var claudeVersion: String? {
        guard let current else { return nil }
        let modules = URL(fileURLWithPath: current.program).deletingLastPathComponent().deletingLastPathComponent()
        let about = (try? Data(contentsOf: modules.appendingPathComponent("@anthropic-ai/claude-agent-sdk/package.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        return about?["claudeCodeVersion"] as? String
    }

    /// There is a copy, and it is older than the checked version.
    public var isBehind: Bool { current.map { Self.isOlder($0.version, than: Self.version) } ?? false }

    /// "0.99.0" is older than "0.119.2".
    public static func isOlder(_ version: String, than other: String) -> Bool {
        func numbers(_ text: String) -> [Int] { text.prefix { $0 != "-" }.split(separator: ".").map { Int($0) ?? 0 } }
        return numbers(version).lexicographicallyPrecedes(numbers(other))
    }

    // MARK: Another one

    /// A new folder to install into. Hidden from `current` until `keep`.
    public func staging() throws -> URL {
        let new = folder.appendingPathComponent(".new-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
        return new
    }

    /// npm's downloads, 200 MB a version. Kept only until the copy is whole, so that a second try needn't start over.
    private var cache: URL { folder.appendingPathComponent(".npm-cache", isDirectory: true) }

    /// What npm is given to install the checked version into `staging`.
    public func npmArguments(into staging: URL) -> [String] {
        ["install", "--prefix", staging.path, "--cache", cache.path, "--ignore-scripts", "--no-audit", "--no-fund", "--loglevel=error",
         "--before=\(Self.reviewed)", "\(Self.package)@\(Self.version)"]
    }

    /// Asks Claude Code itself for its version. npm calls an install a success even when the part with Claude Code didn't arrive.
    public static let checkArguments = ["--cli", "--version"]
    public static func program(inStaging staging: URL) -> String? { program(in: staging.appendingPathComponent("node_modules", isDirectory: true)) }

    /// `staging` becomes the copy new chats run. Returns its program.
    public func keep(_ staging: URL) throws -> String {
        let files = FileManager.default, place = folder.appendingPathComponent(Self.version, isDirectory: true)
        let aside = folder.appendingPathComponent(".old-\(UUID().uuidString)", isDirectory: true)
        let isThere = files.fileExists(atPath: place.path)
        if isThere { try files.moveItem(at: place, to: aside) }
        do {
            try files.moveItem(at: staging, to: place)
        } catch {
            if isThere { try? files.moveItem(at: aside, to: place) }
            throw error
        }
        try? files.removeItem(at: cache)
        guard let program = Self.program(in: place.appendingPathComponent("node_modules", isDirectory: true)) else { throw CocoaError(.fileNoSuchFile) }
        return program
    }

    // MARK: Older ones

    /// What `current` has replaced. Only before the first chat starts: a running one still needs its own.
    public func leftovers() -> [URL] {
        let all = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0 != Self.firstLook }.map { folder.appendingPathComponent($0, isDirectory: true) }
        guard let current else { return all }
        var old = all.filter { !current.program.hasPrefix($0.path + "/") }
        guard !current.program.hasPrefix(early.path + "/") else { return old }
        // The early copy shares its folder with other agents. npm's own notes go too, or the next agent installed there brings it back.
        let notes = root.appendingPathComponent("package.json")
        if Self.program(in: early) != nil || Self.packages(in: notes)?[Self.package] != nil {
            let names = Self.packages(in: notes).map { Set($0.keys) }
            if names == [Self.package] {
                old += [early, notes, root.appendingPathComponent(".npm-cache", isDirectory: true)]
            } else {
                old += [Self.package, "@anthropic-ai", ".bin/\(Self.program)", ".package-lock.json"].map { early.appendingPathComponent($0) }
            }
            old.append(root.appendingPathComponent("package-lock.json"))
        }
        return old
    }

    /// Deletes `leftovers`.
    public func delete(_ leftovers: [URL]) {
        let isShared = leftovers.contains { $0.path == early.appendingPathComponent(Self.package).path }
        for old in leftovers { try? FileManager.default.removeItem(at: old) }
        let notes = root.appendingPathComponent("package.json")
        guard isShared, var packages = Self.packages(in: notes),
              packages.removeValue(forKey: Self.package) != nil,
              var about = (try? Data(contentsOf: notes)).flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) else { return }
        about["dependencies"] = packages
        try? JSONSerialization.data(withJSONObject: about, options: .prettyPrinted).write(to: notes, options: .atomic)
    }

    private static func packages(in notes: URL) -> [String: String]? {
        let about = (try? Data(contentsOf: notes)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        return about?["dependencies"] as? [String: String]
    }
}

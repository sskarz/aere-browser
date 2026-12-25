//
//  AgentFolderFinder.swift
//  Aere Browser
//
//  (2026-12-25) The folders of this Mac with some words in their name, for the search in a new chat's folder menu: asked of
//  Spotlight, which knows them already, so nothing is walked through and no folder is opened. Beside its answer stand the folders
//  Aere has seen itself (`known`): Spotlight can leave out what is in Documents (hand check of beta 51).
//

import Foundation

@MainActor
final class AgentFolderFinder {
    static let maxFound = 6
    /// Tests: answers instead of Spotlight.
    static var testFolders: ((String) -> [URL])?

    private var query: NSMetadataQuery?
    private var observer: NSObjectProtocol?
    private var wait: Task<Void, Never>?

    /// Calls `found` once with the folders whose name has `words` in it (one letter is too little to go by).
    func find(_ words: String, _ found: @escaping ([URL]) -> Void) {
        stop()
        guard words.count > 1 else { return found([]) }
        if let answer = Self.testFolders { return found(answer(words)) }
        wait = Task { [weak self] in
            // (While the person types on, nothing is asked.)
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self else { return }
            self.ask(words, found)
        }
    }

    func stop() {
        wait?.cancel()
        wait = nil
        query?.stop()
        query = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    private func ask(_ words: String, _ found: @escaping ([URL]) -> Void) {
        let query = NSMetadataQuery()
        query.predicate = NSPredicate(format: "%K == 'public.folder' AND %K CONTAINS[cd] %@", NSMetadataItemContentTypeKey,
                                      NSMetadataItemFSNameKey, words)
        query.searchScopes = [NSMetadataQueryUserHomeScope]
        self.query = query
        observer = NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: query, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let query = self.query else { return }
                query.disableUpdates()
                // (A short word can be in thousands of names.)
                let paths = (0..<min(query.resultCount, 2_000)).compactMap {
                    (query.result(at: $0) as? NSMetadataItem)?.value(forAttribute: NSMetadataItemPathKey) as? String
                }
                self.stop()
                found(Self.best(paths, for: words, home: NSHomeDirectory()).map { URL(fileURLWithPath: $0, isDirectory: true) })
            }
        }
        query.start()
    }

    /// Of `folders` and the folders they are in: those with `words` in their name that are still there. Nothing in them is read,
    /// so macOS has nothing to ask the person about.
    nonisolated static func known(_ folders: [URL], for words: String, home: String) -> [String] {
        guard !words.isEmpty else { return [] }
        var seen: Set<String> = [], found: [String] = []
        func look(at path: String) {
            let name = (path as NSString).lastPathComponent
            guard name.range(of: words, options: [.caseInsensitive, .diacriticInsensitive]) != nil, AgentWorkplaceMemory.isFolder(path) else { return }
            let real = real(path, home: home)
            if !found.contains(real) { found.append(real) }
        }
        let workedIn = folders.map(\.standardizedFileURL.path).filter { $0.hasPrefix(home + "/") && seen.insert($0).inserted }
        // (One worked in may be in iCloud Drive, which is in the Library, or be called "build".)
        for path in workedIn where !path.contains("/.") { look(at: path) }
        for folder in workedIn {
            var path = (folder as NSString).deletingLastPathComponent
            while path.hasPrefix(home + "/"), seen.insert(path).inserted {
                if isTheirs(path, home: home) { look(at: path) }
                path = (path as NSString).deletingLastPathComponent
            }
        }
        return found
    }

    /// The path as the disk has it, which Spotlight answers with: its capitals, and no symlinks.
    nonisolated static func real(_ path: String, home: String) -> String {
        let values = try? URL(fileURLWithPath: path, isDirectory: true).resourceValues(forKeys: [.canonicalPathKey])
        guard let real = values?.canonicalPath, real.hasPrefix(home + "/") else { return path }
        return real
    }

    /// `known` and what Spotlight answered, each folder once.
    nonisolated static func joined(_ known: [String], _ others: [String], for words: String, home: String) -> [String] {
        best(known + others.filter { !known.contains($0) }, known: Set(known), for: words, home: home)
    }

    /// In the home folder, and not what programs keep for themselves.
    nonisolated private static func isTheirs(_ path: String, home: String) -> Bool {
        guard path.hasPrefix(home + "/") else { return false }
        let hidden: Set<String> = ["Library", "node_modules", "DerivedData", "Pods", "venv", "__pycache__", "build", "dist"]
        let parts = path.dropFirst(home.count).split(separator: "/").map(String.init)
        return !parts.contains { $0.hasPrefix(".") || $0.hasSuffix(".app") || hidden.contains($0) }
    }

    /// The likeliest first: the nearest folder with exactly that name, then the least deep down, where a name that starts with
    /// the words counts as one folder deeper than the name itself, and one that only has them as two. (Play-test: six "Aere"
    /// far down hid "aere-worktrees" in the home folder.) Not what programs keep for themselves.
    nonisolated static func best(_ paths: [String], known: Set<String> = [], for words: String, home: String) -> [String] {
        func rank(_ path: String) -> (Int, Int) {
            let name = (path as NSString).lastPathComponent
            let same = name.compare(words, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            let starts = name.range(of: words, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil
            let distance = same ? 0 : starts ? 1 : 2
            return (path.split(separator: "/").count + distance, distance)
        }
        let ranked: [(path: String, rank: (Int, Int))] = paths.filter { known.contains($0) || isTheirs($0, home: home) }.map { ($0, rank($0)) }
        let sorted = ranked.sorted { a, b in
            a.rank != b.rank ? a.rank < b.rank : a.path.localizedStandardCompare(b.path) == .orderedAscending
        }
        // (Typing more can't bring an exact name back: it always has a place.)
        let exact = sorted.first { $0.rank.1 == 0 }.map { [$0.path] } ?? []
        return Array((exact + sorted.map(\.path).filter { !exact.contains($0) }).prefix(maxFound))
    }
}

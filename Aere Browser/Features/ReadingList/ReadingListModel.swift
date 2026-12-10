//
//  ReadingListModel.swift
//  Aere Browser
//
//  (2026-12-10 round 2) The Reading List's plain values and its saved copies on disk:
//
//    • `ReadingListRecord`: one row of `reading_list` (schema v25): the page's address (credentials removed, fragment
//      and query kept as the page showed them), a one-line title, an excerpt of its reader text, when it was added,
//      when it was read (nil = unread) and the saved copy's path relative to the storage root (nil = no copy).
//    • `ReadingListText`: the rules for those values (address, title, excerpt, what counts as "the same page").
//    • `ReadingListArchiveStore`: the saved copies, `<storage root>/ReadingList/<profile id>/<item id>.webarchive`
//      (folders 0700, files 0600). A copy larger than the per-item cap is never written; after every write the
//      whole folder is kept under the total cap by dropping the oldest copies first (their rows then say "No saved
//      copy"). All file work runs on one serial queue, off the main actor.
//

import Foundation

nonisolated struct ReadingListRecord: Sendable, Equatable, Identifiable {
    var id: UUID
    var profileID: UUID
    var url: String
    var title: String
    var excerpt: String
    var addedAt: Date
    var readAt: Date?
    /// Relative to the storage root ("ReadingList/<profile>/<id>.webarchive"); nil = no saved copy.
    var archivePath: String?

    var isUnread: Bool { readAt == nil }
    var pageURL: URL? { URL(string: url) }
    var host: String { pageURL?.host() ?? "" }
}

nonisolated enum ReadingListText {
    /// Characters of reader text kept as the excerpt.
    static let excerptLength = 200
    /// Longest address the list keeps (a page can have an address of megabytes).
    static let maxAddressLength = 8_192

    /// The address to keep for a page: http(s) only, user name and password removed, everything else as shown.
    static func storableURL(_ url: URL?) -> URL? {
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host() != nil else { return nil }
        var result = url
        if url.user != nil || url.password != nil, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            parts.user = nil
            parts.password = nil
            result = parts.url ?? url
        }
        guard result.absoluteString.count <= maxAddressLength else { return nil }
        return result
    }

    /// Two addresses show the same page when they match without their fragments.
    static func samePage(_ a: URL?, _ b: URL?) -> Bool {
        guard let a, let b else { return false }
        return withoutFragment(a) == withoutFragment(b)
    }

    static func withoutFragment(_ url: URL) -> String {
        var text = url.absoluteString
        if let hash = text.firstIndex(of: "#") { text = String(text[..<hash]) }
        return text
    }

    /// One line, at most 300 characters; the host when the page has no title.
    static func title(_ title: String, url: URL) -> String {
        let line = PageText.singleLine(title)
        return line.isEmpty ? (url.host() ?? url.absoluteString) : line
    }

    /// The first `excerptLength` characters of the reader text after its title line, cut at a word, one line.
    static func excerpt(from text: String?, title: String) -> String {
        guard let text else { return "" }
        var lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if let first = lines.first, PageText.singleLine(first) == title { lines.removeFirst() }
        let joined = PageText.singleLine(lines.joined(separator: " "), limit: excerptLength + 40)
        guard joined.count > excerptLength else { return joined }
        var cut = String(joined.prefix(excerptLength))
        if let space = cut.lastIndex(of: " "), cut.distance(from: cut.startIndex, to: space) > excerptLength / 2 {
            cut = String(cut[..<space])
        }
        return cut + "…"
    }
}

/// The saved copies. `nonisolated` and `Sendable`: everything runs on its queue.
nonisolated final class ReadingListArchiveStore: @unchecked Sendable {
    static let folderName = "ReadingList"
    static let fileExtension = "webarchive"

    let storageRoot: URL
    let root: URL
    private let queue = DispatchQueue(label: "com.sanskarthapa.AereBrowser.readingList", qos: .utility)

    init(storageRoot: URL) {
        self.storageRoot = storageRoot
        root = storageRoot.appendingPathComponent(Self.folderName, isDirectory: true)
    }

    func folder(profileID: UUID) -> URL {
        root.appendingPathComponent(profileID.uuidString, isDirectory: true)
    }

    func fileURL(profileID: UUID, id: UUID) -> URL {
        folder(profileID: profileID).appendingPathComponent("\(id.uuidString).\(Self.fileExtension)", isDirectory: false)
    }

    /// What `reading_list.archive_path` stores for a copy.
    static func relativePath(profileID: UUID, id: UUID) -> String {
        "\(folderName)/\(profileID.uuidString)/\(id.uuidString).\(fileExtension)"
    }

    /// The file a stored path names, only if it is exactly the shape `relativePath` makes (a path from the database
    /// is data: it never leaves the folder).
    func fileURL(forRelativePath path: String) -> URL? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts[0] == Self.folderName, let profile = UUID(uuidString: parts[1]),
              parts[2].hasSuffix(".\(Self.fileExtension)"),
              let id = UUID(uuidString: String(parts[2].dropLast(Self.fileExtension.count + 1))) else { return nil }
        return fileURL(profileID: profile, id: id)
    }

    /// The outcome of a write: whether the copy was kept, and which other copies the total cap dropped.
    struct WriteResult: Sendable {
        var kept: Bool
        var dropped: [UUID]
    }

    /// Writes a copy (refused when bigger than `maxItemBytes`), then drops the oldest copies until the folder is
    /// within `maxTotalBytes` (never the new one unless it alone is over the cap).
    func write(_ data: Data, profileID: UUID, id: UUID, maxItemBytes: Int, maxTotalBytes: Int) async -> WriteResult {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard !data.isEmpty, data.count <= maxItemBytes else {
                    try? FileManager.default.removeItem(at: fileURL(profileID: profileID, id: id))
                    return continuation.resume(returning: WriteResult(kept: false, dropped: []))
                }
                let privateFolder: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
                let file = fileURL(profileID: profileID, id: id)
                guard (try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: privateFolder)) != nil,
                      (try? FileManager.default.createDirectory(at: folder(profileID: profileID), withIntermediateDirectories: true,
                                                                attributes: privateFolder)) != nil,
                      (try? data.write(to: file, options: .atomic)) != nil else {
                    return continuation.resume(returning: WriteResult(kept: false, dropped: []))
                }
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
                let dropped = prune(maxTotalBytes: maxTotalBytes, keeping: id)
                continuation.resume(returning: WriteResult(kept: !dropped.contains(id), dropped: dropped.filter { $0 != id }))
            }
        }
    }

    /// Every copy on disk: (profile, id, bytes, date written).
    private func allCopies() -> [(profile: UUID, id: UUID, bytes: Int, date: Date, url: URL)] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        var copies: [(UUID, UUID, Int, Date, URL)] = []
        let profiles = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        for folder in profiles {
            guard let profile = UUID(uuidString: folder.lastPathComponent) else { continue }
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
            for file in files where file.pathExtension == Self.fileExtension {
                guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                      let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
                copies.append((profile, id, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast, file))
            }
        }
        return copies.map { (profile: $0.0, id: $0.1, bytes: $0.2, date: $0.3, url: $0.4) }
    }

    /// Drops the oldest copies (the newest `keeping` last) until the total fits. Returns the dropped ids.
    private func prune(maxTotalBytes: Int, keeping: UUID) -> [UUID] {
        let copies = allCopies()
        var total = copies.reduce(0) { $0 + $1.bytes }
        guard total > maxTotalBytes else { return [] }
        let order = copies.filter { $0.id != keeping }.sorted { $0.date < $1.date } + copies.filter { $0.id == keeping }
        var dropped: [UUID] = []
        for copy in order where total > maxTotalBytes {
            try? FileManager.default.removeItem(at: copy.url)
            total -= copy.bytes
            dropped.append(copy.id)
        }
        return dropped
    }

    /// The copy's bytes (nil when it is missing or bigger than `maxBytes`).
    func read(profileID: UUID, id: UUID, maxBytes: Int) async -> Data? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                let file = fileURL(profileID: profileID, id: id)
                let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                guard size > 0, size <= maxBytes else { return continuation.resume(returning: nil) }
                continuation.resume(returning: try? Data(contentsOf: file))
            }
        }
    }

    /// Which of these items have their copy on disk.
    func existing(_ items: [(profile: UUID, id: UUID)]) async -> Set<UUID> {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                var found = Set<UUID>()
                for item in items where FileManager.default.fileExists(atPath: fileURL(profileID: item.profile, id: item.id).path) {
                    found.insert(item.id)
                }
                continuation.resume(returning: found)
            }
        }
    }

    func delete(profileID: UUID, id: UUID) {
        queue.async { [self] in try? FileManager.default.removeItem(at: fileURL(profileID: profileID, id: id)) }
    }

    /// A deleted profile's folder.
    func removeProfile(_ profileID: UUID) {
        queue.async { [self] in try? FileManager.default.removeItem(at: folder(profileID: profileID)) }
    }

    /// Folders of profiles that no longer exist (a profile deleted while nothing watched it).
    func removeFolders(notIn profiles: Set<UUID>) {
        queue.async { [self] in
            let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            for folder in folders {
                guard let id = UUID(uuidString: folder.lastPathComponent), !profiles.contains(id) else { continue }
                try? FileManager.default.removeItem(at: folder)
            }
        }
    }

    /// Removes copies no row names (`keeping` = every item with a copy), except those written after `date`.
    func removeUnlisted(keeping ids: Set<UUID>, olderThan date: Date) {
        queue.async { [self] in
            for copy in allCopies() where !ids.contains(copy.id) && copy.date < date {
                try? FileManager.default.removeItem(at: copy.url)
            }
        }
    }

    /// Waits for every queued file operation (tests).
    func drain() { queue.sync {} }
}

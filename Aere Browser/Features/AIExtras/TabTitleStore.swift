//
//  TabTitleStore.swift
//  Aere Browser
//
//  (AI extras, Tidy Tab Titles) Where shortened titles and the names people gave their tabs live between launches: one JSON
//  file per profile, `<storage root>/TabTitles/<profile uuid>.json`, mapping a sidebar item's id to its `TabTitleOverride`
//  (the short title and the page title it was made from, or the name). No schema change, nothing in SQLite. Folder 0700, files 0600, written atomically
//  OFF the main actor by a serial queue, debounced (0.4 s); read off the main actor too. A file that is missing reads as
//  empty. So does one that is unreadable, over 4 MB, or not the expected shape, but it is copied to `<uuid>.unreadable` before
//  anything replaces it, and sync asks iCloud for the names (#2412). Incognito never has a file.
//

import Foundation

nonisolated enum TabTitleFile {
    static let folderName = "TabTitles"
    static let maxFileBytes = 4 * 1024 * 1024
    static let maxEntries = 5000

    struct Entry: Codable, Equatable, Sendable {
        var title: String
        var source: String
        /// True for a name the person gave; left out of the file otherwise.
        var named: Bool?
    }

    private struct Document: Codable {
        var version = 1
        var titles: [String: Entry] = [:]
    }

    static func folder(root: URL) -> URL { root.appendingPathComponent(folderName, isDirectory: true) }

    static func url(root: URL, profile: UUID) -> URL {
        folder(root: root).appendingPathComponent("\(profile.uuidString.lowercased()).json", isDirectory: false)
    }

    /// Persisted recovery state for a profile whose title file couldn't be read, including every explicit clear and
    /// replacement rename made while Sync was off or still catching up (so clear-then-rename never resurrects a stale
    /// JSON entry after a crash or failed write).
    struct LostState: Codable, Equatable, Sendable {
        var cleared: [String] = []
        var renamed: [String: String]? = nil
    }

    static func lostMarkerURL(root: URL, profile: UUID) -> URL {
        folder(root: root).appendingPathComponent("\(profile.uuidString.lowercased()).lost", isDirectory: false)
    }

    /// Whether a previous load saw an unreadable title file and Sync hasn't durably recovered it yet.
    static func hasLostNames(root: URL, profile: UUID) -> Bool {
        FileManager.default.fileExists(atPath: lostMarkerURL(root: root, profile: profile).path)
    }

    /// Loads the persisted lost-name recovery state for `profile` (legacy empty marker files decode with no changes).
    static func loadLostState(root: URL, profile: UUID) -> (isLost: Bool, cleared: Set<UUID>, renamed: [UUID: String]) {
        let marker = lostMarkerURL(root: root, profile: profile)
        guard FileManager.default.fileExists(atPath: marker.path) else { return (false, [], [:]) }
        guard let data = try? Data(contentsOf: marker), !data.isEmpty,
              let state = try? JSONDecoder().decode(LostState.self, from: data) else {
            return (true, [], [:])
        }
        let cleared = Set(state.cleared.compactMap(UUID.init(uuidString:)))
        var renamed: [UUID: String] = [:]
        for (key, rawName) in state.renamed ?? [:] {
            guard key.utf8.count == 36, let id = UUID(uuidString: key), !cleared.contains(id) else { continue }
            let entry = Entry(title: rawName, source: "", named: true)
            guard isUsable(entry) else { continue }
            renamed[id] = rawName
        }
        return (true, cleared, renamed)
    }

    static func markLostNames(root: URL, profile: UUID, cleared: Set<UUID> = [], renamed: [UUID: String] = [:]) {
        let marker = lostMarkerURL(root: root, profile: profile)
        let manager = FileManager.default
        if let attributes = try? manager.attributesOfItem(atPath: folder(root: root).path),
           (attributes[.type] as? FileAttributeType) == .typeSymbolicLink { return }
        try? manager.createDirectory(at: folder(root: root), withIntermediateDirectories: true,
                                     attributes: [.posixPermissions: 0o700])
        var encodedRenamed: [String: String]? = nil
        if !renamed.isEmpty {
            var dict: [String: String] = [:]
            for (id, name) in renamed where !cleared.contains(id) { dict[id.uuidString.lowercased()] = name }
            if !dict.isEmpty { encodedRenamed = dict }
        }
        let state = LostState(cleared: cleared.map { $0.uuidString.lowercased() }.sorted(), renamed: encodedRenamed)
        let data = (try? JSONEncoder().encode(state)) ?? Data()
        try? data.write(to: marker, options: .atomic)
        try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: marker.path)
    }

    static func clearLostNames(root: URL, profile: UUID) {
        try? FileManager.default.removeItem(at: lostMarkerURL(root: root, profile: profile))
    }

    /// The saved entries of one profile (empty when there is no usable file).
    static func read(root: URL, profile: UUID) -> [UUID: Entry] { load(root: root, profile: profile).entries }

    /// `isUnreadable`: there is a file, and what it says is lost.
    static func load(root: URL, profile: UUID) -> (entries: [UUID: Entry], isUnreadable: Bool) {
        let file = url(root: root, profile: profile)
        if let entries = entries(in: file) { return (entries, false) }
        guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return ([:], false) }
        let copy = file.deletingPathExtension().appendingPathExtension("unreadable")
        if !FileManager.default.fileExists(atPath: copy.path) { try? FileManager.default.copyItem(at: file, to: copy) }
        let existing = loadLostState(root: root, profile: profile)
        markLostNames(root: root, profile: profile, cleared: existing.cleared, renamed: existing.renamed)
        return ([:], true)
    }

    private static func entries(in file: URL) -> [UUID: Entry]? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              (attributes[.type] as? FileAttributeType) == .typeRegular,
              let size = (attributes[.size] as? NSNumber)?.intValue, size <= maxFileBytes,
              let data = try? Data(contentsOf: file),
              let document = try? JSONDecoder().decode(Document.self, from: data), document.version == 1 else { return nil }
        var result: [UUID: Entry] = [:]
        for (key, entry) in document.titles where result.count < maxEntries {
            guard key.utf8.count == 36, let id = UUID(uuidString: key), isUsable(entry) else { continue }
            result[id] = entry
        }
        return result
    }

    /// Longest title or source a saved entry may hold (a page title longer than that is never matched).
    static let maxTextLength = 2000

    /// What the person typed for a tab, cleaned. Page titles are long and Rename starts from one, so the limit is far above a
    /// Space's or a folder's, and a longer name is cut, never refused.
    static func tabName(_ typed: String) -> String {
        var name = Workspace.cleanedName(String(Workspace.cleanedName(typed).prefix(maxNameLength)))
        while name.utf16.count > maxTextLength { name = Workspace.cleanedName(String(name.dropLast())) }
        return name
    }

    static let maxNameLength = 300

    /// A saved entry is only used when it is a one-line, bounded title (a hand-edited or damaged file can't put control or
    /// direction characters or megabytes into the sidebar).
    static func isUsable(_ entry: Entry) -> Bool {
        guard !entry.title.isEmpty, entry.title.utf16.count <= maxTextLength, entry.source.utf16.count <= maxTextLength else { return false }
        // A name was cleaned when it was typed (it may hold a joined emoji): anything else came from elsewhere.
        if entry.named == true { return entry.title == Workspace.cleanedName(entry.title) }
        return !entry.title.unicodeScalars.contains { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned: return true
            default: return false
            }
        }
    }

    /// Writes `entries` (an empty set removes the file). Returns true only when the on-disk state matches `entries`.
    @discardableResult
    static func write(root: URL, profile: UUID, entries: [UUID: Entry]) -> Bool {
        let file = url(root: root, profile: profile)
        let manager = FileManager.default
        guard !entries.isEmpty else {
            guard manager.fileExists(atPath: file.path) else { return true }
            do {
                try manager.removeItem(at: file)
                return true
            } catch {
                return false
            }
        }
        // A folder that is a link (planted by something else) is never written through.
        if let attributes = try? manager.attributesOfItem(atPath: folder(root: root).path),
           (attributes[.type] as? FileAttributeType) == .typeSymbolicLink { return false }
        do {
            try manager.createDirectory(at: folder(root: root), withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
            var document = Document()
            for (id, entry) in entries.prefix(maxEntries) { document.titles[id.uuidString.lowercased()] = entry }
            let data = try JSONEncoder().encode(document)
            guard data.count <= maxFileBytes else { return false }
            try data.write(to: file, options: .atomic)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            return true
        } catch {
            // A title that doesn't persist is shown for this launch only; callers keep recovery markers intact.
            return false
        }
    }

    /// Profile ids that have a title file or a recovery/backup marker file.
    static func profilesWithFiles(root: URL) -> [UUID] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder(root: root).path)) ?? []
        var ids = Set<UUID>()
        for name in names {
            for ext in [".json", ".unreadable", ".lost"] where name.hasSuffix(ext) {
                if let id = UUID(uuidString: String(name.dropLast(ext.count))) { ids.insert(id) }
            }
        }
        return Array(ids)
    }

    static func remove(root: URL, profile: UUID) {
        let file = url(root: root, profile: profile)
        try? FileManager.default.removeItem(at: file)
        try? FileManager.default.removeItem(at: file.deletingPathExtension().appendingPathExtension("unreadable"))
        clearLostNames(root: root, profile: profile)
    }
}

/// The serial queue every read and write goes through (so a write never races the next read of the same file).
nonisolated enum TabTitleIO {
    static let queue = DispatchQueue(label: "aere.tabTitles.io", qos: .utility)
}

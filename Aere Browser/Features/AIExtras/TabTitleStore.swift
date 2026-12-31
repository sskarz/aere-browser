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

    static func lostMarkerURL(root: URL, profile: UUID) -> URL {
        folder(root: root).appendingPathComponent("\(profile.uuidString.lowercased()).lost", isDirectory: false)
    }

    /// Whether a previous load saw an unreadable title file and Sync hasn't finished restoring it yet.
    static func hasLostNames(root: URL, profile: UUID) -> Bool {
        FileManager.default.fileExists(atPath: lostMarkerURL(root: root, profile: profile).path)
    }

    static func markLostNames(root: URL, profile: UUID) {
        let marker = lostMarkerURL(root: root, profile: profile)
        let manager = FileManager.default
        if let attributes = try? manager.attributesOfItem(atPath: folder(root: root).path),
           (attributes[.type] as? FileAttributeType) == .typeSymbolicLink { return }
        try? manager.createDirectory(at: folder(root: root), withIntermediateDirectories: true,
                                     attributes: [.posixPermissions: 0o700])
        try? Data().write(to: marker, options: .atomic)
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
        markLostNames(root: root, profile: profile)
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

    /// Writes `entries` (an empty set removes the file).
    static func write(root: URL, profile: UUID, entries: [UUID: Entry]) {
        let file = url(root: root, profile: profile)
        let manager = FileManager.default
        guard !entries.isEmpty else {
            try? manager.removeItem(at: file)
            return
        }
        // A folder that is a link (planted by something else) is never written through.
        if let attributes = try? manager.attributesOfItem(atPath: folder(root: root).path),
           (attributes[.type] as? FileAttributeType) == .typeSymbolicLink { return }
        do {
            try manager.createDirectory(at: folder(root: root), withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
            var document = Document()
            for (id, entry) in entries.prefix(maxEntries) { document.titles[id.uuidString.lowercased()] = entry }
            let data = try JSONEncoder().encode(document)
            guard data.count <= maxFileBytes else { return }
            try data.write(to: file, options: .atomic)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {
            // A title that doesn't persist is shown for this launch only; nothing to tell the user.
        }
    }

    /// Profile ids that have a file.
    static func profilesWithFiles(root: URL) -> [UUID] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder(root: root).path)) ?? []
        return names.compactMap { name in
            name.hasSuffix(".json") ? UUID(uuidString: String(name.dropLast(5))) : nil
        }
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

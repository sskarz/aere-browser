//
//  CaptureStore.swift
//  Aere Browser
//
//  (M14 Capture) Every capture made in a normal window is also kept, so a Library can list them later:
//
//    <storage root>/Captures/<profile id>/<capture id>.png    the picture
//    <storage root>/Captures/<profile id>/<capture id>.json   where it came from and when (`CaptureRecord`)
//
//  Nothing here touches SQLite (no schema). Captures made in incognito windows are never given to the store. Each
//  profile keeps at most `maxCount` captures and `maxBytes` of files: after every save the oldest go first. A profile's
//  folder is removed with the profile. All file work runs on one serial queue, so a write enqueued before a read, a
//  prune or a delete is always done first. The API is `nonisolated` and `Sendable`: the Library reads it from
//  anywhere.
//
//  The sidecar is data, not trusted: it is decoded with a strict shape, ids are UUIDs (a name from a file is never
//  used as a path), the title is one line, and the page address has had its credentials removed before it is written.
//

import Foundation

/// What the sidecar says about one capture.
nonisolated struct CaptureRecord: Codable, Sendable, Equatable, Identifiable {
    var id: UUID
    var profileID: UUID
    /// The page's address with any user name and password removed (nil for a page without one).
    var sourceURL: String?
    /// One line, at most `CaptureStore.maxTitleLength` characters.
    var title: String
    var date: Date
    var pixelWidth: Int
    var pixelHeight: Int
    var kind: CaptureKind
    /// Size of the PNG file.
    var byteCount: Int
}

nonisolated final class CaptureStore: @unchecked Sendable {
    let root: URL
    private let queue = DispatchQueue(label: "com.sanskarthapa.AereBrowser.captures", qos: .utility)
    private var limits: (count: Int, bytes: Int)
    /// (#800) Per profile: how many captures and picture bytes the folder held after the last full scan plus the saves
    /// since. Touched only on the queue. A save that leaves both inside the caps can't make the prune remove anything,
    /// so it skips the scan (listing the folder and decoding every sidecar took ~10 ms per save at 1,000 captures).
    /// Unknown (never scanned, or a delete / profile removal since) means the next save scans once.
    private var tracked: [UUID: (count: Int, bytes: Int)] = [:]

    /// The folder name under the storage root.
    static let folderName = "Captures"
    /// Newest captures kept per profile.
    static let defaultMaxCount = 200
    /// File bytes kept per profile (pictures only).
    static let defaultMaxBytes = 500 * 1_024 * 1_024
    static let maxTitleLength = 200

    init(root: URL, maxCount: Int = CaptureStore.defaultMaxCount, maxBytes: Int = CaptureStore.defaultMaxBytes) {
        self.root = root
        limits = (max(1, maxCount), max(1, maxBytes))
    }

    convenience init(storageRoot: URL, maxCount: Int = CaptureStore.defaultMaxCount,
                     maxBytes: Int = CaptureStore.defaultMaxBytes) {
        self.init(root: storageRoot.appendingPathComponent(Self.folderName, isDirectory: true), maxCount: maxCount,
                  maxBytes: maxBytes)
    }

    /// Tests: smaller caps.
    func setLimits(maxCount: Int, maxBytes: Int) {
        queue.sync { limits = (max(1, maxCount), max(1, maxBytes)) }
    }

    /// A page address that fits a sidecar and a clip card: one over `maxAddressLength` characters (a page can have an
    /// address of megabytes) keeps its scheme, host and path, or just its origin if the path is long too.
    static let maxAddressLength = 2_048
    static func bounded(_ url: URL) -> URL {
        guard url.absoluteString.count > maxAddressLength else { return url }
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        parts.query = nil
        parts.fragment = nil
        if let short = parts.url, short.absoluteString.count <= maxAddressLength { return short }
        parts.path = "/"
        return parts.url.flatMap { $0.absoluteString.count <= maxAddressLength ? $0 : nil }
            ?? URL(string: "\(parts.scheme ?? "https")://")!
    }

    // MARK: Paths

    func folder(profileID: UUID) -> URL {
        root.appendingPathComponent(profileID.uuidString, isDirectory: true)
    }

    /// The picture's file (it may not exist).
    func fileURL(profileID: UUID, id: UUID) -> URL {
        folder(profileID: profileID).appendingPathComponent("\(id.uuidString).png", isDirectory: false)
    }

    private func sidecarURL(profileID: UUID, id: UUID) -> URL {
        folder(profileID: profileID).appendingPathComponent("\(id.uuidString).json", isDirectory: false)
    }

    // MARK: Writing

    /// Keeps a capture: the PNG and its sidecar are written (atomically, picture first), then the profile is pruned
    /// to its caps. Returns the record at once; the files follow on the queue. `sourceURL` must already be free of
    /// credentials (`URLCopier.shareable`).
    @discardableResult
    func save(png: Data, profileID: UUID, sourceURL: String?, title: String, pixelWidth: Int, pixelHeight: Int,
              kind: CaptureKind, date: Date = Date(), id: UUID = UUID()) -> CaptureRecord {
        let record = CaptureRecord(id: id, profileID: profileID, sourceURL: sourceURL,
                                   title: PageText.singleLine(title, limit: Self.maxTitleLength), date: date,
                                   pixelWidth: pixelWidth, pixelHeight: pixelHeight, kind: kind, byteCount: png.count)
        queue.async { [self] in
            let folder = folder(profileID: profileID)
            // (QA) Pictures of pages are private to the person: folders 0700, files 0600.
            let privateFolder: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: privateFolder)
            guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: privateFolder)) != nil,
                  (try? png.write(to: fileURL(profileID: profileID, id: id), options: .atomic)) != nil else { return }
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL(profileID: profileID, id: id).path)
            guard writeSidecar(record) else {
                // No sidecar, no capture: the picture alone can't be listed.
                try? FileManager.default.removeItem(at: fileURL(profileID: profileID, id: id))
                return
            }
            if var known = tracked[profileID] {
                known.count += 1
                known.bytes += png.count
                tracked[profileID] = known
                // Over a cap by the running total (which can only be too high after an outside delete, never too low
                // for what this store wrote): the full scan decides what goes and re-reads the real totals.
                if known.count > limits.count || known.bytes > limits.bytes { pruneNow(profileID: profileID) }
            } else {
                pruneNow(profileID: profileID)
            }
        }
        return record
    }

    /// (Managing things) Gives a capture another name. One that was deleted stays deleted.
    func rename(profileID: UUID, id: UUID, to title: String) {
        queue.async { [self] in
            guard var record = listNow(profileID: profileID).first(where: { $0.id == id }) else { return }
            record.title = PageText.singleLine(title, limit: Self.maxTitleLength)
            writeSidecar(record)
        }
    }

    /// On the queue.
    @discardableResult
    private func writeSidecar(_ record: CaptureRecord) -> Bool {
        let file = sidecarURL(profileID: record.profileID, id: record.id)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        guard let sidecar = try? encoder.encode(record), (try? sidecar.write(to: file, options: .atomic)) != nil else { return false }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return true
    }

    // MARK: Reading (the Library's API)

    /// A profile's captures, newest first.
    func list(profileID: UUID) -> [CaptureRecord] {
        queue.sync { listNow(profileID: profileID) }
    }

    /// One capture's record (nil when it isn't there).
    func record(profileID: UUID, id: UUID) -> CaptureRecord? {
        queue.sync { listNow(profileID: profileID).first { $0.id == id } }
    }

    /// Deletes one capture (picture and sidecar).
    func delete(profileID: UUID, id: UUID) {
        queue.async { [self] in
            try? FileManager.default.removeItem(at: fileURL(profileID: profileID, id: id))
            try? FileManager.default.removeItem(at: sidecarURL(profileID: profileID, id: id))
            tracked[profileID] = nil
        }
    }

    /// A profile was deleted: its captures go.
    func removeProfile(_ profileID: UUID) {
        let folder = folder(profileID: profileID)
        queue.async { [self] in
            try? FileManager.default.removeItem(at: folder)
            tracked[profileID] = nil
        }
    }

    /// Waits for every enqueued write and delete (tests, and anything that reads the folder directly).
    func drain() { queue.sync {} }

    // MARK: Internals (on the queue)

    private func listNow(profileID: UUID) -> [CaptureRecord] {
        let folder = folder(profileID: profileID)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        var records: [CaptureRecord] = []
        for name in names where name.hasSuffix(".json") {
            // Only names this store writes are read: a UUID and ".json".
            guard let id = UUID(uuidString: String(name.dropLast(5))), id.uuidString == String(name.dropLast(5)).uppercased(),
                  let data = try? Data(contentsOf: folder.appendingPathComponent(name, isDirectory: false)),
                  var record = try? decoder.decode(CaptureRecord.self, from: data),
                  record.id == id, record.profileID == profileID else { continue }
            let file = fileURL(profileID: profileID, id: id)
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
                  let size = attributes[.size] as? Int else { continue }
            record.byteCount = size
            record.title = PageText.singleLine(record.title, limit: Self.maxTitleLength)
            records.append(record)
        }
        return records.sorted { $0.date != $1.date ? $0.date > $1.date : $0.id.uuidString < $1.id.uuidString }
    }

    private func pruneNow(profileID: UUID) {
        let records = listNow(profileID: profileID)
        var kept = 0, bytes = 0
        for record in records {
            // Newest first: a capture stays while it is inside both caps (the newest always stays).
            if kept == 0 || (kept < limits.count && bytes + record.byteCount <= limits.bytes) {
                kept += 1
                bytes += record.byteCount
            } else {
                try? FileManager.default.removeItem(at: fileURL(profileID: profileID, id: record.id))
                try? FileManager.default.removeItem(at: sidecarURL(profileID: profileID, id: record.id))
            }
        }
        // Pictures whose sidecar is gone (a crash between the two writes) are junk.
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder(profileID: profileID).path)) ?? []
        let known = Set(records.map { "\($0.id.uuidString).png" })
        for name in names where name.hasSuffix(".png") && !known.contains(name) {
            try? FileManager.default.removeItem(at: folder(profileID: profileID).appendingPathComponent(name, isDirectory: false))
        }
        tracked[profileID] = (kept, bytes)
    }
}

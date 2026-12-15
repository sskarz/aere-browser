//
//  AereArtifacts.swift
//  Aere Browser
//
//  (Agent experience PR C, 2026-12-15) Artifacts: a finished thing an agent made for the person to look at and keep (a
//  page, a doc, a diagram or an image). A snapshot stored by Aere, separate from any repo, versioned on every change and
//  listed per project (or, made in a chat outside projects, per profile). Any chat makes one with Aere's MCP tools
//  (`ArtifactMCPTools`), with any harness. Only the person deletes one.
//
//  Rows live in AereStore (schema v32, AereStore+Artifacts.swift); bytes on disk (`ArtifactFiles`). Version numbers are
//  given out on the main actor in call order, so two agents updating at once both land (v4, v5).
//

import Foundation

/// One artifact.
struct AereArtifact: Equatable, Identifiable, Sendable {
    var id: UUID
    var profileID: UUID
    /// nil: made in a chat outside projects.
    var projectID: UUID?
    /// The making chat's `projectKey`.
    var chatKey: UUID
    /// a1, a2… per project (per profile outside projects).
    var number: Int
    var title: String
    var kind: ArtifactKind
    var summary: String
    /// "coordinator", "t3" or "chat".
    var madeBy: String
    /// `AgentPaneAgentKind` raw value.
    var madeByAgent: String
    var latestVersion: Int
    var thumbnail: Data?
    var createdAt: Date
    var updatedAt: Date

    /// "a4".
    var handle: String { "a\(number)" }

    /// `aere://artifact/<project-or-chats>/<id>`: the address of its tab.
    var tabURL: URL {
        URL(string: "aere://artifact/\(projectID?.uuidString.lowercased() ?? "chats")/\(id.uuidString.lowercased())")!
    }

    var record: ArtifactRecord {
        ArtifactRecord(id: id, profileID: profileID, projectID: projectID, chatKey: chatKey, number: number, title: title,
                       kind: kind.rawValue, summary: summary, madeBy: madeBy, madeByAgent: madeByAgent,
                       latestVersion: latestVersion, thumbnail: thumbnail, createdAt: createdAt, updatedAt: updatedAt)
    }

    init(record: ArtifactRecord) {
        id = record.id
        profileID = record.profileID
        projectID = record.projectID
        chatKey = record.chatKey
        number = record.number
        title = record.title
        kind = ArtifactKind(rawValue: record.kind) ?? .page
        summary = record.summary
        madeBy = record.madeBy
        madeByAgent = record.madeByAgent
        latestVersion = record.latestVersion
        thumbnail = record.thumbnail
        createdAt = record.createdAt
        updatedAt = record.updatedAt
    }

    init(id: UUID, profileID: UUID, projectID: UUID?, chatKey: UUID, number: Int, title: String, kind: ArtifactKind,
         summary: String, madeBy: String, madeByAgent: String, at now: Date) {
        self.id = id
        self.profileID = profileID
        self.projectID = projectID
        self.chatKey = chatKey
        self.number = number
        self.title = title
        self.kind = kind
        self.summary = summary
        self.madeBy = madeBy
        self.madeByAgent = madeByAgent
        latestVersion = 1
        createdAt = now
        updatedAt = now
    }
}

/// One version of an artifact.
struct AereArtifactVersion: Equatable, Sendable {
    var artifactID: UUID
    var version: Int
    var madeBy: String
    var madeByAgent: String
    var note: String
    var entry: String
    var bytes: Int
    var sha256: String
    var createdAt: Date

    var record: ArtifactVersionRecord {
        ArtifactVersionRecord(artifactID: artifactID, version: version, madeBy: madeBy, madeByAgent: madeByAgent, note: note,
                              entry: entry, bytes: bytes, sha256: sha256, createdAt: createdAt)
    }

    init(record: ArtifactVersionRecord) {
        artifactID = record.artifactID
        version = record.version
        madeBy = record.madeBy
        madeByAgent = record.madeByAgent
        note = record.note
        entry = record.entry
        bytes = record.bytes
        sha256 = record.sha256
        createdAt = record.createdAt
    }

    init(artifactID: UUID, version: Int, madeBy: String, madeByAgent: String, note: String, payload: ArtifactPayload, at now: Date) {
        self.artifactID = artifactID
        self.version = version
        self.madeBy = madeBy
        self.madeByAgent = madeByAgent
        self.note = note
        entry = payload.entry
        bytes = payload.bytes
        sha256 = payload.sha256
        createdAt = now
    }
}

/// Who is making a change (the calling chat, as the tools see it).
struct ArtifactMaker: Sendable {
    var profileID: UUID
    var projectID: UUID?
    var chatKey: UUID
    /// "coordinator", "t3" or "chat".
    var label: String
    var agent: String
}

@MainActor
enum AereArtifacts {
    /// Posted on every change (object: the artifact's id, or nil for many).
    static let changed = Notification.Name("AereArtifactsChanged")

    private(set) static var all: [UUID: AereArtifact] = [:]
    private(set) static var versions: [UUID: [AereArtifactVersion]] = [:]
    private static weak var store: AereStore?
    /// The store's artifacts have been read (an address opened before that waits; after it, a missing one was deleted).
    private(set) static var isLoaded = false
    /// (Tests) Where the files go instead of the launch's storage folder.
    static var storageOverride: URL?
    /// Version numbers handed out to a write still running (so two updates at once get v4 and v5).
    private static var reserved: [UUID: Int] = [:]
    /// Artifact numbers handed out to a create still running.
    private static var reservedNumbers: [String: Int] = [:]
    /// When each artifact got its recent versions (10 a minute at most).
    private static var recent: [UUID: [Date]] = [:]
    /// Hidden during a project delete's Undo (PR B): listed nowhere, deleted for good later.
    static var hidden = Set<UUID>()

    static var storage: URL { storageOverride ?? AereAppController.shared.launchOptions.isolatedStorageRoot }

    // MARK: Reading

    static func artifact(_ id: UUID?) -> AereArtifact? { id.flatMap { all[$0] }.flatMap { hidden.contains($0.id) ? nil : $0 } }

    /// A project's artifacts, newest change first (`projectID` nil: the profile's chats outside projects).
    static func list(projectID: UUID?, profileID: UUID) -> [AereArtifact] {
        all.values.filter { $0.profileID == profileID && $0.projectID == projectID && !hidden.contains($0.id) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    /// Every artifact of a profile (Library › Artifacts), newest change first.
    static func list(profileID: UUID) -> [AereArtifact] {
        all.values.filter { $0.profileID == profileID && !hidden.contains($0.id) }.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// The artifact named "a4" (or "A4", "4") in a project, or among a profile's chats outside projects.
    static func artifact(named name: String, projectID: UUID?, profileID: UUID) -> AereArtifact? {
        let digits = name.trimmingCharacters(in: .whitespaces).lowercased().drop { $0 == "a" }
        guard let number = Int(digits) else { return nil }
        return list(projectID: projectID, profileID: profileID).first { $0.number == number }
    }

    static func versions(of id: UUID) -> [AereArtifactVersion] { versions[id] ?? [] }

    static func version(_ number: Int, of id: UUID) -> AereArtifactVersion? { versions[id]?.first { $0.version == number } }

    /// The bytes all of a profile's kept versions take.
    static func usedBytes(profileID: UUID) -> Int64 {
        let ids = Set(all.values.filter { $0.profileID == profileID }.map(\.id))
        return versions.filter { ids.contains($0.key) }.values.reduce(Int64(0)) { sum, list in sum + list.reduce(Int64(0)) { $0 + Int64($1.bytes) } }
    }

    /// The bytes one artifact's kept versions take.
    static func bytes(of id: UUID) -> Int { versions(of: id).reduce(0) { $0 + $1.bytes } }

    // MARK: Making and changing

    /// Saves a new artifact as version 1.
    static func create(title: String, kind: ArtifactKind, summary: String, payload: ArtifactPayload,
                       by maker: ArtifactMaker) async throws -> AereArtifact {
        try ArtifactFiles.check(payload)
        let scope = scopeKey(maker.projectID, maker.profileID)
        let existing = list(projectID: maker.projectID, profileID: maker.profileID)
        if maker.projectID != nil, existing.count >= ArtifactLimits.perProject {
            throw ArtifactRefusal("This project already has \(ArtifactLimits.perProject) artifacts, the most it can hold. Update one instead.")
        }
        guard usedBytes(profileID: maker.profileID) + Int64(payload.bytes) <= ArtifactLimits.profileBytes else {
            throw ArtifactRefusal("Aere’s artifact storage is full (2 GB). Ask the person to delete some artifacts.")
        }
        let taken = existing.map(\.number).max() ?? 0
        let hiddenMax = all.values.filter { scopeKey($0.projectID, $0.profileID) == scope }.map(\.number).max() ?? 0
        let number = max(taken, hiddenMax, reservedNumbers[scope] ?? 0) + 1
        reservedNumbers[scope] = number
        defer { if reservedNumbers[scope] == number { reservedNumbers[scope] = nil } }
        let now = Date()
        var artifact = AereArtifact(id: UUID(), profileID: maker.profileID, projectID: maker.projectID, chatKey: maker.chatKey,
                                    number: number, title: cleanTitle(title), kind: kind,
                                    summary: clip(summary, ArtifactLimits.summaryCharacters), madeBy: maker.label,
                                    madeByAgent: maker.agent, at: now)
        let version = AereArtifactVersion(artifactID: artifact.id, version: 1, madeBy: maker.label, madeByAgent: maker.agent,
                                          note: "", payload: payload, at: now)
        let storage = storage
        let id = artifact.id
        try await Task.detached(priority: .userInitiated) { try ArtifactFiles.write(payload, artifactID: id, version: 1, storage: storage) }.value
        artifact.updatedAt = Date()
        all[artifact.id] = artifact
        versions[artifact.id] = [version]
        recent[artifact.id] = [now]
        store?.saveArtifact(artifact.record)
        store?.saveArtifactVersion(version.record)
        post(artifact.id)
        return artifact
    }

    enum UpdateResult: Sendable {
        case saved(AereArtifact, version: Int)
        /// Same content as the latest: no new version.
        case unchanged(AereArtifact)
    }

    /// A new version with `payload` (nil: only the title or summary changes, which makes no new version).
    static func update(_ id: UUID, payload: ArtifactPayload?, note: String, title: String?, summary: String?,
                       by maker: ArtifactMaker) async throws -> UpdateResult {
        guard var artifact = artifact(id) else { throw ArtifactRefusal("That artifact was deleted by the person.") }
        if let title { artifact.title = cleanTitle(title) }
        if let summary { artifact.summary = clip(summary, ArtifactLimits.summaryCharacters) }
        guard let payload else {
            artifact.updatedAt = Date()
            all[id] = artifact
            store?.saveArtifact(artifact.record)
            post(id)
            return .unchanged(artifact)
        }
        try ArtifactFiles.check(payload)
        if let latest = version(artifact.latestVersion, of: id), latest.sha256 == payload.sha256, reserved[id] == nil {
            if title != nil || summary != nil {
                all[id] = artifact
                store?.saveArtifact(artifact.record)
                post(id)
            }
            return .unchanged(artifact)
        }
        let now = Date()
        let lastMinute = (recent[id] ?? []).filter { now.timeIntervalSince($0) < 60 }
        guard lastMinute.count < ArtifactLimits.versionsPerMinute else {
            throw ArtifactRefusal("\(artifact.handle) already got \(ArtifactLimits.versionsPerMinute) versions this minute. Wait a minute, and put the changes in one update.")
        }
        guard usedBytes(profileID: artifact.profileID) + Int64(payload.bytes) <= ArtifactLimits.profileBytes else {
            throw ArtifactRefusal("Aere’s artifact storage is full (2 GB). Ask the person to delete some artifacts.")
        }
        recent[id] = lastMinute + [now]
        let number = max(artifact.latestVersion, reserved[id] ?? 0) + 1
        reserved[id] = number
        defer { if reserved[id] == number { reserved[id] = nil } }
        let storage = storage
        try await Task.detached(priority: .userInitiated) { try ArtifactFiles.write(payload, artifactID: id, version: number, storage: storage) }.value
        // The person may have deleted it meanwhile.
        guard var current = all[id] else {
            ArtifactFiles.remove(id, storage: storage)
            throw ArtifactRefusal("That artifact was deleted by the person.")
        }
        let version = AereArtifactVersion(artifactID: id, version: number, madeBy: maker.label, madeByAgent: maker.agent,
                                          note: clip(note, ArtifactLimits.noteCharacters), payload: payload, at: now)
        current.title = artifact.title
        current.summary = artifact.summary
        current.latestVersion = max(current.latestVersion, number)
        current.updatedAt = Date()
        current.thumbnail = nil  // made again for the new version (ArtifactThumbnailer)
        all[id] = current
        versions[id, default: []].append(version)
        versions[id]?.sort { $0.version < $1.version }
        store?.saveArtifact(current.record)
        store?.saveArtifactVersion(version.record)
        prune(id)
        post(id)
        return .saved(current, version: number)
    }

    /// Keeps at most `ArtifactLimits.versionsKept` versions: the oldest go first, v1 always stays.
    private static func prune(_ id: UUID) {
        guard var list = versions[id], list.count > ArtifactLimits.versionsKept else { return }
        let storage = storage
        while list.count > ArtifactLimits.versionsKept, let index = list.firstIndex(where: { $0.version != 1 }) {
            let gone = list.remove(at: index)
            store?.deleteArtifactVersion(artifactID: id, version: gone.version)
            Task.detached(priority: .utility) { ArtifactFiles.removeVersion(id, version: gone.version, storage: storage) }
        }
        versions[id] = list
    }

    /// (The person) "Make this the latest": copies an old version forward as a new one.
    static func makeLatest(_ id: UUID, version: Int, by maker: ArtifactMaker) async throws -> UpdateResult {
        guard let old = self.version(version, of: id) else { throw ArtifactRefusal("That version isn't kept any more.") }
        let storage = storage
        let payload = try await Task.detached { try ArtifactFiles.payload(of: id, version: version, entry: old.entry, storage: storage) }.value
        return try await update(id, payload: payload, note: "Back to v\(version)", title: nil, summary: nil, by: maker)
    }

    /// (The person) Renames it; no new version.
    static func rename(_ id: UUID, to title: String) {
        guard var artifact = all[id] else { return }
        artifact.title = cleanTitle(title)
        all[id] = artifact
        store?.saveArtifact(artifact.record)
        post(id)
    }

    static func setThumbnail(_ id: UUID, png: Data?) {
        guard var artifact = all[id] else { return }
        artifact.thumbnail = png
        all[id] = artifact
        store?.setArtifactThumbnail(id: id, png: png)
        post(id)
    }

    /// (The person only; agents can't.) Removes it, its versions, comments and files.
    static func delete(_ id: UUID) {
        guard all[id] != nil else { return }
        all[id] = nil
        versions[id] = nil
        recent[id] = nil
        hidden.remove(id)
        store?.deleteArtifact(id: id)
        let storage = storage
        Task.detached(priority: .utility) { ArtifactFiles.remove(id, storage: storage) }
        post(id)
    }

    /// (Project delete, PR B) Every artifact of a project.
    static func deleteAll(inProject projectID: UUID) {
        for artifact in all.values where artifact.projectID == projectID { delete(artifact.id) }
    }

    // MARK: Loading

    /// Reads the artifacts of `workspace`'s store (once per store) and sweeps half-written versions a crash left.
    static func load(for workspace: Workspace) {
        guard !workspace.isIncognito, let store = workspace.store, store !== self.store else { return }
        all = [:]
        versions = [:]
        isLoaded = false
        self.store = store
        ArtifactThumbnailer.start()
        let storage = storage
        Task.detached(priority: .utility) { ArtifactFiles.sweepIncoming(storage: storage) }
        Task { @MainActor in
            for record in await store.artifacts() where all[record.id] == nil { all[record.id] = AereArtifact(record: record) }
            for record in await store.artifactVersions() where all[record.artifactID] != nil {
                // (Made while the store was being read: already here.)
                guard versions[record.artifactID]?.contains(where: { $0.version == record.version }) != true else { continue }
                versions[record.artifactID, default: []].append(AereArtifactVersion(record: record))
            }
            isLoaded = true
            post(nil)
        }
    }

    static func resetForTests() {
        all = [:]
        versions = [:]
        reserved = [:]
        reservedNumbers = [:]
        recent = [:]
        hidden = []
        store = nil
        isLoaded = false
    }

    // MARK: Helpers

    private static func scopeKey(_ projectID: UUID?, _ profileID: UUID) -> String {
        projectID?.uuidString ?? "chats-" + profileID.uuidString
    }

    static func cleanTitle(_ title: String) -> String {
        let line = title.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        return line.isEmpty ? "Untitled" : String(line.prefix(ArtifactLimits.titleCharacters))
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        String(text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ").prefix(limit))
    }

    private static func post(_ id: UUID?) {
        NotificationCenter.default.post(name: changed, object: id)
        ProjectSpaces.changed()
    }
}

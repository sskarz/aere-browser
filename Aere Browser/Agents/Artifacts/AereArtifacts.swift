//
//  AereArtifacts.swift
//  Aere Browser
//
//  (Agent experience PR C, 2026-12-15) Artifacts: a finished thing an agent made for the person to look at and keep (a
//  page, a doc, a diagram or an image). A snapshot stored by Aere, separate from any repo, versioned on every change and
//  listed per project (or, made in a chat outside projects, per profile). Any chat makes one with Aere's MCP tools
//  (`ArtifactMCPTools`), with any harness. Only the person deletes one.
//
//  Rows live in AereStore (schema v32, AereStore+Artifacts.swift); bytes on disk (`ArtifactFiles`). The changes to
//  one artifact run one after another in call order, so two agents updating at once both land (v4, v5).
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
    /// Optional lineage recorded when created via `create_artifact(based_on: ...)`.
    var basedOnArtifactID: UUID? = nil
    var basedOnVersion: Int? = nil
    /// Pinned as a living foundation (sorted first in shelf & `list_artifacts`).
    var pinned: Bool = false

    /// "a4".
    var handle: String { "a\(number)" }

    /// `aere://artifact/<project-or-chats>/<id>`: the address of its tab.
    var tabURL: URL {
        URL(string: "aere://artifact/\(projectID?.uuidString.lowercased() ?? "chats")/\(id.uuidString.lowercased())")!
    }

    var record: ArtifactRecord {
        ArtifactRecord(id: id, profileID: profileID, projectID: projectID, chatKey: chatKey, number: number, title: title,
                       kind: kind.rawValue, summary: summary, madeBy: madeBy, madeByAgent: madeByAgent,
                       latestVersion: latestVersion, thumbnail: thumbnail, createdAt: createdAt, updatedAt: updatedAt,
                       basedOnArtifactID: basedOnArtifactID, basedOnVersion: basedOnVersion, pinned: pinned)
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
        basedOnArtifactID = record.basedOnArtifactID
        basedOnVersion = record.basedOnVersion
        pinned = record.pinned
    }

    init(id: UUID, profileID: UUID, projectID: UUID?, chatKey: UUID, number: Int, title: String, kind: ArtifactKind,
         summary: String, madeBy: String, madeByAgent: String, at now: Date,
         basedOnArtifactID: UUID? = nil, basedOnVersion: Int? = nil, pinned: Bool = false) {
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
        self.basedOnArtifactID = basedOnArtifactID
        self.basedOnVersion = basedOnVersion
        self.pinned = pinned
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

    init(artifactID: UUID, version: Int, madeBy: String, madeByAgent: String, note: String, payload: ArtifactPayload,
         sha256: String, at now: Date) {
        self.artifactID = artifactID
        self.version = version
        self.madeBy = madeBy
        self.madeByAgent = madeByAgent
        self.note = note
        entry = payload.entry
        bytes = payload.bytes
        self.sha256 = sha256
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
    /// The chats outside projects that this one carries on from (`EarlierChats`): what they made is its own too.
    var earlierChats: Set<UUID> = []

    func owns(_ artifact: AereArtifact) -> Bool { artifact.chatKey == chatKey || earlierChats.contains(artifact.chatKey) }
}

@MainActor
enum AereArtifacts {
    /// Posted on every change (object: the artifact's id, or nil for many).
    static let changed = Notification.Name("AereArtifactsChanged")
    /// (userInfo of `changed`) The view the change came from: it shows it already.
    static let originKey = "origin"

    private(set) static var all: [UUID: AereArtifact] = [:]
    private(set) static var versions: [UUID: [AereArtifactVersion]] = [:]
    private static weak var store: AereStore?
    /// (PR D) The store the comments' rows go to too.
    static var openStore: AereStore? { store }
    /// (Tests) Where the files go instead of the launch's storage folder.
    static var storageOverride: URL?
    /// The changes to one artifact run one after another, in call order (`serially`): each sees what the one before made,
    /// so two updates at once become v4 and v5 and an edit never starts from a version that is being replaced.
    private static var turns: [UUID: (number: Int, done: Task<Void, Never>)] = [:]
    private static var turnCount = 0
    /// Creates still being written per scope, and the bytes of creates and updates per profile: they count against the limits.
    private static var creating: [String: Int] = [:]
    private static var creatingBytes: [UUID: Int64] = [:]
    /// Projects deleted while Aere runs: a create still being written for one saves nothing.
    private static var deletedProjects = Set<UUID>()
    /// Profiles deleted while Aere runs (the same).
    private static var deletedProfiles = Set<UUID>()
    /// Artifacts deleted while Aere runs.
    private static var deleted = Set<UUID>()
    /// The store's rows are in `all` (until then an artifact that isn't there may only not be read yet).
    private(set) static var isLoaded = false
    private static var loading: Task<Void, Never>?
    /// How many more times a launch read that failed is tried (a second apart).
    private static let readRetries = 3
    /// Saved while no store was open: written to the one that opens next.
    private static var unsaved = Set<UUID>()
    /// When each artifact got its recent versions (10 a minute at most).
    private static var recent: [UUID: [Date]] = [:]
    /// The same for saves that went into the version there was (a design drawn frame by frame; an agent's only).
    private static var recentJoins: [UUID: [Date]] = [:]
    /// When each chat made its recent artifacts (`ArtifactLimits.createsPerMinute` at most).
    private static var recentCreates: [UUID: [Date]] = [:]
    /// Deleted, with Undo still offered: listed nowhere, gone for good later.
    static var hidden = Set<UUID>()

    /// Hidden itself, or with its project (whose delete may still be undone).
    private static func isHidden(_ artifact: AereArtifact) -> Bool {
        hidden.contains(artifact.id) || artifact.projectID.map(AereProjects.hidden.contains) ?? false
    }

    static var storage: URL { storageOverride ?? AereAppController.shared.launchOptions.isolatedStorageRoot }

    // MARK: Reading

    static func artifact(_ id: UUID?) -> AereArtifact? { id.flatMap { all[$0] }.flatMap { isHidden($0) ? nil : $0 } }

    /// The artifact was there and isn't any more (the person deleted it, or is about to: the Undo still runs).
    static func isGone(_ id: UUID) -> Bool { all[id].map(isHidden) ?? (isLoaded || deleted.contains(id)) }

    /// A project's artifacts, pinned first then newest change first (`projectID` nil: the profile's chats outside projects).
    static func list(projectID: UUID?, profileID: UUID) -> [AereArtifact] {
        all.values.filter { $0.profileID == profileID && $0.projectID == projectID && !isHidden($0) }
            .sorted { a, b in a.pinned != b.pinned ? a.pinned : a.updatedAt > b.updatedAt }
    }

    /// Every artifact of a profile (Library › Artifacts), newest change first.
    static func list(profileID: UUID) -> [AereArtifact] {
        all.values.filter { $0.profileID == profileID && !isHidden($0) }.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// The artifact named "a4" (or "A4", "4") in a project, or among a profile's chats outside projects.
    static func artifact(named name: String, projectID: UUID?, profileID: UUID) -> AereArtifact? {
        let digits = name.trimmingCharacters(in: .whitespaces).lowercased().drop { $0 == "a" }
        guard let number = Int(digits) else { return nil }
        return list(projectID: projectID, profileID: profileID).first { $0.number == number }
    }

    // Numbers are never used again (a4 stays the one the person deleted): the highest given out per scope is kept.
    private static let numbersKey = "aere.artifacts.lastNumbers"

    /// The highest number an artifact of the scope ever got.
    static func lastNumber(projectID: UUID?, profileID: UUID) -> Int {
        let scope = scopeKey(projectID, profileID)
        let kept = (AereSettings.shared.defaults.dictionary(forKey: numbersKey)?[scope] as? Int) ?? 0
        return all.values.filter { scopeKey($0.projectID, $0.profileID) == scope }.reduce(kept) { max($0, $1.number) }
    }

    private static func setLastNumber(_ number: Int?, scope: String) {
        var map = AereSettings.shared.defaults.dictionary(forKey: numbersKey) ?? [:]
        map[scope] = number
        AereSettings.shared.defaults.set(map, forKey: numbersKey)
    }

    /// "a4" when `name` is an artifact the scope once had and the person deleted.
    static func deletedHandle(_ name: String, projectID: UUID?, profileID: UUID) -> String? {
        let digits = name.trimmingCharacters(in: .whitespaces).lowercased().drop { $0 == "a" }
        guard let number = Int(digits), number > 0, number <= lastNumber(projectID: projectID, profileID: profileID),
              artifact(named: name, projectID: projectID, profileID: profileID) == nil else { return nil }
        return "a\(number)"
    }

    static func versions(of id: UUID) -> [AereArtifactVersion] { versions[id] ?? [] }

    static func version(_ number: Int, of id: UUID) -> AereArtifactVersion? { versions[id]?.first { $0.version == number } }

    /// Concise lineage label for artifacts created with `based_on`, e.g. `"based on a13 v2"`.
    static func lineage(of artifact: AereArtifact) -> String? {
        guard let baseID = artifact.basedOnArtifactID else { return nil }
        let baseHandle = self.artifact(baseID)?.handle ?? "deleted artifact"
        if let ver = artifact.basedOnVersion { return "based on \(baseHandle) v\(ver)" }
        return "based on \(baseHandle)"
    }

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
                       by maker: ArtifactMaker, id: UUID = UUID(),
                       basedOn: (artifactID: UUID, version: Int)? = nil,
                       note: String = "") async throws -> AereArtifact {
        try ArtifactFiles.check(payload)
        await waitUntilLoaded()
        if let why = sourceRefusal(basedOn, maker: maker, kind: kind) { throw ArtifactRefusal(why) }
        let scope = scopeKey(maker.projectID, maker.profileID)
        let size = Int64(payload.bytes)
        if all.values.filter({ scopeKey($0.projectID, $0.profileID) == scope }).count + (creating[scope] ?? 0) >= ArtifactLimits.perProject {
            let full = maker.projectID != nil ? "This project already has \(ArtifactLimits.perProject) artifacts, the most it can hold."
                : "The chats outside projects already have \(ArtifactLimits.perProject) artifacts, the most they can hold."
            throw ArtifactRefusal(full + " Update one instead, or ask the person to delete some.")
        }
        try checkStorage(adding: size, profileID: maker.profileID)
        if !maker.agent.isEmpty {  // (not the person's Duplicate)
            let asked = Date()
            let lastMinute = (recentCreates[maker.chatKey] ?? []).filter { asked.timeIntervalSince($0) < 60 }
            guard lastMinute.count < ArtifactLimits.createsPerMinute else {
                throw ArtifactRefusal("This chat already made \(ArtifactLimits.createsPerMinute) artifacts this minute. Wait a minute, and put things that belong together in one artifact.")
            }
            recentCreates[maker.chatKey] = lastMinute + [asked]
        }
        creating[scope, default: 0] += 1
        creatingBytes[maker.profileID, default: 0] += size
        defer {
            creating[scope, default: 1] -= 1
            creatingBytes[maker.profileID, default: size] -= size
        }
        let number = lastNumber(projectID: maker.projectID, profileID: maker.profileID) + 1
        setLastNumber(number, scope: scope)
        let now = Date()
        var artifact = AereArtifact(id: id, profileID: maker.profileID, projectID: maker.projectID, chatKey: maker.chatKey,
                                    number: number, title: cleanTitle(title), kind: kind,
                                    summary: clip(summary, ArtifactLimits.summaryCharacters), madeBy: maker.label,
                                    madeByAgent: maker.agent, at: now,
                                    basedOnArtifactID: basedOn?.artifactID, basedOnVersion: basedOn?.version)
        let storage = storage
        setToRemove(id, true)  // until it has its row: should Aere quit now, the files go at the next launch
        let hash: String
        do {
            hash = try await Task.detached(priority: .userInitiated) {
                try ArtifactFiles.write(payload, artifactID: id, version: 1, storage: storage)
                return payload.sha256
            }.value
        } catch {
            removeFiles(id)
            throw error
        }
        if maker.projectID.map(deletedProjects.contains) ?? false || deletedProfiles.contains(maker.profileID) {
            removeFiles(id)
            throw ArtifactRefusal("The \(deletedProfiles.contains(maker.profileID) ? "profile" : "project") was deleted.")
        }
        if let why = sourceRefusal(basedOn, maker: maker, kind: kind) {
            removeFiles(id)
            throw ArtifactRefusal(why)
        }
        let version = AereArtifactVersion(artifactID: artifact.id, version: 1, madeBy: maker.label, madeByAgent: maker.agent,
                                          note: clip(note, ArtifactLimits.noteCharacters), payload: payload, sha256: hash, at: now)
        artifact.updatedAt = Date()
        all[artifact.id] = artifact
        versions[artifact.id] = [version]
        recent[artifact.id] = [now]
        save(artifact, version)
        setToRemove(id, false)
        post(artifact.id)
        return artifact
    }

    private static func sourceRefusal(_ basedOn: (artifactID: UUID, version: Int)?, maker: ArtifactMaker, kind: ArtifactKind) -> String? {
        guard let basedOn else { return nil }
        guard let source = artifact(basedOn.artifactID),
              source.profileID == maker.profileID,
              source.projectID == maker.projectID,
              (maker.projectID != nil || maker.owns(source)) else {
            return "The source artifact is no longer available."
        }
        guard source.kind == kind, version(basedOn.version, of: source.id) != nil else {
            return "The source artifact version is no longer available."
        }
        return nil
    }

    static let storageFull = "Aere’s artifact storage is full (2 GB). Ask the person to delete some artifacts."

    private static func checkStorage(adding bytes: Int64, profileID: UUID) throws {
        guard usedBytes(profileID: profileID) + (creatingBytes[profileID] ?? 0) + bytes <= ArtifactLimits.profileBytes else {
            throw ArtifactRefusal(storageFull)
        }
    }

    /// Runs `body` once the changes to artifact `id` asked for before it are done.
    static func serially<T>(_ id: UUID, _ body: () async throws -> T) async rethrows -> T {
        let before = turns[id]?.done
        let (stream, finish) = AsyncStream<Void>.makeStream()
        turnCount += 1
        let mine = turnCount
        turns[id] = (mine, Task { for await _ in stream {} })
        defer {
            finish.finish()
            if turns[id]?.number == mine { turns[id] = nil }
        }
        await before?.value
        return try await body()
    }

    enum UpdateResult: Sendable {
        case saved(AereArtifact, version: Int)
        /// Same content as the latest: no new version.
        case unchanged(AereArtifact)
    }

    /// A new version with `payload` (nil: only the title or summary changes, which makes no new version).
    /// `into`: as in `updateNow`. `check` may refuse it; what it saw is still so when the version is written.
    static func update(_ id: UUID, payload: ArtifactPayload?, note: String, title: String?, summary: String?, by maker: ArtifactMaker, into: Int? = nil,
                       check: () async throws -> Void = {}) async throws -> UpdateResult {
        try await serially(id) {
            try await check()
            return try await updateNow(id, payload: payload, note: note, title: title, summary: summary, by: maker, into: into)
        }
    }

    /// A new version made by `change` (off the main thread: the files may be large) from the latest one's files, and
    /// nothing lands in between. `noteFor` lets callers finalize the saved version note from the merged payload.
    static func edit(_ id: UUID, note: String, title: String? = nil, summary: String? = nil, by maker: ArtifactMaker, into: Int? = nil,
                     check: () async throws -> Void = {},
                     noteFor: ((ArtifactPayload) -> String)? = nil,
                     change: @escaping @Sendable (ArtifactPayload, AereArtifactVersion) throws -> ArtifactPayload) async throws -> UpdateResult {
        try await serially(id) {
            try await check()
            guard let artifact = artifact(id) else { throw ArtifactRefusal(goneText(id)) }
            guard let latest = version(artifact.latestVersion, of: id) else { throw ArtifactRefusal("\(artifact.handle)'s files are missing.") }
            let storage = storage
            let payload = try await Task.detached(priority: .userInitiated) {
                try change(ArtifactFiles.payload(of: id, version: latest.version, entry: latest.entry, storage: storage), latest)
            }.value
            let effectiveNote = noteFor?(payload) ?? note
            return try await updateNow(id, payload: payload, note: effectiveNote, title: title, summary: summary, by: maker, into: into)
        }
    }

    static func goneText(_ id: UUID) -> String { "\(all[id]?.handle ?? "That artifact") was deleted by the person." }

    /// (Within `serially`) `into`: where that version is still the newest and `maker`'s own, it is written again instead of a new one after it
    /// (one sitting of the person's at a design, one turn of an agent's). `origin`: the view it came from, which shows it already.
    static func updateNow(_ id: UUID, payload: ArtifactPayload?, note: String, title: String?, summary: String?,
                          by maker: ArtifactMaker, into: Int? = nil, origin: AnyObject? = nil) async throws -> UpdateResult {
        let hash = payload == nil ? nil : await Task.detached(priority: .userInitiated) { payload?.sha256 }.value
        guard let artifact = artifact(id) else { throw ArtifactRefusal(goneText(id)) }
        /// The new title and summary on the artifact as it is now (the person may rename it while a version is written).
        func named(_ artifact: AereArtifact) -> AereArtifact {
            var artifact = artifact
            if let title { artifact.title = cleanTitle(title) }
            if let summary { artifact.summary = clip(summary, ArtifactLimits.summaryCharacters) }
            return artifact
        }
        if let payload { try ArtifactFiles.check(payload) }
        guard let payload, let hash, version(artifact.latestVersion, of: id)?.sha256 != hash else {
            var next = named(artifact)
            guard next != artifact else { return .unchanged(artifact) }
            next.updatedAt = Date()
            all[id] = next
            save(next)
            post(id)
            return .unchanged(next)
        }
        try Task.checkCancellation()
        let now = Date()
        let joined = version(artifact.latestVersion, of: id).flatMap { $0.version == into && $0.madeBy == maker.label && $0.madeByAgent == maker.agent ? $0 : nil }
        let lastMinute = ((joined == nil ? recent : recentJoins)[id] ?? []).filter { now.timeIntervalSince($0) < 60 }
        let most = joined == nil ? ArtifactLimits.versionsPerMinute : ArtifactLimits.joinsPerMinute
        guard lastMinute.count < most || maker.agent.isEmpty else {  // (never the person's own)
            throw ArtifactRefusal("\(artifact.handle) already got \(most) \(joined == nil ? "versions" : "changes") this minute. Wait a minute, and put the changes in one update.")
        }
        // Counted while it is written, as in `create`: updates to several artifacts at once can't pass the limit together.
        let size = Int64(payload.bytes)
        try checkStorage(adding: size, profileID: artifact.profileID)
        creatingBytes[artifact.profileID, default: 0] += size
        defer { creatingBytes[artifact.profileID, default: size] -= size }
        let number = joined?.version ?? artifact.latestVersion + 1
        let storage = storage
        try await Task.detached(priority: .userInitiated) { try ArtifactFiles.write(payload, artifactID: id, version: number, storage: storage) }.value
        // The person may have deleted it meanwhile.
        guard let found = all[id] else {
            // Its other files only when it really is deleted (not because another store was opened).
            let isDeleted = deleted.contains(id), isNew = joined == nil
            Task.detached(priority: .utility) {
                if isDeleted { ArtifactFiles.remove(id, storage: storage) } else if isNew { ArtifactFiles.removeVersion(id, version: number, storage: storage) }
            }
            throw ArtifactRefusal("\(artifact.handle) was deleted by the person.")
        }
        // Counted only once it is saved: a write that failed doesn't use up the minute.
        if joined == nil { recent[id] = lastMinute + [now] } else { recentJoins[id] = lastMinute + [now] }
        let version = AereArtifactVersion(artifactID: id, version: number, madeBy: maker.label, madeByAgent: maker.agent,
                                          note: clip(note, ArtifactLimits.noteCharacters), payload: payload, sha256: hash, at: now)
        var current = named(found)
        current.latestVersion = number
        current.updatedAt = Date()
        // Made again for the new version (ArtifactThumbnailer). Only rapid same-version edits by the person keep the old picture while paused;
        // every agent update, new version, or rollback clears it immediately so v1's picture is never kept or served for v2.
        if found.kind.isTypedIn, maker.agent.isEmpty, joined != nil, found.thumbnail != nil {
            ArtifactThumbnailer.isOld(id)
        } else {
            current.thumbnail = nil
            ArtifactThumbnailer.clearOld(id)
        }
        all[id] = current
        versions[id, default: []].removeAll { $0.version == number }
        versions[id, default: []].append(version)
        save(current, version)
        prune(id)
        post(id, origin: origin)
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
        try await serially(id) {  // an agent's update can't drop that version while it is read
            guard let old = self.version(version, of: id) else { throw ArtifactRefusal("That version isn't kept any more.") }
            let storage = storage
            let payload = try await Task.detached { try ArtifactFiles.payload(of: id, version: version, entry: old.entry, storage: storage) }.value
            return try await updateNow(id, payload: payload, note: "Back to v\(version)", title: nil, summary: nil, by: maker)
        }
    }

    /// (The person) Renames it; no new version.
    static func rename(_ id: UUID, to title: String) {
        guard var artifact = all[id] else { return }
        artifact.title = cleanTitle(title)
        all[id] = artifact
        save(artifact)
        post(id)
    }

    /// (The person) Pins or unpins it as a living foundation; no new version.
    static func setPinned(_ id: UUID, _ pinned: Bool) {
        guard var artifact = all[id], artifact.pinned != pinned else { return }
        artifact.pinned = pinned
        all[id] = artifact
        store?.setArtifactPinned(id: id, pinned: pinned)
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
        // (Not read yet: it goes all the same, and the read won't bring it back.)
        guard all[id] != nil || !isLoaded else { return }
        all[id] = nil
        unsaved.remove(id)
        versions[id] = nil
        recent[id] = nil
        recentJoins[id] = nil
        ArtifactPageErrors.forget(id)
        deleted.insert(id)
        hidden.remove(id)
        store?.deleteArtifact(id: id)
        removeFiles(id)
        post(id)
    }

    /// (Project delete, PR B) Every artifact of a project.
    static func deleteAll(inProject projectID: UUID) {
        deletedProjects.insert(projectID)
        for artifact in all.values where artifact.projectID == projectID { delete(artifact.id) }
        setLastNumber(nil, scope: projectID.uuidString)
    }

    /// Every artifact of a deleted profile (its projects' too), files included.
    static func profileWasDeleted(_ profileID: UUID) {
        deletedProfiles.insert(profileID)
        for artifact in all.values where artifact.profileID == profileID {
            delete(artifact.id)
            setLastNumber(nil, scope: scopeKey(artifact.projectID, profileID))
        }
        setLastNumber(nil, scope: scopeKey(nil, profileID))
    }

    // MARK: Files to remove

    /// Artifacts whose files must go: deleted ones until that is done, and new ones until their row is saved. Kept over a
    /// quit or a crash and finished at the next launch (`finishRemovals`). Nothing else on disk is ever swept, so a lost
    /// or restored database never costs the person a file.
    private static let toRemoveKey = "aere.artifacts.toRemove"
    /// The ones put there since Aere started: this run looks after them itself.
    private static var markedThisRun = Set<UUID>()

    private static func setToRemove(_ id: UUID, _ remove: Bool) {
        var ids = AereSettings.shared.defaults.stringArray(forKey: toRemoveKey) ?? []
        ids.removeAll { $0 == id.uuidString }
        if remove {
            ids.append(id.uuidString)
            markedThisRun.insert(id)
        }
        AereSettings.shared.defaults.set(ids.isEmpty ? nil : ids, forKey: toRemoveKey)
    }

    private static func removeFiles(_ id: UUID) {
        setToRemove(id, true)
        let storage = storage
        Task {
            await Task.detached(priority: .utility) { ArtifactFiles.remove(id, storage: storage) }.value
            setToRemove(id, false)
        }
    }

    /// (Once the rows were read) What the last run didn't get to. One that did get its row stays.
    private static func finishRemovals(_ ids: [UUID]) {
        for id in ids {
            if all[id] == nil { removeFiles(id) } else { setToRemove(id, false) }
        }
    }

    // MARK: Loading

    /// Reads the artifacts of `workspace`'s store (once per store: every window and profile shares it) and sweeps
    /// half-written versions a crash left.
    static func load(for workspace: Workspace) {
        guard !workspace.isIncognito, let store = workspace.store else { return }
        load(from: store)
    }

    static func load(from store: AereStore) {
        guard store !== self.store else { return }
        // Another store's artifacts go; what was saved before any store was open is this one's now.
        all = all.filter { unsaved.contains($0.key) }
        versions = versions.filter { unsaved.contains($0.key) }
        isLoaded = false
        self.store = store
        for (id, artifact) in all {
            store.saveArtifact(artifact.record, versions: versions(of: id).map(\.record))
        }
        unsaved = []
        ArtifactThumbnailer.start()
        ArtifactComments.start()
        let storage = storage
        Task.detached(priority: .utility) { ArtifactFiles.sweepIncoming(storage: storage) }
        let left = (AereSettings.shared.defaults.stringArray(forKey: toRemoveKey) ?? []).compactMap(UUID.init(uuidString:)).filter { !markedThisRun.contains($0) }
        loading = Task { @MainActor in
            var records = await store.artifacts()
            // (R1-4) A read that failed says nothing about what is missing: it is tried again, and until one works
            // nothing counts as read, so nothing is called deleted.
            for _ in 0..<readRetries where records == nil {
                try? await Task.sleep(for: .seconds(1))
                guard self.store === store, !Task.isCancelled else { return }
                records = await store.artifacts()
            }
            let found = await store.artifactVersions()
            guard self.store === store else { return }  // another store was opened meanwhile
            merge(records ?? [], found)
            if records != nil { finishRemovals(left) }
            isLoaded = records != nil
            loading = nil
            post(nil)
        }
    }

    /// Adds what the store had to what is here. The read took a moment: anything made, changed or deleted meanwhile is
    /// newer than its rows, so what is in memory stays and what was deleted stays gone.
    static func merge(_ records: [ArtifactRecord], _ found: [ArtifactVersionRecord]) {
        for record in records where all[record.id] == nil {
            if deleted.contains(record.id) || record.projectID.map(deletedProjects.contains) ?? false || deletedProfiles.contains(record.profileID) {
                deleted.insert(record.id)
                store?.deleteArtifact(id: record.id)
                removeFiles(record.id)
            } else {
                all[record.id] = AereArtifact(record: record)
            }
        }
        for (id, rows) in Dictionary(grouping: found, by: \.artifactID) where all[id] != nil {
            let here = versions[id] ?? []
            let known = Set(here.map(\.version))
            versions[id] = (here + rows.filter { !known.contains($0.version) }.map(AereArtifactVersion.init(record:))).sorted { $0.version < $1.version }
            // A latest version without its row can't be shown: the newest that has one is the latest.
            if let newest = versions[id]?.last?.version, let latest = all[id]?.latestVersion, version(latest, of: id) == nil { all[id]?.latestVersion = newest }
        }
    }

    /// Waits for the launch-time read: a number or a limit checked before it would be wrong.
    static func waitUntilLoaded() async {
        while let reading = loading { await reading.value }
    }

    /// Writes the rows, now or when a store opens.
    private static func save(_ artifact: AereArtifact, _ version: AereArtifactVersion? = nil) {
        guard let store else {
            unsaved.insert(artifact.id)
            return
        }
        store.saveArtifact(artifact.record, versions: version.map { [$0.record] } ?? [])
    }

    static func resetForTests() {
        all = [:]
        versions = [:]
        turns = [:]
        creating = [:]
        creatingBytes = [:]
        deletedProjects = []
        deletedProfiles = []
        markedThisRun = []
        deleted = []
        unsaved = []
        isLoaded = false
        loading?.cancel()
        loading = nil
        recent = [:]
        recentJoins = [:]
        recentCreates = [:]
        AereSettings.shared.defaults.removeObject(forKey: numbersKey)
        AereSettings.shared.defaults.removeObject(forKey: toRemoveKey)
        hidden = []
        store = nil
        ArtifactComments.resetForTests()
        ArtifactDesignEdits.resetForTests()
        ArtifactThumbnailer.resetForTests()
        ArtifactSpecStore.resetForTests()
    }

    // MARK: Helpers

    private static func scopeKey(_ projectID: UUID?, _ profileID: UUID) -> String {
        projectID?.uuidString ?? "chats-" + profileID.uuidString
    }

    static func cleanTitle(_ title: String) -> String {
        let line = oneLine(title)
        return line.isEmpty ? "Untitled" : String(line.prefix(ArtifactLimits.titleCharacters))
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        String(oneLine(text).prefix(limit))
    }

    /// `text` with every kind of line break as a space.
    private static func oneLine(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).joined(separator: " ")
    }

    private static func post(_ id: UUID?, origin: AnyObject? = nil) {
        NotificationCenter.default.post(name: changed, object: id, userInfo: origin.map { [originKey: $0] })
        ProjectSpaces.changed()
    }
}

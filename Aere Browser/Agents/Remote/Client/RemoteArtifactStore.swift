//
//  RemoteArtifactStore.swift
//  Aere Browser
//
//  Shared remote artifact adapter backing `ArtifactShelfView`, `ArtifactGridView`, `ArtifactViewerView`,
//  `ArtifactSurfaceView`, `ArtifactCanvas`, and `ArtifactTab` for projects and chats on another Mac.
//  Uses the existing `RemoteMachineLink` protocol (`.artifacts`, `.artifact`, `.artifactEdit`) with
//  in-memory thumbnail & file caching and client-side `.page` -> canvas synthesis when connected to an
//  older Mac host.
//

import AereAgentKit
import AppKit
import Foundation
import WebKit

@MainActor
final class RemoteArtifactStore {
    static let changed = Notification.Name("AereRemoteArtifactsChanged")
    static let thumbnailsChanged = Notification.Name("AereRemoteArtifactThumbnailsChanged")

    /// Reusable per-machine store cache so the shelf, grid, side-by-side viewer, and artifact tabs share state.
    private static var stores: [UUID: RemoteArtifactStore] = [:]
    private static var machineObserver: NSObjectProtocol?

    private static func ensureMachineObserver() {
        guard machineObserver == nil else { return }
        machineObserver = NotificationCenter.default.addObserver(forName: RemoteMachines.didChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                Self.pruneStores()
                for store in Self.stores.values { store.handleConnectionChanged() }
            }
        }
    }

    static func pruneStores() {
        let known = Set(RemoteMachines.shared.list.map(\.id))
        stores = stores.filter { id, store in
            guard known.contains(id), let link = store.link else { return false }
            return RemoteMachines.shared.link(id) === link
        }
    }

    static func removeStore(for machine: UUID) {
        stores[machine] = nil
    }

    static func store(for link: RemoteMachineLink) -> RemoteArtifactStore {
        ensureMachineObserver()
        pruneStores()
        if let existing = stores[link.id], existing.link === link { return existing }
        let made = RemoteArtifactStore(link: link)
        stores[link.id] = made
        return made
    }

    static func store(for machine: UUID) -> RemoteArtifactStore? {
        pruneStores()
        guard let link = RemoteMachines.shared.link(machine) else { return nil }
        return store(for: link)
    }

    static func resetForTests() {
        stores = [:]
        if let machineObserver {
            NotificationCenter.default.removeObserver(machineObserver)
            self.machineObserver = nil
        }
    }

    weak var link: RemoteMachineLink?
    let machine: UUID
    let machineName: String

    private(set) var metadata: [UUID: RemoteArtifact] = [:]
    private(set) var places: [UUID: UUID] = [:]
    private(set) var gone: Set<UUID> = []
    private(set) var missing: Set<UUID> = []
    private(set) var lastProblem: [UUID: String] = [:]
    /// Artifacts waiting to be retried automatically once the remote Mac reconnects.
    private var pendingInfo: Set<UUID> = []
    /// Artifacts observed in the latest remote inventory snapshot per project, so a lagging snapshot never evicts a newly created `.here` artifact
    /// and removed never-fetched IDs never accumulate unboundedly.
    private var seenInInventory: [UUID: Set<UUID>] = [:]
    private var wasConnected = false
    /// Own design change IDs so an echo from the host does not reload the active canvas.
    private var ownChanges: Set<UUID> = []
    /// Optimistic pin state while a remote `.pin` request is in flight or awaiting inventory echo.
    private var pendingPins: [UUID: (token: Int, value: Bool)] = [:]
    private var nextPinToken = 0
    /// Per-artifact state generation; bumped on authoritative invalidation (`evict`, removal, stamp change) so stale info and thumb replies are ignored.
    private var stateGenerations: [UUID: Int] = [:]
    /// Separate request sequences so a lazy thumbnail fetch never cancels a valid same-stamp metadata refresh.
    private var infoGenerations: [UUID: Int] = [:]
    private var thumbGenerations: [UUID: Int] = [:]
    private var inFlightInfo: [UUID: Int] = [:]
    private var inFlightThumbs: [UUID: (token: Int, stateGen: Int, thumbGen: Int, stamp: Int?)] = [:]
    /// Stamps whose last fetch returned `.here` without a decodable thumbnail, to avoid spinning on redraw until stamp/info changes.
    private var failedThumbStamps: [UUID: Int] = [:]
    private var nextThumbToken = 0
    private var observer: NSObjectProtocol?

    private func bumpStateGeneration(for id: UUID) -> Int {
        let next = (stateGenerations[id] ?? 0) + 1
        stateGenerations[id] = next
        return next
    }

    private func bumpInfoGeneration(for id: UUID) -> Int {
        let next = (infoGenerations[id] ?? 0) + 1
        infoGenerations[id] = next
        return next
    }

    private func bumpThumbGeneration(for id: UUID) -> Int {
        let next = (thumbGenerations[id] ?? 0) + 1
        thumbGenerations[id] = next
        return next
    }

    /// True while a metadata refresh is currently in flight for `id`.
    func isInfoInFlight(_ id: UUID) -> Bool { inFlightInfo[id] != nil }
    /// True while a thumbnail refresh is currently in flight for `id`.
    func isThumbnailInFlight(_ id: UUID) -> Bool { inFlightThumbs[id] != nil }

    private final class CachedThumb {
        let stamp: Int
        let data: Data
        let image: NSImage
        init(stamp: Int, data: Data, image: NSImage) {
            self.stamp = stamp
            self.data = data
            self.image = image
        }
    }
    /// Single bounded thumbnail cache (item count + byte cost) so images never grow unboundedly.
    private let thumbCache: NSCache<NSUUID, CachedThumb> = {
        let cache = NSCache<NSUUID, CachedThumb>()
        cache.countLimit = 200
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()

    private final class CachedFile: NSObject, Sendable {
        let data: Data
        let mime: String
        let stamp: String?
        let artifactID: UUID
        let key: String
        init(_ data: Data, _ mime: String, _ stamp: String?, artifactID: UUID, key: String) {
            self.data = data
            self.mime = mime
            self.stamp = stamp
            self.artifactID = artifactID
            self.key = key
        }
    }
    private final class FileCacheDelegate: NSObject, NSCacheDelegate {
        weak var store: RemoteArtifactStore?
        nonisolated func cache(_ cache: NSCache<AnyObject, AnyObject>, willEvictObject obj: Any) {
            guard let entry = obj as? CachedFile else { return }
            let (id, key) = (entry.artifactID, entry.key as NSString)
            Task { @MainActor [weak self] in
                self?.store?.fileCacheDidEvict(artifactID: id, key: key)
            }
        }
    }
    private let fileCache: NSCache<NSString, CachedFile> = {
        let cache = NSCache<NSString, CachedFile>()
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()
    private let fileCacheDelegate = FileCacheDelegate()
    private var fileCacheKeys: [UUID: Set<NSString>] = [:]

    /// Test hook: overrides network calls when unit-testing without a real `RemoteMachineLink`.
    var fetchOverride: ((RemoteArtifactAsk, UUID) async -> RemoteArtifact)?
    var editOverride: ((RemoteArtifactEdit, UUID, UUID) async -> String?)?
    var itemsOverride: ((UUID) -> [RemoteArtifactItem])?
    /// Test hook: simulates connection state transitions without a real `RemoteMachineLink`.
    var connectedOverride: Bool?

    init(link: RemoteMachineLink) {
        self.link = link
        self.machine = link.id
        self.machineName = link.name
        self.wasConnected = link.isOn
        for (project, list) in link.artifacts where !list.isEmpty {
            seenInInventory[project] = Set(list.map(\.id))
        }
        fileCacheDelegate.store = self
        fileCache.delegate = fileCacheDelegate
        observer = NotificationCenter.default.addObserver(forName: RemoteMachineLink.artifactsDidChange, object: link, queue: .main) { [weak self] note in
            let project = note.userInfo?["project"] as? UUID
            let artifact = note.userInfo?["artifact"] as? UUID
            MainActor.assumeIsolated {
                guard let self else { return }
                if let artifact {
                    self.handleArtifactChanged(artifact)
                } else if let project {
                    self.handleProjectChanged(project)
                }
            }
        }
    }

    init(machine: UUID, machineName: String) {
        self.link = nil
        self.machine = machine
        self.machineName = machineName
        self.wasConnected = false
        fileCacheDelegate.store = self
        fileCache.delegate = fileCacheDelegate
    }

    isolated deinit {
        observer.map(NotificationCenter.default.removeObserver)
    }

    var canEditDesigns: Bool { editOverride != nil || (link?.isOn == true && link?.capabilities.contains(.changesDesigns) == true) }
    var canPinArtifacts: Bool { editOverride != nil || (link?.isOn == true && link?.capabilities.contains(.pinsArtifacts) == true) }
    var isConnected: Bool { connectedOverride ?? (fetchOverride != nil || link?.isOn == true) }

    /// Returns coverage only when it matches the selected `version` (and `stamp` when available).
    func coverage(for id: UUID, version: Int, stamp: String? = nil) -> RemoteArtifactCoverage? {
        guard let info = metadata[id], let coverage = info.coverage else { return nil }
        return coverage.matches(version: version, stamp: stamp, latestVersion: info.version) ? coverage : nil
    }

    // MARK: Listing & Cards

    func items(for project: UUID) -> [RemoteArtifactItem] {
        itemsOverride?(project) ?? link?.artifacts[project] ?? []
    }

    func item(_ id: UUID, in project: UUID? = nil) -> RemoteArtifactItem? {
        if let project, let found = items(for: project).first(where: { $0.id == id }) { return found }
        guard let link else { return nil }
        for list in link.artifacts.values {
            if let found = list.first(where: { $0.id == id }) { return found }
        }
        return nil
    }

    func shelfModel(for project: UUID) -> ArtifactShelfModel {
        let list = items(for: project)
        guard !list.isEmpty else { return ArtifactShelfModel(projectID: project) }
        return ArtifactShelfModel(projectID: project, items: list.map { entry in
            ArtifactListItem(
                id: entry.id,
                number: entry.number,
                title: entry.title,
                kind: ArtifactKind(rawValue: entry.kind) ?? .page,
                version: entry.version,
                updatedAt: entry.changed,
                chatKey: entry.chat,
                madeBy: entry.by,
                maker: entry.by.isEmpty ? "on \(machineName)" : "by \(entry.by)",
                thumbnail: entry.picture,
                isPinned: pendingPins[entry.id]?.value ?? entry.isPinned
            )
        })
    }

    /// Returns cached thumbnail image and lazily fetches it from the remote Mac when missing or outdated.
    /// Evicts any cached image immediately when the host reports `picture == 0` or a different stamp.
    func picture(for id: UUID, in project: UUID) -> NSImage? {
        let known = item(id, in: project)
        if let known, known.picture == 0 {
            thumbCache.removeObject(forKey: id as NSUUID)
            failedThumbStamps[id] = nil
            return nil
        }
        let wantedStamp = known?.picture ?? 0
        if let cached = thumbCache.object(forKey: id as NSUUID) {
            if known == nil || cached.stamp == wantedStamp {
                return cached.image
            }
            thumbCache.removeObject(forKey: id as NSUUID)
        }
        if isConnected, inFlightThumbs[id] == nil, !gone.contains(id), !missing.contains(id),
           (known == nil || failedThumbStamps[id] != wantedStamp) {
            startThumbnailFetch(for: id, in: project, known: known)
        }
        return nil
    }

    private func startThumbnailFetch(for id: UUID, in project: UUID, known: RemoteArtifactItem?) {
        guard isConnected, !gone.contains(id), !missing.contains(id), inFlightThumbs[id] == nil else { return }
        if let known, known.picture == 0 || failedThumbStamps[id] == known.picture { return }
        nextThumbToken += 1
        let token = nextThumbToken
        let stateGen = stateGenerations[id] ?? 0
        let thumbGen = bumpThumbGeneration(for: id)
        let requestedStamp = known?.picture
        inFlightThumbs[id] = (token, stateGen, thumbGen, requestedStamp)
        places[id] = project
        if known != nil { seenInInventory[project, default: []].insert(id) }
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.inFlightThumbs[id]?.token == token { self.inFlightThumbs[id] = nil }
            }
            let reply = await self.performFetch(RemoteArtifactAsk(id), in: project)
            guard (self.stateGenerations[id] ?? 0) == stateGen,
                  self.thumbGenerations[id] == thumbGen else { return }
            let wasGone = self.gone.contains(id)
            let wasMissing = self.missing.contains(id)
            let result = self.ingest(reply, for: id, in: project, postChange: false, requestedStamp: requestedStamp)
            if !result.superseded, !result.storedThumb, reply.state == .here, let requestedStamp, requestedStamp != 0 {
                self.failedThumbStamps[id] = requestedStamp
            }
            // Always publish existence transitions (e.g. `.gone` or `.missing`), even when no thumbnail bytes arrived.
            if wasGone != self.gone.contains(id) || wasMissing != self.missing.contains(id) {
                NotificationCenter.default.post(name: Self.changed, object: self, userInfo: ["artifact": id, "project": project])
            }
            if result.storedThumb || result.evictedThumb {
                NotificationCenter.default.post(name: Self.thumbnailsChanged, object: self, userInfo: ["artifact": id, "project": project])
            }
        }
    }

    func thumbnailData(for id: UUID) -> Data? { thumbCache.object(forKey: id as NSUUID)?.data }

    /// Caches a known thumbnail directly (used by tests and pre-warmed replies).
    func setThumbnail(_ data: Data, for id: UUID, stamp: Int = 1) {
        guard let image = NSImage(data: data) else { return }
        thumbCache.setObject(CachedThumb(stamp: stamp, data: data, image: image), forKey: id as NSUUID, cost: data.count)
        failedThumbStamps[id] = nil
    }

    private func evict(artifact id: UUID, clearPlace: Bool = true) {
        _ = bumpStateGeneration(for: id)
        inFlightInfo[id] = nil
        inFlightThumbs[id] = nil
        failedThumbStamps[id] = nil
        thumbCache.removeObject(forKey: id as NSUUID)
        metadata[id] = nil
        if let keys = fileCacheKeys.removeValue(forKey: id) {
            for key in keys { fileCache.removeObject(forKey: key) }
        }
        if clearPlace {
            if let oldPlace = places.removeValue(forKey: id) {
                seenInInventory[oldPlace]?.remove(id)
                if seenInInventory[oldPlace]?.isEmpty == true { seenInInventory[oldPlace] = nil }
            }
            pendingInfo.remove(id)
        }
    }

    func fileCacheDidEvict(artifactID id: UUID, key: NSString) {
        // Guard against removing a key that was re-inserted before this async callback ran.
        guard fileCache.object(forKey: key) == nil else { return }
        fileCacheKeys[id]?.remove(key)
        if fileCacheKeys[id]?.isEmpty == true { fileCacheKeys[id] = nil }
    }

    /// Test helper: count of tracked file-cache keys for `id`.
    func fileCacheKeyCount(for id: UUID) -> Int { fileCacheKeys[id]?.count ?? 0 }
    /// Test helper: removes all cached files via `NSCache` so eviction delegate cleanup can be verified.
    func removeAllCachedFilesForTests() { fileCache.removeAllObjects() }

    // MARK: Display models for ArtifactViewerView

    func artifactModel(_ id: UUID?) -> AereArtifact? {
        guard let id, !gone.contains(id) else { return nil }
        let info = metadata[id]
        let listItem = item(id, in: places[id])
        guard info != nil || listItem != nil else { return nil }
        let kindRaw = info?.kind ?? listItem?.kind ?? "page"
        let kind = ArtifactKind(rawValue: kindRaw) ?? .page
        let title = info?.title ?? listItem?.title ?? "Artifact"
        let latest = info?.version ?? listItem?.version ?? 1
        let project = places[id].flatMap { $0 == RemoteWire.noProject ? nil : $0 }
        var model = AereArtifact(
            id: id,
            profileID: machine,
            projectID: project,
            chatKey: listItem?.chat ?? id,
            number: listItem?.number ?? 1,
            title: title,
            kind: kind,
            summary: "",
            madeBy: listItem?.by ?? info?.versions?.first?.by ?? "remote",
            madeByAgent: "",
            at: listItem?.changed ?? info?.versions?.first?.made ?? Date()
        )
        model.latestVersion = latest
        model.thumbnail = thumbCache.object(forKey: id as NSUUID)?.data
        model.updatedAt = listItem?.changed ?? info?.versions?.first?.made ?? model.updatedAt
        model.pinned = pendingPins[id]?.value ?? listItem?.isPinned ?? (info?.pinned == true)
        return model
    }

    func versionModels(of id: UUID) -> [AereArtifactVersion] {
        guard let info = metadata[id] else {
            guard let item = item(id, in: places[id]) else { return [] }
            let kind = ArtifactKind(rawValue: item.kind) ?? .page
            let entry = kind.isDesign ? ArtifactDesign.file : kind == .doc ? "doc.md" : "index.html"
            return [AereArtifactVersion(
                artifactID: id,
                version: item.version,
                madeBy: item.by,
                madeByAgent: "",
                note: "",
                payload: ArtifactPayload(files: [:], entry: entry),
                sha256: "",
                at: item.changed
            )]
        }
        let defaultEntry = info.file ?? (ArtifactRules.isDesign(info.kind) ? ArtifactDesign.file : "index.html")
        if let listed = info.versions, !listed.isEmpty {
            return listed.sorted { $0.version < $1.version }.map { row in
                AereArtifactVersion(
                    artifactID: id,
                    version: row.version,
                    madeBy: row.by,
                    madeByAgent: "",
                    note: row.note,
                    payload: ArtifactPayload(files: [:], entry: row.file),
                    sha256: row.stamp ?? info.stamp ?? "v\(row.version)",
                    at: row.made
                )
            }
        }
        return [AereArtifactVersion(
            artifactID: id,
            version: info.version ?? 1,
            madeBy: info.versions?.first?.by ?? item(id, in: places[id])?.by ?? "remote",
            madeByAgent: "",
            note: "",
            payload: ArtifactPayload(files: [:], entry: defaultEntry),
            sha256: info.stamp ?? "v\(info.version ?? 1)",
            at: item(id, in: places[id])?.changed ?? Date()
        )]
    }

    func versionModel(_ number: Int, of id: UUID) -> AereArtifactVersion? {
        versionModels(of: id).first { $0.version == number }
    }

    func remoteInfo(_ id: UUID) -> RemoteArtifact? { metadata[id] }
    func isOwnChange(_ changeID: UUID?) -> Bool { changeID.map(ownChanges.contains) == true }
    func designComments(of id: UUID) -> [RemoteDesignComment] { metadata[id]?.comments ?? [] }
    func isBeingDrawn(_ id: UUID) -> Bool { metadata[id]?.isWorking == true }
    func isGone(_ id: UUID) -> Bool { gone.contains(id) }
    func isMissing(_ id: UUID) -> Bool { missing.contains(id) }

    // MARK: Fetching

    func remember(place: UUID, for id: UUID) { places[id] = place }

    @discardableResult
    func fetchInfo(_ id: UUID, in place: UUID, force: Bool = false) async -> RemoteArtifact? {
        places[id] = place
        if !force, let cached = metadata[id], inFlightInfo[id] == nil { return cached }
        guard isConnected else {
            pendingInfo.insert(id)
            if metadata[id] == nil {
                lastProblem[id] = "\(machineName) isn\u{2019}t connected."
                NotificationCenter.default.post(name: Self.changed, object: self, userInfo: ["artifact": id, "project": place])
            }
            return metadata[id]
        }
        if item(id, in: place) != nil {
            seenInInventory[place, default: []].insert(id)
        }
        let stateGen = stateGenerations[id] ?? 0
        let infoGen = bumpInfoGeneration(for: id)
        let requestedStamp = item(id, in: place)?.picture
        inFlightInfo[id] = infoGen
        defer {
            if inFlightInfo[id] == infoGen { inFlightInfo[id] = nil }
        }
        let reply = await performFetch(RemoteArtifactAsk(id), in: place)
        guard (stateGenerations[id] ?? 0) == stateGen, infoGenerations[id] == infoGen else { return nil }
        let result = ingest(reply, for: id, in: place, postChange: true, requestedStamp: requestedStamp)
        if !result.superseded, !result.storedThumb, reply.state == .here, let requestedStamp, requestedStamp != 0 {
            failedThumbStamps[id] = requestedStamp
        }
        if result.storedThumb || result.evictedThumb {
            NotificationCenter.default.post(name: Self.thumbnailsChanged, object: self, userInfo: ["artifact": id, "project": place])
        }
        if result.superseded { return nil }
        return reply.state == .here ? metadata[id] : nil
    }

    /// Explicit retry requested by the user (clears transient unavailable/missing flags and re-fetches).
    @discardableResult
    func retry(_ id: UUID, in place: UUID) async -> RemoteArtifact? {
        missing.remove(id)
        lastProblem[id] = nil
        pendingInfo.remove(id)
        return await fetchInfo(id, in: place, force: true)
    }

    /// Called when the link's connection state changes; retries pending artifacts upon reconnection.
    func handleConnectionChanged() {
        let nowConnected = isConnected
        let reconnected = nowConnected && !wasConnected
        wasConnected = nowConnected
        guard reconnected else { return }
        let toRetry = Array(pendingInfo)
        guard !toRetry.isEmpty else { return }
        pendingInfo.removeAll()
        for id in toRetry {
            guard let place = places[id], !gone.contains(id) else { continue }
            lastProblem[id] = nil
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = await self.fetchInfo(id, in: place, force: true)
            }
        }
    }

    private struct IngestResult {
        var storedThumb = false
        var evictedThumb = false
        var superseded = false
    }

    @discardableResult
    private func ingest(_ reply: RemoteArtifact, for id: UUID, in place: UUID, postChange: Bool, requestedStamp: Int? = nil) -> IngestResult {
        var result = IngestResult()
        switch reply.state {
        case .here:
            let currentStamp = item(id, in: place)?.picture
            if let currentStamp, requestedStamp != currentStamp {
                // Inventory gained or changed its stamp while this reply was in flight; neither metadata nor newer cached bytes may be mutated.
                result.superseded = true
                return result
            }
            gone.remove(id)
            missing.remove(id)
            pendingInfo.remove(id)
            lastProblem[id] = nil
            if let data = reply.picture, let image = NSImage(data: data) {
                if let currentStamp, currentStamp == 0 {
                    result.evictedThumb = thumbCache.object(forKey: id as NSUUID) != nil
                    thumbCache.removeObject(forKey: id as NSUUID)
                } else {
                    thumbCache.setObject(CachedThumb(stamp: currentStamp ?? requestedStamp ?? 0, data: data, image: image), forKey: id as NSUUID, cost: data.count)
                    failedThumbStamps[id] = nil
                    result.storedThumb = true
                }
            } else if let cached = thumbCache.object(forKey: id as NSUUID),
                      currentStamp == 0 || (requestedStamp != nil && cached.stamp == requestedStamp) || (requestedStamp == nil && currentStamp == nil) {
                // Only evict if the cached thumbnail matches this reply's stamp (never evict a newer stamp's image).
                thumbCache.removeObject(forKey: id as NSUUID)
                result.evictedThumb = true
            }
            var stripped = reply
            stripped.picture = nil
            metadata[id] = stripped
        case .gone:
            gone.insert(id)
            missing.remove(id)
            lastProblem[id] = nil
            result.evictedThumb = thumbCache.object(forKey: id as NSUUID) != nil
            evict(artifact: id)
        case .missing:
            missing.insert(id)
            pendingInfo.remove(id)
            lastProblem[id] = "This artifact isn\u{2019}t available on \(machineName)."
            result.evictedThumb = thumbCache.object(forKey: id as NSUUID) != nil
            evict(artifact: id, clearPlace: false)
        case .later:
            pendingInfo.insert(id)
            lastProblem[id] = isConnected
                ? "\(machineName) couldn\u{2019}t send this artifact right now."
                : "\(machineName) isn\u{2019}t connected."
        }
        if postChange {
            NotificationCenter.default.post(name: Self.changed, object: self, userInfo: ["artifact": id, "project": place])
        }
        return result
    }

    func fetchFile(_ id: UUID, version: Int, file: String, stamp expected: String? = nil, in place: UUID) async -> (data: Data, mime: String, stamp: String?)? {
        let knownStamp = expected ?? versionModel(version, of: id)?.sha256
        let cacheKey = "\(id)|\(version)|\(knownStamp ?? "")|\(file)" as NSString
        if let cached = fileCache.object(forKey: cacheKey) {
            return (cached.data, cached.mime, cached.stamp)
        }
        var buffer = Data()
        var currentStamp: String?
        var mime = ArtifactSchemeHandler.mime(for: file)
        while !Task.isCancelled {
            let ask = RemoteArtifactAsk(id, part: .init(version: version, file: file, from: buffer.count))
            let reply = await performFetch(ask, in: place)
            guard reply.state == .here, let part = reply.part else { return nil }
            guard RemoteArtifactSchemeHandler.isValidChunk(part: part, expectedOffset: buffer.count, expectedStamp: currentStamp, currentStamp: reply.stamp) else {
                return nil
            }
            currentStamp = reply.stamp
            mime = part.type
            buffer.append(part.data)
            if buffer.count >= part.total {
                let finalKey = "\(id)|\(version)|\(currentStamp ?? knownStamp ?? "")|\(file)"
                let finalNSKey = finalKey as NSString
                let stored = CachedFile(buffer, mime, currentStamp, artifactID: id, key: finalKey)
                fileCache.setObject(stored, forKey: finalNSKey, cost: buffer.count)
                fileCacheKeys[id, default: []].insert(finalNSKey)
                return (buffer, mime, currentStamp)
            }
            guard !part.data.isEmpty else { return nil }
        }
        return nil
    }

    /// Loads `RemoteDesignState` for the canvas (handles both new hosts and legacy `.page` hosts that lack `.aere-design.json`).
    func fetchDesignState(_ id: UUID, version: Int, kind: ArtifactKind, entry: String, in place: UUID) async -> (state: RemoteDesignState, stamp: String?)? {
        if kind == .doc {
            if let file = await fetchFile(id, version: version, file: ArtifactRules.designFile, in: place),
               let state = try? JSONDecoder().decode(RemoteDesignState.self, from: file.data) {
                return (state, file.stamp)
            }
            guard let raw = await fetchFile(id, version: version, file: entry, in: place) else { return nil }
            let text = String(decoding: raw.data, as: UTF8.self)
            return (RemoteDesignState(doc: text, html: ArtifactRender.docHTML(text)), raw.stamp)
        }
        if let file = await fetchFile(id, version: version, file: ArtifactRules.designFile, in: place),
           let state = try? JSONDecoder().decode(RemoteDesignState.self, from: file.data),
           !state.design.isEmpty || !state.files.isEmpty {
            return (state, file.stamp)
        }
        // Fallback for older remote Mac hosts that serve `.page` as raw HTML without `.aere-design.json`.
        guard kind == .page, let html = await fetchFile(id, version: version, file: entry, in: place) else { return nil }
        let wrapped = ArtifactDesign.files(forPage: [entry: html.data], entry: entry)
        return (RemoteDesignState(wrapped), html.stamp)
    }

    // MARK: Edits & Design Actions

    func rename(_ id: UUID, to name: String, in place: UUID) async -> String? {
        let problem = await performEdit(.rename(name), artifact: id, in: place)
        if problem == nil {
            metadata[id]?.title = name
            NotificationCenter.default.post(name: Self.changed, object: self, userInfo: ["artifact": id, "project": place])
        }
        return problem
    }

    func delete(_ id: UUID, in place: UUID) async -> String? {
        let problem = await performEdit(.delete, artifact: id, in: place)
        if problem == nil {
            gone.insert(id)
            missing.remove(id)
            lastProblem[id] = nil
            evict(artifact: id)
            NotificationCenter.default.post(name: Self.changed, object: self, userInfo: ["artifact": id, "project": place])
        }
        return problem
    }

    func makeLatest(_ id: UUID, version: Int, in place: UUID) async -> String? {
        let problem = await performEdit(.makeLatest(version: version), artifact: id, in: place)
        if problem == nil { _ = await fetchInfo(id, in: place, force: true) }
        return problem
    }

    func duplicate(_ id: UUID, in place: UUID, as newID: UUID = UUID()) async -> String? {
        await performEdit(.duplicate(as: newID), artifact: id, in: place)
    }

    func setPinned(_ id: UUID, _ pinned: Bool, in place: UUID) async -> String? {
        guard canPinArtifacts else { return "Update Aere on \(machineName) to pin artifacts." }
        nextPinToken += 1
        let token = nextPinToken
        pendingPins[id] = (token, pinned)
        NotificationCenter.default.post(name: Self.changed, object: self, userInfo: ["artifact": id, "project": place])
        let problem = await performEdit(.pin(pinned), artifact: id, in: place)
        guard pendingPins[id]?.token == token else { return problem }
        if let problem {
            pendingPins[id] = nil
            NotificationCenter.default.post(name: Self.changed, object: self, userInfo: ["artifact": id, "project": place])
            return problem
        }
        if var info = metadata[id] {
            info.pinned = pinned ? true : nil
            metadata[id] = info
        }
        if let currentListItem = item(id, in: place), currentListItem.isPinned == pinned {
            pendingPins[id] = nil
        }
        NotificationCenter.default.post(name: Self.changed, object: self, userInfo: ["artifact": id, "project": place])
        return nil
    }

    func saveDesignChange(_ id: UUID, _ change: ArtifactDesign.Change, steps: Int, base: Data?, known: String, in place: UUID) async -> String? {
        var files: [String: String] = [:]
        var goneFiles: [String] = []
        for (name, data) in change.files where ArtifactDesign.isFile(name) {
            if let data { files[name] = String(decoding: data, as: UTF8.self) } else { goneFiles.append(name) }
        }
        let remoteChange = RemoteDesignEdit.Change(
            design: String(decoding: change.design, as: UTF8.self),
            files: files,
            gone: goneFiles.sorted(),
            steps: steps,
            base: base.map { String(decoding: $0, as: UTF8.self) },
            on: known
        )
        ownChanges.insert(remoteChange.id)
        let problem = await performEdit(.design(.change(remoteChange)), artifact: id, in: place)
        if problem == nil {
            _ = await fetchInfo(id, in: place, force: true)
        }
        return problem
    }

    func sendDesignAction(_ id: UUID, _ edit: RemoteDesignEdit, in place: UUID) async -> String? {
        let problem = await performEdit(.design(edit), artifact: id, in: place)
        if problem == nil { _ = await fetchInfo(id, in: place, force: true) }
        return problem
    }

    // MARK: Notifications

    private func handleProjectChanged(_ project: UUID) {
        let entries = items(for: project)
        let liveIDs = Set(entries.map(\.id))
        let previouslySeen = seenInInventory[project] ?? []
        // Artifacts previously present in this project's remote inventory that disappeared from the new snapshot.
        // Authoritative removal supersedes any in-flight info/thumbnail fetch (evict bumps generation so late `.here` replies are dropped).
        let removed = previouslySeen.subtracting(liveIDs)
        seenInInventory[project] = liveIDs.isEmpty ? nil : liveIDs
        for id in removed where places[id] == project {
            evict(artifact: id)
        }
        var invalidated: [UUID] = []
        var toRefetch: [RemoteArtifactItem] = []
        for entry in entries {
            if pendingPins[entry.id]?.value == entry.isPinned { pendingPins[entry.id] = nil }
            if let failed = failedThumbStamps[entry.id], failed != entry.picture {
                failedThumbStamps[entry.id] = nil
            }
            if let cached = thumbCache.object(forKey: entry.id as NSUUID),
               entry.picture == 0 || cached.stamp != entry.picture {
                thumbCache.removeObject(forKey: entry.id as NSUUID)
                invalidated.append(entry.id)
            }
            if let flight = inFlightThumbs[entry.id], flight.stamp != entry.picture {
                // Retire obsolete in-flight thumbnail request immediately and refetch the new stamp right away.
                inFlightThumbs[entry.id] = nil
                _ = bumpStateGeneration(for: entry.id)
                if entry.picture != 0 { toRefetch.append(entry) }
            }
        }
        for id in invalidated {
            NotificationCenter.default.post(name: Self.thumbnailsChanged, object: self, userInfo: ["artifact": id, "project": project])
        }
        for entry in toRefetch {
            startThumbnailFetch(for: entry.id, in: project, known: entry)
        }
        NotificationCenter.default.post(name: Self.changed, object: self, userInfo: ["project": project])
    }

    /// Test helper: exercises `handleProjectChanged` without a live `RemoteMachineLink`.
    func handleProjectChangedForTests(_ project: UUID) { handleProjectChanged(project) }

    private func handleArtifactChanged(_ id: UUID) {
        failedThumbStamps[id] = nil
        guard let place = places[id] else {
            NotificationCenter.default.post(name: Self.changed, object: self, userInfo: ["artifact": id])
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.fetchInfo(id, in: place, force: true)
        }
    }

    // MARK: Transport helpers

    private func performFetch(_ ask: RemoteArtifactAsk, in place: UUID) async -> RemoteArtifact {
        if let fetchOverride { return await fetchOverride(ask, place) }
        guard let link else { return RemoteArtifact(.later) }
        return await withCheckedContinuation { continuation in
            link.fetchArtifact(ask, in: place) { reply in continuation.resume(returning: reply) }
        }
    }

    private func performEdit(_ edit: RemoteArtifactEdit, artifact: UUID, in place: UUID) async -> String? {
        if let editOverride { return await editOverride(edit, artifact, place) }
        guard let link else { return "That Mac isn\u{2019}t connected." }
        return await withCheckedContinuation { continuation in
            link.press({ .artifactEdit(id: $0, project: place, artifact: artifact, edit) }) { problem in
                continuation.resume(returning: problem)
            }
        }
    }
}

// MARK: - RemoteArtifactSchemeHandler

/// Sandboxed `WKURLSchemeHandler` for remote artifacts served over `RemoteMachineLink` / `RemoteArtifactStore`.
/// Supports both updated Mac hosts (serving `.aere-view.html` + `.aere-design.json` for `.page`/`.design`/`.slides`)
/// and older Mac hosts (synthesizing the unified canvas locally from `index.html` when needed).
@MainActor
final class RemoteArtifactSchemeHandler: NSObject, WKURLSchemeHandler {
    let artifactID: UUID
    let version: Int
    let place: UUID
    let store: RemoteArtifactStore
    let kind: ArtifactKind
    let entry: String
    /// When playing a frame of a design/page live, its file name; nil means the Edit canvas.
    let page: String?
    let ownOnly: Bool
    private var stopped = Set<ObjectIdentifier>()

    init(artifactID: UUID, version: Int, place: UUID, store: RemoteArtifactStore,
         kind: ArtifactKind = .page, entry: String = "index.html", page: String? = nil, ownOnly: Bool = false) {
        self.artifactID = artifactID
        self.version = version
        self.place = place
        self.store = store
        self.kind = kind
        self.entry = entry
        self.page = page
        self.ownOnly = ownOnly
    }

    var viewURL: URL {
        if let page { return ArtifactSchemeHandler.url(artifactID, version: version, entry: page) }
        return ArtifactRender.viewURL(artifactID, version: version, kind: kind, entry: entry)
    }

    func played(_ url: URL?) -> String? {
        guard page != nil, let url, let file = ArtifactSchemeHandler.file(for: url, artifactID: artifactID, version: version), ArtifactDesign.isFile(file) else { return nil }
        return file
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let url = task.request.url ?? URL(string: "about:blank")!
        let key = ObjectIdentifier(task)
        stopped.remove(key)
        if url.host?.lowercased() == ArtifactRules.kit, url.path == "/" + ArtifactRules.kitFile {
            let localCSS = Data(ArtifactKit.notebookCSS.utf8)
            respond(task, url: url, data: localCSS, mime: "text/css", ownCSP: false)
            return
        }
        guard url.scheme == ArtifactRules.scheme, url.host?.lowercased() == ArtifactRules.host(artifactID, version: version) else {
            return task.didFailWithError(URLError(.resourceUnavailable))
        }
        let path = String(url.path.drop { $0 == "/" })
        guard ArtifactRules.isSafeRelative(path) else {
            return task.didFailWithError(URLError(.noPermissionsToReadFile))
        }
        // Serve Aere's own bundled canvas/doc/mermaid assets immediately without round-tripping over SSH.
        if let local = Self.localAsset(for: path) {
            respond(task, url: url, data: local.data, mime: local.mime, ownCSP: false)
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let resolved = await self.resolveViaStore(path, store: self.store)
            guard self.stopped.remove(key) == nil else { return }
            guard let resolved else { return task.didFailWithError(URLError(.fileDoesNotExist)) }
            self.respond(task, url: url, data: resolved.data, mime: resolved.mime, ownCSP: self.ownOnly && self.page == nil)
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        stopped.insert(ObjectIdentifier(task))
    }

    static let maxBytes = 50 * 1024 * 1024

    static func isValidChunk(part: RemoteArtifact.Part, expectedOffset: Int, expectedStamp: String?, currentStamp: String?, maxBytes: Int = maxBytes) -> Bool {
        if let expectedStamp, currentStamp != expectedStamp { return false }
        guard part.total >= 0,
              part.total <= maxBytes,
              part.from == expectedOffset,
              part.data.count <= RemoteWire.maxPartBytes,
              expectedOffset + part.data.count <= part.total else { return false }
        return true
    }

    /// Produces a trusted canvas wrapper carrying `ArtifactRules.canvasCSP` for any remote host version.
    /// Prefers typed `RemoteDesignState` (synthesizing the wrapper locally); if unavailable, upgrades the
    /// host's `.aere-view.html` `<meta>` CSP in place so legacy `base-uri 'none'` never blocks nested `<base>`.
    static func resolveCanvasHTML(artifactID: UUID, version: Int, kind: ArtifactKind, entry: String, place: UUID, store: RemoteArtifactStore) async -> Data? {
        let csp = ArtifactRules.canvasCSP(artifact: artifactID, version: version)
        if let state = await store.fetchDesignState(artifactID, version: version, kind: kind, entry: entry, in: place)?.state {
            var files: [String: Data] = [:]
            if !state.design.isEmpty { files[ArtifactDesign.file] = Data(state.design.utf8) }
            for (name, content) in state.files where ArtifactDesign.isFile(name) {
                files[name] = Data(content.utf8)
            }
            if !files.isEmpty {
                return ArtifactSchemeHandler.withCSPMeta(Data(ArtifactRender.canvasHTML(files).utf8), csp)
            }
        }
        if let found = await store.fetchFile(artifactID, version: version, file: ArtifactRender.viewFile, in: place) {
            return ArtifactRules.upgradingCanvasHTML(found.data, artifact: artifactID, version: version)
        }
        return nil
    }

    private static func localAsset(for file: String) -> (data: Data, mime: String)? {
        let mime = ArtifactSchemeHandler.mime(for: file)
        switch file {
        case ArtifactRender.scriptFile: return (Data(ArtifactRender.script.utf8), mime)
        case ArtifactRender.mermaidFile: return ArtifactRender.mermaidSource.map { ($0, mime) }
        case ArtifactRender.canvasFile: return ArtifactRender.canvasSource.map { ($0, mime) }
        case ArtifactRender.canvasStyleFile: return ArtifactRender.canvasStyle.map { ($0, mime) }
        case ArtifactRender.docFile: return ArtifactRender.docSource.map { ($0, mime) }
        default: return nil
        }
    }

    private func resolveViaStore(_ path: String, store: RemoteArtifactStore) async -> (data: Data, mime: String)? {
        if path == ArtifactRules.designFile, kind.usesCanvas || kind == .doc {
            if let found = await store.fetchDesignState(artifactID, version: version, kind: kind, entry: entry, in: place),
               let encoded = try? JSONEncoder().encode(found.state) {
                return (encoded, "application/json")
            }
            return nil
        }
        if path == ArtifactRender.viewFile, kind.usesCanvas {
            // Always build the client's trusted local canvas wrapper from typed design state so an older
            // host serving a stale `.aere-view.html` with `base-uri 'none'` cannot break nested assets.
            if let resolved = await Self.resolveCanvasHTML(artifactID: artifactID, version: version, kind: kind, entry: entry, place: place, store: store) {
                return (resolved, "text/html")
            }
            return nil
        }
        if let found = await store.fetchFile(artifactID, version: version, file: path, in: place) {
            return (found.data, found.mime)
        }
        return nil
    }

    private func respond(_ task: any WKURLSchemeTask, url: URL, data: Data, mime: String, ownCSP: Bool) {
        var headers = ArtifactRules.headers(type: mime, bytes: data.count)
        if ownCSP { headers["Content-Security-Policy"] = ArtifactRules.ownCSP }
        else if kind.usesCanvas, url.path == "/\(ArtifactRender.viewFile)" {
            headers["Content-Security-Policy"] = ArtifactRules.canvasCSP(artifact: artifactID, version: version)
        }
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) else {
            task.didFailWithError(URLError(.cannotParseResponse))
            return
        }
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }
}

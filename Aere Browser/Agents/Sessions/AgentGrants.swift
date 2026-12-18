//
//  AgentGrants.swift
//  Aere Browser
//
//  (M18 Phase 2, grants-enforcement) Where grants live. `once`, `task` and `session` grants are memory per session;
//  `folder` grants are stored per profile (`agent_grants`, optional expiry) and mirrored in a cache the synchronous
//  navigation gate can read. Grants are made only by `AgentSafety.grant(…)` (the card's answer, the user typing the
//  address, Settings editing a folder grant): there is no entry point a tool call can reach.
//

import Foundation

/// A grant that covers a check, and where it came from.
nonisolated struct AgentCoverage: Sendable, Equatable {
    var level: AgentGrantLevel
    var scope: AgentGrantScope
}

nonisolated extension AgentGrantLevel {
    /// `act` implies `read`.
    func covers(_ needed: AgentGrantLevel) -> Bool { self == .act || needed == .read }
}

@MainActor
final class AgentGrants {
    /// Default expiry of an "Always" grant.
    nonisolated static let defaultFolderLifetime: TimeInterval = 30 * 24 * 60 * 60

    private struct Entry {
        var level: AgentGrantLevel
        var scope: AgentGrantScope
        /// The task a `task` grant belongs to (it also ends when the session's task id changes).
        var taskID: UUID?
    }

    /// Per session and origin, one entry per scope (`once` / `task` / `session`): a narrower grant never replaces a
    /// broader one (review round, #1687: a task act grant used to wipe a held session read grant).
    private var sessionEntries: [AgentSessionID: [String: [AgentGrantScope: Entry]]] = [:]
    /// Strongest source first.
    private static let memoryScopes: [AgentGrantScope] = [.session, .task, .once]
    private var folder: [UUID: [String: AgentStoredGrant]] = [:]
    private var loadedStore: ObjectIdentifier?
    private var loading: Task<Void, Never>?

    // MARK: Folder cache

    /// Reads the stored grants into the cache (again when the store was replaced, as after a relaunch in tests).
    func ensureFolderLoaded() async {
        guard let store = AgentAuditLog.store else { return }
        let id = ObjectIdentifier(store)
        if loadedStore == id { return }
        if let loading { return await loading.value }
        let task = Task { @MainActor in
            let grants = await store.agentGrants()
            var map: [UUID: [String: AgentStoredGrant]] = [:]
            for grant in grants { map[grant.profileID, default: [:]][grant.origin] = grant }
            self.folder = map
            self.loadedStore = id
            self.loading = nil
        }
        loading = task
        await task.value
    }

    /// The unexpired folder grant for `origin` (an expired one is removed, from the store too).
    func folderGrant(origin: String, profileID: UUID, now: Date = Date()) -> AgentStoredGrant? {
        guard let grant = folder[profileID]?[origin] else { return nil }
        if let expires = grant.expiresAt, expires <= now {
            folder[profileID]?[origin] = nil
            AgentAuditLog.store?.deleteAgentGrant(origin: origin, profileID: profileID)
            return nil
        }
        return grant
    }

    func folderGrants(profileID: UUID?, now: Date = Date()) -> [AgentStoredGrant] {
        var result: [AgentStoredGrant] = []
        for (profile, grants) in folder where profileID == nil || profile == profileID {
            for origin in grants.keys.sorted() { if let grant = folderGrant(origin: origin, profileID: profile, now: now) { result.append(grant) } }
        }
        return result.sorted { ($0.origin, $0.profileID.uuidString) < ($1.origin, $1.profileID.uuidString) }
    }

    func setFolderGrant(_ grant: AgentStoredGrant) {
        folder[grant.profileID, default: [:]][grant.origin] = grant
        AgentAuditLog.store?.saveAgentGrant(grant)
    }

    /// A deleted profile's folder grants leave the cache (its `agent_grants` rows cascade in the store).
    func profileWasDeleted(_ profileID: UUID) { folder[profileID] = nil }

    func removeFolderGrant(origin: String, profileID: UUID) {
        folder[profileID]?[origin] = nil
        AgentAuditLog.store?.deleteAgentGrant(origin: origin, profileID: profileID)
    }

    // MARK: Checking and making

    /// The grant covering `needed` on `origin` for this session, strongest source first (folder, session, task, once).
    func coverage(origin: String, needed: AgentGrantLevel, session: any AgentSessionContext) -> AgentCoverage? {
        if let grant = folderGrant(origin: origin, profileID: session.profileID), grant.level.covers(needed) {
            return AgentCoverage(level: grant.level, scope: .folder)
        }
        #if AERE_DEV
        // (Dev only) `--agent-grant-origins=`: read + act for the one pre-approved client, this launch only, in memory.
        // Callers check hard blocks before asking here (AgentLaunchGrants.swift).
        if AgentLaunchGrants.covers(origin: origin, agent: session.agent) { return AgentCoverage(level: .act, scope: .session) }
        #endif
        guard let entries = sessionEntries[session.id]?[origin] else { return nil }
        for scope in Self.memoryScopes {
            guard let entry = entries[scope], entry.level.covers(needed) else { continue }
            if entry.scope == .task, entry.taskID != session.taskID { continue }
            return AgentCoverage(level: entry.level, scope: entry.scope)
        }
        return nil
    }

    /// The level held at all (for Settings and the card: read before act).
    func heldLevel(origin: String, session: any AgentSessionContext) -> AgentGrantLevel? {
        if coverage(origin: origin, needed: .act, session: session) != nil { return .act }
        if coverage(origin: origin, needed: .read, session: session) != nil { return .read }
        return nil
    }

    /// A `once` grant is consumed by the first call it allows.
    func consume(_ coverage: AgentCoverage, origin: String, session: AgentSessionID) {
        guard coverage.scope == .once else { return }
        sessionEntries[session]?[origin]?[.once] = nil
        if sessionEntries[session]?[origin]?.isEmpty == true { sessionEntries[session]?[origin] = nil }
    }

    /// Records a grant the user gave (the card's answer or the typed address). Never widened silently: a held `act`
    /// stays `act` when a `read` arrives.
    func add(origin: String, level: AgentGrantLevel, scope: AgentGrantScope, session: any AgentSessionContext,
             now: Date = Date(), lifetime: TimeInterval? = AgentGrants.defaultFolderLifetime) {
        switch scope {
        case .folder:
            var level = level
            if let existing = folderGrant(origin: origin, profileID: session.profileID, now: now), existing.level == .act { level = .act }
            setFolderGrant(AgentStoredGrant(profileID: session.profileID, origin: origin, level: level, createdAt: now,
                                                  expiresAt: lifetime.map { now.addingTimeInterval($0) }))
        case .once, .task, .session:
            var entries = sessionEntries[session.id]?[origin] ?? [:]
            let taskID = scope == .task ? session.taskID : nil
            // Within a scope the strongest level stays (a task entry of an older task is simply replaced).
            if let existing = entries[scope], existing.level == .act, level == .read, existing.taskID == taskID {} else {
                entries[scope] = Entry(level: level, scope: scope, taskID: taskID)
            }
            // A broader grant that covers an unused once grant makes it moot: drop it rather than leave it lying around.
            if scope != .once, let once = entries[.once], level.covers(once.level) { entries[.once] = nil }
            sessionEntries[session.id, default: [:]][origin] = entries
        }
    }

    /// Origins an agent session may load things from (strict mode keeps requests to these).
    /// Reserved keys (`AgentOrigin.historyKey(profileID:)`) aren't origins and are left out.
    func grantedOrigins(session: any AgentSessionContext) -> [String] {
        var origins = Set(folderGrants(profileID: session.profileID).map(\.origin))
        for (origin, entries) in sessionEntries[session.id] ?? [:]
        where entries.values.contains(where: { $0.scope != .task || $0.taskID == session.taskID }) {
            origins.insert(origin)
        }
        #if AERE_DEV
        origins.formUnion(AgentLaunchGrants.origins(for: session.agent))
        #endif
        return origins.filter { !AgentOrigin.isReserved($0) }.sorted()
    }

    /// Forget This Site: every grant about the site, stored ones and those of the running sessions, whose next call there asks
    /// again.
    func forgetSite(_ site: String, profileID: UUID, agentProfileID: UUID?, sessions: [any AgentSessionContext]) {
        for grant in folder.values.flatMap(\.values)
        where AgentOrigin.isForgotten(key: grant.origin, heldIn: grant.profileID, site: site, profileID: profileID,
                                         agentProfileID: agentProfileID) {
            removeFolderGrant(origin: grant.origin, profileID: grant.profileID)
        }
        for session in sessions {
            sessionEntries[session.id] = sessionEntries[session.id]?.filter { origin, _ in
                !AgentOrigin.isForgotten(key: origin, heldIn: session.profileID, site: site, profileID: profileID,
                                         agentProfileID: agentProfileID)
            }
        }
    }

    func taskDidEnd(_ session: AgentSessionID) {
        guard let entries = sessionEntries[session] else { return }
        var kept: [String: [AgentGrantScope: Entry]] = [:]
        for (origin, scoped) in entries { if let held = scoped[.session] { kept[origin] = [.session: held] } }
        sessionEntries[session] = kept
    }

    func sessionDidEnd(_ session: AgentSessionID) { sessionEntries[session] = nil }

    func reset() {
        sessionEntries = [:]
        folder = [:]
        loadedStore = nil
        loading?.cancel()
        loading = nil
    }
}

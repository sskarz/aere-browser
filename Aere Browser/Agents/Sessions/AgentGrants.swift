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
    /// (Lend a tab, review) Grants on a tab the person lent, per session and lent tab (`AgentControlState.lentTabID`: the
    /// lent tab and the tabs its pages opened share them). Such a tab runs on the person's own, signed-in data, so on it
    /// ONLY these count: the read from lending it and the cards answered on it. The session's own grants and the
    /// profile's "Always" grants never apply there, and nothing answered there is stored as "Always" (session at most).
    /// They go when the person takes the tab back or the session ends.
    private var lentEntries: [AgentSessionID: [UUID: [String: [AgentGrantScope: Entry]]]] = [:]
    /// (Lend a tab, review 2) The profile of each lent tab (per session and lent tab): its grants are about that
    /// profile's data, which may not be the session's (a signed-in session lent a tab of another profile), so Forget This
    /// Site matches them on it. Set with the tab's first grant (`AgentSafety.userLent`); dropped with its grants.
    private var lentProfiles: [AgentSessionID: [UUID: UUID]] = [:]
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
    /// `lentTab`: the call is on a tab the person lent (`AgentControlState.lentTabID`): only that tab's grants count.
    func coverage(origin: String, needed: AgentGrantLevel, session: any AgentSessionContext,
                  lentTab: UUID? = nil) -> AgentCoverage? {
        if let lentTab {
            return Self.covering(lentEntries[session.id]?[lentTab]?[origin], needed: needed, taskID: session.taskID)
        }
        // (Your Machines, step 4b) What the person always allows is for this Mac's own agents.
        if session.guestOf == nil, let grant = folderGrant(origin: origin, profileID: session.profileID), grant.level.covers(needed) {
            return AgentCoverage(level: grant.level, scope: .folder)
        }
        #if AERE_DEV
        // (Dev only) `--agent-grant-origins=`: read + act for the one pre-approved client, this launch only, in memory.
        // Callers check hard blocks before asking here (AgentLaunchGrants.swift). Never for a lent tab (handled above).
        if AgentLaunchGrants.covers(origin: origin, agent: session.agent) { return AgentCoverage(level: .act, scope: .session) }
        // (Dev only, same switch) The "read your page" card's own key on the same origins, in the session's own profile:
        // read only, as that card's "Always allow" gives.
        if needed == .read, origin.hasPrefix(AgentOrigin.pagePrefix), AgentOrigin.profileID(ofKey: origin) == session.profileID,
           AgentLaunchGrants.covers(origin: AgentOrigin.pageOrigin(ofKey: origin), agent: session.agent) {
            return AgentCoverage(level: .read, scope: .session)
        }
        #endif
        return Self.covering(sessionEntries[session.id]?[origin], needed: needed, taskID: session.taskID)
    }

    private static func covering(_ entries: [AgentGrantScope: Entry]?, needed: AgentGrantLevel, taskID: UUID) -> AgentCoverage? {
        guard let entries else { return nil }
        for scope in memoryScopes {
            guard let entry = entries[scope], entry.level.covers(needed) else { continue }
            if entry.scope == .task, entry.taskID != taskID { continue }
            return AgentCoverage(level: entry.level, scope: entry.scope)
        }
        return nil
    }

    /// The level held at all (for Settings and the card: read before act).
    func heldLevel(origin: String, session: any AgentSessionContext, lentTab: UUID? = nil) -> AgentGrantLevel? {
        if coverage(origin: origin, needed: .act, session: session, lentTab: lentTab) != nil { return .act }
        if coverage(origin: origin, needed: .read, session: session, lentTab: lentTab) != nil { return .read }
        return nil
    }

    /// A `once` grant is consumed by the first call it allows.
    func consume(_ coverage: AgentCoverage, origin: String, session: AgentSessionID, lentTab: UUID? = nil) {
        guard coverage.scope == .once else { return }
        if let lentTab {
            lentEntries[session]?[lentTab]?[origin]?[.once] = nil
            if lentEntries[session]?[lentTab]?[origin]?.isEmpty == true { lentEntries[session]?[lentTab]?[origin] = nil }
            return
        }
        sessionEntries[session]?[origin]?[.once] = nil
        if sessionEntries[session]?[origin]?.isEmpty == true { sessionEntries[session]?[origin] = nil }
    }

    /// Records a grant the user gave (the card's answer or the typed address). Never widened silently: a held `act`
    /// stays `act` when a `read` arrives. `lentTab`: given on a tab the person lent, kept for that tab only, and an
    /// "Always" is kept as a session grant there. `lentProfileID`: that tab's profile (kept for Forget This Site, the
    /// first one given wins).
    func add(origin: String, level: AgentGrantLevel, scope: AgentGrantScope, session: any AgentSessionContext,
             lentTab: UUID? = nil, lentProfileID: UUID? = nil, now: Date = Date(),
             lifetime: TimeInterval? = AgentGrants.defaultFolderLifetime) {
        if let lentTab {
            if let lentProfileID, lentProfiles[session.id]?[lentTab] == nil {
                lentProfiles[session.id, default: [:]][lentTab] = lentProfileID
            }
            let lentScope: AgentGrantScope = scope == .folder ? .session : scope
            let entries = lentEntries[session.id]?[lentTab]?[origin] ?? [:]
            lentEntries[session.id, default: [:]][lentTab, default: [:]][origin] =
                Self.adding(level: level, scope: lentScope, taskID: session.taskID, to: entries)
            return
        }
        switch session.guestOf != nil && scope == .folder ? .session : scope {
        case .folder:
            var level = level
            if let existing = folderGrant(origin: origin, profileID: session.profileID, now: now), existing.level == .act { level = .act }
            setFolderGrant(AgentStoredGrant(profileID: session.profileID, origin: origin, level: level, createdAt: now,
                                                  expiresAt: lifetime.map { now.addingTimeInterval($0) }))
        case let scope:
            sessionEntries[session.id, default: [:]][origin] =
                Self.adding(level: level, scope: scope, taskID: session.taskID, to: sessionEntries[session.id]?[origin] ?? [:])
        }
    }

    /// `entries` with a memory grant (`once` / `task` / `session`) added.
    private static func adding(level: AgentGrantLevel, scope: AgentGrantScope, taskID sessionTask: UUID,
                               to entries: [AgentGrantScope: Entry]) -> [AgentGrantScope: Entry] {
        var entries = entries
        let taskID = scope == .task ? sessionTask : nil
        // Within a scope the strongest level stays (a task entry of an older task is simply replaced).
        if let existing = entries[scope], existing.level == .act, level == .read, existing.taskID == taskID {} else {
            entries[scope] = Entry(level: level, scope: scope, taskID: taskID)
        }
        // A broader grant that covers an unused once grant makes it moot: drop it rather than leave it lying around.
        if scope != .once, let once = entries[.once], level.covers(once.level) { entries[.once] = nil }
        return entries
    }

    /// Origins an agent session may load things from (strict mode keeps requests to these).
    /// Reserved keys (`AgentOrigin.historyKey(profileID:)`) aren't origins and are left out.
    /// `lentTab`: the origins held on that lent tab only (its reads' frame filter).
    func grantedOrigins(session: any AgentSessionContext, lentTab: UUID? = nil) -> [String] {
        var origins = Set<String>()
        func collect(_ map: [String: [AgentGrantScope: Entry]]?) {
            for (origin, entries) in map ?? [:]
            where entries.values.contains(where: { $0.scope != .task || $0.taskID == session.taskID }) {
                origins.insert(origin)
            }
        }
        if let lentTab {
            collect(lentEntries[session.id]?[lentTab])
        } else {
            if session.guestOf == nil { origins.formUnion(folderGrants(profileID: session.profileID).map(\.origin)) }
            collect(sessionEntries[session.id])
            #if AERE_DEV
            origins.formUnion(AgentLaunchGrants.origins(for: session.agent))   // never on a lent tab
            #endif
        }
        return origins.filter { !AgentOrigin.isReserved($0) }.sorted()
    }

    /// Strict mode's list (one per session, on all its tabs): the session's origins and those of its lent tabs.
    func strictOrigins(session: any AgentSessionContext) -> [String] {
        var origins = Set(grantedOrigins(session: session))
        for lentTab in (lentEntries[session.id] ?? [:]).keys { origins.formUnion(grantedOrigins(session: session, lentTab: lentTab)) }
        return origins.sorted()
    }

    /// (Lend a tab) The person took a tab back (or closed it): the grants kept for lent tabs of `session` that no tab
    /// uses any more (`inUse`: the `lentTabID`s of the session's tabs still lent) go.
    func keepLentGrants(only inUse: Set<UUID>, session: AgentSessionID) {
        lentEntries[session] = lentEntries[session]?.filter { inUse.contains($0.key) }
        if lentEntries[session]?.isEmpty == true { lentEntries[session] = nil }
        lentProfiles[session] = lentProfiles[session]?.filter { inUse.contains($0.key) }
        if lentProfiles[session]?.isEmpty == true { lentProfiles[session] = nil }
    }

    /// (Lend a tab, review 2) The profile whose data the lent tab `lentTab` of `session` runs on, when known.
    func lentProfileID(_ lentTab: UUID, session: AgentSessionID) -> UUID? { lentProfiles[session]?[lentTab] }

    /// Tests: whether any grant is kept for `lentTab`.
    func holdsLentGrants(_ lentTab: UUID, session: AgentSessionID) -> Bool { lentEntries[session]?[lentTab] != nil }

    /// Forget This Site: every grant about the site, stored ones and those of the running sessions, whose next call there asks
    /// again.
    func forgetSite(_ site: String, profileID: UUID, agentProfileID: UUID?, sessions: [any AgentSessionContext]) {
        for grant in folder.values.flatMap(\.values)
        where AgentOrigin.isForgotten(key: grant.origin, heldIn: grant.profileID, site: site, profileID: profileID,
                                         agentProfileID: agentProfileID) {
            removeFolderGrant(origin: grant.origin, profileID: grant.profileID)
        }
        for session in sessions {
            func kept(_ origin: String, heldIn holder: UUID) -> Bool {
                !AgentOrigin.isForgotten(key: origin, heldIn: holder, site: site, profileID: profileID,
                                         agentProfileID: agentProfileID)
            }
            sessionEntries[session.id] = sessionEntries[session.id]?.filter { origin, _ in kept(origin, heldIn: session.profileID) }
            // (Lend a tab, review 2) A lent tab's grants are about its own profile's data (`lentProfiles`).
            guard let lent = lentEntries[session.id] else { continue }
            var forgotten: [UUID: [String: [AgentGrantScope: Entry]]] = [:]
            for (lentTab, entries) in lent {
                let holder = lentProfiles[session.id]?[lentTab] ?? session.profileID
                let left = entries.filter { origin, _ in kept(origin, heldIn: holder) }
                // An emptied lent tab's map goes, like `keepLentGrants`, so `holdsLentGrants` reads false.
                if !left.isEmpty { forgotten[lentTab] = left }
            }
            lentEntries[session.id] = forgotten.isEmpty ? nil : forgotten
        }
    }

    /// (Your Machines) `origin` is a port of this Mac's that meant one site of another Mac and may mean another one from now on.
    func forget(origin: String) async {
        await ensureFolderLoaded()
        for profile in folder.keys where folder[profile]?[origin] != nil { removeFolderGrant(origin: origin, profileID: profile) }
        for session in sessionEntries.keys { sessionEntries[session]?[origin] = nil }
    }

    func taskDidEnd(_ session: AgentSessionID) {
        func sessionScoped(_ entries: [String: [AgentGrantScope: Entry]]) -> [String: [AgentGrantScope: Entry]] {
            var kept: [String: [AgentGrantScope: Entry]] = [:]
            for (origin, scoped) in entries { if let held = scoped[.session] { kept[origin] = [.session: held] } }
            return kept
        }
        if let entries = sessionEntries[session] { sessionEntries[session] = sessionScoped(entries) }
        if let lent = lentEntries[session] { lentEntries[session] = lent.mapValues(sessionScoped) }
    }

    func sessionDidEnd(_ session: AgentSessionID) {
        sessionEntries[session] = nil
        lentEntries[session] = nil
        lentProfiles[session] = nil
    }

    func reset() {
        sessionEntries = [:]
        lentEntries = [:]
        lentProfiles = [:]
        folder = [:]
        loadedStore = nil
        loading?.cancel()
        loading = nil
    }
}

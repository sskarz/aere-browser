//
//  AgentProtocols.swift
//  Aere Browser
//
//  (M18 Phase 0) The seams between the four agent areas. Each area implements one protocol in its own folder and puts
//  it into `AgentServices.shared` from its `install()`; nobody calls across areas except through these.
//
//    Bridge  ──AgentSessionProviding / AgentSessionHandle──▶  Sessions  ──AgentDriving──▶  Driver
//    Settings ▸ Agents  ──AgentConnecting──▶  Bridge
//    anyone  ──AgentPolicyReading──▶  Sessions (read-only view of grants, for Settings and the bridge)
//
//  The driver is policy-free: it performs what it is told on one tab. Only a session decides whether a call may run
//  (grants, hard blocks, pause / take over) and writes the audit log.
//

import Foundation

// MARK: - Driver (Agents/Driver, slot 1)

/// The safety checks for a batch step (its index) when its turn comes: for the page it finds, and for elements only found then.
typealias AgentLateStepCheck = @MainActor (Int, AgentStep) async throws -> Void

/// Policy-free perception and actions on one tab. Tabs are addressed by `AgentTabID`; refs are only valid for the
/// document they came from (a stale ref is `AgentError.Code.staleRef` with the nearest match as the next step).
@MainActor
protocol AgentDriving: AnyObject {
    /// The tab enters agent control: the driver adds its `aere-agent` world scripts (all frames) and the page-world
    /// console capture to this tab only (see `AgentPageScripts`). Idempotent.
    func attach(_ tab: AgentTabID) async throws
    /// The tab leaves agent control: scripts removed for future documents and disarmed in the current one, logs
    /// dropped. Idempotent; never throws.
    func detach(_ tab: AgentTabID) async

    /// `allowedFrameOrigins`: nil = text of every frame; otherwise frames whose `WKFrameInfo.securityOrigin` (normalized
    /// like `AgentTargetInfo.frameOrigin`) is not in the set are listed as a placeholder line without their text or
    /// refs (sessions keep ungranted cross-origin frames out of snapshots). The main frame follows the same rule.
    func read(_ tab: AgentTabID, mode: AgentSnapshotMode, ref: AgentRef?, allowedFrameOrigins: Set<String>?) async throws
        -> AgentSnapshot
    /// (2026-12-23) The same for a script: `AgentSnapshot.whole` holds everything, and `text` is never a diff.
    func readWhole(_ tab: AgentTabID, mode: AgentSnapshotMode, ref: AgentRef?, allowedFrameOrigins: Set<String>?) async throws
        -> AgentSnapshot
    /// `allowedFrameOrigins` as for `read`: matches inside an ungranted frame come back as that frame's placeholder line
    /// (no text, no refs). Also becomes the tab's filter for later action diffs, as a read's does.
    func find(_ tab: AgentTabID, query: String, allowedFrameOrigins: Set<String>?) async throws -> AgentSnapshot
    func click(_ tab: AgentTabID, ref: AgentRef) async throws -> AgentActionReply
    func type(_ tab: AgentTabID, ref: AgentRef, text: String, submit: Bool) async throws -> AgentActionReply
    /// (2026-12-22) The same with a double click, or changing only part of what a field holds; `hover` rests the pointer
    /// on an element, `drag` drops one element on another.
    func click(_ tab: AgentTabID, ref: AgentRef, double: Bool) async throws -> AgentActionReply
    func type(_ tab: AgentTabID, ref: AgentRef, text: String, submit: Bool, edit: AgentTextEdit) async throws -> AgentActionReply
    func hover(_ tab: AgentTabID, ref: AgentRef) async throws -> AgentActionReply
    func drag(_ tab: AgentTabID, ref: AgentRef, to: AgentRef, place: AgentDropPlace?) async throws -> AgentActionReply
    func fill(_ tab: AgentTabID, fields: [AgentFillField]) async throws -> AgentActionReply
    func select(_ tab: AgentTabID, ref: AgentRef, values: [String]) async throws -> AgentActionReply
    /// `key` like "Enter", "Escape", "Meta+A", "Shift+Tab".
    func key(_ tab: AgentTabID, _ key: String) async throws -> AgentActionReply
    func scroll(_ tab: AgentTabID, ref: AgentRef?, direction: AgentScrollDirection, amount: Double?) async throws
        -> AgentActionReply
    func wait(_ tab: AgentTabID, for condition: AgentWaitCondition, timeout: TimeInterval) async throws
        -> AgentActionReply
    func screenshot(_ tab: AgentTabID, ref: AgentRef?, boxes: Bool) async throws -> AgentScreenshot
    /// Runs `steps` in order, stops at the first failure, returns one diff at the end. `allowedFrameOrigins` as for
    /// `read`: read / find steps and the final diff leave ungranted frames' text out.
    func batch(_ tab: AgentTabID, steps: [AgentStep], allowedFrameOrigins: Set<String>?) async throws -> AgentActionReply
    /// (2026-12-22) The same; `checkLate` is asked about each step when its turn comes (names an earlier step brings up are still names), before the
    /// page is searched for it and again with the ref that was found. What it throws ends the batch there.
    func batch(_ tab: AgentTabID, steps: [AgentStep], allowedFrameOrigins: Set<String>?, checkLate: @escaping AgentLateStepCheck)
        async throws -> AgentActionReply
    /// (Integration) Puts a frame filter in effect for `tab` without reading: the diffs of later actions (click, type,
    /// fill, select, key, scroll, wait, inspect) leave ungranted frames' text out even on a tab never read. Sessions
    /// calls it before every such action. Same meaning as `read`'s `allowedFrameOrigins`.
    func setFrameFilter(_ allowedFrameOrigins: Set<String>?, for tab: AgentTabID) async throws
    func console(_ tab: AgentTabID, since: Int?) async throws -> AgentLogPage
    func network(_ tab: AgentTabID, since: Int?) async throws -> AgentLogPage
    /// (Review round) The same, leaving out entries from frames whose origin isn't in `allowedFrameOrigins` (as
    /// `read`; nil = every frame). Sessions call these.
    func console(_ tab: AgentTabID, since: Int?, allowedFrameOrigins: Set<String>?) async throws -> AgentLogPage
    func network(_ tab: AgentTabID, since: Int?, allowedFrameOrigins: Set<String>?) async throws -> AgentLogPage
    func inspect(_ tab: AgentTabID, ref: AgentRef) async throws -> String
    /// Describes `ref` without acting (frame origin from WebKit, field kind). Sessions calls it before every action on
    /// a ref (click, type, fill per field, select, scroll by ref) for the frame-origin grant check and the hard blocks
    /// (password / card / one-time-code fields are never typed into). Throws `.staleRef` like the actions.
    func target(_ tab: AgentTabID, ref: AgentRef) async throws -> AgentTargetInfo
    /// (2026-12-22) The ref of the one element called `name` ("Save", `button "Save"`, `"Edit" in "Order 1042"`), looked
    /// for only in frames whose origin is in `allowedFrameOrigins`, as something `use` can work with.
    /// Throws `.invalidArguments` saying what matches when it isn't exactly one, `.staleRef` when nothing does.
    /// `strict`: whole names only (a batch step looked up before the steps in front of it have run).
    func named(_ name: String, as use: AgentNameUse, in tab: AgentTabID, allowedFrameOrigins: Set<String>?, strict: Bool) async throws -> AgentRef
    /// Whether `ref` is still one of the elements called `name` (a batch step just before it runs).
    func isStillNamed(_ name: String, _ ref: AgentRef, as use: AgentNameUse, in tab: AgentTabID, allowedFrameOrigins: Set<String>?) async throws -> Bool
    /// Runs `js` in the `aere-agent` world (never the page world); the result as JSON text.
    func run(_ tab: AgentTabID, js: String) async throws -> String
    /// Folders the user granted for uploads, per tab (set by Agents/Sessions from its grants). nil or [] =
    /// the user is asked about every file. Uploads: `select(tab, ref: <file input ref>, values: [absolute file paths])`; the driver
    /// answers WebKit's open panel (`AgentDriverHooks.openPanel`) only with files that resolve (symlinks resolved,
    /// standardized) inside one of these folders, or that the user allowed for this upload.
    var uploadFolders: (@MainActor (AgentTabID) -> [URL])? { get set }
}

/// What a name given in place of a ref is looked up for.
nonisolated enum AgentNameUse: Sendable {
    case element
    /// Text or a value goes into it.
    case field
    /// Something is only read or looked at: a part of the page counts too (`main`, `region "Results"`).
    case area

    init(_ tool: AgentTool) {
        switch tool {
        case .type, .fill, .select: self = .field
        case .read, .screenshot, .inspect: self = .area
        default: self = .element
        }
    }
}

extension AgentDriving {
    /// Drivers that don't know frames (test fakes): the unfiltered log. `AgentDriver` filters by frame origin.
    func console(_ tab: AgentTabID, since: Int?, allowedFrameOrigins: Set<String>?) async throws -> AgentLogPage {
        try await console(tab, since: since)
    }

    func network(_ tab: AgentTabID, since: Int?, allowedFrameOrigins: Set<String>?) async throws -> AgentLogPage {
        try await network(tab, since: since)
    }

    /// Every frame's text (no frame filter).
    func read(_ tab: AgentTabID, mode: AgentSnapshotMode, ref: AgentRef?) async throws -> AgentSnapshot {
        try await read(tab, mode: mode, ref: ref, allowedFrameOrigins: nil)
    }

    /// Drivers that never fold (test fakes): what a read says is everything.
    func readWhole(_ tab: AgentTabID, mode: AgentSnapshotMode, ref: AgentRef?, allowedFrameOrigins: Set<String>?) async throws
        -> AgentSnapshot {
        try await read(tab, mode: mode, ref: ref, allowedFrameOrigins: allowedFrameOrigins)
    }

    /// Drivers without diffs have nothing to filter.
    func setFrameFilter(_ allowedFrameOrigins: Set<String>?, for tab: AgentTabID) async throws {}

    /// (2026-12-22) Drivers without the newer actions (test fakes) say so; a plain click or type is the older call.
    func click(_ tab: AgentTabID, ref: AgentRef, double: Bool) async throws -> AgentActionReply {
        guard !double else { throw Self.unsupported("double-click") }
        return try await click(tab, ref: ref)
    }

    func type(_ tab: AgentTabID, ref: AgentRef, text: String, submit: Bool, edit: AgentTextEdit) async throws -> AgentActionReply {
        guard edit == .replaceAll else { throw Self.unsupported("change part of a field") }
        return try await type(tab, ref: ref, text: text, submit: submit)
    }

    func hover(_ tab: AgentTabID, ref: AgentRef) async throws -> AgentActionReply { throw Self.unsupported("hover") }

    func drag(_ tab: AgentTabID, ref: AgentRef, to: AgentRef, place: AgentDropPlace?) async throws -> AgentActionReply {
        throw Self.unsupported("drag")
    }

    func batch(_ tab: AgentTabID, steps: [AgentStep], allowedFrameOrigins: Set<String>?, checkLate: @escaping AgentLateStepCheck)
        async throws -> AgentActionReply {
        try await batch(tab, steps: steps, allowedFrameOrigins: allowedFrameOrigins)
    }

    func named(_ name: String, as use: AgentNameUse, in tab: AgentTabID, allowedFrameOrigins: Set<String>?, strict: Bool) async throws -> AgentRef {
        AgentRef(rawValue: name)  // a driver that can't look names up judges it as it is
    }

    func named(_ name: String, as use: AgentNameUse, in tab: AgentTabID, allowedFrameOrigins: Set<String>?) async throws -> AgentRef {
        try await named(name, as: use, in: tab, allowedFrameOrigins: allowedFrameOrigins, strict: false)
    }

    func isStillNamed(_ name: String, _ ref: AgentRef, as use: AgentNameUse, in tab: AgentTabID, allowedFrameOrigins: Set<String>?) async throws -> Bool {
        true  // a driver that can't look names up judges it as it is
    }

    private static func unsupported(_ what: String) -> AgentError {
        AgentError(code: .unsupported, message: "This driver can't \(what).", nextStep: nil)
    }

    /// Fails closed until the driver describes refs: sessions then refuse typing / filling and check clicks against the
    /// page's origin only. The driver replaces this with its own.
    func target(_ tab: AgentTabID, ref: AgentRef) async throws -> AgentTargetInfo {
        throw AgentError(code: .unsupported, message: "This driver can't describe refs yet.",
                         nextStep: "Read the page again and try a different element.")
    }
}

// MARK: - Sessions (Agents/Sessions, slot 2)

/// The bridge's way in: one session per connection (or pane chat).
@MainActor
protocol AgentSessionProviding: AnyObject {
    /// Opens a session for `agent` (after the user allowed that agent; throws `.notAllowed` / `.agentsOff`).
    func openSession(for agent: AgentIdentity) async throws -> any AgentSessionHandle
    /// Ends a session: its tabs leave agent control (marking removed, scripts detached). Idempotent.
    func closeSession(_ id: AgentSessionID)
    var openSessionIDs: [AgentSessionID] { get }
}

/// Tool-level calls of one session. Every call is gated (grants, hard blocks, pause), audited, and shows on the tab
/// (ring, caption, agent cursor). The bridge maps a JSON tool call to `perform(_:)` 1:1.
@MainActor
protocol AgentSessionHandle: AnyObject {
    var id: AgentSessionID { get }
    var agent: AgentIdentity { get }
    /// Opens `url` in the session's tab (a new agent tab when `newTab` or none yet). Ungranted origins ask the user.
    func navigate(_ url: String, tab: AgentTabID?, newTab: Bool) async throws -> AgentActionReply
    /// The session's tabs (and, with signed-in sessions on, the tabs it was given).
    func tabs() async throws -> [AgentTabSummary]
    /// Any tool call (`AgentStep.tool`), gated, then handed to the driver.
    func perform(_ step: AgentStep) async throws -> AgentToolResult
    /// (2026-12-22) Whether reading the page now in `tab` (nil = the current one) needs no question to the person.
    func mayReadWithoutAsking(_ tab: AgentTabID?) -> Bool
    /// (2026-12-23) Opens the address of the page the user is looking at in a first tab of the session's own, when opening
    /// and reading it needs no question. Nil: it would (or the session has a tab, or there is no such page). `tool`: what the
    /// agent called, `read` or `page`.
    func openUsersAddress(for tool: AgentTool) async throws -> AgentActionReply?
}

/// Read-only view of grants (Settings ▸ Agents lists them; the bridge words its errors with them). Grants are only
/// ever made by an Aere-drawn card or the user typing the address, never by a tool call.
@MainActor
protocol AgentPolicyReading: AnyObject {
    func grantLevel(origin: String, profileID: UUID) -> AgentGrantLevel?
}

/// One stored (`folder`) grant, for Settings ▸ Agents' folder of sites.
nonisolated struct AgentStoredGrant: Codable, Sendable, Hashable {
    var profileID: UUID
    var origin: String
    var level: AgentGrantLevel
    var createdAt: Date
    /// nil = no expiry.
    var expiresAt: Date?
}

/// Settings ▸ Agents' folder of sites (`AgentServices.shared.grantEditor`). Only Aere's own UI calls this, after a
/// user edit (never a tool call, never the bridge). Also serves the settings area's request R1 (one protocol for both).
@MainActor
protocol AgentGrantEditing: AnyObject {
    /// nil = every profile.
    func storedGrants(profileID: UUID?) async -> [AgentStoredGrant]
    /// Inserts or replaces (profile, origin): changes the level / expiry of a folder grant, or adds one the user typed in
    /// Settings. Throws `AgentError` when refused (an origin that isn't a web origin, a hard-blocked site); a
    /// non-throwing implementation also conforms.
    func setStoredGrant(_ grant: AgentStoredGrant) async throws
    func removeStoredGrant(origin: String, profileID: UUID) async
}

/// Settings ▸ Agents' activity log (`agent_audit`, 30 days). Typed text is never stored.
@MainActor
protocol AgentAuditReading: AnyObject {
    /// Newest first; `before` pages backwards.
    func auditEntries(profileID: UUID?, before: Date?, limit: Int) async -> [AgentAuditEntry]
    /// The whole log (or one profile's) as JSON Lines, for "Export…".
    func exportAudit(profileID: UUID?) async -> Data
    /// Deletes entries at or after `since` (nil = all), e.g. from Clear Browsing Data with "Agent activity" ticked.
    func clearAudit(since: Date?) async
}

// MARK: - Connecting agents (Agents/Bridge, slot 3; shown by Agents/Settings, slot 4)

/// A coding agent Aere can be added to (one-click setup in Settings ▸ Agents ▸ Connect).
nonisolated enum AgentConnectTarget: String, Codable, Sendable, CaseIterable {
    /// `geminiCLI` stays for decoding and for files written before Antigravity replaced it; it is no longer listed.
    /// (Agents redesign PR 1) Cursor is gone. Nothing decodes a target from storage (a Connect key keeps its target as a
    /// plain string). The Connect key Aere once wrote into `~/.cursor/mcp.json` is revoked at every launch
    /// (`AgentClientTokens.revokeRetiredTargets`), so it no longer works; Aere never writes, reads or lists Cursor's
    /// files again.
    case claudeCode, codex, geminiCLI, antigravity

    /// (Antigravity, beta 21) The agents Settings lists. Gemini CLI is deprecated (Google moved it to Antigravity), so it
    /// isn't offered any more; Antigravity takes its place.
    static var allCases: [AgentConnectTarget] { [.claudeCode, .codex, .antigravity] }

    /// The roster's name (`AereAgent`), so every list says the same; Gemini CLI is only in old files.
    var displayName: String {
        if self == .geminiCLI { return "Gemini CLI" }
        return AereAgent(target: self)?.displayName ?? rawValue
    }
}

/// What a connect would change, shown before the user confirms.
nonisolated struct AgentConnectPreview: Codable, Sendable, Hashable {
    var target: AgentConnectTarget
    /// The config file written (`~/.codex/config.toml`, …), or nil when a command does it.
    var filePath: String?
    /// The command run instead (`claude mcp add --scope user aere -- <helper> mcp`), as arguments.
    var command: [String]?
    /// The lines added or changed, for people.
    var changeText: String
    /// Already set up the same way (applying changes nothing).
    var isAlreadyConnected: Bool
}

nonisolated struct AgentConnectTargetStatus: Codable, Sendable, Hashable {
    var target: AgentConnectTarget
    /// The agent's program or config folder was found.
    var isInstalled: Bool
    var isConnected: Bool
    /// Not connected, but an entry, a skill or a key of Aere's is still there (the entry was deleted by hand, say).
    var hasLeftovers = false
}

/// Settings ▸ Agents' way to the one-click setup. Nothing is written before `apply` (called only after the user
/// confirmed the preview in Aere's UI); existing entries and comments in the files are kept.
@MainActor
protocol AgentConnecting: AnyObject {
    func targets() async -> [AgentConnectTargetStatus]
    func preview(_ target: AgentConnectTarget) async throws -> AgentConnectPreview
    func apply(_ preview: AgentConnectPreview) async throws
    /// Writes Aere's `SKILL.md` for `target`; returns where.
    func installSkill(for target: AgentConnectTarget) async throws -> String
    /// Whether Aere's skill (and its `aere` wrapper) is already in `target`'s skills folder. Settings ▸ Agents installs it
    /// by itself for a connected agent that lacks it, so nobody has to press "Install skill".
    func hasSkill(for target: AgentConnectTarget) async -> Bool
    /// Takes out what Connect put in: Aere's own entry in the agent's settings, its skills and its keys. Everything else stays.
    /// Throws when the entry couldn't go; returns what the person should know about a skill (it couldn't go, or is in the Trash).
    func disconnect(_ target: AgentConnectTarget) async throws -> String?
}

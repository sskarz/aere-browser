//
//  AgentSessionContracts.swift
//  Aere Browser
//
//  (M18 Phase 2) The seam between the two halves of Agents/Sessions:
//    sessions (`AgentSession` / `AgentSessionManager`)  ──AgentSafetyChecking──▶  safety (`AgentSafety`)
//    safety  ──AgentSessionDirectory──▶  sessions (who is behind a tab's `agentControl.sessionID`)
//  A session asks `authorize` / `authorizeNavigation` before every driver call (every step of a batch), and calls
//  `audit` after each, allowed or not. With no checker set a session refuses every call (fails closed).
//

import Foundation

/// What safety needs to know about the session behind a call or a tab (implemented by `AgentSession`).
@MainActor
protocol AgentSessionContext: AnyObject {
    var id: AgentSessionID { get }
    var agent: AgentIdentity { get }
    /// The profile the session's tabs live in: the Agent profile, or the user's own with signed-in sessions on.
    var profileID: UUID { get }
    /// The session opens its tabs in the user's own profile ("Let agents use my signed-in sessions" + consent).
    var usesSignedInSessions: Bool { get }
    /// The current task. `task`-scoped grants end when it changes: the user stopped the agent (⌘., Esc twice, Stop),
    /// or the session made no call for `AgentSessionContextRules.taskIdleTimeout`.
    var taskID: UUID { get }
    /// (Your Machines, step 4b) The other Mac its agent runs on (`RemoteGuests`); nil: this one.
    var guestOf: UUID? { get }
}

extension AgentSessionContext {
    var guestOf: UUID? { nil }
}

nonisolated enum AgentSessionContextRules {
    /// A task ends after this long without a call from its session.
    static let taskIdleTimeout: TimeInterval = 15 * 60
}

/// Session lookup for safety (set by `AgentSessionManager.install()`).
@MainActor
enum AgentSessionDirectory {
    static var context: (@MainActor (AgentSessionID) -> (any AgentSessionContext)?)?

    static func session(_ id: AgentSessionID) -> (any AgentSessionContext)? { context?(id) }
    /// Every live session (Settings edits of a folder grant refresh their strict lists).
    static var all: (@MainActor () -> [any AgentSessionContext])?

    static func sessions() -> [any AgentSessionContext] { all?() ?? [] }
    /// (Integration) Posted on the main queue when a session opens or closes (Settings ▸ Agents ▸ Active sessions).
    static let didChangeNotification = Notification.Name("aere.agents.sessionsDidChange")
}

/// Why a call was allowed: the origin it was checked against and the grant that covered it (all nil for calls that
/// need none, such as `tabs`).
nonisolated struct AgentAuthorization: Sendable, Equatable {
    var origin: String?
    var level: AgentGrantLevel?
    var scope: AgentGrantScope?

    static let notNeeded = AgentAuthorization(origin: nil, level: nil, scope: nil)
}

/// Safety as seen by sessions (implemented by `AgentSafety`).
@MainActor
protocol AgentSafetyChecking: AnyObject {
    /// Before a tool runs on `tab` (each step of a batch on its own; `navigate` goes through `authorizeNavigation`).
    /// Read tools need a read grant on the page's origin, acts an act grant; refs are checked against their frame's
    /// origin; hard blocks (password / card / one-time-code fields, blocked pages, private windows, watch mode) refuse
    /// whatever the grants. An ungranted origin may show the guarded grant card and wait for the answer. Throws
    /// `AgentError` (`.notGranted`, `.blocked`, …) with a next step.
    func authorize(_ step: AgentStep, on tab: WebKitTab, session: any AgentSessionContext) async throws
        -> AgentAuthorization
    /// (2026-12-22) The same once `covered` is what the page itself was just authorized for: every check runs again (blocked
    /// pages, watch mode, the refs' frames and fields); only the page's own grant isn't asked for or spent a second time.
    func authorize(_ step: AgentStep, on tab: WebKitTab, session: any AgentSessionContext, covered: AgentAuthorization?) async throws
        -> AgentAuthorization
    /// Before a session loads `url` (in `tab`, or a new agent tab when nil): hard blocks, then a read grant on the
    /// destination (asking with the card when missing).
    func authorizeNavigation(to url: URL, in tab: WebKitTab?, session: any AgentSessionContext) async throws
        -> AgentAuthorization
    /// One audit row per call, allowed or refused. Typed text is never stored, only its length and field kind.
    func audit(_ step: AgentStep, on tab: WebKitTab?, session: any AgentSessionContext, decision: String,
               authorization: AgentAuthorization?)
    /// Origins whose frames a `read` / `find` of `session` may return text from: every origin the session holds read (or
    /// act) on in its profile (once / task / session / unexpired folder), plus the origins the call on `tab` was authorized for
    /// (a `once` grant is spent by the call that used it). Passed to the driver as `allowedFrameOrigins`; computed per call, so a grant
    /// added later appears.
    func readableOrigins(on tab: WebKitTab, session: any AgentSessionContext, including authorization: AgentAuthorization?)
        -> Set<String>
    /// (2026-12-22) Whether the session holds a read (or act) grant on `origin` that outlives the call. Never asks.
    func hasReadGrant(_ origin: String, on tab: WebKitTab, session: any AgentSessionContext) -> Bool
    /// (2026-12-12) The `page` tool: before the text of the USER's page (`tab`, the front tab of their own window, at
    /// `url`) is read. Private windows and hard-blocked pages are refused; otherwise a read grant on the page's origin,
    /// asking with the card (shown in the user's window) when missing, exactly as for a page the agent opened.
    func authorizeUserPage(_ url: URL, on tab: WebKitTab, session: any AgentSessionContext) async throws -> AgentAuthorization
    /// (2026-12-12) The `history` tool: a read grant on the reserved key `AgentOrigin.historyKey(profileID:)`, asking "<Agent> wants to
    /// search your history" when missing (the card near `tab`, the user's front tab). Throws `.notGranted` when declined.
    func authorizeHistory(near tab: WebKitTab?, profileID: UUID, session: any AgentSessionContext) async throws -> AgentAuthorization
    /// (2026-12-12, review) Whether the `browser` tool may include the text the user selected on a page of `origin`:
    /// only once the user let this agent read their page there (the `page` grant). Never asks.
    func maySeeUserSelection(origin: String, profileID: UUID, session: any AgentSessionContext) -> Bool
    /// (2026-12-12) One audit row of a user-context call (`browser` / `page` / `history`), worded by the session: kinds
    /// and byte counts, never the text.
    func auditUserContext(_ tool: AgentTool, origin: String?, action: String, decision: String,
                          authorization: AgentAuthorization?, session: any AgentSessionContext)
    /// The user took over (or stopped) `tab`: grant cards waiting on it are dismissed (the waiting call is `.paused`).
    func tabWasPaused(_ tab: UUID)
    /// The session's task ended (stop / idle): `task` and `once` grants go.
    func taskDidEnd(_ session: AgentSessionID)
    /// The session ended: its `task`, `once` and `session` grants, cards and strict-mode lists go.
    func sessionDidEnd(_ session: AgentSessionID)
}

extension AgentSafetyChecking {
    func authorize(_ step: AgentStep, on tab: WebKitTab, session: any AgentSessionContext, covered: AgentAuthorization?) async throws
        -> AgentAuthorization {
        try await authorize(step, on: tab, session: session)
    }

    func hasReadGrant(_ origin: String, on tab: WebKitTab, session: any AgentSessionContext) -> Bool {
        readableOrigins(on: tab, session: session, including: nil).contains(origin)
    }
}

@MainActor
enum AgentSafetyServices {
    /// Set by `AgentSafety.install()`.
    static var checker: (any AgentSafetyChecking)?
}

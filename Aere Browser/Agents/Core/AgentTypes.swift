//
//  AgentTypes.swift
//  Aere Browser
//
//  (M18 Phase 0) The shared value types of agentic browsing (docs/features/m18-agents-groundwork.md). Everything here
//  is a plain Codable / Sendable value, so the bridge can map a JSON tool call onto it 1:1 and back.
//
//  Layering (each layer only calls the one below it):
//    Bridge (socket, MCP, CLI: `Agents/Bridge/`)  →  Sessions (grants, audit, marking, agent profile:
//    `Agents/Sessions/`)  →  Driver (policy-free perception and actions on one tab: `Agents/Driver/`).
//  Settings ▸ Agents (`Agents/Settings/`) talks to the bridge's `AgentConnecting` only.
//
//  Owned by the Lead after Phase 0: change it in its own commit and tell the area teams.
//

import Foundation

// MARK: - Identifiers

/// A tab an agent addresses: the sidebar item id (`SidebarItem.id.uuidString`, the same as the tab id).
nonisolated struct AgentTabID: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible {
    let rawValue: String
    init(rawValue: String) { self.rawValue = rawValue }
    init(_ id: UUID) { rawValue = id.uuidString }
    var uuid: UUID? { UUID(uuidString: rawValue) }
    var description: String { rawValue }
}

/// An element reference from a snapshot (`b7`, `t14`, `f2b4`, …). Stable for the document's life; the driver maps it
/// back to the element inside its own content world. (2026-12-22) A call may carry what the element is called instead
/// (`button "Save"`, see `AgentDriving.named`): the session turns it into a real ref before anything is checked or done.
nonisolated struct AgentRef: RawRepresentable, Hashable, Codable, Sendable, ExpressibleByStringLiteral,
                             CustomStringConvertible {
    let rawValue: String
    init(rawValue: String) { self.rawValue = rawValue }
    init(stringLiteral value: String) { rawValue = value }
    var description: String { rawValue }
}

/// One agent session (one bridge connection, or one chat in the Agent pane).
nonisolated struct AgentSessionID: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible {
    let rawValue: String
    init(rawValue: String) { self.rawValue = rawValue }
    static func make() -> AgentSessionID { AgentSessionID(rawValue: UUID().uuidString) }
    var description: String { rawValue }
}

/// Who is driving: shown on screen ("Claude Code is browsing"), stored in the audit log.
nonisolated struct AgentIdentity: Hashable, Codable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// A coding agent through `aere mcp`.
        case mcp
        /// A shell through `aere <command>`.
        case cli
        /// A chat in Aere's own Agent pane (Phase 5).
        case pane
    }

    /// For people: "Claude Code", "Codex", … (from MCP `clientInfo.name`, cleaned and capped by the bridge).
    var displayName: String
    /// Stable id of the client program (MCP `clientInfo.name` lower-cased, or the pane agent's id).
    var clientID: String
    var kind: Kind
    /// The client's own version string, when it said.
    var version: String?
    /// (SEC-H3) No Connect key vouches for the client: an MCP client that only named itself (" (unverified)") or a
    /// key-less `aere` command line / script session. Never offered a tab of the person's (`lendChoices`, `lend`).
    var isUnverified: Bool = false
}

// MARK: - Grants

/// What an agent may do on an origin: read it, or read and act (click, type, submit).
nonisolated enum AgentGrantLevel: String, Codable, Sendable, CaseIterable {
    case read
    case act
}

/// How long a grant lasts. Only `folder` is stored (`agent_grants`, schema v29, with an optional expiry); the others
/// live in the session.
nonisolated enum AgentGrantScope: String, Codable, Sendable, CaseIterable {
    case once
    case task
    case session
    case folder
}

// MARK: - Targets (sessions' hard blocks and frame check)

/// What kind of field a ref is. The driver detects it in its own world with the password / address scripts' rules:
/// `type=password` (also one that was a password field earlier in the document), any `cc-*` autocomplete token or a
/// card-like name / label / placeholder (card number, CVC / CVV / CSC, expiry), `autocomplete=one-time-code` or an
/// OTP-like name / label ("otp", "one-time", "verification code", "2fa", "totp", "sms code").
nonisolated enum AgentFieldKind: String, Codable, Sendable {
    /// Not something text goes into (a button, a link, a checkbox, …).
    case none
    /// An ordinary text field, textarea or contenteditable.
    case text
    case password
    case card
    case oneTimeCode
}

/// Where a ref lives and what it is (`AgentDriving.target`). Never page text: the origin is the frame's
/// `WKFrameInfo.securityOrigin`.
nonisolated struct AgentTargetInfo: Codable, Sendable, Hashable {
    var ref: AgentRef
    /// "https://a.example" / "http://127.0.0.1:8080" (scheme://host[:port], default ports dropped); nil when WebKit
    /// gave no origin (opaque / sandboxed frame).
    var frameOrigin: String?
    var isMainFrame: Bool
    var fieldKind: AgentFieldKind
}

// MARK: - Tools

/// Snapshot modes: `overview` (default), `interactive` (controls only), `text` (what the page says, without refs), `full`
/// (an overview with nothing folded or cut), `rows` (2026-12-23: a table, a list or a CSV file as JSON, for scripts).
nonisolated enum AgentSnapshotMode: String, Codable, Sendable, CaseIterable {
    case overview
    case interactive
    case text
    case full
    case rows
}

/// Every tool the front doors offer (MCP tool names, CLI command names, `AgentStep.tool`).
nonisolated enum AgentTool: String, Codable, Sendable, CaseIterable {
    case navigate, read, find, click, type, fill, select, key, scroll, wait, tabs, screenshot
    case batch, console, network, inspect, handoff, run
    /// (2026-12-22) The pointer resting on an element (menus and tips that open on hover), and one element dragged onto
    /// another.
    case hover, drag
    /// (2026-12-12, owner: "agents can figure out context for themselves") The user's own context, looked up by the
    /// agent instead of sent with a message: what the user has open (`browser`), the text of the page they are looking
    /// at (`page`, gated like any read) and a search of their history (`history`, its own grant). Never an agent tab,
    /// never a private window.
    case browser, page, history

    /// Tools that change nothing on the page (MCP `readOnlyHint`).
    var isReadOnly: Bool {
        switch self {
        case .read, .find, .wait, .tabs, .screenshot, .console, .network, .inspect, .browser, .page, .history: true
        default: false
        }
    }

    /// The user-context tools: they read the user's own window and history, not one of the session's tabs.
    var isUserContext: Bool { self == .browser || self == .page || self == .history }
}

nonisolated enum AgentScrollDirection: String, Codable, Sendable {
    case up, down, left, right
}

/// (2026-12-22) Where something dragged is dropped on its target: its leading or trailing edge (to order a list).
nonisolated enum AgentDropPlace: String, Codable, Sendable {
    case before, after
}

/// (2026-12-22) What typing does with what the field already holds.
nonisolated enum AgentTextEdit: Sendable, Hashable {
    case replaceAll
    case append
    /// These words, which must be in the field exactly once.
    case replacing(String)
}

/// One field of a `fill`.
nonisolated struct AgentFillField: Codable, Sendable, Hashable {
    var ref: AgentRef
    var value: String
}

/// What a `wait` waits for. `navigation`: the next main-frame commit; `quiet`: the DOM settles; `text` / `ref`: the
/// text or element appears; `time`: `value` seconds.
nonisolated struct AgentWaitCondition: Codable, Sendable, Hashable {
    enum Kind: String, Codable, Sendable { case navigation, quiet, text, ref, time }
    var kind: Kind
    var value: String?
}

/// One tool call, flat, so a JSON call maps onto it field by field (`{"tool":"click","ref":"b7"}`). Unused fields
/// stay nil. `batch` carries `steps`.
nonisolated struct AgentStep: Codable, Sendable, Hashable {
    var tool: AgentTool
    var tab: AgentTabID?
    var ref: AgentRef?
    var url: String?
    var text: String?
    var submit: Bool?
    var fields: [AgentFillField]?
    var values: [String]?
    var key: String?
    var direction: AgentScrollDirection?
    var amount: Double?
    var wait: AgentWaitCondition?
    var timeout: TimeInterval?
    var query: String?
    var mode: AgentSnapshotMode?
    var boxes: Bool?
    var since: Int?
    var js: String?
    var newTab: Bool?
    var steps: [AgentStep]?
    /// `history`: how many visits at most (default 20, at most 50).
    var limit: Int?
    /// (2026-12-22) `click`: a double click.
    var double: Bool?
    /// (2026-12-22) `drag`: what `ref` is dropped on, and where on it (its middle when nil).
    var to: AgentRef?
    var place: AgentDropPlace?
    /// (2026-12-22) `type`: add `text` at the end of what the field holds, or put it in place of these words (which must
    /// be there once), instead of replacing everything.
    var append: Bool?
    var replace: String?
    /// (2026-12-23) `read`, set by Aere for a script: the answer carries the whole page beside the short form, and is never
    /// a list of changes. A script that looks for something in what it read must not be shown a part of it.
    var whole: Bool?

    init(tool: AgentTool) { self.tool = tool }

    /// `type`: what happens to the text already there.
    var textEdit: AgentTextEdit {
        if let replace, !replace.isEmpty { return .replacing(replace) }
        return append == true ? .append : .replaceAll
    }
}

// MARK: - Replies

/// The answer to every action: one effect line ("ok click b7 → nav … (412 ms)"), the snapshot diff when it is smaller
/// than a full snapshot, the snapshot revision after the action, and how long Aere took.
nonisolated struct AgentActionReply: Codable, Sendable, Hashable {
    var effect: String
    var diff: String?
    var revision: Int?
    var elapsedMilliseconds: Int
    /// The action caused a main-frame navigation.
    var navigated: Bool = false
}

/// A `read` / `find` answer: Aere's snapshot text (or a diff against `baseRevision`).
nonisolated struct AgentSnapshot: Codable, Sendable, Hashable {
    var text: String
    var revision: Int
    var mode: AgentSnapshotMode
    /// Set when `text` is a diff against this revision.
    var baseRevision: Int?
    /// (2026-12-23) For a script (`AgentStep.whole`): the same read with nothing folded or cut.
    var whole: String?
}

/// A `screenshot`: PNG bytes (≤ 1,280 px wide unless cropped to a ref) and, when asked, the numbered boxes drawn.
nonisolated struct AgentScreenshot: Codable, Sendable, Hashable {
    var png: Data
    var pixelWidth: Int
    var pixelHeight: Int
    var boxes: [AgentBox]?
}

/// A numbered box drawn on a screenshot, in the screenshot's pixels.
nonisolated struct AgentBox: Codable, Sendable, Hashable {
    var number: Int
    var ref: AgentRef
    var x: Double
    var y: Double
    var width: Double
    var height: Double
}

/// One line of console or network output (developer data; agent tabs only, memory only).
nonisolated struct AgentLogEntry: Codable, Sendable, Hashable {
    var sequence: Int
    var at: Date
    /// `log` / `warn` / `error` / `exception` for the console; the resource type for the network.
    var kind: String
    var text: String
}

/// A page of log entries; `next` is the `since` value for the following call.
nonisolated struct AgentLogPage: Codable, Sendable, Hashable {
    var entries: [AgentLogEntry]
    var next: Int
    /// Entries dropped from the ring buffer before `since`.
    var dropped: Int = 0
}

/// One row of `tabs`.
nonisolated struct AgentTabSummary: Codable, Sendable, Hashable {
    var tab: AgentTabID
    var title: String
    var url: String?
    var isActive: Bool
    var isAgentControlled: Bool
    /// (Review round 2026-12-11, #1696) The tab is asleep (unloaded to save memory): the next call on it wakes it
    /// (the page reloads, so refs from before are stale). nil = awake.
    var isAsleep: Bool? = nil
}

/// What a session call returns (one case per kind of tool answer).
nonisolated enum AgentToolResult: Codable, Sendable, Hashable {
    case reply(AgentActionReply)
    case snapshot(AgentSnapshot)
    case screenshot(AgentScreenshot)
    case log(AgentLogPage)
    case tabs([AgentTabSummary])
    case text(String)
}

// MARK: - Errors

/// Every failure says what to do next ("b7 is covered by b12 'Accept cookies': click b12 first").
nonisolated struct AgentError: Error, Codable, Sendable, Hashable, CustomStringConvertible {
    enum Code: String, Codable, Sendable {
        /// Settings ▸ Agents is off.
        case agentsOff
        /// The user hasn't allowed this agent yet, or said no.
        case notAllowed
        case noSession
        case noSuchTab
        /// The ref is from an older document or snapshot.
        case staleRef
        /// Something covers the element.
        case covered
        /// The element is disabled, inert or hidden.
        case notInteractable
        /// The origin has no grant (or only `read` for an act).
        case notGranted
        /// A hard block (password field, payment page, private window, …), whatever the grants.
        case blocked
        case timeout
        /// The user took over or pressed stop.
        case paused
        case cancelled
        case invalidArguments
        case unsupported
        case pageError
        case internalError
    }

    var code: Code
    var message: String
    /// The next step for the agent, in one sentence.
    var nextStep: String?

    var description: String { nextStep.map { "\(message) \($0)" } ?? message }
}

// MARK: - Audit

/// One `agent_audit` row (schema v29; kept 30 days). Typed text is never stored: `action` holds its length and field
/// kind only.
nonisolated struct AgentAuditEntry: Codable, Sendable, Hashable {
    var id: Int64?
    var profileID: UUID
    var sessionID: AgentSessionID
    /// `AgentIdentity.displayName` at the time.
    var agent: String
    var at: Date
    var tool: AgentTool
    var origin: String?
    var action: String
    /// `allowed`, `denied:<reason>`, `asked:<answer>`, …
    var decision: String
    var grantScope: AgentGrantScope?
}

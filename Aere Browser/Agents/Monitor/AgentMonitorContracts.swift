//
//  AgentMonitorContracts.swift
//  Aere Browser
//
//  (M18b) The seam between the two halves of Agents/Monitor:
//    attention (sessions → `AgentMonitorCenter`: which sessions run a task, their tab, step caption, cursor, attention
//               state; the Scribble marks; tab-row red dot; Dock badge; system notification)
//    monitor   (`AgentMonitorCenter` → the floating panel: live lens of the tab, cursor, caption, name + ring, buttons,
//               thumbnails, fold to pill; it hosts attention's marks through `AgentMonitorFactory.attentionOverlay`)
//  Neither half edits this file; changes go through the area orchestrator.
//
//  Zero cost rule: while no entry exists nothing of the monitor or the marks runs (no panel, display link, timer or
//  observer work). Incognito sessions never get an entry.
//

import AppKit
import Foundation

/// Why a session needs the user.
nonisolated struct AgentNeedsYou: Equatable, Sendable {
    nonisolated enum Kind: String, Equatable, Sendable {
        /// A guarded grant card waits for an answer ("Needs you: allow github.com?").
        case grant
        /// The agent called `handoff` (log in, CAPTCHA) and waits for the user.
        case handoff
        /// The agent tried a password, card or one-time-code field Aere never types into.
        case blockedField
        /// A download waits for the user's answer.
        case download
        /// A consent the user must give themselves (signed-in sessions, OAuth / payment / security page refused).
        case consent
    }

    var kind: Kind
    /// One short line for the note card, already in final words ("Needs you: allow github.com?"), ≤ 60 characters.
    var note: String
}

/// What the monitor and the marks show for one session.
nonisolated enum AgentAttentionState: Equatable, Sendable {
    /// A task runs and nothing waits for the user (the window mark boils).
    case working
    /// The user has to act (red circle, blinking caret under the note card, tab-row dot, Dock badge, notification).
    case needsYou(AgentNeedsYou)
    /// The task finished (scribbled tick, then fades to the pill and goes).
    case done
    /// The task failed (ink ×, `reason` in one line).
    case failed(reason: String)

    var needsUser: Bool { if case .needsYou = self { true } else { false } }
}

/// One session whose task runs (or just ended) as the monitor lists it.
nonisolated struct AgentMonitorEntry: Equatable, Sendable {
    var sessionID: AgentSessionID
    /// "Claude Code" (`AgentIdentity.displayName`).
    var agentName: String
    /// The session's ring colour, `#RRGGBB` (same as `AgentControlState.colorHex`).
    var colorHex: String
    /// The tab the agent acts in now (the last tab a step ran in); nil before its first tab exists.
    var tabID: UUID?
    /// One line for the current / last step, e.g. "Clicking “Sign in”", "Reading github.com".
    var caption: String
    var state: AgentAttentionState
    /// The user took over / paused the tab (`AgentControlState.isPaused`).
    var isPaused: Bool
    /// When the task started (first call); the monitor orders thumbnails by it.
    var startedAt: Date
}

/// The one source of truth for the monitor. Attention writes it (fed by sessions); the monitor and the marks read it.
@MainActor
final class AgentMonitorCenter {
    static let shared = AgentMonitorCenter()

    /// Posted on the main queue after any entry changed (userInfo["session"] = the AgentSessionID rawValue String when one
    /// entry changed; absent when several did).
    static let didChangeNotification = Notification.Name("aere.agents.monitorDidChange")
    /// Posted when the driver showed its cursor in an agent tab (userInfo: "tab" = UUID, "point" = NSValue of a
    /// CGPoint in the web view's own coordinates, flipped, top-left origin).
    static let cursorNotification = Notification.Name("aere.agents.monitorCursor")

    /// Entries in start order (oldest first).
    private(set) var entries: [AgentMonitorEntry] = []

    var hasEntries: Bool { !entries.isEmpty }

    func entry(for session: AgentSessionID) -> AgentMonitorEntry? {
        entries.first { $0.sessionID == session }
    }

    /// Adds or replaces the entry of `entry.sessionID` (posts only when something changed).
    func upsert(_ entry: AgentMonitorEntry) {
        if let index = entries.firstIndex(where: { $0.sessionID == entry.sessionID }) {
            guard entries[index] != entry else { return }
            entries[index] = entry
        } else {
            entries.append(entry)
        }
        post(entry.sessionID)
    }

    /// Changes one entry in place (no-op when it doesn't exist or nothing changed).
    func update(_ session: AgentSessionID, _ change: (inout AgentMonitorEntry) -> Void) {
        guard let index = entries.firstIndex(where: { $0.sessionID == session }) else { return }
        var copy = entries[index]
        change(&copy)
        guard copy != entries[index] else { return }
        entries[index] = copy
        post(session)
    }

    func remove(_ session: AgentSessionID) {
        guard let index = entries.firstIndex(where: { $0.sessionID == session }) else { return }
        entries.remove(at: index)
        post(session)
    }

    /// The driver showed its cursor at `point` (web view coordinates, flipped) in `tabID`.
    func cursor(at point: CGPoint, tabID: UUID) {
        NotificationCenter.default.post(name: Self.cursorNotification, object: self,
                                        userInfo: ["tab": tabID, "point": NSValue(point: point)])
    }

    /// Tests: forget every entry (posts once when there were any).
    func resetForTests() {
        guard !entries.isEmpty else { return }
        entries = []
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    private func post(_ session: AgentSessionID) {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self,
                                        userInfo: ["session": session.rawValue])
    }
}

/// The attention marks drawn over the monitor (panel and pill). Attention subclasses it; the monitor creates one per
/// surface through `AgentMonitorFactory.attentionOverlay`, sizes it to fill the surface (it may draw outside the
/// card's rough box by `outset`), and calls `apply` on every entry or fold change. Click-through, not accessible as a
/// control (its own labels may set accessibility values for tests).
@MainActor
class AgentAttentionOverlayView: NSView {
    /// How far the marks may draw outside the card's box (the red circle); the monitor leaves this margin.
    class var outset: CGFloat { 0 }

    /// `entry` nil = nothing to show (stops every animation). `folded` = the pill. `cardRect` = the card's box in this
    /// view's coordinates (the circle goes around it, the note card above it). `reduceMotion` = same marks, no motion.
    func apply(_ entry: AgentMonitorEntry?, folded: Bool, cardRect: NSRect, reduceMotion: Bool) {}

    /// Whether the unfolded card gets the note / failure card (over the top of the page). False for a card without a
    /// page: it says the same in its own caption line (`AgentMonitorCardView.message(for:)`).
    var showsNote = true

    /// Whether Stop is at the right end of the header (or of the pill): the small mark lies left of it.
    var hasStop = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
enum AgentMonitorFactory {
    /// Set by attention's install; nil = the monitor shows no marks (a plain `AgentAttentionOverlayView`).
    static var attentionOverlay: (@MainActor () -> AgentAttentionOverlayView)?

    static func makeAttentionOverlay() -> AgentAttentionOverlayView {
        attentionOverlay?() ?? AgentAttentionOverlayView(frame: .zero)
    }
}

//
//  AgentHooks.swift
//  Aere Browser
//
//  (M18 Phase 0) Every place the shared core (Engine/, BrowserShell/, Features/Sidebar, Workspace, Passwords,
//  Addresses, WebContent) calls into Agents. The area teams set these closures from their `install()`; they never edit
//  those folders. Each hook is tiny and guarded: with no agent-controlled tab (`TabWebState.agentControl == nil`) or
//  the closure unset, the core behaves exactly as before. The table of hooks is in
//  docs/features/m18-agents-groundwork.md.
//

import AppKit
import Foundation
import WebKit

// MARK: - Agent control state (TabWebState.agentControl)

/// A tab under an agent's control. Set and cleared by Agents/Sessions only; nil on every other tab. While set: the
/// row, page card and address pill call their `AgentMarkingHooks` decorators, the navigation gate is consulted,
/// autofill is off and the tab never sleeps.
nonisolated struct AgentControlState: Equatable, Sendable {
    var sessionID: AgentSessionID
    /// "Claude Code" (`AgentIdentity.displayName`).
    var agentName: String
    /// The session's ring colour, `#RRGGBB`.
    var colorHex: String
    /// The user took over (or pressed stop); the agent's calls wait or fail with `.paused`.
    var isPaused: Bool = false
    /// Watch mode: the tab must be in front while the agent acts (banking, medical, government sites).
    var watchMode: Bool = false
    /// The agent is between tasks (its chat turn ended, or no call for a while): the page shows no "is browsing" chip.
    var isIdle: Bool = false
    /// (Lend a tab) Set on a tab the person lent to the session (its own id) and on the tabs its pages opened (the lent
    /// tab's id; `WebKitTab.inheritAgentControl` copies it): such a tab runs on the person's own data, so only the grants
    /// kept for that lent tab count on it (`AgentGrants`), it never gets "Always" grants, `run` or upload folders, it
    /// still asks before it leaves a page (`isAgentsOwnTab`), and it goes back to the person with the lent tab. Nil on
    /// the agent's own tabs.
    var lentTabID: UUID?
    /// (Lend a tab, review 3) The PERSON paused the tab: a real click or key in its page
    /// (`AgentSessionManager.userDidInput`), the Take over / Pause buttons (`AgentSessionManager.takeOver(tab:)`) or
    /// Stop. Never set by the agent's own `handoff`, which pauses the tab too. Cleared on Give back. A pop-up opened from
    /// a lent tab has it only when the person's own click opened it (`AgentSafety.tabDidOpenChild`). Only while it is set
    /// on a paused lent tab is what the tab does the person's own browsing (`AgentSafety.isPersonBrowsing`).
    var personHasControl: Bool = false

    var isLent: Bool { lentTabID != nil }
}

extension TabWebState {
    /// (Review round 2026-12-11, #1696) Whether the agent rules let hibernation, the background-tab budget, the glance
    /// rule, the 30-minute sweep and memory pressure unload this tab: any tab no session holds, and an agent tab once
    /// its hold (`agentAwakeUntil`: a call on it, the session's current tab, then `AgentSleepRules.untouchedSeconds`)
    /// has passed. The usual checks (prompts, media, typed text…) still apply after this one.
    func agentAllowsSleep(now: Date = Date()) -> Bool {
        guard agentControl != nil, let until = agentAwakeUntil else { return true }
        return until <= now
    }
}

/// (Review round 2026-12-11, #1696) How long an agent tab stays awake after the session last used it (it then goes
/// through the normal budget / sweep / pressure paths; the driver wakes it when the agent uses it again).
@MainActor
enum AgentSleepRules {
    static let defaultUntouchedSeconds: TimeInterval = 60
    /// Tests shorten it (reset in tearDown).
    static var untouchedSeconds: TimeInterval = defaultUntouchedSeconds
}

extension WebKitTab {
    /// The tab is driven by an agent session (see `AgentControlState`).
    var isAgentControlled: Bool { state.agentControl != nil }
    /// (Lend a tab) Driven by an agent and not a tab the person lent (nor one a lent tab's page opened): the agent's own
    /// tab, which leaves a page without the person's "Leave this page?" question.
    var isAgentsOwnTab: Bool { state.agentControl.map { !$0.isLent } ?? false }
}

// MARK: - Marking (row, page card, address pill)

/// A click-through layer that fills its host (a sidebar tab row, a tab's page pane, the address pill). Agents/Sessions
/// adds its ring, caption, cursor and Take over / Give back buttons as subviews; the slot itself never takes clicks
/// (only its subviews do) and is not an accessibility element. It exists only while its host shows an
/// agent-controlled tab.
final class AgentDecorationSlot: NSView {
    enum Surface: String, Sendable {
        case row
        case card
        case pill
    }

    let surface: Surface
    /// The tab shown by the host (sidebar item id).
    private(set) var tabID: UUID

    init(surface: Surface, tabID: UUID, frame: NSRect) {
        self.surface = surface
        self.tabID = tabID
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        identifier = NSUserInterfaceItemIdentifier("aere.agentSlot.\(surface.rawValue)")
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    /// Keeps `slot` in step with `state` inside `host`: made (and placed by `place`) on the first agent state, given to
    /// the surface's decorator on every change, removed once the state is nil. Nothing happens while both are nil.
    static func sync(_ slot: inout AgentDecorationSlot?, surface: Surface, in host: NSView, tabID: UUID?,
                     state: AgentControlState?, place: (AgentDecorationSlot) -> Void) {
        guard let tabID, let state else {
            guard let old = slot else { return }
            // (M18b, #1641) A row whose ended session still waits for the person keeps its slot (the decorator is
            // told nil and keeps only its "needs you" dot); the dot drops the slot once the person has looked.
            if surface == .row, old.superview === host, AgentMarkingHooks.keepRowSlot?(old.tabID) == true {
                AgentMarkingHooks.decorator(for: surface)?(old, nil)
                return
            }
            AgentMarkingHooks.decorator(for: surface)?(old, nil)
            AgentMarkingHooks.forget(old)
            old.removeFromSuperview()
            slot = nil
            return
        }
        if let old = slot, old.tabID != tabID || old.superview !== host {
            AgentMarkingHooks.decorator(for: surface)?(old, nil)
            AgentMarkingHooks.forget(old)
            old.removeFromSuperview()
            slot = nil
        }
        let current: AgentDecorationSlot
        if let slot { current = slot } else {
            current = AgentDecorationSlot(surface: surface, tabID: tabID, frame: host.bounds)
            place(current)
            slot = current
        }
        AgentMarkingHooks.remember(current)
        AgentMarkingHooks.decorator(for: surface)?(current, state)
    }
}

/// Decorators set by Agents/Sessions. Each gets the slot and the state (nil = the tab left agent control: remove your
/// subviews; the slot goes right after).
@MainActor
enum AgentMarkingHooks {
    typealias Decorator = @MainActor (AgentDecorationSlot, AgentControlState?) -> Void

    static var decorateRow: Decorator?
    static var decorateCard: Decorator?
    static var decoratePill: Decorator?
    /// (M18b, #1641) True while the tab's row must keep its slot after the agent let go of the tab (its ended session
    /// still needs the person). Set by Agents/Sessions; nil = slots go with the agent state.
    static var keepRowSlot: (@MainActor (UUID) -> Bool)?
    /// (M18b, #1643) A tab closed (called by `WebKitTab.close` for every tab; set by Agents/Monitor so a session's
    /// thumbnail stops showing a page that is gone).
    static var tabDidClose: (@MainActor (UUID) -> Void)?
    /// Draws the agent cursor at `point` (the card slot's coordinates, flipped) when `showCursor` is asked for a click.
    static var drawCursor: (@MainActor (AgentDecorationSlot, CGPoint) -> Void)?
    /// (2026-12-12, pen nib cursor) Draws it for any other action (typing, resting after typing); unset → `drawCursor`.
    static var drawCursorAction: (@MainActor (AgentDecorationSlot, CGPoint, AgentCursorAction) -> Void)?

    static func decorator(for surface: AgentDecorationSlot.Surface) -> Decorator? {
        switch surface {
        case .row: decorateRow
        case .card: decorateCard
        case .pill: decoratePill
        }
    }

    private static var cardSlots: [UUID: WeakSlot] = [:]
    private struct WeakSlot { weak var slot: AgentDecorationSlot? }

    fileprivate static func remember(_ slot: AgentDecorationSlot) {
        guard slot.surface == .card else { return }
        cardSlots[slot.tabID] = WeakSlot(slot: slot)
    }

    fileprivate static func forget(_ slot: AgentDecorationSlot) {
        guard slot.surface == .card, cardSlots[slot.tabID]?.slot === slot else { return }
        cardSlots[slot.tabID] = nil
    }

    /// The page card's slot of `tabID` while a window shows that tab (nil otherwise).
    static func cardSlot(for tabID: UUID) -> AgentDecorationSlot? {
        if let slot = cardSlots[tabID]?.slot, slot.superview != nil { return slot }
        cardSlots[tabID] = nil
        return nil
    }

    /// Shows the agent cursor at `point` in the tab's page coordinates (the web view's, flipped), doing `action`. False
    /// when no window shows the tab or no `drawCursor` is set.
    @discardableResult
    static func showCursor(at point: CGPoint, tabID: UUID, action: AgentCursorAction = .click) -> Bool {
        guard let slot = cardSlot(for: tabID), let drawCursor else { return false }
        if action != .click, let drawCursorAction {
            drawCursorAction(slot, point, action)
        } else {
            drawCursor(slot, point)
        }
        return true
    }
}

// MARK: - Navigation gate (WebKitTab)

/// What an agent-controlled tab is about to do.
nonisolated enum AgentNavigationKind: String, Sendable {
    /// A navigation in the main frame or a subframe (link, script, typed address, back / forward, reload).
    case navigation
    /// A server redirect of a navigation already allowed (asked again for the new address).
    case redirect
    /// A new window or tab: `window.open`, `target=_blank`, ⌘-click, ⇧-click Peek.
    case popup
    /// A form submission (`httpMethod` says GET or POST; a cross-origin POST counts as an act).
    case formSubmission
    /// A non-web scheme (`mailto:`, `zoommtg:`, …) that would open another app.
    case externalScheme
    /// A navigation or response that would become a download.
    case download
}

/// One gate question. `url` is the destination; `pageURL` the page on screen; frames are WebKit's own (their
/// `securityOrigin` is trustworthy, page text isn't).
@MainActor
struct AgentNavigationRequest {
    var kind: AgentNavigationKind
    var url: URL?
    var pageURL: URL?
    var isMainFrame: Bool
    var sourceFrame: WKFrameInfo?
    var targetFrame: WKFrameInfo?
    var navigationType: WKNavigationType?
    var httpMethod: String?
    /// WebKit says a real user gesture started it (a click, a key), not a script.
    var userInitiated: Bool
}

nonisolated enum AgentNavigationDecision: Equatable, Sendable {
    case allow
    case deny(reason: String)
    /// Ask the user (Agents/Sessions' guarded card, `AgentNavigationHooks.askUser`); no answer = deny.
    case askUser(reason: String)
}

@MainActor
enum AgentNavigationHooks {
    /// Decides for agent-controlled tabs only (never called for other tabs). Must answer synchronously; slow work
    /// (a card) goes through `askUser`.
    static var gate: (@MainActor (WebKitTab, AgentNavigationRequest) -> AgentNavigationDecision)?
    /// Shows Agents/Sessions' approval card and answers true (allow) or false. Unset = deny.
    static var askUser: (@MainActor (WebKitTab, AgentNavigationRequest, String, @escaping @MainActor (Bool) -> Void) -> Void)?
    /// A pop-up / new tab opened from an agent-controlled tab (it already has the parent's `agentControl`).
    static var tabDidOpenChild: (@MainActor (_ parent: WebKitTab, _ child: WebKitTab) -> Void)?
    /// Every decision taken (tests and the audit): the request's kind and URL, and whether it was allowed.
    static var didDecide: (@MainActor (WebKitTab, AgentNavigationRequest, Bool) -> Void)?
    /// The user typed `url` into the Command Bar (address entry, "open in this tab") of an agent-controlled tab:
    /// Agents/Sessions grants read on that origin for the session. Called just before the load; never for other tabs.
    static var userTypedAddress: (@MainActor (WebKitTab, URL) -> Void)?
    /// An agent-controlled tab's content rule lists were just cleared and rebuilt (`WebContentServices`, at every
    /// main-frame navigation start, new configuration and blocking change); agent strict mode re-adds its list here.
    static var contentRuleListsDidReset: (@MainActor (WebKitTab, WKUserContentController) -> Void)?

    /// (2026-12-22) A main-frame response of an agent-controlled tab would become a download: true hands it to `openAsText`, which
    /// shows it in the tab as text, instead of asking (`url`, its MIME type). Unset = no.
    static var showsAsText: (@MainActor (WebKitTab, URL?, String?) -> Bool)?
    static var openAsText: (@MainActor (WebKitTab, WKDownload, URLResponse) -> Void)?
    /// (2026-12-22) An agent-controlled tab shows another address (a load, or the page changed it itself).
    static var addressDidChange: (@MainActor (WebKitTab) -> Void)?

    /// True when `tab` is gated.
    static func applies(to tab: WebKitTab) -> Bool { gate != nil && tab.isAgentControlled }

    /// The gate's answer as allow / deny, asking the user when it says so. `completion` may run synchronously.
    /// `willAsk` runs just before a card is asked for (a caller whose load goes on meanwhile stops it there); with
    /// `mayAsk` false a question is a refusal.
    static func resolve(_ request: AgentNavigationRequest, in tab: WebKitTab, mayAsk: Bool = true,
                        willAsk: (@MainActor () -> Void)? = nil,
                        completion: @escaping @MainActor (_ allowed: Bool) -> Void) {
        guard let gate, tab.isAgentControlled else { return completion(true) }
        switch gate(tab, request) {
        case .allow:
            didDecide?(tab, request, true)
            completion(true)
        case .deny:
            didDecide?(tab, request, false)
            completion(false)
        case .askUser(let reason):
            guard let askUser, mayAsk else {
                didDecide?(tab, request, false)
                return completion(false)
            }
            willAsk?()
            askUser(tab, request, reason) { allowed in
                didDecide?(tab, request, allowed)
                completion(allowed)
            }
        }
    }

    /// For callers that can't wait (`createWebViewWith`): `askUser` counts as deny here.
    static func resolveNow(_ request: AgentNavigationRequest, in tab: WebKitTab) -> Bool {
        guard let gate, tab.isAgentControlled else { return true }
        let allowed = gate(tab, request) == .allow
        didDecide?(tab, request, allowed)
        return allowed
    }

    /// (WebKit private, guarded) Whether a navigation action is a server redirect (`-[WKNavigationAction _isRedirect]`).
    static func isRedirect(_ action: WKNavigationAction) -> Bool {
        let selector = NSSelectorFromString("_isRedirect")
        guard action.responds(to: selector) else { return false }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(action.method(for: selector), to: Getter.self)(action, selector)
    }

    /// (WebKit private, guarded) Whether WebKit saw a user gesture (`-[WKNavigationAction _isUserInitiated]`).
    static func isUserInitiated(_ action: WKNavigationAction) -> Bool {
        let selector = NSSelectorFromString("_isUserInitiated")
        guard action.responds(to: selector) else { return action.navigationType == .linkActivated }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(action.method(for: selector), to: Getter.self)(action, selector)
    }
}

// MARK: - User input and stop (AereWebView, BrowserWindowController)

@MainActor
enum AgentInputHooks {
    enum Input: Sendable {
        /// A real mouse press (left, right or other button) on the tab's web view.
        case mouse
        /// A real key press (not Esc) in the tab's web view.
        case key
        /// Esc in the tab's web view (Agents/Sessions counts two in a row as "stop").
        case escape
    }

    /// Set by the driver while it delivers its own synthetic events, so they don't count as the user's.
    private(set) static var isDeliveringAgentInput = false

    /// Runs `body` with `isDeliveringAgentInput` set (the driver wraps every `NSEvent` it sends).
    static func deliveringAgentInput<T>(_ body: () throws -> T) rethrows -> T {
        let was = isDeliveringAgentInput
        isDeliveringAgentInput = true
        defer { isDeliveringAgentInput = was }
        return try body()
    }

    /// A real press reached an agent-controlled tab's web view (Agents/Sessions pauses the agent).
    static var userInput: (@MainActor (WebKitTab, Input) -> Void)?
    /// ⌘. (Stop) in a window whose focused tab is agent-controlled. Return true when it stopped the agent (the page
    /// keeps loading); false lets ⌘. stop the page as usual.
    static var stopRequested: (@MainActor (BrowserTabHandle) -> Bool)?

    /// Called by `AereWebView` for every real press.
    static func webViewReceived(_ input: Input, in tab: WebKitTab?) {
        guard let tab, tab.isAgentControlled, !isDeliveringAgentInput, let userInput else { return }
        userInput(tab, input)
    }

    /// Called by the window controller for ⌘.; true = handled.
    static func stop(_ tab: BrowserTabHandle?) -> Bool {
        guard let tab, tab.state.agentControl != nil, let stopRequested else { return false }
        return stopRequested(tab)
    }
}

// MARK: - Driver access (WebKitTab)

@MainActor
enum AgentDriverHooks {
    /// A file input in an agent-controlled tab asked for files. Return true and call the completion (with files from a
    /// folder the user granted or that they allowed, or nil) to answer it; false shows the normal open panel.
    static var openPanel: (@MainActor (WebKitTab, WKOpenPanelParameters, WKFrameInfo,
                                       @escaping @MainActor ([URL]?) -> Void) -> Bool)?
    /// (Review round 2026-12-11, #1650) Before real input to an agent tab whose web view no window shows: put it in a
    /// window without touching the user's windows (Agents/Sessions: select it in the agent window, or host it in an
    /// off-screen window). nil = nothing is hosted (the action then fails with "couldn't be put in a window").
    static var hostForInput: (@MainActor (WebKitTab) async -> Void)?
    /// (Review round QA, #1693) The same, synchronously, right before each real event: another session's action (or the
    /// user's selection in the agent window, or the agent window closing) can take the web view out of its window
    /// between two awaits of an action, and an event to a web view with no window is dropped.
    static var hostForInputNow: (@MainActor (WebKitTab) -> Void)?
}

// MARK: - Profile lifecycle

@MainActor
enum AgentProfileHooks {
    /// A persistent profile was deleted (`Workspace.deleteProfile`, after its store rows are gone): the agent areas drop
    /// what they keep for it (Agents/Settings: its `AgentCredentialStore` items). Never called for incognito.
    static var profileWasDeleted: (@MainActor (UUID) -> Void)?
}

// MARK: - Clear Browsing Data

@MainActor
enum AgentDataHooks {
    /// Whether Clear Browsing Data shows its "Agent activity log" checkbox (`aere.clearData.agentActivity`, unticked by
    /// default). nil = shown while Settings ▸ Agents is on. Tests may force it.
    static var showsAgentActivityOption: (@MainActor () -> Bool)?
    /// Clear Browsing Data ran with "Agent activity log" ticked: entries at or after `since` (nil = all time) go.
    /// nil = `AgentServices.shared.audit?.clearAudit(since:)`.
    static var clearAgentActivity: (@MainActor (Date?) async -> Void)?

    static var showsOption: Bool { showsAgentActivityOption?() ?? AereSettings.shared.agentsEnabled }

    static func clear(since: Date?) async {
        if let clearAgentActivity { await clearAgentActivity(since) } else {
            await AgentServices.shared.audit?.clearAudit(since: since)
        }
    }
}

// MARK: - Finding tabs

@MainActor
enum AgentTabLookup {
    /// The open tab with this id in any workspace (persistent or incognito; incognito tabs are refused by Sessions).
    static func tab(_ id: AgentTabID) -> WebKitTab? {
        guard let uuid = id.uuid else { return nil }
        for workspace in AereAppController.shared.openWorkspaces {
            if let tab = workspace.items[uuid]?.tab as? WebKitTab { return tab }
        }
        return nil
    }
}

// MARK: - Page scripts

@MainActor
enum AgentPageScripts {
    /// The driver's isolated content world (perception, refs, probes, JS errors, resource timing). The page can't see
    /// it; its message handler gets WebKit's `WKFrameInfo` for every message.
    static let world = WKContentWorld.world(name: "aere-agent")
}

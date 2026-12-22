//
//  AgentSafety+Checkout.swift
//  Aere Browser
//
//  (2026-12-22, Sanskar's call) A shop's checkout is no longer a page agents can never open: the person is asked for every
//  order ("<Agent> wants to check out on <host>": Deny or Allow, never "Always allow"). An Allow is a pass for that checkout
//  in that one tab. It isn't a grant: nothing is saved, no other tab or site gets it, and an "Always allow" for the shop never
//  stands in for it.
//
//  A pass ends when the tab leaves the checkout (the order was placed, or given up), when the agent opens a checkout address
//  itself again, `checkoutPassSeconds` after the Allow, and with the task, the session or the tab's return to the person. Card, card
//  code, password and one-time-code fields stay refused inside a checkout, and so does `run`. What counts as a checkout is
//  `AgentHardBlocks.isCheckout`; other payment pages (wallets, billing settings, banks) are still never opened.
//

import Foundation

/// The person's Allow for one checkout in one tab.
nonisolated struct AgentCheckoutPass: Equatable, Sendable {
    var session: AgentSessionID
    var origin: String
    var allowedAt: Date
    /// Until when the tab may set out for the checkout (a load that failed doesn't leave a pass lying around).
    var openBy: Date
    /// A call saw the tab on the checkout: its steps may load, and being anywhere else means it left.
    var entered = false

    func isValid(now: Date = Date()) -> Bool { now < allowedAt.addingTimeInterval(AgentSafety.checkoutPassSeconds) }
    func opensCheckout(now: Date = Date()) -> Bool { isValid(now: now) && (entered || now < openBy) }
}

/// Why a checkout is asked about.
nonisolated enum AgentCheckoutAsk: Sendable {
    /// The agent opens a checkout address itself: always a new question.
    case opening
    /// A call on a checkout page: covered by the tab's pass.
    case onPage
}

extension AgentSafety {
    nonisolated static let checkoutPassSeconds: TimeInterval = 15 * 60
    /// How long an Allow waits for the checkout to open.
    nonisolated static let checkoutOpenSeconds: TimeInterval = 60

    static let checkoutDenied = AgentError(code: .notGranted, message: "The user didn't allow this checkout.",
                                           nextStep: "Don't try again: tell the user what is in the cart and let them decide.")

    /// The person allowed a checkout on `origin` in `tab` (nil: in the new tab the session is about to open).
    func grantCheckout(_ origin: String, tab: WebKitTab?, session: AgentSessionID) {
        let now = Date()
        let pass = AgentCheckoutPass(session: session, origin: origin, allowedAt: now,
                                     openBy: now.addingTimeInterval(Self.checkoutOpenSeconds))
        if let tab { checkoutPasses[tab.id] = pass } else { newTabCheckouts[session] = pass }
    }

    /// Whether `tab` has a pass for a checkout on `origin` (nil: any). It says nothing about the page the tab shows.
    func hasCheckoutPass(_ origin: String?, tab: WebKitTab, session: AgentSessionID) -> Bool {
        guard let pass = checkoutPasses[tab.id], pass.session == session, pass.isValid() else { return false }
        return origin == nil || pass.origin == origin
    }

    /// A call runs on the checkout page `tab` shows: true when the tab's pass covers it.
    func useCheckoutPass(_ origin: String, tab: WebKitTab, session: AgentSessionID) -> Bool {
        guard hasCheckoutPass(origin, tab: tab, session: session) else { return false }
        checkoutPasses[tab.id]?.entered = true
        return true
    }

    /// The gate lets `tab` load a checkout on `origin`: with its pass, or the one given for the session's new tab.
    func openCheckout(_ origin: String, tab: WebKitTab, session: AgentSessionID) -> Bool {
        if hasCheckoutPass(origin, tab: tab, session: session), checkoutPasses[tab.id]?.opensCheckout() == true { return true }
        guard let pass = newTabCheckouts[session], pass.origin == origin, pass.opensCheckout() else { return false }
        newTabCheckouts[session] = nil
        checkoutPasses[tab.id] = pass
        return true
    }

    /// A call runs while `tab` shows a page that is no checkout (an app may have changed its address without a load).
    func leftCheckout(_ tab: WebKitTab) {
        if let pass = checkoutPasses[tab.id], pass.entered || !pass.opensCheckout() { checkoutPasses[tab.id] = nil }
    }

    func dropCheckouts(of session: AgentSessionID) {
        checkoutPasses = checkoutPasses.filter { $0.value.session != session }
        newTabCheckouts[session] = nil
    }

    /// The gate's answer for a load of the checkout `url`; nil when the ordinary rules decide the rest.
    /// In the tab itself: with a pass it loads, else the card asks. A pop-up is refused (no card can hold it). A frame or a
    /// download inside a checkout the person allowed goes by the ordinary rules (a download still asks).
    func decideCheckout(_ tab: WebKitTab, _ request: AgentNavigationRequest, origin: String, post: Bool,
                        session: any AgentSessionContext) -> CheckoutDecision? {
        if request.kind == .popup { return .deny("a checkout only opens in the agent's own tab, with the user's OK") }
        guard request.isMainFrame, request.kind != .download else {
            return hasCheckoutPass(nil, tab: tab, session: session.id) ? nil : .deny(AgentHardBlocks.payment)
        }
        if openCheckout(origin, tab: tab, session: session.id) { return .allow }
        // As for any form: a site the agent holds nothing on, or a redirect that sends the form on, can't raise a card.
        if post, request.kind == .redirect || grants.heldLevel(origin: origin, session: session, lentTab: lentKey(tab)) == nil {
            return .deny("a form POST to a checkout on \(AgentOrigin.display(origin)), which the user hasn't allowed")
        }
        return .ask("a checkout on \(AgentOrigin.display(origin)) needs the user's OK")
    }

    enum CheckoutDecision {
        case allow
        case ask(String)
        case deny(String)
    }

    // MARK: Text files

    /// (2026-12-22, Sanskar's call) The agent opened (`navigate`) an address that answers with a text file, a CSV export say:
    /// on a site the person allowed it is shown in the tab as text, so the agent can read it like a page. Nothing is saved.
    /// Anything a page itself starts (a click on Export) is still a download and asks, and so is every other kind of file.
    func showsAsText(_ tab: WebKitTab, url: URL?, mimeType: String?) -> Bool {
        guard isEnabled, !tab.profile.isIncognito, Self.isPlainText(mimeType), let session = session(of: tab),
              openingTabs[session.id, default: 0] > 0, agentMainFrameLoads.contains(tab.id),
              let url, AgentHardBlocks.reason(for: url) == nil, let origin = AgentOrigin.string(of: url) else { return false }
        let lent = lentKey(tab)
        return grants.coverage(origin: origin, needed: .read, session: session, lentTab: lent) != nil
            || hasLease(origin, session: session.id, lentTab: lent)
    }

    /// Types WebKit shows as bare text, where nothing can run. Never HTML, XML or SVG: sites send those as downloads exactly so
    /// that they don't run as one of their pages.
    nonisolated static func isPlainText(_ mimeType: String?) -> Bool {
        ["text/csv", "text/plain", "text/tab-separated-values", "text/markdown", "application/json", "application/x-ndjson"]
            .contains(mimeType?.lowercased() ?? "")
    }

    /// `navigate` of `session` runs (until `endOpening`): what it opens may be a text file.
    func beginOpening(_ session: AgentSessionID) { openingTabs[session, default: 0] += 1 }
    func endOpening(_ session: AgentSessionID) {
        let left = (openingTabs[session] ?? 0) - 1
        openingTabs[session] = left > 0 ? left : nil
    }
}

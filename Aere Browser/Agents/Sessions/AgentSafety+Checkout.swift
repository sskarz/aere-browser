//
//  AgentSafety+Checkout.swift
//  Aere Browser
//
//  (2026-12-22, Sanskar's call) A shop's checkout is no longer a page agents can never open: the person is asked for every
//  order ("<Agent> wants to check out on <host>": Deny or Allow, never "Always allow"). An Allow is a pass for that checkout
//  in that one tab. It isn't a grant: nothing is saved, no other tab or site gets it, and an "Always allow" for the shop never
//  stands in for it.
//
//  A pass ends when the tab leaves the checkout (`addressDidChange`, also for an app that changes its address without a load),
//  when the agent opens a checkout address itself again, when the address becomes another checkout's (`checkoutID`),
//  `checkoutPassSeconds` after the Allow, and with the task, the session or the tab's return to the person. Once the address says
//  the order was placed (`isOrderConfirmation`) it only covers reading that page. Card, card code, password and one-time-code fields
//  stay refused inside a checkout, and so does `run`. What counts as a checkout is `AgentHardBlocks.isCheckout`; other payment
//  pages (wallets, billing settings, banks) are still never opened.
//
//  Nothing of a checkout reaches the agent before the Allow: `pageBlock` keeps it out of an action's reply too, and stops an action
//  under way when an app turns the page into a checkout.
//

import Foundation

/// The person's Allow for one checkout in one tab.
nonisolated struct AgentCheckoutPass: Equatable, Sendable {
    var session: AgentSessionID
    var origin: String
    var allowedAt: Date
    /// Until when the tab may set out for the checkout (a load that failed doesn't leave a pass lying around).
    var openBy: Date
    /// The tab was on the checkout: its steps may load, and being anywhere else means it left.
    var entered = false
    /// The checkout page the person was asked on, or the first one that opened.
    var firstPage: URL?
    /// What the tab showed when a checkout about to open was allowed: that page isn't the one the pass is for.
    var pageBefore: URL?
    var serialBefore: Int?
    /// Which checkout, once an address says so (`AgentHardBlocks.checkoutID`).
    var checkoutID: String?
    /// The order was placed: only its confirmation is still covered, for reading.
    var isPlaced = false
    /// Since when the tab is on its way to a page that is no checkout (the order may be under way): nothing more is done here, and
    /// only a confirmation still opens. Over when that page is there, or when the load came to nothing (`addressDidChange`).
    var leavingSince: Date?

    func isValid(now: Date = Date()) -> Bool { now < allowedAt.addingTimeInterval(AgentSafety.checkoutPassSeconds) }

    /// The same checkout, as far as the address tells.
    func fits(_ url: URL) -> Bool {
        guard let checkoutID, let other = AgentHardBlocks.checkoutID(url) else { return true }
        return checkoutID == other
    }

    /// Whether the tab may load the checkout `url`.
    func opens(_ url: URL, now: Date = Date()) -> Bool {
        isValid(now: now) && (entered || now < openBy) && fits(url)
            && ((!isPlaced && leavingSince == nil) || AgentHardBlocks.isOrderConfirmation(url))
    }

    /// Whether a call that needs `level` on the checkout page `url` is covered.
    func covers(_ url: URL, _ level: AgentGrantLevel, now: Date = Date()) -> Bool {
        isValid(now: now) && entered && fits(url) && (leavingSince == nil || level == .read)
            && (!isPlaced || (level == .read && AgentHardBlocks.isOrderConfirmation(url)))
    }

    /// The tab is on the checkout page `url`.
    mutating func enter(_ url: URL) {
        entered = true
        let first = firstPage ?? url
        firstPage = first
        if checkoutID == nil { checkoutID = AgentHardBlocks.checkoutID(url) }
        // (An Allow given on a confirmation page is for the offer there: over with that page.)
        if url.path != first.path, AgentHardBlocks.isOrderConfirmation(url) || AgentHardBlocks.isOrderConfirmation(first) { isPlaced = true }
    }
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
    /// How long an Allow waits for the checkout to open (the shop may want the person to sign in first).
    nonisolated static let checkoutOpenSeconds: TimeInterval = 5 * 60

    static let checkoutDenied = AgentError(code: .notGranted, message: "The user didn't allow this checkout.",
                                           nextStep: "Don't try again: tell the user what is in the cart and let them decide.")

    /// The person allowed a checkout on `origin` in `tab` (nil: in the new tab the session is about to open). `page`: the checkout
    /// page the tab already shows (nil: it is about to open).
    func grantCheckout(_ origin: String, tab: WebKitTab?, session: AgentSessionID, page: URL? = nil) {
        let now = Date()
        var pass = AgentCheckoutPass(session: session, origin: origin, allowedAt: now, openBy: now.addingTimeInterval(Self.checkoutOpenSeconds))
        if let page {
            pass.enter(page)
        } else if let tab {
            pass.pageBefore = pageURL(of: tab)
            pass.serialBefore = tab.documentSerial
        }
        if let tab { checkoutPasses[tab.id] = pass } else { newTabCheckouts[session] = pass }
    }

    /// Whether `session` may do `level` on the checkout page `tab` shows (false on any other page).
    func hasCheckoutPass(_ tab: WebKitTab, session: AgentSessionID, level: AgentGrantLevel = .read) -> Bool {
        addressDidChange(tab)  // (never a pass for a page the tab left)
        guard let page = pageURL(of: tab), AgentHardBlocks.isCheckout(page), let pass = checkoutPasses[tab.id],
              pass.session == session, pass.origin == AgentOrigin.string(of: page) else { return false }
        return pass.covers(page, level)
    }

    /// The page `tab` shows may be another one now, by a load or by an app's own hand: the pass goes when the tab left its checkout.
    func addressDidChange(_ tab: WebKitTab) {
        guard var pass = checkoutPasses[tab.id], let page = pageURL(of: tab) else { return }
        if !pass.entered, page == pass.pageBefore, tab.documentSerial == pass.serialBefore, Date() < pass.openBy { return }  // (not there yet)
        if let since = pass.leavingSince, !tab.state.isLoading, Date().timeIntervalSince(since) > 1 { pass.leavingSince = nil }
        if AgentHardBlocks.isCheckout(page), pass.origin == AgentOrigin.string(of: page), pass.fits(page) {
            pass.enter(page)
            checkoutPasses[tab.id] = pass
        } else if pass.entered || Date() >= pass.openBy {
            checkoutPasses[tab.id] = nil
        }
    }

    /// Why the agent may neither act on nor be told about the page `tab` shows right now, whatever the call that is running was
    /// allowed when it began (nil: it may).
    func pageBlock(_ tab: WebKitTab) -> AgentError? {
        guard isEnabled, let session = session(of: tab), let page = pageURL(of: tab), let reason = AgentHardBlocks.reason(for: page) else { return nil }
        guard AgentHardBlocks.isCheckout(page) else { return Self.blocked(reason) }
        if hasCheckoutPass(tab, session: session.id) { return nil }
        return AgentError(code: .notGranted, message: "This page is a checkout now, which needs the user's OK.",
                          nextStep: "Read the page: that asks the user.")
    }

    /// The gate lets `tab` load the checkout `url` on `origin`: with its pass, or the one given for the session's new tab.
    /// A redirect may move the pass to the same host with or without "www.", and any load from http to https (Aere tries https first).
    func openCheckout(_ url: URL, origin: String, tab: WebKitTab, redirect: Bool, session: AgentSessionID) -> Bool {
        addressDidChange(tab)
        func use(_ given: AgentCheckoutPass?) -> Bool {
            guard var pass = given, pass.session == session, pass.opens(url) else { return false }
            if pass.origin != origin {
                guard redirect || (pass.origin.hasPrefix("http://") && origin.hasPrefix("https://")),
                      Self.redirectStaysOnSite(from: pass.origin, to: origin), Self.redirectKeepsHost(from: pass.origin, to: origin)
                else { return false }
                pass.origin = origin
            }
            checkoutPasses[tab.id] = pass
            return true
        }
        if use(checkoutPasses[tab.id]) { return true }
        guard use(newTabCheckouts[session]) else { return false }
        newTabCheckouts[session] = nil
        return true
    }

    /// The gate lets a main-frame load of `tab` go: to a page that is no checkout, the tab is on its way out of its own. (Not for a
    /// redirect: a step of a checkout may bounce through another address.)
    func leavesCheckout(_ tab: WebKitTab, _ request: AgentNavigationRequest) {
        guard request.isMainFrame, [.navigation, .formSubmission].contains(request.kind), let url = request.url,
              !AgentHardBlocks.isCheckout(url), checkoutPasses[tab.id]?.entered == true else { return }
        checkoutPasses[tab.id]?.leavingSince = Date()
    }

    /// The order may be on its way: no second click, and no second question for the same order.
    func isLeavingCheckout(_ tab: WebKitTab, session: AgentSessionID) -> Bool {
        addressDidChange(tab)
        guard let pass = checkoutPasses[tab.id], pass.session == session else { return false }
        return pass.leavingSince != nil && !pass.isPlaced
    }

    func dropCheckouts(of session: AgentSessionID) {
        checkoutPasses = checkoutPasses.filter { $0.value.session != session }
        newTabCheckouts[session] = nil
    }

    /// The gate's answer for a load of the checkout `url`; nil when the ordinary rules decide the rest.
    /// In the tab itself: with a pass it loads, else the card asks. A pop-up is refused (no card can hold it). A frame loads only
    /// inside a checkout the person allowed, from the same shop or a payment company's own checkout host. A download always asks.
    func decideCheckout(_ tab: WebKitTab, _ request: AgentNavigationRequest, url: URL, origin: String, post: Bool,
                        session: any AgentSessionContext) -> CheckoutDecision? {
        if request.kind == .popup { return .deny("a checkout only opens in the agent's own tab, with the user's OK") }
        guard request.isMainFrame, request.kind != .download else {
            guard hasCheckoutPass(tab, session: session.id, level: post ? .act : .read), let pass = checkoutPasses[tab.id],
                  pass.origin == origin || AgentHardBlocks.isCheckoutHost(url)
            else { return .deny(AgentHardBlocks.payment) }
            return request.kind == .download ? nil : .allow
        }
        if openCheckout(url, origin: origin, tab: tab, redirect: request.kind == .redirect, session: session.id) { return .allow }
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
    /// on a site the person allowed it is shown in the tab as text, so the agent can read it like a page (`AgentTextFile`).
    /// Nothing is kept on the Mac. Anything a page itself starts (a click on Export) is still a download and asks, and so is
    /// every other kind of file.
    func showsAsText(_ tab: WebKitTab, url: URL?, mimeType: String?) -> Bool {
        guard isEnabled, !tab.profile.isIncognito, Self.isPlainText(mimeType), let session = session(of: tab),
              openedLoads.contains(tab.id), !(openingAddresses[session.id] ?? []).isEmpty,
              let url, AgentHardBlocks.reason(for: url) == nil, let origin = AgentOrigin.string(of: url) else { return false }
        let lent = lentKey(tab)
        return grants.coverage(origin: origin, needed: .read, session: session, lentTab: lent) != nil
            || hasLease(origin, session: session.id, lentTab: lent)
    }

    /// The gate let a main-frame load of `tab` go: whether it is the one `navigate` asked for (a redirect belongs to its load).
    func noteOpenedLoad(_ tab: WebKitTab, _ request: AgentNavigationRequest, session: AgentSessionID) {
        guard request.isMainFrame, [.navigation, .formSubmission].contains(request.kind) else { return }
        AgentTextFile.drop(tab)  // the tab goes somewhere else now
        let asked = request.kind == .navigation && request.url.map { url in
            (openingAddresses[session] ?? []).contains { Self.isSameLoad(url, asked: $0) }
        } == true
        if asked { openedLoads.insert(tab.id) } else { openedLoads.remove(tab.id) }
    }

    /// `url` is what became of `asked` before it left: Aere tries https first, and takes tracking parameters out.
    nonisolated static func isSameLoad(_ url: URL, asked: URL) -> Bool {
        if AgentSession.sameDocumentAddress(url, asked) { return true }
        guard var to = URLComponents(url: url, resolvingAgainstBaseURL: false),
              var from = URLComponents(url: asked, resolvingAgainstBaseURL: false) else { return false }
        if from.scheme?.lowercased() == "http", to.scheme?.lowercased() == "https" { from.scheme = "https" }
        let kept = to.queryItems ?? [], given = from.queryItems ?? []
        guard kept.allSatisfy(given.contains) else { return false }
        to.queryItems = nil
        from.queryItems = nil
        guard let x = to.url, let y = from.url else { return false }
        return AgentSession.sameDocumentAddress(x, y)
    }

    /// Types shown as bare text, where nothing can run. Never HTML, XML or SVG: sites send those as downloads exactly so that they
    /// don't run as one of their pages.
    nonisolated static func isPlainText(_ mimeType: String?) -> Bool {
        ["text/csv", "application/csv", "text/plain", "text/tab-separated-values", "text/markdown", "application/json", "application/x-ndjson"]
            .contains(mimeType?.lowercased() ?? "")
    }

    /// `navigate` of `session` opens `url` (until `endOpening`): that load may be a text file.
    func beginOpening(_ url: URL, _ session: AgentSessionID) { openingAddresses[session, default: []].append(url) }
    func endOpening(_ url: URL, _ session: AgentSessionID) {
        guard let index = openingAddresses[session]?.firstIndex(of: url) else { return }
        openingAddresses[session]?.remove(at: index)
        if openingAddresses[session]?.isEmpty == true { openingAddresses[session] = nil }
    }
}

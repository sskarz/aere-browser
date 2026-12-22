//
//  AgentHardBlocks.swift
//  Aere Browser
//
//  (M18 Phase 2, grants-enforcement) Pure rules about what an agent may never open or do, whatever the grants, and
//  the origin spelling every grant is keyed by. Everything here is `nonisolated` and free of state so it is unit
//  tested through the E2E class without a window. The lists are ONE table (`rules`) documented in
//  docs/features/m18-agent-safety.md "Hard blocks".
//

import Foundation

/// `scheme://host[:port]`, lower-cased, default ports dropped (the spelling grants, the audit log and frame origins use).
nonisolated enum AgentOrigin {
    /// The origin of an http(s) address; nil for any other scheme (no origin an agent could hold a grant for).
    static func string(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              var host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty else { return nil }
        if host.hasSuffix(".") { host.removeLast() }
        if host.contains(":"), !host.hasPrefix("[") { host = "[\(host)]" }
        var text = "\(scheme)://\(host)"
        if let port = url.port, port != (scheme == "https" ? 443 : 80) { text += ":\(port)" }
        return text
    }

    /// Normalizes an origin string a driver (or Settings) gave; nil when it isn't an http(s) origin.
    static func normalized(_ text: String) -> String? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return string(of: url)
    }

    /// (2026-12-12) The reserved grant key of the user's browsing history (the `history` tool). Not a web origin: it
    /// never matches a page, normalizes to nil and is kept out of the origins strict mode lets through; it is stored
    /// like a site's "Always allow" (`agent_grants`) and shown as "Your history".
    static let history = "aere:history"

    /// (2026-12-12, review) The reserved key that lets the `page` tool read the user's OWN page on an origin. Kept apart
    /// from the site's grant for the agent's own tabs: a grant earned while the agent browsed the site signed out never
    /// lets it read the user's signed-in page, and letting it read the user's page never lets it act on the site.
    static let pagePrefix = "aere:page:"
    /// (Review) Keyed by the profile whose page is read too: an "Always allow" given for one profile's page never
    /// covers another profile's page on the same site. "aere:page:<profile uuid> <origin>" (origins have no spaces).
    static func pageKey(_ origin: String, profileID: UUID) -> String { pagePrefix + profileID.uuidString + " " + origin }
    /// The web origin of a `page` key (or of the display form "aere:page:<origin>").
    static func pageOrigin(ofKey key: String) -> String {
        let rest = String(key.dropFirst(pagePrefix.count))
        guard let space = rest.firstIndex(of: " ") else { return rest }
        return String(rest[rest.index(after: space)...])
    }
    /// (Review) The history grant is keyed by the profile whose history is searched: "aere:history:<profile uuid>".
    static func historyKey(profileID: UUID) -> String { history + ":" + profileID.uuidString }
    static func isHistoryKey(_ key: String) -> Bool { key == history || key.hasPrefix(history + ":") }
    /// The profile a `page` or `history` key reads (nil for other keys and the old unkeyed forms).
    static func profileID(ofKey key: String) -> UUID? {
        if key.hasPrefix(history + ":") { return UUID(uuidString: String(key.dropFirst(history.count + 1))) }
        guard key.hasPrefix(pagePrefix) else { return nil }
        let rest = key.dropFirst(pagePrefix.count)
        return rest.firstIndex(of: " ").flatMap { UUID(uuidString: String(rest[..<$0])) }
    }

    /// Whether a grant held in `holder` goes when `site` is forgotten in `profileID`: the site's own, and one to read the
    /// person's page there, which goes by the profile of that page. What the hidden Agent profile holds goes whichever profile
    /// forgets the site: agents that don't use signed-in sessions work there for all of them. (The history key is about no site.)
    static func isForgotten(key: String, heldIn holder: UUID, site: String, profileID: UUID, agentProfileID: UUID?) -> Bool {
        let isPage = key.hasPrefix(pagePrefix)
        guard holder == agentProfileID || (isPage ? self.profileID(ofKey: key) ?? holder : holder) == profileID,
              let host = URL(string: isPage ? pageOrigin(ofKey: key) : key)?.host() else { return false }
        return SiteIdentity.host(host, isWithin: site)
    }

    /// A reserved (non-web) grant key such as a `history` or a `page` key.
    static func isReserved(_ key: String) -> Bool { isHistoryKey(key) || key.hasPrefix(pagePrefix) }

    /// "127.0.0.1:8080" / "example.com": what a card says ("Your history" for the history key).
    static func display(_ origin: String) -> String {
        if isHistoryKey(origin) { return "Your history" }
        if origin.hasPrefix(pagePrefix) { return "Your page on " + display(pageOrigin(ofKey: origin)) }
        guard let range = origin.range(of: "://") else { return origin }
        return String(origin[range.upperBound...])
    }

    /// The host of an origin string without brackets or port ("example.com"), lower-cased.
    static func host(of origin: String) -> String? {
        guard let url = URL(string: origin) else { return nil }
        return url.host(percentEncoded: false)?.lowercased()
    }
}

nonisolated enum AgentHardBlocks {
    struct Rule: Sendable {
        /// Host (or a registrable suffix: `a.b.example.com` matches `example.com`); nil = any host.
        var host: String?
        /// Path fragment, lower-case, starting with "/".
        var path: String?
        /// The path must start with `path` (otherwise it may appear at any segment boundary).
        var anchored = false
        /// Query item names that must all be present (OAuth `/authorize?response_type=…&client_id=…`).
        var query: [String] = []
        var reason: String
        /// (2026-12-22, Sanskar's call) A shop's checkout: opened with the person's OK for each order (`AgentSafety+Checkout.swift`).
        var isCheckout = false
    }

    static let payment = "payment pages like this are never opened by agents; ask the user to pay themselves (handoff)"
    static let oauth = "OAuth consent screens are never opened by agents; ask the user to approve it themselves (handoff)"
    static let security = "account security pages are never opened by agents; ask the user to change them themselves (handoff)"
    static let store = "extension and app stores are never opened by agents; ask the user to install things themselves"

    /// THE table (docs/features/m18-agent-safety.md "Hard blocks"). Matched against the lower-cased host and path.
    static let rules: [Rule] = [
        // Checkout and payment.
        Rule(path: "/checkout", reason: payment, isCheckout: true),
        Rule(path: "/checkouts", reason: payment, isCheckout: true),  // Shopify
        Rule(path: "/gp/buy", reason: payment, isCheckout: true),  // Amazon
        Rule(path: "/payment", reason: payment),
        Rule(path: "/payments", reason: payment),
        Rule(path: "/pay/", reason: payment),
        Rule(path: "/billing", reason: payment),
        Rule(path: "/cart/checkout", reason: payment, isCheckout: true),
        Rule(host: "checkout.stripe.com", reason: payment, isCheckout: true),
        Rule(host: "buy.stripe.com", reason: payment, isCheckout: true),
        Rule(host: "pay.google.com", reason: payment),
        Rule(host: "www.paypal.com", path: "/checkoutnow", anchored: true, reason: payment),
        // OAuth consent.
        Rule(path: "/oauth/authorize", reason: oauth),
        Rule(path: "/oauth2/auth", reason: oauth),
        Rule(path: "/o/oauth2/", reason: oauth),
        Rule(path: "/login/oauth/authorize", reason: oauth),
        Rule(host: "accounts.google.com", path: "/o/oauth2", anchored: true, reason: oauth),
        Rule(path: "/authorize", query: ["response_type", "client_id"], reason: oauth),
        // Account security.
        Rule(path: "/settings/security", reason: security),
        Rule(path: "/account/security", reason: security),
        Rule(path: "/security/", anchored: true, reason: security),
        Rule(path: "/settings/password", reason: security),
        Rule(path: "/password/change", reason: security),
        Rule(path: "/2fa", reason: security),
        Rule(path: "/two_factor", reason: security),
        Rule(host: "myaccount.google.com", path: "/security", anchored: true, reason: security),
        Rule(host: "account.live.com", path: "/proofs", anchored: true, reason: security),
        Rule(host: "appleid.apple.com", reason: security),
        // Extension stores.
        Rule(host: "chromewebstore.google.com", reason: store),
        Rule(host: "chrome.google.com", path: "/webstore", anchored: true, reason: store),
        Rule(host: "addons.mozilla.org", reason: store),
        Rule(host: "microsoftedge.microsoft.com", path: "/addons", anchored: true, reason: store),
    ]

    /// Why an agent may never open `url` (nil = may, subject to grants). `isSubframe`: `about:blank` / `about:srcdoc`
    /// are fine inside a page. Main-frame `about:blank` is inert and allowed (a new tab's first load); every other
    /// non-http(s) address (`file:`, `data:`, `blob:`, `javascript:`, other `about:`) is blocked.
    static func reason(for url: URL, isSubframe: Bool = false) -> String? {
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "about" {
            let rest = url.absoluteString.lowercased()
            if rest == "about:blank" { return nil }
            if isSubframe, rest == "about:srcdoc" { return nil }
            return "about: pages are never opened by agents"
        }
        guard scheme == "http" || scheme == "https" else {
            return scheme == "file" ? "local files are never opened by agents" : "\(scheme.isEmpty ? "this" : scheme + ":") address is never opened by agents (only http and https)"
        }
        guard let host = matchableHost(url) else { return "this address has no host" }
        return rulesHit(by: url, host: host).first?.reason
    }

    /// (2026-12-22) Whether `url` is a shop's checkout, which the person may allow order by order. Never when any other rule
    /// has it too (a wallet, an OAuth consent or a security page whose path says "checkout"), and never on a banking, health
    /// or government site.
    static func isCheckout(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let host = matchableHost(url), !isWatchModeHost(host) else { return false }
        let hits = rulesHit(by: url, host: host)
        guard hits.contains(where: \.isCheckout), hits.allSatisfy({ $0.isCheckout || ($0.reason == payment && $0.host == nil) }) else { return false }
        if hits.contains(where: { $0.isCheckout && $0.host != nil }) { return true }
        // "/checkout/payment" is a step of a checkout; "/billing/checkout" and "/account/payment" are an account's settings: a
        // payment word only counts as the checkout's own after it.
        let segments = Self.segments(url)
        guard let start = segments.indices.first(where: { index in
            hits.contains { $0.isCheckout && Self.starts(segments[index...], with: $0.path ?? "") }
        }) else { return false }
        let before = "/" + segments[..<start].joined(separator: "/") + "/"
        return !rules.contains { !$0.isCheckout && $0.host == nil && matches($0, host: host, path: before, queryNames: []) }
    }

    private static func segments(_ url: URL) -> [String] {
        matchablePath(URLComponents(url: url, resolvingAgainstBaseURL: false)?.path ?? url.path).split(separator: "/").map(String.init)
    }

    private static func starts(_ segments: ArraySlice<String>, with path: String) -> Bool {
        let wanted = path.split(separator: "/").map(String.init)
        return !wanted.isEmpty && Array(segments.prefix(wanted.count)) == wanted
    }

    /// (2026-12-22) Whether a checkout address says the order was placed ("/checkout/order-received/12", "…/thank-you").
    static func isOrderConfirmation(_ url: URL) -> Bool {
        segments(url).contains { segment in
            let name = segment.split(separator: ".").first.map(String.init) ?? segment  // "success.html"
            let words = name.split { !$0.isLetter }.map(String.init)
            if words.contains(where: Self.placedWords.contains) { return true }
            // Only as the last word: "order-complete" is over, "complete-order" is the page with the button.
            return words.last.map(Self.placedEndings.contains) ?? false
        }
    }

    private static let placedWords: Set<String> = ["thank", "thanks", "thankyou", "success", "successful", "confirmation", "receipt",
                                                   "orderreceived", "danke", "merci", "gracias", "grazie", "obrigado", "bedankt"]
    private static let placedEndings: Set<String> = ["complete", "completed", "confirmed", "finish", "finished", "done", "placed", "received"]

    /// (2026-12-22) A payment company's own checkout host (`checkout.stripe.com`).
    static func isCheckoutHost(_ url: URL) -> Bool {
        guard let host = matchableHost(url) else { return false }
        return rules.contains { $0.isCheckout && $0.host != nil && matches($0, host: host, path: "/", queryNames: []) }
    }

    /// (2026-12-22) Which checkout this is, where the address says so: Shopify's `/checkouts/cn/<id>`, a Stripe payment page (one
    /// host for every shop). Nil when it doesn't.
    static func checkoutID(_ url: URL) -> String? {
        let parts = segments(url)
        if isCheckoutHost(url) { return parts.joined(separator: "/") }
        guard let start = parts.firstIndex(of: "checkouts") else { return nil }
        return parts[(start + 1)...].first { $0.count >= 16 }
    }

    /// Lower-cased, without the final dot; nil when there is none.
    private static func matchableHost(_ url: URL) -> String? {
        guard var host = url.host(percentEncoded: false)?.lowercased() else { return nil }
        // (Security audit 2026-12-12) A fully qualified name ends in a dot (`checkout.stripe.com.`, `appleid.apple.com.`):
        // the same site, which DNS and WebKit load, but it matched no host rule. `AgentOrigin` already drops the dot.
        while host.hasSuffix(".") { host.removeLast() }
        return host.isEmpty ? nil : host
    }

    private static func rulesHit(by url: URL, host: String) -> [Rule] {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let path = Self.matchablePath(components?.path ?? url.path)
        let queryNames = Set((components?.queryItems ?? []).map { $0.name.lowercased() })
        return rules.filter { matches($0, host: host, path: path, queryNames: queryNames) }
    }

    /// (Review round, #1675) The path as the rules see it: lower-cased, each segment cut at its first `;` (matrix
    /// parameters: `/checkout;jsessionid=1/x` is `/checkout/x`), so a parameter can't hide a blocked segment.
    static func matchablePath(_ raw: String) -> String {
        let lower = raw.lowercased()
        guard lower.contains(";") else { return lower }
        return lower.split(separator: "/", omittingEmptySubsequences: false)
            .map { segment in segment.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? "" }
            .joined(separator: "/")
    }

    static func matches(_ rule: Rule, host: String, path: String, queryNames: Set<String>) -> Bool {
        if let ruleHost = rule.host, host != ruleHost, !host.hasSuffix("." + ruleHost) { return false }
        if let fragment = rule.path {
            if rule.anchored {
                guard path.hasPrefix(fragment) else { return false }
            } else if fragment.hasSuffix("/") {
                guard path.contains(fragment) || path.hasSuffix(String(fragment.dropLast())) else { return false }
            } else {
                guard segmentAligned(path, fragment) else { return false }
            }
        }
        if !rule.query.allSatisfy(queryNames.contains) { return false }
        return rule.host != nil || rule.path != nil
    }

    /// `fragment` ("/checkout") occurs in `path` at a segment boundary on both sides: "/en/checkout/x" yes,
    /// "/checkout-guide" no, "/mycheckout" no.
    private static func segmentAligned(_ path: String, _ fragment: String) -> Bool {
        var search = path.startIndex..<path.endIndex
        while let found = path.range(of: fragment, range: search) {
            let after = found.upperBound
            if after == path.endIndex || path[after] == "/" { return true }
            search = found.upperBound..<path.endIndex
        }
        return false
    }

    // MARK: Watch mode

    /// Hosts treated as banking / health / government in tests (the loopback fixtures have no such names).
    nonisolated(unsafe) static var testWatchHosts: Set<String> = []

    private static let knownWatchDomains: Set<String> = [
        "chase.com", "bankofamerica.com", "wellsfargo.com", "citi.com", "citibank.com", "capitalone.com", "usbank.com",
        "schwab.com", "fidelity.com", "vanguard.com", "paypal.com", "venmo.com", "americanexpress.com", "discover.com",
        "hsbc.com", "barclays.co.uk", "tdbank.com", "pnc.com", "ally.com", "robinhood.com", "coinbase.com",
    ]
    private static let watchWords = ["bank", "banking", "creditunion", "credit-union", "mychart", "patient", "health",
                                     "clinic", "hospital"]

    /// Banking, medical and government sites: the agent only acts while the tab is in front (watch mode).
    static func isWatchModeHost(_ host: String) -> Bool {
        let host = host.lowercased()
        if testWatchHosts.contains(host) { return true }
        let labels = host.split(separator: ".").map(String.init)
        guard labels.count >= 2 else { return false }
        if let tld = labels.last, tld == "gov" || tld == "mil" { return true }
        if labels.dropLast().contains("gov") { return true }  // gov.uk, x.gov.au
        for known in knownWatchDomains where host == known || host.hasSuffix("." + known) { return true }
        // A word in a label before the TLD ("mybank.example", "onlinebanking.example", "mychart.hospital.org").
        for label in labels.dropLast() {
            for word in watchWords where label.contains(word) { return true }
        }
        return false
    }
}

//
//  PrivacyNavigation.swift
//  Aere Browser
//
//  (Privacy round 2026-12-10) The one main-frame rewrite a navigation can get, and HTTPS-First's state machine,
//  per tab. `WebKitTab` calls in with small hooks (policy decision, typed load, response, commit, provisional
//  failure); everything else lives here.
//
//  Rewrite (`decide`): only main-frame GET navigations that start a new page — link clicks, typed / picked
//  addresses, external opens, window.open, server redirects, Reload — never form submissions, Back / Forward, a
//  restored session or a same-document (fragment) move. In that order:
//    1. tracking parameters out (`LinkCleaner`, if link cleaning is on for the DESTINATION site), then the
//       filter lists' `$removeparam` (the ad blocker's, unchanged rules);
//    2. http → https when the host is eligible (`HTTPSUpgradePolicy`), HTTPS upgrade is on for the site, the host
//       didn't fall back earlier in this session, and it wasn't tried yet in this navigation.
//  If anything changed, the navigation is cancelled and the new address loaded once (so Back / Forward and History
//  only ever see the cleaned / upgraded address). A rewrite's own result is never rewritten again, and an address
//  rewritten 3 times in 5 s (a site that keeps sending the parameter back) is let through, so nothing can loop.
//
//  HTTPS-First (an "attempt" = one upgraded load, identified by its `WKNavigation`):
//  • it fails provisionally (TLS error, refused / unreachable, any other network error but a cancel), or
//  • it gets no answer within `HTTPSUpgradePolicy.fallbackTimeout` (3 s; a response or a redirect counts), or
//  • the server redirects it back to http on the same host (or its www / bare twin)
//  → the host is remembered for this profile and session, and the original http address loads once (for the
//  redirect, the redirect itself just continues). A remembered host is never upgraded again in the session, and a
//  host is tried at most once per navigation, so a fallback can never loop.
//  Typed text without a scheme (`example.com`, resolved to https by `AddressResolver`) gets the same fallback.
//
//  WebKit has a native policy (`WKWebpagePreferences.preferredHTTPSNavigationPolicy = .automaticFallbackToHTTP`,
//  macOS 15.2+). It is not used: it reports nothing when it falls back (no remembered hosts, no "fell back" state
//  for the pill), it "may be ignored based on system configuration" (its header), it can't be exercised offline
//  (loopback / test ports), and its timeout is unknown. `upgradeKnownHostsToHTTPS` (WebKit's HSTS-preload-style list)
//  stays at its default, on.
//

import Foundation
import WebKit

/// What HTTPS-First did for the page on screen (`TabWebState.httpsUpgradeStatus`; the pill can say "Not secure —
/// this site doesn't offer HTTPS" for `.fellBack`).
nonisolated enum HTTPSUpgradeStatus: String, Sendable {
    /// No upgrade involved (already https, not eligible, switched off, or not an http page).
    case none
    /// The page was asked for over http and loaded over https.
    case upgraded
    /// https failed (or isn't offered) and the page loaded over http.
    case fellBack = "fell-back"
}

@MainActor
final class PrivacyNavigation {
    enum Decision {
        case proceed
        /// Cancel this navigation and call `perform(_:replacing:in:)` with this request.
        case rewrite(URLRequest)
        /// The per-site answers are still loading at launch: ask again once `whenLoaded()` returns.
        case waitForSettings(PrivacySiteSettings)
    }

    /// Why an attempt fell back (tests and the doc's table).
    enum FallbackReason: Equatable {
        case failed(domain: String, code: Int)
        case timedOut
        case redirectedToHTTP
    }

    private struct Attempt {
        var navigation: WKNavigation?
        var httpsURL: URL
        var fallbackURL: URL
        var authority: String
        var profileID: UUID
        var answered = false
        /// Identifies the attempt for its timer (the navigation can change when a clean-up reload carries it on).
        var serial = 0
    }

    private struct PendingUpgrade {
        var fallbackURL: URL
        var authority: String
    }

    private var attempt: Attempt?
    private var attemptSerial = 0
    private var attemptTimer: Timer?
    private var pendingUpgrade: PendingUpgrade?
    /// The http load that followed a fallback (its commit makes the status `.fellBack`).
    private weak var fallbackNavigation: WKNavigation?
    /// Hosts already tried in the navigation under way (reset when a page commits or the user loads an address).
    private var triedInNavigation: Set<String> = []
    /// The address the last rewrite produced: never rewritten again.
    private var lastRewrite: URL?
    /// Addresses the user loaded whose policy decision hasn't come yet (a second typed load is decided after the
    /// first one's attempt has started; it must not be read as that attempt's redirect).
    private var pendingUserLoads: [URL] = []
    private func consumeUserLoad(_ url: URL) -> Bool {
        guard let index = pendingUserLoads.firstIndex(of: url) else { return false }
        pendingUserLoads.remove(at: index)
        return true
    }
    /// Addresses rewritten lately (newest last, at most 16): a site that keeps sending the same tracked address back
    /// (a redirect or a script that re-adds the parameter) gets it through after `loopLimit` rewrites in
    /// `loopWindow` seconds instead of reloading forever.
    private var recentRewrites: [(raw: URL, at: Date)] = []
    static let loopLimit = 3
    static let loopWindow: TimeInterval = 5

    // Tests
    private(set) var upgradeAttempts = 0
    private(set) var fallbacks: [(authority: String, reason: FallbackReason)] = []
    private(set) var rewriteLoopsBroken = 0
    /// What happened lately (newest last, at most 40 lines; tests print it when an assertion fails).
    private(set) var events: [String] = []
    func note(_ line: String) {
        events.append(line)
        if events.count > 40 { events.removeFirst(events.count - 40) }
    }

    // MARK: Policy decision

    /// `removeParam` = the filter lists' `$removeparam` cleaning (nil when it changes nothing).
    func decide(_ action: WKNavigationAction, url: URL, tab: WebKitTab, restoring: Bool,
                removeParam: (URL) -> URL?) -> Decision {
        let scheme = url.scheme?.lowercased()
        // The decision of an address the user loaded uses up its entry, so a later identical address is a redirect.
        let isQueuedUserLoad = consumeUserLoad(url)
        if let current = attempt, let host = url.host()?.lowercased(), let triedHost = current.httpsURL.host()?.lowercased() {
            // A load the user started (a typed address queued behind the attempt, a link click) is never a redirect: it
            // supersedes the attempt instead of marking the host as "doesn't do https" (QA #1161).
            if scheme == "http", Self.sameSite(host, triedHost),
               action.navigationType == .linkActivated || isQueuedUserLoad {
                endAttempt()
                triedInNavigation = []
            }
            // A redirect back to plain http on the host being tried: that host doesn't really do https.
            else if scheme == "http", Self.sameSite(host, triedHost) {
                fallbackNavigation = current.navigation
                endAttempt()
                HTTPSUpgradePolicy.rememberFallback(current.authority, profileID: current.profileID)
                fallbacks.append((current.authority, .redirectedToHTTP))
                note("redirect-back \(url.absoluteString)")
                return .proceed
            }
            // Any other redirect from the tried host means its https answered.
            if scheme == "https", host == triedHost, url != current.httpsURL { markAnswered() }
        }

        let method = action.request.httpMethod?.uppercased() ?? "GET"
        let type = action.navigationType
        // A Reload is rewritten too (as the filter lists' `$removeparam` always was): a page loaded while a switch
        // was off is cleaned / upgraded when reloaded after it is switched on.
        guard method == "GET", !restoring, type != .formSubmitted, type != .formResubmitted, type != .backForward,
              !Self.isSameDocument(url, current: tab.webView?.backForwardList.currentItem?.url)
        else { return .proceed }
        if let settings = PrivacySiteSettings.current, !settings.isLoaded { return .waitForSettings(settings) }

        var target = url
        if Self.isEnabled(.linkCleaning, for: target, profile: tab.profile), let cleaned = LinkCleaner.clean(target) {
            target = cleaned
        }
        if let cleaned = removeParam(target), cleaned != target { target = cleaned }
        var upgrade: PendingUpgrade?
        if target.scheme?.lowercased() == "http", Self.isEnabled(.httpsUpgrade, for: target, profile: tab.profile),
           let https = HTTPSUpgradePolicy.upgradeTarget(for: target), let authority = HTTPSUpgradePolicy.authority(of: target),
           !triedInNavigation.contains(authority),
           !HTTPSUpgradePolicy.remembersFallback(authority, profileID: tab.profile.id) {
            upgrade = PendingUpgrade(fallbackURL: target, authority: authority)
            target = https
        }
        guard target != url else {
            if url != lastRewrite { lastRewrite = nil }
            return .proceed
        }
        // The result of a rewrite is never rewritten again (a non-idempotent rule can't loop).
        if url == lastRewrite { return .proceed }
        let now = Date()
        recentRewrites.removeAll { now.timeIntervalSince($0.at) > Self.loopWindow }
        // A person clicking the same tracked link again (Back, click, Back, click) is not a loop; only rewrites nothing
        // asked for (redirects, scripts) count (QA #1162). Typed loads clear the list (`userDidLoad`).
        if type != .linkActivated {
            if recentRewrites.filter({ $0.raw == url }).count >= Self.loopLimit {
                rewriteLoopsBroken += 1
                return .proceed
            }
            recentRewrites.append((url, now))
            if recentRewrites.count > 16 { recentRewrites.removeFirst(recentRewrites.count - 16) }
        }
        lastRewrite = target
        pendingUpgrade = upgrade
        note("rewrite \(url.absoluteString) -> \(target.absoluteString) type=\(type.rawValue)")
        var request = action.request
        request.url = target
        return .rewrite(request)
    }

    /// Loads the rewritten request (after the original navigation was cancelled) and starts an attempt if it is an
    /// upgrade.
    func perform(_ request: URLRequest, replacing source: URL, in tab: WebKitTab) {
        guard let webView = tab.webView, let target = request.url else { pendingUpgrade = nil; return }
        let navigation = webView.load(request)
        note("load \(target.absoluteString)")
        if let upgrade = pendingUpgrade {
            pendingUpgrade = nil
            startAttempt(Attempt(navigation: navigation, httpsURL: target, fallbackURL: upgrade.fallbackURL,
                                 authority: upgrade.authority, profileID: tab.profile.id), in: tab)
        } else if var current = attempt, source.host()?.lowercased() == current.httpsURL.host()?.lowercased() {
            // Cleaning inside the attempt's own navigation (a typed address or a redirect on the tried host): the
            // new load carries the attempt on.
            current.navigation = navigation
            current.httpsURL = target
            if let fallback = HTTPSUpgradePolicy.fallbackURL(for: target, original: nil) { current.fallbackURL = fallback }
            attempt = current
        }
    }

    // MARK: Typed addresses

    /// The address `WebKitTab.load` should really load: typed text without a scheme whose host already fell back
    /// in this session goes straight to http.
    func addressToLoad(_ url: URL, tab: WebKitTab) -> URL {
        guard url.scheme?.lowercased() == "https", SchemelessAddresses.contains(url),
              let http = HTTPSUpgradePolicy.fallbackURL(for: url, original: nil),
              let authority = HTTPSUpgradePolicy.authority(of: http),
              HTTPSUpgradePolicy.remembersFallback(authority, profileID: tab.profile.id) else { return url }
        return http
    }

    /// The user loaded `url` (typed, picked, opened from outside). A typed address without a scheme that went to
    /// https becomes an attempt, so it can fall back to http.
    func userDidLoad(_ url: URL, navigation: WKNavigation?, tab: WebKitTab) {
        note("user-load \(url.absoluteString)")
        triedInNavigation = []
        lastRewrite = nil
        recentRewrites = []
        pendingUserLoads.append(url)
        if pendingUserLoads.count > 8 { pendingUserLoads.removeFirst() }
        guard url.scheme?.lowercased() == "https", SchemelessAddresses.contains(url),
              let http = HTTPSUpgradePolicy.fallbackURL(for: url, original: nil),
              HTTPSUpgradePolicy.upgradeTarget(for: http) != nil,
              Self.isEnabled(.httpsUpgrade, for: http, profile: tab.profile),
              let authority = HTTPSUpgradePolicy.authority(of: http),
              !HTTPSUpgradePolicy.remembersFallback(authority, profileID: tab.profile.id) else { return }
        startAttempt(Attempt(navigation: navigation, httpsURL: url, fallbackURL: http, authority: authority,
                             profileID: tab.profile.id), in: tab)
    }

    // MARK: Navigation events

    /// A main-frame response arrived (the server answered over https).
    func didReceiveResponse(_ url: URL?) {
        guard let current = attempt, let url, url.scheme?.lowercased() == "https",
              url.host()?.lowercased() == current.httpsURL.host()?.lowercased() else { return }
        markAnswered()
    }

    /// The answer is a file, from whichever host the address led to.
    func didReceiveFile() { if attempt != nil { markAnswered() } }

    /// Returns true when the failure was an upgraded load's and Aere fell back to http (no error card).
    func didFailProvisional(_ navigation: WKNavigation?, error: Error, tab: WebKitTab) -> Bool {
        guard let current = attempt, let navigation, navigation === current.navigation else { return false }
        let nsError = error as NSError
        note("fail \(nsError.domain) \(nsError.code)")
        let cancelled = (nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled)
            || (nsError.domain == "WebKitErrorDomain" && (nsError.code == 102 || nsError.code == 204))
        if cancelled {
            // Stopped by the user, replaced by another load, or turned into a download: nothing to fall back from.
            endAttempt()
            return false
        }
        fallBack(current, reason: .failed(domain: nsError.domain, code: nsError.code), tab: tab)
        return true
    }

    func didCommit(_ navigation: WKNavigation?, tab: WebKitTab) {
        let committed = tab.webView?.url
        note("commit \(committed?.absoluteString ?? "nil")")
        var status = HTTPSUpgradeStatus.none
        if let current = attempt, let navigation, navigation === current.navigation {
            endAttempt()
            if committed?.scheme?.lowercased() == "https" { status = .upgraded }
        } else if let navigation, navigation === fallbackNavigation {
            status = .fellBack
        }
        if status == .none, let committed, committed.scheme?.lowercased() == "http",
           let authority = HTTPSUpgradePolicy.authority(of: committed),
           HTTPSUpgradePolicy.remembersFallback(authority, profileID: tab.profile.id) {
            status = .fellBack
        }
        fallbackNavigation = nil
        triedInNavigation = []
        lastRewrite = nil
        pendingUserLoads = []
        if tab.state.httpsUpgradeStatus != status { tab.state.httpsUpgradeStatus = status }
    }

    /// The user pressed stop (⌘.): an attempt under way ends, so its timer can't load the http page afterwards.
    func userStopped() {
        note("stop")
        endAttempt()
        pendingUpgrade = nil
        pendingUserLoads = []
    }

    /// The tab closed or its web view went away.
    func reset() {
        endAttempt()
        pendingUpgrade = nil
        fallbackNavigation = nil
        triedInNavigation = []
        lastRewrite = nil
        pendingUserLoads = []
    }

    // MARK: Attempts

    private func startAttempt(_ started: Attempt, in tab: WebKitTab) {
        endAttempt()
        attemptSerial += 1
        var new = started
        new.serial = attemptSerial
        attempt = new
        triedInNavigation.insert(new.authority)
        upgradeAttempts += 1
        note("attempt \(new.httpsURL.absoluteString)")
        let serial = new.serial
        attemptTimer = Timer.scheduledTimer(withTimeInterval: HTTPSUpgradePolicy.fallbackTimeout, repeats: false) {
            [weak self, weak tab] _ in
            MainActor.assumeIsolated {
                // By serial, not navigation: a clean-up reload of a typed address carries the attempt to a new
                // `WKNavigation` (QA #1160).
                guard let self, let tab, let current = self.attempt, !current.answered, current.serial == serial else { return }
                self.fallBack(current, reason: .timedOut, tab: tab)
            }
        }
    }

    private func markAnswered() {
        attempt?.answered = true
        attemptTimer?.invalidate()
        attemptTimer = nil
    }

    private func endAttempt() {
        attempt = nil
        attemptTimer?.invalidate()
        attemptTimer = nil
    }

    private func fallBack(_ failed: Attempt, reason: FallbackReason, tab: WebKitTab) {
        endAttempt()
        HTTPSUpgradePolicy.rememberFallback(failed.authority, profileID: failed.profileID)
        fallbacks.append((failed.authority, reason))
        note("fall-back \(failed.fallbackURL.absoluteString) \(reason)")
        guard !tab.isClosed, let webView = tab.webView else { return }
        lastRewrite = nil
        // Loading the http address also cancels a hanging https load (its -999 failure is ignored).
        tab.downloadStarts.carriesOn()
        fallbackNavigation = webView.load(URLRequest(url: failed.fallbackURL))
    }

    // MARK: Helpers

    /// The switch for `column` on `url`'s site (the global switch when the per-site answers aren't available).
    static func isEnabled(_ column: PrivacySiteColumn, for url: URL, profile: TabProfile) -> Bool {
        if let settings = PrivacySiteSettings.current { return settings.effectiveFlag(column, profile: profile, url: url) }
        return column == .httpsUpgrade ? AereSettings.shared.httpsUpgradeEnabled : AereSettings.shared.linkCleaningEnabled
    }

    /// `a` and `b` are the same host, or one is the other's `www.` twin.
    nonisolated static func sameSite(_ a: String, _ b: String) -> Bool {
        func bare(_ host: String) -> String { host.hasPrefix("www.") ? String(host.dropFirst(4)) : host }
        return bare(a) == bare(b)
    }

    /// A fragment-only move on the page on screen (`#section`): never rewritten.
    nonisolated static func isSameDocument(_ url: URL, current: URL?) -> Bool {
        guard let current, url.fragment != nil else { return false }
        func withoutFragment(_ url: URL) -> String {
            let text = url.absoluteString
            return text.firstIndex(of: "#").map { String(text[..<$0]) } ?? text
        }
        return withoutFragment(url) == withoutFragment(current)
    }
}

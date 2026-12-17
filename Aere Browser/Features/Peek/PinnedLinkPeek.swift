//
//  PinnedLinkPeek.swift
//  Aere Browser
//
//  (2026-12-13) A pinned tab keeps its site: a plain left click on a link to ANOTHER site opens that link in Peek, and
//  the pinned tab stays where it was. Favorites count as pinned (they behave like pinned tabs everywhere else: never
//  archived, closing only unloads them, Back to Pinned URL). Today tabs are unchanged.
//
//  Only a person's plain link click is taken (`isPlainLinkClick`): navigation type `.linkActivated`, the main frame
//  as its target (target=_blank / window.open keep their own path), no ⌘ / ⇧ / ⌥ / ⌃ and not the middle or right
//  button (those keep their current meaning: background tab, Peek, download, menu), a GET that is not a server
//  redirect, and WebKit saw a user gesture. Script navigations (`location = …`), redirects and form posts are never
//  taken. "Another site" is a different registrable domain from the Public Suffix List (`SiteIdentity`):
//  mail.example.com → docs.example.com stays in the tab; example.com → example.org, or a.github.io → b.github.io,
//  goes to Peek.
//
//  The host decides whether the tab is pinned (`TabHost.tab(_:peeksCrossSiteLinkTo:)`, Workspace); agent-controlled
//  tabs and tabs no window shows navigate as before.
//

import Foundation
import PublicSuffixList
import WebKit

nonisolated enum SiteIdentity {
    /// The registrable domain of a host ("news.bbc.co.uk" → "bbc.co.uk", "a.github.io" → "a.github.io"), from the
    /// Public Suffix List. IP addresses, single-label hosts ("localhost") and hosts that are themselves a public suffix
    /// are their own site.
    static func site(ofHost raw: String) -> String {
        let host = plain(raw)
        guard !host.isEmpty, !host.contains(":"), host.contains(".") else { return host }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        if labels.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) { return host }
        return PublicSuffixList.effectiveTLDPlusOne(host) ?? host
    }

    /// Whether `host` is `site` or a subdomain of it, and the same site: "docs.example.com" is within "example.com";
    /// "alice.github.io" is not within "github.io", which is a site of its own. What forgetting a site goes by, everywhere.
    static func host(_ host: String, isWithin site: String) -> Bool {
        let host = plain(host), site = plain(site)
        guard !host.isEmpty, !site.isEmpty else { return false }
        return host == site || host.hasSuffix("." + site) && self.site(ofHost: host) == self.site(ofHost: site)
    }

    /// Lower case, without IPv6 brackets and the dots a name may end in, and an international name in punycode ("bücher.de" →
    /// "xn--bcher-kva.de"), which is how the list and WebKit have it.
    private static func plain(_ host: String) -> String {
        URLDisplay.asciiHost(host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[].")))
    }

    /// Whether two web addresses are on different sites (different registrable domains). Nil hosts are never "other".
    static func isCrossSite(_ url: URL, from page: URL?) -> Bool {
        guard let host = url.host, !host.isEmpty, let pageHost = page?.host, !pageHost.isEmpty else { return false }
        return site(ofHost: host) != site(ofHost: pageHost)
    }
}

@MainActor
enum PinnedLinkPeek {
    /// A person's plain link click aimed at the tab itself (see the file header).
    static func isPlainLinkClick(_ action: WKNavigationAction, in webView: WKWebView) -> Bool {
        guard action.navigationType == .linkActivated, action.targetFrame?.isMainFrame == true,
              action.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
              // WebKit's button mask: 1 = left; 0 = no button (Return on a focused link). Middle (4) and right (2) keep theirs.
              action.buttonNumber == 1 || action.buttonNumber == 0,
              (action.request.httpMethod ?? "GET").uppercased() == "GET",
              !action.shouldPerformDownload,
              !AgentNavigationHooks.isRedirect(action) else { return false }
        // WebKit's own gesture flag; without it, a real mouse or key press on the page in the last second.
        if let answer = PopupBlocker.webKitUserInitiated(action) { return answer }
        guard let pressed = (webView as? AereWebView)?.lastUserInputAt else { return false }
        return ProcessInfo.processInfo.systemUptime - pressed <= PopupBlocker.gestureWindow
    }

    /// Whether a plain click from `page` to `url` leaves the site (both http(s)).
    static func leavesSite(_ url: URL, from page: URL?) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              ["http", "https"].contains(page?.scheme?.lowercased() ?? "") else { return false }
        return SiteIdentity.isCrossSite(url, from: page)
    }
}

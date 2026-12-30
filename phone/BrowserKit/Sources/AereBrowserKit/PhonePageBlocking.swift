//
//  PhonePageBlocking.swift
//  AereBrowserKit
//
//  (iPhone browser) What one tab's page gets of `PhoneBlocking`: WebKit's rules for the site it goes to, the scripts some sites need
//  against their ads, and the Mac's script that rejects cookie banners. It only ever rejects them (`CookieBannerScript`).
//

#if canImport(WebKit)
import Foundation
import WebKit

@MainActor
public final class PhonePageBlocking {
    private let blocking: PhoneBlocking
    private let profile: () -> UUID?
    private let controller: WKUserContentController
    /// The page's own, which stay whatever site it is.
    private let own: [WKUserScript]
    private(set) var attached: [WKContentRuleList] = []
    private(set) var added: [String] = []
    /// The page that is there or on its way.
    private var address: URL?
    /// Whose banner was dealt with on this page: another frame needn't do it again.
    private var handled: Set<String> = []
    /// How often a page's address was cleaned, and since when.
    private var cleaning: (page: String, count: Int, since: Date)?

    /// Nothing to do with ads: what else a page needs from its start.
    private let more: (URL?) -> [WKUserScript]

    /// `controller`: with the page's own scripts in it. `profile`: the tab's.
    public init(_ blocking: PhoneBlocking, controller: WKUserContentController, more: @escaping (URL?) -> [WKUserScript] = { _ in [] }, profile: @escaping () -> UUID?) {
        self.blocking = blocking
        self.controller = controller
        self.profile = profile
        self.more = more
        // (A copy of our own: WebKit's list goes on changing, and is empty once the scripts are taken out.)
        own = controller.userScripts.map { $0 }
        controller.addScriptMessageHandler(BannerMessages(page: self), contentWorld: .banners, name: "aereCookies")
        blocking.add(self)
        attach()
    }

    /// Before the page there is loaded, also after a redirect.
    public func prepare(for url: URL?) {
        address = url
        attach()
        var scripts: [WKUserScript] = []
        if let url, let id = profile() {
            if blocking.blocksAds(on: url, profile: id), let rules = blocking.rules { scripts = rules.plan.userScripts(for: url, filed: rules.filed) }
            if blocking.rejectsBanners(on: url, profile: id) { scripts.append(Self.banners) }
        }
        scripts += more(url)
        let new = scripts.map(\.source)
        guard new != added else { return }
        added = new
        controller.removeAllUserScripts()
        (own + scripts).forEach(controller.addUserScript)
    }

    /// A copy of the page there, for paper, loads no more than the page did.
    public func attach(to copy: WKUserContentController) { attached.forEach(copy.add) }

    /// It is there.
    public func arrived(at url: URL?) {
        handled = []
        settle(at: url)
    }

    /// The page there stays: what was on its way didn't come, or became a file.
    public func settle(at url: URL?) {
        guard url != address else { return }
        address = url
        attach()
    }

    /// Without what the lists say only follows the person around (`?gclid=…`). Nil: there is nothing to take away.
    public func cleaned(_ url: URL) -> URL? {
        guard let id = profile(), blocking.blocksAds(on: url, profile: id), let rules = blocking.rules, !rules.plan.removeParamRules.isEmpty,
              !rules.plan.documentExceptions(matching: url, filed: rules.filed).contains(where: \.disablesDocument),
              let cleaned = RemoveParamEngine.clean(url: url, rules: rules.plan.removeParamRules), cleaned != url else { return nil }
        // A site that puts it back each time, or something new, gets its way, or this would go on forever.
        let page = (url.host() ?? "") + url.path()
        if cleaning?.page != page || Date().timeIntervalSince(cleaning!.since) > 30 { cleaning = (page, 0, Date()) }
        guard cleaning!.count < 3 else { return nil }
        cleaning!.count += 1
        return cleaned
    }

    /// Only what differs: WebKit swaps a hundred thousand rules otherwise, in the middle of a page's load. (The Mac's lesson.)
    func attach() {
        var wanted: [WKContentRuleList] = []
        if let id = profile(), blocking.blocksAds(on: address, profile: id) {
            if let starter = blocking.starter { wanted.append(starter) }
            if let rules = blocking.rules {
                let skipped = rules.plan.skippedSiteHidingShards(rules.plan.hashes, topURL: address)
                wanted += zip(rules.plan.hashes, rules.shards).filter { !skipped.contains($0.0) }.map(\.1)
            }
        }
        let old = Set(attached.map(\.identifier)), new = Set(wanted.map(\.identifier))
        guard old != new else { return }
        for list in attached where !new.contains(list.identifier) { controller.remove(list) }
        for list in wanted where !old.contains(list.identifier) { controller.add(list) }
        attached = wanted
    }

    // MARK: Cookie banners

    private static let banners = WKUserScript(source: CookieBannerScript.source, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .banners)

    /// What the script asks, in any frame. `page`: the address of the whole page. Anything could be in it, so only what is known counts.
    func answer(_ message: Any, page: URL?) -> [String: Any]? {
        guard let message = message as? [String: Any], let platform = message["cmp"] as? String, CookieBannerScript.platforms.contains(platform), let id = profile() else { return nil }
        switch message["kind"] as? String {
        case "permit": return ["allow": blocking.rejectsBanners(on: page, profile: id)]
        case "status": return ["handled": handled.contains(platform)]
        case "handled": handled.insert(platform)
        default: break
        }
        return nil
    }
}

extension WKContentWorld {
    /// The page can't see or call what is in it.
    static let banners = WKContentWorld.world(name: "aere")
}

/// WebKit keeps whoever it tells.
private final class BannerMessages: NSObject, WKScriptMessageHandlerWithReply {
    private weak var page: PhonePageBlocking?
    init(page: PhonePageBlocking) { self.page = page }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
        (page?.answer(message.body, page: message.webView?.url), nil)
    }
}
#endif

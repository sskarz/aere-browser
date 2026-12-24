//
//  PhoneFeeds.swift
//  AereBrowserKit
//
//  (iPhone browser) Asks the feeds of the folders that fill themselves (`PhoneFeed`): when the app is opened and every half hour while it is.
//

import Foundation
import Observation

@MainActor @Observable
public final class PhoneFeeds {
    /// `etag`, `lastModified`: what the answer before said, so that nothing is sent twice.
    typealias Ask = @MainActor (_ address: URL, _ etag: String?, _ lastModified: String?) async -> PhoneFeedAnswer

    /// The folders being asked right now.
    public private(set) var reading: Set<UUID> = []
    @ObservationIgnored private let ask: Ask
    @ObservationIgnored weak var browser: PhoneBrowser?

    init(ask: Ask? = nil) { self.ask = ask ?? Self.askServer }

    private var folders: [PhoneItem] { browser?.sidebar.items.filter { $0.feed != nil } ?? [] }

    /// Those that weren't read for half an hour. One that failed is tried again the next time.
    func wake(now: Date = Date()) {
        for folder in folders where folder.feed?.trouble != nil || now.timeIntervalSince(folder.feed?.readAt ?? .distantPast) >= PhoneFeed.interval || (folder.feed?.readAt ?? now) > now {
            Task { await read(folder.id) }
        }
    }

    public func read(_ folder: UUID) async {
        guard let browser, let feed = browser.sidebar[folder]?.feed, reading.insert(folder).inserted else { return }
        let answer = await ask(feed.address, feed.etag, feed.lastModified)
        reading.remove(folder)
        browser.change { $0.read(folder, answer) }
    }

    public func markAllRead(_ folder: UUID) { browser?.change { $0.markAllRead(folder) } }

    /// A new folder in the Space, when the address answers. Returns what is wrong with it otherwise.
    public func add(_ text: String, in space: UUID) async -> String? {
        guard let browser, let address = Self.address(text) else { return "Enter the address of a feed or of a GitHub repository." }
        switch await ask(address, nil, nil) {
        case .trouble(let text): return text
        case .nothingNew: return "The server didn\u{2019}t send anything."
        case .news(let news, let etag, let lastModified):
            if Task.isCancelled { return nil }
            return browser.change { $0.addFeed(address, in: space, news, etag: etag, lastModified: lastModified) } == nil ? "This Space is gone." : nil
        }
    }

    static func address(_ text: String) -> URL? {
        #if !os(Linux)
        if let repository = GitHubSource(typed: text) { return URL(string: repository.storedAddress) }
        #endif
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Some sites hand out feed:// addresses.
        let plain = text.lowercased().hasPrefix("feed://") ? "https://" + text.dropFirst(7) : text
        return AddressResolver.url(from: plain).flatMap { LiveFeedText.link($0.absoluteString, relativeTo: nil) }.flatMap(secure)
    }

    /// iOS lets the app itself ask only over https (pages are another matter).
    private static func secure(_ url: URL) -> URL? {
        guard url.scheme?.lowercased() == "http", var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return url }
        parts.scheme = "https"
        if parts.port == 80 { parts.port = nil }
        return parts.url
    }

    /// The feeds a page says it has, for `callAsyncJavaScript`. (The Mac's `WebKitTab.feedDiscoveryScript`.)
    public nonisolated static let findScript = """
        const found = [];
        for (const link of document.querySelectorAll('link[rel~="alternate" i]')) {
          const type = (link.getAttribute('type') || '').toLowerCase().split(';')[0].trim(), href = link.getAttribute('href');
          if (href && (type === 'application/rss+xml' || type === 'application/atom+xml')) { try { found.push(new URL(href, document.baseURI).href); } catch {} }
          if (found.length >= 5) break;
        }
        return found;
        """

    /// Of what a page said, the first that can be one. A page of a repository on GitHub is one itself.
    public static func offer(_ found: [String], page: URL?) -> String? {
        #if !os(Linux)
        if let page, page.scheme == "https", page.host() == "github.com", let repository = GitHubSource(typed: page.absoluteString) { return "github.com/\(repository.slug)" }
        #endif
        return found.lazy.compactMap { LiveFeedText.link($0, relativeTo: page).flatMap(secure)?.absoluteString }.first
    }

    #if os(Linux)
    private static func askServer(_ address: URL, _ etag: String?, _ lastModified: String?) async -> PhoneFeedAnswer { .trouble("Not here.") }
    #else
    /// GitHub said "slow down" until then.
    private static var githubRest: Date?

    private static func askServer(_ address: URL, _ etag: String?, _ lastModified: String?) async -> PhoneFeedAnswer {
        guard let repository = GitHubSource(stored: address) else {
            let version = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
            let agent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(version).0 Mobile/15E148 Safari/604.1"
            return switch await FeedFetcher.fetch(address, etag: etag, lastModified: lastModified, userAgent: agent) {
            case .updated(let feed, let etag, let lastModified): .news(feed, etag: etag, lastModified: lastModified)
            case .notModified: .nothingNew
            case .failed(let text): .trouble(text)
            }
        }
        if let githubRest, githubRest > Date() { return .trouble(slowDown(githubRest)) }
        // Without a token: only what everyone can see. (Private repositories and "waits for my review" are on the Mac.)
        return switch await GitHubPullFetcher.fetch(repository, token: nil, etag: etag) {
        case .updated(let feed, let etag): .news(feed, etag: etag, lastModified: nil)
        case .notModified: .nothingNew
        case .notFound: .trouble("GitHub has no such repository, or it is private.")
        case .needsToken: .trouble("This needs a GitHub token. Aere on your Mac can keep one.")
        case .rateLimited(let until): rest(until)
        case .failed(let text): .trouble(text)
        }
    }

    private static func rest(_ until: Date) -> PhoneFeedAnswer {
        githubRest = until
        return .trouble(slowDown(until))
    }

    private static func slowDown(_ until: Date) -> String { "GitHub wants a pause until \(until.formatted(date: .omitted, time: .shortened))." }
    #endif
}

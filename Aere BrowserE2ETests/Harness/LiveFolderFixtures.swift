@testable import Aere_Browser
import AppKit
import Foundation
import os
import XCTest

/// (M14) Feed fixtures for the Live Folder tests: generated RSS / Atom documents and routes on the loopback
/// fixture server. Nothing here ever reaches a real feed.
nonisolated struct FixtureFeedItem: Sendable {
    var title: String
    var link: String
    var guid: String?
    /// Seconds before `FixtureFeed.baseDate` (bigger = older).
    var age: Int

    init(_ title: String, link: String? = nil, guid: String? = nil, age: Int = 0) {
        self.title = title
        self.link = link ?? "/story/\(title.replacingOccurrences(of: " ", with: "-").lowercased())"
        self.guid = guid
        self.age = age
    }
}

/// A feed whose content tests change between refreshes, with an ETag.
nonisolated final class FixtureFeed: @unchecked Sendable {
    nonisolated static let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
    private let lock = OSAllocatedUnfairLock(initialState: (body: "", version: 1))
    let isAtom: Bool

    init(atom: Bool = false) {
        isAtom = atom
    }

    var version: Int { lock.withLock { $0.version } }

    func set(_ items: [FixtureFeedItem], title: String = "Fixture Feed") {
        let body = isAtom ? Self.atom(items, title: title) : Self.rss(items, title: title)
        lock.withLock { $0.body = body; $0.version += 1 }
    }

    func setRaw(_ body: String) {
        lock.withLock { $0.body = body; $0.version += 1 }
    }

    /// 200 with an ETag, or 304 when the request's `If-None-Match` matches it.
    func response(for request: LocalHTTPFixtureServer.RecordedRequest) -> LocalHTTPFixtureServer.HTTPResponse {
        let (body, version) = lock.withLock { ($0.body, $0.version) }
        let etag = "\"v\(version)\""
        if request.headers["if-none-match"] == etag {
            return .init(statusCode: 304, statusText: "Not Modified", contentType: "application/xml",
                         headers: ["ETag": etag], body: Data())
        }
        return .init(contentType: isAtom ? "application/atom+xml" : "application/rss+xml; charset=utf-8",
                     headers: ["ETag": etag, "Last-Modified": "Mon, 01 Jan 2026 00:00:00 GMT"], body: Data(body.utf8))
    }

    static func rfc822(_ age: Int) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return formatter.string(from: baseDate.addingTimeInterval(TimeInterval(-age)))
    }

    static func iso(_ age: Int) -> String {
        ISO8601DateFormatter().string(from: baseDate.addingTimeInterval(TimeInterval(-age)))
    }

    static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    static func rss(_ items: [FixtureFeedItem], title: String) -> String {
        let rows = items.map { item in
            """
            <item><title>\(escaped(item.title))</title><link>\(escaped(item.link))</link>
            <guid isPermaLink="false">\(escaped(item.guid ?? item.link))</guid><pubDate>\(rfc822(item.age))</pubDate></item>
            """
        }.joined(separator: "\n")
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0"><channel><title>\(escaped(title))</title><link>/</link><description>Fixture</description>
        \(rows)
        </channel></rss>
        """
    }

    static func atom(_ items: [FixtureFeedItem], title: String) -> String {
        let rows = items.map { item in
            """
            <entry><title>\(escaped(item.title))</title><link rel="self" href="/self"/><link rel="alternate" href="\(escaped(item.link))"/>
            <id>\(escaped(item.guid ?? item.link))</id><updated>\(iso(item.age))</updated></entry>
            """
        }.joined(separator: "\n")
        return """
        <?xml version="1.0" encoding="utf-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom"><title>\(escaped(title))</title>
        \(rows)
        </feed>
        """
    }
}

extension AereE2ETestCase {
    /// Serves `feed` at `path` (conditional GET included).
    @discardableResult
    func serve(_ feed: FixtureFeed, at path: String) -> FixtureFeed {
        fixtureServer.registerRoute(path) { feed.response(for: $0) }
        return feed
    }

    /// Serves a fixed body at `path`.
    func serveBody(_ body: String, at path: String, contentType: String = "application/rss+xml") {
        fixtureServer.registerRoute(path) { _ in .init(contentType: contentType, body: Data(body.utf8)) }
    }

    /// `count` stories, newest first (story 1 is the newest), listed in the feed oldest-first on purpose so the
    /// parser's sort is what puts them in order.
    func stories(_ count: Int, prefix: String = "Story") -> [FixtureFeedItem] {
        (1...count).reversed().map { FixtureFeedItem("\(prefix) \($0)", age: $0 * 60) }
    }

    /// The live folder's rows in sidebar order.
    func liveRows(_ folderID: UUID) throws -> [SidebarItem] {
        let workspace = try workspace
        return workspace.liveFolders.liveItemIDs(in: folderID).compactMap { workspace.items[$0] }
    }

    func liveFolderID() throws -> UUID {
        try XCTUnwrap(try workspace.liveFolders.folders.keys.first, "Expected a live folder")
    }

    /// Waits for the next completed fetch (any folder) to land.
    func waitForRefresh(after count: Int, timeout: TimeInterval = 10) async -> Bool {
        guard let model = try? workspace.liveFolders else { return false }
        return await waitUntil(timeout: timeout) { model.completedRefreshes > count && !model.folders.values.contains { $0.isRefreshing } }
    }
}

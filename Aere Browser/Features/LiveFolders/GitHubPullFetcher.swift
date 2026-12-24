//
//  GitHubPullFetcher.swift
//  Aere Browser
//
//  (2026-12-10 system round, GitHub Live Folders) Fetches a repository's pull requests from GitHub's REST API into
//  the same `ParsedFeed` a feed produces, so a GitHub folder reuses every row / unread / merge rule of Live Folders.
//
//  Safety (same bar as `FeedFetcher`, which does the actual request): https only (the loopback fixture only under
//  tests), no cookies / cache / credentials except an explicit `Authorization` header when the user saved a token
//  (never sent to another host, even by a redirect), ≤ 5 MiB, 20 s. The answer is untrusted JSON: strict shapes,
//  every title one sanitized line, every link must be `https://github.com/…/pull/N`. Rate limits are honoured:
//  403 / 429 with `Retry-After` or `X-RateLimit-Reset` become a back-off the model obeys (no retry before then).
//  The iPhone app uses this file too (docs/features/iphone-browser.md): nothing of the Mac app that isn't linked there too.
//

import Foundation

nonisolated enum GitHubFetchResult: Sendable, Equatable {
    /// `etag` is nil when not every page was read (the next refresh must not be conditional then).
    case updated(ParsedFeed, etag: String?)
    case notModified
    case notFound
    case rateLimited(until: Date)
    case needsToken
    case failed(String)
}

nonisolated enum GitHubPullFetcher {
    static let userAgent = "Aere-Browser"
    /// A back-off is at least this long and at most this long, whatever the server says.
    /// (A test lowers the minimum so a back-off can be seen to end.)
    nonisolated(unsafe) static var minimumBackoff: TimeInterval = 30
    static let maximumBackoff: TimeInterval = 7_200
    static let defaultBackoff: TimeInterval = 60

    static func requestURL(for source: GitHubSource, base: URL) -> URL? {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        let prefix = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        switch source.state {
        case .open:
            components.path = "\(prefix)/repos/\(source.owner)/\(source.repo)/pulls"
            components.queryItems = [URLQueryItem(name: "state", value: "open"), URLQueryItem(name: "sort", value: "created"),
                                     URLQueryItem(name: "direction", value: "desc"),
                                     URLQueryItem(name: "per_page", value: String(GitHubAPI.maxRows))]
        case .reviewRequested, .assigned:
            let qualifier = source.state == .assigned ? "assignee:@me" : "review-requested:@me"
            components.path = "\(prefix)/search/issues"
            components.queryItems = [URLQueryItem(name: "q", value: "is:pr is:open \(qualifier) repo:\(source.slug)"),
                                     URLQueryItem(name: "sort", value: "created"), URLQueryItem(name: "order", value: "desc"),
                                     URLQueryItem(name: "per_page", value: String(GitHubAPI.maxRows))]
        }
        return components.url
    }

    static func fetch(_ source: GitHubSource, token: String?, etag: String?, base: URL = GitHubAPI.base,
                      timeout: TimeInterval = LiveFeedLimits.defaultTimeout, now: Date = Date()) async -> GitHubFetchResult {
        if source.state.needsToken, token == nil { return .needsToken }
        guard let first = requestURL(for: source, base: base) else { return .failed("The GitHub address couldn't be built.") }
        var collected: [ParsedFeedItem] = []
        var firstETag: String?
        var complete = true
        var next: URL? = first
        var page = 0
        while let url = next, page < GitHubAPI.maxPages {
            var headers = ["User-Agent": userAgent, "Accept": "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28"]
            if let token { headers["Authorization"] = "Bearer \(token)" }
            if page == 0, let etag { headers["If-None-Match"] = etag }
            let outcome = await FeedFetcher.fetchRaw(url, headers: headers, timeout: timeout,
                                                     sameHostRedirectsOnly: token != nil)
            switch outcome {
            case .failed(let message):
                if page == 0 { return .failed(message) }
                complete = false
                next = nil
                continue
            case .response(let data, let http):
                switch http.statusCode {
                case 304 where page == 0: return .notModified
                case 200:
                    break
                case 404 where page == 0: return .notFound
                case 401: return .failed("GitHub didn't accept the saved token.")
                case 403, 429:
                    if let until = backoff(from: http, body: data, now: now) { return .rateLimited(until: until) }
                    return .failed("GitHub refused the request (HTTP \(http.statusCode)).")
                default:
                    if page == 0 { return .failed("GitHub answered HTTP \(http.statusCode).") }
                    complete = false
                    next = nil
                    continue
                }
                guard let items = parse(data, state: source.state) else {
                    if page == 0 { return .failed("GitHub's answer wasn't what Aere expected.") }
                    complete = false
                    next = nil
                    continue
                }
                if page == 0 { firstETag = http.value(forHTTPHeaderField: "ETag") }
                collected += items
                page += 1
                next = collected.count >= GitHubAPI.maxRows ? nil : nextLink(in: http, base: base)
            }
        }
        // A page cut short by the page cap or the 25 rows is fine; a page that failed means no conditional refresh
        // (#1229: an ETag of page 1 alone would make the next refresh a 304 over a list we only half read).
        var seen = Set<String>()
        let rows = collected.filter { seen.insert($0.guid).inserted }
            .sorted { ($0.published ?? .distantPast) > ($1.published ?? .distantPast) }
            .prefix(GitHubAPI.maxRows)
        let feed = ParsedFeed(items: Array(rows), title: source.folderTitle, skipped: 0)
        return .updated(feed, etag: complete ? firstETag : nil)
    }

    // MARK: Rate limit

    /// (#1228) The moment to try again when this 403 / 429 is a rate limit (or a secondary limit); nil for any other refusal.
    static func backoff(from http: HTTPURLResponse, body: Data, now: Date) -> Date? {
        func header(_ name: String) -> String? { http.value(forHTTPHeaderField: name) }
        var seconds: TimeInterval?
        if let value = header("Retry-After") {
            if let number = TimeInterval(value.trimmingCharacters(in: .whitespaces)) {
                seconds = number
            } else if let date = HTTPDateParser.date(value) {
                seconds = date.timeIntervalSince(now)
            }
        }
        if seconds == nil, header("X-RateLimit-Remaining") == "0", let reset = header("X-RateLimit-Reset").flatMap(TimeInterval.init) {
            seconds = Date(timeIntervalSince1970: reset).timeIntervalSince(now)
        }
        if seconds == nil {
            let text = String(decoding: body.prefix(2_000), as: UTF8.self).lowercased()
            guard http.statusCode == 429 || text.contains("rate limit") else { return nil }
            seconds = defaultBackoff
        }
        let clamped = min(maximumBackoff, max(minimumBackoff, seconds?.isFinite == true ? seconds! : defaultBackoff))
        return now.addingTimeInterval(clamped)
    }

    // MARK: Pagination

    /// The `rel="next"` address of a `Link` header, only when it stays on the API's own origin and endpoints (#1232:
    /// the token rides on every page request, so a hostile `next` must never lead elsewhere).
    static func nextLink(in http: HTTPURLResponse, base: URL) -> URL? {
        guard let header = http.value(forHTTPHeaderField: "Link"), header.count <= 4_096 else { return nil }
        for part in header.split(separator: ",") {
            let pieces = part.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            guard pieces.count >= 2, pieces[0].hasPrefix("<"), pieces[0].hasSuffix(">"),
                  pieces.dropFirst().contains(where: { $0.replacingOccurrences(of: " ", with: "") == "rel=\"next\"" }) else { continue }
            let raw = String(pieces[0].dropFirst().dropLast())
            guard let url = URL(string: raw), url.scheme?.lowercased() == base.scheme?.lowercased(),
                  url.host()?.lowercased() == base.host()?.lowercased(), url.port == base.port,
                  url.user == nil, url.password == nil else { return nil }
            let path = url.path
            guard path.contains("/repos/") || path.hasSuffix("/search/issues") else { return nil }
            return url
        }
        return nil
    }

    // MARK: Parsing

    /// Rows from one page (`[...]` for the pulls endpoint, `{"items": [...]}` for search); nil when the shape is wrong.
    static func parse(_ data: Data, state: GitHubSource.State) -> [ParsedFeedItem]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        let list: [Any]
        if state == .open {
            guard let array = json as? [Any] else { return nil }
            list = array
        } else {
            guard let object = json as? [String: Any], let array = object["items"] as? [Any] else { return nil }
            list = array
        }
        var rows: [ParsedFeedItem] = []
        for case let entry as [String: Any] in list.prefix(100) {
            guard let number = integer(entry["number"]), (1...100_000_000).contains(number),
                  let rawTitle = entry["title"] as? String, rawTitle.count <= 4_096,
                  let link = pullLink(entry["html_url"] as? String, number: number) else { continue }
            var title = "#\(number) " + LiveFeedText.oneLine(rawTitle, limit: LiveFeedLimits.maxTitleCharacters - 12)
            if (entry["draft"] as? Bool) == true { title += " (draft)" }
            let created = (entry["created_at"] as? String).flatMap { $0.count <= 40 ? ISO8601DateFormatter().date(from: $0) : nil }
            rows.append(ParsedFeedItem(guid: "github-pr-\(number)", title: title, url: link, published: created))
        }
        return rows
    }

    /// A whole number, not a Bool and not a fractional number (#1231: `true as? Int` succeeds on a JSON `true`).
    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double == double.rounded(), abs(double) < 1e12 else { return nil }
        return number.intValue
    }

    /// Only `https://github.com/<owner>/<repo>/pull/<n>` (no credentials, port, query or fragment).
    static func pullLink(_ raw: String?, number: Int) -> URL? {
        guard let raw, raw.count <= LiveFeedLimits.maxLinkCharacters, let url = URL(string: raw),
              url.scheme == "https", url.host()?.lowercased() == "github.com", url.port == nil, url.user == nil,
              url.password == nil, url.query == nil, url.fragment == nil else { return nil }
        let parts = url.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 5, parts[0].isEmpty, GitHubSource.isValidOwner(parts[1]), GitHubSource.isValidRepo(parts[2]),
              parts[3] == "pull", parts[4] == String(number) else { return nil }
        return url
    }
}

nonisolated enum HTTPDateParser {
    static func date(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return formatter.date(from: text)
    }
}

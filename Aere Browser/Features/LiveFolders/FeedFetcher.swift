//
//  FeedFetcher.swift
//  Aere Browser
//
//  (M14 Live Folders) One feed fetch: a throwaway ephemeral session with no cookies, cache or credentials, http(s)
//  only, at most `LiveFeedLimits.maxBytes` (streamed and cut, never buffered first), a hard timeout, redirects
//  only to https (or loopback http when the first address was loopback: the tests' fixture server), conditional GET.
//  (Polish 2026-12-13) A feed larger than the cap is no longer refused: its first `maxBytes` are kept (the download
//  stops there, so memory stays bounded), cut back to the last whole item and parsed; the newest items of that part are
//  kept and the folder says part of the feed was left out. A token request (`fetchRaw` without `cutsAtCap`) is still
//  refused past the cap: a cut JSON answer can't be read.
//  The iPhone app uses this file too (docs/features/iphone-browser.md): nothing of the Mac app that isn't linked there too.
//

import Foundation

nonisolated enum FeedFetchResult: Sendable, Equatable {
    case updated(ParsedFeed, etag: String?, lastModified: String?)
    case notModified
    case failed(String)
}

nonisolated enum RawFetchResult: Sendable {
    case response(Data, HTTPURLResponse)
    case failed(String)
}

/// (Polish 2026-12-13) A large feed's first part, cut back to its last whole item.
nonisolated enum FeedCut {
    /// The closing tags an item can end with (RSS, Atom, RDF, and the usual prefixed forms). Only closing tags: an
    /// opening `<atom:entry>` must never count as an item's end.
    private static let endings = ["</item>", "</entry>", "</atom:entry>", "</rss:item>", "</rdf:item>"].map { Data($0.utf8) }

    /// `data` up to and including its last item's closing tag, or nil when no item ends in it. Only UTF-8 / ASCII
    /// compatible feeds can be cut (a UTF-16 feed has no such bytes and stays refused).
    static func toLastItem(_ data: Data) -> Data? {
        let ends = endings.compactMap { data.range(of: $0, options: .backwards)?.upperBound }
        guard let end = ends.max() else { return nil }
        return Data(data[..<end])
    }
}

nonisolated final class FeedFetcher: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let original: URL
    private let cap: Int
    private let lock = NSLock()
    private var received = Data()
    private var response: HTTPURLResponse?
    private var failure: String?
    private var redirects = 0
    private var continuation: CheckedContinuation<(Data, HTTPURLResponse)?, Never>?
    private var dataTask: URLSessionDataTask?
    private var cancelled = false
    fileprivate var sameHostOnly = false
    /// (Polish 2026-12-13) Keep the first `cap` bytes of a larger answer instead of failing (`wasCut` says so).
    fileprivate var cutsAtCap = false
    private var wasCut = false

    private init(url: URL, cap: Int) {
        original = url
        self.cap = cap
    }

    /// Fetches and parses `url`. `userAgent` is the browser's own; `etag` / `lastModified` make it conditional.
    static func fetch(_ url: URL, etag: String?, lastModified: String?, userAgent: String,
                      timeout: TimeInterval = LiveFeedLimits.defaultTimeout,
                      maxBytes: Int = LiveFeedLimits.maxBytes) async -> FeedFetchResult {
        var headers = ["User-Agent": userAgent,
                       "Accept": "application/rss+xml, application/atom+xml, application/xml;q=0.9, text/xml;q=0.8, */*;q=0.5"]
        if let etag { headers["If-None-Match"] = etag }
        if let lastModified { headers["If-Modified-Since"] = lastModified }
        let (raw, wasCut) = await perform(url, headers: headers, timeout: timeout, maxBytes: maxBytes,
                                          sameHostRedirectsOnly: false, cutsAtCap: true)
        switch raw {
        case .failed(let message): return .failed(message)
        case .response(var data, let http):
            switch http.statusCode {
            case 304: return .notModified
            case 200..<300: break
            default: return .failed("The server answered HTTP \(http.statusCode).")
            }
            if data.isEmpty { return .failed("The feed is empty.") }
            if wasCut {
                // Only whole items: the part after the last one is dropped before parsing.
                guard let whole = FeedCut.toLastItem(data) else { return .failed(tooLargeWithoutItems(maxBytes)) }
                data = whole
            }
            let bytes = data
            let parsed = await Task.detached(priority: .utility) {
                FeedParser.parse(bytes, base: http.url ?? url, truncated: wasCut)
            }.value
            switch parsed {
            case .success(let feed):
                if wasCut && feed.items.isEmpty { return .failed(tooLargeWithoutItems(maxBytes)) }
                return .updated(feed, etag: http.value(forHTTPHeaderField: "ETag"),
                                lastModified: http.value(forHTTPHeaderField: "Last-Modified"))
            case .failure(let error):
                return .failed(error.message)
            }
        }
    }

    /// One GET with every safety rule above and no interpretation of the status code: the caller decides what 304, 403,
    /// 404 mean. `sameHostRedirectsOnly` (a request carrying a token) refuses a redirect to another host, so a token
    /// can never follow a redirect away from its API (2026-12-10, GitHub folders).
    static func fetchRaw(_ url: URL, headers: [String: String], timeout: TimeInterval = LiveFeedLimits.defaultTimeout,
                         maxBytes: Int = LiveFeedLimits.maxBytes,
                         sameHostRedirectsOnly: Bool = false) async -> RawFetchResult {
        await perform(url, headers: headers, timeout: timeout, maxBytes: maxBytes,
                      sameHostRedirectsOnly: sameHostRedirectsOnly, cutsAtCap: false).0
    }

    /// The GET behind `fetch` and `fetchRaw`. `cutsAtCap`: past `maxBytes` the download stops and the first `maxBytes`
    /// are answered (second value true) instead of a failure.
    private static func perform(_ url: URL, headers: [String: String], timeout: TimeInterval, maxBytes: Int,
                                sameHostRedirectsOnly: Bool, cutsAtCap: Bool) async -> (RawFetchResult, Bool) {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host() != nil else {
            return (.failed("Only http and https feeds are supported."), false)
        }
        let configuration = URLSessionConfiguration.statelessEphemeral()
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        let fetcher = FeedFetcher(url: url, cap: maxBytes)
        fetcher.sameHostOnly = sameHostRedirectsOnly
        fetcher.cutsAtCap = cutsAtCap
        let session = URLSession(configuration: configuration, delegate: fetcher, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        // Cancelling the calling task (a deleted folder, shutdown) hangs up at once instead of waiting for the server.
        let outcome = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<(Data, HTTPURLResponse)?, Never>) in
                let task = session.dataTask(with: request)
                let stop = fetcher.lock.withLock { () -> Bool in
                    fetcher.continuation = continuation
                    fetcher.dataTask = task
                    return fetcher.cancelled
                }
                if stop { task.cancel() }
                task.resume()
            }
        } onCancel: {
            let task = fetcher.lock.withLock { () -> URLSessionDataTask? in
                fetcher.cancelled = true
                return fetcher.dataTask
            }
            task?.cancel()
        }
        let (failure, wasCut) = fetcher.lock.withLock { (fetcher.failure, fetcher.wasCut) }
        if let message = failure { return (.failed(message), false) }
        guard let (data, http) = outcome else { return (.failed("The feed couldn't be reached."), false) }
        return (.response(data, http), wasCut)
    }

    private static func tooLargeWithoutItems(_ cap: Int) -> String {
        "The feed is larger than \(max(1, cap / 1_048_576)) MB and no whole item fits in that, so it was not read."
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        // Server trust is the system's; nothing else (no password prompts, no client certificates).
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completionHandler(.performDefaultHandling, nil)
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse,
              let scheme = http.url?.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            lock.withLock { failure = "The server's answer wasn't a web response." }
            return completionHandler(.cancel)
        }
        if http.expectedContentLength > Int64(cap), !cutsAtCap {
            lock.withLock { failure = Self.tooLarge(cap) }
            return completionHandler(.cancel)
        }
        lock.withLock { self.response = http }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let over = lock.withLock { () -> Bool in
            guard !wasCut else { return true }
            if cutsAtCap, received.count + data.count > cap {
                // Keep exactly the first `cap` bytes and hang up: memory never holds more than the cap.
                received.append(data.prefix(cap - received.count))
                wasCut = true
                return true
            }
            received.append(data)
            if received.count > cap {
                failure = Self.tooLarge(cap)
                received = Data()
                return true
            }
            return false
        }
        if over { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        let allowed = lock.withLock { () -> Bool in
            redirects += 1
            guard redirects <= LiveFeedLimits.maxRedirects, let url = request.url else { return false }
            // (#1227) A request carrying a token never follows a redirect to another host.
            if sameHostOnly, url.host()?.lowercased() != original.host()?.lowercased() { return false }
            return ChromeWebStore.isAllowedRedirect(to: url, from: original)
        }
        guard allowed else {
            lock.withLock { failure = "The feed redirected somewhere insecure, so it was stopped." }
            task.cancel()
            return completionHandler(nil)
        }
        // (#1235) URLSession drops `Authorization` on a redirect; a token request that stays on its own host (a renamed
        // repository answers 301) must keep it, or a private repository would answer 404 after the move.
        var next = request
        if sameHostOnly, next.value(forHTTPHeaderField: "Authorization") == nil,
           let token = task.originalRequest?.value(forHTTPHeaderField: "Authorization") {
            next.setValue(token, forHTTPHeaderField: "Authorization")
        }
        completionHandler(next)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (continuation, outcome) = lock.withLock { () -> (CheckedContinuation<(Data, HTTPURLResponse)?, Never>?, (Data, HTTPURLResponse)?) in
            let pending = self.continuation
            self.continuation = nil
            // A cut answer ends with our own cancel: that is the answer, not an error.
            let error = wasCut ? nil : error
            if failure == nil, error != nil, let message = (error as? URLError).map(Self.message(for:)) {
                failure = message
            }
            guard failure == nil, error == nil, let response else { return (pending, nil) }
            return (pending, (received, response))
        }
        continuation?.resume(returning: outcome)
    }

    private static func tooLarge(_ cap: Int) -> String {
        "The feed is larger than \(max(1, cap / 1_048_576)) MB, so it was not read."
    }

    private static func message(for error: URLError) -> String {
        switch error.code {
        case .timedOut: "The feed took too long to answer."
        case .cancelled: "The feed fetch was cancelled."
        case .notConnectedToInternet, .networkConnectionLost: "There's no network connection."
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed: "The feed's server couldn't be reached."
        case .serverCertificateUntrusted, .secureConnectionFailed, .serverCertificateHasBadDate,
             .serverCertificateHasUnknownRoot: "The feed's secure connection failed."
        default: "The feed couldn't be loaded (\(error.localizedDescription))."
        }
    }
}

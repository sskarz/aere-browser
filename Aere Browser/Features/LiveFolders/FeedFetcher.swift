//
//  FeedFetcher.swift
//  Aere Browser
//
//  (M14 Live Folders) One feed fetch: a throwaway ephemeral session with no cookies, cache or credentials, http(s)
//  only, at most `LiveFeedLimits.maxBytes` (streamed and cut, never buffered first), a hard timeout, redirects
//  only to https (or loopback http when the first address was loopback: the tests' fixture server), conditional GET.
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
        switch await fetchRaw(url, headers: headers, timeout: timeout, maxBytes: maxBytes) {
        case .failed(let message): return .failed(message)
        case .response(let data, let http):
            switch http.statusCode {
            case 304: return .notModified
            case 200..<300: break
            default: return .failed("The server answered HTTP \(http.statusCode).")
            }
            if data.isEmpty { return .failed("The feed is empty.") }
            let parsed = await Task.detached(priority: .utility) { FeedParser.parse(data, base: http.url ?? url) }.value
            switch parsed {
            case .success(let feed):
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
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host() != nil else {
            return .failed("Only http and https feeds are supported.")
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        let fetcher = FeedFetcher(url: url, cap: maxBytes)
        fetcher.sameHostOnly = sameHostRedirectsOnly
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
        if let message = fetcher.lock.withLock({ fetcher.failure }) { return .failed(message) }
        guard let (data, http) = outcome else { return .failed("The feed couldn't be reached.") }
        return .response(data, http)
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
        if http.expectedContentLength > Int64(cap) {
            lock.withLock { failure = Self.tooLarge(cap) }
            return completionHandler(.cancel)
        }
        lock.withLock { self.response = http }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let over = lock.withLock { () -> Bool in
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

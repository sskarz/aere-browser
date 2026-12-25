//
//  LinkFetcher.swift
//  Aere Browser
//
//  (M16d) The one network request a link preview makes: a credential-less GET of the link target.
//    • a throwaway ephemeral session per fetch: no cookies sent or stored, no cache, no credentials, no HTTP auth
//      prompts, no referrer, no `Authorization`; the browser's own User-Agent;
//    • http / https only; the address is checked by `LinkSafety` first (no loopback, intranet, private ranges or
//      action-looking addresses), the host is RESOLVED and refused if any address is non-public, and every redirect
//      (at most 5) is checked the same way; the connection's remote address is checked at the end too, and the answer
//      is dropped if it was not public (a name that changed its mind between the lookup and the connection);
//    • at most `maxBytes` (2 MB) are read, streamed and cut (the rest is never downloaded); 5 s for the whole request;
//    • only text/html, application/xhtml+xml and text/plain answers; anything else is "no preview";
//    • (2026-12-25) a picture in an agent's answer comes the same way (`Want`, docs/features/chat-media.md);
//    • nothing is parsed here and no JavaScript ever runs; the caller parses the bytes off the main actor.
//

import Foundation

nonisolated enum LinkFetchResult: Sendable, Equatable {
    case page(Data, contentType: String?, finalURL: URL, truncated: Bool)
    case refused(LinkSafety.Refusal)
    /// Not HTML or text (an image, a PDF, a download).
    case unsupported
    case failed(String)
}

nonisolated final class LinkFetcher: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let maxBytes = 2 * 1024 * 1024
    static let timeout: TimeInterval = 5
    static let maxRedirects = 5

    /// What is fetched: the answers it takes (by their lowercased type, "" when none is said) and where it may be sent on to.
    struct Want: Sendable {
        var accept: String
        var takes: @Sendable (String) -> Bool
        /// An answer of this type is all there is to know: its bytes aren't asked for (`.page` with none, `truncated`).
        var endsAt: @Sendable (String) -> Bool = { _ in false }
        /// Whether a redirect to this address may be followed (it is checked by `LinkSafety` as well).
        var follows: @Sendable (URL) -> Bool = { _ in true }
        /// The person asked for it: addresses that carry a key or look like an action are fine (`LinkSafety.looksLikeAction`).
        var isAskedFor = false

        static let page = Want(accept: "text/html, application/xhtml+xml;q=0.9, text/plain;q=0.5") { type in
            type.isEmpty || type.hasPrefix("text/html") || type.hasPrefix("application/xhtml") || type.hasPrefix("text/plain")
        }

        fileprivate func refusal(for url: URL) -> LinkSafety.Refusal? {
            let refusal = LinkSafety.refusal(for: url)
            return refusal == .actionLike && isAskedFor ? nil : refusal
        }
    }

    private let cap: Int
    private let want: Want
    private let lock = NSLock()
    private var received = Data()
    private var response: HTTPURLResponse?
    private var failure: String?
    private var refusal: LinkSafety.Refusal?
    private var unsupported = false
    private var truncated = false
    private var redirects = 0
    private var remoteAddressRefused = false
    private var continuation: CheckedContinuation<Bool, Never>?
    private var dataTask: URLSessionDataTask?
    private var cancelled = false

    private init(cap: Int, want: Want) { (self.cap, self.want) = (cap, want) }

    /// Fetches `url` for a preview. `userAgent` is the browser's own.
    static func fetch(_ url: URL, userAgent: String, timeout: TimeInterval = LinkFetcher.timeout,
                      maxBytes: Int = LinkFetcher.maxBytes, want: Want = .page) async -> LinkFetchResult {
        if let refusal = want.refusal(for: url) { return .refused(refusal) }
        // The name must resolve to public addresses only (a lookup that can block: off the caller's actor).
        let host = url.host(percentEncoded: false) ?? ""
        let publicHost = await Task.detached(priority: .utility) { LinkSafety.resolvesToPublicAddresses(host) }.value
        guard publicHost else { return .refused(.privateAddress) }
        if Task.isCancelled { return .failed("cancelled") }

        let configuration = URLSessionConfiguration.statelessEphemeral()
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.waitsForConnectivity = false
        configuration.httpAdditionalHeaders = [:]
        let fetcher = LinkFetcher(cap: maxBytes, want: want)
        let session = URLSession(configuration: configuration, delegate: fetcher, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.timeoutInterval = timeout
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(want.accept, forHTTPHeaderField: "Accept")
        request.setValue("1", forHTTPHeaderField: "DNT")
        // Cancelling the calling task (the pointer left the link) hangs up at once instead of waiting for the server.
        let finished = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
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
        _ = finished
        return fetcher.lock.withLock { () -> LinkFetchResult in
            if let refusal = fetcher.refusal { return .refused(refusal) }
            if fetcher.remoteAddressRefused { return .refused(.privateAddress) }
            if let failure = fetcher.failure { return .failed(failure) }
            if fetcher.unsupported { return .unsupported }
            guard let http = fetcher.response else { return .failed("noResponse") }
            guard (200..<300).contains(http.statusCode) else { return .failed("http\(http.statusCode)") }
            return .page(fetcher.received, contentType: http.value(forHTTPHeaderField: "Content-Type"),
                         finalURL: http.url ?? url, truncated: fetcher.truncated)
        }
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        // Server trust is the system's; no passwords, no client certificates.
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completionHandler(.performDefaultHandling, nil)
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, let scheme = http.url?.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            lock.withLock { failure = "notWeb" }
            return completionHandler(.cancel)
        }
        let type = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if (200..<300).contains(http.statusCode), !want.takes(type) {
            lock.withLock { unsupported = true }
            return completionHandler(.cancel)
        }
        let ends = (200..<300).contains(http.statusCode) && want.endsAt(type)
        lock.withLock {
            self.response = http
            if ends { truncated = true }
        }
        completionHandler(ends ? .cancel : .allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let stop = lock.withLock { () -> Bool in
            let room = cap - received.count
            if data.count >= room {
                received.append(data.prefix(max(0, room)))
                truncated = true
                return true
            }
            received.append(data)
            return false
        }
        if stop { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        let verdict = lock.withLock { () -> LinkSafety.Refusal? in
            redirects += 1
            if redirects > Self.maxRedirects { return .tooManyRedirects }
            guard let url = request.url else { return .notWeb }
            return want.follows(url) ? want.refusal(for: url) : .notWeb
        }
        // The redirect's host must resolve to public addresses too (this delegate runs off the main actor).
        var refused = verdict
        if refused == nil, let host = request.url?.host(percentEncoded: false), !LinkSafety.resolvesToPublicAddresses(host) {
            refused = .privateAddress
        }
        if let refused {
            lock.withLock { refusal = refused }
            task.cancel()
            return completionHandler(nil)
        }
        var next = request
        next.httpShouldHandleCookies = false
        next.setValue(nil, forHTTPHeaderField: "Cookie")
        next.setValue(nil, forHTTPHeaderField: "Referer")
        completionHandler(next)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        // The address the last connection really went to must be public as well.
        for transaction in metrics.transactionMetrics {
            guard let address = transaction.remoteAddress, let parsed = LinkSafety.parseAddress(address.lowercased()) else { continue }
            if case .refused = LinkSafety.classify(parsed) { lock.withLock { remoteAddressRefused = true } }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let pending = lock.withLock { () -> CheckedContinuation<Bool, Never>? in
            let pending = continuation
            continuation = nil
            if failure == nil, refusal == nil, !unsupported, !truncated, let error {
                failure = (error as? URLError).map(Self.code(for:)) ?? "error"
            }
            return pending
        }
        pending?.resume(returning: true)
    }

    private static func code(for error: URLError) -> String {
        switch error.code {
        case .timedOut: "timedOut"
        case .cancelled: "cancelled"
        case .notConnectedToInternet, .networkConnectionLost: "offline"
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed: "unreachable"
        case .serverCertificateUntrusted, .secureConnectionFailed, .serverCertificateHasBadDate,
             .serverCertificateHasUnknownRoot: "tls"
        default: "network"
        }
    }
}

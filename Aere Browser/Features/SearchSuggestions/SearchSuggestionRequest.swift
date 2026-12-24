//
//  SearchSuggestionRequest.swift
//  Aere Browser
//
//  The one request for search suggestions (`SearchSuggestions.swift` says what the rules are for).
//  The iPhone app uses this file too (docs/features/iphone-browser.md): only Foundation in here.
//

import Foundation

nonisolated extension SearchSuggestionFetcher {
    /// One session for every window: ephemeral, nothing stored, nothing sent but the request itself.
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.statelessEphemeral()
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.httpMaximumConnectionsPerHost = 1
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration, delegate: SearchSuggestionSessionDelegate(), delegateQueue: nil)
    }()

    /// GETs `url` and parses the answer. Runs on whatever executor calls it (the controller calls it detached).
    static func fetch(_ url: URL, for query: String, userAgent: String? = nil) async -> Outcome {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("application/x-suggestions+json, application/json;q=0.9, */*;q=0.1", forHTTPHeaderField: "Accept")
        // The browser's own User-Agent (as its pages send): some engines refuse the bare CFNetwork one (Ecosia: 503).
        if let userAgent { request.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { return .failed("not http") }
            if http.statusCode == 204 { return .suggestions([]) }
            guard http.statusCode == 200 else { return .failed("status \(http.statusCode)") }
            if http.expectedContentLength > Int64(maxBytes) { return .failed("too large") }
            var data = Data()
            data.reserveCapacity(4096)
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxBytes { return .failed("too large") }
            }
            return .suggestions(parse(data, query: query))
        } catch {
            return .failed((error as? URLError)?.code == .timedOut ? "timed out" : "failed")
        }
    }
}

/// Redirects only to https (or loopback to loopback, for fixtures); every authentication challenge but the server's
/// certificate check is refused (no prompt, no stored credential).
nonisolated final class SearchSuggestionSessionDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    // Completion-handler forms: the async forms crash the compiler's Objective-C thunk (#1325).
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(Self.allowsRedirect(from: task.originalRequest?.url, to: request.url) ? request : nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completionHandler(.performDefaultHandling, nil)
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    static func allowsRedirect(from original: URL?, to target: URL?) -> Bool {
        guard let target, let scheme = target.scheme?.lowercased() else { return false }
        if scheme == "https" { return true }
        func isLoopback(_ url: URL?) -> Bool {
            let host = url?.host(percentEncoded: false)?.lowercased() ?? ""
            return host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]"
        }
        return scheme == "http" && isLoopback(original) && isLoopback(target)
    }
}

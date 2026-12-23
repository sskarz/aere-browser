//
//  SearchSuggestionSource.swift
//  Aere Browser
//
//  Where search suggestions come from, what may be sent for them, and how an answer is read (`SearchSuggestions.swift` says
//  what the rules are for).
//  The iPhone app uses this file too (docs/features/iphone-browser.md): only Foundation in here.
//

import Foundation

// MARK: - Endpoints

nonisolated extension SearchEngine {
    /// The engine's documented OpenSearch suggestion address (`application/x-suggestions+json`, an array
    /// `["query", ["suggestion", …]]`), `%s` where the encoded text goes; nil when it has none.
    var suggestionTemplate: String? {
        switch self {
        case .google: "https://suggestqueries.google.com/complete/search?client=firefox&ie=utf-8&oe=utf-8&q=%s"
        case .duckDuckGo: "https://duckduckgo.com/ac/?q=%s&type=list"
        case .bing: "https://api.bing.com/osjson.aspx?query=%s"
        case .kagi: "https://kagisuggest.com/api/autosuggest?q=%s"
        case .ecosia: "https://ac.ecosia.org/autocomplete?q=%s&type=list"
        case .brave: "https://search.brave.com/api/suggest?q=%s"
        }
    }
}

// MARK: - Policy

/// What may leave this Mac as a suggestion request. Pure; the table is in docs/features/apps-2026-12-10.md.
nonisolated enum SearchSuggestionPolicy {
    enum Verdict: String, Sendable, Equatable {
        case send
        /// Fewer than 2 characters (after trimming).
        case tooShort
        /// More than 200 characters: a pasted paragraph, not a search being typed.
        case tooLong
        /// An address, host, IP, localhost / `.local` name, `host:port`, a path or anything with a scheme.
        case address
        /// Contains an email address.
        case email
        /// Contains 6+ digits in a row (spaces, dashes, dots and slashes between digits count as part of the run):
        /// card numbers, phone numbers, one-time codes, account numbers.
        case number
        /// One word that looks like a password, token or key: 8+ characters mixing letters, digits and symbols other
        /// than word punctuation (`- . ' & + _`), or 16+ characters mixing letters and digits.
        case secretLike
        /// (Bundle fixes 2026-12-13) Starts with "@": a task for an agent ("@claude fix the auth bug"), never a search,
        /// whether or not agents are switched on (an "@" text that names no agent isn't sent either).
        case agentTask
    }

    static let minimumLength = 2
    static let maximumLength = 200
    static let digitRunLimit = 6

    static func verdict(for text: String) -> Verdict {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.count < minimumLength { return .tooShort }
        if query.count > maximumLength { return .tooLong }
        if query.hasPrefix("@") { return .agentTask }
        if looksLikeAddress(query) { return .address }
        if containsEmail(query) { return .email }
        if longestDigitRun(query) >= digitRunLimit { return .number }
        if looksLikeSecret(query) { return .secretLike }
        return .send
    }

    private static func looksLikeAddress(_ query: String) -> Bool {
        let lowered = query.lowercased()
        if lowered.contains("://") || lowered.hasPrefix("/") || lowered.hasPrefix("~/") || lowered.hasPrefix("file:")
            || lowered.hasPrefix("about:") || lowered.hasPrefix("data:") || lowered.hasPrefix("javascript:") { return true }
        // A single word only from here on: a phrase with spaces is a search.
        guard !query.contains(where: \.isWhitespace) else { return false }
        if AddressResolver.url(from: query) != nil { return true }
        // (2026-12-13) A bare `name.word` searched first (`readme.md`, `wiki.myteam`) may still be a private host: it is
        // never sent while typing, as before the public-suffix rule made it a search.
        if AddressResolver.searchFirstAddress(from: query, remember: false) != nil { return true }
        // `name:port`, `name:port/path`, `[v6]`, a dotted run of digits (`10.0.0`, a partial IP).
        if lowered.hasPrefix("[") { return true }
        if let colon = lowered.firstIndex(of: ":") {
            let after = lowered[lowered.index(after: colon)...].prefix { $0 != "/" }
            if !after.isEmpty, after.allSatisfy(\.isNumber) { return true }
        }
        let dots = lowered.filter { $0 == "." }.count
        if dots >= 2, lowered.allSatisfy({ $0.isNumber || $0 == "." }) { return true }
        // Names that only mean something on this network, even without a recognised top-level domain.
        let host = lowered.split(separator: "/", maxSplits: 1).first.map(String.init) ?? lowered
        for suffix in [".local", ".lan", ".internal", ".intranet", ".home.arpa", ".localhost", ".test", ".corp"]
        where host.hasSuffix(suffix) && host.count > suffix.count { return true }
        // `host.tld/path` with a word before the slash and a dot in the host.
        if lowered.contains("/"), host.contains("."), !host.hasPrefix("."), !host.hasSuffix(".") { return true }
        return false
    }

    private static func containsEmail(_ query: String) -> Bool {
        for word in query.split(whereSeparator: \.isWhitespace) {
            guard let at = word.firstIndex(of: "@") else { continue }
            let local = word[..<at]
            let domain = word[word.index(after: at)...]
            if !local.isEmpty, !domain.isEmpty { return true }
        }
        return false
    }

    /// The most digits in one run, where single separators (space, dash, dot, slash) between digits keep the run going.
    static func longestDigitRun(_ query: String) -> Int {
        var best = 0
        var current = 0
        var pendingSeparator = false
        for character in query {
            // Any script's decimal digits count (Arabic-Indic, full-width): a phone number typed with them is one too.
            if character.unicodeScalars.count == 1, character.unicodeScalars.first?.properties.generalCategory == .decimalNumber {
                current += 1
                pendingSeparator = false
                best = max(best, current)
            } else if current > 0, !pendingSeparator, [" ", "-", ".", "/", ",", "_", "(", ")", "·", "\u{00A0}"].contains(character) {
                pendingSeparator = true
            } else {
                current = 0
                pendingSeparator = false
            }
        }
        return best
    }

    private static func looksLikeSecret(_ query: String) -> Bool {
        guard !query.contains(where: \.isWhitespace) else { return false }
        let letters = query.contains(where: \.isLetter)
        let digits = query.contains(where: \.isNumber)
        // Word punctuation ("covid-19", "c++", "o'brien", "node.js") is not a password symbol.
        let symbols = query.contains { !$0.isLetter && !$0.isNumber && !"-.'’&+_".contains($0) }
        if query.count >= 8, letters, digits, symbols { return true }
        if query.count >= 16, letters, digits { return true }
        return false
    }
}

// MARK: - Fetching and parsing

nonisolated enum SearchSuggestionFetcher {
    static let timeout: TimeInterval = 1.5
    static let maxBytes = 64 * 1024
    static let maxResults = 8
    static let maxLength = 120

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

    enum Outcome: Sendable, Equatable {
        case suggestions([String])
        case failed(String)
    }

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

    /// Suggestions from an answer: the OpenSearch array (`["q", ["a", "b"], …]`), DuckDuckGo's
    /// `[{"phrase": "a"}, …]`, or `{"suggestions": ["a", …]}`. Anything else is no suggestions.
    static func parse(_ data: Data, query: String) -> [String] {
        guard !data.isEmpty, data.count <= maxBytes,
              let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return [] }
        var raw: [Any] = []
        if let array = json as? [Any] {
            if array.count >= 2, array[0] is String, let list = array[1] as? [Any] {
                raw = list
            } else {
                raw = array.compactMap { ($0 as? [String: Any])?["phrase"] }
            }
        } else if let object = json as? [String: Any], let list = object["suggestions"] as? [Any] {
            raw = list
        }
        let typed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var seen: Set<String> = [typed]
        var results: [String] = []
        for item in raw.prefix(64) {
            guard let string = item as? String, let cleaned = clean(string) else { continue }
            let key = cleaned.lowercased()
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            results.append(cleaned)
            if results.count == maxResults { break }
        }
        return results
    }

    /// One line, no control / bidi / zero-width characters, whitespace collapsed, ≤ `maxLength` (longer is dropped,
    /// not cut: a cut suggestion would search for something nobody suggested).
    static func clean(_ string: String) -> String? {
        let dropped = string.unicodeScalars.filter { scalar in
            if scalar.properties.generalCategory == .control { return scalar == "\n" || scalar == "\t" || scalar == "\r" }
            if (0x200B...0x200F).contains(scalar.value) || (0x202A...0x202E).contains(scalar.value)
                || (0x2066...0x2069).contains(scalar.value) || scalar.value == 0xFEFF || scalar.value == 0x061C
                || scalar.value == 0x2028 || scalar.value == 0x2029 { return false }
            if scalar.properties.generalCategory == .format { return false }
            return true
        }
        let joined = String(String.UnicodeScalarView(dropped))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !joined.isEmpty, joined.count <= maxLength else { return nil }
        return joined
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

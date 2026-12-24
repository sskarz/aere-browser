//
//  BugReportSender.swift
//  Aere Browser
//
//  (Report Bug) Sends a report to the bug relay (tools/bug-relay), which files it as a GitHub issue for the person, so no
//  GitHub account is needed. The request carries nothing but the report: an ephemeral session (no cookies, no cache), no
//  id of the Mac or the person, and the relay itself stores nothing.
//
//  Without a relay (Dev builds, which send only with `--bug-relay-url=`; see `BugReportCenter.relayURL`) the card offers
//  "Open on GitHub" instead: GitHub's new-issue page with the title and text filled in, for people who have an account.
//

import Foundation

nonisolated enum BugReportSender {
    /// The live relay's report address (deployed 2026-12-19 with tools/bug-relay/setup.mjs). Beta and release builds send
    /// here; Dev builds and tests never do.
    static let relayURL: URL? = URL(string: "https://aere-bug-relay.aere-bug-relay.workers.dev/v1/report")

    /// Where "Open on GitHub" files an issue by hand.
    static let repository = "sskarz/aere-browser"

    struct Filed: Equatable, Sendable {
        var number: Int
        var url: URL
        /// The same problem was already reported: the report became a comment on that issue.
        var `repeat`: Bool
        /// False when the report was only counted, not added to that issue (it had many reports today). A relay that
        /// doesn't say counts as added.
        var added: Bool = true
    }

    enum Failure: Error, Equatable, Sendable {
        /// No connection, or the relay didn't answer in time.
        case offline
        /// The relay is busy (too many reports in the last minute): try again in a minute.
        case busy
        /// The relay has taken all the reports it can for longer than a minute (its hour or day cap, or this connection's
        /// day share): try again later.
        case busyForLonger
        /// The relay refused the report; its reason.
        case refused(String)

        var message: String {
            switch self {
            case .offline: "Aere couldn't reach the bug reporter. Check the connection and try again."
            case .busy: "The bug reporter is busy. Try again in a minute."
            case .busyForLonger: "Too many reports were sent today. Please try again later."
            case .refused(let reason): "The bug reporter didn't take this report (\(reason))."
            }
        }
    }

    private struct Answer: Decodable {
        var ok: Bool
        var number: Int?
        var url: String?
        var `repeat`: Bool?
        var added: Bool?
        var error: String?
    }

    /// Posts the report; the filed issue, or why not.
    static func send(_ body: Data, to relay: URL, session: URLSession = ephemeralSession) async -> Result<Filed, Failure> {
        var request = URLRequest(url: relay, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "X-Aere-Report")
        request.httpShouldHandleCookies = false
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            return .failure(.offline)
        }
        let http = response as? HTTPURLResponse
        let retryAfter = http?.value(forHTTPHeaderField: "Retry-After")
            .flatMap { TimeInterval($0.trimmingCharacters(in: .whitespaces)) }
        return result(of: data, status: http?.statusCode ?? 0, retryAfter: retryAfter)
    }

    /// A 429 whose Retry-After is longer than this is a cap that lasts past the minute ("try again later").
    static let longestMinuteWait: TimeInterval = 120

    /// What the relay's answer means: the filed issue, or why not. `retryAfter`: the answer's Retry-After, in seconds.
    static func result(of data: Data, status: Int, retryAfter: TimeInterval? = nil) -> Result<Filed, Failure> {
        let answer = try? JSONDecoder().decode(Answer.self, from: data)
        if status == 429 {
            if let retryAfter, retryAfter > longestMinuteWait { return .failure(.busyForLonger) }
            return .failure(.busy)
        }
        guard (200..<300).contains(status), let answer, answer.ok, let number = answer.number,
              let url = answer.url.flatMap(URL.init(string:)), url.scheme == "https" else {
            return .failure(.refused(answer?.error.map { String($0.prefix(120)) } ?? "status \(status)"))
        }
        return .success(Filed(number: number, url: url, repeat: answer.`repeat` ?? false, added: answer.added ?? true))
    }

    static var ephemeralSession: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        return URLSession(configuration: configuration)
    }

    /// GitHub's new-issue page with the report filled in (the text is cut to keep the address under GitHub's limit).
    static func newIssueURL(title: String, body: String) -> URL? {
        var components = URLComponents(string: "https://github.com/\(repository)/issues/new")
        // GitHub refuses addresses much past 8,000 characters, and percent-encoding can triple the text: cut the body until
        // the whole address fits.
        var limit = 6000
        while true {
            let text = body.count > limit ? String(body.prefix(limit)) + "\n~~~~\n\n_(cut to fit)_" : body
            components?.queryItems = [URLQueryItem(name: "title", value: title), URLQueryItem(name: "body", value: text),
                                      URLQueryItem(name: "labels", value: "bug-report")]
            // URLComponents leaves "+" alone, and GitHub would read it as a space.
            let query = components?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            components?.percentEncodedQuery = query
            guard let url = components?.url else { return nil }
            if url.absoluteString.count <= 7500 || limit <= 500 { return url }
            limit = limit * 2 / 3
        }
    }
}

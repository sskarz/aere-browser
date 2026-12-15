//
//  AppSignInRequest.swift
//  Aere Browser
//
//  Sign-in Slip (2026-12-14): the request side. When Aere is the default browser, macOS hands it the "Sign in with…"
//  flows other apps start with `ASWebAuthenticationSession` (AuthenticationServices, "Supporting Single Sign-On in a
//  Web Browser App"). Each arrives as an `ASWebAuthenticationSessionRequest`; this file puts it behind a small protocol
//  (`AppSignInRequesting`) so tests can drive the whole flow with a fake, and holds the two pure rules:
//
//    • `AppSignInCallback`: which address ends the sign-in. macOS 14.4+ requests carry a `Callback` (a custom scheme,
//      or an https host + path) that answers `matchesURL` itself (measured 2026-12-14: scheme without case; host and
//      path without case, any port, query, fragment or trailing slash, and http too); older ones only a scheme
//      (`callbackURLScheme`, compared without case, as URL schemes are).
//    • `AppSignInFinish`: a request is answered exactly once (completed with the callback address, or cancelled), no
//      matter how many of the window's ways out fire (callback, Cancel, the window closing, the app cancelling).
//

import AuthenticationServices
import Foundation

/// One app's sign-in, as the slip needs it. `ASWebAuthenticationSessionRequest` in the app; a fake under tests.
@MainActor
protocol AppSignInRequesting: AnyObject {
    var requestID: UUID { get }
    /// The sign-in page to open.
    var url: URL { get }
    /// The address that ends the sign-in.
    var callback: AppSignInCallback { get }
    /// The app asked for a private sign-in: no existing cookies, nothing kept afterwards.
    var shouldUseEphemeralSession: Bool { get }
    /// Headers the app asked for on the first request only.
    var additionalHeaderFields: [String: String] { get }
    func complete(withCallbackURL url: URL)
    func cancel(withError error: Error)
}

/// Which address ends a sign-in.
nonisolated enum AppSignInCallback: Sendable {
    /// What a macOS 14.4+ request carries (custom scheme or https host + path); it decides by itself.
    case system(ASWebAuthenticationSession.Callback)
    /// An older request's scheme (`callbackURLScheme`).
    case scheme(String)
    /// The request said nothing usable: no address ends it (only Cancel or the app can).
    case none

    func matches(_ url: URL) -> Bool {
        switch self {
        case .system(let callback):
            return callback.matchesURL(url)
        case .scheme(let scheme):
            let wanted = scheme.trimmingCharacters(in: .whitespaces).lowercased()
            // A scheme of a web page is never a callback by scheme alone: that would end the sign-in on its first page.
            guard !wanted.isEmpty, !["http", "https", "about", "blob", "data", "file", "javascript"].contains(wanted)
            else { return false }
            return url.scheme?.lowercased() == wanted
        case .none:
            return false
        }
    }

    /// The callback a system request carries: the 14.4+ `callback` when there is one, else the old scheme.
    static func of(_ request: ASWebAuthenticationSessionRequest) -> AppSignInCallback {
        if let callback = request.callback { return .system(callback) }
        // (Deprecated since 14.4, read without the warning: only a request without `callback` has nothing else.)
        if let scheme = request.value(forKey: "callbackURLScheme") as? String, !scheme.isEmpty { return .scheme(scheme) }
        return .none
    }
}

/// Answers a request exactly once. Every way out of a sign-in goes through `finish`; the second and later calls do
/// nothing and return false.
@MainActor
final class AppSignInFinish {
    enum Outcome: Equatable {
        case completed(URL)
        case cancelled(ASWebAuthenticationSessionError.Code)
    }

    private let request: AppSignInRequesting
    private(set) var outcome: Outcome?

    init(_ request: AppSignInRequesting) { self.request = request }

    var isFinished: Bool { outcome != nil }

    @discardableResult
    func complete(with url: URL) -> Bool {
        guard outcome == nil else { return false }
        outcome = .completed(url)
        request.complete(withCallbackURL: url)
        return true
    }

    /// `.canceledLogin`: the person cancelled (Cancel, closing the window). The app's own cancel answers the same way;
    /// the system ignores an answer to a request it already cancelled.
    @discardableResult
    func cancel(_ code: ASWebAuthenticationSessionError.Code = .canceledLogin) -> Bool {
        guard outcome == nil else { return false }
        outcome = .cancelled(code)
        request.cancel(withError: ASWebAuthenticationSessionError(code))
        return true
    }
}

/// The app's request, as macOS delivers it.
@MainActor
final class SystemAppSignInRequest: AppSignInRequesting {
    let request: ASWebAuthenticationSessionRequest

    init(_ request: ASWebAuthenticationSessionRequest) { self.request = request }

    var requestID: UUID { request.uuid }
    var url: URL { request.url }
    var callback: AppSignInCallback { AppSignInCallback.of(request) }
    var shouldUseEphemeralSession: Bool { request.shouldUseEphemeralSession }
    var additionalHeaderFields: [String: String] { request.additionalHeaderFields ?? [:] }
    func complete(withCallbackURL url: URL) { request.complete(withCallbackURL: url) }
    func cancel(withError error: Error) { request.cancelWithError(error) }
}

/// Which of an app's extra headers the first request may carry. The documentation says they must never overwrite what
/// the browser sends itself, so the headers WebKit (or the network) sets or that steer its cache are left out (the
/// list below, `Sec-*`, `Proxy-*`, `If-*`), as is anything not a plain token name or holding a control character.
nonisolated enum AppSignInHeaders {
    static let browserOwned: Set<String> = [
        "accept", "accept-charset", "accept-encoding", "accept-language", "cache-control", "connection", "content-length", "cookie",
        "host", "origin", "pragma", "priority", "proxy-authorization", "referer", "sec-fetch-dest", "sec-fetch-mode", "sec-fetch-site",
        "sec-fetch-user", "te", "transfer-encoding", "upgrade", "upgrade-insecure-requests", "user-agent",
    ]

    static func allowed(_ headers: [String: String]) -> [String: String] {
        let token = CharacterSet(charactersIn: "!#$%&'*+-.^_`|~0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
        var out: [String: String] = [:]
        for (name, value) in headers {
            let lower = name.lowercased()
            guard !name.isEmpty, name.unicodeScalars.allSatisfy(token.contains), !browserOwned.contains(lower),
                  !lower.hasPrefix("sec-"), !lower.hasPrefix("proxy-"), !lower.hasPrefix("if-"),
                  // Scalars, not Characters: "\r\n" is one Character, so `contains("\r")` misses it.
                  !value.unicodeScalars.contains(where: { $0.properties.generalCategory == .control && $0 != "\t" })
            else { continue }
            out[name] = value
        }
        return out
    }
}

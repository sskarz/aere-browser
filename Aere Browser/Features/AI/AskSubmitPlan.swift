//
//  AskSubmitPlan.swift
//  Aere Browser
//
//  Where and how a provider's page takes a question (`AskAutoSubmitter`). Aere Browser for iPhone reads it too.
//

import Foundation

/// How a provider's page takes the question; part of `AskAIDestination`.
nonisolated struct AskSubmitPlan: Equatable, Sendable {
    enum Mode: String, Sendable {
        /// The address both fills the box and sends: Aere only presses send if the question is still sitting in the box.
        case watch
        /// The address fills the box; Aere presses send (and fills the box itself if it stays empty).
        case prefill
        /// The address has no question; Aere fills the box and sends.
        case fill
    }

    var mode: Mode
    /// The page must be on one of these hosts (or a subdomain) for Aere to touch it.
    var hosts: [String]
    /// The provider's own message box selectors, tried first (a generic search follows).
    var composerSelectors: [String] = []
    /// The provider's own send button selectors, tried first (a generic search follows).
    var sendSelectors: [String] = []
    /// Aere may type the question itself (after a sign-in, or when the box stays empty). False for a custom address:
    /// Aere never types into an arbitrary site.
    var mayType = true

    func allows(host: String?) -> Bool {
        guard let host = host?.lowercased(), !host.isEmpty else { return false }
        return hosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// Shared sign-in hosts the built-in providers use (Google, Microsoft, Apple, OpenAI, Mistral…).
    static let commonSignInHosts = ["accounts.google.com", "login.live.com", "login.microsoftonline.com", "login.microsoft.com",
                                    "account.microsoft.com", "appleid.apple.com", "auth.openai.com", "auth0.openai.com",
                                    "auth.mistral.ai", "github.com"]

    /// A page off the provider's hosts that is a sign-in step (Aere waits there), not the user going elsewhere.
    func isSignInPage(_ url: URL?) -> Bool {
        guard let url, let host = url.host(percentEncoded: false)?.lowercased() else { return false }
        if allows(host: host) { return false }
        let known = Self.commonSignInHosts
        if host == "github.com" { return url.path.hasPrefix("/login") || url.path.hasPrefix("/session") }
        if known.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return true }
        if let first = host.split(separator: ".").first,
           ["auth", "login", "accounts", "account", "signin", "sso", "id", "identity"].contains(String(first)) { return true }
        return url.path.range(of: #"(^|/)(login|log-in|signin|sign-in|oauth2?|sso|authorize)(/|$)"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

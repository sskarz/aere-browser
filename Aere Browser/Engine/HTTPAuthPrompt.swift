//
//  HTTPAuthPrompt.swift
//  Aere Browser
//
//  (Pages 2026-12-13) A site asks for a user name and password the old way (HTTP Basic, Digest or NTLM, a 401 with
//  `WWW-Authenticate`). WebKit hands the challenge to `WebKitTab`'s navigation delegate; the tab shows one sheet
//  (`TabWebState.httpAuthPrompt`, drawn by `WebViewHostContainerView`) and answers the challenge with what was typed.
//  • The sheet names the site's host (and port), never the server's "realm" text (a server could word it to look like
//    another site). Plain http adds a warning line: the password goes over the network unencrypted.
//  • A saved login for the exact origin (Passwords) is typed in already; the person still presses Log In.
//    "Remember in Passwords" saves into the same store, once the site accepted the login (a wrong password is never
//    saved). Not offered in private windows, on plain http other than this Mac, or for a "never save" site.
//  • Cancel continues without a login: the page shows the server's own 401 page. A wrong password asks again with
//    "That didn't work"; after `maxAttempts` failures the page gets the 401 instead. Closing the tab or loading another
//    address cancels the challenge.
//  • An agent-controlled tab never shows it: the challenge is answered like Cancel, so the agent sees the 401 page,
//    exactly as before this sheet existed.
//

import Foundation

@MainActor
final class HTTPAuthPrompt: Identifiable {
    /// After this many failed logins for one challenge the sheet stops asking (the page gets the 401).
    static let maxAttempts = 3

    enum Answer {
        case logIn(username: String, password: String, remember: Bool)
        case cancel
        /// The tab closed or moved on: the load is cancelled outright.
        case abandon
    }

    let id = UUID()
    /// `scheme://host[:port]` of the protection space (Passwords' origin format).
    let origin: String
    /// What the sheet calls the site: its host, with the port when it isn't the default.
    let displayHost: String
    let isSecure: Bool
    /// Earlier tries of this challenge failed (the sheet says "That didn't work").
    let failedBefore: Bool
    let username: String
    let password: String
    /// "Remember in Passwords" is offered (and starts ticked when the login came from Passwords).
    let canRemember: Bool
    let rememberByDefault: Bool
    /// The protection space (host, port, realm, method): another challenge for the same space joins this sheet.
    let spaceKey: String
    private var completions: [(Answer) -> Void]

    init(origin: String, displayHost: String, isSecure: Bool, failedBefore: Bool, username: String, password: String,
         canRemember: Bool, rememberByDefault: Bool, spaceKey: String, completion: @escaping (Answer) -> Void) {
        self.origin = origin
        self.displayHost = displayHost
        self.isSecure = isSecure
        self.failedBefore = failedBefore
        self.username = username
        self.password = password
        self.canRemember = canRemember
        self.rememberByDefault = rememberByDefault
        self.spaceKey = spaceKey
        completions = [completion]
    }

    var title: String { "Log in to \(displayHost)" }
    var message: String { "\(displayHost) asks for a user name and password." }
    var warning: String? {
        isSecure ? nil : "This connection isn't secure: your password will be sent without encryption."
    }
    var note: String? { failedBefore ? "That didn't work. Check your user name and password and try again." : nil }

    /// Another challenge for the same protection space waits for this same answer.
    func join(_ completion: @escaping (Answer) -> Void) {
        completions.append(completion)
    }

    var isAnswered: Bool { completions.isEmpty }

    func resolve(_ answer: Answer) {
        let pending = completions
        completions.removeAll()
        for completion in pending { completion(answer) }
    }

    /// The protection space's key: method, host, port, realm (realm only groups, it is never shown).
    static func spaceKey(_ space: URLProtectionSpace) -> String {
        [space.authenticationMethod, space.protocol ?? "", space.host.lowercased(), String(space.port), space.realm ?? ""]
            .joined(separator: "\u{1}")
    }

    /// `scheme://host[:port]` for a protection space (nil for anything but http(s)).
    static func origin(of space: URLProtectionSpace) -> String? {
        PasswordPolicy.origin(scheme: space.protocol ?? "", host: space.host, port: space.port)
    }

    static let handledMethods: Set<String> = [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest,
                                              NSURLAuthenticationMethodNTLM, NSURLAuthenticationMethodDefault]
}

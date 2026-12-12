//
//  LinkSafety.swift
//  Aere Browser
//
//  (M16d) Which addresses a link preview may fetch. A preview is a GET the browser makes on its own, so it must never
//  reach the user's own network or do anything a click on the link would do on purpose:
//    • http / https with a host only, no user name or password in the address;
//    • never loopback, `localhost`, `*.local` and other intranet names, single-label names, or private / link-local /
//      CGNAT / unique-local / multicast / reserved IP addresses (IPv4 in every spelling `inet_aton` accepts, IPv6 incl.
//      IPv4-mapped, 6to4 and NAT64 forms), and never a name that RESOLVES to one (checked before the request and at
//      every redirect);
//    • never an address that looks like an action (`logout`, `unsubscribe`, `delete`, `confirm`, `token=`, `sig=`, …).
//  Everything here is `nonisolated` and pure except `resolvesToPublicAddresses` (a blocking `getaddrinfo`, called off
//  the main actor).
//  Tests only: `allowLoopbackForTests` lets 127.0.0.0/8, ::1 and `localhost` through so the fixture server can be a
//  link target. It can only be switched on inside the XCTest host, and it never lets any other private range through.
//

import Darwin
import Foundation
import os

nonisolated enum LinkSafety {
    /// Why an address isn't fetched.
    enum Refusal: String, Sendable, Equatable {
        case notWeb, credentials, localHost, privateAddress, actionLike, unresolvable, tooManyRedirects
    }

    // MARK: Test allowance

    private static let loopbackAllowed = OSAllocatedUnfairLock(initialState: false)

    /// True inside the XCTest host (the only place the allowance can be switched on).
    static var isXCTestProcess: Bool { ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil }

    /// Lets loopback addresses through. A no-op outside the XCTest host, so a shipped build can never turn it on.
    static func allowLoopbackForTests(_ on: Bool) {
        guard isXCTestProcess else { return }
        loopbackAllowed.withLock { $0 = on }
    }

    static var loopbackAllowedForTests: Bool { loopbackAllowed.withLock { $0 } }

    // MARK: Checking an address

    /// nil when `url` may be fetched (the cheap checks; the name is resolved separately), else why not.
    static func refusal(for url: URL) -> Refusal? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return .notWeb }
        guard let host = url.host(percentEncoded: false), !host.isEmpty else { return .notWeb }
        if url.user != nil || url.password != nil { return .credentials }
        if let refusal = refusal(forHost: host) { return refusal }
        if looksLikeAction(url) { return .actionLike }
        return nil
    }

    /// The host checks alone.
    static func refusal(forHost rawHost: String) -> Refusal? {
        var host = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        while host.hasSuffix(".") { host.removeLast() }
        if host.isEmpty { return .notWeb }
        if let address = parseAddress(host) {
            if case .refused(let why) = classify(address) { return why }
            return nil
        }
        if host == "localhost" || host.hasSuffix(".localhost") {
            return loopbackAllowedForTests ? nil : .localHost
        }
        // Names that only mean something on a private network.
        let privateSuffixes = [".local", ".localdomain", ".internal", ".intranet", ".lan", ".home", ".corp", ".private",
                               ".home.arpa", ".test", ".invalid", ".example"]
        if privateSuffixes.contains(where: { host.hasSuffix($0) }) { return .localHost }
        // A name with no dot is an intranet name (a printer, a router); a public site always has a dot.
        if !host.contains(".") { return .localHost }
        return nil
    }

    // MARK: Addresses

    nonisolated enum Address: Equatable {
        case v4(UInt32)
        case v6([UInt8])
    }

    /// An IP address in any spelling the system accepts (`127.1`, `0x7f.1`, `2130706433`, `::ffff:10.0.0.1`).
    static func parseAddress(_ host: String) -> Address? {
        if host.contains(":") {
            var storage = in6_addr()
            guard inet_pton(AF_INET6, host, &storage) == 1 else { return nil }
            return withUnsafeBytes(of: &storage) { .v6(Array($0)) }
        }
        // `inet_aton` takes a.b.c.d, a.b.c, a.b, a, with decimal / octal / hex parts: the spellings a URL parser may
        // pass through and a connection will then use.
        var storage = in_addr()
        guard inet_aton(host, &storage) != 0 else { return nil }
        return .v4(UInt32(bigEndian: storage.s_addr))
    }

    nonisolated enum Verdict: Equatable {
        case publicAddress
        /// Loopback with the tests' allowance on.
        case loopbackAllowed
        case refused(Refusal)
    }

    static func classify(_ address: Address) -> Verdict {
        switch address {
        case .v4(let value): classify(v4: value)
        case .v6(let bytes): classify(v6: bytes)
        }
    }

    private static func classify(v4 value: UInt32) -> Verdict {
        let a = UInt8(value >> 24), b = UInt8((value >> 16) & 0xFF), c = UInt8((value >> 8) & 0xFF)
        if a == 127 { return loopbackAllowedForTests ? .loopbackAllowed : .refused(.localHost) }
        if a == 0 { return .refused(.privateAddress) }
        if a == 10 { return .refused(.privateAddress) }
        if a == 100, (64...127).contains(b) { return .refused(.privateAddress) }  // CGNAT 100.64/10
        if a == 169, b == 254 { return .refused(.privateAddress) }
        if a == 172, (16...31).contains(b) { return .refused(.privateAddress) }
        if a == 192, b == 168 { return .refused(.privateAddress) }
        if a == 192, b == 0, c == 0 { return .refused(.privateAddress) }  // 192.0.0.0/24
        if a == 198, b == 18 || b == 19 { return .refused(.privateAddress) }  // benchmarking
        if a >= 224 { return .refused(.privateAddress) }  // multicast, reserved, broadcast
        return .publicAddress
    }

    private static func classify(v6 bytes: [UInt8]) -> Verdict {
        guard bytes.count == 16 else { return .refused(.privateAddress) }
        let zeros10 = bytes[0..<10].allSatisfy { $0 == 0 }
        // ::  and ::1
        if bytes[0..<15].allSatisfy({ $0 == 0 }) {
            if bytes[15] == 1 { return loopbackAllowedForTests ? .loopbackAllowed : .refused(.localHost) }
            if bytes[15] == 0 { return .refused(.privateAddress) }
        }
        func embedded(_ offset: Int) -> UInt32 {
            (UInt32(bytes[offset]) << 24) | (UInt32(bytes[offset + 1]) << 16) | (UInt32(bytes[offset + 2]) << 8) | UInt32(bytes[offset + 3])
        }
        // ::ffff:a.b.c.d (IPv4-mapped) and ::a.b.c.d (IPv4-compatible)
        if zeros10, bytes[10] == 0xFF, bytes[11] == 0xFF { return classify(v4: embedded(12)) }
        if bytes[0..<12].allSatisfy({ $0 == 0 }) { return classify(v4: embedded(12)) }
        // 64:ff9b::/96 (NAT64) carries an IPv4 address.
        if bytes[0] == 0x00, bytes[1] == 0x64, bytes[2] == 0xFF, bytes[3] == 0x9B, bytes[4..<12].allSatisfy({ $0 == 0 }) {
            return classify(v4: embedded(12))
        }
        // 2002::/16 (6to4) carries one too.
        if bytes[0] == 0x20, bytes[1] == 0x02 { return classify(v4: embedded(2)) }
        // fc00::/7 unique local, fe80::/10 link local, fec0::/10 site local, ff00::/8 multicast.
        if bytes[0] & 0xFE == 0xFC { return .refused(.privateAddress) }
        if bytes[0] == 0xFE, bytes[1] & 0xC0 == 0x80 || bytes[1] & 0xC0 == 0xC0 { return .refused(.privateAddress) }
        if bytes[0] == 0xFF { return .refused(.privateAddress) }
        // 2001:db8::/32 documentation, 100::/64 discard.
        if bytes[0] == 0x20, bytes[1] == 0x01, bytes[2] == 0x0D, bytes[3] == 0xB8 { return .refused(.privateAddress) }
        if bytes[0] == 0x01, bytes[1] == 0x00, bytes[2..<8].allSatisfy({ $0 == 0 }) { return .refused(.privateAddress) }
        return .publicAddress
    }

    // MARK: Resolving

    /// Tests only: answers name lookups without touching the network (nil from the closure = "doesn't resolve").
    private static let resolverOverride = OSAllocatedUnfairLock<(@Sendable (String) -> [Address]?)?>(initialState: nil)

    static func setResolverForTests(_ resolver: (@Sendable (String) -> [Address]?)?) {
        guard isXCTestProcess else { return }
        resolverOverride.withLock { $0 = resolver }
    }

    /// Every address `name` resolves to (blocking `getaddrinfo`; call off the main actor), nil when it doesn't resolve.
    static func resolve(_ name: String) -> [Address]? {
        if let override = resolverOverride.withLock({ $0 }) { return override(name) }
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(name, nil, &hints, &result) == 0, let first = result else { return nil }
        defer { freeaddrinfo(result) }
        var addresses: [Address] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let info = cursor {
            if let address = info.pointee.ai_addr {
                switch Int32(address.pointee.sa_family) {
                case AF_INET:
                    addresses.append(.v4(address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }))
                case AF_INET6:
                    addresses.append(.v6(address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { pointer in
                        withUnsafeBytes(of: pointer.pointee.sin6_addr) { Array($0) }
                    }))
                default: break
                }
            }
            cursor = info.pointee.ai_next
        }
        return addresses
    }

    /// Resolves `host` (blocking; call off the main actor) and says whether EVERY address is public. A literal address
    /// is judged without a lookup. False when the name doesn't resolve (or resolves to nothing usable).
    ///
    /// Known limit (DNS rebinding): this lookup and the one URLSession makes for the connection are two lookups. A name
    /// whose DNS answers change between them can pass here and connect to a private address; the request is then sent
    /// (a plain GET with no credentials), and `didFinishCollecting` drops the ANSWER because the connection's remote
    /// address is checked again. Closing the window needs the connection pinned to the address checked here, which
    /// URLSession cannot do without breaking TLS server-name checks.
    static func resolvesToPublicAddresses(_ host: String) -> Bool {
        let name = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if parseAddress(name.lowercased()) != nil { return refusal(forHost: name) == nil }
        if loopbackAllowedForTests, name.lowercased() == "localhost" { return true }
        guard let addresses = resolve(name), !addresses.isEmpty else { return false }
        for address in addresses {
            if case .refused = classify(address) { return false }
        }
        return true
    }

    // MARK: Action-looking addresses

    private static let actionWords: Set<String> = [
        "logout", "log-out", "log_out", "signout", "sign-out", "sign_out", "signoff", "sign-off", "unsubscribe", "unsub",
        "optout", "opt-out", "opt_out", "delete", "remove", "cancel", "confirm", "verify", "validate", "activate",
        "approve", "revoke", "disconnect", "unlink", "deactivate", "reset-password", "resetpassword", "reset_password",
        "unfollow", "unlike", "purchase", "checkout", "pay", "authorize", "oauth", "callback", "redeem", "claim",
        // (QA) More verbs a GET must never trigger: other spellings of log out, ending things, answering invitations.
        "logoff", "log-off", "log_off", "destroy", "terminate", "deauthorize", "unregister", "subscribe", "accept",
        "decline", "reject", "rsvp", "erase", "withdraw",
    ]
    /// Spellings that mean it wherever they sit in a path segment ("doLogout", "logoutAction", "unsubscribed").
    private static let actionFragments = ["logout", "signout", "logoff", "unsubscribe"]
    private static let secretParameters: Set<String> = [
        "token", "access_token", "id_token", "refresh_token", "auth_token", "sig", "signature", "x-amz-signature",
        "auth", "authkey", "key", "apikey", "api_key", "api-key", "secret", "password", "passwd", "pwd", "otp", "nonce",
        "session", "sessionid", "session_id", "sid", "code", "ticket", "csrf", "csrf_token", "hmac", "mac", "hash",
        "magic", "invite", "reset", "link_token", "login_token",
    ]

    /// An address a click would do something with (log out, unsubscribe, confirm an email, spend a token).
    static func looksLikeAction(_ url: URL) -> Bool {
        let path = url.path(percentEncoded: false).lowercased()
        let segments = path.split(whereSeparator: { "/;,".contains($0) }).map(String.init)
        for segment in segments {
            if actionFragments.contains(where: { segment.contains($0) }) { return true }
            let word = segment.split(separator: ".").first.map(String.init) ?? segment
            if actionWords.contains(word) { return true }
            // "logout-now", "confirm_email", "delete-account"
            for part in word.split(whereSeparator: { "-_".contains($0) }) where actionWords.contains(String(part)) { return true }
        }
        guard let query = url.query(percentEncoded: false)?.lowercased(), !query.isEmpty else { return false }
        for pair in query.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = String(parts[0])
            if secretParameters.contains(name) { return true }
            if actionWords.contains(name) { return true }
            if parts.count == 2, ["logout", "signout", "unsubscribe", "delete", "confirm", "remove", "cancel"].contains(String(parts[1]))
                && ["action", "do", "op", "cmd", "command", "mode", "act", "method"].contains(name) { return true }
        }
        return false
    }
}

extension URLSessionConfiguration {
    /// An ephemeral configuration that keeps and sends nothing of the user's: no cookies (accepted, sent or stored),
    /// no credential store, no cache. The browser's own fetches (previews, feeds, favicons, lists…) start from this.
    nonisolated static func statelessEphemeral() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        return configuration
    }
}

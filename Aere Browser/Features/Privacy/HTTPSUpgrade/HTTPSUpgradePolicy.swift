//
//  HTTPSUpgradePolicy.swift
//  Aere Browser
//
//  (Privacy round 2026-12-10) HTTPS-First: which http addresses are tried over https first, the hosts that fell
//  back to http in this session (per profile), and the addresses the user typed without a scheme.
//
//  Never upgraded (`upgradeTarget(for:)` returns nil):
//  • loopback and local names: `localhost`, `*.localhost`, 127.0.0.0/8, `::1`; any IP literal (v4 or v6);
//    single-label hosts (`intranet`, `router`); `.local`, `.test`, `.internal`, `.lan`, `.home.arpa`, `.example`,
//    `.invalid`, `.onion` (no public certificates exist for these);
//  • an explicit port other than 80: https on the same port is almost never the same service (Chrome's HTTPS
//    upgrades skip non-default ports too);
//  • captive-portal and connectivity probes (`captive.apple.com`, `neverssl.com`, …): a hotel or airport login
//    page needs plain http to be intercepted;
//  • hosts that fell back to http earlier in this session (per profile; incognito profiles have their own ids).
//  The global switch (`AereSettings.httpsUpgradeEnabled`) and the per-site answer (`effectiveFlag(.httpsUpgrade, …)`)
//  are checked by `PrivacyNavigation`.
//
//  Tests: the fixture server is loopback (never upgraded), so `setTestOverride` (XCTest host only; ignored
//  anywhere else) lets one `host:port` count as eligible and names the https port to use instead.
//

import Foundation
import os

@MainActor
enum HTTPSUpgradePolicy {
    /// How long an upgraded https load may go without a response before Aere falls back to http (Chrome's HTTPS
    /// upgrades wait 3 s too). Tests may shorten it (XCTest host only).
    private(set) static var fallbackTimeout: TimeInterval = 3

    /// Hosts (and their subdomains) that are never upgraded: captive-portal and connectivity checks.
    static let captivePortalHosts: Set<String> = [
        "captive.apple.com", "neverssl.com", "connectivitycheck.gstatic.com", "connectivitycheck.android.com",
        "clients3.google.com", "detectportal.firefox.com", "nmcheck.gnome.org", "network-test.debian.org",
        "msftconnecttest.com", "msftncsi.com", "edge-http.microsoft.com", "captive.g.aaplimg.com",
    ]

    /// Name suffixes with no public certificates (special-use and private-use names).
    static let localSuffixes: [String] = [".localhost", ".local", ".test", ".internal", ".lan", ".home.arpa",
                                          ".example", ".invalid", ".onion", ".intranet", ".corp", ".home"]

    // MARK: Eligibility

    /// The https address to try first for `url`, or nil when `url` isn't an eligible http address. Ignores the
    /// switches and the session's fallback memory (see `PrivacyNavigation`).
    static func upgradeTarget(for url: URL) -> URL? {
        guard url.scheme?.lowercased() == "http", let host = url.host()?.lowercased(), !host.isEmpty,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        if let override = testOverrides[authority(host: host, port: url.port)] {
            components.scheme = "https"
            components.host = override.host
            components.port = override.port
            return components.url
        }
        guard isEligibleHost(host), url.port == nil || url.port == 80 else { return nil }
        components.scheme = "https"
        components.port = nil
        return components.url
    }

    /// Whether a host may be upgraded at all (see the list at the top of this file).
    nonisolated static func isEligibleHost(_ rawHost: String) -> Bool {
        var host = rawHost.lowercased()
        if host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty, !host.contains(":"), !host.hasPrefix("[") else { return false }   // IPv6 literal
        if host == "localhost" || localSuffixes.contains(where: { host.hasSuffix($0) }) { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty }) else { return false }      // single label
        // IPv4 literal (also the short / decimal forms `127.1`, `0x7f.1`, which all end in a numeric label).
        if let last = labels.last, last.allSatisfy({ $0.isNumber || $0 == "x" || ("a"..."f").contains($0) }),
           last.first?.isNumber == true {
            return false
        }
        if captivePortalHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return false }
        return true
    }

    /// The key a host is remembered under: lower-cased host, plus the port when it isn't 80.
    nonisolated static func authority(host: String, port: Int?) -> String {
        let host = host.lowercased()
        guard let port, port != 80 else { return host }
        return "\(host):\(port)"
    }

    nonisolated static func authority(of url: URL) -> String? {
        guard let host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        return authority(host: host, port: url.scheme?.lowercased() == "https" && url.port == 443 ? nil : url.port)
    }

    /// The http address an https one falls back to (same host, path, query and fragment; default port).
    static func fallbackURL(for httpsURL: URL, original httpURL: URL?) -> URL? {
        if let httpURL, httpURL.scheme?.lowercased() == "http" { return httpURL }
        guard var components = URLComponents(url: httpsURL, resolvingAgainstBaseURL: false) else { return nil }
        components.scheme = "http"
        if components.port == 443 { components.port = nil }
        return components.url
    }

    // MARK: Session memory (per profile)

    /// Hosts that fell back to http in this session, per profile. Never stored; incognito profiles are separate ids.
    private static var fellBackHosts: [UUID: Set<String>] = [:]

    static func remembersFallback(_ authority: String, profileID: UUID) -> Bool {
        fellBackHosts[profileID]?.contains(authority) ?? false
    }

    static func rememberFallback(_ authority: String, profileID: UUID) {
        fellBackHosts[profileID, default: []].insert(authority)
    }

    /// The hosts that fell back in `profileID` (tests, diagnostics).
    static func fallbackHosts(profileID: UUID) -> Set<String> { fellBackHosts[profileID] ?? [] }

    /// Profiles with remembered fallbacks (`PrivacyHousekeeping`).
    static var fellBackHostsByProfile: [UUID: Set<String>] { fellBackHosts }

    /// Replaces a profile's remembered fallbacks (`PrivacyHousekeeping`).
    static func replaceFallbacks(_ hosts: Set<String>, profileID: UUID) {
        fellBackHosts[profileID] = hosts.isEmpty ? nil : hosts
    }

    // MARK: Tests (XCTest host only)

    private static var testOverrides: [String: (host: String, port: Int)] = [:]

    private static var allowsTestHooks: Bool { AereBuildIdentity.current.isDev && AereLaunchOptions.current.isXCTestHost }

    /// Makes `http://<host>:<port>` eligible and upgrades it to `https://<httpsHost>:<httpsPort>`. Nil removes it.
    static func setTestOverride(host: String, port: Int, to target: (host: String, port: Int)?) {
        guard allowsTestHooks else { return }
        testOverrides[authority(host: host, port: port)] = target
    }

    static func setTestFallbackTimeout(_ seconds: TimeInterval?) {
        guard allowsTestHooks else { return }
        fallbackTimeout = seconds ?? 3
    }

    /// Forgets every override, the session memory and the typed addresses (between tests).
    static func resetForTests() {
        guard allowsTestHooks else { return }
        testOverrides = [:]
        fellBackHosts = [:]
        fallbackTimeout = 3
        setTestTrustedCertificate(nil)
        SchemelessAddresses.forget()
    }
}

/// Addresses `AddressResolver` built from text typed without a scheme (`example.com` → `https://example.com`), so
/// the tab can fall back to http when https fails — what the user typed never named https. Bounded (the newest
/// 32); `AddressResolver` is nonisolated, so this is lock-protected.
nonisolated enum SchemelessAddresses {
    private static let recent = OSAllocatedUnfairLock<[URL]>(initialState: [])
    static let capacity = 32

    static func note(_ url: URL) {
        recent.withLock { list in
            list.removeAll { $0 == url }
            list.append(url)
            if list.count > capacity { list.removeFirst(list.count - capacity) }
        }
    }

    static func contains(_ url: URL) -> Bool { recent.withLock { $0.contains(url) } }

    static func forget() { recent.withLock { $0.removeAll() } }
}

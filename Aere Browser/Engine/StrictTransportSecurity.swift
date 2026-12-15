//
//  StrictTransportSecurity.swift
//  Aere Browser
//
//  (Bundle fixes 2026-12-13) Which hosts asked to always be visited securely (HSTS, RFC 6797), so the certificate card
//  never offers "Visit anyway" for them (§12.1: no click-through past a certificate error on such a host). WebKit keeps
//  its own HSTS list (it upgrades http loads) but doesn't let apps read it, so Aere keeps this one:
//  • `StrictTransportHeader`: parses a `Strict-Transport-Security` value (§6.1: max-age required, includeSubDomains,
//    directives case-insensitive, quoted values allowed, a repeated directive makes the header invalid; of a header
//    sent twice, only the first counts).
//  • `StrictTransportPreload`: the top-level domains the whole of which is on the browsers' HSTS preload list.
//  • `StrictTransportHosts`: what pages and frames said, per profile, with the expiry; a host matches itself and, with
//    includeSubDomains, its subdomains. Recorded from https page and frame responses (`WebKitTab`'s navigation-response
//    callback; a page's fetches and pictures aren't visible to Aere), never from an IP address or a host whose
//    certificate the person accepted anyway. Saved in `StrictTransportSecurity.json` in the storage folder; private
//    windows' profiles are memory only and gone with the window. Clear Browsing Data (site data, or all history) and
//    Forget This Site remove entries (`PrivacyHousekeeping`). `max-age=0` removes the host.
//

import Foundation

/// A parsed `Strict-Transport-Security` header.
nonisolated struct StrictTransportHeader: Equatable, Sendable {
    var maxAge: TimeInterval
    var includeSubdomains: Bool

    /// Nil for an invalid header (no or bad max-age, a directive given twice).
    static func parse(_ value: String) -> StrictTransportHeader? {
        // A header sent twice arrives joined with ", " (`HTTPURLResponse`): only the first counts (§8.1).
        var inQuotes = false
        var cut = value.endIndex
        for index in value.indices {
            if value[index] == "\"" { inQuotes.toggle() }
            if value[index] == ",", !inQuotes { cut = index; break }
        }
        let value = String(value[..<cut])
        var maxAge: TimeInterval?
        var includeSubdomains = false
        var seen: Set<String> = []
        for part in value.split(separator: ";", omittingEmptySubsequences: true) {
            let directive = part.trimmingCharacters(in: .whitespaces)
            if directive.isEmpty { continue }
            let pieces = directive.split(separator: "=", maxSplits: 1)
            let name = pieces[0].trimmingCharacters(in: .whitespaces).lowercased()
            guard seen.insert(name).inserted else { return nil }
            var raw = pieces.count > 1 ? pieces[1].trimmingCharacters(in: .whitespaces) : nil
            if let quoted = raw, quoted.count >= 2, quoted.hasPrefix("\""), quoted.hasSuffix("\"") {
                raw = String(quoted.dropFirst().dropLast())
            }
            switch name {
            case "max-age":
                guard let raw, !raw.isEmpty, raw.allSatisfy(\.isASCII), raw.allSatisfy(\.isNumber) else { return nil }
                // A huge number is "for a very long time" (capped at ten years so a date can hold it).
                maxAge = min(Double(raw) ?? .greatestFiniteMagnitude, 10 * 365 * 86_400)
            case "includesubdomains":
                guard raw == nil else { return nil }
                includeSubdomains = true
            default:
                continue  // unknown directives are ignored (§6.1)
            }
        }
        guard let maxAge else { return nil }
        return StrictTransportHeader(maxAge: maxAge, includeSubdomains: includeSubdomains)
    }
}

/// The top-level domains preloaded as HSTS as a whole (every name under them is https-only in Chromium, Firefox and
/// Safari). From the TLD entries of Chromium's preload list (`net/http/transport_security_state_static.json`, entries
/// with no dot, `force-https`, `include_subdomains`), checked 2026-12-13; add a TLD here when it joins that list.
nonisolated enum StrictTransportPreload {
    static let topLevelDomains: Set<String> = [
        "android", "app", "bank", "boo", "chrome", "dad", "day", "dev", "eat", "esq", "fly", "foo", "gle", "gmail",
        "google", "hangout", "ing", "insurance", "meet", "meme", "mov", "new", "nexus", "page", "phd", "play", "prof",
        "rsvp", "search", "youtube", "zip",
    ]

    /// The host is under a preloaded top-level domain.
    static func covers(_ host: String) -> Bool {
        guard let host = StrictTransportHosts.normalized(host), let last = host.split(separator: ".").last,
              host.contains(".") else { return false }
        return topLevelDomains.contains(String(last))
    }
}

/// The hosts that asked to always be visited securely, per profile.
@MainActor
final class StrictTransportHosts {
    struct Entry: Codable, Equatable {
        var expires: Date
        var includeSubdomains: Bool
        /// When it was first recorded (Clear Browsing Data for a range removes the ones recorded in it).
        var added: Date
    }

    static let fileName = "StrictTransportSecurity.json"

    private static var instance: StrictTransportHosts?

    /// The list of this session's storage folder (a test relaunch with another folder starts another list).
    static var current: StrictTransportHosts {
        let root = AereAppController.shared.launchOptions.isolatedStorageRoot
        if let instance, instance.root == root { return instance }
        let created = StrictTransportHosts(root: root)
        instance = created
        return created
    }

    let root: URL?
    private var entries: [UUID: [String: Entry]] = [:]
    private var memoryOnlyProfiles: Set<UUID> = []
    /// Saves written (tests).
    private(set) var saves = 0

    init(root: URL?) {
        self.root = root
        guard let url = fileURL, let data = try? Data(contentsOf: url), data.count < 4 * 1024 * 1024,
              let stored = try? JSONDecoder().decode([String: [String: Entry]].self, from: data) else { return }
        let now = Date()
        for (profile, hosts) in stored {
            guard let id = UUID(uuidString: profile) else { continue }
            let live = hosts.filter { $0.value.expires > now }
            if !live.isEmpty { entries[id] = live }
        }
    }

    private var fileURL: URL? { root?.appendingPathComponent(Self.fileName, isDirectory: false) }

    /// A host as stored: lower-case, no trailing dot; nil for an empty name or an IP address (§8.1.1: never recorded).
    nonisolated static func normalized(_ host: String?) -> String? {
        guard var host = host?.lowercased(), !host.isEmpty else { return nil }
        while host.hasSuffix(".") { host.removeLast() }
        if host.hasPrefix("[") || host.contains(":") { return nil }  // IPv6
        if !host.isEmpty, host.allSatisfy({ $0.isNumber || $0 == "." }) { return nil }  // IPv4
        return host.isEmpty ? nil : host
    }

    /// An https response's `Strict-Transport-Security` header (nil: none). `persistent` is false for a private
    /// window's profile.
    func record(header: String?, for url: URL?, profileID: UUID, persistent: Bool, now: Date = Date()) {
        guard let header, url?.scheme?.lowercased() == "https", let host = Self.normalized(url?.host()),
              let policy = StrictTransportHeader.parse(header) else { return }
        if !persistent { memoryOnlyProfiles.insert(profileID) }
        var hosts = entries[profileID] ?? [:]
        let old = hosts[host]
        if policy.maxAge <= 0 {
            guard old != nil else { return }
            hosts[host] = nil
        } else {
            let entry = Entry(expires: now.addingTimeInterval(policy.maxAge), includeSubdomains: policy.includeSubdomains,
                              added: old?.added ?? now)
            // Sites send the header on every response: only a real change (a new host, includeSubDomains, an expiry
            // moved by more than a day) is written.
            if let old, old.includeSubdomains == entry.includeSubdomains,
               abs(old.expires.timeIntervalSince(entry.expires)) < 86_400 { return }
            hosts[host] = entry
        }
        entries[profileID] = hosts.isEmpty ? nil : hosts
        if persistent && !memoryOnlyProfiles.contains(profileID) { save() }
    }

    /// The host must always be visited securely: it said so (itself, or a parent domain with includeSubDomains) and
    /// that hasn't expired, or its top-level domain is preloaded.
    /// (Nightly 2026-12-15, old SEC-W4) This only ever refuses "Visit anyway" (it never upgrades a request, and no site
    /// can observe it), so what any profile has learned counts: a private window, a private sign-in slip and a new
    /// profile start with no entries of their own.
    func isStrict(host: String?, profileID: UUID, now: Date = Date()) -> Bool {
        guard let host = Self.normalized(host) else { return false }
        if StrictTransportPreload.covers(host) { return true }
        if let own = entries[profileID], Self.matches(host, in: own, now: now) { return true }
        return entries.values.contains { Self.matches(host, in: $0, now: now) }
    }

    /// `host` (normalized) is covered by one profile's entries: exactly, or by a parent with includeSubDomains.
    private static func matches(_ host: String, in hosts: [String: Entry], now: Date) -> Bool {
        if let exact = hosts[host], exact.expires > now { return true }
        var labels = host.split(separator: ".").map(String.init)
        while labels.count > 1 {
            labels.removeFirst()
            if let parent = hosts[labels.joined(separator: ".")], parent.includeSubdomains, parent.expires > now { return true }
        }
        return false
    }

    /// The recorded hosts of a profile (tests).
    func hosts(profileID: UUID) -> [String: Entry] { entries[profileID] ?? [:] }

    /// Forget This Site: the site and its subdomains.
    func forgetSite(_ site: String, profileID: UUID) {
        guard let site = Self.normalized(site), var hosts = entries[profileID] else { return }
        let before = hosts.count
        hosts = hosts.filter { $0.key != site && !$0.key.hasSuffix("." + site) }
        guard hosts.count != before else { return }
        entries[profileID] = hosts.isEmpty ? nil : hosts
        if !memoryOnlyProfiles.contains(profileID) { save() }
    }

    /// Clear Browsing Data: the profile's entries (nil: every profile) recorded at or after `since` (nil: all).
    func clear(profileID: UUID?, since: Date?) {
        let profiles = profileID.map { [$0] } ?? Array(entries.keys)
        var changed = false
        for profile in profiles {
            guard let hosts = entries[profile] else { continue }
            let kept = since.map { since in hosts.filter { $0.value.added < since } } ?? [:]
            if kept.count != hosts.count { changed = true }
            entries[profile] = kept.isEmpty ? nil : kept
        }
        if changed { save() }
    }

    /// A private window's profile ended, or a profile was deleted.
    func forgetProfile(_ profileID: UUID) {
        let had = entries.removeValue(forKey: profileID) != nil
        let memoryOnly = memoryOnlyProfiles.remove(profileID) != nil
        if had && !memoryOnly { save() }
    }

    /// Writes the persistent profiles' live entries (off the main thread, in order).
    private func save() {
        guard let url = fileURL else { return }
        let now = Date()
        var stored: [String: [String: Entry]] = [:]
        for (profile, hosts) in entries where !memoryOnlyProfiles.contains(profile) {
            let live = hosts.filter { $0.value.expires > now }
            if !live.isEmpty { stored[profile.uuidString] = live }
        }
        guard let data = try? JSONEncoder().encode(stored) else { return }
        saves += 1
        Self.writeQueue.async { try? data.write(to: url, options: [.atomic]) }
    }

    /// Waits for the writes already started (tests, before a relaunch reads the file).
    nonisolated static func waitForSaves() { writeQueue.sync {} }

    private static let writeQueue = DispatchQueue(label: "aere.strict-transport.save", qos: .utility)
}

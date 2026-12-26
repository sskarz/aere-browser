//
//  PhoneSites.swift
//  AereBrowserKit
//
//  (iPhone browser) What the person chose for one site: whether ads are blocked there, cookie banners rejected, and whether it is dark.
//  For each profile, and only where it differs from Settings.
//

import Foundation
import PublicSuffixList

nonisolated struct PhoneSites: Codable, Equatable, Sendable {
    /// Nil: as in Settings.
    struct Answer: Codable, Equatable, Sendable {
        var ads: Bool?
        var banners: Bool?
        /// Dark or light, whatever the app is.
        var dark: Bool?
    }

    private var profiles: [String: [String: Answer]] = [:]

    static let key = "sites"

    /// "example.co.uk" for all of www.example.co.uk: a site's sign-in or shop is mostly on another host of the same one.
    static func site(of url: URL?) -> String? {
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        if host.contains(":") || host.allSatisfy({ $0.isNumber || $0 == "." }) { return host }
        return PublicSuffixList.effectiveTLDPlusOne(host) ?? host
    }

    subscript(url: URL?, profile: UUID) -> Answer {
        get { Self.site(of: url).flatMap { profiles[profile.uuidString]?[$0] } ?? Answer() }
        set {
            guard let site = Self.site(of: url) else { return }
            profiles[profile.uuidString, default: [:]][site] = newValue == Answer() ? nil : newValue
        }
    }

    /// Those of profiles that are gone go too.
    mutating func forget(but known: Set<UUID>) { profiles = profiles.filter { id, sites in !sites.isEmpty && UUID(uuidString: id).map(known.contains) == true } }

    /// What is written down: not what was chosen in private tabs.
    func without(_ profile: UUID?) -> PhoneSites {
        var kept = self
        if let profile { kept.profiles[profile.uuidString] = nil }
        return kept
    }

    /// What was chosen while the file couldn't be read counts more.
    mutating func add(_ newer: PhoneSites) { profiles.merge(newer.profiles) { $0.merging($1) { $1 } } }
}

// MARK: - What the Mac's files ask for by name

nonisolated enum AerePageScript {}

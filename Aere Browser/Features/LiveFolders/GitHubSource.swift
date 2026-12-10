//
//  GitHubSource.swift
//  Aere Browser
//
//  (2026-12-10 system round, GitHub Live Folders) What a "GitHub pull requests" Live Folder points at. The source is
//  stored in `live_folders.feed_url` (no schema change) as `aere-github:owner/repo?state=open` and never leaves this
//  file as anything but a validated value: owner and repo are checked character by character, because they end up in
//  an API address. Also the API base address (overridable ONLY under the XCTest host, for the loopback fixture) and
//  the per-profile token store (Keychain in the app, in memory under tests; the token is never logged or mirrored).
//

import Foundation
import os
import Security

nonisolated struct GitHubSource: Sendable, Equatable {
    enum State: String, Sendable, CaseIterable {
        case open
        case reviewRequested = "review-requested"
        case assigned

        var label: String {
            switch self {
            case .open: "Open pull requests"
            case .reviewRequested: "Review requested from me"
            case .assigned: "Assigned to me"
            }
        }

        /// Needs the signed-in user's identity (`@me`), so a token.
        var needsToken: Bool { self != .open }
    }

    static let scheme = "aere-github"
    var owner: String
    var repo: String
    var state: State = .open

    var slug: String { "\(owner)/\(repo)" }

    /// `aere-github:owner/repo?state=open`.
    var storedAddress: String { "\(Self.scheme):\(owner)/\(repo)?state=\(state.rawValue)" }

    /// The folder's name once its first fetch lands.
    var folderTitle: String {
        switch state {
        case .open: "\(slug) pull requests"
        case .reviewRequested: "\(slug) review requests"
        case .assigned: "\(slug) assigned"
        }
    }

    // MARK: Validation

    /// GitHub allows letters, digits and single hyphens in an owner (≤ 39); repo names add `.` and `_` (≤ 100).
    static func isValidOwner(_ text: String) -> Bool {
        guard (1...39).contains(text.count), !text.hasPrefix("-"), !text.hasSuffix("-") else { return false }
        return text.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-") }
    }

    static func isValidRepo(_ text: String) -> Bool {
        guard (1...100).contains(text.count), text != ".", text != ".." else { return false }
        return text.unicodeScalars.allSatisfy {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" || $0 == ".")
        }
    }

    init?(owner: String, repo: String, state: State = .open) {
        var repo = repo
        if repo.lowercased().hasSuffix(".git") { repo = String(repo.dropLast(4)) }
        guard Self.isValidOwner(owner), Self.isValidRepo(repo) else { return nil }
        self.owner = owner
        self.repo = repo
        self.state = state
    }

    /// `owner/repo`, `github.com/owner/repo`, `https://github.com/owner/repo`, `…/pulls`, `…/pull/12`, `….git`.
    /// Anything else (another host, a user page, a path with extra junk in the owner / repo) is nil.
    init?(typed raw: String, state: State = .open) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 300,
              !text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { return nil }
        let lower = text.lowercased()
        for prefix in ["https://", "http://"] where lower.hasPrefix(prefix) {
            // Only github.com itself (no credentials, no port, no other host that merely starts with it).
            text = String(text.dropFirst(prefix.count))
            guard text.lowercased().hasPrefix("github.com/") || text.lowercased().hasPrefix("www.github.com/") else { return nil }
        }
        if text.lowercased().hasPrefix("www.github.com/") { text = String(text.dropFirst(4)) }
        if text.lowercased().hasPrefix("github.com/") { text = String(text.dropFirst("github.com/".count)) }
        if let cut = text.firstIndex(where: { $0 == "?" || $0 == "#" }) { text = String(text[..<cut]) }
        var parts = text.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        while parts.count > 2, parts.last == "" { parts.removeLast() }
        guard parts.count >= 2 else { return nil }
        if parts.count > 2 {
            // Only the pull request pages may follow: pulls, pull/N, pulls/anything the tail of which is safe text.
            guard ["pulls", "pull"].contains(parts[2].lowercased()) else { return nil }
        }
        self.init(owner: parts[0], repo: parts[1], state: state)
    }

    /// From the stored `feed_url` (`aere-github:owner/repo?state=…`).
    init?(stored url: URL) {
        guard url.scheme?.lowercased() == Self.scheme,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let path = components.path.split(separator: "/").map(String.init)
        guard path.count == 2 else { return nil }
        let value = components.queryItems?.first(where: { $0.name == "state" })?.value ?? State.open.rawValue
        guard let state = State(rawValue: value) else { return nil }
        self.init(owner: path[0], repo: path[1], state: state)
    }

    init?(stored raw: String) {
        guard let url = URL(string: raw) else { return nil }
        self.init(stored: url)
    }
}

/// The API's address. A test (XCTest host only) can point it at the loopback fixture; the app can't.
nonisolated enum GitHubAPI {
    private static let override = OSAllocatedUnfairLock<URL?>(initialState: nil)
    static let realBase = URL(string: "https://api.github.com")!
    /// Pull requests per folder (the newest) and the most requests one refresh makes (rate limit: 60 / h unauthenticated).
    static let maxRows = LiveFeedLimits.maxItemsKept
    static let maxPages = 3

    static var base: URL { override.withLock { $0 } ?? realBase }

    /// Honoured only under the XCTest host / `--ui-testing`.
    static func setBaseForTests(_ url: URL?) {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || ProcessInfo.processInfo.arguments.contains("--ui-testing") else { return }
        override.withLock { $0 = url }
    }

    static var isReal: Bool { base == realBase }
}

// MARK: - Token

/// The optional fine-grained token per profile (read-only "Pull requests" permission is enough). Never logged,
/// never in SQLite, never in an accessibility value.
nonisolated protocol GitHubTokenStore: Sendable {
    func token(for profileID: UUID) -> String?
    func setToken(_ token: String?, for profileID: UUID)
}

nonisolated final class InMemoryGitHubTokenStore: GitHubTokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [UUID: String] = [:]
    func token(for profileID: UUID) -> String? { lock.withLock { tokens[profileID] } }
    func setToken(_ token: String?, for profileID: UUID) {
        lock.withLock { tokens[profileID] = token }
    }
}

/// Login keychain, one generic password per profile (`<keychain prefix>github.<profile id>`). Not exercised by the
/// suite (tests never touch the real Keychain); refuses to do anything under a test host.
nonisolated final class KeychainGitHubTokenStore: GitHubTokenStore, @unchecked Sendable {
    static var isAllowed: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
            && !ProcessInfo.processInfo.arguments.contains("--ui-testing")
    }

    private static func query(_ profileID: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: AereBuildIdentity.current.keychainServicePrefix + "github." + profileID.uuidString.lowercased(),
         kSecAttrAccount as String: "token",
         kSecUseDataProtectionKeychain as String: false]
    }

    func token(for profileID: UUID) -> String? {
        guard Self.isAllowed else { return nil }
        var query = Self.query(profileID)
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func setToken(_ token: String?, for profileID: UUID) {
        guard Self.isAllowed else { return }
        SecItemDelete(Self.query(profileID) as CFDictionary)
        guard let token, let data = token.data(using: .utf8) else { return }
        var item = Self.query(profileID)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        SecItemAdd(item as CFDictionary, nil)
    }
}

nonisolated enum GitHubTokens {
    nonisolated(unsafe) static var store: GitHubTokenStore = {
        let store: GitHubTokenStore = KeychainGitHubTokenStore.isAllowed ? KeychainGitHubTokenStore() : InMemoryGitHubTokenStore()
        return store
    }()

    /// A token as typed: one line, printable ASCII, ≤ 255 characters; anything else is refused (nil).
    static func cleaned(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 255,
              text.unicodeScalars.allSatisfy({ $0.isASCII && $0.value > 32 && $0.value < 127 }) else { return nil }
        return text
    }
}

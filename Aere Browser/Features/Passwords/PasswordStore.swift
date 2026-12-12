//
//  PasswordStore.swift
//  Aere Browser
//
//  (M12c) Where saved logins live. `PasswordStore` is the seam: the app uses `KeychainPasswordStore` (the user's
//  login keychain, one service per profile); anything running under the XCTest host or `--ui-testing` uses
//  `InMemoryPasswordStore`, so tests never read or write the real Keychain.
//
//  Passwords never go into SQLite, logs, accessibility values or snapshots: only the store holds them, and the
//  types that carry one (`PasswordSaveOffer`) print it redacted. "Never save for this site" exceptions are not
//  secret and live in SQLite (`password_exceptions`, schema v11).
//

import Foundation
import os
import Security

/// One saved login, without its password (that is fetched only when it is filled or copied).
nonisolated struct SavedLogin: Sendable, Hashable, Identifiable {
    /// `scheme://host[:port]` (see `PasswordPolicy.origin`): logins are offered only on this exact origin.
    var origin: String
    /// May be empty (a site that asks for a password only).
    var username: String
    var created: Date
    /// When the password last changed.
    var modified: Date
    /// When it was last filled or submitted again.
    var lastUsed: Date?

    var id: String { PasswordPolicy.key(origin: origin, username: username) }
    var host: String { PasswordPolicy.displayHost(ofOrigin: origin) }
}

/// Which pages may save or fill passwords, and how origins are written.
nonisolated enum PasswordPolicy {
    /// http is allowed only on these hosts (a developer's own machine); everything else needs https.
    static let loopbackHosts: Set<String> = ["127.0.0.1", "::1", "localhost"]
    /// Longest password / user name taken from a page (longer ones are refused, never cut).
    static let maxPasswordLength = 4_096
    static let maxUsernameLength = 512

    /// `scheme://host[:port]`, lower-case, default ports dropped, IPv6 hosts in brackets; nil for anything but
    /// http(s) with a host.
    static func origin(scheme: String, host: String, port: Int?) -> String? {
        let scheme = scheme.lowercased()
        var host = host.lowercased()
        guard scheme == "http" || scheme == "https", !host.isEmpty else { return nil }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        guard !host.isEmpty else { return nil }
        let printed = host.contains(":") ? "[\(host)]" : host
        let defaultPort = scheme == "https" ? 443 : 80
        if let port, port > 0, port != defaultPort { return "\(scheme)://\(printed):\(port)" }
        return "\(scheme)://\(printed)"
    }

    static func origin(of url: URL?) -> String? {
        guard let url, let scheme = url.scheme,
              let host = URLComponents(url: url, resolvingAgainstBaseURL: false)?.encodedHost else { return nil }
        return origin(scheme: scheme, host: host, port: url.port)
    }

    /// The host of an origin string, without brackets ("::1" for "http://[::1]:8080").
    static func host(ofOrigin origin: String) -> String? {
        guard let url = URL(string: origin), let host = url.host(percentEncoded: true) else { return nil }
        return host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
    }

    /// What the chrome shows for an origin: its host (with the port when there is one).
    static func displayHost(ofOrigin origin: String) -> String {
        guard let url = URL(string: origin) else { return origin }
        let host = URLDisplay.host(of: url)
        return url.port.map { "\(host):\($0)" } ?? host
    }

    /// Saving and filling need https, or plain http on the loopback hosts (127.0.0.1, ::1, localhost).
    static func allowsPasswords(origin: String) -> Bool {
        guard let url = URL(string: origin), let scheme = url.scheme?.lowercased(), let host = host(ofOrigin: origin),
              !host.isEmpty else { return false }
        if scheme == "https" { return true }
        return scheme == "http" && loopbackHosts.contains(host)
    }

    /// The store key of a login: the origin never contains a space, so the first space splits the two.
    static func key(origin: String, username: String) -> String { origin + " " + username }

    /// A user name as saved: control characters and line breaks dropped, surrounding white space trimmed.
    /// Nil when it is too long.
    static func cleanUsername(_ raw: String) -> String? {
        var scalars = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars where scalar.properties.generalCategory != .control
            && scalar.properties.generalCategory != .lineSeparator && scalar.properties.generalCategory != .paragraphSeparator {
            scalars.append(scalar)
        }
        let cleaned = String(scalars).trimmingCharacters(in: .whitespaces)
        return cleaned.count <= maxUsernameLength ? cleaned : nil
    }
}

/// Saved logins per profile. Implementations do their I/O off the main actor; every call may suspend.
nonisolated protocol PasswordStore: AnyObject, Sendable {
    /// Every login of the profile (no passwords).
    func logins(profileID: UUID) async -> [SavedLogin]
    func password(profileID: UUID, origin: String, username: String) async -> String?
    /// Adds the login, or replaces its password if it exists. False if it couldn't be written.
    @discardableResult
    func save(profileID: UUID, origin: String, username: String, password: String) async -> Bool
    @discardableResult
    func delete(profileID: UUID, origin: String, username: String) async -> Bool
    /// Notes that the login was filled or submitted again.
    func markUsed(profileID: UUID, origin: String, username: String) async
    /// Deletes every login of the profile (profile deleted).
    func removeAll(profileID: UUID) async
}

// MARK: - In-memory store (tests)

/// The store the app uses under the XCTest host and `--ui-testing`: nothing leaves the process. One store per
/// test storage id, kept for the life of the process, so `relaunchSession(storageID:)` finds the logins of the
/// session it relaunches (like the SQLite file in the same storage folder); `discard(storageID:)` drops it
/// when that storage is removed.
nonisolated final class InMemoryPasswordStore: PasswordStore, @unchecked Sendable {
    private struct Entry: Sendable {
        var login: SavedLogin
        var password: String
    }

    private let entries = OSAllocatedUnfairLock<[UUID: [String: Entry]]>(initialState: [:])
    private static let registry = OSAllocatedUnfairLock<[String: InMemoryPasswordStore]>(initialState: [:])

    init() {}

    /// The store of a test storage id (created on first use).
    static func shared(forStorageID storageID: String) -> InMemoryPasswordStore {
        registry.withLock { stores in
            if let store = stores[storageID] { return store }
            let store = InMemoryPasswordStore()
            stores[storageID] = store
            return store
        }
    }

    static func discard(storageID: String) {
        _ = registry.withLock { $0.removeValue(forKey: storageID) }
    }

    func logins(profileID: UUID) async -> [SavedLogin] {
        entries.withLock { ($0[profileID] ?? [:]).values.map(\.login) }
    }

    func password(profileID: UUID, origin: String, username: String) async -> String? {
        entries.withLock { $0[profileID]?[PasswordPolicy.key(origin: origin, username: username)]?.password }
    }

    func save(profileID: UUID, origin: String, username: String, password: String) async -> Bool {
        let now = Date()
        entries.withLock { all in
            let key = PasswordPolicy.key(origin: origin, username: username)
            var profile = all[profileID] ?? [:]
            if var entry = profile[key] {
                entry.password = password
                entry.login.modified = now
                entry.login.lastUsed = now
                profile[key] = entry
            } else {
                profile[key] = Entry(login: SavedLogin(origin: origin, username: username, created: now, modified: now,
                                                       lastUsed: now), password: password)
            }
            all[profileID] = profile
        }
        return true
    }

    func delete(profileID: UUID, origin: String, username: String) async -> Bool {
        entries.withLock { $0[profileID]?.removeValue(forKey: PasswordPolicy.key(origin: origin, username: username)) != nil }
    }

    func markUsed(profileID: UUID, origin: String, username: String) async {
        entries.withLock { $0[profileID]?[PasswordPolicy.key(origin: origin, username: username)]?.login.lastUsed = Date() }
    }

    func removeAll(profileID: UUID) async {
        _ = entries.withLock { $0.removeValue(forKey: profileID) }
    }
}

// MARK: - Keychain store (the app)

/// Logins as generic-password items in the user's login keychain (the file-based keychain:
/// `kSecUseDataProtectionKeychain = false`; the data-protection keychain needs a keychain-access-groups
/// entitlement Aere doesn't have). One service per profile, `com.sanskarthapa.Aere-Browser.passwords.<profile>`
/// (Release; the Dev build uses `com.sanskarthapa.Aere-Browser.dev.passwords.<profile>`, `AereBuildIdentity`);
/// the account is "<origin> <user name>"; `kSecAttrGeneric` holds the origin, user name and dates as JSON.
/// Every call runs on a private serial queue, never on the main actor.
///
/// Not exercised by the E2E suite (tests must never touch the real Keychain): kept small on purpose. It refuses
/// to do anything at all when it finds itself under a test host.
nonisolated final class KeychainPasswordStore: PasswordStore, @unchecked Sendable {
    static let servicePrefix = AereBuildIdentity.current.keychainServicePrefix
    private let queue = DispatchQueue(label: "com.sanskarthapa.AereBrowser.keychain", qos: .userInitiated)
    private static let log = Logger(subsystem: "com.sanskarthapa.Aere-Browser", category: "passwords")

    /// The JSON in `kSecAttrGeneric`.
    private struct Meta: Codable {
        var origin: String
        var username: String
        var created: Date
        var modified: Date
        var lastUsed: Date?
    }

    /// False under the XCTest host or `--ui-testing` (the app never builds this store there either).
    static var isAllowed: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
            && !ProcessInfo.processInfo.arguments.contains("--ui-testing")
    }

    static func service(for profileID: UUID) -> String { servicePrefix + profileID.uuidString.lowercased() }

    private func run<T: Sendable>(_ fallback: T, _ body: @escaping @Sendable () -> T) async -> T {
        guard Self.isAllowed else { return fallback }
        return await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: body()) }
        }
    }

    private static func query(_ profileID: UUID, account: String? = nil) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service(for: profileID),
            kSecUseDataProtectionKeychain as String: false,
        ]
        if let account { query[kSecAttrAccount as String] = account }
        return query
    }

    private static func meta(of item: [String: Any]) -> Meta? {
        if let data = item[kSecAttrGeneric as String] as? Data, let meta = try? JSONDecoder().decode(Meta.self, from: data) {
            return meta
        }
        // An item without readable metadata: the account still names it.
        guard let account = item[kSecAttrAccount as String] as? String, let space = account.firstIndex(of: " ") else { return nil }
        let created = item[kSecAttrCreationDate as String] as? Date ?? Date()
        return Meta(origin: String(account[..<space]), username: String(account[account.index(after: space)...]),
                    created: created, modified: item[kSecAttrModificationDate as String] as? Date ?? created, lastUsed: nil)
    }

    private static func attributes(profileID: UUID, account: String) -> [String: Any]? {
        var query = query(profileID, account: account)
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? [String: Any]
    }

    func logins(profileID: UUID) async -> [SavedLogin] {
        await run([]) {
            var query = Self.query(profileID)
            query[kSecMatchLimit as String] = kSecMatchLimitAll
            query[kSecReturnAttributes as String] = true
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            guard status == errSecSuccess, let items = result as? [[String: Any]] else {
                if status != errSecItemNotFound { Self.log.error("Keychain list failed: \(status, privacy: .public)") }
                return []
            }
            return items.compactMap(Self.meta(of:)).map {
                SavedLogin(origin: $0.origin, username: $0.username, created: $0.created, modified: $0.modified,
                           lastUsed: $0.lastUsed)
            }
        }
    }

    func password(profileID: UUID, origin: String, username: String) async -> String? {
        await run(nil) {
            var query = Self.query(profileID, account: PasswordPolicy.key(origin: origin, username: username))
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            query[kSecReturnData as String] = true
            var result: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else {
                return nil
            }
            return String(data: data, encoding: .utf8)
        }
    }

    func save(profileID: UUID, origin: String, username: String, password: String) async -> Bool {
        await run(false) {
            let account = PasswordPolicy.key(origin: origin, username: username)
            let now = Date()
            let existing = Self.attributes(profileID: profileID, account: account).flatMap(Self.meta(of:))
            let meta = Meta(origin: origin, username: username, created: existing?.created ?? now, modified: now, lastUsed: now)
            guard let metaData = try? JSONEncoder().encode(meta) else { return false }
            let secret = Data(password.utf8)
            let status: OSStatus
            if existing != nil {
                status = SecItemUpdate(Self.query(profileID, account: account) as CFDictionary,
                                       [kSecValueData as String: secret, kSecAttrGeneric as String: metaData] as CFDictionary)
            } else {
                var item = Self.query(profileID, account: account)
                item[kSecValueData as String] = secret
                item[kSecAttrGeneric as String] = metaData
                item[kSecAttrLabel as String] = "\(PasswordPolicy.displayHost(ofOrigin: origin)) (Aere)"
                item[kSecAttrDescription as String] = "\(AereBuildIdentity.current.appName) password"
                status = SecItemAdd(item as CFDictionary, nil)
            }
            if status != errSecSuccess { Self.log.error("Keychain save failed: \(status, privacy: .public)") }
            return status == errSecSuccess
        }
    }

    func delete(profileID: UUID, origin: String, username: String) async -> Bool {
        await run(false) {
            SecItemDelete(Self.query(profileID, account: PasswordPolicy.key(origin: origin, username: username)) as CFDictionary)
                == errSecSuccess
        }
    }

    func markUsed(profileID: UUID, origin: String, username: String) async {
        await run(()) {
            let account = PasswordPolicy.key(origin: origin, username: username)
            guard var meta = Self.attributes(profileID: profileID, account: account).flatMap(Self.meta(of:)) else { return }
            meta.lastUsed = Date()
            guard let data = try? JSONEncoder().encode(meta) else { return }
            SecItemUpdate(Self.query(profileID, account: account) as CFDictionary,
                          [kSecAttrGeneric as String: data] as CFDictionary)
        }
    }

    func removeAll(profileID: UUID) async {
        // One item at a time: how many items a SecItemDelete removes differs between keychain kinds.
        for login in await logins(profileID: profileID) {
            _ = await delete(profileID: profileID, origin: login.origin, username: login.username)
        }
    }
}

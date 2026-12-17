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
    /// (Managing things) Deletes the login and answers it with its password, for Undo. nil: it isn't there, or its password
    /// couldn't be read; then nothing was deleted.
    func take(profileID: UUID, origin: String, username: String) async -> RemovedLogin?
    /// Puts a taken login back as it was, dates and all.
    func putBack(_ removed: RemovedLogin, profileID: UUID) async -> LoginPutBackResult
    /// Saves a new login; never replaces one (`.taken`).
    func add(profileID: UUID, origin: String, username: String, password: String) async -> LoginEditResult
    /// Changes a login's site, user name or password (nil: the password stays, and isn't read).
    func edit(profileID: UUID, _ login: SavedLogin, origin: String, username: String, password: String?) async -> LoginEditResult
}

nonisolated enum LoginEditResult: Equatable, Sendable {
    case saved
    /// Another login has that site and user name already; nothing changed.
    case taken
    /// It isn't saved any more.
    case gone
    case failed
}

nonisolated enum LoginPutBackResult: Equatable, Sendable {
    case done
    /// One with its site and user name was saved meanwhile; that one stays.
    case taken
    /// It couldn't be written. The taken login still holds its password, for another try.
    case failed
}

/// A deleted login while its Undo is offered. The one place its password is held: in memory, never on disk, gone with the
/// Undo (`forget`). Prints and mirrors redacted.
nonisolated final class RemovedLogin: @unchecked Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    let login: SavedLogin
    private let held: OSAllocatedUnfairLock<String?>

    init(login: SavedLogin, password: String) {
        self.login = login
        held = OSAllocatedUnfairLock(initialState: password)
    }

    var password: String? { held.withLock { $0 } }
    func forget() { held.withLock { $0 = nil } }

    var description: String { "RemovedLogin(\(login.origin), password: <redacted>)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: ["origin": login.origin, "password": "<redacted>"], displayStyle: .class) }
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
    private let refusing = OSAllocatedUnfairLock(initialState: false)
    /// Tests: every write fails, as with a locked Keychain. Reading goes on.
    var refusesWrites: Bool {
        get { refusing.withLock { $0 } }
        set { refusing.withLock { $0 = newValue } }
    }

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
        guard !refusesWrites else { return false }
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

    func add(profileID: UUID, origin: String, username: String, password: String) async -> LoginEditResult {
        guard !refusesWrites else { return .failed }
        let now = Date(), key = PasswordPolicy.key(origin: origin, username: username)
        return entries.withLock { all in
            guard all[profileID]?[key] == nil else { return .taken }
            all[profileID, default: [:]][key] = Entry(login: SavedLogin(origin: origin, username: username, created: now, modified: now,
                                                                        lastUsed: now), password: password)
            return .saved
        }
    }

    func delete(profileID: UUID, origin: String, username: String) async -> Bool {
        guard !refusesWrites else { return false }
        return entries.withLock { $0[profileID]?.removeValue(forKey: PasswordPolicy.key(origin: origin, username: username)) != nil }
    }

    func markUsed(profileID: UUID, origin: String, username: String) async {
        entries.withLock { $0[profileID]?[PasswordPolicy.key(origin: origin, username: username)]?.login.lastUsed = Date() }
    }

    func removeAll(profileID: UUID) async {
        _ = entries.withLock { $0.removeValue(forKey: profileID) }
    }

    func take(profileID: UUID, origin: String, username: String) async -> RemovedLogin? {
        guard !refusesWrites else { return nil }
        return entries.withLock { $0[profileID]?.removeValue(forKey: PasswordPolicy.key(origin: origin, username: username)) }
            .map { RemovedLogin(login: $0.login, password: $0.password) }
    }

    func putBack(_ removed: RemovedLogin, profileID: UUID) async -> LoginPutBackResult {
        guard !refusesWrites, let password = removed.password else { return .failed }
        return entries.withLock { all in
            guard all[profileID]?[removed.login.id] == nil else { return .taken }
            all[profileID, default: [:]][removed.login.id] = Entry(login: removed.login, password: password)
            return .done
        }
    }

    func edit(profileID: UUID, _ login: SavedLogin, origin: String, username: String, password: String?) async -> LoginEditResult {
        guard !refusesWrites else { return .failed }
        return entries.withLock { all in
            guard var entry = all[profileID]?[login.id] else { return .gone }
            let key = PasswordPolicy.key(origin: origin, username: username)
            guard key == login.id || all[profileID]?[key] == nil else { return .taken }
            entry.login.origin = origin
            entry.login.username = username
            if let password, password != entry.password {
                entry.password = password
                entry.login.modified = Date()
            }
            all[profileID]?[login.id] = nil
            all[profileID]?[key] = entry
            return .saved
        }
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
        !AereBuildIdentity.isTestProcess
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
        await run(nil) { Self.secret(profileID: profileID, account: PasswordPolicy.key(origin: origin, username: username)) }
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
                status = Self.add(meta, secret: password, profileID: profileID)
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

    private static func secret(profileID: UUID, account: String) -> String? {
        var query = query(profileID, account: account)
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func add(_ meta: Meta, secret: String, profileID: UUID) -> OSStatus {
        guard let metaData = try? JSONEncoder().encode(meta) else { return errSecParam }
        var item = query(profileID, account: PasswordPolicy.key(origin: meta.origin, username: meta.username))
        item[kSecValueData as String] = Data(secret.utf8)
        item[kSecAttrGeneric as String] = metaData
        item[kSecAttrLabel as String] = label(origin: meta.origin)
        item[kSecAttrDescription as String] = "\(AereBuildIdentity.current.appName) password"
        return SecItemAdd(item as CFDictionary, nil)
    }

    private static func label(origin: String) -> String { "\(PasswordPolicy.displayHost(ofOrigin: origin)) (Aere)" }

    func take(profileID: UUID, origin: String, username: String) async -> RemovedLogin? {
        await run(nil) {
            let account = PasswordPolicy.key(origin: origin, username: username)
            guard let meta = Self.attributes(profileID: profileID, account: account).flatMap(Self.meta(of:)),
                  let secret = Self.secret(profileID: profileID, account: account) else { return nil }
            let status = SecItemDelete(Self.query(profileID, account: account) as CFDictionary)
            guard status == errSecSuccess else {
                Self.log.error("Keychain delete failed: \(status, privacy: .public)")
                return nil
            }
            return RemovedLogin(login: SavedLogin(origin: meta.origin, username: meta.username, created: meta.created,
                                                  modified: meta.modified, lastUsed: meta.lastUsed), password: secret)
        }
    }

    func putBack(_ removed: RemovedLogin, profileID: UUID) async -> LoginPutBackResult {
        await run(.failed) {
            guard let secret = removed.password else { return .failed }
            let login = removed.login
            let status = Self.add(Meta(origin: login.origin, username: login.username, created: login.created,
                                       modified: login.modified, lastUsed: login.lastUsed), secret: secret, profileID: profileID)
            switch status {
            case errSecSuccess: return .done
            case errSecDuplicateItem: return .taken
            default:
                Self.log.error("Keychain put back failed: \(status, privacy: .public)")
                return .failed
            }
        }
    }

    func add(profileID: UUID, origin: String, username: String, password: String) async -> LoginEditResult {
        await run(.failed) {
            let now = Date()
            switch Self.add(Meta(origin: origin, username: username, created: now, modified: now, lastUsed: now), secret: password, profileID: profileID) {
            case errSecSuccess: return .saved
            case errSecDuplicateItem: return .taken
            case let status:
                Self.log.error("Keychain add failed: \(status, privacy: .public)")
                return .failed
            }
        }
    }

    func edit(profileID: UUID, _ login: SavedLogin, origin: String, username: String, password: String?) async -> LoginEditResult {
        await run(.failed) {
            let account = PasswordPolicy.key(origin: origin, username: username)
            guard var meta = Self.attributes(profileID: profileID, account: login.id).flatMap(Self.meta(of:)) else { return .gone }
            guard account == login.id || Self.attributes(profileID: profileID, account: account) == nil else { return .taken }
            meta.origin = origin
            meta.username = username
            var changes: [String: Any] = [kSecAttrAccount as String: account, kSecAttrLabel as String: Self.label(origin: origin)]
            if let password {
                changes[kSecValueData as String] = Data(password.utf8)
                meta.modified = Date()
            }
            guard let metaData = try? JSONEncoder().encode(meta) else { return .failed }
            changes[kSecAttrGeneric as String] = metaData
            // One update of the item itself: it is never missing, nor there twice.
            let status = SecItemUpdate(Self.query(profileID, account: login.id) as CFDictionary, changes as CFDictionary)
            if status == errSecDuplicateItem { return .taken }
            guard status == errSecSuccess, Self.attributes(profileID: profileID, account: account) != nil else {
                Self.log.error("Keychain edit failed: \(status, privacy: .public)")
                return .failed
            }
            return .saved
        }
    }

    func removeAll(profileID: UUID) async {
        // One item at a time: how many items a SecItemDelete removes differs between keychain kinds.
        for login in await logins(profileID: profileID) {
            _ = await delete(profileID: profileID, origin: login.origin, username: login.username)
        }
    }
}

//
//  AgentCredentialStore.swift
//  AereAgentKit
//
//  (M18 Phase 4) Where API keys and sign-in tokens live. One item per (profile, provider, account): a JSON value
//  {secret, refreshToken?, expiresAt?, scopes, metadata} replaced atomically. `KeychainAgentCredentialStore` is the
//  app's store (copies the shape of the password store: private serial queue, login keychain, one service per
//  profile, never synchronizable, `WhenUnlockedThisDeviceOnly`); `InMemoryAgentCredentialStore` is what tests use.
//
//  Secrets never go to SQLite, logs, accessibility values or snapshots. `accounts(profileID:)` returns metadata only
//  and never touches a secret (so listing never asks the user to confirm anything).
//

import Foundation
import LocalAuthentication
import os
import Security

/// What is stored for one account. `description` is redacted.
nonisolated public struct AgentCredential: Codable, Sendable, Equatable, CustomStringConvertible {
    /// The API key, access token or (local model) empty.
    public var secret: String
    /// Rotating: every refresh returns a new one that replaces this.
    public var refreshToken: String?
    public var expiresAt: Date?
    public var scopes: [String]
    /// Not secret: a hint (last four characters), the base URL of a local model, the user's e-mail, a limit.
    public var metadata: [String: String]

    public init(secret: String, refreshToken: String? = nil, expiresAt: Date? = nil, scopes: [String] = [],
                metadata: [String: String] = [:]) {
        self.secret = secret
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.scopes = scopes
        self.metadata = metadata
    }

    public var description: String { "AgentCredential(redacted)" }
}

/// An account as listed: no secret, no refresh token.
nonisolated public struct AgentAccountInfo: Codable, Sendable, Hashable, Identifiable {
    public var provider: AgentProvider
    public var account: String
    public var expiresAt: Date?
    public var scopes: [String]
    public var metadata: [String: String]
    public var hasRefreshToken: Bool
    public var id: String { provider.rawValue + ":" + account }

    public init(provider: AgentProvider, account: String, expiresAt: Date?, scopes: [String], metadata: [String: String],
                hasRefreshToken: Bool) {
        self.provider = provider
        self.account = account
        self.expiresAt = expiresAt
        self.scopes = scopes
        self.metadata = metadata
        self.hasRefreshToken = hasRefreshToken
    }

    init(provider: AgentProvider, account: String, credential: AgentCredential) {
        self.init(provider: provider, account: account, expiresAt: credential.expiresAt, scopes: credential.scopes,
                  metadata: credential.metadata, hasRefreshToken: credential.refreshToken != nil)
    }
}

/// Asks the user to confirm before a secret is read (Touch ID / the login password in the app, a fake under tests).
nonisolated public protocol AgentSecretAuthorizer: Sendable {
    func authorize(reason: String) async -> Bool
}

/// Who reads a secret can say on screen that the person is being asked: only the authorizer knows whether it really asks.
nonisolated public enum AgentSecretQuestion {
    /// Called with true when the question comes up and with false once it is answered, before the read goes on.
    @TaskLocal public static var isUp: (@Sendable (Bool) async -> Void)?

    public static func ask(_ question: () async -> Bool) async -> Bool {
        await isUp?(true)
        let answer = await question()
        await isUp?(false)
        return answer
    }
}

nonisolated public protocol AgentCredentialStore: AnyObject, Sendable {
    /// The credential, or nil when there is none (or the user declined the confirmation; nothing is asked for an agent's own key,
    /// `AgentAccountCatalog.isAgentSignIn`).
    func credential(provider: AgentProvider, account: String, profileID: UUID) async -> AgentCredential?
    /// Adds the credential or replaces the one that exists, in one step. False if it could not be written.
    @discardableResult
    func save(_ credential: AgentCredential, provider: AgentProvider, account: String, profileID: UUID) async -> Bool
    @discardableResult
    func remove(provider: AgentProvider, account: String, profileID: UUID) async -> Bool
    /// Metadata of every account of the profile (no secrets, no confirmation).
    func accounts(profileID: UUID) async -> [AgentAccountInfo]
    /// Deletes everything of the profile (profile deleted).
    func removeAll(profileID: UUID) async
}

// MARK: - In memory (tests)

nonisolated public final class InMemoryAgentCredentialStore: AgentCredentialStore, @unchecked Sendable {
    private struct Key: Hashable { var profileID: UUID; var provider: AgentProvider; var account: String }
    private let items = OSAllocatedUnfairLock<[Key: AgentCredential]>(initialState: [:])
    private let authorizer: (any AgentSecretAuthorizer)?
    /// Counts of secret reads that were asked for (tests: a refresh reads once, listing never).
    public let secretReads = OSAllocatedUnfairLock<Int>(initialState: 0)

    public init(authorizer: (any AgentSecretAuthorizer)? = nil) { self.authorizer = authorizer }

    public func credential(provider: AgentProvider, account: String, profileID: UUID) async -> AgentCredential? {
        if let authorizer, !AgentAccountCatalog.isAgentSignIn(account),
           !(await authorizer.authorize(reason: "use your \(provider.displayName) sign-in")) { return nil }
        secretReads.withLock { $0 += 1 }
        return items.withLock { $0[Key(profileID: profileID, provider: provider, account: account)] }
    }

    public func save(_ credential: AgentCredential, provider: AgentProvider, account: String, profileID: UUID) async -> Bool {
        items.withLock { $0[Key(profileID: profileID, provider: provider, account: account)] = credential }
        return true
    }

    public func remove(provider: AgentProvider, account: String, profileID: UUID) async -> Bool {
        items.withLock { $0.removeValue(forKey: Key(profileID: profileID, provider: provider, account: account)) != nil }
    }

    public func accounts(profileID: UUID) async -> [AgentAccountInfo] {
        items.withLock { all in
            all.filter { $0.key.profileID == profileID }
                .map { AgentAccountInfo(provider: $0.key.provider, account: $0.key.account, credential: $0.value) }
                .sorted { $0.id < $1.id }
        }
    }

    public func removeAll(profileID: UUID) async {
        items.withLock { all in
            for key in all.keys where key.profileID == profileID { all[key] = nil }
        }
    }
}

// MARK: - Keychain (the app)

/// Generic-password items in the user's login keychain (file-based keychain, as the password store: the
/// data-protection keychain needs an entitlement Aere doesn't have). Service = `servicePrefix` + profile id
/// (lower-cased), account = `<provider>:<account>`, value = the credential's JSON, `kSecAttrGeneric` = the listing
/// metadata as JSON (so `accounts` never reads a secret). Every call runs on a private serial queue.
///
/// Not exercised by the E2E suite: it refuses to do anything under the XCTest host or `--ui-testing`.
nonisolated public final class KeychainAgentCredentialStore: AgentCredentialStore, @unchecked Sendable {
    private let servicePrefix: String
    private let authorizer: (any AgentSecretAuthorizer)?
    private let queue = DispatchQueue(label: "com.sanskarthapa.AereBrowser.agent-keychain", qos: .userInitiated)
    private static let log = Logger(subsystem: "com.sanskarthapa.Aere-Browser", category: "agent-credentials")

    /// `servicePrefix`: `AereBuildIdentity.current.agentKeychainServicePrefix`. `authorizer`: asked before a secret is read.
    public init(servicePrefix: String, authorizer: (any AgentSecretAuthorizer)? = LocalAuthenticationAuthorizer()) {
        self.servicePrefix = servicePrefix
        self.authorizer = authorizer
    }

    /// False under the XCTest host or `--ui-testing` (tests must never touch the real Keychain). (SEC-S1) Test mode
    /// exists only in the Dev build: the Release app keeps its Keychain whatever it is launched with.
    public static var isAllowed: Bool {
        let info = ProcessInfo.processInfo
        let underTest = info.environment["XCTestConfigurationFilePath"] != nil || info.arguments.contains("--ui-testing")
        return !(underTest && isDevBuild)
    }

    /// Mirrors `AereBuildIdentity.isDev` (AgentKit can't see it): the Info.plist's `AereBuildFlavor`, else anything
    /// but the Release bundle id counts as Dev.
    private static var isDevBuild: Bool {
        let bundle = Bundle.main
        switch (bundle.infoDictionary?["AereBuildFlavor"] as? String)?.lowercased() {
        case "dev": return true
        case "release": return false
        default: return bundle.bundleIdentifier != "com.sanskarthapa.Aere-Browser"
        }
    }

    public func service(for profileID: UUID) -> String { servicePrefix + profileID.uuidString.lowercased() }

    private func run<T: Sendable>(_ fallback: T, _ body: @escaping @Sendable () -> T) async -> T {
        guard Self.isAllowed else { return fallback }
        return await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: body()) }
        }
    }

    private func query(_ profileID: UUID, accountName: String? = nil) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service(for: profileID),
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            kSecUseDataProtectionKeychain as String: false,
        ]
        if let accountName { query[kSecAttrAccount as String] = accountName }
        return query
    }

    private static func accountName(_ provider: AgentProvider, _ account: String) -> String { provider.rawValue + ":" + account }

    private static func info(of item: [String: Any]) -> AgentAccountInfo? {
        if let data = item[kSecAttrGeneric as String] as? Data, let info = try? decoder.decode(AgentAccountInfo.self, from: data) {
            return info
        }
        guard let name = item[kSecAttrAccount as String] as? String, let colon = name.firstIndex(of: ":"),
              let provider = AgentProvider(rawValue: String(name[..<colon])) else { return nil }
        return AgentAccountInfo(provider: provider, account: String(name[name.index(after: colon)...]), expiresAt: nil,
                                scopes: [], metadata: [:], hasRefreshToken: false)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()
    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()

    public func credential(provider: AgentProvider, account: String, profileID: UUID) async -> AgentCredential? {
        guard Self.isAllowed else { return nil }
        if let authorizer, !AgentAccountCatalog.isAgentSignIn(account),
           !(await authorizer.authorize(reason: "use your \(provider.displayName) sign-in")) { return nil }
        var query = query(profileID, accountName: Self.accountName(provider, account))
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true
        let readQuery = query
        return await run(nil) {
            var result: CFTypeRef?
            guard SecItemCopyMatching(readQuery as CFDictionary, &result) == errSecSuccess, let data = result as? Data else {
                return nil
            }
            return try? Self.decoder.decode(AgentCredential.self, from: data)
        }
    }

    public func save(_ credential: AgentCredential, provider: AgentProvider, account: String, profileID: UUID) async -> Bool {
        guard let value = try? Self.encoder.encode(credential),
              let listing = try? Self.encoder.encode(AgentAccountInfo(provider: provider, account: account, credential: credential))
        else { return false }
        let name = Self.accountName(provider, account)
        let base = query(profileID, accountName: name)
        let service = service(for: profileID)
        return await run(false) {
            // One SecItemUpdate replaces the value and its listing together; add only when nothing exists.
            var status = SecItemUpdate(base as CFDictionary,
                                       [kSecValueData as String: value, kSecAttrGeneric as String: listing] as CFDictionary)
            if status == errSecItemNotFound {
                var item = base
                item[kSecValueData as String] = value
                item[kSecAttrGeneric as String] = listing
                item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                item[kSecAttrLabel as String] = "\(provider.displayName) (Aere)"
                status = SecItemAdd(item as CFDictionary, nil)
            }
            if status != errSecSuccess { Self.log.error("Agent credential save failed: \(status, privacy: .public) (\(service, privacy: .private))") }
            return status == errSecSuccess
        }
    }

    public func remove(provider: AgentProvider, account: String, profileID: UUID) async -> Bool {
        let base = query(profileID, accountName: Self.accountName(provider, account))
        return await run(false) { SecItemDelete(base as CFDictionary) == errSecSuccess }
    }

    public func accounts(profileID: UUID) async -> [AgentAccountInfo] {
        var query = query(profileID)
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        query[kSecReturnAttributes as String] = true
        let listQuery = query
        return await run([]) {
            var result: CFTypeRef?
            guard SecItemCopyMatching(listQuery as CFDictionary, &result) == errSecSuccess,
                  let items = result as? [[String: Any]] else { return [] }
            return items.compactMap(Self.info(of:)).sorted { $0.id < $1.id }
        }
    }

    public func removeAll(profileID: UUID) async {
        // One item at a time: how many items a SecItemDelete removes differs between keychain kinds.
        for info in await accounts(profileID: profileID) {
            _ = await remove(provider: info.provider, account: info.account, profileID: profileID)
        }
    }
}

// MARK: - Confirmation

/// `LAContext` with `.deviceOwnerAuthentication` (Touch ID, Apple Watch or the login password). One confirmation
/// covers the next five minutes, so a refresh loop doesn't ask again and again. Not exercised by the suite.
nonisolated public final class LocalAuthenticationAuthorizer: AgentSecretAuthorizer, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<Date?>(initialState: nil)
    public let reuseSeconds: TimeInterval

    public init(reuseSeconds: TimeInterval = 300) { self.reuseSeconds = reuseSeconds }

    public func authorize(reason: String) async -> Bool {
        if let last = lock.withLock({ $0 }), Date().timeIntervalSince(last) < reuseSeconds { return true }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return false }
        // macOS writes "Aere is trying to" before it and a full stop after it.
        let ok = await AgentSecretQuestion.ask { (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false }
        if ok { lock.withLock { $0 = Date() } }
        return ok
    }
}

// MARK: - Deleted profiles

/// Wraps a store so that a profile that was marked removed (`markRemoved`, i.e. the profile was deleted) can't get
/// accounts back: a sign-in or token refresh that was still in flight when the profile went away would otherwise save
/// its result afterwards and leave an orphan item nobody can see or remove. Profile ids are never reused.
nonisolated public final class TombstoningAgentCredentialStore: AgentCredentialStore, @unchecked Sendable {
    public let base: any AgentCredentialStore
    private let removed = OSAllocatedUnfairLock<Set<UUID>>(initialState: [])

    public init(_ base: any AgentCredentialStore) { self.base = base }

    /// The profile is gone for good: from now on nothing is saved for it. Call before `removeAll`.
    public func markRemoved(profileID: UUID) { removed.withLock { _ = $0.insert(profileID) } }

    public func isRemoved(profileID: UUID) -> Bool { removed.withLock { $0.contains(profileID) } }

    public func credential(provider: AgentProvider, account: String, profileID: UUID) async -> AgentCredential? {
        await base.credential(provider: provider, account: account, profileID: profileID)
    }

    public func save(_ credential: AgentCredential, provider: AgentProvider, account: String, profileID: UUID) async -> Bool {
        guard !isRemoved(profileID: profileID) else { return false }
        let saved = await base.save(credential, provider: provider, account: account, profileID: profileID)
        // The profile may have been removed while the write was running: take the item back out.
        if saved, isRemoved(profileID: profileID) {
            _ = await base.remove(provider: provider, account: account, profileID: profileID)
            return false
        }
        return saved
    }

    public func remove(provider: AgentProvider, account: String, profileID: UUID) async -> Bool {
        await base.remove(provider: provider, account: account, profileID: profileID)
    }

    public func accounts(profileID: UUID) async -> [AgentAccountInfo] { await base.accounts(profileID: profileID) }

    public func removeAll(profileID: UUID) async { await base.removeAll(profileID: profileID) }
}

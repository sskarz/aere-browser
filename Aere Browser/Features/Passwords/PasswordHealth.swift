//
//  PasswordHealth.swift
//  Aere Browser
//
//  (Security round 2026-12-10) Compromised, reused and weak passwords (Safari's / Chrome's Password Checkup).
//
//  • Compromised: Have I Been Pwned's Pwned Passwords range API (k-anonymity). For each saved password Aere computes
//    the SHA-1 locally, sends only the first 5 hex characters (`GET <base>/range/ABCDE`, header `Add-Padding: true`)
//    and looks for the other 35 in the answer itself; the password and its full hash never leave the process and are
//    never logged. Prefixes are asked once each, at most 3 at a time, through an ephemeral session (no cookies, cache
//    or credentials, no redirects, 10 s, ≤ 1 MiB per answer). Any failure (no network, non-200, a body that isn't a
//    range list) fails the whole check: a clear message, nothing marked.
//  • Reused: the same password saved for two or more different sites (`Workspace.site(ofHost:)`, so two user names on
//    one site, or two ports of one host, are not reuse; Safari's rule). Computed locally whenever the card loads.
//  • Weak: `PasswordStrengthRules.isWeak` (shorter than 8, a common password, one character class under 12, one
//    repeated character, a straight run like "abcdefgh" / "12345678" or a keyboard row). Local, like reused.
//
//  What is kept: the compromised flags as keyed HMAC-SHA256 marks in the launch's defaults
//  (`aere.passwords.compromised.<profile>`: `v2.<hex>` HMAC of "<profile>\n<origin> <user name>" under a random 256-bit
//  key stored in the login keychain → the login's `modified` time when it was checked), so they survive a relaunch
//  without exposing which logins are saved or compromised to offline guessing against the defaults plist. Legacy
//  unsalted marks are migrated on first report/edit and removed from defaults. Under tests an in-memory per-storage key
//  is used and the real Keychain is never touched. A flag whose login changed since is ignored (the marker clears) and
//  that login is re-checked quietly when checking is on. The last background run is
//  `aere.passwords.lastCompromisedCheck`. Never the password, never its hash, never the HMAC key.
//
//  When: on demand (the Passwords card's "Check Passwords", `aere.passwordsCheckButton`) and at most weekly in the
//  background (`PasswordHealthScheduler`: on AC power, with `aere.passwords.checkCompromised` on (default), never under the
//  XCTest host unless a test opts in). Never in incognito.
//

import CryptoKit
import Foundation
import os
import Security
import AppKit

// MARK: - Issues

nonisolated enum PasswordHealthIssue: String, Sendable, CaseIterable, Comparable {
    case compromised, reused, weak

    var title: String {
        switch self {
        case .compromised: "Compromised"
        case .reused: "Reused"
        case .weak: "Weak"
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }
}

// MARK: - Weak and reused (local)

nonisolated enum PasswordStrengthRules {
    static let minimumLength = 8
    /// Under this length a password made of one character class (only digits, only lower- or upper-case letters) is weak.
    static let singleClassLength = 12

    /// The most common passwords of public breach lists (lower-cased), checked case-insensitively.
    static let common: Set<String> = [
        "password", "password1", "password12", "password123", "passw0rd", "p@ssw0rd", "p@ssword", "123456", "1234567",
        "12345678", "123456789", "1234567890", "qwerty", "qwerty123", "qwertyuiop", "abc123", "111111", "123123",
        "letmein", "welcome", "welcome1", "monkey", "dragon", "football", "baseball", "iloveyou", "admin", "admin123",
        "login", "princess", "sunshine", "master", "shadow", "superman", "trustno1", "starwars", "whatever", "freedom",
        "hello123", "charlie", "donald", "michael", "jennifer", "jordan23", "hunter2", "zaq12wsx", "1q2w3e4r",
        "1qaz2wsx", "qazwsx", "asdfgh", "asdfghjkl", "zxcvbnm", "secret", "changeme", "default", "access", "computer",
        "internet", "mustang", "batman", "pokemon", "summer2024", "winter2024", "spring2024", "autumn2024", "summer2025",
        "iloveyou1", "princess1", "000000", "654321", "987654321", "666666", "121212", "112233", "aa123456",
    ]

    static let keyboardRows = ["qwertyuiop", "asdfghjkl", "zxcvbnm", "1234567890", "azertyuiop", "qwertzuiop"]

    static func isWeak(_ password: String) -> Bool {
        let characters = Array(password)
        if characters.count < minimumLength { return true }
        let lower = password.lowercased()
        if common.contains(lower) { return true }
        let classes = [
            characters.contains { $0.isNumber },
            characters.contains { $0.isLowercase },
            characters.contains { $0.isUppercase },
            characters.contains { !$0.isLetter && !$0.isNumber },
        ].filter { $0 }.count
        if classes <= 1, characters.count < singleClassLength { return true }
        if Set(characters).count <= 2 { return true }
        if isStraightRun(Array(lower.unicodeScalars).map(\.value)) { return true }
        if keyboardRows.contains(where: { $0.contains(lower) || String($0.reversed()).contains(lower) }) { return true }
        return false
    }

    /// Every step +1 (or every step −1): "abcdefgh", "87654321".
    private static func isStraightRun(_ values: [UInt32]) -> Bool {
        guard values.count >= 2 else { return false }
        let steps = zip(values.dropFirst(), values).map { Int64($0) - Int64($1) }
        return steps.allSatisfy { $0 == 1 } || steps.allSatisfy { $0 == -1 }
    }

    /// The site a login belongs to for reuse: the registrable domain of its host (ports ignored).
    static func site(ofOrigin origin: String) -> String {
        guard let host = PasswordPolicy.host(ofOrigin: origin) else { return origin }
        return Workspace.site(ofHost: host)
    }

    /// Ids of logins whose password is also saved for another site.
    static func reusedIDs(_ entries: [(id: String, origin: String, password: String)]) -> Set<String> {
        var sitesByPassword: [String: Set<String>] = [:]
        for entry in entries { sitesByPassword[entry.password, default: []].insert(site(ofOrigin: entry.origin)) }
        return Set(entries.filter { (sitesByPassword[$0.password]?.count ?? 0) > 1 }.map(\.id))
    }
}

// MARK: - Pwned Passwords (k-anonymity range API)

nonisolated enum PwnedPasswordsError: Error, Equatable, Sendable {
    case offline
    case timedOut
    case httpStatus(Int)
    case badAnswer
    case unavailableUnderTests
    case other(String)

    var message: String {
        switch self {
        case .offline: "you seem to be offline"
        case .timedOut: "the check timed out"
        case let .httpStatus(code): "the service answered \(code)"
        case .badAnswer: "the service's answer wasn't readable"
        case .unavailableUnderTests: "the service isn't reachable from tests"
        case let .other(reason): reason
        }
    }
}

/// SHA-1 of a password as Pwned Passwords spells it: 40 upper-case hex characters, split 5 + 35.
nonisolated struct PwnedHash: Hashable, Sendable {
    let prefix: String
    let suffix: String

    init(password: String) {
        let digest = Insecure.SHA1.hash(data: Data(password.utf8))
        let hex = digest.map { String(format: "%02X", $0) }.joined()
        prefix = String(hex.prefix(5))
        suffix = String(hex.dropFirst(5))
    }
}

nonisolated enum PwnedPasswords {
    static let realBase = URL(string: "https://api.pwnedpasswords.com")!
    static let timeout: TimeInterval = 10
    static let maxConcurrent = 3
    static let maxAnswerBytes = 1 << 20
    private static let override = OSAllocatedUnfairLock<URL?>(initialState: nil)
    /// Range requests sent (tests count them).
    private static let sent = OSAllocatedUnfairLock<Int>(initialState: 0)

    static var isTestHost: Bool {
        AereBuildIdentity.isTestProcess
    }

    /// Points the checks at a fixture server (`<base>/range/<prefix>`); nil = the real service. Honoured only under the
    /// XCTest host / `--ui-testing`.
    static func setBaseForTests(_ url: URL?) {
        guard isTestHost else { return }
        override.withLock { $0 = url }
    }

    /// Where checks go, or nil when they must not run: under tests only the fixture base, or the real service when the
    /// opt-in real-site run asked for it (`AERE_REAL_SITES=1`).
    static var base: URL? {
        if let url = override.withLock({ $0 }) { return url }
        if isTestHost, ProcessInfo.processInfo.environment["AERE_REAL_SITES"] != "1" { return nil }
        return realBase
    }

    static var requestsSent: Int { sent.withLock { $0 } }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.statelessEphemeral()
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration, delegate: PwnedPasswordsNoRedirects(), delegateQueue: nil)
    }

    /// Parses a range answer: `SUFFIX:COUNT` lines (CRLF or LF). Padding lines have count 0 and are not breached.
    /// Nil if any line isn't of that shape.
    static func parse(_ data: Data) -> Set<String>? {
        guard var text = String(data: data, encoding: .utf8) else { return nil }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() } // a UTF-8 byte order mark
        var breached = Set<String>()
        var lines = 0
        for raw in text.split(whereSeparator: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, parts[0].count == 35, parts[0].allSatisfy({ $0.isASCII && $0.isHexDigit }),
                  let count = Int(parts[1].trimmingCharacters(in: .whitespaces)), count >= 0 else { return nil }
            lines += 1
            if count > 0 { breached.insert(parts[0].uppercased()) }
        }
        return lines > 0 ? breached : nil
    }

    /// The breached suffixes of every prefix. Throws on the first failure (the whole check fails).
    static func breachedSuffixes(prefixes: Set<String>) async throws -> [String: Set<String>] {
        guard let base else { throw PwnedPasswordsError.unavailableUnderTests }
        let session = makeSession()
        defer { session.finishTasksAndInvalidate() }
        return try await withThrowingTaskGroup(of: (String, Set<String>).self) { group in
            var results: [String: Set<String>] = [:]
            var iterator = prefixes.sorted().makeIterator()
            var started = 0
            while started < maxConcurrent, let prefix = iterator.next() {
                group.addTask { (prefix, try await fetch(prefix: prefix, base: base, session: session)) }
                started += 1
            }
            while let (prefix, suffixes) = try await group.next() {
                results[prefix] = suffixes
                if let next = iterator.next() {
                    group.addTask { (next, try await fetch(prefix: next, base: base, session: session)) }
                }
            }
            return results
        }
    }

    private static func fetch(prefix: String, base: URL, session: URLSession) async throws -> Set<String> {
        var request = URLRequest(url: base.appending(path: "range").appending(path: prefix))
        request.httpMethod = "GET"
        request.setValue("true", forHTTPHeaderField: "Add-Padding")
        request.httpShouldHandleCookies = false
        request.timeoutInterval = timeout
        sent.withLock { $0 += 1 }
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
                 .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff:
                throw PwnedPasswordsError.offline
            case .timedOut: throw PwnedPasswordsError.timedOut
            default: throw PwnedPasswordsError.other("the service couldn't be reached")
            }
        }
        guard let http = response as? HTTPURLResponse else { throw PwnedPasswordsError.badAnswer }
        guard http.statusCode == 200 else { throw PwnedPasswordsError.httpStatus(http.statusCode) }
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxAnswerBytes { throw PwnedPasswordsError.badAnswer }
            }
        } catch let error as PwnedPasswordsError {
            throw error
        } catch let error as URLError where error.code == .timedOut {
            throw PwnedPasswordsError.timedOut
        } catch {
            throw PwnedPasswordsError.other("the answer was cut off")
        }
        guard let suffixes = parse(data) else { throw PwnedPasswordsError.badAnswer }
        return suffixes
    }
}

// MARK: - Report shown by the card

nonisolated struct PasswordHealthReport: Sendable, Equatable {
    /// Login id → its issues, sorted (compromised, reused, weak). Logins without issues are absent.
    var issues: [String: [PasswordHealthIssue]] = [:]
    var lastCheck: Date?
    var lastError: String?
    var isChecking = false

    func count(_ issue: PasswordHealthIssue) -> Int { issues.values.filter { $0.contains(issue) }.count }

    var summary: String {
        if isChecking { return "Checking for compromised passwords…" }
        let parts = PasswordHealthIssue.allCases.compactMap { issue -> String? in
            let n = count(issue)
            return n > 0 ? "\(n) \(issue.title.lowercased())" : nil
        }
        let joined = parts.joined(separator: ", ")
        let found = parts.isEmpty ? "No problems found." : joined.prefix(1).uppercased() + joined.dropFirst() + "."
        if let lastError { return "Couldn't check for compromised passwords: \(lastError). Nothing was marked compromised. \(found)" }
        guard let lastCheck else { return "Not checked for compromised passwords yet. \(found)" }
        let when = Calendar.current.isDateInToday(lastCheck) ? "today"
            : lastCheck.formatted(date: .abbreviated, time: .omitted)
        return "Checked \(when). \(found)"
    }
}

// MARK: - Keychain HMAC key for health marks

/// Random 256-bit HMAC key used to key `PasswordManager.healthMark` so user defaults cannot be probed offline with
/// candidate `<origin> <username>` guesses. Stored in the login keychain (`kSecUseDataProtectionKeychain = false`,
/// matching `KeychainPasswordStore`) under `<keychainServicePrefix>health-mark` / account `hmac-key`.
/// Never touches the real Keychain under tests (`KeychainPasswordStore.isAllowed`); never logs or prints key bytes.
nonisolated enum PasswordHealthKey {
    static let service = AereBuildIdentity.current.keychainServicePrefix + "health-mark"
    static let account = "hmac-key"
    static let keyByteCount = 32

    private static let queue = DispatchQueue(label: "com.sanskarthapa.AereBrowser.healthKey", qos: .userInitiated)
    private static let log = Logger(subsystem: "com.sanskarthapa.Aere-Browser", category: "passwords")

    private struct State: Sendable {
        var cachedKey: SymmetricKey?
        var loadAttempted = false
        /// Test-only: per-storageID in-memory keys so relaunches in the same test host keep their key while isolated
        /// storageIDs do not share one.
        var testKeys: [String: SymmetricKey] = [:]
        var testKeyOverride: SymmetricKey?
        var testUnavailable = false
        /// Test-only: exercises `ensureLoaded(retryIfFailed:)` and non-blocking `currentKey()` off the main actor.
        var testLoader: (@Sendable () -> SymmetricKey?)?
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    private static var isTestHost: Bool { AereBuildIdentity.isTestProcess }

    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: false,
        ]
    }

    /// Loads the Keychain key off the main actor (once per launch unless `retryIfFailed` is true after an earlier
    /// failure). Never runs on the main actor. Under tests, returns immediately unless `setLoaderForTests(_:)` is set.
    static func ensureLoaded(retryIfFailed: Bool = false) async {
        let testLoader = isTestHost ? state.withLock({ $0.testLoader }) : nil
        guard KeychainPasswordStore.isAllowed || testLoader != nil else { return }
        let shouldLoad = state.withLock { s in
            if s.cachedKey != nil { return false }
            return !s.loadAttempted || retryIfFailed
        }
        guard shouldLoad else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                defer { continuation.resume() }
                let stillNeedsLoad = state.withLock { s in
                    if s.cachedKey != nil { return false }
                    return !s.loadAttempted || retryIfFailed
                }
                guard stillNeedsLoad else { return }
                if let testLoader {
                    let loaded = testLoader()
                    state.withLock {
                        $0.loadAttempted = true
                        if let loaded { $0.cachedKey = loaded }
                    }
                } else {
                    _ = loadOrCreateFromKeychain()
                }
            }
        }
    }

    /// Returns the cached HMAC key without blocking (never calls `queue.sync` or hits the Keychain directly).
    /// Call `await ensureLoaded()` first off the main actor. Returns nil when unavailable (fail closed: callers never
    /// fall back to an unsalted hash). Under tests without a custom loader, returns an in-memory random key scoped to
    /// `AereLaunchOptions.current.storageID`.
    static func currentKey() -> SymmetricKey? {
        if !KeychainPasswordStore.isAllowed {
            let storageID = AereLaunchOptions.current.storageID
            return state.withLock { s in
                if s.testUnavailable { return nil }
                if s.testLoader != nil { return s.cachedKey }
                if let override = s.testKeyOverride { return override }
                if let existing = s.testKeys[storageID] { return existing }
                let generated = SymmetricKey(size: .bits256)
                s.testKeys[storageID] = generated
                return generated
            }
        }
        return state.withLock { $0.cachedKey }
    }

    private static func loadOrCreateFromKeychain() -> SymmetricKey? {
        guard KeychainPasswordStore.isAllowed else { return nil }
        if let cached = state.withLock({ $0.cachedKey }) { return cached }

        var readQuery = query
        readQuery[kSecMatchLimit as String] = kSecMatchLimitOne
        readQuery[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(readQuery as CFDictionary, &result)
        if status == errSecSuccess {
            guard let data = result as? Data, data.count == keyByteCount else {
                log.error("Keychain health key has unexpected format")
                state.withLock { $0.loadAttempted = true }
                return nil
            }
            let key = SymmetricKey(data: data)
            state.withLock {
                $0.cachedKey = key
                $0.loadAttempted = true
            }
            return key
        }
        guard status == errSecItemNotFound else {
            log.error("Keychain health key read failed: \(status, privacy: .public)")
            state.withLock { $0.loadAttempted = true }
            return nil
        }

        let created = SymmetricKey(size: .bits256)
        let keyData = created.withUnsafeBytes { Data($0) }
        var item = query
        item[kSecValueData as String] = keyData
        item[kSecAttrLabel as String] = "\(AereBuildIdentity.current.appName) password health key"
        item[kSecAttrDescription as String] = "\(AereBuildIdentity.current.appName) password health HMAC key"
        let addStatus = SecItemAdd(item as CFDictionary, nil)
        if addStatus == errSecSuccess {
            state.withLock {
                $0.cachedKey = created
                $0.loadAttempted = true
            }
            return created
        }
        if addStatus == errSecDuplicateItem {
            // Concurrent first-time creation: re-read once.
            var retryResult: CFTypeRef?
            let retryStatus = SecItemCopyMatching(readQuery as CFDictionary, &retryResult)
            if retryStatus == errSecSuccess, let data = retryResult as? Data, data.count == keyByteCount {
                let key = SymmetricKey(data: data)
                state.withLock {
                    $0.cachedKey = key
                    $0.loadAttempted = true
                }
                return key
            }
            log.error("Keychain health key re-read failed: \(retryStatus, privacy: .public)")
        } else {
            log.error("Keychain health key save failed: \(addStatus, privacy: .public)")
        }
        state.withLock { $0.loadAttempted = true }
        return nil
    }

    // MARK: Test seams (no-op outside test processes)

    static func setKeyForTests(_ key: SymmetricKey?) {
        guard isTestHost else { return }
        state.withLock { $0.testKeyOverride = key }
    }

    static func setUnavailableForTests(_ unavailable: Bool) {
        guard isTestHost else { return }
        state.withLock { $0.testUnavailable = unavailable }
    }

    static func setLoaderForTests(_ loader: (@Sendable () -> SymmetricKey?)?) {
        guard isTestHost else { return }
        state.withLock {
            $0.testLoader = loader
            $0.cachedKey = nil
            $0.loadAttempted = false
        }
    }

    static func discard(storageID: String) {
        guard isTestHost else { return }
        _ = state.withLock { $0.testKeys.removeValue(forKey: storageID) }
    }

    static func resetForTests() {
        guard isTestHost else { return }
        state.withLock {
            $0.testKeyOverride = nil
            $0.testUnavailable = false
            $0.testLoader = nil
            $0.cachedKey = nil
            $0.loadAttempted = false
        }
    }
}

// MARK: - The manager's side

/// Per-profile health state held by the `PasswordManager` (memory; compromised flags also as marks in defaults).
@MainActor
final class PasswordHealthState {
    struct Profile {
        var lastCheck: Date?
        var lastError: String?
        var isChecking = false
        /// A quiet re-check of changed logins is running.
        var recheckRunning = false
        /// Logins re-checked this session: id → the `modified` time that was checked (not re-checked again).
        var rechecked: [String: Date] = [:]
    }

    var profiles: [UUID: Profile] = [:]
    /// Completed checks (tests wait on it) and how many logins each looked at.
    var completedChecks = 0
    var lastCheckedCount = 0
}

extension AereSettings {
    static let passwordsCheckCompromisedKey = "aere.passwords.checkCompromised"
    static let passwordsLastCompromisedCheckKey = "aere.passwords.lastCompromisedCheck"
    static let passwordsLastCompromisedAttemptKey = "aere.passwords.lastCompromisedAttempt"
    static let passwordsCompromisedPrefix = "aere.passwords.compromised."

    /// Check saved passwords against known breaches in the background (weekly, on AC power). Default on.
    var passwordsCheckCompromised: Bool {
        get { defaults.object(forKey: Self.passwordsCheckCompromisedKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Self.passwordsCheckCompromisedKey) }
    }

    var passwordsLastCompromisedCheck: Date? {
        get { (defaults.object(forKey: Self.passwordsLastCompromisedCheckKey) as? Double).map(Date.init(timeIntervalSince1970:)) }
        set { defaults.set(newValue?.timeIntervalSince1970, forKey: Self.passwordsLastCompromisedCheckKey) }
    }

    var passwordsLastCompromisedAttempt: Date? {
        get { (defaults.object(forKey: Self.passwordsLastCompromisedAttemptKey) as? Double).map(Date.init(timeIntervalSince1970:)) }
        set { defaults.set(newValue?.timeIntervalSince1970, forKey: Self.passwordsLastCompromisedAttemptKey) }
    }

    /// The compromised marks of a profile: mark → the login's `modified` time when it was found compromised.
    func passwordCompromisedMarks(profileID: UUID) -> [String: Double] {
        defaults.dictionary(forKey: Self.passwordsCompromisedPrefix + profileID.uuidString.lowercased()) as? [String: Double] ?? [:]
    }

    func setPasswordCompromisedMarks(_ marks: [String: Double], profileID: UUID) {
        let key = Self.passwordsCompromisedPrefix + profileID.uuidString.lowercased()
        if marks.isEmpty { defaults.removeObject(forKey: key) } else { defaults.set(marks, forKey: key) }
    }

    /// When each profile last finished a check (not secret; shown in the card's summary).
    func passwordLastCheck(profileID: UUID) -> Date? {
        (defaults.object(forKey: Self.passwordsCompromisedPrefix + "checked." + profileID.uuidString.lowercased()) as? Double)
            .map(Date.init(timeIntervalSince1970:))
    }

    func setPasswordLastCheck(_ date: Date?, profileID: UUID) {
        defaults.set(date?.timeIntervalSince1970, forKey: Self.passwordsCompromisedPrefix + "checked." + profileID.uuidString.lowercased())
    }
}

extension PasswordManager {
    static let healthDidChangeNotification = Notification.Name("AerePasswordHealthDidChange")
    nonisolated static let healthMarkPrefix = "v2."

    /// A keyed HMAC-SHA256 mark for a login (scoped to `profileID`), prefixed with `v2.`. Nil when the Keychain key
    /// cannot be loaded (fail closed: never falls back to an unsalted hash).
    nonisolated static func healthMark(of login: SavedLogin, profileID: UUID, key: SymmetricKey? = PasswordHealthKey.currentKey()) -> String? {
        healthMark(ofID: login.id, profileID: profileID, key: key)
    }

    nonisolated static func healthMark(ofID id: String, profileID: UUID, key: SymmetricKey? = PasswordHealthKey.currentKey()) -> String? {
        guard let key else { return nil }
        let input = "\(profileID.uuidString.lowercased())\n\(id)"
        let mac = HMAC<SHA256>.authenticationCode(for: Data(input.utf8), using: key)
        return healthMarkPrefix + mac.map { String(format: "%02x", $0) }.joined()
    }

    /// Previous unsalted mark format (read-only, solely for migrating or cleaning up pre-HMAC entries in defaults).
    nonisolated static func legacyHealthMark(ofID id: String) -> String {
        SHA256.hash(data: Data(id.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func isCurrentHealthMark(_ mark: String) -> Bool {
        mark.hasPrefix(healthMarkPrefix)
    }

    /// Migrates any legacy unsalted marks matching `logins` to HMAC marks and drops all legacy keys from `marks`.
    /// Returns `(cleanedMarks, didChange)`. If `key` is nil, leaves `marks` untouched so nothing is lost on transient
    /// Keychain lock.
    nonisolated static func migrateLegacyMarks(_ marks: [String: Double], for logins: [SavedLogin], profileID: UUID,
                                               key: SymmetricKey?) -> ([String: Double], Bool) {
        let hasLegacy = marks.keys.contains { !isCurrentHealthMark($0) }
        guard hasLegacy, let key else { return (marks, false) }
        var cleaned = marks.filter { isCurrentHealthMark($0.key) }
        for login in logins {
            let legacy = legacyHealthMark(ofID: login.id)
            if let timestamp = marks[legacy], abs(timestamp - login.modified.timeIntervalSince1970) < 0.001,
               let newMark = healthMark(of: login, profileID: profileID, key: key) {
                cleaned[newMark] = timestamp
            }
        }
        return (cleaned, true)
    }

    /// (Managing things) A login got another site or user name and kept its password: what is known about the password goes along.
    func moveHealthMark(from old: String, to new: String, profileID: UUID) async {
        guard old != new else { return }
        await PasswordHealthKey.ensureLoaded()
        var marks = AereSettings.shared.passwordCompromisedMarks(profileID: profileID)
        var changed = false
        let key = PasswordHealthKey.currentKey()
        if let oldMark = Self.healthMark(ofID: old, profileID: profileID, key: key),
           let newMark = Self.healthMark(ofID: new, profileID: profileID, key: key) {
            if let timestamp = marks.removeValue(forKey: oldMark) {
                marks[newMark] = timestamp
                changed = true
            } else if let timestamp = marks.removeValue(forKey: Self.legacyHealthMark(ofID: old)) {
                marks[newMark] = timestamp
                changed = true
            }
        }
        if changed { AereSettings.shared.setPasswordCompromisedMarks(marks, profileID: profileID) }
        if let checked = health.profiles[profileID]?.rechecked.removeValue(forKey: old) { health.profiles[profileID]?.rechecked[new] = checked }
    }

    /// `https://<host>/.well-known/change-password` (the login's own scheme and port, so loopback fixtures keep http).
    nonisolated static func changePasswordURL(for login: SavedLogin) -> URL? {
        guard PasswordPolicy.allowsPasswords(origin: login.origin) else { return nil }
        return URL(string: login.origin + "/.well-known/change-password")
    }

    private func postHealthChange(_ profileID: UUID) {
        NotificationCenter.default.post(name: Self.healthDidChangeNotification, object: self, userInfo: ["profile": profileID])
    }

    /// Every login of the profile with its password (off the main actor in the store).
    private func secrets(profileID: UUID, logins: [SavedLogin]) async -> [(login: SavedLogin, password: String)] {
        var result: [(SavedLogin, String)] = []
        for login in logins {
            if let password = await backend.password(profileID: profileID, origin: login.origin, username: login.username) {
                result.append((login, password))
            }
        }
        return result
    }

    /// The card's view of the profile: compromised marks still valid for each login's current password, plus local
    /// reused / weak. Starts a quiet re-check of logins changed since their last check when checking is on.
    func healthReport(profileID: UUID, logins: [SavedLogin]) async -> PasswordHealthReport {
        await PasswordHealthKey.ensureLoaded()
        let key = PasswordHealthKey.currentKey()
        let secrets = await secrets(profileID: profileID, logins: logins)
        let local = await Task.detached { () -> (reused: Set<String>, weak: Set<String>) in
            let reused = PasswordStrengthRules.reusedIDs(secrets.map { ($0.login.id, $0.login.origin, $0.password) })
            let weak = Set(secrets.filter { PasswordStrengthRules.isWeak($0.password) }.map(\.login.id))
            return (reused, weak)
        }.value
        let rawMarks = AereSettings.shared.passwordCompromisedMarks(profileID: profileID)
        let (marks, migrated) = Self.migrateLegacyMarks(rawMarks, for: logins, profileID: profileID, key: key)
        if migrated { AereSettings.shared.setPasswordCompromisedMarks(marks, profileID: profileID) }
        var report = PasswordHealthReport()
        var changed: [SavedLogin] = []
        let lastCheck = health.profiles[profileID]?.lastCheck ?? AereSettings.shared.passwordLastCheck(profileID: profileID)
        for login in logins {
            var issues: [PasswordHealthIssue] = []
            let alreadyRechecked = health.profiles[profileID]?.rechecked[login.id] == login.modified
            if let key, let markKey = Self.healthMark(of: login, profileID: profileID, key: key),
               let mark = marks[markKey], abs(mark - login.modified.timeIntervalSince1970) < 0.001 {
                issues.append(.compromised)
            } else if let lastCheck, login.modified > lastCheck, !alreadyRechecked {
                // Saved or changed after the last check (a mark of an older password no longer counts).
                changed.append(login)
            }
            if local.reused.contains(login.id) { issues.append(.reused) }
            if local.weak.contains(login.id) { issues.append(.weak) }
            if !issues.isEmpty { report.issues[login.id] = issues.sorted() }
        }
        let state = health.profiles[profileID] ?? .init()
        report.lastCheck = lastCheck
        report.lastError = state.lastError
        report.isChecking = state.isChecking
        // (#1297) A quiet re-check is for a few changed logins (a password saved or updated on a page). A big import
        // waits for the next weekly or pressed check instead of sending thousands of range requests unasked.
        if !changed.isEmpty, changed.count <= Self.maxQuietRecheck, lastCheck != nil,
           AereSettings.shared.passwordsCheckCompromised, !state.isChecking,
           !state.recheckRunning, PwnedPasswords.base != nil {
            recheck(changed, profileID: profileID)
        }
        return report
    }

    /// The most changed logins a quiet re-check asks about (more wait for the next full check).
    static let maxQuietRecheck = 50

    /// Logins whose password changed since the check: asked again without a message (a failure leaves them unmarked).
    private func recheck(_ logins: [SavedLogin], profileID: UUID) {
        health.profiles[profileID, default: .init()].recheckRunning = true
        Task { [weak self] in
            guard let self else { return }
            let found = await self.compromised(in: logins, profileID: profileID)
            // The profile was deleted while the service was asked: nothing of it comes back (#1288).
            guard self.health.profiles[profileID] != nil else { return }
            self.health.profiles[profileID]?.recheckRunning = false
            guard let found else {
                self.record("health recheck failed")
                return
            }
            await PasswordHealthKey.ensureLoaded()
            let key = PasswordHealthKey.currentKey()
            guard let key else {
                self.record("health recheck skipped: no key")
                return
            }
            var marks = AereSettings.shared.passwordCompromisedMarks(profileID: profileID).filter { Self.isCurrentHealthMark($0.key) }
            for login in logins {
                self.health.profiles[profileID, default: .init()].rechecked[login.id] = login.modified
                if let mark = Self.healthMark(of: login, profileID: profileID, key: key) {
                    marks[mark] = found.contains(login.id) ? login.modified.timeIntervalSince1970 : nil
                }
            }
            AereSettings.shared.setPasswordCompromisedMarks(marks, profileID: profileID)
            self.record("health rechecked \(logins.count) compromised=\(found.count)")
            self.postHealthChange(profileID)
        }
    }

    /// Ids of the logins whose password is breached; nil when the service couldn't be asked (error in `lastHealthError`).
    private func compromised(in logins: [SavedLogin], profileID: UUID) async -> Set<String>? {
        let secrets = await secrets(profileID: profileID, logins: logins)
        let hashes = await Task.detached { secrets.map { (id: $0.login.id, hash: PwnedHash(password: $0.password)) } }.value
        do {
            let ranges = try await PwnedPasswords.breachedSuffixes(prefixes: Set(hashes.map { $0.hash.prefix }))
            return Set(hashes.filter { ranges[$0.hash.prefix]?.contains($0.hash.suffix) == true }.map { $0.id })
        } catch {
            lastHealthError = (error as? PwnedPasswordsError)?.message ?? "the service couldn't be reached"
            return nil
        }
    }

    /// "Check Passwords": asks Pwned Passwords about every saved password of the profile. On success the compromised
    /// marks are replaced; on failure nothing changes and the error is kept for the summary. Refused in incognito
    /// (`isIncognito`), and while a check of the profile runs. Returns false when it didn't run or failed.
    @discardableResult
    func checkPasswords(profileID: UUID, isIncognito: Bool = false, quiet: Bool = false) async -> Bool {
        guard !isIncognito else {
            record("health refused incognito")
            return false
        }
        guard health.profiles[profileID]?.isChecking != true else {
            record("health already checking")
            return false
        }
        health.profiles[profileID, default: .init()].isChecking = true
        health.profiles[profileID]?.lastError = nil
        postHealthChange(profileID)
        await PasswordHealthKey.ensureLoaded(retryIfFailed: !quiet)
        guard let key = PasswordHealthKey.currentKey() else {
            health.profiles[profileID]?.isChecking = false
            health.profiles[profileID]?.lastError = "couldn't access the Keychain key"
            record("health failed: no key")
            postHealthChange(profileID)
            return false
        }
        let logins = await backend.logins(profileID: profileID)
        let found = logins.isEmpty ? [] : await compromised(in: logins, profileID: profileID)
        // The profile was deleted mid-check (`forgetHealth` dropped its state): write nothing back (#1288).
        guard health.profiles[profileID] != nil else {
            record("health dropped deleted profile")
            return false
        }
        health.profiles[profileID]?.isChecking = false
        health.completedChecks += 1
        health.lastCheckedCount = logins.count
        guard let found else {
            health.profiles[profileID]?.lastError = lastHealthError
            record("health failed\(quiet ? " quiet" : "")")
            postHealthChange(profileID)
            return false
        }
        var marks: [String: Double] = [:]
        for login in logins where found.contains(login.id) {
            if let mark = Self.healthMark(of: login, profileID: profileID, key: key) {
                marks[mark] = login.modified.timeIntervalSince1970
            }
        }
        AereSettings.shared.setPasswordCompromisedMarks(marks, profileID: profileID)
        let now = Date()
        health.profiles[profileID]?.lastCheck = now
        health.profiles[profileID]?.rechecked = [:]
        AereSettings.shared.setPasswordLastCheck(now, profileID: profileID)
        record("health checked \(logins.count) compromised=\(found.count)\(quiet ? " quiet" : "")")
        postHealthChange(profileID)
        return true
    }

    /// A profile was deleted: its marks go.
    func forgetHealth(profileID: UUID) {
        health.profiles[profileID] = nil
        AereSettings.shared.setPasswordCompromisedMarks([:], profileID: profileID)
        AereSettings.shared.setPasswordLastCheck(nil, profileID: profileID)
    }
}

// MARK: - Background check

/// At most weekly, on AC power, with `aere.passwords.checkCompromised` on: checks every persistent profile quietly. A
/// failed run is tried again after 6 hours. Off under the XCTest host / `--ui-testing` unless `enabledUnderTests`.
@MainActor
enum PasswordHealthScheduler {
    static let interval: TimeInterval = 7 * 24 * 3600
    static let retryInterval: TimeInterval = 6 * 3600
    static let tickInterval: TimeInterval = 3600
    static let firstDelay: TimeInterval = 120
    static var enabledUnderTests = false
    /// Test hook: the power source (the real Mac's IOKit state otherwise).
    static var isOnACPower: () -> Bool = { SystemAIPowerSource().snapshot.onACPower }
    /// Test hook: the persistent profiles to check (the session's workspace otherwise).
    static var profileIDs: () -> [UUID] = { AereAppController.shared.workspace?.persistentProfiles.map(\.id) ?? [] }
    private static var timer: Timer?
    private(set) static var runs = 0

    static var isAllowed: Bool { !PwnedPasswords.isTestHost || enabledUnderTests }

    static func start() {
        guard isAllowed, timer == nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + firstDelay) {
            Task { @MainActor in _ = await runIfDue() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: tickInterval, repeats: true) { _ in
            Task { @MainActor in _ = await runIfDue() }
        }
        timer?.tolerance = 600
    }

    static func stop() {
        timer?.invalidate()
        timer = nil
    }

    static func resetForTests() {
        stop()
        enabledUnderTests = false
        isOnACPower = { SystemAIPowerSource().snapshot.onACPower }
        profileIDs = { AereAppController.shared.workspace?.persistentProfiles.map(\.id) ?? [] }
        runs = 0
    }

    /// Why a run would not happen now (nil = due).
    static func reasonNotDue(now: Date = Date()) -> String? {
        let settings = AereSettings.shared
        if !isAllowed { return "tests" }
        if !settings.passwordsCheckCompromised { return "off" }
        if let last = settings.passwordsLastCompromisedCheck, now.timeIntervalSince(last) < interval { return "recent" }
        if let attempt = settings.passwordsLastCompromisedAttempt, now.timeIntervalSince(attempt) < retryInterval { return "retry" }
        if !isOnACPower() { return "battery" }
        if AereAppController.shared.passwords == nil { return "no manager" }
        return nil
    }

    /// Runs the weekly check when due. True when it ran and every profile was checked.
    static func runIfDue(now: Date = Date()) async -> Bool {
        guard reasonNotDue(now: now) == nil, let manager = AereAppController.shared.passwords else { return false }
        AereSettings.shared.passwordsLastCompromisedAttempt = now
        runs += 1
        var allOK = true
        for profileID in profileIDs() {
            if await manager.backend.logins(profileID: profileID).isEmpty { continue }
            if await !manager.checkPasswords(profileID: profileID, quiet: true) { allOK = false }
        }
        if allOK { AereSettings.shared.passwordsLastCompromisedCheck = now }
        return allOK
    }
}

/// Refuses every redirect: the range service never redirects, so one is not followed anywhere else.
/// (The completion-handler form: the async form of this delegate method crashed the 6.4 compiler in a nested class.)
nonisolated final class PwnedPasswordsNoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// A Scribble body label whose accessibility value is a fixed machine-readable string (a marker's "compromised,reused",
/// the import counts) instead of its text: an `NSTextField` otherwise reports its `stringValue` and ignores
/// `setAccessibilityValue` (#1279).
final class PasswordValueLabel: NSTextField {
    var reportedValue: String?

    static func make(size: CGFloat, swatch: AereTheme.Swatch, weight: NSFont.Weight = .regular) -> PasswordValueLabel {
        let label = PasswordValueLabel(labelWithString: "")
        label.font = AereTheme.nsBodyFont(size: size, weight: weight)
        label.textColor = swatch.nsColor
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    override func accessibilityValue() -> String? { reportedValue ?? super.accessibilityValue() }
}

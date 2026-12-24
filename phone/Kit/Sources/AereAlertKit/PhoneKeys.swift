//
//  PhoneKeys.swift
//  AereAlertKit
//
//  (iPhone, 2026-12-23) The phone's secrets: who it is (`RemoteIdentity`) and one SSH key for each Mac. In the iPhone's
//  keychain, for this phone only: not in a backup, not in iCloud. A phone restored from a backup is set up again.
//

import Foundation
#if canImport(Security)
import Security
#endif

public protocol PhoneKeys: AnyObject, Sendable {
    /// Failure: it couldn't be read (the phone wasn't unlocked since it started). `.success(nil)`: there is none.
    func secret(_ name: String) -> Result<Data?, PhoneKeysProblem>
    func save(_ secret: Data, as name: String) -> Bool
    func remove(_ name: String)
}

public struct PhoneKeysProblem: Error, Equatable, Sendable {
    public init() {}
}

/// For tests and previews.
public final class InMemoryPhoneKeys: PhoneKeys, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    private var isLocked = false
    public init() {}

    public var fails: Bool {
        get { lock.withLock { isLocked } }
        set { lock.withLock { isLocked = newValue } }
    }
    public func secret(_ name: String) -> Result<Data?, PhoneKeysProblem> {
        lock.withLock { isLocked ? .failure(PhoneKeysProblem()) : .success(items[name]) }
    }
    public func save(_ secret: Data, as name: String) -> Bool {
        lock.withLock {
            guard !isLocked else { return false }
            items[name] = secret
            return true
        }
    }
    public func remove(_ name: String) { lock.withLock { items[name] = nil } }
}

#if canImport(Security)
public final class KeychainPhoneKeys: PhoneKeys {
    private let service: String
    private let group: String?
    /// `group`: shared with the app's extensions. Nil: the app's own, the first in its entitlements.
    public init(service: String, group: String? = nil) {
        self.service = service
        self.group = group
    }

    private func query(_ name: String) -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: name,
                                    kSecAttrSynchronizable as String: false, kSecUseDataProtectionKeychain as String: true]
        if let group { query[kSecAttrAccessGroup as String] = group }
        return query
    }

    public func secret(_ name: String) -> Result<Data?, PhoneKeysProblem> {
        var query = query(name)
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true
        var found: CFTypeRef?
        switch SecItemCopyMatching(query as CFDictionary, &found) {
        case errSecSuccess: return (found as? Data).map { .success($0) } ?? .failure(PhoneKeysProblem())
        case errSecItemNotFound: return .success(nil)
        default: return .failure(PhoneKeysProblem())
        }
    }

    public func save(_ secret: Data, as name: String) -> Bool {
        let query = query(name)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: secret] as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        var item = query
        item[kSecValueData as String] = secret
        // After the first unlock: an alert can wake the app while the phone is locked.
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    public func remove(_ name: String) { SecItemDelete(query(name) as CFDictionary) }
}
#endif

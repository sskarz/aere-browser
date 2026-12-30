//
//  RemoteKeyStore.swift
//  AereAgentKit
//
//  (Your Machines, step 1, 2026-12-22) The secrets behind Your Machines, in the person's login keychain and never synced:
//  this Mac's own identity (`RemoteIdentity`, one for being opened and for opening others) and, for a Mac that was set up
//  with a link, the SSH key made for it (`RemoteSSHKey`). The same rules as the agents' keys (`ProjectToolKeyStore`).
//

import Foundation
import os
import Security

nonisolated public protocol RemoteKeyStore: AnyObject, Sendable {
    /// `.success(nil)`: there is none. Failure: it couldn't be read (the keychain is locked, or said no).
    func secret(_ name: String) async -> Result<Data?, RemoteKeyStoreProblem>
    @discardableResult
    func save(_ secret: Data, as name: String) async -> Bool
    func remove(_ name: String) async
}

nonisolated public struct RemoteKeyStoreProblem: Error, Equatable, Sendable {
    public init() {}
}

nonisolated public enum RemoteKeyName {
    public static let identity = "identity"
    /// What this Mac's word for its devices' terminals and screen is signed with besides the key (`RemoteIdentity.voucher(for:_:stamp:)`).
    public static let grants = "grants"
    /// The SSH key for reaching the machine with this id.
    public static func ssh(_ machine: UUID) -> String { "ssh:" + machine.uuidString.lowercased() }
}

nonisolated public final class InMemoryRemoteKeyStore: RemoteKeyStore, @unchecked Sendable {
    private let items = OSAllocatedUnfairLock<[String: Data]>(initialState: [:])
    /// (Tests) Reads and writes fail, as with a locked keychain.
    public let fails = OSAllocatedUnfairLock<Bool>(initialState: false)
    /// (Tests) What it was given and couldn't save.
    public let refused = OSAllocatedUnfairLock<[Data]>(initialState: [])
    public init() {}

    public func secret(_ name: String) async -> Result<Data?, RemoteKeyStoreProblem> {
        fails.withLock { $0 } ? .failure(RemoteKeyStoreProblem()) : .success(items.withLock { $0[name] })
    }
    public func save(_ secret: Data, as name: String) async -> Bool {
        guard !fails.withLock({ $0 }) else {
            refused.withLock { $0.append(secret) }
            return false
        }
        items.withLock { $0[name] = secret }
        return true
    }
    public func remove(_ name: String) async { items.withLock { $0[name] = nil } }
}

nonisolated public final class KeychainRemoteKeyStore: RemoteKeyStore, @unchecked Sendable {
    private let service: String
    private let queue = DispatchQueue(label: "com.sanskarthapa.AereBrowser.machine-keychain", qos: .userInitiated)
    private static let log = Logger(subsystem: "com.sanskarthapa.Aere-Browser", category: "machines")

    /// `service`: `AereBuildIdentity.current.machineKeychainService`.
    public init(service: String) { self.service = service }

    private func query(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: name,
         kSecAttrSynchronizable as String: kCFBooleanFalse as Any, kSecUseDataProtectionKeychain as String: false]
    }

    /// Never under tests (`KeychainAgentCredentialStore.isAllowed`).
    private func run<T: Sendable>(_ fallback: T, _ body: @escaping @Sendable () -> T) async -> T {
        guard KeychainAgentCredentialStore.isAllowed else { return fallback }
        return await withCheckedContinuation { continuation in queue.async { continuation.resume(returning: body()) } }
    }

    public func secret(_ name: String) async -> Result<Data?, RemoteKeyStoreProblem> {
        await run(.failure(RemoteKeyStoreProblem())) { [self] in
            var query = query(name)
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            query[kSecReturnData as String] = true
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecItemNotFound { return .success(nil) }
            guard status == errSecSuccess, let data = result as? Data else {
                Self.log.error("a machine key couldn't be read: \(status, privacy: .public)")
                return .failure(RemoteKeyStoreProblem())
            }
            return .success(data)
        }
    }

    public func save(_ secret: Data, as name: String) async -> Bool {
        await run(false) { [self] in
            let base = query(name)
            var status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: secret] as CFDictionary)
            if status == errSecItemNotFound {
                var item = base
                item[kSecValueData as String] = secret
                item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                item[kSecAttrLabel as String] = "Your Machines (Aere)"
                status = SecItemAdd(item as CFDictionary, nil)
            }
            if status != errSecSuccess { Self.log.error("a machine key couldn't be saved: \(status, privacy: .public)") }
            return status == errSecSuccess
        }
    }

    public func remove(_ name: String) async {
        _ = await run(false) { [self] in SecItemDelete(query(name) as CFDictionary) == errSecSuccess }
    }
}

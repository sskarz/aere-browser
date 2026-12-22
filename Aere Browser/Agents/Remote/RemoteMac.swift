//
//  RemoteMac.swift
//  Aere Browser
//
//  (Your Machines, step 1, 2026-12-22) What this Mac is to the person's other Macs: its name and its key. The same key is
//  used for opening other Macs and for being opened, so one Mac is one line in every list.
//

import AereAgentKit
import Foundation
import SystemConfiguration

@MainActor
enum RemoteMac {
    static let keys: any RemoteKeyStore = AgentCredentials.isRealApp
        ? KeychainRemoteKeyStore(service: AereBuildIdentity.current.machineKeychainService) : InMemoryRemoteKeyStore()

    /// (Tests) One process plays both Macs.
    static var nameOverride: String?
    /// "Sam's MacBook Pro", as in System Settings, General, Sharing.
    static var name: String { nameOverride ?? RemoteNames.cleaned(SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "") }

    /// Aere's own version, for "needs a newer Aere" on the other Mac.
    static var appVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "" }

    private static var loaded: RemoteIdentity?
    private static var loading: Task<RemoteIdentity?, Never>?

    /// Made the first time it is needed. Nil: the keychain can't be read now (never a new key then: the person's other
    /// Macs know this one by the old one).
    static func identity() async -> RemoteIdentity? {
        if let loaded { return loaded }
        if let loading { return await loading.value }
        let keys = keys
        let task = Task<RemoteIdentity?, Never> {
            guard case .success(let secret) = await keys.secret(RemoteKeyName.identity) else { return nil }
            if let secret, let identity = RemoteIdentity(secret: secret) { return identity }
            let made = RemoteIdentity()
            return await keys.save(made.secret, as: RemoteKeyName.identity) ? made : nil
        }
        loading = task
        let identity = await task.value
        loading = nil
        loaded = identity
        return identity
    }

    static func resetForTests() {
        nameOverride = nil
        loaded = nil
    }
}

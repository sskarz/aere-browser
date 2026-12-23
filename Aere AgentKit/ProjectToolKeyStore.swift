//
//  ProjectToolKeyStore.swift
//  AereAgentKit
//
//  (Project tools, 2026-12-22) The keys of a project's tools: one item per tool in the person's login keychain, holding
//  its key names and values as JSON (and one for their sign-in to it, where it has one). The same rules as the agents' own keys (`KeychainAgentCredentialStore`): the
//  file-based login keychain, never synced, only readable while the Mac is unlocked, one service per project so a deleted
//  project's keys can all be found. Nothing outside this file ever writes a value down: the project's folder, its
//  `tools.json`, logs and accessibility values hold the names only.
//
//  Unlike an agent's API key, reading one doesn't ask for Touch ID: tools start whenever a chat of the project does, also
//  while the person is away. macOS lets only Aere read the item without asking.
//

import Foundation
import os
import Security

/// What is kept of a tool, an item each: the keys the person typed, and (project sign-in, 2026-12-22) their sign-in to it, which
/// changes by itself while a card may be saving the keys.
nonisolated public enum ProjectToolKeyPart: String, CaseIterable, Sendable {
    case keys = ""
    case signIn = ".sign-in"
}

nonisolated public protocol ProjectToolKeyStore: AnyObject, Sendable {
    /// Name → value; empty when there are none. Nil: they couldn't be read (the keychain is locked, or said no).
    func keys(of tool: UUID, project: UUID, part: ProjectToolKeyPart) async -> [String: String]?
    /// Replaces them all (empty: removes the item). False if that couldn't be written.
    @discardableResult
    func save(_ keys: [String: String], of tool: UUID, project: UUID, part: ProjectToolKeyPart) async -> Bool
    /// Every part.
    func remove(tool: UUID, project: UUID) async
    func removeAll(project: UUID) async
}

nonisolated public extension ProjectToolKeyStore {
    func keys(of tool: UUID, project: UUID) async -> [String: String]? { await keys(of: tool, project: project, part: .keys) }

    @discardableResult
    func save(_ keys: [String: String], of tool: UUID, project: UUID) async -> Bool { await save(keys, of: tool, project: project, part: .keys) }
}

nonisolated public final class InMemoryProjectToolKeyStore: ProjectToolKeyStore, @unchecked Sendable {
    private struct Key: Hashable { var project: UUID; var tool: UUID; var part: ProjectToolKeyPart }
    private let items = OSAllocatedUnfairLock<[Key: [String: String]]>(initialState: [:])
    /// (Tests) Reads and writes fail, as with a locked keychain.
    public let fails = OSAllocatedUnfairLock<Bool>(initialState: false)

    public init() {}

    public func keys(of tool: UUID, project: UUID, part: ProjectToolKeyPart) async -> [String: String]? {
        guard !fails.withLock({ $0 }) else { return nil }
        return items.withLock { $0[Key(project: project, tool: tool, part: part)] ?? [:] }
    }

    public func save(_ keys: [String: String], of tool: UUID, project: UUID, part: ProjectToolKeyPart) async -> Bool {
        guard !fails.withLock({ $0 }) else { return false }
        items.withLock { $0[Key(project: project, tool: tool, part: part)] = keys.isEmpty ? nil : keys }
        return true
    }

    public func remove(tool: UUID, project: UUID) async {
        items.withLock { all in for part in ProjectToolKeyPart.allCases { all[Key(project: project, tool: tool, part: part)] = nil } }
    }

    public func removeAll(project: UUID) async {
        items.withLock { all in for key in all.keys where key.project == project { all[key] = nil } }
    }

    /// (Tests)
    public var count: Int { items.withLock { $0.count } }
}

nonisolated public final class KeychainProjectToolKeyStore: ProjectToolKeyStore, @unchecked Sendable {
    private let servicePrefix: String
    private let queue = DispatchQueue(label: "com.sanskarthapa.AereBrowser.project-tool-keychain", qos: .userInitiated)
    private static let log = Logger(subsystem: "com.sanskarthapa.Aere-Browser", category: "project-tools")

    /// `servicePrefix`: `AereBuildIdentity.current.projectToolKeychainServicePrefix`.
    public init(servicePrefix: String) { self.servicePrefix = servicePrefix }

    private func query(_ project: UUID, tool: UUID? = nil, part: ProjectToolKeyPart = .keys) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: servicePrefix + project.uuidString.lowercased(),
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            kSecUseDataProtectionKeychain as String: false,
        ]
        if let tool { query[kSecAttrAccount as String] = tool.uuidString.lowercased() + part.rawValue }
        return query
    }

    /// Never under tests (`KeychainAgentCredentialStore.isAllowed`).
    private func run<T: Sendable>(_ fallback: T, _ body: @escaping @Sendable () -> T) async -> T {
        guard KeychainAgentCredentialStore.isAllowed else { return fallback }
        return await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: body()) }
        }
    }

    public func keys(of tool: UUID, project: UUID, part: ProjectToolKeyPart) async -> [String: String]? {
        await run(nil) { [self] in
            var query = query(project, tool: tool, part: part)
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            query[kSecReturnData as String] = true
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecItemNotFound { return [:] }
            guard status == errSecSuccess, let data = result as? Data,
                  let keys = try? JSONDecoder().decode([String: String].self, from: data) else {
                Self.log.error("a project tool's keys couldn't be read: \(status, privacy: .public)")
                return nil
            }
            return keys
        }
    }

    public func save(_ keys: [String: String], of tool: UUID, project: UUID, part: ProjectToolKeyPart) async -> Bool {
        guard !keys.isEmpty else {
            return await run(true) { [self] in
                let status = SecItemDelete(query(project, tool: tool, part: part) as CFDictionary)
                return status == errSecSuccess || status == errSecItemNotFound
            }
        }
        guard let value = try? JSONEncoder().encode(keys) else { return false }
        return await run(false) { [self] in
            let base = query(project, tool: tool, part: part)
            var status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: value] as CFDictionary)
            if status == errSecItemNotFound {
                var item = base
                item[kSecValueData as String] = value
                item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                item[kSecAttrLabel as String] = "A project's tool (Aere)"
                status = SecItemAdd(item as CFDictionary, nil)
            }
            if status != errSecSuccess { Self.log.error("a project tool's keys couldn't be saved: \(status, privacy: .public)") }
            return status == errSecSuccess
        }
    }

    public func remove(tool: UUID, project: UUID) async {
        _ = await run(false) { [self] in
            for part in ProjectToolKeyPart.allCases { SecItemDelete(query(project, tool: tool, part: part) as CFDictionary) }
            return true
        }
    }

    public func removeAll(project: UUID) async {
        _ = await run(false) { [self] in
            // One item at a time: how many a SecItemDelete removes differs between keychain kinds.
            var left = 1000
            while left > 0, SecItemDelete(query(project) as CFDictionary) == errSecSuccess { left -= 1 }
            return true
        }
    }
}

//
//  RemoteMac.swift
//  Aere Browser
//
//  (Your Machines, step 1, 2026-12-22) What this Mac is to the person's other Macs: its name and its key. The same key is
//  used for opening other Macs and for being opened, so one Mac is one line in every list.
//

import AereAgentKit
import Darwin
import Foundation
import IOKit
import IOKit.ps
import Network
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

    /// (Tests)
    static var kindOverride: RemoteMachineKind?
    /// For its icon on the other Macs.
    static var kind: RemoteMachineKind { kindOverride ?? ownKind }
    private static let ownKind = RemoteMachineKind(model: model, product: product, hasBattery: hasBattery)

    /// "Mac14,3".
    private static var model: String {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 1 else { return "" }
        var text = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &text, &size, nil, 0) == 0 else { return "" }
        return String(cString: text)
    }

    /// "Mac mini (2023)", which the registry of a Mac with Apple silicon has. Nil elsewhere, where `model` says it.
    private static var product: String? {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        let value = IORegistryEntryCreateCFProperty(entry, "product-name" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        return (value as? Data).map { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    static var hasBattery: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return false }
        return list.contains { source in
            let about = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any]
            return about?[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
        }
    }

    /// Its name on the local network, then its addresses there.
    static func localAddresses() -> [String] {
        let name = (SCDynamicStoreCopyLocalHostName(nil) as String?).map { [$0 + ".local"] } ?? []
        return name + Array(addresses { $0.hasPrefix("en") }.filter { !$0.hasPrefix("169.254.") }.prefix(3))
    }

    /// "fe80::1%en0" and "::ffff:192.168.1.7" as "fe80::1" and "192.168.1.7".
    private static func plain(_ address: String) -> String {
        let bare = address.prefix { $0 != "%" }.lowercased()
        return bare.hasPrefix("::ffff:") && bare.contains(".") ? String(bare.dropFirst(7)) : bare
    }

    /// The number on Tailscale of whoever comes from there. Nil: it comes another way.
    static func tailscaleNumber(_ host: NWEndpoint.Host) -> String? {
        let there = plain("\(host)")
        return RemoteWhere.isTailscale(there) || there.hasPrefix("fd7a:115c:a1e0:") ? there : nil
    }

    /// Whether whoever comes from there is on this very Mac.
    static func isOwn(_ host: NWEndpoint.Host) -> Bool {
        let there = plain("\(host)")
        return there.hasPrefix("127.") || there == "::1" || (addresses { _ in true } + addresses(ipv6: true) { _ in true }).contains { plain($0) == there }
    }

    /// (Tests)
    static var tailscaleOverride: Bool?
    /// Tailscale is on: a tunnel has one of its addresses.
    static var isOnTailscale: Bool { !tailscaleAddresses.isEmpty }
    /// This Mac's numbers on Tailscale now.
    static var tailscaleAddresses: [String] { tailscaleOverride.map { $0 ? ["100.64.0.1"] : [] } ?? RemoteWhere.ownTailscaleAddresses() }

    /// Of the interfaces that are up. Wi-Fi and cables are "en0" and so on.
    private static func addresses(ipv6: Bool = false, _ isWanted: (String) -> Bool) -> [String] {
        var found: [String] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return found }
        defer { freeifaddrs(list) }
        var next = list
        while let item = next?.pointee {
            next = item.ifa_next
            guard let address = item.ifa_addr, address.pointee.sa_family == UInt8(ipv6 ? AF_INET6 : AF_INET), item.ifa_flags & UInt32(IFF_UP) != 0,
                  isWanted(String(cString: item.ifa_name)) else { continue }
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(cString: name)
            if !found.contains(text) { found.append(text) }
        }
        return found
    }

    private static var loaded: RemoteIdentity?
    /// Nil until `identity()` has read it once.
    static var loadedIdentity: RemoteIdentity? { loaded }
    private static var loading: Task<RemoteIdentity?, Never>?

    /// Made the first time it is needed. Nil: the keychain can't be read now (never a new key then: the person's other
    /// Macs know this one by the old one).
    static func identity() async -> RemoteIdentity? {
        if let loaded { return loaded }
        if let loading { return await loading.value }
        let keys = keys
        let task = Task<RemoteIdentity?, Never> {
            if case .success(let stamp?) = await keys.secret(RemoteKeyName.grants), loadedGrantStamp == nil { loadedGrantStamp = String(decoding: stamp, as: UTF8.self) }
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

    /// What counts for the words this Mac gave its devices (`RemoteHostGrants`). Nil: it gave none, or the keychain can't be read; then none counts.
    private(set) static var loadedGrantStamp: String?
    private static var savingStamp: Task<Void, Never>?
    /// From now on only words signed with this one count.
    static func newGrantStamp() -> String {
        let stamp = UUID().uuidString, keys = keys, before = savingStamp, first = stampRetry
        loadedGrantStamp = stamp
        // (The one before may be waiting for its next try: this one takes its place.)
        before?.cancel()
        savingStamp = Task.detached(priority: .userInitiated) {
            await before?.value
            var pause = first
            // The keychain may be locked for a while.
            while !Task.isCancelled, await !keys.save(Data(stamp.utf8), as: RemoteKeyName.grants) {
                try? await Task.sleep(for: .seconds(pause))
                pause = min(60, pause * 2)
            }
        }
        return stamp
    }
    static var stampRetry: TimeInterval = 1

    /// Aere quits: the last one gets a moment to be kept.
    static func finishSavingStamp() {
        guard let savingStamp else { return }
        let isDone = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            await savingStamp.value
            isDone.signal()
        }
        _ = isDone.wait(timeout: .now() + 1)
    }

    static func resetForTests() {
        loadedGrantStamp = nil
        savingStamp?.cancel()
        savingStamp = nil
        stampRetry = 1
        nameOverride = nil
        kindOverride = nil
        tailscaleOverride = nil
        loaded = nil
    }
}

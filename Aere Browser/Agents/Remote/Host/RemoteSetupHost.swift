//
//  RemoteSetupHost.swift
//  Aere Browser
//
//  (Your Machines, step 1, 2026-12-22) The setup link on the Mac that makes it (`RemoteSetupLink` says what is in it), and
//  Aere's own lines in `~/.ssh/authorized_keys`. A line is only ever written after the person pressed Copy Link here (for ten
//  minutes) or Allow (for that device, until it is removed). It lets its key start `aere attach` and nothing else.
//

import AereAgentKit
import Darwin
import Foundation
import SystemConfiguration

@MainActor
final class RemoteSetupHost {
    static let shared = RemoteSetupHost()
    static let linkOpenKey = "aere.machines.setupLinkOpen"
    static let leftoversKey = "aere.machines.keysToRemove"
    private(set) var link: RemoteSetupLink?
    /// The device that used the last link.
    private(set) var registered: String?
    private var expiry: DispatchWorkItem?
    /// (Tests) Instead of the person's home folder and this Mac's SSH host key.
    static var homeOverride: URL?
    static var hostKeyOverride: String?

    private init() {}

    var hasOpenLink: Bool { link.map { $0.expires > Date() } ?? false }

    enum Problem: Error, Equatable {
        case noHostKey, cantWrite, notInstalled, keychain
        var text: String {
            switch self {
            case .noHostKey: "This Mac has no SSH key of its own yet. Turn Remote Login off and on again in System Settings."
            case .cantWrite: "Aere couldn\u{2019}t change the file that says who may log in (.ssh/authorized_keys in your home folder)."
            case .notInstalled: "Move Aere to your Applications folder first, then open it from there."
            case .keychain: "Aere couldn\u{2019}t read your keychain. Unlock it and try again."
            }
        }
    }

    /// A new link; the one before stops working. `tailscale`: this Mac's names on the person's Tailscale network.
    func makeLink(tailscale: [String]) async -> Result<RemoteSetupLink, Problem> {
        guard let identity = await RemoteMac.identity() else { return .failure(.keychain) }
        guard let hostKey = Self.hostKey() else { return .failure(.noHostKey) }
        guard let helper = Self.helperPath() else { return .failure(.notInstalled) }
        let key = RemoteSSHKey()
        let expires = Date().addingTimeInterval(RemoteSetupLink.lifetime)
        guard let line = RemoteAuthorizedKeys.line(key: key.publicLine, helperPath: helper, expires: expires) else { return .failure(.notInstalled) }
        guard Self.edit({ RemoteAuthorizedKeys.adding(Self.asBytes(line), to: RemoteAuthorizedKeys.removingSetup(from: $0)) }) else { return .failure(.cantWrite) }
        let made = RemoteSetupLink(name: RemoteMac.name, host: identity.id, user: NSUserName(), addresses: Self.localAddresses() + tailscale,
                                   hostKey: hostKey, secret: key.secret, expires: expires)
        link = made
        registered = nil
        AereSettings.shared.defaults.set(true, forKey: Self.linkOpenKey)
        expiry?.cancel()
        let work = DispatchWorkItem { MainActor.assumeIsolated { RemoteSetupHost.shared.withdrawLink() } }
        expiry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + RemoteSetupLink.lifetime, execute: work)
        RemoteHost.shared.changed()
        return .success(made)
    }

    /// The link stops working now.
    func withdrawLink() {
        expiry?.cancel()
        expiry = nil
        guard link != nil || AereSettings.shared.defaults.bool(forKey: Self.linkOpenKey) else { return }
        link = nil
        if Self.edit({ RemoteAuthorizedKeys.removingSetup(from: $0) }) { AereSettings.shared.defaults.removeObject(forKey: Self.linkOpenKey) }
        RemoteHost.shared.changed()
    }

    /// Aere quit or crashed while a link was open: its key ran out or soon will, and its line goes now.
    func cleanUpAtLaunch() {
        if link == nil { withdrawLink() }
        for device in leftovers { forget(device: device) }
    }

    /// The device that came in with the link, after the person allowed it, says which key it will use from now on.
    func register(_ key: String, device: String) -> String? {
        guard hasOpenLink || RemoteHost.shared.mayRegister.contains(device) else { return "The setup link ran out. Make a new one on that Mac." }
        guard let helper = Self.helperPath(), let line = RemoteAuthorizedKeys.line(key: key, helperPath: helper, device: device) else {
            return "That Mac couldn't remember this one."
        }
        let isWritten = Self.edit {
            RemoteAuthorizedKeys.adding(Self.asBytes(line), to: RemoteAuthorizedKeys.removingSetup(from: RemoteAuthorizedKeys.removing(device: device, from: $0)))
        }
        guard isWritten else { return "That Mac couldn't remember this one." }
        // It worked once: that was it.
        registered = device
        RemoteHost.shared.mayRegister.remove(device)
        leftovers.removeAll { $0 == device }
        withdrawLink()
        RemoteHost.shared.changed()
        return nil
    }

    /// Its key stops working. If the file can't be changed now, it is tried again when Aere opens; until then the key only gets
    /// as far as the Allow question.
    func forget(device: String) {
        leftovers.removeAll { $0 == device }
        guard FileManager.default.fileExists(atPath: Self.file.path) else { return }
        if !Self.edit({ RemoteAuthorizedKeys.removing(device: device, from: $0) }) { leftovers.append(device) }
    }

    private var leftovers: [String] {
        get { AereSettings.shared.defaults.stringArray(forKey: Self.leftoversKey) ?? [] }
        set { newValue.isEmpty ? AereSettings.shared.defaults.removeObject(forKey: Self.leftoversKey) : AereSettings.shared.defaults.set(newValue, forKey: Self.leftoversKey) }
    }

    // MARK: This Mac

    private static func helperPath() -> String? {
        let path = AgentBridgePeerRule.embeddedHelperURL.path
        // From a disk image, or a copy macOS runs from a hidden place: gone after the next restart.
        guard !path.hasPrefix("/Volumes/"), !path.contains("/AppTranslocation/") else { return nil }
        return path
    }

    private static func hostKey() -> String? {
        if let hostKeyOverride { return hostKeyOverride }
        return (try? String(contentsOfFile: "/etc/ssh/ssh_host_ed25519_key.pub", encoding: .utf8))
            .flatMap { RemoteSSHKey.cleanedPublicLine($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// As in a new link. Empty in tests, which don't look at the real network.
    static func addressesNow() async -> [String] {
        if let addressesOverride { return addressesOverride }
        guard !AereBuildIdentity.isTestProcess, !AereLaunchOptions.current.isUITesting else { return [] }
        let tailscale = if case .on(let names) = await RemoteChecks.tailscale() { names } else { [String]() }
        return localAddresses() + tailscale
    }
    /// (Tests)
    static var addressesOverride: [String]?

    /// Its name on the local network, then its addresses there.
    private static func localAddresses() -> [String] {
        var found = (SCDynamicStoreCopyLocalHostName(nil) as String?).map { [$0 + ".local"] } ?? []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return found }
        defer { freeifaddrs(list) }
        var next = list
        while let item = next?.pointee {
            next = item.ifa_next
            // Wi-Fi and cables only ("en0"), not tunnels or virtual machines.
            guard let address = item.ifa_addr, address.pointee.sa_family == UInt8(AF_INET), item.ifa_flags & UInt32(IFF_UP) != 0,
                  String(cString: item.ifa_name).hasPrefix("en") else { continue }
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(cString: name)
            if !text.hasPrefix("169.254."), !found.contains(text), found.count < 4 { found.append(text) }
        }
        return found
    }

    // MARK: authorized_keys

    private static var home: URL {
        if let homeOverride { return homeOverride }
        // Tests never touch the person's own file.
        if AereBuildIdentity.isTestProcess || AereLaunchOptions.current.isUITesting {
            return AereLaunchOptions.current.isolatedStorageRoot.appendingPathComponent("Home", isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }
    static var file: URL { home.appendingPathComponent(".ssh/authorized_keys") }

    /// `line` as `edit` reads the file: a letter for each byte.
    private static func asBytes(_ line: String) -> String { String(data: Data(line.utf8), encoding: .isoLatin1) ?? line }

    /// Changes the file in one step, keeping its permissions, and a link to a file elsewhere stays one. Read as bytes, so
    /// whatever else is in it comes out as it went in. False: it couldn't be read or written, and is as it was.
    private static func edit(_ change: (String) -> String) -> Bool {
        let manager = FileManager.default
        let file = file.resolvingSymlinksInPath()
        var text = ""
        if manager.fileExists(atPath: file.path) {
            guard let data = try? Data(contentsOf: file), let read = String(data: data, encoding: .isoLatin1) else { return false }
            text = read
        }
        let changed = change(text)
        guard changed != text else { return true }
        guard let bytes = changed.data(using: .isoLatin1) else { return false }
        let folder = file.deletingLastPathComponent()
        if !manager.fileExists(atPath: folder.path) {
            guard (try? manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil else { return false }
        }
        let mode = (try? manager.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int) ?? 0o600
        let temporary = folder.appendingPathComponent(".aere-\(UUID().uuidString)")
        let fd = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { return false }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: bytes)
            try handle.synchronize()
            try handle.close()
            guard chmod(temporary.path, mode_t(mode)) == 0, rename(temporary.path, file.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
            return true
        } catch {
            try? manager.removeItem(at: temporary)
            return false
        }
    }

    func resetForTests() {
        withdrawLink()
        registered = nil
        leftovers = []
        Self.homeOverride = nil
        Self.hostKeyOverride = nil
    }
}

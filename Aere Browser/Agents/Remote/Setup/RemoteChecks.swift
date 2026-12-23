//
//  RemoteChecks.swift
//  Aere Browser
//
//  (Your Machines, step 1, 2026-12-22) What the setup guide ticks off by itself on the Mac whose projects are to be opened:
//  Remote Login, staying awake, an agent that is ready and, for use away from home, Tailscale. Only looked at while a guide
//  is on screen.
//

import AereAgentKit
import Darwin
import Foundation

@MainActor
struct RemoteChecks: Equatable {
    enum Tailscale: Equatable { case missing, signedOut, on([String]) }
    enum Login: Equatable {
        case off, on
        /// It is on, for other people of this Mac only.
        case notForMe
    }

    var login: Login
    var staysAwake: Bool
    /// "Claude Code": the first agent that is ready to chat. Nil: none is.
    var agent: String?
    var tailscale: Tailscale

    /// (Tests) Instead of looking at the real Mac.
    static var override: RemoteChecks?

    static func look() async -> RemoteChecks {
        if let override { return override }
        async let login = remoteLogin()
        async let sleeps = sleepsByItself()
        async let network = tailscale()
        let agents = AereSettings.shared.agentsEnabled ? await AgentPaneServices.launcher?.choices() ?? [] : []
        let ready = AgentPaneAgentPicking.ready(agents, signedOut: AgentPaneSignInMemory.load())
        return RemoteChecks(login: await login, staysAwake: RemoteAwake.shared.isOn ? true : !(await sleeps), agent: ready.first?.displayName,
                            tailscale: await network)
    }

    static func tailscale() async -> Tailscale {
        if let override { return override.tailscale }
        guard let answer = await RemoteCommand.tailscale(["status", "--json"]) else { return .missing }
        return RemoteSSH.tailscaleSelf(inStatus: answer.output).map { .on($0) } ?? .signedOut
    }

    /// The Mac sleeps when nobody uses it (`pmset`'s own setting while it is plugged in).
    nonisolated private static func sleepsByItself() async -> Bool {
        guard let answer = await RemoteCommand.run("/usr/bin/pmset", ["-g", "custom"]) else { return true }
        return sleeps(inSettings: answer.text)
    }

    /// `pmset -g custom` has a part for the battery and one for the charger; the charger's counts.
    nonisolated static func sleeps(inSettings text: String) -> Bool {
        let charger = text.range(of: "AC Power:").map { String(text[$0.upperBound...]) } ?? text
        for line in charger.split(whereSeparator: \.isNewline) {
            let words = line.split(separator: " ")
            if words.count >= 2, words[0] == "sleep" { return words[1] != "0" }
        }
        return true
    }

    nonisolated private static func remoteLogin() async -> Login {
        let answers = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: sshAnswers()) }
        }
        guard answers else { return .off }
        // System Settings can let only some people in: they are then the members of this group.
        let group = "com.apple.access_ssh"
        guard let exists = await RemoteCommand.run("/usr/bin/dscl", [".", "-read", "/Groups/\(group)", "RecordName"]), exists.status == 0,
              let member = await RemoteCommand.run("/usr/sbin/dseditgroup", ["-o", "checkmember", "-m", NSUserName(), group]) else { return .on }
        return member.status == 0 ? .on : .notForMe
    }

    /// Something that speaks SSH listens on this Mac. (No setting says so without administrator rights.)
    nonisolated private static func sshAnswers() -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var limit = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(22).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard connected == 0 else { return false }
        var bytes = [UInt8](repeating: 0, count: 64)
        let count = recv(fd, &bytes, bytes.count, 0)
        return count > 4 && bytes.starts(with: Array("SSH-".utf8))
    }
}

/// "Keep this Mac awake": macOS is asked not to sleep by itself while this Mac's projects can be opened from others. The
/// screen may still go dark, and closing a laptop's lid still puts it to sleep.
@MainActor
final class RemoteAwake {
    static let shared = RemoteAwake()
    static let key = "aere.machines.keepsAwake"
    private var activity: NSObjectProtocol?
    private init() {}

    var isOn: Bool { AereSettings.shared.defaults.bool(forKey: Self.key) }

    func set(_ on: Bool) {
        AereSettings.shared.defaults.set(on, forKey: Self.key)
        follow()
        RemoteHost.shared.changed()
    }

    /// Called at launch and whenever the switch or sharing changed.
    func follow() {
        let wanted = isOn && RemoteHost.shared.isSharing && AereSettings.shared.agentsEnabled
        if wanted, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled, reason: "Aere's projects can be opened from your other devices")
        } else if !wanted, let running = activity {
            ProcessInfo.processInfo.endActivity(running)
            activity = nil
        }
    }

    var isHolding: Bool { activity != nil }
}

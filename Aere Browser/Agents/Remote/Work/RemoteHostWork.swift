//
//  RemoteHostWork.swift
//  Aere Browser
//
//  (Agents on other machines, 2026-12-29) This Mac as the one an agent of another Mac works on (docs/features/agents-on-other-machines.md):
//  whether that may be at all, one setting for all Macs that are connected, and the `sshd` of each `ssh` (`RemoteWorkSession`). A phone never
//  gets one.
//

import AereAgentKit
import Foundation

@MainActor
final class RemoteHostWork {
    static let shared = RemoteHostWork()
    static let ruleKey = "aere.machines.agentsHere"
    /// One Mac's agents may have this many commands here at once.
    static let maxSessions = 24

    private var sessions: [ObjectIdentifier: (device: String, session: RemoteWorkSession)] = [:]
    var count: Int { sessions.count }

    private init() {}

    // MARK: Whether

    /// "Always" counts only with this Mac's own word for it (`RemoteWorkWord`): any program of this user can write the setting.
    var rule: RemoteWorkRule {
        let defaults = AereSettings.shared.defaults
        guard let kept = defaults.string(forKey: Self.ruleKey) else { return .ask }
        guard let rule = RemoteWorkRule(rawValue: kept) else { return .never }
        guard rule == .always else { return rule }
        return RemoteMac.loadedIdentity.map { RemoteWorkWord.isAlways($0.id) } == true ? .always : .ask
    }

    /// Each session's keys. Not in the temporary folder (`RemoteWorkSession.init`).
    private static var folder: URL { AereAppController.shared.launchOptions.isolatedStorageRoot.appendingPathComponent("Agents/ssh-sessions", isDirectory: true) }

    /// At launch: whether an "Always" is the person's. And what the last sessions left, if Aere was gone before their `sshd` was.
    func follow() {
        if sessions.isEmpty { try? FileManager.default.removeItem(at: Self.folder) }
        guard AereSettings.shared.agentsEnabled, AereSettings.shared.defaults.string(forKey: Self.ruleKey) == RemoteWorkRule.always.rawValue else { return }
        Task { @MainActor in
            guard let identity = await RemoteMac.identity() else { return }
            RemoteWorkWord.read(identity.id) { RemoteHostWork.shared.changed() }
        }
    }

    func set(_ rule: RemoteWorkRule) {
        wanted = rule
        if rule != .always { keep(rule) }
        Task { @MainActor in
            guard let identity = await RemoteMac.identity(), self.wanted == rule else { return }
            guard rule == .always else { return RemoteWorkWord.takeBack(identity.id) }
            RemoteWorkWord.give(identity.id) { if self.wanted == rule { self.keep(rule) } }
        }
    }
    private var wanted: RemoteWorkRule?

    private func keep(_ rule: RemoteWorkRule) {
        AereSettings.shared.defaults.set(rule.rawValue, forKey: Self.ruleKey)
        changed()
    }

    private func changed() {
        RemoteHost.shared.connections.forEach { $0.followGrants() }
        NotificationCenter.default.post(name: RemoteHost.didChange, object: RemoteHost.shared)
    }

    /// Asked at every message of a stream.
    func mayWork(_ device: String) -> Bool {
        guard AereSettings.shared.agentsEnabled, RemoteHost.shared.isStillAllowed(device), rule != .never else { return false }
        return RemoteHost.shared.devices.first { $0.id == device }.map { !$0.isPhone && $0.isUnconfirmed != true } ?? false
    }

    /// What `device` hears of it. Nil: it is a phone, or this Mac has no `sshd`.
    func state(for device: String) -> RemoteWorkHere? {
        guard RemoteWorkSession.isHere, let known = RemoteHost.shared.devices.first(where: { $0.id == device }), !known.isPhone else { return nil }
        return RemoteWorkHere(rule: AereSettings.shared.agentsEnabled ? rule : .never, user: NSUserName())
    }

    // MARK: The commands

    func open(_ opening: RemoteWorkOpening, on end: RemoteBytesEnd, for device: String) -> RemoteBytesProblem? {
        guard sessions.values.count(where: { $0.device == device }) < Self.maxSessions, let session = RemoteWorkSession(opening, on: end, folder: Self.folder) else { return .refused }
        let id = ObjectIdentifier(session)
        sessions[id] = (device, session)
        session.onEnd = { [weak self] in self?.sessions[id] = nil }
        return nil
    }

    /// Aere quits: nothing of it goes on here without anyone to stop it.
    func endAll() { RemoteWorkSession.stopAll(sessions.values.map(\.session)) }
}

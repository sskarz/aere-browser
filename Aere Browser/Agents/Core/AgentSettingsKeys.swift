//
//  AgentSettingsKeys.swift
//  Aere Browser
//
//  (M18 Phase 0) The `aere.agents.*` settings (launch defaults suite, like every `AereSettings` key). Both are off by
//  default (owner, 2026-12-10). Changing one posts `AereSettings.didChangeNotification` and
//  `agentsEnabledDidChange` (the master switch only), which the agent areas observe to start or stop their work.
//

import Foundation

extension AereSettings {
    /// Settings ▸ Agents ▸ "Let coding agents use Aere". Off: nothing of Agents runs (no socket, no scripts, no
    /// timers).
    static let agentsEnabledKey = "aere.agents.enabled"
    /// "Let agents use my signed-in sessions": agent tabs may open in the user's own profile instead of the hidden
    /// Agent profile (each site still needs its own grant). Turning it on shows a consent card first (Agents/Settings);
    /// the answer's time is kept in `agentsSignedInConsentAtKey`.
    static let agentsUseSignedInSessionsKey = "aere.agents.useSignedInSessions"
    /// When the user agreed to the signed-in-sessions consent card (seconds since 1970), or absent.
    static let agentsSignedInConsentAtKey = "aere.agents.signedInConsentAt"
    /// Settings ▸ Agents ▸ "Let agents read a tab's console and network log" (agent tabs only, in memory, 200 entries /
    /// 64 KB per tab). ON by default; off = the driver adds no console script (`agentPageWorldScripts` returns none).
    static let agentsConsoleCaptureKey = "aere.agents.consoleCapture"
    /// Posted after the master switch changed (object: the settings; `userInfo["enabled"]`: Bool).
    static let agentsEnabledDidChange = Notification.Name("AereAgentsEnabledDidChange")
    /// Posted after "Let agents use my signed-in sessions" changed (object: the settings; `userInfo["enabled"]`: Bool).
    /// Off ends every session already using the user's profile (review round, #1685).
    static let agentsSignedInSessionsDidChange = Notification.Name("AereAgentsSignedInSessionsDidChange")

    var agentsEnabled: Bool { defaults.bool(forKey: Self.agentsEnabledKey) }

    func setAgentsEnabled(_ on: Bool) {
        guard on != agentsEnabled else { return }
        defaults.set(on, forKey: Self.agentsEnabledKey)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        NotificationCenter.default.post(name: Self.agentsEnabledDidChange, object: self, userInfo: ["enabled": on])
    }

    var agentsUseSignedInSessions: Bool { defaults.bool(forKey: Self.agentsUseSignedInSessionsKey) }

    /// Sets the switch; turning it on also records `consentAt` (the consent card's answer time). Off forgets it.
    func setAgentsUseSignedInSessions(_ on: Bool, consentAt: Date? = nil) {
        guard on != agentsUseSignedInSessions else { return }
        defaults.set(on, forKey: Self.agentsUseSignedInSessionsKey)
        if on, let consentAt {
            defaults.set(consentAt.timeIntervalSince1970, forKey: Self.agentsSignedInConsentAtKey)
        } else if !on {
            defaults.removeObject(forKey: Self.agentsSignedInConsentAtKey)
        }
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        NotificationCenter.default.post(name: Self.agentsSignedInSessionsDidChange, object: self, userInfo: ["enabled": on])
    }

    var agentsConsoleCapture: Bool { defaults.object(forKey: Self.agentsConsoleCaptureKey) as? Bool ?? true }

    func setAgentsConsoleCapture(_ on: Bool) {
        guard on != agentsConsoleCapture else { return }
        defaults.set(on, forKey: Self.agentsConsoleCaptureKey)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    var agentsSignedInConsentAt: Date? {
        (defaults.object(forKey: Self.agentsSignedInConsentAtKey) as? Double).map(Date.init(timeIntervalSince1970:))
    }

    /// The switch is on and the consent card was answered: only then may a session use the user's own profile.
    var agentsMayUseSignedInSessions: Bool { agentsUseSignedInSessions && agentsSignedInConsentAt != nil }
}

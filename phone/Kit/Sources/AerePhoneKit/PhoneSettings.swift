//
//  PhoneSettings.swift
//  AerePhoneKit
//
//  (iPhone, 2026-12-29) How the agents on a Mac work, seen and changed on the phone (docs/features/iphone-app.md). It is that Mac's, and
//  nothing of it is kept here.
//

import AereAgentKit
import Foundation

extension PhoneLink {
    /// Shown while the person looks at it. Until the task is cancelled.
    public func followSettings() async {
        settingsPages += 1
        if settingsPages == 1 { askForSettings() }
        defer {
            settingsPages -= 1
            if settingsPages == 0, takesSettings { ask(.settings(false)) }
        }
        while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
    }

    /// With what was just changed here. Nil: that Mac hasn't said, or doesn't say it to a phone yet.
    public var shownSettings: RemoteAgentSettings? { settings.map { goingSettings.reduce($0) { $0.with($1.change) } } }

    /// It is shown at once, and as it was if that Mac couldn't. Returns why.
    public func change(_ change: RemoteSettingChange) async -> String? {
        let id = UUID()
        goingSettings.removeAll { $0.change.isAbout(change) }
        goingSettings.append((id, change))
        let problem = await press { .changeSetting(id: $0, change) }
        // (Changed again meanwhile: that one's to say.)
        guard let at = goingSettings.firstIndex(where: { $0.id == id }) else { return nil }
        goingSettings.remove(at: at)
        return problem == unsure ? Self.unsureOfSetting : problem
    }

    /// A key goes to that Mac once, and is kept nowhere here. It may take that Mac a while to try it.
    public func change(_ change: RemoteKeyChange) async -> RemoteKeyAnswer {
        guard isOn, takesSettings else { return RemoteKeyAnswer(problem: "\(name) can\u{2019}t be reached now.") }
        let id = UUID().uuidString, seconds = 45 * second
        let answer = await withCheckedContinuation { continuation in
            keyAsks[id] = continuation
            ask(.changeKey(id: id, change))
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                self?.keyAsks.removeValue(forKey: id)?.resume(returning: nil)
            }
        }
        return answer ?? RemoteKeyAnswer(problem: "\(name) didn\u{2019}t answer. Look whether it is there before you try again.")
    }

    static var unsureOfSetting: String { "The connection dropped, so it may not have been changed." }

    func askForSettings() { if settingsPages > 0, takesSettings { ask(.settings(true)) } }
}

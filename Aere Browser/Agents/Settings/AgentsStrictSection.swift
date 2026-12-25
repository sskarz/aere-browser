//
//  AgentsStrictSection.swift
//  Aere Browser
//
//  (2026-12-24) Settings ▸ AI Agents ▸ `aere.settings.agents.strict` (key `aere.agents.strict`, off by default): the pages in
//  agents' tabs load nothing from sites the agent may not use (`AgentStrictMode`). A session follows the switch at its next
//  step (`AgentSafety.followStrictSetting`), one that rests at once: its page may be on screen.
//

import AppKit
import Foundation

extension AereSettings {
    static let agentsStrictKey = "aere.agents.strict"

    var agentsStrict: Bool { defaults.bool(forKey: Self.agentsStrictKey) }

    func setAgentsStrict(_ on: Bool) {
        guard on != agentsStrict else { return }
        defaults.set(on, forKey: Self.agentsStrictKey)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}

final class AgentsStrictSection: AgentsRowsSection {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var toggle: ScribbleToggle!
    private static let label = "Block other sites on agents’ pages"

    init() {
        super.init(title: "Strict mode", identifier: "aere.settings.agents.strictSection")
        toggle = ScribbleToggle(identifier: "aere.settings.agents.strict", label: Self.label, target: self, action: #selector(toggled))
        toggle.look = .onOff
        setRows([SettingsRowView(rowID: "aere.settings.agents.strict", label: Self.label, notes: [], controls: [toggle])])
        refresh()
    }

    override func refresh() { toggle.isOn = AereSettings.shared.agentsStrict }

    @objc private func toggled() {
        AereSettings.shared.setAgentsStrict(toggle.isOn)
        Task { for session in AgentSessionDirectory.sessions() { await AgentSafety.shared?.followStrictSetting(session) } }
    }
}

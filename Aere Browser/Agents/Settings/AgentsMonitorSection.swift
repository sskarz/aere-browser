//
//  AgentsMonitorSection.swift
//  Aere Browser
//
//  (M18b, stream monitor-view) Settings ▸ Agents ▸ "Agent monitor":
//    `aere.settings.agents.monitor`       the section
//    `aere.settings.agents.showMonitor`   "Show a floating monitor while an agent works" (key `aere.agents.showMonitor`,
//                                         ON by default). Off: no monitor panel or pill at all (an open one closes);
//                                         on again while a task runs: it comes back.
//    `aere.settings.agents.monitorNote`   what the monitor is, in one line
//

import AppKit
import Foundation

extension AereSettings {
    /// Settings ▸ Agents ▸ "Show a floating monitor while an agent works". ON by default.
    static let agentsShowMonitorKey = "aere.agents.showMonitor"

    var agentsShowMonitor: Bool { defaults.object(forKey: Self.agentsShowMonitorKey) as? Bool ?? true }

    func setAgentsShowMonitor(_ on: Bool) {
        guard on != agentsShowMonitor else { return }
        defaults.set(on, forKey: Self.agentsShowMonitorKey)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}

final class AgentsMonitorSection: AgentsRowsSection {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private(set) var toggle: ScribbleToggle!
    let noteLabel = SettingsText.note("Pause, stop or take over at any time.")

    init() {
        super.init(title: "Watch agents work", identifier: "aere.settings.agents.monitor")
        toggle = ScribbleToggle(identifier: "aere.settings.agents.showMonitor",
                                label: "Show a floating monitor while an agent works",
                                target: self, action: #selector(toggled))
        toggle.look = .onOff
        ScribbleLabels.identify(noteLabel, "aere.settings.agents.monitorNote")
        setRows([SettingsRowView(rowID: "aere.settings.agents.showMonitor", label: "Show a floating monitor while an agent works",
                                 notes: [noteLabel], controls: [toggle], tutorial: .agentMonitor)])
        refresh()
    }

    override func refresh() { toggle.isOn = AereSettings.shared.agentsShowMonitor }

    @objc private func toggled() { AereSettings.shared.setAgentsShowMonitor(toggle.isOn) }
}

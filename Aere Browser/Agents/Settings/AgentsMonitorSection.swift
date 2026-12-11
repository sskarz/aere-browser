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

final class AgentsMonitorSection: AgentsSectionView {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private(set) var toggle: ScribbleToggle!
    let toggleLabel = ScribbleLabels.body("Show a floating monitor while an agent works", size: 13, swatch: .ink,
                                          weight: .medium)
    let noteLabel = ScribbleLabels.body("A small picture-in-picture window shows the agent's tab live, its last step and "
                                        + "Take over / Pause / Stop. It is view-only: clicks on it never reach the page. "
                                        + "Fold it to a pill; it stays while a task runs.",
                                        size: 12, swatch: .inkSecondary)

    init() {
        super.init(title: "Agent monitor", identifier: "aere.settings.agents.monitor")
        toggle = ScribbleToggle(identifier: "aere.settings.agents.showMonitor",
                                label: "Show a floating monitor while an agent works",
                                target: self, action: #selector(toggled))
        AgentsLayout.wrap(noteLabel)
        AgentsLayout.wrap(toggleLabel)
        ScribbleLabels.identify(noteLabel, "aere.settings.agents.monitorNote")
        [toggle!, toggleLabel, noteLabel].forEach(addSubview)
        refresh()
    }

    override func refresh() { toggle.isOn = AereSettings.shared.agentsShowMonitor }

    @objc private func toggled() { AereSettings.shared.setAgentsShowMonitor(toggle.isOn) }

    override func height(forWidth width: CGFloat) -> CGFloat { plan(width: width, apply: false) }

    override func layout() {
        super.layout()
        _ = plan(width: bounds.width, apply: true)
    }

    private func plan(width: CGFloat, apply: Bool) -> CGFloat {
        var y: CGFloat = 0
        let headerHeight = ceil(headerLabel.fittingSize.height)
        if apply { headerLabel.frame = NSRect(x: 0, y: y, width: width, height: headerHeight) }
        y += headerHeight + 8
        let labelWidth = width - 28
        let labelHeight = max(AgentsLayout.height(of: toggleLabel, width: labelWidth), 18)
        if apply {
            toggle.frame = NSRect(x: -3, y: y, width: 24, height: 24)
            toggleLabel.frame = NSRect(x: 28, y: y + (24 - labelHeight) / 2, width: labelWidth, height: labelHeight)
        }
        y += 24 + 4
        let noteHeight = AgentsLayout.height(of: noteLabel, width: labelWidth)
        if apply { noteLabel.frame = NSRect(x: 28, y: y, width: labelWidth, height: noteHeight) }
        return y + noteHeight
    }
}

//
//  AgentsPageRows.swift
//  Aere Browser
//
//  (Agents redesign, PR 1) Two small parts of Settings ▸ AI Agents that are not sections of their own before:
//
//  "Browse with Aere" (`aere.settings.agents.browse`), the first row of "What agents can do": a line saying what it is
//  and a button with the number of sites agents may use:
//    `aere.settings.agents.browseNote`    what it means, in one line
//    `aere.settings.agents.sitesToggle`   "N sites ›" / "Hide sites" (value "shown" | "hidden", folded by default); it
//                                         unfolds the existing sites list (AgentsSitesSection) under the row
//
//  "Connect agents automatically" (`aere.settings.agents.autoConnectSection`), under "More": the switch
//  `aere.settings.agents.autoConnect` (`AgentConnectFlow.autoConnect`, on by default) and its note. Turning it on
//  connects every agent found on this Mac at once (the "Your agents" block does it, `AgentsConnectSection.connectFoundAgents`).
//

import AppKit
import Foundation

final class AgentsBrowseRow: AgentsRowsSection {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    let noteLabel = SettingsText.note("Agents browse in their own clearly marked tabs, only on the sites you allow. They ask before visiting a new one.")
    private(set) var sitesButton: ScribbleNSButton!
    /// Called when the sites button is pressed (the page folds or unfolds the sites list).
    var onToggleSites: (() -> Void)?
    private(set) var siteCount: Int?
    private(set) var sitesShown = false

    init() {
        super.init(title: "Browse with Aere", identifier: "aere.settings.agents.browse")
        ScribbleLabels.identify(noteLabel, "aere.settings.agents.browseNote")
        sitesButton = ScribbleNSButton.flat("Sites ›", identifier: "aere.settings.agents.sitesToggle", target: self,
                                            action: #selector(sitesPressed))
        setRows([SettingsRowView(rowID: "aere.settings.agents.sitesToggle", label: "Browse with Aere", notes: [noteLabel],
                                 controls: [sitesButton], tutorial: .agentTab)])
        update(count: nil, shown: false)
    }

    @objc private func sitesPressed() { onToggleSites?() }

    /// Shows the site count (nil while it hasn't loaded) and whether the list is unfolded.
    func update(count: Int?, shown: Bool) {
        siteCount = count
        sitesShown = shown
        let title: String
        if shown { title = "Hide sites" }
        else if let count { title = count == 1 ? "1 site ›" : "\(count) sites ›" }
        else { title = "Sites ›" }
        if sitesButton.title != title {
            sitesButton.title = title
            sitesButton.setAccessibilityLabel(title)
            sitesButton.invalidateIntrinsicContentSize()
            sitesButton.settingsHeightChanged()  // Its row makes room for it.
        }
        sitesButton.setAccessibilityValue(shown ? "shown" : "hidden")
    }
}

final class AgentsAutoConnectSection: AgentsRowsSection {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private(set) var autoToggle: ScribbleToggle!
    let autoNote = SettingsText.note("Aere connects every coding agent it finds on this Mac, so you never have to press Set it up. "
                                     + "One you disconnect stays that way until you connect it again.")
    /// Called after the switch is turned on (the page asks "Your agents" to connect what it found).
    var onTurnedOn: (() -> Void)?

    init() {
        super.init(title: "Connect agents automatically", identifier: "aere.settings.agents.autoConnectSection")
        autoToggle = ScribbleToggle(identifier: "aere.settings.agents.autoConnect", label: "Connect agents automatically",
                                    target: self, action: #selector(autoToggled))
        autoToggle.look = .onOff
        ScribbleLabels.identify(autoNote, "aere.settings.agents.autoConnectNote")
        setRows([SettingsRowView(rowID: "aere.settings.agents.autoConnect", label: "Connect agents automatically", notes: [autoNote],
                                 controls: [autoToggle])])
        refresh()
    }

    override func refresh() {
        autoToggle.isOn = AgentConnectFlow.autoConnect
        let available = AgentServices.shared.connectors != nil
        for view in [autoToggle!, autoNote] + rows as [NSView] { view.isHidden = !available }
    }

    @objc private func autoToggled() {
        AgentConnectFlow.autoConnect = autoToggle.isOn
        if autoToggle.isOn { onTurnedOn?() }
    }
}

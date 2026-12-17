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

final class AgentsBrowseRow: AgentsSectionView {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    let titleLabel = ScribbleLabels.body("Browse with Aere", size: 13, swatch: .ink, weight: .medium)
    let noteLabel = ScribbleLabels.body("Agents browse in their own clearly marked tabs, only on the sites you allow. "
                                        + "They ask before visiting a new one.", size: 12, swatch: .inkSecondary)
    private(set) var sitesButton: ScribbleNSButton!
    /// Called when the sites button is pressed (the page folds or unfolds the sites list).
    var onToggleSites: (() -> Void)?
    private(set) var siteCount: Int?
    private(set) var sitesShown = false

    init() {
        super.init(title: "Browse with Aere", identifier: "aere.settings.agents.browse")
        showsHeader = false
        ScribbleLabels.identify(noteLabel, "aere.settings.agents.browseNote")
        AgentsLayout.wrap(noteLabel)
        sitesButton = ScribbleNSButton.make("Sites ›", identifier: "aere.settings.agents.sitesToggle", target: self,
                                            action: #selector(sitesPressed))
        [titleLabel, noteLabel, sitesButton!].forEach(addSubview)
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
            relayout()
        }
        sitesButton.setAccessibilityValue(shown ? "shown" : "hidden")
    }

    override func height(forWidth width: CGFloat) -> CGFloat { plan(width: width, apply: false) }

    override func layout() {
        super.layout()
        _ = plan(width: bounds.width, apply: true)
    }

    private func plan(width: CGFloat, apply: Bool) -> CGFloat {
        let button = sitesButton.intrinsicContentSize
        let buttonWidth = button.width + 6
        let buttonHeight = max(button.height, 28)
        let textWidth = max(60, width - buttonWidth - 16)
        let titleHeight = ceil(titleLabel.fittingSize.height)
        let noteHeight = AgentsLayout.height(of: noteLabel, width: textWidth)
        if apply {
            titleLabel.frame = NSRect(x: 0, y: 0, width: textWidth, height: titleHeight)
            noteLabel.frame = NSRect(x: 0, y: titleHeight + 2, width: textWidth, height: noteHeight)
            sitesButton.frame = NSRect(x: width - buttonWidth, y: 0, width: buttonWidth, height: buttonHeight)
        }
        return max(titleHeight + 2 + noteHeight, buttonHeight)
    }
}

final class AgentsAutoConnectSection: AgentsSectionView {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private(set) var autoToggle: ScribbleToggle!
    let autoLabel = ScribbleLabels.body("Connect agents automatically", size: 13, swatch: .ink, weight: .medium)
    let autoNote = ScribbleLabels.body("Aere connects every coding agent it finds on this Mac, so you never have to press Set it up. "
                                       + "One you disconnect stays that way until you connect it again.",
                                       size: 12, swatch: .inkSecondary)
    /// Called after the switch is turned on (the page asks "Your agents" to connect what it found).
    var onTurnedOn: (() -> Void)?

    init() {
        super.init(title: "Connect agents automatically", identifier: "aere.settings.agents.autoConnectSection")
        showsHeader = false
        autoToggle = ScribbleToggle(identifier: "aere.settings.agents.autoConnect", label: "Connect agents automatically",
                                    target: self, action: #selector(autoToggled))
        AgentsLayout.wrap(autoNote)
        ScribbleLabels.identify(autoNote, "aere.settings.agents.autoConnectNote")
        [autoToggle!, autoLabel, autoNote].forEach(addSubview)
        refresh()
    }

    override func refresh() {
        autoToggle.isOn = AgentConnectFlow.autoConnect
        let available = AgentServices.shared.connectors != nil
        for view in [autoToggle!, autoLabel, autoNote] as [NSView] { view.isHidden = !available }
    }

    @objc private func autoToggled() {
        AgentConnectFlow.autoConnect = autoToggle.isOn
        if autoToggle.isOn { onTurnedOn?() }
    }

    override func height(forWidth width: CGFloat) -> CGFloat { plan(width: width, apply: false) }

    override func layout() {
        super.layout()
        _ = plan(width: bounds.width, apply: true)
    }

    private func plan(width: CGFloat, apply: Bool) -> CGFloat {
        guard !autoToggle.isHidden else { return 0 }
        let labelHeight = ceil(autoLabel.fittingSize.height)
        if apply {
            autoToggle.frame = NSRect(x: -3, y: 0, width: 24, height: 24)
            autoLabel.frame = NSRect(x: 28, y: (24 - labelHeight) / 2, width: width - 28, height: labelHeight)
        }
        let noteHeight = AgentsLayout.height(of: autoNote, width: width - 28)
        if apply { autoNote.frame = NSRect(x: 28, y: 28, width: width - 28, height: noteHeight) }
        return 28 + noteHeight
    }
}

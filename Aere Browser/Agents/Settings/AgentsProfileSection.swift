//
//  AgentsProfileSection.swift
//  Aere Browser
//
//  (M18 Phase 4, settings-ui) Settings ▸ Agents ▸ "Agent profile and signed-in sessions" and ▸ "Console capture".
//
//    `aere.settings.agents.profile`              the section
//    `aere.settings.agents.profileNote`          agents work in a hidden Agent profile with nothing signed in
//    `aere.settings.agents.signedInSessions`     "Let agents use my signed-in sessions" (key `aere.agents.useSignedInSessions`)
//    `aere.settings.agents.consentCard`          shown when the switch is turned on: `consentAgree` / `consentCancel`,
//                                                guarded for 0.5 s; Agree stores the time (`aere.agents.signedInConsentAt`)
//    `aere.settings.agents.consentInfo`          "You agreed on …" while the switch is on
//
//    `aere.settings.agents.console`              the section
//    `aere.settings.agents.consoleCapture`       "Let agents read a tab's console and network log" (key
//                                                `aere.agents.consoleCapture`, ON by default)
//    `aere.settings.agents.consoleNote`
//
//  Turning the signed-in switch on never changes the setting by itself: the switch stays off until Agree. Turning it off
//  needs no card and forgets the time. Each site still needs its own grant.
//

import AppKit
import Foundation

final class AgentsProfileSection: AgentsSectionView {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private(set) var toggle: ScribbleToggle!
    let toggleLabel = ScribbleLabels.body("Let agents use my signed-in sessions", size: 13, swatch: .ink, weight: .medium)
    let noteLabel = ScribbleLabels.body("By default agents work in their own hidden Agent profile: no cookies, no logins, no history of yours. "
                                        + "Each site still needs your permission below.",
                                        size: 12, swatch: .inkSecondary)
    let infoLabel = AgentsLayout.valueLabel(size: 11.5)
    let card: AgentsInlineCardView

    init() {
        card = AgentsInlineCardView(identifier: "aere.settings.agents.consentCard", primaryID: "aere.settings.agents.consentAgree",
                                    primaryTitle: "Agree", secondaryID: "aere.settings.agents.consentCancel", secondaryTitle: "Cancel")
        super.init(title: "Agent profile and signed-in sessions", identifier: "aere.settings.agents.profile")
        toggle = ScribbleToggle(identifier: "aere.settings.agents.signedInSessions", label: "Let agents use my signed-in sessions",
                                target: self, action: #selector(toggled))
        AgentsLayout.wrap(noteLabel)
        AgentsLayout.wrap(infoLabel)
        AgentsLayout.wrap(toggleLabel)
        ScribbleLabels.identify(noteLabel, "aere.settings.agents.profileNote")
        AgentsLayout.expose(infoLabel, "aere.settings.agents.consentInfo", value: "")
        card.titleLabel.stringValue = "Let agents act as you?"
        card.bodyLabel.stringValue = "An agent you connect will be able to use your signed-in tabs and act as you on the sites you grant. "
            + "Each site still needs its own grant, and you can pause or stop an agent at any time."
        card.detailLabel.stringValue = ""
        card.primaryButton.title = "Agree"
        card.onPrimary = { [weak self] in self?.agree() }
        card.onSecondary = { [weak self] in self?.cancel() }
        [toggle!, toggleLabel, noteLabel, infoLabel, card].forEach(addSubview)
        refresh()
    }

    override func refresh() {
        let settings = AereSettings.shared
        toggle.isOn = settings.agentsUseSignedInSessions
        if settings.agentsUseSignedInSessions, let at = settings.agentsSignedInConsentAt {
            infoLabel.stringValue = "You agreed on \(at.formatted(date: .abbreviated, time: .shortened))."
        } else {
            infoLabel.stringValue = ""
        }
        infoLabel.expose(value: infoLabel.stringValue)
        relayout()
    }

    @objc private func toggled() {
        let settings = AereSettings.shared
        guard agentsOn else { toggle.isOn = settings.agentsUseSignedInSessions; return }
        if toggle.isOn {
            // Not on until the user agrees.
            toggle.isOn = settings.agentsUseSignedInSessions
            guard !settings.agentsUseSignedInSessions, card.isHidden else { return }
            card.present()
            relayout()
            reveal(card)
        } else {
            card.dismiss()
            settings.setAgentsUseSignedInSessions(false)
            relayout()
        }
    }

    private func agree() {
        // Only an open card can be agreed to: a second Agree (double click, a stale press) must not move the consent time.
        guard !card.isHidden, agentsOn else { return }
        guard !AereSettings.shared.agentsUseSignedInSessions else { card.dismiss(); refresh(); return }
        AereSettings.shared.setAgentsUseSignedInSessions(true, consentAt: Date())
        card.dismiss()
        refresh()
    }

    private func cancel() {
        card.dismiss()
        toggle.isOn = AereSettings.shared.agentsUseSignedInSessions
        relayout()
    }

    override func setAgentsOn(_ on: Bool) {
        if !on { card.dismiss() }
        super.setAgentsOn(on)
    }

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
        for label in [noteLabel, infoLabel] {
            let height = AgentsLayout.height(of: label, width: labelWidth)
            guard height > 0 else { continue }
            if apply { label.frame = NSRect(x: 28, y: y, width: labelWidth, height: height) }
            y += height + 4
        }
        if !card.isHidden {
            let height = card.height(forWidth: width)
            if apply { card.frame = NSRect(x: 0, y: y + 4, width: width, height: height) }
            y += height + 8
        }
        return y
    }
}

final class AgentsConsoleSection: AgentsSectionView {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private(set) var toggle: ScribbleToggle!
    let toggleLabel = ScribbleLabels.body("Let agents read a tab's console and network log", size: 13, swatch: .ink, weight: .medium)
    let noteLabel = ScribbleLabels.body("Helps an agent debug a page you gave it. Kept in memory only, for agent tabs only, and "
                                        + "dropped when the agent lets go of the tab. Turning it off stops the capture at once.",
                                        size: 12, swatch: .inkSecondary)

    init() {
        super.init(title: "Console capture", identifier: "aere.settings.agents.console")
        toggle = ScribbleToggle(identifier: "aere.settings.agents.consoleCapture", label: "Let agents read a tab's console and network log",
                                target: self, action: #selector(toggled))
        AgentsLayout.wrap(noteLabel)
        AgentsLayout.wrap(toggleLabel)
        ScribbleLabels.identify(noteLabel, "aere.settings.agents.consoleNote")
        [toggle!, toggleLabel, noteLabel].forEach(addSubview)
        refresh()
    }

    override func refresh() { toggle.isOn = AereSettings.shared.agentsConsoleCapture }

    @objc private func toggled() { AereSettings.shared.setAgentsConsoleCapture(toggle.isOn) }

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

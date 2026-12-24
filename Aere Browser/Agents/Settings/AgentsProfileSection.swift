//
//  AgentsProfileSection.swift
//  Aere Browser
//
//  (M18 Phase 4, settings-ui) Settings ▸ Agents ▸ "Agent profile and signed-in sessions". (Agents redesign PR 1) The
//  "Developer tools" section (console capture switch) that lived here is gone: capture keeps its default (on) and any
//  choice already stored (`AereSettings.agentsConsoleCapture`).
//
//    `aere.settings.agents.profile`              the section
//    `aere.settings.agents.profileNote`          agents work in a hidden Agent profile with nothing signed in
//    `aere.settings.agents.signedInSessions`     "Let agents use my signed-in sessions" (key `aere.agents.useSignedInSessions`)
//    `aere.settings.agents.consentCard`          shown when the switch is turned on: `consentAgree` / `consentCancel`,
//                                                guarded for 0.5 s; Agree stores the time (`aere.agents.signedInConsentAt`)
//    `aere.settings.agents.consentInfo`          "You agreed on …" while the switch is on
//
//  Turning the signed-in switch on never changes the setting by itself: the switch stays off until Agree. Turning it off
//  needs no card and forgets the time. Each site still needs its own grant.
//

import AppKit
import Foundation

final class AgentsProfileSection: AgentsRowsSection {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private(set) var toggle: ScribbleToggle!
    let noteLabel = SettingsText.note(AgentsProfileSection.offNote)
    private static let offNote = "While this is off, agents use a separate, empty profile. Turning it on asks you first."
    private static let onNote = "Agents use the sites you’re signed in to. Each site still asks you first."
    let infoLabel = AgentsLayout.valueLabel(swatch: .settingsInkSecondary)
    let card: AgentsInlineCardView

    init() {
        card = AgentsInlineCardView(identifier: "aere.settings.agents.consentCard", primaryID: "aere.settings.agents.consentAgree",
                                    primaryTitle: "Agree", secondaryID: "aere.settings.agents.consentCancel", secondaryTitle: "Cancel")
        super.init(title: "Your logins", identifier: "aere.settings.agents.profile")
        toggle = ScribbleToggle(identifier: "aere.settings.agents.signedInSessions", label: "Let agents use my signed-in sessions",
                                target: self, action: #selector(toggled))
        toggle.look = .onOff
        AgentsLayout.wrap(infoLabel)
        ScribbleLabels.identify(noteLabel, "aere.settings.agents.profileNote")
        AgentsLayout.expose(infoLabel, "aere.settings.agents.consentInfo", value: "")
        card.titleLabel.stringValue = "Let agents act as you?"
        card.bodyLabel.stringValue = "An agent you connect will be able to use your signed-in tabs and act as you on the sites you grant. "
            + "Each site still needs its own grant, and you can pause or stop an agent at any time."
        card.detailLabel.stringValue = ""
        card.primaryButton.title = "Agree"
        card.onPrimary = { [weak self] in self?.agree() }
        card.onSecondary = { [weak self] in self?.cancel() }
        setRows([SettingsRowView(rowID: "aere.settings.agents.signedInSessions", label: "Let agents use my signed-in sessions",
                                 notes: [noteLabel, infoLabel], controls: [toggle], detail: card)])
        refresh()
    }

    override func refresh() {
        let settings = AereSettings.shared
        toggle.isOn = settings.agentsUseSignedInSessions
        noteLabel.stringValue = settings.agentsUseSignedInSessions ? Self.onNote : Self.offNote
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
            // The group makes room for the question in its next layout: only then is its place known.
            revealAfterLayout(card)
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
}

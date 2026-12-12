//
//  AgentsOnboardingRow.swift
//  Aere Browser
//
//  (M18 Phase 4, settings-ui) The onboarding Customize step's extra row: "Use your coding agents in Aere".
//    `aere.onboarding.agentsToggle`   off by default
//    `aere.onboarding.agentsNote`     says it opens Settings ▸ Agents next and doesn't sign you in to anything
//  An `OnboardingExtraRow`, registered in `OnboardingCustomizePanel.extraRowFactories` by
//  `AgentSettingsFeature.install()`. `onboardingDidFinish(completed:)` runs after the first-run browser window opened
//  (and on replays too, where it turns agents on the same way).
//
//  (2026-12-12) With the toggle on, the tour gets its own agents step after Customize (`AgentsOnboardingStep`), where
//  the agents are found and connected; Settings no longer opens at the end. Skipping, or finishing with the toggle off,
//  changes nothing.
//
//  (Agent setup, beta 20) Owner's rule: an agent that isn't fully set up gets set up. So finishing with the toggle on also
//  starts, in the background, the setup of agents this Mac already has that aren't ready to chat (Claude Code without its
//  chat adapter, and Aere's own Node.js when the Mac has none new enough): `AgentPaneLaunching.setUpAgentsAlreadyHere()`.
//  It never installs an agent the person doesn't have; those install with one press in the Agent pane. Settings ▸ AI
//  Agents, which opens next, shows the progress (it joins the same setup).
//

import AppKit
import Foundation

@MainActor
final class AgentsOnboardingRow: NSObject, OnboardingExtraRow {
    private let content: AgentsOnboardingRowView
    var view: NSView { content }
    var toggle: ScribbleToggle { content.toggle }
    var isOn: Bool { content.toggle.isOn }

    static func makeRow() -> AgentsOnboardingRow { AgentsOnboardingRow() }

    var onChange: (() -> Void)?
    var wantsAgentsStep: Bool { content.toggle.isOn }

    override init() {
        content = AgentsOnboardingRowView(frame: .zero)
        super.init()
        content.toggle.target = self
        content.toggle.action = #selector(toggled)
    }

    @objc private func toggled() { onChange?() }

    func height(forWidth width: CGFloat) -> CGFloat { content.height(forWidth: width) }

    func onboardingDidFinish(completed: Bool) {
        guard completed, content.toggle.isOn else { return }
        AereSettings.shared.setAgentsEnabled(true)
        if let launcher = AgentPaneServices.launcher {
            setUpTask = Task { await launcher.setUpAgentsAlreadyHere() }
        }
    }

    /// The background setup started by finishing onboarding (tests wait on it).
    private(set) var setUpTask: Task<Void, Never>?
}

final class AgentsOnboardingRowView: NSView {
    let toggle: ScribbleToggle
    let label = ScribbleLabels.body("Use your coding agents in Aere", size: 13, swatch: .ink, weight: .medium)
    let note = ScribbleLabels.body("Next, Aere finds the agents on this Mac and sets them up. They only get the sites you allow.",
                                   size: 12, swatch: .inkSecondary)

    override init(frame frameRect: NSRect) {
        toggle = ScribbleToggle(identifier: "aere.onboarding.agentsToggle", label: "Use your coding agents in Aere")
        super.init(frame: frameRect)
        ScribbleLabels.identify(note, "aere.onboarding.agentsNote")
        note.lineBreakMode = .byWordWrapping
        note.maximumNumberOfLines = 4
        [toggle, label, note].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    func height(forWidth width: CGFloat) -> CGFloat { plan(width: width, apply: false) }

    override func layout() {
        super.layout()
        _ = plan(width: bounds.width, apply: true)
    }

    private func plan(width: CGFloat, apply: Bool) -> CGFloat {
        let textWidth = width - 32
        let labelHeight = ceil(label.fittingSize.height)
        note.preferredMaxLayoutWidth = textWidth
        let noteHeight = ceil(note.sizeThatFits(NSSize(width: textWidth, height: .greatestFiniteMagnitude)).height)
        if apply {
            toggle.frame = NSRect(x: 0, y: 0, width: 24, height: 24)
            label.frame = NSRect(x: 32, y: (24 - labelHeight) / 2, width: textWidth, height: labelHeight)
            note.frame = NSRect(x: 32, y: 28, width: textWidth, height: noteHeight)
        }
        return 28 + noteHeight
    }
}

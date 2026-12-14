//
//  AgentsOnboardingStep.swift
//  Aere Browser
//
//  (2026-12-12) The onboarding tour's agents step, after Customize, shown only when "Use your coding agents in Aere" is
//  on there (`AgentsOnboardingRow.wantsAgentsStep`). Sanskar: set agents up in onboarding, auto-detect them, and let
//  the person either connect everything found or pick.
//    `aere.onboarding.agents`                    the panel
//    `aere.onboarding.agents.mode.all`           "Connect every agent on this Mac" (picked by default; value "selected")
//    `aere.onboarding.agents.mode.pick`          "Let me pick"
//    `aere.onboarding.agents.row.<target>`       one agent found here: its hand-drawn logo, name, status
//    `aere.onboarding.agents.use.<target>`       its checkbox (only changeable under "Let me pick")
//    `aere.onboarding.agents.missing`            the agents not on this Mac, in one line
//    `aere.onboarding.agents.status`             what's happening ("Looking for agents…", "Connecting Codex…")
//  Under Codex sits its ChatGPT sign-in (the same view as in Settings), so it can be signed in right here.
//  Next connects the picked agents (`AgentConnectFlow`), then moves on. "Connect every agent" also leaves
//  `AgentConnectFlow.autoConnect` on, so agents installed later connect by themselves; "Let me pick" turns it off.
//  Looking for agents needs Agents on: the step turns them on when it shows (the Customize toggle was the go-ahead) and
//  back off if the tour is skipped or the toggle is turned off again.
//

import AppKit
import Foundation

@MainActor
final class AgentsOnboardingStep: NSObject, OnboardingAgentsStep {
    static func make() -> OnboardingAgentsStep { AgentsOnboardingStep() }

    private let panel = AgentsOnboardingStepView(frame: .zero)
    var view: NSView { panel }

    private var statuses: [AgentConnectTargetStatus] = []
    private var connectAll = true
    private var picked: Set<AgentConnectTarget> = []
    private var enabledByStep = false
    private var loadGeneration = 0

    override init() {
        super.init()
        panel.allButton.target = self
        panel.allButton.action = #selector(allPressed)
        panel.pickButton.target = self
        panel.pickButton.action = #selector(pickPressed)
        render()
    }

    func willShow() {
        if !AereSettings.shared.agentsEnabled {
            AereSettings.shared.setAgentsEnabled(true)
            enabledByStep = true
        }
        load()
    }

    private func load() {
        guard let connectors = AgentServices.shared.connectors else {
            panel.setStatus("Connecting agents isn't available in this build.")
            return
        }
        loadGeneration += 1
        let generation = loadGeneration
        panel.setStatus("Looking for agents on this Mac…")
        Task { [weak self] in
            // (2026-12-13) Both detections first, then one merge (`AereAgentRoster.merge`), and the rows and the "Not on this
            // Mac" line both come from it. Before, the rows came from the connector alone (Codex's config folder) and the
            // line from the roster (no `codex` program), so a Mac with ~/.codex but no Codex said "Codex: Found on this
            // Mac" right above "Not on this Mac: Codex". Same agents, names, order and states as Settings and the pane.
            let list = await connectors.targets()
            let launcher = AgentPaneServices.launcher
            let choices: [AgentPaneAgentChoice]?
            if let override = AgentPaneServices.testChoicesOverride {
                choices = override
            } else {
                choices = await launcher?.choices()
            }
            guard let self, generation == self.loadGeneration else { return }
            self.statuses = list.filter { AgentConnectTarget.allCases.contains($0.target) }
            self.listings = AereAgentRoster.merge(choices: choices, statuses: list,
                                                  trustsChoices: AereAgentRoster.trustsChoices(from: launcher))
            AereAgentRoster.lastSeen = self.listings
            AereAgentRoster.lastStatuses = list
            if self.connectAll { self.picked = Set(self.found.map(\.target)) }
            self.panel.setStatus("")
            self.render()
        }
    }

    private var listings: [AereAgentListing]?

    /// The agents that get a row: here by the roster (`isHere`) and connectable by this step. Their connector status
    /// says whether they're connected already.
    private var found: [AgentConnectTargetStatus] {
        guard let listings else { return [] }
        return listings.filter(\.state.isHere).compactMap { listing in
            guard let target = listing.agent.connectTarget else { return nil }
            return statuses.first { $0.target == target }
                ?? AgentConnectTargetStatus(target: target, isInstalled: true, isConnected: listing.state.connected ?? false)
        }
    }

    @objc private func allPressed() {
        connectAll = true
        picked = Set(found.map(\.target))
        render()
    }

    @objc private func pickPressed() {
        connectAll = false
        render()
    }

    @objc private func usePressed(_ sender: ScribbleToggle) {
        guard !connectAll, let target = AgentConnectTarget.allCases.first(where: { "aere.onboarding.agents.use.\($0.rawValue)" == sender.identifier?.rawValue })
        else { return }
        if sender.isOn { picked.insert(target) } else { picked.remove(target) }
        render()
    }

    private func render() {
        panel.allButton.isCircled = connectAll
        panel.pickButton.isCircled = !connectAll
        panel.allButton.setAccessibilityValue(connectAll ? "selected" : "")
        panel.pickButton.setAccessibilityValue(connectAll ? "" : "selected")
        panel.setAgents(found, picked: picked, editable: !connectAll, target: self, action: #selector(usePressed(_:)))
        // Every agent once: a row (here), the "Not on this Mac" line, or a note (here but not connectable). Nothing until
        // both detections are in.
        guard let listings else { return panel.setMissing(nil, nothingFound: false) }
        let missing = listings.filter { $0.state.presence == .notOnMac }.map(\.agent.displayName)
        // Here, but not something this step can connect (GitHub Copilot): say what it does instead.
        let notes = listings.filter { $0.state.isHere && $0.agent.connectTarget == nil }.compactMap(\.agent.browseLimitation)
        let nothingHere = !listings.contains { $0.state.isHere }
        panel.setMissing(missing, nothingFound: nothingHere, notes: notes)
    }

    // MARK: Next

    func commit(_ done: @escaping () -> Void) {
        AgentConnectFlow.autoConnect = connectAll
        // (2026-12-14) A /tmp or build-folder copy records the choice but never rewrites the person's agent settings:
        // clicking through onboarding in a test build pointed every agent at a copy that was deleted soon after. Ticking
        // agents here is a press, so a Dev app installed in ~/Applications still connects them.
        guard AgentConnectPolicy.current.mayWriteAgentSettings else { return done() }
        guard let connectors = AgentServices.shared.connectors else { return done() }
        let targets = found.filter { picked.contains($0.target) && !$0.isConnected }.map(\.target)
        guard !targets.isEmpty else { return done() }
        var finished = false
        func finish() {
            guard !finished else { return }
            finished = true
            done()
        }
        // Never hold the tour for long: whatever is still connecting carries on, and Settings shows how it went.
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { finish() }
        Task { [weak self] in
            var problems: [String] = []
            for target in targets {
                self?.panel.setStatus("Connecting \(target.displayName)…")
                AgentConnectFlow.autoTried.insert(target)
                do {
                    if let skill = try await AgentConnectFlow.connect(target, using: connectors) {
                        problems.append("\(target.displayName): \(skill)")
                    }
                    self?.panel.markConnected(target)
                } catch {
                    problems.append("\(target.displayName): \(AgentConnectFlow.describe(error))")
                }
            }
            self?.panel.setStatus(problems.isEmpty ? "All set." : "Some agents need another try in Settings ▸ AI Agents.")
            finish()
        }
    }

    func onboardingDidFinish(completed: Bool) {
        // The tour was skipped or the agents toggle turned off again: put Agents back as they were.
        if !completed, enabledByStep { AereSettings.shared.setAgentsEnabled(false) }
    }
}

// MARK: - View

final class AgentsOnboardingStepView: NSView {
    let allButton = ScribbleNSButton.make("Connect every agent on this Mac", identifier: "aere.onboarding.agents.mode.all",
                                          target: nil, action: nil)
    let pickButton = ScribbleNSButton.make("Let me pick", identifier: "aere.onboarding.agents.mode.pick", target: nil, action: nil)
    let modeNote = ScribbleLabels.body("Recommended. Agents you install later connect by themselves too.", size: 12, swatch: .inkSecondary)
    private var rows: [(target: AgentConnectTarget, logo: AgentBrandLogoView, name: NSTextField, status: NSTextField,
                        use: ScribbleToggle)] = []
    private let accounts = AgentAccountsSectionView(frame: .zero)
    let missingLabel = ScribbleLabels.body("", size: 12, swatch: .inkSecondary)
    let statusLabel = ScribbleLabels.body("", size: 12.5, swatch: .inkSecondary, weight: .medium)
    private var connected: Set<AgentConnectTarget> = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.onboarding.agents", label: "Set up your agents")
        ScribbleLabels.identify(missingLabel, "aere.onboarding.agents.missing")
        ScribbleLabels.identify(statusLabel, "aere.onboarding.agents.status")
        for label in [modeNote, missingLabel, statusLabel] {
            label.lineBreakMode = .byWordWrapping
            label.maximumNumberOfLines = 0
        }
        accounts.isHidden = true
        accounts.onNeedsRelayout = { [weak self] in self?.needsLayout = true }
        [allButton, pickButton, modeNote, accounts, missingLabel, statusLabel].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    func setStatus(_ text: String) {
        statusLabel.stringValue = text
        statusLabel.setAccessibilityValue(text)
        needsLayout = true
    }

    func markConnected(_ target: AgentConnectTarget) {
        connected.insert(target)
        if let row = rows.first(where: { $0.target == target }) { row.status.stringValue = "✓ Connected" }
    }

    func setAgents(_ found: [AgentConnectTargetStatus], picked: Set<AgentConnectTarget>, editable: Bool, target: AnyObject,
                   action: Selector) {
        if found.map(\.target) != rows.map(\.target) {
            for row in rows { [row.logo, row.name, row.status, row.use].forEach { $0.removeFromSuperview() } }
            rows = found.map { status in
                let raw = status.target.rawValue
                let logo = AgentBrandLogoView(logo: AgentBrandLogo.forAgent(raw), size: 34)
                let name = ScribbleLabels.body(status.target.displayName, size: 15, swatch: .ink, weight: .semibold)
                ScribbleLabels.identify(name, "aere.onboarding.agents.row.\(raw)", label: status.target.displayName)
                let line = ScribbleLabels.body("", size: 12, swatch: .inkSecondary)
                let use = ScribbleToggle(identifier: "aere.onboarding.agents.use.\(raw)", label: "Connect \(status.target.displayName)",
                                         target: target, action: action)
                [logo, name, line, use].forEach(addSubview)
                return (status.target, logo, name, line, use)
            }
        }
        for row in rows {
            let status = found.first { $0.target == row.target }
            row.use.isOn = picked.contains(row.target)
            row.use.isEnabled = editable
            row.status.stringValue = (status?.isConnected == true || connected.contains(row.target)) ? "✓ Already connected"
                : row.target == .codex ? "Found on this Mac · uses your ChatGPT plan" : "Found on this Mac"
        }
        // Codex signs in with ChatGPT: offer it right here.
        let hasCodex = rows.contains { $0.target == .codex }
        accounts.isHidden = !hasCodex
        if hasCodex { accounts.refresh() }
        needsLayout = true
    }

    func setMissing(_ names: [String]?, nothingFound: Bool, notes: [String] = []) {
        if nothingFound {
            let installable = AereAgent.allCases.map(\.displayName)
            let list = installable.dropLast().joined(separator: ", ") + " or " + (installable.last ?? "")
            missingLabel.stringValue = "Aere didn't find a coding agent on this Mac. You can set up \(list) with one click in "
                + "Settings ▸ AI Agents whenever you like."
        } else if let names, !names.isEmpty {
            missingLabel.stringValue = "Not on this Mac: \(names.joined(separator: ", ")). You can set them up later in Settings ▸ AI Agents."
        } else {
            missingLabel.stringValue = ""
        }
        if !notes.isEmpty {
            missingLabel.stringValue = ([missingLabel.stringValue] + notes).filter { !$0.isEmpty }.joined(separator: " ")
        }
        allButton.isHidden = nothingFound
        pickButton.isHidden = nothingFound
        modeNote.isHidden = nothingFound
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard bounds.width > 100 else { return }
        let width = min(bounds.width, 600)
        let x0 = (bounds.width - width) / 2
        var y: CGFloat = 8
        if !allButton.isHidden {
            let all = allButton.intrinsicContentSize
            let pick = pickButton.intrinsicContentSize
            allButton.frame = NSRect(x: x0, y: y, width: all.width + 8, height: all.height)
            pickButton.frame = NSRect(x: allButton.frame.maxX + 12, y: y, width: pick.width + 8, height: pick.height)
            y += all.height + 6
            modeNote.preferredMaxLayoutWidth = width
            let h = modeNote.fittingSize.height
            modeNote.frame = NSRect(x: x0 + 2, y: y, width: width, height: h)
            y += h + 22
        }
        let rowHeight: CGFloat = 54
        for row in rows {
            row.logo.frame = NSRect(x: x0, y: y + (rowHeight - 34) / 2, width: 34, height: 34)
            row.use.frame = NSRect(x: x0 + width - 24, y: y + (rowHeight - 24) / 2, width: 24, height: 24)
            let textX = x0 + 50
            let textWidth = width - 50 - 36
            let nameHeight = ceil(row.name.fittingSize.height)
            let statusHeight = ceil(row.status.fittingSize.height)
            let top = y + (rowHeight - nameHeight - statusHeight - 2) / 2
            row.name.frame = NSRect(x: textX, y: top, width: textWidth, height: nameHeight)
            row.status.frame = NSRect(x: textX, y: top + nameHeight + 2, width: textWidth, height: statusHeight)
            y += rowHeight
            if row.target == .codex, !accounts.isHidden {
                let h = accounts.height(forWidth: width - 50)
                accounts.frame = NSRect(x: textX, y: y - 4, width: width - 50, height: h)
                y += h + 4
            }
        }
        if !missingLabel.stringValue.isEmpty {
            y += 10
            missingLabel.preferredMaxLayoutWidth = width
            let h = missingLabel.fittingSize.height
            missingLabel.frame = NSRect(x: x0, y: y, width: width, height: h)
            y += h
        } else {
            missingLabel.frame = .zero
        }
        y += 14
        statusLabel.preferredMaxLayoutWidth = width
        statusLabel.frame = NSRect(x: x0, y: y, width: width, height: statusLabel.stringValue.isEmpty ? 0 : statusLabel.fittingSize.height)
    }
}

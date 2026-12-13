//
//  AgentsInstalledSection.swift
//  Aere Browser
//
//  (M18 Phase 4, settings-ui) Settings ▸ Agents ▸ "Installed agents": which coding-agent programs `AgentDetector` finds.
//    `aere.settings.agents.installed`            the section
//    `aere.settings.agents.detectRefresh`        "Check again"
//    `aere.settings.agents.detectStatus`         value: idle | checking | done | shellFailed
//    `aere.settings.agents.detected.<name>`      one per program; accessibility value "found:<path>" / "missing" /
//                                                "checking" / "unknown" (not looked yet)
//    `aere.settings.agents.detectNote`           why the login shell is asked
//  Detection runs only while the page is in a window and the master switch is on (the page calls `setAgentsOn`), once
//  per show and again after 30 s or on the button; a result that arrives after the switch went off is dropped.
//

import AppKit
import Foundation

final class AgentsInstalledSection: AgentsSectionView {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    enum Phase: String { case idle, checking, done, shellFailed }

    /// (2026-12-13, agent lists) Which roster agent each program belongs to: its rows use the roster's names, so this
    /// list never names an agent the others don't know.
    static let programAgents: [String: AereAgent] = [
        "claude": .claudeCode, "codex": .codex, AgentAntigravityRuntime.programName: .antigravity, "copilot": .copilot,
        AgentOpenCodeRuntime.programName: .opencode,
        "claude-agent-acp": .claudeCode, "codex-acp": .codex,
    ]
    static var displayNames: [String: String] {
        var names: [String: String] = [:]
        for name in AgentDetector.programNames {
            guard let agent = programAgents[name] else { names[name] = name; continue }
            names[name] = name.hasSuffix("-acp") ? "\(agent.displayName) (chat adapter)" : agent.displayName
        }
        return names
    }
    /// A result older than this is looked for again when the page is shown.
    static var staleAfter: TimeInterval = 30

    private(set) var phase: Phase = .idle
    private(set) var detection: AgentDetection?
    private var loadedAt: Date?
    private var generation = 0
    let refreshButton: ScribbleNSButton
    let statusLabel = AgentsLayout.valueLabel()
    let noteLabel = ScribbleLabels.body("Aere asks your login shell where these programs are, and looks in the usual install folders too, "
                                        + "so what you installed in a terminal is found.",
                                        size: 11.5, swatch: .inkSecondary)
    private var nameLabels: [String: NSTextField] = [:]
    private(set) var rowLabels: [String: AgentsValueLabel] = [:]

    init() {
        refreshButton = ScribbleNSButton.make("Check again", identifier: "aere.settings.agents.detectRefresh", target: nil, action: nil)
        super.init(title: "Agent programs on this Mac", identifier: "aere.settings.agents.installed")
        refreshButton.target = self
        refreshButton.action = #selector(refreshPressed)
        AgentsLayout.wrap(noteLabel)
        AgentsLayout.wrap(statusLabel)
        ScribbleLabels.identify(noteLabel, "aere.settings.agents.detectNote")
        AgentsLayout.expose(statusLabel, "aere.settings.agents.detectStatus", value: phase.rawValue)
        [refreshButton, statusLabel, noteLabel].forEach(addSubview)
        for name in AgentDetector.programNames {
            let nameLabel = ScribbleLabels.body(Self.displayNames[name] ?? name, size: 13, swatch: .ink, weight: .medium)
            let detail = AgentsLayout.valueLabel()
            AgentsLayout.wrap(detail)
            AgentsLayout.expose(detail, "aere.settings.agents.detected.\(name)", value: "unknown")
            nameLabels[name] = nameLabel
            rowLabels[name] = detail
            addSubview(nameLabel)
            addSubview(detail)
        }
        render()
    }

    // MARK: Loading

    override func refresh() {
        guard agentsOn, window != nil else { return }
        if phase == .checking { return }
        // A fresh result is reused, unless the last check was dropped (Agents went off and on): then the rows say "—" and
        // only a new check fills them.
        if phase != .idle, let loadedAt, Date().timeIntervalSince(loadedAt) < Self.staleAfter { return }
        startDetection()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refresh()
    }

    @objc private func refreshPressed() {
        // A second press while a check runs would start another shell + six programs for nothing.
        guard agentsOn, phase != .checking else { return }
        startDetection()
    }

    private func startDetection() {
        generation += 1
        let mine = generation
        phase = .checking
        render()
        let environment = AgentSettingsHooks.resolvedDetectorEnvironment
        Task { [weak self] in
            let result = await AgentDetector.detect(environment)
            guard let self, self.generation == mine, self.agentsOn else { return }
            self.detection = result
            self.loadedAt = Date()
            self.phase = result.shellProblem == nil ? .done : .shellFailed
            self.render()
        }
    }

    override func setAgentsOn(_ on: Bool) {
        if !on { generation += 1; if phase == .checking { phase = .idle } }
        super.setAgentsOn(on)
        if !on { render() }
    }

    // MARK: Drawing

    private func render() {
        statusLabel.stringValue = switch phase {
        case .idle: agentsOn ? "" : "Turn on Agents to look for them."
        case .checking: "Looking…"
        case .done: "Done."
        case .shellFailed: (detection?.shellProblem ?? "Your shell couldn't be read.") + " Looked in the usual folders instead."
        }
        statusLabel.expose(value: phase.rawValue)
        for name in AgentDetector.programNames {
            guard let label = rowLabels[name] else { continue }
            var text: String
            var value: String
            if phase == .checking {
                text = "Looking…"; value = "checking"
            } else if let program = detection?.program(name), agentsOn, phase != .idle {
                if let path = program.path {
                    var parts = [path]
                    if let version = program.version { parts.insert(version, at: 0) }
                    else if program.versionTimedOut { parts.insert("version didn't answer", at: 0) }
                    text = parts.joined(separator: " · "); value = "found:\(path)"
                } else {
                    text = "Not found"; value = "missing"
                }
            } else {
                text = "—"; value = "unknown"
            }
            label.stringValue = text
            label.expose(value: value)
        }
        relayout()
    }

    // MARK: Layout

    private let nameWidth: CGFloat = 170

    override func height(forWidth width: CGFloat) -> CGFloat { plan(width: width, apply: false) }

    override func layout() {
        super.layout()
        _ = plan(width: bounds.width, apply: true)
    }

    private func plan(width: CGFloat, apply: Bool) -> CGFloat {
        var y: CGFloat = 0
        let headerHeight = ceil(headerLabel.fittingSize.height)
        let button = refreshButton.intrinsicContentSize
        if apply {
            headerLabel.frame = NSRect(x: 0, y: y + (button.height - headerHeight) / 2, width: width - button.width - 12, height: headerHeight)
            refreshButton.frame = NSRect(x: width - button.width, y: y, width: button.width, height: button.height)
        }
        y += button.height + 6
        let statusHeight = AgentsLayout.height(of: statusLabel, width: width)
        if apply { statusLabel.frame = NSRect(x: 0, y: y, width: width, height: statusHeight) }
        y += statusHeight + (statusHeight > 0 ? 6 : 0)
        for name in AgentDetector.programNames {
            guard let nameLabel = nameLabels[name], let detail = rowLabels[name] else { continue }
            let detailHeight = max(AgentsLayout.height(of: detail, width: width - nameWidth), 18)
            let nameHeight = ceil(nameLabel.fittingSize.height)
            if apply {
                nameLabel.frame = NSRect(x: 0, y: y, width: nameWidth - 8, height: nameHeight)
                detail.frame = NSRect(x: nameWidth, y: y + 1, width: width - nameWidth, height: detailHeight)
            }
            y += max(detailHeight, nameHeight) + 6
        }
        let noteHeight = AgentsLayout.height(of: noteLabel, width: width)
        if apply { noteLabel.frame = NSRect(x: 0, y: y + 2, width: width, height: noteHeight) }
        return y + 2 + noteHeight
    }
}

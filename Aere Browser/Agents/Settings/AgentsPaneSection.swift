//
//  AgentsPaneSection.swift
//  Aere Browser
//
//  (M18 Phase 5, pane-ui) Settings ▸ Agents ▸ "Agent pane":
//    `aere.settings.agents.pane`                     the section
//    `aere.settings.agents.paneShortcut`             "Open it with ⇧⌘A" (the toggle's current key)
//    `aere.settings.agents.paneHistory.<kind>`       "Let <Agent> see my history when I ask" per agent (key
//                                                    `aere.agentPane.history.<kind>`, OFF by default): shows the
//                                                    History chip for that agent; nothing is sent unless the chip
//                                                    is pressed for a message
//    `aere.settings.agents.paneNote`                 what the pane sends, in one line
//

import AppKit
import Foundation

final class AgentsPaneSection: AgentsSectionView {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    let shortcutLabel = ScribbleLabels.body("", size: 13, swatch: .ink, weight: .medium)
    let noteLabel = ScribbleLabels.body("Chat with a coding agent beside the page. It sees this tab's title and address "
                                        + "when you send a message; page text, your selection, your tabs and your history "
                                        + "go only when you press their chip, for that message. Passwords, addresses, "
                                        + "cookies, typed form values and private windows are never sent.",
                                        size: 12, swatch: .inkSecondary)
    private(set) var historyToggles: [AgentPaneAgentKind: ScribbleToggle] = [:]
    private var historyLabels: [AgentPaneAgentKind: NSTextField] = [:]
    static let kinds: [AgentPaneAgentKind] = AgentPaneAgentKind.allCases

    static func name(of kind: AgentPaneAgentKind) -> String {
        switch kind {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .gemini: "Gemini CLI"
        case .copilot: "GitHub Copilot"
        }
    }

    init() {
        super.init(title: "Agent pane", identifier: "aere.settings.agents.pane")
        ScribbleLabels.identify(shortcutLabel, "aere.settings.agents.paneShortcut")
        ScribbleLabels.identify(noteLabel, "aere.settings.agents.paneNote")
        AgentsLayout.wrap(noteLabel)
        addSubview(shortcutLabel)
        addSubview(noteLabel)
        for kind in Self.kinds {
            let name = Self.name(of: kind)
            let toggle = ScribbleToggle(identifier: "aere.settings.agents.paneHistory.\(kind.rawValue)",
                                        label: "Let \(name) see my history when I ask",
                                        target: self, action: #selector(historyToggled(_:)))
            let label = ScribbleLabels.body("Let \(name) see my history when I ask", size: 13, swatch: .ink)
            AgentsLayout.wrap(label)
            historyToggles[kind] = toggle
            historyLabels[kind] = label
            addSubview(toggle)
            addSubview(label)
        }
        refresh()
    }

    override func refresh() {
        let key = AereSettings.shared.shortcuts.display(for: .toggleAgentPane)
        shortcutLabel.stringValue = key.isEmpty ? "No shortcut (set one in Settings ▸ Shortcuts)"
            : "Open or close it with \(key)"
        for (kind, toggle) in historyToggles { toggle.isOn = AgentPaneContext.historyAllowed(for: kind) }
    }

    @objc private func historyToggled(_ sender: ScribbleToggle) {
        guard let kind = historyToggles.first(where: { $0.value === sender })?.key else { return }
        AgentPaneContext.setHistoryAllowed(sender.isOn, for: kind)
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
        let shortcutHeight = max(ceil(shortcutLabel.fittingSize.height), 18)
        if apply { shortcutLabel.frame = NSRect(x: 0, y: y, width: width, height: shortcutHeight) }
        y += shortcutHeight + 6
        let labelWidth = width - 28
        for kind in Self.kinds {
            guard let toggle = historyToggles[kind], let label = historyLabels[kind] else { continue }
            let labelHeight = max(AgentsLayout.height(of: label, width: labelWidth), 18)
            if apply {
                toggle.frame = NSRect(x: -3, y: y, width: 24, height: 24)
                label.frame = NSRect(x: 28, y: y + (24 - labelHeight) / 2, width: labelWidth, height: labelHeight)
            }
            y += 24 + 4
        }
        let noteHeight = AgentsLayout.height(of: noteLabel, width: width)
        if apply { noteLabel.frame = NSRect(x: 0, y: y, width: width, height: noteHeight) }
        return y + noteHeight
    }
}

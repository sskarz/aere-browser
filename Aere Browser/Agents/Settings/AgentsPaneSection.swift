//
//  AgentsPaneSection.swift
//  Aere Browser
//
//  (M18 Phase 5, pane-ui) Settings ▸ Agents ▸ "Agent pane":
//    `aere.settings.agents.pane`                     the section
//    `aere.settings.agents.paneShortcut`             "Open it with ⇧⌘A" (the toggle's current key)
//    `aere.settings.agents.paneHistory`              (Settings redesign) one "Let agents see my history when I ask"
//                                                    for every agent (writes each `aere.agentPane.history.<kind>`, OFF
//                                                    by default; on only while all are on): shows the History chip;
//                                                    nothing is sent unless the chip is pressed for a message
//    `aere.settings.agents.paneNote`                 what the pane sends, in one line
//

import AppKit
import Foundation

final class AgentsPaneSection: AgentsSectionView {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    let shortcutLabel = ScribbleLabels.body("", size: 13, swatch: .ink, weight: .medium)
    let noteLabel = ScribbleLabels.body("Chat with an agent beside the page. It sees the tab's title and address; page text, "
                                        + "your tabs and your history go only when you tap their chip. Passwords, cookies "
                                        + "and private windows are never sent.",
                                        size: 12, swatch: .inkSecondary)
    private(set) var historyToggle: ScribbleToggle!
    let historyLabel = ScribbleLabels.body("Let agents see my history when I ask", size: 13, swatch: .ink, weight: .medium)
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
        super.init(title: "Agent chat pane", identifier: "aere.settings.agents.pane")
        ScribbleLabels.identify(shortcutLabel, "aere.settings.agents.paneShortcut")
        ScribbleLabels.identify(noteLabel, "aere.settings.agents.paneNote")
        AgentsLayout.wrap(noteLabel)
        AgentsLayout.wrap(historyLabel)
        historyToggle = ScribbleToggle(identifier: "aere.settings.agents.paneHistory", label: "Let agents see my history when I ask",
                                       target: self, action: #selector(historyToggled))
        [shortcutLabel, noteLabel, historyToggle!, historyLabel].forEach(addSubview)
        refresh()
    }

    override func refresh() {
        let key = AereSettings.shared.shortcuts.display(for: .toggleAgentPane)
        shortcutLabel.stringValue = key.isEmpty ? "No shortcut (set one in Shortcuts)" : "Open or close it with \(key)"
        historyToggle.isOn = Self.kinds.allSatisfy { AgentPaneContext.historyAllowed(for: $0) }
    }

    @objc private func historyToggled() {
        for kind in Self.kinds { AgentPaneContext.setHistoryAllowed(historyToggle.isOn, for: kind) }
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
        let labelHeight = max(AgentsLayout.height(of: historyLabel, width: labelWidth), 18)
        if apply {
            historyToggle.frame = NSRect(x: -3, y: y, width: 24, height: 24)
            historyLabel.frame = NSRect(x: 28, y: y + max(0, (24 - labelHeight) / 2), width: labelWidth, height: labelHeight)
        }
        y += max(24, labelHeight) + 6
        let noteHeight = AgentsLayout.height(of: noteLabel, width: width)
        if apply { noteLabel.frame = NSRect(x: 0, y: y, width: width, height: noteHeight) }
        y += noteHeight + 4
        let shortcutHeight = max(ceil(shortcutLabel.fittingSize.height), 18)
        if apply { shortcutLabel.frame = NSRect(x: 0, y: y, width: width, height: shortcutHeight) }
        return y + shortcutHeight
    }
}

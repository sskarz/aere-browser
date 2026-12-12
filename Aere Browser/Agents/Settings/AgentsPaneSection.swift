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
//    `aere.settings.agents.panePermission`           (2026-12-11) "New chats start in": the permission mode for every
//                                                    agent (`AgentPanePermissionDefault`, Auto by default), matched to
//                                                    each agent's own modes; items `.panePermission.<mode>`
//

import AppKit
import Foundation

final class AgentsPaneSection: AgentsSectionView {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    let shortcutLabel = ScribbleLabels.body("", size: 12, swatch: .inkSecondary)
    let noteLabel = ScribbleLabels.body("Only in the agent chat beside the page. Passwords and private windows are never shared.",
                                        size: 12, swatch: .inkSecondary)
    private(set) var historyToggle: ScribbleToggle!
    let historyLabel = ScribbleLabels.body("Let agents see my history when I ask", size: 13, swatch: .ink, weight: .medium)
    static let kinds: [AgentPaneAgentKind] = AgentPaneAgentKind.allCases
    let permissionLabel = ScribbleLabels.body("New chats start in", size: 13, swatch: .ink, weight: .medium)
    let permissionPicker = ScribbleMenuButton(identifier: "aere.settings.agents.panePermission", title: "Auto")
    let permissionNote = ScribbleLabels.body("", size: 12, swatch: .inkSecondary)

    static func name(of kind: AgentPaneAgentKind) -> String {
        switch kind {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .antigravity: "Antigravity"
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
        AgentsLayout.wrap(permissionNote)
        permissionPicker.menuProvider = { [weak self] in self?.permissionMenu() ?? NSMenu() }
        [shortcutLabel, noteLabel, historyToggle!, historyLabel, permissionLabel, permissionPicker, permissionNote].forEach(addSubview)
        refresh()
    }

    override func refresh() {
        let key = AereSettings.shared.shortcuts.display(for: .toggleAgentPane)
        shortcutLabel.stringValue = key.isEmpty ? "No shortcut (set one in Shortcuts)" : "Open or close it with \(key)"
        historyToggle.isOn = Self.kinds.allSatisfy { AgentPaneContext.historyAllowed(for: $0) }
        let mode = AgentPanePermissionDefault.current
        permissionPicker.title = mode.title
        permissionNote.stringValue = mode.detail + ". You can change it for one chat in the pane."
        needsLayout = true
    }

    private func permissionMenu() -> NSMenu {
        let menu = NSMenu()
        for mode in AgentPanePermissionDefault.allCases {
            let item = NSMenuItem(title: mode.title, action: #selector(permissionChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.toolTip = mode.detail
            item.identifier = NSUserInterfaceItemIdentifier("aere.settings.agents.panePermission.\(mode.rawValue)")
            item.state = mode == AgentPanePermissionDefault.current ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    @objc func permissionChosen(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = AgentPanePermissionDefault(rawValue: raw) else { return }
        AgentPanePermissionDefault.current = mode
        refresh()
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
        var y = headerBlock(width: width, apply: apply)
        let labelWidth = width - 28
        let labelHeight = max(AgentsLayout.height(of: historyLabel, width: labelWidth), 18)
        if apply {
            historyToggle.frame = NSRect(x: -3, y: y, width: 24, height: 24)
            historyLabel.frame = NSRect(x: 28, y: y + max(0, (24 - labelHeight) / 2), width: labelWidth, height: labelHeight)
        }
        y += max(24, labelHeight) + 4
        let noteHeight = AgentsLayout.height(of: noteLabel, width: labelWidth)
        if apply { noteLabel.frame = NSRect(x: 28, y: y, width: labelWidth, height: noteHeight) }
        y += noteHeight + 2
        let shortcutHeight = max(ceil(shortcutLabel.fittingSize.height), 18)
        if apply { shortcutLabel.frame = NSRect(x: 28, y: y, width: labelWidth, height: shortcutHeight) }
        y += shortcutHeight + 14
        let pickerSize = permissionPicker.intrinsicContentSize
        let labelSize = ceil(permissionLabel.fittingSize.width)
        if apply {
            permissionLabel.frame = NSRect(x: 0, y: y + (pickerSize.height - 18) / 2, width: labelSize, height: 18)
            permissionPicker.frame = NSRect(x: labelSize + 10, y: y, width: min(width - labelSize - 10, pickerSize.width),
                                            height: pickerSize.height)
        }
        y += pickerSize.height + 4
        let permissionNoteHeight = AgentsLayout.height(of: permissionNote, width: width)
        if apply { permissionNote.frame = NSRect(x: 0, y: y, width: width, height: permissionNoteHeight) }
        return y + permissionNoteHeight
    }
}

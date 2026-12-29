//
//  AgentsPaneSection.swift
//  Aere Browser
//
//  (M18 Phase 5, pane-ui) Settings ▸ Agents ▸ "Agent pane":
//    `aere.settings.agents.pane`                     the section
//    `aere.settings.agents.paneShortcut`             "⇧⌘A" (the toggle's current key)
//    `aere.settings.agents.paneNote`                 what the agent can look at, in one line (2026-12-12: the history
//                                                    switch is gone; agents ask on a card before searching history)
//    `aere.settings.agents.panePermission`           (2026-12-11) "New chats start in": the permission mode for every
//                                                    agent (`AgentPanePermissionDefault`, Auto by default), matched to
//                                                    each agent's own modes; items `.panePermission.<mode>`
//    `aere.settings.agents.projectAnswers`           (2026-12-24) "Answer your other projects" (`ProjectAnswers`, off)
//

import AppKit
import Foundation

final class AgentsPaneSection: AgentsRowsSection {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    let shortcutLabel = SettingsText.note("")
    let noteLabel = SettingsText.note("Agents can see your open tabs, never your passwords or private windows.")
    static let kinds: [AgentPaneAgentKind] = AgentPaneAgentKind.allCases
    let permissionPicker = ScribbleMenuButton.popUp(identifier: "aere.settings.agents.panePermission", title: "Auto", label: "New chats start in")
    let permissionNote = SettingsText.note("")
    private(set) var answersToggle: ScribbleToggle!
    let answersNote = SettingsText.note(ProjectAnswers.note)

    static func name(of kind: AgentPaneAgentKind) -> String { AereAgent(kind: kind).displayName }

    init() {
        super.init(title: "Agent chat pane", identifier: "aere.settings.agents.pane")
        ScribbleLabels.identify(shortcutLabel, "aere.settings.agents.paneShortcut")
        ScribbleLabels.identify(noteLabel, "aere.settings.agents.paneNote")
        permissionPicker.menuProvider = { [weak self] in self?.permissionMenu() ?? NSMenu() }
        answersToggle = ScribbleToggle(identifier: "aere.settings.agents.projectAnswers", label: ProjectAnswers.title,
                                       target: self, action: #selector(answersToggled))
        answersToggle.look = .onOff
        ScribbleLabels.identify(answersNote, "aere.settings.agents.projectAnswersNote")
        setRows([SettingsRowView(rowID: "aere.settings.agents.paneShortcut", label: "Agent pane", notes: [noteLabel, shortcutLabel]),
                 SettingsRowView(rowID: "aere.settings.agents.panePermission", label: "New chats start in", notes: [permissionNote],
                                 controls: [permissionPicker]),
                 SettingsRowView(rowID: "aere.settings.agents.projectAnswers", label: ProjectAnswers.title, notes: [answersNote],
                                 controls: [answersToggle])])
        refresh()
    }

    @objc private func answersToggled() { ProjectAnswers.isAllowed = answersToggle.isOn }

    override func refresh() {
        answersToggle.isOn = ProjectAnswers.isAllowed
        let key = AereSettings.shared.shortcuts.display(for: .toggleAgentPane)
        shortcutLabel.stringValue = key.isEmpty ? "No shortcut" : key
        let mode = AgentPanePermissionDefault.current
        permissionPicker.title = mode.title
        permissionNote.stringValue = mode.detail + "."
        relayout()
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
}

//
//  AgentsPaneSection.swift
//  Aere Browser
//
//  (M18 Phase 5, pane-ui) Settings ▸ Agents ▸ "Agent pane":
//    `aere.settings.agents.pane`                     the section
//    `aere.settings.agents.paneShortcut`             "⇧⌘A" (the toggle's current key)
//    `aere.settings.agents.paneNote`                 what the agent can look at, in one line (2026-12-12: the history
//                                                    switch is gone; agents ask on a card before searching history)
//    `aere.settings.agents.newChats.<agent>`         (2026-12-27) "New chats start in", a section of its own
//                                                    (`AgentsNewChatsSection`): for each agent one of its own modes
//                                                    (`AgentPanePermissionDefault.usual`); items `.newChats.<agent>.<mode>`
//    `aere.settings.agents.projectAnswers`           (2026-12-24) "Answer your other projects" (`ProjectAnswers`, off)
//    `aere.settings.agents.runLimit`                 (Project Spaces, step 1) "Agents working at once": Automatic (by
//                                                    this Mac's memory) or 1–8 (`AgentRunSlots`); items
//                                                    `.runLimit.auto`, `.runLimit.<n>`. (Agents redesign PR 1) Its own
//                                                    section, `AgentsRunLimitSection` (`aere.settings.agents.runLimitSection`),
//                                                    under "More"; this section keeps the shortcut and the note in "What
//                                                    agents can do".
//

import AereAgentKit
import AppKit
import Foundation

final class AgentsPaneSection: AgentsRowsSection {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    let shortcutLabel = SettingsText.note("")
    let noteLabel = SettingsText.note("Agents can see your open tabs, never your passwords or private windows.")
    static let kinds: [AgentPaneAgentKind] = AgentPaneAgentKind.allCases
    private(set) var answersToggle: ScribbleToggle!
    let answersNote = SettingsText.note(ProjectAnswers.note)

    static func name(of kind: AgentPaneAgentKind) -> String { AereAgent(kind: kind).displayName }

    init() {
        super.init(title: "Agent chat pane", identifier: "aere.settings.agents.pane")
        ScribbleLabels.identify(shortcutLabel, "aere.settings.agents.paneShortcut")
        ScribbleLabels.identify(noteLabel, "aere.settings.agents.paneNote")
        answersToggle = ScribbleToggle(identifier: "aere.settings.agents.projectAnswers", label: ProjectAnswers.title,
                                       target: self, action: #selector(answersToggled))
        answersToggle.look = .onOff
        ScribbleLabels.identify(answersNote, "aere.settings.agents.projectAnswersNote")
        setRows([SettingsRowView(rowID: "aere.settings.agents.paneShortcut", label: "Agent pane", notes: [noteLabel, shortcutLabel]),
                 SettingsRowView(rowID: "aere.settings.agents.projectAnswers", label: ProjectAnswers.title, notes: [answersNote],
                                 controls: [answersToggle])])
        refresh()
    }

    @objc private func answersToggled() { ProjectAnswers.isAllowed = answersToggle.isOn }

    override func refresh() {
        answersToggle.isOn = ProjectAnswers.isAllowed
        let key = AereSettings.shared.shortcuts.display(for: .toggleAgentPane)
        shortcutLabel.stringValue = key.isEmpty ? "No shortcut" : key
        relayout()
    }
}

/// (2026-12-27) "New chats start in": for each agent one of its own permission modes. Aere knows them once a chat with it was open.
final class AgentsNewChatsSection: AgentsRowsSection {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private(set) var pickers: [AgentPaneAgentKind: ScribbleMenuButton] = [:]
    static let kinds: [AgentPaneAgentKind] = AgentPaneAgentKind.allCases

    init() {
        super.init(title: "New chats start in", identifier: "aere.settings.agents.newChats")
        setRows(Self.kinds.map { kind in
            let name = AgentsPaneSection.name(of: kind), id = "aere.settings.agents.newChats.\(kind.rawValue)"
            let picker = ScribbleMenuButton.popUp(identifier: id, title: "Auto", label: "New \(name) chats start in")
            picker.menuProvider = { [weak self] in self?.menu(for: kind) ?? NSMenu() }
            pickers[kind] = picker
            let row = SettingsRowView(rowID: id, label: name, controls: [picker],
                                      leading: AgentBrandLogoView(logo: AgentBrandLogo.forAgent(kind.rawValue), size: 20))
            row.otherWords = "permission mode sandbox ask approval auto full access"
            return row
        })
        refresh()
    }

    private static func option(_ kind: AgentPaneAgentKind) -> AgentChatConfigOption? {
        AgentPanePermissionDefault.option(in: AgentPaneOptionsMemory.last(for: kind))
    }

    override func refresh() {
        // The modes of an agent come with its first chat. Without any, all of them stand there.
        let known = Self.kinds.filter { Self.option($0) != nil }
        for (row, kind) in zip(rows, Self.kinds) { row.isHidden = !known.isEmpty && !known.contains(kind) }
        for (kind, picker) in pickers {
            let option = Self.option(kind), usual = option.flatMap { AgentPanePermissionDefault.usual(for: kind, in: $0) }
            picker.title = option.map { option in option.choices.first { $0.value == usual }?.name ?? AgentPanePermissionDefault.agentDefault.title }
                ?? AgentPanePermissionDefault.current.title
            picker.button.isEnabled = option != nil && AereSettings.shared.agentsEnabled
        }
        relayout()
    }

    private func menu(for kind: AgentPaneAgentKind) -> NSMenu {
        let menu = NSMenu()
        guard let option = Self.option(kind) else { return menu }
        let usual = AgentPanePermissionDefault.usual(for: kind, in: option)
        func add(_ title: String, _ detail: String?, value: String?, id: String) {
            let item = NSMenuItem(title: title, action: #selector(chosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = Pick(kind: kind, mode: value)
            item.subtitle = detail
            item.identifier = NSUserInterfaceItemIdentifier("aere.settings.agents.newChats.\(kind.rawValue).\(id)")
            item.state = value == usual ? .on : .off
            menu.addItem(item)
        }
        for choice in option.choices { add(choice.name, choice.description, value: choice.value, id: choice.value) }
        menu.addItem(.separator())
        add(AgentPanePermissionDefault.agentDefault.title, nil, value: nil, id: "own")
        return menu
    }

    private final class Pick {
        let kind: AgentPaneAgentKind, mode: String?
        init(kind: AgentPaneAgentKind, mode: String?) { (self.kind, self.mode) = (kind, mode) }
    }

    @objc func chosen(_ sender: NSMenuItem) {
        guard let pick = sender.representedObject as? Pick else { return }
        AgentPanePermissionDefault.setUsual(pick.mode, for: pick.kind)
        refresh()
    }
}

/// (Agents redesign PR 1) "Agents working at once", on its own under "More" (it was the end of the Agent chat pane section).
final class AgentsRunLimitSection: AgentsRowsSection {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    let runLimitPicker = ScribbleMenuButton.popUp(identifier: "aere.settings.agents.runLimit", title: "Automatic", label: "Agents working at once")

    init() {
        super.init(title: "Agents working at once", identifier: "aere.settings.agents.runLimitSection")
        runLimitPicker.menuProvider = { [weak self] in self?.runLimitMenu() ?? NSMenu() }
        let row = SettingsRowView(rowID: "aere.settings.agents.runLimit", label: "Agents working at once", controls: [runLimitPicker])
        row.otherWords = "limit wait idle memory"
        setRows([row])
        refresh()
    }

    override func refresh() {
        let slots = AgentRunSlots.shared
        runLimitPicker.title = slots.chosenLimit.map { "\($0)" } ?? "Automatic (\(slots.automaticLimit))"
        relayout()
    }

    private func runLimitMenu() -> NSMenu {
        let menu = NSMenu()
        let slots = AgentRunSlots.shared
        let auto = NSMenuItem(title: "Automatic (\(slots.automaticLimit) on this Mac)", action: #selector(runLimitChosen(_:)), keyEquivalent: "")
        auto.target = self
        auto.representedObject = 0
        auto.toolTip = "By this Mac's memory: 3 on 16 GB, 4 on 24 GB, 6 on 32 GB or more"
        auto.identifier = NSUserInterfaceItemIdentifier("aere.settings.agents.runLimit.auto")
        auto.state = slots.chosenLimit == nil ? .on : .off
        menu.addItem(auto)
        menu.addItem(.separator())
        for n in 1...8 {
            let item = NSMenuItem(title: "\(n)", action: #selector(runLimitChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = n
            item.identifier = NSUserInterfaceItemIdentifier("aere.settings.agents.runLimit.\(n)")
            item.state = slots.chosenLimit == n ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    @objc func runLimitChosen(_ sender: NSMenuItem) {
        guard let n = sender.representedObject as? Int else { return }
        AgentRunSlots.shared.chosenLimit = n == 0 ? nil : n
        refresh()
    }
}

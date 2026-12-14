//
//  AgentsPaneSection.swift
//  Aere Browser
//
//  (M18 Phase 5, pane-ui) Settings ▸ Agents ▸ "Agent pane":
//    `aere.settings.agents.pane`                     the section
//    `aere.settings.agents.paneShortcut`             "Open it with ⇧⌘A" (the toggle's current key)
//    `aere.settings.agents.paneNote`                 what the agent can look at, in one line (2026-12-12: the history
//                                                    switch is gone; agents ask on a card before searching history)
//    `aere.settings.agents.panePermission`           (2026-12-11) "New chats start in": the permission mode for every
//                                                    agent (`AgentPanePermissionDefault`, Auto by default), matched to
//                                                    each agent's own modes; items `.panePermission.<mode>`
//    `aere.settings.agents.runLimit`                 (Project Spaces, step 1) "Agents working at once": Automatic (by
//                                                    this Mac's memory) or 1–8 (`AgentRunSlots`); items
//                                                    `.runLimit.auto`, `.runLimit.<n>`. (Agents redesign PR 1) Its own
//                                                    section, `AgentsRunLimitSection` (`aere.settings.agents.runLimitSection`),
//                                                    under "More"; this section keeps the shortcut, the note and "New chats
//                                                    start in" in "What agents can do".
//

import AppKit
import Foundation

final class AgentsPaneSection: AgentsSectionView {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    let shortcutLabel = ScribbleLabels.body("", size: 12, swatch: .inkSecondary)
    let noteLabel = ScribbleLabels.body("Agents can see your tabs and ask to read a page or search your history. Passwords and private windows are never shared.",
                                        size: 12, swatch: .inkSecondary)
    static let kinds: [AgentPaneAgentKind] = AgentPaneAgentKind.allCases
    let permissionLabel = ScribbleLabels.body("New chats start in", size: 13, swatch: .ink, weight: .medium)
    let permissionPicker = ScribbleMenuButton(identifier: "aere.settings.agents.panePermission", title: "Auto")
    let permissionNote = ScribbleLabels.body("", size: 12, swatch: .inkSecondary)

    static func name(of kind: AgentPaneAgentKind) -> String { AereAgent(kind: kind).displayName }

    init() {
        super.init(title: "Agent chat pane", identifier: "aere.settings.agents.pane")
        ScribbleLabels.identify(shortcutLabel, "aere.settings.agents.paneShortcut")
        ScribbleLabels.identify(noteLabel, "aere.settings.agents.paneNote")
        AgentsLayout.wrap(noteLabel)
        AgentsLayout.wrap(permissionNote)
        permissionPicker.menuProvider = { [weak self] in self?.permissionMenu() ?? NSMenu() }
        [shortcutLabel, noteLabel, permissionLabel, permissionPicker, permissionNote].forEach(addSubview)
        refresh()
    }

    override func refresh() {
        let key = AereSettings.shared.shortcuts.display(for: .toggleAgentPane)
        shortcutLabel.stringValue = key.isEmpty ? "No shortcut (set one in Shortcuts)" : "Open or close it with \(key)"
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

    override func height(forWidth width: CGFloat) -> CGFloat { plan(width: width, apply: false) }

    override func layout() {
        super.layout()
        _ = plan(width: bounds.width, apply: true)
    }

    private func plan(width: CGFloat, apply: Bool) -> CGFloat {
        var y = headerBlock(width: width, apply: apply)
        let labelWidth = width - 28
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

/// (Agents redesign PR 1) "Agents working at once", on its own under "More" (it was the end of the Agent chat pane section).
final class AgentsRunLimitSection: AgentsSectionView {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    let runLimitLabel = ScribbleLabels.body("Agents working at once", size: 13, swatch: .ink, weight: .medium)
    let runLimitPicker = ScribbleMenuButton(identifier: "aere.settings.agents.runLimit", title: "Automatic")
    let runLimitNote = ScribbleLabels.body("", size: 12, swatch: .inkSecondary)

    init() {
        super.init(title: "Agents working at once", identifier: "aere.settings.agents.runLimitSection")
        AgentsLayout.wrap(runLimitNote)
        ScribbleLabels.identify(runLimitNote, "aere.settings.agents.runLimitNote")
        runLimitPicker.menuProvider = { [weak self] in self?.runLimitMenu() ?? NSMenu() }
        [runLimitLabel, runLimitPicker, runLimitNote].forEach(addSubview)
        showsHeader = false
        refresh()
    }

    override func refresh() {
        let slots = AgentRunSlots.shared
        runLimitPicker.title = slots.chosenLimit.map { "\($0)" } ?? "Automatic (\(slots.automaticLimit))"
        runLimitNote.stringValue = "When more chats have something to do, the rest wait their turn. Chats idle for 10 minutes rest and pick up where they left off when you come back."
        needsLayout = true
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

    override func height(forWidth width: CGFloat) -> CGFloat { plan(width: width, apply: false) }

    override func layout() {
        super.layout()
        _ = plan(width: bounds.width, apply: true)
    }

    private func plan(width: CGFloat, apply: Bool) -> CGFloat {
        let limitSize = runLimitPicker.intrinsicContentSize
        let limitLabelWidth = ceil(runLimitLabel.fittingSize.width)
        if apply {
            runLimitLabel.frame = NSRect(x: 0, y: (limitSize.height - 18) / 2, width: limitLabelWidth, height: 18)
            runLimitPicker.frame = NSRect(x: limitLabelWidth + 10, y: 0, width: min(width - limitLabelWidth - 10, limitSize.width),
                                          height: limitSize.height)
        }
        var y = limitSize.height + 4
        let limitNoteHeight = AgentsLayout.height(of: runLimitNote, width: width)
        if apply { runLimitNote.frame = NSRect(x: 0, y: y, width: width, height: limitNoteHeight) }
        y += limitNoteHeight
        return y
    }
}

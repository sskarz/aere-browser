//
//  AgentsProjectDefaultsSection.swift
//  Aere Browser
//
//  (`a2` Option A) Global project pairing and per-harness Coordinator / Threads model defaults in Settings ▸ AI Agents.
//  Models come live from what each harness last listed (`AgentPaneOptionsMemory`), grouped with **`OpenCode Go`** above
//  **`Free`** (`AgentChatConfigOption.menuGroups`) and native `NSMenuItem.sectionHeader(title:)`.
//

import AereAgentKit
import AppKit
import Foundation

@MainActor
enum ProjectModelMenus {
    /// Clean display title for a model pop-up button (adds a concise `Go ·` prefix for OpenCode Go models).
    static func buttonTitle(for kind: AgentPaneAgentKind, role: ProjectModelRole, pick: String?) -> String {
        let agent = AereAgent(kind: kind).displayName
        guard let option = AgentPaneOptionsMemory.last(for: kind).first(where: \.isModel) else {
            return pick ?? (ProjectModels.hasAutomatic(kind) ? "Automatic" : "\(agent)’s own")
        }
        let chosen = pick.flatMap { value in AgentPaneOptionsMemory.isValid(value, for: option) ? value : nil }
            ?? ProjectModels.automatic(role, kind, from: option)
        guard let chosen else { return "\(agent)’s own" }
        let name = ProjectModels.name(of: chosen, in: option)
        let choice = option.choices.first { $0.value == chosen }
        let isGo = choice.map { AgentChatConfigOption.isGoModel(value: $0.value, group: $0.group) } ?? AgentChatConfigOption.isGoModel(value: chosen)
        return isGo ? "Go · \(name)" : name
    }

    /// Display title for an effort pop-up button using the harness's exact live choice label (or `"Default"`).
    static func effortButtonTitle(for option: AgentChatConfigOption, pick: String?) -> String {
        guard let pick, let match = option.choices.first(where: { $0.value == pick }) else { return "Default" }
        return match.name
    }

    /// Populates `menu` with `"Default"` and the harness's exact live effort choices (never hardcoded).
    static func addEffortChoices(
        for option: AgentChatConfigOption,
        prefix: String,
        pick: String?,
        to menu: NSMenu,
        onPick: @escaping (String?) -> Void
    ) {
        let validPick = pick.flatMap { value in option.choices.contains { $0.value == value } ? value : nil }
        let defaultItem = menu.addAction("Default", "\(prefix).default") { onPick(nil) }
        defaultItem.state = validPick == nil ? .on : .off
        menu.addItem(.separator())
        for choice in option.choices {
            let item = menu.addAction(choice.name, "\(prefix).\(choice.value)") { onPick(choice.value) }
            item.subtitle = choice.description
            item.state = validPick == choice.value ? .on : .off
        }
    }

    /// Populates `menu` with the default option (`Automatic` or `Same as Other <Agent> Chats`) followed by
    /// provider-grouped sections (`OpenCode Go` above `Free`, then remaining groups).
    /// Item identifiers stay `<prefix>.automatic` and `<prefix>.<originalIndex>` so existing E2E hooks remain stable.
    static func addGroupedModels(
        of kind: AgentPaneAgentKind,
        role: ProjectModelRole,
        prefix: String,
        pick: String?,
        isUsed: Bool = true,
        to menu: NSMenu,
        onPick: @escaping (String?) -> Void
    ) {
        let agent = AereAgent(kind: kind).displayName
        let option = AgentPaneOptionsMemory.last(for: kind).first(where: \.isModel)
        let validPick = pick.flatMap { value in
            option.map { AgentPaneOptionsMemory.isValid(value, for: $0) } ?? true ? value : nil
        }
        let autoNow = option.flatMap { option in
            ProjectModels.automatic(role, kind, from: option).map { ProjectModels.name(of: $0, in: option) }
        }
        let autoTitle = ProjectModels.hasAutomatic(kind)
            ? "Automatic" + (autoNow.map { " (\($0))" } ?? "")
            : "Same as Other \(agent) Chats"
        let autoItem = menu.addAction(autoTitle, "\(prefix).automatic") { onPick(nil) }
        autoItem.state = isUsed && validPick == nil ? .on : .off
        menu.addItem(.separator())

        guard let option else {
            let note = NSMenuItem(title: "\(agent) lists its models once it has started", action: nil, keyEquivalent: "")
            note.isEnabled = false
            menu.addItem(note)
            return
        }

        let originalIndices = Dictionary(option.choices.enumerated().map { ($1.value, $0) }, uniquingKeysWith: { first, _ in first })
        let groups = option.menuGroups
        var addedAnyGroup = false
        for group in groups {
            if addedAnyGroup { menu.addItem(.separator()) }
            if let title = group.title, !title.isEmpty {
                menu.addItem(.sectionHeader(title: title))
            }
            for choice in group.choices {
                let index = originalIndices[choice.value] ?? 0
                let item = menu.addAction(choice.name, "\(prefix).\(index)") { onPick(choice.value) }
                item.state = isUsed && validPick == choice.value ? .on : .off
            }
            addedAnyGroup = true
        }
    }
}

/// **`Projects`** section in Settings ▸ AI Agents (`a2` Option A):
///   - `Coordinator`: default harness + default model (+ live effort picker when supported)
///   - `Threads`: default harness + default model (+ live effort picker when supported)
final class AgentsProjectDefaultsSection: AgentsRowsSection {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private(set) var agentPickers: [ProjectModelRole: ScribbleMenuButton] = [:]
    private(set) var modelPickers: [ProjectModelRole: ScribbleMenuButton] = [:]
    private(set) var effortPickers: [ProjectModelRole: ScribbleMenuButton] = [:]

    init() {
        super.init(title: "Projects", identifier: "aere.settings.agents.projectDefaults")
        setRows(ProjectModelRole.allCases.map { role in
            let base = "aere.settings.agents.default.\(role.rawValue)"
            let agentPicker = ScribbleMenuButton.popUp(identifier: "\(base).agent", title: "Default", label: "\(role.title) default agent")
            agentPicker.menuProvider = { [weak self] in self?.agentMenu(for: role) ?? NSMenu() }
            let modelPicker = ScribbleMenuButton.popUp(identifier: "\(base).model", title: "Automatic", label: "\(role.title) default model")
            modelPicker.menuProvider = { [weak self] in self?.modelMenu(for: role) ?? NSMenu() }
            let effortPicker = ScribbleMenuButton.popUp(identifier: "\(base).effort", title: "Default", label: "\(role.title) default effort")
            effortPicker.menuProvider = { [weak self] in self?.effortMenu(for: role) ?? NSMenu() }
            effortPicker.isHidden = true
            agentPickers[role] = agentPicker
            modelPickers[role] = modelPicker
            effortPickers[role] = effortPicker
            let row = SettingsRowView(rowID: base, label: role.title, controls: [agentPicker, modelPicker, effortPicker])
            row.otherWords = "project pairing default harness model effort thinking reasoning coordinator threads"
            return row
        })
        refresh()
    }

    private func resolvedAgent(for role: ProjectModelRole) -> AgentPaneAgentKind {
        if let picked = ProjectModels.defaultAgent(for: role) { return picked }
        if role == .thread, let coordinator = ProjectModels.defaultAgent(for: .coordinator) { return coordinator }
        return AgentPaneLastAgent.load()
            ?? ProjectSpaces.availableKinds.flatMap { set in AgentPaneAgentKind.allCases.first { set.contains($0) } }
            ?? .claude
    }

    override func refresh() {
        let enabled = AereSettings.shared.agentsEnabled
        for role in ProjectModelRole.allCases {
            let kind = resolvedAgent(for: role)
            agentPickers[role]?.title = AereAgent(kind: kind).displayName
            agentPickers[role]?.button.isEnabled = enabled
            let pick = ProjectModels.defaultPicked(role, kind)
            modelPickers[role]?.title = ProjectModelMenus.buttonTitle(for: kind, role: role, pick: pick)
            modelPickers[role]?.button.isEnabled = enabled
            if let modelValue = ProjectModels.effectiveModelValue(for: role, kind),
               let effortOpt = AgentPaneOptionsMemory.effortOption(for: kind, model: modelValue) {
                let effortPick = ProjectModels.defaultValidEffort(for: role, kind, model: modelValue, from: effortOpt)
                effortPickers[role]?.isHidden = false
                effortPickers[role]?.title = ProjectModelMenus.effortButtonTitle(for: effortOpt, pick: effortPick)
                effortPickers[role]?.button.setAccessibilityLabel("\(role.title) \(effortOpt.name)")
                effortPickers[role]?.button.isEnabled = enabled
            } else {
                effortPickers[role]?.isHidden = true
            }
        }
        relayout()
    }

    private func agentMenu(for role: ProjectModelRole) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let current = ProjectModels.defaultAgent(for: role)
        let prefix = "aere.settings.agents.default.\(role.rawValue).agent"
        let autoTitle = role == .coordinator ? "Automatic" : "Same as Coordinator"
        menu.addAction(autoTitle, "\(prefix).automatic") { [weak self] in
            ProjectModels.setDefaultAgent(nil, for: role)
            self?.refresh()
        }.state = current == nil ? .on : .off
        menu.addItem(.separator())
        let ready = ProjectSpaces.availableKinds
        for kind in AgentPaneAgentKind.allCases {
            let isAvailable = ready?.contains(kind) ?? true
            guard isAvailable || kind == current else { continue }
            let item = menu.addAction(AereAgent(kind: kind).displayName, "\(prefix).\(kind.rawValue)") { [weak self] in
                ProjectModels.setDefaultAgent(kind, for: role)
                self?.refresh()
            }
            item.state = current == kind ? .on : .off
        }
        return menu
    }

    private func modelMenu(for role: ProjectModelRole) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let kind = resolvedAgent(for: role)
        let pick = ProjectModels.defaultPicked(role, kind)
        ProjectModelMenus.addGroupedModels(
            of: kind,
            role: role,
            prefix: "aere.settings.agents.default.\(role.rawValue).model.\(kind.rawValue)",
            pick: pick,
            to: menu
        ) { [weak self] value in
            ProjectModels.setDefaultPick(value, for: role, kind)
            self?.refresh()
        }
        return menu
    }

    private func effortMenu(for role: ProjectModelRole) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let kind = resolvedAgent(for: role)
        guard let modelValue = ProjectModels.effectiveModelValue(for: role, kind),
              let effortOpt = AgentPaneOptionsMemory.effortOption(for: kind, model: modelValue) else { return menu }
        let pick = ProjectModels.defaultEffort(role, kind, model: modelValue)
        ProjectModelMenus.addEffortChoices(
            for: effortOpt,
            prefix: "aere.settings.agents.default.\(role.rawValue).effort.\(kind.rawValue)",
            pick: pick,
            to: menu
        ) { [weak self] value in
            ProjectModels.setDefaultEffort(value, for: role, kind, model: modelValue)
            self?.refresh()
        }
        return menu
    }
}

/// Compact per-harness **`Coordinator`** / **`Threads`** default model (+ live effort) pickers embedded inside each
/// agent row of Settings ▸ AI Agents (`a2` Option A). Effort pickers hide cleanly when unsupported.
final class AgentRoleModelsAccessoryView: FlippedDrawnView {
    let kind: AgentPaneAgentKind
    private let labels: [ProjectModelRole: NSTextField] = [
        .coordinator: ScribbleLabels.body("Coordinator", size: 11, swatch: .settingsInkSecondary, weight: .semibold),
        .thread: ScribbleLabels.body("Threads", size: 11, swatch: .settingsInkSecondary, weight: .semibold),
    ]
    let pickers: [ProjectModelRole: ScribbleMenuButton]
    let effortPickers: [ProjectModelRole: ScribbleMenuButton]

    init(kind: AgentPaneAgentKind) {
        self.kind = kind
        let name = AereAgent(kind: kind).displayName
        var madeModels: [ProjectModelRole: ScribbleMenuButton] = [:]
        var madeEfforts: [ProjectModelRole: ScribbleMenuButton] = [:]
        for role in ProjectModelRole.allCases {
            let id = "aere.settings.agents.models.\(kind.rawValue).\(role.rawValue)"
            madeModels[role] = ScribbleMenuButton.popUp(identifier: id, title: "Automatic", label: "\(name) \(role.title) default model")
            let effortButton = ScribbleMenuButton.popUp(identifier: "\(id).effort", title: "Default", label: "\(name) \(role.title) effort")
            effortButton.isHidden = true
            madeEfforts[role] = effortButton
        }
        pickers = madeModels
        effortPickers = madeEfforts
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.settings.agents.models.\(kind.rawValue)", label: "\(name) default models")
        setAccessibilityElement(false)
        for role in ProjectModelRole.allCases {
            if let label = labels[role] { addSubview(label) }
            if let picker = pickers[role] {
                picker.menuProvider = { [weak self] in self?.menu(for: role) ?? NSMenu() }
                addSubview(picker)
            }
            if let effortPicker = effortPickers[role] {
                effortPicker.menuProvider = { [weak self] in self?.effortMenu(for: role) ?? NSMenu() }
                addSubview(effortPicker)
            }
        }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func refresh(enabled: Bool = true) {
        let hasOptions = AgentPaneOptionsMemory.last(for: kind).contains(where: \.isModel)
        for role in ProjectModelRole.allCases {
            let pick = ProjectModels.defaultPicked(role, kind)
            pickers[role]?.title = ProjectModelMenus.buttonTitle(for: kind, role: role, pick: pick)
            pickers[role]?.button.isEnabled = enabled && (hasOptions || pick != nil)
            if let modelValue = ProjectModels.effectiveModelValue(for: role, kind),
               let effortOpt = AgentPaneOptionsMemory.effortOption(for: kind, model: modelValue) {
                let effortPick = ProjectModels.defaultValidEffort(for: role, kind, model: modelValue, from: effortOpt)
                effortPickers[role]?.isHidden = false
                effortPickers[role]?.title = ProjectModelMenus.effortButtonTitle(for: effortOpt, pick: effortPick)
                effortPickers[role]?.button.setAccessibilityLabel("\(AereAgent(kind: kind).displayName) \(role.title) \(effortOpt.name)")
                effortPickers[role]?.button.isEnabled = enabled
            } else {
                effortPickers[role]?.isHidden = true
            }
        }
        needsLayout = true
    }

    private func menu(for role: ProjectModelRole) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let pick = ProjectModels.defaultPicked(role, kind)
        ProjectModelMenus.addGroupedModels(
            of: kind,
            role: role,
            prefix: "aere.settings.agents.models.\(kind.rawValue).\(role.rawValue)",
            pick: pick,
            to: menu
        ) { [weak self] value in
            guard let self else { return }
            ProjectModels.setDefaultPick(value, for: role, self.kind)
            self.refresh(enabled: AereSettings.shared.agentsEnabled)
        }
        return menu
    }

    private func effortMenu(for role: ProjectModelRole) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        guard let modelValue = ProjectModels.effectiveModelValue(for: role, kind),
              let effortOpt = AgentPaneOptionsMemory.effortOption(for: kind, model: modelValue) else { return menu }
        let pick = ProjectModels.defaultEffort(role, kind, model: modelValue)
        ProjectModelMenus.addEffortChoices(
            for: effortOpt,
            prefix: "aere.settings.agents.models.\(kind.rawValue).\(role.rawValue).effort",
            pick: pick,
            to: menu
        ) { [weak self] value in
            guard let self else { return }
            ProjectModels.setDefaultEffort(value, for: role, self.kind, model: modelValue)
            self.refresh(enabled: AereSettings.shared.agentsEnabled)
        }
        return menu
    }

    static let height: CGFloat = 46

    func height(forWidth width: CGFloat) -> CGFloat { Self.height }

    override func layout() {
        super.layout()
        let gap: CGFloat = 10
        let pairGap: CGFloat = 6
        let colWidth = max(60, (bounds.width - gap) / 2)
        for (index, role) in ProjectModelRole.allCases.enumerated() {
            let x = CGFloat(index) * (colWidth + gap)
            labels[role]?.frame = NSRect(x: x + 2, y: 0, width: colWidth - 4, height: 15)
            if let effort = effortPickers[role], !effort.isHidden {
                let effortWidth = min(max(72, ceil(effort.intrinsicContentSize.width)), max(72, colWidth * 0.42))
                let modelWidth = max(40, colWidth - effortWidth - pairGap)
                pickers[role]?.frame = NSRect(x: x, y: 17, width: modelWidth, height: 26)
                effort.frame = NSRect(x: x + modelWidth + pairGap, y: 17, width: effortWidth, height: 26)
            } else {
                pickers[role]?.frame = NSRect(x: x, y: 17, width: colWidth, height: 26)
            }
        }
    }
}

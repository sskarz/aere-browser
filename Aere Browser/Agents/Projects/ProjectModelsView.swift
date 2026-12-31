//
//  ProjectModelsView.swift
//  Aere Browser
//
//  (Project models, 2026-12-22; `a2` Option A, 2026-12-30) "Models" in a project's settings (`aere.context.models`):
//    - Collapsed (when using AI Agents defaults): ONE clean row (`aere.context.models.summary`) showing
//      "Using AI Agents defaults", the active Coordinator · Threads agents, and a "Customize…" button
//      (`aere.context.models.customize`).
//    - Expanded or customized: header row with "Use defaults" (`aere.context.models.useDefaults`), plus the
//      Coordinator and Threads pop-up pickers (`aere.context.models.coordinator` / `.thread`).
//  The menu is `BrowserWindowController.projectModelMenu`. What the settings mean: `ProjectModels`.
//

import AppKit
import Foundation

final class ProjectModelsView: FlippedView, SettingsRowStack {
    struct Row: Equatable {
        var role: ProjectModelRole
        /// The model's name ("Opus 5.6").
        var value: String
        /// "Automatic: Claude Code’s biggest model."
        var detail: String
        /// Live effort label ("High", "Default"), or nil when the harness/model advertises no effort options.
        var effortTitle: String? = nil
    }

    struct Summary: Equatable {
        var isCustomized: Bool
        /// "Using AI Agents defaults" or "Custom for this project"
        var title: String
        /// "Antigravity · OpenCode"
        var detail: String
    }

    var onPress: ((ProjectModelRole, NSView) -> Void)?
    var onPressEffort: ((ProjectModelRole, NSView) -> Void)?
    var onResetToDefaults: (() -> Void)?
    var onExpandedChanged: ((Bool) -> Void)?
    private(set) var models: [Row] = []
    private(set) var summary = Summary(isCustomized: false, title: "Using AI Agents defaults", detail: "")
    private(set) var isExpanded = false
    private(set) var rows: [SettingsRowView] = []
    private(set) var buttons: [ScribbleNSButton] = []
    private(set) var effortButtons: [ScribbleNSButton] = []
    private(set) var customizeButton: ScribbleNSButton!
    private(set) var useDefaultsButton: ScribbleNSButton!
    private let summaryRow: SettingsRowView
    private let summaryDetail = SettingsText.note("")
    private let roleRows: [SettingsRowView]
    private var presentRoles: Set<ProjectModelRole> = Set(ProjectModelRole.allCases)
    private var details: [NSTextField] = []
    /// An archived project's settings show, but don't change.
    private(set) var isReadOnly = false

    override init(frame frameRect: NSRect) {
        var madeRows: [SettingsRowView] = []
        var madeButtons: [ScribbleNSButton] = []
        var madeEfforts: [ScribbleNSButton] = []
        var madeDetails: [NSTextField] = []
        for role in ProjectModelRole.allCases {
            let button = ScribbleNSButton.make("", identifier: "aere.context.models.\(role.rawValue)", target: nil, action: nil)
            button.look = .popUp
            let effort = ScribbleNSButton.make("Default", identifier: "aere.context.models.\(role.rawValue).effort", target: nil, action: nil)
            effort.look = .popUp
            effort.isHidden = true
            let detail = SettingsText.note("")
            madeButtons.append(button)
            madeEfforts.append(effort)
            madeDetails.append(detail)
            madeRows.append(SettingsRowView(rowID: "aere.context.models.\(role.rawValue)", label: role.title, notes: [detail], controls: [button, effort]))
        }
        let customize = ScribbleNSButton.flat("Customize…", identifier: "aere.context.models.customize", target: nil, action: nil)
        let useDefaults = ScribbleNSButton.flat("Use defaults", identifier: "aere.context.models.useDefaults", target: nil, action: nil)
        summaryRow = SettingsRowView(rowID: "aere.context.models.summary", label: "Using AI Agents defaults", notes: [summaryDetail],
                                     controls: [customize, useDefaults])
        roleRows = madeRows
        super.init(frame: frameRect)
        buttons = madeButtons
        effortButtons = madeEfforts
        details = madeDetails
        customizeButton = customize
        useDefaultsButton = useDefaults
        ScribbleLabels.identify(self, "aere.context.models", label: "Models")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        for button in buttons {
            button.target = self
            button.action = #selector(pressed(_:))
        }
        for effort in effortButtons {
            effort.target = self
            effort.action = #selector(effortPressed(_:))
        }
        customizeButton.target = self
        customizeButton.action = #selector(customizePressed)
        useDefaultsButton.target = self
        useDefaultsButton.action = #selector(useDefaultsPressed)
        rows = [summaryRow] + roleRows
        rows.forEach(addSubview)
        updateVisibility()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func pressed(_ sender: ScribbleNSButton) {
        guard !isReadOnly, let index = buttons.firstIndex(where: { $0 === sender }) else { return }
        onPress?(ProjectModelRole.allCases[index], sender)
    }

    @objc private func effortPressed(_ sender: ScribbleNSButton) {
        guard !isReadOnly, let index = effortButtons.firstIndex(where: { $0 === sender }) else { return }
        onPressEffort?(ProjectModelRole.allCases[index], sender)
    }

    @objc private func customizePressed() {
        guard !isReadOnly else { return }
        setExpanded(true)
    }

    @objc private func useDefaultsPressed() {
        guard !isReadOnly else { return }
        isExpanded = false
        onResetToDefaults?()
        updateVisibility()
        settingsHeightChanged()
    }

    func setExpanded(_ expanded: Bool) {
        guard isExpanded != expanded else { return }
        isExpanded = expanded
        updateVisibility()
        onExpandedChanged?(expanded)
        settingsHeightChanged()
    }

    private var showsRoleRows: Bool { summary.isCustomized || isExpanded }

    private func updateVisibility() {
        let expanded = showsRoleRows
        summaryRow.label.stringValue = summary.title
        summaryDetail.stringValue = summary.detail
        summaryDetail.isHidden = summary.detail.isEmpty
        customizeButton.isHidden = expanded || isReadOnly
        useDefaultsButton.isHidden = !expanded || isReadOnly
        var activeRows: [SettingsRowView] = [summaryRow]
        for (index, role) in ProjectModelRole.allCases.enumerated() {
            let show = expanded && presentRoles.contains(role)
            roleRows[index].isHidden = !show
            if show { activeRows.append(roleRows[index]) }
        }
        rows = activeRows
        summaryRow.needsLayout = true
        roleRows.forEach { $0.needsLayout = true }
        needsLayout = true
    }

    func apply(_ models: [Row], summary: Summary? = nil, isReadOnly: Bool) {
        self.models = models
        if let summary { self.summary = summary }
        self.isReadOnly = isReadOnly
        let byRole = Dictionary(models.map { ($0.role, $0) }, uniquingKeysWith: { first, _ in first })
        presentRoles = Set(byRole.keys)
        for (index, role) in ProjectModelRole.allCases.enumerated() {
            guard let model = byRole[role] else {
                buttons[index].title = ""
                buttons[index].isEnabled = false
                effortButtons[index].isHidden = true
                details[index].stringValue = ""
                continue
            }
            buttons[index].title = model.value
            buttons[index].isEnabled = !isReadOnly
            buttons[index].setAccessibilityLabel("\(role.title) model")
            buttons[index].setAccessibilityValue(model.value)
            buttons[index].invalidateIntrinsicContentSize()
            if let effortTitle = model.effortTitle {
                effortButtons[index].isHidden = false
                effortButtons[index].title = effortTitle
                effortButtons[index].isEnabled = !isReadOnly
                effortButtons[index].setAccessibilityLabel("\(role.title) effort")
                effortButtons[index].setAccessibilityValue(effortTitle)
                effortButtons[index].invalidateIntrinsicContentSize()
            } else {
                effortButtons[index].isHidden = true
            }
            details[index].stringValue = model.detail
        }
        updateVisibility()
        settingsHeightChanged()
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        rows.filter { !$0.isHidden }.map { $0.height(forWidth: width) }.reduce(0, +)
    }

    override func layout() {
        super.layout()
        var y: CGFloat = 0
        for row in rows where !row.isHidden {
            let height = row.height(forWidth: bounds.width)
            row.frame = NSRect(x: 0, y: y, width: bounds.width, height: height)
            y += height
        }
    }
}

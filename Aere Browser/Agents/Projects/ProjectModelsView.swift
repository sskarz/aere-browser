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
        /// Harness shown as a brand logo inside this role row (`a16` Option A).
        var agentKind: AgentPaneAgentKind? = nil
        /// True when the selected model belongs to OpenCode Go.
        var isGo: Bool = false
    }

    struct Summary: Equatable {
        var isCustomized: Bool
        /// "Using AI Agents defaults" or "Custom for this project"
        var title: String
        /// "Antigravity · OpenCode"
        var detail: String
        /// Harnesses shown as compact stacked logos on the collapsed summary row (`a16` Option A).
        var agentKinds: [AgentPaneAgentKind] = []
    }

    private final class LogoStackView: NSView {
        private var logos: [AgentBrandLogoView] = []
        private let logoSize: CGFloat = 20
        private let overlap: CGFloat = 6

        override var isFlipped: Bool { true }
        override var intrinsicContentSize: NSSize {
            guard !logos.isEmpty else { return .zero }
            let width = logoSize + CGFloat(max(0, logos.count - 1)) * (logoSize - overlap)
            return NSSize(width: width, height: logoSize)
        }

        func show(_ kinds: [AgentPaneAgentKind]) {
            var unique: [AgentPaneAgentKind] = []
            for kind in kinds where !unique.contains(kind) { unique.append(kind) }
            logos.forEach { $0.removeFromSuperview() }
            logos = unique.map { kind in
                let view = AgentBrandLogoView(logo: AereAgent(kind: kind).logo, size: logoSize)
                addSubview(view)
                return view
            }
            let size = intrinsicContentSize
            frame.size = size
            isHidden = logos.isEmpty
            invalidateIntrinsicContentSize()
            needsLayout = true
            superview?.needsLayout = true
        }

        override func layout() {
            super.layout()
            for (index, logo) in logos.enumerated() {
                logo.frame = NSRect(x: CGFloat(index) * (logoSize - overlap), y: 0, width: logoSize, height: logoSize)
            }
        }
    }

    /// Compact **`Go`** pill badge matching iOS `OpenCodeGoBadge` (used when `Row.isGo` is true).
    final class GoBadgeView: NSView {
        private let label = NSTextField(labelWithString: "Go")

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect == .zero ? NSRect(x: 0, y: 0, width: 26, height: 18) : frameRect)
            label.font = .systemFont(ofSize: 10, weight: .bold)
            label.alignment = .center
            label.textColor = AereTheme.Swatch.unread.nsColor
            addSubview(label)
            setAccessibilityElement(true)
            setAccessibilityRole(.staticText)
            setAccessibilityLabel("OpenCode Go")
            isHidden = true
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override var isFlipped: Bool { true }
        override var intrinsicContentSize: NSSize { NSSize(width: 26, height: 18) }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            label.textColor = AereTheme.Swatch.unread.nsColor
            needsDisplay = true
        }

        override func layout() {
            super.layout()
            label.frame = NSRect(x: 0, y: max(0, (bounds.height - 13) / 2), width: bounds.width, height: 13)
        }

        override func draw(_ dirtyRect: NSRect) {
            let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)
            let accent = AereTheme.Swatch.unread.nsColor
            accent.withAlphaComponent(0.12).setFill()
            path.fill()
            accent.withAlphaComponent(0.32).setStroke()
            path.lineWidth = 1
            path.stroke()
        }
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
    private(set) var goBadges: [GoBadgeView] = []
    private(set) var customizeButton: ScribbleNSButton!
    private(set) var useDefaultsButton: ScribbleNSButton!
    private let summaryRow: SettingsRowView
    private let summaryDetail = SettingsText.note("")
    private let summaryLogos: LogoStackView
    private let roleRows: [SettingsRowView]
    private var roleLogos: [AgentBrandLogoView] = []
    private var presentRoles: Set<ProjectModelRole> = Set(ProjectModelRole.allCases)
    private var details: [NSTextField] = []
    /// An archived project's settings show, but don't change.
    private(set) var isReadOnly = false

    override init(frame frameRect: NSRect) {
        var madeRows: [SettingsRowView] = []
        var madeButtons: [ScribbleNSButton] = []
        var madeEfforts: [ScribbleNSButton] = []
        var madeGoBadges: [GoBadgeView] = []
        var madeDetails: [NSTextField] = []
        var madeLogos: [AgentBrandLogoView] = []
        for role in ProjectModelRole.allCases {
            let button = ScribbleNSButton.make("", identifier: "aere.context.models.\(role.rawValue)", target: nil, action: nil)
            button.look = .popUp
            let effort = ScribbleNSButton.make("Default", identifier: "aere.context.models.\(role.rawValue).effort", target: nil, action: nil)
            effort.look = .popUp
            effort.isHidden = true
            let goBadge = GoBadgeView()
            let detail = SettingsText.note("")
            let logo = AgentBrandLogoView(logo: nil, size: 24)
            madeButtons.append(button)
            madeEfforts.append(effort)
            madeGoBadges.append(goBadge)
            madeDetails.append(detail)
            madeLogos.append(logo)
            madeRows.append(SettingsRowView(rowID: "aere.context.models.\(role.rawValue)", label: role.title, notes: [detail], controls: [goBadge, button, effort], leading: logo))
        }
        let customize = ScribbleNSButton.flat("Customize\u{2026}", identifier: "aere.context.models.customize", target: nil, action: nil)
        let useDefaults = ScribbleNSButton.flat("Use defaults", identifier: "aere.context.models.useDefaults", target: nil, action: nil)
        let stack = LogoStackView()
        stack.isHidden = true
        summaryLogos = stack
        summaryRow = SettingsRowView(rowID: "aere.context.models.summary", label: "Using AI Agents defaults", notes: [summaryDetail],
                                     controls: [customize, useDefaults], leading: stack)
        roleRows = madeRows
        super.init(frame: frameRect)
        buttons = madeButtons
        effortButtons = madeEfforts
        goBadges = madeGoBadges
        details = madeDetails
        roleLogos = madeLogos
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
        summaryLogos.show(expanded ? [] : summary.agentKinds)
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
                goBadges[index].isHidden = true
                roleLogos[index].logo = nil
                details[index].stringValue = ""
                continue
            }
            roleLogos[index].logo = model.agentKind.flatMap { AereAgent(kind: $0).logo }
            goBadges[index].isHidden = !model.isGo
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

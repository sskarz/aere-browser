//
//  ProjectModelsView.swift
//  Aere Browser
//
//  (Project models, 2026-12-22) "Models" in a project's settings (`aere.context.models`): a row for the coordinator and one for
//  the threads, each with its model as a pop-up button (`aere.context.models.coordinator` / `.thread`), and a line that says
//  whether Aere picks it. The menu is `BrowserWindowController.projectModelMenu`. What the settings mean: `ProjectModels`.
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
    }

    var onPress: ((ProjectModelRole, NSView) -> Void)?
    private(set) var models: [Row] = []
    private(set) var rows: [SettingsRowView] = []
    private(set) var buttons: [ScribbleNSButton] = []
    private var details: [NSTextField] = []
    /// An archived project's settings show, but don't change.
    private(set) var isReadOnly = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.context.models", label: "Models")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        for role in ProjectModelRole.allCases {
            let button = ScribbleNSButton.make("", identifier: "aere.context.models.\(role.rawValue)", target: self, action: #selector(pressed(_:)))
            button.look = .popUp
            let detail = SettingsText.note("")
            buttons.append(button)
            details.append(detail)
            rows.append(SettingsRowView(rowID: "aere.context.models.\(role.rawValue)", label: role.title, notes: [detail], controls: [button]))
        }
        rows.forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func pressed(_ sender: ScribbleNSButton) {
        guard !isReadOnly, let index = buttons.firstIndex(where: { $0 === sender }) else { return }
        onPress?(ProjectModelRole.allCases[index], sender)
    }

    func apply(_ models: [Row], isReadOnly: Bool) {
        self.models = models
        self.isReadOnly = isReadOnly
        for (index, model) in models.enumerated() where buttons.indices.contains(index) {
            buttons[index].title = model.value
            buttons[index].isEnabled = !isReadOnly
            buttons[index].setAccessibilityLabel("\(model.role.title) model")
            buttons[index].setAccessibilityValue(model.value)
            buttons[index].invalidateIntrinsicContentSize()
            details[index].stringValue = model.detail
        }
        rows.forEach { $0.needsLayout = true }
        settingsHeightChanged()
    }

    func height(forWidth width: CGFloat) -> CGFloat { rows.map { $0.height(forWidth: width) }.reduce(0, +) }

    override func layout() {
        super.layout()
        var y: CGFloat = 0
        for row in rows {
            let height = row.height(forWidth: bounds.width)
            row.frame = NSRect(x: 0, y: y, width: bounds.width, height: height)
            y += height
        }
    }
}

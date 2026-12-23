//
//  ProjectModelsView.swift
//  Aere Browser
//
//  (Project models, 2026-12-22) The Context tab's Models section (`aere.context.models`): a row for the coordinator and
//  one for the threads, each with its model as a button (`aere.context.models.coordinator` / `.thread`) that opens the
//  menu to change it, and a line under it that says whether Aere picks it. The menu is
//  `BrowserWindowController.projectModelMenu`. What the settings mean: `ProjectModels`.
//

import AppKit
import Foundation

final class ProjectModelsView: FlippedView {
    struct Row: Equatable {
        var role: ProjectModelRole
        /// The model's name ("Opus 5.6").
        var value: String
        /// "Automatic: Claude Code’s biggest model."
        var detail: String
    }

    var onPress: ((ProjectModelRole, NSView) -> Void)?
    private(set) var rows: [Row] = []
    private let heading = ProjectContextView.heading("Models")
    private var titles: [NSTextField] = []
    private var details: [NSTextField] = []
    private(set) var buttons: [ProjectTextLinkButton] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.context.models", label: "Models")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        addSubview(heading)
        for role in ProjectModelRole.allCases {
            let title = ScribbleLabels.body(role.title, size: 14.5, swatch: .ink, weight: .medium)
            let detail = ScribbleLabels.body("", size: 13)
            let button = ProjectTextLinkButton(title: "", identifier: "aere.context.models.\(role.rawValue)", size: 14, isQuiet: true)
            button.onPress = { [weak self, weak button] in
                guard let self, let button, !self.isReadOnly else { return }
                self.onPress?(role, button)
            }
            titles.append(title)
            details.append(detail)
            buttons.append(button)
            [title, detail, button].forEach(addSubview)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// An archived project's settings show, but don't change.
    private(set) var isReadOnly = false

    func apply(_ rows: [Row], isReadOnly: Bool) {
        self.rows = rows
        self.isReadOnly = isReadOnly
        for (index, row) in rows.enumerated() where buttons.indices.contains(index) {
            buttons[index].title = isReadOnly ? row.value : "\(row.value) ▾"
            buttons[index].setAccessibilityLabel("\(row.role.title) model")
            buttons[index].setAccessibilityValue(row.value)
            details[index].stringValue = row.detail
            details[index].toolTip = row.detail
        }
        needsLayout = true
    }

    static let rowHeight: CGFloat = 50
    var preferredHeight: CGFloat { ProjectContextView.headingHeight + CGFloat(rows.count) * Self.rowHeight }

    override func layout() {
        super.layout()
        heading.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 22)
        for index in buttons.indices {
            let y = ProjectContextView.headingHeight + CGFloat(index) * Self.rowHeight
            // The name keeps its room; a long model name is cut in the button.
            let titleWidth: CGFloat = 96
            let width = min(buttons[index].preferredWidth, max(60, bounds.width - titleWidth))
            titles[index].frame = NSRect(x: 0, y: y + 1, width: titleWidth, height: 20)
            buttons[index].frame = NSRect(x: bounds.width - width, y: y, width: width, height: 22)
            details[index].frame = NSRect(x: 0, y: y + 23, width: bounds.width, height: 18)
        }
    }
}

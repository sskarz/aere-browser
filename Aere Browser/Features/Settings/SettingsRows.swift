//
//  SettingsRows.swift
//  Aere Browser
//
//  (Settings redesign) A setting written down as data: its words, how to read it and how to change it. `SettingsRowSet` makes
//  the rows with their switches, menus and buttons, and reads them all again when something changed. One entry in
//  `AereSettingsPaneView.sections(of:)` is all a feature needs to appear in Settings.
//

import AppKit

/// A line under a row's label (empty hides it).
struct SettingsNote {
    var identifier: String?
    var swatch: AereTheme.Swatch = .settingsInkSecondary
    let text: @MainActor () -> String

    init(_ identifier: String? = nil, swatch: AereTheme.Swatch = .settingsInkSecondary, _ text: @escaping @MainActor () -> String) {
        self.identifier = identifier
        self.swatch = swatch
        self.text = text
    }
}

struct SettingsButtonSpec {
    let identifier: String
    let title: String
    var isEnabled: @MainActor () -> Bool = { true }
    let action: @MainActor () -> Void
}

struct SettingsRowSpec {
    enum Control {
        /// `label` is what VoiceOver reads when it differs from the row's.
        case toggle(identifier: String, label: String? = nil, isOn: @MainActor () -> Bool, set: @MainActor (Bool) -> Void)
        /// Two pictures of a window, with the sidebar at the left or at the right (on = right).
        case sides(identifier: String, label: String, isOn: @MainActor () -> Bool, set: @MainActor (Bool) -> Void)
        /// The button has `identifier`, each choice `<identifier>.<choice id>`.
        case menu(identifier: String, choices: [(id: String, title: String)], selected: @MainActor () -> String, set: @MainActor (String) -> Void)
        case buttons([SettingsButtonSpec])
        /// Nothing to press.
        case none(identifier: String)

        var identifier: String {
            switch self {
            case let .toggle(id, _, _, _), let .sides(id, _, _, _), let .menu(id, _, _, _), let .none(id): id
            case let .buttons(buttons): buttons.first?.identifier ?? ""
            }
        }
    }

    let label: String
    let control: Control
    var notes: [SettingsNote] = []
    var tutorial: SettingsTutorial?
    /// Belongs to the row above it.
    var isIndented = false
    var isEnabled: @MainActor () -> Bool = { true }
    /// As wide as the row, under it.
    var detail: (any SettingsMeasured)?
    /// Words that find it in search, but aren't on the page.
    var otherWords = ""
}

/// Rows made from specs, and their controls by identifier.
@MainActor
final class SettingsRowSet: NSObject {
    private struct Entry {
        let spec: SettingsRowSpec
        let row: SettingsRowView
        let controls: [NSView]
    }
    private var entries: [Entry] = []
    private(set) var toggles: [String: ScribbleToggle] = [:]
    private(set) var menus: [String: ScribbleMenuButton] = [:]
    private(set) var buttons: [String: ScribbleNSButton] = [:]
    private(set) var notes: [String: NSTextField] = [:]
    /// After a person changed something here.
    var onChange: (() -> Void)?

    func row(_ spec: SettingsRowSpec) -> SettingsRowView {
        var controls: [NSView] = []
        switch spec.control {
        case let .toggle(id, label, _, _):
            let toggle = ScribbleToggle(identifier: id, label: label ?? spec.label, target: self, action: #selector(toggled(_:)))
            toggle.look = .onOff
            toggles[id] = toggle
            controls = [toggle]
        case let .sides(id, label, _, _):
            let toggle = SidebarSideToggle(identifier: id, label: label, target: self, action: #selector(toggled(_:)))
            toggles[id] = toggle
            controls = [toggle]
        case let .menu(id, _, _, _):
            let button = ScribbleMenuButton(identifier: id, title: "")
            button.usePopUpLook()
            button.button.setAccessibilityLabel(spec.label)
            button.menuProvider = { [weak self] in self?.menu(spec) ?? NSMenu() }
            menus[id] = button
            controls = [button]
        case let .buttons(specs):
            for spec in specs {
                let button = ScribbleNSButton.make(spec.title, identifier: spec.identifier, target: self, action: #selector(pressed(_:)))
                button.look = .flat
                buttons[spec.identifier] = button
                controls.append(button)
            }
        case .none: break
        }
        let labels = spec.notes.map { note in
            let label = SettingsText.note(note.text())
            if note.swatch != .settingsInkSecondary { label.textColor = note.swatch.nsColor }
            if let id = note.identifier {
                ScribbleLabels.identify(label, id)
                notes[id] = label
            }
            return label
        }
        let row = SettingsRowView(rowID: spec.control.identifier, label: spec.label, notes: labels, controls: controls,
                                  tutorial: spec.tutorial, isIndented: spec.isIndented, detail: spec.detail)
        row.otherWords = spec.otherWords
        entries.append(Entry(spec: spec, row: row, controls: controls))
        return row
    }

    /// Reads every setting again.
    func refresh() {
        for entry in entries {
            let spec = entry.spec, isEnabled = spec.isEnabled()
            entry.row.isAvailable = isEnabled
            switch spec.control {
            case let .toggle(id, _, isOn, _), let .sides(id, _, isOn, _):
                toggles[id]?.isOn = isOn()
                toggles[id]?.isEnabled = isEnabled
            case let .menu(id, choices, selected, _):
                let chosen = selected()
                let title = choices.first { $0.id == chosen }?.title ?? chosen
                if menus[id]?.title != title { menus[id]?.title = title }
                menus[id]?.button.isEnabled = isEnabled
            case let .buttons(specs):
                for button in specs { buttons[button.identifier]?.isEnabled = isEnabled && button.isEnabled() }
            case .none: break
            }
            for (label, note) in zip(entry.row.notes, spec.notes) {
                let text = note.text()
                if label.stringValue != text { label.stringValue = text }
                label.isHidden = text.isEmpty
            }
            entry.row.needsLayout = true
        }
    }

    @objc private func toggled(_ sender: ScribbleToggle) {
        for entry in entries where entry.controls.contains(where: { $0 === sender }) {
            switch entry.spec.control {
            case let .toggle(_, _, _, set), let .sides(_, _, _, set): set(sender.isOn)
            default: break
            }
        }
        onChange?()
    }

    @objc private func pressed(_ sender: ScribbleNSButton) {
        for entry in entries {
            guard case let .buttons(specs) = entry.spec.control, let index = entry.controls.firstIndex(where: { $0 === sender }) else { continue }
            specs[index].action()
        }
        onChange?()
    }

    private func menu(_ spec: SettingsRowSpec) -> NSMenu {
        let menu = NSMenu()
        guard case let .menu(id, choices, selected, set) = spec.control else { return menu }
        let chosen = selected()
        for choice in choices {
            let item = ClosureMenuItem(title: choice.title, identifier: "\(id).\(choice.id)") { [weak self] in
                set(choice.id)
                self?.onChange?()
            }
            item.state = choice.id == chosen ? .on : .off
            menu.addItem(item)
        }
        return menu
    }
}

/// Which side the sidebar is on: two small windows to pick from. It is a switch underneath (on = right), so it reads and
/// presses like one; a click picks the picture under the pointer, ← and → pick a side.
final class SidebarSideToggle: ScribbleToggle {
    private static let choice = NSSize(width: 86, height: 74)
    private static let gap: CGFloat = 8

    override var intrinsicContentSize: NSSize { NSSize(width: 2 * Self.choice.width + Self.gap, height: Self.choice.height) }

    private func frame(right: Bool) -> CGRect {
        CGRect(x: right ? Self.choice.width + Self.gap : 0, y: 0, width: Self.choice.width, height: Self.choice.height)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard isEnabled, let right = [false, true].first(where: { frame(right: $0).contains(point) }), right != isOn else { return }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123: if isOn { performClick(nil) }
        case 124: if !isOn { performClick(nil) }
        default: super.keyDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        for right in [false, true] {
            let isChosen = right == isOn, frame = frame(right: right)
            let edge = CGPath(roundedRect: frame.insetBy(dx: 1.2, dy: 1.2), cornerWidth: 10, cornerHeight: 10, transform: nil)
            if isChosen { ScribbleFlat.stroke(ctx, edge, .accent, width: showsKeyboardFocus ? ScribbleFlat.focusLine : 1.6, dark: dark) }
            let window = CGRect(x: frame.minX + 4, y: 5, width: 78, height: 46)
            ScribbleFlat.fill(ctx, CGPath(roundedRect: window, cornerWidth: 6, cornerHeight: 6, transform: nil), .pictureCoral, dark: dark)
            let page = CGRect(x: window.minX + (right ? 4 : 25), y: window.minY + 4, width: 49, height: 38)
            ScribbleFlat.fill(ctx, CGPath(roundedRect: page, cornerWidth: 4, cornerHeight: 4, transform: nil), .settingsCard, dark: dark)
            let lines = CGMutablePath()
            for line in 0..<3 {
                let x = window.minX + (right ? 58 : 6), y = window.minY + 11 + CGFloat(line) * 8
                lines.addLines(between: [CGPoint(x: x, y: y), CGPoint(x: x + 13, y: y)])
            }
            ScribbleFlat.stroke(ctx, lines, .ink, width: 2, dark: dark)
            let text = (right ? "Right" : "Left") as NSString
            let attributes: [NSAttributedString.Key: Any] = [.font: AereTheme.nsBodyFont(size: 12, weight: isChosen ? .bold : .medium),
                                                             .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark)]
            let size = text.size(withAttributes: attributes)
            text.draw(at: CGPoint(x: frame.midX - size.width / 2, y: 53), withAttributes: attributes)
        }
    }
}

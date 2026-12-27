//
//  ProjectKitItemView.swift
//  Aere Browser
//
//  (Project tools and skills, 2026-12-22) A row of "Tools and skills" in a project's settings: its picture, the name, two lines,
//  its switch and `···`. What it opens and what its menu has is the tool's or the skill's own (`ProjectToolRowView`,
//  `ProjectSkillRowView`).
//

import AppKit
import Foundation
import SwiftUI

class ProjectKitItemView: KeyedItemView {
    struct Look: Equatable {
        var name: String
        var line: String
        var detail: String
        var isOn: Bool
        var hasProblem: Bool
        var picture: ProjectItemPictureView.Face
        /// (Project sign-in) What it needs of the person now, as a button on the row: "Sign In".
        var action: String?
    }

    /// An archived project's: it can only be taken out.
    var isReadOnly = false { didSet { if isReadOnly != oldValue { toggle.isHidden = isReadOnly; needsLayout = true } } }
    let baseID: String
    let moreButton: ScribbleIconButton
    let actionButton: ProjectTextLinkButton
    let toggle: ScribbleToggle
    var onAction: (() -> Void)?
    var onSwitch: ((Bool) -> Void)?
    private var look: Look?
    private let picture = ProjectItemPictureView(.glyph(.puzzle))
    private let nameLabel = ScribbleLabels.body("", size: 15, swatch: .ink, weight: .medium)
    private let lineLabel = ScribbleLabels.body("", size: 13)
    private let detailLabel = ScribbleLabels.body("", size: 12.5)
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }

    static let preferredHeight: CGFloat = 68

    init(itemID: String, kind: String, identifier: String, optionsLabel: String) {
        baseID = identifier
        moreButton = ScribbleIconButton(glyph: .chevronDown, identifier: identifier + ".more", label: optionsLabel)
        actionButton = ProjectTextLinkButton(title: "", identifier: identifier + ".action", size: 14)
        toggle = ScribbleToggle(identifier: identifier + ".toggle", label: "On in this project")
        super.init(itemID: itemID, kind: kind)
        toggle.look = .onOff
        ScribbleLabels.identify(self, identifier, label: "")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        for label in [nameLabel, lineLabel, detailLabel] {
            label.lineBreakMode = .byTruncatingTail
            label.setAccessibilityElement(false)
        }
        moreButton.target = self
        moreButton.action = #selector(morePressed)
        moreButton.lineWidth = 1.3
        itemMenu = { [weak self] in self?.rowMenu() ?? ItemMenu() }
        actionButton.isHidden = true
        actionButton.onPress = { [weak self] in self?.onAction?() }
        toggle.target = self
        toggle.action = #selector(switched)
        onSpace = { [weak self] in
            guard let self, !self.isReadOnly else { return }
            self.toggle.performClick(nil)
        }
        let parts: [NSView] = [picture, nameLabel, lineLabel, detailLabel, actionButton, toggle, moreButton]
        parts.forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ look: Look) {
        self.look = look
        nameLabel.stringValue = look.name
        nameLabel.textColor = (look.isOn ? AereTheme.Swatch.ink : .inkSecondary).nsColor
        lineLabel.stringValue = look.line
        lineLabel.textColor = (look.hasProblem ? AereTheme.Swatch.warningText : .inkSecondary).nsColor
        detailLabel.stringValue = look.detail
        picture.face = look.picture
        picture.isDim = !look.isOn
        toggle.isOn = look.isOn
        toggle.setAccessibilityLabel("\(look.name) in this project")
        let action = isReadOnly ? nil : look.action
        actionButton.isHidden = action == nil
        if let action, actionButton.title != action { actionButton.title = action }
        setAccessibilityLabel(look.name)
        setAccessibilityValue("\(look.line), \(look.detail)")
        toolTip = look.hasProblem ? look.line : nil
        needsLayout = true
        needsDisplay = true
    }

    /// The menu's lines about the sign-in of a row that has one.
    func signInItems(_ look: ProjectContextView.SignInLook, onSignOut: @escaping () -> Void) -> [ItemMenu.Entry] {
        func press(_ title: String) -> ItemMenu.Entry { .action(.init(title, "\(baseID).signIn") { [weak self] in self?.onAction?() }) }
        switch look {
        case .none: return []
        case .wanted: return [press("Sign In…")]
        case .waiting: return [press("Cancel Sign-In")]
        case .wantsMore, .done: return [press("Sign In Again…"), .action(.init("Sign Out", "\(baseID).signOut", onSignOut))]
        }
    }

    /// What a tile or a line in the Context tab says of it.
    var hasProblem: Bool { look?.hasProblem ?? false }
    var isOn: Bool { look?.isOn ?? true }
    var face: ProjectItemPictureView.Face { picture.face }

    @objc private func switched() { onSwitch?(toggle.isOn) }

    /// (Each kind of row has its own.)
    func rowMenu() -> ItemMenu { ItemMenu() }

    func menu() -> NSMenu { rowMenu().build() ?? NSMenu() }

    @objc private func morePressed() {
        menu().popUp(positioning: nil, at: NSPoint(x: moreButton.frame.minX, y: moreButton.frame.maxY + 2), in: self)
    }

    override func accessibilityPerformPress() -> Bool {
        guard let onOpen else { return false }
        onOpen()
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseUp(with event: NSEvent) {
        guard event.clickCount == 1, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onOpen?()
    }

    override func layout() {
        super.layout()
        let x: CGFloat = 58, right = bounds.width - 34
        picture.place(NSRect(x: 10, y: (bounds.height - 36) / 2, width: 36, height: 36))
        moreButton.frame = NSRect(x: right + 4, y: (bounds.height - 24) / 2, width: 24, height: 24)
        let size = toggle.isHidden ? .zero : toggle.intrinsicContentSize
        toggle.frame = NSRect(x: right - size.width, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        let action = actionButton.isHidden ? 0 : actionButton.preferredWidth, end = right - (size.width == 0 ? 0 : size.width + 10)
        actionButton.frame = NSRect(x: end - action, y: (bounds.height - 22) / 2, width: action, height: 22)
        let width = max(0, end - x - 6 - action)
        nameLabel.frame = NSRect(x: x, y: 6, width: width, height: 21)
        lineLabel.frame = NSRect(x: x, y: 27, width: width, height: 18)
        detailLabel.frame = NSRect(x: x, y: 45, width: width, height: 17)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard hovering, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ScribbleFlat.fill(ctx, CGPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerWidth: 9, cornerHeight: 9, transform: nil), .settingsHover,
                          dark: AereTheme.Swatch.isDark(effectiveAppearance))
    }
}

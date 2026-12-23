//
//  ProjectKitItemView.swift
//  Aere Browser
//
//  (Project tools and skills, 2026-12-22) A row of the Context tab's Tools and Skills sections: a glyph, the name, two lines,
//  and `···`. What it opens and what its menu has is the tool's or the skill's own (`ProjectToolRowView`,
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
        var glyph: ScribbleGlyph
        /// (Project sign-in) What it needs of the person now, as a button on the row: "Sign In".
        var action: String?
    }

    /// An archived project's: it can only be taken out.
    var isReadOnly = false
    let baseID: String
    let moreButton: ScribbleIconButton
    let actionButton: ProjectTextLinkButton
    var onAction: (() -> Void)?
    private var look: Look?
    private let nameLabel = ScribbleLabels.body("", size: 15, swatch: .ink, weight: .medium)
    private let lineLabel = ScribbleLabels.body("", size: 13)
    private let detailLabel = ScribbleLabels.body("", size: 12.5)
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }

    static let preferredHeight: CGFloat = 68

    init(itemID: String, kind: String, identifier: String, optionsLabel: String) {
        baseID = identifier
        moreButton = ScribbleIconButton(glyph: .chevronDown, identifier: identifier + ".more", label: optionsLabel)
        actionButton = ProjectTextLinkButton(title: "", identifier: identifier + ".action", size: 14)
        super.init(itemID: itemID, kind: kind)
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
        [nameLabel, lineLabel, detailLabel, actionButton, moreButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ look: Look) {
        self.look = look
        nameLabel.stringValue = look.name
        nameLabel.textColor = (look.isOn ? AereTheme.Swatch.ink : .inkSecondary).nsColor
        lineLabel.stringValue = look.line
        lineLabel.textColor = (look.hasProblem ? AereTheme.Swatch.warningText : .inkSecondary).nsColor
        detailLabel.stringValue = look.detail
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
        let x: CGFloat = 36
        let right = bounds.width - 34
        moreButton.frame = NSRect(x: right + 4, y: 10, width: 24, height: 24)
        let action = actionButton.isHidden ? 0 : actionButton.preferredWidth
        actionButton.frame = NSRect(x: right - action, y: 5, width: action, height: 22)
        nameLabel.frame = NSRect(x: x, y: 6, width: max(0, right - x - 4 - action), height: 21)
        lineLabel.frame = NSRect(x: x, y: 27, width: right - x - 4, height: 18)
        detailLabel.frame = NSRect(x: x, y: 45, width: right - x - 4, height: 17)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let look, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        if hovering {
            ctx.addPath(ScribblePen.roughRoundedRect(bounds.insetBy(dx: 1, dy: 1), radius: 8, seed: AereTheme.seed(for: itemID),
                                                     wobble: 0.35, outline: false).cgPath)
            ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.16) ?? .clear)
            ctx.fillPath()
        }
        ctx.addPath(look.glyph.path(in: CGRect(x: 10, y: 9, width: 18, height: 18), seed: AereTheme.seed(for: look.name)))
        let swatch: AereTheme.Swatch = look.hasProblem ? .warningText : look.isOn ? .ink : .inkFaint
        ctx.setStrokeColor(swatch.cgColor(dark: dark))
        ctx.setLineWidth(1.4)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}

//
//  ScribbleFlatControls.swift
//  Aere Browser
//
//  (Settings redesign) The quiet drawing of the Scribble controls for rows in Settings: a flat button, a pop-up menu
//  button and a switch. The controls are the same ones as everywhere (`ScribbleNSButton`, `ScribbleMenuButton`,
//  `ScribbleToggle`); only `look` differs, so they press, read out and are found the same way.
//

import AppKit
import SwiftUI

/// A flat control's outlines.
enum ScribbleFlat {
    static let line: CGFloat = 1.5
    static let softLine: CGFloat = 1.4
    /// The line round the control the keyboard is on.
    static let focusLine: CGFloat = 2.4
    /// Something that can't be used now.
    static let dimmed: CGFloat = 0.45
    static let cornerRadius: CGFloat = 8

    static func stroke(_ ctx: CGContext, _ path: CGPath, _ swatch: AereTheme.Swatch, width: CGFloat, dark: Bool) {
        ctx.addPath(path)
        ctx.setStrokeColor(swatch.cgColor(dark: dark))
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }

    static func fill(_ ctx: CGContext, _ path: CGPath, _ swatch: AereTheme.Swatch, dark: Bool) {
        ctx.addPath(path)
        ctx.setFillColor(swatch.cgColor(dark: dark))
        ctx.fillPath()
    }
}

extension ScribbleNSButton {
    private static let flatInset: CGFloat = 13
    private static let popUpInset: CGFloat = 11
    private static let arrows = CGSize(width: 9, height: 13)

    /// What is drawn: a pop-up menu draws its own arrows instead of a "▾" in its title.
    private var flatTitle: String {
        look == .popUp ? title.trimmingCharacters(in: CharacterSet(charactersIn: " ▾")) : title
    }

    var flatSize: NSSize {
        let text = ceil((flatTitle as NSString).size(withAttributes: [.font: titleFont]).width)
        let width = look == .popUp ? Self.popUpInset + text + 7 + Self.arrows.width + 9 : text + 2 * Self.flatInset
        return NSSize(width: width, height: Self.flatHeight)
    }

    func drawFlat(_ ctx: CGContext, dark: Bool, hovering: Bool) {
        let height = min(bounds.height, Self.flatHeight)
        let face = CGRect(x: 1, y: (bounds.height - height) / 2 + 1, width: bounds.width - 2, height: height - 2)
        let path = ScribblePen.roughRoundedRect(face, radius: ScribbleFlat.cornerRadius, seed: seed, wobble: 0.2, outline: false).cgPath
        ctx.saveGState()
        defer { ctx.restoreGState() }
        if !isEnabled { ctx.setAlpha(ScribbleFlat.dimmed) }
        let lit = isEnabled && (hovering || isHighlighted)
        let paper: AereTheme.Swatch = look == .popUp ? .settingsPaper : .settingsCard
        let fill: AereTheme.Swatch = style == .primary ? .ink : isHighlighted ? .settingsField : lit ? .settingsHover : paper
        ScribbleFlat.fill(ctx, path, fill, dark: dark)
        let quiet = look == .popUp && !lit
        ScribbleFlat.stroke(ctx, path, quiet ? .settingsLine : .ink, width: quiet ? ScribbleFlat.softLine : ScribbleFlat.line, dark: dark)
        if showsKeyboardFocus { ScribbleFlat.stroke(ctx, path, .accent, width: ScribbleFlat.focusLine, dark: dark) }

        let swatch = labelSwatch ?? (style == .primary ? .onInk : .ink)
        let attributes: [NSAttributedString.Key: Any] = [.font: titleFont, .foregroundColor: swatch.resolved(dark: dark)]
        let text = flatTitle as NSString, size = text.size(withAttributes: attributes)
        let y = face.midY - size.height / 2
        guard look == .popUp else {
            return text.draw(at: CGPoint(x: face.midX - size.width / 2, y: y), withAttributes: attributes)
        }
        let arrows = CGRect(x: face.maxX - 8 - Self.arrows.width, y: face.midY - Self.arrows.height / 2, width: Self.arrows.width, height: Self.arrows.height)
        text.draw(with: CGRect(x: Self.popUpInset, y: y, width: max(0, arrows.minX - 5 - Self.popUpInset), height: size.height),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
        let marks = CGMutablePath()
        marks.addLines(between: [CGPoint(x: 1.5, y: 4.5), CGPoint(x: 4.5, y: 1.5), CGPoint(x: 7.5, y: 4.5)])
        marks.addLines(between: [CGPoint(x: 1.5, y: 8.5), CGPoint(x: 4.5, y: 11.5), CGPoint(x: 7.5, y: 8.5)])
        var place = CGAffineTransform(translationX: arrows.minX, y: arrows.minY)
        if let moved = marks.copy(using: &place) { ScribbleFlat.stroke(ctx, moved, .ink, width: ScribbleFlat.line, dark: dark) }
    }
}

extension ScribbleToggle {
    static let switchSize = NSSize(width: 38, height: 22)

    func drawSwitch(_ ctx: CGContext, dark: Bool) {
        let size = Self.switchSize
        let track = CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
            .insetBy(dx: 1, dy: 1)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        if !isEnabled { ctx.setAlpha(ScribbleFlat.dimmed) }
        let path = CGPath(roundedRect: track, cornerWidth: track.height / 2, cornerHeight: track.height / 2, transform: nil)
        ScribbleFlat.fill(ctx, path, isOn ? .ink : .settingsField, dark: dark)
        ScribbleFlat.stroke(ctx, path, showsKeyboardFocus ? .accent : .ink, width: showsKeyboardFocus ? ScribbleFlat.focusLine : ScribbleFlat.line, dark: dark)
        let knob = track.height - 5
        let x = isOn ? track.maxX - 2.5 - knob : track.minX + 2.5
        let circle = CGPath(ellipseIn: CGRect(x: x, y: track.midY - knob / 2, width: knob, height: knob), transform: nil)
        ScribbleFlat.fill(ctx, circle, .settingsCard, dark: dark)
        ScribbleFlat.stroke(ctx, circle, .ink, width: ScribbleFlat.line, dark: dark)
    }
}

extension ScribbleNSButton {
    /// A flat button for a row in Settings.
    static func flat(_ title: String, identifier: String, style: Style = .secondary, target: AnyObject?, action: Selector?) -> ScribbleNSButton {
        let button = make(title, identifier: identifier, style: style, target: target, action: action)
        button.look = .flat
        return button
    }
}

extension ScribbleMenuButton {
    /// A pop-up menu for a row in Settings. `label`: what it is for (VoiceOver).
    static func popUp(identifier: String, title: String, label: String) -> ScribbleMenuButton {
        let button = ScribbleMenuButton(identifier: identifier, title: title)
        button.button.setAccessibilityLabel(label)
        button.usePopUpLook()
        return button
    }

    /// A flat button that opens a menu ("⋯").
    static func flat(identifier: String, title: String) -> ScribbleMenuButton {
        let button = ScribbleMenuButton(identifier: identifier, title: title)
        button.button.look = .flat
        button.button.setAccessibilityLabel(title)
        return button
    }
}

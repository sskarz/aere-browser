//
//  ScribbleSolidControls.swift
//  Aere Browser
//
//  (2026-12-29, docs/design/cards-and-buttons.md) How buttons look on a card: a solid face without outline or shadow, a
//  bare one that shows its face under the pointer, Stop's red ring, and the small dock of buttons that lies on a picture.
//

import AppKit
import SwiftUI

extension NSView {
    /// What this view draws differently next fades in over what it shows now.
    func fadeNextChange() {
        guard window?.isVisible == true, !AereTheme.reduceMotion, !AereLaunchOptions.current.isXCTestHost else { return }
        wantsLayer = true
        let fade = CATransition()
        fade.type = .fade
        fade.duration = AereMotion.Timing.toastFade
        layer?.add(fade, forKey: "fade")
    }
}

/// Stop, the same everywhere: a hand-drawn red ring with an ink square in it.
enum ScribbleStop {
    static func draw(_ ctx: CGContext, circle: CGRect, seed: Int, dark: Bool, hovering: Bool = false) {
        ctx.addEllipse(in: circle)
        ctx.setFillColor((hovering ? AereTheme.Swatch.buttonHover : .card).cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(ScribblePen.loop(in: circle, seed: seed, extraTurn: 0.08, tilt: 0, drift: 0.03).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
        ctx.setLineWidth(2)
        ctx.setLineCap(.round)
        ctx.strokePath()
        let side = (circle.width * 0.3).rounded()
        let square = CGRect(x: circle.midX - side / 2, y: circle.midY - side / 2, width: side, height: side)
        ctx.addPath(CGPath(roundedRect: square, cornerWidth: 2, cornerHeight: 2, transform: nil))
        ctx.setFillColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.fillPath()
    }
}

extension ScribbleNSButton {
    /// A solid button's frame: its face is 2 pt smaller, so it can sink when pressed.
    static let solidHeight: CGFloat = 34
    private static let sink: CGFloat = 2
    private static let iconSide: CGFloat = 18
    private static let iconGap: CGFloat = 6
    /// Room beside a bare button's title.
    private static let bareInset: CGFloat = 9

    /// What the icon adds before the title.
    var iconRoom: CGFloat { icon == nil || title.isEmpty ? 0 : Self.iconSide + Self.iconGap }

    func solidSize(titled text: String) -> NSSize {
        guard look != .stop, icon == nil || !text.isEmpty else { return NSSize(width: Self.solidHeight, height: Self.solidHeight) }
        func words(_ text: String) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: titleFont]).width) }
        let room = look == .bare || look == .row ? 2 * Self.bareInset + Self.sink : 30 + AereTheme.shadowOffset
        let done = doneTitle.map { words($0) + Self.iconSide + Self.iconGap } ?? 0
        return NSSize(width: max(words(text) + iconRoom, done) + room, height: Self.solidHeight)
    }

    private var pressedFace: CGRect {
        let shift: CGFloat = isHighlighted && isEnabled ? 1 : 0
        return CGRect(x: shift, y: shift, width: bounds.width - Self.sink, height: bounds.height - Self.sink)
    }

    func drawStop(_ ctx: CGContext, dark: Bool) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        if !isEnabled { ctx.setAlpha(ScribbleFlat.dimmed) }
        let face = pressedFace, side = min(face.width, face.height)
        let circle = CGRect(x: face.midX - side / 2, y: face.midY - side / 2, width: side, height: side).insetBy(dx: 1.5, dy: 1.5)
        ScribbleStop.draw(ctx, circle: circle, seed: seed, dark: dark, hovering: isEnabled && (isHovering || isHighlighted))
        if showsKeyboardFocus {
            ScribbleFlat.stroke(ctx, CGPath(ellipseIn: circle.insetBy(dx: -1, dy: -1), transform: nil), .ink, width: ScribbleFlat.softLine, dark: dark)
        }
    }

    func drawSolid(_ ctx: CGContext, dark: Bool) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        if !isEnabled { ctx.setAlpha(ScribbleFlat.dimmed) }
        let face = pressedFace
        let isMain = look == .solid && style == .primary
        let isLit = isEnabled && (isHovering || isHighlighted)
        let radius = min(AereTheme.compactCornerRadius, face.height / 2)
        let path = ScribblePen.roughRoundedRect(face, radius: radius, seed: seed, wobble: 0.4, outline: false).cgPath
        if look == .solid || isLit {
            let swatch = faceSwatch ?? (isMain ? (isLit ? .inkHover : .ink) : isLit ? .buttonHover : .button)
            ScribbleFlat.fill(ctx, path, swatch, dark: dark)
        }
        if showsKeyboardFocus {
            let inside = ScribblePen.roughRoundedRect(face.insetBy(dx: 1.2, dy: 1.2), radius: radius, seed: seed, wobble: 0.3, outline: false)
            ScribbleFlat.stroke(ctx, inside.cgPath, .accent, width: ScribbleFlat.focusLine, dark: dark)
        }
        if isCircled {
            ScribbleFlat.stroke(ctx, ScribblePen.loop(in: face.insetBy(dx: -4, dy: -4), seed: seed &+ 11).cgPath, .accent, width: AereTheme.marker, dark: dark)
        }

        let ink = labelSwatch ?? (isMain ? .onInk : .ink)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let attributes: [NSAttributedString.Key: Any] = [.font: titleFont, .foregroundColor: ink.resolved(dark: dark), .paragraphStyle: paragraph]
        let text = title as NSString, one = text.size(withAttributes: attributes)
        let inset = look == .bare || look == .row ? Self.bareInset : labelInset
        let room = face.width - 2 * inset - iconRoom
        // Too long for one line (`fittingSize`): wrapped, centred.
        let wraps = one.width > room + 0.5 && room > 20
        let size = wraps ? text.boundingRect(with: NSSize(width: room, height: 400), options: [.usesLineFragmentOrigin], attributes: attributes).size : one
        let width = ceil(size.width), start = look == .row ? face.minX + inset : face.midX - (width + iconRoom) / 2
        if let icon {
            let x = title.isEmpty ? face.midX - Self.iconSide / 2 : start
            // A glyph keeps room round its strokes, so it is drawn in a box a little bigger than it looks.
            let box = CGRect(x: x, y: face.midY - Self.iconSide / 2, width: Self.iconSide, height: Self.iconSide).insetBy(dx: -4, dy: -4)
            ScribbleFlat.stroke(ctx, icon.path(in: box, seed: seed), ink, width: 1.6, dark: dark)
        }
        text.draw(with: CGRect(x: start + iconRoom, y: face.midY - ceil(size.height) / 2, width: width + 1, height: ceil(size.height)),
                  options: [.usesLineFragmentOrigin], attributes: attributes)
    }

    /// Other words (and icon) on the button, the old ones fading into them: "Copy" becoming "Copied".
    func fade(to newTitle: String, icon newIcon: ScribbleGlyph?) {
        guard newTitle != title || newIcon != icon else { return }
        fadeNextChange()
        title = newTitle
        icon = newIcon
        needsDisplay = true
    }

    /// Says that it worked, on the button itself ("✓ Copied"), and is itself again after a moment.
    func flashDone() {
        guard let doneTitle, doneWork == nil else { return }
        let before = (title: title, icon: icon)
        fade(to: doneTitle, icon: .check)
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.doneWork = nil
                self?.fade(to: before.title, icon: before.icon)
            }
        }
        doneWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + AereMotion.Timing.doneStays, execute: work)
    }

    /// A button without a face until the pointer is over it: what a card can also do, at the far left of its row.
    static func bare(_ title: String, icon: ScribbleGlyph?, identifier: String, target: AnyObject?, action: Selector?) -> ScribbleNSButton {
        let button = make(title, identifier: identifier, target: target, action: action)
        button.look = .bare
        button.icon = icon
        return button
    }

    /// One of a card's list of things to do, as wide as the list.
    static func row(_ title: String, icon: ScribbleGlyph, identifier: String, target: AnyObject?, action: Selector?) -> ScribbleNSButton {
        let button = bare(title, icon: icon, identifier: identifier, target: target, action: action)
        button.look = .row
        return button
    }

    /// An icon alone, for what everybody knows by its picture. `label`: its tooltip and VoiceOver's name.
    static func icon(_ glyph: ScribbleGlyph, label: String, identifier: String, target: AnyObject?, action: Selector?) -> ScribbleNSButton {
        let button = bare("", icon: glyph, identifier: identifier, target: target, action: action)
        button.setAccessibilityLabel(label)
        button.toolTip = label
        return button
    }
}

/// The one row of buttons at the bottom of a card without a picture: extras at the far left, the main action at the bottom
/// right and the "no" beside it.
@MainActor
enum ScribbleButtonRow {
    static let gap: CGFloat = 6

    /// Lays the buttons out in `rect` (each at its own size, centred on the row's line). `trailing` reads left to right and
    /// ends at the right edge.
    static func layout(leading: [NSView] = [], trailing: [NSView], in rect: NSRect) {
        func place(_ view: NSView, x: CGFloat) {
            let size = view.intrinsicContentSize
            view.frame = NSRect(x: x, y: (rect.midY - size.height / 2).rounded(), width: size.width, height: size.height)
        }
        // A bare button's words, not its face, start at the edge.
        var x = rect.minX - ((leading.first as? ScribbleNSButton)?.look == .bare ? 9 : 0)
        for view in leading where !view.isHidden {
            place(view, x: x)
            x = view.frame.maxX + gap
        }
        var end = rect.maxX + 2
        for view in trailing.reversed() where !view.isHidden {
            end -= view.intrinsicContentSize.width
            place(view, x: end)
            end -= gap
        }
    }

    /// Lays rows (`ScribbleNSButton.row`) out under each other from `top`, their icons in line with the text above at `x`.
    static func stack(_ rows: [NSView], x: CGFloat, width: CGFloat, top: CGFloat) {
        var y = top
        for row in rows {
            row.frame = NSRect(x: x - 9, y: y, width: width + 18, height: ScribbleNSButton.solidHeight)
            y += ScribbleNSButton.solidHeight
        }
    }
}

/// A small raised strip of buttons on a picture, at its bottom centre: icons, then the main button. It can rest out of sight
/// until the pointer is over the picture.
final class ScribbleDockView: ScribbleDrawnView {
    static let pad: CGFloat = 5
    static let gap: CGFloat = 4
    /// Room round the strip for its soft shadow, inside the view.
    static let margin: CGFloat = 14
    /// The strip's distance from the picture's bottom.
    static let lift: CGFloat = 12
    /// How far it rises as it comes.
    private static let rise: CGFloat = 10

    private(set) var buttons: [NSView] = []
    /// False: out of sight, and nothing in it can be pressed.
    private(set) var isShown = true
    private var home: NSPoint = .zero
    private var travel = 0

    override var isFlipped: Bool { true }

    /// The buttons it holds, left to right. Hidden ones take no room.
    func setButtons(_ views: [NSView]) {
        buttons.forEach { $0.removeFromSuperview() }
        buttons = views
        views.forEach(addSubview)
        needsLayout = true
    }

    /// The strip itself, without the room for its shadow.
    var stripSize: NSSize {
        let shown = buttons.filter { !$0.isHidden }.map(\.intrinsicContentSize)
        let width = shown.reduce(0) { $0 + $1.width } + CGFloat(max(0, shown.count - 1)) * Self.gap
        return NSSize(width: width + 2 * Self.pad, height: (shown.map(\.height).max() ?? 0) + 2 * Self.pad)
    }

    /// Where the strip lies on a picture at `picture` (both in the superview, flipped).
    func strip(on picture: NSRect) -> NSRect {
        let size = stripSize
        return NSRect(x: (picture.midX - size.width / 2).rounded(), y: (picture.maxY - Self.lift - size.height).rounded(), width: size.width, height: size.height)
    }

    /// Puts the dock on a picture.
    func place(on picture: NSRect) {
        let strip = strip(on: picture)
        let target = strip.insetBy(dx: -Self.margin, dy: -Self.margin)
        if home != target.origin || frame.size != target.size {
            home = target.origin
            setFrameSize(target.size)
            if travel == 0 { setFrameOrigin(home) }
            needsDisplay = true
        }
        var x = Self.margin + Self.pad
        for button in buttons where !button.isHidden {
            let size = button.intrinsicContentSize
            // The faces are 2 pt smaller than the buttons at the right and bottom; the strip is even all round.
            button.frame = NSRect(x: x + 1, y: (bounds.midY - size.height / 2).rounded() + 1, width: size.width, height: size.height)
            x += size.width + Self.gap
        }
    }

    /// Shows it (it rises into place) or lets it go.
    func setShown(_ shown: Bool, animated: Bool) {
        guard shown != isShown else { return }
        isShown = shown
        travel += 1
        let trip = travel
        let away = NSPoint(x: home.x, y: home.y + Self.rise)
        guard animated, window?.isVisible == true, !AereTheme.reduceMotion, !AereLaunchOptions.current.isXCTestHost else {
            travel = 0
            alphaValue = shown ? 1 : 0
            setFrameOrigin(home)
            return
        }
        if shown, alphaValue < 0.05 { setFrameOrigin(away) }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = shown ? AereMotion.Timing.dockIn : AereMotion.Timing.dockOut
            context.timingFunction = (shown ? AereMotion.Curve.fastStart : .exit).timingFunction
            animator().alphaValue = shown ? 1 : 0
            animator().setFrameOrigin(shown ? home : away)
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.travel == trip else { return }
                self.travel = 0
                self.setFrameOrigin(self.home)
            }
        })
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isShown, !isHidden else { return nil }
        let local = convert(point, from: superview)
        guard bounds.insetBy(dx: Self.margin, dy: Self.margin).contains(local) else { return nil }
        return super.hitTest(point) ?? self
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let strip = bounds.insetBy(dx: Self.margin, dy: Self.margin)
        let seed = AereTheme.seed(for: identifier?.rawValue ?? "dock")
        let face = ScribblePen.roughRoundedRect(strip, radius: 14, seed: seed, wobble: 0.5, outline: false, anchored: true).cgPath
        ctx.saveGState()
        // The shadow's offset is in the window's directions: down is negative.
        ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 10, color: CGColor(gray: 0, alpha: 0.28))
        ScribbleFlat.fill(ctx, face, .card, dark: dark)
        ctx.restoreGState()
        let line = ScribblePen.roughRoundedRect(strip, radius: 14, seed: seed, wobble: 0.5, outline: true, anchored: true).cgPath
        ScribbleFlat.stroke(ctx, line, .ink, width: 1.6, dark: dark)
    }
}

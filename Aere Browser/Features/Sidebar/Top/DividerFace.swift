//
//  DividerFace.swift
//  Aere Browser
//
//  (Tabs on top) A tab as a notebook's divider: rounded above, open below, where the open one runs into the page.
//

import AppKit
import SwiftUI

/// How a sidebar row stands in the line across the top (nil on the row: it is a row of the list).
struct DividerLook: Equatable {
    /// The next pane of its Split View stands right beside it on that side.
    var joinsLeft = false
    var joinsRight = false
    /// It has a line below too: a pane of a split, or the tabs float over the page.
    var isClosed = false
}

enum DividerFace {
    enum State { case rest, hovered, shown, open }

    /// Below this width only the icon shows.
    static let iconOnly: CGFloat = 46

    static func draw(_ ctx: CGContext, in bounds: CGRect, look: DividerLook, state: State, seed: Int, dark: Bool) {
        let isOpen = state == .open || state == .shown
        // A closed face ends above the page's edge; an open one runs over it.
        let face = CGRect(x: 1, y: 1, width: bounds.width - 2, height: bounds.height - (look.isClosed ? TopTabs.join + 2 : 0) - 1)
        // What is cut off (the foot, a joined side) lies outside the view.
        let past: CGFloat = 14
        let box = CGRect(x: face.minX - (look.joinsLeft ? past : 0), y: face.minY,
                         width: face.width + (look.joinsLeft ? past : 0) + (look.joinsRight ? past : 0),
                         height: face.height + (look.isClosed ? 0 : past))
        ctx.saveGState()
        // Only the open one runs over the page card's edge.
        let foot = isOpen || look.isClosed ? 0 : TopTabs.join - 1
        ctx.clip(to: CGRect(x: look.joinsLeft ? 0 : -1, y: -1, width: bounds.width + (look.joinsRight ? 0 : 1) + (look.joinsLeft ? 0 : 1),
                            height: bounds.height + 1 - foot))
        ctx.addPath(ScribblePen.roughRoundedRect(box, radius: 9, seed: seed, wobble: 0.5, outline: false, anchored: true).cgPath)
        let card = AereTheme.Swatch.card.cgColor(dark: dark)
        ctx.setFillColor(isOpen ? card : card.copy(alpha: state == .hovered ? 0.6 : 0.3)!)
        ctx.fillPath()
        ctx.addPath(ScribblePen.roughRoundedRect(box, radius: 9, seed: seed, wobble: 0.5, outline: true, anchored: true).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark).copy(alpha: isOpen ? 1 : 0.6)!)
        ctx.setLineWidth(isOpen ? AereTheme.line : AereTheme.hairline)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        if look.joinsRight {
            // The dotted seam between two panes, as in the sidebar's card.
            let points = ScribblePen.linePoints(from: CGPoint(x: bounds.width - 0.8, y: 7), to: CGPoint(x: bounds.width - 0.8, y: face.maxY - 5),
                                                seed: seed &+ 3, wobble: 0.4, step: 6)
            ctx.addPath(ScribblePen.curve(through: points).cgPath)
            ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
            ctx.setLineWidth(AereTheme.hairline)
            ctx.setLineDash(phase: 0, lengths: [4, 3.5])
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    /// The red line under the name of the pane that has the keys.
    static func drawFocus(_ ctx: CGContext, under title: CGRect, textWidth: CGFloat, seed: Int, dark: Bool) {
        ctx.addPath(ScribblePen.underline(in: CGRect(x: title.minX + 2, y: title.maxY - 2, width: min(title.width - 4, textWidth), height: 4), seed: seed).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
        ctx.setLineWidth(1.8)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }
}

/// A button that stands in the tabs' line: Agents, how many tabs there are, what other devices have open.
final class DividerButton: ScribbleDrawnButton {
    enum Look { case divider, count }
    let look: Look
    var glyph: ScribbleGlyph? { didSet { needsDisplay = true } }
    /// In red after the words.
    var attention = 0 { didSet { if attention != oldValue { needsDisplay = true } } }
    var isOpen = false {
        didSet {
            guard isOpen != oldValue else { return }
            setAccessibilityValue(isOpen ? "selected" : "")
            needsDisplay = true
        }
    }
    var isClosedBelow = false { didSet { if isClosedBelow != oldValue { needsDisplay = true } } }
    var words = "" { didSet { if words != oldValue { needsDisplay = true } } }
    private var isHovering = false { didSet { if isHovering != oldValue { needsDisplay = true } } }
    private var area: NSTrackingArea?

    init(_ look: Look, identifier: String, label: String) {
        self.look = look
        super.init(frame: .zero)
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .none
        ScribbleLabels.identify(self, identifier, label: label)
        toolTip = label
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHoverArea(&area)
    }
    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance), seed = AereTheme.seed(for: identifier?.rawValue ?? "divider")
        let ink = AereTheme.Swatch.ink
        var middle = (bounds.height - TopTabs.join) / 2 + 1
        switch look {
        case .divider:
            DividerFace.draw(ctx, in: bounds, look: .init(isClosed: isClosedBelow), state: isOpen ? .open : isHovering || isHighlighted ? .hovered : .rest,
                             seed: seed, dark: dark)
        case .count:
            let face = bounds.insetBy(dx: 1.5, dy: 1.5)
            middle = bounds.midY
            ScribbleCardPainter.drawCard(ctx, rect: face, seed: seed, dark: dark, radius: 8, offset: 0, face: isHovering || isHighlighted ? .field : .card,
                                         lineWidth: AereTheme.hairline, wobble: 0.5, anchored: true)
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: AereTheme.nsBodyFont(size: 12.5, weight: isOpen || look == .count ? .semibold : .medium),
                                                         .foregroundColor: ink.resolved(dark: dark)]
        let size = (words as NSString).size(withAttributes: attributes)
        let count = attention > 99 ? "99+" : "\(attention)"
        let small: [NSAttributedString.Key: Any] = [.font: AereTheme.nsBodyFont(size: 10.5, weight: .bold),
                                                    .foregroundColor: AereTheme.Swatch.card.resolved(dark: dark)]
        let countSize = (count as NSString).size(withAttributes: small)
        let badge = attention > 0 ? max(17, countSize.width + 8) : 0
        let mark: CGFloat = glyph == nil ? 0 : 18
        let gap: CGFloat = words.isEmpty ? 0 : 4
        var x = (bounds.width - size.width - mark - (mark > 0 ? gap : 0) - (badge > 0 ? badge + 5 : 0)) / 2
        if let glyph {
            ctx.addPath(glyph.path(in: CGRect(x: x, y: middle - 9, width: 18, height: 18), seed: seed))
            ctx.setStrokeColor(ink.cgColor(dark: dark))
            ctx.setLineWidth(1.4)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.strokePath()
            x += mark + gap
        }
        (words as NSString).draw(at: CGPoint(x: x, y: middle - size.height / 2), withAttributes: attributes)
        if badge > 0 {
            let face = CGRect(x: x + size.width + 5, y: middle - 8.5, width: badge, height: 17)
            ctx.addPath(CGPath(roundedRect: face, cornerWidth: 8.5, cornerHeight: 8.5, transform: nil))
            ctx.setFillColor(AereTheme.Swatch.accent.cgColor(dark: dark))
            ctx.fillPath()
            (count as NSString).draw(at: CGPoint(x: face.midX - countSize.width / 2, y: face.midY - countSize.height / 2), withAttributes: small)
        }
        if showsKeyboardFocus { ItemFocusMark.draw(ctx, in: bounds, dark: dark) }
    }
}

/// The edges of tabs that are out of sight at one end of the line. A press brings them in.
final class DividerPileView: ScribbleDrawnButton {
    static let width: CGFloat = 15
    let isLeading: Bool
    var count = 0 {
        didSet {
            guard count != oldValue else { return }
            isHidden = count == 0
            needsDisplay = true
        }
    }

    init(leading: Bool) {
        isLeading = leading
        super.init(frame: .zero)
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .none
        ScribbleLabels.identify(self, "aere.top.pile.\(leading ? "left" : "right")", label: leading ? "Tabs to the left" : "Tabs to the right")
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let edges = min(3, count)
        for index in 0..<edges {
            // The one nearest the tabs lies on top.
            let inset = CGFloat(index) * 5
            let y = CGFloat(edges - 1 - index) * 1.5
            // Only its outer edge shows: the rest would be under the tabs. All of them end at the page's edge.
            let rect = CGRect(x: isLeading ? inset : -20 - inset, y: y, width: bounds.width + 20, height: bounds.height - y)
            let paper = AereTheme.Swatch.paper.cgColor(dark: dark)
            ctx.saveGState()
            ctx.clip(to: CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height - TopTabs.join - 0.5))
            ctx.addPath(CGPath(roundedRect: rect.insetBy(dx: 1, dy: 1), cornerWidth: 9, cornerHeight: 9, transform: nil))
            ctx.setFillColor(paper)
            ctx.fillPath()
            ctx.translateBy(x: rect.minX, y: rect.minY)
            DividerFace.draw(ctx, in: CGRect(origin: .zero, size: rect.size), look: .init(), state: isHighlighted ? .hovered : .rest, seed: AereTheme.seed(for: "pile\(index)"), dark: dark)
            ctx.restoreGState()
        }
    }
}

extension TopTabs {
    /// A dragged tab's picture on a card of its own, to be read over anything.
    @MainActor static func onPaper(_ picture: NSImage, dark: Bool) -> NSImage {
        let paper = NSColor(cgColor: AereTheme.Swatch.card.cgColor(dark: dark)) ?? .textBackgroundColor
        return NSImage(size: picture.size, flipped: false) { rect in
            paper.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8).fill()
            picture.draw(in: rect)
            return true
        }
    }
}

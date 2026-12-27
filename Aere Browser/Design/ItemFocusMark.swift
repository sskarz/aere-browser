//
//  ItemFocusMark.swift
//  Aere Browser
//
//  (Managing things) The line round the row the keys act on, the same in the sidebar and in a card's list.
//

import AppKit
import SwiftUI

final class ItemFocusMark: ScribbleDrawnView {
    init(identifier: String) {
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier)
        setAccessibilityElement(false)
        autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Goes round `view` (and away from where it was).
    func mark(_ view: NSView) {
        if superview !== view {
            removeFromSuperview()
            view.addSubview(self)
        }
        frame = view.bounds
    }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        Self.draw(ctx, in: bounds, dark: AereTheme.Swatch.isDark(effectiveAppearance))
    }

    static func draw(_ ctx: CGContext, in bounds: CGRect, dark: Bool) {
        ctx.addPath(ScribblePen.roughRoundedRect(bounds.insetBy(dx: 1.5, dy: 1.5), radius: 9, seed: AereTheme.seed(for: "itemFocus"),
                                                 wobble: 0.5, outline: true).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.marker * 0.8)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }
}

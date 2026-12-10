//
//  ReadingListViews.swift
//  Aere Browser
//
//  (2026-12-10 round 2) The Reading List row's leading picture in the Library: the hand-drawn reader glyph, with a
//  small inked dot at its top right while the item is unread (ink, never the red accent: the dot is a state, not
//  the cursor).
//

import AppKit
import SwiftUI

final class ReadingListRowMark: ScribbleDrawnView {
    let unread: Bool
    private let seed: Int

    init(unread: Bool, seed: Int) {
        self.unread = unread
        self.seed = seed
        super.init(frame: NSRect(x: 0, y: 0, width: 30, height: 28))
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let glyphRect = NSRect(x: 3, y: 3, width: 22, height: 22)
        ctx.addPath(ScribbleGlyph.reader.path(in: glyphRect, seed: seed))
        ctx.setStrokeColor((unread ? AereTheme.Swatch.ink : AereTheme.Swatch.inkSecondary).cgColor(dark: dark))
        ctx.setLineWidth(1.6)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        guard unread else { return }
        let disc = NSRect(x: bounds.width - 9, y: 1, width: 8, height: 8)
        ctx.addPath(ScribblePen.loop(in: disc, seed: seed, extraTurn: 0.05, tilt: 0, drift: 0.02, wobble: 0.03).cgPath)
        ctx.setFillColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(1.2)
        ctx.drawPath(using: .fillStroke)
    }
}

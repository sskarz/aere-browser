//
//  SpaceLookOverlay.swift
//  Aere Browser
//
//  (#470) One Space's look (preset paper / theme face, or its colour blend) painted once into a layer-backed view.
//  A swipe or a slide between Spaces lays one over the sidebar's background and one over the bezel's ring, and the
//  blend between the two Spaces' colours is only that view's `alphaValue` (composited by Core Animation at the
//  display's rate), instead of the window's backgrounds being redrawn every frame (what `SpaceColorTransition`'s
//  30 fps timer did). The view draws when it is first shown, never again while it moves.
//

import AppKit
import Foundation
import QuartzCore

final class SpaceLookOverlayView: NSView {
    /// The ring this overlay is limited to (the bezel); nil = the whole view.
    struct Ring: Equatable {
        var thickness: CGFloat
        var cornerRadius: CGFloat
        /// Kept clear of the overlay on the inner edge (the bezel's ink line).
        var line: CGFloat
    }

    let look: SpaceLook
    /// The window's whole content in this view's coordinates, so the blend lines up with the window's.
    private(set) var canvas: CGRect
    /// This view's origin in the window's content (the paper's phase).
    private(set) var phase: CGPoint
    private let systemDark: Bool
    private let ring: Ring?
    /// How many times the look was painted (tests: once per overlay, whatever the progress).
    private(set) var drawCount = 0

    init(frame: NSRect, look: SpaceLook, canvas: CGRect, phase: CGPoint, systemDark: Bool, ring: Ring? = nil) {
        self.look = look
        self.canvas = canvas
        self.phase = phase
        self.systemDark = systemDark
        self.ring = ring
        super.init(frame: frame)
        wantsLayer = true
        alphaValue = 0
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// (Round 3) The sidebar this overlay lies over moved (a floating sidebar hidden / revealed, the sidebar's side):
    /// the blend lines up with the window's again. A stock overlay is not drawn before its first showing, so this is
    /// two assignments; a drawn one repaints.
    func realign(canvas: CGRect, phase: CGPoint) {
        guard canvas != self.canvas || phase != self.phase else { return }
        self.canvas = canvas
        self.phase = phase
        if drawCount > 0 { needsDisplay = true }
    }

    override func layout() {
        super.layout()
        guard let ring else { return }
        // Even-odd ring: the window's edge in, the inner rounded edge (and the ink line on it) out.
        let outer = CGPath(rect: bounds, transform: nil)
        let hole = bounds.insetBy(dx: ring.thickness - ring.line / 2, dy: ring.thickness - ring.line / 2)
        let path = CGMutablePath()
        path.addPath(outer)
        path.addPath(CGPath(roundedRect: hole, cornerWidth: ring.cornerRadius, cornerHeight: ring.cornerRadius, transform: nil))
        let mask = CAShapeLayer()
        mask.frame = bounds
        mask.path = path
        mask.fillRule = .evenOdd
        layer?.mask = mask
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        drawCount += 1
        let scale = window?.backingScaleFactor ?? 2
        if ring != nil, look.color == nil {
            // The bezel's ring of a preset Space is its theme's face.
            ctx.setFillColor(look.theme.face.cgColor(dark: systemDark))
            ctx.fill(bounds)
        } else {
            SpaceBackdrop.paint(ctx, look: look, rect: dirtyRect, canvas: canvas, systemDark: systemDark, scale: scale,
                                phase: phase)
        }
    }
}

//
//  SpaceBackdrop.swift
//  Aere Browser
//
//  A Space's colour on the Mac: its appearance, and the blend painted behind the window.
//

import AppKit
import SwiftUI

nonisolated extension SpaceRGB {
    var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: 1) }
}

nonisolated extension SpaceColor {
    /// The appearance the sidebar, header and bezel take in this Space (nil = follow the window).
    var appearanceName: NSAppearance.Name? {
        switch mode {
        case .light: .aqua
        case .dark: .darkAqua
        case .auto: nil
        }
    }
}

// MARK: - Painting

/// Paints a Space's custom colour: the blend, a faint dot grid and grain.
enum SpaceBackdrop {
    /// Fills `rect` (in the current context) with the blend laid out over `canvas` — the whole window's root
    /// view in the same coordinates, so the sidebar and the frame around it join seamlessly.
    /// (M15a) A Space look's background: its colour blend, else paper (`phase` aligns the paper's dot grid).
    @MainActor
    static func paint(_ ctx: CGContext, look: SpaceLook, rect: CGRect, canvas: CGRect, systemDark: Bool, scale: CGFloat,
                      phase: CGPoint = .zero) {
        if let color = look.color {
            fill(ctx, rect: rect, canvas: canvas, color: color, dark: color.isDark(systemDark: systemDark), scale: scale)
        } else {
            ScribbleTexture.fillPaper(ctx, rect: rect, dark: systemDark, scale: scale, phase: phase)
        }
    }

    /// (M15a) Draws `body` as one layer at `alpha` (a fading look).
    static func fade(_ ctx: CGContext, alpha: CGFloat, _ body: () -> Void) {
        ctx.saveGState()
        ctx.setAlpha(alpha)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        body()
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    static func fill(_ ctx: CGContext, rect: CGRect, canvas: CGRect, color: SpaceColor, dark: Bool, scale: CGFloat) {
        ctx.saveGState()
        ctx.clip(to: rect)
        drawBlend(ctx, canvas: canvas, colors: color.tints(dark: dark))
        let ink = (dark ? SpaceColor.darkInk : SpaceColor.lightInk).cgColor.copy(alpha: dark ? 0.14 : 0.10)!
        if let tile = ScribbleTexture.dots(ink, scale: scale) {
            let spacing = AereTheme.dotSpacing
            let origin = CGPoint(x: canvas.minX.truncatingRemainder(dividingBy: spacing),
                                 y: canvas.minY.truncatingRemainder(dividingBy: spacing))
            ctx.draw(tile, in: CGRect(origin: origin, size: CGSize(width: spacing, height: spacing)), byTiling: true)
        }
        drawGrain(ctx, canvas: canvas, amount: color.grain, scale: scale)
        ctx.restoreGState()
    }

    /// One colour fills. More blend softly, like Zen's and Arc's: the last colour rises from the bottom, the
    /// first glows from the top-left corner and (with three) the second from the top-right — radial washes
    /// over a base of their average.
    static func drawBlend(_ ctx: CGContext, canvas: CGRect, colors: [SpaceRGB]) {
        guard let first = colors.first else { return }
        let average = colors.dropFirst().reduce(first) { $0.mixed(with: $1, 0.5) }
        ctx.setFillColor((colors.count == 1 ? first : average).cgColor)
        ctx.fill(canvas)
        guard colors.count > 1, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return }
        func wash(_ color: SpaceRGB, from: CGFloat = 1) -> CGGradient? {
            CGGradient(colorsSpace: space, colors: [color.cgColor.copy(alpha: from)!, color.cgColor.copy(alpha: 0)!] as CFArray,
                       locations: [0, 1])
        }
        let reach = hypot(canvas.width, canvas.height)
        // Bottom-up wash of the last colour (to 60 % of the height).
        if let last = colors.last, let gradient = wash(last) {
            ctx.drawLinearGradient(gradient, start: CGPoint(x: canvas.midX, y: canvas.maxY),
                                   end: CGPoint(x: canvas.midX, y: canvas.maxY - canvas.height * 0.6), options: [])
        }
        if colors.count == 3, let gradient = wash(colors[1]) {
            ctx.drawRadialGradient(gradient, startCenter: CGPoint(x: canvas.maxX + canvas.width * 0.1, y: canvas.minY - canvas.height * 0.1),
                                   startRadius: 0, endCenter: CGPoint(x: canvas.maxX + canvas.width * 0.1, y: canvas.minY - canvas.height * 0.1),
                                   endRadius: reach * 0.85, options: [])
        }
        if let gradient = wash(first) {
            let corner = CGPoint(x: canvas.minX - canvas.width * 0.1, y: canvas.minY - canvas.height * 0.1)
            ctx.drawRadialGradient(gradient, startCenter: corner, startRadius: 0, endCenter: corner,
                                   endRadius: reach * (colors.count == 3 ? 0.85 : 1.0), options: [])
        }
    }

    static func drawGrain(_ ctx: CGContext, canvas: CGRect, amount: Double, scale: CGFloat) {
        guard amount > 0.001, let tile = grainTile(scale: scale) else { return }
        let size = CGFloat(grainPixels) / max(scale, 1)
        ctx.saveGState()
        ctx.setBlendMode(.overlay)
        ctx.setAlpha(CGFloat(amount) * 0.55)
        ctx.draw(tile, in: CGRect(x: canvas.minX, y: canvas.minY, width: size, height: size), byTiling: true)
        ctx.restoreGState()
    }

    private static let grainPixels = 128
    private static var grainTiles: [CGFloat: CGImage] = [:]

    /// A fixed (seeded) tile of grey noise, so the grain never shimmers between redraws.
    static func grainTile(scale: CGFloat) -> CGImage? {
        if let tile = grainTiles[scale] { return tile }
        let n = grainPixels
        var pixels = [UInt8](repeating: 0, count: n * n)
        var state: UInt32 = 0x9E3779B9
        for i in pixels.indices {
            state ^= state << 13
            state ^= state >> 17
            state ^= state << 5
            pixels[i] = UInt8(truncatingIfNeeded: 64 + Int(state % 128))
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: n,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                                  provider: provider, decode: nil, shouldInterpolate: false,
                                  intent: .defaultIntent) else { return nil }
        grainTiles[scale] = image
        return image
    }

    /// A disc showing the blend (Space dots, preset swatches).
    static func fillDisc(_ ctx: CGContext, in rect: CGRect, color: SpaceColor, dark: Bool) {
        ctx.saveGState()
        ctx.addEllipse(in: rect)
        ctx.clip()
        // Discs are small: show each colour a little stronger than the chrome so it reads at 12 pt.
        drawBlend(ctx, canvas: rect, colors: zip(color.tints(dark: dark), color.stops).map { tint, stop in
            tint.mixed(with: SpaceColor.dotColor(stop, dark: dark), 0.35)
        })
        ctx.restoreGState()
    }

    /// A Space's disc (sidebar dot, swipe card): its colour blend, or the preset theme's face, inside a hand-drawn
    /// ink circle.
    static func drawSpaceDisc(_ ctx: CGContext, in disc: CGRect, color: SpaceColor?, theme: SpaceTheme, seed: Int,
                              dark: Bool, lineWidth: CGFloat) {
        if let color {
            fillDisc(ctx, in: disc, color: color, dark: dark)
        } else {
            ctx.addEllipse(in: disc)
            ctx.setFillColor(theme.face.cgColor(dark: dark))
            ctx.fillPath()
        }
        ctx.addPath(ScribblePen.loop(in: disc, seed: seed, extraTurn: 0.06, tilt: 0, drift: 0.01, wobble: 0.03).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(lineWidth)
        ctx.strokePath()
    }
}

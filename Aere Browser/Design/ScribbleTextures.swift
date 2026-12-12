//
//  ScribbleTextures.swift
//  Aere Browser
//
//  The two Scribble textures — the 50% checkerboard used for hard offset shadows, and the paper dot grid —
//  rendered once with CoreGraphics into cached CGImage tiles (no UIKit), plus the SwiftUI pieces built on
//  them: ScribblePaperBackground and the AppKit paper fill.
//

import AppKit
import CoreGraphics
import SwiftUI

enum ScribbleTexture {
    private static var cache: [String: CGImage] = [:]
    /// Tiles kept before the cache starts over. Ordinary drawing needs a handful (a few colours × the screens'
    /// scales), but the checker's `scale` comes from the context's transform: an Easel card's shadow drawn at every
    /// zoom of a pinch (bounds-scaled board) made a new tile per zoom value, and the cache only ever grew.
    private static let cacheLimit = 64

    private static func store(_ image: CGImage?, for key: String) {
        if cache.count >= cacheLimit { cache.removeAll(keepingCapacity: true) }
        cache[key] = image
    }

    /// 2×2-cell checkerboard tile in `color`; one cell = `cell` points, rendered at `scale` pixels per point.
    static func checker(_ color: CGColor, cell: CGFloat = AereTheme.checkerCell, scale: CGFloat) -> CGImage? {
        // Drawing a card asks for its shadow tile every time: the last answers are found without building the
        // string key (colour conversion + formatting cost about as much as drawing the card, #549).
        if let hit = recentCheckers.first(where: { $0.cell == cell && $0.scale == scale && $0.color == color }) { return hit.image }
        let key = "c-\(colorKey(color))-\(cell)-\(scale)"
        if let image = cache[key] {
            rememberChecker(color, cell, scale, image)
            return image
        }
        let px = max(1, Int((cell * scale).rounded()))
        guard let ctx = makeContext(width: px * 2, height: px * 2) else { return nil }
        ctx.setFillColor(color)
        ctx.fill(CGRect(x: 0, y: 0, width: px, height: px))
        ctx.fill(CGRect(x: px, y: px, width: px, height: px))
        let image = ctx.makeImage()
        store(image, for: key)
        if let image { rememberChecker(color, cell, scale, image) }
        return image
    }

    private static var recentCheckers: [(color: CGColor, cell: CGFloat, scale: CGFloat, image: CGImage)] = []

    private static func rememberChecker(_ color: CGColor, _ cell: CGFloat, _ scale: CGFloat, _ image: CGImage) {
        recentCheckers.append((color, cell, scale, image))
        if recentCheckers.count > 8 { recentCheckers.removeFirst() }
    }

    /// One round dot centred in a `spacing`-point tile.
    static func dots(_ color: CGColor, spacing: CGFloat = AereTheme.dotSpacing, dot: CGFloat = AereTheme.dotSize,
                     scale: CGFloat) -> CGImage? {
        let key = "d-\(colorKey(color))-\(spacing)-\(dot)-\(scale)"
        if let image = cache[key] { return image }
        let px = max(2, Int((spacing * scale).rounded()))
        guard let ctx = makeContext(width: px, height: px) else { return nil }
        ctx.setFillColor(color)
        let d = dot * scale
        let o = (CGFloat(px) - d) / 2
        ctx.fillEllipse(in: CGRect(x: o, y: o, width: d, height: d))
        let image = ctx.makeImage()
        store(image, for: key)
        return image
    }

    /// Fill `area` with the checkerboard in `color` (for NSView/CoreGraphics drawing). `cell` is in the
    /// context's user space; pattern phase is anchored to the user-space origin so shadows don't crawl.
    static func fillChecker(_ ctx: CGContext, area: CGPath, color: CGColor, cell: CGFloat) {
        ctx.saveGState()
        ctx.addPath(area)
        ctx.clip()
        let b = area.boundingBoxOfPath
        // Average out cells too small to resolve on the device (avoids moiré).
        let deviceCell = ctx.convertToDeviceSpace(CGSize(width: cell, height: cell))
        if abs(deviceCell.width) < 2 {
            ctx.setFillColor(color.copy(alpha: color.alpha * 0.5) ?? color)
            ctx.fill(b)
        } else if let tile = checker(color, cell: cell, scale: abs(deviceCell.width) / cell) {
            // One tiled-image draw instead of thousands of cell rects: CoreAnimation turns a path of N rects
            // into a shape union that grows quadratically (a window-sized card shadow took over a minute to
            // render after zoom). The tile grid starts at the user-space origin, so shadows don't crawl.
            let t = 2 * cell
            let origin = CGPoint(x: (b.minX / t).rounded(.down) * t, y: (b.minY / t).rounded(.down) * t)
            ctx.draw(tile, in: CGRect(origin: origin, size: CGSize(width: t, height: t)), byTiling: true)
        }
        ctx.restoreGState()
    }

    private static func makeContext(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    private static func colorKey(_ color: CGColor) -> String {
        (color.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components ?? [])
            .map { String(Int(($0 * 255).rounded())) }.joined(separator: ",")
    }

}

// MARK: - Paper background

/// Warm paper with a faint dot grid (ink-dark paper in dark mode).
struct ScribblePaperBackground: View {
    var showsDots = true
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        AereTheme.paper
            .overlay {
                if showsDots,
                   let image = ScribbleTexture.dots(AereTheme.Swatch.dots.cgColor(dark: scheme == .dark), scale: displayScale) {
                    Rectangle().fill(ImagePaint(image: Image(decorative: image, scale: displayScale), scale: 1))
                }
            }
            .accessibilityHidden(true)
    }
}

// MARK: - Paper (AppKit)

extension ScribbleTexture {
    /// Paints warm paper plus the dot grid into `rect` (CoreGraphics; for NSView backgrounds). `phase` is the
    /// view's origin in the window's content view, so neighbouring views' dot grids line up seamlessly.
    static func fillPaper(_ ctx: CGContext, rect: CGRect, dark: Bool, scale: CGFloat, showsDots: Bool = true,
                          phase: CGPoint = .zero) {
        ctx.setFillColor(AereTheme.Swatch.paper.cgColor(dark: dark))
        ctx.fill(rect)
        guard showsDots, let tile = dots(AereTheme.Swatch.dots.cgColor(dark: dark), scale: scale) else { return }
        let spacing = AereTheme.dotSpacing
        let origin = CGPoint(x: -phase.x.truncatingRemainder(dividingBy: spacing),
                             y: -phase.y.truncatingRemainder(dividingBy: spacing))
        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.draw(tile, in: CGRect(origin: origin, size: CGSize(width: spacing, height: spacing)), byTiling: true)
        ctx.restoreGState()
    }
}

//
//  SpaceColor.swift
//  Aere Browser
//
//  A Space's custom colour (Arc's / Zen's theme picker): one to three colours placed on a dot pad (the
//  extra ones follow the main colour by a colour harmony) and blended across the window chrome, an intensity (pale → vivid), a grain amount and a
//  light/auto/dark mode for the sidebar. Stored as JSON in `spaces.color` (schema v10); nil means the
//  Space uses its preset `SpaceTheme` as before.
//
//  This is the one place the chrome uses gradients: they are the user's own choice. Everything drawn on top
//  (ink outlines, checker shadows, the dot grid) stays Scribble.
//

import AppKit
import SwiftUI

/// An sRGB colour as plain doubles (nonisolated maths for tints, contrast and gradients).
nonisolated struct SpaceRGB: Hashable, Sendable {
    var r: Double, g: Double, b: Double

    init(r: Double, g: Double, b: Double) {
        // (M15a QA, #314) NaN survives min/max and traps in `hex`: it reads as 0.
        self.r = r.isNaN ? 0 : min(max(r, 0), 1)
        self.g = g.isNaN ? 0 : min(max(g, 0), 1)
        self.b = b.isNaN ? 0 : min(max(b, 0), 1)
    }

    init(hex: UInt32) {
        self.init(r: Double((hex >> 16) & 0xFF) / 255, g: Double((hex >> 8) & 0xFF) / 255, b: Double(hex & 0xFF) / 255)
    }

    /// HSB → RGB. `h` wraps (0 = red, 1/3 = green, 2/3 = blue).
    static func hsb(_ h: Double, _ s: Double, _ v: Double) -> SpaceRGB {
        let h = (h.truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1) * 6
        let s = min(max(s, 0), 1), v = min(max(v, 0), 1)
        let i = Int(h) % 6, f = h - Double(Int(h))
        let p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f))
        switch i {
        case 0: return SpaceRGB(r: v, g: t, b: p)
        case 1: return SpaceRGB(r: q, g: v, b: p)
        case 2: return SpaceRGB(r: p, g: v, b: t)
        case 3: return SpaceRGB(r: p, g: q, b: v)
        case 4: return SpaceRGB(r: t, g: p, b: v)
        default: return SpaceRGB(r: v, g: p, b: q)
        }
    }

    /// (hue, saturation, brightness) of this colour.
    var hsb: (h: Double, s: Double, v: Double) {
        let maxC = max(r, g, b), minC = min(r, g, b), delta = maxC - minC
        var h = 0.0
        if delta > 0 {
            if maxC == r { h = ((g - b) / delta).truncatingRemainder(dividingBy: 6) }
            else if maxC == g { h = (b - r) / delta + 2 }
            else { h = (r - g) / delta + 4 }
            h /= 6
            if h < 0 { h += 1 }
        }
        return (h, maxC == 0 ? 0 : delta / maxC, maxC)
    }

    func mixed(with other: SpaceRGB, _ t: Double) -> SpaceRGB {
        SpaceRGB(r: r + (other.r - r) * t, g: g + (other.g - g) * t, b: b + (other.b - b) * t)
    }

    /// WCAG relative luminance.
    var luminance: Double {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    func contrast(with other: SpaceRGB) -> Double {
        let a = luminance, b = other.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    var hex: UInt32 {
        UInt32((r * 255).rounded()) << 16 | UInt32((g * 255).rounded()) << 8 | UInt32((b * 255).rounded())
    }

    var hexString: String { String(format: "#%06X", hex) }

    var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: 1) }
}

nonisolated struct SpaceColor: Codable, Hashable, Sendable {
    /// A point on the pad: the angle around its centre is the hue (0 = red, at the top, going clockwise), the
    /// distance from the centre is the saturation.
    struct Stop: Codable, Hashable, Sendable {
        var hue: Double
        var saturation: Double

        init(hue: Double, saturation: Double) {
            // (tear, 2026-12-13) Idempotent: a hue already in 0..<1 is kept bit for bit (adding 1 and taking the
            // remainder again drifted by one ulp for hues in (-1, 0)).
            var wrapped = hue.truncatingRemainder(dividingBy: 1)
            if wrapped < 0 { wrapped += 1 }
            if wrapped >= 1 || wrapped == 0 { wrapped = 0 }  // also -0.0 → 0
            self.hue = wrapped
            self.saturation = min(max(saturation, 0), 1)
        }
    }

    /// The sidebar's appearance in this Space. Auto follows the system.
    enum Mode: String, Codable, CaseIterable, Sendable {
        case light, auto, dark

        var displayName: String {
            switch self {
            case .light: "Light"
            case .auto: "Auto"
            case .dark: "Dark"
            }
        }
    }

    /// How the other colours follow the main one (Zen / Arc): fixed hue offsets at the main colour's
    /// saturation. Nil = free (older colours, or one colour).
    enum Harmony: String, Codable, CaseIterable, Sendable {
        case complementary, singleAnalogous, splitComplementary, analogous, triadic

        /// Hue offsets in degrees, clockwise on the pad.
        var angles: [Double] {
            switch self {
            case .complementary: [180]
            case .singleAnalogous: [310]
            case .splitComplementary: [150, 210]
            case .analogous: [50, 310]
            case .triadic: [120, 240]
            }
        }

        var displayName: String {
            switch self {
            case .complementary: "Complementary"
            case .singleAnalogous: "Analogous"
            case .splitComplementary: "Split complementary"
            case .analogous: "Analogous"
            case .triadic: "Triadic"
            }
        }

        /// The harmonies for `count` colours, in the order the harmony button cycles them.
        static func options(forCount count: Int) -> [Harmony] { allCases.filter { $0.angles.count + 1 == count } }
    }

    static let maxStops = 3

    var stops: [Stop]
    var harmony: Harmony?
    /// 0 = barely tinted paper, 1 = as vivid as stays legible.
    var intensity: Double
    /// Film grain over the blend, 0 = none.
    var grain: Double
    var mode: Mode

    init(stops: [Stop], harmony: Harmony? = nil, intensity: Double = 0.55, grain: Double = 0.25, mode: Mode = .auto) {
        self.stops = stops
        self.harmony = harmony
        self.intensity = intensity
        self.grain = grain
        self.mode = mode
        self = normalized.applyingHarmony()
    }

    /// The other stops placed by `harmony` around the main one (when the count matches).
    func applyingHarmony() -> SpaceColor {
        guard let harmony, let main = stops.first, harmony.angles.count + 1 == stops.count else { return self }
        var copy = self
        copy.stops = [main] + harmony.angles.map { Stop(hue: main.hue + $0 / 360, saturation: main.saturation) }
        return copy
    }

    /// Clamped to 1–3 stops and 0…1 sliders (stored JSON may come from anywhere).
    var normalized: SpaceColor {
        var copy = self
        copy.stops = Array(stops.prefix(Self.maxStops)).map { Stop(hue: $0.hue, saturation: $0.saturation) }
        if copy.stops.isEmpty { copy.stops = [Stop(hue: 0.6, saturation: 0.5)] }
        copy.intensity = intensity.isFinite ? min(max(intensity, 0), 1) : 0.55
        copy.grain = grain.isFinite ? min(max(grain, 0), 1) : 0
        if let harmony, harmony.angles.count + 1 != copy.stops.count { copy.harmony = nil }
        return copy
    }

    // MARK: Storage

    var encoded: String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func decode(_ text: String?) -> SpaceColor? {
        guard let data = text?.data(using: .utf8), !data.isEmpty,
              let color = try? JSONDecoder().decode(SpaceColor.self, from: data) else { return nil }
        return color.normalized
    }

    // MARK: Resolving

    /// Whether the chrome is dark, given the system appearance.
    func isDark(systemDark: Bool) -> Bool {
        switch mode {
        case .light: false
        case .dark: true
        case .auto: systemDark
        }
    }

    /// The appearance the sidebar, header and bezel take in this Space (nil = follow the window).
    var appearanceName: NSAppearance.Name? {
        switch mode {
        case .light: .aqua
        case .dark: .darkAqua
        case .auto: nil
        }
    }

    static let lightPaper = SpaceRGB(hex: AereTheme.Swatch.paper.light)
    static let darkPaper = SpaceRGB(hex: AereTheme.Swatch.paper.dark)
    static let lightInk = SpaceRGB(hex: AereTheme.Swatch.ink.light)
    static let darkInk = SpaceRGB(hex: AereTheme.Swatch.ink.dark)
    /// Sidebar text must keep at least this contrast against every tint.
    static let minimumContrast = 7.0

    /// The vivid colour a pad dot shows for a stop.
    static func dotColor(_ stop: Stop, dark: Bool) -> SpaceRGB {
        .hsb(stop.hue, stop.saturation, dark ? 0.88 : 1)
    }

    /// The colour a stop paints the chrome with: the dot colour laid over paper by `intensity`, then pulled
    /// back towards paper until ink (light) or chalk (dark) text on it keeps `minimumContrast`.
    func tint(_ stop: Stop, dark: Bool) -> SpaceRGB {
        let i = intensity
        let paper = dark ? Self.darkPaper : Self.lightPaper
        let text = dark ? Self.darkInk : Self.lightInk
        let base: SpaceRGB = dark ? .hsb(stop.hue, stop.saturation * (0.55 + 0.35 * i), 0.30 + 0.38 * i)
                                  : .hsb(stop.hue, stop.saturation * (0.30 + 0.70 * i), 1.0 - 0.12 * i)
        var amount = dark ? 0.35 + 0.65 * i : 0.25 + 0.75 * i
        var color = paper.mixed(with: base, amount)
        // Binary search for the most colour that stays legible.
        if color.contrast(with: text) < Self.minimumContrast {
            var low = 0.0, high = amount
            for _ in 0..<14 {
                amount = (low + high) / 2
                if paper.mixed(with: base, amount).contrast(with: text) >= Self.minimumContrast { low = amount } else { high = amount }
            }
            color = paper.mixed(with: base, low)
        }
        return color
    }

    func tints(dark: Bool) -> [SpaceRGB] { stops.map { tint($0, dark: dark) } }

    /// "2 colours, auto, #AABBCC #DDEEFF" (light tints) — the pad's and bezel's accessibility value.
    var summary: String {
        let count = stops.count == 1 ? "1 colour" : "\(stops.count) colours"
        return "\(count), \(mode.rawValue), " + tints(dark: false).map(\.hexString).joined(separator: " ")
    }

    // MARK: Presets

    struct Preset: Sendable {
        let key: String
        let name: String
        let color: SpaceColor
    }

    /// The colour a sRGB value sits at on the pad.
    static func stop(rgb: UInt32) -> Stop {
        let hsb = SpaceRGB(hex: rgb).hsb
        return Stop(hue: hsb.h, saturation: hsb.s)
    }

    /// Preset pages, nine swatches each (the palette Zen ships, mapped onto Aere's tints): soft, soft blends,
    /// pale, pale blends, deep (dark sidebar), deep blends, and greys.
    static let presetPages: [[Preset]] = {
        let soft: [UInt32] = [0xF2EAE4, 0xF29BBB, 0xA6729D, 0xF25E6B, 0xFF8558, 0xF8D558, 0x34E895, 0x6CBAD9, 0x666789]
        let pale: [UInt32] = [0xFEFBFA, 0xFFE9F3, 0xF1D1EC, 0xFFCBD1, 0xFFE0D3, 0xFFF9E5, 0xDEFDEB, 0xDCF3FC, 0xC5C6E5]
        let deep: [UInt32] = [0x4E3A5A, 0x693558, 0x8F4042, 0xB16D40, 0xD7B35D, 0xCDCCA4, 0x7AA982, 0x226149, 0x26456B]
        func page(_ name: String, _ colors: [UInt32], blend: Bool, intensity: Double, mode: Mode) -> [Preset] {
            colors.enumerated().map { index, rgb in
                let stop = SpaceColor.stop(rgb: rgb)
                let color = SpaceColor(stops: blend ? [stop, stop, stop] : [stop], harmony: blend ? .analogous : nil,
                                       intensity: intensity, grain: 0.25, mode: mode)
                return Preset(key: "\(name)-\(index)", name: "\(name.capitalized) \(index + 1)", color: color)
            }
        }
        let greys: [Preset] = (0..<9).map { index in
            // White to black, like Zen's last page: light sidebar for the pale ones, dark for the rest.
            let dark = index >= 4
            let color = SpaceColor(stops: [Stop(hue: 0, saturation: 0)], intensity: dark ? Double(index - 4) / 4 : 1 - Double(index) / 4,
                                   grain: 0.25, mode: dark ? .dark : .light)
            return Preset(key: "grey-\(index)", name: "Grey \(index + 1)", color: color)
        }
        return [page("soft", soft, blend: false, intensity: 0.6, mode: .auto),
                page("softBlend", soft, blend: true, intensity: 0.6, mode: .auto),
                page("pale", pale, blend: false, intensity: 0.3, mode: .light),
                page("paleBlend", pale, blend: true, intensity: 0.3, mode: .light),
                page("deep", deep, blend: false, intensity: 0.75, mode: .dark),
                page("deepBlend", deep, blend: true, intensity: 0.75, mode: .dark),
                greys]
    }()

    static var presets: [Preset] { presetPages.flatMap { $0 } }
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

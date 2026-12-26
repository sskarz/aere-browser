// Aere Browser logo ("Window"): the Mac's and the iPhone's app icons and the brand SVGs, drawn from one set of shapes.
//
//   tools/make-aere-browser-icon.sh        (run from the repo root)
//
// The geometry lives in "Aere Browser/Design/AereBrowserMarkGeometry.swift", which is compiled into both this
// generator and the app, so the PNGs, SVGs and the live in-app mark (AereBrowserMark) always match.
// Rendering follows Aere's tools/make-icon.swift: ink on warm paper with a faint dot grid, round-capped heavy
// strokes, and a hard offset shadow filled with a 50% checkerboard. No gradients, no soft shadows, one red.
//
// Outputs (overwritten on every run):
//   Aere Browser/AppIcon.icon      the Mac's icon: light, dark and tinted (Icon Composer's format, Release build)
//   Aere Browser/AppIconDev.icon   the same + a "DEV" sash (Dev build)
//   phone/Aere Browser/Assets.xcassets/AppIcon.appiconset/   the iPhone's icon: light, dark and tinted
//   brand/logo.svg, brand/logo-1024.png          full icon artwork (squircle paper tile, transparent corners)
//   brand/logo-mark.svg/.png, logo-mark-dark.png  the mark alone with its checker shadow
//   brand/logo-mark-small.svg                     small cut, follows prefers-color-scheme
//   brand/logo-dev-1024.png                       the Dev build's icon (reference only)

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

typealias Geo = AereBrowserMarkGeometry

// MARK: - Colors

struct RGBA {
    var r, g, b, a: Double
    init(_ hex: UInt32, _ a: Double = 1) {
        r = Double((hex >> 16) & 0xFF) / 255
        g = Double((hex >> 8) & 0xFF) / 255
        b = Double(hex & 0xFF) / 255
        self.a = a
    }
    var cg: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
    var hex: String { String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded())) }
}

enum Role: String { case bg, ink, accent, dot, rim }

struct Palette {
    var background: RGBA?
    var ink: RGBA
    var accent: RGBA
    var dots: Bool

    func color(_ role: Role) -> RGBA? {
        switch role {
        case .bg: return background
        case .ink, .rim: return ink
        case .accent: return accent
        case .dot: var c = ink; c.a = 0.12; return c
        }
    }

    static let light = Palette(background: RGBA(0xFBFBF9), ink: RGBA(0x111111), accent: RGBA(0xC92A2A), dots: true)
    static let markColor = Palette(background: nil, ink: RGBA(0x111111), accent: RGBA(0xC92A2A), dots: false)
    static let markDark = Palette(background: nil, ink: RGBA(0xF2F2EE), accent: RGBA(0xFF6B6B), dots: false)
    // The app icons' dark and tinted looks. `background` only draws the Dev sash's letters: the paper behind the
    // mark stays clear, because the system (iPhone) or icon.json (Mac) paints it.
    static let iconDark = Palette(background: RGBA(0x1C1C1B), ink: RGBA(0xF2F2EE), accent: RGBA(0xFF6B6B), dots: false)
    static let iconTinted = Palette(background: RGBA(0x1C1C1B), ink: RGBA(0xC4C4C4), accent: RGBA(0xFFFFFF), dots: false)
}

// MARK: - Scene

struct Pattern: Hashable {
    var name: String
    var cell: CGFloat
    static func checker(_ cell: CGFloat) -> Pattern { Pattern(name: "checker\(Int(cell))", cell: cell) }
}

struct Paint {
    var role: Role
    var pattern: Pattern? = nil
}

struct Shape {
    var path: CGPath
    var fill: Paint?
    var stroke: Paint? = nil
    var strokeWidth: CGFloat = 0
    var round = false
    var clip: CGPath? = nil

    var outline: CGPath {
        guard stroke != nil else { return path }
        return path.copy(strokingWithWidth: strokeWidth, lineCap: round ? .round : .butt,
                         lineJoin: round ? .round : .miter, miterLimit: 2)
    }
}

func translated(_ path: CGPath, _ dx: CGFloat, _ dy: CGFloat) -> CGPath {
    var t = CGAffineTransform(translationX: dx, y: dy)
    return path.copy(using: &t)!
}

func transformed(_ path: CGPath, _ t: CGAffineTransform) -> CGPath {
    var t = t
    return path.copy(using: &t)!
}

/// The mark's shapes on the 1024 canvas, then mapped by `t` (scale + translate). Stroke widths scale too.
func markShapes(small: Bool, transform t: CGAffineTransform = .identity) -> [Shape] {
    let s = t.a
    let width = (small ? Geo.smallStroke : Geo.stroke) * s
    let line = transformed(Geo.linePath(tolerance: 0.35), t)
    let cursor = CGPath(rect: Geo.cursorRect(small: small).applying(t), transform: nil)
    let ink = Shape(path: line, fill: nil, stroke: Paint(role: .ink), strokeWidth: width, round: true)
    let bar = Shape(path: cursor, fill: Paint(role: .accent))
    if small { return [ink, bar] }
    let off = Geo.shadowOffset * s
    let checker = Paint(role: .ink, pattern: .checker(Geo.ditherCell * s))
    return [
        Shape(path: translated(line, off, off), fill: nil, stroke: checker, strokeWidth: width, round: true),
        Shape(path: translated(cursor, off, off), fill: checker),
        ink,
        bar,
    ]
}

struct Artwork {
    var shapes: [Shape]
    var viewBox: CGRect
}

// macOS icon grid (1024 canvas): the tile is an 824×824 rounded rect inset 100, corner radius ≈ 185.
let tileRect = CGRect(x: 100, y: 100, width: 824, height: 824)
let tileRadius: CGFloat = 185.4

/// The Dev build's marker: an ink sash across the tile's bottom-right corner with "DEV" pen-written on it in
/// paper, followed by a small red text cursor (the mark's one red, "a place to start"), over a hard checker
/// shadow. Clipped to the tile, if there is one.
func devSash(tile: CGPath?) -> [Shape] {
    // The sash runs up-right at 45° through a point on the corner's diagonal (y-down canvas).
    let inset: CGFloat = 205
    let centre = CGPoint(x: tileRect.maxX - inset, y: tileRect.maxY - inset)
    let height: CGFloat = 132
    let toCanvas = CGAffineTransform(translationX: centre.x, y: centre.y).rotated(by: -.pi / 4)
    let band = transformed(CGPath(rect: CGRect(x: -700, y: -height / 2, width: 1400, height: height), transform: nil), toCanvas)
    var shapes = [
        Shape(path: translated(band, 18, 18), fill: Paint(role: .ink, pattern: .checker(Geo.ditherCell)), clip: tile),
        Shape(path: band, fill: Paint(role: .ink), clip: tile),
    ]

    // Letters on a local y-down grid, centred on the sash: D, E, V, then the cursor.
    let h: CGFloat = 66, w: CGFloat = 46, gap: CGFloat = 22, pen: CGFloat = 18
    let cursorGap: CGFloat = 20, cursorWidth: CGFloat = 15, cursorHeight: CGFloat = h + 14
    let total = 3 * w + 2 * gap + cursorGap + cursorWidth
    var x = -total / 2
    let top = -h / 2
    let letters = CGMutablePath()
    // D: a stem and a bowl.
    letters.move(to: CGPoint(x: x, y: top))
    letters.addLine(to: CGPoint(x: x + 0.38 * w, y: top))
    letters.addCurve(to: CGPoint(x: x + w, y: top + h / 2), control1: CGPoint(x: x + 0.84 * w, y: top),
                     control2: CGPoint(x: x + w, y: top + 0.2 * h))
    letters.addCurve(to: CGPoint(x: x + 0.38 * w, y: top + h), control1: CGPoint(x: x + w, y: top + 0.8 * h),
                     control2: CGPoint(x: x + 0.84 * w, y: top + h))
    letters.addLine(to: CGPoint(x: x, y: top + h))
    letters.closeSubpath()
    x += w + gap
    // E
    letters.move(to: CGPoint(x: x + w, y: top))
    letters.addLine(to: CGPoint(x: x, y: top))
    letters.addLine(to: CGPoint(x: x, y: top + h))
    letters.addLine(to: CGPoint(x: x + w, y: top + h))
    letters.move(to: CGPoint(x: x, y: top + h / 2))
    letters.addLine(to: CGPoint(x: x + 0.8 * w, y: top + h / 2))
    x += w + gap
    // V
    letters.move(to: CGPoint(x: x, y: top))
    letters.addLine(to: CGPoint(x: x + w / 2, y: top + h))
    letters.addLine(to: CGPoint(x: x + w, y: top))
    x += w + cursorGap
    let cursor = CGPath(rect: CGRect(x: x, y: -cursorHeight / 2, width: cursorWidth, height: cursorHeight), transform: nil)

    shapes.append(Shape(path: transformed(letters, toCanvas), fill: nil, stroke: Paint(role: .bg), strokeWidth: pen,
                        round: true, clip: tile))
    shapes.append(Shape(path: transformed(cursor, toCanvas), fill: Paint(role: .accent), clip: tile))
    return shapes
}

/// Faint dot-grid paper over the whole canvas.
func dotGrid() -> CGPath {
    let dots = CGMutablePath()
    for y in stride(from: CGFloat(13), to: 1024, by: 32) {
        for x in stride(from: CGFloat(13), to: 1024, by: 32) { dots.addRect(CGRect(x: x, y: y, width: 6, height: 6)) }
    }
    return dots
}

/// The mark, fitted into the tile with air around it.
func markInTile() -> [Shape] {
    let inner = tileRect.insetBy(dx: 92, dy: 92)
    let bounds = Geo.drawingBounds(small: false)
    let scale = min(inner.width / bounds.width, inner.height / bounds.height)
    return markShapes(small: false, transform: CGAffineTransform(
        a: scale, b: 0, c: 0, d: scale, tx: inner.midX - bounds.midX * scale, ty: inner.midY - bounds.midY * scale))
}

/// The logo as a picture of its own: paper squircle with dot grid + ink rim + hard checker shadow, the mark inside.
/// `dev`: the Dev build's (`devSash` over the corner).
func logoArtwork(dev: Bool = false) -> Artwork {
    let tile = CGPath(roundedRect: tileRect, cornerWidth: tileRadius, cornerHeight: tileRadius, transform: nil)
    var shapes = [
        // Tile's own hard checker shadow, down-right, inside the icon grid margin.
        Shape(path: translated(tile, 18, 18), fill: Paint(role: .ink, pattern: .checker(Geo.ditherCell))),
        Shape(path: tile, fill: Paint(role: .bg)),
        Shape(path: dotGrid(), fill: Paint(role: .dot), clip: tile),
    ]
    shapes += markInTile()
    if dev { shapes += devSash(tile: tile) }
    // A crisp ink rim so the paper tile doesn't vanish on light wallpapers.
    shapes.append(Shape(path: tile, fill: nil, stroke: Paint(role: .rim), strokeWidth: 14, round: true))
    return Artwork(shapes: shapes, viewBox: CGRect(x: 0, y: 0, width: 1024, height: 1024))
}

// The systems cut the tile's shape out themselves, so the app icons are square pictures of what lies inside it: the
// Mac's shows the whole tile, the iPhone's comes a little closer.
let macIconBox = tileRect
let phoneIconBox = CGRect(x: 132, y: 132, width: 760, height: 760)

func markArtwork(small: Bool) -> Artwork {
    Artwork(shapes: markShapes(small: small), viewBox: Geo.squareBox(small: small, pad: small ? 8 : 24))
}

// MARK: - PNG rendering

func fillPattern(_ ctx: CGContext, _ area: CGPath, _ pattern: Pattern, _ color: RGBA, scale: CGFloat) {
    ctx.saveGState()
    ctx.addPath(area); ctx.clip()
    if pattern.cell * scale < 2.5 {
        // Too small to resolve: paint the pattern's average (50%) instead of a moiré.
        var c = color; c.a *= 0.5
        ctx.setFillColor(c.cg)
        ctx.fill(area.boundingBox)
    } else {
        ctx.setFillColor(color.cg)
        let b = area.boundingBox
        let t = 2 * pattern.cell
        var ty = (b.minY / t).rounded(.down) * t
        while ty < b.maxY {
            var tx = (b.minX / t).rounded(.down) * t
            while tx < b.maxX {
                ctx.addRect(CGRect(x: tx, y: ty, width: pattern.cell, height: pattern.cell))
                ctx.addRect(CGRect(x: tx + pattern.cell, y: ty + pattern.cell, width: pattern.cell, height: pattern.cell))
                tx += t
            }
            ty += t
        }
        ctx.fillPath()
    }
    ctx.restoreGState()
}

/// `opaque`: a PNG without an alpha channel, which the App Store wants of the iPhone's light icon.
func render(_ art: Artwork, palette: Palette, pixelWidth: Int, opaque: Bool = false, to url: URL) {
    let scale = CGFloat(pixelWidth) / art.viewBox.width
    let pixelHeight = Int((art.viewBox.height * scale).rounded())
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: pixelWidth, height: pixelHeight, bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: (opaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue)!
    ctx.setShouldAntialias(true)
    ctx.translateBy(x: 0, y: CGFloat(pixelHeight))
    ctx.scaleBy(x: scale, y: -scale)
    ctx.translateBy(x: -art.viewBox.minX, y: -art.viewBox.minY)

    for shape in art.shapes {
        ctx.saveGState()
        if let clip = shape.clip { ctx.addPath(clip); ctx.clip() }
        if let fill = shape.fill, let resolved = palette.color(fill.role) {
            if let pattern = fill.pattern {
                fillPattern(ctx, shape.path, pattern, resolved, scale: scale)
            } else {
                ctx.setFillColor(resolved.cg)
                ctx.addPath(shape.path)
                ctx.fillPath()
            }
        }
        if let stroke = shape.stroke, let color = palette.color(stroke.role) {
            if let pattern = stroke.pattern {
                fillPattern(ctx, shape.outline, pattern, color, scale: scale)
            } else {
                ctx.setStrokeColor(color.cg)
                ctx.setLineWidth(shape.strokeWidth)
                ctx.setLineCap(shape.round ? .round : .butt)
                ctx.setLineJoin(shape.round ? .round : .miter)
                ctx.addPath(shape.path)
                ctx.strokePath()
            }
        }
        ctx.restoreGState()
    }

    let image = ctx.makeImage()!
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { fatalError("could not write \(url.path)") }
    print("wrote \(url.lastPathComponent) (\(pixelWidth)×\(pixelHeight))")
}

// MARK: - SVG

func svgNumber(_ v: CGFloat) -> String {
    let r = (v * 10).rounded() / 10
    return r == r.rounded() ? String(Int(r)) : String(format: "%.1f", r)
}

func svgPathData(_ path: CGPath) -> String {
    var d = ""
    var previous: Character = " "
    path.applyWithBlock { el in
        let p = el.pointee.points
        func cmd(_ c: Character) -> String {
            defer { previous = c }
            return c == previous && c == "L" ? " " : String(c)
        }
        switch el.pointee.type {
        case .moveToPoint: d += cmd("M") + "\(svgNumber(p[0].x)) \(svgNumber(p[0].y))"
        case .addLineToPoint: d += cmd("L") + "\(svgNumber(p[0].x)) \(svgNumber(p[0].y))"
        case .addQuadCurveToPoint: d += cmd("Q") + "\(svgNumber(p[0].x)) \(svgNumber(p[0].y)) \(svgNumber(p[1].x)) \(svgNumber(p[1].y))"
        case .addCurveToPoint: d += cmd("C") + "\(svgNumber(p[0].x)) \(svgNumber(p[0].y)) \(svgNumber(p[1].x)) \(svgNumber(p[1].y)) \(svgNumber(p[2].x)) \(svgNumber(p[2].y))"
        case .closeSubpath: d += cmd("Z")
        @unknown default: break
        }
    }
    return d
}

func svg(_ art: Artwork, palette: Palette, adaptiveDark: Palette?, title: String) -> String {
    func css(_ p: Palette) -> String {
        var rules: [String] = []
        for role in [Role.bg, .ink, .accent, .dot, .rim] {
            if let c = p.color(role) {
                let alpha = c.a < 1 ? ";fill-opacity:\(c.a)" : ""
                rules.append(".f-\(role.rawValue){fill:\(c.hex)\(alpha)}")
                rules.append(".s-\(role.rawValue){stroke:\(c.hex)}")
            } else {
                rules.append(".f-\(role.rawValue){fill:none}")
            }
        }
        return rules.joined()
    }
    var patterns: [Pattern] = []
    var clips: [String: String] = [:]
    var body = ""
    for shape in art.shapes {
        let d = svgPathData(shape.path)
        var clipAttr = ""
        if let clip = shape.clip {
            let cd = svgPathData(clip)
            let id = clips[cd] ?? "clip\(clips.count)"
            clips[cd] = id
            clipAttr = " clip-path=\"url(#\(id))\""
        }
        if let fill = shape.fill {
            if let pattern = fill.pattern {
                if !patterns.contains(pattern) { patterns.append(pattern) }
                body += "<path d=\"\(d)\" fill=\"url(#\(pattern.name))\"\(clipAttr)/>\n"
            } else {
                body += "<path class=\"f-\(fill.role.rawValue)\" d=\"\(d)\"\(clipAttr)/>\n"
            }
        }
        if let stroke = shape.stroke {
            let joins = shape.round ? "stroke-linecap=\"round\" stroke-linejoin=\"round\"" : "stroke-linejoin=\"miter\""
            var paint = "class=\"s-\(stroke.role.rawValue)\""
            if let pattern = stroke.pattern {
                if !patterns.contains(pattern) { patterns.append(pattern) }
                paint = "stroke=\"url(#\(pattern.name))\""
            }
            body += "<path \(paint) d=\"\(d)\" fill=\"none\" stroke-width=\"\(svgNumber(shape.strokeWidth))\" \(joins)\(clipAttr)/>\n"
        }
    }
    var defs = ""
    for p in patterns {
        let t = svgNumber(2 * p.cell)
        defs += "<pattern id=\"\(p.name)\" width=\"\(t)\" height=\"\(t)\" patternUnits=\"userSpaceOnUse\">"
        defs += "<rect class=\"f-ink\" x=\"0\" y=\"0\" width=\"\(svgNumber(p.cell))\" height=\"\(svgNumber(p.cell))\"/>"
        defs += "<rect class=\"f-ink\" x=\"\(svgNumber(p.cell))\" y=\"\(svgNumber(p.cell))\" width=\"\(svgNumber(p.cell))\" height=\"\(svgNumber(p.cell))\"/>"
        defs += "</pattern>\n"
    }
    for (d, id) in clips.sorted(by: { $0.value < $1.value }) { defs += "<clipPath id=\"\(id)\"><path d=\"\(d)\"/></clipPath>\n" }
    var style = css(palette)
    if let dark = adaptiveDark { style += "@media (prefers-color-scheme: dark){\(css(dark))}" }
    let vb = art.viewBox
    return """
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="\(svgNumber(vb.minX)) \(svgNumber(vb.minY)) \(svgNumber(vb.width)) \(svgNumber(vb.height))" role="img" aria-label="\(title)">
    <title>\(title)</title>
    <!-- Generated by tools/make-aere-browser-icon.sh. Do not edit by hand. -->
    <style>\(style)</style>
    <defs>
    \(defs)</defs>
    \(body)</svg>

    """
}

func write(_ text: String, to url: URL) {
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! text.write(to: url, atomically: true, encoding: .utf8)
    print("wrote \(url.lastPathComponent)")
}

// MARK: - App icons

/// The Mac's icon, in Icon Composer's format: a Mac app can only have a dark icon this way, an asset catalog's icon
/// set is always light there. macOS cuts out the shape; glass, shine and blur are off, so the ink stays flat.
/// The layers are PNGs because Icon Composer's SVGs know no patterns, and the checker shadow is one.
func writeMacIcon(to url: URL, dev: Bool) {
    let mark = Artwork(shapes: markInTile() + (dev ? devSash(tile: nil) : []), viewBox: macIconBox)
    let dots = Artwork(shapes: [Shape(path: dotGrid(), fill: Paint(role: .dot))], viewBox: macIconBox)
    let assets = url.appendingPathComponent("Assets")
    render(mark, palette: .light, pixelWidth: 1024, to: assets.appendingPathComponent("mark.png"))
    render(mark, palette: .iconDark, pixelWidth: 1024, to: assets.appendingPathComponent("mark-dark.png"))
    render(mark, palette: .iconTinted, pixelWidth: 1024, to: assets.appendingPathComponent("mark-tinted.png"))
    render(dots, palette: .light, pixelWidth: 1024, to: assets.appendingPathComponent("dots.png"))
    // The dark paper is the one iOS puts behind a dark icon, so the Mac's and the iPhone's look the same.
    write("""
    {
      "fill-specializations" : [
        { "value" : { "solid" : "srgb:0.98431,0.98431,0.97647,1.00000" } },
        {
          "appearance" : "dark",
          "value" : { "linear-gradient" : [ "srgb:0.19216,0.19216,0.19216,1.00000", "srgb:0.07843,0.07843,0.07843,1.00000" ] }
        }
      ],
      "groups" : [
        {
          "layers" : [
            {
              "glass" : false,
              "image-name-specializations" : [
                { "value" : "mark.png" },
                { "appearance" : "dark", "value" : "mark-dark.png" },
                { "appearance" : "tinted", "value" : "mark-tinted.png" }
              ],
              "name" : "mark"
            },
            {
              "glass" : false,
              "image-name" : "dots.png",
              "name" : "dots",
              "opacity-specializations" : [
                { "value" : 1 },
                { "appearance" : "dark", "value" : 0 },
                { "appearance" : "tinted", "value" : 0 }
              ]
            }
          ],
          "shadow" : { "kind" : "none", "opacity" : 0 },
          "specular" : false,
          "translucency" : { "enabled" : false, "value" : 0 }
        }
      ],
      "supported-platforms" : { "squares" : [ "macOS" ] }
    }

    """, to: url.appendingPathComponent("icon.json"))
}

/// The iPhone's icon. Dark and tinted have clear paper: iOS puts its own dark behind them. Tinted is grey, and iOS
/// colours it. (The set's Contents.json is written by hand and names these three files.)
func writePhoneIcon(to url: URL) {
    let paper = [Shape(path: CGPath(rect: CGRect(x: 0, y: 0, width: 1024, height: 1024), transform: nil), fill: Paint(role: .bg)),
                 Shape(path: dotGrid(), fill: Paint(role: .dot))]
    let mark = Artwork(shapes: markInTile(), viewBox: phoneIconBox)
    render(Artwork(shapes: paper + mark.shapes, viewBox: phoneIconBox), palette: .light, pixelWidth: 1024, opaque: true,
           to: url.appendingPathComponent("AppIcon.png"))
    render(mark, palette: .iconDark, pixelWidth: 1024, to: url.appendingPathComponent("AppIcon-Dark.png"))
    render(mark, palette: .iconTinted, pixelWidth: 1024, to: url.appendingPathComponent("AppIcon-Tinted.png"))
}

// MARK: - Main

@main
struct MakeAereBrowserIcon {
    static func main() {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("Aere Browser.xcodeproj").path) else {
            fatalError("Run from the repo root: tools/make-aere-browser-icon.sh")
        }
        let brand = root.appendingPathComponent("brand")

        // AppIcon = the Release build ("Aere Browser"), AppIconDev = the Dev build ("Aere Browser Dev"); the target
        // picks one per configuration through ASSETCATALOG_COMPILER_APPICON_NAME = $(AERE_APP_ICON_$(AERE_FLAVOR)).
        for (name, dev) in [("AppIcon", false), ("AppIconDev", true)] {
            writeMacIcon(to: root.appendingPathComponent("Aere Browser/\(name).icon"), dev: dev)
        }
        writePhoneIcon(to: root.appendingPathComponent("phone/Aere Browser/Assets.xcassets/AppIcon.appiconset"))

        // Brand masters.
        render(logoArtwork(), palette: .light, pixelWidth: 1024, to: brand.appendingPathComponent("logo-1024.png"))
        render(logoArtwork(dev: true), palette: .light, pixelWidth: 1024,
               to: brand.appendingPathComponent("logo-dev-1024.png"))
        write(svg(logoArtwork(), palette: .light, adaptiveDark: nil, title: "Aere Browser"),
              to: brand.appendingPathComponent("logo.svg"))
        render(markArtwork(small: false), palette: .markColor, pixelWidth: 1024, to: brand.appendingPathComponent("logo-mark.png"))
        render(markArtwork(small: false), palette: .markDark, pixelWidth: 1024, to: brand.appendingPathComponent("logo-mark-dark.png"))
        write(svg(markArtwork(small: false), palette: .markColor, adaptiveDark: nil, title: "Aere Browser"),
              to: brand.appendingPathComponent("logo-mark.svg"))
        write(svg(markArtwork(small: true), palette: .markColor, adaptiveDark: .markDark, title: "Aere Browser"),
              to: brand.appendingPathComponent("logo-mark-small.svg"))
    }
}

// Aere Browser logo concepts: five browser-specific takes on the Untangle mark.
//
//   xcrun swiftc -parse-as-library -O tools/logo-concepts/make-logo-concepts.swift -o /tmp/aere-logo-concepts
//   /tmp/aere-logo-concepts            (run from the repo root)
//
// Same house rules as tools/make-aere-browser-icon.swift: one continuous ink line that starts tangled and
// comes out tidy, only the text cursor is red, hard down-right checkerboard shadows, warm dot-grid paper,
// no gradients or soft shadows. Writes brand/concepts/<n>-<slug>.png (1024 px icon) and
// brand/concepts/contact-sheet.png (all five at icon, Dock and menu sizes, plus dark mode).

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Pen: builds one continuous polyline (y-down, 1024 canvas)

struct Pen {
    private(set) var points: [CGPoint]
    init(_ start: CGPoint) { points = [start] }
    var last: CGPoint { points[points.count - 1] }

    mutating func line(to p: CGPoint) {
        let a = last
        let n = max(1, Int(hypot(p.x - a.x, p.y - a.y) / 4))
        for i in 1...n {
            let f = CGFloat(i) / CGFloat(n)
            points.append(CGPoint(x: a.x + (p.x - a.x) * f, y: a.y + (p.y - a.y) * f))
        }
    }

    /// Arc around `c`; angles in radians, y-down (0 = right, π/2 = down). Starts at the pen's position.
    mutating func arc(center c: CGPoint, radius r: CGFloat, from a0: CGFloat, to a1: CGFloat) {
        let n = max(12, Int(abs(a1 - a0) * r / 3))
        for i in 1...n {
            let t = a0 + (a1 - a0) * CGFloat(i) / CGFloat(n)
            points.append(CGPoint(x: c.x + r * cos(t), y: c.y + r * sin(t)))
        }
    }

    /// The Aere tangle: `loops` cursive loops rising from the current baseline, each smaller than the last,
    /// then landing flat on the baseline heading right. Loops lean forward (`slant`) like handwriting.
    /// `width` is the loop's half-width as a fraction of its half-height (Aere's loops: 0.42, tall and open).
    mutating func curls(loops: Int, height h: CGFloat, advance a: CGFloat, width k: CGFloat = 0.42,
                        slant: CGFloat = 0.18, shrink: CGFloat = 0.55) {
        let o = last
        let total = 2 * CGFloat.pi * CGFloat(loops)
        let steps = Int(total * 60)
        for i in 1...steps {
            let t = total * CGFloat(i) / CGFloat(steps)
            let b = h / 2 * pow(1 - t / total, shrink)
            let rise = b * (1 - cos(t))
            points.append(CGPoint(x: o.x + a * t + k * b * sin(t) + slant * rise, y: o.y - rise))
        }
    }

    /// Aere's own tangle (the trochoid from AereBrowserMarkGeometry): three loops that cross the baseline,
    /// shrinking to nothing, landing on `base` heading right. The pen starts at the top of the first loop.
    static func aereTangle(x0: CGFloat, base: CGFloat, scale s: CGFloat = 1) -> Pen {
        let total = 5 * CGFloat.pi
        func point(_ t: CGFloat) -> CGPoint {
            let d = 178 * pow(1 - t / total, 0.55)
            return CGPoint(x: x0 + s * (17 * t - 0.42 * d * sin(t)), y: base - s * d * cos(t))
        }
        var pen = Pen(point(0))
        let steps = 600
        for i in 1...steps { pen.points.append(point(total * CGFloat(i) / CGFloat(steps))) }
        return pen
    }

    var path: CGPath {
        let p = CGMutablePath()
        p.addLines(between: points)
        return p
    }
}

// MARK: - The five concepts

/// One part of a mark. Parts are drawn in order; a part with `shadow` first drops its own hard checker
/// shadow (+28, +28), so stacked parts shadow the ones behind them like Scribble cards.
struct Element {
    enum Kind {
        case stroke(CGFloat)          // ink line of this width, round caps
        case ink                      // solid ink fill
        case accent                   // the one red: the cursor
        case card(CGFloat)            // paper fill + ink outline of this width
        case checker                  // 50% checkerboard fill (used as a material, not just a shadow)
        case dots(CGFloat, CGFloat)   // enlarged dot grid (spacing, dot size) clipped to the path
    }
    var path: CGPath
    var kind: Kind
    var shadow = false
}

struct Concept {
    var slug: String
    var name: String
    var idea: String
    var elements: [Element]

    init(slug: String, name: String, idea: String, elements: [Element]) {
        self.slug = slug; self.name = name; self.idea = idea; self.elements = elements
    }

    /// Set A: one ink line + the cursor.
    init(slug: String, name: String, idea: String, line: CGPath, cursor: CGRect) {
        self.init(slug: slug, name: name, idea: idea, elements: [
            Element(path: line, kind: .stroke(50), shadow: true),
            Element(path: CGPath(rect: cursor, transform: nil), kind: .accent, shadow: true),
        ])
    }
}

let halfPi = CGFloat.pi / 2

/// 1. Tab — the tangle unwinds along the tab strip and rises into one clean browser tab with the cursor in it.
func tabConcept() -> Concept {
    let base: CGFloat = 700
    var pen = Pen.aereTangle(x0: 150, base: base, scale: 0.95)
    pen.line(to: CGPoint(x: 512, y: base))
    pen.arc(center: CGPoint(x: 512, y: base - 40), radius: 40, from: halfPi, to: 0)          // flared foot
    pen.line(to: CGPoint(x: 552, y: 400))
    pen.arc(center: CGPoint(x: 622, y: 400), radius: 70, from: .pi, to: 1.5 * .pi)          // top-left corner
    pen.line(to: CGPoint(x: 798, y: 330))
    pen.arc(center: CGPoint(x: 798, y: 400), radius: 70, from: -halfPi, to: 0)              // top-right corner
    pen.line(to: CGPoint(x: 868, y: base - 40))
    pen.arc(center: CGPoint(x: 908, y: base - 40), radius: 40, from: .pi, to: halfPi)       // flared foot
    pen.line(to: CGPoint(x: 950, y: base))
    return Concept(slug: "tab", name: "Tab",
                   idea: "Tangled tabs along the strip straighten into one clean tab, with the cursor waiting inside.",
                   line: pen.path, cursor: CGRect(x: 684, y: 420, width: 52, height: 200))
}

/// 2. Address — the tangle unwinds into the address bar itself; the cursor sits where you start typing.
func addressConcept() -> Concept {
    let base: CGFloat = 640, r: CGFloat = 125
    let left = CGPoint(x: 600, y: base - r), right = CGPoint(x: 820, y: base - r)
    var pen = Pen.aereTangle(x0: 150, base: base, scale: 0.85)
    pen.line(to: CGPoint(x: right.x, y: base))
    pen.arc(center: right, radius: r, from: halfPi, to: -halfPi)                             // right cap
    pen.line(to: CGPoint(x: left.x, y: base - 2 * r))
    pen.arc(center: left, radius: r, from: -halfPi, to: -1.5 * .pi)                          // left cap
    pen.line(to: CGPoint(x: left.x + 70, y: base))                                           // pen overshoot
    return Concept(slug: "address", name: "Address",
                   idea: "The line untangles into the address bar. The red cursor is where every visit begins.",
                   line: pen.path, cursor: CGRect(x: 610, y: 450, width: 48, height: 140))
}

/// 3. Tidy Tabs — a knot at the top, then the same line folds into neat rows (a vertical tab list) and
/// ends at the cursor, exactly like Aere's mark.
func tidyTabsConcept() -> Concept {
    let rows: [CGFloat] = [400, 550, 700]
    let turn = (rows[1] - rows[0]) / 2
    var pen = Pen.aereTangle(x0: 150, base: rows[0], scale: 0.8)
    pen.line(to: CGPoint(x: 790, y: rows[0]))
    pen.arc(center: CGPoint(x: 790, y: rows[0] + turn), radius: turn, from: -halfPi, to: halfPi)
    pen.line(to: CGPoint(x: 450, y: rows[1]))
    pen.arc(center: CGPoint(x: 450, y: rows[1] + turn), radius: turn, from: -halfPi, to: -1.5 * .pi)
    pen.line(to: CGPoint(x: 760, y: rows[2]))
    return Concept(slug: "tidy-tabs", name: "Tidy Tabs",
                   idea: "A knot of tabs folds into a neat vertical tab list and lands on the cursor. Chaos in, order out.",
                   line: pen.path, cursor: CGRect(x: 812, y: 600, width: 52, height: 200))
}

/// 4. Window — Aere's three loops become the traffic lights, and the line goes on to draw the whole window.
func windowConcept() -> Concept {
    let l: CGFloat = 130, r: CGFloat = 894, t: CGFloat = 220, b: CGFloat = 800, k: CGFloat = 76, d: CGFloat = 372
    var pen = Pen(CGPoint(x: l, y: d))
    pen.curls(loops: 3, height: 96, advance: 21, width: 1, slant: 0, shrink: 0.3)                 // traffic lights
    pen.line(to: CGPoint(x: r - 44, y: d))                                                    // title bar edge
    pen.arc(center: CGPoint(x: r - 44, y: d + 44), radius: 44, from: -halfPi, to: 0)
    pen.line(to: CGPoint(x: r, y: b - k))
    pen.arc(center: CGPoint(x: r - k, y: b - k), radius: k, from: 0, to: halfPi)
    pen.line(to: CGPoint(x: l + k, y: b))
    pen.arc(center: CGPoint(x: l + k, y: b - k), radius: k, from: halfPi, to: .pi)
    pen.line(to: CGPoint(x: l, y: t + k))
    pen.arc(center: CGPoint(x: l + k, y: t + k), radius: k, from: .pi, to: 1.5 * .pi)
    pen.line(to: CGPoint(x: r - k, y: t))
    pen.arc(center: CGPoint(x: r - k, y: t + k), radius: k, from: -halfPi, to: 0)
    pen.line(to: CGPoint(x: r, y: d + 44))                                                    // closes the frame
    return Concept(slug: "window", name: "Window",
                   idea: "Aere's three loops become the window's traffic lights, and the same stroke draws the whole window. A blank page, ready to type.",
                   line: pen.path, cursor: CGRect(x: 300, y: 470, width: 52, height: 220))
}

/// 5. Bookmark — the tangle unwinds and folds up into a bookmark ribbon holding your place.
func bookmarkConcept() -> Concept {
    let base: CGFloat = 790, l: CGFloat = 540, r: CGFloat = 840, top: CGFloat = 230, k: CGFloat = 60
    let notch: CGFloat = 130
    var pen = Pen.aereTangle(x0: 150, base: base, scale: 0.95)
    pen.line(to: CGPoint(x: l, y: base))
    pen.line(to: CGPoint(x: l, y: top + k))
    pen.arc(center: CGPoint(x: l + k, y: top + k), radius: k, from: .pi, to: 1.5 * .pi)
    pen.line(to: CGPoint(x: r - k, y: top))
    pen.arc(center: CGPoint(x: r - k, y: top + k), radius: k, from: -halfPi, to: 0)
    pen.line(to: CGPoint(x: r, y: base))
    pen.line(to: CGPoint(x: (l + r) / 2, y: base - notch))                                     // the ribbon's notch
    pen.line(to: CGPoint(x: l + 6, y: base - 3))
    return Concept(slug: "bookmark", name: "Bookmark",
                   idea: "The scribble folds up into a bookmark ribbon: the web, kept where you left it.",
                   line: pen.path, cursor: CGRect(x: 664, y: 330, width: 52, height: 220))
}

let setA = [tabConcept(), addressConcept(), tidyTabsConcept(), windowConcept(), bookmarkConcept()]

// MARK: - Set B: experimental, no scribble

func rounded(_ r: CGRect, _ k: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: k, cornerHeight: k, transform: nil) }
func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: y, width: w, height: h) }
func polyline(_ pts: [CGPoint], closed: Bool = false) -> CGPath {
    let p = CGMutablePath(); p.addLines(between: pts); if closed { p.closeSubpath() }; return p
}
func caret(_ x: CGFloat, _ y: CGFloat, _ h: CGFloat, w: CGFloat = 56) -> Element {
    Element(path: CGPath(rect: rect(x, y, w, h), transform: nil), kind: .accent, shadow: true)
}

/// Spaces — three Scribble cards stacked, each casting its checker shadow on the one behind; the front card
/// holds the cursor. The app's own card language is the logo.
func spacesConcept() -> Concept {
    Concept(slug: "spaces", name: "Spaces", idea: "Three Scribble cards stacked like Spaces, each throwing its hard shadow on the one behind. The front card holds the cursor.",
            elements: [
                Element(path: rounded(rect(372, 196, 480, 380), 60), kind: .card(40), shadow: true),
                Element(path: rounded(rect(282, 300, 480, 380), 60), kind: .card(40), shadow: true),
                Element(path: rounded(rect(192, 404, 480, 380), 60), kind: .card(44), shadow: true),
                caret(300, 504, 190),
            ])
}

/// Sidebar — the browser reduced to its shape: a window whose left column is pure checkerboard (the vertical
/// tab sidebar) with one paper tab picked out, and a page waiting for the cursor.
func sidebarConcept() -> Concept {
    let frame = rect(150, 220, 724, 584)
    return Concept(slug: "sidebar", name: "Sidebar", idea: "The browser as a shape: a checkerboard sidebar with one tab picked out, and a blank page waiting for the cursor.",
                   elements: [
                       Element(path: rounded(frame, 84), kind: .card(48), shadow: true),
                       Element(path: rounded(rect(196, 266, 200, 492), 44), kind: .checker),
                       Element(path: polyline([CGPoint(x: 420, y: 250), CGPoint(x: 420, y: 790)]), kind: .stroke(40)),
                       Element(path: rounded(rect(176, 320, 220, 84), 42), kind: .card(32), shadow: true),
                       caret(560, 400, 230),
                   ])
}

/// Page — a sheet with a dog-eared corner; the fold shows the paper's back as checkerboard.
func pageConcept() -> Concept {
    let sheet = polyline([CGPoint(x: 250, y: 170), CGPoint(x: 600, y: 170), CGPoint(x: 780, y: 350),
                          CGPoint(x: 780, y: 860), CGPoint(x: 250, y: 860)], closed: true)
    let fold = polyline([CGPoint(x: 600, y: 170), CGPoint(x: 600, y: 350), CGPoint(x: 780, y: 350)], closed: true)
    return Concept(slug: "page", name: "Page", idea: "One web page with a dog-ear. The fold shows the back of the paper as checkerboard, so the texture becomes the material.",
                   elements: [
                       Element(path: sheet, kind: .card(44), shadow: true),
                       Element(path: fold, kind: .checker),
                       Element(path: fold, kind: .stroke(36)),
                       caret(350, 440, 250),
                   ])
}

/// Peek — a lens over the paper: inside it the dot grid swells, and the cursor sits under the glass.
func peekConcept() -> Concept {
    let c = CGPoint(x: 452, y: 452), r: CGFloat = 262
    let lens = CGPath(ellipseIn: rect(c.x - r, c.y - r, 2 * r, 2 * r), transform: nil)
    return Concept(slug: "peek", name: "Peek", idea: "A lens on the paper. Under the glass the dot grid swells and the cursor is waiting. Peek, search and focus in one shape.",
                   elements: [
                       Element(path: polyline([CGPoint(x: 660, y: 660), CGPoint(x: 850, y: 850)]), kind: .stroke(96), shadow: true),
                       Element(path: lens, kind: .card(52), shadow: true),
                       Element(path: lens,
                       kind: .dots(58, 15)),
                       caret(424, 352, 200),
                   ])
}

/// A| — a monogram: two heavy ink strokes meet at the apex and the red cursor stands where the crossbar
/// would be. Reads as "A", and as a caret in a field.
func monogramConcept() -> Concept {
    Concept(slug: "monogram", name: "A|", idea: "A monogram. Two heavy strokes meet at the top and the red cursor stands where the crossbar should be. An A, and a place to type.",
            elements: [
                Element(path: polyline([CGPoint(x: 236, y: 840), CGPoint(x: 512, y: 190), CGPoint(x: 788, y: 840)]),
                        kind: .stroke(104), shadow: true),
                caret(480, 520, 250, w: 64),
            ])
}

/// Back & Forth — the two oldest browser controls, ‹ and ›, closing in on the cursor between them.
/// Navigation and typing, nothing else.
func navConcept() -> Concept {
    Concept(slug: "back-forth", name: "‹ | ›", idea: "The two oldest browser buttons, back and forward, closing in on the cursor. Navigation and typing, nothing else.",
            elements: [
                Element(path: polyline([CGPoint(x: 400, y: 290), CGPoint(x: 220, y: 512), CGPoint(x: 400, y: 734)]),
                        kind: .stroke(100), shadow: true),
                Element(path: polyline([CGPoint(x: 624, y: 290), CGPoint(x: 804, y: 512), CGPoint(x: 624, y: 734)]),
                        kind: .stroke(100), shadow: true),
                caret(482, 382, 260, w: 60),
            ])
}

let setB = [spacesConcept(), sidebarConcept(), pageConcept(), peekConcept(), monogramConcept(), navConcept()]

// MARK: - Rendering (mirrors tools/make-aere-browser-icon.swift)

struct RGBA {
    var r, g, b, a: CGFloat
    init(_ hex: UInt32, _ a: CGFloat = 1) {
        r = CGFloat((hex >> 16) & 0xFF) / 255; g = CGFloat((hex >> 8) & 0xFF) / 255; b = CGFloat(hex & 0xFF) / 255
        self.a = a
    }
    var cg: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
}

struct Palette {
    var paper: RGBA
    var ink: RGBA
    var accent: RGBA
    static let light = Palette(paper: RGBA(0xFBFBF9), ink: RGBA(0x111111), accent: RGBA(0xC92A2A))
    static let dark = Palette(paper: RGBA(0x1D1D1B), ink: RGBA(0xF2F0E8), accent: RGBA(0xFF6B6B))
}

let shadowOffset: CGFloat = 28, checkerCell: CGFloat = 8
let tileRect = CGRect(x: 100, y: 100, width: 824, height: 824)
let tileRadius: CGFloat = 185.4

func fillChecker(_ ctx: CGContext, _ area: CGPath, cell: CGFloat, color: RGBA, pixelScale: CGFloat) {
    ctx.saveGState()
    ctx.addPath(area); ctx.clip()
    if cell * pixelScale < 2.5 {
        var c = color; c.a *= 0.5
        ctx.setFillColor(c.cg); ctx.fill(area.boundingBox)
    } else {
        ctx.setFillColor(color.cg)
        let box = area.boundingBox, span = 2 * cell
        var y = (box.minY / span).rounded(.down) * span
        while y < box.maxY {
            var x = (box.minX / span).rounded(.down) * span
            while x < box.maxX {
                ctx.addRect(CGRect(x: x, y: y, width: cell, height: cell))
                ctx.addRect(CGRect(x: x + cell, y: y + cell, width: cell, height: cell))
                x += span
            }
            y += span
        }
        ctx.fillPath()
    }
    ctx.restoreGState()
}

func strokeWidth(_ w: CGFloat, small: Bool) -> CGFloat { small ? w * 1.3 : w }

/// The area an element covers (what its shadow is cast from).
func coverage(_ e: Element, small: Bool) -> [CGPath] {
    func outline(_ w: CGFloat) -> CGPath {
        e.path.copy(strokingWithWidth: strokeWidth(w, small: small), lineCap: .round, lineJoin: .round, miterLimit: 2)
    }
    switch e.kind {
    case .stroke(let w): return [outline(w)]
    case .card(let w): return [e.path, outline(w)]
    case .ink, .accent, .checker, .dots: return [e.path]
    }
}

/// Draws a concept into `ctx` (already in 1024-canvas y-down space).
/// `tile`: paper squircle + rim + tile shadow. `small`: heavier lines, no shadows (16–32 px cut).
func draw(_ c: Concept, in ctx: CGContext, palette: Palette, tile: Bool, small: Bool, pixelScale: CGFloat) {
    var box = CGRect.null
    for e in c.elements { for p in coverage(e, small: small) { box = box.union(p.boundingBoxOfPath) } }
    if !small && c.elements.contains(where: { $0.shadow }) { box = box.union(box.offsetBy(dx: shadowOffset, dy: shadowOffset)) }
    let inner = tile ? tileRect.insetBy(dx: small ? 40 : 96, dy: small ? 40 : 96) : CGRect(x: 40, y: 40, width: 944, height: 944)
    let s = min(inner.width / box.width, inner.height / box.height)
    var t = CGAffineTransform(translationX: inner.midX - box.midX * s, y: inner.midY - box.midY * s).scaledBy(x: s, y: s)

    let squircle = CGPath(roundedRect: tileRect, cornerWidth: tileRadius, cornerHeight: tileRadius, transform: nil)
    if tile {
        if !small {
            var shift = CGAffineTransform(translationX: 18, y: 18)
            fillChecker(ctx, squircle.copy(using: &shift)!, cell: checkerCell, color: palette.ink, pixelScale: pixelScale)
        }
        ctx.setFillColor(palette.paper.cg); ctx.addPath(squircle); ctx.fillPath()
        if !small {
            ctx.saveGState(); ctx.addPath(squircle); ctx.clip()
            var dot = palette.ink; dot.a = 0.12
            ctx.setFillColor(dot.cg)
            var y: CGFloat = 13
            while y < 1024 { var x: CGFloat = 13; while x < 1024 { ctx.fill(CGRect(x: x, y: y, width: 6, height: 6)); x += 32 }; y += 32 }
            ctx.restoreGState()
        }
    }

    let cell = checkerCell * s
    for e in c.elements {
        let path = e.path.copy(using: &t)!
        if e.shadow && !small {
            for area in coverage(e, small: small) {
                var shift = t.concatenating(CGAffineTransform(translationX: shadowOffset * s, y: shadowOffset * s))
                fillChecker(ctx, area.copy(using: &shift)!, cell: cell, color: palette.ink, pixelScale: pixelScale)
            }
        }
        switch e.kind {
        case .stroke(let w):
            ctx.setStrokeColor(palette.ink.cg); ctx.setLineWidth(strokeWidth(w, small: small) * s)
            ctx.setLineCap(.round); ctx.setLineJoin(.round)
            ctx.addPath(path); ctx.strokePath()
        case .ink:
            ctx.setFillColor(palette.ink.cg); ctx.addPath(path); ctx.fillPath()
        case .accent:
            ctx.setFillColor(palette.accent.cg); ctx.addPath(path); ctx.fillPath()
        case .card(let w):
            ctx.setFillColor(palette.paper.cg); ctx.addPath(path); ctx.fillPath()
            ctx.setStrokeColor(palette.ink.cg); ctx.setLineWidth(strokeWidth(w, small: small) * s)
            ctx.setLineCap(.round); ctx.setLineJoin(.round)
            ctx.addPath(path); ctx.strokePath()
        case .checker:
            fillChecker(ctx, path, cell: small ? cell * 1.6 : cell, color: palette.ink, pixelScale: pixelScale)
        case .dots(let spacing, let size):
            guard !small else { break }
            ctx.saveGState(); ctx.addPath(path); ctx.clip()
            var dot = palette.ink; dot.a = 0.28
            ctx.setFillColor(dot.cg)
            let b = e.path.boundingBoxOfPath
            var y = b.minY + spacing / 2
            while y < b.maxY {
                var x = b.minX + spacing / 2
                while x < b.maxX {
                    ctx.fillEllipse(in: CGRect(x: x - size / 2, y: y - size / 2, width: size, height: size).applying(t))
                    x += spacing
                }
                y += spacing
            }
            ctx.restoreGState()
        }
    }

    if tile {
        ctx.setStrokeColor(palette.ink.cg); ctx.setLineWidth(small ? 40 : 14)
        ctx.addPath(squircle); ctx.strokePath()
    }
}

func image(_ c: Concept, pixels: Int, palette: Palette = .light, tile: Bool = true, small: Bool? = nil) -> CGImage {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(pixels) / 1024
    ctx.translateBy(x: 0, y: CGFloat(pixels)); ctx.scaleBy(x: scale, y: -scale)
    draw(c, in: ctx, palette: palette, tile: tile, small: small ?? (pixels <= 32), pixelScale: scale)
    return ctx.makeImage()!
}

func writePNG(_ img: CGImage, _ url: URL) {
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    guard CGImageDestinationFinalize(dest) else { fatalError("could not write \(url.path)") }
    print("wrote \(url.lastPathComponent)")
}

// MARK: - Contact sheet

func serifItalic(_ size: CGFloat, bold: Bool = true) -> NSFont {
    let base = NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
    var d = base.fontDescriptor.withDesign(.serif) ?? base.fontDescriptor
    d = d.withSymbolicTraits(d.symbolicTraits.union(.italic))
    return NSFont(descriptor: d, size: size) ?? base
}

func roundedFont(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
    let base = NSFont.systemFont(ofSize: size, weight: weight)
    return base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
}

func contactSheet(_ concepts: [Concept], title: String, subtitle: String, numberFrom: Int) -> CGImage {
    let W = 2560, H = 1560
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.translateBy(x: 0, y: CGFloat(H)); ctx.scaleBy(x: 1, y: -1)     // y-down layout
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)

    let ink = NSColor(srgbRed: 0x15 / 255.0, green: 0x15 / 255.0, blue: 0x15 / 255.0, alpha: 1)
    let inkSecondary = NSColor(srgbRed: 0x5B / 255.0, green: 0x59 / 255.0, blue: 0x53 / 255.0, alpha: 1)
    let red = RGBA(0xC92A2A)

    ctx.setFillColor(RGBA(0xF7F5EF).cg); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
    ctx.setFillColor(RGBA(0xD9D5CB).cg)
    var y = 9.0
    while y < Double(H) { var x = 9.0; while x < Double(W) { ctx.fillEllipse(in: CGRect(x: x, y: y, width: 3, height: 3)); x += 24 }; y += 24 }

    func text(_ s: String, _ font: NSFont, _ color: NSColor, at p: CGPoint, width: CGFloat? = nil) -> CGFloat {
        let attr = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color])
        if let width {
            let r = attr.boundingRect(with: CGSize(width: width, height: 400), options: [.usesLineFragmentOrigin])
            attr.draw(with: CGRect(x: p.x, y: p.y, width: width, height: r.height), options: [.usesLineFragmentOrigin])
            return r.height
        }
        attr.draw(at: p)
        return attr.size().height
    }

    func drawImage(_ img: CGImage, _ rect: CGRect, pixelated: Bool = false) {
        ctx.saveGState()
        ctx.interpolationQuality = pixelated ? .none : .high
        ctx.translateBy(x: rect.minX, y: rect.maxY); ctx.scaleBy(x: 1, y: -1)
        ctx.draw(img, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }

    _ = text(title, serifItalic(58), ink, at: CGPoint(x: 80, y: 56))
    ctx.setFillColor(red.cg); ctx.fill(CGRect(x: 80, y: 136, width: 300, height: 5))
    _ = text(subtitle, roundedFont(24), inkSecondary, at: CGPoint(x: 80, y: 156), width: 2400)

    let gap: CGFloat = 30
    let colW = (2400 - gap * CGFloat(concepts.count - 1)) / CGFloat(concepts.count)
    for (i, c) in concepts.enumerated() {
        let x0 = 80 + CGFloat(i) * (colW + gap)
        var yy: CGFloat = 230

        drawImage(image(c, pixels: 1024), CGRect(x: x0, y: yy, width: colW, height: colW))
        yy += colW + 6

        let h = text("\(numberFrom + i). \(c.name)", serifItalic(40), ink, at: CGPoint(x: x0 + 8, y: yy))
        ctx.setFillColor(red.cg)
        ctx.fill(CGRect(x: x0 + 8, y: yy + h + 2, width: 120, height: 4))
        yy += h + 18
        yy = max(yy + text(c.idea, roundedFont(21), inkSecondary, at: CGPoint(x: x0 + 8, y: yy), width: colW - 16) + 24, 860)

        var xx = x0 + 8
        let rowBottom = yy + 128
        for px in [128, 64, 32, 16] {
            drawImage(image(c, pixels: px * 2), CGRect(x: xx, y: rowBottom - CGFloat(px), width: CGFloat(px), height: CGFloat(px)))
            xx += CGFloat(px) + 22
        }
        yy = rowBottom + 22

        drawImage(image(c, pixels: 32), CGRect(x: x0 + 8, y: yy, width: 128, height: 128), pixelated: true)
        drawImage(image(c, pixels: 16), CGRect(x: x0 + 160, y: yy, width: 128, height: 128), pixelated: true)
        _ = text("32 px ×4", roundedFont(16), inkSecondary, at: CGPoint(x: x0 + 8, y: yy + 132))
        _ = text("16 px ×8", roundedFont(16), inkSecondary, at: CGPoint(x: x0 + 160, y: yy + 132))
        yy += 170

        let card = CGRect(x: x0, y: yy, width: colW, height: 230)
        ctx.setFillColor(RGBA(0x141413).cg)
        ctx.addPath(CGPath(roundedRect: card, cornerWidth: 18, cornerHeight: 18, transform: nil)); ctx.fillPath()
        drawImage(image(c, pixels: 460, palette: .dark, tile: false, small: false),
                  CGRect(x: card.midX - 105, y: card.minY + 10, width: 210, height: 210))
    }
    NSGraphicsContext.current = nil
    return ctx.makeImage()!
}

@main
struct MakeLogoConcepts {
    static func main() {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("Aere Browser.xcodeproj").path) else {
            fatalError("Run from the repo root")
        }
        let out = root.appendingPathComponent("brand/concepts")
        for (i, c) in (setA + setB).enumerated() {
            writePNG(image(c, pixels: 1024), out.appendingPathComponent("\(i + 1)-\(c.slug).png"))
        }
        let legend = "Each column: app icon · 128 / 64 / 32 / 16 px · 32 and 16 px enlarged · dark mode."
        writePNG(contactSheet(setA, title: "Set A — the Untangle line, made for a browser",
                              subtitle: "One ink line that starts tangled and ends tidy; only the cursor is red; hard checker shadows on dot-grid paper. " + legend,
                              numberFrom: 1),
                 out.appendingPathComponent("contact-sheet-A-scribble.png"))
        writePNG(contactSheet(setB, title: "Set B — experimental, no scribble",
                              subtitle: "Same paper, ink and one red cursor, but the checkerboard becomes a material (stacked cards, a sidebar, the back of a page). " + legend,
                              numberFrom: setA.count + 1),
                 out.appendingPathComponent("contact-sheet-B-experimental.png"))
    }
}

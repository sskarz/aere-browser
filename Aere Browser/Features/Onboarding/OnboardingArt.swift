//
//  OnboardingArt.swift
//  Aere Browser
//
//  (M8) The scenes of onboarding's motion graphic, drawn in ink on the 1200 × 720 stage. Each scene is a
//  function of its local time `t` (seconds since it started); `introDuration` is where it comes to rest.
//  Nothing here is a screenshot: the browser is sketched with ScribblePen lines, cards and loops.
//
//    welcome    the "Window" mark draws itself; its red cursor slips out of the window and writes "Aere",
//               then types "Untangle the web."
//    spaces     a sketched browser; the Space dots pop in and the bezel recolours as Spaces switch
//    split      the page card splits: a divider inks down and panes slide apart (two, then three)
//    peek       a pointer finds a link, circles it, and a Peek card pops over the page
//    littleArc  a link leaves another app along an inked arrow and a small window catches it
//    import / customize / done   titles typed over the AppKit panels; done inks a big tick
//
//  Only the caret is red. Everything else is ink, card paper, checker shadows and Space colours.
//

import AppKit
import CoreGraphics
import SwiftUI

/// What the art shows that the user chose (live in the Customize preview and the closing summary).
struct OnboardingArtState: Equatable {
    var spaceName = "Home"
    var spaceTheme: SpaceTheme = .paper
    var profileName = "Personal"
    var searchEngine: SearchEngine = .google
    /// Short lines for the closing summary ("342 bookmarks from Chrome").
    var summary: [String] = []
    /// The browsers found on this Mac (nil while Aere is still looking): the Import subtitle only mentions Spaces and
    /// open tabs when a browser that has them is actually here.
    var importBrowsers: [BrowserKind]?

    /// The Import scene's subtitle for the browsers found.
    /// (Tab import 2026-12-19) Open tabs come over from the Chrome-based browsers, Firefox and Dia (Arc and Zen bring
    /// their pinned tabs as Spaces), so they're named when one of those is here.
    var importSubtitle: String {
        let browsers = importBrowsers ?? []
        let base = browsers.contains { ![.safari, .arc, .zen].contains($0) } ? "Bookmarks, history and open tabs from the browsers on this Mac"
            : "Bookmarks and history from the browsers on this Mac"
        let withSpaces = browsers.filter { [.arc, .zen, .dia].contains($0) }.map(\.displayName)
        guard !withSpaces.isEmpty else { return base + "." }
        let names = withSpaces.count == 1 ? withSpaces[0]
            : withSpaces.dropLast().joined(separator: ", ") + " and " + withSpaces[withSpaces.count - 1]
        return base + ", plus Spaces from \(names)."
    }
}

@MainActor
enum OnboardingArt {
    static let stage = CGSize(width: 1200, height: 720)

    typealias E = OnboardingEase

    // MARK: Dispatch

    static func draw(_ scene: OnboardingScene, t: Double, painter p: OnboardingPainter, state: OnboardingArtState) {
        switch scene {
        case .welcome: welcome(p, t)
        case .spaces: spaces(p, t)
        case .split: split(p, t)
        case .peek: peek(p, t)
        case .littleArc: littleArc(p, t)
        case .importData:
            header(p, t, title: "Bring your bookmarks along.", body: state.importSubtitle)
        case .customize:
            header(p, t, title: "Make it yours.", body: "All optional. You can change every choice later in Settings.")
        case .agents:
            header(p, t, title: "Set up your agents.",
                   body: "Aere looked for coding agents on this Mac. It connects them so they can browse for you, only on sites you allow.")
        case .done: done(p, t, state: state)
        }
    }

    // MARK: Captions

    static let typeSpeed = 0.034

    /// A story caption: the title typed with the caret leading, then body lines written in. Returns when the
    /// title finished typing.
    @discardableResult
    static func caption(_ p: OnboardingPainter, _ t: Double, title: String, body: [String], start: Double,
                        titleTop: CGFloat = 486) -> Double {
        let titleFont = p.font(title: 46)
        let width = p.size(title, font: titleFont).width
        let x = stage.width / 2 - width / 2
        let typing = Double(title.count) * typeSpeed
        let typed = E.lin(t, start, typing)
        let caretX = p.type(title, font: titleFont, color: p.nsColor(.ink), at: CGPoint(x: x, y: titleTop), typed: typed)
        let end = start + typing
        if t >= start {
            p.caret(x: caretX, top: titleTop, font: titleFont, visible: t < end || p.blinkOn(t - end))
        }
        let bodyFont = p.font(body: 20)
        for (index, line) in body.enumerated() {
            let lineWidth = p.size(line, font: bodyFont).width
            let reveal = E.out(t, end + 0.08 + Double(index) * 0.16, 0.55)
            p.write(line, font: bodyFont, color: p.nsColor(.inkSecondary),
                    at: CGPoint(x: stage.width / 2 - lineWidth / 2, y: titleTop + 70 + CGFloat(index) * 30), reveal: reveal)
        }
        return end
    }

    /// Title and one body line at the top of an interactive scene (the panel sits below).
    static func header(_ p: OnboardingPainter, _ t: Double, title: String, body: String) {
        caption(p, t, title: title, body: [body], start: 0.15, titleTop: 34)
    }

    // MARK: Welcome

    /// Where the mark sits on the stage.
    static let markRect = CGRect(x: 425, y: 64, width: 350, height: 280)
    static let wordmarkTop: CGFloat = 352
    static let taglineTop: CGFloat = 498

    /// The mark's cursor rect on the stage (as AereBrowserMarkView.draw places it).
    static func markCursorRect(travel: CGFloat) -> CGRect {
        typealias Geo = AereBrowserMarkGeometry
        let bounds = Geo.drawingBounds(small: false)
        let scale = min(markRect.width / bounds.width, markRect.height / bounds.height)
        let cursor = Geo.cursorRect(small: false, atX: travel)
        let originX = markRect.midX - bounds.midX * scale, originY = markRect.midY - bounds.midY * scale
        return CGRect(x: originX + cursor.minX * scale, y: originY + cursor.minY * scale,
                      width: cursor.width * scale, height: cursor.height * scale)
    }

    static func welcome(_ p: OnboardingPainter, _ t: Double) {
        // 0.3–2.3 s the pen draws the window (traffic lights first); 2.25 s the cursor appears in the page;
        // 2.3–2.9 s the line boils; 2.9–3.5 s the cursor glides to the right of the page …
        var frame = AereBrowserMarkView.Frame()
        frame.drawn = CGFloat(E.out(t, 0.3, 2.0))
        if !p.still, t > 2.3, t < 2.9 { frame.boil = Int(t * 8) % 3 }
        let glide = E.penSeg(t, 2.95, 0.55)
        frame.cursorTravel = CGFloat(glide * 0.62)
        frame.cursorOn = t >= 2.25 && t < 3.6
        if t > 2.3 && t < 2.9 { frame.loopScale = AereBrowserMarkView.ripple((t - 2.3) / 0.6 * 2 * .pi, amount: 0.3) }
        p.ctx.saveGState()
        AereBrowserMarkView.draw(frame: frame, in: p.ctx, rect: markRect, dark: p.dark, showsShadow: true)
        p.ctx.restoreGState()

        // … then 3.6–4.05 s it slips out of the window and down to the line below, shrinking into a caret,
        // writes "Aere" (4.05–4.95 s) and types the tagline (5.25–5.95 s).
        let wordFont = p.font(title: 112)
        let word = "Aere"
        let wordWidth = p.size(word, font: wordFont).width
        let wordX = stage.width / 2 - wordWidth / 2 - 8
        let tagFont = p.font(title: 34, weight: .semibold)
        let tag = "Untangle the web."
        let tagWidth = p.size(tag, font: tagFont).width
        let tagX = stage.width / 2 - tagWidth / 2
        let caretWidth = max(2.5, wordFont.pointSize * 0.085)

        let fly = E.penSeg(t, 3.6, 0.45)
        let writeWord = E.lin(t, 4.05, 0.9)
        let typeTag = E.lin(t, 5.25, Double(tag.count) * 0.04)
        let wordEnd = p.write(word, font: wordFont, color: p.nsColor(.ink), at: CGPoint(x: wordX, y: wordmarkTop),
                              reveal: writeWord)
        // A swash under the word, in ink.
        let swash = E.out(t, 4.85, 0.4)
        if swash > 0 {
            let under = CGRect(x: wordX + 6, y: wordmarkTop + wordFont.ascender + 22, width: wordWidth + 4, height: 14)
            p.ink(ScribblePen.underline(in: under, seed: 41, returnStroke: true), swash, width: 3.4)
        }
        let tagEnd = p.type(tag, font: tagFont, color: p.nsColor(.ink), at: CGPoint(x: tagX, y: taglineTop), typed: typeTag)

        if t >= 3.6 && t < 4.05 {
            // The flight: from the mark's page down to the wordmark's first letter, along a gentle arc.
            let from = markCursorRect(travel: 0.62)
            let baseline = wordmarkTop + wordFont.ascender
            let to = CGRect(x: wordX - caretWidth - 4, y: baseline - wordFont.capHeight * 1.22, width: caretWidth,
                            height: wordFont.capHeight * 1.22 + abs(wordFont.descender) * 0.45)
            var rect = E.lerp(from, to, fly)
            rect.origin.x += CGFloat(sin(fly * .pi)) * 60
            p.ctx.setFillColor(p.accent)
            p.ctx.fill(rect)
        } else if t >= 4.05 && t < 5.25 {
            let moving = t < 4.95
            p.caret(x: wordEnd - 2, top: wordmarkTop, font: wordFont, visible: moving || p.blinkOn(t - 4.95))
        } else if t >= 5.25 {
            let typing = typeTag < 1
            p.caret(x: tagEnd, top: taglineTop, font: tagFont,
                    visible: typing || p.blinkOn(t - (5.25 + Double(tag.count) * 0.04)))
        }
    }

    // MARK: Sketched browser

    struct Sketch {
        var sidebar: CGRect
        var page: CGRect
    }

    static func sketchLayout(_ rect: CGRect, sidebarWidth: CGFloat = 132) -> Sketch {
        let inner = rect.insetBy(dx: 11, dy: 11)
        let sidebar = CGRect(x: inner.minX + 10, y: inner.minY + 30, width: sidebarWidth, height: inner.height - 40)
        let page = CGRect(x: sidebar.maxX + 12, y: inner.minY + 8, width: inner.maxX - sidebar.maxX - 20,
                          height: inner.height - 16)
        return Sketch(sidebar: sidebar, page: page)
    }

    /// A browser window in ink: a Space-coloured bezel ring (recolouring left to right while `wipe` < 1), paper
    /// inside, three loop "traffic lights", and the outline inked up to `progress`.
    @discardableResult
    static func sketchWindow(_ p: OnboardingPainter, _ rect: CGRect, seed: Int, progress: Double, theme: SpaceTheme = .paper,
                             previousTheme: SpaceTheme? = nil, wipe: Double = 1, sidebarWidth: CGFloat = 132) -> Sketch {
        let layout = sketchLayout(rect, sidebarWidth: sidebarWidth)
        guard progress > 0.001 else { return layout }
        let radius: CGFloat = 22
        let fillShape = ScribblePen.roughRoundedRect(rect, radius: radius, seed: seed, wobble: 1.1, outline: false).cgPath
        let fillP = E.clamp((progress - 0.5) / 0.5)
        if fillP > 0 {
            let offset = 7 * CGFloat(E.spring(fillP))
            var move = CGAffineTransform(translationX: offset, y: offset)
            if let shifted = fillShape.copy(using: &move) { p.checker(shifted) }
            p.fill(fillShape, color: (previousTheme ?? theme).face.cgColor(dark: p.dark))
            if previousTheme != nil, wipe > 0 {
                p.ctx.saveGState()
                p.ctx.clip(to: CGRect(x: rect.minX - 20, y: rect.minY - 20, width: (rect.width + 40) * CGFloat(E.pen(wipe)),
                                      height: rect.height + 40))
                p.fill(fillShape, color: theme.face.cgColor(dark: p.dark))
                p.ctx.restoreGState()
            }
            let inner = CGPath(roundedRect: rect.insetBy(dx: 11, dy: 11), cornerWidth: 14, cornerHeight: 14, transform: nil)
            p.fill(inner, color: p.paper)
            p.stroke(inner, width: 1.4, color: theme.outline.cgColor(dark: p.dark))
        }
        p.ink(ScribblePen.roughRoundedRect(rect, radius: radius, seed: seed, wobble: 1.1, outline: true),
              E.clamp(progress / 0.75), width: 2.6)
        // Traffic lights: three shrinking loops, top left.
        for (index, radius) in [5.4, 4.8, 4.2].enumerated() {
            let center = CGPoint(x: layout.sidebar.minX + 6 + CGFloat(index) * 15, y: rect.minY + 25)
            let r = CGFloat(radius)
            p.loop(CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r), seed: seed + index,
                   progress: E.clamp((progress - 0.25 - Double(index) * 0.08) / 0.3), width: 1.6)
        }
        return layout
    }

    /// Sidebar contents: address pill, Space name, tab rows (icon + line), drawn in by `progress`.
    static func sidebarRows(_ p: OnboardingPainter, _ rect: CGRect, seed: Int, progress: Double, spaceName: String? = nil,
                            rows: Int = 6) {
        guard progress > 0.001 else { return }
        let pill = CGRect(x: rect.minX, y: rect.minY + 4, width: rect.width, height: 20)
        p.ink(ScribblePen.roughRoundedRect(pill, radius: 9, seed: seed, wobble: 0.6, outline: true), E.clamp(progress / 0.3),
              width: 1.4)
        if let spaceName, progress > 0.25 {
            let font = p.font(body: 12, weight: .bold)
            p.write(spaceName, font: font, color: p.nsColor(.ink), at: CGPoint(x: rect.minX + 2, y: rect.minY + 32),
                    reveal: E.clamp((progress - 0.25) / 0.25))
        }
        for row in 0..<rows {
            let local = E.clamp((progress - 0.2 - Double(row) * 0.1) / 0.35)
            guard local > 0 else { continue }
            let y = rect.minY + 62 + CGFloat(row) * 24
            let icon = CGRect(x: rect.minX + 2, y: y - 5, width: 10, height: 10)
            let pop = E.spring(local * 1.4)
            let iconRect = E.scale(icon, max(0.01, pop), about: CGPoint(x: icon.midX, y: icon.midY))
            p.box(iconRect, radius: 2.5 * CGFloat(pop), width: 1.3)
            let length = rect.width * (0.45 + 0.4 * CGFloat(abs(ScribbleNoise.hash(row, seed))))
            p.line(CGPoint(x: rect.minX + 20, y: y), CGPoint(x: rect.minX + 20 + length - 22, y: y), seed: seed + row,
                   progress: local, width: 1.8, wobble: 0.5, color: row == 0 ? p.ink : p.inkSecondary)
        }
    }

    /// A page of handwriting: a heading stroke, cursive lines and a picture box, drawn in by `progress`.
    @discardableResult
    static func pageScribbles(_ p: OnboardingPainter, _ rect: CGRect, seed: Int, progress: Double, picture: Bool = true,
                              lines: Int = 4, link: Int? = nil) -> CGRect? {
        guard progress > 0.001 else { return nil }
        let inset = rect.insetBy(dx: max(14, rect.width * 0.07), dy: 18)
        p.line(CGPoint(x: inset.minX, y: inset.minY + 10), CGPoint(x: inset.minX + inset.width * 0.55, y: inset.minY + 8),
               seed: seed, progress: E.clamp(progress / 0.3), width: 5.5, wobble: 0.6)
        var linkRect: CGRect?
        let textWidth = picture && inset.width > 160 ? inset.width * 0.62 : inset.width
        for line in 0..<lines {
            let local = E.clamp((progress - 0.15 - Double(line) * 0.12) / 0.4)
            let y = inset.minY + 44 + CGFloat(line) * 30
            guard y + 10 < inset.maxY else { break }
            let length = textWidth * (line == lines - 1 ? 0.6 : 0.92 - 0.12 * CGFloat(abs(ScribbleNoise.hash(line, seed))))
            let points = ScribblePen.cursive(from: inset.minX, to: inset.minX + length, midY: y, height: 11, seed: seed + line)
            p.ink(points: points, local, width: 1.6, color: link == line ? p.ink : p.inkSecondary)
            if link == line {
                linkRect = CGRect(x: inset.minX + length * 0.35, y: y - 9, width: length * 0.42, height: 20)
                if local > 0.6, let linkRect {
                    p.line(CGPoint(x: linkRect.minX, y: linkRect.maxY + 1), CGPoint(x: linkRect.maxX, y: linkRect.maxY - 1),
                           seed: seed + 90, progress: E.clamp((local - 0.6) / 0.4), width: 1.8, wobble: 0.4)
                }
            }
        }
        if picture, inset.width > 160 {
            let box = CGRect(x: inset.minX + textWidth + 16, y: inset.minY + 36, width: inset.width - textWidth - 16,
                             height: min(96, inset.height - 50))
            let local = E.clamp((progress - 0.35) / 0.5)
            p.ink(ScribblePen.roughRoundedRect(box, radius: 6, seed: seed + 3, wobble: 0.6, outline: true), local, width: 1.6)
            if local > 0.5 {
                p.ink(ScribblePen.cross(in: box.insetBy(dx: 8, dy: 8), seed: seed + 4), (local - 0.5) * 2, width: 1.1,
                      color: p.inkFaint)
            }
        }
        return linkRect
    }

    /// The Space switcher dots at the bottom of the sidebar; `active` gets an ink loop.
    static func spaceDots(_ p: OnboardingPainter, _ sidebar: CGRect, themes: [SpaceTheme], progress: Double, active: Int,
                          loop: Double) {
        for (index, theme) in themes.enumerated() {
            let local = E.clamp((progress - Double(index) * 0.18) / 0.55)
            guard local > 0 else { continue }
            let center = CGPoint(x: sidebar.minX + 10 + CGFloat(index) * 26, y: sidebar.maxY - 12)
            let r = 7 * CGFloat(E.spring(local))
            let dot = CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r)
            let shape = ScribbleBlob(seed: 70 + index).path(in: dot).cgPath
            p.fill(shape, color: theme.face.cgColor(dark: p.dark))
            p.stroke(shape, width: 1.4, color: p.ink)
            if index == active, loop > 0 {
                p.loop(dot.insetBy(dx: -6, dy: -6), seed: 80 + index, progress: loop, width: 1.8)
            }
        }
    }

    // MARK: Spaces

    static let storyWindow = CGRect(x: 318, y: 54, width: 564, height: 368)

    static func spaces(_ p: OnboardingPainter, _ t: Double) {
        let themes: [SpaceTheme] = [.paper, .blue, .green]
        let names = ["Home", "Work", "Studio"]
        // Two switches: 2.5 s to Work (blue), 3.7 s to Studio (green).
        let switches = [2.5, 3.7]
        var active = 0
        for (index, start) in switches.enumerated() where t >= start { active = index + 1 }
        let switchStart = active > 0 ? switches[active - 1] : 0
        let wipe = active > 0 ? E.lin(t, switchStart + 0.05, 0.55) : 1
        let previous: SpaceTheme? = active > 0 && wipe < 1 ? themes[active - 1] : nil

        let sketch = sketchWindow(p, storyWindow, seed: 11, progress: E.lin(t, 0, 1.1), theme: themes[active],
                                  previousTheme: previous, wipe: wipe)
        // Rows redraw for each Space: erase quickly, then ink the new Space's rows.
        let rowsProgress: Double
        if active == 0 {
            rowsProgress = E.lin(t, 0.6, 1.2)
        } else {
            let local = t - switchStart
            rowsProgress = local < 0.18 ? 1 - local / 0.18 : E.lin(local, 0.18, 0.75)
        }
        sidebarRows(p, sketch.sidebar.insetBy(dx: 0, dy: 0).divided(atDistance: sketch.sidebar.height - 34, from: .minYEdge).slice,
                    seed: 20 + active * 13, progress: rowsProgress, spaceName: names[active], rows: 5)
        spaceDots(p, sketch.sidebar, themes: themes, progress: E.lin(t, 1.5, 0.7), active: active,
                  loop: active > 0 ? E.out(t, switchStart, 0.4) : E.out(t, 2.0, 0.35))
        p.card(sketch.page, seed: 30, progress: E.lin(t, 0.7, 0.9), radius: 12, shadow: 4)
        let pageProgress: Double
        if active == 0 {
            pageProgress = E.lin(t, 1.1, 1.3)
        } else {
            let local = t - switchStart
            pageProgress = local < 0.18 ? 1 - local / 0.18 : E.lin(local, 0.2, 0.9)
        }
        pageScribbles(p, sketch.page, seed: 33 + active * 5, progress: pageProgress, picture: active != 1)
        caption(p, t, title: "Spaces untangle your tabs.",
                body: ["Each Space keeps its own tabs, pinned sites and colour.",
                       "Work in one, life in another, and switch in a click."], start: 0.55)
    }

    // MARK: Split View

    static func split(_ p: OnboardingPainter, _ t: Double) {
        let sketch = sketchWindow(p, storyWindow, seed: 12, progress: E.lin(t, 0, 0.9), theme: .blue)
        sidebarRows(p, sketch.sidebar.divided(atDistance: sketch.sidebar.height - 34, from: .minYEdge).slice, seed: 44,
                    progress: E.lin(t, 0.3, 0.9), spaceName: "Work", rows: 5)
        spaceDots(p, sketch.sidebar, themes: [.paper, .blue, .green], progress: E.lin(t, 0.6, 0.5), active: 1, loop: 1)

        let page = sketch.page
        let gap: CGFloat = 12
        // Panes: one, then two (1.1 s), then three (2.4 s); each change slides with the pop spring.
        let two = E.springSeg(t, 1.15, 0.85)
        let three = E.springSeg(t, 2.45, 0.85)
        let halfWidth = (page.width - gap) / 2
        let thirdWidth = (page.width - 2 * gap) / 3
        var a = page
        a.size.width = E.lerp(E.lerp(page.width, halfWidth, two), thirdWidth, three)
        var b = CGRect(x: E.lerp(page.maxX + 30, page.minX + halfWidth + gap, two), y: page.minY, width: halfWidth,
                       height: page.height)
        b.origin.x = E.lerp(b.minX, page.minX + thirdWidth + gap, three)
        b.size.width = E.lerp(halfWidth, thirdWidth, three)
        let c = CGRect(x: E.lerp(page.maxX + 30, page.minX + 2 * (thirdWidth + gap), three), y: page.minY,
                       width: thirdWidth, height: page.height)

        // The divider inks down first, where the split will open.
        let divider = E.out(t, 0.85, 0.35)
        if divider > 0 && two < 0.05 {
            p.line(CGPoint(x: page.midX, y: page.minY + 6), CGPoint(x: page.midX, y: page.maxY - 6), seed: 51,
                   progress: divider, width: 2.2, wobble: 0.7)
        }
        p.ctx.saveGState()
        p.ctx.clip(to: page.insetBy(dx: -8, dy: -10))
        p.card(a, seed: 52, progress: E.lin(t, 0.5, 0.8), radius: 12, shadow: 4)
        pageScribbles(p, a, seed: 53, progress: E.lin(t, 0.7, 1.0), picture: a.width > 230, lines: 4)
        if two > 0.001 {
            p.card(b, seed: 54, progress: 1, radius: 12, shadow: 4)
            pageScribbles(p, b, seed: 55, progress: E.lin(t, 1.55, 0.9), picture: b.width > 230, lines: 4)
        }
        if three > 0.001 {
            p.card(c, seed: 56, progress: 1, radius: 12, shadow: 4)
            pageScribbles(p, c, seed: 57, progress: E.lin(t, 2.85, 0.9), picture: false, lines: 4)
        }
        p.ctx.restoreGState()
        // Divider grips between panes.
        for (index, edge) in [(two, a.maxX + gap / 2), (three, b.maxX + gap / 2)].enumerated() where edge.0 > 0.6 {
            let grip = CGRect(x: edge.1 - 2.5, y: page.midY - 16, width: 5, height: 32)
            let pop = E.spring(E.clamp((edge.0 - 0.6) / 0.4))
            let rect = E.scale(grip, pop, about: CGPoint(x: grip.midX, y: grip.midY))
            p.fill(ScribblePen.roughRoundedRect(rect, radius: 2.5, seed: 60 + index, wobble: 0.3, outline: false).cgPath,
                   color: p.ink)
        }
        caption(p, t, title: "Split View, side by side.",
                body: ["Put up to four pages next to each other and drag the dividers.",
                       "Nothing reloads, nothing gets lost."], start: 0.45)
    }

    // MARK: Peek

    static func peek(_ p: OnboardingPainter, _ t: Double) {
        let sketch = sketchWindow(p, storyWindow, seed: 13, progress: E.lin(t, 0, 0.9), theme: .green)
        sidebarRows(p, sketch.sidebar.divided(atDistance: sketch.sidebar.height - 34, from: .minYEdge).slice, seed: 61,
                    progress: E.lin(t, 0.3, 0.9), spaceName: "Studio", rows: 5)
        spaceDots(p, sketch.sidebar, themes: [.paper, .blue, .green], progress: E.lin(t, 0.6, 0.5), active: 2, loop: 1)
        let page = sketch.page
        p.card(page, seed: 62, progress: E.lin(t, 0.4, 0.8), radius: 12, shadow: 4)
        let link = pageScribbles(p, page, seed: 63, progress: E.lin(t, 0.6, 1.0), picture: true, lines: 5, link: 2)
            ?? CGRect(x: page.midX, y: page.midY, width: 80, height: 20)

        // The pointer glides in (1.1–1.7 s), the link is circled (1.75–2.15 s).
        let arrive = E.penSeg(t, 1.1, 0.6)
        let tip = E.lerp(CGPoint(x: page.maxX + 40, y: page.maxY + 30), CGPoint(x: link.midX + 6, y: link.midY + 4), arrive)
        p.loop(link.insetBy(dx: -10, dy: -8), seed: 64, progress: E.out(t, 1.75, 0.4), width: 2.4)

        // The Peek card pops over the page (2.15 s), its shadow bounces out, its page inks in, ticks burst.
        let pop = E.springSeg(t, 2.15, 0.7)
        if pop > 0.001 {
            // The page underneath is hatched over faintly while the card is up.
            let hatch = E.out(t, 2.15, 0.35)
            p.ctx.saveGState()
            p.ctx.clip(to: page.insetBy(dx: 3, dy: 3))
            p.ink(ScribblePen.zigzag(in: page.insetBy(dx: 3, dy: 3), spacing: 9, seed: 65, slant: 0.5), hatch, width: 1,
                  color: p.inkFaint)
            p.ctx.restoreGState()
            let target = page.insetBy(dx: page.width * 0.12, dy: 26).offsetBy(dx: 0, dy: -6)
            let card = E.scale(target, max(0.02, pop), about: CGPoint(x: link.midX, y: link.midY))
            p.card(card, seed: 66, progress: E.clamp(0.6 + pop * 0.4), radius: 14, shadow: 6)
            if pop > 0.7 {
                let inner = E.lin(t, 2.5, 0.9)
                // Header: expand and close glyphs.
                p.ink(ScribblePen.cross(in: CGRect(x: card.maxX - 26, y: card.minY + 12, width: 11, height: 11), seed: 67),
                      E.clamp(inner * 2), width: 1.6)
                if inner > 0.25 {
                    p.box(CGRect(x: card.maxX - 50, y: card.minY + 11, width: 13, height: 13), radius: 2, width: 1.5)
                }
                _ = pageScribbles(p, card.insetBy(dx: 4, dy: 14).offsetBy(dx: 0, dy: 10), seed: 69, progress: inner,
                                  picture: true, lines: 4)
            }
            p.burst(at: CGPoint(x: card.maxX + 4, y: card.minY + 4), reach: 30, progress: E.lin(t, 2.55, 0.55))
        }
        // The pointer stays on top until the card has landed, then fades away so the finished frame shows only
        // the result (and never a second pointer next to the real one).
        let pointerAlpha = 1 - E.lin(t, 3.0, 0.45)
        if t > 1.05, pointerAlpha > 0.001 {
            let pointer = OnboardingPainter.pointerPath(tip: tip, scale: 1.25)
            p.ctx.saveGState()
            p.ctx.setAlpha(CGFloat(pointerAlpha))
            p.ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            p.fill(pointer, color: p.card)
            p.stroke(pointer, width: 1.6)
            p.ctx.endTransparencyLayer()
            p.ctx.restoreGState()
        }
        caption(p, t, title: "Fold a link over the page.",
                body: ["Shift-click a link to read it in a Fold, a card over your page.",
                       "Unfold it into a tab, or close it and carry on."], start: 0.5)
    }

    // MARK: Little Arc

    static func littleArc(_ p: OnboardingPainter, _ t: Double) {
        // Another app: a chat card with a message holding a link.
        let chat = CGRect(x: 214, y: 112, width: 300, height: 238)
        p.card(chat, seed: 71, progress: E.lin(t, 0, 0.8), radius: 16, shadow: 6)
        let label = p.font(body: 13, weight: .bold)
        p.write("Messages", font: label, color: p.nsColor(.inkSecondary), at: CGPoint(x: chat.minX + 22, y: chat.minY + 16),
                reveal: E.out(t, 0.4, 0.4))
        let bubbleA = CGRect(x: chat.minX + 20, y: chat.minY + 50, width: 190, height: 44)
        let bubbleB = CGRect(x: chat.minX + 66, y: chat.minY + 112, width: 214, height: 66)
        p.card(bubbleA, seed: 72, progress: E.lin(t, 0.35, 0.6), radius: 14, shadow: 0, wobble: 0.6)
        p.card(bubbleB, seed: 73, progress: E.lin(t, 0.55, 0.6), radius: 14, face: p.paper, shadow: 0, wobble: 0.6)
        p.ink(points: ScribblePen.cursive(from: bubbleA.minX + 16, to: bubbleA.maxX - 22, midY: bubbleA.midY, height: 10,
                                          seed: 74), E.lin(t, 0.7, 0.5), width: 1.5, color: p.inkSecondary)
        p.ink(points: ScribblePen.cursive(from: bubbleB.minX + 16, to: bubbleB.maxX - 70, midY: bubbleB.minY + 22, height: 10,
                                          seed: 75), E.lin(t, 0.85, 0.45), width: 1.5, color: p.inkSecondary)
        let link = CGRect(x: bubbleB.minX + 16, y: bubbleB.minY + 36, width: 150, height: 20)
        let linkFont = p.font(body: 14, weight: .semibold)
        p.write("aere.example/notes", font: linkFont, color: p.nsColor(.ink), at: CGPoint(x: link.minX, y: link.minY),
                reveal: E.out(t, 1.0, 0.4))
        p.line(CGPoint(x: link.minX, y: link.maxY + 1), CGPoint(x: link.minX + 136, y: link.maxY), seed: 76,
               progress: E.out(t, 1.25, 0.25), width: 1.6, wobble: 0.3)
        p.loop(link.insetBy(dx: -10, dy: -7), seed: 77, progress: E.out(t, 1.4, 0.35), width: 2.2)

        // An inked arrow carries the link across to the right (1.75–2.5 s), with a small link pill riding it.
        let start = CGPoint(x: chat.maxX + 14, y: link.midY - 4)
        let end = CGPoint(x: 668, y: 206)
        let arrow = ScribblePen.arrow(from: start, to: end, bend: -46, head: 13, seed: 78)
        let arrowP = E.penSeg(t, 1.75, 0.75)
        p.ink(arrow, arrowP, width: 2.4)
        let shaft = ScribblePen.linePoints(from: start, to: end, seed: 78, wobble: 0.7, wavelength: 50, bow: -46)
        if arrowP > 0.02 && arrowP < 0.97 {
            let index = min(shaft.count - 1, Int(Double(shaft.count - 1) * arrowP))
            let center = shaft[index]
            let pill = CGRect(x: center.x - 34, y: center.y - 13, width: 68, height: 26)
            p.card(pill, seed: 79, progress: 1, radius: 13, shadow: 3, wobble: 0.5)
            p.loop(CGRect(x: pill.minX + 8, y: pill.minY + 7, width: 12, height: 12), seed: 80, progress: 1, width: 1.3)
            p.line(CGPoint(x: pill.minX + 26, y: pill.midY), CGPoint(x: pill.maxX - 10, y: pill.midY), seed: 81, width: 1.6,
                   wobble: 0.3)
        }

        // Little Arc catches it: a small window springs open where the arrow lands (2.45 s).
        let pop = E.springSeg(t, 2.45, 0.7)
        if pop > 0.001 {
            let target = CGRect(x: 690, y: 120, width: 360, height: 250)
            let window = E.scale(target, max(0.02, pop), about: CGPoint(x: end.x + 10, y: end.y))
            p.card(window, seed: 82, progress: E.clamp(0.6 + pop * 0.4), radius: 16, shadow: 6)
            if pop > 0.75 {
                let inner = E.lin(t, 2.75, 0.9)
                for (index, radius) in [4.6, 4.0, 3.5].enumerated() {
                    let center = CGPoint(x: window.minX + 22 + CGFloat(index) * 13, y: window.minY + 20)
                    let r = CGFloat(radius)
                    p.loop(CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r), seed: 83 + index,
                           progress: E.clamp(inner * 3 - Double(index) * 0.3), width: 1.4)
                }
                let pill = CGRect(x: window.minX + 70, y: window.minY + 10, width: window.width - 90, height: 20)
                p.ink(ScribblePen.roughRoundedRect(pill, radius: 9, seed: 86, wobble: 0.5, outline: true), E.clamp(inner * 2),
                      width: 1.3)
                p.write("aere.example/notes", font: p.font(body: 11, weight: .medium), color: p.nsColor(.inkSecondary),
                        at: CGPoint(x: pill.minX + 12, y: pill.minY + 3), reveal: E.clamp(inner * 2 - 0.3))
                _ = pageScribbles(p, CGRect(x: window.minX + 6, y: window.minY + 38, width: window.width - 12,
                                            height: window.height - 90), seed: 87, progress: inner, picture: true, lines: 3)
                let button = CGRect(x: window.maxX - 132, y: window.maxY - 44, width: 114, height: 28)
                let buttonP = E.lin(t, 3.2, 0.5)
                p.card(button, seed: 88, progress: buttonP, radius: 10, face: p.card, lineWidth: 1.6, shadow: 3, wobble: 0.6)
                if buttonP > 0.6 {
                    p.write("Open in Space", font: p.font(body: 12, weight: .semibold), color: p.nsColor(.ink),
                            at: CGPoint(x: button.minX + 14, y: button.minY + 6), reveal: E.clamp((buttonP - 0.6) * 3))
                }
            }
            p.burst(at: CGPoint(x: window.maxX + 4, y: window.minY + 6), reach: 30, progress: E.lin(t, 2.85, 0.55))
        }
        caption(p, t, title: "Paper Plane catches stray links.",
                body: ["Links from other apps land in a small, quick window.",
                       "Read and close, or send the page to a Space."], start: 0.5)
    }

    // MARK: Done

    static func done(_ p: OnboardingPainter, _ t: Double, state: OnboardingArtState) {
        let center = CGPoint(x: stage.width / 2, y: 214)
        let circle = CGRect(x: center.x - 92, y: center.y - 92, width: 184, height: 184)
        // A paper disc with a checker shadow, then the loop and a big tick, then the burst.
        let disc = E.springSeg(t, 0.1, 0.6)
        if disc > 0.001 {
            let rect = E.scale(circle, disc, about: center)
            let shape = ScribbleBlob(seed: 91).path(in: rect).cgPath
            var move = CGAffineTransform(translationX: 8 * CGFloat(disc), y: 8 * CGFloat(disc))
            if let shifted = shape.copy(using: &move) { p.checker(shifted) }
            p.fill(shape, color: p.card)
        }
        p.loop(circle.insetBy(dx: -4, dy: -4), seed: 92, progress: E.out(t, 0.25, 0.6), width: 3.2)
        p.ink(ScribblePen.checkmark(in: circle.insetBy(dx: 50, dy: 56).offsetBy(dx: -4, dy: 4), seed: 93), E.penSeg(t, 0.7, 0.45),
              width: 9)
        p.burst(at: CGPoint(x: circle.maxX - 6, y: circle.minY + 22), reach: 56, progress: E.lin(t, 1.1, 0.6), width: 3.2)

        caption(p, t, title: "You're all set.",
                body: ["Press ⌘T any time to open a site, search, or run a command.",
                       "⌃Tab flips to recent tabs; ⇧⌘L opens the Library with your Notes, Sketchbooks and Reading List."],
                start: 1.0, titleTop: 352)
        // What was set up, as small inked tags.
        let tags = [state.spaceName.isEmpty ? nil : "Space: \(state.spaceName)", "Search: \(state.searchEngine.displayName)"]
            .compactMap { $0 } + state.summary
        let font = p.font(body: 15, weight: .semibold)
        let widths = tags.map { p.size($0, font: font).width + 34 }
        var x = stage.width / 2 - (widths.reduce(0, +) + CGFloat(max(0, tags.count - 1)) * 14) / 2
        for (index, tag) in tags.enumerated() {
            let local = E.lin(t, 1.9 + Double(index) * 0.14, 0.6)
            let rect = CGRect(x: x, y: 520, width: widths[index], height: 36)
            p.card(rect, seed: 95 + index, progress: local, radius: 13, lineWidth: 1.7, shadow: 3, wobble: 0.6)
            if local > 0.55 {
                p.write(tag, font: font, color: p.nsColor(.ink), at: CGPoint(x: rect.minX + 17, y: rect.minY + 8),
                        reveal: E.clamp((local - 0.55) / 0.45))
            }
            x += widths[index] + 14
        }
    }

    // MARK: Closing flourish

    /// The browser window the paper card turns into: a sketch window (bezel in the chosen Space colour) grows
    /// from the middle of the stage to fill `full` (the whole view, in stage units).
    static func exit(_ p: OnboardingPainter, progress: Double, full: CGRect, state: OnboardingArtState) {
        let start = CGRect(x: 430, y: 150, width: 340, height: 220)
        let grow = E.pen(E.clamp(progress / 0.85))
        let rect = E.lerp(start, full.insetBy(dx: -2, dy: -2), grow)
        let theme = state.spaceTheme
        let shape = ScribblePen.roughRoundedRect(rect, radius: E.lerp(22, 12, grow), seed: 99, wobble: 1.0, outline: false).cgPath
        var move = CGAffineTransform(translationX: 7 * CGFloat(1 - grow), y: 7 * CGFloat(1 - grow))
        if grow < 0.95, let shifted = shape.copy(using: &move) { p.checker(shifted) }
        p.fill(shape, color: theme.face.cgColor(dark: p.dark))
        let ring = E.lerp(11, 8 / max(p.unit, 0.01), grow)
        let inner = rect.insetBy(dx: ring, dy: ring)
        let innerPath = CGPath(roundedRect: inner, cornerWidth: 12, cornerHeight: 12, transform: nil)
        p.fill(innerPath, color: p.paper)
        p.stroke(innerPath, width: 1.6, color: theme.outline.cgColor(dark: p.dark))
        // The sidebar edge and the page card, as in the real window.
        let sidebarX = inner.minX + inner.width * 0.23
        let page = CGRect(x: sidebarX, y: inner.minY + 10, width: inner.maxX - sidebarX - 10, height: inner.height - 20)
        p.ink(ScribblePen.roughRoundedRect(page, radius: 12, seed: 98, wobble: 0.8, outline: true), E.clamp(progress * 1.6),
              width: 2)
        p.ink(ScribblePen.roughRoundedRect(rect, radius: E.lerp(22, 12, grow), seed: 99, wobble: 1.0, outline: true), 1,
              width: 2.6)
    }
}

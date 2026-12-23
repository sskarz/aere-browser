//
//  ScribbleIcons.swift
//  Aere Browser
//
//  Hand-drawn chrome glyphs (back, forward, reload, stop, sidebar, close, plus, lock, archive, folder,
//  disclosure) and the small
//  borderless icon button that carries them. Glyphs are stroked with ScribblePen paths, so they wobble like
//  the rest of the chrome instead of looking like SF Symbols.
//

import AppKit
import SwiftUI

nonisolated enum ScribbleGlyph: String {
    case back, forward, reload, stop, sidebar, close, plus, lock, openLock, archive, folder, disclosureRight, disclosureDown
    // M5: Split View, Peek, Little Arc, find, downloads, reader, site settings, media.
    case swap, unsplit, expand, copy, chevronUp, chevronDown, download, reader, sliders, play, pause, speaker
    case speakerMuted, pip, pipExit
    // M6: Boosts, extensions, Easels.
    case boost, puzzle, easel, pen, text, undo, clip
    // M12d: Translate Page.
    case translate
    // M12f: addresses (a map pin).
    case pin
    // M15a: Split View layout (a box split into a 2 × 2 grid), Space colour eyedropper.
    case splitLayout, eyedropper
    // Settings tabs: a cog, a keyboard, a magnifying glass, browser tabs.
    case gear, keyboard, magnifier, tabs
    // M14: a Note (a sheet of paper with written lines).
    case note
    // M14: a Live Folder (a folder with a small wave of arriving items).
    case feed
    // M16a: the AI settings tab (a big and a small four-point sparkle).
    case sparkle
    // M16b: Group Tabs. (2026-12-17, owner: the broom "doesn't really look like anything that is meant to sort tabs")
    // "Sort Lines": three rows getting shorter, with a small sparkle for the on-device model.
    case sortLines
    // (2026-12-09) Minimize the miniplayer (a short bar at the bottom, as a window's minimize).
    case minimize
    // (M18) The Agents settings tab (a terminal window with a ">_" prompt).
    case terminal
    // (2026-12-13) Aere's agent mark, "Ink tap": a dot and the wavy stroke it starts (it replaced the 2026-12-12 pen
    // nib, which stays as the agent's cursor in the page). The stroke is inked red by the button (`agentTip(in:)`).
    case agent
    // (2026-12-12) The Agent pane's add menu: a photo (a framed hill and sun) and a screenshot (a frame's four corners).
    case photo, screenshot
    // (2026-12-12) The Agent pane's chat history: a hand-drawn clock face with two hands.
    case clock
    // (Media controls 2026-12-13) Previous / next track: a small triangle against a bar.
    case previousTrack, nextTrack
    // (2026-12-14, Library drawer) The footer's Library button (three book spines on a shelf, the third leaning), a
    // Sketchbook (an easel with a squiggle on its board) and Captures (four corner brackets round a circle).
    case library, sketchbook, captures
    // (Managing things) The Library's Reading List (a pair of glasses) and Highlights (a marker over the line it drew).
    case glasses, marker
    // (2026-12-16, project page) Put back beside the chat: two arrows pointing at each other (`expand` points out).
    case collapse
    // ⋯, a thread's menu: three dots.
    case more
    // (Learn Aere) An index card with its red rule's line and two lines of writing.
    case learn

    /// (2026-12-13) The Ink tap mark's stroke inside `rect`: a short wave leaving the dot, in a 24-unit grid centred
    /// on `rect` (y-down). The `.agent` glyph strokes it in ink; `agentTip(in:)` is its red ink.
    /// `seed` gives the hand a little wobble (the Agent button's hello redraws it with new seeds: the line boils).
    static func agentWave(in rect: CGRect, seed: Int = agentMarkSeed) -> CGPath {
        let u = min(rect.width, rect.height) / 24
        let j = CGFloat(((seed % 5) + 5) % 5 - 2) * 0.3
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.midX + x * u, y: rect.midY + y * u) }
        let path = CGMutablePath()
        path.move(to: p(-2.2, 1.2))
        path.addCurve(to: p(3.9, 0.8), control1: p(0.0, -2.6 + j), control2: p(2.0, -2.6 - j))
        path.addCurve(to: p(10.6, 0.0), control1: p(5.8, 4.2 - j), control2: p(8.0, 4.2 + j))
        return path
    }

    /// (2026-12-13) The Ink tap's red stroke inside `rect` as a filled shape (the wave stroked at a marker's weight),
    /// filled with the accent by the Agent button and the page's Ask button.
    static func agentTip(in rect: CGRect, seed: Int = agentMarkSeed) -> CGPath {
        let u = min(rect.width, rect.height) / 24
        return agentWave(in: rect, seed: seed).copy(strokingWithWidth: 3.0 * u, lineCap: .round, lineJoin: .round, miterLimit: 4)
    }

    /// The seed the sidebar's Agent button draws its mark with (`ScribbleIconButton` seeds from its identifier).
    static var agentMarkSeed: Int { AereTheme.seed(for: "aere.agentPaneButton") }

    /// The box the sidebar's Agent button draws its glyph in: its 28 pt frame inset by `ScribbleIconButton.glyphInset`.
    static var agentMarkBox: CGRect {
        let side = ScribbleIconButton.defaultSide - 2 * ScribbleIconButton.glyphInset
        return CGRect(x: 0, y: 0, width: side, height: side)
    }

    /// (2026-12-13, owner: "the ask button doesn't match the branding of the AI button ... they should share the same
    /// asset") Aere's agent mark as inline SVG markup for page UI (the selection popup's Ask button). It is built from
    /// the very paths the sidebar's Agent button draws (`.agent` + `agentTip(in:)`, same seed, same stroke weight for
    /// its size), so there is one nib to change. The ink part strokes `currentColor`; the tip has class `tip` so the
    /// page CSS can fill it with the accent for light and dark. Double quotes only (it sits in a single-quoted JS string).
    static func agentMarkSVG() -> String {
        // Drawn in the very box and stroke the sidebar uses (the scribble's step and wobble are in absolute points, so
        // generating at another size would give a slightly different nib); the viewBox does the scaling.
        let box = agentMarkBox
        let stroke = ScribbleIconButton.defaultLineWidth
        let ink = svgPathData(ScribbleGlyph.agent.path(in: box, seed: agentMarkSeed))
        let tip = svgPathData(agentTip(in: box))
        // Cropped to the mark (about 24 × 8 pt of the 24 pt box) so it reads at text size.
        return "<svg class=\"nib\" viewBox=\"-0.5 7 25 10\" aria-hidden=\"true\" width=\"20\" height=\"8\">"
            + "<path d=\"\(ink)\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"\(stroke)\" "
            + "stroke-linecap=\"round\" stroke-linejoin=\"round\"/>"
            + "<path class=\"tip\" d=\"\(tip)\"/></svg>"
    }

    /// A `CGPath` as SVG path data (`d`), two decimals, locale-independent.
    static func svgPathData(_ path: CGPath) -> String {
        func n(_ v: CGFloat) -> String {
            let s = String(format: "%.2f", Double(v))
            return s == "-0.00" ? "0.00" : s
        }
        func pt(_ p: CGPoint) -> String { "\(n(p.x)) \(n(p.y))" }
        var parts: [String] = []
        path.applyWithBlock { element in
            let e = element.pointee
            switch e.type {
            case .moveToPoint: parts.append("M\(pt(e.points[0]))")
            case .addLineToPoint: parts.append("L\(pt(e.points[0]))")
            case .addQuadCurveToPoint: parts.append("Q\(pt(e.points[0])) \(pt(e.points[1]))")
            case .addCurveToPoint: parts.append("C\(pt(e.points[0])) \(pt(e.points[1])) \(pt(e.points[2]))")
            case .closeSubpath: parts.append("Z")
            @unknown default: break
            }
        }
        return parts.joined(separator: " ")
    }

    /// The glyph's path inside `rect` (y-down).
    func path(in rect: CGRect, seed: Int) -> CGPath {
        let path = CGMutablePath()
        let r = rect
        switch self {
        case .back, .forward:
            let w = r.width * 0.42, h = r.height * 0.72
            let box = CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h)
            var chevron = ScribbleChevronShape(seed: seed).path(in: box).cgPath
            if self == .back {
                var flip = CGAffineTransform(translationX: box.midX, y: 0).scaledBy(x: -1, y: 1).translatedBy(x: -box.midX, y: 0)
                chevron = chevron.copy(using: &flip) ?? chevron
            }
            path.addPath(chevron)
        case .reload:
            // A clockwise arrow: an open loop with a clear gap at the upper right, and the head at the leading end
            // (the top), pointing the way the loop turns. Y-down, so a growing angle runs clockwise on screen.
            let radius = min(r.width, r.height) * 0.3
            let center = CGPoint(x: r.midX, y: r.midY + radius * 0.04)
            let start = -CGFloat.pi * 0.16, end = CGFloat.pi * 1.46
            var points: [CGPoint] = []
            for i in 0...28 {
                let f = CGFloat(i) / 28
                let a = start + (end - start) * f
                let k = 1 + CGFloat(ScribbleNoise.wobble(Double(a), seed: seed)) * 0.04
                points.append(CGPoint(x: center.x + cos(a) * radius * k, y: center.y + sin(a) * radius * k))
            }
            path.addPath(ScribblePen.curve(through: points).cgPath)
            // The head: an open chevron astride the loop's end, its point a little past the end.
            let end0 = points[points.count - 1]
            let tangent = CGPoint(x: -sin(end), y: cos(end)), normal = CGPoint(x: cos(end), y: sin(end))
            let head = radius * 0.6
            let tip = CGPoint(x: end0.x + tangent.x * head * 0.25, y: end0.y + tangent.y * head * 0.25)
            let base = CGPoint(x: tip.x - tangent.x * head, y: tip.y - tangent.y * head)
            let spread = head * (0.6 + CGFloat(ScribbleNoise.wobble(Double(seed), seed: seed)) * 0.04)
            path.move(to: CGPoint(x: base.x + normal.x * spread, y: base.y + normal.y * spread))
            path.addLine(to: tip)
            path.addLine(to: CGPoint(x: base.x - normal.x * spread, y: base.y - normal.y * spread))
        case .stop, .close:
            let s = min(r.width, r.height) * (self == .close ? 0.34 : 0.42)
            path.addPath(ScribblePen.cross(in: CGRect(x: r.midX - s / 2, y: r.midY - s / 2, width: s, height: s), seed: seed).cgPath)
        case .sidebar:
            let box = r.insetBy(dx: r.width * 0.2, dy: r.height * 0.26)
            path.addPath(ScribblePen.roughRoundedRect(box, radius: 2.5, seed: seed, wobble: 0.35, outline: true).cgPath)
            let x = box.minX + box.width * 0.36
            ScribblePen.stroke(path, CGPoint(x: x, y: box.minY + 0.5), CGPoint(x: x, y: box.maxY - 0.5), seed: seed &+ 3)
        case .minimize:
            let s = min(r.width, r.height) * 0.42
            let y = r.midY + s * 0.32
            ScribblePen.stroke(path, CGPoint(x: r.midX - s / 2, y: y), CGPoint(x: r.midX + s / 2, y: y), seed: seed, wobble: 0.3)
        case .plus:
            let s = min(r.width, r.height) * 0.46
            ScribblePen.stroke(path, CGPoint(x: r.midX - s / 2, y: r.midY), CGPoint(x: r.midX + s / 2, y: r.midY), seed: seed, wobble: 0.35)
            ScribblePen.stroke(path, CGPoint(x: r.midX, y: r.midY - s / 2), CGPoint(x: r.midX, y: r.midY + s / 2), seed: seed &+ 1, wobble: 0.35)
        case .lock, .openLock:
            let w = r.width * 0.5, h = r.height * 0.36
            let body = CGRect(x: r.midX - w / 2, y: r.maxY - h - r.height * 0.14, width: w, height: h)
            path.addPath(ScribblePen.roughRoundedRect(body, radius: 1.5, seed: seed, wobble: 0.3, outline: true).cgPath)
            let shackleW = w * 0.62
            let left = body.midX - shackleW / 2, right = body.midX + shackleW / 2
            let top = body.minY - h * 0.95
            path.move(to: CGPoint(x: left, y: body.minY))
            path.addLine(to: CGPoint(x: left, y: top + shackleW / 2))
            path.addArc(center: CGPoint(x: body.midX, y: top + shackleW / 2), radius: shackleW / 2,
                        startAngle: .pi, endAngle: 0, clockwise: false)
            path.addLine(to: CGPoint(x: right, y: self == .lock ? body.minY : top + shackleW * 0.75))
        case .archive:
            // A lidded box with a slot handle.
            let w = r.width * 0.62, h = r.height * 0.44
            let box = CGRect(x: r.midX - w / 2, y: r.midY - h / 2 + r.height * 0.08, width: w, height: h)
            path.addPath(ScribblePen.roughRoundedRect(box, radius: 1.5, seed: seed, wobble: 0.3, outline: true).cgPath)
            let lid = CGRect(x: box.minX - w * 0.08, y: box.minY - r.height * 0.14, width: w * 1.16, height: r.height * 0.14)
            path.addPath(ScribblePen.roughRoundedRect(lid, radius: 1.2, seed: seed &+ 1, wobble: 0.3, outline: true).cgPath)
            let slotY = box.minY + h * 0.32
            ScribblePen.stroke(path, CGPoint(x: box.midX - w * 0.16, y: slotY), CGPoint(x: box.midX + w * 0.16, y: slotY), seed: seed &+ 2, wobble: 0.2)
        case .folder:
            let w = r.width * 0.66, h = r.height * 0.46
            let body = CGRect(x: r.midX - w / 2, y: r.midY - h / 2 + r.height * 0.06, width: w, height: h)
            path.addPath(ScribblePen.roughRoundedRect(body, radius: 1.8, seed: seed, wobble: 0.3, outline: true).cgPath)
            let tabTop = body.minY - r.height * 0.1
            path.move(to: CGPoint(x: body.minX + 0.5, y: body.minY + 1))
            path.addLine(to: CGPoint(x: body.minX + 0.5, y: tabTop))
            path.addLine(to: CGPoint(x: body.minX + w * 0.36, y: tabTop))
            path.addLine(to: CGPoint(x: body.minX + w * 0.46, y: body.minY))
        case .sparkle:
            func star(_ center: CGPoint, _ radius: CGFloat, _ k: Int) {
                let tips = [CGPoint(x: center.x, y: center.y - radius), CGPoint(x: center.x + radius, y: center.y),
                            CGPoint(x: center.x, y: center.y + radius), CGPoint(x: center.x - radius, y: center.y)]
                let wob = 1 + CGFloat(ScribbleNoise.wobble(Double(k), seed: seed)) * 0.05
                path.move(to: tips[0])
                for i in 0..<4 {
                    let next = tips[(i + 1) % 4]
                    let control = CGPoint(x: center.x + (tips[i].x + next.x - 2 * center.x) * 0.16 * wob,
                                          y: center.y + (tips[i].y + next.y - 2 * center.y) * 0.16 * wob)
                    path.addQuadCurve(to: next, control: control)
                }
            }
            let s = min(r.width, r.height)
            star(CGPoint(x: r.midX - s * 0.08, y: r.midY + s * 0.06), s * 0.3, 1)
            star(CGPoint(x: r.midX + s * 0.26, y: r.midY - s * 0.24), s * 0.13, 2)
        case .sortLines:
            // Three rows getting shorter (left-aligned, the "sort" sign) and a four-point sparkle in the corner they leave.
            let s = min(r.width, r.height)
            let u = s / 24
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.midX + (x - 12) * u, y: r.midY + (y - 12) * u) }
            ScribblePen.stroke(path, p(4, 6.5), p(18, 6.5), seed: seed)
            ScribblePen.stroke(path, p(4, 11.5), p(14, 11.5), seed: seed &+ 1)
            ScribblePen.stroke(path, p(4, 16.5), p(10, 16.5), seed: seed &+ 2)
            let center = p(17.6, 16.6), radius = 3.6 * u
            let tips = [CGPoint(x: center.x, y: center.y - radius), CGPoint(x: center.x + radius, y: center.y),
                        CGPoint(x: center.x, y: center.y + radius), CGPoint(x: center.x - radius, y: center.y)]
            path.move(to: tips[0])
            for i in 0..<4 {
                let next = tips[(i + 1) % 4]
                path.addQuadCurve(to: next, control: CGPoint(x: center.x + (tips[i].x + next.x - 2 * center.x) * 0.16,
                                                             y: center.y + (tips[i].y + next.y - 2 * center.y) * 0.16))
            }
        case .feed:
            let w = r.width * 0.66, h = r.height * 0.46
            let body = CGRect(x: r.midX - w / 2, y: r.midY - h / 2 + r.height * 0.06, width: w, height: h)
            path.addPath(ScribblePen.roughRoundedRect(body, radius: 1.8, seed: seed, wobble: 0.3, outline: true).cgPath)
            let tabTop = body.minY - r.height * 0.1
            path.move(to: CGPoint(x: body.minX + 0.5, y: body.minY + 1))
            path.addLine(to: CGPoint(x: body.minX + 0.5, y: tabTop))
            path.addLine(to: CGPoint(x: body.minX + w * 0.36, y: tabTop))
            path.addLine(to: CGPoint(x: body.minX + w * 0.46, y: body.minY))
            // A wave running through the folder: items arriving.
            var wave: [CGPoint] = []
            for i in 0...14 {
                let t = CGFloat(i) / 14
                wave.append(CGPoint(x: body.minX + w * 0.18 + t * w * 0.64,
                                    y: body.midY + sin(t * 2 * .pi) * h * 0.2))
            }
            path.addPath(ScribblePen.curve(through: wave).cgPath)
        case .disclosureRight, .disclosureDown:
            let s = min(r.width, r.height) * 0.36
            let box = CGRect(x: r.midX - s * 0.4, y: r.midY - s / 2, width: s * 0.8, height: s)
            var chevron = ScribbleChevronShape(seed: seed).path(in: box).cgPath
            if self == .disclosureDown {
                var turn = CGAffineTransform(translationX: box.midX, y: box.midY).rotated(by: .pi / 2)
                    .translatedBy(x: -box.midX, y: -box.midY)
                chevron = chevron.copy(using: &turn) ?? chevron
            }
            path.addPath(chevron)
        case .swap:
            // Two arrows passing each other: → on top, ← below.
            let w = r.width * 0.56, h = r.height * 0.18
            let left = r.midX - w / 2, right = r.midX + w / 2
            let top = r.midY - h, bottom = r.midY + h
            ScribblePen.stroke(path, CGPoint(x: left, y: top), CGPoint(x: right, y: top), seed: seed)
            path.move(to: CGPoint(x: right - h, y: top - h * 0.8)); path.addLine(to: CGPoint(x: right, y: top))
            path.addLine(to: CGPoint(x: right - h, y: top + h * 0.8))
            ScribblePen.stroke(path, CGPoint(x: right, y: bottom), CGPoint(x: left, y: bottom), seed: seed &+ 1)
            path.move(to: CGPoint(x: left + h, y: bottom - h * 0.8)); path.addLine(to: CGPoint(x: left, y: bottom))
            path.addLine(to: CGPoint(x: left + h, y: bottom + h * 0.8))
        case .splitLayout:
            // A box split into four panes (the layouts: side by side, stacked, grid).
            let box = r.insetBy(dx: r.width * 0.2, dy: r.height * 0.24)
            path.addPath(ScribblePen.roughRoundedRect(box, radius: 2.5, seed: seed, wobble: 0.35, outline: true).cgPath)
            ScribblePen.stroke(path, CGPoint(x: box.midX, y: box.minY + 1), CGPoint(x: box.midX, y: box.maxY - 1), seed: seed &+ 2)
            ScribblePen.stroke(path, CGPoint(x: box.minX + 1, y: box.midY), CGPoint(x: box.maxX - 1, y: box.midY), seed: seed &+ 3)
        case .eyedropper:
            // A pipette: a slanted barrel from the lower left to a bulb at the upper right, and a drop at the tip.
            let s = min(r.width, r.height)
            let tip = CGPoint(x: r.midX - s * 0.28, y: r.midY + s * 0.28)
            let neck = CGPoint(x: r.midX + s * 0.12, y: r.midY - s * 0.12)
            let w = s * 0.07
            ScribblePen.stroke(path, CGPoint(x: tip.x - w, y: tip.y - w), CGPoint(x: neck.x - w, y: neck.y - w), seed: seed)
            ScribblePen.stroke(path, CGPoint(x: tip.x + w, y: tip.y + w), CGPoint(x: neck.x + w, y: neck.y + w), seed: seed &+ 1)
            ScribblePen.stroke(path, CGPoint(x: neck.x - w * 2.4, y: neck.y - w * 0.4), CGPoint(x: neck.x + w * 0.4, y: neck.y + w * 2.4),
                               seed: seed &+ 2)
            let bulb = CGRect(x: neck.x + w * 0.2, y: neck.y - s * 0.26, width: s * 0.24, height: s * 0.24)
            path.addPath(ScribblePen.loop(in: bulb, seed: seed &+ 3, extraTurn: 0.08, tilt: 0, drift: 0.02, wobble: 0.05).cgPath)
            path.addEllipse(in: CGRect(x: tip.x - s * 0.06, y: tip.y + s * 0.04, width: s * 0.08, height: s * 0.08))
        case .unsplit:
            // A two-pane box whose middle line is crossed out → one pane.
            let box = r.insetBy(dx: r.width * 0.2, dy: r.height * 0.26)
            path.addPath(ScribblePen.roughRoundedRect(box, radius: 2.5, seed: seed, wobble: 0.35, outline: true).cgPath)
            ScribblePen.stroke(path, CGPoint(x: box.midX, y: box.minY + 1), CGPoint(x: box.midX, y: box.maxY - 1), seed: seed &+ 2)
            ScribblePen.stroke(path, CGPoint(x: box.midX - 3, y: box.midY - 3), CGPoint(x: box.midX + 3, y: box.midY + 3), seed: seed &+ 3)
        case .expand:
            // Arrows to opposite corners.
            let s = min(r.width, r.height) * 0.26
            let a = CGPoint(x: r.midX + s, y: r.midY - s), b = CGPoint(x: r.midX - s, y: r.midY + s)
            ScribblePen.stroke(path, CGPoint(x: r.midX + 1, y: r.midY - 1), a, seed: seed)
            path.move(to: CGPoint(x: a.x - s * 0.8, y: a.y)); path.addLine(to: a); path.addLine(to: CGPoint(x: a.x, y: a.y + s * 0.8))
            ScribblePen.stroke(path, CGPoint(x: r.midX - 1, y: r.midY + 1), b, seed: seed &+ 1)
            path.move(to: CGPoint(x: b.x + s * 0.8, y: b.y)); path.addLine(to: b); path.addLine(to: CGPoint(x: b.x, y: b.y - s * 0.8))
        case .collapse:
            let s = min(r.width, r.height) * 0.26, gap = s * 0.28
            let a = CGPoint(x: r.midX + gap, y: r.midY - gap), b = CGPoint(x: r.midX - gap, y: r.midY + gap)
            ScribblePen.stroke(path, CGPoint(x: r.midX + s * 1.15, y: r.midY - s * 1.15), a, seed: seed)
            path.move(to: CGPoint(x: a.x + s * 0.8, y: a.y)); path.addLine(to: a); path.addLine(to: CGPoint(x: a.x, y: a.y - s * 0.8))
            ScribblePen.stroke(path, CGPoint(x: r.midX - s * 1.15, y: r.midY + s * 1.15), b, seed: seed &+ 1)
            path.move(to: CGPoint(x: b.x - s * 0.8, y: b.y)); path.addLine(to: b); path.addLine(to: CGPoint(x: b.x, y: b.y + s * 0.8))
        case .more:
            for (n, dx) in [-1.0, 0, 1].enumerated() {
                let c = CGPoint(x: r.midX + dx * r.width * 0.2, y: r.midY + CGFloat(ScribblePen.jitter(seed, n)) * 0.4)
                path.addEllipse(in: CGRect(x: c.x - 0.6, y: c.y - 0.6, width: 1.2, height: 1.2))
            }
        case .copy:
            let w = r.width * 0.38, h = r.height * 0.46
            let back = CGRect(x: r.midX - w * 0.75, y: r.midY - h * 0.7, width: w, height: h)
            let front = back.offsetBy(dx: w * 0.45, dy: h * 0.4)
            path.addPath(ScribblePen.roughRoundedRect(back, radius: 1.8, seed: seed, wobble: 0.3, outline: true).cgPath)
            path.addPath(ScribblePen.roughRoundedRect(front, radius: 1.8, seed: seed &+ 1, wobble: 0.3, outline: true).cgPath)
        case .chevronUp, .chevronDown:
            let s = min(r.width, r.height) * 0.36
            let box = CGRect(x: r.midX - s * 0.4, y: r.midY - s / 2, width: s * 0.8, height: s)
            var chevron = ScribbleChevronShape(seed: seed).path(in: box).cgPath
            var turn = CGAffineTransform(translationX: box.midX, y: box.midY)
                .rotated(by: self == .chevronDown ? .pi / 2 : -.pi / 2).translatedBy(x: -box.midX, y: -box.midY)
            chevron = chevron.copy(using: &turn) ?? chevron
            path.addPath(chevron)
        case .download:
            let h = r.height * 0.5
            let top = r.midY - h / 2 - r.height * 0.06
            ScribblePen.stroke(path, CGPoint(x: r.midX, y: top), CGPoint(x: r.midX, y: top + h), seed: seed)
            let tip = CGPoint(x: r.midX, y: top + h)
            path.move(to: CGPoint(x: tip.x - h * 0.32, y: tip.y - h * 0.32)); path.addLine(to: tip)
            path.addLine(to: CGPoint(x: tip.x + h * 0.32, y: tip.y - h * 0.32))
            let trayY = tip.y + r.height * 0.1
            ScribblePen.stroke(path, CGPoint(x: r.midX - r.width * 0.26, y: trayY), CGPoint(x: r.midX + r.width * 0.26, y: trayY),
                               seed: seed &+ 1)
        case .reader:
            // A page of text lines.
            let w = r.width * 0.5
            for i in 0..<4 {
                let y = r.midY - r.height * 0.21 + CGFloat(i) * r.height * 0.14
                let width = i == 3 ? w * 0.6 : w
                ScribblePen.stroke(path, CGPoint(x: r.midX - w / 2, y: y), CGPoint(x: r.midX - w / 2 + width, y: y), seed: seed &+ i)
            }
        case .sliders:
            let w = r.width * 0.52
            for (i, knob) in [0.3, 0.68].enumerated() {
                let y = r.midY + (i == 0 ? -1 : 1) * r.height * 0.13
                ScribblePen.stroke(path, CGPoint(x: r.midX - w / 2, y: y), CGPoint(x: r.midX + w / 2, y: y), seed: seed &+ i)
                let x = r.midX - w / 2 + w * CGFloat(knob)
                path.addEllipse(in: CGRect(x: x - 2.4, y: y - 2.4, width: 4.8, height: 4.8))
            }
        case .play:
            let s = min(r.width, r.height) * 0.42
            path.move(to: CGPoint(x: r.midX - s * 0.36, y: r.midY - s / 2))
            path.addLine(to: CGPoint(x: r.midX + s * 0.5, y: r.midY))
            path.addLine(to: CGPoint(x: r.midX - s * 0.36, y: r.midY + s / 2))
            path.closeSubpath()
        case .previousTrack, .nextTrack:
            let s = min(r.width, r.height) * 0.36
            let dir: CGFloat = self == .nextTrack ? 1 : -1
            let tip = CGPoint(x: r.midX + dir * s * 0.32, y: r.midY)
            path.move(to: CGPoint(x: r.midX - dir * s * 0.5, y: r.midY - s / 2))
            path.addLine(to: tip)
            path.addLine(to: CGPoint(x: r.midX - dir * s * 0.5, y: r.midY + s / 2))
            path.closeSubpath()
            ScribblePen.stroke(path, CGPoint(x: tip.x + dir * s * 0.16, y: r.midY - s / 2),
                               CGPoint(x: tip.x + dir * s * 0.16, y: r.midY + s / 2), seed: seed)
        case .pause:
            let s = min(r.width, r.height) * 0.4
            ScribblePen.stroke(path, CGPoint(x: r.midX - s * 0.25, y: r.midY - s / 2), CGPoint(x: r.midX - s * 0.25, y: r.midY + s / 2), seed: seed)
            ScribblePen.stroke(path, CGPoint(x: r.midX + s * 0.25, y: r.midY - s / 2), CGPoint(x: r.midX + s * 0.25, y: r.midY + s / 2), seed: seed &+ 1)
        case .speaker, .speakerMuted:
            let s = min(r.width, r.height) * 0.42
            let x0 = r.midX - s * 0.55
            path.move(to: CGPoint(x: x0, y: r.midY - s * 0.18))
            path.addLine(to: CGPoint(x: x0 + s * 0.3, y: r.midY - s * 0.18))
            path.addLine(to: CGPoint(x: x0 + s * 0.62, y: r.midY - s * 0.5))
            path.addLine(to: CGPoint(x: x0 + s * 0.62, y: r.midY + s * 0.5))
            path.addLine(to: CGPoint(x: x0 + s * 0.3, y: r.midY + s * 0.18))
            path.addLine(to: CGPoint(x: x0, y: r.midY + s * 0.18))
            path.closeSubpath()
            let x1 = x0 + s * 0.85
            if self == .speaker {
                path.addArc(center: CGPoint(x: x1 - s * 0.1, y: r.midY), radius: s * 0.32, startAngle: -.pi / 3,
                            endAngle: .pi / 3, clockwise: false)
            } else {
                ScribblePen.stroke(path, CGPoint(x: x1, y: r.midY - s * 0.22), CGPoint(x: x1 + s * 0.42, y: r.midY + s * 0.22), seed: seed)
                ScribblePen.stroke(path, CGPoint(x: x1, y: r.midY + s * 0.22), CGPoint(x: x1 + s * 0.42, y: r.midY - s * 0.22), seed: seed &+ 1)
            }
        case .boost:
            // A lightning bolt.
            let s = min(r.width, r.height) * 0.5
            path.move(to: CGPoint(x: r.midX + s * 0.18, y: r.midY - s * 0.62))
            path.addLine(to: CGPoint(x: r.midX - s * 0.3, y: r.midY + s * 0.08))
            path.addLine(to: CGPoint(x: r.midX + s * 0.04, y: r.midY + s * 0.08))
            path.addLine(to: CGPoint(x: r.midX - s * 0.16, y: r.midY + s * 0.62))
            path.addLine(to: CGPoint(x: r.midX + s * 0.32, y: r.midY - s * 0.1))
            path.addLine(to: CGPoint(x: r.midX - s * 0.02, y: r.midY - s * 0.1))
            path.closeSubpath()
        case .puzzle:
            // A puzzle piece: a square with a knob on top and on the right.
            let s = min(r.width, r.height) * 0.4
            let box = CGRect(x: r.midX - s / 2 - 1, y: r.midY - s / 2 + 1, width: s, height: s)
            path.addPath(ScribblePen.roughRoundedRect(box, radius: 1.6, seed: seed, wobble: 0.3, outline: true).cgPath)
            let k = s * 0.32
            path.addEllipse(in: CGRect(x: box.midX - k / 2, y: box.minY - k * 0.8, width: k, height: k))
            path.addEllipse(in: CGRect(x: box.maxX - k * 0.2, y: box.midY - k / 2, width: k, height: k))
        case .easel:
            // A board on two legs.
            let w = r.width * 0.52, h = r.height * 0.36
            let board = CGRect(x: r.midX - w / 2, y: r.midY - h * 0.85, width: w, height: h)
            path.addPath(ScribblePen.roughRoundedRect(board, radius: 1.5, seed: seed, wobble: 0.3, outline: true).cgPath)
            ScribblePen.stroke(path, CGPoint(x: board.midX - w * 0.2, y: board.maxY), CGPoint(x: board.midX - w * 0.36, y: r.midY + r.height * 0.3), seed: seed &+ 1)
            ScribblePen.stroke(path, CGPoint(x: board.midX + w * 0.2, y: board.maxY), CGPoint(x: board.midX + w * 0.36, y: r.midY + r.height * 0.3), seed: seed &+ 2)
        case .learn:
            let w = r.width * 0.62, h = r.height * 0.46
            let card = CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h)
            path.addPath(ScribblePen.roughRoundedRect(card, radius: 1.8, seed: seed, wobble: 0.3, outline: true).cgPath)
            for (line, reach) in [1, 0.7, 0.5].enumerated() {
                let y = card.minY + h * (0.32 + 0.22 * CGFloat(line)), inset = line == 0 ? 0 : w * 0.16
                ScribblePen.stroke(path, CGPoint(x: card.minX + inset, y: y), CGPoint(x: card.minX + w * reach, y: y), seed: seed &+ line &+ 3)
            }
        case .note:
            // A page with a folded corner and three written lines.
            let w = r.width * 0.42, h = r.height * 0.56
            let page = CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h)
            path.addPath(ScribblePen.roughRoundedRect(page, radius: 1.8, seed: seed, wobble: 0.3, outline: true).cgPath)
            for line in 0..<3 {
                let y = page.minY + h * (0.32 + 0.22 * CGFloat(line))
                let end = line == 2 ? page.midX : page.maxX - w * 0.2
                ScribblePen.stroke(path, CGPoint(x: page.minX + w * 0.2, y: y), CGPoint(x: end, y: y), seed: seed &+ line &+ 3)
            }
        case .pen:
            // A pen nib leaning right with a squiggle.
            let s = min(r.width, r.height) * 0.5
            ScribblePen.stroke(path, CGPoint(x: r.midX + s * 0.45, y: r.midY - s * 0.55), CGPoint(x: r.midX - s * 0.25, y: r.midY + s * 0.15), seed: seed)
            ScribblePen.stroke(path, CGPoint(x: r.midX + s * 0.62, y: r.midY - s * 0.38), CGPoint(x: r.midX - s * 0.08, y: r.midY + s * 0.32), seed: seed &+ 1)
            path.move(to: CGPoint(x: r.midX - s * 0.25, y: r.midY + s * 0.15))
            path.addLine(to: CGPoint(x: r.midX - s * 0.38, y: r.midY + s * 0.45))
            path.addLine(to: CGPoint(x: r.midX - s * 0.08, y: r.midY + s * 0.32))
        case .text:
            // A hand-drawn "T".
            let s = min(r.width, r.height) * 0.42
            ScribblePen.stroke(path, CGPoint(x: r.midX - s / 2, y: r.midY - s / 2), CGPoint(x: r.midX + s / 2, y: r.midY - s / 2), seed: seed)
            ScribblePen.stroke(path, CGPoint(x: r.midX, y: r.midY - s / 2), CGPoint(x: r.midX, y: r.midY + s / 2), seed: seed &+ 1)
        case .undo:
            // A hook arrow curling back to the left.
            let radius = min(r.width, r.height) * 0.22
            let center = CGPoint(x: r.midX + radius * 0.3, y: r.midY + radius * 0.2)
            path.addArc(center: center, radius: radius, startAngle: .pi / 2, endAngle: -.pi / 2, clockwise: false)
            let start = CGPoint(x: center.x, y: center.y - radius)
            path.move(to: start)
            path.addLine(to: CGPoint(x: start.x - radius * 1.2, y: start.y))
            path.move(to: CGPoint(x: start.x - radius * 0.75, y: start.y - radius * 0.45))
            path.addLine(to: CGPoint(x: start.x - radius * 1.2, y: start.y))
            path.addLine(to: CGPoint(x: start.x - radius * 0.75, y: start.y + radius * 0.45))
        case .clip:
            // A paper clip.
            let w = r.width * 0.2, h = r.height * 0.5
            let outer = CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h)
            path.addPath(ScribblePen.roughRoundedRect(outer, radius: w / 2, seed: seed, wobble: 0.2, outline: true).cgPath)
            let inner = outer.insetBy(dx: w * 0.28, dy: h * 0.18).offsetBy(dx: 0, dy: h * 0.1)
            path.addPath(ScribblePen.roughRoundedRect(inner, radius: inner.width / 2, seed: seed &+ 1, wobble: 0.2, outline: true).cgPath)
        case .pin:
            // A map pin: a round head that narrows to a point, with a small ring inside.
            let s = min(r.width, r.height)
            let head = CGPoint(x: r.midX, y: r.midY - s * 0.12)
            let radius = s * 0.24
            let tip = CGPoint(x: r.midX, y: r.midY + s * 0.36)
            path.addArc(center: head, radius: radius, startAngle: .pi * 0.8, endAngle: .pi * 0.2, clockwise: false)
            ScribblePen.stroke(path, CGPoint(x: head.x + radius * cos(.pi * 0.2), y: head.y + radius * sin(.pi * 0.2)), tip, seed: seed)
            ScribblePen.stroke(path, tip, CGPoint(x: head.x + radius * cos(.pi * 0.8), y: head.y + radius * sin(.pi * 0.8)),
                               seed: seed &+ 1)
            path.addEllipse(in: CGRect(x: head.x - s * 0.08, y: head.y - s * 0.08, width: s * 0.16, height: s * 0.16))
        case .translate:
            // A hand-drawn "A" at the top left and a small "文" at the bottom right, joined by a curved arrow.
            let s = min(r.width, r.height)
            let a = CGRect(x: r.midX - s * 0.34, y: r.midY - s * 0.3, width: s * 0.3, height: s * 0.36)
            ScribblePen.stroke(path, CGPoint(x: a.minX, y: a.maxY), CGPoint(x: a.midX, y: a.minY), seed: seed)
            ScribblePen.stroke(path, CGPoint(x: a.midX, y: a.minY), CGPoint(x: a.maxX, y: a.maxY), seed: seed &+ 1)
            ScribblePen.stroke(path, CGPoint(x: a.minX + a.width * 0.24, y: a.midY + a.height * 0.18),
                               CGPoint(x: a.maxX - a.width * 0.24, y: a.midY + a.height * 0.18), seed: seed &+ 2)
            let b = CGRect(x: r.midX + s * 0.02, y: r.midY + s * 0.0, width: s * 0.3, height: s * 0.3)
            // 文: a dot, a bar, and two crossing strokes.
            ScribblePen.stroke(path, CGPoint(x: b.midX, y: b.minY - s * 0.03), CGPoint(x: b.midX + s * 0.02, y: b.minY + s * 0.04),
                               seed: seed &+ 3)
            ScribblePen.stroke(path, CGPoint(x: b.minX, y: b.minY + s * 0.08), CGPoint(x: b.maxX, y: b.minY + s * 0.08), seed: seed &+ 4)
            ScribblePen.stroke(path, CGPoint(x: b.minX + b.width * 0.18, y: b.minY + s * 0.1), CGPoint(x: b.maxX, y: b.maxY),
                               seed: seed &+ 5)
            ScribblePen.stroke(path, CGPoint(x: b.maxX - b.width * 0.18, y: b.minY + s * 0.1), CGPoint(x: b.minX, y: b.maxY),
                               seed: seed &+ 6)
            // The arrow from the "A" round to the "文".
            path.move(to: CGPoint(x: a.maxX + s * 0.02, y: a.minY - s * 0.02))
            path.addQuadCurve(to: CGPoint(x: b.maxX - s * 0.02, y: b.minY - s * 0.12),
                              control: CGPoint(x: b.maxX, y: a.minY - s * 0.06))
            let tip = CGPoint(x: b.maxX - s * 0.02, y: b.minY - s * 0.12)
            path.move(to: CGPoint(x: tip.x - s * 0.07, y: tip.y - s * 0.03)); path.addLine(to: tip)
            path.addLine(to: CGPoint(x: tip.x + s * 0.03, y: tip.y - s * 0.07))
        case .gear:
            // A cog: a wobbling toothed ring around a small hub.
            let radius = min(r.width, r.height) * 0.3
            let center = CGPoint(x: r.midX, y: r.midY)
            var points: [CGPoint] = []
            let steps = 64
            for i in 0...steps {
                let a = CGFloat(i) / CGFloat(steps) * 2 * .pi
                let tooth: CGFloat = sin(a * 8) > 0.15 ? 1.32 : 1.0
                let k = tooth * (1 + CGFloat(ScribbleNoise.wobble(Double(a), seed: seed)) * 0.03)
                points.append(CGPoint(x: center.x + cos(a) * radius * k, y: center.y + sin(a) * radius * k))
            }
            path.addPath(ScribblePen.curve(through: points).cgPath)
            path.addEllipse(in: CGRect(x: center.x - radius * 0.38, y: center.y - radius * 0.38, width: radius * 0.76,
                                       height: radius * 0.76))
        case .keyboard:
            let box = r.insetBy(dx: r.width * 0.14, dy: r.height * 0.27)
            path.addPath(ScribblePen.roughRoundedRect(box, radius: 2.5, seed: seed, wobble: 0.3, outline: true).cgPath)
            for row in 0..<2 {
                let y = box.minY + box.height * (row == 0 ? 0.32 : 0.55)
                for i in 0..<4 {
                    let x = box.minX + box.width * (0.17 + 0.2 * CGFloat(i)) + (row == 1 ? box.width * 0.05 : 0)
                    path.addEllipse(in: CGRect(x: x - 0.9, y: y - 0.9, width: 1.8, height: 1.8))
                }
            }
            ScribblePen.stroke(path, CGPoint(x: box.minX + box.width * 0.28, y: box.maxY - box.height * 0.2),
                               CGPoint(x: box.maxX - box.width * 0.28, y: box.maxY - box.height * 0.2), seed: seed &+ 3)
        case .terminal:
            let box = r.insetBy(dx: r.width * 0.16, dy: r.height * 0.22)
            path.addPath(ScribblePen.roughRoundedRect(box, radius: 2.5, seed: seed, wobble: 0.3, outline: true).cgPath)
            let left = box.minX + box.width * 0.2, mid = box.minY + box.height * 0.5
            ScribblePen.stroke(path, CGPoint(x: left, y: mid - box.height * 0.18), CGPoint(x: left + box.width * 0.16, y: mid),
                               seed: seed &+ 1)
            ScribblePen.stroke(path, CGPoint(x: left + box.width * 0.16, y: mid), CGPoint(x: left, y: mid + box.height * 0.18),
                               seed: seed &+ 2)
            ScribblePen.stroke(path, CGPoint(x: left + box.width * 0.3, y: mid + box.height * 0.2),
                               CGPoint(x: left + box.width * 0.58, y: mid + box.height * 0.2), seed: seed &+ 3)
        case .agent:
            // (2026-12-13, footer redesign) Ink tap: a dot where the pen lands and the short wavy stroke it starts. The
            // dot is three rings drawn tight enough to read as solid ink; the stroke is the same wave `agentTip(in:)`
            // inks red, so where the glyph is drawn in one colour (a sidebar row, the Command Bar) it still reads.
            let u = min(r.width, r.height) / 24
            for radius in [3.0, 1.8, 0.7] {
                path.addEllipse(in: CGRect(x: r.midX + (-8 - radius) * u, y: r.midY + (0.3 - radius) * u,
                                           width: 2 * radius * u, height: 2 * radius * u))
            }
            path.addPath(ScribbleGlyph.agentWave(in: r, seed: seed))
        case .photo:
            let s = min(r.width, r.height)
            let frame = CGRect(x: r.midX - s * 0.34, y: r.midY - s * 0.26, width: s * 0.68, height: s * 0.52)
            path.addPath(ScribblePen.roughRoundedRect(frame, radius: s * 0.06, seed: seed, wobble: 0.3, outline: true).cgPath)
            // A hill rising from the bottom left, and a small sun.
            path.move(to: CGPoint(x: frame.minX + s * 0.04, y: frame.maxY - s * 0.06))
            path.addQuadCurve(to: CGPoint(x: frame.midX + s * 0.02, y: frame.maxY - s * 0.07),
                              control: CGPoint(x: frame.minX + s * 0.2, y: frame.midY - s * 0.06))
            path.move(to: CGPoint(x: frame.midX - s * 0.06, y: frame.maxY - s * 0.12))
            path.addQuadCurve(to: CGPoint(x: frame.maxX - s * 0.04, y: frame.maxY - s * 0.06),
                              control: CGPoint(x: frame.midX + s * 0.14, y: frame.midY))
            let sun = s * 0.1
            path.addEllipse(in: CGRect(x: frame.maxX - s * 0.2, y: frame.minY + s * 0.08, width: sun, height: sun))
        case .screenshot:
            // Four corner brackets around a small dot (what's on screen now).
            let s = min(r.width, r.height)
            let box = CGRect(x: r.midX - s * 0.34, y: r.midY - s * 0.28, width: s * 0.68, height: s * 0.56)
            let arm = s * 0.16
            let corners: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [(box.minX, box.minY, 1, 1), (box.maxX, box.minY, -1, 1),
                                                                    (box.minX, box.maxY, 1, -1), (box.maxX, box.maxY, -1, -1)]
            for (i, corner) in corners.enumerated() {
                let p = CGPoint(x: corner.0, y: corner.1)
                ScribblePen.stroke(path, CGPoint(x: p.x + arm * corner.2, y: p.y), p, seed: seed &+ i, wobble: 0.15)
                ScribblePen.stroke(path, p, CGPoint(x: p.x, y: p.y + arm * corner.3), seed: seed &+ i &+ 7, wobble: 0.15)
            }
            let dot = s * 0.12
            path.addEllipse(in: CGRect(x: box.midX - dot / 2, y: box.midY - dot / 2, width: dot, height: dot))
        case .library:
            // Three spines standing on a shelf line; the third leans on the second.
            let s = min(r.width, r.height)
            let shelfY = r.midY + s * 0.3
            ScribblePen.stroke(path, CGPoint(x: r.midX - s * 0.36, y: shelfY), CGPoint(x: r.midX + s * 0.36, y: shelfY),
                               seed: seed, wobble: 0.3)
            let spineW = s * 0.13
            let spines: [(x: CGFloat, h: CGFloat)] = [(r.midX - s * 0.27, s * 0.5), (r.midX - s * 0.1, s * 0.58)]
            for (i, spine) in spines.enumerated() {
                let box = CGRect(x: spine.x, y: shelfY - spine.h, width: spineW, height: spine.h)
                path.addPath(ScribblePen.roughRoundedRect(box, radius: 1.2, seed: seed &+ i &+ 1, wobble: 0.25,
                                                          outline: true).cgPath)
                ScribblePen.stroke(path, CGPoint(x: box.minX + 1.2, y: box.minY + spine.h * 0.24),
                                   CGPoint(x: box.maxX - 1.2, y: box.minY + spine.h * 0.24), seed: seed &+ i &+ 5, wobble: 0.1)
            }
            // The leaning one: its foot on the shelf, its top against the second spine.
            let foot = CGPoint(x: r.midX + s * 0.28, y: shelfY)
            let top = CGPoint(x: r.midX + s * 0.05 + spineW, y: shelfY - s * 0.5)
            let dx = (top.x - foot.x), dy = (top.y - foot.y)
            let len = max(0.001, hypot(dx, dy))
            let nx = -dy / len * spineW, ny = dx / len * spineW
            let a = foot, b = top, c = CGPoint(x: top.x + nx, y: top.y + ny), d = CGPoint(x: foot.x + nx, y: foot.y + ny)
            ScribblePen.stroke(path, a, b, seed: seed &+ 7, wobble: 0.2)
            ScribblePen.stroke(path, b, c, seed: seed &+ 8, wobble: 0.15)
            ScribblePen.stroke(path, c, d, seed: seed &+ 9, wobble: 0.2)
        case .sketchbook:
            // An easel's board on two legs, with a squiggle drawn on the board.
            let w = r.width * 0.56, h = r.height * 0.4
            let board = CGRect(x: r.midX - w / 2, y: r.midY - h * 0.85, width: w, height: h)
            path.addPath(ScribblePen.roughRoundedRect(board, radius: 1.5, seed: seed, wobble: 0.3, outline: true).cgPath)
            ScribblePen.stroke(path, CGPoint(x: board.midX - w * 0.2, y: board.maxY),
                               CGPoint(x: board.midX - w * 0.36, y: r.midY + r.height * 0.32), seed: seed &+ 1)
            ScribblePen.stroke(path, CGPoint(x: board.midX + w * 0.2, y: board.maxY),
                               CGPoint(x: board.midX + w * 0.36, y: r.midY + r.height * 0.32), seed: seed &+ 2)
            path.move(to: CGPoint(x: board.minX + w * 0.18, y: board.midY + h * 0.12))
            path.addCurve(to: CGPoint(x: board.midX, y: board.midY), control1: CGPoint(x: board.minX + w * 0.3, y: board.minY + h * 0.1),
                          control2: CGPoint(x: board.midX - w * 0.1, y: board.maxY - h * 0.1))
            path.addCurve(to: CGPoint(x: board.maxX - w * 0.16, y: board.midY - h * 0.12),
                          control1: CGPoint(x: board.midX + w * 0.12, y: board.minY + h * 0.1),
                          control2: CGPoint(x: board.maxX - w * 0.26, y: board.maxY - h * 0.15))
        case .captures:
            // Four corner brackets round a small circle (a capture's frame and its subject).
            let s = min(r.width, r.height)
            let box = CGRect(x: r.midX - s * 0.34, y: r.midY - s * 0.3, width: s * 0.68, height: s * 0.6)
            let arm = s * 0.15
            let corners: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [(box.minX, box.minY, 1, 1), (box.maxX, box.minY, -1, 1),
                                                                    (box.minX, box.maxY, 1, -1), (box.maxX, box.maxY, -1, -1)]
            for (i, corner) in corners.enumerated() {
                let p = CGPoint(x: corner.0, y: corner.1)
                ScribblePen.stroke(path, CGPoint(x: p.x + arm * corner.2, y: p.y), p, seed: seed &+ i, wobble: 0.15)
                ScribblePen.stroke(path, p, CGPoint(x: p.x, y: p.y + arm * corner.3), seed: seed &+ i &+ 7, wobble: 0.15)
            }
            let radius = s * 0.13
            var points: [CGPoint] = []
            for i in 0...24 {
                let a = CGFloat(i) / 24 * 2 * .pi - .pi / 2
                let k = 1 + CGFloat(ScribbleNoise.wobble(Double(a), seed: seed)) * 0.06
                points.append(CGPoint(x: box.midX + cos(a) * radius * k, y: box.midY + sin(a) * radius * k))
            }
            path.addPath(ScribblePen.curve(through: points).cgPath)
        case .glasses:
            let s = min(r.width, r.height)
            let radius = s * 0.16, y = r.midY + s * 0.08
            for side in [-1.0, 1.0] as [CGFloat] {
                let center = CGPoint(x: r.midX + side * s * 0.22, y: y)
                var points: [CGPoint] = []
                for i in 0...24 {
                    let a = CGFloat(i) / 24 * 2 * .pi
                    let k = 1 + CGFloat(ScribbleNoise.wobble(Double(a), seed: seed &+ Int(side))) * 0.05
                    points.append(CGPoint(x: center.x + cos(a) * radius * k, y: center.y + sin(a) * radius * k))
                }
                path.addPath(ScribblePen.curve(through: points).cgPath)
                ScribblePen.stroke(path, CGPoint(x: center.x + side * radius, y: y - s * 0.02),
                                   CGPoint(x: center.x + side * s * 0.1, y: y - s * 0.26), seed: seed &+ 3 &+ Int(side), wobble: 0.15)
            }
            path.move(to: CGPoint(x: r.midX - s * 0.06, y: y - s * 0.02))
            path.addQuadCurve(to: CGPoint(x: r.midX + s * 0.06, y: y - s * 0.02), control: CGPoint(x: r.midX, y: y - s * 0.09))
        case .marker:
            let s = min(r.width, r.height)
            // The marker, leaning right, its tip on the line.
            let body = [CGPoint(x: -0.1, y: 0.02), CGPoint(x: 0.16, y: -0.34), CGPoint(x: 0.32, y: -0.22), CGPoint(x: 0.06, y: 0.14),
                        CGPoint(x: -0.1, y: 0.02)].map { CGPoint(x: r.midX + $0.x * s, y: r.midY + $0.y * s) }
            for (i, (a, b)) in zip(body, body.dropFirst()).enumerated() { ScribblePen.stroke(path, a, b, seed: seed &+ i, wobble: 0.2) }
            path.move(to: body[0])
            path.addLine(to: CGPoint(x: r.midX - s * 0.14, y: r.midY + s * 0.2))
            path.addLine(to: body[3])
            ScribblePen.stroke(path, CGPoint(x: r.midX - s * 0.34, y: r.midY + s * 0.32), CGPoint(x: r.midX + s * 0.3, y: r.midY + s * 0.32),
                               seed: seed &+ 7)
        case .clock:
            let s = min(r.width, r.height)
            let center = CGPoint(x: r.midX, y: r.midY)
            let radius = s * 0.32
            var points: [CGPoint] = []
            for i in 0...36 {
                let a = CGFloat(i) / 36 * 2 * .pi
                let k = 1 + CGFloat(ScribbleNoise.wobble(Double(a), seed: seed)) * 0.04
                points.append(CGPoint(x: center.x + cos(a) * radius * k, y: center.y + sin(a) * radius * k))
            }
            path.addPath(ScribblePen.curve(through: points).cgPath)
            ScribblePen.stroke(path, center, CGPoint(x: center.x, y: center.y - radius * 0.62), seed: seed &+ 1, wobble: 0.15)
            ScribblePen.stroke(path, center, CGPoint(x: center.x + radius * 0.46, y: center.y + radius * 0.2), seed: seed &+ 2, wobble: 0.15)
        case .magnifier:
            let s = min(r.width, r.height)
            let center = CGPoint(x: r.midX - s * 0.06, y: r.midY - s * 0.06)
            let radius = s * 0.24
            var points: [CGPoint] = []
            for i in 0...36 {
                let a = CGFloat(i) / 36 * 2 * .pi
                let k = 1 + CGFloat(ScribbleNoise.wobble(Double(a), seed: seed)) * 0.04
                points.append(CGPoint(x: center.x + cos(a) * radius * k, y: center.y + sin(a) * radius * k))
            }
            path.addPath(ScribblePen.curve(through: points).cgPath)
            ScribblePen.stroke(path, CGPoint(x: center.x + radius * 0.72, y: center.y + radius * 0.72),
                               CGPoint(x: r.midX + s * 0.34, y: r.midY + s * 0.34), seed: seed &+ 1)
        case .tabs:
            // Two overlapping page cards with a tab on the front one.
            let s = min(r.width, r.height)
            let back = CGRect(x: r.midX - s * 0.32, y: r.midY - s * 0.3, width: s * 0.5, height: s * 0.4)
            path.addPath(ScribblePen.roughRoundedRect(back, radius: 2, seed: seed, wobble: 0.3, outline: true).cgPath)
            let front = CGRect(x: r.midX - s * 0.16, y: r.midY - s * 0.1, width: s * 0.5, height: s * 0.4)
            path.addPath(ScribblePen.roughRoundedRect(front, radius: 2, seed: seed &+ 1, wobble: 0.3, outline: true).cgPath)
            ScribblePen.stroke(path, CGPoint(x: front.minX + 3, y: front.minY + front.height * 0.3),
                               CGPoint(x: front.maxX - 3, y: front.minY + front.height * 0.3), seed: seed &+ 2)
        case .pip, .pipExit:
            let outer = r.insetBy(dx: r.width * 0.2, dy: r.height * 0.27)
            path.addPath(ScribblePen.roughRoundedRect(outer, radius: 2.2, seed: seed, wobble: 0.3, outline: true).cgPath)
            let inner = CGRect(x: outer.midX, y: outer.midY, width: outer.width * 0.42, height: outer.height * 0.38)
            if self == .pip {
                path.addPath(ScribblePen.roughRoundedRect(inner, radius: 1.2, seed: seed &+ 1, wobble: 0.25, outline: true).cgPath)
            } else {
                // Arrow from the corner back into the frame.
                ScribblePen.stroke(path, CGPoint(x: inner.maxX - 1, y: inner.maxY - 1), CGPoint(x: outer.midX - 1, y: outer.midY - 1),
                                   seed: seed &+ 2)
                let tip = CGPoint(x: outer.midX - 1, y: outer.midY - 1)
                path.move(to: CGPoint(x: tip.x + 4, y: tip.y)); path.addLine(to: tip); path.addLine(to: CGPoint(x: tip.x, y: tip.y + 4))
            }
        }
        return path
    }
}

/// A borderless icon button: glyph in ink, a faint hand-drawn face on hover, sinks 1 pt when pressed.
/// (M15b) Not final: `ExtensionToolbarButton` adds a badge.
/// (#1033) Setters redraw only when the value changed: a tab switch sets every header button's state, and equal
/// values used to redraw 8–9 buttons per switch.
class ScribbleIconButton: ScribbleDrawnButton, HoverTipped {
    var glyph: ScribbleGlyph { didSet { if glyph != oldValue { needsDisplay = true } } }
    var seed = 1 { didSet { if seed != oldValue { needsDisplay = true } } }
    var glyphColor: AereTheme.Swatch = .ink { didSet { if glyphColor != oldValue { needsDisplay = true } } }
    /// Shared with `ScribbleGlyph.agentMarkSVG()` so the page's agent mark matches the button's.
    nonisolated static let defaultSide: CGFloat = 28
    nonisolated static let glyphInset: CGFloat = 2
    nonisolated static let defaultLineWidth: CGFloat = 1.6
    var lineWidth: CGFloat = ScribbleIconButton.defaultLineWidth
    /// Draws the glyph as if the button were this much bigger on each side (a small button whose mark must be seen).
    var glyphOutset: CGFloat = 0
    /// (M7) A picture drawn instead of the glyph (an extension's own icon).
    var iconImage: NSImage? { didSet { if iconImage !== oldValue { needsDisplay = true } } }
    private var isHovering = false { didSet { if isHovering != oldValue { needsDisplay = true } } }
    private var trackingArea: NSTrackingArea?

    init(glyph: ScribbleGlyph, identifier: String, label: String) {
        self.glyph = glyph
        super.init(frame: NSRect(x: 0, y: 0, width: Self.defaultSide, height: Self.defaultSide))
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .none
        seed = AereTheme.seed(for: identifier)
        self.identifier = NSUserInterfaceItemIdentifier(identifier)
        setAccessibilityIdentifier(identifier)
        setAccessibilityLabel(label)
        toolTip = label
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// (2026-12-10) The tooltip follows the label. It used to be set once in `init`, so a button relabelled later
    /// (a finished download's "Show in Finder", Play / Pause, Mute / Unmute, Cancel / Close) kept showing its first
    /// label on hover. A tooltip set on purpose to something else (with a shortcut, say) is left alone.
    override func setAccessibilityLabel(_ label: String?) {
        let words = hasHoverTip ? hoverWords : toolTip, mirrored = words == nil || words == accessibilityLabel()
        super.setAccessibilityLabel(label)
        if mirrored { toolTip = label }
    }

    /// (Tips from Cue) Its words show in a hover tip: the plain tooltip stays away, whoever sets it, and VoiceOver keeps them.
    var hasHoverTip = false {
        didSet {
            guard hasHoverTip, !oldValue else { return }
            let words = super.toolTip
            toolTip = words
        }
    }
    private(set) var hoverWords: String?

    override var toolTip: String? {
        get { super.toolTip }
        set {
            guard hasHoverTip else { return super.toolTip = newValue }
            if super.toolTip != nil { super.toolTip = nil }
            guard newValue != hoverWords else { return }
            hoverWords = newValue
            setAccessibilityHelp(newValue)
        }
    }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var intrinsicContentSize: NSSize { NSSize(width: 28, height: 28) }

    /// An equal value isn't passed on: NSControl redraws on every set.
    override var isEnabled: Bool {
        get { super.isEnabled }
        set {
            guard newValue != super.isEnabled else { return }
            super.isEnabled = newValue
            needsDisplay = true
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHoverArea(&trackingArea)
    }

    /// The pointer is over the view, whether or not it lights up (it doesn't under a capture picker's veil).
    private var pointerInside = false
    override func mouseEntered(with event: NSEvent) { pointerInside = true; refreshHoverForCapture() }
    override func mouseExited(with event: NSEvent) { pointerInside = false; refreshHoverForCapture() }
    /// Lights up while the pointer is over it, except while a capture picker is up in its window.
    func refreshHoverForCapture() { isHovering = pointerInside && !CaptureOverlayView.isPicking(in: window) }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let sink: CGFloat = isHighlighted ? 1 : 0
        let box = bounds.insetBy(dx: Self.glyphInset, dy: Self.glyphInset).offsetBy(dx: sink, dy: sink)
        if (isHovering || isHighlighted) && isEnabled {
            let face = ScribblePen.roughRoundedRect(box, radius: 7, seed: seed, wobble: 0.5, outline: false).cgPath
            ctx.addPath(face)
            ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.45)!)
            ctx.fillPath()
        }
        if let image = iconImage {
            image.draw(in: box.insetBy(dx: 3, dy: 3), from: .zero, operation: .sourceOver, fraction: isEnabled ? 1 : 0.4,
                       respectFlipped: true, hints: nil)
            return
        }
        let color = isEnabled ? glyphColor : .inkFaint
        ctx.addPath(glyph.path(in: box.insetBy(dx: -glyphOutset, dy: -glyphOutset), seed: seed))
        ctx.setStrokeColor(color.cgColor(dark: dark))
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}

// MARK: - Favicon (M9)

/// A site's icon in a header (Peek, Little Arc). Hidden while there is none, so the header reads as before.
final class FaviconView: NSView {
    var image: NSImage? {
        didSet {
            guard image !== oldValue else { return }
            isHidden = image == nil
            setAccessibilityValue(image == nil ? "" : "icon")
            needsDisplay = true
        }
    }

    init(identifier: String) {
        super.init(frame: NSRect(x: 0, y: 0, width: 18, height: 18))
        self.identifier = NSUserInterfaceItemIdentifier(identifier)
        setAccessibilityIdentifier(identifier)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Site icon")
        setAccessibilityValue("")
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        image?.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                    hints: [.interpolation: NSImageInterpolation.high.rawValue])
    }
}

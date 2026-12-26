//
//  MacFilm.swift
//  Aere Browser and Aere Agents (iPhone)
//
//  (New look, 2026-12-25) A small Mac that shows what to press in Aere's own Settings, over and over, until the person did it
//  (docs/features/iphone-first-run.md). Everything on it is worked out from the film's time: there is no video file, and it stays sharp.
//

import Foundation
import SwiftUI

/// Which film, and since when it runs.
struct FilmReel: Equatable {
    /// Turning on Sync, or opening Your Machines and saying Allow.
    enum Story { case sync, machines }
    let story: Story

    /// The film, and how long its last picture stays.
    var length: Double { story == .sync ? 11.2 : 11 }
    private static let rest = 1.6

    /// Where each line of the words under it begins.
    var steps: [Double] { story == .sync ? [0, 3.9, 6] : [0, 3.9] }

    func time(since start: Date, at now: Date) -> Double { min(length, max(0, now.timeIntervalSince(start)).truncatingRemainder(dividingBy: length + Self.rest)) }
    func step(at time: Double) -> Int { max(0, (steps.lastIndex { time >= $0 }) ?? 0) }

    /// With less motion: one still picture for each step.
    func still(at time: Double) -> Double {
        let stills = story == .sync ? [2.7, 5.4, 9.4] : [2.7, 10.4]
        return stills[min(step(at: time), stills.count - 1)]
    }
}

struct MacFilm: View {
    let story: FilmReel.Story
    let time: Double

    /// The Mac's whole screen, and the part of the view it is drawn into.
    static let world = CGSize(width: 840, height: 560), size = CGSize(width: 336, height: 222)

    var body: some View {
        Canvas { canvas, size in
            var film = Projector(canvas: canvas, story: story, t: time)
            film.draw(size)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(Projector.desk)
        .accessibilityHidden(true)
    }
}

// MARK: - The film

/// A curve through (time, values), slow at each point.
nonisolated private func keys(_ list: [[Double]], _ t: Double) -> [Double] {
    guard var last = list.first else { return [] }
    for next in list {
        if t < next[0] {
            let p = eased(span(t, last[0], next[0]))
            return zip(last, next).dropFirst().map { $0 + ($1 - $0) * p }
        }
        last = next
    }
    return Array(last.dropFirst())
}
nonisolated private func span(_ t: Double, _ a: Double, _ b: Double) -> Double { b <= a ? (t >= b ? 1 : 0) : min(1, max(0, (t - a) / (b - a))) }
nonisolated private func eased(_ x: Double) -> Double { x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2 }
/// 0 to 1 as a spring goes, a little past it.
nonisolated private func pop(_ t: Double, _ at: Double, _ length: Double = 0.5) -> Double {
    let u = t - at
    if u <= 0 { return 0 }
    if u > 1.2 { return 1 }
    let damping = 0.72, speed = 17 * 0.5 / length, turn = speed * (1 - damping * damping).squareRoot()
    return 1 - exp(-damping * speed * u) * (cos(turn * u) + damping * speed / turn * sin(turn * u))
}

@MainActor private struct Projector {
    var canvas: GraphicsContext
    let story: FilmReel.Story
    let t: Double

    // (The Mac on it is light, whatever the phone is.)
    static let desk = Color(red: 0.914, green: 0.659, blue: 0.553)
    private static let ink = Color(white: 0.08), card = Color(red: 1, green: 0.992, blue: 0.973), red = Color(red: 0.788, green: 0.165, blue: 0.165), soft = Color(red: 0.357, green: 0.349, blue: 0.325)
    private static let line = Color(red: 0.839, green: 0.82, blue: 0.773), side = Color(red: 0.945, green: 0.929, blue: 0.89), space = Color(red: 0.925, green: 0.584, blue: 0.463)
    private static let blue = Color(red: 0.553, green: 0.698, blue: 0.91), green = Color(red: 0.616, green: 0.78, blue: 0.643)

    private var isSync: Bool { story == .sync }

    private static let settings: [(String, PenIcon, Int)] = [
        ("General", .gear, 0), ("Sync", .reload, 0), ("Appearance", .grid, 0), ("Tabs & Spaces", .folder, 0), ("Search", .search, 0), ("Shortcuts", .bolt, 0), ("Privacy & Security", .pin, 1),
        ("Passwords & Addresses", .house, 1), ("Media & Downloads", .down, 1), ("Websites & Extensions", .find, 1), ("On-Device AI", .leaf, 2), ("AI Agents", .send, 2), ("Your Machines", .brief, 2)]
    private static func top(_ row: Int) -> Double { 74 + Double(row) * 25 + Double(settings[row].2) * 9 }

    private var picked: Int { isSync ? 1 : 12 }

    // MARK: Where the camera, the pointer and the clicks are

    private var camera: [[Double]] {
        let start: [[Double]] = [[0.7, 420, 280, 0.4], [1.7, 168, 110, 0.94], [3, 168, 110, 0.94], [3.9, 430, 270, 0.56], [4.3, 430, 270, 0.56]]
        return start + (isSync ? [[5.1, 300, 190, 0.92], [5.6, 300, 190, 0.92], [6.5, 545, 165, 0.92], [8, 545, 165, 0.92], [9, 420, 280, 0.4]]
            : [[5.1, 300, 420, 0.92], [5.6, 300, 420, 0.92], [6.6, 430, 280, 0.52], [8, 430, 280, 0.52], [9, 530, 365, 0.84]])
    }
    private var pointer: [[Double]] {
        let y = 64 + Self.top(picked) + 12
        let start: [[Double]] = [[0.5, 480, 380], [1.6, 84, 15], [2, 84, 15], [2.7, 96, 104], [3.3, 96, 104], [4.9, 238, y]]
        return start + (isSync ? [[5.5, 238, y], [6.7, 660, 139], [8, 660, 139], [9, 700, 420]] : [[6.3, 238, y], [8, 500, 460], [9.5, 575, 446]])
    }
    private var clicks: [Double] { isSync ? [1.8, 3, 5.3, 7] : [1.8, 3, 5.3, 10] }

    mutating func draw(_ size: CGSize) {
        let look = keys(camera, t), scale = look[2] * size.width / 336, world = MacFilm.world
        // Never past the edge of the Mac's screen.
        let x = min(world.width - size.width / 2 / scale, max(size.width / 2 / scale, look[0])), y = min(world.height - size.height / 2 / scale, max(size.height / 2 / scale, look[1]))
        canvas.translateBy(x: size.width / 2 - x * scale, y: size.height / 2 - y * scale)
        canvas.scaleBy(x: scale, y: scale)
        var dots = Path()
        for x in stride(from: 9.0, to: world.width, by: 18) { for y in stride(from: 9.0, to: world.height, by: 18) { dots.addEllipse(in: CGRect(x: x - 1.3, y: y - 1.3, width: 2.6, height: 2.6)) } }
        canvas.fill(dots, with: .color(.black.opacity(0.1)))
        menuBar()
        browser()
        settingsWindow()
        menu()
        cursor()
    }

    // MARK: Pieces

    private func box(_ context: GraphicsContext, _ rect: CGRect, _ corner: CGFloat, _ fill: Color, line: CGFloat = 0, _ color: Color = Projector.ink) {
        let path = Path(roundedRect: rect, cornerRadius: corner, style: .continuous)
        context.fill(path, with: .color(fill))
        if line > 0 { context.stroke(path, with: .color(color), lineWidth: line) }
    }
    private func words(_ context: GraphicsContext, _ text: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat = 13, weight: Font.Weight = .bold, color: Color = Projector.ink, isTitle: Bool = false, anchor: UnitPoint = .leading) {
        let font = isTitle ? Font.system(size: size, weight: .bold, design: .serif).italic() : .system(size: size, weight: weight, design: .rounded)
        context.draw(Text(verbatim: text).font(font).foregroundStyle(color), at: CGPoint(x: x, y: y), anchor: anchor)
    }
    private func pen(_ context: GraphicsContext, _ icon: PenIcon, _ rect: CGRect, _ color: Color = Projector.ink) {
        let path = PenDrawing(data: icon.rawValue, box: CGSize(width: 24, height: 24)).path(in: rect)
        context.stroke(path, with: .color(color), style: .init(lineWidth: rect.width / 10, lineCap: .round, lineJoin: .round))
    }
    private func lights(_ context: GraphicsContext, _ x: CGFloat, _ y: CGFloat, areLit: Bool) {
        let colors = [Color(red: 1, green: 0.373, blue: 0.341), Color(red: 0.996, green: 0.737, blue: 0.18), Color(red: 0.157, green: 0.784, blue: 0.251)]
        for (index, color) in colors.enumerated() { context.fill(Path(ellipseIn: CGRect(x: x + CGFloat(index) * 17, y: y, width: 11, height: 11)), with: .color(areLit ? color : .black.opacity(0.18))) }
    }
    private func toggle(_ context: GraphicsContext, _ x: CGFloat, _ y: CGFloat, _ on: Double) {
        box(context, CGRect(x: x, y: y, width: 38, height: 22), 11, Color(red: 0.812, green: 0.792, blue: 0.745))
        var lit = context
        lit.opacity *= min(1, max(0, on))
        box(lit, CGRect(x: x, y: y, width: 38, height: 22), 11, Self.red)
        context.fill(Path(ellipseIn: CGRect(x: x + 2 + 16 * on, y: y + 2, width: 18, height: 18)), with: .color(.white))
    }
    private func shadow(_ context: GraphicsContext, _ rect: CGRect, _ corner: CGFloat) {
        var under = context
        under.addFilter(.shadow(color: .black.opacity(0.28), radius: 16, y: 12))
        under.fill(Path(roundedRect: rect, cornerRadius: corner, style: .continuous), with: .color(Self.card))
    }

    // MARK: What is on the Mac

    private func menuBar() {
        box(canvas, CGRect(x: 0, y: 0, width: 840, height: 28), 0, Self.card.opacity(0.92))
        canvas.fill(Path(ellipseIn: CGRect(x: 18, y: 8, width: 12, height: 12)), with: .color(Self.ink))
        var x: CGFloat = 44
        for (index, word) in ["Aere Browser", "File", "Edit", "View", "History"].enumerated() {
            if index == 0, t > 1.8, t < 3.2 { box(canvas, CGRect(x: 36, y: 3, width: 100, height: 22), 6, .black.opacity(0.12)) }
            words(canvas, word, x, 14, weight: index == 0 ? .heavy : .semibold)
            x += [104, 44, 46, 50, 60][index]
        }
        words(canvas, "Fri 9:41", 820, 14, weight: .semibold, anchor: .trailing)
    }

    private func browser() {
        let window = CGRect(x: 40, y: 46, width: 760, height: 490)
        shadow(canvas, window, 14)
        box(canvas, window, 14, Self.space, line: 2)
        lights(canvas, 56, 62, areLit: false)
        box(canvas, CGRect(x: 54, y: 84, width: 168, height: 28), 8, Self.card.opacity(0.66))
        words(canvas, "fieldnotes.com", 64, 98)
        for index in 0..<4 {
            let rect = CGRect(x: 54 + CGFloat(index) * 43, y: 122, width: 38, height: 32)
            box(canvas, rect, 8, Self.card.opacity(0.46))
            box(canvas, CGRect(x: rect.midX - 8, y: rect.midY - 8, width: 16, height: 16), 4, [Self.ink, Self.red, Self.blue, Self.green][index])
        }
        func row(_ text: String, _ y: CGFloat, _ color: Color, isOn: Bool = false) {
            if isOn { box(canvas, CGRect(x: 52, y: y - 14, width: 172, height: 28), 8, Self.card, line: 1.5) }
            box(canvas, CGRect(x: 62, y: y - 8, width: 16, height: 16), 4, color)
            words(canvas, text, 86, y)
        }
        words(canvas, "Pinned", 58, 176, size: 15, isTitle: true)
        row("Orbit Weekly", 202, Self.blue)
        row("Tidewater", 230, Self.green)
        words(canvas, "Today", 58, 262, size: 15, isTitle: true)
        row("Field Notes", 290, Self.red, isOn: true)
        row("Kettle & Crumb", 320, Color(red: 0.96, green: 0.8, blue: 0.4))
        let page = CGRect(x: 234, y: 54, width: 558, height: 474)
        box(canvas, page, 10, Self.card, line: 1.6)
        canvas.draw(Text(verbatim: "Why the best tools\nfeel like paper").font(.system(size: 32, weight: .bold, design: .serif)).foregroundStyle(Self.ink), at: CGPoint(x: 294, y: 110), anchor: .topLeading)
        for (index, width) in [438.0, 438, 262].enumerated() { box(canvas, CGRect(x: 294, y: 210 + CGFloat(index) * 16, width: width, height: 7), 3.5, .black.opacity(0.12)) }
        let picture = CGRect(x: 294, y: 276, width: 438, height: 200)
        canvas.fill(Path(roundedRect: picture, cornerRadius: 12), with: .linearGradient(Gradient(colors: [Color(red: 0.95, green: 0.79, blue: 0.545), Color(red: 0.91, green: 0.57, blue: 0.416)]), startPoint: CGPoint(x: 0, y: picture.minY), endPoint: CGPoint(x: 0, y: picture.maxY)))
        canvas.fill(Path(ellipseIn: CGRect(x: picture.midX - 44, y: picture.midY - 28, width: 88, height: 88)), with: .color(Color(red: 0.984, green: 0.922, blue: 0.655)))
    }

    private func menu() {
        let shown = pop(t, 1.85, 0.3) * (1 - span(t, 3.1, 3.25))
        guard shown > 0.01 else { return }
        var context = canvas
        context.opacity = min(1, shown * 1.5)
        context.translateBy(x: 76, y: 28)
        context.scaleBy(x: 0.94 + 0.06 * shown, y: 0.94 + 0.06 * shown)
        context.translateBy(x: -76, y: -28)
        let rect = CGRect(x: 36, y: 28, width: 226, height: 158)
        shadow(context, rect, 9)
        box(context, rect, 9, Self.card, line: 1, .black.opacity(0.2))
        var y: CGFloat = 46
        for (index, word) in ["About Aere Browser", "Check for Updates\u{2026}", "", "Settings\u{2026}", "", "Hide Aere Browser", "Quit Aere Browser"].enumerated() {
            if word.isEmpty {
                context.fill(Path(CGRect(x: 50, y: y - 8, width: 198, height: 1)), with: .color(.black.opacity(0.13)))
                y += 9
                continue
            }
            let isHot = index == 3 && t > 2.5
            if isHot { box(context, CGRect(x: 42, y: y - 12, width: 214, height: 24), 6, Self.red) }
            words(context, word, 52, y, color: isHot ? .white : Self.ink)
            if index == 3 { words(context, "\u{2318} ,", 246, y, color: (isHot ? Color.white : Self.ink).opacity(0.6), anchor: .trailing) }
            y += 24
        }
    }

    private func settingsWindow() {
        let come = pop(t, 3.15)
        guard come > 0.01 else { return }
        var context = canvas
        context.opacity = min(1, come * 2)
        let scale = 0.9 + 0.1 * come
        context.translateBy(x: 433, y: 284 + (1 - come) * 26)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -433, y: -284)
        let window = CGRect(x: 150, y: 64, width: 566, height: 440)
        shadow(context, window, 13)
        box(context, window, 13, Self.card, line: 1.5)
        context.clip(to: Path(roundedRect: window, cornerRadius: 13, style: .continuous))
        context.translateBy(x: window.minX, y: window.minY)
        context.fill(Path(CGRect(x: 0, y: 0, width: 190, height: 440)), with: .color(Self.side))
        context.fill(Path(CGRect(x: 189, y: 0, width: 1.5, height: 440)), with: .color(Self.line))
        lights(context, 12, 14, areLit: true)
        box(context, CGRect(x: 12, y: 36, width: 166, height: 25), 7, .white)
        pen(context, .search, CGRect(x: 20, y: 42, width: 13, height: 13), Self.soft)
        words(context, "Search", 39, 48.5, color: Self.soft)
        // What is picked glides to the other one.
        let glide = pop(t, 5.3, 0.4), at = Self.top(0) + (Self.top(picked) - Self.top(0)) * glide
        box(context, CGRect(x: 10, y: at, width: 170, height: 24), 7, .white, line: 1.5)
        for (index, setting) in Self.settings.enumerated() {
            let y = Self.top(index) + 12
            box(context, CGRect(x: 18, y: y - 8.5, width: 17, height: 17), 5, [Self.space, Self.blue, Self.green][setting.2])
            pen(context, setting.1, CGRect(x: 21, y: y - 5.5, width: 11, height: 11))
            words(context, setting.0, 43, y, size: 12.5)
        }
        let turned = span(t, 5.3, 5.5)
        if turned < 1 {
            var pane = context
            pane.opacity *= 1 - turned
            pane.translateBy(x: 190 - 26 * turned, y: 0)
            general(pane)
        }
        if turned > 0 {
            var pane = context
            pane.opacity *= turned
            pane.translateBy(x: 190 + 26 * (1 - glide), y: 0)
            if isSync { sync(pane) } else { machines(pane) }
        }
    }

    private func row(_ pane: GraphicsContext, _ y: CGFloat, _ title: String, _ detail: String) {
        words(pane, title, 26, y + 16, weight: .heavy)
        words(pane, detail, 26, y + 33, size: 11.5, weight: .semibold, color: Self.soft)
        pane.stroke(Path { $0.move(to: CGPoint(x: 26, y: y + 48)); $0.addLine(to: CGPoint(x: 350, y: y + 48)) }, with: .color(Self.line), style: .init(lineWidth: 1.5, lineCap: .round, dash: [0.1, 4]))
    }

    private func general(_ pane: GraphicsContext) {
        words(pane, "General", 26, 28, size: 22, isTitle: true)
        row(pane, 50, "Open Aere at login", "Ready when you are.")
        toggle(pane, 312, 63, 0)
        row(pane, 100, "Default browser", "Links from other apps open here.")
        row(pane, 150, "Tips from Cue", "One at a time, never while you type.")
        toggle(pane, 312, 163, 1)
    }

    private func sync(_ pane: GraphicsContext) {
        let press = 7.0, on = pop(t, press + 0.05, 0.35), says = span(t, press + 0.5, press + 0.8)
        words(pane, "Sync", 26, 28, size: 22, isTitle: true)
        row(pane, 50, "Sync with iCloud", says > 0 ? "" : "The same on all your devices.")
        var done = pane
        done.opacity *= says
        words(done, "Up to date", 26, 83, size: 11.5, weight: .heavy, color: Color(red: 0.184, green: 0.478, blue: 0.29))
        toggle(pane, 312, 63, on)
        words(pane, "The same everywhere", 26, 122, size: 11.5, weight: .heavy, color: Self.soft)
        row(pane, 132, "Spaces, tabs, Reading List and notes", "With their folders, names and colors.")
        toggle(pane, 312, 145, pop(t, press + 0.3, 0.35))
        row(pane, 182, "Choices you\u{2019}ve made in Settings", "Search engine, keywords, shortcuts.")
        toggle(pane, 312, 195, pop(t, press + 0.42, 0.35))
        // The red pen goes around the switch before it is pressed.
        let drawn = eased(span(t, 6.3, 6.9))
        guard drawn > 0 else { return }
        var pen = pane
        pen.opacity *= 1 - span(t, press + 0.1, press + 0.4)
        pen.translateBy(x: 293, y: 47)
        let loop = PenDrawing.read("M54 5C26 -1 3 9 4 26C5 43 30 48 50 45C70 42 78 34 75 20C72 6 48 1 30 8").trimmedPath(from: 0, to: drawn)
        pen.stroke(loop, with: .color(Self.red), style: .init(lineWidth: 3.4, lineCap: .round))
    }

    private func machines(_ pane: GraphicsContext) {
        words(pane, "Your Machines", 26, 28, size: 22, isTitle: true)
        words(pane, "This Mac", 26, 60, size: 11.5, weight: .heavy, color: Self.soft)
        row(pane, 70, "Mac mini", "Seen while this page is open.")
        row(pane, 120, "Stay reachable", "Agents keep working when you close Aere.")
        toggle(pane, 312, 133, 1)
        let come = pop(t, 8.1)
        guard come > 0.01 else { return }
        var ask = pane
        ask.opacity *= min(1, come * 1.5)
        ask.translateBy(x: 0, y: (1 - come) * 24)
        box(ask, CGRect(x: 26, y: 196, width: 324, height: 176), 12, Self.card, line: 1.8)
        words(ask, "iPhone wants to connect", 188, 218, size: 11.5, weight: .heavy, color: Self.soft, anchor: .center)
        var x: CGFloat = 78
        for digit in "482 913" {
            if digit == " " { x += 10; continue }
            box(ask, CGRect(x: x, y: 234, width: 30, height: 36), 8, Color(red: 0.97, green: 0.89, blue: 0.855), line: 1.6)
            words(ask, String(digit), x + 15, 252, size: 20, weight: .heavy, anchor: .center)
            x += 36
        }
        words(ask, "Does iPhone show this number?", 188, 290, weight: .heavy, anchor: .center)
        box(ask, CGRect(x: 78, y: 318, width: 112, height: 32), 8, Self.side)
        words(ask, "Don\u{2019}t Allow", 134, 334, weight: .heavy, anchor: .center)
        let press = max(0, 1 - abs(t - 10) / 0.13), small = 1 - 0.08 * press
        ask.translateBy(x: 238, y: 334)
        ask.scaleBy(x: small, y: small)
        box(ask, CGRect(x: -38, y: -16, width: 76, height: 32), 8, Self.ink)
        words(ask, "Allow", 0, 0, weight: .heavy, color: .white, anchor: .center)
    }

    private func cursor() {
        let press = clicks.map { max(0, 1 - abs(t - $0) / 0.13) }.max() ?? 0
        if let last = clicks.last(where: { $0 <= t }), t - last < 0.45 {
            let u = (t - last) / 0.45, at = keys(pointer, last), side = 40 * (0.2 + u)
            canvas.stroke(Path(ellipseIn: CGRect(x: at[0] - side / 2, y: at[1] - side / 2, width: side, height: side)), with: .color(Self.red.opacity(1 - u)), lineWidth: 3)
        }
        let at = keys(pointer, t), scale = 1.25 - 0.22 * press
        var context = canvas
        context.translateBy(x: at[0], y: at[1])
        context.scaleBy(x: scale, y: scale)
        let arrow = Path { path in
            path.addLines([CGPoint(x: 0, y: 0), CGPoint(x: 15, y: 11.4), CGPoint(x: 8, y: 12.4), CGPoint(x: 4.9, y: 19.5)])
            path.closeSubpath()
        }
        context.stroke(arrow, with: .color(.white), style: .init(lineWidth: 3.4, lineJoin: .round))
        context.fill(arrow, with: .color(Self.ink))
    }
}

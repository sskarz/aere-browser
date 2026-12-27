//
//  SettingsPicture.swift
//  Aere Browser (iPhone)
//
//  (Settings, 2026-12-25) The picture on top of Settings acts out what was touched last, so nothing there needs explaining. It plays once and
//  stays as it ends; a tap plays it again. The same drawings, to play with: the mockup named in docs/features/iphone-look.md.
//

import AereBrowserKit
import Foundation
import SwiftUI

/// What there is to see. The numbers are how things are now: a switch that is off shows what happens without it.
enum SettingsScene: Hashable {
    case sync(isOn: Bool, tabs: Bool, isBusy: Bool)
    /// The sun or the moon comes up, and the page turns with it. Without `websites` only the bar does.
    case look(AppLook, websites: Bool)
    case search(engine: String, suggests: Bool)
    case history
    /// Files fall into the drawer.
    case files
    /// Tabs nobody uses go into the drawer, or stay.
    case putAway(isOff: Bool)
    /// Another page comes, and the video goes on in a corner, or goes with its own.
    case smallVideo(isOn: Bool)
    case ads(isBlocking: Bool)
    case cookies(isRejecting: Bool)
    /// The first few sites that keep something here.
    case sites([URL])
    /// History, cookies and files, those that are chosen; `isSwept` once they are gone.
    case clear([Bool], isSwept: Bool)

    /// A link flies to another Space.
    case paths
    /// The words of a page turn into others.
    case translate
    /// The mask, behind a lock or not.
    case lock(isOn: Bool)
    /// The Library: pages lie down for later, the marker goes over lines, a list gets its ticks.
    case read, marks, notes

    fileprivate var length: Double {
        switch self {
        case .paths, .translate: 3.2
        case .lock: 2.2
        case .sync, .history, .putAway, .smallVideo: 3.6
        case .search, .look, .marks: 3.2
        case .files, .read: 3
        case .notes: 3.4
        case .ads: 3.8
        case .cookies: 4
        case .sites: 3
        case .clear: 2.4
        }
    }

    /// Whether only something in the picture changes, which then goes over into it.
    fileprivate func goesOver(into next: SettingsScene) -> Bool {
        switch (self, next) {
        // What was swept away comes in again from the start.
        case let (.clear(_, wasSwept), .clear(_, isSwept)): isSwept || !wasSwept
        case let (.sync(isOn, tabs, _), .sync(nextIsOn, nextTabs, _)): isOn == nextIsOn && tabs == nextTabs
        default: false
        }
    }

    /// What stands there already doesn't come in again.
    fileprivate func start(after last: SettingsScene) -> Double {
        switch (last, self) {
        case (.ads(false), .ads(true)): 0.19
        case (.cookies(false), .cookies(true)): 0.18
        default: 0
        }
    }

    fileprivate var isEndless: Bool { if case .sync(true, _, true) = self { true } else { false } }
}

@Observable final class SettingsShow {
    /// The row that was touched last.
    private(set) var touched: String?

    fileprivate private(set) var scene: SettingsScene
    fileprivate private(set) var last: SettingsScene
    /// When the picture began, and when something in it changed.
    fileprivate private(set) var began: Date
    fileprivate private(set) var changed = Date.distantPast
    /// Another one for every time it plays.
    fileprivate private(set) var turn = 0
    fileprivate var isResting = false

    /// The sheet comes up first.
    init(_ scene: SettingsScene) {
        self.scene = scene
        last = scene
        began = .now + 0.35
    }

    func play(_ next: SettingsScene, touched name: String? = nil) {
        touched = name
        if next == scene, !isResting { return }
        last = scene
        scene = next
        isResting = false
        if last != next, last.goesOver(into: next) { changed = .now; return }
        began = .now - next.start(after: last) * next.length
        changed = .distantPast
        turn += 1
    }

    /// Something went on by itself. Only a picture of it says so.
    func follow(_ next: SettingsScene) { if next != scene, scene.goesOver(into: next) { play(next, touched: touched) } }

    /// The same once more.
    fileprivate func again() {
        last = scene
        began = .now
        // (The broom counts from there.)
        changed = if case .clear(_, true) = scene { .now } else { .distantPast }
        isResting = false
        turn += 1
    }

    /// How long until nothing moves anymore.
    fileprivate var rest: Double { max(began.addingTimeInterval(scene.length).timeIntervalSinceNow, changed.addingTimeInterval(2.4).timeIntervalSinceNow, 0) }
}

/// On paper of the Space's color.
struct SettingsPicture: View {
    /// False while there is no room for it: its time goes on, but nothing is drawn.
    var isSeen = true
    @Environment(BrowserModel.self) private var model
    @Environment(SettingsShow.self) private var show
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        let look = model.sidebar.space.look, shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        // With less motion whatever changes is another picture, which fades in.
        let playing = Playing(turn: show.turn, scene: isCalm ? show.scene : nil)
        ZStack {
            // Drawn at one size and scaled: as the keyboard comes the picture gets lower, and a canvas would have its new size at once, before the paper around it.
            GeometryReader { space in
                Moment(scene: show.scene, last: show.last, began: show.began, changed: show.changed, isStill: show.isResting || isCalm, isSeen: isSeen, sites: sites)
                    .frame(width: SettingsPen.canvas.width, height: SettingsPen.canvas.height)
                    .scaleEffect(min(space.size.width / 340, space.size.height / 140) / SettingsPen.sharp)
                    .position(x: space.size.width / 2, y: space.size.height / 2)
            }
            .id(playing).transition(.opacity)
        }
        .animation(.fade, value: playing)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(SpaceInk(look: look))
        .background { ZStack { SpacePaper(look: look); PaperDots().modifier(SpaceInk(look: look)) } }
        .clipShape(shape)
        .overlay { InkOutline(corner: 20) }
        .background { CheckerPaper().clipShape(shape).offset(x: 5, y: 5) }
        .contentShape(.rect)
        .onTapGesture { show.again() }
        .accessibilityHidden(true)
        .task(id: [show.began, show.changed]) {
            guard !show.scene.isEndless else { return }
            try? await Task.sleep(for: .seconds(show.rest))
            if !Task.isCancelled { show.isResting = true }
        }
    }

    private struct Playing: Hashable {
        let turn: Int
        let scene: SettingsScene?
    }

    /// The person's own: their essential tabs first.
    private var sites: [URL] {
        if case .sites(let urls) = show.scene { return Array(urls.prefix(5)) }
        let space = model.sidebar.space, all = model.sidebar.favorites(of: space.profile) + model.sidebar.pinned(in: space.id) + model.sidebar.today(in: space.id)
        var hosts = Set<String>()
        return Array(all.compactMap(\.url).filter { model.icon(for: $0) != nil && hosts.insert($0.host() ?? "").inserted }.prefix(4))
    }
}

/// One playing of one scene.
private struct Moment: View {
    let scene: SettingsScene
    let last: SettingsScene
    let began: Date
    let changed: Date
    let isStill: Bool
    let isSeen: Bool
    let sites: [URL]
    @Environment(BrowserModel.self) private var model

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: isStill || !isSeen)) { time in
            Canvas { canvas, size in
                canvas.scaleBy(x: SettingsPen.sharp, y: SettingsPen.sharp)
                canvas.translateBy(x: (size.width / SettingsPen.sharp - 340) / 2, y: (size.height / SettingsPen.sharp - 140) / 2)
                draw(SettingsPen(canvas: canvas), at: isStill ? nil : time.date)
            } symbols: {
                ForEach(Array(sites.enumerated()), id: \.offset) { index, url in SiteMark(url: url).environment(model).dynamicTypeSize(.large).tag(index) }
            }
        }
    }

    /// `date`: nil is how it ends.
    private func draw(_ pen: SettingsPen, at date: Date?) {
        let t = date.map { min(1, max(0, $0.timeIntervalSince(began) / scene.length)) } ?? 1, since = date.map { max(0, $0.timeIntervalSince(changed)) } ?? 60
        /// From how it was to how it is.
        func now(_ old: Double, _ new: Double) -> Double { old + (new - old) * Feel.panel.spring.value(target: 1, time: min(since, 3)) }
        switch scene {
        case let .sync(isOn, tabs, isBusy):
            var before = isBusy
            if case .sync(_, _, let was) = last, since < 60 { before = was }
            pen.sync(t, isOn: isOn, tabs: tabs, busy: now(before ? 1 : 0, isBusy ? 1 : 0), seconds: date?.timeIntervalSince(began) ?? 0, sites: sites.count)
        case let .look(look, websites): pen.look(t, look, websites: websites)
        case let .search(engine, suggests): pen.search(t, engine: engine, suggests: suggests)
        case .history: pen.history(t, sites: sites.count)
        case .files: pen.files(t)
        case let .putAway(isOff): pen.putAway(t, isOff: isOff)
        case let .smallVideo(isOn): pen.smallVideo(t, isOn: isOn)
        case let .ads(isBlocking): pen.ads(t, isBlocking: isBlocking)
        case let .cookies(isRejecting): pen.cookies(t, isRejecting: isRejecting)
        case .paths: pen.paths(t)
        case .translate: pen.translate(t)
        case let .lock(isOn): pen.lock(t, isOn: isOn)
        case .read: pen.read(t)
        case .marks: pen.marks(t)
        case .notes: pen.notes(t)
        case let .sites(urls): pen.sites(t, count: min(5, urls.count))
        case let .clear(chosen, isSwept):
            var before = chosen
            if case .clear(let was, _) = last, was.count == chosen.count { before = was }
            pen.clear(t, chosen: zip(before, chosen).map { now($0 ? 1 : 0, $1 ? 1 : 0) }, sweep: isSwept ? min(1, since / 1.5) : 0, tick: isSwept ? (since - 1.5) / 0.4 : 0)
        }
    }
}

// MARK: - The pen

extension Color {
    // What is drawn is the same on every paper, day and night.
    static let night = Color(rgb: 0x24221F)
    static let inkLine = Color(rgb: 0x151515), sheet = Color(rgb: 0xFFFDF8), rule = Color(rgb: 0xD6D1C5), penRed = Color(rgb: 0xC92A2A), sun = Color(rgb: 0xF4C84A), sky = Color(rgb: 0x92B0E3)
    static let coral = Color(rgb: 0xE09A7E), dough = Color(rgb: 0xC98F52), crumb = Color(rgb: 0x7A4A2B), shade = Color.black.opacity(0.18)
}

/// Draws on 340 by 140 points.
private struct SettingsPen {
    /// As large as the picture gets anywhere, so it is never scaled up.
    static let sharp = 1.05
    /// With room around it for what comes in from outside, and for a picture of another shape.
    static let canvas = CGSize(width: 560 * sharp, height: 260 * sharp)

    var canvas: GraphicsContext

    /// Moved to a place, grown and turned (in degrees) around it.
    func at(_ x: Double, _ y: Double, scale: Double = 1, turn: Double = 0, opacity: Double = 1, _ draw: (SettingsPen) -> Void) {
        guard opacity > 0, scale > 0 else { return }
        var inner = self
        inner.canvas.translateBy(x: x, y: y)
        inner.canvas.scaleBy(x: scale, y: scale)
        inner.canvas.rotate(by: .degrees(turn))
        inner.canvas.opacity *= min(1, opacity)
        draw(inner)
    }

    func box(_ x: Double, _ y: Double, _ width: Double, _ height: Double, _ color: Color, corner: Double = 6, line: Double = 2) {
        guard width > 0, height > 0 else { return }
        let path = Path(roundedRect: CGRect(x: x, y: y, width: width, height: height), cornerRadius: min(corner, height / 2, width / 2))
        canvas.fill(path, with: .color(color))
        if line > 0 { canvas.stroke(path, with: .color(.inkLine), lineWidth: line) }
    }

    /// A line of text.
    func rule(_ x: Double, _ y: Double, _ width: Double, _ color: Color = .rule, high: Double = 5) { box(x, y, width, high, color, corner: high / 2, line: 0) }

    /// `amount`: how much of it is drawn.
    func line(_ data: String, _ color: Color = .inkLine, _ width: Double = 2.2, amount: Double = 1) { line(PenDrawing.read(data), color, width, amount: amount) }

    func line(_ path: Path, _ color: Color, _ width: Double, amount: Double = 1) {
        guard amount > 0 else { return }
        canvas.stroke(amount < 1 ? path.trimmedPath(from: 0, to: amount) : path, with: .color(color), style: .init(lineWidth: width, lineCap: .round, lineJoin: .round))
    }

    func dot(_ x: Double, _ y: Double, _ radius: Double, _ color: Color) { canvas.fill(Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)), with: .color(color)) }

    /// The icon of one of the sites, or a plain stamp where there is none.
    func site(_ index: Int, _ x: Double, _ y: Double, _ side: Double) {
        let place = CGRect(x: x, y: y, width: side, height: side)
        if let mark = canvas.resolveSymbol(id: index) { canvas.draw(mark, in: place) } else { box(x, y, side, side, [.sun, .sky, .coral, .dough][index % 4], corner: side * 0.3, line: 0) }
    }

    /// The upper part of one, cut off by the picture's edge.
    private func phone() {
        box(99, 20, 150, 240, .shade, corner: 22, line: 0)
        box(95, 16, 150, 240, .sheet, corner: 22, line: 2.6)
        box(154, 23, 32, 7, .inkLine, corner: 4, line: 0)
        rule(109, 38, 60, .inkLine, high: 7)
    }

    private func cookie(_ x: Double, _ y: Double, _ side: Double) {
        at(x, y, scale: side / 24) { pen in
            let shape = PenDrawing.read("M12 2.5C6.5 2.5 2.5 6.8 2.5 12 2.5 17.2 6.8 21.5 12 21.5 17.2 21.5 21.5 17.2 21.5 12.6 19.6 13.3 18 12.4 17.7 10.7 15.6 11.2 13.9 9.6 14.2 7.6 12.4 7 11.6 4.8 12 2.5Z")
            pen.canvas.fill(shape, with: .color(.dough))
            pen.line(shape, .inkLine, 1.9)
            for (x, y) in [(8, 9), (8.5, 15.5), (14, 15.5), (12.5, 11.5)] { pen.dot(x, y, 1.3, .crumb) }
        }
    }
}

/// From 0 to 1 between two moments.
private func span(_ t: Double, _ from: Double, _ to: Double) -> Double { min(1, max(0, (t - from) / (to - from))) }
private func eased(_ p: Double) -> Double { p < 0.5 ? 4 * p * p * p : 1 - pow(-2 * p + 2, 3) / 2 }
private func mix(_ a: Double, _ b: Double, _ p: Double) -> Double { a + (b - a) * p }
/// Lands a little past its mark first.
private func landing(_ t: Double, _ from: Double, _ length: Double = 0.07) -> Double {
    let x = (t - from) / length
    return x <= 0 ? 0 : x >= 6 ? 1 : 1 - exp(-3.85 * x) * cos(3.2 * x)
}

// MARK: - What they show

private extension SettingsPen {
    /// Tabs go from the Mac to the phone, and back.
    func sync(_ t: Double, isOn: Bool, tabs: Bool, busy: Double, seconds: Double, sites: Int) {
        box(39, 29, 124, 82, .shade, corner: 9, line: 0)
        box(35, 25, 124, 82, .sheet, corner: 9, line: 2.6)
        box(35, 25, 34, 82, .coral, corner: 9, line: 2.2)
        for index in 0..<3 { rule(41, 38 + Double(index) * 12, 20, .shade) }
        rule(80, 40, 44, high: 7)
        for (index, width) in [66.0, 58, 64, 36].enumerated() { rule(80, 56 + Double(index) * 10, width) }
        line(PenDrawing.read("M86 108L82 124M108 108L112 124M70 125H124"), .ink, 2.6)
        box(251, 25, 60, 106, .shade, corner: 14, line: 0)
        box(247, 21, 60, 106, .sheet, corner: 14, line: 2.6)
        box(269, 26, 16, 5, .inkLine, corner: 3, line: 0)
        box(253, 40, 48, 40, .rule, line: 0)
        box(253, 86, 48, 34, .coral, line: 0)
        // The cord: its loops run while something is on its way, and it hangs still once everything is there.
        let loops = isOn ? max(1 - min(1, landing(t, 0.5, 0.05)), busy) : 0, run = seconds / 0.72
        let cord = Path { path in
            for step in 0...90 {
                let u = Double(step) / 90, a = (u * 5 + run) * 2 * .pi, r = loops * 7 * sin(.pi * u)
                let point = CGPoint(x: 160 + 86 * u + r * sin(a), y: 66 + 12 * sin(.pi * u) - r * cos(a))
                if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
        }
        line(cord, isOn ? .penRed : .ink, 2.4, amount: isOn ? 1 : 0.3)
        guard isOn else { return }
        func go(_ index: Int, _ start: Double, from: CGPoint, to: CGPoint) {
            guard index < max(sites, 2), t > start else { return }
            let p = eased(span(t, start, start + 0.2))
            at(mix(from.x, to.x, p), mix(from.y, to.y, p) - 34 * sin(.pi * p), opacity: span(t, start, start + 0.03)) { $0.site(index, -9, -9, 18) }
        }
        go(0, 0.06, from: CGPoint(x: 92, y: 90), to: CGPoint(x: 265, y: 60))
        go(1, 0.14, from: CGPoint(x: 118, y: 90), to: CGPoint(x: 289, y: 60))
        guard tabs else { return }
        go(2, 0.3, from: CGPoint(x: 265, y: 103), to: CGPoint(x: 104, y: 72))
        go(3, 0.38, from: CGPoint(x: 289, y: 103), to: CGPoint(x: 132, y: 72))
    }

    /// The sun goes down and the moon comes up, and night comes over the page from their side. `system`: all day and all night, then half of each.
    func look(_ t: Double, _ look: AppLook, websites: Bool) {
        let turn = eased(span(t, 0.16, 0.5))
        let night = switch look {
        case .light: 1 - turn
        case .dark: turn
        case .system: mix(eased(span(t, 0.08, 0.34)), 0.5, eased(span(t, 0.52, 0.76)))
        }
        let sunk = min(1, max(0, night * 2 - 1)), risen = min(1, night * 2)
        at(49, 60 + 130 * sunk, scale: 2.6) { pen in
            pen.at(0, 0, turn: t * 90) { $0.at(-12, -12) { $0.line(Sky.rays, .inkLine, 1.6) } }
            pen.at(-12, -12) { pen in
                pen.canvas.fill(PenDrawing.read(Sky.sun), with: .color(.sun))
                pen.line(Sky.sun, .inkLine, 1.6)
            }
        }
        at(291, 190 - 130 * risen, scale: 2.4, turn: 12 * (1 - risen)) { pen in
            pen.at(-12, -12) { pen in
                pen.canvas.fill(PenDrawing.read(Sky.moon), with: .color(.sun))
                pen.line(Sky.moon, .inkLine, 1.7)
            }
        }
        box(99, 20, 150, 240, .shade, corner: 22, line: 0)
        lookPage(isNight: false, bar: false)
        // Its edge leans, and is out of sight at both ends.
        let edge = mix(275, 65, night)
        var dark = self
        dark.canvas.clip(to: Path { path in
            path.addLines([CGPoint(x: edge + 30, y: 0), CGPoint(x: 400, y: 0), CGPoint(x: 400, y: 260), CGPoint(x: edge - 34, y: 260)])
            path.closeSubpath()
        })
        dark.lookPage(isNight: websites, bar: true)
        line(Path(roundedRect: CGRect(x: 95, y: 16, width: 150, height: 240), cornerRadius: 22), .inkLine, 2.6)
    }

    /// A page with a picture, which is the same day and night, and the app's bar.
    private func lookPage(isNight: Bool, bar: Bool) {
        let paper = isNight ? Color.night : .sheet, words = isNight ? Color.sheet.opacity(0.42) : .rule
        box(95, 16, 150, 240, paper, corner: 22, line: 0)
        box(154, 23, 32, 7, isNight ? .black : .inkLine, corner: 4, line: 0)
        rule(109, 38, 64, isNight ? .sheet : .inkLine, high: 7)
        box(109, 52, 122, 34, .sky, corner: 6, line: 0)
        dot(207, 64, 6, .sun)
        box(109, 76, 122, 10, .coral, corner: 4, line: 0)
        for (index, width) in [122.0, 104, 116].enumerated() { rule(109, 93 + Double(index) * 10, width, words) }
        box(105, 114, 130, 20, bar ? .night : .sheet, corner: 10, line: 2)
        rule(121, 122, 40, bar ? .sheet : .inkLine)
    }

    /// A few letters, and what drops out below them.
    func search(_ t: Double, engine: String, suggests: Bool) {
        at(170, 0, scale: landing(t, 0.02, 0.08)) { pen in
            if suggests {
                for (index, width) in [104.0, 78, 92].enumerated() {
                    let p = landing(t, 0.34 + Double(index) * 0.05, 0.06)
                    pen.at(0, 60 + Double(index) * 26 * min(p, 1.1), opacity: p * 2) { pen in
                        pen.box(-108, 0, 216, 32, .sheet, corner: 9)
                        pen.line("M-93 12A5 5 0 1 0 -92.9 12M-89 20L-85 24", .inkLine, 1.8)
                        pen.rule(-74, 14, width, high: 6)
                        pen.rule(-74, 14, 34, .inkLine, high: 6)
                    }
                }
            }
            pen.box(-117, 33, 242, 40, .shade, corner: 13, line: 0)
            pen.box(-121, 29, 242, 40, .sheet, corner: 13, line: 2.6)
            pen.box(-111, 38, 22, 22, EngineMark.color(of: engine), corner: 6.6, line: 0)
            if let shape = EngineMark.shapes[engine] { pen.at(-106.6, 42.4, scale: 13.2 / 24) { $0.canvas.fill(PenDrawing.read(shape), with: .color(.white)) } }
            let typed = span(t, 0.1, 0.3)
            if typed > 0 { pen.rule(-78, 46, 34 * typed, .inkLine, high: 6) }
            if typed < 1 || Int(t * 9) % 2 == 1 { pen.rule(-74 + 34 * typed, 41, 2.5, .penRed, high: 16) }
        }
    }

    /// The clock runs back, and what was open then comes in.
    func history(_ t: Double, sites: Int) {
        dot(77, 74, 43, .shade)
        dot(73, 70, 43, .inkLine)
        dot(73, 70, 40.4, .sheet)
        for hour in 0..<12 { at(73, 70, turn: Double(hour) * 30) { $0.line("M0 -35V-32") } }
        let back = eased(span(t, 0.05, 0.7))
        at(73, 70, turn: -back * 720) { $0.line("M0 0V-27", .inkLine, 3) }
        at(73, 70, turn: 120 - back * 60) { $0.line("M0 0V-18", .penRed, 3.6) }
        dot(73, 70, 3.5, .inkLine)
        for (index, width) in [92.0, 70, 104, 60].enumerated() {
            let p = landing(t, 0.12 + Double(index) * 0.14, 0.06)
            at(144 + (1 - min(p, 1.1)) * 60, 14 + Double(index) * 30, opacity: p * 1.5) { pen in
                pen.box(0, 0, 160, 25, .sheet, corner: 8)
                pen.site(index, 5, 4.5, 16)
                pen.rule(29, 10, width)
            }
        }
    }

    func files(_ t: Double) {
        box(118, 84, 104, 14, .rule, corner: 5, line: 2.2)
        for (index, color) in [Color.penRed, .sky, .coral].enumerated() {
            let start = Double(index) * 0.22, p = 1 - pow(1 - span(t, start, start + 0.3), 3)
            guard p > 0, p < 1 else { continue }
            at(148 + Double(index) * 14, mix(-30, 80, p), turn: (1 - p) * (index % 2 == 1 ? 16 : -14), opacity: (1 - p) * 6) { pen in
                pen.box(0, 0, 30, 38, .sheet, corner: 4)
                pen.box(5, 20, 20, 9, color, corner: 2, line: 0)
            }
        }
        box(116, 96, 116, 38, .shade, corner: 8, line: 0)
        box(112, 92, 116, 38, .coral, corner: 8, line: 2.6)
        box(158, 106, 24, 7, .sheet, corner: 4)
    }

    /// Three pages lie down, and a ribbon falls into them.
    func read(_ t: Double) {
        for (index, color) in [Color.sky, .sun, .coral].enumerated() {
            let come = landing(t, 0.06 + Double(index) * 0.13, 0.09)
            at(92 + Double(index) * 52 + (1 - come) * 210, 76, turn: Double(index - 1) * 7 + (1 - come) * 30, opacity: come * 2) { pen in
                pen.box(-20, -34, 46, 66, .shade, corner: 7, line: 0)
                pen.box(-24, -38, 46, 66, .sheet, corner: 7, line: 2.4)
                pen.box(-17, -31, 32, 20, color, corner: 4, line: 0)
                for (line, width) in [32.0, 27, 30, 16].enumerated() { pen.rule(-17, -4 + Double(line) * 8, width, high: 4) }
            }
        }
        at(248, mix(-30, 46, landing(t, 0.56, 0.09))) { pen in
            let ribbon = PenDrawing.read("M-9 -24H9V20L0 11 -9 20Z")
            pen.canvas.fill(ribbon, with: .color(.penRed))
            pen.line(ribbon, .inkLine, 2.4)
        }
    }

    /// The marker runs over three lines of a page, each in another color.
    func marks(_ t: Double) {
        box(75, 25, 200, 130, .shade, corner: 14, line: 0)
        box(70, 20, 200, 130, .sheet, corner: 14, line: 2.6)
        let lines: [(y: Double, width: Double, ink: Color, from: Double, to: Double)] = [(44, 168, .marker("yellow"), 0.1, 0.32), (66, 150, .marker("green"), 0.36, 0.56), (110, 96, .marker("blue"), 0.6, 0.74)]
        for line in lines {
            rule(84, line.y - 7, (line.width + 8) * eased(span(t, line.from, line.to)), line.ink, high: 18)
            rule(88, line.y, line.width, .inkLine)
        }
        rule(88, 88, 162)
        let now = lines.first { t < $0.to + 0.02 } ?? lines[2]
        at(88 + (now.width + 4) * eased(span(t, now.from, now.to)), now.y + 4, turn: 28, opacity: 1 - span(t, 0.8, 0.9)) { pen in
            pen.box(-7, -46, 14, 34, now.ink, corner: 3, line: 2.2)
            let tip = PenDrawing.read("M-7 -12H7L3 -2H-3Z")
            pen.canvas.fill(tip, with: .color(.sheet))
            pen.line(tip, .inkLine, 2.2)
        }
    }

    /// A list is written, and two of its lines are done.
    func notes(_ t: Double) {
        box(105, 21, 138, 130, .shade, corner: 8, line: 0)
        box(100, 16, 138, 130, .sun, corner: 8, line: 2.6)
        rule(114, 32, 70 * eased(span(t, 0.04, 0.16)), .inkLine, high: 7)
        for (index, width) in [78.0, 60, 70].enumerated() {
            let y = 54 + Double(index) * 24, start = 0.16 + Double(index) * 0.08
            box(114, y, 15, 15, .sheet, corner: 4)
            rule(138, y + 5, width * eased(span(t, start, start + 0.12)), .inkLine.opacity(0.34), high: 6)
            guard index < 2 else { continue }
            let done = span(t, 0.5 + Double(index) * 0.12, 0.58 + Double(index) * 0.12)
            at(116, y + 7) { pen in
                pen.line("M0 0C3 2 5 4 6.5 7 9 -2 13 -8 18 -12", .penRed, 3.2, amount: done)
                pen.line("M21 1H\(22 + width)", .inkLine, 2.2, amount: done)
            }
        }
    }

    /// Time goes by, and the tabs go into the drawer one after the other. The one that is read stays.
    func putAway(_ t: Double, isOff: Bool) {
        dot(57, 74, 37, .shade)
        dot(53, 70, 37, .inkLine)
        dot(53, 70, 34.4, .sheet)
        for hour in 0..<12 { at(53, 70, turn: Double(hour) * 30) { $0.line("M0 -30V-27.5", .inkLine, 2) } }
        let on = eased(span(t, 0.05, 0.8))
        at(53, 70, turn: on * 720) { $0.line("M0 0V-22", .inkLine, 2.8) }
        at(53, 70, turn: on * 60 - 40) { $0.line("M0 0V-15", .penRed, 3.4) }
        dot(53, 70, 3.2, .inkLine)
        box(216, 104, 112, 34, .shade, corner: 8, line: 0)
        box(212, 94, 112, 14, .rule, corner: 5, line: 2.2)
        for (index, width) in [48.0, 36, 52, 42].enumerated() {
            let start = 0.26 + Double(index) * 0.14, gone = isOff || index == 3 ? 0 : eased(span(t, start, start + 0.16)), come = landing(t, Double(index) * 0.03, 0.06)
            guard gone < 1 else { continue }
            at(mix(112, 232, gone), mix(12 + Double(index) * 25, 98, gone) - sin(.pi * gone) * 26 + (1 - come) * 30, scale: mix(1, 0.8, gone), turn: gone * 14, opacity: come * 2) { pen in
                pen.box(0, 0, 88, 20, .sheet, corner: 7)
                pen.site(index, 4, 3, 14)
                pen.rule(24, 8, width)
            }
        }
        box(212, 100, 112, 34, .coral, corner: 8, line: 2.6)
        box(256, 113, 24, 7, .sheet, corner: 4)
    }

    func smallVideo(_ t: Double, isOn: Bool) {
        box(99, 14, 150, 116, .shade, corner: 12, line: 0)
        box(95, 10, 150, 116, .sheet, corner: 12, line: 2.6)
        let turn = eased(span(t, 0.36, 0.52)), fly = isOn ? turn : 0
        at(0, 0, opacity: 1 - turn) { pen in
            for (index, width) in [96.0, 122, 70].enumerated() { pen.rule(105, 90 + Double(index) * 11, width) }
        }
        at(mix(14, 0, turn), 0, opacity: turn) { pen in
            pen.rule(105, 22, 76, high: 8)
            for (index, width) in [126.0, 118, 130, 104, 122, 88].enumerated() { pen.rule(105, 42 + Double(index) * 13, width) }
        }
        // A sun that goes up and down behind a hill: it plays all the while.
        at(mix(105, 186, fly), mix(20, 86, fly) - sin(.pi * fly) * 10, scale: mix(1, 0.72, fly), opacity: isOn ? 1 : 1 - turn) { pen in
            let way = span(t, 0.04, 0.96)
            pen.box(0, 0, 130, 60, .sky, corner: 8, line: 2.6)
            pen.dot(18 + way * 94, 40 - sin(.pi * way) * 24, 8, .sun)
            pen.box(3, 44, 124, 13, .coral, corner: 5, line: 0)
            pen.line("M3 44H127", .inkLine, 2.2)
        }
    }

    /// Crossed out by the red pen, and the page closes up. Without it they stay and wave.
    func ads(_ t: Double, isBlocking: Bool) {
        phone()
        let gone = isBlocking ? eased(span(t, 0.42, 0.54)) : 0
        at(0, -32 * gone) { pen in
            for (index, width) in [122.0, 112, 118].enumerated() { pen.rule(109, 86 + Double(index) * 10, width) }
            pen.at(0, -32 * gone) { pen in for (index, width) in [120.0, 108, 122, 90].enumerated() { pen.rule(109, 152 + Double(index) * 10, width) } }
        }
        func ad(_ y: Double, _ color: Color, _ start: Double) {
            let p = landing(t, start, 0.05) * (1 - gone), high = 30 * min(p, 1.08)
            at(170, y + 15, turn: isBlocking ? 0 : 2 * sin(t * 40 + y) * (1 - span(t, 0.7, 0.85)), opacity: p * 1.5) { pen in
                pen.box(-61, -high / 2, 122, high, color)
                guard high >= 12 else { return }
                pen.at(-42, 0, scale: min(1, p), turn: t * 160) { $0.line("M0 -9V9M-9 0H9M-6.4 -6.4L6.4 6.4M-6.4 6.4L6.4 -6.4", .inkLine, 2.4) }
                pen.rule(-22, -7, 48, .inkLine)
                pen.rule(-22, 3, 34, .penRed, high: 8)
                guard isBlocking else { return }
                let drawn = span(t, start + 0.16, start + 0.25)
                pen.line("M-54 -12C-20 -4 20 6 54 12", .penRed, 4, amount: min(1, drawn * 2))
                pen.line("M54 -12C20 -2 -22 4 -54 13", .penRed, 4, amount: drawn * 2 - 1)
            }
        }
        ad(50, .sun, 0.04)
        ad(118 - 32 * gone, .sky, 0.1)
    }

    /// The banner comes up, and somebody else presses no.
    func cookies(_ t: Double, isRejecting: Bool) {
        phone()
        for (index, width) in [122.0, 110, 118, 104, 122, 112, 96, 118, 88].enumerated() { rule(109, 54 + Double(index) * 10, width) }
        let y = 80 + 64 * (1 - landing(t, 0.08, 0.06)) + 64 * (isRejecting ? eased(span(t, 0.56, 0.66)) : 0)
        box(101, y, 138, 66, .sheet, corner: 10, line: 2.4)
        cookie(110, y + 9, 24)
        rule(142, y + 11, 82)
        rule(142, y + 20, 60)
        box(142, y + 31, 48, 17, .inkLine, line: 0)
        at(0, y) { pen in
            pen.line("M160 40L164 44 172 35", .sheet, 2.4)
            pen.box(196, 31, 34, 17, .sheet)
            pen.line("M209 35.5L217 43.5M217 35.5L209 43.5")
        }
        guard isRejecting else { return }
        let come = eased(span(t, 0.22, 0.42)), down = span(t, 0.44, 0.48) - span(t, 0.52, 0.56)
        at(mix(290, 214, come), mix(130, y + 40, come), scale: 1.12 - 0.22 * down, opacity: span(t, 0.18, 0.24) * (1 - span(t, 0.6, 0.66))) { pen in
            pen.dot(0, 0, 11, .penRed.opacity(0.19))
            pen.line("M7 -9C-3 -15 -14 -7 -12 3 -10 13 0 16 9 10 18 4 14 -4 8 -9", .penRed, 2.4)
        }
    }

    /// From the page to one of three Spaces, along a dashed line.
    func paths(_ t: Double) {
        box(29, 30, 96, 88, .shade, corner: 11, line: 0)
        box(25, 26, 96, 88, .sheet, corner: 11, line: 2.6)
        rule(36, 38, 46, .inkLine, high: 7)
        for (index, width) in [72.0, 60, 74, 40].enumerated() { rule(36, 55 + Double(index) * 13, width, index == 1 ? .sky : .rule, high: 6) }
        for (index, color) in [Color.coral, .sun, .sky].enumerated() {
            let hop = index == 1 ? sin(span(t, 0.62, 0.78) * .pi) * 6 : 0
            box(259, 14 + Double(index) * 40, 46, 34, .shade, corner: 10, line: 0)
            at(278, 27 + Double(index) * 40 - hop) { $0.box(-23, -17, 46, 34, color, corner: 10, line: 2.6) }
        }
        let way = Path { path in
            path.move(to: CGPoint(x: 98, y: 71))
            path.addCurve(to: CGPoint(x: 250, y: 67), control1: CGPoint(x: 140, y: 20), control2: CGPoint(x: 200, y: 110))
        }
        let gone = eased(span(t, 0.12, 0.62))
        guard gone > 0 else { return }
        canvas.stroke(way.trimmedPath(from: 0, to: gone), with: .color(.ink), style: .init(lineWidth: 2.4, lineCap: .round, dash: [0.1, 7]))
        guard let point = way.trimmedPath(from: 0, to: gone).currentPoint, let before = way.trimmedPath(from: 0, to: max(0.001, gone - 0.03)).currentPoint else { return }
        at(point.x, point.y, turn: atan2(point.y - before.y, point.x - before.x) * 180 / .pi) { pen in
            let plane = PenDrawing.read("M-14 -10L16 0 -14 10 -8 0Z")
            pen.canvas.fill(plane, with: .color(.sheet))
            pen.line(plane, .inkLine, 2.4)
            pen.line("M-8 0H16", .penRed, 2.2)
        }
    }

    /// Line by line, as the pen passes it.
    func translate(_ t: Double) {
        phone()
        for (index, pair) in [(122.0, 96.0), (100, 118), (116, 84), (92, 122), (120, 104), (70, 90)].enumerated() {
            let p = eased(span(t, 0.12 + Double(index) * 0.1, 0.26 + Double(index) * 0.1)), y = 56 + Double(index) * 13
            rule(109, y, pair.0 * (1 - p), .rule, high: 6)
            rule(109 + 122 - 122 * p, y, max(0, min(pair.1, 122 * p)), .coral, high: 6)
        }
        for (x, words, turn) in [(52.0, "M-13 -3C-9 2 -4 5 3 6M0 -9C-1 -1 -5 6 -13 9M-15 -9H4", 0.0), (290, "M-9 11L0 -12 9 11M-6 4H6", 0)] {
            let come = landing(t, x < 100 ? 0.03 : 0.5, 0.08)
            at(x, 66, scale: come, turn: turn) { pen in
                pen.box(-25, -25, 54, 54, .shade, corner: 15, line: 0)
                pen.box(-28, -28, 54, 54, .sheet, corner: 15, line: 2.6)
                pen.line(words, x < 100 ? .inkLine : .penRed, 3.2)
            }
        }
    }

    /// The lock falls into place, or opens.
    func lock(_ t: Double, isOn: Bool) {
        phone()
        at(170, 82, scale: landing(t, 0.02, 0.1)) { pen in
            let mask = PenDrawing.read("M-34 -16C-20 -24 -8 -18 0 -14 8 -18 20 -24 34 -16 36 6 24 20 10 14 4 11 -4 11 -10 14 -24 20 -36 6 -34 -16Z")
            pen.canvas.fill(mask, with: .color(.inkLine))
            for side in [-1.0, 1] { pen.canvas.fill(Path(ellipseIn: CGRect(x: side * 17 - 8, y: -6, width: 16, height: 9)), with: .color(.sheet)) }
        }
        let fall = landing(t, 0.3, 0.1), open = isOn ? 1 - eased(span(t, 0.55, 0.68)) : eased(span(t, 0.55, 0.68))
        at(218, mix(-20, 104, fall)) { pen in
            pen.at(0, -10 - 7 * open) { $0.line("M-9 6V-4C-9 -16 9 -16 9 -4V\(open > 0.5 ? 0 : 6)", .inkLine, 4) }
            pen.box(-17, -8, 34, 28, .sun, corner: 7, line: 2.6)
            pen.dot(0, 4, 3, .inkLine)
            pen.line("M0 5V11", .inkLine, 2.6)
        }
    }

    /// Every site sits on its cookie.
    func sites(_ t: Double, count: Int) {
        for index in 0..<count {
            let x = 170 + (Double(index) - Double(count - 1) / 2) * 58, come = landing(t, 0.02 + Double(index) * 0.05, 0.06), hop = sin(span(t, 0.4 + Double(index) * 0.08, 0.56 + Double(index) * 0.08) * .pi) * 9
            at(x, 72 + (1 - come) * 90) { pen in
                pen.cookie(-23, -4 - hop * 0.3, 46)
                pen.at(0, -16 - hop, turn: hop * 0.8) { pen in
                    pen.box(-16, -16, 32, 32, .sheet, corner: 10, line: 2.2)
                    pen.site(index, -14, -14, 28)
                }
            }
        }
    }

    /// The broom takes what is chosen along.
    func clear(_ t: Double, chosen: [Double], sweep: Double, tick: Double) {
        line(PenDrawing.read("M30 112C110 108 230 116 312 111"), .ink, 2.4)
        let broom = mix(8, 372, sweep)
        for (index, amount) in chosen.prefix(3).enumerated() {
            let x = 78 + Double(index) * 62, gone = span(broom, x - 6, x + 34), come = landing(t, 0.02 + Double(index) * 0.06, 0.08)
            guard gone < 1, amount > 0.01 else { continue }
            at(x + gone * 46, 84 - sin(gone * .pi) * 20 + (1 - come) * 70, scale: min(1.1, amount) * (1 - gone * 0.35), turn: gone * 70, opacity: 1 - gone) { pen in
                switch index {
                case 0:
                    pen.dot(3, 3, 23, .shade)
                    pen.dot(0, 0, 23, .inkLine)
                    pen.dot(0, 0, 20.5, .sheet)
                    pen.at(0, 0, turn: -t * 360) { $0.line("M0 0V-13", .inkLine, 2.8) }
                    pen.line("M0 0L8 5", .penRed, 2.8)
                case 1: pen.cookie(-23, -23, 46)
                default:
                    pen.box(-15, -20, 36, 44, .shade, line: 0)
                    pen.box(-18, -23, 36, 44, .sheet, line: 2.2)
                    pen.box(-12, -16, 24, 16, .sky, corner: 3, line: 0)
                    pen.rule(-12, 5, 24, high: 4)
                    pen.rule(-12, 12, 16, high: 4)
                }
            }
        }
        // It stands at the right, goes around to the left and comes through.
        let isSweeping = sweep > 0
        at(isSweeping ? mix(284, broom, span(sweep, 0, 0.08)) : 284, 106, turn: isSweeping ? sin(sweep * 34) * 13 : -6, opacity: 1 - span(sweep, 0.97, 1)) { pen in
            pen.line(PenDrawing.read("M4 -40L16 -84"), .ink, 5)
            let straw = PenDrawing.read("M-10 -40C-2 -46 10 -46 17 -38 20 -24 20 -10 24 4 8 8 -10 8 -24 3 -17 -10 -14 -24 -10 -40Z")
            pen.canvas.fill(straw, with: .color(.sun))
            pen.line(straw, .inkLine, 2.4)
            pen.line("M-9 -32C0 -36 10 -36 18 -31M-6 -20L-10 0M4 -22V3M13 -20L15 1", .inkLine, 2)
        }
        if tick > 0 { line("M148 62C156 70 163 80 169 90 180 66 194 46 212 32", .penRed, 6, amount: min(1, tick)) }
    }
}

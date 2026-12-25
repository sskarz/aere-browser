//
//  FirstRunDrawing.swift
//  Aere for iPhone, both apps
//
//  (First run, 2026-12-24) The one drawing over all pages: the same things move from page to page, and nothing pops in. The line between
//  the phone and the Mac is as untangled as the connection is far along.
//

import Foundation
import SwiftUI

/// What is in the drawing, 360 by 360.
struct FirstRunScene: Equatable {
    struct Slip: Equatable, Identifiable {
        /// By its place: the slips stay, what is on them changes.
        let id: Int
        var name = ""
        var pins = ""
        /// On a light phone, and on a dark one.
        var light: Paper?, dark: Paper?
    }
    /// A Space can be dark while the phone is light.
    struct Paper: Equatable {
        var color: Color
        var isDark: Bool
    }
    /// Cue, the agents' face: large, drawn from the tangle, or looking over something.
    enum Peek { case large, mac, phone }
    enum Slips: Equatable { case none, empty(isLarge: Bool), shown([Slip]) }

    var hasMark = false
    /// The Mac is large, and its screen shows what to press there.
    var film: FilmReel?
    var slips = Slips.none
    /// The Mac on the right of the line, or above the slips. `mac`: not known which one yet.
    var macs: [MachineKind] = []
    var hasLine = false
    /// 1 is all loops, 0 is straight.
    var tangle = 1.0
    /// "482 913", over the Mac.
    var digits = ""
    var isDone = false
    var hasAlert = false
    var cue: Peek?
    /// The phone waits for something: the loops run along the line, and the cursor in the title blinks. Nothing on the page may look stuck.
    var isWaiting = false
    /// The Mac doesn't answer: the line falls short and reaches for it again.
    var isAsleep = false

    /// The phone, and a Mac that isn't connected yet.
    static let tangled = FirstRunScene(macs: [.mac], hasLine: true)
}

struct FirstRunDrawing: View {
    let scene: FirstRunScene
    let words: String
    /// Without motion one page's drawing fades into the next one's.
    var page = ""
    /// Since when the film runs.
    var filmStart = Date.now
    /// How far the loops ran in the waits before this one, and since when they run now: they go on from where they were.
    @State private var ran = 0.0
    @State private var runsSince: Date?
    @Environment(\.accessibilityReduceMotion) private var isCalm

    /// Seconds until a loop is where the next one was.
    private static let loopTime = 1.5
    static let side: CGFloat = 360

    var body: some View {
        GeometryReader { space in
            let scale = min(space.size.width, space.size.height) / Self.side
            ZStack { TimelineView(.animation(minimumInterval: 1 / 30, paused: !runs)) { time in ZStack { all(run: run(at: time.date)) } }.id(isCalm ? page : "").transition(.opacity) }
                .frame(width: Self.side, height: Self.side)
                .scaleEffect(scale)
                .position(x: space.size.width / 2, y: space.size.height / 2)
        }
        // For everybody the size of the drawing stays; only the words grow.
        .dynamicTypeSize(.large)
        .environment(\.layoutDirection, .leftToRight)
        .animation(isCalm ? .easeInOut(duration: 0.25) : .spring(duration: 0.7, bounce: 0.22), value: isCalm ? nil : scene)
        .animation(isCalm ? .easeInOut(duration: 0.25) : nil, value: page)
        .onChange(of: runs, initial: true) { _, runs in
            if runs { runsSince = .now } else { (ran, runsSince) = (run(at: .now), nil) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(words)
        .accessibilityAddTraits(.isImage)
    }

    /// Only where something can run: the line, or the edges of the empty slips.
    private var runs: Bool {
        guard scene.isWaiting || scene.isAsleep, !isCalm else { return false }
        if case .empty = scene.slips { return true }
        return scene.hasLine
    }

    /// In loops. It only grows: starting over at 0 could slide the dashes back while the page changes.
    private func run(at date: Date) -> Double {
        ran + (runsSince.map { max(0, date.timeIntervalSince($0)) } ?? 0) / Self.loopTime
    }

    @ViewBuilder private func all(run: Double) -> some View {
        let hasTwo = scene.macs.count > 1 && scene.hasLine, kind = scene.macs.first ?? .mac
        let foot = 146 + (MachinePicture.foot(kind) - MachinePicture.middle(kind)) * 3.9
        Group {
            UntangledLine(tangle: scene.tangle, spread: hasTwo ? 1 : 0, foot: foot, short: scene.isAsleep ? 1 : 0, run: run)
                .stroke(scene.tangle > 0.5 ? Color.inkSoft : .ink, style: StrokeStyle(lineWidth: scene.isDone ? 5 : 4, lineCap: .round, lineJoin: .round))
                .opacity(scene.hasLine ? 1 : 0)
            UntangledLine(tangle: scene.tangle, spread: 1, foot: foot, isSecond: true, run: run)
                .stroke(Color.ink, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                .opacity(hasTwo ? 1 : 0)
        }
        AereMark(isShown: scene.hasMark)
        CueOpening(isShown: scene.cue == .large)
        FilmMac(reel: scene.film, start: filmStart)
        // Behind the machine it looks over, and down there when it hides.
        CueMark(look: scene.cue == .mac && !scene.isDone ? CGSize(width: -1, height: 0.7) : .zero, isShut: scene.isAsleep, blinks: scene.cue == .mac || scene.cue == .phone)
            .scaleEffect(scene.cue == .phone ? 0.075 : 0.105).position(cuePlace).opacity(scene.cue == .mac || scene.cue == .phone ? 1 : 0)
        machine(.phone, isShown: scene.hasLine || scene.hasAlert, x: scene.hasAlert ? 180 : 66, y: scene.hasAlert ? 206 : 262, scale: scene.hasAlert ? 7.4 : 3.8, line: scene.hasAlert ? 6 : 4.4)
        // Each kind is there all the time: one fades into the other, where the Mac stands.
        ForEach([MachineKind.mac, .iMac, .macMini, .macBook, .macStudio, .macPro], id: \.self) { each in
            let isFirst = scene.macs.first == each, isSecond = hasTwo && scene.macs[1] == each && !isFirst
            machine(each, isShown: scene.film == nil && (isFirst || isSecond), x: isSecond ? 256 : macPlace.x + (hasTwo ? 2 : 0), y: isSecond ? 220 : hasTwo ? 84 : macPlace.y, scale: hasTwo ? 3 : macPlace.scale)
        }
        if hasTwo, scene.macs[0] == scene.macs[1] { machine(scene.macs[1], isShown: true, x: 256, y: 220, scale: 3).transition(.opacity) }
        SmallDigits(digits: scene.digits).scaleEffect(scene.digits.isEmpty ? 0.7 : 1).position(x: 250, y: 78).opacity(scene.digits.isEmpty ? 0 : 1)
        ForEach(slips) { SlipView(slip: $0.slip, isEmpty: $0.isEmpty, run: run, isFirst: $0.id == 0).scaleEffect($0.scale).rotationEffect(.degrees($0.turn)).position(x: $0.x, y: $0.y).opacity($0.opacity) }
        Snores(run: run).position(x: 316, y: 52).opacity(scene.isAsleep ? 1 : 0)
        RingingBell(isOn: scene.hasAlert).position(x: 180, y: 244).opacity(scene.hasAlert ? 1 : 0)
        AlertSlip().rotationEffect(.degrees(-1.5)).scaleEffect(scene.hasAlert ? 1 : 0.7).position(x: 180, y: scene.hasAlert ? 128 : 40).opacity(scene.hasAlert ? 1 : 0)
        Tick().scaleEffect(scene.isDone ? 1 : 0.2).position(x: 196, y: 254).opacity(scene.isDone ? 1 : 0)
    }

    private func machine(_ kind: MachineKind, isShown: Bool, x: CGFloat, y: CGFloat, scale: CGFloat, line: CGFloat = 4.4) -> some View {
        let scale = isShown ? scale : scale * 0.72
        return MachinePicture(kind: kind, line: line / scale)
            .offset(y: MachinePicture.size.height / 2 - MachinePicture.middle(kind))
            .scaleEffect(scale)
            .position(x: x, y: y)
            .opacity(isShown ? 1 : 0)
    }

    private var macPlace: (x: CGFloat, y: CGFloat, scale: CGFloat) {
        if scene.hasLine { return (250, 146, 3.9) }
        return switch scene.slips {
        case .shown: (180, 62, 2.4)
        case .empty(let isLarge): isLarge ? (180, 56, 2.2) : (180, 76, 3.2)
        case .none: scene.film == nil ? (180, 62, 1.6) : (180, 126, 3.2)
        }
    }

    private var cuePlace: CGPoint {
        switch scene.cue {
        case .mac: CGPoint(x: 250, y: scene.isAsleep ? 92 : 75)
        case .phone: CGPoint(x: 66, y: 190)
        // On its way: down behind the Mac at first, then up out of the phone.
        case nil, .large: scene.digits.isEmpty && !scene.hasAlert ? CGPoint(x: 250, y: 150) : CGPoint(x: 66, y: 256)
        }
    }

    private struct Placed: Identifiable {
        var slip: FirstRunScene.Slip
        var isEmpty = false
        var x: CGFloat = 180, y: CGFloat = 0, scale: CGFloat = 1, turn = 0.0, opacity = 1.0
        var id: Int { slip.id }
    }

    /// Always four, so that they move and fade instead of coming and going.
    private var slips: [Placed] {
        let turns = [-2.2, 1.4, -1.1, 1.8]
        return (0..<4).map { index in
            let blank = FirstRunScene.Slip(id: index), at = CGFloat(index)
            switch scene.slips {
            case .shown(let all) where index < all.count:
                let gap: CGFloat = all.count > 3 ? 58 : 78, top: CGFloat = all.count > 3 ? 142 : [206, 176, 144][max(0, all.count - 1)]
                return Placed(slip: all[index], x: 180 + (at - 1) * 5, y: top + at * gap, turn: turns[index])
            case .empty(let isLarge) where index < 3:
                return Placed(slip: blank, isEmpty: true, y: isLarge ? 144 + at * 78 : 186 + at * 60, scale: isLarge ? 0.88 : 0.66, turn: turns[index], opacity: 0.5)
            // Into the phone they go, or out of the Mac they come.
            default: return Placed(slip: blank, isEmpty: true, x: scene.hasLine ? 66 : 180, y: scene.hasLine ? 240 + at * 21 : 144 + at * 58, scale: scene.hasLine ? 0.2 : 0.8, opacity: 0)
            }
        }
    }
}

// MARK: - The line

/// From the phone to the Mac's foot. `spread`: 0 with one Mac, 1 with two, then it ends at the side of one of them.
nonisolated struct UntangledLine: Shape {
    var tangle: Double
    var spread: Double
    var foot: Double
    var isSecond = false
    /// 1: it doesn't get to the Mac.
    var short = 0.0
    /// The loops' way along the line, in loops. Not animated: whoever draws it says where it is now.
    var run = 0.0

    var animatableData: AnimatablePair<AnimatablePair<Double, Double>, AnimatablePair<Double, Double>> {
        get { AnimatablePair(AnimatablePair(tangle, short), AnimatablePair(spread, foot)) }
        set { (tangle, short, spread, foot) = (newValue.first.first, newValue.first.second, newValue.second.first, newValue.second.second) }
    }

    func path(in rect: CGRect) -> Path {
        // A spring goes a little too far: a line can't be less than straight.
        let k = max(0, tangle), e = spread
        let start = CGPoint(x: 103, y: 262)
        let end = isSecond ? CGPoint(x: 198, y: 252) : CGPoint(x: 250 - 48 * e, y: foot + (94 - foot) * e)
        let plain = CGPoint(x: 180 + k * 66, y: isSecond ? 286 + k * 16 : 296 + k * 30)
        let middle = CGPoint(x: plain.x + (150 - plain.x) * e, y: isSecond ? plain.y : plain.y + (110 + k * 10 - plain.y) * e)
        // It stretches, almost gets there, and falls back.
        let reach = 1 - short * (0.56 - 0.36 * pow(sin(.pi * run / 2.2), 4))
        return Path { path in
            for step in 0...132 {
                let t = Double(step) / 132 * reach, u = 1 - t, round = 19 * k * sin(.pi * t), angle = (t * 6 - run) * 2 * .pi
                let x = u * u * start.x + 2 * u * t * middle.x + t * t * end.x, y = u * u * start.y + 2 * u * t * middle.y + t * t * end.y + short * t * t * 34
                let point = CGPoint(x: x + round * sin(angle), y: y - round * (1 - cos(angle)) * 0.9)
                if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
        }
    }
}

// MARK: - Things in it

/// Aere's mark. The first time it is a tangle that a hand untangles.
struct AereMark: View {
    let isShown: Bool
    @State private var drawn = 0.0
    @State private var untangled = 0.0
    @State private var filled = 0.0
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        let untangled = isCalm ? 1 : untangled, filled = isCalm ? 1 : filled
        ZStack {
            RoundedRectangle(cornerRadius: 95, style: .circular).fill(Color.card).frame(width: 764, height: 550).position(x: 512, y: 525).opacity(filled)
            OpeningLine(untangled: untangled).trim(from: 0, to: isCalm ? 1 : drawn).stroke(Color.ink, style: StrokeStyle(lineWidth: 17 + 33 * untangled, lineCap: .round, lineJoin: .round))
            Checker(side: 11).fill(Color.ink).frame(width: 54, height: 230).scaleEffect(y: filled).position(x: 329, y: 624).opacity(filled)
            Rectangle().fill(Color.signal).frame(width: 54, height: 230).scaleEffect(y: filled).position(x: 305, y: 600).opacity(filled)
        }
        .frame(width: 1024, height: 930)
        .scaleEffect(isShown ? 0.27 : 0.1)
        .position(x: 180, y: isShown ? 196 : 62)
        .opacity(isShown ? 1 : 0)
        .onAppear {
            guard isShown, !isCalm else { return (drawn, self.untangled, self.filled) = (1, 1, 1) }
            withAnimation(.easeInOut(duration: 1.15)) { drawn = 1 }
            withAnimation(.timingCurve(0.6, 0, 0.2, 1, duration: 1.1).delay(1.05)) { self.untangled = 1 }
            withAnimation(Feel.far.animation.delay(1.85)) { self.filled = 1 }
        }
    }

    /// Until the name is written under it.
    static let opening = 1.9
}

/// From a tangle to the mark: the same line all the way, its start first.
nonisolated struct OpeningLine: Shape {
    var untangled: Double
    /// What it turns into, `count` points in 1024 by 930. Nil: Aere's mark.
    var goal: [CGPoint]?
    var animatableData: Double {
        get { untangled }
        set { untangled = newValue }
    }

    func path(in rect: CGRect) -> Path {
        Path { path in
            path.addLines(zip(Self.tangle, goal ?? Self.mark).map { CGPoint(x: $0.x + ($1.x - $0.x) * untangled, y: $0.y + ($1.y - $0.y) * untangled) })
        }
    }

    static let count = 420
    private static let tangle: [CGPoint] = (0..<count).map { index in
        let t = Double(index) / Double(count - 1) * .pi * 7, r = 62 + 44 * sin(t * 1.62 + 0.5) + 16 * sin(t * 0.37)
        // (Drawn for 360 by 360, where the mark's middle is at 180, 196.)
        let x = (r + 26) * cos(t * 1.31) + 22 * sin(t * 2.7), y = r * sin(t * 1.13 + 0.4) + 16 * cos(t * 3.1)
        return CGPoint(x: 512 + x / 0.27, y: 525 + y / 0.27)
    }
    /// The mark's own points, as far from each other as the line is long between them.
    private static let mark: [CGPoint] = {
        let points = MarkShape.points, steps = zip(points, points.dropFirst()).map { hypot($1.x - $0.x, $1.y - $0.y) }, length = steps.reduce(0, +)
        var result: [CGPoint] = [], index = 0, gone = 0.0
        for number in 0..<count {
            let at = length * Double(number) / Double(count - 1)
            while index < steps.count - 1, gone + steps[index] < at { gone += steps[index]; index += 1 }
            let part = steps[index] == 0 ? 0 : min(1, (at - gone) / steps[index]), a = points[index], b = points[index + 1]
            result.append(CGPoint(x: a.x + (b.x - a.x) * part, y: a.y + (b.y - a.y) * part))
        }
        return result
    }()
}

/// The Mac with the film on it, and the phone beside it that gets what the Mac sends.
private struct FilmMac: View {
    let reel: FilmReel?
    let start: Date
    /// While it goes it shows what it showed.
    @State private var last = FilmReel(story: .sync)
    @Environment(\.accessibilityReduceMotion) private var isCalm

    private static let papers: [Color] = [.pictureCoral, .pictureBlue, .pictureMoss]

    var body: some View {
        let isShown = reel != nil, reel = reel ?? last
        TimelineView(.animation(minimumInterval: isCalm ? 0.25 : nil, paused: !isShown)) { now in
            let time = reel.time(since: start, at: now.date)
            ZStack {
                stand
                MacFilm(story: reel.story, time: isCalm ? reel.still(at: time) : time)
                    .clipShape(.rect(cornerRadius: 12, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.ink, lineWidth: 5).padding(-2.5) }
                    .position(x: 180, y: 122)
                phone(reel.story == .sync ? time : 0)
            }
        }
        .frame(width: 360, height: 360)
        .scaleEffect(isShown ? 1 : 0.3, anchor: UnitPoint(x: 0.5, y: 0.17))
        .opacity(isShown ? 1 : 0)
        .onChange(of: self.reel, initial: true) { if let reel = self.reel { last = reel } }
    }

    private var stand: some View {
        Path { path in
            path.addLines([CGPoint(x: 152, y: 236), CGPoint(x: 144, y: 282), CGPoint(x: 216, y: 282), CGPoint(x: 208, y: 236)])
            path.move(to: CGPoint(x: 112, y: 283))
            path.addLine(to: CGPoint(x: 248, y: 283))
        }
        .stroke(Color.ink, style: .init(lineWidth: 5, lineCap: .round, lineJoin: .round))
    }

    /// The Spaces fly over once Sync is on.
    private func phone(_ time: Double) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Color.card).stroke(Color.ink, lineWidth: 5).frame(width: 66, height: 126).position(x: 303, y: 283)
            Capsule().fill(Color.ink).frame(width: 18, height: 4).position(x: 303, y: 229)
            ForEach(0..<3, id: \.self) { index in
                let start = 8.7 + Double(index) * 0.2, way = min(1, max(0, (time - start) / 0.66)), p = way < 0.5 ? 2 * way * way : 1 - pow(-2 * way + 2, 2) / 2
                let goal = 252.0 + Double(index) * 31
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Self.papers[index]).stroke(Color.ink, lineWidth: 2.2).frame(width: 50, height: 23)
                    .rotationEffect(.degrees(way < 1 ? -14 * (1 - p) : 0))
                    .position(x: 70 + 233 * p, y: 110 + (goal - 110) * p - sin(.pi * p) * 74)
                    .opacity(way > 0 ? min(1, way * 6) : 0)
            }
        }
    }
}

nonisolated private enum MarkShape {
    /// From Brand/logo-mark.svg: one line from point to point.
    static let points: [CGPoint] = {
        let numbers = data.split { $0 == "M" || $0 == "L" || $0 == " " }.compactMap { Double($0) }
        return stride(from: 0, to: numbers.count - 1, by: 2).map { CGPoint(x: numbers[$0], y: numbers[$0 + 1]) }
    }()

    private static let data = """
        M130 396L267.1 395.8 272.1 395.1 281.8 392.2 286.4 390.2 295 384.8 298.8 381.5 305.5 373.9 308.3 369.7 312.7 360.6 314.2 355.8 315.9 345.8 315.6 335.7 \
        313.5 325.8 311.8 321 307 312.1 300.6 304.3 292.9 297.7 288.6 295 279.4 290.9 274.5 289.5 264.5 288.1 254.4 288.5 244.6 290.9 235.4 295 227.1 300.8 \
        220 308 214.4 316.5 210.5 325.8 208.4 335.7 208.1 345.8 209.8 355.8 213.3 365.3 218.5 373.9 225.2 381.5 233.2 387.7 242.2 392.2 251.9 395.1 262 396 \
        432 396 442.1 394.9 451.6 391.6 456.1 389.2 464.1 383 467.5 379.2 473 370.8 475.1 366.1 477.6 356.3 478 351.3 477.1 341.2 475.9 336.3 471.8 327 469.1 \
        322.8 462.2 315.3 458.2 312.2 449.3 307.4 444.5 305.7 434.5 304.1 429.5 304.1 419.5 305.7 414.7 307.4 405.8 312.2 401.8 315.3 394.9 322.8 389.9 331.5 \
        386.9 341.2 386.2 346.2 386.4 356.3 388.9 366.1 393.5 375.2 396.5 379.2 403.7 386.3 412.4 391.6 421.9 394.9 432 396 586 396 591.1 395.7 600.8 393 \
        609.6 387.8 613.3 384.4 619.3 376.3 623 366.8 623.8 361.8 623.5 351.7 620.5 342 618 337.6 611.5 329.8 603.1 324.1 598.5 322.1 588.5 320.1 578.4 320.8 \
        573.5 322.1 564.5 326.7 557 333.5 554 337.6 549.7 346.7 548 356.7 548.2 361.8 550.5 371.7 552.7 376.3 558.7 384.4 562.4 387.8 571.2 393 576 394.6 586 \
        396 855.3 396.3 865.6 398.9 870.4 401 879.2 407.1 886.2 415 889 419.6 892.7 429.5 894 440 894 720 893.4 730 890.1 744.7 886.4 754.1 881.5 762.9 875.6 \
        771 868.8 778.3 861 784.7 852.5 790.1 843.4 794.4 833.9 797.5 824 799.4 814 800 205 799.8 195 798.6 180.6 794.4 167.1 787.5 155.2 778.3 145.3 767 \
        137.6 754.1 132.5 739.9 130.2 725 130.2 285 131.4 275 133.9 265.3 137.6 255.9 142.5 247.1 148.4 239 155.2 231.7 163 225.3 171.5 219.9 180.6 215.6 \
        190.1 212.5 200 210.6 210 210 814 210 824 210.6 838.7 213.9 848.1 217.6 856.9 222.5 865 228.4 872.3 235.2 878.7 243 884.1 251.5 888.4 260.6 891.5 \
        270.1 893.4 280 894 290 894 440
        """
}

/// Small squares, as a stamp leaves them.
nonisolated struct Checker: Shape {
    let side: CGFloat
    func path(in rect: CGRect) -> Path {
        Path { path in
            for row in 0..<Int((rect.height / side).rounded(.up)) {
                for column in stride(from: row % 2, to: Int((rect.width / side).rounded(.up)), by: 2) {
                    path.addRect(CGRect(x: rect.minX + CGFloat(column) * side, y: rect.minY + CGFloat(row) * side, width: side, height: side).intersection(rect))
                }
            }
        }
    }
}

private struct SlipView: View {
    let slip: FirstRunScene.Slip
    let isEmpty: Bool
    /// The dashes go around, one dash and one gap for each loop.
    let run: Double
    var isFirst = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let paper = scheme == .dark ? slip.dark : slip.light, isDark = paper?.isDark ?? (scheme == .dark), shape = RoundedRectangle(cornerRadius: 17, style: .circular)
        ZStack {
            Checker(side: 2.5).fill(Color.ink).clipShape(shape).offset(x: 7, y: 8).opacity(isEmpty ? 0 : 1)
            shape.fill(paper?.color ?? .card).opacity(isEmpty ? 0 : 1)
            shape.stroke(Color.ink, style: StrokeStyle(lineWidth: 3, dash: isEmpty ? [9, 9] : [], dashPhase: isEmpty ? -18 * run : 0))
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(verbatim: slip.name).font(.system(size: 25, weight: .bold, design: .serif)).italic().lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: slip.pins).font(.system(size: 14, weight: .bold, design: .rounded)).fixedSize()
            }
            .foregroundStyle(Color.ink)
            .padding(.horizontal, 22)
            // The Space can be dark while the phone is light.
            .environment(\.colorScheme, isDark ? .dark : .light)
        }
        .frame(width: 274, height: 74)
        .background { if isFirst, !isEmpty { GeometryReader { Color.clear.preference(key: GrowsFrom.self, value: $0.frame(in: .global)) } } }
    }
}

/// Where the app comes out of when the first run is over: the first Space's slip, or the small phone.
struct GrowsFrom: PreferenceKey {
    static let defaultValue = CGRect.zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { if value == .zero { value = nextValue() } }
}

private struct SmallDigits: View {
    let digits: String
    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(digits.enumerated()), id: \.offset) { _, digit in
                if digit == " " { Color.clear.frame(width: 3, height: 1) } else {
                    Text(String(digit)).font(.system(size: 19, weight: .bold, design: .serif)).foregroundStyle(Color.ink).frame(width: 24, height: 31)
                        .background(Color.card, in: .rect(cornerRadius: 6)).overlay { RoundedRectangle(cornerRadius: 6).stroke(Color.ink, lineWidth: 2) }
                }
            }
        }
        .fixedSize()
    }
}

private struct AlertSlip: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 19, style: .circular)
        HStack(spacing: 13) {
            Circle().fill(Color.signal).frame(width: 14, height: 14)
            VStack(alignment: .leading, spacing: 2) {
                Text("An agent needs you").font(.system(size: 17, weight: .heavy, design: .rounded)).foregroundStyle(Color.ink)
                Text("New photo grid has a question").font(.system(size: 14.5, weight: .semibold, design: .rounded)).foregroundStyle(Color.inkSoft)
            }
            .fixedSize()
        }
        .padding(.leading, 21)
        .frame(width: 280, height: 74, alignment: .leading)
        .background { shape.fill(Color.card).overlay { shape.stroke(Color.ink, lineWidth: 3) }.background { Checker(side: 2.5).fill(Color.ink).clipShape(shape).offset(x: 7, y: 7) } }
    }
}

/// The Mac is asleep.
private struct Snores: View {
    let run: Double
    var body: some View {
        ZStack {
            ForEach(0..<3, id: \.self) { index in
                let p = (run / 2 + Double(index) / 3).truncatingRemainder(dividingBy: 1)
                Text("z").font(.system(size: 32, weight: .bold, design: .serif).italic()).foregroundStyle(Color.ink)
                    .scaleEffect(0.5 + 0.65 * p).offset(x: 20 * p, y: 20 - 48 * p).opacity(sin(.pi * p))
            }
        }
    }
}

private struct RingingBell: View {
    let isOn: Bool
    @Environment(\.accessibilityReduceMotion) private var isCalm
    var body: some View {
        KeyframeAnimator(initialValue: 0.0, trigger: isOn) { turn in
            PenMark(.bell, side: 78, weight: 1.8).foregroundStyle(Color.ink).rotationEffect(.degrees(turn), anchor: .top)
        } keyframes: { _ in
            KeyframeTrack {
                LinearKeyframe(0, duration: 0.7)
                for swing in [14.0, -12, 9, -6, 3, 0] { CubicKeyframe(isCalm || !isOn ? 0 : swing, duration: 0.16) }
            }
        }
    }
}

private struct Tick: View {
    var body: some View {
        ZStack {
            Circle().fill(Color.pictureMoss).overlay { Circle().stroke(Color.ink, lineWidth: 3) }.frame(width: 42, height: 42)
            Path { $0.addLines([CGPoint(x: 12, y: 22), CGPoint(x: 18.5, y: 29), CGPoint(x: 31, y: 14)]) }
                .stroke(Color.ink, style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round)).frame(width: 42, height: 42)
        }
    }
}

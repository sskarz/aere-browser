//
//  PhonePull.swift
//  AereBrowserKit
//
//  (iPhone browser) A page is pulled down and loaded again. One line runs across its top: it bends under the finger, curls into a loop, the
//  loops run along it while the page comes, and then it snaps straight and the page goes home on it (docs/features/iphone-look.md).
//

import Foundation

/// Where the page and its line are at any moment. It knows nothing of views: the app says what the finger does and what time it is.
public nonisolated struct PhonePull: Equatable, Sendable {
    /// `back`: let go too early. `leaving`: loaded, or it takes too long to wait for down there.
    public enum Phase: Equatable, Sendable { case rest, held, back, loading, leaving }

    public struct Point: Equatable, Sendable {
        public let x, y: Double
    }

    public private(set) var phase = Phase.rest
    /// Let go now, the page is loaded again.
    public private(set) var isArmed = false
    /// How much of the line is red, 0 to 1.
    public var red: Double { min(1, max(0, redness.value)) }
    /// What the page has to be, for the line to fit it.
    public var width = 390.0, height = 844.0
    /// How far down the page waits: below the clock, where there is one.
    public var gap = 70.0
    /// Less motion: the page only follows the finger as iOS has it, and nothing bends, curls or runs.
    public var isCalm = false

    private var down = Motion(.page), bow = Motion(.string), curl = Motion(.quiet), redness = Motion(.soft), pace = Motion(.run), twang = Motion(.string)
    /// How long the loops have been running.
    private var way = 0.0
    private var finger = 0.0
    private var last: Double?
    private var began = 0.0
    private var goesHome: Double?
    private var isHere = false
    /// The page was at its top in this drag, so what comes now is a pull. (One that is caught as it springs back from a flick isn't.)
    private var isReady = false
    /// Where the page was over the finger's place when it was caught on its way: it gives that up over the next points.
    private var extra = 0.0, caught = 0.0
    /// A finger moves the page while it waits, or the line goes: that comes on top, from here on.
    private var base: Double?

    /// The loops turn around this far to each side, this high, and run this fast.
    private static let half = 34.0, radius = 16.5, speed = 235.0
    /// No website is so fast that nothing is to be seen, and none keeps the page down for longer.
    private static let shortest = 0.9, longest = 1.7

    public init() {}

    /// Where the page has to be pulled to.
    public var far: Double { gap * 0.94 }

    // MARK: The finger

    /// It is on the page. `rubber`: how far iOS has the page below its beginning.
    public mutating func grab(rubber: Double) {
        switch phase {
        case .rest: isReady = rubber <= 1
        case .held: break
        case .loading: base = min(base ?? rubber, rubber)
        case .back, .leaving:
            // (With less motion the page is where iOS has it.)
            let at = place(rubber: rubber)
            (caught, extra) = (reach(rubber), isCalm ? 0 : at - give(reach(rubber)))
            (phase, base, goesHome, isReady) = (.held, nil, nil, true)
            down.set(at)
            pace.set(0)
        }
    }

    /// `x`: where the finger is across the page. `scrolled`: how far the page is past its beginning.
    public mutating func hold(rubber: Double, scrolled: Double = 0, x: Double? = nil, time: Double) {
        if phase == .loading {
            base = min(base ?? rubber, rubber)
            // The person reads on.
            if scrolled > 8 { leave(at: time) }
            return
        }
        if phase == .rest {
            if rubber <= 0.5 { isReady = true }
            guard isReady, rubber > 0.5 else { return }
            clear()
            (phase, isReady) = (.held, true)
            finger = inside(x ?? width / 2)
        }
        guard phase == .held else { return }
        step(to: time)
        let reach = reach(rubber), pulled = give(reach), left = extra * max(0, 1 - (abs(reach - caught) + scrolled) / 60), at = pulled + left
        if rubber <= 0, abs(left) < 0.5 {
            // Up again: the page scrolls on.
            clear()
            isReady = true
            return
        }
        // The line gives way under the finger, wherever that is.
        if let x { finger += (inside(x) - finger) * 0.35 }
        down.follow(isCalm ? rubber : at, time: time)
        // (Caught far down, it has to be pulled on: a finger that only stops it, or reads on, asks for nothing.)
        let isFar = at >= far && (extra == 0 || reach > caught + 20)
        if !isCalm {
            bow.set(min(15, max(0, at) * 0.19))
            curl.set(Self.part((at - far * 0.3) / (far * 0.7)))
            if isFar, !isArmed { twang.velocity = 90 }
        }
        if isFar != isArmed { redness.go(to: isFar ? 1 : 0, isFar ? .soft : .quiet) }
        isArmed = isFar
    }

    /// True: load it again. `isCancelled`: a call, or iOS, took the finger away.
    public mutating func letGo(isCancelled: Bool = false, time: Double) -> Bool {
        isReady = false
        guard phase == .held else { return false }
        step(to: time)
        let loads = isArmed && !isCancelled
        down.rest(at: time)
        (isArmed, extra) = (false, 0)
        bow.go(to: 0, .string)
        guard loads, !isCalm else {
            phase = loads ? .leaving : .back
            down.go(to: 0, .page)
            curl.go(to: 0, .quiet)
            redness.go(to: 0, .quiet)
            twang.set(0)
            return loads
        }
        (phase, began, isHere, way) = (.loading, time, false, 0)
        down.go(to: gap, .panel)
        curl.go(to: 1, .quiet)
        redness.go(to: 1, .soft)
        pace.set(0)
        pace.go(to: 1, .run)
        return true
    }

    /// The website wants to do this itself. The finger still has the page, which stays with it.
    public mutating func giveWay(rubber: Double, time: Double) {
        guard phase == .held else { return }
        _ = letGo(isCancelled: true, time: time)
        base = 0
        if !isCalm { down.value = max(0, down.value - rubber) }
    }

    // MARK: The page

    /// The new page is there, or none will come.
    public mutating func arrive() { isHere = true }

    /// It isn't on screen any more.
    public mutating func clear() {
        for path in [\PhonePull.down, \.bow, \.curl, \.redness, \.pace, \.twang] { self[keyPath: path].set(0) }
        (phase, isArmed, isReady, isHere) = (.rest, false, false, false)
        (extra, caught, way) = (0, 0, 0)
        (base, goesHome, last) = (nil, nil, nil)
    }

    /// The loops run out, the line snaps straight, and a moment later the page goes home on it.
    private mutating func leave(at time: Double) {
        (phase, goesHome) = (.leaving, time + 0.07)
        curl.go(to: 0, .quiet)
        pace.go(to: 0, .run)
        twang.velocity = 260
    }

    // MARK: Every frame

    public mutating func step(to time: Double) {
        guard phase != .rest else { return }
        // (After a pause it goes on from where it was.)
        let passed = min(0.25, max(0, time - (last ?? time)))
        last = max(last ?? time, time)
        if phase == .loading, isHere && time - began >= Self.shortest || time - began >= Self.longest { leave(at: time) }
        if let at = goesHome, time >= at {
            goesHome = nil
            down.go(to: 0, .panel)
            redness.go(to: 0, .soft)
        }
        if phase != .held { down.step(passed) }
        bow.step(passed)
        curl.step(passed)
        redness.step(passed)
        pace.step(passed)
        twang.step(passed)
        way += pace.value * passed
    }

    /// Asked with every frame, after `step`: nothing is left to draw.
    public mutating func settle(rubber: Double) {
        guard phase == .back || phase == .leaving, goesHome == nil, rubber <= 0.5, isCalm ? redness.isStill : down.isStill else { return }
        clear()
    }

    /// How far the page is below its beginning, all in all.
    public func place(rubber: Double) -> Double {
        if phase == .rest || isCalm { return rubber }
        return max(0, down.value) + over(rubber)
    }

    private func over(_ rubber: Double) -> Double { base.map { max(0, rubber - $0) } ?? 0 }

    // MARK: The line

    /// How high the page's upper edge is at `x`, without the loops.
    public func edge(at x: Double, rubber: Double) -> Double {
        let across = min(width, max(0, x))
        guard !isCalm, width > 0 else { return place(rubber: rubber) }
        // (Coming home it goes on a little over the edge of the screen, and the page doesn't.)
        let at = down.value + over(rubber), left = across < finger ? across / finger : (width - across) / max(1, width - finger)
        return at - bow.value + bow.value * pow(sin(min(1, max(0, left)) * .pi / 2), 1.6) + twang.value * min(1, max(0, at) / 30) * sin(.pi * across / width)
    }

    /// The page's upper edge with its loops, which turn the way the page's outline does. It begins and ends beside the page.
    public func line(rubber: Double) -> [Point] {
        let loops = loops, count = Int((width + 28) / 2.5) + 1
        return (0...count).map { index in
            let x = min(width + 14, -14 + Double(index) * 2.5)
            var at = (x: x, y: edge(at: x, rubber: rubber))
            for loop in loops {
                let part = (x - loop.x + Self.half) / (2 * Self.half)
                guard part > 0, part < 1 else { continue }
                let angle = 2 * Double.pi * Self.smooth(part), radius = Self.radius * loop.size
                at.x += radius * sin(angle)
                at.y -= radius * (1 - cos(angle)) * 1.04
            }
            return Point(x: at.x, y: at.y)
        }
    }

    /// From where to where the line is red: it begins in the loop under the finger, and runs out to both ends.
    public var redPart: ClosedRange<Double>? {
        let half = (curl.value > 0.02 ? 20 * curl.value : 0) + red * width * 1.02
        return isCalm ? (red > 0 ? -14...width + 14 : nil) : half > 0.1 ? finger - half...finger + half : nil
    }

    /// The first is the one under the finger. The others form behind it, one after the other, or come in at the side.
    private var loops: [(x: Double, size: Double)] {
        guard !isCalm, curl.value > 0.001 else { return [] }
        let apart = width > 600 ? 210.0 : width > 420 ? 170 : 150, all = ((width + 90) / apart).rounded(.up) * apart
        return (0..<Int(all / apart)).compactMap { index in
            let start = finger - Double(index) * apart, edge = width + 45
            var x = start + way * Self.speed
            let forms = index > 0 && start > -20 && x <= edge
            if x > edge { x -= ((x + 45) / all).rounded(.down) * all }
            guard x > -45, x < edge else { return nil }
            return (x, curl.value * Self.smooth((x + 20) / 60) * Self.smooth((width + 20 - x) / 60) * (forms ? Self.smooth((way - 0.1 * Double(index)) / 0.45) : 1))
        }
    }

    // MARK: Numbers

    /// How far the finger has gone, from how far iOS let the page come along (a scroll view's own rubber).
    private func reach(_ rubber: Double) -> Double {
        guard rubber > 0, height > 0 else { return 0 }
        return height / 0.55 * (1 / (1 - min(0.9, rubber / height)) - 1)
    }

    /// How far the page comes along with it: easy at first, heavier the further down.
    private func give(_ reach: Double) -> Double {
        let most = gap * 2.7
        return most * (1 - 1 / (reach / most + 1))
    }

    /// (The loop under it needs room to both sides.)
    private func inside(_ x: Double) -> Double { width < 120 ? width / 2 : min(width - 60, max(60, x)) }
    private static func part(_ value: Double) -> Double { min(1, max(0, value)) }
    private static func smooth(_ value: Double) -> Double { let part = part(value); return part * part * (3 - 2 * part) }
}

/// One number on its way, on a spring.
private nonisolated struct Motion: Equatable, Sendable {
    /// The app's own (`Feel`), with two more: what the line swings with, and how the loops get going.
    enum Kind { case panel, page, quiet, soft, string, run
        var numbers: (damping: Double, speed: Double) {
            switch self {
            case .panel: (0.72, 17)
            case .page: (0.98, 16)
            case .quiet: (0.86, 24)
            case .soft: (1, 9)
            case .string: (0.2, 30)
            case .run: (1, 7)
            }
        }
    }

    var value = 0.0, velocity = 0.0
    private(set) var target = 0.0
    private var damping, speed: Double
    private var followed: Double?

    init(_ kind: Kind) { (damping, speed) = kind.numbers }

    var isStill: Bool { value == target && velocity == 0 }

    mutating func set(_ new: Double) { (value, target, velocity, followed) = (new, new, 0, nil) }

    /// Under a finger: it is there at once, and goes on at that speed afterwards.
    mutating func follow(_ new: Double, time: Double) {
        if let followed, time - followed > 0.001 { velocity = velocity * 0.4 + (new - value) / (time - followed) * 0.6 }
        if followed.map({ time - $0 > 0.001 }) ?? true { followed = time }
        (value, target) = (new, new)
    }

    /// The finger may have stopped there first.
    mutating func rest(at time: Double) { velocity = time - (followed ?? 0) > 0.1 ? 0 : min(900, max(-900, velocity)) }

    mutating func go(to new: Double, _ kind: Kind) {
        (damping, speed) = kind.numbers
        (target, followed) = (new, nil)
    }

    /// Worked out, not added up: long and short frames lead to the same place.
    mutating func step(_ time: Double) {
        guard time > 0, !isStill else { return }
        let far = value - target, fall = exp(-damping * speed * time)
        if damping < 1 {
            let turn = speed * (1 - damping * damping).squareRoot(), push = (velocity + damping * speed * far) / turn
            let next = fall * (far * cos(turn * time) + push * sin(turn * time))
            velocity = fall * turn * (push * cos(turn * time) - far * sin(turn * time)) - damping * speed * next
            value = target + next
        } else {
            let push = velocity + speed * far, next = fall * (far + push * time)
            velocity = fall * push - speed * next
            value = target + next
        }
        if abs(value - target) < 0.004, abs(velocity) < 0.2 { (value, velocity) = (target, 0) }
    }
}

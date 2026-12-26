import Foundation
import Testing
@testable import AereBrowserKit

/// Pulling a page down to load it again (`PhonePull`).
struct PullTests {
    private var pull = PhonePull()
    private var time = 10.0

    init() { pull.gap = 94 }

    private mutating func letGo(isCancelled: Bool = false) -> Bool { pull.letGo(isCancelled: isCancelled, time: time) }

    private mutating func drag(from start: Double = 0, to end: Double, x: Double = 240) {
        for step in 1...20 {
            time += 1 / 60
            pull.hold(reach: start + (end - start) * Double(step) / 20, x: x, time: time)
        }
    }

    private mutating func wait(_ seconds: Double, each: (PhonePull) -> Void = { _ in }) {
        for _ in 1...Int(seconds * 60) {
            time += 1 / 60
            pull.step(to: time)
            pull.settle()
            each(pull)
        }
    }

    @Test mutating func aLongPullLoadsThePage() {
        pull.grab()
        drag(to: 100)
        #expect(pull.phase == .held && !pull.isArmed)
        drag(from: 100, to: 150)
        #expect(pull.isArmed)
        let before = pull.place, loads = letGo()
        #expect(loads && pull.phase == .loading && pull.place == before, "nothing jumps")
        wait(0.7)
        #expect(pull.phase == .loading && abs(pull.place - 94) < 2, "it waits below the clock")
        pull.arrive()
        wait(1.5)
        #expect(pull.phase == .rest && pull.place == 0)
    }

    @Test(arguments: [false, true]) mutating func aShortOneGoesBack(isCalm: Bool) {
        pull.isCalm = isCalm
        pull.grab()
        drag(to: 90)
        let loads = letGo()
        var last = pull.place, isSmooth = last > 30
        wait(1.2) { pull in
            if abs(pull.place - last) > 25 { isSmooth = false }
            last = pull.place
        }
        #expect(!loads && pull.phase == .rest && last == 0 && isSmooth)
    }

    @Test mutating func pushedBackItLoadsNothing() {
        pull.grab()
        drag(to: 180)
        #expect(pull.isArmed)
        drag(from: 180, to: 80)
        let loads = letGo()
        #expect(!loads)
        pull.clear()
        pull.grab()
        drag(to: 180)
        drag(from: 180, to: -40)
        let loads2 = letGo()
        #expect(pull.phase == .rest && !loads2, "up again: the page only scrolls")
    }

    @Test mutating func whatScrollsIsNoPull() {
        pull.grab()
        drag(from: -300, to: -20)
        #expect(pull.phase == .rest)
        // The same finger comes to the page's top and goes on.
        drag(from: -20, to: 160)
        #expect(pull.isArmed)
        pull.clear()
        // Caught as it springs back from a flick.
        pull.grab(reach: 80)
        pull.hold(reach: 200, x: 100, time: time)
        #expect(pull.phase == .rest)
        pull.hold(reach: 0, x: 100, time: time)
        drag(to: 160)
        #expect(pull.isArmed)
        let loads = letGo(isCancelled: true)
        #expect(!loads, "a call took the finger away")
    }

    @Test mutating func aSlowWebsiteDoesNotKeepIt() {
        pull.grab()
        drag(to: 160)
        _ = letGo()
        wait(1.5)
        #expect(pull.phase == .loading)
        wait(1.3)
        #expect(pull.phase == .rest)
    }

    @Test mutating func aFastOneIsStillSeen() {
        pull.grab()
        drag(to: 160)
        _ = letGo()
        pull.arrive()
        wait(0.8)
        #expect(pull.phase == .loading)
        wait(0.2)
        #expect(pull.phase == .leaving)
    }

    @Test mutating func readingOnSendsItHome() {
        pull.grab()
        drag(to: 160)
        _ = letGo()
        wait(0.5)
        let before = pull.place
        pull.grab()
        pull.hold(reach: 60, time: time)
        #expect(pull.phase == .loading && pull.place == before, "it waits, whatever the finger does")
        pull.hold(reach: -20, time: time)
        #expect(pull.phase == .leaving)
    }

    @Test mutating func caughtOnItsWayBackItDoesNotJump() {
        pull.grab()
        drag(to: 110)
        _ = letGo()
        wait(0.06)
        let before = pull.place
        pull.grab()
        pull.hold(reach: 1, x: 240, time: time)
        #expect(before > 20 && abs(pull.place - before) < 1.5)
    }

    @Test(arguments: [0.02, 0.1, 0.2]) mutating func readingOnRightAfterItLetsThePageGoHome(after: Double) {
        pull.grab()
        drag(to: 160)
        _ = letGo()
        pull.arrive()
        wait(0.92 + after)
        pull.grab()
        drag(to: -120)
        #expect(!pull.isArmed && pull.phase == .rest && pull.place == 0)
        let loads = letGo()
        #expect(!loads, "it was loaded already")
    }

    @Test mutating func onlyStoppedItLoadsNothing() {
        pull.grab()
        drag(to: 160)
        _ = letGo()
        pull.arrive()
        wait(0.95)
        pull.grab()
        pull.hold(reach: 5, x: 240, time: time)
        #expect(!pull.isArmed)
        drag(from: 5, to: 160)
        #expect(pull.isArmed)
    }

    @Test mutating func theLineIsWholeAndFinite() {
        for width in [320.0, 390, 466, 667, 951] {
            pull.clear()
            pull.width = width
            pull.grab()
            drag(to: 170, x: width + 50)
            func check(_ pull: PhonePull) {
                let line = pull.line
                #expect(line.allSatisfy { $0.x.isFinite && $0.y.isFinite } && line.first!.x <= 0 && line.last!.x >= width)
                #expect(zip(line, line.dropFirst()).allSatisfy { hypot($0.x - $1.x, $0.y - $1.y) < 14 }, "no gaps")
            }
            check(pull)
            #expect(pull.line.map(\.y).min()! < pull.edge(at: width - 60) - 25, "it curls under the finger")
            _ = letGo()
            wait(3, each: check)
        }
    }

    @Test mutating func withLessMotionThePageOnlyFollows() {
        pull.isCalm = true
        pull.grab()
        drag(to: 100)
        #expect(!pull.isArmed)
        drag(from: 100, to: 170)
        #expect(pull.isArmed && Set(pull.line.map(\.y)) == [pull.place], "a straight line")
        #expect(abs(PhonePull.reach(rubber: pull.place, height: pull.height) - 170) < 0.01, "as far as iOS lets a page come along")
        let loads = letGo()
        #expect(loads && pull.phase == .leaving)
        wait(1)
        #expect(pull.phase == .rest)
    }
}

import Foundation
import Testing
@testable import AereBrowserKit

/// Pulling a page down to load it again (`PhonePull`).
struct PullTests {
    private var pull = PhonePull()
    private var time = 10.0

    init() { pull.gap = 94 }

    /// How far iOS lets a page come along with a finger that goes this far.
    private func rubber(_ finger: Double) -> Double { 844 * (1 - 1 / (finger * 0.55 / 844 + 1)) }

    private mutating func letGo(isCancelled: Bool = false) -> Bool { pull.letGo(isCancelled: isCancelled, time: time) }

    private mutating func drag(from start: Double = 0, to end: Double, x: Double = 240) {
        for step in 1...20 {
            time += 1 / 60
            let finger = start + (end - start) * Double(step) / 20
            pull.hold(rubber: finger > 0 ? rubber(finger) : 0, scrolled: max(0, -finger), x: x, time: time)
        }
    }

    /// iOS springs its own rubber back meanwhile.
    private mutating func wait(_ seconds: Double, rubber start: Double = 0, each: (PhonePull, Double) -> Void = { _, _ in }) {
        for step in 1...Int(seconds * 60) {
            time += 1 / 60
            let left = start * exp(-Double(step) / 6), rubber = left < 0.5 ? 0 : left
            pull.step(to: time)
            pull.settle(rubber: rubber)
            each(pull, rubber)
        }
    }

    @Test mutating func aLongPullLoadsThePage() {
        pull.grab(rubber: 0)
        drag(to: 100)
        #expect(pull.phase == .held && !pull.isArmed)
        drag(from: 100, to: 150)
        #expect(pull.isArmed)
        let before = pull.place(rubber: rubber(150))
        let loads = letGo()
        #expect(loads)
        #expect(pull.phase == .loading && abs(pull.place(rubber: rubber(150)) - before) < 0.001, "nothing jumps")
        wait(0.7, rubber: rubber(150))
        #expect(pull.phase == .loading && abs(pull.place(rubber: 0) - 94) < 2, "it waits below the clock")
        pull.arrive()
        wait(1.5)
        #expect(pull.phase == .rest && pull.place(rubber: 0) == 0)
    }

    @Test mutating func aShortOneGoesBack() {
        pull.grab(rubber: 0)
        drag(to: 90)
        let loads = letGo()
        #expect(!loads)
        var last = pull.place(rubber: rubber(90)), isSmooth = true
        wait(1.2, rubber: rubber(90)) { pull, rubber in
            let now = pull.place(rubber: rubber)
            if abs(now - last) > 25 { isSmooth = false }
            last = now
        }
        #expect(pull.phase == .rest && last == 0 && isSmooth)
    }

    @Test mutating func pushedBackItLoadsNothing() {
        pull.grab(rubber: 0)
        drag(to: 180)
        #expect(pull.isArmed)
        drag(from: 180, to: 80)
        #expect(!pull.isArmed)
        let loads = letGo()
        #expect(!loads)
        pull.clear()
        pull.grab(rubber: 0)
        drag(to: 180)
        drag(from: 180, to: -40)
        #expect(pull.phase == .rest, "up again: the page only scrolls")
        let loads2 = letGo()
        #expect(!loads2)
    }

    @Test mutating func whatScrollsIsNoPull() {
        pull.grab(rubber: 0)
        drag(from: -300, to: -20)
        #expect(pull.phase == .rest)
        // The same finger comes to the page's top and goes on.
        drag(from: -20, to: 160)
        #expect(pull.isArmed)
        pull.clear()
        // Caught as it springs back from a flick.
        pull.grab(rubber: 40)
        pull.hold(rubber: 120, x: 100, time: time)
        #expect(pull.phase == .rest && pull.place(rubber: 120) == 120)
        pull.hold(rubber: 0, x: 100, time: time)
        drag(to: 160)
        #expect(pull.isArmed)
        let loads = letGo(isCancelled: true)
        #expect(!loads, "a call took the finger away")
    }

    @Test mutating func aSlowWebsiteDoesNotKeepIt() {
        pull.grab(rubber: 0)
        drag(to: 160)
        _ = pull.letGo(time: time)
        wait(1.5)
        #expect(pull.phase == .loading)
        wait(1.3)
        #expect(pull.phase == .rest)
    }

    @Test mutating func aFastOneIsStillSeen() {
        pull.grab(rubber: 0)
        drag(to: 160)
        _ = pull.letGo(time: time)
        pull.arrive()
        wait(0.8)
        #expect(pull.phase == .loading)
        wait(0.2)
        #expect(pull.phase == .leaving)
    }

    @Test mutating func readingOnSendsItHome() {
        pull.grab(rubber: 0)
        drag(to: 160)
        _ = pull.letGo(time: time)
        wait(0.5)
        pull.grab(rubber: 0)
        pull.hold(rubber: 12, time: time)
        #expect(abs(pull.place(rubber: 12) - pull.place(rubber: 0) - 12) < 0.01, "the finger moves it while it waits")
        pull.hold(rubber: 0, scrolled: 20, time: time)
        #expect(pull.phase == .leaving)
    }

    @Test mutating func caughtOnItsWayBackItDoesNotJump() {
        pull.grab(rubber: 0)
        drag(to: 110)
        _ = pull.letGo(time: time)
        wait(0.06, rubber: rubber(110))
        let left = rubber(110) * exp(-3.0 / 6), before = pull.place(rubber: left)
        pull.grab(rubber: left)
        pull.hold(rubber: left, x: 240, time: time)
        #expect(before > 20 && abs(pull.place(rubber: left) - before) < 0.5)
    }

    @Test(arguments: [0.02, 0.1, 0.2]) mutating func readingOnRightAfterItLetsThePageGoHome(after: Double) {
        pull.grab(rubber: 0)
        drag(to: 160)
        _ = pull.letGo(time: time)
        pull.arrive()
        wait(0.92 + after)
        pull.grab(rubber: 0)
        drag(to: -120)
        #expect(!pull.isArmed && pull.place(rubber: 0) == 0)
        let loads = letGo()
        #expect(!loads, "it was loaded already")
    }

    @Test mutating func onlyStoppedItLoadsNothing() {
        pull.grab(rubber: 0)
        drag(to: 160)
        _ = pull.letGo(time: time)
        pull.arrive()
        wait(0.95)
        pull.grab(rubber: 0)
        pull.hold(rubber: rubber(5), x: 240, time: time)
        #expect(!pull.isArmed)
        drag(from: 5, to: 160)
        #expect(pull.isArmed)
    }

    @Test mutating func touchedAgainWhileItWaitsItDoesNotJump() {
        pull.grab(rubber: 0)
        drag(to: 160)
        _ = pull.letGo(time: time)
        wait(0.4)
        pull.grab(rubber: 0)
        pull.hold(rubber: 26, time: time)
        _ = pull.letGo(time: time)
        let before = pull.place(rubber: 26)
        pull.grab(rubber: 26)
        #expect(pull.place(rubber: 26) == before)
    }

    @Test mutating func aSiteThatDoesItItselfKeepsItsPull() {
        pull.grab(rubber: 0)
        drag(to: 160)
        let before = pull.place(rubber: rubber(160))
        pull.giveWay(rubber: rubber(160), time: time)
        #expect(abs(pull.place(rubber: rubber(160)) - before) < 0.01)
        let loads = letGo()
        #expect(!loads)
        wait(1.5, rubber: rubber(160))
        #expect(pull.phase == .rest)
    }

    @Test mutating func theLineIsWholeAndFinite() {
        for width in [320.0, 390, 466, 667, 951] {
            pull.clear()
            pull.width = width
            pull.grab(rubber: 0)
            drag(to: 170, x: width + 50)
            func check(_ pull: PhonePull, _ rubber: Double) {
                let line = pull.line(rubber: rubber)
                #expect(line.allSatisfy { $0.x.isFinite && $0.y.isFinite } && line.first!.x <= 0 && line.last!.x >= width)
                #expect(zip(line, line.dropFirst()).allSatisfy { hypot($0.x - $1.x, $0.y - $1.y) < 14 }, "no gaps")
            }
            check(pull, rubber(170))
            #expect(pull.line(rubber: rubber(170)).map(\.y).min()! < pull.edge(at: width - 60, rubber: rubber(170)) - 25, "it curls under the finger")
            _ = pull.letGo(time: time)
            wait(3, rubber: rubber(170), each: check)
        }
    }

    @Test mutating func withLessMotionThePageOnlyFollows() {
        pull.isCalm = true
        pull.grab(rubber: 0)
        drag(to: 170)
        #expect(pull.isArmed && pull.place(rubber: rubber(170)) == rubber(170))
        #expect(Set(pull.line(rubber: 50).map(\.y)) == [50])
        let loads = letGo()
        #expect(loads)
        wait(1, rubber: rubber(170)) { pull, rubber in #expect(pull.place(rubber: rubber) == rubber) }
        #expect(pull.phase == .rest)
    }
}

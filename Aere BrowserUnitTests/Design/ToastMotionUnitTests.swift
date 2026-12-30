@testable import Aere_Browser
import XCTest

/// (Ink Pop, docs/features/toast-motion.md) The numbers behind the toast motion, the strike's place in an Undo message,
/// and the gates. Bug class: a spring that never settles (a toast still wobbling when it is read), a shake that never
/// stops, a strike through the wrong words, motion under the test host or a full flourish under Reduce Motion.
@MainActor
final class ToastMotionUnitTests: AereUnitTestCase {
    typealias T = AereMotion.Timing.Toast
    typealias M = ToastMotionMath

    func testTheEntranceSpringSettlesWithinItsRunAndOvershootsALittle() {
        // Less than half a point from rest (of the 18 pt rise) from the end of its run on, and from 0.35 s it is
        // already within a point: the spec's "settles ≈ 0.35 s".
        for i in 0...200 {
            let t = T.settle + Double(i) * 0.01
            XCTAssertLessThan(abs(1 - M.spring(t, zeta: T.springDamping, omega: T.springOmega)) * Double(T.entranceDistance), 0.5, "t \(t)")
        }
        XCTAssertLessThan(abs(1 - M.spring(0.35, zeta: T.springDamping, omega: T.springOmega)) * Double(T.entranceDistance), 1)
        let peak = (0...45).map { M.spring(Double($0) / 100, zeta: T.springDamping, omega: T.springOmega) }.max() ?? 0
        XCTAssertGreaterThan(peak, 1.05, "an ink pop overshoots")
        XCTAssertLessThan(peak, 1.25, "but only a little")
        XCTAssertEqual(M.spring(0, zeta: T.springDamping, omega: T.springOmega), 0)
        // CASpringAnimation's parameters for it (mass 1): stiffness ω², damping 2ζω.
        let p = M.springParameters(zeta: 0.52, omega: 26)
        XCTAssertEqual(p.mass, 1)
        XCTAssertEqual(p.stiffness, 676, accuracy: 1e-9)
        XCTAssertEqual(p.damping, 27.04, accuracy: 1e-9)
        // Every spring the toasts use settles before its own run ends (zoom 0.45 s, the info dot 0.6 s).
        XCTAssertLessThan(abs(1 - M.spring(0.45, zeta: T.zoomDamping, omega: T.zoomOmega)) * Double(1 - T.zoomFrom) * 96, 0.5)
        XCTAssertLessThan(abs(1 - M.spring(0.6, zeta: 0.32, omega: 30)) * Double(T.infoDrop), 0.5)
    }

    func testTheHeadShakeAndTheNopeDieDown() {
        XCTAssertEqual(M.shake(0), 0)
        let early = (1...30).map { abs(M.shake(Double($0) / 300)) }.max() ?? 0
        XCTAssertGreaterThan(early, 3, "a visible shake")
        XCTAssertLessThanOrEqual(early, 6)
        for i in 0...100 {
            let t = T.shake + Double(i) * 0.01
            XCTAssertLessThan(abs(M.shake(t)), 0.5, "the shake is over by \(T.shake) s (t \(t))")
        }
        for i in 0...100 { XCTAssertLessThan(abs(M.nope(T.nope + Double(i) * 0.01)), 0.1) }
        // The keyframes start and end at rest, so the additive run hands back cleanly.
        let samples = M.samples(duration: T.shake, count: 48, M.shake)
        XCTAssertEqual(samples.count, 49)
        XCTAssertEqual(samples.first ?? 1, 0, accuracy: 1e-9)
        XCTAssertLessThan(abs(samples.last ?? 1), 0.5)
    }

    func testTheWavingDotsAndTheHopStayInTheirRange() {
        for i in 0..<3 {
            let values = M.samples(duration: 1 / T.waveHz, count: 36) { M.wave($0, index: i, hz: T.waveHz, height: Double(T.waveHeight)) }
            XCTAssertGreaterThanOrEqual(values.min() ?? -1, 0, "dots only rise")
            XCTAssertLessThanOrEqual(values.max() ?? 99, Double(T.waveHeight) + 1e-9)
            XCTAssertGreaterThan(values.max() ?? 0, Double(T.waveHeight) * 0.95)
            // One period: it repeats without a jump.
            XCTAssertEqual(values.first ?? -1, values.last ?? -2, accuracy: 1e-6)
        }
        XCTAssertNotEqual(M.wave(0.3, index: 0, hz: T.waveHz, height: 4), M.wave(0.3, index: 1, hz: T.waveHz, height: 4), "staggered")
        XCTAssertEqual(M.hop(0, duration: T.undoHop, height: 6), 0, accuracy: 1e-9)
        XCTAssertEqual(M.hop(T.undoHop / 2, duration: T.undoHop, height: 6), 6, accuracy: 1e-9)
        XCTAssertEqual(M.hop(T.undoHop, duration: T.undoHop, height: 6), 0, accuracy: 1e-9)
        XCTAssertEqual(M.easeIn(0.5), 0.125, accuracy: 1e-9)
        XCTAssertEqual(M.easeOut(0.5), 0.875, accuracy: 1e-9)
        XCTAssertEqual(M.easeInOut(0.5), 0.5, accuracy: 1e-9)
        XCTAssertEqual(M.easeInOut(2), 1)
        XCTAssertEqual(M.easeIn(-1), 0)
    }

    func testTheStrikeGoesThroughTheFirstQuotedNameOfADeletion() {
        func struck(_ message: String) -> String? { M.strikeRange(in: message).map { String(message[$0]) } }
        XCTAssertEqual(struck("Deleted “Recipes”"), "“Recipes”")
        XCTAssertEqual(struck("Deleted the address “Home”"), "“Home”")
        XCTAssertEqual(struck("Removed “a quote” and “another”"), "“a quote”", "two quotes: the first")
        XCTAssertEqual(struck("Deleted “”"), "“”")
        XCTAssertNil(struck("Deleted Trips"), "no quotes: no strike")
        XCTAssertNil(struck("Deleted “unfinished"), "no closing quote")
        XCTAssertNil(struck("Moved to “Work”"), "not a deletion")
        XCTAssertNil(struck("Tidied 9 tabs into 3 folders"))
        XCTAssertNil(struck(""))
        XCTAssertEqual(struck("Removed “😀 emoji ” name”"), "“😀 emoji ”")
    }

    /// Where a line is too narrow the name gives way, never what became of it.
    func testAMessageThatIsTooLongKeepsItsEnd() {
        func fitted(_ message: String, _ width: Double) -> String { M.fitted(message, width: width) { Double($0.count) } }
        let moved = "Moved “Quarterly report of the garden.txt” to the Trash", changed = "Removed “date.txt”. The changed file stays."
        XCTAssertEqual(fitted(moved, 60), moved)
        XCTAssertEqual(fitted(moved, 34), "Moved “Quarterl….txt” to the Trash")
        XCTAssertEqual(fitted(changed, 40), "Removed “dat…t”. The changed file stays.")
        XCTAssertEqual(fitted(changed, 30), "The changed file stays.", "no room for any name")
        XCTAssertEqual(fitted(moved, 20), moved, "cut off at its end by the label")
        XCTAssertEqual(fitted("Deleted “A page with a long…” from History", 33), "Deleted “A page wi…” from History")
        XCTAssertEqual(fitted("Cleared the list. The files stay.", 10), "Cleared the list. The files stay.")
        XCTAssertEqual(fitted("Deleted “unfinished", 5), "Deleted “unfinished")
    }

    func testGates() {
        typealias Plan = ToastMotion.Plan
        // The XCTest host: nothing moves unless the hook asks.
        XCTAssertNil(ToastMotion.decide(windowOnScreen: true, occluded: false, isXCTestHost: true, durationOverride: nil, reduceMotion: false))
        XCTAssertNil(ToastMotion.decide(windowOnScreen: true, occluded: false, isXCTestHost: true, durationOverride: 0, reduceMotion: false))
        XCTAssertEqual(ToastMotion.decide(windowOnScreen: true, occluded: false, isXCTestHost: true, durationOverride: 0.3,
                                          reduceMotion: false), Plan(reduced: false))
        // A window that isn't on screen never moves, hook or not; an occluded one only with the hook.
        XCTAssertNil(ToastMotion.decide(windowOnScreen: false, occluded: false, isXCTestHost: false, durationOverride: 0.3, reduceMotion: false))
        XCTAssertNil(ToastMotion.decide(windowOnScreen: true, occluded: true, isXCTestHost: false, durationOverride: nil, reduceMotion: false))
        // The app.
        XCTAssertEqual(ToastMotion.decide(windowOnScreen: true, occluded: false, isXCTestHost: false, durationOverride: nil,
                                          reduceMotion: false), Plan(reduced: false))
        // Reduce Motion: fades only.
        XCTAssertEqual(ToastMotion.decide(windowOnScreen: true, occluded: false, isXCTestHost: false, durationOverride: nil,
                                          reduceMotion: true), Plan(reduced: true))
        // Under the unit host, with no window, a view never moves.
        XCTAssertNil(ToastMotion.plan(for: NSView()))
        // The Reduce Motion lengths stay quick.
        XCTAssertLessThanOrEqual(T.reducedIn, AereMotion.reducedMaximum)
        XCTAssertEqual(T.reducedOut, AereMotion.Timing.toastFade)
    }

    func testTheTimingsAreOrderedAndShort() {
        // Every flourish is over within a second of the toast appearing; the exit is quick.
        let ends: [TimeInterval] = [T.markStart + T.markDraw, T.copyGhostStart + T.copyGhost, T.burstStart + T.burst,
                                    T.shakeStart + T.shake, T.infoRippleStart + T.infoRipple, T.sparkleAt + T.sparkle,
                                    T.strikeStart + T.strike, T.slashStart + T.slash, T.nopeAt + T.nope,
                                    T.undoExitStart + T.exit, T.zoomFlickStart + T.zoomFlick]
        for end in ends { XCTAssertLessThanOrEqual(end, 1.3) }
        XCTAssertLessThanOrEqual(T.exit, AereMotion.Timing.cap)
        XCTAssertLessThanOrEqual(T.pulse, AereMotion.Timing.cap)
        XCTAssertLessThanOrEqual(T.countRoll, AereMotion.Timing.cap)
        XCTAssertLessThan(T.slashStart, T.nopeAt, "the slash draws before the nope")
        XCTAssertLessThan(T.glyphAt, T.slashStart)
        XCTAssertLessThan(T.readyTickStart, T.sparkleAt)
        XCTAssertGreaterThan(T.undoExitStart, T.unstrikeStart + T.unstrike - 0.01, "the strike is undrawn before the exit")
    }
}

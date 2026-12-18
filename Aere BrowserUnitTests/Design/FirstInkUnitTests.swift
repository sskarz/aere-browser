@testable import Aere_Browser
import XCTest

/// First Ink (the first-launch overlay): its timing and geometry are pure, so the hand-off can be checked here.
@MainActor
final class FirstInkUnitTests: AereUnitTestCase {
    typealias T = FirstInkTimeline
    typealias G = FirstInkGeometry

    func testBloomCoversEverythingAndReachesNearThingsFirst() {
        XCTAssertEqual(T.bloomRadius(at: 0, reach: 1000), 0)
        XCTAssertEqual(T.bloomRadius(at: T.bloomStart + T.bloomDuration, reach: 1000), 1000, accuracy: 0.001)
        let near = T.reachTime(distance: 0, reach: 1000), far = T.reachTime(distance: 900, reach: 1000)
        XCTAssertLessThan(near, far)
        XCTAssertGreaterThanOrEqual(near, T.bloomStart)
        XCTAssertLessThanOrEqual(far, T.bloomStart + T.bloomDuration + 0.001)
        // the edge really is at that distance (plus the small lead) when the window is reached
        XCTAssertEqual(T.bloomRadius(at: far, reach: 1000), 924, accuracy: 1)
    }

    func testTheStoryRunsInOrderAndHandsOverOnTheDrawnMark() {
        XCTAssertLessThan(T.bloomStart + T.bloomDuration, T.gatherStart)
        XCTAssertLessThan(T.markStart + T.markDuration, T.foldStart)
        XCTAssertEqual(T.gather(at: T.gatherStart, index: 0, count: 14), 0)
        for count in [1, 3, 14, 40] {
            XCTAssertEqual(T.gather(at: T.foldStart, index: count - 1, count: count), 1, "all \(count) windows gather before the fold")
        }
        XCTAssertEqual(T.fold(at: T.total), 1)
        XCTAssertLessThan(T.total, 7, "short enough not to make anyone wait")
        // The welcome scene starts where its mark is fully drawn (pen 0.3–2.3 s), matching the overlay's last frame.
        XCTAssertGreaterThanOrEqual(T.welcomeHandoff, 2.3)
        XCTAssertLessThan(T.welcomeHandoff, OnboardingScene.welcome.introDuration)
    }

    func testScreenRectsBecomeGlobalTopDown() {
        // A secondary display above the primary (AppKit y-up) sits at negative global y.
        XCTAssertEqual(G.global(CGRect(x: 0, y: 900, width: 1440, height: 900), primaryHeight: 900),
                       CGRect(x: 0, y: -900, width: 1440, height: 900))
        XCTAssertEqual(G.global(CGRect(x: 100, y: 100, width: 300, height: 200), primaryHeight: 900),
                       CGRect(x: 100, y: 600, width: 300, height: 200))
    }

    func testSpiralStartsAtTheWindowAndEndsInTheMark() {
        let start = CGPoint(x: 100, y: 50), centre = CGPoint(x: 500, y: 400)
        let a = G.spiral(from: start, to: centre, progress: 0), b = G.spiral(from: start, to: centre, progress: 1)
        XCTAssertEqual(a.x, start.x, accuracy: 0.001); XCTAssertEqual(a.y, start.y, accuracy: 0.001)
        XCTAssertEqual(b.x, centre.x, accuracy: 0.001); XCTAssertEqual(b.y, centre.y, accuracy: 0.001)
    }

    func testDistanceAndReach() {
        let rect = CGRect(x: 0, y: 0, width: 100, height: 100)
        XCTAssertEqual(G.distance(from: CGPoint(x: 50, y: 50), to: rect), 0)
        XCTAssertEqual(G.distance(from: CGPoint(x: 130, y: 140), to: rect), 50, accuracy: 0.001)
        XCTAssertEqual(G.reach(from: .zero, covering: [rect]), hypot(100, 100), accuracy: 0.001)
    }

    func testMarkCursorSitsInsideTheMark() {
        let rect = CGRect(x: 200, y: 100, width: 350, height: 280)
        let cursor = G.markCursor(in: rect)
        XCTAssertTrue(rect.contains(cursor), "\(cursor) in \(rect)")
        XCTAssertGreaterThan(cursor.height, cursor.width)
    }

    func testRoughRectFollowsItsRectangle() {
        let rect = CGRect(x: 0, y: 0, width: 400, height: 300)
        let pts = G.roughRect(rect, radius: 18, seed: 3)
        XCTAssertGreaterThan(pts.count, 60)
        XCTAssertTrue(pts.allSatisfy { rect.insetBy(dx: -6, dy: -6).contains($0) })
    }

    func testNeverUnderTests() {
        XCTAssertFalse(FirstInkController.shouldPlay(options: .current), "the unit-test host never plays the overlay")
        XCTAssertFalse(FirstInkController.shouldPlay(options: .current, arguments: ["--no-first-ink"]))
        XCTAssertFalse(FirstInkController.shouldPlay(options: .current, arguments: ["--first-ink"]),
                       "--first-ink never overrides the test host")
    }

    func testPlaysOnlyOnceAndOnlyOnARealFirstLaunch() throws {
        try XCTSkipIf(NSScreen.screens.isEmpty, "needs a screen")
        func plays(_ args: [String], shown: Bool = false, signIn: Bool = false, reduceMotion: Bool = false) -> Bool {
            let options = AereLaunchOptions.parse(arguments: ["Aere"] + args, environment: [:], createDirectories: false)
            return FirstInkController.shouldPlay(options: options, arguments: ["Aere"] + args, alreadyShown: shown,
                                                 launchedForSignIn: signIn, reduceMotion: reduceMotion,
                                                 underTests: false)  // the unit host itself is an XCTest host
        }
        XCTAssertTrue(plays([]), "a real first launch plays it")
        XCTAssertFalse(plays([], shown: true), "never twice")
        XCTAssertFalse(plays([], signIn: true), "an app's sign-in window stays on top")
        XCTAssertFalse(plays([], reduceMotion: true), "Reduce Motion skips it")
        XCTAssertFalse(plays(["--show-onboarding"]), "a forced onboarding launch doesn't play it by itself")
        XCTAssertTrue(plays(["--show-onboarding", "--first-ink"], shown: true), "--first-ink forces it (play-tests)")
        XCTAssertFalse(plays(["--first-ink"], reduceMotion: true), "Reduce Motion wins over --first-ink")
        XCTAssertFalse(plays(["--first-ink", "--no-first-ink"]))
    }
}

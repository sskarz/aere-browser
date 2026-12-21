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

    /// (Cleanup review) `--first-ink` / `--no-first-ink` are play-test switches: the shipped (Release) app ignores them.
    func testFirstInkSwitchesAreDevOnly() throws {
        try XCTSkipIf(NSScreen.screens.isEmpty, "needs a screen")
        func plays(_ args: [String], shown: Bool = false, dev: Bool) -> Bool {
            let options = AereLaunchOptions.parse(arguments: ["Aere"] + args, environment: [:], createDirectories: false)
            return FirstInkController.shouldPlay(options: options, arguments: ["Aere"] + args, alreadyShown: shown,
                                                 reduceMotion: false, underTests: false, allowsTestHooks: dev)
        }
        XCTAssertTrue(plays(["--first-ink"], shown: true, dev: true))
        XCTAssertFalse(plays(["--first-ink"], shown: true, dev: false), "Release: --first-ink doesn't force it")
        XCTAssertFalse(plays(["--no-first-ink"], dev: true))
        XCTAssertTrue(plays(["--no-first-ink"], dev: false), "Release: --no-first-ink doesn't skip a real first launch")
    }

    /// The overlay is Core Animation layers moved each frame; run one screen's layers through the whole story.
    func testLayersFollowTheStoryAndFoldOntoTheSetupWindow() throws {
        let screen = CGRect(x: 0, y: 0, width: 1600, height: 1000)          // global y-down
        let landingFrame = CGRect(x: 250, y: 140, width: 1100, height: 720)
        let landingMark = CGRect(x: 625, y: 200, width: 350, height: 280)
        var a = FirstInkSketch(frame: CGRect(x: 40, y: 60, width: 700, height: 500), index: 0)
        a.reach = T.reachTime(distance: 300, reach: 950)
        var b = FirstInkSketch(frame: CGRect(x: 900, y: 300, width: 600, height: 600), index: 1)
        b.reach = T.reachTime(distance: 100, reach: 950)
        let centre = CGPoint(x: 800, y: 500)
        let big: CGFloat = 1.5
        let bigMark = CGRect(x: centre.x - 350 * big / 2, y: centre.y - 280 * big / 2, width: 350 * big, height: 280 * big)
        let scene = FirstInkScene(centre: centre, reach: G.reach(from: centre, covering: [screen]), everything: screen,
                                  bigMark: bigMark,
                                  landingMark: landingMark, landingFrame: landingFrame, sketches: [a, b], rank: [1, 0],
                                  dark: false)
        let root = CALayer()
        let art = FirstInkMarkArt(size: landingMark.size, density: 2 * big, dark: false)
        let stage = FirstInkStage(scene: scene, screen: screen, scale: 2, root: root, markArt: art)
        let layers = try XCTUnwrap(root.sublayers)
        XCTAssertEqual(layers.count, 4, "dim, paper, inked edge, caret")
        let dim = layers[0], paper = layers[1], caret = layers[3]
        XCTAssertNil(paper.mask, "the paper clips itself (a mask layer costs a full-screen offscreen pass)")
        let mark = try XCTUnwrap(paper.sublayers?[1], "dot grid, then the mark")

        var marks = 0
        var t = 0.0
        while t <= T.total + 0.001 {
            let image = art.update(at: t)
            if image != nil { marks += 1 }
            stage.update(at: t, mark: image)
            if t > 0.2 && t < 0.5 { XCTAssertFalse(caret.isHidden, "the caret waits in the middle at \(t)") }
            if t < T.bloomStart { XCTAssertTrue(paper.isHidden) }
            if t > T.bloomStart + T.bloomDuration && t < T.foldStart {
                // the full bloom covers the whole screen (y-up local frame of the circle)
                XCTAssertTrue(paper.frame.contains(CGRect(x: 0, y: 0, width: 1600, height: 1000)), "covered at \(t)")
            }
            if T.fold(at: t) >= 0.5 && T.fold(at: t - 1.0 / 60) < 0.5 {
                XCTAssertLessThan(paper.frame.maxY, 1000, "halfway through the fold the desktop shows again at the top")
            }
            t += 1.0 / 60
        }
        stage.update(at: T.total, mark: nil)
        XCTAssertGreaterThan(marks, 30, "the mark draws itself over many frames")
        XCTAssertNil(art.update(at: T.total), "and isn't redrawn once it has landed")
        XCTAssertEqual(dim.opacity, 0, accuracy: 0.001)
        XCTAssertTrue(caret.isHidden)
        // the paper ends exactly on the setup window (y-up: 1000 - 860 = 140), with its corners
        XCTAssertEqual(paper.frame.minX, 250, accuracy: 0.5)
        XCTAssertEqual(paper.frame.minY, 140, accuracy: 0.5)
        XCTAssertEqual(paper.frame.width, 1100, accuracy: 0.5)
        XCTAssertEqual(paper.frame.height, 720, accuracy: 0.5)
        XCTAssertEqual(paper.cornerRadius, 16, accuracy: 0.5)
        // and the mark sits exactly on the welcome page's mark (drawn with a 16 pt margin; y-up 1000 - 480 = 520)
        XCTAssertEqual(mark.frame.minX, 625 - 16, accuracy: 0.5)
        XCTAssertEqual(mark.frame.minY, 520 - 16, accuracy: 0.5)
        XCTAssertEqual(mark.frame.width, 350 + 32, accuracy: 0.5)
        XCTAssertFalse(mark.isHidden)
    }
}

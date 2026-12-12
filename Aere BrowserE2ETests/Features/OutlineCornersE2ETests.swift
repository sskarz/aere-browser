@testable import Aere_Browser
import AppKit
import CoreFoundation
import CoreGraphics
import Foundation
import QuartzCore
import SwiftUI
import WebKit
import XCTest

/// (#635–#644) The page card's outline and checker shadow while the card changes size: corners keep their drawn size and shape, every edge has exactly
/// one outline, nothing pops when the final size is drawn, nothing stretches, interruptions end on the settled drawing. The strips' real layer pictures are
/// rendered (`CALayer.render(in:)`), not redrawn.
@MainActor
final class OutlineCornersE2ETests: AereE2ETestCase {


    // MARK: Checks shared by every way the card changes size

    let fractions: [CGFloat] = [0, 0.1, 0.25, 0.5, 0.75, 0.9, 1]
    let corners: [(String, Int)] = [("top-left", 0), ("top-right", 1), ("bottom-left", 2), ("bottom-right", 3)]
    override func setUpWithError() throws {
        try super.setUpWithError()
        resetHooks()
    }

    override func tearDownWithError() throws {
        EdgeStripsView.pictureScaleOverride = nil
        BrowserRootView.sidebarAnimationOverride = nil
        BrowserRootView.holdsTransitionClock = false
        AereSettings.shared.setSidebarOnRight(false)
        try super.tearDownWithError()
    }

    /// Every scenario starts from the default hooks (a scenario that held or released the clock must not leak).
    /// `plain: true` = no transition hooks at all (what a scenario written against the bare test host expects).
    func resetHooks(plain: Bool = false) {
        // Every picture here is read at 2 px per point (`inkPicture`), so the strips draw theirs at 2x as on a Retina
        // screen. On a 1x display (the 5120 x 1440 ultrawide this suite also runs on) the real pictures are 1x and
        // reading them at 2x interpolates them: the 1 pt checker shadow blurred to an even grey (no alternations) and
        // outline edges came out half a pixel soft, so the corner checks passed or failed with the card's sub-pixel
        // position. `scenarioBackingScaleChangeMarksEveryStripForANewPicture` checks the real (window) scale.
        EdgeStripsView.pictureScaleOverride = 2
        BrowserRootView.sidebarAnimationOverride = plain ? nil : 0.4
        BrowserRootView.holdsTransitionClock = !plain
        AereSettings.shared.setSidebarOnRight(false)
    }


    typealias Ink = LayoutInk

    private func inkPicture(_ strips: EdgeStripsView, _ body: (CGContext) -> Void) -> Ink {
        let o = strips.outset
        let w = Int(((strips.bounds.width + 2 * o) * 2).rounded(.up)), h = Int(((strips.bounds.height + 2 * o) * 2).rounded(.up))
        return Ink.draw(width: w, height: h) { ctx in
            // y down, 2 px per point, the outset margin first.
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: 2, y: -2)
            ctx.translateBy(x: o, y: o)
            body(ctx)
        }
    }

    /// What the strips' layers show: their real pictures rendered (not redrawn), so a stretched picture shows.
    func render(_ strips: EdgeStripsView) -> Ink {
        strips.layoutSubtreeIfNeeded()
        strips.displayIfNeeded()
        strips.subviews.forEach { $0.displayIfNeeded() }
        return inkPicture(strips) { strips.layer?.render(in: $0) }
    }

    /// What a redraw at the current size draws (straight from the artwork, not through the layers' pictures).
    func fresh(_ strips: EdgeStripsView, appearance: NSAppearance.Name = .aqua) -> Ink {
        let look = NSAppearance(named: appearance)!
        return inkPicture(strips) { ctx in look.performAsCurrentDrawingAppearance { strips.drawFresh(in: ctx) } }
    }

    func mismatch(_ a: Ink, _ b: Ink, square: Int, corner: Int, tolerance: Int = 2) -> Double {
        Ink.mismatch(a, b, square: square, corner: corner, tolerance: tolerance)
    }

    func inkCount(_ a: Ink, square: Int, corner: Int) -> Int { Ink.inkCount(a, square: square, corner: corner) }

    func longestRuns(_ a: Ink, margin: Int) -> (horizontalEdges: Int, verticalEdges: Int) {
        Ink.longestRuns(a, margin: margin)
    }

    /// Pixels (of `a`'s ink or `b`'s ink) where one has ink and the other has none within `tolerance` px, over the
    /// whole picture, and the ink pixels of `b`.
    func differing(_ a: Ink, _ b: Ink, tolerance: Int = 0) -> (count: Int, ink: Int) {
        Ink.differing(a, b, tolerance: tolerance)
    }

    /// A window with the page open, laid out. (No fixed wait: `openTabAndWait` returned after the load and layout is forced.)
    func openWindow(width: CGFloat = 1200, height: CGFloat = 800, arguments: [String] = []) async throws -> (NSWindow, BrowserWindowController) {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"] + arguments)
        let browser = try browser
        window.setContentSize(NSSize(width: width, height: height))
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        browser.rootView.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        return (window, browser)
    }

    /// Outline corners while the sidebar collapses, expands, and collapses with the sidebar on the right. Lessons: #459.
    /// Merged from: OutlineCornersE2ETests.testCollapsingTheSidebarKeepsEveryCornerAndOneOutline; OutlineCornersE2ETests.testExpandingTheSidebarKeepsEveryCornerAndOneOutline; OutlineCornersE2ETests.testSidebarOnTheRightKeepsEveryCornerAndOneOutline.
    func testToggleKeepsEveryCornerAndOneOutlineCollapsingExpandingAndOnTheRight() async throws {
        resetHooks()
        try await scenario("OutlineCornersE2ETests.testCollapsingTheSidebarKeepsEveryCornerAndOneOutline") { try await scenarioCollapsingTheSidebarKeepsEveryCornerAndOneOutline() }
        resetHooks()
        try await scenario("OutlineCornersE2ETests.testExpandingTheSidebarKeepsEveryCornerAndOneOutline") { try await scenarioExpandingTheSidebarKeepsEveryCornerAndOneOutline() }
        resetHooks()
        try await scenario("OutlineCornersE2ETests.testSidebarOnTheRightKeepsEveryCornerAndOneOutline") { try await scenarioSidebarOnTheRightKeepsEveryCornerAndOneOutline() }
    }

    /// Outline corners while the sidebar width is dragged and the window is resized.
    /// Merged from: OutlineCornersE2ETests.testSidebarWidthDragKeepsEveryCornerAndOneOutline; OutlineCornersE2ETests.testWindowResizeKeepsEveryCornerAndOneOutline.
    func testSidebarWidthDragAndWindowResizeKeepEveryCornerAndOneOutline() async throws {
        resetHooks()
        try await scenario("OutlineCornersE2ETests.testSidebarWidthDragKeepsEveryCornerAndOneOutline") { try await scenarioSidebarWidthDragKeepsEveryCornerAndOneOutline() }
        resetHooks()
        try await scenario("OutlineCornersE2ETests.testWindowResizeKeepsEveryCornerAndOneOutline") { try await scenarioWindowResizeKeepsEveryCornerAndOneOutline() }
    }

    /// The pen itself: anchored corners are the same at every size (page card, floating sidebar, sidebar rows). Lessons: #643.
    /// Merged from: OutlineCornersE2ETests.testAnchoredOutlineCornersAreTheSameAtEverySize; AdversarialOutlineCornersE2ETests.testFloatingSidebarOutlineCornersDoNotMoveWithTheWindowHeight; AdversarialOutlineCornersE2ETests.testSidebarRowCardCornersDoNotMoveWithTheSidebarWidth.
    func testAnchoredPenCornersAreTheSameAtEverySizeForTheCardFloatingSidebarAndRows() async throws {
        resetHooks()
        scenario("OutlineCornersE2ETests.testAnchoredOutlineCornersAreTheSameAtEverySize") { scenarioAnchoredOutlineCornersAreTheSameAtEverySize() }
        resetHooks()
        scenario("AdversarialOutlineCornersE2ETests.testFloatingSidebarOutlineCornersDoNotMoveWithTheWindowHeight") { scenarioFloatingSidebarOutlineCornersDoNotMoveWithTheWindowHeight() }
        resetHooks()
        scenario("AdversarialOutlineCornersE2ETests.testSidebarRowCardCornersDoNotMoveWithTheSidebarWidth (#643)") { scenarioSidebarRowCardCornersDoNotMoveWithTheSidebarWidth() }
    }

    /// (#827) The anchored pen's start, closing overlap and second pass stay inside the corner window the nine-slice keeps unstretched. Lessons: #643.
    func testAnchoredPenStartAndClosingOverlapStayInsideTheCornerWindow() async throws {
        resetHooks()
        scenarioAnchoredPenStartAndClosingOverlapLieInsideTheCornerWindow()
    }

    /// The checker shadow never stretches (settled drawing at every frame of a collapse and expand) and the card edges' redraw is cheap.
    /// Merged from: AdversarialOutlineCornersE2ETests.testCheckerShadowIsTheSettledDrawingAtEveryFrameOfACollapseAndExpand; AdversarialOutlineCornersE2ETests.testCardEdgesRedrawIsCheap.
    func testCheckerShadowIsTheSettledDrawingAtEveryFrameAndRedrawIsCheap() async throws {
        resetHooks()
        try await scenario("AdversarialOutlineCornersE2ETests.testCheckerShadowIsTheSettledDrawingAtEveryFrameOfACollapseAndExpand") { try await scenarioCheckerShadowIsTheSettledDrawingAtEveryFrameOfACollapseAndExpand() }
        resetHooks()
        try await scenario("AdversarialOutlineCornersE2ETests.testCardEdgesRedrawIsCheap") { try await scenarioCardEdgesRedrawIsCheap() }
    }

    /// The settle pop is small; a second toggle and an appearance change mid-transition end on the settled drawing.
    /// Merged from: AdversarialOutlineCornersE2ETests.testSettlePopOfTheOutlineIsSmall; AdversarialOutlineCornersE2ETests.testSecondToggleMidTransitionLandsOnSettledPictures; AdversarialOutlineCornersE2ETests.testAppearanceChangeMidTransitionRedrawsInTheNewLook.
    func testSettlePopSecondToggleAndAppearanceChangeMidTransitionEndOnTheSettledDrawing() async throws {
        resetHooks()
        try await scenario("AdversarialOutlineCornersE2ETests.testSettlePopOfTheOutlineIsSmall") { try await scenarioSettlePopOfTheOutlineIsSmall() }
        resetHooks()
        try await scenario("AdversarialOutlineCornersE2ETests.testSecondToggleMidTransitionLandsOnSettledPictures") { try await scenarioSecondToggleMidTransitionLandsOnSettledPictures() }
        resetHooks()
        try await scenario("AdversarialOutlineCornersE2ETests.testAppearanceChangeMidTransitionRedrawsInTheNewLook") { try await scenarioAppearanceChangeMidTransitionRedrawsInTheNewLook() }
    }

    /// The debounce under a slow resize, a tiny window and back, and big size jumps end on the settled drawing.
    /// Merged from: AdversarialOutlineCornersE2ETests.testSlowResizeRedrawsMidWayAndEndsOnTheSettledDrawing; AdversarialOutlineCornersE2ETests.testTinyWindowAndBackKeepsTheSettledDrawing; AdversarialOutlineCornersE2ETests.testMiniaturizeAndFullScreenSizeJumpsEndOnTheSettledDrawing.
    func testSlowResizeTinyWindowAndSizeJumpsEndOnTheSettledDrawing() async throws {
        resetHooks()
        try await scenario("AdversarialOutlineCornersE2ETests.testSlowResizeRedrawsMidWayAndEndsOnTheSettledDrawing") { try await scenarioSlowResizeRedrawsMidWayAndEndsOnTheSettledDrawing() }
        resetHooks()
        try await scenario("AdversarialOutlineCornersE2ETests.testTinyWindowAndBackKeepsTheSettledDrawing") { try await scenarioTinyWindowAndBackKeepsTheSettledDrawing() }
        resetHooks()
        try await scenario("AdversarialOutlineCornersE2ETests.testMiniaturizeAndFullScreenSizeJumpsEndOnTheSettledDrawing") { try await scenarioMiniaturizeAndFullScreenSizeJumpsEndOnTheSettledDrawing() }
    }

    /// A Space switch mid-collapse repaints the bezel ring (#422); contentsCenter always fits during a collapse. Lessons: #422.
    /// Merged from: AdversarialOutlineCornersE2ETests.testSpaceSwitchMidTransitionRepaintsTheBezelRing; AdversarialOutlineCornersE2ETests.testContentsCenterAlwaysFitsAndStripsKeepThePictureSmallerThanTheLayerOrEqual.
    func testSpaceSwitchMidTransitionRepaintsTheRingAndContentsCenterAlwaysFits() async throws {
        resetHooks()
        try await scenario("AdversarialOutlineCornersE2ETests.testSpaceSwitchMidTransitionRepaintsTheBezelRing (#422)") { try await scenarioSpaceSwitchMidTransitionRepaintsTheBezelRing() }
        resetHooks()
        try await scenario("AdversarialOutlineCornersE2ETests.testContentsCenterAlwaysFitsAndStripsKeepThePictureSmallerThanTheLayerOrEqual") { try await scenarioContentsCenterAlwaysFitsAndStripsKeepThePictureSmallerThanTheLayerOrEqual() }
    }

    /// Backing scale change, no implicit animation, snapshots / accessibility / hit testing, and the strips' memory.
    /// Merged from: AdversarialOutlineCornersE2ETests.testBackingScaleChangeMarksEveryStripForANewPicture; AdversarialOutlineCornersE2ETests.testChangingAStripsPictureNeverStartsAnImplicitAnimation; AdversarialOutlineCornersE2ETests.testSnapshotsDrawThroughDrawAndStripsAreInvisibleToAccessibilityAndClicks; AdversarialOutlineCornersE2ETests.testStripPicturesAreSmall.
    func testStripsScaleChangeNoImplicitAnimationSnapshotsAndMemory() async throws {
        resetHooks()
        try await scenario("AdversarialOutlineCornersE2ETests.testBackingScaleChangeMarksEveryStripForANewPicture") { try await scenarioBackingScaleChangeMarksEveryStripForANewPicture() }
        resetHooks()
        try await scenario("AdversarialOutlineCornersE2ETests.testChangingAStripsPictureNeverStartsAnImplicitAnimation") { try await scenarioChangingAStripsPictureNeverStartsAnImplicitAnimation() }
        resetHooks()
        try await scenario("AdversarialOutlineCornersE2ETests.testSnapshotsDrawThroughDrawAndStripsAreInvisibleToAccessibilityAndClicks") { try await scenarioSnapshotsDrawThroughDrawAndStripsAreInvisibleToAccessibilityAndClicks() }
        resetHooks()
        try await scenario("AdversarialOutlineCornersE2ETests.testStripPicturesAreSmall") { try await scenarioStripPicturesAreSmall() }
    }

}

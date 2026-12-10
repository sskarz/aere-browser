@testable import Aere_Browser
import AppKit
import CoreFoundation
import CoreGraphics
import Foundation
import QuartzCore
import SwiftUI
import WebKit
import XCTest

/// (Smooth sidebar collapse #460+, Page edge #500+, Page fit #380+) The sidebar collapse / expand transition and the page card: the page is laid out
/// for exactly the card at every step, nothing reloads, nothing is left running, backdrops are put back. The animated paths are driven through
/// the hooks (`BrowserRootView.sidebarAnimationOverride` / `holdsTransitionClock` / `advanceTransition(toFraction:)`); each chained scenario starts
/// from the default hooks (`resetHooks()`), the hooks are reset in tearDown.
@MainActor
final class SidebarCollapseE2ETests: AereE2ETestCase {

    let green = NSColor(srgbRed: 0.165, green: 0.616, blue: 0.247, alpha: 1)
    let red = NSColor(srgbRed: 0.8, green: 0.2, blue: 0.2, alpha: 1)
    let sentinel = NSColor(srgbRed: 0.9, green: 0.1, blue: 0.7, alpha: 1)
    override func setUpWithError() throws {
        try super.setUpWithError()
        resetHooks()
    }

    override func tearDownWithError() throws {
        BrowserRootView.sidebarAnimationOverride = nil
        BrowserRootView.holdsTransitionClock = false
        BrowserRootView.holdsFloatingSlideClock = false
        AereSettings.shared.setSidebarOnRight(false)
        try super.tearDownWithError()
    }

    /// Every scenario starts from the default hooks (a scenario that held or released the clock must not leak).
    /// `plain: true` = no transition hooks at all (what a scenario written against the bare test host expects).
    func resetHooks(plain: Bool = false) {
        BrowserRootView.sidebarAnimationOverride = plain ? nil : 0.4
        BrowserRootView.holdsTransitionClock = !plain
        AereSettings.shared.setSidebarOnRight(false)
    }

    /// Waits until nothing is moving any more (the collapse transition, its backdrops, the floating slides).
    func restAfterAnimation(_ root: BrowserRootView) async {
        _ = await waitUntil(timeout: 6) { !root.isTransitioning && !root.container.isTransitioning && root.container.backdropCount == 0 && root.slidesInFlight == 0 }
    }

    /// A pause (positive waits use `waitUntil`; this is for the few places that wait for something that never signals).
    func settle(_ seconds: Double = 0.4) async { try? await Task.sleep(for: .milliseconds(Int(seconds * 1000))) }

    /// Page fit: the page is laid out for exactly the card after an animated collapse / expand and after window resizes. Lessons: #459.
    /// Merged from: PageFitSmokeE2ETests.testPageFollowsTheCardWhenTheSidebarCollapsesAndReturnsWithTheRealAnimation; PageFitSmokeE2ETests.testPageFollowsTheCardWhenTheWindowIsResized.
    func testPageFollowsTheCardThroughRealAnimationsAndWindowResizes() async throws {
        resetHooks(plain: true)
        try await scenario("PageFitSmokeE2ETests.testPageFollowsTheCardWhenTheSidebarCollapsesAndReturnsWithTheRealAnimation") { try await scenarioPageFollowsTheCardWhenTheSidebarCollapsesAndReturnsWithTheRealAnimation() }
        resetHooks(plain: true)
        try await scenario("PageFitSmokeE2ETests.testPageFollowsTheCardWhenTheWindowIsResized") { try await scenarioPageFollowsTheCardWhenTheWindowIsResized() }
    }

    /// Page fit without animation, in Split View, and for an Easel after resize and collapse.
    /// Merged from: PageFitSmokeE2ETests.testPageFollowsTheCardWithoutAnimationAndInSplitView; PageFitSmokeE2ETests.testEaselFillsTheCardAfterResizeAndCollapse.
    func testPageAndEaselFollowTheCardWithoutAnimationAndInSplitView() async throws {
        resetHooks(plain: true)
        try await scenario("PageFitSmokeE2ETests.testPageFollowsTheCardWithoutAnimationAndInSplitView") { try await scenarioPageFollowsTheCardWithoutAnimationAndInSplitView() }
        resetHooks(plain: true)
        try await scenario("PageFitSmokeE2ETests.testEaselFillsTheCardAfterResizeAndCollapse") { try await scenarioEaselFillsTheCardAfterResizeAndCollapse() }
    }

    /// Page edge: collapse and expand with the sidebar on the left and on the right; the page's moving edge is the card's on every frame, nothing reloads.
    /// Merged from: PageEdgeCollapseSmokeE2ETests.testCollapseSidebarOnTheLeft; PageEdgeCollapseSmokeE2ETests.testExpandSidebarOnTheLeft; PageEdgeCollapseSmokeE2ETests.testCollapseSidebarOnTheRight; PageEdgeCollapseSmokeE2ETests.testExpandSidebarOnTheRight.
    func testPageEdgeIsTheCardEdgeInBothDirectionsOnBothSides() async throws {
        resetHooks()
        try await scenario("PageEdgeCollapseSmokeE2ETests.testCollapseSidebarOnTheLeft") { try await scenarioCollapseSidebarOnTheLeft() }
        resetHooks()
        try await scenario("PageEdgeCollapseSmokeE2ETests.testExpandSidebarOnTheLeft") { try await scenarioExpandSidebarOnTheLeft() }
        resetHooks()
        try await scenario("PageEdgeCollapseSmokeE2ETests.testCollapseSidebarOnTheRight") { try await scenarioCollapseSidebarOnTheRight() }
        resetHooks()
        try await scenario("PageEdgeCollapseSmokeE2ETests.testExpandSidebarOnTheRight") { try await scenarioExpandSidebarOnTheRight() }
    }

    /// Page edge with the real clock, in Split View, with a tab switch or navigation or window resize mid-move, and under Reduce Motion.
    /// Merged from: PageEdgeCollapseSmokeE2ETests.testRealClockMovesFromTheFirstFrameAndTheWebViewGrowsEveryFrame; PageEdgeCollapseSmokeE2ETests.testSplitViewPanesKeepTheirOuterEdgesOnTheCard; PageEdgeCollapseSmokeE2ETests.testTabSwitchDuringTheMoveGivesTheNewPageTheCardToo; PageEdgeCollapseSmokeE2ETests.testNavigationAndWindowResizeDuringTheMove; PageEdgeCollapseSmokeE2ETests.testReduceMotionStillChangesAtOnceWithoutBackdrop.
    func testRealClockSplitTabSwitchNavigationAndReduceMotionFollowTheCard() async throws {
        resetHooks()
        try await scenario("PageEdgeCollapseSmokeE2ETests.testRealClockMovesFromTheFirstFrameAndTheWebViewGrowsEveryFrame") { try await scenarioRealClockMovesFromTheFirstFrameAndTheWebViewGrowsEveryFrame() }
        resetHooks()
        try await scenario("PageEdgeCollapseSmokeE2ETests.testSplitViewPanesKeepTheirOuterEdgesOnTheCard") { try await scenarioSplitViewPanesKeepTheirOuterEdgesOnTheCard() }
        resetHooks()
        try await scenario("PageEdgeCollapseSmokeE2ETests.testTabSwitchDuringTheMoveGivesTheNewPageTheCardToo") { try await scenarioTabSwitchDuringTheMoveGivesTheNewPageTheCardToo() }
        resetHooks()
        try await scenario("PageEdgeCollapseSmokeE2ETests.testNavigationAndWindowResizeDuringTheMove") { try await scenarioNavigationAndWindowResizeDuringTheMove() }
        resetHooks()
        try await scenario("PageEdgeCollapseSmokeE2ETests.testReduceMotionStillChangesAtOnceWithoutBackdrop") { try await scenarioReduceMotionStillChangesAtOnceWithoutBackdrop() }
    }

    /// Backdrop save / restore races (overlapping collapses, begin during a pending restore, navigation) and the colours for transparent, dark and non-persistent pages. Lessons: #503.
    /// Merged from: AdversarialPageEdgeE2ETests.testOverlappingCollapsesKeepTheTrueOriginalBackground; AdversarialPageEdgeE2ETests.testBeginDuringThePendingRestoreOfAnEndedCollapse; AdversarialPageEdgeE2ETests.testBackdropGoesBackAfterNavigationToAnotherSiteAndStaysOff; AdversarialPageEdgeE2ETests.testBackdropColourForTransparentDarkAndNonPersistentPages.
    func testBackdropColourIsPutBackWhateverRacesAndPageColours() async throws {
        resetHooks()
        try await scenario("AdversarialPageEdgeE2ETests.testOverlappingCollapsesKeepTheTrueOriginalBackground") { try await scenarioOverlappingCollapsesKeepTheTrueOriginalBackground() }
        resetHooks()
        try await scenario("AdversarialPageEdgeE2ETests.testBeginDuringThePendingRestoreOfAnEndedCollapse") { try await scenarioBeginDuringThePendingRestoreOfAnEndedCollapse() }
        resetHooks()
        try await scenario("AdversarialPageEdgeE2ETests.testBackdropGoesBackAfterNavigationToAnotherSiteAndStaysOff") { try await scenarioBackdropGoesBackAfterNavigationToAnotherSiteAndStaysOff() }
        resetHooks()
        try await scenario("AdversarialPageEdgeE2ETests.testBackdropColourForTransparentDarkAndNonPersistentPages") { try await scenarioBackdropColourForTransparentDarkAndNonPersistentPages() }
    }

    /// A tab switched or closed, a crashed web process, a closed window, a split pane removed and a web view outside any window mid-move all leave no backdrop. Lessons: #505.
    /// Merged from: AdversarialPageEdgeE2ETests.testTabSwitchedAndTabClosedMidMoveRestoreBothWebViews; AdversarialPageEdgeE2ETests.testCrashedWebProcessAndWindowCloseMidMoveLeaveNoBackdrop; AdversarialPageEdgeE2ETests.testSplitPaneRemovedMidMoveAndWebViewOutsideAnyWindow.
    func testBackdropGoesBackAfterTabSwitchCloseCrashWindowCloseAndSplitChanges() async throws {
        resetHooks()
        try await scenario("AdversarialPageEdgeE2ETests.testTabSwitchedAndTabClosedMidMoveRestoreBothWebViews") { try await scenarioTabSwitchedAndTabClosedMidMoveRestoreBothWebViews() }
        resetHooks()
        try await scenario("AdversarialPageEdgeE2ETests.testCrashedWebProcessAndWindowCloseMidMoveLeaveNoBackdrop") { try await scenarioCrashedWebProcessAndWindowCloseMidMoveLeaveNoBackdrop() }
        resetHooks()
        try await scenario("AdversarialPageEdgeE2ETests.testSplitPaneRemovedMidMoveAndWebViewOutsideAnyWindow") { try await scenarioSplitPaneRemovedMidMoveAndWebViewOutsideAnyWindow() }
    }

    /// Full card and Split View with 2-4 panes in all three layouts follow the card in both directions on both sides.
    /// Merged from: AdversarialPageEdgeE2ETests.testEveryLayoutFollowsTheCardInBothDirectionsAndOnBothSides.
    func testEveryLayoutFollowsTheCardInBothDirectionsAndOnBothSides() async throws {
        resetHooks()
        try await scenario("AdversarialPageEdgeE2ETests.testEveryLayoutFollowsTheCardInBothDirectionsAndOnBothSides") { try await scenarioEveryLayoutFollowsTheCardInBothDirectionsAndOnBothSides() }
    }

    /// Easel, start page, window resize, find bar, a prompt and a Space switch during the move keep the fill.
    /// Merged from: AdversarialPageEdgeE2ETests.testEaselAndStartPageFollowTheCard; AdversarialPageEdgeE2ETests.testWindowResizeFindBarNoticeAndFoldAwayMidMoveLeaveNoStalePaneSize; AdversarialPageEdgeE2ETests.testSpaceSwitchAndFloatingRevealMidMove.
    func testEaselStartPageResizeFindBarPromptAndSpaceSwitchMidMove() async throws {
        resetHooks()
        try await scenario("AdversarialPageEdgeE2ETests.testEaselAndStartPageFollowTheCard") { try await scenarioEaselAndStartPageFollowTheCard() }
        resetHooks()
        try await scenario("AdversarialPageEdgeE2ETests.testWindowResizeFindBarNoticeAndFoldAwayMidMoveLeaveNoStalePaneSize") { try await scenarioWindowResizeFindBarNoticeAndFoldAwayMidMoveLeaveNoStalePaneSize() }
        resetHooks()
        try await scenario("AdversarialPageEdgeE2ETests.testSpaceSwitchAndFloatingRevealMidMove") { try await scenarioSpaceSwitchAndFloatingRevealMidMove() }
    }

    /// The first tick already moves the card (hung page), ten rapid toggles do not reload and end idle, Reduce Motion and a miniaturized window apply no backdrop.
    /// Merged from: AdversarialPageEdgeE2ETests.testFirstTickAlreadyMovesTheCardAndAHungPageDoesNotStretchAnything; AdversarialPageEdgeE2ETests.testTenRapidTogglesDoNotReloadAndLeaveEverythingIdle; AdversarialPageEdgeE2ETests.testReduceMotionAndMiniaturizedWindowApplyNoBackdrop.
    func testFirstTickMovesAHungPageRapidTogglesAndInstantPathsApplyNoBackdrop() async throws {
        resetHooks()
        try await scenario("AdversarialPageEdgeE2ETests.testFirstTickAlreadyMovesTheCardAndAHungPageDoesNotStretchAnything") { try await scenarioFirstTickAlreadyMovesTheCardAndAHungPageDoesNotStretchAnything() }
        resetHooks()
        try await scenario("AdversarialPageEdgeE2ETests.testTenRapidTogglesDoNotReloadAndLeaveEverythingIdle") { try await scenarioTenRapidTogglesDoNotReloadAndLeaveEverythingIdle() }
        resetHooks()
        try await scenario("AdversarialPageEdgeE2ETests.testReduceMotionAndMiniaturizedWindowApplyNoBackdrop") { try await scenarioReduceMotionAndMiniaturizedWindowApplyNoBackdrop() }
    }

    /// Cost of one tick on a heavy page (M-METRIC lines). Lessons: #506.
    /// Merged from: AdversarialPageEdgeE2ETests.testPerTickMainThreadCostOnAHeavyPageWithTheRealClock.
    func testPerTickMainThreadCostOnAHeavyPageWithTheRealClock() async throws {
        resetHooks()
        try await scenario("AdversarialPageEdgeE2ETests.testPerTickMainThreadCostOnAHeavyPageWithTheRealClock") { try await scenarioPerTickMainThreadCostOnAHeavyPageWithTheRealClock() }
    }

    /// Smooth collapse: the page stays visible and fills the card every step; the shortcut again mid-way reverses; a resize mid-way lands the change.
    /// Merged from: SmoothSidebarSmokeE2ETests.testShortcutCollapseAndExpandKeepThePageVisibleAndFillingTheCardEveryStep; SmoothSidebarSmokeE2ETests.testPressingTheShortcutAgainMidwayLandsAndReverses; SmoothSidebarSmokeE2ETests.testResizingTheWindowMidwayLandsTheChange.
    func testSmoothCollapseShortcutReverseAndResizeKeepThePageVisibleAndFilling() async throws {
        resetHooks()
        try await scenario("SmoothSidebarSmokeE2ETests.testShortcutCollapseAndExpandKeepThePageVisibleAndFillingTheCardEveryStep") { try await scenarioShortcutCollapseAndExpandKeepThePageVisibleAndFillingTheCardEveryStep() }
        resetHooks()
        try await scenario("SmoothSidebarSmokeE2ETests.testPressingTheShortcutAgainMidwayLandsAndReverses") { try await scenarioPressingTheShortcutAgainMidwayLandsAndReverses() }
        resetHooks()
        try await scenario("SmoothSidebarSmokeE2ETests.testResizingTheWindowMidwayLandsTheChange") { try await scenarioResizingTheWindowMidwayLandsTheChange() }
    }

    /// Smooth collapse with Split View panes, the start page and an Easel, the floating sidebar's slide, and Reduce Motion.
    /// Merged from: SmoothSidebarSmokeE2ETests.testSplitViewPanesFollowTheCardEveryStep; SmoothSidebarSmokeE2ETests.testStartPageAndEaselFollowTheCard; SmoothSidebarSmokeE2ETests.testFloatingSidebarSlidesWithTheRealAnimation; SmoothSidebarSmokeE2ETests.testReduceMotionChangesAtOnce.
    func testSmoothCollapseSplitStartPageEaselFloatingSlideAndReduceMotion() async throws {
        resetHooks()
        try await scenario("SmoothSidebarSmokeE2ETests.testSplitViewPanesFollowTheCardEveryStep") { try await scenarioSplitViewPanesFollowTheCardEveryStep() }
        resetHooks()
        try await scenario("SmoothSidebarSmokeE2ETests.testStartPageAndEaselFollowTheCard") { try await scenarioStartPageAndEaselFollowTheCard() }
        resetHooks()
        try await scenario("SmoothSidebarSmokeE2ETests.testFloatingSidebarSlidesWithTheRealAnimation") { try await scenarioFloatingSidebarSlidesWithTheRealAnimation() }
        resetHooks()
        try await scenario("SmoothSidebarSmokeE2ETests.testReduceMotionChangesAtOnce") { try await scenarioReduceMotionChangesAtOnce() }
    }

    /// Cost of one animation step and latency of the first move (M17-METRIC lines). Lessons: #466, #467, #641.
    /// Merged from: AdversarialSmoothSidebarE2ETests.testCostOfOneAnimationStepAndLatencyOfThePicture.
    func testCostOfOneAnimationStepAndLatencyOfThePicture() async throws {
        resetHooks()
        try await scenario("AdversarialSmoothSidebarE2ETests.testCostOfOneAnimationStepAndLatencyOfThePicture (#466, #641)") { try await scenarioCostOfOneAnimationStepAndLatencyOfThePicture() }
    }

    /// Ten rapid presses land in the parity state with the held clock and the running clock.
    /// Merged from: AdversarialSmoothSidebarE2ETests.testTenRapidShortcutPressesLandInTheParityStateWithHeldClock; AdversarialSmoothSidebarE2ETests.testTenRapidPressesWithTheRunningClockEndAtParity.
    func testTenRapidShortcutPressesEndAtParityWithHeldAndRunningClock() async throws {
        resetHooks()
        try await scenario("AdversarialSmoothSidebarE2ETests.testTenRapidShortcutPressesLandInTheParityStateWithHeldClock") { try await scenarioTenRapidShortcutPressesLandInTheParityStateWithHeldClock() }
        resetHooks()
        try await scenario("AdversarialSmoothSidebarE2ETests.testTenRapidPressesWithTheRunningClockEndAtParity") { try await scenarioTenRapidPressesWithTheRunningClockEndAtParity() }
    }

    /// A collapse during a Space swipe and a swipe during a change; collapsing with an overlay, Command Bar, find bar or Peek open.
    /// Merged from: AdversarialSmoothSidebarE2ETests.testCollapsingDuringAndSwipingDuringAChange; AdversarialSmoothSidebarE2ETests.testCollapsingWithAnOverlayCommandBarFindBarOrPeekOpen.
    func testCollapsingDuringASwipeAndWithOverlaysCommandBarFindBarOrPeekOpen() async throws {
        resetHooks()
        try await scenario("AdversarialSmoothSidebarE2ETests.testCollapsingDuringAndSwipingDuringAChange") { try await scenarioCollapsingDuringAndSwipingDuringAChange() }
        resetHooks()
        try await scenario("AdversarialSmoothSidebarE2ETests.testCollapsingWithAnOverlayCommandBarFindBarOrPeekOpen") { try await scenarioCollapsingWithAnOverlayCommandBarFindBarOrPeekOpen() }
    }

    /// The window resized several times, closed, or miniaturized mid-change: the change lands or ends, nothing is left behind. Lessons: #466.
    /// Merged from: AdversarialSmoothSidebarE2ETests.testWindowResizedSeveralTimesMidChange; AdversarialSmoothSidebarE2ETests.testWindowClosedMidChangeLeavesNothingBehind; AdversarialSmoothSidebarE2ETests.testWindowMiniaturizedMidChangeStillEnds.
    func testWindowResizedClosedOrMiniaturizedMidChangeLeavesNothingBehind() async throws {
        resetHooks()
        try await scenario("AdversarialSmoothSidebarE2ETests.testWindowResizedSeveralTimesMidChange") { try await scenarioWindowResizedSeveralTimesMidChange() }
        resetHooks()
        try await scenario("AdversarialSmoothSidebarE2ETests.testWindowClosedMidChangeLeavesNothingBehind") { try await scenarioWindowClosedMidChangeLeavesNothingBehind() }
        resetHooks()
        try await scenario("AdversarialSmoothSidebarE2ETests.testWindowMiniaturizedMidChangeStillEnds") { try await scenarioWindowMiniaturizedMidChangeStillEnds() }
    }

    /// Tab switch, navigation, close, crash, Split View changes, Easel and start page selected mid-change.
    /// Merged from: AdversarialSmoothSidebarE2ETests.testTabSwitchNavigationAndCloseMidChange; AdversarialSmoothSidebarE2ETests.testTabCrashingMidChangeLeavesNoStuckCover; AdversarialSmoothSidebarE2ETests.testSplitPaneAddedAndRemovedMidChange; AdversarialSmoothSidebarE2ETests.testEaselAndStartPageSelectedMidChange.
    func testTabSwitchNavigationCloseCrashSplitEaselAndStartPageMidChange() async throws {
        resetHooks()
        try await scenario("AdversarialSmoothSidebarE2ETests.testTabSwitchNavigationAndCloseMidChange") { try await scenarioTabSwitchNavigationAndCloseMidChange() }
        resetHooks()
        try await scenario("AdversarialSmoothSidebarE2ETests.testTabCrashingMidChangeLeavesNoStuckCover") { try await scenarioTabCrashingMidChangeLeavesNoStuckCover() }
        resetHooks()
        try await scenario("AdversarialSmoothSidebarE2ETests.testSplitPaneAddedAndRemovedMidChange") { try await scenarioSplitPaneAddedAndRemovedMidChange() }
        resetHooks()
        try await scenario("AdversarialSmoothSidebarE2ETests.testEaselAndStartPageSelectedMidChange") { try await scenarioEaselAndStartPageSelectedMidChange() }
    }

    /// Reduce Motion is instant even with the override; mid-change composed look in Light / Dark with the sidebar left / right.
    /// Merged from: AdversarialSmoothSidebarE2ETests.testReduceMotionIsInstantEvenWithTheOverride; AdversarialSmoothSidebarE2ETests.testMidChangeLookLightLeft; AdversarialSmoothSidebarE2ETests.testMidChangeLookDarkLeft; AdversarialSmoothSidebarE2ETests.testMidChangeLookLightRight; AdversarialSmoothSidebarE2ETests.testMidChangeLookDarkRight.
    func testReduceMotionIsInstantAndTheCollapseLooksRightInLightDarkLeftAndRight() async throws {
        resetHooks()
        try await scenario("AdversarialSmoothSidebarE2ETests.testReduceMotionIsInstantEvenWithTheOverride") { try await scenarioReduceMotionIsInstantEvenWithTheOverride() }
        resetHooks()
        try await scenario("AdversarialSmoothSidebarE2ETests.testMidChangeLookLightLeft") { try await scenarioMidChangeLookLightLeft() }
        resetHooks()
        try await scenario("AdversarialSmoothSidebarE2ETests.testMidChangeLookDarkLeft") { try await scenarioMidChangeLookDarkLeft() }
        resetHooks()
        try await scenario("AdversarialSmoothSidebarE2ETests.testMidChangeLookLightRight") { try await scenarioMidChangeLookLightRight() }
        resetHooks()
        try await scenario("AdversarialSmoothSidebarE2ETests.testMidChangeLookDarkRight") { try await scenarioMidChangeLookDarkRight() }
    }

    /// The floating slide toggled mid-slide, hover reveal during a change, and the resize handle dragged back and forth through the fold-away.
    /// Merged from: AdversarialSmoothSidebarE2ETests.testFloatingSlideToggledMidSlideAndHoverRevealDuringAChange; AdversarialSmoothSidebarE2ETests.testDraggingTheHandleBackAndForthThroughTheFoldAwayWithAnimation.
    func testFloatingSlideMidSlideHoverRevealAndTheResizeHandleThroughTheFoldAway() async throws {
        resetHooks()
        try await scenario("AdversarialSmoothSidebarE2ETests.testFloatingSlideToggledMidSlideAndHoverRevealDuringAChange") { try await scenarioFloatingSlideToggledMidSlideAndHoverRevealDuringAChange() }
        resetHooks()
        try await scenario("AdversarialSmoothSidebarE2ETests.testDraggingTheHandleBackAndForthThroughTheFoldAwayWithAnimation") { try await scenarioDraggingTheHandleBackAndForthThroughTheFoldAwayWithAnimation() }
    }

    /// A page whose script never returns and a page that never finished loading still move or change at once.
    /// Merged from: AdversarialSmoothSidebarE2ETests.testBusyPageDoesNotHoldTheMoveBack; AdversarialSmoothSidebarE2ETests.testPageThatNeverFinishedLoadingStillAnimatesOrChangesAtOnce.
    func testBusyPageAndAPageThatNeverFinishedLoadingDoNotHoldTheMoveBack() async throws {
        resetHooks()
        try await scenario("AdversarialSmoothSidebarE2ETests.testBusyPageDoesNotHoldTheMoveBack") { try await scenarioBusyPageDoesNotHoldTheMoveBack() }
        resetHooks()
        try await scenario("AdversarialSmoothSidebarE2ETests.testPageThatNeverFinishedLoadingStillAnimatesOrChangesAtOnce") { try await scenarioPageThatNeverFinishedLoadingStillAnimatesOrChangesAtOnce() }
    }

}

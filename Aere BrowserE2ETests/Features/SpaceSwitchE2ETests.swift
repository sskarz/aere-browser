import AppKit
import CoreGraphics
import Foundation
import QuartzCore
import WebKit
import XCTest

/// (Space switch: slides #459-#499 slide parts, #632-#634 claim cost, #660-#673 instant switch, #680-#699 wrap and push) How a
/// Space is switched: click / command / swipe slides, the full-width push of the page card, wrap-around, the live page preview,
/// neighbour warming, prepared sidebar previews and what the claiming scroll event costs. `*-METRIC` lines keep their numbers.
/// Every part is a scenario (a private func in a `+Topic` file) run through `scenario(_:_:)` with the hook set the old class used;
/// the hooks are reset before each scenario and in tearDown.
@MainActor
final class SpaceSwitchE2ETests: AereE2ETestCase {
    /// Event clock of the scenarios that stamp their scroll events themselves (reset before every scenario).
    var clockBase = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    var clockTime = 0.0
    /// Scenarios already run in this test (the first one uses the session `setUp` started; later ones get a fresh default session,
    /// because an old test that never relaunched expected an untouched one).
    var scenariosRun = 0

    override func tearDownWithError() throws {
        SwipeHooks.resetAll()
        try super.tearDownWithError()
    }

    /// `startsSession`: the scenario relaunches first thing itself (no second relaunch).
    /// One part of a consolidated test: every static hook back to the default plus the set the old class's setUp used,
    /// a fresh event clock, and the failure prefix naming the old test.
    func scenario(_ name: String, _ hooks: SwipeHooks, startsSession: Bool = false, _ body: () async throws -> Void) async throws {
        if scenariosRun > 0 && !startsSession { relaunchSession(storageID: nil) }
        scenariosRun += 1
        SwipeHooks.apply(hooks)
        clockBase = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        clockTime = 0
        try await scenario(name) { try await body() }
    }

    /// The claim event's cost before / after the prepared stock (with and without a warm page), with a really loaded neighbour page, and the idle cost of the stock (SWIPE-CLAIM-METRIC lines).
    /// Merged from: SwipeClaimCostE2ETests.testMetricClaimEventCostBeforeAndAfter; SwipeClaimCostE2ETests.testMetricClaimWithALoadedNeighbourPage; SwipeClaimCostE2ETests.testMetricIdleCostOfTheStock.
    /// Guards lessons: #632.
    func testClaimCostMetrics() async throws {
        try await scenario("SwipeClaimCostE2ETests.testMetricClaimEventCostBeforeAndAfter", .slideSidebar) { try await scenarioMetricClaimEventCostBeforeAndAfter() }
        try await scenario("SwipeClaimCostE2ETests.testMetricClaimWithALoadedNeighbourPage", .slideSidebar, startsSession: true) { try await scenarioMetricClaimWithALoadedNeighbourPage() }
        try await scenario("SwipeClaimCostE2ETests.testMetricIdleCostOfTheStock", .slideSidebar, startsSession: true) { try await scenarioMetricIdleCostOfTheStock() }
    }

    /// A stock preview is used and identical when nothing changed, and never stale after content changes, layout changes or switching Space.
    /// Merged from: SwipeClaimCostE2ETests.testStockIsUsedAndIdenticalWhenNothingChanged; SwipeClaimCostE2ETests.testStockNeverStaleAfterContentChanges; SwipeClaimCostE2ETests.testStockNeverStaleAfterLayoutChanges; SwipeClaimCostE2ETests.testStockNeverStaleAfterSwitchingSpace.
    /// Guards lessons: #634, #692.
    func testStockIsNeverStale() async throws {
        try await scenario("SwipeClaimCostE2ETests.testStockIsUsedAndIdenticalWhenNothingChanged", .slideSidebar) { try scenarioStockIsUsedAndIdenticalWhenNothingChanged() }
        try await scenario("SwipeClaimCostE2ETests.testStockNeverStaleAfterContentChanges", .slideSidebar) { try scenarioStockNeverStaleAfterContentChanges() }
        try await scenario("SwipeClaimCostE2ETests.testStockNeverStaleAfterLayoutChanges", .slideSidebar) { try scenarioStockNeverStaleAfterLayoutChanges() }
        try await scenario("SwipeClaimCostE2ETests.testStockNeverStaleAfterSwitchingSpace", .slideSidebar, startsSession: true) { try scenarioStockNeverStaleAfterSwitchingSpace() }
    }

    /// At most two stocks, none with one Space, nothing while idle; nothing left behind when the window closes; a stock stays hidden and click-through until shown.
    /// Merged from: SwipeClaimCostE2ETests.testAtMostTwoStocksNoneWithOneSpaceAndNothingWhileIdle; SwipeClaimCostE2ETests.testNothingLeftBehindWhenTheWindowCloses; SwipeClaimCostE2ETests.testStockStaysHiddenAndClickThroughUntilShown.
    func testStockCountsLifecycleAndHiddenState() async throws {
        try await scenario("SwipeClaimCostE2ETests.testAtMostTwoStocksNoneWithOneSpaceAndNothingWhileIdle", .slideSidebar, startsSession: true) { try await scenarioAtMostTwoStocksNoneWithOneSpaceAndNothingWhileIdle() }
        try await scenario("SwipeClaimCostE2ETests.testNothingLeftBehindWhenTheWindowCloses", .slideSidebar, startsSession: true) { try await scenarioNothingLeftBehindWhenTheWindowCloses() }
        try await scenario("SwipeClaimCostE2ETests.testStockStaysHiddenAndClickThroughUntilShown", .slideSidebar, startsSession: true) { try scenarioStockStaysHiddenAndClickThroughUntilShown() }
    }

    /// A real swipe switches from the stock and the next one is built; a spring back keeps the next swipe ready; Reduce Motion still uses the stock.
    /// Merged from: SwipeClaimCostE2ETests.testRealSwipeStillSwitchesFromTheStockAndTheNextOneIsBuilt; SwipeClaimCostE2ETests.testSpringBackKeepsTheNextSwipeReady; SwipeClaimCostE2ETests.testReduceMotionStillUsesTheStock.
    func testRealSwipesUseTheStockAndSpringBackKeepsTheNextReady() async throws {
        try await scenario("SwipeClaimCostE2ETests.testRealSwipeStillSwitchesFromTheStockAndTheNextOneIsBuilt", .slideSidebar, startsSession: true) { try await scenarioRealSwipeStillSwitchesFromTheStockAndTheNextOneIsBuilt() }
        try await scenario("SwipeClaimCostE2ETests.testSpringBackKeepsTheNextSwipeReady", .slideSidebar, startsSession: true) { try await scenarioSpringBackKeepsTheNextSwipeReady() }
        try await scenario("SwipeClaimCostE2ETests.testReduceMotionStillUsesTheStock", .slideSidebar, startsSession: true) { try scenarioReduceMotionStillUsesTheStock() }
    }

    /// Neighbour warming wakes at most the two Spaces either side; warm neighbours survive the idle sweep but not memory pressure; the warm set follows closing, moving, pinning, archiving and Space deletion; outside the warm set the idle sweep and auto-archive behave as before.
    /// Merged from: InstantSpaceSwitchE2ETests.testNeighbourWarmingWakesAtMostTheTwoSpacesEitherSide; InstantSpaceSwitchE2ETests.testWarmNeighboursSurviveTheIdleSweepButNotMemoryPressure; AdversarialInstantSwitchQAE2ETests.testWarmSetFollowsClosingMovingPinningArchivingAndSpaceDeletion; AdversarialInstantSwitchQAE2ETests.testIdleSweepAndAutoArchiveBehaveAsBeforeOutsideTheWarmSet.
    /// Guards lessons: #669.
    func testWarmNeighboursSweepMemoryPressureAndSetChanges() async throws {
        try await scenario("InstantSpaceSwitchE2ETests.testNeighbourWarmingWakesAtMostTheTwoSpacesEitherSide", .slideWarming) { try await scenarioNeighbourWarmingWakesAtMostTheTwoSpacesEitherSide() }
        try await scenario("InstantSpaceSwitchE2ETests.testWarmNeighboursSurviveTheIdleSweepButNotMemoryPressure", .slideWarming) { try await scenarioWarmNeighboursSurviveTheIdleSweepButNotMemoryPressure() }
        try await scenario("AdversarialInstantSwitchQAE2ETests.testWarmSetFollowsClosingMovingPinningArchivingAndSpaceDeletion", .slideWarming) { try await scenarioWarmSetFollowsClosingMovingPinningArchivingAndSpaceDeletion() }
        try await scenario("AdversarialInstantSwitchQAE2ETests.testIdleSweepAndAutoArchiveBehaveAsBeforeOutsideTheWarmSet", .slideWarming) { try await scenarioIdleSweepAndAutoArchiveBehaveAsBeforeOutsideTheWarmSet() }
    }

    /// A click slide shows the target's live page at every fraction and never reloads; a cancelled slide, a deleted target Space, an overlay or a key leave nothing behind.
    /// Merged from: InstantSpaceSwitchE2ETests.testClickSlideShowsTheTargetsLivePageAtEveryFractionAndNeverReloads; InstantSpaceSwitchE2ETests.testCancelledSlideLeavesNothingBehind; InstantSpaceSwitchE2ETests.testDeletingTheTargetSpaceMidSlideEndsThePreview; InstantSpaceSwitchE2ETests.testAnOverlayOrKeyLandsTheSlideCleanly.
    func testClickSlidesShowTheLivePageAndEndCleanly() async throws {
        try await scenario("InstantSpaceSwitchE2ETests.testClickSlideShowsTheTargetsLivePageAtEveryFractionAndNeverReloads", .slideWarming) { try await scenarioClickSlideShowsTheTargetsLivePageAtEveryFractionAndNeverReloads() }
        try await scenario("InstantSpaceSwitchE2ETests.testCancelledSlideLeavesNothingBehind", .slideWarming) { try await scenarioCancelledSlideLeavesNothingBehind() }
        try await scenario("InstantSpaceSwitchE2ETests.testDeletingTheTargetSpaceMidSlideEndsThePreview", .slideWarming) { try await scenarioDeletingTheTargetSpaceMidSlideEndsThePreview() }
        try await scenario("InstantSpaceSwitchE2ETests.testAnOverlayOrKeyLandsTheSlideCleanly", .slideWarming) { try await scenarioAnOverlayOrKeyLandsTheSlideCleanly() }
    }

    /// Reduce Motion switches at once to an already loaded page; a slide into a Space of another profile; targets that aren't a plain tab have no page preview; a swipe wakes the target at the claim and shows its page while following the fingers.
    /// Merged from: InstantSpaceSwitchE2ETests.testReduceMotionSwitchesAtOnceToAnAlreadyLoadedPage; InstantSpaceSwitchE2ETests.testSlideIntoASpaceOfAnotherProfile; InstantSpaceSwitchE2ETests.testTargetsThatArentAPlainTabHaveNoPagePreview; InstantSpaceSwitchE2ETests.testSwipeWakesTheTargetAtTheClaimAndShowsItsPageWhileFollowingTheFingers.
    func testReduceMotionOtherProfileNonPlainTargetsAndTheClaimWake() async throws {
        try await scenario("InstantSpaceSwitchE2ETests.testReduceMotionSwitchesAtOnceToAnAlreadyLoadedPage", .slideWarming, startsSession: true) { try await scenarioReduceMotionSwitchesAtOnceToAnAlreadyLoadedPage() }
        try await scenario("InstantSpaceSwitchE2ETests.testSlideIntoASpaceOfAnotherProfile", .slideWarming) { try await scenarioSlideIntoASpaceOfAnotherProfile() }
        try await scenario("InstantSpaceSwitchE2ETests.testTargetsThatArentAPlainTabHaveNoPagePreview", .slideWarming) { try await scenarioTargetsThatArentAPlainTabHaveNoPagePreview() }
        try await scenario("InstantSpaceSwitchE2ETests.testSwipeWakesTheTargetAtTheClaimAndShowsItsPageWhileFollowingTheFingers", .slideWarming, startsSession: true) { try await scenarioSwipeWakesTheTargetAtTheClaimAndShowsItsPageWhileFollowingTheFingers() }
    }

    /// INSTANT-SWITCH-METRIC lines: a plain switch to a loaded page hidden 1 s and a long time, hibernated and never woken; the slide after warming; the memory of warm neighbours; attaching the live page to the card.
    /// Merged from: InstantSpaceSwitchE2ETests.testMeasureInstantSwitchLatency; InstantSpaceSwitchE2ETests.testMeasureInstantSwitchToNeverWokenTab; InstantSpaceSwitchE2ETests.testMeasureSlideAfterWarming; InstantSpaceSwitchE2ETests.testMeasureMemoryOfWarmNeighbours; AdversarialInstantSwitchQAE2ETests.testMetricAttachingTheLivePageToTheCard.
    func testInstantSwitchMetrics() async throws {
        try await scenario("InstantSpaceSwitchE2ETests.testMeasureInstantSwitchLatency", .slideWarming) { try await scenarioMeasureInstantSwitchLatency() }
        try await scenario("InstantSpaceSwitchE2ETests.testMeasureInstantSwitchToNeverWokenTab", .slideWarming) { try await scenarioMeasureInstantSwitchToNeverWokenTab() }
        try await scenario("InstantSpaceSwitchE2ETests.testMeasureSlideAfterWarming", .slideWarming) { try await scenarioMeasureSlideAfterWarming() }
        try await scenario("InstantSpaceSwitchE2ETests.testMeasureMemoryOfWarmNeighbours", .slideWarming) { try await scenarioMeasureMemoryOfWarmNeighbours() }
        try await scenario("AdversarialInstantSwitchQAE2ETests.testMetricAttachingTheLivePageToTheCard", .slideWarming) { try await scenarioMetricAttachingTheLivePageToTheCard() }
    }

    /// A preview never takes a web view another window shows; a neighbour of another profile warms in its own data store and survives its deletion (control: with warming off); incognito windows never warm and the main window never warms their tabs.
    /// Merged from: AdversarialInstantSwitchQAE2ETests.testPreviewNeverTakesAWebViewAnotherWindowIsShowing; AdversarialInstantSwitchQAE2ETests.testANeighbourOfAnotherProfileWarmsInItsOwnDataStoreAndSurvivesItsDeletion; AdversarialInstantSwitchQAE2ETests.testControlOtherProfileDeletionWithWarmingOff; AdversarialInstantSwitchQAE2ETests.testIncognitoWindowsNeverWarmAndTheMainWindowNeverWarmsTheirTabs.
    func testPreviewAnotherWindowOtherProfilesAndIncognito() async throws {
        try await scenario("AdversarialInstantSwitchQAE2ETests.testPreviewNeverTakesAWebViewAnotherWindowIsShowing", .slideWarming) { try await scenarioPreviewNeverTakesAWebViewAnotherWindowIsShowing() }
        try await scenario("AdversarialInstantSwitchQAE2ETests.testANeighbourOfAnotherProfileWarmsInItsOwnDataStoreAndSurvivesItsDeletion", .slideWarming) { try await scenarioANeighbourOfAnotherProfileWarmsInItsOwnDataStoreAndSurvivesItsDeletion() }
        try await scenario("AdversarialInstantSwitchQAE2ETests.testControlOtherProfileDeletionWithWarmingOff", .slideWarming) { try await scenarioControlOtherProfileDeletionWithWarmingOff() }
        try await scenario("AdversarialInstantSwitchQAE2ETests.testIncognitoWindowsNeverWarmAndTheMainWindowNeverWarmsTheirTabs", .slideWarming) { try await scenarioIncognitoWindowsNeverWarmAndTheMainWindowNeverWarmsTheirTabs() }
    }

    /// Memory pressure during a slide never unloads the sliding page; slides onto Split, Easel, Note and an empty Space show no page preview and wake nothing; Peek and Little Arc opening during a slide; a target with a dialog, a crash, a download or a blank page; auto PiP fires once for a slide that leaves a playing video.
    /// Merged from: AdversarialInstantSwitchQAE2ETests.testMemoryPressureDuringASlideNeverUnloadsThePageThatIsSlidingIn; AdversarialInstantSwitchQAE2ETests.testSlidesOntoSplitEaselNoteAndEmptySpaceShowNoPagePreviewAndWakeNothing; AdversarialInstantSwitchQAE2ETests.testPeekAndLittleArcOpenDuringASlide; AdversarialInstantSwitchQAE2ETests.testATargetWithADialogACrashADownloadOrABlankPage; AdversarialInstantSwitchQAE2ETests.testAutoPictureInPictureFiresOnceForASlideThatLeavesAPlayingVideo.
    /// Guards lessons: #667, #671, #673, #689.
    func testMemoryPressureSplitEaselPeekDialogsAndAutoPiPDuringSlides() async throws {
        try await scenario("AdversarialInstantSwitchQAE2ETests.testMemoryPressureDuringASlideNeverUnloadsThePageThatIsSlidingIn", .slideWarming) { try await scenarioMemoryPressureDuringASlideNeverUnloadsThePageThatIsSlidingIn() }
        try await scenario("AdversarialInstantSwitchQAE2ETests.testSlidesOntoSplitEaselNoteAndEmptySpaceShowNoPagePreviewAndWakeNothing", .slideWarming) { try await scenarioSlidesOntoSplitEaselNoteAndEmptySpaceShowNoPagePreviewAndWakeNothing() }
        try await scenario("AdversarialInstantSwitchQAE2ETests.testPeekAndLittleArcOpenDuringASlide", .slideWarming) { try await scenarioPeekAndLittleArcOpenDuringASlide() }
        try await scenario("AdversarialInstantSwitchQAE2ETests.testATargetWithADialogACrashADownloadOrABlankPage", .slideWarming) { try await scenarioATargetWithADialogACrashADownloadOrABlankPage() }
        try await scenario("AdversarialInstantSwitchQAE2ETests.testAutoPictureInPictureFiresOnceForASlideThatLeavesAPlayingVideo", .slideWarming) { try await scenarioAutoPictureInPictureFiresOnceForASlideThatLeavesAPlayingVideo() }
    }

    /// Every interruption of a live preview leaves nothing in the pane; the preview takes no clicks and is hidden from accessibility; warm hidden pages keep the timer back-off and their idle cost is printed.
    /// Merged from: AdversarialInstantSwitchQAE2ETests.testEveryInterruptionOfALivePreviewLeavesNothingInThePane; AdversarialInstantSwitchQAE2ETests.testThePreviewTakesNoClicksAndIsHiddenFromAccessibility; AdversarialInstantSwitchQAE2ETests.testWarmHiddenPagesKeepTheTimerBackOffAndTheirIdleCostIsPrinted.
    /// Guards lessons: #261, #668, #672.
    func testLivePreviewInterruptionsNoClicksAndHiddenPageCost() async throws {
        try await scenario("AdversarialInstantSwitchQAE2ETests.testEveryInterruptionOfALivePreviewLeavesNothingInThePane", .slideWarming, startsSession: true) { try await scenarioEveryInterruptionOfALivePreviewLeavesNothingInThePane() }
        try await scenario("AdversarialInstantSwitchQAE2ETests.testThePreviewTakesNoClicksAndIsHiddenFromAccessibility", .slideWarming) { try await scenarioThePreviewTakesNoClicksAndIsHiddenFromAccessibility() }
        try await scenario("AdversarialInstantSwitchQAE2ETests.testWarmHiddenPagesKeepTheTimerBackOffAndTheirIdleCostIsPrinted", .slideWarming) { try await scenarioWarmHiddenPagesKeepTheTimerBackOffAndTheirIdleCostIsPrinted() }
    }

    /// A swipe wraps at both ends with the target coming in from the fingers' side; the swipe target table; two Spaces both lead to the other from the gesture side and flip sides through zero without rebuilding; one Space rubber-bands and never pushes.
    /// Merged from: SpaceWrapAndPushE2ETests.testSwipeWrapsAtBothEndsWithTheTargetComingInFromTheFingersSide; SpaceWrapAndPushE2ETests.testSwipeTargetTable; SpaceWrapAndPushE2ETests.testTwoSpacesBothDirectionsLeadToTheOtherFromTheGestureSide; SpaceWrapAndPushE2ETests.testReversalThroughZeroWithTwoSpacesFlipsSidesWithoutRebuilding; SpaceWrapAndPushE2ETests.testOneSpaceRubberBandsAndNeverPushes.
    func testWrapAtBothEndsTargetTableTwoSpacesAndOneSpace() async throws {
        try await scenario("SpaceWrapAndPushE2ETests.testSwipeWrapsAtBothEndsWithTheTargetComingInFromTheFingersSide", .slideWarming, startsSession: true) { try await scenarioSwipeWrapsAtBothEndsWithTheTargetComingInFromTheFingersSide() }
        try await scenario("SpaceWrapAndPushE2ETests.testSwipeTargetTable", .slideWarming) { try await scenarioSwipeTargetTable() }
        try await scenario("SpaceWrapAndPushE2ETests.testTwoSpacesBothDirectionsLeadToTheOtherFromTheGestureSide", .slideWarming, startsSession: true) { try await scenarioTwoSpacesBothDirectionsLeadToTheOtherFromTheGestureSide() }
        try await scenario("SpaceWrapAndPushE2ETests.testReversalThroughZeroWithTwoSpacesFlipsSidesWithoutRebuilding", .slideWarming, startsSession: true) { try await scenarioReversalThroughZeroWithTwoSpacesFlipsSidesWithoutRebuilding() }
        try await scenario("SpaceWrapAndPushE2ETests.testOneSpaceRubberBandsAndNeverPushes", .slideWarming, startsSession: true) { try await scenarioOneSpaceRubberBandsAndNeverPushes() }
    }

    /// Command and dot slides follow the order even from the last to the first; warm and prepared neighbours are the wrapped ones; with two Spaces the other is warmed and prepared only once.
    /// Merged from: SpaceWrapAndPushE2ETests.testCommandAndDotSlidesFollowTheOrderEvenFromTheLastToTheFirst; SpaceWrapAndPushE2ETests.testWarmAndPreparedNeighboursAreTheWrappedOnes; SpaceWrapAndPushE2ETests.testTwoSpacesWarmAndPrepareTheOtherOnlyOnce.
    func testCommandSlidesWarmAndPreparedNeighboursFollowTheWrap() async throws {
        try await scenario("SpaceWrapAndPushE2ETests.testCommandAndDotSlidesFollowTheOrderEvenFromTheLastToTheFirst", .slideWarming) { try await scenarioCommandAndDotSlidesFollowTheOrderEvenFromTheLastToTheFirst() }
        try await scenario("SpaceWrapAndPushE2ETests.testWarmAndPreparedNeighboursAreTheWrappedOnes", .slideWarming, startsSession: true) { try await scenarioWarmAndPreparedNeighboursAreTheWrappedOnes() }
        try await scenario("SpaceWrapAndPushE2ETests.testTwoSpacesWarmAndPrepareTheOtherOnlyOnce", .slideWarming, startsSession: true) { try await scenarioTwoSpacesWarmAndPrepareTheOtherOnlyOnce() }
    }

    /// The full-width push at a quarter, half and three quarters; the card and sidebar follow Zen's damped ~1:3 preview curve and both settle together; push travel maps with pixel rounding and never overlaps.
    /// Merged from: SpaceWrapAndPushE2ETests.testPushAtQuarterHalfAndThreeQuarters; SpaceWrapAndPushE2ETests.testSwipeMovesTheCardOneToOneWithTheFingersAndSettlesBothTogether; SpaceWrapAndPushE2ETests.testPushTravelMapsWithPixelRoundingAndNeverOverlaps.
    /// Guards lessons: #690.
    func testPushGeometry() async throws {
        try await scenario("SpaceWrapAndPushE2ETests.testPushAtQuarterHalfAndThreeQuarters", .slideWarming, startsSession: true) { try await scenarioPushAtQuarterHalfAndThreeQuarters() }
        try await scenario("SpaceWrapAndPushE2ETests.testSwipeMovesTheCardOneToOneWithTheFingersAndSettlesBothTogether", .slideWarming, startsSession: true) { try await scenarioSwipeMovesTheCardOneToOneWithTheFingersAndSettlesBothTogether() }
        try await scenario("SpaceWrapAndPushE2ETests.testPushTravelMapsWithPixelRoundingAndNeverOverlaps", .slideWarming) { scenarioPushTravelMapsWithPixelRoundingAndNeverOverlaps() }
    }

    /// Non-page targets push the paper face; leaving an Easel, Note or Split View moves out; Reduce Motion switches at once with no push; interruptions leave nothing offset or hidden; per-frame cost of the push (metric).
    /// Merged from: SpaceWrapAndPushE2ETests.testNonPageTargetsPushThePaperFace; SpaceWrapAndPushE2ETests.testLeavingEaselNoteAndSplitViewMoveOut; SpaceWrapAndPushE2ETests.testReduceMotionSwitchesAtOnceWithNoPush; SpaceWrapAndPushE2ETests.testInterruptionsLeaveNothingOffsetOrHidden; SpaceWrapAndPushE2ETests.testMetricPerFrameCostOfThePush.
    func testNonPageTargetsReduceMotionInterruptionsAndPushCost() async throws {
        try await scenario("SpaceWrapAndPushE2ETests.testNonPageTargetsPushThePaperFace", .slideWarming, startsSession: true) { try await scenarioNonPageTargetsPushThePaperFace() }
        try await scenario("SpaceWrapAndPushE2ETests.testLeavingEaselNoteAndSplitViewMoveOut", .slideWarming, startsSession: true) { try await scenarioLeavingEaselNoteAndSplitViewMoveOut() }
        try await scenario("SpaceWrapAndPushE2ETests.testReduceMotionSwitchesAtOnceWithNoPush", .slideWarming, startsSession: true) { try await scenarioReduceMotionSwitchesAtOnceWithNoPush() }
        try await scenario("SpaceWrapAndPushE2ETests.testInterruptionsLeaveNothingOffsetOrHidden", .slideWarming, startsSession: true) { try await scenarioInterruptionsLeaveNothingOffsetOrHidden() }
        try await scenario("SpaceWrapAndPushE2ETests.testMetricPerFrameCostOfThePush", .slideWarming) { try await scenarioMetricPerFrameCostOfThePush() }
    }

    /// A cold target never shows white in the card in either appearance; a dark push has no bright pixel at any fraction; blank faces match the card in Light and Dark and through landing; a Space's own colour never tints the incoming face.
    /// Merged from: AdversarialSpacePushQAE2ETests.testAColdTargetNeverShowsWhiteInTheCardInEitherAppearance; AdversarialSpacePushQAE2ETests.testDarkPushHasNoBrightPixelAtAnyFractionClickOrSwipe; AdversarialSpacePushQAE2ETests.testBlankFacesMatchTheCardInLightAndDarkAndThroughLanding; AdversarialSpacePushQAE2ETests.testASpacesOwnColourNeverTintsTheIncomingCardFace.
    /// Guards lessons: #696, #697, #698.
    func testBlankFacesNeverWhiteInLightAndDark() async throws {
        try await scenario("AdversarialSpacePushQAE2ETests.testAColdTargetNeverShowsWhiteInTheCardInEitherAppearance", .slideWarming, startsSession: true) { try await scenarioAColdTargetNeverShowsWhiteInTheCardInEitherAppearance() }
        try await scenario("AdversarialSpacePushQAE2ETests.testDarkPushHasNoBrightPixelAtAnyFractionClickOrSwipe", .slideWarming, startsSession: true) { try await scenarioDarkPushHasNoBrightPixelAtAnyFractionClickOrSwipe() }
        try await scenario("AdversarialSpacePushQAE2ETests.testBlankFacesMatchTheCardInLightAndDarkAndThroughLanding", .slideWarming, startsSession: true) { try await scenarioBlankFacesMatchTheCardInLightAndDarkAndThroughLanding() }
        try await scenario("AdversarialSpacePushQAE2ETests.testASpacesOwnColourNeverTintsTheIncomingCardFace", .slideWarming, startsSession: true) { try await scenarioASpacesOwnColourNeverTintsTheIncomingCardFace() }
    }

    /// The card keeps following the fingers past the sidebar's width; long pulls settle over their whole distance both ways; a huge pull is clamped to the card's width; reversals through zero with three Spaces rebuild cleanly; momentum after release switches once.
    /// Merged from: AdversarialSpacePushQAE2ETests.testTheCardKeepsFollowingTheFingersPastTheSidebarsWidth; AdversarialSpacePushQAE2ETests.testLongPullsSettleOverTheirWholeDistanceBothWays; AdversarialSpacePushQAE2ETests.testAHugePullIsClampedToTheCardsWidth; AdversarialSpacePushQAE2ETests.testReversalsThroughZeroWithThreeSpacesRebuildCleanly; AdversarialSpacePushQAE2ETests.testMomentumAfterReleaseSwitchesOnceAndLeavesNothing.
    /// Guards lessons: #695.
    func testLongPullsHugePullsReversalsAndMomentumAfterRelease() async throws {
        try await scenario("AdversarialSpacePushQAE2ETests.testTheCardKeepsFollowingTheFingersPastTheSidebarsWidth", .slideWarming, startsSession: true) { try await scenarioTheCardKeepsFollowingTheFingersPastTheSidebarsWidth() }
        try await scenario("AdversarialSpacePushQAE2ETests.testLongPullsSettleOverTheirWholeDistanceBothWays", .slideWarming, startsSession: true) { try await scenarioLongPullsSettleOverTheirWholeDistanceBothWays() }
        try await scenario("AdversarialSpacePushQAE2ETests.testAHugePullIsClampedToTheCardsWidth", .slideWarming, startsSession: true) { try await scenarioAHugePullIsClampedToTheCardsWidth() }
        try await scenario("AdversarialSpacePushQAE2ETests.testReversalsThroughZeroWithThreeSpacesRebuildCleanly", .slideWarming, startsSession: true) { try await scenarioReversalsThroughZeroWithThreeSpacesRebuildCleanly() }
        try await scenario("AdversarialSpacePushQAE2ETests.testMomentumAfterReleaseSwitchesOnceAndLeavesNothing", .slideWarming, startsSession: true) { try await scenarioMomentumAfterReleaseSwitchesOnceAndLeavesNothing() }
    }

    /// The wrapped neighbour deleted mid-swipe ends cleanly; a Space added mid-push doesn't redirect it; two Spaces in different profiles push and switch the profile.
    /// Merged from: AdversarialSpacePushQAE2ETests.testTheWrappedNeighbourDeletedMidSwipeEndsCleanly; AdversarialSpacePushQAE2ETests.testASpaceAddedMidPushDoesNotRedirectIt; AdversarialSpacePushQAE2ETests.testTwoSpacesInDifferentProfilesPushAndSwitchTheProfile.
    func testWrappedNeighbourDeletedSpaceAddedAndProfilesDuringAPush() async throws {
        try await scenario("AdversarialSpacePushQAE2ETests.testTheWrappedNeighbourDeletedMidSwipeEndsCleanly", .slideWarming, startsSession: true) { try await scenarioTheWrappedNeighbourDeletedMidSwipeEndsCleanly() }
        try await scenario("AdversarialSpacePushQAE2ETests.testASpaceAddedMidPushDoesNotRedirectIt", .slideWarming, startsSession: true) { try await scenarioASpaceAddedMidPushDoesNotRedirectIt() }
        try await scenario("AdversarialSpacePushQAE2ETests.testTwoSpacesInDifferentProfilesPushAndSwitchTheProfile", .slideWarming, startsSession: true) { try await scenarioTwoSpacesInDifferentProfilesPushAndSwitchTheProfile() }
    }

    /// A push never takes a page shown in another window; incognito with several Spaces wraps and pushes; a push lays out nothing and resizes nothing.
    /// Merged from: AdversarialSpacePushQAE2ETests.testAPushNeverTakesAPageShownInAnotherWindow; AdversarialSpacePushQAE2ETests.testIncognitoWithSeveralSpacesWrapsAndPushes; AdversarialSpacePushQAE2ETests.testAPushLaysOutNothingAndResizesNothing.
    func testPushAnotherWindowIncognitoAndNoLayout() async throws {
        try await scenario("AdversarialSpacePushQAE2ETests.testAPushNeverTakesAPageShownInAnotherWindow", .slideWarming, startsSession: true) { try await scenarioAPushNeverTakesAPageShownInAnotherWindow() }
        try await scenario("AdversarialSpacePushQAE2ETests.testIncognitoWithSeveralSpacesWrapsAndPushes", .slideWarming, startsSession: true) { try await scenarioIncognitoWithSeveralSpacesWrapsAndPushes() }
        try await scenario("AdversarialSpacePushQAE2ETests.testAPushLaysOutNothingAndResizesNothing", .slideWarming, startsSession: true) { try await scenarioAPushLaysOutNothingAndResizesNothing() }
    }

    /// Swipes start over the traffic lights, the pill, the dots and the mini-player; nothing laid over the card starts a swipe; Little Arc is not a window that swipes between Spaces; the outer edge still drags and double-clicks after a swipe from it.
    /// Merged from: AdversarialSpacePushQAE2ETests.testSwipesStartOverTrafficLightsPillDotsAndTheMiniPlayer; AdversarialSpacePushQAE2ETests.testNothingLaidOverTheCardStartsASwipe; AdversarialSpacePushQAE2ETests.testLittleArcIsNotAWindowThatSwipesBetweenSpaces; AdversarialSpacePushQAE2ETests.testTheOuterEdgeStillDragsAndDoubleClicksAfterASwipeFromIt.
    func testSwipesStartOverChromeNothingOverTheCardLittleArcAndTheOuterEdge() async throws {
        try await scenario("AdversarialSpacePushQAE2ETests.testSwipesStartOverTrafficLightsPillDotsAndTheMiniPlayer", .slideWarming, startsSession: true) { try await scenarioSwipesStartOverTrafficLightsPillDotsAndTheMiniPlayer() }
        try await scenario("AdversarialSpacePushQAE2ETests.testNothingLaidOverTheCardStartsASwipe", .slideWarming, startsSession: true) { try await scenarioNothingLaidOverTheCardStartsASwipe() }
        try await scenario("AdversarialSpacePushQAE2ETests.testLittleArcIsNotAWindowThatSwipesBetweenSpaces", .slideWarming) { scenarioLittleArcIsNotAWindowThatSwipesBetweenSpaces() }
        try await scenario("AdversarialSpacePushQAE2ETests.testTheOuterEdgeStillDragsAndDoubleClicksAfterASwipeFromIt", .slideWarming, startsSession: true) { try await scenarioTheOuterEdgeStillDragsAndDoubleClicksAfterASwipeFromIt() }
    }

    /// A horizontal trackpad scroll event (`phase`: 1 began, 2 changed, 4 ended, 8 cancelled) at `point`, stamped now,
    /// sent straight to `window`.
    func sendSwipeScroll(_ window: NSWindow, at point: NSPoint, dx: Int32, phase: Int64) {
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: dx, wheel3: 0)
        else { return XCTFail("event") }
        let screen = window.convertPoint(toScreen: point)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        cg.location = CGPoint(x: screen.x, y: primaryHeight - screen.y)
        cg.timestamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(dx))
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
        if let inverted = CGEventField(rawValue: 137) { cg.setIntegerValueField(inverted, value: 1) }
        if let event = NSEvent(cgEvent: cg) { window.sendEvent(event) }
    }
}

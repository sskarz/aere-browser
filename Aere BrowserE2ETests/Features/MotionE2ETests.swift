@testable import Aere_Browser
import AppKit
import Foundation
import QuartzCore
import XCTest

/// Transitions and motion (state blends #480-#489, faster motion #510-#519): overlay cards, the Command Bar, Peek,
/// the tab-switch ghost, sidebar rows and the find bar blend instead of snapping; every transition length / curve is
/// an `AereMotion.Timing` / `Curve` token; keys and clicks land a running slide or blend instead of waiting for it.
///
/// One class for the former StateBlends (smoke + adversarial), MotionTokens and AdversarialFasterMotion classes. Each
/// old test body is a part (a function named after the old test, in the `+…` files) run inside a `scenario(…)` named
/// after it, on its own fresh session with every motion hook reset first. Under the test host animations are instant
/// unless `AereMotion.durationOverride` is set; the clock is held (`holdsClock`) so a test can look at the layers at a
/// chosen point of the movement.
@MainActor
final class MotionE2ETests: AereE2ETestCase {
    override func tearDownWithError() throws {
        resetMotionHooks()
        (AereAppController.shared.memoryPressure.source as? SimulatedMemoryPressureSource)?.simulate(.normal)
        try super.tearDownWithError()
    }

    /// Every static hook any part of this class sets. Called before and after each scenario and in tearDown.
    func resetMotionHooks() {
        AereMotion.finishAll()
        ToastMotion.finishAll()
        AereMotion.durationOverride = nil
        AereMotion.holdsClock = false
        SpaceSlideController.animationOverride = nil
        SpaceSlideController.holdsClock = false
        BrowserRootView.sidebarAnimationOverride = nil
        BrowserRootView.holdsTransitionClock = false
        SpaceColorTransition.animatesUnderTests = false
    }

    /// One part of a merged test: fresh session, clean hooks; `blends` = the state-blend tests' setUp (0.4 s runs on a
    /// held clock).
    func motion(_ name: String, blends: Bool = false, _ body: () async throws -> Void) async throws {
        try await scenario(name) {
            resetMotionHooks()
            relaunchSession(storageID: nil)
            if blends {
                AereMotion.durationOverride = 0.4
                AereMotion.holdsClock = true
            }
            defer {
                (AereAppController.shared.memoryPressure.source as? SimulatedMemoryPressureSource)?.simulate(.normal)
                resetMotionHooks()
            }
            try await body()
        }
    }

    // MARK: Tokens and curves (no session needed beyond the first)

    /// Merged from: MotionTokensSmoke.testEveryTransitionLengthIsPositiveAndWithinTheCap, .testEverySiteReadsItsToken,
    /// .testCurvesStartFastAndNeverGoBackwards, AdversarialFasterMotion.testCurveValueMatchesADenseInverseAndTheCoreAnimationPoints,
    /// .testInitialSlopeIsFiniteOrExplicitlyInfinite. Guards lessons: #509, #510-#519 (token lengths, cap, curves).
    func testTokenLengthsSitesAndCurveMath() async throws {
        try await motion("MotionTokensSmoke.testEveryTransitionLengthIsPositiveAndWithinTheCap") { everyTransitionLengthIsPositiveAndWithinTheCap() }
        try await motion("MotionTokensSmoke.testEverySiteReadsItsToken") { everySiteReadsItsToken() }
        try await motion("MotionTokensSmoke.testCurvesStartFastAndNeverGoBackwards") { curvesStartFastAndNeverGoBackwards() }
        try await motion("AdversarialFasterMotion.testCurveValueMatchesADenseInverseAndTheCoreAnimationPoints") { curveValueMatchesADenseInverseAndTheCoreAnimationPoints() }
        try await motion("AdversarialFasterMotion.testInitialSlopeIsFiniteOrExplicitlyInfinite") { initialSlopeIsFiniteOrExplicitlyInfinite() }
    }

    /// Merged from: AdversarialFasterMotion.testSettleDurationStaysFiniteAndBetweenTheFloorAndTheLongestForAnyInput,
    /// MotionTokensSmoke.testRunningBlendsUseTheTokensLengthAndCurve, .testReduceMotionFadesStayWithinTenthOfASecond,
    /// AdversarialFasterMotion.testTheColourFadeStartsSoftlyFinishesAtZeroAndAnInterruptionHandsOver,
    /// .testReduceMotionLeavesNoClockOrRunEvenWithEveryOverrideSet. Guards lessons: #510-#519, #513 (the settle length is a function).
    func testSettleRunningBlendsReduceMotionAndColourFade() async throws {
        try await motion("AdversarialFasterMotion.testSettleDurationStaysFiniteAndBetweenTheFloorAndTheLongestForAnyInput") { settleDurationStaysFiniteAndBetweenTheFloorAndTheLongestForAnyInput() }
        try await motion("MotionTokensSmoke.testRunningBlendsUseTheTokensLengthAndCurve") { try runningBlendsUseTheTokensLengthAndCurve() }
        try await motion("MotionTokensSmoke.testReduceMotionFadesStayWithinTenthOfASecond") { try reduceMotionFadesStayWithinTenthOfASecond() }
        try await motion("AdversarialFasterMotion.testTheColourFadeStartsSoftlyFinishesAtZeroAndAnInterruptionHandsOver") { try await theColourFadeStartsSoftlyFinishesAtZeroAndAnInterruptionHandsOver() }
        try await motion("AdversarialFasterMotion.testReduceMotionLeavesNoClockOrRunEvenWithEveryOverrideSet") { try await reduceMotionLeavesNoClockOrRunEvenWithEveryOverrideSet() }
    }

    // MARK: Input never waits for a transition (#510)

    /// Merged from: MotionTokensSmoke.testAKeyDuringASpaceSlideLandsItAndActsOnTheNewSpace,
    /// .testAClickDuringASpaceSlideLandsItFirst, .testControlTabTwiceDuringATabCrossfadeSwitchesAtOnceBothTimes,
    /// AdversarialFasterMotion.testAKeyLandingASettlingSlideLeavesNoOverlayOrCounterBehindAndSwitchesOnce,
    /// .testAClickOnARowThatOnlyExistsInTheNextSpaceHitsItAfterTheClickLandedTheSlide. Guards lessons: #510.
    func testKeysAndClicksLandASpaceSlideFirst() async throws {
        try await motion("MotionTokensSmoke.testAKeyDuringASpaceSlideLandsItAndActsOnTheNewSpace (#510)") { try aKeyDuringASpaceSlideLandsItAndActsOnTheNewSpace() }
        try await motion("MotionTokensSmoke.testAClickDuringASpaceSlideLandsItFirst (#510)") { try aClickDuringASpaceSlideLandsItFirst() }
        try await motion("MotionTokensSmoke.testControlTabTwiceDuringATabCrossfadeSwitchesAtOnceBothTimes (#510)") { try await controlTabTwiceDuringATabCrossfadeSwitchesAtOnceBothTimes() }
        try await motion("AdversarialFasterMotion.testAKeyLandingASettlingSlideLeavesNoOverlayOrCounterBehindAndSwitchesOnce (#510)") { try await aKeyLandingASettlingSlideLeavesNoOverlayOrCounterBehindAndSwitchesOnce() }
        try await motion("AdversarialFasterMotion.testAClickOnARowThatOnlyExistsInTheNextSpaceHitsItAfterTheClickLandedTheSlide (#510)") { try await aClickOnARowThatOnlyExistsInTheNextSpaceHitsItAfterTheClickLandedTheSlide() }
    }

    /// Merged from: AdversarialFasterMotion.testASwitchStartedWhileAnotherSettlesLandsTheFirstThenSlidesToTheSecond,
    /// .testAKeyWhileTheFingersStillHoldTheSwipeNeverLandsIt, .testATabSwitchDuringASpaceSlideLeavesOnePageAndNoGhostWhenItLands,
    /// .testAClickOnASidebarRowWhileRowsSlideSelectsThatRow, .testPeekOpenedDuringACollapseSurvivesItAndTheWindowSettlesCleanly. Guards lessons: #510.
    func testSlidesSettleInOrderAndFingersHoldTheSwipe() async throws {
        try await motion("AdversarialFasterMotion.testASwitchStartedWhileAnotherSettlesLandsTheFirstThenSlidesToTheSecond (#510)") { try await aSwitchStartedWhileAnotherSettlesLandsTheFirstThenSlidesToTheSecond() }
        try await motion("AdversarialFasterMotion.testAKeyWhileTheFingersStillHoldTheSwipeNeverLandsIt (#510)") { try await aKeyWhileTheFingersStillHoldTheSwipeNeverLandsIt() }
        try await motion("AdversarialFasterMotion.testATabSwitchDuringASpaceSlideLeavesOnePageAndNoGhostWhenItLands (#510)") { try await aTabSwitchDuringASpaceSlideLeavesOnePageAndNoGhostWhenItLands() }
        try await motion("AdversarialFasterMotion.testAClickOnASidebarRowWhileRowsSlideSelectsThatRow (#510)") { try await aClickOnASidebarRowWhileRowsSlideSelectsThatRow() }
        try await motion("AdversarialFasterMotion.testPeekOpenedDuringACollapseSurvivesItAndTheWindowSettlesCleanly") { try await peekOpenedDuringACollapseSurvivesItAndTheWindowSettlesCleanly() }
    }

    /// Merged from: AdversarialFasterMotion.testCommandSThenCommandTAtOnceActOnTheNewStateAndLeaveNothingRunning,
    /// .testCommandSThreeTimesFastEndsCollapsedWithBalancedCountersAndNoClock,
    /// .testControlTabThreeTimesDuringCrossfadesLandsOnThePageThreeAheadAndLeavesNoGhost,
    /// .testEscRightAfterOpeningACardPeekOrTheCommandBarClosesItOnceAndLeavesNothing,
    /// .testACardLeavingWhileTheCommandBarArrivesFinishesBothInOrder. Guards lessons: #510-#519 (overlapping short transitions).
    func testOverlappingShortTransitionsLeaveNothingRunning() async throws {
        try await motion("AdversarialFasterMotion.testCommandSThenCommandTAtOnceActOnTheNewStateAndLeaveNothingRunning") { try await commandSThenCommandTAtOnceActOnTheNewStateAndLeaveNothingRunning() }
        try await motion("AdversarialFasterMotion.testCommandSThreeTimesFastEndsCollapsedWithBalancedCountersAndNoClock") { try await commandSThreeTimesFastEndsCollapsedWithBalancedCountersAndNoClock() }
        try await motion("AdversarialFasterMotion.testControlTabThreeTimesDuringCrossfadesLandsOnThePageThreeAheadAndLeavesNoGhost") { try await controlTabThreeTimesDuringCrossfadesLandsOnThePageThreeAheadAndLeavesNoGhost() }
        try await motion("AdversarialFasterMotion.testEscRightAfterOpeningACardPeekOrTheCommandBarClosesItOnceAndLeavesNothing") { try await escRightAfterOpeningACardPeekOrTheCommandBarClosesItOnceAndLeavesNothing() }
        try await motion("AdversarialFasterMotion.testACardLeavingWhileTheCommandBarArrivesFinishesBothInOrder") { try await aCardLeavingWhileTheCommandBarArrivesFinishesBothInOrder() }
    }

    // MARK: Overlay cards, Command Bar, Peek, find bar

    /// Merged from: StateBlendsSmoke.testOverlayCardFadesAndGrowsInThenOutAndIsDismissedOnce, .testReplacingAndInterruptingOverlaysLeavesNothingBehind,
    /// .testClosingTheWindowMidBlendLeavesNoGhost, .testRealCardsBlendToo, .testOverlayReduceMotionIsAShortFadeOnly.
    /// Guards lessons: #480-#489 (overlay blends).
    func testOverlayCardsBlendAndLeaveNothingBehind() async throws {
        try await motion("StateBlendsSmoke.testOverlayCardFadesAndGrowsInThenOutAndIsDismissedOnce", blends: true) { try await overlayCardFadesAndGrowsInThenOutAndIsDismissedOnce() }
        try await motion("StateBlendsSmoke.testReplacingAndInterruptingOverlaysLeavesNothingBehind", blends: true) { try await replacingAndInterruptingOverlaysLeavesNothingBehind() }
        try await motion("StateBlendsSmoke.testClosingTheWindowMidBlendLeavesNoGhost", blends: true) { try await closingTheWindowMidBlendLeavesNoGhost() }
        try await motion("StateBlendsSmoke.testRealCardsBlendToo", blends: true) { try await realCardsBlendToo() }
        try await motion("StateBlendsSmoke.testOverlayReduceMotionIsAShortFadeOnly", blends: true) { try await overlayReduceMotionIsAShortFadeOnly() }
    }

    /// Merged from: StateBlendsSmoke.testOverlayIsInstantByDefaultUnderTheTestHost, .testCommandBarFadesInAndOutAndTakesNoClicksWhileLeaving,
    /// .testCommandBarIsInstantByDefaultAndReduceMotionFadesOnly, .testPeekGrowsInAndFadesOutOnceWithItsTabClosed,
    /// .testFindBarFadesInAndOutAndReopensCleanly. Guards lessons: #480-#489, #517 (the Peek counter is process-wide).
    func testInstantByDefaultCommandBarPeekAndFindBarBlend() async throws {
        try await motion("StateBlendsSmoke.testOverlayIsInstantByDefaultUnderTheTestHost", blends: true) { try await overlayIsInstantByDefaultUnderTheTestHost() }
        try await motion("StateBlendsSmoke.testCommandBarFadesInAndOutAndTakesNoClicksWhileLeaving", blends: true) { try await commandBarFadesInAndOutAndTakesNoClicksWhileLeaving() }
        try await motion("StateBlendsSmoke.testCommandBarIsInstantByDefaultAndReduceMotionFadesOnly", blends: true) { try await commandBarIsInstantByDefaultAndReduceMotionFadesOnly() }
        try await motion("StateBlendsSmoke.testPeekGrowsInAndFadesOutOnceWithItsTabClosed (#517)", blends: true) { try await peekGrowsInAndFadesOutOnceWithItsTabClosed() }
        try await motion("StateBlendsSmoke.testFindBarFadesInAndOutAndReopensCleanly", blends: true) { try await findBarFadesInAndOutAndReopensCleanly() }
    }

    // MARK: Tab-switch ghost

    /// Merged from: StateBlendsSmoke.testTabSwitchCrossfadesFromTheOldPageWithoutReloading, .testRapidSwitchingNeverPilesUpGhosts,
    /// .testAWakingTabKeepsTheOldPageUpUntilItPaintsButNotLong, .testTabSwitchBlendLandsWhenSomethingElseNeedsThePage,
    /// .testTabSwitchReduceMotionAndInstantDefault. Guards lessons: #480-#489 (tab-switch blend).
    func testTabSwitchGhostCrossfadesLandsAndNeverPilesUp() async throws {
        try await motion("StateBlendsSmoke.testTabSwitchCrossfadesFromTheOldPageWithoutReloading", blends: true) { try await tabSwitchCrossfadesFromTheOldPageWithoutReloading() }
        try await motion("StateBlendsSmoke.testRapidSwitchingNeverPilesUpGhosts", blends: true) { try await rapidSwitchingNeverPilesUpGhosts() }
        try await motion("StateBlendsSmoke.testAWakingTabKeepsTheOldPageUpUntilItPaintsButNotLong", blends: true) { try await aWakingTabKeepsTheOldPageUpUntilItPaintsButNotLong() }
        try await motion("StateBlendsSmoke.testTabSwitchBlendLandsWhenSomethingElseNeedsThePage", blends: true) { try await tabSwitchBlendLandsWhenSomethingElseNeedsThePage() }
        try await motion("StateBlendsSmoke.testTabSwitchReduceMotionAndInstantDefault", blends: true) { try await tabSwitchReduceMotionAndInstantDefault() }
        try await motion("StateBlendsSmoke.testABrandNewTabLandsWithoutAFadeButSwitchingBackBlends", blends: true) { try await aBrandNewTabLandsWithoutAFadeButSwitchingBackBlends() }
        try await motion("a waking tab shows its page as it was", blends: true) { try await aWakingTabShowsItsPageAsItWasUntilItIsBack() }
        try await motion("the page left last stays ready", blends: true) { try await theLastPageStaysReadyUntilItIsInTheWay() }
        try await motion("a kept page is let go when its tab moves on", blends: true) { try await aKeptPageIsLetGoWhenItsTabMovesOn() }
    }

    /// Merged from: AdversarialStateBlends.testAPageThatWasInTheGhostFillsEveryHostAfterwards, .testClosingTheOutgoingTabMidBlendLandsTheBlendAndReleasesItsWebView,
    /// .testUnloadingTheOutgoingTabMidBlendByHibernationAndByMemoryPressureLandsTheBlend, .testTheOutgoingPageCrashingMidBlendDoesNotWedgeAnything,
    /// .testTheOutgoingPageTakenByAnotherHostOrASplitMidBlendLandsTheBlend. Guards lessons: #480-#489 (the outgoing page changes under the ghost).
    func testTheOutgoingPageChangesUnderTheGhost() async throws {
        try await motion("AdversarialStateBlends.testAPageThatWasInTheGhostFillsEveryHostAfterwards", blends: true) { try await aPageThatWasInTheGhostFillsEveryHostAfterwards() }
        try await motion("AdversarialStateBlends.testClosingTheOutgoingTabMidBlendLandsTheBlendAndReleasesItsWebView", blends: true) { try await closingTheOutgoingTabMidBlendLandsTheBlendAndReleasesItsWebView() }
        try await motion("AdversarialStateBlends.testUnloadingTheOutgoingTabMidBlendByHibernationAndByMemoryPressureLandsTheBlend", blends: true) { try await unloadingTheOutgoingTabMidBlendByHibernationAndByMemoryPressureLandsTheBlend() }
        try await motion("AdversarialStateBlends.testTheOutgoingPageCrashingMidBlendDoesNotWedgeAnything", blends: true) { try await theOutgoingPageCrashingMidBlendDoesNotWedgeAnything() }
        try await motion("AdversarialStateBlends.testTheOutgoingPageTakenByAnotherHostOrASplitMidBlendLandsTheBlend", blends: true) { try await theOutgoingPageTakenByAnotherHostOrASplitMidBlendLandsTheBlend() }
    }

    /// Merged from: AdversarialStateBlends.testSpaceSwitchEaselAndWindowCloseMidBlendLeaveNoGhost, .testNothingStaysInTheWindowAfterTheBlendAndOnlyTheGhostJoinsTheSelectedPage,
    /// .testCommandBarTakesTypingAndReturnWhileFadingInAndGivesTheKeyboardBackAtOnce, .testCommandBarOpenTwiceFastEscMidFadeInAndReopenWhileLeaving.
    /// Guards lessons: #480-#489.
    func testGhostLeftoversAndTheCommandBarWhileItFades() async throws {
        try await motion("AdversarialStateBlends.testSpaceSwitchEaselAndWindowCloseMidBlendLeaveNoGhost", blends: true) { try await spaceSwitchEaselAndWindowCloseMidBlendLeaveNoGhost() }
        try await motion("AdversarialStateBlends.testNothingStaysInTheWindowAfterTheBlendAndOnlyTheGhostJoinsTheSelectedPage", blends: true) { try await nothingStaysInTheWindowAfterTheBlendAndOnlyTheGhostJoinsTheSelectedPage() }
        try await motion("AdversarialStateBlends.testCommandBarTakesTypingAndReturnWhileFadingInAndGivesTheKeyboardBackAtOnce", blends: true) { try await commandBarTakesTypingAndReturnWhileFadingInAndGivesTheKeyboardBackAtOnce() }
        try await motion("AdversarialStateBlends.testCommandBarOpenTwiceFastEscMidFadeInAndReopenWhileLeaving", blends: true) { try await commandBarOpenTwiceFastEscMidFadeInAndReopenWhileLeaving() }
    }

    // MARK: Cards: focus, Esc, replacement

    /// Merged from: AdversarialStateBlends.testEveryRealCardPresentsFocusedAndDismissesOnceEvenWithEscMidFadeIn, .testTypingRightAfterOpeningHistoryReachesItsSearchField,
    /// .testACardDismissedBeforeItsDelayedFocusRunsNeverTakesTheKeyboard, .testReplacingAFadingCardAndClickingOutsideNeverHitsTheGhost,
    /// .testTheSpaceColourPreviewStillRevertsOnEscWhileTheCardFades. Guards lessons: #480-#489.
    func testCardsTakeFocusDismissOnceAndNeverHitTheGhost() async throws {
        try await motion("AdversarialStateBlends.testEveryRealCardPresentsFocusedAndDismissesOnceEvenWithEscMidFadeIn", blends: true) { try await everyRealCardPresentsFocusedAndDismissesOnceEvenWithEscMidFadeIn() }
        try await motion("AdversarialStateBlends.testTypingRightAfterOpeningHistoryReachesItsSearchField", blends: true) { try await typingRightAfterOpeningHistoryReachesItsSearchField() }
        try await motion("AdversarialStateBlends.testACardDismissedBeforeItsDelayedFocusRunsNeverTakesTheKeyboard", blends: true) { try await aCardDismissedBeforeItsDelayedFocusRunsNeverTakesTheKeyboard() }
        try await motion("AdversarialStateBlends.testReplacingAFadingCardAndClickingOutsideNeverHitsTheGhost", blends: true) { try await replacingAFadingCardAndClickingOutsideNeverHitsTheGhost() }
        try await motion("AdversarialStateBlends.testTheSpaceColourPreviewStillRevertsOnEscWhileTheCardFades", blends: true) { try await theSpaceColourPreviewStillRevertsOnEscWhileTheCardFades() }
    }

    // MARK: Sidebar rows

    /// Merged from: StateBlendsSmoke.testSidebarRowsSlideAndFadeToTheirNewPlaces, AdversarialStateBlends.testTwentyRapidOpensAndClosesKeepTheModelFramesHittableAndLeaveNothingRunning,
    /// .testASecondChangeSlidesFromWhereTheRowIsDrawnNotWhereItWasGoing, .testAChangeDuringASwipeOffsetStartsNoRowRunAndFoldersAndDragsStayExact,
    /// .testAnAutoArchiveSweepRemovingManyRowsLeavesTheSurvivorsExactAndStill. Guards lessons: #480-#489 (row blends).
    func testSidebarRowsSlideFromWhereTheyAreDrawn() async throws {
        try await motion("StateBlendsSmoke.testSidebarRowsSlideAndFadeToTheirNewPlaces", blends: true) { try await sidebarRowsSlideAndFadeToTheirNewPlaces() }
        try await motion("AdversarialStateBlends.testTwentyRapidOpensAndClosesKeepTheModelFramesHittableAndLeaveNothingRunning", blends: true) { try await twentyRapidOpensAndClosesKeepTheModelFramesHittableAndLeaveNothingRunning() }
        try await motion("AdversarialStateBlends.testASecondChangeSlidesFromWhereTheRowIsDrawnNotWhereItWasGoing", blends: true) { try await aSecondChangeSlidesFromWhereTheRowIsDrawnNotWhereItWasGoing() }
        try await motion("AdversarialStateBlends.testAChangeDuringASwipeOffsetStartsNoRowRunAndFoldersAndDragsStayExact", blends: true) { try await aChangeDuringASwipeOffsetStartsNoRowRunAndFoldersAndDragsStayExact() }
        try await motion("AdversarialStateBlends.testAnAutoArchiveSweepRemovingManyRowsLeavesTheSurvivorsExactAndStill", blends: true) { try await anAutoArchiveSweepRemovingManyRowsLeavesTheSurvivorsExactAndStill() }
    }

    // MARK: Real clock, cost, Reduce Motion

    /// Merged from: StateBlendsSmoke.testARealClockRunLandsByItself, .testTabSwitchCostWithTheBlend (prints the M17-METRIC line),
    /// AdversarialStateBlends.testReduceMotionEveryBlendIsAShortFadeWithNoScaleOrSlide. Guards lessons: #480-#489.
    func testRealClockCostAndReduceMotionForEveryBlend() async throws {
        try await motion("StateBlendsSmoke.testARealClockRunLandsByItself", blends: true) { try await aRealClockRunLandsByItself() }
        try await motion("StateBlendsSmoke.testTabSwitchCostWithTheBlend", blends: true) { try await tabSwitchCostWithTheBlend() }
        try await motion("AdversarialStateBlends.testReduceMotionEveryBlendIsAShortFadeWithNoScaleOrSlide", blends: true) { try await reduceMotionEveryBlendIsAShortFadeWithNoScaleOrSlide() }
    }
}

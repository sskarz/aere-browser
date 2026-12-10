@testable import Aere_Browser
import AppKit
import CoreGraphics
import Foundation
import QuartzCore
import WebKit
import XCTest

/// (Space swipe: M13a, #203-#205, #459-#499 swipe parts, #620-#634, #680-#699 swipe parts) The two-finger swipe between Spaces: the
/// decision model (`SpaceSwipeModel`, Zen / Gecko commit rules) fed with recorded event sequences, the same sequences as real
/// scroll-wheel events through `window.sendEvent` (a `CGEvent` scroll event with the trackpad's fields turned into an `NSEvent`), the
/// tracker's start regions, claims and refusals, the contents following the fingers, the colour blend, rubber band, interruptions
/// and rapid / reversed / lost gestures. Slides, push, wrap, warming and claim cost are in `SpaceSwitchE2ETests`.
/// What can't be driven in-process: the real trackpad's gesture recognition and macOS's own "swipe between pages" setting.
/// Every part is a scenario (a private func in a `+Topic` file) run through `scenario(_:_:)` with the hook set the old class used;
/// the hooks are reset before each scenario and in tearDown.
@MainActor
final class SpaceSwipeE2ETests: AereE2ETestCase {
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

    /// The synthesized scroll events carry what AppKit makes of a trackpad swipe; a swipe over the sidebar moves between Spaces with the bezel following, its momentum is swallowed, the ends wrap; the mid-swipe look in Light and Dark.
    /// Merged from: SpaceSwipeSmokeE2ETests.testSynthesizedTrackpadEventsCarryPhasesDeltasAndLocation; SpaceSwipeSmokeE2ETests.testSwipeOverTheSidebarMovesBetweenSpacesWithTheBezelFollowing; SpaceSwipeSmokeE2ETests.testMidSwipeLookInLightAndDark.
    /// Guards lessons: #190, #191, #203, #470.
    func testSynthesizedEventsSwipeBetweenSpacesAndMidSwipeLook() async throws {
        try await scenario("SpaceSwipeSmokeE2ETests.testSynthesizedTrackpadEventsCarryPhasesDeltasAndLocation", .plain, startsSession: true) { try scenarioSynthesizedTrackpadEventsCarryPhasesDeltasAndLocation() }
        try await scenario("SpaceSwipeSmokeE2ETests.testSwipeOverTheSidebarMovesBetweenSpacesWithTheBezelFollowing", .plain, startsSession: true) { try await scenarioSwipeOverTheSidebarMovesBetweenSpacesWithTheBezelFollowing() }
        try await scenario("SpaceSwipeSmokeE2ETests.testMidSwipeLookInLightAndDark", .plain, startsSession: true) { try await scenarioMidSwipeLookInLightAndDark() }
    }

    /// What is not a Space swipe: vertical scrolls, swipes over the page, a mouse wheel, short slow ones, overlays, incognito's one Space, a diagonal, a drag in the sidebar, the Command Bar; a Space switch mid-swipe, a lost end and rapid swipes; the swipes that must not start.
    /// Merged from: SpaceSwipeSmokeE2ETests.testGesturesThatAreNotSpaceSwipes; AdversarialSidebarLayoutE2ETests.testSwipeRefusalsMidSwipeSwitchLostEndAndRapidSwipes; AdversarialSpaceSwipeE2ETests.testSwipesThatMustNotStart.
    func testGesturesThatMustNotStartASwipe() async throws {
        try await scenario("SpaceSwipeSmokeE2ETests.testGesturesThatAreNotSpaceSwipes", .plain, startsSession: true) { try await scenarioGesturesThatAreNotSpaceSwipes() }
        try await scenario("AdversarialSidebarLayoutE2ETests.testSwipeRefusalsMidSwipeSwitchLostEndAndRapidSwipes", .plain, startsSession: true) { try await scenarioSwipeRefusalsMidSwipeSwitchLostEndAndRapidSwipes() }
        try await scenario("AdversarialSpaceSwipeE2ETests.testSwipesThatMustNotStart", .slideSidebar, startsSession: true) { try await scenarioSwipesThatMustNotStart() }
    }

    /// The contents follow Zen's damped ~1:3 preview curve with the next Space's sidebar beside them; a short swipe commits and the rest animates from the damped position; a slow short drag springs back, a quick flick commits; the commit distance is capped for a wide sidebar.
    /// Merged from: InteractiveSpaceSwipeSmokeE2ETests.testContentsFollowTheFingersOneToOneAndTheNextSpacesSidebarComesInBeside; InteractiveSpaceSwipeSmokeE2ETests.testShortSwipeCommitsAndTheRestAnimatesFromTheFingersPosition; InteractiveSpaceSwipeSmokeE2ETests.testSlowShortDragSpringsBackAndAFastShortFlickCommits; InteractiveSpaceSwipeSmokeE2ETests.testCommitDistanceIsCappedForAWideSidebar.
    func testContentsFollowTheFingersCommitAndSpringBack() async throws {
        try await scenario("InteractiveSpaceSwipeSmokeE2ETests.testContentsFollowTheFingersOneToOneAndTheNextSpacesSidebarComesInBeside", .slide, startsSession: true) { try scenarioContentsFollowTheFingersOneToOneAndTheNextSpacesSidebarComesInBeside() }
        try await scenario("InteractiveSpaceSwipeSmokeE2ETests.testShortSwipeCommitsAndTheRestAnimatesFromTheFingersPosition", .slide, startsSession: true) { try await scenarioShortSwipeCommitsAndTheRestAnimatesFromTheFingersPosition() }
        try await scenario("InteractiveSpaceSwipeSmokeE2ETests.testSlowShortDragSpringsBackAndAFastShortFlickCommits", .slide, startsSession: true) { try await scenarioSlowShortDragSpringsBackAndAFastShortFlickCommits() }
        try await scenario("InteractiveSpaceSwipeSmokeE2ETests.testCommitDistanceIsCappedForAWideSidebar", .slide) { try scenarioCommitDistanceIsCappedForAWideSidebar() }
    }

    /// The colour blend between two Spaces in proportion to the progress, drawn once however far it moves; the rubber band at the ends animates back.
    /// Merged from: InteractiveSpaceSwipeSmokeE2ETests.testColourBlendsBetweenTheTwoSpacesInProportionToTheProgress; InteractiveSpaceSwipeSmokeE2ETests.testTheBlendIsNeverRedrawnWhileItMoves; InteractiveSpaceSwipeSmokeE2ETests.testRubberBandAtTheEndsAnimatesBack.
    func testColourBlendAndRubberBand() async throws {
        try await scenario("InteractiveSpaceSwipeSmokeE2ETests.testColourBlendsBetweenTheTwoSpacesInProportionToTheProgress", .slide, startsSession: true) { try scenarioColourBlendsBetweenTheTwoSpacesInProportionToTheProgress() }
        try await scenario("InteractiveSpaceSwipeSmokeE2ETests.testTheBlendIsNeverRedrawnWhileItMoves", .slide, startsSession: true) { try scenarioTheBlendIsNeverRedrawnWhileItMoves() }
        try await scenario("InteractiveSpaceSwipeSmokeE2ETests.testRubberBandAtTheEndsAnimatesBack", .slide, startsSession: true) { try scenarioRubberBandAtTheEndsAnimatesBack() }
    }

    /// Fingers left = the next Space with natural scrolling on and off, on either side of the window; a start a little off the horizontal still swipes; one Space (and the sidebar on the right) rubber-bands both ways.
    /// Merged from: InteractiveSpaceSwipeSmokeE2ETests.testNaturalAndNonNaturalScrollingAndASidebarOnTheRight; InteractiveSpaceSwipeSmokeE2ETests.testADiagonalStartStillSwipes; AdversarialSpaceSwipeE2ETests.testOnlyOneSpaceAndTheSidebarOnTheRight; AdversarialSidebarLayoutE2ETests.testSwipeFollowsTheFingersWithNaturalScrollingOnOrOffAndOneSpace.
    func testNaturalScrollingDiagonalStartsAndASingleSpace() async throws {
        try await scenario("InteractiveSpaceSwipeSmokeE2ETests.testNaturalAndNonNaturalScrollingAndASidebarOnTheRight", .slide, startsSession: true) { try scenarioNaturalAndNonNaturalScrollingAndASidebarOnTheRight() }
        try await scenario("InteractiveSpaceSwipeSmokeE2ETests.testADiagonalStartStillSwipes", .slide, startsSession: true) { try scenarioADiagonalStartStillSwipes() }
        try await scenario("AdversarialSpaceSwipeE2ETests.testOnlyOneSpaceAndTheSidebarOnTheRight", .slideSidebar, startsSession: true) { try scenarioOnlyOneSpaceAndTheSidebarOnTheRight() }
        try await scenario("AdversarialSidebarLayoutE2ETests.testSwipeFollowsTheFingersWithNaturalScrollingOnOrOffAndOneSpace", .plain, startsSession: true) { try await scenarioSwipeFollowsTheFingersWithNaturalScrollingOnOrOffAndOneSpace() }
    }

    /// A Space-dot click or Command Bar switch slides along the same curve; every interruption leaves nothing behind; Reduce Motion switches at once; a real display link lands by itself; one frame's step is cheap.
    /// Merged from: InteractiveSpaceSwipeSmokeE2ETests.testClickedAndCommandSwitchesSlideAlongTheSameCurveInTheDirectionOfThePosition; InteractiveSpaceSwipeSmokeE2ETests.testInterruptionsLeaveNothingBehind; InteractiveSpaceSwipeSmokeE2ETests.testReduceMotionSwitchesAtOnce; InteractiveSpaceSwipeSmokeE2ETests.testARealDisplayLinkSlideLandsByItself; InteractiveSpaceSwipeSmokeE2ETests.testPerFrameStepIsCheap.
    func testClickedSlidesInterruptionsReduceMotionAndTheRealDisplayLink() async throws {
        try await scenario("InteractiveSpaceSwipeSmokeE2ETests.testClickedAndCommandSwitchesSlideAlongTheSameCurveInTheDirectionOfThePosition", .slide, startsSession: true) { try scenarioClickedAndCommandSwitchesSlideAlongTheSameCurveInTheDirectionOfThePosition() }
        try await scenario("InteractiveSpaceSwipeSmokeE2ETests.testInterruptionsLeaveNothingBehind", .slide, startsSession: true) { try scenarioInterruptionsLeaveNothingBehind() }
        try await scenario("InteractiveSpaceSwipeSmokeE2ETests.testReduceMotionSwitchesAtOnce", .slide, startsSession: true) { try scenarioReduceMotionSwitchesAtOnce() }
        try await scenario("InteractiveSpaceSwipeSmokeE2ETests.testARealDisplayLinkSlideLandsByItself", .slide, startsSession: true) { try await scenarioARealDisplayLinkSlideLandsByItself() }
        try await scenario("InteractiveSpaceSwipeSmokeE2ETests.testPerFrameStepIsCheap", .slide, startsSession: true) { try scenarioPerFrameStepIsCheap() }
    }

    /// The preview of a Space with 100 tabs, folders and favorites (first-event cost, frame cost); it repeats no id, isn't in the accessibility tree and takes no press; it matches the real sidebar after landing for every kind of Space.
    /// Merged from: AdversarialSpaceSwipeE2ETests.testPreviewCostWithAHundredTabsFoldersAndFavorites; AdversarialSpaceSwipeE2ETests.testThePreviewRepeatsNoIdAndCannotBePressed; AdversarialSpaceSwipeE2ETests.testPreviewMatchesTheRealSidebarAfterLandingForEveryKindOfSpace.
    func testPreviewCostIdsAndMatchAfterLanding() async throws {
        try await scenario("AdversarialSpaceSwipeE2ETests.testPreviewCostWithAHundredTabsFoldersAndFavorites", .slideSidebar, startsSession: true) { try scenarioPreviewCostWithAHundredTabsFoldersAndFavorites() }
        try await scenario("AdversarialSpaceSwipeE2ETests.testThePreviewRepeatsNoIdAndCannotBePressed", .slideSidebar, startsSession: true) { try scenarioThePreviewRepeatsNoIdAndCannotBePressed() }
        try await scenario("AdversarialSpaceSwipeE2ETests.testPreviewMatchesTheRealSidebarAfterLandingForEveryKindOfSpace", .slideSidebar, startsSession: true) { try await scenarioPreviewMatchesTheRealSidebarAfterLandingForEveryKindOfSpace() }
    }

    /// A Space added or deleted under a drag, every way a slide can be cut short, dot clicks during a slide, and a swipe over a moving collapse keeping the preview above the sidebar.
    /// Merged from: AdversarialSpaceSwipeE2ETests.testSpacesAddedAndRemovedMidDragLeaveNothingBehind; AdversarialSpaceSwipeE2ETests.testEveryInterruptionLeavesNothingBehind; AdversarialSpaceSwipeE2ETests.testDotsClickedDuringASlideAndCollapseInteractions; AdversarialSpaceSwipeE2ETests.testSwipeOverAMovingCollapseKeepsThePreviewOnTopOfTheSidebar.
    func testSpaceChangesInterruptionsDotsAndACollapseMidSwipe() async throws {
        try await scenario("AdversarialSpaceSwipeE2ETests.testSpacesAddedAndRemovedMidDragLeaveNothingBehind", .slideSidebar, startsSession: true) { try scenarioSpacesAddedAndRemovedMidDragLeaveNothingBehind() }
        try await scenario("AdversarialSpaceSwipeE2ETests.testEveryInterruptionLeavesNothingBehind", .slideSidebar, startsSession: true) { try scenarioEveryInterruptionLeavesNothingBehind() }
        try await scenario("AdversarialSpaceSwipeE2ETests.testDotsClickedDuringASlideAndCollapseInteractions", .slideSidebar, startsSession: true) { try scenarioDotsClickedDuringASlideAndCollapseInteractions() }
        try await scenario("AdversarialSpaceSwipeE2ETests.testSwipeOverAMovingCollapseKeepsThePreviewOnTopOfTheSidebar", .slideSidebar, startsSession: true) { try scenarioSwipeOverAMovingCollapseKeepsThePreviewOnTopOfTheSidebar() }
    }

    /// Landing shows the target's own selection without a reload (also with Peek and Split View); the landed look equals an instant switch; colours at 0, 0.5 and 1 equal the normal look after landing; Reduce Motion still follows the fingers in Light and Dark.
    /// Merged from: AdversarialSpaceSwipeE2ETests.testLandingShowsTheTargetsSelectionWithoutReloadingAnything; AdversarialSpaceSwipeE2ETests.testLandedLookEqualsAnInstantSwitch; AdversarialSpaceSwipeE2ETests.testColourAtZeroHalfAndOneEqualsTheNormalLookAfterLanding; AdversarialSpaceSwipeE2ETests.testReduceMotionStillFollowsTheFingersAndLandsAtOnceInLightAndDark.
    func testLandingSelectionLooksAndReduceMotionFollowing() async throws {
        try await scenario("AdversarialSpaceSwipeE2ETests.testLandingShowsTheTargetsSelectionWithoutReloadingAnything", .slideSidebar, startsSession: true) { try await scenarioLandingShowsTheTargetsSelectionWithoutReloadingAnything() }
        try await scenario("AdversarialSpaceSwipeE2ETests.testLandedLookEqualsAnInstantSwitch", .slideSidebar, startsSession: true) { try scenarioLandedLookEqualsAnInstantSwitch() }
        try await scenario("AdversarialSpaceSwipeE2ETests.testColourAtZeroHalfAndOneEqualsTheNormalLookAfterLanding", .slideSidebar, startsSession: true) { try scenarioColourAtZeroHalfAndOneEqualsTheNormalLookAfterLanding() }
        try await scenario("AdversarialSpaceSwipeE2ETests.testReduceMotionStillFollowsTheFingersAndLandsAtOnceInLightAndDark", .slideSidebar, startsSession: true) { try scenarioReduceMotionStillFollowsTheFingersAndLandsAtOnceInLightAndDark() }
    }

    /// Ten quick swipes, a reversal through zero rebuilding the preview for the other side, momentum with no gesture, a gesture whose end never comes, a cancelled one; swiping one window never touches the other.
    /// Merged from: AdversarialSpaceSwipeE2ETests.testRapidReversedMomentumLostAndCancelledGestures; AdversarialSpaceSwipeE2ETests.testReversalThroughZeroRebuildsThePreviewForTheOtherSide; AdversarialSpaceSwipeE2ETests.testMomentumOnlyLostEndAndCancelledGesturesLeaveNothing; AdversarialSpaceSwipeE2ETests.testSwipingOneWindowDoesNotTouchTheOther.
    /// Guards lessons: #622.
    func testRapidReversedMomentumLostAndCancelledGestures() async throws {
        try await scenario("AdversarialSpaceSwipeE2ETests.testRapidReversedMomentumLostAndCancelledGestures", .slideSidebar, startsSession: true) { try scenarioRapidReversedMomentumLostAndCancelledGestures() }
        try await scenario("AdversarialSpaceSwipeE2ETests.testReversalThroughZeroRebuildsThePreviewForTheOtherSide", .slideSidebar, startsSession: true) { try scenarioReversalThroughZeroRebuildsThePreviewForTheOtherSide() }
        try await scenario("AdversarialSpaceSwipeE2ETests.testMomentumOnlyLostEndAndCancelledGesturesLeaveNothing", .slideSidebar, startsSession: true) { try scenarioMomentumOnlyLostEndAndCancelledGesturesLeaveNothing() }
        try await scenario("AdversarialSpaceSwipeE2ETests.testSwipingOneWindowDoesNotTouchTheOther", .slideSidebar, startsSession: true) { try scenarioSwipingOneWindowDoesNotTouchTheOther() }
    }

    /// The Zen / Gecko commit rule on recorded sequences (pure model): distance, speed, rest before the lift, pulling back at the lift, a cancelled gesture, both directions and the edges.
    /// Merged from: ZenSpaceSwipeE2ETests.testSlowDragsSwitchByDistanceAndShortOnesSpringBack; ZenSpaceSwipeE2ETests.testSpeedHelpsTheDistanceTheWayZenDoes; ZenSpaceSwipeE2ETests.testPausingBeforeTheLiftIsNotAFlick; ZenSpaceSwipeE2ETests.testPullingBackAtLiftOffCancels; ZenSpaceSwipeE2ETests.testACancelledGestureNeverSwitches; ZenSpaceSwipeE2ETests.testBothDirectionsAndTheEdges.
    /// Guards lessons: #623.
    func testModelCommitRules() async throws {
        try await scenario("ZenSpaceSwipeE2ETests.testSlowDragsSwitchByDistanceAndShortOnesSpringBack", .slide) { try scenarioSlowDragsSwitchByDistanceAndShortOnesSpringBack() }
        try await scenario("ZenSpaceSwipeE2ETests.testSpeedHelpsTheDistanceTheWayZenDoes", .slide) { try scenarioSpeedHelpsTheDistanceTheWayZenDoes() }
        try await scenario("ZenSpaceSwipeE2ETests.testPausingBeforeTheLiftIsNotAFlick", .slide) { try scenarioPausingBeforeTheLiftIsNotAFlick() }
        try await scenario("ZenSpaceSwipeE2ETests.testPullingBackAtLiftOffCancels", .slide) { try scenarioPullingBackAtLiftOffCancels() }
        try await scenario("ZenSpaceSwipeE2ETests.testACancelledGestureNeverSwitches", .slide) { try scenarioACancelledGestureNeverSwitches() }
        try await scenario("ZenSpaceSwipeE2ETests.testBothDirectionsAndTheEdges", .slide) { try scenarioBothDirectionsAndTheEdges() }
    }

    /// Model starts: vertical is the list's, a wandering start stays open and becomes a swipe, a 45 degree diagonal is a scroll, the start-noise population (old against new claim rate), the pace table; momentum after a flick is swallowed once and expires, the list's momentum is left alone, a lost end ends without switching.
    /// Merged from: ZenSpaceSwipeE2ETests.testVerticalIsTheListsAndHorizontalIsOurs; ZenSpaceSwipeE2ETests.testAWanderingStartStaysOpenAndBecomesASwipe; ZenSpaceSwipeE2ETests.testADiagonalIsAScrollAfterTheBudget; ZenSpaceSwipeE2ETests.testStartNoisePopulationOldAgainstNewClaimRate; ZenSpaceSwipeE2ETests.testPaceTableOldAgainstNew; ZenSpaceSwipeE2ETests.testMomentumAfterTheFlickIsSwallowedOnceAndExpires; ZenSpaceSwipeE2ETests.testTheListsMomentumIsLeftAlone; ZenSpaceSwipeE2ETests.testALostEndEndsWithoutSwitchingAndTheNextGestureIsFresh.
    /// Guards lessons: #620, #625.
    func testModelStartsClaimsAndMomentum() async throws {
        try await scenario("ZenSpaceSwipeE2ETests.testVerticalIsTheListsAndHorizontalIsOurs", .slide) { try scenarioVerticalIsTheListsAndHorizontalIsOurs() }
        try await scenario("ZenSpaceSwipeE2ETests.testAWanderingStartStaysOpenAndBecomesASwipe", .slide) { try scenarioAWanderingStartStaysOpenAndBecomesASwipe() }
        try await scenario("ZenSpaceSwipeE2ETests.testADiagonalIsAScrollAfterTheBudget", .slide) { try scenarioADiagonalIsAScrollAfterTheBudget() }
        try await scenario("ZenSpaceSwipeE2ETests.testStartNoisePopulationOldAgainstNewClaimRate", .slide) { try scenarioStartNoisePopulationOldAgainstNewClaimRate() }
        try await scenario("ZenSpaceSwipeE2ETests.testPaceTableOldAgainstNew", .slide) { try scenarioPaceTableOldAgainstNew() }
        try await scenario("ZenSpaceSwipeE2ETests.testMomentumAfterTheFlickIsSwallowedOnceAndExpires", .slide) { try scenarioMomentumAfterTheFlickIsSwallowedOnceAndExpires() }
        try await scenario("ZenSpaceSwipeE2ETests.testTheListsMomentumIsLeftAlone", .slide) { try scenarioTheListsMomentumIsLeftAlone() }
        try await scenario("ZenSpaceSwipeE2ETests.testALostEndEndsWithoutSwitchingAndTheNextGestureIsFresh", .slide) { try scenarioALostEndEndsWithoutSwitchingAndTheNextGestureIsFresh() }
    }

    /// The recorded sequences played as real scroll events through the window: a flick and its momentum tail switch once, distance or speed switch and slow ones spring back, where a swipe may start, a wandering start is claimed.
    /// Merged from: ZenSpaceSwipeE2ETests.testARecordedFlickSwitchesOnceAndItsMomentumTailSwitchesNothing; ZenSpaceSwipeE2ETests.testRealEventsSwitchByDistanceOrSpeedAndSpringBack; ZenSpaceSwipeE2ETests.testWhereASwipeMayStart; ZenSpaceSwipeE2ETests.testAWanderingStartIsClaimedThroughTheWindow.
    func testRecordedSequencesAsRealEvents() async throws {
        try await scenario("ZenSpaceSwipeE2ETests.testARecordedFlickSwitchesOnceAndItsMomentumTailSwitchesNothing", .slide, startsSession: true) { try scenarioARecordedFlickSwitchesOnceAndItsMomentumTailSwitchesNothing() }
        try await scenario("ZenSpaceSwipeE2ETests.testRealEventsSwitchByDistanceOrSpeedAndSpringBack", .slide, startsSession: true) { try scenarioRealEventsSwitchByDistanceOrSpeedAndSpringBack() }
        try await scenario("ZenSpaceSwipeE2ETests.testWhereASwipeMayStart", .slide, startsSession: true) { try scenarioWhereASwipeMayStart() }
        try await scenario("ZenSpaceSwipeE2ETests.testAWanderingStartIsClaimedThroughTheWindow", .slide, startsSession: true) { try scenarioAWanderingStartIsClaimedThroughTheWindow() }
    }

    /// The inverted-direction setting still means fingers left is next; the edges wrap and a single Space resists and snaps back; interruptions and back-to-back swipes.
    /// Merged from: ZenSpaceSwipeE2ETests.testInvertedDirectionSettingStillMeansFingersLeftIsNext; ZenSpaceSwipeE2ETests.testEdgesWrapAndASingleSpaceResistsAndSnapsBack; ZenSpaceSwipeE2ETests.testInterruptionsAndBackToBackSwipes.
    /// Guards lessons: #510.
    func testInvertedDirectionEdgesWrapAndBackToBackSwipes() async throws {
        try await scenario("ZenSpaceSwipeE2ETests.testInvertedDirectionSettingStillMeansFingersLeftIsNext", .slide, startsSession: true) { try scenarioInvertedDirectionSettingStillMeansFingersLeftIsNext() }
        try await scenario("ZenSpaceSwipeE2ETests.testEdgesWrapAndASingleSpaceResistsAndSnapsBack", .slide, startsSession: true) { try scenarioEdgesWrapAndASingleSpaceResistsAndSnapsBack() }
        try await scenario("ZenSpaceSwipeE2ETests.testInterruptionsAndBackToBackSwipes", .slide, startsSession: true) { try scenarioInterruptionsAndBackToBackSwipes() }
    }

    /// mayBegin then a zero-delta began still starts a swipe over the sidebar; a swipe starts over every kind of sidebar subview; a scrolled long list and the right-hand sidebar still swipe.
    /// Merged from: AdversarialZenSwipeQAE2ETests.testMayBeginThenAZeroDeltaBeganStillStartsASwipeOverTheSidebar; AdversarialZenSwipeQAE2ETests.testASwipeStartsOverEveryKindOfSidebarSubview; AdversarialZenSwipeQAE2ETests.testAScrolledLongListAndTheRightHandSidebarStillSwipe.
    /// Guards lessons: #626, #627.
    func testSwipesStartOverEverySidebarSubviewAndAScrolledList() async throws {
        try await scenario("AdversarialZenSwipeQAE2ETests.testMayBeginThenAZeroDeltaBeganStillStartsASwipeOverTheSidebar", .slideSidebar, startsSession: true) { try scenarioMayBeginThenAZeroDeltaBeganStillStartsASwipeOverTheSidebar() }
        try await scenario("AdversarialZenSwipeQAE2ETests.testASwipeStartsOverEveryKindOfSidebarSubview", .slideSidebar, startsSession: true) { try scenarioASwipeStartsOverEveryKindOfSidebarSubview() }
        try await scenario("AdversarialZenSwipeQAE2ETests.testAScrolledLongListAndTheRightHandSidebarStillSwipe", .slideSidebar, startsSession: true) { try scenarioAScrolledLongListAndTheRightHandSidebarStillSwipe() }
    }

    /// A swipe on the floating sidebar keeps it revealed; a new swipe over a settling slide lands it and starts from rest; the claim event's cost with 30 pinned tabs (metric).
    /// Merged from: AdversarialZenSwipeQAE2ETests.testSwipeOnTheFloatingSidebarKeepsItRevealed; AdversarialZenSwipeQAE2ETests.testANewSwipeOverASettlingSlideLandsItAndStartsFromRest; AdversarialZenSwipeQAE2ETests.testMetricClaimEventCostWithThirtyPinnedTabs.
    /// Guards lessons: #627, #629, #630.
    func testFloatingSidebarSettlingSlideAndClaimCostWithPinnedTabs() async throws {
        try await scenario("AdversarialZenSwipeQAE2ETests.testSwipeOnTheFloatingSidebarKeepsItRevealed", .slideSidebar, startsSession: true) { try scenarioSwipeOnTheFloatingSidebarKeepsItRevealed() }
        try await scenario("AdversarialZenSwipeQAE2ETests.testANewSwipeOverASettlingSlideLandsItAndStartsFromRest", .slideSidebar, startsSession: true) { try scenarioANewSwipeOverASettlingSlideLandsItAndStartsFromRest() }
        try await scenario("AdversarialZenSwipeQAE2ETests.testMetricClaimEventCostWithThirtyPinnedTabs", .slideSidebar, startsSession: true) { try await scenarioMetricClaimEventCostWithThirtyPinnedTabs() }
    }

    /// A swipe starts on the outer edge on all four sides, in the sidebar and in the header, in every layout; an edge swipe swallows its momentum and switches once.
    /// Merged from: SpaceSwipeStartRegionsE2ETests.testASwipeStartsOnTheOuterEdgeOnAllFourSidesInEveryLayout; SpaceSwipeStartRegionsE2ETests.testASwipeStartsInTheSidebarAndTheHeaderInEveryLayout; SpaceSwipeStartRegionsE2ETests.testAnEdgeSwipeSwallowsItsMomentumAndSwitchesOnce.
    func testStartRegionsOuterEdgeSidebarHeaderAndMomentum() async throws {
        try await scenario("SpaceSwipeStartRegionsE2ETests.testASwipeStartsOnTheOuterEdgeOnAllFourSidesInEveryLayout", .slideSidebar, startsSession: true) { try scenarioASwipeStartsOnTheOuterEdgeOnAllFourSidesInEveryLayout() }
        try await scenario("SpaceSwipeStartRegionsE2ETests.testASwipeStartsInTheSidebarAndTheHeaderInEveryLayout", .slideSidebar, startsSession: true) { try scenarioASwipeStartsInTheSidebarAndTheHeaderInEveryLayout() }
        try await scenario("SpaceSwipeStartRegionsE2ETests.testAnEdgeSwipeSwallowsItsMomentumAndSwitchesOnce", .slideSidebar, startsSession: true) { try scenarioAnEdgeSwipeSwallowsItsMomentumAndSwitchesOnce() }
    }

    /// Over a web page the gesture is the web view's; over a page with history it isn't the back gesture; Split panes, Easels and Notes keep their gestures; no swipe under a Peek or an overlay card.
    /// Merged from: SpaceSwipeStartRegionsE2ETests.testOverAWebPageTheGestureIsTheWebViewsNotTheSwipes; SpaceSwipeStartRegionsE2ETests.testOverAPageWithHistoryTheSwipeDoesNotTakeTheBackGesture; SpaceSwipeStartRegionsE2ETests.testSplitPanesEaselsAndNotesKeepTheirGestures; SpaceSwipeStartRegionsE2ETests.testNoSwipeUnderAPeekOrAnOverlayCard.
    func testOverThePageSplitPanesEaselsNotesAndOverlaysKeepTheirGestures() async throws {
        try await scenario("SpaceSwipeStartRegionsE2ETests.testOverAWebPageTheGestureIsTheWebViewsNotTheSwipes", .slideSidebar, startsSession: true) { try await scenarioOverAWebPageTheGestureIsTheWebViewsNotTheSwipes() }
        try await scenario("SpaceSwipeStartRegionsE2ETests.testOverAPageWithHistoryTheSwipeDoesNotTakeTheBackGesture", .slideSidebar, startsSession: true) { try await scenarioOverAPageWithHistoryTheSwipeDoesNotTakeTheBackGesture() }
        try await scenario("SpaceSwipeStartRegionsE2ETests.testSplitPanesEaselsAndNotesKeepTheirGestures", .slideSidebar, startsSession: true) { try await scenarioSplitPanesEaselsAndNotesKeepTheirGestures() }
        try await scenario("SpaceSwipeStartRegionsE2ETests.testNoSwipeUnderAPeekOrAnOverlayCard", .slideSidebar, startsSession: true) { try await scenarioNoSwipeUnderAPeekOrAnOverlayCard() }
    }

    /// A gesture keeps the owner it began with; the floating sidebar neither fights nor outlasts a swipe; an edge swipe uses the prepared stock whether the sidebar is hidden or revealed; a stock built for the hidden sidebar is realigned to the revealed one.
    /// Merged from: SpaceSwipeStartRegionsE2ETests.testAGestureKeepsTheOwnerItBeganWith; SpaceSwipeStartRegionsE2ETests.testTheFloatingSidebarNeitherFightsNorOutlastsASwipe; SpaceSwipeStartRegionsE2ETests.testAnEdgeSwipeUsesThePreparedStockWhetherTheSidebarIsHiddenOrRevealed; SpaceSwipeStartRegionsE2ETests.testAStockBuiltForTheHiddenSidebarIsRealignedToTheRevealedOne.
    func testGestureOwnerFloatingSidebarAndTheEdgeStock() async throws {
        try await scenario("SpaceSwipeStartRegionsE2ETests.testAGestureKeepsTheOwnerItBeganWith", .slideSidebar, startsSession: true) { try await scenarioAGestureKeepsTheOwnerItBeganWith() }
        try await scenario("SpaceSwipeStartRegionsE2ETests.testTheFloatingSidebarNeitherFightsNorOutlastsASwipe", .slideSidebar, startsSession: true) { try await scenarioTheFloatingSidebarNeitherFightsNorOutlastsASwipe() }
        try await scenario("SpaceSwipeStartRegionsE2ETests.testAnEdgeSwipeUsesThePreparedStockWhetherTheSidebarIsHiddenOrRevealed", .slideSidebar, startsSession: true) { try await scenarioAnEdgeSwipeUsesThePreparedStockWhetherTheSidebarIsHiddenOrRevealed() }
        try await scenario("SpaceSwipeStartRegionsE2ETests.testAStockBuiltForTheHiddenSidebarIsRealignedToTheRevealedOne", .slideSidebar, startsSession: true) { try scenarioAStockBuiltForTheHiddenSidebarIsRealignedToTheRevealedOne() }
    }

    /// Zen parity Stream 1: scroll-aware recognition, stationary/ended-gap velocity/haptic physics, non-phased mouse
    /// wheel & Ctrl+vertical wheel with 200 ms cooldown, stale press / undecided floating / missing-began recovery.
    func testZenScrollAwarePhysicsWheelAndRecovery() async throws {
        try await scenario("ZenStream1.scrollAwareRecognitionNonScrollableAndScrollable", .slideSidebar, startsSession: true) { try scenarioScrollAwareRecognitionNonScrollableAndScrollable() }
        try await scenario("ZenStream1.stationaryEndedGapVelocityAndThresholdHaptic", .slideSidebar, startsSession: true) { try scenarioStationaryEndedGapVelocityAndThresholdHaptic() }
        try await scenario("ZenStream1.nonPhasedMouseWheelAndCtrlVerticalWheel", .slideSidebar, startsSession: true) { try scenarioNonPhasedMouseWheelAndCtrlVerticalWheel() }
        try await scenario("ZenStream1.lockoutRecoveryAndLogging", .slideSidebar, startsSession: true) { try await scenarioLockoutRecoveryAndLogging() }
    }

    /// Zen parity Stream 2: damped ~1:3 drag preview on sidebar and page card, fixed 250 ms commit settle animation,
    /// smooth spring-back on cancel, Reduce Motion instant landing, and single-crossing trackpad haptic tick.
    func testZenMotionPreviewAndHaptic() async throws {
        try await scenario("ZenStream2.dampedPreviewCurveAndCardLockstep", .slideWarming, startsSession: true) { try scenarioDampedPreviewCurveAndCardLockstep() }
        try await scenario("ZenStream2.fixed250msCommitAndCancelSpringBack", .slideWarming, startsSession: true) { try scenarioFixed250msCommitAndCancelSpringBack() }
        try await scenario("ZenStream2.realDragHapticThresholdCrossingOncePerCrossing", .slideWarming, startsSession: true) { try scenarioRealDragHapticThresholdCrossingOncePerCrossing() }
    }

    /// Adversarial QA for Zen parity Stream 1: missing-.began page hijack, scrollable boundary/clamping & non-scrollable
    /// regions, .stationary & lift-off gap/rollback/haptic physics, non-phased wheel regions/cooldown/gates, and
    /// stale press/drag lockouts + floating sidebar .undecided hold.
    func testZenParityQA() async throws {
        try await scenario("ZenParityQA.missingBeganPageOriginatedGestureNeverHijacks", .slideSidebar, startsSession: true) { try scenarioMissingBeganPageOriginatedGestureNeverHijacks() }
        try await scenario("ZenParityQA.scrollableListBoundariesAndClamping", .slideSidebar, startsSession: true) { try scenarioScrollableListBoundariesAndClamping() }
        try await scenario("ZenParityQA.physicsStationaryGapRollbackAndHaptic", .slideSidebar, startsSession: true) { try scenarioPhysicsStationaryGapRollbackAndHaptic() }
        try await scenario("ZenParityQA.nonPhasedMouseWheelAdversarial", .slideSidebar, startsSession: true) { try scenarioNonPhasedMouseWheelAdversarial() }
        try await scenario("ZenParityQA.lockoutsAndFloatingUndecidedHold", .slideSidebar, startsSession: true) { try await scenarioLockoutsAndFloatingUndecidedHold() }
    }

    /// Adversarial QA for Zen parity Stream 2: damped ~1:3 curve numeric/width boundaries, multi-reversal through zero,
    /// zero root layout passes, fixed 250 ms commit + cancel spring-back, mid-flight interruptions, Reduce Motion
    /// instant commit & cancel, and multi-crossing / claiming-event / single-Space haptic verification.
    func testZenMotionAndPreviewQA() async throws {
        try await scenario("ZenMotionQA.dampedPreviewBoundariesMultiReversalAndLayoutPasses", .slideWarming, startsSession: true) { try await scenarioDampedPreviewBoundariesMultiReversalAndLayoutPasses() }
        try await scenario("ZenMotionQA.fixed250msCommitCancelAndMidFlightInterruptions", .slideWarming, startsSession: true) { try await scenarioFixed250msCommitCancelAndMidFlightInterruptions() }
        try await scenario("ZenMotionQA.reduceMotionCommitAndCancelAreInstant", .slideWarming, startsSession: true) { try scenarioReduceMotionCommitAndCancelAreInstant() }
        try await scenario("ZenMotionQA.hapticThresholdCrossingsOppositeAndSingleSpace", .slideWarming, startsSession: true) { try scenarioHapticThresholdCrossingsOppositeAndSingleSpace() }
    }
}

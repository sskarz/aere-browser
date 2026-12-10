@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// The Space colour picker (dot pad, harmonies, presets, hex, eyedropper, tints, persistence) and what a Space's look
/// paints in the window: after a switch every layer (outer edge, sidebar, bezel ring, gaps, start page) shows the
/// CURRENT Space and nothing of the other one, with the real 0.2 s crossfade (`SpaceColorTransition.animatesUnderTests`).
///
/// One class for the former SpaceColorSmoke, SpaceColorExtrasSmoke and SpaceColorSwitchSmoke classes. Each old test body
/// is a part (a function named after the old test, in the `+Picker`, `+Extras`, `+Switch` files) run inside a `scenario(…)`.
@MainActor
final class SpaceColorE2ETests: AereE2ETestCase {
    override func tearDownWithError() throws {
        resetColourHooks()
        try super.tearDownWithError()
    }

    func resetColourHooks() {
        SpaceColorPickerCard.colorSamplerHook = nil
        SpaceColorTransition.animatesUnderTests = false
    }

    /// One part of a merged test, on a fresh session with the colour hooks reset.
    func colourPart(_ name: String, _ body: () async throws -> Void) async throws {
        try await scenario(name) {
            resetColourHooks()
            relaunchSession(storageID: nil)
            defer { resetColourHooks() }
            try await body()
        }
    }

    /// Merged from: SpaceColorSmoke.testDotPadHarmoniesPreviewLiveAndPersist, .testPresetPagesEscapeRemoveAllEditorAndCommand, .testTintsHarmoniesPresetsAndStorage,
    /// AdversarialM15aE2ETests.testHexFieldAndEyedropperAgainstHostileValues.
    /// Guards lessons: #108 (tint contrast), #109 and #110 (the preview is cleared on dismissal; the picker is first responder so Esc reverts),
    /// #314 (NaN components read as 0), #315 (hex field takes ASCII hex only).
    func testPickerPadPresetsEscapeAndTints() async throws {
        try await colourPart("SpaceColorSmoke.testDotPadHarmoniesPreviewLiveAndPersist (#109 #110)") { try await dotPadHarmoniesPreviewLiveAndPersist() }
        try await colourPart("SpaceColorSmoke.testPresetPagesEscapeRemoveAllEditorAndCommand (#109 #110)") { try await presetPagesEscapeRemoveAllEditorAndCommand() }
        try await colourPart("SpaceColorSmoke.testTintsHarmoniesPresetsAndStorage (#108)") { try tintsHarmoniesPresetsAndStorage() }
        try await scenario("AdversarialM15aE2ETests.testHexFieldAndEyedropperAgainstHostileValues (#314 #315)") {
            resetColourHooks()
            defer { resetColourHooks() }
            try await hexFieldAndEyedropperAgainstHostileValues() // relaunches its own Light session
        }
    }

    /// Merged from: SpaceColorExtrasSmoke.testHexFieldAndEyedropperSetTheMainColour, .testSpaceSwitchesAndAppliedColoursCrossfadeAtMostThirtyFramesASecond,
    /// SpaceColorSwitchSmoke.testTwoWindowsEachPaintTheirOwnSpaceAndPickerPreviewThenEscReturns, .testPersistedCustomSpaceShownAtLaunchPaintsItsOwnLook,
    /// .testStartPagePaperReachesTheCardEdges. Guards lessons: #123 (hex field and eyedropper), #420 (the start page's paper reaches the card edges).
    func testHexEyedropperCrossfadeTwoWindowsPersistenceAndStartPage() async throws {
        try await colourPart("SpaceColorExtrasSmoke.testHexFieldAndEyedropperSetTheMainColour (#123)") { try await hexFieldAndEyedropperSetTheMainColour() }
        try await colourPart("SpaceColorExtrasSmoke.testSpaceSwitchesAndAppliedColoursCrossfadeAtMostThirtyFramesASecond") { try await spaceSwitchesAndAppliedColoursCrossfadeAtMostThirtyFramesASecond() }
        try await colourPart("SpaceColorSwitchSmoke.testTwoWindowsEachPaintTheirOwnSpaceAndPickerPreviewThenEscReturns") { try await twoWindowsEachPaintTheirOwnSpaceAndPickerPreviewThenEscReturns() }
        try await colourPart("SpaceColorSwitchSmoke.testPersistedCustomSpaceShownAtLaunchPaintsItsOwnLook") { try await persistedCustomSpaceShownAtLaunchPaintsItsOwnLook() }
        try await colourPart("SpaceColorSwitchSmoke.testStartPagePaperReachesTheCardEdges (#420)") { try await startPagePaperReachesTheCardEdges() }
    }

    /// Merged from: SpaceColorSwitchSmoke.testPresetThenCustomSwitchesPaintEveryLayerWithTheCurrentSpace, .testCustomColourModesAutoAndDark,
    /// .testPresetToPresetAndCustomToCustom, AdversarialM15aE2ETests.testFadesInterruptedByASwitchOrAClosedWindowLeaveNoTimer.
    /// Guards lessons: #422 (every layer shows the current Space's look after a switch), #309 (an interrupted fade leaves no timer).
    func testSwitchesPaintEveryLayerWithTheCurrentSpaceLook() async throws {
        try await colourPart("SpaceColorSwitchSmoke.testPresetThenCustomSwitchesPaintEveryLayerWithTheCurrentSpace (#422)") { try await presetThenCustomSwitchesPaintEveryLayerWithTheCurrentSpace() }
        try await colourPart("SpaceColorSwitchSmoke.testCustomColourModesAutoAndDark (#422)") { try await customColourModesAutoAndDark() }
        try await colourPart("SpaceColorSwitchSmoke.testPresetToPresetAndCustomToCustom (#422)") { try await presetToPresetAndCustomToCustom() }
        try await scenario("AdversarialM15aE2ETests.testFadesInterruptedByASwitchOrAClosedWindowLeaveNoTimer (#309)") {
            resetColourHooks()
            defer { resetColourHooks() }
            try await fadesInterruptedByASwitchOrAClosedWindowLeaveNoTimer() // relaunches its own Light session
        }
    }

    /// Merged from: SpaceColorSwitchSmoke.testBezelRingRepaintsOnEverySpaceSwitchAndAppearanceChange, .testRapidSwitchesAndDotClicksSettleOnTheCurrentSpace,
    /// .testCollapsedAndRightSidebarSwitchesPaintTheCurrentSpaceAtTheOuterEdge. Guards lessons: #422 (the bezel ring never repainted on a Space switch).
    func testBezelRingRapidSwitchesAndCollapsedOrRightSidebar() async throws {
        try await colourPart("SpaceColorSwitchSmoke.testBezelRingRepaintsOnEverySpaceSwitchAndAppearanceChange (#422)") { try await bezelRingRepaintsOnEverySpaceSwitchAndAppearanceChange() }
        try await colourPart("SpaceColorSwitchSmoke.testRapidSwitchesAndDotClicksSettleOnTheCurrentSpace (#422)") { try await rapidSwitchesAndDotClicksSettleOnTheCurrentSpace() }
        try await colourPart("SpaceColorSwitchSmoke.testCollapsedAndRightSidebarSwitchesPaintTheCurrentSpaceAtTheOuterEdge (#422)") { try await collapsedAndRightSidebarSwitchesPaintTheCurrentSpaceAtTheOuterEdge() }
    }
}

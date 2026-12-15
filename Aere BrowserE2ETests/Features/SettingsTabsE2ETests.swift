@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// Settings in six / seven tabs (General, Appearance, Browsing, Privacy, Shortcuts, Site Search, AI): every old
/// `aere.settings.*` id on exactly one tab, an animated window resize + crossfade between tabs (instant under Reduce
/// Motion), the remembered tab, and every control still writing the same defaults keys.
///
/// One class for the former SettingsTabsSmoke and AdversarialSettingsTabs classes. Each old test body is a part
/// (functions named after the old tests, in the `+Smoke` / `+Adversarial` files) run inside a `scenario(…)` on a fresh session.
@MainActor
final class SettingsTabsE2ETests: AereE2ETestCase {
    override func tearDownWithError() throws {
        resetSettingsHooks()
        try super.tearDownWithError()
    }

    /// The transition for parts that must catch the window between two sizes. The curve starts fast, so of a 0.5 s switch
    /// only the first ~0.2 s has an in-between size; a machine busy that long (several suites at once) jumped past it and
    /// the part failed although the animation ran.
    static let watchedTransition: TimeInterval = 3

    func resetSettingsHooks() {
        AereSettingsTabsView.transitionDuration = nil
        AereAppController.shared.settingsController?.window?.orderOut(nil)
    }

    /// One part of a merged test: fresh session, the transition hook reset, the Settings window hidden.
    func settingsPart(_ name: String, _ body: () async throws -> Void) async throws {
        try await scenario(name) {
            resetSettingsHooks()
            relaunchSession(storageID: nil)
            defer { resetSettingsHooks() }
            try await body()
        }
    }

    /// Merged from: SettingsTabsSmoke.testEveryTabHasItsIdPageAndSelectedValue, .testEveryExistingSettingIsOnExactlyOneTab, .testUnknownStoredTabOpensGeneral,
    /// .testSelectedTabSurvivesReopeningAndRelaunch, AdversarialSettingsTabs.testGarbageStoredTabsOpenGeneralWithoutCrashing. Guards lessons: #490 (every old settings id on exactly one tab).
    func testTabsExistOnceAreRememberedAndGarbageOpensGeneral() async throws {
        try await settingsPart("SettingsTabsSmoke.testEveryTabHasItsIdPageAndSelectedValue") { try await everyTabHasItsIdPageAndSelectedValue() }
        try await settingsPart("SettingsTabsSmoke.testEveryExistingSettingIsOnExactlyOneTab") { try await everyExistingSettingIsOnExactlyOneTab() }
        try await settingsPart("SettingsTabsSmoke.testUnknownStoredTabOpensGeneral") { try await unknownStoredTabOpensGeneral() }
        try await settingsPart("SettingsTabsSmoke.testSelectedTabSurvivesReopeningAndRelaunch") { try await selectedTabSurvivesReopeningAndRelaunch() }
        try await settingsPart("AdversarialSettingsTabs.testGarbageStoredTabsOpenGeneralWithoutCrashing") { try await garbageStoredTabsOpenGeneralWithoutCrashing() }
    }

    /// Merged from: SettingsTabsSmoke.testSwitchingTabsResizesTheWindowKeepingTheTopLeft, .testAnimatedSwitchPassesThroughInBetweenSizes,
    /// .testReduceMotionSwitchesInstantlyEvenWithALongHook, AdversarialSettingsTabs.testAnimatedSwitchOnTheRealWindowPassesThroughInBetweenSizesAndStaysPut,
    /// .testReduceMotionToggledOnAppearanceMakesTheNextSwitchInstant. Guards lessons: none numbered.
    func testSwitchingResizesTheWindowAnimatedOrInstantUnderReduceMotion() async throws {
        try await settingsPart("SettingsTabsSmoke.testSwitchingTabsResizesTheWindowKeepingTheTopLeft") { try await switchingTabsResizesTheWindowKeepingTheTopLeft() }
        try await settingsPart("SettingsTabsSmoke.testAnimatedSwitchPassesThroughInBetweenSizes") { try await animatedSwitchPassesThroughInBetweenSizes() }
        try await settingsPart("SettingsTabsSmoke.testReduceMotionSwitchesInstantlyEvenWithALongHook") { try await reduceMotionSwitchesInstantlyEvenWithALongHook() }
        try await settingsPart("AdversarialSettingsTabs.testAnimatedSwitchOnTheRealWindowPassesThroughInBetweenSizesAndStaysPut") { try await animatedSwitchOnTheRealWindowPassesThroughInBetweenSizesAndStaysPut() }
        try await settingsPart("AdversarialSettingsTabs.testReduceMotionToggledOnAppearanceMakesTheNextSwitchInstant") { try await reduceMotionToggledOnAppearanceMakesTheNextSwitchInstant() }
    }

    /// Merged from: AdversarialSettingsTabs.testRealSettingsWindowIsAppKitOwnedAndFollowsEveryTab, .testSixTabsPressedWithinOneAnimationAndBackMidAnimation,
    /// .testClosingTheWindowMidAnimationThenReopening, .testReopeningFollowsATabStoredMeanwhile, .testWindowMadeSmallerBeforeSwitchingStillEndsAtTheTabsSize.
    /// Guards lessons: #498 (a replaced animation's stale completion must not end the newer switch).
    func testTheRealSettingsWindowSurvivesRapidSwitchingClosingAndResizing() async throws {
        try await settingsPart("AdversarialSettingsTabs.testRealSettingsWindowIsAppKitOwnedAndFollowsEveryTab") { try await realSettingsWindowIsAppKitOwnedAndFollowsEveryTab() }
        try await settingsPart("AdversarialSettingsTabs.testSixTabsPressedWithinOneAnimationAndBackMidAnimation") { try await sixTabsPressedWithinOneAnimationAndBackMidAnimation() }
        try await settingsPart("AdversarialSettingsTabs.testClosingTheWindowMidAnimationThenReopening") { try await closingTheWindowMidAnimationThenReopening() }
        try await settingsPart("AdversarialSettingsTabs.testReopeningFollowsATabStoredMeanwhile") { try await reopeningFollowsATabStoredMeanwhile() }
        try await settingsPart("AdversarialSettingsTabs.testWindowMadeSmallerBeforeSwitchingStillEndsAtTheTabsSize") { try await windowMadeSmallerBeforeSwitchingStillEndsAtTheTabsSize() }
    }

    /// Merged from: SettingsTabsSmoke.testToggleOnAnotherTabPersistsAndBehavesAsBefore, .testResetSidebarWidthButtonOnAppearance,
    /// AdversarialSettingsTabs.testEveryToggleOnEveryTabWritesTheSameKeysAsTheOnePagePane, .testEveryToggleSurvivesARelaunchOnItsOwnTab,
    /// .testSearchEngineAndGeneralControlsWork. Guards lessons: none numbered.
    func testEveryControlWritesItsKeyAndSurvivesARelaunch() async throws {
        try await settingsPart("SettingsTabsSmoke.testToggleOnAnotherTabPersistsAndBehavesAsBefore") { try await toggleOnAnotherTabPersistsAndBehavesAsBefore() }
        try await settingsPart("SettingsTabsSmoke.testResetSidebarWidthButtonOnAppearance") { try await resetSidebarWidthButtonOnAppearance() }
        try await settingsPart("AdversarialSettingsTabs.testEveryToggleOnEveryTabWritesTheSameKeysAsTheOnePagePane") { try await everyToggleOnEveryTabWritesTheSameKeysAsTheOnePagePane() }
        try await settingsPart("AdversarialSettingsTabs.testEveryToggleSurvivesARelaunchOnItsOwnTab") { try await everyToggleSurvivesARelaunchOnItsOwnTab() }
        try await settingsPart("AdversarialSettingsTabs.testSearchEngineAndGeneralControlsWork") { try await searchEngineAndGeneralControlsWork() }
    }

    /// Merged from: SettingsTabsSmoke.testEveryTabFitsInLightAndDarkAndSnapshots, AdversarialSettingsTabs.testRealWindowEveryTabInLightAndDarkHasNoClippingOrOverlap,
    /// .testAccessibilityPressAndRadioValuesOnEveryTab, .testKeyboardSpaceOnAFocusedTabSelectsIt, .testSettingsOverAnOpenCardAndReplayAndImportStillWork.
    /// Guards lessons: #499 (a radio-role tab button presses and answers the Space key).
    func testEveryTabFitsAndIsAccessibleAndWorksOverACard() async throws {
        try await settingsPart("SettingsTabsSmoke.testEveryTabFitsInLightAndDarkAndSnapshots") { try await everyTabFitsInLightAndDarkAndSnapshots() }
        try await settingsPart("AdversarialSettingsTabs.testRealWindowEveryTabInLightAndDarkHasNoClippingOrOverlap") { try await realWindowEveryTabInLightAndDarkHasNoClippingOrOverlap() }
        try await settingsPart("AdversarialSettingsTabs.testAccessibilityPressAndRadioValuesOnEveryTab") { try await accessibilityPressAndRadioValuesOnEveryTab() }
        try await settingsPart("AdversarialSettingsTabs.testKeyboardSpaceOnAFocusedTabSelectsIt") { try await keyboardSpaceOnAFocusedTabSelectsIt() }
        try await settingsPart("AdversarialSettingsTabs.testSettingsOverAnOpenCardAndReplayAndImportStillWork") { try await settingsOverAnOpenCardAndReplayAndImportStillWork() }
    }
}

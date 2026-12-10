@testable import Aere_Browser
import AppKit
import CoreFoundation
import CoreGraphics
import Foundation
import QuartzCore
import SwiftUI
import WebKit
import XCTest

/// (M13a, UI fixes) Sidebar layout: a pinned tab's way home, the collapsed / floating sidebar, the sidebar on the right, and the resizable sidebar width.
/// Smoke, adversarial and resize rounds of the old SidebarLayout / SidebarResizeCollapse classes live here as scenarios (extension files);
/// the tests below chain them. Real input throughout (NSEvents through the window).
@MainActor
final class SidebarLayoutE2ETests: AereE2ETestCase {
    override func tearDownWithError() throws {
        AereSettings.shared.setSidebarOnRight(false)
        try super.tearDownWithError()
    }

    func resetHooks(plain: Bool = false) {}


    /// Pinned tab home URL: the "/" marker, Back to Pinned URL, Set Pinned URL, redirects, non-web pages, History API, pending loads, hibernation, folders, favorites, Split View and drags. Lessons: #166, #197, #459.
    /// Merged from: SidebarLayoutSmokeE2ETests.testPinnedTabShowsSlashWhenAwayAndGoesHomeInTheSameTab; SidebarLayoutSmokeE2ETests.testRedirectFromThePinnedURLIsStillHome; AdversarialSidebarLayoutE2ETests.testPinnedHomeOnNonWebPagesHistoryAPIAndPendingLoads; AdversarialSidebarLayoutE2ETests.testPinnedHomeAcrossHibernationFoldersFavoritesSplitAndDrags.
    func testPinnedHomeMarkerRedirectsNonWebPagesAndHibernation() async throws {
        resetHooks()
        try await scenario("SidebarLayoutSmokeE2ETests.testPinnedTabShowsSlashWhenAwayAndGoesHomeInTheSameTab (#166)") { try await scenarioPinnedTabShowsSlashWhenAwayAndGoesHomeInTheSameTab() }
        resetHooks()
        try await scenario("SidebarLayoutSmokeE2ETests.testRedirectFromThePinnedURLIsStillHome") { try await scenarioRedirectFromThePinnedURLIsStillHome() }
        resetHooks()
        try await scenario("AdversarialSidebarLayoutE2ETests.testPinnedHomeOnNonWebPagesHistoryAPIAndPendingLoads") { try await scenarioPinnedHomeOnNonWebPagesHistoryAPIAndPendingLoads() }
        resetHooks()
        try await scenario("AdversarialSidebarLayoutE2ETests.testPinnedHomeAcrossHibernationFoldersFavoritesSplitAndDrags") { try await scenarioPinnedHomeAcrossHibernationFoldersFavoritesSplitAndDrags() }
    }

    /// The collapsed (Arc-style) sidebar: card fills the window, edge reveal and hold rules, old compact mode migration, Reduce Motion, outer-edge window drag and double click.
    /// Merged from: SidebarLayoutSmokeE2ETests.testCollapsedSidebarRevealsAtTheEdgeHoldsForOverlaysAndMigratesOldCompactMode; SidebarLayoutSmokeE2ETests.testCollapsedSidebarUnderReduceMotionDoesNotSlide; SidebarResizeCollapseSmokeE2ETests.testCollapsedSidebarFillsTheWindowAndFloatsBackAtTheEdge; SidebarResizeCollapseSmokeE2ETests.testTheOuterEdgeDragsTheWindowAndDoubleClickFollowsTheSystemSetting.
    func testCollapsedSidebarFillsTheWindowRevealsAtTheEdgeAndDragsTheWindow() async throws {
        resetHooks()
        try await scenario("SidebarLayoutSmokeE2ETests.testCollapsedSidebarRevealsAtTheEdgeHoldsForOverlaysAndMigratesOldCompactMode") { try await scenarioCollapsedSidebarRevealsAtTheEdgeHoldsForOverlaysAndMigratesOldCompactMode() }
        resetHooks()
        try await scenario("SidebarLayoutSmokeE2ETests.testCollapsedSidebarUnderReduceMotionDoesNotSlide") { try await scenarioCollapsedSidebarUnderReduceMotionDoesNotSlide() }
        resetHooks()
        try await scenario("SidebarResizeCollapseSmokeE2ETests.testCollapsedSidebarFillsTheWindowAndFloatsBackAtTheEdge") { try await scenarioCollapsedSidebarFillsTheWindowAndFloatsBackAtTheEdge() }
        resetHooks()
        try await scenario("SidebarResizeCollapseSmokeE2ETests.testTheOuterEdgeDragsTheWindowAndDoubleClickFollowsTheSystemSetting") { try await scenarioTheOuterEdgeDragsTheWindowAndDoubleClickFollowsTheSystemSetting() }
    }

    /// The floating sidebar at every window size, with jitter, overlays and drags, in Split View, with quick toggles, several windows and above the find bar and Easels.
    /// Merged from: AdversarialSidebarLayoutE2ETests.testCompactModeAtEverySizeWithJitterOverlaysAndDrags; AdversarialSidebarLayoutE2ETests.testCompactModeSplitQuickTogglesWindowsAndRightEdge; AdversarialSidebarLayoutE2ETests.testCompactFloatingSidebarIsAboveTheFindBarAndEasels.
    func testFloatingSidebarAtEverySizeWithSplitCardsAndTheFindBar() async throws {
        resetHooks()
        try await scenario("AdversarialSidebarLayoutE2ETests.testCompactModeAtEverySizeWithJitterOverlaysAndDrags") { try await scenarioCompactModeAtEverySizeWithJitterOverlaysAndDrags() }
        resetHooks()
        try await scenario("AdversarialSidebarLayoutE2ETests.testCompactModeSplitQuickTogglesWindowsAndRightEdge") { try await scenarioCompactModeSplitQuickTogglesWindowsAndRightEdge() }
        resetHooks()
        try await scenario("AdversarialSidebarLayoutE2ETests.testCompactFloatingSidebarIsAboveTheFindBarAndEasels") { try await scenarioCompactFloatingSidebarIsAboveTheFindBarAndEasels() }
    }

    /// The sidebar on the right: mirrored layout, cards, traffic lights, Little Arc, restore, resize and collapse; the sidebar's look in Light and Dark.
    /// Merged from: SidebarLayoutSmokeE2ETests.testSidebarOnTheRightMirrorsTheLayout; AdversarialSidebarLayoutE2ETests.testRightSidebarCardsTrafficLightsLittleArcAndRestore; SidebarResizeCollapseSmokeE2ETests.testSidebarOnTheRightResizesAndCollapsesMirrored; SidebarLayoutSmokeE2ETests.testLookInLightAndDark.
    func testSidebarOnTheRightMirrorsTheLayoutAndLooksRightInLightAndDark() async throws {
        resetHooks()
        try await scenario("SidebarLayoutSmokeE2ETests.testSidebarOnTheRightMirrorsTheLayout") { try await scenarioSidebarOnTheRightMirrorsTheLayout() }
        resetHooks()
        try await scenario("AdversarialSidebarLayoutE2ETests.testRightSidebarCardsTrafficLightsLittleArcAndRestore") { try await scenarioRightSidebarCardsTrafficLightsLittleArcAndRestore() }
        resetHooks()
        try await scenario("SidebarResizeCollapseSmokeE2ETests.testSidebarOnTheRightResizesAndCollapsesMirrored") { try await scenarioSidebarOnTheRightResizesAndCollapsesMirrored() }
        resetHooks()
        try await scenario("SidebarLayoutSmokeE2ETests.testLookInLightAndDark") { try await scenarioLookInLightAndDark() }
    }

    /// The resizable sidebar: handle drag, clamps and persistence, fold-away below the threshold, small windows and other windows following the setting, contents at minimum and maximum width.
    /// Merged from: SidebarResizeCollapseSmokeE2ETests.testDraggingTheHandleResizesClampsAndPersists; SidebarResizeCollapseSmokeE2ETests.testDraggingBelowTheThresholdFoldsTheSidebarAwayAndBack; SidebarResizeCollapseSmokeE2ETests.testSmallWindowLimitsTheWidthAndOtherWindowsFollowTheSetting; SidebarResizeCollapseSmokeE2ETests.testSidebarContentsLayOutAtTheMinimumAndMaximumWidth.
    func testResizeHandleClampsFoldsAwayAndLaysTheSidebarOutAtEveryWidth() async throws {
        resetHooks()
        try await scenario("SidebarResizeCollapseSmokeE2ETests.testDraggingTheHandleResizesClampsAndPersists") { try await scenarioDraggingTheHandleResizesClampsAndPersists() }
        resetHooks()
        try await scenario("SidebarResizeCollapseSmokeE2ETests.testDraggingBelowTheThresholdFoldsTheSidebarAwayAndBack") { try await scenarioDraggingBelowTheThresholdFoldsTheSidebarAwayAndBack() }
        resetHooks()
        try await scenario("SidebarResizeCollapseSmokeE2ETests.testSmallWindowLimitsTheWidthAndOtherWindowsFollowTheSetting") { try await scenarioSmallWindowLimitsTheWidthAndOtherWindowsFollowTheSetting() }
        resetHooks()
        try await scenario("SidebarResizeCollapseSmokeE2ETests.testSidebarContentsLayOutAtTheMinimumAndMaximumWidth") { try await scenarioSidebarContentsLayOutAtTheMinimumAndMaximumWidth() }
    }

}

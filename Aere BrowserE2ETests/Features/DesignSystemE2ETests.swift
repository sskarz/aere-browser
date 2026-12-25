import AppKit
import Foundation
import XCTest

/// The Scribble design system (logo and app icon, paper colours in Light / Dark, Space tinting, the loading mark,
/// hand-drawn box outlines) verified in the real window, off-screen. Snapshots go to the slot's snapshot folder.
///
/// One class for the former DesignSystemSmoke, ScribbleBoxesSmoke and ScribbleBoxesUIProof classes. Each old test body
/// is a part (a function named after the old test, in the `+Mark`, `+Boxes`, `+BoxesUIProof` files) run inside a `scenario(…)`.
@MainActor
final class DesignSystemE2ETests: AereE2ETestCase {
    /// One part of a merged test, on a fresh session.
    func designPart(_ name: String, _ body: () async throws -> Void) async throws {
        try await scenario(name) {
            relaunchSession(storageID: nil)
            try await body()
        }
    }

    /// Merged from: DesignSystemSmoke.testAppIconIsBundledAtFullResolutionWithInkAndCursorRed, .testLogoMarkAndChromeIdentifiersRenderInTheMainWindow,
    /// .testLightAndDarkAppearanceSwitchPaperColors, .testChoosingASpaceRetintsTheBezel, .testMarkGeometryKeepsBrandRules. Guards lessons: #184 (the Dev host's icon set), #10 (pixels read with srgbColor).
    func testIconLogoPaperColoursBezelAndMarkGeometry() async throws {
        try await designPart("DesignSystemSmoke.testAppIconIsBundledAtFullResolutionWithInkAndCursorRed (#184)") { try appIconIsBundledAtFullResolutionWithInkAndCursorRed() }
        try await designPart("DesignSystemSmoke.testLogoMarkAndChromeIdentifiersRenderInTheMainWindow") { try await logoMarkAndChromeIdentifiersRenderInTheMainWindow() }
        try await designPart("DesignSystemSmoke.testLightAndDarkAppearanceSwitchPaperColors") { try await lightAndDarkAppearanceSwitchPaperColors() }
        try await designPart("DesignSystemSmoke.testChoosingASpaceRetintsTheBezel") { try await choosingASpaceRetintsTheBezel() }
        try await designPart("DesignSystemSmoke.testMarkGeometryKeepsBrandRules") { markGeometryKeepsBrandRules() }
    }

    /// Merged from: DesignSystemSmoke.testLoadingIndicatorAnimatesWhileLoadingAndFreezesUnderReduceMotion, ScribbleBoxesSmoke.testBoxesAreDeterministicAndPureInTheirInputs,
    /// .testDifferentSeedsGiveDifferentBoxesWithDifferentVariants, .testOutlinesStayWithinAboutOnePointOfTheirRect, .testFillShapeClosesExactlyAndTinyBoxesStillDraw.
    /// Guards lessons: #410, #411 (closed, per-seed rough boxes), #10 (pixels read with srgbColor).
    func testLoadingMarkAndBoxPurityVariantsAndBounds() async throws {
        try await designPart("DesignSystemSmoke.testLoadingIndicatorAnimatesWhileLoadingAndFreezesUnderReduceMotion") { try await loadingIndicatorAnimatesWhileLoadingAndFreezesUnderReduceMotion() }
        try await designPart("The start page's mark rests behind another app") { try await heroRestsBehindAnotherApp() }
        try await designPart("ScribbleBoxesSmoke.testBoxesAreDeterministicAndPureInTheirInputs (#410)") { boxesAreDeterministicAndPureInTheirInputs() }
        try await designPart("ScribbleBoxesSmoke.testDifferentSeedsGiveDifferentBoxesWithDifferentVariants (#411)") { differentSeedsGiveDifferentBoxesWithDifferentVariants() }
        try await designPart("ScribbleBoxesSmoke.testOutlinesStayWithinAboutOnePointOfTheirRect (#410)") { outlinesStayWithinAboutOnePointOfTheirRect() }
        try await designPart("ScribbleBoxesSmoke.testFillShapeClosesExactlyAndTinyBoxesStillDraw (#410)") { fillShapeClosesExactlyAndTinyBoxesStillDraw() }
    }

    /// Merged from: ScribbleBoxesSmoke.testEveryOutlineIsClosedOnAllFourSides, .testContactSheetsOldVersusNew, ScribbleBoxesUIProof.testSidebarAndCommandBarSnapshots.
    /// Guards lessons: #410, #411 (outlines closed on all four sides; snapshots for visual review).
    func testOutlinesClosedOnFourSidesContactSheetsAndUISnapshots() async throws {
        try await designPart("ScribbleBoxesSmoke.testEveryOutlineIsClosedOnAllFourSides (#410)") { everyOutlineIsClosedOnAllFourSides() }
        try await designPart("ScribbleBoxesSmoke.testContactSheetsOldVersusNew (#411)") { contactSheetsOldVersusNew() }
        try await designPart("ScribbleBoxesUIProof.testSidebarAndCommandBarSnapshots") { try await sidebarAndCommandBarSnapshots() }
    }
}

@testable import Aere_Browser
import AppKit
import Darwin
import Foundation
import WebKit
import XCTest

/// (2026-12-05 Easel canvas, consolidated) The continuous Easel canvas: extent growing right/down and left/up, scroll
/// (wheel, trackpad, momentum, indicators, auto-scroll while dragging), zoom 10-400 % (keys, pinch, animation),
/// view state in the document, old and hostile documents, lazy recycled card views, the closed-items stack with
/// Easels (reopen order, limits, incognito, other windows / profiles / Spaces), page-only actions on an Easel, and the
/// 5,000-item performance budgets (EASEL-METRIC lines). Real NSEvents through `window.sendEvent`; fixture-only.
/// Each scenario starts its own session.
@MainActor
final class EaselCanvasE2ETests: AereE2ETestCase {


    /// Every static test hook the merged scenarios set; run before each scenario and in tearDown (a held motion
    /// clock left by one scenario made the next one's zoom animate).
    func resetHooks() {
        EaselCanvasView.holdsAutoScrollClock = false
        AereMotion.durationOverride = nil
        AereMotion.holdsClock = false
        AereMotion.finishAll()
        BrowserRootView.sidebarAnimationOverride = nil
        BrowserRootView.holdsTransitionClock = false
        AereSettings.shared.shortcuts.resetAll()
    }

    override func tearDownWithError() throws {
        resetHooks()
        try super.tearDownWithError()
    }

    // MARK: Helpers (shared by the merged classes)

    var app: AereAppController { AereAppController.shared }

    @discardableResult
    func openEasel(storageID: UUID? = nil, appearance: String = "Light") throws
        -> (browser: BrowserWindowController, window: NSWindow, canvas: EaselCanvasView) {
        let window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", appearance])
        let browser = try browser
        XCTAssertTrue(driver.pressElement(identifier: "aere.newEaselButton", in: window))
        window.layoutIfNeeded()
        let canvas = try shownCanvas(in: window)
        return (browser, window, canvas)
    }

    func shownCanvas(in window: NSWindow) throws -> EaselCanvasView {
        try XCTUnwrap(driver.findView(identifier: "aere.easelCanvas", in: window) as? EaselCanvasView, "No Sketchbook canvas shown")
    }

    func card(_ id: UUID, on canvas: EaselCanvasView) throws -> EaselCardView {
        try XCTUnwrap(canvas.board.cards.first { $0.elementID == id }, "No card \(id)")
    }

    func grip(of card: EaselCardView) -> NSPoint {
        card.convert(NSPoint(x: card.bounds.midX, y: 8), to: nil)
    }

    func windowPoint(_ canvas: EaselCanvasView, board point: CGPoint) -> NSPoint {
        canvas.board.convert(point, to: nil)
    }

    /// A card's frame in window coordinates (nil when it isn't in the board).
    func windowFrame(of card: EaselCardView) -> CGRect? {
        card.superview == nil ? nil : card.convert(card.bounds, to: nil)
    }

    func mouse(_ type: NSEvent.EventType, _ point: NSPoint, in window: NSWindow, time: Double = 0, modifiers: NSEvent.ModifierFlags = []) {
        let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers,
                                       timestamp: ProcessInfo.processInfo.systemUptime + time,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                                       pressure: type == .leftMouseUp ? 0 : 1)
        if let event { window.sendEvent(event) }
    }

    enum Phase: Int64 { case none = 0, began = 1, changed = 2, ended = 4 }

    enum Momentum: Int64 { case none = 0, begin = 1, `continue` = 2, end = 3 }

    /// One trackpad scroll event at `point` (window coordinates), natural scrolling (deltas follow the fingers).
    func scroll(at point: NSPoint, in window: NSWindow, dx: Int32 = 0, dy: Int32 = 0, phase: Phase,
                        momentum: Momentum = .none) {
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) else {
            XCTFail("Could not make a scroll event")
            return
        }
        let screen = window.convertPoint(toScreen: point)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        cg.location = CGPoint(x: screen.x, y: primaryHeight - screen.y)
        cg.timestamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(dy))
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(dx))
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase.rawValue)
        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum.rawValue)
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
        if let inverted = CGEventField(rawValue: 137) { cg.setIntegerValueField(inverted, value: 1) }
        guard let event = NSEvent(cgEvent: cg) else { return }
        // AppKit drops a momentum event that comes from outside the system's own scroll sequence (it has no gesture to
        // continue), so those go straight to the view's handler, as a real trackpad's would arrive.
        if momentum != .none, let canvas = try? shownCanvas(in: window) {
            canvas.board.scrollWheel(with: event)
        } else {
            window.sendEvent(event)
        }
    }

    func key(_ characters: String, _ flags: NSEvent.ModifierFlags = .command, keyCode: UInt16 = 0, in window: NSWindow) {
        XCTAssertTrue(driver.sendKeyEquivalent(characters: characters, modifierFlags: flags, keyCode: keyCode, in: window))
    }

    /// A magnify gesture event, built from a CGEvent (the gesture fields are undocumented; nil when it doesn't turn
    /// out to be one).
    static func magnifyEvent(_ amount: Double, at point: NSPoint, in window: NSWindow) -> NSEvent? {
        guard let cg = CGEvent(source: nil), let type = CGEventType(rawValue: 29) else { return nil }
        cg.type = type
        let screen = window.convertPoint(toScreen: point)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        cg.location = CGPoint(x: screen.x, y: primaryHeight - screen.y)
        if let subtype = CGEventField(rawValue: 110), let magnification = CGEventField(rawValue: 113) {
            cg.setIntegerValueField(subtype, value: 8)
            cg.setDoubleValueField(magnification, value: amount)
        }
        guard let event = NSEvent(cgEvent: cg), event.type == .magnify, abs(Double(event.magnification) - amount) < 0.001 else {
            return nil
        }
        return event
    }

    var bindings: ShortcutBindings { AereSettings.shared.shortcuts }

    @discardableResult
    func openEasel_QA(storageID: UUID? = nil, arguments: [String] = [])
        throws -> (browser: BrowserWindowController, window: NSWindow, canvas: EaselCanvasView) {
        let window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"] + arguments)
        let browser = try browser
        XCTAssertTrue(driver.pressElement(identifier: "aere.newEaselButton", in: window))
        window.layoutIfNeeded()
        return (browser, window, try shownCanvas(in: window))
    }

    func windowFrame_QA(of card: EaselCardView) -> CGRect? {
        card.superview == nil ? nil : card.convert(card.bounds, to: nil)
    }

    func mouse_QA(_ type: NSEvent.EventType, _ point: NSPoint, in window: NSWindow, time: Double = 0) {
        let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                       timestamp: ProcessInfo.processInfo.systemUptime + time,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                                       pressure: type == .leftMouseUp ? 0 : 1)
        if let event { window.sendEvent(event) }
    }

    func key_QA(_ characters: String, _ flags: NSEvent.ModifierFlags = .command, keyCode: UInt16 = 0, in window: NSWindow) {
        XCTAssertTrue(driver.sendKeyEquivalent(characters: characters, modifierFlags: flags, keyCode: keyCode, in: window),
                      "\(flags) \(characters) was handled")
    }

    /// A canvas hosted by itself in a window that is never shown (hostile documents don't need the browser).
    func hosted(_ document: EaselDocument, size: CGSize = CGSize(width: 900, height: 700)) -> (NSWindow, EaselCanvasView) {
        let canvas = EaselCanvasView(easelID: UUID(), title: "Hostile", document: document)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        canvas.frame = CGRect(origin: .zero, size: size)
        canvas.layoutSubtreeIfNeeded()
        addTeardownBlock { @MainActor in window.close() }
        return (window, canvas)
    }

    func isFinite(_ rect: CGRect) -> Bool {
        [rect.origin.x, rect.origin.y, rect.width, rect.height].allSatisfy(\.isFinite)
    }

    func newEasel(in window: NSWindow, browser: BrowserWindowController) throws -> (id: UUID, canvas: EaselCanvasView) {
        XCTAssertTrue(driver.pressElement(identifier: "aere.newEaselButton", in: window))
        window.layoutIfNeeded()
        return (try XCTUnwrap(browser.selectedEaselID), try shownCanvas(in: window))
    }

    func footprintMB() -> Double {
        var info = rusage_info_current()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_CURRENT, $0) }
        }
        return result == 0 ? Double(info.ri_phys_footprint) / 1_048_576 : 0
    }

    /// phys_footprint of this process in MB (what Activity Monitor calls Memory).
    func footprintMB_Performance() -> Double {
        var info = rusage_info_current()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_CURRENT, $0) }
        }
        return result == 0 ? Double(info.ri_phys_footprint) / 1_048_576 : 0
    }

    struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }
    }

    func percentile(_ sorted: [Double], _ fraction: Double) -> Double {
        sorted[min(sorted.count - 1, Int(Double(sorted.count) * fraction))]
    }

    func openEasel_LazyCards() throws -> (window: NSWindow, canvas: EaselCanvasView) {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        _ = try browser
        XCTAssertTrue(driver.pressElement(identifier: "aere.newEaselButton", in: window))
        window.layoutIfNeeded()
        let canvas = try XCTUnwrap(driver.findView(identifier: "aere.easelCanvas", in: window) as? EaselCanvasView)
        return (window, canvas)
    }

    func grid(columns: Int, count: Int) -> EaselDocument {
        var document = EaselDocument()
        for n in 0..<count {
            document.texts.append(.init(x: Double(n % columns) * 300, y: Double(n / columns) * 200, text: "note \(n)"))
        }
        return document
    }

    // MARK: Tests

    /// Extent growth right/down and left/up, edge drags, resize + ink at the edge, wheel/trackpad scroll with momentum, scroll indicators.
    ///
    /// Merged from: EaselCanvasSmokeE2ETests.testTheCanvasGrowsRightDownAndLeftUpWithoutAnythingJumping, EaselCanvasSmokeE2ETests.testDraggingACardToTheEdgesScrollsAndExtendsRightDownThenLeftUp, EaselCanvasSmokeE2ETests.testResizingACardAndDrawingInkAtTheEdgeScrollAndExtend, EaselCanvasSmokeE2ETests.testWheelAndTrackpadScrollBothAxesIncludingMomentum, EaselCanvasSmokeE2ETests.testScrollIndicatorsFollowTheViewAndHideWhenEverythingFits.
    /// Guards lessons: #535, #538.
    func testTheCanvasGrowsAndScrollsWithDragsResizesInkWheelAndIndicators() async throws {
        try await scenario("EaselCanvasSmokeE2ETests.testTheCanvasGrowsRightDownAndLeftUpWithoutAnythingJumping (#535)") { self.resetHooks(); try await self.partTheCanvasGrowsRightDownAndLeftUpWithoutAnythingJumping() }
        try await scenario("EaselCanvasSmokeE2ETests.testDraggingACardToTheEdgesScrollsAndExtendsRightDownThenLeftUp (#535)") { self.resetHooks(); try await self.partDraggingACardToTheEdgesScrollsAndExtendsRightDownThenLeftUp() }
        try await scenario("EaselCanvasSmokeE2ETests.testResizingACardAndDrawingInkAtTheEdgeScrollAndExtend (#535)") { self.resetHooks(); try await self.partResizingACardAndDrawingInkAtTheEdgeScrollAndExtend() }
        try await scenario("EaselCanvasSmokeE2ETests.testWheelAndTrackpadScrollBothAxesIncludingMomentum (#535, #538)") { self.resetHooks(); try await self.partWheelAndTrackpadScrollBothAxesIncludingMomentum() }
        try await scenario("EaselCanvasSmokeE2ETests.testScrollIndicatorsFollowTheViewAndHideWhenEverythingFits (#535)") { self.resetHooks(); try await self.partScrollIndicatorsFollowTheViewAndHideWhenEverythingFits() }
    }

    /// View state saved with the document (relaunch), old-format documents, undo after moves that extended the canvas (also many left/up moves + relaunch).
    ///
    /// Merged from: EaselCanvasSmokeE2ETests.testExtentScrollAndZoomSurviveLeavingTheEaselAndARelaunchAndOldDocumentsOpenAsBefore, EaselCanvasSmokeE2ETests.testAnOldFormatDocumentDecodesAndOpensExactlyAsBefore, EaselCanvasSmokeE2ETests.testUndoAfterAMoveThatExtendedTheCanvasStaysConsistent, AdversarialEaselCanvasQAE2ETests.testUndoingManyLeftUpMovesThenRelaunchAndUndoTheSavedStackKeepsPositionsConsistent.
    func testExtentScrollAndZoomPersistOldDocumentsOpenAndUndoStaysConsistent() async throws {
        try await scenario("EaselCanvasSmokeE2ETests.testExtentScrollAndZoomSurviveLeavingTheEaselAndARelaunchAndOldDocumentsOpenAsBefore (#535)") { self.resetHooks(); try await self.partExtentScrollAndZoomSurviveLeavingTheEaselAndARelaunchAndOldDocumentsOpenAsBefore() }
        try await scenario("EaselCanvasSmokeE2ETests.testAnOldFormatDocumentDecodesAndOpensExactlyAsBefore (#535)") { self.resetHooks(); try await self.partAnOldFormatDocumentDecodesAndOpensExactlyAsBefore() }
        try await scenario("EaselCanvasSmokeE2ETests.testUndoAfterAMoveThatExtendedTheCanvasStaysConsistent (#535)") { self.resetHooks(); try await self.partUndoAfterAMoveThatExtendedTheCanvasStaysConsistent() }
        try await scenario("AdversarialEaselCanvasQAE2ETests.testUndoingManyLeftUpMovesThenRelaunchAndUndoTheSavedStackKeepsPositionsConsistent") { self.resetHooks(); try await self.partUndoingManyLeftUpMovesThenRelaunchAndUndoTheSavedStackKeepsPositionsConsistent() }
    }

    /// Hostile documents (also through the real store and a relaunch), negative coordinates reachable, deleting everything.
    ///
    /// Merged from: AdversarialEaselCanvasQAE2ETests.testHostileDocumentsNeverBreakTheCanvas, AdversarialEaselCanvasQAE2ETests.testAnOldDocumentWithContentAtNegativeCoordinatesCanBeReached, AdversarialEaselCanvasQAE2ETests.testAHostileDocumentOpensThroughTheRealStoreAndARelaunch, AdversarialEaselCanvasQAE2ETests.testDeletingEverythingLeavesAnEmptyCanvasWithoutBreakingAnything.
    /// Guards lessons: #547.
    func testHostileOldAndEmptyDocumentsNeverBreakTheCanvas() async throws {
        try await scenario("AdversarialEaselCanvasQAE2ETests.testHostileDocumentsNeverBreakTheCanvas (#547)") { self.resetHooks(); try await self.partHostileDocumentsNeverBreakTheCanvas() }
        try await scenario("AdversarialEaselCanvasQAE2ETests.testAnOldDocumentWithContentAtNegativeCoordinatesCanBeReached") { self.resetHooks(); try await self.partAnOldDocumentWithContentAtNegativeCoordinatesCanBeReached() }
        try await scenario("AdversarialEaselCanvasQAE2ETests.testAHostileDocumentOpensThroughTheRealStoreAndARelaunch") { self.resetHooks(); try await self.partAHostileDocumentOpensThroughTheRealStoreAndARelaunch() }
        try await scenario("AdversarialEaselCanvasQAE2ETests.testDeletingEverythingLeavesAnEmptyCanvasWithoutBreakingAnything") { self.resetHooks(); try await self.partDeletingEverythingLeavesAnEmptyCanvasWithoutBreakingAnything() }
    }

    /// Dragging left/up twelve times never drifts, a tab switch mid-drag leaves nothing ticking, releasing outside / Esc mid-drag stay consistent.
    ///
    /// Merged from: AdversarialEaselCanvasQAE2ETests.testDraggingLeftAndUpTwelveTimesNeverDriftsOrJumpsAnything, AdversarialEaselCanvasQAE2ETests.testATabSwitchInTheMiddleOfADragLeavesNothingTickingOrStale, AdversarialEaselCanvasQAE2ETests.testReleasingOutsideTheWindowAndEscapeInTheMiddleOfADragStayConsistent.
    /// Guards lessons: #544.
    func testDragsStayStableUnderRepeatsTabSwitchesReleasesOutsideAndEscape() async throws {
        try await scenario("AdversarialEaselCanvasQAE2ETests.testDraggingLeftAndUpTwelveTimesNeverDriftsOrJumpsAnything") { self.resetHooks(); try await self.partDraggingLeftAndUpTwelveTimesNeverDriftsOrJumpsAnything() }
        try await scenario("AdversarialEaselCanvasQAE2ETests.testATabSwitchInTheMiddleOfADragLeavesNothingTickingOrStale (#544)") { self.resetHooks(); try await self.partATabSwitchInTheMiddleOfADragLeavesNothingTickingOrStale() }
        try await scenario("AdversarialEaselCanvasQAE2ETests.testReleasingOutsideTheWindowAndEscapeInTheMiddleOfADragStayConsistent") { self.resetHooks(); try await self.partReleasingOutsideTheWindowAndEscapeInTheMiddleOfADragStayConsistent() }
    }

    /// Zoom keys zoom an Easel (page zoom stays for tabs), the step animates through the motion clock and lands when interrupted, rapid keys land right, custom bindings, Peek keeps page zoom.
    ///
    /// Merged from: EaselCanvasSmokeE2ETests.testZoomKeysZoomAnEaselAndPageZoomStaysForTabs, EaselCanvasSmokeE2ETests.testTheZoomStepAnimatesThroughTheMotionClockAndLandsWhenInterrupted, AdversarialEaselCanvasQAE2ETests.testRapidZoomKeysDuringTheAnimationLandOnTheRightStepAndLeaveNothingRunning, AdversarialEaselCanvasQAE2ETests.testZoomKeysFollowACustomBindingAndStayWithThePeekedPageOverAnEaselAndNeverTouchTabsFromAnEasel.
    /// Guards lessons: #546.
    func testZoomKeysAnimateLandOnTheRightStepAndFollowCustomBindings() async throws {
        try await scenario("EaselCanvasSmokeE2ETests.testZoomKeysZoomAnEaselAndPageZoomStaysForTabs (#535)") { self.resetHooks(); try await self.partZoomKeysZoomAnEaselAndPageZoomStaysForTabs() }
        try await scenario("EaselCanvasSmokeE2ETests.testTheZoomStepAnimatesThroughTheMotionClockAndLandsWhenInterrupted (#535)") { self.resetHooks(); try await self.partTheZoomStepAnimatesThroughTheMotionClockAndLandsWhenInterrupted() }
        try await scenario("AdversarialEaselCanvasQAE2ETests.testRapidZoomKeysDuringTheAnimationLandOnTheRightStepAndLeaveNothingRunning") { self.resetHooks(); try await self.partRapidZoomKeysDuringTheAnimationLandOnTheRightStepAndLeaveNothingRunning() }
        try await scenario("AdversarialEaselCanvasQAE2ETests.testZoomKeysFollowACustomBindingAndStayWithThePeekedPageOverAnEaselAndNeverTouchTabsFromAnEasel (#546)") { self.resetHooks(); try await self.partZoomKeysFollowACustomBindingAndStayWithThePeekedPageOverAnEaselAndNeverTouchTabsFromAnEasel() }
    }

    /// Pinch zoom centred on the pointer, editing a text card at 2.5x and at the extremes, pinch while editing, a plain click on a plain box below 30 % starts editing.
    ///
    /// Merged from: EaselCanvasSmokeE2ETests.testPinchZoomIsCenteredOnThePointerAndKeepsTheCanvasPointUnderIt, EaselCanvasSmokeE2ETests.testEditingATextCardAtTwoAndAHalfTimesZoomWorks, AdversarialEaselCanvasQAE2ETests.testPinchWhileATextCardIsBeingEditedAndEditingAtTheZoomExtremes, AdversarialEaselCanvasQAE2ETests.testAPlainClickOnATextCardBelowThirtyPercentCanStillStartEditing.
    /// Guards lessons: #545.
    func testPinchZoomIsCenteredAndEditingWorksAtTheZoomExtremes() async throws {
        try await scenario("EaselCanvasSmokeE2ETests.testPinchZoomIsCenteredOnThePointerAndKeepsTheCanvasPointUnderIt (#535)") { self.resetHooks(); try await self.partPinchZoomIsCenteredOnThePointerAndKeepsTheCanvasPointUnderIt() }
        try await scenario("EaselCanvasSmokeE2ETests.testEditingATextCardAtTwoAndAHalfTimesZoomWorks (#535)") { self.resetHooks(); try await self.partEditingATextCardAtTwoAndAHalfTimesZoomWorks() }
        try await scenario("AdversarialEaselCanvasQAE2ETests.testPinchWhileATextCardIsBeingEditedAndEditingAtTheZoomExtremes (#545)") { self.resetHooks(); try await self.partPinchWhileATextCardIsBeingEditedAndEditingAtTheZoomExtremes() }
        try await scenario("AdversarialEaselCanvasQAE2ETests.testAPlainClickOnATextCardBelowThirtyPercentCanStillStartEditing (#545)") { self.resetHooks(); try await self.partAPlainClickOnATextCardBelowThirtyPercentCanStillStartEditing() }
    }

    /// Ink sharp at 400 %, stored in canvas coordinates; pictures drawn from their source at every zoom.
    ///
    /// Merged from: EaselCanvasSmokeE2ETests.testInkStaysSharpAtFourHundredPercent, EaselCanvasSmokeE2ETests.testPicturesAreDrawnFromTheirSourceAtEveryZoom, AdversarialEaselCanvasQAE2ETests.testInkDrawnAtFourHundredPercentIsStoredInCanvasCoordinates.
    func testInkAndPicturesStaySharpAndInCanvasCoordinatesAtEveryZoom() async throws {
        try await scenario("EaselCanvasSmokeE2ETests.testInkStaysSharpAtFourHundredPercent (#535)") { self.resetHooks(); try await self.partInkStaysSharpAtFourHundredPercent() }
        try await scenario("EaselCanvasSmokeE2ETests.testPicturesAreDrawnFromTheirSourceAtEveryZoom (#535)") { self.resetHooks(); try await self.partPicturesAreDrawnFromTheirSourceAtEveryZoom() }
        try await scenario("AdversarialEaselCanvasQAE2ETests.testInkDrawnAtFourHundredPercentIsStoredInCanvasCoordinates") { self.resetHooks(); try await self.partInkDrawnAtFourHundredPercentIsStoredInCanvasCoordinates() }
    }

    /// Light/Dark snapshots of a scrolled + zoomed canvas, collapsing the sidebar and resizing the window while scrolled and zoomed, two windows showing one Easel.
    ///
    /// Merged from: EaselCanvasSmokeE2ETests.testLightAndDarkSnapshotsOfAScrolledAndZoomedCanvasWithIndicators, AdversarialEaselCanvasQAE2ETests.testCollapsingTheSidebarAndResizingTheWindowWhileScrolledAndZoomedRestoresTheViewExactly, AdversarialEaselCanvasQAE2ETests.testTwoWindowsShowingTheSameEaselKeepTheirOwnViewAndTheLastSavedWins.
    func testTheViewLooksRightInLightAndDarkAndSurvivesCollapsesResizesAndTwoWindows() async throws {
        try await scenario("EaselCanvasSmokeE2ETests.testLightAndDarkSnapshotsOfAScrolledAndZoomedCanvasWithIndicators (#535)") { self.resetHooks(); try await self.partLightAndDarkSnapshotsOfAScrolledAndZoomedCanvasWithIndicators() }
        try await scenario("AdversarialEaselCanvasQAE2ETests.testCollapsingTheSidebarAndResizingTheWindowWhileScrolledAndZoomedRestoresTheViewExactly") { self.resetHooks(); try await self.partCollapsingTheSidebarAndResizingTheWindowWhileScrolledAndZoomedRestoresTheViewExactly() }
        try await scenario("AdversarialEaselCanvasQAE2ETests.testTwoWindowsShowingTheSameEaselKeepTheirOwnViewAndTheLastSavedWins") { self.resetHooks(); try await self.partTwoWindowsShowingTheSameEaselKeepTheirOwnViewAndTheLastSavedWins() }
    }

    /// Split View refuses an Easel, every route of a page-only action does nothing on an Easel (no beeps, no notices), ⌘W in a split context / with a Peek closes the right thing.
    ///
    /// Merged from: AdversarialEaselCanvasQAE2ETests.testAnEaselCannotJoinASplitView, AdversarialEaselCanvasQAE2ETests.testEveryRouteOfAPageOnlyActionDoesNothingOnAnEaselWithoutBeepsOrNotices, AdversarialEaselCanvasQAE2ETests.testCommandWOnAnEaselInsideASplitContextAndWithAPeekOpenClosesTheRightThing.
    func testAnEaselCannotJoinASplitAndPageOnlyActionsAndCommandWDoTheRightThing() async throws {
        try await scenario("AdversarialEaselCanvasQAE2ETests.testAnEaselCannotJoinASplitView") { self.resetHooks(); try await self.partAnEaselCannotJoinASplitView() }
        try await scenario("AdversarialEaselCanvasQAE2ETests.testEveryRouteOfAPageOnlyActionDoesNothingOnAnEaselWithoutBeepsOrNotices") { self.resetHooks(); try await self.partEveryRouteOfAPageOnlyActionDoesNothingOnAnEaselWithoutBeepsOrNotices() }
        try await scenario("AdversarialEaselCanvasQAE2ETests.testCommandWOnAnEaselInsideASplitContextAndWithAPeekOpenClosesTheRightThing") { self.resetHooks(); try await self.partCommandWOnAnEaselInsideASplitContextAndWithAPeekOpenClosesTheRightThing() }
    }

    /// Closed-items stack with Easels: a deleted archived entry is skipped, the last fifty are kept and ten quick reopens come back newest first without duplicates, incognito has its own stack.
    ///
    /// Merged from: AdversarialEaselCanvasQAE2ETests.testMixedStackWithAnArchivedEaselDeletedFromTheDrawerSkipsToTheNextEntry, AdversarialEaselCanvasQAE2ETests.testTheStackKeepsTheLastFiftyAndTenQuickReopensRestoreTheNewestTenInOrderWithoutDuplicates, AdversarialEaselCanvasQAE2ETests.testIncognitoNeverPushesAnEaselAndHasItsOwnStack.
    func testTheClosedItemsStackSkipsDeletedEntriesKeepsFiftyAndNeverTakesIncognito() async throws {
        try await scenario("AdversarialEaselCanvasQAE2ETests.testMixedStackWithAnArchivedEaselDeletedFromTheDrawerSkipsToTheNextEntry") { self.resetHooks(); try await self.partMixedStackWithAnArchivedEaselDeletedFromTheDrawerSkipsToTheNextEntry() }
        try await scenario("AdversarialEaselCanvasQAE2ETests.testTheStackKeepsTheLastFiftyAndTenQuickReopensRestoreTheNewestTenInOrderWithoutDuplicates") { self.resetHooks(); try await self.partTheStackKeepsTheLastFiftyAndTenQuickReopensRestoreTheNewestTenInOrderWithoutDuplicates() }
        try await scenario("AdversarialEaselCanvasQAE2ETests.testIncognitoNeverPushesAnEaselAndHasItsOwnStack") { self.resetHooks(); try await self.partIncognitoNeverPushesAnEaselAndHasItsOwnStack() }
    }

    /// Closed-items stack: two windows have their own stacks, an Easel archived under another profile is not moved into this one, a pinned Easel closed in a deleted Space is skipped.
    ///
    /// Merged from: AdversarialEaselCanvasQAE2ETests.testTwoWindowsHaveTheirOwnStacksAndAnEaselRestoredBehindOneWindowIsSkippedThere, AdversarialEaselCanvasQAE2ETests.testReopeningAnEaselArchivedUnderAnotherProfileDoesNotMoveItIntoThisProfile, AdversarialEaselCanvasQAE2ETests.testAPinnedEaselClosedInADeletedSpaceIsSkippedAndSpaceDeleteLeavesNoStaleCanvas.
    func testStacksAreOwnedByWindowsProfilesAndSpaces() async throws {
        try await scenario("AdversarialEaselCanvasQAE2ETests.testTwoWindowsHaveTheirOwnStacksAndAnEaselRestoredBehindOneWindowIsSkippedThere") { self.resetHooks(); try await self.partTwoWindowsHaveTheirOwnStacksAndAnEaselRestoredBehindOneWindowIsSkippedThere() }
        try await scenario("AdversarialEaselCanvasQAE2ETests.testReopeningAnEaselArchivedUnderAnotherProfileDoesNotMoveItIntoThisProfile") { self.resetHooks(); try await self.partReopeningAnEaselArchivedUnderAnotherProfileDoesNotMoveItIntoThisProfile() }
        try await scenario("AdversarialEaselCanvasQAE2ETests.testAPinnedEaselClosedInADeletedSpaceIsSkippedAndSpaceDeleteLeavesNoStaleCanvas") { self.resetHooks(); try await self.partAPinnedEaselClosedInADeletedSpaceIsSkippedAndSpaceDeleteLeavesNoStaleCanvas() }
    }

    /// Thousands of items stay bounded at 10 %, a huge Easel opens small and scrolls at the cost of the viewport at every zoom, undo of one change touches only that card.
    ///
    /// Merged from: AdversarialEaselCanvasQAE2ETests.testThousandsOfItemsStayBoundedAtTenPercent, EaselCanvasPerformanceE2ETests.testAHugeEaselOpensSmallAndScrollsAtTheCostOfTheViewportAtEveryZoom, EaselCanvasPerformanceE2ETests.testUndoOfOneChangeInALargeEaselTouchesOnlyThatCard.
    func testHugeEaselsStayBoundedAndUndoTouchesOnlyOneCard() async throws {
        try await scenario("AdversarialEaselCanvasQAE2ETests.testThousandsOfItemsStayBoundedAtTenPercent") { self.resetHooks(); try await self.partThousandsOfItemsStayBoundedAtTenPercent() }
        try await scenario("EaselCanvasPerformanceE2ETests.testAHugeEaselOpensSmallAndScrollsAtTheCostOfTheViewportAtEveryZoom (#536)") { self.resetHooks(); try await self.partAHugeEaselOpensSmallAndScrollsAtTheCostOfTheViewportAtEveryZoom() }
        try await scenario("EaselCanvasPerformanceE2ETests.testUndoOfOneChangeInALargeEaselTouchesOnlyThatCard (#536)") { self.resetHooks(); try await self.partUndoOfOneChangeInALargeEaselTouchesOnlyThatCard() }
    }

    /// 5,000 items load, scroll and commit at the cost of what changes; only items near the viewport have views; a commit changes only the touched card view; a plain box below 30 % can be dragged.
    ///
    /// Merged from: EaselCanvasPerformanceE2ETests.testFiveThousandItemsLoadScrollAndCommitAtTheCostOfWhatChanges, EaselLazyCardsE2ETests.testOnlyItemsNearTheViewportHaveViewsAndScrollingBuildsTheRest, EaselLazyCardsE2ETests.testACommitChangesOnlyTheViewOfTheCardItTouched, EaselLazyCardsE2ETests.testAPlainBoxBelowThirtyPercentCanBeDraggedAndLetsGoOfItsViewAfterwards.
    /// Guards lessons: #536.
    func testFiveThousandItemsAndLazyCardViewsCostWhatChanges() async throws {
        try await scenario("EaselCanvasPerformanceE2ETests.testFiveThousandItemsLoadScrollAndCommitAtTheCostOfWhatChanges (#536)") { self.resetHooks(); try await self.partFiveThousandItemsLoadScrollAndCommitAtTheCostOfWhatChanges() }
        try await scenario("EaselLazyCardsE2ETests.testOnlyItemsNearTheViewportHaveViewsAndScrollingBuildsTheRest") { self.resetHooks(); try await self.partOnlyItemsNearTheViewportHaveViewsAndScrollingBuildsTheRest() }
        try await scenario("EaselLazyCardsE2ETests.testACommitChangesOnlyTheViewOfTheCardItTouched") { self.resetHooks(); try await self.partACommitChangesOnlyTheViewOfTheCardItTouched() }
        try await scenario("EaselLazyCardsE2ETests.testAPlainBoxBelowThirtyPercentCanBeDraggedAndLetsGoOfItsViewAfterwards") { self.resetHooks(); try await self.partAPlainBoxBelowThirtyPercentCanBeDraggedAndLetsGoOfItsViewAfterwards() }
    }

}

@testable import Aere_Browser
import AppKit
import CoreGraphics
import Darwin
import Foundation
import UniformTypeIdentifiers
import WebKit
import XCTest

/// (M14 Capture, consolidated) Capture Region (⇧⌘2 and the Command Bar), Capture Whole Page, the result card and its
/// destinations (clipboard, file, Easel, the Library's store), which page a capture is of (Peek, Split pane), the
/// rules (no page, incognito, a page that navigates or crashes mid-capture), the shortcut's binding, the picker's look
/// and motion, and the adversarial QA round. Real key equivalents and mouse events through `window.sendEvent`;
/// fixture pages only; the clipboard is the session's private pasteboard and the save panel is answered by a hook into
/// a /tmp folder. Each scenario starts its own session; `outputFolder` is emptied before each one.
@MainActor
final class CaptureE2ETests: AereE2ETestCase {

    var outputFolder: URL!
    /// Region over the red block with a margin: web points (30, 50) to (260, 200).
    let redRegion = (from: NSPoint(x: 30, y: 50), to: NSPoint(x: 260, y: 200))
    let region = (from: NSPoint(x: 30, y: 50), to: NSPoint(x: 260, y: 200))
    let captureTitles = ["Capture Region", "Capture Whole Page", "Capture Region to Clipboard", "Capture Region to Sketchbook"]

    override func setUpWithError() throws {
        try super.setUpWithError()
        outputFolder = URL(fileURLWithPath: "/tmp/aere-m14cap-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outputFolder, withIntermediateDirectories: true)
        registerCaptureFixtures()
        registerQAFixtures()
        registerSnapFixtures()
        registerNearFixtures()
    }

    /// Every static test hook the merged scenarios set; run before each scenario and in tearDown (a knob left by one
    /// scenario, e.g. a held motion clock, must not reach the next).
    func resetHooks() {
        WebKitTab.captureStageHook = nil
        AereMotion.durationOverride = nil
        AereMotion.holdsClock = false
        AereMotion.finishAll()
        BrowserRootView.sidebarAnimationOverride = nil
        BrowserRootView.holdsTransitionClock = false
        AereSettings.shared.shortcuts.resetAll()
    }

    override func tearDownWithError() throws {
        resetHooks()
        if let outputFolder, outputFolder.path.hasPrefix("/tmp/aere-m14cap-") {
            try? FileManager.default.removeItem(at: outputFolder)
        }
        try super.tearDownWithError()
    }

    /// Each scenario of a merged test starts with an empty output folder (the save tests assert it).
    func resetOutputFolder() throws {
        try? FileManager.default.removeItem(at: outputFolder)
        try FileManager.default.createDirectory(at: outputFolder, withIntermediateDirectories: true)
    }

    // MARK: Helpers (shared by the merged classes)

    var engine: WebKitTabEngine {
        get throws { try XCTUnwrap(try browser.engine as? WebKitTabEngine) }
    }

    /// Picks the usual region of `webView` with the shortcut and a real drag, and waits for the result card.
    @discardableResult
    func captureRegion(in browser: BrowserWindowController, window: NSWindow, webView: WKWebView) async throws -> CapturedPicture {
        let finished = browser.capture.finishedCount
        pressCaptureShortcut(in: window)
        let up = await waitForPicker(in: browser)
        XCTAssertTrue(up, "The picker opens")
        dragOverPage(from: region.from, to: region.to, in: webView, window: window)
        let outcome = await waitForCaptureOutcome(after: finished, in: browser)
        guard case .captured? = outcome else {
            XCTFail("The capture finished with \(String(describing: outcome))")
            throw XCTSkip("No capture")
        }
        return try XCTUnwrap(browser.capture.picture)
    }

    func menuItem(_ title: String) -> NSMenuItem? {
        NSApp.mainMenu.flatMap { menuItem(titled: title, in: $0, leavesOnly: true) }
    }

    var bindings: ShortcutBindings { AereSettings.shared.shortcuts }

    func makeStore(maxCount: Int = 200, maxBytes: Int = 500 * 1_024 * 1_024) -> (CaptureStore, URL) {
        let root = URL(fileURLWithPath: "/tmp/aere-m14store-\(UUID().uuidString)", isDirectory: true)
        return (CaptureStore(root: root, maxCount: maxCount, maxBytes: maxBytes), root)
    }

    func mouse(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow) {
        window.layoutIfNeeded()
        if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                          context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
            window.sendEvent(event)
        }
    }

    func registerQAFixtures() {
        // A 10,000 pt page with a fixed red bar at the top, a blue block at the bottom.
        fixtureServer.registerRoute("/qa/fixed") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Fixed Header</title>
            <style>html, body { margin: 0; background: #fff } #bar { position: fixed; top: 0; left: 0; width: 200px; height: 40px; background: #e02020 }
            #end { position: absolute; left: 0; top: 9900px; width: 300px; height: 100px; background: #2040e0 }</style></head>
            <body style="height: 10000px"><div id="bar"></div><div id="end"></div></body></html>
            """)
        }
        // 3,000 px wide, 600 px tall: a green block far to the right.
        fixtureServer.registerRoute("/qa/wide") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Wide Page</title>
            <style>html, body { margin: 0; background: #fff } #far { position: absolute; left: 2800px; top: 20px; width: 150px; height: 100px; background: #20a020 }
            #near { position: absolute; left: 20px; top: 20px; width: 150px; height: 100px; background: #e02020 }</style></head>
            <body style="width: 3000px; height: 600px"><div id="near"></div><div id="far"></div></body></html>
            """)
        }
        // A page that never stops getting taller.
        fixtureServer.registerRoute("/qa/grow") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Growing Page</title>
            <style>html, body { margin: 0; background: #fff } .row { height: 5000px; width: 200px; background: #e0e0f0 }</style></head>
            <body><script>setInterval(function () { for (var i = 0; i < 4; i++) { var d = document.createElement('div'); d.className = 'row'; document.body.appendChild(d) } }, 5)</script></body></html>
            """)
        }
        // A page with a cross-origin iframe (the secondary base URL is another origin).
        fixtureServer.registerRoute("/qa/frame") { [fixtureServer] request in
            let same = request.query.contains("same=1")
            let other = same ? (fixtureServer?.primaryBaseURL.absoluteString ?? "") : (fixtureServer?.secondaryBaseURL.absoluteString ?? "http://localhost/")
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Frames</title>
            <style>html, body { margin: 0; background: #fff } iframe { position: absolute; left: 40px; top: 60px; width: 400px; height: 300px; border: 0 }</style></head>
            <body style="height: 900px"><iframe src="\(other)/capture/blocks?t=Inner"></iframe><iframe style="left: 500px" src="\(other)/qa/frame-inner"></iframe></body></html>
            """)
        }
        fixtureServer.registerRoute("/qa/frame-inner") { _ in
            .html("<!doctype html><title>Inner</title><body style='margin:0;background:#20a020'>inner</body>")
        }
        // Noise: many random blocks so the PNG is big (memory measurements).
        fixtureServer.registerRoute("/qa/noise") { request in
            let items = URLComponents(string: "http://x/?\(request.query)")?.queryItems ?? []
            let height = max(1_000, min(40_000, Int(items.first { $0.name == "h" }?.value ?? "") ?? 20_000))
            var generator = SystemRandomNumberGenerator()
            var blocks = ""
            for _ in 0..<2_500 {
                let x = Int.random(in: 0..<780, using: &generator), y = Int.random(in: 0..<height, using: &generator)
                let w = Int.random(in: 4..<60, using: &generator), h = Int.random(in: 4..<60, using: &generator)
                let c = String(format: "%06x", Int.random(in: 0..<0xFFFFFF, using: &generator))
                blocks += "<i style='left:\(x)px;top:\(y)px;width:\(w)px;height:\(h)px;background:#\(c)'></i>"
            }
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Noise \(height)</title>
            <style>html, body { margin: 0; background: #fff } i { position: absolute }</style></head>
            <body style="height: \(height)px; position: relative">\(blocks)</body></html>
            """)
        }
        // A real PDF.
        let pdf = Self.makePDF()
        fixtureServer.registerRoute("/qa/doc.pdf") { _ in
            LocalHTTPFixtureServer.HTTPResponse(contentType: "application/pdf", body: pdf)
        }
    }

    static func makePDF() -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(data: data), let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1))
        ctx.fill(CGRect(x: 50, y: 600, width: 200, height: 100))
        ctx.endPDFPage()
        ctx.closePDF()
        return data as Data
    }

    func start(arguments: [String] = [], storageID: UUID? = UUID()) -> NSWindow {
        relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"] + arguments)
    }

    /// Opens the picker (⇧⌘2) and waits for it.
    @discardableResult
    func openPicker(in browser: BrowserWindowController, window: NSWindow) async -> Bool {
        let ready = await waitUntil(timeout: 5) { window.isVisible && !browser.capture.isRunning }
        XCTAssertTrue(ready, "The window is visible and no capture is still running")
        pressCaptureShortcut(in: window)
        return await waitForPicker(in: browser)
    }

    /// Picks a rectangle with the shortcut and a real drag; returns the outcome.
    @discardableResult
    func pick(from a: NSPoint, to b: NSPoint, in browser: BrowserWindowController, window: NSWindow, webView: WKWebView,
                      timeout: TimeInterval = 20) async -> CaptureOutcome? {
        let finished = browser.capture.finishedCount
        let up = await openPicker(in: browser, window: window)
        XCTAssertTrue(up, "The picker opens")
        dragOverPage(from: a, to: b, in: webView, window: window)
        return await waitForCaptureOutcome(after: finished, in: browser, timeout: timeout)
    }

    func rightClick(at point: NSPoint, in window: NSWindow) {
        if let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1) {
            window.sendEvent(event)
        }
    }

    func overlays(in window: NSWindow) -> [NSView] {
        driver.findViews(identifier: "aere.captureOverlay", in: window)
    }

    /// The overlay's veil alpha at a point in its own coordinates (top-left origin).
    func veilAlpha(of overlay: NSView, at point: NSPoint) throws -> CGFloat {
        let rep = try XCTUnwrap(overlay.bitmapImageRepForCachingDisplay(in: overlay.bounds))
        overlay.cacheDisplay(in: overlay.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / overlay.bounds.width
        let color = rep.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))
        return color?.alphaComponent ?? 0
    }

    /// Whether `responder` is the web view or inside it.
    func isInside(_ responder: NSResponder?, _ webView: WKWebView) -> Bool {
        guard let view = responder as? NSView else { return false }
        return view === webView || view.isDescendant(of: webView)
    }

    func windowPointToView(_ point: NSPoint) -> NSPoint { point }

    func captureCard(in browser: BrowserWindowController, window: NSWindow, webView: WKWebView) async throws -> CapturedPicture {
        let outcome = await pick(from: region.from, to: region.to, in: browser, window: window, webView: webView)
        guard case .captured? = outcome else {
            XCTFail("Outcome \(String(describing: outcome))")
            throw XCTSkip("No capture")
        }
        return try XCTUnwrap(browser.capture.picture)
    }

    func tinyPNG(seed: Int = 0, side: Int = 8) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        var generator = SystemRandomNumberGenerator()
        if let data = rep.bitmapData { for i in 0..<(rep.bytesPerRow * side) { data[i] = UInt8.random(in: 0...255, using: &generator) ^ UInt8(seed & 255) } }
        return rep.representation(using: .png, properties: [:])!
    }

    // MARK: Tests

    /// Region capture: the shortcut and the Command Bar give the real pixels of the dragged area; Esc mid-drag and right clicks cancel; the shortcut is rebindable and the menu follows.
    ///
    /// Merged from: CaptureSmokeE2ETests.testRegionCaptureByShortcutHasTheRealPixelsOfTheDraggedArea, CaptureSmokeE2ETests.testRegionCaptureFromTheCommandBar, CaptureSmokeE2ETests.testEscapeMidDragAndOutsideClicksCancelWithNoCardAndNoFile, CaptureRulesE2ETests.testTheShortcutIsRebindableAndTheMenuFollowsIt.
    /// Guards lessons: #580.
    func testRegionCaptureByShortcutAndCommandBarHasTheRealPixelsAndEveryWayOutCancels() async throws {
        try await scenario("CaptureSmokeE2ETests.testRegionCaptureByShortcutHasTheRealPixelsOfTheDraggedArea") { self.resetHooks(); try self.resetOutputFolder(); try await self.partRegionCaptureByShortcutHasTheRealPixelsOfTheDraggedArea() }
        try await scenario("CaptureSmokeE2ETests.testRegionCaptureFromTheCommandBar (#580)") { self.resetHooks(); try self.resetOutputFolder(); try await self.partRegionCaptureFromTheCommandBar() }
        try await scenario("CaptureSmokeE2ETests.testEscapeMidDragAndOutsideClicksCancelWithNoCardAndNoFile") { self.resetHooks(); try self.resetOutputFolder(); try await self.partEscapeMidDragAndOutsideClicksCancelWithNoCardAndNoFile() }
        try await scenario("CaptureRulesE2ETests.testTheShortcutIsRebindableAndTheMenuFollowsIt") { self.resetHooks(); try self.resetOutputFolder(); try await self.partTheShortcutIsRebindableAndTheMenuFollowsIt() }
    }

    /// Snapping: hovering outlines the part of the page under the pointer (nested parts with ↑ / ↓, SVG, inline text,
    /// pinned parts, nothing on bare page) and a click or Return captures it fitted to its edges; a part taller than
    /// the screen on a scrolled page is captured whole; zoom; scrolling under the veil.
    func testSnappingOutlinesThePartUnderThePointerAndCapturesItFittedToItsEdges() async throws {
        try await scenario("CaptureSnap.hoverOutlinesNestedPartsAndAClickCapturesThem") { self.resetHooks(); try self.resetOutputFolder(); try await self.partHoverOutlinesNestedPartsAndAClickCapturesThemFittedToTheirEdges() }
        try await scenario("CaptureSnap.aTallPartOnAScrolledOrZoomedPageIsCapturedWhole") { self.resetHooks(); try self.resetOutputFolder(); try await self.partATallPartOnAScrolledOrZoomedPageIsCapturedWhole() }
    }

    /// Forgiving snapping and the whole window: a part a few points from the pointer is still found (in a card's
    /// padding, beside a card on bare page), an outline holds steady in the gap between two buttons, and the window's
    /// own parts (the sidebar, the page as shown, the whole window) are outlined and captured, pages included.
    func testSnappingIsForgivingAndReachesTheWholeWindow() async throws {
        try await scenario("CaptureSnap.aPartNearThePointerIsFoundAndHoldsSteady") { self.resetHooks(); try self.resetOutputFolder(); try await self.partAPartNearThePointerIsFoundAndHoldsSteady() }
        try await scenario("CaptureSnap.theWindowsOwnPartsAreOutlinedAndCaptured") { self.resetHooks(); try self.resetOutputFolder(); try await self.partTheWindowsOwnPartsAreOutlinedAndCaptured() }
    }

    /// Whole-page capture: a tall page includes the bottom, a page over the cap is cut with a notice, a zoomed page / cross-origin frames / a PDF, fixed headers, wide and endlessly growing pages.
    ///
    /// Merged from: CaptureSmokeE2ETests.testWholePageCaptureOfATallPageIncludesTheBottom, CaptureSmokeE2ETests.testAPageOverTheCapIsCutAndTheNoticeSaysSo, AdversarialCaptureQAE2ETests.testZoomedWholePageAndCrossOriginFramesAndPDF, AdversarialCaptureQAE2ETests.testFixedHeaderWideAndEndlesslyGrowingPages.
    /// Guards lessons: #581.
    func testWholePageCaptureOfTallZoomedAndOddLayoutsIsCutAtTheCap() async throws {
        try await scenario("CaptureSmokeE2ETests.testWholePageCaptureOfATallPageIncludesTheBottom (#581)") { self.resetHooks(); try self.resetOutputFolder(); try await self.partWholePageCaptureOfATallPageIncludesTheBottom() }
        try await scenario("CaptureSmokeE2ETests.testAPageOverTheCapIsCutAndTheNoticeSaysSo (#581)") { self.resetHooks(); try self.resetOutputFolder(); try await self.partAPageOverTheCapIsCutAndTheNoticeSaysSo() }
        try await scenario("AdversarialCaptureQAE2ETests.testZoomedWholePageAndCrossOriginFramesAndPDF") { self.resetHooks(); try self.resetOutputFolder(); try await self.partZoomedWholePageAndCrossOriginFramesAndPDF() }
        try await scenario("AdversarialCaptureQAE2ETests.testFixedHeaderWideAndEndlesslyGrowingPages") { self.resetHooks(); try self.resetOutputFolder(); try await self.partFixedHeaderWideAndEndlesslyGrowingPages() }
    }

    /// Pages that are odd, crash or navigate mid-capture are refused, never hang, and the whole-page capture leaves nothing behind once the card closes.
    ///
    /// Merged from: AdversarialCaptureQAE2ETests.testAWholePageCaptureLeavesNothingBehindOnceTheCardCloses, AdversarialCaptureQAE2ETests.testPagesThatAreOdd, AdversarialCaptureQAE2ETests.testAPageThatCrashesMidCaptureIsRefusedNotHung, CaptureDestinationsE2ETests.testANavigationBetweenTheSnapshotAndTheCheckAbortsWholePageAndRegionCaptures.
    /// Guards lessons: #587.
    func testOddPagesCrashesAndNavigationsMidCaptureAreRefusedNotHungAndLeaveNothingBehind() async throws {
        try await scenario("AdversarialCaptureQAE2ETests.testAWholePageCaptureLeavesNothingBehindOnceTheCardCloses (#587)") { self.resetHooks(); try self.resetOutputFolder(); try await self.partAWholePageCaptureLeavesNothingBehindOnceTheCardCloses() }
        try await scenario("AdversarialCaptureQAE2ETests.testPagesThatAreOdd") { self.resetHooks(); try self.resetOutputFolder(); try await self.partPagesThatAreOdd() }
        try await scenario("AdversarialCaptureQAE2ETests.testAPageThatCrashesMidCaptureIsRefusedNotHung") { self.resetHooks(); try self.resetOutputFolder(); try await self.partAPageThatCrashesMidCaptureIsRefusedNotHung() }
        try await scenario("CaptureDestinationsE2ETests.testANavigationBetweenTheSnapshotAndTheCheckAbortsWholePageAndRegionCaptures") { self.resetHooks(); try self.resetOutputFolder(); try await self.partANavigationBetweenTheSnapshotAndTheCheckAbortsWholePageAndRegionCaptures() }
    }

    /// Picker exits: every way out leaves no overlay and gives the keyboard back; changing the selection or opening / closing a Peek while picking never leaves a picker over the wrong page.
    ///
    /// Merged from: AdversarialCaptureQAE2ETests.testEveryWayOutOfThePickerLeavesNoOverlayAndGivesTheKeyboardBack, AdversarialCaptureQAE2ETests.testChangingTheSelectionWhilePickingCancelsAndLeavesNothing, AdversarialCaptureQAE2ETests.testAPeekOpenedOrClosedWhilePickingNeverLeavesAPickerOverTheWrongPage.
    /// Guards lessons: #585.
    func testEveryWayOutOfThePickerLeavesNoOverlayAndASelectionOrPeekChangeCancels() async throws {
        try await scenario("AdversarialCaptureQAE2ETests.testEveryWayOutOfThePickerLeavesNoOverlayAndGivesTheKeyboardBack") { self.resetHooks(); try self.resetOutputFolder(); try await self.partEveryWayOutOfThePickerLeavesNoOverlayAndGivesTheKeyboardBack() }
        try await scenario("AdversarialCaptureQAE2ETests.testChangingTheSelectionWhilePickingCancelsAndLeavesNothing") { self.resetHooks(); try self.resetOutputFolder(); try await self.partChangingTheSelectionWhilePickingCancelsAndLeavesNothing() }
        try await scenario("AdversarialCaptureQAE2ETests.testAPeekOpenedOrClosedWhilePickingNeverLeavesAPickerOverTheWrongPage (#585)") { self.resetHooks(); try self.resetOutputFolder(); try await self.partAPeekOpenedOrClosedWhilePickingNeverLeavesAPickerOverTheWrongPage() }
    }

    /// Picker under layout changes: the sidebar collapsing, a resized window, the Command Bar, and two windows each with their own picker.
    ///
    /// Merged from: AdversarialCaptureQAE2ETests.testCollapsingTheSidebarWhilePickingKeepsTheVeilOnThePage, AdversarialCaptureQAE2ETests.testResizingTheWindowAndTheCommandBarWhilePickingStayCoherent, AdversarialCaptureQAE2ETests.testTwoWindowsEachHaveTheirOwnPicker.
    func testThePickerStaysCoherentWhenTheSidebarCollapsesTheWindowResizesOrTwoWindowsPick() async throws {
        try await scenario("AdversarialCaptureQAE2ETests.testCollapsingTheSidebarWhilePickingKeepsTheVeilOnThePage") { self.resetHooks(); try self.resetOutputFolder(); try await self.partCollapsingTheSidebarWhilePickingKeepsTheVeilOnThePage() }
        try await scenario("AdversarialCaptureQAE2ETests.testResizingTheWindowAndTheCommandBarWhilePickingStayCoherent") { self.resetHooks(); try self.resetOutputFolder(); try await self.partResizingTheWindowAndTheCommandBarWhilePickingStayCoherent() }
        try await scenario("AdversarialCaptureQAE2ETests.testTwoWindowsEachHaveTheirOwnPicker") { self.resetHooks(); try self.resetOutputFolder(); try await self.partTwoWindowsEachHaveTheirOwnPicker() }
    }

    /// Picker look and drags: Light and Dark with the overlay fading through AereMotion, degenerate / reversed / out-of-bounds drags, Reduce Motion and a Split divider.
    ///
    /// Merged from: CaptureRulesE2ETests.testPickerAndCardLookInLightAndDarkAndTheOverlayFadesThroughAereMotion, AdversarialCaptureQAE2ETests.testDegenerateReversedAndOutOfBoundsDrags, AdversarialCaptureQAE2ETests.testPickerAndCaptureWithReduceMotionAndOverASplitDivider.
    /// Guards lessons: #584.
    func testPickerLookInLightAndDarkDegenerateDragsReduceMotionAndSplitDividers() async throws {
        try await scenario("CaptureRulesE2ETests.testPickerAndCardLookInLightAndDarkAndTheOverlayFadesThroughAereMotion (#584)") { self.resetHooks(); try self.resetOutputFolder(); try await self.partPickerAndCardLookInLightAndDarkAndTheOverlayFadesThroughAereMotion() }
        try await scenario("AdversarialCaptureQAE2ETests.testDegenerateReversedAndOutOfBoundsDrags") { self.resetHooks(); try self.resetOutputFolder(); try await self.partDegenerateReversedAndOutOfBoundsDrags() }
        try await scenario("AdversarialCaptureQAE2ETests.testPickerAndCaptureWithReduceMotionAndOverASplitDivider") { self.resetHooks(); try self.resetOutputFolder(); try await self.partPickerAndCaptureWithReduceMotionAndOverASplitDivider() }
    }

    /// Which page: a Peek, the focused Split pane; an Easel or a Note has nothing to capture and a Peek over it does.
    ///
    /// Merged from: CaptureDestinationsE2ETests.testCaptureInsideAPeekIsOfThePeekedPageAndLeavesThePeekOpen, CaptureDestinationsE2ETests.testCaptureInASplitViewIsOfTheFocusedPane, CaptureRulesE2ETests.testAnEaselOrANoteHasNothingToCaptureAndAPeekOverItDoes, AdversarialCaptureQAE2ETests.testEveryCaptureRouteIsQuietOnANoteAndAPeekOverItGivesThePageBack.
    func testWhichPageIsCapturedAPeekTheFocusedSplitPaneAndNothingOnAnEaselOrNote() async throws {
        try await scenario("CaptureDestinationsE2ETests.testCaptureInsideAPeekIsOfThePeekedPageAndLeavesThePeekOpen") { self.resetHooks(); try self.resetOutputFolder(); try await self.partCaptureInsideAPeekIsOfThePeekedPageAndLeavesThePeekOpen() }
        try await scenario("CaptureDestinationsE2ETests.testCaptureInASplitViewIsOfTheFocusedPane") { self.resetHooks(); try self.resetOutputFolder(); try await self.partCaptureInASplitViewIsOfTheFocusedPane() }
        try await scenario("CaptureRulesE2ETests.testAnEaselOrANoteHasNoPageButARegionOfTheWindowCanStillBeCaptured") { self.resetHooks(); try self.resetOutputFolder(); try await self.partAnEaselOrANoteHasNoPageButARegionOfTheWindowCanStillBeCaptured() }
        try await scenario("CaptureAnywhere.theAgentChatTabIsCapturedAsTheWindowAndTheShortcutWorksFromItsComposer") { self.resetHooks(); try self.resetOutputFolder(); try await self.partTheAgentChatTabIsCapturedAsTheWindow() }
        try await scenario("AdversarialCaptureQAE2ETests.testEveryCaptureRouteIsQuietOnANoteAndAPeekOverItGivesThePageBack") { self.resetHooks(); try self.resetOutputFolder(); try await self.partEveryCaptureRouteIsQuietOnANoteAndAPeekOverItGivesThePageBack() }
    }

    /// Destinations: Copy writes PNG + TIFF to the private pasteboard only; Save writes a PNG through the save panel hook and Cancel writes nothing; save failures are notices.
    ///
    /// Merged from: CaptureDestinationsE2ETests.testCopyWritesPNGAndTIFFToThePrivatePasteboardOnly, CaptureDestinationsE2ETests.testSaveWritesAPNGThroughTheSavePanelHookAndCancelWritesNothing, AdversarialCaptureQAE2ETests.testSaveFailuresAreNoticesAndCopyTouchesOnlyThePrivatePasteboard.
    func testCopyAndSaveGoWhereTheyShouldAndSaveFailuresAreNotices() async throws {
        try await scenario("CaptureDestinationsE2ETests.testCopyWritesPNGAndTIFFToThePrivatePasteboardOnly") { self.resetHooks(); try self.resetOutputFolder(); try await self.partCopyWritesPNGAndTIFFToThePrivatePasteboardOnly() }
        try await scenario("CaptureDestinationsE2ETests.testSaveWritesAPNGThroughTheSavePanelHookAndCancelWritesNothing") { self.resetHooks(); try self.resetOutputFolder(); try await self.partSaveWritesAPNGThroughTheSavePanelHookAndCancelWritesNothing() }
        try await scenario("AdversarialCaptureQAE2ETests.testSaveFailuresAreNoticesAndCopyTouchesOnlyThePrivatePasteboard") { self.resetHooks(); try self.resetOutputFolder(); try await self.partSaveFailuresAreNoticesAndCopyTouchesOnlyThePrivatePasteboard() }
    }

    /// Add to Easel: new and existing Easels store pictures as files and survive a relaunch; an Easel deleted / archived / deleted while encoding; an Easel open in another window at an extreme zoom; fifty captures in a row.
    ///
    /// Merged from: CaptureDestinationsE2ETests.testAddToEaselNewAndExistingStoresPicturesAsFilesAndSurvivesARelaunch, AdversarialCaptureQAE2ETests.testAddToAnEaselThatWasDeletedArchivedOrDeletedWhileEncoding, AdversarialCaptureQAE2ETests.testAnEaselOpenInAnotherWindowGetsTheClipAtAnExtremeZoomPlacedWhereItShows, AdversarialCaptureQAE2ETests.testFiftyCapturesInARowIntoOneEasel.
    /// Guards lessons: #586.
    func testAddToEaselNewAndExistingDeletedArchivedOrInAnotherWindow() async throws {
        try await scenario("CaptureDestinationsE2ETests.testAddToEaselNewAndExistingStoresPicturesAsFilesAndSurvivesARelaunch") { self.resetHooks(); try self.resetOutputFolder(); try await self.partAddToEaselNewAndExistingStoresPicturesAsFilesAndSurvivesARelaunch() }
        try await scenario("AdversarialCaptureQAE2ETests.testAddToAnEaselThatWasDeletedArchivedOrDeletedWhileEncoding") { self.resetHooks(); try self.resetOutputFolder(); try await self.partAddToAnEaselThatWasDeletedArchivedOrDeletedWhileEncoding() }
        try await scenario("AdversarialCaptureQAE2ETests.testAnEaselOpenInAnotherWindowGetsTheClipAtAnExtremeZoomPlacedWhereItShows (#586)") { self.resetHooks(); try self.resetOutputFolder(); try await self.partAnEaselOpenInAnotherWindowGetsTheClipAtAnExtremeZoomPlacedWhereItShows() }
        try await scenario("AdversarialCaptureQAE2ETests.testFiftyCapturesInARowIntoOneEasel") { self.resetHooks(); try self.resetOutputFolder(); try await self.partFiftyCapturesInARowIntoOneEasel() }
    }

    /// Incognito and profiles: incognito offers no Easel and keeps nothing under the storage root but still copies and saves; deleting a profile while a capture is in flight leaves no files.
    ///
    /// Merged from: CaptureDestinationsE2ETests.testIncognitoOffersNoEaselKeepsNothingAndStillCopiesAndSaves, AdversarialCaptureQAE2ETests.testIncognitoWritesNothingAnywhereUnderTheStorageRootAndNormalFoldersArePrivate, AdversarialCaptureQAE2ETests.testDeletingAProfileWhileACaptureIsInFlightLeavesNoFilesBehind.
    /// Guards lessons: #588.
    func testIncognitoKeepsNothingAndADeletedProfileLeavesNoFilesBehind() async throws {
        try await scenario("CaptureDestinationsE2ETests.testIncognitoOffersNoEaselKeepsNothingAndStillCopiesAndSaves") { self.resetHooks(); try self.resetOutputFolder(); try await self.partIncognitoOffersNoEaselKeepsNothingAndStillCopiesAndSaves() }
        try await scenario("AdversarialCaptureQAE2ETests.testIncognitoWritesNothingAnywhereUnderTheStorageRootAndNormalFoldersArePrivate (#588)") { self.resetHooks(); try self.resetOutputFolder(); try await self.partIncognitoWritesNothingAnywhereUnderTheStorageRootAndNormalFoldersArePrivate() }
        try await scenario("AdversarialCaptureQAE2ETests.testDeletingAProfileWhileACaptureIsInFlightLeavesNoFilesBehind") { self.resetHooks(); try self.resetOutputFolder(); try await self.partDeletingAProfileWhileACaptureIsInFlightLeavesNoFilesBehind() }
    }

    /// The Library store: files + sidecars, newest first, pruned at the caps (also under rapid concurrent saves), titles cleaned, long addresses bounded, credentials never kept, captures go with their profile.
    ///
    /// Merged from: CaptureRulesE2ETests.testStoreKeepsFilesAndSidecarsListsNewestFirstAndPrunesAtTheCaps, CaptureRulesE2ETests.testCapturesAreKeptWithoutCredentialsAndGoWithTheirProfile, AdversarialCaptureQAE2ETests.testTheStoreHoldsItsCapsUnderRapidConcurrentSavesWithFilesAndSidecarsInStep, AdversarialCaptureQAE2ETests.testTitlesAreCleanedLongAddressesAreBoundedAndCredentialsNeverReachTheSidecar.
    /// Guards lessons: #588.
    func testTheCaptureStoreKeepsFilesAndSidecarsHoldsItsCapsAndNeverKeepsCredentials() async throws {
        try await scenario("CaptureRulesE2ETests.testStoreKeepsFilesAndSidecarsListsNewestFirstAndPrunesAtTheCaps") { self.resetHooks(); try self.resetOutputFolder(); try await self.partStoreKeepsFilesAndSidecarsListsNewestFirstAndPrunesAtTheCaps() }
        try await scenario("CaptureRulesE2ETests.testCapturesAreKeptWithoutCredentialsAndGoWithTheirProfile") { self.resetHooks(); try self.resetOutputFolder(); try await self.partCapturesAreKeptWithoutCredentialsAndGoWithTheirProfile() }
        try await scenario("AdversarialCaptureQAE2ETests.testTheStoreHoldsItsCapsUnderRapidConcurrentSavesWithFilesAndSidecarsInStep") { self.resetHooks(); try self.resetOutputFolder(); try await self.partTheStoreHoldsItsCapsUnderRapidConcurrentSavesWithFilesAndSidecarsInStep() }
        try await scenario("AdversarialCaptureQAE2ETests.testTitlesAreCleanedLongAddressesAreBoundedAndCredentialsNeverReachTheSidecar (#588)") { self.resetHooks(); try self.resetOutputFolder(); try await self.partTitlesAreCleanedLongAddressesAreBoundedAndCredentialsNeverReachTheSidecar() }
    }

}

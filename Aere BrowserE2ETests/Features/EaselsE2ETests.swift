@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (M6 / M15b / UI fixes, consolidated) Easels beside the canvas: text cards, ink, web clips, rename / resize / saved
/// undo / pictures as files / pen pressure, Easels in the sidebar (Today, pin, close, archive, restore, Settings
/// switch), the ⌘W / ⌘T / ⇧⌘T shortcut rules, and the 30-day archive retention. Real NSEvents through
/// `window.sendEvent`; fixture-only. Each scenario starts its own session.
@MainActor
final class EaselsE2ETests: AereE2ETestCase {


    /// Every static test hook the merged scenarios may set; run before each scenario and in tearDown.
    func resetHooks() {
        AereSettings.shared.shortcuts.resetAll()
        EaselCanvasView.holdsAutoScrollClock = false
        AereMotion.durationOverride = nil
        AereMotion.holdsClock = false
        AereMotion.finishAll()
    }

    override func tearDownWithError() throws {
        resetHooks()
        try super.tearDownWithError()
    }

    // MARK: Helpers (shared by the merged classes)

    func shownCanvas(in window: NSWindow) throws -> EaselCanvasView {
        try XCTUnwrap(driver.findView(identifier: "aere.easelCanvas", in: window) as? EaselCanvasView, "No Sketchbook canvas shown")
    }

    func strokeCount(in window: NSWindow) -> String? {
        (driver.findView(identifier: "aere.easelStrokeCount", in: window) as? NSTextField)?.stringValue
    }

    /// A point in the board (top-left based) in window coordinates.
    func boardPoint(_ canvas: EaselCanvasView, x: CGFloat, y: CGFloat) -> NSPoint {
        canvas.board.convert(NSPoint(x: x, y: y), to: nil)
    }

    func textCard(_ index: Int, in window: NSWindow) throws -> EaselTextCardView {
        try XCTUnwrap(driver.findView(identifier: "aere.easelTextCard.\(index)", in: window) as? EaselTextCardView,
                      "No text card \(index)")
    }

    /// The centre of a text card's grip strip, in window coordinates.
    func grip(of card: EaselTextCardView) -> NSPoint {
        card.convert(NSPoint(x: card.bounds.midX, y: 8), to: nil)
    }

    func textCard_M15b(_ index: Int, in window: NSWindow) throws -> EaselTextCardView {
        try XCTUnwrap(driver.findView(identifier: "aere.easelTextCard.\(index)", in: window) as? EaselTextCardView)
    }

    func clipCard(_ index: Int, in window: NSWindow) throws -> EaselClipCardView {
        try XCTUnwrap(driver.findView(identifier: "aere.easelClipCard.\(index)", in: window) as? EaselClipCardView)
    }

    /// The centre of a view in window coordinates.
    func center(of view: NSView) -> NSPoint {
        view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    }

    /// Drags a card's resize handle by (dx, dy) in board points (y grows downwards on the board).
    func resize(_ handleID: String, by dx: CGFloat, _ dy: CGFloat, in window: NSWindow) throws {
        window.layoutIfNeeded()
        let handle = try XCTUnwrap(driver.findView(identifier: handleID, in: window), "No handle \(handleID)")
        let start = center(of: handle)
        let content = try XCTUnwrap(window.contentView)
        let hit = content.hitTest(content.superview?.convert(start, from: nil) ?? start)
        XCTAssertTrue(hit === handle, "The handle is on top (hit \(hit.map { String(describing: type(of: $0)) } ?? "nothing"))")
        driver.dragPath(from: start, to: NSPoint(x: start.x + dx, y: start.y - dy), steps: 10, in: window)
    }

    /// A pen stroke through `points` (board coordinates) with the given pressure at each, as real mouse events.
    func penStroke(_ points: [CGPoint], pressures: [CGFloat], on canvas: EaselCanvasView, in window: NSWindow) {
        window.layoutIfNeeded()
        let uptime = ProcessInfo.processInfo.systemUptime
        for (index, point) in points.enumerated() {
            let type: NSEvent.EventType = index == 0 ? .leftMouseDown : .leftMouseDragged
            let location = canvas.board.convert(point, to: nil)
            if let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                              timestamp: uptime + 0.01 * Double(index), windowNumber: window.windowNumber,
                                              context: nil, eventNumber: 1, clickCount: 1, pressure: Float(pressures[index])) {
                window.sendEvent(event)
            }
        }
        if let last = points.last, let event = NSEvent.mouseEvent(
            with: .leftMouseUp, location: canvas.board.convert(last, to: nil), modifierFlags: [],
            timestamp: uptime + 0.01 * Double(points.count), windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 0) {
            window.sendEvent(event)
        }
    }

    /// How many ink-dark pixels the column at board x has within ±12 pt of board y.
    func inkThickness(_ bitmap: NSBitmapImageRep, board: NSView, x: CGFloat, y: CGFloat) -> Int {
        let scale = CGFloat(bitmap.pixelsWide) / board.bounds.width
        let px = Int(x * scale)
        var count = 0
        for py in Int((y - 12) * scale)...Int((y + 12) * scale) {
            guard let color = driver.srgbColor(in: bitmap, x: px, y: py) else { continue }
            if color.redComponent + color.greenComponent + color.blueComponent < 1.2 { count += 1 }
        }
        return count
    }

    func store() -> AereStore { app.store! }

    /// A small solid PNG (drawn with CoreGraphics).
    static func pngData() -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 30, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .calibratedRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        let context = NSGraphicsContext(bitmapImageRep: rep)!
        context.cgContext.setFillColor(CGColor(srgbRed: 0.9, green: 0.4, blue: 0.1, alpha: 1))
        context.cgContext.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        context.flushGraphics()
        return rep.representation(using: .png, properties: [:])!
    }

    /// Two real ink strokes on the shown canvas.
    func draw(in window: NSWindow) throws {
        let canvas = try shownCanvas(in: window)
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelDrawToolButton", in: window))
        // (#611) A just-created Easel may not have had its layout pass yet: lay out before reading the board's size,
        // or every point of the drag is the same and no stroke is made.
        window.layoutIfNeeded()
        let board = canvas.board.bounds
        XCTAssertGreaterThan(board.width, 100, "The board is laid out before drawing")
        XCTAssertGreaterThan(board.height, 100, "The board is laid out before drawing")
        func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            canvas.board.convert(NSPoint(x: board.width * x, y: board.height * y), to: nil)
        }
        driver.dragPath(from: point(0.3, 0.3), to: point(0.7, 0.5), steps: 12, in: window)
        driver.dragPath(from: point(0.3, 0.7), to: point(0.6, 0.4), steps: 12, in: window)
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelDrawToolButton", in: window))
        XCTAssertEqual(canvas.document.strokes.count, 2,
                       "board \(board) hit \(String(describing: window.contentView?.hitTest(point(0.3, 0.3)).map { type(of: $0) })) responder \(String(describing: window.firstResponder.map { type(of: $0) }))")
    }

    func closeButton(_ id: UUID, in window: NSWindow) -> NSView? {
        driver.findView(identifier: "aere.easelCloseButton.\(id.uuidString)", in: window)
    }

    func hover(_ row: NSView, in window: NSWindow, entering: Bool = true) {
        guard let event = NSEvent.enterExitEvent(with: entering ? .mouseEntered : .mouseExited,
                                                 location: row.convert(NSPoint(x: 20, y: 10), to: nil),
                                                 modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                 trackingNumber: 0, userData: nil) else { return }
        if entering { row.mouseEntered(with: event) } else { row.mouseExited(with: event) }
    }

    func openArchive(in window: NSWindow) async -> Bool {
        XCTAssertTrue(driver.pressElement(identifier: "aere.newSpaceButton", in: window) && driver.pressElement(identifier: "aere.menu.archivedTabs", in: window), "+ ▸ Archived Tabs")
        return await waitUntil { self.driver.findView(identifier: "aere.archivedRow.0", in: window) != nil }
    }

    var bindings: ShortcutBindings { AereSettings.shared.shortcuts }

    func key(_ characters: String, _ flags: NSEvent.ModifierFlags = .command, in window: NSWindow) {
        XCTAssertTrue(driver.sendKeyEquivalent(characters: characters, modifierFlags: flags, in: window),
                      "\(flags) \(characters) was handled")
    }

    func newEasel(in window: NSWindow, browser: BrowserWindowController) throws -> (id: UUID, canvas: EaselCanvasView) {
        XCTAssertTrue(driver.pressElement(identifier: "aere.newEaselButton", in: window))
        window.layoutIfNeeded()
        let id = try XCTUnwrap(browser.selectedEaselID)
        let canvas = try XCTUnwrap(driver.findView(identifier: "aere.easelCanvas", in: window) as? EaselCanvasView)
        return (id, canvas)
    }

    func drawStrokes(_ count: Int, on canvas: EaselCanvasView) {
        for n in 0..<count {
            canvas.addStroke([CGPoint(x: 30, y: 60 + CGFloat(n) * 20), CGPoint(x: 120, y: 80 + CGFloat(n) * 20),
                              CGPoint(x: 200, y: 60 + CGFloat(n) * 20)])
        }
    }

    func draw_ArchiveRetention(in window: NSWindow) throws {
        let canvas = try shownCanvas(in: window)
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelDrawToolButton", in: window))
        // A just-shown Easel may not be laid out yet (its board is 0 × 0 until the next layout pass); the points
        // below are computed from the board's size, so lay out first (#459).
        window.layoutIfNeeded()
        let board = canvas.board.bounds
        XCTAssertGreaterThan(board.width, 100, "The board is laid out before the points are computed")
        func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            canvas.board.convert(NSPoint(x: board.width * x, y: board.height * y), to: nil)
        }
        driver.dragPath(from: point(0.3, 0.3), to: point(0.7, 0.5), steps: 12, in: window)
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelDrawToolButton", in: window))
        XCTAssertEqual(canvas.document.strokes.count, 1)
    }

    static func pngData_ArchiveRetention() -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.representation(using: .png, properties: [:])!
    }

    /// A drawn Easel with a picture file in its folder; the folder's URL comes back.
    func makeDrawnEasel(in window: NSWindow, browser: BrowserWindowController, workspace: Workspace) throws
        -> (id: UUID, folder: URL) {
        let id = try XCTUnwrap(browser.newEasel())
        try draw_ArchiveRetention(in: window)
        let images = try XCTUnwrap(workspace.easelImages)
        let profileID = browser.currentSpace.profileID
        let name = try XCTUnwrap(images.write(Self.pngData_ArchiveRetention(), profileID: profileID, easelID: id, clipID: UUID()))
        images.drain()
        let folder = images.folder(profileID: profileID, easelID: id)
        XCTAssertTrue(images.fileExists(folder.appendingPathComponent(name)), "The picture file is on disk")
        return (id, folder)
    }

    func archivedIDs(_ workspace: Workspace, _ browser: BrowserWindowController) async -> Set<UUID> {
        Set(await workspace.archivedTabs(for: browser.currentSpace.profileID).map(\.id))
    }

    func storedEaselIDs(_ workspace: Workspace) async -> Set<UUID> {
        Set(await workspace.store?.storedEasels().map(\.id) ?? [])
    }

    // MARK: Tests

    /// Easel basics: text cards, ink, delete, undo and persistence; web clips open or focus their page; rename / resize / undo survive leaving the canvas and a relaunch; clip pictures are files; pen pressure.
    ///
    /// Merged from: EaselsSmokeE2ETests.testTextCardsInkDeleteUndoAndPersistence, EaselsSmokeE2ETests.testWebClipsOpenOrFocusTheirPage, EaselsM15bSmokeE2ETests.testRenameResizeAndUndoSurviveLeavingTheCanvasAndARelaunch, EaselsM15bSmokeE2ETests.testClipPicturesAreFilesPrunedWithTheirHistoryAndOldInlinePicturesMoveOut, EaselsM15bSmokeE2ETests.testPenPressureDrawsThinAndThickInkAndAMouseStaysUniform.
    /// Guards lessons: #56, #59, #549.
    func testTextCardsInkWebClipsRenameResizeUndoPicturesAndPenPressure() async throws {
        try await scenario("EaselsSmokeE2ETests.testTextCardsInkDeleteUndoAndPersistence (#59)") { self.resetHooks(); try await self.partTextCardsInkDeleteUndoAndPersistence() }
        try await scenario("EaselsSmokeE2ETests.testWebClipsOpenOrFocusTheirPage (#56, #549)") { self.resetHooks(); try await self.partWebClipsOpenOrFocusTheirPage() }
        try await scenario("EaselsM15bSmokeE2ETests.testRenameResizeAndUndoSurviveLeavingTheCanvasAndARelaunch") { self.resetHooks(); try await self.partRenameResizeAndUndoSurviveLeavingTheCanvasAndARelaunch() }
        try await scenario("EaselsM15bSmokeE2ETests.testClipPicturesAreFilesPrunedWithTheirHistoryAndOldInlinePicturesMoveOut") { self.resetHooks(); try await self.partClipPicturesAreFilesPrunedWithTheirHistoryAndOldInlinePicturesMoveOut() }
        try await scenario("EaselsM15bSmokeE2ETests.testPenPressureDrawsThinAndThickInkAndAMouseStaysUniform") { self.resetHooks(); try await self.partPenPressureDrawsThinAndThickInkAndAMouseStaysUniform() }
    }

    /// Sidebar: the New Easel button beside Today opens in Today, pin / unpin, hover shows the close button in both sections, the Settings switch hides the button everywhere and sticks.
    ///
    /// Merged from: EaselSidebarSmokeE2ETests.testNewEaselButtonSitsBesideTodayAndOpensInToday, EaselSidebarSmokeE2ETests.testEaselPinsAndUnpinsLikeATab, EaselSidebarSmokeE2ETests.testSettingsSwitchHidesTheEaselButtonEverywhereAndSticks, EaselSidebarSmokeE2ETests.testHoverShowsTheCloseButtonOnEaselRowsInBothSections.
    func testEaselsLiveInTodayPinLikeTabsAndTheSettingsSwitchHidesTheButton() async throws {
        try await scenario("EaselSidebarSmokeE2ETests.testNewEaselButtonSitsBesideTodayAndOpensInToday (#611, #722)") { self.resetHooks(); try await self.partNewEaselButtonSitsBesideTodayAndOpensInToday() }
        try await scenario("EaselSidebarSmokeE2ETests.testEaselPinsAndUnpinsLikeATab (#611, #722)") { self.resetHooks(); try await self.partEaselPinsAndUnpinsLikeATab() }
        try await scenario("EaselSidebarSmokeE2ETests.testSettingsSwitchHidesTheEaselButtonEverywhereAndSticks (#611, #722)") { self.resetHooks(); try await self.partSettingsSwitchHidesTheEaselButtonEverywhereAndSticks() }
        try await scenario("EaselSidebarSmokeE2ETests.testHoverShowsTheCloseButtonOnEaselRowsInBothSections (#611, #722)") { self.resetHooks(); try await self.partHoverShowsTheCloseButtonOnEaselRowsInBothSections() }
    }

    /// Sidebar: the close button on a Today Easel archives it and Restore keeps the drawing, an idle Today Easel is auto-archived, a pinned Easel stays pinned with its document, ⌘W closes like the button.
    ///
    /// Merged from: EaselSidebarSmokeE2ETests.testCloseButtonOnATodayEaselArchivesItAndRestoreKeepsTheDrawing, EaselSidebarSmokeE2ETests.testIdleTodayEaselIsAutoArchivedLikeATabAndRestoresItsDrawing, EaselSidebarSmokeE2ETests.testCloseButtonOnAPinnedEaselKeepsItPinnedWithItsDocument, EaselSidebarSmokeE2ETests.testCommandWClosesAnEaselLikeItsCloseButton.
    /// Guards lessons: #611, #722.
    func testClosingAnEaselArchivesOrFreesItAndRestoreKeepsTheDrawing() async throws {
        try await scenario("EaselSidebarSmokeE2ETests.testCloseButtonOnATodayEaselArchivesItAndRestoreKeepsTheDrawing (#611, #722)") { self.resetHooks(); try await self.partCloseButtonOnATodayEaselArchivesItAndRestoreKeepsTheDrawing() }
        try await scenario("EaselSidebarSmokeE2ETests.testIdleTodayEaselIsAutoArchivedLikeATabAndRestoresItsDrawing (#611, #722)") { self.resetHooks(); try await self.partIdleTodayEaselIsAutoArchivedLikeATabAndRestoresItsDrawing() }
        try await scenario("EaselSidebarSmokeE2ETests.testCloseButtonOnAPinnedEaselKeepsItPinnedWithItsDocument (#611, #722)") { self.resetHooks(); try await self.partCloseButtonOnAPinnedEaselKeepsItPinnedWithItsDocument() }
        try await scenario("EaselSidebarSmokeE2ETests.testCommandWClosesAnEaselLikeItsCloseButton (#611, #722)") { self.resetHooks(); try await self.partCommandWClosesAnEaselLikeItsCloseButton() }
    }

    /// Shortcut rules: ⌘W closes whatever is selected and ⌘T opens a tab only; ⇧⌘T reopens the latest closed item of any kind in close order; quick repeats keep order and a stale entry is skipped; incognito has its own stack and the binding can change and survives a load.
    ///
    /// Merged from: EaselShortcutRulesE2ETests.testCommandWClosesWhateverIsSelectedAndCommandTOpensATabOnly, EaselShortcutRulesE2ETests.testReopenBringsBackTheLatestClosedItemOfAnyKindInCloseOrder, EaselShortcutRulesE2ETests.testQuickRepeatsKeepTheirOrderAndAStaleEntryIsSkipped, EaselShortcutRulesE2ETests.testAnIncognitoWindowKeepsItsOwnStackAndTheBindingCanBeChangedAndSurvivesALoad.
    func testCloseAndReopenShortcutsWorkOnAnyItemInOrderAndPerWindow() async throws {
        try await scenario("EaselShortcutRulesE2ETests.testCommandWClosesWhateverIsSelectedAndCommandTOpensATabOnly") { self.resetHooks(); try await self.partCommandWClosesWhateverIsSelectedAndCommandTOpensATabOnly() }
        try await scenario("EaselShortcutRulesE2ETests.testReopenBringsBackTheLatestClosedItemOfAnyKindInCloseOrder") { self.resetHooks(); try await self.partReopenBringsBackTheLatestClosedItemOfAnyKindInCloseOrder() }
        try await scenario("EaselShortcutRulesE2ETests.testQuickRepeatsKeepTheirOrderAndAStaleEntryIsSkipped") { self.resetHooks(); try await self.partQuickRepeatsKeepTheirOrderAndAStaleEntryIsSkipped() }
        try await scenario("EaselShortcutRulesE2ETests.testAnIncognitoWindowKeepsItsOwnStackAndTheBindingCanBeChangedAndSurvivesALoad") { self.resetHooks(); try await self.partAnIncognitoWindowKeepsItsOwnStackAndTheBindingCanBeChangedAndSurvivesALoad() }
    }

    /// Every shortcut about a page does nothing while an Easel is selected and its menu item is disabled; a Peek on top gives back its page shortcuts.
    ///
    /// Merged from: EaselShortcutRulesE2ETests.testEveryShortcutAboutAPageDoesNothingWhileAnEaselIsSelectedAndItsMenuItemIsDisabled, EaselShortcutRulesE2ETests.testAPeekOnTopOfAnEaselGivesBackItsPageShortcuts.
    func testPageShortcutsDoNothingWhileAnEaselIsSelectedAndAPeekGivesThemBack() async throws {
        try await scenario("EaselShortcutRulesE2ETests.testEveryShortcutAboutAPageDoesNothingWhileAnEaselIsSelectedAndItsMenuItemIsDisabled") { self.resetHooks(); try await self.partEveryShortcutAboutAPageDoesNothingWhileAnEaselIsSelectedAndItsMenuItemIsDisabled() }
        try await scenario("EaselShortcutRulesE2ETests.testAPeekOnTopOfAnEaselGivesBackItsPageShortcuts") { self.resetHooks(); try await self.partAPeekOnTopOfAnEaselGivesBackItsPageShortcuts() }
    }

    /// Archive retention: expired rows go with Easel documents and picture folders and nothing else; expiry runs at launch and while the app runs; the drawer says how long is left only in the last days; incognito has no archive.
    ///
    /// Merged from: ArchiveRetentionSmokeE2ETests.testExpiredArchiveRowsGoWithEaselDocumentsAndPictureFoldersAndNothingElseDoes, ArchiveRetentionSmokeE2ETests.testExpiryRunsAtLaunchAndWhileTheAppRunsWithAShortRetention, ArchiveRetentionSmokeE2ETests.testDrawerSaysHowLongIsLeftOnlyInTheLastDays, ArchiveRetentionSmokeE2ETests.testIncognitoHasNoArchiveToExpire.
    /// Guards lessons: #440, #542.
    func testArchivedItemsExpireAtLaunchAndWhileRunningWithEaselDocumentsAndNothingElse() async throws {
        try await scenario("ArchiveRetentionSmokeE2ETests.testExpiredArchiveRowsGoWithEaselDocumentsAndPictureFoldersAndNothingElseDoes (#440, #459, #542)") { self.resetHooks(); try await self.partExpiredArchiveRowsGoWithEaselDocumentsAndPictureFoldersAndNothingElseDoes() }
        try await scenario("ArchiveRetentionSmokeE2ETests.testExpiryRunsAtLaunchAndWhileTheAppRunsWithAShortRetention (#440, #459, #542)") { self.resetHooks(); try await self.partExpiryRunsAtLaunchAndWhileTheAppRunsWithAShortRetention() }
        try await scenario("ArchiveRetentionSmokeE2ETests.testDrawerSaysHowLongIsLeftOnlyInTheLastDays (#440, #459, #542)") { self.resetHooks(); try await self.partDrawerSaysHowLongIsLeftOnlyInTheLastDays() }
        try await scenario("ArchiveRetentionSmokeE2ETests.testIncognitoHasNoArchiveToExpire (#440, #459, #542)") { self.resetHooks(); try await self.partIncognitoHasNoArchiveToExpire() }
    }

}

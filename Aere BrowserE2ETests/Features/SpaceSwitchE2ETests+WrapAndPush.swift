@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// Moved from SpaceWrapAndPushE2ETests (Suite/SpaceWrapAndPushE2ETests.swift); its tests are scenarios of SpaceSwitchE2ETests.
/// (original class comment)
/// (Round 3, #680-#689) Spaces wrap around at the ends like Zen's, and the switch is Zen's full-width push: the target's
/// page crosses the whole card beside the page that leaves, following the swipe (1:1 with the fingers, and the sidebar's contents), or running the 0.18 s slide token for a click / command.
/// `SPACE-PUSH-METRIC` lines carry the per-frame cost (docs/features/zen-space-swipe.md).
@MainActor
extension SpaceSwitchE2ETests {


    // MARK: Fixtures

    private var colors: [String] { ["e02020", "20a020", "2040e0", "e0a020", "a020e0"] }

    private func registerPushFixtures() {
        fixtureServer.registerRoute("/push/page") { request in
            let items = URLComponents(string: "http://x/?\(request.query)")?.queryItems ?? []
            let raw = items.first { $0.name == "c" }?.value ?? "ffffff"
            let color = raw.count == 6 && raw.allSatisfy(\.isHexDigit) ? raw : "ffffff"
            let title = (items.first { $0.name == "t" }?.value ?? "Push").filter { $0.isLetter || $0.isNumber }
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>\(title)</title>
            <style>html, body { margin: 0; padding: 0; background: #\(color); height: 100%; }</style></head>
            <body><div id="load-token" style="position:absolute; left: 8px; top: 8px; font: 12px sans-serif">\(UUID().uuidString)</div></body></html>
            """)
        }
    }

    private func pageURL(_ index: Int) -> URL { fixtureURL("/push/page?c=\(colors[index])&t=S\(index)") }

    /// `count` Spaces (the first current), one tab each in its own colour. `loaded` = the background tabs finish loading.
    private func spaces(_ count: Int, loaded: Bool = true) async throws -> (BrowserWindowController, [Space], [WebKitTab]) {
        registerPushFixtures()
        let browser = try browser
        let workspace = try workspace
        let names = ["Work", "Play", "Read", "Mail"]
        for i in 1..<count { _ = try workspace.createSpace(name: names[i - 1], theme: [.blue, .green, .paper, .blue][i - 1]) }
        let all = Array(workspace.spaces.prefix(count))
        var tabs: [WebKitTab] = []
        for (index, space) in all.enumerated() {
            let item = workspace.openTab(url: pageURL(index), in: space, load: loaded)
            tabs.append(try XCTUnwrap(item.tab as? WebKitTab))
            workspace.setSelectedItem(item.id, in: space)
        }
        if loaded {
            let ok = await waitUntil(timeout: 20) { tabs.allSatisfy { !$0.state.isLoading && !$0.state.title.isEmpty } }
            XCTAssertTrue(ok, "tabs loaded")
        }
        browser.switchToSpace(all[0].id)
        return (browser, all, tabs)
    }

    /// A claimed swipe held open: `step` points per event (negative = fingers left = the next Space), `steps` events.
    private func swipeHeld(_ window: NSWindow, _ browser: BrowserWindowController, step: Int32, steps: Int) {
        let point = sidebarPoint(browser)
        sendSwipeScroll(window, at: point, dx: step / 2, phase: 1)
        for _ in 0..<steps { sendSwipeScroll(window, at: point, dx: step, phase: 2) }
    }

    private func release(_ window: NSWindow, _ browser: BrowserWindowController) {
        sendSwipeScroll(window, at: sidebarPoint(browser), dx: 0, phase: 4)
    }

    func waitPainted(_ tab: WebKitTab) async -> Bool {
        await waitUntil(timeout: 10) { !tab.state.isLoading && !tab.state.title.isEmpty }
    }

    /// Nothing of a push is left: the pane is empty and hidden, everything that moved is back at rest.
    private func assertClean(_ browser: BrowserWindowController, _ what: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        let c = browser.rootView.container
        XCTAssertFalse(c.hasSpacePush, "\(what): no push", file: file, line: line)
        XCTAssertFalse(c.hasSpacePreview, "\(what): no preview page", file: file, line: line)
        XCTAssertTrue(c.previewPane.isHidden, "\(what): pane hidden", file: file, line: line)
        XCTAssertEqual(c.previewPane.subviews.compactMap { $0 as? WKWebView }.count, 0, "\(what): no web view in the pane", file: file, line: line)
        XCTAssertEqual(c.spaceOutgoingOffset, 0, "\(what): leaving content back", file: file, line: line)
        XCTAssertEqual(c.spacePreviewOffset, 0, file: file, line: line)
        XCTAssertEqual(c.primaryPane.frame.origin.x, 0, "\(what): page pane at rest", file: file, line: line)
        XCTAssertEqual(c.splitView.frame.origin.x, 0, "\(what): split at rest", file: file, line: line)
        if let easel = c.hostedEasel { XCTAssertEqual(easel.frame.origin.x, 0, "\(what): easel at rest", file: file, line: line) }
        XCTAssertEqual(c.spacePushesBegun >= c.spacePreviewsBegun, true, file: file, line: line)
        XCTAssertEqual(c.spacePreviewsBegun, c.spacePreviewsEnded, "\(what): begin / end balanced", file: file, line: line)
        XCTAssertEqual(browser.spaceSlide.mode, .idle, "\(what): slide idle", file: file, line: line)
        XCTAssertFalse(browser.spaceSlide.hasClock, "\(what): no display link", file: file, line: line)
        XCTAssertEqual(browser.rootView.sidebar.swipeOffset, 0, file: file, line: line)
    }

    // MARK: Pixels

    private func isMostly(_ rgb: (Int, Int, Int), _ hex: String, tolerance: Int = 14) -> Bool {
        let v = Int(hex, radix: 16)!
        return abs(rgb.0 - ((v >> 16) & 255)) < tolerance && abs(rgb.1 - ((v >> 8) & 255)) < tolerance && abs(rgb.2 - (v & 255)) < tolerance
    }

    /// No pure-white pixel anywhere in the card (the paper face is 255, 253, 248; an empty web view is 255, 255, 255).
    private func assertNoWhite(_ rep: NSBitmapImageRep, _ browser: BrowserWindowController, _ what: String,
                               file: StaticString = #filePath, line: UInt = #line) throws {
        var whites = 0
        for yi in 0...8 {
            for xi in 0...16 {
                let c = try pixel(rep, browser, x: CGFloat(xi) / 16, y: CGFloat(yi) / 8)
                if c.0 >= 252 && c.1 >= 252 && c.2 >= 252 { whites += 1 }
            }
        }
        XCTAssertEqual(whites, 0, "\(what): no white in the card", file: file, line: line)
    }

    // MARK: 1. Wrap around

    /// Three Spaces: fingers left at the last go to the first, fingers right at the first go to the last, from the
    /// side the fingers move toward.
    func scenarioSwipeWrapsAtBothEndsWithTheTargetComingInFromTheFingersSide() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, all, tabs) = try await spaces(3)
        let c = browser.rootView.container
        let slide = browser.spaceSlide

        // First Space, fingers right: the last Space comes in from the left.
        swipeHeld(window, browser, step: 14, steps: 8)
        XCTAssertEqual(slide.targetSpaceID, all[2].id, "before the first is the last")
        XCTAssertLessThan(c.spacePreviewOffset, 0, "from the left, where the fingers go")
        XCTAssertGreaterThan(c.spaceOutgoingOffset, 0, "the old page leaves to the right")
        XCTAssertLessThan(slide.preview?.frame.minX ?? 1, 0, "the sidebar preview also comes from the left")
        XCTAssertTrue(isInPreview(tabs[2], browser))
        release(window, browser)
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, all[2].id)
        XCTAssertTrue(isInCard(tabs[2], browser))
        assertClean(browser, "wrapped back")

        // Last Space, fingers left: the first Space comes in from the right.
        swipeHeld(window, browser, step: -14, steps: 8)
        XCTAssertEqual(slide.targetSpaceID, all[0].id, "after the last is the first")
        XCTAssertGreaterThan(c.spacePreviewOffset, 0)
        XCTAssertLessThan(c.spaceOutgoingOffset, 0)
        XCTAssertGreaterThan(slide.preview?.frame.minX ?? -1, 0)
        release(window, browser)
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, all[0].id)
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .next)
        assertClean(browser, "wrapped forward")
    }

    /// `swipeTarget` for 1, 2, 3 and 4 Spaces, from every position.
    func scenarioSwipeTargetTable() async throws {
        let (browser, all, _) = try await spaces(4, loaded: false)
        for (index, space) in all.enumerated() {
            browser.switchToSpace(space.id)
            XCTAssertEqual(browser.swipeTarget(1)?.id, all[(index + 1) % 4].id)
            XCTAssertEqual(browser.swipeTarget(-1)?.id, all[(index + 3) % 4].id)
        }
        let workspace = browser.workspace
        browser.switchToSpace(all[0].id)
        try workspace.deleteSpace(all[3].id)
        try workspace.deleteSpace(all[2].id)
        XCTAssertEqual(browser.swipeTarget(1)?.id, all[1].id, "two Spaces: the other one")
        XCTAssertEqual(browser.swipeTarget(-1)?.id, all[1].id, "both ways")
        try workspace.deleteSpace(all[1].id)
        XCTAssertNil(browser.swipeTarget(1), "one Space: none")
        XCTAssertNil(browser.swipeTarget(-1))
    }

    /// Two Spaces: both directions lead to the other Space, and the push comes from the side the fingers move toward.
    func scenarioTwoSpacesBothDirectionsLeadToTheOtherFromTheGestureSide() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, all, tabs) = try await spaces(2)
        let c = browser.rootView.container
        let slide = browser.spaceSlide
        for (from, to, step, sign) in [(0, 1, Int32(-14), CGFloat(1)), (1, 0, Int32(-14), 1), (0, 1, Int32(14), -1), (1, 0, Int32(14), -1)] {
            XCTAssertEqual(browser.currentSpaceID, all[from].id)
            swipeHeld(window, browser, step: step, steps: 8)
            XCTAssertEqual(slide.targetSpaceID, all[to].id)
            XCTAssertEqual(c.spacePreviewOffset.sign, sign > 0 ? .plus : .minus, "page from the fingers' side (\(step))")
            XCTAssertEqual((slide.preview?.frame.minX ?? 0).sign, sign > 0 ? .plus : .minus, "sidebar preview from the same side")
            XCTAssertTrue(isInPreview(tabs[to], browser))
            release(window, browser)
            slide.advance(toFraction: 1)
            XCTAssertEqual(browser.currentSpaceID, all[to].id)
            assertClean(browser, "two Spaces \(from) -> \(to)")
        }
    }

    /// Two Spaces, fingers reversed through zero: the same Space comes in from the other side without being rebuilt
    /// or its page reparented again.
    func scenarioReversalThroughZeroWithTwoSpacesFlipsSidesWithoutRebuilding() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, all, tabs) = try await spaces(2)
        let c = browser.rootView.container
        let slide = browser.spaceSlide
        swipeHeld(window, browser, step: -10, steps: 4)
        XCTAssertGreaterThan(c.spacePreviewOffset, 0)
        let built = slide.previewsBuilt, begun = c.spacePreviewsBegun
        let point = sidebarPoint(browser)
        for _ in 0..<12 { sendSwipeScroll(window, at: point, dx: 10, phase: 2) }
        XCTAssertLessThan(c.spacePreviewOffset, 0, "now from the left")
        XCTAssertLessThan(slide.preview?.frame.minX ?? 1, 0)
        XCTAssertEqual(slide.targetSpaceID, all[1].id, "still the other Space")
        XCTAssertEqual(slide.previewsBuilt, built, "nothing rebuilt")
        XCTAssertEqual(c.spacePreviewsBegun, begun, "the page was not taken out and put in again")
        XCTAssertTrue(isInPreview(tabs[1], browser))
        sendSwipeScroll(window, at: point, dx: 0, phase: 8)
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, all[0].id)
        assertClean(browser, "reversed")
    }

    /// One Space: the rubber band, no push, nothing offset.
    func scenarioOneSpaceRubberBandsAndNeverPushes() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        _ = try await spaces(1, loaded: false)
        let browser = try browser
        for step in [Int32(-14), 14] {
            swipeHeld(window, browser, step: step, steps: 8)
            XCTAssertFalse(browser.rootView.container.hasSpacePush)
            XCTAssertNil(browser.spaceSlide.preview)
            let width = browser.rootView.sidebar.bounds.width
            let travel = CGFloat(Double(abs(step)) / 2 + Double(abs(step)) * 8)
            let expectedShift = SpaceSwipeModel.dampedPreviewProgress(travel: travel, width: width) * SpaceSwipeModel.rubberBand * width
            XCTAssertEqual(abs(browser.rootView.sidebar.swipeOffset), expectedShift, accuracy: 1)
            release(window, browser)
            browser.spaceSlide.advance(toFraction: 1)
            assertClean(browser, "one Space")
        }
    }

    /// There is no next / previous Space command or key; the Command Bar and the Space dots go to a named Space and
    /// slide from the side the Spaces' order gives, last to first included (nothing wraps there).
    func scenarioCommandAndDotSlidesFollowTheOrderEvenFromTheLastToTheFirst() async throws {
        let (browser, all, tabs) = try await spaces(3)
        let c = browser.rootView.container
        browser.switchToSpace(all[2].id)
        browser.switchToSpace(all[0].id, animated: true)
        XCTAssertLessThan(c.spacePreviewOffset, 0, "last to first: from the left (order), not wrapped")
        XCTAssertTrue(isInPreview(tabs[0], browser))
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, all[0].id)
        browser.switchToSpace(all[1].id, animated: true)
        XCTAssertGreaterThan(c.spacePreviewOffset, 0)
        browser.spaceSlide.advance(toFraction: 1)
        assertClean(browser, "order slides")
    }

    // MARK: 2. Warmed and prepared neighbours are the wrapped ones

    func scenarioWarmAndPreparedNeighboursAreTheWrappedOnes() async throws {
        SpaceWarming.preparesPreviewsUnderTests = true
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, all, tabs) = try await spaces(4, loaded: false)
        browser.warmNeighboursNow()
        XCTAssertEqual(browser.neighbourWarmIDs, Set([tabs[1].id, tabs[3].id]))
        XCTAssertNotNil(tabs[3].webView, "the last Space is the first one's neighbour")
        XCTAssertNil(tabs[2].webView, "two away stays unloaded")
        browser.spaceSlide.prepareNeighbours()
        XCTAssertEqual(browser.spaceSlide.prepared[-1]?.key.spaceID, all[3].id)
        XCTAssertEqual(browser.spaceSlide.prepared[1]?.key.spaceID, all[1].id)
        XCTAssertEqual(browser.spaceSlide.prepared.count, 2)
    }

    func scenarioTwoSpacesWarmAndPrepareTheOtherOnlyOnce() async throws {
        SpaceWarming.preparesPreviewsUnderTests = true
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, all, tabs) = try await spaces(2, loaded: false)
        let wakes = browser.warmWakeCount
        browser.warmNeighboursNow()
        browser.warmNeighboursNow()
        XCTAssertEqual(browser.neighbourWarmIDs, Set([tabs[1].id]))
        XCTAssertEqual(browser.warmWakeCount, wakes + 1, "one wake for the one other Space")
        browser.spaceSlide.prepareNeighbours()
        XCTAssertEqual(browser.spaceSlide.prepared.count, 1, "one preview, not two")
        XCTAssertEqual(browser.spaceSlide.previewsPrepared, 1)
        // The stock serves either side: a swipe to the left and one to the right both use it.
        for step in [Int32(-14), 14] {
            let used = browser.spaceSlide.preparedUsed
            swipeHeld(window, browser, step: step, steps: 6)
            XCTAssertEqual(browser.spaceSlide.preparedUsed, used + 1, "the stock was used (\(step))")
            XCTAssertEqual(browser.spaceSlide.targetSpaceID, all[1].id)
            sendSwipeScroll(window, at: sidebarPoint(browser), dx: 0, phase: 8)
            browser.spaceSlide.advance(toFraction: 1)
            browser.spaceSlide.prepareNeighbours()
            XCTAssertEqual(browser.spaceSlide.prepared.count, 1)
        }
    }

    // MARK: 3. The push

    /// A click slide at fractions: the target crosses the whole card from the edge, the old page leaves, both painted,
    /// no white anywhere, no reload, no second fade.
    func scenarioPushAtQuarterHalfAndThreeQuarters() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, all, tabs) = try await spaces(2)
        let c = browser.rootView.container
        browser.selectTab(id: tabs[0].id)
        let painted = await waitPainted(tabs[0])
        XCTAssertTrue(painted)
        let requests = fixtureServer.requestCount(matchingPath: "/push/page")
        for (to, from, sign) in [(1, 0, CGFloat(1)), (0, 1, CGFloat(-1))] {
            browser.switchToSpace(all[to].id, animated: true)
            XCTAssertTrue(isInPreview(tabs[to], browser))
            let widthNow = cardWidth(browser)
            XCTAssertEqual(c.spacePreviewOffset, sign * widthNow, accuracy: 1, "starts one card width away")
            for fraction in [0.25, 0.5, 0.75] as [CGFloat] {
                browser.spaceSlide.advance(toFraction: fraction)
                let p = c.spacePushProgress
                XCTAssertGreaterThan(p, 0)
                XCTAssertEqual(c.spacePreviewOffset, sign * (1 - p) * widthNow, accuracy: 1, "incoming at \(fraction)")
                XCTAssertEqual(c.spaceOutgoingOffset, -sign * p * widthNow, accuracy: 1, "outgoing at \(fraction)")
                XCTAssertEqual(c.previewPane.frame.minX - c.primaryPane.frame.minX, sign * widthNow, accuracy: 1, "one card width apart")
                XCTAssertEqual(c.previewPane.frame.width, widthNow, accuracy: 0.5, "never resized")
                XCTAssertEqual(c.primaryPane.frame.width, widthNow, accuracy: 0.5)
                let rep = try await composedWindow(window)
                // The leaving page holds the card's edge it is leaving toward; the target the other one.
                let leftColor = try pixel(rep, browser, x: 0.04, y: 0.5)
                let rightColor = try pixel(rep, browser, x: 0.96, y: 0.5)
                let (leftHex, rightHex) = sign > 0 ? (colors[from], colors[to]) : (colors[to], colors[from])
                if sign > 0 ? p < 0.95 : p > 0.05 { XCTAssertTrue(isMostly(leftColor, leftHex), "left edge at \(fraction): \(leftColor)") }
                if sign > 0 ? p > 0.05 : p < 0.95 { XCTAssertTrue(isMostly(rightColor, rightHex), "right edge at \(fraction): \(rightColor)") }
                try assertNoWhite(rep, browser, "push \(from)->\(to) at \(fraction)")
            }
            browser.spaceSlide.advance(toFraction: 1)
            XCTAssertEqual(browser.currentSpaceID, all[to].id)
            XCTAssertTrue(isInCard(tabs[to], browser))
            XCTAssertFalse(c.hasTabBlend, "no second fade")
            assertClean(browser, "landed \(to)")
            let rep = try await composedWindow(window)
            XCTAssertTrue(isMostly(try pixel(rep, browser, x: 0.5, y: 0.5), colors[to]), "the page fills the card")
        }
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/push/page"), requests, "no reload")
    }

    /// Zen damped ~1:3 drag preview: both the sidebar and the page card move by the damped preview shift in points,
    /// and letting go carries both the rest of the way together, landing in the same frame.
    func scenarioSwipeMovesTheCardOneToOneWithTheFingersAndSettlesBothTogether() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, all, tabs) = try await spaces(3)
        let c = browser.rootView.container
        swipeHeld(window, browser, step: -10, steps: 6)
        let sidebar = browser.rootView.sidebar
        let slide = browser.spaceSlide
        let p0 = abs(slide.progress)
        let expectedP0 = SpaceSwipeModel.dampedPreviewProgress(travel: browser.spaceSwipe.travel, width: sidebar.bounds.width)
        XCTAssertEqual(p0, expectedP0, accuracy: 0.002, "progress follows Zen's damped ~1:3 curve")
        XCTAssertGreaterThan(p0, 0.05)
        XCTAssertLessThan(p0, abs(browser.spaceSwipe.progress), "damped well below raw finger travel")
        let shift = p0 * sidebar.bounds.width
        XCTAssertEqual(-sidebar.swipeOffset, shift, accuracy: 0.5, "the sidebar's contents follow the damped preview")
        XCTAssertEqual(-c.spaceOutgoingOffset, shift, accuracy: 1, "the card's contents move the same damped number of points")
        XCTAssertEqual(c.spacePreviewOffset, cardWidth(browser) - shift, accuracy: 1, "the target is one card width beyond")
        XCTAssertLessThan(c.spacePushProgress, 0.2, "damped ~1:3, never raw 1:1")
        let c0 = c.spacePushProgress
        // More travel, still matching the damped preview curve.
        for _ in 0..<3 { sendSwipeScroll(window, at: sidebarPoint(browser), dx: -10, phase: 2) }
        XCTAssertEqual(-c.spaceOutgoingOffset, -sidebar.swipeOffset, accuracy: 1)
        let p1 = abs(slide.progress), card1 = c.spacePushProgress
        let token = try await evaluateJavaScript("document.getElementById('load-token').textContent", in: try XCTUnwrap(tabs[1].webView)) as? String
        XCTAssertNotNil(token)
        release(window, browser)
        XCTAssertEqual(slide.mode, .settling)
        XCTAssertGreaterThan(card1, c0)
        for fraction in [0.3, 0.6, 0.9] as [CGFloat] {
            slide.advance(toFraction: fraction)
            let p = abs(slide.progress), card = c.spacePushProgress
            XCTAssertGreaterThan(p, p1 - 0.001, "still heading out")
            // The two have covered the same share of what was left to go.
            XCTAssertEqual((card - card1) / (1 - card1), (p - p1) / (1 - p1), accuracy: 0.02, "together at \(fraction)")
            XCTAssertEqual(-sidebar.swipeOffset, p * sidebar.bounds.width, accuracy: 0.5, "on the nearest pixel")
            XCTAssertEqual(c.spacePreviewOffset, (1 - card) * cardWidth(browser), accuracy: 1)
        }
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, all[1].id)
        let after = try await evaluateJavaScript("document.getElementById('load-token').textContent", in: try XCTUnwrap(tabs[1].webView)) as? String
        XCTAssertEqual(token, after, "the same page instance: no reload")
        assertClean(browser, "gearing")
        // A short pull, held still, that springs back: both return to rest together.
        swipeHeld(window, browser, step: -4, steps: 4)
        let q0 = abs(slide.progress), cardQ = c.spacePushProgress
        XCTAssertEqual(-c.spaceOutgoingOffset, q0 * sidebar.bounds.width, accuracy: 1)
        try await Task.sleep(for: .milliseconds(150))
        release(window, browser)
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .cancelled)
        XCTAssertEqual(slide.mode, .settling)
        slide.advance(toFraction: 0.5)
        XCTAssertGreaterThan(abs(slide.progress), 0)
        XCTAssertEqual(c.spacePushProgress / cardQ, abs(slide.progress) / q0, accuracy: 0.03, "back together")
        slide.advance(toFraction: 1)
        assertClean(browser, "sprang back")
    }

    func scenarioPushTravelMapsWithPixelRoundingAndNeverOverlaps() {
        for scale in [1, 2, 3] as [CGFloat] {
            for width in [641.5, 1000, 1234.25] as [CGFloat] {
                for direction in [-1, 1] {
                    for i in 0...40 {
                        let o = WebViewHostContainerView.pushOffsets(progress: CGFloat(i) / 40, direction: direction, width: width, scale: scale)
                        XCTAssertEqual(o.incoming - o.outgoing, CGFloat(direction) * width, accuracy: 0.0001)
                        XCTAssertEqual(o.outgoing * scale, (o.outgoing * scale).rounded(), accuracy: 0.0001)
                    }
                }
            }
        }
        let nan = WebViewHostContainerView.pushOffsets(progress: .nan, direction: 1, width: 500)
        XCTAssertEqual(nan.outgoing, 0)
        XCTAssertEqual(WebViewHostContainerView.pushOffsets(progress: 5, direction: 1, width: 500).outgoing, -500)
    }

    // MARK: 4. Targets without a live page

    /// Easel, Note, start page / empty Space: their face crosses the card (never white, never empty); a Split View comes in
    /// live (2026-12-17),
    /// the leaving content (here a page, an Easel, a Split View) goes out; landing shows the real view.
    func scenarioNonPageTargetsPushThePaperFace() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, all, tabs) = try await spaces(5)
        let workspace = browser.workspace
        let c = browser.rootView.container
        let extra = workspace.openTab(url: pageURL(0), in: all[1], load: false)
        _ = try workspace.addToSplit(extra.id, joining: tabs[1].id, in: all[1])
        workspace.setSelectedItem(tabs[1].id, in: all[1])
        let easel = workspace.newEasel(in: all[2])
        workspace.setSelectedItem(easel.id, in: all[2])
        let note = try XCTUnwrap(workspace.newNote(in: all[3]))
        workspace.setSelectedItem(note.id, in: all[3])
        for item in workspace.items.values where item.spaceID == all[4].id { workspace.closeItem(item.id) }
        browser.switchToSpace(all[0].id)
        let wakes = browser.warmWakeCount
        let face: [(Int, String)] = [(1, "split"), (2, "easel"), (3, "note"), (4, "empty")]
        for (index, name) in face {
            browser.switchToSpace(all[0].id)
            browser.switchToSpace(all[index].id, animated: true)
            XCTAssertTrue(c.hasSpacePush, name)
            XCTAssertFalse(c.hasSpacePreview, "\(name): no live page")
            XCTAssertFalse(c.previewPane.isHidden, name)
            if name == "split" {
                // The pane woken by this claim: a picture of a web view that hasn't painted yet is white (on screen its
                // backdrop shows), so the check waits for it.
                let painted = await waitUntil(timeout: 10) {
                    c.spacePreviewSplitTabs.allSatisfy { ($0 as? WebKitTab).map { !$0.state.isLoading && $0.state.url != nil } ?? true }
                }
                XCTAssertTrue(painted, "split panes loaded")
                try await Task.sleep(for: .milliseconds(200))
            }
            browser.spaceSlide.advance(toFraction: 0.5)
            let width = cardWidth(browser)
            XCTAssertEqual(c.spacePreviewOffset, (1 - c.spacePushProgress) * width, accuracy: 1, name)
            let rep = try await composedWindow(window)
            let right = try pixel(rep, browser, x: 0.96, y: 0.5)
            // (Round 3 QA) An Easel's canvas and the start page are drawn on the paper, the rest on the card.
            let facePaper = name == "easel" || name == "empty"
            if name == "split" {
                // (2026-12-17, no pop-in) A Split View comes in live: its panes, not a face.
                XCTAssertEqual(c.previewSplit.superview, c.previewPane, "split: the push's own split comes in")
                XCTAssertEqual(c.previewSplit.panes.count, 2, "split: both panes")
            } else {
                XCTAssertTrue(isMostly(right, facePaper ? "F7F5EF" : "FFFDF8", tolerance: 6), "\(name): the target's own face comes in: \(right)")
            }
            try assertNoWhite(rep, browser, name)
            browser.spaceSlide.advance(toFraction: 1)
            XCTAssertEqual(browser.currentSpaceID, all[index].id)
            assertClean(browser, "landed on \(name)")
        }
        // (2026-12-17) Only the Split View's unloaded pane is woken (by the claim, as selecting it wakes it), once.
        XCTAssertEqual(browser.warmWakeCount - wakes, 1, "no page woken but the split's unloaded pane")
    }

    /// The leaving side can be an Easel, a Note or a Split View: it moves out too and returns to rest.
    func scenarioLeavingEaselNoteAndSplitViewMoveOut() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, all, tabs) = try await spaces(4, loaded: false)
        let workspace = browser.workspace
        let c = browser.rootView.container
        let easel = workspace.newEasel(in: all[0])
        workspace.setSelectedItem(easel.id, in: all[0])
        let note = try XCTUnwrap(workspace.newNote(in: all[2]))
        workspace.setSelectedItem(note.id, in: all[2])
        let extra = workspace.openTab(url: pageURL(3), in: all[3], load: false)
        _ = try workspace.addToSplit(extra.id, joining: tabs[3].id, in: all[3])
        workspace.setSelectedItem(tabs[3].id, in: all[3])
        browser.switchToSpace(all[0].id)
        let hosted = try XCTUnwrap(c.hostedEasel, "a Sketchbook is on screen")
        browser.switchToSpace(all[1].id, animated: true)
        browser.spaceSlide.advance(toFraction: 0.5)
        XCTAssertEqual(hosted.frame.origin.x, c.spaceOutgoingOffset, accuracy: 0.5)
        XCTAssertLessThan(hosted.frame.origin.x, -100, "the Sketchbook left with the push")
        XCTAssertEqual(hosted.frame.width, cardWidth(browser), accuracy: 0.5, "never resized")
        browser.spaceSlide.advance(toFraction: 1)
        assertClean(browser, "easel left")
        // A Note on screen, going on.
        browser.switchToSpace(all[2].id)
        let editor = try XCTUnwrap(c.hostedEasel, "the Note editor is on screen")
        browser.switchToSpace(all[3].id, animated: true)
        browser.spaceSlide.advance(toFraction: 0.5)
        XCTAssertLessThan(editor.frame.origin.x, -100)
        browser.spaceSlide.advance(toFraction: 1)
        assertClean(browser, "note left")
        // A Split View on screen (the target is a Split View too).
        XCTAssertTrue(c.isShowingSplit)
        browser.switchToSpace(all[0].id, animated: true)
        browser.spaceSlide.advance(toFraction: 0.5)
        XCTAssertGreaterThan(abs(c.splitView.frame.origin.x), 100, "the Split View left too (towards the first Space: to the right)")
        XCTAssertEqual(c.splitView.frame.width, cardWidth(browser), accuracy: 0.5)
        browser.spaceSlide.advance(toFraction: 1)
        assertClean(browser, "split left")
    }

    // MARK: 5. Reduce Motion

    func scenarioReduceMotionSwitchesAtOnceWithNoPush() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light", "--reduce-motion"])
        let (browser, all, tabs) = try await spaces(3)
        browser.switchToSpace(all[1].id, animated: true)
        XCTAssertFalse(browser.spaceSlide.isActive)
        XCTAssertEqual(browser.currentSpaceID, all[1].id)
        assertClean(browser, "click")
        // A swipe that wraps lands at once on release.
        swipeHeld(window, browser, step: -14, steps: 14)
        release(window, browser)
        XCTAssertEqual(browser.currentSpaceID, all[2].id)
        swipeHeld(window, browser, step: -14, steps: 14)
        release(window, browser)
        XCTAssertEqual(browser.currentSpaceID, all[0].id, "wrapped")
        XCTAssertTrue(isInCard(tabs[0], browser))
        assertClean(browser, "swipes")
    }

    // MARK: 6. Interruptions

    func scenarioInterruptionsLeaveNothingOffsetOrHidden() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, all, tabs) = try await spaces(3)
        let c = browser.rootView.container
        func begin(_ index: Int = 1) {
            browser.switchToSpace(all[index].id, animated: true)
            browser.spaceSlide.advance(toFraction: 0.4)
        }
        /// `assertClean`, and nothing of a live preview is left: no tab protected as previewed, every backdrop given back.
        func assertNothingLeft(_ what: String) async {
            assertClean(browser, what)
            XCTAssertTrue(browser.previewedItemIDs.isEmpty, "\(what): nothing protected as previewed")
            for tab in tabs {
                let cleared = await waitUntil(timeout: 2) { tab.webView?.hasBackdrop != true }
                XCTAssertTrue(cleared, "\(what): backdrop given back")
            }
        }
        // a) The opposite request while settling: the first lands, the second pushes back.
        begin()
        XCTAssertTrue(isInPreview(tabs[1], browser))
        browser.switchToSpace(all[0].id, animated: true)
        XCTAssertEqual(browser.currentSpaceID, all[1].id)
        XCTAssertTrue(isInPreview(tabs[0], browser))
        XCTAssertEqual(c.previewPane.subviews.compactMap { $0 as? WKWebView }.count, 1, "one page in the pane, never two")
        XCTAssertTrue(isInCard(tabs[1], browser))
        XCTAssertEqual(c.spacePreviewOffset, -cardWidth(browser), accuracy: 1, "starts from the left edge")
        browser.spaceSlide.advance(toFraction: 1)
        await assertNothingLeft("reversed request")
        // b) A key lands it.
        begin()
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, keyCode: 17, in: window))
        XCTAssertEqual(browser.currentSpaceID, all[1].id)
        XCTAssertTrue(isInCard(tabs[1], browser))
        XCTAssertNil(tabs[0].webView?.window, "the old page left the window")
        browser.commandBar.dismiss()
        await assertNothingLeft("key")
        browser.switchToSpace(all[0].id)
        // c) Collapse.
        begin()
        browser.rootView.setSidebarCollapsed(true, animated: false)
        browser.spaceSlide.finishNow()
        await assertNothingLeft("collapse")
        browser.rootView.setSidebarCollapsed(false, animated: false)
        browser.switchToSpace(all[0].id)
        // d) An overlay.
        begin()
        browser.showSpaceEditor(editing: nil)
        browser.spaceSlide.finishNow()
        browser.dismissOverlay()
        await assertNothingLeft("overlay")
        browser.switchToSpace(all[0].id)
        // e) A second swipe while the first settles lands it first (wrapping from the last).
        swipeHeld(window, browser, step: 14, steps: 14)
        release(window, browser)
        browser.spaceSlide.advance(toFraction: 0.3)
        XCTAssertEqual(browser.spaceSlide.mode, .settling)
        swipeHeld(window, browser, step: 14, steps: 4)
        XCTAssertEqual(browser.currentSpaceID, all[2].id, "the first landed")
        sendSwipeScroll(window, at: sidebarPoint(browser), dx: 0, phase: 8)
        browser.spaceSlide.advance(toFraction: 1)
        await assertNothingLeft("second swipe cancelled")
        browser.switchToSpace(all[0].id)
        // f) The target Space is deleted mid push.
        begin(2)
        XCTAssertTrue(c.hasSpacePreview)
        try browser.workspace.deleteSpace(all[2].id)
        XCTAssertEqual(browser.currentSpaceID, all[0].id)
        await assertNothingLeft("deleted target")
        // g) The window closes mid push.
        let extra = try XCTUnwrap(AereAppController.shared.openBrowserWindow())
        let extraWindow = try XCTUnwrap(extra.window)
        extraWindow.contentView?.layoutSubtreeIfNeeded()
        extra.switchToSpace(all[0].id)
        extra.switchToSpace(all[1].id, animated: true)
        extra.spaceSlide.advance(toFraction: 0.5)
        extraWindow.close()
        XCTAssertFalse(extra.rootView.container.hasSpacePush, "window close ended the push")
        XCTAssertFalse(extra.rootView.container.hasSpacePreview, "and the preview")
        XCTAssertNil(tabs[1].webView?.window ?? nil)
    }

    // MARK: 7. Cost

    /// Per-frame cost of `apply` (sidebar, preview, look blends, the card's two panes) with a page target and with an
    /// Easel target, and proof that no web view is resized or laid out again by the push.
    func scenarioMetricPerFrameCostOfThePush() async throws {
        let (browser, all, tabs) = try await spaces(3)
        let c = browser.rootView.container
        let workspace = browser.workspace
        let easel = workspace.newEasel(in: all[2])
        workspace.setSelectedItem(easel.id, in: all[2])
        func run(_ label: String, from: Int = 0, to index: Int) {
            browser.switchToSpace(all[from].id)
            let sizeChanges = c.contentFrameChangeCount
            browser.switchToSpace(all[index].id, animated: true)
            var worst = 0.0, total = 0.0, frames = 0
            var wall = 0.0
            for i in 1...30 {
                let start = DispatchTime.now().uptimeNanoseconds
                browser.spaceSlide.advance(toFraction: CGFloat(i) / 31)
                wall += Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                let ms = browser.spaceSlide.lastStepSeconds * 1000
                worst = max(worst, ms); total += ms; frames += 1
            }
            XCTAssertEqual(c.contentFrameChangeCount, sizeChanges, "\(label): no pane was resized by the push")
            browser.spaceSlide.advance(toFraction: 1)
            print(String(format: "SPACE-PUSH-METRIC %@ frames=%d apply_mean_ms=%.3f apply_max_ms=%.3f advance_wall_mean_ms=%.3f size_changes=%d",
                         label, frames, total / Double(frames), worst, wall / Double(frames), c.contentFrameChangeCount - sizeChanges))
            XCTAssertLessThan(total / Double(frames), 2.0, "\(label): the push step stays far under a frame")
        }
        run("page-target", to: 1)
        run("easel-target", to: 2)
        run("easel-leaving", from: 2, to: 0)
        _ = tabs
    }
}

@testable import Aere_Browser
import AppKit
import CoreGraphics
import Darwin
import Foundation
import QuartzCore
import WebKit
import XCTest

/// (PiP build 2026-12-08, lessons #964–#969; docs/features/pip-zen-2026-12-08.md "Build") The owner's two reports,
/// driven the way macOS delivers them:
///
/// - "The two-finger gesture doesn't work unless the mouse hovers first": the window server addresses a scroll or a
///   pinch to the window it last saw under the pointer (and keeps a scroll on the window it began in). A panel that
///   appeared under a still pointer is not that window, so the events are built here ADDRESSED TO THE BROWSER WINDOW
///   (window number + window-local location, as real ones are) at a screen point over the panel's card, and go
///   through `NSApp.sendEvent` (the path real events take, local monitors included). No hover, no mouse move first.
/// - "YouTube's search bar / history shows in the PiP": the panel must hold only WebKit's video, never the page.
///
/// These tests use only API that existed before the build (they were run against the old controller to show that
/// they fail there; see the doc's "Evidence").
extension MediaE2ETests {
    // MARK: - First contact: scroll

    /// The first two-finger scroll over the panel moves the panel (and its momentum stays with it); the page behind,
    /// which the event was addressed to, never scrolls and gets no wheel event. A later scroll where the panel no
    /// longer is reaches the page as usual.
    func testMiniplayerFirstTwoFingerScrollOverThePanelMovesItNotThePage() async throws {
        let env = try await firstContactStart()
        defer { firstContactFinish() }
        let panel = env.auto.miniplayer.panel
        let point = try placePageUnderPanel(env)
        XCTAssertEqual(panel.dockedCorner, .bottomRight)
        let frameBefore = panel.frame
        let before = try await routingPageState(env.pageWV)
        // Every move of the panel with who moved it, printed when it ends where it began.
        var moves: [String] = []
        let moveObserver = NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: panel,
                                                                  queue: nil) { _ in
            MainActor.assumeIsolated {
                let stack = Thread.callStackSymbols.prefix(14).dropFirst(2).map {
                    $0.split(separator: " ", omittingEmptySubsequences: true).dropFirst(3).prefix(1).joined()
                }.joined(separator: " < ")
                moves.append("\(String(format: "%.3f", ProcessInfo.processInfo.systemUptime)) \(panel.frame.origin) " +
                             "corner=\(String(describing: panel.dockedCorner)) via \(stack)")
            }
        }
        defer { NotificationCenter.default.removeObserver(moveObserver) }

        let visible = panel.activeScreenVisibleFrame()
        let stepX = -Int32(max(80, visible.width / 8))
        let stepY = -Int32(max(80, visible.height / 6))
        var t = ProcessInfo.processInfo.systemUptime
        func send(_ dx: Int32, _ dy: Int32, _ phase: MiniplayerTestEvents.Phase, _ momentum: MiniplayerTestEvents.Momentum = .none) {
            t += 0.012
            guard let event = MiniplayerTestEvents.scroll(at: point, to: env.window, dx: dx, dy: dy, phase: phase,
                                                          momentum: momentum, timestamp: t) else {
                return XCTFail("Could not make a scroll event")
            }
            XCTAssertTrue(MiniplayerTestEvents.isAddressed(event, to: env.window, at: point),
                          "The event is addressed to the browser window, as the window server does")
            NSApp.sendEvent(event)
        }
        send(0, 0, .began)
        for _ in 0..<6 { send(stepX, stepY, .changed) }
        send(0, 0, .ended)
        let frameAtEnd = panel.frame
        // The momentum tail arrives where the fingers were (over the page now: the panel moved away): still the
        // panel's gesture.
        send(40, 40, .none, .begin)
        send(80, 80, .none, .continue)
        send(0, 0, .none, .end)
        try await Task.sleep(for: .milliseconds(500))

        let after = try await routingPageState(env.pageWV)
        print("MINIPLAYER-ROUTING scroll: corner=\(String(describing: panel.dockedCorner)) frame \(frameBefore) → \(panel.frame) " +
              "page before \(before) after \(after)")
        XCTAssertEqual(panel.dockedCorner, .topLeft, "The first two-finger scroll over the panel moves it (no hover first)")
        if panel.frame.origin == frameBefore.origin {
            print("MINIPLAYER-ROUTING-MOVES at end \(frameAtEnd.origin), \(moves.count) moves:\n" + moves.joined(separator: "\n"))
        }
        XCTAssertNotEqual(panel.frame.origin, frameBefore.origin, "The panel moved")
        XCTAssertEqual(after.scrollY, before.scrollY, "The page behind the panel never scrolls")
        XCTAssertEqual(after.wheel, before.wheel, "The page behind the panel got no wheel event")
        XCTAssertEqual(env.pageWV.magnification, 1, accuracy: 0.001)

        // Where the panel no longer is, a new scroll is the page's.
        send(0, 0, .began)
        for _ in 0..<4 { send(0, -60, .changed) }
        send(0, 0, .ended)
        let reached = await waitUntilAsync(timeout: 3) {
            ((try? await self.routingPageState(env.pageWV))?.wheel ?? 0) > before.wheel
        }
        XCTAssertTrue(reached, "A scroll that isn't over the panel still reaches the page")
    }

    // MARK: - First contact: pinch

    /// (2026-12-12) Pinch-to-resize was removed: a pinch over the panel is still taken by it (the page behind, the
    /// event's window, is never magnified) and leaves its size alone.
    func testMiniplayerFirstPinchOverThePanelNeitherResizesItNorZoomsThePage() async throws {
        let env = try await firstContactStart()
        defer { firstContactFinish() }
        let panel = env.auto.miniplayer.panel
        let point = try placePageUnderPanel(env)
        let widthBefore = panel.frame.width
        let before = try await routingPageState(env.pageWV)

        func send(_ amount: Double, _ phase: MiniplayerTestEvents.Phase) {
            guard let event = MiniplayerTestEvents.magnify(amount, phase: phase, at: point, to: env.window) else {
                return XCTFail("Could not make a magnify event")
            }
            XCTAssertTrue(MiniplayerTestEvents.isAddressed(event, to: env.window, at: point))
            NSApp.sendEvent(event)
        }
        send(0, .began)
        for _ in 0..<3 { send(0.12, .changed) }
        send(0, .ended)
        try await Task.sleep(for: .milliseconds(400))

        let after = try await routingPageState(env.pageWV)
        print("MINIPLAYER-ROUTING pinch: width \(widthBefore) → \(panel.frame.width) magnification=\(env.pageWV.magnification) " +
              "page before \(before) after \(after)")
        XCTAssertEqual(panel.frame.width, widthBefore, accuracy: 0.5, "A pinch over the panel doesn't resize it")
        XCTAssertEqual(env.pageWV.magnification, 1, accuracy: 0.001, "The page behind the panel is never magnified")
        XCTAssertEqual(after.scale, 1, accuracy: 0.001, "The page's visual viewport is never zoomed")
        XCTAssertEqual(after.gestures, before.gestures, "The page got no gesture event")
        XCTAssertEqual(after.wheel, before.wheel, "The page got no (ctrl-)wheel event")
    }

    // MARK: - Only the video

    /// A page with a fixed overlay and an open search-suggestions dropdown over its playing video (the owner's
    /// YouTube case): the panel holds WebKit's video container and no web view, so nothing of the page can show; the
    /// page is never written to, resized or scrolled, keeps its focus and its open dropdown, keeps playing, and Back
    /// to Tab returns it exactly as it was. No window other than the panel ever appears.
    func testMiniplayerShowsOnlyTheVideoOverOverlaysAndAnOpenDropdown() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerVideoOnlySpikeRoutes()
        AutoPictureInPicture.useNativePiP = false
        AereSettings.shared.setAutoPictureInPicture(true)
        defer { AereSettings.shared.setAutoPictureInPicture(false) }
        let browser = try browser
        let auto = browser.autoPictureInPicture
        let windowsBefore = Self.ownWindowNumbers()

        let tab = try await openTabAndWait(fixtureURL("/media/spike/overlay"))
        let wv = try webView(of: tab)
        try await startSpikePlayback(tab, wv)
        try await openSuggestions(wv)
        let geometry = try await spikeGeometry(wv)
        let visibilities = try await evaluateJavaScript("__sp.visibilities()", in: wv) as? String ?? ""
        _ = try await evaluateJavaScript("window.__sp.arm()", in: wv)
        let armed = await waitUntilAsync(timeout: 3) {
            ((try? await self.evaluateJavaScript("window.__sp.armed", in: wv)) as? Bool) == true
        }
        XCTAssertTrue(armed)

        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let presented = await waitUntil(timeout: 8) { auto.miniplayer.isPresented }
        XCTAssertTrue(presented, "Leaving the playing tab opens the miniplayer")
        let panel = auto.miniplayer.panel
        let views = Self.descendants(of: try XCTUnwrap(panel.contentView))
        let names = views.map { NSStringFromClass(type(of: $0)) }
        XCTAssertFalse(views.contains { $0 is WKWebView }, "No web view in the panel: no page content can show (\(Set(names).sorted()))")
        XCTAssertTrue(names.contains("WebVideoViewContainer"), "WebKit's video container is in the panel: \(Set(names).sorted())")
        XCTAssertFalse(wv.window === panel, "The page's web view is not in the panel")

        // The container shows something (WebKit's remote video layer) and fills the panel, also after a resize.
        let container = try XCTUnwrap(views.first { NSStringFromClass(type(of: $0)) == "WebVideoViewContainer" })
        let hasVideoLayer = await waitUntil(timeout: 3) {
            Self.allLayers(container.layer).contains { layer in
                NSStringFromClass(type(of: layer)).contains("LayerHost")
                    && layer.responds(to: NSSelectorFromString("contextId"))
                    && (layer.value(forKey: "contextId") as? NSNumber)?.uint32Value ?? 0 != 0
            }
        }
        func assertFills(_ view: NSView, _ message: String) {
            let size = panel.viewportContainer.bounds.size
            XCTAssertEqual(view.frame.width, size.width, accuracy: 0.5, message)
            XCTAssertEqual(view.frame.height, size.height, accuracy: 0.5, message)
        }
        XCTAssertTrue(hasVideoLayer, "WebKit's video layer is in the panel: \(Self.layerNames(container.layer))")
        assertFills(container, "The video fills the panel")
        let widthBefore = panel.viewportContainer.bounds.width
        let otherWidth: CGFloat = abs(widthBefore - 480) > 20 ? 480 : 400
        panel.resizeViewport(width: otherWidth)
        let resized = await waitUntil(timeout: 3) { abs(panel.viewportContainer.bounds.width - otherWidth) < 1 }
        XCTAssertTrue(resized, "The panel took its new size: \(widthBefore) → \(panel.viewportContainer.bounds.width)")
        assertFills(container, "The video follows a panel resize")

        let p1 = try await spikePlayback(wv)
        try await Task.sleep(for: .milliseconds(1500))
        let p2 = try await spikePlayback(wv)
        XCTAssertGreaterThan(p2.time, p1.time + 0.8, "Plays while shown in the panel (\(p1) → \(p2))")
        XCTAssertFalse(p2.paused)
        XCTAssertGreaterThan(p2.decoded, p1.decoded + 15, "Frames keep being decoded in the panel (\(p1) → \(p2))")
        let during = try await spikeJSON("JSON.stringify(__sp.report())", in: wv)
        print("MINIPLAYER-VIDEO-ONLY during: \(during) playback \(p1) → \(p2)")
        XCTAssertEqual(during["mutations"] as? [String] ?? ["unreadable"], [], "Nothing written into the page")
        XCTAssertEqual(during["resizes"] as? Int, 0, "The page is never resized")
        XCTAssertEqual(during["active"] as? String, "search", "The page keeps its focused field")
        let open = try await evaluateJavaScript("document.getElementById('suggest').classList.contains('open')", in: wv) as? Bool
        XCTAssertEqual(open, true, "The page's own dropdown is left as it was (it just isn't shown)")
        let extra = Self.ownWindowNumbers().subtracting(windowsBefore).subtracting([panel.windowNumber])
        XCTAssertEqual(Self.onScreen(extra), [], "No window other than the panel is on screen for this process")
        XCTAssertFalse(NSApp.windows.contains { NSStringFromClass(type(of: $0)).contains("PIP") }, "No system PiP window")

        XCTAssertTrue(driver.pressElement(identifier: "aere.miniplayerBackToTabButton", in: panel))
        let back = await waitUntil(timeout: 5) { browser.selectedTabID == tab.id && wv.window === window && !panel.isVisible }
        XCTAssertTrue(back, "Back to Tab shows the tab and the panel goes")
        let inline = await waitUntilAsync(timeout: 5) { (try? await self.spikePlayback(wv))?.mode == "inline" }
        XCTAssertTrue(inline, "The video is inline again")
        try await Task.sleep(for: .milliseconds(500))
        let afterGeometry = try await spikeGeometry(wv)
        XCTAssertEqual(afterGeometry.video, geometry.video, "Same video box after the round trip")
        XCTAssertEqual(afterGeometry.scrollY, geometry.scrollY)
        XCTAssertEqual(afterGeometry.innerWidth, geometry.innerWidth)
        let visibilitiesAfter = try await evaluateJavaScript("__sp.visibilities()", in: wv) as? String
        XCTAssertEqual(visibilitiesAfter, visibilities, "Every element's visibility is as before")
        let afterPlayback = try await spikePlayback(wv)
        XCTAssertFalse(afterPlayback.paused, "Still playing after the return")
        XCTAssertGreaterThanOrEqual(afterPlayback.time, p2.time)
        let report = try await spikeJSON("JSON.stringify(__sp.report())", in: wv)
        print("MINIPLAYER-VIDEO-ONLY after return: \(report)")
        XCTAssertEqual(report["mutations"] as? [String] ?? ["unreadable"], [])
        XCTAssertEqual(report["resizes"] as? Int, 0)
        XCTAssertEqual(report["active"] as? String, "search", "Focus kept through the round trip")
        XCTAssertEqual(Self.onScreen(Self.ownWindowNumbers().subtracting(windowsBefore).subtracting([panel.windowNumber])), [])
    }

    // MARK: - Helpers

    struct FirstContactEnv {
        let window: NSWindow
        let browser: BrowserWindowController
        let auto: AutoPictureInPicture
        let video: BrowserTabHandle
        let videoWV: WKWebView
        let page: BrowserTabHandle
        let pageWV: WKWebView
    }

    /// A playing video popped out into the miniplayer over a tall, scrollable page that counts its wheel and
    /// gesture events.
    func firstContactStart() async throws -> FirstContactEnv {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerVideoOnlySpikeRoutes()
        registerFirstContactRoutes()
        AutoPictureInPicture.useNativePiP = false
        AereSettings.shared.setAutoPictureInPicture(true)
        let browser = try browser
        let auto = browser.autoPictureInPicture
        let video = try await openTabAndWait(fixtureURL("/media/spike/overlay"))
        let videoWV = try webView(of: video)
        try await startSpikePlayback(video, videoWV)
        let page = try await openTabAndWait(fixtureURL("/media/routing/tall"))
        let pageWV = try webView(of: page)
        let presented = await waitUntil(timeout: 8) { auto.miniplayer.isPresented }
        XCTAssertTrue(presented, "Leaving the playing tab opens the miniplayer")
        return FirstContactEnv(window: window, browser: browser, auto: auto, video: video, videoWV: videoWV, page: page,
                               pageWV: pageWV)
    }

    func firstContactFinish() {
        AereSettings.shared.setAutoPictureInPicture(false)
    }

    func registerFirstContactRoutes() {
        fixtureServer.registerRoute("/media/routing/tall") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Routing Page</title>
            <style>body { margin: 0; background: #f4f4f4; } .tall { height: 8000px; background: linear-gradient(#fff, #bbb); }</style>
            </head><body><div class="tall"></div>
            <script>
              window.__rt = { wheel: 0, gestures: 0 };
              addEventListener('wheel', () => { window.__rt.wheel++; }, { passive: true });
              for (const type of ['gesturestart', 'gesturechange', 'gestureend']) {
                addEventListener(type, () => { window.__rt.gestures++; });
              }
            </script></body></html>
            """)
        }
    }

    struct RoutingPageState: Equatable, CustomStringConvertible {
        var scrollY: Double, wheel: Int, gestures: Int, scale: Double
        var description: String { "scrollY=\(scrollY) wheel=\(wheel) gestures=\(gestures) scale=\(scale)" }
    }

    func routingPageState(_ wv: WKWebView) async throws -> RoutingPageState {
        let raw = try await evaluateJavaScript("""
            JSON.stringify({ y: scrollY, w: window.__rt.wheel, g: window.__rt.gestures,
              s: window.visualViewport ? visualViewport.scale : 1 })
            """, in: wv) as? String ?? "{}"
        let d = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] ?? [:]
        return RoutingPageState(scrollY: (d["y"] as? NSNumber)?.doubleValue ?? -1, wheel: d["w"] as? Int ?? -1,
                                gestures: d["g"] as? Int ?? -1, scale: (d["s"] as? NSNumber)?.doubleValue ?? -1)
    }

    /// The panel's card centre on screen.
    func miniplayerCardCenter(_ panel: MiniplayerPanel) -> NSPoint {
        panel.contentView?.layoutSubtreeIfNeeded()
        let card = panel.cardView
        let inWindow = card.convert(NSPoint(x: card.bounds.midX, y: card.bounds.midY), to: nil)
        return panel.convertPoint(toScreen: inWindow)
    }

    /// Moves the browser window (not the panel) so that the page's web view lies under the panel's card, as when the
    /// panel floats over the page the user is reading. Returns the card's centre on screen.
    @discardableResult
    func placePageUnderPanel(_ env: FirstContactEnv) throws -> NSPoint {
        let panel = env.auto.miniplayer.panel
        let target = miniplayerCardCenter(panel)
        let webRect = env.window.convertToScreen(env.pageWV.convert(env.pageWV.bounds, to: nil))
        var origin = env.window.frame.origin
        origin.x += target.x - webRect.midX
        origin.y += target.y - webRect.midY
        env.window.setFrameOrigin(origin)
        env.window.contentView?.layoutSubtreeIfNeeded()
        let point = miniplayerCardCenter(panel)
        XCTAssertEqual(point.x, target.x, accuracy: 0.5, "The panel stayed where it was")
        XCTAssertEqual(point.y, target.y, accuracy: 0.5)
        let local = env.window.convertPoint(fromScreen: point)
        let hit = env.window.contentView?.hitTest(local) // the content view's superview is in window coordinates
        XCTAssertTrue(hit.map { $0 === env.pageWV || $0.isDescendant(of: env.pageWV) } ?? false,
                      "The page's web view is under the panel in the browser window (hit \(String(describing: hit)))")
        return point
    }
}

/// Builds scroll and magnify events as the window server delivers them: at a screen location and ADDRESSED to a
/// window (its number, and a window-local location), so `NSApp.sendEvent` dispatches them to that window.
@MainActor
enum MiniplayerTestEvents {
    enum Phase: Int64 { case none = 0, began = 1, changed = 2, ended = 4, cancelled = 8, mayBegin = 128 }
    enum Momentum: Int64 { case none = 0, begin = 1, `continue` = 2, end = 3 }

    private typealias SetWindowLocation = @convention(c) (CGEvent, CGPoint) -> Void
    /// CoreGraphics' window-local location of an event (top-left origin), what `NSEvent.locationInWindow` reads.
    private static let setWindowLocation: SetWindowLocation? = dlsym(UnsafeMutableRawPointer(bitPattern: -2),
                                                                      "CGEventSetWindowLocation")
        .map { unsafeBitCast($0, to: SetWindowLocation.self) }
    /// The window an event is addressed to (what `NSEvent.windowNumber` reads).
    private static let windowNumberField = CGEventField(rawValue: 51)

    static func address(_ cg: CGEvent, at screen: NSPoint, to window: NSWindow?) {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        cg.location = CGPoint(x: screen.x, y: primaryHeight - screen.y)
        guard let window, let field = windowNumberField, let setWindowLocation else { return }
        cg.setIntegerValueField(field, value: Int64(window.windowNumber))
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
        let local = window.convertPoint(fromScreen: screen)
        setWindowLocation(cg, CGPoint(x: local.x, y: window.frame.height - local.y))
    }

    static func scroll(at screen: NSPoint, to window: NSWindow?, dx: Int32, dy: Int32, phase: Phase,
                       momentum: Momentum = .none, continuous: Bool = true,
                       timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime) -> NSEvent? {
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: continuous ? .pixel : .line, wheelCount: 2,
                               wheel1: dy, wheel2: dx, wheel3: 0) else { return nil }
        address(cg, at: screen, to: window)
        cg.timestamp = CGEventTimestamp(max(0, timestamp) * 1_000_000_000)
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: continuous ? 1 : 0)
        if continuous {
            cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(dy))
            cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(dx))
            if let inverted = CGEventField(rawValue: 137) { cg.setIntegerValueField(inverted, value: 1) }
        }
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase.rawValue)
        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum.rawValue)
        return NSEvent(cgEvent: cg)
    }

    static func magnify(_ amount: Double, phase: Phase, at screen: NSPoint, to window: NSWindow?) -> NSEvent? {
        guard let cg = CGEvent(source: nil), let type = CGEventType(rawValue: 29) else { return nil }
        cg.type = type
        address(cg, at: screen, to: window)
        if let subtype = CGEventField(rawValue: 110), let magnification = CGEventField(rawValue: 113) {
            cg.setIntegerValueField(subtype, value: 8)
            cg.setDoubleValueField(magnification, value: amount)
        }
        if phase != .none, let phaseField = CGEventField(rawValue: 132) {
            cg.setIntegerValueField(phaseField, value: phase.rawValue)
        }
        guard let event = NSEvent(cgEvent: cg), event.type == .magnify else { return nil }
        return event
    }

    /// The event reaches `window` at `screen` (what the window server would have sent).
    static func isAddressed(_ event: NSEvent, to window: NSWindow, at screen: NSPoint) -> Bool {
        guard event.window === window else { return false }
        let expected = window.convertPoint(fromScreen: screen)
        return abs(event.locationInWindow.x - expected.x) < 1 && abs(event.locationInWindow.y - expected.y) < 1
    }
}

@testable import Aere_Browser
import AppKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import ObjectiveC
import QuartzCore
import WebKit
import XCTest

/// (PiP research 2026-12-08, lessons #950–#969; docs/features/pip-zen-2026-12-08.md) Spike measurements for showing
/// ONLY the video in the miniplayer panel. A fixture page puts a fixed red overlay and a green "search suggestions"
/// dropdown (opened on focus and left open, as YouTube's) over its video, and watches itself from the page world.
///
/// - A (`VideoOnlyPresentation`): WebKit's own video container in our panel; the web view never moves.
/// - B (`VideoOnlyStyleSheet`): now the controller's fallback, tested in `MediaE2ETests+MiniplayerVideoOnly.swift`.
///
/// Safety: A's interception is installed and verified before any presentation request, every unclaimed
/// presentation is swallowed under the test host, and each test asserts that no window other than our own panel
/// appeared for this process (CGWindowList, no images, so no Screen Recording prompt).
extension MediaE2ETests {
    // MARK: - Runtime names

    /// Every private name A and B use exists on this macOS, and A's swizzle installs and verifies.
    func testVideoOnlySpikeRuntimeNamesAndInstall() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let a = VideoOnlyPresentation.availability()
        let b = VideoOnlyStyleSheet.availability()
        print("VIDEO-ONLY-SPIKE runtime: os=\(ProcessInfo.processInfo.operatingSystemVersionString) A=\(a) B=\(b)")
        for (cls, names) in [
            ("PIPViewController", ["presentViewControllerAsPictureInPicture:", "presentViewControllerAsPictureInPicture:completionHandler:",
                                   "dismissViewController:", "delegate", "setPlaying:", "updatePlaybackStateUsingBlock:",
                                   "setReplacementRect:", "setReplacementWindow:", "panel"]),
            ("WebVideoPresentationInterfaceMacObjC", ["setUpPIPForVideoView:withFrame:inWindow:", "enterPIP", "exitPIP",
                                                     "pipDidClose:", "pipShouldClose:", "pipActionPlay:", "pipActionPause:",
                                                     "pipActionStop:", "boundsDidChangeForVideoViewContainer:"]),
            ("WebVideoViewContainer", ["resizeWithOldSuperviewSize:", "viewDidMoveToSuperview"]),
            ("WKLayerHostView", ["contextID", "makeBackingLayer"]),
            ("_WKUserStyleSheet", ["initWithSource:forWKWebView:forMainFrameOnly:includeMatchPatternStrings:excludeMatchPatternStrings:baseURL:level:contentWorld:"]),
            ("WKUserContentController", ["_addUserStyleSheet:", "_removeUserStyleSheet:"]),
            ("WKWebView", ["_isPictureInPictureActive", "_togglePictureInPicture", "closeAllMediaPresentations:"]),
        ] {
            let found: AnyClass? = NSClassFromString(cls)
            let present = names.map { name in (name, found.map { class_getInstanceMethod($0, NSSelectorFromString(name)) != nil } ?? false) }
            print("VIDEO-ONLY-SPIKE runtime: \(cls) \(found == nil ? "MISSING" : "ok") " +
                  present.map { "\($0.0)=\($0.1 ? "y" : "n")" }.joined(separator: " "))
        }
        XCTAssertTrue(a.isAvailable, "Technique A's private names exist on this macOS: \(a)")
        XCTAssertTrue(b.isAvailable, "Technique B's private names exist on this macOS: \(b)")
        XCTAssertTrue(VideoOnlyPresentation.install().isAvailable)
        XCTAssertTrue(VideoOnlyPresentation.verifyInstalled(), "The runtime dispatches present / dismiss to the interception")
        print("VIDEO-ONLY-SPIKE install: \(VideoOnlyPresentation.lastInstallReport)")
        // Other view controllers keep NSViewController's own dismissViewController: (the override is on PIP only).
        let ns = class_getMethodImplementation(NSViewController.self, VideoOnlyPresentation.dismissSelector)
        let pip = class_getMethodImplementation(NSClassFromString("PIPViewController"), VideoOnlyPresentation.dismissSelector)
        XCTAssertNotEqual(ns, pip)

        // A missing name refuses before the page is touched.
        VideoOnlyPresentation.forcedUnavailableReason = "test"
        defer { VideoOnlyPresentation.forcedUnavailableReason = nil }
        registerVideoOnlySpikeRoutes()
        let tab = try await openTabAndWait(fixtureURL("/media/spike/overlay"))
        let wv = try webView(of: tab)
        let panel = MiniplayerPanel()
        let host = panel.installVideoOnlyHost()
        let answer = await enterVideoOnly(wv, host: host)
        guard case .failure(.unavailable("test")) = answer else {
            return XCTFail("A refuses when a private name is missing (got \(answer))")
        }
        let mode = try await evaluateJavaScript("document.getElementById('sp-video').webkitPresentationMode", in: wv) as? String
        XCTAssertEqual(mode, "inline", "The refusal never asked WebKit for picture in picture")
        panel.dismiss()
    }

    // (PiP build) The baseline (the old crop lens showing the overlay and the dropdown) is the behaviour the build
    // removed; its replacements are `testMiniplayerShowsOnlyTheVideoOverOverlaysAndAnOpenDropdown` (A) and
    // `testMiniplayerFallbackShowsOnlyTheVideoThroughTheStyleSheet` (B, now applied by the controller itself).

    // MARK: - A: WebKit's video-only container in our panel

    /// A: the page's video goes into WebKit's picture-in-picture presentation and WebKit's container lands in our
    /// panel; no web view is in the panel; playback goes on in the hidden tab; HUD-style controls act; the panel can be
    /// resized; Back to Tab returns the video inline with the page's boxes intact; no other window ever appears.
    func testVideoOnlySpikeTechniqueAWebKitVideoLayerInOurPanel() async throws {
        for (silent, ending) in [(false, SpikeEnding.backToTab), (true, .backToTab), (false, .closeKeepingAudio),
                                 (false, .tabClosed), (false, .pageExits)] {
            try await scenario("A, \(silent ? "silent" : "audio track") video, ends by \(ending)") {
                try await self.runTechniqueA(silent: silent, ending: ending)
            }
        }
    }

    enum SpikeEnding: String { case backToTab, closeKeepingAudio, tabClosed, pageExits }

    private func runTechniqueA(silent: Bool, ending: SpikeEnding) async throws {
        continueAfterFailure = true // a spike: record every measurement, not only the first difference
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerVideoOnlySpikeRoutes()
        AereSettings.shared.setAutoPictureInPicture(false) // the lens stays out of it; the spike drives the panel
        XCTAssertTrue(VideoOnlyPresentation.install().isAvailable, "Installed and verified before any request")
        XCTAssertTrue(VideoOnlyPresentation.verifyInstalled())
        let windowsBefore = Self.ownWindowNumbers()
        let swallowedBefore = VideoOnlyPresentation.shared.swallowedPresentations
        let browser = try browser
        let tab = try await openTabAndWait(fixtureURL("/media/spike/overlay\(silent ? "?silent=1" : "")"))
        // Never held across the scenario: closing the tab must be able to free the web view (WebKit then
        // invalidates its video presentation), as in the app.
        func wv() throws -> WKWebView { try self.webView(of: tab) }
        try await startSpikePlayback(tab, try wv())
        try await openSuggestions(try wv())
        let before = try await spikeGeometry(try wv())
        _ = try await evaluateJavaScript("window.__sp.arm()", in: try wv())
        // Armed after two frames: wait while the page is still shown (a hidden page runs no frames, #956).
        let armed = await waitUntilAsync(timeout: 3) {
            ((try? await self.evaluateJavaScript("window.__sp.armed", in: try wv())) as? Bool) == true
        }
        XCTAssertTrue(armed, "The page's instruments are armed before the pop-out")

        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let away = await waitUntil(timeout: 5) { (tab as? WebKitTab)?.webView?.window == nil }
        XCTAssertTrue(away, "The video tab's web view left the window (the normal pop-out case)")

        let panel = MiniplayerPanel()
        panel.present(relativeTo: window)
        let host = panel.installVideoOnlyHost()
        let started = ProcessInfo.processInfo.systemUptime
        let result = await enterVideoOnly(try wv(), host: host)
        guard case let .success(session) = result else {
            panel.dismiss()
            return XCTFail("A presents into our panel (got \(result))")
        }
        let presentLatency = (session.presentLatency ?? -1) * 1000
        let entered = await waitUntilAsync(timeout: 5) {
            ((try? await self.evaluateJavaScript("document.getElementById('sp-video').webkitPresentationMode", in: try wv())) as? String)
                == "picture-in-picture"
        }
        let enteredLatency = (ProcessInfo.processInfo.systemUptime - started) * 1000
        XCTAssertTrue(entered, "The page's video reports picture in picture")

        // What the panel holds: WebKit's container with the video's layer host, and no web view at all.
        let viewsInPanel = Self.descendants(of: try XCTUnwrap(panel.contentView))
        let classNames = viewsInPanel.map { NSStringFromClass(type(of: $0)) }
        XCTAssertFalse(viewsInPanel.contains { $0 is WKWebView }, "No web view in the panel: nothing of the page can show")
        XCTAssertTrue(classNames.contains("WebVideoViewContainer"), "WebKit's video container is in the panel: \(classNames)")
        let container = try XCTUnwrap(session.container)
        // WebKit moves the WKLayerHostView's LAYER (not the view) under its WebAVPlayerLayer: look in the layer tree.
        let remote = Self.allLayers(container.layer).filter { NSStringFromClass(type(of: $0)).contains("LayerHost") }
        let contextID = remote.compactMap { layer -> UInt32? in
            guard layer.responds(to: NSSelectorFromString("contextId")) else { return nil }
            return (layer.value(forKey: "contextId") as? NSNumber)?.uint32Value
        }.first ?? 0
        let sublayers = Self.layerNames(container.layer)
        XCTAssertFalse(remote.isEmpty, "The container hosts a remote video layer: \(sublayers)")
        XCTAssertNotEqual(contextID, 0, "The remote layer has a context id (the GPU process's video layer): \(sublayers)")
        XCTAssertEqual(container.frame, host.bounds, "The video fills the viewport")
        XCTAssertEqual(host.frame, panel.viewportContainer.bounds)
        print("VIDEO-ONLY-SPIKE A[\(silent ? "silent" : "audio")/\(ending)] presentLatency=\(String(format: "%.0f", presentLatency)) ms " +
              "pageModeLatency=\(String(format: "%.0f", enteredLatency)) ms contextID=\(contextID) views=\(Set(classNames).sorted()) layers=\(sublayers)")
        Self.captureOwnWindowIfAllowed(panel, label: "A-\(silent ? "silent" : "audio")")

        // Playback in the hidden tab.
        try await Task.sleep(for: .milliseconds(400))
        let a = try await spikePlayback(try wv())
        try await Task.sleep(for: .milliseconds(1700))
        let b = try await spikePlayback(try wv())
        print("VIDEO-ONLY-SPIKE A[\(silent ? "silent" : "audio")/\(ending)] playback a=\(a) b=\(b)")
        XCTAssertGreaterThan(b.time, a.time + 1.0, "currentTime advances while shown in our panel (\(a.time) → \(b.time))")
        XCTAssertFalse(b.paused, "Plays in the panel")
        XCTAssertGreaterThan(b.decoded, a.decoded + 15, "Frames keep being decoded (\(a.decoded) → \(b.decoded))")

        // Resize follows (no web view involved).
        panel.resizeViewport(width: 480)
        panel.cardView.layoutSubtreeIfNeeded()
        XCTAssertEqual(container.frame.size, panel.viewportContainer.bounds.size, "The video follows a panel resize")

        // HUD-equivalent control through the aere world (as the miniplayer's HUD does).
        let tabHandle = try XCTUnwrap(tab as? WebKitTab)
        _ = await callAere(tabHandle, "return window.__aereMedia.pause(document.getElementById('sp-video'));")
        let paused = await waitUntilAsync(timeout: 4) { (try? await self.spikePlayback(try wv()))?.paused == true }
        XCTAssertTrue(paused, "Pause acts on the video while it is in our panel")
        _ = await callAere(tabHandle, "return window.__aereMedia.play(document.getElementById('sp-video'));")
        let resumed = await waitUntilAsync(timeout: 4) { (try? await self.spikePlayback(try wv()))?.paused == false }
        XCTAssertTrue(resumed, "Play acts on the video while it is in our panel")

        // No other window: Apple's PiP window never appeared, only our panel was added.
        let windowsDuring = Self.ownWindowNumbers()
        let extra = windowsDuring.subtracting(windowsBefore).subtracting([panel.windowNumber])
        Self.describeWindows(extra, label: "A[\(silent ? "silent" : "audio")/\(ending)] during")
        XCTAssertEqual(Self.onScreen(extra), [], "No window other than our panel is on screen for this process")
        XCTAssertFalse(NSApp.windows.contains { NSStringFromClass(type(of: $0)).contains("PIP") }, "No PIP window object")
        XCTAssertEqual(VideoOnlyPresentation.shared.swallowedPresentations, swallowedBefore, "Nothing unclaimed")

        let beforeEnd = try await spikePlayback(try wv())
        var endedReason: VideoOnlyPresentation.EndReason?
        session.onEnd = { endedReason = $0 }
        switch ending {
        case .backToTab:
            browser.selectTab(id: tab.id)
            VideoOnlyPresentation.shared.exit(session)
        case .closeKeepingAudio:
            VideoOnlyPresentation.shared.exit(session)
        case .pageExits:
            _ = try await evaluateJavaScript("document.getElementById('sp-video').webkitSetPresentationMode('inline'); 0", in: try wv())
        case .tabClosed:
            browser.closeTab(id: tab.id)
            // Does WebKit end it alone when the page goes? Recorded; the app's controller calls `exit` on tab close.
            let byWebKit = await waitUntil(timeout: 2) { session.isEnded }
            print("VIDEO-ONLY-SPIKE A[\(silent ? "silent" : "audio")/tabClosed] ended by WebKit alone within 2 s: \(byWebKit) " +
                  "webViewAlive=\(session.webView != nil)")
            if !byWebKit { VideoOnlyPresentation.shared.exit(session) }
        }
        let ended = await waitUntil(timeout: 6) { session.isEnded }
        XCTAssertTrue(ended, "The session ends (\(ending))")
        XCTAssertFalse(Self.descendants(of: host).contains { NSStringFromClass(type(of: $0)) == "WebVideoViewContainer" },
                       "WebKit's container left our panel")
        print("VIDEO-ONLY-SPIKE A[\(silent ? "silent" : "audio")/\(ending)] ended reason=\(String(describing: endedReason ?? session.endReason))")
        panel.dismiss()
        if ending == .tabClosed {
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertEqual(Self.onScreen(Self.ownWindowNumbers().subtracting(windowsBefore).subtracting([panel.windowNumber])), [])
            return
        }
        let inline = await waitUntilAsync(timeout: 5) {
            ((try? await self.evaluateJavaScript("document.getElementById('sp-video').webkitPresentationMode", in: try wv())) as? String) == "inline"
        }
        XCTAssertTrue(inline, "The video is inline again")
        try await Task.sleep(for: .milliseconds(900))
        let after = try await spikePlayback(try wv())
        print("VIDEO-ONLY-SPIKE A[\(silent ? "silent" : "audio")/\(ending)] after end \(after) (before \(beforeEnd))")
        XCTAssertGreaterThanOrEqual(after.time, beforeEnd.time, "Time did not jump back")
        if ending == .backToTab || !silent {
            XCTAssertFalse(after.paused, "Still playing after the return (\(ending))")
        }
        if ending == .backToTab {
            let back = await waitUntil(timeout: 5) { (tab as? WebKitTab)?.webView?.window === window }
            XCTAssertTrue(back)
            try await Task.sleep(for: .milliseconds(400))
            let geometry = try await spikeGeometry(try wv())
            XCTAssertEqual(geometry.video, before.video, "The page's video box is unchanged after the round trip")
            XCTAssertEqual(geometry.scrollY, before.scrollY)
            XCTAssertEqual(geometry.innerWidth, before.innerWidth)
        }
        let fx = try await spikeJSON("JSON.stringify(__sp.report())", in: try wv())
        print("VIDEO-ONLY-SPIKE A[\(silent ? "silent" : "audio")/\(ending)] page saw \(fx)")
        XCTAssertEqual(fx["mutations"] as? [String] ?? ["unreadable"], [], "Aere wrote nothing into the page")
        XCTAssertEqual(fx["resizes"] as? Int, 0, "The page was never resized")
        XCTAssertEqual(Self.onScreen(Self.ownWindowNumbers().subtracting(windowsBefore).subtracting([panel.windowNumber])), [])
        browser.closeTab(id: tab.id)
    }

    // MARK: - Helpers

    func enterVideoOnly(_ wv: WKWebView, host: VideoOnlyHostView) async -> Result<VideoOnlyPresentation.Session, VideoOnlyPresentation.Failure> {
        await withCheckedContinuation { continuation in
            VideoOnlyPresentation.shared.enter(webView: wv, host: host) { continuation.resume(returning: $0) }
        }
    }

    func callAere(_ tab: WebKitTab, _ body: String) async -> Any? {
        await withCheckedContinuation { continuation in
            tab.callInAereWorld(body) { continuation.resume(returning: $0) }
        }
    }

    func startSpikePlayback(_ tab: BrowserTabHandle, _ wv: WKWebView) async throws {
        _ = try await evaluateJavaScript("document.getElementById('sp-video').play(); 0", in: wv)
        let playing = await waitUntilAsync(timeout: 8) {
            let dom = (try? await self.evaluateJavaScript("!document.getElementById('sp-video').paused && document.getElementById('sp-video').currentTime > 0.2", in: wv)) as? Bool
            return dom == true && tab.state.media?.isPlaying == true
        }
        XCTAssertTrue(playing, "The fixture video plays")
    }

    /// Focuses the page's search field: its suggestions dropdown opens and stays open (as YouTube's).
    func openSuggestions(_ wv: WKWebView) async throws {
        _ = try await evaluateJavaScript("document.getElementById('search').focus(); 0", in: wv)
        let open = await waitUntilAsync(timeout: 3) {
            ((try? await self.evaluateJavaScript("document.getElementById('suggest').classList.contains('open')", in: wv)) as? Bool) == true
        }
        XCTAssertTrue(open, "The suggestions dropdown is open over the video")
    }

    struct SpikeGeometry {
        var video: CGRect
        var overlayInVideo: CGRect
        var dropdownInVideo: CGRect
        var scrollY: Double
        var innerWidth: Double
    }

    func spikeGeometry(_ wv: WKWebView) async throws -> SpikeGeometry {
        let d = try await spikeJSON("""
            (() => { const box = (id) => { const r = document.getElementById(id).getBoundingClientRect(); return [r.left, r.top, r.width, r.height]; };
              return JSON.stringify({ video: box('sp-video'), overlay: box('overlay'), dropdown: box('suggest'), y: scrollY, w: innerWidth }); })()
            """, in: wv)
        let video = Self.rect(d["video"]) ?? .null
        return SpikeGeometry(video: video,
                             overlayInVideo: (Self.rect(d["overlay"]) ?? .null).intersection(video),
                             dropdownInVideo: (Self.rect(d["dropdown"]) ?? .null).intersection(video),
                             scrollY: (d["y"] as? NSNumber)?.doubleValue ?? -1,
                             innerWidth: (d["w"] as? NSNumber)?.doubleValue ?? -1)
    }

    struct SpikePlayback: CustomStringConvertible {
        var time: Double, paused: Bool, decoded: Int, visibility: String, mode: String
        var description: String {
            "t=\(String(format: "%.2f", time)) paused=\(paused) decoded=\(decoded) vis=\(visibility) mode=\(mode)"
        }
    }

    func spikePlayback(_ wv: WKWebView) async throws -> SpikePlayback {
        let d = try await spikeJSON("""
            (() => { const v = document.getElementById('sp-video'); const q = v.getVideoPlaybackQuality ? v.getVideoPlaybackQuality() : null;
              return JSON.stringify({ t: v.currentTime, p: v.paused, f: q ? q.totalVideoFrames : (v.webkitDecodedFrameCount || 0),
                vis: document.visibilityState, m: v.webkitPresentationMode || '' }); })()
            """, in: wv)
        return SpikePlayback(time: (d["t"] as? NSNumber)?.doubleValue ?? -1, paused: d["p"] as? Bool ?? true,
                             decoded: d["f"] as? Int ?? -1, visibility: d["vis"] as? String ?? "", mode: d["m"] as? String ?? "")
    }

    func spikeJSON(_ script: String, in wv: WKWebView) async throws -> [String: Any] {
        let raw = try await evaluateJavaScript(script, in: wv) as? String
        return (try? JSONSerialization.jsonObject(with: Data((raw ?? "{}").utf8))) as? [String: Any] ?? [:]
    }

    struct SpikeShot {
        let pixels: [UInt8]
        let width: Int
        let height: Int

        /// Colour at a page point (CSS px, viewport-relative) inside `crop` (web view points; the tests never zoom).
        func colour(atPage point: CGPoint, crop: CGRect) -> SpikeColour {
            let x = Int(((point.x - crop.minX) / crop.width * CGFloat(width)).rounded(.down))
            let y = Int(((point.y - crop.minY) / crop.height * CGFloat(height)).rounded(.down))
            guard x >= 0, y >= 0, x < width, y < height else { return SpikeColour(r: -1, g: -1, b: -1) }
            let i = (y * width + x) * 4
            return SpikeColour(r: Int(pixels[i]), g: Int(pixels[i + 1]), b: Int(pixels[i + 2]))
        }

        func share(where predicate: (SpikeColour) -> Bool) -> Double {
            var hits = 0, total = 0
            var i = 0
            while i + 3 < pixels.count {
                total += 1
                if predicate(SpikeColour(r: Int(pixels[i]), g: Int(pixels[i + 1]), b: Int(pixels[i + 2]))) { hits += 1 }
                i += 16 // every 4th pixel
            }
            return total == 0 ? 0 : (Double(hits) / Double(total) * 10_000).rounded() / 10_000
        }
    }

    func spikeSnapshot(_ wv: WKWebView, rect: CGRect) async throws -> SpikeShot {
        let config = WKSnapshotConfiguration()
        config.rect = rect
        config.afterScreenUpdates = true
        let image = try await wv.takeSnapshot(configuration: config)
        let cg = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let w = cg.width, h = cg.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        pixels.withUnsafeMutableBytes { raw in
            let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            ctx?.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return SpikeShot(pixels: pixels, width: w, height: h)
    }

    static func descendants(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { descendants(of: $0) }
    }

    static func allLayers(_ layer: CALayer?) -> [CALayer] {
        guard let layer else { return [] }
        return [layer] + (layer.sublayers ?? []).flatMap { allLayers($0) }
    }

    static func layerNames(_ layer: CALayer?) -> [String] {
        guard let layer else { return [] }
        return [NSStringFromClass(type(of: layer)) + (layer.name.map { "(\($0))" } ?? "")]
            + (layer.sublayers ?? []).flatMap { layerNames($0) }
    }

    /// Window numbers this process owns (window list metadata only: no images, so no Screen Recording prompt).
    static func ownWindowNumbers() -> Set<Int> {
        let pid = Int(getpid())
        let info = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        return Set(info.filter { ($0[kCGWindowOwnerPID as String] as? NSNumber)?.intValue == pid }
            .compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.intValue })
    }

    /// The windows among `numbers` that the window server has on screen (metadata only).
    static func onScreen(_ numbers: Set<Int>) -> Set<Int> {
        guard !numbers.isEmpty else { return [] }
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let shown = Set(info.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.intValue })
        return numbers.intersection(shown)
    }

    /// Prints what each window number is (class, visibility, frame, window-server layer / alpha / on-screen).
    static func describeWindows(_ numbers: Set<Int>, label: String) {
        guard !numbers.isEmpty else {
            print("VIDEO-ONLY-SPIKE windows[\(label)]: none new")
            return
        }
        let info = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        for number in numbers.sorted() {
            let window = NSApp.window(withWindowNumber: number)
            let server = info.first { ($0[kCGWindowNumber as String] as? NSNumber)?.intValue == number } ?? [:]
            print("VIDEO-ONLY-SPIKE windows[\(label)]: #\(number) class=\(window.map { NSStringFromClass(type(of: $0)) } ?? "-") " +
                  "visible=\(window?.isVisible ?? false) frame=\(window?.frame ?? .zero) " +
                  "onscreen=\(server[kCGWindowIsOnscreen as String] ?? "-") layer=\(server[kCGWindowLayer as String] ?? "-") " +
                  "alpha=\(server[kCGWindowAlpha as String] ?? "-") bounds=\(server[kCGWindowBounds as String] ?? "-")")
        }
    }

    /// A pixel proof of what the compositor shows in our panel, only when this process ALREADY has Screen Recording
    /// access (`CGPreflightScreenCaptureAccess` never prompts). Otherwise logs that it couldn't be verified.
    static func captureOwnWindowIfAllowed(_ window: NSWindow, label: String) {
        guard CGPreflightScreenCaptureAccess() else {
            print("VIDEO-ONLY-SPIKE pixels[\(label)]: not verified (no Screen Recording access; never requested)")
            return
        }
        typealias CaptureFn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else {
            print("VIDEO-ONLY-SPIKE pixels[\(label)]: capture function missing")
            return
        }
        let capture = unsafeBitCast(symbol, to: CaptureFn.self)
        // kCGWindowListOptionIncludingWindow = 1 << 3, kCGWindowImageBoundsIgnoreFraming = 1 << 0
        guard let image = capture(.null, 1 << 3, UInt32(window.windowNumber), 1)?.takeRetainedValue() else {
            print("VIDEO-ONLY-SPIKE pixels[\(label)]: capture returned nothing")
            return
        }
        let url = E2EPaths.snapshotDirectory.appendingPathComponent("video-only-\(label).png")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) {
            CGImageDestinationAddImage(destination, image, nil)
            CGImageDestinationFinalize(destination)
        }
        print("VIDEO-ONLY-SPIKE pixels[\(label)]: \(image.width)x\(image.height) → \(url.path)")
    }

    func registerVideoOnlySpikeRoutes() {
        registerLensFixtureRoutes()
        fixtureServer.registerRoute("/media/spike/overlay") { request in
            .html(Self.spikeOverlayPage(silent: request.query.contains("silent=1")))
        }
    }

    /// A video with a fixed red overlay (max z-index, a visibility transition) and a green suggestions dropdown that
    /// opens on focus and stays open, both over the video; page-world instruments for everything the page could see.
    nonisolated static func spikeOverlayPage(silent: Bool) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><title>Video Only Spike Fixture</title>
        <style>
          body { margin: 0; font: 13px sans-serif; background: #fff; }
          #masthead { position: relative; height: 40px; background: #eee; }
          #search { position: absolute; left: 40px; top: 8px; width: 300px; height: 22px; }
          #suggest { display: none; position: absolute; left: 40px; top: 50px; width: 300px; height: 200px;
                     background: rgb(0, 200, 0); z-index: 1000; }
          #suggest.open { display: block; }
          #player { position: relative; margin: 40px 0 0 40px; width: 480px; height: 270px; background: #000; }
          #sp-video { position: absolute; left: 0; top: 0; width: 100%; height: 100%; }
          #overlay { position: fixed; left: 400px; top: 260px; width: 100px; height: 60px; background: rgb(255, 0, 0);
                     z-index: 2147483647; transition: visibility 0.1s; }
          .tall { height: 1400px; }
        </style></head>
        <body>
          <div id="masthead"><input id="search" placeholder="Search"><div id="suggest">suggestions</div></div>
          <div id="player"><video id="sp-video" src="/media/lens/\(silent ? "clip-silent" : "clip").mp4" playsinline loop></video></div>
          <div id="overlay"></div>
          <div class="tall"></div>
          <script>
          (() => {
            const sp = window.__sp = { armed: false, mutations: [], resizes: 0, ro: 0, io: 0, events: [], transitions: 0,
                                       blurs: 0, focuses: 0, pipResizes: 0 };
            const $ = (id) => document.getElementById(id);
            $('search').addEventListener('focus', () => { $('suggest').classList.add('open'); if (sp.armed) { sp.focuses++; } });
            $('search').addEventListener('blur', () => { if (sp.armed) { sp.blurs++; } });
            new MutationObserver((list) => { if (!sp.armed) { return; }
              for (const m of list) { sp.mutations.push(m.type + ':' + (m.target.id || m.target.nodeName) + ':' + (m.attributeName || '')); }
            }).observe(document.documentElement, { attributes: true, childList: true, subtree: true, characterData: true });
            addEventListener('resize', () => { if (sp.armed) { sp.resizes++; } });
            let roFirst = true, ioFirst = true;
            const ro = new ResizeObserver(() => { if (roFirst) { roFirst = false; return; } if (sp.armed) { sp.ro++; } });
            ['sp-video', 'overlay', 'player', 'suggest'].forEach((id) => ro.observe($(id)));
            const io = new IntersectionObserver(() => { if (ioFirst) { ioFirst = false; return; } if (sp.armed) { sp.io++; } });
            ['sp-video', 'overlay', 'player', 'suggest'].forEach((id) => io.observe($(id)));
            document.addEventListener('transitionrun', () => { if (sp.armed) { sp.transitions++; } }, true);
            const v = $('sp-video');
            for (const type of ['enterpictureinpicture', 'leavepictureinpicture', 'webkitpresentationmodechanged',
                                'pause', 'play', 'webkitbeginfullscreen', 'webkitendfullscreen']) {
              v.addEventListener(type, (e) => {
                if (!sp.armed) { return; }
                sp.events.push(type + (type === 'webkitpresentationmodechanged' ? ':' + v.webkitPresentationMode : ''));
                if (type === 'enterpictureinpicture' && e.pictureInPictureWindow) {
                  sp.pipSize = [e.pictureInPictureWindow.width, e.pictureInPictureWindow.height];
                  e.pictureInPictureWindow.addEventListener('resize', () => { sp.pipResizes++; });
                }
              });
            }
            document.addEventListener('visibilitychange', () => { if (sp.armed) { sp.events.push('visibility:' + document.visibilityState); } });
            sp.arm = () => { requestAnimationFrame(() => requestAnimationFrame(() => {
              sp.mutations = []; sp.resizes = 0; sp.ro = 0; sp.io = 0; sp.events = []; sp.transitions = 0; sp.blurs = 0;
              sp.focuses = 0; sp.pipResizes = 0; sp.armed = true; })); return 0; };
            sp.visibilities = () => Array.from(document.querySelectorAll('*')).map((el) => getComputedStyle(el).visibility[0]).join('');
            sp.report = () => ({ mutations: sp.mutations, resizes: sp.resizes, ro: sp.ro, io: sp.io, events: sp.events,
              transitions: sp.transitions, blurs: sp.blurs, focuses: sp.focuses, pipSize: sp.pipSize || null,
              pipResizes: sp.pipResizes, active: (document.activeElement || {}).id || '',
              pipElement: document.pictureInPictureElement ? document.pictureInPictureElement.id : null });
          })();
          </script>
        </body></html>
        """
    }
}

struct SpikeColour: CustomStringConvertible, Equatable {
    var r: Int, g: Int, b: Int
    var description: String { "rgb(\(r),\(g),\(b))" }
    static func isOverlayRed(_ c: SpikeColour) -> Bool { c.r > 200 && c.g < 60 && c.b < 60 }
    static func isDropdownGreen(_ c: SpikeColour) -> Bool { c.r < 60 && c.g > 150 && c.b < 60 }
}

extension CGRect {
    var spikeCenter: CGPoint { CGPoint(x: midX, y: midY) }
}

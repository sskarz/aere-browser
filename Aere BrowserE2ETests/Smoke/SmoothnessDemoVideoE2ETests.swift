@testable import Aere_Browser
import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import QuartzCore
import WebKit
import XCTest

/// Records the smoothness demo video to `dist/smoothness-demo.mp4` (gitignored). Opt-in:
///
///     TEST_RUNNER_AERE_RECORD_SMOOTHNESS_DEMO=1 tools/e2e.sh --slot 2 \
///       -only-testing:"Aere BrowserE2ETests/SmoothnessDemoVideoE2ETests"
///
/// (`AERE_DEMO_SECTIONS=a,b,c,d,e,f` via `TEST_RUNNER_AERE_DEMO_SECTIONS` records only those sections.)
/// Every transition of this round is run on its injectable clock, stepped one 60 fps frame at a time, once at real
/// speed and once 4x slower, and each frame is composed from the window's layer tree (`SmoothnessDemoRecorder`).
/// Nothing is shown on the desktop. See docs/features/smoothness-demo-video.md.
@MainActor
final class SmoothnessDemoVideoE2ETests: AereE2ETestCase {
    private var recorder: SmoothnessDemoRecorder!
    private var window: NSWindow!
    private var bwc: BrowserWindowController!
    private var spaces: [Space] = []
    private var tabs: [BrowserTabHandle] = []
    private var swipeClock: UInt64 = 0

    private static let slowFactor = 4
    private static let speeds: [(slow: Int, label: String)] = [(1, "real speed"), (4, "4× slower")]

    override func tearDownWithError() throws {
        BrowserRootView.sidebarAnimationOverride = nil
        BrowserRootView.holdsTransitionClock = false
        SpaceSlideController.animationOverride = nil
        SpaceSlideController.holdsClock = false
        AereMotion.finishAll()
        AereMotion.durationOverride = nil
        AereMotion.holdsClock = false
        AereSettingsTabsView.transitionDuration = nil
        recorder = nil
        try super.tearDownWithError()
    }

    // MARK: Fixture pages

    nonisolated static func demoPage(name: String, hue: Int) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><title>\(name)</title><style>
        *{box-sizing:border-box} body{margin:0;font:17px/1.55 -apple-system,system-ui,sans-serif;background:hsl(\(hue),38%,95%);color:#1d1b19}
        header{background:hsl(\(hue),62%,44%);color:#fff;padding:24px 44px;display:flex;justify-content:space-between;align-items:center}
        header h1{margin:0;font:700 34px Georgia,serif} nav span{margin-left:24px;font-weight:600;opacity:.92}
        .hero{display:grid;grid-template-columns:1.25fr 1fr;gap:36px;padding:38px 44px 26px}
        .hero h2{font:700 46px/1.08 Georgia,serif;margin:0 0 14px} .hero p{margin:0 0 12px;max-width:560px}
        .art{height:250px;border-radius:20px;background:repeating-linear-gradient(45deg,hsl(\(hue),70%,60%) 0 28px,hsl(\(hue),72%,74%) 28px 56px);border:4px solid #1d1b19}
        .badge{display:inline-block;background:#1d1b19;color:#fff;border-radius:99px;padding:5px 16px;font-weight:700;margin-bottom:16px}
        .cards{display:grid;grid-template-columns:repeat(3,1fr);gap:26px;padding:0 44px 26px}
        .card{background:#fff;border-radius:16px;padding:16px;border:3px solid #1d1b19;box-shadow:6px 6px 0 hsl(\(hue),55%,40%)}
        .card i{display:block;height:130px;border-radius:10px;margin-bottom:12px}
        .card:nth-child(1) i{background:linear-gradient(135deg,hsl(\(hue),80%,55%),hsl(\((hue + 50) % 360),80%,62%))}
        .card:nth-child(2) i{background:radial-gradient(circle at 30% 40%,#fff 0 18%,hsl(\((hue + 120) % 360),70%,55%) 19% 60%,hsl(\((hue + 120) % 360),70%,35%) 61%)}
        .card:nth-child(3) i{background:conic-gradient(from 20deg,hsl(\(hue),75%,60%),hsl(\((hue + 90) % 360),75%,60%),hsl(\((hue + 200) % 360),75%,60%),hsl(\(hue),75%,60%))}
        .card h3{margin:0 0 6px;font:700 21px Georgia,serif} .card p{margin:0;color:#4a463f}
        footer{margin:6px 44px 0;padding:18px 0;border-top:3px solid #1d1b19;font-weight:600;display:flex;justify-content:space-between}
        body::before{content:"";position:fixed;left:0;top:0;bottom:0;width:26px;z-index:5;background:repeating-linear-gradient(0deg,#1d1b19 0 22px,hsl(\((hue + 180) % 360),70%,55%) 22px 44px)}
        header{padding-left:62px} .hero,.cards{padding-left:62px} footer{margin-left:62px}
        .strip{height:56px;margin:0 44px 22px;border-radius:12px;background:hsl(\((hue + 180) % 360),60%,52%);color:#fff;display:flex;align-items:center;padding:0 22px;font-weight:700;font-size:20px}
        </style></head><body>
        <header><h1>\(name)</h1><nav><span>Home</span><span>Notes</span><span>Gallery</span><span>About</span></nav></header>
        <section class="hero"><div><span class="badge">Aere demo page</span><h2>\(name): a page that is easy to see moving</h2>
        <p>Headings, colour blocks, stripes and gradients are drawn with CSS, so a blank strip, a stale frame or a stretched picture shows at once.</p>
        <p>The sidebar, the tabs and the cards around this page animate. The page itself should never flash.</p></div><div class="art"></div></section>
        <div class="strip">Hue \(hue) &mdash; this strip is the colour to follow</div>
        <section class="cards"><div class="card"><i></i><h3>First block</h3><p>Soft gradient, hard shadow.</p></div>
        <div class="card"><i></i><h3>Second block</h3><p>A circle in a circle.</p></div>
        <div class="card"><i></i><h3>Third block</h3><p>A colour wheel, roughly.</p></div></section>
        <footer><span>\(name)</span><span>Scribble paper, ink and one red accent</span></footer></body></html>
        """
    }

    private func registerDemoPages() {
        fixtureServer.registerRoute("/demo/page") { request in
            var name = "Page", hue = 20
            for pair in request.query.split(separator: "&") {
                let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { continue }
                let value = parts[1].replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? parts[1]
                if parts[0] == "n" { name = value }
                if parts[0] == "h" { hue = Int(value) ?? 20 }
            }
            return .html(Self.demoPage(name: name, hue: hue))
        }
    }

    private func demoURL(_ name: String, _ hue: Int) -> URL {
        let encoded = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? name
        return fixtureURL("/demo/page?n=\(encoded)&h=\(hue)")
    }

    // MARK: Set up

    private func prepareBrowser() async throws {
        window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        window.setContentSize(SmoothnessDemoRecorder.windowPoints)
        bwc = try self.browser
        let workspace = try self.workspace
        _ = try workspace.createSpace(name: "Garden", theme: .green)
        _ = try workspace.createSpace(name: "Harbor", theme: .blue)
        spaces = workspace.spaces
        XCTAssertGreaterThanOrEqual(spaces.count, 3)
        try workspace.updateSpace(spaces[0].id, name: "Studio", theme: .paper, profileID: spaces[0].profileID)
        workspace.updateSpaceColor(spaces[0].id, theme: .paper,
                                   color: SpaceColor(stops: [.init(hue: 0.03, saturation: 0.85)], intensity: 0.8))
        workspace.updateSpaceColor(spaces[1].id, theme: .green,
                                   color: SpaceColor(stops: [.init(hue: 0.36, saturation: 0.8)], intensity: 0.8))
        workspace.updateSpaceColor(spaces[2].id, theme: .blue,
                                   color: SpaceColor(stops: [.init(hue: 0.6, saturation: 0.85)], intensity: 0.8))
        spaces = workspace.spaces
        // Pages in every Space, loaded now so landing on a Space never shows a page that is still loading.
        let plan: [[(String, Int)]] = [[("Moodboard", 8), ("Palette notes", 28), ("Reading list", 345)],
                                       [("Seed catalogue", 135), ("Planting plan", 100)],
                                       [("Tide tables", 205), ("Ferry times", 225)]]
        for index in [2, 1, 0] {
            bwc.switchToSpace(spaces[index].id)
            for (name, hue) in plan[index] {
                tabs.append(try await openTabAndWait(demoURL(name, hue)))
            }
        }
        bwc.switchToSpace(spaces[0].id)
        bwc.selectTab(id: tabs[tabs.count - 3].id)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(window.contentView?.bounds.size, SmoothnessDemoRecorder.windowPoints, "The window is the size the recorder expects")
    }

    // MARK: Frame helpers

    private func caption(_ title: String, _ speed: String) { recorder.setCaption(title, speed: speed) }

    private func shoot(panels: [NSWindow] = []) async -> CGImage? { await recorder.capture(window: window, panels: panels) }

    /// A still of the settled window (before / after a transition).
    private func still(_ seconds: TimeInterval = 0.4, panels: [NSWindow] = []) async throws {
        let image = await shoot(panels: panels)
        try await recorder.append(image)
        try await recorder.still(max(0, seconds - 1 / 60))
    }

    /// Steps `step(t)` over `duration x slow` seconds of 60 fps frames; the last frame is t = 1.
    private func frames(_ duration: TimeInterval, slow: Int, panels: [NSWindow] = [],
                        capture: (() async -> CGImage?)? = nil, step: (CGFloat) -> Void) async throws {
        let count = max(2, Int((duration * Double(SmoothnessDemoRecorder.fps) * Double(slow)).rounded()))
        for index in 1...count {
            step(CGFloat(index) / CGFloat(count))
            let image: CGImage?
            if let capture { image = await capture() } else { image = await shoot(panels: panels) }
            try await recorder.append(image)
        }
    }

    private func clip(_ name: String, _ title: String, _ speed: String) {
        recorder.mark(name)
        caption(title, speed)
        recorder.forgetSnapshots()
    }

    private func settled(_ message: String, timeout: TimeInterval = 3, _ condition: @escaping () -> Bool) async {
        let ok = await waitUntil(timeout: timeout, condition: condition)
        XCTAssertTrue(ok, message)
    }

    private func easeOut(_ t: CGFloat) -> CGFloat { CGFloat(AereMotion.Curve.fastStart.value(at: Double(t))) }

    // MARK: a. Sidebar collapse and expand

    private func sectionSidebarCollapse() async throws {
        let root = bwc.rootView
        BrowserRootView.sidebarAnimationOverride = BrowserRootView.sidebarAnimationSeconds
        BrowserRootView.holdsTransitionClock = true
        for (slow, label) in Self.speeds {
            for collapsing in [true, false] {
                let viaButton = slow > 1 && collapsing
                let via = viaButton ? "header button" : "⌘S"
                clip("sidebar-\(collapsing ? "collapse" : "expand")-\(slow)x", "Sidebar \(collapsing ? "collapse" : "expand") · \(via)", label)
                try await still()
                if viaButton {
                    XCTAssertTrue(driver.pressElement(identifier: "aere.sidebarToggleButton", in: window))
                } else {
                    XCTAssertTrue(driver.sendKeyEquivalent(characters: "s", modifierFlags: .command, keyCode: 1, in: window))
                }
                await settled("the change starts moving", timeout: 5) { root.transitionIsRunning }
                try await frames(BrowserRootView.sidebarAnimationSeconds, slow: slow) { root.advanceTransition(toFraction: $0) }
                await settled("the page colour behind the view is back") { root.container.backdropCount == 0 && !root.container.isTransitioning }
                XCTAssertEqual(root.isSidebarCollapsed, collapsing)
                recorder.forgetSnapshots()
                try await still()
            }
        }
        BrowserRootView.sidebarAnimationOverride = nil
        BrowserRootView.holdsTransitionClock = false
    }

    // MARK: b. Floating sidebar

    private func sectionFloatingSidebar() async throws {
        let root = bwc.rootView
        root.setSidebarCollapsed(true, animated: false)
        try await Task.sleep(for: .milliseconds(300))
        let duration = AereMotion.Timing.floatingReveal
        BrowserRootView.sidebarAnimationOverride = duration
        for (slow, label) in Self.speeds {
            for reveal in [true, false] {
                clip("floating-\(reveal ? "reveal" : "hide")-\(slow)x", "Collapsed sidebar · \(reveal ? "pointer reveals it" : "pointer leaves, it hides")", label)
                try await still()
                // (#880) The slide moves real frames from a display link: hold its clock and step it frame by frame.
                BrowserRootView.holdsFloatingSlideClock = true
                root.setSidebarRevealed(reveal)
                try await frames(duration, slow: slow) { t in root.advanceFloatingSlide(toFraction: CGFloat(t)) }
                root.advanceFloatingSlide(toFraction: 1)
                BrowserRootView.holdsFloatingSlideClock = false
                await settled("the slide's completion ran") { root.slidesInFlight == 0 }
                try await Task.sleep(for: .milliseconds(200))
                recorder.forgetSnapshots()
                try await still()
            }
        }
        BrowserRootView.sidebarAnimationOverride = nil
        BrowserRootView.holdsFloatingSlideClock = false
        root.setSidebarCollapsed(false, animated: false)
        try await Task.sleep(for: .milliseconds(300))
    }

    // MARK: c. Interactive Space swipe

    private enum Phase: Int64 { case began = 1, changed = 2, ended = 4 }

    private func scrollEvent(dx: Int32, phase: Phase) -> NSEvent? {
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: dx, wheel3: 0)
        else { return nil }
        let sidebar = bwc.rootView.sidebar
        let point = sidebar.convert(NSPoint(x: sidebar.bounds.midX, y: sidebar.bounds.midY), to: nil)
        let screen = window.convertPoint(toScreen: point)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        cg.location = CGPoint(x: screen.x, y: primaryHeight - screen.y)
        cg.timestamp = swipeClock
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(dx))
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase.rawValue)
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
        if let inverted = CGEventField(rawValue: 137) { cg.setIntegerValueField(inverted, value: 1) }
        return NSEvent(cgEvent: cg)
    }

    private func send(dx: Int32, phase: Phase) {
        guard let event = scrollEvent(dx: dx, phase: phase) else { XCTFail("no scroll event"); return }
        window.sendEvent(event)
    }

    /// One finger gesture, recorded: the fingers travel `travel` points left over `dragSeconds` (`profile` shapes
    /// the speed: 1 = steady, higher = quick start and slow end), rest `restSeconds`, and lift. Event times follow
    /// the gesture's real clock (a 4x slower video spreads the same gesture over 4x the frames).
    private func recordGesture(travel: CGFloat, dragSeconds: TimeInterval, restSeconds: TimeInterval, slow: Int,
                               profile: Double = 1) async throws -> SpaceSwipeTracker.Outcome? {
        let fps = Double(SmoothnessDemoRecorder.fps)
        let dragFrames = max(1, Int((dragSeconds * fps * Double(slow)).rounded()))
        let restFrames = Int((restSeconds * fps * Double(slow)).rounded())
        let tick = UInt64(1_000_000_000 / fps / Double(slow))
        swipeClock = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        var sent = 0
        var began = false
        for index in 1...dragFrames {
            let u = pow(Double(index) / Double(dragFrames), 1 / profile)
            let want = Int((Double(travel) * (profile == 1 ? Double(index) / Double(dragFrames) : (1 - pow(1 - u, 2))) ).rounded())
            let delta = want - sent
            swipeClock += tick
            if delta > 0 {
                send(dx: Int32(-delta), phase: began ? .changed : .began)
                began = true
                sent = want
            }
            try await recorder.append(await shoot())
        }
        for _ in 0..<restFrames {
            swipeClock += tick
            try await recorder.append(await shoot())
        }
        swipeClock += tick
        send(dx: 0, phase: .ended)
        return bwc.spaceSwipe.lastOutcome
    }

    /// The real app's settle length after a release (the production constants and the release-speed rule), seconds.
    private func settleSeconds(from progress: CGFloat, to target: CGFloat) -> TimeInterval {
        let remaining = abs(target - progress)
        var duration = SpaceSlideController.settleBase + SpaceSlideController.settleRange * Double(remaining)
        let velocity = bwc.spaceSwipe.releaseVelocity
        let toward = (target - progress) >= 0 ? velocity : -velocity
        if toward > 0.5 { duration = min(duration, max(AereMotion.Timing.spaceSettleFloor, AereMotion.Curve.fastStart.initialSlope * Double(remaining / toward))) }
        return duration
    }

    private func settleFrames(slow: Int, target: CGFloat) async throws {
        let slide = bwc.spaceSlide
        XCTAssertEqual(slide.mode, .settling)
        let duration = settleSeconds(from: slide.progress, to: target)
        try await frames(duration, slow: slow) { slide.advance(toFraction: $0) }
    }

    private func sectionSpaceSwipe() async throws {
        SpaceSlideController.animationOverride = 0.3
        SpaceSlideController.holdsClock = true
        let width = bwc.rootView.sidebar.bounds.width
        let slide = bwc.spaceSlide
        for (slow, label) in Self.speeds {
            bwc.switchToSpace(spaces[0].id)
            try await Task.sleep(for: .milliseconds(300))
            // 1. A short drag, held, let go: it springs back.
            clip("swipe-partial-\(slow)x", "Space swipe · a short drag springs back", label)
            try await still()
            let outcome = try await recordGesture(travel: width * 0.2, dragSeconds: 0.35, restSeconds: 0.3, slow: slow)
            XCTAssertEqual(outcome, .cancelled)
            try await settleFrames(slow: slow, target: 0)
            XCTAssertEqual(bwc.currentSpaceID, spaces[0].id)
            try await still()

            // 2. A longer drag, let go gently: it carries on, the colours finish blending, the Space changes.
            clip("swipe-complete-\(slow)x", "Space swipe · follows the fingers, then lands", label)
            try await still()
            let outcome2 = try await recordGesture(travel: width * 0.5, dragSeconds: 0.6, restSeconds: 0.06, slow: slow, profile: 2)
            XCTAssertEqual(outcome2, .next)
            try await settleFrames(slow: slow, target: 1)
            XCTAssertEqual(bwc.currentSpaceID, spaces[1].id)
            recorder.forgetSnapshots()
            try await still()

            // 3. A quick flick.
            clip("swipe-flick-\(slow)x", "Space swipe · a quick flick", label)
            try await still()
            let outcome3 = try await recordGesture(travel: width * 0.27, dragSeconds: 0.09, restSeconds: 0, slow: slow)
            XCTAssertEqual(outcome3, .next)
            try await settleFrames(slow: slow, target: 1)
            XCTAssertEqual(bwc.currentSpaceID, spaces[2].id)
            recorder.forgetSnapshots()
            try await still()
            XCTAssertEqual(slide.mode, .idle)
        }
        SpaceSlideController.animationOverride = nil
        SpaceSlideController.holdsClock = false
        bwc.switchToSpace(spaces[0].id)
        try await Task.sleep(for: .milliseconds(300))
    }

    // MARK: d. Click / Command Bar Space switch

    private func sectionSpaceSwitch() async throws {
        SpaceSlideController.animationOverride = SpaceSlideController.slideSeconds
        SpaceSlideController.holdsClock = true
        let slide = bwc.spaceSlide
        for (slow, label) in Self.speeds {
            bwc.switchToSpace(spaces[0].id)
            try await Task.sleep(for: .milliseconds(300))
            clip("space-click-\(slow)x", "Click a Space dot · Studio to Garden", label)
            try await still()
            bwc.rootView.sidebar.onSelectSpace?(spaces[1].id)
            XCTAssertEqual(slide.mode, .settling)
            try await frames(SpaceSlideController.slideSeconds, slow: slow) { slide.advance(toFraction: $0) }
            XCTAssertEqual(bwc.currentSpaceID, spaces[1].id)
            recorder.forgetSnapshots()
            try await still()

            clip("space-command-\(slow)x", "Command Bar · Switch to Space · Garden to Harbor and back", label)
            bwc.switchToSpace(spaces[2].id, animated: true)
            XCTAssertEqual(slide.mode, .settling)
            try await frames(SpaceSlideController.slideSeconds, slow: slow) { slide.advance(toFraction: $0) }
            XCTAssertEqual(bwc.currentSpaceID, spaces[2].id)
            recorder.forgetSnapshots()
            try await still(0.25)
            bwc.switchToSpace(spaces[0].id, animated: true)
            XCTAssertEqual(slide.mode, .settling)
            try await frames(SpaceSlideController.slideSeconds, slow: slow) { slide.advance(toFraction: $0) }
            XCTAssertEqual(bwc.currentSpaceID, spaces[0].id)
            recorder.forgetSnapshots()
            try await still()
        }
        SpaceSlideController.animationOverride = nil
        SpaceSlideController.holdsClock = false
    }

    // MARK: e. State-blending transitions

    private func motion(_ kind: AereMotion.Kind, slow: Int, panels: [NSWindow] = []) async throws {
        try await frames(kind.duration, slow: slow, panels: panels) { AereMotion.advanceAll(toFraction: $0) }
    }

    private func sectionStateBlends() async throws {
        AereMotion.holdsClock = true
        let mine = tabs.suffix(3).map { $0 }       // the Studio tabs
        let panel = bwc.commandBar.panel
        for (slow, label) in Self.speeds {
            AereMotion.finishAll()
            // Tab switch: the new page fades in over the old one, no reload.
            bwc.selectTab(id: mine[0].id)
            AereMotion.finishAll()
            for (target, name) in [(mine[1], "Palette notes"), (mine[0], "Moodboard")] {
                AereMotion.durationOverride = AereMotion.Kind.tabSwitch.duration
                clip("tab-switch-\(slow)x", "Tab switch · crossfade over the live old page → \(name)", label)
                try await still()
                bwc.selectTab(id: target.id)
                try await motion(.tabSwitch, slow: slow)
                recorder.forgetSnapshots()
                try await still(0.3)
            }

            // Overlay card (History) in and out.
            clip("overlay-\(slow)x", "Overlay card · History fades and grows in, then out", label)
            try await still()
            AereMotion.durationOverride = AereMotion.Kind.overlayIn.duration
            bwc.showHistory()
            try await Task.sleep(for: .milliseconds(500))
            try await motion(.overlayIn, slow: slow)
            try await still(0.5)
            AereMotion.durationOverride = AereMotion.Kind.overlayOut.duration
            bwc.dismissOverlay()
            try await motion(.overlayOut, slow: slow)
            AereMotion.finishAll()
            try await still(0.3)

            // Command Bar.
            clip("command-bar-\(slow)x", "Command Bar · fades and scales in, then out", label)
            try await still()
            AereMotion.durationOverride = AereMotion.Kind.commandBarIn.duration
            bwc.showCommandBar(.newTab)
            try await Task.sleep(for: .milliseconds(300))
            try await motion(.commandBarIn, slow: slow, panels: [panel])
            try await still(0.5, panels: [panel])
            AereMotion.durationOverride = AereMotion.Kind.commandBarOut.duration
            bwc.commandBar.dismiss()
            try await motion(.commandBarOut, slow: slow, panels: [panel])
            AereMotion.finishAll()
            try await still(0.3)

            // Peek.
            clip("peek-\(slow)x", "Peek · the card grows in, then fades out", label)
            try await still()
            AereMotion.durationOverride = AereMotion.Kind.peekIn.duration
            bwc.showPeek(demoURL("Peek target", 280))
            try await Task.sleep(for: .milliseconds(900))
            recorder.forgetSnapshots()
            try await motion(.peekIn, slow: slow)
            try await still(0.5)
            AereMotion.durationOverride = AereMotion.Kind.peekOut.duration
            bwc.dismissOverlay()
            try await motion(.peekOut, slow: slow)
            AereMotion.finishAll()
            try await still(0.3)

            // Sidebar rows: a new tab comes in at the top, the rows below slide down; closing slides them back.
            clip("rows-\(slow)x", "Sidebar rows · a new tab slides in, rows make room", label)
            try await still()
            AereMotion.durationOverride = AereMotion.Kind.sidebarRows.duration
            let extra = bwc.openTab(url: demoURL("New tab", 60), inBackground: true)
            bwc.rootView.sidebar.layoutSubtreeIfNeeded()
            try await motion(.sidebarRows, slow: slow)
            try await still(0.5)
            bwc.closeTab(id: extra.id)
            try await motion(.sidebarRows, slow: slow)
            AereMotion.finishAll()
            try await still(0.3)

            // Find bar.
            clip("find-\(slow)x", "Find bar · fades in, then out", label)
            try await still()
            AereMotion.durationOverride = AereMotion.Kind.findBarIn.duration
            bwc.showFind()
            try await motion(.findBarIn, slow: slow)
            try await still(0.5)
            AereMotion.durationOverride = AereMotion.Kind.findBarOut.duration
            bwc.closeFind()
            try await motion(.findBarOut, slow: slow)
            AereMotion.finishAll()
            try await still(0.3)
        }
        AereMotion.finishAll()
        AereMotion.durationOverride = nil
        AereMotion.holdsClock = false
    }

    // MARK: f. Settings tabs

    /// CSS-style ease-out through the Core Animation curve `.easeOut` (0, 0, 0.58, 1).
    private func curve(_ t: CGFloat) -> CGFloat {
        let (x1, y1, x2, y2): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0.58, 1)
        func bezier(_ u: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat { 3 * (1 - u) * (1 - u) * u * a + 3 * (1 - u) * u * u * b + u * u * u }
        var low: CGFloat = 0, high: CGFloat = 1
        for _ in 0..<30 {
            let mid = (low + high) / 2
            if bezier(mid, x1, x2) < t { low = mid } else { high = mid }
        }
        return bezier((low + high) / 2, y1, y2)
    }

    private func sectionSettings() async throws {
        let controller = AereAppController.shared.showSettings()
        let settings = try XCTUnwrap(controller.window)
        let view = controller.tabsView
        view.select("general", animated: false)
        try await Task.sleep(for: .milliseconds(200))
        let hops = [("general", "privacy"), ("privacy", "appearance"), ("appearance", "browsing")]
        for (slow, label) in Self.speeds {
            for (from, to) in hops {
                let titles = Dictionary(uniqueKeysWithValues: AereSettingsTabsView.pages.map { ($0.id, $0.title) })
                view.select(from, animated: false)
                try await Task.sleep(for: .milliseconds(120))
                clip("settings-\(from)-\(to)-\(slow)x", "Settings · \(titles[from] ?? from) to \(titles[to] ?? to)", label)
                let before = settings.frame
                let oldPage = try XCTUnwrap(view.page(from))
                try await recorder.append(await recorder.capture(centred: settings))
                try await recorder.still(0.4)
                // The window animates its frame and crossfades the pages (0.25 s ease-out, render-server driven, so
                // the clock can't be held): the final state is set at once, then the same two motions are replayed
                // by hand on the real views, frame by frame.
                view.select(to, animated: false)
                let after = settings.frame
                let newPage = try XCTUnwrap(view.page(to))
                view.addSubview(oldPage, positioned: .below, relativeTo: newPage)
                try await frames(AereSettingsTabsView.defaultTransitionDuration, slow: slow, capture: { await self.recorder.capture(centred: settings) }) { t in
                    let e = self.curve(t)
                    var frame = after
                    frame.size.height = before.height + (after.height - before.height) * e
                    frame.origin.y = before.maxY - frame.height
                    settings.setFrame(frame, display: true)
                    oldPage.alphaValue = 1 - e
                    newPage.alphaValue = e
                }
                oldPage.removeFromSuperview()
                oldPage.alphaValue = 1
                newPage.alphaValue = 1
                settings.setFrame(after, display: true)
                try await recorder.append(await recorder.capture(centred: settings))
                try await recorder.still(0.4)
            }
        }
        controller.window?.orderOut(nil)
    }

    // MARK: The recording

    func testRecordSmoothnessDemoVideo() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERE_RECORD_SMOOTHNESS_DEMO"] == "1",
                          "Set TEST_RUNNER_AERE_RECORD_SMOOTHNESS_DEMO=1 to record dist/smoothness-demo.mp4")
        let wanted = Set((ProcessInfo.processInfo.environment["AERE_DEMO_SECTIONS"] ?? "a,b,c,d,e,f").split(separator: ",").map(String.init))
        registerDemoPages()
        try await prepareBrowser()

        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let name = "smoothness-demo.mp4"
        let output = repository.appendingPathComponent("dist").appendingPathComponent(name)
        recorder = try SmoothnessDemoRecorder(output: output)
        let started = Date()

        clip("intro", "Aere Browser · smoothness round", "real speed, then 4× slower")
        try await still(1.6)
        if wanted.contains("a") { try await sectionSidebarCollapse() }
        if wanted.contains("b") { try await sectionFloatingSidebar() }
        if wanted.contains("c") { try await sectionSpaceSwipe() }
        if wanted.contains("d") { try await sectionSpaceSwitch() }
        if wanted.contains("e") { try await sectionStateBlends() }
        if wanted.contains("f") { try await sectionSettings() }
        if wanted.contains("a") || wanted.contains("b") || wanted.contains("c") || wanted.contains("d") || wanted.contains("e") {
            XCTAssertEqual(recorder.failedCaptures, 0)
        }
        let summary = try await recorder.finish()

        print("DEMO: \(summary.url.path) frames=\(summary.frames) duration=\(String(format: "%.2f", summary.duration))s " +
              "pixels=\(Int(summary.pixelSize.width))x\(Int(summary.pixelSize.height)) recorded in \(Int(Date().timeIntervalSince(started))) s")
        for mark in summary.marks { print(String(format: "DEMO: mark %@ at %.2fs", mark.name, mark.time)) }

        let asset = AVURLAsset(url: output)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let size = try await track.load(.naturalSize)
        XCTAssertEqual(size, summary.pixelSize)
        let duration = try await asset.load(.duration).seconds
        XCTAssertEqual(duration, summary.duration, accuracy: 0.1)
        let bytes = (try FileManager.default.attributesOfItem(atPath: output.path)[.size] as? NSNumber)?.intValue ?? 0
        print("DEMO: file size \(bytes) bytes")
        XCTAssertEqual(AereMotion.activeCount, 0, "No animation left running")
    }
}

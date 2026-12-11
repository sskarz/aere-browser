@testable import Aere_Browser
import AppKit
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import QuartzCore
import WebKit
import XCTest

extension MediaE2ETests {
    // MARK: - 1. Gesture Physics & Multi-Monitor Geometry

    func testMiniplayerGestureMathAndMultiMonitorPhysics() throws {
        // VelocityBuffer: 50 ms sliding window, pruning, zero/cancelled guards, non-finite inputs.
        var buffer = VelocityBuffer()
        XCTAssertEqual(buffer.window, 0.050, accuracy: 0.0001)
        XCTAssertEqual(buffer.velocity(), .zero)

        buffer.append(dx: 100, dy: 0, at: 1.000)
        buffer.append(dx: 20, dy: 10, at: 1.060) // 1.000 is > 50 ms older -> pruned
        buffer.append(dx: 20, dy: 10, at: 1.080)
        buffer.append(dx: 20, dy: 10, at: 1.100)
        XCTAssertEqual(buffer.samples.count, 3, "Samples older than 50 ms must be pruned")

        let vel = buffer.velocity(at: 1.100)
        // Over [1.060, 1.100] (dt = 0.040 s), total dx = 60, dy = 30 -> (1500, 750).
        XCTAssertEqual(vel.dx, 1500, accuracy: 1.0)
        XCTAssertEqual(vel.dy, 750, accuracy: 1.0)

        // Pause > 50 ms before release yields zero velocity.
        XCTAssertEqual(buffer.velocity(at: 1.200), .zero)

        // Non-finite inputs are ignored and single-sample zero-dt never yields NaN/Inf.
        buffer.append(dx: .nan, dy: .infinity, at: 1.105)
        XCTAssertEqual(buffer.samples.count, 3)

        var singleSample = VelocityBuffer()
        singleSample.append(dx: 24, dy: -12, at: 2.000)
        let singleVel = singleSample.velocity(at: 2.000)
        XCTAssertTrue(singleVel.dx.isFinite && singleVel.dy.isFinite)
        XCTAssertGreaterThan(singleVel.dx, 0)
        XCTAssertLessThan(singleVel.dy, 0)

        singleSample.clear()
        XCTAssertEqual(singleSample.velocity(), .zero)

        // MiniplayerSnapper: 4 corners + velocity projection (center + v * 0.18).
        let primaryScreen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let secondaryScreen = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        let panelSize = CGSize(width: 368, height: 210)
        let padding: CGFloat = 20

        let nearTopLeft = try XCTUnwrap(MiniplayerSnapper.snapTarget(
            panelSize: panelSize,
            currentCenter: CGPoint(x: 240, y: 740),
            velocity: .zero,
            screens: [primaryScreen],
            padding: padding
        ))
        XCTAssertEqual(nearTopLeft.corner, .topLeft)
        XCTAssertEqual(nearTopLeft.frame.minX, primaryScreen.minX + padding, accuracy: 0.5)
        XCTAssertEqual(nearTopLeft.frame.maxY, primaryScreen.maxY - padding, accuracy: 0.5)

        let nearTopRight = try XCTUnwrap(MiniplayerSnapper.snapTarget(
            panelSize: panelSize,
            currentCenter: CGPoint(x: 1200, y: 740),
            velocity: .zero,
            screens: [primaryScreen],
            padding: padding
        ))
        XCTAssertEqual(nearTopRight.corner, .topRight)
        XCTAssertEqual(nearTopRight.frame.maxX, primaryScreen.maxX - padding, accuracy: 0.5)
        XCTAssertEqual(nearTopRight.frame.maxY, primaryScreen.maxY - padding, accuracy: 0.5)

        let nearBottomLeft = try XCTUnwrap(MiniplayerSnapper.snapTarget(
            panelSize: panelSize,
            currentCenter: CGPoint(x: 240, y: 150),
            velocity: .zero,
            screens: [primaryScreen],
            padding: padding
        ))
        XCTAssertEqual(nearBottomLeft.corner, .bottomLeft)
        XCTAssertEqual(nearBottomLeft.frame.minX, primaryScreen.minX + padding, accuracy: 0.5)
        XCTAssertEqual(nearBottomLeft.frame.minY, primaryScreen.minY + padding, accuracy: 0.5)

        let nearBottomRight = try XCTUnwrap(MiniplayerSnapper.snapTarget(
            panelSize: panelSize,
            currentCenter: CGPoint(x: 1200, y: 150),
            velocity: .zero,
            screens: [primaryScreen],
            padding: padding
        ))
        XCTAssertEqual(nearBottomRight.corner, .bottomRight)
        XCTAssertEqual(nearBottomRight.frame.maxX, primaryScreen.maxX - padding, accuracy: 0.5)
        XCTAssertEqual(nearBottomRight.frame.minY, primaryScreen.minY + padding, accuracy: 0.5)

        // Velocity throw from bottom-right toward top-left of primary screen.
        let thrownTopLeft = try XCTUnwrap(MiniplayerSnapper.snapTarget(
            panelSize: panelSize,
            currentCenter: CGPoint(x: 900, y: 400),
            velocity: CGVector(dx: -3000, dy: 2500), // projected: (360, 850) -> topLeft
            screens: [primaryScreen],
            padding: padding
        ))
        XCTAssertEqual(thrownTopLeft.corner, .topLeft)

        // Multi-monitor throw from primary screen onto secondary screen's top-left or top-right.
        let multiScreenTopLeft = try XCTUnwrap(MiniplayerSnapper.snapTarget(
            panelSize: panelSize,
            currentCenter: CGPoint(x: 1250, y: 780),
            velocity: CGVector(dx: 2200, dy: 400), // projected: (1646, 852) -> screen 2 topLeft
            screens: [primaryScreen, secondaryScreen],
            padding: padding
        ))
        XCTAssertEqual(multiScreenTopLeft.screenIndex, 1)
        XCTAssertEqual(multiScreenTopLeft.corner, .topLeft)
        XCTAssertEqual(multiScreenTopLeft.frame.minX, secondaryScreen.minX + padding, accuracy: 0.5)
        XCTAssertEqual(multiScreenTopLeft.frame.maxY, secondaryScreen.maxY - padding, accuracy: 0.5)

        let multiScreenBottomRight = try XCTUnwrap(MiniplayerSnapper.snapTarget(
            panelSize: panelSize,
            currentCenter: CGPoint(x: 2400, y: 200),
            velocity: CGVector(dx: 4000, dy: -400),
            screens: [primaryScreen, secondaryScreen],
            padding: padding
        ))
        XCTAssertEqual(multiScreenBottomRight.screenIndex, 1)
        XCTAssertEqual(multiScreenBottomRight.corner, .bottomRight)

        // Rubber-banding: inside bounds is unchanged; straddling multi-monitor seam does not rubber-band;
        // dragging past outer bounds is elastic and strictly bounded on-screen.
        let insideOrigin = CGPoint(x: 200, y: 200)
        XCTAssertEqual(
            MiniplayerSnapper.rubberBandedOrigin(proposed: insideOrigin, size: panelSize, screens: [primaryScreen]),
            insideOrigin
        )
        let seamOrigin = CGPoint(x: 1300, y: 200)
        XCTAssertEqual(
            MiniplayerSnapper.rubberBandedOrigin(proposed: seamOrigin, size: panelSize, screens: [primaryScreen, secondaryScreen]),
            seamOrigin
        )

        let mildLeft = MiniplayerSnapper.rubberBandedOrigin(
            proposed: CGPoint(x: -50, y: 200),
            size: panelSize,
            screens: [primaryScreen]
        )
        XCTAssertLessThan(mildLeft.x, 0)
        XCTAssertGreaterThan(mildLeft.x, -50, "Rubber band must pull back against left overshoot")

        let extremeLeft = MiniplayerSnapper.rubberBandedOrigin(
            proposed: CGPoint(x: -10_000, y: -10_000),
            size: panelSize,
            screens: [primaryScreen]
        )
        XCTAssertGreaterThan(extremeLeft.x, -panelSize.width * 0.45, "Panel must never disappear off left edge")
        XCTAssertGreaterThan(extremeLeft.y, -panelSize.height * 0.45, "Panel must never disappear off bottom edge")

        let extremeRight = MiniplayerSnapper.rubberBandedOrigin(
            proposed: CGPoint(x: 10_000, y: 10_000),
            size: panelSize,
            screens: [primaryScreen]
        )
        XCTAssertLessThan(extremeRight.x, primaryScreen.maxX, "Panel must stay visible on right edge")
        XCTAssertLessThan(extremeRight.y, primaryScreen.maxY, "Panel must stay visible on top edge")

        // MiniplayerResizeMath: clamping [240, 65% width], height bound, aspect lock, docked pinning, floating anchor.
        let minSize = MiniplayerResizeMath.clampedViewportSize(
            proposedWidth: 100,
            aspectRatio: 16.0 / 9.0,
            visibleFrame: primaryScreen
        )
        XCTAssertEqual(minSize.width, 240, accuracy: 0.01)
        XCTAssertEqual(minSize.width / minSize.height, 16.0 / 9.0, accuracy: 0.001)

        let maxLandscape = MiniplayerResizeMath.clampedViewportSize(
            proposedWidth: 1400,
            aspectRatio: 16.0 / 9.0,
            visibleFrame: primaryScreen
        )
        XCTAssertEqual(maxLandscape.width, floor(primaryScreen.width * 0.65), accuracy: 0.01)
        XCTAssertEqual(maxLandscape.width / maxLandscape.height, 16.0 / 9.0, accuracy: 0.001)

        // Portrait 9:16 video must clamp width so panel height fits inside visibleFrame.height - 2 * padding.
        let maxPortrait = MiniplayerResizeMath.clampedViewportSize(
            proposedWidth: 900,
            aspectRatio: 9.0 / 16.0,
            visibleFrame: primaryScreen,
            padding: 20
        )
        XCTAssertLessThanOrEqual(maxPortrait.height + MiniplayerResizeMath.defaultPanelExtra, primaryScreen.height - 40 + 0.5)
        XCTAssertEqual(maxPortrait.width / maxPortrait.height, 9.0 / 16.0, accuracy: 0.001)

        // Outer-corner pinning for all 4 docked corners.
        for corner in MiniplayerCorner.allCases {
            let initial = MiniplayerSnapper.cornerFrame(
                corner: corner,
                panelSize: CGSize(width: 368, height: 210),
                in: primaryScreen,
                padding: 20
            )
            let resized = MiniplayerResizeMath.resizedFrame(
                currentFrame: initial,
                proposedViewportWidth: 520,
                aspectRatio: 16.0 / 9.0,
                dockedCorner: corner,
                anchorInScreen: nil,
                visibleFrame: primaryScreen
            )
            switch corner {
            case .topLeft:
                XCTAssertEqual(resized.minX, initial.minX, accuracy: 0.01)
                XCTAssertEqual(resized.maxY, initial.maxY, accuracy: 0.01)
            case .topRight:
                XCTAssertEqual(resized.maxX, initial.maxX, accuracy: 0.01)
                XCTAssertEqual(resized.maxY, initial.maxY, accuracy: 0.01)
            case .bottomLeft:
                XCTAssertEqual(resized.minX, initial.minX, accuracy: 0.01)
                XCTAssertEqual(resized.minY, initial.minY, accuracy: 0.01)
            case .bottomRight:
                XCTAssertEqual(resized.maxX, initial.maxX, accuracy: 0.01)
                XCTAssertEqual(resized.minY, initial.minY, accuracy: 0.01)
            }
        }

        // Cursor-anchor preservation when floating (dockedCorner == nil).
        let floating = CGRect(x: 400, y: 300, width: 368, height: 210)
        let anchor = CGPoint(x: floating.minX + floating.width * 0.25, y: floating.minY + floating.height * 0.75)
        let resizedFloating = MiniplayerResizeMath.resizedFrame(
            currentFrame: floating,
            proposedViewportWidth: 540,
            aspectRatio: 16.0 / 9.0,
            dockedCorner: nil,
            anchorInScreen: anchor,
            visibleFrame: primaryScreen
        )
        let newU = (anchor.x - resizedFloating.minX) / resizedFloating.width
        let newV = (anchor.y - resizedFloating.minY) / resizedFloating.height
        XCTAssertEqual(newU, 0.25, accuracy: 0.01)
        XCTAssertEqual(newV, 0.75, accuracy: 0.01)
    }

    // MARK: - 2. Real NSEvent Gesture Dispatch on Live MiniplayerPanel

    func testMiniplayerRealEventTrackpadPanWheelPinchDragAndDoubleClick() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerLongVideoFixtureRoutes()
        AutoPictureInPicture.useNativePiP = false
        AereSettings.shared.setAutoPictureInPicture(true)
        defer {
            AutoPictureInPicture.useNativePiP = false
            AereSettings.shared.setAutoPictureInPicture(false)
        }

        let browser = try browser
        let auto = browser.autoPictureInPicture

        let video = try await openTabAndWait(fixtureURL("/media/long-video"))
        let wv = try webView(of: video)
        try await startLongVideoPlayback(of: video)
        let paneSize = wv.frame.size
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let presented = await waitUntil(timeout: 8) { auto.miniplayer.isPresented }
        XCTAssertTrue(presented)

        let panel = auto.miniplayer.panel
        let visibleFrame = panel.activeScreenVisibleFrame()
        XCTAssertEqual(panel.dockedCorner, .bottomRight)

        // Overlay covers full cardRect above viewportContainer so WKWebView never steals events.
        let cardCenterInCard = NSPoint(x: panel.cardView.bounds.midX, y: panel.cardView.bounds.midY)
        XCTAssertTrue(panel.cardView.hitTest(cardCenterInCard) === panel.hudContainer)
        XCTAssertNil(panel.cardView.viewportContainer.hitTest(NSPoint(x: 50, y: 50)))

        // 1. Two-finger trackpad scrollWheel pan (.began -> .changed -> .ended) snaps to top-left; momentum ignored.
        let panelCenter = NSPoint(x: panel.cardView.bounds.midX, y: panel.cardView.bounds.midY)
        var t = ProcessInfo.processInfo.systemUptime
        func sendTrackpad(dx: Int32, dy: Int32, phase: ScrollPhase, momentum: ScrollMomentum = .none, dt: TimeInterval = 0.012) {
            t += dt
            if let event = makeScrollEvent(at: panelCenter, in: panel, dx: dx, dy: dy, phase: phase, momentum: momentum, continuous: true, timestamp: t) {
                panel.sendEvent(event)
            }
        }

        sendTrackpad(dx: 0, dy: 0, phase: .began)
        XCTAssertTrue(panel.isDragging)
        XCTAssertNil(panel.dockedCorner)

        // Fingers move left (dx < 0) and up (dy < 0 in natural scrolling) -> panel moves left & +Y up toward topLeft.
        let stepX = -Int32(max(80, visibleFrame.width / 8))
        let stepY = -Int32(max(80, visibleFrame.height / 6))
        for _ in 0..<6 {
            sendTrackpad(dx: stepX, dy: stepY, phase: .changed)
        }
        sendTrackpad(dx: 0, dy: 0, phase: .ended)

        XCTAssertFalse(panel.isDragging)
        XCTAssertEqual(panel.dockedCorner, .topLeft)
        let expectedTopLeft = MiniplayerSnapper.cornerFrame(corner: .topLeft, panelSize: panel.frame.size, in: visibleFrame)
        XCTAssertEqual(panel.frame.minX, expectedTopLeft.minX, accuracy: 1.0)
        XCTAssertEqual(panel.frame.maxY, expectedTopLeft.maxY, accuracy: 1.0)

        // Momentum tail after .ended must be ignored completely (zero drift).
        let frameBeforeMomentum = panel.frame
        sendTrackpad(dx: 40, dy: 40, phase: .none, momentum: .begin)
        sendTrackpad(dx: 80, dy: 80, phase: .none, momentum: .continue)
        sendTrackpad(dx: 0, dy: 0, phase: .none, momentum: .end)
        XCTAssertEqual(panel.frame, frameBeforeMomentum)

        // 2. Discrete mouse scroll wheel adjusts volume without moving panel.
        _ = try await evaluateJavaScript("(() => { const v = document.getElementById('long-video'); v.volume = 0.8; v.muted = false; return 0; })()", in: wv)
        let frameBeforeWheel = panel.frame
        for _ in 0..<4 {
            t += 0.02
            if let wheelDown = makeScrollEvent(at: panelCenter, in: panel, dx: 0, dy: -2, phase: .none, momentum: .none, continuous: false, timestamp: t) {
                panel.sendEvent(wheelDown)
            }
        }
        let decreasedVol = await waitUntilAsync(timeout: 5) {
            let vol = (try? await self.evaluateJavaScript("document.getElementById('long-video').volume", in: wv) as? Double) ?? 1
            return vol < 0.6
        }
        XCTAssertTrue(decreasedVol, "Discrete scroll down must decrease video volume")
        XCTAssertEqual(panel.frame, frameBeforeWheel, "Discrete wheel must never move MiniplayerPanel")

        // Increasing volume from 0 / muted unmutes automatically and clamps to [0, 1].
        _ = try await evaluateJavaScript("(() => { const v = document.getElementById('long-video'); v.volume = 0.1; v.muted = true; return 0; })()", in: wv)
        for _ in 0..<25 {
            t += 0.01
            if let wheelUp = makeScrollEvent(at: panelCenter, in: panel, dx: 0, dy: 2, phase: .none, momentum: .none, continuous: false, timestamp: t) {
                panel.sendEvent(wheelUp)
            }
        }
        let unmutedAndClamped = await waitUntilAsync(timeout: 5) {
            let res = try? await self.evaluateJavaScript(
                "(() => { const v = document.getElementById('long-video'); return { vol: v.volume, muted: v.muted }; })()",
                in: wv
            ) as? [String: Any]
            let vol = res?["vol"] as? Double ?? 0
            let muted = res?["muted"] as? Bool ?? true
            return abs(vol - 1.0) < 0.001 && !muted
        }
        XCTAssertTrue(unmutedAndClamped, "Discrete scroll up must unmute and clamp volume at 1.0")
        XCTAssertEqual(panel.frame, frameBeforeWheel)

        // 3. Magnify pinch/spread resizes within [240, 65% width], locks aspect, pins outer corner, never resizes the WKWebView (#910).
        let topLeftOriginBeforePinch = CGPoint(x: panel.frame.minX, y: panel.frame.maxY)
        if let grow = makeMagnifyEvent(0.6, at: panelCenter, in: panel) {
            panel.sendEvent(grow)
        } else {
            panel.resizeViewport(width: 576)
        }
        let maxAllowedWidth = MiniplayerResizeMath.maxViewportWidth(aspectRatio: panel.videoAspectRatio, visibleFrame: visibleFrame)
        let grownWidth = panel.viewportContainer.bounds.width
        XCTAssertGreaterThan(grownWidth, MiniplayerPanel.defaultViewportWidth + 50)
        XCTAssertLessThanOrEqual(grownWidth, maxAllowedWidth + 0.5)
        XCTAssertEqual(
            panel.viewportContainer.bounds.width / panel.viewportContainer.bounds.height,
            panel.videoAspectRatio,
            accuracy: 0.01
        )
        XCTAssertEqual(panel.frame.minX, topLeftOriginBeforePinch.x, accuracy: 1.0, "Top-left corner minX stays pinned during resize")
        XCTAssertEqual(panel.frame.maxY, topLeftOriginBeforePinch.y, accuracy: 1.0, "Top-left corner maxY stays pinned during resize")
        XCTAssertEqual(wv.frame.size, paneSize, "A pinch resizes the panel, never the web view (it keeps its pane size)")

        // Shrink below 240 clamps to 240; grow huge clamps to 65% visibleFrame width (or height bound).
        if let shrink = makeMagnifyEvent(-0.85, at: panelCenter, in: panel) {
            panel.sendEvent(shrink)
            XCTAssertEqual(panel.viewportContainer.bounds.width, 240, accuracy: 1.0)
        }
        // Big enough to pass the cap from 240 on any screen (a 5120-wide display's cap is past 240 x 5).
        let hugeGrowAmount = max(4.0, Double(maxAllowedWidth / MiniplayerResizeMath.minViewportWidth) * 2)
        if let hugeGrow = makeMagnifyEvent(hugeGrowAmount, at: panelCenter, in: panel) {
            panel.sendEvent(hugeGrow)
            XCTAssertEqual(panel.viewportContainer.bounds.width, maxAllowedWidth, accuracy: 1.0)
        }
        XCTAssertEqual(wv.frame.size, paneSize)
        // Reset back to comfortable size before dragging.
        panel.resizeViewport(width: 360)

        // Floating magnify (dockedCorner == nil) preserves cursor anchor inside visibleFrame.
        panel.dockedCorner = nil
        panel.setFrameOrigin(NSPoint(x: visibleFrame.minX + 350, y: visibleFrame.minY + 250))
        let floatingAnchorLocal = NSPoint(x: panel.frame.width * 0.25, y: panel.frame.height * 0.75)
        let floatingAnchorScreenBefore = panel.convertPoint(toScreen: floatingAnchorLocal)
        if let floatGrow = makeMagnifyEvent(0.4, at: floatingAnchorLocal, in: panel) {
            panel.sendEvent(floatGrow)
            let newU = (floatingAnchorScreenBefore.x - panel.frame.minX) / panel.frame.width
            let newV = (floatingAnchorScreenBefore.y - panel.frame.minY) / panel.frame.height
            XCTAssertEqual(newU, 0.25, accuracy: 0.02)
            XCTAssertEqual(newV, 0.75, accuracy: 0.02)
        }
        panel.resizeViewport(width: 360)
        panel.snapToNearestCorner()

        // Cancelled trackpad pan zeroes velocity and snaps to nearest corner.
        sendTrackpad(dx: 0, dy: 0, phase: .began)
        sendTrackpad(dx: 120, dy: 0, phase: .changed)
        sendTrackpad(dx: 0, dy: 0, phase: .cancelled)
        XCTAssertFalse(panel.isDragging)
        XCTAssertNotNil(panel.dockedCorner)

        // 4. Single-finger click-drag pans and snaps to bottom-left corner.
        let dragStart = NSPoint(x: panel.cardView.bounds.midX, y: panel.cardView.bounds.midY)
        let dragEnd = NSPoint(x: dragStart.x, y: dragStart.y - (visibleFrame.height * 0.75))
        driver.dragPath(from: dragStart, to: dragEnd, steps: 8, in: panel)
        XCTAssertFalse(panel.isDragging)
        XCTAssertEqual(panel.dockedCorner, .bottomLeft)
        let expectedBottomLeft = MiniplayerSnapper.cornerFrame(corner: .bottomLeft, panelSize: panel.frame.size, in: visibleFrame)
        XCTAssertEqual(panel.frame.minX, expectedBottomLeft.minX, accuracy: 1.0)
        XCTAssertEqual(panel.frame.minY, expectedBottomLeft.minY, accuracy: 1.0)

        // Multi-monitor throw via virtual second screen.
        let secondMonitor = CGRect(x: visibleFrame.maxX, y: visibleFrame.minY, width: 1600, height: visibleFrame.height)
        panel.screensProvider = { [visibleFrame, secondMonitor] }
        defer { panel.screensProvider = nil }
        let throwSteps = 6
        let throwStepX = Int32(ceil((secondMonitor.minX + 400 - panel.frame.midX) / CGFloat(throwSteps)))
        sendTrackpad(dx: 0, dy: 0, phase: .began, dt: 0.01)
        for _ in 0..<throwSteps {
            sendTrackpad(dx: throwStepX, dy: 0, phase: .changed, dt: 0.008)
        }
        sendTrackpad(dx: 0, dy: 0, phase: .ended, dt: 0.008)
        XCTAssertTrue(secondMonitor.contains(CGPoint(x: panel.frame.midX, y: panel.frame.midY)), "Multi-monitor throw must land on second monitor")
        panel.screensProvider = nil
        panel.snapToNearestCorner()

        // 5. Double-click on video surface jumps back to source tab cleanly with zero reload.
        let doubleClickPoint = NSPoint(x: panel.cardView.bounds.midX, y: panel.cardView.bounds.midY)
        sendMouseClick(at: doubleClickPoint, clickCount: 2, in: panel)
        let returned = await waitUntil(timeout: 8) {
            !auto.miniplayer.isPresented && browser.selectedTabID == video.id && wv.window === window
        }
        XCTAssertTrue(returned, "Double-clicking video surface must return to source tab")
        XCTAssertTrue(wv.superview is TabPaneView)
        XCTAssertTrue(CATransform3DEqualToTransform(try XCTUnwrap(wv.layer?.transform), CATransform3DIdentity))
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: - 3. Scribble Hover Overlay HUD & Playback Controls E2E

    func testMiniplayerScribbleHoverHUDAndPlaybackControls() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerLongVideoFixtureRoutes()
        AutoPictureInPicture.useNativePiP = false
        AereSettings.shared.setAutoPictureInPicture(true)
        defer {
            AutoPictureInPicture.useNativePiP = false
            AereSettings.shared.setAutoPictureInPicture(false)
        }

        let browser = try browser
        let auto = browser.autoPictureInPicture

        let video = try await openTabAndWait(fixtureURL("/media/long-video"))
        let wv = try webView(of: video)
        try await startLongVideoPlayback(of: video)

        let other = try await openTabAndWait(fixtureURL("/page-a"))
        let presented = await waitUntil(timeout: 8) { auto.miniplayer.isPresented }
        XCTAssertTrue(presented)
        XCTAssertTrue(auto.miniplayer.isPollingActive, "0.25s media poll timer must run while presented")

        let panel = auto.miniplayer.panel
        let hud = panel.hudContainer

        // Verify NSTrackingArea uses .activeAlways so hover works on non-activating floating panel.
        let area = try XCTUnwrap(hud.trackingArea)
        XCTAssertTrue(area.options.contains(.activeAlways))
        XCTAssertTrue(area.options.contains(.mouseEnteredAndExited))
        XCTAssertTrue(area.options.contains(.mouseMoved))
        XCTAssertTrue(area.options.contains(.inVisibleRect))

        // Initially hidden via alphaValue (buttons stay accessible & not isHidden).
        XCTAssertEqual(hud.alphaValue, 0, accuracy: 0.01)
        XCTAssertFalse(panel.closeButton.isHidden)
        XCTAssertFalse(panel.backToTabButton.isHidden)

        // Hover in -> HUD reveals; hover out -> HUD hides.
        sendHover(entering: true, in: hud, window: panel)
        XCTAssertEqual(hud.alphaValue, 1, accuracy: 0.01)
        XCTAssertTrue(hud.isHUDVisible)

        // Capture HUD bitmap in Light & Dark appearance to confirm Scribble rendering doesn't crash and draws ink/accent.
        let lightShot = driver.captureBitmap(for: hud)
        XCTAssertNotNil(lightShot)

        sendHover(entering: false, in: hud, window: panel)
        XCTAssertEqual(hud.alphaValue, 0, accuracy: 0.01)
        XCTAssertFalse(hud.isHUDVisible)

        sendHover(entering: true, in: hud, window: panel)
        XCTAssertTrue(hud.isHUDVisible)

        // Play/Pause button toggles <video>.paused and accessibilityValue.
        let playBtnCenter = hud.playPauseButton.convert(
            NSPoint(x: hud.playPauseButton.bounds.midX, y: hud.playPauseButton.bounds.midY),
            to: nil
        )
        driver.clickInWindow(at: playBtnCenter, in: panel)
        let paused = await waitUntilAsync(timeout: 5) {
            let domPaused = (try? await self.evaluateJavaScript("document.getElementById('long-video').paused", in: wv) as? Bool) == true
            return domPaused && panel.playPauseButton.accessibilityValue() as? String == "paused"
        }
        XCTAssertTrue(paused)
        XCTAssertEqual(panel.playPauseButton.accessibilityLabel(), "Play")

        driver.clickInWindow(at: playBtnCenter, in: panel)
        let playing = await waitUntilAsync(timeout: 5) {
            let domPaused = (try? await self.evaluateJavaScript("document.getElementById('long-video').paused", in: wv) as? Bool) == false
            return domPaused && panel.playPauseButton.accessibilityValue() as? String == "playing"
        }
        XCTAssertTrue(playing)
        XCTAssertEqual(panel.playPauseButton.accessibilityLabel(), "Pause")

        // Skip +15s and Skip -15s adjust <video>.currentTime on 30 s video.
        _ = try await evaluateJavaScript("document.getElementById('long-video').currentTime = 2.0; 0", in: wv)
        let skipFwdCenter = hud.skipForwardButton.convert(
            NSPoint(x: hud.skipForwardButton.bounds.midX, y: hud.skipForwardButton.bounds.midY),
            to: nil
        )
        driver.clickInWindow(at: skipFwdCenter, in: panel)
        let skippedForward = await waitUntilAsync(timeout: 5) {
            let t = (try? await self.evaluateJavaScript("document.getElementById('long-video').currentTime", in: wv) as? Double) ?? 0
            return t >= 15.0 && t <= 22.0
        }
        XCTAssertTrue(skippedForward, "+15s skip must advance currentTime by ~15s")

        let skipBackCenter = hud.skipBackButton.convert(
            NSPoint(x: hud.skipBackButton.bounds.midX, y: hud.skipBackButton.bounds.midY),
            to: nil
        )
        driver.clickInWindow(at: skipBackCenter, in: panel)
        let skippedBack = await waitUntilAsync(timeout: 5) {
            let t = (try? await self.evaluateJavaScript("document.getElementById('long-video').currentTime", in: wv) as? Double) ?? 99
            return t < 6.0 && t >= 0
        }
        XCTAssertTrue(skippedBack, "-15s skip must rewind currentTime toward 0")

        // Clamping check: Skip -15s near start clamps >= 0; Skip +15s near end clamps <= duration.
        driver.clickInWindow(at: skipBackCenter, in: panel)
        let clampedZero = await waitUntilAsync(timeout: 5) {
            let t = (try? await self.evaluateJavaScript("document.getElementById('long-video').currentTime", in: wv) as? Double) ?? -1
            return t >= 0 && t < 3.0
        }
        XCTAssertTrue(clampedZero)

        // Scrub bar click & drag seeks <video>.currentTime to fraction & updates accessibilityValue.
        let scrubTrack = panel.scrubBar.trackRect
        let targetMidInWindow = panel.scrubBar.convert(NSPoint(x: scrubTrack.midX, y: scrubTrack.midY), to: nil)
        driver.clickInWindow(at: targetMidInWindow, in: panel)
        let scrubbedToHalf = await waitUntilAsync(timeout: 5) {
            let t = (try? await self.evaluateJavaScript("document.getElementById('long-video').currentTime", in: wv) as? Double) ?? 0
            let val = Double(panel.scrubBar.accessibilityValue() as? String ?? "0") ?? 0
            return abs(t - 15.0) < 3.0 && abs(val - 0.50) < 0.12
        }
        XCTAssertTrue(scrubbedToHalf, "Clicking scrub bar midpoint must seek to ~50% (15s)")

        let dragFrom = panel.scrubBar.convert(NSPoint(x: scrubTrack.minX + scrubTrack.width * 0.25, y: scrubTrack.midY), to: nil)
        let dragTo = panel.scrubBar.convert(NSPoint(x: scrubTrack.minX + scrubTrack.width * 0.80, y: scrubTrack.midY), to: nil)
        // Exiting hover while scrubbing must keep HUD visible until scrub mouseUp.
        if let downEvent = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: dragFrom,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: panel.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        ) {
            panel.sendEvent(downEvent)
            XCTAssertTrue(panel.scrubBar.isScrubbing)
            sendHover(entering: false, in: hud, window: panel)
            XCTAssertTrue(hud.isHUDVisible, "HUD must stay visible while actively scrubbing")
            if let upEvent = NSEvent.mouseEvent(
                with: .leftMouseUp,
                location: dragFrom,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime + 0.01,
                windowNumber: panel.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 0
            ) {
                panel.sendEvent(upEvent)
            }
            XCTAssertFalse(panel.scrubBar.isScrubbing)
            XCTAssertFalse(hud.isHUDVisible, "HUD hides once scrubbing finishes while pointer is outside")
            sendHover(entering: true, in: hud, window: panel)
        }
        driver.dragPath(from: dragFrom, to: dragTo, steps: 6, in: panel)
        let draggedTo80 = await waitUntilAsync(timeout: 5) {
            let t = (try? await self.evaluateJavaScript("document.getElementById('long-video').currentTime", in: wv) as? Double) ?? 0
            return t >= 21.0 && t <= 29.0
        }
        XCTAssertTrue(draggedTo80, "Dragging scrub bar to 80% must seek to ~24s")

        // Mute button toggles <video>.muted and accessibilityValue.
        let muteBtnCenter = hud.muteButton.convert(
            NSPoint(x: hud.muteButton.bounds.midX, y: hud.muteButton.bounds.midY),
            to: nil
        )
        driver.clickInWindow(at: muteBtnCenter, in: panel)
        let muted = await waitUntilAsync(timeout: 5) {
            let domMuted = (try? await self.evaluateJavaScript("document.getElementById('long-video').muted", in: wv) as? Bool) == true
            return domMuted && panel.muteButton.accessibilityValue() as? String == "muted"
        }
        XCTAssertTrue(muted)

        driver.clickInWindow(at: muteBtnCenter, in: panel)
        let unmuted = await waitUntilAsync(timeout: 5) {
            let domMuted = (try? await self.evaluateJavaScript("document.getElementById('long-video').muted", in: wv) as? Bool) == false
            return domMuted && panel.muteButton.accessibilityValue() as? String == "unmuted"
        }
        XCTAssertTrue(unmuted)

        // Minimize dismisses the panel while audio keeps playing and stops the poll timer (2026-12-09: × pauses).
        XCTAssertTrue(driver.pressElement(identifier: "aere.miniplayerMinimizeButton", in: panel))
        let closed = await waitUntil(timeout: 5) { !auto.miniplayer.isPresented && !auto.miniplayer.isPollingActive }
        XCTAssertTrue(closed)
        XCTAssertEqual(browser.selectedTabID, other.id)
        let stillPlaying = try await evaluateJavaScript("!document.getElementById('long-video').paused", in: wv) as? Bool
        XCTAssertEqual(stillPlaying, true)

        // Re-open manually and verify Back-to-Tab button returns cleanly & stops timer.
        let manualDone = expectation(description: "manual reopen")
        auto.enterManual(itemID: video.id, workspace: browser.workspace) { _ in manualDone.fulfill() }
        await fulfillment(of: [manualDone], timeout: 8)
        XCTAssertTrue(auto.miniplayer.isPresented)
        XCTAssertTrue(auto.miniplayer.isPollingActive)

        XCTAssertTrue(driver.pressElement(identifier: "aere.miniplayerBackToTabButton", in: panel))
        let backToTab = await waitUntil(timeout: 8) {
            !auto.miniplayer.isPresented && !auto.miniplayer.isPollingActive && browser.selectedTabID == video.id && wv.window === window
        }
        XCTAssertTrue(backToTab)
        XCTAssertFalse(NSApp.isActive)
    }

    func testMiniplayerHUDTimerCleanupAndRapidSwitchEdgeCases() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Dark"])
        registerLongVideoFixtureRoutes()
        AutoPictureInPicture.useNativePiP = false
        AereSettings.shared.setAutoPictureInPicture(true)
        defer {
            AutoPictureInPicture.useNativePiP = false
            AereSettings.shared.setAutoPictureInPicture(false)
        }

        let browser = try browser
        let auto = browser.autoPictureInPicture

        // 1. Closing tab while HUD timer is polling stops timer cleanly.
        let video = try await openTabAndWait(fixtureURL("/media/long-video"))
        try await startLongVideoPlayback(of: video)
        let other = try await openTabAndWait(fixtureURL("/page-a"))
        let presented = await waitUntil(timeout: 8) { auto.miniplayer.isPresented && auto.miniplayer.isPollingActive }
        XCTAssertTrue(presented)

        // Verify dark appearance HUD renders cleanly.
        sendHover(entering: true, in: auto.miniplayer.panel.hudContainer, window: auto.miniplayer.panel)
        XCTAssertNotNil(driver.captureBitmap(for: auto.miniplayer.panel.hudContainer))

        browser.closeTab(id: video.id)
        let cleanedOnClose = await waitUntil(timeout: 5) {
            !auto.miniplayer.isPresented && !auto.miniplayer.isPollingActive && !auto.miniplayer.panel.isSnapAnimating
        }
        XCTAssertTrue(cleanedOnClose, "Closing hosted tab must stop HUD poll timer immediately")

        // 2. Rapid switching & window close leave zero leaked timers or panels.
        let video2 = try await openTabAndWait(fixtureURL("/media/long-video"))
        try await startLongVideoPlayback(of: video2)
        for _ in 0..<8 {
            browser.selectTab(id: other.id)
            browser.selectTab(id: video2.id)
        }
        browser.selectTab(id: other.id)
        let settled = await waitUntil(timeout: 8) { auto.miniplayer.isPresented && auto.miniplayer.isPollingActive }
        XCTAssertTrue(settled)

        auto.tearDownAll()
        XCTAssertFalse(auto.miniplayer.isPresented)
        XCTAssertFalse(auto.miniplayer.isPollingActive)
        XCTAssertFalse(auto.miniplayer.panel.isSnapAnimating)
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: - 4. Adversarial Edge Cases, Interleaved Gestures & Regression Tests

    func testMiniplayerAdversarialPhysicsDegenerateAndHUDLayout() throws {
        // Degenerate / empty / negative / non-finite screens and inputs in MiniplayerSnapper & MiniplayerResizeMath.
        let panelSize = CGSize(width: 368, height: 210)
        let invalidScreens: [CGRect] = [
            .null,
            .zero,
            CGRect(x: 0, y: 0, width: -500, height: -300),
            CGRect(x: CGFloat.nan, y: 0, width: 1440, height: 900),
            CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 900),
        ]
        XCTAssertNil(MiniplayerSnapper.snapTarget(
            panelSize: panelSize,
            currentCenter: CGPoint(x: 200, y: 200),
            velocity: .zero,
            screens: invalidScreens
        ))
        XCTAssertNil(MiniplayerSnapper.snapTarget(
            panelSize: panelSize,
            currentCenter: CGPoint(x: CGFloat.nan, y: 200),
            velocity: CGVector(dx: CGFloat.infinity, dy: -CGFloat.infinity),
            screens: [CGRect(x: 0, y: 0, width: 1440, height: 900)]
        ))

        let validScreen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let snappedWithNaNVelocity = try XCTUnwrap(MiniplayerSnapper.snapTarget(
            panelSize: panelSize,
            currentCenter: CGPoint(x: 200, y: 200),
            velocity: CGVector(dx: CGFloat.nan, dy: CGFloat.infinity),
            screens: invalidScreens + [validScreen]
        ))
        XCTAssertEqual(snappedWithNaNVelocity.screenIndex, invalidScreens.count)
        XCTAssertTrue(snappedWithNaNVelocity.frame.origin.x.isFinite && snappedWithNaNVelocity.frame.origin.y.isFinite)

        let rbFallback = MiniplayerSnapper.rubberBandedOrigin(
            proposed: CGPoint(x: 100, y: 100),
            size: panelSize,
            screens: invalidScreens
        )
        XCTAssertEqual(rbFallback, CGPoint(x: 100, y: 100))

        for badScreen in invalidScreens {
            XCTAssertEqual(
                MiniplayerResizeMath.maxViewportWidth(aspectRatio: 16.0 / 9.0, visibleFrame: badScreen),
                MiniplayerResizeMath.minViewportWidth
            )
            let size = MiniplayerResizeMath.clampedViewportSize(
                proposedWidth: 500,
                aspectRatio: .nan,
                visibleFrame: badScreen
            )
            XCTAssertTrue(size.width.isFinite && size.height.isFinite)
            XCTAssertEqual(size.width, MiniplayerResizeMath.minViewportWidth, accuracy: 0.01)
        }

        // NaN, -Inf, +Inf proposed widths and non-finite anchorInScreen / currentFrame.
        let maxLandscape = MiniplayerResizeMath.maxViewportWidth(aspectRatio: 16.0 / 9.0, visibleFrame: validScreen)
        let nanWidthSize = MiniplayerResizeMath.clampedViewportSize(proposedWidth: .nan, aspectRatio: 16.0 / 9.0, visibleFrame: validScreen)
        XCTAssertEqual(nanWidthSize.width, MiniplayerResizeMath.minViewportWidth, accuracy: 0.01)

        let negInfSize = MiniplayerResizeMath.clampedViewportSize(proposedWidth: -.infinity, aspectRatio: 16.0 / 9.0, visibleFrame: validScreen)
        XCTAssertEqual(negInfSize.width, MiniplayerResizeMath.minViewportWidth, accuracy: 0.01)

        let posInfSize = MiniplayerResizeMath.clampedViewportSize(proposedWidth: .infinity, aspectRatio: 16.0 / 9.0, visibleFrame: validScreen)
        XCTAssertEqual(posInfSize.width, maxLandscape, accuracy: 0.01)

        let nanAnchorFrame = MiniplayerResizeMath.resizedFrame(
            currentFrame: CGRect(x: 300, y: 200, width: 368, height: 210),
            proposedViewportWidth: 420,
            aspectRatio: 16.0 / 9.0,
            dockedCorner: nil,
            anchorInScreen: CGPoint(x: CGFloat.nan, y: CGFloat.infinity),
            visibleFrame: validScreen
        )
        XCTAssertTrue(nanAnchorFrame.origin.x.isFinite && nanAnchorFrame.origin.y.isFinite)
        XCTAssertTrue(nanAnchorFrame.width.isFinite && nanAnchorFrame.height.isFinite)
        XCTAssertTrue(validScreen.contains(nanAnchorFrame))

        // Tall portrait 9:16 video on short screen where visibleFrame.height caps width below 0.65 * width.
        let shortScreen = CGRect(x: 0, y: 0, width: 1440, height: 600)
        let portraitAspect: CGFloat = 9.0 / 16.0
        let portraitMaxWidth = MiniplayerResizeMath.maxViewportWidth(
            aspectRatio: portraitAspect,
            visibleFrame: shortScreen,
            padding: 20
        )
        XCTAssertLessThan(portraitMaxWidth, floor(shortScreen.width * 0.65))
        let portraitSize = MiniplayerResizeMath.clampedViewportSize(
            proposedWidth: 1000,
            aspectRatio: portraitAspect,
            visibleFrame: shortScreen,
            padding: 20
        )
        XCTAssertEqual(portraitSize.width, portraitMaxWidth, accuracy: 0.01)
        XCTAssertLessThanOrEqual(portraitSize.height + MiniplayerResizeMath.defaultPanelExtra, shortScreen.height - 40 + 0.5)

        // HUD layout across minimum width (240 pt), ultra-wide (3:1 -> 240x80), 16:9 (240x135), portrait (9:16),
        // and ultra-short bounds: topPillRect and bottomBarRect + all buttons + scrubBar stay inside bounds & never overlap.
        let hudTestSizes: [NSSize] = [
            NSSize(width: 240, height: 80),   // 3:1 ultra-wide at 240 pt minimum width
            NSSize(width: 240, height: 135),  // 16:9 at 240 pt minimum width
            NSSize(width: 240, height: 427),  // 9:16 portrait at 240 pt minimum width
            NSSize(width: 360, height: 120),  // 3:1 at default width
            NSSize(width: 180, height: 56),   // ultra-short degenerate size
        ]
        for size in hudTestSizes {
            let hud = MiniplayerHUDView(frame: NSRect(origin: .zero, size: size))
            hud.isTesting = true
            hud.layoutSubtreeIfNeeded()

            let pill = hud.topPillRect
            let bar = hud.bottomBarRect
            XCTAssertFalse(pill.isEmpty, "topPillRect must be non-empty at \(size)")
            XCTAssertFalse(bar.isEmpty, "bottomBarRect must be non-empty at \(size)")
            XCTAssertFalse(pill.intersects(bar), "topPillRect and bottomBarRect must never overlap at \(size)")
            XCTAssertTrue(hud.bounds.contains(pill), "topPillRect \(pill) must fit inside \(hud.bounds)")
            XCTAssertTrue(hud.bounds.contains(bar), "bottomBarRect \(bar) must fit inside \(hud.bounds)")

            let controls: [NSView] = [
                hud.backToTabButton,
                hud.closeButton,
                hud.scrubBar,
                hud.skipBackButton,
                hud.playPauseButton,
                hud.skipForwardButton,
                hud.muteButton,
            ]
            for control in controls {
                XCTAssertGreaterThan(control.frame.width, 0, "Control \(control.identifier?.rawValue ?? "") width > 0 at \(size)")
                XCTAssertGreaterThan(control.frame.height, 0, "Control \(control.identifier?.rawValue ?? "") height > 0 at \(size)")
                XCTAssertTrue(hud.bounds.contains(control.frame), "Control \(control.frame) must stay inside \(hud.bounds)")
            }
            XCTAssertNotNil(driver.captureBitmap(for: hud), "Scribble HUD draw must succeed at \(size)")
        }
    }

    func testMiniplayerAdversarialGesturesAndMultiMonitorSecondaryPinch() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerLongVideoFixtureRoutes()
        AutoPictureInPicture.useNativePiP = false
        AereSettings.shared.setAutoPictureInPicture(true)
        defer {
            AutoPictureInPicture.useNativePiP = false
            AereSettings.shared.setAutoPictureInPicture(false)
        }

        let browser = try browser
        let auto = browser.autoPictureInPicture

        let video = try await openTabAndWait(fixtureURL("/media/long-video"))
        let wv = try webView(of: video)
        try await startLongVideoPlayback(of: video)
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let presented = await waitUntil(timeout: 8) { auto.miniplayer.isPresented }
        XCTAssertTrue(presented)

        let panel = auto.miniplayer.panel
        let primaryScreen = panel.activeScreenVisibleFrame()
        let panelCenter = NSPoint(x: panel.cardView.bounds.midX, y: panel.cardView.bounds.midY)
        var t = ProcessInfo.processInfo.systemUptime

        func sendTrackpad(
            dx: Int32,
            dy: Int32,
            phase: ScrollPhase,
            momentum: ScrollMomentum = .none,
            natural: Bool = true,
            dt: TimeInterval = 0.012
        ) {
            t += dt
            if let event = makeScrollEvent(
                at: panelCenter,
                in: panel,
                dx: dx,
                dy: dy,
                phase: phase,
                momentum: momentum,
                continuous: true,
                natural: natural,
                timestamp: t
            ) {
                panel.sendEvent(event)
            }
        }

        // 1. Natural scrolling OFF (isDirectionInvertedFromDevice == false):
        // With non-natural scrolling, delta runs opposite to finger direction:
        // fingers moving LEFT & UP -> dx > 0, dy > 0 -> panel moves LEFT (-X) & UP (+Y) toward topLeft.
        // Steps scale with the screen so each pan crosses its middle on any display (a 5120-wide one too).
        let panStepX = Int32(max(100, primaryScreen.width / 8))
        let panStepY = Int32(max(100, primaryScreen.height / 8))
        let originBeforeNonNatural = panel.frame.origin
        sendTrackpad(dx: 0, dy: 0, phase: .began, natural: false)
        sendTrackpad(dx: 80, dy: 80, phase: .changed, natural: false)
        XCTAssertLessThan(panel.frame.origin.x, originBeforeNonNatural.x, "Non-natural dx > 0 (fingers left) must move panel left")
        XCTAssertGreaterThan(panel.frame.origin.y, originBeforeNonNatural.y, "Non-natural dy > 0 (fingers up) must move panel +Y up")
        for _ in 0..<6 {
            sendTrackpad(dx: panStepX, dy: panStepY, phase: .changed, natural: false)
        }
        sendTrackpad(dx: 0, dy: 0, phase: .ended, natural: false)
        XCTAssertFalse(panel.isDragging)
        XCTAssertEqual(panel.dockedCorner, .topLeft)

        // Natural scrolling ON (isDirectionInvertedFromDevice == true):
        // fingers moving RIGHT (dx > 0) & DOWN (dy > 0) -> panel moves RIGHT (+X) & DOWN (-Y) toward bottomRight.
        let originBeforeNatural = panel.frame.origin
        sendTrackpad(dx: 0, dy: 0, phase: .began, natural: true)
        sendTrackpad(dx: 80, dy: 80, phase: .changed, natural: true)
        XCTAssertGreaterThan(panel.frame.origin.x, originBeforeNatural.x, "Natural dx > 0 (fingers right) must move panel right")
        XCTAssertLessThan(panel.frame.origin.y, originBeforeNatural.y, "Natural dy > 0 (fingers down) must move panel -Y down")
        for _ in 0..<8 {
            sendTrackpad(dx: panStepX, dy: panStepY, phase: .changed, natural: true)
        }
        sendTrackpad(dx: 0, dy: 0, phase: .ended, natural: true)
        XCTAssertFalse(panel.isDragging)
        XCTAssertEqual(panel.dockedCorner, .bottomRight)

        // 2. Discrete scroll wheel with extreme +/- deltas clamps volume cleanly to [0, 1] and never moves panel.
        let frameBeforeExtremeWheel = panel.frame
        t += 0.02
        if let extremeDown = makeScrollEvent(at: panelCenter, in: panel, dx: 0, dy: -1000, phase: .none, momentum: .none, continuous: false, timestamp: t) {
            panel.sendEvent(extremeDown)
        }
        let volAtZero = await waitUntilAsync(timeout: 5) {
            let vol = (try? await self.evaluateJavaScript("document.getElementById('long-video').volume", in: wv) as? Double) ?? 1
            return abs(vol) < 0.001
        }
        XCTAssertTrue(volAtZero)
        XCTAssertEqual(panel.frame, frameBeforeExtremeWheel)

        t += 0.02
        if let extremeUp = makeScrollEvent(at: panelCenter, in: panel, dx: 0, dy: 1000, phase: .none, momentum: .none, continuous: false, timestamp: t) {
            panel.sendEvent(extremeUp)
        }
        let volAtOne = await waitUntilAsync(timeout: 5) {
            let vol = (try? await self.evaluateJavaScript("document.getElementById('long-video').volume", in: wv) as? Double) ?? 0
            return abs(vol - 1.0) < 0.001
        }
        XCTAssertTrue(volAtOne)
        XCTAssertEqual(panel.frame, frameBeforeExtremeWheel)

        // 3. handleMagnify with NaN, +Inf, and extreme negative (-2.0) magnification.
        let frameBeforeBadMagnify = panel.frame
        if let nanMag = makeMagnifyEvent(.nan, phase: .changed, at: panelCenter, in: panel) {
            panel.sendEvent(nanMag)
            XCTAssertEqual(panel.frame.width, frameBeforeBadMagnify.width, accuracy: 0.5, "NaN magnification must not shrink/corrupt panel")
        }
        if let infMag = makeMagnifyEvent(.infinity, phase: .changed, at: panelCenter, in: panel) {
            panel.sendEvent(infMag)
            XCTAssertEqual(panel.frame.width, frameBeforeBadMagnify.width, accuracy: 0.5, "+Inf magnification must not corrupt panel")
        }
        if let extremeNegMag = makeMagnifyEvent(-2.0, phase: .changed, at: panelCenter, in: panel) {
            panel.sendEvent(extremeNegMag)
            XCTAssertTrue(panel.frame.origin.x.isFinite && panel.frame.origin.y.isFinite)
            XCTAssertGreaterThanOrEqual(panel.viewportContainer.bounds.width, MiniplayerResizeMath.minViewportWidth - 0.5)
        }
        panel.resizeViewport(width: 360)

        // 4. Interleaved gestures & out-of-order phases never leave isDragging or isPinching stuck.
        // 4a. scrollWheel during active magnify (isPinching == true)
        if let magBegan = makeMagnifyEvent(0.05, phase: .began, at: panelCenter, in: panel),
           let magEnded = makeMagnifyEvent(0, phase: .ended, at: panelCenter, in: panel)
        {
            panel.sendEvent(magBegan)
            XCTAssertTrue(panel.isPinching)
            sendTrackpad(dx: -40, dy: -40, phase: .began)
            sendTrackpad(dx: -40, dy: -40, phase: .changed) // no .ended!
            XCTAssertFalse(panel.isDragging, "scrollWheel during active pinch must not leave isDragging stuck")
            panel.sendEvent(magEnded)
            XCTAssertFalse(panel.isPinching)
            XCTAssertFalse(panel.isDragging)
        }

        // 4b. magnify during active scrollWheel pan (isDragging == true)
        sendTrackpad(dx: 0, dy: 0, phase: .began)
        sendTrackpad(dx: -20, dy: -20, phase: .changed)
        XCTAssertTrue(panel.isDragging)
        if let magBegan = makeMagnifyEvent(0.2, phase: .began, at: panelCenter, in: panel),
           let magChanged = makeMagnifyEvent(0.2, phase: .changed, at: panelCenter, in: panel),
           let magEnded = makeMagnifyEvent(0, phase: .ended, at: panelCenter, in: panel)
        {
            panel.sendEvent(magBegan)
            panel.sendEvent(magChanged)
            // (2026-12-09, #1081) A pinch takes over a pan (the fingers' first touch also reads as a scroll).
            XCTAssertTrue(panel.isPinching, "A pinch during a pan takes over")
            XCTAssertFalse(panel.isDragging, "…and the pan is abandoned without a snap")
            panel.sendEvent(magEnded)
            XCTAssertFalse(panel.isPinching)
        }
        sendTrackpad(dx: 0, dy: 0, phase: .ended)
        XCTAssertFalse(panel.isDragging)
        XCTAssertFalse(panel.isPinching)

        // 4c. Out-of-order scrollWheel phases: .changed without .began -> .ended, .ended/.cancelled without .began,
        // .mayBegin -> .cancelled, and coalesced [.began, .ended] / [.mayBegin, .cancelled].
        let cornerBeforeSpurious = panel.dockedCorner
        let frameBeforeSpurious = panel.frame
        sendTrackpad(dx: 0, dy: 0, phase: .ended)
        sendTrackpad(dx: 0, dy: 0, phase: .cancelled)
        XCTAssertFalse(panel.isDragging)
        XCTAssertEqual(panel.dockedCorner, cornerBeforeSpurious)
        XCTAssertEqual(panel.frame, frameBeforeSpurious)

        sendTrackpad(dx: -30, dy: -30, phase: .changed)
        XCTAssertTrue(panel.isDragging)
        sendTrackpad(dx: 0, dy: 0, phase: .ended)
        XCTAssertFalse(panel.isDragging)

        sendTrackpad(dx: 0, dy: 0, phase: .mayBegin)
        XCTAssertFalse(panel.isDragging, "(2026-12-09, #1081) A touch alone doesn't start a pan (it blocked pinch)")
        sendTrackpad(dx: 0, dy: 0, phase: .cancelled)
        XCTAssertFalse(panel.isDragging)
        XCTAssertNotNil(panel.dockedCorner)

        sendTrackpad(dx: -10, dy: -10, phase: .beganAndEnded)
        XCTAssertFalse(panel.isDragging, "Coalesced [.began, .ended] must finish pan cleanly")
        sendTrackpad(dx: 0, dy: 0, phase: .mayBeginAndCancelled)
        XCTAssertFalse(panel.isDragging, "Coalesced [.mayBegin, .cancelled] must finish pan cleanly")

        // 5. Multi-monitor secondary screen pinch: docked on wider secondary monitor pins outer corner &
        // respects secondary monitor's visibleFrame (not primary screen's).
        // Larger than the primary in both directions, so its cap is larger whatever the primary is.
        let secondaryScreen = CGRect(x: primaryScreen.maxX, y: primaryScreen.minY + 40,
                                     width: max(2200, (primaryScreen.width * 1.25).rounded()),
                                     height: max(1100, (primaryScreen.height * 1.25).rounded()))
        panel.screensProvider = { [primaryScreen, secondaryScreen] }
        defer { panel.screensProvider = nil }

        let secTopRight = MiniplayerSnapper.cornerFrame(
            corner: .topRight,
            panelSize: panel.frame.size,
            in: secondaryScreen
        )
        panel.dockedCorner = .topRight
        panel.setFrameOrigin(secTopRight.origin)
        XCTAssertEqual(panel.activeScreenVisibleFrame(), secondaryScreen)

        let secPinnedMaxX = panel.frame.maxX
        let secPinnedMaxY = panel.frame.maxY
        let secMaxAllowed = MiniplayerResizeMath.maxViewportWidth(aspectRatio: panel.videoAspectRatio, visibleFrame: secondaryScreen)
        let primaryMaxAllowed = MiniplayerResizeMath.maxViewportWidth(aspectRatio: panel.videoAspectRatio, visibleFrame: primaryScreen)
        XCTAssertGreaterThan(secMaxAllowed, primaryMaxAllowed)

        let secHugeGrowAmount = max(5.0, Double(secMaxAllowed / max(1, panel.viewportContainer.bounds.width)) * 2)
        if let hugeGrow = makeMagnifyEvent(secHugeGrowAmount, phase: .changed, at: panelCenter, in: panel) {
            panel.sendEvent(hugeGrow)
        } else {
            panel.resizeViewport(width: secMaxAllowed)
        }
        XCTAssertEqual(panel.viewportContainer.bounds.width, secMaxAllowed, accuracy: 1.0, "Pinch on secondary monitor must respect secondary monitor's 65% cap")
        XCTAssertEqual(panel.frame.maxX, secPinnedMaxX, accuracy: 1.0, "Secondary monitor topRight maxX must stay pinned")
        XCTAssertEqual(panel.frame.maxY, secPinnedMaxY, accuracy: 1.0, "Secondary monitor topRight maxY must stay pinned")
        XCTAssertTrue(secondaryScreen.contains(panel.frame), "Resized panel must stay inside secondary monitor visibleFrame")
    }

    func testMiniplayerAdversarialMidOperationInterruptionMuteAndUnknownDuration() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerLongVideoFixtureRoutes()
        AutoPictureInPicture.useNativePiP = false
        AereSettings.shared.setAutoPictureInPicture(true)
        defer {
            AutoPictureInPicture.useNativePiP = false
            AereSettings.shared.setAutoPictureInPicture(false)
        }

        let browser = try browser
        let auto = browser.autoPictureInPicture

        let video = try await openTabAndWait(fixtureURL("/media/long-video"))
        let wv = try webView(of: video)
        try await startLongVideoPlayback(of: video)
        let other = try await openTabAndWait(fixtureURL("/page-a"))
        let presented = await waitUntil(timeout: 8) { auto.miniplayer.isPresented }
        XCTAssertTrue(presented)

        let panel = auto.miniplayer.panel
        let hud = panel.hudContainer
        let tabModel = try XCTUnwrap(browser.workspace.items[video.id]?.tab as? WebKitTab)

        // 1. Single-click with < 3 pt jitter must NOT trigger drag or back-to-tab;
        // Double-click with < 3 pt jitter MUST trigger back-to-tab.
        let surfaceCenter = NSPoint(x: panel.cardView.bounds.midX, y: panel.cardView.bounds.midY)
        let frameBeforeJitter = panel.frame
        sendMouseDragWithUp(from: surfaceCenter, to: NSPoint(x: surfaceCenter.x + 1.5, y: surfaceCenter.y + 1.2), clickCount: 1, in: panel)
        XCTAssertFalse(panel.isDragging)
        XCTAssertEqual(panel.frame, frameBeforeJitter)
        XCTAssertTrue(auto.miniplayer.isPresented, "Single click with < 3pt jitter must not exit miniplayer")

        sendMouseDragWithUp(from: surfaceCenter, to: NSPoint(x: surfaceCenter.x + 1.5, y: surfaceCenter.y - 1.2), clickCount: 2, in: panel)
        let jumpedOnJitterDoubleClick = await waitUntil(timeout: 8) {
            !auto.miniplayer.isPresented && browser.selectedTabID == video.id
        }
        XCTAssertTrue(jumpedOnJitterDoubleClick, "Double-click with < 3pt jitter must still return to source tab")

        // Switch back to other tab so miniplayer presents again.
        browser.selectTab(id: other.id)
        let reopened1 = await waitUntil(timeout: 8) { auto.miniplayer.isPresented }
        XCTAssertTrue(reopened1)

        // 2. Dismissing MiniplayerPanel mid-scrub must clear scrubBar.isScrubbing so re-open resumes live scrub updates.
        sendHover(entering: true, in: hud, window: panel)
        let scrubTrack = panel.scrubBar.trackRect
        let scrubMid = panel.scrubBar.convert(NSPoint(x: scrubTrack.midX, y: scrubTrack.midY), to: nil)
        if let down = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: scrubMid,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: panel.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        ) {
            panel.sendEvent(down)
        }
        XCTAssertTrue(panel.scrubBar.isScrubbing)
        sendHover(entering: false, in: hud, window: panel)
        XCTAssertTrue(hud.isHUDVisible, "HUD must remain visible while scrubbing after mouseExited")

        // Dismiss mid-scrub without mouseUp!
        auto.miniplayer.closeKeepingAudio()
        XCTAssertFalse(auto.miniplayer.isPresented)
        XCTAssertFalse(panel.scrubBar.isScrubbing, "Dismissing panel mid-scrub must reset scrubBar.isScrubbing")
        XCTAssertFalse(hud.isHUDVisible)

        let manual1 = expectation(description: "reopen after mid-scrub dismiss")
        auto.enterManual(itemID: video.id, workspace: browser.workspace) { _ in manual1.fulfill() }
        await fulfillment(of: [manual1], timeout: 8)
        XCTAssertTrue(auto.miniplayer.isPresented)
        XCTAssertFalse(panel.scrubBar.isScrubbing)

        // Stray mouseUp when not scrubbing must not seek.
        _ = try await evaluateJavaScript("document.getElementById('long-video').currentTime = 3.0; 0", in: wv)
        let scrubEnd = panel.scrubBar.convert(NSPoint(x: scrubTrack.minX + scrubTrack.width * 0.9, y: scrubTrack.midY), to: nil)
        if let strayUp = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: scrubEnd,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime + 0.05,
            windowNumber: panel.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 0
        ) {
            panel.sendEvent(strayUp)
        }
        // Poll updates scrub bar back toward ~3s/30s = 0.10 (not blocked by stale isScrubbing, not stuck at 0.90).
        let scrubUpdatesNormally = await waitUntil(timeout: 5) {
            let val = Double(panel.scrubBar.accessibilityValue() as? String ?? "1") ?? 1
            return val < 0.35
        }
        XCTAssertTrue(scrubUpdatesNormally, "Live scrub bar polling must not be blocked after mid-scrub dismiss")

        // 3. Tab page-mute (tab.setAudioMuted(true)) interaction while hosted:
        // 3a. HUD mute button shows "muted" and clicking it unmutes BOTH tab page mute and DOM <video>.muted.
        tabModel.setAudioMuted(true)
        let showsMuted = await waitUntil(timeout: 5) {
            panel.muteButton.accessibilityValue() as? String == "muted"
        }
        XCTAssertTrue(showsMuted, "Tab page mute must show 'muted' on miniplayer HUD mute button")

        sendHover(entering: true, in: hud, window: panel)
        let muteBtnCenter = hud.muteButton.convert(NSPoint(x: hud.muteButton.bounds.midX, y: hud.muteButton.bounds.midY), to: nil)
        driver.clickInWindow(at: muteBtnCenter, in: panel)
        let unmutedBoth = await waitUntilAsync(timeout: 5) {
            let domMuted = (try? await self.evaluateJavaScript("document.getElementById('long-video').muted", in: wv) as? Bool) ?? true
            return !tabModel.state.isAudioMuted && !domMuted && panel.muteButton.accessibilityValue() as? String == "unmuted"
        }
        XCTAssertTrue(unmutedBoth, "Clicking HUD mute must unmute both tab page mute and DOM <video>.muted")

        // 3b. Tab page mute + discrete wheel scroll UP unmutes tab page mute and raises volume.
        _ = try await evaluateJavaScript("(() => { const v = document.getElementById('long-video'); v.volume = 0.25; v.muted = true; return 0; })()", in: wv)
        tabModel.setAudioMuted(true)
        let mutedAgain = await waitUntil(timeout: 5) {
            panel.muteButton.accessibilityValue() as? String == "muted"
        }
        XCTAssertTrue(mutedAgain)

        if let wheelUp = makeScrollEvent(
            at: surfaceCenter,
            in: panel,
            dx: 0,
            dy: 4,
            phase: .none,
            momentum: .none,
            continuous: false,
            timestamp: ProcessInfo.processInfo.systemUptime + 0.1
        ) {
            panel.sendEvent(wheelUp)
        }
        let wheelUnmuted = await waitUntilAsync(timeout: 5) {
            let res = try? await self.evaluateJavaScript(
                "(() => { const v = document.getElementById('long-video'); return { vol: v.volume, muted: v.muted }; })()",
                in: wv
            ) as? [String: Any]
            let vol = res?["vol"] as? Double ?? 0
            let domMuted = res?["muted"] as? Bool ?? true
            return !tabModel.state.isAudioMuted && !domMuted && vol > 0.3 && panel.muteButton.accessibilityValue() as? String == "unmuted"
        }
        XCTAssertTrue(wheelUnmuted, "Discrete wheel scroll UP must unmute tab page mute and raise volume")

        // 4. Unknown / Infinity duration (live stream): scrub bar click/drag and ±15s skip never produce NaN or crash.
        let infDone = expectation(description: "set Infinity duration in aere world")
        tabModel.callInAereWorld("""
        const v = document.getElementById('long-video');
        Object.defineProperty(v, 'duration', { value: Infinity, configurable: true });
        v.currentTime = 5.0;
        return 0;
        """) { _ in infDone.fulfill() }
        await fulfillment(of: [infDone], timeout: 5)
        auto.miniplayer.refreshMediaState()
        let zeroDurReady = await waitUntil(timeout: 5) { panel.scrubBar.duration == 0 }
        XCTAssertTrue(zeroDurReady)

        driver.clickInWindow(at: scrubMid, in: panel)
        driver.dragPath(from: scrubMid, to: scrubEnd, steps: 4, in: panel)
        let skipFwdCenter = hud.skipForwardButton.convert(NSPoint(x: hud.skipForwardButton.bounds.midX, y: hud.skipForwardButton.bounds.midY), to: nil)
        let skipBackCenter = hud.skipBackButton.convert(NSPoint(x: hud.skipBackButton.bounds.midX, y: hud.skipBackButton.bounds.midY), to: nil)
        driver.clickInWindow(at: skipFwdCenter, in: panel)
        driver.clickInWindow(at: skipBackCenter, in: panel)
        let liveTimeFinite = await waitUntilAsync(timeout: 5) {
            let t = try? await self.evaluateJavaScript("document.getElementById('long-video').currentTime", in: wv) as? Double
            let scrubVal = panel.scrubBar.accessibilityValue() as? String
            return t?.isFinite == true && scrubVal == "0.00"
        }
        XCTAssertTrue(liveTimeFinite, "Unknown/Infinity duration must keep currentTime finite and scrub bar safe")

        panel.scrubBar.update(currentTime: .nan, duration: .infinity)
        XCTAssertEqual(panel.scrubBar.currentTime, 0)
        XCTAssertEqual(panel.scrubBar.duration, 0)
        XCTAssertEqual(panel.scrubBar.accessibilityValue() as? String, "0.00")

        // 5. Closing hosted tab mid-mouseDrag must clear HUD mouse-drag state so next session never inherits stale drag.
        if let dragDown = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: surfaceCenter,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime + 0.2,
            windowNumber: panel.windowNumber,
            context: nil,
            eventNumber: 2,
            clickCount: 1,
            pressure: 1
        ), let dragMove = NSEvent.mouseEvent(
            with: .leftMouseDragged,
            location: NSPoint(x: surfaceCenter.x + 25, y: surfaceCenter.y + 25),
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime + 0.22,
            windowNumber: panel.windowNumber,
            context: nil,
            eventNumber: 2,
            clickCount: 1,
            pressure: 1
        ) {
            panel.sendEvent(dragDown)
            panel.sendEvent(dragMove)
        }
        XCTAssertTrue(panel.isDragging)

        // Close hosted tab mid-drag (without mouseUp).
        browser.closeTab(id: video.id)
        let closedMidDrag = await waitUntil(timeout: 5) { !auto.miniplayer.isPresented && !panel.isDragging }
        XCTAssertTrue(closedMidDrag)

        // Re-open miniplayer on a fresh video tab and verify stray mouseDragged/mouseUp does not move or snap from stale drag.
        let video2 = try await openTabAndWait(fixtureURL("/media/long-video"))
        try await startLongVideoPlayback(of: video2)
        browser.selectTab(id: other.id)
        let reopened2 = await waitUntil(timeout: 8) { auto.miniplayer.isPresented }
        XCTAssertTrue(reopened2)

        let freshFrame = panel.frame
        let freshCenter = NSPoint(x: panel.cardView.bounds.midX, y: panel.cardView.bounds.midY)
        if let strayDrag = NSEvent.mouseEvent(
            with: .leftMouseDragged,
            location: NSPoint(x: freshCenter.x + 40, y: freshCenter.y + 40),
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime + 0.3,
            windowNumber: panel.windowNumber,
            context: nil,
            eventNumber: 3,
            clickCount: 1,
            pressure: 1
        ), let strayUp = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: NSPoint(x: freshCenter.x + 40, y: freshCenter.y + 40),
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime + 0.32,
            windowNumber: panel.windowNumber,
            context: nil,
            eventNumber: 3,
            clickCount: 1,
            pressure: 0
        ) {
            panel.sendEvent(strayDrag)
            panel.sendEvent(strayUp)
        }
        XCTAssertFalse(panel.isDragging)
        XCTAssertEqual(panel.frame, freshFrame, "Reopened miniplayer must not inherit stale mouse-drag state")
        XCTAssertTrue(auto.miniplayer.isPresented)
    }

    // MARK: - Event & Long Video Helpers

    private enum ScrollPhase: Int64 {
        case none = 0, began = 1, changed = 2, ended = 4, cancelled = 8, mayBegin = 128
        case beganAndEnded = 5, mayBeginAndCancelled = 136
    }

    private enum ScrollMomentum: Int64 {
        case none = 0, begin = 1, `continue` = 2, end = 3
    }

    private func makeScrollEvent(
        at pointInWindow: NSPoint,
        in window: NSWindow,
        dx: Int32,
        dy: Int32,
        phase: ScrollPhase,
        momentum: ScrollMomentum,
        continuous: Bool,
        natural: Bool = true,
        timestamp: TimeInterval
    ) -> NSEvent? {
        let units: CGScrollEventUnit = continuous ? .pixel : .line
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: units, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) else {
            return nil
        }
        let screen = window.convertPoint(toScreen: pointInWindow)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        cg.location = CGPoint(x: screen.x, y: primaryHeight - screen.y)
        cg.timestamp = CGEventTimestamp(max(0, timestamp) * 1_000_000_000)
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: continuous ? 1 : 0)
        if continuous {
            cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(dy))
            cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(dx))
        }
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase.rawValue)
        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum.rawValue)
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
        if continuous, let inverted = CGEventField(rawValue: 137) {
            cg.setIntegerValueField(inverted, value: natural ? 1 : 0)
        }
        return NSEvent(cgEvent: cg)
    }

    private func makeMagnifyEvent(
        _ amount: Double,
        phase: ScrollPhase = .none,
        at pointInWindow: NSPoint,
        in window: NSWindow
    ) -> NSEvent? {
        guard let cg = CGEvent(source: nil), let type = CGEventType(rawValue: 29) else { return nil }
        cg.type = type
        let screen = window.convertPoint(toScreen: pointInWindow)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        cg.location = CGPoint(x: screen.x, y: primaryHeight - screen.y)
        if let subtype = CGEventField(rawValue: 110), let magnification = CGEventField(rawValue: 113) {
            cg.setIntegerValueField(subtype, value: 8)
            cg.setDoubleValueField(magnification, value: amount)
        }
        if phase != .none, let phaseField = CGEventField(rawValue: 132) {
            cg.setIntegerValueField(phaseField, value: phase.rawValue)
        }
        guard let event = NSEvent(cgEvent: cg), event.type == .magnify else {
            return nil
        }
        if amount.isFinite {
            guard abs(Double(event.magnification) - amount) < 0.001 else { return nil }
        } else if amount.isNaN {
            guard event.magnification.isNaN else { return nil }
        } else {
            guard event.magnification == CGFloat(amount) else { return nil }
        }
        return event
    }

    private func sendMouseDragWithUp(from start: NSPoint, to end: NSPoint, clickCount: Int, in window: NSWindow) {
        window.layoutIfNeeded()
        let uptime = ProcessInfo.processInfo.systemUptime
        if let down = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: start,
            modifierFlags: [],
            timestamp: uptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: clickCount,
            pressure: 1
        ) {
            window.sendEvent(down)
        }
        if let dragged = NSEvent.mouseEvent(
            with: .leftMouseDragged,
            location: end,
            modifierFlags: [],
            timestamp: uptime + 0.01,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: clickCount,
            pressure: 1
        ) {
            window.sendEvent(dragged)
        }
        if let up = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: end,
            modifierFlags: [],
            timestamp: uptime + 0.02,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: clickCount,
            pressure: 0
        ) {
            window.sendEvent(up)
        }
    }

    private func sendMouseClick(at pointInWindow: NSPoint, clickCount: Int, in window: NSWindow) {
        window.layoutIfNeeded()
        let uptime = ProcessInfo.processInfo.systemUptime
        for (type, offset) in [(NSEvent.EventType.leftMouseDown, 0.0), (.leftMouseUp, 0.02)] {
            if let event = NSEvent.mouseEvent(
                with: type,
                location: pointInWindow,
                modifierFlags: [],
                timestamp: uptime + offset,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: clickCount,
                pressure: type == .leftMouseDown ? 1 : 0
            ) {
                window.sendEvent(event)
            }
        }
    }

    private func sendHover(entering: Bool, in hud: MiniplayerHUDView, window: NSWindow) {
        let local = NSPoint(x: hud.bounds.midX, y: hud.bounds.midY)
        let location = hud.convert(local, to: nil)
        guard let event = NSEvent.enterExitEvent(
            with: entering ? .mouseEntered : .mouseExited,
            location: location,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            trackingNumber: 0,
            userData: nil
        ) else { return }
        if entering {
            hud.mouseEntered(with: event)
        } else {
            hud.mouseExited(with: event)
        }
    }

    private static let longSampleMP4: Data = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("aere-long-sample-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return Data() }
        let width = 160, height = 90
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
        videoInput.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        guard writer.canAdd(videoInput) else { return Data() }
        writer.add(videoInput)

        let sampleRate = 44_100
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000,
        ])
        audioInput.expectsMediaDataInRealTime = false
        var pcm = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate),
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 2,
            mFramesPerPacket: 1,
            mBytesPerFrame: 2,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 16,
            mReserved: 0
        )
        var audioFormat: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: nil,
            asbd: &pcm,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &audioFormat
        )
        let hasAudio = audioFormat != nil && writer.canAdd(audioInput)
        if hasAudio { writer.add(audioInput) }

        guard writer.startWriting() else { return Data() }
        writer.startSession(atSourceTime: .zero)

        let totalSeconds = 30
        let group = DispatchGroup()
        let videoQueue = DispatchQueue(label: "aere.fixture.longvideo")
        nonisolated(unsafe) var frameIndex = 0
        group.enter()
        videoInput.requestMediaDataWhenReady(on: videoQueue) {
            while videoInput.isReadyForMoreMediaData {
                guard frameIndex < totalSeconds, let pool = adaptor.pixelBufferPool else {
                    videoInput.markAsFinished()
                    group.leave()
                    return
                }
                var pb: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb) == kCVReturnSuccess, let buffer = pb else {
                    videoInput.markAsFinished()
                    group.leave()
                    return
                }
                CVPixelBufferLockBaseAddress(buffer, [])
                if let base = CVPixelBufferGetBaseAddress(buffer) {
                    let stride = CVPixelBufferGetBytesPerRow(buffer)
                    let pixels = base.assumingMemoryBound(to: UInt8.self)
                    let bar = frameIndex * width / totalSeconds
                    for y in 0..<height {
                        for x in 0..<width {
                            let p = pixels + y * stride + x * 4
                            let hit = abs(x - bar) < 6
                            p[0] = hit ? 40 : 230
                            p[1] = hit ? 40 : 230
                            p[2] = hit ? 200 : 230
                            p[3] = 255
                        }
                    }
                }
                CVPixelBufferUnlockBaseAddress(buffer, [])
                _ = adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frameIndex), timescale: 1))
                frameIndex += 1
            }
        }

        if hasAudio, let audioFormat {
            let audioQueue = DispatchQueue(label: "aere.fixture.longaudio")
            let chunkSamples = sampleRate // 1 second per chunk
            nonisolated(unsafe) var chunkIndex = 0
            group.enter()
            audioInput.requestMediaDataWhenReady(on: audioQueue) {
                while audioInput.isReadyForMoreMediaData {
                    guard chunkIndex < totalSeconds else {
                        audioInput.markAsFinished()
                        group.leave()
                        return
                    }
                    let startSample = chunkIndex * chunkSamples
                    var samples = (0..<chunkSamples).map { i in
                        Int16((sin(Double(startSample + i) * 2 * .pi * 440 / Double(sampleRate)) * 2).rounded())
                    }
                    let byteCount = chunkSamples * 2
                    var block: CMBlockBuffer?
                    let createStatus = CMBlockBufferCreateWithMemoryBlock(
                        allocator: nil,
                        memoryBlock: nil,
                        blockLength: byteCount,
                        blockAllocator: nil,
                        customBlockSource: nil,
                        offsetToData: 0,
                        dataLength: byteCount,
                        flags: kCMBlockBufferAssureMemoryNowFlag,
                        blockBufferOut: &block
                    )
                    guard createStatus == noErr, let block else {
                        audioInput.markAsFinished()
                        group.leave()
                        return
                    }
                    let copyStatus = samples.withUnsafeMutableBytes { raw in
                        CMBlockBufferReplaceDataBytes(
                            with: raw.baseAddress!,
                            blockBuffer: block,
                            offsetIntoDestination: 0,
                            dataLength: byteCount
                        )
                    }
                    var sampleBuffer: CMSampleBuffer?
                    if copyStatus == noErr {
                        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                            allocator: nil,
                            dataBuffer: block,
                            formatDescription: audioFormat,
                            sampleCount: chunkSamples,
                            presentationTimeStamp: CMTime(value: CMTimeValue(startSample), timescale: CMTimeScale(sampleRate)),
                            packetDescriptions: nil,
                            sampleBufferOut: &sampleBuffer
                        )
                    }
                    guard let sampleBuffer, audioInput.append(sampleBuffer) else {
                        audioInput.markAsFinished()
                        group.leave()
                        return
                    }
                    chunkIndex += 1
                }
            }
        }

        group.wait()
        let finished = DispatchSemaphore(value: 0)
        writer.finishWriting { finished.signal() }
        finished.wait()
        return (try? Data(contentsOf: url)) ?? Data()
    }()

    private func registerLongVideoFixtureRoutes() {
        fixtureServer.registerRoute("/media/long-sample.mp4") { request in
            LocalHTTPFixtureServer.ranged(
                LocalHTTPFixtureServer.HTTPResponse(contentType: "video/mp4", body: Self.longSampleMP4),
                for: request
            )
        }
        fixtureServer.registerRoute("/media/long-video") { _ in
            .html("""
            <!doctype html>
            <html>
            <head><meta charset="utf-8"><title>Long Video Fixture</title></head>
            <body style="margin:0;padding:0;">
              <video id="long-video" src="/media/long-sample.mp4" loop playsinline style="width:320px;height:180px;"></video>
              <button id="play-long" onclick="document.getElementById('long-video').play()">Play</button>
            </body>
            </html>
            """)
        }
    }

    private func startLongVideoPlayback(of tab: BrowserTabHandle) async throws {
        let wv = try webView(of: tab)
        _ = try await evaluateJavaScript("document.querySelector('#play-long').click(); 0", in: wv)
        let playing = await waitUntilAsync(timeout: 8) {
            let domPlaying = (try? await self.evaluateJavaScript("!document.getElementById('long-video').paused", in: wv) as? Bool) == true
            return domPlaying && tab.state.media?.isPlaying == true && tab.state.media?.canAutoPictureInPicture == true
        }
        XCTAssertTrue(playing, "Expected long video fixture to start playing")
    }
}

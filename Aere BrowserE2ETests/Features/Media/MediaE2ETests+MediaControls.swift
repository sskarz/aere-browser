//
//  MediaE2ETests+MediaControls.swift
//  Aere BrowserE2ETests
//
//  (Media controls 2026-12-13, lessons #1900–#1903) Skip back / forward (10 s), the timeline with elapsed / remaining
//  time and previous / next track in the sidebar media card, the miniplayer and Now Playing; live streams get no
//  timeline and never skip past the live edge. The media card's Picture in Picture button asks for Apple's own PiP
//  window (a dry run under the test host, #241), also while the miniplayer shows the video (#1901). The miniplayer
//  resizes from a wider grab zone along its edges and corners without taking clicks from its controls (#1902).
//  Every press here is a real mouse event posted to the window (no `performClick`).
//

@testable import Aere_Browser
import AppKit
import Foundation
import MediaPlayer
import WebKit
import XCTest

@MainActor
extension MediaE2ETests {
    // MARK: Helpers

    /// A real click (posted mouse down / up) at the centre of `view`.
    private func mc_click(_ view: NSView, in window: NSWindow) {
        window.layoutIfNeeded()
        driver.clickInWindow(at: view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil), in: window)
    }

    private func mc_card(in window: NSWindow) throws -> MediaControlsView {
        try XCTUnwrap(driver.findView(identifier: "aere.mediaControlsBar", in: window) as? MediaControlsView)
    }

    private func mc_time(_ wv: WKWebView, _ id: String = "long-video") async -> Double {
        (try? await evaluateJavaScript("document.getElementById('\(id)').currentTime", in: wv) as? Double) ?? -1
    }

    /// The long (30 s) video, and the same video on a page that keeps a Media Session with track handlers.
    private func mc_registerRoutes() {
        registerLongVideoFixtureRoutes()
        fixtureServer.registerRoute("/media/controls/session") { _ in
            .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>Session Video</title></head>
            <body style="margin:0;padding:0;">
              <video id="long-video" src="/media/long-sample.mp4" loop playsinline style="width:320px;height:180px;"></video>
              <button id="play-long" onclick="document.getElementById('long-video').play()">Play</button>
              <div id="track-status">TRACK-NONE</div>
              <script>
                navigator.mediaSession.metadata = new MediaMetadata({ title: 'Fixture Track', artist: 'Fixture Band' });
                navigator.mediaSession.setActionHandler('nexttrack', function () { document.getElementById('track-status').textContent = 'TRACK-NEXT'; });
                navigator.mediaSession.setActionHandler('previoustrack', function () { document.getElementById('track-status').textContent = 'TRACK-PREVIOUS'; });
              </script>
            </body></html>
            """)
        }
    }

    /// Pauses the long video at `seconds` and waits until the tab's report says so.
    private func mc_pauseAt(_ seconds: Double, tab: BrowserTabHandle, wv: WKWebView) async throws {
        _ = try await evaluateJavaScript(
            "(() => { const v = document.getElementById('long-video'); v.pause(); v.currentTime = \(seconds); return 0; })()",
            in: wv)
        // A background tab's paused video may not finish the seek (no 'seeked') until shown: ask for a report.
        _ = await (tab as? WebKitTab)?.evaluateInAereWorld("return window.__aereMedia.report();")
        let settled = await waitUntil(timeout: 5) {
            guard let media = tab.state.media, !media.isPlaying, let time = media.currentTime else { return false }
            return abs(time - seconds) < 0.3
        }
        XCTAssertTrue(settled, "The page reported the pause at \(seconds) s: \(String(describing: tab.state.media))")
    }

    // MARK: Tests

    /// Media card: ±10 s skips, the timeline seeks, elapsed / remaining follow; previous / next only on a page with a
    /// Media Session, reaching its handlers; a live stream shows "Live" and never skips past the live edge.
    func testMediaCardSkipsScrubsChangesTracksAndHandlesLiveStreams() async throws {
        try await scenario("Media card: skip ±10 s and scrub the timeline with real clicks (#1900)") {
            let window = self.relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
            self.mc_registerRoutes()
            let browser = try self.browser
            let video = try await self.openTabAndWait(self.fixtureURL("/media/long-video"))
            let wv = try self.webView(of: video)
            try await self.startLongVideoPlayback(of: video)
            _ = try await self.openTabAndWait(self.fixtureURL("/page-a"))
            let card = try self.mc_card(in: window)
            let shown = await self.waitUntil { !card.isHidden && browser.mediaItemID == video.id }
            XCTAssertTrue(shown, "A background video shows the media card")
            let timed = await self.waitUntil { video.state.media?.hasTimeline == true }
            XCTAssertTrue(timed, "A 30 s video has a timeline: \(String(describing: video.state.media))")
            browser.updateMediaControls()
            window.layoutIfNeeded()
            XCTAssertFalse(card.timeline.isHidden)
            XCTAssertFalse(card.skipBackButton.isHidden)
            XCTAssertFalse(card.skipForwardButton.isHidden)
            XCTAssertTrue(card.previousTrackButton.isHidden, "No Media Session: no previous / next")
            XCTAssertTrue(card.nextTrackButton.isHidden)
            XCTAssertTrue(card.liveLabel.isHidden)
            XCTAssertTrue(card.pipButton.isHidden == false, "A video offers Picture in Picture")
            XCTAssertGreaterThan(card.frame.height, 80, "The card grew a transport row and a timeline (was 46 pt)")
            self.saveSnapshot(window: window, "media-controls-card")

            try await self.mc_pauseAt(5, tab: video, wv: wv)
            self.mc_click(card.skipForwardButton, in: window)
            let forward = await self.waitUntilAsync(timeout: 5) { abs(await self.mc_time(wv) - 15) < 0.3 }
            XCTAssertTrue(forward, "Skip forward moves 10 s")
            let label = await self.waitUntil { card.elapsedLabel.stringValue == "0:15" }
            XCTAssertTrue(label, "Elapsed follows the seek: \(card.elapsedLabel.stringValue); tab \(String(describing: video.state.media)); card item \(String(describing: browser.mediaItemID == video.id))")
            XCTAssertEqual(card.remainingLabel.stringValue, "-0:15")
            self.mc_click(card.skipBackButton, in: window)
            self.mc_click(card.skipBackButton, in: window)
            let back = await self.waitUntilAsync(timeout: 5) { await self.mc_time(wv) < 0.3 }
            XCTAssertTrue(back, "Skip back twice from 15 s stops at the start")
            try await self.mc_pauseAt(25, tab: video, wv: wv)
            self.mc_click(card.skipForwardButton, in: window)
            let clamped = await self.waitUntilAsync(timeout: 5) { (await self.mc_time(wv)) > 29 }
            XCTAssertTrue(clamped, "Skip forward near the end stops at the end")

            // Scrub: a click at three quarters of the track, then a drag back to a quarter.
            try await self.mc_pauseAt(5, tab: video, wv: wv)
            window.layoutIfNeeded()
            let track = card.timeline.trackRect
            let at = { (fraction: CGFloat) in
                card.timeline.convert(NSPoint(x: track.minX + track.width * fraction, y: track.midY), to: nil)
            }
            self.driver.clickInWindow(at: at(0.75), in: window)
            let scrubbed = await self.waitUntilAsync(timeout: 5) { abs(await self.mc_time(wv) - 22.5) < 1 }
            XCTAssertTrue(scrubbed, "A click on the timeline seeks there")
            self.driver.dragPath(from: at(0.75), to: at(0.25), steps: 6, in: window)
            let dragged = await self.waitUntilAsync(timeout: 5) { abs(await self.mc_time(wv) - 7.5) < 1 }
            XCTAssertTrue(dragged, "Dragging the thumb seeks along")
            XCTAssertFalse(card.timeline.isScrubbing)

            // Playing: the elapsed time moves on its own between the page's reports.
            self.mc_click(card.playPauseButton, in: window)
            let before = card.elapsedLabel.stringValue
            let moved = await self.waitUntil(timeout: 4) { card.elapsedLabel.stringValue != before }
            XCTAssertTrue(moved, "The elapsed time keeps moving while playing (\(before))")
        }

        try await scenario("Media card: previous / next on a page with a Media Session (#1900)") {
            let window = self.relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
            self.mc_registerRoutes()
            let browser = try self.browser
            let video = try await self.openTabAndWait(self.fixtureURL("/media/controls/session"))
            try await self.startLongVideoPlayback(of: video)
            _ = try await self.openTabAndWait(self.fixtureURL("/page-a"))
            let card = try self.mc_card(in: window)
            let offered = await self.waitUntil { browser.mediaItemID == video.id && !card.nextTrackButton.isHidden }
            try XCTSkipUnless(video.state.media?.supportsSessionActions == true,
                              "This WebKit doesn't expose navigator.mediaSession.callActionHandler")
            XCTAssertTrue(offered, "A page with a Media Session offers previous / next")
            XCTAssertFalse(card.previousTrackButton.isHidden)
            self.mc_click(card.nextTrackButton, in: window)
            let next = await self.waitUntilAsync {
                ((try? await self.text("#track-status", in: video)) ?? nil) == "TRACK-NEXT"
            }
            XCTAssertTrue(next, "Next runs the page's nexttrack handler")
            self.mc_click(card.previousTrackButton, in: window)
            let previous = await self.waitUntilAsync {
                ((try? await self.text("#track-status", in: video)) ?? nil) == "TRACK-PREVIOUS"
            }
            XCTAssertTrue(previous, "Previous runs the page's previoustrack handler")
            self.saveSnapshot(window: window, "media-controls-card-tracks")
        }

        try await scenario("Media card: a live stream shows Live, no timeline, skips stop at the live edge (#1900)") {
            let window = self.relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
            self.mc_registerRoutes()
            let browser = try self.browser
            let video = try await self.openTabAndWait(self.fixtureURL("/media/long-video"))
            let wv = try self.webView(of: video)
            try await self.startLongVideoPlayback(of: video)
            _ = try await self.openTabAndWait(self.fixtureURL("/page-a"))
            let card = try self.mc_card(in: window)
            let shown = await self.waitUntil { !card.isHidden && browser.mediaItemID == video.id }
            XCTAssertTrue(shown)
            // A live stream (duration Infinity, as the aere world reads it): no timeline, "Live", skips clamp to
            // the seekable window's end (the live edge).
            let tab = try XCTUnwrap(video as? WebKitTab)
            _ = await tab.evaluateInAereWorld("""
                const v = document.getElementById('long-video');
                Object.defineProperty(v, 'duration', { value: Infinity, configurable: true });
                v.pause();
                v.currentTime = 20;
                return window.__aereMedia.report();
                """)
            let live = await self.waitUntil(timeout: 5) { video.state.media?.isLive == true && !card.liveLabel.isHidden }
            XCTAssertTrue(live, "A live stream is reported: \(String(describing: video.state.media))")
            XCTAssertTrue(card.timeline.isHidden, "No timeline for a live stream")
            XCTAssertTrue(card.elapsedLabel.isHidden)
            XCTAssertFalse(card.skipForwardButton.isHidden, "Its seekable window can still be skipped through")
            let edge = (try? await self.evaluateJavaScript(
                "(() => { const r = document.getElementById('long-video').seekable; return r.end(r.length - 1); })()",
                in: wv) as? Double) ?? 30
            _ = await tab.evaluateInAereWorld("document.getElementById('long-video').currentTime = \(edge - 3); return 0;")
            self.mc_click(card.skipForwardButton, in: window)
            let atEdge = await self.waitUntilAsync(timeout: 5) { abs(await self.mc_time(wv) - edge) < 0.3 }
            XCTAssertTrue(atEdge, "Skip forward stops at the live edge \(edge)")
            self.saveSnapshot(window: window, "media-controls-card-live")
            window.appearance = NSAppearance(named: .darkAqua)
            window.layoutIfNeeded()
            self.saveSnapshot(window: window, "media-controls-card-live-dark")
        }
    }

    /// Now Playing: skip commands (10 s), the position slider, the extrapolated elapsed time, next / previous only where
    /// offered, a live stream marked live with no position slider.
    func testNowPlayingSkipsSeeksAndKeepsElapsedTimeInStep() async throws {
        try await scenario("Now Playing: skip, change position, elapsed time, live (#1900)") {
            _ = self.relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
            self.mc_registerRoutes()
            let sink = try XCTUnwrap(self.app.nowPlaying.sink as? RecordingNowPlayingSink)
            let video = try await self.openTabAndWait(self.fixtureURL("/media/long-video"))
            let wv = try self.webView(of: video)
            try await self.startLongVideoPlayback(of: video)
            let enabled = await self.waitUntil {
                sink.enabledCommands.isSuperset(of: [.skipForward, .skipBackward, .changePlaybackPosition])
            }
            XCTAssertTrue(enabled, "Skip and position commands are on: \(sink.enabledCommands)")
            XCTAssertFalse(sink.enabledCommands.contains(.nextTrack), "No Media Session: next / previous are off")
            XCTAssertEqual(sink.nowPlayingInfo?[MPMediaItemPropertyPlaybackDuration] as? Double ?? 0, 30, accuracy: 0.5)

            try await self.mc_pauseAt(4, tab: video, wv: wv)
            let handler = try XCTUnwrap(sink.handler)
            XCTAssertEqual(handler(.skipForward, nil), .success)
            let forward = await self.waitUntilAsync(timeout: 5) { abs(await self.mc_time(wv) - 14) < 0.3 }
            XCTAssertTrue(forward, "The skip forward command moves 10 s")
            XCTAssertEqual(handler(.skipBackward, nil), .success)
            let back = await self.waitUntilAsync(timeout: 5) { abs(await self.mc_time(wv) - 4) < 0.3 }
            XCTAssertTrue(back, "The skip back command moves 10 s back")
            XCTAssertEqual(handler(.changePlaybackPosition, 21), .success)
            let moved = await self.waitUntilAsync(timeout: 5) { abs(await self.mc_time(wv) - 21) < 0.3 }
            XCTAssertTrue(moved, "The position slider seeks")
            let published = await self.waitUntil {
                abs((sink.nowPlayingInfo?[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double ?? 0) - 21) < 0.3
            }
            XCTAssertTrue(published, "The seek is published as the elapsed time")
            XCTAssertEqual(handler(.changePlaybackPosition, nil), .commandFailed, "No position: refused")

            // Elapsed time moves on between reports: the dictionary built later is ahead of the report.
            _ = try await self.evaluateJavaScript("document.getElementById('long-video').play(); 0", in: wv)
            let playing = await self.waitUntil { video.state.media?.isPlaying == true }
            XCTAssertTrue(playing)
            try await Task.sleep(for: .milliseconds(1200))
            let tab = try XCTUnwrap(video as? WebKitTab)
            let state = try XCTUnwrap(video.state.media)
            let reported = try XCTUnwrap(state.currentTime)
            let now = try XCTUnwrap(NowPlayingController.info(for: tab)?[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double)
            let expected = min(state.duration ?? .infinity,
                               reported + (ProcessInfo.processInfo.systemUptime - state.reportedAt) * state.playbackRate)
            XCTAssertEqual(now, expected, accuracy: 0.1, "Elapsed is extrapolated from the report (\(reported) → \(now))")
            let actual = await self.mc_time(wv)
            XCTAssertEqual(now, actual, accuracy: 0.6, "…and matches the page's own clock")

            // A live stream: marked live, no position slider, skips still on (its seekable window).
            _ = await tab.evaluateInAereWorld("""
                Object.defineProperty(document.getElementById('long-video'), 'duration', { value: Infinity, configurable: true });
                return window.__aereMedia.report();
                """)
            let live = await self.waitUntil { sink.nowPlayingInfo?[MPNowPlayingInfoPropertyIsLiveStream] as? Bool == true }
            XCTAssertTrue(live, "A live stream is published as live")
            XCTAssertNil(sink.nowPlayingInfo?[MPMediaItemPropertyPlaybackDuration])
            XCTAssertFalse(sink.enabledCommands.contains(.changePlaybackPosition), "No position slider for a live stream")
            XCTAssertTrue(sink.enabledCommands.contains(.skipBackward))
            XCTAssertEqual(handler(.changePlaybackPosition, 3), .commandFailed)

            // Next / previous on a page with a Media Session.
            let session = try await self.openTabAndWait(self.fixtureURL("/media/controls/session"))
            try await self.startLongVideoPlayback(of: session)
            let tracks = await self.waitUntil {
                self.app.nowPlaying.activeTab?.id == session.id && sink.enabledCommands.contains(.nextTrack)
            }
            try XCTSkipUnless(session.state.media?.supportsSessionActions == true,
                              "This WebKit doesn't expose navigator.mediaSession.callActionHandler")
            XCTAssertTrue(tracks, "Next / previous are on for a Media Session page: \(sink.enabledCommands)")
            XCTAssertEqual(handler(.nextTrack, nil), .success)
            let next = await self.waitUntilAsync {
                ((try? await self.text("#track-status", in: session)) ?? nil) == "TRACK-NEXT"
            }
            XCTAssertTrue(next, "The remote next command runs the page's handler")
        }
    }

    /// (#1901) The media card's Picture in Picture button while the miniplayer shows the video: it offers Picture in
    /// Picture (not "Exit"), and pressing it asks for Apple's window instead of only closing the miniplayer. The video
    /// keeps playing and the card stays. Audio-only media has no PiP button.
    func testMediaCardPictureInPictureButtonAsksForSystemPictureInPictureFromTheMiniplayer() async throws {
        try await scenario("Media card PiP with the miniplayer up: a system PiP request, the card stays (#1901)") {
            let env = try await self.firstContactStart()
            defer { self.firstContactFinish() }
            let browser = env.browser
            let miniplayer = env.auto.miniplayer
            let card = try self.mc_card(in: env.window)
            let shown = await self.waitUntil { !card.isHidden && browser.mediaItemID == env.video.id }
            XCTAssertTrue(shown, "The card shows the popped-out video")
            let inPiP = await self.waitUntil { env.video.state.media?.isInPictureInPicture == true }
            XCTAssertTrue(inPiP, "The miniplayer's presentation reads as picture in picture to the page")
            browser.updateMediaControls()
            XCTAssertFalse(card.pipButton.isHidden, "The card offers Picture in Picture while the miniplayer is up")
            XCTAssertTrue(card.exitPiPButton.isHidden, "…not an Exit that only closed the miniplayer")
            _ = await (env.video as? WebKitTab)?.evaluateInAereWorld("window.__aereMedia.lastPiPCandidate = null; return 0;")

            self.mc_click(card.pipButton, in: env.window)
            let answered = await self.waitUntil(timeout: 8) { browser.lastPictureInPictureResult != nil }
            XCTAssertTrue(answered, "The page was asked for picture in picture")
            XCTAssertEqual(browser.lastPictureInPictureResult, "ok")
            let candidate = await (env.video as? WebKitTab)?.evaluateInAereWorld(
                "return window.__aereMedia.lastPiPCandidate || null;") as? String
            XCTAssertEqual(candidate, "sp-video", "The request was for the playing video")
            XCTAssertFalse(miniplayer.isPresented, "The miniplayer handed the video over")
            XCTAssertFalse(card.isHidden, "The media card stays")
            try await Task.sleep(for: .milliseconds(800))
            let playing = try await self.spikePlayback(env.videoWV)
            XCTAssertFalse(playing.paused, "The video keeps playing through the hand-over: \(playing)")
            XCTAssertFalse(NSApp.windows.contains { NSStringFromClass(type(of: $0)).contains("PIP") }, "No system PiP window")
            XCTAssertEqual(VideoOnlyPresentation.shared.passedThroughPresentations, 0)
        }

        try await scenario("Audio-only media: no Picture in Picture button (#1901)") {
            let window = self.relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
            let audio = try await self.openTabAndWait(self.fixtureURL("/media/audio"))
            try await self.startMediaPlayback(of: audio)
            _ = await self.waitUntil { audio.state.media?.isPlaying == true }
            _ = try await self.openTabAndWait(self.fixtureURL("/page-a"))
            let card = try self.mc_card(in: window)
            let shown = await self.waitUntil { !card.isHidden }
            XCTAssertTrue(shown)
            XCTAssertTrue(card.pipButton.isHidden, "Audio has no Picture in Picture")
            XCTAssertTrue(card.exitPiPButton.isHidden)
        }
    }

    /// (#1902) The miniplayer resizes from its edges and from wider corners with real mouse drags; the controls under
    /// a grab zone keep their clicks. Its skips are 10 s and its timeline shows elapsed / remaining time.
    func testMiniplayerResizesFromItsWidenedEdgesWithoutTakingControlClicks() async throws {
        try await scenario("Miniplayer: edge and wide-corner resize, controls keep their clicks (#1902)") {
            let env = try await self.firstContactStart()
            defer { self.firstContactFinish() }
            let panel = env.auto.miniplayer.panel
            let hud = panel.hudContainer
            panel.layoutIfNeeded()
            let card0 = try XCTUnwrap(panel.cardRectOnScreen)
            let aspect0 = card0.width / card0.height
            @MainActor func handle(_ screen: NSPoint) -> MiniplayerResizeHandle? {
                hud.resizeHandle(at: hud.convert(panel.convertPoint(fromScreen: screen), from: nil))
            }

            // The left edge, halfway down (the old grab zone was the corners only): drag left grows the card; the
            // right edge and (docked bottom-right) the bottom stay put.
            let leftEdge = NSPoint(x: card0.minX + MiniplayerHUDView.edgeGrabSize / 2, y: card0.midY)
            XCTAssertEqual(handle(leftEdge), .edge(.left))
            self.screenDrag(from: leftEdge, to: NSPoint(x: leftEdge.x - 90, y: leftEdge.y + 30), in: panel)
            try await Task.sleep(for: .milliseconds(300))
            let card1 = try XCTUnwrap(panel.cardRectOnScreen)
            print("MINIPLAYER-EDGE left drag \(Int(card0.width))×\(Int(card0.height)) → \(Int(card1.width))×\(Int(card1.height))")
            XCTAssertEqual(card1.width, card0.width + 90, accuracy: 3, "The width follows the pointer across the edge only")
            XCTAssertEqual(card1.maxX, card0.maxX, accuracy: 1, "The right edge stays put")
            XCTAssertEqual(card1.minY, card0.minY, accuracy: 1, "The bottom stays put")
            XCTAssertEqual(card1.width / card1.height, aspect0, accuracy: 0.02, "The video keeps its aspect ratio")
            XCTAssertFalse(panel.isCornerResizing)
            XCTAssertEqual(panel.dockedCorner, .bottomRight, "Still docked")

            // The top edge, upwards: the height follows.
            let topEdge = NSPoint(x: card1.midX - 30, y: card1.maxY - 4)
            XCTAssertEqual(handle(topEdge), .edge(.top))
            self.screenDrag(from: topEdge, to: NSPoint(x: topEdge.x, y: topEdge.y - 40), in: panel)
            try await Task.sleep(for: .milliseconds(300))
            let card2 = try XCTUnwrap(panel.cardRectOnScreen)
            XCTAssertEqual(card2.height, card1.height - 40, accuracy: 3, "Dragging the top edge down shrinks the height")
            XCTAssertEqual(card2.maxX, card1.maxX, accuracy: 1)
            XCTAssertEqual(card2.minY, card1.minY, accuracy: 1)

            // The wider corner: 20 pt in (outside the old 14 pt square) still grabs the top-left corner.
            let corner = NSPoint(x: card2.minX + 20, y: card2.maxY - 20)
            XCTAssertEqual(handle(corner), .corner(.topLeft))

            // Controls under a grab zone keep their clicks: the close button (in the top-right corner zone) and the
            // skip back button (in the bottom zone) are not resize handles, and a real click on skip back skips.
            let closeCenter = panel.closeButton.convert(NSPoint(x: panel.closeButton.bounds.midX,
                                                                y: panel.closeButton.bounds.midY), to: nil)
            XCTAssertNil(hud.resizeHandle(at: hud.convert(closeCenter, from: nil)), "The close button stays pressable")
            let closeEdge = panel.closeButton.convert(NSPoint(x: panel.closeButton.bounds.maxX - 2,
                                                              y: panel.closeButton.bounds.minY + 2), to: nil)
            XCTAssertNil(hud.resizeHandle(at: hud.convert(closeEdge, from: nil)), "…right up to its corner")
            let hit = panel.cardView.hitTest(panel.cardView.superview?.convert(closeCenter, from: nil) ?? closeCenter)
            XCTAssertTrue(hit === panel.closeButton, "Hit testing gives the close button its click (got \(String(describing: hit)))")
            let wv = env.videoWV
            _ = try await self.evaluateJavaScript("(() => { const v = document.getElementById('sp-video'); v.currentTime = 1; return 0; })()", in: wv)
            let pointer = NSPoint(x: card2.midX, y: card2.midY)
            self.sendMouseMove(to: pointer, in: panel)
            let skipFwd = hud.skipForwardButton
            XCTAssertFalse(skipFwd.isHidden)
            let before = try await self.spikePlayback(wv).time
            self.mc_click(skipFwd, in: panel)
            let skipped = await self.waitUntilAsync(timeout: 5) {
                ((try? await self.spikePlayback(wv))?.time ?? 0) >= before + 5
            }
            XCTAssertTrue(skipped, "A real click on the skip button skips (it isn't taken as a resize)")
            XCTAssertFalse(panel.isCornerResizing)
            XCTAssertEqual(hud.skipBackButton.accessibilityLabel(), "Skip Back 10 Seconds")
            self.saveSnapshot(window: panel, "media-controls-miniplayer")
        }
    }

    /// A mouse move at a SCREEN point over `window` (the HUD shows, the cursor zone updates).
    private func sendMouseMove(to screen: NSPoint, in window: NSWindow) {
        if let event = NSEvent.mouseEvent(with: .mouseMoved, location: window.convertPoint(fromScreen: screen),
                                          modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 0,
                                          pressure: 0) {
            window.sendEvent(event)
        }
    }
}

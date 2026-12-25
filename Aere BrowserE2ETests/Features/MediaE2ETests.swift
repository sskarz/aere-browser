@testable import Aere_Browser
import AppKit
import CoreFoundation
import CoreGraphics
import Foundation
import MediaPlayer
import QuartzCore
import SwiftUI
import WebKit
import XCTest
import os

/// Media and page icons (M5, M9, M13a): mini-player, PiP from the mini-player, Now Playing, tab mute, favicons. Includes the three mute / mini-player tests the layout stream moved out of the sidebar classes.
@MainActor
final class MediaE2ETests: AereE2ETestCase {
    override func tearDownWithError() throws {
        // (#910) The miniplayer's tab-blend test holds the motion clock; a leaked hook breaks later classes.
        AereMotion.finishAll()
        AereMotion.durationOverride = nil
        AereMotion.holdsClock = false
        // (#918) A failed assertion skips a test's `defer`: the QA tests set these.
        AutoPictureInPicture.useNativePiP = false
        // (PiP build, #918) Static hooks the miniplayer tests set.
        VideoOnlyPresentation.forcedUnavailableReason = nil
        BrowserWindowController.awayFromScreenOverride = [:]
        WebKitTab.elementFullscreenOverride = [:]
        MiniplayerController.videoOnlyTimeout = MiniplayerController.defaultVideoOnlyTimeout
        MiniplayerPointer.resetForTests()
        MiniplayerCursorPolicy.resetForTests()
        try super.tearDownWithError()
    }

    // MARK: Tests

    /// Mini-player: a pause sticks on a player that resumes, follows a background tab, PiP from the mini-player.
    ///
    /// Merged from: MediaSmokeE2ETests.testMiniPlayerPauseSticksOnAPlayerThatResumesAfterAnOutsidePause, MediaSmokeE2ETests.testMiniPlayerFollowsABackgroundTabControlsItJumpsAndGoesAwayWithTheTab, MediaSmokeE2ETests.testPictureInPictureFromTheMiniPlayer.
    /// Guards lessons: #41, #241, #432.
    func testMiniPlayerPauseFollowsBackgroundTabAndPictureInPicture() async throws {
        try await scenario("MediaSmokeE2ETests.testMiniPlayerPauseSticksOnAPlayerThatResumesAfterAnOutsidePause (#432)") {
            try await self.mp_MiniPlayerPauseSticksOnAPlayerThatResumesAfterAnOutsidePause()
        }
        try await scenario("MediaSmokeE2ETests.testMiniPlayerFollowsABackgroundTabControlsItJumpsAndGoesAwayWithTheTab") {
            try self.resetScenarioState()
            try await self.mp_MiniPlayerFollowsABackgroundTabControlsItJumpsAndGoesAwayWithTheTab()
        }
        try await scenario("MediaSmokeE2ETests.testPictureInPictureFromTheMiniPlayer (#241)") {
            try self.resetScenarioState()
            try await self.mp_PictureInPictureFromTheMiniPlayer()
        }
    }

    /// Now Playing metadata, artwork, times and commands; most recent player wins; incognito never published.
    ///
    /// Merged from: NowPlayingSmokeE2ETests.testPublishesSessionMetadataArtworkAndTimesAndCommandsDriveThePage, NowPlayingSmokeE2ETests.testMostRecentPlayerWinsFallsBackWhenItsMediaGoesAndIncognitoIsNeverPublished.
    func testNowPlayingPublishesAndFallsBack() async throws {
        try await scenario("NowPlayingSmokeE2ETests.testPublishesSessionMetadataArtworkAndTimesAndCommandsDriveThePage") {
            try await self.np_PublishesSessionMetadataArtworkAndTimesAndCommandsDriveThePage()
        }
        try await scenario("NowPlayingSmokeE2ETests.testMostRecentPlayerWinsFallsBackWhenItsMediaGoesAndIncognitoIsNeverPublished") {
            try self.resetScenarioState()
            try await self.np_MostRecentPlayerWinsFallsBackWhenItsMediaGoesAndIncognitoIsNeverPublished()
        }
    }

    /// Mute covers every sound and survives navigation, crash and hibernation; the speaker button mutes the page; mini-player with Peek and many audible tabs.
    ///
    /// Merged from: MediaFromLayoutE2ETests.testMuteCoversEverySoundAndSurvivesNavigationCrashAndHibernation, MediaFromLayoutE2ETests.testMuteButtonOnAPlayingTabMutesTheWholePage, MediaFromLayoutE2ETests.testMiniPlayerPeekAndManyAudibleTabs.
    func testTabMuteAndTheMiniPlayerWithManyAudibleTabs() async throws {
        try await scenario("MediaFromLayoutE2ETests.testMuteCoversEverySoundAndSurvivesNavigationCrashAndHibernation") {
            try await self.mute_MuteCoversEverySoundAndSurvivesNavigationCrashAndHibernation()
        }
        try await scenario("MediaFromLayoutE2ETests.testMuteButtonOnAPlayingTabMutesTheWholePage") {
            try self.resetScenarioState()
            try await self.mute_MuteButtonOnAPlayingTabMutesTheWholePage()
        }
        try await scenario("MediaFromLayoutE2ETests.testMiniPlayerPeekAndManyAudibleTabs") {
            try self.resetScenarioState()
            try await self.mute_MiniPlayerPeekAndManyAudibleTabs()
        }
        try await scenario("MediaE2ETests.testAFavoritesTileHasTheSpeaker") {
            try self.resetScenarioState()
            try await self.mute_AFavoritesTileHasTheSpeaker()
        }
    }

    /// Declared icon cached and shown everywhere, hostile candidates refused with favicon.ico fallback, profile delete removes the cache.
    ///
    /// Merged from: FaviconsSmokeE2ETests.testDeclaredIconIsCachedAndShownInRowsTilesCommandBarPeekAndLittleArc, FaviconsSmokeE2ETests.testHostileCandidatesAreRefusedAndFaviconIcoIsTheFallback, FaviconsSmokeE2ETests.testDeletingAProfileRemovesItsIconCache.
    /// Guards lessons: #166.
    func testFaviconsAreCachedHostileOnesRefusedAndRemovedWithTheirProfile() async throws {
        try await scenario("FaviconsSmokeE2ETests.testDeclaredIconIsCachedAndShownInRowsTilesCommandBarPeekAndLittleArc (#166)") {
            try await self.fav_DeclaredIconIsCachedAndShownInRowsTilesCommandBarPeekAndLittleArc()
        }
        try await scenario("FaviconsSmokeE2ETests.testHostileCandidatesAreRefusedAndFaviconIcoIsTheFallback") {
            try self.resetScenarioState()
            try await self.fav_HostileCandidatesAreRefusedAndFaviconIcoIsTheFallback()
        }
        try await scenario("FaviconsSmokeE2ETests.testDeletingAProfileRemovesItsIconCache") {
            try self.resetScenarioState()
            try await self.fav_DeletingAProfileRemovesItsIconCache()
        }
    }

    // MARK: Per-scenario setup / teardown (the old classes' overrides)

    // MARK: - From MediaSmokeE2ETests

    // M5 / F3.5 media: the sidebar mini-player for a background tab's media (title → tab, play/pause, mute) and
    // Picture in Picture enter/exit.

    private func controls(in window: NSWindow) throws -> MediaControlsView {
        try XCTUnwrap(driver.findView(identifier: "aere.mediaControlsBar", in: window) as? MediaControlsView)
    }

    private func value(_ identifier: String, in window: NSWindow) -> String? {
        driver.findView(identifier: identifier, in: window)?.accessibilityValue() as? String
    }

    private func mp_startPlayback(of tab: BrowserTabHandle, button: String = "#play-audio") async throws {
        _ = try await evaluateJavaScript("document.querySelector('\(button)').click(); 0", in: webView(of: tab))
        let playing = await waitUntil(timeout: 8) { tab.state.media?.isPlaying == true }
        let status = try? await text("#media-status", in: tab)
        XCTAssertTrue(playing, "The page should report playback (status: \(status.flatMap { $0 } ?? "nil"))")
    }

    /// (#432) A player that puts a video paused behind its back straight back to playing (YouTube's does) must still be
    /// paused by the mini-player: pause and play go through the page's Media Session handlers first. Found by the
    /// real-site test `RealSitesE2ETests.testPublicVideoReachesNowPlayingAndTheMiniPlayer` (flaky before).
    private func mp_MiniPlayerPauseSticksOnAPlayerThatResumesAfterAnOutsidePause() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let audio = try await openTabAndWait(fixtureURL("/media/audio"))
        try await mp_startPlayback(of: audio)
        let supported = await waitUntil { audio.state.media?.supportsSessionActions == true }
        try XCTSkipUnless(supported, "This WebKit doesn't expose navigator.mediaSession.callActionHandler")
        _ = try await js("""
            (() => { const a = document.querySelector('audio'); let handled = false;
              navigator.mediaSession.setActionHandler('pause', () => { handled = true; a.pause(); });
              navigator.mediaSession.setActionHandler('play', () => { handled = false; a.play(); });
              a.addEventListener('pause', () => { if (!handled) { setTimeout(() => a.play(), 50); } });
              return 0; })()
            """, in: audio)
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let bar = try controls(in: window)
        let shown = await waitUntil { !bar.isHidden }
        XCTAssertTrue(shown)
        XCTAssertTrue(driver.pressElement(identifier: "aere.mediaPlayPauseButton", in: window))
        try await Task.sleep(for: .milliseconds(600))
        let status = try await text("#media-status", in: audio)
        XCTAssertEqual(status, "MEDIA-PAUSED", "The pause sticks: the page's own handler paused it")
        XCTAssertEqual(value("aere.mediaPlayPauseButton", in: window), "paused")
        XCTAssertTrue(driver.pressElement(identifier: "aere.mediaPlayPauseButton", in: window))
        let resumed = await waitUntil { self.value("aere.mediaPlayPauseButton", in: window) == "playing" }
        XCTAssertTrue(resumed, "Play goes through the handler too")
    }

    private func mp_MiniPlayerFollowsABackgroundTabControlsItJumpsAndGoesAwayWithTheTab() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let audio = try await openTabAndWait(fixtureURL("/media/audio"))
        try await mp_startPlayback(of: audio)
        let bar = try controls(in: window)
        XCTAssertTrue(bar.isHidden, "No mini-player for the tab you're looking at")

        let other = try await openTabAndWait(fixtureURL("/page-a"))
        let shown = await waitUntil { !bar.isHidden }
        XCTAssertTrue(shown, "A background tab playing media shows the mini-player")
        XCTAssertEqual(browser.mediaItemID, audio.id)
        XCTAssertEqual(value("aere.mediaControlsTitle", in: window), "Audio Fixture")
        XCTAssertEqual(value("aere.mediaPlayPauseButton", in: window), "playing")
        XCTAssertTrue(driver.findView(identifier: "aere.mediaPiPButton", in: window)?.isHidden ?? false, "No PiP for audio")
        XCTAssertTrue(driver.findView(identifier: "aere.mediaExitPiPButton", in: window)?.isHidden ?? false)
        let stillPlaying = try await text("#media-status", in: audio)
        XCTAssertEqual(stillPlaying, "MEDIA-PLAYING", "Background audio keeps playing")
        saveSnapshot(window: window, "m5-media-controls")

        // Pause / play from the sidebar.
        XCTAssertTrue(driver.pressElement(identifier: "aere.mediaPlayPauseButton", in: window))
        let paused = await waitUntilAsync { (try? await self.text("#media-status", in: audio)) == "MEDIA-PAUSED" }
        XCTAssertTrue(paused)
        let pausedUI = await waitUntil { self.value("aere.mediaPlayPauseButton", in: window) == "paused" }
        XCTAssertTrue(pausedUI)
        XCTAssertFalse(bar.isHidden, "Paused from here: the mini-player stays to resume")
        XCTAssertTrue(driver.pressElement(identifier: "aere.mediaPlayPauseButton", in: window))
        let resumed = await waitUntil { self.value("aere.mediaPlayPauseButton", in: window) == "playing" }
        XCTAssertTrue(resumed)

        // (#2345) Mute: the tab's own, which the page can't undo; its row shows it too.
        XCTAssertTrue(driver.pressElement(identifier: "aere.mediaMuteButton", in: window))
        let muted = await waitUntil { self.value("aere.mediaMuteButton", in: window) == "muted" }
        XCTAssertTrue(muted)
        XCTAssertTrue(audio.state.isAudioMuted)
        assertPageMuted(audio, "Muted from the mini-player")
        let audioRow = try row(audio.id, in: window)
        let rowMuted = await waitUntil { audioRow.muteButton.accessibilityValue() as? String == "muted" && !audioRow.muteButton.isHidden }
        XCTAssertTrue(rowMuted)
        _ = try await evaluateJavaScript("(() => { const a = document.querySelector('audio'); a.volume = 0.5; a.muted = false; return 0; })()", in: webView(of: audio))
        assertPageMuted(audio, "The page can't unmute itself")
        XCTAssertEqual(value("aere.mediaMuteButton", in: window), "muted")
        XCTAssertTrue(driver.pressElement(identifier: "aere.mediaMuteButton", in: window))
        let unmuted = await waitUntil { self.value("aere.mediaMuteButton", in: window) == "unmuted" }
        XCTAssertTrue(unmuted)

        // The title jumps to the tab (and the mini-player hides while you look at it).
        XCTAssertTrue(driver.pressElement(identifier: "aere.mediaControlsTitle", in: window))
        XCTAssertEqual(browser.selectedTabID, audio.id)
        XCTAssertTrue(bar.isHidden)
        browser.selectTab(id: other.id)
        XCTAssertFalse(bar.isHidden)

        // Closing the playing tab removes the mini-player.
        browser.closeTab(id: audio.id)
        let gone = await waitUntil { bar.isHidden }
        XCTAssertTrue(gone)
        XCTAssertNil(browser.mediaItemID)
        XCTAssertFalse(NSApp.isActive)
    }

    private func mp_PictureInPictureFromTheMiniPlayer() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        XCTAssertFalse(LocalHTTPFixtureServer.sampleMP4.isEmpty, "The H.264 fixture should have been generated")
        let video = try await openTabAndWait(fixtureURL("/media/video"))
        try await mp_startPlayback(of: video, button: "#play-video")
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let bar = try controls(in: window)
        let shown = await waitUntil { !bar.isHidden }
        XCTAssertTrue(shown)
        XCTAssertEqual(browser.mediaItemID, video.id)
        XCTAssertFalse(try XCTUnwrap(driver.findView(identifier: "aere.mediaPiPButton", in: window)).isHidden,
                       "Video offers Picture in Picture")

        let windowsBefore = Self.ownWindowNumbers()
        XCTAssertTrue(driver.pressElement(identifier: "aere.mediaPiPButton", in: window))
        let answered = await waitUntil(timeout: 8) { browser.lastPictureInPictureResult != nil }
        XCTAssertTrue(answered)
        XCTAssertEqual(browser.lastPictureInPictureResult, "ok")
        // (#241) A real PiP window only with TEST_RUNNER_AERE_REAL_PIP=1; otherwise the request was a dry run (the
        // page picked the video and answered "ok") and no window opened on the desktop.
        if !AutoPictureInPicture.recordsInsteadOfPresenting {
            let entered = await waitUntil(timeout: 8) { video.state.media?.isInPictureInPicture == true }
            let pipStatus = try? await text("#pip-status", in: video)
            XCTAssertTrue(entered, "The page reports PiP (status: \(pipStatus.flatMap { $0 } ?? "nil"))")
            let exitShown = await waitUntil {
                self.driver.findView(identifier: "aere.mediaExitPiPButton", in: window)?.isHidden == false
            }
            XCTAssertTrue(exitShown)
            XCTAssertTrue(driver.pressElement(identifier: "aere.mediaExitPiPButton", in: window))
            let exited = await waitUntil(timeout: 8) { video.state.media?.isInPictureInPicture == false }
            XCTAssertTrue(exited, "closeAllMediaPresentations leaves PiP")
        } else {
            // (2026-12-14, owner's ask) The button opens Aere's own miniplayer, never Apple's picture-in-picture window.
            let miniplayer = browser.autoPictureInPicture.miniplayer
            XCTAssertTrue(miniplayer.isPresented, "The PiP button opens the miniplayer")
            XCTAssertEqual(miniplayer.hostedItemID, video.id)
            _ = windowsBefore
            XCTAssertFalse(NSApp.windows.contains { NSStringFromClass(type(of: $0)).contains("PIP") }, "No system PiP window")
            XCTAssertFalse(bar.isHidden, "The media card stays")
            XCTAssertTrue(driver.pressElement(identifier: "aere.mediaExitPiPButton", in: window), "Close Miniplayer")
            let closed = await waitUntil(timeout: 8) { !miniplayer.isPresented }
            XCTAssertTrue(closed)
        }

        // A video that disables PiP: no PiP button, and a request anyway is refused and reported.
        let disabled = try await openTabAndWait(fixtureURL("/media/pip-disabled"))
        try await mp_startPlayback(of: disabled, button: "#play-video")
        browser.selectTab(id: try XCTUnwrap(browser.tabs.first { $0.state.url?.path() == "/page-a" }).id)
        let switched = await waitUntil { browser.mediaItemID == disabled.id }
        XCTAssertTrue(switched)
        XCTAssertEqual(disabled.state.media?.hasVideo, true)
        XCTAssertEqual(disabled.state.media?.allowsPictureInPicture, false)
        XCTAssertTrue(driver.findView(identifier: "aere.mediaPiPButton", in: window)?.isHidden ?? false,
                      "disablepictureinpicture hides the PiP button")
        browser.enterPictureInPicture()
        let refused = await waitUntil(timeout: 8) { browser.lastPictureInPictureResult?.hasPrefix("error:") == true }
        XCTAssertTrue(refused, "disablepictureinpicture is honoured (got \(browser.lastPictureInPictureResult ?? "nil"))")
        XCTAssertFalse(disabled.state.media?.isInPictureInPicture ?? true)
        let pageStatus = try await text("#pip-status", in: disabled)
        XCTAssertEqual(pageStatus, "PIP-INACTIVE")
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: - From NowPlayingSmokeE2ETests

    // M9 / F9.4: Now Playing and media keys. The app-wide active media tab is published (title, artist, album,
    // artwork from the favicon, playback state, elapsed time and duration); the remote commands play / pause /
    // toggle drive the page through Aere's isolated world; next / previous reach the page's Media Session handlers
    // only where WebKit exposes `callActionHandler`, and are disabled otherwise. Incognito tabs are never published.
    //
    // Hardware media keys can't be pressed from a test: under the XCTest host the controller records into a
    // `RecordingNowPlayingSink` (so tests never take over the user's Now Playing widget), and tests call the
    // installed command handler / `perform(_:)` directly.

    private var sink: RecordingNowPlayingSink {
        get throws { try XCTUnwrap(app.nowPlaying.sink as? RecordingNowPlayingSink) }
    }

    private func info(_ key: String) -> Any? {
        (app.nowPlaying.sink as? RecordingNowPlayingSink)?.nowPlayingInfo?[key]
    }

    private func registerSessionPage() {
        let icon = IconBytes.png(side: 64, color: .systemOrange)
        fixtureServer.registerRoute("/np/icon.png") { _ in .init(contentType: "image/png", body: icon) }
        fixtureServer.registerRoute("/np/session") { _ in
            .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>Session Page</title>
            <link rel="icon" type="image/png" sizes="64x64" href="/np/icon.png"></head>
            <body>
              <audio id="audio" src="/media/tone.wav" loop></audio>
              <button id="play-audio" onclick="document.querySelector('audio').play()">Play</button>
              <div id="media-status">MEDIA-IDLE</div>
              <div id="track-status">TRACK-NONE</div>
              <script>
                var m = document.querySelector('audio');
                m.addEventListener('playing', function () { document.getElementById('media-status').textContent = 'MEDIA-PLAYING'; });
                m.addEventListener('pause', function () { document.getElementById('media-status').textContent = 'MEDIA-PAUSED'; });
                if ('mediaSession' in navigator) {
                  navigator.mediaSession.metadata = new MediaMetadata({ title: 'Fixture Song', artist: 'Fixture Band', album: 'Fixture Album' });
                  navigator.mediaSession.setActionHandler('nexttrack', function () { document.getElementById('track-status').textContent = 'TRACK-NEXT'; });
                  navigator.mediaSession.setActionHandler('previoustrack', function () { document.getElementById('track-status').textContent = 'TRACK-PREVIOUS'; });
                }
              </script>
            </body></html>
            """)
        }
    }

    private func mediaStatus(_ tab: BrowserTabHandle) async -> String? {
        ((try? await text("#media-status", in: tab)) ?? nil)
    }

    private func np_PublishesSessionMetadataArtworkAndTimesAndCommandsDriveThePage() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerSessionPage()
        let sink = try sink
        XCTAssertNil(sink.nowPlayingInfo, "Nothing playing yet")
        let tab = try await openTabAndWait(fixtureURL("/np/session"))
        try await startMediaPlayback(of: tab)

        let published = await waitUntil { sink.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String == "Fixture Song" }
        XCTAssertTrue(published, "The page's Media Session title is published: \(String(describing: sink.nowPlayingInfo))")
        XCTAssertEqual(app.nowPlaying.activeTab?.id, tab.id)
        XCTAssertEqual(sink.playbackState, .playing)
        XCTAssertEqual(info(MPMediaItemPropertyArtist) as? String, "Fixture Band")
        XCTAssertEqual(info(MPMediaItemPropertyAlbumTitle) as? String, "Fixture Album")
        XCTAssertEqual(info(MPNowPlayingInfoPropertyPlaybackRate) as? Double, 1)
        XCTAssertEqual((info(MPNowPlayingInfoPropertyMediaType) as? NSNumber)?.uintValue,
                       MPNowPlayingInfoMediaType.audio.rawValue)
        let timed = await waitUntil { (self.info(MPMediaItemPropertyPlaybackDuration) as? Double) != nil }
        XCTAssertTrue(timed, "The duration is published once the page knows it")
        XCTAssertEqual(info(MPMediaItemPropertyPlaybackDuration) as? Double ?? 0, 2, accuracy: 0.2, "The 2 s fixture tone")
        XCTAssertNotNil(info(MPNowPlayingInfoPropertyElapsedPlaybackTime) as? Double)
        let artwork = await waitUntil { self.info(MPMediaItemPropertyArtwork) is MPMediaItemArtwork }
        XCTAssertTrue(artwork, "The site's favicon is the artwork")
        let image = (info(MPMediaItemPropertyArtwork) as? MPMediaItemArtwork)?.image(at: NSSize(width: 64, height: 64))
        XCTAssertNotNil(image)
        XCTAssertTrue(sink.enabledCommands.isSuperset(of: [.play, .pause, .togglePlayPause]))

        // Pause through the installed system handler (what a media key calls), then toggle and play directly.
        let handler = try XCTUnwrap(sink.handler, "Remote command handlers are installed")
        XCTAssertEqual(handler(.pause, nil), .success)
        let paused = await waitUntilAsync { await self.mediaStatus(tab) == "MEDIA-PAUSED" }
        XCTAssertTrue(paused, "Pause reaches the page")
        let pausedState = await waitUntil { sink.playbackState == .paused }
        XCTAssertTrue(pausedState)
        XCTAssertEqual(info(MPNowPlayingInfoPropertyPlaybackRate) as? Double, 0)
        XCTAssertEqual(app.nowPlaying.activeTab?.id, tab.id, "A paused tab stays in Now Playing")
        XCTAssertEqual(app.nowPlaying.perform(.togglePlayPause), .success)
        let resumed = await waitUntilAsync { await self.mediaStatus(tab) == "MEDIA-PLAYING" }
        XCTAssertTrue(resumed, "Toggle resumes")
        let playingState = await waitUntil { sink.playbackState == .playing }
        XCTAssertTrue(playingState)
        app.nowPlaying.perform(.play)
        try await Task.sleep(nanoseconds: 300_000_000)
        let stillPlaying = await mediaStatus(tab)
        XCTAssertEqual(stillPlaying, "MEDIA-PLAYING", "Play while playing changes nothing")

        // Next / previous: the page's Media Session handlers where WebKit exposes callActionHandler, else disabled.
        let supportsActions = tab.state.media?.supportsSessionActions == true && tab.state.media?.offersTrackChange == true
        print("NOW-PLAYING: navigator.mediaSession.callActionHandler available = \(supportsActions)")
        if supportsActions {
            XCTAssertTrue(sink.enabledCommands.isSuperset(of: [.nextTrack, .previousTrack]))
            XCTAssertEqual(app.nowPlaying.perform(.nextTrack), .success)
            let next = await waitUntilAsync { ((try? await self.text("#track-status", in: tab)) ?? nil) == "TRACK-NEXT" }
            XCTAssertTrue(next, "Next track runs the page's nexttrack handler")
            app.nowPlaying.perform(.previousTrack)
            let previous = await waitUntilAsync {
                ((try? await self.text("#track-status", in: tab)) ?? nil) == "TRACK-PREVIOUS"
            }
            XCTAssertTrue(previous, "Previous track runs the page's previoustrack handler")
        } else {
            XCTAssertFalse(sink.enabledCommands.contains(.nextTrack), "No way to reach the page's handler: disabled")
            XCTAssertFalse(sink.enabledCommands.contains(.previousTrack))
            XCTAssertEqual(app.nowPlaying.perform(.nextTrack), .commandFailed)
            try await Task.sleep(nanoseconds: 300_000_000)
            let track = (try? await text("#track-status", in: tab)) ?? nil
            XCTAssertEqual(track, "TRACK-NONE")
        }
        await saveComposedSnapshot(window: window, "m9-now-playing")

        // Closing the tab clears Now Playing.
        try browser.closeTab(id: tab.id)
        let cleared = await waitUntil { sink.nowPlayingInfo == nil }
        XCTAssertTrue(cleared, "Closing the media tab clears Now Playing")
        XCTAssertEqual(sink.playbackState, .stopped)
        XCTAssertTrue(sink.enabledCommands.isEmpty)
        XCTAssertEqual(app.nowPlaying.perform(.play), .noActionableNowPlayingItem)
    }

    private func np_MostRecentPlayerWinsFallsBackWhenItsMediaGoesAndIncognitoIsNeverPublished() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let sink = try sink
        let audio = try await openTabAndWait(fixtureURL("/media/audio"))
        try await startMediaPlayback(of: audio)
        let first = await waitUntil { sink.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String == "Audio Fixture" }
        XCTAssertTrue(first, "Without Media Session metadata the page title is the title")
        XCTAssertEqual(info(MPMediaItemPropertyArtist) as? String, audio.state.displayHost, "…and the site the artist")
        XCTAssertNil(info(MPMediaItemPropertyAlbumTitle))

        // A second tab starting playback takes over.
        let video = try await openTabAndWait(fixtureURL("/media/video"))
        try await startMediaPlayback(of: video, button: "#play-video")
        let second = await waitUntil { sink.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String == "Video Fixture" }
        XCTAssertTrue(second, "The most recent player is Now Playing")
        XCTAssertEqual((info(MPNowPlayingInfoPropertyMediaType) as? NSNumber)?.uintValue,
                       MPNowPlayingInfoMediaType.video.rawValue)

        // Its media goes away (navigated): back to the tab still playing.
        video.load(fixtureURL("/page-a"))
        let fellBack = await waitUntil { sink.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String == "Audio Fixture" }
        XCTAssertTrue(fellBack, "Falls back to the other tab with media")
        XCTAssertEqual(app.nowPlaying.activeTab?.id, audio.id)

        // Incognito playback is never published, even as the most recent.
        let incognito = app.openIncognitoWindow()
        let privateTab = incognito.openTab(url: fixtureURL("/media/audio"))
        let loaded = await waitForLoad(of: privateTab, title: "Audio Fixture")
        XCTAssertTrue(loaded)
        try await startMediaPlayback(of: privateTab)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(app.nowPlaying.activeTab?.id, audio.id, "Incognito media never becomes Now Playing")
        XCTAssertEqual(info(MPMediaItemPropertyTitle) as? String, "Audio Fixture")

        // The last public player stops having media: Now Playing clears even though incognito still plays.
        try browser.closeTab(id: audio.id)
        let cleared = await waitUntil { sink.nowPlayingInfo == nil }
        XCTAssertTrue(cleared)
        XCTAssertEqual(sink.playbackState, .stopped)
        XCTAssertEqual(privateTab.state.media?.isPlaying, true)
    }

    // MARK: - From FaviconsSmokeE2ETests

    // M9 / F9.2: favicons. A page's declared icon is fetched (credential-less), downscaled to 32 and 64 px, cached on
    // disk per profile and origin, and shown in sidebar rows, Favorites tiles, Command Bar rows and the Peek and
    // Little Arc headers. Hostile candidates (file:, SVG, oversized, garbage, a decompression bomb) are refused and
    // the next candidate (`/favicon.ico`, here a real ICO) is used. The cache survives a relaunch without a new
    // request, and goes when its profile is deleted.

    private var favicons: FaviconStore {
        get throws { try XCTUnwrap(AereAppController.shared.engine.favicons as FaviconStore?) }
    }

    /// Set when an icon request arrives with a Cookie header (the page sets one).
    private let iconRequestHadCookie = OSAllocatedUnfairLock(initialState: false)

    private func registerIconRoutes() {
        let good = IconBytes.png(side: 128, color: NSColor(srgbRed: 0.8, green: 0.1, blue: 0.1, alpha: 1))
        let sawCookie = iconRequestHadCookie
        fixtureServer.registerRoute("/icons/good.png") { request in
            if request.headers.keys.contains(where: { $0.lowercased() == "cookie" }) {
                sawCookie.withLock { $0 = true }
            }
            return .init(contentType: "image/png", body: good)
        }
        fixtureServer.registerRoute("/fav/good") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Good Icon</title>
            <link rel="icon" sizes="128x128" href="/icons/good.png"></head>
            <body><h1>Good Icon</h1><div id="load-token">\(Int(Date().timeIntervalSince1970 * 1000))</div></body></html>
            """, headers: ["Set-Cookie": "session=secret; Path=/"])
        }
        // Hostile candidates, tried best-first: 64x64 huge (cut off), apple-touch garbage, 72x72 bomb; file: and
        // SVG are never fetched; /favicon.ico (a real ICO holding a PNG) is the one that works.
        let huge = Data(count: SiteIconFetch.maxBytes + 64 * 1024)
        fixtureServer.registerRoute("/icons/huge.png") { _ in .init(contentType: "image/png", body: huge) }
        fixtureServer.registerRoute("/icons/garbage.png") { _ in
            .init(contentType: "image/png", body: Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }))
        }
        let bomb = IconBytes.pngClaiming(width: 100_000, height: 100_000)
        fixtureServer.registerRoute("/icons/bomb.png") { _ in .init(contentType: "image/png", body: bomb) }
        fixtureServer.registerRoute("/icons/vector.svg") { _ in
            .init(contentType: "image/svg+xml", body: Data("<svg xmlns='http://www.w3.org/2000/svg'/>".utf8))
        }
        let ico = IconBytes.ico(wrapping: IconBytes.png(side: 32, color: NSColor(srgbRed: 0.1, green: 0.3, blue: 0.8, alpha: 1)))
        fixtureServer.registerRoute("/favicon.ico") { _ in .init(contentType: "image/x-icon", body: ico) }
        fixtureServer.registerRoute("/fav/hostile") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Hostile Icons</title>
            <link rel="icon" href="file:///etc/hosts">
            <link rel="icon" type="image/svg+xml" href="/icons/vector.svg">
            <link rel="icon" sizes="64x64" href="/icons/huge.png">
            <link rel="apple-touch-icon" href="/icons/garbage.png">
            <link rel="icon" sizes="72x72" href="/icons/bomb.png">
            </head><body><h1>Hostile Icons</h1></body></html>
            """)
        }
    }

    private func waitForFavicon(_ tab: BrowserTabHandle, timeout: TimeInterval = 10) async -> Bool {
        await waitUntil(timeout: timeout) { tab.state.favicon != nil }
    }

    private func pixelWidths(_ image: NSImage?) -> [Int] {
        (image?.representations ?? []).map(\.pixelsWide).sorted()
    }

    private func fav_DeclaredIconIsCachedAndShownInRowsTilesCommandBarPeekAndLittleArc() async throws {
        let storageID = UUID()
        let window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        registerIconRoutes()
        let browser = try browser
        let workspace = try workspace
        let profile = try XCTUnwrap(browser.currentProfile)

        let tab = try await openTabAndWait(fixtureURL("/fav/good"))
        let gotIcon = await waitForFavicon(tab)
        XCTAssertTrue(gotIcon, "The declared icon arrives")
        XCTAssertEqual(pixelWidths(tab.state.favicon), [32, 64], "Downscaled to 32 and 64 px")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/icons/good.png"), 1)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/favicon.ico"), 0, "The declared icon was enough")
        XCTAssertFalse(iconRequestHadCookie.withLock { $0 }, "Icon requests carry no cookies")

        // On disk, per profile and origin.
        let folder = try XCTUnwrap(try favicons.folder(for: profile.id))
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        XCTAssertEqual(files.count, 2)
        XCTAssertTrue(files.allSatisfy { $0.hasSuffix("-32.png") || $0.hasSuffix("-64.png") }, "\(files)")
        XCTAssertTrue(folder.path.hasPrefix(AereAppController.shared.launchOptions.isolatedStorageRoot.path))

        // Sidebar row.
        let row = try XCTUnwrap(driver.findView(identifier: "aere.tabRow.\(tab.id.uuidString)", in: window) as? TabRowView)
        // The row binds through its observation loop, a turn after the tab's state (#166).
        let rowIcon = await waitUntil { row.favicon != nil }
        XCTAssertTrue(rowIcon, "The sidebar row shows the icon")
        // A second tab of the same site gets the cached icon at once, without another request.
        let sibling = try await openTabAndWait(fixtureURL("/page-a?title=Same%20Origin"))
        XCTAssertNotNil(sibling.state.favicon, "Same origin: the icon is already known")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/icons/good.png"), 1)

        // Favorites tile.
        XCTAssertTrue(workspace.drop(tab.id, on: .section(.favorite, index: nil), in: browser.currentSpace))
        let tile = try XCTUnwrap(driver.findView(identifier: "aere.favoriteTile.0", in: window) as? FavoriteTileView)
        XCTAssertNotNil(tile.favicon)
        saveSnapshot(of: try XCTUnwrap(driver.findView(identifier: "aere.sidebar", in: window)), "m9-favicons-sidebar")

        // Command Bar rows for the tab.
        browser.showCommandBar(.newTab)
        try typeInCommandBar("Same Origin")
        let panel = try XCTUnwrap(commandBarPanel())
        let commandRow = try XCTUnwrap((0..<9).lazy.compactMap {
            self.driver.findView(identifier: "aere.commandBarResult.\($0)", in: panel) as? CommandBarRowView
        }.first { $0.suggestion?.kind == .tab })
        XCTAssertNotNil(commandRow.favicon)
        if let content = panel.contentView { saveSnapshot(of: content, "m9-favicons-command-bar") }
        try commandBarCommand(#selector(NSResponder.cancelOperation(_:)))

        // Peek header.
        browser.showPeek(fixtureURL("/page-b"))
        let peekIcon = await waitUntil(timeout: 10) {
            (self.driver.findView(identifier: "aere.peekFavicon", in: window) as? FaviconView)?.image != nil
        }
        XCTAssertTrue(peekIcon, "Fold shows the site's icon")
        _ = await waitUntil(timeout: 5) {
            self.driver.findView(identifier: "aere.peekOverlay", in: window)?.accessibilityLabel() == "Fold: Page B"
        }
        await saveComposedSnapshot(window: window, "m9-favicons-peek")
        XCTAssertTrue(driver.pressElement(identifier: "aere.peekCloseButton", in: window))

        // Little Arc header.
        let littleArc = try XCTUnwrap(AereAppController.shared.openLittleArc(url: fixtureURL("/page-c")))
        let arcIcon = await waitUntil(timeout: 10) { littleArc.tab.state.favicon != nil }
        XCTAssertTrue(arcIcon)
        let panelWindow = try XCTUnwrap(littleArc.window)
        let arcFavicon = try XCTUnwrap(driver.findView(identifier: "aere.littleArcFavicon", in: panelWindow) as? FaviconView)
        XCTAssertNotNil(arcFavicon.image)
        XCTAssertFalse(arcFavicon.isHidden)
        littleArc.window?.close()

        // Relaunch: the restored (unloaded) tab shows the icon from disk, with no new request.
        workspace.saveSession()
        let requestsBefore = fixtureServer.requestCount(matchingPath: "/icons/good.png")
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        registerIconRoutes()
        let restoredBrowser = try self.browser
        let unselected: UUID = [tab.id, sibling.id].first { $0 != restoredBrowser.selectedItemID } ?? tab.id
        let restoredItem = try XCTUnwrap(try self.workspace.items[unselected])
        let restored = try XCTUnwrap(try self.workspace.tab(for: restoredItem))
        XCTAssertTrue(restored.state.isHibernated, "Not loaded yet")
        let fromDisk = await waitForFavicon(restored)
        XCTAssertTrue(fromDisk, "The cached icon is read back from disk")
        XCTAssertEqual(try favicons.diskHits, 1)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/icons/good.png"), requestsBefore)
    }

    private func fav_HostileCandidatesAreRefusedAndFaviconIcoIsTheFallback() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerIconRoutes()
        let tab = try await openTabAndWait(fixtureURL("/fav/hostile", secondary: true))
        let gotIcon = await waitForFavicon(tab, timeout: 15)
        XCTAssertTrue(gotIcon, "/favicon.ico is used after the bad candidates")
        XCTAssertEqual(pixelWidths(tab.state.favicon), [32, 64])
        let rejections = try favicons.rejections
        XCTAssertTrue(rejections.contains("refused:file:///etc/hosts"), "\(rejections)")
        XCTAssertTrue(rejections.contains { $0.hasPrefix("svg:") && $0.hasSuffix("/icons/vector.svg") }, "\(rejections)")
        XCTAssertTrue(rejections.contains { $0.hasPrefix("too-large:") && $0.hasSuffix("/icons/huge.png") }, "\(rejections)")
        XCTAssertTrue(rejections.contains { $0.hasPrefix("undecodable:") && $0.hasSuffix("/icons/garbage.png") }, "\(rejections)")
        XCTAssertTrue(rejections.contains { $0.hasPrefix("undecodable:") && $0.hasSuffix("/icons/bomb.png") }, "\(rejections)")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/icons/vector.svg"), 0, "SVG is never fetched")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/favicon.ico"), 1)

        // An origin with no usable icon at all keeps the letter badge and isn't retried on every load.
        fixtureServer.registerRoute("/favicon.ico") { _ in .init(statusCode: 404, statusText: "Not Found", body: Data()) }
        let plain = try await openTabAndWait(fixtureURL("/page-a?title=No%20Icon"))
        let settled = await waitUntil(timeout: 5) {
            self.fixtureServer.requestCount(matchingPath: "/favicon.ico") >= 2
        }
        XCTAssertTrue(settled)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(plain.state.favicon)
        let row = try XCTUnwrap(driver.findView(identifier: "aere.tabRow.\(plain.id.uuidString)", in: window) as? TabRowView)
        XCTAssertNil(row.favicon, "The letter badge stays")
        plain.reload()
        _ = await waitForLoad(of: plain)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/favicon.ico"), 2, "Not retried right away")
    }

    private func fav_DeletingAProfileRemovesItsIconCache() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerIconRoutes()
        let browser = try browser
        let workspace = try workspace
        let studio = try workspace.createProfile(name: "Studio")
        let space = try workspace.createSpace(name: "Studio Space", theme: .blue, profileID: studio.id)
        browser.switchToSpace(space.id)
        let tab = try await openTabAndWait(fixtureURL("/fav/good"))
        let gotIcon = await waitForFavicon(tab)
        XCTAssertTrue(gotIcon)
        let folder = try XCTUnwrap(try favicons.folder(for: studio.id))
        let written = await waitUntil(timeout: 5) { FileManager.default.fileExists(atPath: folder.path) }
        XCTAssertTrue(written)

        let deleted = expectation(description: "profile deleted")
        try workspace.deleteProfile(studio.id) { _ in deleted.fulfill() }
        await fulfillment(of: [deleted], timeout: 10)
        let removed = await waitUntil(timeout: 5) { !FileManager.default.fileExists(atPath: folder.path) }
        XCTAssertTrue(removed, "The profile's icon folder is deleted with it")
        XCTAssertNil(try favicons.image(for: fixtureURL("/fav/good"), profile: studio.tabProfile))
    }

    // MARK: - From MediaFromLayoutE2ETests

    // MARK: Helpers

    private func row(_ id: UUID, in window: NSWindow) throws -> TabRowView {
        try XCTUnwrap(driver.findView(identifier: "aere.tabRow.\(id.uuidString)", in: window) as? TabRowView, "No row for \(id)")
    }

    @discardableResult
    private func load(_ path: String, title: String, in tab: BrowserTabHandle, secondary: Bool = false) async -> Bool {
        tab.load(fixtureURL(path, secondary: secondary))
        return await waitUntil(timeout: 10) {
            !tab.state.isLoading && tab.state.title == title
                && tab.state.url?.path() == URL(string: "http://x\(path)")?.path()
        }
    }

    /// A real click on an AppKit view's centre (or `point` in it), through the window.
    private func click(_ view: NSView, at point: NSPoint? = nil) {
        guard let window = view.window else { return }
        window.layoutIfNeeded()
        let local = point ?? NSPoint(x: view.bounds.midX, y: view.bounds.midY)
        driver.clickInWindow(at: view.convert(local, to: nil), in: window)
    }

    private func mutedBits(_ tab: BrowserTabHandle) -> UInt? { (tab as? WebKitTab)?.pageMutedState }

    private func assertPageMuted(_ tab: BrowserTabHandle, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let bits = mutedBits(tab) else {
            XCTFail("No page mute state (\(message))", file: file, line: line)
            return
        }
        XCTAssertEqual(bits & PageAudio.audioMutedBit, PageAudio.audioMutedBit, message, file: file, line: line)
    }

    private func play(_ tab: BrowserTabHandle) async throws {
        _ = try await evaluateJavaScript("document.querySelector('#play-audio').click(); 0", in: webView(of: tab))
        let playing = await waitUntil(timeout: 8) { tab.state.media?.isPlaying == true }
        XCTAssertTrue(playing, "The audio fixture plays")
    }

    /// `/qa13a/sounds`: a cross-origin frame with its own `<audio>` (`frame()` plays it), `late()` makes and plays a
    /// new `Audio` (after a mute), `webAudio()` starts an oscillator at -140 dB, `unmuteAll()` is the page trying to
    /// undo a mute (`muted = false`, `volume = 1` on every element it can reach).
    private func registerSoundPages() {
        let frameURL = fixtureURL("/qa13a/frame-audio", secondary: true).absoluteString
        fixtureServer.registerRoute("/qa13a/frame-audio") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Frame</title></head><body>
            <audio id="a" src="/media/tone.wav" loop></audio><script>
            window.addEventListener('message', (e) => {
              const a = document.getElementById('a');
              if (e.data === 'unmute') { a.muted = false; a.volume = 1; parent.postMessage('frame-unmuted', '*'); return; }
              a.play().then(() => parent.postMessage('frame-playing', '*'), (err) => parent.postMessage('frame-' + err.name, '*'));
            });
            </script></body></html>
            """)
        }
        fixtureServer.registerRoute("/qa13a/sounds") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Sounds</title></head><body>
            <iframe id="f" src="\(frameURL)"></iframe>
            <script>
            window.log = [];
            window.addEventListener('message', (e) => window.log.push(String(e.data)));
            function frame() { document.getElementById('f').contentWindow.postMessage('play', '*'); }
            function late() {
              const a = new Audio('/media/tone.wav'); a.loop = true; window.lateAudio = a;
              a.play().then(() => log.push('late-playing'), (e) => log.push('late-' + e.name));
            }
            function webAudio() {
              const c = new AudioContext(); const o = c.createOscillator(); const g = c.createGain();
              g.gain.value = 0.0000001; o.connect(g); g.connect(c.destination); o.start(); window.ctx = c;
              c.resume().then(() => log.push('ctx-' + c.state));
            }
            function unmuteAll() {
              for (const m of document.querySelectorAll('audio,video')) { m.muted = false; m.volume = 1; }
              if (window.lateAudio) { lateAudio.muted = false; lateAudio.volume = 1; }
              document.getElementById('f').contentWindow.postMessage('unmute', '*');
              if (window.ctx) ctx.resume();
              log.push('page-unmuted');
            }
            </script></body></html>
            """)
        }
    }

    private func pageLog(_ tab: BrowserTabHandle) async throws -> [String] {
        let raw = try await evaluateJavaScript("JSON.stringify(window.log || [])", in: webView(of: tab)) as? String ?? "[]"
        return (try? JSONDecoder().decode([String].self, from: Data(raw.utf8))) ?? []
    }

    private func mute_startPlayback(of tab: BrowserTabHandle) async throws {
        _ = try await evaluateJavaScript("document.querySelector('#play-audio').click(); 0", in: webView(of: tab))
        let playing = await waitUntil(timeout: 8) { tab.state.media?.isPlaying == true }
        XCTAssertTrue(playing, "The audio fixture plays")
    }

    // MARK: Mute

    /// Every kind of sound shows the speaker: a cross-origin frame's audio, Web Audio. Muted, the page can't undo it
    /// (`muted = false`, new `Audio` after the mute, `resume()`), and the mute stays through a navigation to another
    /// site (a new web process), a reload, a web-process crash and hibernation (a new web view). A paused `<video>`
    /// shows nothing. A background row's speaker doesn't select it. Closing a muted tab is clean.
    private func mute_MuteCoversEverySoundAndSurvivesNavigationCrashAndHibernation() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        registerSoundPages()
        let paused = try await openTabAndWait(fixtureURL("/media/video"))
        let tab = try await openTabAndWait(fixtureURL("/qa13a/sounds"))
        let soundRow = try row(tab.id, in: window)
        XCTAssertTrue(soundRow.muteButton.isHidden, "Silent so far")

        // A cross-origin frame's audio shows the speaker (the page script can't see into it; WebKit can).
        _ = try await evaluateJavaScript("frame(); 0", in: webView(of: tab))
        let framePlaying = await waitUntilAsync(timeout: 8) { (try? await self.pageLog(tab))?.contains("frame-playing") == true }
        XCTAssertTrue(framePlaying)
        let frameSpeaker = await waitUntil(timeout: 8) { soundRow.muteButton.accessibilityValue() as? String == "playing" }
        XCTAssertTrue(frameSpeaker, "A frame's audio shows the speaker")
        XCTAssertNil(tab.state.media, "The main frame has no media of its own")

        // Web Audio too.
        _ = try await evaluateJavaScript("webAudio(); 0", in: webView(of: tab))
        let ctxRunning = await waitUntilAsync(timeout: 8) { (try? await self.pageLog(tab))?.contains("ctx-running") == true }
        XCTAssertTrue(ctxRunning)

        // A paused <video> elsewhere shows nothing.
        XCTAssertTrue(try row(paused.id, in: window).muteButton.isHidden, "A paused <video> isn't sound")

        // Mute from a background row: the row isn't selected by it.
        let selectedBefore = browser.selectedTabID
        browser.selectTab(id: paused.id)
        click(soundRow.muteButton)
        let muted = await waitUntil { tab.state.isAudioMuted }
        XCTAssertTrue(muted)
        XCTAssertEqual(browser.selectedTabID, paused.id, "The speaker doesn't select its row")
        _ = selectedBefore
        assertPageMuted(tab, "Muted from the row")
        XCTAssertFalse(tab.state.isAudible)

        // The page tries to undo it, and starts new sound after the mute (in front: WebKit aborts a new play() in a
        // hidden page).
        browser.selectTab(id: tab.id)
        _ = try await evaluateJavaScript("unmuteAll(); late(); 0", in: webView(of: tab))
        let late = await waitUntilAsync(timeout: 8) {
            let log = (try? await self.pageLog(tab)) ?? []
            return log.contains("late-playing") && log.contains("frame-unmuted")
        }
        if !late { print("M13A-QA page log: \((try? await pageLog(tab)) ?? [])") }
        XCTAssertTrue(late)
        try await Task.sleep(for: .milliseconds(300))
        assertPageMuted(tab, "The page can't unmute itself")
        XCTAssertTrue(tab.state.isAudioMuted)
        XCTAssertEqual(soundRow.muteButton.accessibilityValue() as? String, "muted")
        let lateMuted = try await evaluateJavaScript("lateAudio.muted", in: webView(of: tab)) as? Bool
        XCTAssertEqual(lateMuted, false, "WebKit's page mute is invisible to the page")

        // Another site (a new web process): still muted.
        let wv = try webView(of: tab)
        let pidBefore = (wv.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value ?? 0
        let crossed = await load("/media/audio", title: "Audio Fixture", in: tab, secondary: true)
        XCTAssertTrue(crossed)
        try await play(tab)
        let pidAfter = (wv.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value ?? 0
        print("M13A-QA cross-site web process \(pidBefore) -> \(pidAfter)")
        assertPageMuted(tab, "Muted on another site")
        XCTAssertEqual(soundRow.muteButton.accessibilityValue() as? String, "muted")

        // Reload.
        tab.reload()
        let reloaded = await waitForLoad(of: tab, title: "Audio Fixture")
        XCTAssertTrue(reloaded)
        assertPageMuted(tab, "Muted after a reload")

        // A web-process crash, then the tab's reload.
        let pid = (wv.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value ?? 0
        XCTAssertGreaterThan(pid, 0)
        kill(pid, SIGKILL)
        let crashed = await waitUntil(timeout: 10) { tab.state.isCrashed }
        XCTAssertTrue(crashed)
        XCTAssertEqual(soundRow.muteButton.accessibilityValue() as? String, "muted", "The speaker stays to unmute")
        tab.reload()
        let recovered = await waitUntil(timeout: 10) { !tab.state.isCrashed && !tab.state.isLoading && tab.state.title == "Audio Fixture" }
        XCTAssertTrue(recovered)
        try await play(tab)
        assertPageMuted(tab, "Muted after a crash")

        // Hibernation: a new web view gets the mute.
        _ = try await evaluateJavaScript("document.querySelector('audio').pause(); 0", in: webView(of: tab))
        let stopped = await waitUntil(timeout: 8) { tab.state.media?.isPlaying == false }
        XCTAssertTrue(stopped)
        let oldWebView = try webView(of: tab)
        browser.selectTab(id: paused.id)
        tab.hibernate()
        XCTAssertTrue(tab.state.isHibernated)
        XCTAssertEqual(soundRow.muteButton.accessibilityValue() as? String, "muted", "A sleeping muted tab still says so")
        browser.selectTab(id: tab.id)
        let awake = await waitForLoad(of: tab, title: "Audio Fixture")
        XCTAssertTrue(awake)
        XCTAssertFalse(try webView(of: tab) === oldWebView, "A new web view")
        try await play(tab)
        assertPageMuted(tab, "Muted after hibernation")

        // Unmute: sound again, the speaker says so.
        click(soundRow.muteButton)
        let unmuted = await waitUntil { soundRow.muteButton.accessibilityValue() as? String == "playing" }
        XCTAssertTrue(unmuted)
        XCTAssertEqual((mutedBits(tab) ?? 1) & PageAudio.audioMutedBit, 0)

        // Close a muted tab: no stray mini-player or row.
        click(soundRow.muteButton)
        let mutedAgain = await waitUntil { tab.state.isAudioMuted }
        XCTAssertTrue(mutedAgain)
        browser.closeTab(id: tab.id)
        XCTAssertNil(driver.findView(identifier: "aere.tabRow.\(tab.id.uuidString)", in: window))
        let noPlayer = await waitUntil { browser.mediaItemID != tab.id }
        XCTAssertTrue(noPlayer)
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: Mute

    /// A tab making sound gets a speaker on its row; a real click mutes the whole page (WebKit's page mute, which
    /// the page can't see or undo), the speaker stays crossed out, and the mute survives a reload. The row's menu
    /// and the Command Bar do the same. Incognito tabs too.
    private func mute_MuteButtonOnAPlayingTabMutesTheWholePage() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let quiet = try await openTabAndWait(fixtureURL("/page-a"))
        let audio = try await openTabAndWait(fixtureURL("/media/audio"))
        let audioRow = try row(audio.id, in: window)
        XCTAssertTrue(audioRow.muteButton.isHidden, "No speaker before any sound")
        try await mute_startPlayback(of: audio)
        let shown = await waitUntil(timeout: 8) { !audioRow.muteButton.isHidden }
        XCTAssertTrue(shown, "A playing tab shows the speaker (WebKit reports audio: \(audio.state.reportsPlayingAudio))")
        XCTAssertEqual(audioRow.muteButton.accessibilityValue() as? String, "playing")
        XCTAssertTrue(try row(quiet.id, in: window).muteButton.isHidden, "A silent tab has none")
        saveSnapshot(of: audioRow, "m13a-mute-button-playing")

        // A real click mutes the page; the page keeps playing and its own `muted` is untouched.
        click(audioRow.muteButton)
        let muted = await waitUntil { audio.state.isAudioMuted }
        XCTAssertTrue(muted)
        let mutedUI = await waitUntil { audioRow.muteButton.accessibilityValue() as? String == "muted" }
        XCTAssertTrue(mutedUI, "The speaker shows muted")
        XCTAssertFalse(audioRow.muteButton.isHidden)
        let webKitTab = try XCTUnwrap(audio as? WebKitTab)
        print("M13A-METRIC mute path: \(webKitTab.pageMutedState == nil ? "DOM fallback" : "WebKit page mute"), _isPlayingAudio reported: \(audio.state.reportsPlayingAudio)")
        if let state = webKitTab.pageMutedState {
            XCTAssertEqual(state & PageAudio.audioMutedBit, PageAudio.audioMutedBit, "WebKit's page audio is muted")
        } else {
            let domMuted = try await evaluateJavaScript("document.querySelector('audio').muted", in: webView(of: audio)) as? Bool
            XCTAssertEqual(domMuted, true, "Without page mute the media elements are muted")
        }
        XCTAssertFalse(audio.state.isAudible, "A muted tab isn't audible")
        let status = try await text("#media-status", in: audio)
        XCTAssertEqual(status, "MEDIA-PLAYING", "Muting doesn't pause")
        saveSnapshot(of: audioRow, "m13a-mute-button-muted")

        // Still muted after a reload (and the speaker stays to unmute it).
        audio.reload()
        let reloaded = await waitForLoad(of: audio, title: "Audio Fixture")
        XCTAssertTrue(reloaded)
        try await mute_startPlayback(of: audio)
        XCTAssertTrue(audio.state.isAudioMuted)
        if let state = webKitTab.pageMutedState { XCTAssertEqual(state & PageAudio.audioMutedBit, PageAudio.audioMutedBit) }
        XCTAssertEqual(audioRow.muteButton.accessibilityValue() as? String, "muted")

        // Unmute with another real click.
        click(audioRow.muteButton)
        let unmuted = await waitUntil { !audio.state.isAudioMuted }
        XCTAssertTrue(unmuted)
        let playingUI = await waitUntil { audioRow.muteButton.accessibilityValue() as? String == "playing" }
        XCTAssertTrue(playingUI)
        if let state = webKitTab.pageMutedState { XCTAssertEqual(state & PageAudio.audioMutedBit, 0) }

        // The row's menu, then the Command Bar (selected tab).
        let menu = try XCTUnwrap(browser.menu(for: .item(audio.id)))
        XCTAssertEqual(menu.item(withIdentifier: "aere.menu.muteTab")?.title, "Mute Tab")
        try chooseMenuItem("aere.menu.muteTab", for: .item(audio.id), in: browser)
        XCTAssertTrue(audio.state.isAudioMuted)
        XCTAssertEqual(browser.menu(for: .item(audio.id))?.item(withIdentifier: "aere.menu.muteTab")?.title, "Unmute Tab")
        browser.selectTab(id: audio.id)
        try runCommand("unmute", in: browser)
        XCTAssertFalse(audio.state.isAudioMuted, "Mute or Unmute Tab from the Command Bar")

        // Pausing takes the speaker away (nothing to mute).
        _ = try await evaluateJavaScript("document.querySelector('audio').pause(); 0", in: webView(of: audio))
        let gone = await waitUntil(timeout: 8) { audioRow.muteButton.isHidden }
        XCTAssertTrue(gone, "No speaker once the tab is silent")

        // Incognito: the same button works.
        let incognito = AereAppController.shared.openIncognitoWindow()
        let privateWindow = try XCTUnwrap(incognito.window)
        let privateTab = incognito.openTab(url: fixtureURL("/media/audio"))
        let loaded = await waitUntil(timeout: 10) { !privateTab.state.isLoading && privateTab.state.title == "Audio Fixture" }
        XCTAssertTrue(loaded)
        try await mute_startPlayback(of: privateTab)
        let privateRow = try row(privateTab.id, in: privateWindow)
        let privateShown = await waitUntil(timeout: 8) { !privateRow.muteButton.isHidden }
        XCTAssertTrue(privateShown, "Incognito rows get the speaker")
        click(privateRow.muteButton)
        let privateMuted = await waitUntil { privateTab.state.isAudioMuted }
        XCTAssertTrue(privateMuted, "Muting works in incognito")
        XCTAssertFalse(audio.state.isAudioMuted, "Only that tab")
        privateWindow.close()
        XCTAssertFalse(NSApp.isActive)
    }

    /// A favorite has no row, so its tile gets the speaker: there while the tab makes sound or is muted, a click on it
    /// mutes without selecting the tab, and the rest of the tile still selects it.
    private func mute_AFavoritesTileHasTheSpeaker() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let audio = try await openTabAndWait(fixtureURL("/media/audio"))
        XCTAssertTrue(try workspace.drop(audio.id, on: .section(.favorite, index: nil), in: browser.currentSpace))
        let other = try await openTabAndWait(fixtureURL("/page-a"))
        let tile = try XCTUnwrap(driver.findView(identifier: "aere.favoriteTile.0", in: window) as? FavoriteTileView)
        XCTAssertTrue(tile.muteButton.isHidden, "No speaker before any sound")
        browser.selectTab(id: audio.id)
        try await mute_startPlayback(of: audio)
        browser.selectTab(id: other.id)
        let shown = await waitUntil(timeout: 8) { tile.muteButton.accessibilityValue() as? String == "playing" && !tile.muteButton.isHidden }
        XCTAssertTrue(shown)
        saveSnapshot(of: browser.rootView.sidebar, "favorite-speaker-playing")

        click(tile.muteButton)
        let muted = await waitUntil { audio.state.isAudioMuted && tile.muteButton.accessibilityValue() as? String == "muted" }
        XCTAssertTrue(muted)
        assertPageMuted(audio, "Muted from the tile")
        XCTAssertEqual(tile.accessibilityValue() as? String, "muted", "VoiceOver hears it on the tile")
        XCTAssertEqual(browser.selectedTabID, other.id, "The speaker doesn't select the favorite")
        saveSnapshot(of: browser.rootView.sidebar, "favorite-speaker-muted")

        click(tile.muteButton)
        let unmuted = await waitUntil { !audio.state.isAudioMuted && tile.muteButton.accessibilityValue() as? String == "playing" }
        XCTAssertTrue(unmuted)
        click(tile, at: NSPoint(x: tile.bounds.midX, y: tile.bounds.midY))
        XCTAssertEqual(browser.selectedTabID, audio.id, "The rest of the tile still selects it")
    }

    /// The mini-player and the row's speaker agree: a tab muted from its row shows muted in the mini-player, and the
    /// mini-player's button unmutes it (before, it showed "Mute" on a silent tab and only stacked a DOM mute on it).
    /// A Peek's page is what the View menu's Mute or Unmute Tab acts on while the Peek is open. Many audible tabs.
    private func mute_MiniPlayerPeekAndManyAudibleTabs() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let audio = try await openTabAndWait(fixtureURL("/media/audio"))
        try await play(audio)
        let other = try await openTabAndWait(fixtureURL("/page-a"))
        let bar = try XCTUnwrap(driver.findView(identifier: "aere.mediaControlsBar", in: window))
        let shown = await waitUntil { !bar.isHidden && browser.mediaItemID == audio.id }
        XCTAssertTrue(shown)
        func playerValue() -> String? {
            driver.findView(identifier: "aere.mediaMuteButton", in: window)?.accessibilityValue() as? String
        }
        XCTAssertEqual(playerValue(), "unmuted")

        // Row mute: the mini-player shows it.
        browser.toggleMute(audio.id)
        let playerMuted = await waitUntil { playerValue() == "muted" }
        XCTAssertTrue(playerMuted, "The mini-player shows a row-muted tab as muted")
        // The mini-player's button unmutes it.
        XCTAssertTrue(driver.pressElement(identifier: "aere.mediaMuteButton", in: window))
        let unmuted = await waitUntil { !audio.state.isAudioMuted && playerValue() == "unmuted" }
        XCTAssertTrue(unmuted, "The mini-player unmutes a row-muted tab")
        XCTAssertEqual((mutedBits(audio) ?? 1) & PageAudio.audioMutedBit, 0)
        let domMuted = try await evaluateJavaScript("document.querySelector('audio').muted", in: webView(of: audio)) as? Bool
        XCTAssertEqual(domMuted, false, "And leaves no DOM mute behind")
        // Its own mute still works both ways.
        XCTAssertTrue(driver.pressElement(identifier: "aere.mediaMuteButton", in: window))
        let playerOwnMute = await waitUntil { playerValue() == "muted" }
        XCTAssertTrue(playerOwnMute)
        XCTAssertTrue(driver.pressElement(identifier: "aere.mediaMuteButton", in: window))
        let playerOwnUnmute = await waitUntil { playerValue() == "unmuted" }
        XCTAssertTrue(playerOwnUnmute)

        // Peek: the View menu's Mute or Unmute Tab (no tab given) mutes the Peek's page, not the tab under it.
        browser.selectTab(id: other.id)
        browser.showPeek(fixtureURL("/media/audio"), from: other.id)
        let peek = try XCTUnwrap(browser.peek)
        let peekLoaded = await waitForLoad(of: peek.tab, title: "Audio Fixture")
        XCTAssertTrue(peekLoaded)
        browser.toggleMute()
        XCTAssertTrue(peek.tab.state.isAudioMuted, "The Fold's page is muted")
        XCTAssertFalse(other.state.isAudioMuted, "Not the tab under it")
        browser.expandPeek()
        let expandedID = try XCTUnwrap(browser.selectedTabID)
        let expandedRow = try row(expandedID, in: window)
        let expandedMuted = await waitUntil { expandedRow.muteButton.accessibilityValue() as? String == "muted" }
        XCTAssertTrue(expandedMuted, "Expanded, its row shows the mute")

        // Many audible tabs: every row keeps its title clear of the speaker.
        var players: [BrowserTabHandle] = []
        for _ in 0..<5 {
            let tab = try await openTabAndWait(fixtureURL("/media/audio"))
            try await play(tab)
            players.append(tab)
        }
        for tab in players {
            let playerRow = try row(tab.id, in: window)
            let speaker = await waitUntil(timeout: 8) { !playerRow.muteButton.isHidden }
            XCTAssertTrue(speaker)
            playerRow.layoutSubtreeIfNeeded()
            let title = try XCTUnwrap(playerRow.subviews.first { $0 is NSTextField })
            XCTAssertLessThanOrEqual(title.frame.maxX, playerRow.muteButton.frame.minX + 0.5, "Title clear of the speaker")
            XCTAssertGreaterThan(title.frame.width, 40)
        }
        saveSnapshot(of: browser.rootView.sidebar, "m13a-qa-many-audible")
        XCTAssertFalse(NSApp.isActive)
    }

}

@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

extension MediaE2ETests {
    // MARK: - Closed-tab audio (2026-12-12)

    /// Closing a tab that is making sound silences it at once: the selected tab, a background tab, and a background
    /// video with the media controls up (which go away with it). ⇧⌘T still brings the page back. The page reports
    /// "still playing" to the fixture server every 100 ms, so a closed page that keeps playing (a web view something
    /// still holds) is caught even though no tab shows it any more.
    func testClosingAPlayingTabStopsItsSoundAndReopenStillWorks() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerClosedAudioPages()
        let browser = try browser
        let quiet = try await openTabAndWait(fixtureURL("/page-a"))

        // 1. The selected tab closes while playing.
        let audioURL = fixtureURL("/closed-audio/audio")
        let selected = try await openTabAndWait(audioURL)
        weak var selectedWebView = try webView(of: selected)
        // A real click, as a person starts it: the page becomes the window's first responder (AppKit may then hold
        // on to the web view after it leaves the window).
        try await startBeating(selected, beat: "/closed-audio/beat-audio", realClick: true)
        browser.closeTab(id: selected.id)
        try await assertSilent(beat: "/closed-audio/beat-audio", webView: { selectedWebView }, "Closing the selected tab")

        // ⇧⌘T reopens the page (it loads fresh, silent until played).
        browser.reopenClosedTab()
        await browser.waitForReopens()
        let reopened = try XCTUnwrap(browser.selectedTab, "⇧⌘T reopens the closed tab")
        XCTAssertEqual(reopened.state.url, audioURL)
        let loaded = await waitForLoad(of: reopened, title: "Closed Audio")
        XCTAssertTrue(loaded, "The reopened page loads")
        try await startBeating(reopened, beat: "/closed-audio/beat-audio", realClick: true)
        // Something outside the tab still holds the closed page's web view (as a picture-in-picture presentation, a
        // fading tab-switch ghost or AppKit's responder chain can): it must be silent anyway. Without the fix the page
        // plays on for as long as it is held.
        var held: WKWebView? = try webView(of: reopened)
        browser.closeTab(id: reopened.id)
        try await assertSilent(beat: "/closed-audio/beat-audio", webView: { held }, "Closing a tab whose web view is still held")
        held = nil

        // 2. A background tab closes while playing (from its row, as the sidebar's close button does).
        let background = try await openTabAndWait(audioURL)
        weak var backgroundWebView = try webView(of: background)
        try await startBeating(background, beat: "/closed-audio/beat-audio")
        browser.selectTab(id: quiet.id)
        let stillPlaying = await waitUntil(timeout: 3) {
            self.fixtureServer.requestCount(matchingPath: "/closed-audio/beat-audio") > 0
        }
        XCTAssertTrue(stillPlaying, "A background tab keeps playing until it is closed")
        browser.closeTab(id: background.id)
        try await assertSilent(beat: "/closed-audio/beat-audio", webView: { backgroundWebView }, "Closing a background tab")

        // 3. A background video with the media controls up.
        let video = try await openTabAndWait(fixtureURL("/closed-audio/video"))
        weak var videoWebView = try webView(of: video)
        try await startBeating(video, beat: "/closed-audio/beat-video")
        browser.selectTab(id: quiet.id)
        let controls = await waitUntil(timeout: 8) { browser.mediaItemID == video.id }
        XCTAssertTrue(controls, "The media controls follow the background video")
        browser.closeTab(id: video.id)
        let controlsGone = await waitUntil { browser.mediaItemID != video.id }
        XCTAssertTrue(controlsGone, "The media controls go with the tab")
        try await assertSilent(beat: "/closed-audio/beat-video", webView: { videoWebView }, "Closing a background video")
        XCTAssertFalse(NSApp.isActive)
    }

    private func registerClosedAudioPages() {
        for (path, element, beat) in [
            ("/closed-audio/audio", "<audio id=\"m\" src=\"/media/tone.wav\" loop></audio>", "/closed-audio/beat-audio"),
            ("/closed-audio/video",
             "<video id=\"m\" src=\"/media/sample.mp4\" loop playsinline width=\"320\" height=\"240\"></video>",
             "/closed-audio/beat-video"),
        ] {
            fixtureServer.registerRoute(path) { _ in
                .html("""
                <!doctype html><html><head><meta charset="utf-8"><title>Closed Audio</title></head><body>
                \(element)<button id="play" onclick="document.getElementById('m').play()">Play</button>
                <script>
                  setInterval(function () {
                    if (!document.getElementById('m').paused) fetch('\(beat)?t=' + Date.now(), {cache: 'no-store'});
                  }, 100);
                </script></body></html>
                """)
            }
            fixtureServer.registerRoute(beat) { _ in .html("ok") }
        }
    }

    /// Plays the page's media and waits for its first "still playing" report.
    private func startBeating(_ tab: BrowserTabHandle, beat: String, realClick: Bool = false) async throws {
        let before = fixtureServer.requestCount(matchingPath: beat)
        if realClick {
            let page = try webView(of: tab)
            page.window?.makeFirstResponder(page)
            let clicked = try await clickElement("#play", in: webView(of: tab))
            XCTAssertTrue(clicked, "Play is clicked")
        } else {
            _ = try await evaluateJavaScript("document.getElementById('play').click(); 0", in: webView(of: tab))
        }
        let playing = await waitUntil(timeout: 8) { self.fixtureServer.requestCount(matchingPath: beat) > before }
        XCTAssertTrue(playing, "The fixture plays")
    }

    /// No "still playing" report arrives once the close settles, and WebKit no longer says the old page makes sound.
    /// `webView` reads a weak reference, so this check never keeps the closed page alive itself.
    private func assertSilent(beat: String, webView: () -> WKWebView?, _ message: String) async throws {
        // Reports already on the wire when the tab closed may still land.
        try await Task.sleep(for: .milliseconds(400))
        let settled = fixtureServer.requestCount(matchingPath: beat)
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: beat), settled, "\(message): the page stopped playing")
        if let webView = webView(), webView.responds(to: NSSelectorFromString(PageAudio.playingAudioKey)) {
            XCTAssertNotEqual(webView.value(forKey: PageAudio.playingAudioKey) as? Bool, true,
                              "\(message): WebKit reports no sound from the closed page")
        }
        print("CLOSED-TAB-AUDIO \(message): old web view \(webView() == nil ? "freed" : "still alive after 1.9 s")")
    }
}

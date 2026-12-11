@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (2026-12-11) Google Meet stayed on "Camera is starting": under the default "Stop Media with Sound" WebKit refused
/// the call page's own `play()` calls (no user gesture), so its media never started although the camera ran.
///
/// User story: a site the person let use the camera or microphone is a call and its media plays, both on the next
/// visit and on the page that asked for the first time. A site without a grant keeps the default, and an auto-play
/// answer the person chose for the site still wins.
///
/// A real `getUserMedia` grant would raise the macOS TCC prompt (lesson: TCC can't be pre-authorised for the test
/// host), so the grant is the remembered answer and the first-grant hook is called the way the permission path does.
@MainActor
final class CallAutoplayE2ETests: AereE2ETestCase {
    override func tearDownWithError() throws {
        AereSettings.shared.autoplayDefault = .allow
        try super.tearDownWithError()
    }

    /// A page that keeps calling `play()` on an audible video from a timer (never a user gesture), as a call page
    /// starting its players does, and records the last outcome.
    private func registerPage() {
        let page = """
        <!doctype html><html><head><meta charset="utf-8"><title>CallPlay</title></head><body>
        <video id="audible" src="/media/sample.mp4" loop playsinline width="160" height="120"></video>
        <script>
        window.lastPlay = 'none';
        setInterval(function () {
          var v = document.getElementById('audible');
          if (!v.paused) { window.lastPlay = 'playing'; return; }
          v.play().then(function () { window.lastPlay = 'played'; }, function (e) { window.lastPlay = e.name; });
        }, 250);
        </script></body></html>
        """
        fixtureServer.registerRoute("/sm/call-play") { _ in .html(page) }
    }

    private func isPlaying(_ tab: BrowserTabHandle, within timeout: TimeInterval = 4) async -> Bool {
        await waitUntilAsync(timeout: timeout) {
            let value = try? await self.js("!document.getElementById('audible').paused", in: tab)
            return value as? Bool == true
        }
    }

    private func lastPlay(_ tab: BrowserTabHandle) async throws -> String? {
        try await js("window.lastPlay", in: tab) as? String
    }

    func testASiteAllowedToCaptureMayPlayItsMedia() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPage()
        AereSettings.shared.autoplayDefault = .blockAudio
        XCTAssertTrue(AutoplayApplier.isPrivateAPIAvailable)
        let url = fixtureURL("/sm/call-play")
        let origin = try XCTUnwrap(Workspace.origin(of: url))

        // No grant: the default holds the audible video back.
        let plain = try await openTabAndWait(url)
        let plainPlays = await isPlaying(plain, within: 2)
        XCTAssertFalse(plainPlays, "Without a camera / microphone grant the default applies")
        let refused = try await lastPlay(plain)
        XCTAssertEqual(refused, "NotAllowedError")

        // The first grant on that same page: its policy is raised in place, the page's next play() works.
        let webKitTab = try XCTUnwrap(plain as? WebKitTab)
        try workspace.setPermissionDecision(true, for: .camera, origin: origin, profileID: plain.profile.id)
        XCTAssertTrue(AutoplayApplier.allowPlaybackForCapture(in: webKitTab), "The page's policy was raised")
        XCTAssertEqual(AutoplayApplier.appliedPolicy(of: webKitTab), .allow)
        let afterGrant = await isPlaying(plain)
        XCTAssertTrue(afterGrant, "The call page's own play() works once it may capture (Meet's self-view)")
        XCTAssertFalse(AutoplayApplier.allowPlaybackForCapture(in: webKitTab), "Raised once only")

        // The next visit: the remembered grant allows it from the start.
        let revisit = try await openTabAndWait(url)
        let revisitPlays = await isPlaying(revisit)
        XCTAssertTrue(revisitPlays, "A site with a remembered camera grant plays")
        XCTAssertEqual(AutoplayApplier.appliedPolicy(of: try XCTUnwrap(revisit as? WebKitTab)), .allow)

        // Another origin without a grant keeps the default.
        let other = try await openTabAndWait(fixtureURL("/sm/call-play", secondary: true))
        let otherPlays = await isPlaying(other, within: 2)
        XCTAssertFalse(otherPlays, "Another site keeps the default")

        // The person's own answer for the site wins over the grant.
        let settings = try XCTUnwrap(PrivacySiteSettings.current)
        let site = try XCTUnwrap(PrivacySiteSettings.siteKey(for: url))
        settings.set(.text(AutoplayPolicy.block.rawValue), .autoplay, profileID: plain.profile.id, site: site, isIncognito: false)
        let chosen = try await openTabAndWait(url)
        let chosenPlays = await isPlaying(chosen, within: 2)
        XCTAssertFalse(chosenPlays, "\"Never Auto-Play\" chosen for the site still holds")
        XCTAssertFalse(AutoplayApplier.allowPlaybackForCapture(in: try XCTUnwrap(chosen as? WebKitTab)),
                       "A grant doesn't override the site's own answer")
        settings.set(nil, .autoplay, profileID: plain.profile.id, site: site, isIncognito: false)
        try workspace.setPermissionDecision(nil, for: .camera, origin: origin, profileID: plain.profile.id)
    }
}

@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

extension MediaE2ETests {
    // MARK: - YouTube's glow (docs/features/video-power.md)

    /// User story: a video plays on YouTube's dark page. The glow around it looks as YouTube means it, follows the video, and
    /// is drawn by Aere: no blur for macOS to work out again and again, no frames for YouTube's fade. What YouTube builds
    /// anew or takes away is let go.
    func testTheGlowAroundAVideoLooksTheSameWithoutItsBlur() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let page = Self.glowPage.replacingOccurrences(of: "LOCK", with: fixtureURL("/glow-lock.svg", secondary: true).absoluteString)
        fixtureServer.registerRoute("/glow") { _ in .html(page) }
        fixtureServer.registerRoute("/glow-lock.svg") { _ in
            LocalHTTPFixtureServer.HTTPResponse(contentType: "image/svg+xml", body: Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"1\" height=\"1\"/>".utf8))
        }
        let url = fixtureURL("/glow"), hosts = VideoGlow.hosts
        defer { VideoGlow.hosts = hosts }

        VideoGlow.hosts = []
        let theirs = try await openTabAndWait(url)
        _ = await waitUntil { (try? self.webView(of: theirs).window) != nil }
        let untouched = await glow(of: theirs, "typeof window.__aereGlow") as? String
        XCTAssertEqual(untouched, "undefined", "Other sites don't get the script")
        let locked = try await js("(() => { try { over.getContext('2d').getImageData(0, 0, 1, 1); return false; } catch { return true; } })()", in: theirs) as? Bool
        XCTAssertEqual(locked, true, "YouTube's canvases hold another site's pictures: they can be drawn, not read")
        let original = try await glowColors(in: theirs)
        XCTAssertGreaterThan(original[0].r + original[0].g + original[0].b, 0.4, "The page glows (\(original))")

        VideoGlow.hosts = [try XCTUnwrap(url.host())]
        let ours = try await openTabAndWait(url)
        _ = await waitUntil { (try? self.webView(of: ours).window) != nil }
        let taken = await waitUntilAsync(timeout: 8) { await self.glow(of: ours, "!!(window.__aereGlow && window.__aereGlow.glow)") as? Bool == true }
        XCTAssertTrue(taken, "Aere draws the glow")
        let filter = try await js("getComputedStyle(box).filter + ' ' + document.querySelectorAll('#cinematics canvas').length", in: ours) as? String
        XCTAssertEqual(filter, "none 3", "One canvas instead of the blur")
        let still = await waitUntilAsync(timeout: 5) { (try? await self.js("fade.effect.getTiming().easing", in: ours)) as? String == "steps(1)" }
        XCTAssertTrue(still, "YouTube's own fade asks for no frames")
        try await holdFade(in: ours)
        let halfway = await waitUntilAsync(timeout: 5) {
            await self.glow(of: ours, "window.__aereGlow.glow.fade ? Math.abs(window.__aereGlow.glow.fade.step / window.__aereGlow.glow.fade.steps - 0.5) < 0.03 : false") as? Bool == true
        }
        XCTAssertTrue(halfway, "The fade is held halfway")
        for (point, color) in zip(Self.points, try await glowColors(in: ours)) {
            let real = Self.realGlow(at: point)
            XCTAssertEqual(color.r, real.r, accuracy: 0.02, "\(point) \(color) \(real)")
            XCTAssertEqual(color.g, real.g, accuracy: 0.02, "\(point) \(color) \(real)")
            XCTAssertEqual(color.b, real.b, accuracy: 0.02, "\(point) \(color) \(real)")
        }

        // Another scene comes in with the next fade.
        _ = try await js("holds = false; scenes = [['#0a0', '#0a0']]; fade.play(); 0", in: ours)
        let follows = await waitUntilAsync(timeout: 8) { (try? await self.glowColors(in: ours)).map { $0[0].g > 0.3 && $0[0].r < 0.1 } ?? false }
        XCTAssertTrue(follows, "The glow follows the video")

        // The box is styled anew: YouTube's own shows again, then Aere's with the new blur.
        _ = try await js("window.last = document.querySelector('#cinematics canvas:last-child'); box.style.filter = 'blur(20px)'; 0", in: ours)
        let again = await waitUntilAsync(timeout: 8) {
            (try? await self.js("!last.isConnected && document.querySelectorAll('#cinematics canvas').length === 3", in: ours)) as? Bool == true
        }
        XCTAssertTrue(again, "The new blur is taken over too")
        let radius = await glow(of: ours, "window.__aereGlow.glow && window.__aereGlow.glow.radius") as? Double
        XCTAssertEqual(radius, 20)
        // The glow is switched off.
        _ = try await js("document.getElementById('cinematics').remove(); 0", in: ours)
        let gone = await waitUntilAsync(timeout: 5) { await self.glow(of: ours, "!window.__aereGlow.glow && !window.__aereGlow.failed") as? Bool == true }
        XCTAssertTrue(gone, "Nothing is drawn for a glow that is gone")
    }

    private func glow(of tab: BrowserTabHandle, _ expression: String) async -> Any? {
        await (tab as? WebKitTab)?.evaluateInAereWorld("return " + expression)
    }

    /// The page's fade from its first scene to its second stands still halfway.
    private func holdFade(in tab: BrowserTabHandle) async throws {
        _ = try await js("holds = true; 0", in: tab)
        let held = await waitUntilAsync(timeout: 8) { (try? await self.js("fade.playState", in: tab)) as? String == "paused" }
        XCTAssertTrue(held)
    }

    private struct NoGlow: Error {}

    /// Left of, above and right of the player.
    private static let points = [(x: 170.0, y: 200.0), (x: 280, y: 75), (x: 480, y: 200)]

    /// The page's glow with its fade at step 12 of 25, worked out: a true Gauss blur of 40 px, then the box scaled up over
    /// the ground. Not compared with a picture of YouTube's way: there WebKit's own blur is up to 9 levels of 255 too bright
    /// above the player.
    private static func realGlow(at point: (x: Double, y: Double)) -> (r: Double, g: Double, b: Double) {
        let x = 320 + (point.x - 320) / 1.5, y = 200 + (point.y - 200) / 2
        func share(_ from: Double, _ to: Double, at place: Double) -> Double {
            (erf((to - place) / (40 * 2.0.squareRoot())) - erf((from - place) / (40 * 2.0.squareRoot()))) / 2
        }
        let high = share(100, 300, at: y), left = share(200, 320, at: x) * high, right = share(320, 440, at: x) * high
        func mix(_ before: (Double, Double), _ after: (Double, Double)) -> Double {
            let now = (before.0 + (after.0 - before.0) * 12 / 25, before.1 + (after.1 - before.1) * 12 / 25)
            return (left * now.0 + right * now.1 + (1 - left - right) * 15) / 255
        }
        return (mix((0xd0, 0x30), (0x20, 0xc0)), mix((0x20, 0x60), (0x80, 0xa0)), mix((0x40, 0xd0), (0x30, 0x20)))
    }

    private func glowColors(in tab: BrowserTabHandle) async throws -> [(r: Double, g: Double, b: Double)] {
        guard let size = try? await js("[innerWidth, innerHeight]", in: tab) as? [Double],
              let data = await snapshotImage(of: try webView(of: tab), timeout: 3)?.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: data) else { throw NoGlow() }
        return try Self.points.map { x, y in
            guard let color = driver.srgbColor(in: bitmap, x: Int(x / size[0] * Double(bitmap.pixelsWide)),
                                               y: Int(y / size[1] * Double(bitmap.pixelsHigh))) else { throw NoGlow() }
            return (Double(color.redComponent), Double(color.greenComponent), Double(color.blueComponent))
        }
    }

    /// Built as YouTube's watch page builds it (looked at on 2026-12-27), with a shorter fade.
    nonisolated private static let glowPage = """
    <!doctype html><html><head><meta charset="utf-8"><title>Glow</title><style>body{margin:0;background:#0f0f0f;height:500px}
    #cinematics,#player{position:absolute;left:200px;top:100px;width:240px;height:200px}
    #cinematics>div{display:flex;width:100%;height:100%}#box{position:relative;width:100%;height:100%;filter:blur(40px);transform:scale(1.5,2)}
    #box canvas{position:absolute;width:100%;height:100%}#player{background:#222}</style></head><body>
    <div id="cinematics"><div><div id="box"><canvas width="110" height="75"></canvas><canvas width="110" height="75"></canvas></div></div></div>
    <img id="lock" src="LOCK" hidden>
    <video id="player" src="/media/sample.mp4" muted autoplay loop playsinline></video>
    <script>
    let scenes = [['#d02040', '#3060d0'], ['#208030', '#c0a020']], shown = scenes[0], fade = null, holds = false;
    const box = document.getElementById('box'), [under, over] = box.querySelectorAll('canvas');
    const draw = (canvas, [left, right]) => { const pen = canvas.getContext('2d'); pen.fillStyle = left; pen.fillRect(0, 0, 55, 75); pen.fillStyle = right; pen.fillRect(55, 0, 55, 75); pen.drawImage(document.getElementById('lock'), 0, 0); };
    const next = () => {
      const first = shown === scenes[0];
      draw(under, shown); shown = scenes[(scenes.indexOf(shown) + 1) % scenes.length]; draw(over, shown);
      fade = over.animate([{ opacity: 0 }, { opacity: 1 }], { duration: 700, easing: 'steps(75)' });
      fade.onfinish = next;
      setTimeout(() => { if (holds && first) { fade.pause(); fade.currentTime = 350; } }, 350);
    };
    addEventListener('load', next);
    </script></body></html>
    """
}

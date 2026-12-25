@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// Opt-in real-site checks for per-site auto-play and page looks (`tools/e2e.sh --real-sites`). Read-only: public
/// pages, one load per case, no sign-ins, no consent banners touched. Results are printed as `PRIVACY-REAL` lines
/// for the doc's table; an unreachable site or a bot wall skips.
@MainActor
final class RealSiteMediaDarkE2ETests: AereE2ETestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERE_REAL_SITES"] == "1",
                          "Real-site QA is opt-in: set TEST_RUNNER_AERE_REAL_SITES=1 (loads public websites)")
    }

    override func tearDownWithError() throws {
        AereSettings.shared.autoplayDefault = .allow
        try super.tearDownWithError()
    }

    private func load(_ address: String) async throws -> BrowserTabHandle {
        let url = try XCTUnwrap(URL(string: address))
        let tab = try browser.openTab(url: url)
        let deadline = Date().addingTimeInterval(40)
        var sawLoading = false
        while Date() < deadline {
            if tab.state.isLoading { sawLoading = true }
            if tab.state.navigationFailure != nil || tab.state.isCrashed { break }
            if !tab.state.isLoading, tab.state.url != nil, sawLoading || !tab.state.title.isEmpty { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        if let failure = tab.state.navigationFailure { throw XCTSkip("\(address) unreachable: \(failure.title)") }
        if tab.state.isLoading { throw XCTSkip("\(address) did not finish loading") }
        XCTAssertFalse(tab.state.isCrashed)
        try await Task.sleep(for: .seconds(2))
        return tab
    }

    private func averageLuminance(of tab: BrowserTabHandle) async throws -> Double {
        let snapshot = await snapshotImage(of: try webView(of: tab), timeout: 3)
        let image = try XCTUnwrap(snapshot)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
        return driver.averageRelativeLuminance(of: bitmap)
    }

    /// Printed, and appended to a scratch file the doc's table is read from.
    private func record(_ line: String) {
        print(line)
        let url = URL(fileURLWithPath: "/tmp/aere-privacy-real-site-media-dark.txt")
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile(); handle.write(Data((line + "\n").utf8)); try? handle.close()
        } else {
            try? Data((line + "\n").utf8).write(to: url)
        }
    }

    /// Pages made in one look, turned to the other and back: by WebKit's engine, and by Aere's script (light, older macOS).
    func testRealPagesTurnToTheOtherLook() async throws {
        let adaptive = PageLook.hasAdaptiveDarkMode
        defer { PageLook.hasAdaptiveDarkMode = adaptive }
        let light = ["https://www.rfc-editor.org/rfc/rfc9110.html", "https://news.ycombinator.com/", "https://pypi.org/project/requests/"]
        let dark = ["https://linear.app/", "https://store.steampowered.com/"]
        for (style, addresses, engines) in [("Dark", light, adaptive ? [true, false] : [false]), ("Light", dark, [false])] {
            for engine in engines {
                PageLook.hasAdaptiveDarkMode = engine
                relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", style])
                for address in addresses {
                    AereSettings.shared.websitesMatchLook = false
                    let tab = try await load(address)
                    let before = try await averageLuminance(of: tab)
                    AereSettings.shared.websitesMatchLook = true
                    try await Task.sleep(for: .seconds(2))
                    let after = try await averageLuminance(of: tab)
                    record("PRIVACY-REAL look \(address) \(engine ? "WebKit" : "script") luminance \(String(format: "%.2f", before)) -> \(String(format: "%.2f", after))")
                    if style == "Dark" { XCTAssertLessThan(after, 0.45, address) } else { XCTAssertGreaterThan(after, 0.55, address) }
                }
            }
        }
    }

    /// What WebKit does with a real video page under each policy (recorded, never required to autoplay).
    func testAutoplayOnARealVideoPage() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let address = "https://interactive-examples.mdn.mozilla.net/media/cc0-videos/flower.mp4"
        for policy in [AutoplayPolicy.allow, .blockAudio, .block] {
            AereSettings.shared.autoplayDefault = policy
            let tab = try await load(address)
            let state = try await js("(() => { const v = document.querySelector('video'); return v ? [v.paused, v.muted, v.currentTime] : null; })()", in: tab) as? [Any]
            record("PRIVACY-REAL autoplay \(policy) \(address) video[paused,muted,time]=\(String(describing: state))")
        }
    }
}

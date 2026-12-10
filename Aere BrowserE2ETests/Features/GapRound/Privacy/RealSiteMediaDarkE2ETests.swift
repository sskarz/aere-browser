@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// Opt-in real-site checks for per-site auto-play and forced dark (`tools/e2e.sh --real-sites`). Read-only: public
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

    private func darkMode(of tab: BrowserTabHandle) async -> String {
        ((try? await (tab as? WebKitTab)?.evaluateInAereWorld("return window.__aereDark ? window.__aereDark.mode : 'none'")) as? String) ?? "?"
    }

    /// A plain documentation page without a dark scheme, and Wikipedia (which has one only for signed-in skins).
    func testForcedDarkOnRealPages() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        for address in ["https://www.rfc-editor.org/rfc/rfc9110.html", "https://en.wikipedia.org/wiki/WebKit"] {
            let tab = try await load(address)
            let before = try await averageLuminance(of: tab)
            XCTAssertTrue(ForceDark.toggle(in: try browser))
            let settled = await waitUntilAsync(timeout: 8) { let m = await self.darkMode(of: tab); return m != "pending" && m != "off" }
            XCTAssertTrue(settled, "\(address) switched to a dark mode")
            try await Task.sleep(for: .seconds(1))
            let mode = await darkMode(of: tab)
            let after = try await averageLuminance(of: tab)
            XCTAssertLessThan(after, 0.45, "\(address): the page is dark (\(before) → \(after))")
            // Pictures are not inverted: in filter mode every image carries the undo filter.
            let imgFilter = try await js("(() => { const i = document.querySelector('img'); return i ? getComputedStyle(i).filter : 'no-img'; })()", in: tab) as? String
            if mode == "filter", let imgFilter, imgFilter != "no-img" {
                XCTAssertTrue(imgFilter.contains("invert"), "\(address): images keep their colours (\(imgFilter))")
            }
            record("PRIVACY-REAL dark \(address) mode=\(mode) luminance \(String(format: "%.2f", before)) -> \(String(format: "%.2f", after)) imgFilter=\(imgFilter ?? "nil")")
            XCTAssertTrue(ForceDark.toggle(in: try browser), "switched off again")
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

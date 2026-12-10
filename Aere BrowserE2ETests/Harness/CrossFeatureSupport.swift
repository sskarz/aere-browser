@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// Helpers shared by the M7 cross-feature and scenario suites.
extension AereE2ETestCase {
    var webContentServices: WebContentServices {
        get throws { try XCTUnwrap(AereAppController.shared.contentServices) }
    }

    /// Waits for the content-blocker rule lists to compile.
    func waitForContentBlocker() async throws {
        let services = try webContentServices
        let ready = await waitUntil(timeout: 10) { services.isBlockingReady }
        XCTAssertTrue(ready, "Rule lists compile")
    }

    /// `/ad-tracker-page`'s report: which scripts ran ("first,custom" when blocked) and the ad slot's display.
    func adReport(_ tab: BrowserTabHandle, after token: String? = nil) async throws -> (String?, String?) {
        let done = await waitUntilAsync(timeout: 10) {
            guard tab.state.title == "Ad Tracker Page Done", !tab.state.isLoading else { return false }
            guard let token else { return true }
            return (try? await self.loadToken(of: tab)) != token
        }
        XCTAssertTrue(done, "The ad page reports")
        return (try await text("#block-report", in: tab), try await text("#cosmetic-check", in: tab))
    }

    func reloadPageAndWait(_ tab: BrowserTabHandle) async throws {
        let token = try await loadToken(of: tab)
        tab.reload()
        let reloaded = await waitUntilAsync(timeout: 10) {
            guard !tab.state.isLoading, let now = try? await self.loadToken(of: tab) else { return false }
            return now != token
        }
        XCTAssertTrue(reloaded, "The page reloads")
    }

    /// Runs `script` in the page world and returns its value (plain values only; no autoclosure awaits).
    func js(_ script: String, in tab: BrowserTabHandle) async throws -> Any? {
        try await driver.evaluateJavaScript(script, in: webView(of: tab))
    }

    func jsString(_ script: String, in tab: BrowserTabHandle) async throws -> String? {
        try await js(script, in: tab) as? String
    }

    /// Clicks a media fixture button and waits until the tab reports playback.
    func startMediaPlayback(of tab: BrowserTabHandle, button: String = "#play-audio") async throws {
        _ = try await js("document.querySelector('\(button)').click(); 0", in: tab)
        let playing = await waitUntil(timeout: 8) { tab.state.media?.isPlaying == true }
        XCTAssertTrue(playing, "The page plays")
    }

    /// Opens `/extension-target` and waits for it.
    func openExtensionTarget(in browser: BrowserWindowController) async throws -> BrowserTabHandle {
        let tab = browser.openTab(url: fixtureURL("/extension-target"))
        let loaded = await waitForLoad(of: tab, title: "Extension Target")
        XCTAssertTrue(loaded)
        return tab
    }

    /// Whether the test extension's content script marked the page (`data-<key>`), waiting briefly for "yes".
    func extensionMarker(_ key: String, in tab: BrowserTabHandle, expectInjected: Bool) async -> Bool {
        let script = "document.documentElement.dataset.\(key) || 'absent'"
        let matched = await waitUntilAsync(timeout: expectInjected ? 5 : 1) {
            ((try? await self.jsString(script, in: tab)) ?? nil) == "yes"
        }
        return matched
    }

    /// A profile + Space pair ("Work") next to the default one.
    func makeWorkSpace(in browser: BrowserWindowController, profileName: String = "Work",
                       spaceName: String = "Work") throws -> (Profile, Space) {
        let profile = try browser.workspace.createProfile(name: profileName)
        let space = try browser.workspace.createSpace(name: spaceName, theme: .blue, profileID: profile.id)
        return (profile, space)
    }
}

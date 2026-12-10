@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Apps 2026-12-10, opt-in) "Add to Dock…" on real sites: reads the manifests of a few public sites and prints one
/// `WEBAPP-REAL` line per site (name, start_url, scope, icon source and size, notes); then makes one app, opens its
/// window and removes it again. Read-only: one load per site, no sign-ins, cookie banners never touched, the session's
/// throwaway data stores; the launcher goes to the test storage, never ~/Applications, and is never launched.
///
/// Run: `tools/e2e.sh --slot 2 --real-sites -only-testing:"Aere BrowserE2ETests/WebAppsRealSitesE2ETests"`.
@MainActor
final class WebAppsRealSitesE2ETests: AereE2ETestCase {
    static let sites = ["https://github.com/", "https://web.dev/", "https://x.com/", "https://squoosh.app/", "https://excalidraw.com/"]

    override func setUpWithError() throws {
        guard ProcessInfo.processInfo.environment["AERE_REAL_SITES"] == "1" else {
            throw XCTSkip("Real-site test: run with tools/e2e.sh --real-sites")
        }
        try super.setUpWithError()
    }

    override func tearDownWithError() throws {
        WebAppCenter.resetForTests()
        // Real sites register service workers: the Networking process keeps the session's data store "in use" past
        // teardown unless it is restarted first (the store is then removed at once instead of by the next class).
        Self.restartNetworkProcess()
        try super.tearDownWithError()
    }

    func testRealManifestsAndOneRealAppWindow() async throws {
        relaunchSession(storageID: nil)
        let browser = try browser
        let center = WebAppCenter.shared
        let profileID = browser.currentSpace.profileID
        var drafts: [String: WebAppDraft] = [:]
        for site in Self.sites {
            let url = try XCTUnwrap(URL(string: site))
            let tab = browser.openTab(url: url)
            let loaded = await waitUntil(timeout: 30) { !tab.state.isLoading && tab.state.url != nil && !tab.state.title.isEmpty }
            guard loaded else {
                print("WEBAPP-REAL site=\(site) skipped=did-not-load")
                continue
            }
            guard let draft = await center.discover(tab: tab, profileID: profileID) else {
                print("WEBAPP-REAL site=\(site) skipped=no-draft")
                continue
            }
            drafts[site] = draft
            print("WEBAPP-REAL site=\(site) name=\"\(draft.name)\" start=\(draft.startURL.absoluteString) scope=\(draft.scope.absoluteString) "
                  + "theme=\(draft.themeColor ?? "-") icon=\(draft.iconSource.rawValue) iconPixels=\(draft.iconSourcePixels.map(String.init) ?? "-") "
                  + "manifest=\(draft.manifestURL != nil) notes=\(draft.notes.joined(separator: ","))")
            XCTAssertEqual(draft.startURL.host(percentEncoded: false), url.host(percentEncoded: false), "Same origin start for \(site)")
            XCTAssertTrue(WebAppManifestParser.isWithin(draft.startURL, scope: draft.scope), "start in scope for \(site)")
            XCTAssertNotNil(draft.iconPNG)
        }
        XCTAssertGreaterThanOrEqual(drafts.count, 3, "Most sites loaded and were read")

        // One app made and opened for real (Squoosh needs no sign-in; else the first site read).
        let chosen = try XCTUnwrap(drafts["https://squoosh.app/"] ?? drafts.values.first)
        let app = try XCTUnwrap(center.create(from: chosen, name: chosen.name))
        let controller = try XCTUnwrap(center.window(of: app.id))
        let loaded = await waitUntil(timeout: 30) { !controller.tab.state.isLoading && controller.tab.state.url != nil }
        XCTAssertTrue(loaded)
        await center.waitUntilIdle()
        let launcher = try XCTUnwrap(center.app(app.id)?.launcherPath)
        XCTAssertTrue(launcher.hasPrefix(AereAppController.shared.launchOptions.isolatedStorageRoot.path), "Test storage only")
        print("WEBAPP-REAL app=\"\(app.name)\" window=\(controller.tab.state.url?.absoluteString ?? "-") strip=\(controller.titleStrip.accessibilityValue() as? String ?? "-") launcher=\(URL(fileURLWithPath: launcher).lastPathComponent)")
        if let window = controller.window { saveSnapshot(window: window, "webapps-real-window") }
        center.remove(app.id)
        await center.waitUntilIdle()
        XCTAssertFalse(FileManager.default.fileExists(atPath: launcher))
    }
}

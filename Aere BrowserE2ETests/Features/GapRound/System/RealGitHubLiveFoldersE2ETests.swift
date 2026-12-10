@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (2026-12-10 system round) The GitHub Live Folder against the REAL API. **Opt-in, read-only, no token, no account.**
///
///     tools/e2e.sh --slot 3 --real-sites -only-testing:"Aere BrowserE2ETests/RealGitHubLiveFoldersE2ETests"
///
/// Without `AERE_REAL_SITES=1` the test skips. One folder for a busy public repository (`apple/swift`) typed into the real
/// New Live Folder card, one request (25 rows come in one page), then one conditional refresh (a 304 or a changed list):
/// two requests in all, far under the 60 / hour unauthenticated limit. A rate limit answer is a skip with a reason.
/// Only counts are printed (`REAL-GITHUB …`).
@MainActor
final class RealGitHubLiveFoldersE2ETests: AereE2ETestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERE_REAL_SITES"] == "1",
                          "Real-site tests are opt-in: run tools/e2e.sh --real-sites")
        GitHubAPI.setBaseForTests(nil)
        GitHubTokens.store = InMemoryGitHubTokenStore()
    }

    func testAPublicRepositoryFillsAFolderWithoutAToken() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        XCTAssertTrue(GitHubAPI.isReal)
        let browser = try browser, workspace = try workspace
        try runCommand("new live folder", in: browser)
        let shown = await waitUntil { self.driver.findView(identifier: "aere.liveFolderCard", in: window) != nil }
        XCTAssertTrue(shown)
        let field = try textField("aere.liveFolderURLField", in: window)
        _ = await waitUntil { field.currentEditor() != nil }
        driver.typeKeys("https://github.com/apple/swift", in: window)
        driver.pressReturn(in: window)
        let model: LiveFolderModel = workspace.liveFolders
        let finished = await waitUntil(timeout: 30) { model.completedRefreshes > 0 && !model.folders.values.contains { $0.isRefreshing } }
        XCTAssertTrue(finished, "The first fetch finished")
        let folderID = try liveFolderID()
        let error = model.status(for: folderID)?.lastError
        if let error, error.contains("rate limit") || error.contains("couldn't be reached") || error.contains("no network") {
            print("REAL-GITHUB skipped: \(error)")
            throw XCTSkip("GitHub unavailable: \(error)")
        }
        XCTAssertNil(error)
        let rows = try liveRows(folderID)
        print("REAL-GITHUB apple/swift rows=\(rows.count) requests=\(model.githubRequestsStarted)")
        XCTAssertGreaterThan(rows.count, 0)
        XCTAssertLessThanOrEqual(rows.count, 25)
        XCTAssertTrue(rows.allSatisfy { $0.title.hasPrefix("#") && $0.url?.host() == "github.com" && $0.url?.path.contains("/pull/") == true })
        XCTAssertEqual(model.unreadCount(in: folderID), rows.count)
        XCTAssertEqual(try XCTUnwrap(workspace.items[folderID]).title, "apple/swift pull requests")
        XCTAssertEqual(model.githubRequestsStarted, 1)

        // One conditional refresh: the stored ETag makes it a 304 (free for the rate limit) unless the list just changed.
        let done = model.completedRefreshes
        model.refresh(folderID)
        let again = await waitUntil(timeout: 30) { model.completedRefreshes > done && !model.folders.values.contains { $0.isRefreshing } }
        XCTAssertTrue(again)
        if model.status(for: folderID)?.lastError == nil {
            XCTAssertGreaterThan(try liveRows(folderID).count, 0)
        } else {
            print("REAL-GITHUB second refresh: \(model.status(for: folderID)?.lastError ?? "")")
        }
        print("REAL-GITHUB requests=\(model.githubRequestsStarted)")
    }
}

@testable import Aere_Browser
import AppKit
import Foundation
import os
import XCTest

/// A stand-in for GitHub's REST API on the loopback fixture server: `/gh/repos/acme/widgets/pulls` and `/gh/search/issues`.
nonisolated final class GitHubFixtureAPI: @unchecked Sendable {
    struct State {
        var prs: [[String: Any]] = []
        var version = 1
        /// Overrides every answer (status, headers, body); nil = the normal answer.
        var forced: (status: Int, headers: [String: String], body: Data)?
        /// Ignore `per_page` and answer this many per page, with a `Link: rel="next"` while more remain.
        var pageSize: Int?
        var nextLinkOverride: String?
        var honoursETag = true
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    let base: String

    init(base: String) { self.base = base }

    func update(_ change: (inout State) -> Void) { lock.withLock { change(&$0) } }

    static func pr(_ number: Int, _ title: String, draft: Bool = false) -> [String: Any] {
        let created = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: 1_800_000_000 + Double(number) * 60))
        return ["number": number, "title": title, "state": "open", "draft": draft, "created_at": created,
                "html_url": "https://github.com/acme/widgets/pull/\(number)", "user": ["login": "someone"]]
    }

    /// `count` pull requests; the highest number is the newest.
    static func prs(_ count: Int) -> [[String: Any]] { (1...count).map { pr($0, "Change \($0)") } }

    func respond(_ request: LocalHTTPFixtureServer.RecordedRequest, search: Bool = false) -> LocalHTTPFixtureServer.HTTPResponse {
        let state = lock.withLock { $0 }
        if let forced = state.forced {
            return .init(statusCode: forced.status, statusText: "Forced", contentType: "application/json", headers: forced.headers,
                         body: forced.body)
        }
        let etag = "\"gh\(state.version)\""
        if state.honoursETag, request.headers["if-none-match"] == etag {
            return .init(statusCode: 304, statusText: "Not Modified", contentType: "application/json", headers: ["ETag": etag], body: Data())
        }
        var items = state.prs.sorted { ($0["number"] as? Int ?? 0) > ($1["number"] as? Int ?? 0) }
        let query = URLComponents(string: "?" + request.query)?.queryItems ?? []
        let page = query.first { $0.name == "page" }?.value.flatMap(Int.init) ?? 1
        let perPage = state.pageSize ?? min(100, query.first { $0.name == "per_page" }?.value.flatMap(Int.init) ?? 30)
        let start = (page - 1) * perPage
        let slice = start < items.count ? Array(items[start..<min(items.count, start + perPage)]) : []
        items = slice
        var headers = ["ETag": etag]
        if let link = state.nextLinkOverride {
            headers["Link"] = "<\(link)>; rel=\"next\""
        } else if state.pageSize != nil, start + perPage < state.prs.count {
            headers["Link"] = "<\(base)\(request.path)?page=\(page + 1)>; rel=\"next\", <\(base)\(request.path)?page=9>; rel=\"last\""
        }
        let object: Any = search ? ["total_count": state.prs.count, "items": items] : items
        let body = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        return .init(contentType: "application/json; charset=utf-8", headers: headers, body: body)
    }
}

/// (2026-12-10 system round, GitHub pull requests in Live Folders) Fixture API only; the real API has its own opt-in class.
@MainActor
final class GitHubLiveFoldersE2ETests: AereE2ETestCase {
    var api: GitHubFixtureAPI!

    override func setUpWithError() throws {
        try super.setUpWithError()
        GitHubTokens.store = InMemoryGitHubTokenStore()
    }

    override func tearDownWithError() throws {
        GitHubAPI.setBaseForTests(nil)
        GitHubPullFetcher.minimumBackoff = 30
        GitHubTokens.store = InMemoryGitHubTokenStore()
        try super.tearDownWithError()
    }

    /// Points the app at the fixture API (after a relaunch) and registers both routes.
    private func startAPI(_ prs: [[String: Any]] = GitHubFixtureAPI.prs(30)) {
        let api = GitHubFixtureAPI(base: fixtureServer.primaryBaseURL.absoluteString)
        api.update { $0.prs = prs }
        fixtureServer.registerRoute("/gh/repos/acme/widgets/pulls") { api.respond($0) }
        fixtureServer.registerRoute("/gh/search/issues") { api.respond($0, search: true) }
        fixtureServer.clearRequests()
        GitHubAPI.setBaseForTests(fixtureURL("/gh"))
        self.api = api
    }

    private func apiRequests(_ path: String = "/gh/repos/acme/widgets/pulls") -> [LocalHTTPFixtureServer.RecordedRequest] {
        fixtureServer.recordedRequests.filter { $0.path == path }
    }

    private func openCardAndType(_ text: String, in window: NSWindow, browser: BrowserWindowController) async throws -> LiveFolderCard {
        try runCommand("new live folder", in: browser)
        let shown = await waitUntil { self.driver.findView(identifier: "aere.liveFolderCard", in: window) != nil }
        XCTAssertTrue(shown, "The New Feed Folder card opens from the Command Bar")
        let card = try XCTUnwrap(driver.findView(identifier: "aere.liveFolderCard", in: window) as? LiveFolderCard)
        let field = try textField("aere.liveFolderURLField", in: window)
        let focused = await waitUntil { field.currentEditor() != nil }
        XCTAssertTrue(focused)
        driver.typeKeys(text, in: window)
        return card
    }

    private func waitForFolderRefresh(_ model: LiveFolderModel, after count: Int = 0) async -> Bool {
        await waitUntil(timeout: 10) { model.completedRefreshes > count && !model.folders.values.contains { $0.isRefreshing } }
    }

    /// Waits for a fetch past `count` to land and asserts it did (an `await` can't sit inside an XCTAssert autoclosure, #55).
    private func expectRefresh(_ model: LiveFolderModel, after count: Int = 0, _ name: String = "") async {
        let landed = await waitForFolderRefresh(model, after: count)
        XCTAssertTrue(landed, "The fetch finished \(name)")
    }

    // MARK: User story 1: typing a repository into the card

    /// User story: "I follow acme/widgets. I open New Live Folder, paste github.com/acme/widgets/pulls. The card notices
    /// it is a repository and offers which pull requests I want (and an optional token). I press Return and a folder
    /// named after the repository fills with '#30 Change 30'… newest first, each with an unread dot. I open one and
    /// its dot goes. I quit and reopen: the folder is still there and still knows it is GitHub."
    func testTypingARepositoryMakesAFolderOfPullRequestsThatSurvivesRelaunch() async throws {
        let storageID = UUID()
        let window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        startAPI()
        let browser = try browser, workspace = try workspace

        let card = try await openCardAndType("https://github.com/acme/widgets/pulls", in: window, browser: browser)
        XCTAssertTrue(card.isGitHubMode)
        window.layoutIfNeeded()
        XCTAssertFalse(card.stateButton.isHidden, "The state chooser appears for a repository")
        XCTAssertFalse(card.tokenBox.isHidden)
        XCTAssertTrue(card.bounds.contains(card.tokenHint.frame), "The token hint stays inside the card")
        XCTAssertEqual(pickerItems("aere.liveFolderGitHubState", in: window),
                       ["aere.liveFolderGitHubState.open", "aere.liveFolderGitHubState.review-requested",
                        "aere.liveFolderGitHubState.assigned"])
        saveSnapshot(window: window, "github-live-folder-card-light")
        driver.pressReturn(in: window)

        await expectRefresh(workspace.liveFolders)
        XCTAssertNil(driver.findView(identifier: "aere.liveFolderCard", in: window), "The card closed")
        let folderID = try liveFolderID()
        XCTAssertEqual(try XCTUnwrap(workspace.items[folderID]).title, "acme/widgets pull requests")
        XCTAssertEqual(workspace.liveFolders.githubSource(of: folderID)?.slug, "acme/widgets")
        let rows = try liveRows(folderID)
        XCTAssertEqual(rows.count, 25, "At most 25 rows")
        XCTAssertEqual(rows.map(\.title).prefix(3), ["#30 Change 30", "#29 Change 29", "#28 Change 28"], "Newest first")
        XCTAssertEqual(rows.first?.url?.absoluteString, "https://github.com/acme/widgets/pull/30")
        XCTAssertEqual(workspace.liveFolders.unreadCount(in: folderID), 25)
        window.layoutIfNeeded()
        XCTAssertEqual(browser.rootView.sidebar.pinnedRows.compactMap { $0 as? FolderRowView }.first?.live?.unread, 25)

        // The request: generic user agent, the API's media type, no cookies, no credentials, no validators the first time.
        let request = try XCTUnwrap(apiRequests().first)
        XCTAssertEqual(request.headers["user-agent"], "Aere-Browser")
        XCTAssertEqual(request.headers["accept"], "application/vnd.github+json")
        XCTAssertNil(request.headers["cookie"])
        XCTAssertNil(request.headers["authorization"])
        XCTAssertNil(request.headers["if-none-match"])
        XCTAssertTrue(request.query.contains("state=open") && request.query.contains("per_page=25"), request.query)
        XCTAssertEqual(apiRequests().count, 1, "25 rows came in one request: no page 2")

        // Opening a pull request row clears only its dot.
        browser.selectTab(id: rows[0].id)
        XCTAssertFalse(workspace.liveFolders.isUnread(rows[0].id))
        XCTAssertEqual(workspace.liveFolders.unreadCount(in: folderID), 24)

        // The stored address holds the source and nothing else.
        let stored = await (try XCTUnwrap(workspace.store)).storedLiveFolders()
        XCTAssertEqual(stored.folders.first?.feedURL, "aere-github:acme/widgets?state=open")
        XCTAssertEqual(stored.folders.first?.etag, "\"gh1\"", "The ETag is stored with the folder")

        // Relaunch with the same storage: the folder, its rows and its read state come back; it is still a GitHub folder.
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        startAPI()
        let again = try self.workspace  // (the local `workspace` above is the first session's)
        let restoredID = try liveFolderID()
        XCTAssertEqual(again.liveFolders.githubSource(of: restoredID)?.state, .open)
        XCTAssertEqual(try liveRows(restoredID).count, 25)
        XCTAssertEqual(again.liveFolders.unreadCount(in: restoredID), 24, "Read state survived")
        again.liveFolders.refresh(restoredID)
        await expectRefresh(again.liveFolders)
        XCTAssertEqual(apiRequests().last?.headers["if-none-match"], "\"gh1\"", "A refresh after relaunch is conditional: the ETag was stored")
        XCTAssertEqual(try liveRows(restoredID).count, 25, "A 304 keeps the rows")
    }

    // MARK: User story 2: refreshing

    /// User story: "Later I refresh. Nothing changed: GitHub says 304 and my rows stay. Then someone opens #31 and
    /// closes #5 and #6; I had opened #6 earlier. The new one appears with a dot, #5 disappears, #6 stays (I read it)."
    func testRefreshIsConditionalNewPullRequestsAppearClosedOnesLeaveReadOnesStay() async throws {
        _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        startAPI(GitHubFixtureAPI.prs(30))
        let browser = try browser, workspace = try workspace
        let source = try XCTUnwrap(GitHubSource(typed: "acme/widgets"))
        let folder = try XCTUnwrap(workspace.liveFolders.createGitHub(source, in: browser.currentSpace))
        await expectRefresh(workspace.liveFolders)
        // 30 PRs, newest 25 shown: #30…#6. Read #6.
        let sixth = try XCTUnwrap(try liveRows(folder.id).last)
        XCTAssertEqual(sixth.title, "#6 Change 6")
        browser.selectTab(id: sixth.id)

        // 304.
        var done = workspace.liveFolders.completedRefreshes
        workspace.liveFolders.refresh(folder.id)
        await expectRefresh(workspace.liveFolders, after: done)
        XCTAssertEqual(apiRequests().last?.headers["if-none-match"], "\"gh1\"")
        XCTAssertEqual(try liveRows(folder.id).count, 25)
        XCTAssertNil(workspace.liveFolders.status(for: folder.id)?.lastError)

        // Changes: #31 opens, #5/#6 close (the server lists the open ones only).
        api.update {
            $0.prs = GitHubFixtureAPI.prs(30).filter { ($0["number"] as? Int ?? 0) > 6 } + [GitHubFixtureAPI.pr(31, "Brand new")]
            $0.version += 1
        }
        done = workspace.liveFolders.completedRefreshes
        workspace.liveFolders.refresh(folder.id)
        await expectRefresh(workspace.liveFolders, after: done)
        let titles = try liveRows(folder.id).map(\.title)
        XCTAssertEqual(titles.first, "#31 Brand new")
        XCTAssertTrue(titles.contains("#6 Change 6"), "A pull request I opened stays after it left the list")
        XCTAssertFalse(titles.contains("#5 Change 5"))
        XCTAssertTrue(workspace.liveFolders.isUnread(try XCTUnwrap(try liveRows(folder.id).first).id))
        XCTAssertFalse(workspace.liveFolders.isUnread(sixth.id))
    }

    // MARK: User story 3: token, state, profiles

    /// User story: "I want the PRs waiting for my review. I choose 'Review requested from me' and press Create without a
    /// token: the card tells me it needs one. I paste a token; the folder is created and the search request carries it
    /// (to the API only). The token is in the profile's keychain slot, not in my folder's address. A folder in my
    /// Work profile does not send my Personal token."
    func testReviewRequestedNeedsATokenKeepsItPerProfileAndOutOfTheStore() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        startAPI()
        let browser = try browser, workspace = try workspace
        let personalProfile = browser.currentSpace.profileID

        let card = try await openCardAndType("acme/widgets", in: window, browser: browser)
        try choose("aere.liveFolderGitHubState.review-requested", inPicker: "aere.liveFolderGitHubState", in: window)
        XCTAssertEqual(card.githubState, .reviewRequested)
        XCTAssertTrue(card.stateButton.title.hasPrefix("Review requested"))
        press("aere.liveFolderCreateButton", in: window)
        XCTAssertFalse(card.errorLabel.isHidden, "No token: the card says so")
        XCTAssertTrue(card.errorLabel.stringValue.contains("needs a token"), card.errorLabel.stringValue)
        XCTAssertTrue(workspace.liveFolders.folders.isEmpty)
        XCTAssertTrue(apiRequests("/gh/search/issues").isEmpty, "Nothing is sent without a token")

        let tokenField = card.tokenBox.field
        window.makeFirstResponder(tokenField)
        driver.typeKeys("github_pat_TESTTOKEN", in: window)
        XCTAssertEqual(tokenField.stringValue, "github_pat_TESTTOKEN")
        XCTAssertTrue(tokenField.cell is NSSecureTextFieldCell, "The token is typed hidden")
        press("aere.liveFolderCreateButton", in: window)
        await expectRefresh(workspace.liveFolders)
        let folderID = try liveFolderID()
        XCTAssertEqual(workspace.liveFolders.githubSource(of: folderID)?.state, .reviewRequested)
        XCTAssertEqual(try liveRows(folderID).count, 25)

        let request = try XCTUnwrap(apiRequests("/gh/search/issues").first)
        XCTAssertEqual(request.headers["authorization"], "Bearer github_pat_TESTTOKEN")
        let q = try XCTUnwrap(URLComponents(string: "?" + request.query)?.queryItems?.first { $0.name == "q" }?.value)
        XCTAssertEqual(q, "is:pr is:open review-requested:@me repo:acme/widgets")
        XCTAssertEqual(GitHubTokens.store.token(for: personalProfile), "github_pat_TESTTOKEN")
        let stored = await (try XCTUnwrap(workspace.store)).storedLiveFolders()
        XCTAssertFalse(stored.folders.contains { $0.feedURL.contains("TESTTOKEN") || ($0.lastError ?? "").contains("TESTTOKEN") })
        let tooltip = workspace.liveFolders.status(for: folderID)?.summary ?? ""
        XCTAssertFalse(tooltip.contains("TESTTOKEN"))

        // A folder in another profile has no token of its own: its request carries no Authorization header.
        let (workProfile, workSpace) = try makeWorkSpace(in: browser)
        XCTAssertNotEqual(workProfile.id, personalProfile)
        XCTAssertNil(GitHubTokens.store.token(for: workProfile.id))
        fixtureServer.clearRequests()
        let open = try XCTUnwrap(workspace.liveFolders.createGitHub(try XCTUnwrap(GitHubSource(typed: "acme/widgets")), in: workSpace))
        await expectRefresh(workspace.liveFolders, after: 1)
        XCTAssertNil(apiRequests().first?.headers["authorization"], "Another profile never sees this profile's token")
        XCTAssertNotNil(workspace.liveFolders.githubSource(of: open.id))

        // A state that needs a token, with none saved for the profile: the folder says so, with no request.
        fixtureServer.clearRequests()
        let needy = try XCTUnwrap(workspace.liveFolders.createGitHub(
            try XCTUnwrap(GitHubSource(owner: "acme", repo: "widgets", state: .assigned)), in: workSpace))
        await expectRefresh(workspace.liveFolders, after: 2)
        XCTAssertTrue(workspace.liveFolders.status(for: needy.id)?.lastError?.contains("needs a GitHub token") == true)
        XCTAssertTrue(apiRequests("/gh/search/issues").isEmpty)
    }

    /// (Managing things) Edit Feed…: the same folder for another repository. It says that a token is saved, never which, and
    /// Remove Token… takes it away.
    func testEditFeedAndRemoveToken() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        startAPI(GitHubFixtureAPI.prs(3))
        let browser = try browser, workspace = try workspace
        let profileID = browser.currentSpace.profileID
        let folder = try XCTUnwrap(workspace.liveFolders.createGitHub(try XCTUnwrap(GitHubSource(typed: "acme/widgets")), token: "github_pat_TESTTOKEN",
                                                                      in: browser.currentSpace))
        await expectRefresh(workspace.liveFolders)
        try workspace.renameFolder(folder.id, to: "Mine")

        try chooseMenuItem("aere.menu.liveFolderEdit", for: .item(folder.id), in: browser)
        let card = try XCTUnwrap(driver.findView(identifier: "aere.liveFolderCard", in: window) as? LiveFolderCard)
        window.layoutIfNeeded()
        XCTAssertFalse(card.removeTokenButton.isHidden)
        XCTAssertTrue(card.bounds.contains(card.removeTokenButton.frame))
        saveSnapshot(window: window, "feed-folder-edit-token")
        func texts(_ view: NSView) -> [String] {
            [(view as? NSTextField)?.stringValue, view.accessibilityLabel(), view.accessibilityValue() as? String, view.toolTip].compactMap(\.self)
                + view.subviews.flatMap(texts)
        }
        XCTAssertFalse(texts(card).contains { $0.contains("TESTTOKEN") }, "The token itself is never shown")

        press("aere.liveFolderRemoveToken", in: window)
        XCTAssertNotNil(GitHubTokens.store.token(for: profileID), "It asks first: Aere can't bring it back")
        try XCTUnwrap(ItemDeleteConfirm.last).confirm()
        XCTAssertNil(GitHubTokens.store.token(for: profileID))
        window.layoutIfNeeded()
        XCTAssertTrue(card.removeTokenButton.isHidden)

        // Another repository: the same folder under its own name.
        fixtureServer.registerRoute("/gh/repos/acme/other/pulls") { [api] in api!.respond($0) }
        let before = workspace.liveFolders.completedRefreshes
        let field = try textField("aere.liveFolderURLField", in: window)
        window.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        driver.typeKeys("acme/other", in: window)
        press("aere.liveFolderCreateButton", in: window)
        XCTAssertNil(driver.findView(identifier: "aere.liveFolderCard", in: window), "Saved")
        await expectRefresh(workspace.liveFolders, after: before)
        XCTAssertEqual(workspace.liveFolders.folders.count, 1)
        XCTAssertEqual(workspace.liveFolders.githubSource(of: folder.id)?.slug, "acme/other")
        XCTAssertEqual(workspace.items[folder.id]?.title, "Mine")
        XCTAssertNil(apiRequests("/gh/repos/acme/other/pulls").last?.headers["authorization"], "Without the token")
    }

    // MARK: User story 4: GitHub says no

    /// User story: "GitHub starts refusing me (the free limit is 60 requests an hour). The folder says when Aere will try
    /// again, and pressing Refresh over and over sends nothing. After the wait it works again. A repository that doesn't
    /// exist says so. Someone else's weird JSON never breaks the sidebar."
    func testRateLimitBacksOffWithoutHammeringNotFoundAndHostileAnswers() async throws {
        _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        startAPI(GitHubFixtureAPI.prs(5))
        GitHubPullFetcher.minimumBackoff = 0.5
        let browser = try browser, workspace = try workspace
        let model: LiveFolderModel = workspace.liveFolders
        let folder = try XCTUnwrap(model.createGitHub(try XCTUnwrap(GitHubSource(typed: "acme/widgets")), in: browser.currentSpace))
        await expectRefresh(model)
        XCTAssertEqual(try liveRows(folder.id).count, 5)

        // 403 + Retry-After: one request, then silence until the wait is over.
        api.update { $0.forced = (403, ["Retry-After": "1", "X-RateLimit-Remaining": "0"], Data("{\"message\":\"API rate limit exceeded\"}".utf8)) }
        let before = apiRequests().count
        var done = model.completedRefreshes
        model.refresh(folder.id)
        await expectRefresh(model, after: done)
        XCTAssertEqual(apiRequests().count, before + 1)
        let message = try XCTUnwrap(model.status(for: folder.id)?.lastError)
        XCTAssertTrue(message.contains("rate limit"), message)
        XCTAssertNotNil(model.githubBackoffUntil)
        XCTAssertEqual(try liveRows(folder.id).count, 5, "The rows stay while GitHub says wait")
        for _ in 0..<5 {
            done = model.completedRefreshes
            model.refresh(folder.id)
            model.refreshAll()
            _ = await waitForFolderRefresh(model, after: done)
        }
        XCTAssertEqual(apiRequests().count, before + 1, "Five more refreshes during the back-off sent nothing")
        XCTAssertTrue(model.status(for: folder.id)?.lastError?.contains("try again after") == true)

        // After the wait, normal service.
        api.update { $0.forced = nil; $0.prs = GitHubFixtureAPI.prs(6); $0.version += 1 }
        try await Task.sleep(for: .milliseconds(1300))
        done = model.completedRefreshes
        model.refresh(folder.id)
        await expectRefresh(model, after: done)
        XCTAssertNil(model.status(for: folder.id)?.lastError)
        XCTAssertEqual(try liveRows(folder.id).count, 6)

        // The header variants as pure rules: Retry-After (seconds), X-RateLimit-Reset (epoch), 429 with nothing, a 403 that isn't a limit.
        let url = URL(string: "https://api.github.com/x")!
        func response(_ status: Int, _ headers: [String: String]) -> HTTPURLResponse {
            HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        GitHubPullFetcher.minimumBackoff = 30
        XCTAssertEqual(GitHubPullFetcher.backoff(from: response(429, ["Retry-After": "120"]), body: Data(), now: now), now.addingTimeInterval(120))
        XCTAssertEqual(GitHubPullFetcher.backoff(from: response(403, ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1800000300"]),
                                                 body: Data(), now: now), now.addingTimeInterval(300))
        XCTAssertEqual(GitHubPullFetcher.backoff(from: response(429, [:]), body: Data(), now: now), now.addingTimeInterval(60))
        XCTAssertEqual(GitHubPullFetcher.backoff(from: response(429, ["Retry-After": "999999999"]), body: Data(), now: now),
                       now.addingTimeInterval(7_200), "A huge wait is capped")
        XCTAssertEqual(GitHubPullFetcher.backoff(from: response(429, ["Retry-After": "0"]), body: Data(), now: now),
                       now.addingTimeInterval(30), "Zero is raised to the minimum")
        XCTAssertEqual(GitHubPullFetcher.backoff(from: response(429, ["Retry-After": "nan"]), body: Data(), now: now),
                       now.addingTimeInterval(60), "Nonsense falls back to the default")
        XCTAssertNil(GitHubPullFetcher.backoff(from: response(403, [:]), body: Data("{\"message\":\"Resource not accessible\"}".utf8), now: now))

        // 404: the repository isn't there (or is private): said plainly, no rows, and the folder keeps working.
        api.update { $0.forced = (404, [:], Data("{\"message\":\"Not Found\"}".utf8)) }
        done = model.completedRefreshes
        model.refresh(folder.id)
        await expectRefresh(model, after: done)
        XCTAssertTrue(model.status(for: folder.id)?.lastError?.contains("Repository not found") == true)

        // Hostile bodies: each refresh must leave the sidebar sane.
        let valid = GitHubFixtureAPI.pr(40, "Valid one")
        let hostile: [(String, Data)] = [
            ("not JSON", Data("<html>oops</html>".utf8)),
            ("object instead of array", Data("{\"number\": 1}".utf8)),
            ("deep nesting", Data((String(repeating: "[", count: 5_000) + String(repeating: "]", count: 5_000)).utf8)),
            ("mixed junk", try JSONSerialization.data(withJSONObject: [
                valid,
                ["number": "41", "title": "number as text", "html_url": "https://github.com/acme/widgets/pull/41"],
                ["number": true, "title": "bool number", "html_url": "https://github.com/acme/widgets/pull/1"],
                ["number": 1.5, "title": "fractional", "html_url": "https://github.com/acme/widgets/pull/1"],
                ["number": 42, "title": 7, "html_url": "https://github.com/acme/widgets/pull/42"],
                ["number": 43, "title": "js link", "html_url": "javascript:alert(1)"],
                ["number": 44, "title": "other host", "html_url": "https://evil.example/acme/widgets/pull/44"],
                ["number": 45, "title": "credentials", "html_url": "https://user:pw@github.com/acme/widgets/pull/45"],
                ["number": 46, "title": "wrong number in link", "html_url": "https://github.com/acme/widgets/pull/47"],
                ["number": 48, "title": "an issue not a pull", "html_url": "https://github.com/acme/widgets/issues/48"],
                ["number": 49, "title": "http not https", "html_url": "http://github.com/acme/widgets/pull/49"],
                ["number": 50, "title": "port", "html_url": "https://github.com:8443/acme/widgets/pull/50"],
                ["number": 51, "title": "query", "html_url": "https://github.com/acme/widgets/pull/51?x=1"],
                ["number": 52, "html_url": "https://github.com/acme/widgets/pull/52"],
                ["number": 53, "title": String(repeating: "A\u{202E}\n\t<b>", count: 5_000), "html_url": "https://github.com/acme/widgets/pull/53"],
                "a string", 5, NSNull(), ["number": -3, "title": "negative"],
            ] as [Any])),
        ]
        for (name, body) in hostile {
            api.update { $0.forced = (200, ["ETag": "\"h\(name.count)\""], body) }
            done = model.completedRefreshes
            model.refresh(folder.id)
            await expectRefresh(model, after: done)
            let rows = try liveRows(folder.id)
            XCTAssertLessThanOrEqual(rows.count, 25, name)
            XCTAssertTrue(rows.allSatisfy { $0.url?.host() == "github.com" && $0.url?.scheme == "https" }, name)
            XCTAssertTrue(rows.allSatisfy { !$0.title.contains("\n") && !$0.title.contains("\u{202E}") && $0.title.count <= 200 }, name)
            if name == "mixed junk" {
                XCTAssertEqual(Set(rows.map { $0.title }).intersection(["#40 Valid one"]).count, 1)
                let numbers = rows.compactMap { $0.title.split(separator: " ").first }.filter { $0.hasPrefix("#") }
                XCTAssertEqual(Set(numbers.map(String.init)).subtracting(["#40", "#53", "#6", "#5", "#4", "#3", "#2", "#1"]), [],
                               "Only valid items made rows: \(numbers)")
                XCTAssertNil(model.status(for: folder.id)?.lastError)
            } else {
                XCTAssertNotNil(model.status(for: folder.id)?.lastError, "\(name): reported, not crashed")
            }
        }

        // Larger than 5 MiB: refused before it is parsed.
        api.update { $0.forced = (200, [:], Data(repeating: 0x20, count: 6 * 1_048_576)) }
        done = model.completedRefreshes
        model.refresh(folder.id)
        await expectRefresh(model, after: done)
        XCTAssertTrue(model.status(for: folder.id)?.lastError?.contains("larger than 5 MB") == true, "\(String(describing: model.status(for: folder.id)?.lastError))")
    }

    // MARK: User story 5: many pull requests, several pages

    /// A server that pages (10 per page, ignoring per_page) is followed through `Link: rel="next"` up to the 25 rows and the
    /// page cap; a `next` link that leaves the API's own origin or endpoints is never followed; ETags are only used when the
    /// whole list was read.
    func testPaginationFollowsOnlyTheAPIsOwnNextLinksAndCapsRows() async throws {
        _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        startAPI(GitHubFixtureAPI.prs(60))
        api.update { $0.pageSize = 10 }
        let browser = try browser, workspace = try workspace
        let model: LiveFolderModel = workspace.liveFolders
        let source = try XCTUnwrap(GitHubSource(typed: "acme/widgets"))
        let folder = try XCTUnwrap(model.createGitHub(source, in: browser.currentSpace))
        await expectRefresh(model)
        let rows = try liveRows(folder.id)
        XCTAssertEqual(rows.count, 25, "Three pages of 10 were read, 25 kept")
        XCTAssertEqual(rows.first?.title, "#60 Change 60")
        XCTAssertEqual(apiRequests().count, 3, "Pages 1 to 3, no more")
        XCTAssertEqual(apiRequests().map(\.query).filter { $0.hasPrefix("page=") }.count, 2, "Pages 2 and 3 are the next links")

        // A foreign next link: not followed (one request, rows from page 1 only).
        for link in ["https://evil.example/repos/acme/widgets/pulls?page=2", "http://127.0.0.1:1/repos/x?page=2",
                     "\(fixtureServer.primaryBaseURL.absoluteString)/somewhere/else?page=2"] {
            api.update { $0.nextLinkOverride = link; $0.version += 1 }
            fixtureServer.clearRequests()
            let done = model.completedRefreshes
            model.refresh(folder.id)
            await expectRefresh(model, after: done)
            XCTAssertEqual(apiRequests().count, 1, "\(link) was not followed")
            XCTAssertEqual(fixtureServer.recordedRequests.filter { $0.path != "/gh/repos/acme/widgets/pulls" }.count, 0, link)
        }
    }

    // MARK: Entry points, input checks, incognito

    /// What a user may type: repositories in every spelling become folders; other hosts, user pages and junk do not;
    /// feed addresses still work; private windows refuse.
    func testWhatCanBeTypedAndPrivateWindowsRefuse() async throws {
        let valid = ["acme/widgets", "github.com/acme/widgets", "https://github.com/acme/widgets", "https://www.github.com/acme/widgets/",
                     "https://github.com/acme/widgets/pulls", "https://github.com/acme/widgets/pull/12?x=1#y", "https://github.com/acme/widgets.git",
                     "  acme/widgets  ", "a-b/c_d.e"]
        for text in valid { XCTAssertNotNil(GitHubSource(typed: text), text) }
        XCTAssertEqual(GitHubSource(typed: "https://github.com/acme/widgets.git")?.repo, "widgets")
        let invalid = ["", "acme", "acme/", "/widgets", "https://example.com/acme/widgets", "https://github.com.evil.example/acme/widgets",
                       "https://user@github.com/acme/widgets", "https://github.com:444/acme/widgets", "https://github.com/acme",
                       "https://github.com/acme/widgets/issues", "https://github.com/acme/widgets/releases.atom", "ftp://github.com/a/b",
                       "acme/wid gets", "ac me/widgets", "-acme/widgets", "acme-/widgets", "acme/../widgets", "acme/..", "a/b/c",
                       "acme/widgets\u{0}", String(repeating: "a", count: 40) + "/x", "javascript:alert(1)//a/b", "acme/wîdgets"]
        for text in invalid { XCTAssertNil(GitHubSource(typed: text), text) }
        XCTAssertEqual(GitHubSource(stored: "aere-github:acme/widgets?state=assigned")?.state, .assigned)
        XCTAssertNil(GitHubSource(stored: "aere-github:acme/widgets?state=bogus"))
        XCTAssertNil(GitHubSource(stored: "aere-github:acme/widgets/extra?state=open"))
        XCTAssertNil(GitHubSource(stored: "https://github.com/acme/widgets"))
        XCTAssertNil(GitHubTokens.cleaned("has space"))
        XCTAssertNil(GitHubTokens.cleaned("tab\there"))
        XCTAssertNil(GitHubTokens.cleaned(String(repeating: "x", count: 300)))
        XCTAssertEqual(GitHubTokens.cleaned("  ghp_abc123 "), "ghp_abc123")

        // A feed address still makes an ordinary feed folder (no GitHub mode); the API base can't be changed outside tests' reach.
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser, workspace = try workspace
        let card = try await openCardAndType("https://example.com/feed.xml", in: window, browser: browser)
        XCTAssertFalse(card.isGitHubMode)
        XCTAssertTrue(card.stateButton.isHidden && card.tokenBox.isHidden)
        window.makeFirstResponder(nil)
        browser.dismissOverlay()

        // A bad token is refused with a message, nothing is created.
        let again = try await openCardAndType("acme/widgets", in: window, browser: browser)
        window.makeFirstResponder(again.tokenBox.field)
        driver.typeKeys("bad token", in: window)
        press("aere.liveFolderCreateButton", in: window)
        XCTAssertFalse(again.errorLabel.isHidden)
        XCTAssertTrue(workspace.liveFolders.folders.isEmpty)
        browser.dismissOverlay()

        // The Command Bar entry point the shell area can wire opens the same card.
        BrowserWindowController.showNewGitHubLiveFolder(in: browser)
        XCTAssertNotNil(driver.findView(identifier: "aere.liveFolderCard", in: window))
        browser.dismissOverlay()

        // Private window: refused with a notice, no folder.
        let privateWindow = AereAppController.shared.openIncognitoWindow()
        BrowserWindowController.showNewGitHubLiveFolder(in: privateWindow)
        XCTAssertEqual(privateWindow.refusedLiveFolderRequests, 1)
        XCTAssertTrue(privateWindow.workspace.liveFolders.folders.isEmpty)
    }
    // MARK: QA: an adversarial user

    /// (#1234, #1235) A user who mashes Refresh while GitHub is slow sends one request; one who deletes the folder mid-fetch
    /// leaves nothing behind (no rows, no crash, the next fetch elsewhere still works); deleting a profile deletes its saved
    /// token, whether its folder was still there or had been deleted earlier; a token with a space or a newline is refused.
    func testMashedRefreshDeletedMidFetchAndProfileDeleteTakesItsToken() async throws {
        _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        startAPI(GitHubFixtureAPI.prs(5))
        let api = try XCTUnwrap(self.api)
        // A slow API: the answer is held back 1.2 s.
        fixtureServer.registerRoute("/gh/repos/acme/widgets/pulls") { request in
            var answer = api.respond(request)
            answer = .init(statusCode: answer.statusCode, statusText: answer.statusText, contentType: answer.contentType,
                           headers: answer.headers, body: answer.body, delay: 1.2)
            return answer
        }
        let browser = try browser, workspace = try workspace
        let model: LiveFolderModel = workspace.liveFolders
        let source = try XCTUnwrap(GitHubSource(typed: "acme/widgets"))
        let folder = try XCTUnwrap(model.createGitHub(source, in: browser.currentSpace))
        for _ in 0..<12 { model.refresh(folder.id); model.refreshAll() }
        XCTAssertEqual(model.githubRequestsStarted, 1, "Twelve presses while the first fetch is in flight start nothing more")
        await expectRefresh(model)
        XCTAssertEqual(apiRequests().count, 1)
        XCTAssertEqual(try liveRows(folder.id).count, 5)

        // Deleted while the answer is on its way.
        let done = model.completedRefreshes
        model.refresh(folder.id)
        try await Task.sleep(for: .milliseconds(200))
        workspace.delete(folder.id)
        XCTAssertTrue(model.folders.isEmpty)
        let landed = await waitUntil(timeout: 5) { model.completedRefreshes > done }
        XCTAssertTrue(landed, "The cancelled fetch ended")
        XCTAssertTrue(workspace.items.values.allSatisfy { $0.url?.host() != "github.com" }, "No row of the deleted folder came back")
        XCTAssertTrue(model.folders.isEmpty && model.itemRecords.isEmpty)

        // Tokens follow their profile. W1: folder deleted first, then the profile; W2: the profile goes with its folder.
        let (first, firstSpace) = try makeWorkSpace(in: browser, profileName: "Work", spaceName: "Work")
        let (second, secondSpace) = try makeWorkSpace(in: browser, profileName: "Side", spaceName: "Side")
        let one = try XCTUnwrap(model.createGitHub(source, token: "github_pat_ONE", in: firstSpace))
        _ = try XCTUnwrap(model.createGitHub(source, token: "github_pat_TWO", in: secondSpace))
        XCTAssertEqual(GitHubTokens.store.token(for: first.id), "github_pat_ONE")
        workspace.delete(one.id)
        XCTAssertEqual(GitHubTokens.store.token(for: first.id), "github_pat_ONE", "Deleting a folder keeps the profile's token")
        try workspace.deleteProfile(first.id)
        try workspace.deleteProfile(second.id)
        workspace.notify()
        XCTAssertNil(GitHubTokens.store.token(for: first.id), "The profile is gone, so is its token (folder deleted earlier)")
        XCTAssertNil(GitHubTokens.store.token(for: second.id), "The profile is gone, so is its token (folder went with it)")
        XCTAssertTrue(model.folders.isEmpty)

        for bad in ["ghp_a b", "ghp_a\nb", "ghp_é", "ghp_\u{202E}x", String(repeating: "g", count: 256)] {
            XCTAssertNil(GitHubTokens.cleaned(bad), bad)
        }
        XCTAssertEqual(GitHubTokens.cleaned("\n ghp_ok \n"), "ghp_ok")
    }

    /// (#1227) A repository that was renamed answers 301 to its new address: followed on the API's own host, with the token.
    /// A redirect to another host is refused when a token rides along (it must never reach it), and the folder says so.
    func testRenamedRepositoryFollowsSameHostRedirectAndATokenNeverLeavesTheHost() async throws {
        _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        startAPI(GitHubFixtureAPI.prs(4))
        let base = fixtureServer.primaryBaseURL.absoluteString
        let other = fixtureServer.secondaryBaseURL.absoluteString
        fixtureServer.registerRoute("/gh/repos/acme/old/pulls") { _ in
            .init(statusCode: 301, statusText: "Moved", contentType: "application/json",
                  headers: ["Location": "\(base)/gh/repos/acme/widgets/pulls?state=open"], body: Data())
        }
        fixtureServer.registerRoute("/gh/repos/acme/away/pulls") { _ in
            .init(statusCode: 301, statusText: "Moved", contentType: "application/json",
                  headers: ["Location": "\(other)/gh/repos/acme/widgets/pulls"], body: Data())
        }
        let browser = try browser, workspace = try workspace
        let model: LiveFolderModel = workspace.liveFolders
        let moved = try XCTUnwrap(model.createGitHub(try XCTUnwrap(GitHubSource(typed: "acme/old")), token: "github_pat_MOVED",
                                                     in: browser.currentSpace))
        await expectRefresh(model)
        XCTAssertEqual(try liveRows(moved.id).count, 4, "The renamed repository's pull requests arrive through the redirect")
        XCTAssertEqual(apiRequests().first?.headers["authorization"], "Bearer github_pat_MOVED")
        XCTAssertNil(model.status(for: moved.id)?.lastError)

        // The profile now holds a token: the redirect to another host is refused and nothing reaches that host.
        fixtureServer.clearRequests()
        let away = try XCTUnwrap(model.createGitHub(try XCTUnwrap(GitHubSource(typed: "acme/away")), in: browser.currentSpace))
        await expectRefresh(model, after: 1)
        XCTAssertTrue(model.status(for: away.id)?.lastError?.contains("redirected somewhere insecure") == true,
                      "\(String(describing: model.status(for: away.id)?.lastError))")
        XCTAssertTrue(apiRequests("/gh/repos/acme/widgets/pulls").isEmpty, "The token never reached the other host")
        XCTAssertEqual(apiRequests("/gh/repos/acme/away/pulls").count, 1)

        // With no token the same loopback redirect is an ordinary redirect and is followed.
        GitHubTokens.store.setToken(nil, for: browser.currentSpace.profileID)
        let before = model.completedRefreshes
        model.refresh(away.id)
        await expectRefresh(model, after: before)
        XCTAssertEqual(try liveRows(away.id).count, 4)
    }

    /// A relaunch during a back-off: the folder keeps its rows and its "couldn't refresh" line; the back-off itself is not
    /// remembered (decision: one request per launch is cheap and the answer says when to wait again), but mashing Refresh
    /// after the relaunch still sends exactly one request, and the second 403 starts the back-off again.
    func testRelaunchDuringBackoffSendsOneRequestThenWaitsAgain() async throws {
        let storageID = UUID()
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        startAPI(GitHubFixtureAPI.prs(3))
        var model: LiveFolderModel = try workspace.liveFolders
        let folder = try XCTUnwrap(model.createGitHub(try XCTUnwrap(GitHubSource(typed: "acme/widgets")), in: try browser.currentSpace))
        await expectRefresh(model)
        api.update { $0.forced = (429, ["Retry-After": "600"], Data()) }
        var done = model.completedRefreshes
        model.refresh(folder.id)
        await expectRefresh(model, after: done)
        XCTAssertNotNil(model.githubBackoffUntil)

        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        startAPI(GitHubFixtureAPI.prs(3))
        api.update { $0.forced = (429, ["Retry-After": "600"], Data()) }
        model = try workspace.liveFolders
        let restored = try liveFolderID()
        XCTAssertEqual(try liveRows(restored).count, 3, "Rows survive the relaunch")
        XCTAssertNotNil(model.status(for: restored)?.lastError, "The folder still says it couldn't refresh")
        for _ in 0..<6 { model.refresh(restored); model.refreshAll() }
        await expectRefresh(model)
        done = model.completedRefreshes
        for _ in 0..<6 { model.refresh(restored); model.refreshAll() }
        _ = await waitForFolderRefresh(model, after: done)
        XCTAssertEqual(apiRequests().count, 1, "One request after the relaunch, then the back-off holds")
        XCTAssertNotNil(model.githubBackoffUntil)
        XCTAssertEqual(try liveRows(restored).count, 3)
    }
}

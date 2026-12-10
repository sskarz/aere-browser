@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (2026-12-10 round 2, opt-in) Reading List on real pages: each page is loaded once, added through its real page
/// menu, and its saved copy is opened in the saved-copy viewer (scripts off, no cookies). Prints `READING-LIST-REAL`
/// lines with the copy's size, the add's duration and whether the article's text shows in the copy.
///
///     tools/e2e.sh --slot 3 --real-sites -only-testing:"Aere BrowserE2ETests/RealReadingListE2ETests"
///
/// Read-only: no sign-ins, no forms, cookie banners never answered, one load per site. Without `AERE_REAL_SITES=1`
/// every test skips. Network trouble and bot checks are skips with a reason.
@MainActor
final class RealReadingListE2ETests: AereE2ETestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERE_REAL_SITES"] == "1",
                          "Real-site QA is opt-in: set TEST_RUNNER_AERE_REAL_SITES=1 (loads public websites)")
        ReadingListFeature.install()
        ReadingList.resetForTests()
    }

    override func tearDownWithError() throws {
        ReadingList.resetForTests()
        try super.tearDownWithError()
    }

    private static func looksLikeBotWall(_ title: String) -> Bool {
        let lower = title.lowercased()
        return ["just a moment", "attention required", "access denied", "are you a robot", "verify you are human",
                "unusual traffic", "request blocked", "403 forbidden", "too many requests"].contains { lower.contains($0) }
    }

    /// Loads `address` once, adds it by the page menu, opens its saved copy; returns nothing, prints the result.
    private func check(_ slug: String, _ address: String, expect phrase: String) async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let url = try XCTUnwrap(URL(string: address))
        let tab = try browser.openTab(url: url)
        let settled = await waitUntil(timeout: 45, pollIntervalMilliseconds: 100) {
            tab.state.navigationFailure != nil || tab.state.isCrashed
                || (!tab.state.isLoading && !tab.state.title.isEmpty && tab.state.url != nil)
        }
        if let failure = tab.state.navigationFailure, ReadingList.isNetworkFailure(failure) {
            throw XCTSkip("\(slug): unreachable (\(failure.domain) \(failure.code))")
        }
        if Self.looksLikeBotWall(tab.state.title) { throw XCTSkip("\(slug): bot check (\"\(tab.state.title)\")") }
        guard settled, tab.state.navigationFailure == nil else { throw XCTSkip("\(slug): didn't finish loading in 45 s") }
        // Late page work (images, ads) settles a moment after load.
        try await Task.sleep(for: .seconds(2))
        _ = await waitUntil(timeout: 10) { !tab.state.isLoading }

        let before = ReadingList.addCount
        let start = Date()
        try choosePageMenuItem("aere.menu.addToReadingList", for: tab, in: browser)
        let added = await waitUntil(timeout: 60) { ReadingList.addCount > before && ReadingList.addsInFlight.isEmpty }
        let addSeconds = Date().timeIntervalSince(start)
        XCTAssertTrue(added, "\(slug): the add finished")
        let record = try XCTUnwrap(ReadingList.lastAdded)
        let file = ReadingList.archives.fileURL(profileID: record.profileID, id: record.id)
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.intValue ?? 0

        var textShown = false
        var viewerSeconds = 0.0
        var textLength = 0
        if record.archivePath != nil {
            let viewStart = Date()
            ReadingList.showSavedCopy(record, in: browser)
            let shown = await waitUntil(timeout: 30) { ReadingList.viewer(in: browser)?.didFinishLoading == true }
            viewerSeconds = Date().timeIntervalSince(viewStart)
            XCTAssertTrue(shown, "\(slug): the saved copy loaded in the viewer")
            if let viewer = ReadingList.viewer(in: browser) {
                let text = try await evaluateJavaScript("document.body ? document.body.innerText : ''", in: viewer.webView) as? String ?? ""
                textLength = text.count
                textShown = text.localizedCaseInsensitiveContains(phrase)
                XCTAssertTrue(textShown, "\(slug): the copy shows \"\(phrase)\"")
                if let window = browser.window { saveSnapshot(window: window, "reading-list-real-\(slug)") }
                browser.dismissOverlay()
            }
        }
        print(String(format: "READING-LIST-REAL site=%@ copy=%@ size=%d add=%.2fs viewer=%.2fs text=%@ textChars=%d excerpt=\"%@\"",
                     slug, record.archivePath == nil ? "none" : "saved", size, addSeconds, viewerSeconds,
                     textShown ? "yes" : "no", textLength, String(record.excerpt.prefix(80))))
        ReadingList.delete(record)
    }

    func testWikipediaArticle() async throws {
        try await check("wikipedia", "https://en.wikipedia.org/wiki/WebKit", expect: "browser engine")
    }

    func testMDNArticle() async throws {
        try await check("mdn", "https://developer.mozilla.org/en-US/docs/Web/HTML/Element/article", expect: "article")
    }

    func testNewsArticle() async throws {
        try await check("bbc-news", "https://www.bbc.com/news/technology", expect: "Technology")
    }
}

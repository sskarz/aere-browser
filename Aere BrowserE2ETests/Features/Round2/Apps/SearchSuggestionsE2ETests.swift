@testable import Aere_Browser
import AppKit
import Foundation
import os
import WebKit
import XCTest

/// (Apps 2026-12-10) Search suggestions as you type. User story: I turn on "Show search suggestions" (Settings ▸
/// Privacy). I press ⌘T and type "webk": my open "WebKit notes" tab is offered first, and under it my search
/// engine's suggestions appear. I press ↓ until "webk two" is highlighted and press Return: a new tab searches for
/// "webk two". When I type an address, `localhost:8080`, my email, a card number or a single letter, nothing leaves
/// the Mac; an incognito window and the "Search <site>" mode never ask either. A slow or broken engine never slows my
/// typing and never shows junk.
@MainActor
final class SearchSuggestionsE2ETests: AereE2ETestCase {
    /// What the fixture's suggestion route answers.
    nonisolated final class SuggestFixture: Sendable {
        enum Mode: Sendable { case normal, garbage, huge, wrongShape, hostile, empty204 }
        private struct State { var mode: Mode = .normal; var delay: TimeInterval = 0 }
        private let state = OSAllocatedUnfairLock(initialState: State())
        func set(_ mode: Mode, delay: TimeInterval = 0) { state.withLock { $0 = State(mode: mode, delay: delay) } }
        var current: (Mode, TimeInterval) { state.withLock { ($0.mode, $0.delay) } }
    }

    let fixture = SuggestFixture()

    override func tearDownWithError() throws {
        SearchSuggestionsController.endpointOverride = nil
        SearchSuggestionsController.debounceOverride = nil
        try super.tearDownWithError()
    }

    nonisolated static func query(of request: LocalHTTPFixtureServer.RecordedRequest) -> String {
        let raw = request.query.split(separator: "&").first { $0.hasPrefix("q=") }.map { String($0.dropFirst(2)) } ?? ""
        return raw.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? raw
    }

    /// Registers `/suggest` (OpenSearch JSON: `[q, [q one, q two, q three]]`, or a hostile answer) and points the
    /// Command Bar at it; turns the setting on unless `enable` is false.
    func prepare(enable: Bool = true) {
        let fixture = self.fixture
        fixtureServer.registerRoute("/suggest") { request in
            let q = Self.query(of: request)
            let (mode, delay) = fixture.current
            let json: String
            switch mode {
            case .normal:
                json = "[\(Self.jsonString(q)),[\(Self.jsonString(q + " one")),\(Self.jsonString(q + " two")),\(Self.jsonString(q + " three"))]]"
            case .garbage:
                json = "not json at all {[\""
            case .huge:
                json = "[\"q\",[" + Array(repeating: "\"" + String(repeating: "x", count: 100) + "\"", count: 1000).joined(separator: ",") + "]]"
            case .wrongShape:
                json = "{\"a\": 1, \"b\": [1, 2, 3]}"
            case .hostile:
                let bidi = "evil\u{202E}gnp.exe"
                let long = String(repeating: "y", count: 500)
                json = "[\(Self.jsonString(q)),[\(Self.jsonString(q)),\(Self.jsonString("two\nlines")),\(Self.jsonString(bidi)),\(Self.jsonString(long)),42,null,\(Self.jsonString("dup")),\(Self.jsonString("DUP")),\(Self.jsonString("  spaced   out  "))]]"
            case .empty204:
                return LocalHTTPFixtureServer.HTTPResponse(statusCode: 204, statusText: "No Content", body: Data(), delay: delay)
            }
            return LocalHTTPFixtureServer.HTTPResponse(contentType: "application/x-suggestions+json", body: Data(json.utf8),
                                                       delay: delay)
        }
        fixtureServer.registerRoute("/ss/notes") { _ in
            .html("<!doctype html><html><head><meta charset=\"utf-8\"><title>WebKit notes</title></head><body><p>notes</p></body></html>")
        }
        SearchSuggestionsController.endpointOverride = fixtureURL("/suggest").absoluteString + "?q=%s"
        if enable { AereSettings.shared.setSearchSuggestionsEnabled(true) }
    }

    nonisolated private static func jsonString(_ string: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [string], options: [.fragmentsAllowed])
        let array = data.flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
        return String(array.dropFirst().dropLast())
    }

    var suggestRequests: [LocalHTTPFixtureServer.RecordedRequest] {
        fixtureServer.recordedRequests.filter { $0.path == "/suggest" }
    }

    func openBar(in browser: BrowserWindowController) throws -> NSPanel {
        browser.showCommandBar(.newTab)
        return try XCTUnwrap(commandBarPanel(), "The Command Bar opens")
    }

    func closeBar(_ panel: NSPanel) {
        driver.pressKey("\u{1b}", keyCode: 53, in: panel)
    }

    func suggestionTitles(_ browser: BrowserWindowController) -> [String] {
        browser.commandBar.suggestions.filter { $0.kind == .searchSuggestion }.map(\.title)
    }

    /// Real keys: rows appear under the tab match in the server's order; the first row is still the plain search; ↓ to
    /// a suggestion and Return searches it in a new tab; the request carried no cookie / referer and only the text.
    func testTypingShowsSuggestionsUnderOtherRowsAndReturnSearchesOne() async throws {
        _ = relaunchSession(storageID: nil)
        prepare()
        let browser = try browser
        _ = try await openTabAndWait(fixtureURL("/ss/notes"))
        fixtureServer.clearRequests()

        let panel = try openBar(in: browser)
        driver.typeKeys("webk", in: panel)
        let appeared = await waitUntil(timeout: 3) { self.driver.findView(identifier: "aere.commandBarSuggestion.2", in: panel) != nil }
        XCTAssertTrue(appeared, "Three suggestion rows appear")
        XCTAssertEqual(suggestionTitles(browser), ["webk one", "webk two", "webk three"], "In the engine's order")
        let kinds = browser.commandBar.suggestions.map(\.kind)
        XCTAssertEqual(kinds.first, .search, "The plain search stays first")
        let tabRow = try XCTUnwrap(kinds.firstIndex(of: .tab), "The open WebKit tab is offered")
        let firstSuggestion = try XCTUnwrap(kinds.firstIndex(of: .searchSuggestion))
        XCTAssertLessThan(tabRow, firstSuggestion, "Suggestions go under the tab match")
        XCTAssertEqual(browser.commandBar.selectedIndex, 0, "The arriving rows don't move the cursor")

        // One request for the whole burst of keys (debounced), for the last text only.
        XCTAssertEqual(suggestRequests.count, 1, "One request for four quick keys")
        let request = try XCTUnwrap(suggestRequests.first)
        XCTAssertEqual(Self.query(of: request), "webk")
        XCTAssertNil(request.headers.first { $0.key.lowercased() == "cookie" }, "No cookie is sent")
        XCTAssertNil(request.headers.first { $0.key.lowercased() == "referer" }, "No referer is sent")
        XCTAssertNil(request.headers.first { $0.key.lowercased() == "authorization" })
        let agent = request.headers.first { $0.key.lowercased() == "user-agent" }?.value ?? ""
        XCTAssertTrue(agent.contains("AppleWebKit"), "The browser's own User-Agent, as its pages send: \(agent)")

        // ↓ to "webk two" and Return.
        let target = try XCTUnwrap(browser.commandBar.suggestions.firstIndex { $0.title == "webk two" })
        let down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        for _ in 0..<target { driver.pressKey(down, keyCode: 125, in: panel) }
        XCTAssertEqual(browser.commandBar.selectedIndex, target)
        let tabsBefore = browser.tabs.count
        driver.pressReturn(in: panel)
        let searched = await fixtureServer.waitForRequest(matchingPath: "/search")
        XCTAssertTrue(searched, "Return searched the suggestion")
        let search = try XCTUnwrap(fixtureServer.recordedRequests.last { $0.path == "/search" })
        XCTAssertEqual(Self.query(of: search), "webk two", "…with the engine's search address")
        XCTAssertEqual(browser.tabs.count, tabsBefore + 1, "…in a new tab")
        XCTAssertNil(commandBarPanel(), "The bar closed")
        let loaded = await waitUntil { browser.selectedTab?.state.title == "Search: webk two" }
        XCTAssertTrue(loaded)

        // Clicking a row works the same way (a real mouse click on the row).
        let panel2 = try openBar(in: browser)
        driver.typeKeys("swift", in: panel2)
        let rows = await waitUntil(timeout: 3) { self.driver.findView(identifier: "aere.commandBarSuggestion.0", in: panel2) != nil }
        XCTAssertTrue(rows)
        let row = try XCTUnwrap(driver.findView(identifier: "aere.commandBarSuggestion.0", in: panel2))
        XCTAssertEqual(row.accessibilityHelp(), "searchSuggestion")
        let point = row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)
        driver.clickInWindow(at: point, in: panel2)
        let clicked = await waitUntil { browser.selectedTab?.state.title == "Search: swift one" }
        XCTAssertTrue(clicked, "Clicking the row searched it")
    }

    /// Nothing leaves the Mac for addresses, hosts, emails, numbers, secrets, one letter; with the setting off (it is
    /// on by default since 2026-12-12); from an incognito window; or in "Search <site>" mode. A plain word in the same session does (so the
    /// negatives aren't vacuous), and the setting survives a relaunch.
    func testNothingIsSentForAddressesEmailsNumbersShortTextIncognitoSiteSearchOrWhenOff() async throws {
        let storage = UUID()
        _ = relaunchSession(storageID: storage)
        // On by default (like Zen / Firefox); turned off, nothing is sent.
        prepare(enable: false)
        XCTAssertTrue(AereSettings.shared.searchSuggestionsEnabled, "On unless the user turns it off")
        AereSettings.shared.setSearchSuggestionsEnabled(false)
        XCTAssertFalse(AereSettings.shared.searchSuggestionsEnabled)
        var bar = try self.browser
        var panel = try openBar(in: bar)
        driver.typeKeys("webkit", in: panel)
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertEqual(suggestRequests.count, 0, "Off: nothing is sent")
        closeBar(panel)

        AereSettings.shared.setSearchSuggestionsEnabled(true)
        _ = relaunchSession(storageID: storage)
        prepare(enable: false)
        XCTAssertTrue(AereSettings.shared.searchSuggestionsEnabled, "The switch survives a relaunch")
        bar = try self.browser
        fixtureServer.clearRequests()

        let never: [(String, SearchSuggestionPolicy.Verdict)] = [
            ("example.com", .address), ("localhost:8080", .address), ("192.168.1.20", .address),
            ("printer.local", .address), ("myhost:3000", .address), ("/Users/me/secret", .address),
            ("me@example.com", .email), ("mail me@example.com", .email), ("4111 1111 1111 1111", .number),
            ("call 555-123-4567", .number), ("x", .tooShort), ("Summer2024!x", .secretLike),
            ("sk2abc9def8ghi7jkl", .secretLike),
        ]
        for (text, verdict) in never {
            panel = try openBar(in: bar)
            driver.typeKeys(text, in: panel)
            XCTAssertEqual(bar.commandBar.input.stringValue, text, "Typed for real: \(text)")
            let decided = await waitUntil(timeout: 1) { bar.commandBar.webSuggestions.lastVerdict == verdict }
            XCTAssertTrue(decided, "\(text) → \(verdict), got \(String(describing: bar.commandBar.webSuggestions.lastVerdict))")
            XCTAssertEqual(suggestRequests.count, 0, "Nothing sent for \(text)")
            XCTAssertTrue(suggestionTitles(bar).isEmpty)
            closeBar(panel)
        }

        // The positive control: a plain phrase is sent.
        panel = try openBar(in: bar)
        driver.typeKeys("covid-19 vaccine", in: panel)
        let sent = await fixtureServer.waitForRequest(matchingPath: "/suggest", timeout: 3)
        XCTAssertTrue(sent, "A plain search is sent")
        XCTAssertEqual(suggestRequests.map { Self.query(of: $0) }, ["covid-19 vaccine"])
        closeBar(panel)
        fixtureServer.clearRequests()

        // "Search <site>" mode (a site-search keyword + Tab) never asks the engine.
        panel = try openBar(in: bar)
        driver.typeKeys("yt", in: panel)
        driver.pressKey("\t", keyCode: 48, in: panel)
        XCTAssertNotNil(bar.commandBar.siteSearch, "Site-search mode")
        driver.typeKeys("webkit talk", in: panel)
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertEqual(suggestRequests.count, 0, "Site search sends nothing")
        closeBar(panel)

        // An incognito window never asks.
        let incognito = AereAppController.shared.openIncognitoWindow()
        incognito.showCommandBar(.newTab)
        let privatePanel = try XCTUnwrap(commandBarPanel())
        driver.typeKeys("webkit", in: privatePanel)
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertEqual(suggestRequests.count, 0, "Incognito sends nothing")
        XCTAssertEqual(incognito.commandBar.webSuggestions.requestsStarted, 0)
        XCTAssertTrue(incognito.commandBar.suggestions.allSatisfy { $0.kind != .searchSuggestion })
        driver.pressKey("\u{1b}", keyCode: 53, in: privatePanel)
        incognito.window?.close()
    }

    /// Hostile answers: garbage, a wrong shape, a body over 64 KB, a 204 and a server slower than 1.5 s give no rows and
    /// no hang; control / bidi characters, newlines, numbers, nulls, over-long and duplicate entries are cleaned or
    /// dropped; rapid typing against a slow server keeps ≤ 1 request in flight and shows only the last text's rows.
    func testSlowGarbageHugeAndHostileAnswersAndRapidTyping() async throws {
        _ = relaunchSession(storageID: nil)
        prepare()
        let browser = try browser
        let suggestions = browser.commandBar.webSuggestions

        for mode in [SuggestFixture.Mode.garbage, .wrongShape, .huge, .empty204] {
            fixture.set(mode)
            fixtureServer.clearRequests()
            let panel = try openBar(in: browser)
            driver.typeKeys("webkit", in: panel)
            let asked = await fixtureServer.waitForRequest(matchingPath: "/suggest", timeout: 3)
            XCTAssertTrue(asked, "\(mode): asked")
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertTrue(suggestionTitles(browser).isEmpty, "\(mode): no rows")
            XCTAssertEqual(suggestions.inFlight, 0, "\(mode): nothing left hanging")
            closeBar(panel)
        }
        XCTAssertEqual(suggestions.lastFailure, nil, "A 204 is simply no suggestions")

        fixture.set(.hostile)
        var panel = try openBar(in: browser)
        driver.typeKeys("evil", in: panel)
        let cleaned = await waitUntil(timeout: 3) { !self.suggestionTitles(browser).isEmpty }
        XCTAssertTrue(cleaned)
        XCTAssertEqual(suggestionTitles(browser), ["two lines", "evilgnp.exe", "dup", "spaced out"],
                       "One line each, bidi dropped, the typed text / numbers / nulls / 500-char / duplicate entries gone")
        closeBar(panel)

        // Slower than 1.5 s: the request times out, no rows, typing never waited.
        fixture.set(.normal, delay: 2.2)
        panel = try openBar(in: browser)
        let started = ContinuousClock.now
        driver.typeKeys("slow", in: panel)
        XCTAssertLessThan(ContinuousClock.now - started, .milliseconds(500), "Typing didn't wait for the server")
        let timedOut = await waitUntil(timeout: 4) { suggestions.lastFailure == "timed out" }
        XCTAssertTrue(timedOut, "Gave up after 1.5 s (\(String(describing: suggestions.lastFailure)))")
        XCTAssertTrue(suggestionTitles(browser).isEmpty)
        closeBar(panel)

        // Rapid typing against a 1 s server: each key cancels the request in flight; only "rapid"'s rows show.
        fixture.set(.normal, delay: 1.0)
        fixtureServer.clearRequests()
        let startedBefore = suggestions.requestsStarted
        let cancelledBefore = suggestions.requestsCancelled
        panel = try openBar(in: browser)
        for (index, character) in "rapid".enumerated() {
            driver.typeKeys(String(character), in: panel)
            // Each text but the first (one letter is never sent) starts a request: the next key comes once it is on its way.
            // (A fixed pause was too short on a busy Mac: two keys in one debounce are one request less to cancel.)
            let asked = await waitUntil(timeout: 3) { suggestions.requestsStarted - startedBefore >= index }
            XCTAssertTrue(asked, "Key \(index + 1) started its request")
        }
        let last = await waitUntil(timeout: 4) { self.suggestionTitles(browser) == ["rapid one", "rapid two", "rapid three"] }
        XCTAssertTrue(last, "Only the last text's rows: \(suggestionTitles(browser))")
        XCTAssertGreaterThanOrEqual(suggestions.requestsStarted - startedBefore, 3, "Requests started while typing")
        XCTAssertGreaterThanOrEqual(suggestions.requestsCancelled - cancelledBefore, 3, "…and each key cancelled the one in flight")
        XCTAssertLessThanOrEqual(suggestions.maxInFlight, 1, "Never more than one in flight")
        closeBar(panel)
        XCTAssertTrue(suggestions.results.isEmpty, "Closing the bar drops the rows and anything pending")
        XCTAssertEqual(suggestions.inFlight, 0)
    }

    /// The Command Bar stays instant: per-key time with suggestions off vs on (server slowed to 1 s), real key events.
    func testTypingLatencyWithSuggestionsOffAndOnAgainstASlowServer() async throws {
        _ = relaunchSession(storageID: nil)
        prepare(enable: false)
        fixture.set(.normal, delay: 1.0)
        let browser = try browser
        for index in 0..<6 { _ = try await openTabAndWait(fixtureURL(index.isMultiple(of: 2) ? "/ss/notes" : "/page-a")) }
        let text = "webkit layout engine"

        // Per key: the time that passed, and how long this thread really worked (a busy Mac adds only to the first).
        func measure() async throws -> (passed: [Double], worked: [Double]) {
            let panel = try openBar(in: browser)
            var times: [Double] = [], work: [Double] = []
            for (index, character) in text.enumerated() {
                let start = ContinuousClock.now
                let workStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                driver.typeKeys(String(character), in: panel)
                work.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - workStart) / 1e6)
                let elapsed = ContinuousClock.now - start
                times.append(Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1000)
                // Every fourth key waits past the debounce, so requests start and are cancelled mid-typing.
                if index % 4 == 3 { try await Task.sleep(for: .milliseconds(180)) }
            }
            closeBar(panel)
            try await Task.sleep(for: .milliseconds(200))
            return (times, work)
        }
        func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }

        _ = try await measure()  // warm up
        let off = try await measure().passed
        AereSettings.shared.setSearchSuggestionsEnabled(true)
        let (on, work) = try await measure()
        XCTAssertGreaterThan(browser.commandBar.webSuggestions.requestsStarted, 0, "Suggestions were on")
        print(String(format: "SUGGEST-METRIC typing ms per key: off median %.2f max %.2f | on (1 s server) median %.2f max %.2f, work max %.2f",
                     median(off), off.max() ?? 0, median(on), on.max() ?? 0, work.max() ?? 0))
        XCTAssertLessThan(median(on), median(off) + 3, "No measurable cost per key")
        // The server answers after 1 s, so a key that waited for it would take 800 ms or more; a busy Mac holds one up 200.
        XCTAssertLessThan(on.max() ?? 0, 500, "No key waits for the network \(on)")
        // The keys after a pause cancel a request on its way: whatever that costs is in all of them.
        let cancelling = [4, 8, 12, 16].map { on[$0] }
        XCTAssertLessThan(cancelling.min() ?? .infinity, 100, "Cancelling a request doesn't hold up a key \(cancelling)")
        XCTAssertLessThan(work.max() ?? 0, 100, "No key is much work \(work)")
    }
}

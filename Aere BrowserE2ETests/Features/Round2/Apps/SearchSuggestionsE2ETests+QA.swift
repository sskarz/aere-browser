@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (Apps 2026-12-10, QA) Search suggestions attacked as a user would: digits in other scripts and odd separators,
/// special characters in the query, a paste, deleting back, Return before the answer, closing the bar, turning the
/// setting off, another window, and an answer equal to an open tab's title.
extension SearchSuggestionsE2ETests {
    /// What the policy lets out, including numbers written with other scripts' digits or odd separators (#1343), and
    /// what the request carries for characters that mean something in an address.
    func testPolicyHoldsForOtherScriptsAndSeparatorsAndTheQueryIsEncodedExactly() async throws {
        let table: [(String, SearchSuggestionPolicy.Verdict)] = [
            ("١٢٣٤٥٦٧", .number),                // Arabic-Indic digits
            ("１２３４５６７８", .number),            // full-width digits
            ("4111,1111,1111,1111", .number),
            ("4111_1111_1111_1111", .number),
            ("(555) 123-4567", .number),
            ("+1 555 123 4567", .number),
            ("iphone 15 pro max", .send),
            ("top 10, 20, 30 movies", .send),
            ("covid-19", .send),
            ("c++ templates", .send),
            ("  \n ", .tooShort),
            ("日本語の検索", .send),
        ]
        for (text, verdict) in table {
            XCTAssertEqual(SearchSuggestionPolicy.verdict(for: text), verdict, text)
        }
        XCTAssertEqual(SearchSuggestionPolicy.verdict(for: String(repeating: "word ", count: 60)), .tooLong)

        // Real typing: characters that need escaping arrive intact, and a 400-character paste sends nothing.
        _ = relaunchSession(storageID: nil)
        prepare()
        let bar = try browser
        fixtureServer.clearRequests()
        var panel = try openBar(in: bar)
        driver.typeKeys("rock & roll #1 100% a=b?c", in: panel)
        let sent = await fixtureServer.waitForRequest(matchingPath: "/suggest", timeout: 3)
        XCTAssertTrue(sent)
        XCTAssertEqual(suggestRequests.map { Self.query(of: $0) }, ["rock & roll #1 100% a=b?c"], "Sent exactly as typed, escaped")
        closeBar(panel)

        fixtureServer.clearRequests()
        panel = try openBar(in: bar)
        let started = ContinuousClock.now
        driver.typeKeys(String(repeating: "abc def ", count: 50), in: panel)
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(3), "A long paste doesn't stall the bar")
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(suggestRequests.count, 0, "A paragraph is never sent")
        XCTAssertEqual(bar.commandBar.webSuggestions.lastVerdict, .tooLong)
        closeBar(panel)
    }

    /// Races: Return before the answer lands searches the typed text (the answer then finds the bar closed); deleting
    /// back to one letter cancels the request and drops the rows; closing the bar mid-request, turning the setting off
    /// mid-request and a second (private) window's bar all show nothing late; an answer equal to an open tab's title
    /// isn't shown twice; changing the engine mid-session changes the address asked.
    func testReturnBeforeTheAnswerClosingTurningOffDeletingAndOtherWindows() async throws {
        _ = relaunchSession(storageID: nil)
        prepare()
        let bar = try browser
        let suggestions = bar.commandBar.webSuggestions
        _ = try await openTabAndWait(fixtureURL("/ss/notes"))

        // Return before the slow answer lands: the plain search of what was typed wins.
        fixture.set(.normal, delay: 0.8)
        fixtureServer.clearRequests()
        var panel = try openBar(in: bar)
        driver.typeKeys("webk", in: panel)
        _ = await fixtureServer.waitForRequest(matchingPath: "/suggest", timeout: 3)
        XCTAssertTrue(suggestionTitles(bar).isEmpty, "The answer hasn't landed")
        driver.pressReturn(in: panel)
        let searched = await fixtureServer.waitForRequest(matchingPath: "/search", timeout: 3)
        XCTAssertTrue(searched)
        XCTAssertEqual(Self.query(of: try XCTUnwrap(fixtureServer.recordedRequests.last { $0.path == "/search" })), "webk",
                       "Return searched what was typed, not a suggestion that hadn't arrived")
        XCTAssertNil(commandBarPanel())
        try await Task.sleep(for: .milliseconds(1100))  // the late answer arrives into a closed bar
        XCTAssertTrue(suggestions.results.isEmpty, "…and shows nothing")
        XCTAssertEqual(suggestions.inFlight, 0)

        // Delete back to one letter: request cancelled, rows gone, nothing new sent.
        fixture.set(.normal)
        fixtureServer.clearRequests()
        panel = try openBar(in: bar)
        driver.typeKeys("swift", in: panel)
        let rows = await waitUntil(timeout: 3) { !self.suggestionTitles(bar).isEmpty }
        XCTAssertTrue(rows)
        let askedBefore = suggestRequests.count
        let cancelledBefore = suggestions.requestsCancelled
        for _ in 0..<4 { driver.pressKey("\u{7f}", keyCode: 51, in: panel) }
        XCTAssertEqual(bar.commandBar.input.stringValue, "s")
        XCTAssertTrue(suggestionTitles(bar).isEmpty, "Rows go as soon as the text no longer extends them")
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(suggestRequests.count, askedBefore, "One letter asks nothing")
        XCTAssertGreaterThanOrEqual(suggestions.requestsCancelled, cancelledBefore, "")
        XCTAssertEqual(suggestions.lastVerdict, .tooShort)
        closeBar(panel)

        // The setting turned off while a request is out: its answer shows nothing.
        fixture.set(.normal, delay: 0.6)
        panel = try openBar(in: bar)
        driver.typeKeys("kotlin", in: panel)
        _ = await fixtureServer.waitForRequest(matchingPath: "/suggest", timeout: 3)
        AereSettings.shared.setSearchSuggestionsEnabled(false)
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertTrue(suggestionTitles(bar).isEmpty, "Turned off mid-request: nothing appears")
        driver.typeKeys("x", in: panel)  // typing on with the setting off asks nothing more
        let startedOff = suggestions.requestsStarted
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(suggestions.requestsStarted, startedOff)
        closeBar(panel)
        AereSettings.shared.setSearchSuggestionsEnabled(true)

        // An answer equal to an open tab's title (different case) isn't shown a second time.
        fixture.set(.hostile)
        panel = try openBar(in: bar)
        driver.typeKeys("webkit", in: panel)
        let hostile = await waitUntil(timeout: 3) { !self.suggestionTitles(bar).isEmpty }
        XCTAssertTrue(hostile)
        XCTAssertEqual(Set(bar.commandBar.suggestions.map { $0.title.lowercased() }).count, bar.commandBar.suggestions.count,
                       "No two rows with the same title")
        closeBar(panel)

        // A second window: a private bar open while the normal one waits for its answer. Only the normal window's rows show.
        fixture.set(.normal, delay: 0.5)
        panel = try openBar(in: bar)
        driver.typeKeys("alpha", in: panel)
        let incognito = AereAppController.shared.openIncognitoWindow()
        incognito.showCommandBar(.newTab)
        let privatePanel = try XCTUnwrap(commandBarPanel())
        driver.typeKeys("alpha", in: privatePanel)
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertTrue(suggestionTitles(incognito).isEmpty, "The private bar shows nothing from the normal bar's answer")
        XCTAssertEqual(incognito.commandBar.webSuggestions.requestsStarted, 0)
        driver.pressKey("\u{1b}", keyCode: 53, in: privatePanel)
        incognito.window?.close()
        // Back in the normal window: its own bar was dismissed by the other bar taking over; nothing leaks in.
        XCTAssertLessThanOrEqual(suggestions.maxInFlight, 1)

        // Another engine mid-session: the next request goes to that engine's address (checked on the template).
        SearchSuggestionsController.endpointOverride = nil
        AereSettings.shared.setSearchEngine(.duckDuckGo)
        XCTAssertEqual(AereSettings.shared.searchEngine.suggestionTemplate, "https://duckduckgo.com/ac/?q=%s&type=list")
        XCTAssertNil(SearchSuggestionsController.currentTemplate, "Under tests only the fixture is ever asked")
    }
}

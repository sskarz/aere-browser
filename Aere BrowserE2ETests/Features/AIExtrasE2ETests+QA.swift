//
//  AIExtrasE2ETests+QA.swift
//  Aere BrowserE2ETests
//
//  (AI extras QA, stream ask-tabs-history) Adversarial tests of the Command Bar answers: parsing edges, calendars, the
//  zero-work rule, hostile titles, closed / deleted targets, History that is long, scale.
//

import AppKit
import XCTest
@testable import Aere_Browser

extension AIExtrasE2ETests {
    // MARK: Parsing and calendars (pure)

    /// Addresses ending in "?", empty / odd text, a very long text, and the time-phrase edges (DST, today's weekday,
    /// "last <weekday>", a Monday-first calendar), all against an injected clock and calendar.
    func testQAParsingAndCalendarEdges() throws {
        let now = pinnedNow
        func parse(_ text: String) -> AnswerQuestion.Parsed { AnswerQuestion.parse(text, now: now, calendar: .current) }
        XCTAssertFalse(parse("https://example.com/search?").isQuestion, "an address is never a question")
        XCTAssertFalse(parse("example.com/a?").isAnswerable)
        for text in ["", "   ", "?", "??", " ? ", "\n"] { XCTAssertFalse(parse(text).isAnswerable, "'\(text)'") }
        XCTAssertFalse(parse("which").isQuestion)
        XCTAssertTrue(parse("which tab").isQuestion)
        XCTAssertEqual(parse("which tab").content, "", "all stop words")
        let long = String(repeating: "flight booking ", count: 140)
        let started = Date()
        let parsedLong = parse(long + "?")
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.2, "a 2,000-character question parses at once")
        XCTAssertLessThanOrEqual(parsedLong.content.split(separator: " ").count, 12)
        // "yesterday" alone: a window and no content (lists the day's newest pages below, never leads).
        let alone = parse("yesterday")
        XCTAssertTrue(alone.hasTime)
        XCTAssertFalse(alone.isQuestion)
        // General knowledge is a question with content words: only tabs / History that match can answer, never a model.
        XCTAssertTrue(parse("what is the capital of France?").isQuestion)

        // Daylight saving: 2026-03-09 00:30 in New York, after the 23-hour day of March 8.
        var ny = Calendar(identifier: .gregorian)
        ny.timeZone = TimeZone(identifier: "America/New_York")!
        let dst = ny.date(from: DateComponents(year: 2026, month: 3, day: 9, hour: 0, minute: 30))!
        let twoDays = TimePhrase.find(in: "2 days ago", now: dst, calendar: ny)!.window
        XCTAssertEqual(ny.dateComponents([.year, .month, .day], from: twoDays.start), DateComponents(year: 2026, month: 3, day: 7), "2 days ago across spring-forward")
        let threeDays = TimePhrase.find(in: "3 days ago", now: dst, calendar: ny)!.window
        XCTAssertEqual(ny.component(.day, from: threeDays.start), 6)
        let yesterday = TimePhrase.find(in: "yesterday", now: dst, calendar: ny)!.window
        XCTAssertEqual(ny.component(.day, from: yesterday.start), 8)
        XCTAssertEqual(yesterday.duration, 23 * 3_600, "the short day is 23 hours")
        // Just after midnight "today" is only the last half hour.
        let today = TimePhrase.find(in: "today", now: dst, calendar: ny)!.window
        XCTAssertTrue(today.contains(dst))

        // Today is a Monday: "on monday" is today, "last monday" a week back.
        let monday = ny.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 12))!
        XCTAssertEqual(ny.component(.weekday, from: monday), 2)
        let onMonday = TimePhrase.find(in: "what did i read on monday", now: monday, calendar: ny)!.window
        XCTAssertTrue(onMonday.contains(monday))
        let lastMonday = TimePhrase.find(in: "the page from last monday", now: monday, calendar: ny)!.window
        XCTAssertEqual(ny.component(.day, from: lastMonday.start), 30)
        XCTAssertEqual(ny.component(.month, from: lastMonday.start), 11)

        // "last week" follows the calendar's first weekday: Sunday-first vs Monday-first differ.
        var sunFirst = ny; sunFirst.firstWeekday = 1
        var monFirst = ny; monFirst.firstWeekday = 2
        let sunday = ny.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 12))!
        let a = TimePhrase.find(in: "last week", now: sunday, calendar: sunFirst)!.window
        let b = TimePhrase.find(in: "last week", now: sunday, calendar: monFirst)!.window
        XCTAssertNotEqual(a.start, b.start, "the locale's first weekday decides what 'last week' is")
        XCTAssertEqual(sunFirst.component(.weekday, from: a.start), 1)
        XCTAssertEqual(monFirst.component(.weekday, from: b.start), 2)
        XCTAssertFalse(a.intersects(sunFirst.dateInterval(of: .weekOfYear, for: sunday)!) && a.end > sunFirst.dateInterval(of: .weekOfYear, for: sunday)!.start)
        // A time phrase at midnight sharp: yesterday ends exactly where today starts.
        let midnight = ny.startOfDay(for: monday)
        let y = TimePhrase.find(in: "yesterday", now: midnight, calendar: ny)!.window
        XCTAssertEqual(y.end, midnight)
    }

    /// Row titles are one safe line.
    func testQARowTitleIsOneSafeLine() {
        XCTAssertEqual(TabsHistoryAnswerEngine.rowTitle("a\nb\tc\u{0}d"), "a b c d")
        XCTAssertEqual(TabsHistoryAnswerEngine.rowTitle("abc\u{202E}def\u{2066}"), "abcdef")
        XCTAssertEqual(TabsHistoryAnswerEngine.rowTitle(String(repeating: "x", count: 5_000)).count, 200)
        XCTAssertEqual(TabsHistoryAnswerEngine.rowTitle("\n\n"), "")
        XCTAssertEqual(TabsHistoryAnswerEngine.rowTitle("<script>alert(1)</script> 🍝"), "<script>alert(1)</script> 🍝")
    }

    // MARK: Zero work

    /// AI off (the default): opening the bar and typing questions starts no answer task, builds no History index, no AI
    /// engine and no embedder; the same with only the feature's own switch off.
    func testQAAIOffDoesNoWork() async throws {
        AIService.lazyOverride = true  // the real app's lazy service (the test host's default is eager)
        let window = askStart(ai: false)
        let ws = try workspace
        _ = try await openTravelAndCookingTabs()
        await openAnswerBar(window)
        let bar = try browser.commandBar
        var calls = 0
        let real = bar.answerProvider
        bar.answerProvider = { text in calls += 1; return await real?(text) }
        bar.answerDebounce = 0
        let embeddedBefore = embedder.embeddedTexts.count
        for text in ["which tab had the flight booking?", "the recipe I read yesterday", "yesterday"] {
            try typeInCommandBar(text)
            try? await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertEqual(calls, 0, "no answer task was started with AI off")
        XCTAssertFalse(ws.historyIndexIsBuilt, "no History index")
        XCTAssertFalse(ai.isActive, "no AI engine")
        XCTAssertEqual(embedder.embeddedTexts.count, embeddedBefore, "nothing embedded")
        XCTAssertEqual(bar.skippedAnswerResults + bar.discardedAnswerResults, 0)
        XCTAssertFalse(bar.suggestions.contains(where: isAnswer))

        // Master on, the feature's switch off: still no task.
        enableAI(features: [.askTabsHistory: false])
        try typeInCommandBar("which tab had the flight booking, then?")
        try? await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(calls, 0)
        // On: one task for that keystroke (and only one).
        enableAI(features: [.askTabsHistory: true])
        try typeInCommandBar("which tab had the flight booking?")
        _ = await waitUntil(timeout: 3) { bar.suggestions.contains(where: self.isAnswer) }
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(ai.fake?.requests.isEmpty ?? true, "retrieval only: no model request was made")
    }

    /// Tab answers need only their own switch: with History search off no History index is built for them.
    func testQATabAnswersBuildNoHistoryIndex() async throws {
        AIService.lazyOverride = true
        let window = askStart(features: [.historySearch: false])
        let ws = try workspace
        _ = try await openTravelAndCookingTabs()
        let rows = try await ask("which tab had the flight booking?", in: window)
        XCTAssertTrue(rows.contains { $0.kind == .tabAnswer })
        XCTAssertFalse(ws.historyIndexIsBuilt, "tab answers use their own embedder, no index")
        XCTAssertTrue(ai.fake?.requests.isEmpty ?? true, "retrieval only: no model request was made")
    }

    // MARK: Hostile text

    /// Titles with bidi controls, newlines, markup, emoji and 5,000 characters render as one short line and answer.
    func testQAHostileTitles() async throws {
        let window = askStart(now: pinnedNow)
        let ws = try workspace
        let hostile = [
            "flight\u{202E}gnikoob booking\nsecond line",
            "<script>alert(1)</script> flight booking",
            "flight booking 🛫✈️ " + String(repeating: "x", count: 5_000),
            "flight\u{0}booking\u{7}bell",
        ]
        let space = try browser.currentSpace
        for (i, title) in hostile.enumerated() {
            let item = ws.openTab(url: answerPage("t\(i)", id: "h\(i)"), in: space, load: false)
            item.title = title
            item.tab?.state.title = title
        }
        try await visit("Hostile history\u{202E}\nflight booking", id: "hh", at: pinnedNow.addingTimeInterval(-3_600))
        try await waitForAnswerVectors(1)
        let rows = try await ask("which tab had the flight booking?", in: window)
        let answers = rows.filter(isAnswer)
        XCTAssertFalse(answers.isEmpty)
        XCTAssertLessThanOrEqual(answers.count, 3)
        for row in answers {
            XCTAssertFalse(row.title.contains { $0 == "\n" || $0 == "\r" || $0 == "\u{202E}" || $0 == "\u{0}" }, "unsafe title: \(row.title.debugDescription)")
            XCTAssertLessThanOrEqual(row.title.count, 200)
            XCTAssertFalse(row.title.isEmpty)
        }
        // The window stays alive and the rows lay out.
        let panel = try XCTUnwrap(commandBarPanel())
        XCTAssertNotNil(driver.findView(identifier: "aere.commandBarResult.0", in: panel))
        try closeAnswerBar()
    }

    // MARK: Races

    /// Return before the answers arrive takes the normal first row, never a late answer; answers that arrive afterwards
    /// are dropped with the bar.
    func testQAReturnBeforeAnswersTakesTheNormalRow() async throws {
        let window = askStart()
        let tabs = try await openTravelAndCookingTabs()
        await openAnswerBar(window)
        let bar = try browser.commandBar
        bar.answerDebounce = 0
        bar.answerDelayForTesting = 0.3
        let selectedBefore = try browser.selectedItemID
        try typeInCommandBar("which tab had the flight booking?")
        XCTAssertFalse(bar.suggestions.contains(where: isAnswer))
        let first = try XCTUnwrap(bar.suggestions.first)
        XCTAssertEqual(first.kind, .search)
        try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
        try? await Task.sleep(for: .milliseconds(700))
        XCTAssertNotEqual(try browser.selectedItemID, tabs.kyoto)
        XCTAssertNotEqual(try browser.selectedItemID, tabs.rome)
        XCTAssertNotEqual(try browser.selectedItemID, selectedBefore, "the search row opened a new tab")
        XCTAssertFalse(bar.isVisible)
        bar.answerDelayForTesting = 0
    }

    /// Arrow-key selection survives answers arriving: the cursor stays on the row the user chose.
    func testQASelectionDoesNotJumpWhenAnswersArrive() async throws {
        let window = askStart()
        _ = try await openTravelAndCookingTabs()
        await openAnswerBar(window)
        let bar = try browser.commandBar
        bar.answerDebounce = 0
        bar.answerDelayForTesting = 0.3
        try typeInCommandBar("which tab had the rome airline tickets?")
        _ = await waitUntil(timeout: 2) { bar.suggestions.count >= 2 }
        XCTAssertFalse(bar.suggestions.contains(where: isAnswer))
        XCTAssertGreaterThanOrEqual(bar.suggestions.count, 2, "\(bar.suggestions.map(\.title))")
        bar.moveSelection(1)
        let chosen = bar.suggestions[bar.selectedIndex]
        _ = await waitUntil(timeout: 3) { bar.suggestions.contains(where: self.isAnswer) }
        XCTAssertTrue(bar.suggestions.contains(where: isAnswer), "answers arrived")
        let now = bar.suggestions[bar.selectedIndex]
        XCTAssertEqual(now.pageURL, chosen.pageURL, "the cursor stays on the page the user chose (its row may become the answer)")
        XCTAssertGreaterThan(bar.selectedIndex, -1)
        bar.answerDelayForTesting = 0
    }

    /// A tab closed (or its Space deleted) after the answer was scored: Return does nothing harmful.
    func testQAAnswerForAGoneTabOrSpaceIsHarmless() async throws {
        let window = askStart()
        let ws = try workspace
        let tabs = try await openTravelAndCookingTabs()
        var rows = try await ask("which tab had the flight booking?", in: window)
        XCTAssertTrue(rows.contains { $0.title == "Kyoto hotel booking" })
        // The asleep tab's Space is deleted while the bar is open.
        let selected = try browser.selectedItemID
        try ws.deleteSpace(tabs.second.id)
        let index = try XCTUnwrap(rows.firstIndex { $0.title == "Kyoto hotel booking" })
        for _ in 0..<index { try browser.commandBar.moveSelection(1) }
        try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(try browser.selectedItemID, selected, "a deleted tab selects nothing")
        XCTAssertNotNil(try browser.window, "no crash")
        // A loaded tab closed while the bar is open.
        rows = try await ask("which tab had the flight booking?", in: window)
        XCTAssertTrue(rows.contains { $0.title == "Rome airline tickets" }, "\(rows.map(\.title))")
        ws.closeItem(tabs.rome)
        let at = try XCTUnwrap(rows.firstIndex { $0.title == "Rome airline tickets" })
        for _ in 0..<at { try browser.commandBar.moveSelection(1) }
        try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertNotEqual(try browser.selectedItemID, tabs.rome)
        // Asking again no longer lists either.
        rows = try await ask("which tab had the flight booking, now?", in: window, expectAnswers: false)
        XCTAssertFalse(rows.contains { $0.kind == .tabAnswer || $0.kind == .tab }, "closed / deleted tabs are not tab rows: \(rows.map(\.title))")
        // The closed tab's page is still in History, which may answer.
    }

    /// A page deleted from History while the bar is open: the row can still be committed; the next question no longer finds it.
    func testQAHistoryClearedWhileTheBarIsOpen() async throws {
        let window = askStart(now: pinnedNow)
        let ws = try workspace
        try await visit("Chicken curry recipe", id: "curry", at: pinnedNow.addingTimeInterval(-86_400))
        try await waitForAnswerVectors(1)
        var rows = try await ask("the recipe I read yesterday", in: window)
        XCTAssertTrue(rows.contains { $0.kind == .historyAnswer && $0.title == "Chicken curry recipe" }, "\(rows.map(\.title))")
        let store = try XCTUnwrap(AereAppController.shared.store)
        _ = await store.deleteHistory(profileID: try askProfile, since: nil)
        rows = try await ask("the recipe I read yesterday, again", in: window, expectAnswers: false)
        XCTAssertFalse(rows.contains { $0.kind == .historyAnswer }, "\(rows.map(\.title))")
        try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertNotNil(try browser.window)
    }

    // MARK: Profiles and windows

    /// The Work profile's window context only ever sees its own tabs and History; an incognito window open at the same
    /// time gets no rows and its tabs / History stay out of the normal window's answers.
    func testQAProfilesAndIncognitoAtTheSameTime() async throws {
        let window = askStart(now: pinnedNow)
        let ws = try workspace
        _ = try await openTravelAndCookingTabs()
        let work = try makeWorkSpace(in: browser)
        let workTab = ws.openTab(url: answerPage("Flight booking for work", id: "work"), in: work.1, load: false)
        workTab.title = "Flight booking for work"
        workTab.tab?.state.title = "Flight booking for work"
        try await visit("Work flight booking invoice", id: "wh", at: pinnedNow.addingTimeInterval(-3_600), profile: work.0.id)
        try await waitForAnswerVectors(1)
        let incognito = AereAppController.shared.openIncognitoWindow()
        _ = incognito.openTab(url: answerPage("Flight booking incognito secret", id: "inc"))
        let incWindow = try XCTUnwrap(incognito.window)
        try await openAnswerBar(incWindow)
        try typeInCommandBar("which tab had the flight booking?")
        try? await Task.sleep(for: .milliseconds(400))
        XCTAssertFalse(incognito.commandBar.suggestions.contains(where: isAnswer))
        incWindow.close()
        try? await Task.sleep(for: .milliseconds(100))

        let rows = try await ask("which tab had the flight booking?", in: window)
        let titles = rows.map(\.title)
        XCTAssertTrue(rows.contains { $0.kind == .tabAnswer }, "\(titles)")
        XCTAssertFalse(titles.contains { $0.contains("work") || $0.contains("Work") || $0.contains("incognito") }, "\(titles)")
        try closeAnswerBar()
        // Switch to the Work Space: now only the work profile's tab and History answer.
        try browser.switchToSpace(work.1.id)
        let workRows = try await ask("which tab had the flight booking?", in: window)
        let workTitles = workRows.filter(isAnswer).map(\.title)
        XCTAssertTrue(workTitles.contains("Flight booking for work"), "\(workTitles)")
        XCTAssertFalse(workTitles.contains("Rome airline tickets") || workTitles.contains("Kyoto hotel booking"), "\(workTitles)")
    }

    // MARK: Scale

    /// 300 open tabs and 5,000 History rows: the first rows never wait, scoring is measured, and a time phrase still finds
    /// yesterday's low-frecency page among thousands of older, higher-ranked ones.
    func testQAScaleThreeHundredTabsFiveThousandHistoryRows() async throws {
        let now = pinnedNow
        let window = askStart(now: now)
        let ws = try workspace
        let space = try browser.currentSpace
        ws.performBatch {
            for i in 0..<300 {
                let item = ws.openTab(url: URL(string: "https://example.com/page\(i)")!, in: space, load: false)
                let title = i == 150 ? "Rome airline tickets" : "Generic page number \(i)"
                item.title = title
                item.tab?.state.title = title
            }
        }
        let store = try XCTUnwrap(AereAppController.shared.store)
        let profile = try askProfile
        let calendar = Calendar.current
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now)!
        for i in 0..<5_000 {
            let date = now.addingTimeInterval(-86_400 * Double(2 + i % 60) - Double(i))
            // Many visits make older recipes rank high by frecency.
            for _ in 0..<(i < 200 ? 3 : 1) { store.recordVisit(profileID: profile, url: URL(string: "https://old.example.com/recipe/\(i)")!, title: "Old recipe page \(i)", at: date) }
        }
        store.recordVisit(profileID: profile, url: URL(string: "https://new.example.com/curry")!, title: "Yesterday curry recipe", at: yesterday)
        let count = await waitUntilAsync(timeout: 30) { await store.historyCount() >= 5_001 }
        XCTAssertTrue(count, "history seeded")

        await openAnswerBar(window)
        let bar = try browser.commandBar
        bar.answerBudget = 5
        bar.answerDebounce = 0
        var started = Date()
        try typeInCommandBar("which tab had the rome airline tickets?")
        let firstRows = Date().timeIntervalSince(started)
        XCTAssertFalse(bar.suggestions.isEmpty)
        started = Date()
        let arrived = await waitUntil(timeout: 20) { bar.suggestions.contains { $0.kind == .tabAnswer } }
        let scoring = Date().timeIntervalSince(started)
        XCTAssertTrue(arrived, "tab answer among 300 tabs")
        print("AIEXTRAS-METRIC scale300tabs firstRowsMs=\(Int(firstRows * 1000)) firstAnswerMs=\(Int(scoring * 1000)) tabsConsidered=300")
        XCTAssertLessThan(firstRows, 0.25, "the rows never wait for scoring")
        XCTAssertEqual(bar.suggestions.first { $0.kind == .tabAnswer }?.title, "Rome airline tickets")

        started = Date()
        try typeInCommandBar("the recipe I read yesterday")
        let history = await waitUntil(timeout: 20) { bar.suggestions.contains { $0.kind == .historyAnswer } }
        print("AIEXTRAS-METRIC scale5000history windowedAnswerMs=\(Int(Date().timeIntervalSince(started) * 1000))")
        XCTAssertTrue(history, "yesterday's page found among 5,000 older rows: \(bar.suggestions.map(\.title))")
        XCTAssertTrue(bar.suggestions.contains { $0.title == "Yesterday curry recipe" })
    }
}

//
//  AIExtrasE2ETests.swift
//  Aere BrowserE2ETests
//
//  (AI extras, docs/features/m16-ai-extras.md) Command Bar answers about tabs and History, Tidy Downloads. Tidy Tab
//  Titles live in TidyTabsE2ETests+Titles.swift, the Peek summary in PageAIE2ETests, queue deadlines in
//  AIFoundationE2ETests. Each stream keeps its static hooks reset in `resetAIExtrasHooks()`.
//

import AppKit
import WebKit
import XCTest
@testable import Aere_Browser

@MainActor
final class AIExtrasE2ETests: AereE2ETestCase {
    override func tearDownWithError() throws {
        resetAIExtrasHooks()
        try super.tearDownWithError()
    }

    /// Resets every static hook the AI extras tests set (add yours here).
    func resetAIExtrasHooks() {
        // MARK: ask-tabs-history hooks
        TabsHistoryAnswerEngine.nowOverride = nil
        HistoryVectorIndex.embedderOverride = nil
        AIService.lazyOverride = nil

        // MARK: tidy-downloads hooks
        DownloadTidier.modelTimeout = 20
        AereSettings.shared.setAskWhereToSaveDownloads(false)
    }

    // MARK: - Command Bar answers about tabs and History (stream ask-tabs-history)

    var embedder = FakePageEmbedder()

    /// 2026-12-09 15:00 local (a Wednesday): the "now" of the time-phrase tests.
    var pinnedNow: Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 15, minute: 0))!
    }

    func askStart(ai: Bool = true, features: [AIFeature: Bool] = [:], now: Date? = nil) -> NSWindow {
        embedder = FakePageEmbedder()
        embedder.synonyms = [
            "flight": "travelword", "flights": "travelword", "booking": "travelword", "airline": "travelword",
            "ticket": "travelword", "rome": "travelword", "kyoto": "travelword", "hotel": "travelword",
            "noodle": "cookword", "recipe": "cookword", "dinner": "cookword", "supper": "cookword", "curry": "cookword",
            "pasta": "cookword", "weeknight": "cookword",
            "github": "codeword", "issue": "codeword", "swift": "codeword", "bug": "codeword",
        ]
        HistoryVectorIndex.embedderOverride = embedder
        TabsHistoryAnswerEngine.nowOverride = now
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        if ai { enableAI(features: features) }
        return window
    }

    var askProfile: UUID { get throws { try browser.currentSpace.profileID } }

    func answerPage(_ title: String, id: String) -> URL {
        let encoded = title.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!
        return fixtureURL("/page-a?title=\(encoded)&id=\(id)")
    }

    /// Visits a (fixture) page in History at `date`, indexed by meaning the way a visit would be.
    @discardableResult
    func visit(_ title: String, id: String, at date: Date, profile: UUID? = nil) async throws -> URL {
        let store = try XCTUnwrap(AereAppController.shared.store)
        let profile = try profile ?? askProfile
        let url = answerPage(title, id: id)
        store.recordVisit(profileID: profile, url: url, title: title, at: date)
        try workspace.historyIndex?.noteVisit(profileID: profile, url: url, title: title, tab: nil, itemID: nil)
        return url
    }

    func waitForAnswerVectors(_ count: Int) async throws {
        let store = try XCTUnwrap(AereAppController.shared.store)
        let done = await waitUntilAsync(timeout: 8) {
            let vectors = await store.pageVectorCount()
            let history = await store.historyCount()
            return vectors >= count && history >= count
        }
        XCTAssertTrue(done, "history indexed")
    }

    func openAnswerBar(_ window: NSWindow) async {
        if commandBarPanel() != nil { return }
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, in: window))
        _ = await waitUntil { self.commandBarPanel() != nil }
        // A loaded test machine can be slower than the 150 ms budget (the budget has its own test below).
        (try? browser.commandBar)?.answerBudget = 1.0
    }

    func isAnswer(_ suggestion: CommandBarSuggestion) -> Bool { suggestion.kind == .tabAnswer || suggestion.kind == .historyAnswer }

    /// Types `text` and returns the rows once answers have had time to arrive (`expectAnswers`: waits for them).
    @discardableResult
    func ask(_ text: String, in window: NSWindow, expectAnswers: Bool = true) async throws -> [CommandBarSuggestion] {
        await openAnswerBar(window)
        try typeInCommandBar(text)
        let bar = try browser.commandBar
        if expectAnswers {
            _ = await waitUntil(timeout: 3) { bar.suggestions.contains { self.isAnswer($0) } }
        } else {
            try? await Task.sleep(for: .milliseconds(450))
        }
        try? await Task.sleep(for: .milliseconds(150))
        return bar.suggestions
    }

    func rowHelp(_ index: Int) throws -> String? {
        let panel = try XCTUnwrap(commandBarPanel())
        return driver.findView(identifier: "aere.commandBarResult.\(index)", in: panel)?.accessibilityHelp()
    }

    func closeAnswerBar() throws {
        try browser.commandBar.dismiss()
    }

    /// Opens tabs: two loaded ones (Today, current Space), an asleep one in a second Space.
    func openTravelAndCookingTabs() async throws -> (rome: UUID, noodle: UUID, kyoto: UUID, second: Space) {
        let rome = try await openTabAndWait(answerPage("Rome airline tickets", id: "rome"))
        let noodle = try await openTabAndWait(answerPage("Weeknight noodle dinner", id: "noodle"))
        let second = try workspace.createSpace(name: "Trips", theme: .blue, profileID: try askProfile)
        let kyoto = try workspace.openTab(url: answerPage("Kyoto hotel booking", id: "kyoto"), in: second, load: false)
        kyoto.title = "Kyoto hotel booking"
        kyoto.tab?.state.title = "Kyoto hotel booking"
        let romeID = try XCTUnwrap(workspace.items.values.first { $0.tab === rome }?.id)
        let noodleID = try XCTUnwrap(workspace.items.values.first { $0.tab === noodle }?.id)
        return (romeID, noodleID, kyoto.id, second)
    }

    // MARK: Pure parsing

    /// Time phrases map to visit windows (a fixed Wednesday 15:00), question shapes are told from bare searches, and the
    /// content words are what is left.
    func testTimePhrasesAndQuestionShapes() {
        let now = pinnedNow
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: today)! }
        func window(_ text: String) -> DateInterval? { AnswerQuestion.parse(text, now: now, calendar: calendar).window }

        XCTAssertEqual(window("the recipe I read yesterday"), DateInterval(start: day(-1), end: day(0)))
        XCTAssertEqual(window("flights today"), DateInterval(start: day(0), end: day(1)))
        XCTAssertEqual(window("3 days ago"), DateInterval(start: day(-3), end: day(-2)))
        XCTAssertEqual(window("an article two days ago"), DateInterval(start: day(-2), end: day(-1)))
        XCTAssertEqual(window("last night")?.start, calendar.date(byAdding: .hour, value: -6, to: today))
        XCTAssertEqual(window("last night")?.end, calendar.date(byAdding: .hour, value: 6, to: today))
        XCTAssertEqual(window("this morning"), DateInterval(start: today, end: calendar.date(byAdding: .hour, value: 12, to: today)!))
        XCTAssertEqual(window("in the last 2 weeks")?.start, now.addingTimeInterval(-14 * 86_400))
        XCTAssertEqual(window("in the last 2 weeks")?.end, now)
        let lastWeek = try? XCTUnwrap(window("github issue from last week"))
        XCTAssertEqual(lastWeek?.duration ?? 0, 7 * 86_400, accuracy: 3_700)
        XCTAssertTrue(lastWeek?.end ?? .distantFuture <= calendar.dateInterval(of: .weekOfYear, for: now)!.start.addingTimeInterval(1))
        let thisWeek = window("this week")
        XCTAssertEqual(thisWeek?.start, calendar.dateInterval(of: .weekOfYear, for: now)?.start)
        // "on monday": the most recent Monday before today (the pinned day is a Wednesday).
        let monday = window("the invoice on Monday")
        XCTAssertEqual(calendar.component(.weekday, from: monday!.start), 2)
        XCTAssertEqual(monday, DateInterval(start: day(-2), end: day(-1)))
        XCTAssertNil(window("which tab had the flight booking"))

        let question = AnswerQuestion.parse("Which tab had the flight booking?", now: now, calendar: calendar)
        XCTAssertTrue(question.isQuestion)
        XCTAssertEqual(question.content, "flight booking")
        let iRead = AnswerQuestion.parse("the recipe I read yesterday", now: now, calendar: calendar)
        XCTAssertTrue(iRead.isQuestion)
        XCTAssertEqual(iRead.content, "recipe")
        XCTAssertEqual(iRead.timePhrase, "yesterday")
        let timeOnly = AnswerQuestion.parse("github issue from last week", now: now, calendar: calendar)
        XCTAssertFalse(timeOnly.isQuestion, "a time phrase alone is not a question")
        XCTAssertTrue(timeOnly.isAnswerable)
        XCTAssertEqual(timeOnly.content, "github issue")
        let plain = AnswerQuestion.parse("flight booking", now: now, calendar: calendar)
        XCTAssertFalse(plain.isAnswerable, "a plain search is not answered")
        XCTAssertFalse(AnswerQuestion.parse("flights?", now: now, calendar: calendar).isQuestion, "one word is a search")
        XCTAssertFalse(AnswerQuestion.parse("example.com/flights", now: now, calendar: calendar).isAnswerable)
        XCTAssertTrue(AnswerQuestion.parse("what was the weather", now: now, calendar: calendar).isQuestion)
        XCTAssertEqual(AnswerQuestion.parse("what did I read yesterday?", now: now, calendar: calendar).content, "")
    }


    // MARK: Tabs

    /// A question finds open tabs by meaning (loaded, and asleep in another Space without waking), the answers come right
    /// under the search (which stays first and picked, 2026-12-21), Return on one switches to it (Space included), rows are marked, ≤ 3, and another profile's tab never shows.
    func testQuestionFindsTabsByMeaningAndSwitches() async throws {
        let window = askStart()
        let tabs = try await openTravelAndCookingTabs()
        let work = try makeWorkSpace(in: browser)
        let otherProfile = try workspace.openTab(url: answerPage("Flight booking for work", id: "work"), in: work.1, load: false)
        otherProfile.title = "Flight booking for work"
        otherProfile.tab?.state.title = "Flight booking for work"
        let kyotoItem = try XCTUnwrap(workspace.items[tabs.kyoto])
        XCTAssertFalse(try XCTUnwrap(kyotoItem.tab).isLoaded, "the asleep tab starts unloaded")

        let rows = try await ask("which tab had the flight booking?", in: window)
        let answers = rows.filter(isAnswer)
        XCTAssertEqual(rows.first?.kind, .search, "the typed question is searched first: \(rows.map(\.title))")
        XCTAssertEqual(try browser.commandBar.selectedIndex, 0, "late answers never move the cursor off the search")
        XCTAssertEqual(rows.dropFirst().first?.kind, .tabAnswer, "a clear question's answer is right under it: \(rows.map(\.title))")
        XCTAssertEqual(Set(answers.map(\.title)), ["Rome airline tickets", "Kyoto hotel booking"], "\(answers.map(\.title))")
        XCTAssertLessThanOrEqual(answers.count, 3)
        XCTAssertFalse(rows.contains { $0.title.contains("noodle") }, "no unrelated tab")
        XCTAssertFalse(rows.contains { $0.title == "Flight booking for work" }, "another profile's tab is never shown")
        XCTAssertEqual(try rowHelp(1), "answer.tab")
        let kyoto = try XCTUnwrap(answers.first { $0.title == "Kyoto hotel booking" })
        XCTAssertEqual(kyoto.subtitle, "Open tab · Trips")
        XCTAssertEqual(try XCTUnwrap(answers.first { $0.title == "Rome airline tickets" }).subtitle, "Open tab · \(try browser.currentSpace.name)")
        XCTAssertFalse(try XCTUnwrap(kyotoItem.tab).isLoaded, "Answering never woke the asleep tab")

        // Return on the asleep tab's row switches Space and selects it.
        let index = try XCTUnwrap(rows.firstIndex { $0.title == "Kyoto hotel booking" })
        for _ in 0..<index { try browser.commandBar.moveSelection(1) }
        try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
        let switched = await waitUntil { (try? self.browser.currentSpaceID) == tabs.second.id && (try? self.browser.selectedItemID) == tabs.kyoto }
        XCTAssertTrue(switched, "Return switches to the tab's Space and selects it")
    }

    /// Normal matches keep their place: a plain search, an address, an exact tab match and a question nothing answers keep
    /// their first row; a time-phrase search puts answers below the normal rows.
    func testNormalMatchesKeepTheirFirstRow() async throws {
        let window = askStart()
        _ = try await openTravelAndCookingTabs()
        var rows = try await ask("flight booking", in: window, expectAnswers: false)
        XCTAssertFalse(rows.contains(where: isAnswer), "a plain search is not a question")
        XCTAssertEqual(rows.first?.kind, .search)
        rows = try await ask("example.com/flight-booking", in: window, expectAnswers: false)
        XCTAssertEqual(rows.first?.kind, .address)
        XCTAssertFalse(rows.contains(where: isAnswer))
        rows = try await ask("airline", in: window, expectAnswers: false)
        XCTAssertTrue(rows.contains { $0.kind == .tab && $0.title == "Rome airline tickets" }, "\(rows.map(\.title))")
        XCTAssertFalse(rows.contains(where: isAnswer))
        rows = try await ask("what is the weather in paris?", in: window, expectAnswers: false)
        XCTAssertEqual(rows.first?.kind, .search, "nothing answers it: the normal first row stays")
        XCTAssertFalse(rows.contains(where: isAnswer))
        // A time phrase without a question: the answer is there, below the web search.
        rows = try await ask("flight booking from last week", in: window)
        XCTAssertEqual(rows.first?.kind, .search, "\(rows.map { "\($0.kind):\($0.title)" })")
        XCTAssertTrue(rows.dropFirst().contains { $0.kind == .tabAnswer })
    }

    /// An answer is never shown twice: a tab the bar already lists, or a page both open and in History, appears once.
    func testAnswersAreNotDuplicated() {
        let tab = UUID()
        let entry = CommandBarSuggestion.Entry(id: tab, kind: .tab, title: "Rome airline tickets", url: URL(string: "https://example.com/rome"))
        let answer = CommandBarSuggestion(kind: .tabAnswer, title: "Rome airline tickets", subtitle: "Open tab", action: .switchTab(tab),
                                          pageURL: entry.url)
        let past = CommandBarSuggestion(kind: .historyAnswer, title: "Old", subtitle: "History", action: .open(URL(string: "https://example.com/old")!),
                                        pageURL: URL(string: "https://example.com/old"))
        // The bar lists the tab for the text "rome": a quiet answer for the same tab is dropped, the other stays.
        let quiet = CommandBarSuggestion.suggestions(for: "rome airline", entries: [entry], spaces: [], history: [], searchTemplate: "https://x.test/?q=%s",
                                                     answers: TabsHistoryAnswers(rows: [answer, past], leads: false))
        XCTAssertEqual(quiet.filter { $0.kind == .tab }.count, 1)
        XCTAssertFalse(quiet.contains { $0.kind == .tabAnswer })
        XCTAssertTrue(quiet.contains { $0.kind == .historyAnswer })
        // A plain history row of the same page as a quiet answer is replaced by the answer (it knows the visit time).
        let hit = HistoryHit(url: URL(string: "https://example.com/old")!, title: "Old", visitCount: 1, lastVisitAt: Date(), frecency: 1)
        let replaced = CommandBarSuggestion.suggestions(for: "old", entries: [], spaces: [], history: [hit], searchTemplate: "https://x.test/?q=%s",
                                                        answers: TabsHistoryAnswers(rows: [past], leads: false))
        XCTAssertEqual(replaced.filter { $0.pageURL == past.pageURL }.map(\.kind), [.historyAnswer])
        // A leading answer replaces the tab row (and a history row of the same page).
        let history = [HistoryHit(url: URL(string: "https://example.com/old")!, title: "Old", visitCount: 1, lastVisitAt: Date(), frecency: 1)]
        let leading = CommandBarSuggestion.suggestions(for: "rome airline", entries: [entry], spaces: [], history: history,
                                                       searchTemplate: "https://x.test/?q=%s",
                                                       answers: TabsHistoryAnswers(rows: [answer, past], leads: true))
        XCTAssertEqual(leading.prefix(2).map(\.kind), [.search, .tabAnswer], "\(leading.map(\.kind))")
        XCTAssertEqual(leading.filter { $0.kind == .tab || $0.kind == .history }.count, 0, "\(leading.map(\.kind))")
        XCTAssertEqual(leading.filter { $0.pageURL == entry.url }.count, 1)
    }

    // MARK: History

    /// Time phrases limit History answers to the visit window; by-meaning and text matches, the row's subtitle says when and
    /// where; Return opens the page; incognito / another profile never show.
    func testHistoryAnswersWithTimePhrases() async throws {
        let now = pinnedNow
        let window = askStart(now: now)
        let calendar = Calendar.current
        func at(_ days: Int, _ hour: Int, _ minute: Int) -> Date {
            calendar.date(bySettingHour: hour, minute: minute, second: 0, of: calendar.date(byAdding: .day, value: days, to: now)!)!
        }
        let yesterdayCurry = try await visit("Chicken curry recipe", id: "curry", at: at(-1, 14, 5))
        try await visit("Pasta recipe", id: "pasta", at: at(-3, 19, 0))
        try await visit("Weeknight noodle supper", id: "noodle", at: at(-1, 9, 30))
        try await visit("Swift bug report on github", id: "bug", at: at(-8, 11, 0))
        try await visit("Late night swift issue", id: "late", at: at(-1, 23, 10))
        let other = try workspace.createProfileWithSpace(name: "Other")
        try await visit("Other profile recipe", id: "other", at: at(-1, 10, 0), profile: other.profile.id)
        try await waitForAnswerVectors(6)

        var rows = try await ask("the recipe I read yesterday", in: window)
        var answers = rows.filter(isAnswer)
        XCTAssertEqual(rows.prefix(2).map(\.kind), [.search, .historyAnswer], "\(rows.map { "\($0.kind):\($0.title)" })")
        XCTAssertTrue(answers.contains { $0.title == "Chicken curry recipe" })
        XCTAssertFalse(answers.contains { $0.title == "Pasta recipe" }, "three days ago is outside yesterday")
        XCTAssertFalse(answers.contains { $0.title == "Other profile recipe" }, "another profile's History is never shown")
        let curry = try XCTUnwrap(answers.first { $0.title == "Chicken curry recipe" })
        XCTAssertTrue(curry.subtitle.hasPrefix("History · yesterday 14:05 · "), curry.subtitle)
        XCTAssertEqual(try rowHelp(try XCTUnwrap(rows.firstIndex(of: curry))), "answer.history")
        XCTAssertTrue(answers.contains { $0.title == "Weeknight noodle supper" }, "found by meaning: \(answers.map(\.title))")

        rows = try await ask("recipe 3 days ago", in: window)
        answers = rows.filter(isAnswer)
        XCTAssertEqual(answers.map(\.title), ["Pasta recipe"], "\(answers.map(\.title))")

        rows = try await ask("github issue from last week", in: window)
        XCTAssertTrue(rows.filter(isAnswer).contains { $0.title == "Swift bug report on github" }, "\(rows.map(\.title))")
        XCTAssertFalse(rows.filter(isAnswer).contains { $0.title == "Pasta recipe" }, "outside last week")

        rows = try await ask("what did I read last night?", in: window)
        XCTAssertEqual(rows.filter(isAnswer).map(\.title), ["Late night swift issue"], "last night = yesterday 18:00 to 06:00")

        rows = try await ask("what did I read yesterday?", in: window)
        let all = rows.filter(isAnswer).map(\.title)
        XCTAssertEqual(all.count, 3, "a question with only a time phrase lists the newest pages of that day: \(all)")
        XCTAssertEqual(all.first, "Late night swift issue", "newest first")
        XCTAssertFalse(all.contains("Pasta recipe"))

        // Return on a history answer opens the page.
        rows = try await ask("the recipe I read yesterday", in: window)
        let index = try XCTUnwrap(rows.firstIndex { $0.title == "Chicken curry recipe" })
        for _ in 0..<index { try browser.commandBar.moveSelection(1) }
        try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
        let opened = await waitUntil { (try? self.browser.selectedTab?.state.url?.query)?.contains("id=curry") == true }
        XCTAssertTrue(opened, "Return opens \(yesterdayCurry)")
    }

    // MARK: Gates

    /// Master switch, the feature's switch, History search and incognito.
    func testSwitchesAndIncognito() async throws {
        let window = askStart(now: pinnedNow)
        _ = try await openTravelAndCookingTabs()
        try await visit("Hotel booking confirmation", id: "hotel", at: pinnedNow.addingTimeInterval(-3_600))
        try await waitForAnswerVectors(1)
        var rows = try await ask("which tab had the flight booking?", in: window)
        XCTAssertTrue(rows.contains { $0.kind == .tabAnswer })
        XCTAssertTrue(rows.contains { $0.kind == .historyAnswer }, "\(rows.map { "\($0.kind):\($0.title)" })")

        enableAI(features: [.historySearch: false])
        rows = try await ask("which tab had the flight booking please?", in: window)
        XCTAssertTrue(rows.contains { $0.kind == .tabAnswer }, "tab answers don't need History search")
        XCTAssertFalse(rows.contains { $0.kind == .historyAnswer }, "History answers need History search")

        enableAI(features: [.historySearch: true, .askTabsHistory: false])
        rows = try await ask("which tab had the flight booking, then?", in: window, expectAnswers: false)
        XCTAssertFalse(rows.contains(where: isAnswer), "its own switch off: no answers")

        enableAI(features: [.askTabsHistory: true])
        AereSettings.shared.setAIEnabled(false)
        rows = try await ask("which tab had the flight booking, then, again?", in: window, expectAnswers: false)
        XCTAssertFalse(rows.contains(where: isAnswer), "AI off: no answers")

        // Incognito windows have no provider at all.
        AereSettings.shared.setAIEnabled(true)
        let incognito = AereAppController.shared.openIncognitoWindow()
        XCTAssertNil(incognito.commandBar.answerProvider)
        _ = incognito.openTab(url: answerPage("Flight booking incognito", id: "inc"))
        let incWindow = try XCTUnwrap(incognito.window)
        await openAnswerBar(incWindow)
        try typeInCommandBar("which tab had the flight booking?")
        try? await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(incognito.commandBar.suggestions.contains(where: isAnswer), "no answers in incognito")
        incWindow.close()
    }

    // MARK: Typing

    /// First rows never wait for answers; answers made for older text are dropped; past the budget they are skipped; vectors of tab
    /// titles are embedded once.
    func testTypingNeverWaitsAndStaleAnswersAreDropped() async throws {
        // History search off: the History index embeds nothing, so every embedded text below is the answers' own.
        let window = askStart(features: [.historySearch: false])
        _ = try await openTravelAndCookingTabs()
        await openAnswerBar(window)
        let bar = try browser.commandBar
        bar.answerBudget = 1.0
        bar.answerDebounce = 0

        // Baseline: the same keystroke without an answer provider.
        let provider = bar.answerProvider
        bar.answerProvider = nil
        var started = Date()
        try typeInCommandBar("which tab had the flight booking?")
        let without = Date().timeIntervalSince(started)
        XCTAssertFalse(bar.suggestions.isEmpty)
        bar.answerProvider = provider
        bar.answerDelayForTesting = 0.3
        started = Date()
        try typeInCommandBar("which tab had the flight booking!?")
        let with = Date().timeIntervalSince(started)
        let immediate = bar.suggestions
        XCTAssertFalse(immediate.isEmpty, "the first rows are there at once")
        XCTAssertFalse(immediate.contains(where: isAnswer), "answers are slower than the rows")
        print("AIEXTRAS-METRIC keystrokeToRowsMs without=\(Int(without * 1000)) withAnswers=\(Int(with * 1000)) (answer work delayed 300 ms)")
        XCTAssertLessThan(with - without, 0.1, "answer work does not run on the keystroke")
        _ = await waitUntil(timeout: 3) { bar.suggestions.contains(where: self.isAnswer) }
        XCTAssertTrue(bar.suggestions.contains { $0.title == "Rome airline tickets" && $0.kind == .tabAnswer })

        // Stale: type again while the first answer is still being made; the old text's answer never appears.
        bar.answerDelayForTesting = 0.2
        let discardedBefore = bar.discardedAnswerResults
        try typeInCommandBar("which tab had the flight booking, i forgot?")
        try? await Task.sleep(for: .milliseconds(60))
        bar.answerDelayForTesting = 0
        try typeInCommandBar("which tab had the noodle dinner?")
        var sawStale = false
        let end = Date().addingTimeInterval(0.8)
        while Date() < end {
            if bar.suggestions.contains(where: { $0.kind == .tabAnswer && $0.title == "Rome airline tickets" }) { sawStale = true }
            try? await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertFalse(sawStale, "a stale answer was shown")
        XCTAssertTrue(bar.suggestions.contains { $0.kind == .tabAnswer && $0.title == "Weeknight noodle dinner" })
        XCTAssertGreaterThan(bar.discardedAnswerResults, discardedBefore)

        // Past the budget: skipped, the rows stay as they are.
        bar.answerBudget = 0.05
        bar.answerDelayForTesting = 0.4
        let skippedBefore = bar.skippedAnswerResults
        try typeInCommandBar("which tab had the rome airline tickets?")
        try? await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(bar.skippedAnswerResults, skippedBefore + 1)
        XCTAssertFalse(bar.suggestions.contains(where: isAnswer))
        bar.answerDelayForTesting = 0

        // Cache: every tab text was embedded once across all those questions.
        let texts = embedder.embeddedTexts
        XCTAssertEqual(texts.filter { $0.contains("Rome airline tickets") }.count, 1, "\(texts)")
        XCTAssertEqual(texts.filter { $0 == "Kyoto hotel booking page" }.count, 1, "\(texts)")
        XCTAssertEqual(texts.filter { $0.contains("Weeknight noodle dinner") }.count, 1)
    }

}

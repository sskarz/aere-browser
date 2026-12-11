//
//  RealAIExtrasE2ETests.swift
//  Aere BrowserE2ETests
//
//  (#1416, 2026-12-10, rule 5 in docs/development.md) Opt-in: the AI extras that had only ever run on fakes, on the REAL
//  on-device model and embedder, with small everyday inputs. Invented titles and file names only. Prints
//  `REAL-EXTRAS` lines (counts and invented strings) and fails when a feature would mostly be wrong.
//
//      tools/e2e.sh --slot 6 --real-ai -only-testing:"Aere BrowserE2ETests/RealAIExtrasE2ETests"
//

import Foundation
import XCTest
@testable import Aere_Browser

@MainActor
final class RealAIExtrasE2ETests: AereE2ETestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERE_REAL_AI"] == "1",
                          "The real model is opt-in: tools/e2e.sh --real-ai (sets TEST_RUNNER_AERE_REAL_AI=1)")
    }

    private func log(_ line: String) { print("REAL-EXTRAS \(line)") }

    // MARK: Command Bar answers

    /// Twelve open tabs of an ordinary day; questions a person would type, each with the tab it means (nil: none of them).
    private let tabs: [(String, String)] = [
        ("Pasta carbonara recipe with guanciale", "https://food.example/carbonara"),
        ("Flights to Lisbon in May", "https://air.example/search/lisbon"),
        ("Pull request #482: fix login redirect", "https://code.example/acme/app/pull/482"),
        ("Quarterly budget spreadsheet", "https://sheets.example/d/budget-q3"),
        ("Best noise cancelling headphones 2026", "https://reviews.example/headphones"),
        ("Electricity bill October", "https://power.example/account/bills"),
        ("Swift concurrency: actors explained", "https://docs.example/swift/actors"),
        ("Weather forecast for the weekend", "https://weather.example/forecast"),
        ("Hotel near the Pantheon in Rome", "https://stay.example/rome/pantheon"),
        ("Team standup notes", "https://notes.example/standup"),
        ("Running shoes sale", "https://shoes.example/sale/running"),
        ("Tax return deadline and forms", "https://tax.example/deadlines"),
    ]
    private let questions: [(String, Int?)] = [
        ("which tab had the pasta recipe", 0), ("where's the flight to lisbon", 1), ("find the pull request", 2),
        ("what was the budget sheet", 3), ("which tab had the headphones", 4), ("where's my electricity bill", 5),
        ("find the swift actors page", 6), ("which tab had the weather", 7), ("where's the rome hotel", 8),
        ("find the running shoes", 10), ("where are the tax forms", 11), ("which tab was about cooking dinner", 0),
        ("where's the trip booking", nil), ("which tab had the dentist appointment", nil), ("find the car insurance quote", nil),
    ]

    /// Ranks the open tabs for each question with the real embedder, through the same scoring the Command Bar uses.
    func testCommandBarAnswersRankTheRightTab() async throws {
        let embedder = NLPageEmbedder()
        try XCTSkipUnless(embedder.status == .ready, "embedding assets not installed (never requested here)")
        let ids = tabs.map { _ in UUID() }
        let items = tabs.enumerated().map { (id: ids[$0.offset], text: HistoryIndexText.titleText(title: $0.element.0, url: URL(string: $0.element.1)!)) }
        let minimum = embedder.minimumScore
        let confidentAt = minimum + (1 - minimum) * TabsHistoryAnswerEngine.confidenceShare
        var first = 0, inShown = 0, answerable = 0, strayLeads = 0, strays = 0, rightLeads = 0
        for (question, expected) in questions {
            let parsed = AnswerQuestion.parse(question, now: Date())
            let scored = TabsHistoryAnswerEngine.score(items: items, query: parsed.content, embedder: embedder,
                                                       cache: AnswerVectorCache(), minimum: minimum)
            let best = scored.first?.score ?? 0
            let shown = scored.filter { $0.score >= best - TabsHistoryAnswerEngine.scoreWindow }.prefix(TabsHistoryAnswerEngine.maxRows)
            let leads = parsed.isQuestion && best >= confidentAt
            let top = scored.first.flatMap { hit in ids.firstIndex(of: hit.id) }
            log("answer q=\"\(question)\" content=\"\(parsed.content)\" expected=\(expected.map(String.init) ?? "none") top=\(top.map(String.init) ?? "-") best=\(String(format: "%.3f", best)) leads=\(leads) shown=\(shown.count)")
            if let expected {
                answerable += 1
                if top == expected { first += 1; if leads { rightLeads += 1 } }
                if shown.contains(where: { $0.id == ids[expected] }) { inShown += 1 }
            } else {
                strays += 1
                if leads { strayLeads += 1 }
            }
        }
        log("answers right-first=\(first)/\(answerable) right-shown=\(inShown)/\(answerable) right-and-leading=\(rightLeads) no-match-leading=\(strayLeads)/\(strays)")
        XCTAssertGreaterThanOrEqual(first * 4, answerable * 3, "The right tab should come first for at least three questions in four")
        XCTAssertLessThanOrEqual(strayLeads * 2, strays, "A question no tab answers should rarely be shown as the first row")
    }

    // MARK: Tidy Downloads

    /// Downloads whose names the rules can't fix (the model's job), with what a person would accept.
    private let downloads: [(name: String, url: String, title: String?)] = [
        ("dl_83f2a91c.pdf", "https://bank.example/statements/2026/october/download", "October 2026 statement – Example Bank Online Banking for Personal Customers and Small Businesses"),
        ("file(3).pdf", "https://city.example/permits/residential-parking-application", nil),
        ("a7c9e0b2d4.zip", "https://fonts.example/families/inter-variable/download", "Inter Variable – a typeface carefully crafted and designed for computer screens, free and open source"),
        ("export_1733829.csv", "https://shop.example/account/orders/export", "Your orders – Example Shop account settings, returns, refunds and order history for the past year"),
        ("IMG_20261201_183452.jpg", "https://photos.example/albums/winter-market/photo", "Winter market at the old town square, photographed at dusk with lanterns – Example Photos shared album"),
        ("document.pdf", "https://school.example/newsletters/december-term-dates", "December newsletter and term dates for parents and carers – Example Primary School communications"),
    ]

    /// Sends the exact request the app sends for each download, on the real model, and checks the answer passes the app's
    /// own validation (only words from the data, at most six, no extension).
    func testTidyDownloadsNamesOnTheRealModel() async throws {
        relaunchSession(storageID: nil, arguments: ["--ai-engine=apple"])
        try XCTSkipIf(ai.fake != nil, "The session is not using the real engine")
        try XCTSkipUnless(ai.modelAvailability == .available, "The on-device model is not available here: \(ai.modelAvailability)")
        enableAI(features: [.tidyDownloads: true])  // off by default
        var accepted = 0, asked = 0
        for download in downloads {
            let inputs = DownloadNaming.inputs(originalName: download.name, sourceURL: URL(string: download.url), pageTitle: download.title)
            switch DownloadNaming.plan(inputs) {
            case .needsModel:
                asked += 1
                var request = DownloadTidier.modelRequest(inputs)
                request.kind = .userStarted  // the battery rule is checked separately; here only the answer matters
                do {
                    let answer = try await ai.generate(request, as: DownloadNameSuggestion.self)
                    let valid = DownloadNaming.validate(answer.name, inputs: inputs)
                    if valid != nil { accepted += 1 }
                    log("download \(download.name) model=\"\(answer.name)\" valid=\(valid.map { DownloadNaming.filename(base: $0, originalName: download.name) } ?? "rejected")")
                } catch {
                    log("download \(download.name) error=\(error)")
                }
            case .rules(let name):
                log("download \(download.name) rules=\"\(DownloadNaming.filename(base: name, originalName: download.name))\"")
            case .keep:
                log("download \(download.name) keep")
            case .none:
                log("download \(download.name) none")
            }
        }
        log("downloads model-asked=\(asked) accepted=\(accepted)")
        XCTAssertGreaterThan(asked, 0, "Some of these need the model")
        XCTAssertGreaterThanOrEqual(accepted * 3, asked * 2, "The model's names should pass validation at least two times in three")
    }
}

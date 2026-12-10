//
//  RealSpaceSuggestE2ETests.swift
//  Aere BrowserE2ETests
//
//  (Gap round 2026-12-10, space-suggest) Opt-in: how the REAL on-device embedder (NLContextualEmbedding; nothing is downloaded,
//  assets are never requested) does at "does this page belong in another Space?" on 20 invented titles over three Spaces
//  (cooking, programming, travel), each page tried in its own Space and in a wrong one, plus unrelated pages. Prints
//  `SPACE-SUGGEST-METRIC` lines (counts only) and fails when the banner would often be wrong.
//
//      tools/e2e.sh --slot 3 --real-ai -only-testing:"Aere BrowserE2ETests/RealSpaceSuggestE2ETests"
//

import Foundation
import XCTest
@testable import Aere_Browser

@MainActor
final class RealSpaceSuggestE2ETests: AereE2ETestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERE_REAL_AI"] == "1", "opt-in: --real-ai")
    }

    private let topics: [(name: String, tabs: [(String, String)])] = [
        ("cooking", [("Weeknight chickpea curry", "kitchen.example"), ("How to proof sourdough overnight", "bread.example"),
                     ("Fresh pasta dough from scratch", "nonna.example"), ("Best cast iron skillet recipes", "cook.example"),
                     ("Easy miso soup with tofu", "recipes.example")]),
        ("programming", [("Swift actors and data races explained", "swiftblog.example"), ("Fix flaky unit test in CI", "ci.example"),
                         ("Git rebase versus merge", "devblog.example"), ("Pull request review checklist", "github.example"),
                         ("SQLite indexes and query plans", "dbdocs.example")]),
        ("travel", [("Cheap flights to Lisbon in spring", "flights.example"), ("Where to stay in Kyoto for a week", "stays.example"),
                    ("Train pass or rental car in Italy", "rail.example"), ("Packing list for a carry-on trip", "packing.example"),
                    ("Visa rules for visiting Japan", "visa.example")]),
    ]

    /// 18 pages that belong to one topic (6 each) and 2 that belong nowhere.
    private let probes: [(title: String, host: String, topic: Int?)] = [
        ("Grandma's lemon cake with olive oil", "oven.example", 0), ("Crispy roast potatoes technique", "chef.example", 0),
        ("Homemade ramen broth in four hours", "ramen.example", 0), ("Vegetarian lasagne with spinach", "dinner.example", 0),
        ("How to season a wok", "wokclub.example", 0), ("Overnight oats five ways", "breakfast.example", 0),
        ("Rust borrow checker errors decoded", "rustnotes.example", 1), ("Debugging memory leaks in a macOS app", "instruments.example", 1),
        ("REST versus GraphQL for small teams", "apidesign.example", 1), ("Kubernetes ingress troubleshooting", "k8s.example", 1),
        ("Regex lookahead cheat sheet", "regex.example", 1), ("Writing a Swift package manifest", "spm.example", 1),
        ("Best neighbourhoods to stay in Barcelona", "barca.example", 2), ("Night train from Vienna to Venice", "nightrail.example", 2),
        ("Cheapest month to fly to Tokyo", "fares.example", 2), ("Day trips from Mexico City", "daytrips.example", 2),
        ("Travel insurance for a long weekend abroad", "insure.example", 2), ("Airport lounge access guide", "lounges.example", 2),
        ("Sunrise time tomorrow", "sun.example", nil), ("Used bikes for sale", "classifieds.example", nil),
    ]

    func testQualityOnInventedTitles() async throws {
        let embedder = NLPageEmbedder()
        try XCTSkipUnless(embedder.status == .ready, "embedding assets not installed (never requested here)")
        let thresholds = SpaceSuggestThresholds.forEmbedder(minimumScore: embedder.minimumScore)
        let ids = topics.map { _ in UUID() }
        let cache = SpaceSuggestVectorCache()
        let texts = topics.map { topic in topic.tabs.compactMap { SpaceSuggestText.text(title: $0.0, host: $0.1) } }

        var correct = 0, wrongTarget = 0, falseAlarms = 0, missed = 0, belonging = 0, strayAlarms = 0
        var correctCosines: [Float] = [], strayCosines: [Float] = [], correctBest: [Float] = [], strayBest: [Float] = []
        for probe in probes {
            let pageText = try XCTUnwrap(SpaceSuggestText.text(title: probe.title, host: probe.host))
            // Tried in every Space it could land in: its own, and each wrong one.
            for current in 0..<topics.count {
                let inputs = topics.indices.map { SpaceSuggestInput(spaceID: ids[$0], texts: texts[$0], learned: 0) }
                let scores = try XCTUnwrap(SpaceSuggestEvaluator.scores(pageText: pageText, spaces: inputs, embedder: embedder, cache: cache))
                let chosen = SpaceSuggestScoring.choose(current: ids[current], scores: scores, thresholds)
                let best = scores.filter { $0.spaceID != ids[current] }.compactMap(\.cosine).max() ?? 0
                let here = scores.first { $0.spaceID == ids[current] }?.cosine ?? 0
                if probe.topic == nil { strayCosines.append(best - here); strayBest.append(best) } else if let topic = probe.topic, topic != current { correctCosines.append(best - here); correctBest.append(best) }
                if let topic = probe.topic {
                    if topic == current {
                        belonging += 1
                        if chosen != nil { falseAlarms += 1 }
                    } else if let chosen {
                        if chosen == ids[topic] { correct += 1 } else { wrongTarget += 1 }
                    } else {
                        missed += 1
                    }
                } else if chosen != nil {
                    strayAlarms += 1
                }
            }
        }
        let offered = correct + wrongTarget
        print("SPACE-SUGGEST-METRIC embedder=real min=\(thresholds.minimumScore) margin=\(thresholds.margin) "
              + "correct=\(correct) wrongTarget=\(wrongTarget) missed=\(missed) falseAlarmsInOwnSpace=\(falseAlarms)/\(belonging) "
              + "strayAlarms=\(strayAlarms)/6 precision=\(offered == 0 ? 0 : Double(correct) / Double(offered))")
        print("SPACE-SUGGEST-METRIC lead (best other cosine minus the current's): wrong-Space pages min/median \(correctCosines.min() ?? 0)/\(correctCosines.sorted()[correctCosines.count / 2]), strays max \(strayCosines.max() ?? 0), strays \(strayCosines.sorted())")
        print("SPACE-SUGGEST-METRIC best other cosine: wrong-Space pages \(correctBest.sorted().map { String(format: "%.3f", $0) }) strays \(strayBest.sorted().map { String(format: "%.3f", $0) })")
        print("SPACE-SUGGEST-METRIC lead of wrong-Space pages \(correctCosines.sorted().map { String(format: "%.3f", $0) })")
        XCTAssertEqual(wrongTarget, 0, "never offers the wrong Space")
        XCTAssertLessThanOrEqual(falseAlarms, 1, "a page in its own Space is hardly ever offered elsewhere")
        XCTAssertLessThanOrEqual(strayAlarms, 1, "unrelated pages are hardly ever offered anywhere")
        XCTAssertGreaterThanOrEqual(correct, 12, "at least a third of the 36 wrong-Space cases are caught")
    }
}

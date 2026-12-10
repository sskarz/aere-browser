//
//  RealTidyEmbeddingSweepE2ETests.swift
//  Aere BrowserE2ETests
//
//  (M16b quality round 2) Opt-in: how well NLContextualEmbedding alone separates the Tidy fixtures (no language model
//  calls). Prints `M16-TIDY-EMBED` lines (counts only). Never requests assets.
//
//      tools/e2e.sh --slot 6 --real-ai -only-testing:"Aere BrowserE2ETests/RealTidyEmbeddingSweepE2ETests"
//

import Foundation
import XCTest
@testable import Aere_Browser

@MainActor
final class RealTidyEmbeddingSweepE2ETests: AereE2ETestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERE_REAL_AI"] == "1", "opt-in: --real-ai")
    }

    static func score(_ clusters: [[Int]], set: TidyFixtureSet) -> (pairs: Int, unrelated: Int, f1: Double, grouped: Int) {
        var groupOf: [Int: Int] = [:]
        for (g, members) in clusters.enumerated() { for m in members { groupOf[m] = g } }
        func together(_ a: Int, _ b: Int) -> Bool { groupOf[a] != nil && groupOf[a] == groupOf[b] }
        var tp = 0, fp = 0, fn = 0
        for a in 0..<set.tabs.count { for b in (a + 1)..<set.tabs.count {
            let same = set.truth[a] >= 0 && set.truth[a] == set.truth[b]
            switch (together(a, b), same) { case (true, true): tp += 1; case (true, false): fp += 1; case (false, true): fn += 1; default: break }
        } }
        let p = tp + fp == 0 ? 0 : Double(tp) / Double(tp + fp), r = tp + fn == 0 ? 0 : Double(tp) / Double(tp + fn)
        return (set.pairs.filter { together($0.0, $0.1) }.count, set.unrelated.filter { together($0.0, $0.1) }.count,
                p + r == 0 ? 0 : 2 * p * r / (p + r), groupOf.count)
    }

    /// A set the thresholds were NOT tuned on: different topics and wording (overfitting check).
    static func heldOut() -> TidyFixtureSet {
        let groups: [[(String, String)]] = [
            [("Pull request review checklist", "github.example"), ("Fix flaky CI test on main", "ci.example"), ("Git rebase vs merge explained", "devblog.example"), ("Issue #4821: crash on launch", "github.example"), ("Code owners file syntax", "docs.github.example")],
            [("Best budget laptops 2026", "techradar.example"), ("Laptop battery life tests", "notebookcheck.example"), ("Compare ThinkPad and MacBook", "versus.example"), ("Laptop sleeve 14 inch", "shop.example"), ("Is 16GB RAM enough?", "forum.example")],
            [("Learn Spanish verbs in a week", "lingo.example"), ("Spanish subjunctive practice", "grammar.example"), ("Flashcards: travel phrases", "cards.example"), ("Podcast for Spanish learners", "audio.example"), ("Duolingo streak tips", "lingo.example")],
            [("Symptoms of seasonal allergies", "health.example"), ("Antihistamine side effects", "pharmacy.example"), ("Pollen count this week", "weather.example"), ("When to see an allergist", "clinic.example"), ("Air purifier for allergies", "shop.example")],
            [("Wedding venues near Austin", "venues.example"), ("Wedding guest list spreadsheet", "sheets.example"), ("Florist price comparison", "flowers.example"), ("DJ vs live band", "events.example"), ("Wedding registry ideas", "gifts.example")],
            [("Kubernetes pod stuck pending", "k8s.example"), ("Helm chart values reference", "docs.helm.example"), ("kubectl cheat sheet", "cheats.example"), ("Ingress controller setup", "k8s.example"), ("Prometheus alert rules", "docs.prom.example")],
        ]
        let strays: [(String, String)] = [("Sunrise time tomorrow", "sun.example"), ("How to tie a bow tie", "howto.example"), ("Used bikes for sale", "classifieds.example"), ("Currency converter", "fx.example"), ("Jazz radio live", "radio.example"), ("Ski resort snow report", "snow.example"), ("Trivia night questions", "quiz.example"), ("Parking rules downtown", "city.example")]
        var entries: [(String, String, Int)] = []
        var stray = 0
        for round in 0..<5 {
            for (c, cluster) in groups.enumerated() { entries.append((cluster[round].0, cluster[round].1, c)) }
            while stray < strays.count * (round + 1) / 5 { entries.append((strays[stray].0, strays[stray].1, -1)); stray += 1 }
        }
        let tabs = entries.enumerated().map { TidyTab(id: "t\($0.offset)", title: $0.element.0, host: $0.element.1) }
        return TidyFixtureSet(name: "heldout38", tabs: tabs, truth: entries.map(\.2))
    }

    func testHeldOut() throws {
        let embedder = NLPageEmbedder()
        try XCTSkipUnless(embedder.status == .ready, "embedding assets not installed (never requested here)")
        let set = Self.heldOut()
        let vectors = TidyClustering.centered(set.tabs.compactMap { embedder.embed(TidyClustering.text(for: $0))?.values })
        for threshold in stride(from: Float(0.08), through: 0.4, by: 0.02) {
            let clusters = TidyClustering.cluster(vectors, threshold: threshold, maximumSize: 19)
            let s = Self.score(clusters, set: set)
            tidyLog(String(format: "M16-TIDY-EMBED strategy=heldout suite=%@ threshold=%.2f clusters=%d grouped=%d f1=%.2f", set.name, threshold, clusters.count, s.grouped, s.f1))
        }
    }

    func testSweep() throws {
        let embedder = NLPageEmbedder()
        try XCTSkipUnless(embedder.status == .ready, "embedding assets not installed (never requested here)")
        let sets = [TidyFixtures.clear16(), TidyFixtures.ambiguous16(),
                    TidyFixtures.labelled(name: "labelled30", clusterCount: 6, perCluster: 4, strays: 6),
                    TidyFixtures.labelled(name: "labelled60", clusterCount: 10, perCluster: 5, strays: 10),
                    TidyFixtures.labelled(name: "labelled120", clusterCount: 10, perCluster: 10, strays: 20)]
        let formats: [(String, (TidyTab) -> String)] = [
            ("titleHost", { TidyClustering.text(for: $0) }),
            ("title", { $0.title }),
            ("titleHostWords", { HistoryIndexText.titleText(title: $0.title, url: URL(string: "https://\($0.host)/")!) }),
        ]
        for (formatName, format) in formats {
            for set in sets {
                let started = Date()
                let vectors = set.tabs.compactMap { embedder.embed(format($0))?.values }
                guard vectors.count == set.tabs.count else { XCTFail("embed failed"); return }
                let embedSeconds = Date().timeIntervalSince(started)
                for center in [false, true] {
                    let used = center ? TidyClustering.centered(vectors) : vectors
                    for threshold in stride(from: Float(0.05), through: 0.95, by: 0.05) {
                        let clusters = TidyClustering.cluster(used, threshold: threshold)
                        let s = Self.score(clusters, set: set)
                        tidyLog(String(format: "M16-TIDY-EMBED suite=%@ format=%@ center=%d threshold=%.2f clusters=%d grouped=%d pairs=%d/%d unrelated=%d f1=%.2f embed=%.2fs",
                                       set.name, formatName, center ? 1 : 0, threshold, clusters.count, s.grouped, s.pairs, set.pairs.count, s.unrelated, s.f1, embedSeconds)
                            .replacingOccurrences(of: "M16-TIDY-EMBED", with: "M16-TIDY-EMBED strategy=embedsweep"))
                    }
                }
            }
        }
    }
}

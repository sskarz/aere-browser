@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (Agent experience PR A) The project page's pure rules: the threads search (every field, case- and accent-insensitive,
/// every word), the status line's fallbacks, PR numbers found in reports, the removed coordinator mode's one-time
/// migration and the New project sheet's name rule.
extension AgentPaneUnitTests {
    private func row(_ number: Int, _ name: String, agent: String = "Codex", line: String = "", report: String = "", task: String = "",
                     prs: [Int] = [], branch: String? = nil, group: ProjectThreadsModel.Group = .working,
                     since: Date = Date()) -> ProjectThreadsModel.Row {
        var row = ProjectThreadsModel.Row(id: .live(UUID()), kind: .codex, threadID: "t\(number)", name: name, agentName: agent,
                                          line: line, since: since, group: group, question: nil, isSelected: false)
        row.latestReport = report
        row.firstTask = task
        row.pullRequests = prs.map { .init(number: $0, url: nil) }
        row.branch = branch
        return row
    }

    func testThreadSearchLooksThroughEveryFieldAndNeedsEveryWord() {
        let export = row(3, "Fix export", line: "Waiting on Mac mini", report: "Fixed the CSV export", task: "Raise test coverage",
                         prs: [110], branch: "aere/codex-1a2b")
        let pricing = row(1, "Build pricing page", agent: "Claude Code", line: "Comparing three layouts")
        let accents = row(7, "Résumé bullets", agent: "Antigravity", group: .resolved)
        let model = ProjectThreadsModel(rows: [export, pricing, accents])
        func ids(_ query: String) -> [String] { model.matches(query).compactMap(\.threadID) }

        XCTAssertEqual(ids("export"), ["t3"], "the title")
        XCTAssertEqual(ids("t3"), ["t3"], "the id")
        XCTAssertEqual(ids("waiting on mac mini"), ["t3"], "the status line, every word")
        XCTAssertEqual(ids("CSV"), ["t3"], "the latest report")
        XCTAssertEqual(ids("coverage"), ["t3"], "the first task")
        XCTAssertEqual(ids("claude"), ["t1"], "the agent's name")
        XCTAssertEqual(ids("#110"), ["t3"], "a PR number")
        XCTAssertEqual(ids("aere/codex-1a2b"), ["t3"], "a branch")
        XCTAssertEqual(ids("RESUME"), ["t7"], "case- and accent-insensitive, Resolved included")
        XCTAssertEqual(ids("export pricing"), [], "every word must match the same thread")
        XCTAssertEqual(Set(ids("")), ["t1", "t3", "t7"], "no words: everything")
    }

    func testSearchResultsAreOrderedByLastChange() {
        let now = Date()
        let old = row(1, "Old page", since: now.addingTimeInterval(-3600))
        let new = row(2, "New page", since: now)
        let mid = row(3, "Mid page", group: .resolved, since: now.addingTimeInterval(-60))
        XCTAssertEqual(ProjectThreadsModel(rows: [old, new, mid]).matches("page").compactMap(\.threadID), ["t2", "t3", "t1"])
    }

    func testMatchedWordsAreFoundForTheUnderline() {
        let text = "t3 · Fix the Éxport button"
        let ranges = ProjectThreadsSearch.highlights(of: "export fix", in: text)
        XCTAssertEqual(Set(ranges.map { String(text[$0]) }), ["Éxport", "Fix"])
        XCTAssertTrue(ProjectThreadsSearch.highlights(of: "zebra", in: text).isEmpty)
    }

    func testSearchOverFiveHundredThreadsTakesUnderThirtyMilliseconds() {
        let words = ["export", "pricing", "lighthouse", "hero", "video", "docs", "faq", "beta", "download", "audit"]
        let rows = (0..<500).map { n in
            row(n, "\(words[n % words.count]) task \(n)", line: "Running npm test in package \(n % 17)",
                report: String(repeating: "Lots of report text about \(words[(n + 3) % words.count]). ", count: 12),
                task: "Please look at \(words[(n + 5) % words.count]) and fix it", prs: [n + 100], branch: "aere/codex-\(n)")
        }
        let search = ProjectThreadsSearch()
        search.rebuild(rows)
        let index = search.index
        // Warm up, then time the slowest of a few queries.
        _ = ProjectThreadsSearch.match(index, query: "export")
        var slowest: TimeInterval = 0
        for query in ["export", "npm test package 3", "#450", "codex-499", "nothing matches this"] {
            let start = Date()
            _ = ProjectThreadsSearch.match(index, query: query)
            slowest = max(slowest, Date().timeIntervalSince(start))
        }
        XCTAssertLessThan(slowest, 0.030, "slowest search: \(Int(slowest * 1000)) ms")
        XCTAssertEqual(ProjectThreadsSearch.match(index, query: "#450").count, 1)
    }

    func testTheStatusLineFallsBackInOrder() {
        func line(question: String? = nil, status: String? = nil, report: String? = nil, activity: String? = nil,
                  last: String? = nil, fallback: String? = nil) -> String {
            ProjectThreadsModel.statusLine(question: question, status: status, report: report, activity: activity, lastMessage: last,
                                           fallback: fallback)
        }
        XCTAssertEqual(line(question: "Run `ls` in the project", status: "Drafting"), "Needs you · Run `ls` in the project",
                       "a question wins, said once")
        XCTAssertEqual(line(question: "Needs you · Run ls"), "Needs you · Run ls")
        XCTAssertEqual(line(status: "Drafting the FAQ", report: "Report sent"), "Drafting the FAQ", "update_status (PR C) first")
        XCTAssertEqual(line(report: "Performance 92\nand more", activity: "Running npm test"), "Performance 92", "then the report's first line")
        XCTAssertEqual(line(activity: "Running npm test", last: "Done"), "Running npm test", "then what it runs")
        XCTAssertEqual(line(last: "\n  All done here.  \nMore"), "All done here.", "then its last message's first line")
        XCTAssertEqual(line(report: "   ", fallback: "Asleep · opens where it left off"), "Asleep · opens where it left off")
        XCTAssertEqual(line(), "Starting…")
    }

    func testPullRequestsAreFoundInReports() {
        let prs = ProjectThreadsModel.pullRequests(in: [
            "Opened https://github.com/sskarz/aere-browser/pull/110 for review.",
            "Also see PR #111 and #110 again, not issue#5",
        ])
        XCTAssertEqual(prs.map(\.number), [111, 110], "newest text first, each number once")
        XCTAssertEqual(prs.first { $0.number == 110 }?.url?.absoluteString, "https://github.com/sskarz/aere-browser/pull/110",
                       "a link keeps its URL")
        XCTAssertNil(prs.first { $0.number == 111 }?.url)
        XCTAssertEqual(ProjectThreadsModel.pullRequests(in: ["#1 #2 #3 #4 #5"]).count, 3, "at most three chips")
    }

    func testTheOldCoordinatorModeSettingsAreRemovedOnce() throws {
        let suite = "aere.unit.migrationV32.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["p1": true], forKey: "aere.projects.coordinatorMode")
        defaults.set(["p1": false], forKey: "aere.projects.coordinatorHears")
        defaults.set("kept", forKey: "aere.projects.openIn")
        XCTAssertTrue(AereProjects.migrateRemovedModes(defaults))
        XCTAssertNil(defaults.object(forKey: "aere.projects.coordinatorMode"))
        XCTAssertNil(defaults.object(forKey: "aere.projects.coordinatorHears"))
        XCTAssertEqual(defaults.string(forKey: "aere.projects.openIn"), "kept", "nothing else changes")
        XCTAssertTrue(defaults.bool(forKey: AereProjects.migratedV32Key))
        defaults.set(["p2": true], forKey: "aere.projects.coordinatorMode")
        XCTAssertFalse(AereProjects.migrateRemovedModes(defaults), "once only")
        XCTAssertNotNil(defaults.object(forKey: "aere.projects.coordinatorMode"))
    }

    func testANewProjectNeedsANameWithALetter() {
        XCTAssertFalse(ProjectSheetView.nameIsGood(""))
        XCTAssertFalse(ProjectSheetView.nameIsGood("   "))
        XCTAssertFalse(ProjectSheetView.nameIsGood("2025 —"))
        XCTAssertTrue(ProjectSheetView.nameIsGood("Aere Docs"))
        XCTAssertTrue(ProjectSheetView.nameIsGood("日記"))
    }

    func testTheProjectSkillHasNoCoordinatorMode() {
        let text = ProjectSkill.text
        XCTAssertFalse(text.contains("Plans first"))
        XCTAssertFalse(text.localizedCaseInsensitiveContains("not offered when"))
        XCTAssertTrue(text.contains("propose_threads"))
    }
}

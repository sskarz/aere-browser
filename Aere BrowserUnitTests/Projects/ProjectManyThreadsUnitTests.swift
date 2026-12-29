@testable import Aere_Browser
import Foundation
import XCTest

/// (2026-12-29) What a project keeps of many threads: what is cut never costs a report.
@MainActor
final class ProjectManyThreadsUnitTests: AereUnitTestCase {
    private func note(_ number: Int, _ what: String, _ outcome: String) -> String {
        ProjectInbox.noteLine(thread: "t\(number) · Fix: part \(number)", agent: "Codex", what: what, waits: false, outcome: outcome)
    }

    func testBranchAndArtifactLinesGoBeforeReports() {
        let reports = (1...20).map { note($0, "reported", "It has its branch checked. Outcome: fine") }
        let branches = (1...20).map { note($0, ProjectInbox.branchChecked("aere/x"), "Merges cleanly into main.") }
        let artifacts = (1...20).map { "- t\($0) made a\($0) · A page" }
        let mixed = zip(reports, zip(branches, artifacts)).flatMap { [$0, $1.0, $1.1] }

        XCTAssertEqual(ProjectInbox.shortened(mixed, to: 60), mixed)
        XCTAssertEqual(ProjectInbox.shortened(reports, to: 10), reports, "reports alone are never too many for that")
        let short = ProjectInbox.shortened(mixed, to: 30)
        XCTAssertEqual(short.count, 30)
        XCTAssertTrue(short[0].hasPrefix("- (older"))
        XCTAssertEqual(short.filter(reports.contains), reports)
        XCTAssertEqual(short.last, artifacts.last, "the newest of the others stay")

        // Only then the oldest reports, and it says once that some are missing.
        let shorter = ProjectInbox.shortened(short + [note(21, "failed", "No plan left")], to: 10, reports: 10)
        XCTAssertEqual(shorter.count, 10)
        XCTAssertEqual(shorter.filter { $0.hasPrefix("- (older") }.count, 1)
        XCTAssertEqual(Array(shorter.dropFirst()), Array(reports.suffix(8)) + [note(21, "failed", "No plan left")])
    }

    /// A chat that was cut goes on saying so, also one cut when fewer were kept.
    func testAChatThatWasCutStillSaysSo() {
        func entry(_ number: Int, _ kind: AgentPaneEntry.Kind) -> AgentPaneEntry { AgentPaneEntry(id: number, kind: kind) }
        let old = entry(0, .notice(text: "Earlier messages aren't kept: Aere keeps the last 200 of a project chat.", isProblem: false))
        let rest = (1...5).map { entry($0, .agent(text: "\($0)")) }
        let kept = ProjectChatStore.stored([old] + rest)
        XCTAssertEqual(kept.count, 6)
        XCTAssertEqual(kept.first?.text, ProjectChatStore.trimmedNotice)
        XCTAssertEqual(ProjectChatStore.stored(rest).count, 5)
        XCTAssertEqual(ProjectChatStore.stored([old] + rest, limit: 4).map(\.text), [ProjectChatStore.trimmedNotice, "3", "4", "5"])
    }

    func testEachThreadsLatestReportStays() {
        let chats = (0..<150).map { _ in UUID() }
        func report(_ chat: UUID, _ text: String) -> ProjectSpaces.Report { .init(chatKey: chat, from: "t", text: text, at: Date()) }
        let first = chats.map { report($0, "first") }, second = chats.prefix(80).map { report($0, "second") }
        let kept = ProjectSpaces.shortened(first + second)
        XCTAssertEqual(kept.count, 150, "one for each thread, though that is more than the most")
        XCTAssertEqual(kept.filter { $0.text == "second" }.count, 80)
        XCTAssertEqual(Set(kept.map(\.chatKey)).count, 150)

        let one = (0..<300).map { report(chats[0], "\($0)") }
        XCTAssertEqual(ProjectSpaces.shortened(one).map(\.text), (200..<300).map(String.init))
    }
}

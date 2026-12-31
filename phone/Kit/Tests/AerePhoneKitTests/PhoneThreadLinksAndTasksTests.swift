import AereAgentKit
@testable import AerePhoneKit
import Foundation
import XCTest

final class PhoneThreadLinksAndTasksTests: XCTestCase {
    private let projectID = UUID()
    private let t3ID = UUID()
    private let t78ID = UUID()

    private func sampleProject() -> RemoteProject {
        let t3 = RemoteThread(id: t3ID, label: "t3", title: "Fix export", agent: "claude", agentName: "Claude Code", group: "working")
        let t78 = RemoteThread(id: t78ID, label: "t78", title: "Audit privacy answers", agent: "codex", agentName: "Codex", group: "resolved")
        return RemoteProject(id: projectID, name: "Aere", threads: [t3, t78])
    }

    private func parsed(_ markdown: String) -> (AttributedString, [Range<AttributedString.Index>]) {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        let line = (try? AttributedString(markdown: markdown, options: options)) ?? AttributedString(markdown)
        let code = line.runs.filter { $0.inlinePresentationIntent?.contains(.code) == true }.map(\.range)
        return (line, code)
    }

    func testExplicitThreadLinkShowsRealTitle() {
        let refs = PhoneRefs(sampleProject())
        let (line, code) = parsed("Check [Fix export](thread:t3) now.")
        let segments = refs.segments(in: line, code: code)
        XCTAssertEqual(segments.count, 3)
        guard case .thread(let info, let title) = segments[1] else {
            return XCTFail("Expected thread segment")
        }
        XCTAssertEqual(info.id, t3ID)
        XCTAssertEqual(info.label, "t3")
        XCTAssertEqual(info.group, "working")
        XCTAssertEqual(title, "Fix export")
    }

    func testBareThreadMentionUsesRealTitleNeverBareID() {
        let refs = PhoneRefs(sampleProject())
        let (line, code) = parsed("Paired with t78 and t99.")
        let segments = refs.segments(in: line, code: code)
        let threads = segments.compactMap { segment -> (String, String)? in
            if case .thread(let info, let title) = segment { return (info.label, title) }
            return nil
        }
        XCTAssertEqual(threads.count, 1)
        XCTAssertEqual(threads.first?.0, "t78")
        XCTAssertEqual(threads.first?.1, "Audit privacy answers")
        XCTAssertNotEqual(threads.first?.1, "t78")
    }

    func testExplicitLinkWithBareIDSubstitutesRealTitle() {
        let refs = PhoneRefs(sampleProject())
        let (line, code) = parsed("Open [t3](thread:t3) for details.")
        let segments = refs.segments(in: line, code: code)
        guard case .thread(_, let title) = segments.first(where: { if case .thread = $0 { return true }; return false }) else {
            return XCTFail("Expected thread segment")
        }
        XCTAssertEqual(title, "Fix export")
    }

    func testInlineCodeAndLookalikesAreNeverAutoLinked() {
        let refs = PhoneRefs(sampleProject())
        for markdown in ["Run `t3` directly.", "See t2.micro or path/t3/file or pt3 or t3@example.com."] {
            let (line, code) = parsed(markdown)
            let segments = refs.segments(in: line, code: code)
            XCTAssertFalse(segments.contains { if case .thread = $0 { return true }; return false }, markdown)
        }
    }

    func testUnknownThreadLinkIsFlattenedToPlainText() {
        let refs = PhoneRefs(sampleProject())
        let (line, code) = parsed("See [Missing](thread:t99).")
        let segments = refs.segments(in: line, code: code)
        XCTAssertFalse(segments.contains { if case .thread = $0 { return true }; return false })
    }

    func testDisplayTitleHelper() {
        XCTAssertEqual(AereInlineRefs.displayTitle(forWords: "t78", threadTitle: "Fix export", threadID: "t78"), "Fix export")
        XCTAssertEqual(AereInlineRefs.displayTitle(forWords: "", threadTitle: "Fix export", threadID: "t78"), "Fix export")
        XCTAssertEqual(AereInlineRefs.displayTitle(forWords: "Custom label", threadTitle: "Fix export", threadID: "t78"), "Custom label")
    }

    @MainActor
    func testPhoneDemoPinAndTasksWork() async throws {
        let macs = PhoneDemo.macs()
        macs.wake()
        let end = Date().addingTimeInterval(8)
        while macs.links[0].projects.isEmpty, Date() < end {
            try? await Task.sleep(for: .milliseconds(5))
        }
        let link = macs.links[0]
        let project = try XCTUnwrap(link.projects.first)
        let thread = try XCTUnwrap(project.threads.first)
        let pinProblem = await link.edit(thread.id, .pin(true))
        XCTAssertNil(pinProblem)
        XCTAssertEqual(link.thread(thread.id)?.isPinned, true)

        let unpinProblem = await link.edit(thread.id, .pin(false))
        XCTAssertNil(unpinProblem)
        XCTAssertNotEqual(link.thread(thread.id)?.isPinned, true)
    }
}

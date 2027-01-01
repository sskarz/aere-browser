import AereAgentKit
import AereAlertKit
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

    private func attributed(_ pieces: [(String, link: String?, isCode: Bool)]) -> (AttributedString, [Range<AttributedString.Index>]) {
        var line = AttributedString()
        var code: [Range<AttributedString.Index>] = []
        for (text, link, isCode) in pieces {
            var part = AttributedString(text)
            if let link { part.link = URL(string: link) }
            let start = line.endIndex
            line.append(part)
            let range = start..<line.endIndex
            #if canImport(Darwin)
            if isCode { line[range].inlinePresentationIntent = .code }
            #endif
            if isCode { code.append(range) }
        }
        return (line, code)
    }

    #if canImport(Darwin)
    private func parsed(_ markdown: String) -> (AttributedString, [Range<AttributedString.Index>]) {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        let line = (try? AttributedString(markdown: PhoneText.markdown(markdown), options: options)) ?? AttributedString(markdown)
        let code = line.runs.filter { $0.inlinePresentationIntent?.contains(.code) == true }.map(\.range)
        return (line, code)
    }
    #endif

    func testExplicitThreadLinkShowsRealTitle() {
        let refs = PhoneRefs(sampleProject())
        let (line, code) = attributed([
            ("Check ", link: nil, isCode: false),
            ("Fix export", link: "thread:t3", isCode: false),
            (" now.", link: nil, isCode: false),
        ])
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
        let (line, code) = attributed([("Paired with t78 and t99.", link: nil, isCode: false)])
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
        let (line, code) = attributed([
            ("Open ", link: nil, isCode: false),
            ("t3", link: "thread:t3", isCode: false),
            (" for details.", link: nil, isCode: false),
        ])
        let segments = refs.segments(in: line, code: code)
        guard case .thread(_, let title) = segments.first(where: { if case .thread = $0 { return true }; return false }) else {
            return XCTFail("Expected thread segment")
        }
        XCTAssertEqual(title, "Fix export")
    }

    func testInlineCodeAndLookalikesAreNeverAutoLinked() {
        let refs = PhoneRefs(sampleProject())
        let (codeLine, codeRanges) = attributed([
            ("Run ", link: nil, isCode: false),
            ("t3", link: nil, isCode: true),
            (" directly.", link: nil, isCode: false),
        ])
        XCTAssertFalse(refs.segments(in: codeLine, code: codeRanges).contains { if case .thread = $0 { return true }; return false })

        let lookalikes = "See t2.micro or path/t3/file or pt3 or t3@example.com."
        let (lookalikeLine, lookalikeCode) = attributed([(lookalikes, link: nil, isCode: false)])
        let segments = refs.segments(in: lookalikeLine, code: lookalikeCode)
        XCTAssertFalse(segments.contains { if case .thread = $0 { return true }; return false }, lookalikes)
    }

    func testUnknownThreadLinkIsFlattenedToPlainText() {
        let refs = PhoneRefs(sampleProject())
        let (line, code) = attributed([
            ("See ", link: nil, isCode: false),
            ("Missing", link: "thread:t99", isCode: false),
            (".", link: nil, isCode: false),
        ])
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

        // Ensure demo tasks also carry normalized items
        let demoTasks = [
            AgentTaskItem(id: "1", title: "Read message", status: .completed),
            AgentTaskItem(id: "2", title: "Reply", status: .inProgress),
        ]
        XCTAssertEqual(AgentTaskItem.progress(in: demoTasks).countText, "1/2")
    }

    func testPhoneRefsSkipsPlainURLQueryAndPathSuffix() {
        let refs = PhoneRefs(sampleProject())
        for text in ["curl http://example.com/?id=t3", "See https://example.com/t3/details", "Check t3/subpath"] {
            let (line, code) = attributed([(text, link: nil, isCode: false)])
            let segments = refs.segments(in: line, code: code)
            XCTAssertFalse(segments.contains { if case .thread = $0 { return true }; return false }, text)
        }
    }

    func testPhoneRefsPreservesMultiWordLinkWhitespaceAndNewlines() {
        let refs = PhoneRefs(sampleProject())
        let (line, code) = attributed([
            ("See t3 and ", link: nil, isCode: false),
            ("open docs", link: "https://example.com", isCode: false),
            ("\nnext line", link: nil, isCode: false),
        ])
        let segments = refs.segments(in: line, code: code)
        XCTAssertTrue(segments.contains { if case .thread = $0 { return true }; return false })
        let reconstructed = segments.compactMap { seg -> String? in
            if case .text(let attr) = seg { return String(attr.characters) }
            return nil
        }.joined()
        XCTAssertEqual(reconstructed.contains("open docs"), true, reconstructed)
        XCTAssertEqual(reconstructed.contains("\n"), true, reconstructed)
    }

    #if canImport(Darwin)
    func testInlineCodeThreadAndArtifactLinksSurviveTogetherInOneParagraph() throws {
        let a23 = RemoteArtifactItem(id: UUID(), number: 23, title: "Quiet ink mockup", kind: "design", by: "t3", chat: UUID(), changed: Date(timeIntervalSince1970: 1_000))
        let refs = PhoneRefs(sampleProject(), artifacts: [a23])
        let (line, _) = parsed("Run `aere-keyboard` with [Spaces editor](thread:t3), a23, and [`a23`](artifact:a23).")
        let segments = refs.segments(in: line)

        let thread = segments.compactMap { segment -> (UUID, String)? in
            if case .thread(let info, let title) = segment { return (info.id, title) }
            return nil
        }
        XCTAssertEqual(thread.map(\.0), [t3ID])
        XCTAssertEqual(thread.map(\.1), ["Spaces editor"])

        let textSegments = segments.compactMap { segment -> AttributedString? in
            if case .text(let attr) = segment { return attr }
            return nil
        }
        let codeSpans = textSegments.flatMap { attr in
            attr.runs.filter { $0.inlinePresentationIntent?.contains(.code) == true }.map { String(attr[$0.range].characters) }
        }
        XCTAssertEqual(codeSpans, ["aere-keyboard", "a23"], "inline code stays monospaced-ready after segmentation")

        var combined = AttributedString()
        textSegments.forEach { combined.append($0) }
        let links = combined.runs.compactMap { run in run.link.map { (String(combined[run.range].characters), $0.absoluteString) } }
        XCTAssertEqual(links.map(\.0), ["a23"], "only bare a23 links; linked code [`a23`] stays plain")
        XCTAssertEqual(links.map(\.1), ["aere-artifact-ref:\(a23.id.uuidString)"])

        let (codeThread, _) = parsed("Keep [`t3`](thread:t3) plain.")
        XCTAssertFalse(refs.segments(in: codeThread).contains { if case .thread = $0 { return true }; return false })
    }

    func testPhoneRefsSegmentsWithoutExplicitCodeArraySkipsInlineCode() {
        let refs = PhoneRefs(sampleProject())
        let (line, _) = parsed("See `t3` and then t3 and `t78` and t78.")
        let segments = refs.segments(in: line)
        let labels = segments.compactMap { seg -> String? in
            if case .thread(let info, _) = seg { return info.label }
            return nil
        }
        XCTAssertEqual(labels, ["t3", "t78"], "must skip inline code directly without passing redundant code array")
    }

    func testMarkdownParsingHandlesExplicitAndBareThreadRefs() {
        let refs = PhoneRefs(sampleProject())
        let (line, code) = parsed("Check [Fix export](thread:t3), `t3`, and t78.")
        let segments = refs.segments(in: line, code: code)
        let labels = segments.compactMap { seg -> String? in
            if case .thread(let info, _) = seg { return info.label }
            return nil
        }
        XCTAssertEqual(labels, ["t3", "t78"])
    }
    #endif

    @MainActor
    func testPinRejectedWithoutTakesPinsCapability() async throws {
        let mac = FakeMac(), keys = InMemoryPhoneKeys()
        let me = RemoteIdentity(), key = RemoteSSHKey(), kept = PhoneMac(mac.link)
        _ = keys.save(me.secret, as: "identity")
        _ = keys.save(key.secret, as: kept.keyName)
        let project = sampleProject()
        mac[\.keys] = [key.publicLine]
        mac[\.allowed] = [me.id]
        mac[\.projects] = [project]
        mac[\.takesEdits] = true
        mac[\.takesPins] = nil
        let link = PhoneLink(kept, world: mac.world(keys))
        link.wake()
        let end = Date().addingTimeInterval(5)
        while link.projects.isEmpty, Date() < end {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(link.mayEdit(t3ID))
        XCTAssertFalse(link.mayPin(t3ID))
        let problem = await link.edit(t3ID, .pin(true))
        XCTAssertNotNil(problem)
        XCTAssertNotEqual(link.thread(t3ID)?.isPinned, true, "must not optimistically pin on old hosts")
    }
}

import AereAgentKit
@testable import AerePhoneKit
import Foundation
import XCTest

final class PhoneArtifactLinksTests: XCTestCase {
    private let projectID = UUID()
    private let chatID = UUID()
    private let t3ID = UUID()

    private func sampleArtifact(number: Int = 23, title: String = "Homepage mockup") -> RemoteArtifactItem {
        RemoteArtifactItem(id: UUID(), number: number, title: title, kind: "page", by: "t3", chat: chatID, changed: Date(timeIntervalSince1970: 1_000))
    }

    private func sampleProject() -> RemoteProject {
        let t3 = RemoteThread(id: t3ID, label: "t3", title: "Fix export", agent: "claude", agentName: "Claude Code", group: "working")
        return RemoteProject(id: projectID, name: "Aere", threads: [t3])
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
    private func parsed(_ markdown: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        return (try? AttributedString(markdown: markdown, options: options)) ?? AttributedString(markdown)
    }
    #endif

    // MARK: AereInlineRefs

    func testArtifactSchemeIsDistinctFromWebAssetScheme() {
        XCTAssertEqual(AereInlineRefs.artifactScheme, "aere-artifact-ref")
        XCTAssertNotEqual(AereInlineRefs.artifactScheme, "aere-artifact")
        XCTAssertEqual(PhoneRefs.artifactScheme, AereInlineRefs.artifactScheme)
    }

    func testArtifactIDInLinkAcceptsValidAndRejectsInvalidAndKitURLs() throws {
        XCTAssertEqual(AereInlineRefs.artifactID(inLink: try XCTUnwrap(URL(string: "artifact:a23"))), "a23")
        XCTAssertEqual(AereInlineRefs.artifactID(inLink: try XCTUnwrap(URL(string: "artifact:A23"))), "a23")
        XCTAssertEqual(AereInlineRefs.artifactID(inLink: try XCTUnwrap(URL(string: "aere-artifact-ref:a23"))), "a23")
        XCTAssertEqual(AereInlineRefs.artifactID(inLink: try XCTUnwrap(URL(string: "aere-artifact-ref:A7"))), "a7")
        XCTAssertEqual(AereInlineRefs.artifactID(inLink: try XCTUnwrap(URL(string: "#a23"))), "a23")
        XCTAssertEqual(AereInlineRefs.artifactID(inLink: try XCTUnwrap(URL(string: "#A9999"))), "a9999")

        for rejected in [
            "aere-artifact://kit/notebook.css",
            "aere-artifact://a23",
            "aere-artifact:a23",
            "https://example.com/#a23",
            "artifact:a12345",
            "artifact:x23",
            "artifact:a",
            "artifact:a-1",
            "artifact:a+1",
            "artifact:a23/sub",
            "artifact:a23?v=2",
            "aere-artifact-ref:a23#top",
        ] {
            XCTAssertNil(AereInlineRefs.artifactID(inLink: try XCTUnwrap(URL(string: rejected))), rejected)
        }
        let arabicDigits = URL(string: "artifact:a%D9%A2%D9%A3")
        if let arabicDigits {
            XCTAssertNil(AereInlineRefs.artifactID(inLink: arabicDigits))
        }
    }

    func testArtifactAddressRoundTripAndPressGuard() throws {
        let url = try XCTUnwrap(AereInlineRefs.address(ofArtifact: "A23"))
        XCTAssertEqual(url.absoluteString, "aere-artifact-ref:a23")
        XCTAssertEqual(AereInlineRefs.artifactRef(inPress: url), "a23")
        XCTAssertEqual(PhoneRefs.artifactRef(in: url), "a23")
        XCTAssertNil(AereInlineRefs.artifactRef(inPress: try XCTUnwrap(URL(string: "artifact:a23"))))
        XCTAssertNil(AereInlineRefs.artifactRef(inPress: try XCTUnwrap(URL(string: "aere-artifact://kit/notebook.css"))))
        XCTAssertNil(AereInlineRefs.address(ofArtifact: "a12345"))
        XCTAssertNil(AereInlineRefs.address(ofArtifact: "t23"))
    }

    func testScanFindsBareArtifactsAndSkipsLookalikes() {
        let found = AereInlineRefs.scan("Compare t3 with a23 and **a7**.", threads: true, artifacts: true).map(\.found)
        XCTAssertEqual(found, [.thread("t3"), .artifact("a23"), .artifact("a7")])
        XCTAssertEqual(AereInlineRefs.scan("See a23 and a7.", threads: false, artifacts: false), [])

        for text in [
            "an a2.micro box",
            "open a2.pdf",
            "path/a23/file",
            "a23/sub",
            "ba23",
            "a23b",
            "a23-draft",
            "email a23@example.com",
            "#a23",
            "a12345",
            "curl http://example.com/?id=a23",
            "see https://example.com/a23/view",
        ] {
            let artifacts = AereInlineRefs.scan(text, threads: true, artifacts: true).filter {
                if case .artifact = $0.found { return true }
                return false
            }
            XCTAssertEqual(artifacts, [], text)
        }
    }

    // MARK: PhoneRefs

    func testPhoneRefsArtifactOnlyIsNotEmptyAndLinksKnownHandle() throws {
        let a23 = sampleArtifact(number: 23, title: "Homepage mockup")
        let refs = PhoneRefs(nil, artifacts: [a23])
        XCTAssertFalse(refs.isEmpty)
        XCTAssertEqual(refs.artifact("a23")?.id, a23.id)
        XCTAssertEqual(refs.artifact("A23")?.id, a23.id)
        XCTAssertNil(refs.artifact("a999"))

        let (line, code) = attributed([
            ("Open ", link: nil, isCode: false),
            ("Homepage mockup", link: "artifact:a23", isCode: false),
            (", or ", link: nil, isCode: false),
            ("a23", link: nil, isCode: false),
            (", not a999.", link: nil, isCode: false),
        ])
        let linked = refs.linked(line, code: code)
        let links = linked.runs.compactMap { run -> (String, String)? in
            run.link.map { (String(linked[run.range].characters), $0.absoluteString) }
        }
        XCTAssertEqual(links.map(\.0), ["Homepage mockup", "a23"])
        XCTAssertEqual(links.map(\.1), ["aere-artifact-ref:a23", "aere-artifact-ref:a23"])
    }

    func testPhoneRefsFlattensUnknownAndForgedArtifactLinksAndIgnoresKitCSS() throws {
        let a23 = sampleArtifact(number: 23, title: "Homepage mockup")
        let refs = PhoneRefs(sampleProject(), artifacts: [a23])
        let (line, code) = attributed([
            ("Missing", link: "artifact:a999", isCode: false),
            (" ", link: nil, isCode: false),
            ("Fake", link: "aere-artifact-ref:a999", isCode: false),
            (" ", link: nil, isCode: false),
            ("Upper", link: "artifact:A23", isCode: false),
            (" ", link: nil, isCode: false),
            ("Frag", link: "#a23", isCode: false),
            (" ", link: nil, isCode: false),
            ("Kit", link: "aere-artifact://kit/notebook.css", isCode: false),
        ])
        let linked = refs.linked(line, code: code)
        let links = linked.runs.compactMap { run -> (String, String)? in
            run.link.map { (String(linked[run.range].characters), $0.absoluteString) }
        }
        XCTAssertEqual(links.map(\.0), ["Upper", "Frag"])
        XCTAssertEqual(links.map(\.1), ["aere-artifact-ref:a23", "aere-artifact-ref:a23"])

        let segments = refs.segments(in: line, code: code)
        let segLinks = segments.flatMap { segment -> [(String, String)] in
            guard case .text(let attr) = segment else { return [] }
            return attr.runs.compactMap { run in
                run.link.map { (String(attr[run.range].characters), $0.absoluteString) }
            }
        }
        XCTAssertEqual(segLinks.map(\.0), ["Upper", "Frag"])
        XCTAssertEqual(segLinks.map(\.1), ["aere-artifact-ref:a23", "aere-artifact-ref:a23"])
    }

    func testPhoneRefsSkipsCodeAndKeepsArtifactLinksInlineBesideThreadPills() {
        let a23 = sampleArtifact(number: 23, title: "Homepage mockup")
        let refs = PhoneRefs(sampleProject(), artifacts: [a23])
        let (codeLine, codeRanges) = attributed([
            ("Keep ", link: nil, isCode: false),
            ("a23", link: nil, isCode: true),
            (" plain.", link: nil, isCode: false),
        ])
        XCTAssertTrue(refs.linked(codeLine, code: codeRanges).runs.allSatisfy { $0.link == nil })
        XCTAssertTrue(refs.segments(in: codeLine, code: codeRanges).allSatisfy {
            guard case .text(let attr) = $0 else { return false }
            return attr.runs.allSatisfy { $0.link == nil }
        })

        let (mixed, mixedCode) = attributed([
            ("Thread t3 updated ", link: nil, isCode: false),
            ("Homepage mockup", link: "artifact:a23", isCode: false),
            (" (a23, not a999).", link: nil, isCode: false),
        ])
        let segments = refs.segments(in: mixed, code: mixedCode)
        XCTAssertTrue(segments.contains { if case .thread(let info, _) = $0 { return info.label == "t3" }; return false })
        let artifactLinks = segments.flatMap { segment -> [(String, String)] in
            guard case .text(let attr) = segment else { return [] }
            return attr.runs.compactMap { run in
                run.link.map { (String(attr[run.range].characters), $0.absoluteString) }
            }
        }
        XCTAssertEqual(artifactLinks.map(\.0), ["Homepage mockup", "a23"])
        XCTAssertEqual(artifactLinks.map(\.1), ["aere-artifact-ref:a23", "aere-artifact-ref:a23"])
    }

    #if canImport(Darwin)
    func testPhoneRefsParsedMarkdownSkipsInlineCodeForArtifacts() {
        let a23 = sampleArtifact(number: 23, title: "Homepage mockup")
        let refs = PhoneRefs(sampleProject(), artifacts: [a23])
        let line = parsed("See [Homepage mockup](artifact:a23), `a23`, a23, and a999.")
        let linked = refs.linked(line)
        let links = linked.runs.compactMap { run -> (String, String)? in
            run.link.map { (String(linked[run.range].characters), $0.absoluteString) }
        }
        XCTAssertEqual(links.map(\.0), ["Homepage mockup", "a23"])
        XCTAssertEqual(links.map(\.1), ["aere-artifact-ref:a23", "aere-artifact-ref:a23"])
    }
    #endif
}

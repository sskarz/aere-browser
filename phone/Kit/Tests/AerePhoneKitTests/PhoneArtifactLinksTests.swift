import AereAgentKit
@testable import AerePhoneKit
import Foundation
import XCTest

final class PhoneArtifactLinksTests: XCTestCase {
    private let projectID = UUID()
    private let chatID = UUID()
    private let t3ID = UUID()

    private func sampleArtifact(number: Int = 23, title: String = "Homepage mockup", chat: UUID? = nil, profileID: UUID? = nil) -> RemoteArtifactItem {
        RemoteArtifactItem(id: UUID(), number: number, title: title, kind: "page", by: "t3", chat: chat ?? chatID, changed: Date(timeIntervalSince1970: 1_000), profileID: profileID)
    }

    private func sampleProject(id: UUID? = nil) -> RemoteProject {
        let t3 = RemoteThread(id: t3ID, label: "t3", title: "Fix export", agent: "claude", agentName: "Claude Code", group: "working")
        return RemoteProject(id: id ?? projectID, name: "Aere", threads: [t3])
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

    private func collectedLinks(_ text: AttributedString) -> [(String, String)] {
        text.runs.compactMap { run in
            run.link.map { (String(text[run.range].characters), $0.absoluteString) }
        }
    }

    #if canImport(Darwin)
    private func parsed(_ markdown: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        return (try? AttributedString(markdown: PhoneText.markdown(markdown), options: options)) ?? AttributedString(markdown)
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
        if let arabicDigits = URL(string: "artifact:a%D9%A2%D9%A3") {
            XCTAssertNil(AereInlineRefs.artifactID(inLink: arabicDigits))
        }
    }

    func testArtifactAddressRoundTripAndPressGuard() throws {
        let url = try XCTUnwrap(AereInlineRefs.address(ofArtifact: "A23"))
        XCTAssertEqual(url.absoluteString, "aere-artifact-ref:a23")
        XCTAssertEqual(AereInlineRefs.artifactRef(inPress: url), "a23")
        XCTAssertNil(AereInlineRefs.artifactRef(inPress: try XCTUnwrap(URL(string: "artifact:a23"))))
        XCTAssertNil(AereInlineRefs.artifactRef(inPress: try XCTUnwrap(URL(string: "aere-artifact://kit/notebook.css"))))
        XCTAssertNil(AereInlineRefs.address(ofArtifact: "a12345"))
        XCTAssertNil(AereInlineRefs.address(ofArtifact: "t23"))

        let id = UUID()
        let phoneURL = try XCTUnwrap(PhoneRefs.address(ofArtifactID: id))
        XCTAssertEqual(phoneURL.absoluteString, "aere-artifact-ref:\(id.uuidString)")
        XCTAssertEqual(PhoneRefs.artifactUUID(in: phoneURL), id)
        XCTAssertNil(PhoneRefs.artifactUUID(in: try XCTUnwrap(URL(string: "aere-artifact:\(id.uuidString)"))))
    }

    func testScanFindsBareAndHashArtifactsAndSkipsLookalikes() {
        let found = AereInlineRefs.scan("Compare t3 with a23, #a12, and **a7**.", threads: true, artifacts: true).map(\.found)
        XCTAssertEqual(found, [.thread("t3"), .artifact("a23"), .artifact("a12"), .artifact("a7")])
        XCTAssertEqual(AereInlineRefs.scan("See a23 and #a7.", threads: false, artifacts: false), [])

        for text in [
            "an a2.micro box",
            "open a2.pdf",
            "path/a23/file",
            "path/#a23/file",
            "a23/sub",
            "#a23/sub",
            "ba23",
            "abc#a23",
            "##a23",
            "a23b",
            "#a23b",
            "a23-draft",
            "#a23-draft",
            "email a23@example.com",
            "a12345",
            "#a12345",
            "curl http://example.com/?id=a23",
            "see https://example.com/a23/view",
            "see https://example.com/#a23",
        ] {
            let artifacts = AereInlineRefs.scan(text, threads: true, artifacts: true).filter {
                if case .artifact = $0.found { return true }
                return false
            }
            XCTAssertEqual(artifacts, [], text)
        }
    }

    // MARK: PhoneRefs — UUID routing & standalone scoping (P1)

    func testPhoneRefsArtifactOnlyIsNotEmptyAndRoutesResolvedUUID() throws {
        let a23 = sampleArtifact(number: 23, title: "Homepage mockup")
        let refs = PhoneRefs(nil, artifacts: [a23], chat: a23.chat)
        XCTAssertFalse(refs.isEmpty)
        XCTAssertEqual(refs.artifact("a23")?.id, a23.id)
        XCTAssertEqual(refs.artifact("A23")?.id, a23.id)
        XCTAssertNil(refs.artifact("a999"))

        let expected = "aere-artifact-ref:\(a23.id.uuidString)"
        let (line, code) = attributed([
            ("Open ", link: nil, isCode: false),
            ("Homepage mockup", link: "artifact:a23", isCode: false),
            (", ", link: nil, isCode: false),
            ("a23", link: nil, isCode: false),
            (", and #a23, not a999 or #a999.", link: nil, isCode: false),
        ])
        let links = collectedLinks(refs.linked(line, code: code))
        XCTAssertEqual(links.map(\.0), ["Homepage mockup", "a23", "#a23"])
        XCTAssertEqual(links.map(\.1), [expected, expected, expected])
    }

    func testStandaloneSameProfileCrossChatAndDifferentProfileDuplicateA1() {
        let profileA = UUID(), profileB = UUID(), profileC = UUID()
        let chatA = UUID(), chatSameProfile = UUID(), chatB = UUID(), chatOtherInB = UUID(), chatC = UUID()
        let a1ProfileA = sampleArtifact(number: 1, title: "Profile A doc", chat: chatA, profileID: profileA)
        let a1ProfileB = sampleArtifact(number: 1, title: "Profile B doc", chat: chatB, profileID: profileB)
        let combined = [a1ProfileA, a1ProfileB]

        // Same-profile cross-chat (e.g. a1 made in chatA or a predecessor chat) resolves cleanly in chatSameProfile.
        let refsSameA = PhoneRefs(nil, artifacts: combined, chat: chatSameProfile, profileID: profileA)
        XCTAssertEqual(refsSameA.artifact("a1")?.id, a1ProfileA.id)
        XCTAssertEqual(collectedLinks(refsSameA.linked(AttributedString("See a1 and #a1."))).map(\.1),
                       ["aere-artifact-ref:\(a1ProfileA.id.uuidString)", "aere-artifact-ref:\(a1ProfileA.id.uuidString)"])

        // Different profile resolves its own a1 UUID without collision (both nil and RemoteWire.noProject).
        let refsSameB = PhoneRefs(sampleProject(id: RemoteWire.noProject), artifacts: combined, chat: chatOtherInB, profileID: profileB)
        XCTAssertEqual(refsSameB.artifact("a1")?.id, a1ProfileB.id)
        XCTAssertEqual(collectedLinks(refsSameB.linked(AttributedString("See a1."))).map(\.1),
                       ["aere-artifact-ref:\(a1ProfileB.id.uuidString)"])

        // A third profile with no standalone artifacts never sees another profile's a1.
        let refsProfileC = PhoneRefs(nil, artifacts: combined, chat: chatC, profileID: profileC)
        XCTAssertNil(refsProfileC.artifact("a1"))
        XCTAssertTrue(collectedLinks(refsProfileC.linked(AttributedString("See a1."))).isEmpty)

        // Legacy host without chat profileID falls back safely to exact-chat matching (and drops duplicates with no chat).
        let refsLegacyA = PhoneRefs(nil, artifacts: combined, chat: chatA)
        XCTAssertEqual(refsLegacyA.artifact("a1")?.id, a1ProfileA.id)
        let refsLegacyOther = PhoneRefs(nil, artifacts: combined, chat: chatSameProfile)
        XCTAssertNil(refsLegacyOther.artifact("a1"))
        let refsNoChat = PhoneRefs(nil, artifacts: combined)
        XCTAssertNil(refsNoChat.artifact("a1"))
        XCTAssertTrue(collectedLinks(refsNoChat.linked(AttributedString("See a1."))).isEmpty)

        // Legacy item missing profileID matches only its owning chat when reading chat carries profileID.
        let legacyOwn = sampleArtifact(number: 2, title: "Legacy own", chat: chatSameProfile, profileID: nil)
        let legacyOther = sampleArtifact(number: 3, title: "Legacy other", chat: chatA, profileID: nil)
        let refsMixed = PhoneRefs(nil, artifacts: [legacyOwn, legacyOther], chat: chatSameProfile, profileID: profileA)
        XCTAssertEqual(refsMixed.artifact("a2")?.id, legacyOwn.id)
        XCTAssertNil(refsMixed.artifact("a3"))
    }

    func testRemoteArtifactAndChatStateProfileIDCodableBackwardsCompatibility() throws {
        let profile = UUID(), chat = UUID(), id = UUID()
        let item = RemoteArtifactItem(id: id, number: 5, title: "Doc", kind: "doc", by: "chat", chat: chat, changed: Date(timeIntervalSince1970: 1_000), profileID: profile)
        let decodedItem = try JSONDecoder().decode(RemoteArtifactItem.self, from: JSONEncoder().encode(item))
        XCTAssertEqual(decodedItem.profileID, profile)

        let legacyItemJSON = #"{"id":"\#(id.uuidString)","number":5,"title":"Doc","kind":"doc","version":1,"by":"chat","chat":"\#(chat.uuidString)","changed":1000,"picture":0}"#
        let legacyItem = try JSONDecoder().decode(RemoteArtifactItem.self, from: Data(legacyItemJSON.utf8))
        XCTAssertNil(legacyItem.profileID)

        var state = RemoteChatState(title: "Solo", agent: "codex", agentName: "Codex")
        state.profileID = profile
        let decodedState = try JSONDecoder().decode(RemoteChatState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(decodedState.profileID, profile)
    }

    // MARK: PhoneRefs — safety, code labels & rejected explicit links (P2)

    func testPhoneRefsFlattensUnknownForgedAndKitCSSLinks() {
        let a23 = sampleArtifact(number: 23, title: "Homepage mockup")
        let refs = PhoneRefs(sampleProject(), artifacts: [a23])
        let expected = "aere-artifact-ref:\(a23.id.uuidString)"
        let forgedUUID = UUID().uuidString
        let (line, code) = attributed([
            ("Missing", link: "artifact:a999", isCode: false),
            (" ", link: nil, isCode: false),
            ("Fake", link: "aere-artifact-ref:a999", isCode: false),
            (" ", link: nil, isCode: false),
            ("FakeUUID", link: "aere-artifact-ref:\(forgedUUID)", isCode: false),
            (" ", link: nil, isCode: false),
            ("Upper", link: "artifact:A23", isCode: false),
            (" ", link: nil, isCode: false),
            ("Frag", link: "#a23", isCode: false),
            (" ", link: nil, isCode: false),
            ("Kit", link: "aere-artifact://kit/notebook.css", isCode: false),
        ])
        let links = collectedLinks(refs.linked(line, code: code))
        XCTAssertEqual(links.map(\.0), ["Upper", "Frag"])
        XCTAssertEqual(links.map(\.1), [expected, expected])

        let segLinks = refs.segments(in: line, code: code).flatMap { segment -> [(String, String)] in
            guard case .text(let attr) = segment else { return [] }
            return collectedLinks(attr)
        }
        XCTAssertEqual(segLinks.map(\.0), ["Upper", "Frag"])
        XCTAssertEqual(segLinks.map(\.1), [expected, expected])
    }

    func testPhoneRefsDoesNotReinterpretRejectedExplicitLinkLabelAsBare() {
        let a23 = sampleArtifact(number: 23, title: "Homepage mockup")
        let refs = PhoneRefs(sampleProject(), artifacts: [a23])
        let expected = "aere-artifact-ref:\(a23.id.uuidString)"
        let (line, code) = attributed([
            ("a23", link: "artifact:a999", isCode: false),
            (" and a23", link: nil, isCode: false),
        ])

        let links = collectedLinks(refs.linked(line, code: code))
        XCTAssertEqual(links.map(\.0), ["a23"])
        XCTAssertEqual(links.map(\.1), [expected], "only the trailing bare a23 links, never the rejected explicit label")

        let segLinks = refs.segments(in: line, code: code).flatMap { segment -> [(String, String)] in
            guard case .text(let attr) = segment else { return [] }
            return collectedLinks(attr)
        }
        XCTAssertEqual(segLinks.map(\.0), ["a23"])
        XCTAssertEqual(segLinks.map(\.1), [expected])
    }

    func testPhoneRefsSkipsBareAndExplicitlyLinkedCodeSpans() {
        let a23 = sampleArtifact(number: 23, title: "Homepage mockup")
        let refs = PhoneRefs(sampleProject(), artifacts: [a23])
        let (codeLine, codeRanges) = attributed([
            ("Keep ", link: nil, isCode: false),
            ("a23", link: nil, isCode: true),
            (" and ", link: nil, isCode: false),
            ("a23", link: "artifact:a23", isCode: true),
            (" plain.", link: nil, isCode: false),
        ])
        XCTAssertTrue(collectedLinks(refs.linked(codeLine, code: codeRanges)).isEmpty)
        XCTAssertTrue(refs.segments(in: codeLine, code: codeRanges).allSatisfy {
            guard case .text(let attr) = $0 else { return false }
            return collectedLinks(attr).isEmpty
        })
    }

    func testMixedThreadAndLongArtifactLinkParagraphKeepsBothInline() {
        let a23 = sampleArtifact(number: 23, title: "Long mockup")
        let refs = PhoneRefs(sampleProject(), artifacts: [a23])
        let expected = "aere-artifact-ref:\(a23.id.uuidString)"
        let longTitle = String(repeating: "veryLongArtifactWord", count: 4)
        let (mixed, mixedCode) = attributed([
            ("Thread t3 updated ", link: nil, isCode: false),
            (longTitle, link: "artifact:a23", isCode: false),
            (" (#a23, not #a999).", link: nil, isCode: false),
        ])
        let segments = refs.segments(in: mixed, code: mixedCode)
        XCTAssertTrue(segments.contains { if case .thread(let info, _) = $0 { return info.label == "t3" }; return false })
        let artifactLinks = segments.flatMap { segment -> [(String, String)] in
            guard case .text(let attr) = segment else { return [] }
            return collectedLinks(attr)
        }
        XCTAssertEqual(artifactLinks.map(\.0), [longTitle, "#a23"])
        XCTAssertEqual(artifactLinks.map(\.1), [expected, expected])
    }

    #if canImport(Darwin)
    func testPhoneRefsParsedMarkdownSkipsCodeAndLinkedCodeLabels() {
        let a23 = sampleArtifact(number: 23, title: "Homepage mockup")
        let refs = PhoneRefs(sampleProject(), artifacts: [a23])
        let expected = "aere-artifact-ref:\(a23.id.uuidString)"
        let line = parsed("See [Homepage mockup](artifact:a23), [`a23`](artifact:a23), `a23`, #a23, [a23](artifact:a999), and a999.")
        let links = collectedLinks(refs.linked(line))
        XCTAssertEqual(links.map(\.0), ["Homepage mockup", "#a23"])
        XCTAssertEqual(links.map(\.1), [expected, expected])
    }

    func testPhoneRefsUnwrapsAdjacentAndAngleOrTitledCodeArtifactLinks() {
        let a23 = sampleArtifact(number: 23, title: "Homepage mockup")
        let refs = PhoneRefs(sampleProject(), artifacts: [a23])

        // Adjacent backticks on left, right, and both sides with multi-backtick spans never merge delimiters.
        for (source, expectedCode) in [
            ("`prev`[`a23`](artifact:a23)", ["prev", "a23"]),
            ("[`a23`](artifact:a23)`next`", ["a23", "next"]),
            ("`prev`[`a23`](artifact:a23)`next`", ["prev", "a23", "next"]),
            ("``prev``[``a23``](artifact:a23)``next``", ["prev", "a23", "next"]),
        ] {
            let line = refs.linked(parsed(source))
            XCTAssertTrue(collectedLinks(line).isEmpty, source)
            let codeSpans = line.runs.filter { $0.inlinePresentationIntent?.contains(.code) == true }
                .map { String(line[$0.range].characters) }
            XCTAssertEqual(codeSpans, expectedCode, source)
        }

        // Standard Markdown angle-bracket and titled artifact destinations unwrap cleanly while web links stay links.
        for source in [
            "[`a23`](<artifact:a23>)",
            "[`a23`](<artifact:a23> \"Title\")",
            "[`a23`](<artifact:a23>\n\"Title\")",
            "[`a23`](artifact:a23 \"Title\")",
            "[`a23`](artifact:a23\n\"Title\")",
            "[`a23`](artifact:a23 'Title')",
            "[`a23`](artifact:a23 (Title))",
            "[`a23`](<#a23>)",
            "[`a23`](<aere-artifact-ref:a23> \"Ref\")",
        ] {
            let line = refs.linked(parsed(source))
            XCTAssertTrue(collectedLinks(line).isEmpty, source)
            let codeSpans = line.runs.filter { $0.inlinePresentationIntent?.contains(.code) == true }
                .map { String(line[$0.range].characters) }
            XCTAssertEqual(codeSpans, ["a23"], source)
        }

        // Missing separator between <artifact:a23> and a title opener is not treated as a valid titled destination.
        let unseparated = "[`a23`](<artifact:a23>\"Title\")"
        XCTAssertEqual(PhoneText.markdown(unseparated), unseparated)

        let web = refs.linked(parsed("[`a23`](<https://example.com>)"))
        XCTAssertEqual(collectedLinks(web).map(\.1), ["https://example.com"])
    }
    #endif
}

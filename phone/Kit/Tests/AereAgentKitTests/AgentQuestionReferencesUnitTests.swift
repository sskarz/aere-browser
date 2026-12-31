@testable import AereAgentKit
import Foundation
import XCTest

final class AgentQuestionReferencesUnitTests: XCTestCase {
    private let a1 = AgentQuestionArtifact(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, number: 1, title: "Home page", kind: "page", version: 1)
    private let a2 = AgentQuestionArtifact(id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!, number: 2, title: "Model Defaults", kind: "design", version: 2)
    private let a3 = AgentQuestionArtifact(id: UUID(uuidString: "00000000-0000-0000-0000-000000000003")!, number: 3, title: "Plan usage rings", kind: "doc", version: 4)

    func testExtractsWordBoundaryArtifactHandles() {
        XCTAssertEqual(AgentQuestionReferences.artifactNumbers(in: "Which layout in a2 do you want?"), [2])
        XCTAssertEqual(AgentQuestionReferences.artifactNumbers(in: "Pick from (a2): A, B, or C?"), [2])
        XCTAssertEqual(AgentQuestionReferences.artifactNumbers(in: "Compare a3 and a1, then check a2."), [3, 1, 2])
        XCTAssertEqual(AgentQuestionReferences.artifactNumbers(in: "See A2 for details."), [2])
        XCTAssertEqual(AgentQuestionReferences.artifactNumbers(in: "Keep [a2]? Check a2's header too."), [2])
        XCTAssertEqual(AgentQuestionReferences.artifactNumbers(in: "Diff between a1–a3!"), [1, 3])
    }

    func testIgnoresURLsCodeIdentifiersAndInvalidHandles() {
        let noisy = """
        Open https://a2.example/page and http://foo.com?id=a3 and www.a4.example.
        See file://a5/index.html and a6.html and a7.example.
        Inline code `a8` and multi-backtick ``code ` with a20`` and ```nested ` `` a21```.
        Markdown link destinations [layout](https://example.com/a22) and [doc](file:///tmp/a23/out.md).
        ```
        let x = a9
        ```
        ~~~
        a10
        ~~~

            indented four spaces a24
        \tindented tab a25

        Also ignore foo_a11, a12_bar, a13b, beta2, sha256, user@a14.com, /tmp/a15/out, #a16, key:a17, a0, a18-v1, a19/v2.

        ```
        unclosed fence a26
        """
        XCTAssertEqual(AgentQuestionReferences.artifactNumbers(in: noisy), [])
    }

    func testDelimiterAwareNegativeFixturesWithMatchingInventory() {
        let all = [a1, a2, a3]

        // Indented code blocks referencing existing inventory handles must NOT match.
        // Because code-block tokens are not explicit prose artifact handles, a same-turn fallback still applies.
        let indented = AgentChatQuestion(text: "Which error happens?\n\n    check a2\n\tverify a3", options: [.init(label: "Retry")])
        XCTAssertNil(AgentQuestionReferences.linkedArtifact(for: indented, in: all))
        XCTAssertEqual(AgentQuestionReferences.linkedArtifact(for: indented, in: all, fallbackID: a1.id), a1)

        // Multi-backtick span containing an embedded single backtick must hide matching inventory handle `a2`.
        let multiBacktick = AgentChatQuestion(text: "Use ``label ` a2`` here?", options: [.init(label: "Yes")])
        XCTAssertNil(AgentQuestionReferences.linkedArtifact(for: multiBacktick, in: all))

        // Markdown link destination must be ignored, while link label text still matches.
        let destOnly = AgentChatQuestion(text: "Inspect [the layout](https://example.com/a2)?", options: [.init(label: "OK")])
        XCTAssertNil(AgentQuestionReferences.linkedArtifact(for: destOnly, in: all))
        let labelMatches = AgentChatQuestion(text: "Compare [Review a3](https://example.com/a1)?", options: [.init(label: "OK")])
        XCTAssertEqual(AgentQuestionReferences.linkedArtifact(for: labelMatches, in: all), a3)

        // Unclosed fenced code block hides trailing handles.
        let unclosedFence = AgentChatQuestion(text: "Fix this?\n```swift\nlet v = a2", options: [.init(label: "Fix")])
        XCTAssertNil(AgentQuestionReferences.linkedArtifact(for: unclosedFence, in: all))

        // Fenced code blocks nested inside blockquotes must NOT match matching inventory handles.
        let quotedFence = AgentChatQuestion(text: "Is this right?\n> ```swift\n> let x = a2\n> ```", options: [.init(label: "Yes")])
        XCTAssertNil(AgentQuestionReferences.linkedArtifact(for: quotedFence, in: all))

        // Nested blockquote tilde fence must NOT match matching inventory handles.
        let nestedQuotedFence = AgentChatQuestion(text: "Check:\n> > ~~~\n> > a3\n> > ~~~", options: [.init(label: "Yes")])
        XCTAssertNil(AgentQuestionReferences.linkedArtifact(for: nestedQuotedFence, in: all))

        // Quoted indented code block after a blank quoted line must NOT match.
        let quotedIndented = AgentChatQuestion(text: "Check snippet:\n>\n>     let v = a2", options: [.init(label: "Yes")])
        XCTAssertNil(AgentQuestionReferences.linkedArtifact(for: quotedIndented, in: all))

        // Quoted prose outside the fence still matches, and exiting a blockquote closes an unclosed quoted fence.
        let quotedProseAfterFence = AgentChatQuestion(text: "> ```\n> a1\n> ```\n> Check a2?", options: [.init(label: "Yes")])
        XCTAssertEqual(AgentQuestionReferences.linkedArtifact(for: quotedProseAfterFence, in: all), a2)
        let unclosedQuotedFence = AgentChatQuestion(text: "> ```\n> a1\nCan you review a2?", options: [.init(label: "Yes")])
        XCTAssertEqual(AgentQuestionReferences.linkedArtifact(for: unclosedQuotedFence, in: all), a2)
    }

    func testLinkedArtifactMatchesExistingAndIgnoresMissing() {
        let all = [a1, a2, a3]
        let missing = AgentChatQuestion(text: "Is a100 ready?", options: [.init(label: "Yes")])
        XCTAssertNil(AgentQuestionReferences.linkedArtifact(for: missing, in: all))

        let urlOnly = AgentChatQuestion(text: "Check https://a2.example before shipping?", options: [.init(label: "Yes")])
        XCTAssertNil(AgentQuestionReferences.linkedArtifact(for: urlOnly, in: all))

        let explicit = AgentChatQuestion(text: "Which Model Defaults layout in a2 do you want?", options: [.init(label: "A"), .init(label: "B")])
        XCTAssertEqual(AgentQuestionReferences.linkedArtifact(for: explicit, in: all), a2)
    }

    func testExplicitMentionBeatsFallbackAndChecksPriorityOrder() {
        let all = [a1, a2, a3]
        let explicitBeatsFallback = AgentChatQuestion(text: "Ship a2 instead of the latest draft?", options: [.init(label: "Yes")])
        XCTAssertEqual(AgentQuestionReferences.linkedArtifact(for: explicitBeatsFallback, in: all, fallbackID: a1.id), a2)

        let textBeatsHeader = AgentChatQuestion(header: "a1", text: "Check a3 first?", options: [.init(label: "a2")])
        XCTAssertEqual(AgentQuestionReferences.linkedArtifact(for: textBeatsHeader, in: all, fallbackID: a1.id), a3)

        let headerBeatsOption = AgentChatQuestion(header: "About a3", text: "Which one?", options: [.init(label: "Match a1")])
        XCTAssertEqual(AgentQuestionReferences.linkedArtifact(for: headerBeatsOption, in: all), a3)

        let optionMatches = AgentChatQuestion(text: "Which layout?", options: [.init(label: "Keep current"), .init(label: "Use a2")])
        XCTAssertEqual(AgentQuestionReferences.linkedArtifact(for: optionMatches, in: all), a2)

        let fallbackUsed = AgentChatQuestion(text: "Ship this now?", options: [.init(label: "Yes"), .init(label: "No")])
        XCTAssertEqual(AgentQuestionReferences.linkedArtifact(for: fallbackUsed, in: all, fallbackID: a3.id), a3)

        let explicitMissingSuppressesFallback = AgentChatQuestion(text: "Compare with a99?", options: [.init(label: "Yes")])
        XCTAssertNil(AgentQuestionReferences.linkedArtifact(for: explicitMissingSuppressesFallback, in: all, fallbackID: a3.id))

        let deletedFallbackIgnored = AgentChatQuestion(text: "Ship this?", options: [.init(label: "Yes")])
        XCTAssertNil(AgentQuestionReferences.linkedArtifact(for: deletedFallbackIgnored, in: all, fallbackID: UUID()))
    }

    func testDuplicateNumbersPreferLatestVersion() {
        let older = AgentQuestionArtifact(id: UUID(), number: 2, title: "Old draft", kind: "page", version: 1)
        let newer = AgentQuestionArtifact(id: UUID(), number: 2, title: "New draft", kind: "design", version: 3)
        let question = AgentChatQuestion(text: "Approve a2?", options: [.init(label: "Yes")])
        XCTAssertEqual(AgentQuestionReferences.linkedArtifact(for: question, in: [older, newer]), newer)
    }

    func testArtifactFormattingAndAccessibility() {
        XCTAssertEqual(a2.handle, "a2")
        XCTAssertEqual(a2.kindLabel, "Design")
        XCTAssertEqual(a2.chipTitle, "a2 · Model Defaults")
        XCTAssertEqual(a2.metaLine, "Design · v2")
        XCTAssertEqual(a2.spokenLabel, "Artifact a2, Model Defaults, design, version 2")

        let unnamed = AgentQuestionArtifact(id: UUID(), number: 5, title: "  ", kind: "IMAGE", version: 0)
        XCTAssertEqual(unnamed.chipTitle, "a5")
        XCTAssertEqual(unnamed.kindLabel, "Image")
        XCTAssertEqual(unnamed.metaLine, "Image")
    }

    func testCompactQuestionTextAndClampState() {
        let messy = "  Batch pieces 42   and 43\r\n\r\n\r\n  in one PR,   or ship piece 42 first\twith fixtures?  "
        let compacted = AgentQuestionText.compact(messy)
        XCTAssertEqual(compacted, "Batch pieces 42 and 43\n\nin one PR, or ship piece 42 first with fixtures?")
        XCTAssertEqual(AgentQuestionText.singleLine(messy), "Batch pieces 42 and 43 in one PR, or ship piece 42 first with fixtures?")
        XCTAssertTrue(AgentQuestionText.likelyWrapsPastTwoLines(compacted))
        XCTAssertFalse(AgentQuestionText.likelyWrapsPastTwoLines("Install Rust and Zig?"))
        XCTAssertTrue(AgentQuestionText.likelyWrapsPastTwoLines(String(repeating: "a", count: AgentQuestionText.clampCharacterHint + 1)))

        var state = AgentQuestionText.ClampState()
        XCTAssertFalse(state.isExpanded)
        XCTAssertEqual(state.lineLimit, 2)
        XCTAssertEqual(state.toggleTitle, "More…")
        XCTAssertEqual(state.toggleAccessibilityLabel, "Show the whole question")

        state.toggle()
        XCTAssertTrue(state.isExpanded)
        XCTAssertNil(state.lineLimit)
        XCTAssertEqual(state.toggleTitle, "Less")
        XCTAssertEqual(state.toggleAccessibilityLabel, "Show less of the question")

        XCTAssertTrue(AgentQuestionText.overflowsTwoLines(fullHeight: 68, clampedHeight: 44))
        XCTAssertFalse(AgentQuestionText.overflowsTwoLines(fullHeight: 44.5, clampedHeight: 44))
        XCTAssertFalse(AgentQuestionText.overflowsTwoLines(fullHeight: 44, clampedHeight: 0))
    }

    func testSameTurnArtifactIDRespectsTurnBoundaryAndSkipsNilEntries() {
        struct Entry {
            var startsTurn = false
            var artifactID: UUID?
        }

        // Empty list returns nil.
        XCTAssertNil(AgentQuestionReferences.sameTurnArtifactID(in: [Entry](), startsTurn: \.startsTurn, artifactID: \.artifactID))

        // Returns latest non-nil artifact in current turn.
        let earlier = [Entry(startsTurn: true), Entry(artifactID: a1.id), Entry(startsTurn: true), Entry(artifactID: a2.id), Entry(artifactID: a3.id), Entry()]
        XCTAssertEqual(AgentQuestionReferences.sameTurnArtifactID(in: earlier, startsTurn: \.startsTurn, artifactID: \.artifactID), a3.id)

        // Stops at turn boundary and does not leak earlier turn's artifact.
        let crossed = [Entry(startsTurn: true), Entry(artifactID: a1.id), Entry(startsTurn: true), Entry(artifactID: nil)]
        XCTAssertNil(AgentQuestionReferences.sameTurnArtifactID(in: crossed, startsTurn: \.startsTurn, artifactID: \.artifactID))

        // Non-turn-starting entries (e.g. card answers) after the artifact do not hide it.
        let afterAnswer = [Entry(startsTurn: true), Entry(artifactID: a2.id), Entry(startsTurn: false)]
        XCTAssertEqual(AgentQuestionReferences.sameTurnArtifactID(in: afterAnswer, startsTurn: \.startsTurn, artifactID: \.artifactID), a2.id)

        // Explicit missing prose handle still suppresses a valid same-turn fallback.
        let fallbackID = AgentQuestionReferences.sameTurnArtifactID(in: afterAnswer, startsTurn: \.startsTurn, artifactID: \.artifactID)
        let missing = AgentChatQuestion(text: "Compare with a99?", options: [.init(label: "Yes")])
        XCTAssertNil(AgentQuestionReferences.linkedArtifact(for: missing, in: [a1, a2], fallbackID: fallbackID))
    }
}

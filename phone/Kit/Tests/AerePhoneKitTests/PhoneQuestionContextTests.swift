@testable import AereAgentKit
@testable import AerePhoneKit
import Foundation
import XCTest

final class PhoneQuestionContextTests: XCTestCase {
    private let chatID = UUID(uuidString: "10000000-0000-0000-0000-000000000001")!
    private let a1 = RemoteArtifactItem(
        id: UUID(uuidString: "20000000-0000-0000-0000-000000000001")!,
        number: 1,
        title: "Why the login test fails",
        kind: "doc",
        version: 1,
        by: "t3",
        chat: UUID(uuidString: "10000000-0000-0000-0000-000000000001")!,
        changed: Date()
    )
    private let a2 = RemoteArtifactItem(
        id: UUID(uuidString: "20000000-0000-0000-0000-000000000002")!,
        number: 2,
        title: "Photo grid, two ways",
        kind: "design",
        version: 3,
        by: "t4",
        chat: UUID(uuidString: "10000000-0000-0000-0000-000000000002")!,
        changed: Date()
    )

    func testRemoteArtifactItemConvertsAndLinksInQuestion() {
        let converted = AgentQuestionArtifact(a2)
        XCTAssertEqual(converted.id, a2.id)
        XCTAssertEqual(converted.number, 2)
        XCTAssertEqual(converted.handle, "a2")
        XCTAssertEqual(converted.title, "Photo grid, two ways")
        XCTAssertEqual(converted.kind, "design")
        XCTAssertEqual(converted.version, 3)
        XCTAssertEqual(converted.metaLine, "Design · v3")

        let question = AgentChatQuestion(text: "Which grid in a2 looks right?", options: [.init(label: "Same height"), .init(label: "Same width")])
        let linked = AgentQuestionReferences.linkedArtifact(for: question, in: [a1, a2])
        XCTAssertEqual(linked?.id, a2.id)
    }

    func testRemoteArtifactItemIgnoresMissingAndURLs() {
        let missing = AgentChatQuestion(text: "Ship a100?", options: [.init(label: "Yes")])
        XCTAssertNil(AgentQuestionReferences.linkedArtifact(for: missing, in: [a1, a2]))

        let url = AgentChatQuestion(text: "Check https://a2.example first?", options: [.init(label: "Yes")])
        XCTAssertNil(AgentQuestionReferences.linkedArtifact(for: url, in: [a1, a2]))
    }

    func testRemoteArtifactFallbackWorksOnlyWhenPresent() {
        let plain = AgentChatQuestion(text: "Keep this version?", options: [.init(label: "Yes"), .init(label: "No")])
        XCTAssertEqual(AgentQuestionReferences.linkedArtifact(for: plain, in: [a1, a2], fallbackID: a1.id)?.id, a1.id)
        XCTAssertNil(AgentQuestionReferences.linkedArtifact(for: plain, in: [a1, a2], fallbackID: UUID()))
        _ = chatID
    }

    func testSameTurnArtifactIDWiresRemoteEntryCardAnswersAndRefusedState() {
        func artifactEntry(id: Int, artifactID: UUID?, state: String, handle: String = "a1") -> RemoteEntry {
            var entry = RemoteEntry(id: id, kind: "card", text: "Artifact")
            let idJSON = artifactID.map { "\"\($0.uuidString)\"" } ?? "null"
            entry.card = #"{"id":"\#(UUID().uuidString)","kind":{"artifact":{"_0":{"artifact":\#(idJSON),"by":"t3","handle":"\#(handle)","isFromThread":false,"isStorageFull":false,"kind":"page","note":"","state":"\#(state)","title":"Demo","version":1}}}}"#
            return entry
        }

        let oldUser = RemoteEntry(id: 1, kind: "user", text: "Earlier turn")
        let oldArtifact = artifactEntry(id: 2, artifactID: a1.id, state: "saved", handle: "a1")
        let newUser = RemoteEntry(id: 3, kind: "user", text: "Current turn")
        let refused = artifactEntry(id: 4, artifactID: a2.id, state: "refused", handle: "a2")
        let saved = artifactEntry(id: 5, artifactID: a2.id, state: "saved", handle: "a2")
        var cardAnswer = RemoteEntry(id: 6, kind: "user", text: "Library: Luxon")
        cardAnswer.from = RemoteEntry.cardAnswers

        // Stops at current turn boundary; ignores refused cards and cardAnswers entries.
        XCTAssertNil(AgentQuestionReferences.sameTurnArtifactID(in: [oldUser, oldArtifact, newUser, refused]))
        XCTAssertEqual(AgentQuestionReferences.sameTurnArtifactID(in: [oldUser, oldArtifact, newUser, saved, cardAnswer]), a2.id)

        // Explicit missing prose handle suppresses fallback on iOS too.
        let fallbackID = AgentQuestionReferences.sameTurnArtifactID(in: [newUser, saved])
        let missing = AgentChatQuestion(text: "Compare with a99?", options: [.init(label: "Yes")])
        XCTAssertNil(AgentQuestionReferences.linkedArtifact(for: missing, in: [a1, a2], fallbackID: fallbackID))
    }
}

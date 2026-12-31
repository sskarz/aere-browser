@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

@MainActor
final class AgentPaneQuestionCardUnitTests: AereUnitTestCase {
    private let sampleArtifact = AgentQuestionArtifact(
        id: UUID(uuidString: "30000000-0000-0000-0000-000000000002")!,
        number: 2,
        title: "Model Defaults",
        kind: "design",
        version: 2
    )

    private func makeRequest(for question: AgentChatQuestion) -> AgentChatPermissionRequest {
        let options = question.options.enumerated().map {
            AgentChatPermissionRequest.Option(id: "choice.\($0.offset)", name: $0.element.label, kind: "allow_once")
        } + [.init(id: AgentChatQuestion.skipID, name: "Skip", kind: "reject_once")]
        let call = AgentChatToolCall(id: "q1", title: question.text, kind: "other", status: .pending)
        return AgentChatPermissionRequest(id: "req-1", toolCall: call, options: options, question: question)
    }

    func testVerboseQuestionClampsToTwoLinesAndTogglesHeight() {
        let verbose = "Batch pieces 42 and 43 in one PR, or ship piece 42 first with its own fixtures, migration notes, and cross-device verification before starting piece 43 and updating the shared documentation?"
        let question = AgentChatQuestion(text: verbose, options: [.init(label: "Ship piece 42 first"), .init(label: "Batch 42 & 43")])
        let card = AgentPaneQuestionCard(request: makeRequest(for: question), question: question, agentName: "Codex", logo: nil)
        var heightChanges = 0
        card.onHeightChange = { heightChanges += 1 }
        let width: CGFloat = 380
        let collapsedHeight = card.height(forWidth: width)
        card.frame = NSRect(x: 0, y: 0, width: width, height: collapsedHeight)
        card.layoutSubtreeIfNeeded()

        XCTAssertTrue(card.isQuestionTruncated)
        XCTAssertFalse(card.isQuestionExpanded)
        XCTAssertFalse(card.moreButton.isHidden)
        XCTAssertEqual(card.moreButton.title, "More…")
        XCTAssertEqual(card.moreButton.accessibilityLabel(), "Show the whole question")

        card.toggleQuestionExpanded()
        let expandedHeight = card.height(forWidth: width)
        card.frame = NSRect(x: 0, y: 0, width: width, height: expandedHeight)
        card.layoutSubtreeIfNeeded()

        XCTAssertTrue(card.isQuestionExpanded)
        XCTAssertEqual(card.moreButton.title, "Less")
        XCTAssertEqual(card.moreButton.accessibilityLabel(), "Show less of the question")
        XCTAssertGreaterThan(expandedHeight, collapsedHeight)
        XCTAssertEqual(heightChanges, 1)

        card.toggleQuestionExpanded()
        XCTAssertEqual(card.height(forWidth: width), collapsedHeight)
        XCTAssertEqual(heightChanges, 2)
    }

    func testShortQuestionHidesMoreButton() {
        let question = AgentChatQuestion(text: "Install Rust and Zig?", options: [.init(label: "Yes"), .init(label: "No")])
        let card = AgentPaneQuestionCard(request: makeRequest(for: question), question: question, agentName: "Claude Code", logo: nil)
        card.frame = NSRect(x: 0, y: 0, width: 420, height: card.height(forWidth: 420))
        card.layoutSubtreeIfNeeded()

        XCTAssertFalse(card.isQuestionTruncated)
        XCTAssertTrue(card.moreButton.isHidden)
        XCTAssertNil(card.artifactRow)
        XCTAssertNil(card.threadFooter)
    }

    func testLinkedArtifactRowAndThreadFooterFireImmediately() {
        let question = AgentChatQuestion(text: "Which layout in a2 do you want?", options: [.init(label: "Option A"), .init(label: "Option B")])
        let card = AgentPaneQuestionCard(
            request: makeRequest(for: question),
            question: question,
            agentName: "Antigravity",
            logo: nil,
            linkedArtifact: sampleArtifact,
            threadTitle: "Redesign a2 mockup · t27"
        )
        card.frame = NSRect(x: 0, y: 0, width: 440, height: card.height(forWidth: 440))
        card.layoutSubtreeIfNeeded()

        var openedArtifactID: UUID?
        var viewedThread = false
        card.onOpenArtifact = { openedArtifactID = $0 }
        card.onViewThread = { viewedThread = true }

        guard let artifactRow = card.artifactRow, let footer = card.threadFooter else {
            return XCTFail("Expected artifact row and thread footer")
        }
        // Reading context / opening the artifact / viewing the thread work immediately during the answer guard.
        artifactRow.openButton.performClick(nil)
        XCTAssertEqual(openedArtifactID, sampleArtifact.id)

        footer.viewButton.performClick(nil)
        XCTAssertTrue(viewedThread)
    }

    func testCoordinatorCardRowWiresArtifactOpenViewThreadAndClamp() {
        let verbose = "Batch pieces 42 and 43 in one PR, or ship piece 42 first with its own fixtures, migration notes, and cross-device check before touching piece 43?"
        let question = AgentChatQuestion(text: verbose + " See a2.", options: [.init(label: "Ship 42"), .init(label: "Batch")])
        let threadID = UUID()
        let cardModel = AgentPaneCard(kind: .question(thread: threadID, threadTitle: "t27 · Redesign a2", requestID: "req-1", question: question, answer: nil))
        let entry = AgentPaneEntry(id: 42, kind: .card(cardModel))
        let row = AgentPaneCardRow(entry: entry)
        row.questionArtifacts = { [self.sampleArtifact] }

        var actions: [String] = []
        var heightChanges = 0
        row.onAction = { _, action in actions.append(action) }
        row.onHeightChange = { heightChanges += 1 }

        let width: CGFloat = 380
        let collapsed = row.height(forWidth: width)
        row.frame = NSRect(x: 0, y: 0, width: width, height: collapsed)
        row.layoutSubtreeIfNeeded()

        guard let more = row.button(for: "more") else { return XCTFail("Missing more button") }
        XCTAssertFalse(more.isHidden)
        more.performClick(nil)
        XCTAssertGreaterThan(row.height(forWidth: width), collapsed)
        XCTAssertGreaterThanOrEqual(heightChanges, 1)

        guard let view = row.button(for: "view") else { return XCTFail("Missing view footer button") }
        XCTAssertEqual(view.identifier?.rawValue, "aere.card.42.view")
        view.performClick(nil)
        XCTAssertTrue(actions.contains("view"))

        guard let artifactOpen = row.subviews.compactMap({ $0 as? AgentQuestionArtifactRow }).first?.openButton else {
            return XCTFail("Missing coordinator card artifact row")
        }
        artifactOpen.performClick(nil)
        XCTAssertTrue(actions.contains("openArtifact.\(sampleArtifact.id.uuidString)"))
    }

    func testStandaloneLongQuestionRetainsTrailingTextAfterExpansion() {
        let filler = String(repeating: "Detailed migration context for standalone approval check. ", count: 25)
        let marker = "END_MARKER_1600"
        let full = filler + marker
        XCTAssertGreaterThan(full.count, 1_200)
        let question = AgentChatQuestion(text: full, options: [.init(label: "Approve"), .init(label: "Cancel")])
        let card = AgentPaneQuestionCard(request: makeRequest(for: question), question: question, agentName: "Codex", logo: nil)
        let width: CGFloat = 380
        let collapsedHeight = card.height(forWidth: width)
        card.frame = NSRect(x: 0, y: 0, width: width, height: collapsedHeight)
        card.layoutSubtreeIfNeeded()

        XCTAssertTrue(card.isQuestionTruncated)
        XCTAssertTrue(card.questionText.hasSuffix(marker))
        // Accessibility summary stays capped separately from displayed text.
        XCTAssertFalse((card.accessibilityLabel() ?? "").contains(marker))

        card.toggleQuestionExpanded()
        let expandedHeight = card.height(forWidth: width)
        XCTAssertGreaterThan(expandedHeight, collapsedHeight)
        XCTAssertTrue(card.questionText.hasSuffix(marker))
    }

    func testCoordinatorMultiSelectQuestionUsesPrimaryFooterControl() {
        let question = AgentChatQuestion(text: "Which targets should ship?", options: [.init(label: "Mac"), .init(label: "iPhone")], multiSelect: true)
        let cardModel = AgentPaneCard(kind: .question(thread: UUID(), threadTitle: "t14 · Release", requestID: "req-ms", question: question, answer: nil))
        let entry = AgentPaneEntry(id: 55, kind: .card(cardModel))
        let row = AgentPaneCardRow(entry: entry)
        row.frame = NSRect(x: 0, y: 0, width: 400, height: row.height(forWidth: 400))
        row.layoutSubtreeIfNeeded()

        let footers = row.subviews.compactMap { $0 as? AgentQuestionThreadFooter }
        XCTAssertEqual(footers.count, 1)
        XCTAssertEqual(footers.first?.viewButton.title, "Answer in thread ↗")
        XCTAssertEqual(footers.first?.viewButton.isPrimary, true)
        XCTAssertEqual(footers.first?.viewButton.identifier?.rawValue, "aere.card.55.view")
        XCTAssertEqual(row.buttons.count, 0)
    }

    func testCoordinatorChangeQuestionHasSinglePrimaryFooter() {
        let change = AgentProjectChange(project: "Aere", instructions: .init(old: "a", new: "b"))
        let question = change.asked
        let cardModel = AgentPaneCard(kind: .question(thread: UUID(), threadTitle: "t12 · Settings", requestID: "req-2", question: question, answer: nil))
        let entry = AgentPaneEntry(id: 77, kind: .card(cardModel))
        let row = AgentPaneCardRow(entry: entry)
        row.frame = NSRect(x: 0, y: 0, width: 400, height: row.height(forWidth: 400))
        row.layoutSubtreeIfNeeded()

        XCTAssertNotNil(row.button(for: "view"))
        let footers = row.subviews.compactMap { $0 as? AgentQuestionThreadFooter }
        XCTAssertEqual(footers.count, 1)
        XCTAssertEqual(footers.first?.viewButton.title, "View thread ↗")
        XCTAssertEqual(footers.first?.viewButton.isPrimary, true)
        XCTAssertEqual(footers.first?.viewButton.identifier?.rawValue, "aere.card.77.view")
        XCTAssertEqual(row.buttons.count, 0)
    }

    func testRemoteMacSameTurnFallbackWiresCardAnswersAndRefusedState() {
        let earlierArtifactID = UUID(uuidString: "40000000-0000-0000-0000-000000000001")!
        let currentArtifactID = UUID(uuidString: "40000000-0000-0000-0000-000000000002")!

        func remoteArtifactEntry(id: Int, artifactID: UUID, state: String) -> RemoteEntry {
            var entry = RemoteEntry(id: id, kind: "card", text: "Artifact")
            entry.card = #"{"id":"\#(UUID().uuidString)","kind":{"artifact":{"_0":{"artifact":"\#(artifactID.uuidString)","by":"t3","handle":"a2","isFromThread":false,"isStorageFull":false,"kind":"page","note":"","state":"\#(state)","title":"Demo","version":1}}}}"#
            return entry
        }

        let oldUser = RemoteIn.entry(RemoteEntry(id: 1, kind: "user", text: "Earlier turn"))
        let oldArtifact = RemoteIn.entry(remoteArtifactEntry(id: 2, artifactID: earlierArtifactID, state: "saved"))
        let prompt = RemoteIn.entry(RemoteEntry(id: 3, kind: "user", text: "Current turn"))
        let savedArtifact = RemoteIn.entry(remoteArtifactEntry(id: 4, artifactID: currentArtifactID, state: "saved"))
        var wireCardAnswer = RemoteEntry(id: 5, kind: "user", text: "Library: Luxon")
        wireCardAnswer.from = RemoteEntry.cardAnswers
        let cardAnswer = RemoteIn.entry(wireCardAnswer)
        let refusedArtifact = RemoteIn.entry(remoteArtifactEntry(id: 6, artifactID: currentArtifactID, state: "refused"))

        XCTAssertTrue(cardAnswer.joinedTurn)
        XCTAssertFalse(AgentPaneChat.startsTurn(cardAnswer))

        let fallback = RemoteChatView.sameTurnArtifactID(in: [oldUser, oldArtifact, prompt, savedArtifact, cardAnswer])
        XCTAssertEqual(fallback, currentArtifactID)

        // Ask with no explicit handle resolves the same-turn artifact across both remote Mac and iPhone.
        let implicit = AgentChatQuestion(text: "Keep this layout?", options: [.init(label: "Yes"), .init(label: "No")])
        let currentArtifact = AgentQuestionArtifact(id: currentArtifactID, number: 2, title: "Demo", kind: "page", version: 1)
        XCTAssertEqual(AgentQuestionReferences.linkedArtifact(for: implicit, in: [currentArtifact], fallbackID: fallback), currentArtifact)

        // Refused card after a new prompt must not fall back across the turn boundary.
        XCTAssertNil(RemoteChatView.sameTurnArtifactID(in: [oldUser, oldArtifact, prompt, refusedArtifact]))
    }
}

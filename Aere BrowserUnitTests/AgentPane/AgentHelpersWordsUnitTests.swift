@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (2026-12-29) An agent's helpers work while it writes its answer: the answer stays in one piece, also in chats saved before.
@MainActor
final class AgentHelpersWordsUnitTests: AereUnitTestCase {
    private typealias Entry = ProjectChatRecord.Entry

    private func makeChat() -> AgentPaneChat {
        let choice = AgentPaneAgentChoice(kind: .opencode, displayName: "OpenCode", isAvailable: true, unavailableReason: nil, models: [])
        let chat = AgentPaneChat(choice: choice, workplace: .sameFolder(FileManager.default.temporaryDirectory))
        addTeardownBlock { MainActor.assumeIsolated { chat.close() } }
        return chat
    }

    private func step(_ id: String, _ status: AgentChatToolStatus = .completed, byHelper: Bool = true) -> AgentChatToolCall {
        var call = AgentChatToolCall(id: id, title: "Search", kind: "search", status: status)
        call.isByHelper = byHelper
        return call
    }

    private func rows(_ chat: AgentPaneChat) -> [String] {
        chat.entries.map { entry in
            switch entry.kind {
            case .user: "user"
            case .agent(let text): text
            case .notice(let text, _): text
            case .activity(let activity): activity.tools.map(\.id).joined(separator: ",")
            case .card: "card"
            }
        }
    }

    func testAHelpersStepDoesntCutTheAnswer() {
        let chat = makeChat()
        chat.handle(.toolCall(step("own", byHelper: false)))
        chat.handle(.messageChunk("No valid "))
        chat.handle(.toolCall(step("h1", .inProgress)))
        chat.handle(.messageChunk("coupon "))
        // Some agents tell of a step only when it ended.
        chat.handle(.toolCallUpdate(step("h2")))
        chat.handle(.toolCallUpdate(step("h1")))
        chat.handle(.messageChunk("code."))
        XCTAssertEqual(rows(chat), ["own,h1,h2", "No valid coupon code."])
        guard case .activity(let activity) = chat.entries.first?.kind else { return XCTFail("no steps") }
        XCTAssertFalse(activity.tools.contains(where: \.isOpen))
        // The agent's own step stands where it took it.
        chat.handle(.toolCall(step("own2", byHelper: false)))
        chat.handle(.messageChunk("Done."))
        XCTAssertEqual(rows(chat), ["own,h1,h2", "No valid coupon code.", "own2", "Done."])
    }

    func testAHelpersFirstStepGoesAboveTheAnswer() {
        let chat = makeChat()
        chat.handle(.messageChunk("No valid "))
        chat.handle(.toolCall(step("h1", .inProgress)))
        chat.handle(.messageChunk("coupon code."))
        XCTAssertEqual(rows(chat), ["h1", "No valid coupon code."])
        XCTAssertEqual(Set(chat.entries.map(\.id)).count, 2, "each row its own id")
        XCTAssertEqual(chat.entries.map(\.id), chat.entries.map(\.id).sorted())
    }

    /// The agent waits for its helpers after it wrote: their steps come below, as its own would.
    func testAStepAfterTheAnswerComesBelowIt() {
        for end in [AgentChatEvent.messageEnded, .turnEnded(.endTurn)] {
            let chat = makeChat()
            chat.handle(.messageChunk("I sent two helpers."))
            chat.handle(end)
            chat.handle(.toolCall(step("h1")))
            XCTAssertEqual(rows(chat), ["I sent two helpers.", "h1"], "\(end)")
        }
        let pause = AgentPaneChat.answerPause
        AgentPaneChat.answerPause = 0
        defer { AgentPaneChat.answerPause = pause }
        let chat = makeChat()
        chat.handle(.messageChunk("I sent two helpers."))
        chat.handle(.toolCall(step("h1")))
        XCTAssertEqual(rows(chat), ["I sent two helpers.", "h1"])
    }

    /// Not to steps further up, above another message.
    func testOnlyTheStepsRightAboveTheAnswerTakeIt() {
        let chat = makeChat()
        chat.handle(.toolCall(step("own", byHelper: false)))
        chat.handle(.messageChunk("First."))
        chat.showNote("A note")
        chat.handle(.messageChunk("No valid "))
        chat.handle(.toolCall(step("h1")))
        chat.handle(.messageChunk("code."))
        XCTAssertEqual(rows(chat), ["own", "First.", "A note", "h1", "No valid code."])
    }

    // MARK: Chats saved before

    private func saved(_ pieces: (String, String)...) -> [Entry] { pieces.map { Entry(type: $0.0, text: $0.1) } }
    private func mended(_ entries: [Entry]) -> [String] { ProjectChatStore.mended(entries).map(\.text) }

    /// A chat as beta 56 saved it: the pieces are one answer again.
    func testASavedAnswerIsPutTogetherAgain() {
        let entries = saved(("user", "Find a price"), ("agent", "- **No valid coupon code**"), ("activity", "Thought 1 s"),
                            ("agent", " was found for any 1TB/512GB off"), ("activity", "Thought 12 s"), ("agent", "er."),
                            ("notice", "Earlier: Thought 2 s"), ("agent", "\n- Next"), ("activity", "Thought 1 s"), ("agent", " one"),
                            ("activity", "Thought 4 s"), ("agent", "\n\nAll helpers are done."), ("user", "Thanks"))
        let whole = ["Find a price", "- **No valid coupon code** was found for any 1TB/512GB offer.\n- Next one", "Thought 4 s", "\n\nAll helpers are done.", "Thanks"]
        XCTAssertEqual(mended(entries), whole)
        XCTAssertEqual(mended(ProjectChatStore.mended(entries)), whole, "once is enough")
    }

    /// What an agent wrote in messages of its own stays apart.
    func testMessagesOfTheirOwnStayApart() {
        for (first, next) in [("I look at the file.", "It has two rows."), ("Let me look at the file", "git says"), ("Tests pass ✅", "Now I commit."),
                              ("我先看一下文件。", "它有两行。"), ("| a | b |", "The table shows"), ("Done;", "Next"), ("I check these", "1. First")] {
            let entries = saved(("user", "Go"), ("agent", first), ("activity", "Thought 3 s"), ("agent", next), ("activity", "Thought 3 s"), ("agent", first))
            XCTAssertEqual(mended(entries), entries.map(\.text), first)
        }
        // Real steps, or a message, between them.
        let cut = saved(("agent", "a"), ("activity", "Thought 1 s"), ("agent", " b"), ("activity", "Thought 1 s"), ("agent", " c"))
        XCTAssertEqual(mended(cut + saved(("activity", "Read a file, thought 3 s"), ("agent", " d"), ("user", "Stop"), ("agent", " e"))),
                       ["a b c", "Read a file, thought 3 s", " d", "Stop", " e"])
    }

    /// Nothing is cut off because it was put together.
    func testAnAnswerIsPutTogetherOnlyAsLongAsItIsKept() {
        let piece = " " + String(repeating: "x", count: ProjectChatRecord.maxEntryCharacters / 3)
        let entries = Array(repeating: saved(("agent", piece), ("activity", "Thought 1 s")), count: 9).flatMap { $0 }
        let after = ProjectChatStore.mended(entries)
        XCTAssertTrue(after.allSatisfy { $0.text.count <= ProjectChatRecord.maxEntryCharacters })
        XCTAssertEqual(after.filter { $0.type == "agent" }.map(\.text).joined(), String(repeating: piece, count: 9))
        XCTAssertLessThan(after.count, entries.count)
    }

    func testASavedProjectChatIsReadMended() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pieces-unit-\(UUID().uuidString)", isDirectory: true)
        ProjectChatStore.folderOverride = folder
        addTeardownBlock {
            MainActor.assumeIsolated {
                ProjectChatStore.flushNow()
                ProjectChatStore.resetForTests()
                ProjectChatStore.folderOverride = nil
            }
            try? FileManager.default.removeItem(at: folder)
        }
        var record = ProjectChatRecord(key: UUID(), projectID: UUID(), role: .thread, kind: .opencode, updatedAt: Date())
        record.entries = saved(("agent", "off"), ("activity", "Thought 1 s"), ("agent", "er"), ("activity", "Thought 1 s"), ("agent", " a"),
                               ("activity", "Thought 1 s"), ("agent", " b"))
        ProjectChatStore.save(record)
        await ProjectChatStore.flush()
        ProjectChatStore.loadNow()
        XCTAssertEqual(ProjectChatStore.record(record.key)?.entries.map(\.text), ["offer a b"])
    }
}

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
        let pause = AgentPaneChat.answerPause
        AgentPaneChat.answerPause = 0
        defer { AgentPaneChat.answerPause = pause }
        let chat = makeChat()
        chat.handle(.messageChunk("I sent two helpers."))
        chat.handle(.toolCall(step("h1")))
        XCTAssertEqual(rows(chat), ["I sent two helpers.", "h1"])
        AgentPaneChat.answerPause = 60
        let whole = makeChat()
        whole.handle(.messageChunk("I sent two helpers."))
        whole.handle(.messageEnded)
        whole.handle(.toolCall(step("h1")))
        XCTAssertEqual(rows(whole), ["I sent two helpers.", "h1"], "the agent said that its message is whole")
    }

    /// A chat as beta 56 saved it: the pieces are one answer again. What the agent itself wrote stays as it was.
    func testASavedAnswerIsPutTogetherAgain() {
        func saved(_ pieces: (String, String)...) -> [Entry] { pieces.map { Entry(type: $0.0, text: $0.1) } }
        func mended(_ entries: [Entry]) -> [String] { ProjectChatStore.mended(entries).map(\.text) }
        XCTAssertEqual(mended(saved(("user", "Find a price"), ("agent", "- **No valid coupon code**"), ("activity", "Thought 1 s"),
                                    ("agent", " was found for any 1TB/512GB off"), ("activity", "Thought 12 s"), ("agent", "er."),
                                    ("notice", "Earlier: Thought 2 s"), ("agent", "\n- Next"), ("activity", "Thought 1 s"), ("agent", " one"))),
                       ["Find a price", "- **No valid coupon code** was found for any 1TB/512GB offer.", "Earlier: Thought 2 s", "\n- Next one"])
        let apart: [[Entry]] = [
            saved(("agent", "I look at the file."), ("activity", "Thought 3 s"), ("agent", "It has two rows.")),
            saved(("agent", "I look at it"), ("activity", "Thought 3 s"), ("agent", "The file has two rows.")),
            saved(("agent", "Now for"), ("activity", "Read a file, thought 3 s"), ("agent", " the rest")),
            saved(("agent", "Now for"), ("user", "Stop"), ("agent", " the rest")),
            saved(("activity", "Thought 3 s"), ("agent", " the rest")),
        ]
        for entries in apart { XCTAssertEqual(mended(entries), entries.map(\.text)) }
        XCTAssertEqual(ProjectChatStore.kinds(saved(("agent", "off"), ("activity", "Thought 1 s"), ("agent", "er"))).map(\.kind), [.agent(text: "offer")])
    }
}

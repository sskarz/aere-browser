@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (Managing things, part 5, with beta 34's fix of a chat's name) A name the person gives a plain chat stays when the chat
/// is closed and reopened from Recent or from Earlier chats (the agent's own list, which has only its own title), and
/// comes back with Undo of a delete. A project's chat uses only its own record.
@MainActor
final class AgentChatNameUnitTests: AereUnitTestCase {
    private let claude = AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: [])

    override func setUp() async throws {
        try await super.setUp()
        AgentPaneRecentChats.clear()
        AgentPaneLastChat.clear()
        AgentChatRemoval.resetForTests()
        addTeardownBlock {
            MainActor.assumeIsolated {
                AgentChatRemoval.resetForTests()
                UnitTestDefaults.remove([AgentPaneRecentChats.defaultsKey, AgentPaneLastChat.defaultsKey, AgentChatNames.defaultsKey,
                                         AgentDeletedChats.defaultsKey, AgentPaneClosedChats.defaultsKey])
            }
        }
    }

    /// The chat as the agent's History lists it: the agent's own title.
    private let listed = AgentPaneResume(id: "s1", cwd: "/tmp/site", title: "plan a trip to japan in april")

    private func savedChat() {
        var saved = AgentPaneLastChat(kind: .claude, sessionID: "s1", cwd: "/tmp/site", title: "Plan a trip to Japan")
        saved.savedAt = Date(timeIntervalSince1970: 1_800_000_000)
        AgentPaneRecentChats.record(saved)
    }

    private func reopened(_ resume: AgentPaneResume, isProjectChat: Bool = false) -> String? {
        let chat = AgentPaneChat(choice: claude, resume: resume, isProjectChat: isProjectChat)
        defer { chat.close() }
        return chat.title
    }

    func testARenamedChatKeepsItsNameFromRecentAndFromEarlierChats() {
        savedChat()
        let open = AgentPaneChat(choice: claude, resume: AgentPaneResume(id: "s1", cwd: "/tmp/site", title: "Plan a trip to Japan"))
        XCTAssertEqual(open.title, "Plan a trip to Japan")
        open.rename("Japan 2027")
        open.close()

        // Recent (and the sidebar's Chats) reopen it from Aere's own record, renamed in place.
        let record = try? XCTUnwrap(AgentPaneRecentChats.load().first { $0.sessionID == "s1" })
        XCTAssertEqual(record?.title, "Japan 2027")
        XCTAssertEqual(reopened(AgentPaneResume(id: "s1", cwd: "/tmp/site", title: record?.title)), "Japan 2027")
        // Earlier chats: the agent's title, and a record pushed out of Recent meanwhile. The name still wins.
        XCTAssertEqual(reopened(listed), "Japan 2027")
        AgentPaneRecentChats.forget { $0.sessionID == "s1" }
        XCTAssertEqual(reopened(listed), "Japan 2027", "kept beside the agent's own list")
        XCTAssertEqual(AgentChatNames.name(of: "s1", kind: .claude), "Japan 2027")
        // Another agent's chat with the same id isn't this one.
        XCTAssertNil(AgentChatNames.name(of: "s1", kind: .codex))
    }

    func testUndoOfADeleteBringsTheChatBackWithItsNameAndAFinalDeleteForgetsIt() throws {
        savedChat()
        let open = AgentPaneChat(choice: claude, resume: listed)
        open.rename("Japan 2027")
        open.close()

        let key = try XCTUnwrap(AgentChatRemoval.begin(kind: .claude, sessionID: "s1", title: "Japan 2027", profileID: nil, open: nil, in: nil))
        AgentPaneRecentChats.forget { $0.sessionID == "s1" }  // (newer chats pushed it out meanwhile)
        XCTAssertTrue(AgentChatRemoval.undo(key))
        XCTAssertEqual(AgentPaneRecentChats.load().first { $0.sessionID == "s1" }?.title, "Japan 2027", "back in Recent, with its name")
        XCTAssertEqual(reopened(listed), "Japan 2027")

        let again = try XCTUnwrap(AgentChatRemoval.begin(kind: .claude, sessionID: "s1", title: "Japan 2027", profileID: nil, open: nil, in: nil))
        AgentChatRemoval.finish(again, askAgent: false)
        XCTAssertNil(AgentChatNames.name(of: "s1", kind: .claude), "deleted for good: the name goes too")
        XCTAssertFalse(AgentPaneRecentChats.load().contains { $0.sessionID == "s1" })
    }

    func testAProjectsChatUsesOnlyItsOwnRecord() {
        savedChat()
        AgentChatNames.set("A plain chat's name", of: "t1", kind: .claude)
        var plain = AgentPaneLastChat(kind: .claude, sessionID: "t1", cwd: "/tmp/site", title: "A plain record")
        plain.savedAt = Date()
        AgentPaneRecentChats.record(plain)
        let thread = AgentPaneResume(id: "t1", cwd: "/tmp/site", title: "Export fix")
        XCTAssertEqual(AgentPaneChat.reopenedTitle(thread, kind: .claude, agentName: "Claude Code", isProjectChat: true), "Export fix")
        XCTAssertEqual(reopened(thread, isProjectChat: true), "Export fix")
        XCTAssertEqual(reopened(thread), "A plain chat's name", "a plain chat on that session has the plain name")

        // Renaming a project's chat keeps no plain name.
        let projectChat = AgentPaneChat(choice: claude, resume: AgentPaneResume(id: "t2", cwd: nil, title: "Old"), isProjectChat: true)
        projectChat.projectSpaceID = UUID()
        projectChat.rename("New")
        projectChat.close()
        XCTAssertNil(AgentChatNames.name(of: "t2", kind: .claude))
    }
}

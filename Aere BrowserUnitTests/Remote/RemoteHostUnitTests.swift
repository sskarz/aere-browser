//
//  RemoteHostUnitTests.swift
//  Aere BrowserUnitTests
//

@testable import Aere_Browser
import AereAgentKit
import Darwin
import Foundation
import XCTest

/// Bug class: an agent on the Mac that is shared logs in to it over SSH and lets a device in as if it were the person.
final class RemoteHostUnitTests: XCTestCase {
    private func login(_ here: String, _ there: String) -> RemoteLoginOrigin.Connection { .init(here: here, there: there) }

    func testOnlyALoginFromAnotherMachineCounts() {
        let own: Set<String> = ["192.168.1.4", "100.90.1.2", "fe80::4", "127.0.0.1", "::1"]
        XCTAssertTrue(RemoteLoginOrigin.isElsewhere([login("192.168.1.4", "192.168.1.7")], own: own))
        XCTAssertTrue(RemoteLoginOrigin.isElsewhere([login("fe80::4", "fe80::7%en0")], own: own))
        for (here, there) in [("127.0.0.1", "127.0.0.1"), ("::1", "::1"), ("::ffff:127.0.0.1", "::ffff:127.0.0.1"), ("192.168.1.4", "192.168.1.4"),
                              ("192.168.1.4", "100.90.1.2"), ("::ffff:192.168.1.4", "::ffff:100.90.1.2"), ("fe80::4%en0", "fe80::4%en0")] {
            XCTAssertFalse(RemoteLoginOrigin.isElsewhere([login(here, there)], own: own), "\(here) from \(there)")
        }
        XCTAssertFalse(RemoteLoginOrigin.isElsewhere([], own: own), "nothing could be read: not let in")
        XCTAssertFalse(RemoteLoginOrigin.isElsewhere([login("192.168.1.4", "192.168.1.7"), login("127.0.0.1", "127.0.0.1")], own: own), "one login inside another")
    }

    /// Every group of the threads panel travels, Ready for review too; only finished threads are cut.
    @MainActor
    func testEveryGroupOfThreadsTravels() {
        func row(_ group: ProjectThreadsModel.Group) -> ProjectThreadsModel.Row {
            ProjectThreadsModel.Row(id: .live(UUID()), kind: .codex, threadID: nil, name: group.name, agentName: "Codex", line: "", since: nil,
                                    group: group, question: nil, isSelected: false)
        }
        let groups = ProjectThreadsModel.Group.allCases
        XCTAssertEqual(RemoteHostChats.travelling(.init(rows: groups.map(row))).map(\.group), groups)
        XCTAssertEqual(groups.map { RemoteIn.row(RemoteOut.thread(row($0)), isSelected: false).group }, groups, "and arrives as it left")
        XCTAssertEqual(RemoteHostChats.travelling(.init(rows: (0..<60).map { _ in row(.resolved) })).count, RemoteHostChats.maxResolved)
    }

    /// (Codex's default mode, `ask_person`) Questions that hold nothing up do the same on the other Mac: the message that
    /// repeats them stays out of the chat, and the agent isn't said to wait.
    @MainActor
    func testQuestionsThatHoldNothingUpTravelAsSuch() {
        var entry = AgentPaneEntry(id: 3, kind: .agent(text: "Which one?"))
        XCTAssertNil(RemoteOut.entry(entry).isOnCard)
        XCTAssertFalse(RemoteIn.entry(RemoteOut.entry(entry)).isOnCard)
        entry.isOnCard = true
        XCTAssertTrue(RemoteIn.entry(RemoteOut.entry(entry)).isOnCard)
        let request = AgentChatPermissionRequest(id: "q", toolCall: AgentChatToolCall(id: "q", title: "Question", kind: "other", status: .pending), options: [])
        XCTAssertNil(RemoteOut.ask(request).holdsTurn, "as every question did before")
        XCTAssertEqual(RemoteOut.ask(request, holdsTurn: false).holdsTurn, false)
    }

    /// Only the Mac a project lives on knows its tools: their names travel, on a question and on a step.
    @MainActor
    func testAProjectsToolKeepsItsNameOnTheOtherMac() {
        var call = AgentChatToolCall(id: "c", title: "mcp__discord_3f9a__send_message", kind: "other", status: .pending, detail: #"{"channel":"releases"}"#)
        XCTAssertNil(RemoteOut.tool(call).words, "nothing is made up for a tool nobody knows")
        call.words = "Discord: send message"
        let there = RemoteIn.tool(RemoteOut.tool(call))
        XCTAssertEqual(there.title, call.title, "what the agent sent comes along")
        XCTAssertEqual(AgentPanePermissionText.present(there, agentName: "Codex").title, "Codex wants to use Discord: send message")
        XCTAssertEqual(AgentPaneToolText.phrase(for: there).rest, "Discord: send message")
        var odd = RemoteOut.tool(call)
        odd.words = " \n "
        XCTAssertNil(RemoteIn.tool(odd).words)
    }

    /// The ends of a real connection of this process, as the check reads them from `sshd`.
    func testTheEndsOfAConnectionAreRead() throws {
        let server = socket(AF_INET, SOCK_STREAM, 0), client = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(server); close(client) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let isJoined = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { name in
                Darwin.bind(server, name, length) == 0 && listen(server, 1) == 0 && getsockname(server, name, &length) == 0 && connect(client, name, length) == 0
            }
        }
        XCTAssertTrue(isJoined)
        let found = RemoteLoginOrigin.connections(of: getpid())
        XCTAssertTrue(found.contains(login("127.0.0.1", "127.0.0.1")), "\(found)")
        XCTAssertTrue(RemoteLoginOrigin.ownAddresses().contains("127.0.0.1"))
    }
}

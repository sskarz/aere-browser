@testable import AereAgentKit
@testable import AerePhoneKit
import Foundation
import XCTest

final class PhoneDemoTests: XCTestCase {
    @MainActor func testTheMacToLookAroundWith() async throws {
        let macs = PhoneDemo.macs()
        func wait(_ what: String, _ isSo: () -> Bool) async {
            let end = Date().addingTimeInterval(8)
            while !isSo() { guard Date() < end else { return XCTFail("never: \(what)") }; try? await Task.sleep(for: .milliseconds(5)) }
        }
        macs.wake()
        await wait("needs") { macs.needs.count == 2 }
        let link = macs.links[0], need = try XCTUnwrap(macs.needs.first), chat = need.thread.id
        link.watch(chat)
        await wait("chat") { link.chats[chat]?.state.ask != nil }
        let ask = try XCTUnwrap(link.chats[chat]?.state.ask)
        XCTAssertEqual(PhoneAsk(ask).parts, [.code("npm install sharp")])
        let problem = await link.press { .answer(id: $0, chat: chat, request: ask.id, option: "once", words: nil) }
        XCTAssertNil(problem)
        await wait("answered") { macs.needs.count == 1 && link.chats[chat]?.state.ask == nil }
        await wait("goes on") { link.chats[chat]?.entries.last?.text.hasPrefix("Installed.") == true }
        // To a project whose coordinator is open.
        let lead = try XCTUnwrap(need.project?.coordinator?.id)
        link.watch(lead)
        await wait("lead") { link.chats[lead] != nil }
        link.send("Hello", project: need.projectID, chat: lead)
        await wait("there") { link.outgoing.isEmpty && link.chats[lead]?.entries.contains { $0.text == "Hello" } == true }
    }

    /// The first message to a project goes to its own coordinator, which it has from then on. What is stopped doesn't go on asking.
    @MainActor func testEveryProjectHasItsOwnChat() async throws {
        let macs = PhoneDemo.macs(), link = macs.links[0]
        func wait(_ what: String, _ isSo: () -> Bool) async {
            let end = Date().addingTimeInterval(8)
            while !isSo() { guard Date() < end else { return XCTFail("never: \(what)") }; try? await Task.sleep(for: .milliseconds(5)) }
        }
        macs.wake()
        await wait("needs") { macs.needs.count == 2 }
        let server = try XCTUnwrap(link.projects.first { $0.coordinator == nil })
        link.send("Is the backup done?", project: server.id, chat: nil)
        await wait("a coordinator") { link.project(server.id)?.coordinator != nil }
        let lead = try XCTUnwrap(link.project(server.id)?.coordinator?.id)
        link.watch(lead)
        await wait("there") { link.chats[lead]?.entries.contains { $0.text == "Is the backup done?" } == true && link.outgoing(project: server.id, chat: lead).isEmpty }

        let need = try XCTUnwrap(macs.needs.first { $0.thread.label == "t4" })
        let problem = await link.press { .stop(id: $0, chat: need.thread.id) }
        XCTAssertNil(problem)
        await wait("over") { macs.needs.count == 1 && link.thread(need.thread.id)?.group == "idle" }
    }

    @MainActor func testItsChatsOutsideProjects() async throws {
        let macs = PhoneDemo.macs(), link = macs.links[0]
        func wait(_ what: String, _ isSo: () -> Bool) async {
            let end = Date().addingTimeInterval(8)
            while !isSo() { guard Date() < end else { return XCTFail("never: \(what)") }; try? await Task.sleep(for: .milliseconds(5)) }
        }
        macs.wake()
        await wait("chats") { link.plainChats?.count == 3 }
        let last = try XCTUnwrap(link.plainChats?.last)
        link.send("And the one below?", project: RemoteWire.noProject, chat: last.id)
        await wait("in front") { link.plainChats?.first?.id == last.id }
        let new = link.startChat(agent: "codex", text: "Hello")
        link.watch(new)
        await wait("an answer") { link.chats[new]?.entries.last?.kind == "agent" }
        XCTAssertEqual(link.plainChats?.first?.id, new)
        XCTAssertEqual(link.plainChats?.count, 4)
        XCTAssertEqual(link.thread(new)?.agentName, "Codex")
    }
}

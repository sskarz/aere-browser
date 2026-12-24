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
        XCTAssertEqual(PhoneAsk(ask, mac: link.name).parts, [.code("npm install sharp")])
        let problem = await link.press { .answer(id: $0, chat: chat, request: ask.id, option: "once", words: nil) }
        XCTAssertNil(problem)
        await wait("answered") { macs.needs.count == 1 && link.chats[chat]?.state.ask == nil }
        await wait("goes on") { link.chats[chat]?.entries.last?.text.hasPrefix("Installed.") == true }
        // To a project whose coordinator is open.
        let lead = try XCTUnwrap(need.project.coordinator?.id)
        link.watch(lead)
        await wait("lead") { link.chats[lead] != nil }
        link.send("Hello", project: need.project.id, chat: lead)
        await wait("there") { link.outgoing.isEmpty && link.chats[lead]?.entries.contains { $0.text == "Hello" } == true }
    }
}

@testable import AereAgentKit
import AereAlertKit
@testable import AerePhoneKit
import Foundation
import XCTest

final class PhoneTerminalTests: XCTestCase {
    @MainActor private func wait(_ what: String, _ isSo: () -> Bool, line: UInt = #line) async {
        let end = Date().addingTimeInterval(8)
        while !isSo() {
            guard Date() < end else { return XCTFail("never: \(what)", line: line) }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// The page's own loop, without a page.
    @MainActor private final class Page {
        let terminals: PhoneTerminals
        var texts: [UUID: String] = [:]
        var isEmpty = false
        private var hooked: Set<UUID> = [], last: PhoneTerminals.Changes?
        init(_ terminals: PhoneTerminals) {
            self.terminals = terminals
            terminals.onEmpty = { [weak self] in self?.isEmpty = true }
        }
        func turn() {
            if last != terminals.changes { last = terminals.changes; terminals.refresh() }
            guard terminals.obstacle == nil, let front = terminals.front, hooked.insert(front.id).inserted else { return }
            let id = front.id
            front.reader.onBytes = { [weak self] in self?.texts[id, default: ""] += String(decoding: $0, as: UTF8.self) }
            front.reader.onReset = { [weak self] in self?.texts[id] = "" }
            front.fit(RemoteTerminalSize(48, 30))
        }
        var text: String { terminals.selected.flatMap { texts[$0] } ?? "" }
    }

    @MainActor func testATerminalOnThePretendMac() async throws {
        let macs = PhoneDemo.macs(), link = macs.links[0]
        macs.wake()
        await wait("the Mac says it has them") { link.hasTerminal && link.isFresh }
        XCTAssertEqual(link.grants?.grants, RemoteGrants.none, "being connected isn't a yes")
        let project = try XCTUnwrap(link.projects.first), chat = try XCTUnwrap(project.coordinator?.id)
        let page = Page(PhoneTerminals(link, .init(project: project.id, chat: chat))), terminals = page.terminals

        XCTAssertEqual(terminals.obstacle, .locked)
        page.turn()
        XCTAssertNil(terminals.front, "nothing opens before Face ID")
        terminals.unlock()
        XCTAssertEqual(terminals.obstacle, .asks(isAsked: true, saidNo: false), "the question goes there by itself")
        await wait("a yes and a terminal") { page.turn(); return page.text.contains("%") }
        let first = try XCTUnwrap(terminals.selected)
        terminals.front?.type(Data("echo hello\r".utf8))
        await wait("an answer") { page.turn(); return page.text.contains("\r\nhello\r\n") }
        XCTAssertEqual(terminals.shown.map(\.id), [first])
        XCTAssertEqual(terminals.shown.first?.chat, chat)

        // Away and back: it goes on where it was, after Face ID.
        terminals.lock()
        macs.sleep()
        let before = page.text
        macs.wake()
        await wait("the line again") { link.isFresh && link.grants != nil }
        page.turn()
        XCTAssertEqual(terminals.obstacle, .locked)
        XCTAssertFalse(terminals.front?.reader.isOn == true)
        terminals.unlock()
        terminals.front?.type(Data("pwd\r".utf8))
        await wait("it goes on") { page.turn(); return page.text.hasPrefix(before) && page.text.contains("/Users/you/") }
        XCTAssertEqual(page.text.components(separatedBy: "echo hello").count, 2, "nothing comes twice")

        // Another one, and one that ends by itself.
        terminals.openNew()
        await wait("the second") { page.turn(); return terminals.selected != first && page.text.contains("%") && link.terminals.count == 2 }
        terminals.close(try XCTUnwrap(terminals.selected))
        XCTAssertEqual(terminals.selected, first)
        await wait("closed there") { page.turn(); return link.terminals.count == 1 }
        XCTAssertFalse(page.isEmpty)
        try? await Task.sleep(for: .seconds(3))
        terminals.front?.type(Data("exit\r".utf8))
        await wait("the last is over") { page.turn(); return page.isEmpty && terminals.shown.isEmpty }
        XCTAssertNil(terminals.selected)
    }

    @MainActor func testEachPageHasItsOwn() async throws {
        let macs = PhoneDemo.macs(), link = macs.links[0]
        macs.wake()
        await wait("chats") { link.hasTerminal && link.isFresh && link.plainChats?.isEmpty == false }
        let project = try XCTUnwrap(link.projects.first), chat = try XCTUnwrap(project.coordinator?.id), plain = try XCTUnwrap(link.plainChats?.first?.id)
        let ofProject = Page(PhoneTerminals(link, .init(project: project.id, chat: chat)))
        ofProject.terminals.unlock()
        await wait("one there") { ofProject.turn(); return link.terminals.count == 1 }
        let ofChat = Page(PhoneTerminals(link, .init(project: RemoteWire.noProject, chat: plain)))
        ofChat.terminals.unlock()
        XCTAssertNotEqual(ofChat.terminals.selected, ofProject.terminals.selected)
        await wait("one of its own") { ofChat.turn(); return link.terminals.count == 2 }
        XCTAssertEqual(ofChat.terminals.shown.map(\.chat), [plain])
        let ofMac = Page(PhoneTerminals(link))
        ofMac.terminals.unlock()
        XCTAssertEqual(ofMac.terminals.shown.count, 2, "the Mac's page has all, and opens none")
        XCTAssertEqual(ofMac.terminals.selected, link.terminals.last?.id)
    }

    /// A project nobody has written in yet, or whose chat was removed: its terminals are there all the same.
    @MainActor func testAProjectWithoutAChat() async throws {
        let macs = PhoneDemo.macs(), link = macs.links[0]
        macs.wake()
        await wait("projects") { link.hasTerminal && link.isFresh && !link.projects.isEmpty }
        let project = try XCTUnwrap(link.projects.first).id
        let page = Page(PhoneTerminals(link, .init(project: project, chat: nil)))
        page.terminals.unlock()
        await wait("one there") { page.turn(); return link.terminals.count == 1 }
        page.turn()
        XCTAssertEqual(page.terminals.shown.map(\.id), link.terminals.map(\.id))
        XCTAssertEqual(link.terminals.first?.project, project)
        XCTAssertNil(link.terminals.first?.chat)
        // Another page of the same project finds it, and makes none.
        let again = Page(PhoneTerminals(link, .init(project: project, chat: nil)))
        again.terminals.unlock()
        again.turn()
        XCTAssertEqual(again.terminals.selected, page.terminals.selected)
        XCTAssertEqual(link.terminals.count, 1)
        // It isn't new: one that ends right after it was opened here was ended by somebody, and doesn't stay to be read.
        await wait("its text") { again.turn(); return again.text.contains("%") }
        again.terminals.front?.type(Data("exit\r".utf8))
        await wait("it is over") { again.turn(); return again.terminals.shown.isEmpty && again.isEmpty }
    }

    /// Closed in the moment the line broke: said again once it is back.
    @MainActor func testClosedOverADeadLine() async throws {
        let macs = PhoneDemo.macs(), link = macs.links[0]
        macs.wake()
        await wait("the Mac") { link.hasTerminal && link.isFresh }
        let page = Page(PhoneTerminals(link)), terminals = page.terminals
        terminals.unlock()
        await wait("one there") { page.turn(); return link.terminals.count == 1 && page.text.contains("%") }
        terminals.close(try XCTUnwrap(terminals.selected))
        XCTAssertTrue(terminals.shown.isEmpty)
        macs.sleep()
        macs.wake()
        await wait("the line again") { link.isFresh && link.grants != nil }
        terminals.unlock()
        await wait("closed there") { terminals.refresh(); return link.terminals.isEmpty }
        XCTAssertTrue(terminals.shown.isEmpty)
    }

    /// The last one is closed and the phone locked at once: that isn't a yes taken back, so nothing new starts there.
    @MainActor func testClosedAndLockedAtOnce() async throws {
        let macs = PhoneDemo.macs(), link = macs.links[0]
        macs.wake()
        await wait("the Mac") { link.hasTerminal && link.isFresh }
        let page = Page(PhoneTerminals(link)), terminals = page.terminals
        terminals.unlock()
        await wait("one there") { page.turn(); return link.terminals.count == 1 && page.text.contains("%") }
        let first = try XCTUnwrap(terminals.selected)
        // Nobody closes one on a locked page.
        terminals.lock()
        terminals.close(first)
        XCTAssertEqual(terminals.selected, first)
        terminals.unlock()
        terminals.close(first)
        terminals.lock()
        macs.sleep()
        try? await Task.sleep(for: .seconds(0.5 * link.second))
        XCTAssertFalse(page.isEmpty, "it goes when somebody is there")
        macs.wake()
        await wait("the line again") { link.isFresh && link.grants != nil }
        terminals.unlock()
        await wait("the page goes") { page.turn(); return page.isEmpty }
        XCTAssertNil(terminals.selected)
        await wait("closed there") { page.turn(); return link.terminals.isEmpty }
    }

    /// A Mac that says no, takes its yes back, or doesn't know terminals.
    @MainActor func testWhatStandsInTheWay() async throws {
        let mac = FakeMac(), keys = InMemoryPhoneKeys(), me = RemoteIdentity(), key = RemoteSSHKey(), kept = PhoneMac(mac.link)
        _ = keys.save(me.secret, as: "identity")
        _ = keys.save(key.secret, as: kept.keyName)
        mac[\.keys] = [key.publicLine]
        mac[\.allowed] = [me.id]
        let link = PhoneLink(kept, world: mac.world(keys))
        let page = Page(PhoneTerminals(link)), terminals = page.terminals
        terminals.unlock()
        XCTAssertEqual(terminals.obstacle, .connecting)
        link.wake()
        await wait("an older Aere") { link.isFresh && terminals.obstacle == .cannot }
        XCTAssertFalse(link.hasTerminal)

        mac.send(.grants(RemoteGrantState(.none, offers: [.terminal])))
        await wait("asked") { page.turn(); return mac.requests.contains { if case .askGrant(_, .terminal) = $0 { true } else { false } } }
        XCTAssertTrue(link.hasTerminal)
        mac.send(.grants(RemoteGrantState(.none, offers: [.terminal], asking: .terminal)))
        await wait("on its screen") { page.turn(); return link.grants?.asking == .terminal }
        XCTAssertEqual(terminals.obstacle, .asks(isAsked: true, saidNo: false))
        mac.send(.grants(RemoteGrantState(.none, offers: [.terminal], saidNo: .terminal)))
        await wait("no") { page.turn(); return terminals.obstacle == .asks(isAsked: false, saidNo: true) }
        XCTAssertEqual(mac.requests.filter { if case .askGrant = $0 { true } else { false } }.count, 1, "a no isn't asked again by itself")
        XCTAssertFalse(mac.requests.contains { if case .stream = $0 { true } else { false } }, "nothing is opened without a yes")

        let there = RemoteTerminal(id: UUID(), name: "zsh", folder: "~")
        mac.send(.terminals([there]))
        mac.send(.grants(RemoteGrantState(RemoteGrants(terminal: true), offers: [.terminal])))
        await wait("opened") { page.turn(); return mac.requests.contains { if case .stream(_, .open("terminal", _)) = $0 { true } else { false } } }
        XCTAssertEqual(terminals.selected, there.id)
        // Taken back: its terminals are over a moment before the word that says why. The page stays, and says so.
        let stream = try XCTUnwrap(mac.requests.lazy.compactMap { if case .stream(let id, .open) = $0 { id } else { nil } }.last)
        mac.send(.stream(stream, .shut(problem: .notAllowed)))
        mac.send(.terminals([]))
        await wait("over") { page.turn(); return terminals.selected == nil }
        mac.send(.grants(RemoteGrantState(.none, offers: [.terminal])))
        await wait("taken back") { page.turn(); return terminals.obstacle != nil }
        XCTAssertEqual(terminals.obstacle, .asks(isAsked: false, saidNo: false), "only the person asks again")
        XCTAssertTrue(terminals.shown.isEmpty)
        try? await Task.sleep(for: .seconds(link.second))
        page.turn()
        XCTAssertFalse(page.isEmpty)
        // With the next yes there is one again.
        mac.send(.grants(RemoteGrantState(RemoteGrants(terminal: true), offers: [.terminal])))
        await wait("a new one") { page.turn(); return terminals.selected != nil }
        XCTAssertFalse(page.isEmpty)
        // The last one is closed, and nothing was taken back: the page goes.
        terminals.close(try XCTUnwrap(terminals.selected))
        await wait("nothing left") { page.turn(); return page.isEmpty }
    }
}

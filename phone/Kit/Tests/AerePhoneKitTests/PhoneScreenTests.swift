@testable import AereAgentKit
import AereAlertKit
@testable import AerePhoneKit
import Foundation
import XCTest

final class PhoneScreenTests: XCTestCase {
    @MainActor private func wait(_ what: String, _ isSo: () -> Bool, line: UInt = #line) async {
        let end = Date().addingTimeInterval(8)
        while !isSo() {
            guard Date() < end else { return XCTFail("never: \(what)", line: line) }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @MainActor func testTheScreenOfThePretendMac() async throws {
        var ends: [RemoteBytesEnd] = [], opened: [RemoteScreenOpening] = []
        PhoneDemo.openScreen = { ends.append($0); opened.append($1) }
        defer { PhoneDemo.openScreen = nil }
        let macs = PhoneDemo.macs(), link = macs.links[0]
        macs.wake()
        await wait("the Mac says it has one") { link.hasScreen && link.isFresh }
        let screen = PhoneScreen(link)
        var last: PhoneScreen.Changes?, got: [RemotePicture] = []
        func turn() { if last != screen.changes { last = screen.changes; screen.refresh() } }
        screen.onPicture = { got.append($0) }

        XCTAssertEqual(screen.gate.obstacle, .locked)
        turn()
        screen.fit(.init(1_170, 2_000))
        XCTAssertNil(link.grants?.asking, "nothing is asked before Face ID")
        screen.unlock()
        XCTAssertEqual(screen.gate.obstacle, .asks(isAsked: true, saidNo: false))
        await wait("a yes, and it opens") { turn(); return opened.count == 1 }
        XCTAssertEqual(link.grants?.grants, RemoteGrants(screen: .look), "to look, and nothing else")
        XCTAssertEqual(opened.first?.room, .init(1_170, 2_000))
        XCTAssertEqual(screen.state, .coming)
        let picture = RemotePicture(isWhole: true, size: .init(1_170, 732), units: [Data([0x67, 1]), Data([0x68, 1]), Data([0x65, 1])])
        ends[0].send(picture.data)
        await wait("a picture") { screen.state == .live }
        XCTAssertEqual(got, [picture])

        // The phone is locked: the stream ends, and Face ID comes first.
        screen.lock()
        await wait("nobody looks any more") { ends[0].isOver }
        turn()
        XCTAssertEqual(screen.gate.obstacle, .locked)
        XCTAssertEqual(opened.count, 1)
        screen.unlock()
        await wait("again") { turn(); return opened.count == 2 }
        // Stopped at that Mac.
        ends[1].say(RemoteScreenWord.stopped)
        await wait("stopped") { screen.state == .stopped }
        turn()
        XCTAssertEqual(opened.count, 2, "only the person opens it again")
        XCTAssertEqual(screen.says.title, "Try Again")
    }

    @MainActor func testToUseItNeedsAYesOfItsOwn() async throws {
        var ends: [RemoteBytesEnd] = [], heard: [RemoteHand] = []
        PhoneDemo.openScreen = { end, _ in
            end.onWord = { if case .hands(let hands)? = RemoteWire.read(RemoteScreenWord.self, from: Data($0.utf8)) { heard += hands } }
            ends.append(end)
        }
        defer { PhoneDemo.openScreen = nil }
        let macs = PhoneDemo.macs(), link = macs.links[0], screen = PhoneScreen(link)
        var last: PhoneScreen.Changes?
        func turn() { if last != screen.changes { last = screen.changes; screen.refresh() } }
        macs.wake()
        await wait("the Mac says it has one") { link.hasScreen && link.isFresh }
        screen.fit(.init(1_170, 2_000))
        screen.unlock()
        await wait("it opens") { turn(); return ends.count == 1 }
        let picture = RemotePicture(isWhole: true, size: .init(1_170, 732), units: [Data([0x67, 1]), Data([0x68, 1]), Data([0x65, 1])])
        ends[0].send(picture.data)
        await wait("a picture") { screen.state == .live }

        let here = RemotePoint(0.5, 0.5)
        screen.fingers.tap(here, finger: .zero)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(heard, [], "it only looks")
        XCTAssertFalse(screen.isAsked)
        screen.toggleControl()
        XCTAssertTrue(screen.isAsked)
        await wait("a yes") { turn(); return link.grants?.grants.screen == .control }
        XCTAssertFalse(screen.isAsked)
        ends[0].say(RemoteScreenWord.control(.on))
        await wait("it may") { screen.isInUse }
        screen.fingers.tap(here, finger: .zero)
        await wait("a click there") { heard.count == 3 }
        // What is copied there comes only when it was asked for.
        var copied: [String?] = []
        screen.onCopied = { copied.append($0) }
        ends[0].say(RemoteScreenWord.copied("not asked for", isLast: true))
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(copied, [])
        screen.fingers.copy()
        await wait("it is asked") { heard.last == .copy }
        ends[0].say(RemoteScreenWord.copied("one ", isLast: false))
        ends[0].say(RemoteScreenWord.copied("two", isLast: true))
        await wait("it came") { !copied.isEmpty }
        XCTAssertEqual(copied, ["one two"])
        XCTAssertTrue(screen.fingers.paste("three"))
        await wait("the other way") { heard.last == .paste("three", isLast: true, yields: false) }
        // Only looks again.
        screen.toggleControl()
        XCTAssertFalse(screen.isInUse)
        screen.toggleControl()
        XCTAssertTrue(screen.isInUse)
        ends[0].say(RemoteScreenWord.control(.notAllowedThere))
        await wait("not any more") { !screen.isInUse }
        screen.toggleControl()
        XCTAssertNotNil(screen.gate.problem)
    }

    @MainActor func testAnOlderMacHasNoScreen() async throws {
        let mac = FakeMac(), keys = InMemoryPhoneKeys(), me = RemoteIdentity(), key = RemoteSSHKey(), kept = PhoneMac(mac.link)
        _ = keys.save(me.secret, as: "identity")
        _ = keys.save(key.secret, as: kept.keyName)
        mac[\.keys] = [key.publicLine]
        mac[\.allowed] = [me.id]
        let link = PhoneLink(kept, world: mac.world(keys)), screen = PhoneScreen(link)
        link.wake()
        await wait("fresh") { link.isFresh }
        mac.send(.grants(RemoteGrantState(RemoteGrants(terminal: true), offers: [.terminal])))
        await wait("said") { link.hasTerminal }
        XCTAssertFalse(link.hasScreen)
        screen.fit(.init(800, 600))
        screen.unlock()
        XCTAssertEqual(screen.gate.obstacle, .cannot)
        XCTAssertFalse(mac.requests.contains { if case .askGrant = $0 { true } else { false } })
    }
}

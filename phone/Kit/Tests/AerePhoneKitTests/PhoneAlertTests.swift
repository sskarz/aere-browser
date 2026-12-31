import AereAgentKit
import AereAlertKit
@testable import AerePhoneKit
import Foundation
import XCTest

final class PhoneAlertTests: XCTestCase {
    @MainActor private func wait(_ what: String, _ isSo: () -> Bool, line: UInt = #line) async {
        let end = Date().addingTimeInterval(5)
        while !isSo() {
            guard Date() < end else { return XCTFail("never: \(what)", line: line) }
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    private let chat = UUID(), project = UUID()
    private func site(_ question: String?) -> RemoteProject {
        RemoteProject(id: project, name: "Site", threads: [RemoteThread(id: chat, title: "Grid", agent: "claude", agentName: "Claude Code",
                                                                        group: question == nil ? "working" : "needsYou", question: question.map { "\(chat.uuidString)|\($0)" })])
    }

    @MainActor private func macs(_ mac: FakeMac, alerts: Bool = false) throws -> PhoneMacs {
        let keys = InMemoryPhoneKeys(), me = RemoteIdentity(), key = RemoteSSHKey()
        var kept = PhoneMac(mac.link)
        if alerts {
            let key = mac.identity.alertKey(for: "phone")
            mac[\.offer] = RemoteAlertOffer(isPossible: true, key: key)
            kept.alertKey = key.name
        }
        _ = keys.save(me.secret, as: "identity")
        _ = keys.save(key.secret, as: kept.keyName)
        mac[\.keys] = [key.publicLine]
        mac[\.allowed] = [me.id]
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        try JSONEncoder().encode([kept]).write(to: file)
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        return PhoneMacs(file: file, world: mac.world(keys))
    }

    private func alert(_ mac: FakeMac, ask: String = "perm-1", deny: String? = "no") -> PhoneAlert {
        PhoneAlert(RemoteAlert(title: "t4, Grid", line: "Wants to run: ls", project: project, chat: chat, ask: ask, deny: deny), key: mac.identity.alertKey(for: "phone").name, id: "x")
    }

    /// Off, on, an alert that opens, off again: then its key is gone.
    @MainActor func testAlertsAreTurnedOnAndOff() async throws {
        let mac = FakeMac()
        mac[\.offer] = RemoteAlertOffer(isPossible: true)
        let macs = try macs(mac), link = macs.links[0]
        XCTAssertNil(link.canAlert)
        macs.wake()
        await wait("an offer") { link.canAlert == true }
        XCTAssertFalse(link.hasAlerts)

        let problem = await link.setAlerts(true, account: "a")
        XCTAssertNil(problem)
        XCTAssertTrue(link.hasAlerts)
        let key = mac.identity.alertKey(for: "phone"), sent = alert(mac).alert, post = try XCTUnwrap(RemoteAlertPost(sent, for: [RemoteIdentity().alertKey(for: "phone"), key], id: "x-1"))
        let record = RemoteWire.line(post)
        guard case .opened(let read) = PhoneAlert.find(in: record, id: "x-1", keys: mac.alertKeys) else { return XCTFail("closed") }
        XCTAssertEqual(read.key, key.name)
        XCTAssertEqual(read.alert.line, sent.line)
        let info = read.noted(in: ["ck": 1])
        XCTAssertEqual(PhoneAlert(in: info), read)
        XCTAssertEqual(info.count, 2, "what came with it stays")
        XCTAssertEqual(PhoneAlert.find(in: record, id: "x-2", keys: mac.alertKeys), .unreadable, "put under another name")
        XCTAssertEqual(PhoneAlert.find(in: Data([0]), id: "x-1", keys: mac.alertKeys), .unreadable)
        let others = try XCTUnwrap(RemoteAlertPost(sent, for: [mac.identity.alertKey(for: "other")], id: "x-1"))
        XCTAssertEqual(PhoneAlert.find(in: RemoteWire.line(others), id: "x-1", keys: mac.alertKeys), .forAnother)
        mac.alertKeys.fails = true
        XCTAssertEqual(PhoneAlert.find(in: record, id: "x-1", keys: mac.alertKeys), .unreadable, "it may be for this one")
        mac.alertKeys.fails = false

        let off = await link.setAlerts(false, account: nil)
        XCTAssertNil(off)
        XCTAssertFalse(link.hasAlerts)
        XCTAssertEqual(PhoneAlert.find(in: record, id: "x-1", keys: mac.alertKeys), .forAnother)
    }

    /// Up to beta 55 a Mac writes one for each phone, which this app doesn't read.
    @MainActor func testAMacThatSendsThemTheOldWayNeedsANewerAere() async throws {
        let mac = FakeMac(), macs = try macs(mac, alerts: true), link = macs.links[0]
        mac[\.offer] = RemoteAlertOffer(isPossible: true, key: mac.identity.alertKey(for: "phone"), way: nil)
        XCTAssertTrue(link.hasAlerts)
        XCTAssertFalse(macs.wantsNoAlerts)
        macs.wake()
        await wait("told to stop") { mac.requests.contains { if case .alerts(_, false, nil) = $0 { true } else { false } } }
        await wait("its answer") { mac[\.offer]?.key == nil && !link.hasPresses }
        XCTAssertEqual(mac.requests.filter { if case .alerts = $0 { true } else { false } }.count, 1)
        XCTAssertEqual(link.canAlert, false)
        XCTAssertFalse(link.hasAlerts)
        XCTAssertTrue(macs.wantsNoAlerts)
        let old = try XCTUnwrap(RemoteWire.read(RemoteAlertOffer.self, from: Data(#"{"isPossible":true}"#.utf8)))
        XCTAssertFalse(old.arrives)
    }

    @MainActor func testAMacThatIsTakenOffIsToldToStop() async throws {
        let mac = FakeMac(), macs = try macs(mac, alerts: true)
        _ = mac.alertKeys.save(mac.identity.alertKey(for: "phone").secret, as: mac.identity.alertKey(for: "phone").name)
        macs.wake()
        let link = macs.links[0]
        await wait("on") { link.isFresh && link.canAlert == true }
        macs.remove(link)
        XCTAssertTrue(link.isOn, "the line closes when that Mac has answered")
        await wait("told so") { mac.requests.contains { if case .alerts(_, false, nil) = $0 { true } else { false } } }
        await wait("closed") { !link.isOn }
    }

    @MainActor func testAnAereWithoutAlertsSaysNothing() async throws {
        let mac = FakeMac(), macs = try macs(mac)
        macs.wake()
        await wait("on") { macs.links[0].isFresh }
        XCTAssertNil(macs.links[0].canAlert)
    }

    /// Set up again while its alerts are on.
    @MainActor func testAlertsStayOnWhenAMacIsSetUpAgain() async throws {
        let mac = FakeMac(), macs = try macs(mac, alerts: true)
        _ = mac.alertKeys.save(mac.identity.alertKey(for: "phone").secret, as: mac.identity.alertKey(for: "phone").name)
        macs.wake()
        await wait("on") { macs.links[0].isFresh }
        mac[\.keys].insert(mac.setupKey.publicLine)
        let again = try macs.setUp(mac.link.text).get()
        await wait("added") { again.isAdded }
        XCTAssertEqual(macs.links.count, 1)
        XCTAssertTrue(again.hasAlerts)
        XCTAssertEqual(mac.alertKeys.secret(try XCTUnwrap(again.mac.alertKey)), .success(mac.identity.alertKey(for: "phone").secret))
        macs.remove(again)
        XCTAssertEqual(mac.alertKeys.secret(mac.identity.alertKey(for: "phone").name), .success(nil))
    }

    /// Removed here, or the app was deleted, and set up anew: that Mac still has them on, but nothing listens for them here.
    @MainActor func testAlertsFromBeforeAreOff() async throws {
        let mac = FakeMac(), macs = try macs(mac)
        mac[\.offer] = RemoteAlertOffer(isPossible: true, key: mac.identity.alertKey(for: "phone"))
        macs.wake()
        await wait("told so") { mac.requests.contains { if case .alerts(_, false, nil) = $0 { true } else { false } } }
        await wait("off there") { mac[\.offer]?.key == nil }
        XCTAssertFalse(macs.links[0].hasAlerts)
        XCTAssertEqual(macs.links[0].canAlert, true)
        let problem = await macs.links[0].setAlerts(true, account: "a")
        XCTAssertNil(problem)
        XCTAssertTrue(macs.links[0].hasAlerts)
    }

    // MARK: Don't Allow on the lock screen

    @MainActor func testNoIsSaidWithTheAppClosed() async throws {
        let mac = FakeMac(), macs = try macs(mac, alerts: true)
        let problem = await macs.decline(alert(mac), within: 5)
        XCTAssertNil(problem)
        guard case .answer(_, let to, "perm-1", "no", nil)? = mac.requests.last(where: { $0.pressID != nil }) else { return XCTFail("\(mac.requests)") }
        XCTAssertEqual(to, chat)
        XCTAssertEqual(macs.links[0].state, .off, "nothing stays open behind a closed app")
    }

    @MainActor func testNoThatDoesntArriveSaysSo() async throws {
        let mac = FakeMac(), macs = try macs(mac, alerts: true)
        mac[\.reachable] = false
        let unreached = await macs.decline(alert(mac), within: 0.3)
        XCTAssertEqual(unreached, "Mac mini couldn\u{2019}t be reached, so it still waits.")
        mac[\.reachable] = true
        mac[\.isMute] = true
        let mute = await macs.decline(alert(mac), within: 0.5)
        XCTAssertNotNil(mute)
        XCTAssertEqual(macs.links[0].state, .off)
        let noNo = await macs.decline(alert(mac, deny: nil), within: 0.3)
        XCTAssertNotNil(noNo)
        // From another Mac, whatever it says: only the key that opened it counts.
        let stranger = await macs.decline(PhoneAlert(alert(mac).alert, key: "x", id: "x"), within: 0.3)
        XCTAssertNotNil(stranger)
    }

    @MainActor func testAnAlertGoesWhenItsQuestionIsOver() async throws {
        let mac = FakeMac(), macs = try macs(mac, alerts: true)
        mac[\.projects] = [site("perm-1")]
        XCTAssertFalse(macs.isOver(alert(mac)), "not known before that Mac was asked")
        macs.wake()
        await wait("on") { macs.links[0].isFresh }
        XCTAssertFalse(macs.isOver(alert(mac)))
        XCTAssertTrue(macs.isOver(alert(mac, ask: "perm-2")))
        XCTAssertEqual(macs.place(of: alert(mac))?.chat, chat)
        mac.send(.projects(RemoteProjects([site(nil)])))
        await wait("over") { macs.isOver(alert(mac)) }

        // The same for a chat outside projects.
        let plain = UUID(), about = PhoneAlert(RemoteAlert(title: "Trip", line: "Wants to run: ls", project: RemoteWire.noProject, chat: plain, ask: "perm-3", deny: nil), key: alert(mac).key, id: "y")
        func trip(_ ask: String?) -> RemoteThread { RemoteThread(id: plain, title: "Trip", agent: "claude", agentName: "Claude Code", group: ask == nil ? "idle" : "needsYou", question: ask.map { "\(plain.uuidString)|\($0)" }) }
        mac.send(.projects(RemoteProjects([site(nil)], chats: [trip("perm-3")])))
        await wait("asks") { !macs.isOver(about) }
        XCTAssertEqual(macs.place(of: about)?.project, RemoteWire.noProject)
        mac.send(.projects(RemoteProjects([site(nil)], chats: [trip(nil)])))
        await wait("over too") { macs.isOver(about) }
    }

    /// iOS started the app for an alert before the phone was unlocked: its list can't be read yet, and isn't taken for empty.
    @MainActor func testAListThatCantBeReadYetIsReadLater() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        // A folder in its place exists and can't be read.
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        let mac = FakeMac(), macs = PhoneMacs(file: file, world: mac.world())
        XCTAssertTrue(macs.links.isEmpty)
        XCTAssertFalse(macs.isOver(alert(mac)), "nothing is known yet")
        XCTAssertFalse(macs.wantsNoAlerts)
        try FileManager.default.removeItem(at: file)
        try JSONEncoder().encode([PhoneMac(mac.link)]).write(to: file)
        macs.wake()
        XCTAssertEqual(macs.links.map(\.name), ["Mac mini"])
        macs.sleep()
    }

    /// Distinguishes a current Aere built without iCloud from an older Aere that sends alerts the old way.
    @MainActor func testCurrentMacWithoutICloudIsDistinguishedFromOlderAere() async throws {
        let mac = FakeMac(), macs = try macs(mac), link = macs.links[0]
        XCTAssertNil(link.canAlert)
        XCTAssertNil(link.alertProblem)

        mac[\.offer] = RemoteAlertOffer(isPossible: false)
        macs.wake()
        await wait("no-cloud offer") { link.canAlert == false }
        XCTAssertEqual(link.alertProblem, .noCloud)

        mac.send(.alerts(RemoteAlertOffer(isPossible: true, way: nil)))
        await wait("old way") { link.alertProblem == .needsUpdate }
        XCTAssertEqual(link.canAlert, false)

        mac.send(.alerts(RemoteAlertOffer(isPossible: false, way: nil)))
        await wait("old no-cloud") { link.alertProblem == .needsUpdate }
        XCTAssertEqual(link.canAlert, false)

        mac.send(.alerts(RemoteAlertOffer(isPossible: true)))
        await wait("ready") { link.canAlert == true }
        XCTAssertNil(link.alertProblem)
        macs.sleep()
    }
}

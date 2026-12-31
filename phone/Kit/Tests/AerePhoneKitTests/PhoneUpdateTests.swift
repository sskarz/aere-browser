import AereAgentKit
import AereAlertKit
@testable import AerePhoneKit
import Foundation
import XCTest

/// Updating a Mac's Aere from the phone, against `FakeMac`.
final class PhoneUpdateTests: XCTestCase {
    @MainActor private func wait(_ what: String, line: UInt = #line, _ isSo: () -> Bool) async {
        let end = Date().addingTimeInterval(5)
        while !isSo() {
            guard Date() < end else { return XCTFail("never: \(what)", line: line) }
            try? await Task.sleep(for: .milliseconds(2))
        }
    }
    @MainActor private func rest(_ milliseconds: Int = 60) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }

    private let old = RemoteUpdate.Version(name: "Beta 53", build: "1800"), new = RemoteUpdate.Version(name: "Beta 54", build: "1850")
    private let busy = RemoteUpdate.Chat(id: UUID(), title: "New grid", agent: "claude")
    private var offered: RemoteUpdate { RemoteUpdate(running: old, offer: new, working: [busy], others: ["download"]) }
    private var going: RemoteUpdate { RemoteUpdate(running: old, offer: new, progress: 0.85) }

    @MainActor private func known(_ mac: FakeMac, update: RemoteUpdate?, second: Double = 0.02) -> PhoneLink {
        let keys = InMemoryPhoneKeys(), me = RemoteIdentity(), key = RemoteSSHKey(), kept = PhoneMac(mac.link)
        _ = keys.save(me.secret, as: "identity")
        _ = keys.save(key.secret, as: kept.keyName)
        mac[\.keys] = [key.publicLine]
        mac[\.allowed] = [me.id]
        mac[\.update] = update
        return PhoneLink(kept, world: mac.world(keys, second: second))
    }
    private func asks(_ mac: FakeMac) -> [RemoteUpdateAsk] { mac.requests.compactMap { if case .update(_, let ask) = $0 { ask } else { nil } } }

    @MainActor func testAnAereThatSaysNothingShowsNothingAndIsAskedNothing() async {
        let mac = FakeMac(), link = known(mac, update: nil)
        link.wake()
        await wait("on") { link.isFresh }
        link.lookForUpdate()
        link.updateNow()
        link.updateWhenDone()
        await rest()
        XCTAssertNil(link.updateCard)
        XCTAssertEqual(asks(mac), [])
    }

    @MainActor func testNowNamesWhatThePersonSawAndTheRestartLooksLikeAnUpdate() async {
        let mac = FakeMac(), link = known(mac, update: offered)
        link.wake()
        await wait("offered") { link.updateCard == .ready(self.new) }
        link.updateNow()
        XCTAssertEqual(link.updateCard, .goes(new, progress: 0), "at once")
        await wait("asked") { self.asks(mac) == [.now(build: "1850", stopping: [self.busy.id], others: ["download"])] }
        mac.send(.update(going))
        await wait("it says so") { link.updateCard == .goes(self.new, progress: 0.85) }
        mac[\.reachable] = false
        mac.drop()
        let before = mac.connections
        await wait("tries") { mac.connections > before + 2 }
        XCTAssertNil(link.trouble, "no \u{201C}Can\u{2019}t reach\u{201D} for a Mac that updates")
        XCTAssertEqual(link.updateCard, .goes(new, progress: 0.85))
        mac[\.update] = RemoteUpdate(running: new)
        mac[\.reachable] = true
        await wait("there") { link.updateCard == .done(self.new) }
        XCTAssertFalse(link.isUpdating)
        await wait("and gone") { link.updateCard == nil }
        XCTAssertEqual(asks(mac).count, 1, "not asked again: that Mac had answered")
    }

    @MainActor func testAPressWhoseAnswerWasLostGoesToTheNewAereToo() async {
        let mac = FakeMac(), link = known(mac, update: offered)
        mac[\.answersPresses] = false
        link.wake()
        await wait("offered") { link.updateCard != nil }
        link.updateNow()
        await wait("asked") { self.asks(mac).count == 1 }
        mac[\.answersPresses] = true
        mac[\.update] = RemoteUpdate(running: new)
        mac.drop()
        await wait("there") { link.updateCard == .done(self.new) }
        XCTAssertNil(link.updateProblem)
        await wait("once more") { self.asks(mac).count == 2 && !link.hasPresses }
        XCTAssertEqual(asks(mac)[0], asks(mac)[1])
    }

    @MainActor func testWhatCameMeanwhileIsShownAndNothingHappens() async {
        let mac = FakeMac(), link = known(mac, update: offered)
        link.wake()
        await wait("offered") { link.updateCard != nil }
        mac[\.refusal] = "Something else began there meanwhile."
        link.updateNow()
        await wait("why") { link.updateProblem == "Something else began there meanwhile." }
        XCTAssertEqual(link.updateCard, .ready(new))
        link.updateNow()
        XCTAssertNil(link.updateProblem, "gone with the next try")
    }

    @MainActor func testWaitingAndCallingItOffShowAtOnce() async {
        let mac = FakeMac(), link = known(mac, update: offered)
        link.wake()
        await wait("offered") { link.updateCard != nil }
        link.updateWhenDone()
        XCTAssertEqual(link.updateCard, .waits(new))
        var waiting = offered
        waiting.waits = true
        mac.send(.update(waiting))
        await wait("said") { link.update?.waits == true && !link.hasPresses }
        XCTAssertEqual(link.updateCard, .waits(new))
        link.dontUpdate()
        XCTAssertEqual(link.updateCard, .ready(new))
        mac.send(.update(offered))
        await wait("said") { link.update?.waits == nil && !link.hasPresses }
        XCTAssertEqual(link.updateCard, .ready(new))
        XCTAssertEqual(asks(mac), [.whenDone(build: "1850"), .cancel])
        mac[\.refusal] = "No."
        link.updateWhenDone()
        await wait("back") { link.updateCard == .ready(self.new) && link.updateProblem == "No." }
    }

    @MainActor func testOneThatWaitedAndBeganByItselfShowsTheSame() async {
        var waiting = offered
        waiting.waits = true
        let mac = FakeMac(), link = known(mac, update: waiting)
        link.wake()
        await wait("waits") { link.updateCard == .waits(self.new) }
        mac.send(.update(going))
        await wait("goes") { link.isUpdating }
        mac[\.update] = RemoteUpdate(running: new)
        mac.drop()
        await wait("there") { link.updateCard == .done(self.new) }
    }

    @MainActor func testOneThatWaitedAndWasFasterThanItsWordShowsTheEnd() async {
        var waiting = offered
        waiting.waits = true
        let mac = FakeMac(), link = known(mac, update: waiting)
        link.wake()
        await wait("waits") { link.updateCard == .waits(self.new) }
        mac[\.update] = RemoteUpdate(running: new)
        mac.drop()
        await wait("there") { link.updateCard == .done(self.new) }
    }

    /// Bug class: "Updating" over the reason why it won't come back.
    @MainActor func testANewAereThatRefusesThisPhoneEndsIt() async {
        let mac = FakeMac(), link = known(mac, update: offered)
        link.wake()
        await wait("offered") { link.updateCard != nil }
        link.updateNow()
        mac.send(.update(going))
        await wait("goes") { link.isAwayForUpdate && !link.hasPresses }
        // It closed in the middle of a greeting: that is still the restart.
        mac.drop(.other(.other(nil)))
        await rest(20)
        XCTAssertNil(link.trouble)
        await wait("back") { link.isOn }
        mac.drop(.other(.thisMacNeedsUpdate))
        await wait("why") { link.trouble == .thisMacNeedsUpdate }
        XCTAssertFalse(link.isUpdating)
        XCTAssertNil(link.updateCard)
    }

    @MainActor func testAnAereThatComesBackWithoutAWordAboutUpdatesOffersNone() async {
        let mac = FakeMac(), link = known(mac, update: offered)
        link.wake()
        await wait("offered") { link.updateCard != nil }
        mac[\.update] = nil
        mac.drop()
        await wait("gone") { link.isOn && link.update == nil }
        XCTAssertNil(link.updateCard)
    }

    @MainActor func testWhileItIsOnlyDownloadedAChatIsAsAlways() async {
        let mac = FakeMac(), link = known(mac, update: offered)
        link.wake()
        await wait("offered") { link.updateCard != nil }
        mac.send(.update(RemoteUpdate(running: old, offer: new, progress: 0.3)))
        await wait("downloads") { link.isUpdating }
        XCTAssertFalse(link.isAwayForUpdate)
        mac[\.reachable] = false
        mac.drop()
        await wait("a line that drops is said") { link.trouble != nil }
        XCTAssertNil(link.updateCard)
    }

    @MainActor func testAMessageWrittenMeanwhileWaitsWithTheAppPutAway() async {
        let mac = FakeMac(), link = known(mac, update: offered)
        link.wake()
        await wait("offered") { link.updateCard != nil }
        link.updateNow()
        mac.send(.update(going))
        await wait("goes") { link.isAwayForUpdate && !link.hasPresses }
        mac[\.reachable] = false
        mac.drop()
        await wait("away") { !link.isOn }
        link.send("And the ferns", project: UUID(), chat: UUID())
        link.sleep()
        await rest(20)
        XCTAssertNil(link.outgoing.first?.problem)
        mac[\.update] = RemoteUpdate(running: new)
        mac[\.reachable] = true
        link.wake()
        await wait("sent") { mac.requests.contains { if case .send(_, _, _, "And the ferns", _, _, _, _) = $0 { true } else { false } } }
    }

    @MainActor func testWhatWentWrongIsForgottenOnceItIsOver() async {
        let mac = FakeMac(), link = known(mac, update: offered)
        link.wake()
        await wait("offered") { link.updateCard != nil }
        mac[\.refusal] = "Something else began there meanwhile."
        link.updateNow()
        await wait("why") { link.updateProblem != nil }
        mac.send(.update(RemoteUpdate(running: new)))
        await wait("somebody did it there") { link.update?.offer == nil }
        XCTAssertNil(link.updateProblem)
        XCTAssertFalse(link.hasUpdateToShow)
    }

    @MainActor func testSomethingThisAppHasNoWordsForIsSaidToBeThere() async {
        let mac = FakeMac(), link = known(mac, update: RemoteUpdate(running: old, offer: new, others: ["vault"]))
        link.wake()
        await wait("offered") { link.updateCard != nil }
        XCTAssertFalse(link.updateIsInNobodysWay)
        XCTAssertTrue(link.updateEndsMore)
        XCTAssertEqual(link.updateEnds, [])
    }

    @MainActor func testTheOldAereComesBack() async {
        let mac = FakeMac(), link = known(mac, update: offered)
        link.wake()
        await wait("offered") { link.updateCard != nil }
        link.updateNow()
        mac.send(.update(going))
        await wait("goes") { link.update?.progress != nil && !link.hasPresses }
        mac.drop()
        await wait("says so") { link.updateProblem != nil }
        XCTAssertEqual(link.updateCard, .ready(new), "and can be tried again")
        // It was called off there, and says nothing.
        link.updateNow()
        mac.send(.update(going))
        await wait("goes") { link.update?.progress != nil }
        mac.send(.update(offered))
        await wait("called off") { link.updateCard == .ready(self.new) }
        XCTAssertNil(link.updateProblem)
    }

    @MainActor func testAMacThatNeverComesBackIsSaidInTheEnd() async {
        let mac = FakeMac(), link = known(mac, update: offered, second: 0.002)
        link.wake()
        await wait("offered") { link.updateCard != nil }
        link.updateNow()
        mac.send(.update(going))
        await wait("goes") { link.update?.progress != nil && !link.hasPresses }
        mac[\.reachable] = false
        mac.drop(.exited(69, said: ""))
        await rest(100)
        XCTAssertNil(link.trouble)
        // What is pressed meanwhile waits for it.
        var problem: String??
        Task { problem = .some(await link.press { .stop(id: $0, chat: UUID()) }) }
        await rest(350)
        XCTAssertTrue(problem == nil, "it waits, though longer than any other press")
        await wait("late") { link.isUpdateLate }
        await wait("given up") { problem != nil }
        XCTAssertNotNil(link.troubleText)
        mac[\.update] = RemoteUpdate(running: new)
        mac[\.reachable] = true
        link.wake()
        await wait("after all") { link.updateCard == .done(self.new) }
        XCTAssertNil(link.trouble)
    }

    @MainActor func testPutAwayWhileItUpdates() async {
        let mac = FakeMac(), link = known(mac, update: offered)
        mac[\.answersPresses] = false
        link.wake()
        await wait("offered") { link.updateCard != nil }
        link.updateNow()
        await wait("asked") { self.asks(mac).count == 1 }
        link.sleep()
        XCTAssertEqual(link.updateCard, .goes(new, progress: 0), "nobody knows better yet")
        mac[\.update] = RemoteUpdate(running: new)
        link.wake()
        await wait("there") { link.updateCard == .done(self.new) }
    }

    @MainActor func testAnAgentIsUpdatedAndItsRowSaysWhatCameOfIt() async {
        var said = RemoteUpdate(running: old, agents: [.init(id: "codex", name: "Codex", version: "0.180.0", newer: "0.181.2")])
        let mac = FakeMac(), link = known(mac, update: said)
        link.wake()
        await wait("offered") { link.updatableAgents.count == 1 }
        XCTAssertNil(link.updateCard)
        XCTAssertTrue(link.hasUpdateToShow)
        link.updateAgent("codex")
        XCTAssertEqual(link.updatableAgents.first?.isUpdating, true, "at once")
        link.updateAgent("codex")
        await wait("asked") { !link.hasPresses }
        XCTAssertEqual(asks(mac), [.agent("codex")])
        said.agents?[0].isUpdating = true
        mac.send(.update(said))
        await wait("said") { link.update?.agents?.first?.isUpdating == true }
        said.agents = [.init(id: "codex", name: "Codex", version: "0.181.2")]
        mac.send(.update(said))
        await wait("there") { link.updatableAgents.first == .init(id: "codex", name: "Codex", version: "0.181.2") }
        said.agents = [.init(id: "codex", name: "Codex", version: "0.181.2", newer: "0.182.0")]
        mac.send(.update(said))
        await wait("another") { link.updatableAgents.first?.newer != nil }
        mac[\.refusal] = "Codex is already updating."
        link.updateAgent("codex")
        await wait("why") { link.updatableAgents.first?.problem == "Codex is already updating." }
        XCTAssertNil(link.updatableAgents.first?.isUpdating)
    }

    @MainActor func testThePretendMacUpdatesFromBeginningToEnd() async {
        let macs = PhoneDemo.macs(hasUpdate: true), link = macs.links[0]
        macs.wake()
        await wait("offered") { if case .ready? = link.updateCard { link.update?.asking?.isEmpty == false } else { false } }
        XCTAssertFalse(link.updateIsInNobodysWay)
        link.updateNow()
        await wait("goes") { link.update?.progress != nil }
        await wait("away") { !link.isOn }
        XCTAssertNil(link.trouble)
        let end = Date().addingTimeInterval(12)
        while link.isUpdating, Date() < end { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(link.updateCard, .done(.init(name: "Beta 54", build: "2")))
    }

    func testAnAereFromBeforeReadsNoneOfItAndTheWireKeepsIt() throws {
        let event = RemoteEvent.update(offered), request = RemoteRequest.update(id: "1", .now(build: "1850", stopping: [busy.id], others: ["page"]))
        XCTAssertEqual(RemoteWire.read(RemoteEvent.self, from: RemoteWire.line(event)), event)
        XCTAssertEqual(RemoteWire.read(RemoteRequest.self, from: RemoteWire.line(request)), request)
        XCTAssertEqual(request.pressID, "1")
    }
}

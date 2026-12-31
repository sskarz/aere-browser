import AereAgentKit
import AereAlertKit
@testable import AerePhoneKit
import Foundation
import XCTest

/// An agent on the Mac is signed out, and its person signs it in from here.
final class PhoneSignInTests: XCTestCase {
    private let chat = UUID(), project = UUID()
    private let claude = RemoteSignInOffer(agent: "claude", name: "Claude Code")
    private let page = RemoteSignIn.Page(address: URL(string: "https://claude.ai/oauth/authorize?state=x")!, takesCode: true)

    @MainActor private func wait(_ what: String, line: UInt = #line, _ isSo: () -> Bool) async {
        let end = Date().addingTimeInterval(5)
        while !isSo() {
            guard Date() < end else { return XCTFail("never: \(what)", line: line) }
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    private func projects(_ offers: [RemoteSignInOffer]?) -> RemoteEvent { .projects(RemoteProjects([site], agents: [RemoteAgent(kind: "codex", name: "Codex")], signIns: offers)) }
    private var site: RemoteProject {
        RemoteProject(id: project, name: "Site", icon: nil, threads: [RemoteThread(id: chat, label: "t4", title: "New grid", agent: "claude", agentName: "Claude Code", group: "idle")])
    }
    private func talk(_ entries: [RemoteEntry]) -> RemoteChat {
        RemoteChat(id: chat, project: project, revision: 1, state: RemoteChatState(title: "New grid", agent: "claude", agentName: "Claude Code"), entries: entries)
    }
    private let inVain = [RemoteEntry(id: 0, kind: "user", text: "Fix it"),
                          RemoteEntry(id: 1, kind: "notice", text: "Claude Code isn't signed in. Sign in from Settings \u{25B8} AI Agents.")]

    @MainActor private func known(_ mac: FakeMac, offers: [RemoteSignInOffer]?, file: URL? = nil, keys: InMemoryPhoneKeys = InMemoryPhoneKeys()) -> PhoneLink {
        let me = RemoteIdentity(), key = RemoteSSHKey(), kept = PhoneMac(mac.link)
        _ = keys.save(me.secret, as: "identity")
        _ = keys.save(key.secret, as: kept.keyName)
        mac[\.keys] = [key.publicLine]
        mac[\.allowed] = [me.id]
        mac[\.projects] = [site]
        mac[\.agents] = [RemoteAgent(kind: "codex", name: "Codex")]
        mac[\.signIns] = offers
        mac[\.chats] = [chat: talk([])]
        return PhoneLink(kept, world: mac.world(keys))
    }

    private func asks(_ mac: FakeMac) -> [RemoteSignInAsk] { mac.requests.compactMap { if case .signIn(_, _, let ask) = $0 { ask } else { nil } } }
    private func messages(_ mac: FakeMac) -> [String] { mac.requests.compactMap { if case .send(_, _, _, let text, _, _, _, _) = $0 { text } else { nil } } }

    @MainActor func testAMessageWaitsForTheSignInAndThenGoes() async throws {
        let mac = FakeMac(), link = known(mac, offers: [claude])
        link.wake()
        await wait("on") { link.isOn && link.isFresh }
        XCTAssertTrue(link.needsSignIn("claude"))
        XCTAssertEqual(link.agentsAndSignedOut?.map(\.kind), ["codex", "claude"])
        XCTAssertEqual(link.signInsShown, ["claude"])
        link.send("Fix the login test", project: project, chat: chat)
        await wait("waits") { link.outgoing.first?.waits == true }
        XCTAssertNil(link.outgoing.first?.problem)
        XCTAssertFalse(link.hasPresses, "the app needn't stay awake for it")
        XCTAssertEqual(messages(mac), [])

        link.signIn("claude", from: chat)
        link.signIn("claude", from: chat)
        let run = try XCTUnwrap(link.signIn(of: "claude")?.run)
        await wait("asked once") { self.asks(mac) == [.start(agent: "claude")] }
        mac.send(.signIn(RemoteSignIn(run: run, agent: "claude", step: .page(page))))
        await wait("page") { link.signIn(of: "claude")?.page == self.page }
        for no in ["", "  \n", "one\ntwo", String(repeating: "a", count: 4_097)] { XCTAssertFalse(link.give(code: no, for: "claude")) }
        XCTAssertTrue(link.give(code: " abc#def \n", for: "claude"))
        XCTAssertEqual(link.signIn(of: "claude")?.step, .checking)
        XCTAssertFalse(link.give(code: "again", for: "claude"), "one at a time")
        await wait("code") { self.asks(mac).last == .code("abc#def") }

        // Still said to be signed out until that Mac says otherwise: nothing jumps.
        mac.send(.signIn(RemoteSignIn(run: run, agent: "claude", step: .done(account: "sam@example.com"))))
        mac.send(projects([]))
        await wait("done") { link.signIn(of: "claude")?.step == .done(account: "sam@example.com") }
        XCTAssertEqual(messages(mac), [], "the card says so first")
        await wait("sent") { link.outgoing.isEmpty }
        XCTAssertEqual(messages(mac), ["Fix the login test"])
        XCTAssertNil(link.signIn(of: "claude"))
        XCTAssertEqual(link.signInsShown, [])
    }

    /// The Mac only found out by the message itself: it goes out once more, but never twice.
    @MainActor func testWhatWasSaidInVainIsSaidAgain() async throws {
        let mac = FakeMac(), link = known(mac, offers: [claude])
        mac[\.chats] = [chat: talk(inVain)]
        link.wake()
        link.watch(chat)
        await wait("chat") { link.chats[self.chat] != nil && link.isFresh }
        XCTAssertTrue(link.outgoing.isEmpty, "it may have been said on the Mac: it waits here once the person signs in from here")
        link.signIn("claude", from: chat)
        XCTAssertEqual(link.outgoing.map(\.waits), [true])
        XCTAssertEqual(shown(link), [], "it stands below, not twice")
        let run = try XCTUnwrap(link.signIn(of: "claude")?.run)
        mac.send(.signIn(RemoteSignIn(run: run, agent: "claude", step: .done(account: nil))))
        await wait("said again") { self.messages(mac) == ["Fix it"] }
        try? await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(messages(mac), ["Fix it"])
        mac.send(.chat(talk(inVain + [RemoteEntry(id: 2, kind: "user", text: "Fix it"), RemoteEntry(id: 3, kind: "agent", text: "Done.")])))
        await wait("answered") { self.shown(link) == ["Fix it", "Done."] }
    }

    @MainActor private func shown(_ link: PhoneLink) -> [String] { link.chats[chat].map { link.entries(of: $0).map(\.text) } ?? ["-"] }

    /// The Mac finds out by a message from here. It waits here then, whatever becomes of that Mac meanwhile.
    @MainActor private func refused(_ mac: FakeMac, _ link: PhoneLink, before: [RemoteEntry] = []) async {
        mac[\.chats] = [chat: talk(before)]
        link.wake()
        link.watch(chat)
        await wait("chat") { link.chats[self.chat] != nil && link.isFresh }
        link.send("Fix it", project: project, chat: chat)
        await wait("sent") { self.messages(mac) == ["Fix it"] }
        let all = talk(before + inVain.map { RemoteEntry(id: $0.id + before.count, kind: $0.kind, text: $0.text) })
        mac[\.chats] = [chat: all]
        mac[\.signIns] = [claude]
        mac.send(.chat(all))
        mac.send(projects([claude]))
        await wait("waits") { link.outgoing.map(\.waits) == [true] }
        XCTAssertEqual(shown(link), before.map(\.text))
    }
    private let earlier = [RemoteEntry(id: 0, kind: "user", text: "Hello"), RemoteEntry(id: 1, kind: "agent", text: "Hi.")]

    /// Aere started again on that Mac, which has forgotten the message, and somebody signs the agent in there.
    @MainActor func testARefusedMessageOutlivesThatMacsAere() async throws {
        for before in [[], earlier] {
            let mac = FakeMac(), link = known(mac, offers: [])
            await refused(mac, link, before: before)
            mac[\.chats] = [chat: talk(before)]
            mac.drop()
            await wait("on again") { link.isOn && link.isFresh && mac.connections == 2 }
            XCTAssertEqual(messages(mac), ["Fix it"])
            XCTAssertEqual(link.outgoing.map(\.waits), [true])
            mac[\.signIns] = []
            mac.send(projects([]))
            await wait("said again") { self.messages(mac) == ["Fix it", "Fix it"] && link.outgoing.isEmpty }
            link.sleep()
        }
    }

    /// Signed in on that Mac, with nothing else going on.
    @MainActor func testARefusedMessageGoesWhenItIsSignedInElsewhere() async throws {
        let mac = FakeMac(), link = known(mac, offers: [])
        await refused(mac, link)
        mac.send(projects([]))
        await wait("said again") { self.messages(mac) == ["Fix it", "Fix it"] && link.outgoing.isEmpty }
        // And in vain once more: it waits once more.
        mac.send(.chat(talk(inVain + inVain.map { RemoteEntry(id: $0.id + 2, kind: $0.kind, text: $0.text) })))
        mac.send(projects([claude]))
        await wait("waits again") { link.outgoing.map(\.waits) == [true] }
        XCTAssertEqual(shown(link), [])
        link.sendNow(link.outgoing[0].id)
        await wait("goes all the same") { self.messages(mac).count == 3 }
    }

    /// While the phone was away the person went to the Mac, signed the agent in and wrote there.
    @MainActor func testARefusedMessageDoesntGoWhereSomebodyWentOn() async throws {
        for (text, isNeedless) in [("Fix it", true), ("Never mind", false)] {
            let mac = FakeMac(), link = known(mac, offers: [])
            await refused(mac, link, before: earlier)
            link.unwatch(chat)
            link.sleep()
            mac[\.signIns] = []
            mac[\.chats] = [chat: talk(earlier + [RemoteEntry(id: 4, kind: "user", text: text), RemoteEntry(id: 5, kind: "agent", text: "Done.")])]
            link.wake()
            await wait("looked") { isNeedless ? link.outgoing.isEmpty : link.outgoing.first?.problem != nil }
            XCTAssertEqual(messages(mac), ["Fix it"])
            await wait("looks no longer") { !link.isWatching(self.chat) }
            link.sleep()
        }
    }

    /// The app was ended, and the agent was signed in on the Mac: the phone looks into the chat, and says it once.
    @MainActor func testARefusedMessageGoesTheNextTime() async throws {
        let mac = FakeMac(), keys = InMemoryPhoneKeys(), file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        mac[\.keys] = [mac.setupKey.publicLine]
        mac[\.projects] = [site]
        mac[\.signIns] = []
        let macs = PhoneMacs(file: file, world: mac.world(keys))
        let link = try macs.setUp(mac.link.text).get()
        await wait("added") { link.isAdded && link.isFresh }
        await refused(mac, link)
        macs.sleep()

        mac[\.signIns] = []
        let again = PhoneMacs(file: file, world: mac.world(keys)), kept = again.links[0]
        XCTAssertEqual(kept.outgoing.map(\.text), ["Fix it"])
        again.wake()
        await wait("sent") { self.messages(mac) == ["Fix it", "Fix it"] }
        mac.send(.chat(talk(inVain + [RemoteEntry(id: 2, kind: "user", text: "Fix it")])))
        await wait("looks no longer") { kept.outgoing.isEmpty && !kept.isWatching(self.chat) }
        again.sleep()
    }

    /// An agent's own history may bring back the message without the refusal, or with it in the agent's words.
    @MainActor func testARefusedMessageGoesWhereOnlyItsWordsAreLeft() async throws {
        let mine = RemoteEntry(id: 2, kind: "user", text: "Fix it")
        for left in [[mine], [mine, RemoteEntry(id: 3, kind: "agent", text: "Not logged in \u{00B7} Please run /login")]] {
            let mac = FakeMac(), link = known(mac, offers: [])
            await refused(mac, link, before: earlier)
            mac[\.chats] = [chat: talk(earlier + left)]
            mac.drop()
            await wait("back") { mac.connections == 2 && link.isFresh && link.chats[self.chat]?.entries.count == 2 + left.count }
            XCTAssertEqual(shown(link), ["Hello", "Hi."], "it stands below")
            mac[\.signIns] = []
            mac.send(projects([]))
            await wait("said again") { self.messages(mac) == ["Fix it", "Fix it"] && link.outgoing.isEmpty }
            // (2026-12-26) It stood there twice for good.
            let next = [RemoteEntry(id: 4, kind: "user", text: "Fix it"), RemoteEntry(id: 5, kind: "agent", text: "Done.")]
            mac.send(.chat(talk(earlier + left + next)))
            await wait("answered") { self.shown(link) == ["Hello", "Hi.", "Fix it", "Done."] }
            let kept = try JSONDecoder().decode(PhoneMac.self, from: JSONEncoder().encode(link.kept)), again = PhoneLink(kept, world: mac.world(InMemoryPhoneKeys()))
            XCTAssertEqual(again.entries(of: talk(earlier + left + next)).map(\.text), ["Hello", "Hi.", "Fix it", "Done."], "nor the next time")
            // What had an answer stays, and so does the last one.
            let more = next + [RemoteEntry(id: 6, kind: "user", text: "Fix it")]
            XCTAssertEqual(again.entries(of: talk(earlier + more)).map(\.text), ["Hello", "Hi.", "Fix it", "Done.", "Fix it"])
            link.sleep()
        }
    }

    /// Nothing was missed while the line was gone, so that Mac says nothing by itself.
    @MainActor func testWhatWasSaidInVainGoesAfterABreak() async throws {
        let mac = FakeMac(), link = known(mac, offers: [claude])
        mac[\.chats] = [chat: talk(inVain)]
        link.wake()
        link.watch(chat)
        await wait("chat") { link.chats[self.chat] != nil && link.isFresh }
        mac.drop()
        await wait("again") { mac.connections == 2 && link.isOn && link.isFresh }
        link.signIn("claude", from: chat)
        mac[\.signIns] = []
        mac.send(projects([]))
        await wait("said again") { self.messages(mac) == ["Fix it"] && link.outgoing.isEmpty }
        XCTAssertTrue(link.isWatching(chat), "its page is on screen")
    }

    /// The person leaves the page before the answer comes.
    @MainActor func testARefusedMessageWaitsWithoutItsPage() async throws {
        let mac = FakeMac(), link = known(mac, offers: [])
        link.wake()
        link.watch(chat)
        await wait("chat") { link.chats[self.chat] != nil && link.isFresh }
        link.send("Fix it", project: project, chat: chat)
        await wait("sent") { link.saidHere[self.chat] != nil }
        link.unwatch(chat)
        mac[\.chats] = [chat: talk(inVain)]
        mac.send(projects([claude]))
        await wait("waits") { link.outgoing.map(\.waits) == [true] }
        mac.send(projects([]))
        await wait("said again") { self.messages(mac) == ["Fix it", "Fix it"] }
        mac.send(.chat(talk(inVain + [RemoteEntry(id: 2, kind: "user", text: "Fix it"), RemoteEntry(id: 3, kind: "agent", text: "Done.")])))
        await wait("looks no longer") { link.outgoing.isEmpty && !link.isWatching(self.chat) }
    }

    /// The second one waits in line on that Mac, which sends it along with the first (`AgentPaneChat.sendFromPerson`).
    @MainActor func testTwoInARow() async throws {
        let mac = FakeMac(), link = known(mac, offers: [])
        link.wake()
        link.watch(chat)
        await wait("chat") { link.chats[self.chat] != nil && link.isFresh }
        for text in ["Fix it", "Also the footer"] { link.send(text, project: project, chat: chat) }
        await wait("sent") { self.messages(mac).count == 2 && link.saidHere[self.chat]?.count == 2 }
        var all = talk(inVain)
        all.state.waiting = ["Also the footer"]
        mac.send(.chat(all))
        mac.send(projects([claude]))
        await wait("waits") { link.outgoing.filter { $0.waits == true }.map(\.text) == ["Fix it"] }
        mac.send(projects([]))
        await wait("said again") { self.messages(mac) == ["Fix it", "Also the footer", "Fix it"] }
        mac.send(.chat(talk(inVain + [RemoteEntry(id: 2, kind: "user", text: "Fix it\n\nAlso the footer")])))
        await wait("once on the page") { self.shown(link) == ["Fix it\n\nAlso the footer"] && link.outgoing.isEmpty }
    }

    /// Both were refused, one after the other.
    @MainActor func testTwoRefused() async throws {
        let mac = FakeMac(), link = known(mac, offers: [])
        link.wake()
        link.watch(chat)
        await wait("chat") { link.chats[self.chat] != nil && link.isFresh }
        for text in ["One", "Two"] { link.send(text, project: project, chat: chat) }
        await wait("sent") { self.messages(mac).count == 2 && link.saidHere[self.chat]?.count == 2 }
        func vain(_ text: String, _ id: Int) -> [RemoteEntry] { [RemoteEntry(id: id, kind: "user", text: text), RemoteEntry(id: id + 1, kind: "notice", text: inVain[1].text)] }
        mac.send(.chat(talk(vain("One", 0) + vain("Two", 2))))
        mac.send(projects([claude]))
        await wait("both wait") { link.outgoing.map(\.text) == ["One", "Two"] && link.outgoing.allSatisfy { $0.waits == true } }
        XCTAssertEqual(shown(link), [])
        mac.send(projects([]))
        await wait("both go") { self.messages(mac) == ["One", "Two", "One", "Two"] && link.outgoing.isEmpty }
    }

    /// And that Mac's Aere started again: it brings back what had an answer, or also the words of the two.
    @MainActor func testTwoRefusedOutliveThatMacsAere() async throws {
        func said(_ text: String, _ id: Int) -> RemoteEntry { RemoteEntry(id: id, kind: "user", text: text) }
        for left in [[], [said("One", 2), said("Two", 3)]] {
            let mac = FakeMac(), link = known(mac, offers: [])
            mac[\.chats] = [chat: talk(earlier)]
            link.wake()
            link.watch(chat)
            await wait("chat") { link.chats[self.chat] != nil && link.isFresh }
            for text in ["One", "Two"] { link.send(text, project: project, chat: chat) }
            await wait("sent") { self.messages(mac).count == 2 && link.saidHere[self.chat]?.count == 2 }
            mac.send(.chat(talk(earlier + [said("One", 2), RemoteEntry(id: 3, kind: "notice", text: inVain[1].text), said("Two", 4), RemoteEntry(id: 5, kind: "notice", text: inVain[1].text)])))
            mac.send(projects([claude]))
            await wait("both wait") { link.outgoing.map(\.text) == ["One", "Two"] }
            mac[\.chats] = [chat: talk(earlier + left)]
            mac[\.signIns] = [claude]
            mac.drop()
            await wait("back") { mac.connections == 2 && link.isFresh && link.chats[self.chat]?.entries.count == 2 + left.count }
            XCTAssertEqual(shown(link), ["Hello", "Hi."])
            mac.send(projects([]))
            await wait("both go") { self.messages(mac) == ["One", "Two", "One", "Two"] && link.outgoing.isEmpty }
            link.sleep()
        }
    }

    /// That Mac sent the two in one message, and it was refused.
    @MainActor func testTwoRefusedAsOne() async throws {
        let mac = FakeMac(), link = known(mac, offers: [])
        link.wake()
        link.watch(chat)
        await wait("chat") { link.chats[self.chat] != nil && link.isFresh }
        for text in ["One", "Two"] { link.send(text, project: project, chat: chat) }
        await wait("sent") { self.messages(mac).count == 2 && link.saidHere[self.chat]?.count == 2 }
        mac.send(.chat(talk([RemoteEntry(id: 0, kind: "user", text: "One\n\nTwo"), inVain[1]])))
        mac.send(projects([claude]))
        await wait("waits") { link.outgoing.map(\.text) == ["One\n\nTwo"] && link.outgoing.first?.waits == true }
        XCTAssertNil(link.saidHere[chat])
        mac.send(projects([]))
        await wait("goes") { self.messages(mac) == ["One", "Two", "One\n\nTwo"] }
    }

    /// Refused, and signed in on that Mac, while the phone was in a pocket. It goes once, also where the Mac goes on refusing it.
    @MainActor func testRefusedAndSignedInWhileAway() async throws {
        for isOpen in [true, false] {
            let mac = FakeMac(), link = known(mac, offers: [])
            link.wake()
            link.watch(chat)
            await wait("chat") { link.chats[self.chat] != nil && link.isFresh }
            link.send("Fix it", project: project, chat: chat)
            await wait("sent") { link.saidHere[self.chat] != nil && link.outgoing.isEmpty }
            if !isOpen { link.unwatch(chat) }
            link.sleep()
            var all = talk(inVain)
            all.revision = 2
            mac[\.chats] = [chat: all]
            link.wake()
            await wait("said again") { self.messages(mac) == ["Fix it", "Fix it"] && link.outgoing.isEmpty }
            all.entries += inVain.map { RemoteEntry(id: $0.id + 2, kind: $0.kind, text: $0.text) }
            all.revision = 3
            mac[\.chats] = [chat: all]
            mac.send(.chat(all))
            link.sleep()
            link.wake()
            await wait("back") { mac.connections == 3 && link.isFresh }
            try? await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(messages(mac).count, 2)
            XCTAssertEqual(link.isWatching(chat), isOpen)
            link.sleep()
        }
    }

    /// One that somebody went on from still stands there.
    @MainActor func testTheNextOneWaitsBesideAnOldOne() async throws {
        let mac = FakeMac(), link = known(mac, offers: [])
        await refused(mac, link)
        let on = inVain + [RemoteEntry(id: 2, kind: "user", text: "Never mind"), RemoteEntry(id: 3, kind: "agent", text: "Done.")]
        mac.send(.chat(talk(on)))
        mac.send(projects([]))
        await wait("asks") { link.outgoing.first?.problem != nil }
        link.send("Next", project: project, chat: chat)
        await wait("sent") { self.messages(mac) == ["Fix it", "Next"] }
        mac.send(.chat(talk(on + [RemoteEntry(id: 4, kind: "user", text: "Next"), RemoteEntry(id: 5, kind: "notice", text: inVain[1].text)])))
        mac.send(projects([claude]))
        await wait("waits") { link.outgoing.contains { $0.text == "Next" && $0.waits == true } }
        mac.send(projects([]))
        await wait("goes") { self.messages(mac) == ["Fix it", "Next", "Next"] }
    }

    @MainActor func testAChatIsntLookedIntoForAMessageThatWasRemoved() async throws {
        let mac = FakeMac(), link = known(mac, offers: [])
        await refused(mac, link)
        link.unwatch(chat)
        var opening = talk([])
        opening.state.status = "starting"
        mac[\.chats] = [chat: opening]
        mac.send(projects([]))
        await wait("looks") { link.isWatching(self.chat) }
        link.discard(link.outgoing[0].id)
        XCTAssertFalse(link.isWatching(chat))
    }

    /// Taken away, it doesn't come back.
    @MainActor func testARefusedMessageCanBeTakenAway() async throws {
        let mac = FakeMac(), link = known(mac, offers: [])
        await refused(mac, link)
        link.discard(link.outgoing[0].id)
        XCTAssertEqual(shown(link), [])
        link.signIn("claude", from: chat)
        let run = try XCTUnwrap(link.signIn(of: "claude")?.run)
        mac.send(.signIn(RemoteSignIn(run: run, agent: "claude", step: .done(account: nil))))
        await wait("done") { link.signIn(of: "claude") == nil }
        XCTAssertTrue(link.outgoing.isEmpty)
        XCTAssertEqual(messages(mac), ["Fix it"])
    }

    /// Nor does it come back with the app started again.
    @MainActor func testWhatWasTakenAwayStaysAwayTheNextTime() async throws {
        let mac = FakeMac(), keys = InMemoryPhoneKeys(), link = known(mac, offers: [], keys: keys)
        await refused(mac, link)
        link.discard(link.outgoing[0].id)
        XCTAssertEqual(shown(link), [])
        let kept = try JSONDecoder().decode(PhoneMac.self, from: JSONEncoder().encode(link.kept)), again = PhoneLink(kept, world: mac.world(keys))
        link.sleep()
        again.wake()
        again.watch(chat)
        await wait("chat") { again.chats[self.chat] != nil && again.isFresh }
        XCTAssertEqual(shown(again), [])
        again.signIn("claude", from: chat)
        let run = try XCTUnwrap(again.signIn(of: "claude")?.run)
        mac.send(.signIn(RemoteSignIn(run: run, agent: "claude", step: .done(account: nil))))
        await wait("done") { again.signIn(of: "claude") == nil }
        XCTAssertTrue(again.outgoing.isEmpty)
        XCTAssertEqual(messages(mac), ["Fix it"])
        again.sleep()
    }

    /// Something else was written meanwhile: both go, in their order.
    @MainActor func testWhatWasSaidInVainGoesBeforeWhatWasWrittenSince() async throws {
        let mac = FakeMac(), link = known(mac, offers: [claude])
        mac[\.chats] = [chat: talk(inVain)]
        link.wake()
        link.watch(chat)
        await wait("chat") { link.chats[self.chat] != nil && link.isFresh }
        link.signIn("claude", from: chat)
        link.send("Do this instead", project: project, chat: chat)
        let run = try XCTUnwrap(link.signIn(of: "claude")?.run)
        mac.send(.signIn(RemoteSignIn(run: run, agent: "claude", step: .done(account: nil))))
        await wait("sent") { !self.messages(mac).isEmpty && link.outgoing.isEmpty }
        XCTAssertEqual(messages(mac), ["Fix it", "Do this instead"])
    }

    @MainActor func testWhatWaitsIsKeptChangedAndSentAnyway() async throws {
        let mac = FakeMac(), link = known(mac, offers: [claude])
        link.wake()
        await wait("on") { link.isOn && link.isFresh }
        link.send("One", project: project, chat: chat)
        await wait("waits") { link.outgoing.first?.waits == true }

        // The app goes away and comes back.
        link.sleep()
        XCTAssertNil(link.outgoing.first?.problem, "nothing went wrong")
        link.wake()
        await wait("on again") { link.isOn && link.isFresh && mac.connections == 2 }
        XCTAssertEqual(link.outgoing.first?.waits, true)

        link.edit(link.outgoing[0].id)
        XCTAssertEqual(link.draft(project: project, chat: chat), "One")
        XCTAssertTrue(link.outgoing.isEmpty)
        link.send("Two", project: project, chat: chat)
        await wait("waits too") { link.outgoing.first?.waits == true }
        link.sendNow(link.outgoing[0].id)
        await wait("sent") { link.outgoing.isEmpty }
        XCTAssertEqual(messages(mac), ["Two"])

        // Somebody signs it in on the Mac.
        link.send("Three", project: project, chat: chat)
        await wait("waits as well") { link.outgoing.first?.waits == true }
        link.sleep()
        link.wake()
        await wait("back") { link.isOn && link.isFresh && mac.connections == 3 }
        mac.send(projects([]))
        await wait("goes by itself") { self.messages(mac) == ["Two", "Three"] && link.outgoing.isEmpty }
    }

    /// iOS ended the app.
    @MainActor func testWhatWaitsIsThereTheNextTime() async throws {
        let mac = FakeMac(), keys = InMemoryPhoneKeys(), file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        mac[\.keys] = [mac.setupKey.publicLine]
        mac[\.projects] = [site]
        mac[\.signIns] = [claude]
        let macs = PhoneMacs(file: file, world: mac.world(keys))
        let link = try macs.setUp(mac.link.text).get()
        await wait("added") { link.isAdded && link.isFresh }
        link.send("Fix it", project: project, chat: chat)
        await wait("waits") { link.outgoing.first?.waits == true }
        macs.sleep()

        mac[\.signIns] = []
        let again = PhoneMacs(file: file, world: mac.world(keys)), kept = again.links[0]
        XCTAssertEqual(kept.outgoing.map(\.text), ["Fix it"])
        XCTAssertNil(kept.outgoing.first?.problem)
        XCTAssertTrue(kept.undelivered.isEmpty)
        again.wake()
        await wait("sent") { kept.outgoing.isEmpty }
        XCTAssertEqual(messages(mac), ["Fix it"])
        again.sleep()
    }

    /// Whatever a Mac names, only the agents' own pages open.
    @MainActor func testAForeignPageIsRefusedAndTheSignInStopped() async throws {
        let mac = FakeMac(), link = known(mac, offers: [claude])
        link.wake()
        await wait("on") { link.isOn && link.isFresh }
        for address in ["https://claude.ai.example.com/", "http://claude.ai/", "https://user@claude.ai/", "https://github.com/login/device"] {
            link.signIn("claude")
            let run = try XCTUnwrap(link.signIn(of: "claude")?.run)
            mac.send(.signIn(RemoteSignIn(run: run, agent: "claude", step: .page(.init(address: try XCTUnwrap(URL(string: address)))))))
            await wait("refused \(address)") { if case .failed? = link.signIn(of: "claude")?.step { true } else { false } }
            await wait("stopped") { self.asks(mac).last == .stop }
        }
    }

    @MainActor func testItGoesOnAfterABreakAndEndsWhenThatMacForgotIt() async throws {
        let mac = FakeMac(), link = known(mac, offers: [claude])
        link.wake()
        await wait("on") { link.isOn && link.isFresh }
        link.signIn("claude")
        let run = try XCTUnwrap(link.signIn(of: "claude")?.run), now = RemoteSignIn(run: run, agent: "claude", step: .page(page))
        mac.send(.signIn(now))
        await wait("page") { link.signIn(of: "claude")?.page != nil }
        // The person is on the page, and the app is asleep.
        link.sleep()
        link.wake()
        await wait("back") { link.isOn && link.isFresh && mac.connections == 2 }
        mac.send(.signIn(now))
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(link.signIn(of: "claude")?.page, page)

        link.sleep()
        link.wake()
        await wait("over") { if case .failed? = link.signIn(of: "claude")?.step { true } else { false } }
        link.stopSigningIn("claude")
        XCTAssertNil(link.signIn(of: "claude"))

        // One this app has forgotten, that Mac hasn't.
        mac.send(.signIn(RemoteSignIn(run: UUID(), agent: "claude", step: .done(account: nil))))
        mac.send(.signIn(RemoteSignIn(run: UUID(), agent: "claude", step: .page(page))))
        await wait("taken up") { link.signIn(of: "claude")?.page == self.page }
    }

    @MainActor func testSendNowTakesWhatWasWrittenBeforeAlong() async {
        let mac = FakeMac(), link = known(mac, offers: [claude])
        link.wake()
        await wait("on") { link.isOn && link.isFresh }
        for text in ["One", "Two", "Three"] { link.send(text, project: project, chat: chat) }
        await wait("wait") { link.outgoing.filter { $0.waits == true }.count == 3 }
        link.sendNow(link.outgoing[1].id)
        await wait("sent") { link.outgoing.map(\.text) == ["Three"] }
        XCTAssertEqual(messages(mac), ["One", "Two"])
        XCTAssertEqual(link.outgoing.first?.waits, true)
        XCTAssertFalse(link.hasPresses)
    }

    /// That Mac names its page while the person gives up.
    @MainActor func testOneThatWasGivenUpDoesntComeBack() async throws {
        let mac = FakeMac(), link = known(mac, offers: [claude])
        link.wake()
        await wait("on") { link.isOn && link.isFresh }
        link.signIn("claude")
        let run = try XCTUnwrap(link.signIn(of: "claude")?.run)
        link.stopSigningIn("claude")
        mac.send(.signIn(RemoteSignIn(run: run, agent: "claude", step: .page(page))))
        await wait("said again") { self.asks(mac).filter { $0 == .stop }.count == 2 }
        XCTAssertNil(link.signIn(of: "claude"))
        link.signIn("claude")
        XCTAssertEqual(link.signIn(of: "claude")?.step, .starting, "a new one")
    }

    @MainActor func testAFailedOneGoesWhenItIsSignedInElsewhere() async throws {
        let mac = FakeMac(), link = known(mac, offers: [claude])
        link.wake()
        await wait("on") { link.isOn && link.isFresh }
        link.signIn("claude")
        let run = try XCTUnwrap(link.signIn(of: "claude")?.run)
        mac.send(.signIn(RemoteSignIn(run: run, agent: "claude", step: .failed("Claude Code is being signed in on that Mac."))))
        mac.send(projects([claude]))
        await wait("failed") { link.signIn(of: "claude")?.step.isOver == true }
        XCTAssertEqual(link.signInsShown, ["claude"])
        mac.send(projects([]))
        await wait("gone") { link.signInsShown.isEmpty }
    }

    /// The person leaves as soon as they read "Signed in".
    @MainActor func testWhatWasSaidInVainIsSaidWhenTheAppIsBack() async throws {
        let mac = FakeMac(), link = known(mac, offers: [claude])
        mac[\.chats] = [chat: talk(inVain)]
        link.wake()
        link.watch(chat)
        await wait("chat") { link.chats[self.chat] != nil && link.isFresh }
        link.signIn("claude", from: chat)
        let run = try XCTUnwrap(link.signIn(of: "claude")?.run)
        mac.send(.signIn(RemoteSignIn(run: run, agent: "claude", step: .done(account: nil))))
        await wait("done") { link.saysDone("claude") }
        link.sleep()
        try? await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(messages(mac), [])
        mac[\.signIns] = []
        link.wake()
        await wait("said again") { self.messages(mac) == ["Fix it"] }
        XCTAssertNil(link.signIn(of: "claude"))
    }

    @MainActor func testWhoCantBeSignedInFromHere() async {
        let mac = FakeMac(), link = known(mac, offers: nil)
        link.wake()
        await wait("on") { link.isOn && link.isFresh }
        XCTAssertFalse(link.signsIn)
        link.signIn("claude")
        XCTAssertNil(link.signIn(of: "claude"), "an older Aere")
        mac.send(projects([RemoteSignInOffer(agent: "claude", name: "Claude Code", endsAt: Date() + 86_400)]))
        await wait("ends soon") { link.signInOffer("claude") != nil }
        XCTAssertFalse(link.needsSignIn("claude"), "it still works")
        link.signIn("codex")
        XCTAssertNil(link.signIn(of: "codex"), "it is signed in")
        mac[\.refusal] = "That was tried many times just now. Wait a few minutes."
        link.signIn("claude")
        await wait("no") { link.signIn(of: "claude")?.step == .failed("That was tried many times just now. Wait a few minutes.") }
    }

    @MainActor func testThePretendMacSignsIn() async throws {
        let macs = PhoneDemo.macs(signedOut: [claude, RemoteSignInOffer(agent: "opencode", name: "OpenCode")]), link = macs.links[0]
        macs.wake()
        await wait("on") { link.isOn && link.isFresh }
        link.signIn("claude")
        await wait("page") { link.signIn(of: "claude")?.page != nil }
        link.give(code: "wrong", for: "claude")
        await wait("said") { link.signIn(of: "claude")?.page?.said != nil }
        link.give(code: "right", for: "claude")
        await wait("in") { link.signInOffer("claude") == nil && link.signIn(of: "claude") == nil }
        link.signIn("opencode")
        await wait("which") { if case .choose? = link.signIn(of: "opencode")?.step { true } else { false } }
        link.pick(.init(id: "openai", name: "OpenAI"), for: "opencode")
        await wait("code") { link.signIn(of: "opencode")?.page?.code != nil }
        XCTAssertEqual(link.signIn(of: "opencode")?.account, "OpenAI")
        link.stopSigningIn("opencode")
        macs.sleep()
    }

    /// Another agent was picked for a project's chat and has to be signed in first. The chat's own is picked again: nothing goes to the other one.
    @MainActor func testTheChatsOwnAgentIsPickedAgain() async throws {
        let codex = RemoteSignInOffer(agent: "codex", name: "Codex"), mac = FakeMac(), link = known(mac, offers: [codex]), next = RemoteNextAgent(agent: "codex", picks: [:])
        mac[\.agents] = [RemoteAgent(kind: "claude", name: "Claude Code")]
        mac[\.switchesProjectAgents] = true
        link.wake()
        link.watch(chat)
        await wait("chat") { link.chats[self.chat] != nil && link.isFresh && link.needsSignIn("codex") }
        link.send("Go on", project: project, chat: chat, next: next)
        link.send("And the header", project: project, chat: chat)
        await wait("both wait") { link.outgoing.count == 2 && link.outgoing.allSatisfy { $0.waits == true && $0.next == next } }
        XCTAssertEqual(link.nextAgent(in: chat), next)
        link.takeBackWaiting(in: chat, forAnother: true)
        XCTAssertNil(link.nextAgent(in: chat))
        XCTAssertEqual(link.draft(project: project, chat: chat), "Go on\n\nAnd the header")
        XCTAssertEqual(messages(mac), [])
        link.send("Go on", project: project, chat: chat)
        await wait("to its own") { self.messages(mac) == ["Go on"] }
        XCTAssertTrue(mac.requests.allSatisfy { if case .send(_, _, _, _, _, let to, _, _) = $0 { to == nil } else { true } })
        link.sleep()
    }

    /// Another agent took over below: what the first one refused was still said in vain, but it is nothing that waits for the new one.
    func testWhatWasRefusedStaysInVainWhereAnotherAgentTookOver() {
        var note = RemoteEntry(id: 3, kind: "user", text: "Picking up from \"Site\" (Claude Code).")
        note.from = "your chat with Claude Code"
        let refused = [RemoteEntry(id: 1, kind: "user", text: "Fix it"), RemoteEntry(id: 2, kind: "notice", text: "Claude Code isn't signed in. Sign in from Settings > AI Agents.")]
        XCTAssertEqual(PhoneText.lastInVain(refused).map(\.id), [1])
        XCTAssertEqual(PhoneText.inVain(refused + [note]).map(\.id), [1])
        XCTAssertEqual(PhoneText.lastInVain(refused + [note]).map(\.id), [])
    }
}

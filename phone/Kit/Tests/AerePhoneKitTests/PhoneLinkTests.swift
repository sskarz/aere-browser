import AereAgentKit
import AereAlertKit
@testable import AerePhoneKit
import Foundation
import XCTest

final class PhoneLinkTests: XCTestCase {
    @MainActor private func wait(_ what: String, _ isSo: () -> Bool, line: UInt = #line) async {
        let end = Date().addingTimeInterval(5)
        while !isSo() {
            guard Date() < end else { return XCTFail("never: \(what)", line: line) }
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    private let chat = UUID(), project = UUID()
    private func thread(_ group: String = "working") -> RemoteThread { RemoteThread(id: chat, label: "t4", title: "New grid", agent: "claude", agentName: "Claude Code", group: group) }
    private func site(_ group: String = "working", icon: String? = "F") -> RemoteProject { RemoteProject(id: project, name: "Site", icon: icon, threads: [thread(group)]) }
    private func talk(_ count: Int) -> RemoteChat {
        RemoteChat(id: chat, project: project, revision: 1, state: RemoteChatState(title: "New grid", agent: "claude", agentName: "Claude Code"),
                   entries: (0..<count).map { RemoteEntry(id: $0, kind: "agent", text: "\($0)") })
    }

    /// A Mac this phone was let in by, and the phone's side of it.
    @MainActor private func known(_ mac: FakeMac, keys: InMemoryPhoneKeys = InMemoryPhoneKeys(), second: Double? = nil) -> PhoneLink {
        let me = RemoteIdentity(), key = RemoteSSHKey(), kept = PhoneMac(mac.link)
        _ = keys.save(me.secret, as: "identity")
        _ = keys.save(key.secret, as: kept.keyName)
        mac[\.keys] = [key.publicLine]
        mac[\.allowed] = [me.id]
        mac[\.projects] = [site()]
        mac[\.chats] = [chat: talk(100)]
        return PhoneLink(kept, world: second.map { mac.world(keys, second: $0) } ?? mac.world(keys))
    }

    // MARK: Setting up

    @MainActor func testACodeGetsThePhoneInWithAKeyOfItsOwn() async throws {
        let mac = FakeMac(), keys = InMemoryPhoneKeys(), file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "/macs.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        mac[\.keys] = [mac.setupKey.publicLine]
        mac[\.projects] = [site()]
        mac[\.answer] = nil
        let macs = PhoneMacs(file: file, world: mac.world(keys))
        let link = try macs.setUp("Here it is:\n" + mac.link.text).get()
        await wait("digits") { if case .waiting = link.state { true } else { false } }
        XCTAssertEqual(link.state, .waiting(code: mac.code!), "both show the same")
        XCTAssertTrue(macs.links.isEmpty, "not one of the person's Macs before it said yes")

        mac[\.answer] = true
        mac.drop()
        await wait("trouble") { link.troubleText != nil }
        link.wake()
        await wait("added") { link.isAdded && link.isFresh }
        XCTAssertEqual(macs.links.map(\.id), [link.id])
        XCTAssertEqual(link.name, "Mac mini")
        XCTAssertFalse(mac[\.keys].contains(mac.setupKey.publicLine))
        XCTAssertFalse(link.hasPresses)
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(text.contains(mac.setupKey.secret.base64EncodedString()), "no key in the file")

        // The app starts again: it gets in with the key of its own.
        macs.sleep()
        let again = PhoneMacs(file: file, world: mac.world(keys))
        XCTAssertEqual(again.links.first?.projects.map(\.name), ["Site"], "what it said last, before it is reached")
        XCTAssertTrue(again.needs.isEmpty)
        again.wake()
        await wait("on") { again.links.first?.isOn == true }

        // Set up once more: one entry, and the old key is gone.
        let old = again.links[0].mac.keyName, page = again.links[0].id
        mac[\.keys].insert(mac.setupKey.publicLine)
        let second = try again.setUp(mac.link.text).get()
        await wait("added again") { second.isAdded }
        XCTAssertEqual(again.links.map(\.id), [second.id])
        XCTAssertEqual(second.id, page, "an open page still finds its Mac")
        XCTAssertEqual(keys.secret(old), .success(nil))

        // The code was used, so its key isn't there any more.
        let third = try again.setUp(mac.link.text).get()
        await wait("refused") { third.trouble == .keyRefused }
        XCTAssertEqual(third.troubleText?.title, "That code doesn\u{2019}t work any more")
        XCTAssertEqual(third.troubleText?.help, .setUp)
        XCTAssertEqual(again.links.map(\.id), [second.id], "the Mac that is there stays")
        XCTAssertEqual(PhoneTroubleText(.keyRefused, name: "Mac mini").title, "Mac mini doesn\u{2019}t let this iPhone in")
        third.sleep()
        again.remove(second)
        XCTAssertTrue(again.links.isEmpty)
        XCTAssertEqual(keys.secret(second.mac.keyName), .success(nil))
    }

    /// The app leaves and comes back while the person is at the Mac.
    @MainActor func testSettingUpGoesOnWhenTheAppComesBack() async throws {
        let mac = FakeMac()
        mac[\.keys] = [mac.setupKey.publicLine]
        mac[\.answer] = nil
        let macs = PhoneMacs(file: nil, world: mac.world())
        macs.wake()
        let link = try macs.setUp(mac.link.text).get()
        await wait("digits") { if case .waiting = link.state { true } else { false } }
        macs.sleep()
        XCTAssertEqual(link.state, .off)
        macs.wake()
        await wait("digits again") { if case .waiting = link.state { true } else { false } }
        XCTAssertEqual(mac.connections, 2)
    }

    @MainActor func testOneMacThatCantBeReadLeavesTheOthers() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        let good = PhoneMac(name: "Mac mini", host: "h", route: RemoteOwnKeyRoute(user: "me", addresses: ["10.0.0.1"], hostKey: "k"))
        let kept = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode([good])) as? [Any])
        let written = try JSONSerialization.data(withJSONObject: kept + [["name": "From a later version"]])
        try written.write(to: file)
        let macs = PhoneMacs(file: file, world: FakeMac().world())
        XCTAssertEqual(macs.links.map(\.name), ["Mac mini"])
        macs.sleep()
        XCTAssertEqual(try Data(contentsOf: file), written, "what it can't read isn't written over")
    }

    @MainActor func testTheMacTookTheKeyButItsAnswerGotLost() async throws {
        let mac = FakeMac()
        mac[\.keys] = [mac.setupKey.publicLine]
        mac[\.isMute] = true
        let macs = PhoneMacs(file: nil, world: mac.world())
        let link = try macs.setUp(mac.link.text).get()
        await wait("asked") { mac.requests.contains { if case .register = $0 { true } else { false } } }
        XCTAssertFalse(link.isAdded)
        mac[\.isMute] = false
        mac.drop()
        await wait("added") { link.isAdded && link.isOn }
        XCTAssertEqual(mac.acted.count, 1)
        XCTAssertEqual(macs.links.count, 1)
    }

    @MainActor func testNoAndABadCode() async throws {
        let mac = FakeMac()
        mac[\.keys] = [mac.setupKey.publicLine]
        mac[\.answer] = false
        let macs = PhoneMacs(file: nil, world: mac.world())
        let link = try macs.setUp(mac.link.text).get()
        await wait("no") { link.state == .trouble(.denied) }
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(mac.connections, 1, "no second try by itself: the person has a button")
        XCTAssertTrue(macs.links.isEmpty)
        guard case .failure(.unreadable) = macs.setUp("https://example.com") else { return XCTFail() }
    }

    // MARK: Connected

    @MainActor func testWhatNeedsThePersonAndPicturesThatComeOnce() async {
        let mac = FakeMac(), link = known(mac)
        link.wake()
        await wait("projects") { link.isFresh }
        XCTAssertTrue(link.needs.isEmpty)
        mac.send(.projects(RemoteProjects([site("needsYou", icon: nil)])))
        await wait("a need") { !link.needs.isEmpty }
        XCTAssertEqual(link.needs.first?.thread.label, "t4")
        XCTAssertEqual(link.project(project)?.icon, "F")
        mac.drop()
        await wait("gone") { !link.isFresh }
        XCTAssertTrue(link.needs.isEmpty, "what it asked may be answered by now")
        XCTAssertEqual(link.projects.count, 1)
    }

    @MainActor func testOnlyTheEndOfAChatAndMoreOnRequest() async {
        let mac = FakeMac(), link = known(mac)
        link.wake()
        link.watch(chat)
        await wait("chat") { link.chats[chat] != nil }
        XCTAssertEqual(link.chats[chat]?.entries.count, 40)
        XCTAssertEqual(link.chats[chat]?.hidden, 60)
        link.showMore(chat)
        await wait("more") { link.chats[chat]?.entries.count == 100 }
        // A change that doesn't fit: all of it again.
        var change = RemoteChatChange(chat: chat, revision: 9)
        change.grew = "x"
        let before = mac.requests.count
        mac.send(.changed(change))
        await wait("asked again") { mac.requests.count > before }
        XCTAssertEqual(mac.requests.last, .watch(chat: chat, have: nil, most: 120))
        // A line went missing.
        mac.skipANumber()
        mac.send(.pong)
        await wait("asked for all") { mac.requests.count > before + 1 }
        link.unwatch(chat)
        await wait("unwatched") { mac.requests.last == .unwatch(chat: chat) }
        XCTAssertNil(link.chats[chat])
        link.watch(UUID())
        await wait("gone") { link.gone.count == 1 }
    }

    @MainActor func testAPressIsDoneOnceThoughTheAnswerGotLost() async {
        let mac = FakeMac(), link = known(mac), chat = chat
        link.wake()
        await wait("on") { link.isFresh }
        mac[\.isMute] = true
        async let problem = link.press { .answer(id: $0, chat: chat, request: "perm-1", option: "once", words: nil) }
        await wait("arrived") { mac.acted.count == 1 }
        XCTAssertTrue(link.hasPresses)
        mac[\.isMute] = false
        mac.drop()
        let said = await problem
        XCTAssertNil(said)
        XCTAssertEqual(mac.acted.count, 1)
        XCTAssertEqual(mac.requests.filter { $0.pressID != nil }.count, 2, "sent twice with the same id")
    }

    @MainActor func testAMessageWaitsForTheLineAndSaysWhenItCantGo() async {
        let mac = FakeMac(), link = known(mac)
        link.wake()
        link.send("  Fix the login test\n", project: project, chat: nil)
        XCTAssertEqual(link.outgoing(project: project, chat: nil).map(\.text), ["Fix the login test"])
        await wait("arrived") { link.outgoing.isEmpty }
        XCTAssertEqual(mac.acted.count, 1)

        link.sleep()
        link.send("And this", project: project, chat: chat)
        XCTAssertEqual(link.outgoing.first?.problem, "It wasn’t sent: Mac mini can’t be reached now.")
        link.wake()
        link.sendAgain(link.outgoing[0].id)
        await wait("arrived too") { link.outgoing.isEmpty }
        XCTAssertEqual(mac.acted.count, 2)

        mac[\.isMute] = true
        await wait("on") { link.isOn }
        link.send("Third", project: project, chat: chat)
        await wait("there") { mac.acted.count == 3 }
        link.sleep()
        XCTAssertTrue(link.outgoing.first?.problem?.contains("may not have arrived") == true, "it was sent, so it may be there")
        link.send(String(repeating: "a", count: 100_001), project: project, chat: chat)
        XCTAssertEqual(link.outgoing.last?.problem, "It’s too long for one message.")
        XCTAssertEqual(link.outgoing.map(\.isTooLong), [false, true])

        // Back in the box, before what is written there meanwhile.
        link.setDraft("Meanwhile", project: project, chat: chat)
        link.edit(link.outgoing[0].id)
        XCTAssertEqual(link.outgoing.map(\.isTooLong), [true])
        XCTAssertEqual(link.draft(project: project, chat: chat), "Third\n\nMeanwhile")
    }

    /// It says which question was on this screen when it was written: one that comes up while it waits isn't what it answers.
    @MainActor func testAMessageSaysWhatWasAsked() async {
        let mac = FakeMac(), link = known(mac)
        func asked() -> [String?] { mac.requests.compactMap { if case .send(_, _, _, _, _, _, let asked, _) = $0 { .some(asked) } else { nil } } }
        link.wake()
        link.watch(chat)
        await wait("open") { link.chats[self.chat] != nil }
        link.sleep()
        link.send("Yes", project: project, chat: chat)
        var chat = talk(1)
        (chat.revision, chat.state.ask) = (2, question("q1"))
        mac[\.chats] = [self.chat: chat]
        link.wake()
        await wait("asks") { link.chats[self.chat]?.state.ask?.id == "q1" }
        link.sendAgain(link.outgoing[0].id)
        await wait("arrived") { link.outgoing.isEmpty }
        link.send("The second one", project: project, chat: self.chat)
        await wait("arrived too") { link.outgoing.isEmpty }
        // Left and opened again without a line: the question is still on screen.
        link.sleep()
        link.unwatch(self.chat)
        link.watch(self.chat)
        link.send("The third", project: project, chat: self.chat)
        link.wake()
        link.sendAgain(link.outgoing[0].id)
        await wait("arrived as well") { link.outgoing.isEmpty }
        XCTAssertEqual(asked(), ["", "q1", "q1"])
    }

    /// After two minutes, also where the next try to connect is most of a minute away then.
    @MainActor func testAMessageIsGivenUpOnTimeBetweenTwoTries() async {
        let mac = FakeMac(), link = known(mac), second = 0.02
        mac[\.reachable] = false
        link.wake()
        await wait("the third try is over") { mac.connections == 3 && link.trouble != nil }
        try? await Task.sleep(for: .seconds(2 * second))
        let start = Date()
        link.send("Fix the login test", project: project, chat: chat)
        XCTAssertNil(link.outgoing.first?.problem)
        await wait("given up") { link.outgoing.first?.problem != nil }
        let took = Date().timeIntervalSince(start) / second
        XCTAssertGreaterThan(took, 115)
        XCTAssertLessThan(took, 150, "it waited for the next try")
        link.sleep()
    }

    /// iOS ends the app when it likes: what was written, and what didn't arrive, is there the next time. Also after setting the Mac up again.
    @MainActor func testWhatWasWrittenIsKept() async throws {
        let mac = FakeMac(), keys = InMemoryPhoneKeys(), file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json"), lead = UUID()
        defer { try? FileManager.default.removeItem(at: file) }
        mac[\.keys] = [mac.setupKey.publicLine]
        mac[\.projects] = [site()]
        let macs = PhoneMacs(file: file, world: mac.world(keys))
        let link = try macs.setUp(mac.link.text).get()
        await wait("added") { link.isAdded && link.isFresh }
        link.setDraft("Half a", project: project, chat: chat)
        link.setDraft("For the coordinator", project: project, chat: nil)
        link.setAnswer(.init(picked: [], words: "secret"), to: question("q1"), in: chat)
        mac[\.isMute] = true
        link.send("Lost?", project: project, chat: chat)
        macs.sleep()
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("secret"), "an answer isn't kept in the file")

        let again = PhoneMacs(file: file, world: mac.world(keys)), kept = again.links[0]
        XCTAssertEqual(kept.draft(project: project, chat: chat), "Half a")
        XCTAssertEqual(kept.outgoing(project: project, chat: chat).map(\.text), ["Lost?"])
        XCTAssertNotNil(kept.undelivered.first?.problem)
        // The project has a coordinator now: its box still has the words.
        mac[\.isMute] = false
        var with = site()
        with.coordinator = RemoteThread(id: lead, title: "Site", agent: "claude", agentName: "Claude Code")
        mac[\.projects] = [with]
        again.wake()
        await wait("coordinator") { kept.project(self.project)?.coordinator != nil }
        XCTAssertEqual(kept.draft(project: project, chat: lead), "For the coordinator")

        mac[\.keys].insert(mac.setupKey.publicLine)
        let second = try again.setUp(mac.link.text).get()
        await wait("added again") { second.isAdded && second.isFresh }
        XCTAssertEqual(second.draft(project: project, chat: chat), "Half a")
        XCTAssertEqual(second.undelivered.map(\.text), ["Lost?"])
        second.setDraft("", project: project, chat: chat)
        second.discard(second.outgoing[0].id)
        again.sleep()
        let last = PhoneMacs(file: file, world: mac.world(keys)).links[0]
        XCTAssertEqual(last.draft(project: project, chat: chat), "")
        XCTAssertTrue(last.outgoing.isEmpty)
    }

    /// A message stays on screen until its chat shows it. The first one to a project belongs to the coordinator it got.
    @MainActor func testAMessageDoesntGoAndComeBack() async {
        let mac = FakeMac(), link = known(mac), lead = UUID()
        link.wake()
        link.watch(chat)
        await wait("chat") { link.chats[self.chat] != nil }
        link.send("Do it", project: project, chat: chat)
        await wait("it has it") { link.outgoing.first?.isThere == true }
        var now = talk(100)
        now.entries.append(RemoteEntry(id: 100, kind: "user", text: "Do it"))
        mac.send(.chat(now))
        await wait("shown once") { link.outgoing.isEmpty && link.chats[self.chat]?.entries.last?.text == "Do it" }

        link.send(String(repeating: "a", count: 100_001), project: project, chat: nil)
        var with = site()
        with.coordinator = RemoteThread(id: lead, title: "Site", agent: "claude", agentName: "Claude Code")
        mac.send(.projects(RemoteProjects([with])))
        await wait("coordinator") { link.project(self.project)?.coordinator != nil }
        XCTAssertEqual(link.outgoing(project: project, chat: lead).count, 1)
        XCTAssertTrue(link.outgoing(project: project, chat: chat).isEmpty)
    }

    private func question(_ id: String, form: String? = nil, _ index: Int = 0) -> RemoteAsk {
        var question = AgentChatQuestion(text: "Which?", options: [])
        question.position = (index, 3)
        return RemoteAsk(id: id, tool: RemoteTool(id: "q", title: "Q", kind: "other", status: "pending"), options: [], question: question, form: form)
    }

    /// An answer that is being written belongs to its question, and goes with it. Those of a form stay while the person goes back and on.
    @MainActor func testAnAnswerIsKeptForItsQuestion() async {
        let mac = FakeMac(), link = known(mac)
        func ask(_ ask: RemoteAsk?) -> RemoteChat {
            var chat = talk(1)
            chat.state.ask = ask
            return chat
        }
        func ids(_ id: String?) -> Bool { link.chats[self.chat]?.state.ask?.id == id }
        let first = question("q1")
        mac[\.chats] = [chat: ask(first)]
        link.wake()
        link.watch(chat)
        await wait("asks") { ids("q1") }
        link.setAnswer(.init(picked: [1], words: "or this"), to: first, in: chat)
        XCTAssertNil(link.answer(to: question("q2"), in: chat))
        link.unwatch(chat)
        link.watch(chat)
        await wait("asks again") { link.chats[self.chat] != nil }
        XCTAssertEqual(link.answer(to: first, in: chat)?.words, "or this")

        // Another question. This one is the second of a form; back to its first, and on again under a new id.
        mac.send(.chat(ask(question("a", form: "f", 1))))
        await wait("another") { ids("a") }
        link.setAnswer(.init(picked: [2], words: ""), to: question("a", form: "f", 1), in: chat)
        mac.send(.chat(ask(nil)))
        await wait("none for a moment") { ids(nil) }
        mac.send(.chat(ask(question("b", form: "f", 0))))
        await wait("back") { ids("b") }
        XCTAssertNil(link.answer(to: question("b", form: "f", 0), in: chat))
        XCTAssertEqual(link.answer(to: question("c", form: "f", 1), in: chat)?.picked, [2])

        // Given: what the Mac says counts now. And one that must not be seen again is never kept.
        link.setAnswer(nil, to: question("c", form: "f", 1), in: chat)
        XCTAssertNil(link.answer(to: question("c", form: "f", 1), in: chat))
        var secret = question("s")
        secret.question?.isSecret = true
        link.setAnswer(.init(picked: [], words: "token"), to: secret, in: chat)
        XCTAssertNil(link.answer(to: secret, in: chat))
    }

    // MARK: The line

    @MainActor func testItLearnsWhereTheMacIsNow() async {
        let mac = FakeMac(), link = known(mac)
        link.wake()
        await wait("on") { link.isFresh }
        XCTAssertEqual(link.mac.route?.addresses, ["mini.local"])
        func say(_ addresses: [String]?) { mac.send(.projects(RemoteProjects([site()], addresses: addresses))) }
        say(["mini.local", "10.0.0.7", "mini.tail1.ts.net", "-oProxyCommand=x"])
        await wait("Tailscale too") { link.mac.route?.addresses == ["mini.local", "10.0.0.7", "mini.tail1.ts.net"] }
        // Tailscale is off there for a moment, and the network is another one.
        say(["mini.local", "10.0.0.9"])
        await wait("both") { link.mac.route?.addresses == ["mini.local", "10.0.0.9", "mini.tail1.ts.net"] }
        say([])
        say(nil)
        mac.send(.gone(chat: chat))
        link.watch(chat)
        await wait("heard") { link.chats[self.chat] != nil }
        XCTAssertEqual(link.mac.route?.addresses.count, 3)
    }

    @MainActor func testItSaysWhyTheMacCantBeReached() async {
        let mac = FakeMac(), link = known(mac)
        link.wake()
        await wait("on") { link.isFresh }
        mac[\.reachable] = false
        mac.drop(.localNetworkOff)
        await wait("not allowed") { link.troubleText?.help == .settings }
        await wait("only away") { link.troubleText?.title == "Can’t reach Mac mini" && link.troubleText?.help == .tryAgain }
        mac.drop(.maybeRefused)
        link.isOffline = true
        XCTAssertEqual(link.troubleText?.title, "Your iPhone is offline")
        XCTAssertTrue(PhoneTroubleText(.unreachable, name: "m", hint: .maybeLoginOff).detail.contains("Remote Login"))
    }

    /// The line broke before the earlier entries came: they are asked for again, not only what is new.
    @MainActor func testEarlierEntriesComeAfterABreak() async {
        let mac = FakeMac(), link = known(mac)
        link.wake()
        link.watch(chat)
        await wait("the end of it") { link.chats[self.chat]?.entries.count == PhoneLink.firstEntries }
        let all = mac[\.chats]
        mac[\.chats] = [:]
        link.showMore(chat)
        XCTAssertTrue(link.isFetching(chat))
        mac[\.chats] = all
        mac.drop()
        await wait("more") { (link.chats[self.chat]?.entries.count ?? 0) > PhoneLink.firstEntries }
        XCTAssertFalse(link.isFetching(chat))
        guard case .watch(_, nil, _)? = mac.requests.last(where: { if case .watch = $0 { true } else { false } }) else { return XCTFail("asked for changes only") }
    }

    /// What waits for the person stays on screen for the moment it takes to connect again.
    @MainActor func testNeedsStayWhileItConnectsAgain() async {
        let mac = FakeMac(), link = known(mac)
        mac[\.projects] = [site("needsYou")]
        link.wake()
        await wait("needs") { link.needs.count == 1 }
        XCTAssertFalse(link.needs[0].isQuestion)
        link.sleep()
        XCTAssertEqual(link.needs.count, 1)
        mac[\.reachable] = false
        link.wake()
        await wait("trouble") { link.trouble != nil }
        XCTAssertTrue(link.needs.isEmpty)
        link.sleep()
    }

    @MainActor func testItComesBackByItselfButNotWhenItWasRemoved() async {
        let mac = FakeMac(), link = known(mac)
        mac[\.reachable] = false
        link.wake()
        await wait("tried a few times") { mac.connections >= 3 }
        XCTAssertEqual(link.troubleText?.title, "Can’t reach Mac mini")
        mac[\.reachable] = true
        await wait("on") { link.isFresh }

        // Dead without a word: noticed by asking.
        mac[\.isMute] = true
        let before = mac.connections
        link.check()
        await wait("made again") { mac.connections > before && link.isFresh }

        mac[\.isMute] = false
        mac.send(.ended(.removed))
        await wait("removed") { link.state == .trouble(.removed) }
        XCTAssertEqual(link.troubleText?.help, .setUp)
        let count = mac.connections
        link.check()
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(mac.connections, count)
    }

    @MainActor func testAsleepItDoesNothing() async {
        let mac = FakeMac(), link = known(mac)
        link.wake()
        await wait("on") { link.isFresh }
        link.sleep()
        XCTAssertEqual(link.state, .off)
        XCTAssertNotNil(link.mac.seen)
        link.check()
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(mac.connections, 1)
    }

    @MainActor func testAnotherMacAndALockedKeychain() async {
        let mac = FakeMac(), other = FakeMac(), keys = InMemoryPhoneKeys(), key = RemoteSSHKey()
        var kept = PhoneMac(mac.link)
        kept.host = other.identity.id
        _ = keys.save(key.secret, as: kept.keyName)
        mac[\.keys] = [key.publicLine]
        let link = PhoneLink(kept, world: mac.world(keys))
        link.wake()
        await wait("not that one") { link.state == .trouble(.otherMachine(name: "Mac mini")) }
        XCTAssertTrue(mac.requests.isEmpty)
        keys.fails = true
        link.wake()
        await wait("locked") { if case .trouble(.other(let why?)) = link.state { why.contains("keychain") } else { false } }
        keys.fails = false
        keys.remove(kept.keyName)
        link.wake()
        await wait("no key") { link.state == .trouble(.keyRefused) }
    }

    // MARK: Chats outside projects

    private func plain(_ title: String, _ group: String = "idle", id: UUID = UUID()) -> RemoteThread { RemoteThread(id: id, title: title, agent: "claude", agentName: "Claude Code", group: group) }

    /// They are kept like projects, and only what changed is said again.
    @MainActor func testChatsOutsideProjects() async throws {
        let mac = FakeMac(), link = known(mac), trip = plain("Trip"), taxes = plain("Taxes")
        mac[\.plain] = [trip, taxes]
        XCTAssertNil(link.plainChats, "not said yet")
        link.wake()
        await wait("chats") { link.plainChats?.map(\.title) == ["Trip", "Taxes"] }
        XCTAssertEqual(link.thread(taxes.id)?.title, "Taxes")
        XCTAssertTrue(link.needs.isEmpty)

        var asks = taxes
        (asks.group, asks.line) = ("needsYou", "Asks: rm receipts")
        var news = RemoteProjects([site()], chats: [trip, asks])
        news.leaveOutChats(known: [trip, taxes])
        XCTAssertNil(news.chats)
        XCTAssertEqual(news.changedChats, [asks])
        mac.send(.projects(news))
        await wait("asks") { link.needs.map(\.id) == [taxes.id] }
        XCTAssertNil(link.needs[0].project)
        XCTAssertEqual(link.needs[0].projectID, RemoteWire.noProject)
        XCTAssertEqual(link.plainChats, [trip, asks])

        news = RemoteProjects([site()], chats: [trip, asks])
        news.leaveOutChats(known: [trip, asks])
        XCTAssertNil(news.changedChats)
        mac.send(.projects(news))
        news = RemoteProjects([site()], chats: [asks])
        news.leaveOutChats(known: [trip, asks])
        XCTAssertEqual(news.chats, [asks], "one went: the whole list")
        mac.send(.projects(news))
        await wait("one less") { link.plainChats == [asks] }

        link.sleep()
        let kept = try JSONDecoder().decode(PhoneMac.self, from: JSONEncoder().encode(link.kept))
        XCTAssertEqual(PhoneLink(kept, world: mac.world()).plainChats?.map(\.id), [taxes.id], "there while the Mac is away")
    }

    /// An Aere from before that: the app can tell it from a Mac without chats.
    @MainActor func testAnOlderMacSaysNoChats() async {
        let mac = FakeMac(), link = known(mac)
        link.wake()
        await wait("projects") { link.isFresh }
        XCTAssertNil(link.plainChats)
        XCTAssertNil(link.agents)
    }

    /// It is in the list at once under the id it keeps, also when its page is opened before that Mac has it.
    @MainActor func testANewChatIsThereAtOnce() async {
        let mac = FakeMac(), link = known(mac), old = plain("Trip")
        mac[\.plain] = [old]
        mac[\.agents] = [RemoteAgent(kind: "codex", name: "Codex")]
        link.wake()
        await wait("agents") { link.agents?.count == 1 }
        mac[\.isMute] = true
        let id = link.startChat(agent: "codex", text: " Water the ferns\nevery day ")
        link.watch(id)
        XCTAssertEqual(link.plainChats?.map(\.id), [id, old.id])
        XCTAssertEqual(link.thread(id)?.agentName, "Codex")
        XCTAssertEqual(link.thread(id)?.group, "working")
        await wait("asked") { mac.requests.contains { if case .newChat(_, id, nil, "codex", "Water the ferns\nevery day", nil, _, _) = $0 { true } else { false } } }
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertFalse(link.gone.contains(id), "it is only on its way")

        mac.send(.projects(RemoteProjects([site()], chats: [plain("Water the ferns", "working", id: id), old])))
        await wait("listed once") { link.plainChats?.map(\.title) == ["Water the ferns", "Trip"] }
    }

    /// It didn't start: its message can be sent again or changed, and still starts that chat.
    @MainActor func testANewChatThatDidntStart() async {
        let mac = FakeMac(), link = known(mac)
        mac[\.plain] = []
        link.wake()
        await wait("on") { link.isFresh }
        func starts() -> [String] { mac.requests.compactMap { if case .newChat(_, _, _, _, let text, _, _, _) = $0 { text } else { nil } } }
        mac[\.refusal] = "No agent is ready on that Mac."
        let id = link.startChat(agent: nil, text: "Hello", folder: "~/code/fern")
        await wait("refused") { link.undelivered.first?.problem == "No agent is ready on that Mac." }
        XCTAssertEqual(link.start(of: id)?.folder, "~/code/fern")
        XCTAssertEqual(link.plainChats?.map(\.line), ["Not sent"])
        mac[\.refusal] = "Still none."
        link.sendAgain(link.undelivered[0].id)
        await wait("refused again") { link.undelivered.first?.problem == "Still none." }
        link.edit(link.undelivered[0].id)
        XCTAssertEqual(link.draft(project: RemoteWire.noProject, chat: id), "Hello")
        XCTAssertEqual(link.start(of: id)?.folder, "~/code/fern", "also while its message is being changed")
        link.send("Hello there", project: RemoteWire.noProject, chat: id)
        await wait("it has it") { starts() == ["Hello", "Hello", "Hello there"] }
        link.send("And more", project: RemoteWire.noProject, chat: id)
        await wait("a message like any other") { mac.requests.contains { if case .send(_, RemoteWire.noProject, id, "And more", _, _, _, _) = $0 { true } else { false } } }
        XCTAssertEqual(starts().count, 3)
    }

    /// The line drops before the Mac's answer. The chat in its list says that the message arrived: it isn't sent twice, and one that
    /// was changed meanwhile isn't lost.
    @MainActor func testAChatThatStartedThoughTheAnswerGotLost() async throws {
        let mac = FakeMac(), keys = InMemoryPhoneKeys(), link = known(mac, keys: keys)
        mac[\.plain] = []
        link.wake()
        await wait("on") { link.isFresh }
        mac[\.isMute] = true
        let one = link.startChat(agent: "claude", text: "One"), two = link.startChat(agent: "claude", text: "Two")
        await wait("asked") { mac.requests.filter { if case .newChat = $0 { true } else { false } }.count == 2 }
        link.sleep()
        XCTAssertEqual(link.undelivered.map(\.text), ["One", "Two"], "nobody knows yet")
        link.edit(link.undelivered[1].id)
        XCTAssertEqual(link.plainChats?.map(\.id), [one, two], "both still have a row")

        // The app is ended and opened again.
        let kept = try JSONDecoder().decode(PhoneMac.self, from: JSONEncoder().encode(link.kept))
        let again = PhoneLink(kept, world: mac.world(keys))
        XCTAssertEqual(again.plainChats?.map(\.line), ["Not sent", "Not sent"])
        XCTAssertEqual(again.draft(project: RemoteWire.noProject, chat: two), "Two")
        mac[\.isMute] = false
        mac[\.plain] = [plain("Two", id: two), plain("One", id: one)]
        again.wake()
        await wait("they are there") { again.isFresh && again.undelivered.isEmpty }
        XCTAssertEqual(again.plainChats?.map(\.title), ["Two", "One"])
        again.send("Two, but better", project: RemoteWire.noProject, chat: two)
        await wait("a message like any other") { mac.requests.contains { if case .send(_, RemoteWire.noProject, two, "Two, but better", _, _, _, _) = $0 { true } else { false } } }
        XCTAssertEqual(mac.requests.filter { if case .newChat = $0 { true } else { false } }.count, 2)
    }

    /// What was written after a first message that didn't get there starts the chat itself.
    @MainActor func testTheNextMessageStartsAChatThatDidntStart() async {
        let mac = FakeMac(), link = known(mac)
        mac[\.plain] = []
        link.wake()
        await wait("on") { link.isFresh }
        func starts() -> [String] { mac.requests.compactMap { if case .newChat(_, _, _, let agent, let text, _, _, _) = $0 { "\(agent ?? "any"): \(text)" } else { nil } } }
        mac[\.refusal] = "No agent is ready on that Mac."
        let id = link.startChat(agent: "codex", text: "Hello")
        await wait("refused") { link.undelivered.count == 1 }
        link.send("Are you there?", project: RemoteWire.noProject, chat: id)
        await wait("started") { starts() == ["codex: Hello", "codex: Are you there?"] }

        mac[\.refusal] = "Not now."
        let other = link.startChat(agent: "codex", text: "First")
        await wait("refused") { link.undelivered.contains { $0.problem == "Not now." } }
        mac[\.refusal] = "Not now either."
        link.send("Second", project: RemoteWire.noProject, chat: other)
        await wait("refused too") { link.undelivered.contains { $0.text == "Second" } }
        for message in link.undelivered where message.text == "First" { link.discard(message.id) }
        link.sendAgain(link.undelivered.first { $0.text == "Second" }!.id)
        await wait("sent again") { starts().filter { $0 == "codex: Second" }.count == 2 }
    }

    @MainActor func testANewProject() async throws {
        let mac = FakeMac(), link = known(mac), id = UUID()
        link.wake()
        await wait("on") { link.isFresh }
        XCTAssertFalse(link.makesProjects, "an Aere from before that")
        mac[\.makesProjects] = true
        link.sleep()
        link.wake()
        await wait("it can") { link.isFresh && link.makesProjects }

        mac[\.refusal] = "That folder is a project already: Site."
        let refused = await link.makeProject(id, name: "", folder: "/Users/me/site", agent: "codex")
        XCTAssertEqual(refused, "That folder is a project already: Site.")
        // Its page opens once it is there.
        let making = Task { await link.makeProject(id, name: " Water\n the ferns ", folder: nil, agent: "codex") }
        await wait("asked") { mac.requests.contains { if case .project(_, .add(folder: "", name: "Water the ferns", agent: "codex", icon: nil, id: id)) = $0 { true } else { false } } }
        XCTAssertNil(link.project(id))
        mac.send(.projects(RemoteProjects([RemoteProject(id: id, name: "Water the ferns")], capabilities: [.makesProjects])))
        let made = await making.value
        XCTAssertNil(made)
        XCTAssertNotNil(link.project(id))
        // Made after all, though the answer was lost.
        mac[\.refusal] = "The connection dropped."
        let again = await link.makeProject(id, name: "Water the ferns", folder: nil, agent: "codex")
        XCTAssertNil(again)
        link.sleep()
    }

    /// A project is renamed, muted and put away at once; what that Mac refuses, or never says, is as before.
    @MainActor func testAProjectIsChanged() async throws {
        let mac = FakeMac(), link = known(mac), home = site()
        mac[\.projects] = [home]
        link.wake()
        await wait("on") { link.isFresh }
        XCTAssertFalse(link.mayChange(project: home.id), "an Aere from before that")
        let none = await link.settings(of: home.id)
        XCTAssertNil(none)
        mac[\.changesProjects] = true
        link.sleep()
        link.wake()
        await wait("it can") { link.isFresh && link.mayChange(project: home.id) }
        XCTAssertFalse(link.mayChange(project: UUID()))

        func say(_ change: (inout RemoteProject) -> Void) {
            var now = home
            change(&now)
            mac.send(.projects(RemoteProjects([now], capabilities: [.changesProjects])))
        }
        // Refused: as before.
        mac[\.refusal] = "Not now."
        let refused = await link.change(project: home.id, .rename("Garden"))
        XCTAssertEqual(refused, "Not now.")
        XCTAssertEqual(link.project(home.id)?.name, home.name)
        // Nothing typed, or the same: nothing is asked.
        let count = mac.requests.count
        for name in [" \n", home.name] {
            let problem = await link.change(project: home.id, .rename(name))
            XCTAssertNil(problem)
        }
        XCTAssertEqual(mac.requests.count, count)

        let naming = Task { await link.change(project: home.id, .rename(" The\n garden ")) }
        await wait("at once") { link.project(home.id)?.name == "The garden" }
        _ = await naming.value
        // Muted, and heard again before that Mac's list came: the list from before doesn't undo it.
        _ = await link.change(project: home.id, .mute(true))
        XCTAssertEqual(link.project(home.id)?.isMuted, true)
        _ = await link.change(project: home.id, .mute(false))
        XCTAssertNil(link.project(home.id)?.isMuted)
        say { $0.name = "The garden"; $0.isMuted = true }
        await wait("the last one counts") { link.project(home.id)?.name == "The garden" && link.project(home.id)?.isMuted == nil }
        // That Mac never says so: it knows better.
        await wait("its own") { link.project(home.id)?.isMuted == true }

        // How it is set up.
        let model = RemoteOption(id: "thread.codex", name: "Threads", kind: "model", value: "", choices: [.init(value: "", name: "Automatic"), .init(value: "big", name: "Big")])
        mac[\.settings] = RemoteProjectSettings(instructions: "Metric.", most: 4_000, models: [model])
        let settings = await link.settings(of: home.id)
        XCTAssertEqual(settings, mac[\.settings])
        let saved = await link.instruct(home.id, "Metric units.", before: "Metric."), picked = await link.pick(model: "big", for: "thread.codex", in: home.id)
        XCTAssertNil(saved)
        XCTAssertNil(picked)
        XCTAssertTrue(mac.requests.contains { if case .project(_, .instruct(home.id, "Metric units.", before: "Metric.")) = $0 { true } else { false } })
        XCTAssertTrue(mac.requests.contains { if case .project(_, .model(home.id, option: "thread.codex", value: "big")) = $0 { true } else { false } })
        // The line drops while it is asked: no answer, and nobody waits.
        mac[\.isMute] = true
        let asking = Task { await link.settings(of: home.id) }
        await wait("asked") { mac.requests.filter { if case .projectSettings = $0 { true } else { false } }.count == 2 }
        mac.drop()
        let lost = await asking.value
        XCTAssertNil(lost)
        mac[\.isMute] = false
        await wait("back") { link.isOn && link.isFresh }

        // Put away: gone at once, and stays gone when that Mac says so.
        let putAway = await link.change(project: home.id, .archive)
        XCTAssertNil(putAway)
        XCTAssertNil(link.project(home.id))
        mac.send(.projects(RemoteProjects([], capabilities: [.changesProjects])))
        await wait("gone there") { !link.mayChange(project: home.id) }
        // Brought back there: it is here again.
        say { _ in }
        await wait("back") { link.project(home.id) != nil }
        link.sleep()
    }

    /// A thread of a project is started the same way: in the project's list at once, and said to be one of its.
    @MainActor func testANewThread() async throws {
        let mac = FakeMac(), keys = InMemoryPhoneKeys(), link = known(mac, keys: keys), home = site()
        mac[\.projects] = [home]
        mac[\.plain] = [plain("Trip")]
        mac[\.agents] = [RemoteAgent(kind: "codex", name: "Codex")]
        link.wake()
        await wait("on") { link.isFresh }
        XCTAssertFalse(link.startsThreads, "an Aere from before that")
        mac[\.startsThreads] = true
        mac[\.takesEdits] = true
        link.sleep()
        link.wake()
        await wait("it can") { link.isFresh && link.startsThreads }

        mac[\.refusal] = "Not now."
        let id = link.startThread(in: home.id, agent: "codex", text: "Fix the footer", picks: ["mode": "plan"]), before = home.threads.map(\.id)
        XCTAssertEqual(link.project(home.id)?.threads.map(\.id), [id] + before)
        XCTAssertEqual(link.thread(id)?.line, "Starting")
        XCTAssertEqual(link.plainChats?.map(\.title), ["Trip"])
        await wait("refused") { link.undelivered.first?.problem == "Not now." }
        link.edit(link.undelivered[0].id)
        XCTAssertEqual(link.draft(project: home.id, chat: id), "Fix the footer")

        // The app is ended and opened again.
        let kept = try JSONDecoder().decode(PhoneMac.self, from: JSONEncoder().encode(link.kept)), again = PhoneLink(kept, world: mac.world(keys))
        link.sleep()
        XCTAssertEqual(again.project(home.id)?.threads.first?.line, "Not sent")
        XCTAssertEqual(again.plainChats?.count, 1)
        again.wake()
        await wait("on again") { again.isFresh }
        XCTAssertFalse(again.mayEdit(id), "that Mac doesn't know it yet")
        again.send("Fix the header", project: home.id, chat: id)
        await wait("started") {
            mac.requests.contains { if case .newChat(_, id, nil, "codex", "Fix the header", let setup?, nil, home.id) = $0 { setup.picks == ["mode": "plan"] } else { false } }
        }
        var now = home
        now.threads.insert(plain("Fix the header", "working", id: id), at: 0)
        mac.send(.projects(RemoteProjects([now], capabilities: [.startsThreads], chats: [])))
        await wait("listed once") { again.project(home.id)?.threads.map(\.id) == [id] + before && again.thread(id)?.line != "Starting" }
        again.send("And the footer", project: home.id, chat: id)
        await wait("a message like any other") { mac.requests.contains { if case .send(_, home.id, id, "And the footer", _, _, _, _) = $0 { true } else { false } } }

        // An older Aere is there again: it would make a chat outside the project of it.
        mac.send(.projects(RemoteProjects([now], chats: [])))
        await wait("it can\u{2019}t") { !again.startsThreads }
        let late = again.startThread(in: home.id, agent: "codex", text: "Too late")
        await wait("not sent") { again.undelivered.first?.problem?.contains("too old") == true }
        XCTAssertFalse(mac.requests.contains { if case .newChat(_, late, _, _, _, _, _, _) = $0 { true } else { false } })
        // The same while the line is down: what it could before doesn't count.
        mac.send(.projects(RemoteProjects([now], capabilities: [.startsThreads], chats: [])))
        await wait("it can again") { again.startsThreads }
        again.sleep()
        mac[\.startsThreads] = nil
        let blind = again.startThread(in: home.id, agent: "codex", text: "Into the dark")
        XCTAssertEqual(again.thread(blind)?.line, "Starting")
        again.wake()
        await wait("not sent either") { again.undelivered.contains { $0.text == "Into the dark" } }
        XCTAssertFalse(mac.requests.contains { if case .newChat(_, blind, _, _, _, _, _, _) = $0 { true } else { false } })
        again.sleep()
    }

    /// That Mac can't be reached at all: it says so after a while, and only while somebody is looking.
    @MainActor func testAThreadForAMacThatIsAwayIsGivenUp() async throws {
        let mac = FakeMac(), link = known(mac, second: 0.002), home = site()
        mac[\.projects] = [home]
        mac[\.startsThreads] = true
        link.wake()
        await wait("on") { link.isFresh && link.startsThreads }
        link.sleep()
        mac[\.keys] = []
        let away = link.startThread(in: home.id, agent: "codex", text: "Fix the header")
        try await Task.sleep(for: .seconds(0.6))
        XCTAssertNil(link.outgoing.first?.problem, "nobody is looking")
        link.wake()
        await wait("not sent") { link.undelivered.first?.chat == away }
        XCTAssertFalse(link.hasPresses)
        link.sleep()
    }

    /// The Mac's Aere is an older one now: its list from before isn't shown as if it were true.
    @MainActor func testAMacThatStopsSayingItsChats() async {
        let mac = FakeMac(), link = known(mac)
        mac[\.plain] = [plain("Trip")]
        link.wake()
        await wait("chats") { link.plainChats?.count == 1 }
        link.sleep()
        XCTAssertEqual(link.plainChats?.count, 1)
        mac[\.plain] = nil
        link.wake()
        await wait("again") { link.isFresh }
        XCTAssertNil(link.plainChats)
    }

    // MARK: What can be picked

    private func offered(_ model: String = "opus") -> [RemoteOption] {
        [RemoteOption(id: "model", name: "Model", kind: "model", value: model, choices: [.init(value: "opus", name: "Opus"), .init(value: "haiku", name: "Haiku")]),
         RemoteOption(id: "mode", name: "Mode", kind: "mode", value: "auto", choices: [.init(value: "auto", name: "Auto"), .init(value: "never", name: "Never asks", onlyThere: true)])]
    }

    @MainActor func testANewChatIsSetUpHere() async throws {
        let mac = FakeMac(), keys = InMemoryPhoneKeys(), link = known(mac, keys: keys)
        mac[\.plain] = []
        mac[\.agents] = [RemoteAgent(kind: "claude", name: "Claude Code")]
        mac[\.options] = ["claude": offered()]
        mac[\.folders] = RemoteFolders(path: "/Users/me", recent: [.init(path: "/Users/me/app", name: "app", isGit: true)], folders: [])
        XCTAssertFalse(link.takesPicks)
        let nothing = await link.folders()
        XCTAssertNil(nothing, "it isn't connected")
        link.wake()
        await wait("options") { link.options(for: "claude") != nil }
        XCTAssertTrue(link.takesPicks)
        XCTAssertNil(link.options(for: "codex"))
        let folders = await link.folders()
        XCTAssertEqual(folders?.recent?.first?.isGit, true)

        // It keeps how it was to start, however often it is tried, also with the app ended in between.
        let setup = RemoteChatSetup(picks: ["model": "haiku"], ownCopy: false)
        func starts() -> Int { mac.requests.filter { if case .newChat(_, _, "/Users/me/app", "claude", _, setup, _, _) = $0 { true } else { false } }.count }
        mac[\.refusal] = "Not now."
        let chat = link.startChat(agent: "claude", text: "Hello", folder: "/Users/me/app", ownCopy: false, picks: ["model": "haiku"])
        await wait("refused") { link.undelivered.count == 1 }
        link.edit(link.undelivered[0].id)
        link.sleep()
        let kept = try JSONDecoder().decode(PhoneMac.self, from: JSONEncoder().encode(link.kept))
        let again = PhoneLink(kept, world: mac.world(keys))
        XCTAssertEqual(again.options(for: "claude"), offered(), "there at once, before it is connected")
        XCTAssertEqual(again.agents?.count, 1)
        again.wake()
        await wait("on") { again.isFresh }
        again.send("Hello there", project: RemoteWire.noProject, chat: chat)
        await wait("the same start") { starts() == 2 }
    }

    /// What "/" offers: of a chat on screen, else what its agent offers in any.
    @MainActor func testCommandsOfAChat() async {
        let mac = FakeMac(), link = known(mac)
        link.wake()
        await wait("on") { link.isFresh }
        XCTAssertEqual(link.commands(in: chat), [])
        let any = [RemoteAgentCommand(name: "compact")], own = any + [RemoteAgentCommand(name: "deploy")]
        mac.send(.commands(RemoteAgentCommands(agent: "claude", commands: any)))
        await wait("its agent's") { link.commands(for: "claude") == any && link.commands(in: chat) == any }
        XCTAssertEqual(link.commands(for: "codex"), [])
        link.watch(chat)
        await wait("chat") { link.chats[chat] != nil }
        mac.send(.commands(RemoteAgentCommands(agent: "claude", chat: chat, commands: own)))
        await wait("its own") { link.commands(in: chat) == own }
        XCTAssertEqual(link.commands(for: "claude"), any)
        let again = PhoneLink(link.kept, world: mac.world(InMemoryPhoneKeys()))
        XCTAssertEqual(again.commands(in: chat), any, "before the line is there")
    }

    @MainActor func testAPickShowsAtOnceAndGoesBackIfRefused() async {
        let mac = FakeMac(), link = known(mac)
        mac[\.options] = [:]
        mac[\.chatOptions] = [chat: offered()]
        link.wake()
        link.watch(chat)
        await wait("options") { link.options(in: chat) != nil }
        func model() -> String? { link.options(in: chat)?.first?.value }
        link.pick("haiku", for: "model", in: chat)
        XCTAssertEqual(model(), "haiku", "at once")
        await wait("taken") { !link.hasPresses }
        XCTAssertEqual(model(), "haiku")

        mac[\.refusal] = "Model couldn\u{2019}t be changed right now."
        link.pick("opus", for: "model", in: chat)
        XCTAssertEqual(model(), "opus")
        await wait("refused") { link.pickProblem(in: chat) != nil }
        XCTAssertEqual(model(), "haiku")
        link.pick("opus", for: "model", in: chat)
        XCTAssertNil(link.pickProblem(in: chat))
        await wait("taken") { !link.hasPresses }

        let asked = mac.requests.count
        for (value, option) in [("never", "mode"), ("gone", "model"), ("opus", "model"), ("x", "y")] { link.pick(value, for: option, in: chat) }
        XCTAssertFalse(link.hasPresses, "nothing to ask for")
        XCTAssertEqual(mac.requests.count, asked)
        link.unwatch(chat)
        XCTAssertNil(link.options(in: chat))
    }

    /// Bug class: a folder that jumps back, stays where the Mac didn't take it, or is asked for where nothing knows of it.
    @MainActor func testFoldersComeAndGoInAChat() async throws {
        let mac = FakeMac(), link = known(mac), first = RemoteChatFolder(path: "/Users/dana/code/app", name: "app", isFirst: true)
        let new = RemoteChatFolder(path: "/Users/dana/notes", name: "notes")
        func paths() -> [String] { link.folders(in: chat).map(\.path) }
        func asked() -> [RemoteFolderChange] { mac.requests.compactMap { if case .chatFolder(_, chat, new.path, let change) = $0 { change } else { nil } } }
        link.wake()
        link.watch(chat)
        await wait("chat") { link.isFresh && link.chats[chat] != nil }
        var kept = try XCTUnwrap(link.chats[chat])
        kept.state.folder = "~/code/app"
        mac.send(.chat(kept))
        await wait("an older Aere's one folder") { paths() == ["~/code/app"] }
        link.change(new, .add, in: chat)
        XCTAssertFalse(link.hasPresses || link.changesFolders(in: chat), "an Aere from before that")

        link.sleep()
        mac[\.takesFolders] = true
        link.wake()
        await wait("it can") { link.isFresh && link.takesFolders }
        XCTAssertFalse(link.changesFolders(in: chat), "not while the chat is asleep")
        func say(_ folders: [RemoteChatFolder]) {
            kept.revision += 1
            kept.state.folders = folders
            mac.send(.chat(kept))
        }
        say([first])
        await wait("awake") { link.changesFolders(in: chat) }

        link.change(first, .remove, in: chat)
        link.change(first, .add, in: chat)
        link.change(first, .ownCopy(true), in: chat)
        XCTAssertFalse(link.hasPresses, "the one it began in stays as it is")
        link.change(new, .add, in: chat)
        XCTAssertEqual(paths(), [first.path, new.path], "at once")
        await wait("taken") { !link.hasPresses }
        XCTAssertEqual(paths(), [first.path, new.path], "the answer comes before the chat says so")
        say([first, new])
        await wait("said") { link.chats[chat]?.state.folders?.count == 2 && link.folderPresses.isEmpty }
        XCTAssertEqual(paths(), [first.path, new.path])

        mac[\.refusal] = "Not now."
        link.change(new, .remove, in: chat)
        XCTAssertEqual(paths(), [first.path])
        await wait("refused") { link.pickProblem(in: chat) == "Not now." }
        XCTAssertEqual(paths(), [first.path, new.path], "it goes back")
        XCTAssertEqual(asked(), [.add, .remove])

        link.startChat(agent: "claude", text: "Hello", folder: first.path, more: [new])
        await wait("a new one has both") { mac.requests.contains { if case .newChat(_, _, first.path, _, _, let setup, _, _) = $0 { setup?.folders == [new] } else { false } } }
    }

    /// Bug class: an agent that never asks any more, and nobody was warned.
    @MainActor func testAModeThatNeverAsksIsOnlyPickedByWhoWasWarned() async {
        let mac = FakeMac(), link = known(mac)
        mac[\.options] = ["claude": offered()]
        mac[\.chatOptions] = [chat: offered()]
        mac[\.plain] = []
        mac[\.agents] = [RemoteAgent(kind: "claude", name: "Claude Code")]
        link.wake()
        link.watch(chat)
        await wait("options") { link.options(in: chat) != nil }
        func mode() -> String? { link.options(in: chat)?.last?.value }
        XCTAssertFalse(link.takesFreeModes, "an Aere from before that")
        link.pick("never", for: "mode", isSure: true, in: chat)
        XCTAssertFalse(link.hasPresses, "that Mac would refuse it")

        link.sleep()
        link.unwatch(chat)
        mac[\.takesFreeModes] = true
        link.wake()
        link.watch(chat)
        await wait("it can") { link.isFresh && link.takesFreeModes }
        mac.send(.options(RemoteOptions(agent: "claude", chat: chat, options: offered())))
        await wait("options") { link.options(in: chat) != nil }
        link.pick("never", for: "mode", in: chat)
        XCTAssertFalse(link.hasPresses, "nobody was warned")
        link.pick("never", for: "mode", isSure: true, in: chat)
        XCTAssertEqual(mode(), "never")
        await wait("taken") { !link.hasPresses }
        XCTAssertTrue(mac.requests.contains { if case .option(_, chat, "mode", "never", true) = $0 { true } else { false } })
        link.pick("auto", for: "mode", in: chat)
        await wait("taken") { !link.hasPresses }
        XCTAssertTrue(mac.requests.contains { if case .option(_, chat, "mode", "auto", nil) = $0 { true } else { false } })

        link.startChat(agent: "claude", text: "Hello", picks: ["mode": "never"], isSure: true)
        await wait("the new chat says so too") { mac.requests.contains { if case .newChat(_, _, _, _, _, RemoteChatSetup(picks: ["mode": "never"], isSure: true), _, _) = $0 { true } else { false } } }
    }

    /// Bug class: a switch that jumps back, or stays where the Mac didn't take it.
    @MainActor func testHowAgentsWorkIsSeenAndChangedFromHere() async {
        let mac = FakeMac(), link = known(mac)
        link.wake()
        let page = Task { await link.followSettings() }
        await wait("there") { link.isFresh }
        XCTAssertFalse(link.takesSettings, "an Aere from before that")
        XCTAssertFalse(mac.requests.contains { if case .settings = $0 { true } else { false } }, "and it isn't asked")

        // The page is open while that Mac gets a newer Aere.
        link.sleep()
        mac[\.agentSettings] = RemoteAgentSettings(agents: [.init(kind: "claude", name: "Claude Code", options: offered())], answersProjects: false)
        link.wake()
        await wait("settings") { link.shownSettings != nil }
        func usual(_ id: String) -> String? { link.shownSettings?.agent("claude")?.options.first { $0.id == id }?.value }

        mac[\.isMute] = true
        let first = Task { await link.change(.usual(agent: "claude", option: "model", value: "haiku")) }
        await wait("at once") { usual("model") == "haiku" }
        let second = Task { await link.change(.usual(agent: "claude", option: "model", value: "opus")) }
        await wait("the later one counts") { usual("model") == "opus" }
        let others = Task { await link.change(.answersProjects(true)) }
        await wait("with it") { link.shownSettings?.answersProjects == true }
        mac[\.isMute] = false
        await wait("asked") { mac.requests.count { if case .changeSetting = $0 { true } else { false } } == 3 }
        for ask in mac.requests { if case .changeSetting(let id, _) = ask { mac.send(.done(id: id, problem: nil)) } }
        let answers = await [first.value, second.value, others.value]
        XCTAssertEqual(answers, [nil, nil, nil])
        await wait("taken") { link.goingSettings.isEmpty && usual("model") == "opus" && link.shownSettings?.answersProjects == true }

        mac[\.refusal] = "Not there."
        let refused = await link.change(.answersProjects(false))
        XCTAssertEqual(refused, "Not there.")
        XCTAssertEqual(link.shownSettings?.answersProjects, true, "as it was")

        // Left to the agent itself, and to a mode of its own again.
        _ = await link.change(.usual(agent: "claude", option: "mode", value: nil))
        XCTAssertEqual(link.shownSettings?.agent("claude")?.keepsOwnMode, true)
        _ = await link.change(.usual(agent: "claude", option: "mode", value: "never", isSure: true))
        await wait("a mode") { link.shownSettings?.agent("claude")?.keepsOwnMode == nil && usual("mode") == "never" }

        page.cancel()
        await wait("nobody looks any more") { if case .settings(false)? = mac.requests.last { true } else { false } }
    }

    /// Global Coordinator / Threads defaults (`a2` Option A) and grouped OpenCode Go model ordering on iOS.
    @MainActor func testProjectDefaultsMirrorAndGroupedOpenCodeGoOrdering() async {
        let mac = FakeMac(), link = known(mac)
        mac[\.agentSettings] = RemoteAgentSettings(
            agents: [.init(kind: "opencode", name: "OpenCode", options: offered())],
            answersProjects: false,
            projectDefaults: .init(coordinatorAgent: "claude", threadAgent: "opencode", models: [:])
        )
        link.wake()
        let page = Task { await link.followSettings() }
        await wait("settings") { link.shownSettings?.projectDefaults != nil }
        mac[\.isMute] = true
        let changeAgent = Task { await link.change(.defaultAgent(role: "coordinator", agent: "opencode")) }
        let changeModel = Task { await link.change(.defaultModel(role: "thread", agent: "opencode", value: "opencode-go/deepseek-v4.1-flash")) }
        let changeEffort = Task { await link.change(.defaultEffort(role: "coordinator", agent: "opencode", model: "opencode-go/deepseek-v4.1-flash", value: "high")) }
        await wait("optimistic") {
            link.shownSettings?.projectDefaults?.coordinatorAgent == "opencode"
                && link.shownSettings?.projectDefaults?.model(for: "thread", agent: "opencode") == "opencode-go/deepseek-v4.1-flash"
                && link.shownSettings?.projectDefaults?.effort(for: "coordinator", agent: "opencode", model: "opencode-go/deepseek-v4.1-flash") == "high"
        }
        mac[\.isMute] = false
        for ask in mac.requests { if case .changeSetting(let id, _) = ask { mac.send(.done(id: id, problem: nil)) } }
        let results = await [changeAgent.value, changeModel.value, changeEffort.value]
        XCTAssertEqual(results, [nil, nil, nil])

        let option = RemoteOption(id: "model", name: "Model", kind: "model", value: "opencode/pickle", choices: [
            .init(value: "anthropic/opus", name: "Opus", group: "Anthropic"),
            .init(value: "opencode/pickle", name: "Big Pickle", pay: AgentPay(.free, "Free")),
            .init(value: "opencode-go/deepseek-v4.1-flash", name: "DeepSeek V4.1 Flash"),
        ])
        let groups = option.menuGroups(of: option.choices)
        XCTAssertEqual(groups.map(\.title), ["OpenCode Go", "Free", "Anthropic"])
        XCTAssertEqual(groups.map(\.isGo), [true, false, false])

        // Threads "Same as Coordinator" (nil) inherits the resolved Coordinator agent, not the first agent.
        let inherited = RemoteAgentSettings.ProjectDefaults(coordinatorAgent: "opencode", threadAgent: nil, models: [:])
        XCTAssertEqual(inherited.resolvedAgent(for: "coordinator", fallback: "claude"), "opencode")
        XCTAssertEqual(inherited.resolvedAgent(for: "thread", fallback: "claude"), "opencode")
        let automatic = RemoteAgentSettings.ProjectDefaults(coordinatorAgent: nil, threadAgent: nil, models: [:])
        XCTAssertEqual(automatic.resolvedAgent(for: "coordinator", fallback: "claude"), "claude")
        XCTAssertEqual(automatic.resolvedAgent(for: "thread", fallback: "claude"), "claude")
        // Host-resolved automatic Coordinator wins over phone list-order fallback for both roles.
        let hostAutomatic = RemoteAgentSettings.ProjectDefaults(
            coordinatorAgent: nil,
            threadAgent: nil,
            resolvedCoordinatorAgent: "antigravity",
            models: [:]
        )
        XCTAssertEqual(hostAutomatic.resolvedAgent(for: "coordinator", fallback: "claude"), "antigravity")
        XCTAssertEqual(hostAutomatic.resolvedAgent(for: "thread", fallback: "claude"), "antigravity")
        page.cancel()
    }

    /// Bug class: "Signed in" at an agent that isn't, because it can't be signed in from here.
    @MainActor func testWhoIsSignedOutThere() async {
        let mac = FakeMac(), link = known(mac)
        mac[\.agents] = [.init(kind: "claude", name: "Claude Code"), .init(kind: "codex", name: "Codex", isSignedOut: true)]
        mac[\.agentSettings] = RemoteAgentSettings(agents: ["claude", "codex", "antigravity"].map { .init(kind: $0, name: $0, options: []) }, answersProjects: false)
        link.wake()
        let page = Task { await link.followSettings() }
        await wait("settings") { link.isFresh && link.shownSettings != nil }
        XCTAssertEqual(link.agentsInSettings.map(\.kind), ["claude", "codex", "antigravity"])
        XCTAssertFalse(link.isSignedOut("claude"))
        XCTAssertTrue(link.isSignedOut("codex"))
        XCTAssertFalse(link.needsSignIn("codex"), "only on that Mac")
        XCTAssertTrue(link.isSignedOut("antigravity"), "its Mac leaves it out for that")
        link.sleep()
        XCTAssertTrue(link.isSignedOut("codex"), "it isn't signed in because the line is down")
        page.cancel()
    }

    /// Bug class: a key that is kept here and sent again later, or a page that waits for its answer for ever.
    @MainActor func testAKeyGoesToThatMacOnce() async {
        let mac = FakeMac(), link = known(mac)
        let key = RemoteKeyChange.put(agent: "opencode", service: "anthropic", key: "sk-ant-0123456789")
        func sent() -> Int { mac.requests.count { if case .changeKey = $0 { true } else { false } } }
        link.wake()
        await wait("there") { link.isFresh }
        let old = await link.change(key)
        XCTAssertNotNil(old.problem, "an Aere from before that")
        XCTAssertEqual(sent(), 0)

        link.sleep()
        mac[\.agentSettings] = RemoteAgentSettings(agents: [], answersProjects: false)
        link.wake()
        await wait("newer") { link.takesSettings }
        let saved = await link.change(key)
        XCTAssertEqual(saved, RemoteKeyAnswer())
        mac[\.keyAnswer] = RemoteKeyAnswer(problem: "Busy.", mayInsist: true)
        let unsure = await link.change(key)
        XCTAssertEqual(unsure, RemoteKeyAnswer(problem: "Busy.", mayInsist: true))

        // The line goes while that Mac still tries it.
        mac[\.isMute] = true
        let waiting = Task { await link.change(key) }
        await wait("sent") { sent() == 3 }
        XCTAssertFalse(link.hasPresses, "nothing waits here to go again")
        link.sleep()
        let lost = await waiting.value
        XCTAssertNotNil(lost.problem)
        XCTAssertNil(lost.mayInsist)
        mac[\.isMute] = false
        link.wake()
        await wait("back") { link.isFresh }
        XCTAssertEqual(sent(), 3)
    }

    /// Bug class: a name that jumps back until the Mac's list comes, or a chat that is gone here and still there.
    @MainActor func testWhatIsDoneToAChatShowsAtOnceAndGoesBackIfRefused() async {
        let mac = FakeMac(), link = known(mac), plain = RemoteThread(id: UUID(), title: "Trip", agent: "codex", agentName: "Codex")
        mac[\.plain] = [plain]
        mac[\.takesEdits] = true
        link.wake()
        await wait("there") { link.isFresh }
        XCTAssertTrue(link.mayEdit(chat))
        XCTAssertTrue(link.mayEdit(plain.id))
        XCTAssertFalse(link.mayEdit(UUID()), "one that isn't there yet")

        let none = await link.edit(chat, .rename("  \n "))
        XCTAssertNil(none)
        XCTAssertFalse(mac.requests.contains { if case .edit = $0 { true } else { false } }, "nothing typed keeps the name")
        // That Mac takes its time.
        mac[\.isMute] = true
        /// It answers what it was asked last.
        func answer(_ problem: String? = nil, count: Int = 1) {
            for ask in mac.requests.filter({ if case .edit = $0 { true } else { false } }).suffix(count) { mac.send(.done(id: ask.pressID ?? "", problem: problem)) }
        }
        let name = Task { await link.edit(chat, .rename(" Photo\ngrid ")) }
        await wait("the name, at once") { link.thread(chat)?.title == "Photo grid" }
        let resolve = Task { await link.edit(chat, .resolve) }
        await wait("resolved, at once") { link.thread(chat)?.group == "resolved" }
        XCTAssertEqual(link.thread(chat)?.title, "Photo grid", "both, before that Mac's list came")
        // Reopened again: a list from before all of this doesn't show it resolved.
        let reopen = Task { await link.edit(chat, .reopen) }
        await wait("reopened") { link.thread(chat)?.group == "idle" }
        mac.send(.projects(RemoteProjects([site("review")], capabilities: [.takesEdits], chats: [plain])))
        await wait("the Mac's list") { link.thread(chat)?.group == "review" }
        XCTAssertEqual(link.thread(chat)?.title, "Photo grid", "not in its list yet")
        answer(count: 3)
        for task in [name, resolve, reopen] {
            let problem = await task.value
            XCTAssertNil(problem)
        }

        // That Mac's list comes: from now on it says how things are.
        var now = site("resolved")
        now.threads[0].title = "Photo grid"
        mac.send(.projects(RemoteProjects([now], capabilities: [.takesEdits], chats: [plain])))
        now.threads[0].title = "Named at the Mac"
        mac.send(.projects(RemoteProjects([now], capabilities: [.takesEdits], chats: [plain])))
        await wait("the Mac's own name") { link.thread(chat)?.title == "Named at the Mac" }

        let refusal = Task { await link.edit(plain.id, .delete) }
        await wait("gone, at once") { link.plainChats?.isEmpty == true }
        answer("Not now.")
        let refused = await refusal.value
        XCTAssertEqual(refused, "Not now.")
        XCTAssertEqual(link.plainChats?.map(\.id), [plain.id], "back again")
        link.setDraft("Half a", project: RemoteWire.noProject, chat: plain.id)
        mac[\.isMute] = false
        let deleted = await link.edit(plain.id, .delete)
        XCTAssertNil(deleted)
        XCTAssertEqual(link.plainChats, [])
        XCTAssertEqual(link.draft(project: RemoteWire.noProject, chat: plain.id), "")
        // It never said so: it knows better.
        await wait("still there") { link.plainChats?.count == 1 }

        // A thread's work is brought in: into the branch that was shown, and its row says what that Mac says.
        let shown = RemoteMerge(into: "main", commits: 2, commit: "2f1c")
        now.threads[0].merge = shown
        mac.send(.projects(RemoteProjects([now], capabilities: [.takesEdits], chats: [plain])))
        await wait("it can be brought in") { link.thread(chat)?.merge?.asks == nil && link.thread(chat)?.merge?.commits == 2 }
        mac[\.refusal] = "~/site isn\u{2019}t on main any more."
        let elsewhere = await link.bringIn(chat, shown)
        XCTAssertEqual(elsewhere, "~/site isn\u{2019}t on main any more.")
        let brought = await link.bringIn(chat, shown)
        XCTAssertNil(brought)
        XCTAssertNotNil(link.thread(chat)?.merge, "until that Mac says so")
        XCTAssertEqual(mac.requests.filter { if case .edit(_, chat, .bringIn(into: "main", commit: "2f1c")) = $0 { true } else { false } }.count, 2)
        // One that doesn't fit is asked to fix that, in front of what was being written.
        link.setDraft("And the footer.", project: now.id, chat: chat)
        for _ in 1...2 { link.suggest("Merge main.", project: now.id, chat: chat) }
        XCTAssertEqual(link.draft(project: now.id, chat: chat), "Merge main.\n\nAnd the footer.")
    }

    @MainActor func testAnOlderMacLetsNoChatBeChanged() async {
        let mac = FakeMac(), link = known(mac)
        link.wake()
        await wait("there") { link.isFresh }
        XCTAssertFalse(link.mayEdit(chat))
        link.sleep()
        mac[\.takesEdits] = true
        link.wake()
        await wait("allowed") { link.mayEdit(chat) }
        mac.drop()
        await wait("away") { !link.isOn }
        XCTAssertFalse(link.mayEdit(chat), "nothing to press while it can't be done")
    }

    @MainActor func testAnOlderMacLetsNothingBePicked() async {
        let mac = FakeMac(), link = known(mac)
        mac[\.options] = ["claude": offered()]
        link.wake()
        await wait("options") { link.options(for: "claude") != nil }
        link.sleep()
        mac[\.options] = nil
        link.wake()
        await wait("again") { link.isFresh }
        XCTAssertFalse(link.takesPicks)
        XCTAssertNil(link.options(for: "claude"))
        let folders = await link.folders()
        XCTAssertNil(folders)
        XCTAssertFalse(mac.requests.contains { if case .folders = $0 { true } else { false } }, "it is not even asked")
    }

    private func limits(_ agent: String, _ used: Double?, isComing: Bool? = nil) -> RemoteUsage {
        RemoteUsage(agent: agent, limits: used.map { [.init(id: "plan", name: "Plan", meters: [.init(id: "week", name: "Weekly limit", used: $0)])] } ?? [], isComing: isComing)
    }

    /// What an agent said is there with the app opened again, also while that Mac is away.
    @MainActor func testUsageIsAskedForWhileItIsOnScreen() async throws {
        let mac = FakeMac(), keys = InMemoryPhoneKeys(), link = known(mac, keys: keys)
        mac[\.usage] = [limits("claude", 0.31), limits("codex", nil, isComing: true)]
        func asked() -> Int { mac.requests.filter { $0 == .usage }.count }
        XCTAssertFalse(link.saysUsage)
        link.wake()
        await wait("on") { link.isFresh }
        XCTAssertTrue(link.saysUsage)
        XCTAssertEqual(asked(), 0, "nobody looks at it")
        XCTAssertFalse(link.looksForUsage(of: "claude"))

        let page = Task { await link.followUsage() }
        await wait("limits") { link.usage(of: "claude") != nil }
        XCTAssertEqual(link.usage(of: "claude")?.limits.first?.meters.first?.used, 0.31)
        XCTAssertNil(link.usage(of: "codex"))
        XCTAssertTrue(link.looksForUsage(of: "codex"))
        mac.send(.usage(limits("codex", nil)))
        await wait("nothing to say") { !link.looksForUsage(of: "codex") }
        XCTAssertEqual(link.usage(of: "codex")?.limits, [])
        // Asked anew: what is known stays meanwhile.
        mac.send(.usage(RemoteUsage(agent: "claude", isComing: true)))
        await wait("asking") { link.looksForUsage(of: "claude") }
        XCTAssertEqual(link.usage(of: "claude")?.limits.count, 1)
        // The line comes back with the page open.
        let before = asked()
        mac.drop()
        await wait("asked again") { asked() > before }
        page.cancel()
        await wait("left") { !link.looksForUsage(of: "pi") }

        let kept = try JSONDecoder().decode(PhoneMac.self, from: JSONEncoder().encode(link.kept))
        XCTAssertEqual(PhoneLink(kept, world: mac.world(keys)).usage(of: "claude")?.limits.count, 1)
        link.sleep()
        mac[\.usage] = nil
        link.wake()
        await wait("an older Aere") { link.isFresh }
        XCTAssertFalse(link.saysUsage)
        XCTAssertNil(link.usage(of: "claude"))
    }

    @MainActor func testHowLimitsAreNamed() {
        func group(_ name: String, _ meters: (String, Double)...) -> RemoteUsage.Limits { .init(id: name, name: name, meters: meters.map { .init(id: $0.0, name: $0.0, used: $0.1) }) }
        let claude = RemoteUsage(agent: "claude", plan: "Claude Max", limits: [group("Plan usage", ("5-hour limit", 0.3), ("Weekly limit", 0.2)), group("Opus weekly", ("Weekly limit", 0.85))])
        XCTAssertEqual(claude.title, "Claude Max")
        XCTAssertEqual(claude.rows.map(\.name), ["5-hour limit", "Weekly limit", "Opus weekly"])
        XCTAssertEqual(claude.rows.map(\.heading), [nil, nil, nil])
        XCTAssertEqual(claude.scarce()?.used, 0.85)
        let codex = RemoteUsage(agent: "codex", limits: [group("ChatGPT Plus plan", ("5-hour limit", 0.3), ("Weekly limit", 0.2))])
        XCTAssertEqual(codex.title, "ChatGPT Plus plan")
        XCTAssertEqual(codex.rows.map(\.heading), [nil, nil])
        XCTAssertNil(codex.scarce())
        // Two families of models with the same limits each.
        let two = RemoteUsage(agent: "antigravity", limits: [group("Gemini", ("5-hour limit", 0.96), ("Weekly limit", 0.2)), group("Claude", ("5-hour limit", 0.9), ("Weekly limit", 0.2))])
        XCTAssertNil(two.title)
        XCTAssertEqual(two.rows.map(\.heading), ["Gemini", nil, "Claude", nil])
        XCTAssertEqual(two.rows.map(\.qualifiedName), ["Gemini \u{B7} 5-hour limit", "Gemini \u{B7} Weekly limit", "Claude \u{B7} 5-hour limit", "Claude \u{B7} Weekly limit"])
        XCTAssertEqual(Set(two.rows.map(\.id)).count, 4)
        XCTAssertEqual(two.scarce()?.used, 0.96)
        // Compact landscape with 2 single-meter pools keeps both pool names distinguishable.
        let twoSingles = RemoteUsage(agent: "antigravity", limits: [group("Gemini", ("Weekly limit", 0.3)), group("Claude", ("Weekly limit", 0.7))])
        XCTAssertEqual(twoSingles.rows.map(\.qualifiedName), ["Gemini \u{B7} Weekly limit", "Claude"])
    }

    @MainActor func testUsageIndicatorTwinRingsAndFallback() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func group(_ id: String, _ name: String, _ meters: RemoteUsage.Meter...) -> RemoteUsage.Limits {
            .init(id: id, name: name, meters: meters)
        }

        // Dual-window normal: outer = 5h, inner = weekly; primary readout stays 5h.
        let normal = RemoteUsageIndicator.make(limits: [
            group("plan", "Plan usage",
                  .init(id: "primary", name: "5-hour limit", used: 0.28, resetsAt: now.addingTimeInterval(7_200)),
                  .init(id: "secondary", name: "Weekly limit", used: 0.64, resetsAt: now.addingTimeInterval(86_400)))
        ], contextFraction: 0.15, now: now)
        XCTAssertTrue(normal.isDual)
        XCTAssertEqual(normal.outerRing, .init(fraction: 0.28, tone: .calm))
        XCTAssertEqual(normal.innerRing, .init(fraction: 0.64, tone: .calm))
        XCTAssertEqual(normal.labelText, "28%")
        XCTAssertEqual(normal.primaryTone, .calm)
        XCTAssertEqual(normal.accessibilityValue, "5-hour 28%, weekly 64%")

        // 5h warning >= 80% and >= 95% keeps 5h primary with amber/red urgency.
        let fiveWarn = RemoteUsageIndicator.make(limits: [
            group("plan", "Plan",
                  .init(id: "five_hour", name: "5-hour limit", used: 0.92),
                  .init(id: "seven_day", name: "Weekly limit", used: 0.41))
        ], contextFraction: 0.2, now: now)
        XCTAssertEqual(fiveWarn.labelText, "92%")
        XCTAssertEqual(fiveWarn.primaryTone, .low)
        XCTAssertEqual(fiveWarn.outerRing?.tone, .low)
        XCTAssertEqual(fiveWarn.innerRing?.tone, .calm)

        let fiveOut = RemoteUsageIndicator.make(limits: [
            group("plan", "Plan",
                  .init(id: "five_hour", name: "5-hour limit", used: 0.97),
                  .init(id: "seven_day", name: "Weekly limit", used: 0.50))
        ], contextFraction: 0.2, now: now)
        XCTAssertEqual(fiveOut.labelText, "97%")
        XCTAssertEqual(fiveOut.primaryTone, .out)

        // Weekly >= 80% and tighter than 5h switches primary readout to weekly amber/red.
        let weekWarn = RemoteUsageIndicator.make(limits: [
            group("plan", "Plan",
                  .init(id: "rolling", name: "5-hour limit", used: 0.18),
                  .init(id: "weekly", name: "Weekly limit", used: 0.91))
        ], contextFraction: 0.1, now: now)
        XCTAssertEqual(weekWarn.labelText, "91%")
        XCTAssertEqual(weekWarn.primaryTone, .low)
        XCTAssertEqual(weekWarn.outerRing?.tone, .calm)
        XCTAssertEqual(weekWarn.innerRing?.tone, .low)
        XCTAssertEqual(weekWarn.accessibilityValue, "5-hour 18%, weekly 91%")

        let weekOut = RemoteUsageIndicator.make(limits: [
            group("plan", "Plan",
                  .init(id: "rolling", name: "5-hour limit", used: 0.82),
                  .init(id: "weekly", name: "Weekly limit", used: 0.95))
        ], contextFraction: nil, now: now)
        XCTAssertEqual(weekOut.labelText, "95%")
        XCTAssertEqual(weekOut.primaryTone, .out)

        // Tie at >= 80% or 5h higher keeps 5h as primary.
        let tie = RemoteUsageIndicator.make(limits: [
            group("plan", "Plan",
                  .init(id: "5h", name: "5-hour limit", used: 0.85),
                  .init(id: "7d", name: "Weekly limit", used: 0.85))
        ], contextFraction: nil, now: now)
        XCTAssertEqual(tie.outerRing?.fraction, 0.85)
        XCTAssertEqual(tie.primaryTone, .low)
        XCTAssertEqual(tie.labelText, "85%")

        let fiveTighter = RemoteUsageIndicator.make(limits: [
            group("plan", "Plan",
                  .init(id: "5h", name: "5-hour limit", used: 0.88),
                  .init(id: "7d", name: "Weekly limit", used: 0.82))
        ], contextFraction: nil, now: now)
        XCTAssertEqual(fiveTighter.labelText, "88%")

        // Single-window plans collapse cleanly to a single ring.
        let fiveOnly = RemoteUsageIndicator.make(limits: [
            group("plan", "Plan", .init(id: "five_hour", name: "5-hour limit", used: 0.35))
        ], contextFraction: 0.12, now: now)
        XCTAssertFalse(fiveOnly.isDual)
        XCTAssertNil(fiveOnly.innerRing)
        XCTAssertEqual(fiveOnly.outerRing, .init(fraction: 0.35, tone: .calm))
        XCTAssertEqual(fiveOnly.accessibilityValue, "5-hour 35%")

        let weekOnly = RemoteUsageIndicator.make(limits: [
            group("plan", "Plan", .init(id: "weekly", name: "Weekly limit", used: 0.48))
        ], contextFraction: 0.12, now: now)
        XCTAssertFalse(weekOnly.isDual)
        XCTAssertNil(weekOnly.innerRing)
        XCTAssertEqual(weekOnly.outerRing, .init(fraction: 0.48, tone: .calm))
        XCTAssertEqual(weekOnly.accessibilityValue, "Weekly 48%")

        let monthlyOnly = RemoteUsageIndicator.make(limits: [
            group("go", "Go plan", .init(id: "monthly", name: "Monthly limit", used: 0.42))
        ], contextFraction: 0.12, now: now)
        XCTAssertFalse(monthlyOnly.isDual)
        XCTAssertEqual(monthlyOnly.accessibilityValue, "Monthly 42%")

        // No plan limit (or credits-only without percentages) falls back to context window.
        let creditsOnly = RemoteUsageIndicator.make(limits: [
            group("codex", "Plan", .init(id: "credits", name: "Credits", text: "Unlimited"))
        ], contextFraction: 0.25, now: now)
        XCTAssertEqual(creditsOnly.mode, .context(fraction: 0.25))
        XCTAssertNil(creditsOnly.innerRing)
        XCTAssertEqual(creditsOnly.labelText, "25%")
        XCTAssertEqual(creditsOnly.accessibilityValue, "25% full")

        let empty = RemoteUsageIndicator.make(limits: [], contextFraction: nil, now: now)
        XCTAssertEqual(empty.mode, .none)
        XCTAssertFalse(empty.hasValue)
        XCTAssertEqual(empty.labelText, "Usage")

        // Zero, negative, >1, NaN, and Infinity clamp safely.
        let clamped = RemoteUsageIndicator.make(limits: [
            group("plan", "Plan",
                  .init(id: "5h", name: "5-hour limit", used: -0.2),
                  .init(id: "7d", name: "Weekly limit", used: 1.4))
        ], contextFraction: nil, now: now)
        XCTAssertEqual(clamped.outerRing?.fraction, 0)
        XCTAssertEqual(clamped.innerRing?.fraction, 1)
        XCTAssertEqual(clamped.labelText, "100%")
        XCTAssertEqual(clamped.primaryTone, .out)
        XCTAssertEqual(RemoteUsageIndicator.clamp(.nan), 0)
        XCTAssertEqual(RemoteUsageIndicator.clamp(.infinity), 1)
        XCTAssertEqual(RemoteUsageIndicator.clamp(-.infinity), 0)

        // Expired window resets to 0 calm while keeping dual-ring structure.
        let expired = RemoteUsageIndicator.make(limits: [
            group("plan", "Plan",
                  .init(id: "5h", name: "5-hour limit", used: 0.25, resetsAt: now.addingTimeInterval(3600)),
                  .init(id: "7d", name: "Weekly limit", used: 0.92, resetsAt: now.addingTimeInterval(-60)))
        ], contextFraction: 0.1, now: now)
        XCTAssertTrue(expired.isDual)
        XCTAssertEqual(expired.innerRing, .init(fraction: 0, tone: .calm))
        XCTAssertEqual(expired.labelText, "25%")
        XCTAssertEqual(expired.primaryTone, .calm)

        // isReached without a numeric percent still renders red/full instead of falling back.
        let reachedNil = RemoteUsageIndicator.make(limits: [
            group("plan", "Plan",
                  .init(id: "5h", name: "5-hour limit", used: 0.3),
                  .init(id: "7d", name: "Weekly limit", used: nil, isReached: true))
        ], contextFraction: 0.1, now: now)
        XCTAssertTrue(reachedNil.isDual)
        XCTAssertEqual(reachedNil.innerRing, .init(fraction: 1, tone: .out))
        XCTAssertEqual(reachedNil.labelText, "100%")
        XCTAssertEqual(reachedNil.primaryTone, .out)

        // Multiple model-family pools (e.g. Antigravity) pick the tightest 5-hour and tightest weekly.
        let multiPool = RemoteUsageIndicator.make(limits: [
            group("gemini", "Gemini Models",
                  .init(id: "five-hour-limit-remaining", name: "5-hour limit", used: 0.12),
                  .init(id: "weekly-limit-remaining", name: "Weekly limit", used: 0.40)),
            group("claude", "Claude and GPT models",
                  .init(id: "five-hour-limit-remaining", name: "5-hour limit", used: 0.65),
                  .init(id: "weekly-limit-remaining", name: "Weekly limit", used: 0.86)),
        ], contextFraction: nil, now: now)
        XCTAssertTrue(multiPool.isDual)
        XCTAssertEqual(multiPool.outerRing?.fraction, 0.65)
        XCTAssertEqual(multiPool.innerRing?.fraction, 0.86)
        XCTAssertEqual(multiPool.labelText, "86%")
        XCTAssertEqual(multiPool.primaryTone, .low)

        // Expired text-only meter with a reset timestamp (even with stale isReached) never synthesizes a 0% plan ring.
        let expiredTextOnly = RemoteUsageIndicator.make(limits: [
            group("codex", "Plan", .init(id: "credits", name: "Credits", text: "$12.00 left", resetsAt: now.addingTimeInterval(-60)))
        ], contextFraction: 0.33, now: now)
        XCTAssertEqual(expiredTextOnly.mode, .context(fraction: 0.33))
        XCTAssertEqual(expiredTextOnly.labelText, "33%")
        XCTAssertEqual(expiredTextOnly.accessibilityValue, "33% full")
        let expiredReachedTextOnly = RemoteUsageIndicator.make(limits: [
            group("codex", "Plan", .init(id: "credits", name: "Credits", used: nil, text: "$0.00 left", resetsAt: now.addingTimeInterval(-60), isReached: true))
        ], contextFraction: 0.33, now: now)
        XCTAssertEqual(expiredReachedTextOnly.mode, .context(fraction: 0.33))
        XCTAssertEqual(expiredReachedTextOnly.labelText, "33%")
        XCTAssertEqual(expiredReachedTextOnly.accessibilityValue, "33% full")
        XCTAssertNil(RemoteUsageIndicator.nextReset(in: [
            group("codex", "Plan", .init(id: "credits", name: "Credits", text: "$12.00 left", resetsAt: now.addingTimeInterval(3600)))
        ], after: now))

        // Mixed window types: calm monthly keeps twin rings; warning/reached monthly overrides to stay visible.
        let calmMonthly = RemoteUsageIndicator.make(limits: [
            group("go", "Go plan",
                  .init(id: "rolling", name: "5-hour limit", used: 0.28),
                  .init(id: "weekly", name: "Weekly limit", used: 0.64),
                  .init(id: "monthly", name: "Monthly limit", used: 0.40))
        ], contextFraction: 0.1, now: now)
        XCTAssertTrue(calmMonthly.isDual)
        XCTAssertEqual(calmMonthly.labelText, "28%")

        let reachedMonthlyDual = RemoteUsageIndicator.make(limits: [
            group("go", "Go plan",
                  .init(id: "rolling", name: "5-hour limit", used: 0.20),
                  .init(id: "weekly", name: "Weekly limit", used: 0.30),
                  .init(id: "monthly", name: "Monthly limit", used: 1.0, isReached: true))
        ], contextFraction: 0.1, now: now)
        XCTAssertFalse(reachedMonthlyDual.isDual)
        XCTAssertEqual(reachedMonthlyDual.primaryTone, .out)
        XCTAssertEqual(reachedMonthlyDual.labelText, "100%")
        XCTAssertEqual(reachedMonthlyDual.accessibilityValue, "Monthly 100%")

        let warnMonthlySingle = RemoteUsageIndicator.make(limits: [
            group("go", "Go plan",
                  .init(id: "rolling", name: "5-hour limit", used: 0.20),
                  .init(id: "monthly", name: "Monthly limit", used: 0.92))
        ], contextFraction: 0.1, now: now)
        XCTAssertFalse(warnMonthlySingle.isDual)
        XCTAssertEqual(warnMonthlySingle.primaryTone, .low)
        XCTAssertEqual(warnMonthlySingle.labelText, "92%")
        XCTAssertEqual(warnMonthlySingle.accessibilityValue, "Monthly 92%")

        // Reached inner weekly window overrides a non-reached outer 5-hour window at 99% (both numeric-reached and nil-used).
        let numericReachedWeekly = RemoteUsageIndicator.make(limits: [
            group("plan", "Plan",
                  .init(id: "five_hour", name: "5-hour limit", used: 0.99),
                  .init(id: "seven_day", name: "Weekly limit", used: 0.40, isReached: true))
        ], contextFraction: nil, now: now)
        XCTAssertTrue(numericReachedWeekly.isDual)
        XCTAssertEqual(numericReachedWeekly.primaryFraction, 0.40)
        XCTAssertEqual(numericReachedWeekly.primaryTone, .out)
        XCTAssertEqual(numericReachedWeekly.labelText, "40%")
        XCTAssertEqual(numericReachedWeekly.accessibilityValue, "5-hour 99%, weekly limit reached")

        let nilReachedWeekly = RemoteUsageIndicator.make(limits: [
            group("plan", "Plan",
                  .init(id: "five_hour", name: "5-hour limit", used: 0.99),
                  .init(id: "seven_day", name: "Weekly limit", used: nil, isReached: true))
        ], contextFraction: nil, now: now)
        XCTAssertTrue(nilReachedWeekly.isDual)
        XCTAssertEqual(nilReachedWeekly.primaryFraction, 1.0)
        XCTAssertEqual(nilReachedWeekly.primaryTone, .out)
        XCTAssertEqual(nilReachedWeekly.labelText, "100%")
        XCTAssertEqual(nilReachedWeekly.accessibilityValue, "5-hour 99%, weekly 100%")

        // nextReset returns earliest future reset among numeric/reached meters only.
        let earlier = now.addingTimeInterval(300)
        let later = now.addingTimeInterval(3600)
        XCTAssertEqual(RemoteUsageIndicator.nextReset(in: [
            group("plan", "Plan",
                  .init(id: "credits", name: "Credits", text: "$5 left", resetsAt: now.addingTimeInterval(30)),
                  .init(id: "past", name: "5-hour limit", used: 0.2, resetsAt: now.addingTimeInterval(-10)),
                  .init(id: "later", name: "Weekly limit", used: 0.5, resetsAt: later),
                  .init(id: "earlier", name: "5-hour limit", used: 0.8, resetsAt: earlier))
        ], after: now), earlier)
    }

    @MainActor func testHowFullAChatIs() async {
        let mac = FakeMac(), link = known(mac)
        mac[\.usage] = []
        link.wake()
        await wait("on") { link.isFresh }
        link.watch(chat)
        var usage = RemoteUsage(agent: "claude", chat: chat, full: 0.42)
        usage.reply = .init(total: 90_000, cacheRead: 80_000, newInput: 4_000, answer: 6_000)
        usage.atRates = "$4.82"
        mac.send(.usage(usage))
        await wait("full") { link.fullness(of: chat) == 0.42 }
        XCTAssertNil(link.usage(of: "claude"), "that is the chat\u{2019}s, not the plan\u{2019}s")
        XCTAssertEqual(link.usage(ofChat: chat), usage)
        link.unwatch(chat)
        XCTAssertNil(link.fullness(of: chat))
        XCTAssertNil(link.usage(ofChat: chat))
        mac.send(.usage(RemoteUsage(agent: "claude", chat: chat, full: 0.5)))
        mac.send(.usage(limits("claude", 0.1)))
        await wait("the next one") { link.usage(of: "claude") != nil }
        XCTAssertNil(link.fullness(of: chat), "nobody looks at it any more")
    }

    /// Nobody had chatted with it there yet: that Mac asks the agent now.
    @MainActor func testWhatAnAgentOffersMayStillBeComing() async {
        let mac = FakeMac(), link = known(mac)
        mac[\.agents] = [RemoteAgent(kind: "claude", name: "Claude Code"), RemoteAgent(kind: "codex", name: "Codex")]
        mac[\.options] = [:]
        link.wake()
        await wait("on") { link.isFresh }
        XCTAssertFalse(link.looksForOptions(of: "claude"))
        for agent in ["claude", "codex"] { mac.send(.options(RemoteOptions(agent: agent, options: [], isComing: true))) }
        await wait("coming") { link.looksForOptions(of: "claude") && link.looksForOptions(of: "codex") }
        XCTAssertNil(link.options(for: "claude"))
        mac.send(.options(RemoteOptions(agent: "claude", options: offered())))
        await wait("there") { link.options(for: "claude") != nil }
        XCTAssertFalse(link.looksForOptions(of: "claude"))
        link.sleep()
        XCTAssertFalse(link.looksForOptions(of: "codex"), "nobody is asking now")
        link.wake()
        await wait("on again") { link.isFresh }
        XCTAssertFalse(link.looksForOptions(of: "codex"))
    }

    // MARK: What sticks with Aere

    private func note(_ file: String, _ name: String) -> RemoteNote { RemoteNote(file: file, name: name, line: name + ".", by: "Saved by Codex") }

    /// They come while somebody looks at them, also over a line that was made anew, and stay on that Mac.
    @MainActor func testNotesComeWhileTheyAreOnScreen() async throws {
        let mac = FakeMac(), link = known(mac), owner = UUID()
        mac[\.notes] = RemoteNotes(isOn: true, groups: [.init(id: owner, notes: [note("bike.md", "Bike"), note("garden.md", "Garden")])])
        mac[\.noteTexts] = ["bike.md": "Rear light is a 5 lux."]
        func asked(_ follows: Bool) -> Int { mac.requests.filter { $0 == .notes(follows) }.count }
        XCTAssertFalse(link.keepsNotes)
        let page = Task { await link.followNotes() }
        await wait("the page is there") { link.notePages == 1 }
        link.wake()
        await wait("notes") { link.shownNotes?.count == 2 }
        XCTAssertEqual(asked(true), 1)
        let other = Task { await link.followNotes() }
        await wait("two pages") { link.notePages == 2 }
        XCTAssertEqual(asked(true), 1, "asked once for both")
        mac.drop()
        await wait("asked again") { asked(true) == 2 }

        let text = await link.text(of: "bike.md", owner: owner), gone = await link.text(of: "old.md", owner: owner)
        XCTAssertEqual(text, .text("Rear light is a 5 lux."))
        XCTAssertEqual(gone, .gone)
        mac[\.isMute] = true
        let silent = await link.text(of: "bike.md", owner: owner)
        XCTAssertEqual(silent, .noAnswer)
        mac[\.isMute] = false

        page.cancel()
        await wait("one page") { link.notePages == 1 }
        XCTAssertEqual(asked(false), 0)
        other.cancel()
        await wait("left") { asked(false) == 1 }
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(link.kept), as: UTF8.self).contains("Garden"), "nothing of them is kept on the phone")
    }

    @MainActor func testANoteThatDidntArriveIsntLost() async {
        let mac = FakeMac(), link = known(mac), owner = UUID()
        mac[\.notes] = RemoteNotes(isOn: true, groups: [.init(id: owner, notes: [note("bike.md", "Bike")])])
        link.wake()
        await wait("on") { link.isFresh && link.keepsNotes }
        link.save(PhoneNoteDraft(owner: owner, name: " ", text: "\n"))
        var draft = PhoneNoteDraft(owner: owner, file: "bike.md", name: "Bike", text: "A long story")
        mac[\.refusal] = "That note is too long. Split it into two."
        link.save(draft)
        XCTAssertEqual(link.unsavedNotes, [draft], "on its way")
        await wait("refused") { link.unsavedNotes.first?.problem == "That note is too long. Split it into two." }
        XCTAssertEqual(link.unsavedNotes.first?.text, "A long story")
        draft.text = "Short"
        link.save(draft)
        await wait("saved") { mac.requests.contains { if case .changeNote(_, .save(owner, "bike.md", "Bike", "Short", _)) = $0 { true } else { false } } }
        await wait("there") { link.unsavedNotes.isEmpty }
        XCTAssertEqual(mac.requests.filter { if case .changeNote = $0 { true } else { false } }.count, 2, "an empty one goes nowhere")
    }

    /// The Mac's newer one is only replaced once the person said so, whatever else went wrong before.
    @MainActor func testANoteChangedOnTheMacIsntReplacedUnasked() async {
        let mac = FakeMac(), link = known(mac), owner = UUID()
        mac[\.notes] = RemoteNotes(isOn: true, groups: [.init(id: owner, notes: [note("bike.md", "Bike")])])
        link.wake()
        await wait("on") { link.isFresh && link.keepsNotes }
        func sent() -> [String?] { mac.requests.compactMap { if case .changeNote(_, .save(_, _, _, _, let was)) = $0 { .some(was) } else { nil } } }
        var draft = PhoneNoteDraft(owner: owner, file: "bike.md", name: "Bike", text: "One")
        draft.was = "Old"
        mac[\.refusal] = "Not now."
        link.save(draft)
        await wait("refused") { link.unsavedNotes.first?.problem == "Not now." }
        XCTAssertEqual(link.unsavedNotes.first?.was, "Old", "it still says what it was written over")
        XCTAssertEqual(link.unsavedNotes.first?.isInConflict, false)

        // Written on: what is there now may be what was sent before.
        draft.text = "Two"
        mac[\.refusal] = RemoteNoteChange.changedMeanwhile
        link.save(draft)
        await wait("there") { link.unsavedNotes.isEmpty }
        XCTAssertEqual(sent(), ["Old", "Old", "One"])

        // Somebody else's.
        var other = PhoneNoteDraft(owner: owner, file: "bike.md", name: "Bike", text: "Three")
        other.was = "Two"
        mac[\.refusal] = RemoteNoteChange.changedMeanwhile
        link.save(other)
        await wait("in conflict") { link.unsavedNotes.first?.isInConflict == true }
        XCTAssertEqual(sent().count, 4)
        other = link.unsavedNotes[0]
        other.text = "Four"
        link.hold(other)
        XCTAssertEqual(link.unsavedNotes, [other])
        XCTAssertEqual(sent().count, 4, "not sent")
    }

    @MainActor func testADeletedNoteIsGoneAtOnceAndBackIfRefused() async {
        let mac = FakeMac(), link = known(mac), owner = UUID(), both = [note("bike.md", "Bike"), note("garden.md", "Garden")]
        mac[\.notes] = RemoteNotes(isOn: true, groups: [.init(id: owner, notes: both)])
        link.wake()
        let page = Task { await link.followNotes() }
        defer { page.cancel() }
        await wait("notes") { link.shownNotes?.count == 2 }
        mac[\.refusal] = "Not now."
        var problem: String?
        let deleting = Task { problem = await link.deleteNote("bike.md", owner: owner) }
        // One turn of the main actor: the answer takes the way over the line.
        await Task.yield()
        XCTAssertEqual(link.shownNotes?.count, 1, "gone at once")
        await deleting.value
        XCTAssertEqual(problem, "Not now.")
        XCTAssertEqual(link.shownNotes?.count, 2)
    }

    /// An agent that is signed out isn't in that Mac's list. Another one is enough to go on from its chat.
    @MainActor func testAChatOfASignedOutAgentGoesOnWithTheOnlyOtherOne() async {
        for (only, may) in [("codex", true), ("claude", false)] {
            let mac = FakeMac(), link = known(mac), old = plain("Trip")
            mac[\.plain] = [old]
            mac[\.agents] = [RemoteAgent(kind: only, name: only)]
            mac[\.switchesAgents] = true
            mac[\.chats] = [old.id: RemoteChat(id: old.id, project: RemoteWire.noProject, revision: 1, state: RemoteChatState(title: "Trip", agent: "claude", agentName: "Claude Code", status: "resting"), entries: [])]
            link.wake()
            link.watch(old.id)
            await wait("the chat") { link.chats[old.id] != nil && link.isFresh && link.agents?.count == 1 }
            XCTAssertEqual(link.mayGoOn(from: old.id), may, only)
            mac[\.refusal] = "Claude Code isn't set up on that Mac any more."
            link.send("Go on", project: RemoteWire.noProject, chat: old.id)
            XCTAssertFalse(link.mayGoOn(from: old.id), "a message is on its way")
            await wait("refused") { link.undelivered.count == 1 }
            XCTAssertEqual(link.mayGoOn(from: old.id), may, only)
            link.sleep()
            XCTAssertFalse(link.mayGoOn(from: old.id))
            XCTAssertEqual(link.couldGoOn(from: old.id), may, "the box stays as it is while the line is down")
        }
    }

    /// Only where that Mac can, and while nothing runs there. How it was to start is kept like the rest of a new chat's.
    @MainActor func testAChatGoesOnWithAnotherAgent() async {
        let mac = FakeMac(), link = known(mac), old = plain("Trip")
        mac[\.plain] = [old]
        mac[\.agents] = [RemoteAgent(kind: "claude", name: "Claude Code"), RemoteAgent(kind: "codex", name: "Codex")]
        var chat = RemoteChat(id: old.id, project: RemoteWire.noProject, revision: 1, state: RemoteChatState(title: "Trip", agent: "claude", agentName: "Claude Code"), entries: [])
        mac[\.chats] = [old.id: chat]
        link.wake()
        link.watch(old.id)
        await wait("the chat") { link.chats[old.id] != nil && link.isFresh }
        XCTAssertFalse(link.mayGoOn(from: old.id), "an older Aere")
        link.sleep()
        mac[\.switchesAgents] = true
        chat.state.status = "working"
        chat.revision = 2
        mac[\.chats] = [old.id: chat]
        link.wake()
        await wait("at work") { link.isFresh && link.chats[old.id]?.state.status == "working" }
        XCTAssertFalse(link.mayGoOn(from: old.id))
        chat.state.status = "ready"
        chat.revision = 3
        mac.send(.chat(chat))
        await wait("done") { link.mayGoOn(from: old.id) }

        mac[\.refusal] = "Not now."
        let new = link.startChat(agent: "codex", text: "Go on", picks: ["model": "small"], goesOnFrom: old.id)
        XCTAssertEqual(link.thread(new)?.title, "Trip", "it keeps the name from the start")
        XCTAssertEqual(link.earlier(of: new)?.agentName, old.agentName)
        func starts() -> Int { mac.requests.filter { if case .newChat(_, new, nil, "codex", "Go on", RemoteChatSetup(picks: ["model": "small"], goesOnFrom: old.id), nil, nil) = $0 { true } else { false } }.count }
        await wait("refused") { link.undelivered.count == 1 }
        link.sendAgain(link.undelivered[0].id)
        await wait("the same start") { starts() == 2 && link.undelivered.isEmpty }

        // Refused again, and the earlier chat was deleted there: changed, it starts by itself with the same agent.
        mac[\.refusal] = "That chat isn't there any more."
        let alone = link.startChat(agent: "codex", text: "And on", picks: ["model": "small"], goesOnFrom: old.id)
        await wait("refused once more") { link.undelivered.count == 1 }
        XCTAssertTrue(link.isThere(old.id))
        mac.send(.projects(RemoteProjects([], capabilities: [.takesPicks, .switchesAgents], agents: mac[\.agents], chats: [])))
        await wait("deleted") { !link.isThere(old.id) }
        link.edit(link.undelivered[0].id)
        XCTAssertEqual(link.draft(project: RemoteWire.noProject, chat: alone), "And on")
        XCTAssertEqual(link.start(of: alone), PhoneLink.Start(agent: "codex", folder: nil, setup: RemoteChatSetup(picks: ["model": "small"])))
    }

    /// A project's thread and its coordinator stay the chats they are: the message says who goes on with it, also when it is sent again.
    @MainActor func testAProjectsChatGoesOnWithAnotherAgent() async throws {
        let mac = FakeMac(), link = known(mac), home = site(), thread = try XCTUnwrap(home.threads.first), codex = RemoteNextAgent(agent: "codex", picks: ["mode": "auto"])
        mac[\.projects] = [home]
        mac[\.switchesAgents] = true
        mac[\.options] = [:]
        mac[\.agents] = [RemoteAgent(kind: "claude", name: "Claude Code"), RemoteAgent(kind: "codex", name: "Codex")]
        var chat = RemoteChat(id: thread.id, project: home.id, revision: 1, state: RemoteChatState(title: "Footer", agent: "claude", agentName: "Claude Code", status: "resting"), entries: [])
        mac[\.chats] = [thread.id: chat]
        link.wake()
        link.watch(thread.id)
        await wait("the chat") { link.chats[thread.id] != nil && link.isFresh }
        XCTAssertFalse(link.mayGoOn(from: thread.id), "an Aere that does it only outside projects")
        link.sleep()
        mac[\.switchesProjectAgents] = true
        link.wake()
        await wait("it can") { link.mayGoOn(from: thread.id) }
        mac.send(.options(RemoteOptions(agent: "claude", chat: thread.id, options: [RemoteOption(id: "model", name: "Model", kind: "model", value: "a", choices: [.init(value: "a", name: "A")])])))
        mac.send(.commands(RemoteAgentCommands(agent: "claude", chat: thread.id, commands: [RemoteAgentCommand(name: "compact")])))
        await wait("its options") { link.options(in: thread.id) != nil && link.commands(in: thread.id).map(\.name) == ["compact"] }

        func sent() -> [String] { mac.requests.compactMap { if case .send(_, home.id, thread.id, let text, _, let next, _, _) = $0 { "\(next?.agent ?? "its own"): \(text)" } else { nil } } }
        mac[\.refusal] = "Not now."
        link.send("Go on", project: home.id, chat: thread.id, next: codex)
        XCTAssertEqual(link.nextAgent(in: thread.id), codex)
        XCTAssertFalse(link.mayGoOn(from: thread.id), "on its way")
        XCTAssertNil(link.options(in: thread.id), "the other one's")
        XCTAssertEqual(link.commands(in: thread.id).map(\.name), [], "and so were those")
        await wait("refused") { link.undelivered.count == 1 }
        XCTAssertNotNil(link.options(in: thread.id))
        XCTAssertNil(link.nextAgent(in: thread.id), "it is still the other one's")
        XCTAssertEqual(try JSONDecoder().decode(PhoneLink.Outgoing.self, from: JSONEncoder().encode(link.undelivered[0])).next, codex, "kept with the app closed")
        mac[\.isMute] = true
        link.sendAgain(link.undelivered[0].id)
        // Written behind it: for the same agent.
        link.send("And the header", project: home.id, chat: thread.id)
        await wait("both") { sent() == ["codex: Go on", "codex: Go on", "codex: And the header"] }

        (chat.revision, chat.state.agent, chat.state.agentName) = (2, "codex", "Codex")
        mac.send(.chat(chat))
        await wait("it has it") { link.nextAgent(in: thread.id) == nil && link.agent(of: thread.id) == "codex" }
        XCTAssertNil(link.options(in: thread.id), "those were the other one's")
        mac[\.isMute] = false
        link.send("Done?", project: home.id, chat: thread.id)
        await wait("like any other") { sent().last == "its own: Done?" }
        link.sleep()
    }

    @MainActor func testANewFolder() async {
        let mac = FakeMac(), link = known(mac)
        link.wake()
        await wait("on") { link.isFresh }
        XCTAssertFalse(link.makesFolders, "an Aere from before that")
        link.sleep()
        mac[\.makesFolders] = true
        link.wake()
        await wait("it can") { link.isFresh && link.makesFolders }
        let made = await link.makeFolder(" Garden\n shed/plans ", in: "/Users/me/code")
        XCTAssertNil(made.problem)
        XCTAssertEqual(made.path, "/Users/me/code/Garden shed-plans")
        XCTAssertTrue(mac.requests.contains { if case .project(_, .makeFolder("/Users/me/code/Garden shed-plans")) = $0 { true } else { false } })
        let nameless = await link.makeFolder("  ", in: "/Users/me/code")
        XCTAssertNotNil(nameless.problem)
        mac[\.refusal] = "There is already something called site."
        let taken = await link.makeFolder("site", in: "/Users/me/code")
        XCTAssertEqual(taken.problem, "There is already something called site.")
        link.sleep()
    }

    func testTheNoteOfTheAgentBefore() {
        var entry = RemoteEntry(id: 1, kind: "user", text: "Picking up from")
        XCTAssertNil(PhoneText.agentBefore(entry))
        entry.from = "your chat with Claude Code"
        XCTAssertEqual(PhoneText.agentBefore(entry), "Claude Code")
        entry.from = "the coordinator"
        XCTAssertNil(PhoneText.agentBefore(entry))

        // A thread handed on names itself there, the note its agent. With the person's message in it, it is that message.
        entry.from = "Fix the footer (hand-off)"
        entry.text = "Picking up from \"Fix the footer\" (Codex).\n\nWhat it was asked:\nFix it\n\n" + AgentPickUp.summary + "look there.\n\n" + AgentPickUp.carryOn
        XCTAssertEqual(PhoneText.agentBefore(entry), "Codex")
        XCTAssertEqual(PhoneText.pickUp(entry)?.asked, "Fix it")
        var other = entry
        other.from = "thread t3"
        XCTAssertNil(PhoneText.agentBefore(other), "another agent's words, not Aere's line")
        other = entry
        other.text += "\n\nAnd the header"
        XCTAssertNil(PhoneText.pickUp(other))
        entry.from = nil
        XCTAssertNil(PhoneText.agentBefore(entry), "the person's own words")

        // One after the other: each line has the agent that took over there.
        entry.from = "your chat with Codex"
        other = RemoteEntry(id: 2, kind: "user", text: "Picking up from \"Fix the footer\" (Claude Code).")
        other.from = "your chat with Claude Code"
        let all = [entry, RemoteEntry(id: 5, kind: "agent", text: "Done."), other]
        XCTAssertEqual(PhoneText.agentAfter(entry, in: all, now: "OpenCode"), "Claude Code")
        XCTAssertEqual(PhoneText.agentAfter(other, in: all, now: "OpenCode"), "OpenCode")
    }

    @MainActor func testBooleanAndExtraOptionsAreSentPickedAndKept() async throws {
        let mac = FakeMac(), keys = InMemoryPhoneKeys(), me = RemoteIdentity(), key = RemoteSSHKey()
        let keptMac = PhoneMac(mac.link)
        _ = keys.save(me.secret, as: "identity")
        _ = keys.save(key.secret, as: keptMac.keyName)
        mac[\.keys] = [key.publicLine]
        mac[\.allowed] = [me.id]

        let speed = RemoteOption(id: "service_tier", name: "Speed", kind: "model_config", value: "standard",
                                 choices: [.init(value: "standard", name: "Standard"), .init(value: "fast", name: "Fast")])
        let flag = RemoteOption(id: "web_search", name: "Web search", kind: "option", value: "false",
                                choices: [.init(value: "false", name: "Off"), .init(value: "true", name: "On")],
                                isBoolean: true, line: "Let the agent search the web")
        let emptyFlag = RemoteOption(id: "empty_flag", name: "Empty flag", kind: "option", value: "false",
                                     choices: [], isBoolean: true)
        XCTAssertTrue(flag.takes("true"))
        XCTAssertTrue(flag.takes("false"))
        XCTAssertFalse(flag.takes("maybe"))
        XCTAssertTrue(emptyFlag.takes("true"))
        XCTAssertFalse(RemotePhoneLimits.mayPick("true", for: emptyFlag), "fail-closed when choices are empty")

        let chat = UUID()
        let allOpts = [speed, flag]
        mac[\.options] = ["claude": allOpts]
        mac[\.chatOptions] = [chat: allOpts]
        mac[\.chats] = [chat: RemoteChat(id: chat, project: RemoteWire.noProject, revision: 1,
                                          state: RemoteChatState(title: "Test", agent: "claude", agentName: "Claude Code"), entries: [])]

        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        try JSONEncoder().encode([keptMac]).write(to: file)

        let macs = PhoneMacs(file: file, world: mac.world(keys))
        let link = macs.links[0]
        macs.wake()
        await wait("on") { link.isFresh && link.options(for: "claude")?.count == 2 }
        link.watch(chat)
        await wait("chat options") { link.options(in: chat)?.count == 2 }

        link.pick("fast", for: "service_tier", in: chat)
        link.pick("true", for: "web_search", in: chat)
        await wait("picked") {
            link.options(in: chat)?.first { $0.id == "service_tier" }?.value == "fast"
                && link.options(in: chat)?.first { $0.id == "web_search" }?.value == "true"
        }
        XCTAssertTrue(mac.requests.contains { if case .option(_, chat, "service_tier", "fast", _) = $0 { true } else { false } })
        XCTAssertTrue(mac.requests.contains { if case .option(_, chat, "web_search", "true", _) = $0 { true } else { false } })

        // Short non-core and boolean options survive persistence across relaunch.
        macs.sleep()
        let again = PhoneMacs(file: file, world: mac.world(keys))
        let restored = again.links[0].options(for: "claude")
        XCTAssertEqual(restored?.first { $0.id == "service_tier" }?.kind, "model_config")
        XCTAssertEqual(restored?.first { $0.id == "web_search" }?.isBoolean, true)
        XCTAssertEqual(restored?.first { $0.id == "web_search" }?.line, "Let the agent search the web")
    }

    @MainActor func testUsageSessionAndProjectTokenTotalsRollup() async throws {
        let projectA = UUID(), projectB = UUID(), chatID = UUID()
        let totalsA = RemoteUsage.TokenTotals(total: 120_000, input: 10_000, output: 10_000, cacheRead: 100_000,
                                              byModel: [.init(agent: "claude", model: "Sonnet", total: 120_000, input: 10_000, output: 10_000, cacheRead: 100_000)])
        let totalsB = RemoteUsage.TokenTotals(total: 30_000, input: 5_000, output: 5_000, cacheRead: 20_000, unreportedTurns: 1,
                                              byModel: [.init(agent: "opencode", model: "Go", total: 30_000, input: 5_000, output: 5_000, cacheRead: 20_000)])
        let sum = RemoteUsage.TokenTotals.sum([totalsA, totalsB])
        XCTAssertEqual(sum.total, 150_000)
        XCTAssertEqual(sum.input, 15_000)
        XCTAssertEqual(sum.output, 15_000)
        XCTAssertEqual(sum.cacheRead, 120_000)
        XCTAssertEqual(sum.unreportedTurns, 1)
        XCTAssertNil(totalsA.unreportedNote)
        XCTAssertEqual(totalsA.compactValue, "120k")
        XCTAssertEqual(totalsB.compactValue, "30k \u{B7} 1 turn unreported")

        let mac = FakeMac(), keys = InMemoryPhoneKeys(), link = known(mac, keys: keys)
        let projA = RemoteProject(id: projectA, name: "Alpha", tokenTotals: totalsA)
        let projB = RemoteProject(id: projectB, name: "Beta", tokenTotals: totalsB)
        var chatUsage = RemoteUsage(agent: "claude", chat: chatID, full: 0.4)
        chatUsage.sessionTokens = totalsA
        chatUsage.projectTokens = totalsA
        mac[\.projects] = [projA, projB]
        link.wake()
        await wait("connected") { link.isFresh && link.projects.count == 2 }
        mac.send(.usage(chatUsage))
        let persisted = try JSONDecoder().decode(PhoneMac.self, from: JSONEncoder().encode(link.kept))
        XCTAssertEqual(persisted.projects.first { $0.id == projectA }?.tokenTotals, totalsA)
        XCTAssertEqual(persisted.projects.first { $0.id == projectB }?.tokenTotals, totalsB)
        XCTAssertEqual(RemoteUsage.TokenTotals.sum(persisted.projects.compactMap(\.tokenTotals)).total, 150_000)
    }

    @MainActor func testUnwatchPreservesPendingAskForLastWatcherOnly() async {
        let mac = FakeMac(), link = known(mac)
        func chatWithAsk(_ id: String?) -> RemoteChat {
            var snapshot = talk(1)
            snapshot.state.ask = id.map { question($0) }
            return snapshot
        }
        func sentAskedIDs() -> [String?] {
            mac.requests.compactMap {
                if case .send(_, _, let to, _, _, _, let asked, _) = $0, to == chat { return asked }
                return nil
            }
        }

        mac[\.chats] = [chat: chatWithAsk("q1")]
        link.wake()
        link.watch(chat)
        link.watch(chat)
        await wait("q1 loaded") { link.chats[self.chat]?.state.ask?.id == "q1" }

        // First unwatch leaves one watcher active, so a newer snapshot still replaces the pending ask before final unwatch.
        link.unwatch(chat)
        mac[\.chats] = [chat: chatWithAsk("q2")]
        mac.send(.chat(chatWithAsk("q2")))
        await wait("q2 loaded") { link.chats[self.chat]?.state.ask?.id == "q2" }

        link.unwatch(chat)
        link.send("hello after leave", project: project, chat: chat)
        await wait("first send arrived") { sentAskedIDs().count == 1 }
        XCTAssertEqual(sentAskedIDs().last ?? nil, "q2")

        // Leaving a chat with no pending ask must record the empty sentinel rather than retaining an older question ID.
        mac[\.chats] = [chat: chatWithAsk(nil)]
        link.watch(chat)
        await wait("ask cleared") { link.chats[self.chat] != nil && link.chats[self.chat]?.state.ask == nil }
        link.unwatch(chat)
        link.send("hello no ask", project: project, chat: chat)
        await wait("second send arrived") { sentAskedIDs().count == 2 }
        XCTAssertEqual(sentAskedIDs().last ?? nil, "")
    }

    /// Offline design changes survive termination, deduplicate by change id on reload, replay once on reconnect, and clear after ack.
    @MainActor func testKeptDesignChangesPersistDeduplicateAndReplayAfterReload() async throws {
        let mac = FakeMac(), keys = InMemoryPhoneKeys(), me = RemoteIdentity(), key = RemoteSSHKey()
        let keptMac = PhoneMac(mac.link)
        _ = keys.save(me.secret, as: "identity")
        _ = keys.save(key.secret, as: keptMac.keyName)
        mac[\.keys] = [key.publicLine]
        mac[\.allowed] = [me.id]
        mac[\.projects] = [RemoteProject(id: project, name: "Site", folderLine: "", needsYou: 0, coordinator: nil, threads: [])]
        (mac[\.showsArtifacts], mac[\.listsArtifacts], mac[\.changesDesigns]) = (true, true, true)
        mac[\.reachable] = false

        let sketch = UUID(), stem = UUID().uuidString
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(stem).json")
        let changesFile = FileManager.default.temporaryDirectory.appendingPathComponent("\(stem)-design-changes.json")
        defer {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: changesFile)
        }
        try JSONEncoder().encode([keptMac]).write(to: file)

        let first = PhoneMacs(file: file, world: mac.world(keys))
        first.links[0].keep(RemoteDesignEdit.Change(design: #"{"offline":true}"#), of: sketch, in: project)
        await first.flushKeptChanges()
        first.sleep()
        await first.flushKeptChanges()

        // A repeated entry on disk (same change id) is restored once, not replayed twice.
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        decoder.dateDecodingStrategy = .secondsSince1970
        var saved = try decoder.decode([KeptDesignChange].self, from: Data(contentsOf: changesFile))
        saved.append(try XCTUnwrap(saved.first))
        try encoder.encode(saved).write(to: changesFile)

        mac[\.reachable] = true
        let second = PhoneMacs(file: file, world: mac.world(keys))
        XCTAssertEqual(second.links[0].allKeptChanges.count, 1, "duplicate change id restored once")
        let changeID = try XCTUnwrap(second.links[0].allKeptChanges.first?.change.id)
        let expectedProject = project
        let isReplay: (RemoteRequest) -> Bool = { request in
            guard case .artifactEdit(_, let project, let artifact, .design(.change(let change))) = request else { return false }
            return project == expectedProject && artifact == sketch && change.id == changeID && change.design == #"{"offline":true}"#
        }
        second.wake()
        await wait("replayed once and acknowledged") {
            mac.requests.contains(where: isReplay) && !FileManager.default.fileExists(atPath: changesFile.path)
        }
        XCTAssertEqual(mac.requests.filter(isReplay).count, 1)
        XCTAssertTrue(second.links[0].allKeptChanges.isEmpty, "cleared once the Mac acknowledged it")
        second.sleep()
        await second.flushKeptChanges()
    }

    /// An empty (truncated) store does not block new offline edits; the damaged file is backed up and the new edit survives reload.
    @MainActor func testKeptDesignChangesRecoverFromEmptyStore() async throws {
        let mac = FakeMac(), keys = InMemoryPhoneKeys(), me = RemoteIdentity(), key = RemoteSSHKey()
        let keptMac = PhoneMac(mac.link)
        _ = keys.save(me.secret, as: "identity")
        _ = keys.save(key.secret, as: keptMac.keyName)
        mac[\.keys] = [key.publicLine]
        mac[\.allowed] = [me.id]
        mac[\.projects] = [RemoteProject(id: project, name: "Site", folderLine: "", needsYou: 0, coordinator: nil, threads: [])]
        (mac[\.showsArtifacts], mac[\.listsArtifacts], mac[\.changesDesigns]) = (true, true, true)
        mac[\.reachable] = false

        let sketch = UUID(), stem = UUID().uuidString
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(stem).json")
        let changesFile = FileManager.default.temporaryDirectory.appendingPathComponent("\(stem)-design-changes.json")
        let backupFile = FileManager.default.temporaryDirectory.appendingPathComponent("\(stem)-design-changes.corrupt.json")
        defer {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: changesFile)
            try? FileManager.default.removeItem(at: backupFile)
        }
        try JSONEncoder().encode([keptMac]).write(to: file)
        try Data().write(to: changesFile)

        let first = PhoneMacs(file: file, world: mac.world(keys))
        XCTAssertTrue(first.links[0].allKeptChanges.isEmpty)
        first.links[0].keep(RemoteDesignEdit.Change(design: #"{"afterEmpty":true}"#), of: sketch, in: project)
        await first.flushKeptChanges()
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupFile.path), "empty store backed up before recovery")

        let reloaded = PhoneMacs(file: file, world: mac.world(keys))
        XCTAssertEqual(reloaded.links[0].allKeptChanges.count, 1)
        XCTAssertEqual(reloaded.links[0].allKeptChanges.first?.change.design, #"{"afterEmpty":true}"#)
        XCTAssertTrue(try Data(contentsOf: backupFile).isEmpty, "the empty store was backed up")
        reloaded.sleep()
        await reloaded.flushKeptChanges()
    }
}

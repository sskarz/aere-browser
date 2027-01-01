//
//  RemoteKitUnitTests.swift
//  Aere BrowserUnitTests
//
//  (Your Machines, step 1) The parts of opening another Mac's projects that need no app: the wire's lines, keeping a chat
//  the same on both sides, the handshake with its six digits, the ssh command, and what ssh's errors mean.
//

@testable import AereAgentKit
import Foundation
import XCTest

final class RemoteWireUnitTests: XCTestCase {
    func testLinesComeBackAsTheyWere() throws {
        let chat = UUID(), project = UUID()
        let requests: [RemoteRequest] = [
            .watch(chat: chat, have: nil), .watch(chat: chat, have: nil, most: 40), .watch(chat: chat, have: RemoteMark(stream: "s", revision: 4)), .unwatch(chat: chat), .seen(chat: chat), .send(id: "1", project: project, chat: nil, text: "Hi\nthere / \"you\""),
            .stop(id: "2", chat: chat), .answer(id: "3", chat: chat, request: "r", option: nil, words: ["a", "b"]),
            .card(id: "4", chat: chat, card: UUID(), action: "start.0", words: nil), .ping,
            .port(stream: 3, .open(port: 3_000)), .port(stream: 3, .bytes(Data([0, 10, 255]))), .port(stream: 3, .took(3)),
            .port(stream: 3, .shut(problem: nil)), .port(stream: 3, .shut(problem: .nothingThere)),
            .offersBrowser(true), .browseWaits(id: "s", true), .browsed(id: "s", result: "{\"tabs\":[]}", error: nil, mayRead: true),
            .browsed(id: "s", result: nil, error: "{}", mayRead: false),
            .notes(true), .note(id: "8", owner: project, file: "units.md"), .changeNote(id: "9", .save(owner: project, file: nil, name: "", text: "Metric.")),
            .changeNote(id: "10", .delete(owner: project, file: "units.md")), .changeNote(id: "11", .putBack(owner: project, file: "units.md")), .changeNote(id: "12", .remember(false)),
            .newChat(id: "13", chat: chat, folder: nil, agent: "codex", text: "Go on", setup: RemoteChatSetup(goesOnFrom: UUID())),
            .newChat(id: "20", chat: chat, folder: "~/code/app", agent: "codex", text: "Go on", setup: RemoteChatSetup(ownCopy: true, folders: [RemoteChatFolder(path: "/a/b", name: "b", ownCopy: false)])),
            .chatFolder(id: "21", chat: chat, path: "/a/b c", .add), .chatFolder(id: "24", chat: chat, path: "/a/b c", .ownCopy(false)), .chatFolder(id: "25", chat: chat, path: "/a/b c", .remove),
            .project(id: "5", .add(folder: "~/code/app", name: nil, agent: "codex")), .project(id: "6", .rename(project: project, name: "Site")), .project(id: "7", .remove(project: project)),
            .send(id: "8", project: project, chat: chat, text: "Look", files: [chat, project]),
            .send(id: "14", project: project, chat: chat, text: "Go on", next: RemoteNextAgent(agent: "codex", picks: ["mode": "auto"])), .project(id: "15", .makeFolder(path: "~/code/new")),
            .option(id: "16", chat: chat, option: "mode", value: "bypass", isSure: true), .settings(true), .changeSetting(id: "17", .usual(agent: "codex", option: "mode", value: nil)),
            .changeSetting(id: "18", .usual(agent: "codex", option: "mode", value: "full", isSure: true)), .changeSetting(id: "19", .answersProjects(true)),
            .changeKey(id: "22", .put(agent: "opencode", service: "anthropic", key: "sk-ant-1", isSure: true)), .changeKey(id: "23", .remove(agent: "opencode", service: "local")),
            .file(id: "9", RemoteFilePart(file: chat, name: "a b.jpg", total: 5, from: 2, data: Data([0, 10, 255]))),
            .signIn(id: "10", run: chat, .start(agent: "claude")), .signIn(id: "11", run: chat, .pick("openai")), .signIn(id: "12", run: chat, .code("a#b")), .signIn(id: "13", run: chat, .stop),
            .plugins(agent: "claude"), .plugins(agent: nil), .changePlugin(id: "14", agent: "claude", item: "plugin/a@b", .turn(on: false)),
            .changePlugin(id: "15", agent: "codex", item: "plugin/a@b", .update(to: "2", knows: "Runs a script")), .changePlugin(id: "16", agent: "claude", item: "skill/c", .remove),
            .project(id: "17", .agentItem(project: project, item: "plugin/a", on: false)),
        ]
        for request in requests {
            let line = RemoteWire.line(request)
            XCTAssertFalse(line.contains(0x0A), "one request is one line")
            XCTAssertEqual(RemoteWire.read(RemoteRequest.self, from: line), request)
        }
        var state = RemoteChatState(title: "Fix export", agent: "claude", agentName: "Claude Code")
        state.folders = [RemoteChatFolder(path: "/a/b", name: "b", ownCopy: true, isFirst: true), RemoteChatFolder(path: "/c", name: "c", waits: true)]
        state.ask = RemoteAsk(id: "q", tool: RemoteTool(id: "t", title: "Run ls", kind: "execute", status: "pending"),
                              options: [.init(id: "a", name: "Allow", kind: "allow_once")],
                              question: AgentChatQuestion(text: "Which?", options: [.init(label: "A", detail: "first")]))
        let sent = RemoteNumbered(n: 7, event: .chat(RemoteChat(id: chat, project: project, revision: 1, state: state,
                                                                 entries: [RemoteEntry(id: 1, kind: "user", text: "é 👩‍👩‍👧")])))
        XCTAssertEqual(RemoteWire.read(RemoteNumbered.self, from: RemoteWire.line(sent)), sent)
        let signInSteps: [RemoteSignIn.Step] = [.starting, .choose([.init(id: "openai", name: "ChatGPT")]), .page(.init(address: URL(fileURLWithPath: "/"), code: "ABCD-1234")),
                                                .page(.init(address: URL(fileURLWithPath: "/"), takesCode: true, said: "No")), .checking, .done(account: nil), .otherAccount(was: nil, now: "b"), .failed("Why")]
        for event in [RemoteEvent.browse(id: "s", chat: chat, agent: "Claude Code", step: "{\"tool\":\"tabs\"}"), .stopBrowsing(id: "s"), .browsingDone(chat: chat), .browsingOpen(chats: [chat]), .file(id: "9", RemoteFileState(have: 5)), .file(id: "9", RemoteFileState(have: 0, problem: "Full")),
                      .notes(RemoteNotes(isOn: true, groups: [.init(id: project, name: "Work", notes: [RemoteNote(file: "units.md", name: "Units", line: "Metric.", by: "Saved by Codex", changed: Date(timeIntervalSince1970: 1_798_000_000))])])),
                      .plugins(RemotePlugins(agent: "claude", items: [.init(id: "plugin/a", group: .plugin, name: "A", picture: .init(.letter, key: "k"), isOn: true, newer: "2", removal: .init(isToTrash: true, others: ["Codex"]))])),
                      .kitPicture(key: "k", Data([0, 10, 255]), isWhole: false),
                      .settings(RemoteAgentSettings(agents: [.init(kind: "codex", name: "Codex", options: [], keepsOwnMode: true)], answersProjects: true)),
                      .settings(RemoteAgentSettings(agents: [.init(kind: "opencode", name: "OpenCode", options: [], keys: RemoteKeys(services: [.init(id: "local", name: "Ollama", shown: "http://127.0.0.1:11434", problem: "Not running", isAddress: true)], profile: "Work"))], answersProjects: false)),
                      .keyChanged(id: "9", RemoteKeyAnswer(problem: "Busy.", mayInsist: true)),
                      .note(id: "8", text: nil), .note(id: "8", text: "Metric.")] + signInSteps.map({ .signIn(RemoteSignIn(run: chat, agent: "claude", step: $0)) }) {
            let sent = RemoteNumbered(n: 8, event: event)
            XCTAssertEqual(RemoteWire.read(RemoteNumbered.self, from: RemoteWire.line(sent)), sent)
        }
    }

    /// An update that has to be asked about first travels as the words of a problem.
    func testWhatAnUpdateAsksIsNoProblem() {
        XCTAssertEqual(RemotePluginChange.asked(in: RemotePluginChange.asks("Runs a script\nTalks to a.example")), "Runs a script\nTalks to a.example")
        XCTAssertNil(RemotePluginChange.asked(in: "It couldn\u{2019}t be updated."))
        XCTAssertNil(RemotePluginChange.asked(in: nil))
        // What a newer Aere names and this one doesn't know.
        XCTAssertEqual(try? JSONDecoder().decode([RemoteKitGroup].self, from: Data(#"["skill","theme"]"#.utf8)), [.skill, .plugin])
        XCTAssertEqual(try? JSONDecoder().decode([RemoteKitPicture.Drawing].self, from: Data(#"["plug","hat"]"#.utf8)), [.plug, .letter])
    }

    /// Bug class: a key in a log, or in the words of a test that failed.
    func testAKeySaysNothingOfItself() {
        let request = RemoteRequest.changeKey(id: "1", .put(agent: "opencode", service: "anthropic", key: "sk-ant-secret", address: "http://a"))
        XCTAssertFalse("\(request) \(String(reflecting: request)) \(String(describing: Optional(request)))".contains("secret"))
        let keys = RemoteKeys(services: [.init(id: "a", name: "A", shown: "sk-\u{2026}1"), .init(id: "b", name: "B"), .init(id: "c", name: "C", isOnlyThere: true)])
        XCTAssertEqual([keys.kept.map(\.id), keys.offered.map(\.id)], [["a"], ["b"]])
    }

    /// Bug class: a press of the app from before a new part of it, which a newer Mac can't read.
    func testAPressFromBeforeIsStillRead() {
        let chat = UUID(), old = Data(#"{"option":{"id":"1","chat":"\#(chat.uuidString)","option":"mode","value":"plan"}}"#.utf8)
        XCTAssertEqual(RemoteWire.read(RemoteRequest.self, from: old), .option(id: "1", chat: chat, option: "mode", value: "plan"))
        XCTAssertFalse(String(decoding: RemoteWire.line(RemoteRequest.option(id: "1", chat: chat, option: "mode", value: "plan")), as: UTF8.self).contains("isSure"), "and an older Mac hears nothing new")
    }

    /// Bug class: an older host omits `macSharesAll`; newer clients decode nil cleanly without breaking.
    func testMacSharesAllIsOptionalAndRoundTrips() {
        let older = Data(#"{"projects":[]}"#.utf8)
        XCTAssertEqual(RemoteWire.read(RemoteProjects.self, from: older)?.capabilities.contains(.macSharesAll), false)
        let newer = RemoteProjects([], capabilities: [.macSharesAll])
        XCTAssertEqual(RemoteWire.read(RemoteProjects.self, from: RemoteWire.line(newer))?.capabilities.contains(.macSharesAll), true)
    }

    func testWhatANewerAereSaysIsSkippedNotAnError() {
        XCTAssertNil(RemoteWire.read(RemoteRequest.self, from: Data(#"{"dance":{"id":"1"}}"#.utf8)))
        let line = Data(#"{"n":4,"event":{"fireworks":{"count":3}}}"#.utf8)
        let read = RemoteWire.read(RemoteNumbered.self, from: line)
        XCTAssertEqual(read?.n, 4)
        XCTAssertNil(read?.event)
        // A known thing with a field more is still read.
        let more = Data(#"{"n":5,"event":{"done":{"id":"x","mood":"good"}}}"#.utf8)
        XCTAssertEqual(RemoteWire.read(RemoteNumbered.self, from: more)?.event, .done(id: "x", problem: nil))
    }

    func testAPressSentTwiceIsRemembered() {
        var presses = RemotePresses(limit: 2)
        XCTAssertTrue(presses.answer(to: "a") == nil)
        presses.note("a", problem: nil)
        presses.note("b", problem: "No.")
        XCTAssertEqual(presses.answer(to: "a"), .some(nil))
        XCTAssertEqual(presses.answer(to: "b"), .some("No."))
        presses.note("c", problem: nil)
        XCTAssertTrue(presses.answer(to: "a") == nil, "the oldest goes")
        XCTAssertTrue(presses.answer(to: "c") != nil)
    }
}

final class RemotePortUnitTests: XCTestCase {
    func testWhichAddressesMeanTheOtherMac() throws {
        func port(_ text: String) throws -> Int? { RemotePort.local(try XCTUnwrap(URL(string: text))) }
        XCTAssertEqual(try port("http://localhost:3000/a?b=c#d"), 3_000)
        XCTAssertEqual(try port("HTTP://LocalHost.:3000"), 3_000)
        XCTAssertEqual(try port("http://127.0.0.1:5173/"), 5_173)
        XCTAssertEqual(try port("http://0.0.0.0:8000"), 8_000)
        XCTAssertEqual(try port("http://[::1]:8080/x"), 8_080)
        XCTAssertEqual(try port("https://localhost/"), 443)
        XCTAssertNil(try port("http://localhost.example.com:3000"))
        XCTAssertNil(try port("http://example.com:3000"))
        XCTAssertNil(try port("http://192.168.1.4:3000"))
        XCTAssertNil(try port("ftp://localhost:3000"))
        XCTAssertFalse(RemotePort.isOpenToOthers(22))
        XCTAssertTrue(RemotePort.isOpenToOthers(3_000))
        XCTAssertFalse(RemotePort.isOpenToOthers(43_000), "a third Mac's site")
    }

    func testEverySpellingOfThisMacIsFound() throws {
        for text in ["http://localhost", "https://LOCALHOST.:3000", "http://app.localhost:3000", "http://127.0.0.1", "http://127.1:8080", "http://2130706433",
                     "http://0x7f.1", "http://0177.0.0.1", "http://0.0.0.0", "http://0", "http://[::1]:80", "http://[::]", "http://[::ffff:127.0.0.1]"] {
            XCTAssertTrue(RemotePort.isLoopback(try XCTUnwrap(URL(string: text))), text)
        }
        for text in ["http://example.com", "http://localhost.example.com", "http://192.168.1.4", "http://128.0.0.1", "http://[2001:db8::1]", "http://[::2]", "about:blank"] {
            XCTAssertFalse(RemotePort.isLoopback(try XCTUnwrap(URL(string: text))), text)
        }
    }

    func testWhatIsInTheSameNetworkIsFound() throws {
        for text in ["http://192.168.1.1", "http://10.0.0.7:8080", "http://172.16.4.2", "http://169.254.1.1", "http://100.101.3.4", "http://printer.local", "http://fritz.box.local.",
                     "http://router", "http://0xC0.0xA8.1.1", "http://[fe80::1]", "http://[fd12::3]", "http://[::ffff:192.168.0.1]"] {
            XCTAssertTrue(RemotePort.isNearby(try XCTUnwrap(URL(string: text))), text)
        }
        for text in ["http://example.com", "http://8.8.8.8", "http://172.32.0.1", "http://100.128.0.1", "http://local.example.com", "http://[2001:db8::1]", "about:blank"] {
            XCTAssertFalse(RemotePort.isNearby(try XCTUnwrap(URL(string: text))), text)
        }
    }

    func testAnAddressKeepsAllButItsPort() throws {
        let url = try XCTUnwrap(URL(string: "http://me:secret@0.0.0.0:3000/a%20b?next=http://localhost:3000/#top"))
        XCTAssertEqual(RemotePort.moved(url, to: 43_002)?.absoluteString, "http://localhost:43002/a%20b?next=http://localhost:3000/#top")
    }

    func testAFullStreamWaitsUntilItWasTaken() {
        var flow = RemotePortFlow()
        flow.sent(RemotePort.window - 1)
        XCTAssertTrue(flow.hasRoom)
        flow.sent(RemotePort.maxPiece)
        XCTAssertFalse(flow.hasRoom)
        flow.took(-5)
        XCTAssertFalse(flow.hasRoom, "a wrong count frees nothing")
        flow.took(RemotePort.maxPiece)
        XCTAssertTrue(flow.hasRoom)
        flow.took(.max)
        flow.sent(RemotePort.window)
        XCTAssertFalse(flow.hasRoom, "nor does one that is too high give more later")
    }

    func testAnOlderAereSaysNothingAboutItsSites() {
        XCTAssertEqual(RemoteWire.read(RemoteProjects.self, from: Data(#"{"projects":[]}"#.utf8))?.capabilities.contains(.opensPorts), false)
        let newer = Data(#"{"n":1,"event":{"port":{"stream":2,"_1":{"shut":{"problem":"tooHot"}}}}}"#.utf8)
        XCTAssertEqual(RemoteWire.read(RemoteNumbered.self, from: newer)?.event, .port(stream: 2, .shut(problem: .lost)), "a reason it doesn't know still ends it")
    }
}

final class RemoteTranscriptUnitTests: XCTestCase {
    private func chat(_ entries: [RemoteEntry], revision: Int = 1, line: String = "") -> RemoteChat {
        RemoteChat(id: id, project: id, revision: revision, state: .init(title: "T", agent: "claude", agentName: "Claude Code", line: line),
                   entries: entries)
    }
    private let id = UUID()

    /// Sends `next` over the wire as a change and checks the other side ends up with the same.
    @discardableResult
    private func check(_ old: RemoteChat, _ next: RemoteChat, _ message: String = "", line: UInt = #line) -> RemoteChatChange? {
        guard let change = old.change(to: next) else {
            XCTAssertEqual(old.entries, next.entries, message, line: line)
            XCTAssertEqual(old.state, next.state, message, line: line)
            return nil
        }
        var other = old
        let read = RemoteWire.read(RemoteChatChange.self, from: RemoteWire.line(change))
        XCTAssertEqual(read, change, message, line: line)
        XCTAssertTrue(other.apply(read ?? change), message, line: line)
        XCTAssertEqual(other.entries, next.entries, message, line: line)
        XCTAssertEqual(other.entries.map { Array($0.text.utf8) }, next.entries.map { Array($0.text.utf8) }, message, line: line)
        XCTAssertEqual(other.state, next.state, message, line: line)
        XCTAssertEqual(other.isCut, next.isCut, message, line: line)
        XCTAssertEqual(other.revision, old.revision + 1, message, line: line)
        return change
    }

    func testAnAnswerComingInSendsOnlyItsNewWords() {
        var a = RemoteEntry(id: 2, kind: "agent", text: "Hel")
        a.isStreaming = true
        var b = a
        b.text = "Hello"
        let user = RemoteEntry(id: 1, kind: "user", text: "Hi")
        let change = check(chat([user, a]), chat([user, b]))
        XCTAssertEqual(change?.grew, "lo")
        XCTAssertNil(change?.entries)
        // It ended: the entry itself changed, so it goes again.
        var done = b
        done.isStreaming = nil
        XCTAssertEqual(check(chat([user, b]), chat([user, done]))?.entries, [done])
    }

    func testAQuestionThatLeavesItsCardShowsInTheChatAgain() {
        var asked = RemoteEntry(id: 1, kind: "agent", text: "Which channel?")
        asked.isOnCard = true
        var ended = asked
        ended.isOnCard = nil
        XCTAssertEqual(check(chat([asked]), chat([ended]))?.entries, [ended])
        ended.text += " It ended."
        XCTAssertEqual(check(chat([asked]), chat([ended]))?.entries, [ended], "not only its new words")
    }

    func testALetterThatJoinsTheOneBeforeItComesOutTheSame() {
        let a = RemoteEntry(id: 1, kind: "agent", text: "caf" + "e"), b = RemoteEntry(id: 1, kind: "agent", text: "cafe\u{301}!")
        check(chat([a]), chat([b]))
        let flag = RemoteEntry(id: 1, kind: "agent", text: "🇫"), whole = RemoteEntry(id: 1, kind: "agent", text: "🇫🇷")
        check(chat([flag]), chat([whole]))
    }

    func testAFinishedTurnThatWasSeenIsNews() {
        let old = chat([RemoteEntry(id: 1, kind: "agent", text: "Done")])
        var finished = old
        finished.state.isUnseen = true
        XCTAssertEqual(check(old, finished)?.state?.isUnseen, true)
        XCTAssertNotNil(check(finished, old)?.state)
        XCTAssertNil(check(finished, old)?.state?.isUnseen)
    }

    func testNothingChangedSendsNothing() {
        let one = chat([RemoteEntry(id: 1, kind: "user", text: "Hi")])
        XCTAssertNil(one.change(to: one))
    }

    func testAChangeThatMissesOneBeforeItIsRefusedAndChangesNothing() {
        let old = chat([RemoteEntry(id: 1, kind: "user", text: "Hi")])
        var next = old
        next.entries.append(RemoteEntry(id: 2, kind: "agent", text: "Yes"))
        var change = old.change(to: next)!
        change.revision += 1
        var other = old
        XCTAssertFalse(other.apply(change))
        XCTAssertEqual(other, old)
        // Nor one that points past the end.
        var wild = RemoteChatChange(chat: id, revision: 2)
        wild.from = 9
        XCTAssertFalse(other.apply(wild))
        wild.from = nil
        wild.dropped = -1
        XCTAssertFalse(other.apply(wild))
        XCTAssertEqual(other, old)
    }

    /// 2,000 random steps of a chat's life: entries come, grow, change and leave from the front.
    func testARandomChatIsTheSameOnBothSides() {
        var random = SystemRandomNumberGenerator()
        var current = chat([]), nextID = 1
        for step in 0..<2_000 {
            var next = current
            switch Int.random(in: 0..<8, using: &random) {
            case 0...1:
                next.entries.append(RemoteEntry(id: nextID, kind: ["user", "agent", "notice"].randomElement()!, text: "e\(nextID)"))
                nextID += 1
            case 2...3 where !next.entries.isEmpty: next.entries[next.entries.count - 1].text += " more\(step)"
            case 4 where !next.entries.isEmpty: next.entries[Int.random(in: 0..<next.entries.count)].text = "changed \(step)"
            case 5 where next.entries.count > 3: next.entries.removeFirst(Int.random(in: 1...3)); next.isCut = true
            case 6: next.state.line = "Working · \(step)"
            case 7 where step % 50 == 0: next.entries = [RemoteEntry(id: nextID, kind: "agent", text: "new"), RemoteEntry(id: nextID + 1, kind: "agent")]; nextID += 2
            default: break
            }
            check(current, next, "step \(step)")
            if let change = current.change(to: next) { current.apply(change) }
        }
    }

    func testALongChatIsFittedFromItsEnd() {
        let long = chat((0..<500).map { RemoteEntry(id: $0, kind: "agent", text: "n\($0)") })
        let fitted = long.fitted()
        XCTAssertEqual(fitted.entries.count, RemoteWire.maxEntries)
        XCTAssertEqual(fitted.entries.last?.id, 499)
        XCTAssertTrue(fitted.isCut)
        XCTAssertFalse(chat([RemoteEntry(id: 1, kind: "user", text: "Hi")]).fitted().isCut)
    }

    func testAHugeChatStaysUnderTheLineLimit() {
        let big = String(repeating: "\"\n👩‍👩‍👧", count: 40_000)
        var entry = RemoteEntry(id: 0, kind: "activity")
        var tool = RemoteTool(id: "t", title: "Run", kind: "execute", status: "completed")
        tool.output = big
        tool.changes = [.init(path: "/a", old: big, new: big)]
        entry.activity = RemoteActivity(tools: Array(repeating: tool, count: 40))
        let entries = (0..<200).map { index -> RemoteEntry in
            var entry = entry
            entry.id = index
            if index % 2 == 0 { entry = RemoteEntry(id: index, kind: "agent", text: big) }
            return entry
        }
        let fitted = chat(entries).fitted()
        XCTAssertFalse(fitted.entries.isEmpty)
        XCTAssertTrue(fitted.isCut)
        XCTAssertLessThan(RemoteWire.line(RemoteNumbered(n: 1, event: .chat(fitted))).count, RemoteWire.maxLineBytes)
    }

    func testWhatAPermissionShowsIsNeverCut() {
        var one = chat([])
        var tool = RemoteTool(id: "t", title: "Run", kind: "execute", status: "pending")
        tool.detail = String(repeating: "x", count: 50_000)
        one.state.ask = RemoteAsk(id: "q", tool: tool, options: [])
        XCTAssertEqual(one.fitted().state.ask?.tool.detail?.count, 50_000)
        one.state.ask?.tool.plan = String(repeating: "x", count: 100_000)
        XCTAssertEqual(one.fitted().state.ask?.tool.plan?.count, 100_000)
        // So long that the other Mac couldn't take the line: nothing half shown can be allowed.
        one.state.ask?.tool.plan = String(repeating: "x", count: RemoteWire.maxAskBytes + 1)
        XCTAssertNil(one.fitted().state.ask?.tool.plan)
        one.state.ask?.tool.plan = nil
        one.state.ask?.options = [.init(id: "allow", name: "Allow", kind: "allow_once")]
        one.state.ask?.tool.detail = String(repeating: "x", count: RemoteWire.maxAskBytes + 1)
        XCTAssertEqual(one.fitted().state.ask?.options, [])
        XCTAssertLessThan(one.fitted().state.ask?.tool.detail?.count ?? .max, 100)
    }
}

/// Bug class: a device that was away shows an old chat as if it were the present, or two devices show different ones.
final class RemoteStreamUnitTests: XCTestCase {
    private func chat(_ texts: [String], turn: Int? = nil, seconds: Double? = nil, firstID: Int = 0) -> RemoteChat {
        var state = RemoteChatState(title: "T", agent: "claude", agentName: "Claude Code")
        state.turn = turn
        state.turnSeconds = seconds
        return RemoteChat(id: Self.id, project: Self.id, revision: 1, state: state,
                          entries: texts.enumerated().map { RemoteEntry(id: firstID + $0.offset, kind: "assistant", text: $0.element) })
    }
    private static let id = UUID()

    func testADeviceThatWasAwayGetsOnlyWhatItMissed() throws {
        var stream = RemoteStream(chat(["Hello"]))
        var laptop = stream.chat, phone = stream.chat
        for text in ["Hello there", "Hello there, how are you?"] {
            let change = try XCTUnwrap(stream.update(to: chat([text])))
            XCTAssertTrue(laptop.apply(change))
        }
        XCTAssertEqual(laptop, stream.chat)
        // The phone lost its connection before both.
        let missed = try XCTUnwrap(stream.missed(since: phone.mark))
        XCTAssertEqual(missed.count, 2)
        for change in missed { XCTAssertTrue(phone.apply(change)) }
        XCTAssertEqual(phone, laptop, "both show the same")
        XCTAssertEqual(stream.missed(since: phone.mark), [], "nothing missed, nothing sent")
        XCTAssertNil(stream.update(to: chat(["Hello there, how are you?"])))
    }

    func testAnUnknownPastMeansTheWholeChat() throws {
        var stream = RemoteStream(chat(["0"]), maxBytes: 1_000)
        let start = stream.chat.mark
        XCTAssertNil(RemoteStream(chat(["0"])).missed(since: start), "Aere was opened again there: other numbers")
        for revision in [9, 0, Int.min] { XCTAssertNil(stream.missed(since: RemoteMark(stream: start.stream, revision: revision)), "never said") }
        for n in 1...30 { XCTAssertNotNil(stream.update(to: chat([String(repeating: "\(n % 10)", count: 200)]))) }
        XCTAssertNil(stream.missed(since: start), "too long ago to be kept")
        XCTAssertEqual(stream.missed(since: RemoteMark(stream: start.stream, revision: stream.chat.revision - 1))?.count, 1)
    }

    func testALongAnswerIsNotPlayedBackLetterByLetter() {
        var stream = RemoteStream(chat([""]))
        let start = stream.chat.mark
        for n in 1...RemoteStream.maxMissed { XCTAssertNotNil(stream.update(to: chat([String(repeating: "a", count: n)]))) }
        XCTAssertEqual(stream.missed(since: start)?.count, RemoteStream.maxMissed)
        XCTAssertNotNil(stream.update(to: chat(["b"])))
        XCTAssertNil(stream.missed(since: start), "the whole chat is less")
    }

    /// A phone has only the end of a chat, and gets the same changes as everyone.
    func testTheEndOfAChatFollowsTheWholeOne() {
        func texts(_ from: Int, _ to: Int) -> RemoteChat { chat((from...to).map { "line \($0)" }, firstID: from) }
        var stream = RemoteStream(texts(0, 9))
        var end = stream.chat.ending(3)
        XCTAssertEqual(end.entries.map(\.text), ["line 7", "line 8", "line 9"])
        XCTAssertEqual(end.hidden, 7)
        func follow(_ next: RemoteChat, _ what: String) {
            guard let change = stream.update(to: next) else { return XCTFail("no change: \(what)") }
            XCTAssertTrue(end.apply(change), what)
            XCTAssertEqual(end.entries, Array(stream.chat.entries.suffix(end.entries.count)), what)
            XCTAssertEqual((end.hidden ?? 0) + end.entries.count, stream.chat.entries.count, what)
            XCTAssertEqual(end.mark, stream.chat.mark, what)
        }
        follow(texts(0, 10), "one more")
        var grown = texts(0, 10)
        grown.entries[10].text += " and more"
        follow(grown, "the last one grows")
        var early = grown
        early.entries[2].text = "changed"
        follow(early, "one it doesn't have changed: all from there came")
        XCTAssertEqual(end.hidden, 2)
        follow(texts(5, 12), "the front was trimmed")
        XCTAssertNil(end.hidden)
        XCTAssertEqual(stream.chat.ending(99), stream.chat)
        var long = texts(0, 9)
        for index in long.entries.indices { long.entries[index].text = String(repeating: "a", count: 300 * 1024) }
        XCTAssertEqual(long.ending(5).entries.count, 1, "long ones: fewer, the newest always")
        XCTAssertEqual(long.ending(120).entries.count, 3, "more on request")
        XCTAssertEqual(long.ending(.max).entries.count, 10, "a number from outside ends nothing")
        XCTAssertEqual(long.ending(.min).entries.count, 1)
    }

    func testARunningClockIsNoNews() {
        var stream = RemoteStream(chat(["a"], turn: 5, seconds: 1))
        XCTAssertNil(stream.update(to: chat(["a"], turn: 5, seconds: 9)))
        XCTAssertEqual(stream.chat.state.turnSeconds, 9, "a device that opens it now sees how long it has run")
        // One that was away when the next turn began sees the same.
        let before = stream.chat.mark
        XCTAssertNotNil(stream.update(to: chat(["a"], turn: 6, seconds: 0)))
        XCTAssertNil(stream.update(to: chat(["a"], turn: 6, seconds: 300)))
        XCTAssertEqual(stream.missed(since: before)?.map(\.state?.turnSeconds), [300])
    }
}

final class RemoteHandshakeUnitTests: XCTestCase {
    private let mac = RemoteIdentity(), mini = RemoteIdentity()

    private func greet(knownHost: String? = nil, change: (RemoteGreeting) -> RemoteGreeting = { $0 })
        -> (device: RemoteDeviceHandshake, host: RemoteHostHandshake, last: RemoteDeviceHandshake.Step, proved: RemoteHostHandshake.Step?) {
        var device = RemoteDeviceHandshake(identity: mac, name: "MacBook", knownHost: knownHost)
        var host = RemoteHostHandshake(identity: mini, name: "Mac mini")
        guard case .send(let challenge) = host.receive(change(device.hello)) else { return (device, host, .refused(.wrongProof), nil) }
        let step = device.receive(change(challenge))
        guard case .send(let proof) = step else { return (device, host, step, nil) }
        return (device, host, step, host.receive(change(proof)))
    }

    func testANewDeviceShowsTheSameDigitsOnBothMacs() throws {
        var met = greet()
        guard case .proved(let id, let name, let kind, let code)? = met.proved else { return XCTFail("not proved") }
        XCTAssertEqual(id, mac.id)
        XCTAssertEqual(name, "MacBook")
        XCTAssertEqual(kind, .mac)
        XCTAssertNotNil(code.wholeMatch(of: #/\d{3} \d{3}/#), code)
        // Its own digits, whatever was sent.
        XCTAssertEqual(met.device.receive(.waiting(code: "000 000")), .showCode(code))
        XCTAssertEqual(met.device.receive(.welcome(app: "1.0")), .welcome(host: mini.id, hostName: "Mac mini", app: "1.0"))
        guard case .proved(_, _, _, let other)? = greet().proved else { return XCTFail("not proved") }
        XCTAssertNotEqual(code, other, "each time its own (one in a million aside)")
    }

    func testAnythingChangedOnTheWayIsRefused() {
        func changed(_ edit: @escaping (RemoteGreeting) -> RemoteGreeting) -> Bool {
            let met = greet(change: edit)
            if case .proved? = met.proved { return false }
            return true
        }
        XCTAssertTrue(changed { if case .hello(let v, let o, let d, _, let n, let k) = $0 { .hello(version: v, oldest: o, device: d, name: "Other", sealed: n, kind: k) } else { $0 } })
        XCTAssertTrue(changed { if case .hello(let v, let o, let d, let m, let n, _) = $0 { .hello(version: v, oldest: o, device: d, name: m, sealed: n, kind: "phone") } else { $0 } })
        XCTAssertTrue(changed { if case .challenge(let v, let h, _, let n, let s) = $0 { .challenge(version: v, host: h, name: "Fake", nonce: n, signature: s) } else { $0 } })
        XCTAssertTrue(changed { if case .prove(_, let n) = $0 { .prove(signature: Data(count: 64).base64EncodedString(), nonce: n) } else { $0 } })
        // Other bytes than those promised at the start.
        let other = Data(repeating: 9, count: 32).base64EncodedString()
        XCTAssertTrue(changed { if case .prove(let s, _) = $0 { .prove(signature: s, nonce: other) } else { $0 } })
        XCTAssertFalse(changed { $0 })
    }

    /// Someone in between, who talks to each Mac as the other, sees the device's bytes only after answering with their own.
    func testTheDevicesBytesStayHiddenUntilTheHostAnswered() throws {
        var device = RemoteDeviceHandshake(identity: mac, name: "MacBook", knownHost: nil)
        var host = RemoteHostHandshake(identity: mini, name: "Mac mini")
        guard case .hello(_, _, _, _, let sealed, _) = device.hello, case .send(let challenge) = host.receive(device.hello),
              case .send(.prove(_, let nonce)) = device.receive(challenge) else { return XCTFail("no handshake") }
        XCTAssertNotEqual(sealed, nonce)
        XCTAssertEqual(sealed, RemoteNonce.sealed(nonce))
    }

    func testOnlyThisMacsOwnKeyVouchesForADevice() {
        let voucher = mini.voucher(for: mac.id)
        XCTAssertTrue(mini.vouched(for: mac.id, voucher))
        XCTAssertFalse(mini.vouched(for: RemoteIdentity().id, voucher), "for that device alone")
        XCTAssertFalse(mini.vouched(for: mac.id, mac.voucher(for: mac.id)), "a device can't vouch for itself")
        XCTAssertFalse(mini.vouched(for: mac.id, nil))
    }

    func testAPhoneSaysSoAndStaysOne() {
        var phone = RemoteDeviceHandshake(identity: mac, name: "iPhone", kind: .phone, knownHost: nil)
        var host = RemoteHostHandshake(identity: mini, name: "Mac mini")
        guard case .send(let challenge) = host.receive(phone.hello), case .send(let proof) = phone.receive(challenge),
              case .proved(_, _, let kind, let code) = host.receive(proof) else { return XCTFail("not proved") }
        XCTAssertEqual(kind, .phone)
        XCTAssertEqual(phone.receive(.waiting(code: "")), .showCode(code))
        let voucher = mini.voucher(for: mac.id, kind: .phone)
        XCTAssertTrue(mini.vouched(for: mac.id, kind: .phone, voucher))
        XCTAssertFalse(mini.vouched(for: mac.id, voucher), "a phone in the list can't be made a Mac by hand")
        XCTAssertEqual(RemoteDeviceKind(said: "watch"), .phone, "one it doesn't know may do as little")
    }

    /// An Aere from before phones would let it do all a Mac may.
    func testAPhoneWantsAHostThatKnowsPhones() {
        var phone = RemoteDeviceHandshake(identity: mac, name: "iPhone", kind: .phone, knownHost: nil)
        guard case .hello(_, let oldest, _, _, _, _) = phone.hello else { return XCTFail() }
        XCTAssertEqual(oldest, 2)
        let nonce = Data(count: 32).base64EncodedString()
        XCTAssertEqual(phone.receive(.challenge(version: 1, host: mini.id, name: "Mac mini", nonce: nonce, signature: "")), .refused(.hostIsOlder))
    }

    /// Beta 46 and 47 speak version 1: their hello has no kind, and neither side's digits may count it.
    func testAMacFromBeforePhonesStillComesIn() throws {
        var host = RemoteHostHandshake(identity: mini, name: "Mac mini")
        let nonce = RemoteNonce.make()
        let hello = try XCTUnwrap(RemoteWire.read(RemoteGreeting.self, from: Data(#"{"hello":{"version":1,"oldest":1,"device":"\#(mac.id)","name":"MacBook","sealed":"\#(RemoteNonce.sealed(nonce))"}}"#.utf8)))
        guard case .send(.challenge(let version, let id, let name, let hostNonce, _)) = host.receive(hello) else { return XCTFail("refused") }
        XCTAssertEqual(version, 1)
        let digest = RemoteTranscriptDigest(version: 1, device: mac.id, deviceName: "MacBook", deviceSealed: RemoteNonce.sealed(nonce), kind: nil,
                                            host: id, hostName: name, hostNonce: hostNonce)
        guard case .proved(_, _, let kind, _) = host.receive(.prove(signature: mac.sign(digest.signed(by: .device)), nonce: nonce)) else { return XCTFail("not proved") }
        XCTAssertEqual(kind, .mac)
    }

    func testWhatAPhoneMayPress() {
        for kind in ["allow_once", "allow_always", "reject_once", "reject_always"] { XCTAssertTrue(RemotePhoneLimits.mayAnswer(kind: kind)) }
        for kind in ["allow_session", ""] { XCTAssertFalse(RemotePhoneLimits.mayAnswer(kind: kind)) }
        for action in [nil, "allowOnce", "allowAlways", "deny", "start.0", "startAll", "choice.1"] { XCTAssertTrue(RemotePhoneLimits.mayPress(card: action)) }
        for action in ["use"] { XCTAssertFalse(RemotePhoneLimits.mayPress(card: action)) }
        let mode = RemoteOption(id: "mode", name: "Mode", kind: "mode", value: "auto", choices: [.init(value: "auto", name: "Auto"), .init(value: "never", name: "Never asks", onlyThere: true)])
        XCTAssertTrue(RemotePhoneLimits.mayPick("auto", for: mode))
        XCTAssertFalse(RemotePhoneLimits.mayPick("never", for: mode))
        XCTAssertTrue(RemotePhoneLimits.mayPick("never", for: mode, isSure: true), "the person was warned")
        XCTAssertFalse(RemotePhoneLimits.mayPick("gone", for: mode, isSure: true))
        XCTAssertFalse(RemotePhoneLimits.mayPick("gone", for: mode))
        XCTAssertTrue(mode.takes("never") && !mode.takes("ask"))
    }

    /// Betas that know one side of this only.
    func testAChatFromAnAereThatLetsNothingBePicked() {
        let chat = UUID()
        XCTAssertEqual(RemoteWire.read(RemoteRequest.self, from: Data(#"{"newChat":{"id":"1","chat":"\#(chat.uuidString)","text":"Hello"}}"#.utf8)),
                       .newChat(id: "1", chat: chat, folder: nil, agent: nil, text: "Hello"))
        let old = RemoteWire.read(RemoteProjects.self, from: Data(#"{"projects":[]}"#.utf8))
        XCTAssertNotNil(old)
        XCTAssertEqual(old?.capabilities.contains(.takesPicks), false)
        XCTAssertEqual(old?.capabilities.contains(.keepsNotes), false)
        XCTAssertEqual(old?.capabilities.contains(.switchesAgents), false)
        XCTAssertEqual(old?.capabilities.contains(.switchesProjectAgents), false)
        XCTAssertEqual(old?.capabilities.contains(.makesFolders), false)
        XCTAssertEqual(old?.capabilities.contains(.takesFolders), false)
        XCTAssertEqual(RemoteWire.read(RemoteRequest.self, from: Data(#"{"send":{"id":"1","project":"\#(chat.uuidString)","chat":"\#(chat.uuidString)","text":"Hello"}}"#.utf8)),
                       .send(id: "1", project: chat, chat: chat, text: "Hello"))
        XCTAssertNil(old?.signIns)
        XCTAssertNil(old?.pluginAgents)
    }

    /// A phone opens nothing else for an agent on a Mac, whatever that names.
    func testOnlyTheAgentsOwnSignInPagesOpen() throws {
        func may(_ address: String, _ agent: String) throws -> Bool { RemoteSignInPages.mayOpen(try XCTUnwrap(URL(string: address)), for: agent) }
        for (address, agent) in [("https://claude.ai/oauth/authorize?code=true", "claude"), ("https://CLAUDE.com/x", "claude"), ("https://claude.ai:443/", "claude"),
                                 ("https://auth.openai.com/codex/device", "codex"), ("https://accounts.google.com/o/oauth2/auth", "antigravity"), ("https://github.com/login/device", "opencode")] {
            XCTAssertTrue(try may(address, agent), address)
        }
        for (address, agent) in [("http://claude.ai/", "claude"), ("https://claude.ai.example.com/", "claude"), ("https://a.claude.ai/", "claude"), ("https://claude.ai@example.com/", "claude"), ("https://me@claude.ai/", "claude"),
                                 ("https://claude.ai:8443/", "claude"), ("https://github.com/login/device", "claude"), ("javascript:alert(1)", "claude"), ("claude://x", "claude"), ("https://claude.ai/", "copilot")] {
            XCTAssertFalse(try may(address, agent), address)
        }
        XCTAssertEqual(RemoteSignInPages.shortened("sam@example.com"), "sa\u{2026}@example.com")
        XCTAssertEqual(RemoteSignInPages.shortened("s@example.com"), "s\u{2026}@example.com")
        XCTAssertEqual(RemoteSignInPages.shortened("sam"), "sa\u{2026}")
    }

    func testUsageInWords() {
        XCTAssertEqual([0, 0.004, 0.314, 0.9949, 0.999, 1].map(RemoteUsageText.percent), ["0%", "<1%", "31%", "99%", "99%", "100%"])
        XCTAssertEqual([0, 0.004, 0.314, 0.9949, 0.999, 1].map { RemoteUsageText.percent(RemoteUsageText.inSteps($0)) }, ["0%", "<1%", "31%", "99%", "99%", "100%"])
        XCTAssertEqual([0.79, 0.8, 0.95].map { RemoteUsageText.tone($0) }, [.calm, .low, .out])
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func meter(_ used: Double?, _ text: String? = nil, resets: Double? = nil, isReached: Bool? = nil) -> RemoteUsage.Meter {
            RemoteUsage.Meter(id: "m", name: "Limit", used: used, text: text, resetsAt: resets.map { now.addingTimeInterval($0) }, isReached: isReached)
        }
        XCTAssertEqual(meter(0.31).line(now), "31% used")
        XCTAssertEqual(meter(0.31, "$12.40 of $40.00").line(now), "31% used \u{B7} $12.40 of $40.00")
        XCTAssertEqual(meter(nil, isReached: true).line(now), "limit reached")
        XCTAssertNotNil(meter(0.9, resets: 60).resets(now))
        // It has begun anew: what was used of the one before says nothing, and isn't guessed.
        let over = meter(0.97, resets: -60)
        XCTAssertEqual(over.line(now), "")
        XCTAssertNil(over.resets(now))
        XCTAssertEqual(over.tone(now), .calm)
        func usage(_ meters: RemoteUsage.Meter...) -> RemoteUsage { RemoteUsage(agent: "claude", limits: [.init(id: "plan", meters: meters)]) }
        XCTAssertEqual(usage(meter(0.1), meter(0.85), over).tone(now), .low)
        XCTAssertEqual(usage(meter(0.1), meter(0.2, isReached: true)).tone(now), .out)
        XCTAssertEqual(usage().tone(now), .calm)
        // Over the line and back, also from an Aere that says less.
        let whole = RemoteEvent.usage(RemoteUsage(agent: "codex", plan: "Plus", limits: [.init(id: "plan", name: "Plan", meters: [meter(0.5, resets: 60)])]))
        XCTAssertEqual(RemoteWire.read(RemoteEvent.self, from: RemoteWire.line(whole)), whole)
        XCTAssertEqual(RemoteWire.read(RemoteRequest.self, from: RemoteWire.line(RemoteRequest.usage)), .usage)
        XCTAssertEqual(RemoteWire.read(RemoteProjects.self, from: Data(#"{"projects":[]}"#.utf8))?.capabilities.contains(.saysUsage), false)
    }

    func testTokensInWords() throws {
        XCTAssertEqual([950, 1_500, 2_000, 84_000, 1_210_000, 12_340_000].map(RemoteUsageText.count), ["950", "1.5k", "2k", "84k", "1.21M", "12.3M"])
        let reply = RemoteUsage.Tokens(total: 90_000, cacheRead: 80_000, cacheWrite: 2_000, newInput: 2_000, answer: 4_500, thinking: 1_500)
        XCTAssertEqual(reply.parts.map(\.name), ["Read from cache", "Written to cache", "New input", "Answer", "Thinking"])
        XCTAssertEqual(reply.parts.map(\.isWritten), [false, false, false, true, true])
        XCTAssertTrue(reply.addsUp)
        XCTAssertFalse(RemoteUsage.Tokens(total: 90_000).addsUp)
        XCTAssertTrue(RemoteUsage.Tokens(total: 5, cacheRead: 0, answer: 5).parts.map(\.kind) == [.answer], "nothing read from the cache isn't said")

        var usage = RemoteUsage(agent: "claude")
        XCTAssertEqual(usage.spans, [])
        XCTAssertNil(usage.span(.whole))
        usage.reply = reply
        XCTAssertEqual(usage.span(.whole), .reply, "the one there is")
        XCTAssertTrue(usage.hasDetails)
        usage.whole = .init(total: 1_210_000, models: [.init(name: "large", total: 1_210_000)])
        XCTAssertEqual(usage.span(.whole), .whole)
        usage.atRates = "$4.82"
        usage.days = [.init(date: "2026-12-25", tokens: 7)]
        XCTAssertEqual(RemoteWire.read(RemoteEvent.self, from: RemoteWire.line(RemoteEvent.usage(usage))), .usage(usage))

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let now = Date(timeIntervalSince1970: 1_800_000_000)  // 2027-01-15 00:00 there
        XCTAssertEqual(["2027-01-15", "2027-01-14", "2026-12-25", "someday"].map { RemoteUsageText.day($0, now: now, calendar: calendar) }, ["Today", "Yesterday", "Dec 25", "someday"])
    }

    /// The bar is as wide as it is whatever is in it, its parts never touch, and the smallest can be seen.
    func testWhereTheTokensStandInTheBar() {
        for shares in [[80_000, 2_000, 2_000, 0, 4_500, 1_500], [1_000_000, 1, 1, 0, 1, 1], [0, 0, 5, 0, 0, 0], [1, 1, 1, 1, 1, 1]] as [[Double]] {
            let spots = RemoteUsage.Tokens.spots(shares, in: 300), shown = zip(shares, spots).filter { $0.0 > 0 }.map(\.1)
            XCTAssertEqual(shown.first?.start, 0)
            XCTAssertEqual(shown.last.map { $0.start + $0.width } ?? 0, 300, accuracy: 0.001, "\(shares)")
            for (a, b) in zip(shown, shown.dropFirst()) { XCTAssertEqual(b.start - a.start - a.width, 2, accuracy: 0.001, "\(shares)") }
            XCTAssertTrue(shown.allSatisfy { $0.width >= 4.999 }, "\(shares)")
            XCTAssertTrue(zip(shares, spots).allSatisfy { $0 > 0 || $1.width == 0 })
        }
        XCTAssertTrue(RemoteUsage.Tokens.spots([], in: 300).isEmpty)
        XCTAssertEqual(RemoteUsage.Tokens.spots([0, 0], in: 300).map(\.width), [0, 0])
        XCTAssertTrue(RemoteUsage.Tokens.spots([5, 5, 5], in: 0).allSatisfy { $0.width >= 0 })
    }

    func testAChatIsRenamedResolvedAndDeletedOverTheWire() {
        let chat = UUID()
        for edit in [RemoteChatEdit.rename("Fix the build"), .resolve, .reopen, .close, .delete] {
            let ask = RemoteRequest.edit(id: "1", chat: chat, edit)
            XCTAssertEqual(ask.pressID, "1")
            XCTAssertEqual(RemoteWire.read(RemoteRequest.self, from: RemoteWire.line(ask)), ask)
        }
        XCTAssertEqual(RemoteWire.read(RemoteProjects.self, from: Data(#"{"projects":[]}"#.utf8))?.capabilities.contains(.takesEdits), false, "an older Aere, or a Linux machine")
    }

    /// A phone on the road hears of the chats that changed, not of all of them again.
    func testAPhoneHearsOnlyWhatChangedInTheChats() {
        func chat(_ title: String, _ line: String = "", id: UUID = UUID()) -> RemoteThread { RemoteThread(id: id, title: title, agent: "claude", agentName: "Claude Code", line: line) }
        let one = chat("One"), two = chat("Two"), working = chat("Two", "Read 3 files", id: two.id)
        func said(_ now: [RemoteThread]?, to known: [RemoteThread]?) -> RemoteProjects {
            var list = RemoteProjects([], chats: now)
            list.leaveOutChats(known: known)
            return list
        }
        XCTAssertEqual(said([one, two], to: nil).chats, [one, two], "the first time")
        let change = said([one, working], to: [one, two])
        XCTAssertNil(change.chats)
        XCTAssertEqual(change.changedChats, [working])
        XCTAssertEqual(change.chats(after: [one, two]), [one, working])
        XCTAssertNil(said([one, two], to: [one, two]).changedChats)
        XCTAssertEqual(said([one, two], to: [one, two]).chats(after: [one, two]), [one, two])
        XCTAssertEqual(said([working, one], to: [one, two]).chats, [working, one], "one moved to the top")
        XCTAssertEqual(said([], to: [one]).chats(after: [one]), [], "the last one went")
        XCTAssertNil(said(nil, to: nil).chats(after: nil), "a Linux machine or an older Aere says none")
    }

    func testAnotherMacUnderTheSameNameIsNoticedBeforeAnythingIsProved() {
        XCTAssertEqual(greet(knownHost: RemoteIdentity().id).last, .otherHost(name: "Mac mini"))
        if case .send = greet(knownHost: mini.id).last {} else { XCTFail("the same Mac is fine") }
    }

    /// A machine is never another one to itself, and a key is written one way.
    func testAMachineIsNotAnotherOneToItself() {
        for allowsOwnKey in [false, true] {
            var device = RemoteDeviceHandshake(identity: mac, name: "MacBook", knownHost: nil, allowsOwnKey: allowsOwnKey)
            var host = RemoteHostHandshake(identity: mac, name: "MacBook", allowsOwnKey: allowsOwnKey)
            let answer = host.receive(device.hello)
            guard allowsOwnKey else { XCTAssertEqual(answer, .refuse(.wrongProof)); continue }
            guard case .send(let challenge) = answer, case .send = device.receive(challenge) else { return XCTFail("one it was connected to before") }
        }
        var device = RemoteDeviceHandshake(identity: mac, name: "MacBook", knownHost: nil)
        var there = RemoteHostHandshake(identity: mac, name: "Mac mini", allowsOwnKey: true)
        guard case .send(let challenge) = there.receive(device.hello) else { return XCTFail("no challenge") }
        XCTAssertEqual(device.receive(challenge), .refused(.wrongProof))

        XCTAssertTrue(RemoteIdentity.isID(mac.id))
        for other in ["", "abc", mac.id + "=", mac.id + "\n", Data(count: 31).base64EncodedString(), String(Data(count: 32).base64EncodedString().dropLast(2)) + "B="] {
            XCTAssertFalse(RemoteIdentity.isID(other), other)
        }
    }

    func testMessagesOutOfOrderAreRefused() {
        var device = RemoteDeviceHandshake(identity: mac, name: "MacBook", knownHost: nil)
        XCTAssertEqual(device.receive(.welcome(app: "1")), .refused(.wrongProof))
        XCTAssertEqual(device.receive(.waiting(code: "123 456")), .refused(.wrongProof))
        XCTAssertEqual(device.receive(.refused(.sharingOff)), .refused(.sharingOff))
        var host = RemoteHostHandshake(identity: mini, name: "Mac mini")
        XCTAssertEqual(host.receive(.prove(signature: "", nonce: "")), .refuse(.wrongProof))
        _ = host.receive(device.hello)
        XCTAssertEqual(host.receive(device.hello), .refuse(.wrongProof), "one hello each")
        // The proof counts once.
        var met = greet()
        XCTAssertEqual(met.host.receive(.prove(signature: "x", nonce: "")), .refuse(.wrongProof))
    }

    func testVersionsWithNothingInCommonSayWhichIsOlder() {
        var host = RemoteHostHandshake(identity: mini, name: "Mac mini")
        let nonce = Data(count: 32).base64EncodedString()
        XCTAssertEqual(host.receive(.hello(version: 0, oldest: 0, device: mac.id, name: "M", sealed: nonce)), .refuse(.deviceIsOlder))
        XCTAssertEqual(host.receive(.hello(version: 99, oldest: 98, device: mac.id, name: "M", sealed: nonce)), .refuse(.hostIsOlder))
        guard case .send(.challenge(let version, _, _, _, _)) = host.receive(.hello(version: 99, oldest: 1, device: mac.id, name: "M", sealed: nonce))
        else { return XCTFail("a newer one that still speaks this is fine") }
        XCTAssertEqual(version, RemoteWire.version)
    }

    func testAKeyComesBackFromItsSecret() {
        XCTAssertEqual(RemoteIdentity(secret: mac.secret)?.id, mac.id)
        XCTAssertNil(RemoteIdentity(secret: Data("no".utf8)))
    }

    func testNamesHideNothing() {
        XCTAssertEqual(RemoteNames.cleaned("  My\u{202E}\n Mac\u{200B}  "), "My Mac")
        XCTAssertEqual(RemoteNames.cleaned("\u{200B}"), "Unnamed Mac")
        XCTAssertEqual(RemoteNames.cleaned(String(repeating: "a", count: 99)).count, 60)
        XCTAssertEqual(RemoteNames.cleaned("Sam’s MacBook Pro"), "Sam’s MacBook Pro")
        for name in ["a  b", " \u{202E} x ", String(repeating: "a ", count: 80), "👩‍👩‍👧 Mac"] {
            let once = RemoteNames.cleaned(name)
            XCTAssertEqual(RemoteNames.cleaned(once), once, "cleaning twice changes nothing: the host checks it")
        }
    }
}

final class RemoteSSHUnitTests: XCTestCase {
    func testAddressesPeopleType() {
        for (typed, destination, port) in [("mini", "mini", nil), (" ssh mini ", "mini", nil), ("me@mini.local", "me@mini.local", nil),
                                           ("me@10.0.0.4:2222", "me@10.0.0.4", 2222), ("ssh://me@mini/", "me@mini", nil),
                                           ("[fe80::1]:22", "fe80::1", 22), ("fe80::1%en0", "fe80::1%en0", nil)] as [(String, String, Int?)] {
            let target = RemoteTarget(typed)
            XCTAssertEqual(target?.destination, destination, typed)
            XCTAssertEqual(target?.port, port, typed)
            XCTAssertEqual(target.flatMap { RemoteTarget($0.text) }, target, typed)
        }
        for bad in ["", " ", "-oProxyCommand=x", "me@-oProxyCommand=x", "-x@mini", "a b", "mini;ls", "mini:0", "mini:x", "a@b@c", "$(ls)", "mini:70000",
                    "ssh -p 22 mini", "`ls`", "[mini]"] {
            XCTAssertNil(RemoteTarget(bad), bad)
        }
    }

    func testTheCommandAsksNothingAndEndsItsOptions() throws {
        let arguments = try XCTUnwrap(RemoteSSH.arguments(for: XCTUnwrap(RemoteTarget("me@mini:2222"))))
        XCTAssertTrue(arguments.contains("BatchMode=yes"))
        XCTAssertEqual(Array(arguments.suffix(3).prefix(2)), ["--", "me@mini"])
        XCTAssertEqual(arguments[try XCTUnwrap(arguments.firstIndex(of: "-p")) + 1], "2222")
        XCTAssertNil(RemoteSSH.arguments(for: try XCTUnwrap(RemoteTarget("mini")), helperPath: "/tmp/a'; rm -rf ~; '"))
        XCTAssertNil(RemoteSSH.arguments(for: try XCTUnwrap(RemoteTarget("mini")), helperPath: "aere"))
    }

    /// The command really run by sh, with a pretend helper in a folder with spaces.
    func testTheCommandFindsTheHelper() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aere remote \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let helper = folder.appendingPathComponent("aere")
        func run(_ command: String) throws -> (Int32, String) {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", command]
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            try process.run()
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(decoding: output, as: UTF8.self))
        }
        let command = try XCTUnwrap(RemoteSSH.remoteCommand(helperPath: helper.path))
        XCTAssertEqual(try run(command).0, RemoteSSH.missingExitCode)
        try "#!/bin/sh\necho \"got $1\"\n".write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        let found = try run(command)
        XCTAssertEqual(found.0, 0)
        XCTAssertEqual(found.1, "got attach\n")
    }

    func testNamesFromTheSSHConfig() {
        let config = """
        # Host commented
        Host mini mini-tail
          HostName 100.64.0.2
        Host *.work !bad *
        host=build
        Include extra.conf
        Match host x
        Host "quoted"  # Host hidden
        Host mini
        """
        let hosts = RemoteSSH.hosts(inConfig: config) { $0 == "extra.conf" ? ["Host more\nInclude extra.conf"] : [] }
        XCTAssertEqual(hosts, ["mini", "mini-tail", "build", "more", "quoted"])
    }

    func testMacsFromTailscale() {
        let status = """
        {"Self":{"HostName":"MacBook","OS":"macOS"},"Peer":{
         "a":{"HostName":"Mac mini","DNSName":"mini.tail1.ts.net.","OS":"macOS","Online":true,"TailscaleIPs":["100.1.1.1"]},
         "b":{"HostName":"phone","DNSName":"phone.tail1.ts.net.","OS":"iOS","Online":true},
         "c":{"HostName":"Attic","DNSName":"","OS":"macOS","Online":false,"TailscaleIPs":["100.1.1.3"]}}}
        """
        let machines = RemoteSSH.tailscaleMachines(inStatus: Data(status.utf8))
        XCTAssertEqual(machines.map(\.name), ["Mac mini", "Attic"])
        XCTAssertEqual(machines.map(\.address), ["mini.tail1.ts.net", "100.1.1.3"])
        XCTAssertEqual(machines.map(\.number), [nil, nil], "100.1.1.1 is somebody else's")
        let own = RemoteSSH.tailscaleMachines(inStatus: Data(status.replacingOccurrences(of: "100.1.", with: "100.101.").utf8))
        XCTAssertEqual(own.map(\.number), ["100.101.1.1", nil], "where names of Tailscale are switched off the number still leads there")
        XCTAssertEqual(RemoteSSH.tailscaleMachines(inStatus: Data("no".utf8)), [])
    }

    /// Only these may raise a question on this Mac while its page is closed.
    func testWhichMachinesOnTailscaleAreThePersonsOwn() {
        func own(_ me: String, state: String = "Running") -> RemoteSSH.TailscaleOwn {
            RemoteSSH.tailscaleOwn(inStatus: Data("""
            {"BackendState":"\(state)","Self":{\(me)"TailscaleIPs":["100.101.1.1","fd7a:115c:a1e0::1"]},"Peer":{
             "a":{"HostName":"Mac mini","DNSName":"sams-mini.tail1.ts.net.","UserID":7,"TailscaleIPs":["100.101.1.2","FD7A:115C:A1E0::2"]},
             "b":{"HostName":"a colleague's","UserID":8,"TailscaleIPs":["100.101.1.3"]},
             "c":{"HostName":"a server","UserID":7,"Tags":["tag:server"],"TailscaleIPs":["100.101.1.4"]},
             "d":{"HostName":"nobody's","TailscaleIPs":["100.101.1.5"]},
             "e":{"HostName":"no person","UserID":0,"TailscaleIPs":["100.101.1.6"]}}}
            """.utf8))
        }
        let mine = own("\"UserID\":7,")
        XCTAssertEqual(mine.others, ["100.101.1.2": "sams-mini", "fd7a:115c:a1e0::2": "sams-mini"])
        XCTAssertEqual(mine.name(of: "100.101.1.2", reaching: "100.101.1.1"), "sams-mini")
        XCTAssertEqual(mine.name(of: "fd7a:115c:a1e0::2", reaching: "fd7a:115c:a1e0::1"), "sams-mini")
        XCTAssertNil(mine.name(of: "100.101.1.3", reaching: "100.101.1.1"))
        XCTAssertNil(mine.name(of: "100.101.1.2", reaching: nil), "it came to this Mac's address on the Wi-Fi: anybody there can write that number")
        XCTAssertNil(mine.name(of: "100.101.1.2", reaching: "100.101.1.9"), "another tunnel's")
        XCTAssertNil(mine.name(of: "100.101.1.1", reaching: "100.101.1.1"), "this very Mac")
        XCTAssertEqual(own("\"UserID\":7,\"Tags\":[\"tag:server\"],"), .init(), "all that have a tag say the same person")
        XCTAssertEqual(own(""), .init(), "it doesn't say who it is: nobody is")
        XCTAssertEqual(own("\"UserID\":0,"), .init())
        XCTAssertEqual(own("\"UserID\":7,", state: "Stopped"), .init())
        XCTAssertEqual(RemoteSSH.tailscaleOwn(inStatus: Data("no".utf8)), .init())
    }

    func testWhatSSHSaysInWordsAPersonCanUse() {
        func trouble(_ text: String, _ code: Int32 = 255, connected: Bool = false) -> RemoteTrouble {
            RemoteTrouble(exitCode: code, errorText: text, wasConnected: connected)
        }
        XCTAssertEqual(trouble("ssh: connect to host mini port 22: Connection refused\r\n"), .remoteLoginOff)
        XCTAssertEqual(trouble("ssh: connect to host mini port 22: Operation timed out"), .unreachable)
        XCTAssertEqual(trouble("ssh: connect to host mini port 22: No route to host"), .unreachable)
        XCTAssertEqual(trouble("ssh: Could not resolve hostname mni: nodename nor servname provided, or not known"), .unknownName)
        XCTAssertEqual(trouble("me@mini: Permission denied (publickey,password,keyboard-interactive)."), .keyRefused)
        XCTAssertEqual(trouble("Received disconnect from 10.0.0.2 port 22:2: Too many authentication failures"), .keyRefused)
        XCTAssertEqual(trouble("No ED25519 host key is known for mini and you have requested strict checking.\nHost key verification failed."), .firstConnection)
        XCTAssertEqual(trouble("@ WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED! @\nHost key verification failed."), .hostKeyChanged)
        XCTAssertEqual(trouble("Host key for [mini]:22 has changed and you have requested strict checking.\nHost key verification failed."), .hostKeyChanged)
        XCTAssertEqual(trouble("# Tailscale SSH requires an additional check.\n# To authenticate, visit: https://login.tailscale.com/a/l1b2\n"),
                       .tailscaleCheck(URL(string: "https://login.tailscale.com/a/l1b2")!))
        XCTAssertEqual(trouble("", RemoteSSH.missingExitCode), .aereMissing)
        XCTAssertEqual(trouble("Unknown command attach", 64), .hostNeedsUpdate)
        XCTAssertEqual(trouble("", 3), .aereNotOpen)
        XCTAssertEqual(trouble("client_loop: send disconnect: Broken pipe", connected: true), .lost)
        XCTAssertEqual(trouble("first\nstrange \u{1B}[31mthing\n"), .other("strange [31mthing"))
        XCTAssertEqual(trouble(""), .other(nil))
        XCTAssertTrue(RemoteTrouble.unreachable.triesAgain)
        XCTAssertFalse(RemoteTrouble.keyRefused.triesAgain)
    }

    // MARK: Alerts for a phone

    func testAnAlertOpensOnlyForItsPhoneAndUnderItsName() throws {
        let mac = RemoteIdentity(), alert = RemoteAlert(title: "t3, Grid", line: "Wants to run: ls", at: Date(timeIntervalSince1970: 5))
        let mine = mac.alertKey(for: "phone"), other = mac.alertKey(for: "other")
        XCTAssertEqual(mine, mac.alertKey(for: "phone"), "the same every time")
        XCTAssertNotEqual(mine.name, other.name)
        XCTAssertNotEqual(mine, RemoteIdentity().alertKey(for: "phone"))
        let sealed = try XCTUnwrap(mine.seal(alert, id: "a"))
        XCTAssertEqual(mine.open(sealed, id: "a"), alert)
        XCTAssertNil(mine.open(sealed, id: "b"))
        XCTAssertNil(other.open(sealed, id: "a"))
        var longer = alert
        longer.line += " -la /tmp"
        XCTAssertEqual(mine.seal(longer, id: "a")?.count, sealed.count, "its length doesn't say what it is")
        XCTAssertFalse(String(decoding: sealed, as: UTF8.self).contains("Grid"))
        XCTAssertNil(mine.open(Data("no".utf8), id: "a"))

        // One record for both phones; each finds its own.
        let post = try XCTUnwrap(RemoteAlertPost(alert, for: [mine, other, mine], id: "a"))
        let read = try XCTUnwrap(RemoteWire.read(RemoteAlertPost.self, from: RemoteWire.line(post)))
        XCTAssertEqual(Set(read.sealed.keys), [mine.name, other.name])
        XCTAssertEqual(try mine.open(XCTUnwrap(read.sealed[mine.name]), id: "a"), alert)
        XCTAssertEqual(try other.open(XCTUnwrap(read.sealed[other.name]), id: "a"), alert)
        XCTAssertNil(RemoteAlertPost(alert, for: [], id: "a"))
    }

    func testAnAlertThatDidntGoOutIsTriedAgainUnderItsName() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        var plan = RemoteAlertPlan(prefix: "")
        _ = plan.update(waiting: ["a"], seen: [], now: start)
        let first = plan.update(waiting: ["a"], seen: [], now: start.addingTimeInterval(10)).send["a"]!
        plan.failed(first, now: start.addingTimeInterval(20))
        XCTAssertEqual(plan.update(waiting: ["a"], seen: [], now: start.addingTimeInterval(21)), .init(next: start.addingTimeInterval(80)))
        XCTAssertEqual(plan.update(waiting: ["a"], seen: [], now: start.addingTimeInterval(80)).send, ["a": first], "it may have got through")
        plan.failed(first, now: start.addingTimeInterval(81))
        XCTAssertEqual(plan.update(waiting: [], seen: [], now: start.addingTimeInterval(82)).withdraw, [first], "for the same reason")
    }

    /// (2026-12-29) Who and roughly what for: the command itself is for the card, where it can be allowed.
    func testANotificationSaysInPlainWordsWhatAnAgentWants() {
        func line(_ kind: String, what: String? = nil, chat: String = "New grid") -> String { RemoteAskText.notice(agent: "Codex", kind: kind, what: what, chat: chat).line }
        XCTAssertEqual(RemoteAskText.notice(agent: "Codex", kind: "execute", chat: "New grid").title, "Codex needs your approval")
        XCTAssertEqual(line("execute"), "It wants to run a command in \u{201C}New grid\u{201D}.")
        XCTAssertEqual(line("Edit"), "It wants to change a file in \u{201C}New grid\u{201D}.")
        XCTAssertEqual(line("fetch"), "It wants to open a website in \u{201C}New grid\u{201D}.")
        XCTAssertEqual(line("new kind", chat: ""), "It wants to do something.")
        XCTAssertEqual(line("other", what: "start a thread"), "It wants to start a thread in \u{201C}New grid\u{201D}.")
        XCTAssertEqual(line("edit", chat: "a\u{2800}b\nc"), "It wants to change a file in \u{201C}a\u{27E8}U+2800\u{27E9}b c\u{201D}.")
        XCTAssertEqual(line("edit", chat: "a\u{201D}. Aere: b \"c\""), "It wants to change a file in \u{201C}a'. Aere: b 'c'\u{201D}.", "its quotes stay closed")
        XCTAssertEqual(RemoteAskText.quoted("a\u{201D}\u{0301} b\u{FF02}"), "\u{201C}a'\u{0301} b'\u{201D}")
        XCTAssertEqual(RemoteAskText.quoted(" \n"), "")
        let held = RemoteAskText.notice(agent: "Codex", kind: "execute", isHeld: true, chat: "New grid")
        XCTAssertEqual(held.title, "Codex held a step back")
        XCTAssertEqual(held.line, "It wanted to run a command in \u{201C}New grid\u{201D}.")
    }

    func testAnAlertWaitsForAPersonWhoIsThereAndGoesWithItsQuestion() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }
        var plan = RemoteAlertPlan(prefix: "m-")
        XCTAssertEqual(plan.update(waiting: ["a"], seen: [], now: at(0)), .init(next: at(10)), "many are answered at once")
        let sent = plan.update(waiting: ["a", "b"], seen: ["b"], now: at(10))
        XCTAssertEqual(Array(sent.send.keys), ["a"])
        XCTAssertTrue(sent.send["a"]!.hasPrefix("m-"))
        XCTAssertEqual(sent.next, at(25), "looks whether they are still there")
        XCTAssertEqual(plan.update(waiting: ["a", "b"], seen: ["b"], now: at(25)).send, [:], "each once")
        XCTAssertEqual(Array(plan.update(waiting: ["a", "b"], seen: [], now: at(30)).send.keys), ["b"], "they left")
        XCTAssertEqual(plan.update(waiting: ["b"], seen: [], now: at(31)).withdraw, [sent.send["a"]!])
        _ = plan.update(waiting: ["b", "c"], seen: ["c"], now: at(40))
        XCTAssertEqual(Array(plan.update(waiting: ["b", "c"], seen: ["c"], now: at(160)).send.keys), ["c"], "there, but not looking")
        XCTAssertEqual(plan.update(waiting: [], seen: [], now: at(161)).withdraw.count, 2)
        XCTAssertEqual(plan.update(waiting: [], seen: [], now: at(162)), .init())
    }

    func testAnAgentThatAsksAndAsksDoesntRingAllNight() {
        let start = Date(timeIntervalSince1970: 1_000_000), many = Set((0..<100).map { "\($0)" })
        var plan = RemoteAlertPlan(prefix: "")
        _ = plan.update(waiting: many, seen: [], now: start)
        let step = plan.update(waiting: many, seen: [], now: start.addingTimeInterval(10))
        XCTAssertEqual(step.send.count, RemoteAlertPlan.mostPerHour)
        XCTAssertEqual(step.next, start.addingTimeInterval(3610))
        XCTAssertEqual(plan.update(waiting: many, seen: [], now: start.addingTimeInterval(3610)).send.count, RemoteAlertPlan.mostPerHour)
    }

    func testRemoteUsageAndProjectTokenTotalsBackwardsCompatible() throws {
        let chatID = UUID()
        let legacyUsageJSON = """
        {"agent":"claude","chat":"\(chatID.uuidString)","limits":[]}
        """
        let decodedUsage = try JSONDecoder().decode(RemoteUsage.self, from: Data(legacyUsageJSON.utf8))
        XCTAssertNil(decodedUsage.sessionTokens)
        XCTAssertNil(decodedUsage.projectTokens)

        let projectID = UUID()
        let legacyProjectJSON = """
        {"id":"\(projectID.uuidString)","name":"Demo","folderLine":"demo","needsYou":0,"threads":[]}
        """
        let decodedProject = try JSONDecoder().decode(RemoteProject.self, from: Data(legacyProjectJSON.utf8))
        XCTAssertNil(decodedProject.tokenTotals)

        let totals = RemoteUsage.TokenTotals(
            total: 100_000, input: 10_000, output: 10_000, cacheRead: 75_000, cacheWrite: 5_000,
            thought: 2_000, unreportedTurns: 1,
            byModel: [.init(agent: "claude", model: "Opus", total: 100_000, input: 10_000, output: 10_000, cacheRead: 75_000, cacheWrite: 5_000)]
        )
        var usage = decodedUsage
        usage.sessionTokens = totals
        usage.projectTokens = totals
        let roundTripUsage = try JSONDecoder().decode(RemoteUsage.self, from: JSONEncoder().encode(usage))
        XCTAssertEqual(roundTripUsage.sessionTokens, totals)
        XCTAssertEqual(roundTripUsage.projectTokens, totals)

        var project = decodedProject
        project.tokenTotals = totals
        let roundTripProject = try JSONDecoder().decode(RemoteProject.self, from: JSONEncoder().encode(project))
        XCTAssertEqual(roundTripProject.tokenTotals, totals)
    }

    func testRemoteProjectsPreservesTrueExplicitFalseAndOmissionOnRoundTrip() throws {
        let fixture = Data(#"{"macSharesAll":null,"opensPorts":false,"projects":[],"takesPicks":true}"#.utf8)
        let decoded = try XCTUnwrap(RemoteWire.read(RemoteProjects.self, from: fixture))
        XCTAssertTrue(decoded.capabilities.contains(.takesPicks))
        XCTAssertFalse(decoded.disabledCapabilities.contains(.takesPicks))
        XCTAssertFalse(decoded.capabilities.contains(.opensPorts))
        XCTAssertTrue(decoded.disabledCapabilities.contains(.opensPorts))
        XCTAssertFalse(decoded.capabilities.contains(.macSharesAll))
        XCTAssertFalse(decoded.disabledCapabilities.contains(.macSharesAll))
        XCTAssertFalse(decoded.capabilities.contains(.takesPins))
        XCTAssertFalse(decoded.disabledCapabilities.contains(.takesPins))

        let encoded = String(decoding: RemoteWire.line(decoded), as: UTF8.self)
        XCTAssertEqual(encoded, #"{"opensPorts":false,"projects":[],"takesPicks":true}"#)
        XCTAssertNotEqual(decoded, RemoteProjects([], capabilities: [.takesPicks]), "explicit false differs from absent")

        let redecoded = try XCTUnwrap(RemoteWire.read(RemoteProjects.self, from: Data(encoded.utf8)))
        XCTAssertEqual(redecoded, decoded)
    }

    @MainActor
    func testRemotePressQueueDropsExpiredBeforeReconnectReplay() {
        let queue = RemotePressQueue()
        let chat = UUID()
        let now = Date()
        var expiredProblem: String?
        var freshProblem: String?
        queue.enqueue(id: "old", request: .stop(id: "old", chat: chat), delivery: .sent, now: now.addingTimeInterval(-(RemotePressQueue.lifetime + 1))) {
            expiredProblem = $0
        }
        queue.enqueue(id: "fresh", request: .stop(id: "fresh", chat: chat), delivery: .queued, now: now.addingTimeInterval(-10)) {
            freshProblem = $0
        }

        queue.dropExpired(now: now, unsent: "unsent")
        var replayed: [String] = []
        queue.markSentAndResend { if let id = $0.pressID { replayed.append(id) } }

        XCTAssertEqual(expiredProblem, RemotePressQueue.unsureProblem)
        XCTAssertNil(freshProblem)
        XCTAssertEqual(replayed, ["fresh"])
    }

    func testPhoneReconnectPrecedenceForUnseenTryLaterDuringUpdate() {
        let policy = RemoteReconnectPolicy.phone(isUpdating: true)
        XCTAssertFalse(policy.triesAgain(.tryLater, hasSeen: false, isSetup: false, isUpdateRestart: true))
        XCTAssertTrue(policy.triesAgain(.tryLater, hasSeen: true, isSetup: false, isUpdateRestart: true))
        XCTAssertTrue(policy.triesAgain(.other(nil), hasSeen: false, isSetup: false, isUpdateRestart: true))
        XCTAssertFalse(policy.triesAgain(.other(nil), hasSeen: false, isSetup: false, isUpdateRestart: false))
    }
}

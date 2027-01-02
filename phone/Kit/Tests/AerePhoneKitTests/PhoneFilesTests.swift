import AereAgentKit
import AereAlertKit
@testable import AerePhoneKit
import Foundation
import XCTest

/// Photos and files that go with a message (docs/features/chat-media.md, "From the iPhone").
final class PhoneFilesTests: XCTestCase {
    private let chat = UUID(), other = UUID(), project = UUID()

    @MainActor private func wait(_ what: String, _ isSo: () -> Bool, line: UInt = #line) async {
        let end = Date().addingTimeInterval(5)
        while !isSo() {
            guard Date() < end else { return XCTFail("never: \(what)", line: line) }
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    @MainActor private func known(_ mac: FakeMac, takesFiles: Bool? = true, second: Double = 0.02) async -> PhoneLink {
        let me = RemoteIdentity(), key = RemoteSSHKey(), kept = PhoneMac(mac.link), keys = InMemoryPhoneKeys()
        _ = keys.save(me.secret, as: "identity")
        _ = keys.save(key.secret, as: kept.keyName)
        mac[\.keys] = [key.publicLine]
        mac[\.allowed] = [me.id]
        mac[\.takesFiles] = takesFiles
        mac[\.chats] = [chat: RemoteChat(id: chat, project: project, revision: 1, state: RemoteChatState(title: "Shop", agent: "claude", agentName: "Claude Code"), entries: [])]
        let link = PhoneLink(kept, world: mac.world(keys, second: second))
        link.wake()
        await wait("on") { link.isFresh }
        return link
    }

    private func bytes(_ count: Int) -> Data { Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 / 251) }) }
    private func sent(_ mac: FakeMac) -> [(text: String, files: [UUID]?)] { mac.requests.compactMap { if case .send(_, _, _, let text, let files, _, _, _) = $0 { (text, files) } else { nil } } }
    private func isKept(_ file: PhoneFile, _ link: PhoneLink) -> Bool { FileManager.default.fileExists(atPath: link.files.url(of: file).path) }

    @MainActor func testAMessageGoesOnceItsFilesAreThere() async throws {
        let mac = FakeMac(), link = await known(mac)
        let long = bytes(700_001), one = try link.files.add(long, name: "Shed/plan.pdf"), none = try link.files.add(Data(), name: "")
        XCTAssertEqual([one.name, none.name], ["Shed plan.pdf", "File"])
        link.send("", files: [one, none], project: project, chat: chat)
        link.send("And this", project: project, chat: chat)
        link.send("Elsewhere", project: project, chat: other)
        XCTAssertTrue(link.hasPresses, "the app waits for them before it leaves")
        await wait("said") { sent(mac).count == 3 }
        XCTAssertEqual(sent(mac).map(\.text), ["Elsewhere", RemoteWire.filesOnly(2), "And this"], "what was written after it waits for it, in its chat only")
        XCTAssertEqual(sent(mac)[1].files, [one.id, none.id])
        XCTAssertNil(sent(mac)[2].files)
        XCTAssertEqual(mac[\.files], [one.id: long, none.id: Data()])
        for case .file(_, let part) in mac.requests { XCTAssertLessThanOrEqual(part.data.count, RemoteWire.maxPartBytes) }
        await wait("shown") { link.outgoing.isEmpty }
        XCTAssertFalse(isKept(one, link) || isKept(none, link))
        link.sleep()
    }

    /// The line drops in the middle: it goes on from what that Mac has, and also when the app was away meanwhile.
    @MainActor func testItGoesOnWhereItStopped() async throws {
        let mac = FakeMac(), link = await known(mac)
        let long = bytes(900_000), file = try link.files.add(long, name: "a.mov")
        mac[\.stopsAt] = 200_000
        link.send("Look", files: [file], project: project, chat: chat)
        await wait("some of it") { (mac[\.files][file.id]?.count ?? 0) >= 200_000 }
        XCTAssertGreaterThan(try XCTUnwrap(link.progress(of: link.outgoing[0].id)), 0)
        link.sleep()
        XCTAssertNil(link.outgoing[0].problem, "it only waits")
        mac[\.stopsAt] = .max
        let before = mac.requests.count
        link.wake()
        await wait("said") { sent(mac).count == 1 }
        XCTAssertEqual(mac[\.files][file.id], long)
        let again = mac.requests[before...].reduce(0) { if case .file(_, let part) = $1 { $0 + part.data.count } else { $0 } }
        XCTAssertLessThan(again, 900_000, "not from the start")
        link.sleep()
    }

    @MainActor func testOneThatDoesntArriveCanBeChangedAndSentAgain() async throws {
        let mac = FakeMac(), link = await known(mac, takesFiles: nil)
        let file = try link.files.add(bytes(10), name: "a.txt")
        link.send("Read it", files: [file], project: project, chat: chat)
        await wait("refused") { link.undelivered.first?.problem?.contains("too old") == true }
        XCTAssertTrue(sent(mac).isEmpty)
        link.sendAgain(link.outgoing[0].id)
        XCTAssertEqual(link.outgoing[0].files, [file])
        await wait("refused again") { !link.undelivered.isEmpty }
        link.edit(link.outgoing[0].id)
        XCTAssertEqual(link.draft(project: project, chat: chat), "Read it")
        XCTAssertEqual(link.draftFiles(project: project, chat: chat), [file])
        XCTAssertTrue(isKept(file, link))
        // The app is ended and opened again.
        let kept = try JSONDecoder().decode(PhoneMac.self, from: JSONEncoder().encode(link.kept))
        XCTAssertEqual(PhoneLink(kept, world: mac.world()).draftFiles(project: project, chat: chat), [file])

        link.setDraftFiles([], project: project, chat: chat)
        link.send("", files: [file], project: project, chat: chat)
        await wait("refused") { !link.undelivered.isEmpty }
        link.setDraft("", project: project, chat: chat)
        link.edit(link.outgoing[0].id)
        XCTAssertEqual(link.draft(project: project, chat: chat), "", "nobody wrote those words")
        link.setDraftFiles([], project: project, chat: chat)
        link.send("Again", files: [file], project: project, chat: chat)
        await wait("refused") { !link.undelivered.isEmpty }
        link.discard(link.outgoing[0].id)
        XCTAssertFalse(isKept(file, link))
        link.sleep()
    }

    /// Taken back while its files are on their way: the message isn't sent, and what waited for it goes.
    @MainActor func testTakenBackOnItsWay() async throws {
        let mac = FakeMac(), link = await known(mac)
        let file = try link.files.add(bytes(400_000), name: "a.mov")
        mac[\.stopsAt] = 1
        link.send("Look", files: [file], project: project, chat: chat)
        link.send("Next", project: project, chat: chat)
        await wait("on its way") { mac[\.files][file.id] != nil }
        link.edit(link.outgoing[0].id)
        XCTAssertEqual(link.draftFiles(project: project, chat: chat), [file])
        await wait("the next one") { !sent(mac).isEmpty }
        XCTAssertEqual(sent(mac).map(\.text), ["Next"])
        link.sleep()
    }

    /// The first message of a new chat is taken back, or doesn't get there: the one written after it isn't lost.
    @MainActor func testWhatFollowsTheFirstMessage() async throws {
        let mac = FakeMac(), link = await known(mac)
        mac[\.plain] = []
        let file = try link.files.add(bytes(400_000), name: "a.mov")
        mac[\.stopsAt] = 1
        let new = link.startChat(agent: "codex", text: "Look", files: [file])
        link.send("Next", project: RemoteWire.noProject, chat: new)
        await wait("on its way") { mac[\.files][file.id] != nil }
        link.edit(link.outgoing[0].id)
        await wait("it starts the chat") { mac.requests.contains { if case .newChat(_, new, _, "codex", "Next", _, nil, _) = $0 { true } else { false } } }
        XCTAssertNil(link.start(of: UUID()))

        let lost = try link.files.add(bytes(10), name: "b.txt")
        link.files.remove([lost])
        let other = link.startChat(agent: "codex", text: "Look", files: [lost])
        link.send("Then this", project: RemoteWire.noProject, chat: other)
        await wait("both say so") { link.undelivered.count == 2 }
        XCTAssertFalse(sent(mac).contains { $0.text == "Then this" }, "there is no chat for it")
        link.sleep()
    }

    @MainActor func testTooManyFiles() async throws {
        let mac = FakeMac(), link = await known(mac)
        let files = try (0..<11).map { try link.files.add(bytes(5), name: "\($0).txt") }
        link.send("Look", files: files, project: project, chat: chat)
        XCTAssertEqual(link.undelivered.map(\.isTooLong), [true])
        XCTAssertFalse(mac.requests.contains { if case .file = $0 { true } else { false } })
        link.sleep()
    }

    /// The agent works: the message waits in line there, and its pictures stay until the chat has them.
    @MainActor func testItStaysWhileItWaitsInLine() async throws {
        let mac = FakeMac(), link = await known(mac)
        let file = try link.files.add(bytes(50), name: "a.jpg")
        link.watch(chat)
        await wait("chat") { link.chats[chat] != nil }
        link.send("Look", files: [file], project: project, chat: chat)
        await wait("there") { link.outgoing.first?.isThere == true }
        var line = RemoteChatChange(chat: chat, revision: 2), state = try XCTUnwrap(link.chats[chat]?.state)
        state.waiting = ["Look", "Mine"]
        line.state = state
        mac.send(.changed(line))
        await wait("in line") { link.chats[chat]?.state.waiting.count == 2 }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(link.outgoing.map(link.isInLine), [true])
        XCTAssertEqual(link.waiting(in: try XCTUnwrap(link.chats[chat])).map(\.text), ["Mine"], "not twice")
        XCTAssertTrue(isKept(file, link))
        var change = RemoteChatChange(chat: chat, revision: 3), entry = RemoteEntry(id: 1, kind: "user", text: "Look")
        entry.media = [RemoteMediaName(target: RemoteMediaName.sentScheme + file.id.uuidString, words: "a.jpg")]
        state.waiting = []
        (change.from, change.entries, change.state) = (0, [entry], state)
        mac.send(.changed(change))
        await wait("shown") { link.outgoing.isEmpty }
        link.sleep()
    }

    /// The first message to another agent didn't get there and is changed: its files are in the box it was written in again.
    @MainActor func testGoingOnWithAnotherAgentTakesTheFilesAlong() async throws {
        let mac = FakeMac(), link = await known(mac), none = RemoteWire.noProject
        let file = try link.files.add(bytes(5), name: "a.txt"), later = try link.files.add(bytes(5), name: "b.txt")
        mac[\.refusal] = "Not now."
        let new = link.startChat(agent: "codex", text: "Go on", files: [file], goesOnFrom: chat)
        await wait("refused") { link.undelivered.count == 1 }
        XCTAssertEqual(mac[\.files][file.id], bytes(5))
        XCTAssertTrue(mac.requests.contains { if case .newChat(_, new, nil, "codex", "Go on", RemoteChatSetup(picks: [:], goesOnFrom: chat), [file.id], nil) = $0 { true } else { false } })
        link.setDraft("And more", project: none, chat: new)
        link.setDraftFiles([later], project: none, chat: chat)
        link.edit(link.undelivered[0].id)
        link.moveDraft(from: new, to: chat)
        XCTAssertEqual(link.draft(project: none, chat: chat), "Go on\n\nAnd more")
        XCTAssertEqual(link.draftFiles(project: none, chat: chat), [file, later])
        XCTAssertTrue(link.draft(project: none, chat: new).isEmpty && link.draftFiles(project: none, chat: new).isEmpty && link.start(of: new) == nil)
        XCTAssertTrue(isKept(file, link) && isKept(later, link))
        link.sleep()
    }

    /// What waits there is sent now, taken back into the box or removed from here.
    @MainActor func testWhatWaitsIsChanged() async throws {
        let mac = FakeMac(), link = await known(mac)
        let file = try link.files.add(bytes(50), name: "a.jpg")
        link.watch(chat)
        await wait("chat") { link.chats[chat] != nil }
        link.send("Look", files: [file], project: project, chat: chat)
        await wait("there") { link.outgoing.first?.isThere == true }
        var state = try XCTUnwrap(link.chats[chat]?.state), revision = 1
        func say(_ waiting: [String], _ held: [RemoteHeld?]) async {
            revision += 1
            var change = RemoteChatChange(chat: chat, revision: revision)
            (state.waiting, state.held) = (waiting, held)
            change.state = state
            mac.send(.changed(change))
            await wait("said") { link.chats[chat]?.state.waiting == waiting }
        }
        // (One that says the same, with another picture, is another one.)
        await say(["Look"], [RemoteHeld(id: 2, hasMore: true, files: [UUID()])])
        XCTAssertNil(link.waiting(as: try XCTUnwrap(link.outgoing.first)))
        await say(["Look", "Mine", "With a file", "Read"], [RemoteHeld(id: 3, hasMore: true, files: [file.id]), RemoteHeld(id: 4), RemoteHeld(id: 5, hasMore: true, files: [UUID()]), nil])
        func now() -> [PhoneLink.Waiting] { link.chats[chat].map(link.waiting) ?? [] }
        func change(_ one: PhoneLink.Waiting, _ edit: RemoteQueueEdit, as message: UUID? = nil) async -> String? {
            guard let there = link.chats[chat] else { return "gone" }
            return await withCheckedContinuation { answer in link.change(one, in: there, edit, as: message) { answer.resume(returning: $0) } }
        }
        XCTAssertEqual(now().map(\.id), [4, 5, -1])
        XCTAssertEqual(now().map { link.mayTakeBack($0) }, [true, false, false], "that file is only there")
        let own = try XCTUnwrap(link.outgoing.first), look = try XCTUnwrap(link.waiting(as: own))
        XCTAssertEqual(look.held?.id, 3)
        XCTAssertTrue(link.mayTakeBack(look, as: own.id))

        // The agent has it by now: it goes back where it was, and out of the box.
        link.setDraft("And", project: project, chat: chat)
        mac[\.refusal] = "Too late."
        let mine = now()[0], refused = await change(mine, .takeBack)
        XCTAssertEqual(refused, "Too late.")
        XCTAssertEqual(link.draft(project: project, chat: chat), "And")
        XCTAssertEqual(now().map(\.id), [4, 5, -1])
        mac[\.refusal] = nil

        let one = await change(mine, .takeBack)
        XCTAssertNil(one)
        XCTAssertEqual(link.draft(project: project, chat: chat), "Mine\n\nAnd")
        XCTAssertEqual(now().map(\.id), [5, -1], "before that Mac's list says so")
        XCTAssertTrue(mac.requests.contains { if case .queue(_, chat, 4, "Mine", .takeBack) = $0 { true } else { false } })
        let two = await change(now()[0], .remove)
        XCTAssertNil(two)
        XCTAssertEqual(now().map(\.id), [-1])

        // Its picture comes back with it, and stays with it if the agent has it.
        mac[\.refusal] = "Too late."
        let late = await change(look, .takeBack, as: own.id)
        XCTAssertEqual(late, "Too late.")
        XCTAssertEqual(link.outgoing.map(\.id), [own.id])
        XCTAssertEqual(link.draft(project: project, chat: chat), "Mine\n\nAnd")
        XCTAssertEqual(link.draftFiles(project: project, chat: chat), [])
        mac[\.refusal] = nil
        let three = await change(look, .takeBack, as: own.id)
        XCTAssertNil(three)
        XCTAssertEqual(link.draft(project: project, chat: chat), "Look\n\nMine\n\nAnd")
        XCTAssertEqual(link.draftFiles(project: project, chat: chat), [file])
        XCTAssertTrue(link.outgoing.isEmpty && isKept(file, link))
        await say(["Read", "New"], [nil, RemoteHeld(id: 4)])
        XCTAssertEqual(now().map(\.text), ["Read"], "until its list was without it")
        await say(["Read"], [nil])
        XCTAssertEqual(link.chats[chat]?.state.held, [nil])
        await say(["Read", "New"], [nil, RemoteHeld(id: 4)])
        XCTAssertEqual(now().map(\.text), ["Read", "New"])

        // The answer never came: it stays in the box, for it may be nowhere else.
        link.setDraft("", project: project, chat: chat)
        link.setDraftFiles([], project: project, chat: chat)
        mac[\.answersPresses] = false
        let there = try XCTUnwrap(link.chats[chat]), new = now()[1]
        var said: String??
        link.change(new, in: there, .takeBack) { said = $0 }
        XCTAssertTrue(link.isTakingBack(in: chat), "nothing goes from this box meanwhile")
        await wait("asked") { mac.requests.contains { if case .queue(_, _, _, "New", .takeBack) = $0 { true } else { false } } }
        link.sleep()
        await wait("given up") { said != nil }
        XCTAssertNotNil(said ?? nil)
        XCTAssertEqual(link.draft(project: project, chat: chat), "New")
        XCTAssertFalse(link.isTakingBack(in: chat))
    }

    @MainActor func testFilesOfAGoneChatGo() async throws {
        let mac = FakeMac(), link = await known(mac)
        let file = try link.files.add(bytes(5), name: "a.txt"), kept = try link.files.add(bytes(5), name: "b.txt")
        mac[\.plain] = [RemoteThread(id: chat, title: "Shop", agent: "claude", agentName: "Claude Code", group: "idle")]
        link.setDraftFiles([file], project: RemoteWire.noProject, chat: other)
        link.setDraftFiles([kept], project: RemoteWire.noProject, chat: chat)
        link.sleep()
        link.wake()
        await wait("on") { link.isFresh }
        XCTAssertTrue(isKept(file, link), "it may only be missing in the list")
        for one in [file, kept] { try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-8 * 24 * 3600)], ofItemAtPath: link.files.url(of: one).path) }
        link.sleep()
        link.wake()
        await wait("on") { link.isFresh && link.draftFiles(project: RemoteWire.noProject, chat: other).isEmpty }
        XCTAssertFalse(isKept(file, link))
        XCTAssertTrue(isKept(kept, link))
        link.sleep()
    }

    /// The chat has it now: its picture is on the page before that Mac has given it back.
    @MainActor func testItsPictureStaysOnThePage() async throws {
        let mac = FakeMac(), link = await known(mac)
        let small = Data([1, 2, 3]), file = try link.files.add(bytes(50), name: "a.jpg", size: CGSize(width: 30, height: 40), small: small)
        link.watch(chat)
        await wait("chat") { link.chats[chat] != nil }
        link.send("Look", files: [file], project: project, chat: chat)
        await wait("there") { link.outgoing.first?.isThere == true }
        var change = RemoteChatChange(chat: chat, revision: 2), entry = RemoteEntry(id: 1, kind: "user", text: "Look")
        entry.files = ["a.jpg"]
        entry.media = [RemoteMediaName(target: RemoteMediaName.sentScheme + file.id.uuidString, words: "a.jpg")]
        (change.from, change.entries) = (0, [entry])
        mac.send(.changed(change))
        await wait("shown") { link.outgoing.isEmpty }
        let item = link.media.item(PhoneMediaName(entry.media![0]), in: chat)
        XCTAssertEqual(item.picture, small)
        XCTAssertEqual(item.shape, .picture(CGSize(width: 30, height: 40)))
        link.sleep()
    }

    @MainActor func testOnlyWhatIsNeededStays() async throws {
        let mac = FakeMac(), store = PhoneFiles(folder: mac.files), a = try store.add(bytes(3), name: "a"), b = try store.add(bytes(3), name: "b")
        store.keepOnly([a.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.url(of: a).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url(of: b).path))
        XCTAssertThrowsError(try store.add(mac.files, name: "a folder"))
        XCTAssertEqual(PhoneFiles.clean("../../x\n.txt"), "x .txt")
        XCTAssertEqual(PhoneFiles.clean(String(repeating: "a", count: 200) + ".jpeg").count, 75)
    }

    @MainActor func testTheMacThatIsntThereShowsThem() async throws {
        let macs = PhoneDemo.macs(), link = macs.links[0]
        macs.wake()
        await wait("fresh") { link.isFresh && link.takesFiles }
        let file = try link.files.add(bytes(300_000), name: "a.jpg")
        let new = link.startChat(agent: "claude", text: "", files: [file])
        link.watch(new)
        await wait("it") { link.chats[new]?.entries.first?.media?.count == 1 }
        XCTAssertEqual(link.chats[new]?.entries.first?.text, "Take a look at this file.")
        macs.sleep()
    }

    @MainActor func testEditingQueuedReplyPreservesStructuredReplyAcrossDraftsAndRejection() async throws {
        let mac = FakeMac(), link = await known(mac)
        link.watch(chat)
        await wait("chat") { link.chats[chat] != nil }

        let replyA = AgentMessageReply(messageID: 12, speaker: "Antigravity", excerpt: "All three Cue mockups are ready")
        let replyB = AgentMessageReply(messageID: 18, speaker: "Codex", excerpt: "Existing draft reply target")
        let wireReplyA = replyA.formattedMessage("Yes publish beta")

        var state = try XCTUnwrap(link.chats[chat]?.state), revision = 1
        func say(_ waiting: [String], _ held: [RemoteHeld?], _ replies: [AgentMessageReply?]?) async {
            revision += 1
            let targetRevision = revision
            var change = RemoteChatChange(chat: chat, revision: targetRevision)
            state.waiting = waiting
            state.held = held
            state.waitingReplies = replies
            change.state = state
            mac.send(.changed(change))
            await wait("said") {
                guard let current = link.chats[chat] else { return false }
                return current.revision == targetRevision && current.state.waiting == waiting && current.state.held == held
            }
        }
        func takeBack(_ one: PhoneLink.Waiting, as message: UUID? = nil) async -> String? {
            guard let there = link.chats[chat] else { return "gone" }
            return await withCheckedContinuation { answer in
                link.change(one, in: there, .takeBack, as: message) { answer.resume(returning: $0) }
            }
        }

        // Host-confirmed reply queued from another device (wire envelope + waitingReplies metadata).
        await say([wireReplyA], [RemoteHeld(id: 7)], [replyA])
        let waiting = try XCTUnwrap(link.chats[chat].flatMap { link.waiting(in: $0).first })
        XCTAssertEqual(waiting.replyTo, replyA)
        XCTAssertEqual(waiting.displayBody, "Yes publish beta")

        // 1. Rejected take-back with an existing plain draft rolls back text AND reply metadata cleanly.
        link.setDraft("Existing draft", project: project, chat: chat)
        link.setDraftReply(nil, project: project, chat: chat)
        mac[\.refusal] = "Too late."
        let rejected = await takeBack(waiting)
        XCTAssertEqual(rejected, "Too late.")
        XCTAssertEqual(link.draft(project: project, chat: chat), "Existing draft")
        XCTAssertNil(link.draftReply(project: project, chat: chat), "rejected take-back must roll back draftReply")
        mac[\.refusal] = nil

        // 2. Accepted take-back with existing plain draft strips raw wire envelope and restores structured reply.
        let accepted = await takeBack(waiting)
        XCTAssertNil(accepted)
        XCTAssertEqual(link.draft(project: project, chat: chat), "Yes publish beta\n\nExisting draft")
        XCTAssertEqual(link.draftReply(project: project, chat: chat), replyA)
        XCTAssertTrue(mac.requests.contains { if case .queue(_, chat, 7, wireReplyA, .takeBack) = $0 { true } else { false } },
                      "wire takeBack request still carries exact raw waiting text for host verification")

        // 3. Conflicting reply target (composer replies to B, queued item replies to A): refuses BEFORE sending
        // `.takeBack`, keeps queued reply A intact, and never merges A's words under B's reply target.
        await say([wireReplyA], [RemoteHeld(id: 8)], [replyA])
        let waitingConflict = try XCTUnwrap(link.chats[chat].flatMap { link.waiting(in: $0).first })
        link.setDraft("Another reply", project: project, chat: chat)
        link.setDraftReply(replyB, project: project, chat: chat)
        let requestsBeforeConflict = mac.requests.count
        let conflictError = await takeBack(waitingConflict)
        XCTAssertEqual(conflictError, PhoneLink.conflictingReplyEdit)
        XCTAssertEqual(mac.requests.count, requestsBeforeConflict, "must not send .takeBack when reply targets conflict")
        XCTAssertEqual(link.draft(project: project, chat: chat), "Another reply")
        XCTAssertEqual(link.draftReply(project: project, chat: chat), replyB)
        XCTAssertEqual(link.chats[chat].flatMap { link.waiting(in: $0).map(\.id) }, [8], "queued reply A stays intact")

        // 4. Same reply target (composer already replies to A): merges cleanly under A, and rolls back cleanly on rejection.
        link.setDraft("Keep mine", project: project, chat: chat)
        link.setDraftReply(replyA, project: project, chat: chat)
        mac[\.refusal] = "Too late."
        let rejectedSameTarget = await takeBack(waitingConflict)
        XCTAssertEqual(rejectedSameTarget, "Too late.")
        XCTAssertEqual(link.draft(project: project, chat: chat), "Keep mine")
        XCTAssertEqual(link.draftReply(project: project, chat: chat), replyA)
        mac[\.refusal] = nil

        let acceptedSameTarget = await takeBack(waitingConflict)
        XCTAssertNil(acceptedSameTarget)
        XCTAssertEqual(link.draft(project: project, chat: chat), "Yes publish beta\n\nKeep mine")
        XCTAssertEqual(link.draftReply(project: project, chat: chat), replyA)

        // 5. Editing a failed local `Outgoing` reply refuses on conflicting reply target B, and succeeds once cleared.
        link.setDraft("Draft for B", project: project, chat: chat)
        link.setDraftReply(replyB, project: project, chat: chat)
        mac[\.refusal] = "Try again."
        link.send("Retry this reply", project: project, chat: chat, replyTo: replyA)
        await wait("problem") { link.outgoing.first?.problem != nil }
        let failedID = try XCTUnwrap(link.outgoing.first?.id)
        link.edit(failedID)
        XCTAssertEqual(link.outgoing.map(\.id), [failedID], "conflicting reply keeps outgoing item intact")
        XCTAssertEqual(link.draft(project: project, chat: chat), "Draft for B")
        XCTAssertEqual(link.draftReply(project: project, chat: chat), replyB)

        link.setDraft("", project: project, chat: chat)
        link.setDraftReply(nil, project: project, chat: chat)
        link.edit(failedID)
        XCTAssertTrue(link.outgoing.isEmpty)
        XCTAssertEqual(link.draft(project: project, chat: chat), "Retry this reply")
        XCTAssertEqual(link.draftReply(project: project, chat: chat), replyA)
        mac[\.refusal] = nil
        link.sleep()
    }
}

@testable import Aere_Browser
@testable import AereAgentKit
import Foundation
import XCTest

/// (Folders in any chat, docs/features/agent-chats-and-folders.md) Folders that come into a chat while it goes on: what each agent is
/// told, when, and what the + menu shows of them.
extension AgentPaneUnitTests {
    // MARK: The agents

    func testAnACPAgentTakesFoldersIntoAChatThatGoesOn() async throws {
        let scratch = try makeScratch(), one = try folder("one", in: scratch), two = try folder("two", in: scratch)
        let (client, log, info) = try await startFake(["--changes-folders", "--config"], scratch: scratch, folder: scratch.folder)
        XCTAssertTrue(info.changesFolders)
        _ = try await client.setConfigOption("model", value: "haiku")
        _ = try await client.setConfigOption("mode", value: "acceptEdits")
        try await ask(client, "Hello")
        let heard = options(in: log).count

        let change = try await client.changeFolders([one, two])
        XCTAssertNil(change.sessionID, "the same chat goes on")
        XCTAssertEqual(change.options.first(where: \.isModel)?.currentValue, "haiku", "the agent opened it on its defaults")
        XCTAssertEqual(change.options.first { $0.id == "mode" }?.currentValue, "acceptEdits")
        try await ask(client, "roots")
        let has = await waitUntil { log.text.contains("\"additional\": [\"\(one.path)\", \"\(two.path)\"]") }
        XCTAssertTrue(has, log.text)
        XCTAssertFalse(options(in: log).dropFirst(heard).contains { $0.first { $0.id == "mode" }?.currentValue == "default" }, "nobody sees the defaults pass by")

        _ = try await client.changeFolders([])
        try await ask(client, "roots")
        let isOut = await waitUntil { log.text.contains("\"additional\": []") }
        XCTAssertTrue(isOut, "one that is taken out is gone there too: \(log.text)")
        await client.close()
    }

    /// Nothing was said yet: the agent has written nothing down that it could go on from.
    func testFoldersBeforeTheFirstMessageStartTheSessionAgain() async throws {
        let scratch = try makeScratch(), one = try folder("one", in: scratch), store = scratch.path("sessions.json")
        let (client, log, _) = try await startFake(["--changes-folders", "--config", "--sessions", store], scratch: scratch, folder: scratch.folder)
        _ = try await client.setConfigOption("mode", value: "plan")
        let change = try await client.changeFolders([one])
        XCTAssertNotNil(change.sessionID)
        XCTAssertEqual(change.options.first { $0.id == "mode" }?.currentValue, "plan")
        try await ask(client, "roots")
        let has = await waitUntil { log.text.contains("\"additional\": [\"\(one.path)\"]") }
        XCTAssertTrue(has, log.text)
        await client.close()
    }

    /// Antigravity can go on from it all the same, and has to: it never lets go of a folder that a session began with.
    func testAnAgentThatCanGoesOnBeforeTheFirstMessage() async throws {
        let scratch = try makeScratch(), one = try folder("one", in: scratch), store = scratch.path("sessions.json")
        let (client, log, _) = try await startFake(["--changes-folders", "--resumes-at-once", "--config", "--sessions", store], scratch: scratch, folder: scratch.folder)
        _ = try await client.setConfigOption("mode", value: "plan")
        let change = try await client.changeFolders([one])
        XCTAssertNil(change.sessionID, "no session began with the folder")
        XCTAssertEqual(change.options.first { $0.id == "mode" }?.currentValue, "plan")
        try await ask(client, "roots")
        let has = await waitUntil { log.text.contains("\"additional\": [\"\(one.path)\"]") }
        XCTAssertTrue(has, log.text)
        await client.close()
    }

    /// (Review) The mode picked while the agent opens its session anew goes before the one it had, whichever comes to it first.
    func testAModePickedMeanwhileStays() async throws {
        let scratch = try makeScratch(), one = try folder("one", in: scratch)
        let (client, _, _) = try await startFake(["--changes-folders", "--config"], scratch: scratch, folder: scratch.folder)
        _ = try await client.setConfigOption("mode", value: "acceptEdits")
        try await ask(client, "Hello")
        for (number, mode) in ["plan", "acceptEdits", "plan"].enumerated() {
            async let change = client.changeFolders(number % 2 == 0 ? [one] : [])
            for _ in 0..<number * 50 { await Task.yield() }
            _ = try await client.setConfigOption("mode", value: mode)
            _ = try await change
            let now = try await client.setConfigOption("model", value: "haiku").first { $0.id == "mode" }?.currentValue
            XCTAssertEqual(now, mode, "what the agent itself says")
        }
        await client.close()
    }

    func testAnAgentThatCantIsNotAsked() async throws {
        let scratch = try makeScratch(), one = try folder("one", in: scratch)
        let (client, _, info) = try await startFake(["--additional-dirs"], scratch: scratch, folder: scratch.folder)
        XCTAssertFalse(info.changesFolders)
        try await ask(client, "Hello")
        do {
            _ = try await client.changeFolders([one])
            XCTFail("it would be asked for something it doesn't know")
        } catch {}
        await client.close()
    }

    func testCodexGetsFoldersWithTheNextMessage() async throws {
        let scratch = try makeScratch(), own = try folder("own", in: scratch), one = try folder("one", in: scratch)
        let (client, log, info) = try await startFake(codex: true, ["--models"], scratch: scratch, folder: own)
        XCTAssertTrue(info.changesFolders)
        func settings() async throws -> [String: Any] {
            let before = log.text.components(separatedBy: "settings: ").count
            try await ask(client, "settings")
            let came = await waitUntil { log.text.components(separatedBy: "settings: ").count > before }
            XCTAssertTrue(came)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(XCTUnwrap(log.text.components(separatedBy: "settings: ").last).utf8)) as? [String: Any])
        }
        let without = try await settings()
        XCTAssertNil(without["runtimeWorkspaceRoots"], "a chat without any is as before")
        _ = try await client.changeFolders([one])
        let with = try await settings()
        XCTAssertEqual((with["runtimeWorkspaceRoots"] as? [String])?.last, one.path)
        XCTAssertEqual((with["runtimeWorkspaceRoots"] as? [String])?.count, 2, "its own first")
        _ = try await client.setConfigOption(CodexAppServerClient.permissionOptionID, value: "auto")
        let inMode = try await settings()
        XCTAssertEqual(((inMode["sandboxPolicy"] as? [String: Any])?["writableRoots"] as? [String])?.last, one.path, "a mode says itself where Codex may write")
        _ = try await client.changeFolders([])
        let after = try await settings()
        XCTAssertEqual((after["runtimeWorkspaceRoots"] as? [String])?.count, 1, "Codex keeps a folder until a list without it comes")
        await client.close()
    }

    // MARK: The chat

    func testAFolderJoinsWithTheNextMessage() async throws {
        let scratch = try makeScratch(), one = try folder("one", in: scratch), agent = FolderAgent()
        let chat = makeChat(with: agent, changesFolders: true, takesFoldersBack: true)
        XCTAssertTrue(chat.send("First", context: [], contextNames: nil))
        let runs = await waitUntil { agent.prompts.count == 1 }
        XCTAssertTrue(runs)
        chat.addFolder(AgentChatFolder(one, isGit: false, ownCopy: true))
        chat.addFolder(AgentChatFolder(one, isGit: false, ownCopy: true))
        XCTAssertEqual(chat.folders.map(\.name), ["one"], "once")
        XCTAssertFalse(chat.folders[0].ownCopy, "a plain folder has no copies")
        XCTAssertTrue(chat.isWaiting(chat.folders[0]))
        XCTAssertEqual(agent.changes, [], "never while it works: that would end its answer")
        agent.end()
        let isDone = await waitUntil { chat.phase == .ready }
        XCTAssertTrue(isDone)
        XCTAssertFalse(chat.isWaiting(chat.folders[0]))

        XCTAssertTrue(chat.send("Second", context: [], contextNames: nil))
        let runsAgain = await waitUntil { agent.prompts.count == 2 }
        XCTAssertTrue(runsAgain)
        XCTAssertEqual(agent.changes, [[one.standardizedFileURL]])
        XCTAssertEqual(agent.prompts[1].count, 1, "nothing is said about it: \(agent.prompts[1])")
        XCTAssertTrue(chat.folders[0].hasJoined)
        agent.end()
        _ = await waitUntil { chat.phase == .ready }

        chat.removeFolder(one)
        XCTAssertEqual(chat.folders, [])
        XCTAssertTrue(chat.send("Third", context: [], contextNames: nil))
        let runsOn = await waitUntil { agent.prompts.count == 3 }
        XCTAssertTrue(runsOn)
        XCTAssertEqual(agent.changes.last, [])
        XCTAssertEqual(chat.addedFolders, [], "nothing is left to keep")
        agent.end()
    }

    /// An agent may go on reading a folder that isn't in its list any more. The chat never keeps quiet about one that is still open to it.
    func testAFolderThatCantBeClosedIsSaid() async throws {
        let scratch = try makeScratch(), one = try folder("one", in: scratch), two = try folder("two", in: scratch), agent = FolderAgent()
        let chat = makeChat(with: agent, changesFolders: true)
        chat.addFolder(AgentChatFolder(one, isGit: false, ownCopy: false))
        func say(_ text: String) async {
            let count = agent.prompts.count
            XCTAssertTrue(chat.send(text, context: [], contextNames: nil))
            let runs = await waitUntil { agent.prompts.count == count + 1 }
            XCTAssertTrue(runs)
            agent.end()
            _ = await waitUntil { chat.phase == .ready }
        }
        func notices() -> [String] { chat.entries.compactMap { if case .notice(let text, _) = $0.kind { text } else { nil } } }
        await say("First")
        XCTAssertEqual(notices(), [])
        chat.removeFolder(one)
        await say("Second")
        await say("Third")
        XCTAssertEqual(notices(), ["Claude Code can still use one in this chat."], "once")
        XCTAssertEqual(agent.changes, [[one.standardizedFileURL]], "a shorter list would say that it is closed")
        chat.addFolder(AgentChatFolder(two, isGit: false, ownCopy: false))
        await say("Fourth")
        XCTAssertEqual(agent.changes.count, 2)
        XCTAssertEqual(chat.folders.map(\.name), ["two"])
        XCTAssertEqual(notices().count, 1)
    }

    /// An agent without a way for it is told once where the folder is.
    func testAnAgentThatTakesNoFoldersHearsOfThemWithTheMessage() async throws {
        let scratch = try makeScratch(), one = try folder("one", in: scratch), agent = FolderAgent(), chat = makeChat(with: agent, changesFolders: false)
        chat.addFolder(AgentChatFolder(one, isGit: false, ownCopy: false))
        for number in 1...2 {
            XCTAssertTrue(chat.send("Hello", context: [], contextNames: nil))
            let runs = await waitUntil { agent.prompts.count == number }
            XCTAssertTrue(runs)
            agent.end()
            _ = await waitUntil { chat.phase == .ready }
        }
        func folders(_ content: [AgentChatContent]) -> [String] { content.compactMap { if case .attachment(let file) = $0, file.isFolder { file.fileURL.path } else { nil } } }
        XCTAssertEqual(agent.prompts.map(folders), [[one.path], []])
    }

    func testAFolderIsKeptWithItsChat() throws {
        let scratch = try makeScratch(), one = try folder("one", in: scratch)
        var folder = AgentChatFolder(one, isGit: true, ownCopy: true)
        XCTAssertTrue(folder.needsCopy)
        XCTAssertNil(folder.place, "its agent never gets the person's files instead")
        folder.part.entry = try self.folder("copy", in: scratch)
        folder.hasJoined = true
        XCTAssertFalse(folder.needsCopy)
        let read = try JSONDecoder().decode(AgentChatFolder.self, from: JSONEncoder().encode(folder))
        XCTAssertEqual(read, folder)
        XCTAssertTrue(read.isAt(URL(fileURLWithPath: one.path + "/../one")))
        XCTAssertTrue(read.again.needsCopy && !read.again.hasJoined, "another chat makes a copy of its own")
    }

    // MARK: The menu

    func testTheFolderMenuShowsTheChatsFoldersFirst() throws {
        AgentWorkplaceMemory.resetForTests()
        addTeardownBlock { MainActor.assumeIsolated { AgentWorkplaceMemory.resetForTests() } }
        let scratch = try makeScratch(), one = try folder("one", in: scratch), two = try folder("two", in: scratch), three = try folder("three", in: scratch)
        for each in [three, two, one] { AgentWorkplaceMemory.noteRecent(each) }
        let picker = AgentFolderPicker()
        picker.reset()
        func shown(_ folders: [AgentFolderPicker.Folder], hidden: [URL] = []) -> [String] {
            picker.rows(folders, hidden: hidden, keyed: nil).map { $0.kind == .separator ? "-" : ($0.isOn ? "*" : "") + $0.title }
        }
        XCTAssertEqual(shown([]), ["one", "two", "three", "-", "Open a Folder…"], "Aere picks none by itself")
        let id = picker.rows([], keyed: nil)[1].id
        let own = AgentFolderPicker.Folder(url: two, ownCopy: true, isOpen: true)
        XCTAssertEqual(shown([own]), ["*two", "-", "one", "three", "-", "Open a Folder…"])
        XCTAssertEqual(picker.rows([own], keyed: nil).first?.id, id, "the row that was pressed is the row that glides")
        XCTAssertEqual(shown([own], hidden: [one]), ["*two", "-", "three", "-", "Open a Folder…"], "a project's own folders are in its threads anyway")
    }

    func testAFoldersPageOffersOnlyWhatCanBeDone() {
        let picker = AgentFolderPicker(), url = URL(fileURLWithPath: "/tmp/one", isDirectory: true)
        func ids(_ folder: AgentFolderPicker.Folder, isNewChat: Bool = false, project: String? = nil) -> [String] {
            picker.page(of: folder, isNewChat: isNewChat, project: project).filter { $0.kind != .separator }.map(\.id)
        }
        XCTAssertEqual(ids(.init(url: url, ownCopy: true, isOpen: true)), [AgentFolderPicker.ownCopyID, AgentFolderPicker.sameFolderID, AgentFolderPicker.showInFinderID, AgentFolderPicker.removeID])
        XCTAssertEqual(ids(.init(url: url, ownCopy: true), project: "Notes"), [AgentFolderPicker.showInFinderID, AgentFolderPicker.toProjectID, AgentFolderPicker.removeID], "its agent works there already")
        XCTAssertEqual(ids(.init(url: url, isFirst: true)), [AgentFolderPicker.showInFinderID, AgentFolderPicker.anotherFolderID], "its agent keeps the chat by it")
        XCTAssertEqual(ids(.init(url: url, isFirst: true), isNewChat: true).last, AgentFolderPicker.removeID)
    }

    // MARK: Helpers

    private func folder(_ name: String, in scratch: AgentPaneScratch) throws -> URL {
        let folder = scratch.folder.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func options(in log: AgentChatLog) -> [[AgentChatConfigOption]] {
        log.events.compactMap { if case .configOptions(let options) = $0 { options } else { nil } }
    }

    private func makeChat(with agent: FolderAgent, changesFolders: Bool, takesFoldersBack: Bool = false) -> AgentPaneChat {
        let choice = AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: [])
        let chat = AgentPaneChat(choice: choice, workplace: .sameFolder(FileManager.default.temporaryDirectory))
        addTeardownBlock { MainActor.assumeIsolated { chat.close() } }
        var info = AgentChatAgentInfo(name: "fake", version: nil, acceptsImages: false, acceptsEmbeddedContext: false)
        (info.changesFolders, info.acceptsAdditionalDirectories, info.takesFoldersBack) = (changesFolders, changesFolders, takesFoldersBack)
        agent.canChange = changesFolders
        chat.becomeReadyForTests(agent, info: info)
        return chat
    }
}

/// Its turns end when the test says so. It remembers what it was sent, and each list of folders.
private final class FolderAgent: AgentChatClient, @unchecked Sendable {
    let events: AsyncStream<AgentChatEvent>
    private let feed: AsyncStream<AgentChatEvent>.Continuation
    private let lock = NSLock()
    private var turn: CheckedContinuation<AgentChatStopReason, any Error>?
    private var sent: [[AgentChatContent]] = []
    private var lists: [[URL]] = []
    var canChange = true
    let sendsTurnEnded = false

    init() { (events, feed) = AsyncStream.makeStream() }
    var prompts: [[AgentChatContent]] { lock.withLock { sent } }
    var changes: [[URL]] { lock.withLock { lists } }

    func start() async throws -> AgentChatAgentInfo { .init(name: "fake", version: nil, acceptsImages: false, acceptsEmbeddedContext: false) }
    func newSession(_ options: AgentChatSessionOptions) async throws -> String { "s" }
    func prompt(_ content: [AgentChatContent]) async throws -> AgentChatStopReason {
        try await withCheckedThrowingContinuation { next in lock.withLock { sent.append(content); turn = next } }
    }
    func changeFolders(_ folders: [URL]) async throws -> AgentChatFolderChange {
        guard canChange else { throw AgentChatError.protocolError("no") }
        lock.withLock { lists.append(folders) }
        return AgentChatFolderChange(options: [])
    }
    func respond(to requestID: String, with answer: AgentChatPermissionAnswer) async {}
    func cancel() async { end() }
    func close() async { end() }
    func end() { lock.withLock { defer { turn = nil }; return turn }?.resume(returning: .endTurn) }
}

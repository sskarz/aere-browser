@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (Session history) The agent's OWN sessions in the pane, against the fake agent as a real child process for both
/// protocols: ACP `session/list` / `session/load` (Claude Code's adapter, Antigravity, Copilot) and Codex's `thread/list`
/// / `thread/resume`. The fake keeps its sessions in a JSON file (`--sessions`); a test writes one first as if it had been
/// started in a terminal. `AgentPaneChat` is driven directly (not the pane UI): list, reopen with the transcript, the
/// fallback to a new chat, and the last chat kept in `aere.agentPane.lastChat`.
extension AgentPaneE2ETests {
    // MARK: Helpers

    /// A session as the fake agent stores it (`turns`: user, agent, tool).
    private func historySession(_ id: String, cwd: String?, title: String?, name: String? = nil, updatedAt: TimeInterval,
                                turns: [[String: Any]]) -> [String: Any] {
        var session: [String: Any] = ["id": id, "updatedAt": updatedAt, "turns": turns]
        if let cwd { session["cwd"] = cwd }
        if let title { session["title"] = title }
        if let name { session["name"] = name }
        return session
    }

    private func writeHistory(_ sessions: [[String: Any]], scratch: AgentPaneScratch) throws -> String {
        let path = scratch.path("sessions.json")
        let data = try JSONSerialization.data(withJSONObject: ["sessions": sessions])
        try data.write(to: URL(fileURLWithPath: path))
        return path
    }

    private func readHistory(_ path: String) throws -> [[String: Any]] {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return (object["sessions"] as? [[String: Any]]) ?? []
    }

    /// Agents on, the real launcher and keys, every chat started as the fake agent with `extra` arguments.
    private func historySetup(codex: Bool, _ extra: [String], scratch: AgentPaneScratch) async throws {
        try await startAgentsForPane(scratch: scratch)
        AgentPaneLauncher.install()
        AgentPaneServices.testLaunchOverride = { [weak self] _ in
            try? self?.fakeLaunch(codex: codex, extra, scratch: scratch)
        }
        AgentPaneLastChat.clear()
        addTeardownBlock {
            MainActor.assumeIsolated {
                AgentPaneServices.resetForTests()
                AgentPaneLastChat.clear()
            }
        }
    }

    private func historyChoice(codex: Bool) -> AgentPaneAgentChoice {
        AgentPaneAgentChoice(kind: codex ? .codex : .claude, displayName: codex ? "Codex" : "Claude Code", isAvailable: true,
                             unavailableReason: nil, models: [])
    }

    /// A started chat (closed when the test ends).
    private func startHistoryChat(codex: Bool, resume: AgentPaneResume? = nil, lastChat: Bool = false) async throws -> AgentPaneChat {
        let chat = AgentPaneChat(choice: historyChoice(codex: codex), resume: resume, resumeIsLastChat: lastChat)
        addTeardownBlock { MainActor.assumeIsolated { chat.close() } }
        await chat.start()
        XCTAssertEqual(chat.phase, .ready, "the chat started: \(historyRows(chat))")
        return chat
    }

    /// The transcript as short lines: "user: …", "agent: …", "activity: done|running tools=N", "notice: …".
    private func historyRows(_ chat: AgentPaneChat) -> [String] {
        chat.entries.map { entry -> String in
            switch entry.kind {
            case .user(let text, _):
                return "user: \(text)"
            case .agent(let text):
                return "agent: \(text)"
            case .activity(let activity):
                let statuses = activity.tools.map(\.status.rawValue).joined(separator: ",")
                return "activity: \(activity.isRunning ? "running" : "done") tools=\(activity.tools.count) \(statuses)"
            case .notice(let text, _):
                return "notice: \(text)"
            case .card:
                return "card"
            }
        }
    }

    /// Sends one message and waits for the turn to end.
    private func historySend(_ chat: AgentPaneChat, _ text: String, expect: String) async {
        XCTAssertTrue(chat.send(text, context: [], contextNames: nil))
        let done = await waitUntil(timeout: 10) {
            chat.phase == .ready && chat.entries.contains { if case .agent(let reply) = $0.kind { reply.contains(expect) } else { false } }
        }
        XCTAssertTrue(done, "the turn ended with \(expect): \(historyRows(chat))")
    }

    // MARK: ACP

    func testACPListsTheAgentsOwnSessionsAndKeepsTheLastChat() async throws {
        let scratch = try makeScratch()
        let store = try writeHistory([
            historySession("term-1", cwd: "/tmp", title: "From the \u{202E}terminal " + String(repeating: "x", count: 400),
                           updatedAt: 1_700_000_000, turns: [["user": "hello there", "agent": "hi back"]]),
        ], scratch: scratch)
        try await historySetup(codex: false, ["--sessions", store, "--page-size", "1"], scratch: scratch)
        let chat = try await startHistoryChat(codex: false)
        XCTAssertTrue(chat.canListSessions)
        let id = try XCTUnwrap(chat.agentSessionID, "the agent's own session id is kept")
        XCTAssertNotEqual(id, "term-1")
        XCTAssertNil(AgentPaneLastChat.load(), "an empty chat isn't remembered (the agent hasn't written it yet)")

        await historySend(chat, "stream please", expect: "Hello, world")
        let last = try XCTUnwrap(AgentPaneLastChat.load(), "remembered with its first message")
        XCTAssertEqual(last.kind, .claude)
        XCTAssertEqual(last.sessionID, id)
        XCTAssertEqual(last.cwd, scratch.folder.path, "the folder the session runs in (needed to reopen it)")
        XCTAssertEqual(last.title, "stream please", "the first message names the chat")

        // Every session the agent keeps, newest first, one per page here (the agent's own paging).
        let first = try await chat.listSessions(cursor: nil)
        XCTAssertEqual(first.sessions.map(\.id), [id])
        XCTAssertEqual(first.sessions.first?.title, "stream please")
        XCTAssertNotNil(first.sessions.first?.updatedAt)
        let cursor = try XCTUnwrap(first.nextCursor, "more sessions on the next page")
        let second = try await chat.listSessions(cursor: cursor)
        XCTAssertNil(second.nextCursor)
        let terminal = try XCTUnwrap(second.sessions.first)
        XCTAssertEqual(terminal.id, "term-1", "a session started in a terminal is listed too")
        XCTAssertEqual(terminal.cwd, "/tmp")
        XCTAssertEqual(terminal.updatedAt, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertTrue(terminal.title.hasPrefix("From the terminal"), terminal.title)
        XCTAssertLessThanOrEqual(terminal.title.count, AgentChatSessionParsing.maxTitleCharacters)
        XCTAssertFalse(terminal.title.unicodeScalars.contains("\u{202E}"))

        // The fake kept the new session's turn in its own store: nothing of it is kept by Aere beyond the last chat.
        let stored = try readHistory(store)
        XCTAssertEqual((stored.first { ($0["id"] as? String) == id }?["turns"] as? [Any])?.count, 1)
    }

    func testACPReopensASessionWithItsTranscript() async throws {
        let scratch = try makeScratch()
        let store = try writeHistory([
            historySession("term-1", cwd: scratch.folder.path, title: "From the terminal", updatedAt: 1_700_000_000, turns: [
                ["user": "hello there", "agent": "hi back", "tool": true],
                ["user": "second question", "agent": "second answer"],
            ]),
        ], scratch: scratch)
        try await historySetup(codex: false, ["--sessions", store, "--config"], scratch: scratch)
        let chat = try await startHistoryChat(codex: false, resume: AgentPaneResume(id: "term-1", cwd: scratch.folder.path,
                                                                                     title: "From the terminal"))
        XCTAssertEqual(chat.agentSessionID, "term-1")
        XCTAssertFalse(chat.isReplayingHistory)
        XCTAssertEqual(historyRows(chat), [
            "user: hello there",                       // two user_message_chunks, one row
            "activity: done tools=1 completed",       // replayed tool calls ran in the past
            "agent: hi back",
            "user: second question",
            "agent: second answer",
        ])
        XCTAssertFalse(chat.configOptions.isEmpty, "the load answer's settings are read like session/new's")
        let last = try XCTUnwrap(AgentPaneLastChat.load())
        XCTAssertEqual(last.sessionID, "term-1")
        XCTAssertEqual(last.title, "From the terminal")
        XCTAssertEqual(last.cwd, scratch.folder.path)

        // The conversation goes on in the same session of the agent.
        await historySend(chat, "stream", expect: "Hello, world")
        let turns = try readHistory(store).first { ($0["id"] as? String) == "term-1" }?["turns"] as? [Any]
        XCTAssertEqual(turns?.count, 3)
    }

    /// The agent starts a reopened session in its own default: the chat still goes on as it was. Returns the chat's session.
    private func reopensInItsMode(codex: Bool, mode: String, settings: String, scratch: AgentPaneScratch) async throws -> String {
        let store = try writeHistory([], scratch: scratch)
        try await historySetup(codex: codex, ["--sessions", store] + (codex ? [] : ["--config"]), scratch: scratch)
        let first = try await startHistoryChat(codex: codex)
        func taken(_ chat: AgentPaneChat, _ value: String) async -> Bool {
            await waitUntil { AgentPanePermissionDefault.option(in: chat.configOptions)?.currentValue == value }
        }
        let started = await taken(first, settings)
        XCTAssertTrue(started)
        await historySend(first, "stream", expect: "Hello, world")
        let id = try XCTUnwrap(first.agentSessionID)
        XCTAssertEqual(AgentChatModes.mode(of: id, kind: first.choice.kind), settings)
        first.setOption(try XCTUnwrap(first.permissionOption).id, value: mode)
        let kept = await waitUntil { AgentChatModes.mode(of: id, kind: first.choice.kind) == mode }
        XCTAssertTrue(kept)
        first.close()

        let again = try await startHistoryChat(codex: codex, resume: AgentPaneResume(id: id, cwd: scratch.folder.path, title: nil))
        XCTAssertEqual(again.permissionOption?.currentValue, mode, "shown at once")
        let back = await taken(again, mode)
        XCTAssertTrue(back, "and the agent has it")
        XCTAssertEqual(AgentChatModes.mode(of: id, kind: first.choice.kind), mode, "its own default was never taken for the chat's mode")
        again.close()
        // Another chat still starts as Settings says.
        let new = try await startHistoryChat(codex: codex)
        let asSettings = await taken(new, settings)
        XCTAssertTrue(asSettings)
        new.close()
        return id
    }

    func testAReopenedChatIsInTheModeItWasIn() async throws {
        AgentPanePermissionDefault.current = .auto
        let scratch = try makeScratch()
        let id = try await reopensInItsMode(codex: false, mode: "plan", settings: "acceptEdits", scratch: scratch)

        // The agent doesn't go back to it: nothing is sent in another mode, until the person picks one.
        AgentPaneServices.testLaunchOverride = { [weak self] _ in
            try? self?.fakeLaunch(codex: false, ["--sessions", scratch.path("sessions.json"), "--config", "--stuck-mode"], scratch: scratch)
        }
        let stuck = try await startHistoryChat(codex: false, resume: AgentPaneResume(id: id, cwd: scratch.folder.path, title: nil))
        let rows = historyRows(stuck).count
        XCTAssertTrue(stuck.send("stream", context: [], contextNames: nil))
        let told = await waitUntil(timeout: 10) { stuck.phase == .ready && self.historyRows(stuck).last?.contains("didn't switch to this chat's mode") == true }
        XCTAssertTrue(told, "\(historyRows(stuck))")
        XCTAssertEqual(historyRows(stuck).count, rows + 2, "the message and the line, no answer")
        XCTAssertEqual(AgentChatModes.mode(of: id, kind: .claude), "plan")
        let option = try XCTUnwrap(stuck.permissionOption)
        XCTAssertEqual(option.currentValue, "default", "what it is really in")
        stuck.setOption(option.id, value: "default")
        XCTAssertTrue(stuck.send("think", context: [], contextNames: nil))
        let went = await waitUntil(timeout: 10) { stuck.phase == .ready && AgentChatModes.mode(of: id, kind: .claude) == "default" }
        XCTAssertTrue(went, "\(historyRows(stuck))")
    }

    /// The agent lists its modes a moment after its other settings: the chat's own is still taken.
    func testAReopenedChatIsInItsModeWhenTheModesComeLater() async throws {
        AgentPanePermissionDefault.current = .auto
        let scratch = try makeScratch()
        let store = try writeHistory([], scratch: scratch)
        try await historySetup(codex: false, ["--sessions", store, "--config", "--modes-late", "--restores-bypass"], scratch: scratch)
        let first = try await startHistoryChat(codex: false)
        await historySend(first, "stream", expect: "Hello, world")
        let id = try XCTUnwrap(first.agentSessionID)
        first.setOption(try XCTUnwrap(first.permissionOption).id, value: "default")
        let kept = await waitUntil { AgentChatModes.mode(of: id, kind: .claude) == "default" }
        XCTAssertTrue(kept)
        first.close()

        let again = try await startHistoryChat(codex: false, resume: AgentPaneResume(id: id, cwd: scratch.folder.path, title: nil))
        let back = await waitUntil { AgentPanePermissionDefault.option(in: again.configOptions)?.currentValue == "default" }
        XCTAssertTrue(back, "\(String(describing: again.permissionOption?.currentValue))")
        XCTAssertEqual(AgentChatModes.mode(of: id, kind: .claude), "default")
        again.close()
    }

    /// (iPhone) The mode was picked on the phone and the agent lists its modes late: no message goes in another one, however
    /// often it is sent.
    func testAModePickedOnThePhoneHoldsUntilTheModesCome() async throws {
        AgentPanePermissionDefault.current = .auto
        AgentPaneOptionsMemory.clear()
        let scratch = try makeScratch()
        try await historySetup(codex: false, ["--config", "--new-modes-late", "2"], scratch: scratch)
        let chat = AgentPaneChat(choice: historyChoice(codex: false))
        addTeardownBlock { MainActor.assumeIsolated { chat.close() } }
        chat.mustStart(in: "plan")
        await chat.start()
        for _ in 0..<2 {
            XCTAssertNil(chat.permissionOption, "no modes yet")
            XCTAssertTrue(chat.send("settings", context: [], contextNames: nil))
            let isBack = await waitUntil { chat.phase == .ready }
            XCTAssertTrue(isBack)
        }
        XCTAssertFalse(historyRows(chat).contains { $0.contains("mode=") }, "nothing went: \(historyRows(chat))")
        let listed = await waitUntil { AgentPanePermissionDefault.option(in: chat.configOptions) != nil }
        XCTAssertTrue(listed)
        await historySend(chat, "settings", expect: "mode=plan ")
    }

    /// The agent goes back to a mode that never asks by itself: the chat still starts as Settings says.
    func testAReopenedChatNeverComesBackInBypass() async throws {
        try await reopensOutOfBypass(settings: .auto, mode: "acceptEdits")
    }

    /// Settings leaves the mode to the agent: then the one its new chats start in.
    func testAReopenedChatNeverComesBackInBypassWithTheAgentsOwnDefault() async throws {
        try await reopensOutOfBypass(settings: .agentDefault, mode: "default")
    }
    func testAReopenedChatNeverComesBackInBypassWhenTheModesComeLater() async throws {
        try await reopensOutOfBypass(settings: .agentDefault, mode: "default", modesLate: true)
    }
    /// The chat is the first thing this agent does in Aere.
    func testAReopenedChatNeverComesBackInBypassFromAnAgentNeverSeen() async throws {
        try await reopensOutOfBypass(settings: .agentDefault, mode: "default", modesLate: true, forgetsAgent: true)
    }

    /// An older Aere kept the mode that never asks as the agent's default.
    func testAReopenedChatNeverComesBackInBypassFromAnOlderAeresDefault() async throws {
        try await reopensOutOfBypass(settings: .agentDefault, mode: "default", bypassIsKept: true)
    }

    private func reopensOutOfBypass(settings: AgentPanePermissionDefault, mode: String, modesLate: Bool = false,
                                    forgetsAgent: Bool = false, bypassIsKept: Bool = false) async throws {
        AgentPanePermissionDefault.current = settings
        AgentPaneOptionsMemory.clear()
        let scratch = try makeScratch()
        let store = try writeHistory([], scratch: scratch)
        try await historySetup(codex: false, ["--sessions", store, "--config", "--restores-bypass"] + (modesLate ? ["--modes-late"] : []),
                               scratch: scratch)
        let first = try await startHistoryChat(codex: false)
        await historySend(first, "stream", expect: "Hello, world")
        let id = try XCTUnwrap(first.agentSessionID)
        first.setOption(try XCTUnwrap(first.permissionOption).id, value: "bypassPermissions")
        let kept = await waitUntil { AgentChatModes.mode(of: id, kind: .claude) == "bypassPermissions" }
        XCTAssertTrue(kept)
        first.close()
        if forgetsAgent { AgentPaneOptionsMemory.clear() }
        if bypassIsKept {
            AgentPaneOptionsMemory.remember(AgentPaneOptionsMemory.last(for: .claude).map { option in
                var kept = option
                if option.category == "mode" { kept.currentValue = "bypassPermissions" }
                return kept
            }, for: .claude)
        }

        let again = try await startHistoryChat(codex: false, resume: AgentPaneResume(id: id, cwd: scratch.folder.path, title: nil))
        await historySend(again, "settings", expect: "mode=\(mode) ")  // the first message already isn't in the other one
        let asks = await waitUntil { AgentPanePermissionDefault.option(in: again.configOptions)?.currentValue == mode }
        XCTAssertTrue(asks, "\(String(describing: again.permissionOption?.currentValue))")
        XCTAssertEqual(again.permissionOption?.currentValue, mode)
        again.close()
    }

    func testAReopenedCodexChatIsInTheModeItWasIn() async throws {
        AgentPanePermissionDefault.current = .ask
        _ = try await reopensInItsMode(codex: true, mode: "auto", settings: "read-only", scratch: try makeScratch())
    }

    func testACPReopenMakesAnAereChatFolderAgainOrFallsBack() async throws {
        let scratch = try makeScratch()
        let gone = FileManager.default.temporaryDirectory
            .appendingPathComponent("aere-agent-chat-\(UUID().uuidString.lowercased())", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: gone) }
        let elsewhere = "/tmp/aere-pane-gone-\(UUID().uuidString.lowercased())"
        let store = try writeHistory([
            historySession("aere-1", cwd: gone.path, title: "An earlier Aere chat", updatedAt: 1_700_000_100,
                           turns: [["user": "first", "agent": "one"]]),
            historySession("moved-1", cwd: elsewhere, title: "A project that moved", updatedAt: 1_700_000_000,
                           turns: [["user": "second", "agent": "two"]]),
        ], scratch: scratch)
        try await historySetup(codex: false, ["--sessions", store], scratch: scratch)

        // The fake refuses a folder that doesn't exist: the Aere chat's removed temporary folder is made again.
        let chat = try await startHistoryChat(codex: false, resume: AgentPaneResume(id: "aere-1", cwd: gone.path, title: nil))
        XCTAssertEqual(historyRows(chat), ["user: first", "agent: one"])
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: gone.path, isDirectory: &isDirectory) && isDirectory.boolValue)
        let mode = try FileManager.default.attributesOfItem(atPath: gone.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o700)
        XCTAssertEqual(AgentPaneLastChat.load()?.cwd.map { URL(fileURLWithPath: $0).standardizedFileURL.path }, gone.standardizedFileURL.path)
        chat.close()

        // Any other folder that is gone isn't made: the session opens in the launch's own folder.
        let moved = try await startHistoryChat(codex: false, resume: AgentPaneResume(id: "moved-1", cwd: elsewhere, title: nil))
        XCTAssertEqual(historyRows(moved), ["user: second", "agent: two"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: elsewhere))
        XCTAssertEqual(AgentPaneLastChat.load()?.cwd, scratch.folder.path)
    }

    func testACPFailedReopenStartsANewChatWithANotice() async throws {
        let scratch = try makeScratch()
        let store = try writeHistory([], scratch: scratch)
        try await historySetup(codex: false, ["--sessions", store], scratch: scratch)
        let chat = try await startHistoryChat(codex: false, resume: AgentPaneResume(id: "missing", cwd: scratch.folder.path, title: "Old"))
        XCTAssertEqual(historyRows(chat), ["notice: Couldn't reopen that chat: Session not found: missing. This is a new one."])
        let id = try XCTUnwrap(chat.agentSessionID)
        XCTAssertNotEqual(id, "missing")
        XCTAssertNil(AgentPaneLastChat.load(), "the new session is remembered only with its first message")
        await historySend(chat, "stream", expect: "Hello, world")
        XCTAssertEqual(AgentPaneLastChat.load()?.sessionID, id, "the new session is the last chat now")
        XCTAssertEqual(AgentPaneLastChat.load()?.title, "stream", "the old title doesn't carry over")
        XCTAssertEqual(chat.title, "stream", "nor in the header")
    }

    /// (Bug 2026-12-13, "Couldn't reopen that chat: Resource not found") Claude Code writes a session only with its
    /// first prompt, but the pane remembered every new session at once: opening the pane, closing it without a message
    /// and opening it again tried to reopen a session that never existed. Now only a chat with a message is remembered.
    func testAnEmptyChatIsNotRememberedAndTheLastRealOneStillReopens() async throws {
        let scratch = try makeScratch()
        let store = try writeHistory([], scratch: scratch)
        try await historySetup(codex: false, ["--sessions", store, "--lazy-sessions"], scratch: scratch)

        let talked = try await startHistoryChat(codex: false)
        await historySend(talked, "stream", expect: "Hello, world")
        let id = try XCTUnwrap(talked.agentSessionID)
        XCTAssertEqual(AgentPaneLastChat.load()?.sessionID, id)
        talked.close()

        // A new chat that never gets a message isn't written by the agent: the last chat stays the one that was.
        let empty = try await startHistoryChat(codex: false)
        let emptyID = try XCTUnwrap(empty.agentSessionID)
        XCTAssertNotEqual(emptyID, id)
        empty.close()
        XCTAssertFalse(try readHistory(store).contains { ($0["id"] as? String) == emptyID }, "the agent never wrote it")
        let last = try XCTUnwrap(AgentPaneLastChat.load())
        XCTAssertEqual(last.sessionID, id)

        // Opening the pane again reopens it, with no notice.
        let back = try await startHistoryChat(codex: false, resume: last.resume, lastChat: true)
        XCTAssertEqual(back.agentSessionID, id)
        XCTAssertEqual(historyRows(back), ["user: stream", "agent: Hello, world"], "its transcript, no notice")
    }

    /// A saved last chat that can't be reopened any more (deleted, or saved by an older Aere before the agent wrote
    /// it) quietly becomes a new chat: no red notice, and it is forgotten so it isn't tried again.
    func testAStaleLastChatQuietlyStartsANewOneAndIsForgotten() async throws {
        let scratch = try makeScratch()
        let store = try writeHistory([], scratch: scratch)
        try await historySetup(codex: false, ["--sessions", store, "--lazy-sessions"], scratch: scratch)
        let stale = AgentPaneLastChat(kind: .claude, sessionID: "never-written", cwd: scratch.folder.path, title: nil)
        AgentPaneLastChat.save(stale)

        let chat = try await startHistoryChat(codex: false, resume: stale.resume, lastChat: true)
        XCTAssertEqual(historyRows(chat), [], "no notice: just a new chat")
        let id = try XCTUnwrap(chat.agentSessionID)
        XCTAssertNotEqual(id, "never-written")
        XCTAssertNil(AgentPaneLastChat.load(), "the stale chat is forgotten")
        await historySend(chat, "stream", expect: "Hello, world")
        XCTAssertEqual(AgentPaneLastChat.load()?.sessionID, id)
    }

    /// Any other failure (here: the agent can't load in that folder) keeps the saved chat and says why.
    func testALastChatThatFailsForAnotherReasonIsKeptWithANotice() async throws {
        let scratch = try makeScratch()
        let store = try writeHistory([], scratch: scratch)
        try await historySetup(codex: false, ["--sessions", store, "--load-error", "The session store is busy"], scratch: scratch)
        let saved = AgentPaneLastChat(kind: .claude, sessionID: "real-1", cwd: scratch.folder.path, title: "Kept")
        AgentPaneLastChat.save(saved)
        let chat = try await startHistoryChat(codex: false, resume: saved.resume, lastChat: true)
        XCTAssertEqual(historyRows(chat), ["notice: Couldn't reopen that chat: The session store is busy. This is a new one."])
        // `savedAt` is stamped when it is saved (the chooser's "2 h ago"); the chat itself is what must be kept.
        var kept = AgentPaneLastChat.load()
        kept?.savedAt = nil
        XCTAssertEqual(kept, saved, "kept, to try again next time")
    }

    /// (2026-12-25) A chat that carries on from another can't be opened just now: the new chat in its place isn't told of what
    /// was said before, and the earlier one still has it when it opens again, with Aere's note as Aere's.
    func testWhatAChatCarriesOnFromStaysItsOwnWhenItCantBeOpened() async throws {
        let scratch = try makeScratch()
        EarlierChats.resetForTests()
        EarlierChats.folderOverride = scratch.folder.appendingPathComponent("Earlier Chats", isDirectory: true)
        addTeardownBlock {
            MainActor.assumeIsolated {
                EarlierChats.resetForTests()
                EarlierChats.folderOverride = nil
            }
        }
        let key = ArtifactCards.chatKey(.claude, sessionID: "real-1")
        EarlierChats.carry([.init(type: "user", text: "rename the export button")], key: UUID(), kind: .codex, title: "Export", isInProject: false, to: key)
        let note = "Picking up from \"Export\" (Codex)."
        let store = try writeHistory([historySession("real-1", cwd: scratch.folder.path, title: "Export", updatedAt: 1_700_000_000,
                                                     turns: [["user": note, "agent": "On it"]])], scratch: scratch)
        func opened() async -> AgentPaneChat {
            let chat = AgentPaneChat(choice: historyChoice(codex: false), resume: AgentPaneResume(id: "real-1", cwd: scratch.folder.path, title: "Export"))
            chat.savedKey = key
            addTeardownBlock { MainActor.assumeIsolated { chat.close() } }
            await chat.start()
            return chat
        }
        try await historySetup(codex: false, ["--sessions", store, "--load-error", "The session store is busy"], scratch: scratch)
        let new = await opened()
        XCTAssertEqual(new.phase, .ready, "\(historyRows(new))")
        XCTAssertNotEqual(new.projectKey, key)
        XCTAssertFalse(EarlierChats.has(new.projectKey), "a new chat")
        XCTAssertTrue(EarlierChats.has(key))
        new.close()

        // (Not `historySetup` again: with agents on already, no second socket comes.)
        AgentPaneServices.testLaunchOverride = { [weak self] _ in try? self?.fakeLaunch(codex: false, ["--sessions", store], scratch: scratch) }
        let again = await opened()
        XCTAssertEqual(again.projectKey, key)
        XCTAssertEqual(historyRows(again).first, "user: " + note)
        XCTAssertEqual(again.entries.first?.from, "your chat with Codex")
        XCTAssertTrue(EarlierChats.has(again.projectKey))
    }

    func testAStaleLastChatOfAnAgentWithoutHistoryIsForgottenQuietly() async throws {
        let scratch = try makeScratch()
        try await historySetup(codex: false, ["--no-history"], scratch: scratch)
        AgentPaneLastChat.save(AgentPaneLastChat(kind: .claude, sessionID: "sess-1", cwd: nil, title: nil))
        let chat = try await startHistoryChat(codex: false, resume: AgentPaneResume(id: "sess-1", cwd: nil, title: nil), lastChat: true)
        XCTAssertEqual(historyRows(chat), [])
        XCTAssertNil(AgentPaneLastChat.load())
    }

    func testACPAgentWithoutHistoryStartsANewChat() async throws {
        let scratch = try makeScratch()
        try await historySetup(codex: false, ["--no-history"], scratch: scratch)
        let chat = try await startHistoryChat(codex: false, resume: AgentPaneResume(id: "sess-1", cwd: nil, title: nil))
        XCTAssertFalse(chat.canListSessions)
        XCTAssertEqual(historyRows(chat), ["notice: Couldn't reopen that chat: Claude Code can't reopen its earlier chats. This is a new one."])
        do {
            _ = try await chat.listSessions(cursor: nil)
            XCTFail("an agent that doesn't list its sessions is never asked")
        } catch {}
        XCTAssertNil(AgentPaneLastChat.load(), "an agent that can't reopen chats isn't reopened next time")
    }

    func testListSessionsBeforeTheChatIsReadyThrows() async throws {
        let chat = AgentPaneChat(choice: historyChoice(codex: false))
        do {
            _ = try await chat.listSessions(cursor: nil)
            XCTFail("a chat that hasn't started can't list")
        } catch {}
        XCTAssertNil(chat.agentSessionID)
    }

    // MARK: Codex

    func testCodexListsThreadsAndReopensOneWithItsTranscript() async throws {
        let scratch = try makeScratch()
        let store = try writeHistory([
            historySession("thr-term", cwd: scratch.folder.path, title: nil, name: "Named in the terminal", updatedAt: 1_700_000_200,
                           turns: [["user": "look at main.swift", "agent": "it prints hi", "tool": true],
                                   ["user": "and now?", "agent": "now it prints bye"]]),
            historySession("thr-preview", cwd: "/tmp", title: nil, updatedAt: 1_700_000_000,
                           turns: [["user": "first message is the preview", "agent": "ok"]]),
        ], scratch: scratch)
        try await historySetup(codex: true, ["--sessions", store], scratch: scratch)

        let listing = try await startHistoryChat(codex: true)
        XCTAssertTrue(listing.canListSessions)
        let page = try await listing.listSessions(cursor: nil)
        let byID = Dictionary(uniqueKeysWithValues: page.sessions.map { ($0.id, $0) })
        XCTAssertEqual(byID["thr-term"]?.title, "Named in the terminal", "the thread's name")
        XCTAssertEqual(byID["thr-preview"]?.title, "first message is the preview", "else its preview")
        XCTAssertEqual(byID["thr-term"]?.updatedAt, Date(timeIntervalSince1970: 1_700_000_200), "unix seconds")
        XCTAssertEqual(byID["thr-preview"]?.cwd, "/tmp")
        XCTAssertNotNil(listing.agentSessionID.flatMap { byID[$0] }, "the chat's own new thread is listed too")
        XCTAssertNil(page.nextCursor)
        listing.close()

        let chat = try await startHistoryChat(codex: true, resume: AgentPaneResume(id: "thr-term", cwd: scratch.folder.path,
                                                                                    title: "Named in the terminal"))
        XCTAssertEqual(chat.agentSessionID, "thr-term")
        XCTAssertEqual(historyRows(chat), [
            "user: look at main.swift",               // the text part; the picture is left out
            "agent: it prints hi",                    // other items (commands) aren't replayed
            "user: and now?",
            "agent: now it prints bye",
        ])
        XCTAssertEqual(AgentPaneLastChat.load()?.sessionID, "thr-term")
        XCTAssertEqual(AgentPaneLastChat.load()?.title, "Named in the terminal")

        // thread/resume carried Aere's MCP server and the folder, no forced policy.
        await historySend(chat, "caps", expect: "config:")
        let reply = chat.entries.compactMap { if case .agent(let text) = $0.kind { text } else { nil } }.last ?? ""
        XCTAssertTrue(reply.contains("\"threadId\": \"thr-term\""), reply)
        XCTAssertTrue(reply.contains("mcp_servers"), reply)
        XCTAssertFalse(reply.contains("approvalPolicy"), reply)
        XCTAssertFalse(reply.contains("sandbox"), reply)
        let turns = try readHistory(store).first { ($0["id"] as? String) == "thr-term" }?["turns"] as? [Any]
        XCTAssertEqual(turns?.count, 3, "the turn went to the same thread")
    }

    func testCodexResumeWithoutTurnsAndFailedResume() async throws {
        let scratch = try makeScratch()
        let store = try writeHistory([
            historySession("thr-1", cwd: scratch.folder.path, title: nil, updatedAt: 1_700_000_000,
                           turns: [["user": "hidden", "agent": "hidden too"]]),
        ], scratch: scratch)
        try await historySetup(codex: true, ["--sessions", store, "--no-turns"], scratch: scratch)
        let quiet = try await startHistoryChat(codex: true, resume: AgentPaneResume(id: "thr-1", cwd: scratch.folder.path, title: nil))
        XCTAssertEqual(quiet.agentSessionID, "thr-1")
        XCTAssertEqual(historyRows(quiet), [], "an answer without turns reopens with an empty transcript")
        quiet.close()

        let chat = try await startHistoryChat(codex: true, resume: AgentPaneResume(id: "thr-gone", cwd: nil, title: nil))
        XCTAssertEqual(historyRows(chat), ["notice: Couldn't reopen that chat: no rollout found for thread id thr-gone. This is a new one."])
        let id = try XCTUnwrap(chat.agentSessionID)
        XCTAssertNotEqual(id, "thr-gone")
        XCTAssertEqual(AgentPaneLastChat.load()?.sessionID, "thr-1", "the new thread is remembered only with its first message")
        await historySend(chat, "stream", expect: "Hello, world")
        XCTAssertEqual(AgentPaneLastChat.load()?.sessionID, id)
    }
}

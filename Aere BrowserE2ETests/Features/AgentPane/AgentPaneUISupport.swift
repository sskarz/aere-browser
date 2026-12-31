@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18 Phase 5, pane-ui) Helpers for the Agent pane's view tests (`AgentPaneE2ETests+Pane*.swift`).
///
/// `FakePaneChatClient` is an in-process stand-in for an agent process, used where a test needs to script exact
/// streams (chunk timing, tool calls, a permission question, an exit). Its behaviour follows a tag in the message:
///   `[slow]`   streams "tick " until cancelled (stop reason `cancelled`);
///   `[step]`   runs one step until stopped;
///   `[tools]`  thinks, runs three tools (one with input and output), sends a plan, then answers;
///   `[ask]`    asks permission (allow_once / reject_once) and answers with the option chosen (or ends `cancelled`);
///              `[ask always]` has an allow_always too;
///   `[exit]`   the "process" exits with code 3;
///   `[silent]` ends its turn without a word;
///   `[lines]`  answers a line (~70 characters) per chunk every `lineDelay`, like Antigravity, with one tool call
///              between two lines (smooth reveal);
///   anything else echoes the message and every context block it got ("You said: …", "---", block text).
/// The final pane tests also run through the real launcher and the fake ACP agent process (acp-client stream).
@MainActor
final class FakePaneChatClient: AgentChatClient {
    nonisolated let events: AsyncStream<AgentChatEvent>
    private nonisolated let continuation: AsyncStream<AgentChatEvent>.Continuation
    let kind: AgentPaneAgentKind
    private(set) var started = false
    private(set) var closed = false
    private(set) var sessionOptions: AgentChatSessionOptions?
    private(set) var prompts: [[AgentChatContent]] = []
    private(set) var answers: [AgentChatPermissionAnswer] = []
    private(set) var recordedPermissions: [(id: String, answer: AgentChatPermissionAnswer)] = []
    private(set) var cancels = 0
    private var cancelled = false
    private var slowTurnEnds = false
    /// Ends a `[slow]` turn by itself, as if the agent were done.
    func endSlowTurn() { slowTurnEnds = true }
    private var permissionWaiter: CheckedContinuation<AgentChatPermissionAnswer, Never>?
    var chunkDelay: TimeInterval = 0.01
    /// (Smooth reveal) The pause after each `[lines]` chunk.
    var lineDelay: TimeInterval = 0.15
    var acceptsEmbeddedContext = true
    /// (Chat redesign) Whether it takes pictures, the settings it offers after `newSession`, and the changes asked for.
    var acceptsImages = false
    var offeredOptions: [AgentChatConfigOption] = []
    /// Slash commands it lists after `newSession` (as `available_commands_update`).
    var offeredCommands: [AgentChatCommand] = []
    private(set) var optionChanges: [(id: String, value: String)] = []
    /// A change fails with this (the pane shows a notice and keeps the old value).
    var optionError: AgentChatError?
    /// (Session history) The agent's own earlier chats; nil = it can't list or reopen any. A reopened one replays
    /// `replay` (user, agent) pairs.
    var history: [AgentChatSessionSummary]?
    var replay: [String: [(user: String, agent: String)]] = [:]
    /// The replay stays half-way while this is true; then the reopen fails, when asked to.
    var heldLoad: () async -> Void = {}
    var loadFailsAfterReplay = false
    var loadError = AgentChatError.protocolError("Internal error")
    private(set) var loaded: [String] = []
    private(set) var listCalls = 0
    /// (History fix) `listSessions` gets no answer while this is set (until the client closes).
    var listHangs = false
    /// Shared by every fake: no two chats ever have the same session id, as with the real agents. (2026-12-16) Counted per
    /// client, the new chat box had the id of the chat just closed, and the sidebar took that chat for open.
    private static var sessionCounter = 0

    /// Whether it promises a `.turnEnded` marker (it never sends one; only the promise is read).
    nonisolated let sendsTurnEnded: Bool

    /// (Chat UI while agents work) The "agent program" pid the pane sees (nil: none, like a test double).
    nonisolated(unsafe) var fakeProcessIdentifier: Int32?
    nonisolated var processIdentifier: Int32? { fakeProcessIdentifier }

    init(kind: AgentPaneAgentKind, sendsTurnEnded: Bool = false) {
        self.kind = kind
        self.sendsTurnEnded = sendsTurnEnded
        let (stream, continuation) = AsyncStream<AgentChatEvent>.makeStream()
        events = stream
        self.continuation = continuation
    }

    var isAlive: Bool { started && !closed }

    /// Thrown by `start()` (a signed-out agent: `.notSignedIn`).
    var startError: AgentChatError?
    /// (PR agent commands) Commands ("compact") whose turn shows nothing, as OpenCode's and Antigravity's /compact; the
    /// usage they report then (nil: none).
    var silentCommands: Set<String> = []
    var usageAfterCommand: AgentChatUsage?
    /// What it says about its plan right after a new session (nil: nothing).
    var usageOnStart: AgentChatUsage?
    /// (Second review) Its program ends right after it made a new session (nothing written to it yet).
    var exitsAfterNewSession = false
    /// (Second review) A reopened session lists its settings (Claude Code's adapter does).
    var listsOptionsOnLoad = false
    /// `start()` waits until `releaseStart()` (a real agent's program takes a second or two to come up) or `close()`.
    var holdsStart = false
    /// Meanwhile macOS asks the person to confirm that a saved key may be read (OpenCode).
    var asksToConfirm = false
    private var startWaiter: CheckedContinuation<Void, Never>?

    func releaseStart() {
        holdsStart = false
        startWaiter?.resume()
        startWaiter = nil
    }

    func start() async throws -> AgentChatAgentInfo {
        guard !closed else { throw AgentChatError.closed }
        if asksToConfirm { await AgentSecretQuestion.isUp?(true) }
        if holdsStart { await withCheckedContinuation { startWaiter = $0 } }
        if asksToConfirm { await AgentSecretQuestion.isUp?(false) }
        guard !closed else { throw AgentChatError.closed }
        if let startError { throw startError }
        started = true
        var info = AgentChatAgentInfo(name: "fake-\(kind.rawValue)", version: "1.0", acceptsImages: acceptsImages,
                                      acceptsEmbeddedContext: acceptsEmbeddedContext,
                                      canListSessions: history != nil, canLoadSessions: history != nil)
        info.canDeleteSessions = history != nil && deletesSessions
        info.acceptsAdditionalDirectories = acceptsAdditionalDirectories
        info.changesFolders = acceptsAdditionalDirectories
        info.acceptsInstructions = acceptsInstructions
        info.steering = steering
        return info
    }

    /// (Project skills) Whether it takes extra roots, as Claude Code and Antigravity do.
    var acceptsAdditionalDirectories = true
    /// The folders it was given while the chat went on, each time all of them.
    private(set) var folderChanges: [[URL]] = []
    func changeFolders(_ folders: [URL]) async throws -> AgentChatFolderChange {
        guard !closed else { throw AgentChatError.closed }
        guard acceptsAdditionalDirectories, !inTurn else { throw AgentChatError.protocolError("not now") }
        folderChanges.append(folders)
        return AgentChatFolderChange(options: offeredOptions)
    }
    /// (Project instructions) Whether it takes words to add to its own instructions, as every agent but an old one does.
    var acceptsInstructions = true

    /// (2026-12-17, queueing) How it takes a message into a running turn, and the messages it was steered.
    var steering: AgentChatSteering = .none
    private(set) var steers: [String] = []
    private var inTurn = false

    /// A turn runs: the message joins it, and the agent says it read it a moment later (like Codex's `userMessage`).
    func steer(_ content: [AgentChatContent]) async -> AgentChatSteerOutcome {
        guard steering != .none, !closed else { return .refused(nil) }
        guard inTurn, !cancelled else { return .noTurnRunning }
        steers.append(content.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined())
        Task { @MainActor [weak self] in
            await self?.pause()
            self?.emit(.steerRead)
        }
        return .joinedTurn
    }

    /// (2026-12-16) Whether it deletes its own sessions (with a history), and the ids it was asked to delete.
    var deletesSessions = true
    private(set) var deletedSessions: [String] = []

    func deleteSession(_ id: String) async throws {
        guard !closed else { throw AgentChatError.closed }
        guard history != nil, deletesSessions else { throw AgentChatError.protocolError("This agent can't delete its sessions.") }
        deletedSessions.append(id)
        history?.removeAll { $0.id == id }
    }

    func newSession(_ options: AgentChatSessionOptions) async throws -> String {
        guard !closed else { throw AgentChatError.closed }
        sessionOptions = options
        if !offeredOptions.isEmpty { emit(.configOptions(offeredOptions)) }
        if !offeredCommands.isEmpty { emit(.commands(offeredCommands)) }
        if let usageOnStart { emit(.usage(usageOnStart)) }
        Self.sessionCounter += 1
        if exitsAfterNewSession { emit(.exited(1)) }
        return history == nil ? "fake-session-1" : "fake-\(kind.rawValue)-new-\(Self.sessionCounter)"
    }

    func listSessions(cursor: String?) async throws -> AgentChatSessionPage {
        guard let history else { throw AgentChatError.protocolError("no session/list") }
        listCalls += 1
        while listHangs, !closed { try await Task.sleep(for: .milliseconds(50)) }
        guard !closed else { throw AgentChatError.closed }
        // Two per page, so "Show more" has something to do.
        let start = Int(cursor ?? "0") ?? 0
        let slice = Array(history.dropFirst(start).prefix(2))
        let next = start + 2 < history.count ? String(start + 2) : nil
        return AgentChatSessionPage(sessions: slice, nextCursor: next)
    }

    func loadSession(_ id: String, cwd: String?, options: AgentChatSessionOptions) async throws -> String {
        guard !closed else { throw AgentChatError.closed }
        guard let history, history.contains(where: { $0.id == id }) || id.hasPrefix("fake-\(kind.rawValue)-new-") else {
            throw AgentChatError.protocolError("Session not found: \(id)")
        }
        sessionOptions = options
        loaded.append(id)
        // (Second review) As the real adapters do: a reopened session lists its settings too (at the agent's defaults).
        if listsOptionsOnLoad, !offeredOptions.isEmpty { emit(.configOptions(offeredOptions)) }
        for turn in replay[id] ?? [] {
            emit(.userMessageChunk(turn.user))
            if !turn.agent.isEmpty { emit(.messageChunk(turn.agent)) }
        }
        await heldLoad()
        if loadFailsAfterReplay { throw loadError }
        emit(.historyLoaded)
        return id
    }

    func sessionWorkingDirectory() async -> String? {
        if exitsAfterNewSession { for _ in 0..<50 { await Task.yield() } }  // (the exit is handled meanwhile)
        return history == nil ? nil : "/tmp"
    }

    /// Optional test hook invoked inside `setConfigOption` to simulate dynamic per-model option changes or refusals.
    var onSetOption: ((String, String, inout [AgentChatConfigOption]) throws -> Void)?

    func setConfigOption(_ id: String, value: String) async throws -> [AgentChatConfigOption] {
        try? await Task.sleep(nanoseconds: 30_000_000)
        if let optionError { throw optionError }
        guard let index = offeredOptions.firstIndex(where: { $0.id == id }) else { throw AgentChatError.protocolError("no \(id)") }
        optionChanges.append((id, value))
        if let onSetOption {
            try onSetOption(id, value, &offeredOptions)
        } else {
            offeredOptions[index].currentValue = value
        }
        return offeredOptions
    }

    /// Settings like Claude Code's adapter offers (model with groups, mode, thinking).
    static let sampleOptions: [AgentChatConfigOption] = [
        AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "sonnet", choices: [
            .init(value: "opus", name: "Opus 4.5", description: "Most capable", group: "Claude"),
            .init(value: "sonnet", name: "Sonnet 4.5 (recommended)", description: "Fast and smart", group: "Claude"),
            .init(value: "haiku", name: "Haiku 4.5", description: "Fastest", group: "Other"),
        ]),
        AgentChatConfigOption(id: "mode", name: "Mode", category: "mode", currentValue: "default", choices: [
            .init(value: "default", name: "Ask first"), .init(value: "plan", name: "Plan"), .init(value: "acceptEdits", name: "Auto edit"),
        ]),
        AgentChatConfigOption(id: "thought", name: "Thinking", category: "thought_level", currentValue: "medium", choices: [
            .init(value: "low", name: "Low"), .init(value: "medium", name: "Medium"), .init(value: "high", name: "High"),
        ]),
    ]

    /// (Smooth reveal) Line-sized chunks, as Antigravity sends them (one line of about 70 characters each).
    static let sampleLines = [
        "The first line of the answer arrives in one piece, the way some do.\n",
        "A second line follows about a hundred and fifty milliseconds later.\n",
        "Each piece is real text the agent sent; nothing here is made up.\n",
        "After a tool call, the answer carries on in a new paragraph below.\n",
        "And the last line closes the answer before the turn comes to an end.\n",
    ]

    /// 320 by 200 pixels.
    static let samplePicture: Data = {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 320, pixelsHigh: 200, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        for x in 0..<320 { for y in 0..<200 { bitmap.setColor(NSColor(red: CGFloat(x) / 320, green: 0.5, blue: CGFloat(y) / 200, alpha: 1), atX: x, y: y) } }
        return bitmap.representation(using: .png, properties: [:])!
    }()

    /// Two seconds of silence (8 kHz, 8 bits).
    static let sampleSound: Data = {
        func number(_ value: UInt32, _ bytes: Int) -> [UInt8] { (0..<bytes).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
        let count: UInt32 = 16_000
        return Data(Array("RIFF".utf8) + number(36 + count, 4) + Array("WAVEfmt ".utf8) + number(16, 4) + number(1, 2) + number(1, 2) + number(8000, 4)
            + number(8000, 4) + number(1, 2) + number(8, 2) + Array("data".utf8) + number(count, 4)) + Data(repeating: 128, count: Int(count))
    }()

    static let sampleMarkdown = """
        # Release notes

        Here is **bold**, *italic*, `inline code` and a [link](https://example.com/docs).

        - first item
        - second item
          - nested item
        - [x] done task

        1. one
        2. two

        ```swift
        let answer = 42 // the answer
        print("hi")
        ```

        | File | Size |
        |:-----|-----:|
        | a.txt | 12 |
        | b.txt | 340 |

        > A quoted line.

        ---

        Done.
        """

    private func pause() async {
        try? await Task.sleep(nanoseconds: UInt64(max(0.001, chunkDelay) * 1_000_000_000))
    }

    private func emit(_ event: AgentChatEvent) { continuation.yield(event) }
    /// Tests: an event outside any scripted turn (a stray live echo).
    func emitForTests(_ event: AgentChatEvent) { emit(event) }

    func prompt(_ content: [AgentChatContent]) async throws -> AgentChatStopReason {
        guard !closed else { throw AgentChatError.closed }
        prompts.append(content)
        cancelled = false
        inTurn = true
        defer { inTurn = false }
        guard case .text(let message)? = content.first else { return .endTurn }
        let words = content.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined(separator: "\n")
        if words.contains("[signed-out half way]") {
            emit(.messageChunk("Half of the answer"))
            throw AgentChatError.notSignedIn("Authentication required")
        }
        if words.contains("[signed-out]") { throw AgentChatError.notSignedIn("Authentication required") }
        if message.hasPrefix("/"), silentCommands.contains(String(message.dropFirst().prefix { !$0.isWhitespace })) {
            if let usageAfterCommand { emit(.usage(usageAfterCommand)) }
            await pause()
            return .endTurn
        }
        if message.contains("[goal-turn]") {
            // Like Codex's /goal: the turn's end marker, then at once a turn of the agent's own, all before `prompt`
            // returns (the chat handles the answer only a moment later).
            emit(.messageChunk("Goal set."))
            emit(.turnEnded(.endTurn))
            emit(.background(tasks: 0, inTurn: true))
            emit(.messageChunk("Working on the goal."))
            emit(.background(tasks: 0, inTurn: false))
            return .endTurn
        }
        if message.contains("[media]") {
            var step = AgentChatToolCall(id: "media-1", title: "Take a screenshot", kind: "other", status: .completed)
            step.media = [AgentChatMedia(source: .data(Self.samplePicture), type: .png, name: "screen.png")]
            emit(.toolCall(step))
            emit(.messageChunk("Here they are:"))
            emit(.media(AgentChatMedia(source: .data(Self.samplePicture), type: .png, name: "The keyboard")))
            emit(.media(AgentChatMedia(source: .data(Self.sampleSound), type: .wav, name: "A beep")))
            emit(.messageChunk("And ![from the web](https://pictures.aere-test.com/k.png) that waits."))
            return .endTurn
        }
        if message.contains("[markdown]") {
            let text = Self.sampleMarkdown
            var index = text.startIndex
            while index < text.endIndex {
                let end = text.index(index, offsetBy: 17, limitedBy: text.endIndex) ?? text.endIndex
                emit(.messageChunk(String(text[index..<end])))
                index = end
                await pause()
            }
            return .endTurn
        }
        if message.contains("[diff]") {
            emit(.toolCall(AgentChatToolCall(id: "e1", title: "Edit main.swift", kind: "edit", status: .inProgress,
                                             paths: ["/tmp/project/main.swift"])))
            await pause()
            emit(.toolCallUpdate(AgentChatToolCall(id: "e1", title: "", kind: "edit", status: .completed, diffs: [
                AgentChatDiff(path: "/tmp/project/main.swift", oldText: "let a = 1\nprint(a)\n", newText: "let a = 2\nprint(a)\n"),
            ])))
            emit(.toolCall(AgentChatToolCall(id: "e2", title: "swift build", kind: "execute", status: .failed, output: "error: boom")))
            await pause()
            emit(.messageChunk("Edited."))
            return .endTurn
        }
        if message.contains("[lines]") {
            for (number, line) in Self.sampleLines.enumerated() where !closed && !cancelled {
                emit(.messageChunk(line))
                if number == 2 {
                    // Right behind the line, while it still types out: the line must show before the tool's row.
                    emit(.toolCall(AgentChatToolCall(id: "l1", title: "read the page", kind: "read", status: .completed)))
                }
                try? await Task.sleep(nanoseconds: UInt64(lineDelay * 1_000_000_000))
            }
            return .endTurn
        }
        if message.contains("[slow]") {
            slowTurnEnds = false
            while !cancelled && !closed && !slowTurnEnds {
                emit(.messageChunk("tick "))
                await pause()
            }
            return slowTurnEnds ? .endTurn : .cancelled
        }
        if message.contains("[step]") {
            emit(.toolCall(AgentChatToolCall(id: "s1", title: "Read /tmp/project/Notes.md", kind: "read", status: .completed)))
            emit(.toolCall(AgentChatToolCall(id: "s2", title: "Search \"ink trails\"", kind: "fetch", status: .inProgress)))
            while !cancelled, !closed { await pause() }
            return .cancelled
        }
        if message.contains("[silent]") { return .endTurn }
        if message.contains("[agent-error]") {
            // Like codex: an error event, then the failed turn with the same words.
            let why = "The 'gpt-x' model is not supported when using Codex with a ChatGPT account."
            emit(.failed(why))
            await pause()
            throw AgentChatError.agentError(why)
        }
        // (Not where Aere's note about an earlier chat quotes it.)
        if message.contains("[exit]"), !message.hasPrefix(EarlierChats.noteStart) {
            emit(.exited(3))
            closed = true
            continuation.finish()
            // The exit is heard first, as from a real one.
            await pause()
            throw AgentChatError.closed
        }
        if message.contains("[tools]") {
            for word in ["Looking ", "at ", "the ", "page."] {
                emit(.thoughtChunk(word))
                await pause()
            }
            emit(.plan([AgentChatPlanEntry(content: "Open the page", status: .completed),
                        AgentChatPlanEntry(content: "Read the list", status: .inProgress),
                        AgentChatPlanEntry(content: "Write the summary", status: .pending)]))
            emit(.toolCall(AgentChatToolCall(id: "t1", title: "read the page", kind: "read", status: .inProgress,
                                             detail: "{\"mode\":\"overview\"}")))
            await pause()
            emit(.toolCallUpdate(AgentChatToolCall(id: "t1", title: "", kind: "read", status: .completed,
                                                   output: "heading “Fixture”; 3 links")))
            emit(.toolCall(AgentChatToolCall(id: "t2", title: "click ‘More’", kind: "click", status: .completed)))
            emit(.toolCall(AgentChatToolCall(id: "t3", title: "wait for the page", kind: "wait", status: .completed)))
            await pause()
            for word in ["Done ", "with ", "tools."] {
                emit(.messageChunk(word))
                await pause()
            }
            return .endTurn
        }
        if message.contains("[late-tools]") {
            // (Chat UI while agents work) Like Antigravity: a step finishes after the text that followed it, and one
            // never says it finished before the turn ends.
            emit(.toolCall(AgentChatToolCall(id: "a1", title: "aere read --mode text", kind: "execute", status: .inProgress)))
            await pause()
            emit(.messageChunk("Reading the page. "))
            await pause()
            emit(.toolCallUpdate(AgentChatToolCall(id: "a1", title: "", kind: "execute", status: .completed, output: "Page text")))
            emit(.toolCall(AgentChatToolCall(id: "a2", title: "start_thread", kind: "other", status: .inProgress)))
            await pause()
            emit(.messageChunk("Done."))
            return .endTurn
        }
        if message.contains("[aere-ask]") {
            // (Chat UI while agents work) Antigravity asks before every MCP tool, Aere's ask_person too, in raw JSON.
            emit(.permissionRequest(AgentChatPermissionRequest(
                id: "p\(prompts.count)", toolCall: AgentChatToolCall(id: "t8", title: "mcp_aere_ask_person", kind: "other", status: .pending,
                                                                    detail: #"{"options":["Yes","No"],"question":"Ship it today?"}"#),
                options: [.init(id: "allow", name: "Allow once", kind: "allow_once"),
                          .init(id: "reject", name: "Reject", kind: "reject_once")])))
            let answer = await withCheckedContinuation { self.permissionWaiter = $0 }
            answers.append(answer)
            if case .selected(let option) = answer { emit(.messageChunk("Answer: \(option)")) }
            return answer == .cancelled ? .cancelled : .endTurn
        }
        if message.contains("[approve-plan]") {
            // (Plan card) Claude Code's plan, above 4 KB, and its own answers.
            var call = AgentChatToolCall(id: "e\(prompts.count)", title: "Approve Plan", kind: "switch_mode", status: .pending,
                                         detail: #"{"planFilePath":"/tmp/plans/hello.md"}"#)
            call.plan = AgentPaneUIFixtures.longPlan
            emit(.toolCall(call))
            emit(.permissionRequest(AgentChatPermissionRequest(id: "p\(prompts.count)", toolCall: call, options: [
                .init(id: "default", name: "Yes, manually approve edits", kind: "allow_once"),
                .init(id: "auto", name: "Yes, and use auto mode", kind: "allow_always"),
                .init(id: "bypass", name: "Yes, and bypass permissions", kind: "allow_always"),
                .init(id: "reject", name: "No, keep planning", kind: "reject_once")])))
            let answer = await withCheckedContinuation { self.permissionWaiter = $0 }
            answers.append(answer)
            call.status = answer == .selected(optionID: "reject") || answer == .cancelled ? .failed : .completed
            call.output = "Answered."
            emit(.toolCallUpdate(call))
            if case .selected(let option) = answer { emit(.messageChunk("Answer: \(option)")) }
            return answer == .cancelled ? .cancelled : .endTurn
        }
        if message.contains("[question]") {
            // (Decision cards) The agent's own question (as Claude Code's AskUserQuestion arrives).
            emit(.permissionRequest(.asking(AgentChatQuestion(header: "Library", text: "Which date library?",
                                                              options: [.init(label: "date-fns", detail: "Small"), .init(label: "Luxon")],
                                                              allowsOther: true), id: "q\(prompts.count)")))
            let answer = await withCheckedContinuation { self.permissionWaiter = $0 }
            answers.append(answer)
            switch answer {
            case .cancelled: return .cancelled
            case .selected(let option): emit(.messageChunk("Answer: \(option)"))
            case .answered(let words): emit(.messageChunk("Answer: \(words.joined(separator: ", "))"))
            case .back, .keep: break
            }
            return .endTurn
        }
        if message.contains("[later-questions]") {
            // (2026-12-22) Codex outside its Plan mode: it asks and works on (until `endSlowTurn`), or ends its turn ("idle").
            emit(.asked(AgentChatAsked(id: "call_\(prompts.count)", questions: [
                AgentChatQuestion(text: "Which channel?", options: [.init(label: "#releases (Recommended)"), .init(label: "#general")],
                                  allowsOther: true),
                AgentChatQuestion(text: "What should it say?", options: [], allowsOther: true),
            ], text: "Which channel?\n- #releases (Recommended)\n- #general\n\nWhat should it say?")))
            slowTurnEnds = message.contains("idle")
            while !cancelled, !closed, !slowTurnEnds { await pause() }
            return cancelled ? .cancelled : .endTurn
        }
        if message.contains("[questions]") {
            // (Question card) Three questions asked together, as Claude Code's form: one card at a time, ‹ goes back.
            var asked = [
                AgentChatQuestion(header: "Channel", text: "Which channel?",
                                  options: [.init(label: "#releases (Recommended)", detail: "Only release news"), .init(label: "#general")],
                                  allowsOther: true),
                AgentChatQuestion(header: "Contents", text: "What goes in it?",
                                  options: [.init(label: "News"), .init(label: "Download link"), .init(label: "Known issues")], multiSelect: true),
                AgentChatQuestion(header: "Token", text: "Paste the webhook", options: [], isSecret: true),
            ]
            for index in asked.indices { asked[index].position = (index, asked.count) }
            var run = AgentChatQuestionRun(asked)
            var step = 0
            while true {
                step += 1
                await pause()
                emit(.permissionRequest(.asking(run.current, id: "f\(prompts.count).\(step)", form: "form\(prompts.count)")))
                let answer = await withCheckedContinuation { self.permissionWaiter = $0 }
                answers.append(answer)
                switch run.take(answer) {
                case .ask: continue
                case .cancelled: return .cancelled
                case .finished:
                    emit(.messageChunk("Answers: " + run.answers.map { $0?.joined(separator: "+") ?? "-" }.joined(separator: " | ")))
                    return .endTurn
                }
            }
        }
        if message.contains("[ask]") || message.contains("[ask always]") {
            emit(.permissionRequest(AgentChatPermissionRequest(
                id: "p1", toolCall: AgentChatToolCall(id: "t9", title: "Run `ls` in the project", kind: "execute",
                                                      status: .pending, detail: #"{"command":"ls -la"}"#),
                options: [.init(id: "allow", name: "Allow once", kind: "allow_once"),
                          .init(id: "reject", name: "Reject", kind: "reject_once")]
                    + (message.contains("[ask always]") ? [.init(id: "always", name: "Always allow", kind: "allow_always")] : []))))
            let answer = await withCheckedContinuation { self.permissionWaiter = $0 }
            answers.append(answer)
            switch answer {
            case .cancelled: return .cancelled
            case .selected(let option):
                emit(.messageChunk("Answer: \(option)"))
                return .endTurn
            case .answered(let words):
                emit(.messageChunk("Answer: \(words.joined(separator: ", "))"))
                return .endTurn
            case .back, .keep: return .endTurn
            }
        }
        // Echo, chunked.
        var reply = "You said: \(message). Context blocks: \(content.count - 1)."
        for block in content.dropFirst() {
            switch block {
            case .text(let text): reply += "\n---\n" + text
            case .resource(let uri, _, _, let text): reply += "\n---\n[\(uri)]\n" + text
            case .attachment(let file): reply += "\n---\n[attachment \(file.name) \(file.mimeType) \(file.byteCount)]"
            }
        }
        var index = reply.startIndex
        while index < reply.endIndex {
            let end = reply.index(index, offsetBy: 24, limitedBy: reply.endIndex) ?? reply.endIndex
            emit(.messageChunk(String(reply[index..<end])))
            index = end
            await pause()
        }
        return .endTurn
    }

    func respond(to requestID: String, with answer: AgentChatPermissionAnswer) async {
        recordedPermissions.append((id: requestID, answer: answer))
        let waiter = permissionWaiter
        permissionWaiter = nil
        waiter?.resume(returning: answer)
    }

    func cancel() async {
        cancels += 1
        cancelled = true
        if let waiter = permissionWaiter {
            permissionWaiter = nil
            waiter.resume(returning: .cancelled)
        }
    }

    func close() async {
        guard !closed else { return }
        closed = true
        cancelled = true
        permissionWaiter?.resume(returning: .cancelled)
        permissionWaiter = nil
        releaseStart()
        continuation.finish()
    }

    /// Everything the agent was sent, as one string (context blocks included).
    var allSentText: String {
        prompts.flatMap { $0 }.map { block -> String in
            switch block {
            case .text(let text): return text
            case .resource(let uri, let title, _, let text): return "\(uri) \(title) \(text)"
            case .attachment(let file): return "attachment \(file.name) \(file.mimeType)"
            }
        }.joined(separator: "\n")
    }
}

/// The pane's launcher for these tests: Claude available, Codex not installed, made clients kept for checks.
@MainActor
final class FakePaneLauncher: AgentPaneLaunching {
    private(set) var clients: [FakePaneChatClient] = []
    private(set) var serversIssued: [AgentSessionID] = []
    var choiceList: [AgentPaneAgentChoice] = [
        AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil,
                             models: []),
        AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: false,
                             unavailableReason: "Codex isn't installed (no `codex` on your PATH).", models: []),
    ]
    var chunkDelay: TimeInterval = 0.01
    /// Each new client's `start()` waits for its `releaseStart()`.
    var holdsStart = false
    /// macOS asks the person to confirm something while it starts.
    var asksToConfirm = false
    /// (Session history) The earlier chats each kind's clients list (none: the agent can't list or reopen).
    var historyByKind: [AgentPaneAgentKind: [AgentChatSessionSummary]] = [:]
    /// Claude as it is: it lists, reopens and deletes its own chats. (Without a history the fake can do none of it, so a delete
    /// asks first, as its chat couldn't go on after Undo, and says that the agent keeps its copy.)
    func claudeKeepsSessions() { historyByKind[.claude] = historyByKind[.claude] ?? [] }
    var replay: [String: [(user: String, agent: String)]] = [:]
    /// (2026-12-16) Agents whose clients can't delete their sessions; the sessions any client was asked to delete.
    var keepsSessionsKinds: Set<AgentPaneAgentKind> = []
    var deletedSessions: [String] { clients.flatMap(\.deletedSessions) }

    /// Set: a reopened session's replay stays half-way (what the pane shows meanwhile).
    var holdsLoads = false {
        didSet {
            guard !holdsLoads else { return }
            let waiting = heldLoads
            heldLoads = []
            waiting.forEach { $0.resume() }
        }
    }
    private var heldLoads: [CheckedContinuation<Void, Never>] = []
    private func waitWhileLoadsAreHeld() async {
        guard holdsLoads else { return }
        await withCheckedContinuation { heldLoads.append($0) }
    }
    var loadsFailAfterReplay = false
    var loadError = AgentChatError.protocolError("Internal error")

    /// Set: `choices()` doesn't answer until `answerChoices()`.
    var holdsChoices = false
    private var heldChoices: [CheckedContinuation<Void, Never>] = []
    var isAskedForChoices: Bool { !heldChoices.isEmpty }

    func choices() async -> [AgentPaneAgentChoice] {
        if holdsChoices { await withCheckedContinuation { heldChoices.append($0) } }
        return choiceList
    }

    func answerChoices() {
        holdsChoices = false
        heldChoices.forEach { $0.resume() }
        heldChoices = []
    }

    /// Setup presses seen, and what a setup does (default: makes the agent available).
    private(set) var setUps: [AgentPaneAgentKind] = []
    var setUpError: Error?
    var setUpDelay: TimeInterval = 0.05

    /// What a kind's row becomes after its setup (default: available).
    var choiceAfterSetUp: [AgentPaneAgentKind: AgentPaneAgentChoice] = [:]
    /// Progress lines a setup reports, one at a time during its delay.
    var progressLines: [String] = []
    /// Sign-in sheets that asked how to reach an agent, and the routes they get (none: "isn't set up on this Mac yet").
    private(set) var signIns: [AgentPaneAgentKind] = []
    var signInRoutes: [AgentPaneAgentKind: AgentSignInRoute] = [:]

    func signInRoute(_ kind: AgentPaneAgentKind) async -> AgentSignInRoute? {
        signIns.append(kind)
        return signInRoutes[kind]
    }

    func setUp(_ kind: AgentPaneAgentKind) async throws {
        try await setUp(kind, progress: { _ in })
    }

    func setUp(_ kind: AgentPaneAgentKind, progress: @escaping @MainActor (String) -> Void) async throws {
        setUps.append(kind)
        let step = setUpDelay / Double(progressLines.count + 1)
        for line in progressLines {
            try await Task.sleep(nanoseconds: UInt64(step * 1_000_000_000))
            progress(line)
        }
        try await Task.sleep(nanoseconds: UInt64(step * 1_000_000_000))
        if let setUpError { throw setUpError }
        choiceList = choiceList.map { choice in
            guard choice.kind == kind else { return choice }
            if let after = choiceAfterSetUp[kind] { return after }
            return AgentPaneAgentChoice(kind: kind, displayName: choice.displayName, isAvailable: true, unavailableReason: nil, models: [])
        }
    }

    /// Clients of these kinds fail to start as not signed in.
    var signedOut: Set<AgentPaneAgentKind> = []
    /// (Chat redesign) What each kind's client offers: settings and whether it takes pictures.
    var optionsByKind: [AgentPaneAgentKind: [AgentChatConfigOption]] = [:]
    var onClientCreated: ((FakePaneChatClient) -> Void)?
    var imagesByKind: Set<AgentPaneAgentKind> = []
    var commandsByKind: [AgentPaneAgentKind: [AgentChatCommand]] = [:]
    /// (2026-12-17) How each kind's clients steer (none by default).
    var steeringByKind: [AgentPaneAgentKind: AgentChatSteering] = [:]
    /// (PR agent commands) What each new client of a kind does: commands that show nothing, the usage they report, and
    /// an error its start throws (an agent that doesn't answer in time).
    var silentCommands: Set<String> = []
    var usageAfterCommand: AgentChatUsage?
    var startErrorsByKind: [AgentPaneAgentKind: AgentChatError] = [:]
    var usageOnStartByKind: [AgentPaneAgentKind: AgentChatUsage] = [:]
    /// (Second review) Reopened sessions list their settings.
    var listsOptionsOnLoad = false
    /// (Second review) Agents whose new clients end right after making a session.
    var exitsAfterNewSessionByKind: Set<AgentPaneAgentKind> = []
    /// (PR agent commands) Agents installed since the list was read: the picker's look finds them.
    var installedLater: Set<AgentPaneAgentKind> = []
    private(set) var programLooks = 0
    func hasNewAgentPrograms(_ kinds: [AgentPaneAgentKind]) async -> Bool {
        programLooks += 1
        return !installedLater.isDisjoint(with: kinds)
    }

    /// (2026-12-27) The programs on "this Mac" (none: nobody can tell one version from another).
    private var programs: [AgentPaneAgentKind: URL] = [:]
    func programStamp(for kind: AgentPaneAgentKind) -> AgentProgramStamp? { programs[kind].flatMap { AgentProgramStamp([$0.path]) } }

    /// Another version of `kind` takes the place of the one that is there.
    func install(_ kind: AgentPaneAgentKind, _ version: String) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aere-test-programs-\(ObjectIdentifier(self).hashValue)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(kind.rawValue)
        try version.write(to: file, atomically: true, encoding: .utf8)
        programs[kind] = file
    }

    func removePrograms() {
        for file in programs.values { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    }

    /// (Project Spaces, step 1) The working folder each client was made with (nil: none).
    private(set) var folders: [URL?] = []
    /// (Nightly security review) The profile each client was made for (its saved keys come only from there).
    private(set) var profiles: [UUID?] = []

    /// (Project skills) Whether the agents take extra roots.
    var takesExtraRoots = true
    /// (Project instructions) Whether they take instructions.
    var takesInstructions = true
    /// (Project skills and instructions) What the project of its own each client was made with.
    private(set) var kits: [ProjectChatKit] = []

    func makeClient(for kind: AgentPaneAgentKind, model: String?, projectFolder: URL?, profileID: UUID?,
                    kit: ProjectChatKit) throws -> any AgentChatClient {
        kits.append(kit)
        return try makeClient(for: kind, model: model, projectFolder: projectFolder, profileID: profileID)
    }

    func makeClient(for kind: AgentPaneAgentKind, model: String?, projectFolder: URL?, profileID: UUID?) throws -> any AgentChatClient {
        folders.append(projectFolder)
        profiles.append(profileID)
        let client = FakePaneChatClient(kind: kind)
        client.chunkDelay = chunkDelay
        client.holdsStart = holdsStart
        client.asksToConfirm = asksToConfirm
        if signedOut.contains(kind) { client.startError = .notSignedIn("Not logged in. Run /login.") }
        if let error = startErrorsByKind[kind] { client.startError = error }
        client.acceptsAdditionalDirectories = takesExtraRoots
        client.acceptsInstructions = takesInstructions
        client.exitsAfterNewSession = exitsAfterNewSessionByKind.contains(kind)
        client.listsOptionsOnLoad = listsOptionsOnLoad
        client.silentCommands = silentCommands
        client.usageAfterCommand = usageAfterCommand
        client.usageOnStart = usageOnStartByKind[kind]
        client.offeredOptions = optionsByKind[kind] ?? []
        client.acceptsImages = imagesByKind.contains(kind)
        client.offeredCommands = commandsByKind[kind] ?? []
        client.steering = steeringByKind[kind] ?? .none
        client.history = historyByKind[kind]
        client.deletesSessions = !keepsSessionsKinds.contains(kind)
        client.replay = replay
        client.heldLoad = { [weak self] in await self?.waitWhileLoadsAreHeld() }
        client.loadFailsAfterReplay = loadsFailAfterReplay
        client.loadError = loadError
        onClientCreated?(client)
        clients.append(client)
        return client
    }

    func mcpServer(for sessionID: AgentSessionID, of client: (any AgentChatClient)?) throws -> AgentChatMCPServer {
        serversIssued.append(sessionID)
        let key = AgentPaneServices.keys?.issueKey(for: sessionID) ?? "none"
        return AgentChatMCPServer(command: "/nonexistent/aere", environment: ["AERE_SESSION_KEY": key])
    }

    /// Clients started and not closed (the "processes" still running).
    var liveClients: [FakePaneChatClient] { clients.filter(\.isAlive) }
}

@MainActor
final class FakePaneKeys: AgentPaneSessionKeying {
    private(set) var issued: [AgentSessionID: String] = [:]
    private(set) var revoked: [AgentSessionID] = []

    func issueKey(for session: AgentSessionID) -> String {
        let key = UUID().uuidString
        issued[session] = key
        return key
    }

    func noteAgent(_ client: (any AgentChatClient)?, of session: AgentSessionID) {}

    func session(forKey key: String?) -> AgentSessionID? {
        guard let key else { return nil }
        return issued.first { $0.value == key }?.key
    }

    func revokeKey(for session: AgentSessionID) {
        issued[session] = nil
        revoked.append(session)
    }
}

/// A test's pane setup.
@MainActor
struct PaneRig {
    let launcher: FakePaneLauncher
    let keys: FakePaneKeys
    let agentRig: AgentRig
}

enum AgentPaneUIFixtures {
    /// (Plan card) About 9 KB: far more than a card has room for.
    nonisolated static let longPlan = "# Plan: Add a dark mode\n\nThe app follows the system. **Nothing** else changes.\n\n## Steps\n\n"
        + (1...110).map { "\($0). Step number \($0), with enough words to fill about a line of the card." }.joined(separator: "\n")
        + "\n\n```swift\nlet appearance = NSApp.effectiveAppearance\n```\n\nThe last line."

    nonisolated static let pageHTML = """
    <!doctype html><html><head><meta charset="utf-8"><title>Pane Fixture</title></head><body>
    <h1>Pane Fixture</h1><p id="para">The quick brown fox reads the agent pane fixture.</p>
    <form><label>Password <input id="pw" type="password" autocomplete="current-password"></label>
    <label>Street <input id="street" autocomplete="street-address"></label></form>
    <span id="load-token"></span>
    <script>document.getElementById('load-token').textContent = String(Math.random()).slice(2);</script>
    </body></html>
    """

    nonisolated static let agentPageHTML = """
    <!doctype html><html><head><meta charset="utf-8"><title>Agent Work</title><style>
    html,body{margin:0;height:100%;background:#1E60E0}</style></head><body>
    <span id="load-token"></span>
    <script>document.getElementById('load-token').textContent = String(Math.random()).slice(2);</script>
    </body></html>
    """
}

extension AgentPaneE2ETests {
    /// Fake launcher + keys in the pane's slots, the sessions' fakes (driver, checker), the fixture pages, Agents on,
    /// and the pane's guard / clock hooks reset afterwards.
    func paneRig(agentsOn: Bool = true) -> PaneRig {
        fixtureServer.registerRoute("/pane/page") { _ in .html(AgentPaneUIFixtures.pageHTML) }
        fixtureServer.registerRoute("/pane/agent") { _ in .html(AgentPaneUIFixtures.agentPageHTML) }
        AgentSessionManager.resetForTests()
        let agentRig = AgentRig()
        let launcher = FakePaneLauncher()
        let keys = FakePaneKeys()
        let savedLauncher = AgentPaneServices.launcher
        let savedKeys = AgentPaneServices.keys
        AgentPaneServices.launcher = launcher
        AgentPaneServices.keys = keys
        // Chats don't take turns because this Mac is short of memory; a test of that says so itself (`setPressure`).
        AgentRunSlots.shared.kernelLevelOverride = { .normal }
        // The folders of chats without one: never among the real ones of this Mac.
        let chatFolders = FileManager.default.temporaryDirectory.appendingPathComponent("aere-test-chats-\(UUID().uuidString)", isDirectory: true)
        AgentChatFolders.rootOverride = chatFolders
        addTeardownBlock {
            MainActor.assumeIsolated {
                // No Space left on its Agents side starts a chat with the real launcher on the next turn.
                AereSettings.shared.defaults.removeObject(forKey: ProjectSides.key)
                AgentPaneFeature.resetForTests()
                AgentChatFolders.rootOverride = nil
                try? FileManager.default.removeItem(at: chatFolders)
                launcher.removePrograms()
                AgentNewVersions.resetForTests()
                AgentPaneChat.newVersionWait = .seconds(2)
                AgentPaneServices.launcher = savedLauncher
                AgentPaneServices.keys = savedKeys
                agentRig.restore()
                AgentMonitorController.enabledUnderTests = false
                AgentMonitorController.pressGuardSeconds = 0.5
                AgentMonitorController.expandHandler = AgentMonitorController.bringAgentTabInFront
                BrowserRootView.sidebarAnimationOverride = nil
                AgentWatchMode.resetForTests()
                AereSettings.shared.defaults.removeObject(forKey: AereSettings.agentPaneWidthKey)
                AereSettings.shared.defaults.removeObject(forKey: AgentPaneLastAgent.defaultsKey)
                AgentPaneSignInMemory.clear()
                AgentPaneRecentChats.clear()
                AgentPaneOptionsMemory.clear()
                AgentPaneCommandsMemory.clear()
            }
        }
        // (2026-12-13) The agent used last, "Signed out" and (PR 2) Recent start from nothing in every test.
        AereSettings.shared.defaults.removeObject(forKey: AgentPaneLastAgent.defaultsKey)
        AgentPaneSignInMemory.clear()
        AgentPaneRecentChats.clear()
        AgentPaneOptionsMemory.clear()
        AgentPaneCommandsMemory.clear()
        AereSettings.shared.setAgentsEnabled(agentsOn)
        return PaneRig(launcher: launcher, keys: keys, agentRig: agentRig)
    }

    func paneWindow() throws -> (BrowserWindowController, NSWindow) {
        let controller = try browser
        return (controller, try XCTUnwrap(controller.window))
    }

    /// ⇧⌘A as a real key equivalent.
    @discardableResult
    func panePressShortcut(in window: NSWindow) -> Bool {
        driver.sendKeyEquivalent(characters: "A", modifierFlags: [.command, .shift], keyCode: 0, in: window)
    }

    func paneView(_ controller: BrowserWindowController) throws -> AgentPaneView {
        try XCTUnwrap(controller.agentPaneController.view, "the Agent pane is open")
    }

    /// A real click at the centre of `view`.
    func paneClick(_ view: NSView, in window: NSWindow) {
        window.layoutIfNeeded()
        driver.clickInWindow(at: view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil), in: window)
    }

    /// (2026-12-16) Shows `chat` in the pane, as its row in the sidebar's Chats (or in Recent) does.
    func paneShowChat(_ controller: BrowserWindowController, _ chat: AgentPaneChat) {
        controller.agentPaneController.select(chat)
    }

    /// The new chat box's Recent rows.
    func paneRecentRows(_ controller: BrowserWindowController) -> [AgentPaneRecentRow] {
        controller.agentPaneController.view?.recentList.rows ?? []
    }

    /// (2026-12-16) Ends the chat on screen as the sidebar's right-click ▸ Close Chat does (the pane has no × of its own
    /// for a chat since the chat strip went): a plain chat that was talked in leaves the sidebar's Chats; an empty new
    /// chat box, or a project's chat, ends.
    func paneCloseChat(_ controller: BrowserWindowController) {
        let panes = controller.agentPaneController
        guard let chat = panes.chat else { return }
        if chat.projectSpaceID == nil, !chat.isNewChat {
            AgentChatRemoval.close(chat, in: panes, from: controller)
        } else {
            panes.closeChat(chat, ask: true)
        }
    }

    func paneFind(_ id: String, in window: NSWindow) throws -> NSView {
        // (Chat redesign) The page context toggles live in the + menu: opened by a real click when asked for.
        if id.hasPrefix("aere.agentPane.chip."), driver.findView(identifier: id, in: window) == nil,
           let add = driver.findView(identifier: "aere.agentPane.add", in: window), !add.isHiddenOrHasHiddenAncestor {
            paneClick(add, in: window)
            window.layoutIfNeeded()
        }
        return try XCTUnwrap(driver.findView(identifier: id, in: window), "no \(id)")
    }

    /// Opens a composer menu (`add`, `model`, `options`, `agent`), or + ▸ Folder (`workIn`), by real clicks; returns the menu.
    @discardableResult
    func paneOpenMenu(_ name: String, in window: NSWindow) throws -> AgentPaneMenuView {
        if let open = driver.findView(identifier: "aere.agentPane.menu", in: window) as? AgentPaneMenuView, open.name == name { return open }
        if name == "workIn" {
            try paneOpenMenu("add", in: window)
            paneClick(try paneFind("aere.agentPane.add.folder", in: window), in: window)
        } else {
            let button = ["agent": "agentChip", "model": "modelChip"][name] ?? name
            paneClick(try paneFind("aere.agentPane.\(button)", in: window), in: window)
        }
        window.layoutIfNeeded()
        let menu = try XCTUnwrap(driver.findView(identifier: "aere.agentPane.menu", in: window) as? AgentPaneMenuView, "the \(name) menu opened")
        XCTAssertEqual(menu.name, name)
        return menu
    }

    /// + ▸ Folder ▸ one of the chat's folders: that folder's own page, by real clicks.
    @discardableResult
    func paneOpenFolderPage(_ folder: String, in window: NSWindow) throws -> AgentPaneMenuView {
        let row = try XCTUnwrap(try paneOpenMenu("workIn", in: window).rows.first { $0.item.isOn && $0.item.title == folder }, "\(folder) is the chat's")
        paneClick(row, in: window)
        window.layoutIfNeeded()
        let page = try XCTUnwrap(driver.findView(identifier: "aere.agentPane.menu", in: window) as? AgentPaneMenuView)
        XCTAssertEqual(page.name, "folder")
        return page
    }

    /// The folders + ▸ Folder ticks: the chat's.
    func paneFolders(of controller: BrowserWindowController) throws -> [String] {
        let window = try XCTUnwrap(controller.window)
        defer { controller.agentPaneController.view?.closeMenu() }
        return try paneOpenMenu("workIn", in: window).rows.filter(\.item.isOn).map(\.item.title)
    }

    /// `AgentPaneController.testFolderPanelResult` picked in the folder panel, and the menu it comes back to closed: a new chat then starts
    /// again there.
    func panePickFolder(_ controller: BrowserWindowController) {
        controller.agentPaneController.chooseFolder()
        controller.agentPaneController.view?.closeMenu()
    }

    /// What the working mark says the agent does (nil while hidden).
    func paneWorkingPhrase(_ pane: AgentPaneView) -> String? {
        pane.transcript.working.isHidden ? nil : pane.transcript.working.phrase
    }

    /// (Agents redesign PR 2) The pane starts a new chat by itself (the agent used last, else the first ready one).
    /// Waits for it; when it isn't `kind`'s, picks `kind` in the agent chip's menu with real clicks.
    func panePickAgent(_ kind: AgentPaneAgentKind, window: NSWindow) async throws {
        let browser = try XCTUnwrap(AereAppController.shared.browserControllers.first { $0.window === window }, "the window's controller")
        let panes = browser.agentPaneController
        let started = await waitUntil(timeout: 5) { panes.chat != nil && panes.choicesLoaded }
        XCTAssertTrue(started, "a new chat started by itself")
        if panes.chat?.choice.kind == kind, panes.chat?.isNewChat == true { return }
        _ = await waitUntil(timeout: 3) { panes.readyChoices.contains { $0.kind == kind } }
        window.layoutIfNeeded()
        _ = try paneOpenMenu("agent", in: window)
        window.layoutIfNeeded()
        paneClick(try paneFind("aere.agentPane.agent.\(kind.rawValue)", in: window), in: window)
        let picked = await waitUntil(timeout: 5) { panes.chat?.choice.kind == kind }
        XCTAssertTrue(picked, "\(kind.rawValue) picked")
    }

    /// Opens the pane by ⇧⌘A; the new chat starts with Claude Code. Waits for the chat to be ready.
    func paneOpenChat(_ rig: PaneRig, in controller: BrowserWindowController, window: NSWindow) async throws -> FakePaneChatClient {
        if !controller.isAgentPaneOpen { XCTAssertTrue(panePressShortcut(in: window), "⇧⌘A is handled") }
        try await panePickAgent(.claude, window: window)
        let ready = await waitUntil(timeout: 5) { controller.agentPaneController.chat?.phase == .ready }
        XCTAssertTrue(ready, "the chat started: \(String(describing: controller.agentPaneController.chat?.phase))")
        return try XCTUnwrap(rig.launcher.clients.last)
    }

    /// Types `text` into the composer with real key presses and presses Return; waits until the message (and the
    /// context its chips gather, which is asynchronous) has gone to the agent.
    func paneSend(_ text: String, controller: BrowserWindowController, window: NSWindow) async throws {
        let pane = try paneView(controller)
        let before = controller.agentPaneController.sentMessages
        window.makeFirstResponder(pane.composer)
        driver.typeKeys(text, in: window)
        driver.pressReturn(in: window)
        let sent = await waitUntil(timeout: 5) { controller.agentPaneController.sentMessages > before }
        XCTAssertTrue(sent, "the message \"\(text)\" went to the agent")
    }

    /// The transcript's text (every reply / message / notice, joined).
    func paneTranscriptText(_ controller: BrowserWindowController) -> String {
        (controller.agentPaneController.chat?.entries ?? []).map { entry -> String in
            switch entry.kind {
            case .user(let text, _): return "U: " + text
            case .agent(let text): return "A: " + text
            case .notice(let text, _): return "N: " + text
            case .activity(let activity): return "T: " + activity.summary
            case .card(let card): return "C: \(card.kind)"
            }
        }.joined(separator: "\n")
    }

    /// Waits for the turn to end (the chat back to ready).
    func paneWaitTurn(_ controller: BrowserWindowController, timeout: TimeInterval = 8) async -> Bool {
        await waitUntil(timeout: timeout) { controller.agentPaneController.chat?.phase == .ready }
    }

    func paneSnapshot(_ window: NSWindow, _ name: String) async {
        // Let a menu's rise (0.14 s) and other short pane animations finish, so the picture isn't caught mid-fade.
        // A "-light" / "-dark" name is drawn in that appearance (the session follows this Mac, which may be in Dark).
        let saved = window.appearance
        if name.hasSuffix("-light") { window.appearance = NSAppearance(named: .aqua) }
        if name.hasSuffix("-dark") { window.appearance = NSAppearance(named: .darkAqua) }
        window.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(350))
        window.displayIfNeeded()
        await saveComposedSnapshot(window: window, name)
        window.appearance = saved
    }
}

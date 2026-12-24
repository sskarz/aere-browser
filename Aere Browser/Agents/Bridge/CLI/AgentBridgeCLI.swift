//
//  AgentBridgeCLI.swift
//  Aere Browser
//
//  (M18 Phase 3, socket-mcp) `aere <command> …`: the same tools as MCP for a shell. The helper sends its argv (and the
//  contents of a `batch` / `run` file it read, `-` = stdin) in its hello; Aere parses the command here, runs it in the
//  command-line session of the calling program and answers one line `{"output","exitCode","png"?}`. Aere never reads
//  the caller's files itself.
//
//  Grammar (also the skill file's; docs/features/m18-agent-bridge.md):
//    navigate <url> [--new-tab] · read [ref] [--mode overview|interactive|text|full|rows] · rows [ref] (= read --mode rows) · find <query> · click <ref> [--double]
//    hover <ref> · drag <ref> <onto ref> [--before|--after] · type <ref> <text> [--submit] [--append|--replace <old>] · fill <ref>=<value>… · select <ref> <value>… · key <key>
//    scroll <up|down|left|right> [ref] [--amount N] · wait <navigation|quiet|text|ref|time> [value] [--timeout S]
//    tabs · screenshot [ref] [--boxes] [--out file] · batch <file.json|-> · console [--since N] · network [--since N]
//    inspect <ref> · handoff · run <script.js|-> · browser · page · history [words…] [--limit N] · close · help
//    <ref>: one from a read (b7), or what the element is called: Save, button "Save", "Edit" in "Order 7" (2026-12-22)
//    global: --tab <id>, --json (the raw result as JSON)
//  Exit codes: 0 ok, 1 tool error, 2 not allowed / Agents off / consent denied, 3 Aere unreachable (helper), 64 usage.
//
//  Sessions (#1662): one per Connect key (the wrapper next to the agent's skill sets `AERE_CLIENT_TOKEN`), keyed by
//  the key's client id and kept across invocations until 15 minutes without a call or `aere close`; two agents never
//  share one. An invocation without a known key is unverified: it asks every time (no "Always") and its session ends
//  with that one command (tabs it opened close with it). (2026-12-17) `aere script` runs every call of one script
//  through here too: with a key, in that key's session; without one, in a session for that script's connection only
//  (`scriptSession`), asked once and closed when the script's connection ends (AgentBridgeServer).
//

import Foundation

@MainActor
final class AgentBridgeCLI {
    struct Answer {
        var output: String
        var exitCode: Int
        var png: Data?
        /// (2026-12-23) A script's read, whole and without a fence: the script works with this, `output` is what it prints.
        var whole: String?
    }

    static let shared = AgentBridgeCLI()
    /// A command-line session ends after this long without a call (tests shorten it).
    static var idleTimeout: TimeInterval = 15 * 60

    static let usage = """
    usage: aere <command> [args] [--tab <id>] [--json]
      navigate <url> [--new-tab]          read [ref] [--mode overview|interactive|text|full]
      rows [ref] (a table, a list or a CSV page as JSON)
      find <query>                        click <ref> [--double]
      hover <ref>                         drag <ref> <onto ref> [--before|--after]
      type <ref> <text> [--submit] [--append | --replace <old words>]
      fill <ref>=<value>...
      select <ref> <value>...             key <key>
      scroll <up|down|left|right> [ref] [--amount N]
      wait <navigation|quiet|text|ref|time> [value] [--timeout S]
      tabs                                screenshot [ref] [--boxes] [--out file]
      batch <file.json|->                 console [--since N]      network [--since N]
      inspect <ref>                       handoff                  run <script.js|->
      browser (what the user has open)    page (the user's page)   history [words...] [--limit N]
      close                               aere mcp (for coding agents)
    <ref>: one from read (b7), or a name: Save, 'button "Save"', '"Edit" in "Order 7"'
    aere script <file.js|-> | -e '<code>' [--timeout S]: several commands in one go (aere script --help)
    """

    private struct CLISession {
        var handle: any AgentSessionHandle
        var lastCallAt: Date
    }

    private var sessions: [String: CLISession] = [:]
    private var opening: [String: Task<any AgentSessionHandle, Error>] = [:]
    /// Invocations waiting on `opening[clientID]` (the consent question goes when the last one leaves).
    private var openingWaiters: [String: Int] = [:]
    private var idleWork: DispatchWorkItem?

    private init() {}

    /// (2026-12-14) Whether session `id` (command line or MCP) was used from a program started under process `pid`
    /// (an Agent pane chat's own agent running `aere …` through its skill).
    func session(_ id: AgentSessionID, wasStartedUnder pid: pid_t) -> Bool {
        AgentSessionCallers.session(id, wasStartedUnder: pid)
    }

    /// Open command-line sessions by client id (tests).
    var sessionIDs: [String: AgentSessionID] { sessions.mapValues(\.handle.id) }

    // MARK: Parsing

    struct ParsedCommand {
        var step: AgentStep?
        var isClose = false
        var isHelp = false
        var json = false
    }

    struct UsageError: Error { var message: String }

    private static let valueOptions: Set<String> = ["--tab", "--mode", "--amount", "--timeout", "--since", "--out", "--limit",
                                                    "--replace"]
    private static let flagOptions: Set<String> = ["--json", "--new-tab", "--submit", "--boxes", "--double", "--append", "--before", "--after", "--full"]

    /// The parts of a page a read can be of (`PART_ROLES` in AgentSnapshotScript).
    private static let partKinds: Set<String> = ["main", "navigation", "banner", "contentinfo", "complementary", "search", "form", "region",
                                                 "article", "group", "table", "grid", "list", "tabpanel", "dialog", "alertdialog"]

    static func parse(_ argv: [String], files: [String: String]) throws -> ParsedCommand {
        var positional: [String] = []
        var values: [String: String] = [:]
        var flags: Set<String> = []
        var index = 0
        var optionsEnded = false
        while index < argv.count {
            let arg = argv[index]
            if !optionsEnded, arg == "--" {
                optionsEnded = true  // everything after is text, even if it starts with "--"
            } else if !optionsEnded, arg.hasPrefix("--") {
                let (name, inlineValue) = arg.contains("=")
                    ? (String(arg.prefix(upTo: arg.firstIndex(of: "=")!)), String(arg[arg.index(after: arg.firstIndex(of: "=")!)...]))
                    : (arg, nil)
                if valueOptions.contains(name) {
                    if let inlineValue { values[name] = inlineValue } else {
                        index += 1
                        guard index < argv.count else { throw UsageError(message: "\(name) needs a value.") }
                        values[name] = argv[index]
                    }
                } else if flagOptions.contains(name), inlineValue == nil {
                    flags.insert(name)
                } else {
                    throw UsageError(message: "Unknown option \(arg).")
                }
            } else {
                positional.append(arg)
            }
            index += 1
        }
        var parsed = ParsedCommand(json: flags.contains("--json"))
        guard let command = positional.first else { throw UsageError(message: "No command.") }
        let rest = Array(positional.dropFirst())
        if command == "help" { parsed.isHelp = true; return parsed }
        if command == "close" { parsed.isClose = true; return parsed }
        // (2026-12-23) `rows` is a read of its own kind.
        guard let tool = command == "rows" ? .read : AgentTool(rawValue: command) else { throw UsageError(message: "Unknown command \"\(command)\".") }

        func need(_ count: Int, _ what: String) throws {
            guard rest.count >= count else { throw UsageError(message: "\(command) needs \(what).") }
        }
        func number(_ option: String) throws -> Double? {
            guard let text = values[option] else { return nil }
            guard let value = Double(text), value.isFinite else { throw UsageError(message: "\(option) takes a number.") }
            return value
        }
        func file(_ name: String) throws -> String {
            guard let text = files[name] else { throw UsageError(message: "\(command): couldn't read \(name).") }
            return text
        }

        /// The words as one ref: the first when it is one, else all of them as a name (click Add to cart).
        func target(_ words: [String]) -> AgentRef {
            let first = AgentRef(rawValue: words[0])
            return AgentDriver.isRef(first) ? first : AgentRef(rawValue: words.joined(separator: " "))
        }

        /// A ref, or a part of the page as a read names it: main, dialog "New meeting".
        func isPlace(_ word: String) -> Bool {
            if AgentDriver.isRef(AgentRef(rawValue: word)) { return true }
            return partKinds.contains(word.prefix { $0.isLetter }.lowercased()) && (word.allSatisfy(\.isLetter) || word.hasSuffix("\""))
        }

        var step = AgentStep(tool: tool)
        step.tab = values["--tab"].map { AgentTabID(rawValue: $0) }
        switch tool {
        case .navigate:
            try need(1, "a url")
            step.url = rest[0]
            step.newTab = flags.contains("--new-tab") ? true : nil
        case .read:
            // (2026-12-23) `read full` means the mode: agents write it that way. An element called that is `read '"full"'`.
            // Behind a ref or a part of the page too: read t61 full, read main text.
            let bareMode = command == "read" && values["--mode"] == nil && (rest.count == 1 || (rest.count == 2 && isPlace(rest[0])))
                ? rest.last.flatMap { AgentSnapshotMode(rawValue: $0) } : nil
            let place = bareMode == nil ? rest : Array(rest.dropLast())
            step.ref = place.isEmpty ? nil : target(place)
            if command == "rows" {
                step.mode = .rows
            } else if let bareMode {
                step.mode = bareMode
            } else if let mode = values["--mode"] {
                guard let parsedMode = AgentSnapshotMode(rawValue: mode) else { throw UsageError(message: "--mode is overview, interactive, text, full or rows.") }
                step.mode = parsedMode
            } else if flags.contains("--full") {
                step.mode = .full
            }
        case .find:
            try need(1, "a query")
            step.query = rest.joined(separator: " ")
        case .click, .inspect, .hover:
            try need(1, "a ref")
            step.ref = target(rest)
            if tool == .click, flags.contains("--double") { step.double = true }
        case .drag:
            // drag b7 b9 · drag b7 to b9 · drag b7 onto b9
            let ends = rest.count == 3 && ["to", "onto", "on", "into"].contains(rest[1].lowercased()) ? [rest[0], rest[2]] : rest
            guard ends.count == 2 else {
                throw UsageError(message: "drag needs what to drag and what to drop it on, two refs or names in quotes.")
            }
            step.ref = AgentRef(rawValue: ends[0])
            step.to = AgentRef(rawValue: ends[1])
            step.place = flags.contains("--before") ? .before : flags.contains("--after") ? .after : nil
        case .type:
            try need(2, "a ref and text")
            step.ref = AgentRef(rawValue: rest[0])
            step.text = rest.dropFirst().joined(separator: " ")
            step.submit = flags.contains("--submit") ? true : nil
            step.append = flags.contains("--append") ? true : nil
            step.replace = values["--replace"]
        case .fill:
            try need(1, "ref=value pairs")
            step.fields = try rest.map { pair in
                guard let equals = pair.firstIndex(of: "="), equals != pair.startIndex else {
                    throw UsageError(message: "fill takes ref=value pairs (got \"\(pair)\").")
                }
                return AgentFillField(ref: AgentRef(rawValue: String(pair[..<equals])), value: String(pair[pair.index(after: equals)...]))
            }
        case .select:
            try need(2, "a ref and values")
            step.ref = AgentRef(rawValue: rest[0])
            step.values = Array(rest.dropFirst())
        case .key:
            try need(1, "a key")
            step.key = rest[0]
        case .scroll:
            try need(1, "a direction")
            guard let direction = AgentScrollDirection(rawValue: rest[0]) else {
                throw UsageError(message: "scroll takes up, down, left or right.")
            }
            step.direction = direction
            step.ref = rest.count > 1 ? target(Array(rest.dropFirst())) : nil
            step.amount = try number("--amount")
        case .wait:
            try need(1, "what to wait for")
            guard let kind = AgentWaitCondition.Kind(rawValue: rest[0]) else {
                throw UsageError(message: "wait takes navigation, quiet, text, ref or time.")
            }
            step.wait = AgentWaitCondition(kind: kind, value: rest.count > 1 ? rest.dropFirst().joined(separator: " ") : nil)
            step.timeout = try number("--timeout")
        case .tabs:
            guard let first = rest.first?.lowercased(), rest != ["list"] else { break }
            // (2026-12-23) tabs new <url>: agents write it that way, and only got the list.
            guard ["new", "open"].contains(first), rest.count == 2 else {
                throw UsageError(message: "tabs only lists your tabs. navigate <url> --new-tab opens one; --tab <id> uses one.")
            }
            step = AgentStep(tool: .navigate)
            step.url = rest[1]
            step.newTab = true
        case .handoff:
            break
        case .screenshot:
            step.ref = rest.isEmpty ? nil : target(rest)
            step.boxes = flags.contains("--boxes") ? true : nil
        case .console, .network:
            if let since = values["--since"] {
                guard let value = Int(since) else { throw UsageError(message: "--since takes a whole number.") }
                step.since = value
            }
        case .batch:
            try need(1, "a file (or - for stdin)")
            step.steps = try batchSteps(file(rest[0]))
        case .run:
            try need(1, "a script file (or - for stdin)")
            step.js = try file(rest[0])
        case .browser, .page:
            break
        case .history:
            step.query = rest.isEmpty ? nil : rest.joined(separator: " ")
            if let text = values["--limit"] {
                guard let value = Int(text), value > 0 else { throw UsageError(message: "--limit takes a whole number above 0.") }
                step.limit = value
            }
        }
        parsed.step = step
        return parsed
    }

    /// A JSON array of steps, or `{"steps":[…]}`; each step uses the MCP argument names plus `tool`.
    static func batchSteps(_ text: String) throws -> [AgentStep] {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) else {
            throw UsageError(message: "batch: the file isn't JSON.")
        }
        let list: [Any]
        if let array = object as? [Any] { list = array }
        else if let wrapped = object as? [String: Any], let steps = wrapped["steps"] as? [Any] { list = steps }
        else { throw UsageError(message: "batch: expected an array of steps or {\"steps\": [...]}.") }
        return try list.enumerated().map { index, item in
            do {
                return try AgentMCPTools.batchStep(item, index: index)
            } catch {
                let failure = AgentBridgeFormat.agentError(error)
                throw UsageError(message: failure.message + (failure.nextStep.map { " " + $0 } ?? ""))
            }
        }
    }

    // MARK: Running

    /// `scriptSession`: the session key of an `aere script` connection without a Connect key (its calls share one
    /// session, which the connection closes with `closeSessions`); ignored when a key is known.
    /// `fixedSession` (2026-12-17, MCP's `browser_script`; the command line under an Aere chat's agent): that session,
    /// used as it is (no consent, never closed here; `close` is refused). `savesPictures` false (`browser_script`): a
    /// screenshot isn't handed back to be saved. `forScript`: a read answers with everything too (`Answer.whole`).
    /// `quiet`: a read the person would be asked about isn't made ("").
    func run(argv: [String], files: [String: String], parent: String, client: AgentClientTokens.Entry? = nil,
             caller: AgentBridgeCaller? = nil, scriptSession: String? = nil,
             fixedSession: (any AgentSessionHandle)? = nil, savesPictures: Bool = true, forScript: Bool = false,
             quiet: Bool = false) async -> Answer {
        let parsed: ParsedCommand
        do {
            parsed = try Self.parse(argv, files: files)
        } catch let error as UsageError {
            return Answer(output: "\(error.message)\n\(Self.usage)", exitCode: 64)
        } catch {
            return Answer(output: Self.usage, exitCode: 64)
        }
        if parsed.isHelp { return Answer(output: Self.usage, exitCode: 0) }
        // A known key: that agent's session. No key: a session for this one invocation (or this one script) only.
        let clientID = client?.clientID ?? scriptSession ?? ("cli-once:" + UUID().uuidString.lowercased())
        let oneShot = client == nil && scriptSession == nil
        if parsed.isClose, fixedSession != nil {
            return Answer(output: "close isn't available here: the session is the chat's (it ends with the chat).", exitCode: 64)
        }
        if parsed.isClose {
            guard let session = sessions.removeValue(forKey: clientID) else { return Answer(output: "No session to close.", exitCode: 0) }
            AgentServices.shared.sessions?.closeSession(session.handle.id)
            return Answer(output: "Closed the session.", exitCode: 0)
        }
        guard var step = parsed.step else { return Answer(output: Self.usage, exitCode: 64) }
        if forScript, step.tool == .read { step.whole = true }
        defer {
            if oneShot, let session = sessions.removeValue(forKey: clientID) {
                AgentServices.shared.sessions?.closeSession(session.handle.id)
                scheduleIdleCheck()
            }
        }
        do {
            let handle: any AgentSessionHandle
            if let fixedSession {
                guard AgentServices.shared.sessions?.openSessionIDs.contains(fixedSession.id) == true else {
                    throw AgentError(code: .notAllowed, message: "The chat's browser session has ended.", nextStep: nil)
                }
                handle = fixedSession
            } else {
                handle = try await sessionHandle(clientID: clientID, parent: parent, client: client, caller: caller,
                                                 script: scriptSession != nil)
            }
            sessions[clientID]?.lastCallAt = Date()
            scheduleIdleCheck()
            if quiet, !handle.mayReadWithoutAsking(step.tab) { return Answer(output: "", exitCode: 0) }
            var result: AgentToolResult
            switch step.tool {
            case .navigate: result = .reply(try await handle.navigate(step.url ?? "", tab: step.tab, newTab: step.newTab ?? false))
            case .tabs: result = .tabs(try await handle.tabs())
            default: result = try await handle.perform(step)
            }
            sessions[clientID]?.lastCallAt = Date()
            var whole: String?
            if case .snapshot(var snapshot) = result, step.whole == true {
                whole = snapshot.whole ?? snapshot.text
                snapshot.whole = nil
                if parsed.json, let whole { snapshot.text = whole }
                result = .snapshot(snapshot)
            }
            let blocks = AgentBridgeFormat.blocks(for: result, tool: step.tool, inline: true, allowsResources: false) { $0 }
            var png: Data?
            for case .image(let data) in blocks { png = data }
            // (Review, PR 2) A browser_script's child runs in a folder Aere removes, and must not write files where an
            // MCP agent's harness wouldn't let it: no picture is saved, the agent is told where to get one.
            if !savesPictures, png != nil {
                png = nil
                let note = "Screenshots aren't saved from a browser_script: use browser_act with command screenshot."
                return Answer(output: parsed.json ? "{\"note\":\"\(note)\"}" : note, exitCode: 0)
            }
            if parsed.json {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                // (Review round) Page text fenced in the JSON too, keys unchanged.
                let fenced = AgentBridgeFormat.fencedForJSON(result, tool: step.tool)
                let text = (try? encoder.encode(fenced)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
                return Answer(output: text, exitCode: 0, png: png)
            }
            return Answer(output: AgentBridgeFormat.plainText(blocks), exitCode: 0, png: png, whole: whole)
        } catch {
            let agentError = AgentBridgeFormat.agentError(error)
            let code = [.notAllowed, .agentsOff].contains(agentError.code) ? 2 : 1
            if parsed.json {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                let text = (try? encoder.encode(["error": agentError])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
                return Answer(output: text, exitCode: code)
            }
            return Answer(output: AgentBridgeFormat.errorText(agentError), exitCode: code)
        }
    }

    private func sessionHandle(clientID: String, parent: String, client: AgentClientTokens.Entry?,
                               caller: AgentBridgeCaller?, script: Bool = false) async throws -> any AgentSessionHandle {
        guard let provider = AgentServices.shared.sessions else {
            throw AgentError(code: .internalError, message: "Aere's agent sessions aren't running.", nextStep: "Try again in a moment.")
        }
        if let existing = sessions[clientID] {
            if provider.openSessionIDs.contains(existing.handle.id) {
                AgentSessionCallers.note(existing.handle.id, caller: caller)
                return existing.handle
            }
            sessions[clientID] = nil  // ended elsewhere (Agents off, the user stopped it): ask again
        }
        if let task = opening[clientID] { return try await waitForOpening(task, clientID: clientID) }
        let name = AgentBridgeText.cleaned(parent, limit: 40)
        // A key-less script's card covers every call of that script: it says so.
        let shown = client?.name ?? "\(name.isEmpty ? "shell" : name) (aere \(script ? "script" : "command line"))"
        let identity = AgentIdentity(displayName: shown, clientID: clientID, kind: .cli, version: nil, isUnverified: client == nil)
        let requester = AgentBridgeConsent.Requester(clientID: clientID, displayName: shown, verified: client != nil,
                                                     startedBy: caller?.summary)
        let task = Task { @MainActor () throws -> any AgentSessionHandle in
            let answer = await AgentBridgeConsent.shared.request(requester)
            guard answer != .deny else {
                throw AgentError(code: .notAllowed, message: "The user didn't allow \(identity.displayName) to use Aere.",
                                 nextStep: "Ask the user to allow it when Aere asks.")
            }
            return try await provider.openSession(for: identity)
        }
        opening[clientID] = task
        defer { opening[clientID] = nil; openingWaiters[clientID] = nil }
        let handle = try await waitForOpening(task, clientID: clientID)
        sessions[clientID] = CLISession(handle: handle, lastCallAt: Date())
        AgentSessionCallers.note(handle.id, caller: caller)
        return handle
    }

    /// Awaits the consent / open task; when every invocation waiting on it is cancelled (the helper was killed, the
    /// connection closed) the task is cancelled too, which withdraws the consent card.
    private func waitForOpening(_ task: Task<any AgentSessionHandle, Error>, clientID: String) async throws -> any AgentSessionHandle {
        openingWaiters[clientID, default: 0] += 1
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            Task { @MainActor in AgentBridgeCLI.shared.waiterLeft(clientID: clientID, task: task) }
        }
    }

    private func waiterLeft(clientID: String, task: Task<any AgentSessionHandle, Error>) {
        guard let count = openingWaiters[clientID] else { return }
        openingWaiters[clientID] = count - 1
        if count - 1 <= 0 { task.cancel() }
    }

    /// One work item at the earliest expiry, only while command-line sessions exist.
    private func scheduleIdleCheck() {
        idleWork?.cancel()
        idleWork = nil
        guard let earliest = sessions.values.map(\.lastCallAt).min() else { return }
        let delay = max(0.05, earliest.addingTimeInterval(Self.idleTimeout).timeIntervalSinceNow)
        let work = DispatchWorkItem { MainActor.assumeIsolated { AgentBridgeCLI.shared.expireIdle() } }
        idleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func expireIdle(now: Date = Date()) {
        for (clientID, session) in sessions where now.timeIntervalSince(session.lastCallAt) >= Self.idleTimeout {
            sessions[clientID] = nil
            AgentServices.shared.sessions?.closeSession(session.handle.id)
        }
        scheduleIdleCheck()
    }

    /// (Review round QA, #1656) The sessions (and any open question) of keys that were dropped end.
    func closeSessions(clientIDs: Set<String>) {
        for id in clientIDs {
            opening.removeValue(forKey: id)?.cancel()
            if let session = sessions.removeValue(forKey: id) { AgentServices.shared.sessions?.closeSession(session.handle.id) }
        }
    }

    /// Agents went off: every command-line session ends.
    func closeAll() {
        idleWork?.cancel()
        idleWork = nil
        for task in opening.values { task.cancel() }
        opening.removeAll()
        let all = sessions.values.map(\.handle.id)
        sessions.removeAll()
        for id in all { AgentServices.shared.sessions?.closeSession(id) }
    }

    func resetForTests() {
        closeAll()
        Self.idleTimeout = 15 * 60
    }
}

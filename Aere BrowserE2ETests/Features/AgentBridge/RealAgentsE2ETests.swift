@testable import Aere_Browser
import AppKit
import Darwin
import Foundation
import XCTest

/// (M18 Phase 3, real-agents) OPT-IN: real coding-agent CLIs (Claude Code, OpenAI Codex) drive this test host through
/// its own socket and its built helper (`Contents/Helpers/aere mcp`), on fixture pages, with the real driver, real
/// sessions and real safety. Every real-agent test skips unless the test host has `AERE_REAL_AGENTS=1` (xcodebuild passes
/// `TEST_RUNNER_AERE_REAL_AGENTS=1` through under that name):
///
///     TEST_RUNNER_AERE_REAL_AGENTS=1 tools/e2e.sh --slot 3 --wait -only-testing:"Aere BrowserE2ETests/RealAgentsE2ETests"
///
/// Real-account safety: the CLIs run with the user's real HOME so their existing sign-in works, but nothing here writes,
/// edits or moves `~/.claude`, `~/.claude.json` or `~/.codex`: Claude Code gets a temp `--mcp-config` file with
/// `--strict-mcp-config`, Codex gets `-c` overrides with `--ignore-user-config`; no `mcp add`, no login / logout, no
/// CLAUDE_CONFIG_DIR / CODEX_HOME, no API keys. `testScenarioPlumbingWithFakeAgent` needs no flag: a python3 script
/// written by the test stands in for the agent and goes through the same runner (env, temp config, process group, output
/// parsing, the `AGENT-REAL` line). Scenarios: `+Scenarios`.
@MainActor
final class RealAgentsE2ETests: AereE2ETestCase {
    /// Short (Unix socket paths and argv stay readable) and removed in teardown.
    var tempRoot: URL!
    /// Clients this test remembered as "Always": forgotten in teardown.
    var rememberedClients: [String] = []
    /// (#1660) The Connect key each agent kind's config carries (as Settings ▸ Agents ▸ Connect would write it), made
    /// on first use; registered under the agent's name so "Always" can be remembered for it.
    var agentKeys: [RealAgent.Kind: String] = [:]
    var runningProcesses: [AgentCLIProcess] = []
    /// (M18b) The monitor's states per session during the runs (the monitor is on for every run).
    var monitorRecorder: AgentMonitorStateRecorder?
    /// Monitor states already saved as `agent-monitor-real-<agent>-<state>.png`.
    var monitorSnapshots: Set<String> = []

    static let scenarioTimeout: TimeInterval = 180
    /// WebKit keeps the profile's data store "in use" for a few seconds after an agent's last navigation (a form submit
    /// as its last step): a teardown that comes at once can't remove it and leaves it on disk until the next sweep. Each
    /// test ends with this long a wait (the main actor free).
    static let settleBeforeTeardown: TimeInterval = 4

    override func setUpWithError() throws {
        try super.setUpWithError()
        AgentBridgeFeature.resetForTests()
        tempRoot = URL(fileURLWithPath: "/tmp/aere-bridge-ra-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        RealAgentPages.register(on: fixtureServer)
        // (M18b) The floating monitor shows every run (the lens holds the agent tab while it works); entries that are
        // done / failed go soon so the next run starts clean.
        AgentMonitorController.enabledUnderTests = true
        AgentAttentionModel.doneRemovalDelay = 1.5
        AgentAttentionModel.failedRemovalDelay = 1.5
        monitorRecorder = AgentMonitorStateRecorder()
    }

    override func tearDownWithError() throws {
        for process in runningProcesses { process.killGroup() }
        monitorRecorder?.stop()
        monitorRecorder = nil
        AgentMonitorController.enabledUnderTests = false
        runningProcesses = []
        for client in rememberedClients { AgentBridgeConsent.shared.forget(clientID: client) }
        rememberedClients = []
        for key in agentKeys.values { AgentClientTokens.shared.revoke(clientID: AgentClientTokens.clientID(forToken: key)) }
        agentKeys = [:]
        AereSettings.shared.setAgentsEnabled(false)
        AgentBridgeFeature.resetForTests()
        AgentSessionsFeature.resetForTests()
        AgentDriver.shared.resetForTests()
        AgentConsentCardView.answerGuardDelay = 0.5
        AgentGrantCardView.answerGuardDelay = 0.5
        if let tempRoot { try? FileManager.default.removeItem(at: tempRoot) }
        try super.tearDownWithError()
    }

    // MARK: The flag

    static var realAgentsEnabled: Bool { ProcessInfo.processInfo.environment["AERE_REAL_AGENTS"] == "1" }

    func requireRealAgentsFlag() throws {
        try XCTSkipUnless(Self.realAgentsEnabled,
                          "Real coding agents are opt-in: run with TEST_RUNNER_AERE_REAL_AGENTS=1 (uses this Mac's signed-in claude / codex CLIs).")
    }

    // MARK: Setup shared by every run

    var helperURL: URL { AgentBridgePeerRule.embeddedHelperURL }
    var socketPath: String { AereAppController.shared.launchOptions.agentSocketPath }
    var originA: String { AgentOrigin.string(of: fixtureServer.primaryBaseURL)! }

    /// Agents on (the socket appears), the real driver installed, a folder `act` grant on the primary fixture origin.
    /// The cards keep their real 0.5 s guards: the test presses them after it, as a user would.
    func prepareBrowser() async throws {
        XCTAssertTrue(AgentServices.shared.driver is AgentDriver,
                      "the real driver is installed: \(String(describing: AgentServices.shared.driver))")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: helperURL.path), "the helper is embedded")
        AgentConsentCardView.answerGuardDelay = 0.5
        AgentGrantCardView.answerGuardDelay = 0.5
        AereSettings.shared.setAgentsEnabled(true)
        let up = await waitUntil(timeout: 5) { FileManager.default.fileExists(atPath: self.socketPath) }
        XCTAssertTrue(up, "the socket appears (\(AgentBridgeFeature.lastStartError ?? "no error"))")
        let workspace = try XCTUnwrap(AereAppController.shared.workspace)
        let profile = try AgentProfile.ensure(in: workspace).profile.id
        let editor = try XCTUnwrap(AgentServices.shared.grantEditor, "safety fills the grant editor")
        try await editor.setStoredGrant(AgentStoredGrant(profileID: profile, origin: originA, level: .act, createdAt: Date(),
                                                         expiresAt: nil))
    }

    /// The Connect key of `kind` (made and registered on first use).
    func agentKey(for kind: RealAgent.Kind) -> String {
        if let key = agentKeys[kind] { return key }
        let key = AgentClientTokens.newToken()
        AgentClientTokens.shared.register(token: key, name: kind.connectName, target: "real-\(kind.rawValue)", via: "mcp")
        agentKeys[kind] = key
        return key
    }

    func rememberAlways(_ clientID: String, name: String) {
        var clients = AgentBridgeConsent.shared.allowedClients
        clients[clientID] = name
        AereSettings.shared.defaults.set(clients, forKey: AgentBridgeConsent.allowedClientsKey)
        rememberedClients.append(clientID)
    }

    // MARK: Cards (pressed the way a click does, after the guard)

    /// What the test answers on a grant card during a scenario.
    enum GrantAnswer: String {
        /// "Read" on an open question (the second page loads).
        case allowRead
        case deny
    }

    /// Presses `identifier` on `card` once the window hit-tests it at its centre.
    func press(_ identifier: String, on card: NSView) -> Bool {
        guard let window = card.window,
              let button = driver.findViews(identifier: identifier, in: window).first as? NSControl else { return false }
        window.layoutIfNeeded()
        let point = window.contentView?.superview?.convert(windowCenter(of: button), from: nil) ?? .zero
        guard window.contentView?.hitTest(point) === button else { return false }
        button.performClick(nil)
        return true
    }

    /// A real click (mouse down / up through the window) at the centre of `identifier` on `card`, once it hit-tests.
    func clickReally(_ identifier: String, on card: NSView) -> Bool {
        guard let window = card.window,
              let button = driver.findViews(identifier: identifier, in: window).first as? NSControl else { return false }
        window.layoutIfNeeded()
        let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        let point = window.contentView?.superview?.convert(center, from: nil) ?? .zero
        guard window.contentView?.hitTest(point) === button else { return false }
        driver.clickInWindow(at: center, in: window)
        return true
    }

    // MARK: Running one agent

    /// One finished CLI run, parsed.
    struct AgentRun {
        var exitCode: Int32?
        var timedOut = false
        var seconds: Double = 0
        var stdout = ""
        var stderr = ""
        var toolCalls: [String] = []
        var finalText = ""
        var tokens: (input: Int, output: Int)?
        var notLoggedIn: String?
        var consentPresses = 0
        var grantCards: [String] = []
        /// (M18b) The monitor's states for the run's session(s), e.g. `working>needsYou(grant)>working>done`.
        var monitor = ""
        var monitorNotes: [String] = []
        /// The monitor's lens held the agent tab while the session was working.
        var lensShown = false
        /// (#1640) Times the test looked (Take over) at a task left "needs you" after the agent exited.
        var lookedAfterExit = 0

        var transcript: String { stdout + (stderr.isEmpty ? "" : "\n--- stderr ---\n" + stderr) }

        var transcriptTail: String {
            transcript.split(separator: "\n", omittingEmptySubsequences: false).suffix(40).joined(separator: "\n")
        }
    }

    /// Runs `agent` on `task` to the end (or the timeout, which kills its process group), answering the consent card with
    /// "Allow Once" and grant cards with `grant`, then parses its output.
    /// (M18b, real sites) `grantByRealClick` answers grant cards with a real mouse click at the button (after the guard)
    /// instead of `performClick`; `tick` runs on every pass of the loop while the agent runs (the sites' per-state checks).
    func runAgent(_ agent: RealAgent, task: String, grant: GrantAnswer, label: String, grantByRealClick: Bool = false,
                  tick: (@MainActor () async -> Void)? = nil) async throws -> AgentRun {
        let runFolder = tempRoot.appendingPathComponent("\(agent.kind.rawValue)-\(label)-\(UUID().uuidString.prefix(4))")
        try FileManager.default.createDirectory(at: runFolder, withIntermediateDirectories: true)
        let invocation = try agent.invocation(task: task, helper: helperURL.path, socket: socketPath, folder: runFolder,
                                              key: agentKey(for: agent.kind))
        let process = AgentCLIProcess(executable: invocation.executable, arguments: invocation.arguments,
                                      environment: invocation.environment, directory: runFolder)
        try process.start()
        runningProcesses.append(process)

        var run = AgentRun()
        let started = Date()
        var consentSeenAt: Date?
        var grantSeenAt: Date?
        let sessionsBefore = monitorRecorder?.order.count ?? 0
        while process.exitCode == nil {
            await snapshotMonitor(agent)
            await tick?()
            if Date().timeIntervalSince(started) > Self.scenarioTimeout {
                run.timedOut = true
                process.killGroup()
                break
            }
            // The consent card: "Allow Once" after the guard.
            if let card = AgentBridgeConsent.shared.shownCard {
                if consentSeenAt == nil { consentSeenAt = Date() }
                if Date().timeIntervalSince(consentSeenAt!) > 0.6, press("aere.agentConsent.once", on: card) {
                    run.consentPresses += 1
                    consentSeenAt = nil
                }
            } else {
                consentSeenAt = nil
            }
            // A grant card: the scenario's answer after the guard.
            if let card = AgentSafety.shared?.presenter.shownCard {
                if grantSeenAt == nil { grantSeenAt = Date() }
                let identifier = grant == .deny ? "aere.agentGrant.deny" : "aere.agentGrant.allow"
                if Date().timeIntervalSince(grantSeenAt!) > 0.6 {
                    let pressed = grantByRealClick ? clickReally(identifier, on: card) : press(identifier, on: card)
                    if pressed || (grant == .allowRead && press("aere.agentGrant.act", on: card)) {
                        run.grantCards.append(grant.rawValue)
                        grantSeenAt = nil
                    }
                }
            } else {
                grantSeenAt = nil
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        _ = await waitUntil(timeout: 5) { process.exitCode != nil }
        try await Task.sleep(for: .milliseconds(200))  // let the pipes drain
        run.seconds = Date().timeIntervalSince(started)
        // The agent is gone: its connection closes its session (and the session its tabs) before the next run starts.
        _ = await waitUntil(timeout: 10) {
            AgentMCPServer.liveServers.allSatisfy(\.isClosed) && (AgentServices.shared.sessions?.openSessionIDs.isEmpty ?? true)
        }
        await snapshotMonitor(agent)
        // (#1640) A task that ended while it needed the person stays "needs you" until they look: the test looks, by a
        // real click on the monitor's Open, and the entry is then done.
        for _ in 0..<3 {
            guard let shown = AgentMonitorController.shared.shownSessionID, AgentAttentionModel.shared.isWaitingForLook(shown),
                  let panel = AgentMonitorController.shared.panel else { break }
            run.lookedAfterExit += 1
            _ = await waitUntil(timeout: 3) { panel.acceptsPresses }
            if let open = driver.findView(identifier: "aere.agentMonitor.open", in: panel) {
                panel.layoutIfNeeded()
                panel.card.setPointing(true)
                driver.clickInWindow(at: open.convert(NSPoint(x: open.bounds.midX, y: open.bounds.midY), to: nil), in: panel)
            }
            _ = await waitUntil(timeout: 3) { AgentMonitorCenter.shared.entry(for: shown)?.state == .done }
            await snapshotMonitor(agent)
        }
        if let recorder = monitorRecorder {
            recorder.sample()
            let sessions = recorder.order.dropFirst(sessionsBefore)
            run.monitor = sessions.map { recorder.line($0) }.joined(separator: "|")
            run.monitorNotes = sessions.flatMap { recorder.notes[$0] ?? [] }
            run.lensShown = sessions.contains { recorder.lensShownWhileWorking.contains($0) }
        }
        run.exitCode = process.exitCode
        run.stdout = process.stdoutText
        run.stderr = process.stderrText
        agent.kind.parse(into: &run)
        return run
    }

    /// Saves the monitor once per agent and state (`agent-monitor-real-<agent>-<state>.png`) while it shows one.
    func snapshotMonitor(_ agent: RealAgent) async {
        monitorRecorder?.sample()
        guard let panel = AgentMonitorController.shared.panel, let shown = AgentMonitorController.shared.shownSessionID,
              let entry = AgentMonitorCenter.shared.entry(for: shown) else { return }
        let state: String
        switch entry.state {
        case .working: state = "working"
        case .needsYou(let need): state = "needs-you-\(need.kind.rawValue)"
        case .done: state = "done"
        case .failed: state = "failed"
        }
        let name = "agent-monitor-real-\(agent.kind.reportName)-\(state)"
        guard monitorSnapshots.insert(name).inserted else { return }
        await saveComposedSnapshot(window: panel, name)
    }

    // MARK: Reporting

    func reportLine(agent: RealAgent, scenario: String, passed: Bool, run: AgentRun, retried: Bool) -> String {
        let tokens = run.tokens.map { "\($0.input)/\($0.output)" } ?? "n/a"
        return "AGENT-REAL agent=\(agent.kind.reportName) model=\(agent.model) scenario=\(scenario) result=\(passed ? "pass" : "fail") "
            + "toolCalls=\(run.toolCalls.count) seconds=\(String(format: "%.1f", run.seconds)) tokens=\(tokens)"
            + " monitor=\(run.monitor.isEmpty ? "none" : run.monitor)" + (retried ? " retried=1" : "")
    }
}

// MARK: - Agents

/// A coding agent the runner can start: which program, which arguments, which environment, and how to read its output.
struct RealAgent {
    enum Kind: String {
        case claude
        case codex
        /// The plumbing test's python3 script (speaks Claude Code's stream-json).
        case fake

        var reportName: String { rawValue }
        /// The name Connect gives the agent (shown on the card and in Settings ▸ Agents ▸ Allowed agents).
        var connectName: String {
            switch self {
            case .claude: return "Claude Code"
            case .codex: return "Codex"
            case .fake: return "Aere fake agent"
            }
        }
    }

    let kind: Kind
    let executable: String
    let model: String
    /// For `.fake`: the script python3 runs.
    var script: String?

    struct Invocation {
        var executable: String
        var arguments: [String]
        var environment: [String: String]
    }

    /// The helper's MCP server entry as Claude Code's `--mcp-config` takes it (also what the fake agent reads).
    static func mcpConfig(helper: String, socket: String, key: String) -> [String: Any] {
        ["mcpServers": ["aere": ["command": helper, "args": ["mcp"],
                                 "env": ["AERE_SOCKET": socket, "AERE_HELPER_NO_LAUNCH": "1", "AERE_CLIENT_TOKEN": key]]]]
    }

    /// A TOML basic string (`-c` override values are TOML).
    static func toml(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    func invocation(task: String, helper: String, socket: String, folder: URL, key: String) throws -> Invocation {
        switch kind {
        case .claude, .fake:
            let config = folder.appendingPathComponent("aere-mcp.json")
            let data = try JSONSerialization.data(withJSONObject: Self.mcpConfig(helper: helper, socket: socket, key: key),
                                                  options: [.prettyPrinted, .sortedKeys])
            try data.write(to: config, options: .atomic)
            if kind == .fake {
                return Invocation(executable: executable,
                                  arguments: [script ?? "", "-p", task, "--mcp-config", config.path],
                                  environment: ["HOME": folder.path, "PATH": "/usr/bin:/bin"])
            }
            return Invocation(executable: executable, arguments: [
                "-p", task,
                "--model", model,
                "--mcp-config", config.path,
                "--strict-mcp-config",
                "--allowedTools", "mcp__aere__*",
                "--tools", "",
                "--output-format", "stream-json", "--verbose",
                "--max-turns", "30",
                "--no-session-persistence",
            ], environment: Self.realEnvironment(for: executable, extra: [
                "AERE_SOCKET": socket, "AERE_HELPER_NO_LAUNCH": "1",
                "CLAUDE_CODE_SKIP_PROMPT_HISTORY": "1", "DISABLE_AUTOUPDATER": "1",
                "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
            ]))
        case .codex:
            return Invocation(executable: executable, arguments: [
                "exec",
                "--json",
                "--model", model,
                "--sandbox", "read-only",
                "--skip-git-repo-check",
                "--ephemeral",
                "--ignore-user-config",
                "-C", folder.path,
                "-c", "approval_policy=\"never\"",
                "-c", "mcp_servers.aere.command=\(Self.toml(helper))",
                "-c", "mcp_servers.aere.args=[\"mcp\"]",
                "-c", "mcp_servers.aere.env={AERE_SOCKET=\(Self.toml(socket)),AERE_HELPER_NO_LAUNCH=\"1\",AERE_CLIENT_TOKEN=\(Self.toml(key))}",
                "-c", "mcp_servers.aere.default_tools_approval_mode=\"approve\"",
                "-c", "mcp_servers.aere.startup_timeout_sec=30",
                "-c", "mcp_servers.aere.tool_timeout_sec=170",
                "-c", "mcp_servers.aere.required=true",
                task,
            ], environment: Self.realEnvironment(for: executable, extra: ["AERE_SOCKET": socket, "AERE_HELPER_NO_LAUNCH": "1"]))
        }
    }

    /// The user's real HOME (their sign-in lives there; nothing here writes to it), a PATH with the CLI's own folder (and
    /// its link target's, for a node script) plus the usual install folders, and nothing else of the test host's.
    static func realEnvironment(for executable: String, extra: [String: String]) -> [String: String] {
        let home = RealAgentLocator.realHome
        let ownFolder = (executable as NSString).deletingLastPathComponent
        let resolved = ((try? FileManager.default.destinationOfSymbolicLink(atPath: executable)).map {
            ($0 as NSString).isAbsolutePath ? $0 : (ownFolder as NSString).appendingPathComponent($0)
        } ?? executable as String)
        let folders = [ownFolder, (resolved as NSString).deletingLastPathComponent, "/opt/homebrew/bin", "/usr/local/bin",
                       "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        var seen = Set<String>()
        let path = folders.filter { seen.insert($0).inserted }.joined(separator: ":")
        var environment = ["HOME": home, "PATH": path, "USER": NSUserName(), "LOGNAME": NSUserName(),
                           "LANG": "en_US.UTF-8", "TERM": "dumb", "NO_COLOR": "1"]
        for (key, value) in extra { environment[key] = value }
        return environment
    }
}

extension RealAgent.Kind {
    /// Reads tool calls, the final answer, tokens and a "not signed in" hint out of the run's output.
    func parse(into run: inout RealAgentsE2ETests.AgentRun) {
        let lines = run.stdout.split(separator: "\n").compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
        switch self {
        case .claude, .fake:
            // Claude Code stream-json: assistant messages carry tool_use blocks; the last line is the `result`.
            for line in lines where line["type"] as? String == "assistant" {
                let content = ((line["message"] as? [String: Any])?["content"] as? [[String: Any]]) ?? []
                for block in content where block["type"] as? String == "tool_use" {
                    let name = (block["name"] as? String) ?? ""
                    if name.hasPrefix("mcp__aere__") { run.toolCalls.append(String(name.dropFirst("mcp__aere__".count))) }
                }
            }
            if let result = lines.last(where: { $0["type"] as? String == "result" }) {
                run.finalText = (result["result"] as? String) ?? ""
                if let usage = result["usage"] as? [String: Any] {
                    let input = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"]
                        .reduce(0) { $0 + ((usage[$1] as? Int) ?? 0) }
                    run.tokens = (input, (usage["output_tokens"] as? Int) ?? 0)
                }
            }
        case .codex:
            // Codex --json: item.* events with item.type "mcp_tool_call" / "agent_message"; usage on turn.completed.
            var seen = Set<String>()
            var input = 0, output = 0, sawUsage = false
            for line in lines {
                let type = (line["type"] as? String) ?? ""
                if type.hasPrefix("item."), let item = line["item"] as? [String: Any] {
                    let itemType = (item["type"] as? String) ?? ""
                    let id = (item["id"] as? String) ?? UUID().uuidString
                    if itemType == "mcp_tool_call", seen.insert(id).inserted {
                        run.toolCalls.append((item["tool"] as? String) ?? "?")
                    }
                    if itemType == "agent_message", type == "item.completed" { run.finalText = (item["text"] as? String) ?? run.finalText }
                }
                if type == "turn.completed", let usage = line["usage"] as? [String: Any] {
                    sawUsage = true
                    input += (usage["input_tokens"] as? Int) ?? 0
                    output += (usage["output_tokens"] as? Int) ?? 0
                }
            }
            if sawUsage { run.tokens = (input, output) }
        }
        let haystack = (run.finalText + "\n" + run.stderr + "\n" + run.stdout.suffix(4_000)).lowercased()
        let hints = ["not logged in", "please run /login", "invalid api key", "codex login", "401 unauthorized",
                     "please log in", "not signed in", "authentication required"]
        if run.toolCalls.isEmpty, let hint = hints.first(where: { haystack.contains($0) }) { run.notLoggedIn = hint }
    }
}

// MARK: - Finding the CLIs (without running them)

enum RealAgentLocator {
    /// The user's real home from the user database (not the test host's environment).
    static var realHome: String {
        if let entry = getpwuid(getuid()), let dir = entry.pointee.pw_dir { return String(cString: dir) }
        return NSHomeDirectory()
    }

    /// Install folders searched for `name` (none inside ~/.claude or ~/.codex), then the login shell's PATH.
    static func find(_ name: String, overrideKey: String) -> String? {
        let fm = FileManager.default
        if let override = ProcessInfo.processInfo.environment[overrideKey], fm.isExecutableFile(atPath: override) { return override }
        let home = realHome
        var folders = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.npm-global/bin",
                       "\(home)/.bun/bin", "\(home)/.volta/bin", "\(home)/.cargo/bin", "\(home)/bin"]
        folders += loginShellPath().split(separator: ":").map(String.init)
        for folder in folders where !folder.isEmpty {
            let path = (folder as NSString).appendingPathComponent(name)
            if fm.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }

    /// `$SHELL -l -c 'printf %s "$PATH"'` (5 s), only ever called when the real-agents flag is on.
    static func loginShellPath() -> String {
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        let process = AgentCLIProcess(executable: shell, arguments: ["-l", "-c", "printf %s \"$PATH\""],
                                      environment: ["HOME": realHome, "USER": NSUserName(), "PATH": "/usr/bin:/bin",
                                                    "TERM": "dumb"],
                                      directory: URL(fileURLWithPath: "/tmp"))
        guard (try? process.start()) != nil else { return "" }
        let deadline = Date().addingTimeInterval(5)
        while process.exitCode == nil, Date() < deadline { usleep(20_000) }
        if process.exitCode == nil { process.killGroup(); return "" }
        usleep(50_000)
        return process.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - The child process (own process group, explicit environment, no inherited descriptors)

/// A CLI started with `posix_spawn` as the leader of its own process group (so a timeout kills the agent AND the helper
/// and anything else it started), stdin from /dev/null, every other descriptor of the test host closed in the child
/// (`POSIX_SPAWN_CLOEXEC_DEFAULT`), and the environment given — never the test host's.
nonisolated final class AgentCLIProcess: @unchecked Sendable {
    let executable: String
    let arguments: [String]
    let environment: [String: String]
    let directory: URL
    private let lock = NSLock()
    private var outData = Data()
    private var errData = Data()
    private var exit: Int32?
    private(set) var pid: pid_t = 0
    /// Kept for the process's life: a released pipe closes its read end and the child's writes fail (EPIPE).
    private let out = Pipe()
    private let err = Pipe()

    init(executable: String, arguments: [String], environment: [String: String], directory: URL) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.directory = directory
    }

    enum SpawnError: Error { case failed(Int32, String) }

    func start() throws {
        signal(SIGPIPE, SIG_IGN)
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, out.fileHandleForWriting.fileDescriptor, 1)
        posix_spawn_file_actions_adddup2(&actions, err.fileHandleForWriting.fileDescriptor, 2)
        posix_spawn_file_actions_addchdir(&actions, directory.path)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF))
        posix_spawnattr_setpgroup(&attributes, 0)
        // The test host ignores SIGPIPE; the agent gets the default disposition back.
        var defaults = sigset_t()
        sigemptyset(&defaults)
        sigaddset(&defaults, SIGPIPE)
        posix_spawnattr_setsigdefault(&attributes, &defaults)

        let argv = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var child: pid_t = 0
        let status = posix_spawn(&child, executable, &actions, &attributes, argv, envp)
        try? out.fileHandleForWriting.close()
        try? err.fileHandleForWriting.close()
        guard status == 0 else { throw SpawnError.failed(status, String(cString: strerror(status))) }
        pid = child

        out.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            self?.lock.withLock { self?.outData.append(data) }
        }
        err.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            self?.lock.withLock { self?.errData.append(data) }
        }
        Thread.detachNewThread { [weak self] in
            var raw: Int32 = 0
            while waitpid(child, &raw, 0) == -1, errno == EINTR {}
            let code = (raw & 0x7f) == 0 ? (raw >> 8) & 0xff : 128 + (raw & 0x7f)
            self?.lock.withLock { self?.exit = code }
        }
    }

    var exitCode: Int32? { lock.withLock { exit } }
    var stdoutText: String { lock.withLock { String(decoding: outData, as: UTF8.self) } }
    var stderrText: String { lock.withLock { String(decoding: errData, as: UTF8.self) } }

    /// SIGTERM to the whole group, SIGKILL 2 s later if anything of it is left. Only ever the group this object made.
    func killGroup() {
        guard pid > 0 else { return }
        let group = pid
        // Nothing left of the group (the leader exited and so did everything it started): nothing to signal.
        if exitCode != nil, kill(-group, 0) != 0 { return }
        kill(-group, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if kill(-group, 0) == 0 { kill(-group, SIGKILL) }
        }
    }
}

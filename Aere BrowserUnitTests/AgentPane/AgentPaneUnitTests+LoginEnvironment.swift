@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (Owner, 2026-12-12: "full for all agents please it should behave exactly like the harness in a terminal … 1:1
/// parity".) Agents used to start with a trimmed environment (HOME, PATH, USER, LOGNAME, LANG, TMPDIR, SHELL, TERM), so a
/// proxy, a tool setting or a key kept in ~/.zshrc never reached them. Now they get the person's whole login environment,
/// read once from `$SHELL -l -i -c` (login + interactive, like a Terminal tab).
extension AgentPaneUnitTests {
    private func fakeEnvShell(_ cli: AgentFakeCLIs, failInteractive: Bool = false, entries: [String]) throws -> URL {
        let args = cli.root.appendingPathComponent("env-shell-args.txt").path
        let body = entries.map { $0.replacingOccurrences(of: "'", with: "'\\''") + "\\0" }.joined()
        let refuse = failInteractive ? "case \"$2\" in -i) exit 1;; esac\n" : ""
        // The detector's own PATH question (no marker in it) gets a plain PATH line, as a real shell would answer.
        let path = entries.first { $0.hasPrefix("PATH=") }.map { String($0.dropFirst(5)) } ?? "/usr/bin:/bin"
        return try cli.installScript("env-shell", body: """
        printf '%s\\n' "$*" >> '\(args)'
        case "$*" in *\(AgentDetector.environmentMarker)*) ;; *) printf '%s\\n' '\(path)'; exit 0;; esac
        \(refuse)echo 'welcome from the rc file'
        printf '\\n%s\\n' \(AgentDetector.environmentMarker)
        printf '\(body)'
        printf 'logout noise'
        """, in: cli.root)
    }

    private func shellArguments(_ cli: AgentFakeCLIs) -> [String] {
        ((try? String(contentsOf: cli.root.appendingPathComponent("env-shell-args.txt"), encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }

    func testLoginEnvironmentParsesAfterTheMarkerAndDropsShellBookkeeping() {
        let output = "banner =x\n" + AgentDetector.environmentMarker + "\n"
            + "PATH=/opt/homebrew/bin:/usr/bin\0HTTPS_PROXY=http://proxy.local:8080\0MULTI=a\nb=c\0PWD=/tmp\0SHLVL=2\0_=/usr/bin/env\0"
            + "OLDPWD=/\0bad name=x\0=empty\0EMPTY=\0trailing noise"
        let env = try? XCTUnwrap(AgentDetector.parseEnvironment(output))
        XCTAssertEqual(env?["PATH"], "/opt/homebrew/bin:/usr/bin")
        XCTAssertEqual(env?["HTTPS_PROXY"], "http://proxy.local:8080")
        XCTAssertEqual(env?["MULTI"], "a\nb=c", "a value may hold newlines and '='")
        XCTAssertEqual(env?["EMPTY"], "")
        for gone in ["PWD", "SHLVL", "_", "OLDPWD", "bad name", ""] { XCTAssertNil(env?[gone], gone) }
        XCTAssertEqual(env?.count, 4, "\(env ?? [:])")
        XCTAssertNil(AgentDetector.parseEnvironment("no marker\0PATH=/x\0"))
        XCTAssertNil(AgentDetector.parseEnvironment("\n" + AgentDetector.environmentMarker + "\nHOME=/h\0"), "no PATH, not an environment")
    }

    /// Read as a Terminal tab reads it (login + interactive); an rc file that fails interactively falls back to a login
    /// shell; a shell that can't run gives nil.
    func testLoginEnvironmentIsReadLikeATerminalTabWithAFallback() async throws {
        let cli = try AgentFakeCLIs()
        addTeardownBlock { MainActor.assumeIsolated { cli.cleanup() } }
        let entries = ["PATH=/custom/bin:/usr/bin", "HTTPS_PROXY=http://proxy.local:8080", "MY_TOOL_SETTING=on", "PWD=/elsewhere"]
        let shell = try fakeEnvShell(cli, entries: entries)
        let read = await AgentDetector.readLoginEnvironment(cli.environment(shell: shell))
        let env = try XCTUnwrap(read)
        XCTAssertEqual(env, ["PATH": "/custom/bin:/usr/bin", "HTTPS_PROXY": "http://proxy.local:8080", "MY_TOOL_SETTING": "on"])
        XCTAssertEqual(shellArguments(cli).count, 1)
        XCTAssertTrue(shellArguments(cli).first?.hasPrefix("-l -i -c") ?? false, "\(shellArguments(cli))")
        // The shell starts clean, as Terminal's does: nothing of Aere's own process (or the test runner's) leaks in.
        let seed = AgentDetector.loginShellSeed(cli.environment(shell: shell))
        XCTAssertFalse(seed.keys.contains { $0.hasPrefix("XCTest") || $0.hasPrefix("DYLD_") || $0.hasPrefix("XPC_") }, "\(seed.keys)")
        XCTAssertTrue(Set(seed.keys).isSubset(of: AgentDetector.loginShellSeedNames), "\(seed.keys.sorted())")
        XCTAssertEqual(seed["HOME"], cli.home.path)

        let cli2 = try AgentFakeCLIs()
        addTeardownBlock { MainActor.assumeIsolated { cli2.cleanup() } }
        let picky = try fakeEnvShell(cli2, failInteractive: true, entries: entries)
        let fallback = await AgentDetector.readLoginEnvironment(cli2.environment(shell: picky))
        XCTAssertEqual(fallback?["MY_TOOL_SETTING"], "on")
        XCTAssertEqual(shellArguments(cli2).map { String($0.prefix(8)) }, ["-l -i -c", "-l -c pr"])

        let none = await AgentDetector.readLoginEnvironment(cli.environment(shell: try cli.failingShell(), shellTimeout: 3))
        XCTAssertNil(none)
    }

    /// The person's whole environment reaches the agent, a key they keep there included (it's their harness), minus the
    /// shell's bookkeeping; a program Aere installed still gets Aere's Node first on PATH; only a key Aere delivered may
    /// be used to sign the agent in.
    func testAgentsGetThePersonsWholeEnvironment() throws {
        let folder = URL(fileURLWithPath: "/tmp")
        let mine: [String: String] = ["PATH": "/custom/bin:/usr/bin", "HOME": "/Users/me", "HTTPS_PROXY": "http://proxy.local:8080",
                                      "GEMINI_API_KEY": "users-own-key", "MY_TOOL_SETTING": "on", "PWD": "/elsewhere"]
        var plan = AgentPaneLauncher.Plan(kind: .antigravity, protocolKind: .acp, executable: URL(fileURLWithPath: "/usr/local/bin/agy"),
                                          arguments: ["acp"], keyVariable: nil, loginPath: "/usr/bin:/bin")
        plan.environment = mine
        let launch = try AgentPaneLauncher.launch(plan: plan, credential: nil, workingDirectory: folder)
        var expected = mine
        expected["PWD"] = nil
        XCTAssertEqual(launch.environment, expected, "1:1 with the person's own environment")
        XCTAssertNil(launch.deliveredKeyVariable, "the person's own key is theirs: Aere never signs in with it")

        // When the login environment couldn't be read: the app's own environment with the login PATH, never trimmed.
        let fallback = AgentPaneLauncher.agentEnvironment(login: nil, loginPath: "/login/bin:/usr/bin")
        XCTAssertEqual(fallback["PATH"], "/login/bin:/usr/bin")
        XCTAssertNotNil(fallback["HOME"])
        XCTAssertFalse(fallback.keys.contains { $0.hasPrefix("DYLD_") || $0.hasPrefix("XCTest") || $0.hasPrefix("__XPC_") })
        XCTAssertEqual(AgentPaneLauncher.agentEnvironment(login: mine, loginPath: "/other"), mine)

        // A program Aere installed: Aere's folders first, then the person's own PATH.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("aere-env-\(UUID().uuidString)", isDirectory: true)
        AgentAdapterInstaller.rootOverride = root
        addTeardownBlock { AgentAdapterInstaller.rootOverride = nil }
        var aere = plan
        aere.executable = AgentAntigravityRuntime.programURL
        let aereLaunch = try AgentPaneLauncher.launch(plan: aere, credential: nil, workingDirectory: folder)
        let path = try XCTUnwrap(aereLaunch.environment["PATH"])
        XCTAssertTrue(path.hasPrefix(AgentAdapterInstaller.binDirectory.path + ":"), path)
        XCTAssertTrue(path.hasSuffix(":/custom/bin:/usr/bin"), path)
        XCTAssertEqual(aereLaunch.environment["HTTPS_PROXY"], "http://proxy.local:8080")

        // A key Aere delivers is marked as such (and scrubs the other key-looking variables, as before).
        var keyed = plan
        keyed.keyVariable = "GEMINI_API_KEY"
        let keyedLaunch = try AgentPaneLauncher.launch(plan: keyed, credential: "aere-delivered", workingDirectory: folder)
        XCTAssertEqual(keyedLaunch.deliveredKeyVariable, "GEMINI_API_KEY")
        XCTAssertEqual(keyedLaunch.environment["GEMINI_API_KEY"], "aere-delivered")
        XCTAssertEqual(keyedLaunch.environment["MY_TOOL_SETTING"], "on")
    }

    /// End to end through the launcher: the plan it hands out carries the login environment read with the detection.
    func testLauncherPlansCarryTheLoginEnvironment() async throws {
        let cli = try AgentFakeCLIs()
        addTeardownBlock { MainActor.assumeIsolated { cli.cleanup() } }
        try cli.install("codex")
        let shell = try fakeEnvShell(cli, entries: ["PATH=\(cli.bin.path):/usr/bin:/bin", "HTTPS_PROXY=http://proxy.local:8080",
                                                    "HOME=\(cli.home.path)"])
        var environment = cli.environment(shell: shell)
        environment.checksVersions = false
        AgentSettingsHooks.detectorEnvironment = environment
        AgentPaneLauncher.shared.resetForTests()
        addTeardownBlock {
            MainActor.assumeIsolated {
                AgentSettingsHooks.detectorEnvironment = nil
                AgentPaneLauncher.shared.resetForTests()
            }
        }
        _ = await AgentPaneLauncher.shared.choices()
        let plan = try XCTUnwrap(AgentPaneLauncher.shared.plan(for: .codex))
        XCTAssertEqual(plan.environment?["HTTPS_PROXY"], "http://proxy.local:8080")
        let launch = try AgentPaneLauncher.launch(plan: plan, credential: nil, workingDirectory: cli.root)
        XCTAssertEqual(launch.environment["HTTPS_PROXY"], "http://proxy.local:8080")
        XCTAssertEqual(launch.environment["PATH"], "\(cli.bin.path):/usr/bin:/bin")
    }
}

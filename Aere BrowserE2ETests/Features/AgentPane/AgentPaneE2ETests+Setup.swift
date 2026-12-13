@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Agent pane setup, beta 19) Settings said "Claude Code ✓ Connected" while the pane said "claude-agent-acp isn't
/// installed": connected means Claude Code can use Aere, the pane also needs Claude's chat adapter. Now the pane offers a
/// one-press setup that installs the adapter into Aere's own folder, the launcher finds that copy, and nothing in the pane
/// names a program people never heard of.
extension AgentPaneE2ETests {
    private func detection(_ found: [String: String]) -> AgentDetection {
        AgentDetection(programs: AgentDetector.programNames.map {
            AgentDetectedProgram(name: $0, path: found[$0], version: nil, versionTimedOut: false)
        }, loginPath: "/usr/bin:/bin", shellProblem: nil)
    }

    /// A private adapter folder for this test (never the real one), removed afterwards.
    private func adapterRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("aere-adapter-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        AgentAdapterInstaller.rootOverride = root
        addTeardownBlock {
            AgentAdapterInstaller.rootOverride = nil
            try? FileManager.default.removeItem(at: root)
        }
        return root
    }

    func testClaudeChoiceOffersSetupAndFindsAereInstalledAdapter() throws {
        let root = try adapterRoot()
        // Claude Code without the adapter: one press sets it up, in words people know.
        let needsSetup = AgentPaneLauncher.claudeChoice(detection(["claude": "/usr/local/bin/claude"]))
        XCTAssertFalse(needsSetup.isAvailable)
        XCTAssertTrue(needsSetup.needsSetup)
        XCTAssertFalse(needsSetup.unavailableReason?.contains("acp") ?? true, "no adapter name in the pane: \(needsSetup.unavailableReason ?? "")")
        XCTAssertFalse(needsSetup.setupInstallsAgent, "Claude Code is here: only its chat part is missing")
        // (beta 20) No Claude Code at all: one press installs it (the adapter brings Claude Code with it).
        let missing = AgentPaneLauncher.claudeChoice(detection([:]))
        XCTAssertFalse(missing.isAvailable)
        XCTAssertTrue(missing.needsSetup)
        XCTAssertTrue(missing.setupInstallsAgent)
        XCTAssertTrue(missing.unavailableReason?.contains("Press to install") ?? false, missing.unavailableReason ?? "")
        // The adapter on PATH wins.
        let onPath = detection(["claude": "/usr/local/bin/claude", "claude-agent-acp": "/opt/homebrew/bin/claude-agent-acp"])
        XCTAssertTrue(AgentPaneLauncher.claudeChoice(onPath).isAvailable)
        XCTAssertEqual(AgentAdapterInstaller.claudeAdapterPath(onPath), "/opt/homebrew/bin/claude-agent-acp")

        // Aere's own copy (what Set up installs) makes Claude ready.
        let bin = root.appendingPathComponent("node_modules/.bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let adapter = bin.appendingPathComponent("claude-agent-acp")
        try "#!/bin/sh\nexit 0\n".write(to: adapter, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: adapter.path)
        XCTAssertEqual(AgentAdapterInstaller.installedClaudeAdapter(), adapter.path)
        let ready = AgentPaneLauncher.claudeChoice(detection(["claude": "/usr/local/bin/claude"]))
        XCTAssertTrue(ready.isAvailable)
        XCTAssertFalse(ready.needsSetup)
    }

    func testAdapterInstallerReadsNodeVersionsAndNpmErrors() {
        XCTAssertEqual(AgentAdapterInstaller.nodeMajor("v22.11.0\n"), 22)
        XCTAssertEqual(AgentAdapterInstaller.nodeMajor("v18.2.1"), 18)
        XCTAssertNil(AgentAdapterInstaller.nodeMajor("node: command not found"))
        let npm = "npm warn deprecated x\nnpm error code E404\nnpm error 404 Not Found - GET https://registry.npmjs.org/x\nnpm error log\n"
        XCTAssertEqual(AgentAdapterInstaller.summarize(npm), "npm error code E404 npm error 404 Not Found - GET https://registry.npmjs.org/x")
        XCTAssertEqual(AgentAdapterInstaller.summarize(""), "npm stopped without saying why.")
        XCTAssertTrue(AgentAdapterInstaller.Failure.noNode.errorDescription?.contains("Node.js 22") ?? false)
    }

    // MARK: Node.js and installs (beta 20)

    /// A tarball shaped like nodejs.org's: `<top>/bin/node` (prints a version) and `<top>/bin/npm` (records how it was
    /// run, then "installs" `program` into `--prefix`'s node_modules/.bin). Returns its file URL and SHA-256.
    private func fakeNodeArchive(nodeVersion: String = "v26.15.0", program: String) throws -> (URL, String) {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("aere-fake-node-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: work) }
        let bin = work.appendingPathComponent("node-fake/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let node = "#!/bin/sh\necho \(nodeVersion)\n"
        let npm = """
        #!/bin/sh
        prefix=""
        all="$*"
        while [ $# -gt 0 ]; do
          if [ "$1" = "--prefix" ]; then prefix="$2"; shift; fi
          shift
        done
        mkdir -p "$prefix/node_modules/.bin"
        printf '%s\\n' "$all" > "$prefix/npm-args.txt"
        printf '%s\\n' "$PATH" > "$prefix/npm-path.txt"
        printf '%s\\n' "$npm_config_cache" > "$prefix/npm-cache.txt"
        printf '#!/bin/sh\\necho ok\\n' > "$prefix/node_modules/.bin/\(program)"
        chmod +x "$prefix/node_modules/.bin/\(program)"

        """
        for (name, text) in [("node", node), ("npm", npm)] {
            let file = bin.appendingPathComponent(name)
            try text.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        let archive = work.appendingPathComponent("node.tar.gz")
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-czf", archive.path, "-C", work.path, "node-fake"]
        try tar.run()
        tar.waitUntilExit()
        XCTAssertEqual(tar.terminationStatus, 0)
        return (archive, try XCTUnwrap(AgentNodeRuntime.sha256Hex(of: archive)))
    }

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func add(_ line: String) { lock.withLock { items.append(line) } }
        var all: [String] { lock.withLock { items } }
    }

    /// No Node.js on the Mac: Aere downloads its own (checked against the pinned hash), installs the agent with it into its
    /// own folder, keeps npm's cache there too, and says what it's doing in plain words. Nothing lands outside the folder.
    func testInstallWithoutNodeGetsAereOwnVerifiedNodeThenTheAgent() async throws {
        let root = try adapterRoot()
        let (archive, hash) = try fakeNodeArchive(program: "copilot")
        AgentNodeRuntime.sourceOverride = .init(url: archive, sha256: hash)
        addTeardownBlock { AgentNodeRuntime.sourceOverride = nil }
        XCTAssertNil(AgentNodeRuntime.installedBin())

        let lines = Lines()
        let path = try await AgentAdapterInstaller.install(.copilot, loginPath: "/nonexistent-folder", progress: { lines.add($0) })
        XCTAssertEqual(path, root.appendingPathComponent("node_modules/.bin/copilot").path)
        let bin = try XCTUnwrap(AgentNodeRuntime.installedBin(), "Aere's own Node is in place")
        XCTAssertTrue(bin.hasPrefix(root.path + "/Node/node-v\(AgentNodeRuntime.version)-darwin-"), bin)
        let args = try String(contentsOf: root.appendingPathComponent("npm-args.txt"), encoding: .utf8)
        XCTAssertTrue(args.contains("--ignore-scripts"), args)
        XCTAssertTrue(args.contains("@github/copilot@1.0.125"), "pinned: \(args)")
        let npmPath = try String(contentsOf: root.appendingPathComponent("npm-path.txt"), encoding: .utf8)
        XCTAssertTrue(npmPath.hasPrefix(bin + ":"), "npm runs on Aere's Node: \(npmPath)")
        let cache = try String(contentsOf: root.appendingPathComponent("npm-cache.txt"), encoding: .utf8)
        XCTAssertTrue(cache.hasPrefix(root.path), "npm's cache stays in Aere's folder: \(cache)")
        XCTAssertTrue(lines.all.contains { $0.hasPrefix("Downloading Node.js") }, "\(lines.all)")
        XCTAssertTrue(lines.all.contains { $0.hasPrefix("Installing GitHub Copilot") }, "\(lines.all)")
        XCTAssertFalse(lines.all.joined().contains("npm"), "no tool names in the words people see: \(lines.all)")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Node").path)
        XCTAssertFalse(leftovers.contains { $0.hasPrefix(".staging") }, "staging removed: \(leftovers)")

        // A program Aere installed runs with Aere's Node first on its PATH.
        let plan = AgentPaneLauncher.Plan(kind: .copilot, protocolKind: .acp, executable: URL(fileURLWithPath: path),
                                          arguments: ["--acp", "--stdio"], keyVariable: nil, loginPath: "/usr/bin:/bin")
        let launch = try AgentPaneLauncher.launch(plan: plan, credential: nil, workingDirectory: root)
        XCTAssertTrue(launch.environment["PATH"]?.hasPrefix(bin + ":") ?? false, launch.environment["PATH"] ?? "")
        // The person's own program keeps their PATH as it is.
        let own = AgentPaneLauncher.Plan(kind: .copilot, protocolKind: .acp, executable: URL(fileURLWithPath: "/opt/homebrew/bin/copilot"),
                                         arguments: ["--acp", "--stdio"], keyVariable: nil, loginPath: "/usr/bin:/bin")
        XCTAssertEqual(try AgentPaneLauncher.launch(plan: own, credential: nil, workingDirectory: root).environment["PATH"], "/usr/bin:/bin")

        // The choice is ready now.
        let found = detection([:])
        XCTAssertEqual(AgentAdapterInstaller.programPath("copilot", found), path)
    }

    /// A download that doesn't match the pinned hash is deleted and nothing is unpacked or run.
    func testNodeDownloadWithTheWrongHashIsRefused() async throws {
        let root = try adapterRoot()
        let (archive, _) = try fakeNodeArchive(program: "copilot")
        AgentNodeRuntime.sourceOverride = .init(url: archive, sha256: String(repeating: "0", count: 64))
        addTeardownBlock { AgentNodeRuntime.sourceOverride = nil }
        do {
            _ = try await AgentAdapterInstaller.install(.copilot, loginPath: "/nonexistent-folder")
            XCTFail("a wrong hash must stop the install")
        } catch let failure as AgentNodeRuntime.Failure {
            XCTAssertEqual(failure, .checksumMismatch)
            XCTAssertTrue(failure.errorDescription?.contains("didn't match") ?? false)
        }
        XCTAssertNil(AgentNodeRuntime.installedBin())
        XCTAssertNil(AgentAdapterInstaller.installedProgram("copilot"))
        let node = (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Node").path)) ?? []
        XCTAssertTrue(node.isEmpty, "nothing left behind: \(node)")
    }

    /// A user's own Node.js 22+ is used as it is: nothing is downloaded.
    func testOwnNewEnoughNodeIsUsedAndNothingIsDownloaded() async throws {
        let root = try adapterRoot()
        let (archive, hash) = try fakeNodeArchive(nodeVersion: "v24.1.0", program: "codex")
        // Unpack the fake by hand to stand in for the person's own Node on their PATH.
        let own = FileManager.default.temporaryDirectory.appendingPathComponent("aere-own-node-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: own) }
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-xzf", archive.path, "-C", own.path]
        try tar.run()
        tar.waitUntilExit()
        AgentNodeRuntime.sourceOverride = .init(url: URL(fileURLWithPath: "/nonexistent/node.tar.gz"), sha256: hash)
        addTeardownBlock { AgentNodeRuntime.sourceOverride = nil }
        let ownBin = own.appendingPathComponent("node-fake/bin").path
        let path = try await AgentAdapterInstaller.install(.codex, loginPath: ownBin + ":/usr/bin:/bin")
        XCTAssertEqual(path, root.appendingPathComponent("node_modules/.bin/codex").path)
        XCTAssertNil(AgentNodeRuntime.installedBin(), "no download when the Mac's Node is new enough")
        let args = try String(contentsOf: root.appendingPathComponent("npm-args.txt"), encoding: .utf8)
        XCTAssertTrue(args.contains("@openai/codex@"), args)
    }

    /// Sign-in for an agent Aere installed opens its own program in Terminal (through a script in Aere's folder).
    func testSignInCommandsPointAtAereOwnPrograms() throws {
        let root = try adapterRoot()
        XCTAssertNil(AgentAdapterInstaller.signInCommand(.codex), "nothing installed, nothing to open")
        XCTAssertNil(AgentAdapterInstaller.signInCommand(.antigravity), "no Antigravity anywhere, nothing to open")
        let bin = root.appendingPathComponent("node_modules/.bin", isDirectory: true)
        let sdk = root.appendingPathComponent("node_modules/@anthropic-ai/claude-agent-sdk-darwin-arm64", isDirectory: true)
        for folder in [bin, sdk] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        for file in [bin.appendingPathComponent("codex"), bin.appendingPathComponent("copilot"), sdk.appendingPathComponent("claude")] {
            try "#!/bin/sh\n".write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        XCTAssertEqual(AgentAdapterInstaller.signInCommand(.codex), [bin.appendingPathComponent("codex").path, "login"])
        XCTAssertEqual(AgentAdapterInstaller.signInCommand(.copilot), [bin.appendingPathComponent("copilot").path])
        XCTAssertEqual(AgentAdapterInstaller.signInCommand(.claude), [sdk.appendingPathComponent("claude").path])
        var opened: [(AgentPaneAgentKind, [String])] = []
        AgentAdapterInstaller.signInOpener = { opened.append(($0, $1)); return true }
        addTeardownBlock { MainActor.assumeIsolated { AgentAdapterInstaller.signInOpener = nil } }
        XCTAssertTrue(AgentAdapterInstaller.openSignIn(.codex, displayName: "Codex", loginPath: nil))
        XCTAssertEqual(opened.first?.1.last, "login")
    }

    /// Antigravity isn't on this Mac: one press installs it with plain progress under the button; then anything still
    /// left is said in one sentence.
    func testPaneInstallsAMissingAgentWithProgressThenSaysWhatIsLeft() async throws {
        let rig = paneRig()
        rig.launcher.choiceList = [
            AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: []),
            AgentPaneLauncher.installChoice(.antigravity, "Antigravity"),
        ]
        rig.launcher.choiceAfterSetUp[.antigravity] = AgentPaneAgentChoice(kind: .antigravity, displayName: "Antigravity", isAvailable: false,
                                                                          unavailableReason: "Sign in to your Google account first", models: [])
        rig.launcher.setUpDelay = 0.9
        rig.launcher.progressLines = ["Downloading Antigravity… 40%", "Unpacking Antigravity…"]
        let (controller, window) = try paneWindow()
        XCTAssertTrue(panePressShortcut(in: window))
        let pane = try paneView(controller)
        _ = await waitUntil(timeout: 3) { pane.chooserButtons.count == 2 }
        let antigravity = try XCTUnwrap(try paneFind("aere.agentPane.agent.antigravity", in: window) as? ScribbleNSButton)
        XCTAssertTrue(antigravity.isEnabled, "a missing agent can be pressed to install it")
        XCTAssertEqual(antigravity.accessibilityValue() as? String, "needsSetup")
        let reason = try XCTUnwrap(driver.findView(identifier: "aere.agentPane.agentReason.antigravity", in: window) as? NSTextField)
        XCTAssertTrue(reason.stringValue.contains("Not on this Mac yet"), reason.stringValue)
        await paneSnapshot(window, "agent-pane-install-offer")

        paneClick(antigravity, in: window)
        let downloading = await waitUntil(timeout: 3) { reason.stringValue.hasPrefix("Downloading Antigravity") }
        XCTAssertTrue(downloading, reason.stringValue)
        await paneSnapshot(window, "agent-pane-install-progress")
        let installing = await waitUntil(timeout: 3) { reason.stringValue.hasPrefix("Unpacking Antigravity") }
        XCTAssertTrue(installing, reason.stringValue)

        // After setup the chooser rows are built again from the new list: look the note up afresh.
        func note() -> String {
            (driver.findView(identifier: "aere.agentPane.agentReason.antigravity", in: window) as? NSTextField)?.stringValue ?? ""
        }
        let left = await waitUntil(timeout: 5) { note().contains("is installed") }
        XCTAssertTrue(left, note())
        XCTAssertTrue(note().contains("Google account"), note())
        XCTAssertNil(controller.agentPaneController.chat, "no chat while something is still missing")
        XCTAssertEqual(rig.launcher.setUps, [.antigravity])
    }

    /// An agent Aere installed that isn't signed in: the pane opens its sign-in in Terminal and says so.
    func testSignedOutAgentOpensItsSignIn() async throws {
        let rig = paneRig()
        rig.launcher.choiceList = [
            AgentPaneAgentChoice(kind: .copilot, displayName: "GitHub Copilot", isAvailable: true, unavailableReason: nil, models: []),
        ]
        rig.launcher.signedOut = [.copilot]
        rig.launcher.signInOpens = true
        let (controller, window) = try paneWindow()
        XCTAssertTrue(panePressShortcut(in: window))
        let pane = try paneView(controller)
        _ = await waitUntil(timeout: 3) { pane.chooserButtons.count == 1 }
        let copilot = try XCTUnwrap(try paneFind("aere.agentPane.agent.copilot", in: window) as? ScribbleNSButton)
        paneClick(copilot, in: window)
        let failed = await waitUntil(timeout: 5) {
            if case .failed(let why) = controller.agentPaneController.chat?.phase { return why.contains("Terminal") }
            return false
        }
        XCTAssertTrue(failed, "\(String(describing: controller.agentPaneController.chat?.phase))")
        XCTAssertEqual(rig.launcher.signIns, [.copilot])

        // The person's own copy (nothing for Aere to open) keeps the agent's own words.
        rig.launcher.signInOpens = false
        controller.agentPaneController.endChat()
        controller.agentPaneController.startChat(rig.launcher.choiceList[0])
        let own = await waitUntil(timeout: 5) {
            if case .failed(let why) = controller.agentPaneController.chat?.phase { return why.contains("/login") }
            return false
        }
        XCTAssertTrue(own)
    }

    /// Finishing onboarding with agents on finishes the setup of agents already on the Mac, never installs new ones.
    func testOnboardingSetsUpAgentsAlreadyHereOnly() async throws {
        let rig = paneRig(agentsOn: false)
        rig.launcher.choiceList = [
            AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: false,
                                 unavailableReason: "Press to finish setting up", models: [], needsSetup: true),
            AgentPaneLauncher.installChoice(.copilot, "GitHub Copilot"),
        ]
        let settingsWasShown = AereAppController.shared.settingsController?.window?.isVisible ?? false
        let row = AgentsOnboardingRow.makeRow()
        row.toggle.isOn = true
        row.onboardingDidFinish(completed: true)
        XCTAssertEqual(AereAppController.shared.settingsController?.window?.isVisible ?? false, settingsWasShown,
                       "Settings doesn't open at the end: the tour's own agents step connected them")
        XCTAssertTrue(AereSettings.shared.agentsEnabled)
        await row.setUpTask?.value
        XCTAssertEqual(rig.launcher.setUps, [.claude], "Claude Code's missing part only; Copilot isn't installed unasked")
    }

    func testPaneSetsClaudeUpWithOnePressThenStartsTheChat() async throws {
        let rig = paneRig()
        rig.launcher.choiceList[0] = AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: false,
                                                          unavailableReason: "Press to finish setting up (one time, about a minute)",
                                                          models: [], needsSetup: true)
        rig.launcher.setUpDelay = 0.3
        let (controller, window) = try paneWindow()
        XCTAssertTrue(panePressShortcut(in: window))
        let pane = try paneView(controller)
        _ = await waitUntil(timeout: 3) { pane.chooserButtons.count == 2 }
        let claude = try XCTUnwrap(try paneFind("aere.agentPane.agent.claude", in: window) as? ScribbleNSButton)
        XCTAssertTrue(claude.isEnabled, "a setup choice can be pressed")
        XCTAssertEqual(claude.accessibilityValue() as? String, "needsSetup")
        await paneSnapshot(window, "agent-pane-setup")

        paneClick(claude, in: window)
        let working = await waitUntil(timeout: 2) { controller.agentPaneController.settingUp == .claude }
        XCTAssertTrue(working)
        let reason = try XCTUnwrap(driver.findView(identifier: "aere.agentPane.agentReason.claude", in: window) as? NSTextField)
        XCTAssertTrue(reason.stringValue.hasPrefix("Setting up Claude Code"), reason.stringValue)
        XCTAssertFalse(claude.isEnabled, "no second press while it runs")

        let ready = await waitUntil(timeout: 5) { controller.agentPaneController.chat?.phase == .ready }
        XCTAssertTrue(ready, "the chat starts right after setup")
        XCTAssertEqual(rig.launcher.setUps, [.claude])
        XCTAssertEqual(rig.launcher.clients.map(\.kind), [.claude])
    }

    func testPaneSetupFailureStaysUnderTheButtonAndCanBeRetried() async throws {
        let rig = paneRig()
        rig.launcher.choiceList[0] = AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: false,
                                                          unavailableReason: "Press to finish setting up", models: [], needsSetup: true)
        rig.launcher.setUpError = AgentAdapterInstaller.Failure.noNode
        let (controller, window) = try paneWindow()
        XCTAssertTrue(panePressShortcut(in: window))
        let pane = try paneView(controller)
        _ = await waitUntil(timeout: 3) { pane.chooserButtons.count == 2 }
        let claude = try XCTUnwrap(try paneFind("aere.agentPane.agent.claude", in: window) as? ScribbleNSButton)
        paneClick(claude, in: window)
        let reason = try XCTUnwrap(driver.findView(identifier: "aere.agentPane.agentReason.claude", in: window) as? NSTextField)
        let failed = await waitUntil(timeout: 5) { reason.stringValue.contains("Node.js 22") }
        XCTAssertTrue(failed, reason.stringValue)
        XCTAssertNil(controller.agentPaneController.chat, "no chat after a failed setup")
        XCTAssertTrue(claude.isEnabled, "the button can be pressed again")

        rig.launcher.setUpError = nil
        paneClick(claude, in: window)
        let ready = await waitUntil(timeout: 5) { controller.agentPaneController.chat?.phase == .ready }
        XCTAssertTrue(ready)
        XCTAssertEqual(rig.launcher.setUps, [.claude, .claude])
    }
}

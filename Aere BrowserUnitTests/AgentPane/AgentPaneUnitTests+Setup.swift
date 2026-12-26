@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (Agent pane setup, beta 19/20) The Claude choice, the adapter installer, Aere's own verified Node.js and the sign-in
/// commands, all in a private temp folder with fake archives. From `AgentPaneE2ETests+Setup`, whose pane presses stay in
/// the E2E tier.
extension AgentPaneUnitTests {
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

    /// A tarball shaped like nodejs.org's: `<top>/bin/node` (prints a version) and `<top>/bin/npm` (records how it was
    /// run, then "installs" `program` into `--prefix`'s node_modules/.bin). Returns its file URL and SHA-256.
    private func fakeNodeArchive(nodeVersion: String = "v26.15.0", program: String, exits: Int = 0) throws -> (URL, String) {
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
        printf '#!/bin/sh\\necho ok\\nexit \(exits)\\n' > "$prefix/node_modules/.bin/\(program)"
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
        XCTAssertTrue(args.contains("--before=2026-"), "what it is built on is no newer than the review: \(args)")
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

    /// Claude Code's adapter in the one folder it had until beta 51.
    private func earlyClaudeCopy(in root: URL) throws -> String {
        let bin = root.appendingPathComponent("node_modules/.bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let old = bin.appendingPathComponent("claude-agent-acp")
        try "#!/bin/sh\nexit 0\n".write(to: old, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: old.path)
        return old.path
    }

    /// (2026-12-25) A new Claude Code goes beside the one that is there, which a chat may be running, and counts once it has answered.
    func testClaudeCodeIsInstalledBesideTheCopyThatRuns() async throws {
        let root = try adapterRoot(), old = try earlyClaudeCopy(in: root)
        XCTAssertTrue(AgentAdapterInstaller.claudeCopies.isBehind)
        let (archive, hash) = try fakeNodeArchive(program: "claude-agent-acp")
        AgentNodeRuntime.sourceOverride = .init(url: archive, sha256: hash)
        addTeardownBlock { AgentNodeRuntime.sourceOverride = nil }
        let path = try await AgentAdapterInstaller.install(.claude, loginPath: "/nonexistent-folder")
        let place = root.appendingPathComponent("Claude Code/\(AgentAdapterCopies.version)", isDirectory: true)
        XCTAssertEqual(path, place.appendingPathComponent("node_modules/.bin/claude-agent-acp").path)
        XCTAssertEqual(AgentAdapterInstaller.installedClaudeAdapter(), path)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: old), "a chat may still run it")
        let args = try String(contentsOf: place.appendingPathComponent("npm-args.txt"), encoding: .utf8)
        for part in ["--ignore-scripts", "--before=\(AgentAdapterCopies.reviewed)", "@agentclientprotocol/claude-agent-acp@\(AgentAdapterCopies.version)"] {
            XCTAssertTrue(args.contains(part), args)
        }
        // Started by its new path, with Aere's Node.
        let launch = try AgentPaneLauncher.launch(plan: .init(kind: .claude, protocolKind: .acp, executable: URL(fileURLWithPath: path), arguments: [],
                                                              keyVariable: nil, loginPath: "/usr/bin:/bin"), credential: nil, workingDirectory: root)
        XCTAssertTrue(launch.environment["PATH"]?.hasPrefix(root.path + "/Node/") ?? false, launch.environment["PATH"] ?? "")
    }

    /// One that arrives broken never takes over, and leaves nothing behind.
    func testABrokenClaudeCodeLeavesTheOldOneInPlace() async throws {
        let root = try adapterRoot(), old = try earlyClaudeCopy(in: root)
        addTeardownBlock { AgentNodeRuntime.sourceOverride = nil }
        // Its program is missing, then it is there but doesn't start.
        for (program, exits) in [("something-else", 0), ("claude-agent-acp", 1)] {
            let (archive, hash) = try fakeNodeArchive(program: program, exits: exits)
            AgentNodeRuntime.sourceOverride = .init(url: archive, sha256: hash)
            try? FileManager.default.removeItem(at: root.appendingPathComponent("Node"))
            do {
                _ = try await AgentAdapterInstaller.install(.claude, loginPath: "/nonexistent-folder")
                XCTFail("\(program) can't be used")
            } catch let failure as AgentAdapterInstaller.Failure {
                XCTAssertFalse(failure.errorDescription?.contains("npm") ?? true, failure.errorDescription ?? "")
            }
            XCTAssertEqual(AgentAdapterInstaller.installedClaudeAdapter(), old)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Claude Code").path), [])
        }
    }

    /// Looking for the agents moves an older copy on, once an hour at most.
    func testAnOlderClaudeCopyMovesOnByItself() async throws {
        let root = try adapterRoot(), launcher = AgentPaneLauncher.shared
        let asked = Lines()
        AgentPaneServices.testSetUpOverride = { asked.add($0.rawValue) }
        AgentPaneLauncher.movesClaudeCodeInTests = true
        launcher.resetForTests()
        addTeardownBlock { MainActor.assumeIsolated {
            AgentPaneServices.testSetUpOverride = nil
            AgentPaneLauncher.movesClaudeCodeInTests = false
            launcher.resetForTests()
        } }
        _ = try earlyClaudeCopy(in: root)
        launcher.resetForTests()
        _ = await launcher.choices()
        let moves = await waitUntil { !asked.all.isEmpty }
        XCTAssertTrue(moves, "the older copy moves on")
        let gap = await waitUntil(timeout: 0.3) { launcher.plan(for: .claude) == nil }
        XCTAssertFalse(gap, "a chat can start all the while")
        _ = await launcher.choices()
        launcher.forgetDetection()
        _ = await launcher.choices()
        XCTAssertEqual(asked.all, ["claude"])
    }

    /// "Update" in the model menu: only for a program of the person's own that the chats run.
    func testOnlyAnOwnProgramIsOfferedForUpdate() {
        func has(_ kind: AgentPaneAgentKind, _ found: [String: String]) -> Bool { AgentPaneLauncher.hasOwnProgram(kind, detection(found)) }
        XCTAssertTrue(has(.claude, ["claude": "/x/claude"]))
        XCTAssertTrue(has(.codex, ["codex": "/x/codex"]))
        XCTAssertFalse(has(.claude, [:]), "Aere's copy moves on by itself")
        XCTAssertFalse(has(.claude, ["claude": "/x/claude", "claude-agent-acp": "/x/claude-agent-acp"]), "their own adapter doesn't run it")
        XCTAssertFalse(has(.codex, ["codex": "/x/codex", "codex-acp": "/x/codex-acp"]))
    }
}

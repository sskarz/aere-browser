@testable import Aere_Browser
import AereAgentKit
import Foundation
import os
import XCTest

/// (2026-12-13, OpenCode) Local models (Ollama, LM Studio) and the API keys saved in Settings had no agent to run them.
/// OpenCode is that agent: found on the login PATH or in its installer's folder, started as `opencode acp`, and when it's
/// missing one press downloads its checksum-pinned release into Aere's own folder. Saved keys and a non-default local
/// address reach it only in the variables OpenCode itself reads, and never override the person's own environment.
extension AgentPaneE2ETests {
    /// A private adapter folder for this test (never the real one), removed afterwards.
    private func openCodeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("aere-opencode-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        AgentAdapterInstaller.rootOverride = root
        addTeardownBlock {
            AgentAdapterInstaller.rootOverride = nil
            AgentOpenCodeRuntime.sourceOverride = nil
            try? FileManager.default.removeItem(at: root)
        }
        return root
    }

    /// A zip shaped like OpenCode's release: one file, `opencode`, stored WITHOUT the executable bit (Aere sets it).
    private func fakeOpenCodeArchive() throws -> (URL, String) {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("aere-fake-opencode-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: work) }
        let content = work.appendingPathComponent("content", isDirectory: true)
        try FileManager.default.createDirectory(at: content, withIntermediateDirectories: true)
        let program = content.appendingPathComponent("opencode")
        try "#!/bin/sh\necho 2.5.1\n".write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: program.path)
        let archive = work.appendingPathComponent("opencode-darwin.zip")
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        zip.arguments = ["-c", "-k", content.path, archive.path]
        try zip.run()
        zip.waitUntilExit()
        XCTAssertEqual(zip.terminationStatus, 0)
        return (archive, try XCTUnwrap(AgentNodeRuntime.sha256Hex(of: archive)))
    }

    private final class OpenCodeLines: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func add(_ line: String) { lock.withLock { items.append(line) } }
        var all: [String] { lock.withLock { items } }
    }

    /// OpenCode is one agent of the roster, in every list, with its own name, words and logo; it chats in the pane but
    /// isn't connected for browsing outside Aere.
    func testOpenCodeIsInEveryAgentList() {
        XCTAssertEqual(AgentPaneAgentKind.allCases, [.claude, .codex, .antigravity, .copilot, .opencode])
        XCTAssertEqual(AereAgent.allCases, [.claudeCode, .codex, .antigravity, .copilot, .opencode])
        XCTAssertEqual(AereAgent(kind: .opencode), .opencode)
        XCTAssertEqual(AereAgent.opencode.displayName, "OpenCode")
        XCTAssertEqual(AgentPaneLauncher.displayNames[.opencode], "OpenCode")
        XCTAssertEqual(AereAgent.opencode.words.first, "opencode")
        XCTAssertNotNil(AereAgent.opencode.browseLimitation)
        XCTAssertNil(AereAgent.opencode.connectTarget)
        XCTAssertEqual(AereAgent.opencode.logo, .opencode)
        XCTAssertEqual(AgentBrandLogo.forAgent("OpenCode"), .opencode)
        XCTAssertTrue(AgentDetector.programNames.contains("opencode"))
        XCTAssertEqual(ProjectSkill.relativeFolder(for: .opencode), ".config/opencode/skills/aere-projects",
                       "OpenCode's own global skills folder")
        XCTAssertEqual(try JSONDecoder().decode(AgentPaneAgentKind.self, from: Data(#""opencode""#.utf8)), .opencode)
        XCTAssertTrue(AgentDetector.Environment.current().alsoSearched.contains(NSHomeDirectory() + "/.opencode/bin"),
                      "OpenCode's installer folder is searched")
    }

    /// Found in ~/.opencode/bin (outside the login PATH): ready, started as `opencode acp` with no key and no other flag.
    /// Not found: one press installs it.
    func testPaneOffersOpenCodeAndStartsOpencodeAcp() async throws {
        _ = try openCodeRoot()
        let cli = try AgentFakeCLIs()
        addTeardownBlock { MainActor.assumeIsolated { cli.cleanup() } }
        let installerBin = cli.home.appendingPathComponent(".opencode/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: installerBin, withIntermediateDirectories: true)
        let opencode = try cli.install("opencode", version: "2.5.1", in: installerBin)
        var environment = cli.environment(shell: try cli.shell(path: "/usr/bin:/bin"))
        environment.checksVersions = false
        environment.alsoSearched = AgentOpenCodeRuntime.knownDirectories(home: cli.home.path)
        AgentSettingsHooks.detectorEnvironment = environment
        AgentPaneLauncher.shared.resetForTests()
        addTeardownBlock {
            MainActor.assumeIsolated {
                AgentSettingsHooks.detectorEnvironment = nil
                AgentPaneLauncher.shared.resetForTests()
            }
        }

        let choices = await AgentPaneLauncher.shared.choices()
        let choice = try XCTUnwrap(choices.first { $0.kind == .opencode })
        XCTAssertEqual(choice.displayName, "OpenCode")
        XCTAssertTrue(choice.isAvailable, choice.unavailableReason ?? "")

        let plan = try XCTUnwrap(AgentPaneLauncher.shared.plan(for: .opencode))
        XCTAssertEqual(plan.executable.path, opencode.path)
        XCTAssertEqual(plan.arguments, ["acp"], "only what starting ACP needs: no flags that change how OpenCode behaves")
        XCTAssertNil(plan.keyVariable)
        XCTAssertEqual(plan.protocolKind, .acp)
        // Its provider sign-in is OpenCode's own picker.
        let own = AgentDetection(programs: [AgentDetectedProgram(name: "opencode", path: opencode.path, version: nil, versionTimedOut: false)],
                                 loginPath: nil, shellProblem: nil)
        XCTAssertEqual(AgentAdapterInstaller.signInCommand(.opencode, detection: own), [opencode.path, "auth", "login"])

        environment.alsoSearched = []
        AgentSettingsHooks.detectorEnvironment = environment
        AgentPaneLauncher.shared.resetForTests()
        let again = await AgentPaneLauncher.shared.choices()
        let missing = try XCTUnwrap(again.first { $0.kind == .opencode })
        XCTAssertFalse(missing.isAvailable)
        XCTAssertTrue(missing.needsSetup)
        XCTAssertTrue(missing.setupInstallsAgent, "installing it always takes a press (onboarding never installs it)")
        XCTAssertNil(AgentPaneLauncher.shared.plan(for: .opencode))
    }

    /// One press downloads OpenCode's release (checked against the pinned hash) into Aere's own folder and makes it
    /// runnable: no npm, no Node.js, no ~/.opencode, no shell profile edits.
    func testOpenCodeInstallsItsVerifiedReleaseIntoAereFolder() async throws {
        let root = try openCodeRoot()
        let (archive, hash) = try fakeOpenCodeArchive()
        AgentOpenCodeRuntime.sourceOverride = .init(url: archive, sha256: hash)
        XCTAssertNil(AgentOpenCodeRuntime.installedProgram())
        XCTAssertNil(AgentAdapterInstaller.signInCommand(.opencode), "nothing to sign in with yet")

        let lines = OpenCodeLines()
        let path = try await AgentAdapterInstaller.install(.opencode, loginPath: "/nonexistent-folder", progress: { lines.add($0) })
        XCTAssertEqual(path, root.appendingPathComponent("OpenCode/opencode").path)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: path), "the executable bit is set after the check")
        XCTAssertNil(AgentNodeRuntime.installedBin(), "OpenCode doesn't need Node.js")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("node_modules").path), "no npm")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("OpenCode").path)
        XCTAssertEqual(leftovers, ["opencode"], "staging removed: \(leftovers)")
        XCTAssertTrue(lines.all.contains { $0.hasPrefix("Downloading OpenCode") }, "\(lines.all)")
        XCTAssertTrue(lines.all.contains { $0.hasPrefix("Checking the OpenCode download") }, "\(lines.all)")
        XCTAssertEqual(lines.all.last, "OpenCode is set up.")

        // The person's own copy wins; else Aere's.
        let none = AgentDetection(programs: [], loginPath: nil, shellProblem: nil)
        XCTAssertEqual(AgentOpenCodeRuntime.programPath(none), path)
        let own = AgentDetection(programs: [AgentDetectedProgram(name: "opencode", path: "/opt/homebrew/bin/opencode", version: nil, versionTimedOut: false)],
                                 loginPath: nil, shellProblem: nil)
        XCTAssertEqual(AgentOpenCodeRuntime.programPath(own), "/opt/homebrew/bin/opencode")
        XCTAssertEqual(AgentAdapterInstaller.signInCommand(.opencode), [path, "auth", "login"])

        let again = try await AgentAdapterInstaller.install(.opencode, loginPath: nil)
        XCTAssertEqual(again, path, "installing again replaces the copy in place")
    }

    /// The real source is OpenCode's own GitHub release, pinned per architecture to the ACP registry's version and hash.
    func testOpenCodeSourceIsThePinnedRelease() {
        AgentOpenCodeRuntime.sourceOverride = nil
        let source = AgentOpenCodeRuntime.source
        XCTAssertEqual(source.url.scheme, "https")
        XCTAssertEqual(source.url.host, "github.com")
        let file = AgentNodeRuntime.arch == "arm64" ? "opencode-darwin-arm64.zip" : "opencode-darwin-x64.zip"
        XCTAssertEqual(source.url.path, "/anomalyco/opencode/releases/download/v\(AgentOpenCodeRuntime.version)/\(file)")
        XCTAssertEqual(source.sha256.count, 64)
    }

    /// A download that doesn't match the pinned hash is deleted; nothing is unpacked or run.
    func testOpenCodeDownloadWithTheWrongHashIsRefused() async throws {
        let root = try openCodeRoot()
        let (archive, _) = try fakeOpenCodeArchive()
        AgentOpenCodeRuntime.sourceOverride = .init(url: archive, sha256: String(repeating: "0", count: 64))
        do {
            _ = try await AgentAdapterInstaller.install(.opencode, loginPath: nil)
            XCTFail("a wrong hash must stop the install")
        } catch let failure as AgentOpenCodeRuntime.Failure {
            XCTAssertEqual(failure, .checksumMismatch)
            XCTAssertTrue(failure.errorDescription?.contains("didn't match") ?? false)
        }
        XCTAssertNil(AgentOpenCodeRuntime.installedProgram())
        let left = (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("OpenCode").path)) ?? []
        XCTAssertTrue(left.isEmpty, "nothing left behind: \(left)")
    }

    /// Saved keys go in the variables OpenCode reads, only where the person's own environment has none; the local model
    /// is handed over only when OpenCode wouldn't find it on its usual address.
    func testOpenCodeEnvironmentAddsOnlyWhatsMissing() throws {
        let keys: [AgentProvider: String] = [.anthropic: "sk-ant-saved", .openai: "sk-saved", .openrouter: "sk-or-saved"]
        let added = AgentOpenCodeEnvironment.additions(inherited: ["OPENAI_API_KEY": "sk-own", "PATH": "/usr/bin"], keys: keys,
                                                       localModel: nil)
        XCTAssertEqual(added, ["ANTHROPIC_API_KEY": "sk-ant-saved", "OPENROUTER_API_KEY": "sk-or-saved"],
                       "the person's own OPENAI_API_KEY wins; nothing else is added")
        XCTAssertEqual(AgentOpenCodeEnvironment.missingKeyProviders(inherited: ["GEMINI_API_KEY": "own", "ANTHROPIC_API_KEY": " "]),
                       [.anthropic, .openai, .openrouter], "a blank variable counts as unset")
        XCTAssertEqual(AgentOpenCodeEnvironment.missingKeyProviders(inherited: ["GOOGLE_GENERATIVE_AI_API_KEY": "own"]),
                       [.anthropic, .openai, .openrouter], "any of the names OpenCode reads for Gemini counts")
        XCTAssertEqual(AgentOpenCodeEnvironment.additions(inherited: ["GOOGLE_API_KEY": "own"], keys: [.gemini: "saved"], localModel: nil), [:])

        // Ollama and LM Studio on their usual addresses: OpenCode finds them, so nothing is added.
        for raw in ["http://127.0.0.1:11434", "http://localhost:11434/v1", "http://127.0.0.1:1234"] {
            let url = try XCTUnwrap(AgentAccountCatalog.normalizedLocalURL(raw))
            XCTAssertEqual(AgentOpenCodeEnvironment.additions(inherited: [:], keys: [:], localModel: url), [:], raw)
        }
        // Another address: that provider's base URL, in OpenCode's inline config only.
        let lan = try XCTUnwrap(AgentAccountCatalog.normalizedLocalURL("http://192.168.1.20:11434"))
        let config = try XCTUnwrap(AgentOpenCodeEnvironment.additions(inherited: [:], keys: [:], localModel: lan)["OPENCODE_CONFIG_CONTENT"])
        XCTAssertEqual(config, #"{"providers":{"ollama":{"settings":{"baseURL":"http://192.168.1.20:11434/v1"}}}}"#)
        let studio = try XCTUnwrap(AgentAccountCatalog.normalizedLocalURL("http://studio.local:1234/v1"))
        XCTAssertEqual(AgentOpenCodeEnvironment.additions(inherited: [:], keys: [:], localModel: studio)["OPENCODE_CONFIG_CONTENT"],
                       #"{"providers":{"lmstudio":{"settings":{"baseURL":"http://studio.local:1234/v1"}}}}"#)
        // The person's own inline config, or their own config file named in OPENCODE_CONFIG, is left alone.
        XCTAssertEqual(AgentOpenCodeEnvironment.additions(inherited: ["OPENCODE_CONFIG_CONTENT": "{}"], keys: [:], localModel: lan), [:])
        XCTAssertEqual(AgentOpenCodeEnvironment.additions(inherited: ["OPENCODE_CONFIG": "/x.json"], keys: [:], localModel: lan), [:])
        XCTAssertEqual(AgentAccountCatalog.keyAccounts(for: .openrouter), ["default", "key"])
        XCTAssertEqual(AgentAccountCatalog.keyAccounts(for: .anthropic), ["default"])
    }

    /// A chat reads the front profile's saved keys and local model from the store (only the keys it needs), and the
    /// launch carries them while keeping the person's own variables.
    func testOpenCodeChatGetsTheSavedKeysAndLocalModel() async throws {
        let store = InMemoryAgentCredentialStore()
        AgentCredentials.shared.resetForTests(store: store)
        let profile = UUID()
        AgentCredentials.shared.targetOverride = .init(id: profile, name: "Test")
        addTeardownBlock { MainActor.assumeIsolated { AgentCredentials.shared.resetForTests() } }
        _ = await store.save(AgentCredential(secret: "sk-ant-saved-0000000000"), provider: .anthropic, account: "default", profileID: profile)
        _ = await store.save(AgentCredential(secret: "sk-saved-00000000000000"), provider: .openai, account: "default", profileID: profile)
        _ = await store.save(AgentCredential(secret: "sk-or-typed-0000000000"), provider: .openrouter, account: "key", profileID: profile)
        _ = await store.save(AgentCredential(secret: "", metadata: ["baseURL": "http://10.0.0.5:11434"]), provider: .localModel,
                             account: "default", profileID: profile)

        let inherited = ["OPENAI_API_KEY": "sk-own", "HOME": "/h"]
        let before = store.secretReads.withLock { $0 }
        let added = await AgentPaneLauncher.openCodeAdditions(inherited: inherited, profileID: profile)
        XCTAssertEqual(added["ANTHROPIC_API_KEY"], "sk-ant-saved-0000000000")
        XCTAssertNil(added["OPENAI_API_KEY"], "the person's own key wins")
        XCTAssertEqual(added["OPENROUTER_API_KEY"], "sk-or-typed-0000000000", "a pasted OpenRouter key counts too")
        XCTAssertNil(added["GEMINI_API_KEY"])
        XCTAssertEqual(added["OPENCODE_CONFIG_CONTENT"], #"{"providers":{"ollama":{"settings":{"baseURL":"http://10.0.0.5:11434/v1"}}}}"#)
        XCTAssertEqual(store.secretReads.withLock { $0 } - before, 2, "only the keys it adds are read (each read asks to confirm)")

        let plan = AgentPaneLauncher.Plan(kind: .opencode, protocolKind: .acp, executable: URL(fileURLWithPath: "/bin/echo"),
                                          arguments: ["acp"], keyVariable: nil, loginPath: nil,
                                          environment: inherited.merging(added) { own, _ in own })
        let launch = try AgentPaneLauncher.launch(plan: plan, credential: nil, workingDirectory: URL(fileURLWithPath: NSTemporaryDirectory()))
        XCTAssertEqual(launch.environment["OPENAI_API_KEY"], "sk-own")
        XCTAssertEqual(launch.environment["ANTHROPIC_API_KEY"], "sk-ant-saved-0000000000")
        XCTAssertEqual(launch.arguments, ["acp"], "a key is never an argument")

        // An expired OpenRouter Connect key is skipped (no read) for the pasted one.
        _ = await store.save(AgentCredential(secret: "sk-or-expired-000000", expiresAt: Date(timeIntervalSinceNow: -60)),
                             provider: .openrouter, account: "default", profileID: profile)
        let later = await AgentPaneLauncher.openCodeAdditions(inherited: inherited, profileID: profile)
        XCTAssertEqual(later["OPENROUTER_API_KEY"], "sk-or-typed-0000000000")
    }

    /// (Nightly security review, SEC-A1) A chat gets the saved keys of its own profile, never the front window's; with no
    /// profile it gets none.
    func testOpenCodeKeysComeFromTheChatsProfileNotTheFrontWindow() async throws {
        let store = InMemoryAgentCredentialStore()
        AgentCredentials.shared.resetForTests(store: store)
        let front = UUID()
        let chatProfile = UUID()
        AgentCredentials.shared.targetOverride = .init(id: front, name: "Work")
        addTeardownBlock { MainActor.assumeIsolated { AgentCredentials.shared.resetForTests() } }
        _ = await store.save(AgentCredential(secret: "sk-ant-work-00000000000"), provider: .anthropic, account: "default", profileID: front)
        _ = await store.save(AgentCredential(secret: "sk-ant-home-00000000000"), provider: .anthropic, account: "default", profileID: chatProfile)

        let added = await AgentPaneLauncher.openCodeAdditions(inherited: [:], profileID: chatProfile)
        XCTAssertEqual(added["ANTHROPIC_API_KEY"], "sk-ant-home-00000000000", "the chat's own profile")
        let none = await AgentPaneLauncher.openCodeAdditions(inherited: [:], profileID: nil)
        XCTAssertEqual(none, [:], "no profile: no keys, not the front window's")
    }

    /// (SEC-A1) The pane hands the chat's own profile to the launcher.
    func testPaneChatPassesItsProfileToTheLauncher() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let used = try XCTUnwrap(rig.launcher.profiles.last)
        XCTAssertNotNil(used)
        XCTAssertEqual(used, controller.currentSpace.profileID)
        XCTAssertEqual(controller.agentPaneController.chat?.profileID, used)
    }

    /// Cancelling the Keychain confirmation once stops every other read for that chat (one prompt, not one per key).
    func testOpenCodeStopsReadingKeysWhenTheConfirmationIsCancelled() async throws {
        nonisolated final class Refusing: AgentSecretAuthorizer, @unchecked Sendable {
            let asked = OSAllocatedUnfairLock<Int>(initialState: 0)
            func authorize(reason: String) async -> Bool { asked.withLock { $0 += 1 }; return false }
        }
        let refusing = Refusing()
        let store = InMemoryAgentCredentialStore(authorizer: refusing)
        AgentCredentials.shared.resetForTests(store: store)
        let profile = UUID()
        AgentCredentials.shared.targetOverride = .init(id: profile, name: "Test")
        addTeardownBlock { MainActor.assumeIsolated { AgentCredentials.shared.resetForTests() } }
        _ = await store.save(AgentCredential(secret: "sk-ant-saved-0000000000"), provider: .anthropic, account: "default", profileID: profile)
        _ = await store.save(AgentCredential(secret: "sk-saved-00000000000000"), provider: .openai, account: "default", profileID: profile)
        let added = await AgentPaneLauncher.openCodeAdditions(inherited: [:], profileID: profile)
        XCTAssertEqual(added, [:])
        XCTAssertEqual(refusing.asked.withLock { $0 }, 1, "asked once, not once per key")
    }
}

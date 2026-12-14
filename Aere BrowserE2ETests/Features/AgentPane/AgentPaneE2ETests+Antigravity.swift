@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (Antigravity, beta 21) Gemini CLI is deprecated; Google's Antigravity CLI (`agy`) takes its place in the Agent pane and
/// Settings. Aere said Antigravity "isn't on this Mac" for someone who had it: it only ever looked for `gemini`, and only
/// on the login shell's PATH. Now `agy` is looked for on that PATH and in the folders installers use (`~/.local/bin`,
/// Homebrew's bin), starts as `agy acp`, and when it's missing one press downloads Google's checksum-pinned build into
/// Aere's own folder.
extension AgentPaneE2ETests {
    /// A private adapter folder for this test (never the real one), removed afterwards.
    private func antigravityRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("aere-agy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        AgentAdapterInstaller.rootOverride = root
        addTeardownBlock {
            AgentAdapterInstaller.rootOverride = nil
            AgentAntigravityRuntime.sourceOverride = nil
            try? FileManager.default.removeItem(at: root)
        }
        return root
    }

    /// A tarball shaped like Google's: one executable file, `antigravity`. Returns its file URL and SHA-256.
    private func fakeAntigravityArchive() throws -> (URL, String) {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("aere-fake-agy-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: work) }
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let program = work.appendingPathComponent("antigravity")
        try "#!/bin/sh\necho antigravity 1.5.29\n".write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        let archive = work.appendingPathComponent("cli.tar.gz")
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-czf", archive.path, "-C", work.path, "antigravity"]
        try tar.run()
        tar.waitUntilExit()
        XCTAssertEqual(tar.terminationStatus, 0)
        return (archive, try XCTUnwrap(AgentNodeRuntime.sha256Hex(of: archive)))
    }

    private final class AgyLines: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func add(_ line: String) { lock.withLock { items.append(line) } }
        var all: [String] { lock.withLock { items } }
    }

    /// The bug: `agy` in ~/.local/bin, which the login shell's PATH doesn't list, was never found. It is now, after the
    /// login PATH (which still wins), and each folder is searched once.
    func testAntigravityIsFoundInItsInstallerFolderOutsideTheLoginPath() async throws {
        let cli = try AgentFakeCLIs()
        addTeardownBlock { MainActor.assumeIsolated { cli.cleanup() } }
        let localBin = cli.home.appendingPathComponent(".local/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: localBin, withIntermediateDirectories: true)
        try cli.install("agy", version: "1.5.29", in: localBin)
        try cli.install("codex")
        let shell = try cli.shell(path: cli.bin.path + ":/usr/bin:/bin")

        var before = cli.environment(shell: shell)
        before.checksVersions = false
        let old = await AgentDetector.detect(before)
        XCTAssertEqual(old.program("codex")?.path, cli.bin.appendingPathComponent("codex").path)
        XCTAssertFalse(old.program("agy")?.isFound ?? true, "without the installer folders it's missed (the bug)")

        var environment = before
        environment.alsoSearched = AgentAntigravityRuntime.knownDirectories(home: cli.home.path)
        let found = await AgentDetector.detect(environment)
        XCTAssertEqual(found.program("agy")?.path, localBin.appendingPathComponent("agy").path)
        XCTAssertEqual(found.loginPath, cli.bin.path + ":/usr/bin:/bin", "the login PATH is reported as it is")
        XCTAssertFalse(AgentDetector.programNames.contains("gemini"), "Gemini CLI is gone")

        // The login PATH comes first; a folder it already lists isn't added twice.
        let path = AgentDetector.searchPath(loginPath: "/a:/b", AgentDetector.Environment(
            shell: nil, home: "/h", fallbackDirectories: ["/f"], alsoSearched: ["/b", "/c"]))
        XCTAssertEqual(path, "/a:/b:/c")
        let fallback = AgentDetector.searchPath(loginPath: nil, AgentDetector.Environment(
            shell: nil, home: "/h", fallbackDirectories: ["/f"], alsoSearched: ["/c"]))
        XCTAssertEqual(fallback, "/f:/c")
        // The real environment searches Google's installer folder and Homebrew's.
        let current = AgentDetector.Environment.current()
        XCTAssertTrue(current.alsoSearched.contains(NSHomeDirectory() + "/.local/bin"), "\(current.alsoSearched)")
        XCTAssertTrue(current.alsoSearched.contains("/opt/homebrew/bin"), "\(current.alsoSearched)")
    }

    /// The pane offers Antigravity (never Gemini CLI), ready when `agy` is found, and starts it as `agy acp` with no key.
    func testPaneOffersAntigravityAndStartsAgyAcp() async throws {
        _ = try antigravityRoot()
        let cli = try AgentFakeCLIs()
        addTeardownBlock { MainActor.assumeIsolated { cli.cleanup() } }
        let localBin = cli.home.appendingPathComponent(".local/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: localBin, withIntermediateDirectories: true)
        let agy = try cli.install("agy", in: localBin)
        var environment = cli.environment(shell: try cli.shell(path: "/usr/bin:/bin"))
        environment.checksVersions = false
        environment.alsoSearched = [localBin.path]
        AgentSettingsHooks.detectorEnvironment = environment
        AgentPaneLauncher.shared.resetForTests()
        addTeardownBlock {
            MainActor.assumeIsolated {
                AgentSettingsHooks.detectorEnvironment = nil
                AgentPaneLauncher.shared.resetForTests()
            }
        }

        XCTAssertEqual(AgentPaneAgentKind.allCases, [.claude, .codex, .antigravity, .copilot, .opencode])
        XCTAssertEqual(AgentPaneLauncher.displayNames[.antigravity], "Antigravity")
        XCTAssertEqual(AgentsPaneSection.name(of: .antigravity), "Antigravity")
        let choices = await AgentPaneLauncher.shared.choices()
        let choice = try XCTUnwrap(choices.first { $0.kind == .antigravity })
        XCTAssertEqual(choice.displayName, "Antigravity")
        XCTAssertTrue(choice.isAvailable, choice.unavailableReason ?? "")
        XCTAssertFalse(choices.contains { $0.displayName.contains("Gemini") })

        let plan = try XCTUnwrap(AgentPaneLauncher.shared.plan(for: .antigravity))
        XCTAssertEqual(plan.executable.path, agy.path)
        XCTAssertEqual(plan.arguments, ["acp"], "only what starting ACP needs: no flags that change how Antigravity behaves")
        XCTAssertNil(plan.keyVariable, "Antigravity signs in with Google itself: no key")
        XCTAssertEqual(plan.protocolKind, .acp)
        // Signing in is `agy login`, for the person's own copy too (they may never have signed in).
        XCTAssertEqual(AgentAdapterInstaller.signInCommand(.antigravity, detection: AgentDetection(
            programs: [AgentDetectedProgram(name: "agy", path: agy.path, version: nil, versionTimedOut: false)],
            loginPath: nil, shellProblem: nil)), [agy.path, "login"])

        // Not found anywhere: one press installs it.
        environment.alsoSearched = []
        AgentSettingsHooks.detectorEnvironment = environment
        AgentPaneLauncher.shared.resetForTests()
        let again = await AgentPaneLauncher.shared.choices()
        let missing = try XCTUnwrap(again.first { $0.kind == .antigravity })
        XCTAssertFalse(missing.isAvailable)
        XCTAssertTrue(missing.needsSetup)
        XCTAssertTrue(missing.setupInstallsAgent)
    }

    /// One press downloads Google's build (checked against the pinned hash) into Aere's own folder: no npm, no Node.js,
    /// no ~/.local/bin, no shell profile edits. Then the launcher finds that copy.
    func testAntigravityInstallsGooglesVerifiedBuildIntoAereFolder() async throws {
        let root = try antigravityRoot()
        let (archive, hash) = try fakeAntigravityArchive()
        AgentAntigravityRuntime.sourceOverride = .init(url: archive, sha256: hash)
        XCTAssertNil(AgentAntigravityRuntime.installedProgram())
        XCTAssertNil(AgentAdapterInstaller.signInCommand(.antigravity), "nothing to sign in to yet")

        let lines = AgyLines()
        let path = try await AgentAdapterInstaller.install(.antigravity, loginPath: "/nonexistent-folder", progress: { lines.add($0) })
        XCTAssertEqual(path, root.appendingPathComponent("Antigravity/antigravity").path)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: path))
        XCTAssertNil(AgentNodeRuntime.installedBin(), "Antigravity doesn't need Node.js")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("node_modules").path), "no npm")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Antigravity").path)
        XCTAssertEqual(leftovers, ["antigravity"], "staging removed: \(leftovers)")
        XCTAssertTrue(lines.all.contains { $0.hasPrefix("Downloading Antigravity") }, "\(lines.all)")
        XCTAssertTrue(lines.all.contains { $0.hasPrefix("Checking the Antigravity download") }, "\(lines.all)")
        XCTAssertEqual(lines.all.last, "Antigravity is set up.")

        // The person's own `agy` wins; else Aere's copy, which signs in with `login`.
        let none = AgentDetection(programs: [], loginPath: nil, shellProblem: nil)
        XCTAssertEqual(AgentAntigravityRuntime.programPath(none), path)
        let own = AgentDetection(programs: [AgentDetectedProgram(name: "agy", path: "/opt/homebrew/bin/agy", version: nil, versionTimedOut: false)],
                                 loginPath: nil, shellProblem: nil)
        XCTAssertEqual(AgentAntigravityRuntime.programPath(own), "/opt/homebrew/bin/agy")
        XCTAssertEqual(AgentAdapterInstaller.signInCommand(.antigravity), [path, "login"])

        // Installing again replaces the copy in place (one file, same path).
        let again = try await AgentAdapterInstaller.install(.antigravity, loginPath: nil)
        XCTAssertEqual(again, path)
    }

    /// The real source is Google's bucket, pinned per architecture to the ACP registry's build and hash.
    func testAntigravitySourceIsGooglesPinnedBuild() {
        AgentAntigravityRuntime.sourceOverride = nil
        let source = AgentAntigravityRuntime.source
        XCTAssertEqual(source.url.host, "storage.googleapis.com")
        XCTAssertTrue(source.url.path.hasPrefix("/antigravity-public/antigravity-cli/\(AgentAntigravityRuntime.version)-"), source.url.path)
        XCTAssertTrue(source.url.path.contains(AgentNodeRuntime.arch == "arm64" ? "darwin-arm" : "darwin-x64"), source.url.path)
        XCTAssertEqual(source.sha256.count, 64)
        XCTAssertEqual(source.url.scheme, "https")
    }

    /// A download that doesn't match the pinned hash is deleted; nothing is unpacked or run.
    func testAntigravityDownloadWithTheWrongHashIsRefused() async throws {
        let root = try antigravityRoot()
        let (archive, _) = try fakeAntigravityArchive()
        AgentAntigravityRuntime.sourceOverride = .init(url: archive, sha256: String(repeating: "0", count: 64))
        do {
            _ = try await AgentAdapterInstaller.install(.antigravity, loginPath: nil)
            XCTFail("a wrong hash must stop the install")
        } catch let failure as AgentAntigravityRuntime.Failure {
            XCTAssertEqual(failure, .checksumMismatch)
            XCTAssertTrue(failure.errorDescription?.contains("didn't match") ?? false)
        }
        XCTAssertNil(AgentAntigravityRuntime.installedProgram())
        let left = (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Antigravity").path)) ?? []
        XCTAssertTrue(left.isEmpty, "nothing left behind: \(left)")
    }

    /// A stored "gemini" (the old row) reads as Antigravity; Settings no longer lists Gemini CLI, and Antigravity takes
    /// Aere's skill in ~/.gemini/skills, the folder both its app and its CLI read.
    func testGeminiBecomesAntigravityEverywhere() throws {
        XCTAssertEqual(try JSONDecoder().decode([AgentPaneAgentKind].self, from: Data(#"["gemini","antigravity","codex"]"#.utf8)),
                       [.antigravity, .antigravity, .codex])
        XCTAssertThrowsError(try JSONDecoder().decode(AgentPaneAgentKind.self, from: Data(#""nope""#.utf8)))
        XCTAssertEqual(String(decoding: try JSONEncoder().encode(AgentPaneAgentKind.antigravity), as: UTF8.self), #""antigravity""#)
        XCTAssertEqual(AgentConnectTarget.allCases, [.claudeCode, .codex, .antigravity])
        // (Agents redesign PR 1) Cursor is gone: an old "cursor" value is refused (it is never decoded from storage).
        XCTAssertNil(AgentConnectTarget(rawValue: "cursor"))
        XCTAssertEqual(try JSONDecoder().decode(AgentConnectTarget.self, from: Data(#""geminiCLI""#.utf8)), .geminiCLI,
                       "old records still read")
    }
}

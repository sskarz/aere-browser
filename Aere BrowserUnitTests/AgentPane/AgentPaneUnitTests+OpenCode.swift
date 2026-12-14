@testable import Aere_Browser
import AereAgentKit
import Foundation
import os
import XCTest

/// (2026-12-13, OpenCode) The roster entry, the checksum-pinned install into a private folder, and the variables OpenCode
/// gets. From `AgentPaneE2ETests+OpenCode`, whose pane and saved-key tests stay in the E2E tier.
extension AgentPaneUnitTests {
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
}

import AereAgentKit
@testable import Aere_Browser
import Foundation
import XCTest

/// Per-test state of the credentials stream (an extension can't hold stored properties); cleared in
/// `resetCredentialsStreamHooks()`.
@MainActor
enum CredentialsTestState {
    static var fixture: AgentOAuthFixture?
    static var tempDirectories: [URL] = []

    static func makeTempDirectory() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("aere-agent-cred-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        tempDirectories.append(url)
        return url
    }
}

/// A confirmation that answers as told and counts the questions.
final class CountingAuthorizer: AgentSecretAuthorizer, @unchecked Sendable {
    private let lock = NSLock()
    private var allowed = true
    private var asked = 0
    var allows: Bool {
        get { lock.withLock { allowed } }
        set { lock.withLock { allowed = newValue } }
    }
    var askedCount: Int { lock.withLock { asked } }
    func authorize(reason: String) async -> Bool {
        lock.withLock { asked += 1; return allowed }
    }
}

/// (M18 Phase 4, credentials stream) AgentCredentialStore round trip, OAuth against a fixture authorization server,
/// refresh serialization, credential passing (env scrubbing), the Accounts section.
extension AgentSettingsE2ETests {
    func resetCredentialsStreamHooks() {
        AgentCredentials.shared.resetForTests()
        AgentAccountsSectionView.armSeconds = 4
        CredentialsTestState.fixture = nil
        for directory in CredentialsTestState.tempDirectories { try? FileManager.default.removeItem(at: directory) }
        CredentialsTestState.tempDirectories = []
    }

    // MARK: - Store

    /// Round trip, atomic replace, no secret in a listing, confirmation gate, removeAll per profile, key shape checks, and
    /// the Keychain store refusing to run under tests.
    func testCredentialStoreRoundTripAndRemoveAll() async throws {
        let authorizer = CountingAuthorizer()
        let store = InMemoryAgentCredentialStore(authorizer: authorizer)
        let p1 = UUID(), p2 = UUID()
        let expiry = Date().addingTimeInterval(3600)

        try await scenario("save and read back") {
            let chat = AgentCredential(secret: "access-secret-1", refreshToken: "refresh-secret-1", expiresAt: expiry,
                                       scopes: ["openid", "offline_access"], metadata: ["email": "a@example.test"])
            let saved = await store.save(chat, provider: .chatgpt, account: "default", profileID: p1)
            XCTAssertTrue(saved)
            _ = await store.save(AgentCredential(secret: "sk-ant-secret-key-1234", metadata: ["hint": "1234"]),
                                 provider: .anthropic, account: "default", profileID: p1)
            _ = await store.save(AgentCredential(secret: "sk-or-other-profile-9876"), provider: .openrouter, account: "default", profileID: p2)
            let read = await store.credential(provider: .chatgpt, account: "default", profileID: p1)
            XCTAssertEqual(read, chat)
            let wrongProfile = await store.credential(provider: .chatgpt, account: "default", profileID: p2)
            XCTAssertNil(wrongProfile, "a profile never sees another profile's credential")
        }

        try await scenario("replace is one step and the old value is gone") {
            let rotated = AgentCredential(secret: "access-secret-2", refreshToken: "refresh-secret-2", expiresAt: expiry,
                                          scopes: ["openid"], metadata: [:])
            _ = await store.save(rotated, provider: .chatgpt, account: "default", profileID: p1)
            let read = await store.credential(provider: .chatgpt, account: "default", profileID: p1)
            XCTAssertEqual(read?.refreshToken, "refresh-secret-2")
            let list = await store.accounts(profileID: p1)
            XCTAssertEqual(list.count, 2, "replacing does not add a second item")
        }

        try await scenario("a listing holds metadata only and never asks for confirmation") {
            let asked = authorizer.askedCount
            let list = await store.accounts(profileID: p1)
            XCTAssertEqual(authorizer.askedCount, asked)
            let json = String(decoding: try JSONEncoder().encode(list), as: UTF8.self)
            for secret in ["access-secret", "refresh-secret", "sk-ant-secret-key-1234"] {
                XCTAssertFalse(json.contains(secret), "\(secret) must not be in a listing")
            }
            XCTAssertTrue(list.contains { $0.provider == .chatgpt && $0.hasRefreshToken })
            XCTAssertFalse("\(AgentCredential(secret: "access-secret-9"))".contains("access-secret-9"), "a credential prints redacted")
        }

        try await scenario("reading a secret goes through the confirmation") {
            authorizer.allows = false
            let before = authorizer.askedCount
            let denied = await store.credential(provider: .anthropic, account: "default", profileID: p1)
            XCTAssertNil(denied)
            XCTAssertEqual(authorizer.askedCount, before + 1)
            authorizer.allows = true
            let allowed = await store.credential(provider: .anthropic, account: "default", profileID: p1)
            XCTAssertEqual(allowed?.secret, "sk-ant-secret-key-1234")
        }

        try await scenario("remove, then removeAll(profile) leaves other profiles alone") {
            let removed = await store.remove(provider: .anthropic, account: "default", profileID: p1)
            XCTAssertTrue(removed)
            let again = await store.remove(provider: .anthropic, account: "default", profileID: p1)
            XCTAssertFalse(again)
            await store.removeAll(profileID: p1)
            let first = await store.accounts(profileID: p1)
            let second = await store.accounts(profileID: p2)
            XCTAssertTrue(first.isEmpty)
            XCTAssertEqual(second.count, 1)
        }

        try await scenario("AgentCredentials forgets a deleted profile's accounts") {
            AgentCredentials.shared.resetForTests()
            let profile = UUID()
            let shared = AgentCredentials.shared.store
            _ = await shared.save(AgentCredential(secret: "sk-test-1234567890abcd"), provider: .openai, account: "default", profileID: profile)
            AgentCredentials.shared.profileWasDeleted(profile)
            var remaining = -1
            for _ in 0..<100 {
                remaining = await shared.accounts(profileID: profile).count
                if remaining == 0 { break }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            XCTAssertEqual(remaining, 0)
        }

        try await scenario("the Keychain store refuses to run under the test host") {
            XCTAssertFalse(KeychainAgentCredentialStore.isAllowed)
            let keychain = KeychainAgentCredentialStore(servicePrefix: "com.sanskarthapa.never-used.", authorizer: nil)
            let saved = await keychain.save(AgentCredential(secret: "must-not-be-stored"), provider: .openai, account: "default", profileID: p1)
            XCTAssertFalse(saved)
            let read = await keychain.credential(provider: .openai, account: "default", profileID: p1)
            XCTAssertNil(read)
            let list = await keychain.accounts(profileID: p1)
            XCTAssertTrue(list.isEmpty)
            XCTAssertFalse(AgentCredentials.isRealApp)
            XCTAssertTrue((AgentCredentials.shared.store as? TombstoningAgentCredentialStore)?.base is InMemoryAgentCredentialStore)
        }

        try await scenario("key shape checks and local addresses") {
            XCTAssertNotNil(AgentAccountCatalog.problem(withKey: "", for: .openai))
            XCTAssertNotNil(AgentAccountCatalog.problem(withKey: "sk-short", for: .openai))
            XCTAssertNotNil(AgentAccountCatalog.problem(withKey: "sk-has a space-0123456789", for: .openai))
            XCTAssertNotNil(AgentAccountCatalog.problem(withKey: "not-an-anthropic-key-0123456789", for: .anthropic))
            XCTAssertNotNil(AgentAccountCatalog.problem(withKey: "sk-ant-0123456789\u{00e9}abcdef", for: .anthropic))
            XCTAssertNil(AgentAccountCatalog.problem(withKey: "  sk-ant-0123456789abcdef \n", for: .anthropic))
            XCTAssertNil(AgentAccountCatalog.problem(withKey: "AIzaFakeGeminiKey0123456789", for: .gemini))
            XCTAssertEqual(AgentAccountCatalog.masked(hint: AgentAccountCatalog.hint(forKey: "sk-ant-0123456789abcdef")), "••••cdef")
            XCTAssertEqual(AgentAccountCatalog.normalizedLocalURL(" http://127.0.0.1:11434/ ")?.absoluteString, "http://127.0.0.1:11434")
            XCTAssertEqual(AgentAccountCatalog.normalizedLocalURL("https://models.lan/v1/")?.absoluteString, "https://models.lan/v1")
            for bad in ["", "ftp://x", "file:///etc/passwd", "http://", "http://user:pw@host", "http://h/x?token=1", "javascript:alert(1)", "localhost:11434"] {
                XCTAssertNil(AgentAccountCatalog.normalizedLocalURL(bad), bad)
            }
        }
    }

    // MARK: - Credential passing

    private struct ChildReport {
        var argv = ""
        var envNames: Set<String> = []
        var envValue = ""
        var stdin = ""
    }

    private func runFakeCLI(plan: AgentLaunchPlan, output: URL) async throws -> ChildReport {
        let (process, pipe) = AgentCredentialLaunch.makeProcess(plan)
        try process.run()
        AgentCredentialLaunch.deliverStandardInput(plan, to: pipe)
        nonisolated(unsafe) let child = process
        await Task.detached { child.waitUntilExit() }.value
        let text = try String(contentsOf: output, encoding: .utf8)
        var report = ChildReport()
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("ARGV:") { report.argv = String(line.dropFirst(5)) }
            else if line.hasPrefix("ENVNAME:") { report.envNames.insert(String(line.dropFirst(8))) }
            else if line.hasPrefix("ENVVAL:") { report.envValue = String(line.dropFirst(7)) }
            else if line.hasPrefix("STDIN:") { report.stdin = String(line.dropFirst(6)) }
        }
        return report
    }

    /// A real child process: the key arrives the chosen way only, never in argv, never as a file, and the user's own
    /// API-key variables are not inherited when Aere delivers a credential.
    func testCredentialPassingScrubsEnvironmentAndKeepsSecretOutOfArguments() async throws {
        let directory = try CredentialsTestState.makeTempDirectory()
        let script = directory.appendingPathComponent("fake-agent-cli.sh")
        let output = directory.appendingPathComponent("report.txt")
        let body = """
        #!/bin/sh
        out="$1"
        {
          echo "ARGV:$*"
          env | cut -d= -f1 | sort | sed 's/^/ENVNAME:/'
          printf 'ENVVAL:%s\\n' "$OPENAI_API_KEY"
          IFS= read -r line
          printf 'STDIN:%s\\n' "$line"
        } > "$out"
        """
        try body.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let secret = "sk-aere-delivered-0123456789"
        let inherited = ["PATH": "/usr/bin:/bin", "HOME": directory.path, "KEEP_ME": "yes",
                         "ANTHROPIC_API_KEY": "user-own-anthropic", "OPENAI_API_KEY": "user-own-openai",
                         "GEMINI_API_KEY": "user-own-gemini", "MY_TOOL_API_KEY": "user-own-tool", "ACCESS_TOKEN": "user-own-token"]
        let arguments = [output.path, "--model", "fast"]
        let expectedFiles = Set(["fake-agent-cli.sh", "report.txt"])

        try await scenario("environment variable on the direct child only") {
            let plan = try AgentCredentialLaunch.plan(executable: script, arguments: arguments, inheritedEnvironment: inherited,
                                                      credential: secret, delivery: .environment("OPENAI_API_KEY"))
            XCTAssertEqual(plan.arguments, arguments)
            XCTAssertNil(plan.standardInput)
            let report = try await runFakeCLI(plan: plan, output: output)
            XCTAssertEqual(report.envValue, secret)
            XCTAssertTrue(report.stdin.isEmpty, "a child never reads the host's stdin")
            XCTAssertFalse(report.argv.contains(secret))
            for gone in ["ANTHROPIC_API_KEY", "GEMINI_API_KEY", "MY_TOOL_API_KEY", "ACCESS_TOKEN"] {
                XCTAssertFalse(report.envNames.contains(gone), "\(gone) must not be inherited")
            }
            XCTAssertTrue(report.envNames.contains("KEEP_ME"))
            XCTAssertNotEqual(ProcessInfo.processInfo.environment["OPENAI_API_KEY"], secret, "the host's own environment is untouched")
        }

        try await scenario("standard input: no key variable at all") {
            try? FileManager.default.removeItem(at: output)
            let plan = try AgentCredentialLaunch.plan(executable: script, arguments: arguments, inheritedEnvironment: inherited,
                                                      credential: secret, delivery: .standardInput)
            let report = try await runFakeCLI(plan: plan, output: output)
            XCTAssertEqual(report.stdin, secret)
            XCTAssertTrue(report.envValue.isEmpty)
            XCTAssertFalse(report.argv.contains(secret))
            XCTAssertFalse(report.envNames.contains { AgentCredentialLaunch.isCredentialVariable($0) }, "\(report.envNames)")
        }

        try await scenario("the CLI's own login: nothing is passed and nothing is scrubbed") {
            try? FileManager.default.removeItem(at: output)
            let plan = try AgentCredentialLaunch.plan(executable: script, arguments: arguments, inheritedEnvironment: inherited,
                                                      credential: nil, delivery: .ownLogin)
            XCTAssertEqual(plan.delivery, .ownLogin)
            let report = try await runFakeCLI(plan: plan, output: output)
            XCTAssertTrue(report.stdin.isEmpty)
            XCTAssertEqual(report.envValue, "user-own-openai", "the user's own setup is left as it is")
            XCTAssertTrue(report.envNames.contains("ANTHROPIC_API_KEY"))
        }

        try await scenario("never a file, never an argument") {
            let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            XCTAssertEqual(Set(names), expectedFiles, "Aere wrote no file of its own")
            for name in names {
                let data = try Data(contentsOf: directory.appendingPathComponent(name))
                if name == "report.txt" { continue } // the fake CLI's own record of what it received
                XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(secret), name)
            }
            XCTAssertThrowsError(try AgentCredentialLaunch.plan(executable: script, arguments: ["--key=\(secret)"],
                                                                 inheritedEnvironment: inherited, credential: secret,
                                                                 delivery: .environment("OPENAI_API_KEY"))) { error in
                XCTAssertEqual(error as? AgentSignInError, .secretInArguments)
            }
        }

        try await scenario("preference order") {
            XCTAssertEqual(AgentCredentialLaunch.chooseDelivery(hasOwnLogin: true, readsStandardInput: true, environmentVariable: "X_API_KEY"), .ownLogin)
            XCTAssertEqual(AgentCredentialLaunch.chooseDelivery(hasOwnLogin: false, readsStandardInput: true, environmentVariable: "X_API_KEY"), .standardInput)
            XCTAssertEqual(AgentCredentialLaunch.chooseDelivery(hasOwnLogin: false, readsStandardInput: false, environmentVariable: "X_API_KEY"), .environment("X_API_KEY"))
            XCTAssertNil(AgentCredentialLaunch.chooseDelivery(hasOwnLogin: false, readsStandardInput: false, environmentVariable: nil))
            XCTAssertEqual(AgentProvider.openai.apiKeyEnvironmentVariable, "OPENAI_API_KEY")
        }
    }
}

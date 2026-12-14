import AereAgentKit
@testable import Aere_Browser
import Foundation
import os
import XCTest

/// (M18 Phase 4, credentials stream QA) The store, credential passing and the Accounts section under odd and rapid input.
extension AgentSettingsE2ETests {
    // MARK: - Store

    func testStoreOddNamesRacesAndNoSecretsInListings() async throws {
        let secret = "SECRET-VALUE-do-not-leak-0123456789"
        let refresh = "REFRESH-VALUE-do-not-leak-9876543210"

        await scenario("unicode, empty, colon-laden and very long account names stay separate and exact") {
            let store = InMemoryAgentCredentialStore()
            let profile = UUID()
            let names = ["Zoë ✓ 日本語", "", ":", "a:b:c", "default", "key", String(repeating: "n", count: 10_000), "line\nbreak", "\u{202E}rtl"]
            for (index, name) in names.enumerated() {
                let saved = await store.save(AgentCredential(secret: "s\(index)"), provider: .openrouter, account: name, profileID: profile)
                XCTAssertTrue(saved)
            }
            for (index, name) in names.enumerated() {
                let read = await store.credential(provider: .openrouter, account: name, profileID: profile)
                XCTAssertEqual(read?.secret, "s\(index)", "account \(name.prefix(12))")
            }
            let listed = await store.accounts(profileID: profile)
            XCTAssertEqual(Set(listed.map(\.account)), Set(names))
            XCTAssertEqual(Set(listed.map(\.id)).count, names.count, "ids are unique")
            let other = await store.credential(provider: .openai, account: "default", profileID: profile)
            XCTAssertNil(other, "the provider is part of the key")
        }

        try await scenario("no listing, description, reflection or JSON of a listing contains a secret or refresh token") {
            let store = InMemoryAgentCredentialStore()
            let profile = UUID()
            let credential = AgentCredential(secret: secret, refreshToken: refresh, expiresAt: Date().addingTimeInterval(60),
                                             scopes: ["openid"], metadata: ["hint": "6789"])
            _ = await store.save(credential, provider: .chatgpt, account: "default", profileID: profile)
            let listed = await store.accounts(profileID: profile)
            let json = String(decoding: try JSONEncoder().encode(listed), as: UTF8.self)
            var dumped = ""
            dump(listed, to: &dumped)
            for text in [json, dumped, String(describing: listed), "\(credential)", String(reflecting: credential), "\(listed[0])"] {
                XCTAssertFalse(text.contains(secret))
                XCTAssertFalse(text.contains(refresh))
            }
            XCTAssertTrue(listed[0].hasRefreshToken)
            XCTAssertEqual(store.secretReads.withLock { $0 }, 0, "listing never reads a secret")
        }

        await scenario("a 2 MB metadata value and 3,000 accounts round-trip and list in order") {
            let store = InMemoryAgentCredentialStore()
            let profile = UUID()
            let big = String(repeating: "m", count: 2_000_000)
            _ = await store.save(AgentCredential(secret: "k", metadata: ["note": big]), provider: .gemini, account: "big", profileID: profile)
            let read = await store.credential(provider: .gemini, account: "big", profileID: profile)
            XCTAssertEqual(read?.metadata["note"]?.count, 2_000_000)
            for index in 0..<3000 { _ = await store.save(AgentCredential(secret: "s"), provider: .openai, account: "a\(index)", profileID: profile) }
            let listed = await store.accounts(profileID: profile)
            XCTAssertEqual(listed.count, 3001)
            XCTAssertEqual(listed.map(\.id), listed.map(\.id).sorted())
        }

        await scenario("hundreds of racing saves, removes, reads, listings and removeAll leave a consistent store") {
            let store = InMemoryAgentCredentialStore()
            let profile = UUID(), other = UUID()
            _ = await store.save(AgentCredential(secret: "other-profile"), provider: .openai, account: "default", profileID: other)
            await withTaskGroup(of: Void.self) { group in
                for index in 0..<400 {
                    group.addTask {
                        switch index % 5 {
                        case 0, 1: _ = await store.save(AgentCredential(secret: "v\(index)"), provider: .openai, account: "default", profileID: profile)
                        case 2: _ = await store.remove(provider: .openai, account: "default", profileID: profile)
                        case 3: _ = await store.credential(provider: .openai, account: "default", profileID: profile)
                        default: _ = await store.accounts(profileID: profile)
                        }
                    }
                }
                group.addTask { await store.removeAll(profileID: profile) }
            }
            let kept = await store.credential(provider: .openai, account: "default", profileID: other)
            XCTAssertEqual(kept?.secret, "other-profile", "removeAll of one profile never touches another")
            let final = await store.accounts(profileID: profile)
            XCTAssertLessThanOrEqual(final.count, 1)
        }

        await scenario("a declined confirmation reads nothing; listing and saving never ask") {
            let authorizer = CountingAuthorizer()
            authorizer.allows = false
            let store = InMemoryAgentCredentialStore(authorizer: authorizer)
            let profile = UUID()
            _ = await store.save(AgentCredential(secret: secret), provider: .anthropic, account: "default", profileID: profile)
            _ = await store.accounts(profileID: profile)
            XCTAssertEqual(authorizer.askedCount, 0)
            let read = await store.credential(provider: .anthropic, account: "default", profileID: profile)
            XCTAssertNil(read)
            XCTAssertEqual(authorizer.askedCount, 1)
            XCTAssertEqual(store.secretReads.withLock { $0 }, 0)
        }

        try await scenario("a profile deleted while a save is running gets nothing back") {
            let slow = SlowSaveStore(delayMilliseconds: 400)
            let guarded = TombstoningAgentCredentialStore(slow)
            let profile = UUID(), survivor = UUID()
            let pending = Task { await guarded.save(AgentCredential(secret: "late"), provider: .chatgpt, account: "default", profileID: profile) }
            try await Task.sleep(nanoseconds: 100_000_000)
            guarded.markRemoved(profileID: profile)
            await guarded.removeAll(profileID: profile)
            let saved = await pending.value
            XCTAssertFalse(saved)
            let left = await slow.base.accounts(profileID: profile)
            XCTAssertTrue(left.isEmpty, "the in-flight save was taken back out")
            let again = await guarded.save(AgentCredential(secret: "x"), provider: .chatgpt, account: "default", profileID: profile)
            XCTAssertFalse(again)
            let fine = await guarded.save(AgentCredential(secret: "y"), provider: .chatgpt, account: "default", profileID: survivor)
            XCTAssertTrue(fine)
        }

        try await scenario("a sign-in still running when its profile is deleted does not bring the account back") {
            let fixture = AgentOAuthFixture(server: fixtureServer)
            fixture.install()
            AgentCredentials.shared.resetForTests()
            AgentCredentials.shared.openRouterConfig = fixture.openRouterConfig
            // (Agents redesign PR 1) The minted key is checked before it is kept: against the local fixture.
            AgentServiceCheckFixture(server: fixtureServer).install()
            let credentials = AgentCredentials.shared
            let ghost = UUID()
            let gate = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)
            let released = OSAllocatedUnfairLock(initialState: false)
            credentials.openURL = { url in
                await withCheckedContinuation { continuation in
                    if released.withLock({ $0 }) { continuation.resume() } else { gate.withLock { $0 = continuation } }
                }
                let session = URLSession(configuration: .ephemeral)
                Task.detached { _ = try? await session.data(from: url) }
            }
            // (2026-12-13) ChatGPT is Codex's own account now; OpenRouter is the browser sign-in Aere stores per profile.
            let option = try XCTUnwrap(AgentAccountCatalog.option(id: "openrouter"))
            let running = Task { await credentials.connect(option, profileID: ghost) }
            let waiting = await waitUntil(timeout: 5) { gate.withLock { $0 != nil } }
            XCTAssertTrue(waiting)
            credentials.profileWasDeleted(ghost)
            released.withLock { $0 = true }
            gate.withLock { $0 }?.resume()
            let problem = await running.value
            XCTAssertNotNil(problem, "the sign-in says it could not be saved")
            try await Task.sleep(nanoseconds: 300_000_000)
            let accounts = await credentials.accounts(profileID: ghost)
            XCTAssertTrue(accounts.isEmpty, "an orphaned account nobody can see or remove")
        }
    }

    // MARK: - Credential passing

    func testCredentialPassingEdgeCases() async throws {
        let secret = "sk-test-SECRETVALUE-0123456789"
        let exe = URL(fileURLWithPath: "/usr/bin/env")

        try scenario("every spelling of a key variable is scrubbed when Aere delivers, innocent names are kept") {
            let inherited = [
                "PATH": "/usr/bin", "HOME": "/tmp/h", "LANG": "en_US.UTF-8",
                "OPENAI_API_KEY": "old", "openai_api_key": "old", "Anthropic_Api_Key": "old", "GEMINI_API_KEY": "old", "GOOGLE_API_KEY": "old",
                "OPENROUTER_API_KEY": "old", "CODEX_API_KEY": "old", "ANTHROPIC_AUTH_TOKEN": "old", "anthropic_auth_token": "old",
                "GITHUB_ACCESS_TOKEN": "old", "AWS_SECRET_KEY": "old", "X_OAUTH_TOKEN": "old", "API_KEY": "old", "Api_Token": "old",
                "API_KEYBOARD": "keep", "MY_API_KEYS": "keep", "MONKEY": "keep", "TERM_PROGRAM": "keep",
            ]
            let plan = try AgentCredentialLaunch.plan(executable: exe, arguments: [], inheritedEnvironment: inherited, credential: secret,
                                                      delivery: .environment("OPENAI_API_KEY"))
            for name in inherited.keys where AgentCredentialLaunch.isCredentialVariable(name) && name != "OPENAI_API_KEY" {
                XCTAssertNil(plan.environment[name], name)
            }
            XCTAssertEqual(plan.environment["OPENAI_API_KEY"], secret, "the delivered value wins over the inherited one")
            for name in ["PATH", "HOME", "LANG", "API_KEYBOARD", "MY_API_KEYS", "MONKEY", "TERM_PROGRAM"] { XCTAssertNotNil(plan.environment[name], name) }
            XCTAssertNil(plan.environment["openai_api_key"], "a differently cased twin is removed")
            XCTAssertFalse(plan.environment.values.contains("old"))
        }

        try scenario("the secret never goes into arguments, in any position; a plan never prints it") {
            for args in [[secret], ["--api-key=\(secret)"], ["x", "pre\(secret)post"], ["-p", "\(secret) --verbose"]] {
                XCTAssertThrowsError(try AgentCredentialLaunch.plan(executable: exe, arguments: args, inheritedEnvironment: [:], credential: secret,
                                                                   delivery: .standardInput), "\(args)") { XCTAssertEqual($0 as? AgentSignInError, .secretInArguments) }
            }
            let plan = try AgentCredentialLaunch.plan(executable: exe, arguments: ["--fine"], inheritedEnvironment: ["A": "b"], credential: secret,
                                                      delivery: .environment("OPENAI_API_KEY"))
            for text in ["\(plan)", String(reflecting: plan), String(describing: plan)] { XCTAssertFalse(text.contains(secret), text) }
            var dumped = ""
            dump(plan.executable, to: &dumped)
            XCTAssertEqual(plan.arguments, ["--fine"])
        }

        try scenario("an empty credential or the program's own login passes nothing and leaves the environment alone") {
            let inherited = ["OPENAI_API_KEY": "users-own", "PATH": "/usr/bin"]
            let empty = try AgentCredentialLaunch.plan(executable: exe, arguments: [], inheritedEnvironment: inherited, credential: "",
                                                       delivery: .environment("OPENAI_API_KEY"))
            XCTAssertEqual(empty.delivery, .ownLogin)
            XCTAssertEqual(empty.environment, inherited)
            XCTAssertNil(empty.standardInput)
            let nilCredential = try AgentCredentialLaunch.plan(executable: exe, arguments: [], inheritedEnvironment: inherited, credential: nil,
                                                               delivery: .standardInput)
            XCTAssertEqual(nilCredential.delivery, .ownLogin)
            let own = try AgentCredentialLaunch.plan(executable: exe, arguments: [], inheritedEnvironment: inherited, credential: secret,
                                                     delivery: .ownLogin)
            XCTAssertNil(own.standardInput)
            XCTAssertEqual(own.environment, inherited)
            XCTAssertEqual(AgentCredentialLaunch.chooseDelivery(hasOwnLogin: true, readsStandardInput: true, environmentVariable: "X"), .ownLogin)
            XCTAssertEqual(AgentCredentialLaunch.chooseDelivery(hasOwnLogin: false, readsStandardInput: true, environmentVariable: "X"), .standardInput)
            XCTAssertEqual(AgentCredentialLaunch.chooseDelivery(hasOwnLogin: false, readsStandardInput: false, environmentVariable: "X"), .environment("X"))
            XCTAssertNil(AgentCredentialLaunch.chooseDelivery(hasOwnLogin: false, readsStandardInput: false, environmentVariable: nil))
        }

        try scenario("a variable name that can't be set, or a value with NUL, is refused") {
            for name in ["", "A=B", "NUL\0NAME"] {
                XCTAssertThrowsError(try AgentCredentialLaunch.plan(executable: exe, arguments: [], inheritedEnvironment: [:], credential: secret,
                                                                   delivery: .environment(name)), name)
            }
            XCTAssertThrowsError(try AgentCredentialLaunch.plan(executable: exe, arguments: [], inheritedEnvironment: [:], credential: "ab\0cd",
                                                               delivery: .environment("OPENAI_API_KEY")))
        }

        try scenario("the real child sees the delivered variable once, none of the user's key variables, and never the host's stdin") {
            let inherited = ["PATH": "/usr/bin:/bin", "openai_api_key": "old", "ANTHROPIC_API_KEY": "old", "HARMLESS": "yes"]
            let plan = try AgentCredentialLaunch.plan(executable: exe, arguments: [], inheritedEnvironment: inherited, credential: secret,
                                                      delivery: .environment("OPENAI_API_KEY"))
            let (process, _) = AgentCredentialLaunch.makeProcess(plan)
            let out = Pipe()
            process.standardOutput = out
            try process.run()
            let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            let lines = text.split(separator: "\n").map(String.init)
            XCTAssertEqual(lines.filter { $0.hasPrefix("OPENAI_API_KEY=") }, ["OPENAI_API_KEY=\(secret)"])
            XCTAssertFalse(text.contains("old"))
            XCTAssertTrue(lines.contains("HARMLESS=yes"))
            XCTAssertTrue(process.standardInput is FileHandle, "stdin is the null device, not the host's")
        }

        try scenario("a 4 KB secret reaches a reading child through stdin, byte for byte") {
            let big = String(repeating: "Z", count: 4096)
            let plan = try AgentCredentialLaunch.plan(executable: URL(fileURLWithPath: "/bin/cat"), arguments: [], inheritedEnvironment: [:],
                                                      credential: big, delivery: .standardInput)
            let (process, input) = AgentCredentialLaunch.makeProcess(plan)
            let out = Pipe()
            process.standardOutput = out
            try process.run()
            AgentCredentialLaunch.deliverStandardInput(plan, to: input)
            let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            XCTAssertEqual(text, big + "\n")
        }

        try scenario("a child that exits without reading must not kill Aere with SIGPIPE") {
            for _ in 0..<5 {
                let plan = try AgentCredentialLaunch.plan(executable: URL(fileURLWithPath: "/usr/bin/true"), arguments: [], inheritedEnvironment: [:],
                                                          credential: secret, delivery: .standardInput)
                let (process, input) = AgentCredentialLaunch.makeProcess(plan)
                try process.run()
                process.waitUntilExit()
                AgentCredentialLaunch.deliverStandardInput(plan, to: input)
            }
        }
    }
}

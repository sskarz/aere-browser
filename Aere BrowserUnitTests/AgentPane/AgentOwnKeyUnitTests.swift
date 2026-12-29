@testable import Aere_Browser
@testable import AereAgentKit
import Foundation
import XCTest

/// (Own keys, 2026-12-29) An API key of the person's own for one agent: how it reaches each of them, against the fake agent as a real child
/// process, and that it goes nowhere else. The buttons that add one: `AgentSettingsE2ETests+OwnKeys`.
extension AgentPaneUnitTests {
    private static let key = "AIza-own-key-for-tests-0123456789"

    /// Says no to every question: what is read anyway was read without one.
    private final class NoToEverything: AgentSecretAuthorizer {
        func authorize(reason: String) async -> Bool { false }
    }

    /// A key given to an agent signs it in before the first chat is opened, for that process only.
    func testAnOwnKeySignsAnACPAgentIn() async throws {
        let scratch = try makeScratch()
        let flags = ["--auth-required", "--own-key", Self.key, "--config"]
        var launch = try fakeLaunch(flags, scratch: scratch)
        launch.signInKey = Self.key
        let options = AgentChatSessionOptions(mcpServer: AgentChatMCPServer(command: "/usr/bin/true", environment: [:]))
        let client = ACPClient(launch: launch)
        _ = try await client.start()
        _ = try await client.newSession(options)
        let model = try await client.setConfigOption("model", value: "opus").first(where: \.isModel)
        XCTAssertEqual(model?.currentPay, AgentPay(.key, "API key", source: AgentPay.savedInAere))
        await client.close()

        // Without it the same agent is signed out, as before.
        let without = ACPClient(launch: try fakeLaunch(flags, scratch: scratch))
        _ = try await without.start()
        do {
            _ = try await without.newSession(options)
            XCTFail("it kept the key")
        } catch let error as AgentChatError {
            guard case .notSignedIn = error else { return XCTFail("\(error)") }
        }
        await without.close()
    }

    /// One it doesn't take ends the start, and the message never has the key in it (this fake says it back).
    func testAKeyTheAgentRefusesIsNeverSaidBack() async throws {
        let scratch = try makeScratch()
        for flags in [["--own-key", "another-key-0123456789"], []] {
            var launch = try fakeLaunch(flags, scratch: scratch)
            launch.signInKey = Self.key
            let client = ACPClient(launch: launch)
            do {
                _ = try await client.start()
                XCTFail("it can't start with a key it doesn't take: \(flags)")
            } catch let error as AgentChatError {
                guard case .launchFailed(let words) = error else { return XCTFail("\(error)") }
                XCTAssertFalse(words.contains(Self.key), words)
                XCTAssertTrue(words.contains("API key"), words)
            }
            await client.close()
        }
    }

    /// Codex keeps the key itself, in place of the ChatGPT account.
    func testCodexTakesAKeyInPlaceOfItsAccount() async throws {
        let scratch = try makeScratch()
        let file = scratch.folder.appendingPathComponent("account.json")
        try Data(#"{"account": {"type": "chatgpt", "email": "fixture@example.test", "planType": "plus"}}"#.utf8).write(to: file)
        let launch = try fakeLaunch(codex: true, ["--account-file", file.path], scratch: scratch)
        try await CodexAccount.signIn(launch: launch, key: Self.key)
        let state = try await CodexAccount.read(launch: launch)
        XCTAssertEqual(state, .apiKey)
        try await CodexAccount.signOut(launch: launch)
        let after = try await CodexAccount.read(launch: launch)
        XCTAssertEqual(after, .signedOut)
    }

    /// An agent's own key is read without a question, whoever sits there; OpenCode's service keys still ask.
    func testOnlyAnAgentsOwnKeyIsReadWithoutAQuestion() async throws {
        let store = InMemoryAgentCredentialStore(authorizer: NoToEverything())
        let profile = UUID()
        let savedService = await store.save(AgentCredential(secret: Self.key, metadata: [:]), provider: .anthropic, account: "default", profileID: profile)
        let savedOwn = await store.save(AgentCredential(secret: Self.key, metadata: [:]), provider: .anthropic,
                         account: AgentAccountCatalog.account(ofAgent: "claude"), profileID: AgentAccountCatalog.thisMac)
        XCTAssertTrue(savedService && savedOwn)
        let service = await store.credential(provider: .anthropic, account: "default", profileID: profile)
        XCTAssertNil(service)
        let own = await store.credential(provider: .anthropic, account: AgentAccountCatalog.account(ofAgent: "claude"), profileID: AgentAccountCatalog.thisMac)
        XCTAssertEqual(own?.secret, Self.key)
        XCTAssertFalse(AgentAccountCatalog.isAgentSignIn("default"))
    }

    /// What the person's own shell says wins, as in Terminal; only Claude Code reads a variable.
    func testThePersonsOwnEnvironmentDecidesFirst() {
        XCTAssertTrue(AgentOwnKey.isDecided(for: .claude, by: ["ANTHROPIC_API_KEY": "x"]))
        XCTAssertTrue(AgentOwnKey.isDecided(for: .claude, by: ["ANTHROPIC_AUTH_TOKEN": "x"]))
        XCTAssertFalse(AgentOwnKey.isDecided(for: .claude, by: ["ANTHROPIC_API_KEY": "", "OPENAI_API_KEY": "x"]))
        XCTAssertFalse(AgentOwnKey.isDecided(for: .antigravity, by: ["GEMINI_API_KEY": "x"]), "alone it does nothing there")
        XCTAssertEqual(AgentOwnKey.kinds.filter(AgentOwnKey.isHandedOver), [.claude, .antigravity])
        XCTAssertEqual(AgentOwnKey.variable(of: .claude), "ANTHROPIC_API_KEY")
        XCTAssertNil(AgentOwnKey.variable(of: .antigravity))
        for kind in [AgentPaneAgentKind.opencode, .copilot] { XCTAssertNil(AgentOwnKey.service(of: kind)) }
    }

    /// What each start gets of what is saved: Claude Code its variable, Antigravity its sign-in, nobody else anything.
    func testAStartGetsTheKeyThatWasSaved() async throws {
        func plan(_ kind: AgentPaneAgentKind, _ environment: [String: String] = ["PATH": "/usr/bin"]) -> AgentPaneLauncher.Plan {
            .init(kind: kind, protocolKind: .acp, executable: URL(fileURLWithPath: "/usr/bin/true"), arguments: [], keyVariable: nil, loginPath: nil, environment: environment)
        }
        AgentCredentials.shared.resetForTests(store: InMemoryAgentCredentialStore(authorizer: NoToEverything()))
        addTeardownBlock { await MainActor.run { AgentCredentials.shared.resetForTests() } }
        let nothing = try await AgentPaneLauncher.ownKey(for: plan(.claude))
        XCTAssertNil(nothing, "it goes on with its own sign-in")
        let store = AgentCredentials.shared.store
        for (kind, provider) in [(AgentPaneAgentKind.claude, AgentProvider.anthropic), (.antigravity, .gemini)] {
            let saved = await store.save(AgentCredential(secret: Self.key, metadata: [:]), provider: provider, account: AgentAccountCatalog.account(ofAgent: kind.rawValue), profileID: AgentAccountCatalog.thisMac)
            XCTAssertTrue(saved)
            let own = try await AgentPaneLauncher.ownKey(for: plan(kind))
            XCTAssertEqual(own, Self.key, kind.rawValue)
        }
        let decided = try await AgentPaneLauncher.ownKey(for: plan(.claude, ["ANTHROPIC_API_KEY": "the person's own"]))
        XCTAssertNil(decided)
        for kind in [AgentPaneAgentKind.codex, .opencode, .copilot] {
            let own = try await AgentPaneLauncher.ownKey(for: plan(kind))
            XCTAssertNil(own, kind.rawValue)
        }
        let handed = AgentPaneLauncher.handing(Self.key, to: plan(.claude))
        XCTAssertEqual(handed.environment, ["PATH": "/usr/bin", "ANTHROPIC_API_KEY": Self.key])
        XCTAssertEqual(handed.savedKeys, ["ANTHROPIC_API_KEY"], "its tag says where the key comes from")
        XCTAssertEqual(AgentPaneLauncher.handing(Self.key, to: plan(.antigravity)), plan(.antigravity))
        XCTAssertEqual(AgentPaneLauncher.handing(nil, to: plan(.claude)), plan(.claude))
    }

    /// Cut in the middle by the length an agent's words may have, it is still found.
    func testAKeyIsFoundInWordsThatWereCut() {
        let words = AgentChatText.line(String(repeating: "x", count: 280) + " " + Self.key)
        XCTAssertFalse(words.contains(Self.key))
        XCTAssertTrue(AgentChatText.mayHold(Self.key, in: words))
        XCTAssertFalse(AgentChatText.mayHold(Self.key, in: "That key isn't valid."))
    }

    /// As the iPhone is told: Codex signs out of ChatGPT for a key, and never says which one it has.
    func testWhatAPhoneIsToldOfCodexsKey() {
        let chatGPT = RemoteHostKeys.codex(.chatGPT(email: "fixture@example.test", plan: "plus"))
        XCTAssertEqual(chatGPT.services.map(\.endsSignIn), ["ChatGPT"])
        XCTAssertTrue(chatGPT.kept.isEmpty)
        let key = RemoteHostKeys.codex(.apiKey)
        XCTAssertEqual(key.kept.map(\.id), ["openai"])
        XCTAssertNil(key.services[0].endsSignIn)
        XCTAssertEqual(key.isSignIn, true)
    }
}

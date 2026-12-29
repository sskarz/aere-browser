@testable import Aere_Browser
@testable import AereAgentKit
import Foundation
import XCTest

/// (iPhone) An agent of this Mac is signed in again from a phone, against `AgentSignInFakeAgent.py` as real child processes.
@MainActor
final class RemoteHostSignInsUnitTests: AereUnitTestCase {
    private let signIns = RemoteHostSignIns.shared, phone = "phone"
    private var scratch: AgentPaneScratch!
    private var script: String { get throws { try AgentChatScripts.url("AgentSignInFakeAgent").path } }
    private nonisolated static let page = "https://claude.ai/oauth/authorize?state=x"

    override func setUp() async throws {
        try await super.setUp()
        scratch = try AgentPaneScratch()
        signIns.resetForTests()
        AgentPaneServices.testChoicesOverride = []
        for kind in AgentPaneAgentKind.allCases { AgentPaneSignInMemory.set(kind, needsSignIn: false) }
    }

    override func tearDown() async throws {
        signIns.resetForTests()
        for kind in AgentPaneAgentKind.allCases { AgentPaneSignInMemory.set(kind, needsSignIn: false) }
        AgentPaneServices.resetForTests()
        scratch.cleanUp()
        try await super.tearDown()
    }

    private func launch(_ arguments: [String], page: String = page) throws -> AgentChatLaunch {
        AgentChatLaunch(protocolKind: .acp, executable: URL(fileURLWithPath: "/usr/bin/python3"), arguments: [try script] + arguments + ["--state", scratch.folder.path, "--page", page],
                        environment: ["PATH": "/usr/bin:/bin", "HOME": scratch.folder.path, "LANG": "en_US.UTF-8"], workingDirectory: scratch.folder)
    }

    private func use(_ kind: AgentPaneAgentKind, _ route: AgentSignInRoute) {
        AgentPaneServices.testSignInRoute = { $0 == kind ? route : nil }
    }

    /// It was signed in here once, and isn't any more.
    private func signedOut(_ kind: AgentPaneAgentKind) {
        signIns.worked(kind)
        AgentPaneSignInMemory.messageNeedsSignIn(kind)
    }

    private func write(_ words: String, _ name: String) throws { try words.write(toFile: scratch.path(name), atomically: true, encoding: .utf8) }
    private var isIn: Bool { FileManager.default.fileExists(atPath: scratch.path("signed-in")) }

    private func step(_ kind: AgentPaneAgentKind) -> RemoteSignIn.Step? { signIns.state(of: kind)?.step }
    private func comes(_ kind: AgentPaneAgentKind, _ what: String, _ isSo: @escaping (RemoteSignIn.Step) -> Bool, line: UInt = #line) async {
        let came = await waitUntil(timeout: 20) { self.step(kind).map(isSo) ?? false }
        XCTAssertTrue(came, "never: \(what), but \(String(describing: step(kind)))", line: line)
    }
    private static func isPage(_ step: RemoteSignIn.Step) -> Bool { if case .page = step { true } else { false } }

    // MARK: Who may

    func testOnlyAnAgentThatWasSignedInHereBeforeIsOffered() throws {
        use(.claude, .acp(try launch(["--acp", "--methods", "claude"])))
        AgentPaneSignInMemory.messageNeedsSignIn(.claude)
        XCTAssertEqual(signIns.offers, [], "never signed in here")
        XCTAssertNotNil(signIns.take(.start(agent: "claude"), run: UUID(), from: phone))
        signedOut(.claude)
        XCTAssertEqual(signIns.offers.map(\.agent), ["claude"])
        signIns.signedOutHere(.claude)
        XCTAssertEqual(signIns.offers, [], "the person signed it out on this Mac")
        XCTAssertNotNil(signIns.take(.start(agent: "claude"), run: UUID(), from: phone))
        signIns.signedInHere(.claude)
        AgentPaneSignInMemory.messageNeedsSignIn(.claude)
        XCTAssertEqual(signIns.offers.map(\.agent), ["claude"])
        signedOut(.copilot)
        XCTAssertEqual(signIns.offers.map(\.agent), ["claude"], "one without a page that is known")
        for kind in ["copilot", "codex", "", "nobody"] { XCTAssertNotNil(signIns.take(.start(agent: kind), run: UUID(), from: phone), kind) }
    }

    /// A key is nobody's account: once it is gone, a phone may sign in only who was signed in here, and with the same account.
    func testAKeyOpensNoSignInFromAPhone() {
        for wasSignedOut in [true, false] {
            signIns.resetForTests()
            if wasSignedOut { signIns.signedOutHere(.codex) }
            signIns.keyChanged(.codex)
            signIns.worked(.codex)
            signIns.keyChanged(.codex)
            AgentPaneSignInMemory.messageNeedsSignIn(.codex)
            XCTAssertEqual(signIns.offers, [], wasSignedOut ? "the person signed it out here" : "never signed in here")
        }
        signIns.signedInHere(.codex)
        signIns.keyChanged(.codex)
        AgentPaneSignInMemory.messageNeedsSignIn(.codex)
        XCTAssertEqual(signIns.offers.map(\.agent), ["codex"])
    }

    func testItIsStillSignedOutAfterAereStartsAgain() {
        signIns.worked(.codex)
        signedOut(.claude)
        signIns.remember()
        AgentPaneSignInMemory.clear()
        XCTAssertEqual(signIns.offers, [], "Aere started again")
        signIns.recall()
        XCTAssertEqual(signIns.offers.map(\.agent), ["claude"])
        XCTAssertEqual(AgentPaneSignInMemory.load(), [], "the agent menu has it")
        AgentPaneSignInMemory.chatStarted(.claude)
        XCTAssertEqual(signIns.offers.map(\.agent), ["claude"], "that a chat started says nothing")
        // It answers.
        AgentPaneSignInMemory.set(.claude, needsSignIn: false)
        signIns.worked(.claude)
        AgentPaneSignInMemory.clear()
        signIns.recall()
        XCTAssertEqual(signIns.offers, [])
        signedOut(.claude)
        signIns.remember()
        signIns.signedOutHere(.claude)
        AgentPaneSignInMemory.clear()
        signIns.recall()
        XCTAssertEqual(AgentPaneSignInMemory.signedOutInSettings, [])
    }

    func testOneDeviceCantTryForEver() throws {
        use(.claude, .acp(try launch(["--acp", "--methods", "claude"])))
        signedOut(.claude)
        for _ in 0..<RemoteHostSignIns.maxTries { XCTAssertNil(signIns.take(.start(agent: "claude"), run: UUID(), from: phone)) }
        XCTAssertNotNil(signIns.take(.start(agent: "claude"), run: UUID(), from: phone))
        XCTAssertNil(signIns.take(.start(agent: "claude"), run: UUID(), from: "another"))
    }

    // MARK: Claude Code

    func testClaudeCodeIsSignedInWithTheCodeOfItsPage() async throws {
        use(.claude, .acp(try launch(["--acp", "--methods", "claude"])))
        signedOut(.claude)
        let run = UUID()
        XCTAssertNil(signIns.take(.start(agent: "claude"), run: run, from: phone))
        await comes(.claude, "page", Self.isPage)
        XCTAssertEqual(step(.claude), .page(.init(address: try XCTUnwrap(URL(string: Self.page)), takesCode: true)))
        XCTAssertNotNil(signIns.take(.code("good-code"), run: run, from: "another"), "somebody else's")
        XCTAssertNotNil(signIns.take(.code("good-code"), run: UUID(), from: phone))
        XCTAssertNotNil(signIns.take(.code("good\ncode"), run: run, from: phone))
        XCTAssertNil(signIns.take(.code("half"), run: run, from: phone))
        await comes(.claude, "what it said", { if case .page(let page) = $0 { page.said != nil } else { false } })
        XCTAssertNil(signIns.take(.code("good-code"), run: run, from: phone))
        await comes(.claude, "done", { $0 == .done(account: "you@example.test") })
        XCTAssertEqual(signIns.offers, [])
        XCTAssertFalse(AgentPaneSignInMemory.load().contains(.claude))

        let kept = try XCTUnwrap(AereSettings.shared.defaults.data(forKey: RemoteHostSignIns.knownKey))
        XCTAssertFalse(String(decoding: kept, as: UTF8.self).contains("you@"), "whose it is isn't kept in words")
    }

    func testAnotherAccountIsSignedOutAgain() async throws {
        use(.claude, .acp(try launch(["--acp", "--methods", "claude"])))
        try write("you@example.test", "signed-in")
        signIns.look()
        let looked = await waitUntil(timeout: 20) { self.signIns.known["claude"]?.account != nil }
        XCTAssertTrue(looked)
        try FileManager.default.removeItem(atPath: scratch.path("signed-in"))
        AgentPaneSignInMemory.messageNeedsSignIn(.claude)

        let run = UUID()
        XCTAssertNil(signIns.take(.start(agent: "claude"), run: run, from: phone))
        await comes(.claude, "page", Self.isPage)
        XCTAssertNil(signIns.take(.code("other-code"), run: run, from: phone))
        await comes(.claude, "another", { $0 == .otherAccount(was: "yo\u{2026}@example.test", now: "other@example.test") })
        XCTAssertFalse(isIn)
        XCTAssertEqual(signIns.offers.map(\.agent), ["claude"], "it can be tried again")
        XCTAssertEqual(signIns.known["claude"]?.shortened, "yo\u{2026}@example.test")
    }

    /// The phone gives up at the moment the agent took the code of another account.
    func testAnotherAccountDoesntStayWhenThePhoneLeaves() async throws {
        use(.claude, .acp(try launch(["--acp", "--methods", "claude"])))
        try write("you@example.test", "signed-in")
        signIns.look()
        let looked = await waitUntil(timeout: 20) { self.signIns.known["claude"]?.account != nil }
        XCTAssertTrue(looked)
        AgentPaneSignInMemory.messageNeedsSignIn(.claude)
        let run = UUID()
        XCTAssertNil(signIns.take(.start(agent: "claude"), run: run, from: phone))
        await comes(.claude, "page", Self.isPage)
        try write("other@example.test", "signed-in")
        XCTAssertNil(signIns.take(.stop, run: run, from: phone))
        let isOut = await waitUntil(timeout: 20) { !self.isIn }
        XCTAssertTrue(isOut)
        XCTAssertNil(step(.claude))
    }

    /// It is signed in, and doesn't say as whom.
    func testAnAccountThatCantBeReadCountsAsAnother() async throws {
        use(.claude, .acp(try launch(["--acp", "--methods", "claude"])))
        try write("you@example.test", "signed-in")
        signIns.look()
        let looked = await waitUntil(timeout: 20) { self.signIns.known["claude"]?.account != nil }
        XCTAssertTrue(looked)
        AgentPaneSignInMemory.messageNeedsSignIn(.claude)
        try write("", "mute")
        let run = UUID()
        XCTAssertNil(signIns.take(.start(agent: "claude"), run: run, from: phone))
        await comes(.claude, "page", Self.isPage)
        XCTAssertNil(signIns.take(.code("other-code"), run: run, from: phone))
        await comes(.claude, "failed", { if case .failed = $0 { true } else { false } })
        XCTAssertEqual(signIns.offers.map(\.agent), ["claude"])
        // The next time a phone comes.
        try FileManager.default.removeItem(atPath: scratch.path("mute"))
        signIns.look()
        let isOut = await waitUntil(timeout: 20) { !self.isIn }
        XCTAssertTrue(isOut)
    }

    func testAnAnswerAfterSigningOutHereChangesNothing() {
        signIns.worked(.codex)
        signIns.signedOutHere(.codex)
        signIns.worked(.codex)
        AgentPaneSignInMemory.messageNeedsSignIn(.codex)
        XCTAssertEqual(signIns.offers, [])
    }

    /// It was asked whose account it is right before the person signed it out here.
    func testAnAnswerFromBeforeSigningOutHereChangesNothing() async throws {
        let route = AgentSignInRoute.acp(try launch(["--acp", "--methods", "claude"]))
        AgentPaneServices.testSignInRoute = { [signIns] kind in
            guard kind == .claude else { return nil }
            signIns.signedOutHere(.claude)
            return route
        }
        try write("you@example.test", "signed-in")
        signIns.look()
        let hasAnswered = await waitUntil(timeout: 20) { self.signIns.looking == nil }
        XCTAssertTrue(hasAnswered)
        XCTAssertEqual(signIns.known["claude"]?.isSignedOutHere, true)
        XCTAssertNil(signIns.known["claude"]?.account)
    }

    func testWhenASignInEnds() async throws {
        use(.claude, .acp(try launch(["--acp", "--methods", "claude"])))
        try write("you@example.test", "signed-in")
        let end = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 + 86_400).rounded())
        try write(ISO8601DateFormatter().string(from: end), "ends")
        signIns.look()
        let offered = await waitUntil(timeout: 20) { !self.signIns.offers.isEmpty }
        XCTAssertTrue(offered)
        XCTAssertEqual(signIns.offers.first?.endsAt, end)
        XCTAssertNil(ClaudeCodeAccount.read(Data("nothing".utf8)))
        XCTAssertEqual(ClaudeCodeAccount.read(Data(#"{"loggedIn":false}"#.utf8)), .signedOut)
        XCTAssertEqual(ClaudeCodeAccount.read(Data(#"{"loggedIn":true,"email":"a@b.c","loginExpiresAt":1800000000000}"#.utf8)), .signedIn(email: "a@b.c", endsAt: Date(timeIntervalSince1970: 1_800_000_000)))
        XCTAssertEqual(ClaudeCodeAccount.read(Data(#"{"loggedIn":true,"loginExpiresAt":null}"#.utf8)), .signedIn(email: nil, endsAt: nil))
    }

    func testAPageNobodyKnowsIsntShown() async throws {
        use(.claude, .acp(try launch(["--acp", "--methods", "claude"], page: "https://claude.ai.example.test/login")))
        RemoteHostSignIns.longestStart = 6
        signedOut(.claude)
        XCTAssertNil(signIns.take(.start(agent: "claude"), run: UUID(), from: phone))
        await comes(.claude, "failed", { if case .failed = $0 { true } else { false } })
        let pid = try XCTUnwrap(scratch.pid("login.pid"))
        let isGone = await waitUntil(timeout: 10) { kill(pid, 0) != 0 }
        XCTAssertTrue(isGone, "nothing is left running")
    }

    func testStoppingEndsTheAgentsProgram() async throws {
        use(.claude, .acp(try launch(["--acp", "--methods", "claude"])))
        signedOut(.claude)
        let run = UUID()
        XCTAssertNil(signIns.take(.start(agent: "claude"), run: run, from: phone))
        await comes(.claude, "page", Self.isPage)
        let pid = try XCTUnwrap(scratch.pid("login.pid"))
        XCTAssertNil(signIns.take(.stop, run: run, from: phone))
        XCTAssertNil(signIns.take(.stop, run: run, from: phone), "asked twice")
        let isGone = await waitUntil(timeout: 10) { kill(pid, 0) != 0 }
        XCTAssertTrue(isGone)
        XCTAssertNil(step(.claude))
        XCTAssertEqual(signIns.offers.map(\.agent), ["claude"])
    }

    // MARK: The others

    func testCodexShowsACodeAndComparesTheAccount() async throws {
        use(.codex, .codex(try launch(["--codex"], page: "https://auth.openai.com/codex/device")))
        signedOut(.codex)
        XCTAssertNil(signIns.take(.start(agent: "codex"), run: UUID(), from: phone))
        await comes(.codex, "code", { $0 == .page(.init(address: URL(string: "https://auth.openai.com/codex/device")!, code: "8F3C-2D91")) })
        try write("you@example.test", "typed")
        await comes(.codex, "done", { $0 == .done(account: "you@example.test") })

        for name in ["typed", "signed-in"] { try FileManager.default.removeItem(atPath: scratch.path(name)) }
        AgentPaneSignInMemory.messageNeedsSignIn(.codex)
        XCTAssertNil(signIns.take(.start(agent: "codex"), run: UUID(), from: phone))
        await comes(.codex, "code again", Self.isPage)
        try write("other@example.test", "typed")
        await comes(.codex, "another", { $0 == .otherAccount(was: "yo\u{2026}@example.test", now: "other@example.test") })
        XCTAssertFalse(isIn)
    }

    func testAntigravityTakesACode() async throws {
        let agy = URL(fileURLWithPath: scratch.path("agy")), page = "https://accounts.google.com/o/oauth2/auth"
        try "#!/bin/sh\n[ \"$*\" = \"login --no-browser\" ] || exit 9\nexec /usr/bin/python3 '\(try script)' --login --state '\(scratch.folder.path)' --page '\(page)'\n".write(to: agy, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: agy.path)
        var launch = try launch([])
        launch.executable = agy
        use(.antigravity, .acp(launch))
        signedOut(.antigravity)
        let run = UUID()
        XCTAssertNil(signIns.take(.start(agent: "antigravity"), run: run, from: phone))
        await comes(.antigravity, "page", Self.isPage)
        XCTAssertNil(signIns.take(.code("bad"), run: run, from: phone))
        await comes(.antigravity, "failed", { $0 == .failed("Antigravity didn\u{2019}t take that code.") })
        let again = UUID()
        XCTAssertNil(signIns.take(.start(agent: "antigravity"), run: again, from: phone))
        await comes(.antigravity, "page again", Self.isPage)
        XCTAssertNil(signIns.take(.code("good-code"), run: again, from: phone))
        await comes(.antigravity, "done", { $0 == .done(account: nil) })
    }

    func testOpenCodeWithTheOneWayThatWorksFromAfar() async throws {
        let program = URL(fileURLWithPath: scratch.path("opencode")), log = scratch.path("opencode.log")
        try "#!/bin/sh\nexec /usr/bin/python3 '\(try script)' --opencode \"$@\"\n".write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        let environment = ["PATH": "/usr/bin:/bin", "HOME": scratch.folder.path, "OPENCODE_FAKE_LOG": log, "OPENCODE_FAKE_PAGE": "https://github.com/login/device"]
        use(.opencode, .openCode(program: program, environment: environment, workingDirectory: scratch.folder))
        signedOut(.opencode)
        let run = UUID()
        XCTAssertNil(signIns.take(.start(agent: "opencode"), run: run, from: phone))
        await comes(.opencode, "code", Self.isPage)
        XCTAssertEqual(step(.opencode), .page(.init(address: try XCTUnwrap(URL(string: "https://github.com/login/device")), code: "WXYZ-9876", takesCode: true)))
        XCTAssertNil(signIns.take(.code("good-code"), run: run, from: phone))
        await comes(.opencode, "done", { $0 == .done(account: nil) })
        XCTAssertFalse(try String(contentsOfFile: log, encoding: .utf8).contains("credential"))
    }

    /// Bug class: an agent's program is replaced while its sign-in still runs in it.
    func testAnAgentIsNotUpdatedWhileAPhoneSignsItIn() async {
        use(.opencode, .openCode(program: URL(fileURLWithPath: "/usr/bin/true"), environment: [:], workingDirectory: scratch.folder))
        AereSettings.shared.defaults.set(true, forKey: AereSettings.agentsEnabledKey)
        defer { AereSettings.shared.defaults.removeObject(forKey: AereSettings.agentsEnabledKey) }
        let updates = RemoteHostAgentUpdates {}
        updates.installed = { $0 == .opencode ? "1.0.0" : nil }
        updates.newest = { _ in "1.1.0" }
        var ran = 0
        updates.run = { _, _ in ran += 1 }
        updates.look()
        let isOffered = await waitUntil(timeout: 5) { updates.all.first?.newer == "1.1.0" }
        XCTAssertTrue(isOffered)

        signedOut(.opencode)
        let run = UUID()
        XCTAssertNil(signIns.take(.start(agent: "opencode"), run: run, from: phone))
        XCTAssertEqual(updates.update("opencode"), "OpenCode is being signed in. Update it after that.")
        XCTAssertNil(updates.all.first?.isUpdating)
        XCTAssertNil(signIns.take(.stop, run: run, from: phone))
        XCTAssertNil(updates.update("opencode"))
        let hasRun = await waitUntil(timeout: 5) { ran == 1 }
        XCTAssertTrue(hasRun)
    }

    func testWhichOfOpenCodesAccountsCanBeSignedInFromAfar() {
        func account(_ id: String, _ labels: [String], isIn: Bool = false) -> OpenCodeIntegration {
            OpenCodeIntegration(id: id, name: id.capitalized, choices: labels.map { OpenCodeSignInChoice(integrationID: id, methodID: $0, label: $0, answer: [:]) }, signedIn: isIn)
        }
        let openAI = account("openai", ["Sign in with ChatGPT", "Codex device code (legacy)", "ChatGPT Pro/Plus (headless)"]), gitHub = account("github-copilot", ["Login with GitHub Copilot"]), other = account("other", ["Browser"], isIn: true)
        XCTAssertEqual(RemoteHostSignIns.ways([openAI, gitHub, other]).map(\.way.methodID), ["ChatGPT Pro/Plus (headless)", "Login with GitHub Copilot"])
        XCTAssertEqual(RemoteHostSignIns.ways([account("openai", ["Codex device code (legacy)"]), other]).map(\.way.methodID), ["Codex device code (legacy)"])
        var had = gitHub
        had.signedIn = true
        XCTAssertEqual(RemoteHostSignIns.ways([openAI, had]).map(\.choice), [.init(id: "github-copilot", name: "Github-Copilot")], "what was signed in here before")
        XCTAssertTrue(RemoteHostSignIns.ways([other]).isEmpty)
    }
}

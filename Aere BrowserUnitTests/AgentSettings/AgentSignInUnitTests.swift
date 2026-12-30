@testable import Aere_Browser
@testable import AereAgentKit
import Darwin
import Foundation
import XCTest

/// (2026-12-16, agent sign-in without Terminal) The sign-in sheet's agent side, against `AgentSignInFakeAgent.py` as a
/// REAL child process: ACP `initialize` / `authenticate` / `auth/status`, a login program run out of sight
/// (address, code, pasted code, exit status), OpenCode's local sign-in service (Basic auth, the integration routes only),
/// and the reading rules (what Aere refuses to run, what it shows).
@MainActor
final class AgentSignInUnitTests: AereUnitTestCase {
    private var script: URL { get throws { try AgentChatScripts.url("AgentSignInFakeAgent") } }

    private func scratch() throws -> AgentPaneScratch {
        let scratch = try AgentPaneScratch()
        addTeardownBlock { MainActor.assumeIsolated { scratch.cleanUp() } }
        return scratch
    }

    private func launch(_ scratch: AgentPaneScratch, _ extra: [String] = []) throws -> AgentChatLaunch {
        AgentChatLaunch(protocolKind: .acp, executable: URL(fileURLWithPath: "/usr/bin/python3"),
                        arguments: [try script.path, "--acp", "--state", scratch.folder.path] + extra,
                        environment: ["PATH": "/usr/bin:/bin", "HOME": scratch.folder.path, "LANG": "en_US.UTF-8"],
                        workingDirectory: scratch.folder)
    }

    private func requests(_ scratch: AgentPaneScratch) -> [String] {
        ((try? String(contentsOfFile: scratch.path("requests.log"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    // MARK: ACP

    /// `initialize` says Aere can run a terminal sign-in (both spellings); the agent's own methods come back as listed,
    /// with env_var methods skipped, a terminal method as the agent's own program plus its args, and the older
    /// `_meta["terminal-auth"]` as the command it names.
    func testOfferReadsTheAgentsOwnMethods() async throws {
        let scratch = try scratch()
        let launch = try launch(scratch)
        let offer = try await AgentACPSignIn.offer(launch: launch)
        XCTAssertEqual(offer.methods.map(\.id), ["fake-oauth", "fake-api-key", "terminal-login", "meta-login"])
        XCTAssertEqual(offer.methods.map(\.name), ["Continue with Fake", "Use a Fake API key", "Sign in from a terminal", "Fake Account"])
        XCTAssertEqual(offer.methods[0].kind, .agent)
        XCTAssertEqual(offer.methods[0].detail, "Sign in with your Fake account")
        XCTAssertTrue(offer.methods[1].isKeyMethod)
        XCTAssertEqual(offer.methods[2].kind, .command(executable: launch.executable, arguments: launch.arguments + ["--login"]))
        XCTAssertEqual(offer.methods[3].kind, .command(executable: URL(fileURLWithPath: "/usr/bin/python3"),
                                                       arguments: [try script.path, "--login", "--state", scratch.folder.path]))
        XCTAssertTrue(offer.canSignOut)
        XCTAssertTrue(offer.reportsAccount)

        let data = try Data(contentsOf: URL(fileURLWithPath: scratch.path("client-capabilities.json")))
        let capabilities = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual((capabilities["auth"] as? [String: Any])?["terminal"] as? Bool, true)
        XCTAssertEqual((capabilities["_meta"] as? [String: Any])?["terminal-auth"] as? Bool, true)
        XCTAssertEqual(capabilities["terminal"] as? Bool, false, "no terminals for the agent's own tools")
        XCTAssertNil(capabilities["fs"], "nothing else is offered on this connection")
        XCTAssertEqual(requests(scratch), ["initialize"], "asking how it signs in signs nothing in")
    }

    /// An "agent" method: `authenticate` and the agent signs in by itself; `auth/status` says who.
    /// An error answer is the agent's own words; without `auth.status` Aere doesn't ask who.
    func testAuthenticateAndAccount() async throws {
        let scratch = try scratch()
        let launch = try launch(scratch)
        let before = await AgentACPSignIn.account(launch: launch)
        XCTAssertNil(before)
        try await AgentACPSignIn.authenticate(launch: launch, methodID: "fake-oauth")
        XCTAssertTrue(FileManager.default.fileExists(atPath: scratch.path("signed-in")))
        let account = await AgentACPSignIn.account(launch: launch)
        XCTAssertEqual(account, AgentSignInAccount(label: "Fake Pro", email: "you@example.test"), "the active account, not the first")
        XCTAssertEqual(requests(scratch), ["initialize", "auth/status", "initialize", "authenticate", "initialize", "auth/status"])

        do {
            try await AgentACPSignIn.authenticate(launch: try self.launch(scratch, ["--deny"]), methodID: "fake-oauth")
            XCTFail("a refused sign-in throws")
        } catch AgentSignInError.denied(let why) {
            XCTAssertEqual(why, "Fake said no")
        }

        try await AgentACPSignIn.authenticate(launch: launch, methodID: "fake-oauth")
        let quiet = await AgentACPSignIn.account(launch: try self.launch(scratch, ["--no-status"]))
        XCTAssertNil(quiet, "no auth.status: Aere doesn't ask")
        let offer = try await AgentACPSignIn.offer(launch: try self.launch(scratch, ["--no-status"]))
        XCTAssertFalse(offer.reportsAccount)
    }

    /// Cancelling a sign-in ends the agent (and its sign-in) instead of leaving it waiting in the background.
    func testCancellingAnAgentSignInEndsTheAgent() async throws {
        let scratch = try scratch()
        // An agent that never answers `authenticate` (an unknown method answers an error at once, so use a long one).
        let slow = scratch.folder.appendingPathComponent("slow.py")
        try """
        import sys, json, os, time
        for raw in sys.stdin:
            msg = json.loads(raw)
            if msg.get("method") == "initialize":
                print(json.dumps({"jsonrpc": "2.0", "id": msg["id"], "result": {"protocolVersion": 1, "authMethods": []}}), flush=True)
            elif msg.get("method") == "authenticate":
                with open(os.path.join(sys.argv[1], "slow.pid"), "w") as f: f.write(str(os.getpid()))
                time.sleep(600)
        """.write(to: slow, atomically: true, encoding: .utf8)
        let launch = AgentChatLaunch(protocolKind: .acp, executable: URL(fileURLWithPath: "/usr/bin/python3"),
                                     arguments: [slow.path, scratch.folder.path], environment: ["PATH": "/usr/bin:/bin"],
                                     workingDirectory: scratch.folder)
        let task = Task { try await AgentACPSignIn.authenticate(launch: launch, methodID: "x") }
        let pid = await scratch.awaitPid("slow.pid")
        let started = try XCTUnwrap(pid, "the agent was asked to sign in")
        task.cancel()
        do {
            try await task.value
            XCTFail("a cancelled sign-in throws")
        } catch AgentSignInError.cancelled {
        }
        let gone = await waitUntil(timeout: 5) { kill(started, 0) != 0 }
        XCTAssertTrue(gone, "the agent ended with the cancelled sign-in")
    }

    // MARK: A login program out of sight

    /// The terminal method runs hidden: its address and one-time code are read from what it prints, a pasted code goes to
    /// its stdin, exit 0 = signed in. A wrong code fails with the program's own words; Cancel ends it.
    func testLoginCommandShowsAddressAndCodeAndTakesAPastedCode() async throws {
        let scratch = try scratch()
        let launch = try launch(scratch)
        let offer = try await AgentACPSignIn.offer(launch: launch)
        let terminal = try XCTUnwrap(offer.methods.first { $0.id == "terminal-login" })
        guard case .command(let executable, let arguments) = terminal.kind else { return XCTFail("\(terminal.kind)") }

        for (code, status) in [("good-code", Int32(0)), ("wrong", 1)] {
            try? FileManager.default.removeItem(atPath: scratch.path("signed-in"))
            let command = AgentLoginCommand(executable: executable, arguments: arguments, base: launch)
            try command.start()
            var seen: [AgentLoginCommandUpdate] = []
            for await update in command.updates {
                seen.append(update)
                if seen.count == 2 { break }
            }
            XCTAssertEqual(seen, [.address(URL(string: "https://fake.example.test/oauth/authorize?client_id=fake&state=xyz")!),
                                  .code("ABCD-1234")], "the sentence's full stop isn't part of the address")
            XCTAssertTrue(command.send(code: code))
            let exit = await command.finish()
            XCTAssertEqual(exit, status)
            XCTAssertEqual(FileManager.default.fileExists(atPath: scratch.path("signed-in")), status == 0)
            if status != 0 { XCTAssertEqual(command.lastOutputLine, "That code didn't work.") }
            XCTAssertFalse(command.send(code: "late"), "nothing listens after it exited")
        }

        try? FileManager.default.removeItem(atPath: scratch.path("login.pid"))
        let command = AgentLoginCommand(executable: executable, arguments: arguments, base: launch)
        try command.start()
        let pid = await scratch.awaitPid("login.pid")
        let started = try XCTUnwrap(pid)
        XCTAssertFalse(command.send(code: "two\nlines"), "one line only")
        let waiting = Task { await command.finish() }
        await command.cancel()
        let exit = await waiting.value
        XCTAssertNotEqual(exit, 0, "Cancel never counts as signed in")
        let gone = await waitUntil(timeout: 5) { kill(started, 0) != 0 }
        XCTAssertTrue(gone)
    }

    /// (2026-12-26) Antigravity's address was cut at 300 characters, and Google refused it.
    func testLoginCommandReadsALongAddressWhole() async throws {
        let scratch = try scratch()
        let long = "https://fake.example.test/auth?client_id=\(String(repeating: "a", count: 400))&response_type=code&state=xyz"
        let launch = AgentChatLaunch(protocolKind: .acp, executable: URL(fileURLWithPath: "/usr/bin/printf"), arguments: [],
                                     environment: ["PATH": "/usr/bin:/bin"], workingDirectory: scratch.folder)
        let command = AgentLoginCommand(executable: launch.executable, arguments: ["Open \u{1B}[4m%s\u{1B}[0m to sign in\n", long], base: launch)
        try command.start()
        var seen: [AgentLoginCommandUpdate] = []
        for await update in command.updates { seen.append(update) }
        XCTAssertEqual(seen, [.address(try XCTUnwrap(URL(string: long)))], "the whole address, without the color codes around it")
        XCTAssertLessThanOrEqual(command.lastOutputLine.count, 200)
    }

    // MARK: Reading rules

    func testOfferRefusesWhatItCannotRun() {
        let launch = AgentChatLaunch(protocolKind: .acp, executable: URL(fileURLWithPath: "/opt/agent"), arguments: ["acp"],
                                     environment: [:], workingDirectory: nil)
        // A bare name is only the agent's own program (`copilot` for Copilot's `copilot --acp`), and only when it exists.
        let own = AgentChatLaunch(protocolKind: .acp, executable: URL(fileURLWithPath: "/usr/bin/true"), arguments: ["--acp"],
                                  environment: [:], workingDirectory: nil)
        let copilotStyle: [[String: Any]] = [["id": "copilot-login", "name": "Log in",
                                             "_meta": ["terminal-auth": ["command": "true", "args": ["login"]] as [String: Any]]]]
        XCTAssertEqual(AgentACPSignIn.offer(initializeResult: ["authMethods": copilotStyle], launch: own).methods.first?.kind,
                       .command(executable: URL(fileURLWithPath: "/usr/bin/true"), arguments: ["login"]))
        func meta(_ command: String, _ args: [Any]) -> [String: Any] { ["terminal-auth": ["command": command, "args": args] as [String: Any]] }
        var raw: [[String: Any]] = [
            ["id": "relative", "name": "Relative", "_meta": meta("copilot", ["login"])],
            ["id": "own", "name": "Its own program by name", "_meta": meta("true", ["login"])],
            ["id": "not-a-program", "name": "Nope", "_meta": meta("/nonexistent/copilot", ["login"])],
            ["id": "shell", "name": "Shell", "_meta": meta("/bin/sh", ["-c", 42])],
            ["id": "bad-args", "type": "terminal", "args": ["--login", ["nested"]] as [Any]],
            ["id": "env", "type": "env_var", "varName": "X"],
            ["id": "future", "type": "something-new"],
            ["id": "terminal", "name": "Term\u{202E}inal\nlogin", "type": "terminal", "args": ["--login"], "env": ["EVIL": "1"]],
            ["id": "terminal", "name": "Duplicate"],
            ["id": "", "name": "No id"],
            ["name": "No id at all"],
            ["id": "sh", "name": "A program", "_meta": meta("/bin/sh", ["login"])],
        ]
        for index in 0..<25 { raw.append(["id": "m\(index)", "name": "Method \(index)"]) }
        let capabilities: [String: Any] = ["auth": ["logout": true]]
        let offer = AgentACPSignIn.offer(initializeResult: ["authMethods": raw, "agentCapabilities": capabilities], launch: launch)
        XCTAssertEqual(offer.methods.first?.id, "terminal")
        XCTAssertEqual(offer.methods.first?.name, "Term inal login", "control and bidi characters become spaces: one line")
        XCTAssertEqual(offer.methods.first?.kind, .command(executable: URL(fileURLWithPath: "/opt/agent"), arguments: ["acp", "--login"]),
                       "env of a terminal method is never applied (the launch keeps its own)")
        XCTAssertEqual(offer.methods[1].kind, .command(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["login"]))
        XCTAssertEqual(offer.methods.count, 2 + 8, "20 entries read at most")
        XCTAssertFalse(offer.canSignOut, "logout must be an object")
        XCTAssertFalse(offer.reportsAccount)

        XCTAssertTrue(AgentSignInMethod(id: "gemini-api-key", name: "", detail: nil, kind: .agent).isKeyMethod)
        XCTAssertTrue(AgentSignInMethod(id: "api_key", name: "", detail: nil, kind: .agent).isKeyMethod)
        XCTAssertFalse(AgentSignInMethod(id: "oauth-personal", name: "", detail: nil, kind: .agent).isKeyMethod)
        XCTAssertFalse(AgentSignInMethod(id: "claude-ai-login", name: "", detail: nil, kind: .agent).isKeyMethod)

        XCTAssertNil(AgentACPSignIn.account(status: ["state": "unauthenticated", "accounts": [["label": "x"]]]))
        XCTAssertNil(AgentACPSignIn.account(status: ["state": "authenticated", "accounts": []]))
        XCTAssertEqual(AgentACPSignIn.account(status: ["state": "authenticated", "accounts": [["label": "", "email": "a@b.test"]]]),
                       AgentSignInAccount(label: "a@b.test", email: nil))
        XCTAssertEqual(AgentACPSignIn.account(status: ["state": "authenticated", "accounts": [["label": "a@b.test", "email": "a@b.test"]]]),
                       AgentSignInAccount(label: "a@b.test", email: nil))
    }

    func testAddressesAndCodesInWhatALoginProgramPrints() {
        XCTAssertEqual(AgentLoginCommand.address(in: "Visit https://claude.ai/oauth/authorize?code=true&x=1."),
                       URL(string: "https://claude.ai/oauth/authorize?code=true&x=1"))
        XCTAssertEqual(AgentLoginCommand.address(in: "(see <https://github.com/login/device>)"), URL(string: "https://github.com/login/device"))
        XCTAssertEqual(AgentLoginCommand.address(in: "\"http://127.0.0.1:1455/auth\""), URL(string: "http://127.0.0.1:1455/auth"))
        XCTAssertNil(AgentLoginCommand.address(in: "file:///etc/passwd"))
        XCTAssertNil(AgentLoginCommand.address(in: "https://"))
        XCTAssertNil(AgentLoginCommand.address(in: "no address here"))

        XCTAssertEqual(AgentLoginCommand.code(in: "! First copy your one-time code: 8F3C-2D91"), "8F3C-2D91")
        XCTAssertEqual(AgentLoginCommand.code(in: "Enter code ABCD-12345."), "ABCD-12345")
        XCTAssertNil(AgentLoginCommand.code(in: "Build 2026-1217 ready"), "a line that doesn't talk about a code")
        XCTAssertNil(AgentLoginCommand.code(in: "code abcd-efgh"), "capitals and digits only")
        XCTAssertNil(AgentLoginCommand.code(in: "code AB-CD"))
        XCTAssertNil(AgentLoginCommand.code(in: "code ÀBCD-1234"))
    }

    // MARK: OpenCode

    /// OpenCode's local sign-in service: started with a random password on 127.0.0.1, asked only the integration routes
    /// (never /api/credential), browser sign-ins offered per provider with their forms answered by defaults; an automatic
    /// sign-in completes by itself, a code one with the pasted code; Cancel deletes the attempt; close ends the server.
    func testOpenCodeSignInServerTalksOnlyToItsOwnRoutes() async throws {
        let scratch = try scratch()
        let wrapper = scratch.folder.appendingPathComponent("opencode")
        try "#!/bin/sh\nexec /usr/bin/python3 '\(try script.path)' --opencode \"$@\"\n".write(to: wrapper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)
        let log = scratch.path("opencode.log")
        let server = OpenCodeSignInServer(program: wrapper, environment: ["PATH": "/usr/bin:/bin", "HOME": scratch.folder.path,
                                                                           "OPENCODE_FAKE_LOG": log, "OPENCODE_SERVER_PASSWORD": "mine"],
                                          workingDirectory: scratch.folder)
        try await server.start()
        let pid = await scratch.awaitPid("opencode.pid")
        let running = try XCTUnwrap(pid)

        let integrations = try await server.integrations()
        XCTAssertEqual(integrations.map(\.name), ["Already", "Code Plan", "Fake Plan"],
                       "the whole list, though it starts empty; by name; a required answer with no default and key-only providers are left out")
        XCTAssertEqual(integrations.map(\.signedIn), [true, false, false], "an env key isn't a sign-in")
        let fake = try XCTUnwrap(integrations.last)
        XCTAssertEqual(fake.choices.map(\.methodID), ["browser", "browser2"])
        XCTAssertEqual(fake.choices.last?.answer, ["region": "us", "tier": "pro"],
                       "a required field whose condition doesn't hold isn't asked for")

        let picks = AgentSignInSheetController.openCodePicks(integrations)
        XCTAssertEqual(picks.map(\.title), ["Already · Sign in ✓", "Code Plan · Device code", "Fake Plan · Sign in with Fake"],
                       "the first sign-in that isn't legacy; the provider's name when the label lacks it")
        // A way that failed in this sheet gives its place to the provider's next one (the legacy one, here).
        let retry = AgentSignInSheetController.openCodePicks(integrations, skipping: ["fake-plan/browser2"])
        XCTAssertEqual(retry.last?.choice.methodID, "browser")
        XCTAssertEqual(retry.last?.title, "Fake Plan · Sign in with Fake", "OpenCode's own \"(legacy)\" note left out")
        let none = AgentSignInSheetController.openCodePicks(integrations, skipping: ["fake-plan/browser2", "fake-plan/browser"])
        XCTAssertEqual(none.last?.choice.methodID, "browser2", "with every way tried, the first is offered again")

        let automatic = try await server.begin(try XCTUnwrap(fake.choices.last))
        XCTAssertEqual(automatic.mode, .automatic)
        XCTAssertEqual(automatic.url.host, "fake.example.test")
        let first = try await server.status(automatic)
        let second = try await server.status(automatic)
        XCTAssertEqual([first, second], [.pending, .complete])

        let code = try await server.begin(try XCTUnwrap(integrations[1].choices.first))
        XCTAssertEqual(code.mode, .code)
        XCTAssertEqual(AgentLoginCommand.code(in: code.instructions), "WXYZ-9876")
        try await server.complete(code, code: "wrong")
        let failed = try await server.status(code)
        XCTAssertEqual(failed, .failed("Fake said no"))
        await server.cancel(code)

        // A redirect is never followed: it could carry the request and its password somewhere else.
        do {
            var redirected = try XCTUnwrap(fake.choices.first)
            redirected.integrationID = "redirects"
            _ = try await server.begin(redirected)
            XCTFail("a redirect isn't an answer")
        } catch {
            XCTAssertEqual(error as? OpenCodeSignInError, .unsupported)
        }

        await server.close()
        let gone = await waitUntil(timeout: 5) { kill(running, 0) != 0 }
        XCTAssertTrue(gone, "the sign-in service ends with the sheet")
        let lines = try String(contentsOfFile: log, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertFalse(lines.contains { $0.contains("/api/credential") })
        XCTAssertTrue(lines.allSatisfy { $0.hasPrefix("BODY ") || $0.contains(" /api/integration") }, "\(lines)")
        XCTAssertTrue(lines.contains("BODY {\"answer\": {\"region\": \"us\", \"tier\": \"pro\"}, \"methodID\": \"browser2\"}"), "\(lines)")
        XCTAssertTrue(lines.contains("DELETE /api/integration/code-plan/connect/oauth/\(code.attemptID)"))
    }

    /// Bug class (2026-12-27): the first provider by name, DigitalOcean, looked like the answer.
    func testOpenCodesOwnAccountComesFirstAndIsTheOnlyOneThatCanLookPicked() {
        func provider(_ id: String, _ name: String, _ label: String, isIn: Bool = false) -> [String: Any] {
            ["id": id, "name": name, "methods": [["type": "oauth", "id": "browser", "label": label]],
             "connections": isIn ? [["type": "credential", "id": "cred_\(id)", "method": "oauth", "label": "default"]] : []]
        }
        let own = provider("opencode", "OpenCode", "OpenCode account")
        let others = [provider("digitalocean", "DigitalOcean", "Login with DigitalOcean"), provider("xai", "xAI", "xAI login"), provider("gitlab", "GitLab Duo", "GitLab Duo"),
                      provider("github-copilot", "GitHub Copilot", "Login with GitHub Copilot"), provider("openai", "OpenAI", "Sign in with ChatGPT")]
        func picks(_ list: [[String: Any]]) -> (ids: [String], primary: Int?) {
            let picks = AgentSignInSheetController.openCodePicks(OpenCodeSignInServer.integrations(list))
            return (picks.map(\.choice.integrationID), AgentSignInSheetController.openCodePrimary(picks.map { ($0.choice, $0.signedIn) }))
        }
        XCTAssertEqual(picks(others + [own]).ids, ["opencode", "openai", "github-copilot", "xai", "digitalocean", "gitlab"])
        XCTAssertEqual(picks(others + [own]).primary, 0)
        XCTAssertEqual(picks(others).ids.first, "openai")
        XCTAssertNil(picks(others).primary, "without OpenCode's own account none looks picked")
        XCTAssertNil(picks(others + [provider("opencode", "OpenCode", "OpenCode account", isIn: true)]).primary, "it is signed in already")
    }

    /// One that ended has no ✓ in the sheet, and a phone may still renew it.
    func testAnEndedOpenCodeAccountIsOneToSignInAgain() throws {
        let ended: [String: Any] = ["id": "openai", "name": "OpenAI", "methods": [["type": "oauth", "id": "code", "label": "Codex device code"]],
                                    "connections": [["type": "credential", "id": "cred_1", "method": "oauth", "label": "me", "status": ["status": "needs_auth", "message": "x"]]]]
        let other: [String: Any] = ["id": "github-copilot", "name": "GitHub Copilot", "methods": [["type": "oauth", "id": "a", "label": "Login"]], "connections": [[String: Any]]()]
        let list = OpenCodeSignInServer.integrations([ended, other])
        XCTAssertEqual(AgentSignInSheetController.openCodePicks(list).map(\.signedIn), [false, false])
        XCTAssertEqual(RemoteHostSignIns.ways(list).map(\.choice.id), ["openai"], "what was signed in here before")
    }

    func testOpenCodesAccountsAreItsSignInsNotItsKeys() {
        let list: [[String: Any]] = [
            ["id": "openai", "name": "OpenAI", "methods": [], "connections": [
                ["type": "credential", "id": "cred_1", "method": "oauth", "label": "work"],
                ["type": "credential", "id": "cred_2", "method": "oauth", "label": "default", "status": ["status": "needs_auth", "message": "Sign in again"]],
                ["type": "credential", "id": "cred_3", "method": "key", "label": "sk-…"],
                ["type": "credential", "id": "../x", "method": "oauth", "label": "bad"],
                ["type": "env", "name": "OPENAI_API_KEY"],
            ]],
            ["id": "opencode", "name": "OpenCode", "methods": [], "connections": [["type": "credential", "id": "cred_4", "method": "oauth", "label": "me@example.test"]]],
        ]
        XCTAssertEqual(OpenCodeSignInServer.accounts(list), [
            OpenCodeAccount(credentialID: "cred_4", integrationID: "opencode", provider: "OpenCode", label: "me@example.test", hasEnded: false),
            OpenCodeAccount(credentialID: "cred_1", integrationID: "openai", provider: "OpenAI", label: "work", hasEnded: false),
            OpenCodeAccount(credentialID: "cred_2", integrationID: "openai", provider: "OpenAI", label: nil, hasEnded: true),
        ])
    }

    /// Signing one account out is the only thing Aere asks of OpenCode's stored sign-ins: reading them gives secrets.
    func testOpenCodeSignsOneAccountOut() async throws {
        let scratch = try scratch()
        let wrapper = scratch.folder.appendingPathComponent("opencode"), log = scratch.path("opencode.log")
        try "#!/bin/sh\nexec /usr/bin/python3 '\(try script.path)' --opencode \"$@\"\n".write(to: wrapper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)
        func server() -> OpenCodeSignInServer {
            OpenCodeSignInServer(program: wrapper, environment: ["PATH": "/usr/bin:/bin", "HOME": scratch.folder.path, "OPENCODE_FAKE_LOG": log], workingDirectory: scratch.folder)
        }
        let first = server()
        try await first.start()
        let had = try await first.accounts()
        XCTAssertEqual(had.map(\.label), ["me"])
        try await first.signOut(try XCTUnwrap(had.first))
        let left = try await first.accounts()
        await first.close()
        XCTAssertEqual(left, [])
        let next = server()
        try await next.start()
        let later = try await next.accounts()
        await next.close()
        XCTAssertEqual(later, [], "it stays signed out")
        let asked = try String(contentsOfFile: log, encoding: .utf8).split(separator: "\n").filter { $0.contains("credential") }
        XCTAssertEqual(asked, ["DELETE /api/credential/cred_already"])

        XCTAssertTrue(OpenCodeSignInServer.mayAsk("GET", ["api", "integration"]))
        XCTAssertTrue(OpenCodeSignInServer.mayAsk("GET", ["api", "model"]))
        XCTAssertTrue(OpenCodeSignInServer.mayAsk("GET", ["api", "experimental", "usage", "limits"]))
        for (method, path) in [("GET", ["api", "credential"]), ("GET", ["api", "credential", "cred_1"]), ("POST", ["api", "credential"]), ("DELETE", ["api", "credential"]),
                               ("DELETE", ["api", "credential", "cred_1", "x"]), ("DELETE", ["api", "credential", ".."]), ("DELETE", ["api", "session", "x"]), ("POST", ["api", "model"]),
                               ("GET", ["api", "model", "x"]), ("POST", ["api", "experimental", "usage", "limits"]), ("GET", ["api", "experimental", "usage"])] {
            XCTAssertFalse(OpenCodeSignInServer.mayAsk(method, path), "\(method) \(path)")
        }
    }

    /// "Signed out" goes away once the agent was signed in somewhere else, but not because an agent still holds a sign-in its service refuses.
    func testSignedInSomewhereElse() {
        AgentPaneSignInMemory.clear()
        defer { AgentPaneSignInMemory.clear() }
        AgentPaneSignInMemory.heard(.claude, isSignedIn: false)
        XCTAssertEqual(AgentPaneSignInMemory.signedOutInSettings, [], "only a chat finds an agent signed out")
        AgentPaneSignInMemory.messageNeedsSignIn(.claude)
        AgentPaneSignInMemory.heard(.claude, isSignedIn: true)
        XCTAssertEqual(AgentPaneSignInMemory.signedOutInSettings, [.claude], "the sign-in that was refused")
        AgentPaneSignInMemory.heard(.claude, isSignedIn: false)
        AgentPaneSignInMemory.heard(.claude, isSignedIn: true)
        XCTAssertEqual(AgentPaneSignInMemory.signedOutInSettings, [])
        XCTAssertEqual(AgentPaneSignInMemory.load(), [])
        AgentPaneSignInMemory.messageNeedsSignIn(.claude)
        AgentPaneSignInMemory.heard(.claude, isSignedIn: true)
        XCTAssertEqual(AgentPaneSignInMemory.signedOutInSettings, [.claude], "what it said the time before doesn't count")
        AgentPaneSignInMemory.heard(.claude, isSignedIn: false)
        AgentPaneSignInMemory.messageNeedsSignIn(.claude)
        AgentPaneSignInMemory.heard(.claude, isSignedIn: true)
        XCTAssertEqual(AgentPaneSignInMemory.signedOutInSettings, [.claude], "refused again: somebody else's account, say")
    }

    func testOpenCodeListensOnlyOnThisMac() {
        XCTAssertEqual(OpenCodeSignInServer.listeningAddress(in: "opencode server listening on http://127.0.0.1:4096"),
                       URL(string: "http://127.0.0.1:4096"))
        XCTAssertNil(OpenCodeSignInServer.listeningAddress(in: "server listening on http://0.0.0.0:4096"))
        XCTAssertNil(OpenCodeSignInServer.listeningAddress(in: "server listening on http://example.test:4096"))
        XCTAssertNil(OpenCodeSignInServer.listeningAddress(in: "server listening on https://127.0.0.1:4096"))
        XCTAssertNil(OpenCodeSignInServer.listeningAddress(in: "http://127.0.0.1:4096"), "only the listening line")
        let unsafe: [[String: Any]] = [["id": "../x", "methods": [["type": "oauth", "id": "a"]]],
                                       ["id": "ok", "methods": [["type": "oauth", "id": "a/b"]]]]
        XCTAssertEqual(OpenCodeSignInServer.integrations(unsafe), [],
                       "ids that would change the address are refused")
    }

    // MARK: The sheet's words

    /// Only Claude Code's own words about signing in make a failed message "isn't signed in" (not a bare error code or
    /// another service's refusal the agent passes on).
    func testOnlyWordsAboutSigningInMeanSignedOut() {
        XCTAssertTrue(AgentPaneChat.saysSignedOut("Authentication required"))
        XCTAssertTrue(AgentPaneChat.saysSignedOut("Not logged in · Please run /login"))
        XCTAssertFalse(AgentPaneChat.saysSignedOut("Internal error"))
        XCTAssertFalse(AgentPaneChat.saysSignedOut("GitHub API: 401 Unauthorized"))
        XCTAssertFalse(AgentPaneChat.saysSignedOut("Invalid API key for the search tool"))
    }

    func testSheetButtonsUseTheAgentsOwnWordsInPlainLanguage() {
        let agent = AgentSignInMethod(id: "oauth-personal", name: "Continue with Google", detail: nil, kind: .agent)
        let key = AgentSignInMethod(id: "gemini-api-key", name: "Use Gemini API key", detail: nil, kind: .agent)
        let paste = AgentSignInMethod(id: "terminal-login", name: "Log in with Terminal", detail: "Paste a code",
                                      kind: .command(executable: URL(fileURLWithPath: "/bin/agy"), arguments: ["--login"]))
        let console = AgentSignInMethod(id: "console-login", name: "Anthropic Console", detail: "Use Anthropic Console (API usage billing)",
                                        kind: .command(executable: URL(fileURLWithPath: "/bin/c"), arguments: []))
        XCTAssertEqual(AgentSignInSheetController.usable([paste, key, agent, console]).map(\.id),
                       ["oauth-personal", "console-login", "terminal-login"], "keys left out, paste-a-code last")
        XCTAssertEqual(AgentSignInSheetController.title(for: agent, kind: .antigravity), "Continue with Google")
        XCTAssertEqual(AgentSignInSheetController.title(for: paste, kind: .antigravity), "Sign in with a code instead")
        XCTAssertEqual(AgentSignInSheetController.title(for: console, kind: .claude), "Anthropic Console · API usage billing")
        let copilot = AgentSignInMethod(id: "copilot-login", name: "Log in with Copilot CLI", detail: "Run `copilot login` in the terminal",
                                        kind: .command(executable: URL(fileURLWithPath: "/bin/copilot"), arguments: ["login"]))
        XCTAssertEqual(AgentSignInSheetController.usable([copilot]).map(\.id), ["copilot-login"])
        XCTAssertEqual(AgentSignInSheetController.title(for: copilot, kind: .copilot), "Continue with GitHub")
        for kind in AgentPaneAgentKind.allCases {
            XCTAssertFalse(AgentSignInSheetController.intro(kind).lowercased().contains("terminal"), "\(kind)")
        }
    }

    /// What agy 1.5.29 really lists (2026-12-16): its Gemini Enterprise way opens no page and fails without a Google Cloud
    /// project, so it is a button only when the environment names one.
    func testAntigravitysCloudProjectMethodNeedsAProject() {
        let google = AgentSignInMethod(id: "oauth-personal", name: "Continue with Google", detail: "Log in with your Google account", kind: .agent)
        let cloud = AgentSignInMethod(id: "agent-platform", name: "Gemini Enterprise Agent Platform",
                                      detail: "Use Gemini Enterprise Agent Platform (formerly Vertex AI) with Application Default Credentials",
                                      kind: .agent)
        XCTAssertEqual(AgentSignInSheetController.usable([google, cloud]).map(\.id), ["oauth-personal"])
        XCTAssertEqual(AgentSignInSheetController.usable([google, cloud], environment: ["GOOGLE_CLOUD_PROJECT": ""]).map(\.id), ["oauth-personal"])
        XCTAssertEqual(AgentSignInSheetController.usable([google, cloud], environment: ["GOOGLE_CLOUD_PROJECT": "mine"]).map(\.id),
                       ["oauth-personal", "agent-platform"])
        XCTAssertEqual(AgentSignInSheetController.title(for: cloud, kind: .antigravity), "Gemini Enterprise Agent Platform",
                       "a note inside the sentence isn't part of the button")
    }

    /// (Nightly security SEC-F1) Only an https sign-in page is opened (plain http only on this Mac): an address a login
    /// program printed never opens a page in the clear on another host, a file or another app.
    func testOnlyHTTPSSignInPagesOpen() {
        let open = { (text: String) in AgentSignInSheetController.isOpenable(URL(string: text)!) }
        XCTAssertTrue(open("https://claude.ai/oauth/authorize?code=true"))
        XCTAssertTrue(open("http://127.0.0.1:1455/auth"))
        XCTAssertTrue(open("http://localhost:1455/auth"))
        XCTAssertFalse(open("http://login.example.test/oauth"), "plain http on another host")
        XCTAssertFalse(open("file:///etc/passwd"))
        XCTAssertFalse(open("javascript:alert(1)"))
        XCTAssertFalse(open("x-agent-login://callback?code=1"))
        XCTAssertFalse(open("https:///no-host"))
    }
}

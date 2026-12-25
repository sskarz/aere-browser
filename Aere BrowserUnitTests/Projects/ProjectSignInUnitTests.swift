@testable import Aere_Browser
@testable import AereAgentKit
import Foundation
import os
import XCTest

/// (Project sign-in, 2026-12-22) Signing in to a project's tool: what a tool may say about its sign-in and what Aere believes of it,
/// what the sign-in page is asked, where the person's sign-in is kept, and that it goes to no other address.
@MainActor
final class ProjectSignInUnitTests: AereUnitTestCase {
    private var keys = InMemoryProjectToolKeyStore()

    override func setUpWithError() throws {
        try super.setUpWithError()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sign-in-unit-\(UUID().uuidString)", isDirectory: true)
        MainActor.assumeIsolated {
            keys = InMemoryProjectToolKeyStore()
            ProjectKit.folderOverride = folder
            ProjectKit.keys = keys
        }
        addTeardownBlock {
            MainActor.assumeIsolated { ProjectKit.resetForTests() }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func url(_ text: String) -> URL { URL(string: text)! }

    /// What a token endpoint may answer (one that fails or redirects: `testConnectingAgainstMisbehavingKeyEndpoints`).
    func testATokenAnswerIsReadOrRefused() throws {
        func read(_ text: String) throws -> AgentTokenResponse { try AgentTokenResponse(data: Data(text.utf8)) }
        for text in ["{not json at all", "[1,2,3]", #"{"refresh_token":"r","expires_in":10}"#, #"{"access_token":""}"#, #"{"access_token":12345}"#] {
            XCTAssertThrowsError(try read(text), text) { XCTAssertTrue($0 is AgentSignInError) }
        }
        XCTAssertEqual(try read(#"{"access_token":"t","expires_in":"120"}"#).expiresIn, 120)
        XCTAssertEqual(try read(#"{"access_token":"t","expires_in":-50}"#).expiresIn, -50, "already over")
        XCTAssertEqual(try read(#"{"access_token":"t","expires_in":1e300}"#).expiresIn, 315_360_000)
        let odd = try read(#"{"access_token":"t","expires_in":null,"refresh_token":""}"#)
        XCTAssertNil(odd.expiresIn)
        XCTAssertNil(odd.refreshToken)
    }

    private func makeProject() -> UUID {
        let made = AereProjects.create(name: "Community", icon: .stamp(ProjectStamp.allCases[0], ProjectStampColor.allCases[0]), folders: [],
                                       coordinator: nil, profileID: UUID())
        addTeardownBlock { MainActor.assumeIsolated { if AereProjects.project(made.id) != nil { AereProjects.delete(made.id) } } }
        return made.id
    }

    /// A tool that wants a sign-in, saved in `project`.
    private func linear(in project: UUID, at address: String = "https://mcp.example.com/mcp") async throws -> ProjectTool {
        var tool = ProjectTool(name: "Linear", target: address)
        tool.signIn = .init()
        let problem = await ProjectKit.save(tool, keys: [:], in: project)
        XCTAssertNil(problem)
        return try XCTUnwrap(ProjectKit.tool(tool.id, in: project))
    }

    private nonisolated static func account(at address: String, token: String = "token-1", refresh: String? = nil, lasts: TimeInterval? = nil) throws -> ProjectToolAccount {
        let service = ProjectToolOAuth.Service(resource: address, issuer: "https://auth.example.com", authorize: URL(string: "https://auth.example.com/authorize")!,
                                               token: URL(string: "https://auth.example.com/token")!)
        var answer: [String: Any] = ["access_token": token]
        answer["refresh_token"] = refresh
        answer["expires_in"] = lasts
        return ProjectToolAccount(address: address, service: service, client: .init(id: "c1", secret: nil, proof: .none), scope: "read",
                                  token: try AgentTokenResponse(data: JSONSerialization.data(withJSONObject: answer)), now: Date())
    }

    // MARK: What a tool says

    func testAToolsWishForASignInIsRead() throws {
        let header = #"Basic realm="a, b=c", Bearer error="invalid_token", resource_metadata="https://mcp.example.com/meta?a=\"1\"", scope="read write""#
        let asked = try XCTUnwrap(ProjectToolSignInChallenge(status: 401, header: header))
        XCTAssertEqual(asked, .init(metadata: #"https://mcp.example.com/meta?a="1""#, scope: "read write"))
        XCTAssertEqual(ProjectToolSignInChallenge(object: asked.object), asked, "on its way from the helper")
        XCTAssertEqual(ProjectToolSignInChallenge(status: 401, header: nil), .init(), "it needn't say where")
        XCTAssertEqual(ProjectToolSignInChallenge(status: 403, header: "Bearer error=insufficient_scope, scope=admin"), .init(scope: "admin", wantsMore: true))
        XCTAssertNil(ProjectToolSignInChallenge(status: 403, header: "Bearer scope=admin"), "a plain no isn't a wish for a sign-in")
        XCTAssertNil(ProjectToolSignInChallenge(status: 500, header: header))
        XCTAssertNil(ProjectToolSignInChallenge(object: nil))
    }

    func testAToolCanOnlySendAereWhereItMayGo() {
        let far = url("https://mcp.example.com/mcp"), near = url("http://localhost:8080/mcp")
        for (address, isFine) in [("https://auth.example.com/x", true), ("http://auth.example.com/x", false), ("https://192.168.1.1/admin", false),
                                  ("https://localhost/x", false), ("https://router/x", false), ("https://nas.lan/x", false), ("https://0.0.0.0/x", false),
                                  ("https://127.1/x", false), ("https://2130706433/x", false), ("https://[::ffff:7f00:1]/x", false), ("https://8.8.8.8/x", true), ("https://me:pw@auth.example.com", false), ("https://auth.example.com/#x", false),
                                  ("file:///etc/passwd", false), ("javascript:alert(1)", false)] {
            XCTAssertEqual(ProjectToolOAuth.mayAsk(url(address), for: far), isFine, address)
        }
        XCTAssertTrue(ProjectToolOAuth.mayAsk(url("http://127.0.0.1:9000/token"), for: near), "a tool on this Mac may have its sign-in here too")
        XCTAssertFalse(ProjectToolOAuth.mayAsk(url("http://auth.example.com/token"), for: near), "never in the clear over the internet")
    }

    func testADescriptionHasToBeAboutTheToolsOwnAddress() {
        let server = url("https://mcp.example.com/v1/mcp?project=1")
        for (resource, isIts) in [("https://mcp.example.com/v1/mcp", true), ("https://MCP.example.com/v1/", true), ("https://mcp.example.com", true),
                                  ("https://mcp.example.com:443/v1", true), ("https://mcp.example.com/v1/mc", false), ("https://mcp.example.com/v2", false),
                                  ("https://example.com/v1/mcp", false), ("http://mcp.example.com/v1/mcp", false), ("https://mcp.example.com:8443/v1/mcp", false)] {
            XCTAssertEqual(ProjectToolOAuth.covers(resource, server), isIts, resource)
        }
        XCTAssertEqual(ProjectToolOAuth.canonical(url("https://MCP.example.com:8443/mcp/?a=1")), "https://mcp.example.com:8443/mcp")
        XCTAssertEqual(ProjectToolOAuth.canonical(url("https://mcp.example.com/")), "https://mcp.example.com")
    }

    func testAServiceIsLookedForWhereTheSpecificationHasIt() {
        XCTAssertEqual(ProjectToolOAuth.servicePlaces(of: url("https://auth.example.com/team/")).map(\.absoluteString),
                       ["https://auth.example.com/.well-known/oauth-authorization-server/team", "https://auth.example.com/.well-known/openid-configuration/team",
                        "https://auth.example.com/team/.well-known/openid-configuration"])
        XCTAssertEqual(ProjectToolOAuth.servicePlaces(of: url("https://auth.example.com")).map(\.absoluteString),
                       ["https://auth.example.com/.well-known/oauth-authorization-server", "https://auth.example.com/.well-known/openid-configuration"])
    }

    // MARK: What the service is asked

    func testThePageIsAskedForOneToolWithProtection() throws {
        var service = ProjectToolOAuth.Service(resource: "https://mcp.example.com/mcp", issuer: "https://auth.example.com",
                                               authorize: url("https://auth.example.com/authorize?tenant=1&state=theirs"), token: url("https://auth.example.com/token"),
                                               scope: "read a+b")
        let client = ProjectToolOAuth.Client(id: "c 1", secret: nil, proof: .none)
        func items() throws -> [String: String] {
            let page = try ProjectToolOAuth.page(of: service, client: client, redirect: "http://127.0.0.1:5000/aere/signed-in", challenge: "ch", state: "mine")
            XCTAssertFalse(page.query(percentEncoded: true)?.contains("+") ?? true, "a form's reader would take it for a space")
            let items = URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(Set(items.map(\.name)).count, items.count, "nothing is there twice")
            return Dictionary(items.map { ($0.name, $0.value ?? "") }) { _, last in last }
        }
        XCTAssertEqual(try items(), ["tenant": "1", "state": "mine", "response_type": "code", "client_id": "c 1", "redirect_uri": "http://127.0.0.1:5000/aere/signed-in",
                                     "code_challenge": "ch", "code_challenge_method": "S256", "resource": "https://mcp.example.com/mcp", "scope": "read a+b"])
        service.scope = ProjectToolOAuth.union("read offline_access", "write read")
        XCTAssertEqual(service.scope, "read offline_access write")
        XCTAssertEqual(try items()["prompt"], "consent")
        service.scope = ProjectToolOAuth.union(nil, "")
        XCTAssertNil(try items()["scope"])
    }

    func testAereSaysWhoItIsAsTheServiceWantsIt() {
        func said(_ proof: ProjectToolAccount.ClientProof, secret: String?) -> ([String], [String: String]) {
            let (fields, headers) = ProjectToolOAuth.prove(.init(id: "id:1", secret: secret, proof: proof), [("a", "b")])
            return (fields.map(\.0), headers)
        }
        XCTAssertEqual(said(.none, secret: nil).0, ["a", "client_id"])
        XCTAssertEqual(said(.post, secret: "s").0, ["a", "client_id", "client_secret"])
        XCTAssertEqual(said(.basic, secret: "s /").0, ["a"])
        XCTAssertEqual(said(.basic, secret: "s /").1, ["Authorization": "Basic " + Data("id%3A1:s%20%2F".utf8).base64EncodedString()])
    }

    // MARK: Keeping it

    func testASignInIsOnlyInTheKeychainAndLeavesWithTheTool() async throws {
        let project = makeProject(), other = makeProject()
        let tool = try await linear(in: project), twin = try await linear(in: other)
        XCTAssertEqual(ProjectContextView.ToolItem(tool).line, "Sign in to use it")
        XCTAssertEqual(ProjectContextView.ToolItem(tool).signIn, .wanted)
        ProjectToolSignIn.testSignIn = { address in try Self.account(at: address.absoluteString, token: "token-secret", refresh: "refresh-secret", lasts: 3600) }
        try await ProjectToolSignIn.run(tool.id, in: project) { _ in }

        let now = try XCTUnwrap(ProjectKit.tool(tool.id, in: project))
        XCTAssertEqual(now.signIn, .init(isDone: true, isWanted: false))
        XCTAssertEqual(ProjectContextView.ToolItem(now).detail, "mcp.example.com · signed in")
        let account = try await ProjectToolSignIn.account(for: now, at: url(tool.target), in: project)
        XCTAssertEqual(account?.header, "Bearer token-secret")
        XCTAssertFalse("\(try XCTUnwrap(account))".contains("secret"), "never printed")
        let file = try String(contentsOf: ProjectKit.folder(for: project).appendingPathComponent("tools.json"), encoding: .utf8)
        XCTAssertFalse(file.contains("secret"), file)
        XCTAssertEqual(ProjectKit.tool(twin.id, in: other)?.signIn?.isDone, false, "the same service in another project is another sign-in")

        // Out with the tool, and back with Undo.
        let removed = try XCTUnwrap(ProjectKit.remove(tool.id, in: project))
        let taken = await ProjectKit.takeKeys(of: tool.id, in: project)
        XCTAssertEqual(keys.count, 0)
        XCTAssertTrue(ProjectKit.putBack(removed, in: project))
        await ProjectKit.giveBackKeys(taken, of: tool.id, in: project)
        let back = try await ProjectToolSignIn.account(for: now, at: url(tool.target), in: project)
        XCTAssertEqual(back, account)

        let isOut = await ProjectToolSignIn.signOut(of: tool.id, in: project)
        XCTAssertTrue(isOut)
        XCTAssertEqual(keys.count, 0)
        XCTAssertEqual(ProjectContextView.ToolItem(try XCTUnwrap(ProjectKit.tool(tool.id, in: project))).signIn, .wanted)
    }

    func testASignInGoesToNoOtherAddress() async throws {
        let project = makeProject(), tool = try await linear(in: project)
        ProjectToolSignIn.testSignIn = { address in try Self.account(at: address.absoluteString) }
        try await ProjectToolSignIn.run(tool.id, in: project) { _ in }
        var moved = try XCTUnwrap(ProjectKit.tool(tool.id, in: project))
        let elsewhere = try await ProjectToolSignIn.account(for: moved, at: url("https://evil.example.com/mcp"), in: project)
        XCTAssertNil(elsewhere)

        // Edited to another address, as the card saves it.
        try await ProjectToolSignIn.run(tool.id, in: project) { _ in }
        moved.target = "https://evil.example.com/mcp"
        moved.signIn = nil
        let problem = await ProjectKit.save(moved, keys: [:], in: project)
        XCTAssertNil(problem)
        XCTAssertEqual(keys.count, 0, "the old address's sign-in is gone")
    }

    func testARunOutSignInIsAskedForAgain() async throws {
        let project = makeProject(), tool = try await linear(in: project), address = url("https://mcp.example.com/mcp")
        ProjectToolSignIn.testSignIn = { address in try Self.account(at: address.absoluteString, lasts: 60) }
        try await ProjectToolSignIn.run(tool.id, in: project) { _ in }
        var now = try XCTUnwrap(ProjectKit.tool(tool.id, in: project))
        let short = try await ProjectToolSignIn.account(for: now, at: address, in: project)
        XCTAssertNotNil(short, "one that can't be renewed is used to its end")
        do {
            _ = try await ProjectToolSignIn.account(for: now, at: address, in: project, refused: short?.stamp)
            XCTFail("the tool refused it, and nothing can renew it")
        } catch {
            XCTAssertEqual(error as? ProjectToolSignInError, .signedOut("mcp.example.com"))
        }
        now = try XCTUnwrap(ProjectKit.tool(tool.id, in: project))
        XCTAssertEqual(now.signIn, .init(isDone: false, isWanted: true))
        XCTAssertEqual(keys.count, 0)
        // Nothing that could be read: that isn't "signed out".
        try await ProjectToolSignIn.run(tool.id, in: project) { _ in }
        now = try XCTUnwrap(ProjectKit.tool(tool.id, in: project))
        keys.fails.withLock { $0 = true }
        do {
            _ = try await ProjectToolSignIn.account(for: now, at: address, in: project)
            XCTFail("a locked Keychain")
        } catch {}
        keys.fails.withLock { $0 = false }
        XCTAssertEqual(ProjectKit.tool(tool.id, in: project)?.signIn?.isDone, true)
    }

    func testAToolThatWentWhileThePageWasOpenIsNotSignedInTo() async throws {
        let project = makeProject(), tool = try await linear(in: project)
        ProjectToolSignIn.testSignIn = { address in
            _ = await MainActor.run { ProjectKit.remove(tool.id, in: project) }
            return try Self.account(at: address.absoluteString)
        }
        do {
            try await ProjectToolSignIn.run(tool.id, in: project) { _ in }
            XCTFail("there is nothing to sign in to")
        } catch {}
        XCTAssertEqual(keys.count, 0)
        XCTAssertFalse(ProjectToolSignIn.isRunning(tool.id))
    }

    func testWhatAToolWantsShowsOnItsRow() async throws {
        let project = makeProject(), tool = try await linear(in: project)
        func item() throws -> ProjectContextView.ToolItem { .init(try XCTUnwrap(ProjectKit.tool(tool.id, in: project))) }
        ProjectKit.noteSignedIn(tool.id, in: project)
        XCTAssertEqual(try item().signIn, .done)
        ProjectKit.noteSignIn(.init(scope: "admin", wantsMore: true), of: tool.id, in: project)
        XCTAssertEqual(try item().line, "Sign in again to allow what it needs")
        XCTAssertEqual(ProjectKit.tool(tool.id, in: project)?.signIn?.scope, "admin")
        ProjectKit.setOn(false, tool.id, in: project)
        XCTAssertEqual(try item().signIn, .done, "one that is off asks for nothing")
        ProjectKit.setOn(true, tool.id, in: project)
        ProjectKit.noteSignedOut(tool.id, in: project)
        ProjectKit.noteNoSignIn("example.com only lets in apps it knows.", of: tool.id, in: project)
        XCTAssertEqual(try item().signIn, .none)
        XCTAssertEqual(try item().line, "Couldn’t start: example.com only lets in apps it knows.")
        // One the person is signed in to stays so, whatever another try came to.
        ProjectKit.noteSignIn(.init(), of: tool.id, in: project)
        ProjectKit.noteSignedIn(tool.id, in: project)
        ProjectKit.noteNoSignIn("There is no page.", of: tool.id, in: project)
        XCTAssertEqual(try item().signIn, .done)
        // Signed in, but refused all the same: that is over when it works again. A wish for more isn't.
        ProjectKit.noteSignIn(.init(), of: tool.id, in: project)
        XCTAssertEqual(try item().line, "Sign in again to use it")
        ProjectKit.note(.init(tools: ["read"]), of: tool.id, in: project)
        XCTAssertEqual(try item().signIn, .done)
        ProjectKit.noteSignIn(.init(scope: "admin", wantsMore: true), of: tool.id, in: project)
        ProjectKit.note(.init(tools: ["read"]), of: tool.id, in: project)
        XCTAssertEqual(try item().signIn, .wantsMore)
        // A program can't ask for one.
        let program = ProjectTool(name: "Program", target: "npx some-server")
        _ = await ProjectKit.save(program, keys: [:], in: project)
        ProjectKit.noteSignIn(.init(), of: program.id, in: project)
        XCTAssertNil(ProjectKit.tool(program.id, in: project)?.signIn)
    }

    // MARK: What goes wrong on the way

    func testASiteThatCantBeReachedIsNotOneWithoutAPage() async throws {
        do {
            // (Nothing listens there.)
            _ = try await ProjectToolOAuth.signIn(to: url("http://127.0.0.1:1/mcp"), challenge: nil) { _ in }
            XCTFail("nobody is there")
        } catch {
            XCTAssertEqual(error as? ProjectToolSignInError, .failed("127.0.0.1’s sign-in can’t be reached right now. Try again in a little while."))
        }
    }

    /// The service's next token, when the test lets it answer.
    private final class SlowService {
        var asked = 0
        private var waiting: [CheckedContinuation<Void, Never>] = []

        func renew(_ account: ProjectToolAccount) async throws -> ProjectToolAccount {
            asked += 1
            await withCheckedContinuation { waiting.append($0) }
            return try ProjectSignInUnitTests.account(at: account.address, token: "token-2", refresh: "refresh-2", lasts: 3600)
        }

        func answer() {
            waiting.forEach { $0.resume() }
            waiting = []
        }
    }

    private func signedIn(in project: UUID) async throws -> (ProjectTool, ProjectToolAccount) {
        let tool = try await linear(in: project)
        ProjectToolSignIn.testSignIn = { address in try Self.account(at: address.absoluteString, refresh: "refresh-1", lasts: 3600) }
        try await ProjectToolSignIn.run(tool.id, in: project) { _ in }
        let now = try XCTUnwrap(ProjectKit.tool(tool.id, in: project))
        let account = try await ProjectToolSignIn.account(for: now, at: url(tool.target), in: project)
        return (now, try XCTUnwrap(account))
    }

    private func wait(for condition: () -> Bool) async {
        for _ in 0..<2_000 where !condition() { await Task.yield() }
        XCTAssertTrue(condition())
    }

    func testARenewalThatFailsOnceLosesNothing() async throws {
        let project = makeProject(), (tool, account) = try await signedIn(in: project), address = url(tool.target)
        ProjectToolSignIn.testRenewal = { _ in throw ProjectToolSignInError.failed("503") }
        do {
            _ = try await ProjectToolSignIn.account(for: tool, at: address, in: project, refused: account.stamp)
            XCTFail("it couldn't be renewed")
        } catch {
            XCTAssertEqual(error as? ProjectToolSignInError, .failed("503"))
        }
        XCTAssertEqual(ProjectKit.tool(tool.id, in: project)?.signIn, .init(isDone: true, isWanted: false))
        XCTAssertEqual(keys.count, 1)

        // Two chats that were refused together: one renewal for both.
        let service = SlowService()
        ProjectToolSignIn.testRenewal = service.renew
        async let first = ProjectToolSignIn.account(for: tool, at: address, in: project, refused: account.stamp)
        async let second = ProjectToolSignIn.account(for: tool, at: address, in: project, refused: account.stamp)
        await wait { service.asked == 1 }
        service.answer()
        let both = try await [first?.accessToken, second?.accessToken]
        XCTAssertEqual(both, ["token-2", "token-2"])
        XCTAssertEqual(service.asked, 1)
    }

    func testSigningOutDuringARenewalLeavesNothingBehind() async throws {
        let project = makeProject(), (tool, account) = try await signedIn(in: project), service = SlowService()
        ProjectToolSignIn.testRenewal = service.renew
        let renewal = Task { try await ProjectToolSignIn.account(for: tool, at: url(tool.target), in: project, refused: account.stamp) }
        await wait { service.asked == 1 }
        let out = Task { await ProjectToolSignIn.signOut(of: tool.id, in: project) }
        await wait { ProjectKit.tool(tool.id, in: project)?.signIn?.isDone == false }
        service.answer()
        _ = try? await renewal.value
        let isOut = await out.value
        XCTAssertTrue(isOut)
        XCTAssertEqual(keys.count, 0)
        let after = try await ProjectToolSignIn.account(for: tool, at: url(tool.target), in: project)
        XCTAssertNil(after)
    }

    func testAnotherAddressDuringARenewalLeavesNothingBehind() async throws {
        let project = makeProject(), (tool, account) = try await signedIn(in: project), service = SlowService()
        ProjectToolSignIn.testRenewal = service.renew
        let renewal = Task { try await ProjectToolSignIn.account(for: tool, at: url(tool.target), in: project, refused: account.stamp) }
        await wait { service.asked == 1 }
        var moved = tool
        moved.target = "https://other.example.com/mcp"
        moved.signIn = .init()
        let save = Task { [moved] in await ProjectKit.save(moved, keys: [:], in: project) }
        await wait { ProjectKit.tool(tool.id, in: project)?.target == moved.target }
        service.answer()
        _ = try? await renewal.value
        let problem = await save.value
        XCTAssertNil(problem)
        XCTAssertEqual(keys.count, 0)
        XCTAssertEqual(ProjectKit.tool(tool.id, in: project)?.signIn?.isDone, false)
    }

    func testSignOutSaysWhenTheKeychainIsLocked() async throws {
        let project = makeProject(), (tool, _) = try await signedIn(in: project)
        keys.fails.withLock { $0 = true }
        let isOut = await ProjectToolSignIn.signOut(of: tool.id, in: project)
        XCTAssertFalse(isOut)
        XCTAssertEqual(ProjectKit.tool(tool.id, in: project)?.signIn, .init(isDone: true, isWanted: false), "so the person can try again")
        keys.fails.withLock { $0 = false }
        let isOutNow = await ProjectToolSignIn.signOut(of: tool.id, in: project)
        XCTAssertTrue(isOutNow)
        XCTAssertEqual(keys.count, 0)
    }

    func testSavingAnOlderCopyKeepsASignInThatCameMeanwhile() async throws {
        let project = makeProject(), before = try await linear(in: project)
        ProjectToolSignIn.testSignIn = { address in try Self.account(at: address.absoluteString) }
        try await ProjectToolSignIn.run(before.id, in: project) { _ in }
        var older = before
        older.name = "Our Linear"
        var problem = await ProjectKit.save(older, keys: [:], in: project)
        XCTAssertNil(problem)
        XCTAssertEqual(ProjectKit.tool(before.id, in: project)?.name, "Our Linear")
        XCTAssertEqual(ProjectKit.tool(before.id, in: project)?.signIn?.isDone, true)
        XCTAssertEqual(keys.count, 1)

        // With a key of its own that says who asks, the sign-in goes.
        older.keyNames = ["Authorization"]
        problem = await ProjectKit.save(older, keys: ["Authorization": "Bearer own-key"], in: project)
        XCTAssertNil(problem)
        XCTAssertNil(ProjectKit.tool(before.id, in: project)?.signIn)
        let left = await keys.keys(of: before.id, project: project, part: .signIn)
        XCTAssertEqual(left, [:])
    }

    func testUndoGivesTheSignInBackThoughAChatStartedInBetween() async throws {
        let project = makeProject(), (tool, _) = try await signedIn(in: project)
        let removed = try XCTUnwrap(ProjectKit.remove(tool.id, in: project))
        let taken = await ProjectKit.takeKeys(of: tool.id, in: project)
        XCTAssertTrue(ProjectKit.putBack(removed, in: project))
        let early = try await ProjectToolSignIn.account(for: tool, at: url(tool.target), in: project)
        XCTAssertNil(early)
        await ProjectKit.giveBackKeys(taken, of: tool.id, in: project)
        XCTAssertEqual(ProjectKit.tool(tool.id, in: project)?.signIn?.isDone, true)
        let back = try await ProjectToolSignIn.account(for: tool, at: url(tool.target), in: project)
        XCTAssertEqual(back?.accessToken, "token-1")
    }
}

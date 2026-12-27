@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import os
import XCTest

/// (Project sign-in, 2026-12-22) A tool at a web address that wants the person to sign in: the card says so, Sign In opens the
/// service's page in a tab, the tab goes when the person is done, and Aere's REAL helper gets the token of the moment, also after
/// the one it had ran out. The service is a small one in the test's own server.
extension AgentPaneE2ETests {
    /// The service: its tool, its descriptions, and its sign-in, which says yes to whoever opens the page.
    private nonisolated final class SignInService: Sendable {
        struct State: Sendable {
            var made = 0
            var renewed = 0
            /// The tokens the tool takes.
            var valid: Set<String> = []
            var ended: [String] = []
            var challenge = ""
            /// The page shows a button in place of saying yes at once.
            var asks = false
            /// It can't give out tokens just now.
            var isDown = false
            var problems: [String] = []
        }

        let state = OSAllocatedUnfairLock(initialState: State())
        let base: String

        init(base: String) { self.base = base }

        private static func json(_ object: [String: Any], status: Int = 200, headers: [String: String] = [:]) -> LocalHTTPFixtureServer.HTTPResponse {
            .init(statusCode: status, statusText: status == 200 ? "OK" : "No", contentType: "application/json", headers: headers,
                  body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
        }

        private static func form(_ text: String) -> [String: String] {
            Dictionary((URLComponents(string: "http://x/?\(text)")?.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { first, _ in first }
        }

        private func tool(_ request: LocalHTTPFixtureServer.RecordedRequest) -> LocalHTTPFixtureServer.HTTPResponse {
            let header = request.headers.first { $0.key.lowercased() == "authorization" }?.value ?? ""
            guard header.hasPrefix("Bearer "), state.withLock({ $0.valid.contains(String(header.dropFirst(7))) }) else {
                // (Many answer the request itself too, in the protocol's way.)
                let id = ((try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any])?["id"] ?? NSNull()
                return Self.json(["jsonrpc": "2.0", "id": id, "error": ["code": -32001, "message": "Unauthorized: \(header)"] as [String: Any]], status: 401, headers: ["WWW-Authenticate": "Bearer resource_metadata=\"\(base)/si/meta\", scope=\"read\""])
            }
            guard let message = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any], let id = message["id"] else {
                return .init(statusCode: 202, statusText: "Accepted", body: Data())
            }
            switch message["method"] as? String {
            case "initialize":
                return Self.json(["jsonrpc": "2.0", "id": id, "result": ["protocolVersion": "2025-06-18", "capabilities": ["tools": [:] as [String: Any]],
                                                                          "serverInfo": ["name": "si", "version": "1"]] as [String: Any]])
            case "tools/list":
                return Self.json(["jsonrpc": "2.0", "id": id, "result": ["tools": [["name": "look"], ["name": "write"]]]])
            default:
                return Self.json(["jsonrpc": "2.0", "id": id, "result": ["content": [["type": "text", "text": header]]]])
            }
        }

        private func page(_ request: LocalHTTPFixtureServer.RecordedRequest) -> LocalHTTPFixtureServer.HTTPResponse {
            let asked = Self.form(request.query), back = asked["redirect_uri"] ?? ""
            let asks = state.withLock { state in
                state.challenge = asked["code_challenge"] ?? ""
                for (name, value) in ["resource": base + "/si/mcp", "scope": "read", "code_challenge_method": "S256", "client_id": "aere-1"] where asked[name] != value {
                    state.problems.append("page: \(name) is \(asked[name] ?? "missing")")
                }
                return state.asks
            }
            if asks { return .html("<!doctype html><title>Sign in to Tiny</title><p>Who are you?</p>") }
            return .init(statusCode: 302, statusText: "Found", headers: ["Location": "\(back)?code=c1&state=\(asked["state"] ?? "")"], body: Data())
        }

        private func token(_ request: LocalHTTPFixtureServer.RecordedRequest) -> LocalHTTPFixtureServer.HTTPResponse {
            let asked = Self.form(String(decoding: request.body, as: UTF8.self))
            if state.withLock({ $0.isDown }) { return Self.json([:], status: 503) }
            let token: String? = state.withLock { state in
                if asked["resource"] != base + "/si/mcp" { state.problems.append("token: no resource") }
                switch asked["grant_type"] {
                case "authorization_code":
                    guard asked["code"] == "c1", AgentPKCE.challenge(forVerifier: asked["code_verifier"] ?? "") == state.challenge else { return nil }
                    state.made += 1
                case "refresh_token":
                    guard asked["refresh_token"]?.hasPrefix("refresh-") == true else { return nil }
                    state.renewed += 1
                default: return nil
                }
                let token = "token-\(state.made)-\(state.renewed)"
                state.valid.insert(token)
                return token
            }
            guard let token else { return Self.json(["error": "invalid_grant"], status: 400) }
            return Self.json(["access_token": token, "token_type": "Bearer", "expires_in": 3600, "refresh_token": "refresh-\(token)", "scope": "read"])
        }

        func open(on server: LocalHTTPFixtureServer) {
            server.registerRoute("/si/mcp") { [self] in tool($0) }
            server.registerRoute("/si/meta") { [base] _ in Self.json(["resource": base + "/si/mcp", "authorization_servers": [base], "scopes_supported": ["read"]]) }
            server.registerRoute("/.well-known/oauth-authorization-server") { [base] _ in
                Self.json(["issuer": base, "authorization_endpoint": base + "/si/page", "token_endpoint": base + "/si/token",
                           "registration_endpoint": base + "/si/register", "revocation_endpoint": base + "/si/end",
                           "code_challenge_methods_supported": ["S256"], "token_endpoint_auth_methods_supported": ["none"]])
            }
            server.registerRoute("/si/register") { [state] request in
                let asked = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any]
                if asked?["client_name"] as? String != "Aere Browser" { state.withLock { $0.problems.append("register: who is it?") } }
                return Self.json(["client_id": "aere-1", "token_endpoint_auth_method": "none"], status: 201)
            }
            server.registerRoute("/si/page") { [self] in page($0) }
            server.registerRoute("/si/token") { [self] in token($0) }
            server.registerRoute("/si/end") { [state] request in
                let token = Self.form(String(decoding: request.body, as: UTF8.self))["token"] ?? ""
                state.withLock { $0.ended.append(token) }
                return Self.json([:])
            }
        }
    }

    private struct SignInRig {
        var controller: BrowserWindowController
        var window: NSWindow
        var space: Space
        var keys: InMemoryProjectToolKeyStore
        var service: SignInService
        var context: ProjectContextView
    }

    /// (Agents are on first: `startAgentsForPane`, before `paneRig`, which turns them on too and then nothing starts the socket.)
    private func signInRig() async throws -> SignInRig {
        let kits = FileManager.default.temporaryDirectory.appendingPathComponent("kits-\(UUID().uuidString)", isDirectory: true)
        let keys = InMemoryProjectToolKeyStore()
        ProjectKit.folderOverride = kits
        ProjectKit.keys = keys
        ProjectToolStarter.testEnvironment = ["PATH": "/usr/bin:/bin"]
        AgentToolsServices.testHarness = { _ in nil }
        ItemUndo.seconds = 60
        addTeardownBlock {
            MainActor.assumeIsolated {
                ProjectSpaces.resetForTests()
                AgentToolsServices.testHarness = nil
            }
            try? FileManager.default.removeItem(at: kits)
        }
        paneUseProjectChatFolder()
        let (controller, window) = try paneWindow()
        let space = controller.currentSpace
        paneMakeProject(controller, space.id, folder: nil, name: "Community")
        ProjectSides.set(.agents, for: space.id)
        var frame = window.frame
        frame.size.width = 1_440
        window.setFrame(frame, display: true)
        let service = SignInService(base: fixtureURL("").absoluteString.trimmingCharacters(in: ["/"]))
        service.open(on: fixtureServer)
        return SignInRig(controller: controller, window: window, space: space, keys: keys, service: service, context: controller.projectDesk.threadsPanel.context)
    }

    private func showContext(_ rig: SignInRig) {
        rig.controller.showProjectContext()
        rig.controller.refreshProjectDesk()
        rig.window.layoutIfNeeded()
    }

    func testAToolThatWantsASignInIsAddedSignedInToAndUsedByAChat() async throws {
        let scratch = try makeScratch()
        try await startAgentsForPane(scratch: scratch)
        let agents = paneRig()
        let rig = try await signInRig()
        let (controller, window, space, service) = (rig.controller, rig.window, rig.space, rig.service)
        _ = try await paneCoordinator(controller, space.id)
        showContext(rig)

        // The card finds out that it wants a sign-in, and offers that.
        press("aere.context.tools.add", in: window)
        press("aere.market.ownTool", in: window)
        press("aere.addToolCard.new", in: window)
        let card = try XCTUnwrap(controller.rootView.overlay?.card as? ProjectToolCard)
        driver.typeText("Tiny", into: card.nameBox.field)
        driver.typeText(service.base + "/si/mcp", into: card.targetBox.field)
        press("aere.toolCard.save", in: window)
        let asked = await waitUntil(timeout: 20) { card.saveButton.title == "Add and Sign In" }
        XCTAssertTrue(asked, "\(card.status)")
        await paneSnapshot(window, "project-sign-in-card-light")
        await paneSnapshot(window, "project-sign-in-card-dark")
        let tabs = controller.workspace.items.count

        // The page says yes at once: its tab is gone again, and the project's page is back.
        press("aere.toolCard.save", in: window)
        let signedIn = await waitUntil(timeout: 20) { ProjectKit.tools(in: space.id).first.map { $0.signIn?.isDone == true && $0.toolCount == 2 } ?? false }
        XCTAssertTrue(signedIn, "\(ProjectKit.tools(in: space.id)) \(controller.rootView.pageNotice.message ?? "")")
        XCTAssertEqual(service.state.withLock { $0.problems }, [])
        XCTAssertEqual(controller.workspace.items.count, tabs, "the page's tab is closed")
        XCTAssertEqual(controller.openProjectID, space.id)
        let tool = try XCTUnwrap(ProjectKit.tools(in: space.id).first)
        showContext(rig)
        XCTAssertEqual(rig.context.toolRows.map(\.item.line), ["2 tools · this project only"])
        XCTAssertEqual(rig.context.toolRows.map(\.item.detail), ["127.0.0.1 · signed in"])
        XCTAssertTrue(rig.context.toolRows[0].actionButton.isHidden)
        await paneSnapshot(window, "project-sign-in-row-light")
        await paneSnapshot(window, "project-sign-in-row-dark")
        let kept = try String(contentsOf: ProjectKit.folder(for: space.id).appendingPathComponent("tools.json"), encoding: .utf8)
        XCTAssertFalse(kept.contains("token-1"), kept)

        // The box nobody wrote in started again with the tool. Its agent starts the helper: it gets in, and once more after
        // the token ran out.
        let coordinator = try await paneCoordinator(controller, space.id)
        let client = try XCTUnwrap(agents.launcher.clients.last)
        XCTAssertEqual(client.sessionOptions?.projectServers.map(\.name), [tool.serverName])
        client.fakeProcessIdentifier = getpid()
        let sessionID = try XCTUnwrap(coordinator.openSessionID)
        let key = AgentPaneKeys.shared.issueKey(for: sessionID)
        AgentPaneKeys.shared.noteAgent(client, of: sessionID)
        let mcp = BridgeMCPClient(helper: try startHelper(["project-tool", tool.id.uuidString.lowercased()], scratch: scratch, key: key))
        _ = await mcp.initialize()
        let first = await mcp.call("look")
        XCTAssertEqual(first?.resultText, "Bearer token-1-0")
        service.state.withLock { state in
            state.valid = []
            state.isDown = true
        }
        let refused = await mcp.request("tools/call", ["name": "look"], timeout: 30)  // (`call` drops an error)
        let why = (refused?["error"] as? [String: Any])?["message"] as? String ?? ""
        XCTAssertTrue(why.contains("couldn’t be renewed just now"), "\(String(describing: refused))")
        XCTAssertFalse("\(String(describing: refused))".contains("token-1"))
        XCTAssertEqual(ProjectKit.tool(tool.id, in: space.id)?.signIn?.isWanted, false, "that says nothing about the sign-in")
        service.state.withLock { $0.isDown = false }
        let second = await mcp.call("look")
        XCTAssertEqual(second?.resultText, "Bearer token-1-1", "renewed while the chat ran")
        XCTAssertEqual(service.state.withLock { $0.renewed }, 1)
        mcp.helper.closeInput()

        // Sign Out: gone here and at the service, and the row asks for it again.
        showContext(rig)
        let menu = try rightClickMenu(on: rig.context.toolRows[0])
        XCTAssertEqual(ItemMenuRule.problems(in: menu, needs: [.delete]), [], "\(menu.items.map(\.title))")
        try press("aere.context.tools.0.signOut", in: menu)
        let signedOut = await waitUntil(timeout: 10) { rig.keys.count == 0 && !service.state.withLock { $0.ended }.isEmpty }
        XCTAssertTrue(signedOut)
        XCTAssertEqual(service.state.withLock { $0.ended }.first, "refresh-token-1-1")
        showContext(rig)
        XCTAssertEqual(rig.context.toolRows[0].actionButton.title, "Sign In")
    }

    func testAPageLeftOpenCanBeGivenUpAndAnotherProjectHasItsOwnSignIn() async throws {
        let scratch = try makeScratch()
        try await startAgentsForPane(scratch: scratch)
        _ = paneRig()
        let rig = try await signInRig()
        let (controller, window, space, service) = (rig.controller, rig.window, rig.space, rig.service)
        _ = try await paneCoordinator(controller, space.id)
        var tool = ProjectTool(name: "Tiny", target: service.base + "/si/mcp")
        tool.signIn = .init(metadata: service.base + "/si/meta", scope: "read")
        _ = await ProjectKit.save(tool, keys: [:], in: space.id)
        let other = AereProjects.create(name: "Work", icon: .stamp(.star, .ink), folders: [], coordinator: nil, profileID: space.profileID)
        addTeardownBlock { MainActor.assumeIsolated { AereProjects.delete(other.id) } }
        var twin = ProjectTool(name: "Tiny", target: tool.target)
        twin.signIn = .init()
        _ = await ProjectKit.save(twin, keys: [:], in: other.id)

        // The page waits for the person. Back in the project, the row says so and can give it up.
        service.state.withLock { $0.asks = true }
        showContext(rig)
        let tabs = controller.workspace.items.count, row = try XCTUnwrap(rig.context.toolRows.first)
        XCTAssertEqual(row.item.line, "Sign in to use it")
        await paneSnapshot(window, "project-sign-in-wanted-light")
        await paneSnapshot(window, "project-sign-in-wanted-dark")
        row.actionButton.onPress?()
        let isOpen = await waitUntil(timeout: 20) { controller.workspace.items.count == tabs + 1 }
        XCTAssertTrue(isOpen, "its page is in a tab")
        controller.openProjectPage(space.id)
        showContext(rig)
        XCTAssertEqual(rig.context.toolRows[0].item.line, "Waiting for you to sign in…")
        XCTAssertEqual(rig.context.toolRows[0].actionButton.title, "Cancel")
        rig.context.toolRows[0].actionButton.onPress?()
        let isGone = await waitUntil(timeout: 10) { controller.workspace.items.count == tabs && !ProjectToolSignIn.isRunning(tool.id) }
        XCTAssertTrue(isGone, "given up: the tab goes too")
        XCTAssertEqual(ProjectKit.tool(tool.id, in: space.id)?.signIn?.isDone, false)
        XCTAssertEqual(rig.keys.count, 0)

        // Signed in to here: the other project still isn't.
        service.state.withLock { $0.asks = false }
        showContext(rig)
        rig.context.toolRows[0].actionButton.onPress?()
        let signedIn = await waitUntil(timeout: 20) { ProjectKit.tool(tool.id, in: space.id)?.toolCount == 2 }
        XCTAssertTrue(signedIn)
        XCTAssertEqual(ProjectKit.tool(twin.id, in: other.id)?.signIn?.isDone, false)
        let theirs = try await ProjectToolSignIn.account(for: twin, at: try XCTUnwrap(URL(string: twin.target)), in: other.id)
        XCTAssertNil(theirs)
        XCTAssertEqual(rig.keys.count, 1)
    }
}

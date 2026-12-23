@testable import Aere_Browser
import Foundation
import XCTest

/// (2026-12-18, agent benchmark) `--agent-grant-origins=`: Dev builds of the listed copies only, loopback origins parsed
/// strictly and matched exactly, memory only, the one pre-approved client only, never over a hard block, one launch line.
/// Fields and downloads on real pages are in `AgentSafetyE2ETests+LaunchGrants`.
@MainActor
final class AgentLaunchGrantsUnitTests: AereUnitTestCase {
    private final class Session: AgentSessionContext {
        let id = AgentSessionID.make(), taskID = UUID(), usesSignedInSessions = false
        let agent: AgentIdentity
        let profileID = UUID()
        init(_ agent: AgentIdentity) { self.agent = agent }
    }

    private let dev = "com.sanskarthapa.Aere-Browser.dev"
    private let bench = "com.sanskarthapa.Aere-Browser.dev.bench"
    private let origin = "http://127.0.0.1:8791"

    private func client(_ name: String = "Claude Code (bench)", via: String = "mcp") -> AgentClientTokens.Entry {
        AgentClientTokens.Entry(clientID: AgentClientTokens.clientID(forToken: AgentClientTokens.newToken()), name: name,
                                target: "bench-claude", via: via)
    }

    private func agent(_ entry: AgentClientTokens.Entry, kind: AgentIdentity.Kind = .mcp) -> AgentIdentity {
        AgentIdentity(displayName: entry.name, clientID: entry.clientID, kind: kind)
    }

    private func evaluate(_ arguments: [String], bundle: String? = nil, isDev: Bool = true,
                          clients: [AgentClientTokens.Entry]? = nil, allowed: [String: String]? = nil) -> AgentLaunchGrants.Outcome {
        let clients = clients ?? [client()]
        return AgentLaunchGrants.evaluate(arguments: ["/x/Aere Browser Dev"] + arguments, bundleIdentifier: bundle ?? bench,
                                          isDev: isDev, allowedClients: allowed ?? Dictionary(uniqueKeysWithValues: clients.map { ($0.clientID, $0.name) }),
                                          knownClients: clients)
    }

    private func plan(for entry: AgentClientTokens.Entry, origins: [String]? = nil) -> AgentLaunchGrantPlan {
        AgentLaunchGrantPlan(origins: origins ?? [origin], clientID: entry.clientID, clientName: entry.name, kind: .mcp)
    }

    private func resetAfter() { addTeardownBlock { @MainActor in AgentLaunchGrants.resetForTests() } }

    // MARK: 1. Dev builds of the Dev, bench and play-test copies only

    func testOnlyDevBuildsOfTheListedCopiesAcceptTheSwitch() {
        // The bench looks for exactly this string in the executable (aere_side.py GRANT_SWITCH).
        XCTAssertEqual(AgentLaunchGrants.switchPrefix, "--agent-grant-origins=")
        let switchArg = AgentLaunchGrants.switchPrefix + origin
        XCTAssertEqual(evaluate([]), .absent, "no switch, nothing read")
        XCTAssertEqual(evaluate([switchArg], bundle: "com.sanskarthapa.Aere-Browser", isDev: false), .refused(.notDevBuild))
        XCTAssertEqual(evaluate([switchArg], bundle: dev, isDev: false), .refused(.notDevBuild), "a Release build under the Dev id")
        for id in [dev, bench, "com.sanskarthapa.Aere-Browser.dev.playtest0123456789", "com.sanskarthapa.Aere-Browser.dev.playtestabcdef0123"] {
            guard case .active = evaluate([switchArg], bundle: id) else { return XCTFail("\(id) should accept the switch") }
        }
        for id in ["com.sanskarthapa.Aere-Browser", "com.sanskarthapa.Aere-Browser.dev.slot2", "com.sanskarthapa.Aere-Browser.dev.bench.x",
                   "com.sanskarthapa.Aere-Browser.dev.benchx", "com.sanskarthapa.Aere-Browser.dev.playtest", "com.sanskarthapa.Aere-Browser.dev.playtest012345678",
                   "com.sanskarthapa.Aere-Browser.dev.playtest0123456789a", "com.sanskarthapa.Aere-Browser.dev.playtestABCDEF0123",
                   "com.sanskarthapa.Aere-Browser.dev.playtest01234-6789", "com.evil.Aere-Browser.dev", "COM.SANSKARTHAPA.AERE-BROWSER.DEV", ""] {
            XCTAssertEqual(evaluate([switchArg], bundle: id), .refused(.bundleNotAllowed(id)), id)
        }
        // Through the launch entry point: a Release identity never turns it on.
        resetAfter()
        AgentLaunchGrants.installAtLaunch(arguments: ["/x", switchArg],
                                          identity: AereBuildIdentity(flavor: .release, bundleIdentifier: AereBuildIdentity.releaseBundleIdentifier))
        XCTAssertNil(AgentLaunchGrants.active)
        XCTAssertTrue(AgentLaunchGrants.lastLogLine?.contains("refused") == true, AgentLaunchGrants.lastLogLine ?? "no line")
    }

    // MARK: 2. Only the named origins, parsed strictly, loopback only, exact match

    func testOriginsParseStrictlyAndOnlyLoopback() {
        func parsed(_ value: String) -> Result<[String], AgentLaunchGrantRefusal> { AgentLaunchGrants.parseOrigins(value) }
        XCTAssertEqual(try parsed("http://127.0.0.1:8791,http://127.0.0.1:8792").get(), ["http://127.0.0.1:8791", "http://127.0.0.1:8792"])
        XCTAssertEqual(try parsed("http://localhost:3000").get(), ["http://localhost:3000"])
        XCTAssertEqual(try parsed("http://[::1]:8792").get(), ["http://[::1]:8792"])
        XCTAssertEqual(try parsed("http://127.0.0.1:80,https://127.0.0.1:443").get(), ["http://127.0.0.1", "https://127.0.0.1"], "default ports dropped")
        XCTAssertEqual(try parsed("http://127.0.0.1:8791,http://127.0.0.1:8791").get(), ["http://127.0.0.1:8791"], "repeats collapse")

        let malformed = ["127.0.0.1:8791", "http://127.0.0.1:8791/", "http://127.0.0.1:8791/tasks", "http://127.0.0.1:8791?a=1",
                         "http://127.0.0.1:8791#x", "http://user@127.0.0.1:8791", "http://user:pw@localhost", "http://*.localhost",
                         "http://127.0.0.1:*", "*", "http://*", "http://127.0.0.1:0", "http://127.0.0.1:65536", "http://127.0.0.1:08791",
                         "http://127.0.0.1:", "http://127.0.0.1:1:2", "http://[::1", "http://[::1]8791", "ftp://127.0.0.1",
                         "file:///etc/hosts", "HTTP://127.0.0.1", "http://LOCALHOST", "http:// 127.0.0.1", " http://127.0.0.1",
                         "http://127.0.0.1:8791 ", "http://127.0.0.1%3A8791", "http://", "https://", "http:127.0.0.1", "//127.0.0.1"]
        for entry in malformed {
            XCTAssertEqual(parsed(entry), .failure(.malformedOrigin(entry)), entry)
        }
        let publicOrOther = ["https://example.com", "http://example.com:8791", "http://127.0.0.2:8791", "http://0.0.0.0:8791",
                             "http://192.168.1.10:8791", "http://localhost.example.com", "http://127.0.0.1.nip.io", "http://0x7f.0.0.1",
                             "http://2130706433", "http://[::2]:8791", "http://localhost.", "http://a.localhost:8791"]
        for entry in publicOrOther {
            XCTAssertEqual(parsed(entry), .failure(.notLoopback(entry)), entry)
        }
        // All or nothing: one bad entry refuses the switch.
        XCTAssertEqual(evaluate(["--agent-grant-origins=http://127.0.0.1:8791,https://example.com"]), .refused(.notLoopback("https://example.com")))
        XCTAssertEqual(evaluate(["--agent-grant-origins=http://127.0.0.1:8791,"]), .refused(.malformedOrigin("")))
        XCTAssertEqual(evaluate(["--agent-grant-origins="]), .refused(.noOrigins))
        XCTAssertEqual(evaluate(["--agent-grant-origins"]), .refused(.noOrigins))
        XCTAssertEqual(evaluate(["--agent-grant-origins=\(origin)", "--agent-grant-origins=http://127.0.0.1:1"]), .refused(.repeatedSwitch))
        let many = (1...17).map { "http://127.0.0.1:\(9000 + $0)" }.joined(separator: ",")
        XCTAssertEqual(evaluate(["--agent-grant-origins=" + many]), .refused(.tooManyOrigins(17)))
    }

    func testOnlyTheExactOriginIsCovered() {
        let entry = client()
        let plan = plan(for: entry)
        XCTAssertTrue(plan.covers(origin: origin, agent: agent(entry)))
        for other in ["http://127.0.0.1:8792", "https://127.0.0.1:8791", "http://localhost:8791", "http://[::1]:8791", "http://127.0.0.1",
                      "http://a.127.0.0.1:8791", AgentOrigin.history, AgentOrigin.historyKey(profileID: UUID()),
                      AgentOrigin.pageKey(origin, profileID: UUID())] {
            XCTAssertFalse(plan.covers(origin: other, agent: agent(entry)), other)
        }
    }

    // MARK: 3. Only this launch, memory only

    func testGrantLivesInMemoryForThisLaunchOnly() async throws {
        resetAfter()
        let appSafety = AgentSafety.swapForTests()
        defer { AgentSafety.putBackForTests(appSafety) }
        let grants = try XCTUnwrap(AgentSafety.shared).grants
        let entry = client()
        let session = Session(agent(entry))
        let defaults = AereSettings.shared.defaults
        func aereKeys() -> NSDictionary { NSDictionary(dictionary: defaults.dictionaryRepresentation().filter { $0.key.hasPrefix("aere.") }) }
        let before = aereKeys()

        AgentLaunchGrants.isStillApproved = { $0 == entry.clientID }
        AgentLaunchGrants.apply(.active(plan(for: entry)))
        XCTAssertEqual(grants.coverage(origin: origin, needed: .act, session: session), AgentCoverage(level: .act, scope: .session))
        XCTAssertEqual(grants.heldLevel(origin: origin, session: session), .act)
        XCTAssertEqual(grants.grantedOrigins(session: session), [origin], "strict mode and the frame filter see it")
        XCTAssertTrue(grants.folderGrants(profileID: nil).isEmpty, "nothing in the Always store")
        let stored = await AgentAuditLog.store?.agentGrants() ?? []
        XCTAssertFalse(stored.contains { $0.origin == origin }, "nothing in agent_grants")
        XCTAssertEqual(aereKeys(), before, "nothing in the defaults")

        // The next launch without the switch holds nothing.
        AgentLaunchGrants.installAtLaunch(arguments: ["/x/Aere Browser Dev"], identity: AereBuildIdentity(flavor: .dev, bundleIdentifier: bench))
        XCTAssertNil(AgentLaunchGrants.active)
        XCTAssertNil(grants.coverage(origin: origin, needed: .read, session: session))
        XCTAssertTrue(grants.grantedOrigins(session: session).isEmpty)
    }

    // MARK: 4. Only the pre-approved client

    func testOnlyTheOneAlwaysClientIsChosen() {
        let bench = client(), other = client("Codex"), stranger = client("Never allowed")
        func chosen(_ known: [AgentClientTokens.Entry], _ allowed: [AgentClientTokens.Entry]) -> Result<AgentClientTokens.Entry, AgentLaunchGrantRefusal> {
            AgentLaunchGrants.approvedClient(allowedClients: Dictionary(uniqueKeysWithValues: allowed.map { ($0.clientID, $0.name) }), knownClients: known)
        }
        XCTAssertEqual(try chosen([bench, stranger], [bench]).get(), bench, "a known key that isn't answered Always doesn't count")
        XCTAssertEqual(chosen([bench, other], [bench, other]), .failure(.severalApprovedClients(2)))
        XCTAssertEqual(chosen([stranger], []), .failure(.noApprovedClient))
        XCTAssertEqual(chosen([], [bench]), .failure(.noApprovedClient), "an Always answer without its key doesn't count")
        let named = AgentClientTokens.Entry(clientID: "claude-code", name: "Claude Code", target: "x", via: "mcp")
        XCTAssertEqual(chosen([named], [named]), .failure(.noApprovedClient), "only Connect-key client ids")
        guard case .active(let plan) = evaluate(["--agent-grant-origins=\(origin)"], clients: [bench, stranger], allowed: [bench.clientID: bench.name]) else {
            return XCTFail("one Always client: the switch is on")
        }
        XCTAssertEqual(plan.clientID, bench.clientID)
        XCTAssertEqual(plan.kind, .mcp)
        guard case .active(let cli) = evaluate(["--agent-grant-origins=\(origin)"], clients: [client(via: "cli")]) else { return XCTFail() }
        XCTAssertEqual(cli.kind, .cli)
    }

    func testOtherClientsStillSeeTheCard() throws {
        resetAfter()
        let appSafety = AgentSafety.swapForTests()
        defer { AgentSafety.putBackForTests(appSafety) }
        let grants = try XCTUnwrap(AgentSafety.shared).grants
        let bench = client(), other = client("Codex")
        var approved = true
        AgentLaunchGrants.isStillApproved = { $0 == bench.clientID && approved }
        AgentLaunchGrants.apply(.active(plan(for: bench)))

        XCTAssertNotNil(grants.coverage(origin: origin, needed: .act, session: Session(agent(bench))))
        let others: [AgentIdentity] = [
            agent(other),
            agent(bench, kind: .cli),
            agent(bench, kind: .pane),
            AgentIdentity(displayName: bench.name, clientID: "mcp-once:" + UUID().uuidString.lowercased(), kind: .mcp),
            AgentIdentity(displayName: bench.name + " (unverified)", clientID: bench.name, kind: .mcp),
        ]
        for identity in others {
            let session = Session(identity)
            XCTAssertNil(grants.coverage(origin: origin, needed: .read, session: session), "\(identity)")
            XCTAssertNil(grants.heldLevel(origin: origin, session: session), "the card asks \(identity.clientID)")
            XCTAssertTrue(grants.grantedOrigins(session: session).isEmpty)
        }
        // Revoking the key or its Always answer (or reconnecting, which rotates the key) ends the grant at once.
        approved = false
        XCTAssertNil(grants.coverage(origin: origin, needed: .read, session: Session(agent(bench))))
    }

    /// The switch also answers the "read your page" card on its origins: read only, same client, same origins.
    func testPageReadIsCoveredReadOnlyOnTheSameOrigins() throws {
        resetAfter()
        let appSafety = AgentSafety.swapForTests()
        defer { AgentSafety.putBackForTests(appSafety) }
        let grants = try XCTUnwrap(AgentSafety.shared).grants
        let bench = client(), other = client("Codex")
        AgentLaunchGrants.isStillApproved = { $0 == bench.clientID }
        AgentLaunchGrants.apply(.active(plan(for: bench)))
        let session = Session(agent(bench)), key = AgentOrigin.pageKey(origin, profileID: session.profileID)
        XCTAssertEqual(grants.coverage(origin: key, needed: .read, session: session), AgentCoverage(level: .read, scope: .session))
        XCTAssertNil(grants.coverage(origin: key, needed: .act, session: session), "reading never becomes acting")
        XCTAssertEqual(grants.heldLevel(origin: key, session: session), .read)
        XCTAssertNil(grants.coverage(origin: key, needed: .read, session: session, lentTab: UUID()))
        XCTAssertNil(grants.coverage(origin: origin, needed: .read, session: session, lentTab: UUID()), "never on a lent tab")
        XCTAssertNil(grants.coverage(origin: AgentOrigin.pageKey(origin, profileID: UUID()), needed: .read, session: session),
                     "only the session's own profile")
        XCTAssertNil(grants.coverage(origin: AgentOrigin.pageKey("http://127.0.0.1:8792", profileID: UUID()), needed: .read, session: session))
        XCTAssertNil(grants.coverage(origin: AgentOrigin.historyKey(profileID: UUID()), needed: .read, session: session))
        XCTAssertNil(grants.coverage(origin: key, needed: .read, session: Session(agent(other))))
    }

    // MARK: 5. Never over a hard block

    /// Checkout and payment pages on a pre-granted origin are refused through the real policy, without a card; uploads
    /// get no folder. (Password / card / code fields, checkout pages on screen and downloads: the E2E twin.)
    func testHardBlocksStillWinOverALaunchGrant() async throws {
        resetAfter()
        let appSafety = AgentSafety.swapForTests()
        let savedAgents = AereSettings.shared.agentsEnabled
        defer {
            AereSettings.shared.setAgentsEnabled(savedAgents)
            AgentSafety.putBackForTests(appSafety)
        }
        let safety = try XCTUnwrap(AgentSafety.shared)
        AereSettings.shared.setAgentsEnabled(true)
        let bench = client()
        let session = Session(agent(bench))
        AgentLaunchGrants.isStillApproved = { $0 == bench.clientID }
        AgentLaunchGrants.apply(.active(plan(for: bench)))

        let home = try await safety.authorizeNavigation(to: URL(string: origin + "/")!, in: nil, session: session)
        XCTAssertEqual(home, AgentAuthorization(origin: origin, level: .read, scope: .session), "the grant itself works")
        // "/checkout" and its like ask on a card of their own now: the E2E twin checks it.
        for path in ["/payment", "/payments/1", "/pay/now", "/billing", "/billing/checkout",
                     "/oauth/authorize", "/settings/security", "/settings/password"] {
            do {
                _ = try await safety.authorizeNavigation(to: URL(string: origin + path)!, in: nil, session: session)
                XCTFail("\(path) on a pre-granted origin was allowed")
            } catch let error as AgentError {
                XCTAssertEqual(error.code, .blocked, "\(path): \(error)")
            }
        }
        XCTAssertEqual(safety.presenter.shownCount, 0, "hard blocks never ask")
        XCTAssertTrue(AgentSafety.uploadFolders(forSession: session.id).isEmpty, "the switch grants no upload folder")
    }

    // MARK: 6. One line at launch

    func testLaunchLogsOneClearLine() {
        resetAfter()
        let bench = client()
        AgentLaunchGrants.apply(.active(plan(for: bench, origins: [origin, "http://127.0.0.1:8792"])))
        let on = AgentLaunchGrants.lastLogLine ?? ""
        XCTAssertTrue(on.contains("http://127.0.0.1:8791, http://127.0.0.1:8792"), on)
        XCTAssertTrue(on.contains("\"Claude Code (bench)\""), on)
        XCTAssertTrue(on.contains(String(bench.clientID.prefix(18))), on)
        XCTAssertTrue(on.contains("this launch only"), on)
        XCTAssertFalse(on.contains("\n"), on)

        AgentLaunchGrants.apply(.refused(.notLoopback("https://example.com")))
        XCTAssertNil(AgentLaunchGrants.active)
        let off = AgentLaunchGrants.lastLogLine ?? ""
        XCTAssertTrue(off.contains("refused") && off.contains("https://example.com"), off)
    }
}

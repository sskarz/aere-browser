@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (2026-12-18, card waits) What an agent's call does while one of its cards waits on the person, end to end with the
/// REAL driver, the real gate and real cards:
///   • a click, an Enter / submit or a script step that takes the tab to another site waits for the card, then carries
///     on in the same call (Allow: the reply has the new page; Deny or no answer: it says the person refused);
///   • the time a card waits doesn't count toward `aere script`'s `--timeout` or `browser_script`'s limit.
extension AgentBridgeE2ETests {
    /// A reply that arrives later (an MCP call or a command line run while the test answers a card).
    @MainActor
    final class PendingReply<T> {
        var value: T?
    }

    /// The real driver and pages, Agents on, the fixture's first origin granted, an "Always" key: only the second
    /// origin asks.
    private func cardWaitRig() async throws {
        try useRealDriver()
        CardWaitPages.register(on: fixtureServer)
        try await startAgents()
        try await grantFixtureOrigin()
        allowAlways("claude code", name: "Claude Code")
        addTeardownBlock { @MainActor in AgentGrantPresenter.answerTimeout = 120 }
    }

    private var safetyPresenter: AgentGrantPresenter? { AgentSafety.shared?.presenter }

    /// Waits for the next card and keeps it up `seconds`, checking the agent's call is still waiting for it all along
    /// (`answered` turns true once the call replied), then presses `identifier` on it.
    private func answerCard(_ identifier: String, after seconds: Double, answered: @escaping @MainActor () -> Bool) async throws {
        let presenter = try XCTUnwrap(safetyPresenter)
        let shown = await waitUntil(timeout: 15) { presenter.shownCard != nil }
        XCTAssertTrue(shown, "the card for the other site appears")
        let repliedEarly = await waitUntil(timeout: seconds) { answered() }
        XCTAssertFalse(repliedEarly, "the call waits for the card instead of answering while it is up")
        try await pressGrantCard(identifier)
    }

    private func act(_ client: BridgeMCPClient, _ command: String, _ args: [String]) async throws -> [String: Any] {
        try required(await client.call(AgentMCPTools.actTool, ["command": command, "args": args], timeout: 60))
    }

    private func startPage(_ client: BridgeMCPClient) async throws -> (tab: WebKitTab, snapshot: String) {
        let opened = try await act(client, "navigate", [fixtureURL(CardWaitPages.start).absoluteString])
        XCTAssertTrue(opened.resultText.hasPrefix("ok navigate"), opened.resultText)
        let read = try await act(client, "read", [])
        return (try await realAgentTab(), read.resultText)
    }

    private var landingOnB: String { fixtureServer.secondaryBaseURL.appendingPathComponent(String(CardWaitPages.landing.dropFirst())).absoluteString }

    // MARK: Actions wait for the card

    /// Allow after 4 s (longer than an action's own 3 s navigation cap): the click's reply carries the new page.
    func testCrossSiteClickWaitsForTheCardThenCarriesOn() async throws {
        try await cardWaitRig()
        let client = try mcpClient()
        _ = await client.initialize()
        let (tab, snapshot) = try await startPage(client)
        let link = try XCTUnwrap(realRef("link", "Learn more", in: snapshot), snapshot)

        let pending = PendingReply<[String: Any]>()
        let call = Task { @MainActor in pending.value = await client.call(AgentMCPTools.actTool, ["command": "click", "args": [link]], timeout: 90) }
        try await answerCard("aere.agentGrant.allow", after: 4) { pending.value != nil }
        await call.value
        let reply = try XCTUnwrap(pending.value, "the click answered")
        XCTAssertFalse(reply.isToolError, reply.resultText)
        XCTAssertTrue(reply.resultText.hasPrefix("ok click \(link)"), reply.resultText)
        XCTAssertTrue(reply.resultText.contains("→ nav "), "the reply says where the tab went: \(reply.resultText)")
        XCTAssertFalse(reply.resultText.contains("needs the user's OK"), reply.resultText)
        // As after any click that loads a new page (the diff is left out when the page has nothing of the old one), the
        // next read is the new page.
        let read = try await act(client, "read", [])
        XCTAssertTrue(read.resultText.contains(CardWaitPages.landingHeading), read.resultText)
        XCTAssertEqual(tab.state.url?.path, CardWaitPages.landing)
        XCTAssertEqual(tab.state.url.flatMap { AgentOrigin.string(of: $0) }, AgentOrigin.string(of: fixtureServer.secondaryBaseURL))
    }

    /// Deny: the action ends at once with the person's answer; the tab stays.
    func testCrossSiteSubmitDeniedSaysTheUserRefused() async throws {
        try await cardWaitRig()
        let client = try mcpClient()
        _ = await client.initialize()
        let (tab, snapshot) = try await startPage(client)
        let box = try XCTUnwrap(realRef("textbox", "Query", in: snapshot), snapshot)

        let pending = PendingReply<[String: Any]>()
        let call = Task { @MainActor in
            pending.value = await client.call(AgentMCPTools.actTool, ["command": "type", "args": [box, "lanterns", "--submit"]], timeout: 90)
        }
        try await answerCard("aere.agentGrant.deny", after: 1) { pending.value != nil }
        await call.value
        let reply = try XCTUnwrap(pending.value, "the type answered")
        XCTAssertFalse(reply.isToolError, reply.resultText)
        XCTAssertTrue(reply.resultText.contains("refused by the user"), reply.resultText)
        XCTAssertFalse(reply.resultText.contains("needs the user's OK"), reply.resultText)
        XCTAssertEqual(tab.state.url?.path, CardWaitPages.start, "the tab stayed")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: CardWaitPages.landing), 0)
    }

    /// No answer: the card times out as a deny and the action says so; key Enter waits the same way.
    func testCrossSiteKeyEnterUnansweredCardEndsTheWait() async throws {
        try await cardWaitRig()
        AgentGrantPresenter.answerTimeout = 2
        let client = try mcpClient()
        _ = await client.initialize()
        let (tab, snapshot) = try await startPage(client)
        let box = try XCTUnwrap(realRef("textbox", "Query", in: snapshot), snapshot)
        let typed = try await act(client, "type", [box, "kites"])
        XCTAssertFalse(typed.isToolError, typed.resultText)

        let started = Date()
        let reply = try await act(client, "key", ["Enter"])
        let waited = Date().timeIntervalSince(started)
        XCTAssertFalse(reply.isToolError, reply.resultText)
        XCTAssertTrue(reply.resultText.contains("got no answer from the user"), reply.resultText)
        XCTAssertGreaterThanOrEqual(waited, 1.8, "the key waited for the card")
        XCTAssertLessThan(waited, 15, "and no longer than the card's own timeout")
        XCTAssertEqual(tab.state.url?.path, CardWaitPages.start)
    }

    /// `browser_script`: the click inside the script waits too, and the next step reads the new page.
    func testBrowserScriptClickToAnotherSiteCarriesOn() async throws {
        try await cardWaitRig()
        let client = try mcpClient()
        _ = await client.initialize()
        let (_, snapshot) = try await startPage(client)
        let link = try XCTUnwrap(realRef("link", "Learn more", in: snapshot), snapshot)

        let code = """
        const clicked = aere.click("\(link)");
        print(clicked.split("\\n")[0]);
        print(aere.read({mode: "text"}).includes("\(CardWaitPages.landingHeading)") ? "landed" : "not landed");
        """
        let pending = PendingReply<[String: Any]>()
        let call = Task { @MainActor in
            pending.value = await client.call(AgentMCPTools.scriptTool, ["code": code, "timeout": 50], timeout: 120)
        }
        try await answerCard("aere.agentGrant.allow", after: 4) { pending.value != nil }
        await call.value
        let reply = try XCTUnwrap(pending.value, "the script answered")
        XCTAssertFalse(reply.isToolError, reply.resultText)
        XCTAssertTrue(reply.resultText.contains("→ nav "), reply.resultText)
        XCTAssertTrue(reply.resultText.contains("landed"), reply.resultText)
        XCTAssertFalse(reply.resultText.contains("not landed"), reply.resultText)
    }

    // MARK: Card time doesn't count toward a script's limit

    /// `aere script --timeout 5` whose navigate waits 8 s on a card isn't stopped; time without a card still is.
    func testCommandLineScriptTimeoutLeavesOutCardTime() async throws {
        try await cardWaitRig()
        useAgentKey(name: "Aere Browser Dev (aere command line)", always: true, via: "cli")
        let script = """
        aere.navigate(\(String(reflecting: landingOnB)));
        print(aere.read({mode: "text"}).includes("\(CardWaitPages.landingHeading)") ? "landed" : "not landed");
        """
        let pending = PendingReply<CLIResult>()
        let run = Task { @MainActor in pending.value = try? await self.runCLI(["script", "--timeout", "5", "-e", script], timeout: 60) }
        try await answerCard("aere.agentGrant.allow", after: 8) { pending.value != nil }
        await run.value
        let ran = try XCTUnwrap(pending.value, "the script ended")
        XCTAssertEqual(ran.code, 0, ran.stderr)
        XCTAssertTrue(ran.stdout.contains("landed"), ran.stdout)
        XCTAssertFalse(ran.stdout.contains("not landed"), ran.stdout)
        XCTAssertFalse(ran.stderr.contains("Script stopped"), ran.stderr)

        // Without a card the limit is as before.
        let looping = try await runCLI(["script", "--timeout", "1", "-e", #"print("looping"); while (true) {}"#], timeout: 15)
        XCTAssertEqual(looping.code, 1)
        XCTAssertTrue(looping.stderr.hasPrefix("Script stopped after 1 s"), looping.stderr)
    }

    /// `browser_script` with a 5 s limit whose navigate waits 8 s on a card finishes (Aere's own backstop waits too).
    func testBrowserScriptLimitLeavesOutCardTime() async throws {
        try await cardWaitRig()
        let client = try mcpClient()
        _ = await client.initialize()
        let code = """
        aere.navigate(\(String(reflecting: landingOnB)));
        print(aere.read({mode: "text"}).includes("\(CardWaitPages.landingHeading)") ? "landed" : "not landed");
        """
        let pending = PendingReply<[String: Any]>()
        let call = Task { @MainActor in
            pending.value = await client.call(AgentMCPTools.scriptTool, ["code": code, "timeout": 5], timeout: 120)
        }
        try await answerCard("aere.agentGrant.allow", after: 8) { pending.value != nil }
        await call.value
        let reply = try XCTUnwrap(pending.value, "the script answered")
        XCTAssertFalse(reply.isToolError, reply.resultText)
        XCTAssertTrue(reply.resultText.contains("landed"), reply.resultText)
        XCTAssertFalse(reply.resultText.contains("not landed"), reply.resultText)
        XCTAssertFalse(reply.resultText.contains("stopped"), reply.resultText)
    }
}

/// Pages for the card-wait tests: a start page on the fixture's first origin whose link and form go to the second.
nonisolated enum CardWaitPages {
    static let start = "/cardwait/start"
    static let landing = "/cardwait/landing"
    static let landingHeading = "Landing Heading 4471"

    static func register(on server: LocalHTTPFixtureServer) {
        let b = server.secondaryBaseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        server.registerRoute(start) { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Card Wait Start</title></head><body>
            <h1>Start</h1>
            <p><a href="\(b)\(landing)">Learn more</a></p>
            <form action="\(b)\(landing)" method="get"><input name="q" aria-label="Query"></form>
            </body></html>
            """)
        }
        server.registerRoute(landing) { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Card Wait Landing</title></head><body>
            <h1>\(landingHeading)</h1><p>A number of pages like this one exist for tests.</p>
            </body></html>
            """)
        }
    }
}

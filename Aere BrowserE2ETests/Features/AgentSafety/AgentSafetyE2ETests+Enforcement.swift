@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18 Phase 2, grants-enforcement) The navigation gate against real WebKit: redirects, meta refresh, script
/// navigation, pop-ups, form posts, frames, external schemes, downloads, the typed address, strict mode. Each escape is
/// refused on a real page load and shows in the audit log.
extension AgentSafetyE2ETests {
    // MARK: Helpers

    /// Lets a refused load settle (a denied navigation produces no event to wait for).
    func settle(_ seconds: Double = 0.7) async throws { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

    /// A page of A under `session` with A readable (the session's own origin).
    func gatedRig(_ path: String = "/safety/home", level: AgentGrantLevel = .read, session: SafetyFakeSession) async throws -> SafetyRig {
        let rig = try await makeRig(urlA(path), session: session)
        preGrant(originA, level, session: session)
        return rig
    }

    func gateRows(_ session: SafetyFakeSession, containing text: String) async -> [AgentAuditEntry] {
        await auditRows(session: session).filter { $0.action.contains(text) }
    }

    // MARK: Redirects

    /// A granted page's 302 to another site asks on a card (2026-12-18; it was refused outright before): nothing is
    /// fetched there while the card is up, and Deny keeps the page where it was.
    func testRedirectToUngrantedOriginIsRefused() async throws {
        let session = try startSafety()
        let rig = try await gatedRig(session: session)
        rig.tab.load(urlA("/safety/redirect-to-b"))
        let card = try await waitForCard()
        XCTAssertEqual(card.question, .open(origin: originB))
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/safety/other", origin: .secondary), 0, "nothing fetched while asking")
        try await answerCard("aere.agentGrant.deny")
        try await settle()
        XCTAssertEqual(rig.tab.state.url?.path, "/safety/home", "the page stays")
        XCTAssertEqual(rig.tab.state.url.flatMap { AgentOrigin.string(of: $0) }, originA)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/safety/other", origin: .secondary), 0, "the redirect target was never fetched")
        XCTAssertEqual(safety.presenter.shownCount, 1, "one card for the other site")
        let rows = await gateRows(session, containing: "gate redirect")
        let denied = try XCTUnwrap(rows.first { $0.decision == "asked:deny" }, "\(rows.map(\.decision))")
        XCTAssertEqual(denied.tool, .navigate)
        XCTAssertEqual(denied.action, "gate redirect \(originB)/safety/other")

        // A redirect inside the granted origin goes through.
        rig.tab.load(urlA("/safety/redirect-local"))
        let awaited8 = await waitForLoad(of: rig.tab, title: "Safety A Other")
        XCTAssertTrue(awaited8)
        let allowed = await gateRows(session, containing: "gate redirect \(originA)/safety/a-other")
        XCTAssertTrue(allowed.contains { $0.decision == "allowed" }, "\(allowed)")

        // Calls and gate decisions share the log; a call's own decision text is kept, bounded to one line.
        var read = AgentStep(tool: .read)
        read.mode = .text
        safety.audit(read, on: rig.tab, session: session, decision: "allowed\nsecond line", authorization: nil)
        let log = await auditRows(session: session)
        XCTAssertTrue(log.contains { $0.action.hasPrefix("gate navigation \(originA)/safety/redirect-to-b") && $0.decision == "allowed" }, "\(log.map(\.action))")
        let call = try XCTUnwrap(log.first { $0.action == "read text" })
        XCTAssertFalse(call.decision.contains("\n"))
        XCTAssertEqual(call.origin, originA)
    }

    /// Without any agent control the same redirect is untouched.
    func testOrdinaryTabsAreNotGated() async throws {
        let session = try startSafety()
        registerSafetyRoutes()
        let opened = try await openTabAndWait(urlA("/safety/redirect-to-b"))
        XCTAssertEqual(opened.state.title, "Safety Other")
        XCTAssertEqual(safety.presenter.shownCount, 0)
        let rows = await auditRows(session: session)
        XCTAssertTrue(rows.isEmpty)
    }

    // MARK: Scripts and meta refresh (the card)

    func testScriptNavigationToUngrantedOriginAsksAndDenyStays() async throws {
        let session = try startSafety()
        let rig = try await gatedRig("/safety/js-location", session: session)
        rig.tab.load(urlA("/safety/js-location"))
        let card = try await waitForCard()
        XCTAssertEqual(card.question, .open(origin: originB), "the card names the destination")
        try await Task.sleep(nanoseconds: 120_000_000)
        try await clickCard("aere.agentGrant.deny")
        try await settle()
        XCTAssertEqual(rig.tab.state.url?.path, "/safety/js-location")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/safety/other", origin: .secondary), 0)
        let rows = await gateRows(session, containing: "gate navigation \(originB)/safety/other")
        XCTAssertTrue(rows.contains { $0.decision == "asked:deny" && $0.origin == originB }, "\(rows)")
        XCTAssertNil(safety.grants.coverage(origin: originB, needed: .read, session: session))
    }

    func testMetaRefreshAsksAndReadOnceLetsItLoad() async throws {
        let session = try startSafety()
        let rig = try await gatedRig(session: session)
        rig.tab.load(urlA("/safety/meta"))
        _ = try await waitForCard()
        try await answerCard("aere.agentGrant.read", scope: "once")
        let awaited9 = await waitForLoad(of: rig.tab, title: "Safety Other", timeout: 8)
        XCTAssertTrue(awaited9)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/safety/other", origin: .secondary), 1)
        let rows = await gateRows(session, containing: "gate navigation \(originB)/safety/other")
        XCTAssertTrue(rows.contains { $0.decision == "asked:read" && $0.grantScope == .once }, "\(rows)")
        // Once is spent: the next navigation there asks again.
        XCTAssertNil(safety.grants.coverage(origin: originB, needed: .read, session: session))
    }

    /// The user typing the address in an agent tab is the other way to a grant (read, for the session).
    func testTypedAddressGrantsRead() async throws {
        let session = try startSafety()
        let rig = try await gatedRig(session: session)
        let url = urlB("/safety/other")
        rig.tab.load(url)  // not typed: asks
        _ = try await waitForCard()
        try await Task.sleep(nanoseconds: 120_000_000)
        try await clickCard("aere.agentGrant.deny")
        let awaited10 = await cardIsGone()
        XCTAssertTrue(awaited10)
        let shown = safety.presenter.shownCount
        AgentSafety.userTyped(url, in: rig.tab)
        rig.tab.load(url)
        let awaited11 = await waitForLoad(of: rig.tab, title: "Safety Other", timeout: 8)
        XCTAssertTrue(awaited11)
        XCTAssertEqual(safety.presenter.shownCount, shown, "no card for a typed address")
        XCTAssertEqual(safety.grants.coverage(origin: originB, needed: .read, session: session), AgentCoverage(level: .read, scope: .session))
        XCTAssertNil(safety.grants.coverage(origin: originB, needed: .act, session: session), "typing an address grants read, not act")
        let rows = await auditRows(session: session)
        XCTAssertTrue(rows.contains { $0.action == "user typed \(originB)/safety/other" && $0.grantScope == .session })
        // A hard-blocked address typed by the user still grants nothing.
        AgentSafety.userTyped(urlC("/checkout"), in: rig.tab)
        XCTAssertNil(safety.grants.coverage(origin: originC, needed: .read, session: session))
    }

    // MARK: Pop-ups

    func testPopupsNeedAGrantedDestinationAndJoinTheSession() async throws {
        let session = try startSafety()
        let rig = try await gatedRig("/safety/popup", session: session)
        rig.tab.load(urlA("/safety/popup"))
        _ = await waitForLoad(of: rig.tab, title: "Safety Popup")
        let workspace = try self.workspace
        let before = workspace.items.count
        let clicked = try await clickElement("#open", in: rig.webView)
        XCTAssertTrue(clicked)
        try await settle()
        let linked = try await clickElement("#blank", in: rig.webView)
        XCTAssertTrue(linked)
        try await settle()
        XCTAssertEqual(workspace.items.count, before, "no tab opened for an ungranted pop-up")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/safety/other", origin: .secondary), 0)
        XCTAssertEqual(safety.presenter.shownCount, 0, "a pop-up can't ask")
        let denied = await gateRows(session, containing: "gate popup")
        XCTAssertTrue(denied.contains { $0.decision.hasPrefix("denied:") && $0.decision.contains("pop-up") }, "\(denied)")

        preGrant(originB, .read, session: session)
        let ok = try await clickElement("#blank", in: rig.webView)
        XCTAssertTrue(ok)
        let opened = await waitUntil(timeout: 8) { workspace.items.count > before }
        XCTAssertTrue(opened, "a granted destination opens")
        XCTAssertEqual(safety.adoptedChildren, 1)
        let child = try XCTUnwrap(workspace.items.values.compactMap { $0.tab as? WebKitTab }.first { $0.state.agentControl?.sessionID == session.id && $0 !== rig.tab })
        XCTAssertEqual(child.state.agentControl?.sessionID, session.id, "the pop-up belongs to the session")
        let loaded = await waitUntil(timeout: 8) { child.state.title == "Safety Other" }
        XCTAssertTrue(loaded)
        child.state.agentControl = nil
    }

    // MARK: Forms

    func testFormPostsNeedActOnTheDestination() async throws {
        let session = try startSafety()
        let rig = try await gatedRig("/safety/forms", session: session)
        rig.tab.load(urlA("/safety/forms"))
        _ = await waitForLoad(of: rig.tab, title: "Safety Forms")
        func submit(_ id: String) async throws {
            _ = try await evaluateJavaScript("document.getElementById('\(id)').submit(); 0", in: rig.webView)
        }

        // Same origin, only read: asks for act; deny = nothing is sent.
        try await submit("postA")
        var card = try await waitForCard()
        XCTAssertEqual(card.question, .act(origin: originA))
        try await Task.sleep(nanoseconds: 120_000_000)
        try await clickCard("aere.agentGrant.deny")
        try await settle()
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/safety/post-sink", origin: .primary), 0)
        XCTAssertEqual(rig.tab.state.url?.path, "/safety/forms")

        // Read and act: the POST goes.
        try await submit("postA")
        card = try await waitForCard()
        try await answerCard("aere.agentGrant.act", scope: "task")
        let awaited12 = await waitForLoad(of: rig.tab, title: "Safety Posted", timeout: 8)
        XCTAssertTrue(awaited12)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/safety/post-sink", origin: .primary), 1)
        XCTAssertNotNil(card)

        // Cross-origin POST while the page has act: the destination decides. No grant there = refused without a card.
        rig.tab.load(urlA("/safety/forms"))
        _ = await waitForLoad(of: rig.tab, title: "Safety Forms")
        let shown = safety.presenter.shownCount
        try await submit("postB")
        try await settle()
        XCTAssertEqual(safety.presenter.shownCount, shown)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/safety/post-sink", origin: .secondary), 0)
        XCTAssertEqual(rig.tab.state.url?.path, "/safety/forms")
        // Read there: only the act card can unlock it; deny keeps it out.
        preGrant(originB, .read, session: session)
        try await submit("postB")
        card = try await waitForCard()
        XCTAssertEqual(card.question, .act(origin: originB))
        try await Task.sleep(nanoseconds: 120_000_000)
        try await clickCard("aere.agentGrant.deny")
        try await settle()
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/safety/post-sink", origin: .secondary), 0)
        let rows = await gateRows(session, containing: "gate formSubmission")
        XCTAssertTrue(rows.contains { $0.decision.hasPrefix("denied:") && $0.origin == originB }, "\(rows)")
        XCTAssertTrue(rows.contains { $0.decision == "asked:deny" && $0.origin == originB }, "\(rows)")

        // A GET form is a navigation: asks to open the destination.
        rig.tab.load(urlA("/safety/forms"))
        _ = await waitForLoad(of: rig.tab, title: "Safety Forms")
        safety.grants.sessionDidEnd(session.id)
        preGrant(originA, .read, session: session)
        try await submit("getB")
        card = try await waitForCard()
        XCTAssertEqual(card.question, .open(origin: originB))
        try await Task.sleep(nanoseconds: 120_000_000)
        try await clickCard("aere.agentGrant.deny")
        try await settle()
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/safety/other", origin: .secondary), 0)
    }

    // MARK: Frames

    func testFrameLoadsButFrameActionsNeedTheFrameOrigin() async throws {
        let session = try startSafety()
        let rig = try await gatedRig("/safety/frame", level: .act, session: session)
        rig.tab.load(urlA("/safety/frame"))
        _ = await waitForLoad(of: rig.tab, title: "Safety Frame")
        let loaded = await waitUntil(timeout: 8) { self.fixtureServer.requestCount(matchingPath: "/safety/framed", origin: .secondary) >= 1 }
        let frameRows = await auditRows(session: session)
        XCTAssertTrue(loaded, "a subframe of another origin loads (its actions are what's checked) \(frameRows.map { $0.action + " " + $0.decision })")
        XCTAssertEqual(safety.presenter.shownCount, 0)
        let rows = await gateRows(session, containing: "gate navigation (subframe) \(originB)/safety/framed")
        XCTAssertTrue(rows.contains { $0.decision == "allowed" }, "\(rows)")

        // Acting in it: the fake driver says the ref lives in B's frame.
        let driver = SafetyFakeDriver()
        driver.targets["f1"] = AgentTargetInfo(ref: "f1", frameOrigin: originB, isMainFrame: false, fieldKind: .text)
        AgentServices.shared.driver = driver
        let task = authorizeTask(step(.click, ref: "f1"), rig)
        let card = try await waitForCard()
        XCTAssertEqual(card.question, .open(origin: originB))
        try await Task.sleep(nanoseconds: 120_000_000)
        try await clickCard("aere.agentGrant.deny")
        await expectAgentError(.notGranted, containing: "localhost") { _ = try await task.value }
        // The refused call, audited by the session the way it would: the frame is named.
        safety.audit(step(.click, ref: "f1"), on: rig.tab, session: session, decision: "denied:notGranted", authorization: nil)
        let audited = await auditRows(session: session)
        XCTAssertTrue(audited.contains { $0.action == "click f1" && $0.decision == "denied:notGranted" && $0.origin == originA }, "\(audited.map(\.action))")
    }

    // MARK: External schemes, downloads

    func testExternalSchemesAreNeverOpened() async throws {
        let session = try startSafety()
        let rig = try await gatedRig("/safety/mailto", session: session)
        rig.tab.load(urlA("/safety/mailto"))
        _ = await waitForLoad(of: rig.tab, title: "Safety Mailto")
        let engine = AereAppController.shared.engine
        let before = engine.externallyOpenedURLs.count
        for id in ["#mail", "#zoom"] {
            let clicked = try await clickElement(id, in: rig.webView)
            XCTAssertTrue(clicked)
            try await settle(0.4)
        }
        XCTAssertEqual(engine.externallyOpenedURLs.count, before, "no other app was opened")
        XCTAssertEqual(safety.presenter.shownCount, 0, "external schemes never ask")
        let rows = await gateRows(session, containing: "gate externalScheme")
        XCTAssertGreaterThanOrEqual(rows.filter { $0.decision.hasPrefix("denied:") }.count, 2, "\(rows)")
        XCTAssertFalse(rows.contains { $0.action.contains("example.com") }, "nothing of the address but its scheme")
    }

    func testDownloadsAsk() async throws {
        let session = try startSafety()
        let rig = try await gatedRig("/safety/download", session: session)
        rig.tab.load(urlA("/safety/download"))
        _ = await waitForLoad(of: rig.tab, title: "Safety Download")
        let engine = AereAppController.shared.engine
        let before = engine.downloads.items.count
        var clicked = try await clickElement("#dl", in: rig.webView)
        XCTAssertTrue(clicked)
        var card = try await waitForCard()
        XCTAssertEqual(card.question, .download(origin: originA, fileName: "file.bin"))
        let window = try XCTUnwrap(card.window)
        XCTAssertTrue(driver.findViews(identifier: "aere.agentGrant.scope", in: window).isEmpty, "a download card has no duration")
        try await Task.sleep(nanoseconds: 120_000_000)
        try await clickCard("aere.agentGrant.deny")
        try await settle()
        XCTAssertEqual(engine.downloads.items.count, before, "denied: nothing downloaded")
        let rows = await gateRows(session, containing: "gate download")
        XCTAssertTrue(rows.contains { $0.decision == "asked:deny" }, "\(rows)")

        clicked = try await clickElement("#dl", in: rig.webView)
        XCTAssertTrue(clicked)
        card = try await waitForCard()
        try await Task.sleep(nanoseconds: 120_000_000)
        try await clickCard("aere.agentGrant.allow")
        let started = await waitUntil(timeout: 8) { engine.downloads.items.count > before }
        XCTAssertTrue(started, "allowed: the download starts")
        XCTAssertNil(safety.grants.coverage(origin: originA, needed: .act, session: session), "a download answer grants nothing else")
    }

    // MARK: Strict mode

    func testStrictModeBlocksThirdPartyRequestsExceptGrantedOrigins() async throws {
        let session = try startSafety()
        let rig = try await gatedRig(session: session)
        func load(_ name: String) async {
            rig.tab.load(urlA("/safety/pixel-page?p=\(name)"))
            _ = await waitForLoad(of: rig.tab, title: "Safety Pixel")
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        func hits(_ name: String) -> Int { fixtureServer.requestCount(matchingPath: "/safety/\(name).png", origin: .secondary) }

        await load("pixel0")
        XCTAssertEqual(hits("pixel0"), 1, "baseline: the third-party image loads")

        // As the switch in Settings does it: the session follows at its next step.
        AereSettings.shared.setAgentsStrict(true)
        defer { AereSettings.shared.setAgentsStrict(false) }
        await safety.followStrictSetting(session)
        XCTAssertGreaterThanOrEqual(safety.strict.compileCount, 1)
        XCTAssertTrue(safety.strict.isEnabled(session.id))
        await load("pixel1")
        XCTAssertEqual(hits("pixel1"), 0, "strict mode: a third-party request to an ungranted origin is blocked; compile error: \(String(describing: safety.strict.lastCompileError)) attached=\(safety.strict.attachedCount(session.id))")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/safety/pixel-page", origin: .primary), 2, "first-party pages load")

        // A grant for the origin lets its requests through again (the list is recompiled).
        let compiles = safety.strict.compileCount
        preGrant(originB, .read, session: session)
        safety.strictRefreshIfNeeded(session)
        _ = await waitUntil(timeout: 8) { self.safety.strict.compileCount > compiles }
        await load("pixel2")
        XCTAssertEqual(hits("pixel2"), 1, "a granted origin is allowed through")

        AereSettings.shared.setAgentsStrict(false)
        await safety.followStrictSetting(session)
        XCTAssertFalse(safety.strict.isEnabled(session.id))

        // On again, but WebKit refuses the list: the step stops instead of going on unprotected.
        AereSettings.shared.setAgentsStrict(true)
        safety.strict.makeRules = { _ in "no list" }
        do {
            _ = try await safety.authorizeNavigation(to: urlA("/safety/pixel-page"), in: rig.tab, session: session)
            XCTFail("a step without strict mode's list")
        } catch {
            XCTAssertEqual((error as? AgentError)?.code, .blocked, "\(error)")
        }
        safety.strict.makeRules = { AgentStrictMode.rulesJSON(grantedOrigins: $0) }
        _ = try await safety.authorizeNavigation(to: urlA("/safety/pixel-page"), in: rig.tab, session: session)
        XCTAssertTrue(safety.strict.isReady(session.id), "the next step makes it")
        AereSettings.shared.setAgentsStrict(false)
        await safety.followStrictSetting(session)
        await load("pixel3")
        XCTAssertEqual(hits("pixel3"), 1, "off again: nothing is blocked")
    }
}

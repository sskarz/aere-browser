@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (2026-12-18, agent benchmark) `--agent-grant-origins=` (AgentLaunchGrants.swift) never lifts a hard block: on an origin
/// the launch pre-granted, password / card / code fields are refused, a checkout page on screen refuses every tool, uploads
/// get no folder and a download still asks on its card. The parsing, client and memory rules are unit tests
/// (`AgentLaunchGrantsUnitTests`).
extension AgentSafetyE2ETests {
    /// Puts origin A under a launch grant for `session`, as the switch does for the one approved Connect key.
    private func launchGrant(_ session: SafetyFakeSession) {
        let clientID = AgentClientTokens.clientID(forToken: AgentClientTokens.newToken())
        session.agent = AgentIdentity(displayName: "Claude Code (bench)", clientID: clientID, kind: .mcp, version: nil)
        AgentLaunchGrants.isStillApproved = { $0 == clientID }
        AgentLaunchGrants.apply(.active(AgentLaunchGrantPlan(origins: [originA], clientID: clientID,
                                                             clientName: "Claude Code (bench)", kind: .mcp)))
        addTeardownBlock { @MainActor in AgentLaunchGrants.resetForTests() }
    }

    func testLaunchGrantNeverLiftsFieldPageOrUploadBlocks() async throws {
        let session = try startSafety()
        launchGrant(session)
        XCTAssertEqual(safety.grants.coverage(origin: originA, needed: .act, session: session), AgentCoverage(level: .act, scope: .session))
        let driver = SafetyFakeDriver()
        AgentServices.shared.driver = driver
        let rig = try await makeRig(urlA("/safety/home"), session: session)
        func target(_ ref: AgentRef, _ kind: AgentFieldKind) {
            driver.targets[ref] = AgentTargetInfo(ref: ref, frameOrigin: originA, isMainFrame: true, fieldKind: kind)
        }
        target("b1", .text)
        target("b2", .password)
        target("b3", .card)
        target("b4", .oneTimeCode)

        let ok = try await safety.authorize(step(.type, ref: "b1", text: "hello"), on: rig.tab, session: session)
        XCTAssertEqual(ok.scope, .session, "the launch grant covers an ordinary field without a card")
        for ref in ["b2", "b3", "b4"] as [AgentRef] {
            await expectAgentError(.blocked, containing: "password, card or one-time-code") {
                _ = try await safety.authorize(step(.type, ref: ref, text: "SECRET"), on: rig.tab, session: session)
            }
        }
        var fill = AgentStep(tool: .fill)
        fill.fields = [AgentFillField(ref: "b1", value: "a"), AgentFillField(ref: "b3", value: "4111111111111111")]
        await expectAgentError(.blocked) { _ = try await safety.authorize(fill, on: rig.tab, session: session) }

        // Checkout and payment addresses on the granted origin, and such a page already on screen.
        for path in ["/payment", "/billing"] {
            await expectAgentError(.blocked) { _ = try await safety.authorizeNavigation(to: urlA(path), in: nil, session: session) }
        }
        let payment = try await makeRig(urlA("/payment"), session: session)
        for tool in [AgentTool.read, .click, .type, .screenshot] {
            await expectAgentError(.blocked, containing: "pay") {
                _ = try await safety.authorize(step(tool, ref: "b1", text: "x"), on: payment.tab, session: session)
            }
        }
        XCTAssertTrue(safety.uploadFolders(for: AgentTabID(rig.tab.id)).isEmpty, "uploads: no folder, every upload refused")
        XCTAssertEqual(safety.presenter.shownCount, 0, "hard blocks never ask")
    }

    /// `testDownloadsAsk` with the launch grant in place of a card answer: the download card still comes, Deny saves nothing.
    func testLaunchGrantStillAsksForDownloads() async throws {
        let session = try startSafety()
        launchGrant(session)
        let rig = try await makeRig(urlA("/safety/download"), session: session)
        rig.tab.load(urlA("/safety/download"))
        _ = await waitForLoad(of: rig.tab, title: "Safety Download")
        XCTAssertEqual(safety.presenter.shownCount, 0, "the page itself loads on the launch grant")
        let engine = AereAppController.shared.engine
        let before = engine.downloads.items.count
        let clicked = try await clickElement("#dl", in: rig.webView)
        XCTAssertTrue(clicked)
        let card = try await waitForCard()
        XCTAssertEqual(card.question, .download(origin: originA, fileName: "file.bin"))
        try await answerCard("aere.agentGrant.deny")
        try await settle()
        XCTAssertEqual(engine.downloads.items.count, before, "denied: nothing downloaded")
        let rows = await gateRows(session, containing: "gate download")
        XCTAssertTrue(rows.contains { $0.decision == "asked:deny" }, "\(rows)")
    }

    /// The switch never answers the checkout card: opening one asks, Deny refuses, and a page already
    /// on a checkout asks too.
    func testLaunchGrantStillAsksForACheckout() async throws {
        let session = try startSafety()
        launchGrant(session)
        let rig = try await makeRig(urlA("/safety/home"), session: session)   // the launch grant alone, no pre-grant
        XCTAssertEqual(safety.presenter.shownCount, 0)
        let opening = Task { @MainActor in try await self.safety.authorizeNavigation(to: self.urlA("/checkout"), in: rig.tab, session: session) }
        let card = try await waitForCard()
        XCTAssertEqual(card.question, .checkout(origin: originA))
        try await answerCard("aere.agentGrant.deny")
        do {
            _ = try await opening.value
            XCTFail("a checkout opened on the launch grant alone")
        } catch let error as AgentError {
            XCTAssertEqual(error.code, .notGranted)
        }
        XCTAssertFalse(safety.hasCheckoutPass(rig.tab, session: session.id))
        _ = await cardIsGone()
        _ = try await rig.webView.evaluateJavaScript("history.pushState(null, '', '/checkout'); 1")
        let moved = await waitUntil(timeout: 3) { rig.tab.state.currentItemURL?.path == "/checkout" }
        XCTAssertTrue(moved)
        let read = Task { @MainActor in try await self.safety.authorize(self.step(.read), on: rig.tab, session: session) }
        let second = try await waitForCard()
        XCTAssertEqual(second.question, .checkout(origin: originA))
        try await answerCard("aere.agentGrant.deny")
        do {
            _ = try await read.value
            XCTFail("a checkout page was read on the launch grant alone")
        } catch let error as AgentError {
            XCTAssertEqual(error.code, .notGranted)
        }
    }
}

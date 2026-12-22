//
//  AgentSafetyE2ETests+Checkout.swift
//  Aere BrowserE2ETests
//
//  (2026-12-22) A shop's checkout asks the person for every order (AgentSafety+Checkout.swift), and a text file the agent
//  opens on an allowed site is shown instead of downloaded.
//

import AppKit
import XCTest
@testable import Aere_Browser

extension AgentSafetyE2ETests {
    private func opening(_ url: URL, in tab: WebKitTab, _ session: SafetyFakeSession) -> Task<AgentAuthorization, Error> {
        Task { @MainActor in try await self.safety.authorizeNavigation(to: url, in: tab, session: session) }
    }

    /// Whatever the shop's grant ("Always allow" included), each checkout is a question of its own; the answer covers that
    /// checkout in that tab and ends when the tab leaves it.
    func testEveryCheckoutAsksAndTheAnswerEndsWithIt() async throws {
        let session = try startSafety()
        preGrant(originA, .act, scope: .folder, session: session)
        let rig = try await gatedRig(session: session)

        let first = opening(urlA("/checkout"), in: rig.tab, session)
        let card = try await waitForCard()
        XCTAssertEqual(card.question, .checkout(origin: originA))
        let window = try XCTUnwrap(card.window)
        XCTAssertTrue(driver.findViews(identifier: "aere.agentGrant.always", in: window).isEmpty, "an order is never allowed for always")
        try await Task.sleep(nanoseconds: 120_000_000)
        try await clickCard("aere.agentGrant.allow")
        let allowed = try await first.value
        XCTAssertEqual(allowed.scope, .once)
        rig.tab.load(urlA("/checkout"))
        let opened = await waitForLoad(of: rig.tab, title: "Safety Checkout", timeout: 8)
        XCTAssertTrue(opened)
        _ = try await safety.authorize(step(.read), on: rig.tab, session: session)
        _ = try await safety.authorize(step(.key), on: rig.tab, session: session)
        XCTAssertEqual(safety.presenter.shownCount, 1, "one question for the whole checkout")
        AgentSafety.setRunAllowed(true, for: session.id)
        await expectAgentError(.blocked, containing: "checkout") { _ = try await safety.authorize(step(.run), on: rig.tab, session: session) }

        // Another tab has no share in it.
        let other = try await gatedRig(session: session)
        XCTAssertFalse(safety.hasCheckoutPass(originA, tab: other.tab, session: session.id))

        // The tab leaves: the next checkout asks again, also when the page itself opens it.
        rig.tab.load(urlA("/safety/home"))
        let left = await waitUntil(timeout: 8) { rig.tab.state.currentItemURL?.path == "/safety/home" }
        XCTAssertTrue(left)
        rig.tab.load(urlA("/checkout"))
        let second = try await waitForCard()
        XCTAssertEqual(second.question, .checkout(origin: originA))
        try await answerCard("aere.agentGrant.deny")
        let gone = await cardIsGone()
        XCTAssertTrue(gone)
        XCTAssertEqual(rig.tab.state.currentItemURL?.path, "/safety/home", "refused: the page stays")
        let rows = await auditRows(session: session)
        XCTAssertTrue(rows.contains { $0.action == "card checkout \(originA)" && $0.decision == "asked:act" && $0.grantScope == .once })
    }

    /// Opening a checkout address again is a new order, a no is final for the call, and an app that changes its address to a
    /// checkout without a load asks at the next call.
    func testACheckoutIsAskedAboutAgainAndRefused() async throws {
        let session = try startSafety()
        preGrant(originA, .act, session: session)
        let rig = try await gatedRig(session: session)
        safety.grantCheckout(originA, tab: rig.tab, session: session.id)
        let again = opening(urlA("/checkout"), in: rig.tab, session)
        _ = try await waitForCard()
        try await answerCard("aere.agentGrant.deny")
        do {
            _ = try await again.value
            XCTFail("refused")
        } catch let error as AgentError {
            XCTAssertEqual(error.code, .notGranted)
        }
        safety.dropCheckouts(of: session.id)
        _ = try await rig.webView.evaluateJavaScript("history.pushState(null, '', '/checkout'); 1")
        let moved = await waitUntil(timeout: 3) { rig.tab.state.currentItemURL?.path == "/checkout" }
        XCTAssertTrue(moved)
        let read = Task { @MainActor in try await self.safety.authorize(self.step(.read), on: rig.tab, session: session) }
        let card = try await waitForCard()
        XCTAssertEqual(card.question, .checkout(origin: originA))
        try await answerCard("aere.agentGrant.deny")
        do {
            _ = try await read.value
            XCTFail("the page isn't read")
        } catch let error as AgentError {
            XCTAssertEqual(error.code, .notGranted)
        }
        XCTAssertFalse(safety.hasReadGrant(originA, on: rig.tab, session: session), "the shop's grant doesn't cover its checkout")
    }

    /// A CSV export the agent opens is shown as text on a site it may read; a page's own download, and HTML sent as a file,
    /// still ask.
    func testATextFileIsReadWithoutADownload() async throws {
        _ = realRig()
        for (name, type) in [("export.csv", "text/csv; charset=utf-8"), ("export.html", "text/html; charset=utf-8")] {
            fixtureServer.registerRoute("/safety/\(name)") { _ in
                LocalHTTPFixtureServer.HTTPResponse(contentType: type, headers: ["Content-Disposition": "attachment; filename=\"\(name)\""],
                                                    body: Data("item,total\nLamp,40\nDesk,250\n".utf8))
            }
        }
        let session = try await openAgentSession()
        let tab = try await formTab(session, level: .read)
        let before = AereAppController.shared.engine.downloads.items.count
        let shown = safety.presenter.shownCount
        let reply = try await session.navigate(fixtureURL("/safety/export.csv").absoluteString, tab: AgentTabID(tab.id), newTab: false)
        XCTAssertTrue(reply.effect.hasPrefix("ok navigate"), reply.effect)
        let text = try await XCTUnwrap(tab.webView).evaluateJavaScript("document.body.innerText") as? String
        XCTAssertTrue(text?.contains("Desk,250") == true, text ?? "nil")
        XCTAssertEqual(safety.presenter.shownCount, shown, "nothing to ask")
        XCTAssertEqual(AereAppController.shared.engine.downloads.items.count, before, "nothing saved")

        // The same file, opened by the page: a download, which asks.
        _ = try await XCTUnwrap(tab.webView).evaluateJavaScript("location.href = '/safety/export.csv?again'; 1")
        let card = try await waitForCard()
        XCTAssertEqual(card.question, .download(origin: originA, fileName: "export.csv"))
        try await answerCard("aere.agentGrant.deny")
        _ = await cardIsGone()
        // HTML sent as a file would run as one of the site's pages.
        do {
            _ = try await session.navigate(fixtureURL("/safety/export.html").absoluteString, tab: AgentTabID(tab.id), newTab: false)
            XCTFail("HTML sent as a file isn't shown")
        } catch let error as AgentError {
            XCTAssertEqual(error.code, .pageError)
        }
        try await answerCard("aere.agentGrant.deny")
        XCTAssertEqual(AereAppController.shared.engine.downloads.items.count, before)
    }
}

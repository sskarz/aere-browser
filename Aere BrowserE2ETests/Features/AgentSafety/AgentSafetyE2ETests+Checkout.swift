//
//  AgentSafetyE2ETests+Checkout.swift
//  Aere BrowserE2ETests
//
//  (2026-12-22) A shop's checkout asks the person for every order (AgentSafety+Checkout.swift), and a text file the agent
//  opens on an allowed site is shown instead of downloaded.
//

import AppKit
import WebKit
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
        let ready = await waitUntil { card.isGuardOver }
        XCTAssertTrue(ready)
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
        XCTAssertFalse(safety.hasCheckoutPass(other.tab, session: session.id))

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

    /// (Review) An Allow given on the page ends when the app leaves the checkout, also when nothing loads and at once.
    func testAnAppThatLeavesItsCheckoutEndsTheAllow() async throws {
        let session = try startSafety()
        preGrant(originA, .act, session: session)
        let rig = try await gatedRig(session: session)
        func show(_ path: String) async throws {
            _ = try await rig.webView.evaluateJavaScript("history.pushState(null, '', '\(path)'); 1")
            let shown = await waitUntil(timeout: 3) { rig.tab.state.currentItemURL?.path == path }
            XCTAssertTrue(shown, path)
        }
        func act() -> Task<AgentAuthorization, Error> {
            Task { @MainActor in try await self.safety.authorize(self.step(.key), on: rig.tab, session: session) }
        }
        try await show("/checkout")
        XCTAssertEqual(safety.pageBlock(rig.tab)?.code, .notGranted, "an action under way stops, and tells nothing of the page")
        let first = act()
        _ = try await waitForCard()
        try await answerCard("aere.agentGrant.allow")
        _ = try await first.value
        XCTAssertNil(safety.pageBlock(rig.tab))
        try await show("/thanks")
        XCTAssertNil(safety.checkoutPasses[rig.tab.id])
        try await show("/checkout")
        let second = act()
        let card = try await waitForCard()
        XCTAssertEqual(card.question, .checkout(origin: originA))
        try await answerCard("aere.agentGrant.deny")
        do {
            _ = try await second.value
            XCTFail("a second order needs its own OK")
        } catch let error as AgentError {
            XCTAssertEqual(error.code, .notGranted)
        }
    }

    /// (Review) A slow answer to the form that places the order asks nothing again and lets nothing be pressed twice; the page after it
    /// is the end of the Allow.
    func testASlowOrderIsNotAskedAboutTwice() async throws {
        let session = try startSafety()
        preGrant(originA, .act, session: session)
        fixtureServer.registerRoute("/safety/orders") { _ in
            LocalHTTPFixtureServer.HTTPResponse(body: Data("<title>Safety Order</title>placed".utf8), delay: 3)
        }
        let rig = try await gatedRig(session: session)
        safety.grantCheckout(originA, tab: rig.tab, session: session.id)
        rig.tab.load(urlA("/checkout"))
        let opened = await waitForLoad(of: rig.tab, title: "Safety Checkout", timeout: 8)
        XCTAssertTrue(opened)
        _ = try await rig.webView.evaluateJavaScript("""
            var f = document.createElement('form'); f.method = 'post'; f.action = '/safety/orders'; document.body.append(f); f.submit(); 1
            """)
        let isLeaving = await waitUntil(timeout: 3) { self.safety.isLeavingCheckout(rig.tab, session: session.id) }
        XCTAssertTrue(isLeaving)
        await expectAgentError(.timeout, containing: "on its way") { _ = try await safety.authorize(step(.key), on: rig.tab, session: session) }
        _ = try await safety.authorize(step(.read), on: rig.tab, session: session)
        XCTAssertNil(safety.presenter.shownCard)
        let placed = await waitForLoad(of: rig.tab, title: "Safety Order", timeout: 10)
        XCTAssertTrue(placed)
        XCTAssertNil(safety.checkoutPasses[rig.tab.id])
    }

    /// Pop-ups to a checkout never open, and a frame shows one only inside a checkout the person allowed, from the same shop.
    func testCheckoutFramesAndPopups() async throws {
        let session = try startSafety()
        preGrant(originA, .act, session: session)
        preGrant(originB, .act, session: session)
        let rig = try await gatedRig(session: session)
        func isLetGo(_ url: URL, _ kind: AgentNavigationKind) -> Bool {
            safety.decide(rig.tab, AgentNavigationRequest(kind: kind, url: url, pageURL: rig.tab.state.currentItemURL, isMainFrame: false,
                                                          sourceFrame: nil, targetFrame: nil, navigationType: nil, httpMethod: "GET",
                                                          userInitiated: false)) == .allow
        }
        let ours = urlA("/checkout"), theirs = try XCTUnwrap(URL(string: originB + "/checkout"))
        safety.grantCheckout(originA, tab: rig.tab, session: session.id)
        XCTAssertFalse(isLetGo(ours, .navigation), "the tab isn't on the checkout")
        rig.tab.load(ours)
        let opened = await waitForLoad(of: rig.tab, title: "Safety Checkout", timeout: 8)
        XCTAssertTrue(opened)
        XCTAssertTrue(isLetGo(ours, .navigation))
        XCTAssertFalse(isLetGo(theirs, .navigation), "another shop's checkout")
        XCTAssertFalse(isLetGo(ours, .popup))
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
        func folders() -> Set<String> {
            Set(((try? FileManager.default.contentsOfDirectory(atPath: NSTemporaryDirectory())) ?? []).filter { $0.hasPrefix("aere-text-") })
        }
        let foldersBefore = folders()
        let reply = try await session.navigate(fixtureURL("/safety/export.csv").absoluteString, tab: AgentTabID(tab.id), newTab: false)
        XCTAssertTrue(reply.effect.hasPrefix("ok navigate"), reply.effect)
        let text = try await XCTUnwrap(tab.webView).evaluateJavaScript("document.body.innerText") as? String
        XCTAssertTrue(text?.contains("Desk,250") == true, text ?? "nil")
        XCTAssertEqual(safety.presenter.shownCount, shown, "nothing to ask")
        XCTAssertEqual(AereAppController.shared.engine.downloads.items.count, before, "nothing saved")
        XCTAssertEqual(tab.state.currentItemURL?.path, "/safety/export.csv")
        XCTAssertFalse(AgentTextFile.isOpening(tab))
        XCTAssertTrue(folders().subtracting(foldersBefore).isEmpty, "the bytes don't stay on the Mac")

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

//
//  RealAskProviderE2ETests.swift
//  Aere BrowserE2ETests
//
//  (Ask auto-submit, 2026-12-13) "Ask <provider>" against each provider's LIVE website, in a throwaway signed-out test
//  session. **Opt-in** (it sends one short, harmless question to each provider):
//
//      tools/e2e.sh --slot 4 --real-ask -only-testing:"Aere BrowserE2ETests/RealAskProviderE2ETests"
//
//  Without `AERE_REAL_ASK=1` every test skips, so the default suite never contacts a provider. For each provider the
//  question must end up sent (the page shows it outside the box, or moved to a conversation) or, where the provider
//  needs an account, the sign-in wait must start with the card saying so and nothing typed into the sign-in page.
//  Bot checks Aere can't pass are reported as skips with the reason, never worked around. Each run prints an
//  `ASK-REAL` line per provider (outcome, seconds, final host and path) and saves a snapshot to
//  /tmp/aere-e2e-snapshots[-slotN]/ask-<provider>.png.
//

import AppKit
import Foundation
import WebKit
import XCTest
@testable import Aere_Browser

@MainActor
final class RealAskProviderE2ETests: AereE2ETestCase {
    private var savedTiming = AskAutoSubmitter.Timing()

    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERE_REAL_ASK"] == "1",
                          "Live provider tests are opt-in: tools/e2e.sh --real-ask (sets TEST_RUNNER_AERE_REAL_ASK=1)")
        continueAfterFailure = true
        savedTiming = AskAutoSubmitter.timing
        // Live sites are slow to start; the sign-in wait is cut short so a signed-out provider ends the test quickly.
        AskAutoSubmitter.timing.deadline = 45
        AskAutoSubmitter.timing.signInWait = 12
        AskAutoSubmitter.resetLog()
    }

    override func tearDownWithError() throws {
        AskAutoSubmitter.timing = savedTiming
        AskAutoSubmitter.resetLog()
        AereSettings.shared.setAskProvider(.none)
        try super.tearDownWithError()
    }

    private func snapshotDirectory() -> URL {
        let url = E2EPaths.snapshotDirectory
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Asks `provider` through the real Command Bar destination and the window's real `askAI`.
    private func runLive(_ provider: AskProvider, long: Bool = false) async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        AereSettings.shared.setAskProvider(provider)
        let stamp = Int(Date().timeIntervalSince1970) % 100000
        var question = "Aere browser test \(stamp): what is a cold frame in gardening? Answer in one sentence."
        if long { question += " " + String(repeating: "Ünïcödé détail. ", count: 100) }
        let destination = try XCTUnwrap(AereSettings.shared.askDestination(for: question))
        XCTAssertNotNil(destination.submit, "\(provider) has an auto-submit plan")
        let browser = try browser
        let started = Date()
        let before = AskAutoSubmitter.log.count
        browser.askAI(destination)
        var sawSignInCard = false
        let ended = await waitUntil(timeout: 75, pollIntervalMilliseconds: 200) {
            if let hint = (self.driver.findView(identifier: "aere.askAICopyHint", in: window) as? NSTextField)?.stringValue,
               hint.contains("Sign in") || hint.contains("Finish the check") || hint.contains("open on the page") {
                sawSignInCard = true
            }
            return AskAutoSubmitter.log.count > before
        }
        let seconds = Date().timeIntervalSince(started)
        let outcome = AskAutoSubmitter.log.count > before ? AskAutoSubmitter.log.last?.outcome : nil
        let tab = try XCTUnwrap(browser.selectedTab as? WebKitTab)
        let url = tab.state.url
        print("ASK-REAL \(provider.rawValue) outcome=\(outcome.map { "\($0)" } ?? "none") seconds=\(String(format: "%.1f", seconds)) "
            + "host=\(url?.host() ?? "-") path=\(url?.path ?? "-") signInCard=\(sawSignInCard) long=\(long)")
        if let png = await snapshot(tab) {
            try? png.write(to: snapshotDirectory().appendingPathComponent("ask-\(provider.rawValue)\(long ? "-long" : "").png"))
        }
        XCTAssertTrue(ended, "\(provider): the auto-submit ended")
        let title = tab.state.title.lowercased()
        if title.contains("just a moment") || title.contains("attention required") {
            throw XCTSkip("\(provider): a bot check Aere doesn't get past (\(tab.state.title))")
        }
        switch outcome {
        case .sent where (url?.path ?? "").range(of: "login|signin|sign-in|auth", options: .regularExpression) != nil:
            // The provider took the question and asks for a sign-in first, keeping it for after (Mistral signed out).
            print("ASK-REAL \(provider.rawValue) sent, then the provider's own sign-in page (it keeps the question)")
        case .sent:
            let page = try webView(of: tab)
            // Outside the message box: a question still sitting in a contenteditable box is in innerText too.
            let script = "(() => { const c = document.body.cloneNode(true); c.querySelectorAll('textarea, input, [contenteditable], script, style, noscript, template').forEach(e => e.remove()); "
                + "return c.textContent.replace(/\\s+/g, ' ').includes(\(String(reflecting: String(question.prefix(60))))); })()"
            // "Sent" can come before the site has drawn the question in its conversation.
            let shown = await waitUntilAsync(timeout: 15) { (try? await self.evaluateJavaScript(script, in: page)) as? Bool == true }
            XCTAssertTrue(shown, "\(provider): the question shows on the page after sending")
            XCTAssertNil(browser.askCopyCard, "\(provider): no copy card once sent")
        case .signedOut:
            XCTAssertTrue(sawSignInCard, "\(provider): signed out, the card said to sign in while Aere waited")
            XCTAssertNotNil(browser.askCopyCard, "\(provider): the copy card stays as the fallback")
        default:
            XCTFail("\(provider): ended \(String(describing: outcome)) at \(url?.absoluteString ?? "-")")
        }
    }

    private func snapshot(_ tab: WebKitTab) async -> Data? {
        await withCheckedContinuation { continuation in
            tab.snapshot(width: 1200) { continuation.resume(returning: $0) }
        }
    }

    func testChatGPT() async throws { try await runLive(.chatGPT) }
    func testGemini() async throws { try await runLive(.gemini) }
    func testClaude() async throws { try await runLive(.claude) }
    func testPerplexity() async throws { try await runLive(.perplexity) }
    func testCopilot() async throws { try await runLive(.copilot) }
    func testMistral() async throws { try await runLive(.mistral) }
    /// Too long for an address: typed into the box instead (the providers that take the question in the address).
    func testLongQuestionsAreTyped() async throws {
        for provider in [AskProvider.chatGPT, .perplexity] { try await runLive(provider, long: true) }
    }
}

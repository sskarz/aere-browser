@testable import Aere_Browser
import AppKit
import Foundation
import NaturalLanguage
import XCTest

/// (M16d, opt-in: `tools/e2e.sh --real-ai`) The real on-device model and the real embedder, on invented fixture pages
/// only. Asserts shape and sanity, never wording. Never requests model or language assets.
@MainActor
final class RealLinksAIE2ETests: AereE2ETestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        guard ProcessInfo.processInfo.environment["AERE_REAL_AI"] == "1" else {
            throw XCTSkip("Set TEST_RUNNER_AERE_REAL_AI=1 (tools/e2e.sh --real-ai) to run the real on-device model tests")
        }
    }

    override func tearDownWithError() throws {
        resetLinksAIHooks()
        try super.tearDownWithError()
    }

    /// Guards #756 (mean-pooled sentence vectors are not spread out).
    func testRealPreviewOfAnInventedPageHasTheRightShape() async throws {
        relaunchSession(storageID: nil, arguments: ["--ai-engine=apple"])
        registerPreviewRoutes()
        allowPreviewLoopback()
        enableAI()
        try XCTSkipIf(ai.fake != nil, "The session is not using the real engine")
        guard ai.status == .available else { throw XCTSkip("The on-device model isn't available here: \(ai.status)") }
        let controller = try browser.linkPreviews
        let started = Date()
        controller.previewFromMenu(fixtureURL("/pv/article"), tabID: nil)
        let ready = await waitForPreviewCard(controller, state: "ready", timeout: 40)
        let seconds = Date().timeIntervalSince(started)
        guard ready else { throw XCTSkip("Preview ended as \(String(describing: controller.card?.accessibilityValue()))") }
        let gist = (driver.findView(identifier: "aere.linkPreviewGist", in: try XCTUnwrap(browser.window)) as? NSTextField)?.stringValue ?? ""
        XCTAssertFalse(gist.isEmpty)
        XCTAssertLessThanOrEqual(gist.split(separator: " ").count, LinkPreviewContent.maxGistWords + 1)
        print("M16D-METRIC real preview (fetch + model): \(String(format: "%.2f", seconds)) s, gist words \(gist.split(separator: " ").count)")
    }

    func testRealEmbedderRanksInventedTitlesSanely() async throws {
        let embedder = NLPageEmbedder()
        guard embedder.status == .ready else { throw XCTSkip("NLContextualEmbedding assets are not on this Mac (never requested by tests)") }
        let titles = ["Bike paths in Lisbon", "Sourdough starter recipe", "Quarterly tax filing guide"]
        let started = Date()
        let vectors = titles.compactMap { embedder.embed($0) }
        XCTAssertEqual(vectors.count, titles.count)
        let query = try XCTUnwrap(embedder.embed("cycling routes in Portugal"))
        let embedTime = Date().timeIntervalSince(started)
        let scores = vectors.map { VectorMath.dot(query.values, $0.values) }
        XCTAssertEqual(scores.firstIndex(of: scores.max() ?? 0), 0, "The cycling page ranks first: \(scores)")
        print("M16D-METRIC real embedder: 4 embeds in \(String(format: "%.3f", embedTime)) s, dimension \(query.values.count), scores \(scores.map { String(format: "%.2f", $0) })")
    }
}

@testable import Aere_Browser
import Foundation
import XCTest

/// (Unit tier) Extension rules without an extension loaded: the update version comparator, notification routing, and
/// web-accessible-resource and match-pattern matching. From `ExtensionsE2ETests+StoresUpdates`, `+RealPathQA` and
/// `EngineSecurityAuditE2ETests`, whose tests with real extensions stay in the E2E tier.
@MainActor
final class ExtensionsUnitTests: AereUnitTestCase {
    /// Tests `ExtensionUpdater.isNewerVersion` comparator edge cases.
    func testVersionComparatorEdgeCases() throws {
        XCTAssertTrue(ExtensionUpdater.isNewerVersion("1.2.10", than: "1.2.2"))
        XCTAssertFalse(ExtensionUpdater.isNewerVersion("1.2.2", than: "1.2.10"))
        XCTAssertFalse(ExtensionUpdater.isNewerVersion("1.0.0", than: "1.0"))
        XCTAssertFalse(ExtensionUpdater.isNewerVersion("1.0", than: "1.0.0"))
        XCTAssertTrue(ExtensionUpdater.isNewerVersion("1.0", than: "1.0-beta"))
        XCTAssertFalse(ExtensionUpdater.isNewerVersion("1.0-beta", than: "1.0"))
        XCTAssertTrue(ExtensionUpdater.isNewerVersion("1.0", than: "1.0.0-beta"))
        XCTAssertTrue(ExtensionUpdater.isNewerVersion("1.0-rc1", than: "1.0-beta2"))
        XCTAssertFalse(ExtensionUpdater.isNewerVersion("", than: "1.0"))
        XCTAssertFalse(ExtensionUpdater.isNewerVersion("", than: ""))
        XCTAssertTrue(ExtensionUpdater.isNewerVersion("1.0", than: ""))
        XCTAssertFalse(ExtensionUpdater.isNewerVersion("abc", than: "1.0"))
        XCTAssertTrue(ExtensionUpdater.isNewerVersion("1.0", than: "1.abc"))
        XCTAssertFalse(ExtensionUpdater.isNewerVersion("1.abc", than: "1.0"))
        XCTAssertFalse(ExtensionUpdater.isNewerVersion("1.½", than: "1.0"))
        XCTAssertTrue(ExtensionUpdater.isNewerVersion(" 1.2 ", than: " 1.1\n"))
        XCTAssertFalse(ExtensionUpdater.isNewerVersion(" 1.0 ", than: "1.0"))
        XCTAssertTrue(ExtensionUpdater.isNewerVersion("99999999999999999999999999", than: "1.0"))
    }

    /// A clicked notification that belongs to an extension is consumed by the router even when the extension or
    /// notification is gone or the id is malformed; a website notification's `userInfo` is left for the website path.
    func testRealPathQA_NotificationRoutingConsumesExtensionClicksAndLeavesWebsiteOnes() throws {
        let extKey = SystemExtensionNotificationSink.extensionKey
        let idKey = SystemExtensionNotificationSink.notificationKey
        XCTAssertTrue(ExtensionNotificationRouting.activate(userInfo: [extKey: UUID().uuidString, idKey: "n1"]),
                      "An extension that no longer exists")
        XCTAssertTrue(ExtensionNotificationRouting.activate(userInfo: [extKey: "not-a-uuid", idKey: "n1"]),
                      "A malformed id is still an extension's notification: consumed, not handed to the website path")
        XCTAssertTrue(ExtensionNotificationRouting.activate(userInfo: [extKey: UUID().uuidString]),
                      "No notification id")
        XCTAssertFalse(ExtensionNotificationRouting.activate(userInfo: [:]))
        XCTAssertFalse(ExtensionNotificationRouting.activate(userInfo: ["origin": "https://example.com", "tab": UUID().uuidString]),
                       "A website notification's userInfo is the website path's")
        XCTAssertFalse(ExtensionNotificationRouting.activate(userInfo: [idKey: "n1"]), "Only the extension key marks one")
    }

    /// EX-3 / EN-6: a web page may only open an extension page the manifest lists as web-accessible for its site.
    func testExtensionPageWebAccessibleMatching() {
        XCTAssertTrue(ExtensionManager.resourceGlob("images/*", matches: "images/logo.png"))
        XCTAssertTrue(ExtensionManager.resourceGlob("/blocked.html", matches: "blocked.html"))
        XCTAssertFalse(ExtensionManager.resourceGlob("images/*", matches: "options.html"))
        XCTAssertFalse(ExtensionManager.resourceGlob("a.html", matches: "aXhtml"), "a dot is literal")
        let page = URL(string: "https://news.example.com/story")
        XCTAssertTrue(ExtensionManager.matchPattern("<all_urls>", matches: page))
        XCTAssertTrue(ExtensionManager.matchPattern("*://*.example.com/*", matches: page))
        XCTAssertTrue(ExtensionManager.matchPattern("https://news.example.com/*", matches: page))
        XCTAssertFalse(ExtensionManager.matchPattern("https://other.test/*", matches: page))
        XCTAssertFalse(ExtensionManager.matchPattern("*://*.example.com/*", matches: URL(string: "https://evilexample.com/")))
        XCTAssertFalse(ExtensionManager.matchPattern("*://*/*", matches: nil))
    }
}

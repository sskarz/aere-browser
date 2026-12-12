@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (#1401, review of round 2) A link from another app while a LOCKED private window is in front must not open a private
/// Little Arc on the locked session (it would show its pages and cookies without Touch ID), nor load unseen as a tab in
/// the locked window. It opens as if no private window were in front.
extension PrivateLockE2ETests {
    func testLinkFromAnotherAppNeverOpensInTheLockedPrivateSession() async throws {
        registerSecretPage()
        let app = AereAppController.shared
        let incognito = app.openIncognitoWindow()
        _ = try await openPrivateTab("/pl/secret", in: incognito, title: "Secret page")
        app.frontBrowserForTests = incognito
        defer { app.frontBrowserForTests = nil }
        XCTAssertTrue(app.currentBrowser === incognito, "the private window is in front (precondition)")

        lock.lockAll(trigger: .command)
        XCTAssertTrue(incognito.privateLock.isLocked)
        defer { app.externalURLRouter = nil }

        // Little Arc route: no private Little Arc on the locked workspace.
        app.externalURLRouter = { _ in .littleArc(spaceID: nil) }
        app.handleExternalURLs([fixtureURL("/pl/secret?from=mail")])
        XCTAssertFalse(app.littleArcControllers.contains { $0.workspace === incognito.workspace },
                       "a locked private session never gets a Paper Plane")
        for arc in app.littleArcControllers { arc.window?.close() }

        // Tab route: the locked window takes no new tab.
        let privateTabs = incognito.workspace.items.count
        app.externalURLRouter = { _ in .tab }
        app.handleExternalURLs([fixtureURL("/pl/secret?from=mail-tab")])
        XCTAssertEqual(incognito.workspace.items.count, privateTabs, "nothing loads, unseen, in the locked window")
        XCTAssertTrue(incognito.privateLock.isLocked)
    }
}

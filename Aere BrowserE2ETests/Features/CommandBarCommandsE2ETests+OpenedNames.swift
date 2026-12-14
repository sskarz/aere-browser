@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (Decisions 2026-12-13) Intranet names (`jira.acme`, `grafana.k8s`): Return searches and "Open jira.acme" is one row
/// down, until the profile has opened that name; then it opens first and the search is one row down. Never in a private
/// window; Clear Browsing Data and Forget This Site forget it. Also the rename: "incognito" finds New Private Window.
/// (Features/CommandBar/OpenedNameAddresses.swift)
extension CommandBarCommandsE2ETests {
    // MARK: Real keys

    func testOpenedIntranetNameOpensFirstPerProfileAndIsForgotten() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let profileID = browser.currentSpace.profileID

        // Not opened yet: Return searches (the Open row is one down).
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, keyCode: 17, in: window))
        var panel = try XCTUnwrap(commandBarPanel())
        driver.typeKeys("jira.acme", in: panel)
        XCTAssertEqual(browser.commandBar.suggestions.prefix(2).map(\.kind), [.search, .address], describe(browser.commandBar.suggestions))
        driver.pressKey("\u{1b}", keyCode: 53, in: panel)

        // Opened once (the page loaded at http): typing exactly that name opens it first, at once (no History wait).
        OpenedNameAddresses.noteOpened(URL(string: "http://jira.acme/dashboard")!, profileID: profileID)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, keyCode: 17, in: window))
        panel = try XCTUnwrap(commandBarPanel())
        driver.typeKeys("JIRA.acme", in: panel)
        XCTAssertEqual(browser.commandBar.suggestions.first?.action, .open(URL(string: "http://jira.acme")!),
                       describe(browser.commandBar.suggestions))
        XCTAssertEqual(browser.commandBar.suggestions.dropFirst().first?.kind, .search, "Search one row down")
        XCTAssertEqual(browser.commandBar.selectedIndex, 0, "Return opens it")
        if let card = panel.contentView { saveSnapshot(of: card, "addressbar-opened-intranet-name") }
        driver.pressKey("\u{1b}", keyCode: 53, in: panel)
        // Only the exact name: another name of the same kind still searches.
        XCTAssertNil(OpenedNameAddresses.address(for: "wiki.acme", profileID: profileID))
        XCTAssertNil(OpenedNameAddresses.address(for: "jira.acme", profileID: UUID()), "Per profile")

        // A private window never uses (or records) it.
        let incognito = AereAppController.shared.openIncognitoWindow()
        let privateWindow = try XCTUnwrap(incognito.window)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, keyCode: 17, in: privateWindow))
        let privatePanel = try XCTUnwrap(commandBarPanel())
        driver.typeKeys("jira.acme", in: privatePanel)
        XCTAssertEqual(incognito.commandBar.suggestions.first?.kind, .search, describe(incognito.commandBar.suggestions))
        driver.pressKey("\u{1b}", keyCode: 53, in: privatePanel)
        privateWindow.close()

        // Persisted in the app's defaults, and still there after the private window went.
        XCTAssertEqual(OpenedNameAddresses.address(for: "jira.acme", profileID: profileID), URL(string: "http://jira.acme"),
                       "\(String(describing: AereSettings.shared.defaults.dictionary(forKey: OpenedNameAddresses.defaultsKey)))")

        // Forget This Site forgets it; Clear Browsing Data (History) forgets the rest.
        OpenedNameAddresses.noteOpened(URL(string: "https://grafana.k8s/")!, profileID: profileID)
        await browser.workspace.forgetSite(host: "jira.acme", profileID: profileID)
        XCTAssertNil(OpenedNameAddresses.address(for: "jira.acme", profileID: profileID))
        XCTAssertNotNil(OpenedNameAddresses.address(for: "grafana.k8s", profileID: profileID))
        await browser.workspace.clearBrowsingData(profileID: profileID, since: nil, history: true, siteData: false, cache: false)
        XCTAssertNil(OpenedNameAddresses.address(for: "grafana.k8s", profileID: profileID))
    }

    func testNewPrivateWindowFromTheCommandBarByTypingIncognito() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let before = AereAppController.shared.browserControllers.filter(\.isIncognito).count
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, keyCode: 17, in: window))
        let panel = try XCTUnwrap(commandBarPanel())
        driver.typeKeys("incognito", in: panel)
        XCTAssertEqual(browser.commandBar.suggestions.first?.title, "New Private Window", describe(browser.commandBar.suggestions))
        driver.pressReturn(in: panel)
        let opened = await waitUntil(timeout: 5) {
            AereAppController.shared.browserControllers.filter(\.isIncognito).count == before + 1
        }
        XCTAssertTrue(opened, "Return opens a private window")
        let incognito = try XCTUnwrap(AereAppController.shared.browserControllers.last { $0.isIncognito })
        XCTAssertFalse(incognito.window?.title.localizedCaseInsensitiveContains("incognito") ?? true)
        incognito.window?.close()
    }
}

@testable import Aere_Browser
import AereAgentKit
import AppKit
import Darwin
import Foundation
import XCTest

/// App identity and updates: Sparkle stays inert in the Dev host and in tests (status decision, Info.plist, menu item, Settings), Dev / Release build identity (names, storage, ledger rules).
@MainActor
final class AppIdentityE2ETests: AereE2ETestCase {
    // MARK: Tests

    /// Updater inert in the Dev host, status decision, Info.plist feed and key, disabled menu item found by the Command Bar, Settings version and switch.
    ///
    /// Merged from: UpdatesSmokeE2ETests.testUpdaterIsInertInTheDevHost, UpdatesSmokeE2ETests.testStatusDecision, UpdatesSmokeE2ETests.testInfoPlistFeedAndKey, UpdatesSmokeE2ETests.testMenuItemIsDisabledAndCommandBarFindsIt, UpdatesSmokeE2ETests.testSettingsShowsVersionAndDisabledSwitch.
    func testUpdaterStaysInertAndTheUIsaysSo() async throws {
        try scenario("UpdatesSmokeE2ETests.testUpdaterIsInertInTheDevHost") {
            try self.upd_UpdaterIsInertInTheDevHost()
        }
        try scenario("UpdatesSmokeE2ETests.testStatusDecision") {
            try self.resetScenarioState()
            self.upd_StatusDecision()
        }
        try scenario("UpdatesSmokeE2ETests.testInfoPlistFeedAndKey") {
            try self.resetScenarioState()
            try self.upd_InfoPlistFeedAndKey()
        }
        try scenario("UpdatesSmokeE2ETests.testMenuItemIsDisabledAndCommandBarFindsIt") {
            try self.resetScenarioState()
            try self.upd_MenuItemIsDisabledAndCommandBarFindsIt()
        }
        try scenario("UpdatesSmokeE2ETests.testSettingsShowsVersionAndDisabledSwitch") {
            try self.resetScenarioState()
            try self.upd_SettingsShowsVersionAndDisabledSwitch()
        }
    }

    /// (SEC-S1, SEC-W7) Test mode only exists in the Dev build: a Release identity ignores `--ui-testing`, the XCTest
    /// host variable and the storage id, so its data stays in Application Support. The Dev build's
    /// `/tmp/aere-uitest-<id>` folder is 0700, a wider one of ours is narrowed, and a link is refused.
    func testTestModeSwitchesOnlyCountInTheDevBuild() throws {
        let release = AereBuildIdentity(flavor: .release, bundleIdentifier: AereBuildIdentity.releaseBundleIdentifier)
        let shipped = AereLaunchOptions.parse(arguments: ["--ui-testing", "--ui-testing-storage-id=sec-s1-release"],
                                              environment: ["XCTestConfigurationFilePath": "/x"],
                                              createDirectories: false, identity: release)
        XCTAssertFalse(shipped.isXCTestHost)
        XCTAssertFalse(shipped.isUITesting)
        XCTAssertFalse(shipped.explicitStorageID)
        XCTAssertNotEqual(shipped.storageID, "sec-s1-release")
        XCTAssertFalse(shipped.isolatedStorageRoot.path.hasPrefix("/tmp/"), shipped.isolatedStorageRoot.path)

        XCTAssertTrue(AereBuildIdentity.current.isDev)
        XCTAssertTrue(AereBuildIdentity.isXCTestHostProcess, "The E2E host is the Dev build under XCTest")
        XCTAssertTrue(AereBuildIdentity.isTestProcess)

        let id = "sec-s1-\(UUID().uuidString.prefix(8))"
        let dev = AereLaunchOptions.parse(arguments: ["--ui-testing", "--ui-testing-storage-id=\(id)"], environment: [:],
                                          createDirectories: true, identity: AereBuildIdentity.current)
        defer { try? FileManager.default.removeItem(at: dev.isolatedStorageRoot) }
        XCTAssertTrue(dev.isUITesting)
        XCTAssertTrue(dev.explicitStorageID)
        XCTAssertEqual(dev.isolatedStorageRoot.path, "/tmp/aere-uitest-\(id)")
        func mode(_ url: URL) throws -> Int {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            return try XCTUnwrap(attributes[.posixPermissions] as? NSNumber).intValue
        }
        XCTAssertEqual(try mode(dev.isolatedStorageRoot), 0o700)

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dev.isolatedStorageRoot.path)
        XCTAssertTrue(AereLaunchOptions.claimTestStorageRoot(dev.isolatedStorageRoot))
        XCTAssertEqual(try mode(dev.isolatedStorageRoot), 0o700, "A wider folder of ours is narrowed")

        let link = URL(fileURLWithPath: "/tmp/aere-uitest-\(id)-link", isDirectory: true)
        try? FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: dev.isolatedStorageRoot)
        defer { try? FileManager.default.removeItem(at: link) }
        XCTAssertFalse(AereLaunchOptions.claimTestStorageRoot(link), "A link is never used as the test folder")
    }

    /// The test harness's failure evidence (tools/e2e.sh exports it after a failed run): a PNG of each visible app
    /// window and a view tree that names the main window, its frame and the web view's address.
    func testFailureEvidenceHasAWindowPictureAndViewTree() async throws {
        fixtureServer.registerRoute("/evidence") { _ in
            .html("<title>Evidence page</title><p>hello</p>")
        }
        let url = fixtureURL("/evidence")
        try await openTabAndWait(url)
        let window = try XCTUnwrap(browser.window, "Expected the browser window")
        let named = await waitUntil(timeout: 5) {
            FailureEvidence.viewTree(of: window, testName: "t").contains("title=\"Evidence page\"")
        }
        XCTAssertTrue(named, "The view tree names the web view's page title")

        let items = FailureEvidence.capture(testName: "AppIdentityE2ETests/evidence")
        let pictures = items.filter { $0.typeIdentifier == "public.png" }
        let trees = items.filter { $0.name.hasSuffix("-views.txt") }
        XCTAssertFalse(pictures.isEmpty, "At least the main window is pictured")
        XCTAssertEqual(pictures.count, trees.count, "Each pictured window has its view tree")
        let png = try XCTUnwrap(pictures.first?.data)
        XCTAssertEqual(Array(png.prefix(4)), [0x89, 0x50, 0x4E, 0x47], "A real PNG")
        let image = try XCTUnwrap(NSImage(data: png))
        XCTAssertGreaterThanOrEqual(image.size.width, window.frame.width - 1, "The whole window, title bar included")

        let tree = trees.map { String(decoding: $0.data, as: UTF8.self) }.joined()
        XCTAssertTrue(tree.contains("test: AppIdentityE2ETests/evidence"))
        XCTAssertTrue(tree.contains("id=aere.mainWindow"), "The main window is named by its identifier")
        XCTAssertTrue(tree.contains("(WKWebView)") || tree.contains("WKWebView {"), "Web views are listed as web views")
        XCTAssertTrue(tree.contains("id=aere.webView"), "With their identifier")
        XCTAssertTrue(tree.contains(url.absoluteString), "With their address")
        XCTAssertTrue(items.allSatisfy { !$0.name.contains("/") && !$0.name.contains(" ") }, "File names stay plain")
    }

    /// Test host is the Dev app, storage names per identity, Settings shows the Dev build, ledger skips stores of running hosts.
    ///
    /// Merged from: BuildIdentitySmokeE2ETests.testTestHostIsTheDevApp, BuildIdentitySmokeE2ETests.testStorageNamesPerIdentity, BuildIdentitySmokeE2ETests.testSettingsShowsTheDevBuild, BuildIdentitySmokeE2ETests.testLedgerSkipsStoresOfRunningHosts.
    /// Guards lessons: #179, #180.
    func testDevBuildIdentityStorageNamesAndLedgerRules() async throws {
        try scenario("BuildIdentitySmokeE2ETests.testTestHostIsTheDevApp") {
            try self.bid_TestHostIsTheDevApp()
        }
        try scenario("BuildIdentitySmokeE2ETests.testStorageNamesPerIdentity") {
            try self.resetScenarioState()
            self.bid_StorageNamesPerIdentity()
        }
        try scenario("BuildIdentitySmokeE2ETests.testSettingsShowsTheDevBuild") {
            try self.resetScenarioState()
            try self.bid_SettingsShowsTheDevBuild()
        }
        try await scenario("BuildIdentitySmokeE2ETests.testLedgerSkipsStoresOfRunningHosts (#180)") {
            try self.resetScenarioState()
            try await self.bid_LedgerSkipsStoresOfRunningHosts()
        }
    }

    // MARK: Per-scenario setup / teardown (the old classes' overrides)

    // MARK: - From UpdatesSmokeE2ETests

    // Sparkle auto-update and version numbers (docs/features/updates-and-releases.md). The test host is the Dev app, so
    // the updater must be inert here: no Sparkle object, no network, no timers, no alerts. The Release case (active)
    // is checked on the pure decision function, never by creating a real updater.

    private func openSettings() -> (NSWindow, AereSettingsPaneView) {
        let pane = AereSettingsPaneView(frame: NSRect(x: 0, y: 0, width: 480, height: AereSettingsPaneView.height))
        let window = NSWindow(contentRect: pane.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = pane
        window.orderBack(nil)
        pane.layoutSubtreeIfNeeded()
        return (window, pane)
    }

    private func label(_ identifier: String, in window: NSWindow) throws -> NSTextField {
        try XCTUnwrap(driver.findView(identifier: identifier, in: window) as? NSTextField, "Missing label \(identifier)")
    }

    /// In the Dev host the updater is inert for a reason that says so, and nothing reaches Sparkle.
    private func upd_UpdaterIsInertInTheDevHost() throws {
        _ = relaunchSession(storageID: nil)
        let updater = AereAppController.shared.updater
        XCTAssertTrue([.disabledDevBuild, .disabledUnderTests].contains(updater.status), "inert: \(updater.status)")
        XCTAssertFalse(updater.isActive)
        XCTAssertFalse(updater.canCheckForUpdates)
        XCTAssertNotNil(updater.status.reason)

        updater.checkForUpdates()
        XCTAssertEqual(updater.checkRequestCount, 0, "An inert updater never reaches Sparkle")
        updater.automaticallyChecksForUpdates = true
        XCTAssertFalse(updater.automaticallyChecksForUpdates, "An inert updater keeps no automatic-check choice")
        updater.automaticallyDownloadsUpdates = true
        XCTAssertFalse(updater.automaticallyDownloadsUpdates, "An inert updater keeps no automatic-install choice")
        // Sparkle writes this key on its first check; the host never made one.
        XCTAssertNil(UserDefaults.standard.object(forKey: "SULastCheckTime"))
        XCTAssertNil(UserDefaults.standard.object(forKey: "SUHasLaunchedBefore"))
    }

    /// The decision table: Release is active only with a feed and a key, and never under tests.
    private func upd_StatusDecision() {
        let release = AereBuildIdentity(flavor: .release, bundleIdentifier: AereBuildIdentity.releaseBundleIdentifier)
        let dev = AereBuildIdentity(flavor: .dev, bundleIdentifier: AereBuildIdentity.devBundleIdentifier)
        let feed = "https://example.test/appcast.xml"
        let configured: [String: Any] = ["SUFeedURL": feed, "SUPublicEDKey": "AAAA"]
        XCTAssertEqual(AereUpdater.status(identity: release, isTesting: false, info: configured), .active)
        XCTAssertEqual(AereUpdater.status(identity: dev, isTesting: false, info: configured), .disabledDevBuild)
        XCTAssertEqual(AereUpdater.status(identity: dev, isTesting: true, info: configured), .disabledDevBuild)
        XCTAssertEqual(AereUpdater.status(identity: release, isTesting: true, info: configured), .disabledUnderTests)
        XCTAssertEqual(AereUpdater.status(identity: release, isTesting: false, info: [:]), .notConfigured)
        XCTAssertEqual(AereUpdater.status(identity: release, isTesting: false,
                                          info: ["SUFeedURL": feed, "SUPublicEDKey": "  "]), .notConfigured)
        XCTAssertEqual(AereUpdater.status(identity: release, isTesting: false,
                                          info: ["SUFeedURL": "", "SUPublicEDKey": "AAAA"]), .notConfigured)
        XCTAssertEqual(AereUpdater.status(identity: release, isTesting: false,
                                          info: ["SUFeedURL": "http://example.test/appcast.xml", "SUPublicEDKey": "AAAA"]),
                       .notConfigured, "A plain-http feed is refused")
    }

    /// Info.plist carries the feed (on the public repository's `main`, not a release: GitHub's "latest" skips
    /// pre-releases), the schedule, automatic install and the owner's public key, so Release builds are active.
    private func upd_InfoPlistFeedAndKey() throws {
        let info = try XCTUnwrap(Bundle.main.infoDictionary)
        XCTAssertEqual(info["SUFeedURL"] as? String, "https://raw.githubusercontent.com/sskarz/aere-browser/main/appcast.xml")
        XCTAssertEqual(info["SUAutomaticallyUpdate"] as? Bool, true)
        XCTAssertEqual(info["SUEnableAutomaticChecks"] as? Bool, true)
        XCTAssertEqual(info["SUScheduledCheckInterval"] as? Int, 86400)
        let key = (info["SUPublicEDKey"] as? String) ?? "<missing>"
        XCTAssertEqual(Data(base64Encoded: key)?.count, 32, "SUPublicEDKey is a 32-byte Ed25519 public key")
        let release = AereBuildIdentity(flavor: .release, bundleIdentifier: AereBuildIdentity.releaseBundleIdentifier)
        XCTAssertEqual(AereUpdater.status(identity: release, isTesting: false, info: info), .active)
    }

    /// "Check for Updates…" is in the app menu, disabled, and the Command Bar finds it.
    private func upd_MenuItemIsDisabledAndCommandBarFindsIt() throws {
        let window = relaunchSession(storageID: nil)
        guard let mainMenu = NSApp.mainMenu, !mainMenu.items.isEmpty else {
            throw XCTSkip("The test host has no main menu")
        }
        let item = try XCTUnwrap(menuItem(titled: "Check for Updates…", in: mainMenu), "App menu has Check for Updates…")
        item.menu?.update()
        XCTAssertFalse(item.isEnabled, "Disabled while the updater is inert")
        XCTAssertFalse(AppCommand.toolsMenuCommands.contains(.checkForUpdates), "It lives in the app menu, not Tools")
        XCTAssertTrue(try browser.availableCommands.contains(.checkForUpdates))

        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, in: window))
        try typeInCommandBar("check for updates")
        let browser = try browser
        XCTAssertTrue(browser.commandBar.suggestions.contains { $0.action == .command(.checkForUpdates) },
                      "The Command Bar offers Check for Updates")
    }

    /// Settings ▸ General: the switch exists, is off and disabled, and says why; the version label shows the
    /// bundle's version and build.
    private func upd_SettingsShowsVersionAndDisabledSwitch() throws {
        let (window, pane) = openSettings()
        defer { window.close() }
        let toggle = try XCTUnwrap(driver.findView(identifier: "aere.settings.autoUpdateToggle", in: window) as? ScribbleToggle)
        XCTAssertFalse(toggle.isEnabled)
        XCTAssertFalse(toggle.isOn)
        XCTAssertTrue(pane.autoUpdateToggle === toggle)
        let install = try XCTUnwrap(driver.findView(identifier: "aere.settings.autoInstallToggle", in: window) as? ScribbleToggle)
        XCTAssertTrue(pane.autoInstallToggle === install)
        XCTAssertFalse(install.isEnabled, "Automatic install is disabled while the updater is inert")
        XCTAssertFalse(install.isOn)
        let note = try label("aere.settings.autoUpdateNote", in: window)
        XCTAssertFalse(note.isHidden)
        XCTAssertEqual(note.stringValue, AereAppController.shared.updater.status.reason)
        XCTAssertFalse(note.stringValue.isEmpty)

        let info = try XCTUnwrap(Bundle.main.infoDictionary)
        let version = try XCTUnwrap(info["CFBundleShortVersionString"] as? String)
        let build = try XCTUnwrap(info["CFBundleVersion"] as? String)
        let versionLabel = try label("aere.settings.versionLabel", in: window)
        XCTAssertFalse(versionLabel.isHidden)
        XCTAssertEqual(versionLabel.stringValue, "Version \(version) (\(build))")
        XCTAssertEqual(AereSettingsPaneView.versionText(["CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "45"]),
                       "Version 1.2.3 (45)")

        // Neither new row sits outside the pane.
        pane.layoutSubtreeIfNeeded()
        for view in [toggle, note, versionLabel] as [NSView] {
            XCTAssertTrue(pane.bounds.contains(view.frame), "\(view.identifier?.rawValue ?? "?") is inside the pane")
        }
    }

    // MARK: - From BuildIdentitySmokeE2ETests

    // Dev / Release build identities and parallel-safe test runs (docs/features/build-flavors-and-parallel-testing.md).
    // The test host is always the Dev app; Release names are checked on `AereBuildIdentity` values, because the
    // Release app is never run under tests.

    /// The host is "Aere Browser Dev" with a Dev bundle id (plus this run's slot suffix), and every name derived
    /// from it — test defaults suite, data-store folder, ledger, snapshot folder — follows the bundle id.
    private func bid_TestHostIsTheDevApp() throws {
        let identity = AereBuildIdentity.current
        let bundle = Bundle.main
        XCTAssertEqual(identity.flavor, .dev)
        XCTAssertEqual(bundle.infoDictionary?["AereBuildFlavor"] as? String, "dev")
        XCTAssertEqual(identity.bundleIdentifier, bundle.bundleIdentifier)
        XCTAssertEqual(identity.bundleIdentifier, AereBuildIdentity.devBundleIdentifier + identity.bundleSuffix)
        XCTAssertNotEqual(identity.bundleIdentifier, AereBuildIdentity.releaseBundleIdentifier, "Tests never run as Release")
        XCTAssertEqual(bundle.infoDictionary?["CFBundleName"] as? String, "Aere Browser Dev")
        XCTAssertEqual(bundle.infoDictionary?["CFBundleDisplayName"] as? String, "Aere Browser Dev")
        XCTAssertEqual(bundle.bundleURL.lastPathComponent, "Aere Browser Dev.app")
        XCTAssertEqual(identity.appName, "Aere Browser Dev")

        let options = AereAppController.shared.launchOptions
        XCTAssertEqual(options.userDefaultsSuiteName, "\(identity.bundleIdentifier).uitest.\(options.storageID)")
        XCTAssertTrue(TestDataStoreLedger.dataStoreDirectory.path
            .hasSuffix("/Library/WebKit/\(identity.bundleIdentifier)/WebsiteDataStore"))
        XCTAssertEqual(TestDataStoreLedger.url.path, "/tmp/aere-test-datastores-\(identity.bundleIdentifier).txt")
        if let slot = identity.slot {
            XCTAssertEqual(E2EPaths.snapshotDirectory.path, "/tmp/aere-e2e-snapshots-\(slot)")
        } else {
            XCTAssertEqual(E2EPaths.snapshotDirectory.path, "/tmp/aere-e2e-snapshots")
        }
    }

    /// Release keeps exactly the names it had before the split; Dev and each slot get their own.
    private func bid_StorageNamesPerIdentity() {
        let release = AereBuildIdentity(flavor: .release, bundleIdentifier: AereBuildIdentity.releaseBundleIdentifier)
        XCTAssertEqual(release.appName, "Aere Browser")
        XCTAssertEqual(release.shortName, "Aere")
        XCTAssertEqual(release.storageFolderName, "Aere Browser")
        XCTAssertEqual(release.keychainServicePrefix, "com.sanskarthapa.Aere-Browser.passwords.")
        XCTAssertNil(release.slot)

        let dev = AereBuildIdentity(flavor: .dev, bundleIdentifier: AereBuildIdentity.devBundleIdentifier)
        XCTAssertEqual(dev.storageFolderName, "Aere Browser Dev")
        XCTAssertEqual(dev.keychainServicePrefix, "com.sanskarthapa.Aere-Browser.dev.passwords.")
        XCTAssertEqual(dev.shortName, "Aere Browser Dev")

        let slot = AereBuildIdentity(flavor: .dev, bundleIdentifier: "com.sanskarthapa.Aere-Browser.dev.slot2",
                                     bundleSuffix: ".slot2")
        XCTAssertEqual(slot.slot, "slot2")
        XCTAssertEqual(slot.storageFolderName, "Aere Browser Dev slot2")
        XCTAssertEqual(slot.keychainServicePrefix, "com.sanskarthapa.Aere-Browser.dev.slot2.passwords.")

        // The Keychain store and the launch options use the running identity, never a literal.
        XCTAssertEqual(KeychainPasswordStore.servicePrefix, AereBuildIdentity.current.keychainServicePrefix)
        XCTAssertNotEqual(KeychainPasswordStore.servicePrefix, release.keychainServicePrefix)

        // Suffixes are one safe segment.
        for good in ["", ".slot1", ".slot42", ".a-b"] { XCTAssertTrue(AgentSocketPath.isSafeSuffix(good), good) }
        for bad in ["slot1", ".slot/1", "..", "./x", ".slot 1", ".é", "." + String(repeating: "x", count: 40)] {
            XCTAssertFalse(AgentSocketPath.isSafeSuffix(bad), bad)
        }
        // A build without the Info.plist key: only the Release id counts as Release.
        XCTAssertEqual(AereBuildIdentity(bundle: Bundle(for: Self.self)).flavor, .dev)
    }

    /// Settings says which app this is, and the default-browser button names the Dev app.
    private func bid_SettingsShowsTheDevBuild() throws {
        let pane = AereSettingsPaneView(frame: NSRect(x: 0, y: 0, width: 480, height: AereSettingsPaneView.height))
        pane.layoutSubtreeIfNeeded()
        let label = pane.buildLabel
        XCTAssertEqual(label.identifier?.rawValue, "aere.settings.buildLabel")
        XCTAssertFalse(label.isHidden)
        XCTAssertEqual(label.stringValue, "Dev build · \(AereBuildIdentity.current.bundleIdentifier)")
        XCTAssertGreaterThanOrEqual(label.frame.width, label.fittingSize.width - 1.5, "The label fits")
        let title = try XCTUnwrap(pane.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == "Settings" })
        XCTAssertLessThanOrEqual(title.frame.maxX, label.frame.minX, "Title and label don't overlap")
        let button = try XCTUnwrap(pane.defaultBrowserButton)
        XCTAssertEqual(button.title, "Make Aere Browser Dev Your Default Browser")
    }

    /// (#180) Ledger lines carry the host's pid; a store owned by another running host is never stale, a store of
    /// an exited host is, and old pid-less lines still parse.
    private func bid_LedgerSkipsStoresOfRunningHosts() async throws {
        let entries = TestDataStoreLedger.parse("""
        6F1E4C2A-0000-4000-8000-000000000001 \(getpid())
        6F1E4C2A-0000-4000-8000-000000000002
        not-a-uuid 12
        6F1E4C2A-0000-4000-8000-000000000003 999999
        """)
        XCTAssertEqual(entries.count, 3)
        XCTAssertEqual(entries[0].pid, getpid())
        XCTAssertNil(entries[1].pid)
        XCTAssertEqual(entries[2].pid, 999_999)
        XCTAssertTrue(TestDataStoreLedger.isRunning(getpid()))
        XCTAssertTrue(TestDataStoreLedger.isRunning(1), "launchd: running even though we may not signal it")
        XCTAssertFalse(TestDataStoreLedger.isRunning(0))

        // A dead child's pid is not running.
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try child.run()
        child.waitUntilExit()
        XCTAssertFalse(TestDataStoreLedger.isRunning(child.processIdentifier))

        // A page in the session's profile opens its persistent store: it is listed with this pid, and a sweep
        // that doesn't exclude it still leaves it alone because this host is running.
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let own = WebKitTabEngine.instantiatedDataStoreIDs
        XCTAssertFalse(own.isEmpty, "The session opened a persistent profile store")
        let listed = TestDataStoreLedger.entries().filter { own.contains($0.id) }
        XCTAssertFalse(listed.isEmpty, "Own stores are in the ledger")
        XCTAssertTrue(listed.allSatisfy { $0.pid == getpid() }, "\(listed)")
        XCTAssertTrue(TestDataStoreLedger.staleIDs(excluding: []).isDisjoint(with: own), "Never stale while the host runs")
    }

}

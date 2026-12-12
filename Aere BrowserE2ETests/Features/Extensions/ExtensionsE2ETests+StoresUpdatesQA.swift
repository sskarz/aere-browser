@testable import Aere_Browser
import AppKit
import Foundation
import os
import WebKit
import XCTest

/// Real-store QA round (2026-12-08): what the updater may touch, what a store update that asks for more may do,
/// where an AMO package may come from, and what the one-click button trusts. Fixture / loopback only.
extension ExtensionsE2ETests {
    // MARK: Helpers

    private func qa_zip(in scratch: URL, files: [String: String]) throws -> Data {
        var writer = ZipFixtureWriter()
        for (name, content) in files.sorted(by: { $0.key < $1.key }) {
            writer.add(name, content)
        }
        let url = scratch.appendingPathComponent("pkg-\(UUID().uuidString.prefix(6)).zip", isDirectory: false)
        try writer.write(to: url)
        return try Data(contentsOf: url)
    }

    private func qa_files(name: String, version: String, permissions: [String] = ["tabs"], hosts: [String] = [],
                          extra: [String] = []) -> [String: String] {
        let perms = permissions.map { "\"\($0)\"" }.joined(separator: ", ")
        let hostField = hosts.isEmpty ? "" : ",\n  \"host_permissions\": [\(hosts.map { "\"\($0)\"" }.joined(separator: ", "))]"
        let extraFields = extra.isEmpty ? "" : ",\n  " + extra.joined(separator: ",\n  ")
        let manifest = """
        {
          "manifest_version": 3,
          "name": "\(name)",
          "version": "\(version)",
          "permissions": [\(perms)]\(hostField),
          "action": { "default_title": "\(name)" }\(extraFields)
        }
        """
        return ["manifest.json": manifest]
    }

    private nonisolated static func qa_omaha(appID: String, version: String, codebase: String) -> LocalHTTPFixtureServer.HTTPResponse {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gupdate xmlns="http://www.google.com/update2/response" protocol="2.0">
          <app appid="\(appID)"><updatecheck status="ok" codebase="\(codebase)" version="\(version)" /></app>
        </gupdate>
        """
        return .init(contentType: "application/xml", body: Data(xml.utf8))
    }

    private func qa_cardCount(in window: NSWindow) -> Int {
        driver.findViews(identifier: "aere.extensionPermissionCard", in: window).count
    }

    // MARK: Updater scope

    /// A record made by an older build can hold a self-declared Gecko id shaped like a Chrome id (a local folder, no
    /// store, no CRX proof). The updater must not look that id up in the Web Store and replace the extension.
    func testUpdaterNeverTreatsAChromeShapedLocalIDAsAStoreItem() async throws {
        let scratch = try makeScratchDirectory("qa-local-id")
        defer { try? FileManager.default.removeItem(at: scratch) }
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try self.browser
        let manager = try extensionManager
        let profileID = browser.currentSpace.profileID

        let lookalike = CRXFixtureWriter.Key.newECDSA().extensionID
        let folder = scratch.appendingPathComponent("local-ext", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = qa_files(name: "Local Lookalike", version: "1.0", extra: [
            "\"browser_specific_settings\": { \"gecko\": { \"id\": \"\(lookalike)\" } }",
        ])
        for (name, content) in files { try Data(content.utf8).write(to: folder.appendingPathComponent(name)) }
        let record = try await installAndAllow(folder, named: "Local Lookalike", in: browser)
        XCTAssertEqual(record.sourceStore, "local")
        // (#931) Installs no longer store a Chrome-shaped Gecko id as crxID; a build-377 record still can hold one,
        // so the test writes it the way that build did.
        XCTAssertNil(record.crxID, "A self-declared Chrome-shaped Gecko id is not stored as crxID (#931)")
        AereAppController.shared.workspace?.extensions.updateMetadata(record.id, crxID: .some(lookalike))
        let oldStyle = try extensionRecord(named: "Local Lookalike")
        XCTAssertEqual(oldStyle.crxID, lookalike, "Precondition: a build-377-style record holds the self-declared id")

        fixtureServer.registerRoute("/qa/local/omaha") { _ in
            Self.qa_omaha(appID: lookalike, version: "9.0", codebase: "https://clients2.googleusercontent.com/crx/blobs/x.crx")
        }
        manager.omahaUpdateTemplate = fixtureURL("/qa/local/omaha").absoluteString
        let result = await manager.updater.checkForUpdates(profileID: profileID)
        XCTAssertEqual(result.checkedCount, 0, "A local record without a store update address is not store-managed")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/qa/local/omaha"), 0, "The store was never asked about it")
        XCTAssertEqual(try extensionRecord(named: "Local Lookalike").version, "1.0")
    }

    // MARK: New permissions on update

    /// An update that adds permissions or site access keeps them off until the user says yes (Chrome disables the
    /// extension until then; here it keeps running with only what was approved). Same permissions: no card.
    func testStoreUpdateThatAddsPermissionsAsksAgain() async throws {
        let scratch = try makeScratchDirectory("qa-perm-update")
        defer { try? FileManager.default.removeItem(at: scratch) }
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try self.browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager
        let profileID = browser.currentSpace.profileID

        let key = CRXFixtureWriter.Key.newECDSA()
        let id = key.extensionID
        func crx(_ version: String, _ perms: [String], _ hosts: [String]) throws -> Data {
            CRXFixtureWriter.make(zip: try qa_zip(in: scratch, files: qa_files(name: "Perm Update", version: version,
                                                                                 permissions: perms, hosts: hosts)),
                                  signers: [key])
        }
        let packages: [String: Data] = [
            "1.0": try crx("1.0", ["tabs"], []),
            "2.0": try crx("2.0", ["tabs", "storage"], ["http://example.com/*"]),
            "3.0": try crx("3.0", ["tabs", "storage", "alarms"], ["http://example.com/*"]),
            "4.0": try crx("4.0", ["tabs", "storage", "alarms"], ["http://example.com/*"]),
        ]
        for (version, data) in packages {
            fixtureServer.registerRoute("/qa/perm/\(version).crx") { _ in
                .init(contentType: "application/x-chrome-extension", body: data)
            }
        }
        let target = OSAllocatedUnfairLock(initialState: "1.0")
        let base = fixtureURL("/qa/perm/").absoluteString
        fixtureServer.registerRoute("/qa/perm/omaha") { _ in
            let version = target.withLock { $0 }
            return Self.qa_omaha(appID: id, version: version, codebase: base + version + ".crx")
        }
        manager.storeDownloadTemplate = fixtureURL("/qa/perm/1.0.crx").absoluteString + "?id=%s"
        manager.omahaUpdateTemplate = fixtureURL("/qa/perm/omaha").absoluteString

        manager.installFromStore(id, profileID: profileID, presenter: browser)
        await answerExtensionPermission(allow: true, in: window)
        try await waitForExtensionsIdle()
        let v1 = try extensionRecord(named: "Perm Update")
        XCTAssertTrue(v1.grantedPermissions.contains("tabs"))

        // 2.0 adds `storage` and example.com: applied, but nothing new is granted until the card is answered.
        target.withLock { $0 = "2.0" }
        let r2 = await manager.updater.checkForUpdates(profileID: profileID)
        XCTAssertEqual(r2.updatedCount, 1)
        try await waitForExtensionsIdle()
        var rec = try extensionRecord(named: "Perm Update")
        XCTAssertEqual(rec.version, "2.0")
        XCTAssertFalse(rec.grantedPermissions.contains("storage"), "New permission not granted before the user answers")
        XCTAssertFalse(rec.grantedMatchPatterns.contains("http://example.com/*"))
        XCTAssertEqual(manager.context(for: rec.id)?.hasPermission(.storage), false)
        try await Task.sleep(for: .milliseconds(600))  // update cards ignore presses for 0.5 s (EX-6)
        await answerExtensionPermission(allow: false, in: window)
        let denied = await waitUntil(timeout: 5) {
            (try? self.extensionRecord(named: "Perm Update"))?.deniedPermissions.contains("storage") == true
        }
        XCTAssertTrue(denied, "Deny is stored")
        rec = try extensionRecord(named: "Perm Update")
        XCTAssertTrue(rec.deniedMatchPatterns.contains("http://example.com/*"))
        XCTAssertTrue(rec.grantedPermissions.contains("tabs"), "What was granted before stays granted")
        XCTAssertFalse(rec.grantedPermissions.contains("storage"))
        try await waitForExtensionsIdle()
        XCTAssertEqual(manager.context(for: rec.id)?.hasPermission(.storage), false)

        // 3.0 adds `alarms`: only that one is asked about, and Allow grants it.
        target.withLock { $0 = "3.0" }
        let r3 = await manager.updater.checkForUpdates(profileID: profileID)
        XCTAssertEqual(r3.updatedCount, 1)
        try await waitForExtensionsIdle()
        XCTAssertFalse(try extensionRecord(named: "Perm Update").grantedPermissions.contains("alarms"))
        try await Task.sleep(for: .milliseconds(600))  // update cards ignore presses for 0.5 s (EX-6)
        await answerExtensionPermission(allow: true, in: window)
        let allowed = await waitUntil(timeout: 5) {
            (try? self.extensionRecord(named: "Perm Update"))?.grantedPermissions.contains("alarms") == true
        }
        XCTAssertTrue(allowed, "Allow is stored")
        rec = try extensionRecord(named: "Perm Update")
        XCTAssertTrue(rec.deniedPermissions.contains("storage"), "An earlier denial is not asked again or cleared")
        try await waitForExtensionsIdle()
        XCTAssertEqual(manager.context(for: rec.id)?.hasPermission(.alarms), true)
        let gone = await waitUntil(timeout: 3) { self.qa_cardCount(in: window) == 0 }
        XCTAssertTrue(gone, "The card closed")

        // 4.0 asks for nothing new: no card.
        target.withLock { $0 = "4.0" }
        let r4 = await manager.updater.checkForUpdates(profileID: profileID)
        XCTAssertEqual(r4.updatedCount, 1)
        try await waitForExtensionsIdle()
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(qa_cardCount(in: window), 0, "An update with the same permissions asks nothing")
        XCTAssertEqual(try extensionRecord(named: "Perm Update").version, "4.0")
    }

    // MARK: AMO hosts

    /// An AMO package may only come from Mozilla's own https hosts; the metadata's file address is untrusted.
    func testAMOMetadataFileAddressMustBeOnMozillaHosts() throws {
        let amoMeta = try XCTUnwrap(URL(string: "https://addons.mozilla.org/api/v5/addons/addon/x/"))
        func json(_ url: String) -> Data {
            Data("{\"current_version\":{\"version\":\"1.0\",\"file\":{\"url\":\"\(url)\"}}}".utf8)
        }
        for bad in ["https://evil.example/a.xpi",
                    "https://addons.mozilla.org.evil.example/a.xpi",
                    "https://evil.example/addons.mozilla.org/a.xpi",
                    "https://mozilla.net.evil.example/a.xpi",
                    "https://evilmozilla.net/a.xpi",
                    "https://user@evil.example/a.xpi",
                    "file:///etc/passwd",
                    "http://addons.mozilla.org/a.xpi",
                    "http://127.0.0.1:1/a.xpi"] {
            XCTAssertThrowsError(try FirefoxAMOStore.parseAddonMetadata(json(bad), relativeTo: amoMeta), bad)
        }
        for good in ["https://addons.mozilla.org/firefox/downloads/file/1/a.xpi",
                     "https://addons.cdn.mozilla.net/user-media/addons/1/a.xpi"] {
            XCTAssertNoThrow(try FirefoxAMOStore.parseAddonMetadata(json(good), relativeTo: amoMeta), good)
        }
        // The fixture store (loopback metadata) keeps working with a loopback package.
        let local = try XCTUnwrap(URL(string: "http://127.0.0.1:9/api/x/"))
        XCTAssertNoThrow(try FirefoxAMOStore.parseAddonMetadata(json("http://127.0.0.1:9/a.xpi"), relativeTo: local))
    }

    // MARK: One-click button

    /// The id comes from the page's PATH at click time. An id only in the query / fragment is not a store item, and a
    /// message that names an id the address doesn't contain installs nothing.
    func testOneClickIDMustBeInThePathNotTheQueryOrFragment() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try self.browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager
        let id = CRXFixtureWriter.Key.newECDSA().extensionID
        manager.storeDownloadTemplate = fixtureURL("/qa/never.crx").absoluteString + "?id=%s"
        manager.amoMetadataTemplate = fixtureURL("/qa/never-amo").absoluteString + "/%s/"
        manager.storeFixtureHosts = ["127.0.0.1": .auto]
        fixtureServer.registerRoute("/detail/qa-noid") { _ in
            .html("<!doctype html><html><head><title>NoID</title></head><body><button id=\"b\">Add to Chrome</button></body></html>")
        }
        fixtureServer.registerRoute("/en-US/firefox/addon/qa-other/") { _ in
            .html("<!doctype html><html><head><title>Other</title></head><body><button id=\"b\" class=\"AMInstallButton-button\">Add to Firefox</button></body></html>")
        }
        let forge: (String) -> String = { payload in
            "window.webkit.messageHandlers.aereExtensionStore.postMessage(\(payload)); 0"
        }
        for suffix in ["?id=\(id)", "#\(id)", "?x=/\(id)"] {
            let tab = try await openTabAndWait(fixtureURL("/detail/qa-noid" + suffix))
            let web = try webView(of: tab)
            try await Task.sleep(for: .milliseconds(300))
            let text = try await driver.evaluateJavaScript("document.getElementById('b').textContent", in: web) as? String
            XCTAssertEqual(text, "Add to Chrome", "No id in the path: the button is not rewritten (\(suffix))")
            _ = try await clickElement("#b", in: web)
            _ = try await web.callAsyncJavaScript(forge("{store: 'cws', id: '\(id)'}"), arguments: [:], in: nil,
                                                  contentWorld: ExtensionStorePageScript.world)
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertTrue(manager.storeDownloadURLs.isEmpty, "Nothing was downloaded for \(suffix)")
            XCTAssertEqual(qa_cardCount(in: window), 0)
        }
        let amoTab = try await openTabAndWait(fixtureURL("/en-US/firefox/addon/qa-other/?slug=qa-evil#qa-evil"))
        let amoWeb = try webView(of: amoTab)
        _ = try await amoWeb.callAsyncJavaScript(forge("{store: 'amo', slug: 'qa-evil'}"), arguments: [:], in: nil,
                                                 contentWorld: ExtensionStorePageScript.world)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(manager.storeDownloadURLs.isEmpty, "A slug the address doesn't contain installs nothing")
    }

    /// Two real clicks in a row and a click while the permission card is up: one download, one card, one record.
    func testOneClickRapidClicksInstallOnce() async throws {
        let scratch = try makeScratchDirectory("qa-rapid")
        defer { try? FileManager.default.removeItem(at: scratch) }
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try self.browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager
        let key = CRXFixtureWriter.Key.newECDSA()
        let id = key.extensionID
        let crx = CRXFixtureWriter.make(zip: try qa_zip(in: scratch, files: qa_files(name: "Rapid One", version: "1.0")),
                                        signers: [key])
        fixtureServer.registerRoute("/qa/rapid.crx") { _ in
            .init(contentType: "application/x-chrome-extension", body: crx, delay: 0.3)
        }
        manager.storeDownloadTemplate = fixtureURL("/qa/rapid.crx").absoluteString + "?id=%s"
        manager.storeFixtureHosts = ["127.0.0.1": .auto]
        fixtureServer.registerRoute("/detail/rapid/\(id)") { _ in
            .html("<!doctype html><html><head><title>Rapid</title></head><body><button id=\"b\">Add to Chrome</button></body></html>")
        }
        let tab = try await openTabAndWait(fixtureURL("/detail/rapid/\(id)"))
        let web = try webView(of: tab)
        let patched = await waitUntilAsync(timeout: 5) {
            (try? await self.driver.evaluateJavaScript("document.getElementById('b').textContent", in: web) as? String) == "Add to Aere"
        }
        XCTAssertTrue(patched)
        for _ in 0..<3 { _ = try await clickElement("#b", in: web) }
        let shown = await waitUntil(timeout: 10) { self.qa_cardCount(in: window) >= 1 }
        XCTAssertTrue(shown)
        _ = try await clickElement("#b", in: web)   // while the card is up
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(qa_cardCount(in: window), 1, "One card")
        XCTAssertEqual(manager.storeDownloadURLs.count, 1, "One download")
        await answerExtensionPermission(allow: true, in: window)
        try await waitForExtensionsIdle()
        _ = try await clickElement("#b", in: web)   // after the install, on a page loaded before it
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(manager.storeDownloadURLs.count, 1, "Still one download")
        XCTAssertEqual(AereAppController.shared.workspace?.extensions.records.filter { $0.name == "Rapid One" }.count, 1)
        XCTAssertEqual(qa_cardCount(in: window), 0)
    }

    /// A store page is a single-page app: after `history.pushState` to another item the click installs THAT item (the
    /// address at click time), and never the item the page was loaded for.
    func testOneClickAfterPushStateInstallsTheAddressOnScreen() async throws {
        let scratch = try makeScratchDirectory("qa-pushstate")
        defer { try? FileManager.default.removeItem(at: scratch) }
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try self.browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager
        let keyA = CRXFixtureWriter.Key.newECDSA()
        let keyB = CRXFixtureWriter.Key.newECDSA()
        let crxB = CRXFixtureWriter.make(zip: try qa_zip(in: scratch, files: qa_files(name: "Push B", version: "1.0")),
                                         signers: [keyB])
        fixtureServer.registerRoute("/qa/push.crx") { _ in .init(contentType: "application/x-chrome-extension", body: crxB) }
        manager.storeDownloadTemplate = fixtureURL("/qa/push.crx").absoluteString + "?id=%s"
        manager.storeFixtureHosts = ["127.0.0.1": .auto]
        fixtureServer.registerRoute("/detail/push-a/\(keyA.extensionID)") { _ in
            .html("<!doctype html><html><head><title>PushA</title></head><body><button id=\"b\">Add to Chrome</button></body></html>")
        }
        let tab = try await openTabAndWait(fixtureURL("/detail/push-a/\(keyA.extensionID)"))
        let web = try webView(of: tab)
        let patched = await waitUntilAsync(timeout: 5) {
            (try? await self.driver.evaluateJavaScript("document.getElementById('b').textContent", in: web) as? String) == "Add to Aere"
        }
        XCTAssertTrue(patched)
        _ = try await driver.evaluateJavaScript("history.pushState({}, '', '/detail/push-b/\(keyB.extensionID)'); 0", in: web)
        _ = try await clickElement("#b", in: web)
        await answerExtensionPermission(allow: true, in: window)
        try await waitForExtensionsIdle()
        XCTAssertEqual(manager.storeDownloadURLs.count, 1)
        XCTAssertTrue(manager.storeDownloadURLs[0].absoluteString.contains(keyB.extensionID), "The id on screen at click time")
        XCTAssertFalse(manager.storeDownloadURLs[0].absoluteString.contains(keyA.extensionID))
        XCTAssertEqual(try extensionRecord(named: "Push B").crxID, keyB.extensionID)
    }

    // MARK: Update checks

    /// Hostile or odd update answers leave the installed version alone, don't wedge the updater, and a later honest
    /// answer still installs.
    func testUpdateCheckSurvivesHostileOmahaAnswers() async throws {
        let scratch = try makeScratchDirectory("qa-omaha-hostile")
        defer { try? FileManager.default.removeItem(at: scratch) }
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try self.browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager
        let profileID = browser.currentSpace.profileID
        let key = CRXFixtureWriter.Key.newECDSA()
        let id = key.extensionID
        let otherID = CRXFixtureWriter.Key.newECDSA().extensionID
        func crx(_ v: String) throws -> Data {
            CRXFixtureWriter.make(zip: try qa_zip(in: scratch, files: qa_files(name: "Hostile Omaha", version: v)), signers: [key])
        }
        let v1 = try crx("1.0")
        let v2 = try crx("2.0")
        fixtureServer.registerRoute("/qa/ho/v1.crx") { _ in .init(contentType: "application/x-chrome-extension", body: v1) }
        fixtureServer.registerRoute("/qa/ho/v2.crx") { _ in .init(contentType: "application/x-chrome-extension", body: v2) }
        let v2URL = fixtureURL("/qa/ho/v2.crx").absoluteString
        let phase = OSAllocatedUnfairLock(initialState: "")
        let huge = String(repeating: "<app appid=\"zz\"><updatecheck status=\"noupdate\"/></app>\n", count: 60_000)
        fixtureServer.registerRoute("/qa/ho/omaha") { _ in
            switch phase.withLock({ $0 }) {
            case "http":
                return Self.qa_omaha(appID: id, version: "2.0", codebase: "http://evil.example/x.crx")
            case "other":
                return Self.qa_omaha(appID: otherID, version: "2.0", codebase: v2URL)
            case "dots":
                return Self.qa_omaha(appID: id, version: "1.0.0.0.0", codebase: v2URL)
            case "exp":
                return Self.qa_omaha(appID: id, version: "1e3", codebase: v2URL)
            case "redirect":
                return LocalHTTPFixtureServer.HTTPResponse(statusCode: 302, statusText: "Found", headers: ["Location": "http://evil.example/omaha"], body: Data())
            case "huge":
                let xml = "<?xml version=\"1.0\"?><gupdate>\(huge)</gupdate>"
                return .init(contentType: "application/xml", body: Data(xml.utf8))
            case "deep":
                let xml = String(repeating: "<a>", count: 50_000)
                return .init(contentType: "application/xml", body: Data(xml.utf8))
            default:
                return Self.qa_omaha(appID: id, version: "2.0", codebase: v2URL)
            }
        }
        manager.storeDownloadTemplate = fixtureURL("/qa/ho/v1.crx").absoluteString + "?id=%s"
        manager.omahaUpdateTemplate = fixtureURL("/qa/ho/omaha").absoluteString
        manager.installFromStore(id, profileID: profileID, presenter: browser)
        await answerExtensionPermission(allow: true, in: window)
        try await waitForExtensionsIdle()
        XCTAssertEqual(try extensionRecord(named: "Hostile Omaha").version, "1.0")

        for (name, expectFailed) in [("http", 1), ("other", 1), ("dots", 0), ("exp", 0), ("redirect", 1), ("huge", 1), ("deep", 1)] {
            phase.withLock { $0 = name }
            let result = await manager.updater.checkForUpdates(profileID: profileID)
            XCTAssertEqual(result.updatedCount, 0, "\(name): nothing installed")
            XCTAssertEqual(result.failedCount, expectFailed, "\(name): failed count")
            XCTAssertEqual(try extensionRecord(named: "Hostile Omaha").version, "1.0", "\(name): version unchanged")
            XCTAssertFalse(manager.updater.isCheckingForUpdates, "\(name): updater not wedged")
        }
        phase.withLock { $0 = "good" }
        let good = await manager.updater.checkForUpdates(profileID: profileID)
        XCTAssertEqual(good.updatedCount, 1, "An honest answer still updates afterwards")
        try await waitForExtensionsIdle()
        XCTAssertEqual(try extensionRecord(named: "Hostile Omaha").version, "2.0")
    }

    // MARK: Updater rules (pure)

    func testWhichRecordsTheUpdaterMayTouch() throws {
        let chromeShaped = CRXFixtureWriter.Key.newECDSA().extensionID
        func record(_ store: String?, _ id: String?, update: String? = nil) -> ExtensionRecord {
            ExtensionRecord(id: UUID(), profileID: UUID(), directory: "d", name: "n", version: "1.0", isEnabled: true,
                            crxID: id, sourceStore: store, updateURL: update, createdAt: Date())
        }
        XCTAssertTrue(ExtensionUpdater.isUpdatable(record("cws", chromeShaped)))
        XCTAssertFalse(ExtensionUpdater.isUpdatable(record("cws", "not-an-id")))
        XCTAssertFalse(ExtensionUpdater.isUpdatable(record("cws", nil)))
        XCTAssertTrue(ExtensionUpdater.isUpdatable(record("amo", "dark-reader")))
        XCTAssertFalse(ExtensionUpdater.isUpdatable(record("amo", "bad slug")))
        // Local installs (and records of builds before sourceStore existed): only with their own update address.
        for store in ["local", nil, "something-else"] {
            XCTAssertFalse(ExtensionUpdater.isUpdatable(record(store, chromeShaped)), "\(store ?? "nil") without an address")
            XCTAssertFalse(ExtensionUpdater.isUpdatable(record(store, "gecko@example.org", update: "https://x.example/u")))
            XCTAssertFalse(ExtensionUpdater.isUpdatable(record(store, chromeShaped, update: "http://evil.example/u")))
            XCTAssertFalse(ExtensionUpdater.isUpdatable(record(store, chromeShaped, update: "not a url")))
            XCTAssertTrue(ExtensionUpdater.isUpdatable(record(store, chromeShaped, update: "https://x.example/u")))
        }
    }

    /// The AMO package download follows redirects only to Mozilla hosts (an https redirect elsewhere is stopped).
    func testAMOPackageDownloadRefusesRedirectsOffMozilla() async throws {
        fixtureServer.registerRoute("/qa/amo-redirect") { _ in
            LocalHTTPFixtureServer.HTTPResponse(statusCode: 302, statusText: "Found",
                                                headers: ["Location": "https://evil.example/a.xpi"], body: Data())
        }
        let filter: @Sendable (String) -> Bool = { FirefoxAMOStore.isMozillaHost($0) }
        do {
            _ = try await ExtensionStoreDownload.fetch(fixtureURL("/qa/amo-redirect"), allowedHost: filter)
            XCTFail("A redirect off Mozilla's hosts must stop the download")
        } catch {
            XCTAssertEqual(error as? ExtensionStoreDownload.Failure, .insecureRedirect)
        }
        XCTAssertNil(FirefoxAMOStore.packageHostFilter(for: fixtureURL("/qa/amo/")), "The fixture store has no host rule")
        let real = try XCTUnwrap(URL(string: "https://addons.mozilla.org/api/v5/addons/addon/x/"))
        let realFilter = try XCTUnwrap(FirefoxAMOStore.packageHostFilter(for: real))
        XCTAssertTrue(realFilter("addons.mozilla.org"))
        XCTAssertTrue(realFilter("addons.cdn.mozilla.net"))
        XCTAssertFalse(realFilter("evil.example"))
        XCTAssertFalse(realFilter("addons.mozilla.org.evil.example"))
    }
}

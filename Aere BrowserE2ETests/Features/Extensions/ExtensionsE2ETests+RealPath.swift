@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Fix round 2026-12-08, extensions audit) Tests that drive the paths the installed app takes rather than the
/// test-only shortcuts: a real native messaging host process launched the way Chrome launches one, extension
/// identities that a package can only claim with a signature, the persistent (non-test) extension controller across
/// a relaunch, and real WebKit loads of extensions after `ExtensionManifestNormalizer` rewrote their files.
/// Lessons #930–#939; see docs/features/fixround-2026-12-08-extensions.md.
extension ExtensionsE2ETests {
    // MARK: - Helpers

    /// Stores the user's "Allow" for native hosts (#932) the way the consent card does, for tests about framing and
    /// process handling rather than the card.
    func grantNativeHostConsent(_ recordID: UUID, hosts: [String]) throws {
        let registry = try XCTUnwrap(AereAppController.shared.workspace?.extensions)
        let record = try XCTUnwrap(registry.record(recordID))
        registry.setPermissions(recordID, granted: record.grantedPermissions + hosts.map(NativeMessagingHostBridge.consentKey(forHost:)),
                                denied: record.deniedPermissions, grantedPatterns: record.grantedMatchPatterns,
                                deniedPatterns: record.deniedMatchPatterns)
    }

    private func rp_writeFolder(in scratch: URL, name: String, files: [String: String]) throws -> URL {
        let folder = scratch.appendingPathComponent("\(name)-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (path, content) in files {
            let fileURL = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: fileURL, atomically: true, encoding: .utf8)
        }
        return folder
    }

    /// A host that answers every message with the arguments it was started with and its working folder.
    private func rp_writeArgvHost(in folder: URL) throws -> URL {
        let script = folder.appendingPathComponent("argv_host.py", isDirectory: false)
        try """
        #!/usr/bin/env python3
        import json, os, struct, sys

        def read_msg():
            raw = sys.stdin.buffer.read(4)
            if not raw or len(raw) < 4:
                return None
            size = struct.unpack('<I', raw)[0]
            payload = sys.stdin.buffer.read(size)
            if len(payload) < size:
                return None
            return json.loads(payload.decode('utf-8'))

        def write_msg(obj):
            data = json.dumps(obj).encode('utf-8')
            sys.stdout.buffer.write(struct.pack('<I', len(data)))
            sys.stdout.buffer.write(data)
            sys.stdout.buffer.flush()

        while True:
            msg = read_msg()
            if msg is None:
                break
            write_msg({'argv': sys.argv[1:], 'echo': msg, 'pid': os.getpid()})
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    private func rp_writeHostManifest(_ name: String, path: URL, origins: [String], extensions: [String] = [],
                                      in hostsDir: URL) throws {
        var object: [String: Any] = ["name": name, "description": "Aere test host", "path": path.path, "type": "stdio",
                                     "allowed_origins": origins]
        if !extensions.isEmpty { object["allowed_extensions"] = extensions }
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted])
        try data.write(to: hostsDir.appendingPathComponent("\(name).json"))
    }

    /// Opens the extension's options page in a tab and waits until it finished loading.
    private func rp_openOptions(_ id: UUID, in browser: BrowserWindowController) async throws -> WKWebView {
        let context = try XCTUnwrap(try extensionManager.context(for: id), "The extension is loaded")
        let url = try XCTUnwrap(context.optionsPageURL)
        _ = browser.openTab(url: url, inBackground: false)
        let tab = try XCTUnwrap(browser.extensionTabs.first { $0.state.url?.absoluteString == url.absoluteString })
        let ready = await waitUntilAsync(timeout: 8) {
            guard let web = tab.webView, !web.isLoading, web.url?.scheme == "webkit-extension" else { return false }
            return (try? await web.evaluateJavaScript("document.readyState") as? String) == "complete"
        }
        XCTAssertTrue(ready, "The options page loads")
        return try XCTUnwrap(tab.webView)
    }

    /// Runs `body` as an async function in the extension page (the page is the extension's own origin).
    private func rp_eval(_ body: String, in web: WKWebView) async throws -> Any? {
        try await web.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: .page)
    }

    /// Text of every label on the permission card (its title and summary).
    private func rp_permissionCardText(in window: NSWindow) -> String {
        guard let card = driver.findView(identifier: "aere.extensionPermissionCard", in: window) else { return "" }
        var parts: [String] = []
        func walk(_ view: NSView) {
            if let field = view as? NSTextField { parts.append(field.stringValue) }
            view.subviews.forEach(walk)
        }
        walk(card)
        return parts.joined(separator: "\n")
    }

    private func rp_cardIsShown(in window: NSWindow) -> Bool {
        driver.findView(identifier: "aere.extensionPermissionCard", in: window) != nil
    }

    /// The JS for one `runtime.sendNativeMessage` call that never throws: `{ ok, reply | error }`.
    private func rp_sendNative(_ host: String, _ payload: String = "{ hello: 'aere' }") -> String {
        """
        const api = globalThis.browser || globalThis.chrome;
        try {
          const reply = await api.runtime.sendNativeMessage('\(host)', \(payload));
          return { ok: true, reply: reply };
        } catch (e) {
          return { ok: false, error: String(e && e.message || e) };
        }
        """
    }

    // MARK: - 1. Native messaging: argv, consent

    /// A CRX-signed extension (proven id) that declared `nativeMessaging` talks to a host registered for it. The
    /// host must be started the way Chrome starts it (argv[1] = the caller's origin; real hosts check it), and
    /// only after the user said yes to running that program, once per extension and host (Deny is remembered too).
    func testRealPath_NativeHostGetsCallerOriginAndAsksBeforeLaunching() async throws {
        let scratch = try makeScratchDirectory("rp-native-argv")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let browser = try self.browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager
        let originalDirs = manager.nativeMessagingHostsDirectories
        defer { manager.nativeMessagingHostsDirectories = originalDirs }

        let hostsDir = scratch.appendingPathComponent("NativeMessagingHosts", isDirectory: true)
        try FileManager.default.createDirectory(at: hostsDir, withIntermediateDirectories: true)
        let host = try rp_writeArgvHost(in: scratch)
        manager.nativeMessagingHostsDirectories = [hostsDir]

        let key = CRXFixtureWriter.Key.newECDSA()
        let origin = "chrome-extension://\(key.extensionID)/"
        try rp_writeHostManifest("com.aere.argv_host", path: host, origins: [origin], in: hostsDir)
        try rp_writeHostManifest("com.aere.denied_host", path: host, origins: [origin], in: hostsDir)

        let folder = try rp_writeFolder(in: scratch, name: "argv-client", files: [
            "manifest.json": """
            { "manifest_version": 3, "name": "Argv Client", "version": "1.0", "permissions": ["nativeMessaging"],
              "options_ui": { "page": "options.html", "open_in_tab": true } }
            """,
            "options.html": "<!doctype html><html><head><meta charset=\"utf-8\"></head><body>argv</body></html>",
        ])
        let crx = scratch.appendingPathComponent("argv-client.crx")
        try CRXFixtureWriter.make(zip: try Data(contentsOf: try dittoZip(folder)), signers: [key]).write(to: crx)
        let record = try await installAndAllow(crx, named: "Argv Client", in: browser)
        XCTAssertEqual(record.crxID, key.extensionID)
        let page = try await rp_openOptions(record.id, in: browser)

        // First message to the host: the program isn't started until the user answers a card that names it.
        let first = Task { @MainActor in try await self.rp_eval(self.rp_sendNative("com.aere.argv_host"), in: page) }
        let asked = await waitUntil(timeout: 5) { self.rp_cardIsShown(in: window) }
        XCTAssertTrue(asked, "Running a native program asks first (the old code started it without asking)")
        let cardText = rp_permissionCardText(in: window)
        XCTAssertTrue(cardText.contains("com.aere.argv_host"), cardText)
        XCTAssertTrue(cardText.contains(host.path), "The card names the program it would run: \(cardText)")
        await waitUntilTakesAnswers("aere.extensionPermissionAllow", in: window)
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionPermissionAllow", in: window))
        let firstValue = try await first.value
        let firstResult = try XCTUnwrap(firstValue as? [String: Any])
        XCTAssertEqual(firstResult["ok"] as? Bool, true, "\(firstResult)")
        let reply = try XCTUnwrap(firstResult["reply"] as? [String: Any])
        let argv = try XCTUnwrap(reply["argv"] as? [String])
        XCTAssertEqual(argv.first, origin, "argv[1] is the caller's origin, as in Chrome (old code passed the host's own path)")
        XCTAssertFalse(argv.contains(host.path), "The host's own path is argv[0] only")
        XCTAssertEqual((reply["echo"] as? [String: Any])?["hello"] as? String, "aere")

        // Remembered: no second card, and it's in the record (so it survives a relaunch).
        let secondValue = try await rp_eval(rp_sendNative("com.aere.argv_host", "{ n: 2 }"), in: page)
        let second = try XCTUnwrap(secondValue as? [String: Any])
        XCTAssertEqual(second["ok"] as? Bool, true, "\(second)")
        XCTAssertFalse(rp_cardIsShown(in: window))
        let granted = try extensionRecord(named: "Argv Client")
        XCTAssertTrue(granted.grantedPermissions.contains("nativeMessaging:com.aere.argv_host"), "\(granted.grantedPermissions)")

        // connectNative asks too (a different host): Deny refuses and is remembered without another card.
        let port = Task { @MainActor in
            try await self.rp_eval("""
            const api = globalThis.browser || globalThis.chrome;
            const port = api.runtime.connectNative('com.aere.denied_host');
            return await new Promise((resolve) => {
              const timer = setTimeout(() => resolve('timeout'), 8000);
              port.onMessage.addListener((m) => { clearTimeout(timer); resolve('message'); });
              port.onDisconnect.addListener(() => {
                clearTimeout(timer);
                const err = (api.runtime.lastError && api.runtime.lastError.message) || (port.error && port.error.message) || '';
                resolve('disconnected:' + err);
              });
              port.postMessage({ hi: 1 });
            });
            """, in: page)
        }
        let askedAgain = await waitUntil(timeout: 5) { self.rp_cardIsShown(in: window) }
        XCTAssertTrue(askedAgain, "A different host asks again")
        await waitUntilTakesAnswers("aere.extensionPermissionDeny", in: window)
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionPermissionDeny", in: window))
        let portResult = try await port.value as? String
        XCTAssertTrue(portResult?.hasPrefix("disconnected") == true, "Denied host never answers: \(portResult ?? "nil")")
        let deniedValue = try await rp_eval(rp_sendNative("com.aere.denied_host"), in: page)
        let deniedAgain = try XCTUnwrap(deniedValue as? [String: Any])
        XCTAssertEqual(deniedAgain["ok"] as? Bool, false)
        XCTAssertFalse(rp_cardIsShown(in: window), "A remembered Deny doesn't ask again")
        XCTAssertTrue(try extensionRecord(named: "Argv Client").deniedPermissions.contains("nativeMessaging:com.aere.denied_host"))
        XCTAssertEqual(manager.nativeMessagingBridge.activeProcessCount, 0)
    }

    // MARK: - 2. Native messaging: identities a package can't prove

    /// Chrome's host manifests trust `chrome-extension://<id>/`, and an id is only proven by a CRX signature (or
    /// the Chrome Web Store). A zip/xpi's self-declared Gecko id, or a folder's `key`, must never reach a host
    /// registered for a Chrome extension with that id — otherwise any downloaded zip could talk to, say, a password
    /// manager's host by copying its public id.
    func testRealPath_SelfDeclaredIDsNeverReachHostsRegisteredForChrome() async throws {
        let scratch = try makeScratchDirectory("rp-native-impostor")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let browser = try self.browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager
        let originalDirs = manager.nativeMessagingHostsDirectories
        defer { manager.nativeMessagingHostsDirectories = originalDirs }

        let hostsDir = scratch.appendingPathComponent("NativeMessagingHosts", isDirectory: true)
        try FileManager.default.createDirectory(at: hostsDir, withIntermediateDirectories: true)
        let host = try rp_writeArgvHost(in: scratch)
        manager.nativeMessagingHostsDirectories = [hostsDir]

        // The "victim": some real extension's public id (any 32 a–p letters), trusted by its host.
        let victim = CRXFixtureWriter.Key.newECDSA()
        try rp_writeHostManifest("com.aere.victim_host", path: host, origins: ["chrome-extension://\(victim.extensionID)/"],
                                 extensions: [victim.extensionID], in: hostsDir)

        // 1) A zip whose manifest claims the victim's id as its Gecko id.
        let geckoImpostor = try rp_writeFolder(in: scratch, name: "gecko-impostor", files: [
            "manifest.json": """
            { "manifest_version": 3, "name": "Gecko Impostor", "version": "1.0", "permissions": ["nativeMessaging"],
              "browser_specific_settings": { "gecko": { "id": "\(victim.extensionID)" } },
              "options_ui": { "page": "options.html", "open_in_tab": true } }
            """,
            "options.html": "<!doctype html><html><head><meta charset=\"utf-8\"></head><body>gecko</body></html>",
        ])
        let geckoRecord = try await installAndAllow(try dittoZip(geckoImpostor), named: "Gecko Impostor", in: browser)
        let geckoPage = try await rp_openOptions(geckoRecord.id, in: browser)
        let geckoValue = try await rp_eval(rp_sendNative("com.aere.victim_host"), in: geckoPage)
        let geckoResult = try XCTUnwrap(geckoValue as? [String: Any])
        XCTAssertFalse(rp_cardIsShown(in: window), "No card for a host that doesn't trust this extension")
        XCTAssertEqual(geckoResult["ok"] as? Bool, false,
                       "A self-declared Gecko id reached the host (old code launched it): \(geckoResult)")
        XCTAssertNotEqual(try extensionRecord(named: "Gecko Impostor").crxID, victim.extensionID,
                          "A Gecko id is never stored as a Chrome extension id")

        // 2) A folder whose manifest `key` is the victim's public key (Chrome derives an unpacked id from it).
        let keyImpostor = try rp_writeFolder(in: scratch, name: "key-impostor", files: [
            "manifest.json": """
            { "manifest_version": 3, "name": "Key Impostor", "version": "1.0", "permissions": ["nativeMessaging"],
              "key": "\(victim.publicKeySPKI.base64EncodedString())",
              "options_ui": { "page": "options.html", "open_in_tab": true } }
            """,
            "options.html": "<!doctype html><html><head><meta charset=\"utf-8\"></head><body>key</body></html>",
        ])
        let keyRecord = try await installAndAllow(keyImpostor, named: "Key Impostor", in: browser)
        let keyPage = try await rp_openOptions(keyRecord.id, in: browser)
        let keyValue = try await rp_eval(rp_sendNative("com.aere.victim_host"), in: keyPage)
        let keyResult = try XCTUnwrap(keyValue as? [String: Any])
        XCTAssertEqual(keyResult["ok"] as? Bool, false, "A manifest key proves nothing: \(keyResult)")
        XCTAssertFalse(rp_cardIsShown(in: window))
        XCTAssertEqual(manager.nativeMessagingBridge.activeProcessCount, 0)
    }

    // MARK: - 3. The persistent controller (what the installed app uses)

    /// Under tests every controller used to be `.nonPersistent()`, so nothing checked what the installed app does:
    /// a persistent controller per profile. An extension's origin (`webkit-extension://<host>/`) must stay the same
    /// when it is switched off and on and after a relaunch, or its pages' localStorage / IndexedDB / cookies are
    /// orphaned every launch; `chrome.storage` must survive both too.
    func testRealPath_ExtensionOriginAndStorageSurviveReloadAndRelaunchOnThePersistentController() async throws {
        let scratch = try makeScratchDirectory("rp-persistent")
        defer { try? FileManager.default.removeItem(at: scratch) }
        ExtensionManager.usesPersistentStorageForTesting = true
        defer { ExtensionManager.usesPersistentStorageForTesting = false }
        let storageID = UUID()
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try self.browser
        let profile = try XCTUnwrap(AereAppController.shared.workspace?.profile(browser.currentSpace.profileID))
        let dataStoreID = try XCTUnwrap(profile.dataStoreID)
        defer { rp_removeExtensionStorage(identifier: dataStoreID) }

        let folder = try rp_writeFolder(in: scratch, name: "origin-keeper", files: [
            "manifest.json": """
            { "manifest_version": 3, "name": "Origin Keeper", "version": "1.0", "permissions": ["storage"],
              "options_ui": { "page": "options.html", "open_in_tab": true } }
            """,
            "options.html": "<!doctype html><html><head><meta charset=\"utf-8\"></head><body>keeper</body></html>",
        ])
        let record = try await installAndAllow(try dittoZip(folder), named: "Origin Keeper", in: browser)
        var manager = try extensionManager
        let context = try XCTUnwrap(manager.context(for: record.id))
        let controller = try XCTUnwrap(context.webExtensionController)
        XCTAssertTrue(controller.configuration.isPersistent, "The real app's controller is persistent")
        XCTAssertEqual(controller.configuration.identifier, dataStoreID)
        let firstHost = try XCTUnwrap(context.baseURL.host)

        let page = try await rp_openOptions(record.id, in: browser)
        let written = try await rp_eval("""
        const api = globalThis.browser || globalThis.chrome;
        await api.storage.local.set({ kept: 'chrome-storage' });
        localStorage.setItem('kept', 'local-storage');
        return location.host;
        """, in: page) as? String
        XCTAssertEqual(written, firstHost)
        for tab in browser.extensionTabs where tab.state.url?.scheme == "webkit-extension" { browser.closeTab(id: tab.id) }

        // Off and on again: a new context, the same origin.
        AereAppController.shared.workspace?.extensions.setEnabled(record.id, false)
        try await waitForExtensionsIdle()
        AereAppController.shared.workspace?.extensions.setEnabled(record.id, true)
        try await waitForExtensionsIdle()
        let reloadedHost = try XCTUnwrap(manager.context(for: record.id)?.baseURL.host)
        XCTAssertEqual(reloadedHost, firstHost, "Switching an extension off and on keeps its origin")

        // A relaunch: the same origin, and what its page stored is still there.
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        manager = try extensionManager
        try await waitForExtensionsIdle()
        let relaunchedHost = try XCTUnwrap(manager.context(for: record.id)?.baseURL.host)
        XCTAssertEqual(relaunchedHost, firstHost, "A relaunch keeps the extension's origin")
        let again = try await rp_openOptions(record.id, in: browser)
        let readValue = try await rp_eval("""
        const api = globalThis.browser || globalThis.chrome;
        const stored = await api.storage.local.get('kept');
        return { storage: stored.kept || null, local: localStorage.getItem('kept'), host: location.host };
        """, in: again)
        let read = try XCTUnwrap(readValue as? [String: Any])
        XCTAssertEqual(read["storage"] as? String, "chrome-storage", "chrome.storage survives a relaunch")
        XCTAssertEqual(read["local"] as? String, "local-storage", "The extension page's localStorage survives a relaunch")

        // Removing the extension deletes its storage (and the test leaves nothing in ~/Library/WebKit).
        for tab in browser.extensionTabs where tab.state.url?.scheme == "webkit-extension" { browser.closeTab(id: tab.id) }
        AereAppController.shared.workspace?.extensions.remove(record.id)
        try await waitForExtensionsIdle()
    }

    /// (Managing things) "The extension goes, with its settings and data": also when it was switched off first, so no
    /// context is loaded to ask for its storage.
    func testRealPath_RemovingASwitchedOffExtensionDeletesItsStoredData() async throws {
        let scratch = try makeScratchDirectory("rp-removed-off")
        defer { try? FileManager.default.removeItem(at: scratch) }
        ExtensionManager.usesPersistentStorageForTesting = true
        defer { ExtensionManager.usesPersistentStorageForTesting = false }
        _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try self.browser
        let profile = try XCTUnwrap(AereAppController.shared.workspace?.profile(browser.currentSpace.profileID))
        let dataStoreID = try XCTUnwrap(profile.dataStoreID)
        defer { rp_removeExtensionStorage(identifier: dataStoreID) }
        let folder = try rp_writeFolder(in: scratch, name: "off-keeper", files: [
            "manifest.json": """
            { "manifest_version": 3, "name": "Off Keeper", "version": "1.0", "permissions": ["storage"],
              "options_ui": { "page": "options.html", "open_in_tab": true } }
            """,
            "options.html": "<!doctype html><html><head><meta charset=\"utf-8\"></head><body>keeper</body></html>",
        ])
        let record = try await installAndAllow(try dittoZip(folder), named: "Off Keeper", in: browser)
        let manager = try extensionManager
        let page = try await rp_openOptions(record.id, in: browser)
        _ = try await rp_eval("await (globalThis.browser || globalThis.chrome).storage.local.set({ kept: 'x' }); return true;", in: page)
        for tab in browser.extensionTabs where tab.state.url?.scheme == "webkit-extension" { browser.closeTab(id: tab.id) }

        AereAppController.shared.workspace?.extensions.setEnabled(record.id, false)
        try await waitForExtensionsIdle()
        XCTAssertNil(manager.context(for: record.id))
        // The database on disk, not WebKit's list of records: asking for the list opens the database again while it is being
        // deleted, and a removed extension stays in the list by its name (its State.plist), switched on or off.
        let database = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/WebKit/\(try XCTUnwrap(Bundle.main.bundleIdentifier))/WebExtensions")
            .appendingPathComponent("\(dataStoreID.uuidString)/\(record.id.uuidString)/LocalStorage.db")
        XCTAssertTrue(FileManager.default.fileExists(atPath: database.path), "Switched off, it keeps its data")
        AereAppController.shared.workspace?.extensions.remove(record.id)
        let gone = await waitUntil { !FileManager.default.fileExists(atPath: database.path) }
        XCTAssertTrue(gone, "Removed, its data is gone")
    }

    /// WebKit keeps a persistent controller's extension storage under ~/Library/WebKit/<bundle id>/WebExtensions;
    /// remove only this test's identifier.
    private func rp_removeExtensionStorage(identifier: UUID) {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/WebKit/\(bundleID)/WebExtensions", isDirectory: true)
        let children = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        let mine = children.filter { $0.lowercased().contains(identifier.uuidString.lowercased()) }
        print("RP-EXTENSION-STORAGE root=\(root.path) children=\(children.count) mine=\(mine)")
        for name in mine { try? FileManager.default.removeItem(at: root.appendingPathComponent(name)) }
    }

    // MARK: - 4. Normalized extensions still work in WebKit

    /// `ExtensionManifestNormalizer` rewrites an extension that uses a shimmed API (notifications, sidePanel, …):
    /// manifest permissions, `importScripts` / `import` at the top of the service worker, a script tag in every
    /// page. Each kind of background (classic worker, module worker, MV2 scripts) is loaded for real, with and
    /// without a shimmed permission: the worker runs, `chrome.storage` round-trips, the content script injects on a
    /// loopback page and messages the background, the popup opens and reads storage, the badge shows, and the shim
    /// never reaches the content script or the page's own world.
    func testRealPath_NormalizedExtensionsStillRunEverythingWebKitProvides() async throws {
        let scratch = try makeScratchDirectory("rp-normalized")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let browser = try self.browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager

        var plainErrors: [String: Set<String>] = [:]
        for kind in ["classic", "module", "mvtwo"] {
            for shimmed in [false, true] {
                let variant = "\(kind)\(shimmed ? "shim" : "plain")"
                let name = "Normalized \(variant)"
                let files = rp_variantFiles(kind: kind, shimmed: shimmed, variant: variant, name: name)
                let folder = try rp_writeFolder(in: scratch, name: variant, files: files)
                let record = try await installAndAllow(try dittoZip(folder), named: name, in: browser)
                XCTAssertTrue(manager.isLoaded(record.id), "\(variant) loads in WebKit")
                let installed = manager.root.appendingPathComponent(record.directory, isDirectory: true)
                let shimFile = installed.appendingPathComponent(AereExtensionMetadata.shimFileName).path
                XCTAssertEqual(FileManager.default.fileExists(atPath: shimFile), shimmed, "\(variant): shim file only when needed")
                let context = try XCTUnwrap(manager.context(for: record.id))
                // What WebKit reports about the package must be the same with or without the normalizer's changes.
                let errors = Set(context.errors.map { "\($0.localizedDescription)" })
                print("RP-ERRORS \(variant): \(errors.sorted())")
                if shimmed {
                    XCTAssertTrue(errors.isSubset(of: plainErrors[kind] ?? []),
                                  "\(variant): the normalizer added WebKit errors \(errors.subtracting(plainErrors[kind] ?? []))")
                } else {
                    plainErrors[kind] = errors
                }

                // The background runs: storage round trip → badge "OK"; the title says whether the shim is there.
                let started: Bool = await withCheckedContinuation { continuation in
                    context.loadBackgroundContent { error in continuation.resume(returning: error == nil) }
                }
                XCTAssertTrue(started, "\(variant): the background loads")
                let badged = await waitUntil(timeout: 8) { context.action(for: nil)?.badgeText == "OK" }
                XCTAssertTrue(badged, "\(variant): background ran, chrome.storage round-tripped, badge set " +
                              "(badge=\(context.action(for: nil)?.badgeText ?? "nil"), errors=\(context.errors))")
                let label = context.action(for: nil)?.label ?? ""
                XCTAssertEqual(label, "shim:\(shimmed ? "function" : "undefined")", "\(variant)")

                // Content script on a loopback page → message the background → reply (and a shimmed notification).
                let tab = browser.openTab(url: fixtureURL("/extension-target"))
                let loaded = await waitForLoad(of: tab, title: "Extension Target")
                XCTAssertTrue(loaded)
                let web = try webView(of: tab)
                let pong = await waitUntilAsync(timeout: 8) {
                    (try? await web.evaluateJavaScript("document.documentElement.dataset.rpPong\(variant) || ''") as? String)
                        == "pong-\(variant)"
                }
                XCTAssertTrue(pong, "\(variant): content script ↔ background messaging")
                let inContent = try await web.evaluateJavaScript("document.documentElement.dataset.rpShim\(variant) || ''") as? String
                XCTAssertEqual(inContent, "undefined", "\(variant): the shim never runs in content scripts")
                let pageWorld = try await web.evaluateJavaScript(
                    "typeof window.__aereShimInstalled + '|' + typeof (window.chrome && window.chrome.notifications)") as? String
                XCTAssertEqual(pageWorld, "undefined|undefined", "\(variant): nothing reaches the page's own world")
                if shimmed {
                    let notified = await waitUntil(timeout: 5) {
                        manager.shimBridge.notifications(for: record.id)["rp-\(variant)"] != nil
                    }
                    XCTAssertTrue(notified, "\(variant): chrome.notifications.create from the background reaches Aere")
                }

                // The popup opens and reads what the background stored.
                let card = try await openExtensionPopup(record.id, in: window)
                let popup = try XCTUnwrap(card.popupWebView)
                let popupRead = await waitUntilAsync(timeout: 8) {
                    (try? await popup.evaluateJavaScript("document.getElementById('out')?.textContent") as? String)
                        == "stored-\(variant)"
                }
                XCTAssertTrue(popupRead, "\(variant): the popup reads chrome.storage")
                browser.dismissOverlay()
                browser.closeTab(id: tab.id)
                AereAppController.shared.workspace?.extensions.remove(record.id)
                try await waitForExtensionsIdle()
            }
        }
    }

    private func rp_variantFiles(kind: String, shimmed: Bool, variant: String, name: String) -> [String: String] {
        let permissions = shimmed ? #"["storage", "notifications"]"# : #"["storage"]"#
        let background: String
        let actionKey = kind == "mvtwo" ? "browser_action" : "action"
        switch kind {
        case "module": background = #""background": { "service_worker": "background.js", "type": "module" }"#
        case "mvtwo": background = #""background": { "scripts": ["background.js"], "persistent": false }"#
        default: background = #""background": { "service_worker": "background.js" }"#
        }
        let manifest = """
        { "manifest_version": \(kind == "mvtwo" ? 2 : 3), "name": "\(name)", "version": "1.0",
          "permissions": \(permissions),
          \(background),
          "\(actionKey)": { "default_popup": "popup.html", "default_title": "\(name)" },
          "content_scripts": [{ "matches": ["http://127.0.0.1/*", "http://localhost/*"], "js": ["content.js"],
                                "run_at": "document_end" }] }
        """
        let body = """
        const api = globalThis.browser || globalThis.chrome;
        const actionAPI = api.action || api.browserAction;
        async function boot() {
          await api.storage.local.set({ rp: 'stored-' + VARIANT });
          const got = await api.storage.local.get('rp');
          await actionAPI.setTitle({ title: 'shim:' + typeof (api.notifications && api.notifications.create) });
          await actionAPI.setBadgeText({ text: got.rp === 'stored-' + VARIANT ? 'OK' : 'NO' });
        }
        boot();
        api.runtime.onMessage.addListener((msg, sender, sendResponse) => {
          if (!msg || !msg.ping) return;
          (async () => {
            let notif = 'none';
            if (api.notifications && typeof api.notifications.create === 'function') {
              try {
                notif = await api.notifications.create('rp-' + VARIANT, { type: 'basic', title: 'T', message: 'M', iconUrl: 'icon.png' });
              } catch (e) { notif = 'error:' + e.message; }
            }
            sendResponse({ pong: 'pong-' + VARIANT, notif: notif });
          })();
          return true;
        });
        """
        var files: [String: String] = [
            "manifest.json": manifest,
            "content.js": """
            const api = globalThis.browser || globalThis.chrome;
            document.documentElement.dataset.rpShim\(variant) = typeof api.notifications;
            api.runtime.sendMessage({ ping: true }).then((r) => {
              document.documentElement.dataset.rpPong\(variant) = (r && r.pong) || 'none';
            }).catch((e) => { document.documentElement.dataset.rpPong\(variant) = 'error:' + e.message; });
            """,
            "popup.html": """
            <!doctype html><html><head><meta charset="utf-8"></head><body><div id="out">pending</div>
            <script src="popup.js"></script></body></html>
            """,
            "popup.js": """
            const api = globalThis.browser || globalThis.chrome;
            api.storage.local.get('rp').then((got) => { document.getElementById('out').textContent = got.rp || 'missing'; });
            """,
        ]
        if kind == "module" {
            files["lib.js"] = "export const VARIANT = '\(variant)';\n"
            files["background.js"] = "import { VARIANT } from './lib.js';\n" + body
        } else {
            files["background.js"] = "const VARIANT = '\(variant)';\n" + body
        }
        return files
    }
}

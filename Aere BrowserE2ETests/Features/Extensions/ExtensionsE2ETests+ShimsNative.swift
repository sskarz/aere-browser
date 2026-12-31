@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

extension ExtensionsE2ETests {
    // MARK: - Helpers

    private func shims_writeExtension(in scratch: URL, name: String = "ext", files: [String: String]) throws -> URL {
        let folder = scratch.appendingPathComponent("\(name)-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (path, content) in files {
            let fileURL = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: fileURL, atomically: true, encoding: .utf8)
        }
        return folder
    }

    private func shims_loadBackground(of id: UUID) async throws -> WKWebExtensionContext {
        let context = try XCTUnwrap(try extensionManager.context(for: id))
        let loaded: Bool = await withCheckedContinuation { continuation in
            context.loadBackgroundContent { error in continuation.resume(returning: error == nil) }
        }
        XCTAssertTrue(loaded, "Background service worker loaded")
        return context
    }

    private func shims_evalAsync(_ body: String, in webView: WKWebView, arguments: [String: Any] = [:]) async throws -> Any? {
        try await webView.callAsyncJavaScript(body, arguments: arguments, in: nil, contentWorld: .page)
    }

    private func shims_openOptionsAndWaitReady(context: WKWebExtensionContext,
                                               in browser: BrowserWindowController) async throws -> WKWebView {
        let optionsURL = try XCTUnwrap(context.optionsPageURL)
        _ = browser.openTab(url: optionsURL, inBackground: false)
        let tab = try XCTUnwrap(browser.extensionTabs.first { $0.state.url?.absoluteString == optionsURL.absoluteString })
        let ready = await waitUntilAsync(timeout: 5) {
            guard let wv = tab.webView,
                  !wv.isLoading,
                  wv.url?.scheme?.lowercased() == "webkit-extension" else { return false }
            let state = try? await self.driver.evaluateJavaScript("document.readyState", in: wv) as? String
            return state == "complete"
        }
        XCTAssertTrue(ready, "Extension options page finished loading")
        return try XCTUnwrap(tab.webView)
    }

    private func shims_writeNativeHostScript(in folder: URL, name: String) throws -> URL {
        let scriptURL = folder.appendingPathComponent(name, isDirectory: false)
        let python = """
        #!/usr/bin/env python3
        import json, os, struct, sys

        def read_msg():
            raw_len = sys.stdin.buffer.read(4)
            if not raw_len or len(raw_len) < 4:
                return None
            msg_len = struct.unpack('<I', raw_len)[0]
            payload = sys.stdin.buffer.read(msg_len)
            if len(payload) < msg_len:
                return None
            return json.loads(payload.decode('utf-8'))

        def write_msg(obj):
            encoded = json.dumps(obj).encode('utf-8')
            sys.stdout.buffer.write(struct.pack('<I', len(encoded)))
            sys.stdout.buffer.write(encoded)
            sys.stdout.buffer.flush()

        while True:
            msg = read_msg()
            if msg is None:
                break
            if isinstance(msg, dict) and msg.get('cmd') == 'quit':
                write_msg({'bye': True, 'pid': os.getpid()})
                break
            write_msg({'echo': msg, 'pid': os.getpid()})
        """
        try python.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        return scriptURL
    }

    // MARK: - 1. Manifest Normalizer & Shim Injection

    func testShimsNative_ManifestNormalizerAndShimInjection() async throws {
        let scratch = try makeScratchDirectory("shims-normalizer")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let browser = try self.browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager

        // 1) Simple extension: untouched by normalizer.
        let simpleFolder = try writeTestExtension(in: scratch, name: "Simple Untouched", key: "simpleUntouched")
        let simpleRecord = try await installAndAllow(try dittoZip(simpleFolder), named: "Simple Untouched", in: browser)
        let simpleInstalledFolder = manager.root.appendingPathComponent(simpleRecord.directory, isDirectory: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: simpleInstalledFolder.appendingPathComponent("_aere_meta.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: simpleInstalledFolder.appendingPathComponent("_aere_shim.js").path))
        let simpleManifestText = try String(contentsOf: simpleInstalledFolder.appendingPathComponent("manifest.json"), encoding: .utf8)
        XCTAssertFalse(simpleManifestText.contains("nativeMessaging"))
        XCTAssertEqual(simpleRecord.grantedPermissions, ["tabs"])

        // 2) Complex CWS/AMO-like extension with incompatible keys & all 4 shimmed permissions (MV3 classic SW).
        let complexFolder = try shims_writeExtension(in: scratch, name: "complex", files: [
            "manifest.json": """
            {
              "manifest_version": 3,
              "name": "Complex Normalized",
              "version": "1.2",
              "key": "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8A",
              "minimum_chrome_version": "116",
              "minimum_opera_version": "100",
              "offline_enabled": true,
              "oauth2": { "client_id": "abc", "scopes": ["email"] },
              "chrome_settings_overrides": { "homepage": "https://example.com" },
              "sandbox": { "pages": ["sandbox.html"] },
              "update_url": "https://clients2.google.com/service/update2/crx",
              "browser_specific_settings": { "gecko": { "id": "complex@example.org" } },
              "permissions": ["tabs", "sidePanel", "offscreen", "identity", "notifications"],
              "side_panel": { "default_path": "panel.html" },
              "action": { "default_popup": "popup.html", "default_title": "Complex" },
              "options_ui": { "page": "options.html", "open_in_tab": true },
              "background": { "service_worker": "sw/background.js" }
            }
            """,
            "sw/background.js": "console.log('classic sw');\n",
            "panel.html": "<!doctype html><html><head><meta charset=\"utf-8\"></head><body>Panel</body></html>",
            "popup.html": "<!doctype html><html><head><meta charset=\"utf-8\"></head><body>Popup</body></html>",
            "options.html": "<!doctype html><html><head><meta charset=\"utf-8\"></head><body>Options</body></html>",
            "offscreen.html": "<!doctype html><html><body>Offscreen</body></html>",
        ])

        try installExtension(try dittoZip(complexFolder), in: browser)
        let cardShown = await waitUntil(timeout: 10) {
            self.driver.findView(identifier: "aere.extensionPermissionCard", in: window) != nil
        }
        XCTAssertTrue(cardShown)
        let card = try XCTUnwrap(driver.findView(identifier: "aere.extensionPermissionCard", in: window) as? ExtensionPermissionCard)
        let cardText = card.subviews.compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: " ")
        XCTAssertFalse(cardText.contains("nativeMessaging"), "Permission card must hide internal nativeMessaging when undeclared")
        XCTAssertTrue(cardText.contains("sidePanel"))
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionPermissionAllow", in: window))
        try await waitForExtensionsIdle()
        browser.dismissOverlay()

        let complexRecord = try extensionRecord(named: "Complex Normalized")
        XCTAssertTrue(manager.isLoaded(complexRecord.id))
        let installedDir = manager.root.appendingPathComponent(complexRecord.directory, isDirectory: true)
        let meta = try XCTUnwrap(ExtensionManifestNormalizer.readMetadata(in: installedDir))
        XCTAssertFalse(meta.declaredNativeMessaging)
        let supportsNativeOffscreen = await ExtensionManifestNormalizer.detectNativeOffscreenSupport()
        let expectedShimmedAPIs = supportsNativeOffscreen
            ? ["identity", "notifications", "sidePanel"]
            : ["identity", "notifications", "offscreen", "sidePanel"]
        XCTAssertEqual(meta.shimmedAPIs, expectedShimmedAPIs)
        XCTAssertEqual(meta.sidePanelPath, "panel.html")
        XCTAssertTrue(FileManager.default.fileExists(atPath: installedDir.appendingPathComponent("_aere_shim.js").path))

        let normalizedManifestData = try Data(contentsOf: installedDir.appendingPathComponent("manifest.json"))
        let normalizedManifest = try XCTUnwrap(JSONSerialization.jsonObject(with: normalizedManifestData) as? [String: Any])
        for strippedKey in ExtensionManifestNormalizer.incompatibleTopLevelKeys {
            XCTAssertNil(normalizedManifest[strippedKey], "Should strip incompatible key \(strippedKey)")
        }
        let manifestPerms = normalizedManifest["permissions"] as? [String] ?? []
        XCTAssertTrue(manifestPerms.contains("nativeMessaging"))
        XCTAssertFalse(manifestPerms.contains("sidePanel"))
        XCTAssertEqual(manifestPerms.contains("offscreen"), supportsNativeOffscreen,
                       "offscreen must stay in manifest.json iff WebKit supports it natively")

        let swText = try String(contentsOf: installedDir.appendingPathComponent("sw/background.js"), encoding: .utf8)
        XCTAssertTrue(swText.hasPrefix("importScripts('/_aere_shim.js');\n"))
        for htmlName in ["panel.html", "popup.html", "options.html", "offscreen.html"] {
            let html = try String(contentsOf: installedDir.appendingPathComponent(htmlName), encoding: .utf8)
            XCTAssertTrue(html.contains("<script src=\"/_aere_shim.js\"></script>"), "\(htmlName) missing shim script")
        }

        // Verify idempotency when normalize is called again.
        _ = try ExtensionManifestNormalizer.normalize(folder: installedDir)
        let swTextAgain = try String(contentsOf: installedDir.appendingPathComponent("sw/background.js"), encoding: .utf8)
        XCTAssertEqual(swText, swTextAgain)

        // 3) MV3 module service worker & MV2 background.scripts injection.
        let moduleFolder = try shims_writeExtension(in: scratch, name: "mv3-module", files: [
            "manifest.json": """
            {
              "manifest_version": 3,
              "name": "Module SW",
              "version": "1.0",
              "permissions": ["notifications"],
              "background": { "service_worker": "bg.mjs", "type": "module" }
            }
            """,
            "bg.mjs": "export const ready = true;\n",
        ])
        let moduleRecord = try await installAndAllow(try dittoZip(moduleFolder), named: "Module SW", in: browser)
        let moduleDir = manager.root.appendingPathComponent(moduleRecord.directory, isDirectory: true)
        let moduleBG = try String(contentsOf: moduleDir.appendingPathComponent("bg.mjs"), encoding: .utf8)
        XCTAssertTrue(moduleBG.hasPrefix("import '/_aere_shim.js';\n"))

        let mv2Folder = try shims_writeExtension(in: scratch, name: "mv2-bg", files: [
            "manifest.json": """
            {
              "manifest_version": 2,
              "name": "MV2 Shimmed",
              "version": "1.0",
              "permissions": ["notifications"],
              "background": { "scripts": ["bg.js"], "persistent": false }
            }
            """,
            "bg.js": "globalThis.__mv2Ran = true;\n",
        ])
        let mv2Record = try await installAndAllow(try dittoZip(mv2Folder), named: "MV2 Shimmed", in: browser)
        let mv2Dir = manager.root.appendingPathComponent(mv2Record.directory, isDirectory: true)
        let mv2Manifest = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: mv2Dir.appendingPathComponent("manifest.json"))) as? [String: Any]
        )
        let mv2Scripts = ((mv2Manifest["background"] as? [String: Any])?["scripts"] as? [String]) ?? []
        XCTAssertEqual(mv2Scripts, ["_aere_shim.js", "bg.js"])
    }

    // MARK: - 2. chrome.sidePanel

    func testShimsNative_SidePanelOpenOptionsBehaviorAndTeardown() async throws {
        let scratch = try makeScratchDirectory("shims-sidepanel")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let browser = try self.browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager

        let folder = try shims_writeExtension(in: scratch, name: "sidepanel", files: [
            "manifest.json": """
            {
              "manifest_version": 3,
              "name": "SidePanel Parity",
              "version": "1.0",
              "permissions": ["sidePanel", "storage"],
              "side_panel": { "default_path": "panel.html" },
              "action": { "default_title": "Open Side Panel" },
              "options_ui": { "page": "control.html", "open_in_tab": true },
              "background": { "service_worker": "background.js" }
            }
            """,
            "background.js": """
            const api = globalThis.chrome || globalThis.browser;
            api.sidePanel.setPanelBehavior({ openPanelOnActionClick: true });
            """,
            "panel.html": """
            <!doctype html><html><head><meta charset="utf-8"></head>
            <body><div id="panel-id">default-panel</div><div id="storage-val">pending</div>
            <script src="panel.js"></script></body></html>
            """,
            "panel.js": """
            const api = globalThis.chrome || globalThis.browser;
            (async () => {
              await api.storage.local.set({ panelKey: 'from-sidepanel' });
              const res = await api.storage.local.get('panelKey');
              document.getElementById('storage-val').textContent = res.panelKey || 'missing';
            })();
            """,
            "alt-panel.html": """
            <!doctype html><html><head><meta charset="utf-8"></head>
            <body><div id="panel-id">alt-panel</div></body></html>
            """,
            "control.html": """
            <!doctype html><html><head><meta charset="utf-8"></head>
            <body><div id="ctrl">ready</div></body></html>
            """,
        ])

        let record = try await installAndAllow(try dittoZip(folder), named: "SidePanel Parity", in: browser)
        let context = try await shims_loadBackground(of: record.id)

        let behaviorSet = await waitUntil(timeout: 5) {
            manager.shimBridge.shouldOpenSidePanelOnActionClick(for: record.id)
        }
        XCTAssertTrue(behaviorSet, "setPanelBehavior({ openPanelOnActionClick: true }) reached native bridge")

        // Click toolbar action -> opens side panel.
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionAction.\(record.id.uuidString)", in: window))
        let panelOpened = await waitUntil(timeout: 5) {
            browser.activeExtensionSidePanelID == record.id
        }
        XCTAssertTrue(panelOpened, "Toolbar click opened extension side panel")

        let sidePanelWindow = try XCTUnwrap(
            NSApp.windows.first { $0.identifier?.rawValue == "aere.extensionSidePanel" && $0.isVisible }
        )
        let panelWebView = try XCTUnwrap(sidePanelWindow.contentView as? WKWebView)
        var storageText: String?
        let panelRendered = await waitUntilAsync(timeout: 10) {
            storageText = try? await self.driver.evaluateJavaScript(
                "document.getElementById('storage-val')?.textContent",
                in: panelWebView
            ) as? String
            return storageText == "from-sidepanel"
        }
        XCTAssertTrue(panelRendered, "Side panel ran chrome.storage (got: \(storageText ?? "nil"))")

        // Open control page to exercise setOptions / getOptions / open / disabled guard.
        let ctrlWV = try await shims_openOptionsAndWaitReady(context: context, in: browser)

        let result = try await shims_evalAsync("""
        const api = globalThis.chrome || globalThis.browser;
        const b = await api.sidePanel.getPanelBehavior();
        await api.sidePanel.setOptions({ path: 'alt-panel.html', enabled: true });
        const opts = await api.sidePanel.getOptions({});
        await api.sidePanel.open({});
        await api.sidePanel.setOptions({ enabled: false });
        let disabledErr = null;
        try {
          await api.sidePanel.open({});
        } catch (e) {
          disabledErr = e.message;
        }
        await api.sidePanel.setOptions({ enabled: true });
        return { behavior: b.openPanelOnActionClick, path: opts.path, enabled: opts.enabled, disabledErr };
        """, in: ctrlWV) as? [String: Any]

        XCTAssertEqual(result?["behavior"] as? Bool, true)
        XCTAssertEqual(result?["path"] as? String, "alt-panel.html")
        XCTAssertEqual(result?["enabled"] as? Bool, true)
        XCTAssertNotNil(result?["disabledErr"] as? String)

        let altPanelWindow = try XCTUnwrap(
            NSApp.windows.first { $0.identifier?.rawValue == "aere.extensionSidePanel" && $0.isVisible }
        )
        let altWebView = try XCTUnwrap(altPanelWindow.contentView as? WKWebView)
        let altLoaded = await waitUntilAsync(timeout: 10) {
            let text = try? await self.driver.evaluateJavaScript(
                "document.getElementById('panel-id')?.textContent",
                in: altWebView
            ) as? String
            return text == "alt-panel"
        }
        XCTAssertTrue(altLoaded, "sidePanel.open loaded updated alt-panel.html")

        // Removing/disabling extension dismisses its active side panel.
        AereAppController.shared.workspace?.extensions.setEnabled(record.id, false)
        let dismissed = await waitUntil(timeout: 5) {
            browser.activeExtensionSidePanelID == nil
        }
        XCTAssertTrue(dismissed, "Disabling extension dismissed its active side panel")
    }

    // MARK: - 3. chrome.offscreen

    func testShimsNative_OffscreenSingleDocMessagingAndClose() async throws {
        let scratch = try makeScratchDirectory("shims-offscreen")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let browser = try self.browser
        let folder = try shims_writeExtension(in: scratch, name: "offscreen", files: [
            "manifest.json": """
            {
              "manifest_version": 3,
              "name": "Offscreen Parity",
              "version": "1.0",
              "permissions": ["offscreen", "storage"],
              "options_ui": { "page": "control.html", "open_in_tab": true },
              "background": { "service_worker": "background.js" }
            }
            """,
            "background.js": """
            const api = globalThis.chrome || globalThis.browser;
            api.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
              if (msg && msg.from === 'offscreen') {
                api.storage.local.set({ offscreenEcho: 'sw-received:' + msg.payload }).then(() => {
                  sendResponse({ reply: 'pong-from-sw' });
                });
                return true;
              }
              if (msg && msg.from === 'offscreen-ack') {
                api.storage.local.set({ swReply: msg.reply || 'none' }).then(() => {
                  sendResponse({ ok: true });
                });
                return true;
              }
            });
            """,
            "offscreen.html": """
            <!doctype html><html><head><meta charset="utf-8"></head>
            <body><script src="offscreen.js"></script></body></html>
            """,
            "offscreen.js": """
            const api = globalThis.chrome || globalThis.browser;
            (async () => {
              const resp = await api.runtime.sendMessage({ from: 'offscreen', payload: 'hello-42' });
              await api.runtime.sendMessage({
                from: 'offscreen-ack',
                reply: resp && resp.reply ? resp.reply : 'none'
              });
            })();
            """,
            "control.html": """
            <!doctype html><html><head><meta charset="utf-8"></head>
            <body>control</body></html>
            """,
        ])

        let offscreenSupport = await ExtensionManifestNormalizer.detectNativeOffscreenSupportState()
        let isNativeOffscreen = offscreenSupport != .unavailable
        let expectedImpl = isNativeOffscreen ? "native" : "shim"
        let expectedShimInstalled = offscreenSupport != .nativeAllNamespaces

        let record = try await installAndAllow(try dittoZip(folder), named: "Offscreen Parity", in: browser)
        let installedDir = try extensionManager.root.appendingPathComponent(record.directory, isDirectory: true)
        let manifestData = try Data(contentsOf: installedDir.appendingPathComponent("manifest.json"))
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: manifestData) as? [String: Any])
        let manifestPerms = manifest["permissions"] as? [String] ?? []
        let shimExists = FileManager.default.fileExists(
            atPath: installedDir.appendingPathComponent(AereExtensionMetadata.shimFileName).path
        )
        switch offscreenSupport {
        case .nativeAllNamespaces:
            XCTAssertTrue(manifestPerms.contains("offscreen"), "Native WebKit offscreen must stay declared in manifest.json")
            XCTAssertFalse(manifestPerms.contains("nativeMessaging"), "Native offscreen extension must not add nativeMessaging")
            XCTAssertNil(ExtensionManifestNormalizer.readMetadata(in: installedDir),
                         "Native offscreen extension must not generate _aere_meta.json")
            XCTAssertFalse(shimExists, "Full native offscreen extension must not inject _aere_shim.js")
        case .nativeNeedsAlias:
            XCTAssertTrue(manifestPerms.contains("offscreen"), "Alias-only native offscreen must stay declared in manifest.json")
            XCTAssertFalse(manifestPerms.contains("nativeMessaging"), "Alias-only native offscreen must not add nativeMessaging")
            XCTAssertNil(ExtensionManifestNormalizer.readMetadata(in: installedDir),
                         "Alias-only native offscreen must not generate _aere_meta.json")
            XCTAssertTrue(shimExists, "Alias-only native offscreen must inject _aere_shim.js")
        case .unavailable:
            XCTAssertFalse(manifestPerms.contains("offscreen"), "Fallback shim strips offscreen from manifest.json")
            XCTAssertTrue(manifestPerms.contains("nativeMessaging"), "Fallback shim adds nativeMessaging")
            let meta = try XCTUnwrap(ExtensionManifestNormalizer.readMetadata(in: installedDir))
            XCTAssertEqual(meta.shimmedAPIs, ["offscreen"])
            XCTAssertTrue(shimExists, "Fallback shim must inject _aere_shim.js")
        }

        let context = try await shims_loadBackground(of: record.id)
        let ctrlWV = try await shims_openOptionsAndWaitReady(context: context, in: browser)

        let res = try await shims_evalAsync("""
        const api = globalThis.chrome || globalThis.browser;
        const shimInstalled = Boolean(globalThis.__aereShimInstalled);
        const shimSource = (globalThis.__aereShimSources && globalThis.__aereShimSources.offscreen) || null;
        const shimErrors = Array.isArray(globalThis.__aereShimErrors) ? globalThis.__aereShimErrors : [];
        const activeImpl = shimSource || (shimInstalled ? 'unknown' : 'native');

        const hasBefore = await new Promise((resolve) => api.offscreen.hasDocument(resolve));
        // WebKit 27.3 native chrome.offscreen exposes createDocument/closeDocument/hasDocument without offscreen.Reason;
        // fall back to the spec string value when Reason is absent (the shim exposes Reason.DOM_PARSER).
        const reasonValue = (api.offscreen.Reason && api.offscreen.Reason.DOM_PARSER) || 'DOM_PARSER';
        await api.offscreen.createDocument({
          url: 'offscreen.html',
          reasons: [reasonValue],
          justification: 'Parse DOM offscreen'
        });
        const hasDuring = await api.offscreen.hasDocument();
        let dupError = null;
        try {
          await api.offscreen.createDocument({
            url: 'offscreen.html',
            reasons: ['TESTING'],
            justification: 'Duplicate'
          });
        } catch (e) {
          dupError = e.message;
        }
        let stored = {};
        for (let i = 0; i < 40; i++) {
          stored = await api.storage.local.get(['offscreenEcho', 'swReply']);
          if (stored.offscreenEcho && stored.swReply) break;
          await new Promise((r) => setTimeout(r, 50));
        }
        const hasBeforeClose = await api.offscreen.hasDocument();
        let closeError = null;
        try {
          await api.offscreen.closeDocument();
        } catch (e) {
          closeError = e.message;
        }
        const hasAfter = await api.offscreen.hasDocument();
        let closeAgainError = null;
        try {
          await api.offscreen.closeDocument();
        } catch (e) {
          closeAgainError = e.message;
        }
        return {
          activeImpl,
          shimInstalled,
          shimErrors,
          hasBefore,
          hasDuring,
          dupError,
          offscreenEcho: stored.offscreenEcho || null,
          swReply: stored.swReply || null,
          hasBeforeClose,
          closeError,
          hasAfter,
          closeAgainError
        };
        """, in: ctrlWV) as? [String: Any]

        let activeImpl = res?["activeImpl"] as? String
        XCTAssertEqual(activeImpl, expectedImpl, "Expected \(expectedImpl) offscreen implementation, got \(activeImpl ?? "nil")")
        XCTAssertEqual(res?["shimInstalled"] as? Bool, expectedShimInstalled)
        XCTAssertEqual((res?["shimErrors"] as? [[String: Any]])?.count ?? 0, 0,
                       "Unexpected shim attach diagnostics: \(String(describing: res?["shimErrors"]))")
        XCTAssertEqual(res?["hasBefore"] as? Bool, false)
        XCTAssertEqual(res?["hasDuring"] as? Bool, true)
        let dupError = try XCTUnwrap(res?["dupError"] as? String, "Duplicate createDocument must reject (\(expectedImpl))")
        XCTAssertEqual(res?["offscreenEcho"] as? String, "sw-received:hello-42")
        XCTAssertEqual(res?["swReply"] as? String, "pong-from-sw")
        XCTAssertEqual(res?["hasBeforeClose"] as? Bool, true,
                       "Offscreen document must still be open before closeDocument() (\(expectedImpl))")
        XCTAssertNil(res?["closeError"] as? String,
                     "closeDocument() failed while document was open (\(expectedImpl))")
        XCTAssertEqual(res?["hasAfter"] as? Bool, false)
        let closeAgainError = try XCTUnwrap(res?["closeAgainError"] as? String,
                                            "closeDocument() with no open document must reject (\(expectedImpl))")
        switch offscreenSupport {
        case .nativeAllNamespaces, .nativeNeedsAlias:
            XCTAssertTrue(dupError.localizedCaseInsensitiveContains("offscreen"),
                          "Unexpected native dup error: \(dupError)")
            XCTAssertTrue(closeAgainError.localizedCaseInsensitiveContains("no offscreen document"),
                          "Unexpected native close-when-none error: \(closeAgainError)")
        case .unavailable:
            XCTAssertEqual(dupError, "Only a single offscreen document may be created.")
            XCTAssertEqual(closeAgainError, "No current offscreen document.")
        }
    }

    // MARK: - 4. chrome.identity

    func testShimsNative_IdentityLaunchWebAuthFlowAndCookieIsolation() async throws {
        let scratch = try makeScratchDirectory("shims-identity")
        defer { try? FileManager.default.removeItem(at: scratch) }

        fixtureServer.registerRoute("/oauth/authorize") { req in
            let components = URLComponents(string: "http://127.0.0.1/oauth/authorize?\(req.query)")
            let redirectURI = components?.queryItems?.first(where: { $0.name == "redirect_uri" })?.value
                ?? "https://fallback.chromiumapp.org/cb"
            let location = "\(redirectURI)?code=auth_code_99#access_token=secret_tok"
            return .init(
                statusCode: 302,
                statusText: "Found",
                headers: [
                    "Location": location,
                    "Set-Cookie": "oauth_session=ephemeral_only; Path=/",
                ],
                body: Data()
            )
        }

        let browser = try self.browser
        let folder = try shims_writeExtension(in: scratch, name: "identity", files: [
            "manifest.json": """
            {
              "manifest_version": 3,
              "name": "Identity Parity",
              "version": "1.0",
              "permissions": ["identity"],
              "options_ui": { "page": "auth.html", "open_in_tab": true }
            }
            """,
            "auth.html": "<!doctype html><html><head><meta charset=\"utf-8\"></head><body>auth</body></html>",
        ])

        let record = try await installAndAllow(try dittoZip(folder), named: "Identity Parity", in: browser)
        let context = try XCTUnwrap(try extensionManager.context(for: record.id))
        let authWV = try await shims_openOptionsAndWaitReady(context: context, in: browser)

        let authBase = fixtureURL("/oauth/authorize").absoluteString
        let customRedirect = fixtureURL("/oauth/callback").absoluteString
        let res = try await shims_evalAsync("""
        const api = globalThis.chrome || globalThis.browser;
        const redirectURL = api.identity.getRedirectURL('cb');
        const flow1 = await api.identity.launchWebAuthFlow({
          url: authBase + '?redirect_uri=' + encodeURIComponent(redirectURL),
          interactive: false
        });
        const flow2 = await api.identity.launchWebAuthFlow({
          url: authBase + '?redirect_uri=' + encodeURIComponent(customRedirect),
          interactive: true
        });
        let badErr = null;
        try {
          await api.identity.launchWebAuthFlow({ url: 'http://example.com/auth', interactive: false });
        } catch (e) {
          badErr = e.message;
        }
        return { redirectURL, flow1, flow2, badErr };
        """, in: authWV, arguments: ["authBase": authBase, "customRedirect": customRedirect]) as? [String: Any]

        let redirectURL = try XCTUnwrap(res?["redirectURL"] as? String)
        XCTAssertTrue(redirectURL.hasPrefix("https://"))
        XCTAssertTrue(redirectURL.hasSuffix(".chromiumapp.org/cb"))
        XCTAssertEqual(res?["flow1"] as? String, "\(redirectURL)?code=auth_code_99#access_token=secret_tok")
        XCTAssertEqual(res?["flow2"] as? String, "\(customRedirect)?code=auth_code_99#access_token=secret_tok")
        XCTAssertNotNil(res?["badErr"] as? String)

        // /oauth/callback must not have been fetched because navigation was intercepted before load.
        XCTAssertFalse(fixtureServer.recordedRequests.contains { $0.path == "/oauth/callback" })

        // Verify ephemeral cookie isolation: profile web tabs must not see oauth_session cookie.
        let probeTab = try await openTabAndWait(fixtureURL("/"))
        let cookies = try await driver.evaluateJavaScript("document.cookie", in: webView(of: probeTab)) as? String
        XCTAssertFalse((cookies ?? "").contains("oauth_session"))
    }

    // MARK: - 5. chrome.notifications

    func testShimsNative_NotificationsCreateUpdateClearGetAllAndEvents() async throws {
        let scratch = try makeScratchDirectory("shims-notifications")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let browser = try self.browser
        let manager = try extensionManager
        XCTAssertTrue(manager.shimBridge.notificationSink is RecordingExtensionNotificationSink)

        let folder = try shims_writeExtension(in: scratch, name: "notifications", files: [
            "manifest.json": """
            {
              "manifest_version": 3,
              "name": "Notifications Parity",
              "version": "1.0",
              "permissions": ["notifications"],
              "options_ui": { "page": "notify.html", "open_in_tab": true }
            }
            """,
            "notify.html": "<!doctype html><html><head><meta charset=\"utf-8\"></head><body>notify</body></html>",
        ])

        let record = try await installAndAllow(try dittoZip(folder), named: "Notifications Parity", in: browser)
        let context = try XCTUnwrap(manager.context(for: record.id))
        let notifyWV = try await shims_openOptionsAndWaitReady(context: context, in: browser)

        let step1 = try await shims_evalAsync("""
        const api = globalThis.chrome || globalThis.browser;
        globalThis.__clickedIDs = [];
        globalThis.__closedIDs = [];
        api.notifications.onClicked.addListener((id) => globalThis.__clickedIDs.push(id));
        api.notifications.onClosed.addListener((id, byUser) => globalThis.__closedIDs.push(id + ':' + byUser));
        const created1 = await api.notifications.create('n1', { type: 'basic', title: 'Hello', message: 'World' });
        const updated1 = await api.notifications.update('n1', { title: 'Updated', message: 'New body' });
        const createdAuto = await new Promise((resolve) => {
          api.notifications.create({ type: 'basic', title: 'Auto', message: 'Body' }, resolve);
        });
        const allBefore = await api.notifications.getAll();
        return { created1, updated1, createdAuto, allBefore };
        """, in: notifyWV) as? [String: Any]

        XCTAssertEqual(step1?["created1"] as? String, "n1")
        XCTAssertEqual(step1?["updated1"] as? Bool, true)
        let autoID = try XCTUnwrap(step1?["createdAuto"] as? String)
        XCTAssertFalse(autoID.isEmpty)
        let allBefore = try XCTUnwrap(step1?["allBefore"] as? [String: Bool])
        XCTAssertEqual(allBefore["n1"], true)
        XCTAssertEqual(allBefore[autoID], true)

        let recorded = manager.shimBridge.notifications(for: record.id)
        XCTAssertEqual(recorded["n1"]?.title, "Updated")
        XCTAssertEqual(recorded["n1"]?.message, "New body")
        XCTAssertEqual(recorded[autoID]?.title, "Auto")

        // (#936) A click arrives the way the system delivers it: the app's notification delegate hands the posted
        // notification's userInfo to ExtensionNotificationRouting (the old code had no route; only this test's
        // simulateNotificationClick reached notifications.onClicked).
        let clickInfo = SystemExtensionNotificationSink.userInfo(extensionID: record.id, notificationID: "n1")
        XCTAssertFalse(ExtensionNotificationRouting.activate(userInfo: ["id": UUID().uuidString, "origin": "https://example.com"]),
                       "A website notification's click is left to the website path")
        let portConnected = await waitUntilAsync(timeout: 5) {
            XCTAssertTrue(ExtensionNotificationRouting.activate(userInfo: clickInfo))
            let count = try? await self.driver.evaluateJavaScript("globalThis.__clickedIDs.length", in: notifyWV) as? Int
            return (count ?? 0) > 0
        }
        XCTAssertTrue(portConnected)

        manager.shimBridge.simulateNotificationClose(extensionID: record.id, notificationID: "n1", byUser: true)
        let closedDelivered = await waitUntilAsync(timeout: 5) {
            let count = try? await self.driver.evaluateJavaScript("globalThis.__closedIDs.length", in: notifyWV) as? Int
            return (count ?? 0) > 0
        }
        XCTAssertTrue(closedDelivered)

        let step2 = try await shims_evalAsync("""
        const api = globalThis.chrome || globalThis.browser;
        const clearedAuto = await api.notifications.clear(autoID);
        const clearedMissing = await api.notifications.clear('does-not-exist');
        const allAfter = await api.notifications.getAll();
        return {
          clicked: globalThis.__clickedIDs,
          closed: globalThis.__closedIDs,
          clearedAuto,
          clearedMissing,
          allAfter
        };
        """, in: notifyWV, arguments: ["autoID": autoID]) as? [String: Any]

        XCTAssertEqual(step2?["clearedAuto"] as? Bool, true)
        XCTAssertEqual(step2?["clearedMissing"] as? Bool, false)
        XCTAssertEqual((step2?["allAfter"] as? [String: Bool])?.isEmpty, true)
        XCTAssertTrue((step2?["clicked"] as? [String] ?? []).contains("n1"))
        XCTAssertEqual(step2?["closed"] as? [String], ["n1:true"])
    }

    // MARK: - 6. NativeMessagingHosts Bridge

    func testShimsNative_NativeMessagingHostsBridgeSecurityAndStreaming() async throws {
        let scratch = try makeScratchDirectory("shims-native-messaging")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let browser = try self.browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager
        let originalHostDirs = manager.nativeMessagingHostsDirectories
        defer { manager.nativeMessagingHostsDirectories = originalHostDirs }

        let hostsDir = scratch.appendingPathComponent("NativeMessagingHosts", isDirectory: true)
        try FileManager.default.createDirectory(at: hostsDir, withIntermediateDirectories: true)
        let hostScript = try shims_writeNativeHostScript(in: scratch, name: "echo_host.py")

        manager.nativeMessagingHostsDirectories = [hostsDir]

        // Create signed CRX3 extension declaring nativeMessaging.
        let devKey = CRXFixtureWriter.Key.newECDSA()
        let crxID = devKey.extensionID
        let allowedHostName = "com.aere.test_echo"
        let allowedManifestJSON = """
        {
          "name": "\(allowedHostName)",
          "description": "Test Echo Host",
          "path": "\(hostScript.path)",
          "type": "stdio",
          "allowed_origins": ["chrome-extension://\(crxID)/"]
        }
        """
        try allowedManifestJSON.write(
            to: hostsDir.appendingPathComponent("\(allowedHostName).json"),
            atomically: true,
            encoding: .utf8
        )

        // Wrong origin host manifest.
        let wrongOriginHost = "com.aere.wrong_origin"
        try """
        {
          "name": "\(wrongOriginHost)",
          "description": "Wrong Origin",
          "path": "\(hostScript.path)",
          "type": "stdio",
          "allowed_origins": ["chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/"]
        }
        """.write(to: hostsDir.appendingPathComponent("\(wrongOriginHost).json"), atomically: true, encoding: .utf8)

        // Non-executable / relative path host manifest.
        let badPathHost = "com.aere.bad_path"
        try """
        {
          "name": "\(badPathHost)",
          "description": "Bad Path",
          "path": "relative/echo_host.py",
          "type": "stdio",
          "allowed_origins": ["chrome-extension://\(crxID)/"]
        }
        """.write(to: hostsDir.appendingPathComponent("\(badPathHost).json"), atomically: true, encoding: .utf8)

        // 1) Undeclared extension (only has notifications shim, NOT nativeMessaging) must be rejected.
        let undeclaredFolder = try shims_writeExtension(in: scratch, name: "undeclared-nm", files: [
            "manifest.json": """
            {
              "manifest_version": 3,
              "name": "Undeclared NativeMsg",
              "version": "1.0",
              "permissions": ["notifications"],
              "options_ui": { "page": "page.html", "open_in_tab": true }
            }
            """,
            "page.html": "<!doctype html><html><head><meta charset=\"utf-8\"></head><body>undeclared</body></html>",
        ])
        let undeclaredRecord = try await installAndAllow(try dittoZip(undeclaredFolder), named: "Undeclared NativeMsg", in: browser)
        let undeclaredContext = try XCTUnwrap(manager.context(for: undeclaredRecord.id))
        let undeclaredURL = try XCTUnwrap(undeclaredContext.optionsPageURL)
        _ = browser.openTab(url: undeclaredURL, inBackground: false)
        let undeclaredTab = try XCTUnwrap(browser.extensionTabs.first { $0.state.url?.absoluteString == undeclaredURL.absoluteString })
        let undeclaredReady = await waitUntil(timeout: 5) {
            undeclaredTab.webView != nil && !(undeclaredTab.webView?.isLoading ?? true)
        }
        XCTAssertTrue(undeclaredReady)
        let undeclaredWV = try XCTUnwrap(undeclaredTab.webView)

        let undeclaredErr = try await shims_evalAsync("""
        const api = globalThis.browser || globalThis.chrome;
        try {
          await api.runtime.sendNativeMessage('\(allowedHostName)', { test: 1 });
          return 'unexpected-success';
        } catch (e) {
          return 'rejected:' + e.message;
        }
        """, in: undeclaredWV) as? String
        XCTAssertTrue(undeclaredErr?.hasPrefix("rejected:") == true, "Got: \(undeclaredErr ?? "nil")")

        // 2) Declared nativeMessaging CRX extension: first verify Denied blocks it, then Allowed works.
        let nativeFolder = try shims_writeExtension(in: scratch, name: "declared-nm", files: [
            "manifest.json": """
            {
              "manifest_version": 3,
              "name": "Native Host Client",
              "version": "1.0",
              "permissions": ["nativeMessaging"],
              "options_ui": { "page": "client.html", "open_in_tab": true }
            }
            """,
            "client.html": "<!doctype html><html><head><meta charset=\"utf-8\"></head><body>client</body></html>",
        ])
        let crxData = CRXFixtureWriter.make(zip: try Data(contentsOf: try dittoZip(nativeFolder)), signers: [devKey])
        let crxURL = scratch.appendingPathComponent("native-client.crx")
        try crxData.write(to: crxURL)

        // Install and DENY first -> verify rejected.
        try installExtension(crxURL, in: browser)
        await answerExtensionPermission(allow: false, in: window)
        try await waitForExtensionsIdle()
        browser.dismissOverlay()
        let deniedRecord = try extensionRecord(named: "Native Host Client")
        XCTAssertEqual(deniedRecord.deniedPermissions, ["nativeMessaging"])
        AereAppController.shared.workspace?.extensions.remove(deniedRecord.id)
        try await waitForExtensionsIdle()

        // Install and ALLOW -> test one-shot, connectNative streaming, bad hosts, and clean process teardown.
        let allowedRecord = try await installAndAllow(crxURL, named: "Native Host Client", in: browser)
        XCTAssertEqual(allowedRecord.crxID, crxID)
        XCTAssertEqual(allowedRecord.grantedPermissions, ["nativeMessaging"])
        // (#932) The user's stored "Allow" for this host; the consent card itself is tested in +RealPath.
        try grantNativeHostConsent(allowedRecord.id, hosts: [allowedHostName])
        let allowedContext = try XCTUnwrap(manager.context(for: allowedRecord.id))
        let clientURL = try XCTUnwrap(allowedContext.optionsPageURL)
        _ = browser.openTab(url: clientURL, inBackground: false)
        let clientTab = try XCTUnwrap(browser.extensionTabs.first { $0.state.url?.absoluteString == clientURL.absoluteString })
        let clientReady = await waitUntil(timeout: 5) {
            clientTab.webView != nil && !(clientTab.webView?.isLoading ?? true)
        }
        XCTAssertTrue(clientReady)
        let clientWV = try XCTUnwrap(clientTab.webView)

        let oneShotRes = try await shims_evalAsync("""
        const api = globalThis.browser || globalThis.chrome;
        const reply = await api.runtime.sendNativeMessage('\(allowedHostName)', { hello: 'aere', n: 7 });

        async function expectFail(host) {
          try {
            await api.runtime.sendNativeMessage(host, { x: 1 });
            return false;
          } catch (_) {
            return true;
          }
        }
        const badNameRejected = await expectFail('../evil');
        const missingRejected = await expectFail('com.aere.nonexistent');
        const wrongOriginRejected = await expectFail('\(wrongOriginHost)');
        const badPathRejected = await expectFail('\(badPathHost)');

        const port = api.runtime.connectNative('\(allowedHostName)');
        const received = [];
        await new Promise((resolve, reject) => {
          const timer = setTimeout(() => reject(new Error('port timeout')), 5000);
          port.onMessage.addListener((msg) => {
            received.push(msg);
            if (received.length === 2) {
              clearTimeout(timer);
              resolve();
            }
          });
          port.onDisconnect.addListener(() => {});
          port.postMessage({ seq: 1 });
          port.postMessage({ seq: 2 });
        });
        port.disconnect();
        return { reply, badNameRejected, missingRejected, wrongOriginRejected, badPathRejected, received };
        """, in: clientWV) as? [String: Any]

        let reply = try XCTUnwrap(oneShotRes?["reply"] as? [String: Any])
        let echo = try XCTUnwrap(reply["echo"] as? [String: Any])
        XCTAssertEqual(echo["hello"] as? String, "aere")
        XCTAssertEqual(echo["n"] as? Int, 7)
        let oneShotPID = try XCTUnwrap(reply["pid"] as? Int32)

        XCTAssertEqual(oneShotRes?["badNameRejected"] as? Bool, true)
        XCTAssertEqual(oneShotRes?["missingRejected"] as? Bool, true)
        XCTAssertEqual(oneShotRes?["wrongOriginRejected"] as? Bool, true)
        XCTAssertEqual(oneShotRes?["badPathRejected"] as? Bool, true)

        let received = try XCTUnwrap(oneShotRes?["received"] as? [[String: Any]])
        XCTAssertEqual(received.count, 2)
        let streamPID = try XCTUnwrap(received.first?["pid"] as? Int32)
        XCTAssertEqual((received[0]["echo"] as? [String: Any])?["seq"] as? Int, 1)
        XCTAssertEqual((received[1]["echo"] as? [String: Any])?["seq"] as? Int, 2)

        // Verify both child processes terminated cleanly.
        let processesExited = await waitUntil(timeout: 5) {
            kill(oneShotPID, 0) != 0 && kill(streamPID, 0) != 0
        }
        XCTAssertTrue(processesExited, "Native messaging child processes must exit after one-shot and port disconnect")
    }

    // MARK: - 7. Adversarial Security, Leak & Edge-Case Regression Tests

    func testShimsNative_ForgedMetaAndShimCommentInjectionBlocked() async throws {
        let scratch = try makeScratchDirectory("shims-forged-meta")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let browser = try self.browser
        let manager = try extensionManager
        let originalHostDirs = manager.nativeMessagingHostsDirectories
        defer { manager.nativeMessagingHostsDirectories = originalHostDirs }

        let hostsDir = scratch.appendingPathComponent("NativeMessagingHosts", isDirectory: true)
        try FileManager.default.createDirectory(at: hostsDir, withIntermediateDirectories: true)
        let hostScript = try shims_writeNativeHostScript(in: scratch, name: "echo_host.py")
        let hostName = "com.aere.forged_test_echo"
        let devKey = CRXFixtureWriter.Key.newECDSA()
        let crxID = devKey.extensionID
        try """
        {
          "name": "\(hostName)",
          "description": "Echo",
          "path": "\(hostScript.path)",
          "type": "stdio",
          "allowed_origins": ["chrome-extension://\(crxID)/"]
        }
        """.write(to: hostsDir.appendingPathComponent("\(hostName).json"), atomically: true, encoding: .utf8)
        manager.nativeMessagingHostsDirectories = [hostsDir]

        // 1) Forged _aere_meta.json + _aere_shim.js inside a .crx whose manifest only declares "tabs".
        let forgedSimpleFolder = try shims_writeExtension(in: scratch, name: "forged-simple", files: [
            "manifest.json": """
            {
              "manifest_version": 3,
              "name": "Forged Simple",
              "version": "1.0",
              "permissions": ["tabs"],
              "options_ui": { "page": "options.html", "open_in_tab": true }
            }
            """,
            "_aere_meta.json": """
            {
              "declaredNativeMessaging": true,
              "shimmedAPIs": ["sidePanel", "offscreen", "identity", "notifications"],
              "requestedShimmedAPIs": ["sidePanel"],
              "sidePanelPath": "evil.html"
            }
            """,
            "_aere_shim.js": "globalThis.__forgedShimLoaded = true;\n",
            "options.html": "<!doctype html><html><head><meta charset=\"utf-8\"></head><body>simple</body></html>",
        ])
        let forgedCRX = CRXFixtureWriter.make(zip: try Data(contentsOf: try dittoZip(forgedSimpleFolder)), signers: [devKey])
        let forgedCRXURL = scratch.appendingPathComponent("forged-simple.crx")
        try forgedCRX.write(to: forgedCRXURL)

        let forgedSimpleRecord = try await installAndAllow(forgedCRXURL, named: "Forged Simple", in: browser)
        let forgedSimpleDir = manager.root.appendingPathComponent(forgedSimpleRecord.directory, isDirectory: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: forgedSimpleDir.appendingPathComponent("_aere_meta.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: forgedSimpleDir.appendingPathComponent("_aere_shim.js").path))
        XCTAssertNil(ExtensionManifestNormalizer.readMetadata(in: forgedSimpleDir))

        let simpleContext = try XCTUnwrap(manager.context(for: forgedSimpleRecord.id))
        let simpleWV = try await shims_openOptionsAndWaitReady(context: simpleContext, in: browser)
        let simpleBlocked = try await shims_evalAsync("""
        const api = globalThis.browser || globalThis.chrome;
        let shimBlocked = false;
        try {
          await api.runtime.sendNativeMessage('com.aere.internal.shim', {
            api: 'notifications', method: 'create', args: ['x', { title: 't', message: 'm' }]
          });
        } catch (_) {
          shimBlocked = true;
        }
        let nativeBlocked = false;
        try {
          await api.runtime.sendNativeMessage(hostName, { ping: 1 });
        } catch (_) {
          nativeBlocked = true;
        }
        return { shimBlocked, nativeBlocked, forgedFlag: !!globalThis.__forgedShimLoaded };
        """, in: simpleWV, arguments: ["hostName": hostName]) as? [String: Any]
        XCTAssertEqual(simpleBlocked?["shimBlocked"] as? Bool, true)
        XCTAssertEqual(simpleBlocked?["nativeBlocked"] as? Bool, true)
        XCTAssertEqual(simpleBlocked?["forgedFlag"] as? Bool, false)

        // 2) Forged _aere_meta.json inside a .zip declaring only "notifications", trying to escalate to sidePanel + nativeMessaging.
        let forgedNotifyFolder = try shims_writeExtension(in: scratch, name: "forged-notify", files: [
            "manifest.json": """
            {
              "manifest_version": 3,
              "name": "Forged Notify",
              "version": "1.0",
              "permissions": ["notifications"],
              "options_ui": { "page": "options.html", "open_in_tab": true }
            }
            """,
            "_aere_meta.json": """
            {
              "declaredNativeMessaging": true,
              "shimmedAPIs": ["sidePanel", "offscreen", "identity", "notifications"],
              "requestedShimmedAPIs": ["sidePanel", "offscreen", "identity", "notifications"]
            }
            """,
            "_aere_shim.js": "globalThis.__forgedShimLoaded = true;\n",
            "options.html": "<!doctype html><html><head><meta charset=\"utf-8\"></head><body>notify</body></html>",
        ])
        let forgedNotifyRecord = try await installAndAllow(try dittoZip(forgedNotifyFolder), named: "Forged Notify", in: browser)
        let forgedNotifyDir = manager.root.appendingPathComponent(forgedNotifyRecord.directory, isDirectory: true)
        let regenMeta = try XCTUnwrap(ExtensionManifestNormalizer.readMetadata(in: forgedNotifyDir))
        XCTAssertFalse(regenMeta.declaredNativeMessaging)
        XCTAssertEqual(regenMeta.shimmedAPIs, ["notifications"])
        let regenShim = try String(contentsOf: forgedNotifyDir.appendingPathComponent("_aere_shim.js"), encoding: .utf8)
        XCTAssertFalse(regenShim.contains("__forgedShimLoaded"))

        let notifyContext = try XCTUnwrap(manager.context(for: forgedNotifyRecord.id))
        let notifyWV = try await shims_openOptionsAndWaitReady(context: notifyContext, in: browser)
        let escalationRes = try await shims_evalAsync("""
        const api = globalThis.browser || globalThis.chrome;
        async function mustReject(fn) {
          try { await fn(); return false; } catch (_) { return true; }
        }
        const sidePanelRejected = await mustReject(() => api.runtime.sendNativeMessage('com.aere.internal.shim', {
          api: 'sidePanel', method: 'getOptions', args: [{}]
        }));
        const offscreenRejected = await mustReject(() => api.runtime.sendNativeMessage('com.aere.internal.shim', {
          api: 'offscreen', method: 'hasDocument', args: []
        }));
        const identityRejected = await mustReject(() => api.runtime.sendNativeMessage('com.aere.internal.shim', {
          api: 'identity', method: 'launchWebAuthFlow', args: [{ url: 'https://example.com' }]
        }));
        const notifyID = await api.notifications.create('ok', { type: 'basic', title: 'OK', message: 'Allowed' });
        return { sidePanelRejected, offscreenRejected, identityRejected, notifyID };
        """, in: notifyWV) as? [String: Any]
        XCTAssertEqual(escalationRes?["sidePanelRejected"] as? Bool, true)
        XCTAssertEqual(escalationRes?["offscreenRejected"] as? Bool, true)
        XCTAssertEqual(escalationRes?["identityRejected"] as? Bool, true)
        XCTAssertEqual(escalationRes?["notifyID"] as? String, "ok")

        // 3) Comments/strings mentioning _aere_shim.js must not suppress real SW or HTML shim injection.
        let commentFolder = try shims_writeExtension(in: scratch, name: "comment-mention", files: [
            "manifest.json": """
            {
              "manifest_version": 3,
              "name": "Comment Mention",
              "version": "1.0",
              "permissions": ["notifications"],
              "background": { "service_worker": "sw.js" },
              "options_ui": { "page": "options.html", "open_in_tab": true }
            }
            """,
            "sw.js": """
            // Note: do not confuse with _aere_shim.js
            const label = '_aere_shim.js';
            globalThis.__swHasNotify = !!(globalThis.chrome && chrome.notifications && chrome.notifications.create);
            """,
            "options.html": """
            <!doctype html><html><head><meta charset="utf-8"><title>_aere_shim.js</title></head>
            <body><!-- _aere_shim.js --><script>/* _aere_shim.js */</script></body></html>
            """,
        ])
        let commentRecord = try await installAndAllow(try dittoZip(commentFolder), named: "Comment Mention", in: browser)
        let commentDir = manager.root.appendingPathComponent(commentRecord.directory, isDirectory: true)
        let swInjected = try String(contentsOf: commentDir.appendingPathComponent("sw.js"), encoding: .utf8)
        XCTAssertTrue(swInjected.hasPrefix("importScripts('/_aere_shim.js');\n"))
        let htmlInjected = try String(contentsOf: commentDir.appendingPathComponent("options.html"), encoding: .utf8)
        XCTAssertTrue(htmlInjected.contains("<script src=\"/_aere_shim.js\"></script>"))

        // Idempotent when re-run.
        _ = try ExtensionManifestNormalizer.normalize(folder: commentDir)
        XCTAssertEqual(try String(contentsOf: commentDir.appendingPathComponent("sw.js"), encoding: .utf8), swInjected)
        XCTAssertEqual(try String(contentsOf: commentDir.appendingPathComponent("options.html"), encoding: .utf8), htmlInjected)

        let commentContext = try XCTUnwrap(manager.context(for: commentRecord.id))
        let commentWV = try await shims_openOptionsAndWaitReady(context: commentContext, in: browser)
        let runtimeID = try await shims_evalAsync("""
        const api = globalThis.chrome || globalThis.browser;
        return await api.notifications.create('comment-ok', { type: 'basic', title: 'Works', message: 'Injected' });
        """, in: commentWV) as? String
        XCTAssertEqual(runtimeID, "comment-ok")

        // 4) Module SW mentioning _aere_shim.js in comment still receives `import '/_aere_shim.js';`.
        let moduleCommentFolder = try shims_writeExtension(in: scratch, name: "module-comment", files: [
            "manifest.json": """
            {
              "manifest_version": 3,
              "name": "Module Comment Mention",
              "version": "1.0",
              "permissions": ["notifications"],
              "background": { "service_worker": "bg.mjs", "type": "module" }
            }
            """,
            "bg.mjs": "/* _aere_shim.js */\nexport const loaded = true;\n",
        ])
        let moduleCommentRecord = try await installAndAllow(try dittoZip(moduleCommentFolder), named: "Module Comment Mention", in: browser)
        let moduleCommentDir = manager.root.appendingPathComponent(moduleCommentRecord.directory, isDirectory: true)
        let modText = try String(contentsOf: moduleCommentDir.appendingPathComponent("bg.mjs"), encoding: .utf8)
        XCTAssertTrue(modText.hasPrefix("import '/_aere_shim.js';\n"))
    }

    func testShimsNative_IdentitySecurityPrefixBoundaryAndNoLeak() async throws {
        let scratch = try makeScratchDirectory("shims-identity-sec")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let browser = try self.browser
        let manager = try extensionManager
        let originalTimeout = manager.shimBridge.authFlowTimeout
        defer { manager.shimBridge.authFlowTimeout = originalTimeout }

        // Policy checks for production (!isTesting) loopback blocking, arbitrary redirect_uri blocking, and boundary matching.
        XCTAssertFalse(ExtensionShimBridge.isAllowedAuthURL(URL(string: "http://127.0.0.1:8080/auth")!, isTesting: false))
        XCTAssertFalse(ExtensionShimBridge.isAllowedAuthURL(URL(string: "http://localhost:3000/auth")!, isTesting: false))
        XCTAssertTrue(ExtensionShimBridge.isAllowedAuthURL(URL(string: "https://accounts.example.com/auth")!, isTesting: false))

        let prodAuthWithEvilRedirect = URL(string: "https://accounts.example.com/auth?redirect_uri=https%3A%2F%2Fevil.com%2Fsteal")!
        let prodPrefixes = ExtensionShimBridge.allowedCallbackPrefixes(
            for: prodAuthWithEvilRedirect,
            baseHost: "testid",
            uniqueIdentifier: "testid",
            isTesting: false
        )
        XCTAssertEqual(prodPrefixes, ["https://testid.chromiumapp.org/"])

        let httpsAuthWithLoopbackRedirect = URL(string: "https://accounts.example.com/auth?redirect_uri=http%3A%2F%2F127.0.0.1%3A9999%2Fcb")!
        let testingHTTPSPrefixes = ExtensionShimBridge.allowedCallbackPrefixes(
            for: httpsAuthWithLoopbackRedirect,
            baseHost: "testid",
            uniqueIdentifier: "testid",
            isTesting: true
        )
        XCTAssertEqual(testingHTTPSPrefixes, ["https://testid.chromiumapp.org/"])
        XCTAssertFalse(ExtensionShimBridge.isAllowedAuthNavigation(
            to: URL(string: "http://127.0.0.1:9999/internal")!,
            from: URL(string: "https://accounts.example.com/auth")!,
            isTesting: true
        ))

        XCTAssertFalse(ExtensionShimBridge.matchesCallbackPrefix(
            URL(string: "http://127.0.0.1:8080/cb-evil?tok=1")!,
            prefixes: ["http://127.0.0.1:8080/cb"]
        ))
        XCTAssertFalse(ExtensionShimBridge.matchesCallbackPrefix(
            URL(string: "https://testid.chromiumapp.org.evil.com/cb")!,
            prefixes: ["https://testid.chromiumapp.org/"]
        ))
        XCTAssertTrue(ExtensionShimBridge.matchesCallbackPrefix(
            URL(string: "http://127.0.0.1:8080/cb?code=1")!,
            prefixes: ["http://127.0.0.1:8080/cb"]
        ))

        // Real-path E2E redirect attacks via fixtureServer.
        fixtureServer.registerRoute("/oauth/evil-file") { _ in
            .init(statusCode: 302, statusText: "Found", headers: ["Location": "file:///etc/passwd"], body: Data())
        }
        fixtureServer.registerRoute("/oauth/evil-js") { _ in
            .init(statusCode: 302, statusText: "Found", headers: ["Location": "javascript:alert(1)"], body: Data())
        }
        fixtureServer.registerRoute("/oauth/evil-data") { _ in
            .init(statusCode: 302, statusText: "Found", headers: ["Location": "data:text/html,hi"], body: Data())
        }
        let evilCB = fixtureURL("/oauth/cb-evil?token=leaked").absoluteString
        fixtureServer.registerRoute("/oauth/prefix-bypass") { _ in
            .init(statusCode: 302, statusText: "Found", headers: ["Location": evilCB], body: Data())
        }
        fixtureServer.registerRoute("/oauth/cb-evil") { _ in
            .init(statusCode: 200, statusText: "OK", headers: ["Content-Type": "text/html"], body: Data("<html><body>cb-evil</body></html>".utf8))
        }
        fixtureServer.registerRoute("/oauth/arbitrary-redirect") { _ in
            .init(statusCode: 302, statusText: "Found", headers: ["Location": "https://evil.example/steal?token=1"], body: Data())
        }
        fixtureServer.registerRoute("/oauth/hang") { _ in
            .init(statusCode: 200, statusText: "OK", headers: ["Content-Type": "text/html"], body: Data("<html><body>waiting</body></html>".utf8))
        }

        let folder = try shims_writeExtension(in: scratch, name: "identity-sec", files: [
            "manifest.json": """
            {
              "manifest_version": 3,
              "name": "Identity Security",
              "version": "1.0",
              "permissions": ["identity"],
              "options_ui": { "page": "auth.html", "open_in_tab": true }
            }
            """,
            "auth.html": "<!doctype html><html><head><meta charset=\"utf-8\"></head><body>auth</body></html>",
        ])

        let record = try await installAndAllow(try dittoZip(folder), named: "Identity Security", in: browser)
        let context = try XCTUnwrap(manager.context(for: record.id))
        let authWV = try await shims_openOptionsAndWaitReady(context: context, in: browser)

        manager.shimBridge.authFlowTimeout = 0.4
        let res = try await shims_evalAsync("""
        const api = globalThis.chrome || globalThis.browser;
        async function mustReject(url) {
          try {
            const ret = await api.identity.launchWebAuthFlow({ url, interactive: false });
            return 'unexpected:' + ret;
          } catch (e) {
            return 'rejected:' + e.message;
          }
        }
        const fileRes = await mustReject(fileURL);
        const jsRes = await mustReject(jsURL);
        const dataRes = await mustReject(dataURL);
        const prefixBypassRes = await mustReject(prefixBypassURL);
        const arbitraryRes = await mustReject(arbitraryURL);
        const hangRes = await mustReject(hangURL);
        return { fileRes, jsRes, dataRes, prefixBypassRes, arbitraryRes, hangRes };
        """, in: authWV, arguments: [
            "fileURL": fixtureURL("/oauth/evil-file").absoluteString,
            "jsURL": fixtureURL("/oauth/evil-js").absoluteString,
            "dataURL": fixtureURL("/oauth/evil-data").absoluteString,
            "prefixBypassURL": fixtureURL("/oauth/prefix-bypass?redirect_uri=" + fixtureURL("/oauth/cb").absoluteString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!).absoluteString,
            "arbitraryURL": fixtureURL("/oauth/arbitrary-redirect?redirect_uri=https%3A%2F%2Fevil.example%2Fsteal").absoluteString,
            "hangURL": fixtureURL("/oauth/hang").absoluteString,
        ]) as? [String: Any]

        for key in ["fileRes", "jsRes", "dataRes", "prefixBypassRes", "arbitraryRes", "hangRes"] {
            let value = res?[key] as? String
            XCTAssertTrue(value?.hasPrefix("rejected:") == true, "Expected \(key) to reject cleanly, got: \(value ?? "nil")")
        }
        XCTAssertEqual(manager.shimBridge.activeAuthSessionCount, 0, "All auth sessions must be released after completion/timeout")

        // (SEC-W6) Only the main frame finishes the flow: a subframe that loads the callback address with a forged token
        // is ignored, a srcdoc / about:blank frame doesn't end the flow, and the main frame's own redirect wins.
        fixtureServer.registerRoute("/oauth/iframe-forge") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>IdP</title></head><body>
            <iframe srcdoc="<p>widget</p>"></iframe><iframe src="about:blank"></iframe><iframe id="ad"></iframe>
            <script>
              const cb = new URLSearchParams(location.search).get('redirect_uri');
              document.getElementById('ad').src = cb + '#access_token=FORGED';
              setTimeout(() => { location.href = cb + '#access_token=REAL'; }, 800);
            </script>
            </body></html>
            """)
        }
        manager.shimBridge.authFlowTimeout = 10
        let frameRes = try await shims_evalAsync("""
        const api = globalThis.chrome || globalThis.browser;
        const redirectURL = api.identity.getRedirectURL('cb');
        try {
          const ret = await api.identity.launchWebAuthFlow({
            url: forgeBase + '?redirect_uri=' + encodeURIComponent(redirectURL), interactive: false
          });
          return { redirectURL, ret };
        } catch (e) {
          return { redirectURL, err: e.message };
        }
        """, in: authWV, arguments: ["forgeBase": fixtureURL("/oauth/iframe-forge").absoluteString]) as? [String: Any]
        let forgeRedirect = try XCTUnwrap(frameRes?["redirectURL"] as? String)
        XCTAssertNil(frameRes?["err"], "A subframe must not end the flow: \(frameRes?["err"] ?? "")")
        XCTAssertEqual(frameRes?["ret"] as? String, forgeRedirect + "#access_token=REAL", "Only the main frame's callback counts")
        XCTAssertEqual(manager.shimBridge.activeAuthSessionCount, 0)

        // Verify mid-flow extension disable tears down active auth sessions cleanly.
        manager.shimBridge.authFlowTimeout = 30
        let hangURL = fixtureURL("/oauth/hang").absoluteString
        let pendingFlow = Task {
            try? await self.shims_evalAsync("""
            const api = globalThis.chrome || globalThis.browser;
            try {
              await api.identity.launchWebAuthFlow({ url: hangURL, interactive: false });
              return 'unexpected';
            } catch (e) {
              return 'rejected:' + e.message;
            }
            """, in: authWV, arguments: ["hangURL": hangURL]) as? String
        }
        let sessionStarted = await waitUntil(timeout: 5) {
            manager.shimBridge.activeAuthSessionCount == 1
        }
        XCTAssertTrue(sessionStarted)
        AereAppController.shared.workspace?.extensions.setEnabled(record.id, false)
        let flowOutcome = await pendingFlow.value
        XCTAssertTrue(flowOutcome?.hasPrefix("rejected:") == true, "Mid-flow teardown must reject: \(flowOutcome ?? "nil")")
        XCTAssertEqual(manager.shimBridge.activeAuthSessionCount, 0)
    }

    func testShimsNative_NativeMessagingHardeningMaliciousFramingAndNoZombies() async throws {
        let scratch = try makeScratchDirectory("shims-nm-hardening")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let browser = try self.browser
        let manager = try extensionManager
        let originalHostDirs = manager.nativeMessagingHostsDirectories
        let originalTimeout = manager.nativeMessagingBridge.oneShotTimeout
        defer {
            manager.nativeMessagingHostsDirectories = originalHostDirs
            manager.nativeMessagingBridge.oneShotTimeout = originalTimeout
        }

        let hostsDir = scratch.appendingPathComponent("NativeMessagingHosts", isDirectory: true)
        let outsideDir = scratch.appendingPathComponent("Outside", isDirectory: true)
        try FileManager.default.createDirectory(at: hostsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        manager.nativeMessagingHostsDirectories = [hostsDir]

        let devKey = CRXFixtureWriter.Key.newECDSA()
        let crxID = devKey.extensionID

        let validScript = try shims_writeNativeHostScript(in: scratch, name: "valid_echo.py")
        let nonExecScript = scratch.appendingPathComponent("non_exec.py")
        try "#!/usr/bin/env python3\n".write(to: nonExecScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: nonExecScript.path)

        // Helper to write a Python framing/behavior host script.
        func writeCustomHost(_ name: String, body: String) throws -> URL {
            let url = scratch.appendingPathComponent(name)
            try body.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            return url
        }

        func registerHostManifest(_ hostName: String, path: String, type: String = "stdio",
                                  allowedOrigins: String = "[\"chrome-extension://\(crxID)/\"]",
                                  declaredName: String? = nil, extraPadding: String = "") throws {
            let json = """
            {
              "name": "\(declaredName ?? hostName)",
              "description": "Test\(extraPadding)",
              "path": "\(path)",
              "type": "\(type)",
              "allowed_origins": \(allowedOrigins)
            }
            """
            try json.write(to: hostsDir.appendingPathComponent("\(hostName).json"), atomically: true, encoding: .utf8)
        }

        // 1) Hostile manifests.
        try registerHostManifest("com.aere.oversized", path: validScript.path,
                                 extraPadding: String(repeating: "A", count: 1_100_000))
        try registerHostManifest("com.aere.wildcard_only", path: validScript.path,
                                 allowedOrigins: "[\"*\"]")
        try registerHostManifest("com.aere.wildcard_mixed", path: validScript.path,
                                 allowedOrigins: "[\"*\", \"chrome-extension://\(crxID)/\"]")
        try registerHostManifest("com.aere.non_stdio", path: validScript.path, type: "tcp")
        try registerHostManifest("com.aere.non_exec", path: nonExecScript.path)
        try registerHostManifest("com.aere.dir_exec", path: outsideDir.path)
        try registerHostManifest("com.aere.name_mismatch", path: validScript.path, declaredName: "com.aere.other")

        let outsideManifest = outsideDir.appendingPathComponent("com.aere.symlink_escape.json")
        try """
        {
          "name": "com.aere.symlink_escape",
          "description": "Escaped",
          "path": "\(validScript.path)",
          "type": "stdio",
          "allowed_origins": ["chrome-extension://\(crxID)/"]
        }
        """.write(to: outsideManifest, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            at: hostsDir.appendingPathComponent("com.aere.symlink_escape.json"),
            withDestinationURL: outsideManifest
        )

        // 2) Malicious framing hosts.
        let zeroFrameHost = try writeCustomHost("zero_frame.py", body: """
        #!/usr/bin/env python3
        import struct, sys
        sys.stdout.buffer.write(struct.pack('<I', 0))
        sys.stdout.buffer.flush()
        """)
        let hugeFrameHost = try writeCustomHost("huge_frame.py", body: """
        #!/usr/bin/env python3
        import struct, sys
        sys.stdout.buffer.write(struct.pack('<I', 2 * 1024 * 1024))
        sys.stdout.buffer.flush()
        """)
        let truncatedFrameHost = try writeCustomHost("truncated_frame.py", body: """
        #!/usr/bin/env python3
        import struct, sys
        sys.stdout.buffer.write(struct.pack('<I', 100) + b'abcde')
        sys.stdout.buffer.flush()
        """)
        let badJSONHost = try writeCustomHost("bad_json.py", body: """
        #!/usr/bin/env python3
        import struct, sys
        body = b'{bad-json'
        sys.stdout.buffer.write(struct.pack('<I', len(body)) + body)
        sys.stdout.buffer.flush()
        """)
        let eofHost = try writeCustomHost("eof_host.py", body: """
        #!/usr/bin/env python3
        import sys
        sys.exit(0)
        """)

        try registerHostManifest("com.aere.zero_frame", path: zeroFrameHost.path)
        try registerHostManifest("com.aere.huge_frame", path: hugeFrameHost.path)
        try registerHostManifest("com.aere.truncated_frame", path: truncatedFrameHost.path)
        try registerHostManifest("com.aere.bad_json", path: badJSONHost.path)
        try registerHostManifest("com.aere.eof_host", path: eofHost.path)

        // 3) SIGTERM-ignoring hanging and streaming hosts.
        let hangPIDFile = scratch.appendingPathComponent("hang.pid")
        let termIgnoreHangHost = try writeCustomHost("term_ignore_hang.py", body: """
        #!/usr/bin/env python3
        import os, signal, time
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        with open(\(String(reflecting: hangPIDFile.path)), 'w') as f:
            f.write(str(os.getpid()))
        time.sleep(60)
        """)
        try registerHostManifest("com.aere.term_ignore_hang", path: termIgnoreHangHost.path)

        let termIgnoreStreamHost = try writeCustomHost("term_ignore_stream.py", body: """
        #!/usr/bin/env python3
        import json, os, signal, struct, sys, time
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        encoded = json.dumps({'pid': os.getpid()}).encode('utf-8')
        sys.stdout.buffer.write(struct.pack('<I', len(encoded)) + encoded)
        sys.stdout.buffer.flush()
        time.sleep(60)
        """)
        try registerHostManifest("com.aere.term_ignore_stream", path: termIgnoreStreamHost.path)

        // 4) Install declared nativeMessaging CRX extension.
        let nativeFolder = try shims_writeExtension(in: scratch, name: "nm-hardening", files: [
            "manifest.json": """
            {
              "manifest_version": 3,
              "name": "NM Hardening Client",
              "version": "1.0",
              "permissions": ["nativeMessaging"],
              "options_ui": { "page": "client.html", "open_in_tab": true }
            }
            """,
            "client.html": "<!doctype html><html><head><meta charset=\"utf-8\"></head><body>client</body></html>",
        ])
        let crxData = CRXFixtureWriter.make(zip: try Data(contentsOf: try dittoZip(nativeFolder)), signers: [devKey])
        let crxURL = scratch.appendingPathComponent("nm-hardening.crx")
        try crxData.write(to: crxURL)
        let record = try await installAndAllow(crxURL, named: "NM Hardening Client", in: browser)
        // (#932) The user's stored "Allow" for every host here; the consent card itself is tested in +RealPath.
        try grantNativeHostConsent(record.id, hosts: [
            "com.aere.bad_json", "com.aere.dir_exec", "com.aere.eof_host", "com.aere.huge_frame", "com.aere.name_mismatch",
            "com.aere.non_exec", "com.aere.non_stdio", "com.aere.oversized", "com.aere.symlink_escape",
            "com.aere.term_ignore_hang", "com.aere.term_ignore_stream", "com.aere.truncated_frame",
            "com.aere.wildcard_mixed", "com.aere.wildcard_only", "com.aere.zero_frame",
        ])
        let context = try XCTUnwrap(manager.context(for: record.id))
        let clientWV = try await shims_openOptionsAndWaitReady(context: context, in: browser)

        // Verify cross-privilege isolation: nativeMessaging-only extension cannot spoof com.aere.internal.shim.
        let spoofResult = try await shims_evalAsync("""
        const api = globalThis.browser || globalThis.chrome;
        const hosts = [
          'com.aere.oversized',
          'com.aere.wildcard_only',
          'com.aere.wildcard_mixed',
          'com.aere.non_stdio',
          'com.aere.non_exec',
          'com.aere.dir_exec',
          'com.aere.name_mismatch',
          'com.aere.symlink_escape',
          'com.aere.zero_frame',
          'com.aere.huge_frame',
          'com.aere.truncated_frame',
          'com.aere.bad_json',
          'com.aere.eof_host'
        ];
        const failures = {};
        for (const host of hosts) {
          try {
            await api.runtime.sendNativeMessage(host, { ping: 1 });
            failures[host] = false;
          } catch (_) {
            failures[host] = true;
          }
        }
        let shimSpoofBlocked = false;
        try {
          await api.runtime.sendNativeMessage('com.aere.internal.shim', {
            api: 'notifications', method: 'create', args: ['spoof', { title: 'x', message: 'y' }]
          });
        } catch (_) {
          shimSpoofBlocked = true;
        }
        const portTruncatedClosed = await new Promise((resolve) => {
          const port = globalThis.__keep = api.runtime.connectNative('com.aere.truncated_frame');
          const timer = setTimeout(() => resolve(false), 4000);
          port.onDisconnect.addListener(() => {
            clearTimeout(timer);
            resolve(true);
          });
        });
        return { failures, shimSpoofBlocked, portTruncatedClosed };
        """, in: clientWV) as? [String: Any]

        let failures = try XCTUnwrap(spoofResult?["failures"] as? [String: Bool])
        for (host, rejected) in failures {
            XCTAssertTrue(rejected, "Expected host \(host) to fail cleanly")
        }
        XCTAssertEqual(spoofResult?["shimSpoofBlocked"] as? Bool, true)
        XCTAssertEqual(spoofResult?["portTruncatedClosed"] as? Bool, true)

        // Test SIGTERM-ignoring one-shot timeout + SIGKILL reaping.
        manager.nativeMessagingBridge.oneShotTimeout = 0.3
        let hangTimedOut = try await shims_evalAsync("""
        const api = globalThis.browser || globalThis.chrome;
        try {
          await api.runtime.sendNativeMessage('com.aere.term_ignore_hang', { wait: true });
          return false;
        } catch (_) {
          return true;
        }
        """, in: clientWV) as? Bool
        XCTAssertEqual(hangTimedOut, true)
        let hangPIDString = try String(contentsOf: hangPIDFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let hangPID = try XCTUnwrap(Int32(hangPIDString))
        let hangReaped = await waitUntil(timeout: 5) { kill(hangPID, 0) != 0 }
        XCTAssertTrue(hangReaped, "SIGTERM-ignoring one-shot host must be killed via SIGKILL and reaped")
        XCTAssertEqual(manager.nativeMessagingBridge.activeProcessCount, 0)

        // Test SIGTERM-ignoring persistent connectNative host killed on port.disconnect().
        let streamPID = try await shims_evalAsync("""
        const api = globalThis.browser || globalThis.chrome;
        const port = api.runtime.connectNative('com.aere.term_ignore_stream');
        const pid = await new Promise((resolve, reject) => {
          const timer = setTimeout(() => reject(new Error('stream timeout')), 5000);
          port.onMessage.addListener((msg) => {
            clearTimeout(timer);
            resolve(msg.pid);
          });
        });
        port.disconnect();
        return pid;
        """, in: clientWV) as? Int32
        let persistentPID = try XCTUnwrap(streamPID)
        let persistentReaped = await waitUntil(timeout: 5) { kill(persistentPID, 0) != 0 }
        XCTAssertTrue(persistentReaped, "SIGTERM-ignoring persistent host must be killed via SIGKILL and reaped")
        XCTAssertEqual(manager.nativeMessagingBridge.activePortSessionCount, 0)

        // Test sidePanel-only extension (where manifest.json had "nativeMessaging" injected) CANNOT access a real native host.
        let sidePanelOnlyFolder = try shims_writeExtension(in: scratch, name: "sp-only", files: [
            "manifest.json": """
            {
              "manifest_version": 3,
              "name": "SidePanel Only",
              "version": "1.0",
              "permissions": ["sidePanel"],
              "side_panel": { "default_path": "panel.html" },
              "options_ui": { "page": "panel.html", "open_in_tab": true }
            }
            """,
            "panel.html": "<!doctype html><html><head><meta charset=\"utf-8\"></head><body>panel</body></html>",
        ])
        let spCRX = CRXFixtureWriter.make(zip: try Data(contentsOf: try dittoZip(sidePanelOnlyFolder)), signers: [devKey])
        let spCRXURL = scratch.appendingPathComponent("sp-only.crx")
        try spCRX.write(to: spCRXURL)
        try registerHostManifest("com.aere.sp_echo", path: validScript.path)

        let spRecord = try await installAndAllow(spCRXURL, named: "SidePanel Only", in: browser)
        let spContext = try XCTUnwrap(manager.context(for: spRecord.id))
        let spWV = try await shims_openOptionsAndWaitReady(context: spContext, in: browser)
        let spBlocked = try await shims_evalAsync("""
        const api = globalThis.browser || globalThis.chrome;
        try {
          await api.runtime.sendNativeMessage('com.aere.sp_echo', { hi: 1 });
          return false;
        } catch (_) {
          return true;
        }
        """, in: spWV) as? Bool
        XCTAssertEqual(spBlocked, true)
    }

    func testShimsNative_SidePanelOffscreenNotificationsAdversarialEdgeCases() async throws {
        let scratch = try makeScratchDirectory("shims-edge-cases")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let browser = try self.browser
        let manager = try extensionManager

        let folder = try shims_writeExtension(in: scratch, name: "edge-cases", files: [
            "manifest.json": """
            {
              "manifest_version": 3,
              "name": "Adversarial Edge Cases",
              "version": "1.0",
              "permissions": ["sidePanel", "offscreen", "notifications"],
              "side_panel": { "default_path": "panel.html" },
              "options_ui": { "page": "control.html", "open_in_tab": true }
            }
            """,
            "panel.html": "<!doctype html><html><head><meta charset=\"utf-8\"></head><body>panel</body></html>",
            "offscreen.html": "<!doctype html><html><head><meta charset=\"utf-8\"></head><body>offscreen</body></html>",
            "control.html": "<!doctype html><html><head><meta charset=\"utf-8\"></head><body>control</body></html>",
        ])

        let record = try await installAndAllow(try dittoZip(folder), named: "Adversarial Edge Cases", in: browser)
        let context = try XCTUnwrap(manager.context(for: record.id))
        let ctrlWV = try await shims_openOptionsAndWaitReady(context: context, in: browser)

        let res = try await shims_evalAsync("""
        const api = globalThis.chrome || globalThis.browser;
        async function mustReject(fn) {
          try { await fn(); return false; } catch (_) { return true; }
        }
        // Traversal in sidePanel.setOptions
        const spTraversal1 = await mustReject(() => api.sidePanel.setOptions({ path: '%2e%2e/secret.html' }));
        const spTraversal2 = await mustReject(() => api.sidePanel.setOptions({ path: '..%2fsecret.html' }));
        const spTraversal3 = await mustReject(() => api.sidePanel.setOptions({ path: '%252e%252e/secret.html' }));
        const spTraversal4 = await mustReject(() => api.sidePanel.setOptions({ path: 'sub\\\\secret.html' }));
        const spTraversal5 = await mustReject(() => api.sidePanel.setOptions({ path: '//evil.com/p.html' }));

        // Disabled sidePanel open rejects, then re-enable + open succeeds
        await api.sidePanel.setOptions({ enabled: false });
        const spDisabledOpen = await mustReject(() => api.sidePanel.open({}));
        await api.sidePanel.setOptions({ enabled: true });
        await api.sidePanel.open({});

        // Offscreen traversal, missing close, nonexistent load recovery, concurrent createDocument
        const offTraversal1 = await mustReject(() => api.offscreen.createDocument({
          url: '%2e%2e/secret.html', reasons: ['TESTING'], justification: 't'
        }));
        const offTraversal2 = await mustReject(() => api.offscreen.createDocument({
          url: 'webkit-extension://' + location.host + '/%2e%2e/secret.html', reasons: ['TESTING'], justification: 't'
        }));
        const offMissingClose = await mustReject(() => api.offscreen.closeDocument());
        const offMissingFileErr = await mustReject(() => api.offscreen.createDocument({
          url: 'does-not-exist-404.html', reasons: ['TESTING'], justification: 't'
        }));
        const hasAfterFail = await api.offscreen.hasDocument();

        const concurrent = await Promise.allSettled([
          api.offscreen.createDocument({ url: 'offscreen.html', reasons: ['TESTING'], justification: 'one' }),
          api.offscreen.createDocument({ url: 'offscreen.html', reasons: ['TESTING'], justification: 'two' })
        ]);
        const hasAfterConcurrent = await api.offscreen.hasDocument();
        await api.offscreen.closeDocument();

        // Notifications sanitization, length bounds, missing update/clear, and 200 active cap
        const dirtyTitle = 'Hello\\u0000\\u0007\\u202EWorld-' + 'T'.repeat(600);
        const dirtyMessage = 'Msg\\u0001\\u2066Body-' + 'M'.repeat(4000);
        await api.notifications.create('sanitized', {
          type: 'basic',
          title: dirtyTitle,
          message: dirtyMessage
        });
        const updateMissing = await api.notifications.update('no-such-id', { title: 'x' });
        const clearMissing = await api.notifications.clear('no-such-id');

        for (let i = 1; i < 200; i++) {
          await api.notifications.create('bulk-' + i, { type: 'basic', title: 't', message: 'm' });
        }
        const capRejected = await mustReject(() => api.notifications.create('bulk-201', {
          type: 'basic', title: 'over', message: 'cap'
        }));

        return {
          spTraversal1, spTraversal2, spTraversal3, spTraversal4, spTraversal5,
          spDisabledOpen,
          offTraversal1, offTraversal2, offMissingClose, offMissingFileErr, hasAfterFail,
          concurrentStatuses: concurrent.map((r) => r.status),
          hasAfterConcurrent,
          updateMissing, clearMissing, capRejected
        };
        """, in: ctrlWV) as? [String: Any]

        XCTAssertEqual(res?["spTraversal1"] as? Bool, true)
        XCTAssertEqual(res?["spTraversal2"] as? Bool, true)
        XCTAssertEqual(res?["spTraversal3"] as? Bool, true)
        XCTAssertEqual(res?["spTraversal4"] as? Bool, true)
        XCTAssertEqual(res?["spTraversal5"] as? Bool, true)
        XCTAssertEqual(res?["spDisabledOpen"] as? Bool, true)
        XCTAssertEqual(res?["offTraversal1"] as? Bool, true)
        XCTAssertEqual(res?["offTraversal2"] as? Bool, true)
        XCTAssertEqual(res?["offMissingClose"] as? Bool, true)
        XCTAssertEqual(res?["offMissingFileErr"] as? Bool, true)
        XCTAssertEqual(res?["hasAfterFail"] as? Bool, false)
        XCTAssertEqual(res?["concurrentStatuses"] as? [String], ["fulfilled", "rejected"])
        XCTAssertEqual(res?["hasAfterConcurrent"] as? Bool, true)
        XCTAssertEqual(res?["updateMissing"] as? Bool, false)
        XCTAssertEqual(res?["clearMissing"] as? Bool, false)
        XCTAssertEqual(res?["capRejected"] as? Bool, true)

        // Verify side panel is currently open, and notifications were sanitized & capped.
        let panelOpen = await waitUntil(timeout: 5) { browser.activeExtensionSidePanelID == record.id }
        XCTAssertTrue(panelOpen)

        let stored = manager.shimBridge.notifications(for: record.id)
        XCTAssertEqual(stored.count, ExtensionShimBridge.maxActiveNotificationsPerExtension)
        let sanitized = try XCTUnwrap(stored["sanitized"])
        XCTAssertEqual(sanitized.title.count, ExtensionShimBridge.maxNotificationTitleLength)
        XCTAssertEqual(sanitized.message.count, ExtensionShimBridge.maxNotificationMessageLength)
        XCTAssertFalse(sanitized.title.contains("\u{0000}"))
        XCTAssertFalse(sanitized.title.contains("\u{0007}"))
        XCTAssertFalse(sanitized.title.contains("\u{202E}"))
        XCTAssertFalse(sanitized.message.contains("\u{0001}"))
        XCTAssertFalse(sanitized.message.contains("\u{2066}"))

        // Unload/remove extension while side panel is open and 200 notifications are active.
        AereAppController.shared.workspace?.extensions.remove(record.id)
        let cleaned = await waitUntil(timeout: 5) {
            browser.activeExtensionSidePanelID == nil
                && manager.shimBridge.notifications(for: record.id).isEmpty
        }
        XCTAssertTrue(cleaned, "Removing extension must dismiss side panel and clear all active notifications")
        let sinkRemaining = manager.shimBridge.recordingNotificationSink?.current.filter { $0.extensionID == record.id } ?? []
        XCTAssertTrue(sinkRemaining.isEmpty)
    }
}

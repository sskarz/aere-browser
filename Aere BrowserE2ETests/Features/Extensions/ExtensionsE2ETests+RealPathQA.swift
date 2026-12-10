@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Fix round 2026-12-08, QA of the extensions audit fix) Adversarial tests for the native-host consent card, the
/// identity proof (`.aere-verified-crx-id`), the caller origins a host manifest is matched against, the stable
/// extension origin and the notification routing. Lessons #945–#947.
extension ExtensionsE2ETests {
    // MARK: - Helpers

    private func qa_writeFolder(in scratch: URL, name: String, files: [String: String]) throws -> URL {
        let folder = scratch.appendingPathComponent("\(name)-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (path, content) in files {
            let fileURL = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: fileURL, atomically: true, encoding: .utf8)
        }
        return folder
    }

    /// A host that appends a line to `log` every time it STARTS and echoes every message with `argv`.
    private func qa_writeLoggingHost(in folder: URL, name: String, log: URL) throws -> URL {
        let script = folder.appendingPathComponent("\(name).py", isDirectory: false)
        try """
        #!/usr/bin/env python3
        import json, os, struct, sys
        with open('\(log.path)', 'a') as f:
            f.write('started ' + ' '.join(sys.argv[1:]) + '\\n')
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
            with open('\(log.path)', 'a') as f:
                f.write('msg ' + json.dumps(msg) + '\\n')
            write_msg({'argv': sys.argv[1:], 'echo': msg})
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    private func qa_writeHostManifest(_ name: String, path: URL, origins: [String], in hostsDir: URL) throws {
        let object: [String: Any] = ["name": name, "description": "Aere QA host", "path": path.path, "type": "stdio",
                                     "allowed_origins": origins]
        try JSONSerialization.data(withJSONObject: object).write(to: hostsDir.appendingPathComponent("\(name).json"))
    }

    private func qa_openOptions(_ id: UUID, in browser: BrowserWindowController) async throws -> WKWebView {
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

    private func qa_eval(_ body: String, in web: WKWebView) async throws -> Any? {
        try await web.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: .page)
    }

    private func qa_cardText(in window: NSWindow) -> String {
        guard let card = driver.findView(identifier: "aere.extensionPermissionCard", in: window) else { return "" }
        var parts: [String] = []
        func walk(_ view: NSView) {
            if let field = view as? NSTextField { parts.append(field.stringValue) }
            view.subviews.forEach(walk)
        }
        walk(card)
        return parts.joined(separator: "\n")
    }

    private func qa_cardShown(in window: NSWindow) -> Bool {
        driver.findView(identifier: "aere.extensionPermissionCard", in: window) != nil
    }

    private func qa_send(_ host: String) -> String {
        """
        const api = globalThis.browser || globalThis.chrome;
        try {
          const reply = await api.runtime.sendNativeMessage('\(host)', { hello: 'qa' });
          return { ok: true, reply: reply };
        } catch (e) {
          return { ok: false, error: String(e && e.message || e) };
        }
        """
    }

    /// Installs a CRX-signed extension with the options page and `nativeMessaging`.
    private func qa_installSigned(_ name: String, key: CRXFixtureWriter.Key, scratch: URL,
                                  in browser: BrowserWindowController) async throws -> (ExtensionRecord, WKWebView) {
        let folder = try qa_writeFolder(in: scratch, name: name.replacingOccurrences(of: " ", with: "-"), files: [
            "manifest.json": """
            { "manifest_version": 3, "name": "\(name)", "version": "1.0", "permissions": ["nativeMessaging"],
              "options_ui": { "page": "options.html", "open_in_tab": true } }
            """,
            "options.html": "<!doctype html><html><head><meta charset=\"utf-8\"></head><body>\(name)</body></html>",
        ])
        let crx = scratch.appendingPathComponent("\(name.replacingOccurrences(of: " ", with: "-")).crx")
        try CRXFixtureWriter.make(zip: try Data(contentsOf: try dittoZip(folder)), signers: [key]).write(to: crx)
        let record = try await installAndAllow(crx, named: name, in: browser)
        let page = try await qa_openOptions(record.id, in: browser)
        return (record, page)
    }

    private struct QAHosts {
        let dir: URL
        let log: URL
        let script: URL
        var started: String { (try? String(contentsOf: log, encoding: .utf8)) ?? "" }
    }

    private func qa_hosts(scratch: URL, manager: ExtensionManager) throws -> QAHosts {
        let dir = scratch.appendingPathComponent("NativeMessagingHosts", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        manager.nativeMessagingHostsDirectories = [dir]
        let log = scratch.appendingPathComponent("host.log")
        return QAHosts(dir: dir, log: log, script: try qa_writeLoggingHost(in: scratch, name: "qa_host", log: log))
    }

    /// Waits for the card, then waits out its 0.5 s press guard.
    private func qa_awaitCard(in window: NSWindow) async -> Bool {
        let shown = await waitUntil(timeout: 6) { self.qa_cardShown(in: window) }
        try? await Task.sleep(for: .milliseconds(650))
        return shown
    }

    private func qa_expectCard(in window: NSWindow, _ message: String = "A card is shown") async {
        let shown = await qa_awaitCard(in: window)
        XCTAssertTrue(shown, message)
    }

    private func qa_expectOK(_ task: Task<Any?, Error>, _ expected: Bool, _ message: String = "") async throws {
        let value = try await task.value
        XCTAssertEqual((value as? [String: Any])?["ok"] as? Bool, expected, "\(message) \(String(describing: value))")
    }

    // MARK: - 1. The consent card

    /// Return never answers, a press inside the first 0.5 s is ignored, Esc (dismissing) refuses without
    /// remembering anything, and the question is asked again afterwards.
    func testRealPathQA_ConsentCardIgnoresEarlyPressesAndReturnAndDismissIsNotAnAnswer() async throws {
        let scratch = try makeScratchDirectory("qa-consent-keys")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let browser = try self.browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager
        let promptsBefore = manager.nativeConsentPromptCount
        let original = manager.nativeMessagingHostsDirectories
        defer { manager.nativeMessagingHostsDirectories = original }
        let hosts = try qa_hosts(scratch: scratch, manager: manager)
        let key = CRXFixtureWriter.Key.newECDSA()
        try qa_writeHostManifest("com.aere.qa_keys", path: hosts.script,
                                 origins: ["chrome-extension://\(key.extensionID)/"], in: hosts.dir)
        let (record, page) = try await qa_installSigned("QA Keys", key: key, scratch: scratch, in: browser)

        // Press at once: ignored (the card is still there, nothing started, nothing stored).
        let first = Task { @MainActor in try await self.qa_eval(self.qa_send("com.aere.qa_keys"), in: page) }
        let seen = await waitUntil(timeout: 6) { self.qa_cardShown(in: window) }
        XCTAssertTrue(seen)
        let shownAt = Date()
        _ = driver.pressElement(identifier: "aere.extensionPermissionAllow", in: window)
        if Date().timeIntervalSince(shownAt) < 0.4 {
            XCTAssertTrue(qa_cardShown(in: window), "A press in the card's first 0.5 s is ignored")
        }
        try await Task.sleep(for: .milliseconds(700))
        // Return is not Allow.
        driver.pressReturn(in: window)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(qa_cardShown(in: window), "Return doesn't answer the card")
        XCTAssertEqual(hosts.started, "", "Nothing started")
        XCTAssertEqual(manager.nativeMessagingBridge.activeProcessCount, 0)

        // Dismissing (Esc, or the card replaced) is "no answer": refused, nothing remembered.
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        try await Task.sleep(for: .milliseconds(300))
        if qa_cardShown(in: window) { browser.dismissOverlay() }
        let dismissedValue = try await first.value
        let dismissed = try XCTUnwrap(dismissedValue as? [String: Any])
        XCTAssertEqual(dismissed["ok"] as? Bool, false, "\(dismissed)")
        let stored = try XCTUnwrap(AereAppController.shared.workspace?.extensions.record(record.id))
        XCTAssertFalse(stored.grantedPermissions.contains("nativeMessaging:com.aere.qa_keys"))
        XCTAssertFalse(stored.deniedPermissions.contains("nativeMessaging:com.aere.qa_keys"), "Dismissing isn't Deny")
        XCTAssertEqual(hosts.started, "")

        // Asked again, and this time Allow works.
        let second = Task { @MainActor in try await self.qa_eval(self.qa_send("com.aere.qa_keys"), in: page) }
        let again = await qa_awaitCard(in: window)
        XCTAssertTrue(again, "A dismissed question is asked again")
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionPermissionAllow", in: window))
        let resultValue = try await second.value
        let result = try XCTUnwrap(resultValue as? [String: Any])
        XCTAssertEqual(result["ok"] as? Bool, true, "\(result)")
        XCTAssertEqual(manager.nativeConsentPromptCount - promptsBefore, 2)
    }

    /// Two extensions asking for the same host get separate cards and separate answers.
    func testRealPathQA_TwoExtensionsAskingForTheSameHostAreAskedSeparately() async throws {
        let scratch = try makeScratchDirectory("qa-consent-two-ext")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let browser = try self.browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager
        let promptsBefore = manager.nativeConsentPromptCount
        let original = manager.nativeMessagingHostsDirectories
        defer { manager.nativeMessagingHostsDirectories = original }
        let hosts = try qa_hosts(scratch: scratch, manager: manager)
        let keyA = CRXFixtureWriter.Key.newECDSA()
        let keyB = CRXFixtureWriter.Key.newECDSA()
        try qa_writeHostManifest("com.aere.qa_shared", path: hosts.script,
                                 origins: ["chrome-extension://\(keyA.extensionID)/", "chrome-extension://\(keyB.extensionID)/"],
                                 in: hosts.dir)
        let (recordA, pageA) = try await qa_installSigned("QA Same A", key: keyA, scratch: scratch, in: browser)
        let (recordB, pageB) = try await qa_installSigned("QA Same B", key: keyB, scratch: scratch, in: browser)

        let a = Task { @MainActor in try await self.qa_eval(self.qa_send("com.aere.qa_shared"), in: pageA) }
        await qa_expectCard(in: window)
        XCTAssertTrue(qa_cardText(in: window).contains("QA Same A"), qa_cardText(in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionPermissionAllow", in: window))
        try await qa_expectOK(a, true)

        let b = Task { @MainActor in try await self.qa_eval(self.qa_send("com.aere.qa_shared"), in: pageB) }
        await qa_expectCard(in: window, "B's question isn't answered by A's Allow")
        XCTAssertTrue(qa_cardText(in: window).contains("QA Same B"), qa_cardText(in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionPermissionDeny", in: window))
        try await qa_expectOK(b, false)

        let registry = try XCTUnwrap(AereAppController.shared.workspace?.extensions)
        XCTAssertTrue(try XCTUnwrap(registry.record(recordA.id)).grantedPermissions.contains("nativeMessaging:com.aere.qa_shared"))
        XCTAssertTrue(try XCTUnwrap(registry.record(recordB.id)).deniedPermissions.contains("nativeMessaging:com.aere.qa_shared"))
        XCTAssertFalse(try XCTUnwrap(registry.record(recordB.id)).grantedPermissions.contains("nativeMessaging:com.aere.qa_shared"))
        XCTAssertEqual(manager.nativeConsentPromptCount - promptsBefore, 2)
    }

    /// One extension asking for two hosts at once: both get a card, one after the other (a card must not replace the
    /// card still waiting for its answer, which would refuse the first host without the user having answered).
    func testRealPathQA_OneExtensionAskingForTwoHostsGetsTwoCardsInTurn() async throws {
        let scratch = try makeScratchDirectory("qa-consent-two-hosts")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let browser = try self.browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager
        let promptsBefore = manager.nativeConsentPromptCount
        let original = manager.nativeMessagingHostsDirectories
        defer { manager.nativeMessagingHostsDirectories = original }
        let hosts = try qa_hosts(scratch: scratch, manager: manager)
        let key = CRXFixtureWriter.Key.newECDSA()
        let origin = "chrome-extension://\(key.extensionID)/"
        try qa_writeHostManifest("com.aere.qa_one", path: hosts.script, origins: [origin], in: hosts.dir)
        try qa_writeHostManifest("com.aere.qa_two", path: hosts.script, origins: [origin], in: hosts.dir)
        let (_, page) = try await qa_installSigned("QA Two Hosts", key: key, scratch: scratch, in: browser)

        let one = Task { @MainActor in try await self.qa_eval(self.qa_send("com.aere.qa_one"), in: page) }
        let two = Task { @MainActor in try await self.qa_eval(self.qa_send("com.aere.qa_two"), in: page) }
        var answered: [String] = []
        for _ in 0..<2 {
            await qa_expectCard(in: window, "A card for each host")
            let text = qa_cardText(in: window)
            answered.append(text.contains("com.aere.qa_one") ? "one" : text.contains("com.aere.qa_two") ? "two" : "?")
            XCTAssertTrue(driver.pressElement(identifier: "aere.extensionPermissionAllow", in: window))
            try await Task.sleep(for: .milliseconds(150))
        }
        XCTAssertEqual(Set(answered), ["one", "two"], "Each host was asked about: \(answered)")
        try await qa_expectOK(one, true, "The first host wasn't refused")
        try await qa_expectOK(two, true)
        XCTAssertEqual(manager.nativeConsentPromptCount - promptsBefore, 2)
    }

    /// The extension is switched off, or removed, while its card is up: the Allow that follows must not start the
    /// program (the old check ran before the card).
    func testRealPathQA_ExtensionDisabledOrRemovedWhileCardIsUpNeverLaunches() async throws {
        let scratch = try makeScratchDirectory("qa-consent-gone")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let browser = try self.browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager
        let registry = try XCTUnwrap(AereAppController.shared.workspace?.extensions)
        let original = manager.nativeMessagingHostsDirectories
        defer { manager.nativeMessagingHostsDirectories = original }
        let hosts = try qa_hosts(scratch: scratch, manager: manager)
        let keyA = CRXFixtureWriter.Key.newECDSA()
        let keyB = CRXFixtureWriter.Key.newECDSA()
        try qa_writeHostManifest("com.aere.qa_gone", path: hosts.script,
                                 origins: ["chrome-extension://\(keyA.extensionID)/", "chrome-extension://\(keyB.extensionID)/"],
                                 in: hosts.dir)
        let (recordA, pageA) = try await qa_installSigned("QA Gone A", key: keyA, scratch: scratch, in: browser)
        let (recordB, pageB) = try await qa_installSigned("QA Gone B", key: keyB, scratch: scratch, in: browser)

        _ = Task { @MainActor in try? await self.qa_eval(self.qa_send("com.aere.qa_gone"), in: pageA) }
        await qa_expectCard(in: window)
        registry.setEnabled(recordA.id, false)
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionPermissionAllow", in: window))
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertEqual(hosts.started, "", "A disabled extension's Allow started the program")
        XCTAssertEqual(manager.nativeMessagingBridge.activeProcessCount, 0)
        XCTAssertFalse(qa_cardShown(in: window))

        _ = Task { @MainActor in try? await self.qa_eval(self.qa_send("com.aere.qa_gone"), in: pageB) }
        await qa_expectCard(in: window, "Another extension's question isn't stuck behind the first")
        registry.remove(recordB.id)
        try await Task.sleep(for: .milliseconds(300))
        if qa_cardShown(in: window) { _ = driver.pressElement(identifier: "aere.extensionPermissionAllow", in: window) }
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertEqual(hosts.started, "", "A removed extension's Allow started the program")
        XCTAssertEqual(manager.nativeMessagingBridge.activeProcessCount, 0)
        XCTAssertNil(registry.record(recordB.id))
    }

    /// The host manifest is replaced (another program) while the card shows the first one: Allow refuses.
    func testRealPathQA_HostManifestReplacedWhileCardIsUpIsRefused() async throws {
        let scratch = try makeScratchDirectory("qa-consent-swap")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let browser = try self.browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager
        let original = manager.nativeMessagingHostsDirectories
        defer { manager.nativeMessagingHostsDirectories = original }
        let hosts = try qa_hosts(scratch: scratch, manager: manager)
        let evilLog = scratch.appendingPathComponent("evil.log")
        let evil = try qa_writeLoggingHost(in: scratch, name: "evil_host", log: evilLog)
        let key = CRXFixtureWriter.Key.newECDSA()
        let origin = "chrome-extension://\(key.extensionID)/"
        try qa_writeHostManifest("com.aere.qa_swap", path: hosts.script, origins: [origin], in: hosts.dir)
        let (record, page) = try await qa_installSigned("QA Swap", key: key, scratch: scratch, in: browser)

        let task = Task { @MainActor in try await self.qa_eval(self.qa_send("com.aere.qa_swap"), in: page) }
        await qa_expectCard(in: window)
        XCTAssertTrue(qa_cardText(in: window).contains(hosts.script.path))
        try qa_writeHostManifest("com.aere.qa_swap", path: evil, origins: [origin], in: hosts.dir)
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionPermissionAllow", in: window))
        let resultValue = try await task.value
        let result = try XCTUnwrap(resultValue as? [String: Any])
        XCTAssertEqual(result["ok"] as? Bool, false, "The program the user approved isn't the one that would run: \(result)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: evilLog.path), "The replacement ran")
        XCTAssertEqual(hosts.started, "")
        XCTAssertEqual(manager.nativeMessagingBridge.activeProcessCount, 0)
        _ = record
    }

    // MARK: - 2. connectNative

    /// The port is closed by the extension before the user answers: nothing is started, no process is left.
    func testRealPathQA_PortClosedBeforeTheAnswerStartsNothing() async throws {
        let scratch = try makeScratchDirectory("qa-port-closed")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let browser = try self.browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager
        let original = manager.nativeMessagingHostsDirectories
        defer { manager.nativeMessagingHostsDirectories = original }
        let hosts = try qa_hosts(scratch: scratch, manager: manager)
        let key = CRXFixtureWriter.Key.newECDSA()
        try qa_writeHostManifest("com.aere.qa_port", path: hosts.script,
                                 origins: ["chrome-extension://\(key.extensionID)/"], in: hosts.dir)
        let (_, page) = try await qa_installSigned("QA Port Closed", key: key, scratch: scratch, in: browser)

        _ = try await qa_eval("""
        const api = globalThis.browser || globalThis.chrome;
        const port = api.runtime.connectNative('com.aere.qa_port');
        port.postMessage({ n: 1 });
        port.disconnect();
        return true;
        """, in: page)
        await qa_expectCard(in: window)
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionPermissionAllow", in: window))
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertEqual(hosts.started, "", "A host was started for a port nobody holds")
        XCTAssertEqual(manager.nativeMessagingBridge.activeProcessCount, 0)
    }

    /// 100 messages before the answer: only the first 64 are kept (bounded), in order, and messages sent after the
    /// answer follow them in order.
    func testRealPathQA_EarlyMessagesAreBoundedAndKeepTheirOrder() async throws {
        let scratch = try makeScratchDirectory("qa-port-early")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let browser = try self.browser
        let window = try mainWindow(of: browser)
        let manager = try extensionManager
        let original = manager.nativeMessagingHostsDirectories
        defer { manager.nativeMessagingHostsDirectories = original }
        let hosts = try qa_hosts(scratch: scratch, manager: manager)
        let key = CRXFixtureWriter.Key.newECDSA()
        try qa_writeHostManifest("com.aere.qa_early", path: hosts.script,
                                 origins: ["chrome-extension://\(key.extensionID)/"], in: hosts.dir)
        let (_, page) = try await qa_installSigned("QA Early", key: key, scratch: scratch, in: browser)

        _ = try await qa_eval("""
        const api = globalThis.browser || globalThis.chrome;
        globalThis.__qaGot = [];
        globalThis.__qaDisconnected = false;
        const port = api.runtime.connectNative('com.aere.qa_early');
        globalThis.__qaPort = port;
        port.onMessage.addListener((m) => globalThis.__qaGot.push(m.echo.n));
        port.onDisconnect.addListener(() => { globalThis.__qaDisconnected = true; });
        for (let i = 0; i < 100; i++) port.postMessage({ n: i });
        return true;
        """, in: page)
        await qa_expectCard(in: window)
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionPermissionAllow", in: window))
        let started = await waitUntil(timeout: 8) { !hosts.started.isEmpty }
        XCTAssertTrue(started, "The host started after Allow")
        _ = try await qa_eval("globalThis.__qaPort.postMessage({ n: 1000 }); return true;", in: page)
        var got: [Int] = []
        let done = await waitUntilAsync(timeout: 10) {
            let value = try? await self.qa_eval("return globalThis.__qaGot;", in: page)
            got = (value as? [Int]) ?? []
            return got.last == 1000
        }
        XCTAssertTrue(done, "The late message arrives: \(got.suffix(5))")
        XCTAssertEqual(got, Array(0..<64) + [1000], "Bounded to 64, in order, the late message last. Host saw: \(hosts.started.split(separator: "\n").prefix(8))")
        let disconnected = try await qa_eval("return globalThis.__qaDisconnected;", in: page) as? Bool
        XCTAssertEqual(disconnected, false)
    }

    // MARK: - 3. Identity

    /// A package can't carry its own proof: a planted marker is deleted at install (zip and folder), a failed CRX
    /// signature installs nothing, and a marker that isn't a regular 32-character id is no proof.
    func testRealPathQA_PlantedMarkersAreDeletedAndOddMarkersProveNothing() async throws {
        let scratch = try makeScratchDirectory("qa-marker")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let browser = try self.browser
        let manager = try extensionManager
        let victim = CRXFixtureWriter.Key.newECDSA()
        let marker = ExtensionPackage.verifiedIDMarker

        for kind in ["zip", "folder"] {
            let name = "QA Marker \(kind)"
            let folder = try qa_writeFolder(in: scratch, name: "marker-\(kind)", files: [
                "manifest.json": "{ \"manifest_version\": 3, \"name\": \"\(name)\", \"version\": \"1.0\", \"permissions\": [\"nativeMessaging\"] }",
                marker: victim.extensionID,
            ])
            let record = try await installAndAllow(kind == "zip" ? try dittoZip(folder) : folder, named: name, in: browser)
            let installed = manager.root.appendingPathComponent(record.directory, isDirectory: true)
            XCTAssertFalse(FileManager.default.fileExists(atPath: installed.appendingPathComponent(marker).path),
                           "The shipped marker is deleted (\(kind))")
            XCTAssertNil(manager.verifiedChromeExtensionID(of: record))
            XCTAssertNil(ExtensionPackage.verifiedID(in: installed))
        }

        // A CRX whose signature fails installs nothing.
        let tamperedFolder = try qa_writeFolder(in: scratch, name: "tampered", files: [
            "manifest.json": "{ \"manifest_version\": 3, \"name\": \"QA Tampered\", \"version\": \"1.0\" }",
        ])
        let key = CRXFixtureWriter.Key.newECDSA()
        let tampered = scratch.appendingPathComponent("tampered.crx")
        try CRXFixtureWriter.make(zip: try Data(contentsOf: try dittoZip(tamperedFolder)), signers: [key], tamper: true)
            .write(to: tampered)
        let before = AereAppController.shared.workspace?.extensions.records.count ?? 0
        try installExtension(tampered, in: browser)
        try await waitForExtensionsIdle()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(AereAppController.shared.workspace?.extensions.records.count, before, "A bad signature installs nothing")
        browser.dismissOverlay()

        // Odd marker files in a folder.
        func plant(_ body: (URL) throws -> Void) throws -> String? {
            let dir = scratch.appendingPathComponent("m-\(UUID().uuidString.prefix(6))", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try body(dir.appendingPathComponent(marker))
            return ExtensionPackage.verifiedID(in: dir)
        }
        let id = victim.extensionID
        XCTAssertEqual(try plant { try Data(id.utf8).write(to: $0) }, id, "A well-formed marker is read")
        XCTAssertNil(try plant { try Data((id + "\n").utf8).write(to: $0) }, "33 bytes")
        XCTAssertNil(try plant { try Data(String(id.dropLast() + "z").utf8).write(to: $0) }, "z is not an extension id letter")
        XCTAssertNil(try plant { try Data(id.uppercased().utf8).write(to: $0) }, "upper case")
        XCTAssertNil(try plant { try Data(count: 5_000_000).write(to: $0) }, "oversize")
        XCTAssertNil(try plant { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: false) }, "a directory")
        XCTAssertNil(try plant {
            let target = $0.deletingLastPathComponent().appendingPathComponent("elsewhere")
            try Data(id.utf8).write(to: target)
            try FileManager.default.createSymbolicLink(at: $0, withDestinationURL: target)
        }, "a symlink")
        XCTAssertNil(try plant { try FileManager.default.createSymbolicLink(atPath: $0.path, withDestinationPath: "/nonexistent/x") }, "dangling symlink")
    }

    /// An installed CRX keeps its proof only while the marker is still its own: swapped for another id, a link or
    /// a directory, `verifiedChromeExtensionID` is nil and the host isn't reachable.
    func testRealPathQA_InstalledMarkerSwappedAfterInstallProvesNothing() async throws {
        let scratch = try makeScratchDirectory("qa-marker-swap")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let browser = try self.browser
        let manager = try extensionManager
        let key = CRXFixtureWriter.Key.newECDSA()
        let (record, _) = try await qa_installSigned("QA Swap Marker", key: key, scratch: scratch, in: browser)
        XCTAssertEqual(manager.verifiedChromeExtensionID(of: record), key.extensionID)
        let folder = manager.root.appendingPathComponent(record.directory, isDirectory: true)
        let marker = folder.appendingPathComponent(ExtensionPackage.verifiedIDMarker)
        let other = CRXFixtureWriter.Key.newECDSA().extensionID
        try Data(other.utf8).write(to: marker)
        XCTAssertNil(manager.verifiedChromeExtensionID(of: record), "A marker for another id")
        try FileManager.default.removeItem(at: marker)
        XCTAssertNil(manager.verifiedChromeExtensionID(of: record), "No marker")
        // A Web Store record (sourceStore "cws") is proven by the store check, whatever the folder holds.
        var storeRecord = record
        storeRecord.sourceStore = "cws"
        XCTAssertEqual(manager.verifiedChromeExtensionID(of: storeRecord), key.extensionID)
        var gecko = record
        gecko.sourceStore = nil
        gecko.crxID = "not-an-id"
        XCTAssertNil(manager.verifiedChromeExtensionID(of: gecko))
    }

    /// The origin variants a host manifest can list: only the exact origin (case-insensitive scheme/host as Chrome
    /// compares them is not needed), no wildcards, `allowed_extensions` ignored, another record's origin is no match,
    /// and `argv[1]` is exactly the origin that matched.
    func testRealPathQA_HostManifestOriginVariants() throws {
        let scratch = try makeScratchDirectory("qa-origins")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let script = scratch.appendingPathComponent("h.py")
        try "#!/bin/sh\nexit 0\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let id = String(repeating: "a", count: 32)
        let recordID = UUID()
        let otherRecord = UUID()
        let origins = NativeMessagingHostBridge.callerOrigins(verifiedChromeID: id, baseHost: recordID.uuidString.lowercased(),
                                                              recordID: recordID)
        func resolve(allowed: [String], extensions: [String] = [], verified: String? = id) throws -> NativeMessagingHostManifest {
            var object: [String: Any] = ["name": "com.aere.o", "description": "d", "path": script.path, "type": "stdio",
                                         "allowed_origins": allowed]
            if !extensions.isEmpty { object["allowed_extensions"] = extensions }
            try JSONSerialization.data(withJSONObject: object).write(to: scratch.appendingPathComponent("com.aere.o.json"))
            return try NativeMessagingFraming.resolveHostManifest(
                named: "com.aere.o", in: [scratch],
                extensionOrigins: NativeMessagingHostBridge.callerOrigins(verifiedChromeID: verified,
                                                                          baseHost: recordID.uuidString.lowercased(), recordID: recordID))
        }
        XCTAssertEqual(try resolve(allowed: ["chrome-extension://\(id)/"]).callerOrigin, "chrome-extension://\(id)/")
        XCTAssertThrowsError(try resolve(allowed: ["chrome-extension://\(id)"]), "No trailing slash")
        XCTAssertThrowsError(try resolve(allowed: ["chrome-extension://*/"]), "Wildcards")
        XCTAssertThrowsError(try resolve(allowed: ["chrome-extension://\(id)/*"]))
        XCTAssertThrowsError(try resolve(allowed: [], extensions: [id]), "allowed_extensions is Firefox's key")
        XCTAssertThrowsError(try resolve(allowed: ["webkit-extension://\(otherRecord.uuidString.lowercased())/"]),
                             "Another record's origin")
        XCTAssertThrowsError(try resolve(allowed: ["chrome-extension://\(String(repeating: "b", count: 32))/"]))
        XCTAssertThrowsError(try resolve(allowed: ["chrome-extension://\(id)/"], verified: nil), "An unproven id")
        XCTAssertEqual(try resolve(allowed: ["webkit-extension://\(recordID.uuidString.lowercased())/"], verified: nil).callerOrigin,
                       "webkit-extension://\(recordID.uuidString.lowercased())/", "Aere's own origin works without a proof")
        XCTAssertEqual(origins.first, "chrome-extension://\(id)/")
        // The host gets exactly the matched origin as its only argument.
        let process = NativeMessagingHostBridge.makeProcess(for: try resolve(allowed: ["chrome-extension://\(id)/"]),
                                                            stdin: Pipe(), stdout: Pipe())
        XCTAssertEqual(process.arguments, ["chrome-extension://\(id)/"])
    }

    // MARK: - 4. Stable origin

    /// Every loaded extension has `webkit-extension://<its record id>/` and no two share one.
    func testRealPathQA_EveryLoadedExtensionHasItsOwnStableBaseURL() async throws {
        let scratch = try makeScratchDirectory("qa-baseurl")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let browser = try self.browser
        let manager = try extensionManager
        var seen = Set<String>()
        for name in ["QA Base 1", "QA Base 2", "QA Base 3"] {
            let folder = try qa_writeFolder(in: scratch, name: "base", files: [
                "manifest.json": "{ \"manifest_version\": 3, \"name\": \"\(name)\", \"version\": \"1.0\", \"permissions\": [\"storage\"] }",
            ])
            let record = try await installAndAllow(folder, named: name, in: browser)
            let context = try XCTUnwrap(try manager.context(for: record.id))
            XCTAssertEqual(context.baseURL, ExtensionManager.baseURL(for: record.id))
            XCTAssertEqual(context.baseURL.absoluteString, "webkit-extension://\(record.id.uuidString.lowercased())/")
            XCTAssertTrue(seen.insert(context.baseURL.absoluteString).inserted, "Two extensions share an origin")
            // Off and on keeps it.
            let registry = try XCTUnwrap(AereAppController.shared.workspace?.extensions)
            registry.setEnabled(record.id, false)
            _ = await waitUntil(timeout: 5) { (try? manager.context(for: record.id)) == nil }
            registry.setEnabled(record.id, true)
            let back = await waitUntil(timeout: 8) { (try? manager.context(for: record.id)) != nil }
            XCTAssertTrue(back)
            XCTAssertEqual(try manager.context(for: record.id)?.baseURL, ExtensionManager.baseURL(for: record.id))
        }
    }

    // MARK: - 5. Notification routing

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
}

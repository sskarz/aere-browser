@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Overnight round 2026-12-08, features / runtime stream) Probes for what the feature folders inject into every page
/// and what their managers build before anything asks for it. Numbers are printed as `PERF-FEATURES` lines (a Debug host,
/// ordered-back windows: compare builds, don't read them as shipped speeds); the assertions are guards on behaviour.
///
/// Method for the script cost: the "aere" script is parsed and run again inside the page's "aere" world 200 times with
/// `eval` (the same parse + run WebKit does at document start), timed around the whole loop (`performance.now()` is
/// coarse, so one run is never timed alone). The page-world notification shim and the extension-store script are
/// measured by size only (they cannot be re-run: they close over a one-shot handler / host check).
extension PerfAndDeadCodeE2ETests {
    private func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted.isEmpty ? 0 : sorted[sorted.count / 2]
    }

    /// Zero extensions: nothing is created per window or tab for them, and the per-tab event paths do no work.
    func testFeaturesZeroExtensionPathsDoNothing() async throws {
        let extensionManager = try XCTUnwrap(AereAppController.shared.contentServices?.extensions)
        let before = extensionManager.sentEvents.count
        let first = try await openTabAndWait(fixtureURL("/page-a?title=ZeroExtA"))
        let second = try await openTabAndWait(fixtureURL("/page-a?title=ZeroExtB"))
        try browser.selectTab(id: first.id)
        try browser.selectTab(id: second.id)
        XCTAssertEqual(extensionManager.sentEvents.count, before, "No extension is loaded: no event is sent for tabs or windows")
        let start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<2_000 { extensionManager.syncTabs(of: try browser) }
        let perCallUs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e3 / 2_000
        print(String(format: "PERF-FEATURES zero-extension syncTabs: usPerCall=%.3f", perCallUs))
        XCTAssertEqual(extensionManager.sentEvents.count, before)
    }

    /// The per-load language recognition (off the main actor, every page): a page declaring the user's own language is
    /// still checked with a 4,000 character sample. Printed per call, with and without the word filter's share.
    func testFeaturesRecogniseCostPerPage() throws {
        let sentence = "The quick brown fox jumps over the lazy dog while version 2 of the 3f9a2c1e build ships today. "
        var text = ""
        while text.count < PageTranslationManager.sampleChars { text += sentence }
        text = String(text.prefix(PageTranslationManager.sampleChars))
        let german = String(String(repeating: "Der schnelle braune Fuchs springt über den faulen Hund, während alles ruhig bleibt. ", count: 60).prefix(4_000))
        for (name, sample) in [("english-4k", text), ("german-4k", german)] {
            var perCall: [Double] = []
            for _ in 0..<7 {
                let start = DispatchTime.now().uptimeNanoseconds
                for _ in 0..<100 {
                    _ = TranslationLanguage.recognise(sample, minimumLetters: TranslationLanguage.minimumLettersToOverrideLang,
                                                      minimumConfidence: TranslationLanguage.minimumConfidenceToOverrideLang)
                }
                perCall.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6 / 100)
            }
            print(String(format: "PERF-FEATURES recognise %@: medianMsPerCall=%.3f", name, median(perCall)))
        }
        XCTAssertEqual(TranslationLanguage.recognise(german), "de")
        XCTAssertEqual(TranslationLanguage.recognise(text), "en")
    }

    /// What each new web view costs on the app side for the scripts of these folders: the notification shim with its baked
    /// permission and the extension store script, both built as strings per web view.
    func testFeaturesPerWebViewScriptBuildCost() throws {
        let bake = NotificationBake(origin: "https://example.com", permission: .granted)
        func perCallUs(_ body: () -> Void) -> Double {
            var runs: [Double] = []
            for _ in 0..<7 {
                let start = DispatchTime.now().uptimeNanoseconds
                for _ in 0..<500 { body() }
                runs.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e3 / 500)
            }
            return median(runs)
        }
        let ids: Set<String> = ["aeblfdkhhhdcdjpifhhbdiojplfjncoa", "mnjggcdmjocbbbhaepdhchncahnbgone"]
        // Same script as before the cut: placeholders gone, the literal in place, everything else the `nil` script's bytes.
        let baked = NotificationPageScript.source(bake: bake)
        let plain = NotificationPageScript.source(bake: nil)
        XCTAssertFalse(baked.contains("__BAKED__") || baked.contains("__HANDLER__"))
        XCTAssertTrue(baked.contains("aereNotifications") && plain.contains("const baked = null;"))
        let literalStart = try XCTUnwrap(baked.range(of: "const baked = "))
        let literalEnd = try XCTUnwrap(baked.range(of: ";", range: literalStart.upperBound..<baked.endIndex))
        XCTAssertEqual(baked.replacingCharacters(in: literalStart.upperBound..<literalEnd.lowerBound, with: "null"), plain)
        let shim = perCallUs { _ = NotificationPageScript.source(bake: bake) }
        let store = perCallUs { _ = ExtensionStorePageScript.script(fixtureHosts: [:], installedIDs: ids) }
        let aere = perCallUs { _ = AerePageScript.source.utf8.count }
        print(String(format: "PERF-FEATURES per-web-view-build: notificationShimUs=%.1f extensionStoreScriptUs=%.1f aereSourceUs=%.2f", shim, store, aere))
    }

    // MARK: (QA, 2026-12-08) Adversarial checks of the runtime stream's changes

    /// What the shim was before the cut: the template with `__BAKED__` replaced first, then `__HANDLER__` over the whole
    /// result. The template is rebuilt from the `nil` script (its one `const baked = null;`), which holds neither marker.
    private func fqaOldShim(literal: String, plain: String) -> String {
        let marker = "const baked = null;"
        let parts = plain.components(separatedBy: marker)
        XCTAssertEqual(parts.count, 2, "The shim has exactly one baked literal")
        return (parts[0] + "const baked = " + literal + ";" + parts[1])
            .replacingOccurrences(of: "__HANDLER__", with: NotificationPageScript.messageHandlerName)
    }

    private func fqaLiteral(_ bake: NotificationBake) -> String {
        let data = try! JSONSerialization.data(withJSONObject: ["o": bake.origin, "p": bake.permission.rawValue])
        return String(data: data, encoding: .utf8)!
    }

    /// The new join is byte-identical to the old double replace for every reachable literal; the only inputs where the
    /// two differ contain "__HANDLER__", which no baked origin can (origins are lower-cased ASCII, `PasswordPolicy.origin`).
    func testFeaturesQANotificationShimMatchesTheBaseAlgorithm() throws {
        let plain = NotificationPageScript.source(bake: nil)
        let marker = "const baked = null;"
        let split = plain.components(separatedBy: marker)
        XCTAssertEqual(split.count, 2)
        let big = "https://" + String(repeating: "a", count: 2_000_000) + ".example"
        let origins = ["", "*", "https://example.com", "http://127.0.0.1:8080", "http://[::1]:9",
                       "https://q\"uote.example", "https://back\\slash.example", "https://tab\tnl\n.example",
                       "https://sep\u{2028}\u{2029}.example", "https://emoji-\u{1F600}.example", "https://nul\u{0}.example",
                       "https://__BAKED__.example", "$1 $& \\1", big]
        var differing: [String] = []
        for origin in origins {
            for permission in [NotificationPermission.default, .granted, .denied] {
                let bake = NotificationBake(origin: origin, permission: permission)
                let new = NotificationPageScript.source(bake: bake)
                let old = fqaOldShim(literal: fqaLiteral(bake), plain: plain)
                if new != old { differing.append(String(origin.prefix(20))) }
                // Whatever the literal says, it round-trips through JSON and the rest of the script is untouched.
                XCTAssertTrue(new.hasPrefix(split[0] + "const baked = ") && new.hasSuffix(";" + split[1]))
                let middle = String(new.dropFirst((split[0] + "const baked = ").count).dropLast((";" + split[1]).count))
                let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(middle.utf8)) as? [String: String])
                XCTAssertEqual(decoded["o"], origin)
                XCTAssertEqual(decoded["p"], permission.rawValue)
                XCTAssertFalse(new.contains("__HANDLER__"), "No placeholder is left")
            }
        }
        XCTAssertEqual(differing, [], "Identical to the old algorithm for every literal without __HANDLER__")
        // The one input that differs: the old code rewrote a marker inside the literal, so the baked origin no longer
        // matched the page and the permission silently fell back to "default". The new code keeps the origin intact.
        let hostile = NotificationBake(origin: "https://__HANDLER__.example", permission: .granted)
        let new = NotificationPageScript.source(bake: hostile)
        let old = fqaOldShim(literal: fqaLiteral(hostile), plain: plain)
        XCTAssertNotEqual(new, old)
        XCTAssertTrue(new.contains("__HANDLER__.example"))
        XCTAssertTrue(old.contains("aereNotifications.example"))
        // Unreachable: the origin a bake carries is lower-cased.
        XCTAssertEqual(PasswordPolicy.origin(of: URL(string: "https://__HANDLER__.example/")), "https://__handler__.example")
        // nil and repeated calls give the same bytes (the cut template is shared, nothing is mutated).
        XCTAssertEqual(NotificationPageScript.source(bake: nil), plain)
        let a = NotificationPageScript.source(bake: NotificationBake(origin: "https://a.example", permission: .denied))
        _ = NotificationPageScript.source(bake: hostile)
        XCTAssertEqual(NotificationPageScript.source(bake: NotificationBake(origin: "https://a.example", permission: .denied)), a)
    }

    /// Real path: a page's very first inline `<head>` script reads the baked answer, across rapid permission flips,
    /// two origins and an incognito window.
    func testFeaturesQANotificationBakedPermissionReachesTheFirstScript() async throws {
        fixtureServer.registerRoute("/fqa/early") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Early</title><script>
            window.early = typeof Notification === 'function' ? Notification.permission : 'none';
            </script></head><body>early</body></html>
            """)
        }
        let browser = try browser
        let workspace = try self.workspace
        let profileID = browser.currentSpace.profileID
        let origin = try XCTUnwrap(PasswordPolicy.origin(of: fixtureServer.primaryBaseURL))
        let secondary = try XCTUnwrap(PasswordPolicy.origin(of: fixtureServer.secondaryBaseURL))
        func early(_ url: URL, in window: BrowserWindowController? = nil) async throws -> String? {
            let tab = (window ?? browser).openTab(url: url)
            let loaded = await waitForLoad(of: tab, title: "Early")
            XCTAssertTrue(loaded)
            return try await jsString("window.early", in: tab)
        }
        let first = try await early(fixtureURL("/fqa/early"))
        XCTAssertEqual(first, "default")
        for (index, decision) in [true, false, nil, true, false, true].enumerated() {
            workspace.setPermissionDecision(decision, for: .notifications, origin: origin, profileID: profileID)
            let expected = decision == nil ? "default" : (decision! ? "granted" : "denied")
            let value = try await early(fixtureURL("/fqa/early?n=\(index)"))
            XCTAssertEqual(value, expected, "Flip \(index): a fresh page starts with the current answer")
        }
        let other = try await early(fixtureURL("/fqa/early", secondary: true))
        XCTAssertEqual(other, "default", "The other origin keeps its own answer")
        workspace.setPermissionDecision(false, for: .notifications, origin: secondary, profileID: profileID)
        let denied = try await early(fixtureURL("/fqa/early?x=1", secondary: true))
        XCTAssertEqual(denied, "denied")
        // Incognito always starts denied, whatever the profile's answer.
        let incognito = AereAppController.shared.openIncognitoWindow()
        let privateValue = try await early(fixtureURL("/fqa/early?p=1"), in: incognito)
        XCTAssertEqual(privateValue, "denied")
        workspace.setPermissionDecision(nil, for: .notifications, origin: origin, profileID: profileID)
        workspace.setPermissionDecision(nil, for: .notifications, origin: secondary, profileID: profileID)
    }

    // MARK: Extensions

    private func fqaMakeExtension(name: String, key: String, scratch: URL) throws -> URL {
        // popup.js is replaced: it exposes `go(config)` (windows.create, outcome in `window.last`) and `goWithTab(config)`.
        let popup = """
        const api = globalThis.browser || globalThis.chrome;
        window.last = null;
        window.go = (config) => {
          window.last = null;
          Promise.resolve(api.windows.create(config)).then((w) => { window.last = 'ok:' + (w && w.incognito); },
                                                           (e) => { window.last = 'err:' + (e && e.message); });
        };
        window.goWithTab = (config) => api.tabs.query({ active: true, currentWindow: true }).then((tabs) => {
          config.tabId = tabs[0].id; window.go(config);
        });
        """
        return try writeTestExtension(in: scratch, name: name, key: key, extraFiles: ["popup.js": Data(popup.utf8)])
    }

    private func fqaSettle(_ manager: ExtensionManager) async {
        let idle = await waitUntil(timeout: 15) { manager.isIdle }
        XCTAssertTrue(idle, "Loads finish")
        try? await Task.sleep(nanoseconds: 150_000_000)
    }

    /// Rapid enable / disable / enable, a disable while a load is in flight, and removal mid-load leave exactly the state
    /// of the last switch: one context or none, never a second one, nothing left after removal.
    func testFeaturesQAExtensionRapidSwitchesLoadOnceAndRemovalTearsDown() async throws {
        let browser = try browser
        let workspace = try self.workspace
        let scratch = try makeScratchDirectory("fqa-ext")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let manager = try extensionManager
        let source = try fqaMakeExtension(name: "Rapid Probe", key: "fqarapid", scratch: scratch)
        let record = try await installAndAllow(source, named: "Rapid Probe", in: browser)
        let id = record.id
        let registry = try XCTUnwrap(workspace.extensions)
        await fqaSettle(manager)
        let loaded = await waitUntil(timeout: 10) { manager.context(for: id)?.isLoaded == true }
        XCTAssertTrue(loaded, "Installed: loaded in the normal window")
        let tab = try await openExtensionTarget(in: browser)
        let injected = await extensionMarker("fqarapid", in: tab, expectInjected: true)
        XCTAssertTrue(injected)
        let controller = try XCTUnwrap(manager.context(for: id)?.webExtensionController)

        // Rapid off / on.
        for _ in 0..<12 {
            registry.setEnabled(id, false)
            registry.setEnabled(id, true)
        }
        await fqaSettle(manager)
        XCTAssertEqual(manager.contexts.count, 1)
        XCTAssertEqual(controller.extensionContexts.count, 1, "Never a second context for one extension")
        XCTAssertTrue(manager.context(for: id)?.isLoaded == true)

        // Disable, enable, disable with the load still in flight: ends disabled, nothing loaded.
        registry.setEnabled(id, false)
        XCTAssertNil(manager.context(for: id), "Disabling unloads at once")
        XCTAssertEqual(controller.extensionContexts.count, 0)
        registry.setEnabled(id, true)
        registry.setEnabled(id, false)
        await fqaSettle(manager)
        XCTAssertNil(manager.context(for: id), "The in-flight load saw the extension switched off")
        XCTAssertEqual(controller.extensionContexts.count, 0)
        XCTAssertNil(manager.lastError)

        // On again, then removal while that load is in flight (the files go too).
        registry.setEnabled(id, true)
        registry.remove(id)
        await fqaSettle(manager)
        XCTAssertNil(manager.context(for: id))
        XCTAssertTrue(manager.privateContexts.isEmpty)
        XCTAssertEqual(controller.extensionContexts.count, 0, "A load that lost the race to the removal is dropped")
        XCTAssertFalse(FileManager.default.fileExists(atPath: manager.root.appendingPathComponent(record.directory).path))
        XCTAssertNil(workspace.extensions.record(id))
        XCTAssertNil(manager.lastError, "No error banner for an extension removed while it loaded (#1043)")
    }

    /// Private windows: loaded with private access only while enabled AND allowed, never twice, unloaded on every way out.
    func testFeaturesQAPrivateContextFollowsItsSwitches() async throws {
        let browser = try browser
        let workspace = try self.workspace
        let scratch = try makeScratchDirectory("fqa-priv")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let manager = try extensionManager
        let source = try fqaMakeExtension(name: "Private Switch", key: "fqapriv", scratch: scratch)
        let record = try await installAndAllow(source, named: "Private Switch", in: browser)
        let id = record.id
        let registry = try XCTUnwrap(workspace.extensions)
        await fqaSettle(manager)
        XCTAssertFalse(record.allowsPrivate)

        // Not allowed: an incognito window holds no context.
        let incognito = AereAppController.shared.openIncognitoWindow()
        _ = incognito.openTab(url: fixtureURL("/extension-target"))
        let privateController = try XCTUnwrap(manager.privateController)
        await fqaSettle(manager)
        XCTAssertTrue(manager.privateContexts.isEmpty)
        XCTAssertEqual(privateController.extensionContexts.count, 0)

        // Allowed, hammered on and off, ends allowed: exactly one private context with private access.
        for _ in 0..<10 {
            registry.setAllowsPrivate(id, true)
            registry.setAllowsPrivate(id, false)
        }
        registry.setAllowsPrivate(id, true)
        registry.setAllowsPrivate(id, true)
        await fqaSettle(manager)
        XCTAssertEqual(manager.privateContexts.count, 1)
        XCTAssertEqual(privateController.extensionContexts.count, 1, "Not double loaded")
        XCTAssertEqual(manager.privateContexts[id]?.hasAccessToPrivateData, true)
        XCTAssertEqual(manager.context(for: id)?.hasAccessToPrivateData, false, "The normal context stays without it")
        XCTAssertTrue(manager.isLoadedPrivately(id))

        // Allowed then off while loading: ends not loaded.
        registry.setAllowsPrivate(id, false)
        XCTAssertFalse(manager.isLoadedPrivately(id) && manager.privateContexts[id] != nil, "Unloaded at once")
        registry.setAllowsPrivate(id, true)
        registry.setAllowsPrivate(id, false)
        await fqaSettle(manager)
        XCTAssertTrue(manager.privateContexts.isEmpty)
        XCTAssertEqual(privateController.extensionContexts.count, 0)

        // Allowed but disabled: no private context (the normal one is gone too); enabling again loads both.
        registry.setAllowsPrivate(id, true)
        await fqaSettle(manager)
        XCTAssertEqual(manager.privateContexts.count, 1)
        registry.setEnabled(id, false)
        await fqaSettle(manager)
        XCTAssertNil(manager.context(for: id))
        XCTAssertTrue(manager.privateContexts.isEmpty, "Disabled extensions leave private windows too")
        registry.setEnabled(id, true)
        await fqaSettle(manager)
        XCTAssertNotNil(manager.context(for: id))
        XCTAssertEqual(manager.privateContexts.count, 1)
        XCTAssertEqual(privateController.extensionContexts.count, 1)

        // Removal clears both.
        registry.remove(id)
        await fqaSettle(manager)
        XCTAssertNil(manager.context(for: id))
        XCTAssertTrue(manager.privateContexts.isEmpty)
        XCTAssertEqual(privateController.extensionContexts.count, 0)
    }

    /// `windows.create` from a real extension popup: a normal window can't open a private one (the delegate refuses with
    /// its message), a private-window context can, and an extension of another profile opens its window in that profile.
    func testFeaturesQAExtensionWindowsCreateRefusalsAndProfileSwitch() async throws {
        let browser = try browser
        let workspace = try self.workspace
        let scratch = try makeScratchDirectory("fqa-win")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let manager = try extensionManager
        let app = AereAppController.shared
        let window = try mainWindow(of: browser)
        let source = try fqaMakeExtension(name: "Window Maker", key: "fqawin", scratch: scratch)
        let record = try await installAndAllow(source, named: "Window Maker", in: browser)
        await fqaSettle(manager)
        func incognitoCount() -> Int { app.browserControllers.filter(\.isIncognito).count }
        func outcome(in popupView: WKWebView) async throws -> String {
            let done = await waitUntilAsync(timeout: 8) {
                ((try? await self.evaluateJavaScript("String(window.last)", in: popupView)) as? String) != "null"
            }
            XCTAssertTrue(done, "windows.create answered")
            return (try await evaluateJavaScript("String(window.last)", in: popupView) as? String) ?? "nil"
        }
        // An incognito window with a tab exists first (its controller is what a private context loads into).
        let incognito = app.openIncognitoWindow()
        _ = incognito.openTab(url: fixtureURL("/extension-target"))
        _ = try await openExtensionTarget(in: browser)
        let popup = try await openExtensionPopup(record.id, in: window)
        let popupView = try XCTUnwrap(popup.popupWebView)
        let before = incognitoCount()

        // Normal window, private window asked for: refused whatever the record says (this context has no private access).
        for allowed in [false, true] {
            workspace.extensions.setAllowsPrivate(record.id, allowed)
            _ = try await evaluateJavaScript("window.go({incognito: true}); 0", in: popupView)
            let refused = try await outcome(in: popupView)
            print("PERF-FEATURES QA windows.create(incognito) allowsPrivate=\(allowed): \(refused)")
            XCTAssertTrue(refused.hasPrefix("err:"), "Refused: \(refused)")
            XCTAssertEqual(incognitoCount(), before, "No private window opened")
        }
        // A tab of this window can't be moved into a private one either.
        _ = try await evaluateJavaScript("window.goWithTab({incognito: true}); 0", in: popupView)
        let moved = try await outcome(in: popupView)
        XCTAssertTrue(moved.hasPrefix("err:"), "Refused: \(moved)")
        XCTAssertEqual(incognitoCount(), before)
        // A plain new window works (same profile: no switch).
        let windowsBefore = app.browserControllers.count
        _ = try await evaluateJavaScript("window.go({url: 'about:blank'}); 0", in: popupView)
        let plain = try await outcome(in: popupView)
        XCTAssertEqual(plain, "ok:false")
        XCTAssertEqual(app.browserControllers.count, windowsBefore + 1)
        browser.dismissOverlay()

        // Private window context: it can open another private window.
        await fqaSettle(manager)
        workspace.extensions.setAllowsPrivate(record.id, true)
        let privateLoaded = await waitUntil(timeout: 10) { manager.isLoadedPrivately(record.id) }
        XCTAssertTrue(privateLoaded)
        let privateWindow = try XCTUnwrap(incognito.window)
        let privateTab = try await openExtensionTarget(in: incognito)
        _ = privateTab
        let privatePopup = try await openExtensionPopup(record.id, in: privateWindow)
        let privateView = try XCTUnwrap(privatePopup.popupWebView)
        let privateBefore = incognitoCount()
        _ = try await evaluateJavaScript("window.go({incognito: true}); 0", in: privateView)
        let opened = try await outcome(in: privateView)
        XCTAssertEqual(opened, "ok:true")
        XCTAssertEqual(incognitoCount(), privateBefore + 1)
        incognito.dismissOverlay()

        // Another profile: its extension's new window opens on that profile's Space.
        let (work, office) = try makeWorkSpace(in: browser, profileName: "WinWork", spaceName: "WinOffice")
        let workSource = try fqaMakeExtension(name: "Work Maker", key: "fqawork", scratch: scratch)
        browser.switchToSpace(office.id)
        manager.sourceResponder = { workSource }
        manager.install(from: workSource, profileID: work.id, presenter: browser)
        await answerExtensionPermission(allow: true, in: window)
        await fqaSettle(manager)
        let workRecord = try extensionRecord(named: "Work Maker")
        XCTAssertEqual(workRecord.profileID, work.id)
        browser.dismissOverlay()
        _ = try await openExtensionTarget(in: browser)
        let workPopup = try await openExtensionPopup(workRecord.id, in: window)
        let workView = try XCTUnwrap(workPopup.popupWebView)
        let count = app.browserControllers.count
        _ = try await evaluateJavaScript("window.go({url: 'about:blank'}); 0", in: workView)
        let workOutcome = try await outcome(in: workView)
        XCTAssertEqual(workOutcome, "ok:false")
        XCTAssertEqual(app.browserControllers.count, count + 1)
        let created = try XCTUnwrap(app.browserControllers.last)
        XCTAssertEqual(created.currentSpace.profileID, work.id, "Opened on the extension's own profile")
        XCTAssertNil(manager.lastError)
        browser.dismissOverlay()
    }
}


/// (Overnight perf round 2026-12-08, features area, "size" stream QA.) The size stream merged near-duplicate views
/// (undo toasts, onboarding choice buttons, Summary/Ask height helper, Settings row labels, the AI notice placement) and
/// dropped unreferenced extension helpers. These tests pin "no visible change" against what the base commit (cf8d5e4)
/// did: expected values are re-derived here from the base code's own formulas, not read back from the new code.
///
/// Lessons: see docs/features/overnight-perf-features.md (#1040+).
extension PerfAndDeadCodeE2ETests {
    // MARK: Reference copies of the base code

    /// The base `TidyUndoNoticeView.draw`: the card painted with the notice's seed name.
    private final class BaseToastFace: NSView {
        let seedName: String
        init(frame: NSRect, seedName: String) {
            self.seedName = seedName
            super.init(frame: frame)
        }

        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }

        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            let dark = AereTheme.Swatch.isDark(effectiveAppearance)
            let off = AereTheme.compactShadowOffset
            let face = NSRect(x: 1, y: 1, width: bounds.width - off - 2, height: bounds.height - off - 2)
            ScribbleCardPainter.drawCard(ctx, rect: face, seed: AereTheme.seed(for: seedName), dark: dark,
                                         radius: AereTheme.compactCornerRadius, offset: off)
        }
    }

    private func featuresPixels(of view: NSView, dark: Bool) -> (bytes: Data, opaque: Int)? {
        view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let data = rep.bitmapData else { return nil }
        let count = rep.bytesPerRow * rep.pixelsHigh
        let bytes = Data(bytes: data, count: count)
        var opaque = 0
        var index = 3
        while index < count {
            if bytes[index] != 0 { opaque += 1 }
            index += 4
        }
        return (bytes, opaque)
    }

    /// A colour's sRGB components in Light and Dark (dynamic colours are new objects on every `nsColor` call).
    private func featuresResolved(_ color: NSColor?) -> [CGFloat] {
        var out: [CGFloat] = []
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
                if let c = color?.usingColorSpace(.sRGB) { out += [c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent] }
            }
        }
        return out
    }

    private final class UndoCounter: NSObject {
        var presses = 0
    }

    // MARK: Undo toasts

    /// Frame, ids, accessibility, label font, layout and pixels of both undo toasts equal what the base views produced.
    func testFeaturesQAUndoToastsMatchBase() throws {
        struct Spec {
            let make: () -> UndoToastView
            let identifier: String
            let label: String
            let undoIdentifier: String
            let seed: String
        }
        let specs = [
            Spec(make: { TidyUndoNoticeView() }, identifier: "aere.tidyUndoNotice", label: "Group Tabs",
                 undoIdentifier: "aere.tidyUndo", seed: "tidyUndoNotice"),
            Spec(make: { TidyTitlesUndoNoticeView() }, identifier: "aere.tidyTitlesUndoNotice", label: "Shorten Tab Titles",
                 undoIdentifier: "aere.tidyTitlesUndo", seed: "tidyTitlesUndoNotice"),
        ]
        let messages = ["", "Tidied 9 tabs into 3 folders", String(repeating: "Tidied a very long message ", count: 30), "Ünï 🪄 日本語"]
        let anchors = [NSRect(x: 100, y: 40, width: 900, height: 600), NSRect(x: 0, y: 0, width: 200, height: 120),
                       NSRect(x: 30, y: 10, width: 0, height: 0)]
        for spec in specs {
            for message in messages {
                for anchor in anchors {
                    let host = NSView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
                    let toast = spec.make()
                    toast.present(message, seconds: 30, in: host, anchor: anchor)
                    defer { toast.removeFromSuperview() }
                    // Base: the label is a 13 pt semibold ink body label; width = clamp(label + button + padding).
                    let reference = ScribbleLabels.body("", size: 13, swatch: .ink, weight: .semibold)
                    reference.stringValue = message
                    let off = AereTheme.compactShadowOffset
                    let width = min(max(260, anchor.width - 40), ceil(reference.fittingSize.width) + 64 + 56 + off)
                    let height: CGFloat = 46 + off
                    let expected = NSRect(x: (anchor.midX - width / 2).rounded(), y: (anchor.maxY - height - 16).rounded(),
                                          width: width, height: height)
                    XCTAssertEqual(toast.frame, expected, "\(spec.identifier) frame for '\(message.prefix(12))' in \(anchor)")
                    XCTAssertEqual(toast.autoresizingMask, [.minXMargin, .maxXMargin, .minYMargin])
                    XCTAssertTrue(toast.superview === host)
                    XCTAssertEqual(toast.message, message)
                    XCTAssertEqual(toast.accessibilityIdentifier(), spec.identifier)
                    XCTAssertEqual(toast.identifier?.rawValue, spec.identifier)
                    XCTAssertEqual(toast.accessibilityLabel(), spec.label)
                    XCTAssertEqual(toast.accessibilityRole(), .group)
                    XCTAssertTrue(toast.isAccessibilityElement())
                    XCTAssertEqual(toast.accessibilityValue() as? String, message)
                    XCTAssertTrue(toast.isFlipped)
                    XCTAssertFalse(toast.mouseDownCanMoveWindow)
                    XCTAssertTrue(toast.isFadeScheduled)

                    toast.layoutSubtreeIfNeeded()
                    let button = try XCTUnwrap(toast.subviews.compactMap { $0 as? ScribbleNSButton }.first)
                    let label = try XCTUnwrap(toast.subviews.compactMap { $0 as? NSTextField }.first)
                    XCTAssertEqual(button.accessibilityIdentifier(), spec.undoIdentifier)
                    XCTAssertEqual(button.title, "Undo")
                    XCTAssertEqual(button.frame, NSRect(x: toast.bounds.width - off - 64 - 12, y: (toast.bounds.height - off - 28) / 2,
                                                        width: 64, height: 28))
                    let labelHeight = label.fittingSize.height
                    XCTAssertEqual(label.frame, NSRect(x: 16, y: (toast.bounds.height - off - labelHeight) / 2,
                                                       width: max(0, button.frame.minX - 24), height: labelHeight))
                    XCTAssertEqual(label.font, AereTheme.nsBodyFont(size: 13, weight: .semibold))
                    XCTAssertEqual(featuresResolved(label.textColor), featuresResolved(AereTheme.Swatch.ink.nsColor))
                    XCTAssertEqual(label.lineBreakMode, .byTruncatingTail)
                    XCTAssertEqual(label.stringValue, message)
                }
            }
        }
        // Pixels: with the label and the button hidden, the toast is exactly the base card for its seed, in both looks.
        var seen: [String: Data] = [:]
        for spec in specs {
            for dark in [false, true] {
                let host = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
                let toast = spec.make()
                toast.present("Tidied 9 tabs into 3 folders", seconds: 30, in: host, anchor: NSRect(x: 0, y: 0, width: 800, height: 600))
                toast.subviews.forEach { $0.isHidden = true }
                let replica = BaseToastFace(frame: toast.frame, seedName: spec.seed)
                host.addSubview(replica)
                replica.frame = toast.frame
                let mine = try XCTUnwrap(featuresPixels(of: toast, dark: dark))
                let base = try XCTUnwrap(featuresPixels(of: replica, dark: dark))
                XCTAssertGreaterThan(mine.opaque, 200, "The card is drawn")
                XCTAssertEqual(mine.bytes, base.bytes, "\(spec.identifier) \(dark ? "Dark" : "Light") pixels equal the base card")
                seen["\(spec.seed)-\(dark)"] = mine.bytes
                toast.removeFromSuperview()
            }
        }
        XCTAssertNotEqual(seen["tidyUndoNotice-false"], seen["tidyUndoNotice-true"], "Light and Dark differ")
        XCTAssertNotEqual(seen["tidyUndoNotice-false"], seen["tidyTitlesUndoNotice-false"], "The two seeds draw differently")
    }

    /// The fade timer: cancelled when the notice is removed or replaced, never fires twice, Undo calls onUndo once per press
    /// and cancels the fade; a toast the timer removes is gone from its host (instant under the test host).
    func testFeaturesQAUndoToastTimersAndUndoPress() async throws {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let anchor = NSRect(x: 0, y: 0, width: 800, height: 600)
        for make in [{ TidyUndoNoticeView() as UndoToastView }, { TidyTitlesUndoNoticeView() as UndoToastView }] {
            // Removed: no timer left.
            let removed = make()
            removed.present("one", seconds: 30, in: host, anchor: anchor)
            XCTAssertTrue(removed.isFadeScheduled)
            removed.removeFromSuperview()
            XCTAssertFalse(removed.isFadeScheduled, "A removed notice has no timer")

            // Undo: once per press, fade cancelled, the notice stays until removed (as in the base).
            let used = make()
            let counter = UndoCounter()
            used.onUndo = { counter.presses += 1 }
            used.present("two", seconds: 30, in: host, anchor: anchor)
            let button = try XCTUnwrap(used.subviews.compactMap { $0 as? ScribbleNSButton }.first)
            button.performClick(nil)
            XCTAssertEqual(counter.presses, 1)
            XCTAssertFalse(used.isFadeScheduled)
            XCTAssertTrue(used.superview === host)
            button.performClick(nil)
            XCTAssertEqual(counter.presses, 2, "Each press is one call")
            used.removeFromSuperview()

            // Undo with no handler set does nothing and does not crash.
            let bare = make()
            bare.present("three", seconds: 30, in: host, anchor: anchor)
            try XCTUnwrap(bare.subviews.compactMap { $0 as? ScribbleNSButton }.first).performClick(nil)
            XCTAssertFalse(bare.isFadeScheduled)
            bare.removeFromSuperview()

            // The timer fires: the toast goes (instant under the test host), no second fire, no crash on a later remove.
            let timed = make()
            timed.present("four", seconds: 0.15, in: host, anchor: anchor)
            XCTAssertTrue(timed.isFadeScheduled)
            let gone = await waitUntil(timeout: 3) { timed.superview == nil }
            XCTAssertTrue(gone, "The fade removes the toast")
            timed.removeFromSuperview()

            // Rapid add / remove cycles leave no toast and no timers.
            var toasts: [UndoToastView] = []
            for index in 0..<50 {
                let toast = make()
                toast.present("n\(index)", seconds: 30, in: host, anchor: anchor)
                toasts.append(toast)
            }
            toasts.forEach { $0.removeFromSuperview() }
            XCTAssertTrue(toasts.allSatisfy { !$0.isFadeScheduled })
            XCTAssertTrue(host.subviews.isEmpty)
        }
    }

    /// Through the real controller: a second Tidy Tab Titles / Tidy Tabs run replaces the notice (one on screen, the
    /// first's fade cancelled), and the notice sits at the base's place inside the page card.
    func testFeaturesQAUndoNoticeReplacementThroughTheWindow() throws {
        let controller = try browser
        let root = controller.rootView
        let card = root.container.convert(root.container.cardRect, to: root)
        let host = root
        let first = TidyUndoNoticeView()
        first.present("first", seconds: 30, in: host, anchor: card)
        XCTAssertEqual(controller.tidyUndoNotice === first, true)
        controller.hideTidyNotices()
        XCTAssertNil(controller.tidyUndoNotice)
        XCTAssertFalse(first.isFadeScheduled, "hideTidyNotices cancels the timer")
        let titles = TidyTitlesUndoNoticeView()
        titles.present("t", seconds: 30, in: host, anchor: card)
        XCTAssertTrue(controller.tidyTitlesUndoNotice === titles)
        XCTAssertNil(controller.tidyUndoNotice, "A titles notice is not a Group Tabs notice")
        controller.hideTidyTitlesNotices()
        XCTAssertNil(controller.tidyTitlesUndoNotice)
        XCTAssertFalse(titles.isFadeScheduled)
    }

    // MARK: AI notice placement

    /// `presentAINotice`: placed as the base's two copies did (centred, clamped 220…340, 16 pt above the anchor's bottom);
    /// a failure with no notice (cancelled) shows the fallback text as a page notice and adds no `aere.aiNotice`.
    func testFeaturesQAAINoticePlacementAndFallback() throws {
        let controller = try browser
        let root = controller.rootView
        let anchors = [root.container.convert(root.container.cardRect, to: root), NSRect(x: 10, y: 20, width: 150, height: 300),
                       NSRect(x: 0, y: 0, width: 2000, height: 900)]
        for anchor in anchors {
            for failure in [AIFailure.unavailable(.turnedOff), .tooLong, .busy(retryAfter: nil)] {
                let before = Set(root.subviews.map { ObjectIdentifier($0) })
                controller.presentAINotice(for: failure, fallback: "never shown", anchor: anchor)
                let added = root.subviews.filter { !before.contains(ObjectIdentifier($0)) }
                XCTAssertEqual(added.count, 1)
                let notice = try XCTUnwrap(added.first as? AINoticeView)
                let width = min(340, max(220, anchor.width - 40))
                let reference = try XCTUnwrap(AINoticeView(failure: failure))
                reference.showsCloseButton = true
                let height = reference.height(forWidth: width)
                XCTAssertEqual(notice.frame, NSRect(x: anchor.midX - width / 2, y: anchor.maxY - height - 16, width: width, height: height))
                XCTAssertEqual(notice.autoresizingMask, [.minXMargin, .maxXMargin, .minYMargin])
                XCTAssertEqual(notice.accessibilityIdentifier(), "aere.aiNotice")
                XCTAssertEqual(notice.accessibilityValue() as? String, AIService.code(failure))
                notice.removeFromSuperview()
            }
        }
        // No notice for the failure: the fallback is shown as a problem page notice, nothing is added.
        let count = root.subviews.count
        controller.presentAINotice(for: .cancelled, fallback: "Group Tabs isn't available right now.", anchor: anchors[0])
        XCTAssertEqual(root.subviews.count, count)
        XCTAssertEqual(root.pageNotice.message, "Group Tabs isn't available right now.")
    }

    /// The two real commands with AI off: both reach the shared placement with their own fallback texts' notices
    /// (`aere.aiNotice`, reason code), the notice is inside the window, one per run, and no undo notice appears.
    func testFeaturesQATidyCommandsRefuseWithTheSharedNotice() throws {
        AereSettings.shared.setAIEnabled(false)
        defer { AereSettings.shared.setAIEnabled(true) }
        let controller = try browser
        let window = try mainWindow(of: controller)
        let root = controller.rootView
        let card = root.container.convert(root.container.cardRect, to: root)
        controller.tidyTitles()
        let titlesNotice = try XCTUnwrap(driver.findView(identifier: "aere.aiNotice", in: window))
        XCTAssertEqual(titlesNotice.accessibilityValue() as? String, "unavailable.turnedOff")
        let width = min(340, max(220, card.width - 40))
        XCTAssertEqual(titlesNotice.frame.width, width)
        XCTAssertEqual(titlesNotice.frame.midX, card.midX, accuracy: 0.5)
        XCTAssertEqual(titlesNotice.frame.maxY, card.maxY - 16, accuracy: 0.5)
        XCTAssertNil(controller.tidyTitlesUndoNotice)
        titlesNotice.removeFromSuperview()
        controller.tidyToday()
        let tabsNotice = try XCTUnwrap(driver.findView(identifier: "aere.aiNotice", in: window))
        XCTAssertEqual(tabsNotice.accessibilityValue() as? String, "unavailable.turnedOff")
        XCTAssertEqual(tabsNotice.frame.width, width)
        XCTAssertEqual(tabsNotice.frame.midX, card.midX, accuracy: 0.5)
        XCTAssertEqual(tabsNotice.frame.maxY, card.maxY - 16, accuracy: 0.5)
        XCTAssertNil(controller.tidyUndoNotice)
        tabsNotice.removeFromSuperview()
    }

    /// (2026-12-17, owner: the toast "doesn't go away, it is just stuck here forever") "The model is still downloading"
    /// had no way to go but running Group Tabs again. A notice shown as a toast now has a ×, goes by itself, never stacks,
    /// and when the model gets ready (while it shows or long after) the page says Group Tabs works now. A refusal reads the model again,
    /// so a stale "still downloading" can't outlive the download.
    func testAINoticeToastGoesAwayAndSaysWhenTheModelIsReady() async throws {
        enableAI(features: [.tidyTabs: true])
        let savedSeconds = AINoticeView.toastSeconds
        defer {
            AINoticeView.toastSeconds = savedSeconds
            fakeAI.availability = .available
        }
        let controller = try browser
        let window = try mainWindow(of: controller)
        let root = controller.rootView
        let card = root.container.convert(root.container.cardRect, to: root)
        // The refusal reads the model now, before the watcher's event arrives.
        fakeAI.availability = .unavailable(.modelNotReady)
        XCTAssertEqual(ai.refusal(for: .tidyTabs, isIncognito: false), .unavailable(.modelNotReady))
        // The × closes it.
        controller.tidyToday()
        let first = try XCTUnwrap(controller.aiNoticeView)
        XCTAssertEqual(first.accessibilityValue() as? String, "unavailable.modelNotReady")
        XCTAssertNotNil(first.closeButton)
        XCTAssertTrue(first.isDismissScheduled)
        XCTAssertTrue(driver.pressElement(identifier: "aere.aiNotice.close", in: window))
        XCTAssertNil(controller.aiNoticeView)
        XCTAssertFalse(first.isDismissScheduled, "A closed notice leaves no timer behind")
        // It goes by itself.
        AINoticeView.toastSeconds = 0.2
        controller.tidyToday()
        XCTAssertNotNil(controller.aiNoticeView)
        let wentByItself = await waitUntilAsync { controller.aiNoticeView == nil }
        XCTAssertTrue(wentByItself)
        // A second notice replaces the first: never two on the page, and the first leaves no timer.
        AINoticeView.toastSeconds = 60
        controller.presentAINotice(for: .unavailable(.modelNotReady), fallback: "x", anchor: card)
        let replaced = try XCTUnwrap(controller.aiNoticeView)
        controller.presentAINotice(for: .unavailable(.modelNotReady), fallback: "x", anchor: card)
        XCTAssertEqual(root.subviews.filter { $0 is AINoticeView }.count, 1)
        XCTAssertNil(replaced.superview)
        XCTAssertFalse(replaced.isDismissScheduled)
        controller.aiNoticeView?.dismiss()
        // The model gets ready long after the notice has gone: the page still says Group Tabs works now, once.
        controller.tidyToday()
        XCTAssertTrue(controller.isWatchingForModelReady)
        controller.aiNoticeView?.dismiss()
        fakeAI.availability = .available
        let saidReady = await waitUntilAsync { root.pageNotice.message == "Apple Intelligence is ready. Group Tabs works now." }
        XCTAssertTrue(saidReady)
        XCTAssertFalse(controller.isWatchingForModelReady)
        // While the notice is up: it goes too.
        fakeAI.availability = .unavailable(.modelNotReady)
        root.pageNotice.show("other", kind: .info)
        controller.tidyToday()
        XCTAssertNotNil(controller.aiNoticeView)
        fakeAI.availability = .available
        let wentWhenReady = await waitUntilAsync { controller.aiNoticeView == nil }
        XCTAssertTrue(wentWhenReady)
        XCTAssertEqual(root.pageNotice.message, "Apple Intelligence is ready. Group Tabs works now.")
        // Group Tabs switched off before the model got ready: no "works now".
        fakeAI.availability = .unavailable(.modelNotReady)
        root.pageNotice.show("other", kind: .info)
        controller.tidyToday()
        AereSettings.shared.setAIFeature(.tidyTabs, false)
        defer { AereSettings.shared.setAIFeature(.tidyTabs, true) }
        fakeAI.availability = .available
        let settled = await waitUntilAsync { self.ai.status == .available }
        XCTAssertTrue(settled)
        XCTAssertEqual(root.pageNotice.message, "other")
        controller.stopWatchingForModelReady()
        AereSettings.shared.setAIFeature(.tidyTabs, true)
        XCTAssertNil(ai.refusal(for: .tidyTabs, isIncognito: false))
    }

    // MARK: Onboarding choice buttons

    /// Swatch buttons and browser tiles: same ids, labels, sizes, tooltips, accessibility value, key loop, key handling and
    /// drawing states as the base (the shared superclass changed nothing visible).
    func testFeaturesQAOnboardingChoiceButtons() throws {
        let counter = UndoCounter()
        let target = ChoiceTarget(counter)
        var swatchPixels: [String: Data] = [:]
        for theme in SpaceTheme.allCases {
            let swatch = OnboardingSwatchButton(theme: theme, target: target, action: #selector(ChoiceTarget.pressed(_:)))
            XCTAssertEqual(swatch.frame.size, NSSize(width: 36, height: 36))
            XCTAssertEqual(swatch.accessibilityIdentifier(), "aere.onboarding.spaceColor.\(theme.rawValue)")
            XCTAssertEqual(swatch.accessibilityLabel(), theme.displayName)
            XCTAssertEqual(swatch.toolTip, theme.displayName)
            XCTAssertEqual(swatch.title, "")
            XCTAssertFalse(swatch.isBordered)
            XCTAssertEqual(swatch.focusRingType, .none)
            XCTAssertTrue(swatch.isFlipped)
            XCTAssertTrue(swatch.canBecomeKeyView)
            XCTAssertTrue(swatch.acceptsFirstResponder)
            XCTAssertEqual(swatch.accessibilityValue() as? String ?? "", "")
            swatch.isChosen = true
            XCTAssertEqual(swatch.accessibilityValue() as? String, "selected")
            let chosen = try XCTUnwrap(featuresPixels(of: swatch, dark: false))
            swatch.isChosen = false
            XCTAssertEqual(swatch.accessibilityValue() as? String ?? "", "")
            let plain = try XCTUnwrap(featuresPixels(of: swatch, dark: false))
            XCTAssertNotEqual(chosen.bytes, plain.bytes, "\(theme.rawValue): the chosen swatch is circled")
            XCTAssertGreaterThan(plain.opaque, 20)
            let dark = try XCTUnwrap(featuresPixels(of: swatch, dark: true))
            XCTAssertNotEqual(dark.bytes, plain.bytes, "\(theme.rawValue): Dark differs")
            swatchPixels[theme.rawValue] = plain.bytes
            before(target)
            swatch.performClick(nil)
            XCTAssertEqual(counter.presses, target.expected)
        }
        XCTAssertEqual(Set(swatchPixels.values).count, swatchPixels.count, "Every swatch draws its own blob")

        for kind in BrowserKind.allCases {
            let browser = DetectedBrowser(kind: kind, dataURL: URL(fileURLWithPath: "/tmp/aere-qa-none"), appURL: nil, profiles: [])
            let tile = OnboardingBrowserTile(browser: browser, icon: nil, target: target, action: #selector(ChoiceTarget.pressed(_:)))
            XCTAssertEqual(tile.frame.size, NSSize(width: 104, height: 96))
            XCTAssertEqual(tile.accessibilityIdentifier(), "aere.onboarding.browser.\(kind.rawValue)")
            XCTAssertEqual(tile.accessibilityLabel(), kind.displayName)
            XCTAssertNil(tile.toolTip, "Tiles never had a tooltip")
            XCTAssertEqual(tile.iconSource, .fallback)
            XCTAssertTrue(tile.isFlipped)
            XCTAssertTrue(tile.canBecomeKeyView)
            tile.isChosen = true
            XCTAssertEqual(tile.accessibilityValue() as? String, "selected")
            let chosen = try XCTUnwrap(featuresPixels(of: tile, dark: true))
            tile.isChosen = false
            let plain = try XCTUnwrap(featuresPixels(of: tile, dark: true))
            XCTAssertNotEqual(chosen.bytes, plain.bytes)
            XCTAssertGreaterThan(plain.opaque, 50)
            // Keys: Space (49) and Return (36) press, others and Esc do not, and a held modifier does not matter.
            for (code, presses) in [(UInt16(49), true), (UInt16(36), true), (UInt16(0), false), (UInt16(53), false)] {
                let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                           windowNumber: 0, context: nil, characters: " ", charactersIgnoringModifiers: " ",
                                                           isARepeat: false, keyCode: code))
                let now = counter.presses
                tile.keyDown(with: event)
                XCTAssertEqual(counter.presses - now, presses ? 1 : 0, "key \(code) on \(kind.rawValue)")
            }
        }
        // Rapid toggling leaves the last value.
        let rapid = OnboardingSwatchButton(theme: SpaceTheme.allCases[0], target: nil, action: nil)
        for index in 0..<200 { rapid.isChosen = index % 2 == 0 }
        XCTAssertEqual(rapid.accessibilityValue() as? String ?? "", "")
        rapid.performClick(nil)  // no target: harmless
    }

    private final class ChoiceTarget: NSObject {
        let counter: UndoCounter
        var expected = 0
        init(_ counter: UndoCounter) { self.counter = counter }
        @objc func pressed(_ sender: NSButton) { counter.presses += 1 }
    }

    private func before(_ target: ChoiceTarget) { target.expected = target.counter.presses + 1 }

    // MARK: Settings row labels

    /// The 11 toggle-row labels: text, 13 pt medium ink body font, wrapping (PR 232), laid out inside the pane in both
    /// Light and Dark; the "Search with" label has the same weight.
    func testFeaturesQASettingsRowLabels() throws {
        let pane = AereSettingsPaneView(frame: NSRect(x: 0, y: 0, width: 560, height: 1400), group: .all)
        pane.layoutSubtreeIfNeeded()
        func fields(in view: NSView) -> [NSTextField] {
            view.subviews.flatMap { ($0 as? NSTextField).map { [$0] } ?? [] } + view.subviews.flatMap(fields(in:))
        }
        let all = fields(in: pane)
        let expected = ["Position", "Show New Sketchbook button in the sidebar", "Check for updates automatically",
                        "Block ads and trackers in every Space", "Always reduce motion", "Ask where to save each download",
                        "Use extra ad and tracker lists", "Allow websites to ask to send notifications",
                        "Offer to save and fill addresses", "Keep a playing video in a floating window when you switch tabs",
                        "Smoother scrolling on 120 Hz displays"]
        for text in expected {
            let matches = all.filter { $0.stringValue == text }
            XCTAssertEqual(matches.count, 1, "'\(text)' appears once")
            guard let label = matches.first else { continue }
            XCTAssertEqual(label.font, AereTheme.nsBodyFont(size: 13, weight: .medium), text)
            XCTAssertEqual(featuresResolved(label.textColor), featuresResolved(AereTheme.Swatch.ink.nsColor), text)
            // (PR 232) Settings row labels wrap rather than cut off.
            XCTAssertEqual(label.lineBreakMode, .byWordWrapping, text)
            XCTAssertFalse(label.isEditable)
            XCTAssertGreaterThan(label.frame.height, 8, text)
            XCTAssertTrue(pane.bounds.insetBy(dx: -1, dy: -1).contains(label.frame), "\(text) is inside the pane: \(label.frame)")
        }
        let search = try XCTUnwrap(all.first { $0.stringValue == "Search with" })
        XCTAssertEqual(search.font, AereTheme.nsBodyFont(size: 13, weight: .medium), "(PR 232) every row label has the same weight")
        // Every Settings tab's pane builds the labels it shows, with the same look.
        for group in AereSettingsPaneView.Group.allCases where group != .all {
            let tabPane = AereSettingsPaneView(frame: NSRect(x: 0, y: 0, width: 560, height: 900), group: group)
            tabPane.layoutSubtreeIfNeeded()
            for label in fields(in: tabPane) where expected.contains(label.stringValue) {
                XCTAssertEqual(label.font, AereTheme.nsBodyFont(size: 13, weight: .medium))
            }
        }
    }

    // MARK: Summary / Ask heights

    /// `fittedHeight(of:width:)` is the base's `ceil(fittingSize.height)` at `preferredMaxLayoutWidth`, for long, empty,
    /// huge and degenerate text and widths; Ask card heights respect `heightLimit` and keep the layout inside the card.
    func testFeaturesQACardHeights() throws {
        func base(_ label: NSTextField, _ width: CGFloat) -> CGFloat {
            label.preferredMaxLayoutWidth = width
            return ceil(label.fittingSize.height)
        }
        let texts = ["", "x", String(repeating: "word ", count: 400), String(repeating: "W", count: 5000), "日本語のテキスト\n二行目\n\n四行目",
                     String(repeating: "a long unbroken-lineSentence, ", count: 20_000)]
        for text in texts {
            for width in [CGFloat(0), 1, 40, 200, 352, 10_000] {
                let label = ScribbleLabels.body(text, size: 13, swatch: .ink)
                label.lineBreakMode = .byWordWrapping
                label.maximumNumberOfLines = 0
                let mine = fittedHeight(of: label, width: width)
                let expected = base(label, width)
                XCTAssertEqual(mine, expected, "len \(text.count) width \(width)")
                XCTAssertTrue(mine.isFinite && mine >= 0)
                XCTAssertEqual(label.preferredMaxLayoutWidth, width)
            }
        }
        // Ask card: a long answer in a short slot is cut so the stack fits; no limit leaves the full height.
        let card = AskCardView(frame: NSRect(x: 0, y: 0, width: 380, height: 10))
        var model = AskCardView.Model()
        model.question = "How many raised beds are on the allotment and who looks after them?"
        model.phase = .answered
        model.answer = String(repeating: "There are forty raised beds. ", count: 60)
        model.quotes = ["It has forty raised beds", "A second quote that is quite a bit longer than the chip will ever show in full, honestly."]
        card.apply(model)
        let full = card.height(forWidth: 380)
        XCTAssertGreaterThan(full, 300)
        card.heightLimit = 240
        let limited = card.height(forWidth: 380)
        XCTAssertLessThanOrEqual(limited, 240)
        XCTAssertGreaterThan(limited, 100)
        card.frame = NSRect(x: 0, y: 0, width: 380, height: limited)
        card.layoutSubtreeIfNeeded()
        for view in card.subviews where !view.isHidden && !(view is ScribbleNSButton && view.frame == .zero) {
            XCTAssertLessThanOrEqual(view.frame.maxY, limited + 0.5, "\(view.accessibilityIdentifier()) stays inside the limited card")
        }
        card.heightLimit = .greatestFiniteMagnitude
        XCTAssertEqual(card.height(forWidth: 380), full, "Lifting the limit restores the full height")
        // Empty / degenerate: no answer text, and a width smaller than the padding.
        var empty = AskCardView.Model()
        empty.phase = .working
        card.apply(empty)
        XCTAssertGreaterThan(card.height(forWidth: 380), 40)
        for width in [CGFloat(0), 10, 60] {
            let h = card.height(forWidth: width)
            XCTAssertTrue(h.isFinite && h > 0, "width \(width) → \(h)")
        }
        // Huge answer: finite and fast enough.
        model.answer = String(repeating: "lorem ipsum dolor sit amet ", count: 4000)
        card.apply(model)
        let started = Date()
        card.heightLimit = 400
        let huge = card.height(forWidth: 380)
        XCTAssertLessThanOrEqual(huge, 400)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)

        // Summary card: preferredSize grows with bullets and stays finite for empty / hostile text.
        let summary = SummaryCard()
        let empty0 = summary.preferredSize(maxWidth: 600)
        XCTAssertTrue(empty0.height.isFinite && empty0.height > 40)
        var smodel = SummaryCard.Model()
        smodel.phase = .done
        smodel.bullets = (0..<5).map { "Bullet \($0): " + String(repeating: "text ", count: 80) }
        summary.apply(smodel)
        let tall = summary.preferredSize(maxWidth: 600)
        XCTAssertGreaterThan(tall.height, empty0.height)
        summary.setFrameSize(tall)
        summary.layoutSubtreeIfNeeded()
        smodel.bullets = []
        summary.apply(smodel)
        XCTAssertLessThan(summary.preferredSize(maxWidth: 600).height, tall.height)
    }

    // MARK: Extensions side panel paths

    /// All three side-panel call sites go through `ExtensionManifestNormalizer.sanitizedRelativePath`: the manifest parse
    /// (`ExtensionPackage.parsedManifest`, a real file on disk) drops hostile `side_panel.default_path` / `sidebar_action.default_panel`
    /// values and keeps good ones; the sanitizer itself refuses traversal, absolute, scheme, backslash, NUL and encoded forms.
    func testFeaturesQASidePanelPathSanitizing() throws {
        let hostile = ["", "   ", "//evil.com/p.html", "../secret.html", "a/../../secret.html", "%2e%2e/secret.html", "..%2fsecret.html",
                       "%252e%252e/secret.html", "%25252e%25252e/secret.html", "sub\\secret.html", "http://evil.com/p.html",
                       "webkit-extension://abc/x.html", "file:///etc/passwd", "a/b/../../../c", "ok.html?x=../y", "\0panel.html",
                       "/../secret.html", "%00", "a%2f..%2f..%2fb", "%"]
        for path in hostile {
            let result = ExtensionManifestNormalizer.sanitizedRelativePath(path)
            // "?x=../y" keeps the traversal only in the query: the unsafe check looks at the path part, so that one is allowed.
            if path == "ok.html?x=../y" { XCTAssertEqual(result, path); continue }
            XCTAssertNil(result, "'\(path.debugDescription)' must be refused, got \(String(describing: result))")
        }
        XCTAssertNil(ExtensionManifestNormalizer.sanitizedRelativePath(nil))
        let good = ["panel.html": "panel.html", "/panel.html": "panel.html", "  sub/dir/panel.html  ": "sub/dir/panel.html",
                    "ünï/页.html": "ünï/页.html", "a%20b.html": "a%20b.html", "panel.html#hash": "panel.html#hash"]
        for (input, output) in good {
            XCTAssertEqual(ExtensionManifestNormalizer.sanitizedRelativePath(input), output, input)
        }

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("aere-features-qa-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        func parse(_ manifestBody: String) throws -> ExtensionPackage.ManifestMetadata {
            let url = directory.appendingPathComponent("manifest.json")
            try Data(manifestBody.utf8).write(to: url)
            return try ExtensionPackage.parsedManifest(at: url)
        }
        func manifest(side: String) -> String {
            "{\"manifest_version\":3,\"name\":\"QA\",\"version\":\"1.0\",\"side_panel\":{\"default_path\":\(side)}}"
        }
        XCTAssertEqual(try parse(manifest(side: "\"panel.html\"")).sidePanelPath, "panel.html")
        XCTAssertEqual(try parse(manifest(side: "\" /panel.html \"")).sidePanelPath, "panel.html")
        for bad in ["\"../x.html\"", "\"%2e%2e/x.html\"", "\"//evil.com/x\"", "\"http://evil.com/x\"", "\"a\\\\\\\\b.html\"", "\"   \"", "7", "null",
                    "[\"x\"]"] {
            XCTAssertNil(try parse(manifest(side: bad)).sidePanelPath, "default_path \(bad)")
        }
        let firefox = "{\"manifest_version\":2,\"name\":\"FF\",\"version\":\"1\",\"sidebar_action\":{\"default_panel\":\"../escape.html\"}}"
        XCTAssertNil(try parse(firefox).sidePanelPath)
        let firefoxGood = "{\"manifest_version\":2,\"name\":\"FF\",\"version\":\"1\",\"sidebar_action\":{\"default_panel\":\"bar.html\"}}"
        XCTAssertEqual(try parse(firefoxGood).sidePanelPath, "bar.html")
        // side_panel wins over sidebar_action when both exist, and a hostile side_panel does not fall through to sidebar_action.
        let both = "{\"manifest_version\":3,\"name\":\"B\",\"version\":\"1\",\"side_panel\":{\"default_path\":\"../x\"},\"sidebar_action\":{\"default_panel\":\"ok.html\"}}"
        XCTAssertNil(try parse(both).sidePanelPath)
    }
}

@testable import Aere_Browser
import Foundation
import JavaScriptCore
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

    /// A check requested for profile B while profile A's check is running must run B's own check and return B's own
    /// result; concurrent requests for the same profile coalesce, and `checkAll` reuses an in-flight profile check.
    func testUpdaterChecksDifferentProfilesSeparatelyAndCoalescesSameProfile() async {
        var checkingTransitions: [Bool] = []
        var beginCount = 0
        var endCount = 0
        let coordinator = ExtensionUpdater.ProfileCheckCoordinator(
            onCheckingChanged: { checkingTransitions.append($0) },
            onBeginOperation: { beginCount += 1 },
            onEndOperation: { endCount += 1 }
        )

        let profileA = UUID()
        let profileB = UUID()
        var runsA = 0
        var runsB = 0
        var releaseA: CheckedContinuation<Void, Never>?
        var aStarted: CheckedContinuation<Void, Never>?
        let waitForAStart = Task { @MainActor in
            await withCheckedContinuation { aStarted = $0 }
        }

        let taskA1 = Task { @MainActor in
            await coordinator.check(profileID: profileA) {
                runsA += 1
                aStarted?.resume()
                aStarted = nil
                await withCheckedContinuation { releaseA = $0 }
                return .init(result: .init(checkedCount: 1, updatedCount: 0, failedCount: 1), firstError: "A failed")
            }
        }
        await waitForAStart.value
        XCTAssertTrue(coordinator.isChecking)

        // Same profile coalesces onto taskA1.
        let taskA2 = Task { @MainActor in
            await coordinator.check(profileID: profileA) {
                runsA += 1
                return .init(result: .init(checkedCount: 9, updatedCount: 9, failedCount: 0), firstError: nil)
            }
        }

        // `checkAll` reuses profile A's in-flight check and still runs profile B.
        let taskAll = Task { @MainActor in
            await coordinator.checkAll(profileIDs: [profileA, profileB]) { pid in
                if pid == profileA {
                    runsA += 1
                    return .init(result: .init(checkedCount: 9, updatedCount: 9, failedCount: 0), firstError: nil)
                }
                runsB += 1
                return .init(result: .init(checkedCount: 2, updatedCount: 1, failedCount: 0), firstError: nil)
            }
        }

        // Profile B requested while profile A is still suspended runs immediately and returns B's own result.
        let outcomeB = await coordinator.check(profileID: profileB) {
            runsB += 1
            return .init(result: .init(checkedCount: 2, updatedCount: 1, failedCount: 0), firstError: nil)
        }
        XCTAssertEqual(outcomeB, .init(result: .init(checkedCount: 2, updatedCount: 1, failedCount: 0), firstError: nil))
        XCTAssertEqual(runsB, 1, "Profile B ran its own check once even while profile A was in flight")
        XCTAssertTrue(coordinator.isChecking, "Still checking until profile A finishes")

        releaseA?.resume()
        releaseA = nil
        let (outcomeA1, outcomeA2, outcomeAll) = await (taskA1.value, taskA2.value, taskAll.value)
        XCTAssertEqual(runsA, 1, "Profile A's check ran once across concurrent same-profile and checkAll callers")
        XCTAssertEqual(runsB, 2, "After A finished, checkAll ran B because B's earlier check had already completed")
        XCTAssertEqual(outcomeA1, .init(result: .init(checkedCount: 1, updatedCount: 0, failedCount: 1), firstError: "A failed"))
        XCTAssertEqual(outcomeA2, outcomeA1)
        XCTAssertEqual(outcomeAll, .init(result: .init(checkedCount: 3, updatedCount: 1, failedCount: 1), firstError: "A failed"))
        XCTAssertFalse(coordinator.isChecking)
        XCTAssertEqual(beginCount, endCount)
        XCTAssertEqual(beginCount, 4)
        XCTAssertEqual(checkingTransitions.first, true)
        XCTAssertEqual(checkingTransitions.last, false)
    }

    /// `checkAll` must decrement `activeAllCheckCount`, record its combined outcome, and clear `isChecking` before
    /// firing its final `onEndOperation` callback (which posts `didChangeNotification` to refresh the Extensions card).
    func testCheckAllRecordsOutcomeAndClearsCheckingBeforeFinalEndOperation() async {
        struct Snapshot: Equatable {
            var isChecking: Bool
            var inFlightOperations: Int
            var recordedOutcome: ExtensionUpdater.ProfileCheckOutcome?
        }

        var beginCount = 0
        var endCount = 0
        var recorded: ExtensionUpdater.ProfileCheckOutcome?
        var endSnapshots: [Snapshot] = []
        var coordinator: ExtensionUpdater.ProfileCheckCoordinator!
        coordinator = ExtensionUpdater.ProfileCheckCoordinator(
            onBeginOperation: { beginCount += 1 },
            onEndOperation: {
                endCount += 1
                endSnapshots.append(Snapshot(
                    isChecking: coordinator.isChecking,
                    inFlightOperations: beginCount - endCount,
                    recordedOutcome: recorded
                ))
            }
        )

        let profileA = UUID()
        let profileB = UUID()
        let total = await coordinator.checkAll(profileIDs: [profileA, profileB], run: { pid in
            if pid == profileA {
                return .init(result: .init(checkedCount: 1, updatedCount: 1, failedCount: 0), firstError: nil)
            }
            return .init(result: .init(checkedCount: 2, updatedCount: 0, failedCount: 1), firstError: "B failed")
        }, onFinish: { outcome in
            recorded = outcome
        })

        let expected = ExtensionUpdater.ProfileCheckOutcome(
            result: .init(checkedCount: 3, updatedCount: 1, failedCount: 1),
            firstError: "B failed"
        )
        XCTAssertEqual(total, expected)
        XCTAssertEqual(beginCount, 3)
        XCTAssertEqual(endCount, 3)
        XCTAssertEqual(endSnapshots.last, Snapshot(isChecking: false, inFlightOperations: 0, recordedOutcome: expected),
                       "Final end notification must see isChecking == false, idle ops, and the combined outcome")

        // Empty profile list still emits a balanced begin/finish/end sequence so an open card never hangs.
        recorded = nil
        endSnapshots.removeAll()
        let emptyTotal = await coordinator.checkAll(profileIDs: [], run: { _ in
            XCTFail("No profiles to run")
            return .init()
        }, onFinish: { outcome in
            recorded = outcome
        })
        XCTAssertEqual(emptyTotal, .init())
        XCTAssertEqual(endSnapshots, [Snapshot(isChecking: false, inFlightOperations: 0, recordedOutcome: .init())])
    }

    /// A cancelled store install has no error of its own and must report `idle`, never a stale error from another install.
    func testStoreInstallStateDoesNotLeakErrorsOntoCancelledInstalls() {
        let installed = ExtensionManager.storeInstallState(installed: true, error: "Stale error")
        XCTAssertEqual(installed.state, "installed")
        XCTAssertNil(installed.message)

        let cancelled = ExtensionManager.storeInstallState(installed: false, error: nil)
        XCTAssertEqual(cancelled.state, "idle")
        XCTAssertNil(cancelled.message)

        let failed = ExtensionManager.storeInstallState(installed: false, error: "Download failed")
        XCTAssertEqual(failed.state, "failed")
        XCTAssertEqual(failed.message, "Download failed")
    }

    // MARK: - Manifest normalizer & offscreen native/shim selection

    private func writeTempExtension(files: [String: String]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aere-ext-unit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (path, content) in files {
            let url = dir.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: url, atomically: true, encoding: .utf8)
        }
        return dir
    }

    func testManifestNormalizerPreservesOffscreenWhenNativeSupported() throws {
        // 1) Extension whose only special permission is "offscreen" is left completely untouched.
        let offscreenOnly = try writeTempExtension(files: [
            "manifest.json": """
            {
              "manifest_version": 3,
              "name": "Offscreen Only",
              "version": "1.0",
              "permissions": ["offscreen", "storage"],
              "background": { "service_worker": "background.js" }
            }
            """,
            "background.js": "console.log('native offscreen');\n",
            "offscreen.html": "<!doctype html><html><body>Offscreen</body></html>",
        ])
        defer { try? FileManager.default.removeItem(at: offscreenOnly) }

        let untouchedMeta = try ExtensionManifestNormalizer.normalize(
            folder: offscreenOnly,
            replaceExisting: true,
            supportsNativeOffscreen: true
        )
        XCTAssertNil(untouchedMeta)
        XCTAssertFalse(FileManager.default.fileExists(atPath: offscreenOnly.appendingPathComponent(AereExtensionMetadata.fileName).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: offscreenOnly.appendingPathComponent(AereExtensionMetadata.shimFileName).path))
        let untouchedManifest = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: offscreenOnly.appendingPathComponent("manifest.json"))) as? [String: Any]
        )
        let untouchedPerms = untouchedManifest["permissions"] as? [String] ?? []
        XCTAssertEqual(untouchedPerms, ["offscreen", "storage"])
        let untouchedBG = try String(contentsOf: offscreenOnly.appendingPathComponent("background.js"), encoding: .utf8)
        XCTAssertFalse(untouchedBG.contains("_aere_shim.js"))

        // 2) Mixed extension keeps "offscreen" native in permissions/optional_permissions while shimming the rest.
        let mixed = try writeTempExtension(files: [
            "manifest.json": """
            {
              "manifest_version": 3,
              "name": "Mixed Native Offscreen",
              "version": "1.0",
              "permissions": ["tabs", "sidePanel", "offscreen", "identity", "notifications"],
              "optional_permissions": ["offscreen", "notifications"],
              "side_panel": { "default_path": "panel.html" },
              "background": { "service_worker": "background.js" }
            }
            """,
            "background.js": "console.log('mixed');\n",
            "panel.html": "<!doctype html><html><head></head><body>Panel</body></html>",
        ])
        defer { try? FileManager.default.removeItem(at: mixed) }

        let meta = try XCTUnwrap(
            ExtensionManifestNormalizer.normalize(
                folder: mixed,
                replaceExisting: true,
                supportsNativeOffscreen: true
            )
        )
        XCTAssertEqual(meta.shimmedAPIs, ["identity", "notifications", "sidePanel"])
        XCTAssertEqual(meta.requestedShimmedAPIs, ["identity", "notifications", "sidePanel"])
        let mixedManifest = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: mixed.appendingPathComponent("manifest.json"))) as? [String: Any]
        )
        let mixedPerms = mixedManifest["permissions"] as? [String] ?? []
        let mixedOptPerms = mixedManifest["optional_permissions"] as? [String] ?? []
        XCTAssertTrue(mixedPerms.contains("offscreen"))
        XCTAssertTrue(mixedPerms.contains("nativeMessaging"))
        XCTAssertFalse(mixedPerms.contains("sidePanel"))
        XCTAssertTrue(mixedOptPerms.contains("offscreen"))
        XCTAssertFalse(mixedOptPerms.contains("notifications"))
        let shimSource = try String(contentsOf: mixed.appendingPathComponent(AereExtensionMetadata.shimFileName), encoding: .utf8)
        XCTAssertFalse(shimSource.contains("new Set([\"identity\",\"notifications\",\"offscreen\",\"sidePanel\"])"))
        XCTAssertFalse(shimSource.contains("\"offscreen\""))
    }

    func testManifestNormalizerStripsAndShimsOffscreenWhenNativeUnavailable() throws {
        let folder = try writeTempExtension(files: [
            "manifest.json": """
            {
              "manifest_version": 3,
              "name": "Fallback Offscreen",
              "version": "1.0",
              "permissions": ["offscreen", "storage"],
              "optional_permissions": ["offscreen"],
              "background": { "service_worker": "background.js" }
            }
            """,
            "background.js": "console.log('fallback offscreen');\n",
            "offscreen.html": "<!doctype html><html><body>Offscreen</body></html>",
        ])
        defer { try? FileManager.default.removeItem(at: folder) }

        let meta = try XCTUnwrap(
            ExtensionManifestNormalizer.normalize(
                folder: folder,
                replaceExisting: true,
                supportsNativeOffscreen: false
            )
        )
        XCTAssertEqual(meta.shimmedAPIs, ["offscreen"])
        XCTAssertEqual(meta.requestedShimmedAPIs, ["offscreen"])
        let manifest = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("manifest.json"))) as? [String: Any]
        )
        let perms = manifest["permissions"] as? [String] ?? []
        let optPerms = manifest["optional_permissions"] as? [String] ?? []
        XCTAssertFalse(perms.contains("offscreen"))
        XCTAssertTrue(perms.contains("nativeMessaging"))
        XCTAssertFalse(optPerms.contains("offscreen"))

        let bg = try String(contentsOf: folder.appendingPathComponent("background.js"), encoding: .utf8)
        XCTAssertTrue(bg.hasPrefix("importScripts('/_aere_shim.js');\n"))
        let html = try String(contentsOf: folder.appendingPathComponent("offscreen.html"), encoding: .utf8)
        XCTAssertTrue(html.contains("<script src=\"/_aere_shim.js\"></script>"))
        let shimSource = try String(contentsOf: folder.appendingPathComponent(AereExtensionMetadata.shimFileName), encoding: .utf8)
        XCTAssertTrue(shimSource.contains("[\"offscreen\"]"))
    }

    func testShimScriptPreservesNativeOffscreenAndLogsAttachFailures() throws {
        let shimSource = ExtensionManifestNormalizer.shimScriptSource(enabledAPIs: ["offscreen", "sidePanel"])

        // 1) Native offscreen already present on chrome/browser must not be overwritten or partially mutated.
        let nativeCtx = try XCTUnwrap(JSContext())
        nativeCtx.evaluateScript("""
        var __nativeCreate = function() { return 'native-create'; };
        var __nativeClose = function() { return 'native-close'; };
        var __nativeHas = function() { return 'native-has'; };
        globalThis.chrome = {
          offscreen: {
            createDocument: __nativeCreate,
            closeDocument: __nativeClose,
            hasDocument: __nativeHas
          }
        };
        globalThis.browser = globalThis.chrome;
        """)
        nativeCtx.evaluateScript(shimSource)
        XCTAssertEqual(nativeCtx.evaluateScript("globalThis.chrome.offscreen.createDocument === __nativeCreate")?.toBool(), true)
        XCTAssertEqual(nativeCtx.evaluateScript("globalThis.chrome.offscreen.closeDocument === __nativeClose")?.toBool(), true)
        XCTAssertEqual(nativeCtx.evaluateScript("globalThis.chrome.offscreen.hasDocument === __nativeHas")?.toBool(), true)
        XCTAssertEqual(nativeCtx.evaluateScript("globalThis.__aereShimSources.offscreen")?.toString(), "native")
        XCTAssertEqual(nativeCtx.evaluateScript("globalThis.__aereShimSources.sidePanel")?.toString(), "shim")
        XCTAssertEqual(nativeCtx.evaluateScript("globalThis.__aereShimErrors.length")?.toInt32(), 0)

        // 2) Missing native offscreen installs the fallback shim cleanly.
        let fallbackCtx = try XCTUnwrap(JSContext())
        fallbackCtx.evaluateScript("globalThis.chrome = {}; globalThis.browser = globalThis.chrome;")
        fallbackCtx.evaluateScript(shimSource)
        XCTAssertEqual(fallbackCtx.evaluateScript("globalThis.__aereShimSources.offscreen")?.toString(), "shim")
        XCTAssertEqual(fallbackCtx.evaluateScript("typeof globalThis.chrome.offscreen.createDocument")?.toString(), "function")
        XCTAssertEqual(fallbackCtx.evaluateScript("globalThis.__aereShimErrors.length")?.toInt32(), 0)

        // 3) Locked partial offscreen object is never half-mutated; locked sidePanel records diagnostics.
        let lockedCtx = try XCTUnwrap(JSContext())
        lockedCtx.evaluateScript("""
        var __lockedWarnings = [];
        globalThis.console = { warn: function(msg) { __lockedWarnings.push(String(msg)); } };
        globalThis.chrome = {};
        globalThis.browser = globalThis.chrome;
        Object.defineProperty(globalThis.chrome, 'offscreen', {
          value: { createDocument: function() { return 'stub'; } },
          writable: false,
          configurable: false,
          enumerable: true
        });
        Object.defineProperty(globalThis.chrome, 'sidePanel', {
          value: {},
          writable: false,
          configurable: false,
          enumerable: true
        });
        """)
        lockedCtx.evaluateScript(shimSource)
        XCTAssertEqual(lockedCtx.evaluateScript("globalThis.__aereShimSources.offscreen")?.toString(), "failed")
        XCTAssertEqual(lockedCtx.evaluateScript("globalThis.chrome.offscreen.createDocument()")?.toString(), "stub")
        XCTAssertEqual(lockedCtx.evaluateScript("typeof globalThis.chrome.offscreen.closeDocument")?.toString(), "undefined")
        XCTAssertEqual(lockedCtx.evaluateScript("globalThis.__aereShimSources.sidePanel")?.toString(), "shim")
        XCTAssertGreaterThan(lockedCtx.evaluateScript("globalThis.__aereShimErrors.length")?.toInt32() ?? 0, 0)
        XCTAssertGreaterThan(lockedCtx.evaluateScript("__lockedWarnings.length")?.toInt32() ?? 0, 0)

        // 4) Distinct chrome/browser globals: browser-only native offscreen is aliased onto chrome (no second lifecycle).
        let browserOnlyCtx = try XCTUnwrap(JSContext())
        browserOnlyCtx.evaluateScript("""
        var __bCreate = function() { return 'browser-create'; };
        var __bClose = function() { return 'browser-close'; };
        var __bHas = function() { return 'browser-has'; };
        globalThis.chrome = {};
        globalThis.browser = {
          offscreen: { createDocument: __bCreate, closeDocument: __bClose, hasDocument: __bHas }
        };
        """)
        browserOnlyCtx.evaluateScript(shimSource)
        XCTAssertEqual(browserOnlyCtx.evaluateScript("globalThis.chrome.offscreen === globalThis.browser.offscreen")?.toBool(), true)
        XCTAssertEqual(browserOnlyCtx.evaluateScript("globalThis.chrome.offscreen.createDocument === __bCreate")?.toBool(), true)
        XCTAssertEqual(browserOnlyCtx.evaluateScript("globalThis.__aereShimSources.offscreen")?.toString(), "native")
        XCTAssertEqual(browserOnlyCtx.evaluateScript("globalThis.__aereShimErrors.length")?.toInt32(), 0)

        // 5) Distinct chrome/browser globals: chrome-only native offscreen is aliased onto browser.
        let chromeOnlyCtx = try XCTUnwrap(JSContext())
        chromeOnlyCtx.evaluateScript("""
        var __cCreate = function() { return 'chrome-create'; };
        var __cClose = function() { return 'chrome-close'; };
        var __cHas = function() { return 'chrome-has'; };
        globalThis.chrome = {
          offscreen: { createDocument: __cCreate, closeDocument: __cClose, hasDocument: __cHas }
        };
        globalThis.browser = {};
        """)
        chromeOnlyCtx.evaluateScript(shimSource)
        XCTAssertEqual(chromeOnlyCtx.evaluateScript("globalThis.browser.offscreen === globalThis.chrome.offscreen")?.toBool(), true)
        XCTAssertEqual(chromeOnlyCtx.evaluateScript("globalThis.browser.offscreen.createDocument === __cCreate")?.toBool(), true)
        XCTAssertEqual(chromeOnlyCtx.evaluateScript("globalThis.__aereShimSources.offscreen")?.toString(), "native")
        XCTAssertEqual(chromeOnlyCtx.evaluateScript("globalThis.__aereShimErrors.length")?.toInt32(), 0)

        // 6) Throwing namespace getter must not leak exception text or abort shim initialization.
        let throwingCtx = try XCTUnwrap(JSContext())
        throwingCtx.evaluateScript("""
        var __throwWarnings = [];
        globalThis.console = { warn: function(msg) { __throwWarnings.push(String(msg)); } };
        globalThis.chrome = {};
        globalThis.browser = {};
        Object.defineProperty(globalThis.chrome, 'offscreen', {
          configurable: false,
          enumerable: true,
          get: function() { throw new Error('SECRET-TOKEN-123'); }
        });
        Object.defineProperty(globalThis.chrome, 'sidePanel', {
          configurable: false,
          enumerable: true,
          get: function() { throw new Error('SECRET-PANEL-456'); }
        });
        """)
        throwingCtx.evaluateScript(shimSource)
        XCTAssertEqual(throwingCtx.evaluateScript("globalThis.__aereShimInstalled")?.toBool(), true)
        XCTAssertEqual(throwingCtx.evaluateScript("typeof globalThis.browser.offscreen.createDocument")?.toString(), "function")
        XCTAssertEqual(throwingCtx.evaluateScript("typeof globalThis.browser.sidePanel.open")?.toString(), "function")
        let errorsJSON = throwingCtx.evaluateScript("JSON.stringify(globalThis.__aereShimErrors)")?.toString() ?? ""
        let warningsText = throwingCtx.evaluateScript("__throwWarnings.join('\\n')")?.toString() ?? ""
        XCTAssertFalse(errorsJSON.contains("SECRET-TOKEN-123"))
        XCTAssertFalse(errorsJSON.contains("SECRET-PANEL-456"))
        XCTAssertFalse(errorsJSON.contains("message"))
        XCTAssertFalse(warningsText.contains("SECRET-TOKEN-123"))
        XCTAssertFalse(warningsText.contains("SECRET-PANEL-456"))
        XCTAssertTrue(errorsJSON.contains("\"phase\":\"read\""))
    }

    func testManifestNormalizerAliasesBrowserOnlyNativeOffscreen() throws {
        let folder = try writeTempExtension(files: [
            "manifest.json": """
            {
              "manifest_version": 3,
              "name": "Browser Only Native Offscreen",
              "version": "1.0",
              "permissions": ["offscreen", "storage"],
              "background": { "service_worker": "background.js" }
            }
            """,
            "background.js": "console.log('alias offscreen');\n",
            "offscreen.html": "<!doctype html><html><body>Offscreen</body></html>",
        ])
        defer { try? FileManager.default.removeItem(at: folder) }

        let meta = try ExtensionManifestNormalizer.normalize(
            folder: folder,
            replaceExisting: true,
            offscreenSupport: .nativeNeedsAlias
        )
        XCTAssertNil(meta, "Alias-only native offscreen must not create bridge metadata")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(AereExtensionMetadata.fileName).path))

        let manifest = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("manifest.json"))) as? [String: Any]
        )
        let perms = manifest["permissions"] as? [String] ?? []
        XCTAssertEqual(perms, ["offscreen", "storage"], "Alias-only native offscreen keeps offscreen and adds no nativeMessaging")

        let bg = try String(contentsOf: folder.appendingPathComponent("background.js"), encoding: .utf8)
        XCTAssertTrue(bg.hasPrefix("importScripts('/_aere_shim.js');\n"))
        let html = try String(contentsOf: folder.appendingPathComponent("offscreen.html"), encoding: .utf8)
        XCTAssertTrue(html.contains("<script src=\"/_aere_shim.js\"></script>"))

        let generatedShim = try String(contentsOf: folder.appendingPathComponent(AereExtensionMetadata.shimFileName), encoding: .utf8)
        XCTAssertFalse(generatedShim.contains("\"offscreen\""))
        XCTAssertTrue(generatedShim.contains("ALIAS_NATIVE_OFFSCREEN = true"))

        let ctx = try XCTUnwrap(JSContext())
        ctx.evaluateScript("""
        var __bCreate = function() { return 'b-create'; };
        var __bClose = function() { return 'b-close'; };
        var __bHas = function() { return 'b-has'; };
        globalThis.chrome = {};
        globalThis.browser = {
          offscreen: { createDocument: __bCreate, closeDocument: __bClose, hasDocument: __bHas }
        };
        """)
        ctx.evaluateScript(generatedShim)
        XCTAssertEqual(ctx.evaluateScript("globalThis.chrome.offscreen === globalThis.browser.offscreen")?.toBool(), true)
        XCTAssertEqual(ctx.evaluateScript("globalThis.chrome.offscreen.createDocument === __bCreate")?.toBool(), true)
        XCTAssertEqual(ctx.evaluateScript("globalThis.__aereShimSources.offscreen")?.toString(), "native")
        XCTAssertEqual(ctx.evaluateScript("globalThis.__aereShimErrors.length")?.toInt32(), 0)
    }

    func testOffscreenProbeCoordinatorFailsClosedAndCoalescesConcurrentProbes() async {
        // 1) Failing probe resolves to .unavailable and caches .unavailable (fail closed to fallback shim).
        var failRuns = 0
        let failing = ExtensionManifestNormalizer.NativeOffscreenProbeCoordinator(probe: {
            failRuns += 1
            return .unavailable
        })
        let firstFail = await failing.resolve()
        let secondFail = await failing.resolve()
        XCTAssertEqual(firstFail, .unavailable)
        XCTAssertEqual(secondFail, .unavailable)
        XCTAssertEqual(failRuns, 1)

        // 2) Concurrent callers coalesce onto a single in-flight probe (verified before releasing probe).
        var concurrentRuns = 0
        var release: CheckedContinuation<Void, Never>?
        var started: CheckedContinuation<Void, Never>?
        let waitStarted = Task { @MainActor in
            await withCheckedContinuation { started = $0 }
        }
        let coordinator = ExtensionManifestNormalizer.NativeOffscreenProbeCoordinator(probe: {
            concurrentRuns += 1
            started?.resume()
            started = nil
            await withCheckedContinuation { release = $0 }
            return .nativeAllNamespaces
        })
        let t1 = Task { @MainActor in await coordinator.resolve() }
        await waitStarted.value
        let t2 = Task { @MainActor in await coordinator.resolve() }
        var yields = 0
        while coordinator.coalescedWaitCount < 1 && yields < 1000 {
            yields += 1
            await Task.yield()
        }
        XCTAssertEqual(coordinator.coalescedWaitCount, 1, "Second caller must enter in-flight coalescing path before probe completes")
        XCTAssertEqual(concurrentRuns, 1)
        release?.resume()
        release = nil
        let (r1, r2) = await (t1.value, t2.value)
        XCTAssertEqual(r1, .nativeAllNamespaces)
        XCTAssertEqual(r2, .nativeAllNamespaces)
        XCTAssertEqual(concurrentRuns, 1)
    }
}

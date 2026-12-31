//
//  ExtensionManifestNormalizer.swift
//  Aere Browser
//
//  Unpack-time manifest normalization and `_aere_shim.js` injection for WebExtensions running on WKWebExtension.
//  Extracts metadata into `_aere_meta.json`, strips incompatible CWS/AMO manifest keys and unsupported
//  permission strings when needed, and injects `_aere_shim.js` into MV3 service workers, MV2 background
//  scripts, and extension HTML pages. Simple extensions with no shimmed APIs and no incompatible keys are
//  left completely untouched.
//

import Foundation
import os
import WebKit

nonisolated struct AereExtensionMetadata: Codable, Sendable, Equatable {
    static let fileName = "_aere_meta.json"
    static let shimFileName = "_aere_shim.js"

    var declaredNativeMessaging: Bool
    var shimmedAPIs: [String]
    var requestedShimmedAPIs: [String]
    var sidePanelPath: String?
}

nonisolated enum ExtensionManifestNormalizer {
    static let offscreenAPI = "offscreen"
    static let supportedShimAPIs: Set<String> = ["sidePanel", offscreenAPI, "identity", "notifications"]

    /// Runtime support state for WebKit's native `offscreen` API.
    enum NativeOffscreenSupport: Sendable, Equatable {
        /// Neither namespace exposes a complete native `offscreen` API (or probing failed); use fallback shim.
        case unavailable
        /// One distinct namespace exposes complete native `offscreen` while the other is missing or incomplete;
        /// preserve `"offscreen"` in `manifest.json` and inject alias-only `_aere_shim.js` so both share one lifecycle.
        case nativeNeedsAlias
        /// Every present namespace (`chrome`, `browser`) exposes complete native `offscreen`; leave untouched.
        case nativeAllNamespaces
    }

    private static let nativeOffscreenSupportCache = OSAllocatedUnfairLock<NativeOffscreenSupport?>(initialState: nil)

    @MainActor
    static let sharedOffscreenProbe = NativeOffscreenProbeCoordinator(
        probe: { await probeNativeOffscreenSupport() },
        onResolved: { state in
            nativeOffscreenSupportCache.withLock { $0 = state }
        }
    )

    /// Cached runtime probe result for WebKit's native `"offscreen"` support, if already probed.
    static var cachedNativeOffscreenSupportState: NativeOffscreenSupport? {
        nativeOffscreenSupportCache.withLock { $0 }
    }

    static var cachedNativeOffscreenSupport: Bool? {
        cachedNativeOffscreenSupportState.map { $0 != .unavailable }
    }

    /// Synchronous fallback used when callers have not awaited `detectNativeOffscreenSupportState()` yet.
    /// Fails closed to `.unavailable` (Aere's shim) until the runtime probe positively confirms JS support.
    static var defaultNativeOffscreenSupport: NativeOffscreenSupport {
        cachedNativeOffscreenSupportState ?? .unavailable
    }

    static var defaultSupportsNativeOffscreen: Bool {
        defaultNativeOffscreenSupport != .unavailable
    }

    /// Coalesced runtime probe for WebKit's native `offscreen` API inside an isolated,
    /// non-persistent `WKWebExtensionContext` using only public WebKit APIs.
    /// Probes `chrome.offscreen` and `browser.offscreen` independently and fails closed to `.unavailable`.
    @MainActor
    static func detectNativeOffscreenSupportState() async -> NativeOffscreenSupport {
        await sharedOffscreenProbe.resolve()
    }

    @MainActor
    static func detectNativeOffscreenSupport() async -> Bool {
        await detectNativeOffscreenSupportState() != .unavailable
    }

    @MainActor
    final class NativeOffscreenProbeCoordinator {
        private var cached: NativeOffscreenSupport?
        private var activeTask: Task<NativeOffscreenSupport, Never>?
        private let probe: @MainActor () async -> NativeOffscreenSupport
        private let onResolved: (NativeOffscreenSupport) -> Void
        private(set) var coalescedWaitCount = 0

        init(probe: @escaping @MainActor () async -> NativeOffscreenSupport,
             onResolved: @escaping (NativeOffscreenSupport) -> Void = { _ in }) {
            self.probe = probe
            self.onResolved = onResolved
        }

        func resolve() async -> NativeOffscreenSupport {
            if let cached { return cached }
            if let activeTask {
                coalescedWaitCount += 1
                return await activeTask.value
            }
            let task = Task { @MainActor in
                await probe()
            }
            activeTask = task
            let supported = await task.value
            activeTask = nil
            cached = supported
            onResolved(supported)
            return supported
        }
    }

    @MainActor
    private final class OffscreenProbeNavigationDelegate: NSObject, WKNavigationDelegate {
        private var continuation: CheckedContinuation<Bool, Never>?
        private var timeoutTask: Task<Void, Never>?

        func load(_ request: URLRequest, in webView: WKWebView, timeout: Duration) async -> Bool {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                self.timeoutTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: timeout)
                    guard !Task.isCancelled else { return }
                    self?.finish(false)
                }
                webView.load(request)
            }
        }

        private func finish(_ success: Bool) {
            timeoutTask?.cancel()
            timeoutTask = nil
            guard let continuation else { return }
            self.continuation = nil
            continuation.resume(returning: success)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            finish(true)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
            finish(false)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
            finish(false)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            finish(false)
        }
    }

    @MainActor
    private static func probeNativeOffscreenSupport() async -> NativeOffscreenSupport {
        let fileManager = FileManager.default
        let tempDir = fileManager.temporaryDirectory
            .appendingPathComponent("aere-offscreen-probe-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: tempDir) }
        do {
            try fileManager.createDirectory(at: tempDir, withIntermediateDirectories: true)
            let manifest: [String: Any] = [
                "manifest_version": 3,
                "name": "Aere Offscreen Probe",
                "version": "1.0",
                "permissions": [offscreenAPI],
                "options_ui": ["page": "probe.html", "open_in_tab": true]
            ]
            let data = try JSONSerialization.data(withJSONObject: manifest, options: [])
            try data.write(to: tempDir.appendingPathComponent("manifest.json"), options: .atomic)
            let html = "<!doctype html><html><head><meta charset=\"utf-8\"></head><body>probe</body></html>"
            try Data(html.utf8).write(to: tempDir.appendingPathComponent("probe.html"), options: .atomic)

            let probeExtension = try await WKWebExtension(resourceBaseURL: tempDir)
            let configuration = WKWebExtensionController.Configuration.nonPersistent()
            configuration.defaultWebsiteDataStore = WKWebsiteDataStore.nonPersistent()
            let controller = WKWebExtensionController(configuration: configuration)
            let context = WKWebExtensionContext(for: probeExtension)
            context.uniqueIdentifier = "aere-offscreen-probe-\(UUID().uuidString)"
            context.setPermissionStatus(.grantedExplicitly, for: WKWebExtension.Permission(rawValue: offscreenAPI))

            try controller.load(context)
            defer { try? controller.unload(context) }

            guard let probeURL = context.optionsPageURL,
                  let webViewConfig = context.webViewConfiguration else {
                return .unavailable
            }
            let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1, height: 1), configuration: webViewConfig)
            let delegate = OffscreenProbeNavigationDelegate()
            webView.navigationDelegate = delegate
            defer {
                webView.stopLoading()
                webView.navigationDelegate = nil
            }

            let loaded = await delegate.load(URLRequest(url: probeURL), in: webView, timeout: .seconds(5))
            guard loaded else { return .unavailable }

            let script = """
            function hasComplete(ns) {
              try {
                const api = ns && ns.offscreen;
                return Boolean(
                  api
                  && typeof api === 'object'
                  && typeof api.createDocument === 'function'
                  && typeof api.closeDocument === 'function'
                  && typeof api.hasDocument === 'function'
                );
              } catch (_) {
                return false;
              }
            }
            let hasChrome = false;
            let chromeComplete = false;
            try {
              if (globalThis.chrome && typeof globalThis.chrome === 'object') {
                hasChrome = true;
                chromeComplete = hasComplete(globalThis.chrome);
              }
            } catch (_) {}
            let hasBrowser = false;
            let browserComplete = false;
            try {
              if (globalThis.browser && typeof globalThis.browser === 'object') {
                hasBrowser = true;
                browserComplete = hasComplete(globalThis.browser);
              }
            } catch (_) {}
            const anyComplete = chromeComplete || browserComplete;
            if (!anyComplete) return 'unavailable';
            const allPresentComplete = (!hasChrome || chromeComplete) && (!hasBrowser || browserComplete);
            return allPresentComplete ? 'all' : 'alias';
            """
            let result = try await webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
            switch result as? String {
            case "all":
                return .nativeAllNamespaces
            case "alias":
                return .nativeNeedsAlias
            default:
                return .unavailable
            }
        } catch {
            return .unavailable
        }
    }

    /// APIs that require `_aere_shim.js` + `ExtensionShimBridge` for this WebKit runtime.
    static func activeShimAPIs(supportsNativeOffscreen: Bool) -> Set<String> {
        supportsNativeOffscreen ? supportedShimAPIs.subtracting([offscreenAPI]) : supportedShimAPIs
    }

    static let incompatibleTopLevelKeys: Set<String> = [
        "side_panel",
        "sidebar_action",
        "key",
        "minimum_chrome_version",
        "minimum_opera_version",
        "offline_enabled",
        "oauth2",
        "chrome_settings_overrides",
        "sandbox",
        "update_url",
        "browser_specific_settings",
        "applications",
        "differential_fingerprint",
        "platforms",
        "requirements",
    ]

    static func readMetadata(in folder: URL) -> AereExtensionMetadata? {
        let url = folder.appendingPathComponent(AereExtensionMetadata.fileName, isDirectory: false)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(AereExtensionMetadata.self, from: data)
    }

    @discardableResult
    static func normalize(folder: URL, replaceExisting: Bool = false,
                          supportsNativeOffscreen: Bool) throws -> AereExtensionMetadata? {
        try normalize(
            folder: folder,
            replaceExisting: replaceExisting,
            offscreenSupport: supportsNativeOffscreen ? .nativeAllNamespaces : .unavailable
        )
    }

    @discardableResult
    static func normalize(folder: URL, replaceExisting: Bool = false,
                          offscreenSupport: NativeOffscreenSupport = defaultNativeOffscreenSupport) throws -> AereExtensionMetadata? {
        let fileManager = FileManager.default
        let metaURL = folder.appendingPathComponent(AereExtensionMetadata.fileName, isDirectory: false)
        let shimURL = folder.appendingPathComponent(AereExtensionMetadata.shimFileName, isDirectory: false)
        if replaceExisting {
            if fileManager.fileExists(atPath: metaURL.path) {
                try fileManager.removeItem(at: metaURL)
            }
            if fileManager.fileExists(atPath: shimURL.path) {
                try fileManager.removeItem(at: shimURL)
            }
        }

        let manifestURL = folder.appendingPathComponent("manifest.json", isDirectory: false)
        guard let data = try? Data(contentsOf: manifestURL),
              let rawObject = try? JSONSerialization.jsonObject(with: data),
              var manifest = rawObject as? [String: Any] else {
            return nil
        }

        // If already normalized (e.g. re-run on an already-unpacked folder), keep existing metadata.
        if !replaceExisting, let existing = readMetadata(in: folder) {
            return existing
        }

        let permissions = (manifest["permissions"] as? [Any])?.compactMap { $0 as? String } ?? []
        let optionalPermissions = (manifest["optional_permissions"] as? [Any])?.compactMap { $0 as? String } ?? []

        let declaredNativeMessaging = permissions.contains("nativeMessaging")
            || optionalPermissions.contains("nativeMessaging")

        let sidePanelDict = manifest["side_panel"] as? [String: Any]
        let sidebarActionDict = manifest["sidebar_action"] as? [String: Any]
        let rawSidePanel = nonEmptyTrimmed(sidePanelDict?["default_path"] as? String)
            ?? nonEmptyTrimmed(sidebarActionDict?["default_panel"] as? String)
        let sidePanelPath = sanitizedRelativePath(rawSidePanel)

        let declaresOffscreen = permissions.contains(offscreenAPI) || optionalPermissions.contains(offscreenAPI)
        let activeShims = activeShimAPIs(supportsNativeOffscreen: offscreenSupport != .unavailable)
        var shimmed = Set<String>()
        var requestedShimmed = Set<String>()

        for perm in permissions where activeShims.contains(perm) {
            shimmed.insert(perm)
            requestedShimmed.insert(perm)
        }
        for perm in optionalPermissions where activeShims.contains(perm) {
            shimmed.insert(perm)
        }
        if manifest["side_panel"] != nil || manifest["sidebar_action"] != nil {
            shimmed.insert("sidePanel")
            requestedShimmed.insert("sidePanel")
        }

        let needsOffscreenAlias = declaresOffscreen && offscreenSupport == .nativeNeedsAlias
        let hasIncompatibleKey = incompatibleTopLevelKeys.contains { manifest[$0] != nil }
        let hasUnsupportedPerm = !shimmed.isEmpty

        // Backward compatibility: leave simple extensions 100% untouched.
        guard hasIncompatibleKey || hasUnsupportedPerm || needsOffscreenAlias else {
            return nil
        }

        var manifestChanged = false

        for key in incompatibleTopLevelKeys where manifest.removeValue(forKey: key) != nil {
            manifestChanged = true
        }

        if let rawPerms = manifest["permissions"] as? [Any] {
            var filtered = rawPerms.filter { item in
                guard let str = item as? String else { return true }
                return !activeShims.contains(str)
            }
            if !shimmed.isEmpty && !filtered.contains(where: { ($0 as? String) == "nativeMessaging" }) {
                filtered.append("nativeMessaging")
            }
            if filtered.count != rawPerms.count || !shimmed.isEmpty {
                manifest["permissions"] = filtered
                manifestChanged = true
            }
        } else if !shimmed.isEmpty {
            manifest["permissions"] = ["nativeMessaging"]
            manifestChanged = true
        }

        if let rawOptional = manifest["optional_permissions"] as? [Any] {
            let filtered = rawOptional.filter { item in
                guard let str = item as? String else { return true }
                return !activeShims.contains(str)
            }
            if filtered.count != rawOptional.count {
                manifest["optional_permissions"] = filtered
                manifestChanged = true
            }
        }

        let sortedShims = shimmed.sorted()
        let sortedRequestedShims = requestedShimmed.sorted()
        var metadata: AereExtensionMetadata?

        if !sortedShims.isEmpty {
            let meta = AereExtensionMetadata(
                declaredNativeMessaging: declaredNativeMessaging,
                shimmedAPIs: sortedShims,
                requestedShimmedAPIs: sortedRequestedShims,
                sidePanelPath: sidePanelPath
            )
            metadata = meta
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let metaData = try encoder.encode(meta)
            try metaData.write(to: folder.appendingPathComponent(AereExtensionMetadata.fileName, isDirectory: false), options: .atomic)
        }

        if !sortedShims.isEmpty || needsOffscreenAlias {
            let shimSource = shimScriptSource(enabledAPIs: sortedShims, aliasNativeOffscreen: needsOffscreenAlias)
            try Data(shimSource.utf8).write(
                to: folder.appendingPathComponent(AereExtensionMetadata.shimFileName, isDirectory: false),
                options: .atomic
            )

            // Inject into MV3 background.service_worker or MV2 background.scripts.
            if var background = manifest["background"] as? [String: Any] {
                if let swRelative = nonEmptyTrimmed(background["service_worker"] as? String),
                   let swURL = resolvedContainedFile(relativePath: swRelative, inside: folder),
                   FileManager.default.fileExists(atPath: swURL.path) {
                    let isModule = (background["type"] as? String)?.lowercased() == "module"
                    try injectServiceWorkerShim(at: swURL, isModule: isModule)
                }
                if var scripts = background["scripts"] as? [String] {
                    if !scripts.contains(AereExtensionMetadata.shimFileName)
                        && !scripts.contains("/\(AereExtensionMetadata.shimFileName)") {
                        scripts.insert(AereExtensionMetadata.shimFileName, at: 0)
                        background["scripts"] = scripts
                        manifest["background"] = background
                        manifestChanged = true
                    }
                }
            }

            // Inject into all declared and discovered HTML pages in the extension folder.
            var htmlURLs = Set<URL>()
            for rel in declaredHTMLPaths(in: manifest, sidePanelPath: sidePanelPath) {
                if let url = resolvedContainedFile(relativePath: rel, inside: folder),
                   FileManager.default.fileExists(atPath: url.path) {
                    htmlURLs.insert(url.standardizedFileURL)
                }
            }
            for discovered in discoverHTMLFiles(in: folder) {
                htmlURLs.insert(discovered.standardizedFileURL)
            }
            for htmlURL in htmlURLs {
                try injectHTMLShim(at: htmlURL)
            }
        }

        if manifestChanged {
            let normalizedData = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
            try normalizedData.write(to: manifestURL, options: .atomic)
        }

        return metadata
    }

    // MARK: - Injection Helpers

    private static func injectServiceWorkerShim(at url: URL, isModule: Bool) throws {
        guard let original = try? String(contentsOf: url, encoding: .utf8) else { return }
        let body = original.hasPrefix("\u{FEFF}") ? String(original.dropFirst()) : original
        let alreadyInjectedPattern = #"(?:^|\n)\s*(?:import|importScripts)\s*(?:\(\s*)?['"]\/?_aere_shim\.js['"]"#
        if body.range(of: alreadyInjectedPattern, options: .regularExpression) != nil { return }
        let directive = isModule
            ? "import '/\(AereExtensionMetadata.shimFileName)';\n"
            : "importScripts('/\(AereExtensionMetadata.shimFileName)');\n"
        let updated: String
        if original.hasPrefix("\u{FEFF}") {
            let afterBOM = original.dropFirst()
            updated = "\u{FEFF}" + directive + afterBOM
        } else {
            updated = directive + original
        }
        try updated.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func injectHTMLShim(at url: URL) throws {
        guard let original = try? String(contentsOf: url, encoding: .utf8) else { return }
        let alreadyInjectedPattern = #"<script\b[^>]*\bsrc\s*=\s*["']\/?_aere_shim\.js["'][^>]*>"#
        if original.range(of: alreadyInjectedPattern, options: [.regularExpression, .caseInsensitive]) != nil { return }
        let scriptTag = "<script src=\"/\(AereExtensionMetadata.shimFileName)\"></script>"

        let updated: String
        if let headRange = original.range(of: "<head(?:\\s[^>]*)?>", options: [.regularExpression, .caseInsensitive]) {
            var copy = original
            copy.insert(contentsOf: "\n\(scriptTag)", at: headRange.upperBound)
            updated = copy
        } else if let htmlRange = original.range(of: "<html(?:\\s[^>]*)?>", options: [.regularExpression, .caseInsensitive]) {
            var copy = original
            copy.insert(contentsOf: "\n<head>\(scriptTag)</head>", at: htmlRange.upperBound)
            updated = copy
        } else if let doctypeRange = original.range(of: "<!doctype[^>]*>", options: [.regularExpression, .caseInsensitive]) {
            var copy = original
            copy.insert(contentsOf: "\n\(scriptTag)", at: doctypeRange.upperBound)
            updated = copy
        } else {
            updated = "\(scriptTag)\n\(original)"
        }
        try updated.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func declaredHTMLPaths(in manifest: [String: Any], sidePanelPath: String?) -> [String] {
        var paths: [String] = []
        if let sidePanelPath { paths.append(sidePanelPath) }
        if let bg = manifest["background"] as? [String: Any], let page = nonEmptyTrimmed(bg["page"] as? String) {
            paths.append(page)
        }
        if let action = manifest["action"] as? [String: Any], let popup = nonEmptyTrimmed(action["default_popup"] as? String) {
            paths.append(popup)
        }
        if let browserAction = manifest["browser_action"] as? [String: Any],
           let popup = nonEmptyTrimmed(browserAction["default_popup"] as? String) {
            paths.append(popup)
        }
        if let pageAction = manifest["page_action"] as? [String: Any],
           let popup = nonEmptyTrimmed(pageAction["default_popup"] as? String) {
            paths.append(popup)
        }
        if let optionsPage = nonEmptyTrimmed(manifest["options_page"] as? String) {
            paths.append(optionsPage)
        }
        if let optionsUI = manifest["options_ui"] as? [String: Any],
           let page = nonEmptyTrimmed(optionsUI["page"] as? String) {
            paths.append(page)
        }
        if let overrides = manifest["chrome_url_overrides"] as? [String: Any] {
            for value in overrides.values {
                if let page = nonEmptyTrimmed(value as? String) {
                    paths.append(page)
                }
            }
        }
        return paths
    }

    private static func discoverHTMLFiles(in folder: URL) -> [URL] {
        let fileManager = FileManager.default
        let standardizedRoot = folder.standardizedFileURL.resolvingSymlinksInPath()
        guard let enumerator = fileManager.enumerator(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var results: [URL] = []
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isSymbolicLink != true,
                  values.isRegularFile == true else { continue }
            let ext = fileURL.pathExtension.lowercased()
            guard ext == "html" || ext == "htm" else { continue }
            let resolved = fileURL.standardizedFileURL.resolvingSymlinksInPath()
            guard resolved.path.hasPrefix(standardizedRoot.path + "/") else { continue }
            results.append(fileURL)
        }
        return results
    }

    private static func resolvedContainedFile(relativePath: String, inside folder: URL) -> URL? {
        guard let sanitized = sanitizedRelativePath(relativePath) else { return nil }
        let standardizedRoot = folder.standardizedFileURL.resolvingSymlinksInPath()
        let candidate = standardizedRoot.appendingPathComponent(sanitized, isDirectory: false).standardizedFileURL
        guard candidate.path.hasPrefix(standardizedRoot.path + "/") else { return nil }
        return candidate
    }

    static func nonEmptyTrimmed(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    static func sanitizedRelativePath(_ path: String?) -> String? {
        guard let path else { return nil }
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("//") else { return nil }
        let stripped = String(trimmed.drop(while: { $0 == "/" }))
        guard !stripped.isEmpty, !containsUnsafePathComponent(stripped) else { return nil }

        var decoded = stripped
        for _ in 0..<3 {
            guard let next = decoded.removingPercentEncoding else { return nil }
            if next == decoded { break }
            decoded = next
            guard !containsUnsafePathComponent(decoded) else { return nil }
        }
        return stripped
    }

    private static func containsUnsafePathComponent(_ value: String) -> Bool {
        if value.contains("\\") || value.contains("\0") || value.contains("://") || value.hasPrefix("/") {
            return true
        }
        let pathOnly = String(value.split(whereSeparator: { $0 == "?" || $0 == "#" }).first ?? "")
        let segments = pathOnly.split(separator: "/", omittingEmptySubsequences: false)
        return segments.contains("..")
    }

    // MARK: - Shim Script

    static func shimScriptSource(enabledAPIs: [String], aliasNativeOffscreen: Bool = false) -> String {
        let apiListJSON = (try? String(data: JSONEncoder().encode(enabledAPIs), encoding: .utf8)) ?? "[]"
        let aliasFlag = aliasNativeOffscreen ? "true" : "false"
        return """
        (function() {
          try {
            if (globalThis.__aereShimInstalled) return;
          } catch (_) {
            return;
          }

          const SHIM_APP_ID = 'com.aere.internal.shim';
          const ENABLED = new Set(\(apiListJSON));
          const ALIAS_NATIVE_OFFSCREEN = \(aliasFlag);
          const shimSources = Object.create(null);
          const shimErrors = [];
          try { globalThis.__aereShimSources = shimSources; } catch (_) {}
          try { globalThis.__aereShimErrors = shimErrors; } catch (_) {}

          function recordShimWarning(api, nsLabel, phase) {
            shimErrors.push({ api: api, namespace: nsLabel, phase: phase });
            try {
              if (typeof console !== 'undefined' && typeof console.warn === 'function') {
                console.warn('[aere-shim] attach failed: ' + nsLabel + '.' + api + ' (' + phase + ')');
              }
            } catch (_) {
              // Ignore restricted console implementations.
            }
          }

          function safeGet(obj, key) {
            try {
              return { ok: true, value: obj[key] };
            } catch (_) {
              return { ok: false, value: undefined };
            }
          }

          function readCompleteOffscreenAPI(ns, nsLabel) {
            const offRead = safeGet(ns, 'offscreen');
            if (!offRead.ok) {
              recordShimWarning('offscreen', nsLabel, 'read');
              return null;
            }
            const candidate = offRead.value;
            if (!candidate || typeof candidate !== 'object') return null;
            const cRead = safeGet(candidate, 'createDocument');
            const clRead = safeGet(candidate, 'closeDocument');
            const hRead = safeGet(candidate, 'hasDocument');
            if (!cRead.ok || !clRead.ok || !hRead.ok) {
              recordShimWarning('offscreen', nsLabel, 'method-read');
              return null;
            }
            if (
              typeof cRead.value === 'function'
              && typeof clRead.value === 'function'
              && typeof hRead.value === 'function'
            ) {
              return candidate;
            }
            return null;
          }

          function sendShim(api, method, args, callback) {
            const bRuntime = globalThis.browser && globalThis.browser.runtime;
            const cRuntime = globalThis.chrome && globalThis.chrome.runtime;
            const payload = { api: api, method: method, args: Array.isArray(args) ? args : [] };

            const promise = new Promise((resolve, reject) => {
              const unwrapReply = (reply, err, settleResolve, settleReject) => {
                if (err) {
                  settleReject(err instanceof Error ? err : new Error((err && err.message) ? String(err.message) : String(err)));
                  return;
                }
                if (reply && typeof reply === 'object' && reply.__aereShimError) {
                  settleReject(new Error(String(reply.__aereShimError)));
                  return;
                }
                if (reply && typeof reply === 'object' && Object.prototype.hasOwnProperty.call(reply, '__aereShimResult')) {
                  settleResolve(reply.__aereShimResult);
                  return;
                }
                settleResolve(reply);
              };

              try {
                if (bRuntime && typeof bRuntime.sendNativeMessage === 'function') {
                  const maybePromise = bRuntime.sendNativeMessage(SHIM_APP_ID, payload);
                  if (maybePromise && typeof maybePromise.then === 'function') {
                    maybePromise.then(
                      (reply) => unwrapReply(reply, null, resolve, reject),
                      (err) => unwrapReply(null, err, resolve, reject)
                    );
                    return;
                  }
                }
                if (cRuntime && typeof cRuntime.sendNativeMessage === 'function') {
                  let settled = false;
                  const finish = (reply, err) => {
                    if (settled) return;
                    settled = true;
                    unwrapReply(reply, err, resolve, reject);
                  };
                  const ret = cRuntime.sendNativeMessage(SHIM_APP_ID, payload, (reply) => {
                    finish(reply, cRuntime.lastError || null);
                  });
                  if (ret && typeof ret.then === 'function') {
                    ret.then(
                      (reply) => finish(reply, null),
                      (err) => finish(null, err)
                    );
                  }
                  return;
                }
                reject(new Error('Native messaging runtime unavailable for ' + api + '.' + method));
              } catch (err) {
                reject(err instanceof Error ? err : new Error(String(err)));
              }
            });

            if (typeof callback === 'function') {
              promise.then(
                (result) => { try { callback(result); } catch (_) {} },
                (_err) => { try { callback(undefined); } catch (_) {} }
              );
              return undefined;
            }
            return promise;
          }

          function collectNamespaces(apiName) {
            const entries = [];
            const chromeRead = safeGet(globalThis, 'chrome');
            if (!chromeRead.ok) {
              recordShimWarning(apiName, 'chrome', 'namespace-read');
            } else if (chromeRead.value && typeof chromeRead.value === 'object') {
              entries.push({ label: 'chrome', ns: chromeRead.value });
            }
            const browserRead = safeGet(globalThis, 'browser');
            if (!browserRead.ok) {
              recordShimWarning(apiName, 'browser', 'namespace-read');
            } else if (browserRead.value && typeof browserRead.value === 'object') {
              if (!chromeRead.ok || browserRead.value !== chromeRead.value) {
                entries.push({ label: 'browser', ns: browserRead.value });
              }
            }
            return entries;
          }

          function defineOrAssign(ns, name, value) {
            try {
              Object.defineProperty(ns, name, {
                value: value,
                configurable: true,
                enumerable: true,
                writable: true
              });
            } catch (_) {}
            const afterDefine = safeGet(ns, name);
            if (afterDefine.ok && afterDefine.value === value) return true;
            try {
              ns[name] = value;
            } catch (_) {}
            const afterAssign = safeGet(ns, name);
            return afterAssign.ok && afterAssign.value === value;
          }

          function attachAPI(name, impl, options) {
            const preserveReader = options && options.preserveReader;
            const allowPerKeyFallback = !(options && options.allowPerKeyFallback === false);
            const entries = collectNamespaces(name);
            if (entries.length === 0) {
              shimSources[name] = 'unavailable';
              recordShimWarning(name, 'globalThis', 'namespace-missing');
              return;
            }

            if (typeof preserveReader === 'function') {
              let nativeImpl = null;
              const nativeMatches = new Map();
              for (const entry of entries) {
                const found = preserveReader(entry.ns, entry.label);
                nativeMatches.set(entry.label, found);
                if (found && !nativeImpl) {
                  nativeImpl = found;
                }
              }
              if (nativeImpl) {
                let aliasFailed = false;
                for (const entry of entries) {
                  if (nativeMatches.get(entry.label)) continue;
                  // Expose the same native implementation on the other distinct global so both
                  // chrome.* and browser.* share one lifecycle instead of creating a second one.
                  if (!defineOrAssign(entry.ns, name, nativeImpl)) {
                    aliasFailed = true;
                    recordShimWarning(name, entry.label, 'alias');
                  }
                }
                shimSources[name] = aliasFailed ? 'partial' : 'native';
                return;
              }
            }

            let attachedAny = false;
            let failedAny = false;

            for (const entry of entries) {
              const ns = entry.ns;
              const nsLabel = entry.label;
              if (defineOrAssign(ns, name, impl)) {
                attachedAny = true;
                continue;
              }
              const existingRead = safeGet(ns, name);
              if (!existingRead.ok) {
                failedAny = true;
                recordShimWarning(name, nsLabel, 'read');
                continue;
              }
              if (allowPerKeyFallback && existingRead.value && typeof existingRead.value === 'object') {
                const target = existingRead.value;
                let keyAttached = false;
                let keyFailed = false;
                for (const key of Object.keys(impl)) {
                  if (defineOrAssign(target, key, impl[key])) {
                    keyAttached = true;
                  } else {
                    keyFailed = true;
                    recordShimWarning(name + '.' + key, nsLabel, 'property');
                  }
                }
                if (keyAttached) attachedAny = true;
                if (keyFailed) {
                  failedAny = true;
                } else {
                  recordShimWarning(name, nsLabel, 'fallback');
                }
                continue;
              }
              failedAny = true;
              recordShimWarning(name, nsLabel, 'replace');
            }

            if (attachedAny && !failedAny) {
              shimSources[name] = 'shim';
            } else if (attachedAny) {
              shimSources[name] = 'partial';
            } else {
              shimSources[name] = 'failed';
            }
          }

          let eventPort = null;
          const eventListeners = {
            'notifications.onClicked': new Set(),
            'notifications.onClosed': new Set()
          };

          function ensureEventPort() {
            if (eventPort) return;
            const bRuntime = globalThis.browser && globalThis.browser.runtime;
            const cRuntime = globalThis.chrome && globalThis.chrome.runtime;
            const runtime = (bRuntime && typeof bRuntime.connectNative === 'function')
              ? bRuntime
              : ((cRuntime && typeof cRuntime.connectNative === 'function') ? cRuntime : null);
            if (!runtime) return;
            try {
              const port = runtime.connectNative(SHIM_APP_ID);
              if (!port) return;
              eventPort = port;
              if (port.onMessage && typeof port.onMessage.addListener === 'function') {
                port.onMessage.addListener((msg) => {
                  if (!msg || typeof msg !== 'object') return;
                  const set = eventListeners[msg.event];
                  if (!set) return;
                  for (const fn of Array.from(set)) {
                    try {
                      if (msg.event === 'notifications.onClicked') {
                        fn(msg.notificationId);
                      } else if (msg.event === 'notifications.onClosed') {
                        fn(msg.notificationId, Boolean(msg.byUser));
                      }
                    } catch (_) {}
                  }
                });
              }
              if (port.onDisconnect && typeof port.onDisconnect.addListener === 'function') {
                port.onDisconnect.addListener(() => {
                  if (eventPort === port) eventPort = null;
                });
              }
            } catch (_) {}
          }

          function makeEventEmitter(eventName) {
            const set = eventListeners[eventName];
            return {
              addListener(fn) {
                if (typeof fn !== 'function') return;
                set.add(fn);
                ensureEventPort();
              },
              removeListener(fn) { set.delete(fn); },
              hasListener(fn) { return set.has(fn); },
              hasListeners() { return set.size > 0; }
            };
          }

          if (ENABLED.has('sidePanel')) {
            attachAPI('sidePanel', {
              open(options, callback) {
                return sendShim('sidePanel', 'open', [options || {}], callback);
              },
              setOptions(options, callback) {
                return sendShim('sidePanel', 'setOptions', [options || {}], callback);
              },
              getOptions(options, callback) {
                if (typeof options === 'function') {
                  callback = options;
                  options = {};
                }
                return sendShim('sidePanel', 'getOptions', [options || {}], callback);
              },
              setPanelBehavior(behavior, callback) {
                return sendShim('sidePanel', 'setPanelBehavior', [behavior || {}], callback);
              },
              getPanelBehavior(callback) {
                return sendShim('sidePanel', 'getPanelBehavior', [], callback);
              }
            });
          }

          if (ENABLED.has('offscreen')) {
            attachAPI('offscreen', {
              Reason: {
                TESTING: 'TESTING',
                AUDIO_PLAYBACK: 'AUDIO_PLAYBACK',
                IFRAME_SCRIPTING: 'IFRAME_SCRIPTING',
                DOM_SCRAPING: 'DOM_SCRAPING',
                BLOBS: 'BLOBS',
                DOM_PARSER: 'DOM_PARSER',
                USER_MEDIA: 'USER_MEDIA',
                DISPLAY_MEDIA: 'DISPLAY_MEDIA',
                WEB_RTC: 'WEB_RTC',
                CLIPBOARD: 'CLIPBOARD',
                LOCAL_STORAGE: 'LOCAL_STORAGE',
                WORKERS: 'WORKERS',
                BATTERY_STATUS: 'BATTERY_STATUS',
                MATCH_MEDIA: 'MATCH_MEDIA',
                GEOLOCATION: 'GEOLOCATION'
              },
              createDocument(parameters, callback) {
                return sendShim('offscreen', 'createDocument', [parameters || {}], callback);
              },
              closeDocument(callback) {
                return sendShim('offscreen', 'closeDocument', [], callback);
              },
              hasDocument(callback) {
                return sendShim('offscreen', 'hasDocument', [], callback);
              }
            }, {
              preserveReader: readCompleteOffscreenAPI,
              allowPerKeyFallback: false
            });
          } else if (ALIAS_NATIVE_OFFSCREEN) {
            const entries = collectNamespaces('offscreen');
            if (entries.length === 0) {
              shimSources.offscreen = 'unavailable';
              recordShimWarning('offscreen', 'globalThis', 'namespace-missing');
            } else {
              let nativeImpl = null;
              const nativeMatches = new Map();
              for (const entry of entries) {
                const found = readCompleteOffscreenAPI(entry.ns, entry.label);
                nativeMatches.set(entry.label, found);
                if (found && !nativeImpl) {
                  nativeImpl = found;
                }
              }
              if (!nativeImpl) {
                shimSources.offscreen = 'unavailable';
              } else {
                let aliasFailed = false;
                for (const entry of entries) {
                  if (nativeMatches.get(entry.label)) continue;
                  if (!defineOrAssign(entry.ns, 'offscreen', nativeImpl)) {
                    aliasFailed = true;
                    recordShimWarning('offscreen', entry.label, 'alias');
                  }
                }
                shimSources.offscreen = aliasFailed ? 'partial' : 'native';
              }
            }
          }

          if (ENABLED.has('identity')) {
            attachAPI('identity', {
              getRedirectURL(path) {
                const cRuntime = globalThis.chrome && globalThis.chrome.runtime;
                const bRuntime = globalThis.browser && globalThis.browser.runtime;
                const rawId = (cRuntime && cRuntime.id)
                  || (bRuntime && bRuntime.id)
                  || (globalThis.location && globalThis.location.hostname)
                  || 'extension';
                const safeId = String(rawId).toLowerCase().replace(/[^a-z0-9-]/g, '');
                const cleanPath = path ? String(path).replace(/^\\/+/, '') : '';
                return 'https://' + safeId + '.chromiumapp.org/' + cleanPath;
              },
              launchWebAuthFlow(details, callback) {
                return sendShim('identity', 'launchWebAuthFlow', [details || {}], callback);
              }
            });
          }

          if (ENABLED.has('notifications')) {
            attachAPI('notifications', {
              create(notificationId, options, callback) {
                let id = null;
                let opts = {};
                let cb = undefined;
                if (typeof notificationId === 'string') {
                  id = notificationId;
                  opts = (options && typeof options === 'object') ? options : {};
                  if (typeof callback === 'function') cb = callback;
                } else if (notificationId && typeof notificationId === 'object') {
                  opts = notificationId;
                  if (typeof options === 'function') cb = options;
                }
                return sendShim('notifications', 'create', [id, opts], cb);
              },
              update(notificationId, options, callback) {
                return sendShim('notifications', 'update', [notificationId, options || {}], callback);
              },
              clear(notificationId, callback) {
                return sendShim('notifications', 'clear', [notificationId], callback);
              },
              getAll(callback) {
                return sendShim('notifications', 'getAll', [], callback);
              },
              onClicked: makeEventEmitter('notifications.onClicked'),
              onClosed: makeEventEmitter('notifications.onClosed')
            });
          }

          try { globalThis.__aereShimInstalled = true; } catch (_) {}
        })();
        """
    }
}

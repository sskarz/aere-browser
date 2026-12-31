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

    private static let nativeOffscreenSupportCache = OSAllocatedUnfairLock<Bool?>(initialState: nil)

    /// Cached runtime probe result for whether WebKit natively supports `"offscreen"`, if already probed.
    static var cachedNativeOffscreenSupport: Bool? {
        nativeOffscreenSupportCache.withLock { $0 }
    }

    /// Synchronous fallback used when callers have not awaited `detectNativeOffscreenSupport()` yet.
    /// Prefers WebKit's native `offscreen` on macOS 27+ and Aere's shim on older macOS.
    static var defaultSupportsNativeOffscreen: Bool {
        if let cached = cachedNativeOffscreenSupport {
            return cached
        }
        if #available(macOS 27.0, *) {
            return true
        }
        return false
    }

    /// Probes the current WebKit runtime once using public `WKWebExtension(resourceBaseURL:)` APIs
    /// (no private APIs) to decide whether `"offscreen"` should stay native in `manifest.json` or be
    /// rewritten to Aere's `_aere_shim.js` fallback.
    @MainActor
    static func detectNativeOffscreenSupport() async -> Bool {
        if let cached = nativeOffscreenSupportCache.withLock({ $0 }) {
            return cached
        }
        guard let probed = await probeNativeOffscreenSupport() else {
            return defaultSupportsNativeOffscreen
        }
        nativeOffscreenSupportCache.withLock { $0 = probed }
        return probed
    }

    @MainActor
    private static func probeNativeOffscreenSupport() async -> Bool? {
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
                "permissions": [offscreenAPI]
            ]
            let data = try JSONSerialization.data(withJSONObject: manifest, options: [])
            try data.write(to: tempDir.appendingPathComponent("manifest.json"), options: .atomic)
            let probe = try await WKWebExtension(resourceBaseURL: tempDir)
            let recognized = probe.requestedPermissions.contains(WKWebExtension.Permission(rawValue: offscreenAPI))
            let hasOffscreenError = probe.errors.contains {
                $0.localizedDescription.localizedCaseInsensitiveContains(offscreenAPI)
            }
            return recognized && !hasOffscreenError
        } catch {
            return nil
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
                          supportsNativeOffscreen: Bool = defaultSupportsNativeOffscreen) throws -> AereExtensionMetadata? {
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

        let activeShims = activeShimAPIs(supportsNativeOffscreen: supportsNativeOffscreen)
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

        let hasIncompatibleKey = incompatibleTopLevelKeys.contains { manifest[$0] != nil }
        let hasUnsupportedPerm = !shimmed.isEmpty

        // Backward compatibility: leave simple extensions 100% untouched.
        guard hasIncompatibleKey || hasUnsupportedPerm else {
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

            let shimSource = shimScriptSource(enabledAPIs: sortedShims)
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

    static func shimScriptSource(enabledAPIs: [String]) -> String {
        let apiListJSON = (try? String(data: JSONEncoder().encode(enabledAPIs), encoding: .utf8)) ?? "[]"
        return """
        (function() {
          if (globalThis.__aereShimInstalled) return;
          globalThis.__aereShimInstalled = true;

          const SHIM_APP_ID = 'com.aere.internal.shim';
          const ENABLED = new Set(\(apiListJSON));
          const shimSources = Object.create(null);
          const shimErrors = [];
          globalThis.__aereShimSources = shimSources;
          globalThis.__aereShimErrors = shimErrors;

          function recordShimWarning(api, nsLabel, phase, err) {
            const message = (err && err.message) ? String(err.message) : String(err);
            shimErrors.push({ api: api, namespace: nsLabel, phase: phase, message: message });
            try {
              if (typeof console !== 'undefined' && typeof console.warn === 'function') {
                console.warn('[aere-shim] Failed to attach ' + nsLabel + '.' + api + ' (' + phase + '): ' + message);
              }
            } catch (_) {
              // Ignore restricted console implementations.
            }
          }

          function hasCompleteOffscreenAPI(ns) {
            const candidate = ns && ns.offscreen;
            return Boolean(
              candidate
              && typeof candidate === 'object'
              && typeof candidate.createDocument === 'function'
              && typeof candidate.closeDocument === 'function'
              && typeof candidate.hasDocument === 'function'
            );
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

          function attachAPI(name, impl, options) {
            const preserveIf = options && options.preserveIf;
            const allowPerKeyFallback = !(options && options.allowPerKeyFallback === false);
            const entries = [];
            if (globalThis.chrome && typeof globalThis.chrome === 'object') {
              entries.push({ label: 'chrome', ns: globalThis.chrome });
            }
            if (globalThis.browser && typeof globalThis.browser === 'object' && globalThis.browser !== globalThis.chrome) {
              entries.push({ label: 'browser', ns: globalThis.browser });
            }
            if (entries.length === 0) {
              shimSources[name] = 'unavailable';
              recordShimWarning(name, 'globalThis', 'namespace-missing', 'No chrome or browser extension namespace available');
              return;
            }
            if (typeof preserveIf === 'function' && entries.some((entry) => preserveIf(entry.ns))) {
              shimSources[name] = 'native';
              return;
            }

            let attachedAny = false;
            let failedAny = false;

            for (const entry of entries) {
              const ns = entry.ns;
              const nsLabel = entry.label;
              let defineErr = null;
              try {
                Object.defineProperty(ns, name, {
                  value: impl,
                  configurable: true,
                  enumerable: true,
                  writable: true
                });
              } catch (err) {
                defineErr = err;
              }
              if (ns[name] === impl) {
                attachedAny = true;
                continue;
              }
              let assignErr = null;
              try {
                ns[name] = impl;
              } catch (err) {
                assignErr = err;
              }
              if (ns[name] === impl) {
                attachedAny = true;
                continue;
              }
              if (allowPerKeyFallback && ns[name] && typeof ns[name] === 'object') {
                const target = ns[name];
                let keyAttached = false;
                let keyFailed = false;
                for (const key of Object.keys(impl)) {
                  let keyDefineErr = null;
                  try {
                    Object.defineProperty(target, key, {
                      value: impl[key],
                      configurable: true,
                      enumerable: true,
                      writable: true
                    });
                  } catch (err) {
                    keyDefineErr = err;
                  }
                  if (target[key] === impl[key]) {
                    keyAttached = true;
                    continue;
                  }
                  let keyAssignErr = null;
                  try {
                    target[key] = impl[key];
                  } catch (err) {
                    keyAssignErr = err;
                  }
                  if (target[key] === impl[key]) {
                    keyAttached = true;
                  } else {
                    keyFailed = true;
                    recordShimWarning(
                      name + '.' + key,
                      nsLabel,
                      'property',
                      keyAssignErr || keyDefineErr || new Error(nsLabel + '.' + name + '.' + key + ' remained unchanged')
                    );
                  }
                }
                if (keyAttached) attachedAny = true;
                if (keyFailed) {
                  failedAny = true;
                } else {
                  recordShimWarning(
                    name,
                    nsLabel,
                    'replace',
                    assignErr || defineErr || new Error(nsLabel + '.' + name + ' required per-key fallback')
                  );
                }
                continue;
              }
              failedAny = true;
              recordShimWarning(
                name,
                nsLabel,
                'replace',
                assignErr || defineErr || new Error(nsLabel + '.' + name + ' remained unchanged after assignment')
              );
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
              preserveIf: hasCompleteOffscreenAPI,
              allowPerKeyFallback: false
            });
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
        })();
        """
    }
}

//
//  ExtensionShimBridge.swift
//  Aere Browser
//
//  Native Swift handler for `_aere_shim.js` (`com.aere.internal.shim`), providing WKWebExtension
//  runtime parity for `chrome.sidePanel`, `chrome.offscreen`, `chrome.identity`, and
//  `chrome.notifications`.
//

import AppKit
import Foundation
import UserNotifications
import WebKit

nonisolated struct ExtensionNotificationRecord: Equatable, Sendable {
    var extensionID: UUID
    var notificationID: String
    var title: String
    var message: String
    var type: String
    var iconUrl: String?
    var createdAt: Date
    var updatedAt: Date
}

@MainActor
protocol ExtensionNotificationSink: AnyObject {
    func deliver(_ notification: ExtensionNotificationRecord)
    func update(_ notification: ExtensionNotificationRecord)
    func clear(extensionID: UUID, notificationID: String)
    func clearAll(extensionID: UUID)
}

final class RecordingExtensionNotificationSink: ExtensionNotificationSink {
    private(set) var deliveries: [ExtensionNotificationRecord] = []
    private(set) var current: [ExtensionNotificationRecord] = []
    private(set) var removals: [ExtensionNotificationRecord] = []

    func deliver(_ notification: ExtensionNotificationRecord) {
        if let idx = current.firstIndex(where: {
            $0.extensionID == notification.extensionID && $0.notificationID == notification.notificationID
        }) {
            current[idx] = notification
        } else {
            current.append(notification)
        }
        deliveries.append(notification)
    }

    func update(_ notification: ExtensionNotificationRecord) {
        if let idx = current.firstIndex(where: {
            $0.extensionID == notification.extensionID && $0.notificationID == notification.notificationID
        }) {
            current[idx] = notification
        } else {
            current.append(notification)
        }
        deliveries.append(notification)
    }

    func clear(extensionID: UUID, notificationID: String) {
        let matched = current.filter { $0.extensionID == extensionID && $0.notificationID == notificationID }
        removals.append(contentsOf: matched)
        current.removeAll { $0.extensionID == extensionID && $0.notificationID == notificationID }
    }

    func clearAll(extensionID: UUID) {
        let matched = current.filter { $0.extensionID == extensionID }
        removals.append(contentsOf: matched)
        current.removeAll { $0.extensionID == extensionID }
    }
}

final class SystemExtensionNotificationSink: NSObject, ExtensionNotificationSink {
    private var hasRequestedAuthorization = false

    static let extensionKey = "aereExtension"
    static let notificationKey = "aereExtensionNotification"

    /// The routing data a posted extension notification carries (no title or message).
    static func userInfo(extensionID: UUID, notificationID: String) -> [String: String] {
        [extensionKey: extensionID.uuidString, notificationKey: notificationID]
    }

    private func identifier(extensionID: UUID, notificationID: String) -> String {
        "aere.ext.notification.\(extensionID.uuidString).\(notificationID)"
    }

    func deliver(_ notification: ExtensionNotificationRecord) {
        post(notification)
    }

    func update(_ notification: ExtensionNotificationRecord) {
        post(notification)
    }

    private func post(_ notification: ExtensionNotificationRecord) {
        let center = UNUserNotificationCenter.current()
        if !hasRequestedAuthorization {
            hasRequestedAuthorization = true
            center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = notification.message
        content.sound = .default
        // (#936) Where a click goes: `SystemNotificationSink` is the one `UNUserNotificationCenter` delegate and
        // hands this `userInfo` to `ExtensionNotificationRouting.activate(userInfo:)` (before website notifications).
        content.userInfo = Self.userInfo(extensionID: notification.extensionID, notificationID: notification.notificationID)
        _ = SystemNotificationSink.shared   // installs the delegate, so a click reaches the app at all
        let req = UNNotificationRequest(
            identifier: identifier(extensionID: notification.extensionID, notificationID: notification.notificationID),
            content: content,
            trigger: nil
        )
        center.add(req) { _ in }
    }

    func clear(extensionID: UUID, notificationID: String) {
        let id = identifier(extensionID: extensionID, notificationID: notificationID)
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [id])
        center.removeDeliveredNotifications(withIdentifiers: [id])
    }

    func clearAll(extensionID: UUID) {
        let prefix = "aere.ext.notification.\(extensionID.uuidString)."
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { delivered in
            let ids = delivered.map(\.request.identifier).filter { $0.hasPrefix(prefix) }
            if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
        }
        center.getPendingNotificationRequests { pending in
            let ids = pending.map(\.identifier).filter { $0.hasPrefix(prefix) }
            if !ids.isEmpty { center.removePendingNotificationRequests(withIdentifiers: ids) }
        }
    }
}

@MainActor
final class ExtensionShimBridge {
    static let internalAppIdentifier = "com.aere.internal.shim"

    private weak var manager: ExtensionManager?

    // MARK: - Side Panel State
    private struct SidePanelState {
        var defaultPath: String?
        var defaultEnabled: Bool = true
        var tabPaths: [Int: String?] = [:]
        var tabEnabled: [Int: Bool] = [:]
        var openPanelOnActionClick: Bool = false
    }
    private var sidePanelStates: [UUID: SidePanelState] = [:]

    // MARK: - Offscreen State
    private final class OffscreenSession {
        let recordID: UUID
        let webView: WKWebView
        let delegate: OffscreenNavigationDelegate
        var timeoutTask: Task<Void, Never>?

        init(recordID: UUID, webView: WKWebView, delegate: OffscreenNavigationDelegate) {
            self.recordID = recordID
            self.webView = webView
            self.delegate = delegate
        }

        func cancelPending(withError message: String?) {
            timeoutTask?.cancel()
            timeoutTask = nil
            delegate.finish(errorMessage: message)
        }
    }

    private final class OffscreenNavigationDelegate: NSObject, WKNavigationDelegate {
        private var completion: ((String?) -> Void)?

        init(completion: @escaping (String?) -> Void) {
            self.completion = completion
        }

        func finish(errorMessage: String?) {
            guard let completion else { return }
            self.completion = nil
            completion(errorMessage)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            finish(errorMessage: nil)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            finish(errorMessage: error.localizedDescription)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            finish(errorMessage: error.localizedDescription)
        }
    }

    private var offscreenSessions: [ObjectIdentifier: OffscreenSession] = [:]

    // MARK: - Identity Auth Flow State
    var authFlowTimeout: TimeInterval = 120

    private final class IdentityAuthSession: NSObject, NSWindowDelegate {
        let id = UUID()
        let recordID: UUID
        let webView: WKWebView
        let window: NSWindow?
        let delegate: IdentityAuthDelegate
        var timeoutTask: Task<Void, Never>?
        var onFinish: ((Result<String, Error>) -> Void)?
        private var isCompleted = false

        init(recordID: UUID, webView: WKWebView, window: NSWindow?, delegate: IdentityAuthDelegate) {
            self.recordID = recordID
            self.webView = webView
            self.window = window
            self.delegate = delegate
        }

        func complete(_ result: Result<String, Error>) {
            guard !isCompleted else { return }
            isCompleted = true
            timeoutTask?.cancel()
            timeoutTask = nil
            delegate.cancel()
            webView.stopLoading()
            webView.navigationDelegate = nil
            window?.delegate = nil
            window?.orderOut(nil)
            window?.close()
            let callback = onFinish
            onFinish = nil
            callback?(result)
        }

        func windowWillClose(_ notification: Notification) {
            complete(.failure(shimError("The user did not approve access.")))
        }
    }

    private final class IdentityAuthDelegate: NSObject, WKNavigationDelegate {
        private let initialAuthURL: URL
        private let isTesting: Bool
        private let allowedPrefixes: [String]
        private var onRedirect: ((String) -> Void)?
        private var onError: ((String) -> Void)?
        private var didFinishNavigation = false

        init(initialAuthURL: URL, isTesting: Bool, allowedPrefixes: [String]) {
            self.initialAuthURL = initialAuthURL
            self.isTesting = isTesting
            self.allowedPrefixes = allowedPrefixes
        }

        func setHandlers(onRedirect: @escaping (String) -> Void, onError: @escaping (String) -> Void) {
            self.onRedirect = onRedirect
            self.onError = onError
        }

        func cancel() {
            onRedirect = nil
            onError = nil
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url else {
                didFinishNavigation = true
                decisionHandler(.cancel)
                let errHandler = onError
                cancel()
                errHandler?("Invalid redirect URL during authorization flow.")
                return
            }
            // (SEC-W6) Only the main frame finishes or ends the flow (as in Chrome): a subframe (an ad, a widget, an
            // `about:blank` frame) gets WebKit's normal handling, except that it can't load the callback address.
            if let target = navigationAction.targetFrame, !target.isMainFrame {
                let isCallback = ExtensionShimBridge.matchesCallbackPrefix(url, prefixes: allowedPrefixes)
                decisionHandler(isCallback ? .cancel : .allow)
                return
            }
            if ExtensionShimBridge.matchesCallbackPrefix(url, prefixes: allowedPrefixes) {
                didFinishNavigation = true
                decisionHandler(.cancel)
                let redirectHandler = onRedirect
                cancel()
                redirectHandler?(url.absoluteString)
                return
            }
            guard ExtensionShimBridge.isAllowedAuthNavigation(to: url, from: initialAuthURL, isTesting: isTesting) else {
                didFinishNavigation = true
                decisionHandler(.cancel)
                let errHandler = onError
                cancel()
                errHandler?("Disallowed redirect URL during authorization flow.")
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            guard !didFinishNavigation else { return }
            didFinishNavigation = true
            let errHandler = onError
            cancel()
            errHandler?(error.localizedDescription)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            guard !didFinishNavigation else { return }
            didFinishNavigation = true
            let errHandler = onError
            cancel()
            errHandler?(error.localizedDescription)
        }
    }

    private var authSessions: [UUID: IdentityAuthSession] = [:]

    var activeAuthSessionCount: Int { authSessions.count }

    // MARK: - Notifications State
    let notificationSink: any ExtensionNotificationSink
    private(set) var activeNotifications: [UUID: [String: ExtensionNotificationRecord]] = [:]
    private var shimEventPorts: [UUID: [ObjectIdentifier: WKWebExtension.MessagePort]] = [:]

    var recordingNotificationSink: RecordingExtensionNotificationSink? {
        notificationSink as? RecordingExtensionNotificationSink
    }

    init(manager: ExtensionManager) {
        self.manager = manager
        self.notificationSink = manager.isTesting ? RecordingExtensionNotificationSink() : SystemExtensionNotificationSink()
        ExtensionNotificationRouting.bridges.append(WeakShimBridge(self))
    }

    // MARK: - Lifecycle & Cleanup

    func tearDown(extensionID: UUID) {
        sidePanelStates.removeValue(forKey: extensionID)
        dismissSidePanels(for: extensionID)

        let offscreenKeys = offscreenSessions.compactMap { key, session in
            session.recordID == extensionID ? key : nil
        }
        for key in offscreenKeys {
            if let session = offscreenSessions.removeValue(forKey: key) {
                session.cancelPending(withError: "Extension unloaded.")
                session.webView.stopLoading()
                session.webView.navigationDelegate = nil
            }
        }

        let matchingAuth = authSessions.values.filter { $0.recordID == extensionID }
        for session in matchingAuth {
            authSessions.removeValue(forKey: session.id)
            session.complete(.failure(Self.shimError("Extension unloaded.")))
        }

        activeNotifications.removeValue(forKey: extensionID)
        notificationSink.clearAll(extensionID: extensionID)

        if let ports = shimEventPorts.removeValue(forKey: extensionID) {
            for port in ports.values where !port.isDisconnected {
                port.disconnect()
            }
        }
    }

    func shutDown() {
        let allIDs = Set(sidePanelStates.keys)
            .union(offscreenSessions.values.map(\.recordID))
            .union(authSessions.values.map(\.recordID))
            .union(activeNotifications.keys)
            .union(shimEventPorts.keys)
        for id in allIDs {
            tearDown(extensionID: id)
        }
        for browser in AereAppController.shared.browserControllers where browser.activeExtensionSidePanelID != nil {
            browser.dismissExtensionSidePanel()
        }
    }

    private func dismissSidePanels(for extensionID: UUID) {
        for browser in AereAppController.shared.browserControllers where browser.activeExtensionSidePanelID == extensionID {
            browser.dismissExtensionSidePanel()
        }
    }

    // MARK: - Action Integration

    func shouldOpenSidePanelOnActionClick(for extensionID: UUID) -> Bool {
        sidePanelStates[extensionID]?.openPanelOnActionClick ?? false
    }

    func openSidePanelFromAction(for extensionID: UUID, context: WKWebExtensionContext, in browser: BrowserWindowController) {
        guard let record = manager?.workspace?.extensions.record(extensionID), record.isEnabled else { return }
        _ = openSidePanel(
            record: record,
            context: context,
            controller: context.webExtensionController,
            tabId: nil,
            explicitBrowser: browser
        )
    }

    // MARK: - Message Dispatch

    func handleMessage(_ message: Any, controller: WKWebExtensionController,
                       context: WKWebExtensionContext,
                       replyHandler: @escaping (Any?, (any Error)?) -> Void) {
        guard let manager,
              let recordID = UUID(uuidString: context.uniqueIdentifier),
              let record = manager.workspace?.extensions.record(recordID),
              record.isEnabled else {
            replyHandler(nil, Self.shimError("Extension context is not active."))
            return
        }
        guard let dict = message as? [String: Any],
              let api = dict["api"] as? String,
              let method = dict["method"] as? String else {
            replyHandler(nil, Self.shimError("Malformed shim message."))
            return
        }
        let args = dict["args"] as? [Any] ?? []

        let folder = manager.root.appendingPathComponent(record.directory, isDirectory: true)
        let metadata = ExtensionManifestNormalizer.readMetadata(in: folder)
        guard isAPIAuthorized(api, record: record, metadata: metadata) else {
            replyHandler(nil, Self.shimError("Permission denied for \(api).\(method)."))
            return
        }

        switch api {
        case "sidePanel":
            handleSidePanel(method: method, args: args, record: record, controller: controller,
                            context: context, replyHandler: replyHandler)
        case "offscreen":
            handleOffscreen(method: method, args: args, record: record, context: context, replyHandler: replyHandler)
        case "identity":
            handleIdentity(method: method, args: args, record: record, context: context, replyHandler: replyHandler)
        case "notifications":
            handleNotifications(method: method, args: args, record: record, replyHandler: replyHandler)
        default:
            replyHandler(nil, Self.shimError("Unsupported shim API: \(api)"))
        }
    }

    func handleConnect(port: WKWebExtension.MessagePort,
                       context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        guard let manager,
              let recordID = UUID(uuidString: context.uniqueIdentifier),
              let record = manager.workspace?.extensions.record(recordID),
              record.isEnabled else {
            completionHandler(Self.shimError("Extension context is not active."))
            return
        }
        let folder = manager.root.appendingPathComponent(record.directory, isDirectory: true)
        let metadata = ExtensionManifestNormalizer.readMetadata(in: folder)
        guard let metadata, !metadata.shimmedAPIs.isEmpty else {
            completionHandler(Self.shimError("No shimmed APIs authorized for this extension."))
            return
        }

        let portKey = ObjectIdentifier(port)
        var ports = shimEventPorts[recordID] ?? [:]
        ports[portKey] = port
        shimEventPorts[recordID] = ports

        port.disconnectHandler = { [weak self] _ in
            self?.shimEventPorts[recordID]?.removeValue(forKey: portKey)
        }
        completionHandler(nil)
    }

    private func isAPIAuthorized(_ api: String, record: ExtensionRecord, metadata: AereExtensionMetadata?) -> Bool {
        guard ExtensionManifestNormalizer.supportedShimAPIs.contains(api) else { return false }
        if record.deniedPermissions.contains(api) { return false }
        if let metadata, !metadata.declaredNativeMessaging, record.deniedPermissions.contains("nativeMessaging") {
            return false
        }
        if metadata?.shimmedAPIs.contains(api) == true {
            return true
        }
        if api == "sidePanel", record.sidePanelPath != nil {
            return true
        }
        return false
    }

    // MARK: - sidePanel

    private func handleSidePanel(method: String, args: [Any], record: ExtensionRecord,
                                 controller: WKWebExtensionController, context: WKWebExtensionContext,
                                 replyHandler: @escaping (Any?, (any Error)?) -> Void) {
        let options = args.first as? [String: Any] ?? [:]
        switch method {
        case "open":
            let tabId = Self.intValue(options["tabId"])
            let windowId = Self.intValue(options["windowId"])
            var explicitBrowser: BrowserWindowController?
            if windowId != nil, let manager {
                explicitBrowser = manager.browserWindows(for: controller).first
            }
            if let errorMessage = openSidePanel(
                record: record,
                context: context,
                controller: controller,
                tabId: tabId,
                explicitBrowser: explicitBrowser
            ) {
                replyHandler(["__aereShimError": errorMessage], nil)
            } else {
                replyHandler([:], nil)
            }

        case "setOptions":
            var state = sidePanelStates[record.id] ?? SidePanelState()
            let tabId = Self.intValue(options["tabId"])
            if let rawPathValue = options["path"], !(rawPathValue is NSNull) {
                guard let rawPath = rawPathValue as? String,
                      let sanitized = ExtensionManifestNormalizer.sanitizedRelativePath(rawPath) else {
                    replyHandler(["__aereShimError": "Invalid side panel path."], nil)
                    return
                }
                if let tabId {
                    state.tabPaths[tabId] = sanitized
                } else {
                    state.defaultPath = sanitized
                }
            }
            if let enabled = options["enabled"] as? Bool {
                if let tabId {
                    state.tabEnabled[tabId] = enabled
                } else {
                    state.defaultEnabled = enabled
                }
            }
            sidePanelStates[record.id] = state
            replyHandler([:], nil)

        case "getOptions":
            let state = sidePanelStates[record.id] ?? SidePanelState()
            let tabId = Self.intValue(options["tabId"])
            let resolvedPath: String?
            if let tabId, let tabPath = state.tabPaths[tabId] {
                resolvedPath = tabPath ?? state.defaultPath ?? record.sidePanelPath
            } else {
                resolvedPath = state.defaultPath ?? record.sidePanelPath
            }
            let enabled = tabId.flatMap { state.tabEnabled[$0] } ?? state.defaultEnabled
            var result: [String: Any] = ["enabled": enabled]
            if let resolvedPath {
                result["path"] = resolvedPath
            }
            replyHandler(["__aereShimResult": result], nil)

        case "setPanelBehavior":
            var state = sidePanelStates[record.id] ?? SidePanelState()
            if let openOnClick = options["openPanelOnActionClick"] as? Bool {
                state.openPanelOnActionClick = openOnClick
            }
            sidePanelStates[record.id] = state
            replyHandler([:], nil)

        case "getPanelBehavior":
            let state = sidePanelStates[record.id] ?? SidePanelState()
            replyHandler(["__aereShimResult": ["openPanelOnActionClick": state.openPanelOnActionClick]], nil)

        default:
            replyHandler(["__aereShimError": "Unsupported sidePanel method: \(method)"], nil)
        }
    }

    private func openSidePanel(record: ExtensionRecord, context: WKWebExtensionContext,
                               controller: WKWebExtensionController?, tabId: Int?,
                               explicitBrowser: BrowserWindowController?) -> String? {
        guard let manager else { return "Extension manager unavailable." }
        let state = sidePanelStates[record.id] ?? SidePanelState()
        let enabled = tabId.flatMap { state.tabEnabled[$0] } ?? state.defaultEnabled
        guard enabled else {
            return "Side panel is disabled."
        }
        let resolvedPath: String?
        if let tabId, let tabPath = state.tabPaths[tabId] {
            resolvedPath = tabPath ?? state.defaultPath ?? record.sidePanelPath
        } else {
            resolvedPath = state.defaultPath ?? record.sidePanelPath
        }
        guard let path = resolvedPath, let sanitized = ExtensionManifestNormalizer.sanitizedRelativePath(path) else {
            return "No side panel path configured."
        }
        guard let url = URL(string: sanitized, relativeTo: context.baseURL)?.absoluteURL,
              url.scheme?.lowercased() == context.baseURL.scheme?.lowercased(),
              url.host?.lowercased() == context.baseURL.host?.lowercased() else {
            return "Side panel URL escapes extension origin."
        }
        let targetBrowser: BrowserWindowController?
        if let explicitBrowser {
            targetBrowser = explicitBrowser
        } else if let controller {
            targetBrowser = manager.browserWindows(for: controller).first { $0.window?.isMainWindow == true }
                ?? manager.browserWindows(for: controller).first
        } else {
            targetBrowser = nil
        }
        guard let browser = targetBrowser else {
            return "No browser window available for side panel."
        }
        guard let webViewConfig = context.webViewConfiguration else {
            return "Extension web view configuration unavailable."
        }
        let webView = WKWebView(frame: .zero, configuration: webViewConfig)
        if manager.isTesting {
            WebKitTab.ignoreWindowOcclusion(webView)
        }
        webView.load(URLRequest(url: url))
        browser.presentExtensionSidePanel(webView: webView, title: record.name, extensionID: record.id)
        return nil
    }

    // MARK: - offscreen

    private func handleOffscreen(method: String, args: [Any], record: ExtensionRecord,
                                 context: WKWebExtensionContext,
                                 replyHandler: @escaping (Any?, (any Error)?) -> Void) {
        let contextKey = ObjectIdentifier(context)
        switch method {
        case "createDocument":
            guard offscreenSessions[contextKey] == nil else {
                replyHandler(["__aereShimError": "Only a single offscreen document may be created."], nil)
                return
            }
            let params = args.first as? [String: Any] ?? [:]
            guard let rawURL = params["url"] as? String, !rawURL.isEmpty else {
                replyHandler(["__aereShimError": "Offscreen document url is required."], nil)
                return
            }
            let reasons = (params["reasons"] as? [Any])?.compactMap { $0 as? String } ?? []
            let justification = (params["justification"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !reasons.isEmpty else {
                replyHandler(["__aereShimError": "Offscreen document requires at least one reason."], nil)
                return
            }
            guard !justification.isEmpty else {
                replyHandler(["__aereShimError": "Offscreen document requires a justification."], nil)
                return
            }
            guard let targetURL = Self.resolveExtensionURL(rawURL, baseURL: context.baseURL) else {
                replyHandler(["__aereShimError": "Invalid offscreen document url."], nil)
                return
            }
            guard let webViewConfig = context.webViewConfiguration else {
                replyHandler(["__aereShimError": "Extension web view configuration unavailable."], nil)
                return
            }

            let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1, height: 1), configuration: webViewConfig)
            WebKitTab.ignoreWindowOcclusion(webView)

            let delegate = OffscreenNavigationDelegate { [weak self] errorMessage in
                MainActor.assumeIsolated {
                    if let errorMessage {
                        if let failed = self?.offscreenSessions.removeValue(forKey: contextKey) {
                            failed.timeoutTask?.cancel()
                            failed.webView.stopLoading()
                            failed.webView.navigationDelegate = nil
                        }
                        replyHandler(["__aereShimError": errorMessage], nil)
                    } else {
                        if let active = self?.offscreenSessions[contextKey] {
                            active.timeoutTask?.cancel()
                            active.timeoutTask = nil
                        }
                        replyHandler([:], nil)
                    }
                }
            }
            let session = OffscreenSession(recordID: record.id, webView: webView, delegate: delegate)
            offscreenSessions[contextKey] = session
            webView.navigationDelegate = delegate

            session.timeoutTask = Task { [weak self, weak session] in
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled, let self, let session,
                      self.offscreenSessions[contextKey] === session else { return }
                self.offscreenSessions.removeValue(forKey: contextKey)
                session.webView.stopLoading()
                session.webView.navigationDelegate = nil
                session.delegate.finish(errorMessage: "Timed out loading offscreen document.")
            }

            webView.load(URLRequest(url: targetURL))

        case "closeDocument":
            guard let session = offscreenSessions.removeValue(forKey: contextKey) else {
                replyHandler(["__aereShimError": "No current offscreen document."], nil)
                return
            }
            session.cancelPending(withError: "Offscreen document closed before finishing load.")
            session.webView.stopLoading()
            session.webView.navigationDelegate = nil
            replyHandler([:], nil)

        case "hasDocument":
            replyHandler(["__aereShimResult": offscreenSessions[contextKey] != nil], nil)

        default:
            replyHandler(["__aereShimError": "Unsupported offscreen method: \(method)"], nil)
        }
    }

    // MARK: - identity

    static func isAllowedAuthURL(_ url: URL, isTesting: Bool) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            return false
        }
        if scheme == "https" { return true }
        return isTesting && scheme == "http" && ChromeWebStore.isLoopback(host)
    }

    static func isAllowedAuthNavigation(to url: URL, from initialURL: URL, isTesting: Bool) -> Bool {
        guard ChromeWebStore.isAllowedRedirect(to: url, from: initialURL) else { return false }
        let scheme = url.scheme?.lowercased()
        if scheme == "https" { return true }
        return isTesting && scheme == "http" && (url.host.map(ChromeWebStore.isLoopback) == true)
    }

    static func matchesCallbackPrefix(_ url: URL, prefixes: [String]) -> Bool {
        guard let candidate = URLComponents(url: url, resolvingAgainstBaseURL: false),
              candidate.user == nil,
              candidate.password == nil,
              let cScheme = candidate.scheme?.lowercased(),
              let cHost = candidate.host?.lowercased(),
              !cHost.isEmpty else {
            return false
        }
        let cPort = effectivePort(scheme: cScheme, port: candidate.port)
        let cPath = candidate.path

        for prefixString in prefixes {
            guard let prefixURL = URL(string: prefixString),
                  let prefix = URLComponents(url: prefixURL, resolvingAgainstBaseURL: false),
                  prefix.user == nil,
                  prefix.password == nil,
                  let pScheme = prefix.scheme?.lowercased(),
                  let pHost = prefix.host?.lowercased(),
                  !pHost.isEmpty else {
                continue
            }
            guard cScheme == pScheme,
                  cHost == pHost,
                  cPort == effectivePort(scheme: pScheme, port: prefix.port) else {
                continue
            }
            let pPath = prefix.path
            if pPath.isEmpty || pPath == "/" {
                if cPath.isEmpty || cPath.hasPrefix("/") {
                    return true
                }
            } else if pPath.hasSuffix("/") {
                if cPath.hasPrefix(pPath) {
                    return true
                }
            } else if cPath == pPath || cPath.hasPrefix(pPath + "/") {
                return true
            }
        }
        return false
    }

    static func allowedCallbackPrefixes(for authURL: URL, baseHost: String?, uniqueIdentifier: String, isTesting: Bool) -> [String] {
        var prefixes: [String] = []
        if let baseHost {
            let safeHost = sanitizedIdentityID(baseHost)
            if !safeHost.isEmpty {
                prefixes.append("https://\(safeHost).chromiumapp.org/")
            }
        }
        let safeUnique = sanitizedIdentityID(uniqueIdentifier)
        if !safeUnique.isEmpty {
            let uniquePrefix = "https://\(safeUnique).chromiumapp.org/"
            if !prefixes.contains(uniquePrefix) {
                prefixes.append(uniquePrefix)
            }
        }

        let authIsLoopbackHTTP = authURL.scheme?.lowercased() == "http"
            && (authURL.host.map(ChromeWebStore.isLoopback) == true)
        if isTesting,
           authIsLoopbackHTTP,
           let components = URLComponents(url: authURL, resolvingAgainstBaseURL: false),
           let redirectString = components.queryItems?.first(where: { $0.name == "redirect_uri" })?.value,
           let redirectURL = URL(string: redirectString),
           redirectURL.scheme?.lowercased() == "http",
           redirectURL.host.map(ChromeWebStore.isLoopback) == true,
           let normalizedPrefix = callbackPrefix(for: redirectURL),
           !prefixes.contains(normalizedPrefix) {
            prefixes.append(normalizedPrefix)
        }
        return prefixes
    }

    private static func effectivePort(scheme: String, port: Int?) -> Int? {
        if let port { return port }
        switch scheme {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }

    private func handleIdentity(method: String, args: [Any], record: ExtensionRecord,
                                context: WKWebExtensionContext,
                                replyHandler: @escaping (Any?, (any Error)?) -> Void) {
        guard method == "launchWebAuthFlow" else {
            replyHandler(["__aereShimError": "Unsupported identity method: \(method)"], nil)
            return
        }
        guard let manager else {
            replyHandler(["__aereShimError": "Extension manager unavailable."], nil)
            return
        }
        let details = args.first as? [String: Any] ?? [:]
        guard let urlString = details["url"] as? String,
              let authURL = URL(string: urlString),
              Self.isAllowedAuthURL(authURL, isTesting: manager.isTesting) else {
            replyHandler(["__aereShimError": "Invalid launchWebAuthFlow URL."], nil)
            return
        }
        let interactive = (details["interactive"] as? Bool) ?? false

        let prefixes = Self.allowedCallbackPrefixes(
            for: authURL,
            baseHost: context.baseURL.host,
            uniqueIdentifier: context.uniqueIdentifier,
            isTesting: manager.isTesting
        )

        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore.nonPersistent()
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 480, height: 640), configuration: config)
        WebKitTab.ignoreWindowOcclusion(webView)

        let window: NSWindow?
        if !manager.isTesting && interactive {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 480, height: 640),
                styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.title = "\(record.name) Sign In"
            panel.isFloatingPanel = true
            panel.becomesKeyOnlyIfNeeded = true
            panel.contentView = webView
            panel.center()
            panel.orderFront(nil)
            window = panel
        } else {
            window = nil
        }

        let delegate = IdentityAuthDelegate(
            initialAuthURL: authURL,
            isTesting: manager.isTesting,
            allowedPrefixes: prefixes
        )
        let session = IdentityAuthSession(recordID: record.id, webView: webView, window: window, delegate: delegate)
        let sessionID = session.id
        delegate.setHandlers(
            onRedirect: { [weak self, weak session] callbackURL in
                MainActor.assumeIsolated {
                    guard let session else { return }
                    self?.authSessions.removeValue(forKey: session.id)
                    session.complete(.success(callbackURL))
                }
            },
            onError: { [weak self, weak session] message in
                MainActor.assumeIsolated {
                    guard let session else { return }
                    self?.authSessions.removeValue(forKey: session.id)
                    session.complete(.failure(Self.shimError(message)))
                }
            }
        )
        session.onFinish = { [weak self] result in
            self?.authSessions.removeValue(forKey: sessionID)
            switch result {
            case .success(let callbackURL):
                replyHandler(["__aereShimResult": callbackURL], nil)
            case .failure(let error):
                replyHandler(["__aereShimError": error.localizedDescription], nil)
            }
        }
        window?.delegate = session
        webView.navigationDelegate = delegate
        authSessions[session.id] = session

        let timeout = authFlowTimeout
        session.timeoutTask = Task { [weak self, weak session] in
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled, let self, let session,
                  self.authSessions[session.id] === session else { return }
            self.authSessions.removeValue(forKey: session.id)
            session.complete(.failure(Self.shimError("Authorization flow timed out.")))
        }

        webView.load(URLRequest(url: authURL))
    }

    // MARK: - notifications

    static let maxActiveNotificationsPerExtension = 200
    static let maxNotificationIDLength = 256
    static let maxNotificationTitleLength = 256
    static let maxNotificationMessageLength = 2048
    static let maxNotificationTypeLength = 64
    static let maxNotificationIconURLLength = 2048

    private func handleNotifications(method: String, args: [Any], record: ExtensionRecord,
                                     replyHandler: @escaping (Any?, (any Error)?) -> Void) {
        switch method {
        case "create":
            let rawExplicitID = (args.first as? String).map {
                Self.sanitizeNotificationText($0, maxLength: Self.maxNotificationIDLength)
            }?.trimmingCharacters(in: .whitespacesAndNewlines)
            let notificationID = (rawExplicitID?.isEmpty == false) ? rawExplicitID! : UUID().uuidString
            var map = activeNotifications[record.id] ?? [:]
            if map[notificationID] == nil, map.count >= Self.maxActiveNotificationsPerExtension {
                replyHandler(["__aereShimError": "Maximum active notifications limit reached."], nil)
                return
            }
            let options = (args.count > 1 ? args[1] as? [String: Any] : nil) ?? [:]
            let now = Date()
            let title = Self.sanitizeNotificationText(options["title"] as? String ?? "", maxLength: Self.maxNotificationTitleLength)
            let message = Self.sanitizeNotificationText(options["message"] as? String ?? "", maxLength: Self.maxNotificationMessageLength)
            let rawType = Self.sanitizeNotificationText(options["type"] as? String ?? "basic", maxLength: Self.maxNotificationTypeLength)
            let type = rawType.isEmpty ? "basic" : rawType
            let iconUrl = (options["iconUrl"] as? String).map {
                Self.sanitizeNotificationText($0, maxLength: Self.maxNotificationIconURLLength)
            }
            let item = ExtensionNotificationRecord(
                extensionID: record.id,
                notificationID: notificationID,
                title: title,
                message: message,
                type: type,
                iconUrl: iconUrl,
                createdAt: now,
                updatedAt: now
            )
            map[notificationID] = item
            activeNotifications[record.id] = map
            notificationSink.deliver(item)
            replyHandler(["__aereShimResult": notificationID], nil)

        case "update":
            guard let rawID = args.first as? String, !rawID.isEmpty else {
                replyHandler(["__aereShimResult": false], nil)
                return
            }
            let notificationID = Self.sanitizeNotificationText(rawID, maxLength: Self.maxNotificationIDLength)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            var map = activeNotifications[record.id] ?? [:]
            guard !notificationID.isEmpty, var existing = map[notificationID] else {
                replyHandler(["__aereShimResult": false], nil)
                return
            }
            let options = (args.count > 1 ? args[1] as? [String: Any] : nil) ?? [:]
            if let title = options["title"] as? String {
                existing.title = Self.sanitizeNotificationText(title, maxLength: Self.maxNotificationTitleLength)
            }
            if let message = options["message"] as? String {
                existing.message = Self.sanitizeNotificationText(message, maxLength: Self.maxNotificationMessageLength)
            }
            if let type = options["type"] as? String {
                let cleaned = Self.sanitizeNotificationText(type, maxLength: Self.maxNotificationTypeLength)
                if !cleaned.isEmpty { existing.type = cleaned }
            }
            if let iconUrl = options["iconUrl"] as? String {
                existing.iconUrl = Self.sanitizeNotificationText(iconUrl, maxLength: Self.maxNotificationIconURLLength)
            }
            existing.updatedAt = Date()
            map[notificationID] = existing
            activeNotifications[record.id] = map
            notificationSink.update(existing)
            replyHandler(["__aereShimResult": true], nil)

        case "clear":
            guard let notificationID = args.first as? String, !notificationID.isEmpty else {
                replyHandler(["__aereShimResult": false], nil)
                return
            }
            var map = activeNotifications[record.id] ?? [:]
            let existed = map.removeValue(forKey: notificationID) != nil
            activeNotifications[record.id] = map
            if existed {
                notificationSink.clear(extensionID: record.id, notificationID: notificationID)
            }
            replyHandler(["__aereShimResult": existed], nil)

        case "getAll":
            let map = activeNotifications[record.id] ?? [:]
            var result: [String: Bool] = [:]
            for key in map.keys {
                result[key] = true
            }
            replyHandler(["__aereShimResult": result], nil)

        default:
            replyHandler(["__aereShimError": "Unsupported notifications method: \(method)"], nil)
        }
    }

    func notifications(for extensionID: UUID) -> [String: ExtensionNotificationRecord] {
        activeNotifications[extensionID] ?? [:]
    }

    /// A click on a notification this bridge posted: `notifications.onClicked` in the extension. False when the
    /// notification isn't one of the extension's live notifications (cleared, extension removed, earlier launch).
    @discardableResult
    func notificationClicked(extensionID: UUID, notificationID: String) -> Bool {
        guard activeNotifications[extensionID]?[notificationID] != nil else { return false }
        dispatchShimEvent(
            extensionID: extensionID,
            payload: ["event": "notifications.onClicked", "notificationId": notificationID]
        )
        return true
    }

    func simulateNotificationClose(extensionID: UUID, notificationID: String, byUser: Bool = true) {
        if var map = activeNotifications[extensionID], map.removeValue(forKey: notificationID) != nil {
            activeNotifications[extensionID] = map
            notificationSink.clear(extensionID: extensionID, notificationID: notificationID)
        }
        dispatchShimEvent(
            extensionID: extensionID,
            payload: ["event": "notifications.onClosed", "notificationId": notificationID, "byUser": byUser]
        )
    }

    private func dispatchShimEvent(extensionID: UUID, payload: [String: Any]) {
        guard let ports = shimEventPorts[extensionID] else { return }
        for port in ports.values where !port.isDisconnected {
            port.sendMessage(payload, completionHandler: nil)
        }
    }

    // MARK: - Helpers

    private static func shimError(_ message: String) -> NSError {
        NSError(domain: "AereExtensionShim", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let intVal = value as? Int { return intVal }
        if let numVal = value as? NSNumber { return numVal.intValue }
        return nil
    }

    private static func resolveExtensionURL(_ raw: String, baseURL: URL) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("webkit-extension://"),
           let parsed = URL(string: trimmed),
           parsed.scheme?.lowercased() == baseURL.scheme?.lowercased(),
           let parsedHost = parsed.host?.lowercased(),
           parsedHost == baseURL.host?.lowercased() {
            let prefix = "webkit-extension://\(parsedHost)/"
            guard trimmed.lowercased().hasPrefix(prefix) else { return nil }
            let rawRelative = String(trimmed.dropFirst(prefix.count))
            guard let sanitized = ExtensionManifestNormalizer.sanitizedRelativePath(rawRelative),
                  let resolved = URL(string: sanitized, relativeTo: baseURL)?.absoluteURL,
                  resolved.scheme?.lowercased() == baseURL.scheme?.lowercased(),
                  resolved.host?.lowercased() == baseURL.host?.lowercased() else {
                return nil
            }
            return resolved
        }
        guard let rel = ExtensionManifestNormalizer.sanitizedRelativePath(trimmed),
              let resolved = URL(string: rel, relativeTo: baseURL)?.absoluteURL,
              resolved.scheme?.lowercased() == baseURL.scheme?.lowercased(),
              resolved.host?.lowercased() == baseURL.host?.lowercased() else {
            return nil
        }
        return resolved
    }

    private static func sanitizeNotificationText(_ text: String, maxLength: Int) -> String {
        let filteredScalars = text.unicodeScalars.filter { scalar in
            let v = scalar.value
            if v < 0x20 || (v >= 0x7F && v <= 0x9F) { return false }
            if v == 0x061C || v == 0x200E || v == 0x200F { return false }
            if (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v) { return false }
            return true
        }
        let cleaned = String(String.UnicodeScalarView(filteredScalars))
        if cleaned.count <= maxLength { return cleaned }
        return String(cleaned.prefix(maxLength))
    }

    private static func sanitizedIdentityID(_ raw: String) -> String {
        let filtered = raw.lowercased().filter { char in
            (char >= "a" && char <= "z") || (char >= "0" && char <= "9") || char == "-"
        }
        return filtered
    }

    private static func callbackPrefix(for url: URL) -> String? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.query = nil
        components.fragment = nil
        return components.string
    }
}


// MARK: - Notification clicks (#936)

final class WeakShimBridge {
    weak var bridge: ExtensionShimBridge?
    init(_ bridge: ExtensionShimBridge) { self.bridge = bridge }
}

/// Routes a clicked system notification to the extension that posted it. `SystemNotificationSink` (the app's one
/// `UNUserNotificationCenter` delegate) asks this first; it returns false for anything that isn't an extension's
/// notification, which then goes to the website-notification path as before.
enum ExtensionNotificationRouting {
    static var bridges: [WeakShimBridge] = []

    @discardableResult
    static func activate(userInfo: [String: String]) -> Bool {
        // The extension key marks the notification as an extension's: whatever else is wrong with it (malformed id,
        // no notification id), it is consumed here and never handed to the website path.
        guard let rawExtensionID = userInfo[SystemExtensionNotificationSink.extensionKey] else { return false }
        guard let extensionID = UUID(uuidString: rawExtensionID),
              let notificationID = userInfo[SystemExtensionNotificationSink.notificationKey] else { return true }
        bridges.removeAll { $0.bridge == nil }
        for entry in bridges {
            if entry.bridge?.notificationClicked(extensionID: extensionID, notificationID: notificationID) == true {
                return true
            }
        }
        // An extension notification whose extension or notification is gone: consumed, nothing to do.
        return true
    }
}

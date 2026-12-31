//
//  ExtensionManager.swift
//  Aere Browser
//
//  (M6, F4.4) The WebKit side of web extensions:
//    • one WKWebExtensionController per persistent profile, created on first use and handed to every web view
//      of that profile at creation (`configuration.webExtensionController`, set by WebContentServices).
//    • (M9) incognito windows share one private controller (`nonPersistent()` configuration and data store, so
//      nothing an extension stores there outlives the private session). It holds a second context for every
//      enabled extension whose "Allow in Private Windows" is on, with `hasAccessToPrivateData` set — WebKit only
//      injects content scripts into ephemeral (private) web views for contexts that have it. Extensions that
//      aren't allowed have no context there: no toolbar button, popup or content script in incognito. The
//      private controller goes away with the last incognito window.
//    • one WKWebExtensionContext per installed, enabled extension; its unique identifier is the record id and
//      (fix round 2026-12-08, #934) its base URL is `webkit-extension://<record id>/`, set before loading. Setting
//      only the identifier left WebKit's default base URL, a new random host on every load, so an extension's
//      origin (its pages' localStorage, IndexedDB, cookies) changed at every launch and every off/on.
//    • installs: ExtensionPackage unpacks off the main actor, `WKWebExtension(resourceBaseURL:)` parses, the
//      permission card asks once, the answers go to the registry (and the store) and onto the context.
//    • the toolbar action: `performAction(for:)` with the selected tab; WebKit then asks this delegate to
//      present the popup, which becomes an in-window card hosting `action.popupWebView`.
//  Extension code runs only inside WebKit's extension and web-content processes, never in the app.
//
//  Under tests the controllers use `nonPersistentConfiguration()` (WebKit keeps extension storage in memory, not
//  in ~/Library) and the unpacked files live in the isolated test root.
//

import AppKit
import Foundation
import WebKit

@MainActor
final class ExtensionManager: NSObject, WKWebExtensionControllerDelegate {
    static let didChangeNotification = Notification.Name("AereExtensionsDidChange")

    let engine: WebKitTabEngine
    private(set) weak var workspace: Workspace?
    /// `<storage root>/Extensions`.
    let root: URL
    let isTesting: Bool

    private var controllers: [UUID: WKWebExtensionController] = [:]
    private var controllerProfiles: [ObjectIdentifier: UUID] = [:]
    /// Loaded contexts by extension record id.
    private(set) var contexts: [UUID: WKWebExtensionContext] = [:]
    /// (M9) The incognito windows' controller (nil until an incognito web view needs it) and its contexts.
    private(set) var privateController: WKWebExtensionController?
    private(set) var privateContexts: [UUID: WKWebExtensionContext] = [:]
    /// The last install / load problem (the manager card's banner), nil after a clean install.
    private(set) var lastError: String?
    /// Installs and loads in flight (tests wait for 0).
    private(set) var pendingOperations = 0
    var isIdle: Bool { pendingOperations == 0 }
    /// Test hook: what the Load button would pick (tests never see an NSOpenPanel).
    var sourceResponder: (() -> URL?)?
    /// Test hook: allows `controller(for:)` to use persistent storage by profile `dataStoreID` in tests that
    /// verify `chrome.storage.local` across upgrades/relaunches (test cleans up in teardown).
    static var usesPersistentStorageForTesting = false
    /// Background & manual extension updater (Omaha XML + AMO API).
    private(set) var updater: ExtensionUpdater!
    /// Native Swift bridge for `_aere_shim.js` (`sidePanel`, `offscreen`, `identity`, `notifications`).
    private(set) lazy var shimBridge = ExtensionShimBridge(manager: self)
    /// Permission-gated macOS NativeMessagingHosts stdio bridge.
    private(set) lazy var nativeMessagingBridge = NativeMessagingHostBridge(manager: self)
    /// Directories searched for `<host>.json` NativeMessagingHosts manifests.
    /// Defaults to `[]` under tests unless explicitly overridden by a test fixture.
    var nativeMessagingHostsDirectories: [URL]

    /// (#935) The app's host folders: its own (`<Application Support>/<storage folder>/NativeMessagingHosts`, so
    /// Dev and Release don't share one), then Chrome's user and system folders (hosts registered for Chrome
    /// extensions; they only ever match an extension whose Chrome id is proven, #931).
    nonisolated static func defaultNativeMessagingHostsDirectories(applicationSupport: URL?,
                                                                  storageFolderName: String) -> [URL] {
        var dirs: [URL] = []
        if let applicationSupport {
            dirs.append(applicationSupport.appendingPathComponent(storageFolderName, isDirectory: true)
                .appendingPathComponent("NativeMessagingHosts", isDirectory: true))
            dirs.append(applicationSupport.appendingPathComponent("Google/Chrome/NativeMessagingHosts", isDirectory: true))
        }
        dirs.append(URL(fileURLWithPath: "/Library/Google/Chrome/NativeMessagingHosts", isDirectory: true))
        return dirs
    }

    /// (Security audit 2026-12-12) What `tabs.create` / `tabs.update` / `windows.create` may load: never a local file
    /// (`WebKitTab.load` grants a file page read access to its whole folder, and an extension holding `<all_urls>` could
    /// then read it, e.g. `~/.ssh`; Chrome refuses file URLs unless the user allows file access) and never a
    /// `javascript:` address (script in a site the extension has no host access to). Nil (a blank tab) is fine.
    nonisolated static func isOpenableByExtension(_ url: URL?) -> Bool {
        guard let url else { return true }
        guard let scheme = url.scheme?.lowercased() else { return !url.isFileURL }
        return !url.isFileURL && scheme != "file" && scheme != "javascript" && !ArtifactAddress.isAere(url)
    }

    /// (SEC-W1) True for an address WebKit doesn't render (`smb:`, `ssh:`, an app's custom scheme): loading it would
    /// hand it to another app, which for an extension must always ask the person first.
    static func opensAnotherApp(_ url: URL?) -> Bool {
        guard let scheme = url?.scheme?.lowercased(), !scheme.isEmpty else { return false }
        return !WebKitTab.webSchemes.contains(scheme)
    }

    /// The base URL of an extension's contexts: stable per install (#934).
    nonisolated static func baseURL(for recordID: UUID) -> URL {
        URL(string: "webkit-extension://\(recordID.uuidString.lowercased())/")!
    }

    /// (#931) The Chrome extension id this extension has proven, or nil: a Chrome Web Store install (its .crx was
    /// checked against the id asked for), or a .crx file whose developer signature verified (Aere's marker, written
    /// at install, holds the id). A Gecko id, a manifest `key` or an AMO slug is never one.
    func verifiedChromeExtensionID(of record: ExtensionRecord) -> String? {
        guard let id = record.crxID, ChromeWebStore.isExtensionID(id) else { return nil }
        if record.sourceStore == "cws" { return id }
        let folder = root.appendingPathComponent(record.directory, isDirectory: true)
        return ExtensionPackage.verifiedID(in: folder) == id ? id : nil
    }

    init(engine: WebKitTabEngine, workspace: Workspace?, root: URL, isTesting: Bool) {
        self.engine = engine
        self.workspace = workspace
        self.root = root
        self.isTesting = isTesting
        if isTesting {
            self.nativeMessagingHostsDirectories = []
        } else {
            self.nativeMessagingHostsDirectories = Self.defaultNativeMessagingHostsDirectories(
                applicationSupport: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
                storageFolderName: AereBuildIdentity.current.storageFolderName)
        }
        storeDownloadTemplate = isTesting ? nil : ChromeWebStore.downloadTemplate
        amoMetadataTemplate = isTesting ? nil : FirefoxAMOStore.metadataTemplate
        omahaUpdateTemplate = isTesting ? nil : ChromeWebStore.updateCheckTemplate
        super.init()
        updater = ExtensionUpdater(manager: self, isTesting: isTesting)
        workspace?.extensions.onChange = { [weak self] change in self?.registryDidChange(change) }
        for record in workspace?.extensions.records ?? [] where record.isEnabled { load(record) }
        WebKitTab.extensionEvents = self
    }

    /// Unloads everything (session teardown), so no extension web view outlives the session.
    func shutDown() {
        updater?.shutDown()
        shimBridge.shutDown()
        nativeMessagingBridge.shutDown()
        for (id, context) in contexts {
            try? context.webExtensionController?.unload(context)
            contexts[id] = nil
        }
        controllers.removeAll()
        controllerProfiles.removeAll()
        endPrivateSession()
        openedTabs.removeAll()
        windowSnapshots.removeAll()
        openedWindows.removeAll()
        pendingProperties.removeAll()
        if WebKitTab.extensionEvents === self { WebKitTab.extensionEvents = nil }
    }

    func beginExternalOperation() {
        pendingOperations += 1
        postChange()
    }

    func endExternalOperation() {
        pendingOperations = max(0, pendingOperations - 1)
        postChange()
    }

    func checkForUpdates(profileID: UUID) {
        Task { [weak self] in
            _ = await self?.updater.checkForUpdates(profileID: profileID)
        }
    }

    // MARK: (M9) Private windows

    /// The incognito windows' controller, created (with every extension allowed in private windows) on first use.
    func privateExtensionController() -> WKWebExtensionController {
        if let privateController { return privateController }
        let configuration = WKWebExtensionController.Configuration.nonPersistent()
        configuration.defaultWebsiteDataStore = WKWebsiteDataStore.nonPersistent()
        let controller = WKWebExtensionController(configuration: configuration)
        controller.delegate = self
        privateController = controller
        for record in workspace?.extensions.records ?? [] where record.isEnabled && record.allowsPrivate {
            loadPrivate(record)
        }
        return controller
    }

    /// The last incognito window closed: unload the private contexts and drop their (in-memory) storage.
    func endPrivateSession() {
        for context in privateContexts.values { try? privateController?.unload(context) }
        privateContexts.removeAll()
        privateController = nil
    }

    func isLoadedPrivately(_ id: UUID) -> Bool { privateContexts[id]?.isLoaded == true }

    /// The extensions running in incognito windows, in install order (the incognito toolbar).
    func loadedPrivateRecords() -> [ExtensionRecord] {
        (workspace?.extensions.records ?? []).filter { $0.isEnabled && $0.allowsPrivate && isLoadedPrivately($0.id) }
    }

    private func loadPrivate(_ record: ExtensionRecord) {
        guard let controller = privateController, privateContexts[record.id] == nil else { return }
        startLoading(record, in: controller, isPrivate: true)
    }

    /// Loads `record` into `controller` (off the main actor), then adopts the tabs that already exist. The private
    /// variant also needs the extension switched on for private windows, and gives its context access to private data.
    private func startLoading(_ record: ExtensionRecord, in controller: WKWebExtensionController, isPrivate: Bool) {
        pendingOperations += 1
        let folder = root.appendingPathComponent(record.directory, isDirectory: true)
        Task { [weak self] in
            defer {
                self?.pendingOperations -= 1
                self?.postChange()
            }
            do {
                let webExtension = try await WKWebExtension(resourceBaseURL: folder)
                guard let self, let current = self.workspace?.extensions.record(record.id), current.isEnabled else { return }
                if isPrivate {
                    guard self.privateController === controller, current.allowsPrivate,
                          self.privateContexts[record.id] == nil else { return }
                } else if self.contexts[record.id] != nil {
                    return
                }
                let context = WKWebExtensionContext(for: webExtension)
                context.uniqueIdentifier = record.id.uuidString
                context.baseURL = Self.baseURL(for: record.id)
                if isPrivate { context.hasAccessToPrivateData = true }
                #if DEBUG
                context.isInspectable = true
                #endif
                self.apply(current, to: context)
                try controller.load(context)
                if isPrivate { self.privateContexts[record.id] = context } else { self.contexts[record.id] = context }
                self.adoptExistingTabs(of: controller)
            } catch {
                // (#1043) An extension removed while it loaded loses its files under the load: no banner for a
                // package that is gone.
                guard let self, self.workspace?.extensions.record(record.id) != nil else { return }
                self.lastError = "\(record.name): \(error.localizedDescription)"
            }
        }
    }

    private func unloadPrivate(_ id: UUID) {
        guard let context = privateContexts.removeValue(forKey: id) else { return }
        try? privateController?.unload(context)
    }

    /// Keeps the private context of `record` in line with its switches.
    private func syncPrivate(_ record: ExtensionRecord) {
        guard privateController != nil else { return }
        if record.isEnabled && record.allowsPrivate {
            if let context = privateContexts[record.id] { apply(record, to: context) } else { loadPrivate(record) }
        } else {
            unloadPrivate(record.id)
        }
    }

    // MARK: Controllers

    func controller(for profile: TabProfile) -> WKWebExtensionController? {
        // (M9) Every incognito web view gets the private controller (even with nothing allowed yet: a web view's
        // controller is fixed at creation, and switching an extension on later must reach open private tabs).
        guard !profile.isIncognito else { return privateExtensionController() }
        if let controller = controllers[profile.id] { return controller }
        let configuration: WKWebExtensionController.Configuration
        if (!isTesting || Self.usesPersistentStorageForTesting),
           let identifier = profile.dataStoreID, identifier != WebKitTabEngine.zeroUUID {
            configuration = WKWebExtensionController.Configuration(identifier: identifier)
            configuration.defaultWebsiteDataStore = engine.dataStore(for: profile)
        } else {
            configuration = WKWebExtensionController.Configuration.nonPersistent()
            configuration.defaultWebsiteDataStore = WKWebsiteDataStore.nonPersistent()
        }
        let controller = WKWebExtensionController(configuration: configuration)
        controller.delegate = self
        controllers[profile.id] = controller
        controllerProfiles[ObjectIdentifier(controller)] = profile.id
        return controller
    }

    private func tabProfile(_ profileID: UUID) -> TabProfile? {
        workspace?.profile(profileID)?.tabProfile
    }

    func isLoaded(_ id: UUID) -> Bool { contexts[id]?.isLoaded == true }

    /// The enabled, loaded extensions of a profile in install order (the toolbar).
    func loadedRecords(for profileID: UUID) -> [ExtensionRecord] {
        (workspace?.extensions.records(for: profileID) ?? []).filter { $0.isEnabled && isLoaded($0.id) }
    }

    func context(for id: UUID) -> WKWebExtensionContext? { contexts[id] }

    /// (M15b) The toolbar button for `tab` (the window's selected tab): the action's icon (else the extension's),
    /// its title (else the extension's name), badge text, unread state and whether it is enabled. Actions can set
    /// all of these per tab (`chrome.action.setBadgeText({tabId, text})`).
    func toolbarEntry(for id: UUID, name: String, tab: WebKitTab?, inPrivate: Bool = false) -> ExtensionToolbarEntry {
        guard let context = inPrivate ? privateContexts[id] : contexts[id] else {
            return ExtensionToolbarEntry(id: id, name: name)
        }
        let size = CGSize(width: 18, height: 18)
        let action = context.action(for: tab)
        // (M15b QA) Label and badge are the extension's text: one line, no bidi or control characters (#347).
        let label = PageText.singleLine(action?.label ?? "", limit: 200)
        return ExtensionToolbarEntry(id: id, name: label.isEmpty ? name : label,
                                     icon: Self.toolbarSized(action?.icon(for: size) ?? context.webExtension.icon(for: size), size),
                                     badge: PageText.singleLine(action?.badgeText ?? "", limit: 32), badgeIsUnread: action?.hasUnreadBadgeText ?? false,
                                     isEnabled: action?.isEnabled ?? true)
    }

    /// (M15b QA) WebKit returns an action icon at the size the extension shipped (a 2048 px PNG stays 2048 px), and the
    /// toolbar redraws it on every tab event. Anything bigger than 64 pt is drawn once into an @2x bitmap of `size` (#347).
    static func toolbarSized(_ image: NSImage?, _ size: CGSize) -> NSImage? {
        guard let image, max(image.size.width, image.size.height) > 64 else { return image }
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        image.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        let small = NSImage(size: size)
        small.addRepresentation(rep)
        return small
    }

    private func postChange() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    // MARK: Install

    /// Asks for a folder / .zip / .xpi / .crx (the test hook under tests) and installs it into the window's profile.
    func chooseAndInstall(in browser: BrowserWindowController) {
        let profileID = browser.currentSpace.profileID
        if let responder = sourceResponder {
            if let url = responder() { install(from: url, profileID: profileID, presenter: browser) }
            return
        }
        guard !isTesting else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose an unpacked extension folder, a .zip, .xpi or a .crx file."
        panel.begin { [weak self, weak browser] response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel.url, let self, let browser else { return }
                self.install(from: url, profileID: profileID, presenter: browser)
            }
        }
    }

    func install(from source: URL, profileID: UUID, presenter: BrowserWindowController?) {
        guard let profile = tabProfile(profileID), !profile.isIncognito else { return }
        pendingOperations += 1
        lastError = nil
        postChange()
        Task { [weak self, weak presenter] in
            defer {
                self?.pendingOperations -= 1
                self?.postChange()
            }
            _ = await self?.installPackage(from: source, expectedCRXID: nil, sourceStore: "local", storeID: nil,
                                           profileID: profileID, presenter: presenter)
        }
    }

    // MARK: (M15b) Chrome Web Store & Firefox Add-ons

    /// Where store .crx files come from: `ChromeWebStore.downloadTemplate` in the app; nil under tests unless a test
    /// points it at the fixture server (tests never reach the real store).
    var storeDownloadTemplate: String?
    /// Where AMO addon metadata JSON comes from: `FirefoxAMOStore.metadataTemplate` in the app; nil under tests unless
    /// a test points it at the fixture server.
    var amoMetadataTemplate: String?
    /// Where CWS Omaha XML update checks go: `ChromeWebStore.updateCheckTemplate` in the app; nil under tests unless
    /// a test points it at the fixture server.
    var omahaUpdateTemplate: String?
    /// Test-configurable store-host override map (e.g. `["127.0.0.1": .auto]`).
    var storeFixtureHosts: [String: ExtensionStorePageScript.HostMode] = [:] {
        didSet { rebuildStoreUserScripts() }
    }
    /// Store installs started this session (tests).
    private(set) var storeDownloadURLs: [URL] = []
    /// (2026-12-09) Every state sent to store pages, "<store>:<key>:<state>" (tests).
    private(set) var storeStateNotifications: [String] = []

    private struct StoreInstallKey: Hashable {
        let profileID: UUID
        let store: String
        let key: String
    }

    /// Store installs currently downloading / awaiting permission in a profile (prevents duplicate parallel installs).
    private var inFlightStoreInstalls: Set<StoreInstallKey> = []

    /// "Add from Store": Chrome Web Store address/id or Firefox Add-ons address → download → verify / unpack / ask / record.
    func installFromStore(_ text: String, profileID: UUID, presenter: BrowserWindowController?) {
        guard let profile = tabProfile(profileID), !profile.isIncognito else { return }
        if let id = ChromeWebStore.extensionID(from: text) {
            let installKey = StoreInstallKey(profileID: profileID, store: "cws", key: id)
            guard !inFlightStoreInstalls.contains(installKey) else { return }
            if let existing = workspace?.extensions.records(for: profileID).first(where: {
                $0.crxID == id && ($0.sourceStore == "cws" || $0.sourceStore == "local")
            }) {
                lastError = "\(existing.name) is already installed."
                postChange()
                notifyStorePages(store: "cws", key: id, profileID: profileID, state: "installed")
                return
            }
            lastError = nil
            guard let template = storeDownloadTemplate, let url = ChromeWebStore.downloadURL(for: id, template: template) else {
                let message = "Installing from the Chrome Web Store isn't available here."
                lastError = message
                postChange()
                notifyStorePages(store: "cws", key: id, profileID: profileID, state: "failed", message: message)
                return
            }
            inFlightStoreInstalls.insert(installKey)
            notifyStorePages(store: "cws", key: id, profileID: profileID, state: "adding")
            storeDownloadURLs.append(url)
            pendingOperations += 1
            postChange()
            let root = self.root
            Task { [weak self, weak presenter] in
                var installError: String?
                defer {
                    self?.inFlightStoreInstalls.remove(installKey)
                    self?.pendingOperations -= 1
                    self?.postChange()
                    self?.finishStoreInstall(store: "cws", key: id, profileID: profileID, error: installError)
                }
                let file: URL
                do {
                    let data = try await ExtensionStoreDownload.fetch(url)
                    guard let self, self.workspace?.profile(profileID) != nil else { return }
                    file = try await Task.detached(priority: .userInitiated) {
                        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                        let file = root.appendingPathComponent(".store-\(UUID().uuidString).crx", isDirectory: false)
                        try data.write(to: file)
                        return file
                    }.value
                } catch {
                    let message = error.localizedDescription
                    installError = message
                    self?.lastError = message
                    return
                }
                installError = await self?.installPackage(from: file, expectedCRXID: id, sourceStore: "cws", storeID: id,
                                                          profileID: profileID, presenter: presenter)
                await Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: file) }.value
            }
            return
        }

        if let slug = FirefoxAMOStore.addonSlug(from: text) {
            let installKey = StoreInstallKey(profileID: profileID, store: "amo", key: slug)
            guard !inFlightStoreInstalls.contains(installKey) else { return }
            if let existing = workspace?.extensions.records(for: profileID).first(where: {
                $0.crxID == slug && $0.sourceStore == "amo"
            }) {
                lastError = "\(existing.name) is already installed."
                postChange()
                notifyStorePages(store: "amo", key: slug, profileID: profileID, state: "installed")
                return
            }
            lastError = nil
            guard let template = amoMetadataTemplate,
                  let metadataURL = FirefoxAMOStore.metadataURL(for: slug, template: template) else {
                let message = "Installing from Firefox Add-ons isn't available here."
                lastError = message
                postChange()
                notifyStorePages(store: "amo", key: slug, profileID: profileID, state: "failed", message: message)
                return
            }
            inFlightStoreInstalls.insert(installKey)
            notifyStorePages(store: "amo", key: slug, profileID: profileID, state: "adding")
            storeDownloadURLs.append(metadataURL)
            pendingOperations += 1
            postChange()
            let root = self.root
            Task { [weak self, weak presenter] in
                var installError: String?
                defer {
                    self?.inFlightStoreInstalls.remove(installKey)
                    self?.pendingOperations -= 1
                    self?.postChange()
                    self?.finishStoreInstall(store: "amo", key: slug, profileID: profileID, error: installError)
                }
                let file: URL
                do {
                    let metadataData = try await ExtensionStoreDownload.fetch(metadataURL)
                    guard let self, self.workspace?.profile(profileID) != nil else { return }
                    let metadata = try FirefoxAMOStore.parseAddonMetadata(metadataData, relativeTo: metadataURL)
                    self.storeDownloadURLs.append(metadata.xpiURL)
                    let xpiData = try await ExtensionStoreDownload.fetch(metadata.xpiURL,
                                                                         allowedHost: FirefoxAMOStore.packageHostFilter(for: metadataURL))
                    guard self.workspace?.profile(profileID) != nil else { return }
                    file = try await Task.detached(priority: .userInitiated) {
                        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                        let file = root.appendingPathComponent(".store-\(UUID().uuidString).xpi", isDirectory: false)
                        try xpiData.write(to: file)
                        return file
                    }.value
                } catch {
                    let message = error.localizedDescription
                    installError = message
                    self?.lastError = message
                    return
                }
                installError = await self?.installPackage(from: file, expectedCRXID: nil, sourceStore: "amo", storeID: slug,
                                                          profileID: profileID, presenter: presenter)
                await Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: file) }.value
            }
            return
        }

        lastError = "That isn't a Chrome Web Store or Firefox Add-ons address, or a 32-letter extension ID."
        postChange()
    }

    /// Unpacks (off the main actor), parses, asks, records. Errors are recorded in `lastError` and returned so the
    /// caller reports only this install's own outcome.
    private func installPackage(from source: URL, expectedCRXID: String?, sourceStore: String, storeID: String?,
                                profileID: UUID, presenter: BrowserWindowController?) async -> String? {
        guard workspace?.profile(profileID) != nil else { return nil }
        let root = self.root
        let supportsNativeOffscreen = await ExtensionManifestNormalizer.detectNativeOffscreenSupport()
        let unpacked: ExtensionPackage.Unpacked
        do {
            unpacked = try await Task.detached(priority: .userInitiated) {
                try ExtensionPackage.install(
                    from: source,
                    into: root,
                    expectedCRXID: expectedCRXID,
                    supportsNativeOffscreen: supportsNativeOffscreen
                )
            }.value
        } catch {
            let message = error.localizedDescription
            lastError = message
            return message
        }
        guard workspace?.profile(profileID) != nil else {
            deleteFiles(relativePath: unpacked.relativePath)
            return nil
        }
        let folder = root.appendingPathComponent(unpacked.relativePath, isDirectory: true)
        let webExtension: WKWebExtension
        do {
            webExtension = try await WKWebExtension(resourceBaseURL: folder)
        } catch {
            let message = "WebKit couldn't read the extension: \(error.localizedDescription)"
            self.lastError = message
            self.deleteFiles(relativePath: unpacked.relativePath)
            return message
        }
        guard workspace?.profile(profileID) != nil else {
            deleteFiles(relativePath: unpacked.relativePath)
            return nil
        }
        var record = ExtensionRecord(id: UUID(), profileID: profileID, directory: unpacked.relativePath,
                                     name: webExtension.displayName ?? unpacked.name,
                                     version: webExtension.displayVersion ?? unpacked.version, isEnabled: true,
                                     crxID: Self.recordedStoreID(storeID: storeID, unpacked: unpacked),
                                     sourceStore: sourceStore,
                                     updateURL: unpacked.updateURL,
                                     sidePanelPath: unpacked.sidePanelPath,
                                     createdAt: Date())
        let meta = ExtensionManifestNormalizer.readMetadata(in: folder)
        let permissions = Self.displayPermissions(
            rawPermissions: webExtension.requestedPermissions.map(\.rawValue),
            metadata: meta
        )
        let patterns = webExtension.allRequestedMatchPatterns.map(\.string).sorted()
        if !permissions.isEmpty || !patterns.isEmpty {
            let (answer, allowsPrivate) = await self.askPermissions(name: record.name, permissions: permissions,
                                                                    patterns: patterns, presenter: presenter,
                                                                    profileID: profileID, offersPrivate: true,
                                                                    guarded: false)
            record.allowsPrivate = answer == true && allowsPrivate
            guard let allowed = answer else {
                // Dismissed without an answer: nothing is installed.
                self.deleteFiles(relativePath: unpacked.relativePath)
                return nil
            }
            if allowed {
                record.grantedPermissions = permissions
                record.grantedMatchPatterns = patterns
            } else {
                record.deniedPermissions = permissions
                record.deniedMatchPatterns = patterns
            }
        }
        guard let workspace = self.workspace, workspace.profile(profileID) != nil else {
            self.deleteFiles(relativePath: unpacked.relativePath)
            return nil
        }
        if let storeID, workspace.extensions.records(for: profileID).contains(where: {
            $0.crxID == storeID && $0.sourceStore == sourceStore
        }) {
            self.deleteFiles(relativePath: unpacked.relativePath)
            return nil
        }
        workspace.extensions.add(record)
        AereMoveLog.note(.extensions)
        rebuildStoreUserScripts()
        return nil
    }

    /// What `ExtensionRecord.crxID` holds: the store id, else a verified .crx id, else a Gecko id — but (#931) never
    /// a Gecko id shaped like a Chrome id (it would pass for that Chrome extension: Web Store dedupe, update checks).
    nonisolated static func recordedStoreID(storeID: String?, unpacked: ExtensionPackage.Unpacked) -> String? {
        if let storeID { return storeID }
        if let crxID = unpacked.crxID { return crxID }
        guard let gecko = unpacked.geckoID, !ChromeWebStore.isExtensionID(gecko.lowercased()) else { return nil }
        return gecko
    }

    /// Validates, stages, unloads, atomically swaps at `record.directory`, updates metadata, and reloads.
    func applyInPlaceUpgrade(recordID: UUID, packageData: Data, fileExtension: String,
                             expectedCRXID: String?) async throws -> Bool {
        guard let initial = workspace?.extensions.record(recordID),
              workspace?.profile(initial.profileID) != nil else { return false }
        let root = self.root
        guard ExtensionPackage.resolvedContainedFolder(relativePath: initial.directory, inside: root) != nil else {
            throw ExtensionPackageError.invalidManifest("extension directory escapes storage root.")
        }
        let stagingRoot = root.appendingPathComponent(".update-\(UUID().uuidString)", isDirectory: true)
        let cleanupStaging: @Sendable () async -> Void = {
            await Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: stagingRoot) }.value
        }
        let supportsNativeOffscreen = await ExtensionManifestNormalizer.detectNativeOffscreenSupport()
        let unpacked: ExtensionPackage.Unpacked
        do {
            unpacked = try await Task.detached(priority: .userInitiated) {
                try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
                let archive = stagingRoot.appendingPathComponent("package.\(fileExtension)", isDirectory: false)
                try packageData.write(to: archive)
                return try ExtensionPackage.install(
                    from: archive,
                    into: stagingRoot,
                    expectedCRXID: expectedCRXID,
                    supportsNativeOffscreen: supportsNativeOffscreen
                )
            }.value
        } catch {
            await cleanupStaging()
            throw error
        }
        let stagedFolder = stagingRoot.appendingPathComponent(unpacked.relativePath, isDirectory: true)
        let webExtension: WKWebExtension
        do {
            webExtension = try await WKWebExtension(resourceBaseURL: stagedFolder)
        } catch {
            await cleanupStaging()
            throw error
        }
        guard let current = workspace?.extensions.record(recordID),
              workspace?.profile(current.profileID) != nil else {
            await cleanupStaging()
            return false
        }
        guard let targetFolder = ExtensionPackage.resolvedContainedFolder(relativePath: current.directory, inside: root) else {
            await cleanupStaging()
            throw ExtensionPackageError.invalidManifest("extension directory escapes storage root.")
        }
        let actualVersion = (webExtension.displayVersion ?? unpacked.version).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !actualVersion.isEmpty, ExtensionUpdater.isNewerVersion(actualVersion, than: current.version) else {
            await cleanupStaging()
            throw ExtensionPackageError.downgradeRejected(
                installed: current.version,
                package: actualVersion.isEmpty ? "missing" : actualVersion
            )
        }
        let wasLoaded = contexts[recordID] != nil
        let wasLoadedPrivately = privateContexts[recordID] != nil
        shimBridge.tearDown(extensionID: recordID)
        nativeMessagingBridge.tearDown(extensionID: recordID)
        if let oldContext = contexts.removeValue(forKey: recordID) {
            try? oldContext.webExtensionController?.unload(oldContext)
        }
        if let oldPrivateContext = privateContexts.removeValue(forKey: recordID) {
            try? privateController?.unload(oldPrivateContext)
        }
        do {
            try await Task.detached(priority: .userInitiated) {
                try ExtensionPackage.replaceDirectoryAtomically(from: stagedFolder, to: targetFolder)
            }.value
        } catch {
            await cleanupStaging()
            if let stillHere = workspace?.extensions.record(recordID), stillHere.isEnabled {
                if wasLoaded { load(stillHere) }
                if wasLoadedPrivately { syncPrivate(stillHere) }
            }
            throw error
        }
        await cleanupStaging()
        guard let stillPresent = workspace?.extensions.record(recordID),
              workspace?.profile(stillPresent.profileID) != nil else {
            deleteFiles(relativePath: current.directory)
            return false
        }
        workspace?.extensions.updateInstalledVersion(
            recordID,
            name: webExtension.displayName ?? unpacked.name,
            version: actualVersion,
            updateURL: unpacked.updateURL,
            sidePanelPath: unpacked.sidePanelPath
        )
        // An update that asks for more than the user was ever asked about: the new permissions and sites stay
        // ungranted (WebKit grants nothing that has no stored answer) until the user answers a card.
        askAboutNewPermissions(recordID: recordID)
        return true
    }

    /// Records whose update is waiting for (or showing) a "new permissions" card.
    private var pendingUpdatePrompts: Set<UUID> = []

    /// What the installed version asks for that no earlier answer covers.
    private func unansweredRequests(of record: ExtensionRecord) async -> (permissions: [String], patterns: [String]) {
        let folder = root.appendingPathComponent(record.directory, isDirectory: true)
        guard let webExtension = try? await WKWebExtension(resourceBaseURL: folder) else { return ([], []) }
        let permissions = Self.displayPermissions(rawPermissions: webExtension.requestedPermissions.map(\.rawValue),
                                                  metadata: ExtensionManifestNormalizer.readMetadata(in: folder))
        let patterns = webExtension.allRequestedMatchPatterns.map(\.string).sorted()
        let knownPermissions = Set(record.grantedPermissions + record.deniedPermissions)
        let knownPatterns = Set(record.grantedMatchPatterns + record.deniedMatchPatterns)
        return (permissions.filter { !knownPermissions.contains($0) }, patterns.filter { !knownPatterns.contains($0) })
    }

    /// Asks (without holding up the update check) about permissions a store update added; repeats while an update
    /// that arrived meanwhile added more. Dismissing the card leaves them ungranted; with no window of the profile
    /// open nothing is asked and nothing is granted.
    private func askAboutNewPermissions(recordID: UUID) {
        guard !pendingUpdatePrompts.contains(recordID) else { return }
        pendingUpdatePrompts.insert(recordID)
        Task { [weak self] in
            defer { self?.pendingUpdatePrompts.remove(recordID) }
            for _ in 0..<4 {
                guard let self, let record = self.workspace?.extensions.record(recordID),
                      let browser = self.window(for: record.profileID) else { return }
                let (permissions, patterns) = await self.unansweredRequests(of: record)
                guard !permissions.isEmpty || !patterns.isEmpty else { return }
                let (answer, _) = await self.askPermissions(name: "\(record.name) (update)", permissions: permissions,
                                                           patterns: patterns, presenter: browser,
                                                           profileID: record.profileID)
                guard let answer, let latest = self.workspace?.extensions.record(recordID) else { return }
                self.workspace?.extensions.setPermissions(
                    recordID,
                    granted: answer ? latest.grantedPermissions + permissions : latest.grantedPermissions,
                    denied: answer ? latest.deniedPermissions : latest.deniedPermissions + permissions,
                    grantedPatterns: answer ? latest.grantedMatchPatterns + patterns : latest.grantedMatchPatterns,
                    deniedPatterns: answer ? latest.deniedMatchPatterns : latest.deniedMatchPatterns + patterns
                )
            }
        }
    }

    /// Shows the permission card in a window of the profile; nil = dismissed without an answer. With
    /// `offersPrivate` (installs) the card also has "Allow in Private Windows" (the second value).
    private func askPermissions(name: String, permissions: [String], patterns: [String],
                                presenter: BrowserWindowController?, profileID: UUID,
                                offersPrivate: Bool = false, guarded: Bool = true) async -> (Bool?, Bool) {
        guard let browser = presenter ?? window(for: profileID) else { return (false, false) }
        return await withCheckedContinuation { continuation in
            // (Security audit 2026-12-12) Every card but the install one appears when the extension chooses, so it
            // ignores presses (and Return) for a moment, like the native-host card (#932).
            browser.showExtensionPermissions(name: name, permissions: permissions, patterns: patterns,
                                             offersPrivate: offersPrivate, guarded: guarded) { answer, allowsPrivate in
                continuation.resume(returning: (answer, allowsPrivate))
            }
        }
    }

    /// Native-host questions waiting for (or showing) their card, by "<record id>|<host>": identical questions share
    /// one card.
    private var nativeConsentWaiters: [String: [(Bool?) -> Void]] = [:]
    /// Questions whose card isn't up yet, oldest first. One card at a time: presenting a card dismisses the one
    /// showing (answer = none), which would refuse a host the user never saw a question for.
    private var nativeConsentQueue: [(key: String, recordID: UUID, hostName: String, executable: URL)] = []
    private var nativeConsentShowing = false
    /// Native-host consent cards shown this session (tests).
    private(set) var nativeConsentPromptCount = 0

    /// (#932) "Allow <extension> to run <host> (<path>) on this Mac?" in a window of the extension's profile, the
    /// first time it asks for that host. Presses in the card's first 0.5 s are ignored (an extension chooses when it
    /// appears) and Return doesn't answer. Allow / Deny are stored in the record as `nativeMessaging:<host>`;
    /// dismissing, or no window to ask in, answers nil and stores nothing. Several questions at once are asked one
    /// after the other (#945).
    func askNativeHostConsent(recordID: UUID, hostName: String, executable: URL,
                              completion: @escaping (Bool?) -> Void) {
        let key = "\(recordID.uuidString)|\(hostName)"
        if nativeConsentWaiters[key] != nil {
            nativeConsentWaiters[key]?.append(completion)
            return
        }
        nativeConsentWaiters[key] = [completion]
        nativeConsentQueue.append((key, recordID, hostName, executable))
        showNextNativeConsent()
    }

    private func showNextNativeConsent() {
        guard !nativeConsentShowing, !nativeConsentQueue.isEmpty else { return }
        let next = nativeConsentQueue.removeFirst()
        let key = next.key, recordID = next.recordID, hostName = next.hostName
        guard let record = workspace?.extensions.record(recordID), record.isEnabled,
              let browser = window(for: record.profileID) else {
            // Removed, switched off or no window while it waited: no answer.
            nativeConsentWaiters.removeValue(forKey: key)?.forEach { $0(nil) }
            showNextNativeConsent()
            return
        }
        nativeConsentShowing = true
        nativeConsentPromptCount += 1
        let card = ExtensionPermissionCard(
            name: record.name,
            permissions: ["running the program “\(PageText.singleLine(hostName, limit: 128))” on this Mac "
                + "(\(PageText.singleLine(next.executable.path, limit: 512)))"],
            patterns: [])
        card.guardsPresses(for: 0.5)
        card.onAnswer = { [weak self] answer in
            guard let self else { return }
            if let answer, let current = self.workspace?.extensions.record(recordID) {
                let entry = NativeMessagingHostBridge.consentKey(forHost: hostName)
                var granted = Set(current.grantedPermissions)
                var denied = Set(current.deniedPermissions)
                if answer { granted.insert(entry); denied.remove(entry) } else { denied.insert(entry); granted.remove(entry) }
                self.workspace?.extensions.setPermissions(
                    recordID, granted: Array(granted), denied: Array(denied),
                    grantedPatterns: current.grantedMatchPatterns, deniedPatterns: current.deniedMatchPatterns)
            }
            let waiters = self.nativeConsentWaiters.removeValue(forKey: key) ?? []
            waiters.forEach { $0(answer) }
            self.nativeConsentShowing = false
            // The answered card is still being dismissed (its Allow / Deny press dismisses it next): show the next
            // question afterwards, or that dismissal would close it.
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.showNextNativeConsent() }
            }
        }
        browser.rootView.presentOverlay(card, placement: .centered) { [weak browser] in browser?.dismissOverlay() }
    }

    // MARK: Registry changes

    private func tearDownBridges(of id: UUID) {
        shimBridge.tearDown(extensionID: id)
        nativeMessagingBridge.tearDown(extensionID: id)
    }

    private func registryDidChange(_ change: ExtensionRegistry.Change) {
        switch change {
        case .added(let record):
            if record.isEnabled { load(record) }
            syncPrivate(record)
        case .updated(let record):
            syncPrivate(record)
            if record.isEnabled, contexts[record.id] == nil {
                load(record)
            } else if !record.isEnabled, let context = contexts[record.id] {
                tearDownBridges(of: record.id)
                try? context.webExtensionController?.unload(context)
                contexts[record.id] = nil
            } else if let context = contexts[record.id] {
                apply(record, to: context)
            }
        case .removed(let record):
            tearDownBridges(of: record.id)
            unloadPrivate(record.id)
            if let context = contexts[record.id] {
                let controller = context.webExtensionController
                try? controller?.unload(context)
                contexts[record.id] = nil
                removeStoredData(of: record.id, in: controller)
            } else {
                // (2026-12-16) A switched-off extension has no context, but its data goes too, as the question says.
                removeStoredData(of: record.id, in: tabProfile(record.profileID).flatMap { controller(for: $0) })
            }
            deleteFiles(relativePath: record.directory)
            rebuildStoreUserScripts()
        case .profileRemoved(let profileID):
            // (Separate profiles) The profile's controller holds its data store; let both go.
            if let controller = controllers.removeValue(forKey: profileID) {
                controllerProfiles[ObjectIdentifier(controller)] = nil
            }
        }
        postChange()
    }

    /// (Separate profiles) An extension's own storage (`chrome.storage`, …) is kept by its controller (one per
    /// profile) after an unload; removing an extension, or the profile that owned it, deletes that too.
    private func removeStoredData(of extensionID: UUID, in controller: WKWebExtensionController?) {
        guard let controller else { return }
        let types = WKWebExtensionController.allExtensionDataTypes
        let identifier = extensionID.uuidString
        controller.fetchDataRecords(ofTypes: types) { records in
            let mine = records.filter { $0.uniqueIdentifier == identifier }
            guard !mine.isEmpty else { return }
            controller.removeData(ofTypes: types, from: mine) {}
        }
    }

    private func load(_ record: ExtensionRecord) {
        guard let profile = tabProfile(record.profileID), let controller = controller(for: profile) else { return }
        startLoading(record, in: controller, isPrivate: false)
    }

    /// Builds the permission list shown on the permission card and stored in `ExtensionRecord`.
    /// Substitutes internal shim-required `"nativeMessaging"` with friendly shimmed API names unless
    /// the original manifest explicitly declared `"nativeMessaging"`.
    nonisolated static func displayPermissions(rawPermissions: [String], metadata: AereExtensionMetadata?) -> [String] {
        guard let metadata, !metadata.shimmedAPIs.isEmpty else {
            return rawPermissions.sorted()
        }
        var set = Set(rawPermissions)
        if !metadata.declaredNativeMessaging {
            set.remove("nativeMessaging")
        }
        set.formUnion(metadata.requestedShimmedAPIs)
        return set.sorted()
    }

    /// Puts the user's stored answers on the context.
    private func apply(_ record: ExtensionRecord, to context: WKWebExtensionContext) {
        let folder = root.appendingPathComponent(record.directory, isDirectory: true)
        let metadata = ExtensionManifestNormalizer.readMetadata(in: folder)
        // Entries with a ":" are Aere's own answers (`nativeMessaging:<host>`, #932), not WebKit permissions.
        for permission in record.grantedPermissions where !permission.contains(":") {
            context.setPermissionStatus(.grantedExplicitly, for: WKWebExtension.Permission(rawValue: permission))
        }
        for permission in record.deniedPermissions where !permission.contains(":") {
            context.setPermissionStatus(.deniedExplicitly, for: WKWebExtension.Permission(rawValue: permission))
        }
        if let metadata, !metadata.shimmedAPIs.isEmpty, !metadata.declaredNativeMessaging {
            let deniedShim = metadata.shimmedAPIs.contains { record.deniedPermissions.contains($0) }
            let grantedShim = metadata.shimmedAPIs.contains { record.grantedPermissions.contains($0) }
            if deniedShim {
                context.setPermissionStatus(.deniedExplicitly, for: .nativeMessaging)
            } else if grantedShim || (metadata.requestedShimmedAPIs.isEmpty && record.deniedPermissions.isEmpty) {
                context.setPermissionStatus(.grantedExplicitly, for: .nativeMessaging)
            }
        }
        for string in record.grantedMatchPatterns {
            if let pattern = try? WKWebExtension.MatchPattern(string: string) {
                context.setPermissionStatus(.grantedExplicitly, for: pattern)
            }
        }
        for string in record.deniedMatchPatterns {
            if let pattern = try? WKWebExtension.MatchPattern(string: string) {
                context.setPermissionStatus(.deniedExplicitly, for: pattern)
            }
        }
    }

    /// Removes an extension's unpacked folder (its top-level `<uuid>` folder) off the main actor.
    private func deleteFiles(relativePath: String) {
        guard let top = relativePath.split(separator: "/").first, !top.isEmpty, top != "..", top != "." else { return }
        let folder = root.appendingPathComponent(String(top), isDirectory: true)
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: folder) }
    }

    // MARK: Actions

    /// The toolbar button: runs the extension's action for the window's selected tab (WebKit then asks for
    /// the popup, or fires `action.onClicked`).
    func performAction(_ id: UUID, in browser: BrowserWindowController) {
        guard let context = browser.isIncognito ? privateContexts[id] : contexts[id], context.isLoaded else {
            AereSound.beep()
            return
        }
        let tab = browser.selectedTab as? WebKitTab
        // (M15b) Opening the extension reads its badge.
        context.action(for: tab)?.hasUnreadBadgeText = false
        if !browser.isIncognito,
           !(context.action(for: tab)?.presentsPopup ?? false),
           shimBridge.shouldOpenSidePanelOnActionClick(for: id) {
            shimBridge.openSidePanelFromAction(for: id, context: context, in: browser)
            postChange()
            return
        }
        context.performAction(for: tab)
        postChange()
    }

    // MARK: Windows

    private func profileID(of controller: WKWebExtensionController) -> UUID? {
        controllerProfiles[ObjectIdentifier(controller)]
    }

    /// The browser windows showing a Space of `profileID` (the extension's view of "open windows").
    func windows(for profileID: UUID) -> [BrowserWindowController] {
        AereAppController.shared.browserControllers.filter { !$0.isIncognito && $0.currentSpace.profileID == profileID }
    }

    private func window(for profileID: UUID) -> BrowserWindowController? {
        windows(for: profileID).first { $0.window?.isMainWindow == true } ?? windows(for: profileID).first
    }

    /// The windows a controller's extensions see: its profile's, or (the private controller) the incognito ones.
    func browserWindows(for controller: WKWebExtensionController) -> [BrowserWindowController] {
        if controller === privateController {
            return AereAppController.shared.browserControllers.filter { $0.isIncognito && !$0.workspace.isPractice }
        }
        guard let profileID = profileID(of: controller) else { return [] }
        return windows(for: profileID)
    }

    func presenter(for controller: WKWebExtensionController) -> BrowserWindowController? {
        let windows = browserWindows(for: controller)
        return windows.first { $0.window?.isMainWindow == true } ?? windows.first
    }

    // MARK: WKWebExtensionControllerDelegate

    func webExtensionController(_ controller: WKWebExtensionController,
                                openWindowsFor extensionContext: WKWebExtensionContext) -> [any WKWebExtensionWindow] {
        browserWindows(for: controller)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                focusedWindowFor extensionContext: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        presenter(for: controller)
    }

    func webExtensionController(_ controller: WKWebExtensionController, presentActionPopup action: WKWebExtension.Action,
                                for context: WKWebExtensionContext,
                                completionHandler: @escaping ((any Error)?) -> Void) {
        guard let browser = presenter(for: controller), let recordID = UUID(uuidString: context.uniqueIdentifier) else {
            completionHandler(extensionError(1, "No window"))
            return
        }
        browser.showExtensionPopup(action: action, recordID: recordID,
                                   name: workspace?.extensions.record(recordID)?.name ?? "Extension")
        completionHandler(nil)
    }

    func isWindow(_ candidate: BrowserWindowController, accessibleTo controller: WKWebExtensionController) -> Bool {
        browserWindows(for: controller).contains { $0 === candidate }
    }

    func isTab(_ tab: WebKitTab, adoptableIntoProfile targetProfileID: UUID?) -> Bool {
        !tab.isClosed && !tab.profile.isIncognito && tab.profile.id == targetProfileID && workspace?.items[tab.id] != nil
    }

    func isWindow(_ candidate: BrowserWindowController, accessibleToProfile profile: TabProfile) -> Bool {
        candidate.isIncognito == profile.isIncognito && (profile.isIncognito || candidate.currentSpace.profileID == profile.id)
    }

    func webExtensionController(_ controller: WKWebExtensionController, openNewTabUsing configuration: WKWebExtension.TabConfiguration,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void) {
        let browser: BrowserWindowController?
        if let requested = configuration.window {
            guard let target = requested as? BrowserWindowController,
                  isWindow(target, accessibleTo: controller) else {
                completionHandler(nil, extensionError(4, "Target window is not accessible to this extension."))
                return
            }
            browser = target
        } else {
            browser = presenter(for: controller)
        }
        guard let browser else {
            completionHandler(nil, nil)
            return
        }
        guard Self.isOpenableByExtension(configuration.url) else {
            completionHandler(nil, extensionError(7, "Extensions can't open local files or javascript: addresses."))
            return
        }
        // (SEC-W1) Another app's scheme opens a blank tab that then asks ("Open “App”?"), never the app at once.
        let asksFirst = Self.opensAnotherApp(configuration.url)
        let tab = browser.openTab(url: asksFirst ? nil : configuration.url, inBackground: !configuration.shouldBeActive)
        if asksFirst, let url = configuration.url { (tab as? WebKitTab)?.load(url, fromExtension: true) }
        if configuration.shouldBePinned {
            browser.workspace.pin(tab.id)
        } else if configuration.index != NSNotFound {
            let nonTodayCount = browser.workspace.visibleTabItems(in: browser.currentSpace).prefix { $0.section != .today }.count
            let todayIndex = max(0, configuration.index - nonTodayCount)
            browser.workspace.move(tab.id, to: .today, parentID: nil, index: todayIndex, in: browser.currentSpace)
        }
        if configuration.shouldBeMuted {
            (tab as? WebKitTab)?.setAudioMuted(true)
        }
        syncTabs(of: browser)
        completionHandler(tab as? WebKitTab, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                openNewWindowUsing configuration: WKWebExtension.WindowConfiguration,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any WKWebExtensionWindow)?, (any Error)?) -> Void) {
        guard configuration.tabURLs.allSatisfy({ Self.isOpenableByExtension($0) }) else {
            completionHandler(nil, extensionError(7, "Extensions can't open local files or javascript: addresses."))
            return
        }
        // (SEC-W1) A new window never hands its addresses to another app (`tabs.update` / `tabs.create` ask instead).
        guard !configuration.tabURLs.contains(where: { Self.opensAnotherApp($0) }) else {
            completionHandler(nil, extensionError(7, "Extensions can't open other apps' links in a new window."))
            return
        }
        let newBrowser: BrowserWindowController
        if configuration.shouldBePrivate {
            let record = UUID(uuidString: extensionContext.uniqueIdentifier).flatMap { workspace?.extensions.record($0) }
            let hasPrivateAccess = extensionContext.hasAccessToPrivateData
                && record?.isEnabled == true && record?.allowsPrivate == true
            guard hasPrivateAccess else {
                completionHandler(nil, extensionError(3, "Private window access is not allowed for this extension."))
                return
            }
            for case let tab as WebKitTab in configuration.tabs where !tab.profile.isIncognito {
                completionHandler(nil, extensionError(4, "Cannot move non-private tab into a private window."))
                return
            }
            newBrowser = AereAppController.shared.openIncognitoWindow()
            for url in configuration.tabURLs { _ = newBrowser.openTab(url: url) }
            if configuration.tabURLs.isEmpty && newBrowser.extensionTabs.isEmpty {
                _ = newBrowser.openTab(url: nil)
            }
        } else {
            let targetProfileID = profileID(of: controller) ?? workspace?.defaultSpace.profileID
            for case let tab as WebKitTab in configuration.tabs {
                guard isTab(tab, adoptableIntoProfile: targetProfileID) else {
                    completionHandler(nil, extensionError(4, "Cannot move tab across profiles or private boundaries."))
                    return
                }
            }
            let needsProfileSwitch = targetProfileID != nil && workspace?.defaultSpace.profileID != targetProfileID
            let switchSpace = needsProfileSwitch ? workspace?.spaces.first(where: { $0.profileID == targetProfileID }) : nil
            guard !needsProfileSwitch || switchSpace != nil,
                  let opened = AereAppController.shared.openBrowserWindow(urls: needsProfileSwitch ? [] : configuration.tabURLs) else {
                completionHandler(nil, extensionError(1, "Unable to open window."))
                return
            }
            newBrowser = opened
            if let switchSpace {
                newBrowser.switchToSpace(switchSpace.id)
                for url in configuration.tabURLs { _ = newBrowser.openTab(url: url) }
            }
            var adoptedTabs = false
            for case let tab as WebKitTab in configuration.tabs
            where newBrowser.workspace.items[tab.id] != nil && tab.profile.id == newBrowser.currentSpace.profileID {
                newBrowser.workspace.move(tab.id, to: .today, parentID: nil, index: nil, in: newBrowser.currentSpace)
                newBrowser.showTabsSide(forOwnTab: tab.id)
                newBrowser.selectTab(id: tab.id)
                adoptedTabs = true
            }
            if configuration.tabURLs.isEmpty && !adoptedTabs && newBrowser.extensionTabs.isEmpty {
                _ = newBrowser.openTab(url: nil)
            }
        }
        if let window = newBrowser.window {
            let requested = configuration.frame
            if !requested.isNull {
                let clamped = Self.clampedWindowFrame(requested, fallback: window.frame, minSize: window.minSize,
                                                      screen: window.screen)
                window.setFrame(clamped, display: true)
            }
        }
        if configuration.shouldBeFocused {
            newBrowser.focusWindowForExtension()
        }
        syncTabs(of: newBrowser)
        completionHandler(newBrowser, nil)
    }

    nonisolated static func clampedWindowFrame(_ requested: CGRect, fallback: CGRect, minSize: NSSize,
                                               screen: NSScreen?) -> NSRect {
        let targetScreen: NSScreen?
        if requested.origin.x.isFinite && requested.origin.y.isFinite {
            targetScreen = NSScreen.screens.first { $0.visibleFrame.contains(requested.origin) }
                ?? screen ?? NSScreen.main ?? NSScreen.screens.first
        } else {
            targetScreen = screen ?? NSScreen.main ?? NSScreen.screens.first
        }
        let visible = targetScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let minWidth = max(minSize.width, 320)
        let minHeight = max(minSize.height, 240)
        let maxWidth = max(minWidth, visible.width)
        let maxHeight = max(minHeight, visible.height)

        let rawWidth = (requested.size.width.isFinite && requested.size.width > 0) ? requested.size.width : fallback.size.width
        let rawHeight = (requested.size.height.isFinite && requested.size.height > 0) ? requested.size.height : fallback.size.height
        let width = min(max(rawWidth, minWidth), maxWidth)
        let height = min(max(rawHeight, minHeight), maxHeight)

        let rawX = requested.origin.x.isFinite ? requested.origin.x : fallback.origin.x
        let rawY = requested.origin.y.isFinite ? requested.origin.y : fallback.origin.y
        let x = min(max(rawX, visible.minX), max(visible.minX, visible.maxX - width))
        let y = min(max(rawY, visible.minY), max(visible.minY, visible.maxY - height))
        return NSRect(x: x, y: y, width: width, height: height)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                openOptionsPageFor extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any Error)?) -> Void) {
        guard let optionsURL = extensionContext.optionsPageURL else {
            completionHandler(extensionError(2, "Extension has no options page."))
            return
        }
        guard let browser = presenter(for: controller) else {
            completionHandler(extensionError(1, "No window"))
            return
        }
        _ = browser.openTab(url: optionsURL, inBackground: false)
        completionHandler(nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                promptForPermissions permissions: Set<WKWebExtension.Permission>,
                                in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<WKWebExtension.Permission>, Date?) -> Void) {
        guard let recordID = UUID(uuidString: extensionContext.uniqueIdentifier),
              let record = workspace?.extensions.record(recordID) else {
            completionHandler([], nil)
            return
        }
        let names = permissions.map(\.rawValue).sorted()
        let presenter = self.presenter(for: controller)
        Task { [weak self] in
            let answer = await self?.askPermissions(name: record.name, permissions: names, patterns: [], presenter: presenter,
                                                    profileID: record.profileID).0
            guard let self, let current = self.workspace?.extensions.record(recordID) else {
                completionHandler([], nil)
                return
            }
            let allowed = answer == true
            self.workspace?.extensions.setPermissions(
                recordID,
                granted: allowed ? Array(Set(current.grantedPermissions).union(names)) : current.grantedPermissions,
                denied: allowed ? current.deniedPermissions : Array(Set(current.deniedPermissions).union(names)),
                grantedPatterns: current.grantedMatchPatterns, deniedPatterns: current.deniedMatchPatterns)
            completionHandler(allowed ? permissions : [], nil)
        }
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                promptForPermissionMatchPatterns matchPatterns: Set<WKWebExtension.MatchPattern>,
                                in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<WKWebExtension.MatchPattern>, Date?) -> Void) {
        guard let recordID = UUID(uuidString: extensionContext.uniqueIdentifier),
              let record = workspace?.extensions.record(recordID) else {
            completionHandler([], nil)
            return
        }
        let strings = matchPatterns.map(\.string).sorted()
        let presenter = self.presenter(for: controller)
        Task { [weak self] in
            let answer = await self?.askPermissions(name: record.name, permissions: [], patterns: strings, presenter: presenter,
                                                    profileID: record.profileID).0
            guard let self, let current = self.workspace?.extensions.record(recordID) else {
                completionHandler([], nil)
                return
            }
            let allowed = answer == true
            // (M15b QA) Asked from a private window: answered, not remembered (#345).
            guard controller !== self.privateController else {
                completionHandler(allowed ? matchPatterns : [], nil)
                return
            }
            self.workspace?.extensions.setPermissions(
                recordID, granted: current.grantedPermissions, denied: current.deniedPermissions,
                grantedPatterns: allowed ? Array(Set(current.grantedMatchPatterns).union(strings)) : current.grantedMatchPatterns,
                deniedPatterns: allowed ? current.deniedMatchPatterns : Array(Set(current.deniedMatchPatterns).union(strings)))
            completionHandler(allowed ? matchPatterns : [], nil)
        }
    }

    func webExtensionController(_ controller: WKWebExtensionController, didUpdate action: WKWebExtension.Action,
                                forExtensionContext context: WKWebExtensionContext) {
        postChange()
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                sendMessage message: Any,
                                toApplicationWithIdentifier applicationIdentifier: String?,
                                for extensionContext: WKWebExtensionContext,
                                replyHandler: @escaping (Any?, (any Error)?) -> Void) {
        if applicationIdentifier == ExtensionShimBridge.internalAppIdentifier {
            shimBridge.handleMessage(message, controller: controller, context: extensionContext, replyHandler: replyHandler)
            return
        }
        nativeMessagingBridge.handleSendMessage(
            message,
            applicationIdentifier: applicationIdentifier,
            context: extensionContext,
            replyHandler: replyHandler
        )
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                connectUsing port: WKWebExtension.MessagePort,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any Error)?) -> Void) {
        if port.applicationIdentifier == ExtensionShimBridge.internalAppIdentifier {
            shimBridge.handleConnect(
                port: port,
                context: extensionContext,
                completionHandler: completionHandler
            )
            return
        }
        nativeMessagingBridge.handleConnect(
            port: port,
            context: extensionContext,
            completionHandler: completionHandler
        )
    }

    // MARK: (M15b) Site access prompts

    /// How the user answered "Allow <extension> on <site>?".
    enum SiteAccessAnswer: Equatable {
        case allowOnce, allowAlways, deny
    }

    /// How long "Allow Once" lasts: long enough for the request that asked, not remembered.
    static var allowOnceDuration: TimeInterval = 60
    /// Site-access prompts shown this session (tests).
    private(set) var siteAccessPromptCount = 0

    /// The match pattern for a URL's site: `<scheme>://<host>/*` (match patterns have no port), or nil for URLs
    /// that aren't http(s).
    nonisolated static func sitePattern(for url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        let bracketed = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return "\(scheme)://\(bracketed)/*"
    }

    /// An extension asks to read and change specific pages (WebKit calls this, for example, when it runs
    /// `scripting.executeScript` on a tab it has no access to yet). Before M15b this wasn't implemented, so WebKit
    /// denied every such request. Now an in-window card asks: Allow Once (granted for a minute, not remembered),
    /// Always Allow on This Site (the site's pattern joins the extension's granted patterns) or Don't Allow (joins
    /// its denied patterns, so it isn't asked again). Dismissing the card denies without remembering.
    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissionToAccess urls: Set<URL>,
                                in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<URL>, Date?) -> Void) {
        let patterns = Array(Set(urls.compactMap(Self.sitePattern(for:)))).sorted()
        guard let recordID = UUID(uuidString: extensionContext.uniqueIdentifier),
              let record = workspace?.extensions.record(recordID), !patterns.isEmpty,
              let browser = presenter(for: controller) else {
            completionHandler([], nil)
            return
        }
        // (M15b QA) Private windows: answers last only as long as the private session; nothing about the sites
        // visited there is written to the profile's extension record (#345).
        let isPrivate = controller === privateController
        let prefix = "\(recordID.uuidString)|\(isPrivate)|"
        let now = ProcessInfo.processInfo.systemUptime
        // (M15b QA) WebKit asks for every tab's site at once and then again tab by tab, each request held until the
        // one before is answered, so one script run showed up to four cards. Answers are kept per site: Allow Once
        // until it expires, Always / Don't Allow for the cooldown (after that the record's patterns decide), and a
        // request whose sites all have a fresh answer gets it without a card (#350). A site whose card was waved
        // away is refused without a card for the cooldown, so a script retrying in a loop can't keep putting it
        // back (#344).
        var answered = Set<URL>(), earliestExpiry: Date?, open = Set<URL>()
        for url in urls {
            guard let pattern = Self.sitePattern(for: url) else { continue }
            if let dismissed = dismissedSiteAccess[prefix + pattern], now - dismissed < Self.siteAccessCooldown {
                continue
            }
            guard let earlier = answeredSiteAccess[prefix + pattern], now < earlier.until else {
                open.insert(url)
                continue
            }
            if earlier.answer != .deny { answered.insert(url) }
            if let expiry = earlier.expiry { earliestExpiry = min(earliestExpiry ?? expiry, expiry) }
        }
        guard !open.isEmpty else {
            if answered.isEmpty { suppressedSiteAccessPrompts += 1 }
            completionHandler(answered, answered.isEmpty ? nil : earliestExpiry)
            return
        }
        let openPatterns = Set(open.compactMap(Self.sitePattern(for:)))
        let sites = Array(Set(open.compactMap { $0.host()?.lowercased() })).sorted()
        let requestingTab = tab as? WebKitTab
        let hadTab = requestingTab != nil
        siteAccessPromptCount += 1
        browser.showExtensionSiteAccess(name: Self.displayName(record.name), sites: sites, isPrivate: isPrivate,
                                        isStale: { [weak requestingTab] in hadTab && (requestingTab?.isClosed ?? true) }) { [weak self] answer in
            let uptime = ProcessInfo.processInfo.systemUptime
            guard let self, let answer else {
                for pattern in openPatterns { self?.dismissedSiteAccess[prefix + pattern] = uptime }
                completionHandler(answered, answered.isEmpty ? nil : earliestExpiry)
                return
            }
            switch answer {
            case .allowOnce:
                let expiry = Date().addingTimeInterval(Self.allowOnceDuration)
                self.lastAllowOnceExpiry = expiry
                for pattern in openPatterns { self.answeredSiteAccess[prefix + pattern] = (answer, uptime + Self.allowOnceDuration, expiry) }
                completionHandler(answered.union(open), min(earliestExpiry ?? expiry, expiry))
            case .allowAlways, .deny:
                for pattern in openPatterns { self.answeredSiteAccess[prefix + pattern] = (answer, uptime + Self.siteAccessCooldown, nil) }
                if !isPrivate, let current = self.workspace?.extensions.record(recordID) {
                    let granted = Set(current.grantedMatchPatterns), denied = Set(current.deniedMatchPatterns)
                    self.workspace?.extensions.setPermissions(
                        recordID, granted: current.grantedPermissions, denied: current.deniedPermissions,
                        grantedPatterns: Array(answer == .allowAlways ? granted.union(openPatterns) : granted.subtracting(openPatterns)),
                        deniedPatterns: Array(answer == .deny ? denied.union(openPatterns) : denied.subtracting(openPatterns)))
                }
                let allowed = answer == .allowAlways ? answered.union(open) : answered
                completionHandler(allowed, allowed.isEmpty ? nil : earliestExpiry)
            }
        }
    }

    /// (M15b QA) After the site card is dismissed unanswered, the same extension asking for the same sites is refused
    /// without a card for this long.
    static var siteAccessCooldown: TimeInterval = 30
    private var dismissedSiteAccess: [String: TimeInterval] = [:]
    /// (M15b QA) The last answer per extension + window kind + site pattern, reused until `until` (system uptime, #350).
    private var answeredSiteAccess: [String: (answer: SiteAccessAnswer, until: TimeInterval, expiry: Date?)] = [:]
    /// Requests refused by the cooldown (tests).
    private(set) var suppressedSiteAccessPrompts = 0
    /// The expiry date the last "Allow Once" handed to WebKit (tests).
    private(set) var lastAllowOnceExpiry: Date?

    /// (M15b QA) An extension's name as shown in Aere's questions: one line, no bidi controls (a name can't turn the
    /// site after it around), at most 60 characters.
    nonisolated static func displayName(_ name: String) -> String {
        let line = PageText.singleLine(name, limit: 60)
        return line.isEmpty ? "Extension" : line
    }

    // MARK: (M15b) Tab and window events

    /// Tabs announced to their profile's controller with `didOpenTab` (until they close).
    private var openedTabs: [ObjectIdentifier: WeakTab] = [:]
    /// Per browser window: its listed tabs and active tab when last synced.
    private var windowSnapshots: [ObjectIdentifier: (tabs: [ObjectIdentifier], active: ObjectIdentifier?)] = [:]
    /// (window, controller) pairs announced with `didOpenWindow`.
    private var openedWindows: Set<[ObjectIdentifier]> = []
    /// Property changes waiting for the next run-loop turn (one `didChangeTabProperties` per tab and turn).
    private var pendingProperties: [ObjectIdentifier: (tab: WeakTab, properties: WKWebExtension.TabChangedProperties)] = [:]
    /// Every event sent, in order (tests): "openTab", "closeTab", "activateTab", "moveTab", "tabProperties",
    /// "openWindow", "closeWindow", "focusWindow".
    private(set) var sentEvents: [String] = []

    final class WeakTab {
        weak var tab: WebKitTab?
        init(_ tab: WebKitTab) { self.tab = tab }
    }

    /// The controller that hears about a tab or window of `profile` — only one that already exists (a profile with
    /// no extensions loaded has nobody to tell).
    private func eventController(for profile: TabProfile) -> WKWebExtensionController? {
        profile.isIncognito ? privateController : controllers[profile.id]
    }

    private func eventController(for browser: BrowserWindowController) -> WKWebExtensionController? {
        browser.isIncognito ? privateController : controllers[browser.currentSpace.profileID]
    }

    /// Brings the extensions' view of `browser` up to date after its sidebar or selection changed: new tabs →
    /// didOpenTab, reordered tabs → didMoveTab (only the ones that moved, found as the tabs outside the longest
    /// run that kept its order), a new selection → didActivateTab. Tabs hidden by a Space switch stay open (they
    /// still exist); closing is reported by the tab itself.
    func syncTabs(of browser: BrowserWindowController) {
        guard let controller = eventController(for: browser), !controller.extensionContexts.isEmpty else { return }
        let windowKey = ObjectIdentifier(browser)
        let pair = [windowKey, ObjectIdentifier(controller)]
        if !openedWindows.contains(pair) {
            openedWindows.insert(pair)
            controller.didOpenWindow(browser)
            sentEvents.append("openWindow")
        }
        let tabs = browser.extensionTabs
        let ids = tabs.map(ObjectIdentifier.init)
        for tab in tabs where openedTabs[ObjectIdentifier(tab)]?.tab == nil {
            openedTabs[ObjectIdentifier(tab)] = WeakTab(tab)
            controller.didOpenTab(tab)
            sentEvents.append("openTab")
        }
        let previous = windowSnapshots[windowKey]
        if let previous {
            let kept = Set(ids).intersection(previous.tabs)
            let oldOrder = previous.tabs.filter(kept.contains)
            let newOrder = ids.filter(kept.contains)
            if oldOrder != newOrder {
                let oldIndex = Dictionary(uniqueKeysWithValues: previous.tabs.enumerated().map { ($1, $0) })
                let stable = Set(Self.longestIncreasingRun(newOrder.compactMap { oldIndex[$0] }))
                for id in newOrder {
                    guard let from = oldIndex[id], !stable.contains(from),
                          let tab = tabs.first(where: { ObjectIdentifier($0) == id }) else { continue }
                    controller.didMoveTab(tab, from: from, in: browser)
                    sentEvents.append("moveTab")
                }
            }
        }
        let active = (browser.selectedTab as? WebKitTab).flatMap { ids.contains(ObjectIdentifier($0)) ? $0 : nil }
        let activeID = active.map(ObjectIdentifier.init)
        if let active, activeID != previous?.active {
            controller.didActivateTab(active, previousActiveTab: previous?.active.flatMap { openedTabs[$0]?.tab })
            sentEvents.append("activateTab")
        }
        windowSnapshots[windowKey] = (ids, activeID ?? previous?.active)
    }

    /// The positions (values) of the longest strictly increasing subsequence of `values`.
    nonisolated static func longestIncreasingRun(_ values: [Int]) -> [Int] {
        guard !values.isEmpty else { return [] }
        var length = Array(repeating: 1, count: values.count)
        var parent = Array(repeating: -1, count: values.count)
        for i in values.indices {
            for j in 0..<i where values[j] < values[i] && length[j] + 1 > length[i] {
                length[i] = length[j] + 1
                parent[i] = j
            }
        }
        var index = length.indices.max { length[$0] < length[$1] } ?? 0
        var run: [Int] = []
        while index >= 0 {
            run.append(values[index])
            index = parent[index]
        }
        return run.reversed()
    }

    /// A controller's extensions just loaded: the windows and tabs that already exist are what WebKit enumerates
    /// (`openWindows`, `tabs(for:)`), not new arrivals, so they are recorded without events.
    private func adoptExistingTabs(of controller: WKWebExtensionController) {
        for browser in browserWindows(for: controller) {
            let windowKey = ObjectIdentifier(browser)
            openedWindows.insert([windowKey, ObjectIdentifier(controller)])
            let tabs = browser.extensionTabs
            for tab in tabs where openedTabs[ObjectIdentifier(tab)]?.tab == nil {
                openedTabs[ObjectIdentifier(tab)] = WeakTab(tab)
            }
            if windowSnapshots[windowKey] == nil {
                windowSnapshots[windowKey] = (tabs.map(ObjectIdentifier.init),
                                              (browser.selectedTab as? WebKitTab).map(ObjectIdentifier.init))
            }
        }
    }

    func browserWindowWillClose(_ browser: BrowserWindowController) {
        browser.extensionWindowIsClosing = true
        let windowKey = ObjectIdentifier(browser)
        windowSnapshots[windowKey] = nil
        for pair in openedWindows where pair.first == windowKey {
            openedWindows.remove(pair)
            let controller = (controllers.values.first { ObjectIdentifier($0) == pair[1] })
                ?? (privateController.flatMap { ObjectIdentifier($0) == pair[1] ? $0 : nil })
            controller?.didCloseWindow(browser)
            sentEvents.append("closeWindow")
        }
    }

    func browserWindowDidFocus(_ browser: BrowserWindowController) {
        guard let controller = eventController(for: browser),
              openedWindows.contains([ObjectIdentifier(browser), ObjectIdentifier(controller)]) else { return }
        controller.didFocusWindow(browser)
        sentEvents.append("focusWindow")
    }
}

/// (M15b) What a WebKitTab tells the extensions about itself (set by the session's ExtensionManager).
@MainActor
protocol WebKitTabExtensionEvents: AnyObject {
    func tabWillClose(_ tab: WebKitTab)
    func tab(_ tab: WebKitTab, didChange properties: WKWebExtension.TabChangedProperties)
}

extension WebKitTab {
    static weak var extensionEvents: (any WebKitTabExtensionEvents)?
}

extension ExtensionManager: WebKitTabExtensionEvents {
    func tabWillClose(_ tab: WebKitTab) {
        let id = ObjectIdentifier(tab)
        pendingProperties[id] = nil
        guard openedTabs.removeValue(forKey: id) != nil, let controller = eventController(for: tab.profile) else { return }
        controller.didCloseTab(tab, windowIsClosing: false)
        sentEvents.append("closeTab")
    }

    func tab(_ tab: WebKitTab, didChange properties: WKWebExtension.TabChangedProperties) {
        let id = ObjectIdentifier(tab)
        guard openedTabs[id]?.tab != nil, !properties.isEmpty else { return }
        let first = pendingProperties.isEmpty
        let existing = pendingProperties[id]?.properties ?? []
        pendingProperties[id] = (WeakTab(tab), existing.union(properties))
        guard first else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.flushTabProperties() }
        }
    }

    private func flushTabProperties() {
        let pending = pendingProperties
        pendingProperties.removeAll()
        for (id, entry) in pending {
            guard let tab = entry.tab.tab, openedTabs[id] != nil, let controller = eventController(for: tab.profile) else {
                continue
            }
            controller.didChangeTabProperties(entry.properties, for: tab)
            sentEvents.append("tabProperties")
        }
    }
}

// MARK: - Runtime (`webkit-extension://` configurations, context menus, store scripts; called by WebContentServices)

extension ExtensionManager {
    func extensionWebViewConfiguration(for url: URL, profile: TabProfile) -> WKWebViewConfiguration? {
        loadedContext(for: url, profile: profile)?.webViewConfiguration
    }

    /// (Security audit 2026-12-12) Whether a web page (not the user, not the extension itself) may take a tab to
    /// this extension page: only a resource the manifest lists in `web_accessible_resources` for the page's site,
    /// like Chrome. Without this a page that learnt an extension's id could open its options or other internal
    /// pages as a top-level load, which Aere reissues as browser-initiated after swapping configurations.
    func extensionPageIsWebAccessible(_ url: URL, fromPage pageURL: URL?, profile: TabProfile) -> Bool {
        guard let context = loadedContext(for: url, profile: profile) else { return false }
        let path = url.path.hasPrefix("/") ? String(url.path.dropFirst()) : url.path
        guard let entries = context.webExtension.manifest["web_accessible_resources"] as? [Any] else { return false }
        for entry in entries {
            if let glob = entry as? String {
                // Manifest V2: a flat list, open to every site.
                if Self.resourceGlob(glob, matches: path) { return true }
            } else if let group = entry as? [String: Any], let resources = group["resources"] as? [String] {
                // Manifest V3: each group names the sites it is open to.
                let matches = group["matches"] as? [String] ?? []
                guard matches.contains(where: { Self.matchPattern($0, matches: pageURL) }) else { continue }
                if resources.contains(where: { Self.resourceGlob($0, matches: path) }) { return true }
            }
        }
        return false
    }

    nonisolated static func resourceGlob(_ glob: String, matches path: String) -> Bool {
        let trimmed = glob.hasPrefix("/") ? String(glob.dropFirst()) : glob
        let pattern = "^" + NSRegularExpression.escapedPattern(for: trimmed).replacingOccurrences(of: "\\*", with: ".*") + "$"
        return path.range(of: pattern, options: .regularExpression) != nil
    }

    /// A Chrome match pattern (`<all_urls>`, `*://*.example.com/*`) against the page asking; schemes other than
    /// http(s) and `*` hosts are handled the way Chrome does for `web_accessible_resources`.
    nonisolated static func matchPattern(_ pattern: String, matches pageURL: URL?) -> Bool {
        if pattern == "<all_urls>" { return true }
        guard let pageURL, let scheme = pageURL.scheme?.lowercased(), let host = pageURL.host?.lowercased(),
              let schemeEnd = pattern.range(of: "://") else { return false }
        let patternScheme = pattern[..<schemeEnd.lowerBound].lowercased()
        guard patternScheme == scheme || (patternScheme == "*" && ["http", "https"].contains(scheme)) else { return false }
        let rest = pattern[schemeEnd.upperBound...]
        let patternHost = String(rest.prefix { $0 != "/" }).lowercased()
        if patternHost == "*" { return true }
        if patternHost.hasPrefix("*.") {
            let base = String(patternHost.dropFirst(2))
            return host == base || host.hasSuffix("." + base)
        }
        return host == patternHost
    }

    private func loadedContext(for url: URL, profile: TabProfile) -> WKWebExtensionContext? {
        guard url.scheme?.lowercased() == "webkit-extension",
              let host = url.host?.lowercased(), !host.isEmpty else {
            return nil
        }
        let candidates: [WKWebExtensionContext]
        if profile.isIncognito {
            candidates = privateContexts.compactMap { id, context in
                guard let record = workspace?.extensions.record(id),
                      record.isEnabled, record.allowsPrivate else { return nil }
                return context
            }
        } else {
            let profileController = controllers[profile.id]
            candidates = contexts.compactMap { id, context in
                guard let record = workspace?.extensions.record(id),
                      record.isEnabled, record.profileID == profile.id else { return nil }
                if let profileController, context.webExtensionController !== profileController {
                    return nil
                }
                return context
            }
        }
        for context in candidates where context.isLoaded {
            if context.baseURL.host?.lowercased() == host || context.uniqueIdentifier.lowercased() == host {
                return context
            }
        }
        return nil
    }

    func extensionMenuItems(for tab: WebKitTab) -> [NSMenuItem] {
        guard !tab.isClosed else { return [] }
        let contextsToCheck: [WKWebExtensionContext]
        if tab.profile.isIncognito {
            contextsToCheck = loadedPrivateRecords().compactMap { privateContexts[$0.id] }
        } else {
            contextsToCheck = loadedRecords(for: tab.profile.id).compactMap { contexts[$0.id] }
        }
        return contextsToCheck.filter(\.isLoaded).flatMap { $0.menuItems(for: tab) }
    }

    func extensionUserScripts(for tab: WebKitTab) -> [WKUserScript] {
        guard !tab.profile.isIncognito else { return [] }
        let installedIDs = Set((workspace?.extensions.records(for: tab.profile.id) ?? []).compactMap(\.crxID))
        return [ExtensionStorePageScript.script(fixtureHosts: storeFixtureHosts, installedIDs: installedIDs)]
    }

    func installExtensionScriptHandlers(in controller: WKUserContentController, for tab: WebKitTab) {
        guard !tab.profile.isIncognito else { return }
        controller.removeScriptMessageHandler(forName: ExtensionStorePageScript.handlerName,
                                              contentWorld: ExtensionStorePageScript.world)
        controller.add(WeakExtensionStoreHandler(manager: self, tab: tab),
                       contentWorld: ExtensionStorePageScript.world,
                       name: ExtensionStorePageScript.handlerName)
    }

    private func rebuildStoreUserScripts() {
        for tab in engine.openTabs where !tab.profile.isIncognito {
            guard let controller = tab.webView?.configuration.userContentController else { continue }
            engine.rebuildUserScripts(of: tab, controller: controller)
        }
        syncStorePages()
    }

    // MARK: Store page button state (2026-12-09)

    /// The store pages already open learn the installed set at once (a user script only reaches the next load): a
    /// page that showed "Add to Aere" before an install shows "Installed in Aere" after it, and the reverse after a
    /// removal.
    private func syncStorePages() {
        for tab in storePageTabs() {
            let installed = (workspace?.extensions.records(for: tab.profile.id) ?? []).compactMap(\.crxID)
            callInStoreWorld(tab, "if (window.__aereStoreSync) window.__aereStoreSync(installed); return 0;",
                             arguments: ["installed": installed])
        }
    }

    /// Tells the store pages of `profileID` how an install started from a page (or the Command Bar) is going:
    /// `adding`, `installed`, `failed` (with the reason as the button's tooltip) or `idle` (cancelled).
    private func notifyStorePages(store: String, key: String, profileID: UUID, state: String, message: String? = nil) {
        storeStateNotifications.append("\(store):\(key):\(state)")
        for tab in storePageTabs() where tab.profile.id == profileID {
            callInStoreWorld(tab, "if (window.__aereStoreSetState) window.__aereStoreSetState(store, key, state, message); return 0;",
                             arguments: ["store": store, "key": key, "state": state, "message": message ?? ""])
        }
    }

    /// Pure decision for the store button state at the end of a store install request, using only that request's
    /// own error (never the shared `lastError` banner, which another install or load may have written).
    nonisolated static func storeInstallState(installed: Bool, error: String?) -> (state: String, message: String?) {
        if installed { return ("installed", nil) }
        if let error { return ("failed", error) }
        return ("idle", nil)
    }

    /// How a finished store install ended, from what it left behind and its own error.
    private func finishStoreInstall(store: String, key: String, profileID: UUID, error: String?) {
        let installed = workspace?.extensions.records(for: profileID).contains {
            $0.crxID == key && ($0.sourceStore == store || (store == "cws" && $0.sourceStore == "local"))
        } == true
        let outcome = Self.storeInstallState(installed: installed, error: error)
        notifyStorePages(store: store, key: key, profileID: profileID, state: outcome.state, message: outcome.message)
    }

    private func storePageTabs() -> [WebKitTab] {
        engine.openTabs.filter { tab in
            guard !tab.isClosed, !tab.profile.isIncognito, let url = tab.webView?.url,
                  let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  let host = url.host()?.lowercased() else { return false }
            return ExtensionStorePageScript.hostMode(for: host, fixtureHosts: storeFixtureHosts) != nil
        }
    }

    private func callInStoreWorld(_ tab: WebKitTab, _ body: String, arguments: [String: Any]) {
        tab.webView?.callAsyncJavaScript(body, arguments: arguments, in: nil, in: ExtensionStorePageScript.world) { _ in }
    }

    fileprivate func handleStoreScriptMessage(_ message: WKScriptMessage, from tab: WebKitTab?) {
        guard message.frameInfo.isMainFrame,
              let tab, !tab.isClosed, !tab.profile.isIncognito else { return }
        let originURL = message.frameInfo.request.url ?? message.webView?.url
        guard let scheme = originURL?.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = originURL?.host()?.lowercased(),
              let mode = ExtensionStorePageScript.hostMode(for: host, fixtureHosts: storeFixtureHosts) else { return }
        guard let body = message.body as? [String: Any],
              let store = body["store"] as? String else { return }
        let presenter = AereAppController.shared.browserControllers.first {
            !$0.isIncognito && $0.extensionTabs.contains { $0 === tab }
        } ?? window(for: tab.profile.id)
        switch store {
        case "cws":
            guard mode == .cws || mode == .auto,
                  let id = body["id"] as? String,
                  ChromeWebStore.isExtensionID(id),
                  originURL?.pathComponents.contains(id) == true else { return }
            installFromStore(id, profileID: tab.profile.id, presenter: presenter)
        case "amo":
            guard mode == .amo || mode == .auto,
                  let slug = body["slug"] as? String,
                  FirefoxAMOStore.isValidSlug(slug),
                  originURL?.pathComponents.contains(slug) == true else { return }
            installFromStore("https://addons.mozilla.org/firefox/addon/\(slug)/",
                             profileID: tab.profile.id, presenter: presenter)
        default:
            return
        }
    }

    func performCommand(for event: NSEvent, in windowController: BrowserWindowController) -> Bool {
        guard event.type == .keyDown else { return false }
        let contextsToCheck: [WKWebExtensionContext]
        if windowController.isIncognito {
            contextsToCheck = loadedPrivateRecords().compactMap { privateContexts[$0.id] }
        } else {
            contextsToCheck = loadedRecords(for: windowController.currentSpace.profileID).compactMap { contexts[$0.id] }
        }
        for context in contextsToCheck where context.isLoaded {
            if context.performCommand(for: event) { return true }
        }
        return false
    }
}

// MARK: - The browser window as a WKWebExtensionWindow

extension BrowserWindowController: WKWebExtensionWindow {
    /// The current Space's tabs that exist (an unloaded tab that was never shown has no handle yet).
    var extensionTabs: [WebKitTab] {
        guard !extensionWindowIsClosing else { return [] }
        return workspace.visibleTabItems(in: currentSpace).compactMap { $0.tab as? WebKitTab }
    }

    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] { extensionTabs }

    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? {
        extensionWindowIsClosing ? nil : selectedTab as? WebKitTab
    }

    func windowType(for context: WKWebExtensionContext) -> WKWebExtension.WindowType { .normal }

    func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState {
        guard let window else { return .normal }
        if window.isMiniaturized { return .minimized }
        if window.styleMask.contains(.fullScreen) { return .fullscreen }
        return .normal
    }

    func isPrivate(for context: WKWebExtensionContext) -> Bool { isIncognito }

    func frame(for context: WKWebExtensionContext) -> CGRect { window?.frame ?? .null }

    func screenFrame(for context: WKWebExtensionContext) -> CGRect { window?.screen?.frame ?? .null }

    func focus(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        focusWindowForExtension()
        completionHandler(nil)
    }
}

// MARK: - A tab as a WKWebExtensionTab

extension WebKitTab: WKWebExtensionTab {
    private var extensionWindow: BrowserWindowController? {
        AereAppController.shared.browserControllers.first { $0.extensionTabs.contains { $0 === self } }
    }

    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { extensionWindow }

    func indexInWindow(for context: WKWebExtensionContext) -> Int {
        extensionWindow?.extensionTabs.firstIndex { $0 === self } ?? NSNotFound
    }

    func webView(for context: WKWebExtensionContext) -> WKWebView? { webView }

    func title(for context: WKWebExtensionContext) -> String? { state.title }

    func url(for context: WKWebExtensionContext) -> URL? { state.url }

    func pendingURL(for context: WKWebExtensionContext) -> URL? {
        guard state.isLoading || webView?.isLoading == true else { return nil }
        return webView?.url ?? state.url
    }

    func isLoadingComplete(for context: WKWebExtensionContext) -> Bool { !state.isLoading }

    func isSelected(for context: WKWebExtensionContext) -> Bool { extensionWindow?.selectedTab === self }

    func activate(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        extensionWindow?.showTabsSide(forOwnTab: id)
        extensionWindow?.selectTab(id: id)
        completionHandler(nil)
    }

    func isPinned(for context: WKWebExtensionContext) -> Bool {
        extensionWindow?.workspace.items[id]?.section == .pinned
    }

    func setPinned(_ pinned: Bool, for context: WKWebExtensionContext,
                   completionHandler: @escaping ((any Error)?) -> Void) {
        guard !isClosed, let window = extensionWindow else {
            completionHandler(nil)
            return
        }
        let wasPinned = window.workspace.items[id]?.section == .pinned
        if pinned && !wasPinned {
            window.workspace.pin(id)
        } else if !pinned && wasPinned {
            window.workspace.unpin(id, to: window.currentSpace)
        }
        let isNowPinned = window.workspace.items[id]?.section == .pinned
        if isNowPinned != wasPinned {
            Self.extensionEvents?.tab(self, didChange: .pinned)
            AereAppController.shared.contentServices?.extensions.syncTabs(of: window)
        }
        completionHandler(nil)
    }

    func isPlayingAudio(for context: WKWebExtensionContext) -> Bool { state.isPlayingAudio }

    func isMuted(for context: WKWebExtensionContext) -> Bool { state.isAudioMuted }

    func setMuted(_ muted: Bool, for context: WKWebExtensionContext,
                  completionHandler: @escaping ((any Error)?) -> Void) {
        setAudioMuted(muted)
        completionHandler(nil)
    }

    func zoomFactor(for context: WKWebExtensionContext) -> Double { pageZoom }

    func setZoomFactor(_ zoomFactor: Double, for context: WKWebExtensionContext,
                       completionHandler: @escaping ((any Error)?) -> Void) {
        guard !isClosed else {
            completionHandler(extensionError(6, "Tab is closed."))
            return
        }
        guard zoomFactor.isFinite, zoomFactor >= 0 else {
            completionHandler(extensionError(5, "Invalid zoom factor."))
            return
        }
        let normalized = zoomFactor == 0 ? 1.0 : zoomFactor
        let clamped = min(max(normalized, 0.25), 5.0)
        if abs(pageZoom - clamped) > 0.0001 {
            pageZoom = clamped
            Self.extensionEvents?.tab(self, didChange: .zoomFactor)
        }
        completionHandler(nil)
    }

    func loadURL(_ url: URL, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        guard ExtensionManager.isOpenableByExtension(url) else {
            completionHandler(extensionError(7, "Extensions can't open local files or javascript: addresses."))
            return
        }
        load(url, fromExtension: true)
        completionHandler(nil)
    }

    func reload(fromOrigin: Bool, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        reload()
        completionHandler(nil)
    }

    func goBack(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        goBack()
        completionHandler(nil)
    }

    func goForward(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        goForward()
        completionHandler(nil)
    }

    func duplicate(using configuration: WKWebExtension.TabConfiguration, for context: WKWebExtensionContext,
                   completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void) {
        guard !isClosed else {
            completionHandler(nil, extensionError(6, "Cannot duplicate a closed tab."))
            return
        }
        let targetWindow: BrowserWindowController?
        if let requested = configuration.window {
            guard let browser = requested as? BrowserWindowController,
                  AereAppController.shared.contentServices?.extensions.isWindow(browser, accessibleToProfile: profile)
                    ?? (browser.isIncognito == profile.isIncognito
                        && (profile.isIncognito || browser.currentSpace.profileID == profile.id)) else {
                completionHandler(nil, extensionError(4, "Target window is not accessible to this tab's profile."))
                return
            }
            targetWindow = browser
        } else {
            targetWindow = extensionWindow
        }
        guard let window = targetWindow else {
            completionHandler(nil, nil)
            return
        }
        let duplicated = window.openTab(url: configuration.url ?? state.url, inBackground: !configuration.shouldBeActive)
        if configuration.shouldBePinned {
            window.workspace.pin(duplicated.id)
        } else if configuration.index != NSNotFound {
            let nonTodayCount = window.workspace.visibleTabItems(in: window.currentSpace).prefix { $0.section != .today }.count
            let todayIndex = max(0, configuration.index - nonTodayCount)
            window.workspace.move(duplicated.id, to: .today, parentID: nil, index: todayIndex, in: window.currentSpace)
        }
        if configuration.shouldBeMuted {
            (duplicated as? WebKitTab)?.setAudioMuted(true)
        }
        AereAppController.shared.contentServices?.extensions.syncTabs(of: window)
        completionHandler(duplicated as? WebKitTab, nil)
    }

    func close(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        if let extensionWindow {
            extensionWindow.closeTab(id: id)
        } else {
            close()
        }
        completionHandler(nil)
    }
}

private final class WeakExtensionStoreHandler: NSObject, WKScriptMessageHandler {
    weak var manager: ExtensionManager?
    weak var tab: WebKitTab?

    init(manager: ExtensionManager, tab: WebKitTab) {
        self.manager = manager
        self.tab = tab
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        manager?.handleStoreScriptMessage(message, from: tab)
    }
}

/// An error handed back to WebKit's extension callbacks (domain "Aere", the code says which refusal).
private func extensionError(_ code: Int, _ message: String) -> NSError {
    NSError(domain: "Aere", code: code, userInfo: [NSLocalizedDescriptionKey: message])
}

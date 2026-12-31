//
//  WebAppCenter.swift
//  Aere Browser
//
//  (Apps 2026-12-10) Web apps ("Add to Dock…"): the session's apps (schema v28 `web_apps`, per profile), discovery
//  (page hints read once in the "aere" world → manifest → icons, or title + favicon / an initial), creating, renaming,
//  re-iconing and removing apps (icon files under `<storage root>/WebApps/<profile>/<id>.png`, Dock launchers through
//  `WebAppLauncherWriter`), their windows (`WebAppWindowController`, one per app, frame remembered per app), the
//  `aere-webapp://open?id=<uuid>` launch address, and the scope rule: a main-frame link click outside the app's scope
//  opens in the browser (Air Traffic Control rules first), caught by a small click listener in the "aere" world of
//  web-app tabs only (registered through `AerePageFeatures`).
//
//  Never in incognito. Under the XCTest host / `--ui-testing` launchers go to `<storage root>/WebAppLaunchers` (or
//  `launcherRootOverride`), "Show in Finder" and the icon picker are recorded / answered by hooks, nothing is launched
//  and the Dock is never touched.
//

import AppKit
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers
import WebKit

/// What "Add to Dock…" found for a page, shown (and editable) in the card before anything is written.
struct WebAppDraft {
    enum IconSource: String { case manifest, page, favicon, initial, chosen }

    var profileID: UUID
    var name: String
    var startURL: URL
    var scope: URL
    var themeColor: String?
    var iconPNG: Data?
    var iconSource: IconSource
    /// The best site icon found (manifest / page / favicon), for the card's "Site Icon" button.
    var siteIconPNG: Data?
    var siteIconSource: IconSource?
    var manifestURL: URL?
    /// The chosen site icon's source size in pixels (nil: an initial).
    var iconSourcePixels: Int? = nil
    /// Why parts of the manifest were ignored ("start_url:cross-origin", "manifest:too-large", …).
    var notes: [String]
}

@MainActor
final class WebAppCenter: NSObject, AerePageFeature, WKScriptMessageHandler {
    static let shared = WebAppCenter()

    // MARK: Test hooks (reset with `resetForTests()`)

    /// Where launchers are written instead of the default root.
    static var launcherRootOverride: URL?
    /// Answers the icon picker ("Choose…") with an image file, instead of an open panel. Under the XCTest host /
    /// `--ui-testing` without it the picker does nothing.
    static var iconFileResponder: (() -> URL?)?
    /// Ad-hoc signing of launchers (on by default; tests may switch it off to save time).
    static var signsLaunchers = true

    /// "Show in Finder" requests (under tests they are recorded, never performed).
    private(set) var revealedPaths: [URL] = []
    /// Launch addresses refused (unknown app, bad address).
    private(set) var refusedLaunchURLs: [URL] = []
    /// Links that left an app's scope and went to the browser.
    private(set) var routedOutOfScope: [URL] = []
    /// "Add to Dock…" / "Manage Web Apps" refused (incognito, not a web page, no tab).
    var refusedAddRequests = 0
    /// (Polish 2026-12-13) Launchers from before v2 rewritten when this session's apps were loaded.
    private(set) var upgradedLaunchers = 0

    static func resetForTests() {
        launcherRootOverride = nil
        iconFileResponder = nil
        signsLaunchers = true
        shared.revealedPaths = []
        shared.upgradedLaunchers = 0
        shared.refusedLaunchURLs = []
        shared.routedOutOfScope = []
        shared.refusedAddRequests = 0
    }

    // MARK: Session state

    private weak var loadedWorkspace: Workspace?
    private var loadGeneration = 0
    private(set) var isLoaded = false
    private(set) var apps: [UUID: WebAppRecord] = [:]
    /// Apps removed in this session (a list read that started earlier must not bring them back).
    private var removedIDs: Set<UUID> = []
    private(set) var windows: [UUID: WebAppWindowController] = [:]
    /// Web-app tab id → app id (the scope script and message handler only exist for these).
    private var appTabs: [UUID: UUID] = [:]
    private var pendingLaunches: [UUID] = []
    private var launchRetries = 0
    static let maxStoredIconBytes = 4 * 1024 * 1024
    static let maxChosenIconBytes = 8 * 1024 * 1024

    private var fileWork: [UUID: Task<Void, Never>] = [:]
    private var iconWork: [UUID: Task<Void, Never>] = [:]
    private let iconCache = NSCache<NSUUID, NSImage>()
    private var iconGenerations: [UUID: Int] = [:]
    private var iconPickGenerations: [UUID: Int] = [:]
    private let installedControllers = NSHashTable<WKUserContentController>.weakObjects()
    /// Out-of-scope messages per tab in the last few seconds (a page can't flood the browser with tabs).
    private var recentRoutes: [UUID: [Date]] = [:]

    static let handlerName = "aereWebApp"

    override private init() {
        super.init()
        iconCache.countLimit = 64
        iconCache.totalCostLimit = 64 * 1024 * 1024
        AerePageFeatures.register(self)
    }

    private static func imageCost(_ image: NSImage) -> Int {
        if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return max(1, cg.bytesPerRow * cg.height)
        }
        return max(1, Int(image.size.width * image.size.height) * 4)
    }

    private var options: AereLaunchOptions { AereAppController.shared.launchOptions }

    /// The persistent workspace of this session (nil before the store opened). Loads its apps on first sight.
    var workspace: Workspace? {
        let current = AereAppController.shared.workspace
        if current !== loadedWorkspace { switchSession(to: current) }
        return current
    }

    /// Every web app's window closes, as when Aere quits.
    func closeWindows() {
        for controller in windows.values { controller.window?.close() }
    }

    private func switchSession(to workspace: Workspace?) {
        loadGeneration += 1
        loadedWorkspace = workspace
        upgradedLaunchers = 0
        isLoaded = false
        apps = [:]
        removedIDs = []
        appTabs = [:]
        recentRoutes = [:]
        iconCache.removeAllObjects()
        iconGenerations = [:]
        iconPickGenerations = [:]
        // A previous session's windows were closed by its teardown; forget any that weren't.
        for controller in windows.values { controller.closeQuietly() }
        windows = [:]
        guard let workspace, let store = workspace.store else {
            isLoaded = workspace != nil
            return
        }
        let generation = loadGeneration
        Task { [weak self] in
            let records = await store.webApps()
            guard let self, self.loadGeneration == generation else { return }
            // Apps made, changed or removed while the list was being read keep their newer state.
            for record in records where workspace.profile(record.profileID) != nil
                && self.apps[record.id] == nil && !self.removedIDs.contains(record.id) {
                self.apps[record.id] = record
            }
            self.isLoaded = true
            self.flushPendingLaunches()
            self.upgradeOldLaunchers()
        }
    }

    /// (Polish 2026-12-13) Launchers written before v2 ran a bare `open -b`, which could open a stray build of the same
    /// id; each one that still exists (inside this build's launcher root, naming its app) is rewritten in place.
    private func upgradeOldLaunchers() {
        let root = launcherRoot
        for record in apps.values {
            guard let path = record.launcherPath else { continue }
            let url = URL(fileURLWithPath: path)
            guard WebAppLauncherWriter.isInside(url, root: root), WebAppLauncherWriter.appID(ofBundle: url) == record.id,
                  WebAppLauncherWriter.needsUpgrade(url) else { continue }
            upgradedLaunchers += 1
            writeFiles(for: record, iconPNG: nil, writesIcon: false)
        }
    }

    /// Waits until the session's apps are loaded and every icon decode and file write (icons, launchers) has finished.
    /// Concurrent callers observe the same tracked tasks without clearing another caller's wait list.
    func waitUntilIdle(timeout: TimeInterval = 10) async {
        _ = workspace
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if isLoaded && iconWork.isEmpty && fileWork.isEmpty { return }
            let pending = Array(iconWork.values) + Array(fileWork.values)
            for task in pending { await task.value }
            if isLoaded && iconWork.isEmpty && fileWork.isEmpty { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// The apps of a profile, oldest first.
    func apps(of profileID: UUID) -> [WebAppRecord] {
        _ = workspace
        return apps.values.filter { $0.profileID == profileID }.sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
    }

    func app(_ id: UUID) -> WebAppRecord? {
        _ = workspace
        return apps[id]
    }

    // MARK: Paths

    var storageRoot: URL { options.isolatedStorageRoot }

    /// Where launchers go: `~/Applications/Aere Web Apps` (Dev: "Aere Web Apps (Dev)"); under tests a folder in the
    /// session's storage, never ~/Applications.
    var launcherRoot: URL {
        if let override = Self.launcherRootOverride { return override }
        if options.isUITesting { return storageRoot.appendingPathComponent("WebAppLaunchers", isDirectory: true) }
        let folder = AereBuildIdentity.current.isDev ? "Aere Web Apps (Dev)" : "Aere Web Apps"
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
            .appendingPathComponent(folder, isDirectory: true)
    }

    func iconFolder(for profileID: UUID) -> URL {
        storageRoot.appendingPathComponent("WebApps", isDirectory: true).appendingPathComponent(profileID.uuidString, isDirectory: true)
    }

    /// The icon file of `app` (only paths under `WebApps/` of the storage root count).
    func iconURL(of app: WebAppRecord) -> URL? {
        guard let relative = app.iconPath, relative.hasPrefix("WebApps/"), !relative.contains("..") else { return nil }
        return storageRoot.appendingPathComponent(relative)
    }

    /// Returns the cached icon image immediately without any disk I/O or image decoding on the main thread.
    func cachedIconImage(of app: WebAppRecord) -> NSImage? {
        iconCache.object(forKey: app.id as NSUUID)
    }

    /// Reads and decodes `app`'s icon off the main actor (with bounded regular-file read and ImageIO validation),
    /// caching the result unless the app was changed or removed while loading.
    func iconImage(of app: WebAppRecord) async -> NSImage? {
        if let cached = iconCache.object(forKey: app.id as NSUUID) { return cached }
        guard let url = iconURL(of: app) else { return nil }
        let generation = iconGenerations[app.id, default: 0]
        let load = Task.detached(priority: .userInitiated) { () -> NSImage? in
            Self.readAndDecodeIconImage(at: url)
        }
        let image = await load.value
        guard let image, iconGenerations[app.id, default: 0] == generation, apps[app.id] != nil else { return nil }
        iconCache.setObject(image, forKey: app.id as NSUUID, cost: Self.imageCost(image))
        return image
    }

    /// Reads a regular file up to `maxBytes` bytes, rejecting directories, FIFOs, devices, and files larger than
    /// `maxBytes`. Uses `fstat` on the opened descriptor so a file growing between stat and read cannot over-allocate.
    nonisolated static func readBoundedRegularFile(at url: URL, maxBytes: Int, allowSymlink: Bool = false) -> Data? {
        guard url.isFileURL, maxBytes > 0 else { return nil }
        var flags = O_RDONLY | O_NONBLOCK
        if !allowSymlink { flags |= O_NOFOLLOW }
        let fd = Darwin.open(url.path, flags)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size > 0, info.st_size <= Int64(maxBytes) else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let data = try? handle.read(upToCount: maxBytes + 1),
              !data.isEmpty, data.count <= maxBytes else { return nil }
        return data
    }

    /// Decodes an allowed bitmap image (never SVG/PDF) within `maxPixels` per side into a concrete `NSImage` off the
    /// main thread (unlike lazy `NSImage(data:)`).
    nonisolated static func decodeDisplayImage(_ data: Data, maxPixels: Int = WebAppFetcher.maxIconSourcePixels) -> NSImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let type = CGImageSourceGetType(source) as String?,
              WebAppFetcher.allowedTypes.contains(type) else { return nil }
        var bestIndex: Int?
        var bestSide = 0
        for index in 0..<min(CGImageSourceGetCount(source), 32) {
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, options) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, height > 0, width <= maxPixels, height <= maxPixels else { continue }
            let side = min(width, height)
            if side > bestSide {
                bestSide = side
                bestIndex = index
            }
        }
        guard let bestIndex else { return nil }
        let decodeOptions = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let cg = CGImageSourceCreateImageAtIndex(source, bestIndex, decodeOptions) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    /// Reads and decodes a stored app icon file (call off the main actor).
    nonisolated static func readAndDecodeIconImage(at url: URL, maxBytes: Int = maxStoredIconBytes,
                                                   maxPixels: Int = WebAppFetcher.maxIconSourcePixels) -> NSImage? {
        guard let data = readBoundedRegularFile(at: url, maxBytes: maxBytes, allowSymlink: false) else { return nil }
        return decodeDisplayImage(data, maxPixels: maxPixels)
    }

    /// Reads and decodes a user-chosen icon file into a 512 px square PNG (call off the main actor).
    nonisolated static func readAndDecodeChosenIcon(at url: URL, maxBytes: Int = maxChosenIconBytes) -> Data? {
        guard let data = readBoundedRegularFile(at: url, maxBytes: maxBytes, allowSymlink: true) else { return nil }
        return WebAppFetcher.decodeIcon(data)?.png
    }

    /// Tracks async icon loading/choosing work so `waitUntilIdle()` waits for it to settle.
    func trackIconWork(_ task: Task<Void, Never>) {
        let token = UUID()
        iconWork[token] = Task { [weak self] in
            await task.value
            self?.iconWork[token] = nil
        }
    }

    /// Starts an async icon-change request for `id`, returning a token so an older slow decode cannot overwrite a newer pick.
    func beginIconPick(for id: UUID) -> Int {
        let token = iconPickGenerations[id, default: 0] + 1
        iconPickGenerations[id] = token
        return token
    }

    func isCurrentIconPick(_ token: Int, for id: UUID) -> Bool {
        iconPickGenerations[id] == token
    }

    static func frameKey(_ id: UUID) -> String { "aere.webApps.frame.\(id.uuidString)" }

    // MARK: Discovery

    /// Reads the page in `tab` for "Add to Dock…": its hints (aere world), its manifest and icons (fetched
    /// credential-less off the main actor), else its title + favicon, else an initial.
    func discover(tab: BrowserTabHandle, profileID: UUID) async -> WebAppDraft? {
        guard let pageURL = Workspace.pageOnScreenURL(of: tab) ?? tab.state.url, WebAppManifestParser.isWeb(pageURL) else { return nil }
        let raw = await Self.readHints(tab)
        let hints = WebAppPageHints.parse(raw, documentURL: pageURL)
            ?? WebAppPageHints(documentURL: pageURL, manifestURL: nil, title: tab.state.title, applicationName: nil,
                               themeColor: nil, icons: [])
        let documentHost = pageURL.host(percentEncoded: false)
        var manifest: WebAppManifest?
        var notes: [String] = []
        if let manifestURL = hints.manifestURL {
            // (Apps 2026-12-10) Detached: under approachable concurrency a nonisolated async function runs on the
            // caller's actor, so a direct await would read the body and decode icons on the main thread.
            switch await Task.detached(priority: .userInitiated, operation: {
                await WebAppFetcher.manifest(manifestURL, documentHost: documentHost)
            }).value {
            case .success(let data):
                manifest = await Task.detached {
                    WebAppManifestParser.parse(data, manifestURL: manifestURL, documentURL: pageURL)
                }.value
                if manifest == nil { notes.append("manifest:not-json") }
            case .failure(let failure):
                notes.append("manifest:\(failure.rawValue)")
            }
        }
        let chosen = manifest ?? WebAppManifestParser.fallback(for: hints)
        notes += chosen.notes
        // Icons: the manifest's, then the page's touch / large icons, then the favicon, then an initial.
        var iconPNG: Data?
        var pixels: Int?
        var source: WebAppDraft.IconSource = .initial
        let ranked = WebAppManifestParser.rankedIcons(chosen.icons)
        if !ranked.isEmpty, let icon = await Task.detached(priority: .userInitiated, operation: {
            await WebAppFetcher.firstIcon(ranked, documentHost: documentHost)
        }).value {
            iconPNG = icon.png
            pixels = icon.pixels
            source = .manifest
        } else if !ranked.isEmpty {
            notes.append("icons:unusable")
        }
        if iconPNG == nil {
            let pageIcons = hints.icons.filter { !$0.isVector }.sorted {
                let a = $0.isTouchIcon ? max($0.largestSize, 180) : $0.largestSize
                let b = $1.isTouchIcon ? max($1.largestSize, 180) : $1.largestSize
                return a > b
            }.prefix(3)
            let pageCandidates = Array(pageIcons)
            if let icon = await Task.detached(priority: .userInitiated, operation: {
                await WebAppFetcher.firstIcon(pageCandidates, documentHost: documentHost)
            }).value {
                iconPNG = icon.png
                pixels = icon.pixels
                source = .page
            }
        }
        if iconPNG == nil, let favicon = Self.faviconPNG(for: pageURL, tab: tab) {
            iconPNG = favicon
            pixels = 64
            source = .favicon
        }
        let fallbackName = WebAppManifestParser.cleanName(hints.title) ?? pageURL.host(percentEncoded: false) ?? "Web App"
        let name = chosen.name ?? fallbackName
        let site = iconPNG
        return WebAppDraft(profileID: profileID, name: name, startURL: chosen.startURL, scope: chosen.scope,
                           themeColor: chosen.themeColor ?? hints.themeColor,
                           iconPNG: iconPNG ?? Self.initialPNG(for: name), iconSource: source,
                           siteIconPNG: site, siteIconSource: site == nil ? nil : source,
                           manifestURL: manifest == nil ? nil : hints.manifestURL, iconSourcePixels: pixels, notes: notes)
    }

    /// The page script's answer (nil after 3 s or for a page without a web view).
    private static func readHints(_ tab: BrowserTabHandle) async -> Any? {
        guard let webTab = tab as? WebKitTab, webTab.webView != nil else { return nil }
        final class Once { var done = false }
        let once = Once()
        return await withCheckedContinuation { continuation in
            webTab.callInAereWorld(hintsScript) { value in
                guard !once.done else { return }
                once.done = true
                continuation.resume(returning: value)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                MainActor.assumeIsolated {
                    guard !once.done else { return }
                    once.done = true
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    static let hintsScript = """
        const out = { title: String(document.title || '').slice(0, 2048), icons: [] };
        const manifest = document.querySelector('link[rel~="manifest" i][href]');
        if (manifest) { out.manifest = String(manifest.href).slice(0, 4096); }
        const name = document.querySelector('meta[name="application-name" i][content]')
          || document.querySelector('meta[name="apple-mobile-web-app-title" i][content]');
        if (name) { out.appName = String(name.content).slice(0, 1024); }
        for (const meta of document.querySelectorAll('meta[name="theme-color" i][content]')) {
          const media = meta.getAttribute('media');
          let matches = true;
          if (media) { try { matches = matchMedia(media).matches; } catch (e) { matches = false; } }
          if (matches) { out.themeColor = String(meta.content).slice(0, 128); break; }
        }
        for (const link of document.querySelectorAll('link[rel][href]')) {
          const rel = String(link.getAttribute('rel') || '').toLowerCase().split(/\\s+/);
          const touch = rel.includes('apple-touch-icon') || rel.includes('apple-touch-icon-precomposed');
          if (!touch && !rel.includes('icon')) { continue; }
          out.icons.push({ href: String(link.href).slice(0, 4096), sizes: String(link.getAttribute('sizes') || '').slice(0, 256),
                           type: String(link.getAttribute('type') || '').slice(0, 128), touch: touch });
          if (out.icons.length >= 16) { break; }
        }
        return out;
        """

    /// The favicon Aere already has for the page (64 px), drawn into a 512 px PNG. Nil when none is known.
    private static func faviconPNG(for url: URL, tab: BrowserTabHandle) -> Data? {
        let image = tab.state.favicon ?? AereAppController.shared.workspace?.engine.favicon(for: url, profile: tab.profile)
        guard let image, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return WebAppFetcher.squarePNG(cg, pixels: WebAppFetcher.iconPixels)
    }

    /// A Scribble initial: the name's first letter on a paper card with an ink outline and checker shadow.
    static func initialPNG(for name: String) -> Data? {
        let pixels = WebAppFetcher.iconPixels
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let ctx = context.cgContext
        let scale = CGFloat(pixels) / 64
        ctx.scaleBy(x: scale, y: scale)
        let box = CGRect(x: 4, y: 4, width: 53, height: 53)
        ScribbleCardPainter.drawCard(ctx, rect: box, seed: AereTheme.seed(for: "webApp.initial." + name), dark: false,
                                     radius: 10, offset: 3, face: .paper, lineWidth: 1.6, wobble: 0.5)
        let letter = (name.first.map { String($0).uppercased() } ?? "A") as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: AereTheme.nsTitleFont(size: 32),
            .foregroundColor: AereTheme.Swatch.ink.resolved(dark: false),
        ]
        let size = letter.size(withAttributes: attributes)
        letter.draw(at: CGPoint(x: box.midX - size.width / 2, y: box.midY - size.height / 2), withAttributes: attributes)
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    // MARK: Creating and changing apps

    /// Makes the app: row saved, icon file and launcher written (off the main actor), window opened. Nil in incognito,
    /// for a profile that's gone or a name that cleans to nothing.
    @discardableResult
    func create(from draft: WebAppDraft, name rawName: String, open: Bool = true) -> WebAppRecord? {
        guard let workspace, !workspace.isIncognito, let profile = workspace.profile(draft.profileID), !profile.isIncognito,
              WebAppManifestParser.isWeb(draft.startURL), WebAppManifestParser.isWithin(draft.startURL, scope: draft.scope),
              let name = WebAppManifestParser.cleanName(rawName) else { return nil }
        // The same address in the same profile is already an app: that one opens (no second launcher).
        if let existing = apps.values.first(where: { $0.profileID == profile.id && $0.startURL == draft.startURL }) {
            if open { self.open(existing.id) }
            return existing
        }
        let id = UUID()
        let png = draft.iconPNG ?? Self.initialPNG(for: name)
        let relative = png == nil ? nil : "WebApps/\(profile.id.uuidString)/\(id.uuidString).png"
        let record = WebAppRecord(id: id, profileID: profile.id, name: name, startURL: draft.startURL, scope: draft.scope,
                                  themeColor: draft.themeColor, iconPath: relative, launcherPath: nil, createdAt: Date())
        apps[id] = record
        workspace.store?.saveWebApp(record)
        writeFiles(for: record, iconPNG: png, writesIcon: true)
        if open { self.open(id) }
        return record
    }

    func rename(_ id: UUID, to rawName: String) -> Bool {
        guard var record = app(id), let name = WebAppManifestParser.cleanName(rawName) else { return false }
        guard name != record.name else { return true }
        record.name = name
        apps[id] = record
        loadedWorkspace?.store?.saveWebApp(record)
        windows[id]?.appDidChange(record)
        writeFiles(for: record, iconPNG: nil, writesIcon: false)
        return true
    }

    /// A new icon (a square PNG; nil = the initial). An optional pre-decoded `image` primes the cache without decoding
    /// on the main actor.
    func setIcon(_ id: UUID, png: Data?, image: NSImage? = nil) {
        guard var record = app(id) else { return }
        let data = png ?? Self.initialPNG(for: record.name)
        record.iconPath = data == nil ? nil : "WebApps/\(record.profileID.uuidString)/\(id.uuidString).png"
        apps[id] = record
        iconGenerations[id, default: 0] += 1
        if let image {
            iconCache.setObject(image, forKey: id as NSUUID, cost: Self.imageCost(image))
        } else {
            iconCache.removeObject(forKey: id as NSUUID)
        }
        loadedWorkspace?.store?.saveWebApp(record)
        writeFiles(for: record, iconPNG: data, writesIcon: true)
    }

    /// Removes the app: its window, row, icon file, launcher (only inside the launcher root) and remembered frame.
    func remove(_ id: UUID) {
        guard let record = app(id) else { return }
        windows[id]?.closeQuietly()
        windows[id] = nil
        apps[id] = nil
        iconGenerations[id, default: 0] += 1
        iconCache.removeObject(forKey: id as NSUUID)
        removedIDs.insert(id)
        loadedWorkspace?.store?.deleteWebApp(id)
        AereSettings.shared.defaults.removeObject(forKey: Self.frameKey(id))
        deleteFiles(of: record)
    }

    /// (Called by `Workspace.deleteProfile`.) The profile's apps go: windows, icon files, launchers, frames. Their rows
    /// follow the profile by cascade.
    func profileWasDeleted(_ profileID: UUID) {
        guard workspace != nil else { return }
        for record in apps.values where record.profileID == profileID {
            windows[record.id]?.closeQuietly()
            windows[record.id] = nil
            apps[record.id] = nil
            iconGenerations[record.id, default: 0] += 1
            iconCache.removeObject(forKey: record.id as NSUUID)
            removedIDs.insert(record.id)
            AereSettings.shared.defaults.removeObject(forKey: Self.frameKey(record.id))
            deleteFiles(of: record)
        }
        // Launchers of apps not in memory (the list was still being read) are found by their Info.plist.
        let folder = iconFolder(for: profileID)
        let root = launcherRoot
        track(enqueue {
            try? FileManager.default.removeItem(at: folder)
            WebAppLauncherWriter.removeAll(ofProfile: profileID, root: root)
        })
    }

    private func writeFiles(for record: WebAppRecord, iconPNG: Data?, writesIcon: Bool) {
        let iconURL = iconURL(of: record)
        let root = launcherRoot
        let host = AereBuildIdentity.current.bundleIdentifier
        let signs = Self.signsLaunchers
        let id = record.id
        let profileID = record.profileID
        let name = record.name
        let existing = record.launcherPath.map { URL(fileURLWithPath: $0) }
        let task = enqueue { () -> URL? in
            var png = iconPNG
            if let iconURL {
                if writesIcon, let iconPNG {
                    try? FileManager.default.createDirectory(at: iconURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                             attributes: [.posixPermissions: 0o700])
                    try? iconPNG.write(to: iconURL, options: .atomic)
                } else if png == nil {
                    png = try? Data(contentsOf: iconURL)
                }
            }
            let spec = WebAppLauncherSpec(appID: id, profileID: profileID, name: name, hostBundleID: host, iconPNG: png)
            return try? WebAppLauncherWriter.write(spec, root: root, replacing: existing, sign: signs)
        }
        track(Task { [weak self] in
            let written = await task.value
            guard let self, var current = self.apps[id] else {
                // Removed meanwhile: its launcher goes too.
                if let written { _ = WebAppLauncherWriter.remove(written, appID: id, root: root) }
                return
            }
            current.launcherPath = written?.path
            self.apps[id] = current
            self.loadedWorkspace?.store?.saveWebApp(current)
        })
    }

    private func deleteFiles(of record: WebAppRecord) {
        let icon = iconURL(of: record)
        let launcher = record.launcherPath.map { URL(fileURLWithPath: $0) }
        let root = launcherRoot
        let id = record.id
        track(enqueue {
            if let icon { try? FileManager.default.removeItem(at: icon) }
            if let launcher { WebAppLauncherWriter.remove(launcher, appID: id, root: root) }
        })
    }

    /// The end of the file work queued so far.
    private var fileChain: Task<Void, Never>?

    /// File work (icons, launchers) runs off the main actor, one job after another: a rename or removal racing a
    /// write of the same app would leave a second launcher or an icon file behind.
    private func enqueue<T: Sendable>(_ work: @escaping @Sendable () -> T) -> Task<T, Never> {
        let previous = fileChain
        let task = Task.detached { () -> T in
            await previous?.value
            return work()
        }
        fileChain = Task { _ = await task.value }
        return task
    }

    private func track(_ task: Task<Void, Never>) {
        let token = UUID()
        fileWork[token] = Task { [weak self] in
            await task.value
            self?.fileWork[token] = nil
        }
    }

    /// "Show in Finder": the launcher selected in Finder (recorded under tests).
    func revealLauncher(_ id: UUID) {
        guard let path = app(id)?.launcherPath else { return }
        let url = URL(fileURLWithPath: path)
        revealedPaths.append(url)
        guard !options.isUITesting else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// The icon picker: presents the open panel (or test hook) on the main actor, then reads and decodes the chosen
    /// image off the main actor. Nil when cancelled, unreadable, too large, or not an allowed bitmap image.
    func chooseIconFile() async -> Data? {
        guard let url = pickIconFileURL() else { return nil }
        return await Task.detached(priority: .userInitiated) {
            Self.readAndDecodeChosenIcon(at: url)
        }.value
    }

    /// Presents the icon picker and returns the chosen URL without doing any file I/O or decoding on the main actor.
    func pickIconFileURL() -> URL? {
        if let responder = Self.iconFileResponder {
            return responder()
        } else if options.isUITesting {
            return nil
        } else {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.png, .jpeg, .gif, .tiff, .bmp, .heic, .icns]
            panel.allowsMultipleSelection = false
            panel.canChooseDirectories = false
            return panel.runModal() == .OK ? panel.url : nil
        }
    }

    // MARK: Windows

    /// Opens (or fronts) the app's window. Nil for an unknown app or before the store opened.
    @discardableResult
    func open(_ id: UUID) -> WebAppWindowController? {
        guard let workspace, let record = apps[id], let profile = workspace.profile(record.profileID), !profile.isIncognito else {
            return nil
        }
        if let existing = windows[id] {
            existing.present()
            return existing
        }
        let tabID = UUID()
        appTabs[tabID] = id
        let controller = WebAppWindowController(app: record, workspace: workspace, profile: profile.tabProfile, tabID: tabID,
                                                options: options)
        controller.onClose = { [weak self] closed in
            guard let self else { return }
            self.appTabs[closed.tab.id] = nil
            self.recentRoutes[closed.tab.id] = nil
            if self.windows[closed.app.id] === closed { self.windows[closed.app.id] = nil }
        }
        windows[id] = controller
        controller.present()
        return controller
    }

    /// The window of `id`, if open.
    func window(of id: UUID) -> WebAppWindowController? { windows[id] }

    /// `aere-webapp://open?id=<uuid>` (from a launcher): opens that app. False for any other address. A launch that
    /// arrives before the store is open waits for it.
    @discardableResult
    func handle(url: URL) -> Bool {
        guard url.scheme?.lowercased() == WebAppLauncherWriter.scheme else { return false }
        guard let id = WebAppLauncherWriter.appID(from: url) else {
            refusedLaunchURLs.append(url)
            return true
        }
        guard workspace != nil, isLoaded else {
            // The app is still starting (a launcher clicked while Aere wasn't running): opened once the store is.
            pendingLaunches.append(id)
            scheduleLaunchRetry()
            return true
        }
        if open(id) == nil { refusedLaunchURLs.append(url) }
        return true
    }

    /// (Launch wiring) The store is open: launches that waited for it run now.
    func workspaceDidOpen() {
        _ = workspace
        flushPendingLaunches()
    }

    private func scheduleLaunchRetry() {
        guard launchRetries < 40 else {
            launchRetries = 0
            return
        }
        launchRetries += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, !self.pendingLaunches.isEmpty else { return }
            _ = self.workspace
            if self.isLoaded { self.flushPendingLaunches() } else { self.scheduleLaunchRetry() }
        }
    }

    private func flushPendingLaunches() {
        guard isLoaded, loadedWorkspace != nil else { return }
        launchRetries = 0
        let ids = pendingLaunches
        pendingLaunches = []
        for id in ids where open(id) == nil { refusedLaunchURLs.append(WebAppLauncherWriter.launchURL(for: id)) }
    }

    // MARK: Leaving the scope

    /// A link that left `app`'s scope: where Air Traffic Control sends it, else a new tab in a browser window of the
    /// app's profile.
    func openInBrowser(_ url: URL, from app: WebAppRecord) {
        guard WebAppManifestParser.isWeb(url), let workspace, !workspace.isIncognito else { return }
        routedOutOfScope.append(url)
        let controller = AereAppController.shared
        if let rule = workspace.airTraffic.matchingRule(for: url) {
            if let target = rule.targetSpaceID {
                controller.openTab(url: url, inSpace: target)
            } else {
                controller.openLittleArc(url: url)
            }
            return
        }
        let browser = controller.browserWindow(for: workspace)
        let space = browser.flatMap { b in b.currentSpace.profileID == app.profileID ? b.currentSpace : nil }
            ?? workspace.spaces.first { $0.profileID == app.profileID }
        guard let space else { return }
        controller.openTab(url: url, inSpace: space.id)
    }

    // MARK: AerePageFeature (web-app tabs only)

    func install(in controller: WKUserContentController, for tab: WebKitTab) {
        guard appTabs[tab.id] != nil, !installedControllers.contains(controller) else { return }
        installedControllers.add(controller)
        controller.add(self, contentWorld: AerePageScript.world, name: Self.handlerName)
    }

    func userScripts(for tab: WebKitTab, url: URL?) -> [WKUserScript] {
        guard let appID = appTabs[tab.id], let record = apps[appID] else { return [] }
        return [WKUserScript(source: Self.scopeScript(scope: record.scope), injectionTime: .atDocumentStart,
                             forMainFrameOnly: true, in: AerePageScript.world)]
    }

    /// A click listener in the "aere" world (bubble phase on window, so the page's own handlers run first and a click
    /// the page already handled is left alone): a trusted, unmodified primary click on a same-window link outside the
    /// scope is cancelled and reported; the native side checks everything again.
    static func scopeScript(scope: URL) -> String {
        let origin = WebAppManifestParser.origin(of: scope) ?? ""
        let path = URLComponents(url: scope, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? "/"
        let payload = (try? JSONSerialization.data(withJSONObject: ["origin": origin, "path": path.isEmpty ? "/" : path]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return """
            (() => {
              if (window.__aereWebAppScope) { return; }
              const scope = \(payload);
              window.__aereWebAppScope = scope;
              window.addEventListener('click', (event) => {
                if (!event.isTrusted || event.defaultPrevented || event.button !== 0) { return; }
                if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) { return; }
                const start = event.target instanceof Element ? event.target : null;
                const link = start ? start.closest('a[href], area[href]') : null;
                if (!link || link.hasAttribute('download')) { return; }
                const target = String(link.getAttribute('target') || '').toLowerCase();
                if (target && target !== '_self' && target !== '_top' && target !== '_parent') { return; }
                let url;
                try { url = new URL(link.href, document.baseURI); } catch (e) { return; }
                if (url.protocol !== 'http:' && url.protocol !== 'https:') { return; }
                if (url.origin === scope.origin && url.pathname.startsWith(scope.path)) { return; }
                event.preventDefault();
                window.webkit.messageHandlers.\(handlerName).postMessage({ kind: 'outOfScope', url: url.href.slice(0, 8192) });
              }, false);
            })();
            """
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == Self.handlerName, message.frameInfo.isMainFrame,
              let body = message.body as? [String: Any], body.count == 2, body["kind"] as? String == "outOfScope",
              let text = body["url"] as? String, text.utf8.count <= 8192, let url = URL(string: text), WebAppManifestParser.isWeb(url),
              let controller = windows.values.first(where: { ($0.tab as? WebKitTab)?.webView === message.webView }),
              let record = apps[controller.app.id], !WebAppManifestParser.isWithin(url, scope: record.scope) else { return }
        // At most 5 links per tab in 10 s go out.
        let now = Date()
        var recent = (recentRoutes[controller.tab.id] ?? []).filter { now.timeIntervalSince($0) < 10 }
        guard recent.count < 5 else { return }
        recent.append(now)
        recentRoutes[controller.tab.id] = recent
        openInBrowser(url, from: record)
    }
}

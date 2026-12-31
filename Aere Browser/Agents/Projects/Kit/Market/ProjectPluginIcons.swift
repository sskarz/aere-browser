//
//  ProjectPluginIcons.swift
//  Aere Browser
//
//  (Context tab redesign, 2026-12-26) A plugin's own picture, as its marketplace shows it. Codex has them as files on this
//  Mac, Antigravity on the server its marketplace is on; Claude Code's marketplace has none, so its plugins have the
//  picture another marketplace has for the same one, else their first letter.
//
//  A picture is read off the main thread, made small once, and kept while Aere runs. One from the web is also kept in the
//  caches folder, so a project's tools have their pictures without asking for them again. Asked for: only what is on screen,
//  only from Antigravity's server, with no cookies.
//

import AppKit
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

@MainActor
enum ProjectPluginIcons {
    nonisolated struct Icon: @unchecked Sendable {
        let image: CGImage
        /// It has a ground of its own out to its edges; the others stand on a white tile.
        let fillsTile: Bool
    }

    /// Posted when a picture came in (its `logo` is the object).
    static let didLoad = Notification.Name("aere.projectPluginIcons.didLoad")
    /// (Tests) Instead of the web.
    static var testFetch: ((URL) async throws -> Data)?

    /// Two points to a pixel for the largest it is drawn (50 points).
    nonisolated static let side = 104
    nonisolated static let maxBytes = 2 * 1_048_576
    nonisolated static let sitePrefix = "site:"
    /// A small file can be a huge picture.
    nonisolated private static let maxPixels = 4096
    nonisolated static let maxKept = 400
    nonisolated static let missingTTL: TimeInterval = 60
    nonisolated static let maxMissing = 512
    nonisolated static let maxDiskFiles = 256
    nonisolated static let maxDiskBytes = 16 * 1_048_576
    nonisolated static let maxDiskAge: TimeInterval = 30 * 24 * 3600

    private static var kept: [String: Icon] = [:]
    /// Oldest first (LRU order).
    private static var keptOrder: [String] = []
    private static var loading: Set<String> = []
    /// Ones that couldn't be read, aged out after `missingTTL` and bounded by `maxMissing`.
    private static var missing: [String: Date] = [:]

    // MARK: Where one may be

    nonisolated private static func isPicture(_ path: String) -> Bool { [".png", ".svg"].contains { path.lowercased().hasSuffix($0) } }

    /// A file on this Mac.
    nonisolated static func isFile(_ logo: String) -> Bool { logo.hasPrefix("/") && isPicture(logo) }

    /// On the server Antigravity's marketplace is on, or in OpenAI's public repository of plugins, and nowhere else.
    nonisolated static func isWeb(_ logo: String) -> Bool {
        guard let parts = URLComponents(string: logo), parts.scheme == "https",
              parts.host == "www.gstatic.com" || logo.hasPrefix(ProjectPluginCatalog.codexHome), parts.user == nil, parts.password == nil,
              parts.port == nil else { return false }
        return isPicture(parts.path) && !parts.path.contains("/..")
    }

    // MARK: Approved public icons for MCP connectors and known remote providers

    private nonisolated struct ApprovedSiteSource: Sendable {
        /// Fixed, query-free, action-free HTTPS icon URLs (never built from user input, no HTML scraping).
        let urls: [String]
        /// Official provider domains whose remote HTTPS MCP endpoints map to this curated entry.
        let serverHosts: Set<String>
    }

    private nonisolated static let affixWords: Set<String> = ["mcp", "server", "connector", "plugin", "integration"]

    /// Strictly curated static public-provider allowlist (zero bundled assets, zero arbitrary-host DNS or HTML fetches).
    private nonisolated static let approvedSiteSources: [String: ApprovedSiteSource] = [
        "gmail": .init(urls: ["https://mail.google.com/favicon.ico"], serverHosts: ["mail.google.com"]),
        "google-drive": .init(urls: ["https://drive.google.com/favicon.ico"], serverHosts: ["drive.google.com"]),
        "google-calendar": .init(urls: ["https://calendar.google.com/favicon.ico"], serverHosts: ["calendar.google.com"]),
        "google-docs": .init(urls: ["https://docs.google.com/favicon.ico"], serverHosts: ["docs.google.com"]),
        "google-sheets": .init(urls: ["https://sheets.google.com/favicon.ico"], serverHosts: ["sheets.google.com"]),
        "google-slides": .init(urls: ["https://slides.google.com/favicon.ico"], serverHosts: ["slides.google.com"]),
        "microsoft-365": .init(urls: ["https://www.microsoft365.com/favicon.ico"], serverHosts: ["microsoft365.com", "www.microsoft365.com"]),
        "outlook": .init(urls: ["https://outlook.live.com/favicon.ico"], serverHosts: ["outlook.live.com"]),
        "onedrive": .init(urls: ["https://onedrive.live.com/favicon.ico"], serverHosts: ["onedrive.live.com"]),
        "microsoft-teams": .init(urls: ["https://teams.microsoft.com/favicon.ico"], serverHosts: ["teams.microsoft.com"]),
        "spotify": .init(urls: ["https://open.spotify.com/favicon.ico"], serverHosts: ["open.spotify.com", "spotify.com"]),
        "uber": .init(urls: ["https://www.uber.com/favicon.ico"], serverHosts: ["uber.com", "www.uber.com"]),
        "ticktick": .init(urls: ["https://ticktick.com/apple-touch-icon.png", "https://ticktick.com/favicon.ico"], serverHosts: ["ticktick.com"]),
        "composio": .init(urls: ["https://composio.dev/apple-touch-icon.png", "https://composio.dev/favicon.ico"], serverHosts: ["composio.dev"]),
        "claude-docs": .init(urls: ["https://docs.anthropic.com/favicon.ico"], serverHosts: ["docs.anthropic.com"]),
        "cloudflare": .init(urls: ["https://www.cloudflare.com/apple-touch-icon.png", "https://www.cloudflare.com/favicon.ico"], serverHosts: ["cloudflare.com", "www.cloudflare.com"]),
        "notion": .init(urls: ["https://www.notion.so/favicon.ico"], serverHosts: ["notion.so", "notion.com"]),
        "slack": .init(urls: ["https://slack.com/favicon.ico"], serverHosts: ["slack.com"]),
        "linear": .init(urls: ["https://linear.app/apple-touch-icon.png", "https://linear.app/favicon.ico"], serverHosts: ["linear.app"]),
        "github": .init(urls: ["https://github.com/apple-touch-icon.png", "https://github.com/favicon.ico"], serverHosts: ["github.com"]),
        "gitlab": .init(urls: ["https://gitlab.com/favicon.ico"], serverHosts: ["gitlab.com"]),
        "figma": .init(urls: ["https://www.figma.com/favicon.ico"], serverHosts: ["figma.com"]),
        "atlassian": .init(urls: ["https://www.atlassian.com/favicon.ico"], serverHosts: ["atlassian.com"]),
        "asana": .init(urls: ["https://asana.com/favicon.ico"], serverHosts: ["asana.com"]),
        "airtable": .init(urls: ["https://airtable.com/favicon.ico"], serverHosts: ["airtable.com"]),
        "dropbox": .init(urls: ["https://www.dropbox.com/favicon.ico"], serverHosts: ["dropbox.com"]),
        "box": .init(urls: ["https://www.box.com/favicon.ico"], serverHosts: ["box.com"]),
        "hubspot": .init(urls: ["https://www.hubspot.com/favicon.ico"], serverHosts: ["hubspot.com"]),
        "salesforce": .init(urls: ["https://www.salesforce.com/favicon.ico"], serverHosts: ["salesforce.com"]),
        "stripe": .init(urls: ["https://stripe.com/favicon.ico"], serverHosts: ["stripe.com"]),
        "sentry": .init(urls: ["https://sentry.io/favicon.ico"], serverHosts: ["sentry.io", "sentry.dev"]),
        "supabase": .init(urls: ["https://supabase.com/favicon.ico"], serverHosts: ["supabase.com"]),
        "vercel": .init(urls: ["https://vercel.com/favicon.ico"], serverHosts: ["vercel.com"]),
        "zapier": .init(urls: ["https://zapier.com/favicon.ico"], serverHosts: ["zapier.com"]),
        "canva": .init(urls: ["https://www.canva.com/favicon.ico"], serverHosts: ["canva.com"]),
        "zoom": .init(urls: ["https://zoom.us/favicon.ico"], serverHosts: ["zoom.us"]),
        "intercom": .init(urls: ["https://www.intercom.com/favicon.ico"], serverHosts: ["intercom.com"]),
        "zendesk": .init(urls: ["https://www.zendesk.com/favicon.ico"], serverHosts: ["zendesk.com"]),
        "datadog": .init(urls: ["https://www.datadoghq.com/favicon.ico"], serverHosts: ["datadoghq.com"]),
        "postman": .init(urls: ["https://www.postman.com/favicon.ico"], serverHosts: ["postman.com"]),
        "raycast": .init(urls: ["https://www.raycast.com/favicon.ico"], serverHosts: ["raycast.com"]),
        "todoist": .init(urls: ["https://todoist.com/favicon.ico"], serverHosts: ["todoist.com"]),
        "discord": .init(urls: ["https://discord.com/favicon.ico"], serverHosts: ["discord.com"]),
        "paypal": .init(urls: ["https://www.paypal.com/favicon.ico"], serverHosts: ["paypal.com"]),
        "shopify": .init(urls: ["https://www.shopify.com/favicon.ico"], serverHosts: ["shopify.com"]),
        "miro": .init(urls: ["https://miro.com/favicon.ico"], serverHosts: ["miro.com"]),
    ]

    private nonisolated static let connectorAliases: [String: String] = [
        "google drive": "google-drive",
        "gdrive": "google-drive",
        "google calendar": "google-calendar",
        "gcal": "google-calendar",
        "google docs": "google-docs",
        "gdocs": "google-docs",
        "google sheets": "google-sheets",
        "gsheets": "google-sheets",
        "google slides": "google-slides",
        "gslides": "google-slides",
        "microsoft 365": "microsoft-365",
        "microsoft365": "microsoft-365",
        "m365": "microsoft-365",
        "office 365": "microsoft-365",
        "office365": "microsoft-365",
        "sharepoint": "microsoft-365",
        "microsoft teams": "microsoft-teams",
        "teams": "microsoft-teams",
        "tick tick": "ticktick",
        "claude docs": "claude-docs",
        "anthropic docs": "claude-docs",
        "jira": "atlassian",
        "confluence": "atlassian",
    ]

    /// Static set of hosts approved for curated icon fetches and redirects (including Google's static icon CDN).
    private nonisolated static let approvedIconHosts: Set<String> = {
        var hosts: Set<String> = ["ssl.gstatic.com", "www.gstatic.com"]
        for source in approvedSiteSources.values {
            for raw in source.urls {
                if let host = URLComponents(string: raw)?.host?.lowercased() { hosts.insert(host) }
            }
            hosts.formUnion(source.serverHosts.map { $0.lowercased() })
        }
        return hosts
    }()

    /// Normalizes a plugin/server name by folding case/diacritics, turning punctuation into spaces, and stripping trailing/leading MCP affixes.
    nonisolated static func normalizedName(_ name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        let cleaned = folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        var words = String(cleaned).split(whereSeparator: \.isWhitespace).map(String.init)
        while words.count > 1, let last = words.last, affixWords.contains(last) { words.removeLast() }
        while words.count > 1, let first = words.first, affixWords.contains(first) { words.removeFirst() }
        return words.joined(separator: " ")
    }

    nonisolated static func isSite(_ logo: String) -> Bool { approvedSiteKey(logo) != nil }

    nonisolated static func approvedSiteKey(_ logo: String) -> String? {
        guard logo.hasPrefix(sitePrefix) else { return nil }
        let key = String(logo.dropFirst(sitePrefix.count))
        return approvedSiteSources[key] != nil ? key : nil
    }

    nonisolated static func approvedIconURLs(for logo: String) -> [URL] {
        guard let key = approvedSiteKey(logo), let source = approvedSiteSources[key] else { return [] }
        return source.urls.compactMap(URL.init(string:)).filter { isApprovedIconURL($0) }
    }

    /// Strict allowlist check for curated icon URLs and redirects: HTTPS only, approved host, no userinfo,
    /// no explicit port (optional default 443 on redirects), no query or fragment, and no action-like path.
    nonisolated static func isApprovedIconURL(_ url: URL, allowDefaultPort: Bool = false) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: true),
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              allowDefaultPort ? (parts.port == nil || parts.port == 443) : (parts.port == nil),
              parts.query == nil, parts.fragment == nil,
              let host = parts.host?.lowercased(), approvedIconHosts.contains(host),
              !LinkSafety.looksLikeAction(url) else { return false }
        return true
    }

    private nonisolated static func canonicalKey(forName name: String) -> String? {
        let normalized = normalizedName(name)
        guard !normalized.isEmpty else { return nil }
        let key = connectorAliases[normalized] ?? normalized
        return approvedSiteSources[key] != nil ? key : nil
    }

    private nonisolated static func canonicalKey(forServerHost rawHost: String) -> String? {
        let host = rawHost.lowercased()
        guard LinkSafety.parseAddress(host) == nil, LinkSafety.refusal(forHost: host) == nil else { return nil }
        for (key, source) in approvedSiteSources {
            if source.serverHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return key }
        }
        return nil
    }

    nonisolated static func siteLogo(forAppName name: String) -> String? {
        canonicalKey(forName: name).map { sitePrefix + $0 }
    }

    /// Resolves a curated `site:<key>` logo only for verified account connectors or remote HTTPS MCP servers
    /// on an allowlisted public provider host. Local stdio servers, private/tenant hosts, and unsafe URLs return `nil`
    /// (monogram fallback, zero DNS or outbound network requests).
    nonisolated static func siteLogo(forServerName name: String, target: String, isRemote: Bool, scope: AgentToolsScope) -> String? {
        if scope == .account { return siteLogo(forAppName: name) }
        guard isRemote else { return nil }
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: trimmed), parts.scheme?.lowercased() == "https",
              parts.user == nil, parts.password == nil, parts.port == nil,
              let host = parts.host, let key = canonicalKey(forServerHost: host) else { return nil }
        return sitePrefix + key
    }

    // MARK: Getting one

    /// The picture, when it is here; else it is on its way (`didLoad`).
    static func icon(_ logo: String?) -> Icon? {
        guard let logo else { return nil }
        if let icon = kept[logo] {
            touchKept(logo)
            return icon
        }
        load(logo)
        return nil
    }

    private static func touchKept(_ logo: String) {
        if keptOrder.last == logo { return }
        keptOrder.removeAll { $0 == logo }
        keptOrder.append(logo)
    }

    private static func storeKept(_ icon: Icon, for logo: String, limit: Int = maxKept) {
        kept[logo] = icon
        keptOrder.removeAll { $0 == logo }
        keptOrder.append(logo)
        while keptOrder.count > limit {
            let oldest = keptOrder.removeFirst()
            kept.removeValue(forKey: oldest)
        }
    }

    private static func pruneMissing(now: Date = Date()) {
        missing = missing.filter { now.timeIntervalSince($0.value) < missingTTL }
        if missing.count >= maxMissing {
            let drop = missing.sorted { $0.value < $1.value }.prefix(missing.count - maxMissing + 1).map(\.key)
            for key in drop { missing.removeValue(forKey: key) }
        }
    }

    private static func load(_ logo: String) {
        pruneMissing()
        guard isFile(logo) || isWeb(logo) || isSite(logo), !loading.contains(logo), missing[logo] == nil else { return }
        loading.insert(logo)
        Task { @MainActor in
            let icon = await read(logo)
            loading.remove(logo)
            guard let icon else {
                pruneMissing()
                missing[logo] = Date()
                return
            }
            missing[logo] = nil
            storeKept(icon, for: logo)
            NotificationCenter.default.post(name: didLoad, object: logo)
        }
    }

    private static func read(_ logo: String) async -> Icon? {
        if isSite(logo) {
            let file = await AgentToolsFiles.offMain { cacheFile(logo) }
            if let file, let icon = await AgentToolsFiles.offMain({ readCachedSite(from: file) }) { return icon }
            guard let icon = await fetchApprovedSite(logo) else { return nil }
            if let file {
                await AgentToolsFiles.offMain { writeCachedSite(icon, to: file) }
            }
            return icon
        }
        guard isWeb(logo) else {
            return await AgentToolsFiles.offMain {
                let url = URL(fileURLWithPath: logo)
                guard let size = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), size.isRegularFile == true, size.fileSize ?? .max <= maxBytes else { return nil }
                return (try? Data(contentsOf: url)).flatMap(made)
            }
        }
        let file = await AgentToolsFiles.offMain { cacheFile(logo) }
        if let file, let icon = await AgentToolsFiles.offMain({ (try? Data(contentsOf: file)).flatMap(made) }) { return icon }
        guard let url = URL(string: logo), let data = try? await fetch(url) else { return nil }
        return await AgentToolsFiles.offMain {
            guard let icon = made(data) else { return nil }
            if let file {
                let dir = file.deletingLastPathComponent()
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try? data.write(to: file, options: .atomic)
                pruneDiskCache(in: dir)
            }
            return icon
        }
    }

    private static func fetchApprovedSite(_ logo: String) async -> Icon? {
        let urls = approvedIconURLs(for: logo)
        guard !urls.isEmpty else { return nil }
        if testFetch == nil {
            guard !AereLaunchOptions.current.isXCTestHost, AereSettings.shared.agentsEnabled else { return nil }
        }
        for url in urls {
            if let icon = await fetchApprovedSiteIcon(url) { return icon }
        }
        return nil
    }

    private static func fetchApprovedSiteIcon(_ url: URL) async -> Icon? {
        guard isApprovedIconURL(url) else { return nil }
        let data: Data?
        if let testFetch {
            guard let raw = try? await testFetch(url), raw.count <= SiteIconFetch.maxBytes else { return nil }
            data = raw
        } else {
            guard !AereLaunchOptions.current.isXCTestHost, AereSettings.shared.agentsEnabled else { return nil }
            switch await SiteIconFetch.download(url, redirects: ApprovedSiteRedirectGuard()) {
            case .success(let raw): data = raw
            case .failure: data = nil
            }
        }
        guard let data else { return nil }
        return await AgentToolsFiles.offMain { madeSiteIcon(data) }
    }

    /// Reads a sanitized cached site icon from `file`, dropping expired entries.
    nonisolated static func readCachedSite(from file: URL, maxAge: TimeInterval = maxDiskAge, now: Date = Date()) -> Icon? {
        guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .contentModificationDateKey]),
              values.isRegularFile == true, (values.fileSize ?? .max) <= SiteIconFetch.maxBytes else { return nil }
        if let modified = values.contentModificationDate, now.timeIntervalSince(modified) > maxAge {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        guard let data = try? Data(contentsOf: file), let icon = madeSiteIcon(data) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
        return icon
    }

    /// Writes a sanitized re-encoded PNG site icon atomically to `file` and enforces aggregate cache limits.
    @discardableResult
    nonisolated static func writeCachedSite(_ icon: Icon, to file: URL, maxFiles: Int = maxDiskFiles, maxTotalBytes: Int = maxDiskBytes,
                                            maxAge: TimeInterval = maxDiskAge, now: Date = Date()) -> Bool {
        guard let png = pngData(icon.image), !SiteIconFetch.isBlank(png) else { return false }
        let dir = file.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try png.write(to: file, options: .atomic)
            try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
            pruneDiskCache(in: dir, maxFiles: maxFiles, maxTotalBytes: maxTotalBytes, maxAge: maxAge, now: now)
            return true
        } catch {
            return false
        }
    }

    /// Deletes expired files and evicts oldest-modified entries until count and total bytes stay within budget.
    nonisolated static func pruneDiskCache(in directory: URL, maxFiles: Int = maxDiskFiles, maxTotalBytes: Int = maxDiskBytes,
                                           maxAge: TimeInterval = maxDiskAge, now: Date = Date()) {
        let manager = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let items = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return }
        var kept: [(url: URL, size: Int, date: Date)] = []
        var total = 0
        for url in items {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            let size = values.fileSize ?? 0
            let date = values.contentModificationDate ?? .distantPast
            if now.timeIntervalSince(date) > maxAge {
                try? manager.removeItem(at: url)
                continue
            }
            kept.append((url, size, date))
            total += size
        }
        guard kept.count > maxFiles || total > maxTotalBytes else { return }
        kept.sort { $0.date < $1.date }
        var remaining = kept.count
        for entry in kept {
            guard remaining > maxFiles || total > maxTotalBytes else { break }
            try? manager.removeItem(at: entry.url)
            remaining -= 1
            total -= entry.size
        }
    }

    private static func fetch(_ url: URL) async throws -> Data {
        if let testFetch { return try await testFetch(url) }
        // (Tests never ask the web.)
        guard !AereLaunchOptions.current.isXCTestHost else { throw CancellationError() }
        return try await ProjectPluginDownload.get(url, limit: maxBytes, staysOnHost: true, tries: 6)
    }

    /// Nil in tests (unless an explicit directory is supplied): they leave nothing behind.
    nonisolated static func cacheFile(_ logo: String, in directory: URL? = nil) -> URL? {
        let base: URL
        if let directory {
            base = directory
        } else {
            guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
                  let caches = try? FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true) else { return nil }
            base = caches.appendingPathComponent(Bundle.main.bundleIdentifier ?? "Aere", isDirectory: true)
                .appendingPathComponent("Plugin Icons", isDirectory: true)
        }
        let name = SHA256.hash(data: Data(logo.utf8)).map { String(format: "%02x", $0) }.joined()
        return base.appendingPathComponent(name)
    }

    // MARK: Making it small

    /// The picture in `data`, no larger than it is ever drawn.
    nonisolated static func made(_ data: Data) -> Icon? {
        guard let context = makeContext() else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: side * 2,
                                        kCGImageSourceCreateThumbnailWithTransform: true]
        if let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 {
            guard CGImageSourceGetType(source) as String? == "public.png",
                  let size = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = size[kCGImagePropertyPixelWidth] as? Int, let height = size[kCGImagePropertyPixelHeight] as? Int,
                  max(width, height) <= maxPixels,
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                  let place = fittedRect(CGSize(width: image.width, height: image.height)) else { return nil }
            context.draw(image, in: place)
        } else {
            // (Drawings: ImageIO doesn't read them. Nothing else is tried.)
            guard String(decoding: data.prefix(4096), as: UTF8.self).contains("<svg"), let image = NSImage(data: data), image.isValid,
                  let place = fittedRect(image.size) else { return nil }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            image.draw(in: place, from: .zero, operation: .sourceOver, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
        }
        return finishIcon(context)
    }

    /// Decodes a fetched site icon (ImageIO raster allow-list only — never SVG) into `side × side`, picking the largest frame.
    nonisolated static func madeSiteIcon(_ data: Data) -> Icon? {
        guard data.count <= SiteIconFetch.maxBytes else { return nil }
        let probeOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, probeOptions),
              let type = CGImageSourceGetType(source) as String?, SiteIconFetch.allowedTypes.contains(type) else { return nil }
        var best = -1
        var bestArea = 0
        for index in 0..<min(CGImageSourceGetCount(source), 16) {
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, probeOptions) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, height > 0, max(width, height) <= maxPixels else { continue }
            if width * height > bestArea {
                bestArea = width * height
                best = index
            }
        }
        let thumbOptions: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: side * 2,
                                             kCGImageSourceCreateThumbnailWithTransform: true]
        guard best >= 0, let image = CGImageSourceCreateThumbnailAtIndex(source, best, thumbOptions as CFDictionary),
              let context = makeContext(),
              let place = fittedRect(CGSize(width: image.width, height: image.height)) else { return nil }
        context.draw(image, in: place)
        guard let icon = finishIcon(context), let png = pngData(icon.image), !SiteIconFetch.isBlank(png) else { return nil }
        return icon
    }

    nonisolated private static func makeContext() -> CGContext? {
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        return context
    }

    nonisolated private static func fittedRect(_ size: CGSize) -> CGRect? {
        guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { return nil }
        let whole = CGRect(x: 0, y: 0, width: side, height: side)
        let scale = min(whole.width / size.width, whole.height / size.height), width = size.width * scale, height = size.height * scale
        return CGRect(x: (whole.width - width) / 2, y: (whole.height - height) / 2, width: width, height: height)
    }

    nonisolated private static func finishIcon(_ context: CGContext) -> Icon? {
        guard let image = context.makeImage(), let pixels = context.data else { return nil }
        let bytes = pixels.assumingMemoryBound(to: UInt8.self), row = context.bytesPerRow, middle = side / 2, edge = 2
        func alpha(_ x: Int, _ y: Int) -> UInt8 { bytes[y * row + x * 4 + 3] }
        // Match SiteIconFetch.isBlank threshold (alpha <= 12 is effectively invisible).
        var hasInk = false
        for y in 0..<side where !hasInk {
            for x in 0..<side where alpha(x, y) > 12 {
                hasInk = true
                break
            }
        }
        guard hasInk else { return nil }
        defer { withExtendedLifetime(context) {} }
        let edges = [alpha(middle, edge), alpha(middle, side - 1 - edge), alpha(edge, middle), alpha(side - 1 - edge, middle)]
        return Icon(image: image, fillsTile: edges.allSatisfy { $0 > 240 })
    }

    nonisolated static func pngData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    static var keptKeysForTests: [String] { keptOrder }
    static var missingCountForTests: Int { missing.count }
    static func storeKeptForTests(_ icon: Icon, for logo: String, limit: Int = maxKept) { storeKept(icon, for: logo, limit: limit) }
    static func touchKeptForTests(_ logo: String) { if kept[logo] != nil { touchKept(logo) } }
    static func recordMissingForTests(_ logo: String, at date: Date) {
        pruneMissing()
        missing[logo] = date
    }
    static func pruneMissingForTests(now: Date = Date()) { pruneMissing(now: now) }

    static func resetForTests() {
        kept = [:]
        keptOrder = []
        loading = []
        missing = [:]
        testFetch = nil
    }
}

/// Restricts redirects to approved public icon hosts over HTTPS with no query, fragment, credentials, or action paths.
nonisolated final class ApprovedSiteRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private static let maxRedirects = 3
    private let lock = NSLock()
    private var count = 0

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        let next = lock.withLock {
            count += 1
            return count
        }
        guard next <= Self.maxRedirects, let url = request.url,
              ProjectPluginIcons.isApprovedIconURL(url, allowDefaultPort: true) else {
            return completionHandler(nil)
        }
        var clean = request
        clean.httpShouldHandleCookies = false
        clean.setValue(nil, forHTTPHeaderField: "Referer")
        clean.setValue(nil, forHTTPHeaderField: "Cookie")
        clean.setValue(nil, forHTTPHeaderField: "Authorization")
        completionHandler(clean)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completionHandler(.performDefaultHandling, nil)
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}

/// A plugin's picture on a white tile (many are black, and wouldn't be seen on dark paper), or its first letter.
enum ProjectPluginPicture {
    static func draw(_ ctx: CGContext, _ name: String, logo: String?, in rect: NSRect, dark: Bool, radius: CGFloat? = nil) {
        let radius = radius ?? rect.height * 0.24
        let tile = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        guard let icon = ProjectPluginIcons.icon(logo) else { return drawLetter(ctx, name, tile: tile, in: rect, dark: dark) }
        draw(ctx, image: icon.image, fillsTile: icon.fillsTile, tile: tile, in: rect, dark: dark)
    }

    static func draw(_ ctx: CGContext, image: CGImage, fillsTile: Bool, in rect: NSRect, dark: Bool, radius: CGFloat? = nil) {
        let radius = radius ?? rect.height * 0.24
        let tile = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        draw(ctx, image: image, fillsTile: fillsTile, tile: tile, in: rect, dark: dark)
    }

    private static func draw(_ ctx: CGContext, image: CGImage, fillsTile: Bool, tile: CGPath, in rect: NSRect, dark: Bool) {
        ctx.saveGState()
        ctx.addPath(tile)
        ctx.clip()
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(rect)
        let place = fillsTile ? rect : rect.insetBy(dx: rect.width * 0.17, dy: rect.height * 0.17)
        // (The views are flipped, pictures aren't.)
        ctx.translateBy(x: 0, y: place.minY + place.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .high
        ctx.draw(image, in: place)
        ctx.restoreGState()
        ScribbleFlat.stroke(ctx, tile, .rule, width: 1, dark: dark)
    }

    private static let tints: [AereTheme.Swatch] = [
        .init(light: 0xF3DED8, dark: 0x4A2F2A), .init(light: 0xDCE4F5, dark: 0x2B3756), .init(light: 0xDDEBDD, dark: 0x2A4232),
        .init(light: 0xF4E8CC, dark: 0x4A3F24), .init(light: 0xE8DEF0, dark: 0x3E3050),
    ]

    private static func drawLetter(_ ctx: CGContext, _ name: String, tile: CGPath, in rect: NSRect, dark: Bool) {
        ScribbleFlat.fill(ctx, tile, tints[AereTheme.seed(for: name) % tints.count], dark: dark)
        let letter = NSAttributedString(string: String(name.prefix(1)).uppercased(), attributes: [
            .font: AereTheme.nsTitleFont(size: rect.height * 0.5, weight: .bold), .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark),
        ])
        let size = letter.size()
        letter.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
    }
}

/// The picture of something a project has: a plugin's own (it blends in when it comes later than the view), or a drawing of a
/// tool, a skill or a folder, on a tile. A red mark at its corner: it needs the person.
final class ProjectItemPictureView: ScribbleDrawnView {
    enum Face: Equatable {
        case plugin(name: String, logo: String?)
        case glyph(ScribbleGlyph)

        var logo: String? {
            if case .plugin(_, let logo) = self { return logo }
            return nil
        }
    }

    var face: Face { didSet { if face != oldValue { needsDisplay = true } } }
    /// It is turned off.
    var isDim = false { didSet { if isDim != oldValue { needsDisplay = true } } }
    var needsYou = false { didSet { if needsYou != oldValue { needsDisplay = true } } }
    private var observer: NSObjectProtocol?

    /// Room round the tile for the mark.
    private static let room: CGFloat = 6

    init(_ face: Face) {
        self.face = face
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(false)
        observer = NotificationCenter.default.addObserver(forName: ProjectPluginIcons.didLoad, object: nil, queue: .main) { [weak self] note in
            let logo = note.object as? String
            MainActor.assumeIsolated { self?.came(logo) }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit { observer.map(NotificationCenter.default.removeObserver) }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Its tile fills `tile`.
    func place(_ tile: NSRect) { frame = tile.insetBy(dx: -Self.room, dy: -Self.room) }

    private func came(_ logo: String?) {
        guard let logo, logo == face.logo else { return }
        if window != nil, !AereTheme.reduceMotion {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.2
            layer?.add(fade, forKey: "aere.pluginPicture")
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance), tile = bounds.insetBy(dx: Self.room + 0.5, dy: Self.room + 0.5)
        ctx.saveGState()
        if isDim {
            ctx.setAlpha(ScribbleFlat.dimmed)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        switch face {
        case .plugin(let name, let logo):
            ProjectPluginPicture.draw(ctx, name, logo: logo, in: tile, dark: dark)
        case .glyph(let glyph):
            let radius = tile.height * 0.24
            ScribbleFlat.fill(ctx, CGPath(roundedRect: tile, cornerWidth: radius, cornerHeight: radius, transform: nil), .settingsField, dark: dark)
            let inset = tile.width * 0.16
            ScribbleFlat.stroke(ctx, glyph.path(in: tile.insetBy(dx: inset, dy: inset), seed: AereTheme.seed(for: glyph.rawValue)), .ink,
                                width: tile.width > 40 ? 1.7 : 1.4, dark: dark)
        }
        if isDim { ctx.endTransparencyLayer() }
        ctx.restoreGState()
        guard needsYou else { return }
        let side: CGFloat = tile.width > 40 ? 16 : 13, mark = CGRect(x: tile.maxX - side * 0.62, y: tile.minY - side * 0.38, width: side, height: side)
        ScribbleFlat.fill(ctx, CGPath(ellipseIn: mark.insetBy(dx: -1.5, dy: -1.5), transform: nil), .card, dark: dark)
        ScribbleFlat.fill(ctx, CGPath(ellipseIn: mark, transform: nil), .accent, dark: dark)
        let line = CGMutablePath()
        line.addLines(between: [CGPoint(x: mark.midX, y: mark.minY + side * 0.25), CGPoint(x: mark.midX, y: mark.minY + side * 0.55)])
        line.addLines(between: [CGPoint(x: mark.midX, y: mark.maxY - side * 0.25), CGPoint(x: mark.midX, y: mark.maxY - side * 0.245)])
        ScribbleFlat.stroke(ctx, line, .settingsOnTile, width: side * 0.13, dark: dark)
    }
}

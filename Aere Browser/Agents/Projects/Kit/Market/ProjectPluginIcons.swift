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
import Dispatch
import Foundation
import ImageIO
import Network
import Security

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

    // MARK: Explicit allowlisted public favicons (zero arbitrary domains, zero HTML scraping, zero bundled icons)

    nonisolated static let faviconHost = "www.google.com"
    nonisolated static let faviconPath = "/s2/favicons"
    /// Exact redirect hosts permitted when resolving a `www.google.com/s2/favicons` request.
    nonisolated static let faviconRedirectHosts: Set<String> = [
        "www.google.com", "t0.gstatic.com", "t1.gstatic.com", "t2.gstatic.com", "t3.gstatic.com", "www.gstatic.com",
    ]
    /// Exact public domains permitted for live favicon lookup via Google's public favicon service.
    /// Never uses wildcards, private hosts, or arbitrary user-supplied domains.
    nonisolated static let approvedFaviconDomains: Set<String> = [
        // Beta 60 screenshot connectors
        "docs.anthropic.com", "claude.ai", "composio.dev", "ticktick.com", "uber.com",
        "sheets.google.com", "slides.google.com", "docs.google.com", "calendar.google.com",
        "mail.google.com", "drive.google.com", "microsoft365.com", "open.spotify.com",
        // Common popular public connectors
        "cloudflare.com", "context7.com", "github.com", "gitlab.com", "slack.com",
        "linear.app", "notion.so", "figma.com", "stripe.com", "sentry.io",
        "supabase.com", "vercel.com", "atlassian.com", "dropbox.com", "asana.com",
        "airtable.com", "discord.com", "zoom.us", "hubspot.com", "intercom.com",
        "zapier.com", "box.com", "salesforce.com", "zendesk.com", "datadoghq.com",
        "postman.com", "raycast.com", "todoist.com", "canva.com", "paypal.com",
        "shopify.com", "miro.com",
    ]

    /// Exact normalized connector names -> exact domain in `approvedFaviconDomains`.
    /// Deliberately excludes bare generic words ("docs", "sheets", "slides", "calendar", "drive", "mail").
    private nonisolated static let nameToFaviconDomain: [String: String] = [
        "claude docs": "docs.anthropic.com",
        "claude doc": "docs.anthropic.com",
        "anthropic docs": "docs.anthropic.com",
        "claude": "claude.ai",
        "anthropic": "claude.ai",
        "composio": "composio.dev",
        "ticktick": "ticktick.com",
        "tick tick": "ticktick.com",
        "uber": "uber.com",
        "google sheets": "sheets.google.com",
        "gsheets": "sheets.google.com",
        "google slides": "slides.google.com",
        "gslides": "slides.google.com",
        "google docs": "docs.google.com",
        "gdocs": "docs.google.com",
        "microsoft 365": "microsoft365.com",
        "microsoft365": "microsoft365.com",
        "m365": "microsoft365.com",
        "office 365": "microsoft365.com",
        "office365": "microsoft365.com",
        "spotify": "open.spotify.com",
        "google calendar": "calendar.google.com",
        "gcal": "calendar.google.com",
        "gmail": "mail.google.com",
        "google mail": "mail.google.com",
        "google drive": "drive.google.com",
        "gdrive": "drive.google.com",
        "cloudflare": "cloudflare.com",
        "context7": "context7.com",
        "github": "github.com",
        "gitlab": "gitlab.com",
        "slack": "slack.com",
        "linear": "linear.app",
        "notion": "notion.so",
        "figma": "figma.com",
        "stripe": "stripe.com",
        "sentry": "sentry.io",
        "supabase": "supabase.com",
        "vercel": "vercel.com",
        "atlassian": "atlassian.com",
        "jira": "atlassian.com",
        "confluence": "atlassian.com",
        "dropbox": "dropbox.com",
        "asana": "asana.com",
        "airtable": "airtable.com",
        "discord": "discord.com",
        "zoom": "zoom.us",
        "hubspot": "hubspot.com",
        "intercom": "intercom.com",
        "zapier": "zapier.com",
        "box": "box.com",
        "salesforce": "salesforce.com",
        "zendesk": "zendesk.com",
        "datadog": "datadoghq.com",
        "postman": "postman.com",
        "raycast": "raycast.com",
        "todoist": "todoist.com",
        "canva": "canva.com",
        "paypal": "paypal.com",
        "shopify": "shopify.com",
        "miro": "miro.com",
    ]

    /// Exact approved public MCP/homepage hostnames -> canonical domain in `approvedFaviconDomains`.
    private nonisolated static let hostToFaviconDomain: [String: String] = [
        "gmail.mcp.claude.com": "mail.google.com",
        "gmailmcp.googleapis.com": "mail.google.com",
        "drive.mcp.claude.com": "drive.google.com",
        "calendar.mcp.claude.com": "calendar.google.com",
        "docs.mcp.claude.com": "docs.google.com",
        "sheets.mcp.claude.com": "sheets.google.com",
        "slides.mcp.claude.com": "slides.google.com",
        "mcp.cloudflare.com": "cloudflare.com",
        "docs.mcp.cloudflare.com": "cloudflare.com",
        "www.cloudflare.com": "cloudflare.com",
        "mcp.composio.dev": "composio.dev",
        "mcp.linear.app": "linear.app",
        "mcp.notion.com": "notion.so",
        "mcp.notion.so": "notion.so",
        "www.notion.so": "notion.so",
        "mcp.slack.com": "slack.com",
        "mcp.stripe.com": "stripe.com",
        "mcp.sentry.dev": "sentry.io",
        "mcp.figma.com": "figma.com",
        "api.figma.com": "figma.com",
        "www.figma.com": "figma.com",
        "mcp.vercel.com": "vercel.com",
        "mcp.supabase.com": "supabase.com",
        "mcp.atlassian.com": "atlassian.com",
        "www.atlassian.com": "atlassian.com",
        "mcp.ticktick.com": "ticktick.com",
        "mcp.uber.com": "uber.com",
        "www.uber.com": "uber.com",
        "mcp.spotify.com": "open.spotify.com",
        "mcp.githubcopilot.com": "github.com",
        "api.githubcopilot.com": "github.com",
        "www.microsoft365.com": "microsoft365.com",
        "www.dropbox.com": "dropbox.com",
        "www.box.com": "box.com",
        "www.hubspot.com": "hubspot.com",
        "www.salesforce.com": "salesforce.com",
        "www.canva.com": "canva.com",
        "www.intercom.com": "intercom.com",
        "www.zendesk.com": "zendesk.com",
        "www.datadoghq.com": "datadoghq.com",
        "www.postman.com": "postman.com",
        "www.raycast.com": "raycast.com",
        "www.paypal.com": "paypal.com",
        "www.shopify.com": "shopify.com",
    ]

    /// True ONLY for a pinned HTTPS Google favicon URL targeting an exact domain in `approvedFaviconDomains`.
    nonisolated static func isFaviconWeb(_ logo: String) -> Bool {
        guard let parts = URLComponents(string: logo),
              parts.scheme == "https",
              parts.host == faviconHost,
              parts.path == faviconPath,
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.fragment == nil,
              let items = parts.queryItems, items.count == 2 else { return false }
        let dict = Dictionary(items.compactMap { item in item.value.map { (item.name, $0) } }, uniquingKeysWith: { _, _ in "" })
        guard let domain = dict["domain"], let size = dict["sz"],
              size == "128" || size == "64",
              domain == domain.lowercased(),
              approvedFaviconDomains.contains(domain),
              LinkSafety.parseAddress(domain) == nil, LinkSafety.refusal(forHost: domain) == nil else { return false }
        return true
    }

    /// Builds a pinned live favicon URL ONLY for an exact domain in `approvedFaviconDomains`.
    nonisolated static func faviconLogo(forDomain domain: String) -> String? {
        let lower = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let canonical = hostToFaviconDomain[lower] ?? lower
        guard approvedFaviconDomains.contains(canonical),
              LinkSafety.parseAddress(canonical) == nil, LinkSafety.refusal(forHost: canonical) == nil else { return nil }
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = faviconHost
        parts.path = faviconPath
        parts.queryItems = [
            URLQueryItem(name: "domain", value: canonical),
            URLQueryItem(name: "sz", value: "128"),
        ]
        return parts.url?.absoluteString
    }

    /// Builds a pinned live favicon URL for an exact known public connector name, or `nil`.
    nonisolated static func faviconLogo(forName name: String) -> String? {
        let key = normalizedName(name)
        guard let domain = nameToFaviconDomain[key] else { return nil }
        return faviconLogo(forDomain: domain)
    }

    /// Builds a pinned live favicon URL for an exact allowlisted HTTPS homepage URL, or `nil`.
    nonisolated static func faviconLogo(forHomepage url: URL?) -> String? {
        guard let url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https",
              parts.user == nil, parts.password == nil, parts.port == nil,
              let host = parts.host?.lowercased() else { return nil }
        return faviconLogo(forDomain: host)
    }

    /// Builds a pinned live favicon URL for an exact allowlisted remote HTTPS MCP endpoint URL, or `nil`.
    nonisolated static func faviconLogo(forServerTarget target: String, isRemote: Bool) -> String? {
        guard isRemote else { return nil }
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: trimmed),
              parts.scheme?.lowercased() == "https",
              parts.user == nil, parts.password == nil, parts.port == nil,
              let host = parts.host?.lowercased(),
              approvedServerHosts.contains(host) else { return nil }
        return faviconLogo(forDomain: host)
    }

    // MARK: Marketplace name matching and server provenance gating

    private nonisolated static let affixWords: Set<String> = ["mcp", "server", "connector", "plugin", "integration"]

    /// Exact public MCP endpoint hostnames allowed to fetch a remote marketplace web logo.
    /// Never uses wildcard subdomains, so unverified tenant or custom hosts never trigger outbound requests.
    nonisolated static let approvedServerHosts: Set<String> = [
        "mcp.cloudflare.com",
        "docs.mcp.cloudflare.com",
        "mcp.composio.dev",
        "mcp.linear.app",
        "mcp.notion.com",
        "mcp.notion.so",
        "mcp.slack.com",
        "mcp.stripe.com",
        "mcp.sentry.dev",
        "mcp.figma.com",
        "api.figma.com",
        "mcp.vercel.com",
        "mcp.supabase.com",
        "mcp.atlassian.com",
        "mcp.ticktick.com",
        "mcp.uber.com",
        "mcp.spotify.com",
        "mcp.githubcopilot.com",
        "api.githubcopilot.com",
        "gmail.mcp.claude.com",
        "gmailmcp.googleapis.com",
        "drive.mcp.claude.com",
        "calendar.mcp.claude.com",
        "docs.mcp.claude.com",
        "sheets.mcp.claude.com",
        "slides.mcp.claude.com",
        "mcp.claude.com",
        "docs.anthropic.com",
        "mail.google.com",
        "drive.google.com",
        "calendar.google.com",
        "docs.google.com",
        "sheets.google.com",
        "slides.google.com",
        "www.microsoft365.com",
        "open.spotify.com",
        "uber.com",
        "www.uber.com",
        "ticktick.com",
        "composio.dev",
        "cloudflare.com",
        "www.cloudflare.com",
        "linear.app",
        "notion.so",
        "www.notion.so",
        "slack.com",
        "github.com",
        "gitlab.com",
        "figma.com",
        "www.figma.com",
        "atlassian.com",
        "www.atlassian.com",
        "asana.com",
        "airtable.com",
        "dropbox.com",
        "www.dropbox.com",
        "box.com",
        "www.box.com",
        "hubspot.com",
        "www.hubspot.com",
        "salesforce.com",
        "www.salesforce.com",
        "stripe.com",
        "sentry.io",
        "supabase.com",
        "vercel.com",
        "zapier.com",
        "canva.com",
        "www.canva.com",
        "zoom.us",
        "intercom.com",
        "www.intercom.com",
        "zendesk.com",
        "www.zendesk.com",
        "datadoghq.com",
        "www.datadoghq.com",
        "postman.com",
        "www.postman.com",
        "raycast.com",
        "www.raycast.com",
        "todoist.com",
        "discord.com",
        "paypal.com",
        "www.paypal.com",
        "shopify.com",
        "www.shopify.com",
        "miro.com",
    ]

    /// Normalizes a plugin/server name by folding case/diacritics, turning punctuation into spaces, and stripping trailing/leading MCP affixes.
    nonisolated static func normalizedName(_ name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        let cleaned = folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        var words = String(cleaned).split(whereSeparator: \.isWhitespace).map(String.init)
        while words.count > 1, let last = words.last, affixWords.contains(last) { words.removeLast() }
        while words.count > 1, let first = words.first, affixWords.contains(first) { words.removeFirst() }
        return words.joined(separator: " ")
    }

    /// True only when a server may use remote marketplace/favicon web logos:
    /// - Must be remote (`isRemote == true`).
    /// - For `scope == .account`: allows either an empty target placeholder or an HTTPS endpoint whose **exact**
    ///   hostname is in `approvedServerHosts` (no userinfo, no explicit port). Non-empty unapproved/private/HTTP
    ///   targets are rejected even when the server name starts with `claude.ai `.
    /// - For other scopes: requires an HTTPS endpoint whose **exact** hostname is in `approvedServerHosts`.
    /// Local stdio commands and custom/private/unverified endpoints always return `false`.
    nonisolated static func mayFetchWebLogo(forServerTarget target: String, isRemote: Bool, scope: AgentToolsScope) -> Bool {
        guard isRemote else { return false }
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        if scope == .account, trimmed.isEmpty { return true }
        guard let parts = URLComponents(string: trimmed), parts.scheme?.lowercased() == "https",
              parts.user == nil, parts.password == nil, parts.port == nil,
              let host = parts.host?.lowercased(),
              LinkSafety.parseAddress(host) == nil, LinkSafety.refusal(forHost: host) == nil else { return false }
        return approvedServerHosts.contains(host)
    }

    /// Returns `logo` only if it is a file on this Mac or a permitted marketplace / allowlisted favicon web URL.
    /// Web logos are omitted entirely for disallowed rows so a retained face or remote key can never fetch after LRU/disk eviction.
    static func permittedLogo(_ logo: String?, allowWebFetch: Bool) -> String? {
        guard let logo else { return nil }
        if isFile(logo) { return logo }
        guard isWeb(logo) || isFaviconWeb(logo), allowWebFetch else { return nil }
        return logo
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
        guard isFile(logo) || isWeb(logo) || isFaviconWeb(logo), !loading.contains(logo), missing[logo] == nil else { return }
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
        let isFavicon = isFaviconWeb(logo)
        guard isWeb(logo) || isFavicon else {
            return await AgentToolsFiles.offMain {
                let url = URL(fileURLWithPath: logo)
                guard let size = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), size.isRegularFile == true, size.fileSize ?? .max <= maxBytes else { return nil }
                return (try? Data(contentsOf: url)).flatMap { made($0, allowSVG: true) }
            }
        }
        let allowSVG = !isFavicon
        let file = await AgentToolsFiles.offMain { cacheFile(logo) }
        if let file, let icon = await AgentToolsFiles.offMain({ readCachedIcon(from: file, allowSVG: allowSVG) }) { return icon }
        guard let url = URL(string: logo), let data = try? await fetch(url) else { return nil }
        return await AgentToolsFiles.offMain {
            guard let icon = made(data, allowSVG: allowSVG) else { return nil }
            if let file {
                writeCachedIcon(data, to: file, allowSVG: allowSVG)
            }
            return icon
        }
    }

    /// Reads a cached marketplace or favicon icon from `file`, dropping expired entries and renewing recency on valid hits.
    /// Pass `allowSVG: false` for favicons so cached bytes are restricted to the bounded ImageIO raster decoder.
    nonisolated static func readCachedIcon(from file: URL, maxAge: TimeInterval = maxDiskAge, now: Date = Date(), allowSVG: Bool = true) -> Icon? {
        guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .contentModificationDateKey]),
              values.isRegularFile == true, (values.fileSize ?? .max) <= maxBytes else { return nil }
        if let modified = values.contentModificationDate, now.timeIntervalSince(modified) > maxAge {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        guard let data = try? Data(contentsOf: file), let icon = made(data, allowSVG: allowSVG) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
        return icon
    }

    /// Writes validated icon bytes atomically to `file` and enforces aggregate disk cache budgets.
    @discardableResult
    nonisolated static func writeCachedIcon(_ data: Data, to file: URL, maxFiles: Int = maxDiskFiles, maxTotalBytes: Int = maxDiskBytes,
                                            maxAge: TimeInterval = maxDiskAge, now: Date = Date(), allowSVG: Bool = true) -> Bool {
        guard data.count <= maxBytes, made(data, allowSVG: allowSVG) != nil else { return false }
        let dir = file.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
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

    /// True only when a connected peer IP literal classifies strictly as `.publicAddress` (never loopback/private/link-local/etc.).
    nonisolated static func isPublicPeerAddress(_ address: String) -> Bool {
        let trimmed = address.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard let parsed = LinkSafety.parseAddress(trimmed) else { return false }
        return LinkSafety.classify(parsed) == .publicAddress
    }

    /// True only when a favicon request or redirect hop uses HTTPS on an exact host in `faviconRedirectHosts`,
    /// with no userinfo, no explicit port, and passing `LinkSafety` and `FilterListManager.isAllowedURL`.
    nonisolated static func isPermittedFaviconRedirect(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil, url.port == nil,
              let host = url.host?.lowercased(),
              faviconRedirectHosts.contains(host),
              LinkSafety.parseAddress(host) == nil, LinkSafety.refusal(forHost: host) == nil,
              FilterListManager.isAllowedURL(url, allowLoopbackHTTP: false) else { return false }
        return true
    }

    /// Converts a validated `LinkSafety.Address` into an `NWEndpoint.Host` IP literal so `NWConnection` never performs a second DNS lookup.
    nonisolated static func endpointHost(for address: LinkSafety.Address) -> NWEndpoint.Host? {
        switch address {
        case .v4(let value):
            var big = value.bigEndian
            return withUnsafeBytes(of: &big) { raw in
                IPv4Address(Data(raw)).map(NWEndpoint.Host.ipv4)
            }
        case .v6(let bytes):
            guard bytes.count == 16 else { return nil }
            return IPv6Address(Data(bytes)).map(NWEndpoint.Host.ipv6)
        }
    }

    /// Resolves `url`'s exact allowlisted host and verifies EVERY returned address is strictly `.publicAddress`,
    /// returning the hostname (for TLS SNI + X.509 verification) and the IP literal `NWConnection` must connect to directly.
    nonisolated static func validatedPublicHost(for url: URL) -> (hostname: String, endpointHost: NWEndpoint.Host)? {
        guard isPermittedFaviconRedirect(url),
              let host = url.host?.lowercased(),
              let addresses = LinkSafety.resolve(host), !addresses.isEmpty else { return nil }
        for address in addresses {
            guard LinkSafety.classify(address) == .publicAddress else { return nil }
        }
        guard let target = endpointHost(for: addresses[0]) else { return nil }
        return (host, target)
    }

    /// Resolves `host` off the main actor and returns true only when every address is strictly `.publicAddress`.
    nonisolated static func resolvesToPublicFaviconHost(_ url: URL) -> Bool {
        validatedPublicHost(for: url) != nil
    }

    /// Cookie-free, HTTPS-only favicon fetcher built on `NWConnection` bound directly to the validated public IP literal
    /// (zero second DNS lookup, closing the DNS-rebinding window) while preserving TLS SNI and X.509 hostname verification
    /// for the exact allowlisted hostname. Also requires positive `currentPath?.remoteEndpoint` public-IP evidence before
    /// sending any HTTP bytes, enforces a strict pre-append streaming byte cap, and rejects cookies, redirects off
    /// `faviconRedirectHosts`, and >3 hops.
    nonisolated final class PinnedIconFetcher: @unchecked Sendable {
        enum HTTPParseResult: Equatable {
            case ok(Data)
            case redirect(URL)
        }

        static let maxHeaderBytes = 16 * 1024
        static let chunkedOverheadAllowance = 32 * 1024
        private static let queue = DispatchQueue(label: "aere.pluginIcons.pinnedFetch", qos: .utility)

        private let limit: Int
        private let maxRedirects: Int
        private let lock = NSLock()
        private var data = Data()
        private var failure: Error?

        init(limit: Int, maxRedirects: Int = 3) {
            self.limit = limit
            self.maxRedirects = maxRedirects
        }

        var bufferedByteCountForTests: Int { lock.withLock { data.count } }
        var hasFailedForTests: Bool { lock.withLock { failure != nil } }

        /// Appends `chunk` only if no prior error occurred and `data.count + chunk.count <= limit` (checked before appending).
        @discardableResult
        func appendChunk(_ chunk: Data) -> Bool {
            lock.withLock {
                if failure != nil { return false }
                if chunk.count > limit - data.count {
                    failure = URLError(.dataLengthExceedsMaximum)
                    data.removeAll(keepingCapacity: false)
                    return false
                }
                data.append(chunk)
                return true
            }
        }

        /// Rejects empty or non-public peer address lists and clears buffered data on failure.
        func recordPeerAddresses(_ addresses: [String]) -> Bool {
            lock.withLock {
                guard failure == nil, !addresses.isEmpty else {
                    if failure == nil { failure = URLError(.badURL) }
                    data.removeAll(keepingCapacity: false)
                    return false
                }
                for address in addresses where !ProjectPluginIcons.isPublicPeerAddress(address) {
                    failure = URLError(.badURL)
                    data.removeAll(keepingCapacity: false)
                    return false
                }
                return true
            }
        }

        private static func hasControlCharacter(_ string: String) -> Bool {
            string.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
        }

        static func buildHTTPRequest(for url: URL, hostname: String) -> Data? {
            guard !hasControlCharacter(hostname),
                  let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
            let path = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
            let target = parts.percentEncodedQuery.map { "\(path)?\($0)" } ?? path
            guard !hasControlCharacter(target), target.hasPrefix("/") else { return nil }
            let request = "GET \(target) HTTP/1.1\r\n"
                + "Host: \(hostname)\r\n"
                + "Connection: close\r\n"
                + "User-Agent: AereBrowser\r\n"
                + "Accept: image/png,image/webp,image/x-icon,image/*;q=0.8\r\n\r\n"
            return Data(request.utf8)
        }

        /// Parses an HTTP/1.0 or HTTP/1.1 response strictly enforcing `maxHeaderBytes` and body `limit` before appending.
        static func parseHTTPResponse(_ raw: Data, baseURL: URL, limit: Int) -> Result<HTTPParseResult, URLError> {
            let separator = Data([0x0D, 0x0A, 0x0D, 0x0A])
            guard let headerRange = raw.range(of: separator),
                  headerRange.lowerBound <= maxHeaderBytes else {
                return .failure(URLError(.badServerResponse))
            }
            let headerText = String(decoding: raw[..<headerRange.lowerBound], as: UTF8.self)
            let lines = headerText.components(separatedBy: "\r\n")
            guard let statusLine = lines.first else { return .failure(URLError(.badServerResponse)) }
            let statusParts = statusLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard statusParts.count >= 2,
                  statusParts[0] == "HTTP/1.1" || statusParts[0] == "HTTP/1.0",
                  let statusCode = Int(statusParts[1]) else {
                return .failure(URLError(.badServerResponse))
            }
            var headers: [String: String] = [:]
            var contentLength: Int?
            for line in lines.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { return .failure(URLError(.badServerResponse)) }
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if key == "content-length" {
                    guard let parsed = Int(value), parsed >= 0, parsed <= limit else { return .failure(URLError(.dataLengthExceedsMaximum)) }
                    if let existing = contentLength, existing != parsed { return .failure(URLError(.badServerResponse)) }
                    contentLength = parsed
                }
                headers[key] = value
            }
            if [301, 302, 303, 307, 308].contains(statusCode) {
                guard let location = headers["location"], !location.isEmpty, !hasControlCharacter(location),
                      let next = URL(string: location, relativeTo: baseURL)?.absoluteURL else {
                    return .failure(URLError(.badURL))
                }
                return .success(.redirect(next))
            }
            guard statusCode == 200 else { return .failure(URLError(.badServerResponse)) }
            let rawBody = raw[headerRange.upperBound...]
            if let encoding = headers["transfer-encoding"]?.lowercased() {
                guard encoding == "chunked" else { return .failure(URLError(.cannotDecodeContentData)) }
                guard let decoded = decodeChunked(Data(rawBody), limit: limit) else { return .failure(URLError(.dataLengthExceedsMaximum)) }
                guard !decoded.isEmpty else { return .failure(URLError(.badServerResponse)) }
                return .success(.ok(decoded))
            }
            if let contentLength, rawBody.count != contentLength { return .failure(URLError(.badServerResponse)) }
            guard rawBody.count <= limit else { return .failure(URLError(.dataLengthExceedsMaximum)) }
            guard !rawBody.isEmpty else { return .failure(URLError(.badServerResponse)) }
            return .success(.ok(Data(rawBody)))
        }

        private static func decodeChunked(_ input: Data, limit: Int) -> Data? {
            var output = Data()
            var index = input.startIndex
            let crlf = Data([0x0D, 0x0A])
            while index < input.endIndex {
                guard let lineEnd = input[index...].range(of: crlf) else { return nil }
                let sizeToken = String(decoding: input[index..<lineEnd.lowerBound], as: UTF8.self)
                    .split(separator: ";", maxSplits: 1)[0]
                    .trimmingCharacters(in: .whitespaces)
                guard let chunkSize = Int(sizeToken, radix: 16), chunkSize >= 0 else { return nil }
                index = lineEnd.upperBound
                if chunkSize == 0 { return output }
                guard chunkSize <= limit - output.count,
                      input.endIndex - index >= chunkSize + 2 else { return nil }
                let chunkEnd = input.index(index, offsetBy: chunkSize)
                guard input[chunkEnd] == 0x0D, input[input.index(after: chunkEnd)] == 0x0A else { return nil }
                output.append(input[index..<chunkEnd])
                index = input.index(chunkEnd, offsetBy: 2)
            }
            return nil
        }

        func fetch(url initialURL: URL) async throws -> Data {
            var currentURL = initialURL
            for hop in 0...maxRedirects {
                let target = currentURL
                guard let resolved = await AgentToolsFiles.offMain({ ProjectPluginIcons.validatedPublicHost(for: target) }) else {
                    throw URLError(.badURL)
                }
                guard let requestBytes = Self.buildHTTPRequest(for: target, hostname: resolved.hostname) else {
                    throw URLError(.unsupportedURL)
                }
                let rawResponse = try await performHop(endpointHost: resolved.endpointHost, hostname: resolved.hostname, requestBytes: requestBytes)
                switch Self.parseHTTPResponse(rawResponse, baseURL: target, limit: limit) {
                case .success(.ok(let body)):
                    return body
                case .success(.redirect(let nextURL)):
                    guard hop < maxRedirects, ProjectPluginIcons.isPermittedFaviconRedirect(nextURL) else {
                        throw URLError(.badURL)
                    }
                    currentURL = nextURL
                case .failure(let error):
                    throw error
                }
            }
            throw URLError(.httpTooManyRedirects)
        }

        private func performHop(endpointHost: NWEndpoint.Host, hostname: String, requestBytes: Data) async throws -> Data {
            let maxRawBytes = Self.maxHeaderBytes + limit + Self.chunkedOverheadAllowance
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, hostname)
            sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
            let tcp = NWProtocolTCP.Options()
            tcp.connectionTimeout = 8
            let params = NWParameters(tls: tls, tcp: tcp)
            let connection = NWConnection(to: .hostPort(host: endpointHost, port: .https), using: params)
            let hopBuffer = PinnedIconFetcher(limit: maxRawBytes, maxRedirects: 0)

            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let doneLock = NSLock()
                    var finished = false
                    var timeoutWork: DispatchWorkItem?
                    func finish(_ result: Result<Data, Error>) {
                        let shouldResume = doneLock.withLock { () -> Bool in
                            guard !finished else { return false }
                            finished = true
                            return true
                        }
                        guard shouldResume else { return }
                        timeoutWork?.cancel()
                        connection.cancel()
                        continuation.resume(with: result)
                    }
                    let timer = DispatchWorkItem { finish(.failure(URLError(.timedOut))) }
                    timeoutWork = timer
                    Self.queue.asyncAfter(deadline: .now() + 15, execute: timer)

                    func receiveNext() {
                        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { content, _, isComplete, error in
                            if let content, !content.isEmpty {
                                guard hopBuffer.appendChunk(content) else {
                                    return finish(.failure(URLError(.dataLengthExceedsMaximum)))
                                }
                            }
                            if let error {
                                return finish(.failure(error))
                            }
                            if isComplete {
                                let collected = hopBuffer.lock.withLock {
                                    let out = hopBuffer.data
                                    hopBuffer.data.removeAll(keepingCapacity: false)
                                    return out
                                }
                                return finish(.success(collected))
                            }
                            receiveNext()
                        }
                    }

                    connection.stateUpdateHandler = { state in
                        switch state {
                        case .ready:
                            guard case .hostPort(let remoteHost, _) = connection.currentPath?.remoteEndpoint else {
                                return finish(.failure(URLError(.badURL)))
                            }
                            let peer: String? = switch remoteHost {
                            case .ipv4(let v4): "\(v4)"
                            case .ipv6(let v6): "\(v6)"
                            case .name: nil
                            @unknown default: nil
                            }
                            guard let peer, hopBuffer.recordPeerAddresses([peer]) else {
                                return finish(.failure(URLError(.badURL)))
                            }
                            connection.send(content: requestBytes, completion: .contentProcessed { error in
                                if let error { return finish(.failure(error)) }
                                receiveNext()
                            })
                        case .failed(let error):
                            finish(.failure(error))
                        case .cancelled:
                            finish(.failure(CancellationError()))
                        default:
                            break
                        }
                    }
                    connection.start(queue: Self.queue)
                }
            } onCancel: {
                connection.cancel()
            }
        }
    }

    private static func fetch(_ url: URL) async throws -> Data {
        if let testFetch { return try await testFetch(url) }
        // (Tests never ask the web, and nothing is fetched while Agents are off.)
        guard !AereLaunchOptions.current.isXCTestHost, AereSettings.shared.agentsEnabled else { throw CancellationError() }
        if isFaviconWeb(url.absoluteString) {
            return try await PinnedIconFetcher(limit: SiteIconFetch.maxBytes, maxRedirects: 3).fetch(url: url)
        }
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
    /// Pass `allowSVG: false` for favicons so untrusted responses and cached bytes stay strictly on the bounded ImageIO raster path.
    nonisolated static func made(_ data: Data, allowSVG: Bool = true) -> Icon? {
        guard let context = makeContext() else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: side * 2,
                                        kCGImageSourceCreateThumbnailWithTransform: true]
        if let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 {
            guard let type = CGImageSourceGetType(source) as String?, SiteIconFetch.allowedTypes.contains(type),
                  let size = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = size[kCGImagePropertyPixelWidth] as? Int, let height = size[kCGImagePropertyPixelHeight] as? Int,
                  max(width, height) <= maxPixels,
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                  let place = fittedRect(CGSize(width: image.width, height: image.height)) else { return nil }
            context.draw(image, in: place)
        } else {
            // (Drawings: ImageIO doesn't read them. Never entered for favicons.)
            guard allowSVG, String(decoding: data.prefix(4096), as: UTF8.self).contains("<svg"), let image = NSImage(data: data), image.isValid,
                  let place = fittedRect(image.size) else { return nil }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            image.draw(in: place, from: .zero, operation: .sourceOver, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
        }
        return finishIcon(context)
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
        /// A remote host's icon bytes (or monogram fallback when `image` is nil).
        case remote(name: String, key: String?, image: NSImage?, isWhole: Bool)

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
        case .remote(let name, _, let image, let isWhole):
            guard ScribblePen.isFiniteRect(tile), tile.width > 0, tile.height > 0 else { break }
            if let cgImage = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                ProjectPluginPicture.draw(ctx, image: cgImage, fillsTile: isWhole, in: tile, dark: dark)
            } else {
                ProjectPluginPicture.draw(ctx, name, logo: nil, in: tile, dark: dark)
            }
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

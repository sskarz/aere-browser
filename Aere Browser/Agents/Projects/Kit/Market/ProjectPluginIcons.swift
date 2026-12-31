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
    nonisolated static let maxHTMLBytes = 128 * 1024
    nonisolated static let sitePrefix = "site:"
    /// A small file can be a huge picture.
    nonisolated private static let maxPixels = 4096
    private static let maxKept = 400

    private static var kept: [String: Icon] = [:]
    private static var loading: Set<String> = []
    /// Ones that couldn't be read: not asked for again until Aere starts again, or the web is there for another look.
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

    // MARK: Site icons for MCP servers and account connectors

    private nonisolated static let nameSuffixes: Set<String> = ["mcp", "server", "connector", "plugin", "integration"]
    private nonisolated static let proxySuffixes = ["claude.com", "anthropic.com", "chatgpt.com", "openai.com"]
    private nonisolated static let multiPartSuffixes: Set<String> = [
        // Multi-tenant PaaS hosts: keep the app's own subdomain.
        "workers.dev", "vercel.app", "netlify.app", "fly.dev", "onrender.com", "railway.app",
        "run.app", "herokuapp.com", "github.io", "pages.dev", "azurewebsites.net", "appspot.com",
        // Common country-code second-level public suffixes.
        "co.uk", "org.uk", "ac.uk", "gov.uk", "com.au", "net.au", "org.au", "co.jp", "ne.jp", "or.jp",
        "com.br", "co.nz", "co.in", "co.za", "co.kr", "com.mx", "com.sg", "com.hk", "co.il", "com.tw",
    ]
    /// Official public HTTPS domains for URL-less account connectors and well-known services (zero bundled assets).
    private nonisolated static let knownConnectorDomains: [String: String] = [
        "gmail": "mail.google.com",
        "google drive": "drive.google.com",
        "gdrive": "drive.google.com",
        "google calendar": "calendar.google.com",
        "gcal": "calendar.google.com",
        "google docs": "docs.google.com",
        "gdocs": "docs.google.com",
        "google sheets": "sheets.google.com",
        "gsheets": "sheets.google.com",
        "google slides": "slides.google.com",
        "gslides": "slides.google.com",
        "microsoft 365": "www.microsoft365.com",
        "microsoft365": "www.microsoft365.com",
        "m365": "www.microsoft365.com",
        "office 365": "www.microsoft365.com",
        "office365": "www.microsoft365.com",
        "outlook": "outlook.live.com",
        "onedrive": "onedrive.live.com",
        "sharepoint": "www.microsoft365.com",
        "microsoft teams": "teams.microsoft.com",
        "teams": "teams.microsoft.com",
        "spotify": "open.spotify.com",
        "uber": "uber.com",
        "ticktick": "ticktick.com",
        "tick tick": "ticktick.com",
        "composio": "composio.dev",
        "claude docs": "docs.anthropic.com",
        "anthropic docs": "docs.anthropic.com",
        "cloudflare": "cloudflare.com",
        "notion": "www.notion.so",
        "slack": "slack.com",
        "linear": "linear.app",
        "github": "github.com",
        "gitlab": "gitlab.com",
        "figma": "www.figma.com",
        "jira": "www.atlassian.com",
        "confluence": "www.atlassian.com",
        "atlassian": "www.atlassian.com",
        "asana": "asana.com",
        "airtable": "airtable.com",
        "dropbox": "www.dropbox.com",
        "box": "www.box.com",
        "hubspot": "www.hubspot.com",
        "salesforce": "www.salesforce.com",
        "stripe": "stripe.com",
        "sentry": "sentry.io",
        "supabase": "supabase.com",
        "vercel": "vercel.com",
        "zapier": "zapier.com",
        "canva": "www.canva.com",
        "zoom": "zoom.us",
        "intercom": "www.intercom.com",
        "zendesk": "www.zendesk.com",
        "datadog": "www.datadoghq.com",
        "postman": "www.postman.com",
        "raycast": "www.raycast.com",
        "todoist": "todoist.com",
        "discord": "discord.com",
        "paypal": "www.paypal.com",
        "shopify": "www.shopify.com",
        "miro": "miro.com",
    ]

    /// Normalizes a plugin/server name by folding case/diacritics, turning punctuation into spaces, and stripping trailing MCP suffixes.
    nonisolated static func normalizedName(_ name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        let cleaned = folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        var words = String(cleaned).split(whereSeparator: \.isWhitespace).map(String.init)
        while words.count > 1, let last = words.last, nameSuffixes.contains(last) { words.removeLast() }
        return words.joined(separator: " ")
    }

    nonisolated static func isSite(_ logo: String) -> Bool { siteHost(logo) != nil }

    nonisolated static func siteHost(_ logo: String) -> String? {
        guard logo.hasPrefix(sitePrefix) else { return nil }
        let host = String(logo.dropFirst(sitePrefix.count)).lowercased()
        return isSafeSiteHost(host) ? host : nil
    }

    /// Strict public DNS hostname check: ASCII labels only, no IP literals, no localhost/private/intranet names.
    nonisolated static func isSafeSiteHost(_ rawHost: String) -> Bool {
        let host = rawHost.lowercased()
        guard !host.isEmpty, host.count <= 253, host == rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return false }
        guard host.utf8.allSatisfy({ ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2D || $0 == 0x2E }) else { return false }
        guard LinkSafety.parseAddress(host) == nil, LinkSafety.refusal(forHost: host) == nil else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }
        for label in labels {
            guard (1...63).contains(label.count), !label.hasPrefix("-"), !label.hasSuffix("-") else { return false }
        }
        guard let tld = labels.last, tld.count >= 2, tld.utf8.allSatisfy({ $0 >= 0x61 && $0 <= 0x7A }) else { return false }
        return true
    }

    /// HTTPS only, no userinfo, no explicit port (or optional default 443 on redirects), safe public hostname.
    nonisolated static func isSafeSiteIconURL(_ url: URL, allowDefaultPort: Bool = false) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: true),
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              allowDefaultPort ? (parts.port == nil || parts.port == 443) : (parts.port == nil),
              let host = parts.host, isSafeSiteHost(host) else { return false }
        return true
    }

    nonisolated static func registrableDomain(of host: String) -> String {
        let labels = host.lowercased().split(separator: ".").map(String.init)
        guard labels.count > 2 else { return labels.joined(separator: ".") }
        let tail2 = labels.suffix(2).joined(separator: ".")
        return multiPartSuffixes.contains(tail2) ? labels.suffix(3).joined(separator: ".") : tail2
    }

    nonisolated static func isConnectorProxyHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        return proxySuffixes.contains { lower == $0 || lower.hasSuffix("." + $0) }
    }

    nonisolated static func siteLogo(forHost rawHost: String) -> String? {
        let host = rawHost.lowercased()
        return isSafeSiteHost(host) ? sitePrefix + host : nil
    }

    nonisolated static func siteLogo(forServerURL raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: text), parts.scheme?.lowercased() == "https",
              parts.user == nil, parts.password == nil, parts.port == nil,
              let host = parts.host, isSafeSiteHost(host) else { return nil }
        return siteLogo(forHost: registrableDomain(of: host))
    }

    nonisolated static func knownConnectorDomain(for name: String) -> String? {
        knownConnectorDomains[normalizedName(name)]
    }

    nonisolated static func siteLogo(forAppName name: String) -> String? {
        knownConnectorDomain(for: name).flatMap(siteLogo(forHost:))
    }

    /// Resolves a `site:<domain>` logo for an MCP server: well-known domain for account connectors,
    /// registrable domain for safe HTTPS server URLs, and well-known domain for URL-less/stdio matches.
    /// Explicit unsafe URLs (HTTP, IP literals, localhost, private hosts, userinfo, ports) return `nil`.
    nonisolated static func siteLogo(forServerName name: String, target: String, isRemote: Bool, scope: AgentToolsScope) -> String? {
        if scope == .account, let known = siteLogo(forAppName: name) { return known }
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return siteLogo(forAppName: name) }
        if isRemote || trimmed.contains("://") {
            guard let parts = URLComponents(string: trimmed), parts.scheme?.lowercased() == "https",
                  parts.user == nil, parts.password == nil, parts.port == nil,
                  let host = parts.host, isSafeSiteHost(host) else { return nil }
            if isConnectorProxyHost(host) { return siteLogo(forAppName: name) ?? siteLogo(forHost: registrableDomain(of: host)) }
            return siteLogo(forHost: registrableDomain(of: host))
        }
        return siteLogo(forAppName: name)
    }

    /// Extracts up to two safe HTTPS `<link rel="icon|apple-touch-icon">` candidates from HTML, reusing `SiteIconCandidates`.
    nonisolated static func htmlIconCandidates(in html: String, at pageURL: URL, excluding tried: Set<URL> = []) -> [URL] {
        guard let host = pageURL.host(percentEncoded: false), isSafeSiteHost(host) else { return [] }
        let origin = "https://\(host.lowercased())"
        let base = htmlTags("base", in: html, most: 1).first?["href"].flatMap { URL(string: $0, relativeTo: pageURL) } ?? pageURL
        let declared = Array(htmlTags("link", in: html, most: 200).compactMap { link -> DeclaredIcon? in
            let rel = link["rel"]?.lowercased() ?? ""
            guard !Set(rel.split(whereSeparator: \.isWhitespace).map(String.init)).isDisjoint(with: ["icon", "apple-touch-icon", "apple-touch-icon-precomposed"]),
                  let href = link["href"]?.trimmingCharacters(in: .whitespacesAndNewlines), !href.isEmpty, href.utf8.count <= 2048,
                  let url = URL(string: href, relativeTo: base)?.absoluteURL else { return nil }
            return DeclaredIcon(href: url.absoluteString, rel: String(rel.prefix(64)), sizes: String((link["sizes"] ?? "").prefix(64)), type: String((link["type"] ?? "").prefix(64)))
        }.prefix(16))
        return Array(SiteIconCandidates.ordered(declared, origin: origin).urls.filter { isSafeSiteIconURL($0) && !tried.contains($0) }.prefix(2))
    }

    private nonisolated static func htmlTags(_ name: String, in html: String, most: Int) -> [[String: String]] {
        var found: [[String: String]] = [], rest = html[...]
        while found.count < most, let start = rest.range(of: "<" + name, options: .caseInsensitive) {
            rest = rest[start.upperBound...]
            guard rest.first?.isWhitespace == true else { continue }
            var quote: Character?
            let tag = rest.prefix(3000).prefix { letter in
                if let open = quote { if letter == open { quote = nil } } else if letter == "\"" || letter == "'" { quote = letter } else if letter == ">" { return false }
                return true
            }
            found.append(htmlAttributes(String(tag)))
        }
        return found
    }

    private nonisolated static func htmlAttributes(_ text: String) -> [String: String] {
        var found: [String: String] = [:], rest = text[...]
        while true {
            rest = rest.drop { $0.isWhitespace || $0 == "/" || $0 == "=" }
            let name = rest.prefix { !$0.isWhitespace && $0 != "=" && $0 != "/" }
            guard !name.isEmpty else { return found }
            rest = rest[name.endIndex...].drop(while: \.isWhitespace)
            guard rest.first == "=" else { continue }
            rest = rest.dropFirst().drop(while: \.isWhitespace)
            let value: Substring
            if let quote = rest.first, quote == "\"" || quote == "'" {
                value = rest.dropFirst().prefix { $0 != quote }
                rest = rest[value.endIndex...].dropFirst()
            } else {
                value = rest.prefix { !$0.isWhitespace }
                rest = rest[value.endIndex...]
            }
            if found[name.lowercased()] == nil { found[name.lowercased()] = String(value).replacing("&amp;", with: "&") }
        }
    }

    // MARK: Getting one

    /// The picture, when it is here; else it is on its way (`didLoad`).
    static func icon(_ logo: String?) -> Icon? {
        guard let logo else { return nil }
        if let icon = kept[logo] { return icon }
        load(logo)
        return nil
    }

    private static func load(_ logo: String) {
        guard isFile(logo) || isWeb(logo) || isSite(logo), !loading.contains(logo), missing[logo].map({ Date().timeIntervalSince($0) > 60 }) ?? true else { return }
        loading.insert(logo)
        Task { @MainActor in
            let icon = await read(logo)
            loading.remove(logo)
            guard let icon else { return missing[logo] = Date() }
            missing[logo] = nil
            if kept.count >= maxKept { kept = [:] }
            kept[logo] = icon
            NotificationCenter.default.post(name: didLoad, object: logo)
        }
    }

    private static func read(_ logo: String) async -> Icon? {
        if let host = siteHost(logo) {
            let file = await AgentToolsFiles.offMain { cacheFile(logo) }
            if let file, let icon = await AgentToolsFiles.offMain({ readCachedSite(from: file) }) { return icon }
            guard let icon = await fetchSite(host: host) else { return nil }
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
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: file, options: .atomic)
            }
            return icon
        }
    }

    private static func fetchSite(host: String) async -> Icon? {
        guard isSafeSiteHost(host) else { return nil }
        if testFetch == nil {
            guard !AereLaunchOptions.current.isXCTestHost else { return nil }
            let isPublic = await AgentToolsFiles.offMain { LinkSafety.resolvesToPublicAddresses(host) }
            guard isPublic else { return nil }
        }
        let origin = "https://\(host)"
        let direct = ["/apple-touch-icon.png", "/favicon.ico"].compactMap { URL(string: origin + $0) }
        for url in direct {
            if let icon = await fetchSiteIcon(url) { return icon }
        }
        guard let home = URL(string: origin + "/"), let html = await fetchSiteHTML(home) else { return nil }
        let candidates = htmlIconCandidates(in: html, at: home, excluding: Set(direct))
        for url in candidates {
            if testFetch == nil, let candidateHost = url.host(percentEncoded: false), candidateHost.lowercased() != host {
                let isPublic = await AgentToolsFiles.offMain { LinkSafety.resolvesToPublicAddresses(candidateHost) }
                guard isPublic else { continue }
            }
            if let icon = await fetchSiteIcon(url) { return icon }
        }
        return nil
    }

    private static func fetchSiteIcon(_ url: URL) async -> Icon? {
        guard isSafeSiteIconURL(url) else { return nil }
        let data: Data?
        if let testFetch {
            guard let raw = try? await testFetch(url), raw.count <= SiteIconFetch.maxBytes else { return nil }
            data = raw
        } else {
            guard !AereLaunchOptions.current.isXCTestHost else { return nil }
            switch await SiteIconFetch.download(url, redirects: SiteIconRedirectGuard()) {
            case .success(let raw): data = raw
            case .failure: data = nil
            }
        }
        guard let data else { return nil }
        return await AgentToolsFiles.offMain { madeSiteIcon(data) }
    }

    private static func fetchSiteHTML(_ url: URL) async -> String? {
        guard isSafeSiteIconURL(url) else { return nil }
        if let testFetch {
            guard let raw = try? await testFetch(url), raw.count <= maxHTMLBytes else { return nil }
            return String(decoding: raw, as: UTF8.self)
        }
        guard !AereLaunchOptions.current.isXCTestHost else { return nil }
        return await downloadHTML(url, redirects: SiteIconRedirectGuard())
    }

    private nonisolated static func downloadHTML(_ url: URL, redirects: SiteIconRedirectGuard) async -> String? {
        guard isSafeSiteIconURL(url) else { return nil }
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        request.setValue("text/html,application/xhtml+xml;q=0.9", forHTTPHeaderField: "Accept")
        do {
            let (bytes, response) = try await SiteIconFetch.session.bytes(for: request, delegate: redirects)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let final = http.url, isSafeSiteIconURL(final, allowDefaultPort: true) else {
                bytes.task.cancel()
                return nil
            }
            let type = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            guard type.contains("text/html") || type.contains("application/xhtml") else {
                bytes.task.cancel()
                return nil
            }
            if http.expectedContentLength > Int64(maxHTMLBytes) {
                bytes.task.cancel()
                return nil
            }
            var data = Data()
            data.reserveCapacity(Int(min(max(0, http.expectedContentLength), Int64(maxHTMLBytes))))
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxHTMLBytes {
                    bytes.task.cancel()
                    return nil
                }
            }
            return data.isEmpty ? nil : String(decoding: data, as: UTF8.self)
        } catch {
            return nil
        }
    }

    /// Reads a sanitized cached site icon from `file`.
    nonisolated static func readCachedSite(from file: URL) -> Icon? {
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              size.isRegularFile == true, (size.fileSize ?? .max) <= SiteIconFetch.maxBytes,
              let data = try? Data(contentsOf: file) else { return nil }
        return madeSiteIcon(data)
    }

    /// Writes a sanitized re-encoded PNG site icon atomically to `file`.
    @discardableResult
    nonisolated static func writeCachedSite(_ icon: Icon, to file: URL) -> Bool {
        guard let png = pngData(icon.image) else { return false }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try png.write(to: file, options: .atomic)
            return true
        } catch {
            return false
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
        // (Nothing at all: a drawing this Mac can't read.)
        guard stride(from: 0, to: side, by: 4).contains(where: { y in stride(from: 0, to: side, by: 4).contains { alpha($0, y) > 0 } }) else { return nil }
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

    static func resetForTests() {
        kept = [:]
        loading = []
        missing = [:]
        testFetch = nil
    }
}

/// Blocks non-HTTPS redirects, credentials, non-default ports, private/loopback hosts, and more than 3 redirects.
private nonisolated final class SiteIconRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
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
              ProjectPluginIcons.isSafeSiteIconURL(url, allowDefaultPort: true),
              let host = url.host(percentEncoded: false),
              LinkSafety.resolvesToPublicAddresses(host) else {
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

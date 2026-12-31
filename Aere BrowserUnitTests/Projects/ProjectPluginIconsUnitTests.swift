//
//  ProjectPluginIconsUnitTests.swift
//  Aere BrowserUnitTests
//
//  (Context tab redesign, 2026-12-26) The marketplaces' pictures of their plugins: which are taken from where, how one is made
//  small, and that a project keeps the ones its plugins have. No network.
//

import AppKit
import Foundation
import Network
import XCTest
@testable import Aere_Browser

@MainActor
final class ProjectPluginIconsUnitTests: AereUnitTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        ProjectPluginIcons.resetForTests()
        addTeardownBlock { MainActor.assumeIsolated { ProjectPluginIcons.resetForTests() } }
    }

    private func svg(_ body: String, size: String = "24") -> Data {
        Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(size)\" height=\"\(size)\" viewBox=\"0 0 24 24\">\(body)</svg>".utf8)
    }

    private func png(_ side: Int, inset: Int = 0) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: inset, y: inset, width: side - 2 * inset, height: side - 2 * inset))
        return try XCTUnwrap(NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage())).representation(using: .png, properties: [:]))
    }

    func testOnlyPicturesOfTheMarketplacesAreAskedFor() {
        for logo in ["https://www.gstatic.com/antigravity/plugins/a/logo.svg", "https://www.gstatic.com/a/b.PNG?v=1",
                     "https://raw.githubusercontent.com/openai/plugins/HEAD/plugins/a/assets/logo.png"] {
            XCTAssertTrue(ProjectPluginIcons.isWeb(logo), logo)
        }
        for logo in ["http://www.gstatic.com/a.png", "https://www.gstatic.com.evil.com/a.png", "https://x@www.gstatic.com/a.png", "https://www.gstatic.com:8443/a.png",
                     "https://www.gstatic.com/a.html", "https://www.gstatic.com/../a.png", "https://evil.com/a.png", "/a.png", "file:///a.png", "",
                     "https://raw.githubusercontent.com/someone/else/HEAD/a.png", "https://raw.githubusercontent.com/openai/plugins/HEAD/../../../someone/else/HEAD/a.png",
                     "https://raw.githubusercontent.com/openai/plugins/HEAD/a.html"] {
            XCTAssertFalse(ProjectPluginIcons.isWeb(logo), logo)
        }
        XCTAssertTrue(ProjectPluginIcons.isFile("/x/logo.png"))
        XCTAssertTrue(ProjectPluginIcons.isFile("/x/logo.svg"))
        for logo in ["logo.png", "/x/logo.pdf", "https://www.gstatic.com/a.png"] { XCTAssertFalse(ProjectPluginIcons.isFile(logo), logo) }
    }

    func testAPictureIsMadeSmallAndSaysWhetherItFillsItsTile() throws {
        let full = try XCTUnwrap(ProjectPluginIcons.made(try png(400)))
        XCTAssertEqual(full.image.width, ProjectPluginIcons.side)
        XCTAssertTrue(full.fillsTile)
        XCTAssertEqual(try XCTUnwrap(ProjectPluginIcons.made(try png(400, inset: 80))).fillsTile, false)
        // A drawing.
        XCTAssertEqual(ProjectPluginIcons.made(svg("<rect width=\"24\" height=\"24\" fill=\"#d00\"/>"))?.fillsTile, true)
        XCTAssertEqual(ProjectPluginIcons.made(svg("<circle cx=\"12\" cy=\"12\" r=\"6\"/>"))?.fillsTile, false)
        // Nothing to see, or no picture at all.
        XCTAssertNil(ProjectPluginIcons.made(svg("")))
        XCTAssertNil(ProjectPluginIcons.made(Data("<html>not found</html>".utf8)))
        XCTAssertNil(ProjectPluginIcons.made(Data()))
    }

    func testOneFromTheWebComesOnceAndIsKept() async throws {
        let logo = "https://www.gstatic.com/antigravity/a.png", picture = try png(64)
        var asked: [URL] = []
        ProjectPluginIcons.testFetch = { url in
            asked.append(url)
            return picture
        }
        XCTAssertNil(ProjectPluginIcons.icon("https://evil.com/a.png"))
        let came = expectation(forNotification: ProjectPluginIcons.didLoad, object: nil) { $0.object as? String == logo }
        XCTAssertNil(ProjectPluginIcons.icon(logo), "on its way")
        XCTAssertNil(ProjectPluginIcons.icon(logo))
        await fulfillment(of: [came], timeout: 5)
        XCTAssertNotNil(ProjectPluginIcons.icon(logo))
        XCTAssertEqual(asked.map(\.absoluteString), [logo])
    }

    func testAMarketplaceSaysWhoseItIs() {
        XCTAssertEqual(ProjectMarket.claude.agent, "claude")
        XCTAssertEqual(ProjectMarket.directory.agent, "claude")
        XCTAssertEqual(ProjectMarket.codex.agent, "codex")
        XCTAssertEqual(ProjectMarket.antigravity.agent, "antigravity")
        XCTAssertEqual(ProjectMarket.own("codex", "mine").agent, "codex")
        XCTAssertNil(ProjectMarket.repo("me/market").agent, "the person added it to Aere")
    }

    func testWhenANoteWasEditedIsShort() {
        let now = Date(timeIntervalSince1970: 1_797_400_000)
        func when(_ seconds: Double) -> String { ProjectContextListRowView.when(now.addingTimeInterval(-seconds), now: now) }
        XCTAssertEqual(when(5), "Now")
        XCTAssertEqual(when(130), "2m ago")
        XCTAssertEqual(when(3 * 3600 + 60), "3h ago")
        XCTAssertEqual(when(90_000), now.addingTimeInterval(-90_000).formatted(.dateTime.month(.abbreviated).day()))
        XCTAssertEqual(when(500 * 86_400), now.addingTimeInterval(-500 * 86_400).formatted(.dateTime.month(.abbreviated).day().year()))
    }

    // MARK: Marketplace name matching, server provenance, cache hygiene, and blank-raster rejection

    func testNormalizedNameStripsMCPSuffixesPrefixesAndPunctuation() {
        XCTAssertEqual(ProjectPluginIcons.normalizedName("Cloudflare MCP"), "cloudflare")
        XCTAssertEqual(ProjectPluginIcons.normalizedName("Cloudflare MCP Server"), "cloudflare")
        XCTAssertEqual(ProjectPluginIcons.normalizedName("cloudflare-mcp_connector"), "cloudflare")
        XCTAssertEqual(ProjectPluginIcons.normalizedName("github-mcp"), "github")
        XCTAssertEqual(ProjectPluginIcons.normalizedName("mcp-linear"), "linear")
        XCTAssertEqual(ProjectPluginIcons.normalizedName("notion_server"), "notion")
        XCTAssertEqual(ProjectPluginIcons.normalizedName("Linear Plugin"), "linear")
        XCTAssertEqual(ProjectPluginIcons.normalizedName("Notion Integration"), "notion")
        XCTAssertEqual(ProjectPluginIcons.normalizedName("Google Drive Connector"), "google drive")
        XCTAssertEqual(ProjectPluginIcons.normalizedName("Google Sheets"), "google sheets")
        XCTAssertEqual(ProjectPluginIcons.normalizedName("Microsoft 365"), "microsoft 365")
        XCTAssertEqual(ProjectPluginIcons.normalizedName("TickTick"), "ticktick")
        XCTAssertEqual(ProjectPluginIcons.normalizedName("Café MCP"), "cafe")
        XCTAssertEqual(ProjectPluginIcons.normalizedName("MCP"), "mcp", "affix-only names stay non-empty")
        XCTAssertEqual(ProjectPluginIcons.normalizedName("---"), "")
    }

    func testServerProvenanceUsesExactApprovedHostsOnly() {
        // Approved exact public MCP endpoints and account connectors may fetch remote marketplace logos.
        XCTAssertTrue(ProjectPluginIcons.mayFetchWebLogo(forServerTarget: "", isRemote: true, scope: .account))
        XCTAssertTrue(ProjectPluginIcons.mayFetchWebLogo(forServerTarget: "https://gmail.mcp.claude.com/mcp", isRemote: true, scope: .account))
        XCTAssertTrue(ProjectPluginIcons.mayFetchWebLogo(forServerTarget: "https://mcp.cloudflare.com/mcp", isRemote: true, scope: .everywhere))
        XCTAssertTrue(ProjectPluginIcons.mayFetchWebLogo(forServerTarget: "https://mcp.linear.app/sse", isRemote: true, scope: .everywhere))
        XCTAssertTrue(ProjectPluginIcons.mayFetchWebLogo(forServerTarget: "https://mcp.composio.dev/sse", isRemote: true, scope: .everywhere))

        // Rejected: wildcard/unverified subdomains, custom hosts, private/loopback/IPs, HTTP, userinfo, ports, and ALL local stdio
        // (including entries named `claude.ai …` with non-remote or unapproved endpoints).
        let rejected: [(target: String, isRemote: Bool, scope: AgentToolsScope)] = [
            ("https://tenant.cloudflare.com/mcp", true, .everywhere),
            ("https://evil.linear.app/sse", true, .everywhere),
            ("https://my-mcp.workers.dev/sse", true, .everywhere),
            ("https://mcp.acme-saas.io/sse", true, .everywhere),
            ("https://mcp.private-tenant.example.com/sse", true, .everywhere),
            ("https://192.168.1.5/mcp", true, .everywhere),
            ("https://127.0.0.1/mcp", true, .everywhere),
            ("https://169.254.169.254/latest/meta-data", true, .everywhere),
            ("http://mcp.cloudflare.com/mcp", true, .everywhere),
            ("https://mcp.cloudflare.com:8443/mcp", true, .everywhere),
            ("https://user:pass@mcp.cloudflare.com/mcp", true, .everywhere),
            ("https://localhost/mcp", true, .everywhere),
            ("https://printer.local/mcp", true, .everywhere),
            ("", true, .everywhere),
            ("npx -y cloudflare-mcp", false, .everywhere),
            ("node /tmp/local-gmail.js", false, .everywhere),
            ("node /tmp/local-gmail.js", false, .account),
            ("", false, .account),
            ("https://evil.example/mcp", true, .account),
            ("http://gmail.mcp.claude.com/mcp", true, .account),
            ("https://127.0.0.1/mcp", true, .account),
        ]
        for entry in rejected {
            XCTAssertFalse(ProjectPluginIcons.mayFetchWebLogo(forServerTarget: entry.target, isRemote: entry.isRemote, scope: entry.scope),
                           "\(entry.target) isRemote=\(entry.isRemote) scope=\(entry.scope)")
        }
        // Unverified site: strings are never accepted as web or file logos.
        for bogus in ["site:evil.com", "site:cloudflare", "site:gmail", "site:192.168.1.1"] {
            XCTAssertFalse(ProjectPluginIcons.isWeb(bogus), bogus)
            XCTAssertFalse(ProjectPluginIcons.isFile(bogus), bogus)
        }
    }

    func testPermittedLogoOmitsWebLogosForDisallowedRowsEvenWhenWarmCached() async throws {
        let webLogo = "https://www.gstatic.com/antigravity/cloudflare.png"
        let localLogo = "/tmp/cloudflare.png"
        var requested: [URL] = []
        let picture = try png(64)
        ProjectPluginIcons.testFetch = { url in
            requested.append(url)
            return picture
        }

        XCTAssertEqual(ProjectPluginIcons.permittedLogo(localLogo, allowWebFetch: false), localLogo, "local file never needs network")
        XCTAssertNil(ProjectPluginIcons.permittedLogo(webLogo, allowWebFetch: false), "cold web logo blocked when server is unapproved")
        XCTAssertNil(ProjectPluginIcons.icon(ProjectPluginIcons.permittedLogo(webLogo, allowWebFetch: false)))
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(requested.isEmpty)

        // Warm the web icon through an approved caller.
        let allowed = try XCTUnwrap(ProjectPluginIcons.permittedLogo(webLogo, allowWebFetch: true))
        let came = expectation(forNotification: ProjectPluginIcons.didLoad, object: nil) { $0.object as? String == webLogo }
        XCTAssertNil(ProjectPluginIcons.icon(allowed))
        await fulfillment(of: [came], timeout: 5)
        XCTAssertEqual(requested.map(\.absoluteString), [webLogo])

        // Even while warm-cached, disallowed rows omit the web URL entirely.
        let disallowedFace: ProjectItemPictureView.Face = .plugin(name: "Cloudflare", logo: ProjectPluginIcons.permittedLogo(webLogo, allowWebFetch: false))
        XCTAssertNil(disallowedFace.logo)

        // Evict the warm icon (no disk cache entry in XCTest) and reuse the retained face: zero fetches.
        let other = try XCTUnwrap(ProjectPluginIcons.made(picture))
        ProjectPluginIcons.storeKeptForTests(other, for: "evictor", limit: 1)
        XCTAssertEqual(ProjectPluginIcons.keptKeysForTests, ["evictor"])
        requested.removeAll()
        XCTAssertNil(ProjectPluginIcons.icon(disallowedFace.logo))
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(requested.isEmpty, "retained disallowed face must never fetch after eviction")
    }

    func testBlankAndTransparentRastersAreRejected() throws {
        for alpha in [CGFloat(0), CGFloat(8) / 255.0] {
            let ctx = try XCTUnwrap(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: alpha))
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            let blankPNG = try XCTUnwrap(NSBitmapImageRep(cgImage: try XCTUnwrap(ctx.makeImage())).representation(using: .png, properties: [:]))
            XCTAssertNil(ProjectPluginIcons.made(blankPNG), "alpha=\(alpha) should be rejected")
        }
    }

    func testCacheHygieneLRUExpiryAndDiskBudget() throws {
        let data = try png(64)
        let icon = try XCTUnwrap(ProjectPluginIcons.made(data))
        ProjectPluginIcons.storeKeptForTests(icon, for: "a", limit: 3)
        ProjectPluginIcons.storeKeptForTests(icon, for: "b", limit: 3)
        ProjectPluginIcons.storeKeptForTests(icon, for: "c", limit: 3)
        ProjectPluginIcons.touchKeptForTests("a")
        ProjectPluginIcons.storeKeptForTests(icon, for: "d", limit: 3)
        XCTAssertEqual(ProjectPluginIcons.keptKeysForTests, ["c", "a", "d"])

        // Negative-cache entries expire and are pruned when adding new failures.
        let now = Date()
        ProjectPluginIcons.recordMissingForTests("old", at: now.addingTimeInterval(-(ProjectPluginIcons.missingTTL + 5)))
        ProjectPluginIcons.recordMissingForTests("fresh", at: now)
        ProjectPluginIcons.pruneMissingForTests(now: now)
        XCTAssertEqual(ProjectPluginIcons.missingCountForTests, 1)

        // Disk cache round-trip, expiry cleanup, count limit, and byte limit.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("plugin-icons-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        XCTAssertNil(ProjectPluginIcons.cacheFile("https://www.gstatic.com/antigravity/a.png"), "default cache is disabled in XCTest")
        let f1 = try XCTUnwrap(ProjectPluginIcons.cacheFile("https://www.gstatic.com/antigravity/1.png", in: dir))
        let f2 = try XCTUnwrap(ProjectPluginIcons.cacheFile("https://www.gstatic.com/antigravity/2.png", in: dir))
        let f3 = try XCTUnwrap(ProjectPluginIcons.cacheFile("https://www.gstatic.com/antigravity/3.png", in: dir))
        XCTAssertTrue(ProjectPluginIcons.writeCachedIcon(data, to: f1, maxFiles: 10, maxTotalBytes: 1_000_000, now: now.addingTimeInterval(-30)))
        XCTAssertTrue(ProjectPluginIcons.writeCachedIcon(data, to: f2, maxFiles: 10, maxTotalBytes: 1_000_000, now: now.addingTimeInterval(-20)))
        XCTAssertTrue(ProjectPluginIcons.writeCachedIcon(data, to: f3, maxFiles: 2, maxTotalBytes: 1_000_000, now: now))
        XCTAssertFalse(FileManager.default.fileExists(atPath: f1.path), "oldest file evicted past count budget")
        XCTAssertTrue(FileManager.default.fileExists(atPath: f2.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: f3.path))
        XCTAssertNotNil(ProjectPluginIcons.readCachedIcon(from: f3, now: now))

        // Byte budget evicts oldest until total bytes <= budget.
        let f2Size = try XCTUnwrap(f2.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        ProjectPluginIcons.pruneDiskCache(in: dir, maxFiles: 10, maxTotalBytes: f2Size, now: now)
        let remaining = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        XCTAssertEqual(remaining.count, 1)

        // Expired disk entry is removed on read.
        let expired = try XCTUnwrap(remaining.first)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-(ProjectPluginIcons.maxDiskAge + 10))], ofItemAtPath: expired.path)
        XCTAssertNil(ProjectPluginIcons.readCachedIcon(from: expired, now: now))
        XCTAssertFalse(FileManager.default.fileExists(atPath: expired.path))

        // Corrupt cache data is refused on write and ignored on read.
        XCTAssertFalse(ProjectPluginIcons.writeCachedIcon(Data("<html>404</html>".utf8), to: f3, now: now))
        try Data("<html>404</html>".utf8).write(to: f3, options: .atomic)
        XCTAssertNil(ProjectPluginIcons.readCachedIcon(from: f3, now: now))
    }

    func testAntigravityBundledLogosAreHarvestedWithoutListingBundledPlugins() {
        let sha = String(repeating: "a", count: 64)
        let json = Data("""
        {
          "extensions": {
            "com.google.antigravity": {
              "bundles": [{"name": "workspace", "members": ["gmail", "google-docs", "evil-bundled"]}]
            }
          },
          "plugins": [
            {
              "name": "gmail",
              "displayName": "Gmail",
              "logo": "https://www.gstatic.com/antigravity/plugins/gmail/logo.svg",
              "source": {"type": "archive", "url": "https://www.gstatic.com/antigravity/plugins/gmail.zip", "sha256": "\(sha)"}
            },
            {
              "name": "google-docs",
              "displayName": "Google Docs",
              "logo": "https://www.gstatic.com/antigravity/plugins/google-docs/logo.png",
              "source": {"type": "archive", "url": "https://www.gstatic.com/antigravity/plugins/docs.zip", "sha256": "\(sha)"}
            },
            {
              "name": "evil-bundled",
              "logo": "https://evil.example/logo.png",
              "source": {"type": "archive", "url": "https://www.gstatic.com/antigravity/plugins/evil.zip", "sha256": "\(sha)"}
            },
            {
              "name": "cloudflare",
              "logo": "https://www.gstatic.com/antigravity/plugins/cloudflare/logo.svg",
              "source": {"type": "archive", "url": "https://www.gstatic.com/antigravity/plugins/cf.zip", "sha256": "\(sha)"}
            }
          ]
        }
        """.utf8)

        let listings = ProjectPluginCatalog.antigravityFile(json)
        XCTAssertEqual(listings.map(\.id), ["cloudflare"], "bundled entries remain excluded from installable marketplace listings")

        let bundled = ProjectPluginCatalog.antigravityBundledLogos(json)
        XCTAssertEqual(bundled["gmail"], "https://www.gstatic.com/antigravity/plugins/gmail/logo.svg")
        XCTAssertEqual(bundled["google docs"], "https://www.gstatic.com/antigravity/plugins/google-docs/logo.png")
        XCTAssertNil(bundled["evil bundled"], "untrusted bundled logo URLs are rejected")
    }

    func testAllowlistedFaviconURLsAndRedirectsAreStrictlyPinned() {
        let beta60 = [
            "Claude Docs", "Composio", "TickTick", "Uber",
            "Google Sheets", "Google Slides", "Google Docs",
            "Microsoft 365", "Spotify", "Google Calendar", "Gmail", "Google Drive",
        ]
        for name in beta60 {
            let logo = ProjectPluginIcons.faviconLogo(forName: name)
            XCTAssertNotNil(logo, "Missing allowlisted favicon domain for \(name)")
            XCTAssertTrue(logo.map(ProjectPluginIcons.isFaviconWeb) == true, "\(name) -> \(String(describing: logo))")
            XCTAssertFalse(logo.map(ProjectPluginIcons.isWeb) == true, "favicon URL stays separate from marketplace isWeb")
        }

        // Rejected names (bare generic words, unknown custom tools).
        for rejected in ["aside-browser", "My Custom Gmail", "Docs", "Sheets", "Slides", "Calendar", "Drive", "Private Tool", "---"] {
            XCTAssertNil(ProjectPluginIcons.faviconLogo(forName: rejected), rejected)
        }

        // Rejected URLs.
        let badURLs = [
            "http://www.google.com/s2/favicons?domain=mail.google.com&sz=128",
            "https://www.google.com/s2/favicons?domain=evil.example&sz=128",
            "https://www.google.com/s2/favicons?domain=evil.gmail.com&sz=128",
            "https://www.google.com/s2/favicons?domain=127.0.0.1&sz=128",
            "https://www.google.com/s2/favicons?domain=localhost&sz=128",
            "https://www.google.com:8443/s2/favicons?domain=mail.google.com&sz=128",
            "https://user:pass@www.google.com/s2/favicons?domain=mail.google.com&sz=128",
            "https://www.google.com/s2/favicons?domain=mail.google.com&sz=128&extra=1",
            "https://www.google.com/s2/favicons?domain=mail.google.com&sz=999",
            "https://www.google.com/s2/favicons?domain=mail.google.com&sz=128#frag",
            "https://www.google.com/other?domain=mail.google.com&sz=128",
        ]
        for bad in badURLs {
            XCTAssertFalse(ProjectPluginIcons.isFaviconWeb(bad), bad)
        }

        // Redirect allowlist allows only HTTPS on exact Google favicon hosts with no port/userinfo.
        XCTAssertTrue(ProjectPluginIcons.isPermittedFaviconRedirect(URL(string: "https://www.google.com/s2/favicons?domain=mail.google.com&sz=128")!))
        XCTAssertTrue(ProjectPluginIcons.isPermittedFaviconRedirect(URL(string: "https://t1.gstatic.com/faviconV2?url=https://mail.google.com&size=128")!))
        XCTAssertFalse(ProjectPluginIcons.isPermittedFaviconRedirect(URL(string: "https://evil.example/favicon.png")!))
        XCTAssertFalse(ProjectPluginIcons.isPermittedFaviconRedirect(URL(string: "https://t1.gstatic.com.evil.example/favicon.png")!))
        XCTAssertFalse(ProjectPluginIcons.isPermittedFaviconRedirect(URL(string: "http://t1.gstatic.com/favicon.png")!))
        XCTAssertFalse(ProjectPluginIcons.isPermittedFaviconRedirect(URL(string: "https://t1.gstatic.com:443/favicon.png")!))
        XCTAssertFalse(ProjectPluginIcons.isPermittedFaviconRedirect(URL(string: "https://127.0.0.1/favicon.png")!))
    }

    func testConnectorPrecedencePrefersMarketplaceThenBundledThenFaviconAndNeverStdio() async throws {
        ProjectMarketplace.shared.resetForTests()
        ProjectPluginIcons.resetForTests()
        addTeardownBlock {
            MainActor.assumeIsolated {
                ProjectMarketplace.shared.resetForTests()
                ProjectPluginIcons.resetForTests()
            }
        }
        let marketLogo = "https://www.gstatic.com/antigravity/plugins/spotify/logo.svg"
        let bundledGmailLogo = "https://www.gstatic.com/antigravity/plugins/gmail/logo.svg"
        ProjectMarketplace.testLists = [[
            ProjectPluginListing(id: "spotify-app", name: "Spotify", logo: marketLogo, offers: [.init(market: .antigravity, source: .init(repo: "a/b"))]),
            ProjectPluginListing(id: "google-slides", name: "Slides Helper", logo: "https://www.gstatic.com/antigravity/plugins/slides/logo.svg", offers: [.init(market: .antigravity, source: .init(repo: "a/b"))]),
        ]]
        ProjectMarketplace.testBundledLogos = ["gmail": bundledGmailLogo]
        ProjectMarketplace.shared.load()

        var requested: [URL] = []
        ProjectPluginIcons.testFetch = { url in
            requested.append(url)
            throw URLError(.notConnectedToInternet)
        }

        let board = AgentPluginsBoard(plugins: { _ in nil }, tools: { _ in nil })
        let spotify = AgentToolsServer(name: "claude.ai Spotify", target: "", isRemote: true, scope: .account, status: .connected)
        let gmail = AgentToolsServer(name: "claude.ai Gmail", target: "", isRemote: true, scope: .account, status: .connected)
        let slides = AgentToolsServer(name: "claude.ai Google Slides", target: "", isRemote: true, scope: .account, status: .connected)
        let uber = AgentToolsServer(name: "claude.ai Uber", target: "", isRemote: true, scope: .account, status: .connected)
        let aside = AgentToolsServer(name: "aside-browser", target: "node /tmp/aside.js", isRemote: false, scope: .everywhere)
        let customGmail = AgentToolsServer(name: "Gmail", target: "node /tmp/custom-gmail.js", isRemote: false, scope: .everywhere)

        XCTAssertEqual(AgentPluginRowWords.look(.server(spotify), in: .claude, board).picture.logo, marketLogo, "real marketplace logo wins")
        XCTAssertEqual(AgentPluginRowWords.look(.server(gmail), in: .claude, board).picture.logo, bundledGmailLogo, "Antigravity bundled logo beats favicon")
        XCTAssertEqual(AgentPluginRowWords.look(.server(slides), in: .claude, board).picture.logo,
                       "https://www.gstatic.com/antigravity/plugins/slides/logo.svg", "normalized listing slug matches")
        XCTAssertEqual(AgentPluginRowWords.look(.server(uber), in: .claude, board).picture.logo,
                       ProjectPluginIcons.faviconLogo(forDomain: "uber.com"), "allowlisted live favicon fallback")
        XCTAssertNil(AgentPluginRowWords.look(.server(aside), in: .claude, board).picture.logo, "local stdio stays monogram")
        XCTAssertNil(AgentPluginRowWords.look(.server(customGmail), in: .claude, board).picture.logo, "local stdio Gmail stays monogram")

        // Preferred picture ranking: file > marketplace web > allowlisted favicon > monogram.
        let fileFace: ProjectItemPictureView.Face = .plugin(name: "Uber", logo: "/tmp/uber.png")
        let webFace: ProjectItemPictureView.Face = .plugin(name: "Uber", logo: marketLogo)
        let favFace: ProjectItemPictureView.Face = .plugin(name: "Uber", logo: ProjectPluginIcons.faviconLogo(forDomain: "uber.com"))
        let monogramFace: ProjectItemPictureView.Face = .plugin(name: "Uber", logo: nil)
        XCTAssertEqual(ProjectAgentItems.preferredPicture(monogramFace, over: favFace), favFace)
        XCTAssertEqual(ProjectAgentItems.preferredPicture(favFace, over: webFace), webFace)
        XCTAssertEqual(ProjectAgentItems.preferredPicture(favFace, over: fileFace), fileFace)

        // Calling icon() on rejected/nil rows triggers zero network fetches (no fixed sleep).
        XCTAssertNil(ProjectPluginIcons.icon(AgentPluginRowWords.look(.server(aside), in: .claude, board).picture.logo))
        XCTAssertNil(ProjectPluginIcons.icon(AgentPluginRowWords.look(.server(customGmail), in: .claude, board).picture.logo))
        await Task.yield()
        await Task.yield()
        XCTAssertTrue(requested.isEmpty, "rejected stdio rows must trigger zero outbound requests, got \(requested)")

        // Custom remote server on an approved host uses only its endpoint's domain, never the name-based favicon fallback.
        let mismatchedRemote = AgentToolsServer(name: "Gmail", target: "https://mcp.cloudflare.com/mcp", isRemote: true, scope: .everywhere)
        XCTAssertEqual(AgentPluginRowWords.look(.server(mismatchedRemote), in: .claude, board).picture.logo,
                       ProjectPluginIcons.faviconLogo(forDomain: "cloudflare.com"))
    }

    func testPeerIPValidationHardStreamCapAndRasterOnlyFaviconDecoding() throws {
        // Connected peer IP checks accept only public IPv4/IPv6 addresses.
        for pub in ["8.8.8.8", "142.250.190.46", "2607:f8b0:4005:805::200e"] {
            XCTAssertTrue(ProjectPluginIcons.isPublicPeerAddress(pub), pub)
        }
        for priv in ["127.0.0.1", "10.0.0.1", "172.16.0.1", "192.168.1.1", "169.254.169.254", "::1", "fe80::1", "fc00::1", "::ffff:127.0.0.1", "not-an-ip"] {
            XCTAssertFalse(ProjectPluginIcons.isPublicPeerAddress(priv), priv)
        }

        // Streaming buffer rejects oversized chunks BEFORE appending and ignores further chunks after failure.
        let fetcher = ProjectPluginIcons.PinnedIconFetcher(limit: 10)
        XCTAssertTrue(fetcher.appendChunk(Data(repeating: 1, count: 6)))
        XCTAssertEqual(fetcher.bufferedByteCountForTests, 6)
        XCTAssertFalse(fetcher.appendChunk(Data(repeating: 2, count: 5)), "must reject before exceeding limit")
        XCTAssertTrue(fetcher.hasFailedForTests)
        XCTAssertEqual(fetcher.bufferedByteCountForTests, 0, "buffer cleared on overflow")
        XCTAssertFalse(fetcher.appendChunk(Data(repeating: 3, count: 1)), "must ignore chunks after failure")
        XCTAssertEqual(fetcher.bufferedByteCountForTests, 0)

        // Peer rejection clears buffered data and blocks further appends.
        let peerFetcher = ProjectPluginIcons.PinnedIconFetcher(limit: 64)
        XCTAssertTrue(peerFetcher.appendChunk(Data(repeating: 1, count: 8)))
        XCTAssertFalse(peerFetcher.recordPeerAddresses(["127.0.0.1"]))
        XCTAssertEqual(peerFetcher.bufferedByteCountForTests, 0)
        XCTAssertFalse(peerFetcher.appendChunk(Data(repeating: 2, count: 1)))

        // Favicons stay strictly on the bounded ImageIO raster path on both fresh and cached reads.
        let vector = svg("<rect width=\"24\" height=\"24\" fill=\"#d00\"/>")
        let raster = try png(64)
        XCTAssertNil(ProjectPluginIcons.made(vector, allowSVG: false))
        XCTAssertNotNil(ProjectPluginIcons.made(raster, allowSVG: false))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("favicon-raster-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let svgFile = dir.appendingPathComponent("cached-svg")
        try vector.write(to: svgFile, options: .atomic)
        XCTAssertNil(ProjectPluginIcons.readCachedIcon(from: svgFile, allowSVG: false))
        XCTAssertFalse(ProjectPluginIcons.writeCachedIcon(vector, to: dir.appendingPathComponent("out-svg"), allowSVG: false))
        let pngFile = dir.appendingPathComponent("out-png")
        XCTAssertTrue(ProjectPluginIcons.writeCachedIcon(raster, to: pngFile, allowSVG: false))
        XCTAssertNotNil(ProjectPluginIcons.readCachedIcon(from: pngFile, allowSVG: false))
    }

    func testBundledOnlyAntigravityCatalogAndSlugPrecedence() throws {
        let sha = String(repeating: "b", count: 64)
        let bundledOnly = Data("""
        {
          "extensions": {
            "com.google.antigravity": {
              "bundles": [{"name": "workspace", "members": ["alias-entry", "gmail"]}]
            }
          },
          "plugins": [
            {
              "name": "alias-entry",
              "displayName": "Gmail",
              "logo": "https://www.gstatic.com/antigravity/plugins/alias/logo.png",
              "source": {"type": "archive", "url": "https://www.gstatic.com/antigravity/plugins/alias.zip", "sha256": "\(sha)"}
            },
            {
              "name": "gmail",
              "displayName": "Google Mail",
              "logo": "https://www.gstatic.com/antigravity/plugins/gmail/logo.png",
              "source": {"type": "archive", "url": "https://www.gstatic.com/antigravity/plugins/gmail.zip", "sha256": "\(sha)"}
            }
          ]
        }
        """.utf8)
        let reading = ProjectPluginCatalog.antigravityReading(bundledOnly)
        XCTAssertNotNil(reading, "valid bundled-only catalog must not be treated as corrupt")
        XCTAssertEqual(reading?.list, [])
        XCTAssertEqual(reading?.bundledLogos["gmail"], "https://www.gstatic.com/antigravity/plugins/gmail/logo.png", "canonical slug beats earlier display alias")
        XCTAssertNil(ProjectPluginCatalog.antigravityReading(Data("not json".utf8)))
        XCTAssertNil(ProjectPluginCatalog.antigravityReading(Data("{}".utf8)))

        // Valid empty catalog succeeds with empty list and empty bundledLogos so stale maps are cleared on refresh.
        let empty = ProjectPluginCatalog.antigravityReading(Data(#"{"plugins":[]}"#.utf8))
        XCTAssertEqual(empty?.list, [])
        XCTAssertEqual(empty?.bundledLogos, [:])

        // IP-pinned resolution refuses mixed/private answers and binds directly to the validated public IP literal.
        let faviconURL = URL(string: "https://www.google.com/s2/favicons?domain=mail.google.com&sz=128")!
        addTeardownBlock { LinkSafety.setResolverForTests(nil) }
        LinkSafety.setResolverForTests { _ in [.v4(0x8EFABE2E)] } // 142.250.190.46
        let bound = ProjectPluginIcons.validatedPublicHost(for: faviconURL)
        XCTAssertEqual(bound?.hostname, "www.google.com")
        if case .ipv4(let v4) = bound?.endpointHost {
            XCTAssertEqual("\(v4)", "142.250.190.46")
        } else {
            XCTFail("Expected IPv4 literal endpointHost, got \(String(describing: bound?.endpointHost))")
        }
        LinkSafety.setResolverForTests { _ in [.v4(0x8EFABE2E), .v4(0x7F000001)] } // mixed with 127.0.0.1
        XCTAssertNil(ProjectPluginIcons.validatedPublicHost(for: faviconURL), "any private address rejects the host")
        LinkSafety.setResolverForTests { _ in [] }
        XCTAssertNil(ProjectPluginIcons.validatedPublicHost(for: faviconURL))
        LinkSafety.setResolverForTests(nil)

        // Empty peer list is rejected (fail closed).
        let emptyPeerFetcher = ProjectPluginIcons.PinnedIconFetcher(limit: 64)
        XCTAssertFalse(emptyPeerFetcher.recordPeerAddresses([]))

        // HTTP/1.1 request builder rejects control characters and parser enforces redirects, chunked decoding, and limits.
        XCTAssertNil(ProjectPluginIcons.PinnedIconFetcher.buildHTTPRequest(for: faviconURL, hostname: "evil\r\nX-Injected: 1"))
        let okResp = Data("HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\nABCD".utf8)
        XCTAssertEqual(try? ProjectPluginIcons.PinnedIconFetcher.parseHTTPResponse(okResp, baseURL: faviconURL, limit: 16).get(), .ok(Data("ABCD".utf8)))
        let overResp = Data("HTTP/1.1 200 OK\r\nContent-Length: 17\r\n\r\n12345678901234567".utf8)
        XCTAssertNil(try? ProjectPluginIcons.PinnedIconFetcher.parseHTTPResponse(overResp, baseURL: faviconURL, limit: 16).get())
        let chunkedResp = Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nAB\r\n2\r\nCD\r\n0\r\n\r\n".utf8)
        XCTAssertEqual(try? ProjectPluginIcons.PinnedIconFetcher.parseHTTPResponse(chunkedResp, baseURL: faviconURL, limit: 16).get(), .ok(Data("ABCD".utf8)))
        let redirResp = Data("HTTP/1.1 302 Found\r\nLocation: https://t1.gstatic.com/faviconV2?size=128\r\n\r\n".utf8)
        XCTAssertEqual(try? ProjectPluginIcons.PinnedIconFetcher.parseHTTPResponse(redirResp, baseURL: faviconURL, limit: 16).get(),
                       .redirect(URL(string: "https://t1.gstatic.com/faviconV2?size=128")!))

        // Account-named non-remote or unapproved endpoint rows must not receive bundled or name-based favicon logos,
        // while the real checked-in Gmail account endpoint (`https://gmailmcp.googleapis.com/mcp/v1`) is allowed.
        let parsed = ClaudeToolsHarness.parseList("claude.ai Gmail: https://gmailmcp.googleapis.com/mcp/v1 - ✔ Connected")
        let realGmailLine = try XCTUnwrap(parsed.first)
        let realGmail = AgentToolsServer(name: realGmailLine.name, target: realGmailLine.target, isRemote: realGmailLine.isRemote, scope: .account, status: realGmailLine.status)
        let fakeAccountStdio = AgentToolsServer(name: "claude.ai Gmail", target: "node /tmp/fake-gmail.js", isRemote: false, scope: .account)
        let fakeAccountCustom = AgentToolsServer(name: "claude.ai Gmail", target: "https://evil.example/mcp", isRemote: true, scope: .account)
        let board = AgentPluginsBoard(plugins: { _ in nil }, tools: { _ in nil })
        ProjectMarketplace.testLists = []
        ProjectMarketplace.testBundledLogos = ["gmail": "https://www.gstatic.com/antigravity/plugins/gmail/logo.svg"]
        ProjectMarketplace.shared.load()
        addTeardownBlock { MainActor.assumeIsolated { ProjectMarketplace.shared.resetForTests() } }
        XCTAssertTrue(ProjectPluginIcons.mayFetchWebLogo(forServerTarget: realGmail.target, isRemote: realGmail.isRemote, scope: realGmail.scope))
        XCTAssertEqual(AgentPluginRowWords.look(.server(realGmail), in: .claude, board).picture.logo,
                       "https://www.gstatic.com/antigravity/plugins/gmail/logo.svg")
        XCTAssertEqual(ProjectPluginIcons.faviconLogo(forServerTarget: realGmail.target, isRemote: realGmail.isRemote),
                       ProjectPluginIcons.faviconLogo(forDomain: "mail.google.com"))
        XCTAssertNil(AgentPluginRowWords.look(.server(fakeAccountStdio), in: .claude, board).picture.logo)
        XCTAssertNil(AgentPluginRowWords.look(.server(fakeAccountCustom), in: .claude, board).picture.logo)
    }
}

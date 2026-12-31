//
//  ProjectPluginIconsUnitTests.swift
//  Aere BrowserUnitTests
//
//  (Context tab redesign, 2026-12-26) The marketplaces' pictures of their plugins: which are taken from where, how one is made
//  small, and that a project keeps the ones its plugins have. No network.
//

import AppKit
import Foundation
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

    // MARK: Approved public MCP connector & provider icons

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

    func testApprovedSiteAllowlistAndRequestSpyBlockCustomLocalAndPrivate() async throws {
        // Every curated entry resolves to query-free, action-free HTTPS URLs on approved hosts.
        let expected: [(String, String)] = [
            ("Gmail", "site:gmail"),
            ("Google Drive", "site:google-drive"),
            ("Google Calendar", "site:google-calendar"),
            ("Google Docs", "site:google-docs"),
            ("Google Sheets", "site:google-sheets"),
            ("Google Slides", "site:google-slides"),
            ("Microsoft 365", "site:microsoft-365"),
            ("Spotify", "site:spotify"),
            ("Uber", "site:uber"),
            ("TickTick", "site:ticktick"),
            ("Composio", "site:composio"),
            ("Claude Docs", "site:claude-docs"),
            ("Cloudflare MCP", "site:cloudflare"),
        ]
        for (name, logo) in expected {
            XCTAssertEqual(ProjectPluginIcons.siteLogo(forServerName: name, target: "", isRemote: true, scope: .account), logo, name)
            XCTAssertEqual(ProjectPluginIcons.siteLogo(forAppName: name), logo, name)
            XCTAssertTrue(ProjectPluginIcons.isSite(logo), logo)
            let urls = ProjectPluginIcons.approvedIconURLs(for: logo)
            XCTAssertFalse(urls.isEmpty, "expected curated URLs for \(logo)")
            for url in urls {
                XCTAssertTrue(ProjectPluginIcons.isApprovedIconURL(url), url.absoluteString)
            }
        }

        // Approved remote provider endpoints map to the curated key (even behind a claude.com account proxy).
        XCTAssertEqual(ProjectPluginIcons.siteLogo(forServerName: "Gmail", target: "https://gmail.mcp.claude.com/mcp", isRemote: true, scope: .account), "site:gmail")
        XCTAssertEqual(ProjectPluginIcons.siteLogo(forServerName: "Cloudflare MCP", target: "https://mcp.cloudflare.com/mcp", isRemote: true, scope: .everywhere), "site:cloudflare")
        XCTAssertEqual(ProjectPluginIcons.siteLogo(forServerName: "Linear", target: "https://mcp.linear.app/sse", isRemote: true, scope: .everywhere), "site:linear")
        XCTAssertEqual(ProjectPluginIcons.siteLogo(forServerName: "Composio", target: "https://mcp.composio.dev/sse", isRemote: true, scope: .everywhere), "site:composio")

        // Custom/tenant/private/unsafe remote endpoints and ALL local stdio servers return nil (zero network requests).
        let rejectedServers: [(name: String, target: String, isRemote: Bool, scope: AgentToolsScope)] = [
            ("Acme Tool", "https://mcp.acme-saas.io/sse", true, .everywhere),
            ("Tenant MCP", "https://mcp.private-tenant.example.com/sse", true, .everywhere),
            ("Worker", "https://my-mcp.workers.dev/sse", true, .everywhere),
            ("Linear", "https://192.168.1.5/mcp", true, .everywhere),
            ("Stripe", "http://stripe.com/mcp", true, .everywhere),
            ("Slack", "https://slack.com:8443/mcp", true, .everywhere),
            ("Cloudflare", "https://user:pass@cloudflare.com/mcp", true, .everywhere),
            ("Cloudflare", "https://localhost/mcp", true, .everywhere),
            ("Cloudflare", "https://printer.local/mcp", true, .everywhere),
            ("TickTick", "npx -y ticktick-mcp", false, .everywhere),
            ("Gmail", "node /tmp/local-gmail.js", false, .everywhere),
            ("My Local Tool", "node /usr/local/bin/tool.js", false, .everywhere),
            ("Unlisted Account App", "", true, .account),
            ("Offline Server", "", true, .everywhere),
        ]
        var requested: [URL] = []
        ProjectPluginIcons.testFetch = { url in
            requested.append(url)
            throw URLError(.cannotConnectToHost)
        }
        for server in rejectedServers {
            XCTAssertNil(ProjectPluginIcons.siteLogo(forServerName: server.name, target: server.target, isRemote: server.isRemote, scope: server.scope),
                         "\(server.name) -> \(server.target)")
        }
        // Arbitrary site: strings are rejected before any lookup or fetch.
        for bogus in ["site:evil.com", "site:tenant.mycompany.com", "site:192.168.1.1", "site:localhost", "site:"] {
            XCTAssertFalse(ProjectPluginIcons.isSite(bogus), bogus)
            XCTAssertFalse(ProjectPluginIcons.isWeb(bogus), bogus)
            XCTAssertNil(ProjectPluginIcons.icon(bogus), bogus)
        }
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertTrue(requested.isEmpty, "unexpected network requests: \(requested)")
    }

    func testApprovedIconURLAndRedirectGuardRejectQueriesActionsAndUnapprovedHosts() {
        let valid = [
            "https://mail.google.com/favicon.ico",
            "https://ssl.gstatic.com/ui/v1/icons/mail/rfr/gmail.ico",
            "https://www.cloudflare.com/apple-touch-icon.png",
        ]
        for raw in valid {
            XCTAssertTrue(ProjectPluginIcons.isApprovedIconURL(URL(string: raw)!), raw)
        }
        let invalid = [
            "http://mail.google.com/favicon.ico",
            "https://evil.com/favicon.ico",
            "https://mail.google.com/favicon.ico?token=secret",
            "https://mail.google.com/favicon.ico?v=1",
            "https://mail.google.com/favicon.ico#frag",
            "https://user:pass@mail.google.com/favicon.ico",
            "https://mail.google.com:8443/favicon.ico",
            "https://mail.google.com/logout",
            "https://mail.google.com/oauth/callback",
            "https://127.0.0.1/favicon.ico",
            "https://169.254.169.254/latest/meta-data",
        ]
        for raw in invalid {
            XCTAssertFalse(ProjectPluginIcons.isApprovedIconURL(URL(string: raw)!, allowDefaultPort: true), raw)
        }

        // Redirect guard allows up to 3 clean approved HTTPS redirects and strips sensitive headers.
        let guardDelegate = ApprovedSiteRedirectGuard()
        let response = HTTPURLResponse(url: URL(string: "https://mail.google.com/favicon.ico")!, statusCode: 302, httpVersion: nil, headerFields: nil)!
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        func decide(_ raw: String, headers: [String: String] = [:]) -> URLRequest? {
            var req = URLRequest(url: URL(string: raw)!)
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            let exp = expectation(description: raw)
            var out: URLRequest?
            guardDelegate.urlSession(session, task: session.dataTask(with: response.url!), willPerformHTTPRedirection: response, newRequest: req) {
                out = $0
                exp.fulfill()
            }
            wait(for: [exp], timeout: 1)
            return out
        }

        let cleaned = decide("https://ssl.gstatic.com/icons/gmail.png", headers: ["Cookie": "a=b", "Authorization": "Bearer x", "Referer": "https://secret.example"])
        XCTAssertNotNil(cleaned)
        XCTAssertNil(cleaned?.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(cleaned?.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(cleaned?.value(forHTTPHeaderField: "Referer"))
        XCTAssertEqual(cleaned?.httpShouldHandleCookies, false)

        // Rejected redirect targets: query, unapproved host, and exceeding the 3-redirect cap.
        XCTAssertNil(decide("https://ssl.gstatic.com/icons/gmail.png?sig=1"))
        XCTAssertNil(decide("https://evil.example/favicon.ico"))
        XCTAssertNil(decide("https://www.cloudflare.com/favicon.ico"), "4th redirect must be refused")
    }

    func testApprovedSiteFetchFallsBackAcrossCuratedURLs() async throws {
        let logo = "site:ticktick", picture = try png(64)
        var asked: [String] = []
        ProjectPluginIcons.testFetch = { url in
            asked.append(url.absoluteString)
            if url.absoluteString == "https://ticktick.com/favicon.ico" { return picture }
            throw URLError(.fileDoesNotExist)
        }
        let came = expectation(forNotification: ProjectPluginIcons.didLoad, object: nil) { $0.object as? String == logo }
        XCTAssertNil(ProjectPluginIcons.icon(logo))
        XCTAssertNil(ProjectPluginIcons.icon(logo))
        await fulfillment(of: [came], timeout: 5)
        XCTAssertNotNil(ProjectPluginIcons.icon(logo))
        XCTAssertEqual(asked, [
            "https://ticktick.com/apple-touch-icon.png",
            "https://ticktick.com/favicon.ico",
        ])
    }

    func testSiteIconDecodingRejectsSVGAndTransparentRasters() throws {
        let full = try XCTUnwrap(ProjectPluginIcons.madeSiteIcon(try png(128)))
        XCTAssertEqual(full.image.width, ProjectPluginIcons.side)
        XCTAssertTrue(full.fillsTile)
        let inset = try XCTUnwrap(ProjectPluginIcons.madeSiteIcon(try png(128, inset: 32)))
        XCTAssertFalse(inset.fillsTile)

        // Fully transparent and faint (alpha <= 12) rasters are rejected so the monogram shows instead.
        for alpha in [CGFloat(0), CGFloat(8) / 255.0] {
            let ctx = try XCTUnwrap(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: alpha))
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            let blankPNG = try XCTUnwrap(NSBitmapImageRep(cgImage: try XCTUnwrap(ctx.makeImage())).representation(using: .png, properties: [:]))
            XCTAssertNil(ProjectPluginIcons.madeSiteIcon(blankPNG), "alpha=\(alpha) should be rejected")
        }

        // Untrusted site icons never allow SVG, HTML, empty, or oversized payloads.
        XCTAssertNil(ProjectPluginIcons.madeSiteIcon(svg("<rect width=\"24\" height=\"24\" fill=\"#d00\"/>")))
        XCTAssertNil(ProjectPluginIcons.madeSiteIcon(Data("<html>404</html>".utf8)))
        XCTAssertNil(ProjectPluginIcons.madeSiteIcon(Data()))
        XCTAssertNil(ProjectPluginIcons.madeSiteIcon(Data(repeating: 0, count: SiteIconFetch.maxBytes + 1)))
    }

    func testCacheHygieneLRUExpiryAndDiskBudget() throws {
        // Memory LRU evicts only the least recently used entry instead of clearing everything.
        let icon = try XCTUnwrap(ProjectPluginIcons.madeSiteIcon(try png(64)))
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
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("plugin-site-icons-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        XCTAssertNil(ProjectPluginIcons.cacheFile("site:ticktick"), "default cache is disabled in XCTest")
        let f1 = try XCTUnwrap(ProjectPluginIcons.cacheFile("site:ticktick", in: dir))
        let f2 = try XCTUnwrap(ProjectPluginIcons.cacheFile("site:composio", in: dir))
        let f3 = try XCTUnwrap(ProjectPluginIcons.cacheFile("site:cloudflare", in: dir))
        XCTAssertTrue(ProjectPluginIcons.writeCachedSite(icon, to: f1, maxFiles: 10, maxTotalBytes: 1_000_000, now: now.addingTimeInterval(-30)))
        XCTAssertTrue(ProjectPluginIcons.writeCachedSite(icon, to: f2, maxFiles: 10, maxTotalBytes: 1_000_000, now: now.addingTimeInterval(-20)))
        XCTAssertTrue(ProjectPluginIcons.writeCachedSite(icon, to: f3, maxFiles: 2, maxTotalBytes: 1_000_000, now: now))
        XCTAssertFalse(FileManager.default.fileExists(atPath: f1.path), "oldest file evicted past count budget")
        XCTAssertTrue(FileManager.default.fileExists(atPath: f2.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: f3.path))
        XCTAssertNotNil(ProjectPluginIcons.readCachedSite(from: f3, now: now))

        // Byte budget evicts oldest until total bytes <= budget.
        let f2Size = try XCTUnwrap(f2.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        ProjectPluginIcons.pruneDiskCache(in: dir, maxFiles: 10, maxTotalBytes: f2Size, now: now)
        let remaining = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        XCTAssertEqual(remaining.count, 1)

        // Expired disk entry is removed on read.
        let expired = try XCTUnwrap(remaining.first)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-(ProjectPluginIcons.maxDiskAge + 10))], ofItemAtPath: expired.path)
        XCTAssertNil(ProjectPluginIcons.readCachedSite(from: expired, now: now))
        XCTAssertFalse(FileManager.default.fileExists(atPath: expired.path))

        // Corrupt or SVG cache files are ignored.
        try svg("<rect width=\"24\" height=\"24\" fill=\"#d00\"/>").write(to: f3, options: .atomic)
        XCTAssertNil(ProjectPluginIcons.readCachedSite(from: f3, now: now))
    }

    func testApprovedSiteNeverFetchesInXCTestWithoutTestFetch() async throws {
        let logo = "site:composio"
        XCTAssertNil(ProjectPluginIcons.icon(logo))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(ProjectPluginIcons.icon(logo))
    }
}

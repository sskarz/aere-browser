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

    // MARK: MCP server & account connector site icons

    func testNormalizedNameStripsMCPSuffixesAndPunctuation() {
        XCTAssertEqual(ProjectPluginIcons.normalizedName("Cloudflare MCP"), "cloudflare")
        XCTAssertEqual(ProjectPluginIcons.normalizedName("Cloudflare MCP Server"), "cloudflare")
        XCTAssertEqual(ProjectPluginIcons.normalizedName("cloudflare-mcp_connector"), "cloudflare")
        XCTAssertEqual(ProjectPluginIcons.normalizedName("Linear Plugin"), "linear")
        XCTAssertEqual(ProjectPluginIcons.normalizedName("Notion Integration"), "notion")
        XCTAssertEqual(ProjectPluginIcons.normalizedName("Google Drive Connector"), "google drive")
        XCTAssertEqual(ProjectPluginIcons.normalizedName("Google Sheets"), "google sheets")
        XCTAssertEqual(ProjectPluginIcons.normalizedName("Microsoft 365"), "microsoft 365")
        XCTAssertEqual(ProjectPluginIcons.normalizedName("TickTick"), "ticktick")
        XCTAssertEqual(ProjectPluginIcons.normalizedName("Café MCP"), "cafe")
        XCTAssertEqual(ProjectPluginIcons.normalizedName("MCP"), "mcp", "suffix-only names stay non-empty")
        XCTAssertEqual(ProjectPluginIcons.normalizedName("---"), "")
    }

    func testSiteLogoValidationAndSSRFRejection() {
        // Safe public HTTPS server URLs resolve to their registrable domain.
        XCTAssertEqual(ProjectPluginIcons.siteLogo(forServerURL: "https://mcp.cloudflare.com/mcp"), "site:cloudflare.com")
        XCTAssertEqual(ProjectPluginIcons.siteLogo(forServerURL: "https://docs.mcp.cloudflare.com/sse"), "site:cloudflare.com")
        XCTAssertEqual(ProjectPluginIcons.siteLogo(forServerURL: "https://mcp.linear.app/sse"), "site:linear.app")
        XCTAssertEqual(ProjectPluginIcons.siteLogo(forServerURL: "https://api.example.co.uk/mcp"), "site:example.co.uk")
        XCTAssertEqual(ProjectPluginIcons.siteLogo(forServerURL: "https://mcp.example.com.au/sse"), "site:example.com.au")
        XCTAssertEqual(ProjectPluginIcons.siteLogo(forServerURL: "https://my-mcp.workers.dev/sse"), "site:my-mcp.workers.dev", "PaaS tenants keep their subdomain")
        XCTAssertEqual(ProjectPluginIcons.siteLogo(forServerURL: "https://my-app.vercel.app/mcp"), "site:my-app.vercel.app")
        XCTAssertTrue(ProjectPluginIcons.isSite("site:cloudflare.com"))
        XCTAssertEqual(ProjectPluginIcons.siteHost("site:Cloudflare.COM"), "cloudflare.com")

        // Rejected: HTTP, userinfo, explicit ports, IP literals, localhost, private/intranet names.
        let rejected = [
            "http://cloudflare.com/mcp",
            "https://user:pass@cloudflare.com/mcp",
            "https://user@cloudflare.com/mcp",
            "https://@cloudflare.com/mcp",
            "https://cloudflare.com:8443/mcp",
            "https://cloudflare.com:443/mcp",
            "https://localhost/mcp",
            "https://sub.localhost/mcp",
            "https://printer.local/mcp",
            "https://api.internal/mcp",
            "https://router.lan/mcp",
            "https://service.test/mcp",
            "https://intranet/mcp",
            "https://127.0.0.1/mcp",
            "https://127.1/mcp",
            "https://0x7f.1/mcp",
            "https://2130706433/mcp",
            "https://10.0.0.1/mcp",
            "https://172.16.0.1/mcp",
            "https://192.168.1.10/mcp",
            "https://169.254.169.254/latest/meta-data",
            "https://100.64.0.1/mcp",
            "https://8.8.8.8/mcp",
            "https://[::1]/mcp",
            "https://[::ffff:10.0.0.1]/mcp",
            "https://[fc00::1]/mcp",
            "file:///etc/passwd",
            "",
        ]
        for url in rejected {
            XCTAssertNil(ProjectPluginIcons.siteLogo(forServerURL: url), url)
        }
        // Marketplace isWeb stays strict and never accepts arbitrary domains or site: logos.
        XCTAssertFalse(ProjectPluginIcons.isWeb("site:cloudflare.com"))
        XCTAssertFalse(ProjectPluginIcons.isWeb("https://cloudflare.com/favicon.ico"))
        for badHost in ["", "localhost", "127.0.0.1", "10.0.0.1", "printer.local", "a.b:443", "a/b.com", "evil.com.", "a..b.com", "-a.com", "a.123"] {
            XCTAssertFalse(ProjectPluginIcons.isSafeSiteHost(badHost), badHost)
        }
    }

    func testConnectorAndServerLogoResolution() {
        let expected: [(String, String)] = [
            ("Gmail", "site:mail.google.com"),
            ("Google Drive", "site:drive.google.com"),
            ("Google Calendar", "site:calendar.google.com"),
            ("Google Docs", "site:docs.google.com"),
            ("Google Sheets", "site:sheets.google.com"),
            ("Google Slides", "site:slides.google.com"),
            ("Microsoft 365", "site:www.microsoft365.com"),
            ("Spotify", "site:open.spotify.com"),
            ("Uber", "site:uber.com"),
            ("TickTick", "site:ticktick.com"),
            ("Composio", "site:composio.dev"),
            ("Claude Docs", "site:docs.anthropic.com"),
            ("Cloudflare MCP", "site:cloudflare.com"),
        ]
        for (name, logo) in expected {
            XCTAssertEqual(ProjectPluginIcons.siteLogo(forServerName: name, target: "", isRemote: true, scope: .account), logo, name)
            XCTAssertEqual(ProjectPluginIcons.siteLogo(forAppName: name), logo, name)
        }
        // Account proxy URLs resolve to the connector's own domain rather than claude.com.
        XCTAssertEqual(ProjectPluginIcons.siteLogo(forServerName: "Gmail", target: "https://gmail.mcp.claude.com/mcp", isRemote: true, scope: .account),
                       "site:mail.google.com")
        XCTAssertEqual(ProjectPluginIcons.siteLogo(forServerName: "TickTick", target: "https://mcp.claude.com/ticktick", isRemote: true, scope: .everywhere),
                       "site:ticktick.com")
        // Any future SaaS HTTP/SSE server uses its own registrable domain.
        XCTAssertEqual(ProjectPluginIcons.siteLogo(forServerName: "Acme Tool", target: "https://mcp.acme-saas.io/sse", isRemote: true, scope: .everywhere),
                       "site:acme-saas.io")
        // Explicit unsafe URLs never fall back to a public connector domain.
        XCTAssertNil(ProjectPluginIcons.siteLogo(forServerName: "Linear", target: "https://192.168.1.5/mcp", isRemote: true, scope: .everywhere))
        XCTAssertNil(ProjectPluginIcons.siteLogo(forServerName: "Stripe", target: "http://stripe.com/mcp", isRemote: true, scope: .everywhere))
        XCTAssertNil(ProjectPluginIcons.siteLogo(forServerName: "Slack", target: "https://slack.com:8443/mcp", isRemote: true, scope: .everywhere))
        // Unknown local stdio server returns nil (monogram fallback).
        XCTAssertNil(ProjectPluginIcons.siteLogo(forServerName: "My Local Tool", target: "node /usr/local/bin/tool.js", isRemote: false, scope: .everywhere))
        // Well-known local stdio server still gets its crisp logo.
        XCTAssertEqual(ProjectPluginIcons.siteLogo(forServerName: "TickTick", target: "npx -y ticktick-mcp", isRemote: false, scope: .everywhere),
                       "site:ticktick.com")
    }

    func testSiteIconDecodingRejectsSVGAndRespectsFormats() throws {
        let full = try XCTUnwrap(ProjectPluginIcons.madeSiteIcon(try png(128)))
        XCTAssertEqual(full.image.width, ProjectPluginIcons.side)
        XCTAssertTrue(full.fillsTile)
        let inset = try XCTUnwrap(ProjectPluginIcons.madeSiteIcon(try png(128, inset: 32)))
        XCTAssertFalse(inset.fillsTile)
        // Untrusted site icons never allow SVG, HTML, or empty bytes.
        XCTAssertNil(ProjectPluginIcons.madeSiteIcon(svg("<rect width=\"24\" height=\"24\" fill=\"#d00\"/>")))
        XCTAssertNil(ProjectPluginIcons.madeSiteIcon(Data("<html>404</html>".utf8)))
        XCTAssertNil(ProjectPluginIcons.madeSiteIcon(Data()))
        // Oversized payload is refused before decoding.
        XCTAssertNil(ProjectPluginIcons.madeSiteIcon(Data(repeating: 0, count: SiteIconFetch.maxBytes + 1)))
    }

    func testSiteIconHTMLFallbackAndFetchCaching() async throws {
        let logo = "site:example-mcp.org", picture = try png(64)
        let page = URL(string: "https://example-mcp.org/")!
        let html = """
        <html><head>
        <link rel="icon" href="http://insecure.example-mcp.org/i.png" sizes="180x180">
        <link rel="icon" href="https://192.168.1.1/i.png" sizes="180x180">
        <link rel="icon" href="https://cdn.example-mcp.org/icon.svg" type="image/svg+xml">
        <link rel="apple-touch-icon" href="https://cdn.example-mcp.org/touch.png" sizes="180x180">
        </head></html>
        """
        let excluded = Set([URL(string: "https://example-mcp.org/apple-touch-icon.png")!, URL(string: "https://example-mcp.org/favicon.ico")!])
        XCTAssertEqual(ProjectPluginIcons.htmlIconCandidates(in: html, at: page, excluding: excluded),
                       [URL(string: "https://cdn.example-mcp.org/touch.png")!])

        var asked: [String] = []
        ProjectPluginIcons.testFetch = { url in
            asked.append(url.absoluteString)
            if url.absoluteString == "https://example-mcp.org/" { return Data(html.utf8) }
            if url.absoluteString == "https://cdn.example-mcp.org/touch.png" { return picture }
            throw URLError(.fileDoesNotExist)
        }
        let came = expectation(forNotification: ProjectPluginIcons.didLoad, object: nil) { $0.object as? String == logo }
        XCTAssertNil(ProjectPluginIcons.icon(logo))
        XCTAssertNil(ProjectPluginIcons.icon(logo))
        await fulfillment(of: [came], timeout: 5)
        XCTAssertNotNil(ProjectPluginIcons.icon(logo))
        XCTAssertEqual(asked, [
            "https://example-mcp.org/apple-touch-icon.png",
            "https://example-mcp.org/favicon.ico",
            "https://example-mcp.org/",
            "https://cdn.example-mcp.org/touch.png",
        ])
    }

    func testSiteIconDiskCacheRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("plugin-site-icons-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let file = try XCTUnwrap(ProjectPluginIcons.cacheFile("site:ticktick.com", in: dir))
        XCTAssertNil(ProjectPluginIcons.cacheFile("site:ticktick.com"), "default cache is disabled in XCTest")
        let icon = try XCTUnwrap(ProjectPluginIcons.madeSiteIcon(try png(96)))
        XCTAssertTrue(ProjectPluginIcons.writeCachedSite(icon, to: file))
        let loaded = try XCTUnwrap(ProjectPluginIcons.readCachedSite(from: file))
        XCTAssertEqual(loaded.image.width, ProjectPluginIcons.side)
        XCTAssertTrue(loaded.fillsTile)
        // Corrupt or SVG cache files are ignored.
        try svg("<rect width=\"24\" height=\"24\" fill=\"#d00\"/>").write(to: file, options: .atomic)
        XCTAssertNil(ProjectPluginIcons.readCachedSite(from: file))
    }

    func testSiteIconNeverFetchesInXCTestWithoutTestFetch() async throws {
        let logo = "site:should-not-fetch.org"
        XCTAssertNil(ProjectPluginIcons.icon(logo))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(ProjectPluginIcons.icon(logo))
    }
}

@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (#1761, owner 2026-12-11) A link on X (`https://t.co/…`) showed "Can't open this page — The URL was blocked by a
/// content blocker": Peter Lowe's list has `||t.co^`, SafariConverterLib gives it no `resource-type`, and WebKit then
/// applies it to the main document too. A list entry for a host must block it as a subresource and as a child frame,
/// but not as a page the user opens (clicked link, link in a new tab, typed address); a rule that names documents
/// (`$document`) still blocks the page. Fixture lists and pages only (`localhost` plays t.co).
extension ContentBlockingE2ETests {
    private static let redirectorList = """
    [Adblock Plus 2.0]
    ! Title: Fixture redirector list
    ||localhost^
    /tco-strict/$document
    @@://127.0.0.1$generichide
    """

    private static let quietList = """
    [Adblock Plus 2.0]
    ! Title: Fixture quiet list
    /never-requested-anywhere.png
    """

    private func tl_registerPages() {
        let png = IconBytes.png(side: 4, color: .systemGreen)
        let landing = fixtureURL("/tco/landing", secondary: true).absoluteString
        fixtureServer.registerRoute("/tco/pixel.png") { _ in .init(contentType: "image/png", body: png) }
        fixtureServer.registerRoute("/tco/frame") { _ in
            .html("<!doctype html><html><head><title>Frame</title></head><body>frame</body></html>")
        }
        // t.co answers a short link with a redirect to the real page.
        fixtureServer.registerRoute("/tco/r") { _ in
            .init(statusCode: 302, statusText: "Found", contentType: "text/html", headers: ["Location": landing],
                  body: Data())
        }
        fixtureServer.registerRoute("/tco/landing") { _ in
            .html("<!doctype html><html><head><meta charset=\"utf-8\"><title>Landed</title></head><body>landed</body></html>")
        }
        fixtureServer.registerRoute("/tco-strict/page") { _ in
            .html("<!doctype html><html><head><title>Strict</title></head><body>strict</body></html>")
        }
        let short = fixtureURL("/tco/r", secondary: true).absoluteString
        let pixel = fixtureURL("/tco/pixel.png", secondary: true).absoluteString
        let frame = fixtureURL("/tco/frame", secondary: true).absoluteString
        fixtureServer.registerRoute("/tco/post") { _ in
            .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>Post</title></head>
            <body style="font: 20px sans-serif">
              <p><a id="same" href="\(short)?same=1">t.co link</a></p>
              <p><a id="blank" target="_blank" rel="noopener" href="\(short)?blank=1">t.co link in a new tab</a></p>
              <iframe id="frame" src="\(frame)" width="200" height="60"></iframe>
              <div id="pixel">PENDING</div>
              <script>
                const img = new Image();
                img.onload = () => { document.getElementById('pixel').textContent = 'loaded'; done(); };
                img.onerror = () => { document.getElementById('pixel').textContent = 'blocked'; done(); };
                img.src = '\(pixel)?t=' + Date.now();
                function done() { setTimeout(() => { document.title = 'Post Done'; }, 300); }
              </script>
            </body></html>
            """)
        }
    }

    /// A host in a list is blocked as an image and as an iframe on another site, but a clicked link to it (same tab
    /// and new tab, through its redirect) and a typed address open; a `$document` rule still blocks its page. The page
    /// holding the image has a `$generichide` exception (as EasyList has for 127.0.0.1), which must not unblock it (#1762).
    func testListedHostBlocksSubresourcesButNotAClickedTopLevelLink() async throws {
        let window = launch()
        registerLists()
        serve(list1, Self.redirectorList, etag: nil, lastModified: nil)
        serve(list2, Self.quietList, etag: nil, lastModified: nil)
        tl_registerPages()
        let services = try services()
        let workspace = try workspace
        let browser = try browser
        workspace.contentBlocking.setFilterListsEnabled(true)
        let active = await waitForActiveLists(services)
        XCTAssertTrue(active, "Lists compile (phase \(services.filterLists.phase), errors \(services.filterLists.errors))")

        // Subresource and child frame on another site: still blocked, never requested.
        let post = browser.openTab(url: fixtureURL("/tco/post"))
        let posted = await waitUntil(timeout: 10) { post.state.title == "Post Done" && !post.state.isLoading }
        XCTAssertTrue(posted, "The post page reports (title \(post.state.title))")
        let pixelResult = try await text("#pixel", in: post)
        XCTAssertEqual(pixelResult, "blocked", "The listed host is blocked as an image")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/tco/pixel.png", origin: .secondary), 0)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/tco/frame", origin: .secondary), 0,
                       "The listed host is blocked as an iframe")
        XCTAssertGreaterThanOrEqual(services.filterLists.blockedCounter.count(for: post.id), 2)

        // A real click on the link: the redirector and the page it sends to open in the same tab.
        let clicked = try await clickElement("#same", in: try webView(of: post))
        XCTAssertTrue(clicked)
        let landed = await waitUntil(timeout: 10) { post.state.title == "Landed" && !post.state.isLoading }
        XCTAssertTrue(landed, "The clicked t.co-style link opens (title \(post.state.title), "
                      + "failure \(String(describing: post.state.navigationFailure)))")
        XCTAssertNil(post.state.navigationFailure)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/tco/r", origin: .secondary), 1)

        // The same link with target=_blank (X opens links in a new tab).
        post.goBack()
        let back = await waitUntil(timeout: 10) { post.state.title == "Post Done" || post.state.title == "Post" }
        XCTAssertTrue(back)
        try await Task.sleep(for: .milliseconds(300))
        let clickedBlank = try await clickElement("#blank", in: try webView(of: post))
        XCTAssertTrue(clickedBlank)
        let opened = await waitUntil(timeout: 10) {
            browser.selectedTab?.id != post.id && browser.selectedTab?.state.title == "Landed"
        }
        XCTAssertTrue(opened, "The link opens in a new tab (selected \(browser.selectedTab?.state.title ?? "none"), "
                      + "failure \(String(describing: browser.selectedTab?.state.navigationFailure)))")
        XCTAssertNil(browser.selectedTab?.state.navigationFailure)

        // A typed address of the listed host.
        let typed = browser.openTab(url: fixtureURL("/tco/landing?typed=1", secondary: true))
        let typedLoaded = await waitUntil(timeout: 10) { typed.state.title == "Landed" && !typed.state.isLoading }
        XCTAssertTrue(typedLoaded)
        XCTAssertNil(typed.state.navigationFailure)

        // A rule that names documents still stops the page.
        let strict = browser.openTab(url: fixtureURL("/tco-strict/page"))
        let refused = await waitUntil(timeout: 10) { strict.state.navigationFailure != nil }
        XCTAssertTrue(refused, "$document blocks the page (title \(strict.state.title))")
        XCTAssertEqual(strict.state.navigationFailure?.domain, "WebKitErrorDomain")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/tco-strict/page"), 0)

        // The built-in starter list: a page whose address holds /ads/ opens; its /ads/ subresources stay blocked
        // (the starter-list scenarios cover those).
        fixtureServer.registerRoute("/ads/about") { _ in
            .html("<!doctype html><html><head><title>Ads Page</title></head><body>about our ads</body></html>")
        }
        let adsPage = browser.openTab(url: fixtureURL("/ads/about"))
        let adsLoaded = await waitUntil(timeout: 10) { adsPage.state.title == "Ads Page" && !adsPage.state.isLoading }
        XCTAssertTrue(adsLoaded, "A top-level page under /ads/ opens (failure \(String(describing: adsPage.state.navigationFailure)))")
        // The plan: plain host rules come before the top-level allowance, the $document rule after it.
        let plan = try XCTUnwrap(services.filterLists.plan)
        let network = try XCTUnwrap(plan.shards.first { $0.contains(FilterListConverter.topLevelDocumentAllowance) })
        let allowAt = try XCTUnwrap(network.firstIndex(of: FilterListConverter.topLevelDocumentAllowance))
        let hostAt = try XCTUnwrap(network.firstIndex { $0.contains("localhost") && $0.contains("\"block\"") })
        let strictAt = try XCTUnwrap(network.firstIndex { $0.contains("tco-strict") })
        XCTAssertLessThan(hostAt, allowAt, "||host^ is cancelled for top-level pages")
        XCTAssertGreaterThan(strictAt, allowAt, "$document keeps blocking pages")
        XCTAssertTrue(FilterListConverter.namesDocuments(network[strictAt]))
        XCTAssertFalse(FilterListConverter.namesDocuments(network[hostAt]))
        // (#1762) EasyList's `@@://127.0.0.1$generichide` turns hiding off there, never network blocking.
        XCTAssertFalse(plan.shards.joined().contains { $0.contains("ignore-previous-rules") && $0.contains("127.0.0.1") },
                       "A $generichide exception is not a network exception")
        XCTAssertTrue(plan.documentExceptions.contains { $0.disablesGenericHide && $0.matches(url: fixtureURL("/tco/post")) })
        _ = window
        await assertTabsMatchWebKit()
        await assertClosedTabsAreFreed()
    }
}

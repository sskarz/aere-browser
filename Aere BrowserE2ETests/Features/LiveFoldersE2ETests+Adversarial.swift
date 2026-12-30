@testable import Aere_Browser
import AppKit
import Foundation
import os
import XCTest

/// (M14) Live Folders against hostile feeds: oversized, slow, redirecting, entity bombs, deep nesting, thousands of
/// items, control / bidi characters, script and data links. Every feed comes from the loopback fixture server (or is
/// handed to the parser as bytes); nothing real is fetched.
@MainActor
extension LiveFoldersE2ETests {
    private func parse(_ xml: String, base: String = "http://feeds.test/feed.xml") -> Result<ParsedFeed, FeedParseError> {
        FeedParser.parse(Data(xml.utf8), base: URL(string: base))
    }

    func rss(_ items: String, title: String = "T") -> String {
        "<?xml version=\"1.0\"?><rss version=\"2.0\"><channel><title>\(title)</title>\(items)</channel></rss>"
    }

    /// Creates a folder for `path` and waits for its first answer; returns the folder id and its status.
    private func create(_ path: String, name: String? = nil) async throws -> (id: UUID, status: LiveFolderStatus) {
        let workspace = try workspace
        let browser = try browser
        let before = workspace.liveFolders.completedRefreshes
        let folder = try XCTUnwrap(workspace.liveFolders.create(feedURL: fixtureURL(path).absoluteString, name: name, in: browser.currentSpace))
        let done = await waitForRefresh(after: before, timeout: 20)
        XCTAssertTrue(done, "The fetch for \(path) finished")
        return (folder.id, try XCTUnwrap(workspace.liveFolders.status(for: folder.id)))
    }

    /// The longest time the main thread went without running a timer while `body` ran (responsiveness).
    private func longestMainThreadStall(during body: () async throws -> Void) async rethrows -> TimeInterval {
        var last = Date()
        var longest: TimeInterval = 0
        let timer = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { _ in
            MainActor.assumeIsolated {
                longest = max(longest, Date().timeIntervalSince(last))
                last = Date()
            }
        }
        defer { timer.invalidate() }
        try await body()
        return longest
    }

    /// The most work the main thread did between two runs of a timer while `body` ran. Its work, not the time that passes: a
    /// busy Mac adds only to the second. A wait costs no work: `serveOnceMainRuns` finds that.
    private func longestMainThreadWork(during body: () async throws -> Void) async rethrows -> TimeInterval {
        var last = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        var longest: TimeInterval = 0
        let timer = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { _ in
            MainActor.assumeIsolated {
                let now = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                longest = max(longest, Double(now - last) / 1e9)
                last = now
            }
        }
        defer { timer.invalidate() }
        try await body()
        return max(longest, Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - last) / 1e9)
    }

    /// Serves `body` at `path` only once the main thread ran something after the request came. A fetch that the main thread
    /// waits for never gets it (an empty 500 instead).
    private func serveOnceMainRuns(_ path: String, body: Data, omitsContentLength: Bool = false) {
        fixtureServer.registerRoute(path) { _ in
            let ran = DispatchSemaphore(value: 0)
            DispatchQueue.main.async { ran.signal() }
            guard ran.wait(timeout: .now() + 10) == .success else {
                return .init(statusCode: 500, statusText: "Main thread held", body: Data())
            }
            return .init(contentType: "application/rss+xml", body: body, omitsContentLength: omitsContentLength)
        }
    }

    // MARK: Parser

    /// [testTitlesAreOneLinePlainTextWithoutControlOrBidiCharacters] 
    /// [testOnlyWebLinksSurviveAndRelativeOnesResolveAgainstTheFeed] 
    /// [testAtomPicksTheAlternateLinkThenTheFirstAndHandlesXHTMLTitles] 
    /// [testEntityDeclarationsAreRefusedInEveryEncoding] 
    /// [testDeepNestingTooMuchTextAndNonFeedsAreRefused] 
    /// Lessons guarded: #565.
    func testParserKeepsOneLinePlainTitlesWebLinksAndRefusesEntitiesAndDeepNesting() async throws {
        try scenario("AdversarialLiveFoldersE2ETests.testTitlesAreOneLinePlainTextWithoutControlOrBidiCharacters (#66)") {
            let hostile = "  Hello\u{202E}\u{7F}\u{85}\u{200B} <b>World</b>\n\tsecond &amp; &lt;i&gt;line&lt;/i&gt; &#x41;&#66; \u{2028}end  "
            let xml = rss("<item><title><![CDATA[\(hostile)]]></title><link>https://a.test/1</link></item>")
            let feed = try parse(xml).get()
            // Entity-escaped markup is kept as the literal text it is (titles are never interpreted as HTML).
            XCTAssertEqual(feed.items.first?.title, "Hello World second & <i>line</i> AB end")
            // Characters XML 1.0 forbids (bell, NUL) make the whole document damaged: a status, no rows.
            XCTAssertEqual(parse(rss("<item><title>a\u{7}b</title><link>https://a.test/1</link></item>")), .failure(.malformed))
            let long = String(repeating: "x", count: 600)
            let capped = try parse(rss("<item><title>\(long)</title><link>https://a.test/2</link></item>")).get()
            XCTAssertEqual(capped.items.first?.title.count, LiveFeedLimits.maxTitleCharacters)
            // A title that is only tags / controls falls back to the link's host.
            let empty = try parse(rss("<item><title>&lt;br&gt;\u{202E}</title><link>https://host.test/3</link></item>")).get()
            XCTAssertEqual(empty.items.first?.title, "host.test")
        }

        try scenario("AdversarialLiveFoldersE2ETests.testOnlyWebLinksSurviveAndRelativeOnesResolveAgainstTheFeed") {
            _ = relaunchSession(storageID: nil)  // fresh session, like the separate test had
            let items = [
                "<item><title>js</title><link>javascript:alert(1)</link></item>",
                "<item><title>data</title><link>data:text/html,hi</link></item>",
                "<item><title>file</title><link>file:///etc/passwd</link></item>",
                "<item><title>ftp</title><link>ftp://a.test/x</link></item>",
                "<item><title>none</title></item>",
                "<item><title>rel</title><link>/posts/7?x=1#frag</link></item>",
                "<item><title>creds</title><link>https://user:secret@a.test/p</link></item>",
                "<item><title>abs</title><link>https://a.test/abs</link></item>",
            ].joined()
            let feed = try parse(rss(items), base: "https://feeds.test/dir/feed.xml").get()
            XCTAssertEqual(feed.items.map(\.title).sorted(), ["abs", "creds", "rel"])
            XCTAssertEqual(feed.skipped, 5)
            let urls = Dictionary(uniqueKeysWithValues: feed.items.map { ($0.title, $0.url.absoluteString) })
            XCTAssertEqual(urls["rel"], "https://feeds.test/posts/7?x=1", "Resolved against the feed; the fragment is dropped")
            XCTAssertEqual(urls["creds"], "https://a.test/p", "Credentials never reach a row")
        }

        try scenario("AdversarialLiveFoldersE2ETests.testAtomPicksTheAlternateLinkThenTheFirstAndHandlesXHTMLTitles") {
            _ = relaunchSession(storageID: nil)  // fresh session, like the separate test had
            let xml = """
            <?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom"><title>A</title>
            <entry><title type="xhtml"><div xmlns="http://www.w3.org/1999/xhtml">One <b>bold</b> title</div></title>
            <link rel="self" href="/self"/><link rel="alternate" href="/one"/><id>urn:1</id><updated>2026-01-02T03:04:05Z</updated></entry>
            <entry><title>Two</title><link href="/two"/><id>urn:2</id><published>2026-01-03T03:04:05Z</published></entry>
            <entry><title>Three</title><link rel="enclosure" href="/three.mp3"/><id>urn:3</id></entry></feed>
            """
            let feed = try parse(xml, base: "https://a.test/feed").get()
            XCTAssertEqual(feed.items.map(\.title), ["Two", "One bold title", "Three"], "Newest first, undated last")
            XCTAssertEqual(feed.items.map(\.url.absoluteString), ["https://a.test/two", "https://a.test/one", "https://a.test/three.mp3"])
            XCTAssertEqual(feed.items.map(\.guid), ["urn:2", "urn:1", "urn:3"])
        }

        try scenario("AdversarialLiveFoldersE2ETests.testEntityDeclarationsAreRefusedInEveryEncoding") {
            _ = relaunchSession(storageID: nil)  // fresh session, like the separate test had
            let bomb = """
            <?xml version="1.0"?><!DOCTYPE lolz [<!ENTITY lol "lol"><!ENTITY lol2 "&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;">
            <!ENTITY lol3 "&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;">]>
            <rss version="2.0"><channel><title>&lol3;</title><item><title>&lol3;</title><link>https://a.test/x</link></item></channel></rss>
            """
            XCTAssertEqual(parse(bomb), .failure(.forbidden("entity declarations")))
            // UTF-16 hides the "<!ENTITY" bytes from the fast check; the parser's own callback must still stop it.
            let utf16 = try XCTUnwrap(bomb.data(using: .utf16))
            let result = FeedParser.parse(utf16, base: nil)
            guard case .failure(let error) = result else { return XCTFail("A UTF-16 entity bomb must not parse") }
            XCTAssertEqual(error, .forbidden("entity declarations"))
        }

        scenario("AdversarialLiveFoldersE2ETests.testDeepNestingTooMuchTextAndNonFeedsAreRefused") {
            _ = relaunchSession(storageID: nil)  // fresh session, like the separate test had
            let deep = String(repeating: "<a>", count: 200) + String(repeating: "</a>", count: 200)
            XCTAssertEqual(parse("<?xml version=\"1.0\"?><rss version=\"2.0\"><channel>\(deep)</channel></rss>"), .failure(.tooDeep))
            let text = String(repeating: "x", count: LiveFeedLimits.maxTextCharacters + 10)
            XCTAssertEqual(parse(rss("<item><description>\(text)</description><link>https://a.test/</link></item>")), .failure(.tooMuchText))
            XCTAssertEqual(parse("<html><body>hi</body></html>"), .failure(.notAFeed))
            XCTAssertEqual(parse("not xml at all"), .failure(.notAFeed))
            if case .success = parse("<rss version=\"2.0\"><channel><item><title>x</item></channel>") { XCTFail("Damaged XML must fail") }
        }

    }

    /// [testAThousandItemsKeepTheNewest25AndParseStopsAt500] 
    /// [testAThousandItemFeedBecomesTwentyFiveRowsAndHostileTitlesAreCleanInTheSidebar] 
    func testAThousandItemFeedsKeepTheNewest25() async throws {
        try scenario("AdversarialLiveFoldersE2ETests.testAThousandItemsKeepTheNewest25AndParseStopsAt500") {
            let items = (1...1000).map { index in
                "<item><title>Item \(index)</title><link>https://a.test/\(index)</link><pubDate>\(FixtureFeed.rfc822(index))</pubDate></item>"
            }.joined()
            let feed = try parse(rss(items)).get()
            XCTAssertEqual(feed.items.count, 25)
            XCTAssertEqual(feed.items.first?.title, "Item 1")
            XCTAssertEqual(feed.items.last?.title, "Item 25")
            // Only the first 500 were read: the newest of items 501…1000 would have been listed first otherwise.
            let reversed = (1...1000).reversed().map { index in
                "<item><title>Item \(index)</title><link>https://a.test/\(index)</link><pubDate>\(FixtureFeed.rfc822(index))</pubDate></item>"
            }.joined()
            let oldestFirst = try parse(rss(reversed)).get()
            XCTAssertEqual(oldestFirst.items.first?.title, "Item 501", "The parser stops after 500 items (the oldest 500 here)")
        }

        try await scenario("AdversarialLiveFoldersE2ETests.testAThousandItemFeedBecomesTwentyFiveRowsAndHostileTitlesAreCleanInTheSidebar") {
            _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let items = (1...1000).map { index in
                "<item><title>Big \(index)</title><link>/big/\(index)</link><pubDate>\(FixtureFeed.rfc822(index))</pubDate></item>"
            }.joined()
            serveBody("<?xml version=\"1.0\"?><rss version=\"2.0\"><channel><title>Big</title>\(items)</channel></rss>", at: "/many.xml")
            let stall = try await longestMainThreadStall {
                let result = try await create("/many.xml")
                XCTAssertEqual(try liveRows(result.id).count, 25)
                XCTAssertEqual(try liveRows(result.id).first?.title, "Big 1")
            }
            XCTAssertLessThan(stall, 0.5)

            let hostile = "Click\u{202E}gnp.exe <script>alert(1)</script>\u{7F}now"
            serveBody("""
            <?xml version="1.0"?><rss version="2.0"><channel><title>Hostile</title>
            <item><title>\(FixtureFeed.escaped(hostile))</title><link>javascript:alert(1)</link></item>
            <item><title>\(FixtureFeed.escaped(hostile))</title><link>/ok</link></item></channel></rss>
            """, at: "/hostile.xml")
            let hostileResult = try await create("/hostile.xml")
            let rows = try liveRows(hostileResult.id)
            XCTAssertEqual(rows.count, 1, "The javascript: item is dropped")
            XCTAssertEqual(rows.first?.title, "Clickgnp.exe alert(1) now")
            XCTAssertEqual(rows.first?.url?.absoluteString, fixtureURL("/ok").absoluteString)
        }

    }

    // MARK: Network

    /// (Polish 2026-12-13, G4) A real feed over 5 MB: items padded with XML comments (they don't count as text), one
    /// item out of date order every ten so the date sort is what orders the rows. `count` items, newest = "Huge 1".
    private func hugeFeed(items count: Int, padding: Int = 12_000) -> Data {
        let pad = "<!--" + String(repeating: "p", count: padding) + "-->"
        var body = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><rss version=\"2.0\"><channel><title>Huge Feed</title>\n"
        body.reserveCapacity(count * (padding + 300))
        for block in stride(from: 1, through: count, by: 10) {
            for index in (block..<min(block + 10, count + 1)).reversed() {
                body += "<item><title>Huge \(index)</title><link>/huge/\(index)</link><guid>huge-\(index)</guid>"
                    + "<pubDate>\(FixtureFeed.rfc822(index * 60))</pubDate>\(pad)</item>\n"
            }
        }
        body += "</channel></rss>"
        return Data(body.utf8)
    }

    /// Story: I subscribe to a feed that is bigger than 5 MB. Before, the folder said "larger than 5 MB, not read" and
    /// stayed empty. Now it shows the 25 newest items of the part that was read (date order), says in the folder's
    /// status that only part of the feed was read, and the app never stalls. Both a declared Content-Length and a
    /// streamed body are cut while downloading (the client hangs up near 5 MB).
    func testAFeedOverTheSizeCapKeepsItsNewestItemsAndSaysSo() async throws {
        try scenario("the cut keeps whole items only, and a cut document parses") {
            let feed = String(decoding: hugeFeed(items: 3, padding: 10), as: UTF8.self)
            let cutInsideThird = Data(feed.utf8).prefix(feed.utf8.count - 40)  // inside the last item
            let whole = try XCTUnwrap(FeedCut.toLastItem(cutInsideThird))
            XCTAssertTrue(String(decoding: whole, as: UTF8.self).hasSuffix("</item>"))
            let parsed = try FeedParser.parse(whole, base: URL(string: "http://feeds.test/"), truncated: true).get()
            XCTAssertEqual(parsed.items.count, 2, "only the whole items")
            XCTAssertTrue(parsed.truncated)
            XCTAssertNil(FeedCut.toLastItem(Data("<rss><channel><item><title>x".utf8)), "no whole item: nothing to keep")
            // The same cut bytes without the flag are a damaged feed, as before.
            XCTAssertEqual(FeedParser.parse(whole, base: nil), .failure(.malformed))
        }

        try await scenario("over 5 MB, declared and streamed: the newest 25, a plain note, no stall") {
            _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let big = hugeFeed(items: 700)
            XCTAssertGreaterThan(big.count, LiveFeedLimits.maxBytes + 1_048_576, "the fixture is over the cap")
            fixtureServer.registerRoute("/huge.xml") { _ in .init(contentType: "application/rss+xml", body: big) }
            fixtureServer.registerRoute("/huge-stream.xml") { _ in
                .init(contentType: "application/rss+xml", body: big, omitsContentLength: true)
            }
            var results: [(id: UUID, status: LiveFolderStatus)] = []
            let stall = try await longestMainThreadStall {
                results.append(try await create("/huge.xml"))
                results.append(try await create("/huge-stream.xml"))
            }
            for (id, status) in results {
                XCTAssertNil(status.lastError, "a large feed is read, not refused")
                XCTAssertTrue(status.partial)
                XCTAssertTrue(status.summary.contains(LiveFolderStatus.partialNote), status.summary)
                XCTAssertFalse(status.summary.contains("MB"), "plain words: \(status.summary)")
                let rows = try liveRows(id)
                XCTAssertEqual(rows.count, LiveFolderPolicy.maxRows)
                XCTAssertEqual(rows.map(\.title), (1...25).map { "Huge \($0)" }, "newest first by date")
                XCTAssertEqual(status.unread, 25)
                // The folder row says it too (tooltip and accessibility value carry the summary).
                let workspace = try workspace
                XCTAssertEqual(workspace.liveFolders.status(for: id)?.summary, status.summary)
            }
            XCTAssertLessThan(stall, 0.5, "Reading a large feed never blocks the main thread")
        }

        try await scenario("a later small answer clears the note") {
            _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let feed = FixtureFeed()
            feed.set([FixtureFeedItem("Small 1", age: 60)])
            let big = hugeFeed(items: 700)
            let serveBig = OSAllocatedUnfairLock(initialState: true)
            fixtureServer.registerRoute("/switching.xml") { request in
                serveBig.withLock { $0 } ? .init(contentType: "application/rss+xml", body: big) : feed.response(for: request)
            }
            let (id, status) = try await create("/switching.xml")
            XCTAssertTrue(status.partial)
            serveBig.withLock { $0 = false }
            let workspace = try workspace
            let before = workspace.liveFolders.completedRefreshes
            workspace.liveFolders.refreshAll()
            let done = await waitForRefresh(after: before, timeout: 20)
            XCTAssertTrue(done)
            let after = try XCTUnwrap(workspace.liveFolders.status(for: id))
            XCTAssertFalse(after.partial)
            XCTAssertFalse(after.summary.contains(LiveFolderStatus.partialNote), after.summary)
        }
    }

    /// [testOversizedFeedsAreRefusedAndTheAppStaysResponsive] (since 2026-12-13 only a body with no whole item in its first 5 MB is refused) 
    /// [testASlowFeedTimesOutWithAStatus] 
    func testOversizedAndSlowFeedsEndWithAStatus() async throws {
        try await scenario("AdversarialLiveFoldersE2ETests.testOversizedFeedsAreRefusedAndTheAppStaysResponsive") {
            _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let big = Data(repeating: UInt8(ascii: " "), count: 6 * 1_048_576)
            serveOnceMainRuns("/big.xml", body: big)
            serveOnceMainRuns("/big-stream.xml", body: big, omitsContentLength: true)
            var results: [LiveFolderStatus] = []
            let work = try await longestMainThreadWork {
                results.append(try await create("/big.xml").status)
                results.append(try await create("/big-stream.xml").status)
            }
            for status in results {
                XCTAssertTrue(status.lastError?.contains("larger than 5 MB") ?? false, "\(String(describing: status.lastError))")
                XCTAssertEqual(status.unread, 0)
            }
            XCTAssertLessThan(work, 0.5, "Fetching and refusing a 6 MB feed is no work for the main thread")
        }

        try await scenario("AdversarialLiveFoldersE2ETests.testASlowFeedTimesOutWithAStatus") {
            _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light", "--live-folder-timeout-seconds=1"])
            fixtureServer.registerRoute("/slow.xml") { _ in
                .init(contentType: "application/rss+xml", body: Data("<rss/>".utf8), delay: 20)
            }
            let started = Date()
            let (id, status) = try await create("/slow.xml")
            XCTAssertLessThan(Date().timeIntervalSince(started), 10)
            XCTAssertTrue(status.lastError?.contains("too long") ?? false, "\(String(describing: status.lastError))")
            XCTAssertEqual(try liveRows(id).count, 0)
            XCTAssertTrue(status.summary.hasPrefix("Couldn't refresh"))
        }

    }

    /// [testRedirectsGoOnlyToHTTPSOrLoopbackAndAreCapped] 
    /// [testFeedsNeverSendOrKeepCookiesOrCredentials] 
    func testRedirectsAndCookiesOfFetches() async throws {
        try await scenario("AdversarialLiveFoldersE2ETests.testRedirectsGoOnlyToHTTPSOrLoopbackAndAreCapped") {
            _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            fixtureServer.clearRequests()  // the parts of one test share a server: count only this part's own requests
            let feed = serve(FixtureFeed(), at: "/real.xml")
            feed.set(stories(3), title: "Real")
            // Loopback → plain http elsewhere: stopped. Loopback → loopback (localhost): the fixture's own, allowed.
            fixtureServer.registerRoute("/to-insecure.xml") { _ in
                .init(statusCode: 302, statusText: "Found", headers: ["Location": "http://feeds.example.invalid/feed.xml"], body: Data())
            }
            let secondary = fixtureServer.secondaryBaseURL.absoluteString + "/real.xml"
            fixtureServer.registerRoute("/to-loopback.xml") { _ in
                .init(statusCode: 302, statusText: "Found", headers: ["Location": secondary], body: Data())
            }
            fixtureServer.registerRoute("/loop.xml") { _ in
                .init(statusCode: 302, statusText: "Found", headers: ["Location": "/loop.xml"], body: Data())
            }
            let insecure = try await create("/to-insecure.xml")
            XCTAssertTrue(insecure.status.lastError?.contains("insecure") ?? false, "\(String(describing: insecure.status.lastError))")
            XCTAssertEqual(try liveRows(insecure.id).count, 0)
            let looping = try await create("/loop.xml")
            XCTAssertNotNil(looping.status.lastError, "A redirect loop is cut after \(LiveFeedLimits.maxRedirects)")
            XCTAssertLessThanOrEqual(fixtureServer.requestCount(matchingPath: "/loop.xml"), LiveFeedLimits.maxRedirects + 1)
            // (The secondary origin has no /real.xml route of its own in `serve`: routes are per path, both origins.)
            let loopback = try await create("/to-loopback.xml")
            XCTAssertNil(loopback.status.lastError, "Loopback to loopback is allowed: \(String(describing: loopback.status.lastError))")
            XCTAssertEqual(try liveRows(loopback.id).count, 3)
        }

        try await scenario("AdversarialLiveFoldersE2ETests.testFeedsNeverSendOrKeepCookiesOrCredentials") {
            _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            fixtureServer.clearRequests()  // the parts of one test share a server: count only this part's own requests
            let feed = FixtureFeed()
            feed.set(stories(2))
            fixtureServer.registerRoute("/cookie.xml") { request in
                var response = feed.response(for: request)
                response = .init(contentType: "application/rss+xml", headers: ["Set-Cookie": "session=abc; Path=/"], body: response.body)
                return response
            }
            let workspace = try workspace
            let browser = try browser
            // The address carries a user name and password: they are dropped, never sent.
            let address = fixtureURL("/cookie.xml").absoluteString.replacingOccurrences(of: "http://", with: "http://alice:secret@")
            let before = workspace.liveFolders.completedRefreshes
            let folder = try XCTUnwrap(workspace.liveFolders.create(feedURL: address, in: browser.currentSpace))
            XCTAssertFalse(workspace.liveFolders.status(for: folder.id)?.feedURL.absoluteString.contains("secret") ?? true)
            let first = await waitForRefresh(after: before)
            XCTAssertTrue(first)
            let again = workspace.liveFolders.completedRefreshes
            workspace.liveFolders.refresh(folder.id)
            let second = await waitForRefresh(after: again)
            XCTAssertTrue(second)
            for request in fixtureServer.recordedRequests where request.path == "/cookie.xml" {
                XCTAssertNil(request.headers["cookie"], "No cookie is ever sent")
                XCTAssertNil(request.headers["authorization"], "No credentials are ever sent")
            }
            XCTAssertGreaterThanOrEqual(fixtureServer.requestCount(matchingPath: "/cookie.xml"), 2)
        }

    }

    /// [testEntityBombDoctypeAndExternalSubsetsAreRefusedWithoutFetchingAnything] 
    /// [testDeepNestingNonFeedsAndDamagedFeedsEndWithAStatusAndTheFolderSurvives] 
    func testEntityBombsAndDamagedFeedsEndWithAStatus() async throws {
        try await scenario("AdversarialLiveFoldersE2ETests.testEntityBombDoctypeAndExternalSubsetsAreRefusedWithoutFetchingAnything") {
            _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            fixtureServer.clearRequests()  // the parts of one test share a server: count only this part's own requests
            serveBody("""
            <?xml version="1.0"?><!DOCTYPE lolz [<!ENTITY lol "lol"><!ENTITY lol2 "&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;">]>
            <rss version="2.0"><channel><title>&lol2;</title><item><title>&lol2;</title><link>https://a.test/x</link></item></channel></rss>
            """, at: "/bomb.xml")
            let external = fixtureServer.primaryBaseURL.absoluteString + "/evil.dtd"
            serveBody("""
            <?xml version="1.0"?><!DOCTYPE rss SYSTEM "\(external)">
            <rss version="2.0"><channel><title>x</title><item><title>y</title><link>https://a.test/y</link></item></channel></rss>
            """, at: "/external.xml")
            let bomb = try await create("/bomb.xml")
            XCTAssertTrue(bomb.status.lastError?.contains("entity declarations") ?? false, "\(String(describing: bomb.status.lastError))")
            XCTAssertEqual(try liveRows(bomb.id).count, 0)
            let outside = try await create("/external.xml")
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/evil.dtd"), 0, "An external DTD is never fetched")
            // The document itself is harmless without a declaration: it reads (one item), the DTD reference is ignored.
            XCTAssertEqual(try liveRows(outside.id).count, 1)
        }

        try await scenario("AdversarialLiveFoldersE2ETests.testDeepNestingNonFeedsAndDamagedFeedsEndWithAStatusAndTheFolderSurvives") {
            _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let deep = String(repeating: "<a>", count: 500) + String(repeating: "</a>", count: 500)
            serveBody("<?xml version=\"1.0\"?><rss version=\"2.0\"><channel>\(deep)</channel></rss>", at: "/deep.xml")
            serveBody("<html><body><h1>Not a feed</h1></body></html>", at: "/page.xml", contentType: "text/html")
            serveBody("<rss version=\"2.0\"><channel><item><title>x</item></channel>", at: "/damaged.xml")
            for (path, needle) in [("/deep.xml", "nested too deeply"), ("/page.xml", "isn't an RSS or Atom"), ("/damaged.xml", "damaged")] {
                let result = try await create(path)
                XCTAssertTrue(result.status.lastError?.contains(needle) ?? false, "\(path): \(String(describing: result.status.lastError))")
                XCTAssertNotNil(try workspace.items[result.id], "The folder stays; it just shows its status")
            }
            // A failed first fetch keeps the placeholder name, and the status shows on the row.
            do {
                let window = try mainWindow(of: try browser)
                window.layoutIfNeeded()
                let row = try XCTUnwrap(try browser.rootView.sidebar.pinnedRows.compactMap { $0 as? FolderRowView }.first)
                XCTAssertTrue((row.accessibilityValue() as? String ?? "").contains("Couldn't refresh"))
            }
        }

    }

    func testRapidRefreshesDoNotOverlapAndTheModelSettles() async throws {
        _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let feed = serve(FixtureFeed(), at: "/feed.xml")
        feed.set(stories(5))
        let workspace = try workspace
        let browser = try browser
        let folder = try XCTUnwrap(workspace.liveFolders.create(feedURL: fixtureURL("/feed.xml").absoluteString, in: browser.currentSpace))
        let filled = await waitUntil { workspace.liveFolders.unreadCount(in: folder.id) == 5 }
        XCTAssertTrue(filled)
        let requestsBefore = fixtureServer.requestCount(matchingPath: "/feed.xml")
        for _ in 0..<20 { workspace.liveFolders.refresh(folder.id) }
        let settled = await waitUntil { !(workspace.liveFolders.status(for: folder.id)?.isRefreshing ?? true) }
        XCTAssertTrue(settled)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/feed.xml") - requestsBefore, 1, "A refresh already running is left alone")
        // Deleting the folder while a refresh is in flight leaves nothing behind.
        workspace.liveFolders.refresh(folder.id)
        workspace.delete(folder.id)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertTrue(workspace.liveFolders.folders.isEmpty)
        XCTAssertTrue(workspace.items.values.filter { $0.url?.path.hasPrefix("/story/") == true }.isEmpty)
    }
}

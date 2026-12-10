@testable import Aere_Browser
import AppKit
import Foundation
import Network
import os
import SQLite3
import WebKit
import XCTest

/// (M14 QA) Live Folders, second round: hostile transport (decoded-size bombs, endless chunked bodies, drip feeds,
/// hostile redirects and challenges, lying lengths), hostile documents, row bookkeeping after the user took a row out
/// and closed it, folders / profiles deleted mid-fetch, relaunch mid-fetch, two windows, incognito routes, ids, and the
/// migration on top of a rebuilt `sidebar_items`. Feeds come only from loopback servers; nothing real is fetched.
@MainActor
extension LiveFoldersE2ETests {
    private var app: AereAppController { AereAppController.shared }

    // MARK: Helpers

    private func parse(_ data: Data, base: String = "https://feeds.test/feed.xml") -> Result<ParsedFeed, FeedParseError> {
        FeedParser.parse(data, base: URL(string: base))
    }

    private func parse(_ xml: String, base: String = "https://feeds.test/feed.xml") -> Result<ParsedFeed, FeedParseError> {
        parse(Data(xml.utf8), base: base)
    }

    /// Creates a folder for an absolute address and waits for its first answer.
    private func createAbsolute(_ address: String, timeout: TimeInterval = 20) async throws -> (id: UUID, status: LiveFolderStatus) {
        let workspace = try workspace
        let browser = try browser
        let before = workspace.liveFolders.completedRefreshes
        let folder = try XCTUnwrap(workspace.liveFolders.create(feedURL: address, in: browser.currentSpace))
        let done = await waitForRefresh(after: before, timeout: timeout)
        XCTAssertTrue(done, "The fetch for \(address) finished")
        return (folder.id, try XCTUnwrap(workspace.liveFolders.status(for: folder.id)))
    }

    private func create(_ path: String, timeout: TimeInterval = 20) async throws -> (id: UUID, status: LiveFolderStatus) {
        try await createAbsolute(fixtureURL(path).absoluteString, timeout: timeout)
    }

    private func gzip(zeros count: Int) throws -> Data {
        let input = FileManager.default.temporaryDirectory.appendingPathComponent("aere-qa-\(UUID().uuidString).bin")
        try Data(count: count).write(to: input)
        defer { try? FileManager.default.removeItem(at: input) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        process.arguments = ["-c", input.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return data
    }

    private func dotIDs(in window: NSWindow) -> [String] {
        var found: [String] = []
        func walk(_ view: NSView) {
            if let id = view.identifier?.rawValue, id.hasPrefix("aere.liveFolderUnreadDot."), !view.isHidden { found.append(id) }
            view.subviews.forEach(walk)
        }
        if let root = window.contentView { walk(root) }
        return found
    }

    private func sqlite(_ file: URL, _ sql: String) {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        var error: UnsafeMutablePointer<CChar>?
        let status = sqlite3_exec(db, sql, nil, nil, &error)
        XCTAssertEqual(status, SQLITE_OK, error.map { String(cString: $0) } ?? sql)
        sqlite3_free(error)
        sqlite3_close(db)
    }

    private func sqliteRows(_ file: URL, _ sql: String) -> [[String]] {
        var db: OpaquePointer?
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement); sqlite3_close(db) }
        guard sqlite3_open(file.path, &db) == SQLITE_OK, sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
        var rows: [[String]] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            rows.append((0..<sqlite3_column_count(statement)).map { index in
                sqlite3_column_text(statement, index).map { String(cString: $0) } ?? ""
            })
        }
        return rows
    }

    // MARK: A raw TCP server for bodies the fixture server can't produce (endless chunked, one byte at a time)

    private final class RawServer: @unchecked Sendable {
        let queue = DispatchQueue(label: "aere.qa.raw")
        private let listener: NWListener
        private let sent = OSAllocatedUnfairLock(initialState: 0)
        private let connections = OSAllocatedUnfairLock<[NWConnection]>(initialState: [])
        private(set) var port: UInt16 = 0
        let mode: Mode
        enum Mode { case endlessChunked, drip }

        init(_ mode: Mode) throws {
            self.mode = mode
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            listener = try NWListener(using: parameters)
        }

        var bytesSent: Int { sent.withLock { $0 } }

        func start() throws {
            let ready = DispatchSemaphore(value: 0)
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            listener.stateUpdateHandler = { state in if case .ready = state { ready.signal() } }
            listener.start(queue: queue)
            guard ready.wait(timeout: .now() + 5) == .success, let port = listener.port?.rawValue else {
                throw NSError(domain: "RawServer", code: 1)
            }
            self.port = port
        }

        func stop() {
            listener.cancel()
            connections.withLock { $0.forEach { $0.cancel() }; $0.removeAll() }
        }

        private func accept(_ connection: NWConnection) {
            connections.withLock { $0.append(connection) }
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] _, _, _, error in
                guard let self, error == nil else { return }
                switch self.mode {
                case .endlessChunked:
                    let head = "HTTP/1.1 200 OK\r\nContent-Type: application/rss+xml\r\nTransfer-Encoding: chunked\r\n\r\n"
                    connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
                    self.pump(connection)
                case .drip:
                    let head = "HTTP/1.1 200 OK\r\nContent-Type: application/rss+xml\r\nContent-Length: 100000\r\n\r\n"
                    connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
                    self.drip(connection)
                }
            }
        }

        private func pump(_ connection: NWConnection) {
            let chunk = Data(repeating: UInt8(ascii: " "), count: 65536)
            var framed = Data("10000\r\n".utf8)
            framed.append(chunk)
            framed.append(Data("\r\n".utf8))
            connection.send(content: framed, completion: .contentProcessed { [weak self] error in
                guard let self, error == nil else { return }
                self.sent.withLock { $0 += framed.count }
                // Hard stop for a client that never hangs up.
                if self.bytesSent > 200 * 1_048_576 { connection.cancel(); return }
                self.pump(connection)
            })
        }

        private func drip(_ connection: NWConnection) {
            connection.send(content: Data(" ".utf8), completion: .contentProcessed { [weak self] error in
                guard let self, error == nil else { return }
                self.sent.withLock { $0 += 1 }
                self.queue.asyncAfter(deadline: .now() + 0.3) { self.drip(connection) }
            })
        }
    }

    // MARK: Transport

    /// [testAGzipBombIsCutAtTheDecodedSizeNotTheCompressedSize] 
    /// [testAnEndlessChunkedStreamIsCutWhileStreamingAndADripFeedTimesOut] 
    func testGzipBombAndEndlessStreamsAreCut() async throws {
        try await scenario("AdversarialLiveFoldersQAE2ETests.testAGzipBombIsCutAtTheDecodedSizeNotTheCompressedSize") {
            _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let bomb = try gzip(zeros: 96 * 1_048_576)
            XCTAssertLessThan(bomb.count, 1_048_576, "The bomb is tiny on the wire")
            fixtureServer.registerRoute("/bomb.xml") { _ in
                .init(contentType: "application/rss+xml", headers: ["Content-Encoding": "gzip"], body: bomb)
            }
            let stall = try await longestStall {
                let result = try await create("/bomb.xml")
                XCTAssertTrue(result.status.lastError?.contains("larger than 5 MB") ?? false, "\(String(describing: result.status.lastError))")
                XCTAssertEqual(try liveRows(result.id).count, 0)
            }
            XCTAssertLessThan(stall, 0.5)
        }

        try await scenario("AdversarialLiveFoldersQAE2ETests.testAnEndlessChunkedStreamIsCutWhileStreamingAndADripFeedTimesOut") {
            _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light", "--live-folder-timeout-seconds=3"])
            let endless = try RawServer(.endlessChunked)
            try endless.start()
            defer { endless.stop() }
            let started = Date()
            let cut = try await createAbsolute("http://127.0.0.1:\(endless.port)/endless.xml")
            XCTAssertTrue(cut.status.lastError?.contains("larger than 5 MB") ?? false, "\(String(describing: cut.status.lastError))")
            XCTAssertLessThan(Date().timeIntervalSince(started), 8, "Cut by the size cap, not by waiting for the end")
            XCTAssertLessThan(endless.bytesSent, 120 * 1_048_576, "The client hung up instead of draining a 200 MB stream")
            XCTAssertEqual(try liveRows(cut.id).count, 0)

            let drip = try RawServer(.drip)
            try drip.start()
            defer { drip.stop() }
            let dripStarted = Date()
            let slow = try await createAbsolute("http://127.0.0.1:\(drip.port)/drip.xml")
            XCTAssertLessThan(Date().timeIntervalSince(dripStarted), 10, "One byte every 0.3 s never resets a total timeout")
            XCTAssertTrue(slow.status.lastError?.contains("too long") ?? false, "\(String(describing: slow.status.lastError))")
        }

    }

    private func longestStall(during body: () async throws -> Void) async rethrows -> TimeInterval {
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

    /// [testHostileRedirectsChallengesAndLyingResponsesEndWithAStatusAndNoRows] 
    /// [testFeedsNeverTouchTheSharedCookieJarOrTheProfilesCookieStore] 
    /// [testEncodingsAndByteOrderMarksParseThroughTheRealFetch] 
    func testHostileRedirectsCookieJarAndEncodings() async throws {
        try await scenario("AdversarialLiveFoldersQAE2ETests.testHostileRedirectsChallengesAndLyingResponsesEndWithAStatusAndNoRows") {
            _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            fixtureServer.clearRequests()  // the parts of one test share a server: count only this part's own requests
            for (path, target) in [("/to-file", "file:///etc/passwd"), ("/to-data", "data:text/xml,<rss/>"),
                                   ("/to-ftp", "ftp://127.0.0.1/feed.xml"), ("/to-js", "javascript:alert(1)")] {
                fixtureServer.registerRoute(path) { _ in
                    .init(statusCode: 302, statusText: "Found", headers: ["Location": target], body: Data())
                }
                let result = try await create(path)
                XCTAssertNotNil(result.status.lastError, "\(target) is refused: \(path)")
                XCTAssertEqual(try liveRows(result.id).count, 0)
                XCTAssertEqual(fixtureServer.requestCount(matchingPath: path), 1)
            }
            fixtureServer.registerRoute("/auth401") { _ in
                .init(statusCode: 401, statusText: "Unauthorized", headers: ["WWW-Authenticate": "Basic realm=\"feed\""], body: Data("no".utf8))
            }
            fixtureServer.registerRoute("/auth407") { _ in
                .init(statusCode: 407, statusText: "Proxy Authentication Required", headers: ["Proxy-Authenticate": "Basic realm=\"p\""], body: Data("no".utf8))
            }
            for path in ["/auth401", "/auth407"] {
                let result = try await create(path)
                XCTAssertNotNil(result.status.lastError, path)
                XCTAssertLessThanOrEqual(fixtureServer.requestCount(matchingPath: path), 2, "\(path): at most one transport retry")
                XCTAssertTrue(fixtureServer.recordedRequests.filter { $0.path == path }.allSatisfy { $0.headers["authorization"] == nil })
            }
            // A server that promises more than it sends, an HTML page, and a 304 nobody asked for.
            fixtureServer.registerRoute("/liar") { _ in
                .init(contentType: "application/rss+xml", body: Data("<rss version=\"2.0\"><channel>".utf8), declaredLength: 100_000)
            }
            let liar = try await create("/liar")
            XCTAssertNotNil(liar.status.lastError)
            fixtureServer.registerRoute("/html") { _ in .html("<html><body>Hello</body></html>") }
            let html = try await create("/html")
            XCTAssertTrue(html.status.lastError?.contains("isn't an RSS or Atom") ?? false, "\(String(describing: html.status.lastError))")
            fixtureServer.registerRoute("/unasked-304") { _ in
                .init(statusCode: 304, statusText: "Not Modified", contentType: "application/xml", body: Data())
            }
            let unasked = try await create("/unasked-304")
            XCTAssertNil(unasked.status.lastError, "A 304 keeps what is there (nothing)")
            XCTAssertEqual(try liveRows(unasked.id).count, 0)
        }

        try await scenario("AdversarialLiveFoldersQAE2ETests.testFeedsNeverTouchTheSharedCookieJarOrTheProfilesCookieStore") {
            _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            fixtureServer.clearRequests()  // the parts of one test share a server: count only this part's own requests
            let feed = FixtureFeed()
            feed.set(stories(2))
            fixtureServer.registerRoute("/cookies.xml") { request in
                let base = feed.response(for: request)
                return .init(contentType: "application/rss+xml", headers: ["Set-Cookie": "qa=1; Path=/; Max-Age=3600"], body: base.body)
            }
            let first = try await create("/cookies.xml")
            XCTAssertEqual(try liveRows(first.id).count, 2)
            _ = try await create("/cookies.xml")
            XCTAssertEqual(HTTPCookieStorage.shared.cookies(for: fixtureURL("/cookies.xml"))?.count ?? 0, 0)
            let engine = try XCTUnwrap(try browser.engine as? WebKitTabEngine)
            let profile = try XCTUnwrap(try browser.currentProfile).tabProfile
            let cookies = await engine.dataStore(for: profile).httpCookieStore.allCookies()
            XCTAssertFalse(cookies.contains { $0.name == "qa" }, "A feed's cookie never reaches the page's cookie store")
            for request in fixtureServer.recordedRequests where request.path == "/cookies.xml" {
                XCTAssertNil(request.headers["cookie"], "Never sent back")
            }
        }

        try await scenario("AdversarialLiveFoldersQAE2ETests.testEncodingsAndByteOrderMarksParseThroughTheRealFetch") {
            _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let utf8 = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><rss version=\"2.0\"><channel><title>BOM</title><item><title>Caf\u{E9} \u{4E16}\u{754C}</title><link>/bom</link></item></channel></rss>"
            var bom = Data([0xEF, 0xBB, 0xBF])
            bom.append(Data(utf8.utf8))
            let latin = "<?xml version=\"1.0\" encoding=\"ISO-8859-1\"?><rss version=\"2.0\"><channel><title>L</title><item><title>Caf\u{E9}</title><link>/latin</link></item></channel></rss>"
            let latinData = try XCTUnwrap(latin.data(using: .isoLatin1))
            let utf16 = try XCTUnwrap("<?xml version=\"1.0\" encoding=\"UTF-16\"?><rss version=\"2.0\"><channel><title>S</title><item><title>Sixteen \u{E9}</title><link>/sixteen</link></item></channel></rss>".data(using: .utf16))
            for (path, data, expected) in [("/bom", bom, "Caf\u{E9} \u{4E16}\u{754C}"), ("/latin", latinData, "Caf\u{E9}"), ("/utf16", utf16, "Sixteen \u{E9}")] {
                fixtureServer.registerRoute(path) { _ in .init(contentType: "text/xml", body: data) }
                let result = try await create(path)
                XCTAssertNil(result.status.lastError, "\(path): \(String(describing: result.status.lastError))")
                XCTAssertEqual(try liveRows(result.id).first?.title, expected, path)
            }
        }

    }

    // MARK: Parser

    /// [testExternalEntitiesParameterEntitiesAndOtherDoctypeTricksNeverReadAnything] 
    /// [testTitlesLinksDatesAndDuplicatesFromHostileFeeds] 
    /// [testAtomWithManyLinksRelativeBasesAndAHugeNumberOfEntries] 
    /// Lessons guarded: #573.
    func testDoctypeTricksHostileFeedsAndHugeAtomParse() async throws {
        try await scenario("AdversarialLiveFoldersQAE2ETests.testExternalEntitiesParameterEntitiesAndOtherDoctypeTricksNeverReadAnything (#38)") {
            let xxe = """
            <?xml version="1.0"?><!DOCTYPE r [<!ENTITY x SYSTEM "file:///etc/passwd">]>
            <rss version="2.0"><channel><title>&x;</title><item><title>&x;</title><link>https://a.test/1</link></item></channel></rss>
            """
            XCTAssertEqual(parse(xxe), .failure(.forbidden("entity declarations")))
            let parameter = """
            <?xml version="1.0"?><!DOCTYPE r [<!ENTITY % p SYSTEM "http://127.0.0.1:9/evil.dtd">%p;]>
            <rss version="2.0"><channel><item><title>t</title><link>https://a.test/1</link></item></channel></rss>
            """
            XCTAssertEqual(parse(parameter), .failure(.forbidden("entity declarations")))
            // An attribute default that would expand an entity needs a declaration too.
            let attribute = """
            <?xml version="1.0"?><!DOCTYPE r [<!ENTITY a "&#38;#38;"><!ATTLIST item q CDATA "&a;">]>
            <rss version="2.0"><channel><item><title>t</title><link>https://a.test/1</link></item></channel></rss>
            """
            XCTAssertEqual(parse(attribute), .failure(.forbidden("entity declarations")))
            // A DOCTYPE with an external subset and no declarations is harmless: ignored, never fetched (see the other class).
            let subset = """
            <?xml version="1.0"?><!DOCTYPE rss PUBLIC "-//x//y" "file:///etc/passwd">
            <rss version="2.0"><channel><item><title>t</title><link>https://a.test/1</link></item></channel></rss>
            """
            let feed = try parse(subset).get()
            XCTAssertEqual(feed.items.count, 1)
            // An entity reference without a declaration is an XML error, not a lookup.
            XCTAssertEqual(parse(rss("<item><title>&nope;</title><link>https://a.test/1</link></item>")), .failure(.malformed))
            // UTF-16 BE and LE with a declaration are caught by the parser's callback.
            for encoding in [String.Encoding.utf16BigEndian, .utf16LittleEndian] {
                let data = try XCTUnwrap(xxe.data(using: encoding))
                guard case .failure = parse(data) else { return XCTFail("UTF-16 XXE must not parse (\(encoding))") }
            }
        }

        try await scenario("AdversarialLiveFoldersQAE2ETests.testTitlesLinksDatesAndDuplicatesFromHostileFeeds") {
            _ = relaunchSession(storageID: nil)  // fresh session, like the separate test had
            let ten = String(repeating: "A", count: 10_240)
            let items = """
            <item><title><![CDATA[<img src=x onerror=alert(1)> <b>bold</b>]]></title><link>https://a.test/cdata</link></item>
            <item><title>RLO \u{202E}evil\u{202C} zero\u{200B}width\u{FEFF}</title><link>https://a.test/bidi</link></item>
            <item><title>line1\nline2\r\n\ttabbed\u{2028}sep</title><link>https://a.test/lines</link></item>
            <item><title>\(ten)</title><link>https://a.test/long</link></item>
            <item><title>no guid or link</title></item>
            <item><title>same guid A</title><link>https://a.test/g</link><guid>dup</guid><pubDate>Mon, 01 Jan 2024 00:00:00 GMT</pubDate></item>
            <item><title>same guid B</title><link>https://a.test/g2</link><guid>dup</guid><pubDate>Tue, 02 Jan 2024 00:00:00 GMT</pubDate></item>
            <item><title>year 1900</title><link>https://a.test/old</link><pubDate>Mon, 01 Jan 1900 00:00:00 GMT</pubDate></item>
            <item><title>far future</title><link>https://a.test/future</link><pubDate>Fri, 01 Jan 2999 00:00:00 GMT</pubDate></item>
            <item><title>unparseable date</title><link>https://a.test/junk</link><pubDate>last tuesday-ish</pubDate></item>
            <item><title>same link new guid</title><link>https://a.test/g</link><guid>other</guid></item>
            """
            let feed = try parse(rss(items)).get()
            let titles = Dictionary(uniqueKeysWithValues: feed.items.map { ($0.url.lastPathComponent, $0.title) })
            XCTAssertFalse(titles["cdata"]?.contains("<") ?? true, "Markup in CDATA is stripped, never interpreted")
            XCTAssertEqual(titles["bidi"], "RLO evil zerowidth")
            XCTAssertEqual(titles["lines"], "line1 line2 tabbed sep")
            XCTAssertEqual(titles["long"]?.count, LiveFeedLimits.maxTitleCharacters, "A 10 KB title is capped")
            XCTAssertEqual(feed.skipped, 1, "No link: skipped")
            XCTAssertEqual(feed.items.filter { $0.guid == "dup" }.count, 1, "Duplicate guids collapse to one row")
            XCTAssertEqual(feed.items.first { $0.guid == "dup" }?.title, "same guid B", "…the newer one")
            XCTAssertEqual(feed.items.first?.title, "far future", "A future date sorts first (clock-trusting, as feeds are)")
            XCTAssertEqual(feed.items.suffix(2).map(\.title), ["unparseable date", "same link new guid"], "Undated items go last, in feed order")
            XCTAssertLessThan(try XCTUnwrap(feed.items.first { $0.title == "year 1900" }).published ?? .distantFuture, Date(timeIntervalSince1970: 0))
            // The same link under a new guid is a second item (no link-based de-duplication).
            XCTAssertEqual(feed.items.filter { ["https://a.test/g", "https://a.test/g2"].contains($0.url.absoluteString) }.count, 2)
        }

        try await scenario("AdversarialLiveFoldersQAE2ETests.testAtomWithManyLinksRelativeBasesAndAHugeNumberOfEntries") {
            _ = relaunchSession(storageID: nil)  // fresh session, like the separate test had
            let atom = """
            <?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom" xml:base="https://other.test/base/"><title>A</title>
            <entry><title>One</title><link rel="replies" href="comments"/><link rel="enclosure" href="e.mp3"/><link rel="alternate" type="text/html" href="post/1"/>
            <id>1</id><updated>2026-02-01T00:00:00Z</updated></entry>
            <entry><title>Two</title><link href="javascript:alert(1)"/><link rel="alternate" href="https://a.test/two"/><id>2</id></entry></feed>
            """
            let feed = try parse(atom, base: "https://feeds.test/dir/atom.xml").get()
            // xml:base is not honoured: links resolve against the address the feed was served from (documented).
            XCTAssertEqual(feed.items.first { $0.title == "One" }?.url.absoluteString, "https://feeds.test/dir/post/1")
            // A link without `rel` is an alternate link: the first one decides, and a script link drops the entry.
            XCTAssertNil(feed.items.first { $0.title == "Two" })
            XCTAssertEqual(feed.skipped, 1)

            let many = (1...40_000).map { "<item><title>t\($0)</title><link>https://a.test/\($0)</link><guid>\($0)</guid></item>" }.joined()
            let started = Date()
            let big = try parse(rss(many)).get()
            XCTAssertEqual(big.items.count, LiveFeedLimits.maxItemsKept)
            XCTAssertLessThan(Date().timeIntervalSince(started), 3, "Parsing stops after 500 items, not 40,000")
        }

    }

    // MARK: Row bookkeeping

    /// [testAClosedRowThatWasTakenOutNeverMultipliesRowsOnLaterRefreshes] 
    /// [testTheOnScreenRowOfAnItemThatLeftTheFeedStaysAndTheCapNeverRemovesIt] 
    /// [testDroppingARowBackIntoItsFolderMakesItLiveAgainWithoutADuplicate] 
    /// Lessons guarded: #570.
    func testRowsTakenOutOrDroppedBackNeverMultiply() async throws {
        try await scenario("AdversarialLiveFoldersQAE2ETests.testAClosedRowThatWasTakenOutNeverMultipliesRowsOnLaterRefreshes (#570)") {
            _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let feed = serve(FixtureFeed(), at: "/feed.xml")
            feed.set(stories(4))
            let workspace = try workspace
            let browser = try browser
            let folder = try XCTUnwrap(workspace.liveFolders.create(feedURL: fixtureURL("/feed.xml").absoluteString, in: browser.currentSpace))
            let filled = await waitUntil { workspace.liveFolders.unreadCount(in: folder.id) == 4 }
            XCTAssertTrue(filled)
            let taken = try liveRows(folder.id)[1]
            // Out of the folder into Today, then closed (a Today tab is deleted by closing).
            XCTAssertTrue(workspace.drop(taken.id, on: .section(.today, index: nil), in: browser.currentSpace))
            workspace.closeItem(taken.id)
            XCTAssertNil(workspace.items[taken.id])
            for round in 1...8 {
                var items = stories(4)
                items.append(FixtureFeedItem("Extra \(round)", age: -round))
                feed.set(items)
                let before = workspace.liveFolders.completedRefreshes
                workspace.liveFolders.refresh(folder.id)
                let done = await waitForRefresh(after: before)
                XCTAssertTrue(done)
                let urls = try liveRows(folder.id).compactMap { $0.url?.absoluteString }
                XCTAssertEqual(urls.count, Set(urls).count, "Round \(round): no row appears twice: \(urls)")
            }
            XCTAssertEqual(try liveRows(folder.id).filter { $0.title == taken.title }.count, 1, "It came back once, as documented")
            let storedItems = await (try XCTUnwrap(workspace.store)).storedLiveFolders().items
            XCTAssertEqual(storedItems.count, Set(storedItems.map(\.guid)).count, "One stored record per guid")
        }

        try await scenario("AdversarialLiveFoldersQAE2ETests.testTheOnScreenRowOfAnItemThatLeftTheFeedStaysAndTheCapNeverRemovesIt") {
            _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let feed = serve(FixtureFeed(), at: "/feed.xml")
            feed.set(stories(12))
            let workspace = try workspace
            let browser = try browser
            let folder = try XCTUnwrap(workspace.liveFolders.create(feedURL: fixtureURL("/feed.xml").absoluteString, in: browser.currentSpace))
            let filled = await waitUntil { workspace.liveFolders.unreadCount(in: folder.id) == 12 }
            XCTAssertTrue(filled)
            let rows = try liveRows(folder.id)
            for row in rows.prefix(10) { browser.selectTab(id: row.id) }  // Opened: read.
            let onScreen = rows[9]
            XCTAssertEqual(browser.selectedItemID, onScreen.id)
            // The feed now holds 25 entirely new items: the opened ones are leftovers, 25 + 10 > 25.
            feed.set(stories(25, prefix: "Fresh"))
            let before = workspace.liveFolders.completedRefreshes
            workspace.liveFolders.refresh(folder.id)
            let done = await waitForRefresh(after: before)
            XCTAssertTrue(done)
            let after = try liveRows(folder.id)
            XCTAssertNotNil(workspace.items[onScreen.id], "The row on screen is never removed")
            XCTAssertEqual(after.count, 26, "25 fresh rows + the one on screen: \(after.map(\.title))")
            XCTAssertEqual(after.filter { $0.title.hasPrefix("Story") }.map(\.id), [onScreen.id])
            XCTAssertEqual(after.first?.title, "Fresh 1")
            // Once something else is on screen, the next refresh trims it.
            browser.selectTab(id: after[0].id)
            XCTAssertEqual(workspace.selectedItemIDs, [after[0].id], "Only the new row is on screen now")
            feed.set(stories(25, prefix: "Fresh"))  // A new version: a 304 would change nothing.
            let again = workspace.liveFolders.completedRefreshes
            workspace.liveFolders.refresh(folder.id)
            let second = await waitForRefresh(after: again)
            XCTAssertTrue(second)
            let finalRows = try liveRows(folder.id)
            XCTAssertEqual(finalRows.count, 25, "\(finalRows.map(\.title))")
        }

        try await scenario("AdversarialLiveFoldersQAE2ETests.testDroppingARowBackIntoItsFolderMakesItLiveAgainWithoutADuplicate") {
            _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let feed = serve(FixtureFeed(), at: "/feed.xml")
            feed.set(stories(3))
            let workspace = try workspace
            let browser = try browser
            let folder = try XCTUnwrap(workspace.liveFolders.create(feedURL: fixtureURL("/feed.xml").absoluteString, in: browser.currentSpace))
            let filled = await waitUntil { workspace.liveFolders.unreadCount(in: folder.id) == 3 }
            XCTAssertTrue(filled)
            let out = try liveRows(folder.id)[0]
            XCTAssertTrue(workspace.drop(out.id, on: .section(.pinned, index: nil), in: browser.currentSpace))
            for _ in 0..<2 {
                let before = workspace.liveFolders.completedRefreshes
                feed.set(stories(3) + [FixtureFeedItem("Noise \(Int.random(in: 0...99999))", age: -5)])
                workspace.liveFolders.refresh(folder.id)
                let done = await waitForRefresh(after: before)
                XCTAssertTrue(done)
            }
            XCTAssertEqual(workspace.items.values.filter { $0.title == out.title }.count, 1, "Taken out: not added again")
            XCTAssertTrue(workspace.drop(out.id, on: .intoFolder(folder.id, index: nil), in: browser.currentSpace))
            let before = workspace.liveFolders.completedRefreshes
            feed.set(stories(3))
            workspace.liveFolders.refresh(folder.id)
            let done = await waitForRefresh(after: before)
            XCTAssertTrue(done)
            XCTAssertEqual(workspace.items.values.filter { $0.title == out.title }.count, 1, "Dropped back: live again, still one row")
            XCTAssertTrue(workspace.liveFolders.isLiveItem(out.id))
        }

    }

    // MARK: Deleting mid-fetch, relaunching mid-fetch

    /// [testDeletingTheFolderMidFetchStopsTheRequestAndNothingComesBack] 
    /// [testDeletingTheProfileMidFetchLeavesNoModelStateAndNoRows] 
    /// [testRelaunchingMidFetchKeepsOneFolderAndTheCatchUpFillsIt] 
    /// Lessons guarded: #571, #572.
    func testDeletingOrRelaunchingMidFetchLeavesNothingBehind() async throws {
        try await scenario("AdversarialLiveFoldersQAE2ETests.testDeletingTheFolderMidFetchStopsTheRequestAndNothingComesBack (#572)") {
            _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            fixtureServer.clearRequests()  // the parts of one test share a server: count only this part's own requests
            let feed = FixtureFeed()
            feed.set(stories(3))
            fixtureServer.registerRoute("/slow.xml") { request in
                let base = feed.response(for: request)
                return .init(contentType: "application/rss+xml", body: base.body, delay: 6)
            }
            let workspace = try workspace
            let browser = try browser
            let before = workspace.liveFolders.completedRefreshes
            let folder = try XCTUnwrap(workspace.liveFolders.create(feedURL: fixtureURL("/slow.xml").absoluteString, in: browser.currentSpace))
            let asked = await waitUntil { self.fixtureServer.requestCount(matchingPath: "/slow.xml") == 1 }
            XCTAssertTrue(asked)
            let deleted = Date()
            workspace.deleteFolder(folder.id)
            let finished = await waitUntil(timeout: 3) { workspace.liveFolders.completedRefreshes > before }
            XCTAssertTrue(finished, "The cancelled fetch ends at once, not when the server answers (\(Date().timeIntervalSince(deleted)) s)")
            try await Task.sleep(for: .seconds(1))
            XCTAssertTrue(workspace.liveFolders.folders.isEmpty)
            XCTAssertTrue(workspace.items.values.filter { $0.url?.path.hasPrefix("/story/") == true }.isEmpty, "Nothing resurrected")
            let stored = await (try XCTUnwrap(workspace.store)).storedLiveFolders()
            XCTAssertTrue(stored.folders.isEmpty && stored.items.isEmpty)
        }

        try await scenario("AdversarialLiveFoldersQAE2ETests.testDeletingTheProfileMidFetchLeavesNoModelStateAndNoRows (#571)") {
            _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            fixtureServer.clearRequests()  // the parts of one test share a server: count only this part's own requests
            let feed = FixtureFeed()
            feed.set(stories(3))
            fixtureServer.registerRoute("/slow.xml") { request in
                .init(contentType: "application/rss+xml", body: feed.response(for: request).body, delay: 2)
            }
            let workspace = try workspace
            let work = try workspace.createProfile(name: "Work")
            let office = try workspace.createSpace(name: "Office", theme: .blue, profileID: work.id)
            let folder = try XCTUnwrap(workspace.liveFolders.create(feedURL: fixtureURL("/slow.xml").absoluteString, in: office))
            let asked = await waitUntil { self.fixtureServer.requestCount(matchingPath: "/slow.xml") == 1 }
            XCTAssertTrue(asked)
            try workspace.deleteProfile(work.id)
            XCTAssertNil(workspace.items[folder.id])
            try await Task.sleep(for: .seconds(2.4))  // the slow route answers after 2 s; nothing may come back from that answer
            XCTAssertNil(workspace.liveFolders.status(for: folder.id))
            XCTAssertTrue(workspace.liveFolders.folders.isEmpty, "A deleted profile's folder leaves no state in the model")
            XCTAssertTrue(workspace.items.values.filter { $0.url?.path.hasPrefix("/story/") == true }.isEmpty)
            XCTAssertTrue(workspace.liveFolders.itemRecords.isEmpty)
            workspace.liveFolders.refreshAll()
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/slow.xml"), 1, "Nothing refreshes a deleted folder")
        }

        try await scenario("AdversarialLiveFoldersQAE2ETests.testRelaunchingMidFetchKeepsOneFolderAndTheCatchUpFillsIt") {
            let storage = UUID()
            _ = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
            fixtureServer.clearRequests()  // the parts of one test share a server: count only this part's own requests
            let feed = FixtureFeed()
            feed.set(stories(3))
            fixtureServer.registerRoute("/slow.xml") { request in
                .init(contentType: "application/rss+xml", headers: ["ETag": "\"x\""], body: feed.response(for: request).body,
                      delay: fixtureDelay.withLock { $0 })
            }
            fixtureDelay.withLock { $0 = 3 }
            let workspace = try workspace
            let folder = try XCTUnwrap(workspace.liveFolders.create(feedURL: fixtureURL("/slow.xml").absoluteString, in: try browser.currentSpace))
            let asked = await waitUntil { self.fixtureServer.requestCount(matchingPath: "/slow.xml") == 1 }
            XCTAssertTrue(asked)
            try XCTUnwrap(app.store).flush()
            fixtureDelay.withLock { $0 = 0 }
            _ = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
            let reopened = try self.workspace
            XCTAssertEqual(reopened.liveFolders.folders.keys.map { $0 }, [folder.id], "One folder, not two")
            XCTAssertEqual(reopened.liveFolders.status(for: folder.id)?.summary, "Not refreshed yet")
            let caught = await waitUntil(timeout: 15) { reopened.liveFolders.unreadCount(in: folder.id) == 3 }
            XCTAssertTrue(caught, "The launch catch-up refreshes a folder that never finished")
            let urls = try liveRows(folder.id).compactMap { $0.url?.absoluteString }
            XCTAssertEqual(urls.count, Set(urls).count)
            // The first session's late answer (its server connection) can't have reached the new one.
            try await Task.sleep(for: .seconds(1))
            XCTAssertEqual(try liveRows(folder.id).count, 3)
        }

    }

    // MARK: Two windows, incognito, ids

    /// [testTwoWindowsShowTheSameFolderAndReadingInOneClearsTheDotsInBoth] 
    /// [testEveryIncognitoRouteIsRefusedAndNothingIsFetched] 
    /// [testRowsHaveUniqueIdsReadableValuesAndFitInLightAndDark] 
    /// [testTheMigrationRunsOnARebuiltSidebarTableKeepsItsForeignKeysAndIsIdempotent] 
    /// Lessons guarded: #574.
    func testTwoWindowsIncognitoRoutesIdsAndTheRebuiltSidebarMigration() async throws {
        try await scenario("AdversarialLiveFoldersQAE2ETests.testTwoWindowsShowTheSameFolderAndReadingInOneClearsTheDotsInBoth") {
            let first = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            fixtureServer.clearRequests()  // the parts of one test share a server: count only this part's own requests
            let feed = serve(FixtureFeed(), at: "/feed.xml")
            feed.set(stories(4))
            let workspace = try workspace
            let browserOne = try browser
            let secondController = try XCTUnwrap(app.openBrowserWindow())
            let second = try XCTUnwrap(secondController.window)
            let folder = try XCTUnwrap(workspace.liveFolders.create(feedURL: fixtureURL("/feed.xml").absoluteString, in: browserOne.currentSpace))
            let filled = await waitUntil { workspace.liveFolders.unreadCount(in: folder.id) == 4 }
            XCTAssertTrue(filled)
            first.layoutIfNeeded(); second.layoutIfNeeded()
            let shown = await waitUntil { self.dotIDs(in: first).count == 4 && self.dotIDs(in: second).count == 4 }
            XCTAssertTrue(shown, "Both windows show the 4 dots: \(dotIDs(in: first).count) / \(dotIDs(in: second).count)")
            let row = try liveRows(folder.id)[0]
            secondController.selectTab(id: row.id)
            let cleared = await waitUntil { self.dotIDs(in: first).count == 3 && self.dotIDs(in: second).count == 3 }
            XCTAssertTrue(cleared, "Opening a row in one window clears its dot in both")
            // Two refreshes from two windows' menus run once.
            let requests = fixtureServer.requestCount(matchingPath: "/feed.xml")
            let before = workspace.liveFolders.completedRefreshes
            browserOne.run(.refreshLiveFolders)
            secondController.run(.refreshLiveFolders)
            let done = await waitForRefresh(after: before)
            XCTAssertTrue(done)
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/feed.xml") - requests, 1)
            let ids = dotIDs(in: first)
            XCTAssertEqual(ids.count, Set(ids).count, "Every dot id is unique")
            secondController.window?.close()
        }

        try await scenario("AdversarialLiveFoldersQAE2ETests.testEveryIncognitoRouteIsRefusedAndNothingIsFetched") {
            _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
            let incognito = app.openIncognitoWindow()
            for command in [AppCommand.newLiveFolder, .makeLiveFolder, .refreshLiveFolders, .markLiveFoldersRead] {
                XCTAssertFalse(incognito.availableCommands.contains(command), "\(command) isn't offered in a private window")
            }
            let window = try XCTUnwrap(incognito.window)
            var expected = 0
            for command in [AppCommand.newLiveFolder, .makeLiveFolder, .refreshLiveFolders, .markLiveFoldersRead] {
                incognito.run(command)
                expected += 1
                XCTAssertEqual(incognito.refusedLiveFolderRequests, expected, "\(command) counts as refused")
            }
            XCTAssertNil(driver.findView(identifier: "aere.liveFolderCard", in: window))
            XCTAssertNil(incognito.workspace.liveFolders.create(feedURL: "http://127.0.0.1:1/feed", in: incognito.currentSpace))
            // The Command Bar route for "new live folder" in a private window also ends in the refusal.
            try runCommand("new live folder", in: incognito)
            XCTAssertNil(driver.findView(identifier: "aere.liveFolderCard", in: window))
            XCTAssertTrue(incognito.workspace.liveFolders.folders.isEmpty)
            XCTAssertTrue(incognito.workspace.items.values.filter { $0.kind == .folder }.isEmpty)
        }

        try await scenario("AdversarialLiveFoldersQAE2ETests.testRowsHaveUniqueIdsReadableValuesAndFitInLightAndDark (#574)") {
            for style in ["Light", "Dark"] {
                let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", style])
                let feed = serve(FixtureFeed(), at: "/feed.xml")
                var items = stories(25)
                items[0] = FixtureFeedItem(String(repeating: "A very long headline that keeps going ", count: 6), age: 5000)
                feed.set(items, title: "Long \u{2014} " + String(repeating: "Feed Name ", count: 12))
                let workspace = try workspace
                let browser = try browser
                let folder = try XCTUnwrap(workspace.liveFolders.create(feedURL: fixtureURL("/feed.xml").absoluteString, in: browser.currentSpace))
                let filled = await waitUntil { workspace.liveFolders.unreadCount(in: folder.id) == 25 }
                XCTAssertTrue(filled)
                window.layoutIfNeeded()
                let ids = dotIDs(in: window)
                XCTAssertEqual(ids.count, Set(ids).count, "Dot ids are unique (\(style))")
                var identifiers: [String] = []
                func walk(_ view: NSView) {
                    if let id = view.identifier?.rawValue, id.hasPrefix("aere.tabRow.") || id.hasPrefix("aere.folderRow.") { identifiers.append(id) }
                    view.subviews.forEach(walk)
                }
                if let root = window.contentView { walk(root) }
                XCTAssertEqual(identifiers.count, Set(identifiers).count, "Row ids are unique (\(style))")
                let folderRow = try XCTUnwrap(browser.rootView.sidebar.pinnedRows.compactMap { $0 as? FolderRowView }.first)
                let value = folderRow.accessibilityValue() as? String ?? ""
                XCTAssertTrue(value.contains("25 unread") && value.contains("Refreshed"), value)
                for dot in dotIDs(in: window).prefix(3) {
                    var view: NSView?
                    func find(_ candidate: NSView) { if candidate.identifier?.rawValue == dot { view = candidate }; candidate.subviews.forEach(find) }
                    if let root = window.contentView { find(root) }
                    XCTAssertEqual(view?.accessibilityLabel(), "Unread")
                    var rowView = view?.superview
                    while let candidate = rowView, !(candidate is TabRowView) { rowView = candidate.superview }
                    XCTAssertTrue((rowView?.accessibilityValue() as? String ?? "").contains("unread"), "VoiceOver reads the row, so the row says unread")
                    if let view, let row = view.superview {
                        XCTAssertTrue(row.bounds.insetBy(dx: -1, dy: -1).contains(view.frame), "The dot is inside its row (\(style))")
                    }
                }
                saveSnapshot(window: window, "m14-qa-live-folder-long-\(style.lowercased())")
            }
        }

        try await scenario("AdversarialLiveFoldersQAE2ETests.testTheMigrationRunsOnARebuiltSidebarTableKeepsItsForeignKeysAndIsIdempotent") {
            let storage = UUID()
            _ = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
            let file = app.launchOptions.databaseURL
            try XCTUnwrap(app.store).flush()
            teardownSession(removeStorage: false)

            // Back to the schema before Live Folders (v18; v17 = Notes), then a table rebuild the way a
            // Notes-style migration would do it (rename the old table, create the new one, copy, drop the old one).
            sqlite(file, """
                DROP TABLE live_folder_items; DROP TABLE live_folders;
                PRAGMA user_version = 17;
                """)
            let create = sqliteRows(file, "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'sidebar_items'").first?.first ?? ""
            XCTAssertFalse(create.isEmpty)
            sqlite(file, """
                PRAGMA foreign_keys = OFF;
                BEGIN;
                ALTER TABLE sidebar_items RENAME TO sidebar_items_before_notes;
                \(create);
                INSERT INTO sidebar_items SELECT * FROM sidebar_items_before_notes;
                DROP TABLE sidebar_items_before_notes;
                COMMIT;
                PRAGMA foreign_keys = ON;
                """)
            startSession(arguments: ["-AppleInterfaceStyle", "Light", "--ui-testing-storage-id=\(storage.uuidString)"])
            XCTAssertNil(app.storeIssue, "The migration runs on top of the rebuilt table")
            let feed = serve(FixtureFeed(), at: "/feed.xml")
            feed.set(stories(3))
            let workspace = try workspace
            let folder = try XCTUnwrap(workspace.liveFolders.create(feedURL: fixtureURL("/feed.xml").absoluteString, in: try browser.currentSpace))
            let filled = await waitUntil { workspace.liveFolders.unreadCount(in: folder.id) == 3 }
            XCTAssertTrue(filled)
            try XCTUnwrap(app.store).flush()
            teardownSession(removeStorage: false)

            for table in ["live_folders", "live_folder_items"] {
                let keys = sqliteRows(file, "SELECT \"table\", \"on_delete\" FROM pragma_foreign_key_list('\(table)') ORDER BY \"table\"")
                XCTAssertFalse(keys.isEmpty, table)
                XCTAssertTrue(keys.allSatisfy { ["sidebar_items", "live_folders"].contains($0[0]) && $0[1] == "CASCADE" }, "\(table): \(keys)")
            }
            XCTAssertEqual(sqliteRows(file, "SELECT count(*) FROM pragma_foreign_key_check").first?.first, "0")
            sqlite(file, "PRAGMA foreign_keys = ON; DELETE FROM sidebar_items WHERE id = '\(folder.id.uuidString)';")
            XCTAssertEqual(sqliteRows(file, "SELECT (SELECT count(*) FROM live_folders), (SELECT count(*) FROM live_folder_items)").first, ["0", "0"])

            // Idempotent: set the version back with the tables present; the app opens it twice without complaint.
            sqlite(file, "PRAGMA user_version = 17;")
            startSession(arguments: ["-AppleInterfaceStyle", "Light", "--ui-testing-storage-id=\(storage.uuidString)"])
            XCTAssertNil(app.storeIssue)
            XCTAssertTrue(try self.workspace.liveFolders.folders.isEmpty)
        }

    }

    // MARK: Migration

}

/// The delay a re-registered route reads (the fixture server's routes are `@Sendable` closures).
private nonisolated let fixtureDelay = OSAllocatedUnfairLock<TimeInterval>(initialState: 0)

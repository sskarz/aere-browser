@testable import Aere_Browser
import Foundation
import WebKit
import XCTest

/// Bug class: what a form sent, or what was typed, lies in the database with a tab's back/forward list, or taking it out breaks
/// that list. With WebKit's own answers and a real database; the packing by hand is in the iPhone package's `SavedTabStateTests`.
@MainActor
final class SavedTabStateUnitTests: AereUnitTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("saved-tabs-\(UUID().uuidString)", isDirectory: true)
    private let secret = "marmot-quagga", typed = "half a zebra"

    override func setUp() async throws {
        try await super.setUp()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let folder = folder
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
    }

    private final class Site: NSObject, WKURLSchemeHandler {
        var asked: [String] = []

        func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
            let url = task.request.url!, name = url.lastPathComponent
            asked.append("\(task.request.httpMethod ?? "") \(name)")
            let body = """
                <meta charset="utf-8"><title>\(name)</title><textarea id="note"></textarea><div style="height:4000px"></div>
                <form method="post" action="posted"><input name="user" value="sam"><input type="password" name="password"></form>
                <iframe srcdoc="<p>frame</p>"></iframe>
                """
            task.didReceive(URLResponse(url: url, mimeType: "text/html", expectedContentLength: -1, textEncodingName: "utf-8"))
            task.didReceive(Data(body.utf8))
            task.didFinish()
        }

        func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
    }

    private func makeWebView(_ site: Site) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(site, forURLScheme: "quagga")
        return WKWebView(frame: CGRect(x: 0, y: 0, width: 600, height: 400), configuration: configuration)
    }

    private func shows(_ name: String, _ web: WKWebView) async -> Bool {
        await waitUntil(timeout: 20) { web.title == name && !web.isLoading }
    }

    private func waitUntilScrolled(_ web: WKWebView) async -> Bool {
        for _ in 0..<100 {
            if let y = try? await web.evaluateJavaScript("scrollY") as? Double, abs(y - 700) < 2 { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    private func holds(_ word: String, _ data: Data) -> Bool {
        data.range(of: Data(word.utf8)) != nil || data.range(of: word.data(using: .utf16LittleEndian)!) != nil
    }

    /// A tab that was typed into, sent a form, and went on.
    private func state() async throws -> Data {
        let web = makeWebView(Site())
        web.load(URLRequest(url: URL(string: "quagga://site/first")!))
        let first = await shows("first", web)
        XCTAssertTrue(first)
        _ = try await web.evaluateJavaScript("""
            note.value = '\(typed)'; scrollTo(0, 700); history.replaceState({kept: 'giraffe'}, '');
            document.forms[0].password.value = '\(secret)'; document.forms[0].submit(); 0
            """)
        let posted = await shows("posted", web)
        XCTAssertTrue(posted)
        web.load(URLRequest(url: URL(string: "quagga://site/last")!))
        let last = await shows("last", web)
        XCTAssertTrue(last)
        return try XCTUnwrap(web.interactionState as? Data)
    }

    func testWebKitsListComesBackWithoutTheFormAndWhatWasTyped() async throws {
        let state = try await state()
        XCTAssertTrue(holds(secret, state), "WebKit no longer keeps the form: is SavedTabState still needed?")

        let phone = try XCTUnwrap(SavedTabState.forDisk(state, keepsTyped: true))
        XCTAssertFalse(holds(secret, phone))
        // (WebKit gives what was typed only for a page that its back/forward cache doesn't hold.)
        XCTAssertEqual(holds(typed, phone), holds(typed, state))
        let kept = try XCTUnwrap(SavedTabState.forDisk(state), "WebKit's format has changed")
        XCTAssertFalse(holds(secret, kept))
        XCTAssertFalse(holds(typed, kept))
        XCTAssertTrue(holds("giraffe", kept), "history.state stays: the pages were read, not dropped")
        XCTAssertEqual(SavedTabState.forDisk(kept), kept)

        // WebKit takes it: the same list, the page that a form made is asked for with a GET.
        for saved in [kept, phone] {
            let site = Site(), web = makeWebView(site)
            web.interactionState = saved
            let last = await shows("last", web)
            XCTAssertTrue(last)
            XCTAssertEqual(web.backForwardList.backList.map(\.url.lastPathComponent), ["first", "posted"])
            web.goBack()
            let posted = await shows("posted", web)
            XCTAssertTrue(posted)
            web.goBack()
            let first = await shows("first", web)
            XCTAssertTrue(first)
            XCTAssertEqual(site.asked, ["GET last", "GET posted", "GET first"])
            let isBack = await waitUntilScrolled(web)
            XCTAssertTrue(isBack, "where the page was read stays")
        }
    }

    func testTheDatabaseNeverHoldsItAndLosesWhatItHeld() async throws {
        let state = try await state(), file = folder.appendingPathComponent("aere.sqlite")
        let (store, snapshot) = try await AereStore.open(at: file)
        let profile = try XCTUnwrap(snapshot.profiles.first?.id), id = UUID()
        func onDisk() throws -> Data {
            try ["", "-wal"].reduce(into: Data()) { all, end in
                let part = URL(fileURLWithPath: file.path + end)
                if FileManager.default.fileExists(atPath: part.path) { all += try Data(contentsOf: part) }
            }
        }
        store.archive(ArchivedTabRecord(id: id, profileID: profile, spaceID: nil, url: "quagga://site/last", title: "last", interactionState: state,
                                        archivedAt: Date(), lastActiveAt: Date()))
        let isNew = await store.cleanSavedTabs(build: "1")
        XCTAssertEqual(isNew, false)
        XCTAssertFalse(holds(secret, try onDisk()))
        XCTAssertTrue(holds("giraffe", try onDisk()))

        // As a version before this left it, and the start after an update.
        let old = try SQLiteConnection(url: file)
        try old.run("UPDATE archived_tabs SET interaction_state = ? WHERE id = ?", [.optionalBlob(state), .uuid(id)])
        old.close()
        XCTAssertTrue(holds(secret, try onDisk()))
        let found = await store.cleanSavedTabs(build: "2")
        XCTAssertEqual(found, true)
        XCTAssertFalse(holds(secret, try onDisk()))
        XCTAssertFalse(holds(typed, try onDisk()))
        XCTAssertTrue(holds("giraffe", try onDisk()))
        let again = await store.cleanSavedTabs(build: "2")
        XCTAssertEqual(again, false)
        store.close()
    }
}

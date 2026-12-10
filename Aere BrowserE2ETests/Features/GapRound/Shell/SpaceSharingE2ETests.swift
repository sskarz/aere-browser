@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// Space sharing without a server (2026-12-10). User story: I right-click my "Reading" Space's dot, Share Space…,
/// Save as Web Page; I send the file. My friend (another Aere) opens it in a tab and is offered "Add as Space", or uses
/// + ▸ Open Shared Space…; they see a preview, press Add and get the same Space. Markdown and Copy Links give the same
/// list as text. A file from a stranger is only ever read as data: huge, damaged, script-laden or hostile files are
/// refused or cleaned, and nothing is added without the preview.
@MainActor
final class SpaceSharingE2ETests: AereE2ETestCase {
    private var scratch: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("aere-share-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        SpaceSharing.resetForTests()
        try? FileManager.default.removeItem(at: scratch)
        try super.tearDownWithError()
    }

    // MARK: Helpers

    private func url(_ text: String) -> URL { URL(string: text)! }

    /// A Space with pinned tabs, nested folders, Today tabs and a Today folder, an icon and a colour, plus things that
    /// are never shared (a note, a favorite, a tab with credentials in its address gets them stripped).
    private func makeReadingSpace(in workspace: Workspace) throws -> Space {
        let space = try workspace.createSpace(name: "Reading", theme: .green)
        workspace.updateSpaceIcon(space.id, icon: "📚")
        workspace.importPinned([
            ImportedBookmark(title: "Swift Docs", url: url("https://docs.example.org/swift?q=a&b=2"), children: []),
            .folder("Recipes", [
                ImportedBookmark(title: "Pasta (easy) [v2] *fast*", url: url("https://food.example.net/pasta_(1)"), children: []),
                .folder("Soups", [ImportedBookmark(title: "Miso", url: url("https://food.example.net/miso"), children: [])]),
            ]),
            ImportedBookmark(title: "A&B <tags> \"quotes\" 'x'", url: url("https://a.example.com/x?y=%3C1%3E"), children: []),
            ImportedBookmark(title: "Secure", url: url("https://user:hunter2@secure.example.com/area"), children: []),
        ], into: space)
        let first = workspace.openTab(url: url("https://news.example.com/one"), in: space, load: false)
        first.tab?.state.title = "Today One"
        let second = workspace.openTab(url: url("https://news.example.com/two"), in: space, load: false)
        second.tab?.state.title = "Today Two"
        let folder = workspace.newTodayFolder(in: space, containing: second.id, name: "Later")
        XCTAssertEqual(folder.title, "Later")
        _ = workspace.newNote(in: space)
        workspace.setSelectedItem(first.id, in: space)
        return space
    }

    private func okButton(_ id: String, in window: NSWindow) -> Bool { driver.pressElement(identifier: id, in: window) }

    /// Shares `space` through the dot's context menu and the card's button; returns the file written.
    private func share(_ space: Space, button: String, as ext: String, in browser: BrowserWindowController,
                       window: NSWindow) async throws -> URL {
        let target = scratch.appendingPathComponent("\(UUID().uuidString).\(ext)")
        var asked: (String, String)?
        SpaceSharing.savePanelResponder = { name, fileExtension in
            asked = (name, fileExtension)
            return target
        }
        try chooseMenuItem("aere.menu.shareSpace", for: .space(space.id), in: browser)
        XCTAssertNotNil(driver.findView(identifier: "aere.shareSpaceCard", in: window))
        XCTAssertTrue(okButton(button, in: window))
        let saved = await waitUntil(timeout: 5) { SpaceSharing.savedFiles.contains(target) }
        XCTAssertTrue(saved, "file written")
        XCTAssertEqual(asked?.1, ext)
        XCTAssertEqual(asked?.0, "Reading")
        XCTAssertNil(driver.findView(identifier: "aere.shareSpaceCard", in: window), "card closes after saving")
        return target
    }

    private func reset(_ browser: BrowserWindowController) { browser.rootView.pageNotice.show("", kind: .saved) }

    private func waitForNotice(_ text: String, in browser: BrowserWindowController) async -> Bool {
        await waitUntil(timeout: 5) { browser.rootView.pageNotice.message?.contains(text) == true }
    }

    private func writeShared(_ json: String, name: String = "shared.html", padding: Int = 0) throws -> URL {
        let file = scratch.appendingPathComponent(name)
        let filler = padding > 0 ? "<!--" + String(repeating: "x", count: padding) + "-->" : ""
        let html = "<!DOCTYPE html><html><body>\(filler)<script type=\"application/json\" id=\"aere-shared-space\">\(json)</script></body></html>"
        try Data(html.utf8).write(to: file)
        return file
    }

    private func payload(name: String = "Stranger", pinned: String = "[]", today: String = "[]", version: Int = 1) -> String {
        "{\"format\":\"aere-space\",\"version\":\(version),\"kind\":\"space\",\"name\":\"\(name)\",\"pinned\":\(pinned),\"today\":\(today)}"
    }

    /// Opens the Open Shared Space panel hook through the + card, like a person.
    private func openThroughPlusMenu(file: URL, window: NSWindow) {
        SpaceSharing.openPanelResponder = { file }
        XCTAssertTrue(driver.pressElement(identifier: "aere.newSpaceButton", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.menu.openSharedSpace", in: window))
    }

    // MARK: Scenarios

    /// Export all three ways, then import the web page and get the same Space back.
    func testShareSpaceThreeWaysAndAddItBackWithAPreview() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let space = try makeReadingSpace(in: workspace)
        browser.switchToSpace(space.id)
        let original = workspace.sharedSpaceDocument(for: space)
        XCTAssertEqual(original.tabCount, 7, "5 pinned + 2 Today")
        XCTAssertEqual(original.pinnedTabCount, 5)
        XCTAssertEqual(original.todayTabCount, 2)
        XCTAssertEqual(original.folderCount, 3, "Recipes, Soups and the Today folder; the note is not shared")
        XCTAssertEqual(original.icon, "📚")
        XCTAssertFalse(original.allURLs.contains { $0.absoluteString.contains("hunter2") }, "credentials stripped")
        XCTAssertEqual(original.allURLs.last?.absoluteString, "https://news.example.com/one", "newest Today tab first")

        // (a) Web page.
        let htmlFile = try await share(space, button: "aere.shareSpace.saveHTML", as: "html", in: browser, window: window)
        let html = try String(contentsOf: htmlFile, encoding: .utf8)
        XCTAssertTrue(html.hasPrefix("<!DOCTYPE html>"))
        XCTAssertEqual(html.components(separatedBy: "<script").count - 1, 1, "the payload is the only script element")
        XCTAssertFalse(html.contains("src=") || html.contains("<link") || html.contains("onclick") || html.contains("hunter2"))
        XCTAssertTrue(html.contains("default-src 'none'"), "the page forbids every load")
        XCTAssertTrue(html.contains("<a href=\"https://docs.example.org/swift?q=a&amp;b=2\">Swift Docs</a>"), "real links, escaped")
        XCTAssertTrue(html.contains("A&amp;B &lt;tags&gt; &quot;quotes&quot; &#39;x&#39;"))
        XCTAssertTrue(html.contains("📚 Reading"))
        let payloadText = try XCTUnwrap(SharedSpaceCodec.extractPayload(from: Data(html.utf8)))
        XCTAssertFalse(payloadText.contains("<") || payloadText.contains(">") || payloadText.contains("&"), "payload safe inside a script element")
        XCTAssertEqual(try SharedSpaceCodec.read(file: htmlFile), original, "file decodes to exactly what was exported")

        // (b) Markdown.
        let mdFile = try await share(space, button: "aere.shareSpace.saveMarkdown", as: "md", in: browser, window: window)
        let markdown = try String(contentsOf: mdFile, encoding: .utf8)
        let expected = """
            # Reading

            ## Pinned

            - [Swift Docs](https://docs.example.org/swift?q=a&b=2)
            - Recipes
              - [Pasta \\(easy\\) \\[v2\\] \\*fast\\*](https://food.example.net/pasta_%281%29)
              - Soups
                - [Miso](https://food.example.net/miso)
            - [A&B \\<tags\\> "quotes" 'x'](https://a.example.com/x?y=%3C1%3E)
            - [Secure](https://secure.example.com/area)

            ## Today

            - Later
              - [Today Two](https://news.example.com/two)
            - [Today One](https://news.example.com/one)

            """
        XCTAssertEqual(markdown, expected)

        // (c) Copy links: one address per line, on the (test) pasteboard.
        try chooseMenuItem("aere.menu.shareSpace", for: .space(space.id), in: browser)
        XCTAssertTrue(okButton("aere.shareSpace.copyLinks", in: window))
        let links = try XCTUnwrap(SpaceSharing.copiedLinks.last)
        XCTAssertEqual(links.split(separator: "\n").map(String.init), original.allURLs.map(\.absoluteString))
        XCTAssertEqual(SpaceSharing.pasteboard.string(forType: .string), links)
        XCTAssertNotEqual(SpaceSharing.pasteboard, NSPasteboard.general)
        XCTAssertEqual(browser.rootView.pageNotice.message, "Copied 7 links")

        // Import: + ▸ Open Shared Space…, a preview, Cancel adds nothing, Add makes the Space.
        let spaceCount = workspace.spaces.count
        openThroughPlusMenu(file: htmlFile, window: window)
        let previewShown = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.sharedSpacePreview", in: window) != nil }
        XCTAssertTrue(previewShown, "preview before anything is added")
        XCTAssertEqual(workspace.spaces.count, spaceCount)
        let counts = try XCTUnwrap(driver.findView(identifier: "aere.sharedSpacePreview.counts", in: window)?.accessibilityValue() as? String)
        XCTAssertTrue(counts.contains("Reading") && counts.contains("7 links") && counts.contains("5 pinned, 2 in Today"), counts)
        XCTAssertEqual(driver.findView(identifier: "aere.sharedSpacePreview.row.0", in: window)?.accessibilityValue() as? String, "Swift Docs")
        XCTAssertNil(driver.findView(identifier: "aere.sharedSpacePreview.skipped", in: window).flatMap { $0.isHidden ? nil : $0 })
        saveSnapshot(of: try XCTUnwrap(driver.findView(identifier: "aere.sharedSpacePreview", in: window)), "shell-shared-space-preview")
        XCTAssertTrue(okButton("aere.sharedSpacePreview.cancel", in: window))
        XCTAssertEqual(workspace.spaces.count, spaceCount, "Cancel adds nothing")

        openThroughPlusMenu(file: htmlFile, window: window)
        _ = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.sharedSpacePreview.add", in: window) != nil }
        XCTAssertTrue(okButton("aere.sharedSpacePreview.add", in: window))
        let added = try XCTUnwrap(workspace.space(named: "Reading 2"), "a new Space with a unique name")
        XCTAssertEqual(browser.currentSpaceID, added.id, "the window switches to it")
        XCTAssertEqual(added.icon, "📚")
        XCTAssertEqual(added.theme, .green)
        var copy = workspace.sharedSpaceDocument(for: added)
        XCTAssertEqual(copy.name, "Reading 2")
        copy.name = "Reading"
        XCTAssertEqual(copy, original, "round trip equals the original: names, order, nesting, addresses")
        XCTAssertEqual(browser.rootView.pageNotice.message, "Added Space “Reading 2”")
        // Not shared: the note stays in the original only.
        XCTAssertTrue(workspace.items.values.contains { $0.spaceID == space.id && $0.kind == .note })
        XCTAssertFalse(workspace.items.values.contains { $0.spaceID == added.id && $0.kind == .note })
    }

    /// The exported page opened in an Aere tab renders its links and offers "Add as Space".
    func testExportedPageOpenedInATabListsLinksAndOffersToAddIt() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let space = try makeReadingSpace(in: workspace)
        browser.switchToSpace(space.id)
        let file = try await share(space, button: "aere.shareSpace.saveHTML", as: "html", in: browser, window: window)

        let tab = try browser.openTab(url: file)
        let loaded = await waitForLoad(of: tab, timeout: 10)
        XCTAssertTrue(loaded, "the shared page loads from disk")
        let web = try webView(of: tab)
        let linkCount = try await evaluateJavaScript("document.querySelectorAll('main a').length", in: web) as? Int
        XCTAssertEqual(linkCount, 7)
        let heading = try await evaluateJavaScript("document.querySelector('h1').textContent", in: web) as? String
        XCTAssertEqual(heading, "📚 Reading")
        let nested = try await evaluateJavaScript("document.querySelector('li.folder li.folder a').textContent", in: web) as? String
        XCTAssertEqual(nested, "Miso")
        let scripts = try await evaluateJavaScript("document.querySelectorAll('script:not([type=\"application/json\"])').length", in: web) as? Int
        XCTAssertEqual(scripts, 0)

        let offered = await waitUntil(timeout: 5) {
            (self.driver.findView(identifier: "aere.sharedSpaceOffer", in: window)).map { !$0.isHidden } ?? false
        }
        XCTAssertTrue(offered, "offer over a shared page")
        XCTAssertEqual(driver.findView(identifier: "aere.sharedSpaceOffer", in: window)?.accessibilityValue() as? String,
                       "This page is a shared Space (7 links).")
        saveSnapshot(window: window, "shell-shared-space-offer")
        let spaceCount = workspace.spaces.count
        XCTAssertTrue(okButton("aere.sharedSpaceOffer.add", in: window))
        let previewShown = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.sharedSpacePreview.add", in: window) != nil }
        XCTAssertTrue(previewShown, "the offer opens the preview, it adds nothing by itself")
        XCTAssertEqual(workspace.spaces.count, spaceCount)
        XCTAssertTrue(okButton("aere.sharedSpacePreview.add", in: window))
        XCTAssertEqual(workspace.spaces.count, spaceCount + 1)

        // A page that is not a shared Space gets no offer; dismissing hides it.
        let plain = scratch.appendingPathComponent("plain.html")
        try Data("<html><body><p>hi</p></body></html>".utf8).write(to: plain)
        let other = try browser.openTab(url: plain)
        _ = await waitForLoad(of: other, timeout: 10)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(driver.findView(identifier: "aere.sharedSpaceOffer", in: window)?.isHidden ?? true, "no offer on an ordinary page")
        // Back on the shared page the offer returns; Not Now hides it.
        browser.switchToSpace(space.id)
        browser.selectTab(id: tab.id)
        let again = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.sharedSpaceOffer", in: window)?.isHidden == false }
        XCTAssertTrue(again, "offer on return; selected \(String(describing: browser.selectedTab?.state.url))")
        XCTAssertTrue(okButton("aere.sharedSpaceOffer.dismiss", in: window))
        XCTAssertEqual(driver.findView(identifier: "aere.sharedSpaceOffer", in: window)?.isHidden, true)
    }

    /// Strangers' files: refused with a message, or cleaned, never executed, never added without the preview.
    func testHostileFilesAreRefusedOrCleanedAndNeverRun() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let before = workspace.spaces.count

        func refuses(_ file: URL, _ expected: SharedSpaceError, label: String) async {
            reset(browser)
            XCTAssertTrue(browser.openSharedSpace(file: file))
            let shown = await waitForNotice(expected.message, in: browser)
            XCTAssertTrue(shown, "\(label): \(expected.message) / got \(browser.rootView.pageNotice.message ?? "nil")")
            XCTAssertNil(driver.findView(identifier: "aere.sharedSpacePreview", in: window), "\(label): no preview")
            XCTAssertEqual(workspace.spaces.count, before, "\(label): nothing added")
        }

        try await refuses(writeShared(payload(), name: "big.html", padding: 3 * 1024 * 1024), .tooLarge, label: "3 MB file")
        try await refuses(writeShared("{not json"), .badPayload, label: "bad JSON")
        try await refuses(writeShared("{\"format\":\"other\",\"version\":1,\"name\":\"x\"}"), .wrongFormat, label: "wrong format")
        try await refuses(writeShared(payload(version: 2)), .unsupportedVersion, label: "newer version")
        try await refuses(writeShared("[1,2,3]"), .badPayload, label: "array instead of object")
        let tenThousand = "[" + (0..<10_000).map { "{\"title\":\"t\($0)\",\"url\":\"https://e.example.com/\($0)\"}" }.joined(separator: ",") + "]"
        try await refuses(writeShared(payload(pinned: tenThousand)), .tooManyTabs, label: "10,000 tabs")
        let deep = "[{\"title\":\"a\",\"children\":[{\"title\":\"b\",\"children\":[{\"title\":\"c\",\"children\":[]}]}]}]"
        try await refuses(writeShared(payload(pinned: deep)), .tooDeep, label: "three folder levels")
        let plain = scratch.appendingPathComponent("plain.html")
        try Data("<html><script>alert(1)</script></html>".utf8).write(to: plain)
        await refuses(plain, .noPayload, label: "ordinary page")
        let lookalike = scratch.appendingPathComponent("lookalike.html")
        try Data("<script id=\"aere-shared-space\" type=\"application/json\">\(payload())</script>".utf8).write(to: lookalike)
        await refuses(lookalike, .noPayload, label: "different attribute order is not the exact tag")
        await refuses(scratch, .unreadable, label: "a folder")
        await refuses(scratch.appendingPathComponent("missing.html"), .unreadable, label: "missing file")
        // Exactly 500 tabs is the limit and fine; the 501st is not.
        let atLimit = "[" + (0..<500).map { "{\"title\":\"t\($0)\",\"url\":\"https://e.example.com/\($0)\"}" }.joined(separator: ",") + "]"
        XCTAssertEqual(try SharedSpaceCodec.read(file: writeShared(payload(pinned: atLimit), name: "limit.html")).tabCount, 500)

        // Cleaned, not refused: scripts in titles stay text, unsafe addresses dropped and counted, bidi / control
        // characters removed, credentials stripped, long titles cut.
        let longTitle = String(repeating: "L", count: 1000)
        let pinned = """
            [{"title":"\\u003c/script\\u003e\\u003cscript\\u003ealert(1)\\u003c/script\\u003e","url":"https://ok.example.com/a"},
             {"title":"js","url":"javascript:alert(1)"},{"title":"data","url":"data:text/html,<b>x</b>"},
             {"title":"file","url":"file:///etc/passwd"},{"title":"blob","url":"blob:https://x/1"},{"title":"no url"},
             {"title":"cred","url":"https://bob:secret@cred.example.com/p"},
             {"title":"\\u202Ereversed\\u0007bell\\u200Bzero","url":"HTTP://UPPER.example.com/x"},
             {"title":"\(longTitle)","url":"https://long.example.com/"},
             {"title":"space","url":"https://spa ce.example.com/"}, 42, "text", null]
            """
        let sanitised = try writeShared(payload(name: "\\u202Eevil\\u0000 name", pinned: pinned), name: "dirty.html")
        reset(browser)
        XCTAssertTrue(browser.openSharedSpace(file: sanitised))
        let preview = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.sharedSpacePreview.add", in: window) != nil }
        XCTAssertTrue(preview, "notice: \(browser.rootView.pageNotice.message ?? "nil")")
        let skipped = try XCTUnwrap(driver.findView(identifier: "aere.sharedSpacePreview.skipped", in: window) as? NSTextField)
        XCTAssertFalse(skipped.isHidden)
        XCTAssertEqual(skipped.stringValue, "9 links skipped (not web addresses)", "js, data, file, blob, no url, space, 42, text, null")
        XCTAssertEqual(workspace.spaces.count, before)
        XCTAssertTrue(okButton("aere.sharedSpacePreview.add", in: window))
        let space = try XCTUnwrap(workspace.space(named: "evil name"))
        let doc = workspace.sharedSpaceDocument(for: space)
        XCTAssertEqual(doc.allURLs.map(\.absoluteString), ["https://ok.example.com/a", "https://cred.example.com/p",
                                                            "http://UPPER.example.com/x", "https://long.example.com/"])
        let titles = doc.pinned.map(\.title)
        XCTAssertEqual(titles[0], "</script><script>alert(1)</script>", "a title is only ever text")
        XCTAssertEqual(titles[2], "reversedbellzero")
        XCTAssertEqual(titles[3].count, 300)
        XCTAssertFalse(doc.allURLs.contains { $0.absoluteString.contains("secret") })
        // And exporting it again keeps that text inert.
        let html = SharedSpaceExport.html(doc)
        XCTAssertFalse(html.contains("</script><script>alert"))
        XCTAssertEqual(html.components(separatedBy: "<script").count - 1, 1)
        XCTAssertEqual(try SharedSpaceCodec.decode(payload: SharedSpaceCodec.extractPayload(from: Data(html.utf8))!).pinned.first?.title,
                       "</script><script>alert(1)</script>")
    }

    /// A pinned folder and a Split View are shared and added the same way; a file dropped on the sidebar opens the
    /// same preview; private windows share and add nothing.
    func testFolderSplitDropAndPrivateWindows() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let space = workspace.defaultSpace
        workspace.importPinned([.folder("Trips", [
            ImportedBookmark(title: "Flights", url: url("https://fly.example.com/"), children: []),
            .folder("Paris", [ImportedBookmark(title: "Louvre", url: url("https://louvre.example.fr/"), children: [])]),
        ])], into: space)
        let folder = try XCTUnwrap(workspace.items.values.first { $0.kind == .folder && $0.title == "Trips" })
        XCTAssertTrue(menuIdentifiers(for: .item(folder.id), in: browser).contains("aere.menu.shareFolder"))

        // Folder → Markdown, then → web page → added as a pinned folder (a unique name) in the current Space.
        let folderFile = scratch.appendingPathComponent("trips.html")
        SpaceSharing.savePanelResponder = { _, _ in folderFile }
        try chooseMenuItem("aere.menu.shareFolder", for: .item(folder.id), in: browser)
        XCTAssertTrue(okButton("aere.shareSpace.saveHTML", in: window))
        _ = await waitUntil(timeout: 5) { SpaceSharing.savedFiles.contains(folderFile) }
        let folderDoc = try SharedSpaceCodec.read(file: folderFile)
        XCTAssertEqual(folderDoc.kind, .folder)
        XCTAssertEqual(folderDoc.name, "Trips")
        XCTAssertEqual(folderDoc.tabCount, 2)
        openThroughPlusMenu(file: folderFile, window: window)
        _ = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.sharedSpacePreview.add", in: window) != nil }
        XCTAssertEqual(driver.findView(identifier: "aere.sharedSpacePreview", in: window)?.accessibilityLabel(), "Add Shared Folder")
        XCTAssertTrue(okButton("aere.sharedSpacePreview.add", in: window))
        let trips2 = try XCTUnwrap(workspace.items.values.first { $0.kind == .folder && $0.title == "Trips 2" })
        XCTAssertEqual(workspace.sharedFolderDocument(folderID: trips2.id)?.pinned, folderDoc.pinned)
        XCTAssertEqual(trips2.spaceID, space.id)

        // Split View: two tabs → Share Split View… → added as two Today tabs in a Split View with the same layout.
        let a = workspace.openTab(url: url("https://left.example.com/"), in: space, load: false)
        let b = workspace.openTab(url: url("https://right.example.com/"), in: space, load: false)
        let group = try workspace.addToSplit(b.id, joining: a.id, in: space, layout: .vertical)
        XCTAssertTrue(menuIdentifiers(for: .item(a.id), in: browser).contains("aere.menu.shareSplit"))
        let splitFile = scratch.appendingPathComponent("split.html")
        SpaceSharing.savePanelResponder = { _, _ in splitFile }
        try chooseMenuItem("aere.menu.shareSplit", for: .item(a.id), in: browser)
        XCTAssertTrue(okButton("aere.shareSpace.saveHTML", in: window))
        _ = await waitUntil(timeout: 5) { SpaceSharing.savedFiles.contains(splitFile) }
        let splitDoc = try SharedSpaceCodec.read(file: splitFile)
        XCTAssertEqual(splitDoc.kind, .split)
        XCTAssertEqual(splitDoc.splitLayout, "vertical")
        let groupsBefore = workspace.splitGroups.count
        // Drop the file on the sidebar (what Finder's drag ends in).
        let board = NSPasteboard(name: NSPasteboard.Name("aere.test.share.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.writeObjects([splitFile as NSURL])
        XCTAssertEqual(SidebarView.sharedSpaceFile(in: board), splitFile)
        let two = NSPasteboard(name: NSPasteboard.Name("aere.test.share.\(UUID().uuidString)"))
        defer { two.releaseGlobally() }
        two.clearContents()
        two.writeObjects([splitFile as NSURL, folderFile as NSURL])
        XCTAssertNil(SidebarView.sharedSpaceFile(in: two), "one file only")
        let text = NSPasteboard(name: NSPasteboard.Name("aere.test.share.\(UUID().uuidString)"))
        defer { text.releaseGlobally() }
        text.clearContents()
        text.writeObjects([scratch.appendingPathComponent("notes.txt") as NSURL])
        XCTAssertNil(SidebarView.sharedSpaceFile(in: text), "only .html / .htm")
        XCTAssertEqual(browser.rootView.sidebar.onDropSharedSpaceFile?(splitFile), true)
        _ = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.sharedSpacePreview.add", in: window) != nil }
        XCTAssertEqual(driver.findView(identifier: "aere.sharedSpacePreview", in: window)?.accessibilityLabel(), "Add Shared Split View")
        XCTAssertTrue(okButton("aere.sharedSpacePreview.add", in: window))
        XCTAssertEqual(workspace.splitGroups.count, groupsBefore + 1)
        let newest = try XCTUnwrap(workspace.splitGroups.last)
        XCTAssertNotEqual(newest.id, group.id)
        XCTAssertEqual(newest.layout, .vertical)
        XCTAssertEqual(newest.itemIDs.compactMap { workspace.items[$0]?.url?.host() }, ["left.example.com", "right.example.com"])
        XCTAssertTrue(newest.itemIDs.allSatisfy { workspace.items[$0]?.section == .today })

        // Private windows: no share items, nothing offered, nothing added.
        let incognito = AereAppController.shared.openIncognitoWindow()
        let incognitoWindow = try XCTUnwrap(incognito.window)
        XCTAssertNil(incognito.menu(for: .space(incognito.workspace.spaces[0].id)))
        XCTAssertFalse(incognito.availableCommands.contains(.shareSpace) || incognito.availableCommands.contains(.openSharedSpace))
        XCTAssertTrue(browser.availableCommands.contains(.shareSpace) && browser.availableCommands.contains(.openSharedSpace))
        incognito.showShareSpace(spaceID: incognito.workspace.spaces[0].id)
        XCTAssertNil(driver.findView(identifier: "aere.shareSpaceCard", in: incognitoWindow))
        XCTAssertEqual(incognito.rootView.pageNotice.message, "Sharing isn't available in a private window.")
        XCTAssertFalse(incognito.openSharedSpace(file: splitFile))
        XCTAssertEqual(incognito.rootView.pageNotice.message, "Shared Spaces can't be added in a private window.")
        XCTAssertEqual(incognito.workspace.spaces.count, 1)
        XCTAssertNil(incognito.workspace.importSharedSpace(splitDoc, profileID: incognito.workspace.profiles[0].id))
        incognito.window?.close()
        _ = window
    }
}

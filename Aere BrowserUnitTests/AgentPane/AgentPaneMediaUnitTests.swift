//
//  AgentPaneMediaUnitTests.swift
//  Aere BrowserUnitTests
//
//  (Media in chats, 2026-12-25) Pictures, videos and sounds in chats: how they are found in an answer, which of them may load
//  by themselves, and what agents hand over (docs/features/chat-media.md).
//

import AppKit
import os
import XCTest
@testable import AereAgentKit
@testable import Aere_Browser

@MainActor
final class AgentPaneMediaUnitTests: AereUnitTestCase {
    /// A picture of 2 by 1 pixels.
    private let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAC0lEQVR42mNgQAcAABIAAeRVjecAAAAASUVORK5CYII=")!
    private var folder: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("chat-media-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func makeChat(in place: URL? = nil) -> AgentPaneChat {
        let choice = AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil, models: [])
        let chat = AgentPaneChat(choice: choice, workplace: .sameFolder(place ?? folder))
        let kept = AgentPaneMediaDesk.folder(of: chat.projectKey)
        addTeardownBlock { MainActor.assumeIsolated { chat.close(); try? FileManager.default.removeItem(at: kept) } }
        return chat
    }

    private func pieces(_ markdown: String) -> [AgentPaneMediaText.Piece] { AgentPaneMediaText.pieces(AgentPaneMarkdownParser.parse(markdown)) }

    private func item(_ target: String, _ words: String = "", link: String? = nil) -> AgentPaneMediaItem { AgentPaneMediaItem(target: target, words: words, link: link) }

    // MARK: In the text

    func testAPictureStandsUnderTheTextItWasWrittenIn() {
        XCTAssertEqual(pieces("Here it is:\n\n![The keyboard](https://a.example/k.png \"MX\")\n\nNice."),
                       [.block(.paragraph("Here it is:")), .media([item("https://a.example/k.png", "The keyboard")]), .block(.paragraph("Nice."))])
        XCTAssertEqual(pieces("See ![a](/tmp/a (1).png) and ![b](<~/My Pictures/b.jpg>) here"),
                       [.block(.paragraph("See and here")), .media([item("/tmp/a (1).png", "a"), item("~/My Pictures/b.jpg", "b")])])
        XCTAssertEqual(pieces("[![Watch](https://i.ytimg.com/vi/x/0.jpg)](https://youtu.be/x)"),
                       [.media([item("https://i.ytimg.com/vi/x/0.jpg", "Watch", link: "https://youtu.be/x")])])
    }

    func testAListIsCutWhereItsPictureStandsAndATableKeepsTheWords() {
        let list = pieces("- one ![1](a.png)\n- two\n- ![3](c.png)")
        XCTAssertEqual(list.count, 4)
        XCTAssertEqual(list[1], .media([item("a.png", "1")]))
        XCTAssertEqual(list[3], .media([item("c.png", "3")]))
        let table = pieces("| Name | Look |\n|---|---|\n| K | ![photo](k.png) |")
        guard case .block(.table(_, let rows, _)) = table.first else { return XCTFail("\(table)") }
        XCTAssertEqual(rows, [["K", "photo"]])
        XCTAssertEqual(table.last, .media([item("k.png", "photo")]))
    }

    func testCodeEscapesAndHalfWrittenOnesStayText() {
        for text in ["`![a](b.png)`", "\\![a](b.png)", "![a]", "![a](", "wow![", "![a] (b.png)"] {
            XCTAssertFalse(pieces(text).contains { if case .media = $0 { true } else { false } }, text)
        }
        XCTAssertEqual(pieces("```\n![a](b.png)\n```"), [.block(.code(language: "", text: "![a](b.png)"))])
    }

    func testALongLineOfOpenersIsReadQuickly() {
        let start = Date()
        _ = pieces(String(repeating: "![", count: 60_000))
        _ = pieces(String(repeating: "![a](", count: 30_000))
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }

    func testAPictureWaitsWhileItsAddressIsStillComing() {
        for text in ["Look: ![The k", "Look: ![The keyboard]", "Look: ![The keyboard](https://a.exam", "Look: [![The keyboard](https://a.example/k.png)", "Look: [![x](https://a.example/k.png)](https://b"] {
            XCTAssertEqual(AgentPaneStreamingMarkdown.settled(text).trimmingCharacters(in: .whitespaces), "Look:", text)
        }
        for text in ["Look: ![k](https://a.example/k.png)", "Look: [![x](https://a.example/k.png)](https://b.example)", "Look: [the docs](https://a.example)"] {
            XCTAssertEqual(AgentPaneStreamingMarkdown.settled(text), text)
        }
    }

    // MARK: What agents hand over

    func testContentBlocksOfEveryKindAreRead() {
        let data = png.base64EncodedString()
        XCTAssertEqual(AgentChatMedia.block(["type": "image", "data": data, "mimeType": "image/jpeg"]), AgentChatMedia(source: .data(png), type: .png), "the bytes count, not the label")
        XCTAssertEqual(AgentChatMedia.block(["type": "resource_link", "uri": "file:///tmp/a%20b.mp4", "name": "Clip"]), AgentChatMedia(source: .file("/tmp/a b.mp4"), type: .mp4, name: "Clip"))
        XCTAssertEqual(AgentChatMedia.block(["type": "resource", "resource": ["uri": "x:/a.png", "blob": data]])?.source, .data(png))
        XCTAssertNil(AgentChatMedia.block(["type": "resource_link", "uri": "file:///tmp/notes.txt"]))
        XCTAssertNil(AgentChatMedia.block(["type": "resource_link", "uri": "javascript:alert(1)", "mimeType": "image/png"]))
        XCTAssertNil(AgentChatMedia.block(["type": "text", "text": "hi"]))
        XCTAssertEqual(AgentChatMedia.codexItem(["type": "imageGeneration", "result": data, "revisedPrompt": "a red\nbird"])?.name, "a red bird")
        XCTAssertEqual(AgentChatMedia.codexItem(["type": "imageGeneration", "savedPath": "/Users/x/.codex/generated_images/a.png"])?.source, .file("/Users/x/.codex/generated_images/a.png"))
        XCTAssertEqual(AgentChatMedia.dataAddress("data:image/png;base64," + data)?.type, .png)
        XCTAssertNil(AgentChatMedia.dataAddress("data:text/html;base64,PGI+"))
    }

    func testTypesByNameLabelAndBytes() {
        XCTAssertEqual(["a.PNG", "a.jpg", "a.heif", "a.m4v", "a.opus", "a.wave"].map { AgentMediaType(fileName: $0) }, [.png, .jpeg, .heic, .mp4, .ogg, .wav])
        XCTAssertEqual(["image/svg+xml", "video/quicktime", "audio/mpeg; x=1", "video/webm"].map { AgentMediaType(mime: $0) }, [.svg, .mov, .mp3, .webm])
        XCTAssertNil(AgentMediaType(fileName: "a.html"))
        XCTAssertNil(AgentMediaType(mime: "text/html"))
        XCTAssertNil(AgentMediaType(mime: "video/png"))
        XCTAssertEqual(AgentMediaType.sniffed(Data("<?xml version=\"1.0\"?>\n<svg xmlns=\"x\"/>".utf8)), .svg)
        XCTAssertNil(AgentMediaType.sniffed(Data("<html><svg/></html>".utf8)))
    }

    func testAPictureInTheAnswerIsKeptWithTheChatAndDrawnAtItsPlace() async throws {
        let chat = makeChat()
        chat.handle(.messageChunk("Before"))
        chat.handle(.media(AgentChatMedia(source: .data(png), type: .png, name: "A ]dot[")))
        chat.handle(.messageChunk("After"))
        guard case .agent(let text)? = chat.entries.last?.kind else { return XCTFail("no answer") }
        let found = pieces(text)
        XCTAssertEqual(found.count, 3, text)
        guard found.count == 3, case .media(let items) = found[1], let target = items.first?.target else { return XCTFail(text) }
        XCTAssertEqual(items.first?.words, "A dot")
        XCTAssertTrue(target.hasPrefix(AgentPaneMediaItem.keptScheme))
        let kept = AgentPaneMediaDesk.folder(of: chat.projectKey)
        await chat.media.writeAll()
        XCTAssertEqual(try Data(contentsOf: kept.appendingPathComponent(String(target.dropFirst(AgentPaneMediaItem.keptScheme.count)))), png)
        XCTAssertEqual(chat.media.knownSize(of: items[0]), NSSize(width: 2, height: 1), "its row has its height before it is drawn")
        chat.handle(.media(AgentChatMedia(source: .data(png), type: .png)))
        await chat.media.writeAll()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: kept.path).count, 1, "the same picture is one file")
    }

    func testAStepsPictureStaysInTheStepUnlessTheStepMadeIt() async {
        let chat = makeChat()
        func step(_ id: String, _ title: String) -> AgentChatToolCall {
            var call = AgentChatToolCall(id: id, title: title, kind: "other", status: .completed)
            call.media = [AgentChatMedia(source: .data(png), type: .png)]
            return call
        }
        chat.handle(.toolCallUpdate(step("1", "browser_act")))
        guard case .activity(let activity)? = chat.entries.last?.kind, case .file(let path)? = activity.tools.first?.media.first?.source else { return XCTFail("no step") }
        await chat.media.writeAll()
        XCTAssertTrue(FileManager.default.fileExists(atPath: path), "the bytes went to a file")
        XCTAssertEqual(AgentPaneMediaDesk.items(of: activity.tools[0]), [item(path)])
        XCTAssertEqual(chat.entries.count, 1)
        chat.handle(.toolCallUpdate(step("2", "mcp__pictures__generate_image")))
        chat.handle(.toolCallUpdate(step("2", "mcp__pictures__generate_image")))
        let answers = chat.entries.filter { if case .agent = $0.kind { true } else { false } }
        XCTAssertEqual(answers.count, 1, "and only once")
        for title in ["Generate Image", "text_to_speech", "create a short video clip"] { XCTAssertTrue(AgentPaneMediaDesk.makesMedia(title), title) }
        for title in ["Read photo.png", "browser_act", "Take a screenshot", "Look at image.png"] { XCTAssertFalse(AgentPaneMediaDesk.makesMedia(title), title) }
    }

    // MARK: What may load

    /// A step of the agent's own web tool, as the agent sends it.
    private func fetch(_ address: String, _ output: String, kind: String = "fetch", question: String = "") -> AgentChatToolCall {
        var call = AgentChatToolCall(id: UUID().uuidString, title: "Fetch " + address, kind: kind, status: .completed)
        call.detail = String(data: try! JSONSerialization.data(withJSONObject: question.isEmpty ? ["url": address] : ["url": address, "prompt": question]), encoding: .utf8)
        call.output = output
        return call
    }

    func testAWebPictureLoadsByItselfOnlyWhenItsSiteWasReadAndItStoodThere() async {
        let picture = URL(string: "https://img.shop-aere-test.com/k.png?a=1&b=2")!, page = "https://www.shop-aere-test.com/k"
        func wasRead(_ calls: AgentChatToolCall...) -> Bool {
            let chat = makeChat()
            calls.forEach { chat.handle(.toolCallUpdate($0)) }
            return chat.media.wasRead(picture)
        }
        XCTAssertTrue(wasRead(fetch(page, "<img src=\"https://img.shop-aere-test.com/k.png?a=1&amp;b=2\">")))
        XCTAssertTrue(wasRead(fetch(page, String(repeating: "x ", count: 4000) + "![k](https://img.shop-aere-test.com/k.png?a=1&b=2).")), "past what the chat keeps of a step")
        XCTAssertTrue(wasRead(fetch(page, "{\"image\":\"https:\\/\\/img.shop-aere-test.com\\/k.png?a=1&b=2\"}")))
        for kind in ["execute", "read", "search", "other"] {
            XCTAssertFalse(wasRead(fetch(page, picture.absoluteString, kind: kind)), "\(kind): it can print anything")
        }
        XCTAssertFalse(wasRead(fetch(page, picture.absoluteString + "&chat=secret")), "another address that begins the same")
        XCTAssertFalse(wasRead(fetch("https://forum-aere-test.com/", picture.absoluteString)), "a page of another site can offer a thousand to choose from")
        XCTAssertFalse(wasRead(fetch("https://forum-aere-test.com/", picture.absoluteString, question: "Is it like \(page)?")), "a site in the question wasn't asked")
        XCTAssertFalse(wasRead(fetch(page, picture.absoluteString, question: "Which picture?")), "an answer to the agent's question: only the very host it asked")
        XCTAssertTrue(wasRead(fetch("https://img.shop-aere-test.com/", picture.absoluteString, question: "Which picture?")))
        var running = fetch(page, picture.absoluteString)
        running.status = .inProgress
        XCTAssertFalse(wasRead(running))
        let unread = await makeChat().media.find(item("https://tracker.aere-test.com/p.png?chat=secret"))
        XCTAssertEqual(unread, .asks)
        let example = URL(string: "https://tracker.example/p.png")!
        let never = await makeChat().media.find(item(example.absoluteString))
        XCTAssertEqual(never, .link(example), "names that stand for no site are never asked for")
    }

    func testAHostsPicturesComeByThemselvesOnlyAFewTimes() async {
        LinkSafety.setResolverForTests { _ in nil }
        defer { LinkSafety.setResolverForTests(nil) }
        let chat = makeChat()
        let all = (0..<10).map { "https://img\($0).shop-aere-test.com/\($0).png" }
        chat.handle(.toolCallUpdate(fetch("https://shop-aere-test.com/", all.joined(separator: "\n"))))
        var asked: [AgentPaneMediaFound] = []
        for address in all { asked.append(await chat.media.find(item(address))) }
        XCTAssertEqual(asked, Array(repeating: .offline, count: 8) + [.asks, .asks], "(there is no connection here)")
        let again = await chat.media.find(item(all[0]))
        XCTAssertEqual(again, .offline, "one that was asked for may be asked for again")
        chat.media.allow(item(all[9]))
        let pressed = await chat.media.find(item(all[9]))
        XCTAssertEqual(pressed, .offline, "the person pressed it")
        let same = await chat.media.find(item("https://img9.shop-aere-test.com/later.png?chat=secret"))
        XCTAssertEqual(same, .asks, "one written after the press waits for its own")
    }

    func testAPressShowsWhatWaitedOfItsHostAndNothingElse() async {
        LinkSafety.setResolverForTests { _ in nil }
        defer { LinkSafety.setResolverForTests(nil) }
        let desk = makeChat().media
        let host = "https://pictures-aere-test.com/"
        for address in [host + "1.png", host + "2.png", host + "3.png?token=abc", "https://other-aere-test.com/1.png"] {
            let found = await desk.find(item(address))
            XCTAssertEqual(found, .asks, address)
        }
        desk.allow(item(host + "1.png"))
        for (address, expected) in [(host + "1.png", AgentPaneMediaFound.offline), (host + "2.png", .offline), (host + "3.png?token=abc", .asks),
                                    (host + "4.png", .asks), ("https://other-aere-test.com/1.png", .asks)] {
            let found = await desk.find(item(address))
            XCTAssertEqual(found, expected, address)
        }
        XCTAssertTrue(AgentPaneMediaDesk.mayBeAsked(URL(string: host + "1.png")!))
        for address in ["https://shop-aere-test.com/checkout/1.png", "https://a-aere-test.com/oauth/authorize?x=1", host + "logout"] {
            XCTAssertFalse(AgentPaneMediaDesk.mayBeAsked(URL(string: address)!), address)
        }
    }

    func testALineSaysItsRealHostApartFromTheAgentsWords() async {
        let chat = makeChat()
        let tile = AgentPaneMediaTile(item: item("https://sound-aere-test.com/a.mp3", "Song   music.apple.com"), desk: chat.media)
        tile.load()
        let isFound = await waitUntil(timeout: 5, pollIntervalMilliseconds: 20) { tile.found != nil }
        XCTAssertTrue(isFound)
        XCTAssertEqual(tile.toolTip, "Song   music.apple.com\nsound-aere-test.com")
        XCTAssertEqual(tile.accessibilityLabel(), "Song   music.apple.com, sound-aere-test.com")
        let linked = AgentPaneMediaTile(item: item("https://pictures-aere-test.com/a.png", "Photo", link: "https://shop-aere-test.com/"), desk: chat.media)
        XCTAssertEqual(linked.toolTip, "Photo\nshop-aere-test.com")
        linked.load()
        let asks = await waitUntil(timeout: 5, pollIntervalMilliseconds: 20) { linked.found == .asks }
        XCTAssertTrue(asks)
        XCTAssertEqual(linked.toolTip, "Photo\npictures-aere-test.com", "a press asks the picture's host, not the link's")
    }

    /// An agent that takes messages and says nothing.
    private final class QuietAgent: AgentChatClient, @unchecked Sendable {
        let events = AsyncStream<AgentChatEvent> { _ in }
        let sendsTurnEnded = false
        func start() async throws -> AgentChatAgentInfo { .init(name: "quiet", version: nil, acceptsImages: false, acceptsEmbeddedContext: false) }
        func newSession(_ options: AgentChatSessionOptions) async throws -> String { "s" }
        func prompt(_ content: [AgentChatContent]) async throws -> AgentChatStopReason { .endTurn }
        func respond(to requestID: String, with answer: AgentChatPermissionAnswer) async {}
        func cancel() async {}
        func close() async {}
    }

    func testAPictureItsSiteSendsElsewhereIsAskedForOnceAndThenWaitsForAPress() async {
        let chat = makeChat(), asked = OSAllocatedUnfairLock(initialState: [String]()), png = png
        chat.becomeReadyForTests(QuietAgent(), info: AgentChatAgentInfo(name: "quiet", version: nil, acceptsImages: false, acceptsEmbeddedContext: false))
        let read = "https://shop-aere-test.com/k.png", written = "https://photos-aere-test.com/me.png"
        chat.media.fetch = { url, want in
            asked.withLock { $0.append(url.absoluteString) }
            let next = URL(string: url.absoluteString == read ? "https://elsewhere-aere-test.com/k.png" : "https://photos-aere-test.com/me.png?signature=abc")!
            return want.follows(next) ? .page(png, contentType: "image/png", finalURL: next, truncated: false) : .refused(.notWeb)
        }
        XCTAssertTrue(chat.send("Look at \(written)", context: [], contextNames: nil))
        for _ in 0..<3 {
            chat.handle(.toolCallUpdate(fetch("https://shop-aere-test.com/", read)))
            for address in [read, written] {
                let found = await chat.media.find(item(address))
                XCTAssertEqual(found, .asks, address)
            }
        }
        XCTAssertEqual(asked.withLock { $0 }, [read, written], "a finished step asks for nothing again")
        for address in [read, written] {
            chat.media.allow(item(address))
            guard case .file(_, .png) = await chat.media.find(item(address)) else { XCTFail(address); continue }
        }
        XCTAssertEqual(asked.withLock { $0.count }, 4)
    }

    func testWhatTookTooLongIsLookedAtAgainOnlyAfterAPress() async throws {
        try png.write(to: folder.appendingPathComponent("a.png"))
        let chat = makeChat(), slow = item("a.png")
        chat.media.gaveUp(on: slow)
        for _ in 0..<2 {
            chat.handle(.toolCallUpdate(AgentChatToolCall(id: UUID().uuidString, title: "Look", kind: "other", status: .completed)))
            let found = await chat.media.find(slow)
            XCTAssertEqual(found, .offline)
        }
        chat.media.lookAfresh(slow)
        guard case .file(_, .png) = await chat.media.find(slow) else { return XCTFail("not found after a press") }
    }

    func testOnlyWhatIsntThereIsMissing() async throws {
        let chat = makeChat(), site = "https://shop-aere-test.com/", png = png
        // A picture with an icon's name, one that is cut off, another format, a web page, and no such thing.
        let answers: [String: LinkFetchResult] = [
            "a.ico": .page(png, contentType: "image/x-icon", finalURL: URL(string: site)!, truncated: false),
            "big.png": .page(png, contentType: "image/png", finalURL: URL(string: site)!, truncated: true),
            "a.psd": .page(Data("8BPS".utf8), contentType: "image/vnd.adobe.photoshop", finalURL: URL(string: site)!, truncated: false),
            "page": .unsupported, "closed.png": .failed("http403"), "gone.png": .failed("http404"), "away.png": .failed("offline"),
        ]
        chat.media.fetch = { url, _ in answers[url.lastPathComponent] ?? .failed("http404") }
        chat.handle(.toolCallUpdate(fetch(site, answers.keys.map { site + $0 }.joined(separator: "\n"))))
        for name in ["big.png", "a.psd", "page", "closed.png"] {
            let found = await chat.media.find(item(site + name))
            XCTAssertEqual(found, .link(URL(string: site + name)!), name)
        }
        let gone = await chat.media.find(item(site + "gone.png")), away = await chat.media.find(item(site + "away.png"))
        XCTAssertEqual([gone, away], [.missing, .offline])
        guard case .file(_, .png) = await chat.media.find(item(site + "a.ico")) else { return XCTFail("an icon") }
        XCTAssertEqual(chat.media.unshown(item(site + "a.ico")), .link(URL(string: site + "a.ico")!), "it came, but can't be drawn")
        XCTAssertEqual(chat.media.unshown(item("broken.png")), .missing)

        let other = folder.appendingPathComponent("notes.pdf")
        try Data("%PDF".utf8).write(to: other)
        guard case .link(let file) = await chat.media.find(item("notes.pdf")) else { return XCTFail("a file that is there") }
        XCTAssertEqual(file.lastPathComponent, "notes.pdf")
    }

    func testAnIconShowsItsBiggestPicture() async throws {
        func bytes(_ value: Int, _ count: Int) -> [UInt8] { (0..<count).map { $0 < 8 ? UInt8(truncatingIfNeeded: value >> ($0 * 8)) : 0 } }
        func bitmap(_ side: Int) -> Data {
            let mask = (side + 31) / 32 * 4 * side
            let head = [(40, 4), (side, 4), (side * 2, 4), (1, 2), (32, 2), (0, 4), (side * side * 4 + mask, 4), (0, 16)].flatMap { bytes($0.0, $0.1) }
            return Data(head) + Data(repeating: 0xFF, count: side * side * 4) + Data(count: mask)
        }
        let small = bitmap(16), big = bitmap(32)
        var icon = Data([0, 0, 1, 0, 2, 0])
        for (side, data, offset) in [(UInt8(16), small, 38), (UInt8(32), big, 38 + small.count)] {
            icon += Data([side, side, 0, 0, 1, 0, 32, 0]) + Data(bytes(data.count, 4)) + Data(bytes(offset, 4))
        }
        icon += small + big
        XCTAssertEqual(AgentMediaType.sniffed(icon), .ico)
        XCTAssertEqual(AgentMediaType(mime: "image/vnd.microsoft.icon"), .ico)
        let file = folder.appendingPathComponent("a.ico")
        try icon.write(to: file)
        let picture = await AgentPanePicture.read(file, .ico)
        XCTAssertEqual(picture?.size, NSSize(width: 32, height: 32))
    }

    func testASoundKeepsItsNameBesideItsPlayer() async throws {
        try png.write(to: folder.appendingPathComponent("tone.mp3"))
        let tile = AgentPaneMediaTile(item: item("tone.mp3"), desk: makeChat().media)
        tile.load()
        let isFound = await waitUntil(timeout: 5, pollIntervalMilliseconds: 20) { tile.found != nil }
        XCTAssertTrue(isFound)
        let before = tile.shape
        tile.activate(byPointer: true)
        let player = try XCTUnwrap(tile.player)
        guard case .line(let wide) = tile.shape, case .line(let narrow) = before else { return XCTFail("a sound is a line") }
        XCTAssertGreaterThan(wide, narrow)
        for (width, isBeside) in [(wide, true), (180, false)] {
            tile.frame = NSRect(x: 0, y: 0, width: width, height: AgentPaneMediaView.lineHeight)
            tile.layout()
            XCTAssertEqual(player.frame.minX > 42, isBeside, "\(width)")
            XCTAssertEqual(player.frame.maxX, width, accuracy: 0.5)
        }
        AgentPaneMediaPlayer.stopAll()
        XCTAssertEqual(tile.shape, before)
    }

    func testWhatThePersonWroteCountsButNotAnAgentsReplayOrPastedText() {
        let address = URL(string: "https://photos-aere-test.com/me.png")!
        func wrote(_ change: (inout AgentPaneEntry) -> Void = { _ in }) -> Bool {
            var entry = AgentPaneEntry(id: 0, kind: .user(text: "Look at \(address), please", context: nil))
            change(&entry)
            return AgentPaneMediaDesk.personWrote(address, in: [entry])
        }
        XCTAssertTrue(wrote())
        XCTAssertFalse(wrote { $0.isReplayed = true }, "the page that went with it may stand there too")
        XCTAssertFalse(wrote { $0.typed = "Look at this" })
        XCTAssertFalse(wrote { $0.from = "Coordinator" })
        XCTAssertFalse(wrote { $0.kind = .agent(text: "\(address)") })
    }

    func testOpenHostsNeitherFetchForOthersNorCount() {
        for address in ["https://m.media-amazon.com/images/I/1.jpg", "https://thumb.wikimedia.org/wikipedia/commons/thumb/e/e6/a.jpg/250px-a.jpg", "https://encrypted-tbn0.gstatic.com/images?q=tbn:x"] {
            XCTAssertTrue(AgentPaneMediaDesk.isOpen(URL(string: address)!), address)
        }
        for address in ["https://camo.githubusercontent.com/x", "https://i0.wp.com/a.example/b.png", "https://wsrv.nl/?url=a", "https://images.unsplash.com/a", "https://i.imgur.com/a.png",
                        "https://encrypted-tbn0.gstatic.com/faviconV2?url=https://a.example", "http://i.ytimg.com/a.jpg", "https://i.ytimg.com:8443/a.jpg", "https://i.ytimg.com.a.example/a.jpg"] {
            XCTAssertFalse(AgentPaneMediaDesk.isOpen(URL(string: address)!), address)
        }
    }

    func testThisMacsOwnNetworkIsNeverAsked() async {
        for address in ["https://192.168.1.1/a.png", "https://router.local/a.png", "https://127.0.0.1/a.png"] {
            let found = await makeChat().media.find(item(address))
            XCTAssertEqual(found, .link(URL(string: address)!), address)
        }
    }

    func testVideoAndSoundOnTheWebLoadNothingBeforeTheyArePlayed() async {
        let address = "https://media.aere-test.com/clip.mp4"
        let found = await makeChat().media.find(item(address))
        XCTAssertEqual(found, .web(URL(string: address)!, .mp4))
    }

    func testFilesAreReadOnlyFromTheChatsPlaces() async throws {
        let inside = folder.appendingPathComponent("shot 1.png")
        try png.write(to: inside)
        let link = folder.appendingPathComponent("out.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/bin/ls"))
        let chat = makeChat()
        func isFile(_ target: String) async -> Bool { if case .file = await chat.media.find(item(target)) { true } else { false } }
        for target in [inside.path, "shot 1.png", "shot%201.png", inside.absoluteString] {
            let found = await isFile(target)
            XCTAssertTrue(found, target)
        }
        let linked = await chat.media.find(item(link.path))
        XCTAssertEqual(linked, .asks, "a link that leads out of the folder")
        for target in ["/Library/Private/secret.png", "~/Pictures/me.png", "../../../../../../../Library/x.png"] {
            let found = await chat.media.find(item(target))
            XCTAssertEqual(found, .asks, target)
        }
        let gone = await chat.media.find(item("nothing.png"))
        XCTAssertEqual(gone, .missing)
        try png.write(to: folder.appendingPathComponent("50%25.png"))
        let odd = await isFile("50%25.png")
        XCTAssertTrue(odd, "a name with a percent sign in it")
        // A tool's result can name any file, so that alone doesn't open it; a step that worked with it does.
        var step = AgentChatToolCall(id: "1", title: "Look", kind: "other", status: .completed)
        step.media = [AgentChatMedia(source: .file("/Library/Private/shown.png"), type: .png)]
        chat.handle(.toolCallUpdate(step))
        let named = await chat.media.find(item("/Library/Private/shown.png"))
        XCTAssertEqual(named, .asks)
        for bad in [AgentPaneMediaDesk.folder(of: chat.projectKey).path + "/../../x.png", AgentPaneMediaItem.keptScheme + "../x.png", "/bin/ls"] {
            XCTAssertNil(chat.media.knownSize(of: item(bad)), bad)
        }
        let climbing = await chat.media.find(item(AgentPaneMediaItem.keptScheme + "../x.png"))
        XCTAssertEqual(climbing, .missing)
        chat.media.allow(item("/Library/Private/secret.png"))
        let allowed = await chat.media.find(item("/Library/Private/secret.png"))
        XCTAssertEqual(allowed, .missing, "looked for once the person pressed it")
    }

    /// A press on a phone must never bring up macOS's question about a folder: nobody may be at this Mac.
    func testAPhonesPressOpensNothingMacOSAsksAbout() throws {
        let home = folder.appendingPathComponent("home", isDirectory: true), files = FileManager.default
        for name in ["Documents", "work"] { try files.createDirectory(at: home.appendingPathComponent(name), withIntermediateDirectories: true) }
        try png.write(to: home.appendingPathComponent("work/a.png"))
        try files.createSymbolicLink(at: home.appendingPathComponent("work/there"), withDestinationURL: home.appendingPathComponent("Documents"))
        try files.createSymbolicLink(atPath: home.appendingPathComponent("work/round").path, withDestinationPath: "round")
        for path in ["Documents/a.png", "work/../Documents/a.png", "Library/a.png", "Downloads/x/a.png", "Desktop%2Fa.png", "documents/a.png", "work/there/a.png", "work/there/b/c.png", "work/round/a.png"] {
            XCTAssertTrue(AgentPaneMediaPlaces.needsItsMac(home.path + "/" + path, home: home), path)
        }
        XCTAssertTrue(AgentPaneMediaPlaces.needsItsMac("/Volumes/Disk/a.png", home: home))
        for path in ["work/a.png", "work/none.png", "documents-of-mine/a.png"] { XCTAssertFalse(AgentPaneMediaPlaces.needsItsMac(home.path + "/" + path, home: home), path) }
    }

    /// What goes to a phone: a small jpeg, unless one can see through the picture.
    func testAPhonesPictureIsAJpegUnlessItIsSeeThrough() async throws {
        func picture(alpha: CGFloat) async throws -> RemoteHostPicture {
            let context = try XCTUnwrap(CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: alpha))
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
            let file = folder.appendingPathComponent("\(alpha).png")
            try XCTUnwrap(NSBitmapImageRep(cgImage: XCTUnwrap(context.makeImage())).representation(using: .png, properties: [:])).write(to: file)
            let read = await AgentPanePicture.read(file, .png)
            return try XCTUnwrap(RemoteHostPicture(XCTUnwrap(read), mark: "1"))
        }
        let whole = try await picture(alpha: 1), clear = try await picture(alpha: 0.4)
        XCTAssertEqual(whole.type, .jpeg)
        XCTAssertEqual(AgentMediaType.sniffed(whole.data), .jpeg)
        XCTAssertEqual(clear.type, .png)
        XCTAssertEqual(AgentMediaType.sniffed(clear.data), .png)
        let end = whole.part(from: whole.data.count - 3)
        XCTAssertEqual(end.data, whole.data.suffix(3))
        XCTAssertEqual(end.total, whole.data.count)
        XCTAssertEqual(whole.part(from: .max).data, Data(), "past its end")
    }

    func testAPhoneIsToldWhichFilesOfAMessageAreMedia() {
        func file(_ name: String, _ mime: String, lines: Int? = nil) -> AgentPaneAttachment {
            var file = AgentPaneAttachment(id: UUID(), name: name, mimeType: mime, byteCount: 1, fileURL: folder.appendingPathComponent(name))
            file.pastedLines = lines
            return file
        }
        let photo = file("photo.heic", "image/heic")
        XCTAssertEqual(RemoteHostMedia.names(of: [photo, file("notes.pdf", "application/pdf"), file("song.mp3", "", lines: 3)])?.map(\.words), ["photo.heic"])
        XCTAssertEqual(RemoteHostMedia.names(of: [photo])?.first?.target, RemoteMediaName.sentScheme + photo.id.uuidString)
        XCTAssertNil(RemoteHostMedia.names(of: [file("notes.pdf", "application/pdf")]))
    }

    func testTheHomeFolderIsNotAChatsFolder() {
        let home = URL(fileURLWithPath: "/Users/someone")
        let all = ["/", "/Users", "/Users/someone", "/Users/someone/Documents", "/Users/someone/Documents/site", "/Volumes/Work"].map { URL(fileURLWithPath: $0) }
        XCTAssertEqual(AgentPaneMediaPlaces.chatFolders(all, home: home).map(\.path), ["/Users/someone/Documents/site", "/Volumes/Work"])
    }

    // MARK: On screen

    func testOnePictureStandsAloneAndSeveralInRows() {
        let one = AgentPaneMediaView.frames([.picture(NSSize(width: 4000, height: 2000))], width: 700)
        XCTAssertEqual(one, [NSRect(x: 0, y: 0, width: 520, height: 260)])
        XCTAssertEqual(AgentPaneMediaView.frames([.picture(NSSize(width: 64, height: 64))], width: 700)[0].size, NSSize(width: 64, height: 64), "never blown up")
        let four = AgentPaneMediaView.frames(Array(repeating: .picture(NSSize(width: 400, height: 400)), count: 4), width: 400)
        XCTAssertEqual(Set(four.map(\.minY)).count, 2)
        for width: CGFloat in [40, 200, 419, 760] {
            let mixed = AgentPaneMediaView.frames([.picture(NSSize(width: 9000, height: 10)), .line(900), .picture(NSSize(width: 1, height: 9000)), .line(10)], width: width)
            for (i, a) in mixed.enumerated() {
                XCTAssertLessThanOrEqual(a.maxX, width + 0.5)
                for b in mixed[(i + 1)...] { XCTAssertFalse(a.intersects(b)) }
            }
        }
    }

    func testAnAnswerDrawsItsPictureAndAPlanShowsItAsWritten() async throws {
        try png.write(to: folder.appendingPathComponent("a.png"))
        let chat = makeChat()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let transcript = AgentPaneTranscriptView(frame: window.contentView!.bounds)
        window.contentView?.addSubview(transcript)
        transcript.mediaDesk = chat.media
        chat.handle(.messageChunk("Look\n\n![a](a.png) ![b](https://pictures.aere-test.com/b.png)"))
        chat.flush()
        transcript.reload(chat.entries, chat: ObjectIdentifier(chat))
        transcript.layoutSubtreeIfNeeded()
        let row = try XCTUnwrap(transcript.rows.first as? AgentPaneAgentRow)
        let media = try XCTUnwrap(row.markdown.blockViews.compactMap { $0 as? AgentPaneMediaView }.first)
        let isDrawn = await waitUntil(timeout: 5, pollIntervalMilliseconds: 20) { media.tiles.first?.picture != nil && media.tiles.last?.found == .asks }
        XCTAssertTrue(isDrawn, "\(media.tiles.map(\.found))")
        XCTAssertEqual(row.frame.height, row.height(forWidth: row.frame.width), accuracy: 1, "the row made room")
        window.orderOut(nil)

        let plan = AgentPaneMarkdownView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        plan.showsAll = true
        plan.show("Do ![a](a.png)")
        XCTAssertFalse(plan.blockViews.contains { $0 is AgentPaneMediaView })
    }

    func testAPicturesFileIsReadSmallAndABadOneNotAtAll() async throws {
        let good = folder.appendingPathComponent("a.png"), bad = folder.appendingPathComponent("b.png"), bomb = folder.appendingPathComponent("c.svg")
        try png.write(to: good)
        try Data("not a picture".utf8).write(to: bad)
        try Data("<?xml version=\"1.0\"?><!DOCTYPE svg [<!ENTITY a \"aaaa\">]><svg xmlns=\"http://www.w3.org/2000/svg\" width=\"9\" height=\"9\"/>".utf8).write(to: bomb)
        let read = await AgentPanePicture.read(good, .png)
        XCTAssertEqual(read?.size, NSSize(width: 2, height: 1))
        let broken = await AgentPanePicture.read(bad, .png)
        XCTAssertNil(broken)
        let unfolding = await AgentPanePicture.read(bomb, .svg)
        XCTAssertNil(unfolding)
    }

    func testADrawingThatUnfoldsWithoutEndOrAsksForSomethingIsNotOpened() {
        func isFine(_ inside: String) -> Bool {
            AgentPaneVectorCheck.isFine(Data("<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\">\(inside)</svg>".utf8))
        }
        XCTAssertTrue(isFine("<defs><linearGradient id=\"a\"/><g id=\"b\"><path fill=\"url(#a)\"/></g></defs><use href=\"#b\"/><use xlink:href=\"#b\"/><a href=\"https://a.example\"/>"))
        XCTAssertTrue(isFine("<style>.a{fill:url(#b)}</style><image href=\"data:image/png;base64,AA\"/>"))
        XCTAssertFalse(isFine("<g id=\"a\"><use href=\"#a\"/></g>"), "it draws itself")
        let levels = (1...9).map { level in "<g id=\"l\(level)\">" + String(repeating: "<use href=\"#l\(level - 1)\"/>", count: 10) + "</g>" }.joined()
        XCTAssertFalse(isFine("<g id=\"l0\"><path/></g>" + levels), "a billion parts")
        for asking in ["<image href=\"https://a.example/x.png\"/>", "<image xlink:href=\"file:///etc/x.png\"/>", "<use href=\"//a.example/x.svg#a\"/>", "<path fill=\"url(https://a.example/x)\"/>",
                       "<style>@import 'https://a.example/x.css';</style>", "<style>.a{fill:url('https://a.example/x')}</style>"] {
            XCTAssertFalse(isFine(asking), asking)
        }
        for asking in ["<path fill=\"URL(https://a.example/x)\"/>", "<style>@\\69mport 'https://a.example/x.css';</style>", "<style>.a{fill:u\\72l(https://a.example/x)}</style>"] {
            XCTAssertFalse(isFine(asking), asking)
        }
        XCTAssertFalse(AgentPaneVectorCheck.isFine(Data("<?xml-stylesheet href=\"https://a.example/x.css\"?><svg xmlns=\"http://www.w3.org/2000/svg\"/>".utf8)))
        // The same through a style sheet.
        let styles = (1...9).map { ".c\($0){fill:url(#p\($0 - 1))}" }.joined()
        let patterns = (1...9).map { level in "<pattern id=\"p\(level)\">" + String(repeating: "<path class=\"c\(level)\"/>", count: 10) + "</pattern>" }.joined()
        XCTAssertFalse(isFine("<style>\(styles)</style><pattern id=\"p0\"><path/></pattern>\(patterns)<path class=\"c9\"/>"))
        XCTAssertTrue(isFine("<style>/* { */ .cls-1{fill:none} .cls-2{clip-path:url(#clip)} rect.x, g > circle{fill:url(#g)}</style><clipPath id=\"clip\"><rect class=\"cls-1\"/></clipPath>" +
                             "<linearGradient id=\"g\"><stop/></linearGradient><g class=\"cls-2\"><circle/></g>"))
        let start = Date()
        _ = isFine((0..<250).map { "<g id=\"n\($0)\">" }.joined() + String(repeating: "<use href=\"#x\"/>", count: 100_000) + String(repeating: "</g>", count: 250))
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        for unwanted in ["<script>1</script>", "<foreignObject/>", "<path onclick=\"a\"/>", "<image src=\"a.png\"/>", "<image href=\"data:image/svg+xml;base64,AA\"/>",
                         "<style>.a{fill:url(data:image/svg+xml;base64,AA)}</style>"] {
            XCTAssertFalse(isFine(unwanted), unwanted)
        }
        XCTAssertFalse(isFine(String(repeating: "<g>", count: 400) + String(repeating: "</g>", count: 400)))
    }

    /// WebKit keeps the wheel to itself, and the chat stood still under a playing video.
    func testTheWheelOverAPlayerScrollsTheChat() throws {
        final class Chat: NSView {
            var scrolls = 0
            override func scrollWheel(with event: NSEvent) { scrolls += 1 }
        }
        let chat = Chat(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        let player = AgentPaneMediaPlayer(folder.appendingPathComponent("none.mp4"), type: .mp4, dark: false)
        chat.addSubview(player)
        let page = try XCTUnwrap(player.subviews.first)
        let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -40, wheel2: 0, wheel3: 0).flatMap(NSEvent.init(cgEvent:)))
        page.scrollWheel(with: wheel)
        XCTAssertEqual(chat.scrolls, 1)
    }

    func testASmallDrawingOpensLarge() async throws {
        let file = folder.appendingPathComponent("boat.svg")
        try Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="200" height="100"><circle cx="50" cy="50" r="40"/></svg>"#.utf8).write(to: file)
        let made = await AgentPanePicture.large(file), large = try XCTUnwrap(made)
        XCTAssertEqual(AgentPanePicture.size(of: large), NSSize(width: 2400, height: 1200))
        AgentPanePicture.forget(large)
        XCTAssertFalse(FileManager.default.fileExists(atPath: large.deletingLastPathComponent().path))
        let none = await AgentPanePicture.large(folder.appendingPathComponent("none.svg"))
        XCTAssertNil(none)
    }

    func testThePlayersPageHoldsOnlyThePlayer() {
        let page = AgentPaneMediaPlayer.html("https://a.example/x.mp4?a=1&b=\"><script>alert(1)</script>", type: .mp4, dark: true)
        XCTAssertFalse(page.contains("<script"))
        XCTAssertTrue(page.contains("default-src 'none'"))
        XCTAssertTrue(page.contains("<video"))
        XCTAssertTrue(AgentPaneMediaPlayer.html("media.mp3", type: .mp3, dark: false).contains("<audio"))
    }

    // MARK: What is kept

    func testOldAndTooManyKeptPicturesGo() throws {
        let files = FileManager.default
        func keep(_ name: String, daysAgo: Double, bytes: Int) throws -> URL {
            let one = folder.appendingPathComponent(name, isDirectory: true)
            try files.createDirectory(at: one, withIntermediateDirectories: true)
            try Data(count: bytes).write(to: one.appendingPathComponent("a.png"))
            try files.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -daysAgo * 86_400)], ofItemAtPath: one.path)
            return one
        }
        let ancient = try keep("ancient", daysAgo: 200, bytes: 10), older = try keep("older", daysAgo: 5, bytes: 600), newest = try keep("newest", daysAgo: 1, bytes: 600)
        AgentPaneMediaDesk.tidy(folder, maxBytes: 1000)
        XCTAssertFalse(files.fileExists(atPath: ancient.path))
        XCTAssertFalse(files.fileExists(atPath: older.path))
        XCTAssertTrue(files.fileExists(atPath: newest.path))
    }

    func testADeletedChatsPicturesDontComeBackAndAMovedChatKeepsThem() async throws {
        let files = FileManager.default
        let chat = makeChat()
        let old = chat.projectKey, new = UUID()
        addTeardownBlock { MainActor.assumeIsolated { try? files.removeItem(at: AgentPaneMediaDesk.folder(of: new)) } }
        let words = chat.media.markdown(for: AgentChatMedia(source: .data(png), type: .png))
        AgentPaneMediaDesk.move(from: old, to: new)
        chat.projectKey = new
        guard case .media(let items)? = pieces(words).first else { return XCTFail(words) }
        let found = await chat.media.find(items[0])
        guard case .file(let file, .png) = found else { return XCTFail("\(found)") }
        XCTAssertEqual(try Data(contentsOf: file), png)
        XCTAssertFalse(files.fileExists(atPath: AgentPaneMediaDesk.folder(of: old).path))
        AgentPaneMediaDesk.forget([new])
        _ = chat.media.markdown(for: AgentChatMedia(source: .data(png), type: .png))
        await chat.media.writeAll()
        XCTAssertFalse(files.fileExists(atPath: AgentPaneMediaDesk.folder(of: new).path))
    }

    func testOnlyOldPlayersFoldersAreSwept() throws {
        let files = FileManager.default
        for (name, hours) in [("aere-player-old", 48.0), ("aere-player-new", 1), ("other", 48)] {
            let one = folder.appendingPathComponent(name, isDirectory: true)
            try files.createDirectory(at: one, withIntermediateDirectories: true)
            try files.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -hours * 3600)], ofItemAtPath: one.path)
        }
        AgentPaneMediaDesk.sweepPlayers(folder)
        XCTAssertEqual(try files.contentsOfDirectory(atPath: folder.path).sorted(), ["aere-player-new", "other"])
    }

    func testWorkThatNeverEndsGivesItsPlaceBack() async {
        let gate = AgentPaneMediaGate(1)
        let late = await gate.run(atMost: 0.05) { try? await Task.sleep(for: .seconds(30)); return "never" }
        let next = await gate.run(atMost: 5) { "done" }
        XCTAssertEqual([late, next], [nil, "done"])
    }

    func testAgentsAreToldWhatAChatShows() {
        XCTAssertTrue(ArtifactSkill.text.contains("![name](address)"))
        XCTAssertFalse(AgentMCPServer.instructions(for: nil).contains(AgentMCPServer.chatShows), "only Aere's own chats")
    }
}

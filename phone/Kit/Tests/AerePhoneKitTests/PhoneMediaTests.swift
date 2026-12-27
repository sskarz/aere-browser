import AereAgentKit
import AereAlertKit
@testable import AerePhoneKit
import Foundation
import XCTest

/// Pictures, videos and sounds of a chat (docs/features/chat-media.md, "On the iPhone").
final class PhoneMediaTests: XCTestCase {
    private let chat = UUID(), project = UUID(), here = UUID()
    private let photo = "aere-media:a.jpg", shop = "https://shop.example/k.png"

    @MainActor private func wait(_ what: String, _ isSo: () -> Bool, line: UInt = #line) async {
        let end = Date().addingTimeInterval(5)
        while !isSo() {
            guard Date() < end else { return XCTFail("never: \(what)", line: line) }
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    private func here(_ type: AgentMediaType, _ width: Double? = 640, _ height: Double? = 480, bytes: Int = 0) -> RemoteMedia {
        var media = RemoteMedia(.here, type: type)
        (media.width, media.height, media.bytes) = (width, height, bytes)
        return media
    }

    /// The phone looks at the chat.
    @MainActor private func known(_ mac: FakeMac, sizes: [String: [Double]]? = nil) async -> PhoneLink {
        let me = RemoteIdentity(), key = RemoteSSHKey(), kept = PhoneMac(mac.link), keys = InMemoryPhoneKeys()
        _ = keys.save(me.secret, as: "identity")
        _ = keys.save(key.secret, as: kept.keyName)
        mac[\.keys] = [key.publicLine]
        mac[\.allowed] = [me.id]
        var talk = RemoteChat(id: chat, project: project, revision: 1, state: RemoteChatState(title: "Shop", agent: "claude", agentName: "Claude Code"),
                              entries: [RemoteEntry(id: 1, kind: "agent", text: "![a](\(photo)) ![k](\(shop))")])
        talk.sizes = sizes
        mac[\.chats] = [chat: talk]
        let link = PhoneLink(kept, world: mac.world(keys))
        link.wake()
        link.watch(chat)
        await wait("chat") { link.chats[chat] != nil }
        return link
    }

    private func asks(_ mac: FakeMac, _ target: String) -> [RemoteMediaAsk] {
        mac.requests.compactMap { if case .media(_, _, let ask) = $0, ask.target == target { ask } else { nil } }
    }

    // MARK: In the text

    func testAnAnswersPicturesStandUnderItsTextAndAPlansStayText() {
        let text = "Look:\n\n![The bridge](aere-media:b.png) [![Watch](https://a.example/w.jpg)](https://a.example/w)"
        let blocks = PhoneBlock.read(text, findsMedia: true)
        guard blocks.count == 2, case .media(let two) = blocks[1] else { return XCTFail("\(blocks)") }
        XCTAssertEqual(two, [PhoneMediaName(target: "aere-media:b.png", words: "The bridge"),
                             PhoneMediaName(target: "https://a.example/w.jpg", words: "Watch", link: URL(string: "https://a.example/w"))])
        XCTAssertFalse(PhoneBlock.read(text).contains { if case .media = $0 { true } else { false } }, "a Mac from before that gives none")
        XCTAssertFalse(PhoneBlock.read(text, showsAll: true, findsMedia: true).contains { if case .media = $0 { true } else { false } }, "what is approved shows as written")
    }

    func testNamesAndKinds() {
        XCTAssertEqual(PhoneMediaName(target: "aere-media:0af3.mp3").name, "")
        XCTAssertEqual(PhoneMediaName(target: "aere-media:0af3.mp3").kind, .audio)
        XCTAssertEqual(PhoneMediaName(target: "/tmp/My%20Trip.mov").name, "My Trip.mov")
        let sent = PhoneMediaName(RemoteMediaName(target: RemoteMediaName.sentScheme + "1", words: "clip.mp4"))
        XCTAssertEqual(sent.kind, .video)
        XCTAssertNil(sent.address)
        XCTAssertEqual(PhoneMediaName(target: "http://a.example/x.png").address?.absoluteString, "https://a.example/x.png")
        XCTAssertNil(PhoneMediaName(target: "javascript:alert(1)").address)
        XCTAssertEqual(PhoneMediaItem.fileName("a/b: c.", .png), "a b  c.png")
        XCTAssertEqual(PhoneMediaItem.fileName("clip.mp4", .mp4), "clip.mp4")
        XCTAssertEqual(PhoneMediaItem.fileName("", .mp3), "Sound.mp3")
    }

    func testAMessageNamesOnlyTheFilesItDoesntShow() {
        var entry = RemoteEntry(id: 1, kind: "user", text: "See")
        entry.files = ["a.png", "notes.txt", "a.png"]
        entry.media = [.init(target: "aere-file:1", words: "a.png")]
        XCTAssertEqual(PhoneText.files(of: entry, showsMedia: true), ["notes.txt", "a.png"])
        XCTAssertEqual(PhoneText.files(of: entry, showsMedia: false), ["a.png", "notes.txt", "a.png"])
    }

    func testRowsFitThePage() {
        let alone = PhoneMediaRows.frames([.picture(CGSize(width: 3000, height: 4000))], width: 350, lineHeight: 44)
        XCTAssertEqual(alone[0].height, 340)
        let mixed = PhoneMediaRows.frames([.picture(CGSize(width: 400, height: 400)), .picture(CGSize(width: 400, height: 400)), .line, .line], width: 350, lineHeight: 60)
        XCTAssertEqual(mixed.map(\.minY), [0, 0, 138, 206])
        XCTAssertEqual(mixed[2].size, CGSize(width: 350, height: 60))
    }

    // MARK: Over the line

    func testWhatIsAskedAndAnsweredTravels() throws {
        let ask = RemoteRequest.media(id: "1", chat: chat, .init(shop, press: .show, part: .init(of: .small, from: 5)))
        XCTAssertEqual(RemoteWire.read(RemoteRequest.self, from: RemoteWire.line(ask)), ask)
        XCTAssertNil(ask.pressID, "never sent again by itself")
        var media = here(.webp)
        media.part = .init(from: 0, total: 3, mark: "m", type: .jpeg, data: Data([1, 2, 255]))
        let event = RemoteNumbered(n: 1, event: .media(id: "1", media))
        XCTAssertEqual(RemoteWire.read(RemoteNumbered.self, from: RemoteWire.line(event)), event)
        XCTAssertLessThan(RemoteWire.maxPartBytes / 3 * 4 + 1_000, RemoteWire.maxLineBytes / 8)
        // A format this app doesn't know yet.
        XCTAssertNil(try JSONDecoder().decode(RemoteMedia.self, from: Data(#"{"state":"here","type":"jxl"}"#.utf8)).mediaType)
    }

    func testAnEntrysNamesAreFitted() {
        var entry = RemoteEntry(id: 1, kind: "user")
        entry.media = [.init(target: String(repeating: "a", count: 5_000), words: "")] + (0..<60).map { .init(target: "\($0)", words: String(repeating: "w", count: 400)) }
        let fitted = RemoteChat(id: chat, project: project, revision: 1, state: .init(title: "", agent: "", agentName: ""), entries: [entry]).fitted().entries[0]
        XCTAssertEqual(fitted.media?.count, RemoteWire.maxMedia)
        XCTAssertEqual(fitted.media?.first, .init(target: "0", words: String(repeating: "w", count: 300)))
    }

    @MainActor func testAPictureComesWhenItIsAboutToBeSeen() async {
        let mac = FakeMac(), bytes = Data((0..<2_500).map { UInt8(truncatingIfNeeded: $0) })
        mac[\.media] = [photo: here(.jpeg)]
        mac[\.data] = [photo: bytes]
        let link = await known(mac), one = link.media.item(PhoneMediaName(target: photo), in: chat)
        XCTAssertTrue(link.showsMedia)
        one.look()
        await wait("what it is") { one.state == .known(.here) }
        XCTAssertEqual(one.size, CGSize(width: 640, height: 480))
        XCTAssertNil(one.picture)
        XCTAssertEqual(asks(mac, photo).count, 1, "nothing of it came before it was near")
        one.comes(near: true, at: here)
        await wait("picture") { one.picture != nil }
        XCTAssertEqual(one.picture, bytes, "part by part")
        XCTAssertEqual(asks(mac, photo).compactMap(\.part?.from), [0, 1_000, 2_000])
        XCTAssertTrue(asks(mac, photo).allSatisfy { $0.press == nil })
        XCTAssertTrue(link.media.item(PhoneMediaName(target: photo, words: "Other words"), in: chat) === one, "the same picture twice in a chat comes once")
    }

    @MainActor func testOneOfAnotherWebsiteWaitsForAPress() async {
        let mac = FakeMac()
        mac[\.media] = [shop: RemoteMedia(.asks)]
        mac[\.pressed] = [shop: here(.png)]
        mac[\.data] = [shop: Data([1, 2, 3])]
        let link = await known(mac), one = link.media.item(PhoneMediaName(target: shop), in: chat)
        one.look()
        one.comes(near: true, at: here)
        await wait("asks") { one.state == .known(.asks) }
        // A step ended there, or another chat page came: it is asked about again, never pressed.
        mac.send(.mediaChanged(chat: chat))
        await wait("asked again") { asks(mac, shop).count == 2 }
        XCTAssertTrue(asks(mac, shop).allSatisfy { $0.press == nil })
        XCTAssertEqual(one.state, .known(.asks))
        one.press()
        await wait("shown") { one.picture == Data([1, 2, 3]) }
        XCTAssertEqual(asks(mac, shop).last?.press, .show)
        XCTAssertTrue(one.isSeeThrough)
        XCTAssertFalse(one.isWaiting)
        let before = asks(mac, shop).count
        mac.send(.mediaChanged(chat: chat))
        try? await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(asks(mac, shop).count, before, "what is there isn't asked for again")
    }

    @MainActor func testAWebsitesVideoPlaysOnlyFromItsAddressAfterThePress() async {
        let mac = FakeMac(), clip = "https://a.example/clip.mp4"
        mac[\.media] = [clip: RemoteMedia(.web, type: .mp4)]
        var pressed = RemoteMedia(.web, type: .mp4)
        pressed.address = clip
        let link = await known(mac), one = link.media.item(PhoneMediaName(target: clip), in: chat)
        one.comes(near: true, at: here)
        one.look()
        await wait("web") { one.state == .known(.web) }
        XCTAssertEqual(asks(mac, clip).count, 1)
        mac[\.pressed] = [clip: pressed]
        let source = await one.source()
        XCTAssertEqual(source?.absoluteString, clip)
        // That Mac looked it up: it is on this network.
        mac[\.pressed] = [clip: RemoteMedia(.link)]
        let refused = await one.source()
        XCTAssertNil(refused)
        XCTAssertEqual(one.state, .known(.link))
    }

    @MainActor func testAWholeFileIsBroughtOnceAndAnewWhenItChanged() async throws {
        let mac = FakeMac(), sound = "aere-media:s.mp3", first = Data(repeating: 1, count: 40_000), second = Data(repeating: 2, count: 30_000)
        mac[\.media] = [sound: here(.mp3, nil, nil, bytes: 40_000)]
        mac[\.data] = [sound: first]
        let link = await known(mac), one = link.media.item(PhoneMediaName(target: sound, words: "Rain"), in: chat)
        one.look()
        await wait("here") { one.state == .known(.here) }
        async let coming = one.whole()
        await wait("on its way") { (one.progress ?? 0) > 0.05 }
        (mac[\.data], mac[\.mark]) = ([sound: second], "2")
        let came = await coming, file = try XCTUnwrap(came)
        XCTAssertEqual(try Data(contentsOf: file), second, "nothing of the one before")
        XCTAssertEqual(file.lastPathComponent, "Rain.mp3")
        XCTAssertNil(one.progress)
        let count = asks(mac, sound).count, again = await one.whole()
        XCTAssertEqual(again, file)
        XCTAssertEqual(asks(mac, sound).count, count)
    }

    @MainActor func testALeftChatBringsNothingMore() async {
        let mac = FakeMac(), clip = "aere-media:c.mp4"
        mac[\.media] = [clip: here(.mp4)]
        mac[\.data] = [clip: Data(repeating: 1, count: 4_000_000)]
        let link = await known(mac), one = link.media.item(PhoneMediaName(target: clip), in: chat)
        one.look()
        await wait("here") { one.state == .known(.here) }
        async let coming = one.whole()
        await wait("on its way") { one.progress ?? 0 > 0 }
        link.unwatch(chat)
        let file = await coming
        XCTAssertNil(file)
        XCTAssertNil(one.progress)
        let count = asks(mac, clip).count
        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertLessThanOrEqual(asks(mac, clip).count, count + 1)
    }

    @MainActor func testSizesComeWithTheChatAndABrokenLineIsNoAnswer() async {
        let mac = FakeMac()
        mac[\.isMute] = true
        let link = await known(mac, sizes: [photo: [300, 200], shop: [0, .greatestFiniteMagnitude]])
        let one = link.media.item(PhoneMediaName(target: photo), in: chat)
        XCTAssertEqual(one.size, CGSize(width: 300, height: 200), "before anything was asked")
        XCTAssertNil(link.media.item(PhoneMediaName(target: shop), in: chat).size)
        one.look()
        await wait("asked") { asks(mac, photo).count == 1 }
        mac.drop()
        await wait("off") { !link.isOn }
        XCTAssertEqual(one.state, .looking, "nobody said that it can't be reached")
        mac[\.isMute] = false
        mac[\.media] = [photo: here(.jpeg)]
        link.wake()
        await wait("asked again by itself") { one.state == .known(.here) }
    }

    @MainActor func testNoAnswerCanBeTriedAgain() async {
        let mac = FakeMac()
        mac[\.isMute] = true
        let link = await known(mac), one = link.media.item(PhoneMediaName(target: photo), in: chat)
        // (Muted, the Mac answers no ping either: the line would be given up first.)
        one.look()
        await wait("asked") { asks(mac, photo).count == 1 }
        mac[\.isMute] = false
        mac[\.media] = [photo: RemoteMedia(.offline)]
        await wait("offline") { one.state == .known(.offline) }
        mac[\.media] = [photo: here(.jpeg)]
        one.press()
        await wait("here") { one.state == .known(.here) }
        XCTAssertEqual(asks(mac, photo).last?.press, .again)
    }

    /// The agent wrote the file at the same path again.
    @MainActor func testANewAnswerShowsWhatTheFileIsByNow() async throws {
        let mac = FakeMac(), chart = "out/chart.png"
        mac[\.media] = [chart: here(.png), photo: here(.jpeg)]
        mac[\.data] = [chart: Data([1]), photo: Data([1])]
        let link = await known(mac), one = link.media.item(PhoneMediaName(target: chart), in: chat), kept = link.media.item(PhoneMediaName(target: photo), in: chat)
        for item in [one, kept] {
            item.comes(near: true, at: here)
            item.look()
        }
        await wait("first") { one.picture == Data([1]) && kept.picture != nil }
        let first = await one.whole(), before = asks(mac, photo).count
        (mac[\.data], mac[\.mark]) = ([chart: Data([2]), photo: Data([1])], "2")
        let version = one.version
        one.comes(near: true, at: UUID())
        try? await Task.sleep(for: .milliseconds(20))
        for item in [one, kept] { item.look() }
        await wait("second") { one.picture == Data([2]) }
        XCTAssertGreaterThan(one.version, version)
        XCTAssertEqual(asks(mac, photo).count, before, "what Aere keeps is never written again")
        let file = await one.whole(), second = try XCTUnwrap(file)
        XCTAssertNotEqual(second, first)
        XCTAssertEqual(try Data(contentsOf: second), Data([2]))
    }

    /// In a step and in the answer.
    @MainActor func testOneSeenAtTwoPlacesStaysWhileOneOfThemIsNear() async {
        let mac = FakeMac(), step = UUID()
        mac[\.media] = [shop: RemoteMedia(.asks)]
        mac[\.pressed] = [shop: here(.png)]
        mac[\.data] = [shop: Data([1])]
        let link = await known(mac), one = link.media.item(PhoneMediaName(target: shop), in: chat)
        one.look()
        one.comes(near: true, at: here)
        one.comes(near: true, at: step)
        one.comes(near: false, at: step)
        await wait("asks") { one.state == .known(.asks) }
        one.press()
        await wait("shown") { one.picture != nil }
    }

    @MainActor func testSlowOnesHoldUpNeitherAnotherChatNorAPress() async {
        let mac = FakeMac()
        let link = await known(mac)
        mac[\.isMute] = true
        for number in 0..<12 { link.media.item(PhoneMediaName(target: "https://slow.example/\(number).png"), in: chat).look() }
        await wait("asked") { mac.requests.filter { if case .media = $0 { true } else { false } }.count == 10 }
        link.unwatch(chat)
        mac[\.isMute] = false
        mac[\.media] = [photo: here(.jpeg)]
        link.watch(chat)
        await wait("chat") { link.chats[chat] != nil }
        let one = link.media.item(PhoneMediaName(target: photo), in: chat)
        one.look()
        await wait("here") { one.state == .known(.here) }
    }

    @MainActor func testOneThatDoesntComeSaysSo() async {
        let mac = FakeMac()
        mac[\.media] = [photo: here(.jpeg)]
        let link = await known(mac), one = link.media.item(PhoneMediaName(target: photo), in: chat)
        mac[\.data] = [:]
        one.comes(near: true, at: here)
        one.look()
        await wait("said") { one.state == .known(.offline) }
        mac[\.data] = [photo: Data([1])]
        one.press()
        await wait("shown") { one.picture == Data([1]) }
        one.gaveUp()
        XCTAssertEqual(one.state, .known(.offline), "it can't be drawn")
        XCTAssertNil(one.picture)
    }

    @MainActor func testPlayPressedAgainAfterAStopStillPlays() async {
        let mac = FakeMac(), clip = "https://a.example/clip.mp4"
        mac[\.media] = [clip: RemoteMedia(.web, type: .mp4)]
        let link = await known(mac), one = link.media.item(PhoneMediaName(target: clip), in: chat)
        one.look()
        await wait("web") { one.state == .known(.web) }
        var pressed = RemoteMedia(.web, type: .mp4)
        pressed.address = clip
        mac[\.pressed] = [clip: pressed]
        async let first = one.source()
        await Task.yield()
        one.stop()
        let again = await one.source(), before = await first
        XCTAssertEqual(again?.absoluteString, clip)
        XCTAssertEqual(before, again)
        XCTAssertEqual(asks(mac, clip).filter { $0.press == .show }.count, 1)
    }

    @MainActor func testTheFileThatPlaysIsNotTheOneThatGoes() async throws {
        let mac = FakeMac(), names = (0..<8).map { "aere-media:\($0).mp3" }
        mac[\.media] = Dictionary(uniqueKeysWithValues: names.map { ($0, here(.mp3, nil, nil)) })
        mac[\.data] = Dictionary(uniqueKeysWithValues: names.map { ($0, Data([1])) })
        let link = await known(mac)
        var files: [URL] = []
        for name in names {
            let one = link.media.item(PhoneMediaName(target: name), in: chat)
            one.look()
            await wait("here") { one.state == .known(.here) }
            let file = await one.whole()
            files.append(try XCTUnwrap(file))
            if files.count == 1 { one.holds(true, at: here) }
        }
        XCTAssertEqual(files.map { FileManager.default.fileExists(atPath: $0.path) }, [true, false, false, true, true, true, true, true])
    }

    /// Every state, and from each to the next, against the pretend Mac's chat for trying them out.
    @MainActor func testEveryKindEndsWhereItShould() async throws {
        let macs = PhoneDemo.macs(everyKind: true), link = macs.links[0]
        macs.wake()
        await wait("chats") { link.plainChats?.isEmpty == false }
        let id = try XCTUnwrap(link.plainChats?.first).id
        link.watch(id)
        await wait("chat") { link.chats[id] != nil }
        func names() -> [PhoneMediaName] {
            var names: [PhoneMediaName] = []
            for entry in link.chats[id]?.entries ?? [] {
                for name in entry.media ?? [] { names.append(PhoneMediaName(name)) }
                for tool in entry.activity?.tools ?? [] { for name in tool.media ?? [] { names.append(PhoneMediaName(name)) } }
                guard entry.kind == "agent" else { continue }
                for block in PhoneBlock.read(entry.text, isStreaming: entry.isStreaming ?? false, findsMedia: true) { if case .media(let some) = block { names += some } }
            }
            return names
        }
        func item(_ target: String) -> PhoneMediaItem { link.media.item(PhoneMediaName(target: target), in: id) }
        let all = names()
        XCTAssertGreaterThan(all.count, 25)
        for name in all {
            let one = link.media.item(name, in: id)
            one.comes(near: true, at: here)
            one.look()
        }
        let ends: [(String, RemoteMedia.State)] = [
            ("aere-file:tall", .here), ("aere-media:step.png", .here), ("https://late.example/4.png", .here), ("aere-media:ball.gif", .here), ("https://asks.example/k.png", .asks),
            ("https://offline.example/a.png", .offline), ("https://gone.example/a.png", .missing), ("/tmp/gone.png", .missing), ("~/Documents/plan.png", .asks), ("https://page.example/", .link),
            ("aere-media:tone.wav", .here), ("https://web.example/song.mp3", .web), ("https://web.example/film.mp4", .web), ("aere-media:broken.mp4", .here),
        ]
        await wait("all of them") { ends.allSatisfy { item($0.0).state == .known($0.1) } }
        XCTAssertEqual(item("https://never.example/a.png").state, .looking)
        XCTAssertTrue(item("aere-media:ball.gif").moves)
        // One press shows both of that website, in the step and in the answer.
        item("https://asks.example/k.png").press()
        await wait("both") { item("https://asks.example/k.png").picture != nil && item("https://asks.example/2.png").picture != nil }
        XCTAssertEqual(item("https://pictures.a-very-long-name-of-a-website.example/3.png").state, .known(.asks))
        item("~/Documents/plan.png").press()
        await wait("only there") { item("~/Documents/plan.png").state == .known(.there) }
        item("https://offline.example/a.png").press()
        await wait("still offline") { !item("https://offline.example/a.png").isWaiting }
        item("https://offline.example/a.png").press()
        await wait("back") { item("https://offline.example/a.png").picture != nil }
        let address = await item("https://web.example/film.mp4").source()
        XCTAssertEqual(address?.absoluteString, "https://web.example/film.mp4")
        let sound = await item("aere-media:tone.wav").whole(), file = try XCTUnwrap(sound)
        XCTAssertEqual(AgentMediaType.sniffed(try Data(contentsOf: file)), .wav)

        // An answer is written: no picture before its address is whole, and the file it names again is the new one.
        await wait("chart") { item("out/chart.png").picture != nil }
        let before = item("out/chart.png").picture
        try? await Task.sleep(for: .seconds(1))
        link.send("Again", project: RemoteWire.noProject, chat: id)
        await wait("written") { link.chats[id]?.entries.last?.text.hasSuffix("all.") == true }
        XCTAssertTrue(names().suffix(2).map(\.target) == ["out/chart.png", "https://late.example/new1.png"], "\(names().suffix(2))")
        item("out/chart.png").look()
        await wait("new chart") { item("out/chart.png").picture != before }
    }

    @MainActor func testTheMacToLookAroundWithHasPictures() async throws {
        let macs = PhoneDemo.macs(), link = macs.links[0]
        macs.wake()
        await wait("chats") { link.plainChats?.isEmpty == false }
        let trip = try XCTUnwrap(link.plainChats?.first { $0.title.contains("Porto") }).id
        link.watch(trip)
        await wait("chat") { link.chats[trip] != nil }
        let text = try XCTUnwrap(link.chats[trip]?.entries.last?.text)
        let names = PhoneBlock.read(text, findsMedia: true).flatMap { if case .media(let some) = $0 { some } else { [PhoneMediaName]() } }
        XCTAssertEqual(names.map(\.name), ["The bridge", "The museum\u{2019}s garden"])
        let items = names.map { link.media.item($0, in: trip) }
        items.forEach { $0.comes(near: true, at: here); $0.look() }
        await wait("the first") { items[0].picture != nil }
        await wait("the second waits") { items[1].state == .known(.asks) }
        items[1].press()
        await wait("the second") { items[1].picture != nil }
        XCTAssertEqual(AgentMediaType.sniffed(try XCTUnwrap(items[1].picture)), .png)
    }

    func testNothingHalfWrittenIsSeenWhileAnAnswerStreams() {
        for text in ["Look: ![The c", "Look: ![The chart](out/ch", "Look: ![one](https://late.exam"] {
            guard case .paragraph(let shown)? = PhoneBlock.read(text, isStreaming: true, findsMedia: true).first else { return XCTFail(text) }
            XCTAssertEqual(shown.trimmingCharacters(in: .whitespaces), "Look:", text)
        }
        XCTAssertEqual(PhoneBlock.read("**bold", isStreaming: true), [.paragraph("**bold**")])
        XCTAssertEqual(PhoneBlock.read("**bold"), [.paragraph("**bold")])
    }

    func testWhatIsCopiedHasNoAddressOnlyTheChatKnows() {
        XCTAssertEqual(PhoneText.shared("Here it is ![](<aere-media:3fa.png>)"), "Here it is")
        XCTAssertEqual(PhoneText.shared("![A boat](data:image/png;base64,AAAA) and **more**"), "A boat and **more**")
        XCTAssertEqual(PhoneText.shared("[![A boat](aere-media:1.png)](https://a.example/)"), "[A boat](https://a.example/)")
        for text in ["![A boat](https://a.example/1.png)", "```\n![x](aere-media:1.png)\n```", "No picture", "![half", "![A boat](out/boat.png)"] { XCTAssertEqual(PhoneText.shared(text), text) }
    }

    /// Its Mac says the earlier id is gone, and a moment later has all of it under the new one.
    @MainActor func testAPictureStaysWhereAnotherAgentGoesOn() async {
        let mac = FakeMac(), bytes = Data(repeating: 1, count: 900), name = PhoneMediaName(target: photo)
        mac[\.media] = [photo: here(.jpeg)]
        mac[\.data] = [photo: bytes]
        mac[\.switchesAgents] = true
        let link = await known(mac), one = link.media.item(name, in: chat)
        one.look()
        one.comes(near: true, at: here)
        await wait("picture") { one.picture != nil }
        let version = one.version, next = link.startChat(agent: "codex", text: "Go on", goesOnFrom: chat)
        link.watch(next)
        mac.send(.gone(chat: chat))
        await wait("gone") { link.chats[chat] == nil }
        XCTAssertTrue(link.media.item(name, in: chat) === one)
        var there = RemoteChat(id: next, project: RemoteWire.noProject, revision: 1, state: RemoteChatState(title: "Shop", agent: "codex", agentName: "Codex"),
                               entries: [RemoteEntry(id: 1, kind: "agent", text: "![a](\(photo))")])
        there.sizes = [photo: [640, 480]]
        mac.send(.chat(there))
        await wait("it goes on") { link.chats[next] != nil }
        link.unwatch(chat)
        XCTAssertTrue(link.media.item(name, in: next) === one)
        XCTAssertEqual(one.picture, bytes)
        XCTAssertEqual(one.version, version, "it isn't drawn anew")
        XCTAssertEqual(one.chat, next)
    }

    /// That Mac went back to the agent before: the earlier id is the chat's again.
    @MainActor func testPicturesComeAgainWhereTheAgentBeforeIsBack() async {
        let mac = FakeMac(), name = PhoneMediaName(target: photo)
        mac[\.media] = [photo: here(.jpeg)]
        mac[\.data] = [photo: Data(repeating: 1, count: 900)]
        let link = await known(mac), old = link.chats[chat], next = link.startChat(agent: "codex", text: "Go on", goesOnFrom: chat)
        link.watch(next)
        mac.send(.gone(chat: chat))
        await wait("gone") { link.chats[chat] == nil }
        // What nobody could say yet isn't an error: its Mac hasn't got the new one.
        let early = link.media.item(name, in: next)
        early.look()
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(early.state, .looking)
        if let old { mac.send(.chat(old)) }
        await wait("back") { link.chats[chat] != nil }
        let one = link.media.item(name, in: chat)
        XCTAssertEqual(one.chat, chat)
        one.look()
        one.comes(near: true, at: here)
        await wait("picture") { one.picture != nil }
    }

    /// An older Aere there: a chat of its own beside the earlier one.
    @MainActor func testTheEarlierChatKeepsItsPicturesWhereItStays() async {
        let mac = FakeMac(), name = PhoneMediaName(target: photo)
        mac[\.media] = [photo: here(.jpeg)]
        let link = await known(mac), one = link.media.item(name, in: chat), next = link.startChat(agent: "codex", text: "Go on", goesOnFrom: chat)
        link.watch(next)
        var state = RemoteChatState(title: "Shop", agent: "codex", agentName: "Codex")
        state.earlier = chat
        mac.send(.chat(RemoteChat(id: next, project: RemoteWire.noProject, revision: 1, state: state, entries: [RemoteEntry(id: 1, kind: "agent", text: "![a](\(photo))")])))
        await wait("it is there") { link.chats[next] != nil }
        XCTAssertTrue(link.media.item(name, in: chat) === one)
        XCTAssertFalse(link.media.item(name, in: next) === one)
    }

    @MainActor func testADeletedChatLeavesNothingOfItsPictures() async throws {
        let mac = FakeMac(), sound = "aere-media:s.mp3"
        mac[\.media] = [sound: here(.mp3, nil, nil, bytes: 4_000)]
        mac[\.data] = [sound: Data(repeating: 1, count: 4_000)]
        let link = await known(mac), name = PhoneMediaName(target: sound), one = link.media.item(name, in: chat)
        one.look()
        await wait("here") { one.state == .known(.here) }
        let came = await one.whole(), file = try XCTUnwrap(came)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        link.media.forget(UUID())
        XCTAssertTrue(link.media.item(name, in: chat) === one, "another chat was deleted")
        let problem = await link.edit(chat, .delete)
        XCTAssertNil(problem)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertFalse(link.media.item(name, in: chat) === one)
    }
}

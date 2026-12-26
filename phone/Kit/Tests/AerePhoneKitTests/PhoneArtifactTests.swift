import AereAgentKit
import AereAlertKit
@testable import AerePhoneKit
import Foundation
import XCTest

/// What the agents made (docs/features/artifacts.md, "On the iPhone").
final class PhoneArtifactTests: XCTestCase {
    private let chat = UUID(), project = UUID(), plan = UUID()

    @MainActor private func wait(_ what: String, _ isSo: () -> Bool, line: UInt = #line) async {
        let end = Date().addingTimeInterval(5)
        while !isSo() {
            guard Date() < end else { return XCTFail("never: \(what)", line: line) }
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    private func made(_ version: Int, _ title: String = "Garden plan") -> RemoteArtifact {
        var one = RemoteArtifact(.here)
        (one.title, one.kind, one.version, one.view, one.file, one.isAlone) = (title, "page", version, "index.html", "index.html", true)
        return one
    }

    /// The phone looks at the chat.
    @MainActor private func known(_ mac: FakeMac) async -> PhoneLink {
        let me = RemoteIdentity(), key = RemoteSSHKey(), kept = PhoneMac(mac.link), keys = InMemoryPhoneKeys()
        _ = keys.save(me.secret, as: "identity")
        _ = keys.save(key.secret, as: kept.keyName)
        mac[\.keys] = [key.publicLine]
        mac[\.allowed] = [me.id]
        mac[\.chats] = [chat: RemoteChat(id: chat, project: project, revision: 1, state: RemoteChatState(title: "Garden", agent: "claude", agentName: "Claude Code"), entries: [])]
        mac[\.showsArtifacts] = true
        let link = PhoneLink(kept, world: mac.world(keys))
        link.wake()
        link.watch(chat)
        await wait("chat") { link.chats[chat] != nil && link.showsArtifacts }
        return link
    }

    private func asks(_ mac: FakeMac) -> [RemoteArtifactAsk] { mac.requests.compactMap { if case .artifact(_, chat, let ask) = $0 { ask } else { nil } } }

    func testTheLine() throws {
        let ask = RemoteRequest.artifact(id: "1", chat: chat, RemoteArtifactAsk(plan, part: .init(version: 2, file: "a b/ü.png", from: 7)))
        XCTAssertEqual(RemoteWire.read(RemoteRequest.self, from: RemoteWire.line(ask)), ask)
        XCTAssertNil(ask.pressID, "never sent again by itself")
        var one = made(2)
        one.part = .init(from: 0, total: 3, type: "text/html", data: Data([1, 2, 255]))
        for event in [RemoteEvent.artifact(id: "1", one), .artifactChanged(plan)] {
            XCTAssertEqual(RemoteWire.read(RemoteNumbered.self, from: RemoteWire.line(RemoteNumbered(n: 1, event: event)))?.event, event)
        }
    }

    /// Both apps hold a view to these.
    func testTheRules() throws {
        let sites = Set(ArtifactRules.csp.split { " ;".contains($0) }.filter { $0.hasPrefix("https://") }.map { String($0.dropFirst(8)) })
        XCTAssertEqual(sites, Set(ArtifactRules.libraries))
        let url = try XCTUnwrap(ArtifactRules.url(plan, version: 3, file: "img/a b#1.png"))
        XCTAssertEqual(url.host, "\(plan.uuidString.lowercased())-v3")
        XCTAssertEqual(url.path, "/img/a b#1.png")
        XCTAssertEqual(ArtifactRules.headers(type: "text/html", bytes: 5)["Content-Security-Policy"], ArtifactRules.csp)
        // Where a link leads, whatever it is made to look like.
        let mask = try XCTUnwrap(URL(string: "https://bank.example:\(String(repeating: "a", count: 400))@evil.example/x")), bare = try XCTUnwrap(PhoneText.withoutName(mask))
        XCTAssertEqual(bare.absoluteString, "https://evil.example/x")
        XCTAssertEqual(PhoneText.site(bare), "Open evil.example?")
        let long = try XCTUnwrap(URL(string: "https://evil.example/" + String(repeating: "a", count: 400)))
        XCTAssertTrue(PhoneText.address(long).count == 301 && PhoneText.address(long).hasSuffix("\u{2026}"))
        XCTAssertEqual(PhoneText.withoutName(try XCTUnwrap(URL(string: "mailto:a@b.example")))?.absoluteString, "mailto:a@b.example")
        // WebKit reads the rules as JSON: everything is blocked, and then the libraries aren't.
        let rules = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(ArtifactRules.siteRules.utf8)) as? [[String: [String: String]]])
        XCTAssertEqual(rules.map { $0["action"]?["type"] }, ["block", "block"] + ArtifactRules.libraries.map { _ in "ignore-previous-rules" })
        XCTAssertEqual(rules[2]["trigger"]?["url-filter"], #"^https://cdn\.jsdelivr\.net/"#)
        for good in ["https://a.example", "mailto:a@b.example"] { XCTAssertTrue(ArtifactRules.opensOutside(try XCTUnwrap(URL(string: good))), good) }
        for bad in ["javascript:x()", "file:///etc/passwd", "tel:112", "https:", "aere-artifact://x/y"] { XCTAssertFalse(URL(string: bad).map(ArtifactRules.opensOutside) ?? false, bad) }
    }

    @MainActor func testACardFollowsTheArtifact() async {
        let mac = FakeMac()
        mac[\.artifacts] = [plan: made(1)]
        let link = await known(mac), one = link.artifacts.item(plan, in: chat)
        XCTAssertTrue(link.artifacts.item(plan, in: chat) === one)
        await one.look()
        XCTAssertEqual(one.about?.title, "Garden plan")
        XCTAssertEqual(asks(mac), [RemoteArtifactAsk(plan)])

        mac[\.artifacts] = [plan: made(2, "Garden")]
        mac.send(.artifactChanged(plan))
        await wait("the new version") { one.about?.version == 2 }
        XCTAssertEqual(one.about?.title, "Garden")

        mac[\.artifacts] = [plan: RemoteArtifact(.gone)]
        mac.send(.artifactChanged(plan))
        await wait("deleted") { one.isGone }
        XCTAssertEqual(one.about?.title, "Garden", "what it was")

        // Undone while the line was away.
        mac[\.artifacts] = [plan: made(2, "Garden")]
        mac.drop()
        await wait("back") { !one.isGone }

        mac[\.artifacts] = [:]
        await one.look()
        XCTAssertTrue(one.isSilent)
        XCTAssertFalse(one.isGone)
    }

    @MainActor func testItsFilesComeInPartsAndOnce() async {
        let mac = FakeMac(), page = Data((0..<2_500).map { UInt8(truncatingIfNeeded: $0) }), new = Data("new".utf8)
        mac[\.artifacts] = [plan: made(1)]
        mac[\.artifactFiles] = ["1/index.html": ("text/html", page), "2/index.html": ("text/html", new), "1/empty.css": ("text/css", Data()), "1/\(ArtifactRules.mermaidFile)": ("text/javascript", new)]
        let link = await known(mac), one = link.artifacts.item(plan, in: chat)
        let first = await one.file("index.html", version: 1)
        XCTAssertEqual(first?.data, page)
        XCTAssertEqual(first?.type, "text/html")
        XCTAssertEqual(asks(mac).compactMap(\.part?.from), [0, 1_000, 2_000])
        let again = await one.file("index.html", version: 1)
        XCTAssertEqual(again?.data, page)
        XCTAssertEqual(asks(mac).count, 3, "a version never changes")
        let other = await one.file("index.html", version: 2)
        XCTAssertEqual(other?.data, new)
        let empty = await one.file("empty.css", version: 1)
        XCTAssertEqual(empty?.data, Data())
        let none = await one.file("nothing.js", version: 1)
        XCTAssertNil(none)

        // The same one for all.
        _ = await one.file(ArtifactRules.mermaidFile, version: 1)
        let before = asks(mac).count
        let drawn = await link.artifacts.item(UUID(), in: chat).file(ArtifactRules.mermaidFile, version: 7)
        XCTAssertEqual(drawn?.data, new)
        XCTAssertEqual(asks(mac).count, before)

        link.unwatch(chat)
        XCTAssertFalse(link.artifacts.item(plan, in: chat) === one, "nothing is kept once nobody looks at the chat")
    }

    @MainActor func testAFileGoesOnWhenTheLineIsBack() async {
        let mac = FakeMac(), page = Data((0..<2_500).map { UInt8(truncatingIfNeeded: $0) })
        mac[\.artifactFiles] = ["1/index.html": ("text/html", page)]
        let link = await known(mac), one = link.artifacts.item(plan, in: chat)
        mac[\.isMute] = true
        let file = Task { await one.file("index.html", version: 1) }
        await wait("asked") { !asks(mac).isEmpty }
        mac[\.isMute] = false
        mac.drop()
        let whole = await file.value
        XCTAssertEqual(whole?.data, page)

        // Its page is closed while that Mac is away.
        mac[\.reachable] = false
        mac.drop()
        let left = Task { await one.file("other.html", version: 1) }
        await wait("away") { !link.isOn }
        left.cancel()
        let nothing = await left.value
        XCTAssertNil(nothing)
    }

    @MainActor func testNothingWaitsForAnAnswerThatDoesntCome() async {
        let mac = FakeMac(), link = await known(mac), one = link.artifacts.item(plan, in: chat)
        mac[\.isMute] = true
        let looks = Task { await one.look() }
        await wait("asked") { !asks(mac).isEmpty }
        link.unwatch(chat)
        await looks.value
        XCTAssertTrue(one.isSilent)
    }

    func testTheNameOfASharedOne() {
        XCTAssertEqual(PhoneArtifacts.fileName("Garden: plan / 2", "pdf"), "Garden  plan   2.pdf")
        XCTAssertEqual(PhoneArtifacts.fileName("../..", "md"), "Artifact.md")
        XCTAssertEqual(PhoneArtifacts.fileName(String(repeating: "a", count: 300), "html").count, 85)
    }

    func testThePretendMacHasOne() throws {
        let card = try XCTUnwrap(RemoteCard(PhoneDemoArtifact.card(4)))
        guard case .artifact(let one) = card.kind else { return XCTFail("\(card)") }
        XCTAssertEqual(one, .init(state: "saved", artifact: PhoneDemoArtifact.id, title: "Porto in two days", kind: "page"))
        let about = PhoneDemoArtifact.answer(RemoteArtifactAsk(PhoneDemoArtifact.id))
        let page = PhoneDemoArtifact.answer(RemoteArtifactAsk(PhoneDemoArtifact.id, part: .init(version: try XCTUnwrap(about.version), file: try XCTUnwrap(about.view))))
        XCTAssertEqual(page.part?.total, page.part?.data.count)
        XCTAssertLessThan(page.part?.total ?? .max, RemoteWire.maxPartBytes)
        XCTAssertEqual(PhoneDemoArtifact.answer(RemoteArtifactAsk(PhoneDemoArtifact.id, part: .init(version: 1, file: "other.html"))).state, .missing)
    }
}

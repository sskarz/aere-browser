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

    private func made(_ version: Int, _ title: String = "Garden plan", picture: Data? = nil) -> RemoteArtifact {
        var one = RemoteArtifact(.here)
        (one.title, one.kind, one.version, one.view, one.file, one.isAlone, one.picture) = (title, "page", version, "index.html", "index.html", true, picture)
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
        for event in [RemoteEvent.artifact(id: "1", one), .artifactChanged(plan), .artifacts(project: project, [item(plan, "Garden")])] {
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

    @MainActor func testTheHostsOwnRuntimeFilesAreFetchedAgainAfterReconnect() async {
        let mac = FakeMac(), page = Data("page".utf8), old = Data("old runtime".utf8), new = Data("new runtime".utf8)
        mac[\.artifacts] = [plan: made(1)]
        mac[\.artifactFiles] = ["1/index.html": ("text/html", page), "1/\(ArtifactRules.viewFile)": ("text/html", old)]
        let link = await known(mac), one = link.artifacts.item(plan, in: chat)
        let first = await one.file(ArtifactRules.viewFile, version: 1)
        XCTAssertEqual(first?.data, old)
        _ = await one.file(ArtifactRules.viewFile, version: 1)
        _ = await one.file("index.html", version: 1)
        XCTAssertEqual(asks(mac).filter { $0.part?.file == ArtifactRules.viewFile }.compactMap(\.part?.from), [0], "cached while the host stays the same")

        // That Mac updated and came back: its own files are asked for again, the artifact's files stay cached.
        mac[\.artifactFiles] = ["1/index.html": ("text/html", page), "1/\(ArtifactRules.viewFile)": ("text/html", new)]
        mac[\.reachable] = false
        mac.drop()
        await wait("away") { !link.isOn }
        mac[\.reachable] = true
        link.wake()
        await wait("back") { link.isOn }
        let refreshed = await one.file(ArtifactRules.viewFile, version: 1)
        XCTAssertEqual(refreshed?.data, new)
        let pageAsks = asks(mac).filter { $0.part?.file == "index.html" }.count
        let keptPage = await one.file("index.html", version: 1)
        XCTAssertEqual(keptPage?.data, page)
        XCTAssertEqual(asks(mac).filter { $0.part?.file == "index.html" }.count, pageAsks)
    }

    @MainActor func testAnInFlightOwnRuntimeFileRestartsWhenTheHostUpdates() async {
        let mac = FakeMac(), old = Data((0..<2_500).map { UInt8(truncatingIfNeeded: $0) }), new = Data((0..<2_500).map { UInt8(truncatingIfNeeded: $0 &+ 7) })
        mac[\.artifacts] = [plan: made(1)]
        mac[\.artifactFiles] = ["1/\(ArtifactRules.mermaidFile)": ("text/javascript", old)]
        mac[\.artifactPartLimit] = 1
        let link = await known(mac), one = link.artifacts.item(plan, in: chat)
        let fetching = Task { await one.file(ArtifactRules.mermaidFile, version: 1) }
        await wait("second chunk asked") { asks(mac).compactMap(\.part?.from) == [0, 1_000] }

        // The host updated while the second chunk was on its way: the restart must not mix old and new bytes.
        mac[\.artifactFiles] = ["1/\(ArtifactRules.mermaidFile)": ("text/javascript", new)]
        mac[\.artifactPartLimit] = Int.max
        mac.drop()
        await wait("away") { !link.isOn }
        link.wake()
        await wait("back") { link.isOn }
        let whole = await fetching.value
        XCTAssertEqual(whole?.data, new)
        let cachedAsks = asks(mac).count
        let again = await one.file(ArtifactRules.mermaidFile, version: 1)
        XCTAssertEqual(again?.data, new)
        XCTAssertEqual(asks(mac).count, cachedAsks, "the new host's bytes are cached")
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

    // MARK: A project's list

    private func item(_ id: UUID, _ title: String, version: Int = 1, picture: Int = 0) -> RemoteArtifactItem {
        RemoteArtifactItem(id: id, number: 1, title: title, kind: "page", version: version, by: "t3", chat: chat, changed: Date(timeIntervalSince1970: 1_000), picture: picture)
    }

    @MainActor func testAProjectsListAndWhatIsInIt() async {
        let mac = FakeMac(), other = UUID(), page = Data("<h1>Hi</h1>".utf8)
        mac[\.projects] = [RemoteProject(id: project, name: "Garden", folderLine: "", needsYou: 0, coordinator: nil, threads: [])]
        mac[\.listsArtifacts] = true
        mac[\.artifacts] = [plan: made(1), other: made(1, "Trip")]
        mac[\.artifactFiles] = ["1/index.html": ("text/html", page)]
        let link = await known(mac)
        XCTAssertTrue(link.listsArtifacts)
        XCTAssertEqual(link.artifacts(of: project), [])
        mac.send(.artifacts(project: project, [item(plan, "Garden plan")]))
        mac.send(.artifacts(project: RemoteWire.noProject, [item(other, "Trip")]))
        await wait("the lists") { link.artifacts(of: project).count == 1 && link.artifacts(of: RemoteWire.noProject).count == 1 }
        XCTAssertEqual(link.kept.artifacts?[project.uuidString]?.count, 1, "there while that Mac is away")

        // Nobody looks at the chat that made it.
        link.unwatch(chat)
        let one = link.artifacts.item(plan, in: project), trip = link.artifacts.item(other, in: RemoteWire.noProject)
        await one.look()
        XCTAssertEqual(one.about?.title, "Garden plan")
        let file = await one.file("index.html", version: 1)
        XCTAssertEqual(file?.data, page)
        await trip.look()
        XCTAssertEqual(trip.about?.title, "Trip")
        let stranger = link.artifacts.item(plan, in: UUID())
        await stranger.look()
        XCTAssertTrue(stranger.isSilent, "neither a project nor a chat on screen")

        // Only what changed is asked for again.
        let asked = mac.requests.count
        mac[\.artifacts] = [plan: made(2, "Garden"), other: made(1, "Trip")]
        mac.send(.artifacts(project: project, [item(plan, "Garden", version: 2)]))
        await wait("the new version") { one.about?.version == 2 }
        mac.send(.artifacts(project: project, [item(plan, "Garden", version: 2)]))
        mac[\.artifacts] = [other: made(1, "Trip"), plan: RemoteArtifact(.gone)]
        mac.send(.artifacts(project: project, []))
        await wait("deleted") { one.isGone }
        XCTAssertEqual(mac.requests.dropFirst(asked).filter { if case .artifact = $0 { true } else { false } }.count, 2)
        XCTAssertFalse(trip.isGone)
    }

    @MainActor func testRenamedAndDeletedFromHere() async {
        let mac = FakeMac(), other = UUID()
        mac[\.projects] = [RemoteProject(id: project, name: "Garden", folderLine: "", needsYou: 0, coordinator: nil, threads: [])]
        mac[\.listsArtifacts] = true
        let link = await known(mac)
        mac.send(.artifacts(project: project, [item(plan, "Garden plan"), item(other, "Trip")]))
        await wait("the list") { link.artifacts(of: project).count == 2 }
        XCTAssertTrue(link.mayEditArtifacts(of: project))
        XCTAssertFalse(link.mayEditArtifacts(of: UUID()))
        func names() -> [String] { link.artifacts(of: project).map(\.title) }

        mac[\.refusal] = "Not now."
        let first = Task { await link.edit(artifact: plan, of: project, .rename("  Beds\nand paths ")) }
        await wait("at once, or refused by now") { names().first != "Garden plan" || mac.requests.contains { if case .artifactEdit = $0 { true } else { false } } }
        let problem = await first.value
        XCTAssertEqual(problem, "Not now.")
        XCTAssertEqual(names(), ["Garden plan", "Trip"], "as before")

        let empty = await link.edit(artifact: plan, of: project, .rename("  "))
        XCTAssertNil(empty)
        mac[\.answersPresses] = false
        let second = Task { await link.edit(artifact: other, of: project, .delete) }
        await wait("gone at once") { names() == ["Garden plan"] }
        second.cancel()
        let edits = mac.requests.compactMap { if case .artifactEdit(_, project, let id, let edit) = $0 { "\(id == plan ? "plan" : "trip") \(edit)" } else { nil } }
        XCTAssertEqual(edits, ["plan rename(\"Beds and paths\")", "trip delete"])
    }

    @MainActor func testAnOlderAereListsNone() async {
        let mac = FakeMac()
        let link = await known(mac)
        XCTAssertFalse(link.listsArtifacts)
        mac.send(.artifacts(project: project, [item(plan, "Garden plan")]))
        mac.send(.artifactChanged(plan))
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(link.artifacts(of: project), [])
    }

    @MainActor func testOfALongListOnlyWhatWasSeenLastStays() async {
        let mac = FakeMac(), ids = (0..<PhoneArtifacts.mostSeen + 1).map { _ in UUID() }
        mac[\.projects] = [RemoteProject(id: project, name: "Garden", folderLine: "", needsYou: 0, coordinator: nil, threads: [])]
        mac[\.listsArtifacts] = true
        let link = await known(mac)
        mac.send(.artifacts(project: project, ids.map { item($0, "One") }))
        await wait("the list") { link.artifacts(of: project).count == ids.count }
        let first = link.artifacts.item(ids[0], in: project), second = link.artifacts.item(ids[1], in: project)
        XCTAssertTrue(link.artifacts.item(ids[0], in: project) === first, "seen again: it goes to the end")
        for id in ids.dropFirst(2) { _ = link.artifacts.item(id, in: project) }
        XCTAssertTrue(link.artifacts.item(ids[0], in: project) === first)
        XCTAssertFalse(link.artifacts.item(ids[1], in: project) === second)
    }

    func testThePretendMacHasSome() throws {
        let card = try XCTUnwrap(RemoteCard(PhoneDemoArtifact.card(4)))
        guard case .artifact(let one) = card.kind else { return XCTFail("\(card)") }
        XCTAssertEqual(one, .init(state: "saved", artifact: PhoneDemoArtifact.id, title: "Porto in two days", kind: "page"))
        let all = PhoneDemoArtifact.all(chat: chat, project: project, threads: (UUID(), UUID()))
        XCTAssertEqual(all.filter { $0.project == project }.count, 2)
        for one in all {
            let id = one.item.id, about = PhoneDemoArtifact.answer(RemoteArtifactAsk(id), one)
            let page = PhoneDemoArtifact.answer(RemoteArtifactAsk(id, part: .init(version: try XCTUnwrap(about.version), file: try XCTUnwrap(about.view))), one)
            XCTAssertEqual(page.part?.total, page.part?.data.count)
            XCTAssertLessThan(page.part?.total ?? .max, RemoteWire.maxPartBytes)
            XCTAssertLessThan(about.picture?.count ?? 0, 60_000)
            XCTAssertEqual(PhoneDemoArtifact.answer(RemoteArtifactAsk(id, part: .init(version: 1, file: "other.html")), one).state, .missing)
        }
        XCTAssertEqual(PhoneDemoArtifact.answer(RemoteArtifactAsk(PhoneDemoArtifact.id), nil).state, .gone)
    }

    @MainActor func testThumbnailsClearOnZeroStampAndRefreshOnNewStamp() async {
        let mac = FakeMac(), v1PNG = Data("v1".utf8), v2PNG = Data("v2".utf8), v3PNG = Data("v3".utf8)
        mac[\.projects] = [RemoteProject(id: project, name: "Aere", folderLine: "", needsYou: 0, coordinator: nil, threads: [])]
        mac[\.listsArtifacts] = true
        mac[\.artifacts] = [plan: made(1, "Board", picture: v1PNG)]
        let link = await known(mac)
        mac.send(.artifacts(project: project, [item(plan, "Board", version: 1, picture: 7)]))
        await wait("list v1") { link.artifacts(of: project).first?.picture == 7 }

        let one = link.artifacts.item(plan, in: project)
        one.syncListItem(link.artifacts(of: project)[0])
        await one.look()
        XCTAssertEqual(one.about?.picture, v1PNG)
        XCTAssertEqual(one.pictureStamp, 7)

        // Mac clears the thumbnail when rebuilding v2: cached v1 image disappears immediately.
        mac[\.artifacts] = [plan: made(2, "Board", picture: nil)]
        mac.send(.artifacts(project: project, [item(plan, "Board", version: 2, picture: 0)]))
        await wait("cleared") { one.about?.picture == nil && one.pictureStamp == 0 && one.about?.version == 2 }

        // Mac finishes rendering v2 and pushes a new stamp: phone fetches and stores v2.
        mac[\.artifacts] = [plan: made(2, "Board", picture: v2PNG)]
        mac.send(.artifacts(project: project, [item(plan, "Board", version: 2, picture: 99)]))
        await wait("v2 thumb") { one.about?.picture == v2PNG && one.pictureStamp == 99 }

        // Direct stamp change (99 -> 123) drops stale v2 immediately even while the next reply is muted.
        mac[\.isMute] = true
        let beforeV3 = mac.requests.count
        mac[\.artifacts] = [plan: made(3, "Board", picture: v3PNG)]
        mac.send(.artifacts(project: project, [item(plan, "Board", version: 3, picture: 123)]))
        await wait("stale dropped") { one.about?.picture == nil && one.pictureStamp == 0 && mac.requests.count > beforeV3 }
        guard case .artifact(let v3AskID, _, _) = mac.requests.last else {
            return XCTFail("expected v3 artifact request")
        }
        mac[\.isMute] = false
        mac.send(.artifact(id: v3AskID, made(3, "Board", picture: v3PNG)))
        await wait("v3 thumb") { one.about?.picture == v3PNG && one.pictureStamp == 123 }

        // Stale in-flight reply arriving after list resets to 0 must never restore the old image or overwrite metadata.
        mac[\.artifacts] = [plan: made(4, "Board v4", picture: nil)]
        mac[\.isMute] = true
        let beforeStale = mac.requests.count
        let staleLook = Task { await one.look() }
        await wait("stale asked") { mac.requests.count > beforeStale }
        guard case .artifact(let staleAskID, _, _) = mac.requests.last else {
            return XCTFail("expected stale artifact request")
        }
        one.syncListItem(item(plan, "Board v4", version: 4, picture: 0))
        XCTAssertNil(one.about?.picture)
        XCTAssertEqual(one.pictureStamp, 0)
        mac[\.isMute] = false
        mac.send(.artifact(id: staleAskID, made(3, "Stale Board v3", picture: v3PNG)))
        await staleLook.value
        XCTAssertNil(one.about?.picture)
        XCTAssertEqual(one.pictureStamp, 0)
        XCTAssertEqual(one.about?.title, "Board v4", "stale reply must not overwrite newer metadata")
        XCTAssertEqual(one.about?.version, 4)
    }
}

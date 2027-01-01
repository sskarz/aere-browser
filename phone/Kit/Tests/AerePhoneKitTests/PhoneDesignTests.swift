import AereAgentKit
import AereAlertKit
@testable import AerePhoneKit
import Foundation
import XCTest

/// A design's canvas on the phone (docs/features/designs.md): what it says goes to the Mac, and what is stored there comes back into it.
@MainActor
final class PhoneDesignTests: XCTestCase {
    private let project = UUID(), sketch = UUID(), mac = FakeMac()
    private var kept: PhoneLink?
    private var said: [(name: String, state: [String: Any])] = []
    /// What the canvas does while it is given another state.
    private var onLoad: (() -> Void)?
    /// The person is in the middle of something.
    private var isHolding = false

    private func wait(_ what: String, _ isSo: () -> Bool, line: UInt = #line) async {
        let end = Date().addingTimeInterval(5)
        while !isSo() {
            guard Date() < end else { return XCTFail("never: \(what)", line: line) }
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    /// What is stored there now.
    private func stored(_ version: Int, _ stamp: String, change: UUID? = nil, design: String = "{}", comments: [RemoteDesignComment] = [], isWorking: Bool = false, kind: String = "design") {
        var one = RemoteArtifact(.here)
        (one.title, one.kind, one.version, one.view, one.file) = ("Shop", kind, version, ArtifactRules.canvasFile, "design.json")
        (one.stamp, one.change, one.comments, one.isWorking) = (stamp, change, comments, isWorking)
        mac[\.artifacts] = [sketch: one]
        let state = try! JSONEncoder().encode(RemoteDesignState(["design.json": Data(design.utf8), "home.html": Data("<h1>\(stamp)</h1>".utf8)]))
        mac[\.artifactFiles] = ["\(version)/\(ArtifactRules.designFile)": ("application/json", state)]
        mac[\.artifactStamp] = stamp
    }

    private func open(changesDesigns: Bool? = true) async -> (PhoneArtifact, PhoneDesign) {
        let me = RemoteIdentity(), key = RemoteSSHKey(), kept = PhoneMac(mac.link), keys = InMemoryPhoneKeys()
        _ = keys.save(me.secret, as: "identity")
        _ = keys.save(key.secret, as: kept.keyName)
        mac[\.keys] = [key.publicLine]
        mac[\.allowed] = [me.id]
        mac[\.projects] = [RemoteProject(id: project, name: "Shop", folderLine: "", needsYou: 0, coordinator: nil, threads: [])]
        (mac[\.showsArtifacts], mac[\.listsArtifacts], mac[\.changesDesigns]) = (true, true, changesDesigns)
        let link = PhoneLink(kept, world: mac.world(keys))
        self.kept = link
        link.wake()
        await wait("on") { link.isFresh && link.project(project) != nil }
        mac.send(.artifacts(project: project, [RemoteArtifactItem(id: sketch, number: 4, title: "Shop", kind: "design", version: 1, by: "t1", chat: UUID(), changed: Date(), picture: 0)]))
        await wait("the list") { link.artifacts(of: project).count == 1 }
        let one = link.artifacts.item(sketch, in: project)
        await one.look()
        let design = PhoneDesign(link, one, of: project, version: 1)
        design.call = { [unowned self] name, json, then in
            said.append((name, (try? JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed)) as? [String: Any] ?? ["": json]))
            if json.contains("\"files\"") { onLoad?() }
            then(!(isHolding && json.contains("\"files\"")))
        }
        design.begins(from: PhoneArtifactFile(data: Data(), type: "text/html", stamp: one.about?.stamp))
        design.hear(Data(#"{"ready":true,"design":"{}"}"#.utf8))
        return (one, design)
    }

    private var edits: [RemoteDesignEdit] { mac.requests.compactMap { if case .artifactEdit(_, _, _, .design(let edit)) = $0 { edit } else { nil } } }
    private var changes: [RemoteDesignEdit.Change] { edits.compactMap { if case .change(let change) = $0 { change } else { nil } } }
    private var loaded: [String] { said.compactMap { ($0.state["files"] as? [String: String])?["home.html"] } }

    func testTheCanvasIsToldWhatThePhoneKnows() async {
        stored(1, "a", comments: [RemoteDesignComment(id: UUID(), number: 1, state: "sent", text: "Bigger", frame: "home")])
        let (one, design) = await open()
        let all = said.reduce(into: [String: Any]()) { $0.merge($1.state) { $1 } }
        XCTAssertEqual(all["isPhone"] as? Bool, true)
        XCTAssertEqual(all["isStill"] as? Bool, false)
        XCTAssertEqual(all["canEdit"] as? Bool, true)
        XCTAssertEqual((all["comments"] as? [[String: Any]])?.first?["text"] as? String, "Bigger")
        XCTAssertEqual(loaded, [], "its page has it")
        // Nothing new: nothing is said.
        let count = said.count
        await one.look()
        design.follow()
        XCTAssertEqual(said.count, count)
    }

    func testOwnChangesAreSavedOneAfterTheOtherAndTheCanvasStays() async {
        stored(1, "a")
        let (one, design) = await open()
        mac[\.onDesign] = { edit, one in
            guard case .change(let change) = edit else { return one }
            var one = one
            (one.version, one.stamp, one.change) = (2, "own \(change.steps)", change.id)
            return one
        }
        design.hear(Data(#"{"changed":{"design":"{\"a\":1}","files":{"home.html":"<p>1</p>","../x":"no"},"steps":1}}"#.utf8))
        XCTAssertTrue(design.isSaving)
        design.hear(Data(#"{"changed":{"design":"{\"a\":2}","files":{"home.html":"<p>2</p>","old.html":null},"steps":1}}"#.utf8))
        design.hear(Data(#"{"changed":{"design":"{\"a\":3}","files":{},"steps":1}}"#.utf8))
        await design.settled()
        XCTAssertEqual(changes.map(\.design), [#"{"a":1}"#, #"{"a":3}"#], "what came meanwhile goes together")
        XCTAssertEqual(changes.map(\.files), [["home.html": "<p>1</p>"], ["home.html": "<p>2</p>"]])
        XCTAssertEqual(changes.map(\.gone), [[], ["old.html"]])
        XCTAssertEqual(changes.map(\.steps), [1, 2])
        XCTAssertEqual(changes.map(\.on), ["a", "own 1"])
        XCTAssertEqual(changes.map(\.base), ["{}", #"{"a":1}"#])
        XCTAssertEqual(one.about?.stamp, "own 2")
        XCTAssertEqual(design.version, 2)
        XCTAssertEqual(loaded, [])
    }

    /// A doc's page talks the same way: its Markdown stands where a design has its design.json, and what is stored comes as the page's blocks too.
    func testADocIsTypedInAndAskedAbout() async throws {
        stored(1, "a", kind: "doc")
        let (one, design) = await open()
        design.hear(Data(##"{"changed":{"design":"# Mine","files":{},"steps":1}}"##.utf8))
        await design.settled()
        XCTAssertEqual(changes.map(\.design), ["# Mine"])
        design.hear(Data(#"{"ask":{"name":"“Mine”","kind":"words","words":"Mine","file":"doc.md","text":"Say it shorter"}}"#.utf8))
        await wait("asked") { edits.count == 2 }
        XCTAssertEqual(edits.last, .say("Say it shorter", about: RemoteDesignPart(name: "“Mine”", file: "doc.md", kind: "words", words: "Mine")))
        stored(3, "c", kind: "doc")
        // What only a design's canvas says isn't heard from it.
        let before = edits.count
        for other in [#"{"fix":{"problem":"x"}}"#, #"{"comment":{"text":"x","name":"y"}}"#, #"{"play":{"frame":"a"}}"#] { design.hear(Data(other.utf8)) }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(edits.count, before)
        XCTAssertEqual(Set(RemoteDocMessages.only(["ready": true, "design": "", "fix": true, "play": 1]).keys), ["ready", "design"])
        mac[\.artifactFiles] = ["3/\(ArtifactRules.designFile)": ("application/json", try JSONEncoder().encode(RemoteDesignState(doc: "# Both", html: "<h1>Both</h1>")))]
        await one.look()
        design.follow()
        await wait("shown") { design.version == 3 }
        XCTAssertEqual(said.last { $0.state["html"] != nil }?.state["html"] as? String, "<h1>Both</h1>")
    }

    func testWhatAnAgentChangedComesOntoTheCanvas() async {
        stored(1, "a")
        let (one, design) = await open()
        // The person is in the middle of something: the canvas says it before it takes the new state.
        onLoad = { design.hear(Data(#"{"changed":{"design":"{\"mine\":1}","files":{},"steps":1}}"#.utf8)) }
        stored(2, "b", design: #"{"theirs":1}"#)
        await one.look()
        design.follow()
        await wait("shown") { loaded == ["<h1>b</h1>"] && design.version == 2 }
        await design.settled()
        XCTAssertEqual(changes.map(\.on), ["a"], "what it was made on: that Mac joins the two")
        XCTAssertEqual(changes.map(\.base), ["{}"])
        onLoad = nil
        // The next one is on the new state.
        design.hear(Data(#"{"changed":{"design":"{\"both\":1}","files":{},"steps":1}}"#.utf8))
        await design.settled()
        XCTAssertEqual(changes.last?.on, "b")
        XCTAssertEqual(changes.last?.base, #"{"theirs":1}"#)
    }

    /// Both changed it: the Mac joined them, and the canvas shows what came of it.
    func testAJoinedChangeIsShown() async {
        stored(1, "a")
        let (_, design) = await open()
        mac[\.onDesign] = {
            var one = $1
            (one.version, one.stamp, one.change) = (3, "joined", nil)
            return one
        }
        let state = try! JSONEncoder().encode(RemoteDesignState(["home.html": Data("joined".utf8)]))
        mac[\.artifactFiles] = ["3/\(ArtifactRules.designFile)": ("application/json", state)]
        mac[\.artifactStamp] = "joined"
        design.hear(Data(#"{"changed":{"design":"{\"a\":1}","files":{},"steps":1}}"#.utf8))
        await wait("shown") { loaded == ["joined"] && design.version == 3 }
    }

    func testAChangeThatCouldntBeSavedGoesWithTheNext() async {
        stored(1, "a")
        let (_, design) = await open()
        var problems: [String] = []
        design.onProblem = { problems.append($0) }
        mac[\.refusal] = "The disk is full."
        design.hear(Data(#"{"changed":{"design":"{\"a\":1}","files":{"home.html":"1"},"steps":1}}"#.utf8))
        await design.settled()
        XCTAssertEqual(problems, ["The disk is full."])
        design.hear(Data(#"{"changed":{"design":"{\"a\":2}","files":{},"steps":1}}"#.utf8))
        await design.settled()
        XCTAssertEqual(changes.count, 2)
        XCTAssertEqual(changes.last?.files, ["home.html": "1"])
        XCTAssertEqual(changes.last?.base, "{}")
        XCTAssertEqual(changes.last?.steps, 2)
        XCTAssertNotEqual(changes.first?.id, changes.last?.id)
    }

    func testATooLargeChangeIsTakenBack() async {
        stored(1, "a")
        let (_, design) = await open()
        var problems = 0
        design.onProblem = { _ in problems += 1 }
        let huge = String(repeating: "a", count: RemoteDesignEdit.Change.maxBytes)
        design.hear(Data(#"{"changed":{"design":"{}","files":{"home.html":"\#(huge)"},"steps":1}}"#.utf8))
        await wait("what is stored") { loaded == ["<h1>a</h1>"] }
        XCTAssertEqual(problems, 1)
        XCTAssertEqual(edits, [])
    }

    func testWordsCommentsAndPlay() async {
        stored(1, "a")
        let (one, design) = await open()
        var played: [String] = []
        design.onPlay = { played.append($0) }
        design.hear(Data(#"{"ask":{"text":"Make it red","name":"Button on Home","frame":"home","file":"home.html","selector":"a.cta"}}"#.utf8))
        design.hear(Data(#"{"ask":{"text":"Another page"}}"#.utf8))
        design.hear(Data(#"{"fix":{"frame":"home","name":"Home","file":"home.html","problem":"nothing\nshows"}}"#.utf8))
        design.hear(Data(#"{"play":{"frame":"home"}}"#.utf8))
        design.hear(Data(#"{"comment":{"name":"Home","frame":"home","file":"home.html","at":[0.5,0.5],"on":[0.1,0.2],"text":"Bigger"}}"#.utf8))
        design.hear(Data("{\"comment\":{\"resolve\":\"\(sketch)\"}}".utf8))
        design.hear(Data("nonsense".utf8))
        await wait("all of it") { edits.count == 5 }
        let button = RemoteDesignPart(name: "Button on Home", frame: "home", file: "home.html", selector: "a.cta")
        for edit in [RemoteDesignEdit.say("Make it red", about: button), .say("Another page", about: nil),
                     .say("Fix this frame: nothing shows.", about: RemoteDesignPart(name: "Home", frame: "home", frameName: "Home", file: "home.html")),
                     .comment("Bigger", RemoteDesignPart(name: "Home", frame: "home", file: "home.html", at: [0.5, 0.5], on: [0.1, 0.2])), .resolveComment(sketch)] {
            XCTAssertTrue(edits.contains(edit), "\(edit)")
        }
        XCTAssertEqual(played, ["home"])
        // It opens once that Mac has it.
        let id = UUID()
        stored(1, "a", comments: [RemoteDesignComment(id: id, number: 1, state: "sent", text: "Bigger", frame: "home")])
        await one.look()
        design.follow()
        XCTAssertEqual(said.last?.name, "openComment")
        XCTAssertEqual(said.last?.state[""] as? String, "\"\(id)\"")
    }

    func testAnOlderAereOnlyShowsIt() async {
        stored(1, "a")
        let (_, design) = await open(changesDesigns: nil)
        XCTAssertEqual(said.compactMap { $0.state["canEdit"] as? Bool }, [false])
        var problems: [String] = []
        design.onProblem = { problems.append($0) }
        design.hear(Data(#"{"changed":{"design":"{}","files":{},"steps":1}}"#.utf8))
        XCTAssertEqual(problems.count, 1)
        XCTAssertEqual(edits, [])
    }

    func testAnOlderVersionIsOnlyLookedAt() async {
        stored(2, "b", comments: [RemoteDesignComment(id: UUID(), number: 1, state: "sent", text: "Bigger", frame: "home")], isWorking: true)
        let (one, _) = await open()
        said = []
        let old = PhoneDesign(kept!, one, of: project, version: 1, isLatest: false)
        old.call = { [unowned self] name, json, then in
            said.append((name, (try? JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed)) as? [String: Any] ?? [:]))
            then(true)
        }
        old.begins(from: PhoneArtifactFile(data: Data(), type: "text/html", stamp: "a"))
        old.hear(Data(#"{"ready":true,"design":"{}"}"#.utf8))
        XCTAssertEqual(said.compactMap { $0.state["canEdit"] as? Bool }, [false])
        XCTAssertEqual(said.compactMap { ($0.state["comments"] as? [Any])?.count }, [0])
        XCTAssertEqual(old.version, 1)
        XCTAssertEqual(loaded, [])
    }

    func testAFileOfADesignThatIsWrittenAgainMeanwhile() async {
        stored(1, "a")
        let (one, _) = await open()
        mac[\.artifactFiles] = ["1/home.html": ("text/html", Data("first".utf8))]
        let first = await one.file("home.html", version: 1)
        XCTAssertEqual(first?.data, Data("first".utf8))
        stored(1, "b")
        mac[\.artifactFiles] = ["1/home.html": ("text/html", Data("second".utf8))]
        await one.look()
        let second = await one.file("home.html", version: 1)
        XCTAssertEqual(second?.data, Data("second".utf8))
        XCTAssertEqual(second?.stamp, "b")
    }

    func testWhatAnAgentChangedWaitsUntilThePersonIsDone() async {
        stored(1, "a")
        let (one, design) = await open()
        isHolding = true
        stored(2, "b", design: #"{"theirs":1}"#)
        await one.look()
        design.follow()
        await wait("offered") { loaded.count == 1 }
        try? await Task.sleep(for: .milliseconds(20))
        design.follow()
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(loaded.count, 1, "not again and again")
        XCTAssertEqual(design.version, 1)
        // They are done: what they did was made on the old one, and the new one comes.
        isHolding = false
        design.hear(Data(#"{"changed":{"design":"{\"mine\":1}","files":{},"steps":1}}"#.utf8))
        design.hear(Data(#"{"free":true}"#.utf8))
        await wait("shown") { loaded.count > 1 && design.version == 2 }
        await design.settled()
        XCTAssertEqual(changes.map(\.on), ["a"])
        XCTAssertEqual(changes.map(\.base), ["{}"])
    }

    /// The screen went before that Mac had the change: it is sent once it can be reached.
    func testAChangeLeftBehindIsSentLater() async {
        stored(1, "a")
        let (_, design) = await open()
        mac[\.refusal] = "The disk is full."
        design.hear(Data(#"{"changed":{"design":"{\"a\":1}","files":{"home.html":"1"},"steps":1}}"#.utf8))
        await design.settled()
        mac[\.refusal] = nil
        design.leaves()
        await wait("sent again") { changes.count == 2 }
        XCTAssertEqual(changes.last?.files, ["home.html": "1"])
        XCTAssertEqual(changes.last?.base, "{}")
        XCTAssertEqual(changes.last?.on, "")
        XCTAssertNotEqual(changes.first?.id, changes.last?.id)
    }

    /// The page began again while its change was on its way: the new page may not have it.
    func testAPageThatBeginsAgainShowsWhatIsStored() async {
        stored(1, "a")
        let (one, design) = await open()
        design.hear(Data(#"{"changed":{"design":"{\"a\":1}","files":{},"steps":1}}"#.utf8))
        let id = changes.first?.id
        design.begins(from: PhoneArtifactFile(data: Data(), type: "text/html", stamp: "a"))
        design.hear(Data(#"{"ready":true,"design":"{}"}"#.utf8))
        await design.settled()
        stored(2, "own", change: id ?? changes.first?.id)
        await one.look()
        design.follow()
        await wait("shown") { loaded.last == "<h1>own</h1>" }
    }

    /// Offline design changes survive app termination, stay on disk until acknowledged, and clear after ack.
    func testOfflineDesignChangesPersistAcrossTerminationAndClearAfterAck() async throws {
        let keys = InMemoryPhoneKeys(), me = RemoteIdentity(), key = RemoteSSHKey()
        let keptMac = PhoneMac(mac.link)
        _ = keys.save(me.secret, as: "identity")
        _ = keys.save(key.secret, as: keptMac.keyName)
        mac[\.keys] = [key.publicLine]
        mac[\.allowed] = [me.id]
        mac[\.projects] = [RemoteProject(id: project, name: "Shop", folderLine: "", needsYou: 0, coordinator: nil, threads: [])]
        (mac[\.showsArtifacts], mac[\.listsArtifacts], mac[\.changesDesigns]) = (true, true, true)
        mac[\.reachable] = false

        let stem = UUID().uuidString
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(stem).json")
        let changesFile = FileManager.default.temporaryDirectory.appendingPathComponent("\(stem)-design-changes.json")
        defer {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: changesFile)
        }
        try JSONEncoder().encode([keptMac]).write(to: file)

        let first = PhoneMacs(file: file, world: mac.world(keys))
        let offlineChange = RemoteDesignEdit.Change(design: #"{"offline":true}"#, files: ["home.html": "<p>saved</p>"], gone: ["old.html"], steps: 2, base: "{}", on: "a")
        first.links[0].keep(offlineChange, of: sketch, in: project)
        await first.flushKeptChanges()
        XCTAssertTrue(FileManager.default.fileExists(atPath: changesFile.path), "persisted off MainActor")
        first.sleep()
        await first.flushKeptChanges()

        // Simulate app termination and relaunch with Mac now reachable.
        mac[\.reachable] = true
        let second = PhoneMacs(file: file, world: mac.world(keys))
        second.wake()
        await wait("sent after relaunch") { self.changes.count == 1 && !FileManager.default.fileExists(atPath: changesFile.path) }
        XCTAssertEqual(changes.first?.design, #"{"offline":true}"#)
        XCTAssertEqual(changes.first?.files, ["home.html": "<p>saved</p>"])
        XCTAssertEqual(changes.first?.gone, ["old.html"])
        XCTAssertEqual(changes.first?.on, "")
        second.sleep()
        await second.flushKeptChanges()
    }

    /// A refused change stays persisted across relaunch (and rotates its id), and removing the Mac removes its queued design edits.
    func testKeptDesignChangeStaysOnDiskWhileRefusedAndClearsWhenMacRemoved() async throws {
        let keys = InMemoryPhoneKeys(), me = RemoteIdentity(), key = RemoteSSHKey()
        let keptMac = PhoneMac(mac.link)
        _ = keys.save(me.secret, as: "identity")
        _ = keys.save(key.secret, as: keptMac.keyName)
        mac[\.keys] = [key.publicLine]
        mac[\.allowed] = [me.id]
        mac[\.projects] = [RemoteProject(id: project, name: "Shop", folderLine: "", needsYou: 0, coordinator: nil, threads: [])]
        (mac[\.showsArtifacts], mac[\.listsArtifacts], mac[\.changesDesigns]) = (true, true, true)
        mac[\.refusal] = "Disk full."

        let stem = UUID().uuidString
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(stem).json")
        let changesFile = FileManager.default.temporaryDirectory.appendingPathComponent("\(stem)-design-changes.json")
        defer {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: changesFile)
        }
        try JSONEncoder().encode([keptMac]).write(to: file)

        let macs = PhoneMacs(file: file, world: mac.world(keys))
        let link = macs.links[0]
        link.keep(RemoteDesignEdit.Change(design: #"{"retry":1}"#), of: sketch, in: project)
        let firstID = try XCTUnwrap(link.allKeptChanges.first?.change.id)
        link.wake()
        await wait("attempted, refused, and rotated") {
            self.changes.count == 1 && link.allKeptChanges.first?.change.id != firstID
        }
        await macs.flushKeptChanges()
        XCTAssertTrue(FileManager.default.fileExists(atPath: changesFile.path), "stays on disk after refusal")
        macs.remove(link)
        await macs.flushKeptChanges()
        XCTAssertFalse(FileManager.default.fileExists(atPath: changesFile.path), "cleaned up when Mac is removed")
    }

    func testKeptDesignChangeCorruptRecoveryAndUnloadedMacPreservation() async throws {
        let keys = InMemoryPhoneKeys(), me = RemoteIdentity(), key = RemoteSSHKey()
        let keptMac = PhoneMac(mac.link)
        _ = keys.save(me.secret, as: "identity")
        _ = keys.save(key.secret, as: keptMac.keyName)
        let stem = UUID().uuidString
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(stem).json")
        let changesFile = FileManager.default.temporaryDirectory.appendingPathComponent("\(stem)-design-changes.json")
        let backupFile = FileManager.default.temporaryDirectory.appendingPathComponent("\(stem)-design-changes.corrupt.json")
        defer {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: changesFile)
            try? FileManager.default.removeItem(at: backupFile)
        }

        // Corrupt designChangesFile must not permanently disable saving new offline edits.
        try JSONEncoder().encode([keptMac]).write(to: file)
        try Data("not valid json".utf8).write(to: changesFile)
        let recovered = PhoneMacs(file: file, world: mac.world(keys))
        recovered.links[0].keep(RemoteDesignEdit.Change(design: #"{"afterCorrupt":true}"#), of: sketch, in: project)
        await recovered.flushKeptChanges()
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupFile.path), "original corrupt file backed up")
        let reloaded = PhoneMacs(file: file, world: mac.world(keys))
        XCTAssertEqual(reloaded.links[0].allKeptChanges.first?.change.design, #"{"afterCorrupt":true}"#)

        // Unloaded Mac (isUnread == true in macs.json) keeps its queued offline design edits when another Mac saves.
        let validData = try JSONEncoder().encode(keptMac)
        let rawMacs = Data("[".utf8) + validData + Data(",{\"broken\":true}]".utf8)
        try rawMacs.write(to: file)
        let unloadedMacID = UUID(), unloadedArtifact = UUID()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let orphan = KeptDesignChange(mac: unloadedMacID, artifact: unloadedArtifact, project: project,
                                      change: RemoteDesignEdit.Change(design: #"{"orphan":true}"#))
        try encoder.encode([orphan]).write(to: changesFile)
        try? FileManager.default.removeItem(at: backupFile)

        let partial = PhoneMacs(file: file, world: mac.world(keys))
        XCTAssertEqual(partial.links.count, 1)
        partial.links[0].keep(RemoteDesignEdit.Change(design: #"{"loaded":true}"#), of: sketch, in: project)
        await partial.flushKeptChanges()

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let saved = try decoder.decode([KeptDesignChange].self, from: Data(contentsOf: changesFile))
        XCTAssertTrue(saved.contains { $0.mac == unloadedMacID && $0.artifact == unloadedArtifact })
        XCTAssertTrue(saved.contains { $0.mac == keptMac.id && $0.artifact == sketch })
    }

    func testKeptDesignChangeOverflowQueuesWithoutDroppingEarlierEdit() async throws {
        let halfPlus = String(repeating: "a", count: (RemoteDesignEdit.Change.maxBytes / 2) + 1024)
        let edit1 = RemoteDesignEdit.Change(design: #"{"step":1}"#, files: ["one.html": halfPlus])
        let edit2 = RemoteDesignEdit.Change(design: #"{"step":2}"#, files: ["two.html": halfPlus])
        let oldLink = PhoneLink(PhoneMac(mac.link), world: mac.world())
        oldLink.keep(edit1, of: sketch, in: project)
        oldLink.keep(edit2, of: sketch, in: project)
        XCTAssertEqual(oldLink.allKeptChanges.count, 2, "overflow queues FIFO instead of overwriting")
        XCTAssertEqual(oldLink.allKeptChanges.map(\.change.design), [#"{"step":1}"#, #"{"step":2}"#])

        // takeOver preserves both queued edits without dropping either.
        let newLink = PhoneLink(PhoneMac(mac.link), world: mac.world())
        newLink.takeOver(oldLink)
        XCTAssertEqual(newLink.allKeptChanges.count, 2)
        XCTAssertEqual(newLink.allKeptChanges.map(\.change.design), [#"{"step":1}"#, #"{"step":2}"#])
    }

    func testKeptDesignChangeBoundsAndTakeOver() {
        let macID = UUID(), projectID = UUID()
        let now = Date()
        let huge = KeptDesignChange(mac: macID, artifact: UUID(), project: projectID,
                                    change: RemoteDesignEdit.Change(design: String(repeating: "x", count: RemoteDesignEdit.Change.maxBytes + 1)),
                                    updatedAt: now)
        let many = (0..<(KeptDesignChange.maxArtifacts + 5)).map { index in
            KeptDesignChange(mac: macID, artifact: UUID(), project: projectID,
                             change: RemoteDesignEdit.Change(design: "{\"i\":\(index)}"),
                             updatedAt: now.addingTimeInterval(Double(index)))
        }
        let bounded = KeptDesignChange.bounded([huge] + many)
        XCTAssertEqual(bounded.count, KeptDesignChange.maxArtifacts)
        XCTAssertEqual(bounded.first?.change.design, "{\"i\":\(KeptDesignChange.maxArtifacts + 4)}")

        // Total byte bound evicts oldest entries.
        let chunk = String(repeating: "a", count: 4 * 1024 * 1024)
        let bigFive = (0..<5).map { index in
            KeptDesignChange(mac: macID, artifact: UUID(), project: projectID,
                             change: RemoteDesignEdit.Change(design: chunk),
                             updatedAt: now.addingTimeInterval(Double(index)))
        }
        let capped = KeptDesignChange.bounded(bigFive)
        XCTAssertEqual(capped.count, 4, "4 * 4 MB fits in 16 MB maxTotalBytes")

        // takeOver carries offline edits to a re-paired link.
        let oldLink = PhoneLink(PhoneMac(mac.link), world: mac.world())
        let newLink = PhoneLink(PhoneMac(mac.link), world: mac.world())
        oldLink.keep(RemoteDesignEdit.Change(design: #"{"kept":true}"#), of: sketch, in: project)
        newLink.takeOver(oldLink)
        XCTAssertTrue(oldLink.allKeptChanges.isEmpty)
        XCTAssertEqual(newLink.allKeptChanges.count, 1)
        XCTAssertEqual(newLink.allKeptChanges.first?.change.design, #"{"kept":true}"#)
    }

    func testLegacyPageUsesUnifiedCanvasMessages() async {
        XCTAssertTrue(ArtifactRules.usesCanvas("page"))
        XCTAssertFalse(ArtifactRules.isDesign("page"))
        XCTAssertTrue(ArtifactRules.usesCanvas("design"))
        XCTAssertTrue(ArtifactRules.usesCanvas("slides"))
        XCTAssertFalse(ArtifactRules.usesCanvas("doc"))

        stored(1, "p1", kind: "page")
        let (_, design) = await open()
        var played: [String] = []
        design.onPlay = { played.append($0) }
        design.hear(Data(#"{"play":{"frame":"index"}}"#.utf8))
        design.hear(Data(#"{"comment":{"name":"Page","frame":"index","file":"index.html","at":[0.5,0.5],"on":[0.5,0.5],"text":"Bigger"}}"#.utf8))
        await wait("comment forwarded") { edits.count == 1 }
        XCTAssertEqual(played, ["index"])
        XCTAssertEqual(edits.first, .comment("Bigger", RemoteDesignPart(name: "Page", frame: "index", file: "index.html", at: [0.5, 0.5], on: [0.5, 0.5])))
    }

    func testPhoneDesignTracksModeAndPages() async {
        let paged = #"{"pages":["Mac","iPhone","Rust"],"frames":[{"id":"m","name":"Main","file":"mac.html","width":1280,"x":0,"y":0,"page":"Mac"},{"id":"i","name":"Phone","file":"phone.html","width":393,"x":0,"y":0,"page":"iPhone"}]}"#
        let sampleComments = [
            RemoteDesignComment(id: UUID(), number: 1, state: "open", text: "Check padding", frame: "m", selector: nil, at: [0.5, 0.5], on: [0.5, 0.5], answer: nil, by: nil, problem: nil),
        ]
        stored(1, "pg1", design: paged, comments: sampleComments)
        let (one, design) = await open()
        design.hear(try! JSONSerialization.data(withJSONObject: ["ready": true, "design": paged]))
        XCTAssertEqual(design.mode, "interact")
        XCTAssertEqual(design.zoomPercent, 100)
        XCTAssertEqual(design.commentCount, 1)
        XCTAssertEqual(design.pages, ["Mac", "iPhone", "Rust"])
        XCTAssertEqual(design.activePage, "Mac")

        // hostModeBar defaults to false so slides/keyboard-up views keep the web dock Comment button.
        let firstLoad = said.first(where: { $0.name == "load" })?.state
        XCTAssertEqual(firstLoad?["hostModeBar"] as? Bool, false)
        design.hostModeBar = true
        XCTAssertEqual(said.last?.state["hostModeBar"] as? Bool, true)

        // Authoritative zoomPercent prevents 1% rounding drift (0.885 would otherwise round to 89%).
        design.hear(Data(#"{"zoom":0.885,"zoomPercent":88}"#.utf8))
        XCTAssertEqual(design.zoomPercent, 88)
        design.hear(Data(#"{"zoom":0.74}"#.utf8))
        XCTAssertEqual(design.zoomPercent, 74)
        design.hear(Data(#"{"zoom":9.5,"zoomPercent":999}"#.utf8))
        XCTAssertEqual(design.zoomPercent, 400)
        design.hear(Data(#"{"zoom":0.001,"zoomPercent":1}"#.utf8))
        XCTAssertEqual(design.zoomPercent, 3)

        design.resetZoom()
        XCTAssertEqual(said.last?.name, "fit")

        // Historical versions send no comments to the canvas and expose commentCount == 0.
        let older = PhoneDesign(PhoneLink(PhoneMac(mac.link), world: mac.world()), one, of: project, version: 1, isLatest: false)
        XCTAssertEqual(older.commentCount, 0)

        design.setPage("iPhone")
        XCTAssertEqual(design.activePage, "iPhone")
        XCTAssertEqual(said.last?.name, "setPage")

        design.setMode("edit")
        XCTAssertEqual(design.mode, "edit")
        XCTAssertEqual(said.last?.name, "setMode")

        design.setMode("comment")
        XCTAssertEqual(design.mode, "comment")
    }
    func testDialsComeFromTheDesignAndTurnThroughTheCanvas() async throws {
        let dialsDesign = #"{"dials":[{"id":"accent","kind":"color","value":"#112233","options":["#112233","#445566"]},{"id":"round","kind":"range","value":12,"min":0,"max":40,"step":2,"unit":"px"},{"id":"card","kind":"switch","value":true},{"id":"layout","kind":"choice","value":"grid","options":["grid","list"]}]}"#
        stored(1, "dials", design: dialsDesign)
        let (_, design) = await open()
        design.hear(try! JSONSerialization.data(withJSONObject: ["ready": true, "design": dialsDesign]))
        XCTAssertEqual(design.dials.map(\.id), ["accent", "round", "card", "layout"])
        XCTAssertEqual(design.dials.first?.kind, .color("#112233", options: ["#112233", "#445566"]))

        design.setDial("accent", color: "#445566")
        XCTAssertEqual(design.dials.first?.kind, .color("#445566", options: ["#112233", "#445566"]))
        XCTAssertEqual(said.last?.name, "setDial")
        XCTAssertEqual(said.last?.state["id"] as? String, "accent")
        XCTAssertEqual(said.last?.state["value"] as? String, "#445566")

        design.setDial("round", number: 100)
        XCTAssertEqual(design.dials[1].kind, .range(40, min: 0, max: 40, step: 2, unit: "px"))
        XCTAssertEqual((said.last?.state["value"] as? NSNumber)?.doubleValue, 40)

        design.setDial("card", on: false)
        XCTAssertEqual(design.dials[2].kind, .toggle(false))
        XCTAssertEqual(said.last?.state["value"] as? Bool, false)

        design.setDial("layout", choice: "list")
        XCTAssertEqual(design.dials[3].kind, .choice("list", options: ["grid", "list"]))
        XCTAssertEqual(said.last?.state["value"] as? String, "list")
    }

}

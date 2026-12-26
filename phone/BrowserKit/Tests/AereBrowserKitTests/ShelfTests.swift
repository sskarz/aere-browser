import Foundation
import Testing
@testable import AereBrowserKit

/// The Reading List, highlights and notes, here and on the other devices.
@MainActor struct ShelfTests {
    private static let page = URL(string: "https://field.example.com/paper")!

    private func note(_ text: String) -> Data { NoteDocument.fromPlainText(text).encoded() }
    private func profile(_ device: Device) -> UUID { device.browser.sidebar.space.profile }
    private func notes(_ device: Device) -> [String] { device.browser.shelf.notes.map(\.title).sorted() }

    /// Two devices in one iCloud, up to date.
    private func two() async -> (Device, Device) {
        let cloud = cloudWithAMac(), first = Device(cloud, "iPhone"), second = Device(cloud, "Mac")
        await first.join()
        await second.join()
        await first.sync()
        return (first, second)
    }

    @Test func whatIsKeptArrivesOnTheOthers() async throws {
        let (a, b) = await two()
        a.browser.changeShelf {
            _ = $0.readLater(Self.page, title: "Paper", excerpt: "Fewer buttons", profile: a.browser.sidebar.space.profile)
            _ = $0.mark("fewer  buttons", before: "borrow: ", after: ", quiet", color: "blue", on: Self.page, title: "Paper", profile: a.browser.sidebar.space.profile)
            $0.write(NoteDocument.fromPlainText("Lisbon\nPassport").encoded(), to: UUID(), profile: a.browser.sidebar.space.profile)
        }
        await a.sync()
        await b.sync()
        let shelf = b.browser.shelf
        #expect(shelf.pages(of: profile(b)).map(\.title) == ["Paper"])
        #expect(shelf.pages.first?.read == nil && shelf.pages.first?.excerpt == "Fewer buttons")
        #expect(shelf.marks(on: URL(string: "https://field.example.com/paper?utm_source=x#top"), of: profile(b)).map(\.text) == ["fewer buttons"])
        #expect(shelf.marks.first?.color == "blue")
        #expect(shelf.notes.first?.title == "Lisbon" && shelf.notes.first?.rest == "Passport")
        // And back.
        let read = try #require(shelf.pages.first?.id), mark = try #require(shelf.marks.first?.id), note = try #require(shelf.notes.first?.id)
        b.browser.changeShelf {
            $0.setRead(true, read)
            $0.change(mark, color: "pink", note: "For the talk")
            $0.write(NoteDocument.fromPlainText("Lisbon in March").encoded(), to: note, profile: b.browser.sidebar.space.profile)
        }
        await b.sync()
        await a.sync()
        #expect(a.browser.shelf.pages.first?.read != nil)
        #expect(a.browser.shelf.marks.first?.color == "pink" && a.browser.shelf.marks.first?.note == "For the talk")
        #expect(notes(a) == ["Lisbon in March"])
        b.browser.changeShelf { $0.remove([read, mark, note]) }
        await b.sync()
        await a.sync()
        #expect(a.browser.shelf == PhoneShelf())
    }

    @Test func undoBringsItBackEverywhere() async throws {
        let (a, b) = await two()
        let id = UUID()
        a.browser.changeShelf { $0.write(note("Presents"), to: id, profile: profile(a)) }
        await a.sync()
        await b.sync()
        let old = a.browser.shelf
        a.browser.changeShelf { $0.remove([id]) }
        await a.sync()
        await b.sync()
        #expect(b.browser.shelf.notes.isEmpty)
        a.browser.changeShelf { $0.putBack([id], from: old) }
        await a.sync()
        await b.sync()
        #expect(notes(b) == ["Presents"])
    }

    @Test func theSamePageAddedTwiceIsOne() async {
        let (a, b) = await two()
        a.browser.changeShelf { _ = $0.readLater(Self.page, title: "Paper", profile: profile(a)) }
        b.browser.changeShelf {
            _ = $0.readLater(Self.page, title: "Paper", profile: profile(b))
            _ = $0.mark("fewer buttons", before: "", after: "", on: Self.page, title: "", profile: profile(b))
        }
        a.browser.changeShelf { _ = $0.mark("fewer buttons", before: "", after: "", on: Self.page, title: "", profile: profile(a)) }
        for _ in 0..<3 {
            await a.sync()
            await b.sync()
        }
        for device in [a, b] {
            #expect(device.browser.shelf.pages.count == 1)
            #expect(device.browser.shelf.marks.count == 1)
            #expect(device.browser.sync.waiting == 0)
        }
    }

    @Test func aNoteChangedOnBothSidesIsNeverLost() async throws {
        let (a, b) = await two()
        let id = UUID()
        a.browser.changeShelf { $0.write(note("Plan"), to: id, profile: profile(a)) }
        await a.sync()
        await b.sync()
        a.browser.changeShelf { $0.write(note("Plan of A"), to: id, profile: profile(a)) }
        b.browser.changeShelf { $0.write(note("Plan of B\nlonger"), to: id, profile: profile(b)) }
        for _ in 0..<3 {
            await a.sync()
            await b.sync()
        }
        #expect(notes(a) == ["Plan of A", "Plan of B"])
        #expect(notes(b) == notes(a))
        // One after the other is no such case.
        a.browser.changeShelf { $0.write(note("Plan of both"), to: id, profile: profile(a)) }
        await a.sync()
        await b.sync()
        b.browser.changeShelf { $0.write(note("Plan of all"), to: id, profile: profile(b)) }
        await b.sync()
        await a.sync()
        #expect(a.browser.shelf.notes.count == 2)
    }

    /// The Mac reads its notes from its database: another device's text can arrive while one written here is still being read.
    @Test func aTextThatArrivedButWasNotShownYetIsKept() throws {
        let now = Date(), id = UUID(), home = UUID(), parts = Set(SyncPart.allCases)
        func things(_ text: String) -> [SyncEntity] {
            [SyncEntity(kind: .profile, id: home.uuidString, fields: ["name": "Home"], list: "profile"), ShelfNote(id: id, profile: home, body: note(text), made: now, changed: now).entity]
        }
        var here = SyncLedger(mac: "HERE"), there = SyncLedger(mac: "THERE")
        here.observe(things("Plan"), parts: parts, now: now)
        for record in here.records.values { there.merge(name: record.name, payload: record.payload, server: nil) }
        there.didApply(things("Plan"), parts: parts)
        there.observe(things("Plan from there"), parts: parts, now: now + 10)
        let name = SyncKind.note.recordName(id.uuidString)
        here.merge(name: name, payload: there.records[name]?.payload, server: nil)
        // Nothing changed here: there is nothing to keep.
        here.observe(things("Plan"), parts: parts, now: now + 20)
        #expect(here.takeSpared().isEmpty)
        here.observe(things("Plan from here"), parts: parts, now: now + 20)
        #expect(here.takeSpared().map(\.title) == ["Plan from there"])
        #expect(here.records[name].flatMap { record in SyncShelf.body { record.payload[$0] } } == note("Plan from here"))
        here.observe(things("Plan from here too"), parts: parts, now: now + 30)
        #expect(here.takeSpared().isEmpty)
    }

    @Test func aLongNoteArrivesWhole() async throws {
        let (a, b) = await two()
        let id = UUID(), long = note(String(repeating: "Zürich \u{1F9ED} ist schön. ", count: 4_000))
        #expect(try #require(SyncShelf.parts(of: long)).count > 3)
        a.browser.changeShelf { $0.write(long, to: id, profile: profile(a)) }
        await a.sync()
        await b.sync()
        #expect(b.browser.shelf.notes.first?.body == long)
        b.browser.changeShelf { $0.write(note("Short"), to: id, profile: profile(b)) }
        await b.sync()
        await a.sync()
        #expect(a.browser.shelf.notes.first?.body == note("Short"))
        #expect(a.browser.sync.waiting == 0 && b.browser.sync.waiting == 0)
    }

    @Test func aNoteThatIsTooLongStaysHere() async {
        let (a, b) = await two()
        let huge = note(String(repeating: "word ", count: 200_000)), old = UUID(), new = UUID()
        a.browser.changeShelf { $0.write(note("Diary"), to: old, profile: profile(a)) }
        await a.sync()
        await b.sync()
        a.browser.changeShelf {
            $0.write(huge, to: old, profile: profile(a))
            $0.write(huge, to: new, profile: profile(a))
        }
        await a.sync()
        await b.sync()
        await a.sync()
        #expect(notes(b) == ["Diary"])
        #expect(a.browser.shelf.notes.count == 2)
    }

    @Test func aLostShelfComesBackAndDeletesNothing() async throws {
        let (a, b) = await two()
        a.browser.changeShelf { $0.write(note("Presents"), to: UUID(), profile: profile(a)) }
        await a.sync()
        await b.sync()
        await a.browser.sleep()
        let file = try SQLiteConnection(url: a.file)
        try file.run("UPDATE kept SET value = ? WHERE key = 'shelf'", [.blob(Data("broken".utf8))])
        await a.restart(isStopped: true)
        await a.sync()
        await b.sync()
        #expect(notes(a) == ["Presents"])
        #expect(notes(b) == ["Presents"])
    }

    /// An Aere that knew none of this kept the records under their whole names.
    @Test func whatAnOlderAereKeptIsUnderstood() async throws {
        let (a, b) = await two()
        await b.browser.sleep()
        a.browser.changeShelf { $0.write(note("Presents"), to: UUID(), profile: profile(a)) }
        await a.sync()
        await b.restart(isStopped: true)
        await b.sync()
        await b.browser.sleep()
        let file = try SQLiteConnection(url: b.file)
        try file.run("UPDATE sync_records SET local_id = name, is_here = 0, applied = ? WHERE name LIKE 'note.%'", [.blob(Data("{}".utf8))])
        try file.run("DELETE FROM kept WHERE key = 'shelf'")
        await b.restart(isStopped: true)
        await b.sync()
        await a.sync()
        #expect(notes(b) == ["Presents"])
        #expect(notes(a) == ["Presents"])
    }

    @Test func startingOverKeepsWhatWasWritten() async {
        let cloud = cloudWithAMac(), a = Device(cloud)
        a.browser.changeShelf {
            $0.write(note("From before"), to: UUID(), profile: profile(a))
            _ = $0.readLater(Self.page, title: "Paper", profile: profile(a))
        }
        guard case .found = await a.browser.sync.look() else { Issue.record("nothing in iCloud"); return }
        #expect(await a.browser.sync.turnOn(keepsOwn: false))
        await a.sync()
        #expect(a.browser.shelf.notes(of: profile(a)).map(\.title) == ["From before"])
        let b = Device(cloud, "Mac")
        await b.join()
        #expect(notes(b) == ["From before"])
        #expect(b.browser.shelf.pages(of: profile(b)).count == 1)
    }

    @Test func offAndOnAgainDoublesNothing() async {
        let (a, b) = await two()
        a.browser.changeShelf {
            $0.write(note("Presents"), to: UUID(), profile: profile(a))
            _ = $0.readLater(Self.page, title: "Paper", profile: profile(a))
        }
        await a.sync()
        await b.sync()
        await b.browser.sync.turnOff()
        await b.join()
        await a.sync()
        for device in [a, b] {
            #expect(device.browser.shelf.notes.count == 1)
            #expect(device.browser.shelf.pages.count == 1)
        }
    }

    @Test func readLaterMovesToTheTop() {
        var shelf = PhoneShelf()
        let profile = UUID(), other = URL(string: "https://b.example.com/")!
        shelf.readLater(URL(string: "https://me:secret@a.example.com/x"), title: "", profile: profile, now: Date(timeIntervalSince1970: 1))
        shelf.readLater(other, title: "B", profile: profile, now: Date(timeIntervalSince1970: 2))
        #expect(shelf.pages(of: profile).map(\.title) == ["B", "a.example.com"])
        #expect(!shelf.pages.contains { $0.url.absoluteString.contains("secret") })
        shelf.setRead(true, shelf.pages[1].id)
        #expect(shelf.pages(of: profile).map(\.title) == ["a.example.com", "B"])
        shelf.readLater(other, title: "B", profile: profile, now: Date(timeIntervalSince1970: 3))
        #expect(shelf.pages(of: profile).map(\.title) == ["B", "a.example.com"])
        #expect(shelf.pages.count == 2)
        let file = shelf.readLater(URL(string: "file:///etc/hosts"), title: "", profile: profile)
        #expect(!file)
    }

    @Test func aHighlightHasLimits() {
        var shelf = PhoneShelf()
        let profile = UUID()
        func mark(_ text: String) -> Result<ShelfMark, PhoneShelf.Refusal> { shelf.mark(text, before: "", after: "", on: Self.page, title: "", profile: profile) }
        let long = mark(String(repeating: "a", count: 5_001)), empty = mark("  \n ")
        #expect(long == .failure(.tooLong) && empty == .failure(.notHere))
        for number in 0..<200 { _ = mark("word \(number)") }
        let more = mark("one more"), again = mark("word 7")
        #expect(more == .failure(.tooMany))
        // The same words are the same highlight, also on a full page.
        #expect((try? again.get())?.text == "word 7")
        #expect(shelf.markedPages(of: profile).first?.marks.count == 200)
    }

    @Test func aDeletedProfileTakesItsThingsAlong() {
        let device = Device(PracticeCloud())
        let new = UUID(), mine = profile(device)
        device.browser.changeShelf {
            $0.write(note("Mine"), to: UUID(), profile: mine)
            $0.write(note("Lost"), to: UUID(), profile: new)
        }
        device.browser.change { _ = $0.open(Self.page, title: "x") }
        #expect(notes(device) == ["Mine"])
    }

    /// What comes from iCloud is checked before it is kept.
    @Test func strangeThingsAreLeftOut() {
        let profile = UUID().uuidString
        func page(_ url: String) -> ShelfPage? { ShelfPage(SyncEntity(kind: .page, id: UUID().uuidString, fields: ["profile": profile, "url": url, "title": "x\u{202E}y"])) }
        #expect(page("javascript:alert(1)") == nil && page("file:///etc/hosts") == nil && page("https://me:pw@a.com/") == nil)
        #expect(page("https://a.com/")?.title.contains("\u{202E}") == false)
        #expect(ShelfNote(SyncEntity(kind: .note, id: UUID().uuidString, fields: ["profile": profile, "count": "2", "text0": "{"])) == nil)
        #expect(ShelfNote(SyncEntity(kind: .note, id: UUID().uuidString, fields: ["profile": profile, "count": "-1"])) == nil)
    }
}

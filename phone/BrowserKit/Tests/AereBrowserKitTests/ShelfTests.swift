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
        #expect(shelf.notes.first?.title == "Lisbon" && shelf.notes.first?.lines.rest == "Passport")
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

    /// Bug class: the others change the short version they know of a note that is too long to sync now.
    @Test func aNoteThatGotTooLongIsNotLostToAShorterOne() async {
        let (a, b) = await two()
        let id = UUID(), huge = note("HUGE " + String(repeating: "word ", count: 200_000))
        a.browser.changeShelf { $0.write(note("Diary"), to: id, profile: profile(a)) }
        await a.sync(); await b.sync()
        a.browser.changeShelf { $0.write(huge, to: id, profile: profile(a)) }
        await a.sync(); await b.sync()
        b.browser.changeShelf { $0.write(note("Diary b"), to: id, profile: profile(b)) }
        await b.sync(); await a.sync()
        #expect(a.browser.shelf.notes.contains { $0.body == huge }, "huge text lost; left: \(notes(a))")
    }

    /// Bug class: sync is turned on again with iCloud's things, and the note was changed here meanwhile.
    @Test(arguments: [true, false]) func aNoteChangedWhileSyncWasOffIsKept(keepsOwn: Bool) async {
        let (a, b) = await two()
        let id = UUID()
        a.browser.changeShelf { $0.write(note("Plan"), to: id, profile: profile(a)) }
        await a.sync(); await b.sync()
        await a.browser.sync.turnOff()
        a.browser.changeShelf { $0.write(note("Plan edited while off"), to: id, profile: profile(a)) }
        guard case .found = await a.browser.sync.look() else { Issue.record("not found")
            return }
        #expect(await a.browser.sync.turnOn(keepsOwn: keepsOwn))
        await a.sync()
        #expect(notes(a).contains("Plan edited while off"), "\(notes(a))")
    }

    /// Bug class: the same, and the other device deleted it.
    @Test(arguments: [true, false]) func aNoteDeletedElsewhereWhileSyncWasOffComesBack(keepsOwn: Bool) async {
        let (a, b) = await two()
        let id = UUID()
        a.browser.changeShelf { $0.write(note("Plan"), to: id, profile: profile(a)) }
        await a.sync(); await b.sync()
        await a.browser.sync.turnOff()
        b.browser.changeShelf { $0.remove([id]) }
        await b.sync()
        a.browser.changeShelf { $0.write(note("Plan edited while off"), to: id, profile: profile(a)) }
        guard case .found = await a.browser.sync.look() else { Issue.record("not found")
            return }
        #expect(await a.browser.sync.turnOn(keepsOwn: keepsOwn))
        #expect(notes(a).contains("Plan edited while off"), "right after \(notes(a))")
        await a.sync()
        await b.sync()
        #expect(notes(a) == ["Plan edited while off"] && notes(b) == notes(a), "after sync \(notes(a)) \(notes(b))")
    }

    /// Bug class: a note stands open with letters that aren't kept yet, and another device's text comes in before they are.
    @Test func whatIsBeingTypedDoesNotWriteOverWhatCameIn() async {
        let (a, b) = await two()
        let id = UUID()
        a.browser.changeShelf { $0.write(note("Plan"), to: id, profile: profile(a)) }
        await a.sync()
        await b.sync()
        b.browser.changeShelf { $0.write(note("Plan with an hour of work on the Mac"), to: id, profile: profile(b)) }
        await b.sync()
        a.browser.unwritten[id] = {
            a.browser.unwritten[id] = nil
            a.browser.changeShelf { $0.write(note("Plan x"), to: id, profile: profile(a)) }
        }
        for _ in 0..<3 {
            await a.sync()
            await b.sync()
        }
        #expect(notes(a) == ["Plan with an hour of work on the Mac", "Plan x"] && notes(b) == notes(a), "\(notes(a)) \(notes(b))")
    }

    /// Bug class: the connection ends after iCloud took a text, before it said so.
    @Test func anOwnTextWhoseAnswerWasLostIsNoOtherVersion() {
        let now = Date(), id = UUID(), home = UUID(), parts = Set(SyncPart.allCases)
        func things(_ text: String) -> [SyncEntity] {
            [SyncEntity(kind: .profile, id: home.uuidString, fields: ["name": "Home"], list: "profile"), ShelfNote(id: id, profile: home, body: note(text), made: now, changed: now).entity]
        }
        var here = SyncLedger(mac: "HERE")
        let name = SyncKind.note.recordName(id.uuidString)
        here.observe(things("a"), parts: parts, now: now)
        for (n, r) in here.records { here.didSave(name: n, sent: r.payload, server: Data("1".utf8)) }
        here.observe(things("ab"), parts: parts, now: now + 1)
        let sent = here.records[name]!.payload   // reaches iCloud, the answer is lost
        here.observe(things("abc"), parts: parts, now: now + 2)
        here.merge(name: name, payload: sent, server: Data("2".utf8))
        #expect(here.takeSpared().map(\.title) == [])
    }

    /// Bug class: two Macs made from one backup have a note with the same id and other words, and an older Aere had already kept iCloud's record.
    @Test func twoCopiesOfOneNoteAreBothKept() {
        let now = Date(), id = UUID(), home = UUID(), parts = Set(SyncPart.allCases)
        func things(_ text: String) -> [SyncEntity] {
            [SyncEntity(kind: .profile, id: home.uuidString, fields: ["name": "Home"], list: "profile"), ShelfNote(id: id, profile: home, body: note(text), made: now, changed: now).entity]
        }
        var there = SyncLedger(mac: "THERE")
        there.observe(things("Theirs"), parts: parts, now: now)
        let name = SyncKind.note.recordName(id.uuidString)
        var old = SyncRecord(name: name, localID: name, payload: there.records[name]!.payload)
        old.server = Data("1".utf8)
        var prof = there.records[SyncKind.profile.recordName(home.uuidString)]!; prof.server = Data("1".utf8); prof.needsUpload = false
        var here = SyncLedger(mac: "HERE", records: [old, prof])
        here.observe(things("Mine, never synced"), parts: parts, now: now + 5)
        here.settle(now: now + 5)
        let plan = here.plan(parts)
        let put = plan.puts.first { $0.kind == .note }.flatMap(ShelfNote.init)
        #expect(put == nil || here.takeSpared().map(\.title) == ["Mine, never synced"], "overwrites with \(put?.title ?? "-")")
    }

    /// Bug class: the row with the tabs is broken, the one beside it isn't.
    @Test func tabsThatCannotBeReadDontTakeTheNotesAlong() async throws {
        let a = Device(PracticeCloud())
        a.browser.changeShelf { $0.write(note("Presents"), to: UUID(), profile: profile(a)) }
        a.browser.change { _ = $0.open(Self.page, title: "x") }
        await a.browser.sleep()
        try SQLiteConnection(url: a.file).run("UPDATE kept SET value = ? WHERE key = 'sidebar'", [.blob(Data("broken".utf8))])
        await a.restart(isStopped: true)
        a.browser.change { _ = $0.open(Self.page, title: "y") }
        await a.restart()
        #expect(notes(a) == ["Presents"])
    }

    /// Bug class: the database can't be opened right after a restart, and something is written meanwhile.
    @Test func aNoteWrittenBeforeAnythingCouldBeReadIsKept() async throws {
        let a = Device(PracticeCloud())
        a.browser.change { _ = $0.open(Self.page, title: "x") }
        await a.browser.sleep()
        let text = try SQLiteConnection(url: a.file)
        try text.execute("PRAGMA user_version = 99")
        await a.restart(isStopped: true)
        #expect(a.browser.store.isBroken)
        a.browser.changeShelf { $0.write(note("Meanwhile"), to: UUID(), profile: profile(a)) }
        try SQLiteConnection(url: a.file).execute("PRAGMA user_version = 1")
        a.browser.wake()
        #expect(!a.browser.store.isBroken)
        #expect(a.browser.shelf.notes(of: profile(a)).map(\.title) == ["Meanwhile"])
        a.browser.change { _ = $0.open(Self.page, title: "z") }
        #expect(notes(a) == ["Meanwhile"])
    }

    /// Bug class: what is in the database isn't read again yet when a profile goes.
    @Test func aDeletedProfileStaysDeletedWhileTheNotesAreRead() {
        let now = Date(), home = UUID(), work = UUID(), parts = Set(SyncPart.allCases)
        func p(_ id: UUID, _ n: String) -> SyncEntity { SyncEntity(kind: .profile, id: id.uuidString, fields: ["name": n], list: "profile") }
        func s(_ id: UUID, _ n: String, _ pr: UUID) -> SyncEntity { SyncEntity(kind: .space, id: id.uuidString, fields: ["name": n, "profile": pr.uuidString, "theme": "paper"], list: "space") }
        let s1 = UUID(), s2 = UUID(), n = ShelfNote(profile: work, body: note("x"), made: now, changed: now)
        var l = SyncLedger(mac: "A")
        l.observe([p(home, "Home"), p(work, "Work"), s(s1, "H", home), s(s2, "W", work), n.entity], parts: parts, now: now)
        l.unread = SyncShelf.kinds
        l.observe([p(home, "Home"), s(s1, "H", home)], parts: parts, now: now + 1)
        l.settle(now: now + 1)
        #expect(l.plan(parts).puts.map { $0["name"] ?? "" } == [])
    }

    /// Bug class: letters of many bytes: the others couldn't read the record, and it went out again at each sync.
    @Test func aHighlightTooLongForAFieldStaysHere() async {
        let cloud = cloudWithAMac(), a = Device(cloud, "iPhone"), b = Device(cloud, "Mac")
        await a.join(); await b.join(); await a.sync()
        let hindi = String(repeating: "\u{0915}\u{094D}\u{0937}\u{093F}\u{0902} ", count: 2_450)
        let made = a.browser.changeShelf { $0.mark(hindi, before: "", after: "", on: Self.page, title: "t", profile: profile(a)) }
        guard case .success(let mark) = made else { Issue.record("refused")
            return }
        #expect(mark.text.utf8.count > SyncPayload.maxValueLength)
        await a.sync(); let one = cloud.changes(since: 0).tag
        await a.sync(); let two = cloud.changes(since: 0).tag
        await b.sync()
        #expect(a.browser.shelf.marks.count == 1 && b.browser.shelf.marks.isEmpty)
        #expect(one == two, "sent again without a change: \(one) \(two)")
    }

    /// What was put away unreadable isn't written over: a newer Aere may read it.
    @Test func notesThatCannotBeReadArePutAside() async throws {
        let a = Device(PracticeCloud())
        a.browser.changeShelf { $0.write(note("Presents"), to: UUID(), profile: profile(a)) }
        await a.browser.sleep()
        try SQLiteConnection(url: a.file).run("UPDATE kept SET value = ? WHERE key = 'shelf'", [.blob(Data("broken".utf8))])
        await a.restart(isStopped: true)
        a.browser.changeShelf { $0.write(note("New"), to: UUID(), profile: profile(a)) }
        await a.browser.sleep()
        #expect(a.browser.store.value("shelf.unreadable") == Data("broken".utf8))
        await a.restart()
        #expect(notes(a) == ["New"])
    }

    /// Bug class: Put It Back brought the tabs of a Space, not the notes that went with it.
    @Test func aDeletedSpaceComesBackWithItsNotes() async throws {
        let (a, b) = await two()
        let id = UUID(), kept = UUID()
        a.browser.changeShelf {
            $0.write(note("Beds"), to: id, profile: profile(a))
            $0.write(note("Seeds"), to: kept, profile: profile(a))
        }
        await a.sync()
        await b.sync()
        let there = try #require(b.browser.sidebar.spaces.first { $0.name == "Everyday" }?.id)
        // (As a Mac does.)
        b.browser.change { $0.deleteSpace(there) }
        b.browser.changeShelf { $0.remove([id]) }
        await b.sync()
        await a.sync()
        #expect(notes(a) == ["Seeds"])
        let gone = try #require(a.browser.sync.deletedSpaces.first)
        #expect(gone.notes == 1)
        a.browser.sync.putBack(gone)
        await a.sync()
        await b.sync()
        #expect(notes(a) == ["Beds", "Seeds"] && notes(b) == notes(a))
    }

    @Test func whatCannotBeSeenIsLeftOutOfAHighlight() throws {
        let fields: [String: String?] = ["profile": UUID().uuidString, "url": Self.page.absoluteString, "title": "x", "text": "so it goes", "before": "", "after": "", "color": "green", "note": "a\u{202E}b\nc\u{0}", "made": "1"]
        let mark = try #require(ShelfMark(SyncEntity(kind: .mark, id: UUID().uuidString, fields: fields)))
        #expect(mark.note == "ab\nc")
    }
}

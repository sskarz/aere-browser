import Foundation
import Testing
@testable import AereBrowserKit

/// What a person wrote is never lost to sync, and nothing is sent for ever.
@MainActor struct NothingLostTests {
    private static let page = URL(string: "https://field.example.com/paper")!
    private func note(_ text: String) -> Data { NoteDocument.fromPlainText(text).encoded() }
    private func profile(_ device: Device) -> UUID { device.browser.sidebar.space.profile }
    private func notes(_ device: Device) -> [String] { device.browser.shelf.notes.map(\.title).sorted() }
    private func two() async -> (Device, Device, PracticeCloud) {
        let cloud = cloudWithAMac(), first = Device(cloud, "iPhone"), second = Device(cloud, "Mac")
        await first.join(); await second.join(); await first.sync()
        return (first, second, cloud)
    }
    private func mark(_ d: Device, _ words: String = "fewer buttons", remark: String = "") -> UUID {
        d.browser.changeShelf {
            let made = $0.mark(words, before: "", after: "", on: Self.page, title: "t", profile: d.browser.sidebar.space.profile)
            guard case .success(let m) = made else { return UUID() }
            if !remark.isEmpty { $0.change(m.id, note: remark) }
            return m.id
        }
    }

    @Test func whatWasWrittenOfflineOutlivesADeletedNote() async throws {
        let (a, b, _) = await two()
        let id = UUID()
        a.browser.changeShelf { $0.write(note("Plan"), to: id, profile: profile(a)) }
        await a.sync(); await b.sync()
        // a is offline and writes
        a.transport.isOffline = true
        a.browser.changeShelf { $0.write(note("An hour of writing on the train"), to: id, profile: profile(a)) }
        await a.sync()
        try await Task.sleep(for: .milliseconds(20))
        b.browser.changeShelf { $0.write(note("Plan."), to: id, profile: profile(b)) }
        await b.sync()
        b.browser.changeShelf { $0.remove([id]) }
        await b.sync()
        a.transport.isOffline = false
        for _ in 0..<3 { await a.sync(); await b.sync() }
        #expect(notes(a).contains("An hour of writing on the train"), "\(notes(a)) \(notes(b))")
    }
    @Test func whatWasWrittenOfflineOutlivesDeletingAlone() async throws {
        let (a, b, _) = await two()
        let id = UUID()
        a.browser.changeShelf { $0.write(note("Plan"), to: id, profile: profile(a)) }
        await a.sync(); await b.sync()
        a.transport.isOffline = true
        a.browser.changeShelf { $0.write(note("An hour of writing on the train"), to: id, profile: profile(a)) }
        await a.sync()
        try await Task.sleep(for: .milliseconds(20))
        b.browser.changeShelf { $0.remove([id]) }
        await b.sync()
        a.transport.isOffline = false
        for _ in 0..<3 { await a.sync(); await b.sync() }
        #expect(notes(a).contains("An hour of writing on the train"), "\(notes(a)) \(notes(b))")
    }
    @Test func deletingOfflineSparesWhatWasWrittenMeanwhile() async throws {
        let (a, b, _) = await two()
        let id = UUID()
        a.browser.changeShelf { $0.write(note("Plan"), to: id, profile: profile(a)) }
        await a.sync(); await b.sync()
        a.transport.isOffline = true
        b.browser.changeShelf { $0.write(note("B's work"), to: id, profile: profile(b)) }
        await b.sync()
        try await Task.sleep(for: .milliseconds(20))
        a.browser.changeShelf { $0.remove([id]) }
        await a.sync()
        a.transport.isOffline = false
        for _ in 0..<3 { await a.sync(); await b.sync() }
        #expect(notes(a) == ["B's work"] && notes(b) == ["B's work"], "\(notes(a)) \(notes(b))")
    }

    @Test func twoRemarksOnTheSameWordsBothStay() async {
        let (a, b, _) = await two()
        _ = mark(a, remark: "Remark of A"); _ = mark(b, remark: "Remark of B")
        for _ in 0..<3 { await a.sync(); await b.sync() }
        let all = a.browser.shelf.marks.map(\.note).joined(separator: "|")
        #expect(all.contains("Remark of A") && all.contains("Remark of B"), "\(all)")
        #expect(a.browser.sync.waiting == 0 && b.browser.sync.waiting == 0)
    }
    @Test(arguments: [true, false]) func aRemarkIsKeptWhenAnotherDeviceMarkedTheSame(keepsOwn: Bool) async {
        let cloud = cloudWithAMac(), b = Device(cloud, "Mac"), a = Device(cloud, "iPhone")
        await b.join()
        _ = mark(b)
        await b.sync()
        _ = mark(a, remark: "My remark")
        guard case .found = await a.browser.sync.look() else { Issue.record("x"); return }
        #expect(await a.browser.sync.turnOn(keepsOwn: keepsOwn))
        for _ in 0..<3 { await a.sync(); await b.sync() }
        #expect(a.browser.shelf.marks.map(\.note) == ["My remark"], "\(a.browser.shelf.marks.map(\.note))")
    }
    @Test(arguments: [true, false]) func aRemarkWrittenWhileSyncWasOffIsKept(keepsOwn: Bool) async {
        let (a, b, _) = await two()
        let id = mark(a)
        await a.sync(); await b.sync()
        await a.browser.sync.turnOff()
        a.browser.changeShelf { $0.change(id, note: "Written while off") }
        guard case .found = await a.browser.sync.look() else { Issue.record("x"); return }
        #expect(await a.browser.sync.turnOn(keepsOwn: keepsOwn))
        for _ in 0..<3 { await a.sync(); await b.sync() }
        #expect(a.browser.shelf.marks.map(\.note) == ["Written while off"], "\(a.browser.shelf.marks.map(\.note))")
    }
    @Test func aHugeRemarkIsCutAndSentOnce() async {
        let (a, b, cloud) = await two()
        let id = mark(a)
        await a.sync(); await b.sync()
        let long = String(repeating: "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}", count: 1_990)
        a.browser.changeShelf { $0.change(id, note: long) }
        let kept = a.browser.shelf.marks.first?.note ?? ""
        #expect(!kept.isEmpty && kept.utf8.count <= SyncPayload.maxValueLength)
        for _ in 0..<3 { await a.sync(); await b.sync() }
        let one = cloud.changes(since: 0).tag
        for _ in 0..<3 { await a.sync(); await b.sync() }
        let two = cloud.changes(since: 0).tag
        #expect(one == two, "uploads go on without a change: \(one) -> \(two)")
        #expect(a.browser.sync.waiting == 0 && b.browser.sync.waiting == 0, "\(a.browser.sync.waiting) \(b.browser.sync.waiting)")
        await a.restart()
        #expect(a.browser.sync.isOn, "sync is off after a restart")
        #expect(a.browser.shelf.marks.first?.note == kept && b.browser.shelf.marks.first?.note == kept)
    }
    @Test func aSharedFileWithHugeLettersIsCut() async throws {
        let (a, b, cloud) = await two()
        let fat = String(repeating: "a" + String(repeating: "\u{0301}", count: 200), count: 300)
        let json = try JSONSerialization.data(withJSONObject: ["format": "aere-space", "version": 1, "kind": "space", "name": "Recipes", "pinned": [["title": fat, "url": "https://ok.example.com/"]], "today": []] as [String: Any])
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).html")
        try Data((SharedSpaceCodec.tagOpen + String(decoding: json, as: UTF8.self) + SharedSpaceCodec.tagClose).utf8).write(to: file)
        let share = try PhoneShare.read(file).get()
        a.browser.change { $0.add(share) }
        for _ in 0..<3 { await a.sync(); await b.sync() }
        let one = cloud.changes(since: 0).tag
        for _ in 0..<3 { await a.sync(); await b.sync() }
        #expect(one == cloud.changes(since: 0).tag, "uploads go on: \(one) -> \(cloud.changes(since: 0).tag)")
        #expect(b.pinned("Recipes").count == 1, "never arrives")
        await a.restart()
        #expect(a.browser.sync.isOn, "sync is off after a restart")
    }
    @Test func aHugeNameOfASharedSpaceIsCut() async throws {
        let (a, b, _) = await two()
        let fat = String(repeating: "a" + String(repeating: "\u{0301}", count: 1_000), count: 60)
        let share = try #require(PhoneShare(SharedSpaceDocument(kind: .space, name: String(SharedSpaceText.line(fat).prefix(60)), pinned: [.tab("x", URL(string: "https://ok.example.com/")!)])))
        a.browser.change { $0.add(share) }
        for _ in 0..<3 { await a.sync(); await b.sync() }
        #expect(b.spaces.count == a.spaces.count, "\(b.spaces.count) \(a.spaces.count)")
        await a.restart()
        #expect(a.browser.sync.isOn, "sync is off after a restart")
    }
    @Test func whatWasDeletedLongAgoSparesWhatWasWrittenSince() {
        let now = Date(), id = UUID(), home = UUID(), parts = Set(SyncPart.allCases)
        func things(_ text: String?) -> [SyncEntity] {
            [SyncEntity(kind: .profile, id: home.uuidString, fields: ["name": "Home"], list: "profile")] + (text.map { [ShelfNote(id: id, profile: home, body: note($0), made: now, changed: now).entity] } ?? [])
        }
        let name = SyncKind.note.recordName(id.uuidString)
        var there = SyncLedger(mac: "THERE"), here = SyncLedger(mac: "HERE")
        there.observe(things("Plan"), parts: parts, now: now)
        for r in there.records.values { here.merge(name: r.name, payload: r.payload, server: Data("1".utf8)) }
        here.didApply(things("Plan"), parts: parts)
        here.observe(things("Plan and a lot more"), parts: parts, now: now + 60)
        there.observe(things(nil), parts: parts, now: now + 120)
        there.settle(now: now + 40 * 86_400)
        here.merge(name: name, payload: there.records[name]!.payload, server: Data("2".utf8))
        here.settle(now: now + 40 * 86_400)
        let plan = here.plan(parts), spared = here.takeSpared()
        #expect(!plan.removals.contains { $0.kind == .note } || spared.map(\.title) == ["Plan and a lot more"], "deleted, nothing kept")
    }

    // Random: every text that nobody who saw it wrote over or deleted is still there, everywhere, once.
    @Test(arguments: 0..<60) func nothingIsLostWhateverHappens(seed: Int) async throws {
        struct R: RandomNumberGenerator { var s: UInt64; mutating func next() -> UInt64 { s &+= 0x9E3779B97F4A7C15; var z = s; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return z ^ (z >> 31) } }
        var r = R(s: UInt64(seed) &* 7919 &+ 13)
        let (a, b, cloud) = await two(); let c = Device(cloud, "Third"); await c.join()
        let all = [a, b, c]
        var alive = Set<String>(), n = 0, log: [String] = []
        func seen(_ d: Device, _ id: UUID) -> String? { d.browser.shelf.notes.first { $0.id == id }?.title }
        let one = UUID(); alive.insert("t0"); a.browser.changeShelf { $0.write(note("t0"), to: one, profile: profile(a)) }
        for d in all { await d.sync() }
        for _ in 0..<22 {
            let i = Int.random(in: 0..<3, using: &r), d = all[i]
            let ids = d.browser.shelf.notes.map(\.id).sorted { $0.uuidString < $1.uuidString }
            switch Int.random(in: 0..<10, using: &r) {
            case 0 where Bool.random(using: &r):
                n += 1; let t = "t\(n)"; alive.insert(t); log.append("\(i) new \(t)")
                d.browser.changeShelf { $0.write(note(t), to: UUID(), profile: profile(d)) }
            case 2...4:
                guard let id = ids.randomElement(using: &r) else { continue }
                n += 1; let t = "t\(n)", old = seen(d, id)!; log.append("\(i) \(old) -> \(t)")
                alive.remove(old); alive.insert(t)
                d.browser.changeShelf { $0.write(note(t), to: id, profile: profile(d)) }
            case 5:
                guard let id = ids.randomElement(using: &r) else { continue }
                let old = seen(d, id)!; log.append("\(i) del \(old)"); alive.remove(old)
                d.browser.changeShelf { $0.remove([id]) }
            case 6: d.transport.isOffline.toggle(); log.append("\(i) offline \(d.transport.isOffline)")
            case 7: log.append("\(i) restart"); await d.restart()
            default: log.append("\(i) sync"); await d.sync()
            }
            try await Task.sleep(for: .milliseconds(2))
        }
        all.forEach { $0.transport.isOffline = false }
        for _ in 0..<5 { for d in all { await d.sync() } }
        let have = all.map { Set(notes($0)) }
        let missing = alive.subtracting(have[0])
        #expect(missing.isEmpty, "lost \(missing) had \(have[0]): \(log.joined(separator: "; "))")
        #expect(have[0] == have[1] && have[1] == have[2], "not the same: \(log.joined(separator: "; "))")
        for d in all { #expect(d.browser.sync.waiting == 0) ; #expect(notes(d).count == Set(notes(d)).count, "twice: \(notes(d)) \(log.joined(separator: "; "))") }
        let tag = cloud.changes(since: 0).tag
        for d in all { await d.sync() }
        #expect(tag == cloud.changes(since: 0).tag)
    }

    /// Whatever else is too long for a field: the record stays one that every device can read.
    @Test func noFieldIsTooLongToBeRead() {
        var ledger = SyncLedger(mac: "HERE")
        let id = UUID().uuidString
        ledger.observe([SyncEntity(kind: .keyword, id: id, fields: ["keyword": "x", "url": String(repeating: "\u{E9}", count: 40_000)])], parts: Set(SyncPart.allCases), now: Date())
        #expect(ledger.records.values.allSatisfy { $0.payload.fields.values.allSatisfy { ($0.value?.utf8.count ?? 0) <= SyncPayload.maxValueLength } })
    }

    @Test func lettersAreCountedBySizeToo() {
        #expect(SharedSpaceText.cut("abc", 2, bytes: 10) == "ab")
        #expect(SharedSpaceText.cut("\u{E9}\u{E9}", 5, bytes: 3) == "\u{E9}")
        #expect(SyncShelf.together("a", "b") == "a\nb" && SyncShelf.together("a\nb", "b") == "a\nb" && SyncShelf.together("b", "a\nb") == "a\nb")
    }

    /// Bug class: the device whose page was the one to go lost what only it had with it (a Mac's saved copy goes by the page's id).
    @Test(arguments: 0..<6) func aPageThatWasJoinedElsewhereKeepsItsIdHere(_: Int) async throws {
        let (a, b, _) = await two()
        func add(_ d: Device) throws -> UUID {
            d.browser.changeShelf { _ = $0.readLater(Self.page, title: "Paper", excerpt: "", profile: d.browser.sidebar.space.profile) }
            return try #require(d.browser.shelf.pages.first?.id)
        }
        let here = try add(a), there = try add(b)
        await a.sync()
        a.transport.isOffline = true
        for _ in 0..<2 { await b.sync() }
        a.transport.isOffline = false
        for _ in 0..<3 { await a.sync(); await b.sync() }
        #expect(a.browser.shelf.pages.map(\.id) == [here] && b.browser.shelf.pages.map(\.id) == [there])
        #expect(a.browser.sync.waiting == 0 && b.browser.sync.waiting == 0)
        a.browser.changeShelf { $0.setRead(true, here) }
        await a.sync()
        await b.sync()
        #expect(b.browser.shelf.pages.first?.read != nil)
        b.browser.changeShelf { $0.remove([there]) }
        await b.sync()
        await a.sync()
        #expect(a.browser.shelf.pages.isEmpty)
    }

    /// Bug class (the Mac): what came in and couldn't be written, on a full disk, was taken for something the person deleted.
    @Test func whatCouldNotBeWrittenIsNotDeleted() throws {
        let now = Date(), home = UUID(), id = UUID(), parts = Set(SyncPart.allCases)
        let profile = SyncEntity(kind: .profile, id: home.uuidString, fields: ["name": "Home"], list: "profile")
        func entity(_ text: String) -> SyncEntity { ShelfNote(id: id, profile: home, body: note(text), made: now, changed: now).entity }
        var there = SyncLedger(mac: "THERE"), here = SyncLedger(mac: "HERE")
        func bring(_ text: String, at time: Date) {
            there.observe([profile, entity(text)], parts: parts, now: time)
            for r in there.records.values { here.merge(name: r.name, payload: r.payload, server: Data("1".utf8)) }
        }
        bring("Plan", at: now)
        // It wasn't there before.
        here.didApply([profile, entity("Plan")], parts: parts)
        here.notWritten(.note, id: id.uuidString, stillAs: nil)
        here.observe([profile], parts: parts, now: now + 1)
        #expect(here.records.values.allSatisfy { $0.isAlive && !$0.needsUpload })
        #expect(here.plan(parts).puts.contains { $0.kind == .note })
        here.didApply([profile, entity("Plan")], parts: parts)
        #expect(here.plan(parts).isEmpty)
        // An older one is still there: it isn't sent as something new.
        bring("Plan B", at: now + 2)
        here.didApply([profile, entity("Plan B")], parts: parts)
        here.notWritten(.note, id: id.uuidString, stillAs: entity("Plan"))
        here.observe([profile, entity("Plan")], parts: parts, now: now + 3)
        #expect(here.records.values.allSatisfy { !$0.needsUpload } && here.takeSpared().isEmpty)
        #expect(here.plan(parts).puts.compactMap(ShelfNote.init).map(\.title) == ["Plan B"])
        // Deleted there, and it couldn't be deleted here.
        here.didApply([profile, entity("Plan B")], parts: parts)
        there.observe([profile], parts: parts, now: now + 4)
        for r in there.records.values { here.merge(name: r.name, payload: r.payload, server: Data("2".utf8)) }
        here.didApply([profile], parts: parts)
        here.notWritten(.note, id: id.uuidString, stillAs: entity("Plan B"))
        here.observe([profile, entity("Plan B")], parts: parts, now: now + 5)
        #expect(here.plan(parts).removals.map(\.id) == [id.uuidString])
    }
}

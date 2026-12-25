import Foundation
import Testing
@testable import AereBrowserKit

@MainActor struct OpenTabsTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let own = SyncKind.mac.recordName("ONE"), space = UUID().uuidString

    private func tab(_ address: String, _ title: String = "Page", space: String? = nil) -> SyncTab { SyncTab(address: address, title: title, space: space ?? self.space)! }
    private func ledger(_ id: String = "ONE") -> SyncLedger {
        var ledger = SyncLedger(mac: id)
        ledger.write(SyncKind.mac.recordName(id), ["name": "\(id) Mac", "seen": String(Int64(start.timeIntervalSince1970 * 1000))], now: start)
        return ledger
    }
    /// What another device reads of it.
    private func read(_ ledger: SyncLedger, now: Date? = nil) -> [SyncTabDevice] {
        var other = SyncLedger(mac: "TWO"), reader = SyncTabReader()
        for record in ledger.records.values { other.merge(name: record.name, payload: SyncPayload.decode(record.payload.encoded), server: nil) }
        return reader.devices(in: &other, besides: SyncKind.mac.recordName("TWO"), now: now ?? start)
    }

    // MARK: The list in a record

    @Test func comesOutAsItWentIn() {
        var ledger = ledger(), sender = SyncTabSender()
        let tabs = [tab("https://a.example.com/x?y=1#z", "Quotes \" and \\ and 日本 👩‍👧"), tab("http://b.example.com/", "")]
        #expect(sender.note(tabs, as: own, kind: .laptop, in: &ledger, .leaving, now: start) == nil)
        let devices = read(ledger)
        #expect(devices.map(\.name) == ["ONE Mac"])
        #expect(devices.first?.kind == .laptop)
        #expect(devices.first?.tabs == tabs)
    }

    /// Longer than one field may be: an Aere would skip the whole record, and with it who is on the list.
    @Test func manyTabsStayReadableForEveryAere() {
        var ledger = ledger(), sender = SyncTabSender()
        let long = String(repeating: "\"é", count: 60)
        let tabs = (0..<400).map { tab("https://example.com/\($0)?" + String(repeating: "q", count: 300), long) }
        _ = sender.note(tabs, as: own, kind: .desktop, in: &ledger, .leaving, now: start)
        let payload = ledger.records[own]!.payload
        #expect(SyncPayload.decode(payload.encoded) == payload)
        #expect(payload.encoded.count < 400_000)
        let there = read(ledger).first?.tabs ?? []
        #expect(there.count > 100)
        #expect(there == Array(tabs.prefix(there.count)))
        // Fewer again: nothing of the long list is left.
        _ = sender.note([tabs[0]], as: own, kind: .desktop, in: &ledger, .leaving, now: start + 500)
        #expect(read(ledger).first?.tabs == [tabs[0]])
        #expect(SyncTabFields.pieces(in: ledger.records[own]!.payload).count == 1)
    }

    @Test func onlyWebsitesWithoutPasswords() {
        #expect(SyncTab(address: "https://me:secret@example.com/", title: "", space: "")?.url.absoluteString == "https://example.com/")
        for address in ["file:///etc/passwd", "javascript:alert(1)", "about:blank", "aere://settings", "https://example.com/" + String(repeating: "a", count: 2000)] {
            #expect(SyncTab(address: address, title: "", space: "") == nil)
        }
        // What comes in is looked at the same way.
        let piece = #"[{"u":"javascript:alert(1)","t":"x","s":"s"},{"u":"https://ok.example.com/","t":"a\nb","s":"s"}]"#
        #expect(SyncTabFields.unpack([piece, "not a list"]).map(\.title) == ["a b"])
    }

    // MARK: When it goes out

    @Test func aPageThatIsReadDoesntSendAllTheTime() {
        var ledger = ledger(), sender = SyncTabSender(), sent = 0, now = start
        ledger.write(own, [:], now: now)
        var last = SyncTabFields.pieces(in: ledger.records[own]!.payload)
        // Another address every five seconds, for an hour.
        for step in 0..<720 {
            now = start + Double(step) * 5
            _ = sender.note([tab("https://example.com/\(step)")], as: own, kind: .laptop, in: &ledger, .inFront, now: now)
            let new = SyncTabFields.pieces(in: ledger.records[own]!.payload)
            if new != last { sent += 1; last = new }
        }
        #expect((25...31).contains(sent), "\(sent)")
    }

    @Test func newTabsGoSoonAndWhenThePersonLeaves() {
        var ledger = ledger(), sender = SyncTabSender()
        let one = [tab("https://one.example.com/")], two = one + [tab("https://two.example.com/")]
        #expect(sender.note(one, as: own, kind: .laptop, in: &ledger, .inFront, now: start) == start + 10)
        #expect(read(ledger).isEmpty)
        #expect(sender.note(one, as: own, kind: .laptop, in: &ledger, .inFront, now: start + 10) == nil)
        #expect(read(ledger).first?.tabs == one)
        #expect(sender.note(two, as: own, kind: .laptop, in: &ledger, .inFront, now: start + 20) == start + 130)
        #expect(sender.note(two, as: own, kind: .laptop, in: &ledger, .leaving, now: start + 21) == nil)
        #expect(read(ledger).first?.tabs == two)
        #expect(sender.note(one, as: own, kind: .laptop, in: &ledger, .behind, now: start + 30) == start + 3621)
        // Nothing new after all.
        #expect(sender.note(two, as: own, kind: .laptop, in: &ledger, .behind, now: start + 40) == nil)
    }

    /// Back and forth between two apps, with another page each time.
    @Test func goingToAnotherAppSendsSoonButNotEachTime() {
        var ledger = ledger(), sender = SyncTabSender(), sent = 0
        for step in 0..<60 {
            let before = ledger.records[own]!.payload
            let due = sender.note([tab("https://example.com/\(step)")], as: own, kind: .laptop, in: &ledger, .aside, now: start + Double(step) * 5)
            if ledger.records[own]!.payload != before { sent += 1 } else { #expect(due! <= start + Double(step) * 5 + 30) }
        }
        #expect(sent == 10)
    }

    @Test func anotherTitleGoesAlong() {
        var ledger = ledger(), sender = SyncTabSender()
        _ = sender.note([tab("https://one.example.com/", "One")], as: own, kind: .laptop, in: &ledger, .leaving, now: start)
        let renamed = [tab("https://one.example.com/", "(1) One")], before = ledger.records[own]!.payload
        #expect(sender.note(renamed, as: own, kind: .laptop, in: &ledger, .inFront, now: start + 1000) == nil)
        #expect(sender.note(renamed, as: own, kind: .laptop, in: &ledger, .leaving, now: start + 60) == nil)
        #expect(ledger.records[own]!.payload == before)
        _ = sender.note(renamed, as: own, kind: .laptop, in: &ledger, .leaving, now: start + 1000)
        #expect(read(ledger, now: start + 1000).first?.tabs == renamed)
    }

    // MARK: Devices that are gone

    @Test func aDeviceNobodyUsesGoesAndComesBack() {
        var ledger = ledger(), sender = SyncTabSender(), reader = SyncTabReader(), other = SyncLedger(mac: "TWO")
        let tabs = [tab("https://one.example.com/")], later = start + 31 * 24 * 3600
        _ = sender.note(tabs, as: own, kind: .laptop, in: &ledger, .leaving, now: start)
        other.merge(name: own, payload: ledger.records[own]!.payload, server: nil)
        #expect(reader.devices(in: &other, besides: "mac.TWO", now: start + 3 * 24 * 3600).first?.age(now: start + 3 * 24 * 3600) == "3 days ago")
        #expect(reader.devices(in: &other, besides: "mac.TWO", now: later).isEmpty)
        #expect(SyncTabFields.pieces(in: other.records[own]!.payload).isEmpty, "not kept in iCloud either")
        #expect(other.records[own]?.isAlive == true)
        ledger.merge(name: own, payload: other.records[own]!.payload, server: nil)
        _ = sender.note(tabs, as: own, kind: .laptop, in: &ledger, .leaving, now: later)
        other.merge(name: own, payload: ledger.records[own]!.payload, server: nil)
        #expect(reader.devices(in: &other, besides: "mac.TWO", now: later).first?.tabs == tabs)
    }

    /// A clock that is a month off: the list isn't shown, but nobody clears and sends it again without end.
    @Test(arguments: [40.0, -40.0]) func aWrongClockDoesntGoBackAndForth(days: Double) {
        let away = days * 24 * 3600, two = SyncKind.mac.recordName("TWO"), tabs = [tab("https://one.example.com/")]
        var one = ledger(), other = SyncLedger(mac: "TWO"), sender = SyncTabSender(), reader = SyncTabReader(), changes = 0
        for step in 0..<360 {
            let now = start + Double(step) * 10
            let before = one.records[own]!.payload
            _ = sender.note(tabs, as: own, kind: .laptop, in: &one, .inFront, now: now)
            if one.records[own]!.payload != before { changes += 1 }
            other.merge(name: own, payload: one.records[own]!.payload, server: nil)
            let sent = other.records[own]!.payload
            _ = reader.devices(in: &other, besides: two, now: now + away)
            if other.records[own]!.payload != sent { changes += 1 }
            one.merge(name: own, payload: other.records[own]!.payload, server: nil)
        }
        #expect(changes <= 3, "\(changes)")
        #expect(reader.devices(in: &other, besides: two, now: start + 3600).first?.tabs == tabs)
    }

    // MARK: Phones

    private func pair() async -> (Device, Device) {
        let cloud = cloudWithAMac(), one = Device(cloud, "One"), two = Device(cloud, "Two")
        await one.join()
        await two.join()
        return (one, two)
    }

    @Test func showsWhatIsOpenOnTheOtherInItsSpace() async {
        let (one, two) = await pair()
        let home = one.space("Everyday").id, work = one.space("Work").id
        one.browser.change {
            $0.open(URL(string: "https://first.example.com/"), title: "First", in: home, now: start)
            $0.open(URL(string: "https://second.example.com/"), title: "Second", in: home, now: start + 1)
            $0.open(URL(string: "https://desk.example.com/"), title: "Desk", in: work, now: start + 2)
            $0.open(nil, in: work)
        }
        await one.sync()
        await two.sync()
        let devices = two.browser.devices(in: two.space("Everyday").id)
        #expect(devices.map(\.name) == ["One"])
        #expect(devices.first?.kind == .phone)
        #expect(devices.first?.age == nil)
        #expect(devices.first?.tabs.map(\.title) == ["Second", "First"], "the one used last first")
        #expect(two.browser.devices(in: two.space("Work").id).first?.tabs.map(\.title) == ["Desk"])
        #expect(two.browser.sidebar.today(in: two.space("Everyday").id).isEmpty, "a list, not tabs of this one")
        #expect(one.browser.devices(in: home).isEmpty)
    }

    /// Everything of one device closed, or its list lost: the other keeps its tabs.
    @Test func nothingClosesOnTheOther() async {
        let (one, two) = await pair()
        for device in [one, two] { device.browser.change { $0.open(URL(string: "https://same.example.com/"), title: "Same") } }
        await one.sync()
        await two.sync()
        one.browser.change { $0.clearToday(in: $0.current) }
        await one.sync()
        await two.sync()
        #expect(two.browser.sidebar.today(in: two.browser.sidebar.current).count == 1)
        #expect(two.browser.sync.others.isEmpty)
        #expect(two.browser.sidebar.pinned(in: two.space("Everyday").id).count == 3)
    }

    @Test func aSpaceThatWasMatchedIsTheSameOne() async {
        let cloud = cloudWithAMac(), one = Device(cloud, "One"), two = Device(cloud, "Two")
        await one.join()
        // Its own "Work", made before it joined, under another id.
        two.browser.change { sidebar in
            var home = sidebar.space
            home.name = "Work"
            sidebar.putSpace(home)
            sidebar.open(URL(string: "https://desk.example.com/"), title: "Desk")
        }
        await two.join()
        await two.sync()
        await one.sync()
        #expect(one.space("Work").id != two.space("Work").id)
        #expect(one.browser.devices(in: one.space("Work").id).first?.tabs.map(\.title) == ["Desk"])
        #expect(one.browser.devices(in: one.space("Everyday").id).isEmpty)
    }

    @Test func aSpaceThatIsntHereStandsInTheFirst() {
        let device = SyncTabDevice(id: "A", name: "A", kind: .laptop, seen: start, tabs: [tab("https://a.example.com/", space: "gone"), tab("https://b.example.com/", space: "two")])
        #expect([device].open(in: "one", of: ["one", "two"]).first?.tabs.map(\.space) == ["gone"])
        #expect([device].open(in: "two", of: ["one", "two"]).first?.tabs.map(\.space) == ["two"])
        #expect([device].open(in: "three", of: ["one", "two", "three"]).isEmpty)
    }

    @Test func offMeansNothingGoesAndNothingShows() async {
        let (one, two) = await pair()
        one.browser.change { $0.open(URL(string: "https://one.example.com/"), title: "One") }
        two.browser.change { $0.open(URL(string: "https://two.example.com/"), title: "Two") }
        await one.sync()
        await two.sync()
        await one.sync()
        #expect(one.browser.sync.others.count == 1 && two.browser.sync.others.count == 1)
        one.browser.sync.setSharesTabs(false)
        await one.sync()
        await two.sync()
        #expect(one.browser.sync.others.isEmpty && two.browser.sync.others.isEmpty)
        await one.restart()
        #expect(!one.browser.sync.sharesTabs)
        await one.browser.sync.turnOff()
        #expect(!one.browser.sync.sharesTabs, "also when sync is turned on again")
        await two.browser.sync.turnOff()
        await one.join()
        #expect(one.browser.sync.others.isEmpty)
        await one.restart()
        #expect(!one.browser.sync.sharesTabs, "and after the next start")
        one.browser.sync.setSharesTabs(true)
        await one.restart()
        #expect(one.browser.sync.sharesTabs)
    }

    @Test func aPhoneThatLeavesTakesItsListAlong() async {
        let (one, two) = await pair()
        one.browser.change { $0.open(URL(string: "https://one.example.com/"), title: "One") }
        await one.sync()
        await two.sync()
        #expect(two.browser.sync.others.count == 1)
        await one.browser.sync.turnOff()
        await two.sync()
        #expect(two.browser.sync.others.isEmpty)
        #expect(!two.transport.cloud.changes(since: 0).records.contains { $0.payload.map { !SyncTabFields.pieces(in: $0).isEmpty && $0["name"] == "One" } ?? false })
        #expect(one.browser.sidebar.today(in: one.browser.sidebar.current).count == 1)
    }

    /// Only what is shown from another device takes the place of the same page in History.
    @Test func historyKeepsWhatTheDevicesDontShow() async {
        let (one, two) = await pair()
        let pages = (1...5).map { URL(string: "https://bread.example.com/\($0)")! }
        for page in pages { one.browser.change { $0.open(page, title: "Bread \(page.lastPathComponent)") } }
        for page in pages { two.browser.store.visited(page, title: "Bread \(page.lastPathComponent)", profile: two.space("Everyday").profile) }
        await one.sync()
        await two.sync()
        let rows = await two.browser.rows(for: "bread")
        #expect(rows.filter { $0.kind == .elsewhere }.count == 2)
        #expect(rows.filter { $0.kind == .history }.count >= 1)
        #expect(Set(rows.compactMap(\.page)).count == rows.compactMap(\.page).count)
    }

    @Test func opensOnceAndIsFound() async {
        let (one, two) = await pair()
        one.browser.change { $0.open(URL(string: "https://recipes.example.com/soup"), title: "Pumpkin soup") }
        await one.sync()
        await two.sync()
        let rows = await two.browser.rows(for: "pumpkin")
        #expect(rows.first { $0.kind == .elsewhere }?.detail == "On One")
        let home = two.space("Everyday").id, tab = two.browser.devices(in: home)[0].tabs[0]
        let first = two.browser.change { $0.openElsewhere(tab.url, title: tab.title, in: home) }
        two.browser.change { $0.open(URL(string: "https://other.example.com/"), title: "Other") }
        #expect(two.browser.change { $0.openElsewhere(tab.url, title: tab.title, in: home) } == first)
        #expect(two.browser.sidebar.selected?.id == first)
        #expect(await two.browser.rows(for: "pumpkin").contains { $0.kind == .elsewhere } == false, "it is open here")
    }
}

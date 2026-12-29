import Foundation
import Testing
@testable import AereBrowserKit

/// A phone, or what stands in for a Mac: both decide with the same ledger and the same rules.
@MainActor final class Device {
    let folder: URL
    let transport: PracticeSyncTransport
    let machine: String
    private(set) var browser: PhoneBrowser
    /// Its own: tests run beside each other, and a search engine chosen in one was the first choice of a phone in another.
    private let suite = "aere-browser-tests-\(UUID().uuidString)"
    private let defaults: UserDefaults

    /// `folder`: goes on with what another one kept.
    init(_ cloud: PracticeCloud, _ name: String = "iPhone", machine: String = UUID().uuidString, folder: URL? = nil) {
        self.folder = folder ?? FileManager.default.temporaryDirectory.appending(path: "aere-test-\(UUID().uuidString)")
        transport = PracticeSyncTransport(cloud: cloud)
        self.machine = machine
        defaults = UserDefaults(suiteName: suite)!
        browser = PhoneBrowser(folder: self.folder, transport: transport, phoneName: name, machine: { machine }, defaults: defaults)
    }
    deinit {
        try? FileManager.default.removeItem(at: folder)
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    var file: URL { folder.appending(path: "browser.sqlite") }
    var spaces: [String] { browser.sidebar.spaces.map(\.name) }
    func space(_ name: String) -> PhoneSpace { browser.sidebar.spaces.first { $0.name == name }! }
    func pinned(_ space: String, in folder: UUID? = nil) -> [String] { browser.sidebar.pinned(in: self.space(space).id, folder: folder).map(\.shownTitle) }

    @discardableResult func pin(_ title: String, _ url: String, folder: UUID? = nil) -> UUID {
        browser.change {
            let id = $0.open(URL(string: url), title: title)
            $0.pin(id, folder: folder)
            return id
        }
    }

    /// What is only decided a moment after a change, now.
    func sync() async {
        await browser.sync.sleep()
        browser.sync.wake()
        await settle()
        transport.exchange()
        transport.exchange()
    }

    func settle() async { for _ in 0..<20 { await Task.yield() } }

    func join() async {
        guard case .found = await browser.sync.look() else { Issue.record("nothing in iCloud"); return }
        #expect(await browser.sync.turnOn())
        await sync()
    }

    /// The app is stopped and opened again. `isStopped`: it was already, and its file was changed since.
    func restart(machine: String? = nil, isStopped: Bool = false) async {
        if !isStopped { await browser.sleep() }
        transport.stop()
        let machine = machine ?? self.machine
        browser = PhoneBrowser(folder: folder, transport: transport, phoneName: "iPhone", machine: { machine }, defaults: defaults)
        browser.wake()
        await settle()
    }
}

/// iCloud as a Mac fills it.
@MainActor func cloudWithAMac() -> PracticeCloud {
    let cloud = PracticeCloud()
    var ledger = SyncLedger(mac: "MAC")
    let profile = UUID().uuidString, work = UUID().uuidString, home = UUID().uuidString, folder = UUID().uuidString
    func tab(_ title: String, _ url: String, _ space: String, parent: String? = nil) -> SyncEntity {
        SyncEntity(kind: .item, id: UUID().uuidString, fields: ["section": "pinned", "type": "tab", "title": title, "url": url, "space": space, "profile": nil, "parent": parent, "name": nil],
                   list: "pinned|\(space)|\(parent ?? "")")
    }
    let entities = [
        SyncEntity(kind: .profile, id: profile, fields: ["name": "Personal"], list: "profile"),
        SyncEntity(kind: .space, id: home, fields: ["name": "Everyday", "profile": profile, "theme": "paper", "color": nil, "icon": nil], list: "space"),
        SyncEntity(kind: .space, id: work, fields: ["name": "Work", "profile": profile, "theme": "paper", "color": nil, "icon": nil], list: "space"),
        tab("Mail", "https://mail.example.com/", home), tab("News", "https://news.example.com/", home),
        SyncEntity(kind: .item, id: folder, fields: ["section": "pinned", "type": "folder", "title": "Trip", "space": home, "profile": nil, "parent": nil], list: "pinned|\(home)|"),
        tab("Map", "https://map.example.com/", home, parent: folder), tab("Board", "https://board.example.com/", work),
        SyncEntity(kind: .item, id: UUID().uuidString, fields: ["section": "favorite", "type": "tab", "title": "Music", "url": "https://music.example.com/", "space": nil, "profile": profile, "parent": nil, "name": nil],
                   list: "favorite|\(profile)"),
    ]
    _ = ledger.observe(entities, parts: [.sidebar], now: Date())
    ledger.write(SyncKind.mac.recordName("MAC"), ["name": "Desk Mac", "seen": "1"], now: Date())
    for name in ledger.waiting { if let record = ledger.records[name] { _ = cloud.save(SyncCloudRecord(name: name, payload: record.payload)) } }
    return cloud
}

/// The same throws for the same start.
struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

@MainActor struct SyncTests {
    @Test func nothingInICloudIsNotStartedByThePhone() async {
        let cloud = PracticeCloud(), phone = Device(cloud)
        #expect(await phone.browser.sync.look() == .nothing)
        #expect(await phone.browser.sync.turnOn() == false)
        #expect(cloud.changes(since: 0).records.isEmpty)
    }

    @Test func joiningBringsTheMacsSpaces() async {
        let phone = Device(cloudWithAMac())
        phone.browser.change { $0.open(URL(string: "https://kept.example.com"), title: "Kept") }
        guard case .found(let spaces, let tabs, let mac) = await phone.browser.sync.look() else { return #expect(Bool(false)) }
        #expect(spaces.map(\.name) == ["Everyday", "Work"])
        #expect(spaces.map(\.tabs) == [3, 1])
        #expect(tabs == 5)
        #expect(mac == "Desk Mac")
        #expect(phone.spaces == ["Home"], "looking changes nothing")
        await phone.join()
        #expect(phone.spaces == ["Everyday", "Work"], "an untouched Home goes")
        #expect(phone.pinned("Everyday") == ["Mail", "News", "Trip"])
        let trip = phone.browser.sidebar.pinned(in: phone.space("Everyday").id)[2].id
        #expect(phone.pinned("Everyday", in: trip) == ["Map"])
        #expect(phone.browser.sidebar.profiles.count == 1)
        #expect(phone.browser.sidebar.favorites(of: phone.browser.sidebar.profiles[0].id).map(\.shownTitle) == ["Music"])
        #expect(phone.browser.sidebar.today(in: phone.browser.sidebar.current).map(\.shownTitle) == ["Kept"], "what was open stays open")
        #expect(phone.browser.sync.isUpToDate)
        #expect(phone.browser.sync.waiting == 0)
    }

    @Test func theMacsWordsForSitesAreUsedAndNotChanged() async throws {
        let cloud = cloudWithAMac()
        var mac = SyncLedger(mac: "MAC")
        func word(_ keyword: String, _ template: String) -> SyncEntity {
            SyncEntity(kind: .keyword, id: UUID().uuidString, fields: ["keyword": keyword, "name": "The \(keyword)", "template": template], list: "keyword")
        }
        var words = [word("ab", "https://ab.example/?q=%s"), word("bad", "javascript:alert(%s)"), word("gone", "https://gone.example/%s"), word("ab", "https://second.example/%s"), word("yt", "https://my.example/%s")]
        func send() {
            _ = mac.observe(words, parts: [.choices], now: Date())
            let there = cloud.changes(since: 0).records
            for name in mac.waiting { if let record = mac.records[name] { _ = cloud.save(SyncCloudRecord(name: name, payload: record.payload, server: there.first { $0.name == name }?.server)) } }
        }
        send()
        let phone = Device(cloud)
        #expect(phone.browser.sync.searches == SiteSearchEngine.defaults)
        await phone.join()
        #expect(phone.browser.sync.searches.map(\.keyword) == ["ab", "gone", "yt"], "in the Mac's order, what isn't one is left out")
        #expect(phone.browser.sync.searches.last?.template == "https://my.example/%s")
        #expect(phone.browser.sync.waiting == 0, "the phone has nothing to say about them")
        words.remove(at: 2)
        send()
        await phone.sync()
        #expect(phone.browser.sync.searches.map(\.keyword) == ["ab", "yt"])
        await phone.browser.sync.turnOff()
        #expect(phone.browser.sync.searches.map(\.keyword) == ["ab", "yt"], "what the phone has stays")
    }

    @Test func changesGoBothWays() async {
        let cloud = cloudWithAMac(), one = Device(cloud, "One"), two = Device(cloud, "Two")
        await one.join()
        await two.join()
        one.browser.change { $0.go(to: one.space("Work").id) }
        let id = one.pin("Docs", "https://docs.example.com/")
        await one.sync()
        await two.sync()
        #expect(two.pinned("Work") == ["Board", "Docs"])
        two.browser.change { $0.rename(id, to: "Handbook") }
        await two.sync()
        await one.sync()
        #expect(one.pinned("Work") == ["Board", "Handbook"])
        two.browser.change { $0.delete(id) }
        await two.sync()
        await one.sync()
        // It is what One has open, so it goes on in Today.
        #expect(one.pinned("Work") == ["Board"])
        #expect(one.browser.sidebar.today(in: one.space("Work").id).count == 1)
    }

    /// iOS doesn't say which phone it is before the first unlock after a restart.
    @Test func aPhoneThatIsntKnownYetKeepsSyncing() async {
        let phone = Device(cloudWithAMac())
        await phone.join()
        await phone.restart(machine: "")
        #expect(phone.browser.sync.isOn)
        await phone.restart(machine: "another")
        #expect(!phone.browser.sync.isOn)
        #expect(phone.browser.sync.stopped == .newPhone)
    }

    /// Signed out of iCloud when the app starts, and signed in later in the Settings app: sync goes on when Aere is back in front.
    @Test func syncGoesOnAfterALaterSignIn() async {
        let phone = Device(cloudWithAMac())
        await phone.join()
        phone.transport.isSignedOut = true
        await phone.restart()
        #expect(phone.browser.sync.isOn)
        #expect(phone.browser.sync.trouble == .signedOut)
        phone.pin("Later", "https://later.example.com/")
        await phone.sync()
        #expect(phone.browser.sync.waiting > 0, "nothing goes out while nobody is signed in")
        phone.transport.isSignedOut = false
        await phone.sync()
        #expect(phone.browser.sync.trouble == nil)
        #expect(phone.browser.sync.waiting == 0)
    }

    @Test func offRenamedAndOnMakesNoSecondHome() async {
        let cloud = cloudWithAMac(), mac = Device(cloud, "Mac")
        await mac.join()
        mac.browser.change { var home = mac.space("Everyday"); home.name = "Home"; $0.putSpace(home) }
        await mac.sync()
        let phone = Device(cloud)
        await phone.join()
        await phone.browser.sync.turnOff()
        await phone.restart()
        mac.browser.change { var home = mac.space("Home"); home.name = "Family"; $0.putSpace(home) }
        await mac.sync()
        await phone.join()
        await mac.sync()
        #expect(mac.spaces.sorted() == ["Family", "Work"])
        #expect(phone.spaces.sorted() == ["Family", "Work"])
        #expect(phone.browser.sidebar.profiles.count == 1)
    }

    /// The Space was deleted on the Mac while sync was off here: it doesn't come back empty. And a backup on a new phone is the same person's.
    @Test(arguments: [false, true]) func deletedMeanwhileStaysDeleted(_ isNewPhone: Bool) async {
        let cloud = cloudWithAMac(), mac = Device(cloud, "Mac")
        await mac.join()
        let phone = Device(cloud)
        await phone.join()
        let home = phone.space("Everyday").id
        if isNewPhone { await phone.restart(machine: "new") } else { await phone.browser.sync.turnOff() }
        #expect(!phone.browser.sync.isOn)
        phone.browser.change { sidebar in for item in sidebar.items where item.space == home { sidebar.removeItem(item.id) } }
        mac.browser.change { $0.removeSpace(mac.space("Everyday").id) }
        await mac.sync()
        await phone.join()
        await mac.sync()
        #expect(mac.spaces == ["Work"])
        #expect(phone.spaces == ["Work"])
        #expect(phone.browser.sidebar.isSound)
    }

    @Test func saysWhatOnlyThePhoneHas() async {
        let phone = Device(cloudWithAMac())
        phone.browser.change { sidebar in
            var home = sidebar.space
            home.name = "Therapy"
            sidebar.putSpace(home)
            _ = sidebar.makeFolder("Lawyers", in: home.id)
        }
        _ = await phone.browser.sync.look()
        #expect(phone.browser.sync.own.words == "1 folder and the Space Therapy")
        let new = Device(cloudWithAMac())
        _ = await new.browser.sync.look()
        #expect(new.browser.sync.own.isEmpty, "an untouched Home isn't worth a question")
    }

    /// Another person's iCloud, or a phone with pins of its own: they can stay behind.
    @Test func joiningWithoutWhatIsPinnedHere() async {
        let first = cloudWithAMac(), phone = Device(first)
        await phone.join()
        phone.pin("Mine", "https://mine.example.com/")
        phone.browser.change { $0.open(URL(string: "https://open.example.com"), title: "Open") }
        await phone.sync()
        let website = phone.browser.sidebar.profiles[0].website
        await phone.browser.sync.turnOff()
        let second = cloudWithAMac(), other = Device(second), before = second.changes(since: 0).records.count
        await other.join()
        let moved = Device(second, folder: phone.folder)
        guard case .found = await moved.browser.sync.look() else { return #expect(Bool(false)) }
        #expect(moved.browser.sync.own.words == "1 pinned tab")
        #expect(await moved.browser.sync.turnOn(keepsOwn: false))
        await moved.sync()
        await other.sync()
        #expect(moved.spaces == ["Everyday", "Work"])
        #expect(moved.pinned("Everyday") == ["Mail", "News", "Trip"])
        #expect(moved.browser.sidebar.today(in: moved.browser.sidebar.current).map(\.shownTitle) == ["Open"])
        #expect(moved.browser.sidebar.profiles.map(\.website) == [website], "its sign-ins stay")
        #expect(other.pinned("Everyday") == ["Mail", "News", "Trip"])
        #expect(second.changes(since: 0).records.filter { ["profile", "space", "item"].contains($0.name.prefix { $0 != "." }) }.count <= before)
        #expect(moved.browser.sidebar.isSound)
    }

    /// What a Mac deleted while sync was off here goes, and nobody is told that their Macs get it.
    @Test func whatAMacDeletedMeanwhileIsntOfferedToTheMacs() async {
        let cloud = cloudWithAMac(), phone = Device(cloud), other = Device(cloud)
        await phone.join()
        await other.join()
        await phone.browser.sync.turnOff()
        let news = other.browser.sidebar.pinned(in: other.space("Everyday").id).first { $0.shownTitle == "News" }!
        other.browser.change { sidebar in
            sidebar.apply(SyncPlan(removals: [SyncPlan.Removal(kind: .item, id: news.id.uuidString),
                                              SyncPlan.Removal(kind: .space, id: sidebar.spaces.first { $0.name == "Work" }!.id.uuidString)]))
        }
        await other.sync()
        #expect(other.spaces == ["Everyday"] && other.pinned("Everyday") == ["Mail", "Trip"])
        guard case .found = await phone.browser.sync.look() else { return #expect(Bool(false)) }
        #expect(phone.browser.sync.own.isEmpty, "\(phone.browser.sync.own.words)")
        // But a tab pinned there since is only here.
        phone.browser.change { $0.go(to: phone.space("Work").id) }
        phone.pin("Mine", "https://mine.example.com/")
        guard case .found = await phone.browser.sync.look() else { return #expect(Bool(false)) }
        #expect(phone.browser.sync.own.words == "1 pinned tab")
        #expect(await phone.browser.sync.turnOn())
        await phone.sync()
        await other.sync()
        await phone.sync()
        #expect(phone.browser.sidebar.items.contains { $0.shownTitle == "Mine" }, "\(phone.spaces)")
        #expect(other.browser.sidebar.items.contains { $0.shownTitle == "Mine" }, "\(other.spaces)")
        #expect(!other.browser.sidebar.items.contains { $0.shownTitle == "News" || $0.shownTitle == "Board" }, "\(other.browser.sidebar.items.map(\.shownTitle))")
    }

    @Test func aPageThatIsReadStaysWhenAMacDeletesItsSpace() {
        var sidebar = PhoneSidebar()
        sidebar.open(URL(string: "https://home.example/"), title: "Home")
        let home = sidebar.current, work = PhoneSpace(id: UUID(), name: "Work", profile: sidebar.space.profile)
        sidebar.putSpace(work)
        sidebar.go(to: work.id)
        let read = sidebar.open(URL(string: "https://read.example/"), title: "Read")
        sidebar.removeSpace(work.id)
        #expect(sidebar.current == home && sidebar.selected?.id == read && sidebar.isSound)
        // Read on in another Space: nothing changes there.
        sidebar.putSpace(work)
        sidebar.removeSpace(work.id)
        #expect(sidebar.selected?.id == read)
        // With other sign-ins it waits in the list.
        let other = UUID(), away = PhoneSpace(id: UUID(), name: "Away", profile: other)
        sidebar.putProfile(other, name: "Other")
        sidebar.putSpace(away)
        sidebar.go(to: away.id)
        sidebar.open(URL(string: "https://away.example/"), title: "Away")
        sidebar.removeSpace(away.id)
        #expect(sidebar.selected?.id == read && sidebar.isSound)
    }

    /// "From Desk Mac", also when this phone was the last one to change something.
    @Test func theSpacesArentFromThisPhone() async {
        let phone = Device(cloudWithAMac(), "My iPhone")
        await phone.join()
        phone.pin("Mine", "https://mine.example.com/")
        await phone.sync()
        await phone.browser.sync.turnOff()
        guard case .found(_, _, let mac) = await phone.browser.sync.look() else { return #expect(Bool(false)) }
        #expect(mac == "Desk Mac")
    }

    /// Without what is pinned here: every profile keeps its sign-ins, and an open tab stays with its own.
    @Test func startingOverKeepsEveryProfilesSignIns() async {
        let cloud = cloudWithAMac(), other = Device(cloud), phone = Device(cloud)
        await other.join()
        let job = UUID()
        other.browser.change {
            $0.putProfile(job, name: "Job")
            $0.putSpace(PhoneSpace(id: UUID(), name: "Office", profile: job))
        }
        await other.sync()
        await phone.join()
        let website = phone.browser.sidebar.profile(phone.space("Office").profile)!.website, mine = phone.browser.sidebar.profile(phone.space("Everyday").profile)!.website
        phone.browser.change {
            $0.go(to: phone.space("Office").id)
            _ = $0.open(URL(string: "https://desk.example.com"), title: "Desk")
        }
        phone.browser.change { $0.go(to: phone.space("Everyday").id) }
        await phone.sync()
        await phone.browser.sync.turnOff()
        _ = await phone.browser.sync.look()
        #expect(await phone.browser.sync.turnOn(keepsOwn: false))
        await phone.sync()
        #expect(phone.browser.sidebar.profile(phone.space("Office").profile)?.website == website)
        #expect(phone.browser.sidebar.profile(phone.space("Everyday").profile)?.website == mine)
        #expect(phone.browser.sidebar.today(in: phone.space("Office").id).map(\.shownTitle) == ["Desk"])
        #expect(phone.browser.sidebar.space.name == "Everyday")
        #expect(phone.browser.sidebar.isSound)
    }

    /// A file that is damaged costs the phone an address, and nobody else.
    @Test func anAddressThatCantBeReadIsntSentAsNone() async {
        let cloud = cloudWithAMac(), phone = Device(cloud)
        await phone.join()
        var sidebar = phone.browser.sidebar
        let id = sidebar.pinned(in: phone.space("Everyday").id)[0].id
        sidebar.items[sidebar.items.firstIndex { $0.id == id }!].url = nil
        let entity = sidebar.syncEntities().first { $0.id == id.uuidString }
        #expect(entity != nil && entity?.fields["url"] == nil)
        phone.browser.change { $0 = sidebar }
        await phone.sync()
        let late = Device(cloud)
        await late.join()
        #expect(late.pinned("Everyday").contains("Mail"))
    }

    /// Two devices, random work, one or both away at times: the same at the end.
    @Test(arguments: 0..<40) func twoDevicesEndUpTheSame(_ seed: Int) async {
        var r = Dice(state: UInt64(seed) &* 77 &+ 5)
        let cloud = cloudWithAMac(), a = Device(cloud, "A"), b = Device(cloud, "B")
        await a.join(); await b.join()
        var mine: [UUID] = []
        let steps = 3 + seed % 40
        for step in 0..<steps {
            let d = Bool.random(using: &r) ? a : b
            if Int.random(in: 0..<6, using: &r) == 0 { d.transport.isOffline.toggle() }
            d.browser.change { s in
                let kept = s.items.filter { $0.section != .today }
                let tabs = kept.filter { $0.kind == .tab }, folders = kept.filter { $0.kind == .folder }
                let op = Int.random(in: 0..<9, using: &r)
                switch op {
                case 0, 1: let id = s.open(URL(string: "https://n\(step).example.com/")!, title: "N\(step)"); s.pin(id, folder: folders.filter { $0.space == s.current }.randomElement(using: &r)?.id); mine.append(id)
                case 2: if let t = kept.randomElement(using: &r) { s.rename(t.id, to: "R\(step)") }
                case 3: if let t = tabs.randomElement(using: &r) { s.delete(t.id) }
                case 4: if let t = folders.randomElement(using: &r) { s.delete(t.id) }
                case 5: if let t = tabs.randomElement(using: &r) { s.favorite(t.id) }
                case 6: _ = s.makeFolder("F\(step)", in: s.current)
                case 7: if let t = tabs.randomElement(using: &r) { s.pin(t.id, folder: folders.filter { $0.space == t.space }.randomElement(using: &r)?.id) }
                default: s.go(to: s.spaces.randomElement(using: &r)!.id)
                }
            }
            if Int.random(in: 0..<4, using: &r) == 0 { await d.sync() }
            if Int.random(in: 0..<15, using: &r) == 0 { await d.restart() }
        }
        a.transport.isOffline = false; b.transport.isOffline = false
        for _ in 0..<6 { await a.sync(); await b.sync() }
        #expect(a.browser.sync.isOn && b.browser.sync.isOn)
        #expect(a.browser.sync.waiting == 0 && b.browser.sync.waiting == 0)
        func lines(_ device: Device) -> [String] {
            let sidebar = device.browser.sidebar
            // Each phone calls the profile by an id of its own.
            return sidebar.syncEntities().filter { $0.kind != .profile }.map { entity in
                let fields = entity.fields.filter { $0.key != "profile" }.map { "\($0.key)=\($0.value ?? "-")" }.sorted()
                return "\(entity.id) \(fields.joined(separator: " "))"
            }
        }
        let one = lines(a), two = lines(b)
        #expect(zip(one, two).first { $0 != $1 } == nil && one.count == two.count, "seed \(seed)")
        #expect(a.browser.sidebar.isSound && b.browser.sidebar.isSound)
    }

    @Test func anUndoneUnpinComesBackOnTheMacToo() async {
        let cloud = cloudWithAMac(), phone = Device(cloud), mac = Device(cloud)
        await phone.join()
        await mac.join()
        let item = phone.browser.sidebar.pinned(in: phone.space("Everyday").id)[1], first = phone.browser.sidebar.pinned(in: phone.space("Everyday").id)[0]
        phone.browser.change { $0.unpin(item.id) }
        await phone.sync()
        await mac.sync()
        #expect(mac.pinned("Everyday") == ["Mail", "Trip"])
        phone.browser.change { $0.pinAgain(item, after: first.id) }
        await phone.sync()
        await mac.sync()
        #expect(mac.pinned("Everyday") == ["Mail", "News", "Trip"])
    }

    @Test func anEmptyProfileOfThePhoneStaysAway() async {
        let cloud = PracticeCloud(), mac = Device(cloud), phone = Device(cloud)
        var ledger = SyncLedger(mac: "MAC")
        let profiles = ["Office", "Family"].map { SyncEntity(kind: .profile, id: UUID().uuidString, fields: ["name": $0], list: "profile") }
        let spaces = profiles.map { SyncEntity(kind: .space, id: UUID().uuidString, fields: ["name": "In " + $0["name"]!, "profile": $0.id, "theme": "paper", "color": nil, "icon": nil], list: "space") }
        _ = ledger.observe(profiles + spaces, parts: [.sidebar], now: Date())
        for name in ledger.waiting { if let record = ledger.records[name] { _ = cloud.save(SyncCloudRecord(name: name, payload: record.payload)) } }
        await phone.join()
        await mac.join()
        #expect(phone.browser.sidebar.profiles.map(\.name) == ["Office", "Family"])
        #expect(mac.browser.sidebar.profiles.map(\.name) == ["Office", "Family"])
    }

    @Test func aFileThatCannotBeReadYetIsReadLater() async throws {
        let cloud = cloudWithAMac(), phone = Device(cloud)
        await phone.join()
        await phone.browser.sleep()
        // As from a newer version: it is there, but not for this one.
        try SQLiteConnection(url: phone.file).execute("PRAGMA user_version = 99")
        await phone.restart(isStopped: true)
        #expect(phone.spaces == ["Home"])
        #expect(await phone.browser.sync.look() == .trouble(.cannotKeep))
        phone.browser.change { $0.open(URL(string: "https://meanwhile.example.com/"), title: "Meanwhile") }
        try SQLiteConnection(url: phone.file).execute("PRAGMA user_version = 1")
        phone.browser.wake()
        await phone.settle()
        #expect(phone.spaces == ["Everyday", "Work"])
        #expect(phone.browser.sync.isOn)
        #expect(phone.browser.sidebar.items.contains { $0.title == "Meanwhile" })
        await phone.sync()
        #expect(phone.pinned("Everyday") == ["Mail", "News", "Trip"])
    }

    @Test func foldersArriveWithWhatIsInThem() async {
        let cloud = cloudWithAMac(), one = Device(cloud), two = Device(cloud)
        await one.join()
        await two.join()
        let space = one.space("Work").id
        one.browser.change { $0.go(to: space) }
        let folder = one.browser.change { $0.makeFolder("Reading", in: space) }!
        one.pin("Essay", "https://essay.example.com/", folder: folder)
        await one.sync()
        await two.sync()
        #expect(two.pinned("Work") == ["Board", "Reading"])
        #expect(two.pinned("Work", in: folder) == ["Essay"])
        two.browser.change { $0.delete(folder) }
        await two.sync()
        await one.sync()
        #expect(one.pinned("Work") == ["Board", "Essay"], "what was in it moves up")
    }

    @Test func todayStaysOnThePhone() async {
        let cloud = cloudWithAMac(), phone = Device(cloud)
        await phone.join()
        phone.browser.change { $0.open(URL(string: "https://secret.example.com/"), title: "Secret") }
        await phone.sync()
        #expect(!cloud.changes(since: 0).records.contains { $0.payload?["url"]?.contains("secret") == true || $0.payload?["title"] == "Secret" })
    }

    @Test func offlineChangesGoLater() async {
        let cloud = cloudWithAMac(), one = Device(cloud), two = Device(cloud)
        await one.join()
        await two.join()
        one.transport.isOffline = true
        one.pin("Later", "https://later.example.com/")
        await one.sync()
        #expect(one.browser.sync.trouble == .offline)
        #expect(one.browser.sync.waiting > 0)
        await one.restart()
        one.transport.isOffline = false
        await one.sync()
        await two.sync()
        #expect(two.pinned("Everyday").contains("Later"))
        #expect(one.browser.sync.trouble == nil)
    }

    @Test func aRestartChangesNothing() async {
        let cloud = cloudWithAMac(), phone = Device(cloud)
        await phone.join()
        let before = phone.browser.sidebar, tag = cloud.changes(since: 0).tag
        await phone.restart()
        #expect(phone.browser.sync.isOn)
        #expect(phone.browser.sidebar == before)
        await phone.sync()
        #expect(phone.browser.sidebar == before)
        #expect(cloud.changes(since: tag).records.isEmpty)
    }

    /// The one that must never happen: a sidebar that got lost deletes the Macs' tabs.
    @Test(arguments: ["DELETE FROM kept WHERE key = 'sidebar'", "UPDATE kept SET value = x'7b7d' WHERE key = 'sidebar'", "UPDATE sync_records SET payload = x'00' WHERE rowid = 1"])
    func whatIsLostOnThePhoneIsNotDeletedOnTheMacs(_ damage: String) async throws {
        let cloud = cloudWithAMac(), phone = Device(cloud), mac = Device(cloud)
        await phone.join()
        await mac.join()
        let before = mac.browser.sidebar
        await phone.browser.sleep()
        phone.transport.stop()
        try SQLiteConnection(url: phone.file).execute(damage)
        await phone.restart(isStopped: true)
        #expect(!phone.browser.sync.isOn)
        // And not at the next start either, when the new sidebar lies beside what was left of the old one.
        phone.browser.change { $0.open(URL(string: "https://new.example.com/")) }
        await phone.restart()
        #expect(!phone.browser.sync.isOn)
        await phone.sync()
        await mac.sync()
        #expect(mac.browser.sidebar == before)
        await phone.join()
        await mac.sync()
        #expect(phone.pinned("Everyday") == ["Mail", "News", "Trip"])
        #expect(mac.browser.sidebar.syncEntities().count == before.syncEntities().count, "joining again makes nothing double")
    }

    @Test func aBackupOnAnotherPhoneDoesNotGoOnAsThisOne() async {
        let phone = Device(cloudWithAMac())
        await phone.join()
        await phone.restart(machine: "another")
        #expect(!phone.browser.sync.isOn)
        #expect(phone.browser.sync.stopped == .newPhone)
        #expect(phone.spaces == ["Everyday", "Work"])
    }

    @Test func removedOnAMac() async {
        let cloud = cloudWithAMac(), phone = Device(cloud)
        await phone.join()
        let name = phone.browser.sync.macRecord
        var ledger = SyncLedger(mac: "MAC")
        for record in cloud.changes(since: 0).records { _ = ledger.merge(name: record.name, payload: record.payload, server: record.server) }
        ledger.write(name, ["removed": "1"], now: Date().addingTimeInterval(5))
        _ = cloud.save(SyncCloudRecord(name: name, payload: ledger.records[name]!.payload, server: ledger.records[name]!.server))
        await phone.sync()
        #expect(!phone.browser.sync.isOn)
        #expect(phone.browser.sync.stopped == .removed)
        #expect(phone.pinned("Everyday").count == 3, "everything stays")
    }

    @Test func theCopyWasDeleted() async {
        let cloud = cloudWithAMac(), phone = Device(cloud)
        await phone.join()
        cloud.deleteAll()
        await phone.sync()
        #expect(phone.browser.sync.stopped == .copyDeleted)
        #expect(phone.pinned("Everyday").count == 3)
        #expect(cloud.changes(since: 0).records.isEmpty, "the phone doesn't bring it back")
    }

    @Test func theMacsTurnDoesNotMakeANewCopyLookLikeTheOldOne() async {
        let cloud = cloudWithAMac(), phone = Device(cloud)
        var mac = SyncLedger(mac: "MAC")
        mac.write(SyncTurn.name, [SyncTurn.at: "1"], now: Date())
        _ = cloud.save(SyncCloudRecord(name: SyncTurn.name, payload: mac.records[SyncTurn.name]?.payload))
        await phone.join()
        #expect(!phone.browser.sync.savedNames.isEmpty)
        #expect(!phone.browser.sync.savedNames.contains(SyncTurn.name))
    }

    @Test func anotherAccountGetsNothing() async {
        let cloud = cloudWithAMac(), phone = Device(cloud)
        await phone.join()
        phone.pin("Mine", "https://mine.example.com/")
        phone.transport.accountID = "someone else"
        await phone.sync()
        #expect(phone.browser.sync.trouble == .otherAccount)
        #expect(!cloud.changes(since: 0).records.contains { $0.payload?["title"] == "Mine" })
    }

    @Test func turningOffKeepsTheTabs() async {
        let cloud = cloudWithAMac(), phone = Device(cloud)
        await phone.join()
        let name = phone.browser.sync.macRecord
        await phone.browser.sync.turnOff()
        #expect(!phone.browser.sync.isOn)
        #expect(phone.pinned("Everyday").count == 3)
        #expect(cloud.changes(since: 0).records.first { $0.name == name }?.payload?.isDeleted == true, "it leaves the list of devices")
        #expect(cloud.changes(since: 0).records.count { $0.payload?["type"] == "tab" } == 5)
        await phone.restart()
        #expect(!phone.browser.sync.isOn)
    }

    @Test func aSpaceDeletedOnAMacLeavesWhatIsOpen() async {
        let cloud = cloudWithAMac(), phone = Device(cloud)
        await phone.join()
        let work = phone.space("Work")
        phone.browser.change { $0.go(to: work.id) }
        let open = phone.browser.change { $0.open(URL(string: "https://open.example.com/"), title: "Open") }
        var ledger = SyncLedger(mac: "MAC")
        for record in cloud.changes(since: 0).records { _ = ledger.merge(name: record.name, payload: record.payload, server: record.server) }
        for record in ledger.records.values where record.payload["name"] == "Work" || record.payload["title"] == "Board" {
            ledger.delete(record.name, now: Date().addingTimeInterval(5))
            _ = cloud.save(SyncCloudRecord(name: record.name, payload: ledger.records[record.name]!.payload, server: record.server))
        }
        await phone.sync()
        #expect(phone.spaces == ["Everyday"])
        #expect(phone.browser.sidebar.space.name == "Everyday")
        #expect(phone.browser.sidebar[open]?.space == phone.browser.sidebar.current)
        #expect(phone.browser.sidebar.isSound)
    }
}

@MainActor struct DemoTests {
    @Test func thePretendMacIsJoined() async {
        let browser = PhoneBrowser.demo()
        guard case .found(let spaces, 9, "Mac mini") = await browser.sync.look() else { return #expect(Bool(false)) }
        #expect(spaces.map(\.name) == ["Personal", "Work", "Weekend"])
        #expect(spaces.map(\.look.icon) == [.symbol("house"), .symbol("briefcase"), .symbol("leaf")])
        #expect(await browser.sync.turnOn())
        #expect(browser.sidebar.spaces.map(\.name) == ["Personal", "Work", "Weekend"])
        #expect(browser.sidebar.space.look.page(dark: false) != browser.sidebar.space.look.page(dark: true))
    }
}

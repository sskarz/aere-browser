import Foundation
import Testing
@testable import AereBrowserKit

/// What is chosen for all devices (`PhoneChoices`).
@MainActor struct ChoiceTests {
    /// The Mac's choices, written as `SyncChoices` does.
    private func send(_ entities: [SyncEntity], _ mac: inout SyncLedger, to cloud: PracticeCloud) {
        for record in cloud.changes(since: 0).records { mac.merge(name: record.name, payload: record.payload, server: record.server) }
        _ = mac.observe(entities, parts: [.choices], now: Date())
        for name in mac.waiting { if let record = mac.records[name] { _ = cloud.save(SyncCloudRecord(name: name, payload: record.payload, server: record.server)) } }
    }
    private func alive(_ cloud: PracticeCloud, _ kind: SyncKind) -> [String: SyncPayload] {
        Dictionary(cloud.changes(since: 0).records.compactMap { record in
            guard let payload = record.payload, !payload.isDeleted, let (its, id) = SyncKind.parse(record.name), its == kind else { return nil }
            return (id, payload)
        }) { $1 }
    }

    @Test func theSearchEngineIsTheSameEverywhere() async {
        let cloud = cloudWithAMac()
        var mac = SyncLedger(mac: "MAC")
        send([SyncEntity(kind: .choice, id: "searchEngine", fields: ["value": "duckDuckGo"])], &mac, to: cloud)
        let phone = Device(cloud)
        phone.browser.engineID = "google"
        await phone.join()
        #expect(phone.browser.engineID == "duckDuckGo", "what the Macs have counts, as when a Mac joins")
        phone.browser.engineID = "google"
        await phone.sync()
        #expect(alive(cloud, .choice)["searchEngine"]?["value"] == "google")
        await phone.restart()
        #expect(phone.browser.engineID == "google")
    }

    @Test func aWordFromThePhoneGoesToTheMacs() async throws {
        let cloud = cloudWithAMac(), phone = Device(cloud), other = Device(cloud, "Other")
        await phone.join()
        await other.join()
        #expect(alive(cloud, .keyword).isEmpty && alive(cloud, .choice).isEmpty, "nobody chose anything yet")
        var word = PhoneSearchWord()
        (word.keyword, word.name, word.address) = ("YT", "Mine", "me:secret@my.example/?q=%s")
        #expect(phone.browser.change { $0.keep(word) } != nil, "there is one already")
        word.keyword = "Wiki"
        #expect(phone.browser.change { $0.keep(word) } == nil)
        phone.browser.change { $0.deleteSearchWord(SiteSearchEngine.defaults[0].id) }
        await phone.sync()
        await other.sync()
        #expect(other.browser.sync.searches.map(\.keyword) == ["gh", "w", "maps", "ddg", "wiki"])
        #expect(other.browser.sync.searches.last?.template == "https://my.example/?q=%s", "a password stays where it was written")
        #expect(phone.browser.sync.searches.last?.template == "https://me:secret@my.example/?q=%s")
        // Changed there: the one here still has its password.
        var theirs = try #require(other.browser.sidebar.searchWords.last)
        theirs.name = "Our Wiki"
        #expect(other.browser.change { $0.keep(theirs) } == nil)
        await other.sync()
        await phone.sync()
        #expect(phone.browser.sync.searches.last?.name == "Our Wiki")
        #expect(phone.browser.sync.searches.last?.template == "https://me:secret@my.example/?q=%s")
    }

    @Test func aPhoneFromBeforeTakesTheMacsWordsAndDeletesNone() async throws {
        let cloud = cloudWithAMac()
        var mac = SyncLedger(mac: "MAC")
        // On the Mac "yt" was deleted and the others stayed, a shortcut was changed, and there is a Flight Path.
        let words = SiteSearchEngine.defaults.map { SyncEntity(kind: .keyword, id: $0.id.uuidString, fields: ["keyword": $0.keyword, "name": $0.name, "template": $0.template], list: "keyword") }
        let work = try #require(cloud.changes(since: 0).records.first { $0.payload?["name"] == "Work" }).name.dropFirst("space.".count)
        let rest = [SyncEntity(kind: .shortcut, id: "newTab", fields: ["keys": "cmd+shift+t"]), SyncEntity(kind: .choice, id: "searchEngine", fields: ["value": "duckDuckGo"]),
                    SyncEntity(kind: .route, id: UUID().uuidString, fields: ["match": "host", "pattern": "github.com", "space": String(work), "on": "1"], list: "route"),
                    SyncEntity(kind: .route, id: UUID().uuidString, fields: ["match": "later", "pattern": "?", "space": nil, "on": "1"], list: "route")]
        send(words + rest, &mac, to: cloud)
        send(Array(words.dropFirst()) + rest, &mac, to: cloud)
        let phone = Device(cloud)
        await phone.join()
        // As a phone from before kept it: the records are there, and nothing in the sidebar.
        await phone.browser.sleep()
        var kept = try #require(phone.browser.store.kept())
        kept.sidebar.keptChoices = nil
        for index in kept.records.indices where kept.records[index].kind?.part == .choices { (kept.records[index].isHere, kept.records[index].applied) = (false, [:]) }
        phone.browser.store.keep(kept.sidebar, records: kept.records)
        await phone.restart(isStopped: true)
        #expect(phone.browser.sync.searches.map(\.keyword) == ["gh", "w", "maps", "ddg"])
        await phone.sync()
        #expect(phone.browser.engineID == "duckDuckGo")
        #expect(phone.browser.sidebar.flightPaths.map(\.pattern) == ["github.com"], "one of a kind only a newer Aere knows isn't shown")
        #expect(alive(cloud, .route).count == 2, "and stays")
        #expect(alive(cloud, .shortcut)["newTab"]?["keys"] == "cmd+shift+t")
        #expect(alive(cloud, .keyword).count == 4)
        #expect(phone.browser.sync.waiting == 0)
    }

    @Test func linksTakeTheirFlightPath() throws {
        var sidebar = PhoneSidebar()
        let home = sidebar.current, work = sidebar.makeSpace(), other = sidebar.makeSpace()
        sidebar.go(to: home)
        let id = sidebar.open(URL(string: "https://news.example.com/"), title: "News"), page = URL(string: "https://news.example.com/")
        func path(_ url: String) -> UUID? { sidebar.path(for: URL(string: url)!, from: sidebar[id]!, on: page)?.id }
        var one = PhoneFlightPath()
        (one.pattern, one.space) = ("https://GitHub.com/x", work)
        #expect(sidebar.keep(one) == nil)
        #expect(sidebar.flightPaths.first?.pattern == "github.com")
        #expect(path("https://docs.github.com/") == nil, "off until the person wants it for links in Aere")
        #expect(sidebar.path(for: URL(string: "https://docs.github.com/")!)?.id == work, "a page from another device takes it all the same")
        #expect(sidebar.path(for: URL(string: "ftp://github.com/")!) == nil)
        sidebar.setTakesPathsInAere(true)
        #expect(path("https://docs.github.com/") == work)
        #expect(path("https://notgithub.com/") == nil)
        #expect(path("https://www.example.com/") == nil, "the same site stays")
        #expect(path("mailto:me@github.com") == nil)
        // The first one that fits counts.
        var two = PhoneFlightPath()
        (two.match, two.pattern, two.space) = (.prefix, "github.com/aere", other)
        #expect(sidebar.keep(two) == nil)
        #expect(path("https://github.com/aere/x") == work)
        sidebar.moveFlightPaths([sidebar.flightPaths[1].id!], before: sidebar.flightPaths[0].id)
        #expect(path("https://github.com/aere/x") == other)
        // Its Space is gone: the next one.
        sidebar.deleteSpace(other)
        #expect(path("https://github.com/aere/x") == work)
        two = PhoneFlightPath()
        (two.match, two.pattern) = (.regex, "(a+)+")
        #expect(sidebar.keep(two) != nil)
        sidebar.openPrivate()
        let secret = sidebar.open(URL(string: "https://private.example.net/"))
        #expect(sidebar.path(for: URL(string: "https://github.com/")!, from: sidebar[secret]!, on: nil) == nil)
    }

    @Test func aPhoneCanKeepItsOwn() async {
        let cloud = cloudWithAMac(), phone = Device(cloud), other = Device(cloud, "Other")
        await phone.join()
        await other.join()
        let engine = other.browser.engineID
        phone.browser.sync.setSharesChoices(false)
        phone.browser.engineID = engine == "google" ? "duckDuckGo" : "google"
        phone.browser.change { $0.deleteSearchWord(SiteSearchEngine.defaults[0].id) }
        await phone.sync()
        await other.sync()
        #expect(other.browser.engineID == engine)
        #expect(other.browser.sync.searches.count == 5)
        await phone.restart()
        #expect(!phone.browser.sync.sharesChoices)
        await phone.sync()
        await other.sync()
        #expect(other.browser.sync.searches.count == 5, "off, nothing of it goes out")
    }

    @Test func aWordDeletedWhileSyncWasOffDoesNotComeBack() async {
        let cloud = cloudWithAMac(), phone = Device(cloud), other = Device(cloud, "Other")
        await phone.join()
        await other.join()
        await phone.browser.sync.turnOff()
        other.browser.change { $0.deleteSearchWord(SiteSearchEngine.defaults[0].id) }
        await other.sync()
        await phone.join()
        await other.sync()
        #expect(phone.browser.sync.searches.count == 4)
        #expect(other.browser.sync.searches.count == 4)
    }

    @Test func whoIsAskedIsTheSameEverywhere() async {
        let cloud = cloudWithAMac(), phone = Device(cloud), other = Device(cloud, "Other")
        await phone.join()
        await other.join()
        #expect(alive(cloud, .choice)["askProvider"] == nil, "a device with none says nothing: an older one may still have its own")
        #expect(!(await phone.browser.rows(for: "why is the sky blue")).contains { $0.kind == .ask })
        phone.browser.askID = "claude"
        await phone.sync()
        await other.sync()
        #expect(other.browser.askID == "claude")
        let row = await other.browser.rows(for: "why is the sky blue").first { $0.kind == .ask }
        #expect(row?.title == "Ask Claude")
        #expect(row?.action == .ask(URL(string: "https://claude.ai/new?q=why%20is%20the%20sky%20blue")!, copied: nil))
        #expect(!(await other.browser.rows(for: "example.com")).contains { $0.kind == .ask }, "not for an address")
        other.browser.askID = "gemini"
        #expect(await other.browser.rows(for: "why").first { $0.kind == .ask }?.action == .ask(URL(string: "https://gemini.google.com/app")!, copied: "why"))
        other.browser.askID = ""
        await other.sync()
        await phone.sync()
        #expect(phone.browser.askID == "")
        // The person's own address, without what signs them in.
        phone.browser.change { $0.choices.ask = "custom:https://me:secret@ai.example/?q=%s" }
        await phone.sync()
        await other.sync()
        #expect(alive(cloud, .choice)["askProvider"]?["value"] == "custom:https://ai.example/?q=%s")
        await phone.sync()
        #expect(phone.browser.sidebar.choices.ask == "custom:https://me:secret@ai.example/?q=%s")
        #expect(other.browser.sidebar.askChoices.last?.name == "ai.example")
        // Who only a newer Aere knows stays, and is nobody here.
        phone.browser.change { $0.choices.ask = "later" }
        await phone.sync()
        await other.sync()
        #expect(other.browser.askID == "")
        other.browser.engineID = "bing"
        await other.sync()
        #expect(alive(cloud, .choice)["askProvider"]?["value"] == "later")
    }

    @Test func aDeletedSpaceIsPutBack() async throws {
        let cloud = cloudWithAMac(), phone = Device(cloud), other = Device(cloud, "Other")
        await phone.join()
        await other.join()
        let id = try #require(phone.browser.sidebar.spaces.first { $0.name == "Everyday" }?.id), names = phone.pinned("Everyday")
        #expect(!names.isEmpty)
        let theirs = try #require(other.browser.sidebar.spaces.first { $0.name == "Everyday" }?.id)
        other.browser.change { $0.deleteSpace(theirs) }
        #expect(other.browser.sync.deletedSpaces.isEmpty, "who deleted it knows")
        await other.sync()
        await phone.sync()
        #expect(phone.browser.sidebar.space(id) == nil)
        let gone = try #require(phone.browser.sync.deletedSpaces.first)
        #expect(gone.name == "Everyday" && gone.device == "Other" && gone.tabs == names.count)
        phone.browser.sync.putBack(gone)
        #expect(phone.browser.sync.deletedSpaces.isEmpty)
        #expect(phone.pinned("Everyday") == names)
        await phone.sync()
        await other.sync()
        #expect(other.pinned("Everyday") == names)
        #expect(phone.browser.sidebar.isSound && other.browser.sidebar.isSound)
    }

    @Test func whatWasChosenRightBeforeItIsOffStillGoesOut() async {
        let cloud = cloudWithAMac(), phone = Device(cloud), other = Device(cloud, "Other")
        await phone.join()
        await other.join()
        let mine = phone.browser.engineID == "google" ? "bing" : "google"
        phone.browser.engineID = mine
        phone.browser.sync.setSharesChoices(false)
        phone.browser.engineID = "duckDuckGo"
        await phone.sync()
        await other.sync()
        #expect(other.browser.engineID == mine)
        phone.browser.sync.setSharesChoices(true)
        #expect(phone.browser.engineID == "duckDuckGo", "as on the Mac: what was changed here meanwhile is a change")
        await phone.sync()
        await other.sync()
        #expect(other.browser.engineID == "duckDuckGo")
    }

    @Test func severalDeletedSpacesWaitForAnAnswer() async throws {
        let cloud = cloudWithAMac(), phone = Device(cloud), other = Device(cloud, "Other")
        await phone.join()
        await other.join()
        #expect(phone.pinned("Everyday") != [] && phone.pinned("Work") != [])
        for space in other.browser.sidebar.spaces where ["Everyday", "Work"].contains(space.name) {
            _ = other.browser.sidebar.spaces.count == 2 ? other.browser.change { $0.makeSpace() } : nil
            other.browser.change { $0.deleteSpace(space.id) }
        }
        await other.sync()
        await phone.sync()
        #expect(Set(phone.browser.sync.deletedSpaces.map(\.name)) == ["Everyday", "Work"])
        await phone.restart()
        #expect(phone.browser.sync.deletedSpaces.count == 2, "not lost with the app")
        phone.browser.sync.leave(phone.browser.sync.deletedSpaces[0])
        await phone.restart()
        #expect(phone.browser.sync.deletedSpaces.count == 1)
    }

    /// The records say all of it is here, and an older Aere wrote a sidebar without it.
    @Test func anOlderAereInBetweenDeletesNothing() async throws {
        let cloud = cloudWithAMac(), phone = Device(cloud), other = Device(cloud, "Other")
        await phone.join()
        await other.join()
        var path = PhoneFlightPath()
        (path.pattern, path.space) = ("github.com", other.browser.sidebar.current)
        #expect(other.browser.change { $0.keep(path) } == nil)
        other.browser.change { $0.choices.shortcuts = ["newTab": "cmd+shift+t"]; $0.choices.ask = "claude"; $0.choices.engine = .duckDuckGo; $0.deleteSearchWord(SiteSearchEngine.defaults[0].id) }
        await other.sync()
        await phone.sync()
        #expect(phone.browser.sidebar.flightPaths.count == 1 && phone.browser.askID == "claude")
        await phone.browser.sleep()
        var kept = try #require(phone.browser.store.kept())
        kept.sidebar.keptChoices = nil
        phone.browser.store.keep(kept.sidebar)
        await phone.restart(isStopped: true)
        await phone.restart()
        await phone.sync()
        await other.sync()
        for device in [phone, other] {
            #expect(device.browser.sidebar.choices.shortcuts == ["newTab": "cmd+shift+t"])
            #expect(device.browser.sidebar.flightPaths.count == 1 && device.browser.askID == "claude" && device.browser.engineID == "duckDuckGo")
            #expect(device.browser.sync.searches.count == 4)
        }
    }

    @Test func choicesThatCannotBeReadCostOnlyThemselves() throws {
        var sidebar = PhoneSidebar()
        sidebar.open(URL(string: "https://example.com/"))
        sidebar.choices.engine = .duckDuckGo
        let text = String(decoding: try JSONEncoder().encode(sidebar), as: UTF8.self).replacingOccurrences(of: "duckDuckGo", with: "later")
        let new = try JSONDecoder().decode(PhoneSidebar.self, from: Data(text.utf8))
        #expect(new.items == sidebar.items && new.spaces == sidebar.spaces && new.keptChoices == nil)
    }

    /// The Mac syncs its choices only later: what the phone came with isn't a choice.
    @Test func aPhoneThatChoseNothingChangesNothing() async {
        let cloud = cloudWithAMac(), phone = Device(cloud)
        await phone.join()
        await phone.sync()
        var mac = SyncLedger(mac: "MAC")
        let words = SiteSearchEngine.defaults.dropFirst(2).map { SyncEntity(kind: .keyword, id: $0.id.uuidString, fields: ["keyword": $0.keyword, "name": $0.name, "template": $0.template], list: "keyword") }
        send(words + [SyncEntity(kind: .choice, id: "searchEngine", fields: ["value": "duckDuckGo"]), SyncEntity(kind: .choice, id: "flightPathsInAere", fields: ["value": "1"])], &mac, to: cloud)
        await phone.sync()
        #expect(phone.browser.engineID == "duckDuckGo" && phone.browser.sidebar.takesPathsInAere)
        #expect(phone.browser.sync.searches.map(\.keyword) == ["w", "maps", "ddg"], "the two that were deleted on the Mac stay away")
        #expect(alive(cloud, .keyword).count == 3)
    }

    /// Joined with the switch off, and turned on later.
    @Test func whatIsHereMeetsICloudWhenItIsTurnedOn() async {
        let cloud = cloudWithAMac(), phone = Device(cloud), other = Device(cloud, "Other")
        var word = PhoneSearchWord()
        (word.keyword, word.name, word.address) = ("wiki", "Wiki", "https://my.example/?q=%s")
        await other.join()
        #expect(other.browser.change { $0.keep(word) } == nil)
        other.browser.change { $0.deleteSearchWord(SiteSearchEngine.defaults[0].id) }
        await other.sync()
        phone.browser.sync.setSharesChoices(false)
        #expect(phone.browser.change { $0.keep(word) } == nil)
        await phone.join()
        await phone.restart()
        #expect(phone.browser.sync.searches.count == 6)
        phone.browser.sync.setSharesChoices(true)
        await phone.sync()
        await other.sync()
        #expect(alive(cloud, .keyword).values.filter { $0["keyword"] == "wiki" }.count == 1)
        #expect(other.browser.sync.searches.count == 5)
    }

    @Test func leavingOutWhatIsOnlyHereLeavesOutWordsAndPaths() async {
        let cloud = cloudWithAMac(), phone = Device(cloud)
        var word = PhoneSearchWord(), path = PhoneFlightPath()
        (word.keyword, word.name, word.address, path.pattern) = ("clinic", "Clinic", "https://clinic.example/?q=%s", "secret.example")
        #expect(phone.browser.change { $0.keep(word) } == nil)
        #expect(phone.browser.change { $0.keep(path) } == nil)
        _ = await phone.browser.sync.look()
        #expect(phone.browser.sync.own.words == "1 site search and 1 Flight Path")
        #expect(await phone.browser.sync.turnOn(keepsOwn: false))
        await phone.sync()
        #expect(alive(cloud, .keyword).isEmpty && alive(cloud, .route).isEmpty)
    }
}

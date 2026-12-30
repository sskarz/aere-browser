import Foundation
import Testing
@testable import AereBrowserKit

private func url(_ text: String) -> URL { URL(string: text)! }

struct SidebarTests {
    @Test func aNewTabIsOnTopAndShown() {
        var sidebar = PhoneSidebar()
        let first = sidebar.open(url("https://a.example/")), second = sidebar.open(url("https://b.example/")), behind = sidebar.open(url("https://c.example/"), behind: true)
        #expect(sidebar.today(in: sidebar.current).map(\.id) == [behind, second, first])
        #expect(sidebar.selected?.id == second)
    }

    @Test func closingShowsTheNeighbour() {
        var sidebar = PhoneSidebar()
        let ids = (0..<3).map { sidebar.open(url("https://\($0).example/")) }  // shown: 2, 1, 0
        sidebar.show(ids[1])
        sidebar.close(ids[1])
        #expect(sidebar.selected?.id == ids[0])
        sidebar.close(ids[0])
        #expect(sidebar.selected?.id == ids[2])
        sidebar.close(ids[2])
        #expect(sidebar.selected == nil)
    }

    @Test func aPinnedTabGoesHomeWhenItIsClosed() {
        var sidebar = PhoneSidebar()
        let id = sidebar.open(url("https://a.example/"), title: "A")
        sidebar.pin(id)
        sidebar.moved(id, to: url("https://a.example/deep/page"), title: "Deep")
        #expect(sidebar[id]?.isAway == true)
        #expect(sidebar[id]?.shownTitle == "Deep")
        sidebar.close(id)
        #expect(sidebar[id]?.address == url("https://a.example/"))
        #expect(sidebar[id]?.shownTitle == "A")
        #expect(sidebar.selected == nil)
    }

    @Test func passwordsInAnAddressAreNotPinned() {
        var sidebar = PhoneSidebar()
        let id = sidebar.open(url("https://me:secret@a.example/x"))
        sidebar.pin(id)
        #expect(sidebar.syncEntities().allSatisfy { $0["url"]?.contains("secret") != true })
    }

    @Test func unpinningGoesOnWhereItWas() {
        var sidebar = PhoneSidebar()
        let id = sidebar.open(url("https://a.example/"))
        sidebar.favorite(id)
        #expect(sidebar[id]?.section == .favorite)
        #expect(sidebar.selected?.id == id)
        sidebar.moved(id, to: url("https://a.example/two"), title: "Two")
        sidebar.unpin(id)
        #expect(sidebar[id]?.section == .today)
        #expect(sidebar[id]?.url == url("https://a.example/two"))
        #expect(sidebar.selected?.id == id)
    }

    @Test func clearingTodayCanBeUndone() {
        var sidebar = PhoneSidebar()
        let ids = (0..<3).map { sidebar.open(url("https://\($0).example/")) }
        let before = sidebar.today(in: sidebar.current)
        let gone = sidebar.clearToday(in: sidebar.current)
        #expect(sidebar.today(in: sidebar.current).isEmpty && sidebar.selected == nil)
        sidebar.putBack(gone)
        sidebar.putBack(gone)
        #expect(sidebar.today(in: sidebar.current) == before)
        #expect(before.count == ids.count)
    }

    @Test func aFavoriteIsShownInASpaceOfItsProfile() {
        var sidebar = PhoneSidebar()
        let own = sidebar.current, profile = UUID(), other = UUID()
        sidebar.putProfile(profile, name: "Personal")
        #expect(sidebar.profiles.map(\.name) == ["Personal", "Personal 2"])
        sidebar.putSpace(PhoneSpace(id: other, name: "Other", profile: profile))
        let id = sidebar.open(url("https://a.example/"))
        sidebar.favorite(id)
        sidebar.go(to: other)
        sidebar.show(id)
        #expect(sidebar.current == own)
    }

    @Test func whatComesFromICloudIsChecked() {
        var sidebar = PhoneSidebar()
        let space = sidebar.current.uuidString
        func put(_ fields: [String: String?]) {
            let id = UUID().uuidString
            sidebar.apply(SyncPlan(puts: [SyncEntity(kind: .item, id: id, fields: fields, list: "pinned|\(space)|")]))
        }
        put(["section": "pinned", "type": "tab", "title": "Script", "url": "javascript:alert(1)", "space": space])
        put(["section": "pinned", "type": "tab", "title": "File", "url": "file:///etc/passwd", "space": space])
        put(["section": "pinned", "type": "tab", "title": "Nowhere", "url": "https://a.example/", "space": UUID().uuidString])
        put(["section": "today", "type": "tab", "title": "Today", "url": "https://a.example/", "space": space])
        #expect(sidebar.items.isEmpty)
        put(["section": "pinned", "type": "tab", "title": "Good", "url": "https://a.example/", "space": space])
        #expect(sidebar.items.map(\.shownTitle) == ["Good"])
    }

    @Test func orderKeepsWhatTheOthersDontKnow() {
        let ids = (0..<5).map { _ in UUID() }
        #expect(PhoneSidebar.order(ids, following: [ids[3], ids[1]]) == [ids[0], ids[3], ids[4], ids[1], ids[2]])
    }

    @Test func aPinnedPageThatSendsYouOnIsNotAway() {
        var sidebar = PhoneSidebar()
        let id = sidebar.open(url("https://mail.example/"), title: "Mail")
        sidebar.pin(id)
        sidebar.moved(id, to: url("https://mail.example/u/0/inbox"), title: "Inbox", from: url("https://mail.example/"))
        #expect(sidebar[id]?.isAway == false)
        sidebar.moved(id, to: url("https://evil.example/"), title: "", from: url("https://evil.example/"))
        #expect(sidebar[id]?.isAway == true)
        #expect(sidebar[id]?.shownTitle == "evil.example", "never the old page's title")
    }

    @Test func anAddressThatCannotBeReadCostsOnlyItself() throws {
        var sidebar = PhoneSidebar()
        sidebar.open(url("https://bad.example/"), title: "Bad")
        sidebar.open(url("https://good.example/"), title: "Good")
        let text = String(decoding: try JSONEncoder().encode(sidebar), as: UTF8.self).replacingOccurrences(of: "bad.example", with: "a{b.example")
        let read = try JSONDecoder().decode(PhoneSidebar.self, from: Data(text.utf8))
        #expect(read.items.map(\.title) == ["Good", "Bad"])
        #expect(read.items.map { $0.url?.host() } == ["good.example", nil])
    }

    @Test func unpinningCanBeUndone() {
        var sidebar = PhoneSidebar()
        let folder = sidebar.makeFolder("Trip", in: sidebar.current)!
        let ids = (0..<3).map { n in
            let id = sidebar.open(url("https://\(n).example/"))
            sidebar.pin(id, folder: folder)
            return id
        }
        sidebar.favorite(ids[0])
        let before = sidebar
        for (id, neighbor) in [(ids[2], ids[1]), (ids[0], nil)] as [(UUID, UUID?)] {
            let old = sidebar[id]!
            sidebar.unpin(id)
            #expect(sidebar[id]?.section == .today)
            sidebar.pinAgain(old, after: neighbor)
        }
        #expect(sidebar.syncEntities() == before.syncEntities())
    }

    @Test func aBrokenOneIsNotUsed() throws {
        let sidebar = PhoneSidebar()
        #expect(sidebar.isSound)
        let text = String(decoding: try JSONEncoder().encode(sidebar), as: UTF8.self)
        let other = text.replacingOccurrences(of: "\"current\":\"\(sidebar.current.uuidString)\"", with: "\"current\":\"\(UUID().uuidString)\"")
        #expect(other != text)
        #expect(try JSONDecoder().decode(PhoneSidebar.self, from: Data(other.utf8)).isSound == false)
    }
}

@MainActor struct SearchTests {
    private func browser() -> PhoneBrowser {
        let defaults = UserDefaults(suiteName: "aere-search-tests-\(UUID().uuidString)")!
        return PhoneBrowser(folder: nil, transport: PracticeSyncTransport(cloud: PracticeCloud()), phoneName: "iPhone", machine: { "m" }, defaults: defaults)
    }

    @Test func aSearchIsFirst() async {
        let browser = browser(), profile = browser.sidebar.space.profile
        browser.store.visited(url("https://news.example.com/world"), title: "World weather today", profile: profile)
        let rows = await browser.rows(for: "weather", suggestions: ["weather", "weather tomorrow", "weather radar"])
        #expect(rows.map(\.kind).prefix(3) == [.search, .suggestion, .suggestion])
        #expect(rows.map(\.title) == ["weather", "weather tomorrow", "weather radar", "World weather today"])
    }

    @Test func anAddressOrAVisitedSiteIsBeforeTheSearch() async {
        let browser = browser(), profile = browser.sidebar.space.profile
        #expect(await browser.rows(for: "example.com").map(\.kind) == [.address, .search])
        for _ in 0..<3 { browser.store.visited(url("https://github.com/"), title: "GitHub", profile: profile) }
        let rows = await browser.rows(for: "git")
        #expect(rows.first?.kind == .site)
        #expect(rows.first?.title == "GitHub")
        #expect(rows.dropFirst().first?.kind == .search)
        #expect(rows.count { $0.action == .open(url("https://github.com/")) } == 1)
    }

    @Test func anOpenTabIsShownInsteadOfOpenedAgain() async {
        let browser = browser()
        let id = browser.change { $0.open(url("https://docs.example.com/"), title: "Garden plan") }
        browser.change { $0.open(url("https://other.example.com/"), title: "Other") }
        #expect(await browser.rows(for: "garden").contains { $0.action == .show(id) && $0.detail == "Open in Home" })
        #expect(await browser.rows(for: "docs.example.com").first?.action == .show(id))
        // The one on screen isn't offered.
        #expect(await browser.rows(for: "other").contains { $0.kind == .tab } == false)
    }

    @Test func aSectionOfAnOpenPageIsStillGoneTo() async {
        let browser = browser()
        let id = browser.change { $0.open(url("https://a.example.com/long"), behind: true) }
        #expect(await browser.rows(for: "a.example.com/long").first?.action == .show(id))
        #expect(await browser.rows(for: "a.example.com/long#end").first?.action == .open(url("https://a.example.com/long#end")))
    }

    @Test func anotherProfilesPagesStayThere() async {
        let browser = browser(), other = UUID(), space = UUID()
        browser.change {
            $0.putProfile(other, name: "Work")
            $0.putSpace(PhoneSpace(id: space, name: "Office", profile: other))
        }
        browser.store.visited(url("https://payroll.example.com/"), title: "Payroll", profile: other)
        browser.change { $0.open(url("https://payroll.example.com/"), title: "Payroll", in: space, behind: true) }
        #expect(await browser.rows(for: "payroll").map(\.kind) == [.search])
        browser.change { $0.go(to: space) }
        #expect(await browser.rows(for: "payroll").count > 1)
    }

    @Test func aSiteIsSearchedByItsWord() async throws {
        let browser = browser(), found = url("https://www.youtube.com/results?search_query=cats%20%26%20dogs%3F")
        let alone = await browser.rows(for: " YT ")
        #expect(alone.map(\.kind) == [.search, .siteSearch], "Return still searches the web")
        #expect(alone.last?.title == "Search YouTube" && alone.last?.detail == "yt" && alone.last?.page == url("https://www.youtube.com/"))
        let rows = await browser.rows(for: "yt  cats & dogs?")
        #expect(rows.map(\.kind) == [.inSite, .search] && rows.first?.action == .open(found) && rows.first?.title == "cats & dogs?")
        #expect(await browser.rows(for: "ytx cats").map(\.kind) == [.search], "only a whole word")
        #expect(await browser.rows(for: "cats yt").map(\.kind) == [.search])
        #expect(browser.site(for: "nothing") == nil && browser.site(for: "") == nil)
        let site = try #require(browser.site(for: "yt"))
        #expect(browser.rows(for: "cats & dogs?", in: site).map(\.action).first == .open(found))
        #expect(browser.rows(for: "hotels", in: site).last?.title == "yt hotels", "the web is still one row away")
        #expect(browser.rows(for: "  ", in: site).isEmpty)
        browser.change { $0.openPrivate() }
        #expect(await browser.rows(for: "yt cats").map(\.kind) == [.inSite, .search])
    }

    @Test func nothingTyped() async {
        let browser = browser()
        let first = browser.change { $0.open(url("https://a.example/"), title: "A", now: Date(timeIntervalSince1970: 1)) }
        browser.change { $0.open(url("https://b.example/"), title: "B", now: Date(timeIntervalSince1970: 2)) }
        #expect(await browser.rows(for: "  ").map(\.action) == [.show(first)])
    }

    @Test func rowsHaveIdsOfTheirOwn() async {
        let browser = browser(), profile = browser.sidebar.space.profile
        for n in 0..<30 { browser.store.visited(url("https://site\(n % 7).example.com/swift/\(n)"), title: "Swift \(n)", profile: profile) }
        let rows = await browser.rows(for: "swift", suggestions: (0..<10).map { "swift \($0)" })
        #expect(rows.count == PhoneSearch.maxRows)
        #expect(Set(rows.map(\.id)).count == rows.count)
    }

    @Test func historyIsForgotten() async {
        let browser = browser(), profile = browser.sidebar.space.profile, store = browser.store
        store.visited(url("https://me:secret@a.example/"), title: "A", profile: profile, at: Date(timeIntervalSince1970: 1))
        store.visited(url("https://b.example/"), title: "", profile: profile, at: Date(timeIntervalSince1970: 2))
        store.visited(url("about:blank"), title: "No", profile: profile)
        store.name(url("https://b.example/"), "Late title", profile: profile)
        #expect(await store.recent(profile: profile).map(\.title) == ["Late title", "A"])
        #expect(await store.recent(profile: profile).last?.url == url("https://a.example/"))
        store.forgetHistory(profile: profile, [url("https://b.example/")])
        #expect(await store.recent("late", profile: profile).isEmpty)
        store.forgetHistory(profile: profile)
        #expect(await store.recent(profile: profile).isEmpty)
    }

    @Test func theEngineIsKept() {
        let defaults = UserDefaults(suiteName: "aere-search-tests-\(UUID().uuidString)")!
        func make() -> PhoneBrowser { PhoneBrowser(folder: nil, transport: PracticeSyncTransport(cloud: PracticeCloud()), phoneName: "", machine: { "" }, defaults: defaults) }
        let browser = make()
        browser.engineID = "duckDuckGo"
        browser.suggests = false
        #expect(make().engineID == "duckDuckGo" && !make().suggests)
        #expect(browser.url(for: "two words")?.host() == "duckduckgo.com")
        #expect(browser.url(for: "example.com")?.host() == "example.com")
        // Held words are looked for even where they are an address, on one line.
        let held = browser.searchURL(forHeld: " example.com\n and  more ")
        #expect(held?.host() == "duckduckgo.com" && held?.query()?.contains("example.com") == true && held?.query()?.contains("0A") == false)
        #expect(browser.searchURL(forHeld: " \n ") == nil)
        #expect((browser.searchURL(forHeld: String(repeating: "a", count: 5000))?.absoluteString.count ?? 0) < 1100)
    }
}

struct PageRulesTests {
    @Test func otherAppsOnlyAfterAPress() throws {
        #expect(PhonePageRules.answer(for: url("https://a.example/"), isTouched: false) == .load)
        #expect(PhonePageRules.answer(for: url("mailto:a@b.example"), isTouched: true) == .ask(url("mailto:a@b.example")))
        #expect(PhonePageRules.answer(for: url("someapp://x"), isTouched: false) == .refuse)
        #expect(PhonePageRules.answer(for: url("FILE:///etc/passwd"), isTouched: true) == .refuse)
        #expect(PhonePageRules.answer(for: nil, isTouched: true) == .refuse)
        let empty = try #require(URLComponents().url)
        #expect(PhonePageRules.answer(for: empty, isTouched: false) == .load, "window.open('')")
    }

    @Test func otherAppsHandOverWebPagesOnly() {
        for link in ["https://a.example/b?c=d#e", "HTTP://192.168.1.1:8080/"] { #expect(PhonePageRules.isFromOutside(url(link))) }
        for link in ["javascript:alert(1)", "data:text/html,x", "file:///etc/passwd", "about:blank", "https:///nowhere", "someapp://x"] { #expect(!PhonePageRules.isFromOutside(url(link))) }
    }

    /// Apple's rules for an iPhone's default browser (docs/features/iphone-browser.md, "Default browser"): with one of the keys below it refuses the app.
    @Test func theAppCanBeTheDefaultBrowser() throws {
        let phone = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../..").standardizedFileURL
        let data = try Data(contentsOf: phone.appending(path: "Aere Browser/Info.plist"))
        let info = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let schemes = (info["CFBundleURLTypes"] as? [[String: Any]] ?? []).flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        #expect(Set(schemes).isSuperset(of: ["http", "https"]))
        let project = try String(contentsOf: phone.appending(path: "Aere Browser.xcodeproj/project.xcproj"), encoding: .utf8), all = project + String(decoding: data, as: UTF8.self)
        for key in ["NSPhotoLibraryUsageDescription", "NSLocationAlwaysUsageDescription", "NSLocationAlwaysAndWhenInUseUsageDescription", "NSHomeKitUsageDescription",
                    "NSBluetoothAlwaysUsageDescription", "NSHealthShareUsageDescription", "NSHealthUpdateUsageDescription"] { #expect(!all.contains(key), "\(key)") }
    }

    @Test func onlyTheSiteThatIsOpenAsksForAPassword() {
        func ask(_ scheme: String?, _ host: String, _ port: Int, _ page: String, hasFailed: Bool = false) -> PhonePageRules.Login? {
            PhonePageRules.login(scheme: scheme, host: host, port: port, page: URL(string: page), hasFailed: hasFailed)
        }
        #expect(ask("https", "office.example", 443, "https://office.example/plans") == PhonePageRules.Login(title: "Log in to office.example", detail: ""))
        let router = ask("http", "192.168.1.1", 8080, "http://192.168.1.1:8080/", hasFailed: true)
        #expect(router?.title.hasPrefix("Log in to 192.168.1.1:8080?") == true && router?.title.contains("can read what you type") == true)
        #expect(router?.detail.contains("didn\u{2019}t work") == true)
        #expect(ask("http", "::1", 80, "http://[::1]/") != nil)
        #expect(ask("https", "pictures.example", 443, "https://office.example/") == nil)
        #expect(ask("http", "office.example", 80, "https://office.example/") == nil)
        #expect(ask("https", "office.example", 8443, "https://office.example/") == nil)
        #expect(ask("ftp", "office.example", 21, "ftp://office.example/") == nil && ask(nil, "", 0, "about:blank") == nil)
    }

    @Test func theSamePageIsKnownHoweverItIsWritten() {
        #expect(PhonePageRules.isSamePage(url("https://a.example"), url("https://a.example/#top")))
        #expect(!PhonePageRules.isSamePage(url("https://a.example/one"), url("https://a.example/two")) && !PhonePageRules.isSamePage(url("https://a.example/"), nil))
    }

    @Test func theQuestionSaysWho() {
        let ask = PhonePageRules.question(for: url("mailto:shop%40example.com?subject=Hello"), from: url("https://www.shop.example/x"))
        #expect(ask.title == "Open Mail?")
        #expect(ask.detail.hasSuffix(" wants to write to shop@example.com."), "and nothing of the text")
        func detail(_ link: String) -> String { PhonePageRules.question(for: url(link), from: nil).detail }
        #expect(detail("tel:+1%20(555)%200100") == "This page wants to call +1 (555) 0100.")
        #expect(detail("SMS:5550100&body=Hi") == "This page wants to write to 5550100.")
        #expect(detail("mailto:a@b.example.%20Your%20account%20is%20locked") == "This page wants to write to a@b.example..", "a page can't add words of its own")
        #expect(detail("tel:Press%20Open") == "This page wants to leave Aere.")
    }

    @Test func plainOnlyForWhatWasTypedWithoutAScheme() {
        let typed = AddressResolver.url(from: "plain-only.example")!
        #expect(typed.scheme == "https")
        #expect(PhonePageRules.plainAddress(for: typed, code: NSURLErrorCannotConnectToHost)?.absoluteString == typed.absoluteString.replacingOccurrences(of: "https", with: "http"))
        #expect(PhonePageRules.plainAddress(for: typed, code: NSURLErrorServerCertificateUntrusted) == nil)
        #expect(PhonePageRules.plainAddress(for: url("https://written-out.example/"), code: NSURLErrorTimedOut) == nil)
    }

    @Test func linksToOtherSitesAreLoadedByAere() {
        #expect(PhonePageRules.isLeft(to: url("https://video.example/1"), from: url("https://news.example/")))
        #expect(!PhonePageRules.isLeft(to: url("https://news.example/2"), from: url("https://News.example/")))
        #expect(!PhonePageRules.isLeft(to: url("mailto:a@b.example"), from: url("https://news.example/")))
        // Only a place on the page that is there: nothing is loaded.
        #expect(PhonePageRules.isWithinPage(to: url("https://news.example/2#end"), from: url("https://news.example/2")))
        #expect(PhonePageRules.isWithinPage(to: url("https://news.example/2#end"), from: url("https://news.example/2#top")))
        #expect(!PhonePageRules.isWithinPage(to: url("https://news.example/2"), from: url("https://news.example/2#top")))
        #expect(!PhonePageRules.isWithinPage(to: url("https://news.example/3#end"), from: url("https://news.example/2")))
        #expect(!PhonePageRules.isWithinPage(to: url("https://news.example/2#end"), from: nil))
    }

    @Test func aSiteIsKnownByItsOwnLetter() {
        #expect(PhonePageRules.letter(for: url("https://en.wikipedia.org/wiki/Tide")) == "W")
        #expect(PhonePageRules.letter(for: url("https://news.bbc.co.uk/")) == "B")
        #expect(PhonePageRules.letter(for: url("http://localhost:3000/")) == "L")
        #expect(PhonePageRules.letter(for: nil, title: "music") == "M")
        #expect(PhonePageRules.letter(for: nil) == "\u{2022}")
    }

    /// WebKit names a bare address with a slash in its errors.
    @Test func plainHttpAlsoWithWebKitsSlash() {
        SchemelessAddresses.note(url("https://plain.example"))
        SchemelessAddresses.note(url("https://plain.example?q=1"))
        for asked in ["https://plain.example", "https://plain.example/", "https://plain.example/?q=1"] {
            #expect(PhonePageRules.plainAddress(for: url(asked), code: NSURLErrorCannotConnectToHost)?.scheme == "http")
        }
        let typed = PhonePageRules.typed("Loud.Example.com")
        #expect(typed == url("https://loud.example.com"))
        #expect(PhonePageRules.plainAddress(for: url("https://loud.example.com/"), code: NSURLErrorCannotConnectToHost) == url("http://loud.example.com/"))
        #expect(PhonePageRules.plainAddress(for: url("https://plain.example/other"), code: NSURLErrorCannotConnectToHost) == nil)
    }

    @Test func placesOfTabs() async {
        let store = PhoneStore(folder: nil), one = UUID(), two = UUID(), page = url("https://a.example/b"), website = UUID()
        let state = SavedStates.state([.init(address: "https://a.example/b", typed: ["note", "half a letter"])])
        store.keepPlace(of: one, state, at: page, website: website)
        store.keepPlace(of: two, state, at: page, website: website)
        #expect(store.place(of: one, at: page, website: website) == state, "with what was typed")
        #expect(store.place(of: one, at: url("https://a.example/c"), website: website) == nil, "it went somewhere else since")
        #expect(store.place(of: one, at: page, website: UUID()) == nil, "another profile's sign-ins")
        store.forgetPlaces(but: [two])
        #expect(store.place(of: one, at: page, website: website) == nil)
        #expect(store.place(of: two, at: page, website: website) != nil)
        store.keepPlace(of: two, nil, at: page, website: website)
        #expect(store.place(of: two, at: page, website: website) == nil)
    }

    @Test func problemsInWords() {
        #expect(PhonePageRules.problem(code: NSURLErrorCancelled, host: "a.example") == nil)
        #expect(PhonePageRules.problem(code: NSURLErrorCannotFindHost, host: "a.example")?.title == "There is no a.example")
        #expect(PhonePageRules.problem(code: -9999, host: "")?.title == "This page didn\u{2019}t open")
    }
}

struct ReadingTests {
    private func moved(_ way: [Double], end: Double = 2000, isTouched: Bool = true) -> PhoneReading {
        var reading = PhoneReading()
        for offset in way { reading.moved(to: offset, end: end, isTouched: isTouched) }
        return reading
    }

    @Test func theBarGivesWayOnTheWayDownOnly() {
        #expect(!moved([0, 10, 20]).isReading)
        #expect(moved([0, 10, 20, 40, 60]).isReading)
        // A finger that trembles changes nothing.
        #expect(moved([0, 40, 80, 70, 75, 65]).isReading)
        #expect(!moved([0, 100, 200, 190, 170]).isReading)
        #expect(!moved([0, 100, 200, 5]).isReading)
    }

    @Test func aShortPageOrOneThatMovesItselfKeepsTheBar() {
        #expect(!moved([0, 40, 80, 120], end: 130).isReading)
        #expect(!moved([0, 100, 500, 900], isTouched: false).isReading)
    }

    @Test func springingBackAtTheEndIsNotTurningAround() {
        #expect(moved([1800, 1900, 2000, 2060, 2100, 2040, 2000]).isReading)
    }

    @Test func pressingTheNameBringsTheBarBack() {
        var reading = moved([0, 100, 300])
        reading.show()
        #expect(!reading.isReading)
        reading.moved(to: 310, end: 2000, isTouched: true)
        #expect(!reading.isReading)
        reading.moved(to: 330, end: 2000, isTouched: true)
        #expect(reading.isReading)
    }

    @Test func favoritesThatShareALetterCanBeToldApart() {
        let tabs = [("https://mail.example", "Mail"), ("https://github.com", "GitHub"), ("https://gmail.com", "gmail"), ("https://g.example", "")].map { (url: URL(string: $0.0), title: $0.1) }
        #expect(PhonePageRules.marks(for: tabs) == ["M", "Gi", "Gm", "G"])
    }

    @Test func aDarkPageIsDark() {
        #expect(PhonePageRules.isDark(red: 0.1, green: 0.1, blue: 0.12))
        #expect(!PhonePageRules.isDark(red: 1, green: 1, blue: 1))
        #expect(!PhonePageRules.isDark(red: 0.92, green: 0.58, blue: 0.46))
    }

    @Test func anArticleRunsTheWayMostOfItsLettersDo() {
        #expect(PhonePageRules.isRightToLeft("حارس المنارة"))
        #expect(PhonePageRules.isRightToLeft("שומר המגדלור"))
        #expect(PhonePageRules.isRightToLeft("iPhone: كان حارس المنارة القديم ينزل إلى الماء كل صباح"))
        #expect(!PhonePageRules.isRightToLeft("The word حارس means keeper"))
        #expect(!PhonePageRules.isRightToLeft("灯台守"))
        #expect(!PhonePageRules.isRightToLeft("2026"))
        #expect(!PhonePageRules.isRightToLeft(""))
    }
}

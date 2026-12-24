import Foundation
import Testing
@testable import AereBrowserKit

private func url(_ text: String) -> URL { URL(string: text)! }
private func news(_ names: [String], title: String? = "The Feed") -> ParsedFeed {
    ParsedFeed(items: names.enumerated().map { ParsedFeedItem(guid: $1, title: $1, url: url("https://news.example/\($1)"), published: Date(timeIntervalSince1970: 1000 - Double($0))) }, title: title, skipped: 0)
}

struct TodayFolderTests {
    private func filled(_ count: Int = 5) -> (PhoneSidebar, [UUID]) {
        var sidebar = PhoneSidebar()
        let ids = (0..<count).reversed().map { sidebar.open(url("https://\($0).example/"), title: "\($0)") }
        return (sidebar, ids.reversed())  // as they are shown
    }
    private func shown(_ sidebar: PhoneSidebar) -> [String] {
        sidebar.today(in: sidebar.current, folder: nil).map { item in
            item.kind == .folder ? item.shownTitle + sidebar.today(in: sidebar.current, folder: item.id).map(\.shownTitle).description : item.shownTitle
        }
    }

    @Test func aFoldersNameStartsWithACapital() {
        #expect(["food and dining", "iPhone cases", "Travel", ""].map(PhoneSort.Group.title) == ["Food and dining", "iPhone cases", "Travel", ""])
    }

    @Test func aTabGoesIntoANewFolderAndTheFolderGoesWithItsLastTab() {
        var (sidebar, ids) = filled(3)
        let folder = sidebar.moveToNewFolder(ids[1], "Trip")
        #expect(shown(sidebar) == ["0", #"Trip["1"]"#, "2"])
        sidebar.move(ids[2], to: folder)
        #expect(sidebar.folders(for: sidebar[ids[0]]!).map(\.id) == [folder])
        #expect(sidebar.folders(for: sidebar[ids[1]]!).isEmpty)
        #expect(sidebar.syncEntities().allSatisfy { $0.kind != .item })
        sidebar.move(ids[1], to: nil)
        sidebar.pin(ids[2])
        #expect(sidebar[folder] == nil && sidebar[ids[2]]?.parent == nil)
        #expect(sidebar.today(in: sidebar.current).count == 2)
    }

    @Test func closingTheLastTabOfAFolderCanBeUndone() {
        var (sidebar, ids) = filled(2)
        sidebar.moveToNewFolder(ids[0], "Trip")
        let before = shown(sidebar)
        let gone = sidebar.close(ids[0])
        #expect(shown(sidebar) == ["1"] && gone.count == 2)
        sidebar.putBack(gone)
        #expect(shown(sidebar) == before)
        // Only the tab is left of it: it stands alone.
        let again = sidebar.close(ids[0]).filter { $0.kind == .tab }
        sidebar.putBack(again)
        #expect(shown(sidebar) == ["0", "1"])
    }

    @Test func aFolderInTodayClosesWithItsTabsOrLeavesThem() {
        var (sidebar, ids) = filled(3)
        let folder = sidebar.moveToNewFolder(ids[0], "Trip")!
        sidebar.move(ids[1], to: folder)
        let before = shown(sidebar)
        sidebar.show(ids[1])
        let gone = sidebar.closeFolder(folder)
        #expect(shown(sidebar) == ["2"] && sidebar.selected == nil)
        sidebar.putBack(gone)
        #expect(shown(sidebar) == before)
        sidebar.delete(folder)
        #expect(shown(sidebar) == ["0", "1", "2"])
    }

    @Test func undoPutsThemWhereTheyWere() {
        for closed in 0..<4 {
            var (sidebar, ids) = filled(4)
            let was = sidebar.items, before = shown(sidebar)
            let gone = sidebar.close(ids[closed])
            var other = sidebar
            sidebar.putBack(gone, was: was)
            #expect(shown(sidebar) == before && sidebar.isSound)
            // Another tab opened meanwhile, and a neighbor closed too.
            let new = other.open(URL(string: "https://new.example/"))
            other.close(ids[closed == 1 ? 2 : 1])
            other.putBack(gone, was: was)
            let left = other.today(in: other.current).map(\.id)
            #expect(left.filter { $0 != new } == was.map(\.id).filter { left.contains($0) } && left.count == 4)
        }
        // In a folder, with another one behind it.
        var (sidebar, ids) = filled(4)
        let folder = sidebar.moveToNewFolder(ids[2], "Trip")!
        sidebar.move(ids[1], to: folder)
        let was = sidebar.items, before = shown(sidebar)
        let gone = sidebar.closeFolder(folder)
        sidebar.putBack(gone, was: was)
        #expect(shown(sidebar) == before && sidebar.items == was)
    }

    @Test func clearingTodayTakesTheFolders() {
        var (sidebar, ids) = filled(3)
        sidebar.moveToNewFolder(ids[1], "Trip")
        let before = sidebar.items
        let gone = sidebar.clearToday(in: sidebar.current)
        #expect(sidebar.items.isEmpty)
        sidebar.putBack(gone)
        #expect(sidebar.items == before)
    }

    @Test func aTabInAClosedFolderOpensItWhenItIsShown() {
        var (sidebar, ids) = filled(2)
        let folder = sidebar.moveToNewFolder(ids[1])!
        sidebar.expand(folder, false)
        sidebar.show(ids[1])
        #expect(sidebar[folder]?.isExpanded == true)
    }

    @Test func ungroupingPutsTheTabsWhereTheFolderWas() {
        var (sidebar, ids) = filled(5)
        let folder = sidebar.moveToNewFolder(ids[2], "F")!
        sidebar.move(ids[0], to: folder)
        sidebar.move(ids[1], to: folder)
        sidebar.delete(folder)
        #expect(shown(sidebar) == ["0", "1", "2", "3", "4"])
    }

    @Test func theTabShownNextIsSeenInItsFolder() {
        var (sidebar, ids) = filled(3)
        let folder = sidebar.moveToNewFolder(ids[1])!
        sidebar.expand(folder, false)
        sidebar.show(ids[0])
        sidebar.close(ids[0])
        #expect(sidebar.selected?.id == ids[1] && sidebar[folder]?.isExpanded == true)
    }

    // MARK: Sorting

    @Test func tabsTheModelWasNotAskedAboutStay() {
        var (sidebar, ids) = filled(4)
        let folder = sidebar.moveToNewFolder(ids[3], "F")!
        let made = sidebar.sort([.init(name: "A", tabs: ids)], of: Array(ids[0...1]), in: sidebar.current)
        #expect(made?.tabs == 2 && sidebar[ids[3]]?.parent == folder && sidebar[ids[2]]?.parent == nil)
    }

    @Test func sortingMakesFoldersAndUndoPutsEverythingBack() throws {
        var (sidebar, ids) = filled(6)
        let blank = sidebar.open(nil)
        let trip = sidebar.moveToNewFolder(ids[0], "trip")!
        sidebar.moveToNewFolder(ids[5], "Old")
        sidebar.show(ids[3])
        #expect(!sidebar.sortable(in: sidebar.current).contains { $0.id == blank })
        let before = shown(sidebar), items = sidebar.items
        let made = sidebar.sort([.init(name: "Food", tabs: [ids[3], ids[1]]), .init(name: "Trip", tabs: [ids[4], ids[2], ids[1], UUID()]), .init(name: "Alone", tabs: [ids[5]])], of: sidebar.items.map(\.id), in: sidebar.current)
        let sort = try #require(made)
        #expect(shown(sidebar) == [#"Food["3", "1"]"#, #"trip["4", "2"]"#, "0", "New Tab", "5"])
        #expect(sidebar.today(in: sidebar.current).count == 7)
        #expect((sort.folders, sort.tabs) == (2, 4))
        let folders = sidebar.today(in: sidebar.current, folder: nil).filter { $0.kind == .folder }
        #expect(folders.map(\.isExpanded) == [true, false] && folders[1].id == trip)
        #expect(sidebar.selected?.id == ids[3])
        sidebar.moved(ids[1], to: url("https://1.example/later"), title: "Later")
        sidebar.rename(trip, to: "Mine")
        let done = sidebar.unsort(sort)
        #expect(done)
        #expect(shown(sidebar) == before.map { $0 == "1" ? "Later" : $0.replacingOccurrences(of: "trip", with: "Mine") })
        #expect(sidebar.items.map(\.id) == items.map(\.id))
    }

    @Test func nothingIsUndoneAfterSomethingMoved() throws {
        var (sidebar, ids) = filled(4)
        let made = sidebar.sort([.init(name: "A", tabs: [ids[0], ids[1]])], of: sidebar.items.map(\.id), in: sidebar.current)
        let sort = try #require(made)
        sidebar.close(ids[3])
        let now = sidebar
        let undone = sidebar.unsort(sort), none = sidebar.sort([], of: sidebar.items.map(\.id), in: sidebar.current), one = sidebar.sort([.init(name: "B", tabs: [ids[2], ids[2]])], of: sidebar.items.map(\.id), in: sidebar.current)
        #expect(!undone && none == nil && one == nil)
        #expect(sidebar == now)
    }

    @Test func otherSpacesAndPinnedTabsStayWhereTheyAre() throws {
        var (sidebar, ids) = filled(3)
        let other = UUID(), home = sidebar.current
        sidebar.putSpace(PhoneSpace(id: other, name: "Other", profile: sidebar.space.profile))
        sidebar.pin(ids[2])
        let theirs = sidebar.open(url("https://z.example/"), in: other)
        sidebar.go(to: home)
        let made = sidebar.sort([.init(name: "A", tabs: [ids[0], ids[1], theirs, ids[2]])], of: sidebar.items.map(\.id), in: home)
        #expect(made != nil)
        #expect(sidebar.today(in: other).map(\.id) == [theirs] && sidebar.pinned(in: home).map(\.id) == [ids[2]])
        #expect(Set(sidebar.items.map(\.id)).count == sidebar.items.count)
    }

    @Test func theFileOfAnOlderVersionIsRead() throws {
        var (sidebar, _) = filled(2)
        sidebar.makeFolder("F", in: sidebar.current)
        let data = try JSONEncoder().encode(sidebar)
        #expect(String(decoding: data, as: UTF8.self).contains("\"feed\"") == false)
        #expect(try JSONDecoder().decode(PhoneSidebar.self, from: data) == sidebar)
    }
}

struct FeedTests {
    private func filled(_ names: [String]) throws -> (PhoneSidebar, UUID) {
        var sidebar = PhoneSidebar()
        let id = sidebar.addFeed(url("https://news.example/feed"), in: sidebar.current, news(names), etag: "1", lastModified: nil)
        return (sidebar, try #require(id))
    }
    private func titles(_ sidebar: PhoneSidebar, _ folder: UUID) -> [String] { sidebar.pinned(in: sidebar.current, folder: folder).map(\.shownTitle) }
    private func tab(_ sidebar: PhoneSidebar, _ title: String) throws -> UUID { try #require(sidebar.items.first { $0.shownTitle == title }).id }

    @Test func newOnesComeAndOldOnesGoUnlessTheyWereOpened() throws {
        var (sidebar, folder) = try filled(["c", "b", "a"])
        #expect(titles(sidebar, folder) == ["c", "b", "a"] && sidebar[folder]?.shownTitle == "The Feed" && sidebar.newCount(in: folder) == 3)
        let a = try tab(sidebar, "a"), c = try tab(sidebar, "c")
        sidebar.show(a)
        #expect(sidebar.newCount(in: folder) == 2)
        sidebar.read(folder, .news(news(["d", "c"], title: "Renamed"), etag: nil, lastModified: nil))
        #expect(titles(sidebar, folder) == ["d", "c", "a"] && sidebar[a]?.id == a && sidebar[c] != nil)
        #expect(sidebar[folder]?.shownTitle == "Renamed")
        sidebar.rename(folder, to: "Mine")
        sidebar.read(folder, .news(news(["e"]), etag: nil, lastModified: nil))
        #expect(titles(sidebar, folder) == ["e", "a"] && sidebar[folder]?.shownTitle == "Mine")
    }

    @Test func aFullFolderLetsTheOldestOpenedOnesGoButNotTheOneOnScreen() throws {
        var (sidebar, folder) = try filled((0..<25).map { "old\($0)" })
        for index in 0..<25 { sidebar.show(try tab(sidebar, "old\(index)")) }  // the last is on screen
        sidebar.read(folder, .news(news((0..<20).map { "new\($0)" }), etag: nil, lastModified: nil))
        let left = titles(sidebar, folder)
        #expect(left.count == 25 && left.suffix(5) == ["old0", "old1", "old2", "old3", "old24"])
        sidebar.read(folder, .news(news((0..<25).map { "newer\($0)" }), etag: nil, lastModified: nil))
        #expect(titles(sidebar, folder).count == 26 && titles(sidebar, folder).last == "old24")
    }

    @Test func whatThePersonTookOutDoesNotComeAgain() throws {
        var (sidebar, folder) = try filled(["e", "d", "c", "b", "a"])
        let ids = try ["a", "b", "c", "d"].map { try tab(sidebar, $0) }
        sidebar.delete(ids[0]); sidebar.pin(ids[1]); sidebar.unpin(ids[2]); sidebar.favorite(ids[3])
        sidebar.read(folder, .news(news(["e", "d", "c", "b", "a"]), etag: nil, lastModified: nil))
        #expect(titles(sidebar, folder) == ["e"])
        #expect(sidebar.items.allSatisfy { $0.parent == folder || $0.entry == nil })
        #expect(sidebar.pinned(in: sidebar.current).map(\.id) == [folder, ids[1]])
    }

    @Test func unpinningIsUndoneWithItsPlaceInTheFeed() throws {
        var (sidebar, folder) = try filled(["b", "a"])
        let a = try tab(sidebar, "a"), b = try tab(sidebar, "b"), old = try #require(sidebar[a])
        sidebar.unpin(a)
        sidebar.pinAgain(old, after: b)
        sidebar.read(folder, .news(news(["b", "a"]), etag: nil, lastModified: nil))
        #expect(titles(sidebar, folder) == ["b", "a"] && sidebar[a] != nil)
        // The folder is gone meanwhile: an ordinary pinned tab.
        let again = try #require(sidebar[a])
        sidebar.unpin(a)
        sidebar.delete(folder)
        sidebar.pinAgain(again, after: nil)
        #expect(sidebar[a]?.parent == nil && sidebar[a]?.entry == nil && sidebar.items.count == 1)
    }

    @Test func aFeedStaysOnThisPhone() throws {
        var (sidebar, folder) = try filled(["b", "a"])
        let own = sidebar.makeFolder("Own", in: sidebar.current)
        #expect(sidebar.syncEntities().filter { $0.kind == .item }.map(\.id) == [own?.uuidString])
        // It can't take what syncs.
        let tab = sidebar.open(url("https://x.example/"))
        sidebar.pin(tab, folder: folder)
        #expect(sidebar[tab]?.section == .today)
        sidebar.pin(tab)
        #expect(!sidebar.folders(for: sidebar[tab]!).contains { $0.id == folder })
    }

    @Test func aFeedThatCannotBeReadIsStillKeptFromTheMacs() throws {
        let (sidebar, folder) = try filled(["b", "a"])
        let text = String(decoding: try JSONEncoder().encode(sidebar), as: UTF8.self)
        let broken = try JSONDecoder().decode(PhoneSidebar.self, from: Data(text.replacingOccurrences(of: "\"address\"", with: "\"place\"").utf8))
        #expect(broken[folder]?.feed != nil && broken.syncEntities().allSatisfy { $0.kind != .item })
        let other = try JSONDecoder().decode(PhoneSidebar.self, from: Data(text.replacingOccurrences(of: "\"isNamed\"", with: "\"named\"").utf8))
        #expect(other[folder]?.feed?.address == sidebar[folder]?.feed?.address && other[folder]?.feed?.etag == "1")
    }

    @Test func itsSpaceGoesAndTheFeedStays() throws {
        var (sidebar, folder) = try filled(["b", "a"])
        let home = sidebar.space, other = UUID()
        #expect(sidebar.isUntouched(home), "the Macs don't get an empty Space because of it")
        sidebar.putSpace(PhoneSpace(id: other, name: "Work", profile: home.profile))
        sidebar.removeSpace(home.id)
        #expect(sidebar.current == other && titles(sidebar, folder) == ["b", "a"] && sidebar.newCount(in: folder) == 2)
    }

    @Test func deletingTheFolderTakesItsTabsAndLeavesOthers() throws {
        var (sidebar, folder) = try filled(["b", "a"])
        sidebar.show(try tab(sidebar, "a"))
        sidebar.delete(folder)
        #expect(sidebar.items.isEmpty && sidebar.selected == nil)
    }

    @Test func troubleKeepsWhatIsThere() throws {
        var (sidebar, folder) = try filled(["b", "a"])
        sidebar.read(folder, .trouble("No answer"))
        #expect(titles(sidebar, folder) == ["b", "a"] && sidebar[folder]?.feed?.trouble == "No answer" && sidebar[folder]?.feed?.etag == "1")
        sidebar.read(folder, .nothingNew)
        #expect(sidebar[folder]?.feed?.trouble == nil && sidebar[folder]?.feed?.etag == "1")
    }

    @Test func itIsKeptOnTheDisk() throws {
        let (sidebar, _) = try filled(["b", "a"])
        #expect(try JSONDecoder().decode(PhoneSidebar.self, from: JSONEncoder().encode(sidebar)) == sidebar)
    }

    @Test @MainActor func theFoldersAreAskedWhenTheyAreOld() async throws {
        var asked: [String?] = []
        let feeds = PhoneFeeds { _, etag, _ in asked.append(etag); return asked.count == 3 ? .trouble("No") : .news(news(["\(asked.count)"]), etag: "tag\(asked.count)", lastModified: nil) }
        let browser = PhoneBrowser(folder: nil, transport: PracticeSyncTransport(cloud: PracticeCloud()), phoneName: "p", machine: { "m" }, feeds: feeds)
        #expect(await feeds.add("not an address", in: browser.sidebar.current) != nil)
        #expect(asked.isEmpty)
        #expect(await feeds.add("news.example/feed", in: browser.sidebar.current) == nil)
        let folder = try #require(browser.sidebar.items.first)
        #expect(folder.feed?.address == url("https://news.example/feed"))
        #expect(PhoneFeeds.address("http://news.example/feed") == url("https://news.example/feed"))
        await feeds.read(folder.id)
        #expect(asked == [nil, "tag1"] && browser.sidebar.items.map(\.shownTitle) == ["The Feed", "2"])
        #expect(await feeds.add("news.example/broken", in: browser.sidebar.current) == "No")
        #expect(browser.sidebar.items.count == 2)
    }

    @Test @MainActor func aFeedIsReadAsTheMacReadsIt() throws {
        let text = "<rss><channel><title>T</title><item><guid>1</guid><title>One &amp; two</title><link>/a</link></item><item><title>x</title><link>javascript:alert(1)</link></item></channel></rss>"
        let feed = try FeedParser.parse(Data(text.utf8), base: url("https://news.example/feed")).get()
        #expect(feed.items.map(\.title) == ["One & two"] && feed.items[0].url == url("https://news.example/a"))
        #expect(PhoneFeeds.offer(["javascript:1", "/feed.xml"], page: url("https://news.example/x")) == "https://news.example/feed.xml")
    }
}

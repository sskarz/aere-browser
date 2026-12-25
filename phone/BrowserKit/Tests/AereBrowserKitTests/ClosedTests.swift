import Foundation
import Testing
@testable import AereBrowserKit

@MainActor struct ClosedTests {
    private func url(_ text: String) -> URL { URL(string: text)! }
    private let hour: TimeInterval = 3600
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func browser(_ defaults: UserDefaults) -> PhoneBrowser {
        PhoneBrowser(folder: nil, transport: PracticeSyncTransport(cloud: PracticeCloud()), phoneName: "iPhone", machine: { "m" }, defaults: defaults)
    }
    private func fresh() -> UserDefaults { UserDefaults(suiteName: "aere-closed-tests-\(UUID().uuidString)")! }

    @Test func aClosedTabComesBack() {
        var sidebar = PhoneSidebar()
        let ids = (0..<3).map { sidebar.open(url("https://\($0).example/"), title: "\($0)", now: start) }
        sidebar.close(ids[1], now: start)
        sidebar.close(ids[0], now: start + 1)
        #expect(sidebar.closed.map(\.title) == ["0", "1"], "the last one first")
        sidebar.reopen(ids[1], now: start + 2)
        #expect(sidebar.selected?.id == ids[1])
        #expect(sidebar.today(in: sidebar.current).map(\.id) == [ids[1], ids[2]])
        #expect(sidebar.closed.map(\.id) == [ids[0]])
        sidebar.reopen(ids[1])
        #expect(sidebar.items.count == 2, "once")
    }

    @Test func undoTakesItOffTheList() {
        var sidebar = PhoneSidebar()
        for n in 0..<3 { sidebar.open(url("https://\(n).example/")) }
        let was = sidebar.items, gone = sidebar.clearToday(in: sidebar.current)
        #expect(sidebar.closed.count == 3)
        sidebar.putBack(gone, was: was)
        #expect(sidebar.closed.isEmpty && sidebar.items == was)
    }

    @Test func onlyPagesAreKept() {
        var sidebar = PhoneSidebar()
        let empty = sidebar.open(nil), file = sidebar.open(url("about:blank")), pinned = sidebar.open(url("https://a.example/"))
        sidebar.pin(pinned)
        for id in [empty, file, pinned] { sidebar.close(id) }
        #expect(sidebar.closed.isEmpty)
    }

    @Test func theSamePageIsOneRowAndOldOnesGo() {
        var sidebar = PhoneSidebar()
        for n in 0..<3 { sidebar.close(sidebar.open(url("https://a.example/"), now: start), now: start + Double(n)) }
        #expect(sidebar.closed.count == 1)
        sidebar.close(sidebar.open(url("https://b.example/"), now: start), now: start + 31 * 24 * hour)
        #expect(sidebar.closed.map(\.url) == [url("https://b.example/")])
        for n in 0..<250 { sidebar.close(sidebar.open(url("https://\(n).example/"), now: start), now: start + 31 * 24 * hour) }
        #expect(sidebar.closed.count == 200)
    }

    @Test func whatNobodyUsesIsPutAway() {
        var sidebar = PhoneSidebar()
        let old = sidebar.open(url("https://old.example/"), now: start), folded = sidebar.open(url("https://folded.example/"), now: start)
        let folder = sidebar.moveToNewFolder(folded)!
        let pinned = sidebar.open(url("https://pinned.example/"), now: start), new = sidebar.open(url("https://new.example/"), now: start + 10 * hour)
        sidebar.pin(pinned)
        let shown = sidebar.open(url("https://shown.example/"), now: start)
        #expect(sidebar.unused(for: 12 * hour, since: .distantPast, now: start + 11 * hour).isEmpty)
        let unused = Set(sidebar.unused(for: 12 * hour, since: .distantPast, now: start + 12 * hour).map(\.id))
        #expect(unused == [old, folded])
        sidebar.putAway(unused.union([shown, pinned, folder]), now: start + 12 * hour)
        #expect(Set(sidebar.items.map(\.id)) == [shown, new, pinned], "the folder goes with its last tab, the one on screen stays")
        #expect(Set(sidebar.closed.map(\.id)) == [old, folded])
        sidebar.reopen(folded)
        #expect(sidebar[folded]?.parent == nil && sidebar.selected?.id == folded)
    }

    @Test func whatIsOnScreenIsInUse() {
        var sidebar = PhoneSidebar()
        let read = sidebar.open(url("https://read.example/"), now: start)
        sidebar.stillShown(now: start + 20 * hour)
        sidebar.open(url("https://next.example/"), now: start + 20 * hour)
        #expect(sidebar.unused(for: 12 * hour, since: .distantPast, now: start + 21 * hour).isEmpty)
        #expect(sidebar.unused(for: 12 * hour, since: .distantPast, now: start + 32 * hour).map(\.id) == [read])
    }

    @Test func aShorterTimeCountsFromNow() {
        let defaults = fresh(), browser = browser(defaults), began = browser.archiveStart
        browser.change { $0.open(url("https://old.example/"), now: .distantPast); $0.open(url("https://shown.example/")) }
        #expect(browser.archiveID == "twelveHours")
        #expect(browser.unusedTabs(now: began + 11 * hour).isEmpty, "what was open before there was such a time")
        #expect(browser.unusedTabs(now: began + 12 * hour).count == 1)
        browser.setArchive(.oneWeek, now: began + 13 * hour)
        #expect(browser.archiveStart == began && browser.unusedTabs(now: began + 13 * hour).isEmpty)
        browser.setArchive(.oneDay, now: began + 100 * hour)
        #expect(browser.unusedTabs(now: began + 100 * hour).isEmpty)
        #expect(browser.unusedTabs(now: began + 124 * hour).count == 1)
        browser.setArchive(.never, now: began + 125 * hour)
        #expect(browser.unusedTabs(now: .distantFuture).isEmpty)
        let again = self.browser(defaults)
        #expect(again.archiveID == "never" && again.archiveStart == began + 100 * hour)
    }

    @Test func clearingHistoryForgetsThem() {
        var sidebar = PhoneSidebar()
        let own = sidebar.current, profile = UUID(), other = UUID()
        sidebar.putProfile(profile, name: "Work")
        sidebar.putSpace(PhoneSpace(id: other, name: "Work", profile: profile))
        for (space, name) in [(own, "a"), (own, "b"), (other, "c")] { sidebar.close(sidebar.open(url("https://me:secret@\(name).example/"), in: space)) }
        #expect(sidebar.current == other && sidebar.closed.count == 1, "only those of the profile the person is in")
        sidebar.go(to: own)
        #expect(sidebar.closed.count == 2)
        sidebar.forgetClosed(of: sidebar.space.profile, [url("https://a.example/")])
        #expect(sidebar.closed.map { $0.url?.host() } == ["b.example"])
        sidebar.forgetClosed(of: sidebar.space.profile)
        #expect(sidebar.closed.isEmpty)
        sidebar.go(to: other)
        #expect(sidebar.closed.count == 1)
    }

    @Test func aSpaceThatGoesLeavesThemToOneWithItsSignIns() {
        var sidebar = PhoneSidebar()
        let own = sidebar.current, mine = sidebar.space.profile, second = UUID(), third = UUID(), profile = UUID()
        sidebar.putProfile(profile, name: "Work")
        sidebar.putSpace(PhoneSpace(id: second, name: "Second", profile: mine))
        sidebar.putSpace(PhoneSpace(id: third, name: "Work", profile: profile))
        sidebar.close(sidebar.open(url("https://a.example/"), in: second))
        sidebar.close(sidebar.open(url("https://b.example/"), in: third))
        sidebar.removeSpace(second)
        sidebar.removeSpace(third)
        #expect(sidebar.current == own)
        #expect(sidebar.closed.map { $0.url?.host() } == ["a.example"])
        #expect(sidebar.closedList?.tabs.count == 1)
    }

    @Test func theyComeAlongWhenSpacesComeFromICloud() async {
        let cloud = cloudWithAMac(), phone = Device(cloud)
        phone.browser.change { let id = $0.open(url("https://a.example/")); $0.close(id) }
        let before = phone.browser.sidebar.closed
        #expect(before.count == 1)
        await phone.join()
        #expect(phone.browser.sidebar.closed.map(\.id) == before.map(\.id))
        await phone.restart()
        #expect(phone.browser.sidebar.closed.map(\.id) == before.map(\.id), "kept in the file")
        let other = Device(cloud, "Other")
        await other.join()
        #expect(other.browser.sidebar.closedList == nil, "only this phone's")
    }

    @Test func whatCannotBeReadCostsOnlyItself() throws {
        var sidebar = PhoneSidebar()
        let old = try JSONEncoder().encode(sidebar)
        #expect(!String(decoding: old, as: UTF8.self).contains("closedList"))
        #expect(try JSONDecoder().decode(PhoneSidebar.self, from: old) == sidebar, "a file from before")
        for n in 0..<2 { sidebar.close(sidebar.open(url("https://\(n).example/"), title: "Title \(n)", now: start), now: start) }
        let text = String(decoding: try JSONEncoder().encode(sidebar), as: UTF8.self)
        let bad = text.replacingOccurrences(of: "\"title\":\"Title 0\"", with: "\"title\":7")
        #expect(bad != text)
        let read = try JSONDecoder().decode(PhoneSidebar.self, from: Data(bad.utf8))
        #expect(read.isSound && read.closed.map(\.title) == ["Title 1"])
        let nonsense = text.replacingOccurrences(of: "\"tabs\":[", with: "\"other\":[")
        #expect(try JSONDecoder().decode(PhoneSidebar.self, from: Data(nonsense.utf8)).isSound)
    }
}

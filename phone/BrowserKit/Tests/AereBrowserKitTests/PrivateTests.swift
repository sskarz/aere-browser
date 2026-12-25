import Foundation
import Testing
@testable import AereBrowserKit

@MainActor struct PrivateTests {
    private func url(_ text: String) -> URL { URL(string: text)! }

    @Test func thePlaceGoesWithItsLastTab() {
        let device = Device(PracticeCloud()), browser = device.browser, home = browser.sidebar.current
        let open = browser.change { $0.open(url("https://a.example/")) }
        browser.change { $0.openPrivate() }
        #expect(browser.sidebar.isPrivate && browser.sidebar.spaces.count == 2, "it is there before it has a tab")
        let ids = browser.change { sidebar in (0..<2).map { sidebar.open(url("https://p\($0).example/")) } }
        #expect(browser.sidebar.profile(of: browser.sidebar[ids[0]]!)?.id != browser.sidebar.profile(of: browser.sidebar[open]!)?.id, "sign-ins of its own")
        browser.change { $0.close(ids[1]) }
        #expect(browser.sidebar.isPrivate)
        browser.change { $0.close(ids[0]) }
        #expect(!browser.sidebar.hasPrivate && browser.sidebar.current == home && browser.sidebar.selected?.id == open)
        #expect(browser.sidebar.spaces.count == 1 && browser.sidebar.profiles.count == 1)
        #expect(browser.sidebar.closed.isEmpty, "nothing says that they were there")
    }

    @Test func leftWithoutATabItGoes() {
        let browser = Device(PracticeCloud()).browser, home = browser.sidebar.current
        browser.change { $0.openPrivate() }
        browser.change { $0.go(to: home) }
        #expect(!browser.sidebar.hasPrivate)
        browser.change { $0.openPrivate(); $0.open(url("https://p.example/")) }
        browser.change { $0.go(to: home) }
        #expect(browser.sidebar.hasPrivate && !browser.sidebar.isPrivate, "with one it stays")
        let website = browser.sidebar.profiles.last!.website
        browser.change { $0.openPrivate() }
        #expect(browser.sidebar.isPrivate && browser.sidebar.isPrivate(website: website) && browser.sidebar.spaces.count == 2, "there is one place for them")
        browser.change { $0.closePrivate() }
        #expect(browser.sidebar.current == home && browser.sidebar.items.isEmpty)
        browser.change { $0.openPrivate() }
        #expect(!browser.sidebar.isPrivate(website: website), "and new sign-ins each time")
    }

    @Test func nothingIsWrittenDownOrSent() async {
        let cloud = cloudWithAMac(), phone = Device(cloud)
        await phone.join()
        let work = phone.space("Work").id
        phone.browser.change { $0.go(to: work); $0.open(url("https://open.example/")) }
        let before = phone.browser.sidebar.syncEntities()
        phone.browser.change { $0.openPrivate() }
        let id = phone.browser.change { $0.open(url("https://secret.example/"), title: "Secret") }
        phone.browser.change { $0.pin(id); $0.favorite(id) }
        #expect(phone.browser.sidebar[id]?.section == .today, "a pinned one would be sent")
        #expect(phone.browser.sidebar.kept.syncEntities() == before)
        #expect(!phone.browser.sync.sidebar().openTabs.contains { "\($0)".contains("secret") })
        await phone.sync()
        #expect(phone.browser.sidebar.isPrivate && phone.browser.sidebar[id] != nil, "sync leaves them alone")
        let other = Device(cloud, "Other")
        await other.join()
        #expect(other.spaces == ["Everyday", "Work"])
        // What a Mac changes comes in while they are open.
        other.browser.change { $0.go(to: other.space("Work").id) }
        other.pin("Docs", "https://docs.example.com/")
        await other.sync()
        await phone.sync()
        #expect(phone.pinned("Work") == ["Board", "Docs"] && phone.browser.sidebar.isPrivate && phone.browser.sidebar.selected?.id == id)
        await phone.restart()
        #expect(!phone.browser.sidebar.hasPrivate && phone.browser.sidebar.current == work && phone.browser.sidebar[id] == nil)
        #expect(!String(decoding: (try? JSONEncoder().encode(phone.browser.sidebar)) ?? Data(), as: UTF8.self).contains("secret"))
    }

    @Test func looksAreFreeOfWhatIsKept() async {
        let browser = Device(PracticeCloud()).browser
        browser.change { $0.open(url("https://known.example/"), title: "Known") }
        browser.store.visited(url("https://known.example/"), title: "Known", profile: browser.sidebar.space.profile)
        browser.change { $0.openPrivate() }
        #expect(await browser.rows(for: "known").allSatisfy { !"\($0)".contains("known.example") }, "neither History nor other tabs")
        #expect(browser.devices(in: browser.sidebar.current).isEmpty)
        #expect(browser.sidebar.space.look.isDark(false))
        let kept = browser.sidebar.kept
        #expect(kept == kept.kept && browser.sidebar.keptSpace.id == kept.current)
    }

    @Test func oldTabsAmongThemAreNotPutAway() {
        var sidebar = PhoneSidebar()
        sidebar.openPrivate()
        for n in 0..<2 { sidebar.open(url("https://\(n).example/"), now: .distantPast) }
        #expect(sidebar.unused(for: 1, since: .distantPast).isEmpty)
    }

    /// Asking what there is without them changes nothing about the others.
    @Test func withoutThemAllIsAsItWas() {
        var sidebar = PhoneSidebar()
        sidebar.open(url("https://a.example/"), now: Date(timeIntervalSinceReferenceDate: 0))
        let before = sidebar
        sidebar.openPrivate(now: Date(timeIntervalSinceReferenceDate: 0))
        sidebar.open(url("https://p.example/"))
        #expect(sidebar.kept == before)
        #expect(sidebar.kept.withPrivate(of: sidebar) == sidebar)
    }

    @Test func whatIsChosenForASiteIsNotWrittenDown() {
        let mine = UUID(), hidden = UUID(), one = URL(string: "https://shop.example/"), two = URL(string: "https://secret.example/")
        var sites = PhoneSites()
        sites[one, mine].ads = false
        sites[two, hidden].ads = false
        let kept = sites.without(hidden)
        #expect(kept[one, mine].ads == false && kept[two, hidden].ads == nil && sites[two, hidden].ads == false)
        #expect(sites.without(nil) == sites)
    }
}

import Foundation
import Testing
@testable import AereBrowserKit

private func url(_ text: String) -> URL { URL(string: text)! }

struct SiteAnswerTests {
    @Test func aSiteIsAllOfItsHosts() {
        #expect(PhoneSites.site(of: url("https://www.shop.example.co.uk/cart?a=1")) == "example.co.uk")
        #expect(PhoneSites.site(of: url("https://News.Example.com:8080/")) == "example.com")
        #expect(PhoneSites.site(of: url("http://192.168.1.1/")) == "192.168.1.1")
        #expect(PhoneSites.site(of: url("http://localhost:3000/")) == "localhost")
        // Everybody's own site there.
        #expect(PhoneSites.site(of: url("https://ann.github.io/")) == "ann.github.io")
        #expect(PhoneSites.site(of: url("about:blank")) == nil)
        #expect(PhoneSites.site(of: nil) == nil)
        #expect(PhonePageRules.isHost("www.Example.com", within: "example.com"))
        #expect(PhonePageRules.isHost("example.com", within: "example.com"))
        #expect(!PhonePageRules.isHost("notexample.com", within: "example.com"))
        #expect(!PhonePageRules.isHost(nil, within: "example.com"))
    }

    @Test func answersAreEachProfilesOwn() throws {
        var sites = PhoneSites()
        let me = UUID(), work = UUID()
        sites[url("https://www.example.com/a"), me].ads = false
        sites[url("https://example.com/b"), me].banners = false
        #expect(sites[url("https://m.example.com/"), me] == .init(ads: false, banners: false))
        #expect(sites[url("https://example.com/"), work] == .init())
        #expect(try JSONDecoder().decode(PhoneSites.self, from: JSONEncoder().encode(sites)) == sites)
        // As in Settings again: nothing is kept about the site.
        sites[url("https://example.com/"), me] = .init()
        sites.forget(but: [me])
        #expect(sites == PhoneSites())
        sites[url("https://example.com/"), work].ads = false
        sites.forget(but: [me])
        #expect(sites == PhoneSites())
    }

    @Test func theStoreKeepsOtherThingsBesideTheSidebar() async {
        let folder = FileManager.default.temporaryDirectory.appending(path: "aere-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = PhoneStore(folder: folder)
        store.keepValue("sites", Data([1, 2]))
        store.keep(PhoneSidebar(), startsOver: true)
        store.finish()
        #expect(PhoneStore(folder: folder).value("sites") == Data([1, 2]))
        store.keepValue("sites", nil)
        #expect(store.value("sites") == nil)
    }

    @Test func historyOfATime() async {
        let store = PhoneStore(folder: nil), me = UUID(), now = Date()
        store.visited(url("https://old.example/"), title: "Old", profile: me, at: now.addingTimeInterval(-7200))
        store.visited(url("https://new.example/"), title: "New", profile: me, at: now.addingTimeInterval(-60))
        store.visited(url("https://other.example/"), title: "Other", profile: UUID(), at: now)
        #expect(await store.pages(since: now.addingTimeInterval(-3600), profile: me) == [url("https://new.example/")])
    }
}

#if canImport(WebKit)
import WebKit

/// Servers with lists, and what they were asked.
private actor Lists {
    var texts: [String: String]
    var asked: [String] = []
    init(_ texts: [String: String]) { self.texts = texts }
    func say(_ name: String, _ text: String?) { texts[name] = text }
    func forget() { asked = [] }
    func answer(_ url: URL, _ etag: String?) -> FilterListManager.FetchResult {
        let name = url.lastPathComponent
        asked.append(name)
        guard let text = texts[name] else { return .failure("network error") }
        let tag = "\(text.utf8.count)"
        return etag == tag ? .notModified : .success(Data(text.utf8), etag: tag, lastModified: nil)
    }
}

@MainActor private final class Phone {
    let folder = FileManager.default.temporaryDirectory.appending(path: "aere-\(UUID().uuidString)", directoryHint: .isDirectory)
    let defaults = UserDefaults(suiteName: "aere-blocking-\(UUID().uuidString)")!
    let lists: Lists
    let me = UUID()
    static let sources: [FilterListManager.Source] = [
        .init(id: "one", name: "One", url: url("https://lists.example/one")),
        .init(id: "daily", name: "Daily", url: url("https://lists.example/daily"), updateInterval: 24 * 3600),
        .init(id: "more", name: "More", url: url("https://lists.example/more"), enabledByDefault: false),
    ]

    init(_ texts: [String: String]) { lists = Lists(texts) }
    deinit { try? FileManager.default.removeItem(at: folder) }

    func start() -> PhoneBlocking {
        let lists = lists
        return PhoneBlocking(folder: folder.appending(path: "Blocking"), store: PhoneStore(folder: folder), defaults: defaults, sources: Self.sources) { url, etag, _ in await lists.answer(url, etag) }
    }

    func page(_ blocking: PhoneBlocking) -> (PhonePageBlocking, WKUserContentController) {
        let controller = WKUserContentController(), me = me
        controller.addUserScript(WKUserScript(source: "own", injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        return (PhonePageBlocking(blocking, controller: controller) { me }, controller)
    }
}

@MainActor private func eventually(_ isTrue: () async -> Bool) async -> Bool {
    for _ in 0..<500 {
        if await isTrue() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}

@MainActor struct BlockingTests {
    private static let one = """
    [Adblock Plus 2.0]
    ||ads.example^
    a-site.example##.banner
    b-site.example#@#+js()
    b-site.example##+js(set-constant, adsLoaded, true)
    ||free.example^$removeparam=gclid
    @@||fine.example^$document
    """

    @Test func blocksWithTheListsAndFindsThemAgainAtTheNextStart() async throws {
        let phone = Phone(["one": Self.one, "daily": "||quick.example^\n##.x"])
        var blocking = phone.start()
        await blocking.ready()
        // Nothing is loaded before the app is open.
        #expect(await phone.lists.asked.isEmpty)
        blocking.wake()
        #expect(await eventually { blocking.rules != nil && !blocking.isWorking })
        #expect(await Set(phone.lists.asked) == ["one", "daily"])
        #expect(!blocking.isMissingLists)
        #expect(blocking.updated != nil)
        let hashes = blocking.rules?.plan.hashes

        await phone.lists.forget()
        blocking = phone.start()
        blocking.wake()
        await blocking.ready()
        #expect(blocking.rules?.plan.hashes == hashes)
        #expect(blocking.rules?.shards.count == hashes?.count)
        // They are new enough.
        try await Task.sleep(for: .milliseconds(200))
        #expect(await phone.lists.asked.isEmpty)
        #expect(!blocking.isWorking)
    }

    @Test func aPageGetsWhatItsSiteNeeds() async throws {
        let phone = Phone(["one": Self.one, "daily": "||quick.example^"]), blocking = phone.start()
        blocking.wake()
        #expect(await eventually { blocking.rules != nil })
        let (page, controller) = phone.page(blocking), all = blocking.rules!.shards.count + 1
        page.prepare(for: url("https://a-site.example/"))
        #expect(page.attached.count == all)
        #expect(controller.userScripts.count == 2)
        #expect(page.added == [CookieBannerScript.source])
        // The rules that hide something on another site stay away.
        page.prepare(for: url("https://b-site.example/"))
        #expect(page.attached.count == all - 1)
        #expect(controller.userScripts.count == 3)
        #expect(controller.userScripts.first?.source == "own")
        #expect(page.added.contains { $0.contains("adsLoaded") })

        // One site without it, on all its hosts.
        blocking.setBlocksAds(false, on: url("https://b-site.example/"), profile: phone.me)
        #expect(page.attached.isEmpty)
        page.prepare(for: url("https://www.b-site.example/x"))
        #expect(page.attached.isEmpty)
        #expect(page.added == [CookieBannerScript.source])
        page.prepare(for: url("https://c.example/"))
        #expect(page.attached.count == all - 1)
        #expect(!phone.start().blocksAds(on: url("https://b-site.example/"), profile: phone.me))
        #expect(blocking.blocksAds(on: url("https://b-site.example/"), profile: UUID()))

        blocking.isOn = false
        #expect(page.attached.isEmpty)
        blocking.isOn = true
        #expect(await eventually { page.attached.count == all - 1 })
        #expect(phone.start().isOn)
    }

    @Test func addressesLoseWhatFollowsThePerson() async {
        let phone = Phone(["one": Self.one, "daily": "||quick.example^"]), blocking = phone.start()
        blocking.wake()
        #expect(await eventually { blocking.rules != nil })
        let (page, _) = phone.page(blocking), dirty = url("https://free.example/a?gclid=1&b=2")
        #expect(page.cleaned(dirty) == url("https://free.example/a?b=2"))
        #expect(page.cleaned(url("https://free.example/a?b=2")) == nil)
        #expect(page.cleaned(url("https://other.example/a?gclid=1")) == nil)
        // The site puts it back each time.
        #expect(page.cleaned(dirty) != nil)
        #expect(page.cleaned(dirty) == nil)
        blocking.setBlocksAds(false, on: dirty, profile: phone.me)
        #expect(phone.page(blocking).0.cleaned(dirty) == nil)
    }

    @Test func bannersAreRejectedWhereThePersonWants() async {
        let phone = Phone([:]), blocking = phone.start(), site = url("https://www.news.example/a")
        let (page, _) = phone.page(blocking)
        func may() -> Bool? { page.answer(["kind": "permit", "cmp": "OneTrust"], page: site)?["allow"] as? Bool }
        #expect(may() == true)
        #expect(page.answer(["kind": "permit", "cmp": "Somebody"], page: site) == nil)
        #expect(page.answer("permit", page: site) == nil)
        blocking.setRejectsBanners(false, on: site, profile: phone.me)
        #expect(may() == false)
        page.prepare(for: site)
        #expect(page.added.isEmpty)
        // One site with it while Settings says no.
        blocking.rejectsBanners = false
        blocking.setRejectsBanners(true, on: site, profile: phone.me)
        #expect(may() == true)
        #expect(!blocking.rejectsBanners(on: url("https://other.example/"), profile: phone.me))

        func isHandled() -> Bool? { page.answer(["kind": "status", "cmp": "OneTrust"], page: site)?["handled"] as? Bool }
        #expect(isHandled() == false)
        _ = page.answer(["kind": "handled", "cmp": "OneTrust", "outcome": "rejected"], page: site)
        #expect(isHandled() == true)
        page.arrived(at: site)
        #expect(isHandled() == false)
    }

    @Test func aListThatDoesntComeLeavesTheOthers() async {
        let phone = Phone(["one": Self.one]), blocking = phone.start()
        blocking.wake()
        #expect(await eventually { blocking.rules != nil && !blocking.isWorking })
        #expect(blocking.isMissingLists)
        let first = blocking.rules?.plan.hashes
        // Not asked again at once, but when there is a connection again.
        await phone.lists.forget()
        await phone.lists.say("daily", "||quick.example^")
        blocking.wake()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(await phone.lists.asked.isEmpty)
        blocking.askAgain()
        #expect(await eventually { blocking.rules?.plan.hashes != first && !blocking.isWorking })
        #expect(await phone.lists.asked == ["daily"])
        #expect(!blocking.isMissingLists)

        // A page to log in to a Wi-Fi doesn't take a good list's place.
        let good = blocking.rules?.plan.hashes
        await phone.lists.say("one", "<html>||log in##</html>")
        blocking.update()
        #expect(await eventually { !blocking.isWorking && blocking.updated != nil })
        #expect(await eventually { await phone.lists.asked.count == 3 })
        try? await Task.sleep(for: .milliseconds(200))
        #expect(blocking.rules?.plan.hashes == good)
        #expect(!blocking.isMissingLists)
    }

    @Test func listsAreChosen() async {
        let phone = Phone(["one": Self.one, "daily": "||quick.example^", "more": "||more.example^"]), blocking = phone.start()
        blocking.wake()
        #expect(await eventually { blocking.rules != nil && !blocking.isWorking })
        let first = blocking.rules?.key
        blocking.setList("more", isOn: true)
        #expect(blocking.lists.map(\.isOn) == [true, true, true])
        #expect(await eventually { blocking.rules?.key != first && !blocking.isWorking })
        for source in Phone.sources { blocking.setList(source.id, isOn: false) }
        #expect(await eventually { blocking.rules == nil && !blocking.isWorking })
        #expect(phone.start().lists.map(\.isOn) == [false, false, false])
        blocking.setList("one", isOn: true)
        #expect(await eventually { blocking.rules != nil })
    }

    @Test func aListIsAskedForWhenItIsOld() {
        let now = Date(), week = Phone.sources[0], daily = Phone.sources[1]
        func state(_ hours: Double, error: String? = nil, hasText: Bool = true) -> FilterListManager.ListState {
            var state = FilterListManager.ListState(url: "")
            state.fetchedAt = hasText ? now.addingTimeInterval(-3600 * 24 * 30) : nil
            state.checkedAt = now.addingTimeInterval(-3600 * hours)
            state.error = error
            return state
        }
        #expect(PhoneBlocking.isDue(week, nil, now: now))
        #expect(!PhoneBlocking.isDue(week, state(25), now: now))
        #expect(PhoneBlocking.isDue(daily, state(25), now: now))
        #expect(PhoneBlocking.isDue(week, state(24 * 8), now: now))
        #expect(!PhoneBlocking.isDue(week, state(0.1, error: "x", hasText: false), now: now))
        #expect(PhoneBlocking.isDue(week, state(0.5, error: "x"), now: now))
        // The phone's clock was wrong.
        #expect(PhoneBlocking.isDue(week, state(-48), now: now))
    }

    @Test func theMacsScriptOnlyRejects() {
        #expect(CookieBannerScript.source.contains("aereCookies"))
        #expect(!CookieBannerScript.platforms.isEmpty)
        #expect(CookieBannerScript.platforms.allSatisfy { CookieBannerScript.source.contains($0) })
    }
}
#endif

import Foundation
import Testing
@testable import AereBrowserKit

private func url(_ text: String) -> URL { URL(string: text)! }

/// What was asked for, and what it says to that.
private actor Site {
    var asked: [String] = []
    var answer = PhoneIcons.Answer.icon(Data([1]))
    var page: (html: String, address: URL)?
    /// Nil: every host has an icon.
    var hosts: Set<String>?
    func only(_ hosts: Set<String>) { self.hosts = hosts }
    init(html: String = "", at address: String? = nil) { page = address.map { (html, url($0)) } }
    func say(_ answer: PhoneIcons.Answer) { self.answer = answer }
    func icon(_ icons: [URL]) -> PhoneIcons.Answer {
        asked += icons.prefix(1).map(\.absoluteString)
        if let hosts, !icons.contains(where: { hosts.contains($0.host() ?? "") }) { return .none }
        return answer
    }
}

@MainActor private func store(_ site: Site, folder: URL? = nil) -> PhoneIcons {
    PhoneIcons(folder: folder, fetch: { await site.icon($0) }, read: { _ in await site.page })
}

@MainActor private func eventually(_ isTrue: () async -> Bool) async -> Bool {
    for _ in 0..<200 {
        if await isTrue() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}

@MainActor struct IconTests {
    private let me = UUID()

    @Test func aTabThatWasNeverOpenGetsItsSitesIcon() async {
        let site = Site(html: "<head><link rel='shortcut icon' href=\"/a>b.png?x=1&amp;y=2\" sizes=64x64></head>", at: "https://www.shop.com/en/")
        let icons = store(site)
        #expect(icons.icon(for: url("https://shop.com/cart?secret=1"), profile: me) == nil)
        icons.want(url("https://shop.com/cart?secret=1"), profile: me)
        #expect(await eventually { icons.icon(for: url("https://shop.com/other"), profile: me) != nil })
        #expect(await site.asked == ["https://www.shop.com/a%3Eb.png?x=1&y=2"])
        // Another profile's tabs don't say where this one was.
        #expect(icons.icon(for: url("https://shop.com/"), profile: UUID()) == nil)
        // It is known now.
        icons.want(url("https://shop.com/"), profile: me)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(await site.asked.count == 1)
    }

    @Test func aPhonesOwnAddressIsTheSameSite() async {
        let site = Site(html: "<link rel=icon sizes=144x144 href=/144.png>", at: "https://m.video.com/"), icons = store(site)
        icons.want(url("https://www.video.com/"), profile: me)
        #expect(await eventually { icons.icon(for: url("https://video.com/watch"), profile: me) != nil })
        #expect(await site.asked == ["https://m.video.com/144.png"])
        #expect(icons.icon(for: url("https://m.video.com/"), profile: me) != nil)
        // These are other sites.
        #expect(["https://music.video.com/", "https://www.video.com:8443/"].allSatisfy { icons.icon(for: url($0), profile: me) == nil })
        icons.said(nil, page: url("https://m.co.uk/"), profile: me)
        #expect(await eventually { icons.icon(for: url("https://m.co.uk/"), profile: me) != nil })
        #expect(icons.icon(for: url("https://co.uk/"), profile: me) == nil)
    }

    @Test func aSmallIconIsOnlyTheLastResort() {
        func icons(_ sizes: String, _ rel: String = "icon", _ file: String = "i.png") -> [String] {
            PhoneIcons.icons([DeclaredIcon(href: "https://a.com/\(file)", rel: rel, sizes: sizes, type: "")], origin: "https://a.com").map(\.path)
        }
        #expect(icons("32x32") == ["/apple-touch-icon.png", "/i.png", "/favicon.ico"])
        #expect(icons("", "icon", "i.svg") == ["/apple-touch-icon.png", "/favicon.ico"])
        #expect(icons("96x96") == ["/i.png", "/favicon.ico"])
        #expect(icons("", "apple-touch-icon") == ["/i.png", "/favicon.ico"])
    }

    @Test func aSignInPageElsewhereDoesntLendItsIcon() async {
        let site = Site(html: "<link rel=icon href=/login.png>", at: "https://accounts.mail.com/")
        let icons = store(site)
        icons.want(url("https://inbox.mail.com/"), profile: me)
        #expect(await eventually { icons.icon(for: url("https://inbox.mail.com/"), profile: me) != nil })
        #expect(await site.asked == ["https://inbox.mail.com/apple-touch-icon.png"])
    }

    @Test func aSiteBehindASignInGetsItsFamilysIcon() async {
        // Its own sign-in page has one.
        let site = Site(html: "<link rel=icon sizes=96x96 href=/login.png>", at: "https://login.shop.com/"), icons = store(site)
        await site.only(["login.shop.com"])
        icons.want(url("https://app.shop.com/"), profile: me)
        #expect(await eventually { icons.icon(for: url("https://app.shop.com/"), profile: me) != nil })
        #expect(await site.asked == ["https://app.shop.com/apple-touch-icon.png", "https://login.shop.com/login.png"])
        // Someone else's doesn't count, and neither does the house where strangers have theirs.
        let other = Site(html: "<link rel=icon sizes=96x96 href=/login.png>", at: "https://sso.com/"), others = store(other)
        await other.only(["sso.com", "github.io"])
        others.want(url("https://app.shop.com/"), profile: me)
        others.want(url("https://me.github.io/"), profile: me)
        #expect(await eventually { await other.asked.count == 2 })
        try? await Task.sleep(for: .milliseconds(50))
        #expect(others.icon(for: url("https://app.shop.com/"), profile: me) == nil && others.icon(for: url("https://me.github.io/"), profile: me) == nil)
    }

    @Test func googlesAppsHaveTheirOwnIconsWithoutAnAccount() async {
        let site = Site(html: "<link rel=icon href=/g.png>", at: "https://accounts.google.com/signin"), icons = store(site)
        await site.only(["www.gstatic.com"])
        icons.want(url("https://calendar.google.com/calendar/u/0/r"), profile: me)
        #expect(await eventually { icons.icon(for: url("https://calendar.google.com/"), profile: me) != nil })
        #expect(await site.asked.last?.contains("/calendar_2020q4") == true)
        #expect(PhoneIcons.googleApp(url("https://calendar.google.com.evil.com/")) == nil && PhoneIcons.googleApp(url("https://www.google.com/")) == nil)
    }

    @Test func theOpenPageKnowsBetterThanAGuess() async {
        let site = Site(), icons = store(site), page = url("https://a.com/")
        icons.want(page, profile: me)
        #expect(await eventually { icons.icon(for: page, profile: me) != nil })
        let guess = icons.icon(for: page, profile: me)
        icons.said([["href": "https://cdn.a.com/i.png", "rel": "icon", "sizes": "64x64"]], page: page, profile: me)
        #expect(await eventually { icons.icon(for: page, profile: me) != guess })
        // Said by the page, it stays for a week.
        icons.said([["href": "https://cdn.a.com/new.png", "rel": "icon", "sizes": "64x64"]], page: page, profile: me)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(await site.asked == ["https://a.com/apple-touch-icon.png", "https://cdn.a.com/i.png"])
    }

    #if !os(Linux)
    /// Bug class (2026-12-25, apod.nasa.gov): an empty picture that was kept leaves the site's tile empty instead of showing its letter.
    @Test func anEmptyPictureThatWasKeptIsNoIcon() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "AereIcons-\(UUID().uuidString)"), page = url("https://a.com/")
        defer { try? FileManager.default.removeItem(at: folder) }
        let empty = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGNgAAIAAAUAAXpeqz8AAAAASUVORK5CYII="))
        let red = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg=="))
        for (png, isKept) in [(empty, false), (red, true)] {
            let site = Site(), icons = store(site, folder: folder)
            await site.say(.icon(png))
            icons.said([["href": "https://a.com/i.png", "rel": "icon", "sizes": "64x64"]], page: page, profile: me)
            #expect(await eventually { icons.icon(for: page, profile: me)?.png == png })
            #expect((store(site, folder: folder).icon(for: page, profile: me) != nil) == isKept)
        }
    }
    #endif

    @Test func aFailureKeepsTheIconAndIsntRepeatedAtOnce() async {
        let site = Site(), icons = store(site), page = url("https://a.com/")
        icons.want(page, profile: me)
        #expect(await eventually { icons.icon(for: page, profile: me) != nil })
        await site.say(.none)
        icons.said(nil, page: page, profile: me)
        #expect(await eventually { await site.asked.count == 2 })
        try? await Task.sleep(for: .milliseconds(50))
        icons.said(nil, page: page, profile: me)
        #expect(icons.icon(for: page, profile: me) != nil)
        // Without a connection a minute is enough.
        await site.say(.unreachable)
        icons.said(nil, page: page, profile: me, now: Date(timeIntervalSinceNow: 3700))
        #expect(await eventually { await site.asked.count == 3 })
        try? await Task.sleep(for: .milliseconds(50))
        icons.said(nil, page: page, profile: me, now: Date(timeIntervalSinceNow: 70))
        #expect(await eventually { await site.asked.count == 4 })
    }

    @Test func aGuessThatFailedDoesntKeepTheOpenPageFromSaying() async {
        let site = Site(), icons = store(site), page = url("https://a.com/"), named = [["href": "https://a.com/i.png", "rel": "icon", "sizes": "64x64"]]
        await site.say(.none)
        icons.want(page, profile: me)
        #expect(await eventually { await site.asked.count == 1 })
        try? await Task.sleep(for: .milliseconds(50))
        await site.say(.icon(Data([2])))
        icons.said(named, page: page, profile: me)
        #expect(await eventually { icons.icon(for: page, profile: me)?.png == Data([2]) })
        // Nor does one that is still on its way, and that one doesn't come back over it.
        let other = url("https://b.com/")
        icons.want(other, profile: me)
        icons.said(named, page: other, profile: me)
        #expect(await eventually { icons.icon(for: other, profile: me) != nil })
        let shown = icons.icon(for: other, profile: me)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(icons.icon(for: other, profile: me) == shown)
    }

    @Test func aPageWithoutAnIconLeavesItToTheGuess() async {
        let site = Site(), icons = store(site), page = url("https://a.com/")
        await site.say(.none)
        icons.want(page, profile: me)
        icons.said(nil, page: page, profile: me)
        let turn = icons.turn
        #expect(await eventually { icons.turn != turn })
        await site.say(.icon(Data([3])))
        icons.want(page, profile: me)
        #expect(await eventually { icons.icon(for: page, profile: me)?.png == Data([3]) })
    }

    @Test func whatWasOutOfReachIsAskedForAgainWithAConnection() async {
        let site = Site(), icons = store(site), page = url("https://a.com/")
        await site.say(.unreachable)
        icons.want(page, profile: me)
        #expect(await eventually { await site.asked.count == 1 })
        try? await Task.sleep(for: .milliseconds(50))
        await site.say(.icon(Data([1])))
        icons.want(page, profile: me)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(await site.asked.count == 1)
        let turn = icons.turn
        icons.askAgain()
        #expect(icons.turn != turn)
        icons.want(page, profile: me)
        #expect(await eventually { icons.icon(for: page, profile: me) != nil })
    }

    @Test func iconsAreThereAtTheNextStartUntilTheyAreDeleted() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString), site = Site(), page = url("https://a.com/"), other = url("https://b.com/")
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = store(site, folder: folder), you = UUID()
        for (page, profile) in [(page, me), (other, me), (page, you)] { first.want(page, profile: profile) }
        #expect(await eventually { first.icon(for: page, profile: me) != nil && first.icon(for: other, profile: me) != nil && first.icon(for: page, profile: you) != nil })
        let second = store(site, folder: folder)
        #expect(second.icon(for: page, profile: me)?.png == Data([1]))
        // (A tab is still open there, at the site's address for phones.)
        second.forget(profile: me, [page], tabs: [url("https://m.a.com/x")])
        #expect(second.icon(for: page, profile: me) != nil)
        second.forget(profile: me, [page])
        #expect(second.icon(for: page, profile: me) == nil)
        #expect(second.icon(for: other, profile: me) != nil)
        second.forget(profile: me)
        #expect(second.icon(for: other, profile: me) == nil)
        #expect(second.icon(for: page, profile: you) != nil)
        second.forget(but: [me])
        let third = store(site, folder: folder)
        #expect([page, other].allSatisfy { third.icon(for: $0, profile: me) == nil } && third.icon(for: page, profile: you) == nil)
    }

    @Test func whatWasOnItsWayWhenIconsWereDeletedDoesntComeBack() async {
        let site = Site(), icons = store(site), page = url("https://a.com/")
        icons.want(page, profile: me)
        icons.forget(profile: me)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(icons.icon(for: page, profile: me) == nil)
        icons.want(page, profile: me)
        #expect(await eventually { icons.icon(for: page, profile: me) != nil })
    }

    @Test func deletingOnesIconsLeavesTheOthersOnTheirWay() async {
        let site = Site(), icons = store(site), you = UUID()
        for number in 0..<10 { for profile in [me, you] { icons.want(url("https://s\(number).com/"), profile: profile) } }
        icons.forget(profile: me, [url("https://s9.com/")])
        icons.forget(but: [me])
        #expect(await eventually { (0..<9).allSatisfy { icons.icon(for: url("https://s\($0).com/"), profile: me) != nil } })
        try? await Task.sleep(for: .milliseconds(50))
        #expect(icons.icon(for: url("https://s9.com/"), profile: me) == nil)
        #expect((0..<10).allSatisfy { icons.icon(for: url("https://s\($0).com/"), profile: you) == nil })
    }

    @Test func aPageShutOffFromItsSiteHasNoIcon() {
        #expect(PhoneIcons.page(scheme: "", host: "", port: 0) == nil)
        #expect(PhoneIcons.page(scheme: "about", host: "", port: 0) == nil)
        #expect(PhoneIcons.page(scheme: "https", host: "a.com", port: 0) == url("https://a.com/"))
        #expect(PhoneIcons.page(scheme: "http", host: "a.com", port: 8080) == url("http://a.com:8080/"))
    }

    @Test func manyTabsWaitForEachOther() async {
        let site = Site(), icons = store(site)
        for number in 0..<30 { icons.want(url("https://s\(number).com/"), profile: me) }
        #expect(await eventually { (0..<30).allSatisfy { icons.icon(for: url("https://s\($0).com/"), profile: me) != nil } })
    }

    @Test func nobodyIsAskedInThePersonsOwnNetwork() {
        for text in ["http://192.168.1.1/", "https://10.0.0.1/", "http://[::1]/", "http://router/", "https://nas.local/", "http://localhost:3000/", "https://me:pw@a.com/", "https://127.1/", "https://0x7f.0x1/"] {
            #expect(!PhoneIcons.isPublic(url(text)), "\(text)")
        }
        #expect(PhoneIcons.isPublic(url("https://a.com:8443/x")))
        let icons = [("https://192.168.1.1/x.png", "64x64"), ("http://a.com:80/y.png", "64x64"), ("javascript:1", ""), ("https://a.com/z.svg", "")].map { DeclaredIcon(href: $0.0, rel: "icon", sizes: $0.1, type: "") }
        #expect(PhoneIcons.icons(icons, origin: "https://a.com").map(\.absoluteString) == ["https://a.com/y.png", "https://a.com/favicon.ico"])
    }

    @Test func linksAreReadFromAPagesText() {
        let html = """
            <html><head><base href="/deep/"><LINK REL="apple-touch-icon" HREF="touch.png"><link rel=stylesheet href=x.css><linked rel=icon href=no.png>
            <link
              rel='icon' type='image/png' sizes='32x32' href='//cdn.b.com/32.png'><link rel="mask-icon" href="mask.svg"><link rel=icon href="">
            """
        let found = PhoneIcons.links(in: html, at: url("https://a.com/en/start"))
        #expect(found.map(\.href) == ["https://a.com/deep/touch.png", "https://cdn.b.com/32.png"])
        #expect(found.map(\.sizes) == ["", "32x32"])
    }

    @Test func aHostilePageIsReadQuickly() {
        let start = Date()
        for piece in ["<link ", "<link rel=\"", "<link rel=icon href=' "] { _ = PhoneIcons.links(in: String(repeating: piece, count: 512 * 1024 / piece.count), at: url("https://a.com/")) }
        #expect(Date().timeIntervalSince(start) < 10)
    }

    @Test func aPagesMessageIsNotTrusted() {
        #expect(PhoneIcons.declared("x").isEmpty)
        #expect(PhoneIcons.declared([["href": 1], ["href": ""], ["href": String(repeating: "a", count: 3000)], ["href": "https://a.com/i.png", "rel": String(repeating: "r", count: 100)]]).map(\.rel.count) == [64])
    }
}

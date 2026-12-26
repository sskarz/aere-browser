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

/// Where the finished rules are, and what it was asked for.
private actor Server {
    private var files: [String: Data] = [:]
    private var asked: [String] = []
    private var isOffline = false, isHeld = false
    private var free: String?
    private var busy: [String: Int] = [:], outOfReach: Set<String> = []

    func isOffline(_ new: Bool) { isOffline = new }
    /// What is asked meanwhile is answered afterwards, as it would have been.
    func isHeld(_ new: Bool, but file: String? = nil) { (isHeld, free) = (new, file) }
    func isOutOfReach(_ files: Set<String>) { outOfReach = files }
    /// So many times this file isn't given out.
    func isBusy(_ file: String, times: Int) { busy[file] = times }
    func put(_ plan: FilterListConverter.ShardPlan) throws {
        files = ["index.json": try JSONEncoder().encode(FilterListManager.PlanCache(key: FilterListConverter.hash(plan.hashes.joined()), plan: plan))]
        for (part, hash) in zip(plan.shards, plan.hashes) { files[hash + ".txt"] = Data(part.joined(separator: "\n").utf8) }
    }
    func put(_ name: String, _ text: String?) { files[name] = text.map { Data($0.utf8) } }
    func take() -> [String] {
        defer { asked = [] }
        return asked
    }
    func answer(_ url: URL, _ etag: String?) async -> FilterListManager.FetchResult {
        asked.append(url.lastPathComponent)
        let isOffline = isOffline
        while isHeld, url.lastPathComponent != free { try? await Task.sleep(for: .milliseconds(5)) }
        guard !isOffline, !outOfReach.contains(url.lastPathComponent) else { return .failure("network error") }
        if let times = busy[url.lastPathComponent], times > 0 {
            busy[url.lastPathComponent] = times - 1
            return .failure("HTTP 503")
        }
        guard url.deletingLastPathComponent().absoluteString == PhoneBrowser.adRules.absoluteString, let file = files[url.lastPathComponent] else { return .failure("HTTP 404") }
        let tag = FilterListConverter.hash(String(decoding: file, as: UTF8.self))
        return etag == tag ? .notModified : .success(file, etag: tag, lastModified: nil)
    }
}

@MainActor private final class Phone {
    let folder = FileManager.default.temporaryDirectory.appending(path: "aere-\(UUID().uuidString)", directoryHint: .isDirectory)
    let suite = "aere-blocking-\(UUID().uuidString)"
    let defaults: UserDefaults
    let server = Server()
    let me = UUID()
    var kept: URL { folder.appending(path: "Blocking") }

    init() { defaults = UserDefaults(suiteName: suite)! }
    deinit {
        try? FileManager.default.removeItem(at: folder)
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    func start(again: Duration = .seconds(61)) -> PhoneBlocking {
        let server = server
        return PhoneBlocking(folder: kept, store: PhoneStore(folder: folder), defaults: defaults, fetch: { url, etag in await server.answer(url, etag) },
                             pauses: ([.milliseconds(2), .milliseconds(4)], again))
    }

    func page(_ blocking: PhoneBlocking) -> (PhonePageBlocking, WKUserContentController) {
        let controller = WKUserContentController(), me = me
        controller.addUserScript(WKUserScript(source: "own", injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        return (PhonePageBlocking(blocking, controller: controller) { me }, controller)
    }

    func asked() throws -> PhoneBlocking.Asked { try JSONDecoder().decode(PhoneBlocking.Asked.self, from: Data(contentsOf: kept.appending(path: "asked.json"))) }
    /// Another day.
    func age(_ change: (inout PhoneBlocking.Asked) -> Void) throws {
        var asked = try asked()
        change(&asked)
        try JSONEncoder().encode(asked).write(to: kept.appending(path: "asked.json"))
    }
}

@MainActor private func eventually(_ isTrue: () async -> Bool) async -> Bool {
    for _ in 0..<500 {
        if await isTrue() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}

/// As phone/FilterRules makes them. `ads`: the hosts that are blocked.
@MainActor private func plan(_ ads: String..., scriptlet: String = "set-constant") -> FilterListConverter.ShardPlan {
    var output = FilterListConverter.Output()
    output.blocking = ads.map { #"{"trigger":{"url-filter":"^[^:]+://+([^:/]+\\.)?\#($0.replacing(".", with: #"\\."#))[/:]"},"action":{"type":"block"}}"# }
    output.cosmetic = [#"{"trigger":{"url-filter":".*","if-domain":["*a-site.example"]},"action":{"type":"css-display-none","selector":".banner"}}"#]
    output.scriptlets = [ScriptletRule(name: scriptlet, args: ["adsLoaded", "true"], isException: false, permittedDomains: ["b-site.example"], restrictedDomains: [], pathRegex: nil)]
    output.removeParamRules = [RemoveParamRule(isException: false, isImportant: false, isBadfilter: false, appliesToDocument: true, matchCase: false, urlPattern: "||free.example^",
                                               urlRegexPattern: #"^[^:]+://+([^:/]+\.)?free\.example[/:]"#, matcher: .exact("gclid", negated: false), permittedDomains: [], restrictedDomains: [])]
    output.converted = ads.count + 3
    return FilterListConverter.plan(output, genericHiding: false)
}

/// One after the other: each has WebKit make its rules, and all at once a test took up to forty times as long (measured on a busy Mac).
@MainActor @Suite(.serialized) struct BlockingTests {
    @Test func blocksAndFindsTheRulesAgainAtTheNextStart() async throws {
        let phone = Phone(), rules = plan("ads.example")
        try await phone.server.put(rules)
        var blocking = phone.start()
        await blocking.ready()
        // Nothing is loaded before the app is open.
        #expect(await phone.server.take().isEmpty)
        #expect(blocking.starter != nil)
        blocking.wake()
        #expect(await eventually { blocking.rules != nil })
        #expect(await phone.server.take() == ["index.json"] + rules.hashes.map { $0 + ".txt" })
        #expect(blocking.rules?.plan.hashes == rules.hashes)
        #expect(!blocking.isMissing)
        #expect(await eventually { (try? phone.asked())?.answered != nil })

        blocking = phone.start()
        blocking.wake()
        await blocking.ready()
        #expect(blocking.rules?.shards.count == rules.hashes.count)
        // They are new enough.
        try await Task.sleep(for: .milliseconds(200))
        #expect(await phone.server.take().isEmpty)
    }

    @Test func onlyWhatChangedIsLoaded() async throws {
        let phone = Phone(), old = plan("ads.example"), new = plan("ads.example", "more.example")
        try await phone.server.put(old)
        var blocking = phone.start()
        blocking.wake()
        #expect(await eventually { (try? phone.asked())?.answered != nil })
        _ = await phone.server.take()

        // Three days later there is nothing new.
        try phone.age { ($0.answered, $0.parts) = (Date(timeIntervalSinceNow: -73 * 3600), Date(timeIntervalSinceNow: -73 * 3600)) }
        blocking = phone.start()
        blocking.wake()
        #expect(await eventually { await phone.server.take() == ["index.json"] })
        #expect(blocking.rules?.plan.hashes == old.hashes)

        // And then there is.
        try await phone.server.put(new)
        #expect(await eventually { (try? phone.age { ($0.answered, $0.parts) = (Date(timeIntervalSinceNow: -73 * 3600), Date(timeIntervalSinceNow: -73 * 3600)) }) != nil })
        blocking = phone.start()
        blocking.wake()
        #expect(await eventually { blocking.rules?.plan.hashes == new.hashes })
        let changed = new.hashes.filter { !old.hashes.contains($0) }
        #expect(changed.count == 1 && new.hashes.count == 2)
        #expect(await phone.server.take() == ["index.json"] + changed.map { $0 + ".txt" })
    }

    @Test func scriptsAreNewEveryDayAndThePartsLater() async throws {
        let phone = Phone(), old = plan("ads.example"), new = plan("ads.example", "more.example", scriptlet: "json-prune")
        try await phone.server.put(old)
        var blocking = phone.start()
        blocking.wake()
        #expect(await eventually { (try? phone.asked())?.answered != nil })
        try await phone.server.put(new)

        for day in 1...2 {
            _ = await phone.server.take()
            try phone.age { ($0.answered, $0.parts) = (Date(timeIntervalSinceNow: -25 * 3600), Date(timeIntervalSinceNow: Double(day) * -25 * 3600)) }
            blocking = phone.start()
            blocking.wake()
            #expect(await eventually { blocking.rules?.plan.scriptlets.first?.name == "json-prune" && (try? phone.asked())?.etag == nil })
            #expect(await eventually { (try? phone.asked())?.failed == nil })
            #expect(blocking.rules?.plan.hashes == old.hashes)
            #expect(await phone.server.take() == ["index.json"])
        }
        try phone.age { ($0.answered, $0.parts) = (Date(timeIntervalSinceNow: -25 * 3600), Date(timeIntervalSinceNow: -73 * 3600)) }
        blocking = phone.start()
        blocking.wake()
        #expect(await eventually { blocking.rules?.plan.hashes == new.hashes })
        #expect(await eventually { (try? phone.asked())?.etag != nil })
    }

    @Test func whatIsWrongLeavesTheOldRules() async throws {
        let phone = Phone(), old = plan("ads.example"), new = plan("more.example")
        try await phone.server.put(old)
        var blocking = phone.start()
        blocking.wake()
        #expect(await eventually { (try? phone.asked())?.answered != nil })

        func again(_ name: String, _ text: String?) async throws {
            try await phone.server.put(new)
            await phone.server.put(name, text)
            _ = await phone.server.take()
            try phone.age { $0 = .init(etag: $0.etag, answered: Date(timeIntervalSinceNow: -73 * 3600)) }
            blocking = phone.start()
            blocking.wake()
            #expect(await eventually { await phone.server.take().contains(name) })
            try await Task.sleep(for: .milliseconds(100))
            #expect(blocking.rules?.plan.hashes == old.hashes)
            #expect(!blocking.isMissing)
        }
        // The Wi-Fi's page, a part that is gone, and one that isn't what it says.
        try await again("index.json", "<html>Log in</html>")
        try await again(new.hashes[0] + ".txt", nil)
        try await again(new.hashes[0] + ".txt", "{}")

        #expect(try phone.asked().failures == 1)
        // Not asked again at once, but when there is a connection again.
        try await phone.server.put(new)
        await phone.server.isOffline(true)
        try phone.age { $0 = .init(etag: $0.etag) }
        blocking = phone.start()
        blocking.wake()
        #expect(await eventually { (try? phone.asked())?.wasOffline == true })
        await phone.server.isOffline(false)
        _ = await phone.server.take()
        blocking.wake()
        try await Task.sleep(for: .milliseconds(200))
        #expect(await phone.server.take().isEmpty)
        blocking.askAgain()
        #expect(await eventually { blocking.rules?.plan.hashes == new.hashes })
    }

    @Test func itSaysWhenThereAreNoRules() async throws {
        let phone = Phone(), blocking = phone.start()
        await phone.server.isOffline(true)
        blocking.wake()
        #expect(await eventually { blocking.isMissing })
        await phone.server.isOffline(false)
        blocking.isOn = false
        #expect(await eventually { !blocking.isMissing })
        blocking.isOn = true
        try await phone.server.put(plan("ads.example"))
        blocking.askAgain()
        #expect(await eventually { blocking.rules != nil })
        #expect(await eventually { !blocking.isMissing })
    }

    @Test func rulesThatWereMissingComeWithTheNextStart() async throws {
        let phone = Phone(), new = plan("ads.example")
        for failures in 1...3 {
            let blocking = phone.start()
            blocking.wake()
            #expect(await eventually { blocking.isMissing })
            #expect(try phone.asked().failures == failures)
            try phone.age { $0.failed = Date(timeIntervalSinceNow: -61) }
        }
        // The index is there, but not its parts: that waits longer each time, also when the index is gone again in between.
        try await phone.server.put(new)
        await phone.server.put(new.hashes[0] + ".txt", nil)
        for failures in 1...2 {
            let blocking = phone.start()
            blocking.wake()
            #expect(await eventually { blocking.isMissing })
            #expect(try phone.asked().partsFailures == failures)
            try phone.age { ($0.failed, $0.partsFailed) = (Date(timeIntervalSinceNow: -61), Date(timeIntervalSinceNow: -61)) }
        }
        try await phone.server.put(new)
        _ = await phone.server.take()
        var blocking = phone.start()
        blocking.wake()
        #expect(await eventually { blocking.isMissing })
        #expect(await phone.server.take().isEmpty)
        try phone.age { $0.partsFailed = Date(timeIntervalSinceNow: -301) }
        await phone.server.put("index.json", nil)
        blocking = phone.start()
        blocking.wake()
        #expect(await eventually { blocking.isMissing })
        #expect(try phone.asked().partsFailures == 2)
        try phone.age { $0.failed = Date(timeIntervalSinceNow: -61) }
        try await phone.server.put(new)
        blocking = phone.start()
        blocking.wake()
        #expect(await eventually { blocking.rules != nil })
        #expect(await eventually { (try? phone.asked())?.failures == 0 })
        #expect(try phone.asked().partsFailed == nil)
    }

    @Test func nothingIsLoadedInTheBackground() async throws {
        let phone = Phone(), blocking = phone.start()
        try await phone.server.put(plan("ads.example"))
        blocking.wake()
        blocking.sleep()
        try await Task.sleep(for: .milliseconds(200))
        #expect(await phone.server.take().isEmpty)
        #expect(!blocking.isMissing)
        blocking.wake()
        #expect(await eventually { blocking.rules != nil })
    }

    @Test func whatIOSCutOffIsAskedForAgainAtOnce() async throws {
        let phone = Phone(), blocking = phone.start()
        try await phone.server.put(plan("ads.example"))
        await phone.server.isOffline(true)
        await phone.server.isHeld(true)
        blocking.wake()
        #expect(await eventually { await phone.server.take() == ["index.json"] })
        #expect(try phone.asked().failures == 1)
        blocking.sleep()
        // (iOS may end the app here.)
        #expect(try phone.asked().failures == 0)
        blocking.wake()
        await phone.server.isOffline(false)
        await phone.server.isHeld(false)
        #expect(await eventually { blocking.rules != nil })
        #expect(await phone.server.take().first == "index.json")
    }

    @Test func aBusyServerIsAskedAgain() async throws {
        let phone = Phone(), new = plan("ads.example"), parts = new.hashes.map { $0 + ".txt" }
        #expect(parts.count > 1)
        try await phone.server.put(new)
        await phone.server.isBusy("index.json", times: 2)
        await phone.server.isBusy(parts[0], times: 1)
        try FileManager.default.createDirectory(at: phone.kept, withIntermediateDirectories: true)
        try JSONEncoder().encode(PhoneBlocking.Asked(failed: Date(timeIntervalSinceNow: -61), failures: 4)).write(to: phone.kept.appending(path: "asked.json"))
        // One that stays busy for all tries of the first time.
        await phone.server.isBusy(parts[1], times: 3)
        var blocking = phone.start()
        blocking.wake()
        #expect(await eventually { blocking.isMissing })
        #expect(await phone.server.take() == ["index.json", "index.json", "index.json", parts[0], parts[0], parts[1], parts[1], parts[1]])
        // A part came, so the pause doesn't grow, and that part isn't loaded again.
        #expect(try phone.asked().failures == 1)
        #expect(try phone.asked().partsFailures == nil)
        blocking.sleep()
        try phone.age { $0.failed = Date(timeIntervalSinceNow: -61) }
        blocking = phone.start()
        blocking.wake()
        #expect(await eventually { blocking.rules != nil })
        #expect(await phone.server.take() == ["index.json"] + parts.dropFirst())
    }

    @Test func aPartOutOfReachWaitsForAConnection() async throws {
        let phone = Phone(), new = plan("ads.example")
        try await phone.server.put(new)
        await phone.server.isOutOfReach([new.hashes[0] + ".txt"])
        try FileManager.default.createDirectory(at: phone.kept, withIntermediateDirectories: true)
        let old = Date(timeIntervalSinceNow: -7 * 3600)
        try JSONEncoder().encode(PhoneBlocking.Asked(failed: old, failures: 2, partsFailed: old, partsFailures: 2)).write(to: phone.kept.appending(path: "asked.json"))
        let blocking = phone.start(again: .milliseconds(20))
        blocking.wake()
        #expect(await eventually { blocking.isMissing })
        #expect(try phone.asked().partsFailures == 3)
        #expect(try phone.asked().wasOffline)
        _ = await phone.server.take()
        try await Task.sleep(for: .milliseconds(100))
        #expect(await phone.server.take().isEmpty)
        // Asked at once, and what was counted before still is.
        blocking.askAgain()
        #expect(await eventually { await phone.server.take().contains("index.json") })
        #expect(await eventually { (try? phone.asked())?.wasOffline == true })
        #expect(try phone.asked().partsFailures == 3)
        await phone.server.isOutOfReach([])
        blocking.askAgain()
        #expect(await eventually { blocking.rules != nil })
    }

    @Test func withoutRulesItAsksAgainWhileTheAppIsOpen() async throws {
        let phone = Phone()
        try FileManager.default.createDirectory(at: phone.kept, withIntermediateDirectories: true)
        try JSONEncoder().encode(PhoneBlocking.Asked(failed: Date(), failures: 4)).write(to: phone.kept.appending(path: "asked.json"))
        try await phone.server.put(plan("ads.example"))
        let blocking = phone.start(again: .milliseconds(100))
        blocking.wake()
        #expect(await eventually { blocking.isMissing })
        #expect(await phone.server.take().isEmpty)
        // A minute later. (Only the clock changes: nobody opens the app or tells it to look.)
        try phone.age { $0.failed = Date(timeIntervalSinceNow: -61) }
        blocking.readAgain()
        #expect(await eventually { blocking.rules != nil })
        #expect(await eventually { !blocking.isMissing })
    }

    @Test func thePartsAreWrittenDownBeforeTheyAreLoaded() async throws {
        let phone = Phone(), blocking = phone.start(), new = plan("ads.example")
        try await phone.server.put(new)
        await phone.server.isHeld(true, but: "index.json")
        blocking.wake()
        #expect(await eventually { await phone.server.take().contains(new.hashes[0] + ".txt") })
        // (iOS may end the app here, for its memory.)
        #expect(try phone.asked().partsFailures == 1)
        blocking.sleep()
        #expect(try phone.asked().partsFailures == nil)
        blocking.wake()
        #expect(try phone.asked().partsFailures == 1)
        await phone.server.isHeld(false)
        #expect(await eventually { blocking.rules != nil })
        #expect(await eventually { (try? phone.asked())?.answered != nil })
        #expect(try phone.asked().partsFailures == nil)
    }

    @Test func aScriptletTheAppDoesntKnowIsLeftOut() async throws {
        let phone = Phone(), blocking = phone.start()
        try await phone.server.put(plan("ads.example", scriptlet: "made-next-year"))
        blocking.wake()
        #expect(await eventually { blocking.rules != nil })
        #expect(blocking.rules?.plan.scriptlets.isEmpty == true)
    }

    @Test func aPageGetsWhatItsSiteNeeds() async throws {
        let phone = Phone(), blocking = phone.start()
        try await phone.server.put(plan("ads.example"))
        let (page, controller) = phone.page(blocking)
        blocking.wake()
        #expect(await eventually { blocking.rules != nil })
        let all = blocking.rules!.shards.count + 1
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

    @Test func addressesLoseWhatFollowsThePerson() async throws {
        let phone = Phone(), blocking = phone.start()
        try await phone.server.put(plan("ads.example"))
        blocking.wake()
        #expect(await eventually { blocking.rules != nil })
        let (page, _) = phone.page(blocking), dirty = url("https://free.example/a?gclid=1&b=2")
        #expect(page.cleaned(dirty) == url("https://free.example/a?b=2"))
        #expect(page.cleaned(url("https://free.example/a?b=2")) == nil)
        #expect(page.cleaned(url("https://other.example/a?gclid=1")) == nil)
        // The site puts it back each time, and never the same.
        #expect(page.cleaned(url("https://free.example/a?gclid=2")) != nil)
        #expect(page.cleaned(url("https://free.example/a?gclid=3")) != nil)
        #expect(page.cleaned(url("https://free.example/a?gclid=4")) == nil)
        #expect(page.cleaned(url("https://free.example/b?gclid=4")) != nil)
        blocking.setBlocksAds(false, on: dirty, profile: phone.me)
        #expect(phone.page(blocking).0.cleaned(dirty) == nil)
    }

    @Test func bannersAreRejectedWhereThePersonWants() async {
        let phone = Phone(), blocking = phone.start(), site = url("https://www.news.example/a")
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

    @Test func rulesAreAskedForWhenTheyAreOld() {
        let now = Date()
        func isDue(_ days: Double?, _ failed: Double? = nil, failures: Int = 1, hasRules: Bool = true, parts: Int? = nil) -> Bool {
            let failed = failed.map { now.addingTimeInterval(-60 * $0) }
            return PhoneBlocking.isDue(.init(answered: days.map { now.addingTimeInterval(-86400 * $0) }, failed: failed, failures: failures,
                                             partsFailed: parts == nil ? nil : failed, partsFailures: parts), hasRules: hasRules, now: now)
        }
        #expect(isDue(nil))
        #expect(!isDue(0.9))
        #expect(isDue(1))
        #expect(isDue(0.1, hasRules: false))
        #expect(PhoneBlocking.wantsParts(.init()))
        #expect(!PhoneBlocking.wantsParts(.init(parts: now.addingTimeInterval(-2.9 * 86400)), now: now))
        #expect(PhoneBlocking.wantsParts(.init(parts: now.addingTimeInterval(-3 * 86400)), now: now))
        // Longer each time, with rules or without.
        #expect(!isDue(4, 0.5))
        #expect(isDue(4, 1))
        #expect(!isDue(4, 4, failures: 2))
        #expect(isDue(4, 5, failures: 2))
        #expect(!isDue(nil, 4, failures: 2, hasRules: false, parts: 2))
        #expect(isDue(nil, 5, failures: 2, hasRules: false, parts: 2))
        #expect(!isDue(nil, 300, failures: 99, hasRules: false, parts: 99))
        #expect(isDue(nil, 361, failures: 99, hasRules: false, parts: 99))
        // No rules, and the last try didn't even find the index.
        #expect(!isDue(nil, 0.5, failures: 99, hasRules: false))
        #expect(isDue(nil, 1, failures: 99, hasRules: false))
        // The phone's clock was wrong.
        #expect(isDue(-2))
    }

    @Test func anAppThatWasEndedInTheMiddleWaitsToo() async throws {
        let phone = Phone()
        try await phone.server.put(plan("ads.example"))
        try FileManager.default.createDirectory(at: phone.kept, withIntermediateDirectories: true)
        try JSONEncoder().encode(PhoneBlocking.Asked(failed: Date(timeIntervalSinceNow: -300), failures: 3, partsFailed: Date(timeIntervalSinceNow: -300), partsFailures: 3)).write(to: phone.kept.appending(path: "asked.json"))
        let blocking = phone.start()
        blocking.wake()
        blocking.askAgain()
        #expect(await eventually { blocking.isMissing })
        #expect(await phone.server.take().isEmpty)
    }

    @Test func sitesAreFoundByTheirNames() {
        func isOn(_ host: String, _ domain: String) -> Bool { ScriptletCatalog.matchesDomain(host: host, permitted: [domain], restricted: []) }
        #expect(isOn("example.com", "example.com"))
        #expect(isOn("www.example.com", "example.com"))
        #expect(!isOn("notexample.com", "example.com"))
        #expect(!isOn("example.com", "www.example.com"))
        #expect(isOn("www.google.co.uk", "google.*"))
        #expect(isOn("google.com", "google.*"))
        #expect(!isOn("google.example.com", "google.*"))
        #expect(!isOn("example.com", ".*"))
        #expect(isOn("ads.example.com", #"/^ads\./"#))
    }

    @Test func theMacsScriptOnlyRejects() {
        #expect(CookieBannerScript.source.contains("aereCookies"))
        #expect(!CookieBannerScript.platforms.isEmpty)
        #expect(CookieBannerScript.platforms.allSatisfy { CookieBannerScript.source.contains($0) })
    }
}
#endif

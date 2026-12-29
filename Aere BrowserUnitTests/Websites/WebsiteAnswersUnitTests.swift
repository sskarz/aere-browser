@testable import Aere_Browser
import XCTest

/// Settings ▸ Websites & Extensions ▸ All websites: one list out of the five places that remember something about a site, and removing, Undo and Forget
/// This Site on each of them. The real `Workspace`, database and answer stores.
final class WebsiteAnswersUnitTests: WindowTabsTestCase {
    private var privacy: PrivacySiteSettings!
    private var profile: TabProfile { workspace.profile(home.profileID)!.tabProfile }
    private var answers: WebsiteAnswers { WebsiteAnswers(workspace: workspace, profile: profile) }
    private let page = "https://docs.example.com", other = "https://other.org"

    override func setUp() async throws {
        try await super.setUp()
        privacy = PrivacySiteSettings(store: store)
        await privacy.whenLoaded()
        await PopupSiteSettings.current.whenLoaded()
    }

    override func tearDownWithError() throws {
        PopupSiteSettings.current.forgetProfile(home.profileID)
        privacy = nil
        UnitTestDefaults.remove([AereSettings.devModeSitesKey])
        try super.tearDownWithError()
    }

    /// One answer of every kind for `origin`, not the one a site has anyway.
    private func answerEverything(_ origin: String) {
        for kind in WebsiteAnswer.Kind.allCases { answers.set(kind.choices.compactMap(\.value).first, for: kind, origin: origin) }
    }

    private func kinds(_ origin: String) -> Set<String> { Set(answers.all.filter { $0.origin == origin }.map(\.kind.rawValue)) }
    private let everyKind = Set(WebsiteAnswer.Kind.allCases.map(\.rawValue))

    func testEveryKindIsListedRemovedAndPutBack() throws {
        answerEverything(page)
        XCTAssertEqual(kinds(page), everyKind)
        for kind in WebsiteAnswer.Kind.allCases {
            let answer = try XCTUnwrap(answers.answer(kind, origin: page), kind.rawValue)
            let removed = answers.remove(answer)
            XCTAssertEqual(kinds(page), everyKind.subtracting([kind.rawValue]), "only \(kind) goes")
            XCTAssertNil(answers.putBack(removed))
            XCTAssertEqual(answers.answer(kind, origin: page), answer, "\(kind): the same answer, with its date")
            XCTAssertEqual(answers.putBack(removed), .answeredSince, "\(kind): an answer given since stays")
        }
    }

    /// They name sites a deleted profile visited. Another profile's stay.
    func testADeletedProfilesDeveloperAnswersGoWithIt() {
        let settings = AereSettings.shared, gone = UUID(), kept = UUID()
        settings.setDevModeAnswer(true, profileID: gone, origin: page)
        settings.setDevModeAnswer(true, profileID: kept, origin: page)
        PrivacyHousekeeping.profileRemoved(gone)
        XCTAssertEqual(settings.devModeAnswers(profileID: gone), [:])
        XCTAssertEqual(settings.devModeAnswers(profileID: kept), [page: true])
        PrivacyHousekeeping.profileRemoved(kept)
        XCTAssertNil(settings.defaults.data(forKey: AereSettings.devModeSitesKey))
    }

    // MARK: Clearing beats Undo

    func testUndoBringsNothingBackForASiteForgottenSince() async throws {
        answerEverything(page)
        answerEverything(other)
        let removed = try WebsiteAnswer.Kind.allCases.map { kind in
            (kind, answers.remove(try XCTUnwrap(answers.answer(kind, origin: page))), answers.remove(try XCTUnwrap(answers.answer(kind, origin: other))))
        }
        await workspace.forgetSite(host: "example.com", profileID: profile.id)
        for (kind, ofPage, ofOther) in removed {
            XCTAssertEqual(answers.putBack(ofPage), .clearedSince, "\(kind)")
            XCTAssertNil(answers.putBack(ofOther), "\(kind): another site's Undo still works")
        }
        XCTAssertEqual(kinds(page), [])
        XCTAssertEqual(kinds(other), everyKind)
        // An answer given and removed after the forgetting is a new one.
        answers.set("on", for: .camera, origin: page)
        XCTAssertNil(answers.putBack(answers.remove(try XCTUnwrap(answers.answer(.camera, origin: page)))))
    }

    func testClearBrowsingDataBeatsTheUndoOfANotificationsAnswer() async throws {
        func take(_ kind: WebsiteAnswer.Kind) throws -> WebsiteAnswers.Removed {
            answers.set("on", for: kind, origin: page)
            return answers.remove(try XCTUnwrap(answers.answer(kind, origin: page)))
        }
        let notifications = try take(.notifications), camera = try take(.camera)
        await workspace.clearBrowsingData(profileID: profile.id, since: Date().addingTimeInterval(60), history: false, siteData: true, cache: false)
        XCTAssertNil(answers.putBack(notifications), "Given before the time that was cleared")
        let again = answers.remove(try XCTUnwrap(answers.answer(.notifications, origin: page)))
        await workspace.clearBrowsingData(profileID: profile.id, since: Date().addingTimeInterval(-3600), history: false, siteData: true, cache: false)
        XCTAssertEqual(answers.putBack(again), .clearedSince)
        XCTAssertNil(answers.putBack(camera), "It clears no camera answers, so that Undo works")
    }

    // MARK: Taking the camera, the microphone and the location back

    func testARemovedOrBlockedCameraStopsInOpenPages() async throws {
        for kind in [WebsiteAnswer.Kind.camera, .microphone] {
            answers.set("on", for: kind, origin: page)
            XCTAssertEqual(engine.withdrawn, [], "Allowing stops nothing")
            _ = answers.remove(try XCTUnwrap(answers.answer(kind, origin: page)))
            answers.set("off", for: kind, origin: page)
            XCTAssertEqual(engine.withdrawn, Array(repeating: "\(kind.rawValue) \(page)", count: 2), "Removed, then blocked")
            answers.set("on", for: kind, origin: page)
            await workspace.forgetSite(host: "docs.example.com", profileID: profile.id)
            XCTAssertEqual(engine.withdrawn.count, 3, "Forgotten")
            engine.clearWithdrawn()
        }
    }

    func testAnOpenPageThatHasTheLocationIsSaid() throws {
        answers.set("on", for: .location, origin: page)
        let allowed = try XCTUnwrap(answers.answer(.location, origin: page))
        XCTAssertFalse(answers.lastsUntilReload(allowed))
        engine.usesLocation = [page]
        XCTAssertTrue(answers.lastsUntilReload(allowed))
        answers.set("off", for: .location, origin: page)
        XCTAssertFalse(answers.lastsUntilReload(try XCTUnwrap(answers.answer(.location, origin: page))))
    }

    // MARK: What a site is

    func testASiteOnASharedDomainIsItsOwn() async throws {
        let alice = "https://alice.github.io", bob = "https://bob.github.io"
        for origin in [alice, bob, "https://github.io"] { answerEverything(origin) }
        engine.dataSites[profile.id] = ["alice.github.io", "bob.github.io", "github.io"]
        XCTAssertEqual(Set(answers.all.map(\.site)), ["alice.github.io", "bob.github.io", "github.io"])
        await workspace.forgetSite(host: "github.io", profileID: profile.id)
        XCTAssertEqual(Set(answers.all.map(\.site)), ["alice.github.io", "bob.github.io"], "github.io itself is a site too")
        await workspace.forgetSite(host: "alice.github.io", profileID: profile.id)
        XCTAssertEqual(kinds(alice), [])
        XCTAssertEqual(kinds(bob), everyKind)
        XCTAssertEqual(engine.dataSites[profile.id], ["bob.github.io"])
    }

    func testWhichHostsASiteHas() {
        for (host, site, expected) in [
            ("example.com", "example.com", true), ("docs.example.com", "example.com", true), ("Docs.Example.com.", "example.com", true),
            ("example.com", "example.com.", true), ("notexample.com", "example.com", false), ("example.com", "docs.example.com", false),
            ("alice.github.io", "github.io", false), ("www.alice.github.io", "alice.github.io", true), ("bbc.co.uk", "co.uk", false),
            ("bücher.example", "xn--bcher-kva.example", true), ("www.xn--bcher-kva.example", "bücher.example", true),
            ("b%C3%BCcher.example", "bücher.example", true), ("bücher.example", "bucher.example", false),
            ("[::1]", "::1", true), ("127.0.0.1", "0.0.1", false), ("", "", false), ("example.com", "", false),
        ] { XCTAssertEqual(SiteIdentity.host(host, isWithin: site), expected, "\(host) in \(site)") }
    }

    func testAnAnswerRemovedWhileTheStoredOnesAreReadStaysRemoved() async throws {
        answers.set("on", for: .forceDark, origin: page)
        let reading = Task { await privacy.reload() }
        await Task.yield()
        answers.set(nil, for: .forceDark, origin: page)
        await reading.value
        XCTAssertNil(answers.answer(.forceDark, origin: page))
    }

    func testAnAddressWithATrailingDotIsForgottenToo() async {
        answerEverything("https://example.com.")
        await workspace.forgetSite(host: "example.com.", profileID: profile.id)
        XCTAssertEqual(answers.all.map(\.origin), [])
    }

    func testTheyAreStillThereAfterARelaunch() async throws {
        answerEverything(page)
        store.close()
        try await launch()
        privacy = PrivacySiteSettings(store: store)
        await privacy.whenLoaded()
        XCTAssertEqual(kinds(page), everyKind)
    }

    func testEveryChoiceCanBeReadBack() {
        for kind in WebsiteAnswer.Kind.allCases {
            XCTAssertEqual(Set(kind.choices.map(\.title)).count, kind.choices.count, "\(kind)")
            for choice in kind.choices {
                answers.set(choice.value, for: kind, origin: page)
                let answer = answers.answer(kind, origin: page)
                XCTAssertEqual(answer?.value, choice.value, "\(kind) \(choice.title)")
                if choice.value != nil { XCTAssertEqual(answer?.title, choice.title) }
            }
        }
    }

    func testForgetThisSiteTakesEveryAnswerOfItAndNoOther() async throws {
        for origin in [page, "http://example.com:8080", "https://notexample.com", other] { answerEverything(origin) }
        engine.dataSites[profile.id] = ["example.com", "other.org"]
        let passwords = PasswordManager(backend: InMemoryPasswordStore(), store: nil, exceptions: [], isTesting: true,
                                        pasteboardName: "aere.unit.\(UUID().uuidString)")
        workspace.passwords = passwords
        defer { passwords.shutDown(); CertificateExceptions.forget(site: "other.org", profileID: profile.id) }
        for origin in [page, other] {
            passwords.addException(profileID: profile.id, origin: origin)
            store.saveAgentGrant(AgentStoredGrant(profileID: profile.id, origin: origin, level: .act, createdAt: Date()))
            CertificateExceptions.allow(profileID: profile.id, host: URL(string: origin)!.host()!, port: 8443, leafSHA256: "fixture")
        }
        await workspace.forgetSite(host: "docs.example.com", profileID: profile.id)
        XCTAssertEqual(Set(answers.all.map(\.site)), ["notexample.com", "other.org"])
        XCTAssertEqual(kinds(other), everyKind)
        XCTAssertEqual(engine.dataSites[profile.id], ["other.org"])
        XCTAssertEqual(passwords.exceptions(profileID: profile.id).map(\.origin), [other])
        let grants = await store.agentGrants(profileID: profile.id)
        XCTAssertEqual(grants.map(\.origin), [other], "What agents may do there goes too")
        XCTAssertFalse(CertificateExceptions.hasException(profileID: profile.id, host: "docs.example.com", port: 8443))
        XCTAssertTrue(CertificateExceptions.hasException(profileID: profile.id, host: "other.org", port: 8443))
        await privacy.reload()
        XCTAssertEqual(Set(answers.all.map(\.site)), ["notexample.com", "other.org"], "gone from the store too")
    }

    /// A running task isn't stopped: its next call on the site finds no grant, so the card asks again. Agents that don't use
    /// signed-in sessions hold theirs in the hidden Agent profile, whichever profile the person is in.
    func testForgetThisSiteAlsoTakesWhatAgentsMayDoThere() async throws {
        final class Session: AgentSessionContext {
            let id = AgentSessionID(rawValue: UUID().uuidString), taskID = UUID(), usesSignedInSessions = false
            let agent = AgentIdentity(displayName: "Unit", clientID: "unit", kind: .mcp)
            let profileID: UUID
            init(_ profileID: UUID) { self.profileID = profileID }
        }
        // A safety of its own, so nothing of the app's is left changed.
        let appSafety = AgentSafety.swapForTests(), sessionsBefore = AgentSessionDirectory.all
        defer {
            AgentSafety.putBackForTests(appSafety)
            AgentSessionDirectory.all = sessionsBefore
        }
        let safety = try XCTUnwrap(AgentSafety.shared), grants = safety.grants
        let agent = try AgentProfile.ensure(in: workspace).profile.id, work = try workspace.createProfileWithSpace(name: "Work").profile.id
        let profiles = ["here": profile.id, "agent": agent, "work": work]
        let port = "https://example.com:8443", history = AgentOrigin.historyKey(profileID: profile.id)
        let myPage = AgentOrigin.pageKey(page, profileID: profile.id), workPage = AgentOrigin.pageKey(page, profileID: work)
        let origins = [page, port, other, myPage, workPage, history]
        let left = ["here": [other, workPage, history], "agent": [other, history], "work": [page, port, other, workPage, history]]

        // Allowed for a session, a task or once, and a page that was just opened.
        let running = profiles.mapValues(Session.init)
        AgentSessionDirectory.all = { Array(running.values) }
        for session in running.values {
            for origin in origins {
                for scope in [AgentGrantScope.session, .task, .once] { grants.add(origin: origin, level: .act, scope: scope, session: session) }
                safety.setLease(origin, session: session.id)
            }
        }
        // "Always": in the database, and in the copy that is asked. (A session without anything else held sees only that one.)
        await grants.ensureFolderLoaded()
        let later = profiles.mapValues(Session.init)
        for id in profiles.values {
            for origin in origins {
                let grant = AgentStoredGrant(profileID: id, origin: origin, level: .read, createdAt: Date())
                store.saveAgentGrant(grant)
                grants.setFolderGrant(grant)
            }
        }
        func held(_ session: Session) -> [String] { origins.filter { grants.heldLevel(origin: $0, session: session) != nil } }
        for name in profiles.keys { XCTAssertEqual(held(later[name]!), origins, name) }

        await workspace.forgetSite(host: "docs.example.com", profileID: profile.id)
        let stored = await store.agentGrants()
        for (name, expected) in left {
            XCTAssertEqual(held(running[name]!), expected, "\(name): a running session")
            XCTAssertEqual(held(later[name]!), expected, "\(name): always")
            XCTAssertEqual(origins.filter { safety.hasLease($0, session: running[name]!.id) }, expected, "\(name): a page just opened")
            XCTAssertEqual(Set(stored.filter { $0.profileID == profiles[name] }.map(\.origin)), Set(expected), "\(name): in the database")
        }
    }

    /// Messages write an international name as the address pill does, however it was stored.
    func testMessagesNameAnInternationalSiteReadably() async throws {
        for origin in ["https://bücher.de", "https://b%C3%BCcher.de", "https://xn--bcher-kva.de"] {
            let answer = WebsiteAnswer(kind: .camera, origin: origin, value: "on")
            XCTAssertEqual(answer.shownHost, "xn--bcher-kva.de", origin)
            XCTAssertEqual(answer.site, "xn--bcher-kva.de", origin)
        }
        XCTAssertEqual(WebsiteAnswer(kind: .camera, origin: "http://127.0.0.1:8080", value: "on").shownHost, "127.0.0.1:8080")
        for host in ["example.com", "evil.org%2f.example.com", "a%40example.com", "50%.example.com"] { XCTAssertEqual(URLDisplay.asciiHost(host), host) }
        // As the window says it: after the removal, and when Undo is refused.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: .titled, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        answers.set("on", for: .camera, origin: "https://bücher.de")
        answers.removeWithUndo(try XCTUnwrap(answers.all.first), in: window) {}
        let toast = try XCTUnwrap(ItemUndoToast.toasts(in: window).first)
        XCTAssertTrue(toast.message.hasSuffix("for xn--bcher-kva.de"), toast.message)
        await workspace.forgetSite(host: "bücher.de", profileID: profile.id)
        toast.onUndo?()
        let refusal = try XCTUnwrap(ItemUndoToast.toasts(in: window).first)
        XCTAssertTrue(refusal.message.hasPrefix("xn--bcher-kva.de was forgotten since"), refusal.message)
    }

    func testTheListGroupsBySiteAndPutsAnswersFirst() {
        let list = WebsiteEntry.list(answers: [
            .init(kind: .zoom, origin: "https://docs.example.com", value: "1.25"), .init(kind: .camera, origin: "https://example.com", value: "on"),
            .init(kind: .popups, origin: "https://b.org", value: "off"),
        ], dataSites: ["example.com", "aaa.net", "www.aaa.net"])
        XCTAssertEqual(list.map(\.site), ["b.org", "example.com", "aaa.net"])
        XCTAssertEqual(list.map(\.summary), ["Pop-up Windows: Block", "Camera: Allow · Zoom: 125 % · Cookies and data", "Cookies and data"])
        for (query, sites) in [("", 3), ("example", 1), ("docs", 1), ("camera", 1), ("cookies", 2), ("camera allow example", 1), ("camera b.org", 0)] {
            XCTAssertEqual(list.filter { $0.matches(query) }.count, sites, query)
        }
    }
}

@testable import Aere_Browser
import AppKit
import Foundation
import SQLite3
import WebKit
import XCTest

@MainActor
extension NotificationsE2ETests {
    /// Incognito Peek And Little Arc. Merged cases, run in order (each starts its own session):
    ///  - NotificationsSmokeE2ETests.testIncognitoDeniesEverythingAndStoresNothing (caseIncognitoDeniesEverythingAndStoresNothing)
    ///  - AdversarialNotificationsE2ETests.testPeekAndLittleArcNotificationsAndForgedClicksOpenOnlyTheOriginsRoot (casePeekAndLittleArcNotificationsAndForgedClicksOpenOnlyTheOriginsRoot)
    func testIncognitoPeekAndLittleArc() async throws {
        try await scenario("NotificationsSmokeE2ETests.testIncognitoDeniesEverythingAndStoresNothing") { try await caseIncognitoDeniesEverythingAndStoresNothing() }
        try await scenario("AdversarialNotificationsE2ETests.testPeekAndLittleArcNotificationsAndForgedClicksOpenOnlyTheOriginsRoot") { try await casePeekAndLittleArcNotificationsAndForgedClicksOpenOnlyTheOriginsRoot() }
    }

    // MARK: 8. Incognito

    /// Incognito: "denied" from the first script, requests denied without a prompt, nothing shown, nothing stored.
    func caseIncognitoDeniesEverythingAndStoresNothing() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        let sink = try sink
        let workspace = try self.workspace
        let profileID = try browser.currentSpace.profileID
        let incognito = AereAppController.shared.openIncognitoWindow()
        let window = try XCTUnwrap(incognito.window)
        let tab = incognito.openTab(url: fixtureURL("/m12e/page"))
        let loaded = await waitForLoad(of: tab, title: "Notify")
        XCTAssertTrue(loaded)
        let early = try await jsString("window.early", in: tab)
        XCTAssertEqual(early, "denied", "Denied from the first script")
        let hidden = try await jsString("typeof window.webkit", in: tab)
        XCTAssertEqual(hidden, "undefined", "The same shim as everywhere")
        try await ask(tab, in: window, expectPrompt: false)
        let denied = await waitUntilAsync { (try? await self.strings("window.answers", in: tab)) == ["denied"] }
        XCTAssertTrue(denied)
        XCTAssertNil(prompt(in: window))
        _ = try await js("notify('i', 'Private')", in: tab)
        let error = await waitForLog("error:i", in: tab)
        XCTAssertTrue(error)
        XCTAssertTrue(sink.deliveries.isEmpty)
        let privateProfile = try XCTUnwrap(incognito.workspace.profiles.first).id
        incognito.workspace.setPermissionDecision(true, for: .notifications, origin: origin(), profileID: privateProfile)
        XCTAssertNil(incognito.workspace.permissionDecision(.notifications, origin: origin(), profileID: privateProfile),
                     "An incognito workspace remembers nothing")
        let store = try XCTUnwrap(workspace.store)
        store.flush()
        let rows = await store.storedSiteSettings()
        XCTAssertTrue(rows.allSatisfy { $0.permissions[.notifications] == nil }, "Nothing stored")
        XCTAssertNil(workspace.permissionDecision(.notifications, origin: origin(), profileID: profileID))
        incognito.window?.close()
    }

    // MARK: 10. Clicks without a sidebar tab

    /// Peek and Little Arc pages can notify; closing them takes their notifications away, and a click while they are
    /// open opens the origin's root in a new tab. A click carrying anything but a canonical secure origin (a path, a
    /// query, user info, javascript:, data:, an insecure host) opens nothing.
    func casePeekAndLittleArcNotificationsAndForgedClicksOpenOnlyTheOriginsRoot() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerQAPages()
        let manager = try manager
        let sink = try sink
        let browser = try browser
        let workspace = browser.workspace
        let profileID = browser.currentSpace.profileID
        let origin = origin()
        workspace.setPermissionDecision(true, for: .notifications, origin: origin, profileID: profileID)
        let tab = try await openTabAndWait(fixtureURL("/qa12e/page"))

        browser.showPeek(fixtureURL("/qa12e/page"), from: tab.id)
        let session = try XCTUnwrap(browser.peek)
        _ = await waitForLoad(of: session.tab, title: "QA Notify")
        _ = await waitForPermission("granted", in: session.tab)
        _ = try await js("notify('p', 'From Fold')", in: session.tab)
        _ = await waitUntil { sink.current.count == 1 }
        let peeked = try XCTUnwrap(sink.current.first)
        XCTAssertEqual(peeked.tabID, session.tab.id)
        let items = workspace.items.count
        XCTAssertTrue(sink.click(peeked.id))
        let reopened = await waitUntil { (try? self.browser.selectedTab?.state.url?.absoluteString) == origin + "/" }
        XCTAssertTrue(reopened, "A Fold page's click opens the origin in a new tab")
        XCTAssertEqual(workspace.items.count, items + 1)
        _ = try await js("notify('p2', 'From Fold again')", in: session.tab)
        _ = await waitUntil { sink.current.count == 1 }
        browser.dismissOverlay()
        let peekGone = await waitUntil { sink.current.isEmpty }
        XCTAssertTrue(peekGone, "Closing Fold removed its notification")

        let littleArc = try XCTUnwrap(AereAppController.shared.openLittleArc(url: fixtureURL("/qa12e/page")))
        _ = await waitForLoad(of: littleArc.tab, title: "QA Notify")
        _ = await waitForPermission("granted", in: littleArc.tab)
        _ = try await js("notify('l', 'From Paper Plane')", in: littleArc.tab)
        _ = await waitUntil { sink.current.count == 1 }
        XCTAssertEqual(sink.current.first?.tabID, littleArc.tab.id)
        littleArc.window?.close()
        let arcGone = await waitUntil { sink.current.isEmpty }
        XCTAssertTrue(arcGone, "Closing Paper Plane removed its notification")

        // Forged clicks (only an earlier launch's userInfo is trusted this far): loopback only, port 1 is closed.
        let before = workspace.items.count
        for forged in ["https://127.0.0.1:1/path", "https://127.0.0.1:1/?q=1", "https://user@127.0.0.1:1",
                       "https://127.0.0.1:1/#x", "HTTPS://127.0.0.1:1", "javascript:alert(1)", "data:text/html,hi",
                       "http://example.com", "https://127.0.0.1:1 /x"] {
            sink.click(userInfo: ["id": UUID().uuidString, "profile": profileID.uuidString, "tab": UUID().uuidString,
                                  "origin": forged])
            XCTAssertEqual(manager.events.last, "refused click", "\(forged): refused")
        }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(workspace.items.count, before, "No forged click opened a tab")
    }

    /// Answers Persist Stay In Their Profile And Survive Relaunch And Migration. Merged cases, run in order (each starts its own session):
    ///  - NotificationsSmokeE2ETests.testAnswersPersistAcrossRelaunchAndAVersion11StoreMigrates (caseAnswersPersistAcrossRelaunchAndAVersion11StoreMigrates)
    ///  - AdversarialNotificationsE2ETests.testAnswersStayInTheirProfileReachOpenPagesAndSurviveARelaunch (caseAnswersStayInTheirProfileReachOpenPagesAndSurviveARelaunch)
    func testAnswersPersistStayInTheirProfileAndSurviveRelaunchAndMigration() async throws {
        try await scenario("NotificationsSmokeE2ETests.testAnswersPersistAcrossRelaunchAndAVersion11StoreMigrates") { try await caseAnswersPersistAcrossRelaunchAndAVersion11StoreMigrates() }
        try await scenario("AdversarialNotificationsE2ETests.testAnswersStayInTheirProfileReachOpenPagesAndSurviveARelaunch") { try await caseAnswersStayInTheirProfileReachOpenPagesAndSurviveARelaunch() }
    }

    // MARK: 9. Persistence and the v11 → v12 migration

    /// A v11 store (no notifications columns) opens as v12 with its other site settings kept; answers survive a
    /// relaunch and the next page's inline script reads them before native code could have answered.
    func caseAnswersPersistAcrossRelaunchAndAVersion11StoreMigrates() async throws {
        let storage = UUID()
        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        let profileID = try browser.currentSpace.profileID
        try self.workspace.setPermissionDecision(true, for: .camera, origin: origin(), profileID: profileID)
        let file = AereAppController.shared.launchOptions.databaseURL
        try XCTUnwrap(AereAppController.shared.store).flush()
        teardownSession(removeStorage: false)

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, """
            ALTER TABLE site_settings DROP COLUMN notifications_at;
            ALTER TABLE site_settings DROP COLUMN notifications;
            DROP TABLE IF EXISTS addresses;
            ALTER TABLE split_groups DROP COLUMN grid_fractions;
            ALTER TABLE split_groups DROP COLUMN layout;
            PRAGMA user_version = 11;
            """, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)

        let window = startSession(arguments: ["-AppleInterfaceStyle", "Light", "--ui-testing-storage-id=\(storage.uuidString)"])
        registerPages()
        XCTAssertNil(AereAppController.shared.storeIssue)
        XCTAssertGreaterThanOrEqual(AereStore.schemaVersion, 12, "v12 (M12e) and later")
        XCTAssertEqual(try self.workspace.permissionDecision(.camera, origin: origin(), profileID: profileID), true, "v11 data kept")
        let tab = try await openTabAndWait(fixtureURL("/m12e/page"))
        try await ask(tab, in: window)
        try await answer("aere.notificationAllowButton", in: window)
        _ = await waitForPermission("granted", in: tab)
        try self.workspace.setPermissionDecision(false, for: .notifications, origin: origin(secondary: true), profileID: profileID)
        try XCTUnwrap(AereAppController.shared.store).flush()
        teardownSession(removeStorage: false)

        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        var statement: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &statement, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
        XCTAssertEqual(Int(sqlite3_column_int(statement, 0)), AereStore.schemaVersion)
        sqlite3_finalize(statement)
        sqlite3_close(db)

        startSession(arguments: ["-AppleInterfaceStyle", "Light", "--ui-testing-storage-id=\(storage.uuidString)"])
        registerPages()
        let workspace = try self.workspace
        XCTAssertEqual(workspace.permissionDecision(.notifications, origin: origin(), profileID: profileID), true)
        XCTAssertEqual(workspace.permissionDecision(.notifications, origin: origin(secondary: true), profileID: profileID), false)
        XCTAssertEqual(workspace.permissionDecision(.camera, origin: origin(), profileID: profileID), true)
        let again = try await openTabAndWait(fixtureURL("/m12e/page"))
        let early = try await jsString("window.early", in: again)
        XCTAssertEqual(early, "granted", "The shim was baked with the answer before the page ran")
        let other = try await openTabAndWait(fixtureURL("/m12e/page", secondary: true))
        let otherEarly = try await jsString("window.early", in: other)
        XCTAssertEqual(otherEarly, "denied")
        // To the first origin in the same tab (another site): right from the start again.
        other.load(fixtureURL("/m12e/page"))
        let switched = await waitUntilAsync(timeout: 10) {
            (try? await self.jsString("location.origin + ' ' + window.early", in: other)) == self.origin() + " granted"
        }
        XCTAssertTrue(switched, "The next site's page starts with its own answer")
    }

    // MARK: 9. Profiles, Settings, site settings, persistence

    /// An answer belongs to one profile: another profile's page of the same origin asks for itself and isn't told
    /// about the first profile's changes. Block and Reset from the site settings card reach the open page and
    /// survive a relaunch; Forget This Site reaches the open page; the Settings switch off leaves an allowed site
    /// allowed after a relaunch too. Incognito tabs are refused even when forged straight to the manager.
    func caseAnswersStayInTheirProfileReachOpenPagesAndSurviveARelaunch() async throws {
        let storage = UUID()
        var window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        registerQAPages()
        var browser = try browser
        var workspace = browser.workspace
        let profileID = browser.currentSpace.profileID
        let first = origin()
        let second = origin(secondary: true)
        workspace.setPermissionDecision(true, for: .notifications, origin: first, profileID: profileID)
        let tab = try await openTabAndWait(fixtureURL("/qa12e/page"))

        let (work, workSpace) = try makeWorkSpace(in: browser)
        browser.switchToSpace(workSpace.id)
        let workTab = try await openTabAndWait(fixtureURL("/qa12e/page"))
        XCTAssertEqual(workTab.profile.id, work.id)
        let workEarly = try await jsString("window.early", in: workTab)
        XCTAssertEqual(workEarly, "default", "Another profile doesn't see the answer")
        try await press("#ask", in: workTab)
        let asked = await waitUntil { self.prompt(in: window) != nil }
        XCTAssertTrue(asked, "It asks for itself")
        try await Task.sleep(for: .milliseconds(Int(TabNoticeView.answerDelay * 1000) + 100))
        realClick(try button("aere.notificationDenyButton", in: window))
        _ = await waitUntil { workspace.permissionDecision(.notifications, origin: first, profileID: work.id) == false }
        let stillGranted = try await jsString("Notification.permission", in: tab)
        XCTAssertEqual(stillGranted, "granted", "The first profile's page is untouched")
        workspace.setPermissionDecision(nil, for: .notifications, origin: first, profileID: profileID)
        _ = await waitForPermission("default", in: tab)
        try await Task.sleep(for: .milliseconds(200))
        let workStill = try await jsString("Notification.permission", in: workTab)
        XCTAssertEqual(workStill, "denied", "The other profile's page isn't told")

        // Incognito, forged past the shim.
        let incognito = AereAppController.shared.openIncognitoWindow()
        let privateTab = incognito.openTab(url: fixtureURL("/qa12e/page"))
        _ = await waitForLoad(of: privateTab, title: "QA Notify")
        let privateWeb = try XCTUnwrap(privateTab as? WebKitTab)
        try await press("#blank", in: privateTab)
        let request = try await forge(["t": "request"], from: privateWeb, frameOrigin: first)
        XCTAssertEqual(request as? String, "denied")
        let show = try await forge(["t": "show", "title": "Private"], from: privateWeb, frameOrigin: first)
        XCTAssertNil((show as? [String: Any])?["id"])
        XCTAssertTrue(try sink.deliveries.isEmpty)
        XCTAssertNil(driver.findView(identifier: "aere.notificationPrompt", in: try XCTUnwrap(incognito.window)))
        incognito.window?.close()

        // Site settings card: Block reaches the open page, then a relaunch keeps it; Forget This Site reaches it too.
        browser.switchToSpace(try XCTUnwrap(workspace.spaces.first { $0.profileID == profileID }).id)
        browser.selectTab(id: tab.id)
        browser.showSiteSettings()
        _ = await waitUntil { self.driver.findView(identifier: "aere.sitePermissionChange.notifications", in: window) != nil }
        try button("aere.sitePermissionChange.notifications", in: window).performClick(nil)
        let allowed = await waitForPermission("granted", in: tab)
        XCTAssertTrue(allowed)
        try button("aere.sitePermissionChange.notifications", in: window).performClick(nil)
        let blocked = await waitForPermission("denied", in: tab)
        XCTAssertTrue(blocked, "Block reaches the open page")
        browser.dismissOverlay()
        workspace.setPermissionDecision(true, for: .notifications, origin: second, profileID: profileID)
        AereSettings.shared.setAllowsNotificationRequests(false)
        try XCTUnwrap(workspace.store).flush()

        window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        registerQAPages()
        browser = try self.browser
        workspace = browser.workspace
        XCTAssertFalse(AereSettings.shared.allowsNotificationRequests, "The switch stayed off")
        XCTAssertEqual(workspace.permissionDecision(.notifications, origin: first, profileID: profileID), false)
        XCTAssertEqual(workspace.permissionDecision(.notifications, origin: second, profileID: profileID), true)
        XCTAssertEqual(workspace.permissionDecision(.notifications, origin: first, profileID: work.id), false)
        let reopened = try await openTabAndWait(fixtureURL("/qa12e/page"))
        let reopenedEarly = try await jsString("window.early", in: reopened)
        XCTAssertEqual(reopenedEarly, "denied", "Blocked from the first script after a relaunch")
        let allowedSite = try await openTabAndWait(fixtureURL("/qa12e/page", secondary: true))
        let allowedEarly = try await jsString("window.early", in: allowedSite)
        XCTAssertEqual(allowedEarly, "granted", "The switch off keeps sites already allowed")

        // Reset from the card goes back to the switch's answer ("denied" while it is off); Forget This Site clears
        // the other site and its open page reads the switch's answer too.
        browser.selectTab(id: reopened.id)
        browser.showSiteSettings()
        _ = await waitUntil { self.driver.findView(identifier: "aere.sitePermissionRevoke.notifications", in: window) != nil }
        try button("aere.sitePermissionRevoke.notifications", in: window).performClick(nil)
        _ = await waitUntil { workspace.permissionDecision(.notifications, origin: first, profileID: profileID) == nil }
        XCTAssertNil(workspace.permissionDecision(.notifications, origin: first, profileID: profileID))
        browser.dismissOverlay()
        AereSettings.shared.setAllowsNotificationRequests(true)
        let reset = await waitForPermission("default", in: reopened)
        XCTAssertTrue(reset, "Reset and the switch on: it asks again")
        await workspace.forgetSite(host: "localhost", profileID: profileID)
        let forgotten = await waitForPermission("default", in: allowedSite)
        XCTAssertTrue(forgotten, "Forget This Site reaches the open page")
        try XCTUnwrap(workspace.store).flush()
        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        XCTAssertNil(try self.workspace.permissionDecision(.notifications, origin: first, profileID: profileID), "Reset persisted")
        XCTAssertNil(try self.workspace.permissionDecision(.notifications, origin: second, profileID: profileID), "Forget persisted")
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
    }

    // MARK: 10. Clearing data, forgetting the site, deleting the profile

    /// Clear Browsing Data with cookies and site data clears the answers given in its range (history and cache alone
    /// don't); Forget This Site clears only that site's; deleting a profile takes its answers and its notifications.
    /// Guards lessons: #157.
    func testClearBrowsingDataForgetThisSiteAndProfileDeleteClearAnswers() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        let sink = try sink
        let browser = try browser
        let workspace = browser.workspace
        let profileID = browser.currentSpace.profileID
        let first = origin()
        let second = origin(secondary: true)
        workspace.setPermissionDecision(true, for: .notifications, origin: first, profileID: profileID)
        workspace.setPermissionDecision(false, for: .notifications, origin: second, profileID: profileID)
        let tab = try await openTabAndWait(fixtureURL("/m12e/page"))
        let start = try await permission(in: tab)
        XCTAssertEqual(start, "granted")

        await workspace.clearBrowsingData(profileID: profileID, since: nil, history: true, siteData: false, cache: true)
        XCTAssertEqual(workspace.notificationDecisions(profileID: profileID).count, 2, "History and cache alone keep them")
        // A range that starts after both answers were given, in the future even (WebKit aborts on a future date
        // for a persistent data store; the engine clamps it, lesson #157).
        await workspace.clearBrowsingData(profileID: profileID, since: Date().addingTimeInterval(60), history: false,
                                          siteData: true, cache: false)
        XCTAssertEqual(workspace.notificationDecisions(profileID: profileID).count, 2, "Answers older than the range stay")
        await workspace.clearBrowsingData(profileID: profileID, since: Workspace.ClearRange.lastHour.since(), history: false,
                                          siteData: true, cache: false)
        XCTAssertTrue(workspace.notificationDecisions(profileID: profileID).isEmpty, "The last hour's answers went with site data")
        let cleared = await waitForPermission("default", in: tab)
        XCTAssertTrue(cleared, "The open page asks again")
        let row = try await storedDecision(origin: first, profileID: profileID)
        XCTAssertNil(row)

        // Forget This Site: 127.0.0.1's answers go, localhost's stay.
        workspace.setPermissionDecision(true, for: .notifications, origin: first, profileID: profileID)
        workspace.setPermissionDecision(true, for: .notifications, origin: second, profileID: profileID)
        await workspace.forgetSite(host: "127.0.0.1", profileID: profileID)
        XCTAssertNil(workspace.permissionDecision(.notifications, origin: first, profileID: profileID))
        XCTAssertEqual(workspace.permissionDecision(.notifications, origin: second, profileID: profileID), true)
        await workspace.forgetSite(host: "localhost", profileID: profileID)
        XCTAssertNil(workspace.permissionDecision(.notifications, origin: second, profileID: profileID))

        // Deleting a profile: its answers (store rows) and its notifications go.
        let made = try makeWorkSpace(in: browser)
        let work = made.0
        browser.switchToSpace(made.1.id)
        workspace.setPermissionDecision(true, for: .notifications, origin: first, profileID: work.id)
        let workTab = try await openTabAndWait(fixtureURL("/m12e/page"))
        XCTAssertEqual(workTab.profile.id, work.id)
        let granted = await waitForPermission("granted", in: workTab)
        XCTAssertTrue(granted)
        _ = try await js("notify('w', 'Work')", in: workTab)
        let shown = await waitUntil { sink.current.contains { $0.profileID == work.id } }
        XCTAssertTrue(shown)
        let store = try XCTUnwrap(workspace.store)
        store.flush()
        let before = await store.storedSiteSettings().filter { $0.profileID == work.id }
        XCTAssertEqual(before.count, 1)
        var deleted = false
        try workspace.deleteProfile(work.id) { _ in deleted = true }
        _ = await waitUntil(timeout: 10) { deleted }
        XCTAssertFalse(sink.current.contains { $0.profileID == work.id }, "Its notifications left Notification Center")
        XCTAssertNil(workspace.permissionDecision(.notifications, origin: first, profileID: work.id))
        store.flush()
        let after = await store.storedSiteSettings().filter { $0.profileID == work.id }
        XCTAssertTrue(after.isEmpty, "Its answers are gone from the store")
    }

    /// An Answer Only Goes To The Asking Origin And Popups Keep Their Own Permission. Merged cases, run in order (each starts its own session):
    ///  - AdversarialNotificationsE2ETests.testAnAnswerOnlyEverGoesToTheOriginThatAsked (caseAnAnswerOnlyEverGoesToTheOriginThatAsked)
    ///  - AdversarialNotificationsE2ETests.testAPopupNeverLeavesItsOpenerWithAnotherSitesBakedPermission (caseAPopupNeverLeavesItsOpenerWithAnotherSitesBakedPermission)
    func testAnAnswerOnlyGoesToTheAskingOriginAndPopupsKeepTheirOwnPermission() async throws {
        try await scenario("AdversarialNotificationsE2ETests.testAnAnswerOnlyEverGoesToTheOriginThatAsked") { try await caseAnAnswerOnlyEverGoesToTheOriginThatAsked() }
        try await scenario("AdversarialNotificationsE2ETests.testAPopupNeverLeavesItsOpenerWithAnotherSitesBakedPermission") { try await caseAPopupNeverLeavesItsOpenerWithAnotherSitesBakedPermission() }
    }

    // MARK: 4. Navigation and other dialogs while the prompt is up

    /// The answer goes to the origin that asked: a same-document navigation keeps the prompt; an answer given while a
    /// navigation to another origin is still loading is the first origin's; a committed navigation takes the prompt
    /// away and a press on its stale button stores nothing; an `alert()` replacing the prompt stores nothing.
    func caseAnAnswerOnlyEverGoesToTheOriginThatAsked() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerQAPages()
        let profileID = try browser.currentSpace.profileID
        let first = origin()
        let second = origin(secondary: true)

        // pushState: same document, same origin, the prompt stays.
        let tab = try await openTabAndWait(fixtureURL("/qa12e/page"))
        try await press("#ask", in: tab)
        _ = await waitUntil { self.prompt(in: window) != nil }
        _ = try await js("history.pushState({}, '', '/qa12e/elsewhere'); 0", in: tab)
        try await Task.sleep(for: .milliseconds(Int(TabNoticeView.answerDelay * 1000) + 100))
        XCTAssertNotNil(prompt(in: window), "A same-document navigation keeps the question")

        // A navigation to the other origin that is still loading when the user answers.
        tab.load(fixtureURL("/qa12e/slow", secondary: true))
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(tab.state.isLoading, "Still loading the other origin")
        realClick(try button("aere.notificationAllowButton", in: window))
        let granted = await waitUntil { (try? self.decision(first, profileID: profileID)) == true }
        XCTAssertTrue(granted, "The origin that asked got the answer")
        _ = await waitForLoad(of: tab, title: "Slow")
        XCTAssertNil(try decision(second, profileID: profileID), "Never the origin that loaded meanwhile")
        let slowEarly = try await jsString("window.early", in: tab)
        XCTAssertEqual(slowEarly, "default")

        // A committed cross-origin navigation takes the prompt away; its stale button does nothing.
        let other = try await openTabAndWait(fixtureURL("/qa12e/page", secondary: true))
        try await press("#ask", in: other)
        _ = await waitUntil { self.prompt(in: window) != nil }
        let stale = try button("aere.notificationAllowButton", in: window)
        try await Task.sleep(for: .milliseconds(Int(TabNoticeView.answerDelay * 1000) + 100))
        other.load(fixtureURL("/qa12e/page?to=primary"))
        _ = await waitForLoad(of: other, title: "QA Notify")
        XCTAssertNil(prompt(in: window), "The new page doesn't inherit the question")
        stale.performClick(nil)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(try decision(second, profileID: profileID), "A stale press stores nothing for the origin that asked")
        XCTAssertEqual(try decision(first, profileID: profileID), true, "And nothing changes for the page now shown")

        // alert() replaces the prompt: unanswered, nothing stored, the page reads "default".
        let alerting = try await openTabAndWait(fixtureURL("/qa12e/page", secondary: true))
        try await press("#askalert", in: alerting)
        let replaced = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.jsDialogSheet", in: window) != nil }
        XCTAssertTrue(replaced, "The alert came up")
        XCTAssertNil(prompt(in: window))
        XCTAssertNil(try decision(second, profileID: profileID))
        // The page's script is blocked while the alert is up: answer it before reading the page.
        XCTAssertTrue(driver.pressElement(identifier: "aere.jsDialogConfirmButton", in: window))
        let afterAlert = await waitForAnswers(1, in: alerting)
        XCTAssertEqual(afterAlert, ["alert:default"])
        XCTAssertNil(try decision(second, profileID: profileID))
    }

    // MARK: 7. Popups share their opener's scripts

    /// A popup is built on its opener's configuration, so both web views share one WKUserContentController and one
    /// baked shim. After the popup loads a site with another answer, the opener's next page must still start with
    /// its own answer (an inline `<head>` script reads it before native code could answer).
    func caseAPopupNeverLeavesItsOpenerWithAnotherSitesBakedPermission() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerQAPages()
        let workspace = try self.workspace
        let browser = try browser
        let profileID = browser.currentSpace.profileID
        workspace.setPermissionDecision(true, for: .notifications, origin: origin(), profileID: profileID)
        workspace.setPermissionDecision(false, for: .notifications, origin: origin(secondary: true), profileID: profileID)
        let opener = try await openTabAndWait(fixtureURL("/qa12e/page"))
        let openerEarly = try await jsString("window.early", in: opener)
        XCTAssertEqual(openerEarly, "granted")
        try await press("#open", in: opener)
        let opened = await waitUntil(timeout: 10) {
            guard let tab = browser.selectedTab, tab.id != opener.id else { return false }
            return tab.state.url?.host() == self.fixtureServer.secondaryBaseURL.host() && !tab.state.isLoading
                && !tab.state.title.isEmpty
        }
        XCTAssertTrue(opened, "The popup opened as a tab")
        let popup = try XCTUnwrap(browser.selectedTab)
        XCTAssertEqual(popup.openerID, opener.id)
        let popupEarly = try await jsString("window.early", in: popup)
        XCTAssertEqual(popupEarly, "denied", "The popup's site starts with its own answer")
        let shared = try webView(of: popup).configuration.userContentController === webView(of: opener).configuration.userContentController
        print("M12E-QA popup shares the opener's user content controller: \(shared)")

        browser.selectTab(id: opener.id)
        try await reloadPageAndWait(opener)
        let reloaded = try await jsString("window.early", in: opener)
        XCTAssertEqual(reloaded, "granted", "The opener's next page starts with its own answer, not the popup's")
        popup.reload()
        _ = await waitForLoad(of: popup, title: "QA Notify")
        try await Task.sleep(for: .milliseconds(200))
        let popupAgain = try await jsString("window.early", in: popup)
        XCTAssertEqual(popupAgain, "denied")
    }
}

@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Dog-ear, 2026-12-18) Settings ▸ Browsing ▸ "Put unused tabs to sleep" and the idle rules' busy checks
/// (`Workspace.awakeReason`, `TabSleepSetting.swift`): silent video no longer keeps a hidden tab awake, sound and a tab the
/// person muted still do, a site allowed to send notifications stays awake, and the choice drives all three rules.
/// Real Workspace, real web views and fixture pages; `resetIdleTabHooks()` runs in `tearDownWithError`.
@MainActor
extension PerformanceE2ETests {
    private func dogEarSession(_ flags: [String], storageID: UUID? = nil) {
        TabSleepLog.reset()
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"] + flags)
    }

    private func openWebKitTab(_ path: String, secondary: Bool = false) async throws -> WebKitTab {
        let tab = try await openTabAndWait(fixtureURL(path, secondary: secondary))
        return try XCTUnwrap(tab as? WebKitTab)
    }

    private func kept(_ tab: BrowserTabHandle) -> [TabSleepLog.Reason] {
        TabSleepLog.recent.filter { $0.itemID == tab.id }.compactMap(\.kept)
    }

    // MARK: Sound and silent video

    /// A hidden tab whose video plays muted by the page (an autoplay preview) goes to sleep under the glance rule; a tab
    /// playing sound stays, and so does one the person muted while it plays (they muted it to keep it going).
    func testSilentVideoSleepsWhileSoundAndTabsThePersonMutedStayAwake() async throws {
        defer { resetIdleTabHooks() }
        dogEarSession(["--background-tab-budget=0", "--glance-hibernate-seconds=1.5", "--glance-visible-seconds=30"])
        let audible = try await openWebKitTab("/media/audio?dogear=audible")
        _ = try await evaluateJavaScript("document.querySelector('#play-audio').click(); 0", in: webView(of: audible))
        let playing = await waitUntil(timeout: 8) { audible.state.media?.isPlaying == true }
        try XCTSkipUnless(playing, "WebKit didn't start the fixture tone under this test host")
        try XCTSkipUnless(audible.state.reportsPlayingAudio, "This WebKit doesn't report whether a page makes sound")
        let heard = await waitUntil(timeout: 5) { audible.state.isPlayingAudio }
        XCTAssertTrue(heard, "WebKit hears the tone")

        let silent = try await openWebKitTab("/media/video?dogear=silent")
        _ = try await evaluateJavaScript("const v = document.querySelector('video'); v.muted = true; v.play(); 0",
                                         in: webView(of: silent))
        let silentPlays = await waitUntil(timeout: 8) { silent.state.media?.isPlaying == true }
        XCTAssertTrue(silentPlays, "The muted video plays")
        XCTAssertFalse(Workspace.playsSound(silent.state), "Muted by the page and WebKit hears nothing: silent")

        let muted = try await openWebKitTab("/media/audio?dogear=muted")
        _ = try await evaluateJavaScript("document.querySelector('#play-audio').click(); 0", in: webView(of: muted))
        let mutedPlays = await waitUntil(timeout: 8) { muted.state.media?.isPlaying == true }
        XCTAssertTrue(mutedPlays)
        muted.setAudioMuted(true)
        XCTAssertTrue(Workspace.playsSound(muted.state), "A tab the person muted counts as playing")
        // The same video muted by the person through Aere's media card or miniplayer isn't "silent" either.
        let byCard = silent.state
        byCard.personMutedMedia = true
        XCTAssertFalse(Workspace.isSilentForSure(byCard), "Muted by the person with Aere's controls: kept")
        byCard.personMutedMedia = false

        let front = try await openWebKitTab("/page-a?title=Front")
        print("DOGEAR silent video still playing once hidden: \(silent.state.media?.isPlaying == true)")
        let silentSlept = await waitUntil(timeout: 15) { !silent.isLoaded }
        XCTAssertTrue(silentSlept, "Silent video in a hidden tab doesn't keep it awake; kept: \(kept(silent)), media: \(String(describing: silent.state.media)), reports: \(silent.state.reportsPlayingAudio), heard: \(silent.state.isPlayingAudio), sleeps: \(BackgroundTabBudget.shared.sleeps.count), log: \(TabSleepLog.recent.map { "\($0.rule):\(String(describing: $0.kept))" })")
        XCTAssertTrue(silent.state.isHibernated)
        // The other two were due before the silent one: the glance rule asked them and they said no.
        let refused = await waitUntil(timeout: 10) { self.kept(audible).contains(.playback) && self.kept(muted).contains(.playback) }
        XCTAssertTrue(refused, "Both were asked: \(self.kept(audible)) \(self.kept(muted))")
        XCTAssertTrue(audible.isLoaded, "Sound keeps the tab awake")
        XCTAssertTrue(muted.isLoaded, "A tab the person muted keeps playing")
        XCTAssertTrue(front.isLoaded)
        XCTAssertEqual(BackgroundTabBudget.shared.sleeps.map(\.itemID), [silent.id])

        // Memory pressure keeps its stricter rule: playing media is never cut off there.
        XCTAssertFalse(Workspace.mayUnloadUnderPressure(muted.state))
    }

    /// (Cleanup review) The person's mute from Aere's media card / miniplayer belongs to the page's player: a new page
    /// committing in the tab clears it, as it clears the page's media.
    func testThePersonsPlayerMuteEndsWithThePage() async throws {
        defer { resetIdleTabHooks() }
        dogEarSession([])
        let tab = try await openWebKitTab("/page-a?title=Muted")
        tab.state.personMutedMedia = true
        tab.load(fixtureURL("/page-a?title=Next"))
        let cleared = await waitUntil(timeout: 10) { !tab.state.personMutedMedia && !tab.state.isLoading }
        XCTAssertTrue(cleared, "A new page starts without the old player's mute")
    }

    // MARK: Notifications

    /// A site the person allowed to send notifications stays awake under the budget, the glance rule and the idle sweep
    /// (its messages keep arriving); once the answer is taken back it may sleep like any tab.
    func testSitesAllowedToSendNotificationsStayAwake() async throws {
        defer { resetIdleTabHooks() }
        dogEarSession(["--background-tab-budget=1", "--glance-hibernate-seconds=1", "--glance-visible-seconds=30",
                       "--background-tab-delay-seconds=0.3"])
        let workspace = try workspace
        // Another origin than the other two pages (the answer is per site).
        let notify = try await openWebKitTab("/page-a?title=Notify", secondary: true)
        let origin = try XCTUnwrap(PasswordPolicy.origin(of: notify.state.url))
        workspace.setPermissionDecision(true, for: .notifications, origin: origin, profileID: notify.profile.id)
        let plain = try await openWebKitTab("/page-a?title=Plain")
        let front = try await openWebKitTab("/page-a?title=Front")
        let plainSlept = await waitUntil(timeout: 15) { !plain.isLoaded }
        XCTAssertTrue(plainSlept, "A plain glanced tab sleeps")
        // The notifying tab was due at the same time as the plain one: the glance rule asked and it stays.
        let refused = await waitUntil(timeout: 10) { self.kept(notify).contains(.notifications) }
        XCTAssertTrue(refused, "\(kept(notify))")
        XCTAssertTrue(notify.isLoaded, "Allowed to notify: stays awake")
        let item = try XCTUnwrap(workspace.items[notify.id])
        item.lastActiveAt = Date(timeIntervalSinceNow: -86_400)
        let before = TabSleepLog.recent.count
        workspace.hibernationSweep(now: Date())
        // The sweep's busy check is synchronous: the decision is logged before it returns.
        XCTAssertTrue(TabSleepLog.recent.dropFirst(before).contains { $0.itemID == notify.id && $0.rule == "idle" && $0.kept == .notifications })
        XCTAssertTrue(notify.isLoaded, "…also past the idle sweep's time")

        // Taken back: the idle sweep may now put it to sleep.
        workspace.setPermissionDecision(nil, for: .notifications, origin: origin, profileID: notify.profile.id)
        workspace.hibernationSweep(now: Date())
        let slept = await waitUntil(timeout: 10) { !notify.isLoaded }
        XCTAssertTrue(slept, "No longer allowed to notify: it sleeps")
        XCTAssertTrue(front.isLoaded)
    }

    /// (Cleanup review) A site allowed to notify that is ALSO busy for another reason (here: sound, which `awakeReason`
    /// names first) still doesn't count against the budget, so it never makes a plain background tab sleep.
    func testANotifyingTabBusyForAnotherReasonDoesntUseUpTheBudget() async throws {
        defer { resetIdleTabHooks() }
        dogEarSession(["--background-tab-budget=1", "--background-tab-delay-seconds=0.3"])
        let workspace = try workspace
        let notify = try await openWebKitTab("/media/audio?dogear=notify", secondary: true)
        let origin = try XCTUnwrap(PasswordPolicy.origin(of: notify.state.url))
        workspace.setPermissionDecision(true, for: .notifications, origin: origin, profileID: notify.profile.id)
        _ = try await evaluateJavaScript("document.querySelector('#play-audio').click(); 0", in: webView(of: notify))
        let playing = await waitUntil(timeout: 8) { notify.state.media?.isPlaying == true }
        try XCTSkipUnless(playing, "WebKit didn't start the fixture tone under this test host")
        let item = try XCTUnwrap(workspace.items[notify.id])
        XCTAssertEqual(workspace.awakeReason(item, notify), .playback, "Sound is the first reason it stays awake")
        XCTAssertTrue(workspace.allowsNotifications(notify))

        let plain = try await openWebKitTab("/page-a?title=Plain")
        XCTAssertFalse(workspace.allowsNotifications(plain))
        let checks = BackgroundTabBudget.shared.budgetChecks
        let front = try await openWebKitTab("/page-a?title=Front")
        let checked = await waitUntil(timeout: 10) { BackgroundTabBudget.shared.budgetChecks > checks }
        XCTAssertTrue(checked, "The budget was checked once Plain went to the background")
        // A sleep would come the budget's delay after that check: watch for one that long (the app's own constant + 0.5 s).
        let slept = await waitUntil(timeout: BackgroundTabBudget.shared.configuration.delay + 0.5) {
            !plain.isLoaded || BackgroundTabBudget.shared.sleeps.contains { $0.itemID == plain.id }
        }
        XCTAssertFalse(slept, "Plain was put to sleep")
        XCTAssertTrue(plain.isLoaded, "One counted background tab is within a budget of one; sleeps: \(BackgroundTabBudget.shared.sleeps)")
        XCTAssertTrue(notify.isLoaded)
        XCTAssertTrue(front.isLoaded)
        XCTAssertFalse(BackgroundTabBudget.shared.sleeps.contains { $0.itemID == plain.id })
        workspace.setPermissionDecision(nil, for: .notifications, origin: origin, profileID: notify.profile.id)
    }

    // MARK: The setting

    private func browsingSettingsWindow() throws -> NSWindow {
        let view = AereSettingsTabsView(frame: NSRect(origin: .zero, size: AereSettingsTabsView.size))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = view
        window.orderBack(nil)
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.tab.browsing", in: window))
        view.layoutSubtreeIfNeeded()
        return window
    }

    /// The Browsing tab's "Put unused tabs to sleep" menu (Sooner, Normally, Later, Never) sets the budget, the glance
    /// rule and the idle sweep together, at once and after a relaunch; a launch flag still wins for its own rule.
    func testPutUnusedTabsToSleepSettingDrivesEveryRule() async throws {
        defer { resetIdleTabHooks() }
        let storage = UUID()
        dogEarSession([], storageID: storage)
        var workspace = try workspace
        XCTAssertNil(AereSettings.shared.storedTabSleepPace)
        XCTAssertEqual(AereSettings.shared.tabSleepPace, .normally, "Normally until the person picks")
        XCTAssertFalse(BackgroundTabBudget.shared.configuration.isActive, "The XCTest host keeps the rules off until a pick")

        var window = try browsingSettingsWindow()
        defer { window.orderOut(nil) }
        XCTAssertEqual(pickerItems("aere.settings.tabSleep", in: window),
                       ["sooner", "normally", "later", "never"].map { "aere.settings.tabSleep.\($0)" })
        XCTAssertEqual((driver.findView(identifier: "aere.settings.tabSleep", in: window) as? ScribbleNSButton)?.title,
                       "Normally  ▾")
        var labels: [String] = []
        func walk(_ view: NSView) {
            if let field = view as? NSTextField { labels.append(field.stringValue) }
            view.subviews.forEach(walk)
        }
        window.contentView.map(walk)
        XCTAssertTrue(labels.contains("Put unused tabs to sleep"), "The row's plain label")
        XCTAssertTrue(labels.contains(AereSettings.tabSleepNote), "The plain-language note under it")
        XCTAssertTrue(labels.contains(AereSettings.tabSleepKeptNote), "…and what stays awake")
        for id in ["aere.settings.tabSleepNote", "aere.settings.tabSleepKeptNote"] {
            let note = try XCTUnwrap(driver.findView(identifier: id, in: window) as? NSTextField, id)
            XCTAssertGreaterThanOrEqual(note.frame.width + 0.5, note.fittingSize.width, "\(id) fits on its line")
        }

        try choose("aere.settings.tabSleep.sooner", inPicker: "aere.settings.tabSleep", in: window)
        XCTAssertEqual(AereSettings.shared.tabSleepPace, .sooner)
        XCTAssertEqual(BackgroundTabBudget.shared.configuration.budget, 5)
        XCTAssertEqual(BackgroundTabBudget.shared.configuration.glanceHiddenSeconds, 60)
        XCTAssertEqual(workspace.hibernationThreshold, 10 * 60)

        try choose("aere.settings.tabSleep.later", inPicker: "aere.settings.tabSleep", in: window)
        XCTAssertEqual(BackgroundTabBudget.shared.configuration.budget, 20)
        XCTAssertEqual(BackgroundTabBudget.shared.configuration.glanceHiddenSeconds, 600)
        XCTAssertEqual(workspace.hibernationThreshold, 2 * 3600)

        // Never: no rule runs; a day-old background tab stays loaded through the idle sweep.
        try choose("aere.settings.tabSleep.never", inPicker: "aere.settings.tabSleep", in: window)
        XCTAssertFalse(BackgroundTabBudget.shared.configuration.isActive)
        XCTAssertEqual(workspace.hibernationThreshold, 0)
        let old = try await openWebKitTab("/page-a?title=Old")
        _ = try await openWebKitTab("/page-b?title=Front")
        try XCTUnwrap(workspace.items[old.id]).lastActiveAt = Date(timeIntervalSinceNow: -86_400)
        let logged = TabSleepLog.recent.count
        workspace.hibernationSweep(now: Date().addingTimeInterval(365 * 86_400))
        XCTAssertEqual(TabSleepLog.recent.count, logged, "Never: the idle sweep looks at nothing")
        XCTAssertTrue(old.isLoaded, "Never: the idle sweep leaves it")

        // Normally: the app's rules, on.
        try choose("aere.settings.tabSleep.normally", inPicker: "aere.settings.tabSleep", in: window)
        XCTAssertEqual(BackgroundTabBudget.shared.configuration, .appDefault)
        XCTAssertEqual(workspace.hibernationThreshold, AereLaunchOptions.defaultHibernationThreshold)

        // The pick survives a relaunch; a flag wins for its own rule only.
        try choose("aere.settings.tabSleep.sooner", inPicker: "aere.settings.tabSleep", in: window)
        window.orderOut(nil)
        dogEarSession(["--background-tab-budget=3"], storageID: storage)
        workspace = try self.workspace
        XCTAssertEqual(AereSettings.shared.tabSleepPace, .sooner)
        XCTAssertEqual(BackgroundTabBudget.shared.configuration.budget, 3, "The flag wins for the budget")
        XCTAssertEqual(BackgroundTabBudget.shared.configuration.glanceHiddenSeconds, 60, "…and the pick for the rest")
        XCTAssertEqual(workspace.hibernationThreshold, 10 * 60)
        window = try browsingSettingsWindow()
        XCTAssertEqual((driver.findView(identifier: "aere.settings.tabSleep", in: window) as? ScribbleNSButton)?.title,
                       "Sooner  ▾")
    }
}

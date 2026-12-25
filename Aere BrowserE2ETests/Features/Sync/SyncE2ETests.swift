@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// Sync in the real app (docs/features/sync-design.md): Settings ▸ Sync, the cards over the browser window and what another
/// Mac's changes do to the sidebar. This app is "Mac mini"; the "MacBook Pro" is a small stand-in on the same pretend iCloud.
/// The rules themselves are in `SyncRulesUnitTests` and `SyncMacsUnitTests`.
///
/// Pictures of every state, in light and dark, go to the slot's snapshot folder as sync-<what>-<light or dark>.png.
@MainActor
final class SyncE2ETests: AereE2ETestCase {
    private var folder: URL!
    private var settingsWindow: NSWindow?

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("sync-e2e-\(UUID().uuidString)", isDirectory: true)
        try super.setUpWithError()
    }

    override func tearDownWithError() throws {
        settingsWindow?.orderOut(nil)
        settingsWindow?.contentView = nil
        settingsWindow = nil
        try super.tearDownWithError()
        try? FileManager.default.removeItem(at: folder)
    }

    /// This Mac's.
    private var mine: Workspace { app.workspace! }
    private var center: SyncCenter { get throws { try XCTUnwrap(SyncCenter.shared) } }

    /// A session that syncs with the pretend iCloud, and the other Mac on it.
    private func launch() async throws -> (NSWindow, OtherMac) {
        relaunchSession(storageID: nil, arguments: ["--sync-practice-cloud=\(folder.path)", "--sync-mac-name=Mac mini"])
        let window = try await locateMainWindow()
        let isOpen = await waitUntil { SyncCenter.shared?.isOpen == true }
        XCTAssertTrue(isOpen)
        try center.changeDelay = .milliseconds(50)
        try center.isPersonBusy = { false }
        return (window, OtherMac(PracticeCloud(file: folder.appendingPathComponent("cloud.json"))))
    }

    private func openSync(dark: Bool = false) -> NSWindow {
        settingsWindow?.orderOut(nil)
        let view = AereSettingsTabsView(frame: NSRect(origin: .zero, size: AereSettingsTabsView.defaultSize))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = view
        window.orderBack(nil)
        view.select("sync", animated: false)
        view.layoutSubtreeIfNeeded()
        settingsWindow = window
        return window
    }

    private func press(_ identifier: String, in window: NSWindow, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(driver.pressElement(identifier: identifier, in: window), identifier, file: file, line: line)
    }

    private func text(_ identifier: String, in window: NSWindow) -> String {
        (driver.findView(identifier: identifier, in: window) as? NSTextField)?.stringValue ?? ""
    }

    private func card(_ identifier: String, in window: NSWindow) async throws -> SyncCard {
        let isUp = await waitUntil { self.driver.findView(identifier: identifier, in: window) is SyncCard }
        XCTAssertTrue(isUp, identifier)
        return try XCTUnwrap(driver.findView(identifier: identifier, in: window) as? SyncCard)
    }

    /// Turns sync on when only this Mac has anything.
    private func turnOnFirst(_ settings: NSWindow) async throws {
        press("aere.settings.sync.enabled", in: settings)
        let isOn = await waitUntil { SyncCenter.shared?.isOn == true && !SyncSetup.shared.isWorking }
        XCTAssertTrue(isOn, SyncSetup.shared.message ?? "no message")
    }

    private func pin(_ title: String, _ page: String, in space: Space) throws -> SidebarItem {
        let item = mine.openTab(url: try XCTUnwrap(URL(string: "https://\(page).example/")), in: space, after: nil, load: false)
        item.title = title
        mine.pin(item.id)
        return item
    }

    // MARK: Pictures

    private func shoot(_ name: String, _ window: NSWindow) throws {
        let old = window.appearance
        // The start page's drawing loops and begins empty: pictures show its still pose.
        let mark = driver.findView(identifier: "aere.heroMark", in: window) as? AereBrowserMarkView
        mark?.reduceMotionOverride = true
        defer {
            window.appearance = old
            mark?.reduceMotionOverride = nil
        }
        for dark in [false, true] {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let view = try XCTUnwrap(window.contentView)
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            let data = try XCTUnwrap(driver.captureBitmap(for: view)?.representation(using: .png, properties: [:]))
            try FileManager.default.createDirectory(at: E2EPaths.snapshotDirectory, withIntermediateDirectories: true)
            try data.write(to: E2EPaths.snapshotDirectory.appendingPathComponent("sync-\(name)-\(dark ? "dark" : "light").png"))
        }
    }

    /// No words are cut off, and nothing in the card lies over something else.
    private func assertFits(_ card: SyncCard, file: StaticString = #filePath, line: UInt = #line) {
        card.layoutSubtreeIfNeeded()
        var last: CGFloat = 0
        let parts: [NSView] = [card.messageLabel] + card.optionButtons + [card.resultLabel, card.primaryButton]
        for part in parts where !part.isHidden {
            XCTAssertGreaterThanOrEqual(part.frame.minY, last - 0.5, "\(part) lies over what is above it", file: file, line: line)
            XCTAssertTrue(card.bounds.contains(part.frame), "\(part.frame) is outside the card", file: file, line: line)
            last = part.frame.maxY
        }
        for label in [card.messageLabel, card.resultLabel] where !label.isHidden {
            XCTAssertLessThanOrEqual(label.sizeThatFits(NSSize(width: label.frame.width, height: .greatestFiniteMagnitude)).height, label.frame.height + 1,
                                     "cut off: \(label.stringValue)", file: file, line: line)
        }
    }

    // MARK: Tests

    func testACopyThatCannotSyncSaysNothingAboutIt() async throws {
        _ = try await locateMainWindow()
        XCTAssertNil(SyncCenter.shared)
        XCTAssertFalse(AereSettingsTabsView.pages.contains { $0.id == "sync" })
        let window = openSync()
        XCTAssertNil(driver.findView(identifier: "aere.settings.tab.sync", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.settings.page.sync", in: window))
    }

    func testTurningOnSendingAndTheMacsOnThePage() async throws {
        let (_, other) = try await launch()
        XCTAssertEqual(AereSettingsTabsView.pages.map(\.id).prefix(4).suffix(3), ["general", "sync", "appearance"])
        let settings = openSync()
        XCTAssertNotNil(driver.findView(identifier: "aere.settings.tab.sync", in: settings))
        try shoot("off", settings)
        _ = try pin("Sourdough Bread", "bread", in: mine.visibleSpaces[0])
        try await turnOnFirst(settings)

        // What is here goes out, and what changes on the other Mac comes in.
        let arrived = await waitUntil { other.sync(); return other.title(of: "bread") != nil }
        XCTAssertTrue(arrived)
        other.pin("Winter Soups", "soup")
        other.sync()
        let isHere = await waitUntil { self.mine.items.values.contains { $0.url?.host == "soup.example" && $0.section == .pinned } }
        XCTAssertTrue(isHere)
        let showsBoth = await waitUntil { self.text("aere.settings.sync.status", in: settings).hasPrefix("Up to date.") && self.driver.findView(identifier: "aere.settings.sync.remove.1", in: settings) != nil }
        XCTAssertTrue(showsBoth, text("aere.settings.sync.status", in: settings))
        settings.contentView?.layoutSubtreeIfNeeded()
        try shoot("on", settings)

        // Remove… asks first, then the other Mac is told.
        press("aere.settings.sync.remove.1", in: settings)
        XCTAssertTrue(ItemDeleteConfirm.last?.questionLabel.stringValue.hasPrefix("Remove MacBook Pro?") ?? false)
        ItemDeleteConfirm.last?.cancel()
        XCTAssertEqual(try center.macs.count, 2)
        press("aere.settings.sync.remove.1", in: settings)
        ItemDeleteConfirm.last?.confirm()
        let told = await waitUntil { other.sync(); return other.isRemoved }
        XCTAssertTrue(told)
        XCTAssertEqual(try center.macs.map(\.name), ["Mac mini"])

        // Delete… empties iCloud and keeps everything here.
        press("aere.settings.sync.deleteCopy", in: settings)
        ItemDeleteConfirm.last?.confirm()
        let isOff = await waitUntil { SyncCenter.shared?.isOn == false && !SyncSetup.shared.isWorking }
        XCTAssertTrue(isOff)
        XCTAssertTrue(other.cloud.changes(since: 0).records.isEmpty)
        XCTAssertEqual(mine.items.values.filter { $0.section == .pinned }.count, 2)
    }

    func testPuttingTwoMacsTogetherAsksFirst() async throws {
        let (window, other) = try await launch()
        other.pin("Winter Soups", "soup")
        other.pin("Train Times", "trains")
        other.addSpace("Garden", with: [("Garden Planner", "garden")])
        other.sync()
        _ = try pin("Winter Soups", "soup", in: mine.visibleSpaces[0])
        let work = try mine.createSpace(name: "Work", theme: SpaceTheme.allCases[2], profileID: mine.visibleSpaces[0].profileID)
        _ = try pin("Reading List", "books", in: work)
        let settings = openSync()

        press("aere.settings.sync.enabled", in: settings)
        let first = try await card("aere.sync.joinCard", in: window)
        assertFits(first)
        XCTAssertEqual(first.resultLabel.stringValue, "4 pinned tabs. 3 from the MacBook Pro, 2 from here, 1 was the same.")
        try shoot("join-keep", window)
        // A real click on the second way.
        let second = first.optionButtons[1]
        driver.click(at: second.convert(NSPoint(x: second.bounds.midX, y: second.bounds.midY), to: nil), in: window)
        XCTAssertEqual(first.chosen, 1)
        XCTAssertEqual(first.resultLabel.stringValue, "3 pinned tabs, all from the MacBook Pro.")
        assertFits(first)
        try shoot("join-use", window)

        // Not Now changes nothing.
        press("aere.sync.joinCard.secondary", in: window)
        XCTAssertFalse(try center.isOn)
        XCTAssertEqual(mine.visibleSpaces.count, 2)
        let isIdle = await waitUntil { !SyncSetup.shared.isWorking && self.driver.findView(identifier: "aere.sync.joinCard", in: window) == nil }
        XCTAssertTrue(isIdle)
        XCTAssertEqual((driver.findView(identifier: "aere.settings.sync.enabled", in: settings) as? NSControl)?.integerValue, 0, "the switch shows on")

        press("aere.settings.sync.enabled", in: settings)
        _ = try await card("aere.sync.joinCard", in: window)
        press("aere.sync.joinCard.primary", in: window)
        let isTogether = await waitUntil {
            other.sync()
            return SyncCenter.shared?.isOn == true && other.title(of: "books") != nil
        }
        XCTAssertTrue(isTogether, SyncSetup.shared.message ?? "no message")
        XCTAssertEqual(Set(mine.visibleSpaces.map(\.name)), ["Home", "Garden", "Work"])
        XCTAssertEqual(mine.items.values.filter { $0.section == .pinned }.count, 4)
        try shoot("together", window)
    }

    func testASpaceDeletedOnTheOtherMacCanBePutBack() async throws {
        let (window, other) = try await launch()
        try await turnOnFirst(openSync())
        other.sync()
        other.addSpace("Garden", with: [("Garden Planner", "garden"), ("Paint Colours", "paint")])
        other.sync()
        let isHere = await waitUntil { self.mine.visibleSpaces.contains { $0.name == "Garden" } }
        XCTAssertTrue(isHere)
        other.deleteSpace("Garden")
        other.sync()
        let notice = try await card("aere.sync.deletedCard", in: window)
        assertFits(notice)
        XCTAssertEqual(notice.titleLabel.stringValue, "Garden was deleted on your MacBook Pro")
        XCTAssertFalse(mine.visibleSpaces.contains { $0.name == "Garden" })
        try shoot("deleted-space", window)
        press("aere.sync.deletedCard.secondary", in: window)
        let isBack = await waitUntil {
            other.sync()
            return other.title(of: "paint") != nil
        }
        XCTAssertTrue(isBack, "it is back on the other Mac too")
        let garden = try XCTUnwrap(mine.visibleSpaces.first { $0.name == "Garden" })
        XCTAssertEqual(mine.items.values.filter { $0.section == .pinned && $0.spaceID == garden.id }.count, 2)
    }

    /// What the other Mac has open stands under Today: a line that opens, rows that open here, and none of it is a tab of this Mac.
    func testTheOtherMacsOpenTabsStandUnderToday() async throws {
        let (window, other) = try await launch()
        let settings = openSync()
        try await turnOnFirst(settings)
        let home = mine.visibleSpaces[0], before = mine.items.count
        let sidebar = try XCTUnwrap(app.browserControllers.first?.rootView.sidebar)
        XCTAssertTrue(sidebar.devicesSection.isHidden)
        let hasSpace = await waitUntil { other.sync(); return other.hasSpace }
        XCTAssertTrue(hasSpace)
        other.open((1...8).map { ("Loaf \($0)", "loaf\($0)") })
        other.sync()
        let isListed = await waitUntil { sidebar.devicesSection.devices.count == 1 }
        XCTAssertTrue(isListed)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(sidebar.devicesSection.isHidden)
        XCTAssertGreaterThan(sidebar.devicesSection.frame.minY, sidebar.todaySection.frame.maxY)
        XCTAssertEqual(sidebar.devicesSection.devices.map(\.name), ["MacBook Pro"])
        XCTAssertNil(driver.findView(identifier: "aere.device.0.tab.0", in: window), "folded until somebody looks")
        try shoot("open-tabs-folded", window)

        press("aere.device.0", in: window)
        XCTAssertNotNil(driver.findView(identifier: "aere.device.0.tab.4", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.device.0.tab.5", in: window))
        try shoot("open-tabs", window)
        press("aere.device.0.more", in: window)
        XCTAssertNotNil(driver.findView(identifier: "aere.device.0.tab.7", in: window))
        try shoot("open-tabs-all", window)
        XCTAssertEqual(mine.items.count, before, "a list, not tabs of this Mac")

        // A press opens it here, a second one goes to that tab.
        for _ in 0..<2 {
            press("aere.device.0.tab.1", in: window)
            let isOpen = await waitUntil { self.mine.items.values.count { $0.url?.host == "loaf2.example" && $0.section == .today && $0.spaceID == home.id } == 1 }
            XCTAssertTrue(isOpen)
        }
        XCTAssertEqual(mine.items.count, before + 1)

        // What is closed there goes from the list, and nothing here.
        other.open([("Loaf 1", "loaf1")])
        other.sync()
        let isShorter = await waitUntil { sidebar.devicesSection.devices.first?.tabs.count == 1 }
        XCTAssertTrue(isShorter)
        XCTAssertEqual(mine.items.count, before + 1)

        press("aere.settings.sync.tabs", in: settings)
        let isGone = await waitUntil { sidebar.devicesSection.devices.isEmpty }
        XCTAssertTrue(isGone)
        press("aere.settings.sync.tabs", in: settings)
        let isBack = await waitUntil { sidebar.devicesSection.devices.count == 1 }
        XCTAssertTrue(isBack)
    }

    func testWhatIsInTheWayIsSaidOnThePage() async throws {
        let (window, _) = try await launch()
        let settings = openSync()
        try await turnOnFirst(settings)
        try center.transportProblem(.storageFull)
        settings.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(text("aere.settings.sync.trouble", in: settings), "Sync is paused. Changes are safe on this Mac.")
        try shoot("storage-full", settings)
        try center.transportProblem(.otherAccount)
        press("aere.settings.sync.troubleButton", in: settings)
        assertFits(try await card("aere.sync.accountCard", in: window))
        try shoot("other-account", window)
        press("aere.sync.accountCard.secondary", in: window)
        let isOff = await waitUntil { SyncCenter.shared?.isOn == false }
        XCTAssertTrue(isOff)
    }

    func testANewMacIsOfferedWhatIsInICloud() async throws {
        let (window, other) = try await launch()
        other.pin("Winter Soups", "soup")
        other.addSpace("Garden", with: [("Garden Planner", "garden")])
        other.sync()
        SyncSetup.shared.offerOnNewMac(in: try XCTUnwrap(app.currentBrowser))
        let offer = try await card("aere.sync.newMacCard", in: window)
        assertFits(offer)
        XCTAssertTrue(offer.messageLabel.stringValue.hasPrefix("2 Spaces and 2 pinned tabs are waiting in your iCloud"), offer.messageLabel.stringValue)
        try shoot("new-mac", window)
        press("aere.sync.newMacCard.primary", in: window)
        let isIn = await waitUntil { self.mine.visibleSpaces.map(\.name).sorted() == ["Garden", "Home"] }
        XCTAssertTrue(isIn, SyncSetup.shared.message ?? "no message")
    }

    /// (Learn Aere) Who picks the five quick moves on the last welcome page is asked after them, on their own window, and
    /// neither "See Them All" nor Open on the note after them takes the question away.
    func testTheOfferOnANewMacWaitsForTheFiveQuickMoves() async throws {
        for seesAll in [true, false] {
            let file = folder.appendingPathComponent("\(seesAll)/cloud.json")
            let other = OtherMac(PracticeCloud(file: file))
            other.pin("Winter Soups", "soup")
            other.addSpace("Garden", with: [("Garden Planner", "garden")])
            other.sync()
            let controller = try launchOnboarding(scene: "done", extraArguments: ["--sync-practice-cloud=\(file.deletingLastPathComponent().path)",
                                                                                 "--sync-mac-name=Mac mini"])
            settle(controller)
            let isOffered = await waitUntil { controller.rootView.cue.isShowing }
            XCTAssertTrue(isOffered)
            press("aere.cueCard.go", in: try onboardingWindow(controller))
            _ = try await completeExit(controller)
            let hasBegun = await waitUntil { self.app.browserControllers.contains { $0.workspace.isPractice && $0.cueCards.isShowing } }
            XCTAssertTrue(hasBegun)
            let practice = try XCTUnwrap(app.browserControllers.first { $0.workspace.isPractice })
            let home = try XCTUnwrap(app.browserControllers.first { !$0.workspace.isPractice })
            let window = try XCTUnwrap(home.window)
            // Long enough for a card that doesn't wait: the pretend iCloud answers at once.
            _ = await (try center).look()
            XCTAssertNil(home.rootView.overlay, "Not behind the practice window")

            // "See Them All" is on the last card; the walk listens for it on every one.
            if seesAll { practice.cueCards.onOther?() } else { press("aere.cueCard.close", in: try XCTUnwrap(practice.window)) }
            let isOver = await waitUntil { !self.app.browserControllers.contains { $0.workspace.isPractice } }
            XCTAssertTrue(isOver)
            if !seesAll {
                _ = await (try center).look()
                XCTAssertNil(home.rootView.overlay, "Not next to the note about Learn Aere")
                press("aere.learnReminder.open", in: window)
            }
            XCTAssertTrue(home.isShowingLearn)
            assertFits(try await card("aere.sync.newMacCard", in: window))
            try shoot(seesAll ? "new-mac-after-moves" : "new-mac-after-note", window)
            press("aere.sync.newMacCard.primary", in: window)
            let isIn = await waitUntil { self.mine.visibleSpaces.contains { $0.name == "Garden" } }
            XCTAssertTrue(isIn, SyncSetup.shared.message ?? "no message")
        }
    }
}

/// Another Mac of the same person, as small as it gets: a ledger and a list of things, without an app around it.
@MainActor
private final class OtherMac {
    let cloud: PracticeCloud
    private let id = UUID().uuidString
    private var ledger: SyncLedger
    private var entities: [SyncEntity]
    private var tag = 0
    private let parts = Set(SyncPart.allCases)
    private let profile = UUID().uuidString, home = UUID().uuidString

    init(_ cloud: PracticeCloud) {
        self.cloud = cloud
        ledger = SyncLedger(mac: id)
        entities = []
    }

    private var macName: String { SyncKind.mac.recordName(id) }
    var isRemoved: Bool { ledger.records[macName]?.payload["removed"] == "1" }
    func title(of page: String) -> String? { entities.first { $0["url"] == "https://\(page).example/" }.map { $0["title"] ?? "" } }

    /// The Space things go to: the one that came from the other side, or an own one.
    private func homeSpace() -> String {
        if let space = entities.first(where: { $0.kind == .space }) { return space.id }
        entities.append(SyncEntity(kind: .profile, id: profile, fields: ["name": "Personal"], list: "profile"))
        entities.append(SyncEntity(kind: .space, id: home, fields: ["name": "Home", "profile": profile, "theme": "paper", "color": nil, "icon": nil], list: "space"))
        return home
    }

    func pin(_ title: String, _ page: String, in space: String? = nil) {
        let space = space ?? homeSpace()
        entities.append(SyncEntity(kind: .item, id: UUID().uuidString,
                                   fields: ["type": "tab", "section": "pinned", "space": space, "profile": nil, "parent": nil,
                                            "url": "https://\(page).example/", "title": title, "name": nil], list: "pinned|\(space)|"))
    }

    var hasSpace: Bool { entities.contains { $0.kind == .space } }

    /// What is open there, in the first Space.
    func open(_ tabs: [(String, String)]) {
        let space = SyncKind.space.recordName(homeSpace())
        let pieces = SyncTabFields.pack(tabs.compactMap { SyncTab(address: "https://\($1).example/", title: $0, space: ledger.syncID(ofSpace: homeSpace())) })
        XCTAssertNotNil(ledger.records[space])
        ledger.write(macName, [SyncTabFields.kind: SyncDeviceKind.laptop.rawValue, SyncTabFields.tabs[0]: pieces[0],
                               "seen": String(Int64(Date().timeIntervalSince1970 * 1000))], now: Date())
    }

    func addSpace(_ name: String, with tabs: [(String, String)]) {
        _ = homeSpace()
        let space = UUID().uuidString
        let profile = entities.first { $0.kind == .profile }!.id
        entities.append(SyncEntity(kind: .space, id: space, fields: ["name": name, "profile": profile, "theme": "paper", "color": nil, "icon": nil], list: "space"))
        for (title, page) in tabs { pin(title, page, in: space) }
    }

    func deleteSpace(_ name: String) {
        guard let space = entities.first(where: { $0.kind == .space && $0["name"] == name })?.id else { return }
        entities.removeAll { $0.id == space || $0["space"] == space }
    }

    /// Notes what changed here, takes in what came, sends what waits.
    func sync() {
        ledger.observe(entities, parts: parts, now: Date())
        if ledger.records[macName] == nil {
            ledger.write(macName, ["name": "MacBook Pro", "seen": String(Int64(Date().timeIntervalSince1970 * 1000))], now: Date())
        }
        let news = cloud.changes(since: tag)
        tag = news.tag
        for record in news.records { ledger.merge(name: record.name, payload: record.payload, server: record.server) }
        ledger.settle(now: Date())
        let plan = ledger.plan(parts)
        for put in plan.puts {
            if let index = entities.firstIndex(where: { $0.kind == put.kind && $0.id == put.id }) { entities[index] = put } else { entities.append(put) }
        }
        for removal in plan.removals { entities.removeAll { $0.kind == removal.kind && $0.id == removal.id } }
        for (list, ids) in plan.lists {
            let listed = ids.compactMap { id in entities.first { $0.list == list && $0.id == id } }
            entities.removeAll { entity in listed.contains { $0.kind == entity.kind && $0.id == entity.id } }
            entities += listed
        }
        ledger.didApply(entities, parts: parts)
        for name in ledger.waiting {
            guard let record = ledger.records[name] else { continue }
            if case .saved(let saved) = cloud.save(SyncCloudRecord(name: name, payload: record.payload, server: record.server)) {
                ledger.didSave(name: name, sent: record.payload, server: saved.server)
            }
        }
    }
}

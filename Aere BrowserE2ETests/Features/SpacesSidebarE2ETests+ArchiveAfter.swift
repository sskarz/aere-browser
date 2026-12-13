@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (2026-12-13) Settings ▸ Browsing ▸ "Archive Today tabs after": 12 hours (default), 1 day, 1 week, 1 month, Never.
/// The archive sweep reads the choice; a shorter time never archives open tabs at once (their clock restarts at the
/// change); Never never archives; pinned tabs never archive; the choice survives a relaunch.
@MainActor
extension SpacesSidebarE2ETests {
    private func archiveSettingsWindow() throws -> NSWindow {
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

    private func archivePickerTitle(in window: NSWindow) -> String? {
        (driver.findView(identifier: "aere.settings.archiveTodayAfter", in: window) as? ScribbleNSButton)?.title
    }

    /// A Today (or pinned) tab that is not loaded, last used `idle` seconds before `now`.
    private func idleTab(_ path: String, idle: TimeInterval, now: Date, pinned: Bool = false) throws -> SidebarItem {
        let workspace = try workspace
        let browser = try browser
        let item = workspace.openTab(url: fixtureURL(path), in: browser.currentSpace, load: false)
        if pinned { workspace.pin(item.id) }
        item.lastActiveAt = now.addingTimeInterval(-idle)
        return item
    }

    func testArchiveTodayTabsAfterSettingDrivesTheSweepWithoutMassArchiving() async throws {
        let storage = UUID()
        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        var workspace = try workspace
        XCTAssertEqual(AereSettings.shared.todayArchiveAfter, .twelveHours)
        XCTAssertEqual(workspace.archiveThreshold, 12 * 3600, "Default: 12 hours, as before")
        XCTAssertNil(workspace.archiveClockStart)

        var settingsWindow = try archiveSettingsWindow()
        defer { settingsWindow.orderOut(nil) }
        XCTAssertEqual(pickerItems("aere.settings.archiveTodayAfter", in: settingsWindow),
                       ["twelveHours", "oneDay", "oneWeek", "oneMonth", "never"].map { "aere.settings.archiveTodayAfter.\($0)" })
        XCTAssertEqual(archivePickerTitle(in: settingsWindow), "12 hours  ▾")
        var labels: [String] = []
        func walk(_ view: NSView) {
            if let field = view as? NSTextField { labels.append(field.stringValue) }
            view.subviews.forEach(walk)
        }
        settingsWindow.contentView.map(walk)
        XCTAssertTrue(labels.contains("Archive Today tabs after"), "The row's plain label")

        let now = Date()
        let thirteenHours = try idleTab("/page-a", idle: 13 * 3600, now: now)
        let twoDays = try idleTab("/page-b", idle: 2 * 86400, now: now)
        let pinnedOld = try idleTab("/page-c", idle: 40 * 86400, now: now, pinned: true)
        XCTAssertEqual(pinnedOld.section, .pinned)

        // Never: nothing archives, however old.
        try choose("aere.settings.archiveTodayAfter.never", inPicker: "aere.settings.archiveTodayAfter", in: settingsWindow)
        XCTAssertEqual(AereSettings.shared.todayArchiveAfter, .never)
        XCTAssertEqual(workspace.archiveThreshold, 0, "Never turns the sweep off")
        XCTAssertEqual(archivePickerTitle(in: settingsWindow), "Never  ▾")
        workspace.archiveSweep(now: now.addingTimeInterval(365 * 86400))
        XCTAssertNotNil(workspace.items[thirteenHours.id])
        XCTAssertNotNil(workspace.items[twoDays.id])

        // Never → 1 day is shorter: open tabs count the day from the change, so nothing goes at once.
        try choose("aere.settings.archiveTodayAfter.oneDay", inPicker: "aere.settings.archiveTodayAfter", in: settingsWindow)
        XCTAssertEqual(workspace.archiveThreshold, 86400)
        let clockStart = try XCTUnwrap(workspace.archiveClockStart, "Shortening stores when it happened")
        XCTAssertLessThan(abs(clockStart.timeIntervalSinceNow), 60)
        workspace.archiveSweep(now: Date())
        XCTAssertNotNil(workspace.items[twoDays.id], "A 2-day-old tab isn't archived the moment the time is shortened")
        XCTAssertNotNil(workspace.items[thirteenHours.id])
        workspace.archiveSweep(now: clockStart.addingTimeInterval(86400 - 3600))
        XCTAssertNotNil(workspace.items[twoDays.id], "…nor an hour before a day has passed since the change")
        workspace.archiveSweep(now: clockStart.addingTimeInterval(86400 + 60))
        XCTAssertNil(workspace.items[twoDays.id], "A day after the change it is archived")
        XCTAssertNil(workspace.items[thirteenHours.id])
        XCTAssertNotNil(workspace.items[pinnedOld.id], "Pinned tabs never archive")
        let archived = await workspace.archivedTabs(for: try browser.currentSpace.profileID).map(\.id)
        XCTAssertTrue(Set([twoDays.id, thirteenHours.id]).isSubset(of: Set(archived)), "Archived, restorable from the drawer")

        // A tab used after the change counts from its own last use; a longer time (1 month) keeps it longer.
        let recent = try idleTab("/page-a?recent", idle: 0, now: clockStart.addingTimeInterval(3600))
        try choose("aere.settings.archiveTodayAfter.oneMonth", inPicker: "aere.settings.archiveTodayAfter", in: settingsWindow)
        XCTAssertEqual(workspace.archiveThreshold, 30 * 86400)
        XCTAssertEqual(workspace.archiveClockStart, clockStart, "Lengthening doesn't move the clock start")
        workspace.archiveSweep(now: recent.lastActiveAt.addingTimeInterval(2 * 86400))
        XCTAssertNotNil(workspace.items[recent.id], "Two days idle under 1 month stays")
        workspace.archiveSweep(now: recent.lastActiveAt.addingTimeInterval(30 * 86400 + 60))
        XCTAssertNil(workspace.items[recent.id], "…and goes after a month")

        // The choice and its clock survive a relaunch.
        settingsWindow.orderOut(nil)
        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        workspace = try self.workspace
        XCTAssertEqual(AereSettings.shared.todayArchiveAfter, .oneMonth)
        XCTAssertEqual(workspace.archiveThreshold, 30 * 86400)
        XCTAssertEqual(workspace.archiveClockStart.map { $0.timeIntervalSinceReferenceDate.rounded() },
                       clockStart.timeIntervalSinceReferenceDate.rounded())
        settingsWindow = try archiveSettingsWindow()
        XCTAssertEqual(archivePickerTitle(in: settingsWindow), "1 month  ▾")

        // A test's --archive-threshold-seconds shortens only the default choice.
        settingsWindow.orderOut(nil)
        relaunchSession(storageID: storage, arguments: ["--archive-threshold-seconds=2"])
        XCTAssertEqual(try self.workspace.archiveThreshold, 30 * 86400, "1 month stays 1 month")
        AereSettings.shared.setTodayArchiveAfter(.twelveHours)
        XCTAssertEqual(try self.workspace.archiveThreshold, 2, "The default choice uses the launch's value")
        XCTAssertNil(AereSettings.shared.defaults.string(forKey: AereSettings.todayArchiveAfterKey), "The default isn't stored")

        // A hand-edited unknown value is the default; a private window's workspace never archives.
        AereSettings.shared.defaults.set("fortnight", forKey: AereSettings.todayArchiveAfterKey)
        XCTAssertEqual(AereSettings.shared.todayArchiveAfter, .twelveHours)
        let incognito = AereAppController.shared.openIncognitoWindow()
        XCTAssertEqual(incognito.workspace.archiveThreshold, 0)
        incognito.workspace.setArchiveClock(threshold: 60, clockStart: nil)
        XCTAssertEqual(incognito.workspace.archiveThreshold, 0, "Private windows never archive")
        incognito.window?.close()
        XCTAssertFalse(NSApp.isActive)
    }
}

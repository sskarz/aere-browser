@testable import Aere_Browser
import AppKit
import XCTest

/// (Settings redesign, docs/design/settings-redesign) The picture on top of a page, search and the back button.
///
/// User story: I open Settings ▸ Tabs & Spaces. A small moving picture shows what archiving does; I point at "Put unused tabs
/// to sleep" and it shows that instead, without the rows moving. I pause it. With Reduce Motion on it is a still picture. I
/// type "cookies" in the search field, press the match, and its row is lit up on its page; Back returns me to where I was.
extension SettingsTabsE2ETests {
    private func open(_ tab: String, dark: Bool = false, arguments: [String] = []) -> (NSWindow, AereSettingsTabsView) {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", dark ? "Dark" : "Light"] + arguments)
        let controller = AereAppController.shared.showSettings()
        controller.window?.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        controller.tabsView.select(tab, animated: false)
        controller.tabsView.layoutSubtreeIfNeeded()
        return (controller.window!, controller.tabsView)
    }

    private func row(_ id: String, in view: AereSettingsTabsView) throws -> SettingsRowView {
        try XCTUnwrap(view.currentPage?.settingsRows.first { $0.rowID == "aere.settings.\(id)" } as? SettingsRowView, id)
    }

    /// Every tutorial is some row's, has its words in full in the panel's fixed height, moves, and has a finished still picture.
    func testEveryPictureHasARowAndItsWordsFit() throws {
        for dark in [false, true] {
            let (window, view) = open("general", dark: dark)
            var shown: Set<SettingsTutorial> = [], marks: [String] = []
            for section in AereSettingsTabsView.pages {
                view.select(section.id, animated: false)
                view.layoutSubtreeIfNeeded()
                let rows = try XCTUnwrap(view.currentPage).settingsRows.compactMap { $0 as? SettingsRowView }.filter { $0.tutorial != nil }
                XCTAssertEqual(view.picture.isHidden, rows.isEmpty, "\(section.id): a panel only where there is a picture")
                if let first = rows.first { XCTAssertEqual(view.picture.tutorial, first.tutorial, "\(section.id) starts with its first picture") }
                let area = view.scrollerFrame
                marks += rows.compactMap { $0.playButton?.accessibilityIdentifier() }
                for row in rows {
                    let tutorial = try XCTUnwrap(row.tutorial)
                    row.point()
                    view.layoutSubtreeIfNeeded()
                    XCTAssertEqual(view.picture.tutorial, tutorial)
                    XCTAssertEqual(view.picture.frame.height, SettingsPicturePanel.height)
                    XCTAssertEqual(view.scrollerFrame, area, "\(tutorial): the rows don't move")
                    XCTAssertLessThanOrEqual(view.picture.titleLabel.frame.maxY, SettingsPicturePanel.height - 6, "\(tutorial): its name fits")
                    XCTAssertEqual(layoutProblems(in: view.picture), [], "\(tutorial)")
                    XCTAssertTrue(view.picture.stage.isPlaying, "\(tutorial) moves")
                    XCTAssertEqual(rows.filter { $0.playButton?.isShowing == true }.count, 1, "One play mark is filled")
                    XCTAssertTrue(row.playButton?.isShowing == true && row.isMarked)
                    if shown.insert(tutorial).inserted { try savePicture(tutorial, dark: dark) }
                }
            }
            XCTAssertEqual(Set(marks).count, marks.count, "Every play mark has an id of its own")
            XCTAssertEqual(shown, Set(SettingsTutorial.allCases), "Every picture is somewhere")
            window.orderOut(nil)
        }
    }

    /// The still picture and four moments of the loop, side by side, for looking at.
    private func savePicture(_ tutorial: SettingsTutorial, dark: Bool) throws {
        let size = PictureKit.size, scale: CGFloat = 2, moments: [Double?] = [nil, 0.12, 0.3, 0.5, 0.7]
        let context = try XCTUnwrap(CGContext(data: nil, width: Int(size.width * scale) * moments.count, height: Int(size.height * scale), bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        for (index, moment) in moments.enumerated() {
            let root = CALayer(), picture = PictureKit.picture(tutorial, dark: dark, scale: scale)
            root.frame = CGRect(origin: .zero, size: size)
            root.isGeometryFlipped = true
            root.backgroundColor = AereTheme.Swatch.pictureStage.cgColor(dark: dark)
            root.addSublayer(picture)
            if let moment { picture.freeze(at: moment) }
            context.saveGState()
            context.translateBy(x: CGFloat(index) * size.width, y: 0)
            context.clip(to: CGRect(origin: .zero, size: size))
            root.render(in: context)
            context.restoreGState()
        }
        let image = try XCTUnwrap(context.makeImage())
        try FileManager.default.createDirectory(at: Self.snapshotDirectory, withIntermediateDirectories: true)
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
            .write(to: Self.snapshotDirectory.appendingPathComponent("picture-\(tutorial.rawValue)-\(dark ? "dark" : "light").png"))
    }

    func testThePictureFollowsThePointerAndTheKeyboard() async throws {
        let (window, view) = open("tabs")
        defer { window.orderOut(nil) }
        XCTAssertEqual(view.picture.tutorial, .archive)
        let sleep = try row("tabSleep", in: view), reading = try row("readingListRemoveAfterReadingToggle", in: view)
        let entered = try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
                                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        // Crossing a row on the way to another changes nothing; resting on it does.
        sleep.mouseEntered(with: entered)
        sleep.mouseExited(with: entered)
        try await Task.sleep(for: .seconds(SettingsRowView.pointDelay * 2))
        XCTAssertEqual(view.picture.tutorial, .archive)
        sleep.mouseEntered(with: entered)
        let followed = await waitUntil { view.picture.tutorial == .tabSleep }
        XCTAssertTrue(followed, "The picture follows the pointer")
        // A row without a picture leaves it alone.
        reading.point()
        XCTAssertEqual(view.picture.tutorial, .tabSleep)
        // The keyboard on a row's control does the same.
        let flight = try XCTUnwrap(driver.findView(identifier: "aere.settings.flightPathsButton", in: window))
        XCTAssertTrue(window.makeFirstResponder(flight))
        let byKeyboard = await waitUntil { view.picture.tutorial == .flightPaths }
        XCTAssertTrue(byKeyboard, "The picture follows the keyboard")
        // And the play mark.
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.play.archiveTodayAfter", in: window))
        XCTAssertEqual(view.picture.tutorial, .archive)
        XCTAssertEqual(view.picture.accessibilityValue() as? String, SettingsTutorial.archive.title)
    }

    func testThePictureStopsWhenPausedHiddenClosedOrMotionIsReduced() throws {
        let (window, view) = open("tabs")
        let stage = view.picture.stage
        XCTAssertTrue(stage.isPlaying)
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.picture.pause", in: window))
        XCTAssertFalse(stage.isPlaying, "Paused by hand")
        XCTAssertEqual(view.picture.pauseButton.accessibilityLabel(), "Play the picture")
        // Another row's picture stays paused too, until play is pressed.
        try row("tabSleep", in: view).point()
        XCTAssertFalse(stage.isPlaying)
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.picture.pause", in: window))
        XCTAssertTrue(stage.isPlaying)

        view.select("passwords", animated: false)
        XCTAssertTrue(view.picture.isHidden)
        XCTAssertFalse(stage.picture?.isMoving ?? false, "A page without a picture runs none")
        view.select("media", animated: false)
        XCTAssertTrue(stage.isPlaying)
        window.close()
        XCTAssertFalse(stage.picture?.isMoving ?? true, "A closed window runs none")
        _ = AereAppController.shared.showSettings()
        XCTAssertTrue(stage.isPlaying, "Shown again, it plays again")

        AereSettings.shared.setAlwaysReduceMotion(true)
        XCTAssertFalse(stage.picture?.isMoving ?? true, "Reduce Motion: a still picture")
        XCTAssertTrue(view.picture.pauseButton.isHidden, "with nothing to pause")
        XCTAssertNotNil(stage.picture)
        AereSettings.shared.setAlwaysReduceMotion(false)
        XCTAssertTrue(stage.isPlaying)
        window.orderOut(nil)
    }

    func testSearchFindsASettingOpensItsPageAndBackReturns() throws {
        let (window, view) = open("general")
        defer { window.orderOut(nil) }
        func search(_ text: String) {
            view.searchField.stringValue = text
            NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: view.searchField)
            view.layoutSubtreeIfNeeded()
        }
        func note() -> NSView? { driver.findView(identifier: "aere.settings.searchNote", in: window) }
        search("cookie")
        XCTAssertEqual(view.searchHits.map(\.rowID), ["aere.settings.cookieBannersToggle"])
        XCTAssertEqual(layoutProblems(in: view), [])
        saveSnapshot(of: view, "settings-search-light")
        view.searchHits.first?.performClick(nil)
        XCTAssertEqual(view.selectedPageID, "privacy")
        XCTAssertTrue(try row("cookieBannersToggle", in: view).isMarked, "Its row is lit up")
        XCTAssertEqual(view.picture.tutorial, .cookieBanners)

        // By what a picture says, a keyword, a shortcut, an agent setting; on a page with several, the row scrolls into sight.
        for (query, page) in [("sleep", "tabs"), ("Close Tab", "shortcuts"), ("marked tabs", "agents"), ("Extensions", "websites")] {
            search(query)
            XCTAssertTrue(view.searchHits.contains { $0.pageID == page }, "\(query): \(view.searchHits.map(\.rowID))")
        }
        search("zzzz")
        XCTAssertEqual(view.searchHits.count, 0)
        XCTAssertEqual(note()?.isHidden, false, "It says that nothing matches")
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.search.clear", in: window))
        XCTAssertEqual(view.searchField.stringValue, "")
        XCTAssertEqual(note()?.isHidden, true)
        XCTAssertFalse(view.tabButtons[0].isHiddenOrHasHiddenAncestor, "The sections are back")

        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.back", in: window))
        XCTAssertEqual(view.selectedPageID, "general", "Back to where I was")
        XCTAssertFalse(try XCTUnwrap(driver.findView(identifier: "aere.settings.back", in: window) as? NSButton).isEnabled, "Nothing before that")
        // All Websites opens from its section and keeps it chosen.
        view.select("websites", animated: false)
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.allWebsitesButton", in: window))
        view.finishTransition()
        XCTAssertEqual(view.selectedPageID, "websiteList")
        XCTAssertEqual(view.selectedTabButton?.accessibilityIdentifier(), "aere.settings.tab.websites")
        XCTAssertEqual(AereSettings.shared.selectedSettingsTab, "websites")
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.back", in: window))
        view.finishTransition()
        XCTAssertEqual(view.selectedPageID, "websites")
    }
}

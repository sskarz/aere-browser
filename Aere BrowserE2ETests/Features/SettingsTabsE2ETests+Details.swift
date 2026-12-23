@testable import Aere_Browser
import AppKit
import XCTest

/// (Settings redesign) The small things of the Settings window: what scrolls into sight, what VoiceOver says, what search
/// finds, and what happens when something changes while a page is up.
extension SettingsTabsE2ETests {
    private func openDetails(_ tab: String, size: NSSize? = nil) -> (window: NSWindow, view: AereSettingsTabsView) {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let controller = AereAppController.shared.showSettings()
        if let size { controller.window?.setContentSize(size) }
        controller.tabsView.select(tab, animated: false)
        controller.tabsView.layoutSubtreeIfNeeded()
        return (controller.window!, controller.tabsView)
    }

    private func type(_ text: String, in view: AereSettingsTabsView) {
        view.searchField.stringValue = text
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: view.searchField)
        view.layoutSubtreeIfNeeded()
    }

    private func descendants<Kind: NSView>(_ kind: Kind.Type, of view: NSView) -> [Kind] {
        view.subviews.flatMap { ((($0 as? Kind).map { [$0] }) ?? []) + descendants(kind, of: $0) }
    }

    /// Edit fills in the form under the list, and what's wrong shows under that: both come into sight, in the smallest window.
    func testEditingASearchKeywordBringsTheFormAndItsMessageIntoSight() async throws {
        let (window, view) = openDetails("search", size: AereSettingsTabsView.minimumSize)
        defer { window.orderOut(nil) }
        let editor = try XCTUnwrap((view.currentPage as? AereSettingsPaneView)?.siteSearch)
        let scroller = try XCTUnwrap(view.currentPageScroller)
        func isInSight(_ shown: NSView) -> Bool {
            let frame = scroller.contentView.convert(shown.bounds, from: shown)
            return !shown.isHidden && scroller.contentView.bounds.insetBy(dx: -1, dy: -1).contains(frame)
        }
        func scrollUp() { view.currentPage?.scroll(.zero) }
        XCTAssertFalse(isInSight(editor.urlBox), "The form starts out of sight")
        XCTAssertTrue(driver.pressElement(identifier: "aere.siteSearchEditor.edit.yt", in: window))
        let formShows = await waitUntil { isInSight(editor.keywordBox) && isInSight(editor.urlBox) && isInSight(editor.saveButton) }
        XCTAssertTrue(formShows, "Edit brings the form into sight")

        editor.nameBox.field.stringValue = "Changed"
        scrollUp()
        XCTAssertTrue(driver.pressElement(identifier: "aere.siteSearchEditor.edit.gh", in: window))
        XCTAssertEqual(editor.banner.message, "Save or cancel your changes first.")
        let warningShows = await waitUntil { isInSight(editor.banner) }
        XCTAssertTrue(warningShows, "and so does the reason another one can't be edited yet")

        editor.keywordBox.field.stringValue = "a b"
        scrollUp()
        XCTAssertTrue(driver.pressElement(identifier: "aere.siteSearchEditor.save", in: window))
        let problemShows = await waitUntil { isInSight(editor.banner) }
        XCTAssertTrue(problemShows, "and what is wrong with it")

        // The keyboard in a text field out of sight brings that into sight too.
        XCTAssertTrue(driver.pressElement(identifier: "aere.siteSearchEditor.cancel", in: window))
        window.makeFirstResponder(nil)
        scrollUp()
        window.makeFirstResponder(editor.urlBox.field)
        let fieldShows = await waitUntil { isInSight(editor.urlBox) }
        XCTAssertTrue(fieldShows)
    }

    /// VoiceOver says what a menu is for, then what is chosen in it, in the words on screen.
    func testEveryMenuSaysItsNameAndWhatIsChosen() throws {
        let (window, view) = openDetails("general")
        defer { window.orderOut(nil) }
        var count = 0
        func check(_ menu: ScribbleMenuButton, _ page: String) {
            let shown = menu.title.trimmingCharacters(in: CharacterSet(charactersIn: " ▾")), id = menu.button.accessibilityIdentifier()
            XCTAssertEqual(menu.button.accessibilityValue() as? String, shown, "\(page) \(id): its value")
            XCTAssertFalse([shown, "", nil].contains(menu.button.accessibilityLabel()), "\(page) \(id): a name of its own")
            count += 1
        }
        for section in AereSettingsTabsView.pages {
            view.select(section.id, animated: false)
            (view.currentPage as? AgentsSettingsPageView)?.setShowsMore(true)
            for menu in descendants(ScribbleMenuButton.self, of: try XCTUnwrap(view.currentPage)) where menu.button.look == .popUp { check(menu, section.id) }
        }
        XCTAssertGreaterThanOrEqual(count, 8)
        // And after another choice.
        view.select("agents", animated: false)
        let agents = try XCTUnwrap(view.currentPage as? AgentsSettingsPageView)
        let act = try XCTUnwrap(agents.sites.addLevel.menuProvider?().items.first { $0.title == "Read and act" })
        _ = act.target?.perform(act.action, with: act)
        XCTAssertEqual(agents.sites.addLevel.title, "Read and act")
        check(agents.sites.addLevel, "agents")
        agents.setShowsMore(false)
    }

    /// A button in a row is as wide as its words after they change.
    func testTheSitesButtonFitsItsWordsAfterTheyChange() throws {
        let (window, view) = openDetails("agents")
        defer { window.orderOut(nil) }
        let agents = try XCTUnwrap(view.currentPage as? AgentsSettingsPageView), button = try XCTUnwrap(agents.browse.sitesButton)
        for (count, shown) in [(0, false), (1234, false), (1, false), (1, true)] {
            agents.browse.update(count: count, shown: shown)
            view.layoutSubtreeIfNeeded()
            XCTAssertEqual(button.frame.width, button.intrinsicContentSize.width, accuracy: 0.5, "“\(button.title)” fits")
        }
    }

    /// Words in any order, headings, keywords and the agents' own lists; everything that matches is listed.
    func testSearchFindsWordsInAnyOrderHeadingsKeywordsAndAgentServices() throws {
        let (window, view) = openDetails("general")
        defer { window.orderOut(nil) }
        for (query, page) in [("password breach", "passwords"), ("breaches passwords", "passwords"), ("passkey", "passwords"),
                              ("security key", "passwords"), ("API key", "agents"), ("OpenRouter", "agents"), ("ChatGPT", "agents"), ("Codex", "agents"), ("your own keys", "agents"), ("youtube", "search"),
                              ("search keywords", "search"), ("backups", "general"), ("stay safe", "privacy")] {
            type(query, in: view)
            XCTAssertTrue(view.searchHits.contains { $0.pageID == page }, "\(query): \(view.searchHits.map(\.rowID))")
            XCTAssertEqual(layoutProblems(in: view), [], query)
        }
        // Each match opens its page, with what it found in sight.
        for (query, id) in [("OpenRouter", "agents"), ("youtube", "search")] {
            type(query, in: view)
            let hit = try XCTUnwrap(view.searchHits.first { $0.pageID == id }, query)
            hit.performClick(nil)
            view.finishTransition()
            XCTAssertEqual(view.selectedPageID, id)
            let found = try XCTUnwrap(view.currentPage?.settingsRows.first { $0.rowID == hit.rowID }, query)
            XCTAssertFalse(found.visibleRect.isEmpty, "\(query): in sight")
        }
        type("tab", in: view)
        let matches = AereSettingsTabsView.pages.flatMap { view.page($0.id)?.settingsRows ?? [] }.filter { $0.name.localizedStandardContains("tab") }
        XCTAssertGreaterThan(matches.count, 12)
        XCTAssertTrue(Set(matches.map(\.rowID)).isSubset(of: Set(view.searchHits.map(\.rowID))), "None is left out")
    }

    /// Opened again, or at a page by a link elsewhere in Aere, Settings shows its sections and not an old search.
    func testOpeningSettingsClearsAnOldSearch() throws {
        let (window, view) = openDetails("general")
        type("cookie", in: view)
        AereAppController.shared.aiService.performNoticeAction(for: .turnedOff)
        XCTAssertEqual(view.searchField.stringValue, "", "A link to a page clears it")
        XCTAssertFalse(view.tabButtons[0].isHiddenOrHasHiddenAncestor)
        type("cookie", in: view)
        window.close()
        _ = AereAppController.shared.showSettings()
        XCTAssertEqual(view.searchField.stringValue, "", "and so does opening it again")
        window.orderOut(nil)
    }

    /// macOS's own Reduce Motion, turned on while the picture plays, stops it. (The test can't change the Mac's setting: it
    /// answers for it, then sends what macOS sends.)
    func testThePictureStopsWhenTheMacReducesMotion() async throws {
        let (window, view) = openDetails("tabs")
        defer { window.orderOut(nil) }
        XCTAssertTrue(view.picture.stage.isPlaying)
        let real = AereTheme.systemReducesMotion
        defer { AereTheme.systemReducesMotion = real }
        func set(_ on: Bool) {
            AereTheme.systemReducesMotion = { on }
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: NSWorkspace.shared)
        }
        set(true)
        let stopped = await waitUntil { !view.picture.stage.isPlaying && view.picture.pauseButton.isHidden }
        XCTAssertTrue(stopped, "A still picture, with nothing to pause")
        set(false)
        let plays = await waitUntil { view.picture.stage.isPlaying && !view.picture.pauseButton.isHidden }
        XCTAssertTrue(plays)
    }

    /// The pointer rested on a row just as its page began to fade out: the new page keeps its own picture.
    func testARowOnThePageThatFadesOutDoesNotTakeThePicture() throws {
        let (window, view) = openDetails("tabs")
        defer { window.orderOut(nil) }
        let old = try XCTUnwrap(view.currentPage?.settingsRows.first { $0.rowID == "aere.settings.tabSleep" } as? SettingsRowView)
        AereSettingsTabsView.transitionDuration = 5
        defer { AereSettingsTabsView.transitionDuration = nil }
        view.select("privacy")
        XCTAssertTrue(view.isTransitioning)
        let shown = view.picture.tutorial
        XCTAssertNotEqual(shown, old.tutorial)
        old.point()
        XCTAssertEqual(view.picture.tutorial, shown)
        XCTAssertFalse(old.isMarked)
        view.finishTransition()
    }

    /// Tab goes on from the search field through the sections and the page's own controls, on every page.
    func testTabReachesEveryControlFromTheSearchField() throws {
        let (window, view) = openDetails("general")
        defer { window.orderOut(nil) }
        for page in ["general", "privacy", "search", "agents"] {
            view.select(page, animated: false)
            view.layoutSubtreeIfNeeded()
            let controls = descendants(ScribbleDrawnButton.self, of: try XCTUnwrap(view.currentPage)).filter { !$0.isHiddenOrHasHiddenAncestor }
            XCTAssertFalse(controls.isEmpty)
            // AppKit works the order out anew when Tab is pressed after views came or went.
            window.makeFirstResponder(view.searchField)
            window.selectNextKeyView(nil)
            func reached() -> Set<ObjectIdentifier> {
                var seen: Set<ObjectIdentifier> = [], next: NSView? = view.searchField
                while let current = next, seen.insert(ObjectIdentifier(current)).inserted { next = current.nextKeyView }
                return seen
            }
            XCTAssertTrue(reached().isSuperset(of: controls.map(ObjectIdentifier.init)), "\(page): Tab misses \(controls.filter { !reached().contains(ObjectIdentifier($0)) }.map { $0.accessibilityIdentifier() })")
            XCTAssertTrue(reached().isSuperset(of: view.tabButtons.map(ObjectIdentifier.init)), "\(page): the sections")
        }
    }

    /// The green button's size is kept like one dragged by hand.
    func testZoomingKeepsTheWindowSize() async throws {
        let (window, view) = openDetails("general")
        defer { window.orderOut(nil) }
        window.zoom(nil)
        let grew = await waitUntil { view.bounds.height > AereSettingsTabsView.defaultSize.height || view.bounds.width > AereSettingsTabsView.defaultSize.width }
        try XCTSkipUnless(grew, "This screen has no room to zoom")
        let kept = await waitUntil { AereSettings.shared.settingsWindowSize == view.bounds.size }
        XCTAssertTrue(kept, "\(String(describing: AereSettings.shared.settingsWindowSize)) for \(view.bounds.size)")
    }
}

@testable import Aere_Browser
import AppKit
import XCTest

/// Bug class: the name a person gave a tab (Rename Tab…) is lost, overruled by the page's title or by a shortened title, or
/// ends up on another tab. The real `Workspace`, `WindowTabs` and `TabTitleCenter`.
final class TabNameUnitTests: WindowTabsTestCase {
    private var names: TabTitleCenter { TabTitleCenter.center(for: workspace) }
    private func shown(_ id: UUID) -> String? { workspace.items[id]?.displayTitle }
    private func setPageTitle(_ title: String, of id: UUID) throws {
        try XCTUnwrap(workspace.items[id]?.tab).state.title = title
        names.sync()
    }

    func testANameWinsOverThePagesTitleUntilItIsTakenAway() throws {
        let tab = open(1), other = open(2)
        try setPageTitle("Inbox (3)", of: tab)
        names.setName("Mail", of: tab)
        XCTAssertEqual(shown(tab), "Mail")
        for title in ["Inbox (4)", "", "Sign in"] {
            try setPageTitle(title, of: tab)
            XCTAssertEqual(shown(tab), "Mail", "the page calls itself “\(title)”")
        }
        XCTAssertFalse(names.set(tab, to: .init(title: "Sign", source: "Sign in")), "Shortening titles leaves a name alone")
        XCTAssertFalse(names.set(tab, to: nil))
        XCTAssertEqual(shown(tab), "Mail")
        XCTAssertNil(names.name(of: other))
        names.setName(nil, of: tab)
        XCTAssertEqual(shown(tab), "Sign in")
        XCTAssertTrue(names.set(tab, to: .init(title: "Sign", source: "Sign in")))
        XCTAssertNil(names.name(of: tab), "A shortened title is no name")
    }

    func testTheNameComesBackWithTheTab() async throws {
        let closed = open(1), archived = open(2), pinned = open(3)
        workspace.pin(pinned)
        for (id, name) in [(closed, "One"), (archived, "Two"), (pinned, "Three")] {
            try setPageTitle("Page", of: id)
            names.setName(name, of: id)
        }
        // ⌘W and ⇧⌘T: a new tab of the same page, under its old name.
        window.tabs.close(closed)
        window.tabs.reopenClosed()
        await window.tabs.waitForReopens()
        let reopened = try XCTUnwrap(window.tabs.selectedItemID)
        XCTAssertEqual(shown(reopened), "One")
        // Archive Tab and ⇧⌘T.
        window.tabs.archive(archived)
        names.sync()
        XCTAssertEqual(names.name(of: archived), "Two", "Tabs put away shows it by its name")
        window.tabs.reopenClosed()
        await window.tabs.waitForReopens()
        names.sync()
        XCTAssertEqual(shown(archived), "Two")
        // Delete Tab on a pinned tab, and Undo.
        let deleted = try XCTUnwrap(window.tabs.delete(pinned))
        XCTAssertEqual(deleted.deletedMessage, "Deleted “Three”")
        names.sync()
        let isBack = await window.tabs.undoDelete(deleted)
        XCTAssertTrue(isBack)
        names.sync()
        XCTAssertEqual(shown(pinned), "Three")
        XCTAssertEqual(workspace.items[pinned]?.section, .pinned)
    }

    func testTheFileKeepsNamesApartFromShortenedTitles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let profile = UUID()
        let entries: [UUID: TabTitleFile.Entry] = [
            UUID(): .init(title: "Family 👨‍👩‍👧", source: "", named: true),  // joined emoji: kept in a name
            UUID(): .init(title: "Alpha", source: "Alpha - Site"),
        ]
        TabTitleFile.write(root: root, profile: profile, entries: entries)
        XCTAssertEqual(TabTitleFile.read(root: root, profile: profile), entries)
        for title in ["a\u{202E}b", "two\nlines", " padded", ""] {
            XCTAssertFalse(TabTitleFile.isUsable(.init(title: title, source: "", named: true)), title.debugDescription)
        }
        // As written before names existed.
        let old = #"{"version":1,"titles":{"\#(profile.uuidString)":{"title":"Alpha","source":"Alpha - Site"}}}"#
        try Data(old.utf8).write(to: TabTitleFile.url(root: root, profile: profile))
        XCTAssertEqual(TabTitleFile.read(root: root, profile: profile), [profile: .init(title: "Alpha", source: "Alpha - Site")])
    }

    func testALongNameIsCutNeverRefused() {
        XCTAssertEqual(TabTitleFile.tabName("  Mail\n "), Workspace.cleanedName("  Mail\n "))
        for typed in [String(repeating: "word ", count: 200), String(repeating: "👨‍👩‍👧", count: 400)] {
            let name = TabTitleFile.tabName(typed)
            XCTAssertGreaterThan(name.count, 150)
            XCTAssertTrue(typed.hasPrefix(name))
            XCTAssertTrue(TabTitleFile.isUsable(.init(title: name, source: "", named: true)), "It comes back from the file")
        }
    }
}

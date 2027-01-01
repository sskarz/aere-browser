@testable import Aere_Browser
import AppKit
import XCTest

/// (Managing things, docs/design/managing-things.md) The shared right-click menu and row keys, the rule that reads a menu,
/// and every entry of `ManagedItems` against the rule and the audit. That nothing in the source is missing from
/// `ManagedItems` is `tools/check-managed-items.sh`; the real menus are in `ManagedItemsE2ETests`.
@MainActor
final class ManagedItemsUnitTests: AereUnitTestCase {
    // MARK: The menu

    private func action(_ title: String) -> ItemMenu.Action { .init(title, "test.\(title)") {} }

    /// The titles from top to bottom, "-" for a separator.
    private func outline(_ menu: NSMenu?) -> [String] { menu?.items.map { $0.isSeparatorItem ? "-" : $0.title } ?? [] }

    func testMenuIsInTheStandardOrder() throws {
        // Given back to front.
        var menu = ItemMenu()
        menu.delete = [action("Delete All from This Site"), action("Delete…")]
        menu.close = action("Close")
        menu.rename = action("Rename…")
        menu.own = [.action(action("Pin")), .separator, .submenu(title: "Move to", identifier: "test.move", NSMenu())]
        menu.open = [action("Open"), action("Open in New Tab")]
        let built = try XCTUnwrap(menu.build())
        XCTAssertEqual(outline(built), ["Open", "Open in New Tab", "-", "Pin", "-", "Move to", "Rename…", "-", "Close",
                                        "Delete All from This Site", "Delete…"])
        XCTAssertEqual(ItemMenuRule.problems(in: built, needs: [.open, .rename, .close, .delete]), [])
    }

    func testMenuSeparatorsAreNeverLeadingTrailingOrDoubled() {
        let cases: [(ItemMenu, [String])] = [
            (ItemMenu(own: [.separator, .action(action("Pin")), .separator, .separator, .action(action("Copy")), .separator]),
             ["Pin", "-", "Copy"]),
            (ItemMenu(open: [action("Open")], own: [.separator, .separator]), ["Open"]),
            (ItemMenu(open: [action("Open")], own: [.separator], delete: [action("Delete…")]), ["Open", "-", "Delete…"]),
            (ItemMenu(delete: [action("Delete…")]), ["Delete…"]),
            (ItemMenu(close: action("Close")), ["Close"]),
            (ItemMenu(open: [action("Open")], rename: action("Rename…")), ["Open", "Rename…"]),
        ]
        for (menu, expected) in cases { XCTAssertEqual(outline(menu.build()), expected) }
        XCTAssertNil(ItemMenu().build(), "Nothing to show is no menu")
        XCTAssertNil(ItemMenu(own: [.separator]).build(), "A separator alone is no menu")
    }

    func testMenuItemsKeepTheirStateAndRun() throws {
        var ran: [String] = []
        let menu = try XCTUnwrap(ItemMenu(
            open: [.init("Open", "test.open", isEnabled: false) { ran.append("open") }],
            own: [.action(.init("Mute", "test.mute", isOn: true) { ran.append("mute") })],
            delete: [.init("Delete…", "test.delete") { ran.append("delete") }]
        ).build())
        XCTAssertFalse(menu.autoenablesItems, "AppKit would enable what was given disabled")
        let open = try XCTUnwrap(menu.item(withIdentifier: "test.open"))
        let mute = try XCTUnwrap(menu.item(withIdentifier: "test.mute"))
        XCTAssertFalse(open.isEnabled)
        XCTAssertEqual(open.state, .off)
        XCTAssertTrue(mute.isEnabled)
        XCTAssertEqual(mute.state, .on)
        for id in ["test.mute", "test.delete"] {
            menu.performActionForItem(at: menu.index(of: try XCTUnwrap(menu.item(withIdentifier: id))))
        }
        XCTAssertEqual(ran, ["mute", "delete"])
    }

    // MARK: The rule

    private func menu(_ titles: [String]) -> NSMenu {
        let menu = NSMenu()
        for title in titles {
            menu.addItem(title == "-" ? .separator() : NSMenuItem(title: title, action: nil, keyEquivalent: ""))
        }
        return menu
    }

    func testRuleNamesWhatIsWrongWithAMenu() {
        let all: Set<ItemMenuRule.Part> = [.open, .rename, .close, .delete]
        let cases: [([String], Set<ItemMenuRule.Part>, [String])] = [
            (["Open", "-", "Pin", "Rename…", "-", "Close Tab", "Delete…"], all, []),
            (["Show in Finder", "-", "Remove from List"], [.delete], []),
            (["Edit Space…", "Share Space…", "-", "Delete Space…"], [.rename, .delete], []),
            // Moving an item is not deleting it: these may come anywhere and don't count as a Delete.
            (["Remove from Favorites", "Pin", "-", "Close"], [.close], []),
            (["Remove from Split View", "Pin"], [.delete], ["has no delete"]),
            (["Unpin Note", "-", "Unload Note", "Delete Note"], [.close, .delete], []),
            ([], all, ["has no open", "has no rename", "has no close", "has no delete"]),
            (["Open", "-", "Delete", "Copy Link"], [.delete], ["“Copy Link” comes after Delete; Delete is last"]),
            (["Open", "-", "Close", "Rename…", "Delete"], [], ["Rename comes after “Close”"]),
            (["Open", "-", "Delete A", "Close", "Delete B"], [], ["Close comes after “Delete A”"]),
            (["Open", "Delete"], [], ["no separator before “Delete”"]),
            // A name that only starts like one of the words.
            (["Closest Match", "Opener"], [], []),
        ]
        for (titles, needs, expected) in cases {
            XCTAssertEqual(ItemMenuRule.problems(in: menu(titles), needs: needs), expected, "\(titles)")
        }
        // What isn't shown doesn't count.
        let hidden = menu(["Open", "-", "Delete"])
        hidden.items[2].isHidden = true
        XCTAssertEqual(ItemMenuRule.problems(in: hidden, needs: [.delete]), ["has no delete"])
    }

    // MARK: The keys

    private func key(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags = [], isRepeat: Bool = false) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
                                       context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: isRepeat,
                                       keyCode: code))
    }

    private func click(_ count: Int, _ modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                         windowNumber: 0, context: nil, eventNumber: 0, clickCount: count, pressure: 0))
    }

    private let backspace: UInt16 = 51, forwardDelete: UInt16 = 117, returnKey: UInt16 = 36, enter: UInt16 = 76
    private let down: UInt16 = 125, letterA: UInt16 = 0

    func testRowKeysDoWhatTheRowCanDo() throws {
        var ran: [String] = []
        let full = ItemRowKeys(open: { ran.append("open") }, rename: { ran.append("rename") }, delete: { ran.append("delete") })
        let nameless = ItemRowKeys(open: { ran.append("open") }, delete: { ran.append("delete") })
        let cases: [(ItemRowKeys, UInt16, NSEvent.ModifierFlags, String?)] = [
            (full, backspace, [], "delete"), (full, backspace, .command, "delete"), (full, forwardDelete, [], "delete"),
            // Arrow and keypad keys carry these flags by themselves; Caps Lock is no modifier here.
            (full, forwardDelete, .function, "delete"), (full, backspace, .capsLock, "delete"),
            (full, down, [.command, .function, .numericPad], "open"),
            (full, returnKey, [], "rename"), (full, enter, .numericPad, "rename"), (nameless, returnKey, [], "open"),
            (full, backspace, .option, nil), (full, backspace, [.command, .shift], nil), (full, returnKey, .command, nil),
            (full, down, [], nil), (full, down, [.command, .option], nil), (full, letterA, [], nil),
            (ItemRowKeys(), backspace, [], nil), (ItemRowKeys(), returnKey, [], nil), (ItemRowKeys(), down, .command, nil),
        ]
        for (keys, code, modifiers, expected) in cases {
            ran = []
            XCTAssertEqual(keys.handle(try key(code, modifiers)), expected != nil, "key \(code), \(modifiers)")
            XCTAssertEqual(ran, expected.map { [$0] } ?? [], "key \(code), \(modifiers)")
        }
    }

    func testAHeldKeyCountsOnce() throws {
        var deleted = 0
        let keys = ItemRowKeys(delete: { deleted += 1 })
        XCTAssertTrue(keys.handle(try key(backspace)))
        // Taken, so it doesn't beep or reach the list, but nothing more goes.
        XCTAssertTrue(keys.handle(try key(backspace, isRepeat: true)))
        XCTAssertEqual(deleted, 1)
    }

    func testADoubleClickRenames() throws {
        var renamed = 0
        let keys = ItemRowKeys(open: {}, rename: { renamed += 1 })
        XCTAssertTrue(keys.handleDoubleClick(try click(2)))
        XCTAssertEqual(renamed, 1)
        XCTAssertFalse(keys.handleDoubleClick(try click(1)))
        XCTAssertFalse(keys.handleDoubleClick(try click(3)), "A third click doesn't start it again")
        XCTAssertFalse(keys.handleDoubleClick(try click(2, .command)))
        XCTAssertFalse(ItemRowKeys(open: {}).handleDoubleClick(try click(2)), "Nothing to rename")
        XCTAssertEqual(renamed, 1)
    }

    // MARK: The registry

    /// Where nothing is lost by taking the item away, so it needs neither Undo nor a confirm. Adding one here is a decision:
    /// the reason is in its entry.
    private let nothingLost: Set<String> = [
        "Today tab", "Split View", "Paper Plane", "Fold", "Agent chat shown as a tab", "Agent at work", "Learn Aere",
        "Sign-in to a tool of a project", "Folder of a chat",
    ]

    func testEveryEntrySaysHowItIsManaged() {
        let names = ManagedItems.all.map(\.name)
        XCTAssertEqual(Set(names).count, names.count, "Two entries have the same name")
        for item in ManagedItems.all {
            let name = item.name
            let texts = [name, item.found, item.made, item.removed] + [item.opened, item.renamed, item.closed, item.noSource].compactMap { $0 }
            for text in texts { XCTAssertFalse(text.trimmingCharacters(in: .whitespaces).isEmpty, "\(name): an empty text") }
            XCTAssertEqual(item.sources.isEmpty, item.noSource != nil, "\(name): either sources, or why it has none")
            XCTAssertTrue(item.opened != nil || item.closed == nil, "\(name): it can be closed but not opened")
            switch item.removal {
            case .undo, .touchID: XCTAssertFalse(nothingLost.contains(name), name)
            case .confirm(let reason):
                XCTAssertFalse(reason.isEmpty, "\(name): a confirm needs the reason Undo is impossible")
                XCTAssertFalse(nothingLost.contains(name), name)
            case .nothingLost(let reason):
                XCTAssertFalse(reason.isEmpty, "\(name): why is nothing lost?")
                XCTAssertTrue(nothingLost.contains(name), "\(name): needs Undo or a confirm, or a place in the list above")
            }
        }
        XCTAssertTrue(nothingLost.isSubset(of: names), "Gone from ManagedItems: \(nothingLost.subtracting(names))")
        for entry in ManagedItems.notManaged { XCTAssertFalse(entry.reason.isEmpty, "\(entry.source): no reason") }
    }

    /// The items whose rows have the shared keys today: ⌫ and Return on the selected row (`ItemRowKeys`, or their own).
    private let rowsWithKeys: Set<String> = [
        // In the sidebar they act on the row with the mark (`SidebarKeyboard`).
        "Today tab", "Pinned tab", "Favorite", "Folder", "Feed Folder", "Space", "Agent chat shown as a tab",
        "Learn Aere", "Touch-up",
        // `KeyedItemView` (Settings and its cards).
        "Keyboard shortcut", "Password", "Site whose passwords are never saved", "Address", "Flight Path", "Search keyword", "Filter list",
        "Extension", "Backup", "What a site may do", "Always-translated language", "Profile", "Dock web app",
        // In the Library they act on the entry with the mark (`LibraryListKeyboard`).
        "Note", "Sketchbook", "Download", "Page in History", "Tab put away", "Capture", "Reading List page", "Highlight",
        // The Agents side and Settings ▸ AI Agents.
        "Project", "Thread", "Agent chat", "Artifact", "Comment on an artifact", "Folder of a project", "What a project’s agents may do without asking",
        "Instructions of a project", "Plugin of a project (tools and skills from a marketplace)", "Tool of a project (an MCP server only its chats use)", "Skill of a project (one only its chats use)",
        "Note in a project’s memory", "Note agents remember across chats", "Copy of a folder an agent worked in", "Connection to an agent", "OpenCode account", "API key", "Site an agent may use",
        "Agent that connects without asking", "Agent at work", "Agent's MCP server", "Agent's plugin", "Agent's skill, command or helper agent",
    ]

    /// The items with a right-click menu on every row that shows them.
    private let rowsWithMenu: Set<String> = [
        "Today tab", "Pinned tab", "Favorite", "Folder", "Feed Folder", "Address", "Project", "Folder of a project", "Space",
        "Profile", "Dock web app", "Agent chat shown as a tab", "Learn Aere", "Touch-up",
        "Keyboard shortcut", "Password", "Site whose passwords are never saved", "Flight Path", "Search keyword", "Filter list",
        "Extension", "Backup", "What a site may do", "Always-translated language",
        "Note", "Sketchbook", "Download", "Page in History", "Tab put away", "Capture", "Reading List page", "Highlight",
        // The Agents side and Settings ▸ AI Agents.
        "Thread", "Agent chat", "Artifact", "Comment on an artifact", "What a project’s agents may do without asking",
        "Instructions of a project", "Plugin of a project (tools and skills from a marketplace)", "Tool of a project (an MCP server only its chats use)", "Skill of a project (one only its chats use)",
        "Note in a project’s memory", "Note agents remember across chats", "Copy of a folder an agent worked in", "Connection to an agent", "OpenCode account", "API key", "Site an agent may use",
        "Agent that connects without asking", "Agent at work", "Agent's MCP server", "Agent's plugin", "Agent's skill, command or helper agent",
    ]

    /// Each item has the menu and the keys, has a gap that says they are missing, or says why they make no sense for it
    /// (`noRow`): exactly one of the three, so a new list can't go without and nobody say so.
    func testEveryItemHasTheMenuAndTheKeysOrSaysWhyNot() {
        let names = Set(ManagedItems.all.map(\.name))
        for (need, have) in [(ManagedNeed.keys, rowsWithKeys), (.menu, rowsWithMenu)] {
            for item in ManagedItems.all {
                let answers = [have.contains(item.name), item.hasGap(need), item.noRow != nil].filter { $0 }.count
                XCTAssertEqual(answers, 1, "\(item.name): \(need.rawValue) need one of: a place in the list above, a gap, a noRow")
            }
            XCTAssertEqual(have.subtracting(names), [], "Gone from ManagedItems")
        }
        for item in ManagedItems.all { XCTAssertNotEqual(item.noRow, "", "\(item.name): why has it no row?") }
    }

    // MARK: The gaps

    /// The audit's first column, by part (the PR that fixes the section).
    private func auditRows() throws -> [Int: Set<String>] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("docs/design/managing-things-audit.md")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            XCTFail("Can't read \(url.path): the gaps in ManagedItems point at its rows. Was it moved?")
            return [:]
        }
        var rows: [Int: Set<String>] = [:]
        var part: Int?
        for line in text.components(separatedBy: "\n") {
            if line.hasPrefix("## ") {
                part = line.range(of: "(PR ").flatMap { line[$0.upperBound...].first?.wholeNumberValue }
            } else if let part, line.hasPrefix("| "), let end = line.range(of: " | ") {
                rows[part, default: []].insert(String(line[line.index(line.startIndex, offsetBy: 2)..<end.lowerBound]))
            }
        }
        return rows
    }

    func testEveryGapIsARowOfTheAudit() throws {
        let rows = try auditRows()
        XCTAssertEqual(Set(rows.keys), [2, 3, 4, 5], "The audit has a section for each part")
        for item in ManagedItems.all {
            for gap in item.gaps {
                XCTAssertTrue((2...5).contains(gap.part), "\(item.name): part \(gap.part)")
                XCTAssertTrue(rows[gap.part]?.contains(gap.auditRow) == true,
                              "\(item.name): the audit's part \(gap.part) has no row “\(gap.auditRow)”")
            }
        }
    }

    /// Every gap that is still open. Fixed one: take it out here and in ManagedItems. A new thing with a gap doesn't go in
    /// here: it is made whole first (docs/design/managing-things.md).
    private let openGaps = """
    5 Version of an artifact: remove
    """

    func testOpenGapsOnlyShrink() {
        let now = Set(ManagedItems.all.flatMap { item in item.gaps.map { "\($0.part) \(item.name): \($0.need.rawValue)" } })
        let expected = Set(openGaps.components(separatedBy: "\n").flatMap { line -> [String] in
            let parts = line.components(separatedBy: ": ")
            return parts[1].components(separatedBy: ", ").map { "\(parts[0]): \($0)" }
        })
        XCTAssertEqual(now.subtracting(expected).sorted(), [], "New gaps: finish the item instead")
        XCTAssertEqual(expected.subtracting(now).sorted(), [], "Closed: take them out of openGaps")
        let count = ManagedItems.all.reduce(0) { $0 + $1.gaps.count }
        XCTAssertEqual(count, now.count, "The same gap is written twice on one item")
    }
}

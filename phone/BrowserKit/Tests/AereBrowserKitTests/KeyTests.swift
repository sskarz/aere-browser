//
//  KeyTests.swift
//  AereBrowserKitTests
//
//  What a hardware keyboard does: the Mac's own keys, and where the arrows lead.
//

import Foundation
import Testing
@testable import AereBrowserKit

private func url(_ text: String) -> URL { URL(string: text)! }

struct KeyTests {
    /// The Mac's list can't be linked (it needs AppKit), so it is read as text.
    @Test func theKeysAreTheMacs() throws {
        let root = (0..<5).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        let source = try String(contentsOf: root.appending(path: "Aere Browser/Features/Shortcuts/ShortcutBindings.swift"), encoding: .utf8)
        let names: [(PhoneKey, String)] = [
            (.newTab, "newTab"), (.newPrivateTab, "newIncognitoWindow"), (.closeTab, "closeTab"), (.reopenTab, "reopenClosedTab"), (.nextTab, "nextTab"), (.previousTab, "previousTab"),
            (.lastUsedTab, "recentTabs"), (.pin, "pinTab"), (.sortTabs, "tidyTabs"), (.newNote, "newNote"), (.address, "openLocation"), (.tabs, "toggleSidebar"), (.back, "back"), (.forward, "forward"),
            (.reload, "reload"), (.stop, "stop"), (.copyAddress, "copyURL"), (.reader, "reader"), (.ask, "summarisePage"), (.print, "print"), (.save, "savePageAs"), (.find, "find"),
            (.findNext, "findNext"), (.findPrevious, "findPrevious"), (.larger, "zoomIn"), (.smaller, "zoomOut"), (.usualSize, "zoomReset"), (.history, "showHistory"), (.library, "showLibrary"),
        ]
        for (key, name) in names {
            let line = try #require(source.split(separator: "\n").first { $0.contains("case .\(name): return [KeyCombo(") }, "the Mac has no \(name) any more")
            #expect(key.strokes.map(written) == combos(in: String(line)), "\(name)")
        }
        #expect(source.contains(#"case .selectTab(let n): return [KeyCombo("\(n)", cmd)]"#))
        #expect(source.contains(#"case .selectSpace(let n): return [KeyCombo("\(n)", .control)]"#))
        #expect(Set(PhoneKey.all) == Set(names.map(\.0) + [.settings] + (1...9).flatMap { [.tab($0), .space($0)] }))
    }
    @Test func otherBrowsersKeysAreTheMacs() throws {
        let root = (0..<5).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        let source = try String(contentsOf: root.appending(path: "Aere Browser/Features/Shortcuts/ShortcutBindings.swift"), encoding: .utf8)
        for (key, name) in [(PhoneKey.nextTab, "nextTab"), (.previousTab, "previousTab")] {
            let line = try #require(source.split(separator: "\n").first { $0.contains("KeyCombo(") && $0.hasSuffix("]): .\(name),") }, "the Mac has none for \(name)")
            #expect(key.familiar.map(written) == combos(in: String(line)), "\(name)")
        }
        #expect(PhoneKey.all.filter { !$0.familiar.isEmpty } == [.nextTab, .previousTab])
    }
    private func written(_ stroke: PhoneKey.Stroke) -> String {
        "\(stroke.key)" + (stroke.command ? " command" : "") + (stroke.control ? " control" : "") + (stroke.option ? " option" : "") + (stroke.shift ? " shift" : "")
    }
    private func combos(in line: String) -> [String] {
        line.components(separatedBy: "KeyCombo(\"").dropFirst().map { part in
            let key = String(part.prefix { $0 != "\"" }), held = part.dropFirst(key.count)
            func has(_ words: String...) -> Bool { words.contains { held.contains($0) } }
            return key + (has("cmd", "Cmd", ".command") ? " command" : "") + (has(".control") ? " control" : "") + (has("optCmd", ".option") ? " option" : "") + (has("shiftCmd", ".shift") ? " shift" : "")
        }
    }

    @Test func noKeyDoesTwoThings() {
        let strokes = PhoneKey.all.flatMap { $0.strokes + $0.familiar }
        #expect(Set(strokes).count == strokes.count)
        // (Without one of these it would be a letter in a field.)
        #expect(strokes.allSatisfy { $0.command || $0.control })
        #expect(Set(PhoneKey.all.map(\.title)).count == PhoneKey.all.count)
    }

    @Test func theListSaysThemAsAKeyboardDoes() {
        let lines = PhoneKey.groups.flatMap(\.lines)
        #expect(lines.contains(.init(title: "Reopen Closed Tab", keys: "\u{21E7}\u{2318}T")))
        #expect(lines.contains(.init(title: "Next Tab", keys: "\u{2325}\u{2318}\u{2193}")))
        #expect(lines.contains(.init(title: "Larger Text", keys: "\u{2318}+")))
        #expect(lines.contains(.init(title: "Last Used Tab", keys: "\u{2303}\u{21E5}")))
        #expect(lines.count == PhoneKey.all.count - 16)
    }

    @Test func nineIsTheLast() {
        #expect((1...9).map { PhoneKey.index($0, of: 3) } == [0, 1, 2, nil, nil, nil, nil, nil, 2])
        #expect(PhoneKey.index(9, of: 20) == 19 && PhoneKey.index(8, of: 20) == 7)
        #expect(PhoneKey.index(9, of: 0) == nil && PhoneKey.index(0, of: 3) == nil)
    }

    // MARK: Tabs

    /// Favorite "f", pinned "p" and "q" in a folder, Today "a", "b", "c" (as they are shown).
    private func filled() -> (PhoneSidebar, [String: UUID]) {
        var sidebar = PhoneSidebar(), ids: [String: UUID] = [:]
        for name in ["q", "p", "f", "c", "b", "a"] { ids[name] = sidebar.open(url("https://\(name).example/"), title: name, now: Date(timeIntervalSince1970: Double(ids.count))) }
        sidebar.favorite(ids["f"]!)
        sidebar.pin(ids["p"]!)
        let folder = sidebar.makeFolder("Trip", in: sidebar.current)!
        sidebar.pin(ids["q"]!, folder: folder)
        sidebar.expand(folder, false)
        ids["folder"] = folder
        return (sidebar, ids)
    }
    private func names(_ sidebar: PhoneSidebar, _ found: [UUID?]) -> [String?] { found.map { $0.flatMap { sidebar[$0]?.shownTitle } } }

    @Test func tabsCountAsOnTheMac() {
        var (sidebar, ids) = filled()
        #expect(names(sidebar, sidebar.tabsInSight(in: sidebar.current)) == ["f", "p", "a", "b", "c"])
        sidebar.expand(ids["folder"]!, true)
        #expect(names(sidebar, sidebar.tabsInSight(in: sidebar.current)) == ["f", "p", "q", "a", "b", "c"])
        #expect(names(sidebar, sidebar.tabsInSight(in: sidebar.current, without: [ids["b"]!])) == ["f", "p", "q", "a", "c"])
        #expect(sidebar.tabsInSight(in: UUID()).isEmpty)
    }

    @Test func theNextTabGoesRound() {
        let (sidebar, ids) = filled(), here = sidebar.current
        func next(_ name: String?, _ step: Int) -> String? { names(sidebar, [sidebar.tab(after: name.flatMap { ids[$0] }, step: step, in: here)])[0] }
        #expect(["f", "p", "a", "b", "c"].map { next($0, 1) } == ["p", "a", "b", "c", "f"])
        #expect(["f", "p", "a", "b", "c"].map { next($0, -1) } == ["c", "f", "p", "a", "b"])
        // In a closed folder it goes on from there.
        #expect(next("q", 1) == "a" && next("q", -1) == "p")
        // With no page, from the start or the end.
        #expect(next(nil, 1) == "f" && next(nil, -1) == "c")
    }

    @Test func aSingleTabHasNoNext() {
        var sidebar = PhoneSidebar()
        #expect(sidebar.tab(after: nil, step: 1, in: sidebar.current) == nil)
        let only = sidebar.open(url("https://a.example/"))
        #expect(sidebar.tab(after: only, step: 1, in: sidebar.current) == nil && sidebar.tab(after: only, step: -1, in: sidebar.current) == nil)
        #expect(sidebar.lastUsedTab(before: only, in: sidebar.current) == nil)
    }

    @Test func theLastUsedTabIsTheOneBefore() {
        var (sidebar, ids) = filled()
        sidebar.show(ids["c"]!, now: Date(timeIntervalSince1970: 100))
        sidebar.show(ids["p"]!, now: Date(timeIntervalSince1970: 200))
        #expect(sidebar.lastUsedTab(before: ids["p"], in: sidebar.current) == ids["c"])
        sidebar.show(ids["c"]!, now: Date(timeIntervalSince1970: 300))
        #expect(sidebar.lastUsedTab(before: ids["c"], in: sidebar.current) == ids["p"])
    }

    @Test func theArrowsFollowTheListOnScreen() {
        let (sidebar, ids) = filled(), here = sidebar.current
        func pick(_ name: String?, _ step: Int) -> String? { names(sidebar, [sidebar.pick(from: name.flatMap { ids[$0] }, step: step, in: here)])[0] }
        // The Favorites stand below the list.
        #expect(["p", "a", "b", "c", "f"].map { pick($0, 1) } == ["a", "b", "c", "f", "f"])
        #expect(["p", "a", "b", "c", "f"].map { pick($0, -1) } == ["p", "p", "a", "b", "c"])
        #expect(pick(nil, 1) == "p" && pick(nil, -1) == "f")
        let empty = PhoneSidebar()
        #expect(empty.pick(from: nil, step: 1, in: empty.current) == nil)
    }

    // MARK: Search

    @Test func upLeadsAwayFromTheField() {
        let rows = ["best", "second", "third"]
        var pick = PhoneRowPick()
        // Something is written: the first row is the one already.
        pick.move(1, in: rows, isFirstMarked: true)
        #expect(pick.index(in: rows) == 1)
        pick.move(1, in: rows, isFirstMarked: true)
        pick.move(1, in: rows, isFirstMarked: true)
        #expect(pick.index(in: rows) == 2)
        pick.move(-1, in: rows, isFirstMarked: true)
        pick.move(-1, in: rows, isFirstMarked: true)
        #expect(pick.id == nil)
        pick.move(-1, in: rows, isFirstMarked: true)
        #expect(pick.id == nil)
    }

    @Test func withNothingWrittenTheFirstRowIsPickedFirst() {
        let rows = ["one", "two"]
        var pick = PhoneRowPick()
        pick.move(1, in: rows, isFirstMarked: false)
        #expect(pick.index(in: rows) == 0)
        pick.move(-1, in: rows, isFirstMarked: false)
        #expect(pick.id == nil)
        pick.move(1, in: [], isFirstMarked: false)
        #expect(pick.id == nil)
    }

    @Test func aPickedRowStaysTheOneWhenOthersCome() {
        var pick = PhoneRowPick()
        pick.move(1, in: ["a", "b"], isFirstMarked: true)
        #expect(pick.index(in: ["a", "x", "b"]) == 2)
        #expect(pick.index(in: ["a", "x"]) == nil)
        // It is gone: from the best one again.
        pick.move(1, in: ["a", "x"], isFirstMarked: true)
        #expect(pick.id == "x")
    }
}

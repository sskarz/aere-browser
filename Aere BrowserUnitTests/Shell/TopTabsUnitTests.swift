@testable import Aere_Browser
import CoreGraphics
import Foundation
import XCTest

/// (Unit tier) Tabs on top: the setting, and where everything stands in the two lines, from numbers alone. What it looks like and
/// does in a window: `TopTabsE2ETests`.
@MainActor
final class TopTabsUnitTests: AereUnitTestCase {
    // MARK: The setting

    /// Whoever never picked a place has the sidebar they had, also after an update, and the way back from the top is their side.
    func testNothingChangesForWhoeverDoesNotPickTheTop() {
        let options = AereLaunchOptions.parse(arguments: ["--ui-testing", "--ui-testing-storage-id=\(UUID().uuidString)"], environment: [:], createDirectories: false)
        let settings = AereSettings(options: options), defaults = settings.defaults
        XCTAssertEqual(settings.tabsPlace, .left)
        XCTAssertNil(defaults.object(forKey: AereSettings.tabsOnTopKey), "Looking writes nothing")

        // As beta 52 left it for somebody with the sidebar on the right.
        defaults.set(true, forKey: AereSettings.sidebarOnRightKey)
        XCTAssertEqual(settings.tabsPlace, .right)

        settings.setTabsPlace(.top)
        XCTAssertEqual(settings.tabsPlace, .top)
        XCTAssertEqual(settings.tabsSide, .right, "The side is kept for the way back")
        settings.setTabsPlace(settings.tabsSide)
        XCTAssertEqual(settings.tabsPlace, .right)
        settings.setTabsPlace(.left)
        XCTAssertEqual(settings.tabsPlace, .left)
        XCTAssertFalse(settings.sidebarOnRight)
    }

    // MARK: The tabs' line

    /// Today is newest first in the list and newest last in the line; what belongs together keeps its order.
    func testTheLineIsTheListTurnedRoundWithFoldersAndSplitsWhole() {
        let split = UUID(), other = UUID()
        func order(_ rows: [TopTabs.Place]) -> [Int] { TopTabs.leftToRight(rows) }
        XCTAssertEqual(order([]), [])
        XCTAssertEqual(order([.init(), .init(), .init()]), [2, 1, 0])
        XCTAssertEqual(order([.init(), .init(), .init(isPeek: true), .init(isPeek: true), .init()]), [4, 1, 2, 3, 0], "A folder, then what is open of it")
        XCTAssertEqual(order([.init(), .init(group: split), .init(group: split), .init()]), [3, 1, 2, 0], "A split's left pane stays left")
        XCTAssertEqual(order([.init(group: split), .init(group: split), .init(group: other), .init(group: other)]), [2, 3, 0, 1], "Two splits stay two")
    }

    private func tabs(_ room: CGFloat, pinned: [TopTabs.Piece] = [], loose: Int, open: Int? = 0, held: TopTabs.Held? = nil) -> TopTabs.Tabs {
        TopTabs.tabs(.init(room: room, pinned: pinned, today: (0..<loose).map { .tab(isOpen: $0 == open) }, held: held))
    }

    private func check(_ frames: [CGRect], _ message: String, line: UInt = #line) {
        for (left, right) in zip(frames, frames.dropFirst()) {
            XCTAssertEqual(right.minX, left.maxX + TopTabs.gap, accuracy: 0.01, message, line: line)
        }
        for frame in frames { XCTAssertGreaterThan(frame.width, 0, message, line: line) }
    }

    func testTabsShareTheLineThenScroll() {
        let few = tabs(1200, loose: 3)
        XCTAssertEqual(few.tab, TopTabs.tabWidest, "A few tabs don't fill the line")
        XCTAssertFalse(few.overflows)
        check(few.today, "side by side")

        let more = tabs(1200, loose: 9)
        XCTAssertLessThan(more.tab, TopTabs.tabWidest)
        XCTAssertGreaterThanOrEqual(more.tab, TopTabs.tabNarrowest)
        XCTAssertFalse(more.overflows)
        XCTAssertLessThanOrEqual(more.todayLength, 1200, "All of them fit")

        let many = tabs(1200, loose: 40, open: 7)
        XCTAssertTrue(many.overflows)
        XCTAssertGreaterThan(many.todayLength, many.todayShown, "They scroll")
        XCTAssertLessThanOrEqual(many.todayShown, 1200 - TopTabs.countWidth, "The number's button has its place")
        XCTAssertEqual(many.today[7].width, TopTabs.openTabWidth, "The open one can be read")
        XCTAssertEqual(many.today[8].width, TopTabs.tabNarrowest)
        check(many.today, "side by side while they scroll")
    }

    /// At every width and number nothing lies over its neighbour or leaves its part of the line.
    func testNoWidthOrNumberBreaksTheLine() {
        let kinds: [[TopTabs.Piece]] = [[], [.icon], [.icon, .folder(name: 60), .member, .icon], Array(repeating: .icon, count: 30), [.folder(name: 400), .member, .member]]
        for room in stride(from: CGFloat(0), through: 2600, by: 130) {
            for pinned in kinds {
                for loose in [0, 1, 2, 7, 20, 300] {
                    let result = tabs(room, pinned: pinned, loose: loose)
                    let name = "room \(room), \(pinned.count) pinned, \(loose) tabs"
                    check(result.pinned, name)
                    check(result.today, name)
                    XCTAssertLessThanOrEqual(result.pinnedShown, room * TopTabs.pinnedShare + 0.5, name)
                    let before = result.pinnedShown > 0 ? result.pinnedShown + TopTabs.seam : 0
                    XCTAssertGreaterThanOrEqual(result.todayShown, 0, name)
                    if room > before { XCTAssertLessThanOrEqual(before + result.todayShown + (result.overflows ? TopTabs.countWidth : 0), room + 0.5, name) }
                }
            }
        }
    }

    /// The tab that comes under the pointer after a close has its ✕ where the last one's was.
    func testNothingGetsWiderWhileTabsAreClosedOneAfterTheOther() {
        let before = tabs(1200, loose: 10), held = TopTabs.Held(tab: before.tab, named: before.named)
        let after = tabs(1200, loose: 9, held: held)
        XCTAssertEqual(after.tab, before.tab)
        XCTAssertEqual(after.today, Array(before.today.prefix(9)))
        XCTAssertGreaterThan(tabs(1200, loose: 9).tab, before.tab, "Once the pointer has gone they take the room")
    }

    func testFolderNamesGoBeforeTabsGetNarrow() {
        let folders: [TopTabs.Piece] = [.folder(name: 70), .folder(name: 70)]
        XCTAssertTrue(tabs(1300, pinned: folders, loose: 4).named)
        let full = tabs(1300, pinned: folders, loose: 9)
        XCTAssertFalse(full.named)
        XCTAssertEqual(full.pinned.map(\.width), [TopTabs.folderIconWidth, TopTabs.folderIconWidth])
    }

    // MARK: The first line

    func testTheAddressKeepsAUsefulWidthAndTheMiddle() {
        let tools: [CGFloat] = [28, 34, 28, 0, 0, 0, 90, 0]
        for width in stride(from: CGFloat(640), through: 3000, by: 40) {
            for favorites in [0, 1, 4, 12] {
                let line = TopTabs.firstLine(.init(width: width, headerMaxX: 250, favorites: favorites, tools: tools))
                let name = "\(width) wide, \(favorites) favorites"
                XCTAssertGreaterThanOrEqual(line.pill.width, TopTabs.pillNarrowest, name)
                XCTAssertLessThanOrEqual(line.pill.width, TopTabs.pillWidest, name)
                XCTAssertGreaterThanOrEqual(line.pill.minX, max(250, line.favorites.maxX), name)
                let nearest = line.tools.filter { $0.width > 0 }.map(\.minX).min() ?? width
                XCTAssertLessThanOrEqual(line.pill.maxX, nearest, name)
                XCTAssertLessThanOrEqual(line.favoritesShown, favorites, name)
            }
        }
        let wide = TopTabs.firstLine(.init(width: 1800, headerMaxX: 250, favorites: 2, tools: tools))
        XCTAssertEqual(wide.pill.midX, 900, accuracy: 1, "In the window's middle where that is free")
        XCTAssertEqual(wide.favoritesShown, 2)
    }
}

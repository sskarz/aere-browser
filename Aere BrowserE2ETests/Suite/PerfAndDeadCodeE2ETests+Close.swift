@testable import Aere_Browser
import AppKit
import Foundation
import QuartzCore
import XCTest

/// (Perf, 2026-12-16) What closing a tab costs on the main thread with a full sidebar: the row's × on a background tab,
/// the last tab of a Today folder (the folder goes too), and ⌘W on the selected tab (its neighbour is selected and woken).
/// Each close used to rebuild the window's sidebar and page card once per workspace notification and once more after;
/// a close is now one notification. `PERF-CLOSE` lines carry medians; the only APIs used exist on main too, so this file
/// times main and the branch alike (/tmp/n4/perf.md). Debug host, windows ordered back: compare builds, not absolutes.
extension PerfAndDeadCodeE2ETests {
    private func closeMedian(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        return sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
    }

    private func closeMs(_ block: () -> Void) -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        block()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    }

    private func closeFlush(_ window: NSWindow) {
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
    }

    func testCloseTabCostWithManyRows() async throws {
        relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let window = try XCTUnwrap(browser.window)
        let workspace = try workspace
        let space = browser.currentSpace
        var background: [UUID] = []
        var foldered: [UUID] = []
        var neighbours: [UUID] = []
        workspace.performBatch {
            // Unloaded neighbours that ⌘W selects and wakes (local fixture pages).
            for index in 0..<12 {
                neighbours.append(workspace.openTab(url: fixtureURL("/page-b?close=\(index)"), in: space, load: false).id)
            }
            for index in 0..<200 {
                background.append(workspace.openTab(url: URL(string: "https://aere.test/close/\(index)"), in: space, load: false).id)
            }
            // One-tab Today folders: closing the tab removes the folder as well.
            for index in 0..<12 {
                let tab = workspace.openTab(url: URL(string: "https://aere.test/folder/\(index)"), in: space, load: false)
                _ = workspace.newTodayFolder(in: space, containing: tab.id, name: "Close \(index)")
                foldered.append(tab.id)
            }
        }
        let shown = try await openTabAndWait(fixtureURL("/page-a"))
        closeSpin(0.3)
        closeFlush(window)
        let rowsBefore = browser.rootView.sidebar.rows.count

        // The row's × on a tab in the background: the selection stays.
        var backgroundMs: [Double] = []
        for id in background.suffix(20) {
            backgroundMs.append(closeMs {
                browser.closeTab(id: id)
                closeFlush(window)
            })
            closeSpin(0.03)
        }
        XCTAssertEqual(browser.selectedItemID, shown.id)
        XCTAssertEqual(browser.rootView.sidebar.rows.count, rowsBefore - 20)

        // The last tab of a Today folder: the emptied folder goes with it.
        var folderMs: [Double] = []
        for id in foldered {
            let parent = try XCTUnwrap(workspace.items[id]?.parentID)
            folderMs.append(closeMs {
                browser.closeTab(id: id)
                closeFlush(window)
            })
            XCTAssertNil(workspace.items[parent], "the emptied folder stays")
            closeSpin(0.03)
        }
        XCTAssertEqual(browser.selectedItemID, shown.id)

        // ⌘W on the selected tab: its Today neighbour is selected and its page starts loading.
        var selectedMs: [Double] = []
        for id in neighbours.prefix(11) {
            browser.selectTab(id: id)
            closeFlush(window)
            let tab = try XCTUnwrap(workspace.items[id]?.tab)
            _ = await waitForLoad(of: tab)
            selectedMs.append(closeMs {
                browser.closeTab(id: id)
                closeFlush(window)
            })
            let next = try XCTUnwrap(browser.selectedItemID, "nothing selected after a close")
            XCTAssertNotEqual(next, id)
            XCTAssertNotNil(workspace.items[next]?.tab, "the new selection has no page")
            XCTAssertTrue(browser.rootView.sidebar.rows.contains { $0.isSelected && $0.tab.id == next }, "the sidebar doesn't show the selection")
            closeSpin(0.05)
        }

        let rows = browser.rootView.sidebar.rows.count
        print("PERF-CLOSE background tab (\(rows)+ rows): median \(String(format: "%.2f", closeMedian(backgroundMs))) ms, "
              + "max \(String(format: "%.2f", backgroundMs.max() ?? 0)) ms")
        print("PERF-CLOSE last tab of a Today folder: median \(String(format: "%.2f", closeMedian(folderMs))) ms, "
              + "max \(String(format: "%.2f", folderMs.max() ?? 0)) ms")
        print("PERF-CLOSE selected tab, neighbour woken: median \(String(format: "%.2f", closeMedian(selectedMs))) ms, "
              + "max \(String(format: "%.2f", selectedMs.max() ?? 0)) ms")
        XCTAssertLessThan(closeMedian(backgroundMs), 500)
    }

    /// Lets the run loop turn (layout, display, observation loops) without timing anything.
    private func closeSpin(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }
}

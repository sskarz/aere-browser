@testable import Aere_Browser
import AppKit
import Foundation
import QuartzCore
import XCTest

/// (Split staples, 2026-12-11) A split's tabs share one card in the sidebar: grouped next to each other in pane order
/// (presentation only), one checker card with a seam per pair, a red cursor on the focused pane, the quiet outline when
/// the split isn't on screen, and the grow / stitch / hop / fold motion. Docs: docs/features/split-staples.md.
@MainActor
extension SplitViewE2ETests {
    private func staple(_ groupID: UUID, in window: NSWindow) -> SplitStapleView? {
        driver.findView(identifier: "aere.splitStaple.\(groupID.uuidString)", in: window) as? SplitStapleView
    }

    private func todayTabIDs(_ browser: BrowserWindowController) -> [UUID] {
        browser.rootView.sidebar.todayRows.compactMap { ($0 as? TabRowView)?.tab.id }
    }

    private func storedTodayIDs(_ browser: BrowserWindowController) throws -> [UUID] {
        try workspace.todayTree(in: browser.currentSpace).map(\.item.id)
    }

    /// The pure grouping: pane order, the first tab's place, parents respected, fewer than two together = no card.
    func splitStaples_groupingRules() {
        let ids = (0..<7).map { _ in UUID() }
        let folder = ids[6]
        func entry(_ i: Int, parent: UUID? = nil, tab: Bool = true) -> SplitStapling.Entry {
            .init(id: ids[i], parentID: parent, isTab: tab)
        }
        // Rows 0…4, split [3, 0]: row 0 (first in the list) anchors the card; pane order puts 3 on top.
        let flat = [entry(0), entry(1), entry(2), entry(3), entry(4)]
        let g = UUID()
        var result = SplitStapling.arrange(flat, splits: [(g, [ids[3], ids[0]])])
        XCTAssertEqual(result.order.map { ids[$0] }, [ids[3], ids[0], ids[1], ids[2], ids[4]], "Pane order, at the first tab's place")
        XCTAssertEqual(result.runs, [.init(groupID: g, itemIDs: [ids[3], ids[0]])])
        // Already together: nothing moves.
        result = SplitStapling.arrange(flat, splits: [(g, [ids[1], ids[2]])])
        XCTAssertEqual(result.order, [0, 1, 2, 3, 4])
        // Three panes, one far away.
        result = SplitStapling.arrange(flat, splits: [(g, [ids[1], ids[4], ids[2]])])
        XCTAssertEqual(result.order.map { ids[$0] }, [ids[0], ids[1], ids[4], ids[2], ids[3]])
        // A tab in a folder doesn't leave it: only the tabs sharing the first one's parent are stapled.
        let nested = [entry(0), entry(6, tab: false), entry(1, parent: folder), entry(2, parent: folder), entry(3)]
        result = SplitStapling.arrange(nested, splits: [(g, [ids[0], ids[2], ids[3]])])
        XCTAssertEqual(result.order.map { nested[$0].id }, [ids[0], ids[3], ids[6], ids[1], ids[2]])
        XCTAssertEqual(result.runs.first?.itemIDs, [ids[0], ids[3]], "The folder's tab stays in its folder, outside the card")
        // Only one tab of the split here (the other is in another section, or hidden): no card, no move.
        result = SplitStapling.arrange(flat, splits: [(g, [ids[2], UUID()])])
        XCTAssertEqual(result.order, [0, 1, 2, 3, 4])
        XCTAssertTrue(result.runs.isEmpty)
        // A folder row with a split's id is never stapled.
        result = SplitStapling.arrange(nested, splits: [(g, [ids[6], ids[0]])])
        XCTAssertTrue(result.runs.isEmpty)
        // Two splits at once.
        let h = UUID()
        result = SplitStapling.arrange(flat, splits: [(g, [ids[0], ids[2]]), (h, [ids[1], ids[4]])])
        XCTAssertEqual(result.order.map { ids[$0] }, [ids[0], ids[2], ids[1], ids[4], ids[3]])
        XCTAssertEqual(result.runs.count, 2)
    }

    func splitStaples_cardGroupsShowsFocusAndRestsAndLeaves() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let a = try await openTabAndWait(fixtureURL("/split/pane-a"))
        let b = try await openTabAndWait(fixtureURL("/split/pane-b"))
        let c = try await openTabAndWait(fixtureURL("/split/pane-c"))
        let sidebar = browser.rootView.sidebar
        let original = todayTabIDs(browser)
        let ours = original.filter { [a.id, b.id, c.id].contains($0) }
        XCTAssertEqual(ours.count, 3)
        // The two of our three that are furthest apart, with the third between them.
        let (top, middle, bottom) = (ours[0], ours[1], ours[2])
        let stored = try storedTodayIDs(browser)

        browser.selectTab(id: top)
        try chooseMenuItem("aere.menu.addToSplit", for: .item(bottom), in: browser)
        let group = try XCTUnwrap(workspace.splitGroup(containing: top))
        XCTAssertEqual(browser.selectedTabID, bottom, "The added tab has focus")
        let card = try XCTUnwrap(staple(group.id, in: window), "The split's card")
        XCTAssertEqual(card.staple.itemIDs, group.itemIDs, "One row per pane, in pane order")

        // The far tab sits with its split; the stored order didn't change.
        let shown = todayTabIDs(browser)
        let topIndex = try XCTUnwrap(shown.firstIndex(of: group.itemIDs[0]))
        XCTAssertEqual(shown[topIndex + 1], group.itemIDs[1], "Split tabs are next to each other")
        XCTAssertEqual(shown.firstIndex(of: middle), topIndex + 2, "The tab between them moves down one")
        XCTAssertEqual(try storedTodayIDs(browser), stored, "Grouping is presentation only")

        // The card covers both rows; the rows draw no card of their own; checker + cursor on the focused pane.
        let rowTop = try XCTUnwrap(sidebar.rows.first { $0.tab.id == group.itemIDs[0] })
        let rowBottom = try XCTUnwrap(sidebar.rows.first { $0.tab.id == group.itemIDs[1] })
        XCTAssertTrue(rowTop.isStapled && rowBottom.isStapled)
        XCTAssertTrue(card.superview === sidebar.todaySection)
        XCTAssertEqual(card.frame.minY, rowTop.frame.minY, accuracy: 0.5)
        XCTAssertEqual(card.frame.maxY, rowBottom.frame.maxY, accuracy: 0.5)
        XCTAssertEqual(card.faces.count, 2)
        XCTAssertTrue(card.isShown)
        XCTAssertEqual(card.accessibilityValue() as? String, "shown")
        XCTAssertEqual(card.focusedIndex, group.itemIDs.firstIndex(of: bottom))
        XCTAssertFalse(card.cursorLayer.isHidden)
        XCTAssertEqual(card.cursorLayer.frame.midY, card.faces[card.focusedIndex ?? 0].midY, accuracy: 0.5)
        XCTAssertNotNil(card.seamLayer.path, "A seam between the rows")
        XCTAssertNil(card.hitTest(NSPoint(x: 20, y: 10)), "Clicks go to the rows")
        XCTAssertEqual(rowTop.accessibilityHelp() ?? rowBottom.accessibilityHelp(), "split", "The partner still reads \"split\"")
        saveSnapshot(of: sidebar, "split-staple-shown")

        // Focus moves to the other pane: the cursor follows.
        browser.selectTab(id: top)
        XCTAssertEqual(card.focusedIndex, group.itemIDs.firstIndex(of: top))
        XCTAssertEqual(card.cursorLayer.frame.midY, card.faces[card.focusedIndex ?? 0].midY, accuracy: 0.5)

        // Another tab selected: the split rests (outline, no cursor), still grouped.
        browser.selectTab(id: middle)
        XCTAssertTrue(staple(group.id, in: window) === card)
        XCTAssertFalse(card.isShown)
        XCTAssertTrue(card.cursorLayer.isHidden)
        XCTAssertEqual(card.accessibilityValue() as? String, "resting")
        XCTAssertEqual(todayTabIDs(browser), shown)
        saveSnapshot(of: sidebar, "split-staple-resting")
        // A click on a row in the resting card shows the split again.
        browser.selectTab(id: bottom)
        XCTAssertTrue(card.isShown)

        // A third pane: the card grows to three rows (two seams).
        browser.selectTab(id: top)
        XCTAssertTrue(browser.addToSplit(middle))
        XCTAssertTrue(staple(group.id, in: window) === card, "The same card grows")
        XCTAssertEqual(card.faces.count, 3)
        XCTAssertEqual(card.staple.itemIDs, workspace.splitGroup(containing: top)?.itemIDs)
        saveSnapshot(of: sidebar, "split-staple-three")
        workspace.removeFromSplit(middle)
        XCTAssertEqual(card.faces.count, 2)

        // Dark: the card redraws in chalk (no crash, still there).
        window.appearance = NSAppearance(named: .darkAqua)
        sidebar.layoutSubtreeIfNeeded()
        saveSnapshot(of: sidebar, "split-staple-dark")
        window.appearance = NSAppearance(named: .aqua)

        // Leaving the split: no card, every tab back where it was.
        workspace.unsplit(group.id)
        XCTAssertNil(staple(group.id, in: window))
        XCTAssertEqual(todayTabIDs(browser), original, "Unsplitting puts the far tab back")
        XCTAssertFalse(sidebar.rows.contains(where: \.isStapled))
        XCTAssertTrue(sidebar.stapleViews.isEmpty)
    }

    /// The motion: grows out of the focused row with the seam stitched on, the cursor hops, the card folds back.
    func splitStaples_motionGrowsStitchesHopsAndFolds() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let a = try await openTabAndWait(fixtureURL("/split/pane-a"))
        let b = try await openTabAndWait(fixtureURL("/split/pane-b"))
        AereMotion.holdsClock = true
        AereMotion.durationOverride = AereMotion.Timing.splitStapleIn
        defer {
            AereMotion.finishAll()
            AereMotion.holdsClock = false
            AereMotion.durationOverride = nil
        }
        let startedIn = AereMotion.startedByKind[.splitStapleIn, default: 0]
        browser.selectTab(id: a.id)
        XCTAssertTrue(browser.addToSplit(b.id))
        let group = try XCTUnwrap(workspace.splitGroup(containing: a.id))
        let card = try XCTUnwrap(staple(group.id, in: window))
        XCTAssertEqual(AereMotion.startedByKind[.splitStapleIn, default: 0], startedIn + 1)
        let mask = try XCTUnwrap(card.layer?.mask as? CAShapeLayer, "The card grows behind a mask")
        let grow = try XCTUnwrap(mask.animation(forKey: "aere.motion.path") as? CABasicAnimation)
        XCTAssertEqual(grow.duration, AereMotion.Timing.splitStapleIn, accuracy: 1e-9)
        let from = (grow.fromValue as! CGPath).boundingBox
        XCTAssertLessThan(from.height, card.bounds.height - 10, "It starts from one row's card")
        XCTAssertNotNil(card.seamLayer.animation(forKey: "aere.motion.strokeEnd"), "The seam stitches on")
        AereMotion.advanceAll(toFraction: 0.5)
        saveSnapshot(of: browser.rootView.sidebar, "split-staple-growing")
        AereMotion.advanceAll(toFraction: 1)
        XCTAssertNil(card.layer?.mask, "No mask once it has landed")

        // Focus hop.
        let hops = AereMotion.startedByKind[.splitCursor, default: 0]
        AereMotion.durationOverride = AereMotion.Timing.splitCursor
        browser.selectTab(id: a.id)
        XCTAssertEqual(AereMotion.startedByKind[.splitCursor, default: 0], hops + 1)
        XCTAssertNotNil(card.cursorLayer.animation(forKey: "aere.motion.position"))
        AereMotion.finishAll()

        // Leaving: the card folds into the selected row, then goes.
        AereMotion.durationOverride = AereMotion.Timing.splitStapleOut
        let outs = AereMotion.startedByKind[.splitStapleOut, default: 0]
        workspace.unsplit(group.id)
        XCTAssertEqual(AereMotion.startedByKind[.splitStapleOut, default: 0], outs + 1)
        XCTAssertNotNil(card.superview, "Still drawn while it folds")
        XCTAssertNil(browser.rootView.sidebar.stapleViews[card.staple.key])
        AereMotion.finishAll()
        XCTAssertNil(card.superview, "Gone once folded")
        XCTAssertEqual(AereMotion.activeCount, 0)
    }

    /// Reduce Motion: the card only fades.
    func splitStaples_reduceMotionFadesOnly() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light", "--reduce-motion"])
        let browser = try browser
        let workspace = try workspace
        let a = try await openTabAndWait(fixtureURL("/split/pane-a"))
        let b = try await openTabAndWait(fixtureURL("/split/pane-b"))
        AereMotion.holdsClock = true
        AereMotion.durationOverride = AereMotion.Timing.splitStapleIn
        defer {
            AereMotion.finishAll()
            AereMotion.holdsClock = false
            AereMotion.durationOverride = nil
        }
        browser.selectTab(id: a.id)
        XCTAssertTrue(browser.addToSplit(b.id))
        let group = try XCTUnwrap(workspace.splitGroup(containing: a.id))
        let card = try XCTUnwrap(staple(group.id, in: window))
        XCTAssertNil(card.layer?.mask, "No growing under Reduce Motion")
        let fade = try XCTUnwrap(card.layer?.animation(forKey: "aere.motion.opacity") as? CABasicAnimation)
        XCTAssertLessThanOrEqual(fade.duration, AereMotion.reducedMaximum + 1e-9)
        AereMotion.finishAll()
    }
}

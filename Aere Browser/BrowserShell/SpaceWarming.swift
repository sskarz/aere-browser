//
//  SpaceWarming.swift
//  Aere Browser
//
//  (#660) A switch between Spaces shows the target's page at once because the page is ready before the switch lands:
//    • the selected tab of the Space on each side of the current one is kept loaded ("warm", at most two per window;
//      woken `neighbourDelay` after a switch / restore so the current page's own load goes first);
//    • when a swipe is claimed or a click / command slide begins, the target's selected tab is woken if it still
//      isn't, and its live web view is put in the page card (`WebViewHostContainerView.beginSpacePreview`) so WebKit
//      treats it as visible and paints it while the slide runs;
//    • a warm neighbour is never hibernated by the idle sweep (`Workspace.warmItemIDs`) but is NOT counted as shown
//      for memory pressure: `MemoryPressureUnloader` may still drop it, and no warming happens while macOS reports
//      pressure.
//  Under the XCTest host nothing is warmed unless a test sets `SpaceWarming.enabledUnderTests` (existing tests open
//  tabs with real addresses in other Spaces and must not load them).
//

import AppKit
import Foundation

@MainActor
enum SpaceWarming {
    /// Tests: turn warming and live page previews on under the XCTest host.
    static var enabledUnderTests = false
    /// Seconds after a switch (or restore) before the neighbours are woken.
    static let neighbourDelay: TimeInterval = 1.0
    static var isEnabled: Bool { !AereLaunchOptions.current.isXCTestHost || enabledUnderTests }
    /// (Claim cost) Tests: build the neighbours' sidebar previews ahead of a swipe under the XCTest host.
    static var preparesPreviewsUnderTests = false
    /// Seconds without a change to the sidebar, Spaces, layout or look before the neighbours' previews are built.
    static var previewPrepareDelay: TimeInterval = 0.3
    static var preparesPreviews: Bool { !AereLaunchOptions.current.isXCTestHost || preparesPreviewsUnderTests }
}

extension BrowserWindowController {
    /// The plain tab `space` would show when switched to (nil for an Easel, Note, Split View pane or nothing).
    func previewableItem(in space: Space) -> SidebarItem? {
        guard let id = space.selectedItemID, let item = workspace.items[id], item.kind == .tab, item.isSelectable,
              workspace.isItem(item, visibleIn: space), workspace.splitGroup(containing: id) == nil else { return nil }
        return item
    }

    /// Wakes `space`'s selected tab (no effect on a tab that is loaded); returns it.
    @discardableResult
    func warmSelectedTab(of space: Space) -> BrowserTabHandle? {
        guard SpaceWarming.isEnabled, space.id != currentSpaceID, let item = previewableItem(in: space),
              let tab = workspace.tab(for: item) else { return nil }
        if !tab.isLoaded {
            tab.wake()
            warmWakeCount += 1
        }
        return tab
    }

    /// The selected tabs of the Spaces either side of this window's current one (never the current one's).
    var neighbourWarmIDs: Set<UUID> {
        guard SpaceWarming.isEnabled else { return [] }
        return Set([-1, 1].compactMap { swipeTarget($0) }.compactMap { previewableItem(in: $0)?.id })
    }

    /// (#667) The tab whose live page a slide shows in the card now.
    var previewedItemIDs: Set<UUID> {
        guard let id = rootView.container.spacePreviewTab?.id else { return [] }
        return [id]
    }

    /// Wakes the neighbours' selected tabs after `neighbourDelay` (a later call replaces an earlier one).
    func scheduleNeighbourWarming() {
        neighbourWarmWork?.cancel()
        neighbourWarmWork = nil
        guard SpaceWarming.isEnabled else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.warmNeighboursNow() }
        }
        neighbourWarmWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + SpaceWarming.neighbourDelay, execute: work)
    }

    /// Wakes the neighbours now, unless macOS reports memory pressure.
    func warmNeighboursNow() {
        neighbourWarmWork?.cancel()
        neighbourWarmWork = nil
        guard SpaceWarming.isEnabled, !isIncognito || workspace.visibleSpaces.count > 1 else { return }
        if AereAppController.shared.memoryPressure.level != .normal { return }
        for direction in [-1, 1] {
            if let space = swipeTarget(direction) { warmSelectedTab(of: space) }
        }
    }

    /// A slide towards `space` begins: its tab is woken and its live page goes into the card.
    func beginSpacePagePreview(for space: Space, direction: Int) {
        guard SpaceWarming.isEnabled else { return }
        // The live page when the target has one, else the paper face (Easel, Note, Split View, start page): the push
        // always has something to bring in.
        let tab = warmSelectedTab(of: space)
        // (Round 3 QA) An Easel's canvas and the start page (an empty Space) are drawn on the paper, not the card: the
        // blank face that comes in is that colour, so landing swaps nothing but the content.
        let kind = space.selectedItemID.flatMap { workspace.items[$0] }?.kind
        let onPaper = kind == .easel || (kind == nil && workspace.todayItems(in: space).isEmpty)
        if rootView.container.beginSpacePush(tab: tab, direction: direction, face: onPaper ? AereTheme.Swatch.paper : AereTheme.Swatch.card) {
            pagePreviewCount += 1
        }
    }
}

//
//  SpaceWarming.swift
//  Aere Browser
//
//  (#660) A switch between Spaces shows the target's page at once because the page is ready before the switch lands:
//    • the selected tab of the Space on each side of the current one is kept loaded ("warm", one per neighbour, or the
//      panes of the Split View it shows (2026-12-17); woken `neighbourDelay` after a switch / restore so the current
//      page's own load goes first);
//    • when a swipe is claimed or a click / command slide begins, the target's selected tab is woken if it still
//      isn't, and its live web view is put in the page card (`WebViewHostContainerView.beginSpacePush`) so WebKit
//      treats it as visible and paints it while the slide runs;
//    • a warm neighbour is never hibernated by the idle sweep (`Workspace.warmItemIDs`) but is NOT counted as shown
//      for memory pressure: `MemoryPressureUnloader` may still drop it, and no warming happens while macOS reports
//      pressure.
//  Under the XCTest host nothing is warmed unless a test sets `SpaceWarming.enabledUnderTests` (existing tests open
//  tabs with real addresses in other Spaces and must not load them).
//

import AppKit
import Foundation
import os

private let spaceWarmingLog = Logger(subsystem: "com.sanskarthapa.Aere-Browser", category: "media")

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

    /// The selected tabs of the Spaces either side of this window's current one (never the current one's); for one
    /// showing a Split View, its panes (2026-12-17: a restored window's first slide there brought blank panes).
    var neighbourWarmIDs: Set<UUID> {
        guard SpaceWarming.isEnabled else { return [] }
        return Set([-1, 1].compactMap { swipeTarget($0) }.flatMap { space -> [UUID] in
            if let item = previewableItem(in: space) { return [item.id] }
            return splitPaneIDs(of: space)
        })
    }

    /// The panes of the Split View `space` shows when switched to, by id (nothing is made or woken). Empty: none, or it
    /// opens on its project's page.
    func splitPaneIDs(of space: Space) -> [UUID] {
        guard space.id != currentSpaceID, let selected = space.selectedItemID,
              let group = workspace.splitGroup(containing: selected), group.spaceID == space.id, group.itemIDs.count > 1,
              let item = workspace.items[selected], item.isSelectable, workspace.isItem(item, visibleIn: space),
              !showsAgentsPage(space) else { return [] }
        return group.itemIDs
    }

    /// (#667) The tab whose live page a slide shows in the card now.
    var previewedItemIDs: Set<UUID> {
        var ids = Set(rootView.container.spacePreviewSplitTabs.map(\.id))
        if let id = rootView.container.spacePreviewTab?.id { ids.insert(id) }
        return ids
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
            guard let space = swipeTarget(direction) else { continue }
            // (2026-12-17) A neighbour showing a Split View has its panes loaded; one showing a Sketchbook or a note has
            // its view ready for the push.
            if splitPaneIDs(of: space).isEmpty { warmSelectedTab(of: space) } else { _ = splitLayout(of: space) }
            _ = restView(of: space, creating: true)
        }
    }

    /// A slide towards `space` begins: its tab is woken and its live page goes into the card.
    func beginSpacePagePreview(for space: Space, direction: Int) {
        guard SpaceWarming.isEnabled else { return }
        // (2026-12-17) Leaving a project's page: its picture is taken now, at the claim, not in the landing frame.
        if showsProjectDesk, projectPageCapturedAtClaim != currentSpaceID {
            captureProjectPageForPush()
            noteChatTypedIn()
            projectPageCapturedAtClaim = currentSpaceID
        }
        // The live page when the target has one, else the paper face (Easel, Note, Split View, start page): the push
        // always has something to bring in.
        // (2026-12-17) A project's page shows there, not its selected tab: no page comes in (and none is woken for it).
        let tab = showsAgentsPage(space) ? nil : warmSelectedTab(of: space)
        // (Round 3 QA) An Easel's canvas and the start page (an empty Space) are drawn on the paper, not the card: the
        // blank face that comes in is that colour, so landing swaps nothing but the content.
        let kind = space.selectedItemID.flatMap { workspace.items[$0] }?.kind
        let onPaper = kind == .easel || (kind == nil && workspace.todayItems(in: space).isEmpty)
        // (2026-12-17, no pop-in) Not a page: the push brings in what the Space shows at rest (its Sketchbook's canvas, its
        // note, the start page), so the card changes nothing when the slide lands.
        let split = tab == nil ? splitLayout(of: space) : nil
        let rest = tab != nil || split != nil ? nil
            : showsAgentsPage(space) ? projectPageSnapshotView(for: space) : restView(of: space, creating: false)
        let videoTarget = split.map { Set($0.tabs.map(\.id)) } ?? Set(tab.map { [$0.id] } ?? [])
        // (2026-12-17) WebKit's video-only presentation leaves the web view out of any window, so the page goes into the
        // card first and the video comes back to a web view already in place (given back first, WebKit placed it for
        // one frame at the window's edge, over the sidebar). The lens fallback holds the web view itself in the panel:
        // that one comes back before the push can take it.
        let returnsBeforePush = autoPictureInPicture.miniplayer.presentation == .lens
        if returnsBeforePush { returnVideoForPush(showing: videoTarget) }
        if rootView.container.beginSpacePush(tab: tab, direction: direction,
                                             face: onPaper ? AereTheme.Swatch.paper : AereTheme.Swatch.card, borrowing: rest,
                                             split: split) {
            pagePreviewCount += 1
        }
        if !returnsBeforePush { returnVideoForPush(showing: videoTarget) }
    }

    /// (2026-12-17) The Split View `space` shows when switched to (its selected tab is a pane of it), as the card will lay
    /// it out, its panes' tabs woken (as selecting it wakes them). nil: not a Split View, or the Space shows its project's
    /// page.
    func splitLayout(of space: Space) -> SplitContainerView.Layout? {
        guard SpaceWarming.isEnabled, space.id != currentSpaceID, !showsAgentsPage(space), let selected = space.selectedItemID,
              let item = workspace.items[selected], item.isSelectable, workspace.isItem(item, visibleIn: space),
              let group = workspace.splitGroup(containing: selected), group.spaceID == space.id else { return nil }
        let tabs = group.itemIDs.compactMap { workspace.items[$0] }.compactMap { workspace.tab(for: $0) }
        guard tabs.count == group.itemIDs.count, tabs.count > 1 else { return nil }
        for tab in tabs where !tab.isLoaded {
            tab.wake()
            warmWakeCount += 1
        }
        return .init(tabs: tabs, fractions: group.fractions, focusedIndex: group.itemIDs.firstIndex(of: selected) ?? 0,
                     kind: group.layout, gridFractions: group.gridFractions)
    }

    /// (2026-12-17, no pop-in) A video playing in the miniplayer that the slide's target shows goes back into its page at
    /// the claim, so the page lands with its video, not WebKit's "playing in picture in picture" placeholder for a
    /// moment. While the slide runs both Spaces count as shown; a cancelled slide puts it back
    /// (`settleVideoAfterCancelledPush`), a landing pops out what was left behind (`refreshSelection`).
    func returnVideoForPush(showing target: Set<UUID>) {
        let playing = autoPictureInPicture.miniplayer.activeOrPendingItemID
        spaceWarmingLog.debug("slide return: active=\(playing != nil) targeted=\(playing.map(target.contains) ?? false) away=\(self.isAwayFromScreen)")
        guard !target.isEmpty, !isAwayFromScreen, AereSettings.shared.autoPictureInPicture,
              let active = autoPictureInPicture.miniplayer.activeOrPendingItemID, target.contains(active) else { return }
        videoPushTarget = target
        autoPictureInPicture.hidesNextReturn = true
        autoPictureInPicture.update(displayed: autoPictureInPictureShown, workspace: workspace, enabled: true)
        autoPictureInPicture.hidesNextReturn = false
    }

    /// (2026-12-17) First thing at a slide's claim, before any of the slide is built: when the target will take its video
    /// back from the miniplayer (`returnVideoForPush`, later in the claim), the panel goes clear now and, with
    /// `commitsNow`, that is sent to the screen at once: WebKit's hand-over (a black frame in the panel) lands while the
    /// claim is still running, before the claim's own commit. Only committed when no slide came down in this turn (a
    /// flush then would show its landing before AppKit's layout pass).
    func hideMiniplayerBeforeSlide(to space: Space, commitsNow: Bool) {
        guard SpaceWarming.isEnabled, !isAwayFromScreen, AereSettings.shared.autoPictureInPicture,
              let active = autoPictureInPicture.miniplayer.activeOrPendingItemID, space.id != currentSpaceID else { return }
        let target: [UUID] = showsAgentsPage(space) ? [] : previewableItem(in: space).map { [$0.id] } ?? splitPaneIDs(of: space)
        guard target.contains(active), autoPictureInPicture.miniplayer.hideBeforeReturn(of: active) else { return }
        spaceWarmingLog.debug("slide claim: miniplayer hidden first, committed=\(commitsNow)")
        if commitsNow { CATransaction.flush() }
    }

    /// The slide that brought a video back was cancelled, aborted or turned to the other side: what the window shows
    /// decides again.
    func settleVideoAfterCancelledPush() {
        guard !videoPushTarget.isEmpty else { return }
        videoPushTarget = []
        autoPictureInPicture.update(displayed: autoPictureInPictureShown, workspace: workspace,
                                    enabled: AereSettings.shared.autoPictureInPicture)
    }

    /// (2026-12-17) `space` opens on its Agents side: switching there shows the open project's page, or a chat, not its tab.
    /// (Until the projects are read, whether one is open isn't known.)
    func showsAgentsPage(_ space: Space) -> Bool {
        !isIncognito && AereSettings.shared.agentsEnabled && ProjectSides.side(of: space.id) == .agents
            && (AereProjects.isLoaded || openProject(in: space) != nil)
    }

    /// (2026-12-17) The view `space` shows in the card at rest when that isn't a page: its selected Sketchbook's canvas,
    /// its selected note's editor, or (nothing to select) the start page. nil for a page, a Split View, a project's
    /// Agents side, or a canvas or editor this window hasn't made yet (`creating` makes it, as selecting it would:
    /// neighbour warming does, so the slide's claim never builds one).
    func restView(of space: Space, creating: Bool) -> NSView? {
        if !isIncognito, AereSettings.shared.agentsEnabled, ProjectSides.side(of: space.id) == .agents { return nil }
        if let id = space.selectedItemID, let item = workspace.items[id], item.isSelectable,
           workspace.isItem(item, visibleIn: space) {
            switch item.kind {
            case .easel:
                return creating ? easelCanvas(for: id) : easelCanvases[id]
            case .note:
                guard let editor = creating ? noteEditor(for: id) : noteEditors[id] else { return nil }
                editor.reloadIfStale(workspace.noteDocument(id))  // what selecting it shows
                return editor
            default:
                return nil
            }
        }
        guard workspace.todayItems(in: space).isEmpty else { return nil }
        return rootView.container.startPageForPush()
    }
}

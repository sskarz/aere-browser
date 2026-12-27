//
//  SpacePreviewPreparation.swift
//  Aere Browser
//
//  (Claim cost) The event that claims a two-finger swipe used to build the next Space's preview on the spot: its
//  sidebar (`aere.spaceSwipePreview`, every visible row), the two look overlays and the target's page. Measured in the
//  test host with 30 pinned + 30 Today tabs that was 28-52 ms of main-thread time in one scroll event, two or three
//  frames exactly when the fingers start moving, so the sidebar jumped behind them and then caught up.
//
//  Now the previews of the Space on each side of the current one are built ahead of time, hidden in the window
//  (attaching a few hundred row views to a window was 5.5 ms of the claim by itself; the overlays join at the claim):
//    • `SpaceWarming.previewPrepareDelay` (0.3 s) after the sidebar, a Space, the layout or the look last changed
//      (`schedulePreviewPreparation`, debounced: a burst of changes builds once, nothing runs while idle). That
//      includes the switch a swipe ends with, so the next swipe finds both sides ready.
//  The claim then only looks the stock up, checks it, and puts the views in the window. A stock is used only if its
//  `PreviewKey` equals the key of a fresh build made at that moment (rows, tabs, names, selection, Space dots, the
//  Space's look, the sidebar's size and position, the window's size, appearance), so a stock can never show anything a
//  fresh build would not; if it differs (or there is none: a far Space reached by a dot click, a change in the last
//  0.6 s) the preview is built on the spot as before.
//  At most two previews per window; none with one Space, in an incognito window with one Space, under memory pressure
//  or while the window isn't on screen.
//

import AppKit
import Foundation

/// A stock preview: the next Space's sidebar (hidden, in the window) and look overlays (not yet in it).
@MainActor
final class PreparedSpacePreview {
    let key: PreviewKey
    let clip: SlideClipView
    let ghost: SidebarView
    let sidebarOverlay: SpaceLookOverlayView
    let ringOverlay: SpaceLookOverlayView
    let rowCount: Int

    init(key: PreviewKey, clip: SlideClipView, ghost: SidebarView, sidebarOverlay: SpaceLookOverlayView,
         ringOverlay: SpaceLookOverlayView, rowCount: Int) {
        self.key = key
        self.clip = clip
        self.ghost = ghost
        self.sidebarOverlay = sidebarOverlay
        self.ringOverlay = ringOverlay
        self.rowCount = rowCount
    }

    /// Ends the sidebar's row observations; the views go with the last reference.
    func discard() {
        ghost.tearDownPreview()
        sidebarOverlay.removeFromSuperview()
        ringOverlay.removeFromSuperview()
        clip.removeFromSuperview()
    }
}

/// Everything a preview is built from. Equal keys, identical previews.
struct PreviewKey: Equatable {
    var spaceID: UUID
    var name: String
    var look: SpaceLook
    var appearance: NSAppearance.Name?
    var content: PreviewSignature
    var selectedTab: ObjectIdentifier?
    var sidebarBounds: CGSize
    var isAcross: Bool
    var headerInset: CGFloat
    var showsEaselButton: Bool
    var canvas: CGSize
    var bezelOrigin: CGPoint
    var bezelSize: CGSize
    var bezelThickness: CGFloat
    var systemDark: Bool
}

/// The part of a `SidebarContent` its rows are drawn from (tab rows also follow their tab live, which no stock needs).
struct PreviewSignature: Equatable {
    struct Row: Equatable {
        var id: UUID
        var tag: Int
        var name: String
        var flag: Bool
        var tab: ObjectIdentifier?
        var depth: Int
        var home: URL?
        var unread: Bool
        var live: LiveFolderStatus?
    }
    var favorites: [ObjectIdentifier]
    var pinned: [Row]
    var today: [Row]
    var spaces: [SidebarContent.SpaceEntry]
    var currentSpaceID: UUID?
    var profileName: String
    var isIncognito: Bool
    var selectedID: UUID?
    var splitIDs: Set<UUID> = []
    /// (2026-12-17) The Agents side's projects and chats: a stock made before they changed is stale.
    var project: ProjectSectionModel?
    var devices: [SidebarDevice] = []
}

extension SidebarContent {
    /// The project section without the chats' times (a chat that hasn't ended a turn since launch reads "now" each
    /// time, which would make every stock stale).
    static func stable(_ project: ProjectSectionModel) -> ProjectSectionModel {
        var copy = project
        for index in copy.chats.indices { copy.chats[index].at = .distantPast }
        return copy
    }

    var previewSignature: PreviewSignature {
        func row(_ entry: PinnedRow) -> PreviewSignature.Row {
            var row = PreviewSignature.Row(id: entry.id, tag: 0, name: "", flag: false, tab: nil, depth: entry.depth,
                                           home: entry.homeURL, unread: entry.liveUnread, live: entry.live)
            switch entry.kind {
            case .tab(let tab): row.tag = 0; row.tab = ObjectIdentifier(tab)
            case .folder(let name, let expanded): row.tag = 1; row.name = name; row.flag = expanded
            case .easel(let name): row.tag = 2; row.name = name
            case .note(let name): row.tag = 3; row.name = name
            case .agentChat(let name): row.tag = 4; row.name = name
            case .learn: row.tag = 5
            }
            return row
        }
        return PreviewSignature(favorites: favorites.map(ObjectIdentifier.init), pinned: pinned.map(row),
                                today: today.map(row), spaces: spaces, currentSpaceID: currentSpaceID,
                                profileName: profileName, isIncognito: isIncognito, selectedID: selectedID,
                                splitIDs: splitIDs, project: project.map(Self.stable), devices: devices)
    }
}

extension SpaceSlideController {
    /// The stock for `space` if it is still what a fresh build would be; a stale one for the same Space is dropped.
    func takePrepared(for space: Space, matching key: PreviewKey) -> PreparedSpacePreview? {
        guard let side = prepared.first(where: { $0.value.key.spaceID == space.id }) else { return nil }
        let stock = prepared.removeValue(forKey: side.key)
        if stock?.key == key { return stock }
        stock?.discard()
        return nil
    }

    /// Builds the stock for any side that lacks a current one (and drops a stock whose Space is no longer there).
    func prepareNeighbours() {
        prepareWork?.cancel()
        prepareWork = nil
        guard SpaceWarming.preparesPreviews, mode == .idle, let owner, let root, let window = root.window,
              window.isVisible, !window.isMiniaturized else { return }
        let pressure = AereAppController.shared.memoryPressure.level != .normal
        // (Round 3) With two Spaces both sides lead to the same one: one stock serves either side (a preview's side is
        // only its frame in `apply`), so the second side builds nothing.
        var handled: Set<UUID> = []
        for side in [-1, 1] {
            guard let space = owner.swipeTarget(side), !handled.contains(space.id), let inputs = previewInputs(for: space) else {
                dropPrepared(side)
                continue
            }
            handled.insert(space.id)
            if let stock = prepared[side], stock.key == inputs.key {
                placeAboveSidebar(stock.clip)
                continue
            }
            dropPrepared(side)
            if pressure { continue }
            prepared[side] = makePreview(for: space, inputs: inputs)
            notePrepared()
        }
    }

    private func dropPrepared(_ side: Int) {
        guard let stock = prepared.removeValue(forKey: side) else { return }
        stock.discard()
    }

    /// Builds the stock after `SpaceWarming.previewPrepareDelay` of quiet (a later call replaces an earlier one).
    func schedulePreviewPreparation() {
        prepareWork?.cancel()
        prepareWork = nil
        guard SpaceWarming.preparesPreviews, let owner, owner.swipeTarget(-1) != nil || owner.swipeTarget(1) != nil else {
            discardPrepared()
            return
        }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.prepareNeighbours() }
        }
        prepareWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + SpaceWarming.previewPrepareDelay, execute: work)
    }

    /// Drops every stock and the pending build (the window closes, preparation is off, there is no Space to go to).
    func discardPrepared() {
        prepareWork?.cancel()
        prepareWork = nil
        for side in Array(prepared.keys) { dropPrepared(side) }
    }
}

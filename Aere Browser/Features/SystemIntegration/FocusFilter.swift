//
//  FocusFilter.swift
//  Aere Browser
//
//  (Gap round 2026-12-10) The macOS Focus filter: a Focus can name a Space (and ask for the other Spaces' audio to
//  be muted). While the filter applies, every non-private window showing a Space of that profile switches to it;
//  when the Focus ends (the system runs the filter again with no Space) each window goes back to where it was, unless
//  the user moved it somewhere else meanwhile. Tests drive `FocusFilterController` / the intent's `perform()` with
//  no real Focus.
//
//  Left out (decisions in docs/features/system-2026-12-10.md): hiding the other Spaces' dots (it needs sidebar
//  changes), windows opened while the filter is on (they open on the Space they would have anyway), and a filter that
//  is still on when the app quits (the system sends it again when the app next runs).
//

import AppIntents
import AppKit
import Foundation

nonisolated struct AereFocusFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Show a Space"
    static let description = IntentDescription("Shows a Space in Aere Browser while this Focus is on.")

    @Parameter(title: "Space") var space: SpaceEntity?
    @Parameter(title: "Mute Other Spaces", default: false) var muteOtherSpaces: Bool

    init() {}
    init(space: SpaceEntity?, muteOtherSpaces: Bool = false) {
        self.space = space
        self.muteOtherSpaces = muteOtherSpaces
    }

    var displayRepresentation: DisplayRepresentation {
        guard let space else { return DisplayRepresentation(title: "Aere Browser", subtitle: "No Space chosen") }
        return DisplayRepresentation(title: "\(space.name)", subtitle: muteOtherSpaces ? "Other Spaces muted" : nil)
    }

    func perform() async throws -> some IntentResult {
        let id = space?.id
        let mute = muteOtherSpaces
        await MainActor.run { SystemIntegration.shared.focus.apply(spaceID: id, muteOthers: mute) }
        return .result()
    }
}

@MainActor
final class FocusFilterController {
    struct Applied: Equatable {
        let spaceID: UUID
        let muteOthers: Bool
    }

    /// The filter in force (nil: none).
    private(set) var active: Applied?
    /// (#1206) A filter the system delivered before the workspace existed (a Focus that was on when the app was launched
    /// by it): applied as soon as the session's workspace opens, not dropped.
    private(set) var pending: Applied?
    /// What each window showed before the filter switched it (kept by the window's identity).
    private var remembered: [(window: WeakWindow, spaceID: UUID)] = []
    /// Tabs this filter muted (it unmutes only those, and only if they are still muted).
    private var mutedItems: Set<UUID> = []
    /// How many times a filter was applied / cleared (tests read them).
    private(set) var appliedCount = 0
    private(set) var endedCount = 0
    private var muteWatcher: MuteWatcher?
    private var windowObserver: NSObjectProtocol?

    private struct WeakWindow {
        weak var controller: BrowserWindowController?
    }

    init() {
        // (#1207) A window that appears while the Focus is on (⌘N, a link from another app, a restored window) shows the
        // Focus Space too, and goes back with the others when the Focus ends.
        windowObserver = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeMainNotification, object: nil,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.adoptNewWindows() }
        }
    }

    /// The Focus turned on (or changed its filter) with `spaceID`, or ended (nil, or a Space that no longer exists).
    func apply(spaceID: UUID?, muteOthers: Bool) {
        guard let workspace = SystemIntegration.shared.workspace else {
            pending = spaceID.map { Applied(spaceID: $0, muteOthers: muteOthers) }
            return
        }
        pending = nil
        guard let spaceID, let target = workspace.space(spaceID) else {
            end()
            return
        }
        appliedCount += 1
        active = Applied(spaceID: spaceID, muteOthers: muteOthers)
        adoptNewWindows()
        // Windows the filter already moved follow a new filter, whatever profile it names.
        for entry in remembered {
            if let window = entry.window.controller, window.currentSpaceID != spaceID,
               AereAppController.shared.browserControllers.contains(where: { $0 === window }) { window.switchToSpace(spaceID) }
        }
        updateMuting(muteOthers, keeping: target, in: workspace)
        watchMuting(muteOthers, in: workspace)
    }

    /// Windows opened since the filter began (same profile, not private) are remembered and shown the Focus Space.
    func adoptNewWindows() {
        guard let active, let workspace = SystemIntegration.shared.workspace, let target = workspace.space(active.spaceID) else { return }
        for window in AereAppController.shared.browserControllers where !window.isIncognito {
            guard !remembered.contains(where: { $0.window.controller === window }),
                  window.currentSpace.profileID == target.profileID else { continue }
            remembered.append((WeakWindow(controller: window), window.currentSpaceID))
            if window.currentSpaceID != active.spaceID { window.switchToSpace(active.spaceID) }
        }
    }

    /// (#1204) The Focus ended: windows return to where they were (unless the user moved them), tabs this filter muted sound again.
    func end() {
        pending = nil
        let hadFilter = active != nil || !remembered.isEmpty || !mutedItems.isEmpty
        if let workspace = SystemIntegration.shared.workspace {
            for entry in remembered {
                guard let window = entry.window.controller,
                      AereAppController.shared.browserControllers.contains(where: { $0 === window }),
                      window.currentSpaceID == active?.spaceID, workspace.space(entry.spaceID) != nil else { continue }
                window.switchToSpace(entry.spaceID)
            }
            updateMuting(false, keeping: nil, in: workspace)
        }
        watchMuting(false, in: nil)
        remembered.removeAll()
        mutedItems.removeAll()
        active = nil
        if hadFilter { endedCount += 1 }
    }

    /// Forgets everything without touching a window (a new session, the app quits).
    func reset() {
        watchMuting(false, in: nil)
        remembered.removeAll()
        mutedItems.removeAll()
        active = nil
        pending = nil
        appliedCount = 0
        endedCount = 0
    }

    /// The session's workspace just opened: a filter that was waiting for it takes effect now.
    /// Keeps `waiting` as the filter waiting to be applied (no workspace yet, or until the next turn; #1211).
    func hold(_ waiting: Applied?) { pending = waiting }

    func restorePending(_ waiting: Applied?) {
        guard let waiting else { return }
        apply(spaceID: waiting.spaceID, muteOthers: waiting.muteOthers)
    }

    /// (#1208) While "mute other Spaces" is on, tabs opened (or moved) later are muted / unmuted too.
    func refreshMuting() {
        guard let active, active.muteOthers, let workspace = SystemIntegration.shared.workspace,
              let target = workspace.space(active.spaceID) else { return }
        mutedItems = mutedItems.filter { workspace.items[$0] != nil }
        updateMuting(true, keeping: target, in: workspace)
    }

    private func watchMuting(_ on: Bool, in workspace: Workspace?) {
        if let muteWatcher, let old = muteWatcher.workspace {
            if on, old === workspace { return }
            old.removeObserver(muteWatcher)
            self.muteWatcher = nil
        }
        guard on, let workspace else { return }
        let watcher = MuteWatcher(owner: self, workspace: workspace)
        workspace.addObserver(watcher)
        muteWatcher = watcher
    }

    private func updateMuting(_ muteOthers: Bool, keeping target: Space?, in workspace: Workspace) {
        if muteOthers, let target {
            for item in workspace.items.values
            where item.kind == .tab && item.profileID == target.profileID && item.spaceID != nil && item.spaceID != target.id {
                guard let tab = item.tab, !tab.state.isAudioMuted else { continue }
                tab.setAudioMuted(true)
                mutedItems.insert(item.id)
            }
            // A tab the filter muted that now belongs to the shown Space sounds again.
            for id in mutedItems where workspace.items[id]?.spaceID == target.id {
                if let tab = workspace.items[id]?.tab, tab.state.isAudioMuted { tab.setAudioMuted(false) }
                mutedItems.remove(id)
            }
        } else {
            for id in mutedItems {
                if let tab = workspace.items[id]?.tab, tab.state.isAudioMuted { tab.setAudioMuted(false) }
            }
            mutedItems.removeAll()
        }
    }

    /// Follows the workspace to keep the mute current; it shows nothing (see `SpotlightIndexer.Watcher`, #1201).
    private final class MuteWatcher: WorkspaceObserver {
        private weak var owner: FocusFilterController?
        weak var workspace: Workspace?
        let currentSpaceID = UUID()
        var selectedItemID: UUID? { nil }
        var displayedItemIDs: [UUID] { [] }
        var neighbourWarmIDs: Set<UUID> { [] }
        var previewedItemIDs: Set<UUID> { [] }

        init(owner: FocusFilterController, workspace: Workspace) {
            self.owner = owner
            self.workspace = workspace
        }

        func workspaceDidChange(_ workspace: Workspace) { owner?.refreshMuting() }
        func workspace(_ workspace: Workspace, shouldSelect itemID: UUID) {}
        func workspace(_ workspace: Workspace, closeRequestedFor itemID: UUID) {}
        func workspace(_ workspace: Workspace, peek url: URL, from itemID: UUID) {}
        func workspace(_ workspace: Workspace, mediaDidChangeFor itemID: UUID) { owner?.refreshMuting() }
        func workspace(_ workspace: Workspace, noteTitleDidChange id: UUID) {}
    }
}

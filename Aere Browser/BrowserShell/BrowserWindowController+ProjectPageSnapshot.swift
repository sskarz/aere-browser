//
//  BrowserWindowController+ProjectPageSnapshot.swift
//  Aere Browser
//
//  (2026-12-17, "no pop-in when switching Spaces") A Space on its Agents side shows its project's page or a chat, which
//  lives in the window's one desk (`ProjectDeskView`, the agent pane's chat hosted in it). The desk can't come in with the
//  Space slide (it is set up for one project at a time and moving it would change the agent pane), so the slide used
//  to bring in the Space's selected web page and swap to the project page a turn after landing.
//  Now a picture of the project page is taken when its Space is left (at the slide's claim, or in `performSwitch` for a
//  switch without a slide), and the slide back brings that picture in; the landing shows the real page under it in the
//  same frame (`showAgentsPageNow`). Kept for the last two project Spaces only, dropped once its Space shows again, and
//  only used while nothing it shows has changed (the card's size, appearance and scale, the project, its chats' phases
//  and lengths; no agent working) and it is under half an hour old. None are kept under memory pressure.
//

import AppKit
import Foundation
import QuartzCore
import WebKit

/// A project page as it was when its Space was left.
struct ProjectPageSnapshot {
    var image: NSImage
    var key: Key
    var taken: CFTimeInterval

    /// What the picture shows: a picture whose key differs from the page's now would swap at landing.
    struct Key: Equatable {
        var size: CGSize
        var scale: CGFloat
        var dark: Bool
        /// Nil: a chat outside projects.
        var projectID: UUID?
        /// Each of the project's chats, or the plain one (none: the new chat page): its id, phase, number of entries and name.
        var chats: [String]
    }
}

extension BrowserWindowController {
    /// At most this many pictures per window (each is a card-sized bitmap at the screen's scale).
    static let projectPageSnapshotLimit = 2
    /// A picture older than this is not used (what it shows may have changed in ways the key doesn't see).
    static let projectPageSnapshotMaxAge: CFTimeInterval = 1800

    /// What `spaceID`'s project page shows now, as far as a picture goes (nil: no picture should stand for it, e.g. an
    /// agent is working and its page keeps changing).
    func projectPageKey(for spaceID: UUID) -> ProjectPageSnapshot.Key? {
        guard hasAgentPaneController, let space = workspace.space(spaceID) else { return nil }
        let project = openProject(in: space)?.id
        let plain = agentPaneController.deskChat(in: space).flatMap { $0.isNewChat ? nil : $0 }
        // (The new chat box: its words and its Recent list change from other Spaces too. The landing fades it in.)
        guard project != nil || plain != nil else { return nil }
        var chats: [String] = []
        for chat in ProjectSpaces.allChats where project == nil ? chat === plain : chat.projectSpaceID == project {
            switch chat.phase {
            case .idle, .ready, .resting, .closed, .failed: break
            default: return nil  // working: its page changes while away
            }
            chats.append("\(ObjectIdentifier(chat).hashValue) \(chat.phase) \(chat.entries.count) \(chat.isNaming) \(chat.title ?? "")")
        }
        return .init(size: rootView.container.spacePushContentSize, scale: window?.backingScaleFactor ?? 1,
                     dark: AereTheme.Swatch.isDark(rootView.effectiveAppearance), projectID: project, chats: chats.sorted())
    }

    /// Keeps a picture of the project page on screen now (nothing when the card doesn't show one).
    func captureProjectPageForPush() {
        if AereAppController.shared.memoryPressure.level != .normal {
            projectPageSnapshots.removeAll()
            return
        }
        projectPageSnapshots[currentSpaceID] = nil
        guard SpaceWarming.isEnabled, showsProjectDesk, let desk = projectDeskStorage, desk.window != nil,
              desk.superview != nil, desk.bounds.size == rootView.container.spacePushContentSize,
              !Self.containsWebView(desk), let key = projectPageKey(for: currentSpaceID),
              let rep = desk.bitmapImageRepForCachingDisplay(in: desk.bounds) else { return }
        let start = CACurrentMediaTime()
        desk.cacheDisplay(in: desk.bounds, to: rep)
        let image = NSImage(size: desk.bounds.size)
        image.addRepresentation(rep)
        projectPageSnapshots[currentSpaceID] = ProjectPageSnapshot(image: image, key: key, taken: start)
        while projectPageSnapshots.count > Self.projectPageSnapshotLimit,
              let oldest = projectPageSnapshots.min(by: { $0.value.taken < $1.value.taken })?.key {
            projectPageSnapshots.removeValue(forKey: oldest)
        }
        lastProjectPageSnapshotSeconds = CACurrentMediaTime() - start
    }

    /// The picture of `space`'s project page for the push (nil: none, or no longer what the page would look like).
    func projectPageSnapshotView(for space: Space) -> NSView? {
        guard let snapshot = projectPageSnapshots[space.id] else { return nil }
        guard CACurrentMediaTime() - snapshot.taken < Self.projectPageSnapshotMaxAge,
              snapshot.key == projectPageKey(for: space.id) else {
            projectPageSnapshots.removeValue(forKey: space.id)
            return nil
        }
        let view = NSImageView(frame: NSRect(origin: .zero, size: snapshot.key.size))
        view.image = snapshot.image
        view.imageScaling = .scaleAxesIndependently
        view.setAccessibilityElement(false)
        return view
    }

    /// A web view (an artifact open beside the chat) draws blank in a picture: such a page gets none.
    private static func containsWebView(_ view: NSView) -> Bool {
        view is WKWebView || view.subviews.contains { containsWebView($0) }
    }
}

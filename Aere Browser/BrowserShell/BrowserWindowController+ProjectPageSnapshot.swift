//
//  BrowserWindowController+ProjectPageSnapshot.swift
//  Aere Browser
//
//  (2026-12-17, "no pop-in when switching Spaces") A project Space on its Agents side shows the project's page, which
//  lives in the window's one desk (`ProjectDeskView`, the agent pane's chat hosted in it). The desk can't come in with the
//  Space slide (it is set up for one project at a time and moving it would change the agent pane), so the slide used
//  to bring in the Space's selected web page and swap to the project page a turn after landing.
//  Now a picture of the project page is taken when its Space is left (`performSwitch`), and the slide back brings that
//  picture in; the landing shows the real page under it in the same frame (`showProjectPageNow`). Kept for the last two
//  project Spaces only, and only used while the card has the same size, appearance and project.
//

import AppKit
import Foundation
import QuartzCore

/// A project page as it was when its Space was left.
struct ProjectPageSnapshot {
    var image: NSImage
    var size: CGSize
    var projectID: UUID
    var dark: Bool
    var taken: CFTimeInterval
}

extension BrowserWindowController {
    /// At most this many pictures per window (each is a card-sized bitmap at the screen's scale).
    static let projectPageSnapshotLimit = 2

    /// Keeps a picture of the project page on screen now (nothing when the card doesn't show one).
    func captureProjectPageForPush() {
        // Under memory pressure no pictures are kept (as no neighbour is warmed): the page comes up at landing instead.
        if AereAppController.shared.memoryPressure.level != .normal {
            projectPageSnapshots.removeAll()
            return
        }
        guard SpaceWarming.isEnabled, showsProjectDesk, let project = openProjectID, let desk = projectDeskStorage,
              desk.window != nil, desk.superview != nil, desk.bounds.width > 1, desk.bounds.height > 1,
              let rep = desk.bitmapImageRepForCachingDisplay(in: desk.bounds) else { return }
        let start = CACurrentMediaTime()
        desk.cacheDisplay(in: desk.bounds, to: rep)
        let image = NSImage(size: desk.bounds.size)
        image.addRepresentation(rep)
        projectPageSnapshots[currentSpaceID] = ProjectPageSnapshot(
            image: image, size: desk.bounds.size, projectID: project,
            dark: AereTheme.Swatch.isDark(rootView.effectiveAppearance), taken: start)
        while projectPageSnapshots.count > Self.projectPageSnapshotLimit,
              let oldest = projectPageSnapshots.min(by: { $0.value.taken < $1.value.taken })?.key {
            projectPageSnapshots.removeValue(forKey: oldest)
        }
        lastProjectPageSnapshotSeconds = CACurrentMediaTime() - start
    }

    /// The picture of `space`'s project page for the push (nil: none, or no longer what the page would look like).
    func projectPageSnapshotView(for space: Space) -> NSView? {
        guard let snapshot = projectPageSnapshots[space.id] else { return nil }
        guard snapshot.projectID == AereProjects.openProject(in: space.id),
              snapshot.size == rootView.container.spacePushContentSize,
              snapshot.dark == AereTheme.Swatch.isDark(rootView.effectiveAppearance) else {
            projectPageSnapshots.removeValue(forKey: space.id)
            return nil
        }
        let view = NSImageView(frame: NSRect(origin: .zero, size: snapshot.size))
        view.image = snapshot.image
        view.imageScaling = .scaleAxesIndependently
        view.setAccessibilityElement(false)
        return view
    }
}

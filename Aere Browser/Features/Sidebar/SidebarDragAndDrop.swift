//
//  SidebarDragAndDrop.swift
//  Aere Browser
//
//  (M9) Sidebar drag and drop: tab rows, folder rows, Easel rows and Favorites tiles are drag sources; the
//  sidebar is the drop destination. Drops land on a `SidebarDropTarget` (before / after a row or tile, into a
//  folder, the start or end of a section, or another Space's dot) and go through `Workspace.drop(_:on:in:)`,
//  which keeps the tab's web view (no reload) for same-profile moves.
//
//  In the app a drag is a real AppKit dragging session (`NSDraggingSource` / `NSDraggingDestination`) with a
//  private pasteboard type that carries the item id. Under the XCTest host the same rows track the drag
//  in-process instead (mouseDragged → drop target → indicator, mouseUp → drop), feeding the very same
//  target/drop code: an AppKit dragging session needs the real cursor and window server (it would put a drag
//  image on the user's screen and wait for the real mouse button). Lesson #77.
//
//  (M15a) A drag can also leave the sidebar: onto the page card (a Split View pane at the drop edge, see
//  SplitDropZone.swift), onto another browser window's sidebar (the tab moves there; same-profile moves keep the
//  live page), or out of the app (the pasteboard item also carries the page's URL and title, so Finder, Mail or a
//  text editor gets a link). In-process tracking routes the first two through `dragElsewhere`.
//

import AppKit
import Foundation
import SwiftUI

/// Where a dragged sidebar item lands.
enum SidebarDropTarget: Equatable, CustomStringConvertible {
    /// In the same container as the anchor (a row or tile), just before / after it.
    case before(UUID)
    case after(UUID)
    /// Inside a pinned folder at `index` (nil = at the end).
    case intoFolder(UUID, index: Int?)
    /// Top level of a section at `index` (nil = at the end). Favorites are the window's profile's.
    case section(SidebarSection, index: Int?)
    /// The top of another Space's Today list (tabs only).
    case space(UUID)

    /// Stable text for the drop indicator's accessibility value (tests read it).
    var description: String {
        switch self {
        case .before(let id): "before:\(id.uuidString)"
        case .after(let id): "after:\(id.uuidString)"
        case .intoFolder(let id, let index): "into:\(id.uuidString):\(index.map(String.init) ?? "end")"
        case .section(let section, let index): "\(section.rawValue):\(index.map(String.init) ?? "end")"
        case .space(let id): "space:\(id.uuidString)"
        }
    }
}

extension NSPasteboard.PasteboardType {
    /// A sidebar item's id (UUID string); only the sidebar reads it.
    static let aereSidebarItem = NSPasteboard.PasteboardType("com.sanskarthapa.aere.sidebar-item")
    /// (M15a) A URL's title, next to `public.url` (Safari and Finder read it for a link's name).
    static let urlName = NSPasteboard.PasteboardType("public.url-name")
}

/// (M15a) The pasteboard item a dragged sidebar row or tile writes: the item id for Aere's own sidebars and page
/// card, and — when the tab has a page — `public.url`, its title (`public.url-name`) and the URL as plain text, so a
/// drop into another app makes a link. Credentials in the URL are never written (as Copy URL, #236).
enum SidebarDragPayload {
    static func pasteboardItem(itemID: UUID, url: URL?, title: String, profile: TabProfile? = nil) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setString(itemID.uuidString, forType: .aereSidebarItem)
        if let url {
            let shared = URLCopier.shareable(url, profile: profile)
            item.setString(shared.absoluteString, forType: .URL)
            item.setString(shared.absoluteString, forType: .string)
            let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
            item.setString(name.isEmpty ? shared.absoluteString : name, forType: .urlName)
        }
        return item
    }
}

/// A view in the sidebar that can be dragged: it reports which sidebar item it shows.
protocol SidebarDraggable: NSView {
    var dragItemID: UUID { get }
}

/// (Tabs on top) Holds rows of a sidebar somewhere else: a folder's card, the agents' column.
protocol SidebarOutpost: NSView {
    var homeSidebar: SidebarView? { get }
}

extension NSView {
    /// The sidebar this view sits in, if any.
    var enclosingSidebar: SidebarView? {
        var cursor = superview
        while let view = cursor {
            if let sidebar = view as? SidebarView { return sidebar }
            if let part = view as? SidebarOutpost { return part.homeSidebar }
            cursor = view.superview
        }
        return nil
    }
}

// MARK: - Drop indicator

/// Draws where a drop would land: an ink line with a short red cursor tick (before / after / section ends),
/// an inked box (into a folder, the empty Favorites slot) or an inked ring (a Space dot). Never hit-tested.
final class SidebarDropIndicatorView: NSView {
    enum Mark: Equatable {
        case line(from: CGPoint, to: CGPoint)
        case box(CGRect)
        case ring(CGRect)
    }

    private(set) var mark: Mark?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.sidebarDropIndicator", label: "Drop position")
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityValue("")
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// (M17 pass 2) Without a mark there is nothing to draw: the layer gets no contents (AppKit gave this sidebar-sized,
    /// usually hidden view a full bitmap at the window's first display and kept it). With a mark it draws as before.
    override var wantsUpdateLayer: Bool { mark == nil }

    override func updateLayer() {
        layer?.contents = nil
    }

    func show(_ mark: Mark?, target: SidebarDropTarget?) {
        self.mark = mark
        setAccessibilityValue(target?.description ?? "")
        isHidden = mark == nil
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let mark, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: "sidebarDrop")
        let ink = AereTheme.Swatch.ink.cgColor(dark: dark)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        switch mark {
        case .line(let from, let to):
            let points = ScribblePen.linePoints(from: from, to: to, seed: seed, wobble: 0.35, step: 6)
            ctx.addPath(ScribblePen.curve(through: points).cgPath)
            ctx.setStrokeColor(ink)
            ctx.setLineWidth(AereTheme.line * 1.1)
            ctx.strokePath()
            // The one red accent: a short cursor tick where the item will go.
            let vertical = abs(to.x - from.x) < abs(to.y - from.y)
            let tick = vertical
                ? (CGPoint(x: from.x - 4, y: from.y), CGPoint(x: from.x + 4, y: from.y))
                : (CGPoint(x: from.x, y: from.y - 5), CGPoint(x: from.x, y: from.y + 5))
            ctx.move(to: tick.0)
            ctx.addLine(to: tick.1)
            ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
            ctx.setLineWidth(AereTheme.marker)
            ctx.strokePath()
        case .box(let rect):
            ctx.addPath(ScribblePen.roughRoundedRect(rect, radius: 9, seed: seed, wobble: 0.5, outline: true).cgPath)
            ctx.setStrokeColor(ink)
            ctx.setLineWidth(AereTheme.line)
            ctx.strokePath()
        case .ring(let rect):
            ctx.addPath(ScribblePen.loop(in: rect, seed: seed, extraTurn: 0.12, tilt: 0, drift: 0.02, wobble: 0.04).cgPath)
            ctx.setStrokeColor(ink)
            ctx.setLineWidth(AereTheme.line)
            ctx.strokePath()
        }
    }
}

// MARK: - Sidebar: drag source, destination and drop targets

extension SidebarView: NSDraggingSource {
    /// In-process drag tracking (the XCTest host) instead of an AppKit dragging session. Lesson #77.
    static let tracksDragsInProcess = AereBuildIdentity.isXCTestHostProcess

    /// Movement (points) before a press becomes a drag.
    static let dragThreshold: CGFloat = 4

    // MARK: Press → drag (called by the draggable rows)

    func beginPress(_ view: SidebarDraggable, event: NSEvent) {
        press = SidebarPress(view: view, itemID: view.dragItemID, start: event.locationInWindow)
        keyboard.rowWasPressed(view.dragItemID)
    }

    func continuePress(_ event: NSEvent) {
        guard var current = press else { return }
        if !current.isDragging {
            let dx = event.locationInWindow.x - current.start.x, dy = event.locationInWindow.y - current.start.y
            guard hypot(dx, dy) >= Self.dragThreshold else { return }
            current.isDragging = true
            press = current
            startDrag(current.itemID, from: current.view)
            if !Self.tracksDragsInProcess, let view = current.view {
                startSystemDrag(current.itemID, from: view, event: event)
                return
            }
        }
        if Self.tracksDragsInProcess { updateDrop(atWindowPoint: event.locationInWindow) }
    }

    /// (M15a) Starts tracking a drag that began in another window's sidebar (in-process path and AppKit sessions).
    func beginForeignDrag(_ itemID: UUID, from source: SidebarView?) {
        startDrag(itemID, from: nil, foreign: true, sourceSidebar: source)
    }

    /// (M15a) Stops showing a drag that left this sidebar for good (another window took over the pointer).
    func cancelDrag() {
        guard dragState != nil else { return }
        endDrag()
    }

    /// Clears any un-ended press or drag (e.g. a mouseUp lost to a menu, window deactivation, or Space switch) so
    /// it cannot permanently lock out Space swipes or keep the floating sidebar pinned.
    func clearPress() {
        let wasDragging = press?.isDragging == true || dragState != nil
        press = nil
        if wasDragging { endDrag() }
    }

    /// Ends a press. True if it was a drag (so the row must not treat it as a click).
    @discardableResult
    func endPress(_ event: NSEvent) -> Bool {
        guard let current = press else { return false }
        press = nil
        guard current.isDragging else { return false }
        if Self.tracksDragsInProcess {
            _ = finishDrop(atWindowPoint: event.locationInWindow)
        }
        return true
    }

    // MARK: Drag state

    /// The item being dragged (nil when no drag is in progress).
    var draggingItemID: UUID? { dragState?.itemID }

    private func startDrag(_ itemID: UUID, from view: NSView?, foreign: Bool = false, sourceSidebar: SidebarView? = nil) {
        // The state first: `canDrop` reads whether the drag is foreign.
        dragState = SidebarDragState(itemID: itemID, sourceView: view, canFavorite: false, isForeign: foreign,
                                     sourceSidebar: foreign ? sourceSidebar : self)
        // A local first: `canDrop` reads `dragState`, which can't be read while it is being written (exclusivity).
        let canFavorite = canDrop?(itemID, .section(.favorite, index: nil)) ?? false
        dragState?.canFavorite = canFavorite
        view?.alphaValue = 0.45
        view?.enclosingCard?.stepAside()
        if !foreign { onDragActivity?(itemID) }
    }

    /// With no favorites yet, a tab dragged up to the top of the sidebar (below the address pill, over the
    /// Pinned header) opens an empty Favorites slot there. It opens only then — not when the drag starts — so
    /// the rows don't jump under the pointer of an ordinary reorder.
    private func openFavoritesSlotIfAimedAt(_ p: NSPoint) {
        guard dragState?.canFavorite == true, favoritesGrid.tiles.isEmpty, !favoritesGrid.showsDropSlot else { return }
        let zone = isAcross ? favoritesZone : NSRect(x: 0, y: addressPill.frame.maxY, width: bounds.width,
                          height: scrollView.frame.minY + 26 - addressPill.frame.maxY)
        guard zone.contains(p) else { return }
        favoritesGrid.showsDropSlot = true
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    private func endDrag() {
        let ended = dragState
        dragState?.sourceView?.alphaValue = 1
        dragState?.sourceView?.enclosingCard?.onCancel?()
        dragState = nil
        if let ended, !ended.isForeign {
            if Self.tracksDragsInProcess { _ = dragElsewhere?(ended.itemID, nil, false) }
            onDragActivity?(nil)
        }
        dropIndicator.show(nil, target: nil)
        if favoritesGrid.showsDropSlot {
            favoritesGrid.showsDropSlot = false
            needsLayout = true
        }
    }

    /// Shows the indicator for the target under `point` (window coordinates). Returns that target if a drop
    /// there is allowed.
    @discardableResult
    func updateDrop(atWindowPoint point: NSPoint) -> SidebarDropTarget? {
        guard let itemID = draggingItemID else { return nil }
        autoscrollList(atWindowPoint: point)
        openFavoritesSlotIfAimedAt(convert(point, from: nil))
        guard let (target, mark) = dropTarget(atWindowPoint: point), canDrop?(itemID, target) == true else {
            dropIndicator.show(nil, target: nil)
            // (M15a) In-process: off the sidebar, the page card or another window may take it.
            if routesElsewhere { _ = dragElsewhere?(itemID, point, false) }
            return nil
        }
        if routesElsewhere { _ = dragElsewhere?(itemID, nil, false) }
        dropIndicator.show(mark, target: target)
        return target
    }

    /// (M15a) Whether this sidebar's own in-process drag asks the window about points off the sidebar.
    private var routesElsewhere: Bool { Self.tracksDragsInProcess && dragState?.isForeign == false }

    /// Drops the dragged item at `point` (window coordinates) and ends the drag.
    func finishDrop(atWindowPoint point: NSPoint) -> Bool {
        defer { endDrag() }
        guard let itemID = draggingItemID else { return false }
        guard let target = updateDrop(atWindowPoint: point) else {
            return routesElsewhere ? (dragElsewhere?(itemID, point, true) ?? false) : false
        }
        if isAcross { top.dropped = (itemID, point, CACurrentMediaTime()) }
        return onDrop?(itemID, target) ?? false
    }

    /// Scrolls the tab list a little when the drag is near its top or bottom edge.
    private func autoscrollList(atWindowPoint point: NSPoint) {
        let clip = scrollView.contentView
        let local = clip.convert(point, from: nil)  // The clip view is flipped like the list: y grows downwards.
        guard clip.bounds.contains(local) else { return }
        if isAcross {
            let margin = DividerPileView.width + 6
            if local.x < clip.bounds.minX + margin { top.scroll(by: 10) } else if local.x > clip.bounds.maxX - margin { top.scroll(by: -10) }
            return
        }
        let edge: CGFloat = 18
        var origin = clip.bounds.origin
        if local.y < clip.bounds.minY + edge {
            origin.y -= 8
        } else if local.y > clip.bounds.maxY - edge {
            origin.y += 8
        } else {
            return
        }
        let maxY = max(0, listView.frame.height - clip.bounds.height)
        origin.y = min(max(0, origin.y), maxY)
        guard origin != clip.bounds.origin else { return }
        clip.scroll(to: origin)
        scrollView.reflectScrolledClipView(clip)
    }

    // MARK: System dragging session (the app)

    private func startSystemDrag(_ itemID: UUID, from view: NSView, event: NSEvent) {
        let payload = dragPayload?(itemID)
        let pasteboardItem = SidebarDragPayload.pasteboardItem(itemID: itemID, url: payload?.url, title: payload?.title ?? "",
                                                              profile: payload?.profile)
        let draggingItem = NSDraggingItem(pasteboardWriter: pasteboardItem)
        var image = NSImage(size: view.bounds.size)
        if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            let pale = view.alphaValue
            if isAcross { view.alphaValue = 1 }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            view.alphaValue = pale
            image.addRepresentation(bitmap)
        }
        // It goes over other tabs and the page.
        if isAcross { image = TopTabs.onPaper(image, dark: AereTheme.Swatch.isDark(effectiveAppearance)) }
        draggingItem.setDraggingFrame(view.bounds, contents: image)
        let session = view.beginDraggingSession(with: [draggingItem], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        press = nil
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        // (M15a) Out of the app a tab is a link: other apps copy it (the tab stays).
        context == .withinApplication ? .move : .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        endDrag()
    }

    // MARK: NSDraggingDestination

    /// The sidebar item being dragged, nil unless the drag started in a sidebar (also read by `SplitDropZoneView`).
    static func draggedItemID(_ sender: NSDraggingInfo) -> UUID? {
        guard sender.draggingSource is SidebarView,
              let raw = sender.draggingPasteboard.string(forType: .aereSidebarItem) else { return nil }
        return UUID(uuidString: raw)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        projectDragFolder = nil
        projectDragNames = [:]
        projectDragFolderName = nil
        return draggingUpdated(sender)
    }

    /// The folder this drag carries that could become a project here (read from the pasteboard once per drag).
    private func projectFolderOfDrag(_ sender: NSDraggingInfo) -> URL? {
        guard !(sender.draggingSource is SidebarView), onDropProjectFolder != nil, acceptsProjectFolders() else { return nil }
        if let cached = projectDragFolder { return cached }
        let folder = Self.projectFolder(in: sender.draggingPasteboard)
        projectDragFolder = .some(folder)
        return folder
    }

    /// (2026-12-10) The one .html / .htm file a drag from Finder carries (a shared Space), if any.
    static func sharedSpaceFile(in pasteboard: NSPasteboard) -> URL? {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard urls.count == 1, let url = urls.first, ["html", "htm"].contains(url.pathExtension.lowercased()) else { return nil }
        return url
    }

    /// (Project Spaces, Front door) The one folder a drag from Finder carries (not an app or other package), if any.
    static func projectFolder(in pasteboard: NSPasteboard) -> URL? {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard urls.count == 1, let url = urls.first else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue,
              !NSWorkspace.shared.isFilePackage(atPath: url.path) else { return nil }
        return url
    }

    /// The Space dot under `point` (window coordinates), if any.
    func spaceDot(atWindowPoint point: NSPoint) -> SpaceDotButton? {
        let p = convert(point, from: nil)
        return spaceDots.first { dot in dot.convert(dot.bounds, to: self).insetBy(dx: -2, dy: -4).contains(p) }
    }

    /// (Front door) Shows where a dragged folder would go: a ring on a Space's dot, else the hint over the list.
    private func showProjectFolderDrop(_ folder: URL, at point: NSPoint) {
        // (Beta 26 review) The folder's shown name, once per drag (it asks the file system).
        if projectDragFolderName == nil { projectDragFolderName = FileManager.default.displayName(atPath: folder.path) }
        let name = projectDragFolderName ?? folder.lastPathComponent
        // (Beta 26 review) Looked up once per drag and dot: it resolves every project's folder.
        let hovered = spaceDot(atWindowPoint: point)
        let dotID = hovered?.entry.id
        if projectDragNames[dotID] == nil { projectDragNames[dotID] = projectSpaceName(folder, dotID) ?? "" }
        let existing = projectDragNames[dotID].flatMap { $0.isEmpty ? nil : $0 }
        if let existing {
            // (Play-test) That folder already has its project: the drop shows it (it never makes a second one).
            dropIndicator.show(nil, target: nil)
            projectDropHint.show(title: "Drop to go to \(existing)", note: "\(name) is already the folder of the \(existing) project.")
        } else {
            // (Agents redesign PR 3) A project is a label: the New project sheet opens with the folder in it.
            dropIndicator.show(nil, target: nil)
            projectDropHint.show(title: "Drop to make a project", note: "A new project that works in \(name). Your tabs stay where they are.")
        }
        let height = ProjectDropHint.height
        if isAcross {
            // Below the lines there is only the page: the words stand over the first one.
            projectDropHint.frame = NSRect(x: addressPill.frame.midX - 170, y: 2, width: 340, height: height)
            projectDropHint.isHidden = false
            return
        }
        let width = scrollView.frame.width - 8
        // (Play-test) At the bottom of the list: the switch and the project's header stay in sight.
        projectDropHint.frame = NSRect(x: scrollView.frame.minX + 4, y: max(scrollView.frame.minY + 8, scrollView.frame.maxY - height - 8),
                                       width: width, height: height)
        projectDropHint.isHidden = false
    }

    func hideProjectFolderDrop() {
        projectDropHint.isHidden = true
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if !(sender.draggingSource is SidebarView), Self.sharedSpaceFile(in: sender.draggingPasteboard) != nil {
            return onDropSharedSpaceFile == nil ? [] : .copy
        }
        if let folder = projectFolderOfDrag(sender) {
            showProjectFolderDrop(folder, at: sender.draggingLocation)
            return .copy
        }
        guard let id = Self.draggedItemID(sender) else { return [] }
        // A drag that started in another window's sidebar: track it here while it is over this one. (M15a) As a
        // foreign drag, which may bring a tab of another Space into this window's.
        if dragState?.itemID != id {
            let source = sender.draggingSource as? SidebarView
            if source === self { startDrag(id, from: nil) } else { beginForeignDrag(id, from: source) }
        }
        return updateDrop(atWindowPoint: sender.draggingLocation) == nil ? [] : .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        dropIndicator.show(nil, target: nil)
        hideProjectFolderDrop()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if !(sender.draggingSource is SidebarView), let file = Self.sharedSpaceFile(in: sender.draggingPasteboard) {
            return onDropSharedSpaceFile?(file) ?? false
        }
        if let drop = onDropProjectFolder, let folder = projectFolderOfDrag(sender) {
            let dot = spaceDot(atWindowPoint: sender.draggingLocation)
            dropIndicator.show(nil, target: nil)
            hideProjectFolderDrop()
            return drop(folder, dot?.entry.id)
        }
        guard Self.draggedItemID(sender) != nil else { return false }
        return finishDrop(atWindowPoint: sender.draggingLocation)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        hideProjectFolderDrop()
        projectDragFolder = nil
        projectDragNames = [:]
        projectDragFolderName = nil
        if dragState?.sourceView == nil { endDrag() }
    }

    // MARK: Hit testing for drop targets

    /// The drop target under `point` (window coordinates) and the mark that shows it (sidebar coordinates).
    /// Validity (what the item may be dropped on) is checked by the caller.
    func dropTarget(atWindowPoint point: NSPoint) -> (SidebarDropTarget, SidebarDropIndicatorView.Mark)? {
        let p = convert(point, from: nil)

        // Space dots: move the tab to that Space.
        for dot in spaceDots where !dot.isCurrent && !dot.isHidden {
            let frame = dot.convert(dot.bounds, to: self)
            if frame.insetBy(dx: -2, dy: -4).contains(p) {
                return (.space(dot.entry.id), .ring(frame.insetBy(dx: 1, dy: 1)))
            }
        }

        // Favorites grid (or its empty drop slot).
        let grid = favoritesGrid.frame
        if grid.height > 0, grid.insetBy(dx: -4, dy: -7).contains(p) {
            return favoritesTarget(at: favoritesGrid.convert(p, from: self))
        }

        if isAcross { return lineTarget(atWindowPoint: point) }

        // The tab list. (Flip side) Not while a project shows its Agents side (no tab rows there).
        guard scrollView.frame.contains(p), !hidesTabSections else { return nil }
        let width = listView.bounds.width
        func line(_ y: CGFloat, depth: Int, in container: NSView) -> SidebarDropIndicatorView.Mark {
            let a = convert(NSPoint(x: 6 + CGFloat(depth) * 14, y: y), from: container)
            let b = convert(NSPoint(x: width - 8, y: y), from: container)
            return .line(from: a, to: b)
        }

        if listView.convert(point, from: nil).y < todaySection.frame.minY - 4 {
            // Pinned. (Its rows' frames are the section's, which begins below the Tabs | Agents switch, #2416.)
            let local = pinnedSection.convert(point, from: nil)
            let rows = pinnedRows
            guard let first = rows.first, let last = rows.last else {
                return (.section(.pinned, index: nil), .box(convert(pinnedPlaceholder.frame.insetBy(dx: -2, dy: -4),
                                                                    from: pinnedSection)))
            }
            if local.y < first.frame.minY {
                return (.section(.pinned, index: 0), line(first.frame.minY - 1.5, depth: 0, in: pinnedSection))
            }
            for (index, row) in rows.enumerated() {
                let frame = row.frame
                guard local.y < frame.maxY + 1.5, index < content.pinned.count else { continue }
                let entry = content.pinned[index]
                let rel = (local.y - frame.minY) / frame.height
                if case .folder(_, let isExpanded) = entry.kind {
                    let hasVisibleChildren = index + 1 < content.pinned.count && content.pinned[index + 1].depth > entry.depth
                    if rel < 0.25 {
                        return (.before(entry.id), line(frame.minY - 1.5, depth: entry.depth, in: pinnedSection))
                    }
                    if rel > 0.75 {
                        if isExpanded && hasVisibleChildren {
                            return (.intoFolder(entry.id, index: 0),
                                    line(frame.maxY + 1.5, depth: entry.depth + 1, in: pinnedSection))
                        }
                        return (.after(entry.id), line(frame.maxY + 1.5, depth: entry.depth, in: pinnedSection))
                    }
                    let box = NSRect(x: CGFloat(entry.depth) * 14, y: frame.minY, width: frame.width - 2,
                                     height: frame.height - 1)
                    return (.intoFolder(entry.id, index: nil), .box(convert(box, from: pinnedSection)))
                }
                return rel < 0.5
                    ? (.before(entry.id), line(frame.minY - 1.5, depth: entry.depth, in: pinnedSection))
                    : (.after(entry.id), line(frame.maxY + 1.5, depth: entry.depth, in: pinnedSection))
            }
            return (.section(.pinned, index: nil), line(last.frame.maxY + 1.5, depth: 0, in: pinnedSection))
        }

        // Today.
        let t = todaySection.convert(point, from: nil)
        let todayRows = self.todayRows
        guard let firstToday = todayRows.first else {
            return (.section(.today, index: nil), line(newTabButton.frame.maxY + 2, depth: 0, in: todaySection))
        }
        if t.y < firstToday.frame.minY {
            return (.section(.today, index: 0), line(firstToday.frame.minY - 2, depth: 0, in: todaySection))
        }
        // (Flip side, review) The Tabs side's "Agent tabs" folder (and the agent tabs in it) at the top of Today isn't
        // a workspace folder: nothing drops into or among it; a drop there goes to the top of the person's own tabs.
        // The rows of the agent chat and Learn Aere, above it, aren't items either.
        var virtualEnd = content.today.prefix { $0.kind.isWindowTab }.count
        if virtualEnd < content.today.count, content.today[virtualEnd].isVirtual {
            virtualEnd += 1
            while virtualEnd < content.today.count, content.today[virtualEnd].depth > 0 { virtualEnd += 1 }
        }
        virtualEnd = min(virtualEnd, todayRows.count)
        for (index, row) in todayRows.enumerated() where t.y < row.frame.maxY + 2 {
            if index < virtualEnd {
                let y = virtualEnd < todayRows.count ? todayRows[virtualEnd].frame.minY - 2 : todayRows[virtualEnd - 1].frame.maxY + 2
                return (.section(.today, index: 0), line(y, depth: 0, in: todaySection))
            }
            let depth = index < content.today.count ? content.today[index].depth : 0
            // (Tidy Tabs) A Today folder takes drops like a pinned one: the middle puts the item inside, the edges
            // put it before / after (an open folder's lower edge is the first place inside it).
            if index < content.today.count, case .folder(_, let isExpanded) = content.today[index].kind {
                let frame = row.frame
                let rel = (t.y - frame.minY) / frame.height
                let hasVisibleChildren = index + 1 < content.today.count && content.today[index + 1].depth > depth
                if rel < 0.25 { return (.before(content.today[index].id), line(frame.minY - 2, depth: depth, in: todaySection)) }
                if rel > 0.75 {
                    if isExpanded && hasVisibleChildren {
                        return (.intoFolder(content.today[index].id, index: 0),
                                line(frame.maxY + 2, depth: depth + 1, in: todaySection))
                    }
                    return (.after(content.today[index].id), line(frame.maxY + 2, depth: depth, in: todaySection))
                }
                let box = NSRect(x: 0, y: frame.minY, width: frame.width - 2, height: frame.height - 1)
                return (.intoFolder(content.today[index].id, index: nil), .box(convert(box, from: todaySection)))
            }
            return t.y < row.frame.midY
                ? (.before(rowID(row)), line(row.frame.minY - 2, depth: depth, in: todaySection))
                : (.after(rowID(row)), line(row.frame.maxY + 2, depth: depth, in: todaySection))
        }
        return (.section(.today, index: nil), line(todayRows.last!.frame.maxY + 2, depth: 0, in: todaySection))
    }

    /// The item a Today row (tab or Easel) stands for.
    private func rowID(_ row: NSView) -> UUID {
        (row as? SidebarDraggable)?.dragItemID ?? UUID()
    }

    private func favoritesTarget(at p: NSPoint) -> (SidebarDropTarget, SidebarDropIndicatorView.Mark)? {
        let tiles = favoritesGrid.tiles
        guard !tiles.isEmpty else {
            return (.section(.favorite, index: nil), .box(convert(favoritesGrid.bounds, from: favoritesGrid)))
        }
        // The tile under the point (nearest row, then nearest column), and which half of it.
        let columns = favoritesGrid.oneLine.map { max(1, $0) } ?? FavoritesGridView.columns
        let rowHeight = FavoritesGridView.tileHeight + 8
        let rowCount = isAcross ? 1 : (tiles.count + columns - 1) / columns
        let row = min(max(0, Int(p.y / rowHeight)), rowCount - 1)
        let rowTiles = tiles.enumerated().filter { $0.offset / columns == row }
        guard let nearest = rowTiles.min(by: { abs($0.element.frame.midX - p.x) < abs($1.element.frame.midX - p.x) })
        else { return nil }
        let tile = nearest.element
        let before = p.x < tile.frame.midX
        let x = before ? tile.frame.minX - 4 : tile.frame.maxX + 2
        let mark = SidebarDropIndicatorView.Mark.line(from: convert(NSPoint(x: x, y: tile.frame.minY + 2), from: favoritesGrid),
                                                      to: convert(NSPoint(x: x, y: tile.frame.maxY - 4), from: favoritesGrid))
        return (before ? .before(tile.tab.id) : .after(tile.tab.id), mark)
    }
}

/// A mouse press on a draggable row (it becomes a drag once it moves past the threshold).
struct SidebarPress {
    weak var view: SidebarDraggable?
    let itemID: UUID
    let start: NSPoint
    var isDragging = false
}

/// The drag in progress over a sidebar.
struct SidebarDragState {
    let itemID: UUID
    weak var sourceView: NSView?
    /// Whether the item may become a favorite (tabs of this Space or profile).
    var canFavorite: Bool
    /// (M15a) The drag started in another window's sidebar (the item may belong to another Space).
    var isForeign = false
    /// (M15a) The sidebar the drag started in (this one unless foreign).
    weak var sourceSidebar: SidebarView?
}

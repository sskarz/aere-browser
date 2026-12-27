//
//  SidebarView+TopDrag.swift
//  Aere Browser
//
//  (Tabs on top) Where a dragged tab lands in the line: between two tabs, in a folder, at an end. Today stands the other way
//  round there (the newest at the right), so what is left of a tab comes after it.
//

import AppKit

extension NSView {
    /// The hanging card this view sits in, if any.
    var enclosingCard: TabsCard? {
        var cursor = superview
        while let view = cursor {
            if let card = view as? TabsCard { return card }
            cursor = view.superview
        }
        return nil
    }
}

extension SidebarView {
    /// The line's rows from left to right, for the keys.
    var lineTargets: [SidebarMenuTarget] {
        (pinnedRows + top.line).compactMap { ($0 as? SidebarDraggable).map { .item($0.dragItemID) } }
    }

    /// Where the first favorite can be dropped: beside the address.
    var favoritesZone: NSRect {
        NSRect(x: acrossHeader.maxX, y: 0, width: max(0, addressPill.frame.minX + 40 - acrossHeader.maxX), height: TopTabs.toolsMidY * 2)
    }

    /// The place in the tabs' line under `point` (window coordinates).
    func lineTarget(atWindowPoint point: NSPoint) -> (SidebarDropTarget, SidebarDropIndicatorView.Mark)? {
        let p = convert(point, from: nil)
        guard p.y >= TopTabs.tabsY - 6, p.y <= TopTabs.bandHeight + TopTabs.join, p.x >= TopTabs.inset, p.x <= bounds.width else { return nil }
        // (No pinned things yet: they come in at the line's start.)
        let start = top.agentsTab.isHidden ? TopTabs.inset : top.agentsTab.frame.maxX + TopTabs.seam
        let border = top.tabs.pinnedShown > 0 ? top.pinnedScroll.frame.maxX + TopTabs.seam / 2 : start + 10
        return p.x < border ? pinnedTarget(at: point, start: start) : todayTarget(at: point)
    }

    private func bar(_ x: CGFloat, in section: NSView) -> SidebarDropIndicatorView.Mark {
        .line(from: convert(NSPoint(x: x, y: 3), from: section), to: convert(NSPoint(x: x, y: TopTabs.tabHeight - 3), from: section))
    }

    private func box(_ row: NSView, in section: NSView) -> SidebarDropIndicatorView.Mark {
        .box(convert(NSRect(x: row.frame.minX, y: 0, width: row.frame.width, height: TopTabs.tabHeight), from: section).insetBy(dx: 1, dy: 1))
    }

    /// Where `row` ends with what stands beside it: a closed folder's open tabs.
    private func end(of row: NSView, in rows: [NSView]) -> CGFloat {
        let peeks = Set((content.pinned + content.today).filter(\.isPeek).map(\.id))
        guard let index = rows.firstIndex(of: row) else { return row.frame.maxX }
        return rows[(index + 1)...].prefix { ($0 as? SidebarDraggable).map { peeks.contains($0.dragItemID) } ?? false }.last?.frame.maxX ?? row.frame.maxX
    }

    private func pinnedTarget(at point: NSPoint, start: CGFloat) -> (SidebarDropTarget, SidebarDropIndicatorView.Mark) {
        let x = pinnedSection.convert(point, from: nil).x, half = TopTabs.gap / 2
        guard !pinnedRows.isEmpty else {
            return (.section(.pinned, index: nil), .line(from: CGPoint(x: start, y: TopTabs.tabsY + 3), to: CGPoint(x: start, y: TopTabs.bandHeight - 3)))
        }
        var folder: UUID?
        for (entry, row) in zip(content.pinned, pinnedRows) {
            if !entry.isPeek { folder = entry.id }
            guard x < row.frame.maxX + half else { continue }
            let part = (x - row.frame.minX) / max(1, row.frame.width)
            // Past what stands beside a folder is past the folder.
            if entry.isPeek, part >= 0.5, let folder { return (.after(folder), bar(end(of: row, in: pinnedRows) + half, in: pinnedSection)) }
            if case .folder = entry.kind, part > 0.25, part < 0.75 { return (.intoFolder(entry.id, index: nil), box(row, in: pinnedSection)) }
            return part < 0.5 ? (.before(entry.id), bar(row.frame.minX - half, in: pinnedSection)) : (.after(entry.id), bar(end(of: row, in: pinnedRows) + half, in: pinnedSection))
        }
        return (.section(.pinned, index: nil), bar((pinnedRows.last?.frame.maxX ?? 0) + half, in: pinnedSection))
    }

    private func todayTarget(at point: NSPoint) -> (SidebarDropTarget, SidebarDropIndicatorView.Mark) {
        let x = todaySection.convert(point, from: nil).x, half = TopTabs.gap / 2, line = top.line
        guard let last = line.last else { return (.section(.today, index: nil), bar(0, in: todaySection)) }
        // What is the window's own (the chat, Learn Aere, the agents' tabs) stands at the right end and isn't among the person's tabs.
        var entries: [UUID: SidebarContent.PinnedRow] = [:]
        var folders: [UUID: UUID] = [:]
        var folder: UUID?
        var inOwn = false
        var own: Set<UUID> = []
        for entry in content.today {
            entries[entry.id] = entry
            if entry.isPeek { folders[entry.id] = folder } else { folder = entry.id }
            inOwn = entry.kind.isWindowTab || entry.isVirtual || (inOwn && entry.isPeek)
            if inOwn { own.insert(entry.id) }
        }
        let firstOwn = line.first { row in (row as? SidebarDraggable).map { own.contains($0.dragItemID) } ?? false }
        let newest: (SidebarDropTarget, SidebarDropIndicatorView.Mark) =
            (.section(.today, index: 0), bar(firstOwn.map { $0.frame.minX - half } ?? last.frame.maxX + half, in: todaySection))
        if let firstOwn, x >= firstOwn.frame.minX { return newest }
        for row in line where x < row.frame.maxX + half {
            guard let id = (row as? SidebarDraggable)?.dragItemID, let entry = entries[id] else { continue }
            let part = (x - row.frame.minX) / max(1, row.frame.width)
            if case .folder = entry.kind, part > 0.25, part < 0.75 { return (.intoFolder(id, index: nil), box(row, in: todaySection)) }
            if let folder = folders[id] {
                // Between a folder and what stands beside it is in the folder; past it is past the folder.
                return part < 0.5 ? (.before(id), bar(row.frame.minX - half, in: todaySection)) : (.before(folder), bar(end(of: row, in: line) + half, in: todaySection))
            }
            // A split is one tab, whichever pane is under the pointer.
            let panes = content.staples.first { $0.section == .today && $0.itemIDs.contains(id) }?.itemIDs ?? [id]
            return part < 0.5 ? (.after(panes.last ?? id), bar(row.frame.minX - half, in: todaySection))
                : (.before(panes[0]), bar(end(of: row, in: line) + half, in: todaySection))
        }
        return newest
    }
}

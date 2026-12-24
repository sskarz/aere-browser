//
//  InkRows.swift
//  Aere Browser
//
//  (2026-12-23, docs/features/smooth-transitions.md) A list whose rows changed: the ones that stay glide to their new places,
//  new ones come in, and pictures of the ones that left fade where they were. The table itself is reloaded at once, as
//  before; nothing here touches the model. Used by the project panel's list.
//

import AppKit

/// Where a table's rows are before a reload.
@MainActor
struct InkRows {
    private let table: NSTableView
    private let clip: NSView
    private let run: InkSettle
    private var places: [AnyHashable: InkSettle.Place] = [:]
    private var ghosts: [InkGhostView] = []

    /// nil: the change is instant. `ids` are the rows now, `next` after the reload; `earlier` is the list's last run (over
    /// once this one has taken the rows from it).
    init?(_ table: NSTableView, in clip: NSView, ids: [AnyHashable], next: [AnyHashable], earlier: InkSettle?) {
        guard ids != next, !ids.isEmpty, table.numberOfRows == ids.count, let run = InkSettle(in: table) else { return nil }
        (self.table, self.clip, self.run) = (table, clip, run)
        for (index, id) in ids.enumerated() {
            let rect = table.rect(ofRow: index)
            var place = InkSettle.Place(frame: rect)
            if let view = table.rowView(atRow: index, makeIfNecessary: false) {
                let now = InkSettle.place(of: view)
                (place.shift, place.speed, place.opacity) = (now.shift, now.speed, now.opacity)
            }
            places[id] = place
        }
        run.take(over: earlier)
        let seen = table.visibleRect, kept = Set(next)
        let gone = ids.indices.filter { !kept.contains(ids[$0]) && table.rect(ofRow: $0).intersects(seen) }
        guard !gone.isEmpty, let picture = InkPicture(of: table, rect: seen) else { return }
        ghosts = gone.compactMap { index in
            let part = table.rect(ofRow: index).intersection(seen)
            let shown = part.offsetBy(dx: 0, dy: places[ids[index]]?.shift.dy ?? 0)
            return picture.ghost(part, frame: clip.convert(shown, from: table))
        }
    }

    /// After the reload: everything settles. Returns the run (the caller keeps it for the next change).
    func settle(ids: [AnyHashable]) -> InkSettle {
        table.layoutSubtreeIfNeeded()
        let seen = table.visibleRect
        let visible = table.rows(in: seen)
        // (A list that got shorter: AppKit can still name rows past its end.)
        let last = min(ids.count, visible.location + visible.length)
        for index in min(visible.location, last)..<last {
            guard let view = table.rowView(atRow: index, makeIfNecessary: false) else { continue }
            if let place = places[ids[index]] {
                // A row from far outside what shows comes in from just outside it.
                let away = place.shown.minY - view.frame.minY, most = seen.height
                run.glide(view, by: CGVector(dx: 0, dy: min(most, max(-most, away))), speed: place.speed)
                run.keepFading(view, from: place)
            } else {
                run.arrive(view, from: CGVector(dx: 0, dy: -InkSettle.T.rise))
            }
        }
        for ghost in ghosts {
            clip.superview?.addSubview(ghost, positioned: .above, relativeTo: clip)
            if let host = clip.superview { ghost.frame = host.convert(ghost.frame, from: clip) }
            run.leave(ghost)
        }
        run.start()
        return run
    }
}

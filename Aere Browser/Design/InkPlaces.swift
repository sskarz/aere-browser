//
//  InkPlaces.swift
//  Aere Browser
//
//  (2026-12-23, docs/features/smooth-transitions.md) A few views known by what they stand for (Favorites, Spaces, projects
//  and chats), which a change may make anew: the ones that stay glide from where they were, new ones come in, and pictures of
//  the ones that left fade. The change itself is made at once, as before.
//

import AppKit

@MainActor
struct InkPlaces {
    private let host: NSView
    private let run: InkSettle
    private var places: [AnyHashable: InkSettle.Place] = [:]
    private var ghosts: [InkGhostView] = []

    /// nil: the change is instant. `views` are subviews of `host`; `next` is what they stand for after the change; `earlier` is
    /// the last run (over once this one has taken the views from it). (2026-12-24) While that one still runs, the same views in
    /// the same places are a change too: made anew, they would be there at once, and the rest of the way was cut off.
    /// `moves`: they make room for something else that changes, too.
    init?(_ views: [(id: AnyHashable, view: NSView)], in host: NSView, next: [AnyHashable], earlier: InkSettle?, moves: Bool = false) {
        guard moves || views.map(\.id) != next || earlier?.isFinished == false, let run = InkSettle(in: host) else { return nil }
        (self.host, self.run) = (host, run)
        for (id, view) in views where !view.isHidden { places[id] = InkSettle.place(of: view) }
        run.takeLeaving(from: earlier)
        run.take(over: earlier)
        let kept = Set(next)
        ghosts = views.compactMap { id, view in
            guard !kept.contains(id), let place = places[id], !view.visibleRect.isEmpty else { return nil }
            return InkPicture(of: view)?.ghost(view.bounds, frame: place.shown)
        }
    }

    /// After the change, everything laid out. `rise`: where new ones come in from. `way`: how far a view that was at a place starts
    /// and ends from its new frame (nil: from there to its frame). `known`: where some stood that had no view. `lifted`: how far up
    /// the list itself goes with the change. Returns the run (kept for the next change).
    func settle(_ views: [(id: AnyHashable, view: NSView)], rise: CGVector = CGVector(dx: 0, dy: -InkSettle.T.rise),
                known: [AnyHashable: NSRect] = [:], lifted: CGFloat = 0, way: ((InkSettle.Place, NSRect) -> (from: CGFloat, to: CGFloat))? = nil) -> InkSettle {
        for (id, view) in views where !view.isHidden {
            let place = places[id] ?? known[id].map { InkSettle.Place(frame: $0) }
            if let place, let way = way?(place, view.frame) {
                let shift = CGVector(dx: place.shown.minX - view.frame.minX, dy: way.from)
                run.glide(view, by: shift, to: way.to, speed: place.speed)
                // It ends below what is in sight, maybe far: AppKit doesn't draw a view there, wherever its layer is. A picture goes for it.
                if way.to != 0 || view.frame.minY >= host.visibleRect.maxY, !run.reduced, place.shown.intersects(host.visibleRect),
                   let picture = InkPicture(of: view)?.ghost(view.bounds, frame: view.frame.offsetBy(dx: 0, dy: way.to)) {
                    view.alphaValue = 0
                    run.then { view.alphaValue = 1 }
                    host.addSubview(picture, positioned: .below, relativeTo: host.subviews.first)
                    run.keep(picture)
                    run.glide(picture, by: CGVector(dx: shift.dx, dy: shift.dy - way.to), speed: place.speed)
                } else {
                    run.keepFading(view, from: place)
                }
            } else if let place { run.glide(view, from: place) } else { run.arrive(view, from: rise) }
        }
        for ghost in ghosts {
            ghost.frame.origin.y -= lifted
            host.addSubview(ghost, positioned: .below, relativeTo: host.subviews.first)
            run.leave(ghost)
        }
        run.start()
        return run
    }
}

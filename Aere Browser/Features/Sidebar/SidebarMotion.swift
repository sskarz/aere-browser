//
//  SidebarMotion.swift
//  Aere Browser
//
//  (2026-12-23, docs/features/smooth-transitions.md) What the sidebar's own row blend (#487) leaves out: rows that go, cards
//  at the bottom and bars at the top that come and go (the list between them makes room), the page's tools, and the two sides
//  of a Space with projects (Tabs, Agents). Frames are final at once; `InkSettle` moves the layers.
//

import AppKit

extension SidebarView {
    /// What the last layout showed, to tell a part that came or went from a sidebar that is resized or shows another Space.
    struct Chrome {
        var size = NSSize.zero
        var space: UUID?
        /// The parts that showed, with their frames.
        var frames: [ObjectIdentifier: NSRect] = [:]
    }

    /// The parts around the list, from the top down.
    var chromeParts: [NSView] { [devModeBar, extensionsToolbar, favoritesGrid, scrollView, mediaControls, updateCard] }
    /// The glyphs at the address pill's end.
    private var toolParts: [NSView] { [translateButton, aiButton, sitePermissionsButton, readerModeButton] }

    /// Call before a part is hidden: its picture goes out with the next layout.
    func willHide(_ part: NSView) {
        if isAcross {
            if !part.isHidden, part.alphaValue > 0.5 { top.willHide(part) }
            return
        }
        guard settlesChanges, !part.isHidden, part.alphaValue > 0.5, InkSettle(in: self) != nil,
              let ghost = InkPicture(of: part)?.ghost(part.bounds, frame: InkSettle.place(of: part).shown) else { return }
        leavingParts.append((part, ghost))
    }

    /// After a layout: a part that came slides in, one that went slides out, and what moved to make room settles.
    func settleChrome() {
        let before = lastChrome
        var now = Chrome(size: bounds.size, space: content.currentSpaceID)
        for part in chromeParts + toolParts where !part.isHidden && part.frame.height > 0 { now.frames[ObjectIdentifier(part)] = part.frame }
        lastChrome = now
        if before.space != now.space { spaceShownAt = CACurrentMediaTime() }
        let leaving = leavingParts
        leavingParts = []
        // Not while the sidebar is resized, folds or slides, nor just after another Space came in (the slide showed it as it is).
        guard settlesChanges, before.size == now.size, before.space == now.space, swipeOffset == 0,
              CACurrentMediaTime() - spaceShownAt > InkSettle.T.panelLength, before.frames != now.frames || !leaving.isEmpty,
              let run = InkSettle(in: self) else { return }
        var places: [ObjectIdentifier: InkSettle.Place] = [:]
        for part in chromeParts + toolParts {
            guard let old = before.frames[ObjectIdentifier(part)] else { continue }
            var place = InkSettle.place(of: part)
            place.frame = old
            places[ObjectIdentifier(part)] = place
        }
        let rows = InkSettle.place(of: listView)
        run.take(over: chromeMotion)
        let atBottom: [NSView] = [mediaControls, updateCard]
        for part in chromeParts where now.frames[ObjectIdentifier(part)] != nil {
            if let place = places[ObjectIdentifier(part)] {
                if part === scrollView {
                    // Its rows go, inside the room it has now. Coming down from its top they go with it: that edge would cut them.
                    let away = place.shown.minY + rows.shift.dy - part.frame.minY
                    let cuts = away < 0 && scrollView.contentView.bounds.minY <= 0
                    run.glide(cuts ? part : listView, by: CGVector(dx: 0, dy: away), speed: CGVector(dx: 0, dy: rows.speed.dy + place.speed.dy))
                } else {
                    // (The cards at the bottom stand on what is under them.)
                    let away = atBottom.contains(part) ? place.shown.maxY - part.frame.maxY : place.shown.minY - part.frame.minY
                    run.glide(part, by: CGVector(dx: 0, dy: away), speed: CGVector(dx: 0, dy: place.speed.dy))
                }
            } else {
                run.arrive(part, from: CGVector(dx: 0, dy: atBottom.contains(part) ? InkSettle.T.cardRise : -InkSettle.T.rise))
            }
        }
        for tool in toolParts where now.frames[ObjectIdentifier(tool)] != nil {
            if let place = places[ObjectIdentifier(tool)] {
                run.glide(tool, by: CGVector(dx: place.shown.minX - tool.frame.minX, dy: 0), speed: CGVector(dx: place.speed.dx, dy: 0))
            } else if tool.alphaValue == 1 {
                run.fadeIn(tool)
            }
        }
        for (part, ghost) in leaving where part.isHidden {
            addSubview(ghost, positioned: .below, relativeTo: part)
            run.leave(ghost, by: CGVector(dx: 0, dy: atBottom.contains(part) ? InkSettle.T.cardRise : -InkSettle.T.rise))
        }
        chromeMotion = run
        run.start()
    }

    // MARK: Rows that go

    /// Pictures of `gone` (rows on their way out of the list) where they are now, for `fadeGoneRows`.
    func ghosts(of gone: [NSView]) -> [InkGhostView] {
        guard settlesChanges, !gone.isEmpty, swipeOffset == 0, InkSettle(in: listView) != nil else { return [] }
        let seen = listView.visibleRect
        return gone.compactMap { row in
            guard let section = row.superview, !row.isHiddenOrHasHiddenAncestor else { return nil }
            let frame = listView.convert(row.frame, from: section)
            guard frame.intersects(seen) else { return nil }
            return InkPicture(of: row)?.ghost(row.bounds, frame: frame)
        }
    }

    /// They fade where they were, under the rows that take their place.
    func fadeGoneRows(_ ghosts: [InkGhostView]) {
        guard !ghosts.isEmpty, let run = InkSettle(in: listView) else { return }
        for ghost in ghosts {
            listView.addSubview(ghost, positioned: .below, relativeTo: listView.subviews.first)
            run.leave(ghost)
        }
        run.take(over: goneMotion)
        goneMotion = run
        run.start()
    }

    // MARK: Tabs | Agents

    /// The list as it is before the other side comes in (nil: the change is instant).
    func sideLeaving(for next: SidebarContent) -> (picture: InkGhostView, area: NSRect)? {
        guard settlesChanges, content.currentSpaceID == next.currentSpaceID, let old = content.project?.side, let new = next.project?.side,
              old != new, swipeOffset == 0, InkSettle(in: self) != nil else { return nil }
        // Under the switch, which stays (and is at the list's top when that is in sight).
        let top = max(0, projectSection.sideSwitch.convert(projectSection.sideSwitch.bounds, to: listView).maxY - scrollView.contentView.bounds.minY)
        var area = scrollView.frame
        area.origin.y += top
        area.size.height -= top
        guard area.height > 1, let picture = InkPicture(of: self, rect: area)?.ghost(area, frame: NSRect(origin: .zero, size: area.size)) else { return nil }
        return (picture, area)
    }

    /// The other side is in: it comes from where the switch says it is, the old one goes the other way.
    func settleSide(_ leaving: (picture: InkGhostView, area: NSRect)) {
        guard let run = InkSettle(in: self) else { return }
        let step = (content.project?.side == .agents ? 1 : -1) * InkSettle.T.sideStep
        let opening = InkGhostView(opening: leaving.area)
        opening.addSubview(leaving.picture)
        addSubview(opening, positioned: .above, relativeTo: scrollView)
        run.keep(opening)
        run.leave(leaving.picture, by: CGVector(dx: -step, dy: 0))
        let parts = projectSection.subviews.filter { $0 !== projectSection.sideSwitch } + listView.subviews.filter { $0 !== projectSection }
        for part in parts where !part.isHidden && !(part is InkGhostView) { run.arrive(part, from: CGVector(dx: step, dy: 0)) }
        run.take(over: sideMotion)
        sideMotion = run
        run.start()
    }
}

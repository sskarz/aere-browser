//
//  AgentPaneMotion.swift
//  Aere Browser
//
//  (2026-12-24, docs/features/smooth-transitions.md) A chat in motion: what it gains comes in and pushes the rest up, steps
//  unfold, and what stands round the message box (a card, the plan, what waits) comes, goes and makes room. Everything has
//  its place at once and only layers move (`InkSettle`). Text that streams in isn't moved: it is being read.
//

import AppKit

// MARK: - The conversation

/// Where the rows were, on screen, before a change.
@MainActor
struct AgentPaneRowsBefore {
    /// (The views are held: another one at a freed one's address isn't it.)
    fileprivate var places: [ObjectIdentifier: (view: NSView, place: InkSettle.Place)] = [:]
    /// The scroll view's top edge over the page's: `places` are from there.
    fileprivate let top: CGFloat

    fileprivate init(_ transcript: AgentPaneTranscriptView) {
        let scroll = transcript.contentView.documentVisibleRect
        top = transcript.frame.minY - scroll.minY
        // (A screenful around: what a change can bring into view.)
        let near = scroll.insetBy(dx: 0, dy: -scroll.height)
        for view in transcript.rows as [NSView] + [transcript.working] where !view.isHidden && view.frame.height > 0 && view.frame.intersects(near) {
            places[ObjectIdentifier(view)] = (view, InkSettle.place(of: view))
        }
    }
}

extension AgentPaneTranscriptView {
    /// Whether the chat gains something with `entries`: a row, a step, a row of another kind (not the next words of an answer).
    func gains(_ entries: [AgentPaneEntry], changed: IndexSet) -> Bool {
        guard !rows.isEmpty else { return entries.count == 1 }
        return entries.count > rows.count || changed.contains { index in
            guard index < rows.count, index < entries.count else { return false }
            if case .activity(let now) = entries[index].kind, case .activity(let was) = rows[index].entry.kind {
                return now.tools.count != was.tools.count || now.isRunning != was.isRunning
            }
            return false
        }
    }

    /// Makes `change`; the rows it moved settle, new ones come in from below. `part`: what the person unfolds or folds in a row.
    func settling(_ part: NSView? = nil, _ change: () -> Void) {
        guard !isSettling, !isHidden, let run = InkSettle(in: self) else { return change() }
        isSettling = true
        defer { isSettling = false }
        let before = AgentPaneRowsBefore(self)
        let showed = part?.isHiddenOrHasHiddenAncestor == false
        let ghost = part.flatMap { part -> InkGhostView? in
            guard showed, let document = documentView else { return nil }
            // (What shows of a view that doesn't clip can reach past its bounds.)
            let seen = part.visibleRect.intersection(part.bounds)
            return InkPicture(of: part, rect: seen)?.ghost(seen, frame: document.convert(seen, from: part))
        }
        change()
        if let part, let document = documentView {
            part.superview?.layoutSubtreeIfNeeded()
            let shows = !part.isHiddenOrHasHiddenAncestor
            if shows, !showed { run.fadeIn(part) }
            if !shows, showed, let ghost {
                document.addSubview(ghost, positioned: .below, relativeTo: document.subviews.first)
                run.leave(ghost)
            }
        }
        settle(from: before, with: run)
    }

    /// The scroll view is about to get another height because something under it came or went.
    func rowsBeforeResize() -> AgentPaneRowsBefore? {
        guard !isSettling, !isHidden, !staysStill, (superview as? AgentPaneView)?.keepsItsSize == true, InkSettle(in: self) != nil else { return nil }
        return AgentPaneRowsBefore(self)
    }

    func settle(from before: AgentPaneRowsBefore) {
        guard let run = InkSettle(in: self) else { return }
        settle(from: before, with: run)
    }

    private func settle(from before: AgentPaneRowsBefore, with run: InkSettle) {
        let scroll = contentView.documentVisibleRect
        let moved = before.top - (frame.minY - scroll.minY)
        for view in rows as [NSView] + [working] where !view.isHidden && view.frame.height > 0 {
            if let place = before.places[ObjectIdentifier(view)]?.place {
                let start = place.shown.minY + moved
                // (From out of sight to out of sight: nothing to see.)
                guard view.frame.intersects(scroll) || NSRect(x: scroll.minX, y: start, width: scroll.width, height: view.frame.height).intersects(scroll)
                else { continue }
                // The line under the newest message would run through what came in above it: it comes in under that instead.
                if view === working, view.frame.minY - start > view.frame.height * 1.5 {
                    run.arrive(view, from: CGVector(dx: 0, dy: InkSettle.T.rise))
                    continue
                }
                run.glide(view, by: CGVector(dx: 0, dy: start - view.frame.minY), speed: CGVector(dx: 0, dy: place.speed.dy))
            } else if view.frame.intersects(scroll) {
                run.arrive(view, from: CGVector(dx: 0, dy: InkSettle.T.rise))
            }
        }
        run.take(over: rowMotion)
        rowMotion = run
        run.start()
    }

    /// Another chat comes in: the one shown fades over it.
    func chatLeaving() -> InkGhostView? {
        // (It just came on screen, with a page or a Space: what it showed before was never seen here.)
        guard !isHidden, !rows.isEmpty, superview != nil, CACurrentMediaTime() - cameAt > InkSettle.T.panelLength, !comesWithPage,
              InkSettle(in: self) != nil else { return nil }
        return InkPicture(of: self)?.ghost(bounds, frame: frame)
    }

    private var comesWithPage: Bool {
        var view = superview
        while let now = view {
            if let desk = now as? ProjectDeskView, desk.changesPage { return true }
            if let card = now as? WebViewHostContainerView { return card.hasSpacePush || card.isTransitioning }
            view = now.superview
        }
        return false
    }

    func fade(_ ghost: InkGhostView) {
        guard let superview, let run = InkSettle(in: self) else { return }
        chatFade?.finish()
        superview.addSubview(ghost, positioned: .above, relativeTo: self)
        run.leave(ghost, fade: InkSettle.T.pageFade)
        chatFade = run
        run.start()
    }
}

extension NSView {
    /// `change` unfolds or folds `part` of a chat's row: the rows under it make room (alone, as in tests, it is just made).
    func unfolding(_ part: NSView? = nil, _ change: () -> Void) {
        if let transcript = enclosingScrollView as? AgentPaneTranscriptView { transcript.settling(part, change) } else { change() }
    }
}

// MARK: - Round the message box

extension AgentPaneView {
    /// What the last layout showed.
    struct Laid {
        var size = NSSize.zero
        var chat: ObjectIdentifier?
        var frames: [ObjectIdentifier: NSRect] = [:]
        /// (Held, so that another view at a freed one's address isn't taken for it.)
        var views: [NSView] = []
        /// No conversation yet.
        var isNew = false
    }

    /// The parts that come, go and move over each other's room.
    private var parts: [NSView] {
        [projectHero, folderLineLabel, changeInContextButton, empty, recentList, plan, queueView, composerCard] + [permissionCard].compactMap { $0 }
    }

    private var whatShows: Laid {
        var now = Laid(size: bounds.size, chat: transcript.shownChat, isNew: transcript.isHidden)
        for part in parts where !part.isHidden && part.frame.height > 0 {
            now.frames[ObjectIdentifier(part)] = part.frame
            now.views.append(part)
        }
        return now
    }

    /// In a layout, once what is round the message box has its place: only the box's own height changed.
    var onlyTypes: Bool { onlyTypes(from: laid, to: whatShows) }

    /// The pane isn't being resized (its parts move because one of them came or went).
    var keepsItsSize: Bool { laid.size == bounds.size && !inLiveResize && (superview as? ProjectDeskView)?.isSettling != true }

    /// Before a layout: pictures of what may go with it.
    func partsBeforeLayout() -> [(part: NSView, ghost: InkGhostView)] {
        guard keepsItsSize, laid.chat == transcript.shownChat, InkSettle(in: self) != nil else { return [] }
        // The new chat's heading and Recent go with the first message; the plan and the queue when they are done.
        let going: [NSView] = laid.frames[ObjectIdentifier(composerCard)] == nil || !(mode == .chat && !showsEmpty) ? []
            : [projectHero, empty, recentList].filter { !$0.isHidden }
        return going.compactMap { part in picture(of: part).map { (part, $0) } }
    }

    private func picture(of part: NSView) -> InkGhostView? {
        InkPicture(of: part)?.ghost(part.bounds, frame: InkSettle.place(of: part).shown)
    }

    /// Call before a part is taken away: its picture goes out with the next layout.
    func willRemove(_ part: NSView) {
        guard keepsItsSize, !part.isHidden, part.frame.height > 0, InkSettle(in: self) != nil, let ghost = picture(of: part) else { return }
        leavingParts.append((part, ghost))
    }

    /// After a layout: what came comes in, what went fades, the rest makes room.
    func settleParts(_ pictured: [(part: NSView, ghost: InkGhostView)]) {
        let before = laid, settles = keepsItsSize
        let now = whatShows, parts = parts
        laid = now
        let leaving = pictured.filter { $0.part.isHidden } + leavingParts
        leavingParts = []
        // (Cue goes with the edge he looks over.)
        var edgeFeel: CueFigure.Feel?
        defer { cue.stand(on: cueLedge, feel: edgeFeel, isResized: !settles) }
        guard settles, before.chat == now.chat, before.frames != now.frames, !onlyTypes(from: before, to: now) else { return }
        let box = ObjectIdentifier(composerCard)
        // The box goes from the middle of a new chat to its place: as far as a panel does.
        let far = abs((before.frames[box]?.maxY ?? 0) - (now.frames[box]?.maxY ?? 0)) > 80 && before.frames[box] != nil && now.frames[box] != nil
        guard let run = InkSettle(in: self, feel: far ? .far : .quiet) else { return }
        edgeFeel = far ? .far : .quiet
        if before.isNew, !transcript.isHidden {
            run.fadeIn(transcript)
            // The chat has a name now (or a pen writing one).
            if hasName { for view in [headerLogo, nameView, headerRule] as [NSView] where !view.isHidden { run.fadeIn(view) } }
        }
        for part in parts {
            guard let frame = now.frames[ObjectIdentifier(part)] else { continue }
            if let old = before.frames[ObjectIdentifier(part)] {
                var place = InkSettle.place(of: part)
                place.frame = old
                // (They stand on what is under them: their bottom edges move.)
                run.glide(part, by: CGVector(dx: place.shown.midX - frame.midX, dy: place.shown.maxY - frame.maxY), speed: place.speed)
            } else if !(part is AgentPaneQuestionCard) {  // (it has its own way in)
                run.arrive(part, from: CGVector(dx: 0, dy: InkSettle.T.rise))
            }
        }
        for (part, ghost) in leaving where part.isHidden || part.superview !== self {
            addSubview(ghost, positioned: .above, relativeTo: cue)
            run.leave(ghost)
        }
        run.take(over: partMotion)
        partMotion = run
        run.start()
    }

    /// A line more or less in the message box: the words are being typed, so nothing trails behind them.
    private func onlyTypes(from before: Laid, to now: Laid) -> Bool {
        let box = ObjectIdentifier(composerCard)
        guard Set(before.frames.keys) == Set(now.frames.keys), let old = before.frames[box], let new = now.frames[box] else { return false }
        return old.maxY == new.maxY && old.height != new.height
    }

    // MARK: Menus

    /// The menu that closes sinks back toward its button.
    func fadeMenu(_ menu: NSView, rises: Bool = true) {
        guard let run = InkSettle(in: self), let ghost = InkPicture(of: menu)?.ghost(menu.bounds, frame: menu.frame) else { return }
        addSubview(ghost)
        run.leave(ghost, by: CGVector(dx: 0, dy: rises ? InkSettle.T.rise : 0))
        run.start()
    }
}

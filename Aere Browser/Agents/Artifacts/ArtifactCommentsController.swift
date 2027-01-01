//
//  ArtifactCommentsController.swift
//  Aere Browser
//
//  (Agent experience PR D) Commenting in one artifact viewer (beside the chat or in a tab): the Comment button, comment
//  mode, the pins that follow the page, the note being written and the tray. The comments themselves are
//  `ArtifactComments`' (shared by every viewer of the artifact); who they go to is `ArtifactCommentSending`'s.
//

import AppKit
import WebKit

@MainActor
final class ArtifactCommentsController: NSObject {
    /// The note on screen.
    struct Writing {
        /// The comment's id, or a new one's.
        var id: UUID
        var artifactID: UUID
        var version: Int
        var anchor: ArtifactCommentAnchor
        var isNew: Bool
        var isSent: Bool
    }

    /// Weak: a page's answer, a send or a timer may come after the viewer is gone.
    private weak var viewer: ArtifactViewerView?
    let button = ArtifactCommentButton()
    let overlay = ArtifactCommentOverlay()
    let tray = ArtifactCommentTray()
    private(set) var writing: Writing?
    private(set) weak var clearedToast: ItemUndoToast?
    /// Why the last send didn't go (until something changes).
    private(set) var problem: String?
    private(set) var artifactID: UUID?
    /// The chat the person picked in ▾ (nil: the maker).
    private var picked: String?
    /// Comments not found on the page for `goneAfter` (an element that blinks isn't gone).
    private var gone: Set<UUID> = []
    private var goneSince: [UUID: Date] = [:]
    static let goneAfter: TimeInterval = 0.5
    /// How long the page may take to say what was clicked; then the pin is only a place.
    static var answerTimeout: Duration = .milliseconds(900)

    // Where the pins are: in the web view's points before its page zoom (nil: not on this page).
    private var places: [UUID: NSRect?] = [:]
    private var watched: [UUID] = []
    private var watchedAnchors: [ArtifactCommentAnchor] = []
    private var round = 0
    private(set) var isPageReady = false

    // One question at a time goes to the page while the pointer moves; the latest place waits.
    private var isAsking = false
    private var nextLook: (() -> Void)?
    var hasPendingLook: Bool { nextLook != nil }

    /// Every viewer's (the same artifact may show in two).
    private static let open = NSHashTable<ArtifactCommentsController>.weakObjects()

    /// Keeps the notes being written as comments (quit, or `window` closes).
    static func keepNotes(in window: NSWindow? = nil) {
        for one in open.allObjects where one.writing != nil && (window == nil || one.viewer?.window === window) { one.endNote(saving: true) }
    }

    /// The comments whose note is open with other words than were saved.
    static func beingRewritten(of artifact: UUID) -> Set<UUID> {
        Set(open.allObjects.compactMap { one in
            guard let writing = one.writing, !writing.isNew, writing.artifactID == artifact, let text = one.noteText,
                  ArtifactComment.cleanBody(text) != ArtifactComments.comment(writing.id, of: artifact)?.body else { return nil }
            return writing.id
        })
    }

    /// Whether Esc in `window` belongs to a comment's note, or to comment mode.
    static func takesEscape(in window: NSWindow?) -> Bool {
        let responder = window?.firstResponder
        if let overlay = responder as? ArtifactCommentOverlay { return overlay.isCommenting }
        return ((responder as? NSTextView)?.delegate as? NSTextField)?.identifier?.rawValue == ArtifactCommentNoteView.fieldIdentifier
    }

    init(viewer: ArtifactViewerView) {
        self.viewer = viewer
        super.init()
        viewer.commentButton = button
        viewer.bottomTray = tray
        viewer.addSubview(overlay, positioned: .above, relativeTo: viewer.surface)
        button.target = self
        button.action = #selector(commentPressed)
        overlay.onHover = { [weak self] in self?.look(at: $0) }
        overlay.onClick = { [weak self] in self?.clicked($0) }
        overlay.onSelect = { [weak self] in self?.selected($0, $1, isDone: $2) }
        overlay.onEscape = { [weak self] in self?.escape() ?? false }
        overlay.scrolled = { [weak viewer] in viewer?.surface.webView }
        tray.onSend = { [weak self] in self?.send() }
        tray.onPick = { [weak self] in self?.pickPressed() }
        tray.onClear = { [weak self] in self?.clear() }
        tray.onOpen = { [weak self] in
            self?.reveal($0)
            self?.isFromTray = self?.writing?.id == $0
        }
        tray.keyed.onEscape = { [weak self] in _ = self?.viewer.map { $0.window?.makeFirstResponder($0) } }
        tray.onRemove = { [weak self] in self?.remove($0) }
        viewer.surface.onWebView = { [weak self] in self?.pageChanged($0) }
        viewer.surface.onLoaded = { [weak self] in self?.pageIsReady() }
        viewer.surface.onLayout = { [weak self] in self?.placeAll() }
        viewer.surface.onPins = { [weak self] in self?.pinsMoved($0) }
        Self.open.add(self)
        ArtifactComments.observe()
        NotificationCenter.default.addObserver(self, selector: #selector(commentsChanged(_:)), name: ArtifactComments.changed, object: nil)
    }

    // MARK: Comment mode

    var isCommenting: Bool { overlay.isCommenting }

    @objc private func commentPressed() {
        // A design's or page's canvas has the tool itself.
        if let canvas = viewer?.surface.canvas, viewer?.isCanvas == true { return canvas.call("aereCanvas.tool('comment')") }
        setCommenting(!isCommenting)
    }

    func setCommenting(_ on: Bool) {
        guard on != isCommenting, !on || artifactID != nil else { return }
        if !on {
            endNote(saving: true)
            nextLook = nil
        }
        overlay.isCommenting = on
        button.isOn = on
        (viewer?.surface.webView as? ArtifactPageView)?.setIgnoresPointer(on)
        if on {
            viewer?.window?.makeFirstResponder(overlay)
        } else if let window = viewer?.window, (window.firstResponder as? NSView)?.isDescendant(of: overlay) == true {
            window.makeFirstResponder(viewer?.surface.webView)  // Space and the arrow keys scroll it again
        }
        refresh()
    }

    /// Esc: the note first, then comment mode.
    func escape() -> Bool {
        if writing != nil { endNote(saving: false); return true }
        guard isCommenting else { return false }
        setCommenting(false)
        return true
    }

    /// The viewer closes: what was typed is kept.
    func close() {
        endNote(saving: true)
        nextLook = nil
        overlay.isCommenting = false
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: What shows

    @objc private func commentsChanged(_ note: Notification) {
        if note.object as? UUID == artifactID { refresh() }
    }

    /// Follows the viewer (another artifact, version or size) and the comments.
    func refresh() {
        let shown = viewer?.version == nil ? nil : viewer?.artifactID
        if shown != artifactID {
            endNote(saving: true)
            artifactID = shown
            (picked, problem, places, gone, goneSince) = (nil, nil, [:], [], [:])
            clearedToast?.removeFromSuperview()
            if let shown, viewer?.isRemote != true { ArtifactComments.load(shown) } else { setCommenting(false) }
        }
        guard let artifactID, let artifact = viewer?.artifact, viewer?.isRemote != true, !artifact.kind.usesCanvas else {
            tray.show(.init())
            overlay.setPins([]) { _ in }
            viewer?.tellComments()
            return
        }
        let comments = ArtifactComments.open(artifactID)
        let drafts = comments.filter { $0.state == .draft }, sent = comments.filter { $0.state == .sent }
        var rows: [ArtifactCommentTray.Row] = []
        var pins: [ArtifactCommentOverlay.Pin] = []
        func add(_ comment: ArtifactComment, number: Int) {
            rows.append(.init(id: comment.id, number: number, place: comment.anchor.shortPlace, body: comment.body,
                              sentTo: comment.state == .sent ? Self.spoken(comment.sentTo) : nil, isMissing: gone.contains(comment.id)))
            pins.append(.init(id: comment.id, number: number, isSent: comment.state == .sent, spoken: "Comment \(number). \(comment.anchor.shortPlace): \(comment.body)"))
        }
        let next = ArtifactComments.nextNumber(artifactID)
        for (index, comment) in sent.enumerated() { add(comment, number: comment.anchor.number ?? index + 1) }
        for (index, comment) in drafts.enumerated() { add(comment, number: next + index) }
        if let writing, writing.isNew {
            pins.append(.init(id: writing.id, number: next + drafts.count, isSent: false, spoken: "New comment. \(writing.anchor.shortPlace)"))
        }
        overlay.setPins(pins) { [weak self] in self?.edit($0) }

        let targets = ArtifactCommentSending.targets(for: artifact)
        var look = ArtifactCommentTray.Look(rows: rows)
        look.showsClear = !rows.isEmpty
        look.target = drafts.isEmpty ? nil : target(in: targets)?.title
        look.canPick = targets.count > 1
        look.isBusy = ArtifactCommentSending.waking[artifactID] != nil
        look.isProblem = !look.isBusy && (problem != nil || !drafts.isEmpty && ArtifactCommentSending.cameBack[artifactID] != nil)
        look.caption = caption(artifactID, artifact: artifact, drafts: drafts, sent: sent)
        // (SEC-R2) The whole message, exactly as Send sends it.
        let numberedDrafts = drafts.enumerated().map { index, comment -> ArtifactComment in
            var copy = comment
            if copy.anchor.number == nil { copy.anchor.number = next + index }
            return copy
        }
        look.message = drafts.isEmpty ? nil : ArtifactComment.message(artifact, numberedDrafts)
        tray.show(look)
        viewer?.needsLayout = true
        track()
        placeAll()
    }

    private func caption(_ id: UUID, artifact: AereArtifact, drafts: [ArtifactComment], sent: [ArtifactComment]) -> String {
        if let who = ArtifactCommentSending.waking[id] { return "Starting \(who)…" }
        if let problem = problem ?? (drafts.isEmpty ? nil : ArtifactCommentSending.cameBack[id]) { return problem }
        func count(_ n: Int) -> String { n == 1 ? "1 comment" : "\(n) comments" }
        if !drafts.isEmpty {
            let versions = Set(drafts.map(\.version)).sorted()
            let on = versions.count == 1 ? "v\(versions[0])" : versions.count == 2 ? "v\(versions[0]) and v\(versions[1])" : "v\(versions[0]) to v\(versions[versions.count - 1])"
            // (SEC-R2) The message's own header (the artifact and its title, as the agent gets them) before Send.
            return "\(count(drafts.count)) on \(ArtifactComment.header(artifact, versions: on))" + (sent.isEmpty ? "" : " · \(sent.count) sent")
        }
        if !sent.isEmpty {
            let who = Set(sent.map { Self.spoken($0.sentTo) })
            return "\(count(sent.count)) sent" + (who.count == 1 ? " to \(who.first ?? "")" : "") + " · done when it’s updated"
        }
        return isCommenting ? "Click anything here, or select words, to comment on it." : ""
    }

    /// "t3", "the coordinator", "its chat".
    private static func spoken(_ sentTo: String?) -> String {
        switch sentTo {
        case "coordinator"?: "the coordinator"
        case "chat"?, nil: "its chat"
        case let label?: label
        }
    }

    // MARK: The page

    private func pageChanged(_ view: WKWebView) {
        isPageReady = false
        (view as? ArtifactPageView)?.setIgnoresPointer(isCommenting)
        // A page that never finishes loading still gets its pins.
        Task { @MainActor [weak self, weak view] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, let view, view === self.viewer?.surface.webView, !self.isPageReady else { return }
            self.pageIsReady()
        }
    }

    private func pageIsReady() {
        isPageReady = true
        watched = []
        watchedAnchors = []
        track()
    }

    private func isMissing(_ id: UUID) -> Bool { if let place = places[id] { place == nil } else { false } }

    /// The page on screen and its version (nil: it is still loading, or the version before it still shows).
    private var page: (view: WKWebView, version: Int)? {
        guard isPageReady, let surface = viewer?.surface, !surface.isReplacing, let view = surface.webView, let version = surface.shownVersion,
              surface.artifactID == artifactID else { return nil }
        return (view, version)
    }

    /// The page for a click; where it can't be asked yet, the person hears so.
    private func pageForClick() -> (view: WKWebView, version: Int)? {
        if let page { return page }
        overlay.lines = []
        notice("The artifact is still loading. Try again in a moment.", .info)
        return nil
    }

    /// Tells the page's script which pins to follow, when they changed.
    private func track() {
        guard isPageReady, let view = viewer?.surface.webView, let artifactID else { return }
        var list = ArtifactComments.open(artifactID).map { ($0.id, $0.anchor) }
        if let writing, writing.isNew { list.append((writing.id, writing.anchor)) }
        // (A place on the screen isn't one on the page. The script follows 120 at most.)
        list = list.filter { !$0.1.onScreen }.suffix(120)
        let ids = list.map(\.0), anchors = list.map(\.1)
        guard ids != watched || anchors != watchedAnchors else { return }
        (watched, watchedAnchors) = (ids, anchors)
        places = places.filter { ids.contains($0.key) }
        goneSince = goneSince.filter { ids.contains($0.key) }
        gone.formIntersection(ids)
        round += 1
        let mine = round
        ArtifactCommentScript.call("watch", ["pins": anchors.map(\.forPage), "round": mine], in: view) { [weak self] found in
            guard let self, mine == self.round, let found = found as? [Any] else { return }
            self.take(found)
        }
    }

    private func pinsMoved(_ message: [Any]) {
        guard let stamp = message.first as? NSNumber, stamp.intValue == round else { return }
        take(Array(message.dropFirst()))
    }

    private func take(_ found: [Any]) {
        guard found.count == watched.count else { return }
        for (id, place) in zip(watched, found) {
            places[id] = .some(Self.rect(place))
            // (Counted from when it was last seen or last gone: the tray doesn't blink with the page.)
            if isMissing(id) == gone.contains(id) { goneSince[id] = nil } else if goneSince[id] == nil { goneSince[id] = Date() }
        }
        placeAll()
        if !goneSince.isEmpty { lookForGone() }
    }

    private var isLookingForGone = false
    /// Says in the tray what has been off the page (or back on it) for `goneAfter`.
    private func lookForGone() {
        guard !isLookingForGone else { return }
        isLookingForGone = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.goneAfter))
            guard let self else { return }
            self.isLookingForGone = false
            let now = Date()
            let changed = self.goneSince.filter { now.timeIntervalSince($0.value) >= Self.goneAfter * 0.9 }.map(\.key)
            for id in changed {
                self.goneSince[id] = nil
                self.gone.formSymmetricDifference([id])
            }
            if !changed.isEmpty { self.refresh() }
            if !self.goneSince.isEmpty { self.lookForGone() }
        }
    }

    static func rect(_ value: Any?) -> NSRect? {
        ArtifactCommentAnchor.numbers(value, count: 4, within: -10_000_000...10_000_000).map { NSRect(x: $0[0], y: $0[1], width: max(0, $0[2]), height: max(0, $0[3])) }
    }

    private func placeAll() {
        for id in watched { overlay.place(id, at: (places[id] ?? nil).map(toOverlay)) }
        guard let writing else { return }
        let place = (places[writing.id] ?? nil).map(toOverlay)
        overlay.outline = place
        overlay.placeNote(at: place)
    }

    /// Between the script's points and the overlay's: the page may be laid out wider than it shows (`layoutWidth`).
    private func toOverlay(_ rect: NSRect) -> NSRect {
        guard let view = viewer?.surface.webView else { return rect }
        let zoom = view.pageZoom
        return overlay.convert(NSRect(x: rect.minX * zoom, y: rect.minY * zoom, width: rect.width * zoom, height: rect.height * zoom), from: view)
    }

    private func toPage(_ point: NSPoint) -> NSPoint {
        guard let view = viewer?.surface.webView else { return point }
        let at = view.convert(point, from: overlay)
        return NSPoint(x: at.x / view.pageZoom, y: at.y / view.pageZoom)
    }

    // MARK: Looking and clicking

    /// Runs `body` now, or after the question the page is still answering (only the last one asked waits).
    private func ask(_ body: @escaping () -> Void) {
        if isAsking { nextLook = body } else { body() }
    }

    private func call(_ function: String, _ arguments: [String: Any], then: @escaping (Any?) -> Void) {
        guard let view = viewer?.surface.webView else { return then(nil) }
        isAsking = true
        var isDone = false
        let finish: (Any?) -> Void = { [weak self] found in
            guard !isDone else { return }
            isDone = true
            self?.isAsking = false
            then(found)
            if let next = self?.nextLook, self?.isAsking == false {
                self?.nextLook = nil
                next()
            }
        }
        ArtifactCommentScript.call(function, arguments, in: view, then: finish)
        // A page stuck in a loop never answers.
        Task { @MainActor in
            try? await Task.sleep(for: Self.answerTimeout)
            finish(nil)
        }
    }

    private func look(at point: NSPoint?) {
        guard writing == nil, isCommenting else { return }
        guard let point else {
            nextLook = nil
            overlay.outline = nil
            return
        }
        ask { [weak self] in
            guard let self, self.isCommenting, let page = self.page else { return }
            let at = self.toPage(point)
            self.call("at", ["x": at.x, "y": at.y, "full": false]) { found in
                guard self.writing == nil, self.isCommenting, self.page?.view === page.view else { return }
                self.overlay.outline = Self.rect((found as? [String: Any])?["view"]).map(self.toOverlay)
            }
        }
    }

    private func clicked(_ point: NSPoint) {
        endNote(saving: true)
        nextLook = nil
        guard let artifactID, let (view, version) = pageForClick() else { return }
        let at = toPage(point), size = view.bounds.size
        call("at", ["x": at.x, "y": at.y, "full": true]) { [weak self] found in
            guard let self, self.isCommenting, self.artifactID == artifactID, self.page?.view === view else { return }
            let found = found as? [String: Any]
            let zoom = view.pageZoom
            let anchor = found.map(ArtifactCommentAnchor.init(page:))
                ?? ArtifactCommentAnchor(x: size.width > 0 ? at.x * zoom / size.width : 0, y: size.height > 0 ? at.y * zoom / size.height : 0)
            self.write(anchor, at: Self.rect(found?["view"]) ?? NSRect(origin: at, size: .zero), version: version)
        }
    }

    private func selected(_ from: NSPoint, _ to: NSPoint, isDone: Bool) {
        if writing != nil { endNote(saving: true) }
        guard let artifactID, let (view, version) = isDone ? pageForClick() : page else { return }
        overlay.outline = nil
        let a = toPage(from), b = toPage(to)
        let arguments: [String: Any] = ["x": a.x, "y": a.y, "toX": b.x, "toY": b.y, "full": isDone]
        let body: () -> Void = { [weak self] in
            self?.call("between", arguments) { found in
                guard let self, self.isCommenting, self.artifactID == artifactID, self.page?.view === view else { return }
                let found = found as? [String: Any]
                let lines = ((found?["lines"] as? [Any]) ?? []).prefix(60).compactMap(Self.rect).map(self.toOverlay)
                guard isDone else {
                    self.overlay.lines = Array(lines)
                    return
                }
                self.overlay.lines = []
                // Nothing selected (a drag over a picture): a comment on where it began.
                guard let found, found["text"] is String else { return self.clicked(from) }
                self.write(ArtifactCommentAnchor(page: found), at: Self.rect(found["view"]) ?? NSRect(origin: b, size: .zero), version: version)
            }
        }
        // The end of the selection isn't replaced by anything that waits.
        if isDone { nextLook = nil; body() } else { ask(body) }
    }

    // MARK: The note

    func write(_ anchor: ArtifactCommentAnchor, at place: NSRect, version: Int) {
        guard let artifactID, writing == nil else { return }
        // Before anything is typed, so no words are ever refused.
        guard ArtifactComments.drafts(artifactID).count < ArtifactComments.most else {
            notice("An artifact holds \(ArtifactComments.most) unsent comments at most. Send these first.", .problem)
            return
        }
        let id = UUID()
        places[id] = .some(place)
        show(Writing(id: id, artifactID: artifactID, version: version, anchor: anchor, isNew: true, isSent: false), text: "")
        refresh()
    }

    /// Opens the note of a comment there is.
    func edit(_ id: UUID) {
        guard let artifactID, writing?.id != id else { return }
        endNote(saving: true)
        guard let comment = ArtifactComments.comment(id, of: artifactID) else { return }
        show(Writing(id: id, artifactID: artifactID, version: comment.version, anchor: comment.anchor, isNew: false, isSent: comment.state == .sent), text: comment.body)
        placeAll()
    }

    private func show(_ next: Writing, text: String) {
        writing = next
        let note = ArtifactCommentNoteView(place: next.anchor.place, text: text, isNew: next.isNew, isSent: next.isSent)
        note.onSave = { [weak self] _ in self?.endNote(saving: true) }
        note.onCancel = { [weak self] in self?.endNote(saving: false) }
        note.onRemove = { [weak self] in self?.remove(next.id) }
        note.onFull = { [weak self] in self?.notice("A comment holds 2,000 characters at most.", .problem) }
        overlay.show(note: note)
        // (Its pin isn't on this page: at the bottom, above the tray.)
        let place = (places[next.id] ?? nil).map(toOverlay)
        overlay.placeNote(at: place ?? NSRect(x: overlay.bounds.midX, y: overlay.bounds.maxY, width: 0, height: 0))
        overlay.outline = place
        if !next.isSent { viewer?.window?.makeFirstResponder(note.field) }
    }

    /// The open note was opened from its row in the tray.
    private var isFromTray = false

    private var noteText: String? { overlay.note.map { $0.field.currentEditor()?.string ?? $0.field.stringValue } }

    /// Closes the note; `saving`: an empty one is dropped, anything else is kept.
    func endNote(saving: Bool) {
        guard let done = writing, let note = overlay.note, let text = noteText else { return }
        writing = nil
        let hadFocus = (viewer?.window?.firstResponder as? NSView)?.isDescendant(of: note) ?? false
        overlay.show(note: nil)
        overlay.outline = nil
        // (The keyboard goes back to the row in the tray that opened it.)
        if hadFocus, !isFromTray || !tray.keyed.focus(done.id.uuidString) {
            viewer?.window?.makeFirstResponder(isCommenting ? overlay : viewer as NSView?)
        }
        isFromTray = false
        if saving, !done.isSent {
            if done.isNew {
                let added = ArtifactComments.add(done.anchor, body: text, to: done.artifactID, version: done.version)
                if let added {
                    problem = nil
                    places[added.id] = places[done.id]
                }
            } else {
                ArtifactComments.rewrite(done.id, of: done.artifactID, body: text)
            }
        }
        if done.isNew { places[done.id] = nil }
        if done.artifactID == artifactID { refresh() }
    }

    // MARK: The tray

    private func reveal(_ id: UUID) {
        guard let artifactID, let comment = ArtifactComments.comment(id, of: artifactID) else { return }
        if isPageReady, !isMissing(id), !comment.anchor.onScreen, let view = viewer?.surface.webView {
            ArtifactCommentScript.call("reveal", ["pin": comment.anchor.forPage], in: view) { _ in }
        }
        edit(id)
    }

    private func remove(_ id: UUID) {
        guard let artifactID else { return }
        if writing?.id == id { endNote(saving: false) }
        problem = nil
        offerUndo(ArtifactComments.remove([id], of: artifactID), verb: "Removed")
    }

    /// (A design's) The person is done with it.
    func resolve(_ id: UUID) {
        guard let artifactID else { return }
        offerUndo(ArtifactComments.remove([id], of: artifactID), verb: "Resolved")
    }

    func clear() {
        guard let artifactID else { return }
        endNote(saving: true)
        problem = nil
        offerUndo(ArtifactComments.remove(ArtifactComments.open(artifactID).map(\.id), of: artifactID), verb: "Cleared")
    }

    private func offerUndo(_ gone: [ArtifactComment], verb: String) {
        clearedToast?.removeFromSuperview()
        guard !gone.isEmpty else { return }
        // At the bottom of the artifact, not of the page card: its comments were there.
        let toast = ItemUndoToast(identifier: "aere.artifactCommentsClearedToast", label: "Comments cleared")
        toast.onUndo = { [weak toast] in
            toast?.removeFromSuperview()
            ArtifactComments.restore(gone)
        }
        guard let viewer else { return }
        viewer.layoutSubtreeIfNeeded()
        toast.offer(gone.count == 1 ? "\(verb) 1 comment" : "\(verb) \(gone.count) comments", in: viewer, anchor: viewer.toastPlace)
        clearedToast = toast
    }

    // MARK: Sending

    private func target(in targets: [ArtifactCommentTarget]) -> ArtifactCommentTarget? { targets.first { $0.label == picked } ?? targets.first }

    /// Who Send sends to.
    var target: ArtifactCommentTarget? { viewer?.artifact.flatMap { target(in: ArtifactCommentSending.targets(for: $0)) } }

    private func pickPressed() {
        guard let menu = targetMenu() else { return }
        viewer?.browser?.popUpProjectMenu(menu, from: tray.pickButton)
    }

    /// The maker, the coordinator and the running threads; picking one changes who Send sends to.
    func targetMenu() -> NSMenu? {
        guard let artifact = viewer?.artifact else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let targets = ArtifactCommentSending.targets(for: artifact), current = target(in: targets)
        for target in targets {
            let item = menu.addAction(target.title + (target.place == .asleep ? " (asleep)" : ""), "aere.menu.artifact.comments.to.\(target.label)") { [weak self] in
                self?.picked = target.label
                self?.problem = nil
                self?.refresh()
            }
            item.state = target == current ? .on : .off
        }
        return menu
    }

    func send() {
        endNote(saving: true)
        guard let artifactID, let target else { return }
        problem = nil
        let browser = viewer?.browser, pane = browser?.agentPaneController
        Task { @MainActor [weak self, weak browser] in
            let outcome = await ArtifactCommentSending.send(artifactID, to: target, pane: pane)
            // Said also where the viewer closed or shows something else by now.
            switch outcome {
            case .sent(let count, let who): browser?.rootView.pageNotice.show("Sent \(count == 1 ? "1 comment" : "\(count) comments") to \(who).", kind: .saved)
            case .kept(let why): browser?.rootView.pageNotice.show(why, kind: .problem)
            }
            guard let self, self.artifactID == artifactID else { return }
            switch outcome {
            case .sent: if self.writing == nil { self.setCommenting(false) }  // (a note begun meanwhile goes on)
            case .kept(let why): self.problem = why
            }
            self.refresh()
        }
    }

    private func notice(_ text: String, _ kind: PageNoticeView.Kind) { viewer?.browser?.rootView.pageNotice.show(text, kind: kind) }
}

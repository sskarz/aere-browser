//
//  AgentPaneCue.swift
//  Aere Browser
//
//  (2026-12-24, docs/features/cue-mascot.md) Cue in a chat: he looks over the top edge of the message box, or of whatever
//  stands on it (a card that asks something, the plan, what waits). Large in a new chat, between its heading and the box;
//  the box takes him along when the first message goes. He shows what the agent does:
//
//    at rest     looks at what is being typed, or at the pointer when it is near; asleep after a while
//    at work     looks at the pen of the working line
//    needs you   comes up with a red "!" and looks at the question
//    done        happy eyes and a red check, for a moment
//    stopped     a red "?"
//    another chat  goes down and comes up again
//    in the way  the pointer is on him and words of the chat are behind him: he goes down until it leaves
//
//  His view covers the pane under its boxes and takes no clicks. Nothing of him moves by itself: what he does later (sleep,
//  blink, stop being happy) is one work item each.
//

import AppKit

final class CuePerchView: CueStageView {
    enum Mood: String { case rest, work, ask = "needs you", done, stuck }

    /// What he looks over.
    struct Ledge: Equatable {
        /// The middle of him, on the edge.
        var point: CGPoint
        /// In a new chat; `isLarge`: in one that fills the page.
        var isNew = false
        var isLarge = false
        /// All of him shows: he stands under the heading (a new chat with no box yet).
        var isWhole = false

        var scale: CGFloat { isNew ? (isLarge ? 1.12 : 0.95) : 0.6 }
        /// How much of him shows over the edge.
        var up: CGFloat { isWhole ? CueArt.size.height * scale : isLarge ? 75 : 64 }
    }

    /// The room he needs over a box in a chat, beside what the chat leaves free under its last line anyway.
    static let room: CGFloat = 36
    /// Between a new chat's heading and its box, with `room` left for it, and whether he stands there. It gives way point by
    /// point as the box grows, so the box doesn't jump when he has to go.
    static func gap(isLarge: Bool, in room: CGFloat) -> (gap: CGFloat, stands: Bool) {
        let up = Ledge(point: .zero, isNew: true, isLarge: isLarge).up
        let gap = min(up + 28, max(24, room - 16))
        return (gap, gap >= up + 6)
    }
    static let happyLength: TimeInterval = 2.4
    static let sleepsAfter: TimeInterval = 8
    private static let duckLength: TimeInterval = 0.15
    /// How long the pointer is gone before he comes back.
    static let backAfter: TimeInterval = 0.35
    /// How long he waits for a new chat's box: longer than it takes in the first pane after a launch.
    private static let boxWait: TimeInterval = 1.5
    private static let blinkEvery: TimeInterval = 4.2
    /// Behind the edge, out of sight.
    private static let under: CGFloat = -28

    private(set) var ledge: Ledge?
    private(set) var isAsleep = false
    var mood: Mood { isHappy ? .done : agentMood }
    private var agentMood = Mood.rest
    private var isHappy = false
    private var isDucked = false
    /// The pointer wants the words behind him.
    private(set) var isAside = false
    private var waitsForBox = false
    private var chat: AnyHashable?
    private var stoodFor: AnyHashable?
    private var lastFinish: Date?

    /// Where the pen of the working line is, and the caret in a box with words in it (in this view).
    var pen: () -> CGPoint? = { nil }
    var caret: () -> CGPoint? = { nil }
    /// Whether words of the chat are in a part of this view.
    var hasWords: (NSRect) -> Bool = { _ in false }
    private var pointer: CGPoint?
    private var pointerArea: NSTrackingArea?

    private enum Later: Hashable { case calm, sleep, blink, comeUp, comeBack }
    private var later: [Later: DispatchWorkItem] = [:]
    private var lastStir = Date.distantPast

    init() {
        super.init(castsShadow: true)
        // (Nothing of him shows until he has a place: a thread's panel never gives him one.)
        figure.cut(at: 3)
        figure.rise(to: Self.under, feel: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: What the agent does

    /// `finish`: when the chat's last turn ended well.
    func show(_ status: AgentPaneChatStatus.Kind?, finish: Date?, chat: AnyHashable?) {
        let isSame = chat == self.chat
        self.chat = chat
        let new: Mood = switch status {
        case .working, .waiting: .work
        case .needsYou: .ask
        case .failed: .stuck
        case .starting, .ready, .resting, .ended, nil: .rest
        }
        // (While he works or asks, a finish waits: the chat may say so a moment before it is ready.)
        let finished = new == .rest && finish.map { $0 > lastFinish ?? .distantPast } ?? false
        if !isSame || finished { lastFinish = finish }
        guard new != agentMood || !isSame || finished else { return }
        let celebrates = finished && isSame && finish.map { Date().timeIntervalSince($0) < Self.happyLength } == true
        agentMood = new
        if celebrates || new != .rest || !isSame { setHappy(celebrates) }
        stir()
        pose()
    }

    private func setHappy(_ on: Bool) {
        isHappy = on
        cancel(.calm)
        guard on else { return }
        plan(.calm, in: Self.happyLength) { cue in
            cue.isHappy = false
            cue.stir()
            cue.pose()
        }
    }

    // MARK: Where he stands

    /// `feel`: how the edge itself goes there (nil: it is there at once).
    func stand(on new: Ledge?, feel: CueFigure.Feel?, isResized: Bool) {
        let old = ledge, isOther = stoodFor != chat && !(old?.isNew == true && new?.isNew == true)
        stoodFor = chat
        ledge = new
        guard let new else {
            isAside = false
            cancel(.comeBack)
            if old != nil { pose() }
            return cancel(.blink)
        }
        // (What is behind him there, the chat says once it is laid out.)
        let isBack = isAside && (isOther || new.isNew)
        if isBack {
            isAside = false
            cancel(.comeBack)
        }
        // Another chat: he goes down and comes up in it. (Where he can't move, he is just there.)
        let swaps = isOther && old != nil && feel == nil && !isResized && figure.canMove
        let isMoved = old.map { $0.point != new.point || $0.scale != new.scale } ?? true
        // (From an edge to where there is none he doesn't glide: nothing would hide his lower half on the way.)
        let isLifted = old.map { new.isWhole && !$0.isWhole } ?? true
        // A new chat is without its box for a moment, until its agent is there: he waits for it. (Also in a pane that is only
        // about to slide in, and where he fades instead of moving.)
        let waits = isLifted && new.isWhole && isOnStage
        let boxCame = waitsForBox && !new.isWhole
        if isMoved || old?.isWhole != new.isWhole {
            if swaps || isLifted { figure.rise(to: Self.under, feel: nil) }
            // (Whole, he still comes from behind his foot line and sinks behind it.)
            figure.cut(at: new.isWhole ? 16 : 3)
            // (The box came later than he waits for it: he steps onto it.)
            let steps = old?.isWhole == true && !new.isWhole && !boxCame && !isResized
            figure.stand(at: new.point, scale: new.scale, feel: isLifted ? nil : feel ?? (steps ? .hop : nil))
        }
        if swaps || waits || boxCame {
            isDucked = waits || boxCame || !isMoved
            waitsForBox = waits
            cancel(.comeUp)
            if isDucked {
                plan(.comeUp, in: waits ? Self.boxWait : Self.duckLength) { cue in
                    cue.isDucked = false
                    cue.waitsForBox = false
                    cue.pose()
                    cue.figure.blink()
                }
            }
        }
        guard old != new || swaps || isBack else { return watch() }
        pose()
        if swaps, isMoved { figure.blink() }
    }

    /// He was here already, in the picture of the page that slid in with its Space: he doesn't come up again. (A new chat
    /// without its box yet: he still waits for it.)
    func arrive() {
        if isDucked, !waitsForBox {
            cancel(.comeUp)
            isDucked = false
            pose()
        }
        figure.arrive()
    }

    // MARK: Poses

    private func pose() {
        figure.fadeIfReduced()
        let mood = mood
        guard let ledge, !isDucked, !isAside else { return figure.rise(to: Self.under, feel: .quiet) }
        let sleeps = isAsleep && mood == .rest && !ledge.isNew
        figure.rise(to: ledge.isNew ? ledge.up : up)
        let tilt: CGFloat = switch mood {
        case .rest: sleeps ? -9 : -6
        case .work: -1
        case .ask: 3
        case .done: -4
        case .stuck: 6
        }
        figure.show(.init(eyes: mood == .done ? .happy : sleeps ? .shut : .open, tilt: tilt, isStamped: mood == .done,
                          mark: mood == .ask ? .bang : mood == .stuck ? .question : nil))
        planBlink()
        watch()
    }

    /// How much of him shows over a box in a chat.
    private var up: CGFloat {
        switch mood {
        case .rest: isAsleep ? 33 : 36
        case .work: 41
        case .ask: 52
        case .done: 50
        case .stuck: 44
        }
    }

    /// Where he looks.
    private func watch() {
        guard let ledge, !isDucked, !isAside else { return }
        switch mood {
        case .work:
            if let pen = pen() { return figure.look(at: pen) }
        case .ask:
            // At the answer under the pointer, else at the question.
            guard let pointer, pointer.y > ledge.point.y, figure.canMove else { return figure.look(0.35, 0.9) }
            return figure.look(at: pointer)
        case .rest where !isAsleep || ledge.isNew:
            if let caret = caret() { return figure.look(at: caret) }
            if let pointer, isNear(pointer), figure.canMove { return figure.look(at: pointer) }
        case .rest, .done, .stuck: break
        }
        figure.look(0, 0)
    }

    private func isNear(_ point: CGPoint) -> Bool {
        guard let ledge else { return false }
        return hypot(point.x - ledge.point.x, point.y - ledge.point.y) < (ledge.isNew ? 900 : 190)
    }

    // MARK: Out of the way

    /// He stands over `transcript`, which goes on behind him.
    func standsOver(_ transcript: AgentPaneTranscriptView) {
        hasWords = { [weak self, weak transcript] rect in self.flatMap { transcript?.hasWords(in: rect, of: $0) } ?? false }
        transcript.onWordsMoved = { [weak self] in self?.makeWay() }
        transcript.onSelecting = { [weak self] in
            guard let self, let event = NSApp.currentEvent, event.window === self.window, event.type == .leftMouseDragged else { return }
            pointer = convert(event.locationInWindow, from: nil)
            makeWay()
        }
    }

    /// Down while the pointer is on him and words are behind him, so that they can be read and selected. At the end of a chat
    /// there are none, and he stays.
    private func makeWay() {
        guard let ledge, pointer != nil || isAside else { return }
        let width = CueArt.size.width * ledge.scale + 12
        let spot = NSRect(x: ledge.point.x - width / 2, y: ledge.point.y - up - 4, width: width, height: up + 4)
        if let pointer, !ledge.isNew, spot.contains(pointer), hasWords(spot) {
            cancel(.comeBack)
            guard !isAside else { return }
            isAside = true
            pose()
        } else if isAside, later[.comeBack] == nil {
            plan(.comeBack, in: Self.backAfter) { cue in
                cue.isAside = false
                cue.pose()
                cue.figure.blink()
            }
        }
    }

    // MARK: Awake and asleep

    /// Something is going on by him: he is awake, for a while.
    func stir() {
        lastStir = Date()
        if isAsleep {
            isAsleep = false
            pose()
        }
        if later[.sleep] == nil { planSleep(in: Self.sleepsAfter) }
    }

    /// Something was typed.
    func typed() {
        stir()
        watch()
    }

    private func planSleep(in wait: TimeInterval) {
        guard agentMood == .rest, isOnStage else { return }
        plan(.sleep, in: wait) { cue in
            guard cue.agentMood == .rest, !cue.isAsleep else { return }
            let left = Self.sleepsAfter - Date().timeIntervalSince(cue.lastStir)
            guard left <= 0.1 else { return cue.planSleep(in: left) }
            cue.isAsleep = true
            cue.pose()
        }
    }

    private func planBlink() {
        guard ledge != nil, mood == .work, figure.mayLoop else { return cancel(.blink) }
        guard later[.blink] == nil else { return }
        plan(.blink, in: Self.blinkEvery) { cue in
            cue.figure.blink()
            cue.planBlink()
        }
    }

    /// He may change by himself (not in a test, unless it asks for motion).
    private var isOnStage: Bool {
        window != nil && (AereMotion.durationOverride.map { $0 > 0 } ?? !AereLaunchOptions.current.isXCTestHost)
    }

    private func cancel(_ what: Later) { later.removeValue(forKey: what)?.cancel() }

    private func plan(_ what: Later, in wait: TimeInterval, _ action: @escaping (CuePerchView) -> Void) {
        cancel(what)
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.later[what] = nil
                action(self)
            }
        }
        later[what] = item
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: item)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { stir() } else { cancel(.sleep) }
    }

    override func updateMotion() {
        super.updateMotion()
        planBlink()
    }

    // MARK: The pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard pointerArea == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        pointerArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        pointer = point
        makeWay()
        guard figure.canMove else { return }
        if isNear(point) { stir() }
        watch()
    }

    override func mouseExited(with event: NSEvent) {
        pointer = nil
        makeWay()
        watch()
    }
}

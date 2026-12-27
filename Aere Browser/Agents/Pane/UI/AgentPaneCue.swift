//
//  AgentPaneCue.swift
//  Aere Browser
//
//  (2026-12-24, docs/features/cue-mascot.md) Cue in a chat: he looks over the top edge of the message box, or of whatever
//  stands on it (a card that asks something, the plan, what waits). Large in a new chat, between its heading and the box;
//  the box takes him along when the first message goes. He shows what the agent does:
//
//    at rest     looks at what is being typed, or at the pointer when it is near; fidgets once, asleep after a while
//    at work     thinks beside a cloud, reads line by line, writes his card full, or looks at the pen of the working line; two
//                more look over the edge while several tools run at once
//    needs you   comes up with a red "!", looks at the question, knocks, and leans to the answer under the pointer
//    done        turns over: happy eyes and a red check, for a moment; after a long job he jumps for joy
//    stopped     hangs his head, a red "?"; when a plan is used up the ink of his red line is out until it is there again
//    another Mac that isn't there  asleep and pale
//    another chat  goes down and comes up again
//    in the way  the pointer is on him and words of the chat are behind him: he goes down until it leaves
//
//  (2026-12-27) A person can play with him: tap, hold down, stroke, pull along the edge, pull out and throw (`CuePlay`).
//
//  His view covers the pane under its boxes; only he himself takes clicks. What he does later (sleep, blink, knock, stop being
//  happy) is one work item each.
//

import AppKit

final class CuePerchView: CueStageView {
    enum Mood: String { case rest, work, ask = "needs you", done, stuck, spent = "used up", away }

    /// What the agent does while it works.
    enum Doing {
        case think, read, write, other

        /// From the words of the working line (`AgentPaneChat.workingLabel`).
        init(_ phrase: String) {
            self = switch phrase {
            case "thinking": .think
            case "writing", "editing files", "making an artifact", "working on an artifact": .write
            case "using the browser", "searching": .read
            case _ where ["reading", "looking", "checking"].contains(where: phrase.hasPrefix): .read
            default: .other
            }
        }
    }

    /// What he looks over.
    struct Ledge: Equatable {
        /// The middle of him, on the edge.
        var point: CGPoint
        /// In a new chat; `isLarge`: in one that fills the page.
        var isNew = false
        var isLarge = false
        /// All of him shows: he stands under the heading (a new chat with no box yet).
        var isWhole = false
        /// The edge, from one end to the other: he can be pulled along it.
        var sides: ClosedRange<CGFloat>?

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
    /// After a job this long he jumps for joy.
    static let bigJob: TimeInterval = 120
    private static let joyLength: TimeInterval = 3.7
    static let sleepsAfter: TimeInterval = 9.5
    private static let fidgetsAfter: TimeInterval = 4.2
    private static let knocksAfter: [TimeInterval] = [5, 7]
    /// Longer than it takes to write his card full (`CueLayers.writeLength`).
    private static let pageLength: TimeInterval = 5.2
    /// What he does at work he does at least this long.
    private static let doesFor: TimeInterval = 1.2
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
    /// A menu opened over him: he would look out between it and the box.
    private var isCovered = false
    private var isGone: Bool { isDucked || isAside || isCovered }
    private var waitsForBox = false
    private var chat: AnyHashable?
    private var stoodFor: AnyHashable?
    private var lastFinish: Date?
    /// When the turn that runs began.
    private var began: Date?
    private var doing = Doing.other
    private var doingSince = Date.distantPast
    /// Several tools run at once.
    private var isMany = false
    private var manySince: Date?
    /// The plan was used up and is there again.
    private var isFilled = false
    /// When it is, as far as he was told.
    private var fillsAt: Date?
    /// Words were in the box: how many characters at most.
    private var typedMost = 0
    private var hasFidgeted = false
    private static var saidHello = false

    /// Two more of him, for work on several things. Made when they are needed.
    private var mates: [CueFigure] = []
    private static let mateSize: CGFloat = 0.8
    /// From him, in the icon's units.
    private static let mateX: [CGFloat] = [84, 158]
    override var figures: [CueFigure] { [figure] + mates }

    /// What is before the edge (his fingertips, he himself in the hand): over everything else of the pane.
    private let frontView = CueFrontView()

    /// A file is held over the pane.
    var isOffered = false {
        didSet {
            guard isOffered != oldValue else { return }
            stir()
            pose()
        }
    }
    /// The edge under him gets a push (points).
    var onBump: ((CGFloat) -> Void)?
    /// How long the text in the box is.
    var typedLength: () -> Int = { 0 }

    /// Where the pen of the working line is, and the caret in a box with words in it (in this view).
    var pen: () -> CGPoint? = { nil }
    var caret: () -> CGPoint? = { nil }
    /// Whether words of the chat are in a part of this view.
    var hasWords: (NSRect) -> Bool = { _ in false }
    private var pointer: CGPoint?
    private var pointerArea: NSTrackingArea?

    private enum Later: Hashable { case calm, sleep, blink, comeUp, comeBack, does, knock, page, fill }
    private var later: [Later: DispatchWorkItem] = [:]
    private var lastStir = Date.distantPast

    init() {
        super.init(castsShadow: true)
        frontView.cue = self
        figure.onFront = { [weak self] isUsed in self?.setFront(isUsed) }
        figure.play.onTouch = { [weak self] in
            self?.stir()
            self?.poseMates()
        }
        figure.play.onBump = { [weak self] in self?.onBump?($0) }
        // (Nothing of him shows until he has a place: a thread's panel never gives him one.)
        figure.cut(at: 3)
        figure.rise(to: Self.under, feel: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: What the agent does

    /// `finish`: when the chat's last turn ended well. `began`: when the one that runs began. `spentUntil`: the agent can't go on because
    /// its plan is used up, and when it is there again (`distantFuture`: nobody knows).
    func show(_ status: AgentPaneChatStatus.Kind?, finish: Date?, chat: AnyHashable?, began: Date? = nil, doing: Doing = .other, tools: Int = 0,
              spentUntil: Date? = nil, isAway: Bool = false) {
        let isSame = chat == self.chat, old = agentMood
        self.chat = chat
        if !isSame {
            (self.began, typedMost) = (nil, 0)
            cancel(.does)
        }
        if let began { self.began = began }
        // (Most agents are ready again after a turn that ran into a limit.)
        let mayBeSpent = [.failed, .ready, .resting].contains(status), isSpent = mayBeSpent && spentUntil.map { $0 > Date() } ?? false
        if !mayBeSpent || !isSame { isFilled = false }
        if mayBeSpent, !isSpent, spentUntil != nil || (isSame && old == .spent) { isFilled = true }
        let new: Mood = switch status {
        case _ where isAway: .away
        case .working, .waiting: .work
        case .needsYou: .ask
        case .failed: isSpent ? .spent : isFilled ? .rest : .stuck
        case .ready, .resting: isSpent ? .spent : .rest
        case .starting, .ended, nil: .rest
        }
        if new == .work {
            does(doing, isMany: tools > 1, atOnce: !isSame || old != .work)
        } else {
            manySince = nil
            cancel(.does)
        }
        planFill(at: new == .spent ? spentUntil : nil)
        // (While he works or asks, a finish waits: the chat may say so a moment before it is ready.)
        let finished = new == .rest && finish.map { $0 > lastFinish ?? .distantPast } ?? false
        if !isSame || finished { lastFinish = finish }
        guard new != agentMood || !isSame || finished else { return }
        let celebrates = finished && isSame && finish.map { Date().timeIntervalSince($0) < Self.happyLength } == true
        let isBig = celebrates && self.began.map { Date().timeIntervalSince($0) > Self.bigJob } ?? false
        agentMood = new
        if celebrates || new != .rest || !isSame { setHappy(celebrates, for: isBig ? Self.joyLength : Self.happyLength) }
        if new == .rest { self.began = nil }
        stir()
        pose()
        new == .ask ? planKnock(0) : cancel(.knock)
        guard isSame else { return }
        if celebrates {
            act(.finishes(isBig: isBig))
        } else if isFilled, old == .spent {
            act(.isFilled)
        } else if old == .away {
            act(.isBack)
        } else if new == .stuck {
            act(.fails)
        }
    }

    private func setHappy(_ on: Bool, for length: TimeInterval) {
        isHappy = on
        cancel(.calm)
        guard on else { return }
        plan(.calm, in: length) { cue in
            cue.isHappy = false
            cue.stir()
            cue.pose()
        }
    }

    /// Whatever it is, he keeps at it for a moment: tools come and go many times a second.
    private func does(_ new: Doing, isMany many: Bool, atOnce: Bool) {
        manySince = many ? manySince ?? Date() : nil
        guard new != doing || many != isMany else { return cancel(.does) }
        func change(_ cue: CuePerchView) {
            (cue.doing, cue.isMany, cue.doingSince) = (new, many, Date())
            if !atOnce { cue.pose() }
        }
        cancel(.does)
        // (More of him come only when it isn't over at once. This is asked every second or oftener: the time counts from when it began.)
        let since = many && !isMany ? max(doingSince, manySince ?? doingSince) : doingSince, left = Self.doesFor - Date().timeIntervalSince(since)
        guard !atOnce, left > 0 else { return change(self) }
        plan(.does, in: left, change)
    }

    private func planKnock(_ count: Int) {
        guard count < Self.knocksAfter.count, isOnStage else { return cancel(.knock) }
        plan(.knock, in: Self.knocksAfter[count]) { cue in
            guard cue.agentMood == .ask else { return }
            // (Not while someone is about to answer.)
            if cue.pointer.map({ $0.y < cue.ledge?.point.y ?? 0 }) ?? true { cue.act(.knocks) }
            cue.planKnock(count + 1)
        }
    }

    private func planFill(at date: Date?) {
        guard date != fillsAt else { return }
        fillsAt = date
        guard let date, date != .distantFuture else { return cancel(.fill) }
        // (By the clock on the wall: the Mac may sleep until then.)
        plan(.fill, in: max(0, date.timeIntervalSinceNow) + 1, isByWall: true) { cue in
            guard cue.agentMood == .spent else { return }
            cue.isFilled = true
            cue.agentMood = .rest
            cue.stir()
            cue.pose()
            cue.act(.isFilled)
        }
    }

    // MARK: What a person does

    /// He does it where he can be seen.
    private func act(_ act: CuePlay.Act) {
        guard ledge != nil, !isGone else { return }
        figure.play.perform(act)
    }

    /// A message went off.
    func sent() {
        typedMost = 0
        stir()
        act(.sees)
    }

    /// Stop was pressed.
    func stopped() { act(.stops) }

    /// The person answered what he asked.
    func answered(yes: Bool) {
        // (There may be another question at once: then he waits for that one.)
        planKnock(0)
        act(yes ? .agrees : .refuses)
    }

    /// Files were dropped on the pane.
    func swallowed() {
        stir()
        act(.swallows)
    }

    // MARK: Where he stands

    /// `feel`: how the edge itself goes there (nil: it is there at once).
    func stand(on new: Ledge?, feel: CueFigure.Feel?, isResized: Bool) {
        let old = ledge, isOther = stoodFor != chat && !(old?.isNew == true && new?.isNew == true)
        stoodFor = chat
        ledge = new
        // (Pulled along the edge he stays there, in this chat.)
        if isOther || new == nil { figure.recall() } else if old?.isNew != new?.isNew { figure.play.goHome() }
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
        var glides: CueFigure.Feel? = .quiet
        if isMoved || old?.isWhole != new.isWhole {
            if swaps || isLifted { figure.rise(to: Self.under, feel: nil) }
            // (Whole, he still comes from behind his foot line and sinks behind it.)
            figure.cut(at: new.isWhole ? 16 : 3)
            // (The box came later than he waits for it: he steps onto it.)
            let steps = old?.isWhole == true && !new.isWhole && !boxCame && !isResized
            glides = isLifted ? nil : feel ?? (steps ? .hop : nil)
            figure.stand(at: new.point, scale: new.scale, sides: new.sides, feel: glides)
        } else {
            figure.stand(at: new.point, scale: new.scale, sides: new.sides, feel: nil)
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
        pose(matesFeel: glides)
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

    /// `matesFeel`: how those beside him go along.
    private func pose(matesFeel: CueFigure.Feel? = .quiet) {
        figure.fadeIfReduced()
        let mood = mood
        figure.play.mood = switch mood {
        // (In a new chat his eyes stay open: a tap doesn't startle him.)
        case .rest, .done: isAsleep && ledge?.isNew != true ? .sleeps : .rests
        case .work: .works
        case .ask: .asks
        case .stuck, .spent: .isStuck
        case .away: .isAway
        }
        defer { poseMates(matesFeel) }
        guard let ledge, !isGone else {
            figure.loop = nil
            cancel(.page)
            figure.rise(to: Self.under, feel: .quiet)
            return
        }
        figure.rise(to: ledge.isNew ? ledge.up : up)
        var face = face
        if isOffered, !face.eyes.isLine { face.eyes = .wide }
        figure.show(face)
        figure.loop = if mood == .work { switch doing { case .think: .think; case .read: .read; case .write: .write; case .other: nil } } else { nil }
        planPage()
        planBlink()
        watch()
        if ledge.isNew, !ledge.isWhole, mood == .rest, !Self.saidHello, figure.canMove {
            Self.saidHello = true
            act(.hello)
        }
    }

    private var face: CueFace {
        switch mood {
        case .rest where isAsleep && ledge?.isNew != true: .init(eyes: .shut, tilt: -11, bend: 0.14)
        case .rest: .init()
        case .work: switch doing {
            case .think: .init(tilt: -5, thinks: true)
            case .write: .init(tilt: -2, hasWords: true)
            case .read, .other: .init(tilt: -1)
            }
        case .ask: .init(tilt: 3, mark: .bang)
        case .done: .init(eyes: .happy, tilt: -4, isStamped: true)
        case .stuck: .init(eyes: .sad, tilt: -3, bend: 0.38, mark: .question)
        case .spent: .init(eyes: .tired, tilt: -9, bend: 0.12, isDry: true)
        case .away: .init(eyes: .shut, tilt: -9, isPale: true)
        }
    }

    /// How much of him shows over a box in a chat.
    private var up: CGFloat {
        switch mood {
        case .rest: isAsleep ? 33 : 36
        // (What he writes is low on his card.)
        case .work: doing == .write ? 54 : doing == .think ? 38 : 41
        case .ask: 52
        case .done: 50
        case .stuck: 44
        case .spent, .away: 33
        }
    }

    /// Two more, smaller, to the right of him.
    private func poseMates(_ feel: CueFigure.Feel? = .quiet) {
        // (They wait until he is back on the edge.)
        guard !figure.play.isOut else { return }
        let k = ledge?.scale ?? 0, x = (ledge?.point.x ?? 0) + figure.play.rest
        let hasRoom = ledge?.sides.map { x + (Self.mateX[1] + 45) * k < $0.upperBound } ?? false
        let shows = isMany && mood == .work && doing != .think && !isGone && ledge?.isNew == false && hasRoom
        guard shows || !mates.isEmpty else { return }
        if mates.isEmpty {
            mates = Self.mateX.map { _ in
                let mate = CueFigure(castsShadow: true)
                mate.view = self
                mate.cut(at: 3)
                mate.rise(to: Self.under, feel: nil)
                mate.layOut()
                return mate
            }
        }
        for (index, mate) in mates.enumerated() {
            if shows, let ledge {
                mate.stand(at: CGPoint(x: x + Self.mateX[index] * k, y: ledge.point.y), scale: Self.mateSize * k, feel: mate.up > 0 ? feel : nil)
            }
            mate.show(.init(tilt: index == 0 ? 3 : -4))
            mate.loop = shows ? (index == 0 ? .read : .followPen) : nil
            mate.rise(to: shows ? 41 * Self.mateSize : Self.under, feel: shows ? .hop : .quiet)
        }
    }

    /// Where he looks.
    private func watch() {
        guard let ledge, !isGone else { return }
        var lean: CGFloat = 0
        defer { figure.play.lean = lean }
        // (What he does then has its own look.)
        guard figure.loop == nil else { return }
        if isOffered { return figure.look(0.4, 0.8) }
        switch mood {
        case .work:
            if let pen = pen() { return figure.look(at: pen) }
        case .ask:
            // At the answer under the pointer, else at the question. He leans to one answer as much as to another: which it is, is
            // the person's to say.
            guard let pointer, pointer.y > ledge.point.y, figure.canMove else { return figure.look(0.35, 0.9) }
            lean = min(7, max(-7, (pointer.x - ledge.point.x - figure.play.offset.x) / 30))
            return figure.look(at: pointer)
        case .rest where !isAsleep || ledge.isNew:
            if let caret = caret() { return figure.look(at: caret) }
            if let pointer, isNear(pointer), figure.canMove { return figure.look(at: pointer) }
        case .rest, .done, .stuck, .spent, .away: break
        }
        figure.look(0, 0)
    }

    private func isNear(_ point: CGPoint) -> Bool {
        guard let ledge else { return false }
        return hypot(point.x - ledge.point.x - figure.play.offset.x, point.y - ledge.point.y) < (ledge.isNew ? 900 : 190)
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

    /// What he takes of the view, with the others while they are there.
    private var spot: NSRect? {
        guard let ledge else { return nil }
        let k = ledge.scale, half = CueArt.size.width / 2 * k + 6, x = ledge.point.x + figure.play.offset.x
        let right = mates.last.map { $0.up > 0 } == true ? Self.mateX[1] * k : 0
        return NSRect(x: x - half, y: ledge.point.y - up - 4, width: 2 * half + right, height: up + 4)
    }

    /// A menu opened at `rect` (in this view), or none is open any more.
    func covered(by rect: NSRect?) {
        let covers = rect.map { rect in figure.play.state == .sits && spot.map { $0.intersects(rect) } ?? false } ?? false
        guard covers != isCovered else { return }
        isCovered = covers
        pose()
    }

    /// Down while the pointer is on him and words are behind him, so that they can be read and selected. At the end of a chat
    /// there are none, and he stays.
    private func makeWay() {
        guard let spot, pointer != nil || isAside, figure.play.state == .sits else { return }
        if let pointer, ledge?.isNew == false, spot.contains(pointer), hasWords(spot) {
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
        hasFidgeted = false
        if isAsleep {
            isAsleep = false
            pose()
        }
        if later[.sleep] == nil { planSleep(in: Self.fidgetsAfter) }
    }

    /// Something was typed, or the box was emptied.
    func typed() {
        let length = typedLength(), key = NSApp.currentEvent.flatMap { $0.type == .keyDown ? $0.keyCode : nil }
        typedMost = max(typedMost, length)
        stir()
        watch()
        guard length == 0 else { return }
        // (Deleted, not sent.)
        if typedMost > 12, key == 51 || key == 117, mood == .rest { act(.wonders) }
        typedMost = 0
    }

    private func planSleep(in wait: TimeInterval) {
        guard agentMood == .rest, isOnStage else { return }
        plan(.sleep, in: wait) { cue in
            guard cue.agentMood == .rest, !cue.isAsleep else { return }
            let quiet = Date().timeIntervalSince(cue.lastStir)
            if quiet >= Self.sleepsAfter - 0.1 {
                cue.isAsleep = true
                cue.pose()
                if cue.ledge?.isNew == false { cue.act(.dozes) }
            } else if quiet >= Self.fidgetsAfter - 0.1 {
                if !cue.hasFidgeted, cue.figure.play.isStill { cue.act(.fidgets(.random(in: 0...2))) }
                cue.hasFidgeted = true
                cue.planSleep(in: Self.sleepsAfter - quiet)
            } else {
                cue.planSleep(in: Self.fidgetsAfter - quiet)
            }
        }
    }

    /// His card is full: he turns it over and goes on.
    private func planPage() {
        guard mood == .work, doing == .write, figure.mayLoop else { return cancel(.page) }
        guard later[.page] == nil else { return }
        plan(.page, in: Self.pageLength) { cue in
            cue.act(.turnsPage)
            cue.planPage()
        }
    }

    private var blinks = 0

    private func planBlink() {
        guard ledge != nil, mood == .work, figure.mayLoop else { return cancel(.blink) }
        guard later[.blink] == nil else { return }
        plan(.blink, in: Self.blinkEvery) { cue in
            // (A long command: only his eyes would be too still.)
            cue.blinks += 1
            if cue.doing == .other, cue.blinks % 3 == 0, cue.figure.play.isStill { cue.act(.fidgets(cue.blinks / 3)) } else { cue.figure.blink() }
            cue.planBlink()
        }
    }

    /// He may change by himself (not in a test, unless it asks for motion).
    private var isOnStage: Bool {
        window != nil && (AereMotion.durationOverride.map { $0 > 0 } ?? !AereLaunchOptions.current.isXCTestHost)
    }

    private func cancel(_ what: Later) { later.removeValue(forKey: what)?.cancel() }

    private func plan(_ what: Later, in wait: TimeInterval, isByWall: Bool = false, _ action: @escaping (CuePerchView) -> Void) {
        cancel(what)
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.later[what] = nil
                action(self)
            }
        }
        later[what] = item
        if isByWall {
            DispatchQueue.main.asyncAfter(wallDeadline: .now() + wait, execute: item)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: item)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { stir() } else { cancel(.sleep) }
    }

    override func updateMotion() {
        super.updateMotion()
        planBlink()
        planPage()
    }

    // MARK: Before the edge

    private func setFront(_ isUsed: Bool) {
        CueFigure.quietly {
            if isUsed, let superview {
                frontView.frame = frame
                superview.addSubview(frontView, positioned: .above, relativeTo: nil)
                frontView.layer?.addSublayer(figure.front)
            } else {
                frontView.removeFromSuperview()
                figure.canvas.addSublayer(figure.front)
            }
            figure.front.frame = bounds
        }
    }

    override func layout() {
        super.layout()
        guard frontView.superview != nil else { return }
        frontView.frame = frame
        CueFigure.quietly { figure.front.frame = bounds }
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
        if takes(point) { NSCursor.arrow.set() }
        figure.play.pointer(at: isGone ? nil : point, time: event.timestamp)
        watch()
    }

    override func mouseExited(with event: NSEvent) {
        pointer = nil
        figure.play.pointer(at: nil, time: event.timestamp)
        makeWay()
        watch()
    }

    // MARK: A finger on him

    private var hasClosedHand = false

    /// A press here is his: on him, and not on words of the chat behind him.
    func takes(_ point: CGPoint) -> Bool {
        guard !isHidden, ledge != nil, !isGone, figure.play.isOn(point) else { return false }
        return figure.play.isOut || spot.map { !hasWords($0) } ?? false
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // (The chat scrolls, and has its menu, also where he is.)
        let event = NSApp.currentEvent
        return switch event?.type {
        case .leftMouseDown where event?.modifierFlags.contains(.control) == true: nil
        case .scrollWheel, .rightMouseDown, .otherMouseDown, .magnify, .smartMagnify, .swipe, .rotate: nil
        default: takes(convert(point, from: superview)) ? self : nil
        }
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        pointer = point
        figure.play.down(at: point)
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        pointer = point
        figure.play.moved(to: point)
        guard figure.play.state == .held else { return }
        NSCursor.closedHand.set()
        hasClosedHand = true
    }

    override func mouseUp(with event: NSEvent) {
        if hasClosedHand { NSCursor.arrow.set() }
        hasClosedHand = false
        figure.play.up()
        poseMates()
    }
}

/// Over the pane, for what of Cue is before the edge. Only he himself takes clicks.
private final class CueFrontView: FlippedView {
    weak var cue: CuePerchView?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        setAccessibilityElement(false)
        setAccessibilityHidden(true)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { cue.flatMap { $0.figure.play.isOut ? $0.hitTest(point) : nil } }
}

extension NSView {
    /// Something lands or knocks on it: it gives way a little and comes back.
    func bump(by points: CGFloat) {
        guard let plan = ToastMotion.plan(for: self), !plan.reduced else { return }
        let bump = CueLayers.keys("transform.translation.y", (0...20).map { step in
            let t = CGFloat(step) / 20
            return points * sin(.pi * 1.5 * t) * (1 - t) * (1 - t) * 2
        }, 0.3)
        bump.isAdditive = true
        layer?.add(bump, forKey: "bump")
    }
}

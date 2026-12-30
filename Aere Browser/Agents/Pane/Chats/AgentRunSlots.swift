//
//  AgentRunSlots.swift
//  Aere Browser
//
//  (Project Spaces, step 1, 2026-12-13) What keeps many agents at once from taking the Mac down, across every window.
//
//  (2026-12-29) There is no limit on how many agents work at once: the person, or a project's coordinator, decides how
//  many to start. Before, a turn waited for one of 1–8 slots (`aere.agents.runLimit`, or by the Mac's memory). What is
//  left follows what the Mac can take at the moment:
//
//  - **Turns.** While macOS reports memory pressure, chats take turns one at a time: a turn still starts when none is
//    working, but no second one starts (waiting ones stay in line, "Waiting for memory to free up"); a running turn is
//    never stopped. Without pressure every turn starts at once. (2026-12-19) Before, pressure let no turn start at all, so
//    on a Mac that sat in "warning" (common on 8–16 GB Macs with a few apps open) even the only chat said "waiting for
//    memory" for good.
//  - **Starts.** A project's threads start their agents' programs a few at a time (`startsAtOnce`, each for `startPace` at
//    most), so forty of them don't all load, and copy the project, in the same second; how many run is not limited by it.
//    Under memory pressure a thread's program starts only when no turn works or waits. Chats the person talks to directly
//    (plain chats, coordinators) never wait to start.
//
//  Idle rule: the memory-pressure watcher exists only while some chat is open; the kernel-level recheck ticks only while
//  a message or a thread's start waits for memory.
//

import Dispatch
import Foundation

@MainActor
final class AgentRunSlots {
    static let shared = AgentRunSlots()

    /// One chat whose turn works, or waits for memory.
    final class Ticket {
        fileprivate let start: () -> Void
        fileprivate(set) var isRunning = false
        /// (Project Spaces, step 1 follow-up) The turn waits for the person's answer to a permission question: it doesn't
        /// count as working meanwhile (an agent waiting for the person costs nothing).
        fileprivate(set) var isWaitingForPerson = false
        init(start: @escaping () -> Void) { self.start = start }
    }

    static let didChangeNotification = Notification.Name("aere.agentRunSlots.didChange")

    private(set) var running: [Ticket] = []
    private(set) var waiting: [Ticket] = []
    /// macOS says memory is tight (warning or critical): at most one turn works at a time.
    private(set) var isUnderPressure = false
    private var pressureSource: DispatchSourceMemoryPressure?
    /// Chats open anywhere (they keep the pressure watcher alive).
    private var openChats = 0

    /// The number once picked in Settings; nothing reads it any more.
    private static let oldLimitKey = "aere.agents.runLimit"

    private init() { AereSettings.shared.defaults.removeObject(forKey: Self.oldLimitKey) }

    /// Another turn may start now: always, or while memory is tight only when none works (never none at all, so a lone
    /// message always starts).
    var hasRoom: Bool { !isUnderPressure || working == 0 }

    // MARK: Turns

    /// The ticket's `start` runs now, or, while memory is tight and another turn works, once that ends or memory eases. Hand
    /// the ticket back with `finish` (turn over, or no longer wanted). Keep it before enqueueing: `start` may run before this
    /// returns.
    func enqueue(_ ticket: Ticket) {
        guard !waiting.contains(where: { $0 === ticket }), !running.contains(where: { $0 === ticket }) else { return }
        recheckKernel()
        waiting.append(ticket)
        pump()
        changed()
    }

    /// The ticket's turn ended (or never started, or was taken back): the next in line may go.
    func finish(_ ticket: Ticket) {
        running.removeAll { $0 === ticket }
        waiting.removeAll { $0 === ticket }
        pump()
        changed()
    }

    /// (Project Spaces, step 1 follow-up) A running turn waits for the person (true) or goes on (false). While it waits,
    /// the next in line may go; when it goes on it keeps running even if another one works by then (a running turn is
    /// never stopped).
    func setWaitingForPerson(_ ticket: Ticket, _ waiting: Bool) {
        guard ticket.isRunning, running.contains(where: { $0 === ticket }), ticket.isWaitingForPerson != waiting else { return }
        ticket.isWaitingForPerson = waiting
        pump()
        changed()
    }

    /// Turns that work now (running, not waiting for the person).
    var working: Int { running.filter { !$0.isWaitingForPerson }.count }

    private func pump() {
        while hasRoom, !waiting.isEmpty {
            let next = waiting.removeFirst()
            next.isRunning = true
            running.append(next)
            next.start()
        }
        pumpStarts()
    }

    // MARK: Starts

    /// A thread's place among those whose agents' programs start now, or in line for one.
    final class StartPlace {
        fileprivate var goAhead: CheckedContinuation<Bool, Never>?
        fileprivate var pace: Task<Void, Never>?
    }

    /// This many programs start in the same moment.
    static let startsAtOnce = 4
    /// A start still going after this long doesn't hold the next one up (it may wait for the person, or copy a big project).
    static var startPace: Duration = .seconds(10)

    private(set) var starting: [StartPlace] = []
    private(set) var startLine: [StartPlace] = []

    /// Returns true once `place`'s program may start, false when it was given back first. Every place goes back with
    /// `startEnded`, however the start ends.
    func waitToStart(_ place: StartPlace) async -> Bool {
        guard place.goAhead == nil, !starting.contains(where: { $0 === place }) else { return false }
        recheckKernel()
        return await withCheckedContinuation { go in
            place.goAhead = go
            startLine.append(place)
            pumpStarts()
            changed()
        }
    }

    /// The person wrote to a thread that waits in line: it doesn't wait any longer.
    func startNow(_ place: StartPlace) {
        guard let go = place.goAhead else { return }
        place.goAhead = nil
        startLine.removeAll { $0 === place }
        go.resume(returning: true)
        changed()
    }

    /// The program runs, or never will: the next in line may start.
    func startEnded(_ place: StartPlace) {
        let waited = place.goAhead
        place.goAhead = nil
        place.pace?.cancel()
        place.pace = nil
        starting.removeAll { $0 === place }
        startLine.removeAll { $0 === place }
        waited?.resume(returning: false)
        // (What the last ones took shows now.)
        if !startLine.isEmpty { recheckKernel() }
        pumpStarts()
        changed()
    }

    /// `place` waits for memory, not for the ones just before it (the words the chat shows).
    func isHeldByMemory(_ place: StartPlace) -> Bool { isUnderPressure && place.goAhead != nil }

    private var mayStartOne: Bool {
        guard !isUnderPressure else { return working == 0 && waiting.isEmpty && starting.isEmpty }
        return starting.count < Self.startsAtOnce
    }

    private func pumpStarts() {
        while mayStartOne, !startLine.isEmpty {
            let next = startLine.removeFirst()
            starting.append(next)
            next.pace = Task { [weak self, weak next] in
                try? await Task.sleep(for: Self.startPace)
                guard !Task.isCancelled, let self, let next else { return }
                self.starting.removeAll { $0 === next }
                if !self.startLine.isEmpty { self.recheckKernel() }
                self.pumpStarts()
                self.changed()
            }
            let go = next.goAhead
            next.goAhead = nil
            go?.resume(returning: true)
        }
    }

    private func changed() {
        updateRecheckTimer()
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    // MARK: Memory pressure

    /// The tight reading came from macOS (not a test's `setPressure`): the kernel's level is read again to see it end.
    private var pressureFromKernel = false
    /// (Tests) `setPressure` holds until `resetForTests` or the next word from macOS.
    private var isSetByTest = false
    /// Reads the kernel's level again while a message or a start waits for memory (only then: nothing ticks otherwise).
    private var recheckTimer: Timer?
    static let recheckInterval: TimeInterval = 5

    /// (Tests) The kernel's level instead of `kern.memorystatus_vm_pressure_level`.
    var kernelLevelOverride: (() -> MemoryPressureLevel?)?
    private var kernelLevel: MemoryPressureLevel? {
        if let kernelLevelOverride { return kernelLevelOverride() }
        return SystemMemoryPressureSource.kernelLevel
    }

    /// A chat opened / closed somewhere: the pressure watcher runs only while there is one.
    func chatOpened() {
        openChats += 1
        guard pressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        source.setEventHandler { [weak self, weak source] in
            guard let event = source?.data else { return }
            // (A test that says what the level is hears nothing of this Mac's.)
            MainActor.assumeIsolated { if self?.kernelLevelOverride == nil { self?.kernelReported(event) } }
        }
        source.resume()
        pressureSource = source
        recheckKernel()
    }

    /// macOS's source said the pressure changed. Its flags can hold several changes at once (normal and warning both
    /// set), so the kernel's level now is the truth; the flags count only when it can't be read.
    ///
    /// (2026-12-19) The source is not a reliable on/off switch: macOS sends "normal" only to apps it warned since its
    /// last re-warning round (it forgets every app's warning each 25 s of lasting pressure, then warns them again one
    /// by one), so an app can miss "normal" and believe memory is tight long after it eased. A friend's beta 42 sat
    /// on "waiting for memory" with plenty free. So a tight reading is checked again against the kernel's level: on
    /// each new message and every few seconds while one waits.
    ///
    /// (2026-12-20) A tight reading taken only from the flags (the kernel's level can't be read) arms no recheck: the
    /// recheck reads that same level, so it could never end the wait. The next "normal" from macOS ends it instead.
    func kernelReported(_ event: DispatchSource.MemoryPressureEvent = []) {
        isSetByTest = false
        let known = kernelLevel
        let level = known ?? (event.contains(.critical) ? .critical : event.contains(.warning) ? .warning : .normal)
        let tight = Self.isTight(level)
        pressureFromKernel = known != nil && tight
        apply(tight: tight)
    }

    /// The kernel's level is read again (a missed "normal" ends here).
    /// (2026-12-29) And the other way round: macOS warns its apps one by one, so memory may be tight before Aere hears of it.
    func recheckKernel() {
        guard !isSetByTest, let level = kernelLevel else { return }
        let tight = Self.isTight(level)
        guard tight || pressureFromKernel else { return }
        pressureFromKernel = tight
        apply(tight: tight)
    }

    private static func isTight(_ level: MemoryPressureLevel) -> Bool { level == .warning || level == .critical }

    /// (Tests) The kernel-level recheck ticks now.
    var isRecheckingKernel: Bool { recheckTimer != nil }

    private func updateRecheckTimer() {
        let needed = pressureFromKernel && !(waiting.isEmpty && startLine.isEmpty)
        if needed, recheckTimer == nil {
            let timer = Timer(timeInterval: Self.recheckInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.recheckKernel() }
            }
            timer.tolerance = 1
            RunLoop.main.add(timer, forMode: .common)
            recheckTimer = timer
        } else if !needed, let timer = recheckTimer {
            timer.invalidate()
            recheckTimer = nil
        }
    }

    func chatClosed() {
        openChats = max(0, openChats - 1)
        guard openChats == 0 else { return }
        pressureSource?.cancel()
        pressureSource = nil
        pressureFromKernel = false
        apply(tight: false)
    }

    /// (Tests) Memory got tight / eased, as if macOS said so and the kernel agreed until told otherwise.
    func setPressure(_ tight: Bool) {
        isSetByTest = true
        pressureFromKernel = false
        apply(tight: tight)
    }

    private func apply(tight: Bool) {
        guard tight != isUnderPressure else { updateRecheckTimer(); return }
        isUnderPressure = tight
        pump()
        changed()
    }

    func resetForTests() {
        running = []
        waiting = []
        isUnderPressure = false
        let line = startLine
        startLine = []
        (line + starting).forEach(startEnded)
        Self.startPace = .seconds(10)
        pressureFromKernel = false
        isSetByTest = false
        kernelLevelOverride = nil
        recheckTimer?.invalidate()
        recheckTimer = nil
    }
}

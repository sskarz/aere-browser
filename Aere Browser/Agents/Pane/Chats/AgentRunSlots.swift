//
//  AgentRunSlots.swift
//  Aere Browser
//
//  (Project Spaces, step 1, 2026-12-13) How many agent chats may work at once, across every window: a turn takes a
//  slot while it runs; a message sent when every slot is taken waits in line ("Waiting for a free slot") and starts,
//  oldest first, when one frees up. An agent program waiting for the person is cheap; what costs memory is what agents
//  run (builds, dev servers, searches), so the limit is on working turns.
//
//  The limit: Automatic (by this Mac's memory: 2 below 16 GB, 3 on 16 GB, 4 on 24 GB, 6 on 32 GB or more), or the
//  number picked in Settings ▸ AI Agents (`aere.agents.runLimit`, 1–8). While macOS reports memory pressure, chats take
//  turns one at a time: a turn still starts when none is working, but no second one starts (waiting ones stay in line);
//  a running turn is never stopped. (2026-12-19) Before, pressure let no turn start at all, so on a Mac that sat in
//  "warning" (common on 8–16 GB Macs with a few apps open) even the only chat said "waiting for memory" for good.
//
//  Idle rule: the memory-pressure watcher exists only while some chat is open; the kernel-level recheck ticks only while
//  a message waits for memory.
//

import Dispatch
import Foundation

@MainActor
final class AgentRunSlots {
    static let shared = AgentRunSlots()

    /// One chat holding or waiting for a slot.
    final class Ticket {
        fileprivate let start: () -> Void
        fileprivate(set) var isRunning = false
        /// (Project Spaces, step 1 follow-up) The turn waits for the person's answer to a permission question: its slot
        /// counts as free meanwhile (an agent waiting for the person costs nothing).
        fileprivate(set) var isWaitingForPerson = false
        init(start: @escaping () -> Void) { self.start = start }
    }

    static let limitKey = "aere.agents.runLimit"
    static let didChangeNotification = Notification.Name("aere.agentRunSlots.didChange")

    private(set) var running: [Ticket] = []
    private(set) var waiting: [Ticket] = []
    /// macOS says memory is tight (warning or critical): at most one turn works at a time.
    private(set) var isUnderPressure = false
    private var pressureSource: DispatchSourceMemoryPressure?
    /// Chats open anywhere (they keep the pressure watcher alive).
    private var openChats = 0

    // MARK: The limit

    /// (Tests) Physical memory in bytes instead of this Mac's.
    var memoryOverride: UInt64?

    /// The automatic limit for this Mac.
    var automaticLimit: Int {
        let gigabytes = Double(memoryOverride ?? ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
        switch gigabytes {
        case ..<15: return 2
        case ..<23: return 3
        case ..<31: return 4
        default: return 6
        }
    }

    /// The person's pick (1–8), or nil for Automatic.
    var chosenLimit: Int? {
        get {
            let value = AereSettings.shared.defaults.integer(forKey: Self.limitKey)
            return (1...8).contains(value) ? value : nil
        }
        set {
            if let newValue, (1...8).contains(newValue) {
                AereSettings.shared.defaults.set(newValue, forKey: Self.limitKey)
            } else {
                AereSettings.shared.defaults.removeObject(forKey: Self.limitKey)
            }
            pump()
            changed()
        }
    }

    var limit: Int { chosenLimit ?? automaticLimit }

    /// How many turns may work right now: the limit, or one while memory is tight (never none, so a lone message
    /// always starts).
    var effectiveLimit: Int { isUnderPressure ? 1 : limit }

    /// A waiting message is held by memory pressure rather than by the limit (the words the chat shows).
    var isHeldByMemory: Bool { isUnderPressure && !waiting.isEmpty && working < limit }

    // MARK: Slots

    /// Asks for a slot: the ticket's `start` runs now when one is free (only one works while memory is tight), else when one frees
    /// up. Hand the ticket back with `finish` (turn over, or no longer wanted). Keep it before enqueueing: `start` may
    /// run before this returns.
    func enqueue(_ ticket: Ticket) {
        guard !waiting.contains(where: { $0 === ticket }), !running.contains(where: { $0 === ticket }) else { return }
        recheckKernel()
        waiting.append(ticket)
        pump()
        changed()
    }

    /// The ticket's turn ended (or never started, or was taken back): its slot goes to the next in line.
    func finish(_ ticket: Ticket) {
        running.removeAll { $0 === ticket }
        waiting.removeAll { $0 === ticket }
        pump()
        changed()
    }

    /// (Project Spaces, step 1 follow-up) A running turn waits for the person (true) or goes on (false). While it waits,
    /// its slot goes to the next in line; when it goes on it keeps running even if that puts one over the limit for a
    /// while (a running turn is never stopped), and nothing new starts until the count is under the limit again.
    func setWaitingForPerson(_ ticket: Ticket, _ waiting: Bool) {
        guard ticket.isRunning, running.contains(where: { $0 === ticket }), ticket.isWaitingForPerson != waiting else { return }
        ticket.isWaitingForPerson = waiting
        pump()
        changed()
    }

    /// Turns that hold a slot now (running, not waiting for the person).
    var working: Int { running.filter { !$0.isWaitingForPerson }.count }

    /// Where `ticket` stands in line (1 = next), nil when it runs or is gone.
    func position(of ticket: Ticket) -> Int? {
        waiting.firstIndex { $0 === ticket }.map { $0 + 1 }
    }

    private func pump() {
        while working < effectiveLimit, !waiting.isEmpty {
            let next = waiting.removeFirst()
            next.isRunning = true
            running.append(next)
            next.start()
        }
    }

    private func changed() {
        updateRecheckTimer()
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    // MARK: Memory pressure

    /// The tight reading came from macOS (not a test's `setPressure`): the kernel's level is read again to see it end.
    private var pressureFromKernel = false
    /// Reads the kernel's level again while a message waits for memory (only then: nothing ticks otherwise).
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
            MainActor.assumeIsolated { self?.kernelReported(event) }
        }
        source.resume()
        pressureSource = source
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
        let known = kernelLevel
        let level = known ?? (event.contains(.critical) ? .critical : event.contains(.warning) ? .warning : .normal)
        let tight = Self.isTight(level)
        pressureFromKernel = known != nil && tight
        apply(tight: tight)
    }

    /// A tight reading from macOS is read again from the kernel (a missed "normal" ends here).
    func recheckKernel() {
        guard pressureFromKernel, let level = kernelLevel, !Self.isTight(level) else { return }
        pressureFromKernel = false
        apply(tight: false)
    }

    private static func isTight(_ level: MemoryPressureLevel) -> Bool { level == .warning || level == .critical }

    /// (Tests) The kernel-level recheck ticks now.
    var isRecheckingKernel: Bool { recheckTimer != nil }

    private func updateRecheckTimer() {
        let needed = pressureFromKernel && isHeldByMemory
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
        isUnderPressure = false
        updateRecheckTimer()
    }

    /// (Tests) Memory got tight / eased, as if macOS said so and the kernel agreed until told otherwise.
    func setPressure(_ tight: Bool) {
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
        pressureFromKernel = false
        kernelLevelOverride = nil
        recheckTimer?.invalidate()
        recheckTimer = nil
        memoryOverride = nil
        AereSettings.shared.defaults.removeObject(forKey: Self.limitKey)
    }
}

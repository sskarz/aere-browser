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
//  number picked in Settings ▸ AI Agents (`aere.agents.runLimit`, 1–8). While macOS reports memory pressure no new turn
//  starts (waiting ones stay in line); a running turn is never stopped.
//
//  Idle rule: the memory-pressure watcher exists only while some chat is open.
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
        let queuedAt = Date()
        init(start: @escaping () -> Void) { self.start = start }
    }

    static let limitKey = "aere.agents.runLimit"
    static let didChangeNotification = Notification.Name("aere.agentRunSlots.didChange")

    private(set) var running: [Ticket] = []
    private(set) var waiting: [Ticket] = []
    /// macOS says memory is tight (warning or critical): nothing new starts.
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

    // MARK: Slots

    /// Asks for a slot: the ticket's `start` runs now when one is free (and memory isn't tight), else when one frees
    /// up. Hand the ticket back with `finish` (turn over, or no longer wanted). Keep it before enqueueing: `start` may
    /// run before this returns.
    func enqueue(_ ticket: Ticket) {
        guard !waiting.contains(where: { $0 === ticket }), !running.contains(where: { $0 === ticket }) else { return }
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
        while !isUnderPressure, working < limit, !waiting.isEmpty {
            let next = waiting.removeFirst()
            next.isRunning = true
            running.append(next)
            next.start()
        }
    }

    private func changed() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    /// Why a waiting message waits, in one line.
    var waitingReason: String {
        if isUnderPressure { return "Waiting for memory to free up. This Mac is low on memory." }
        return "Waiting for a free slot. \(limit) can work at once on this Mac. A chat waiting for your answer doesn't count."
    }

    // MARK: Memory pressure

    /// A chat opened / closed somewhere: the pressure watcher runs only while there is one.
    func chatOpened() {
        openChats += 1
        guard pressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        source.setEventHandler { [weak self, weak source] in
            guard let event = source?.data else { return }
            MainActor.assumeIsolated { self?.setPressure(!event.contains(.normal) && (event.contains(.warning) || event.contains(.critical))) }
        }
        source.resume()
        pressureSource = source
    }

    func chatClosed() {
        openChats = max(0, openChats - 1)
        guard openChats == 0 else { return }
        pressureSource?.cancel()
        pressureSource = nil
        isUnderPressure = false
    }

    /// (Tests too) Memory got tight / eased.
    func setPressure(_ tight: Bool) {
        guard tight != isUnderPressure else { return }
        isUnderPressure = tight
        pump()
        changed()
    }

    var watchesPressure: Bool { pressureSource != nil }

    func resetForTests() {
        running = []
        waiting = []
        isUnderPressure = false
        memoryOverride = nil
        AereSettings.shared.defaults.removeObject(forKey: Self.limitKey)
    }
}

/// (Project Spaces, step 1) How much memory a chat's agent uses: the agent program and everything it started in its
/// process group (the pane starts each agent in its own group), from `proc_pid_rusage`'s physical footprint.
nonisolated enum AgentProcessMemory {
    static func footprint(ofGroup pid: Int32) -> UInt64? {
        guard pid > 0 else { return nil }
        let pgid = getpgid(pid)
        guard pgid > 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: 512)
        let bytes = proc_listpids(UInt32(PROC_PGRP_ONLY), UInt32(pgid), &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        let count = max(0, Int(bytes) / MemoryLayout<pid_t>.size)
        var members = Array(pids.prefix(count)).filter { $0 > 0 }
        if !members.contains(pid) { members.append(pid) }
        var total: UInt64 = 0
        var any = false
        for member in members {
            var info = rusage_info_v4()
            let ok = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(member, RUSAGE_INFO_V4, $0) }
            }
            if ok == 0 {
                total += info.ri_phys_footprint
                any = true
            }
        }
        return any ? total : nil
    }

    /// "180 MB", "1.2 GB".
    static func text(_ bytes: UInt64) -> String {
        let megabytes = Double(bytes) / 1_048_576
        if megabytes < 1000 { return "\(Int(megabytes.rounded())) MB" }
        return String(format: "%.1f GB", megabytes / 1024)
    }
}

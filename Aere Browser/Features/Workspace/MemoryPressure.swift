//
//  MemoryPressure.swift
//  Aere Browser
//
//  (M17 pass 2) Unloading background tabs when macOS reports memory pressure. Only a pressure event starts it
//  (warning or critical from the kernel's memory-pressure source); it unloads the least recently used background
//  tabs a batch at a time through the hibernation path (interaction state kept, the tab reloads when shown again)
//  and stops when the pressure is back to normal. Which tabs may go is decided by the Workspace
//  (`memoryPressureCandidates` / `unloadForMemoryPressure`, the same rules as hibernation plus a few more).
//
//  The source is injectable: the app uses `SystemMemoryPressureSource` (DispatchSource), the XCTest host and
//  `--ui-testing` a `SimulatedMemoryPressureSource` that only tests drive — tests never cause real pressure, and
//  real pressure on the test Mac never unloads a test's tabs.
//

import Darwin
import Dispatch
import Foundation
import os

nonisolated enum MemoryPressureLevel: Int, Comparable, Sendable, CustomStringConvertible {
    case normal = 0
    case warning = 1
    case critical = 2

    static func < (lhs: MemoryPressureLevel, rhs: MemoryPressureLevel) -> Bool { lhs.rawValue < rhs.rawValue }

    var description: String {
        switch self {
        case .normal: "normal"
        case .warning: "warning"
        case .critical: "critical"
        }
    }
}

/// Where memory-pressure changes come from.
protocol MemoryPressureSource: AnyObject {
    /// The pressure right now (asked again before each follow-up batch).
    var currentLevel: MemoryPressureLevel { get }
    /// Starts delivering level changes on the main actor.
    func start(_ handler: @escaping @MainActor (MemoryPressureLevel) -> Void)
}

/// macOS's memory-pressure notifications: a `DispatchSource` memory-pressure source on the main queue, and the
/// kernel's current level (`kern.memorystatus_vm_pressure_level`: 1 normal, 2 warning, 4 critical).
final class SystemMemoryPressureSource: MemoryPressureSource {
    private var source: DispatchSourceMemoryPressure?

    var currentLevel: MemoryPressureLevel { Self.kernelLevel ?? .normal }

    /// The kernel's level now, nil when it can't be read.
    static var kernelLevel: MemoryPressureLevel? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &value, &size, nil, 0) == 0 else { return nil }
        switch value {
        case 4: return .critical
        case 2: return .warning
        default: return .normal
        }
    }

    func start(_ handler: @escaping @MainActor (MemoryPressureLevel) -> Void) {
        guard source == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let event = self?.source?.data else { return }
                let level: MemoryPressureLevel = event.contains(.critical) ? .critical
                    : event.contains(.warning) ? .warning : .normal
                handler(level)
            }
        }
        source.activate()
        self.source = source
    }
}

/// Tests' source: nothing happens until a test calls `simulate(_:)`.
final class SimulatedMemoryPressureSource: MemoryPressureSource {
    private(set) var currentLevel: MemoryPressureLevel = .normal
    private var handler: (@MainActor (MemoryPressureLevel) -> Void)?

    func start(_ handler: @escaping @MainActor (MemoryPressureLevel) -> Void) { self.handler = handler }

    /// Reports `level` as if macOS had (the follow-up batches read it as the current level too).
    func simulate(_ level: MemoryPressureLevel) {
        currentLevel = level
        handler?(level)
    }
}

/// Unloads background tabs while macOS reports memory pressure (on by default).
///
/// - A warning or critical event unloads one batch at once: the least recently used eligible tabs across every
///   open workspace (the profile windows and incognito windows), 25 % of them on warning and 50 % on critical,
///   at least one. While the pressure lasts, another batch follows every 30 s (warning) or 10 s (critical); a
///   return to normal stops it.
/// - Which tabs are eligible, and how they are unloaded, is the Workspace's (`memoryPressureCandidates`).
final class MemoryPressureUnloader {
    struct Unload: Equatable {
        let itemID: UUID
        let level: MemoryPressureLevel
    }

    static let warningFraction = 0.25
    static let criticalFraction = 0.5

    let source: MemoryPressureSource
    /// The workspaces whose tabs may be unloaded (set by the app controller).
    var workspaces: () -> [Workspace] = { [] }
    /// Called at every report of pressure, before any tab is unloaded.
    var pressureBegan: () -> Void = {}
    /// Seconds between follow-up batches while the pressure lasts.
    var repeatInterval: (warning: TimeInterval, critical: TimeInterval) = (30, 10)

    private(set) var level: MemoryPressureLevel = .normal
    /// Tabs unloaded so far (the last 200; tests and diagnostics).
    private(set) var unloads: [Unload] = []
    /// Batches started so far.
    private(set) var batchCount = 0
    private var timer: Timer?
    private static let log = Logger(subsystem: "com.sanskarthapa.Aere-Browser", category: "memory")

    init(source: MemoryPressureSource) {
        self.source = source
    }

    func start() {
        source.start { [weak self] level in self?.pressureChanged(level) }
    }

    /// Forgets the level, the timer and the record (a new test session).
    func reset() {
        timer?.invalidate()
        timer = nil
        level = .normal
        unloads.removeAll()
        batchCount = 0
        (source as? SimulatedMemoryPressureSource)?.simulate(.normal)
    }

    /// How many of `eligible` tabs one batch unloads at `level`.
    nonisolated static func batchSize(eligible: Int, level: MemoryPressureLevel) -> Int {
        guard eligible > 0 else { return 0 }
        switch level {
        case .normal: return 0
        case .warning: return min(eligible, max(1, Int((Double(eligible) * warningFraction).rounded(.up))))
        case .critical: return min(eligible, max(1, Int((Double(eligible) * criticalFraction).rounded(.up))))
        }
    }

    func pressureChanged(_ newLevel: MemoryPressureLevel) {
        level = newLevel
        timer?.invalidate()
        timer = nil
        guard newLevel != .normal else { return }
        Self.log.info("memory pressure \(newLevel.description, privacy: .public)")
        pressureBegan()
        unloadBatch()
        let interval = newLevel == .critical ? repeatInterval.critical : repeatInterval.warning
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.followUp() }
        }
        timer.tolerance = interval * 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func followUp() {
        let now = source.currentLevel
        if now != level {
            pressureChanged(now)
        } else if now != .normal {
            unloadBatch()
        }
    }

    /// Unloads one batch: the least recently used eligible tabs first.
    func unloadBatch() {
        guard level != .normal else { return }
        var seen: [ObjectIdentifier] = []
        let candidates = workspaces().flatMap { workspace -> [(Workspace, SidebarItem)] in
            guard !seen.contains(ObjectIdentifier(workspace)) else { return [] }
            seen.append(ObjectIdentifier(workspace))
            return workspace.memoryPressureCandidates().map { (workspace, $0) }
        }.sorted { $0.1.lastActiveAt < $1.1.lastActiveAt }
        let count = Self.batchSize(eligible: candidates.count, level: level)
        batchCount += 1
        guard count > 0 else { return }
        let level = self.level
        for (workspace, item) in candidates.prefix(count) {
            let id = item.id
            workspace.unloadForMemoryPressure(item) { [weak self] unloaded in
                guard unloaded, let self else { return }
                self.unloads.append(Unload(itemID: id, level: level))
                if self.unloads.count > 200 { self.unloads.removeFirst(self.unloads.count - 200) }
            }
        }
    }
}

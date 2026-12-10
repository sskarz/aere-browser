//
//  AIPolicy.swift
//  Aere Browser
//
//  (M16a) When AI work may run.
//    • User-started work always runs (even on battery), unless AI or that feature is off, or the window is
//      incognito.
//    • Automatic work (owner decision, 2026-12-04) runs only on AC power or with the battery at 50 % or more, never
//      in Low Power Mode, never when the thermal state is serious or critical.
//  The power inputs come from `AIPowerSource`: the system (IOKit power-source notifications, Low Power Mode and
//  thermal-state notifications; nothing polls) or, under the XCTest host / `--ui-testing`, a simulated one set by
//  `--ai-battery-percent=N`, `--ai-on-battery`, `--ai-low-power`, `--ai-thermal=nominal|fair|serious|critical`
//  or by a test directly.
//

import Foundation
import IOKit.ps

/// Why automatic work is held back.
nonisolated enum AIPowerRestriction: Sendable, Equatable, Hashable {
    case lowBattery(percent: Int)
    case lowPowerMode
    case hot(ProcessInfo.ThermalState)

    var code: String {
        switch self {
        case .lowBattery: "lowBattery"
        case .lowPowerMode: "lowPowerMode"
        case .hot: "hot"
        }
    }
}

nonisolated struct AIPowerSnapshot: Sendable, Equatable {
    /// Plugged in (or a Mac without a battery).
    var onACPower = true
    /// 0...100; nil on a Mac without a battery.
    var batteryPercent: Int?
    var lowPowerMode = false
    var thermalState = ProcessInfo.ThermalState.nominal

    /// The automatic-work threshold.
    static let minimumBatteryPercent = 50
}

nonisolated enum AIPolicy {
    /// Why automatic work must wait; nil when it may run. User-started work has no power limits.
    static func powerRestriction(for kind: AIWorkKind, _ power: AIPowerSnapshot) -> AIPowerRestriction? {
        guard kind == .automatic else { return nil }
        if power.thermalState == .serious || power.thermalState == .critical { return .hot(power.thermalState) }
        if power.lowPowerMode { return .lowPowerMode }
        if !power.onACPower, let percent = power.batteryPercent, percent < AIPowerSnapshot.minimumBatteryPercent {
            return .lowBattery(percent: percent)
        }
        return nil
    }

    /// The workspace check every feature calls before starting: incognito never uses AI.
    static func allows(inIncognito: Bool) -> AIFailure? {
        inIncognito ? .unavailable(.incognito) : nil
    }
}

// MARK: - Sources

/// Where the power inputs come from. The service re-reads `snapshot` when `onChange` fires.
@MainActor
protocol AIPowerSource: AnyObject {
    var snapshot: AIPowerSnapshot { get }
    var onChange: (() -> Void)? { get set }
    func start()
    func stop()
}

/// A test's power state (also set from the launch flags).
@MainActor
final class SimulatedAIPowerSource: AIPowerSource {
    var snapshot: AIPowerSnapshot { didSet { if snapshot != oldValue { onChange?() } } }
    var onChange: (() -> Void)?

    init(_ snapshot: AIPowerSnapshot = AIPowerSnapshot()) { self.snapshot = snapshot }

    func start() {}
    func stop() {}

    /// Reads the `--ai-*` power flags.
    static func snapshot(arguments: [String]) -> AIPowerSnapshot {
        var value = AIPowerSnapshot()
        for argument in arguments {
            if argument == "--ai-on-battery" {
                value.onACPower = false
                if value.batteryPercent == nil { value.batteryPercent = 80 }
            } else if argument == "--ai-low-power" {
                value.lowPowerMode = true
            } else if argument.hasPrefix("--ai-battery-percent="),
                      let percent = Int(argument.dropFirst("--ai-battery-percent=".count)), (0...100).contains(percent) {
                value.batteryPercent = percent
            } else if argument.hasPrefix("--ai-thermal=") {
                switch argument.dropFirst("--ai-thermal=".count) {
                case "nominal": value.thermalState = .nominal
                case "fair": value.thermalState = .fair
                case "serious": value.thermalState = .serious
                case "critical": value.thermalState = .critical
                default: break
                }
            }
        }
        return value
    }
}

/// The real Mac: IOKit power-source change notifications (a run-loop source, no timer), Low Power Mode and thermal
/// state notifications. Not exercised by the suite.
@MainActor
final class SystemAIPowerSource: AIPowerSource {
    var onChange: (() -> Void)?
    private var runLoopSource: CFRunLoopSource?
    private var observers: [NSObjectProtocol] = []

    var snapshot: AIPowerSnapshot {
        var value = AIPowerSnapshot()
        value.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        value.thermalState = ProcessInfo.processInfo.thermalState
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return value }
        if let type = IOPSGetProvidingPowerSourceType(info)?.takeRetainedValue() as String? {
            value.onACPower = type != kIOPSBatteryPowerValue
        }
        for source in list {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = description[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = description[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { continue }
            value.batteryPercent = min(100, max(0, current * 100 / maximum))
            break
        }
        return value
    }

    func start() {
        guard runLoopSource == nil else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let owner = Unmanaged<SystemAIPowerSource>.fromOpaque(context).takeUnretainedValue()
            // Delivered on the main run loop.
            MainActor.assumeIsolated { owner.onChange?() }
        }, context)?.takeRetainedValue() {
            runLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        }
        let center = NotificationCenter.default
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onChange?() }
            })
        }
    }

    func stop() {
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .defaultMode)
            self.runLoopSource = nil
        }
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
    }
}

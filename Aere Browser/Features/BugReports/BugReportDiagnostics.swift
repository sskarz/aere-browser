//
//  BugReportDiagnostics.swift
//  Aere Browser
//
//  (Report Bug) The facts a report carries besides the failure itself: Aere's version, the Mac (model, chip, memory, displays,
//  Low Power Mode, heat) and what was open, as counts and switches only. No names, titles, addresses or ids.
//  `BugReportBuilder` puts them together with a crash, a caught exception or nothing (a person's own report).
//

import AppKit
import CryptoKit
import Foundation

@MainActor
enum BugReportDiagnostics {
    /// When this launch started (the state's "minutes open").
    static let launchedAt = Date()

    static var app: BugReport.App {
        let info = Bundle.main.infoDictionary ?? [:]
        return BugReport.App(version: (info["CFBundleShortVersionString"] as? String) ?? "?",
                             build: (info["CFBundleVersion"] as? String) ?? "0",
                             flavor: AereBuildIdentity.current.isDev ? "dev" : "release")
    }

    static var system: BugReport.System {
        let process = ProcessInfo.processInfo
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        return BugReport.System(
            macOS: macOSVersion(process.operatingSystemVersionString),
            model: sysctlString("hw.model") ?? "Mac",
            arch: arch,
            memoryGB: Int((Double(process.physicalMemory) / 1_073_741_824).rounded()),
            cpuCores: process.activeProcessorCount,
            displays: NSScreen.screens.count,
            lowPower: process.isLowPowerModeEnabled,
            thermal: thermalWord(process.thermalState))
    }

    /// What was open, as counts and switches.
    static func state(app: AereAppController? = nil) -> [String: BugReport.Value] {
        let controller = app ?? .shared
        var state: [String: BugReport.Value] = [:]
        let windows = controller.browserControllers
        state["windows"] = .number(windows.filter { !$0.isIncognito }.count)
        if let workspace = controller.workspace {
            state["spaces"] = .number(workspace.spaces.count)
            state["profiles"] = .number(workspace.profiles.count)
            let items = Array(workspace.items.values)
            let tabs = items.filter { $0.kind == .tab }
            state["tabs"] = .number(tabs.count)
            state["tabsAwake"] = .number(tabs.filter { $0.tab?.isLoaded == true }.count)
            state["folders"] = .number(items.filter { $0.kind == .folder }.count)
            state["notes"] = .number(items.filter { $0.kind == .note }.count)
            state["sketchbooks"] = .number(items.filter { $0.kind == .easel }.count)
        }
        state["minutesOpen"] = .number(Int(Date().timeIntervalSince(launchedAt) / 60))
        if let footprint = memoryFootprintMB() { state["memoryMB"] = .number(footprint) }
        state["reduceMotion"] = .flag(AereSettings.shared.alwaysReduceMotion)
        state["tabSleep"] = .word(AereSettings.shared.tabSleepPace.rawValue)
        return state
    }

    /// "Version 27.2 (Build 27C55)" → "27.2 (27C55)".
    nonisolated static func macOSVersion(_ text: String) -> String {
        text.replacingOccurrences(of: "Version ", with: "").replacingOccurrences(of: "Build ", with: "")
    }

    nonisolated static func thermalWord(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }

    nonisolated private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return nil }
        return String(cString: bytes)
    }

    /// Aere's own memory as Activity Monitor's "Memory" column counts it (web pages run in their own processes).
    nonisolated static func memoryFootprintMB() -> Int? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : nil
    }
}

/// Puts a report together. Pure apart from the facts it is handed, so unit tests build reports from recorded crashes.
nonisolated enum BugReportBuilder {
    /// Aere quit unexpectedly: its crash report.
    static func crash(_ crash: CrashSummary, app: BugReport.App, system: BugReport.System, state: [String: BugReport.Value],
                      scrubber: BugReportScrubber) -> BugReport {
        // The version that crashed, not the one running now (an update may have come in between).
        var app = app
        if let version = crash.appVersion { app.version = version }
        if let build = crash.appBuild { app.build = build }
        let problem = BugReport.Problem(
            type: crash.exceptionType, signal: crash.signal, reason: nil,
            messages: crash.messages.map { scrubber.scrub($0, limit: 600) }, thread: crash.thread.map { scrubber.scrub($0, limit: 80) },
            frames: crash.frames.map { scrubber.scrub($0, limit: 300) },
            exceptionFrames: crash.exceptionFrames.map { scrubber.scrub($0, limit: 300) })
        return BugReport(kind: .crash, fingerprint: fingerprint(type: crash.exceptionType, frames: crash.ownFrames.isEmpty ? crash.frames : crash.ownFrames),
                         summary: summary(type: crash.exceptionType, frames: crash.ownFrames, messages: crash.messages, scrubber: scrubber),
                         description: nil, app: app, system: system, state: state, problem: problem)
    }

    /// An exception AppKit caught while Aere kept running.
    static func exception(name: String, reason: String?, stack: [String], onMainThread: Bool = true, processName: String,
                          app: BugReport.App, system: BugReport.System, state: [String: BugReport.Value],
                          scrubber: BugReportScrubber) -> BugReport {
        let frames = stack.prefix(48).map { scrubber.scrub(normalizedSymbolLine($0), limit: 300) }
        let own = frames.filter { CrashReportReader.isOwn($0, processName: processName) }
        let problem = BugReport.Problem(type: scrubber.scrub(name, limit: 64), signal: nil,
                                        reason: reason.map { scrubber.scrub($0, limit: 1000) }, messages: [], thread: onMainThread ? "main" : nil,
                                        frames: frames, exceptionFrames: [])
        return BugReport(kind: .problem, fingerprint: fingerprint(type: name, frames: own.isEmpty ? frames : own),
                         summary: summary(type: scrubber.scrub(name, limit: 64), frames: Array(own.prefix(1)), messages: [], scrubber: scrubber),
                         description: nil, app: app, system: system, state: state, problem: problem)
    }

    /// The person's own report (Help ▸ Report a Bug…).
    static func manual(app: BugReport.App, system: BugReport.System, state: [String: BugReport.Value]) -> BugReport {
        BugReport(kind: .manual, fingerprint: nil, summary: BugReport.manualSummary, description: nil, app: app, system: system,
                  state: state, problem: nil)
    }

    /// "EXC_BREAKPOINT in BrowserWindowController.performSwitch(to:)", "Fatal error: Index out of range", or the type alone.
    static func summary(type: String, frames: [String], messages: [String], scrubber: BugReportScrubber) -> String {
        if let symbol = frames.lazy.compactMap(symbol(of:)).first { return "\(type) in \(symbol)" }
        if let fatal = messages.first(where: { $0.contains("Fatal error") || $0.contains("Terminating app") }) {
            // "Aere_Browser/Foo.swift:12: Fatal error: …" → the part from "Fatal error".
            let text = fatal.range(of: "Fatal error").map { String(fatal[$0.lowerBound...]) } ?? fatal
            return scrubber.scrub("\(type): \(text)", limit: 150)
        }
        return type
    }

    /// The symbol of a rendered frame ("3  Aere Browser  Foo.bar() + 12" → "Foo.bar()"); nil when it has only an offset.
    static func symbol(of frame: String) -> String? {
        let parts = frame.components(separatedBy: "  ")
        guard parts.count >= 3 else { return nil }
        let place = parts[2...].joined(separator: "  ")
        guard !place.hasPrefix("+0x"), !place.hasPrefix("0x") else { return nil }
        return place.components(separatedBy: " + ").first
    }

    /// The same failure in the same place, whatever the run: the type and the first five frames without their indexes and
    /// symbol offsets. 16 hex digits.
    static func fingerprint(type: String, frames: [String]) -> String {
        let places = frames.prefix(5).map { frame -> String in
            let parts = frame.components(separatedBy: "  ").dropFirst()  // the index
            let place = parts.joined(separator: "  ")
            return symbol(of: "0  " + place).map { (parts.first ?? "") + " " + $0 } ?? place
        }
        let digest = SHA256.hash(data: Data(([type] + places).joined(separator: "\n").utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// `Thread.callStackSymbols` lines ("3   Aere Browser   0x0000000104a8c120 $s12Aere…F + 120") in the same
    /// "index  image  symbol + offset" form as a crash report's frames.
    static func normalizedSymbolLine(_ line: String) -> String {
        let fields = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard fields.count >= 3, Int(fields[0]) != nil, let addressIndex = fields.firstIndex(where: { $0.hasPrefix("0x") }) else { return line }
        let image = fields[1..<addressIndex].joined(separator: " ")
        let rest = fields[(addressIndex + 1)...].joined(separator: " ")
        // Swift names stay mangled ("$s12Aere_Browser…"): `swift demangle` reads them, and asking the runtime would be a
        // private call.
        var symbol = rest.isEmpty ? fields[addressIndex] : rest
        // A stripped binary names only itself: "Aere Browser + 1234" → "+0x4d2", as a crash report's frame.
        if rest.hasPrefix(image + " + "), let offset = Int(rest.dropFirst(image.count + 3)) {
            symbol = "+0x" + String(offset, radix: 16)
        }
        return "\(fields[0])  \(image)  \(symbol)"
    }
}

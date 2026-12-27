@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import QuartzCore
import XCTest

/// PROBE, never merged: how long the app stands still when the window goes from Tabs to Agents and back (⌘J), by how long the
/// chat is, and with an agent at work in it. Prints `SWITCH` lines (one per case and direction) and `SWITCH-PART` lines (what
/// the time went to). Opt-in: TEST_RUNNER_AERE_SWITCH_PROBE=1.
nonisolated enum SwitchProbeChat {
    static func answer(_ n: Int) -> String {
        """
        ## Part \(n): the **sidebar** code

        The change in `Workspace.swift` keeps the rows in order. It reads the store once per window and then *only* when a \
        list changes, see [the design note](https://example.com/docs/\(n)) for why. The old way walked every row on each change, \
        which was fine for ten tabs and slow for two hundred.

        - First point about **item \(n)**, with `code`
        - Second point, a longer one that goes on for a while so the line wraps in the pane and continues here
        - A third one, short

        ```swift
        func part\(n)() -> Int {
            let rows = items.filter { $0.isVisible }
            return rows.count + \(n)
        }
        ```

        The tests pass, and the list is the same as before for every case I tried. Next I would look at the folders, because \
        they still ask for their children one at a time.

        """
    }

    static func step(_ n: Int) -> AgentChatToolCall {
        AgentChatToolCall(id: "probe-\(n)", title: "Read Sources/Part\(n).swift", kind: "read", status: .completed,
                          detail: "{\"path\":\"Sources/Part\(n).swift\"}",
                          output: String(repeating: "let value\(n) = \(n) // a line of the file\n", count: 20))
    }

    static func pieces(_ text: String, of size: Int) -> [String] {
        let all = Array(text)
        return stride(from: 0, to: all.count, by: size).map { String(all[$0..<min($0 + size, all.count)]) }
    }
}

/// Asks the main thread for an answer all the time, from another one: the gaps are when the app couldn't draw or react.
private nonisolated final class SwitchStallWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var gaps: [Double] = []
    private var runs = true

    init() {
        Thread { [self] in
            while lock.withLock({ runs }) {
                let asked = DispatchTime.now().uptimeNanoseconds
                let answered = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { answered.signal() }
                answered.wait()
                let gap = Double(DispatchTime.now().uptimeNanoseconds - asked) / 1e6
                lock.withLock { gaps.append(gap) }
                usleep(1_000)
            }
        }.start()
    }

    func stop() -> (longest: Double, blocked: Double) {
        lock.withLock {
            runs = false
            return (gaps.max() ?? 0, gaps.filter { $0 > 16.7 }.reduce(0, +))
        }
    }
}

extension AgentPaneE2ETests {
    private func probeOn() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERE_SWITCH_PROBE"] == "1", "opt-in: TEST_RUNNER_AERE_SWITCH_PROBE=1")
    }

    private func probeChat(_ rounds: Int, rig: PaneRig, controller: BrowserWindowController, window: NSWindow) async throws -> AgentPaneChat {
        let id = "probe-\(rounds)"
        let claude = AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: [])
        rig.launcher.historyByKind[.claude] = [AgentChatSessionSummary(id: id, title: "", cwd: nil, updatedAt: nil)]
        rig.launcher.replay[id] = (0..<rounds).map { ("Please look at part \($0) and tell me what you would change there.", SwitchProbeChat.answer($0)) }
        let chat = try XCTUnwrap(controller.agentPaneController.startChat(claude, resume: AgentPaneResume(id: id, cwd: nil, title: "Probe \(rounds)")))
        let ready = await waitUntil(timeout: 30) { chat.phase == .ready && chat.entries.count >= rounds * 2 }
        XCTAssertTrue(ready, "the chat is there: \(chat.phase), \(chat.entries.count) entries")
        return chat
    }

    private struct SwitchCost {
        var call: [Double] = [], longest: [Double] = [], blocked: [Double] = []
        var parts: [String: (count: Int, ms: Double)] = [:]
    }

    private func probeFlip(_ controller: BrowserWindowController, into cost: inout SwitchCost) async throws {
        _ = SwitchProbe.take()
        let watch = SwitchStallWatch()
        try await Task.sleep(for: .milliseconds(30))
        let start = DispatchTime.now().uptimeNanoseconds
        controller.flipProjectSide()
        cost.call.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
        try await Task.sleep(for: .milliseconds(900))
        let stall = watch.stop()
        cost.longest.append(stall.longest)
        cost.blocked.append(stall.blocked)
        for part in SwitchProbe.take() {
            let so = cost.parts[part.name] ?? (0, 0)
            cost.parts[part.name] = (so.count + part.count, so.ms + part.ms)
        }
    }

    private func probeCase(_ name: String, _ controller: BrowserWindowController, flips: Int = 8) async throws {
        controller.setProjectSide(.tabs)
        try await Task.sleep(for: .milliseconds(900))
        var toAgents = SwitchCost(), toTabs = SwitchCost(), warmUp = SwitchCost()
        try await probeFlip(controller, into: &warmUp)
        try await probeFlip(controller, into: &warmUp)
        for _ in 0..<flips {
            try await probeFlip(controller, into: &toAgents)
            XCTAssertEqual(controller.projectSide, .agents)
            try await probeFlip(controller, into: &toTabs)
        }
        func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
        for (way, cost) in [("tabs>agents", toAgents), ("agents>tabs", toTabs)] {
            print(String(format: "SWITCH | %@ | %@ | entries %d | call %.1f | longest %.1f (%.1f-%.1f) | blocked %.1f ms", name, way,
                         controller.agentPaneController.chat?.entries.count ?? controller.agentPaneController.chats.map(\.entries.count).max() ?? 0,
                         median(cost.call), median(cost.longest), cost.longest.min() ?? 0, cost.longest.max() ?? 0, median(cost.blocked)))
            for (part, sum) in cost.parts.sorted(by: { $0.value.ms > $1.value.ms }) {
                print(String(format: "SWITCH-PART | %@ | %@ | %@ | %.1f times | %.2f ms", name, way, part, Double(sum.count) / Double(flips), sum.ms / Double(flips)))
            }
        }
    }

    private func probeWindow() throws -> (PaneRig, BrowserWindowController, NSWindow) {
        try probeOn()
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: 1_440, height: 900)), display: true)
        AereMotion.durationOverride = 0.3  // the fades and slides a person gets (off under tests)
        SwitchProbe.isOn = true
        addTeardownBlock {
            MainActor.assumeIsolated {
                AereMotion.finishAll()
                AereMotion.durationOverride = nil
                SwitchProbe.isOn = false
                SwitchProbe.trials = []
                controller.setProjectSide(.tabs)
            }
        }
        return (rig, controller, window)
    }

    /// A plain chat of 3, 20, 60 and 130 questions, nobody at work; then the trials on the longest.
    func testSwitchProbeByLength() async throws {
        let (rig, controller, window) = try probeWindow()
        controller.setProjectSide(.agents)
        for rounds in [3, 20, 60, 130] {
            controller.setProjectSide(.agents)
            _ = try await probeChat(rounds, rig: rig, controller: controller, window: window)
            try await probeCase("idle \(rounds) questions", controller)
        }
        for trial in [["norestyle"], ["widthfirst"], ["norestyle", "widthfirst"], ["norestyle", "widthfirst", "onlyend"]] {
            SwitchProbe.trials = Set(trial)
            try await probeCase("idle 130 questions, trial " + trial.joined(separator: "+"), controller)
        }
        SwitchProbe.trials = []
    }

    /// The same view taken out of the window and put back, nothing made again: what keeping it would cost.
    func testSwitchProbeKeptView() async throws {
        let (rig, controller, window) = try probeWindow()
        controller.setProjectSide(.agents)
        _ = try await probeChat(130, rig: rig, controller: controller, window: window)
        try await Task.sleep(for: .milliseconds(900))
        let pane = try paneView(controller), home = try XCTUnwrap(pane.superview)
        func times(_ body: () -> Void) -> String {
            var all: [Double] = []
            for _ in 0..<10 {
                let start = DispatchTime.now().uptimeNanoseconds
                body()
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                CATransaction.flush()
                all.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            }
            return String(format: "%.1f (%.1f-%.1f)", all.sorted()[5], all.min() ?? 0, all.max() ?? 0)
        }
        let frame = pane.frame
        print("SWITCH-KEPT | taken out and put back | " + times { pane.removeFromSuperview(); home.addSubview(pane); pane.frame = frame })
        print("SWITCH-KEPT | hidden and shown | " + times { pane.isHidden = true; pane.isHidden = false })
    }

    /// The agent writes and runs steps the whole time.
    func testSwitchProbeWhileBusy() async throws {
        let (rig, controller, window) = try probeWindow()
        for rounds in [3, 130] {
            controller.setProjectSide(.agents)
            let chat = try await probeChat(rounds, rig: rig, controller: controller, window: window)
            try await paneSend("[probe-busy]", controller: controller, window: window)
            try await Task.sleep(for: .seconds(2))
            try await probeCase("busy \(rounds) questions", controller)
            rig.launcher.clients.last?.endSlowTurn()
            _ = await waitUntil(timeout: 10) { chat.phase == .ready }
        }
    }

    /// The pane was open beside the page before.
    func testSwitchProbeBesideThePage() async throws {
        let (rig, controller, window) = try probeWindow()
        XCTAssertEqual(controller.projectSide, .tabs)
        controller.agentPaneController.open(animated: false)
        _ = try await probeChat(130, rig: rig, controller: controller, window: window)
        try await probeCase("beside the page, idle 130 questions", controller)
    }

    /// Flips for 40 s without a break, for `sample <pid>`.
    func testSwitchProbeLoop() async throws {
        let (rig, controller, window) = try probeWindow()
        controller.setProjectSide(.agents)
        _ = try await probeChat(130, rig: rig, controller: controller, window: window)
        print("SWITCH-LOOP pid \(ProcessInfo.processInfo.processIdentifier)")
        let end = Date().addingTimeInterval(40)
        while Date() < end {
            controller.flipProjectSide()
            try await Task.sleep(for: .milliseconds(450))
        }
    }
}

@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (Perf, n7) Following an OpenCode command: every poll (1.5 s) reads the whole page of the run's messages again and
/// `AgentOpenCodeFollow.run` turned every tool part into a tool call (its input as JSON, its output) before it saw that
/// nothing changed. Follows a run that grows to 150 messages of 2 tool calls each over 120 polls, checks that the events
/// are the ones main sends, and prints `PERF-OPENCODE-FOLLOW` lines. Uses only APIs main has too, so the same file times
/// main and a branch.
@MainActor
final class OpenCodeFollowPerfUnitTests: AereUnitTestCase {
    private func perfMs(_ body: () -> Void) -> Double {
        let start = ContinuousClock.now
        body()
        let took = start.duration(to: .now).components
        return Double(took.seconds) * 1_000 + Double(took.attoseconds) / 1e15
    }

    private func perfMedian(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted.isEmpty ? 0 : sorted[sorted.count / 2]
    }

    /// A tool part `n` of message `m` as poll `poll` sees it: pending, then running, then done (or failed) a few polls
    /// after it came, with a real input and, once done, output.
    private static func toolPart(message m: Int, index: Int, poll: Int, firstPoll: Int) -> [String: Any] {
        let age = poll - firstPoll
        let names = ["bash", "read", "edit", "grep", "webfetch", "task"]
        let name = names[(m * 2 + index) % names.count]
        let status: String
        switch age {
        case ..<1: status = "pending"
        case 1..<3: status = "running"
        default: status = (m + index) % 11 == 0 ? "error" : "completed"
        }
        var input: [String: Any] = ["description": "Step \(m).\(index) of the review", "timeout": 120_000]
        switch name {
        case "bash": input["command"] = "git diff --stat HEAD~\(m % 7) -- 'Aere Browser/AgentPane/File\(m).swift'"
        case "read", "edit": input["filePath"] = "/Users/someone/project/Aere Browser/AgentPane/File\(m)_\(index).swift"
        default:
            input["pattern"] = "func (perf|layout)\\w+\\("
            input["path"] = "/Users/someone/project"
        }
        var state: [String: Any] = ["status": status, "input": input]
        if status == "completed" || status == "error" {
            let lines = (0..<40).map { "line \($0) of the output of step \(m).\(index): some words that make it longer" }
            let content: [[String: Any]] = [["type": "text", "text": lines.joined(separator: "\n")], ["type": "image"]]
            state["content"] = content
        }
        return ["type": "tool", "id": "prt_\(m)_\(index)", "name": name, "state": state]
    }

    /// The page as poll `poll` reads it (newest first): the command, then a message every 0.8 polls up to 150, each with
    /// text that grows and two tool calls; the run's end at the last poll.
    private static func page(poll: Int, polls: Int, messages: Int) -> [[String: Any]] {
        var out: [[String: Any]] = [["id": "u1", "type": "user", "time": ["created": 1500.0], "text": "/review"]]
        let shown = min(messages, poll * messages * 5 / (polls * 4) + 1)
        for m in 0..<shown {
            let firstPoll = m * polls * 4 / (messages * 5)
            let words = min(60, (poll - firstPoll + 1) * 12)
            let text = (0..<words).map { "word\($0)" }.joined(separator: " ")
            let content: [[String: Any]] = [
                ["type": "text", "text": "Message \(m): " + text],
                toolPart(message: m, index: 0, poll: poll, firstPoll: firstPoll),
                ["type": "reasoning", "text": "thinking"],
                toolPart(message: m, index: 1, poll: poll, firstPoll: firstPoll),
            ]
            out.append(["id": "msg_\(m)", "type": "assistant", "time": ["created": 2000.0 + Double(m)], "content": content])
        }
        // Odd parts: no id, no name, no state.
        let odd: [[String: Any]] = [["type": "tool", "name": "bash"], ["type": "tool", "id": "noname"],
                                    ["type": "tool", "id": "nostate", "name": "read"],
                                    ["type": "tool", "id": "weird", "name": "glob", "state": ["status": 7] as [String: Any]]]
        out.append(["id": "odd", "type": "assistant", "time": ["created": 1900.0], "content": odd])
        if poll == polls - 1 { out.append(["type": "idle", "outcome": "succeeded", "time": ["created": 9000.0]]) }
        return out.reversed()
    }

    func testPerfFollowingALongRun() {
        let polls = 120, messages = 150
        let pages = (0..<polls).map { Self.page(poll: $0, polls: polls, messages: messages) }
        XCTAssertEqual(pages.last?.count, messages + 3)

        // The events are main's, poll by poll.
        var seen = AgentOpenCodeFollow.Seen()
        var reference = ReferenceOpenCodeFollow.Seen()
        var allEvents: [AgentChatEvent] = []
        for page in pages {
            let step = AgentOpenCodeFollow.run(from: page, since: 1000, seen: &seen)
            let expected = ReferenceOpenCodeFollow.run(from: page, since: 1000, seen: &reference)
            XCTAssertEqual(step.events, expected.events)
            XCTAssertEqual(step.outcome, expected.outcome)
            XCTAssertEqual(step.error, expected.error)
            allEvents += step.events
        }
        let tools = allEvents.filter { if case .toolCall = $0 { true } else { false } }.count
        let updates = allEvents.filter { if case .toolCallUpdate = $0 { true } else { false } }.count
        XCTAssertEqual(tools, messages * 2 + 2, "each call once (and the two odd ones with an id and a name)")
        XCTAssertGreaterThan(updates, messages)

        // A status that goes back (a retried call) is sent again, as main does.
        let part: [String: Any] = ["type": "tool", "id": "r", "name": "bash", "state": ["status": "completed", "input": ["command": "ls"]]]
        var back = AgentOpenCodeFollow.Seen()
        var backReference = ReferenceOpenCodeFollow.Seen()
        for status in ["completed", "running", "running", "completed", "failed", "error", "pending"] {
            var changed = part
            let state: [String: Any] = ["status": status, "input": ["command": "ls"]]
            changed["state"] = state
            let page: [[String: Any]] = [["id": "a", "type": "assistant", "time": ["created": 2000.0], "content": [changed]]]
            XCTAssertEqual(AgentOpenCodeFollow.run(from: page, since: 1000, seen: &back).events,
                           ReferenceOpenCodeFollow.run(from: page, since: 1000, seen: &backReference).events, status)
        }

        var followMs: [Double] = []
        for _ in 0..<7 {
            followMs.append(perfMs {
                var seen = AgentOpenCodeFollow.Seen()
                for page in pages { _ = AgentOpenCodeFollow.run(from: page, since: 1000, seen: &seen) }
            })
        }
        var referenceMs: [Double] = []
        for _ in 0..<7 {
            referenceMs.append(perfMs {
                var seen = ReferenceOpenCodeFollow.Seen()
                for page in pages { _ = ReferenceOpenCodeFollow.run(from: page, since: 1000, seen: &seen) }
            })
        }
        let shape = "(\(polls) polls, up to \(messages) messages x 2 tool calls)"
        print("PERF-OPENCODE-FOLLOW every poll \(shape): median \(String(format: "%.3f", perfMedian(followMs))) ms")
        print("PERF-OPENCODE-FOLLOW reference every poll (control) \(shape): median \(String(format: "%.3f", perfMedian(referenceMs))) ms")
    }
}

// MARK: - Reference

/// `AgentOpenCodeFollow.run` as main (b8da52b) has it: every tool part made a tool call before its status was compared.
private nonisolated enum ReferenceOpenCodeFollow {
    struct Seen {
        var texts: [String: Int] = [:]
        var tools: [String: AgentChatToolStatus] = [:]
        var wroteText = false
    }

    static func run(from messages: [[String: Any]], since: Double, seen: inout Seen)
        -> (events: [AgentChatEvent], outcome: String?, error: String?) {
        var events: [AgentChatEvent] = []
        var outcome: String?
        var error: String?
        var asked = false
        for message in messages.reversed() {
            guard let created = (message["time"] as? [String: Any])?["created"] as? Double, created >= since else { continue }
            switch message["type"] as? String {
            case "user":
                asked = true
                outcome = nil
                error = nil
            case "idle":
                guard asked else { continue }
                outcome = (message["outcome"] as? String) ?? "succeeded"
                error = ((message["error"] as? [String: Any])?["message"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            case "assistant":
                let id = (message["id"] as? String) ?? "\(created)"
                for (index, part) in ((message["content"] as? [[String: Any]]) ?? []).enumerated() {
                    switch part["type"] as? String {
                    case "text":
                        let key = "\(id)#\(index)"
                        let text = (part["text"] as? String) ?? ""
                        let shown = seen.texts[key] ?? 0
                        guard text.count > shown else { continue }
                        seen.texts[key] = text.count
                        events.append(.messageChunk((shown == 0 && seen.wroteText ? "\n\n" : "") + String(text.dropFirst(shown))))
                        seen.wroteText = true
                    case "tool":
                        // `toolCall` is main's (public, unchanged on the branch but for its status switch moving out).
                        guard let call = AgentOpenCodeFollow.toolCall(part) else { continue }
                        let before = seen.tools[call.id]
                        guard before != call.status else { continue }
                        seen.tools[call.id] = call.status
                        events.append(before == nil ? .toolCall(call) : .toolCallUpdate(call))
                    default:
                        continue
                    }
                }
            default:
                continue
            }
        }
        return (events, outcome, error)
    }
}

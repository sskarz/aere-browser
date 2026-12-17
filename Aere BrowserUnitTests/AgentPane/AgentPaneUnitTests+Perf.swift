@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (Perf, 2026-12-15) Main-thread helpers of the agent UI that run on every refresh: the threads panel's status lines and
/// PR chips (every thread row, every project change), the working line's "what is it doing" (every transcript flush
/// while a tool runs) and the Recent chats list (every sidebar refresh of every window). Each test checks the answers are
/// the ones the earlier code gave, then times many calls and prints a `PERF-AGENTS` line. They use only APIs main has
/// too, so the same tests time main and a branch (docs: /tmp/n3/perf-agents.md has the commands).
extension AgentPaneUnitTests {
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

    /// A long agent answer: Markdown paragraphs, a list, a link to a file, no PR (most last messages).
    private func perfAnswer(_ index: Int) -> String {
        var lines = ["Created [README.md](file:///tmp/project/README.md) and updated **the export** for thread \(index)."]
        for line in 0..<40 {
            lines.append("- Step \(line): ran `npm test` in the project folder and every suite passed without a retry.")
        }
        lines.append("")
        lines.append(String(repeating: "The rest of the answer explains what changed and why it is safe. ", count: 20))
        return lines.joined(separator: "\n")
    }

    /// `ProjectThreadsModel.pullRequests` as it was before the perf change (regex literals, no first look).
    private func referencePullRequests(_ texts: [String], limit: Int = 3) -> [ProjectThreadsModel.PullRequest] {
        var found: [ProjectThreadsModel.PullRequest] = []
        func add(_ pr: ProjectThreadsModel.PullRequest) {
            if let index = found.firstIndex(where: { $0.number == pr.number }) {
                if found[index].url == nil, pr.url != nil { found[index].url = pr.url }
            } else {
                found.append(pr)
            }
        }
        for text in texts.reversed() {
            for match in text.matches(of: #/https:\/\/github\.com\/[\w.\-]+\/[\w.\-]+\/pull\/(\d+)/#) {
                if let number = Int(match.1) { add(.init(number: number, url: URL(string: String(match.0)))) }
            }
            for match in text.matches(of: #/(?:^|[\s(\[])(?:(?:PRs?\s*)?#|PRs?\s)(\d{1,6})\b/#) {
                if let number = Int(match.1) { add(.init(number: number, url: nil)) }
            }
            if found.count >= limit { break }
        }
        return Array(found.prefix(limit))
    }

    func testPerfThreadsPanelStatusLinesAndPullRequests() {
        var texts = (0..<40).map(perfAnswer)
        texts += [
            "Opened https://github.com/sskarz/aere-browser/pull/110 for review.",
            "Also see PR #111 and #110 again, not issue#5",
            "#1 #2 #3 #4 #5",
            "(#42) and [#43] but not a#44, https://github.com/a/b/pull/7#discussion",
            "\n\n  # Heading line\nsecond",
            "",
            "\n",
            "github.com/no-scheme/pull/9 and # alone",
            "Merged PR 112, not PRO 13 or XPR 14",
        ]
        // The same answers as before.
        for text in texts {
            XCTAssertEqual(ProjectThreadsModel.pullRequests(in: [text]), referencePullRequests([text]), "PRs of \(text.prefix(40))")
            let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            let plain = ProjectThreadsModel.plainText(first).trimmingCharacters(in: .whitespaces)
            XCTAssertEqual(ProjectThreadsModel.statusLine(question: nil, status: nil, report: nil, activity: nil, lastMessage: text,
                                                          fallback: nil),
                           plain.isEmpty ? "Starting…" : plain, "status line of \(text.prefix(40))")
        }
        XCTAssertEqual(ProjectThreadsModel.pullRequests(in: texts), referencePullRequests(texts))

        // What one refresh of a 40-thread panel does for its lines and chips, many times.
        var rounds: [Double] = []
        for _ in 0..<30 {
            rounds.append(perfMs {
                for text in texts {
                    _ = ProjectThreadsModel.statusLine(question: nil, status: nil, report: nil, activity: nil, lastMessage: text,
                                                       fallback: nil)
                    _ = ProjectThreadsModel.pullRequests(in: [text])
                }
            })
        }
        let median = perfMedian(rounds)
        print("PERF-AGENTS threads panel lines+chips, \(texts.count) threads: median \(String(format: "%.3f", median)) ms per refresh")
        XCTAssertLessThan(median, 2_000)
    }

    func testPerfWorkingLineOfAToolCall() {
        let calls = [
            AgentChatToolCall(id: "1", title: "mcp__aere__ask_person", kind: "other", status: .inProgress,
                              detail: #"{"question":"Ship it?"}"#),
            AgentChatToolCall(id: "2", title: "aere.report", kind: "", status: .inProgress, detail: #"{"text":"All done"}"#),
            AgentChatToolCall(id: "3", title: "Read file", kind: "read", status: .inProgress),
            AgentChatToolCall(id: "4", title: "npm test", kind: "execute", status: .inProgress, detail: "npm test --silent"),
            AgentChatToolCall(id: "5", title: "Thinking about the export", kind: "think", status: .inProgress),
            AgentChatToolCall(id: "6", title: "create_artifact (aere MCP Server)", kind: "other", status: .pending,
                              detail: ##"{"title":"Plan","kind":"doc","content":"# Plan"}"##),
        ]
        let expected = ["working with the project", "working with the project", "reading files", "running a command",
                        "thinking", "working on an artifact"]
        XCTAssertEqual(calls.map(AgentPaneChat.workingPhrase(for:)), expected)
        XCTAssertEqual(AgentPanePermissionText.aereTool(calls[0]), "ask_person")
        XCTAssertEqual(AgentPanePermissionText.aereTool(calls[1]), "report")
        XCTAssertNil(AgentPanePermissionText.aereTool(calls[4]), "a thought named in words isn't Aere's tool")
        XCTAssertNotNil(AgentPanePermissionText.stepLine(calls[0]))

        // The working line is asked on every flush of the transcript while a tool runs (up to 60 a second), and every
        // new step of a trail asks for its line once.
        let rounds = 10_000
        let ms = perfMs {
            for index in 0..<rounds {
                let call = calls[index % calls.count]
                _ = AgentPaneChat.workingPhrase(for: call)
                _ = AgentPanePermissionText.stepLine(call)
            }
        }
        print("PERF-AGENTS working line + step line, \(rounds) tool calls: \(String(format: "%.2f", ms)) ms "
              + "(\(String(format: "%.2f", ms * 1_000 / Double(rounds))) µs each)")
        XCTAssertLessThan(ms, 20_000)
    }

    func testPerfRecentChatsListIsReadQuickly() throws {
        let key = AgentPaneRecentChats.defaultsKey
        addTeardownBlock { MainActor.assumeIsolated { UnitTestDefaults.remove([key]) } }
        AgentPaneRecentChats.clear()
        XCTAssertEqual(AgentPaneRecentChats.load(), [])
        let profile = UUID()
        for index in 0..<AgentPaneRecentChats.maxKept {
            var chat = AgentPaneLastChat(kind: .codex, sessionID: "perf-\(index)", cwd: "/tmp/perf-\(index)",
                                         title: "Recent chat \(index) about the export and its tests")
            chat.profileID = profile
            chat.savedAt = Date(timeIntervalSince1970: 1_800_000_000 + Double(index))
            AgentPaneRecentChats.record(chat)
        }
        // What is read is what is stored, every time (also after it changes).
        let data = try XCTUnwrap(AereSettings.shared.defaults.data(forKey: key))
        let stored = try JSONDecoder().decode([AgentPaneLastChat].self, from: data)
        XCTAssertEqual(AgentPaneRecentChats.load(), stored)
        XCTAssertEqual(AgentPaneRecentChats.load().first?.sessionID, "perf-\(AgentPaneRecentChats.maxKept - 1)", "newest first")
        AgentPaneRecentChats.remove("perf-0")
        XCTAssertFalse(AgentPaneRecentChats.load().contains { $0.sessionID == "perf-0" }, "a change is read at once")
        var newer = AgentPaneLastChat(kind: .claude, sessionID: "perf-new", cwd: nil, title: "Newest")
        newer.profileID = profile
        AgentPaneRecentChats.record(newer)
        XCTAssertEqual(AgentPaneRecentChats.load().first?.sessionID, "perf-new")
        AereSettings.shared.defaults.set(Data("not json".utf8), forKey: key)
        XCTAssertEqual(AgentPaneRecentChats.load(), [], "a damaged list reads as none")
        AgentPaneRecentChats.clear()
        XCTAssertEqual(AgentPaneRecentChats.load(), [])
        for index in 0..<AgentPaneRecentChats.maxKept {
            var chat = AgentPaneLastChat(kind: .codex, sessionID: "perf-\(index)", cwd: "/tmp/perf-\(index)", title: "Chat \(index)")
            chat.profileID = profile
            AgentPaneRecentChats.record(chat)
        }

        // Every window's sidebar reads it on every project change.
        let rounds = 5_000
        let ms = perfMs { for _ in 0..<rounds { _ = AgentPaneRecentChats.load() } }
        print("PERF-AGENTS recent chats load, \(rounds) reads of \(AgentPaneRecentChats.maxKept): \(String(format: "%.2f", ms)) ms "
              + "(\(String(format: "%.2f", ms * 1_000 / Double(rounds))) µs each)")
        XCTAssertLessThan(ms, 20_000)
    }
}

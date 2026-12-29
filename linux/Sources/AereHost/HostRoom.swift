//
//  HostRoom.swift
//
//  (Linux host, 2026-12-29) There is no limit on how many agents work at once: a project's coordinator decides how many threads the
//  work needs. What holds one back is the machine itself, as on the Mac (`AgentRunSlots`): while little memory is left, agents take
//  turns one at a time (one always works, so nothing waits for ever), and a few programs at most start in the same moment.
//

import Foundation

@MainActor
final class HostRoom {
    enum Answer { case go, soon, shortOfMemory }

    static let startsAtOnce = 4
    /// A start that takes longer doesn't hold the next one up.
    static let startPace: TimeInterval = 10
    static let lookAgain: Duration = .seconds(1)
    /// (Tests) Instead of this machine's.
    static let testFile = "AERE_TEST_MEMINFO"

    /// Those that wait, first come first.
    private var line: [UUID] = []
    private var starting: [UUID: Date] = [:]

    /// May `chat` begin its turn? Asked again until it may (`go`) or `gaveUp`.
    func ask(for chat: HostChat, among chats: some Collection<HostChat>) -> Answer {
        if !line.contains(chat.key) { line.append(chat.key) }
        starting = starting.filter { Date().timeIntervalSince($0.value) < Self.startPace }
        if Self.isShortOfMemory() {
            guard line.first == chat.key, starting.isEmpty, !chats.contains(where: { $0 !== chat && $0.isAtWork }) else { return .shortOfMemory }
        } else if !chat.isAwake, starting.count >= Self.startsAtOnce {
            return .soon
        }
        gaveUp(chat)
        if !chat.isAwake { starting[chat.key] = Date() }
        return .go
    }

    /// Its program runs, or never will.
    func started(_ chat: HostChat) { starting[chat.key] = nil }
    func gaveUp(_ chat: HostChat) { line.removeAll { $0 == chat.key } }

    /// Less than a tenth of the memory (on a big machine, less than 2 GB), or than 400 MB (about what one agent needs), can still be had. False where the system doesn't say.
    static func isShortOfMemory() -> Bool {
        let file = ProcessInfo.processInfo.environment[testFile] ?? "/proc/meminfo"
        guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { return false }
        return isShort(text)
    }

    nonisolated static func isShort(_ meminfo: String) -> Bool {
        func kilobytes(_ name: String) -> Int? {
            meminfo.split(separator: "\n").first { $0.hasPrefix(name + ":") }?.split(separator: " ").dropFirst().first.flatMap { Int($0) }
        }
        guard let all = kilobytes("MemTotal"), let free = kilobytes("MemAvailable") else { return false }
        return free < max(min(all / 10, 2 * 1_024 * 1_024), min(400 * 1_024, all / 4))
    }
}

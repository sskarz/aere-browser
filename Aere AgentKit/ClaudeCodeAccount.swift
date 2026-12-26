//
//  ClaudeCodeAccount.swift
//  AereAgentKit
//
//  (iPhone, 2026-12-26) Who Claude Code is signed in as, and until when. ACP's `auth/status` has no date, so this asks Claude Code's own
//  `claude auth status`, through the adapter its chats run (`claude-agent-acp --cli auth status`). It prints JSON without any secret; three
//  of its members are read, and nothing of it is logged or kept here. `loginExpiresAt` came with Claude Code 2.1.318.
//

import Foundation

nonisolated public enum ClaudeCodeAccount: Sendable, Equatable {
    case signedOut
    /// `endsAt`: from then on it has to be signed in again. Nil: it doesn't say.
    case signedIn(email: String?, endsAt: Date?)

    /// `launch`: as its chats run. Nil: it couldn't be asked.
    public static func read(launch: AgentChatLaunch, timeout: TimeInterval = 20) async -> ClaudeCodeAccount? {
        let process = AgentChatProcess()
        let command = AgentChatLaunch(protocolKind: launch.protocolKind, executable: launch.executable, arguments: launch.arguments + ["--cli", "auth", "status"],
                                      environment: launch.environment, workingDirectory: launch.workingDirectory)
        guard (try? process.start(command)) != nil else { return nil }
        let items = process.items
        let said = await withTaskGroup(of: Data?.self) { group in
            group.addTask {
                var all = Data()
                for await item in items {
                    if case .line(let line) = item, all.count < 1 << 20 { all += line + Data("\n".utf8) }
                }
                return all
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        await process.close()
        return said.flatMap(read)
    }

    /// What it printed. Nil: not what is expected.
    static func read(_ said: Data) -> ClaudeCodeAccount? {
        guard let status = try? JSONSerialization.jsonObject(with: said) as? [String: Any], let isSignedIn = status["loggedIn"] as? Bool else { return nil }
        guard isSignedIn else { return .signedOut }
        let email = (status["email"] as? String).map(AgentChatText.line).flatMap { $0.isEmpty ? nil : String($0.prefix(120)) }
        return .signedIn(email: email, endsAt: date(status["loginExpiresAt"]))
    }

    /// As text, or as seconds or milliseconds since 1970.
    private static func date(_ value: Any?) -> Date? {
        if let text = value as? String {
            let whole = ISO8601DateFormatter(), parts = ISO8601DateFormatter()
            parts.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return whole.date(from: text) ?? parts.date(from: text)
        }
        guard let number = (value as? NSNumber)?.doubleValue, number > 0 else { return nil }
        return Date(timeIntervalSince1970: number > 100_000_000_000 ? number / 1000 : number)
    }
}

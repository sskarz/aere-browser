//
//  PhoneThreads.swift
//  AerePhoneKit
//
//  (iPhone, 2026-12-26) Which of a project's threads are shown: what is searched for, and the Mac's filter over its threads.
//

import AereAgentKit
import Foundation

public enum PhoneThreadFilter: Hashable, Sendable {
    /// It finished, and the person hasn't looked at it since.
    case new
    case withPullRequest, withArtifact
    /// Its kind, and its name to show.
    case agent(String, String)

    /// Those that leave some of the threads out, and not all. `artifacts`: the chats that something was made in.
    public static func all(for threads: [RemoteThread], artifacts: Set<UUID>) -> [PhoneThreadFilter] {
        var agents: [PhoneThreadFilter] = []
        for thread in threads where !agents.contains(.agent(thread.agent, thread.agentName)) { agents.append(.agent(thread.agent, thread.agentName)) }
        return ([.new, .withPullRequest, .withArtifact] + (agents.count > 1 ? agents : [])).filter { filter in threads.contains { filter.takes($0, artifacts: artifacts) } }
    }

    public func takes(_ thread: RemoteThread, artifacts: Set<UUID>) -> Bool {
        switch self {
        case .new: thread.isUnseen == true
        case .withPullRequest: !thread.requests.isEmpty
        case .withArtifact: artifacts.contains(thread.id)
        case .agent(let kind, _): thread.agent == kind
        }
    }
}

extension RemoteThread {
    public struct PullRequest: Equatable, Identifiable, Sendable {
        public let url: URL
        /// "open", "draft", "merged", "closed". Nil: that Mac doesn't know.
        public let state: String?
        public var id: URL { url }
        public var number: String { url.lastPathComponent }
    }

    /// The newest first.
    public var requests: [PullRequest] {
        (pulls ?? []).enumerated().compactMap { index, address in
            guard let url = URL(string: address), PhoneText.mayOpen(url) else { return nil }
            let state = pullStates.flatMap { $0.indices.contains(index) ? $0[index] : nil }
            return PullRequest(url: url, state: state?.isEmpty == false ? state : nil)
        }
    }

    /// Each word is somewhere in what its row says, or it is its label ("t3") or a pull request's number ("#41").
    public func fits(_ words: String) -> Bool {
        words.split(separator: " ").allSatisfy { word in
            [title, line, agentName, branch ?? ""].contains { $0.localizedStandardContains(word) } || label == word.lowercased()
                || requests.contains { $0.number == word.trimmingPrefix("#") }
        }
    }
}

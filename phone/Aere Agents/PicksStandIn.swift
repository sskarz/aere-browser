//
//  PicksStandIn.swift
//  Aere Agents
//
//  NOT TO BE MERGED: the names the picks' own code will have (it comes with PR 338), so that the cards compile until then. Nothing is offered.
//

import AereAgentKit
import AerePhoneKit
import Foundation

nonisolated struct RemoteOption: Codable, Equatable, Sendable, Identifiable {
    struct Choice: Codable, Equatable, Sendable {
        var value: String
        var name: String
        var line: String?
        var group: String?
        var onlyThere: Bool?
    }
    var id: String
    var name: String
    var kind: String?
    var value: String
    var choices: [Choice]
    var isSwitch: Bool
}

extension RemoteChatState {
    var folder: String? { nil }
    var isOwnCopy: Bool? { nil }
}

extension PhoneLink {
    var takesPicks: Bool { false }
    func options(for agent: String) -> [RemoteOption]? { nil }
    func options(in chat: UUID) -> [RemoteOption]? { nil }
    func pick(_ value: String, for option: String, in chat: UUID) {}
    func pickProblem(in chat: UUID) -> String? { nil }
    func startChat(agent: String?, text: String, folder: String?, ownCopy: Bool?, picks: [String: String]) -> UUID { startChat(agent: agent, text: text) }
    func folders(_ path: String?) async -> RemoteFolders? { nil }
}

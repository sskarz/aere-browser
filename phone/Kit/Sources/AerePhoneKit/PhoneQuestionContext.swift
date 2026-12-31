//
//  PhoneQuestionContext.swift
//  AerePhoneKit
//
//  Bridges `RemoteArtifactItem` into `AgentQuestionReferences` so iOS and iPhone Duo question cards use the exact same
//  Option A artifact linking logic as Mac.
//

import AereAgentKit
import Foundation

extension AgentQuestionArtifact {
    public init(_ item: RemoteArtifactItem) {
        self.init(id: item.id, number: item.number, title: item.title, kind: item.kind, version: item.version)
    }
}

extension AgentQuestionReferences {
    /// Returns the most recent non-refused artifact card UUID created or updated in the current turn of `entries`.
    /// Matches Mac `AgentPaneController.sameTurnArtifactID` and `RemoteChatView.sameTurnArtifactID`.
    public static func sameTurnArtifactID(in entries: [RemoteEntry]) -> UUID? {
        for entry in entries.reversed() {
            if entry.kind == "user", entry.from != RemoteEntry.cardAnswers { return nil }
            guard entry.kind == "card",
                  let card = RemoteCard(entry),
                  case .artifact(let artifact) = card.kind,
                  artifact.state != "refused",
                  let id = artifact.artifact else { continue }
            return id
        }
        return nil
    }

    /// Convenience wrapper over `RemoteArtifactItem` lists from `PhoneLink.artifacts(of:)`.
    public static func linkedArtifact(
        for question: AgentChatQuestion,
        in items: [RemoteArtifactItem],
        fallbackID: UUID? = nil
    ) -> AgentQuestionArtifact? {
        linkedArtifact(for: question, in: items.map(AgentQuestionArtifact.init), fallbackID: fallbackID)
    }
}

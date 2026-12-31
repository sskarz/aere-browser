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
    public static func sameTurnArtifactID(in entries: [RemoteEntry]) -> UUID? {
        sameTurnArtifactID(
            in: entries,
            startsTurn: { $0.kind == "user" && $0.from != RemoteEntry.cardAnswers },
            artifactID: { entry in
                guard entry.kind == "card",
                      let card = RemoteCard(entry),
                      case .artifact(let artifact) = card.kind,
                      artifact.state != "refused" else { return nil }
                return artifact.artifact
            }
        )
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

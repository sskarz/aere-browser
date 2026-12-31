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
    /// Convenience wrapper over `RemoteArtifactItem` lists from `PhoneLink.artifacts(of:)`.
    public static func linkedArtifact(
        for question: AgentChatQuestion,
        in items: [RemoteArtifactItem],
        fallbackID: UUID? = nil
    ) -> AgentQuestionArtifact? {
        linkedArtifact(for: question, in: items.map(AgentQuestionArtifact.init), fallbackID: fallbackID)
    }
}

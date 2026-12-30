//
//  ArtifactBuild.swift
//  Aere Browser
//
//  A coding thread gets a design's frames, asked for from a phone (`RemoteDesignEdit.build`): in the design's project with the agent it
//  names, or in the design's own chat outside projects. The apps have no button for it any more, the person says it in the chat; phones
//  from before still ask.
//

import AereAgentKit
import Foundation

/// Which frames, and who builds them.
struct ArtifactBuildChoice: Equatable {
    var frames: [ArtifactDesign.Frame]
    /// Nil: in the design's own chat.
    var project: UUID?
    var agent: AgentPaneAgentKind?

    /// The first message of the thread that builds it.
    static func task(_ artifact: AereArtifact, version: Int, frames: [ArtifactDesign.Frame], isAll: Bool) -> String {
        let title = ArtifactCommentAnchor.pageText(artifact.title, limit: ArtifactLimits.titleCharacters)
        let names = frames.map { "“\(ArtifactCommentAnchor.pageText($0.name, limit: 80))” (“\(ArtifactCommentAnchor.pageText($0.file, limit: 200))”)" }.joined(separator: ", ")
        return "Build the design \(artifact.handle) · “\(title)” (v\(version)) for real in this project: "
            + (isAll ? "all its frames, " : frames.count == 1 ? "the frame " : "the frames ") + names
            + ". Read each with read_artifact, and look at it with picture. Follow it closely, with what the project already uses."
    }
}

extension ArtifactBuildChoice {
    /// The thread that builds it now. Nil: the design's own chat was asked to. `fromAfar`: from the person's phone.
    @MainActor
    func start(_ artifact: AereArtifact, version: Int, isAll: Bool, pane: AgentPaneController, fromAfar: Bool = false) async -> Result<ProjectMCPTools.Started?, ArtifactRefusal> {
        guard let project, let agent else {
            let task = Self.task(artifact, version: version, frames: frames, isAll: isAll)
            if let why = await ArtifactCommentSending.say(task, about: nil, of: artifact, pane: pane, fromAfar: fromAfar) { return .failure(ArtifactRefusal(why)) }
            return .success(nil)
        }
        let task = Self.task(artifact, version: version, frames: frames, isAll: isAll)
        switch await ProjectMCPTools.startThread(agent, title: AgentAttentionCaption.singleLine("Build \(artifact.title)", limit: 80), task: task, in: project,
                                                 byCoordinator: nil, owner: pane) {
        case .success(let started): return .success(started)
        case .failure(let refusal): return .failure(ArtifactRefusal(refusal.text))
        }
    }
}

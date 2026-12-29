//
//  HouseStyle.swift
//  Aere Browser
//
//  A project's house style (docs/features/designs.md): one of its designs, picked by the person, that the others follow. Agents read it as
//  they read any artifact (`list_artifacts` says which it is), and its colours stand on every canvas of the project.
//

import AereAgentKit
import Foundation

@MainActor
enum HouseStyle {
    private static let key = "aere.projects.houseStyle"

    /// The project's (nil: none, or it was deleted).
    static func artifact(of project: UUID?) -> AereArtifact? {
        guard let project, let kept = AereSettings.shared.defaults.dictionary(forKey: key)?[project.uuidString] as? String,
              let artifact = UUID(uuidString: kept).flatMap({ AereArtifacts.artifact($0) }), artifact.projectID == project, artifact.kind == .design else { return nil }
        return artifact
    }

    static func isStyle(_ artifact: AereArtifact) -> Bool { artifact.projectID != nil && self.artifact(of: artifact.projectID)?.id == artifact.id }

    static func set(_ artifact: UUID?, of project: UUID) {
        var all = (AereSettings.shared.defaults.dictionary(forKey: key) ?? [:]).filter { UUID(uuidString: $0.key).map { AereProjects.project($0) != nil } ?? false }
        all[project.uuidString] = artifact?.uuidString
        AereSettings.shared.defaults.set(all.isEmpty ? nil : all, forKey: key)
        ProjectSpaces.changed()
    }

    /// The colours its pages name (`--ink: #1f1b16`), the first of them first.
    static func colours(of project: UUID?) async -> [String] {
        guard let style = artifact(of: project) else { return [] }
        let (id, version, storage) = (style.id, style.latestVersion, AereArtifacts.storage)
        return await Task.detached(priority: .userInitiated) { colours(in: ArtifactFiles.design(of: id, version: version, storage: storage)) }.value
    }

    nonisolated static func colours(in files: [String: Data]) -> [String] {
        let design = ArtifactDesign(reading: files[ArtifactDesign.file])
        var found: [String] = []
        for frame in design.frames {
            guard let page = files[frame.file].map({ String(decoding: $0.prefix(200_000), as: UTF8.self) }) else { continue }
            for match in page.matches(of: #/--[A-Za-z][\w-]{0,40}\s*:\s*(#[0-9a-fA-F]{6}|#[0-9a-fA-F]{3})\b/#) {
                let colour = match.1.lowercased()
                if !found.contains(colour) { found.append(colour) }
                if found.count == 8 { return found }
            }
        }
        return found
    }
}

//
//  ArtifactGlyphs.swift
//  Aere Browser
//
//  (Agent experience PR C) What every place that lists artifacts shares: the kind's glyph, the picture on a card (its
//  thumbnail, or the glyph on paper) and the line under the title.
//

import AppKit

@MainActor
enum ArtifactLook {
    static func glyph(_ kind: ArtifactKind) -> ScribbleGlyph {
        switch kind {
        case .page, .doc: .note
        case .diagram: .sketchbook
        case .image: .captures
        }
    }

    /// The thumbnail of the artifact's latest version (nil: draw its glyph on paper).
    static func picture(_ artifact: AereArtifact) -> NSImage? { artifact.thumbnail.flatMap(NSImage.init(data:)) }

    /// "by t3", "by coordinator", "by t3 (deleted)".
    static func maker(_ artifact: AereArtifact) -> String {
        let gone = artifact.madeBy.hasPrefix("t") && artifact.projectID != nil
            && !ProjectSpaces.allChats.contains { $0.projectKey == artifact.chatKey }
            && ProjectChatStore.isLoaded && ProjectChatStore.record(artifact.chatKey) == nil
        return "by \(artifact.madeBy)" + (gone ? " (deleted)" : "")
    }

    /// What VoiceOver reads: "Artifact a4, Pricing page, page, version 3, by t3".
    static func spoken(_ artifact: AereArtifact) -> String {
        "Artifact \(artifact.handle), \(artifact.title), \(artifact.kind.rawValue), version \(artifact.latestVersion), \(maker(artifact))"
    }
}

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
        case .design: .easel
        case .slides: .slides
        case .diagram: .sketchbook
        case .image: .captures
        }
    }

    /// Draws `image` filling `rect` (in a flipped view), its top kept: a page is cut at the bottom.
    static func fill(_ rect: CGRect, with image: NSImage) {
        guard image.size.width > 0, image.size.height > 0 else { return }
        let scale = max(rect.width / image.size.width, rect.height / image.size.height)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        image.draw(in: NSRect(x: rect.midX - size.width / 2, y: rect.minY, width: size.width, height: size.height), from: .zero,
                   operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
    }

    /// The thumbnail of the artifact's latest version (nil: draw its glyph on paper).
    /// Decoded once per thumbnail: lists ask again on every refresh.
    static func picture(_ artifact: AereArtifact) -> NSImage? {
        guard let data = artifact.thumbnail else { return nil }
        let stamp = thumbnailStamp(artifact)
        if let kept = pictures.object(forKey: artifact.id as NSUUID), kept.stamp == stamp { return kept.image }
        guard let image = NSImage(data: data) else { return nil }
        decodes += 1
        pictures.setObject(Picture(image: image, stamp: stamp), forKey: artifact.id as NSUUID)
        return image
    }

    private final class Picture {
        let image: NSImage
        let stamp: Int
        init(image: NSImage, stamp: Int) {
            self.image = image
            self.stamp = stamp
        }
    }

    private static let pictures: NSCache<NSUUID, Picture> = {
        let cache = NSCache<NSUUID, Picture>()
        cache.countLimit = 200
        return cache
    }()
    /// Thumbnails decoded (tests).
    private(set) static var decodes = 0

    /// Tells one thumbnail from the next without comparing pictures (0: none yet).
    static func thumbnailStamp(_ artifact: AereArtifact) -> Int {
        guard let data = artifact.thumbnail else { return 0 }
        var hasher = Hasher()
        hasher.combine(artifact.latestVersion)
        hasher.combine(data.count)
        let sample = 128
        hasher.combine(data.prefix(sample))
        if data.count > sample * 2 {
            let mid = (data.count - sample) / 2
            hasher.combine(data[data.index(data.startIndex, offsetBy: mid)..<data.index(data.startIndex, offsetBy: mid + sample)])
        }
        if data.count > sample {
            hasher.combine(data.suffix(sample))
        }
        return hasher.finalize() | 1
    }

    /// "by t3", "by coordinator", "by t3 (deleted)".
    static func maker(_ artifact: AereArtifact) -> String {
        maker(artifact, liveChats: Set(ProjectSpaces.allChats.map(\.projectKey)))
    }

    /// The same for a whole list: the live chats are gathered once by the caller.
    static func maker(_ artifact: AereArtifact, liveChats: Set<UUID>) -> String {
        let gone = artifact.madeBy.hasPrefix("t") && artifact.projectID != nil && !liveChats.contains(artifact.chatKey)
            && ProjectChatStore.isLoaded && ProjectChatStore.record(artifact.chatKey) == nil
        return "by \(artifact.madeBy)" + (gone ? " (deleted)" : "")
    }

    /// What VoiceOver reads: "Artifact a4, Pricing page, page, version 3, by t3".
    static func spoken(_ artifact: AereArtifact) -> String {
        "Artifact \(artifact.handle), \(artifact.title), \(artifact.kind.rawValue), version \(artifact.latestVersion), \(maker(artifact))"
    }
}
